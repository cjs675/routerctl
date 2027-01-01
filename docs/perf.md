# Performance

Where the real costs are, measured rather than guessed. Re-run any time:

```bash
zig build -Doptimize=ReleaseSafe
python3 bench/hotpath.py
```

To reproduce the policy numbers below, generate the trace first: it is synthetic
and committed as a generator rather than as data, so a clean checkout can still
reproduce every figure.

```bash
python3 bench/trace.py        # writes the synthetic demand trace to data/log.ndjson
router backtest               # then replay it
```

## The hot path

Every inference request touches the brain **twice**: the pre-call hook spawns
`router pick`, and the success hook spawns `router record`. Both are on the
critical path.

Measured on this machine (`bench/hotpath.py`):

| call | p50 | p95 | notes |
|---|---|---|---|
| `router pick` (subprocess) | 2.64 ms | 3.55 ms | the whole cost is fork/exec + JSON; the Zig work is microseconds |
| `router head` (subprocess) | 2.52 ms | 2.65 ms | same engine |
| `router record`, log n=0 | 2.61 ms | 2.73 ms | append-only |
| `router record`, log n=1000 | 2.60 ms | 2.71 ms | **flat** |
| `router record`, log n=10000 | 2.61 ms | 2.78 ms | **flat** |

So the brain adds ~**5.2 ms per request**, and -- since the ledger became
append-only -- that no longer degrades as history accumulates. It is all process
spawn; see P0 #3.

Re-measured after the per-provider tier change (which adds one hash lookup per
candidate inside `ranked`): `pick` p50 **2.70 ms**, `head` **2.57 ms**, `record`
flat at 2.57-2.64 ms, 64/64 concurrent records. Unchanged within run-to-run noise,
because the cost is process spawn and not the model scan.

## P0 -- correctness, before cleverness

These are bugs, not micro-optimisations.

### 1. ~~The ledger loses writes under concurrency~~ -- **done**

`router record` was a read-modify-write of one JSON file: 64 parallel records
produced **63 events**, silently undercounting the spend that lambda and the expiry
logic depend on.

It is now an **append-only log** (`data/log.ndjson`). `record` / `observe` append
one line under an exclusive file lock, and the view the policy consumes is *folded
from the log* on read. Before -> after:

| | before | after |
|---|---|---|
| `record` @ n=0 | 2.71 ms | 2.61 ms |
| `record` @ n=1000 | 4.48 ms | **2.60 ms** |
| `record` @ n=5000 | 7.10 ms | **2.61 ms** |
| 64 concurrent `record`s | 63/64 (**1 lost**) | **64/64** |

A pre-existing `data/ledger.json` is migrated into the log once, on first read.

**Compaction.** `router compact` folds events older than the retention window into
`data/ledger.snapshot.json` and drops them from the log -- under the same lock
writers take, so a concurrent `record` cannot be lost mid-compaction. Totals are
unchanged by construction (a test asserts exactly that). Measured on a synthetic
20 000-event log:

| | before | after |
|---|---|---|
| log lines | 20,001 | 1 |
| `router ledger` p50 | 126.4 ms | 10.0 ms |

**12.6x faster reads, identical totals.**

### 2. ~~The hook blocks the proxy's event loop~~ -- **fixed**

`custom_callbacks.py` called `subprocess.run(...)` inside `async def
async_pre_call_hook`, which blocked the whole asyncio loop -- so under concurrency
the hooks **serialised**, queueing N in-flight requests behind one another.

The hooks now `await asyncio.create_subprocess_exec(...)`. What remains is the
spawn itself, which #3 removes.

### 3. ~~Kill the spawn~~ - **done, via a daemon**

The ~2.6 ms was almost entirely process creation. The fix is `router serve`: a
daemon on a Unix socket that keeps the catalog, registry and provider profile
resident and answers one JSON request per connection.

Measured, 400 calls each, release build:

| | p50 | p95 |
|---|---|---|
| socket | **0.146 ms** | 0.359 ms |
| subprocess | 2.603 ms | 2.869 ms |

**17.8x faster.** The hook prefers the socket and falls back to spawning when the
daemon is not running, so nothing breaks without it. `routerctl` starts and stops
it alongside the proxy.

The daemon was chosen over FFI deliberately: both remove the spawn, but the daemon
also gives a single writer (so no lock contention on the log), needs no
shared-library lifetime management, and restarts trivially. FFI would save a
further ~0.1 ms, which is noise beside a multi-second model call.

## P1 -- where the money is

### 4. Cache-aware routing - **done**

Prompt caching is a large saving: cached input typically costs **10-50 %** of
normal input, and long coding sessions are mostly repeated prefix. Switching models
destroys that cache and re-pays full input price for the whole prompt.

Nothing is cached here. The KV sits at the provider; our job is to stop throwing it
away and to price throwing it away correctly. There is no cache server, and none is
wanted.

Three parts, all now in place:

- **Affinity** keeps the same model across a conversation, which preserves the cache.
- **Affinity expires** (`cache_ttl_seconds`, default 300 s) - past the cache TTL
  there is nothing to preserve, so we take the cheapest capable model instead of
  defending a cold prefix. Swap reason `cache_cold`.
- **A warm cache is worth something, but not anything.** With a per-model
  `cache_read` ratio, the router compares staying (prefix billed at the cached
  rate) against moving (prefix re-paid at full price) and moves only when a cold
  rival is cheaper anyway. Swap reason `cache_value`.

