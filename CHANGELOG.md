# Changelog

Notable changes, newest first. This project has no version numbers yet, so
changes are grouped by milestone rather than by release. The final section,
"Picking this up", is the state-of-the-world summary.

---

## [Unreleased]

### Added

- **Backtest harness** (`router backtest`). Replays the recorded log as a demand
  trace through each policy and reports what the same demand would have cost. It
  drives the real `planTurn`/`pick`, so the numbers describe the shipping policy
  rather than a copy of it. List price, credits not modelled.
- **`cascade` policy** in the backtest (cheap first, escalate on failure), with a
  single tunable `successProb(cap, bar)` function. Result: it **loses** (see below).
- `bench/hotpath.py`, a micro-benchmark of the hook's hot path.
- `docs/perf.md`, a measured optimisation roadmap with before/after numbers.

### Fixed

- `src/tests.zig` did not import `backtest.zig`, so its tests were silently not
  running.

### Known result worth keeping

Backtest over a synthetic 10-request coding trace:

```
  policy       turns  switches   cost (list)    cached
  session         10         2   $   0.0455    280000
  greedy          10         2   $   0.0455    280000   +0.0%
  cascade         10         2   $   0.0942    280000   +107.3%
  head            10         0   $   0.4405    320000   +868.8%
```

- Always using the frontier model costs about **9.7x** the router.
- Cascading costs **more** than picking once: a model that only just clears the
  bar fails often enough that the retry dominates.

---

## Cache-aware routing

### Added

- `Model.cache_read` (fraction of input price for cached tokens; 1.0 = no caching)
  and `Event.cached_tok`. The generator emits `cache_read` for 21 models.
- Session affinity now **expires** with the prompt cache
  (`Registry.cache_ttl_seconds`, default 300s). Past the TTL there is nothing to
  preserve, so the cheapest capable model wins. Swap reason `cache_cold`.
- **Switch penalty**: staying bills the prefix at the cached rate, moving re-pays it
  in full, so the router only moves when a cold rival is cheaper anyway. Swap reason
  `cache_value`.
- Cache hits are **observed**, not assumed: the hooks read
  `prompt_tokens_details.cached_tokens` (OpenAI style) or `cache_read_input_tokens`
  (Anthropic style); `router ledger` reports the hit rate.

### Notes

- Nothing is cached locally. The KV lives at the provider; this project's job is to
  stop throwing it away and to price throwing it away correctly. No cache server.

---

## Performance work

### Added

- **Append-only ledger** (`data/log.ndjson`). `record`/`observe` append one line
  under an exclusive file lock; the policy's view is folded on read. A pre-existing
  `data/ledger.json` is migrated once.
- **`router compact`** folds events older than the retention window into
  `data/ledger.snapshot.json`, keeping reads small.
- **`router serve`**, a daemon on `.run/router.sock`, managed by `routerctl`.

### Changed

- The LiteLLM hooks `await asyncio.create_subprocess_exec` rather than blocking the
  event loop with `subprocess.run`, and prefer the daemon socket over spawning.
- `router record` / `observe` no longer read the log at all.

### Fixed

- **Ledger race.** `record` was a read-modify-write of one JSON file: 64 parallel
  records produced 63 events, silently undercounting spend. Now 64/64.
- **Live Bedrock price cache** no longer stores failures, which would have poisoned
  it so a later run *with* credentials still got nothing.

### Measured

| | before | after |
|---|---|---|
| 64 concurrent `record` | 63/64 (1 lost) | 64/64 |
| `record` @ n=1000 | 4.48 ms | 2.60 ms (flat to n=10000) |
| `router ledger`, 20k-event log | 126.4 ms | 10.0 ms (after compaction) |
| hook call: subprocess vs socket | 2.603 ms | **0.146 ms** (17.8x) |

---

## Tailoring: providers, profiles and clients

### Added

- **Provider profile** (`data/profile.json`, `routerctl setup`). Which providers you
  actually have. Applied in the picker, the engine *and* the LiteLLM hook, so you
  cannot be routed to a provider you do not have. Unselected providers stay visible
  but greyed out.
- **Interactive model picker** (`routerctl pick`, `/model`), with a hidden API-key
  prompt written to `.env`, and pinning (`router pin` / `unpin`, `data/pin.json`).
- **Manual model entry** for providers with no catalog (Azure deployments, Copilot),
  recorded in `catalog/manual.json`.
- **`routerctl clients`** to point opencode/codex/agy at the proxy, marking each
  instruction verified or explicitly unverified.
