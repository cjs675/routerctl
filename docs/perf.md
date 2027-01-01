# Performance

Where the real costs are, measured rather than guessed. Re-run any time:

```bash
zig build -Doptimize=ReleaseSafe
python3 bench/hotpath.py
```

## The hot path

Every inference request touches the brain **twice**: the pre-call hook spawns
`router pick`, and the success hook spawns `router record`. Both are on the
critical path.

Measured on this machine (`bench/hotpath.py`):

| call | p50 | p95 | notes |
|---|---|---|---|
| `router pick` (subprocess) | 2.78 ms | 3.73 ms | the whole cost is fork/exec + JSON; the Zig work is microseconds |
| `router head` (subprocess) | 2.81 ms | 4.69 ms | same engine, no ledger write |
| `router record`, ledger n=0 | 2.71 ms | 8.76 ms | |
| `router record`, ledger n=1000 | 4.48 ms | 12.08 ms | rewriting the file |
| `router record`, ledger n=5000 | 7.10 ms | 7.86 ms | **O(n) per request** |

So the brain adds ~**5.5 ms per request** today, and one of those two calls gets
slower as your ledger grows.

## P0 — correctness, before cleverness

These are bugs, not micro-optimisations.

### 1. The ledger loses writes under concurrency

`router record` is a read-modify-write of one JSON file. 64 parallel records
produced **63 events** — one lost update. Concurrent inference would silently
undercount spend, which is exactly the signal λ and the expiry logic depend on.

**Fix:** make it append-only. One line per event
(`data/events.ndjson`) or SQLite in WAL mode. Appending is O(1), needs no lock,
and never loses a record. Compaction folds the log into the per-bucket totals
periodically.

### 2. The hook blocks the proxy's event loop

`custom_callbacks.py` calls `subprocess.run(...)` inside `async def
async_pre_call_hook`. That blocks the whole asyncio loop, so under concurrency
the hooks **serialise** — N in-flight requests queue behind one another.

**Fix (cheap):** `asyncio.create_subprocess_exec`. **Fix (right):** see #3.

### 3. Kill the spawn: bridge in-process

The 2.78 ms is almost entirely process creation. Two ways out:

- **FFI** — build the policy as a shared library (`zig build -Dshared`,
  exporting a `router_pick` C ABI), load it with `ctypes` in the hook. Takes the
  cost to ~microseconds and removes the event-loop problem entirely.
- **Daemon + Unix socket** — `router serve --socket .run/router.sock`, hook talks
  UDS. Keeps process isolation, still ~50–100 µs.

FFI is the highest-ROI change in this document: it deletes the per-request
subprocess *and* fixes the concurrency serialisation in one move.

## P1 — where the money is

### 4. Cache-aware routing

Prompt caching is the single biggest untapped saving: cached input typically
costs **10–50 %** of normal input depending on provider, and long coding sessions
are mostly repeated prefix. Today we switch models whenever λ shifts — which
**destroys the cache** and pays full input price again.

Session affinity already keeps us on one model; make it *explicitly*
cache-preserving: treat "cache is warm here" as a cost term, so a model must be
cheaper by more than the cache loss before we move.

### 5. Batch / flex scheduling

Flex and batch tiers run ~**50 % cheaper**. Deferrable work (overnight jobs, bulk
summaries, test triage) should be *time-shifted* to them. That needs a queue and
a scheduler — but it halves the cost of everything that isn't interactive.

### 6. Cascade with verification

Try the cheap tier, verify cheaply, escalate only on failure. Converts a
frontier-model bill on hard tasks into "cheap model + rare escalation".

## P2 — make progress measurable

### 7. Backtest harness

Record real routing traces and replay them offline, comparing policies: heuristic
λ vs LP dual, single model vs cascade, greedy vs cache-aware. Without this,
every change above is an argument rather than a measurement. Cheap to build, and
it is what turns the λ work into an engineering discipline.

### 8. Measure capability instead of curating it

`capability` is hand-assigned today. An eval loop scoring models per task class on
your own prompts replaces a guess with a number — the missing half of the market
described in [CLI](cli.md) (supply without a quality signal).

## P3 — scale

| idea | win |
|---|---|
| **Hedged requests** — fire the cheap tier to two providers, take the first | p99 latency for `trivial`/`code` |
| **Multi-tenant fair queuing** — per-user budgets, max-min fairness | many users, one proxy |
| **OTel tracing per decision** — why *this* model, at *this* λ | debuggability at scale |
| **Candidate indexing in Zig** — partition by bar, SIMD price compare | only matters past ~10k models; today the scan is ~µs |

## Suggested order

```
1. append-only ledger        (bug: lost writes, O(n) writes)
2. FFI bridge                (deletes 2.78ms/request + event-loop blocking)
3. cache-aware routing       (biggest real-money saving)
4. backtest harness          (makes 3 measurable)
5. flex/batch scheduler      (~50% off deferrable work)
```