Cache hits are **observed** rather than assumed: the hooks record how many input
tokens the provider billed as a cache read, and `router ledger` reports it:

```
cache: 9000 of 20000 input tokens served from cache (45.0%)
```

### 5. Batch / flex scheduling - routing half **done**

Flex and batch tiers run ~**50 % cheaper**, so deferrable work (overnight jobs,
bulk summaries, test triage) should be *time-shifted* to them.

**The design point that makes or breaks this: the multiplier must be per-provider.**
Scaling every candidate by the same factor leaves the argmin exactly where it was,
so a **global** tier multiplier is a **no-op for routing** -- it would only shrink
the number we print, i.e. a saving we could not actually buy. So flex capability is
declared per provider (`providers.<name>.flex` in `catalog/buckets.json`), and only
a provider that really offers the tier is discounted. That is what lets a
flex-capable model overtake a cheaper rival that has no flex tier, and what stops
the router from pricing a discount it cannot purchase.

The routing half is in: per-provider capability, plus a `--tier` path through
`pick`, the daemon and the backtest. Measured with `router backtest` over the
reproducible synthetic trace (`python3 bench/trace.py`: 10 requests, 6 code /
2 hard / 2 plan, 40k in / 1.5k out):

| tier | session policy | delta |
|---|---|---|
| standard | $0.1419 | -- |
| flex | **$0.0710** | **-50.0%** |
| batch | $0.0710 | -50.0% |

Per provider, standard -> flex:

| provider | standard | flex | delta | tier |
|---|---|---|---|---|
| bedrock | $0.1217 | $0.0710 | -41.7% | flex |
| alibaba | $0.0202 | $0.0000 | -100.0% | no flex |

Two things are worth reading out of that table.

- The two `hard` turns are where the **routing actually changed**: they sat on
  `alibaba/qwen3-235b-a22b` at standard (cheaper at list price) and move to
  `bedrock/qwen.qwen3-235b-a22b-2507-v1:0` at flex. That is the per-provider rule
  doing work, not accounting.
- Alibaba's spend does not halve, it goes to **zero** -- Alibaba has no flex tier
  here, so the router moves the work instead of pretending to discount it. Bedrock's
  own spend falls 41.7 % rather than 50 % because it absorbed those dearer turns.

The standard rows are **byte-identical** before and after the change (session:
10 turns / 2 switches / $0.1419 / 280000 cached), which is the regression check --
asking for no tier changes nothing. Reproduce both:

```bash
zig build -Doptimize=ReleaseSafe
python3 bench/trace.py
router backtest                 # standard, the regression baseline
router backtest --tier flex     # the deferrable tier
```

Not done: the **queue**. Time-shifting means holding deferrable work and
dispatching it to the provider's async batch endpoint. What is in place is the
pricing and routing half, which is what makes a queue worth building -- a queue
that dispatched to the wrong model would not save the 50 %.

### 6. Cascade with verification

Try the cheap tier, verify cheaply, escalate only on failure. Converts a
frontier-model bill on hard tasks into "cheap model + rare escalation".

## P2 -- make progress measurable

### 7. Backtest harness - **done**

`router backtest` replays the recorded log through each policy and reports what the
same demand would have cost, so a routing change can be measured instead of argued.
It drives the real `planTurn`/`pick`, so the numbers describe the shipping policy
rather than a copy of it.

```
BACKTEST over 10 recorded request(s)
  policy       turns  switches   cost (list)    cached
  session         10         2   $   0.1419    280000
  greedy          10         2   $   0.1419    280000  +0.0%
  cascade         10         2   $   0.2721    280000  +91.7%
  head            10         0   $   0.4750    360000  +234.6%
```

Scope: list price, credits not modelled, so it isolates routing and cache effects.

The `cascade` policy (cheap first, escalate on failure) is included, and it is
**instructive that it loses**:

```
  session         10         2   $   0.1419    280000
  greedy          10         2   $   0.1419    280000   +0.0%
  cascade         10         2   $   0.2721    280000  +91.7%
  head            10         0   $   0.4750    360000  +234.6%
```

Escalating costs more than picking once, because a model that only just clears the
bar fails often enough that the retry - an order of magnitude dearer - dominates.
Cascades pay when the cheap tier's success rate is high; here it is not. The
success model is a single function (`successProb`) so this conclusion is only ever
as good as that assumption, which is the honest caveat.

### 8. Measure capability instead of curating it

`capability` is hand-assigned today. An eval loop scoring models per task class on
your own prompts replaces a guess with a number -- the missing half of the market
described in [CLI](cli.md) (supply without a quality signal).

## P3 -- scale

| idea | win |
|---|---|
| **Hedged requests** -- fire the cheap tier to two providers, take the first | p99 latency for `trivial`/`code` |
| **Multi-tenant fair queuing** -- per-user budgets, max-min fairness | many users, one proxy |
| **OTel tracing per decision** -- why *this* model, at *this* lambda | debuggability at scale |
| **Candidate indexing in Zig** -- partition by bar, SIMD price compare | only matters past ~10k models; today the scan is ~us |

## Suggested order

```
1. ~~append-only ledger~~   (done: 64/64 concurrent, flat writes)
2. ~~daemon bridge~~         (done: 0.146ms vs 2.603ms, 17.8x)
3. cache-aware routing       (biggest real-money saving)
4. backtest harness          (makes 3 measurable)
5. flex/batch scheduler      (routing done: -50.0%; the queue is next)
```