- `router session` / `newsession` and `/session` / `/new` in the shell.

### Fixed

- **Arrow keys never worked in the picker.** `curses` returns the raw `ESC [ B`
  bytes here (terminfo does not translate them, and `keypad(True)` does not help),
  which the ESC handler read as "cancel". Now decoded explicitly.

---

## Correctness fixes

### Changed

- **Bedrock OpenAI GPT-5.x/6.x are Marketplace-billed, not credit-covered.** They
  were in the credit bucket; 8 models moved to `bedrock_spend` (real money).
  `gpt-oss` correctly stays credit-covered.
- **`head_bar` 90 -> 88.** With the GPT models moved out, no credit-covered model
  cleared 90, so the head would have fallen through to a real-money model. 88 keeps
  it inside the credit-covered frontier tier and at or above every class bar.

### Fixed

- `tools/build_catalog.py` no longer rewrites the hand-authored `catalog/buckets.json`.
- `litellm/.env.example` was being swallowed by the `.env.*` gitignore rule, so the
  quickstart's `cp` would have failed.

---

## Documentation, tooling and hygiene

### Added

- **Docs site** at https://cjs675.github.io/routerctl/ - MkDocs Material, MathJax
  for the LP maths, deployed by GitHub Actions to Pages.
- **Get-started section** in the README and the docs home: three commands.
- This changelog.

### Changed

- **ASCII only.** No emojis or typographic characters anywhere: replies, files,
  labels, config. The picker's labels shipped emoji before this.

### Removed

- Untracked `.zig-cache/`, `zig-out/` and a 531 KB misnamed `cli.ts` binary.
- Replaced the original static, hand-typed `HEAD_CHAIN` with a generated catalog.

---

## The initial engine

A spend-aware, expiry-first router. Every provider budget is a bucket with a
funding `kind`, and the router prices each with a **shadow price** (lambda): the
dual of a min-cost allocation LP, solved by subgradient dual ascent
(`router rebalance`). Complementary slackness derives the expiry-first rule.

- `src/core.zig` classifier, `src/policy.zig` lambda/effective cost/bars/ranked/
  pick/rebalance, `src/main.zig` CLI.
- `tools/build_catalog.py` fuses live OpenRouter prices, the AWS Price List API and
  a curated capability pool.
- `litellm/` bridge: config generator, pre-call pick hook, usage recording,
  rate-limit observation. Fails open.

---

## Picking this up

### Run it

```bash
zig build -Doptimize=ReleaseSafe     # build (Debug if you omit the flag)
zig build test                       # 31 tests
./routerctl install                  # puts routerctl on PATH
routerctl                            # wizard: providers, key, proxy, shell
./routerctl docs                     # serve the docs locally
```

### Measure before you change it

```bash
zig build -Doptimize=ReleaseSafe     # IMPORTANT: plain `zig build` is Debug and
                                     # makes every timing look 3x worse
python3 bench/hotpath.py             # hot path + concurrency
router backtest                      # policy comparison
```

### How it fits together

- `router` (Zig) decides; LiteLLM transports. The hook asks `router pick` over a
  Unix socket (daemon) or a subprocess (fallback).
- The decision lives in `src/decide.zig`, shared by the CLI and the daemon, so the
  two cannot disagree.
- State is files under `data/`: `profile.json` (your providers), `pin.json`,
  `session.json`, `log.ndjson` (append-only spend), `ledger.snapshot.json`.

### Open items

1. **Flex/batch scheduler.** The last item on the perf roadmap: time-shift
   deferrable, non-interactive work to the ~50 % cheaper tier. `catalog/buckets.json`
   already carries a `tiers` map; the work is per-provider flex capability plus a
   `--tier` path through `pick` and the backtest.
2. **Live Bedrock pricing** is implemented but unvalidated: `aws login` is needed to
   exercise `tools/build_catalog.py --live-bedrock`. Bedrock prices are currently
   static estimates, flagged in output as `! price is ESTIMATED`.
3. **Verify GCP credits apply to Vertex**, not the Gemini Developer API. The router
   assumes Vertex.
4. **Copilot** is listed as a manual provider; there is no official API.

### Things that will bite you

- `zig build` alone is a **Debug** build. Perf numbers taken from it are ~3x off.
- The `edit` tool has been unreliable on `catalog/buckets.json`; patching it with
  Python is a working fallback.
- `routerctl pick` is the *picker*; `zig-out/bin/router pick "task"` is the routing
  decision. Different things, similar names.
