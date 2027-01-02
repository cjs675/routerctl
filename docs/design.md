# Design

This is the spec behind the engine. Everything here lives in
`src/policy.zig` as pure functions, so it is testable without a network.

## 1. Classification -> capability bars

First the model set is filtered to the providers in your **profile**
(`data/profile.json`) -- see [CLI](cli.md#which-providers-do-you-have). An absent
profile means *all* providers, so nothing downstream can ever select a provider
you do not have.

Then a cheap, allocation-free heuristic maps the prompt to one of four classes,
each with a **capability bar** $b_k$ (`catalog/buckets.json`):

$$
k \in \{\text{trivial},\ \text{code},\ \text{hard},\ \text{plan}\},
\qquad
b_{\text{trivial}}=55,\quad b_{\text{code}}=70,\quad b_{\text{hard}}=80,\quad b_{\text{plan}}=88
$$

plus a separate **head bar** $b_{\text{head}} = 88$ for leadership/orchestration
turns. Only models with capability $\ge b_k$ are candidates. The classifier must
never cost tokens, so it is keyword-based, not a model call.

## 2. The routing optimization

Let

- $x_{k,m} \ge 0$ -- amount of class-$k$ work routed to model $m$,
- $p_m$ -- price of $m$ per unit,
- $b(m)$ -- the funding bucket of $m$,
- $B_j$ -- the **remaining** budget of bucket $j$,
- $D_k$ -- demand of class $k$,
- $\mathcal{C}$ -- the set of cash buckets.

Routing is a min-cost allocation LP:

$$
\begin{aligned}
\min_{x \ge 0}\quad
   & \sum_{k}\sum_{m \in \mathcal{C}} x_{k,m}\, p_m
   & & \text{(real cash spent)} \\[2pt]
\text{s.t.}\quad
   & \sum_m x_{k,m} = D_k && \forall k \quad (\text{dual } v_k)\\[2pt]
   & \sum_k \sum_{m:\,b(m)=j} x_{k,m}\, p_m \;\le\; B_j && \forall j \quad (\text{dual } \pi_j)
\end{aligned}
$$

## 3. The dual is the whole game

Attaching multipliers $\pi_j, v_k \ge 0$ and taking the dual:

$$
\max_{v,\pi \ge 0}\ \ \sum_k D_k v_k - \sum_j B_j \pi_j
\qquad \text{s.t.} \qquad
v_k \le p_m\big(\mathbb{1}[\text{cash}] + \pi_{b(m)}\big)\quad \forall k, m
$$

The budget dual $\pi_j$ is the **shadow price** of bucket $j$:

$$
\boxed{\;\pi_j \;=\; \frac{\partial}{\partial B_j}\Big(\min \text{cash spend}\Big)\;}
$$

*how many real dollars you save by having one more dollar in bucket $j$.* The
primal per-class choice -- take the $\arg\min_m$ of the reduced cost -- is exactly the
ranking rule, with

$$
\boxed{\;c_m = p_m\,\lambda_{b(m)},\qquad \lambda_j = \mathbb{1}[\text{cash}(j)] + \pi_j\;}
$$

Complementary slackness then **derives** expiry-first:

$$
\pi_j\Big(B_j - \textstyle\sum_{m:\,b(m)=j} x^\star_{k,m} p_m\Big) = 0
\quad\Longrightarrow\quad
\begin{cases}
\text{bucket not fully used} & \Rightarrow \pi_j = 0 \Rightarrow \text{burn it first}\\[2pt]
\pi_j > 0 & \Rightarrow \text{bucket is exhausted (binding)}
\end{cases}
$$

Because a marginal credit dollar is worth at most a cash dollar, $\pi_j \in [0,1]$,
and therefore:

| | cash | credit | free / subscription |
|---|---|---|---|
| $\lambda$ | $1 + \pi_j \in [1,2]$ | $\pi_j \in [0,1]$ | $\pi_j \in [0,1]$ |

## 4. Getting $\pi$: heuristic vs dual ascent

### Fallback -- analytic guess

With no history we cannot price scarcity, so we fall back to an analytic estimate
with $\dot s_j$ the 7-day burn rate per day and $d_j$ the days until expiry:

$$
\lambda_j^{\text{heur}} \;=\; \mathrm{clamp}\!\left(\frac{\dot s_j\, d_j}{B_j},\, 0,\, 1\right)
\qquad\text{and}\qquad
\lambda_{\text{cash}} = 1,\quad
\lambda_{\text{free}} = 0.02,\quad
\lambda_{\text{sub}} = 0.10
$$

i.e. *"if the projected spend before expiry is small relative to the budget, we
would waste it, so price it at zero."*

### `router rebalance` -- the real thing

Solve the dual by **subgradient ascent** over the demand forecast from the ledger.
Let $u_j^{(t)}$ be the spend the primal step routes into bucket $j$ at iteration
$t$:

$$
u_j^{(t)} = \sum_k D_k\, p_{m_k^\star}\, \mathbb{1}[b(m_k^\star)=j],
\qquad
m_k^\star = \arg\min_m \; p_m\big(\mathbb{1}[\text{cash}] + \pi^{(t)}_{b(m)}\big)
$$

$$
\pi_j^{(t+1)} = \mathrm{clamp}\!\left(\pi_j^{(t)} + \alpha\,\frac{u_j^{(t)} - B_j}{B_j},\; 0,\; 1\right),
\qquad \alpha = 0.25
$$

Over-budget buckets get a higher price until either they stop binding or
$\pi_j \to 1$ (where the credit is exactly as costly as cash). Free-quota buckets
are request-limited rather than dollar-limited, so they are priced by utilisation:

$$
\pi_{\text{free}} = \min\!\Big(1,\ \frac{\text{requests today}}{\text{daily limit}}\Big)
$$

Convergence is on $\max_j |\pi_j^{(t+1)} - \pi_j^{(t)}| < 10^{-4}$, capped at 500
iterations. Results are cached in `data/lambdas.json` (TTL 24 h); `pick` prefers a
fresh dual value and falls back to the heuristic when there is none.

!!! note "Worked example"
    Illustrative ledger values (not a live provider balance). Drain a sample
    credit bucket and re-run `router rebalance`:

    ```
    bucket               lambda     usage_usd   remaining  binding
    alibaba_credit        1.000        0.0000        0.00  BINDING
    bedrock_credit        0.000        0.1650      100.00
    ```

    The binding credit is priced at the cash rate ($\pi=1$, i.e. *no longer
    free*), so the router moves off it to the slack Bedrock credit.

## 5. Service tiers: flex and batch

A provider's flex/batch tier is the *same* model at a lower price for work that can
wait. It enters the model as a per-provider price multiplier $\tau_{p(m)}(t)$:

$$
c_m = p_m\,\tau_{p(m)}(t)\,\lambda_{b(m)},
\qquad
\tau_p(t) =
\begin{cases}
1 & t = \text{standard}\\[2pt]
\rho_t & p \text{ offers tier } t\\[2pt]
1 & \text{otherwise}
\end{cases}
$$

with $\rho_{\text{flex}} = \rho_{\text{batch}} = 0.5$, read from `tiers` in
`catalog/buckets.json`. Whether a provider offers a tier is a declaration, not a
guess: `providers.<name>.flex`.

**Why the multiplier must be per provider.** Write it as a *global* factor $\tau$
applied to every candidate. Then

$$
\arg\min_m \; \tau\,p_m\lambda_{b(m)} \;=\; \arg\min_m \; p_m\lambda_{b(m)}
$$

because $\tau > 0$ scales every term equally. A global multiplier cannot change a
single routing decision -- it only shrinks the number we print, which is a saving
we could not actually buy. Making $\tau$ depend on $p(m)$ is what turns the tier
into a decision: a flex-capable model can now overtake a cheaper rival that has no
flex tier, and a provider without the tier is never discounted. The trap is pinned
by a test (`a global tier multiplier cannot change the ranking`).

**Deferrable work drops the session entirely.** `planTurn` normally weighs staying
against moving (see section 8); for $t \ne \text{standard}$ it does not even ask. A
batch job is not a conversation, there is no warm cache to defend, and keeping the
session model would stop the router ever reaching the cheaper tier. Swap reason
`deferred`.

## 6. The deferrable queue: *when* to spend

Section 5 decides *where* a turn goes. It cannot decide *when*, and for deferrable
work the when is the whole saving. `router queue` is that half: a durable
append-only queue (`data/queue.ndjson`, the same lock-and-fold design as the spend
ledger) plus a pure scheduling policy in `src/queue.zig`.

A job carries the tier it was deferred to and an optional deadline. The policy is a
single function, `routeFor(job, now, cfg)`:

$$
\text{tier} =
\begin{cases}
t_{\text{job}} & t_{\text{job}} \in \{\text{standard}, \text{flex}\} \\[2pt]
\text{batch} & t_{\text{job}} = \text{batch} \ \wedge\ \text{inWindow}(now) \\[2pt]
\text{flex} & t_{\text{job}} = \text{batch} \ \wedge\ \text{urgent}(job, now) \\[2pt]
\text{hold} & \text{otherwise}
\end{cases}
$$

with the window in **local** hours (UTC + `utc_offset_hours`; the engine has no
timezone database) and urgency defined by head-room:

$$
\text{urgent}(job, now) \iff
now + \underbrace{\text{secondsUntilWindow}(now)}_{\text{wait}} + \text{slack}
\ge \text{deadline}
$$

That last inequality is the only interesting line here, and it is the same idea as
expiry-first one level up: **a deadline beats a discount.** Waiting for a window
only pays if the result still lands in time, so a job that cannot afford the wait is
promoted to a tier that runs immediately. Half price on work that arrives too late
is not a saving.

`plan()` then prices both sides with the real `policy.pick`: the deferred pick (best
model at the tier it will run at) against the interactive pick (best model at
standard prices). The difference is the saving, so `router queue list` reports a
number computed the same way the router routes, not a second estimate.

**Job ids are assigned under the append lock**, not by the caller. Ids derived from
the task text collide when the same text is queued twice in the same second, and a
duplicate id makes the fold apply one job's state to another -- which is exactly how
a 10-job bulk submit first showed up as 3 jobs. Each append adds one line, so the
line count is a sequence number that is unique for as long as the lock is held.

## 7. Functions

| function | file | what |
|---|---|---|
| `classify(text) -> TaskClass` | `src/core.zig` | keyword classifier, no tokens |
| `barFor(class, reg) -> u8` | `src/policy.zig` | capability bar for a class |
| `cashCost(m, est) -> f64` | `src/policy.zig` | $\frac{t_{\text{in}}p_{\text{in}} + t_{\text{out}}p_{\text{out}}}{10^6}$ |
| `tieredCashCost(m, est, mul) -> f64` | `src/policy.zig` | `cashCost` after the tier multiplier |
| `lambda(b, st, now, ov) -> f64` | `src/policy.zig` | heuristic shadow price |
| `lambdaOf(..., lset) -> f64` | `src/policy.zig` | dual value if fresh, else heuristic |
| `viable(b, st) -> bool` | `src/policy.zig` | bucket not exhausted |
| `effectiveCost(m, lambda, est, mul) -> Usd` | `src/policy.zig` | $c_m = p_m\tau\lambda$, typed |
| `tierMultiplier(provider, tier) -> f64` | `src/catalog.zig` | $\tau$: 1.0 unless the provider offers the tier |
| `ranked(...) -> []Choice` | `src/policy.zig` | viable and $\ge$ bar, sorted by $c_m$ |
| `pick(...) -> ?Choice` | `src/policy.zig` | `ranked()[0]` |
| `rebalance(...) -> RebReport` | `src/policy.zig` | dual ascent -> $\pi$ |
| `utilization(...)`, `warnLevel(...)` | `src/policy.zig` | quota meter + warnings |
| `routeFor(job, now, cfg) -> ?Route` | `src/queue.zig` | which tier a queued job runs at, or hold |
| `inWindow(...)`, `secondsUntilWindow(...)` | `src/queue.zig` | the off-peak window, in local hours |
| `urgent(job, now, cfg) -> bool` | `src/queue.zig` | whether waiting would eat the deadline |
| `plan(...) -> Plan` | `src/queue.zig` | what may be dispatched now, and what it saves |
| `addJob(...) -> []const u8` | `src/queue.zig` | append a job, assigning its id under the lock |
| `load(...) -> []Job` | `src/queue.zig` | fold the queue log into the current view |

## 8. The session: cheapest wins, with a cache exemption

A stateless API sends the whole conversation on every request, so *every request
is a turn boundary* -- a swap between turns is seamless because the history is
resent. `data/session.json` records the model in use, and `planTurn` decides
whether to stay on it.

**The default is the cheapest candidate. There is no loyalty to the session
model.** Staying is right only when it is genuinely cheaper, and there are exactly
two reasons it can be:

1. **The prefix is already warm.** A cache read is cheaper than re-prefilling, so
   the session model's next turn is priced at `cache_read` while any rival must pay
   for the whole prompt again. This is the `cache_value` comparison.
2. **The session model is simply the cheapest anyway** -- in which case there is
   nothing to decide.

For a model that does not cache, both sides of that comparison are full price, so
it reduces to a plain price comparison and the cheapest candidate wins. A credit
that has started to drain is the case that matters: `lambda` rises toward 1, the
session model stops being free, and holding it out of habit spends money that did
not need spending.

$$
\text{action} =
\begin{cases}
\textbf{keep} & \text{viable, } \mathrm{util}_j < \theta_{\text{drain}},\ \text{and }
   \text{cost}(\text{session, warm}) \le \text{cost}(\text{best rival, cold})\\[2pt]
\textbf{swap} & \text{otherwise: take the best model that clears the bar}
\end{cases}
$$

with $\theta_{\text{drain}} = 90\%$ (`drain_threshold`). Warnings fire at the
`warn_thresholds` crossings (50 / 75 / 85 %) so you see a limit coming before it
bites.

| swap reason | meaning |
|---|---|
| `new_session` | no current model; this pick starts the session |
| `draining` | current model's bucket crossed $\theta_{\text{drain}}$ |
| `exhausted` | current model's bucket is fully spent (no longer viable) |
| `below_bar` | current model no longer clears the capability bar for this class |
| `unavailable` | current model is gone from the catalog |
| `cache_cold` | session was idle longer than the prompt cache survives |
| `cache_value` | a cold rival is cheaper even after paying to re-prefill it |
| `cheaper` | no cache to protect, and a rival is simply cheaper |
| `deferred` | the turn is deferrable, so affinity was dropped to reach the tier |

**The honest caveat:** for a model with no prompt cache there is no hysteresis, so
a rival that is cheaper by a hair wins. Prices are static, so this does not
thrash, but it does mean the router will happily move for a rounding difference.
A minimum-saving threshold would fix that if it ever matters; it is not in.

Two safety properties:

- **Never fail a turn.** If nothing else clears the bar, the router *keeps* the
  current model rather than returning nothing.
- **A pin beats the session.** A user-chosen model (see [CLI](cli.md#picking-a-model))
  is honoured ahead of the session, and still falls back if its budget is exhausted.

Provider rate-limit headers (`X-RateLimit-Remaining`, `-Reset`) are observed
after each call and stored in the ledger, which is what makes utilisation -- and
therefore `draining` -- trustworthy for request-limited buckets.

## 9. Types and purity

The policy layer is deliberately pure: total functions over immutable inputs
(`models`, `registry`, `ledger`, `clock`), no globals, no IO, no allocation in the
hot path. Money is wrapped in a typed `Usd` so the compiler refuses to add a price
to a token count. Enums are exhaustive -- every `switch` covers all cases, the way
a functional language would force.
