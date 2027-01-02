# router

[![docs](https://github.com/cjs675/routerctl/actions/workflows/docs.yml/badge.svg)](https://cjs675.github.io/routerctl/)
[![CI](https://github.com/cjs675/routerctl/actions/workflows/test.yml/badge.svg)](https://github.com/cjs675/routerctl/actions/workflows/test.yml)
[![license](https://img.shields.io/badge/license-MIT-blue.svg)](https://github.com/cjs675/routerctl/blob/main/LICENSE)

Spend-aware, **expiry-first** model router and local proxy control plane for LLM clients. Native Zig 0.17 core with subgradient LP dual solver, OpenAI-compatible LiteLLM bridge, and truecolor terminal UI.

Source: [github.com/cjs675/routerctl](https://github.com/cjs675/routerctl) · License: MIT

<div class="doc-nav-bar">
  <a href="index.html"><strong>Home</strong></a> ·
  <a href="design/"><strong>Math Models & Design</strong></a> ·
  <a href="perf/"><strong>Performance</strong></a> ·
  <a href="bridge/"><strong>LiteLLM Bridge</strong></a> ·
  <a href="cli/"><strong>CLI Reference</strong></a>
</div>

## Mathematical Routing Models

The engine formulates model selection as a **min-cost allocation linear program (LP)** with budget constraints, solved in Zig with zero token cost.

### 1. Primal Problem: Min-Cost Cash Allocation

Let $x_{k,m} \ge 0$ be the workload of class $k$ routed to model $m$, $p_m$ unit price, $b(m)$ funding bucket, $B_j$ remaining budget of bucket $j$, $D_k$ demand of class $k$, and $\mathcal{C}$ the set of real cash buckets:

$$
\begin{aligned}
\min_{x \ge 0}\quad
   & \sum_{k}\sum_{m \in \mathcal{C}} x_{k,m}\, p_m
   & & \text{(minimize real cash spent)} \\[4pt]
\text{s.t.}\quad
   & \sum_m x_{k,m} = D_k && \forall k \quad (\text{demand dual } v_k)\\[4pt]
   & \sum_k \sum_{m:\,b(m)=j} x_{k,m}\, p_m \;\le\; B_j && \forall j \quad (\text{budget dual } \pi_j)
\end{aligned}
$$

### 2. Dual Formulation & Shadow Prices ($\lambda$)

Attaching multipliers $\pi_j, v_k \ge 0$ and taking the dual:

$$
\max_{v,\pi \ge 0}\ \ \sum_k D_k v_k - \sum_j B_j \pi_j
\qquad \text{s.t.} \qquad
v_k \le p_m\big(\mathbb{1}[\text{cash}] + \pi_{b(m)}\big)\quad \forall k, m
$$

The budget dual multiplier $\pi_j$ is the **shadow price** of bucket $j$:

$$
\boxed{\;\pi_j \;=\; \frac{\partial}{\partial B_j}\Big(\min \text{cash spend}\Big)\;}
$$

Every bucket is scored with effective weight $\lambda_j$:

$$
\boxed{\;\lambda_j = \mathbb{1}[\text{cash}(j)] + \pi_j, \qquad c_m = p_m \cdot \tau_{p(m)}(t) \cdot \lambda_{b(m)}\;}
$$

### 3. Proof of Expiry-First via Complementary Slackness

$$
\pi_j\Big(B_j - \textstyle\sum_{m:\,b(m)=j} x^\star_{k,m} p_m\Big) = 0
\quad\Longrightarrow\quad
\begin{cases}
\text{bucket not fully used} & \Rightarrow \pi_j = 0 \Rightarrow \lambda_j = 0 \Rightarrow \textbf{burn it first}\\[4pt]
\pi_j > 0 & \Rightarrow \text{bucket is exhausted (binding)}
\end{cases}
$$

### 4. Dual Ascent Subgradient Iteration (`router rebalance`)

$$
\pi_j^{(t+1)} \;=\; \max\Big(0,\; \pi_j^{(t)} + \alpha_t \big(u_j^{(t)} - B_j\big)\Big)
$$

with primal routing spend $u_j^{(t)} = \sum_k D_k p_{m_k^\star} \mathbb{1}[b(m_k^\star)=j]$.

See [Math Models & Design](design.md) for complete proofs, tier discount factors, cache pricing, and convergence proofs.

## Quick Start

```bash
uv pip install "litellm[proxy]"     # 1. install transport that talks to providers
./routerctl install                 # 2. put routerctl and router on PATH (once)
routerctl                           # 3. launch proxy + fullscreen dashboard
```

Talk to the router in interactive mode:

```bash
routerctl chat                      # open shell directly (or press 's' in dashboard)
```

Point external tools (OpenCode, Codex, curl) at the local proxy:

```bash
export OPENAI_BASE_URL="$(routerctl clients --json | jq -r .base_url)"
export OPENAI_API_KEY="${LITELLM_MASTER_KEY}"   # see: routerctl clients
```

## Commands & Binaries

| Command | Purpose |
| --- | --- |
| `routerctl` | Build engine, start proxy in background, and open fullscreen dashboard |
| `routerctl chat` | Open interactive routing shell (`s` hotkey in dashboard) |
| `routerctl pick` | Interactive provider & model picker (`Enter` pins, `u` unpins) |
| `routerctl doctor` | Diagnostic preflight check for credentials and proxy readiness (`--json`) |
| `routerctl clients` | Connection parameters for external clients (`opencode`, `codex`, curl) |
| `routerctl ledger` | Budget balances, spend meters, and computed shadow prices $\lambda$ (`--json`) |
| `routerctl ensure` | Idempotent start/ready check for scripts/automation (`--json`) |
| `routerctl unpin` | Clear pinned model non-interactively (`--json`) |
| `routerctl down` | Stop proxy and background daemon (`--json`) |
| `router pick "<prompt>"` | Query routing decision engine directly |
| `router backtest` | Replay traces to benchmark cash spend across policies |
| `router queue` | Dispatch deferrable batch/flex jobs |

## Configuration

Credentials live in `.env` at the repo root (git-ignored):

```env
OPENROUTER_API_KEY=sk-or-v1-...
BEDROCK_CREDIT_KEY=...
ALIBABA_API_KEY=...
LITELLM_MASTER_KEY=sk-routerctl-local
```

Check configuration and proxy health anytime:

```bash
routerctl doctor                    # human readable diagnostics
routerctl doctor --json             # automation/CI preflight check
```

## Budgets & Shadow Prices ($\lambda$)

Every budget is a different kind of money with a mathematically computed shadow price $\lambda$:

| Provider | Kind | Amount | Expiry | Shadow Price ($\lambda$) |
| --- | --- | ---: | --- | --- |
| OpenRouter `:free` | rate-limited quota | -- | daily reset | ~0 |
| Alibaba (Qwen) | prepaid credit | \$90 | **90 days** | 0 if we'd waste it |
| Copilot Pro | subscription | -- | monthly | ~0 |
| Bedrock native | prepaid credit | \$100 | 2027-07-01 | 0 if we'd waste it |
| GCP -> Vertex | prepaid credit | ~\$80 | ? | 0 if we'd waste it |
| Azure (students) | prepaid credit | \$100 | ? | 0 if we'd waste it |
| OpenRouter cash | **real money** | ~\$4 | never | 1 |

A naive `min($/token)` sorter burns your cash and lets expiring credits rot. The $\lambda$ column is computed by the dual ascent solver to ensure expiring credits are consumed first.

## Deferrable Work: Flex and Batch

Work that can wait -- overnight jobs, bulk summaries, test triage -- can go to a provider's flex/batch tier for half price:

```bash
router pick "summarise every open issue" --tier flex
```

The discount is applied **per provider**: only providers offering the tier receive the multiplier, allowing flex-capable models to overtake rivals. On the reference trace, flex routing cuts spend from \$0.1419 to **\$0.0710** (-50.0%).

```bash
router queue add "summarise every open issue" --tier batch
router queue list                     # held: deferring saves $0.070970
python3 tools/queue_run.py --dry-run   # drain queue
```

## Architecture

```
                 your tools (opencode, IDE, curl)
                              |  OpenAI-compatible
                              v
              +-----------------------------------+
              |  LiteLLM proxy   (:4000)          |   transport: auth, SSE,
              |  pre-call hook --------------+    |   retries, 66 deployments
              |  success hook -----------+   |    |
              +--------------------------+---+----+
                                         |   |  `router pick --json`
                                         |   v
              +--------------------------+--------+
              |  router (Zig) -- policy brain      |
              |  classify -> bar -> effective cost  |
              |  ledger - shadow prices (LP dual) |
              +-----------------------------------+
```

- **`router` (Zig)** -- the *policy brain*: pure, tested decision logic and shadow-price solver.
- **LiteLLM** -- the *transport*: an OpenAI-compatible endpoint that streams to the providers.
- **`routerctl`** -- the *control plane*: one command, manages the proxy, fullscreen dashboard and shell.

## Documentation

- **[Math Models & Design](design.md)** -- complete LP formulation, dual ascent algorithm, and proofs.
- **[Performance](perf.md)** -- hot-path benchmarks and backtest trace evaluations.
- **[LiteLLM Bridge](bridge.md)** -- reverse proxy integration, pre-call routing hook, and fail-open.
- **[CLI Reference](cli.md)** -- complete reference for all `routerctl` and `router` commands.
