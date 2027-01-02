# Changelog

Notable changes, newest first. Tagged releases use semantic versioning. The final
section, "Picking this up", is retained as a historical development handoff.

---

## [0.2.0] - 2027-01-02

### Added

- **Prebuilt CLI releases.** macOS Intel/Apple Silicon and Linux x86_64/ARM64
  archives bundle the Zig engine; the curl installer, Homebrew formula,
  Debian/Ubuntu packages, and Arch `PKGBUILD` install without a user-installed
  Zig toolchain. LiteLLM remains a separately installed Python dependency.
- **Account-scoped model inventory.** `routerctl models --available` queries
  OpenRouter and Bedrock access for the selected credentials, shows price
  provenance and routing-catalog coverage, and reports unsupported providers
  instead of treating catalog membership as account access.
- **OpenRouter credit polling.** Selected-provider views can show the live
  OpenRouter credit balance with cached polling.

### Fixed

- **`.env` permissions.** `routerctl` now writes `.env` with mode `0600` so saved
  API keys are not group/world-readable.
- **Master key redaction.** Custom `LITELLM_MASTER_KEY` values are no longer echoed
  in `routerctl pick`, `routerctl clients`, or the dashboard connection panel; the
  default `sk-local-dev` is still shown literally.
- **Python tests in CI.** Added a `test` workflow that runs Python compile/unit
  tests and Zig build/tests on push and pull requests.
- **Dead code.** Removed the unused `_points_here()` client helper from `routerctl`.

### Changed

- **A quieter, boutique palette.** Replaced the neon-heavy jobctl-derived themes
  with five editorial themes -- Atelier (default), Gallery, Botanica, Maison and
  Studio -- alongside Terminal. Warm neutrals, one restrained accent per theme,
  and every text role clears 4.5:1 contrast on background and selection.
- **Softer TUI chrome.** Active tabs and chips use accent text on a selection wash
  instead of full-bleed accent fills; pane borders and palette chrome use the
  border role; selected rows drop accent-coloured titles; the ribbon pulse is
  dimmer and the gradient wordmark blends the muted accent and info roles.
- **Docs site and landing page** now wear the same warm ink/paper neutrals and
  muted copper accent via a custom MkDocs stylesheet.

### Added

- **Machine-readable output.** `routerctl status --json`, `routerctl clients --json`,
  `routerctl doctor --json`, `routerctl ledger --json`, `routerctl models --json`, and `routerctl pick --list --json`
  emit JSON for scripts and integrations (no secret values). `routerctl pick --select <ref> --json`
  and `routerctl pick --auto --json` pin/clear non-interactively with JSON responses.
  `routerctl ensure --json`, `routerctl unpin --json`, and `routerctl down --json` provide
  idempotent control commands for automation. JSON payloads carry `schema_version: 1`, status
  reports `ready`/`reasons`, doctor reports readiness/credential checks, and JSON failures return `ok:false` with an error code and stable exit codes; `routerctl queue list --json`
  remains available via the router engine passthrough.
- **Post-pick client guidance.** `routerctl pick` now prints the OpenAI-compatible
  base URL, master key, `model: "auto"` and `routerctl clients` / `--env`
  commands instead of only pointing at `./routerctl`. In the dashboard, pinning a
  model opens a **Use this model** panel (`c` reopens it from any tab) that shows
  the same connection details. `routerctl clients` reports the pinned route, the
  shell gains `/clients`, and `tests/test_routerctl.py` covers the flow.
- **`routerctl upgrade`** (`routerctl upgrade [--check]`): fetches the upstream
  remote, fast-forwards only when the tree is clean and the branch has not
  diverged, lists the new commits, rebuilds the engine when its sources changed,
  regenerates the LiteLLM config when the catalog changed, and warns when a
  running proxy is still on old code.
- **Fullscreen truecolor shader TUI** (`py/routerctl/motion.py`, `py/routerctl/tui.py`),
  modelled on `jobctl` and replacing the old raw `curses` pickers:
  - A 4-row half-block gradient wordmark (`router` / `routerctl`).
  - A live 3D twisted ribbon shader projected onto the 2x4 dot grid of Unicode
    Braille cells (depth lighting, travelling pulse wave, edge fade, signal tint).
  - Double-buffered cell-grid compositor with run-coalesced truecolor ANSI emission
    (zero flicker, zero external dependencies, SSH-safe).
  - Rounded split panes with a live Inspector (side-by-side on wide terminals,
    stacked on narrow ones) showing funding, expiry, shadow price, flex
    eligibility, prompt cache rate, and credential status.
  - `routerctl tui` (aliases: `ui`, `board`): 4-tab live monitor (`Providers`,
    `Models`, `Budgets`, `Queue`) with live theme cycling (`t`), motion toggle
    (`v` or `ROUTERCTL_NO_MOTION=1`), live filtering (`/`), provider toggles,
    model pin/unpin, and a command palette modal (`Ctrl+P` / `:`).
  - `routerctl setup` and `routerctl pick` now run on the same TUI instead of
    plain inverted-video `curses`; setup dims unchecked providers and the picker
    filters in place while toggling providers.
  - Restores raw mode and the alternate screen on `Esc`, `Ctrl-C`, `SIGTERM` and
    terminal resize.
- **A presentation layer** (`py/routerctl/`: `theme`, `render`, `chrome`). Colour,
  layout and framing each have one home instead of being re-invented at every call
  site.
- **Themes.** Six of them: five low-saturation editorial palettes (Atelier
  default, Gallery, Botanica, Maison, Studio) plus Terminal. `routerctl theme
  <name>` persists the choice atomically; truecolor with 256-colour and basic-16
  fallbacks.
- **A board.** Bare `routerctl` now shows what is running, what each credit has
  left, and what deferring the queue would save, instead of dropping you into a
  prompt cold. `routerctl --no-repl` shows it and returns.
- **A command palette** in the shell. `:` lists everything with descriptions;
  `:led` runs `/ledger` when only one command matches.
- **`routerctl ledger`**, rendered from the engine's new `ledger --json`, so the
  budgets view wears the theme and has usage meters.
- **`--color auto|always|never`** and **`--theme <name>`**, as global flags.

### Fixed

- **Colour leaked into pipes.** Colour was hardcoded 4-bit ANSI at every call site
  with no way to turn it off, so `routerctl doctor > file` wrote 12 raw escape
  sequences into the file. Now: `NO_COLOR` is honoured when non-empty, a non-TTY
  stdout is left clean (including `routerctl theme` swatches), `TERM=dumb` is
  respected, `/help` uses the live palette, and `--color=always` overrides all of
  it.
- **`routerctl` never looked in the repo's `.venv`.** `uv pip install
  "litellm[proxy]"` puts the proxy there, but discovery only checked `PATH`, so a
  stale `litellm` elsewhere would win -- or, as here, the install was invisible and
  `doctor` reported it missing. A repo-local `.venv` is now checked first.
- **`routerctl status` said `proxy: down healthy=False`.** It is a table now, and a
  live process that does not answer reads as `degraded` rather than `down`, because
  those are different problems.

### Note

`router pool`, `router backtest` and `router queue` still print the engine's own
plain output. The engine is the scripting surface and stays deliberately colourless;
bringing those three through the control plane's renderer is the remaining work.

### Changed

- **The session default is now the cheapest candidate: no loyalty.** `planTurn`
  used to hold the session model whenever it was merely *healthy*, which is not the
  same as cheap. It now stays only when staying is genuinely cheaper -- the prompt
  prefix is already warm (a cache read beats re-prefilling), or the session model is
  the cheapest option anyway. New swap reason `cheaper` for the case where there was
  no cache to give up. Requested as "cheapest overall choice by default, regardless
  of which model that means".

### Measured

The reference trace does not exercise this -- every turn's cheapest model stays
cheapest, so `router backtest` reports the identical `$0.1419` before and after.
The cost was latent, and it appears as soon as a credit starts to drain
mid-conversation:

| | session model | lambda | effective |
|---|---|---|---|
| before | `alibaba/qwen3-235b-a22b` (held) | 1.000 | $0.001762 |
| after | `bedrock/qwen.qwen3-235b-a22b-2507-v1:0` | 0.000 | **$0.000000** |

`swapped from alibaba/qwen3-235b-a22b (cheaper)`. The router was spending a credit
that had stopped being free while an untouched, genuinely free one sat there -- a
100 % overspend on every turn of that session. Reproduce with the commands in
[docs/perf.md](docs/perf.md).

### Rejected

- **Sticker-price-first ("cheapest bill") was measured and declined.** It reports
  $0.1194 (-15.9 %) for the session policy on the reference trace, but it routes
  `code`, `hard` and `plan` to `openrouter_cash` / `bedrock_spend` -- real money,
  including Claude and GPT-5.x on Bedrock, which are AWS Marketplace-billed and not
  covered by the credits. It would spend cash while $200 of credit expires
  2027-07-01, against this project's own budget rule.

### Added

- **The deferrable queue** (`router queue`). The scheduling half of flex/batch:
  hold deferrable, non-interactive work and release it into the cheap tier.
  `add` / `list` / `next` / `done` / `fail` / `cancel`, a durable append-only log
  (`data/queue.ndjson`, folded on read like the spend ledger), and a pure
  scheduling policy in `src/queue.zig`.
- `tools/queue_run.py`: the transport loop that drains the queue. The submission
  step is a command you supply, so the engine stays transport-free.
- `bench/trace.py --queue [--queue-tier flex|batch]`: queues the reference trace as
  deferrable work, so the queue's numbers are reproducible too.

### The scheduling policy

Two rules, and one of them is the whole point:

- **`batch` waits for the off-peak window**; `flex` is cheap and available, so it is
  never held. The wait *is* the time-shift.
- **A deadline beats a discount.** A job that cannot afford to wait for the window
  is promoted to a tier that runs immediately. Half price on work that arrives too
  late is not a saving.

The window is in local time as UTC + `utc_offset_hours` (`queue` in
`catalog/buckets.json`), because the engine has epoch seconds and no timezone
database -- without the offset the window would be silently UTC-only.

### Measured

The reference trace, queued instead of replayed:

```
DEFERRABLE QUEUE  (10 job(s), 10 pending)
  id                     state     tier      class   model                                  cost (list)     saving  note
  q-1798836396-1         pending   batch     code    bedrock/qwen.qwen3-32b-v1:0            $  0.002225 $ 0.002225  outside_window
  ...
  ready now: 0  projected saving $0.000000
  deferring everything pending saves $0.070970 against running it interactively
  batch window (UTC 22:00-6:00) opens in 2h
```

**$0.070970 is the same saving the backtest measured independently**
($0.1419 - $0.0710), computed by the queue from the same `pick` the router ships.
Two paths, one number. `ready now: 0` is the time-shift working.

Draining the queue books the spend, so deferred work still moves the shadow prices:

```
$ python3 tools/queue_run.py --cmd '<your transport>'
dispatched 10 job(s), 0 failed, projected saving $0.070970

$ router ledger | grep bedrock_credit
  bedrock_credit     prepaid_credit  spent $0.0710/100.00  left $99.9290  lam 0.02 [heur] [0%]
```

`lam` rises off zero because that credit is no longer free. Deferring is only worth
anything while the alternative costs real money -- the router reacting to the
queue's spend is correct, not a regression.

### Fixed

- **`routerctl install` never installed `router`.** The docs tell you to run
  `router pick`, `router ledger`, `router queue`, and so on, but the installer only
  put `routerctl` on PATH. So whatever stale `router` was already there won -- on
  this machine a symlink to the untracked, misnamed `cli.ts` binary from the
  original zigRoute iteration, which answers `router queue list` with a TUI and
  `error: NoCatalog`. `install` now links the engine too, is idempotent, and
  `install --remove` removes both.
- **`bench/trace.py --queue` and `tools/queue_run.py` only worked from the repo
  root.** Both invoke the engine, which resolves `catalog/` and `data/` relative to
  the working directory, so seeding or draining the queue from anywhere else failed
  with `error: NoCatalog`. They now run the engine with the repo as its working
  directory. Found by running the documented commands from `/tmp` instead of the
  repo root, which is the only way to notice.
- **The engine only worked from the repo root.** It resolves `catalog/` and
  `data/` relative to the working directory, so `router ledger` (or any
  `routerctl <cmd>` passthrough) run from anywhere else died with
  `error: NoCatalog` -- while `routerctl install` promised "run it from anywhere".
  `routerctl`'s engine calls now run with the repo as their working directory, the
  passthrough `chdir`s before `execv`, and `install` writes `router` as a small
  wrapper that `cd`s first (a symlink cannot change directory, which is why a
  symlink was the wrong shape here).
- **The misnamed `cli.ts` binary is gone from disk.** It was untracked in 11a1c74
  but still sat in the repo root, and `router` on PATH pointed at it. Nothing
  references it; `.gitignore` keeps the entry as a guard.
- **`routerctl` rejected the new commands.** `queue` and `backtest` were not in its
  passthrough set, so `routerctl queue list` failed with an argparse error even
  though the docs pointed at it. The control plane now passes through the whole
  engine surface (`backtest`, `queue`, `profile`, `session`, `newsession` too).
- **Job ids collided.** Deriving the id from the task text meant a bulk submit of
  identical work in the same second produced duplicate ids, and the fold applied one
  job's state to another: a 10-job submit showed up as 3 jobs. Ids are now assigned
  under the append lock, where the line count is a sequence number that is unique
  for as long as the lock is held. A test pins it.

---

## Per-provider flex/batch tiers

### Added

- **Per-provider flex/batch tiers.** `providers.<name>.flex` in `catalog/buckets.json`
  declares which providers actually offer a deferrable tier, and `tiers` gives the
  multipliers (`flex`/`batch` = 0.5). `--tier standard|flex|batch` now runs through
  `pick`, the daemon (`serve`) and the backtest, and `router pick` reports the tier
  and the multiplier it really applied.
- `bench/trace.py`: writes a reproducible synthetic demand trace into
  `data/log.ndjson`, so the backtest numbers in the docs can be regenerated from a
  clean checkout instead of being unfalsifiable.

### Changed

- **Deferrable turns drop session affinity** (swap reason `deferred`). A batch job
  is not a conversation: there is no warm prefix worth defending, and holding
  affinity would stop the router ever reaching the cheaper tier.
- The backtest now reports the tier effect and a **per-provider** standard -> flex
  breakdown, so "the discount is per provider" is measured rather than asserted.

### The design point, measured

A **global** tier multiplier is a **no-op for routing**: it scales every candidate
equally, so the argmin cannot move. It would only shrink the number printed -- a
saving we could not buy. The multiplier is therefore per provider, and only a
provider that offers the tier is discounted. `router backtest` over the reference
trace (`python3 bench/trace.py`: 10 requests, 6 code / 2 hard / 2 plan):

```
  tier effect (session policy, list price)
  tier       cost (list)     delta
  standard   $    0.1419         -
  flex       $    0.0710    -50.0%
  batch      $    0.0710    -50.0%

  where the money goes (session policy, standard -> flex)
  provider        standard        flex     delta   tier
  bedrock      $    0.1217 $    0.0710    -41.7%   flex
  alibaba      $    0.0202 $    0.0000   -100.0%   no flex
```

- The two `hard` turns **changed model**: `alibaba/qwen3-235b-a22b` at standard
  (cheaper at list price) -> `bedrock/qwen.qwen3-235b-a22b-2507-v1:0` at flex.
- Alibaba's spend does not halve, it goes to **zero** -- it has no flex tier here,
  so the work moves instead of being discounted. That is the per-provider rule
  doing work rather than accounting.
- The `standard` rows are **byte-identical** before and after (session: 10 turns /
  2 switches / $0.1419 / 280000 cached): asking for no tier changes nothing.

### Fixed

- `README.md` claimed 20 passing tests and the changelog claimed 31; the real count
  is now 38 (30 before this change, 8 added).
- The backtest numbers in `docs/perf.md` and `CHANGELOG.md` came from a synthetic
  trace that was never committed, so they could not be reproduced. They are now
  generated by `bench/trace.py` and regenerated here.

---

## Backtest harness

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

Backtest over the reference 10-request coding trace (`python3 bench/trace.py`):

```
  policy       turns  switches   cost (list)    cached
  session         10         2   $   0.1419    280000
  greedy          10         2   $   0.1419    280000  +0.0%
  cascade         10         2   $   0.2721    280000  +91.7%
  head            10         0   $   0.4750    360000  +234.6%
```

- Always using the frontier model costs about **3.3x** the router.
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
zig build test                       # 50 tests
./routerctl install                  # puts routerctl on PATH
routerctl                            # wizard: providers, key, proxy, shell
./routerctl docs                     # serve the docs locally
```

### Measure before you change it

```bash
zig build -Doptimize=ReleaseSafe     # IMPORTANT: plain `zig build` is Debug and
                                     # makes every timing look 3x worse
python3 bench/hotpath.py             # hot path + concurrency
python3 bench/trace.py               # reproducible synthetic demand trace
router backtest                      # policy comparison (add --tier flex)
python3 bench/trace.py --queue       # queue the same work as deferrable jobs
router queue list                    # what deferring saves, and why it is waiting
python3 tools/queue_run.py --dry-run # then drain it
```

`router backtest` replays `data/log.ndjson` and `router queue` folds
`data/queue.ndjson`, so both need state to say anything; `bench/trace.py` writes a
fixed trace (`--queue` also seeds the queue) and `--restore` puts your own state back.

### How it fits together

- `router` (Zig) decides; LiteLLM transports. The hook asks `router pick` over a
  Unix socket (daemon) or a subprocess (fallback).
- The decision lives in `src/decide.zig`, shared by the CLI and the daemon, so the
  two cannot disagree.
- State is files under `data/`: `profile.json` (your providers), `pin.json`,
  `session.json`, `log.ndjson` (append-only spend), `ledger.snapshot.json`,
  `queue.ndjson` (append-only deferrable work).
- Service tiers are **per provider**: `providers.<name>.flex` says who really
  offers a flex/batch tier, `tiers` says what it costs, and `Registry.tierMultiplier`
  is the only place that combines them. A global multiplier would be a no-op for
  routing.
- The session has no loyalty: `planTurn` takes the cheapest candidate and stays
  only when staying is genuinely cheaper (warm prefix, or cheapest anyway). The
  cache exemption is the *only* reason to hold a model that is not the cheapest.
- Scheduling is `src/queue.zig`: `routeFor` decides the tier, `plan` decides what
  may run now and what it saves. Dispatch is deliberately *not* here -- it depends
  on the provider, so `tools/queue_run.py` does it via a command you supply.

### Open items

1. **Wire the queue to a real batch endpoint.** The scheduler, the queue and the
   dispatch protocol are done and measured; what is missing is a dispatcher that
   actually submits (Bedrock `CreateModelInvocationJob` + S3, Vertex batch
   prediction + GCS). `tools/queue_run.py --cmd` is the seam: it needs a script
   that talks to one provider, which cannot be written or tested without
   credentials for it.
2. **Verify flex capability for the other providers.** Only Bedrock and Vertex are
   marked `flex: true` today. Alibaba (DashScope) and Azure both have batch APIs
   that are unverified here, so they are deliberately left undiscounted.
3. **Live Bedrock pricing** is implemented but unvalidated: `aws login` is needed to
   exercise `tools/build_catalog.py --live-bedrock`. Bedrock prices are currently
   static estimates, flagged in output as `! price is ESTIMATED`.
4. **Verify GCP credits apply to Vertex**, not the Gemini Developer API. The router
   assumes Vertex.
5. **Copilot** is listed as a manual provider; there is no official API.

### Things that will bite you

- `zig build` alone is a **Debug** build. Perf numbers taken from it are ~3x off.
- The `edit` tool has been unreliable on `catalog/buckets.json`; patching it with
  Python is a working fallback.
- `routerctl pick` is the *picker*; `zig-out/bin/router pick "task"` is the routing
  decision. Different things, similar names.
- The backtest only sees events inside `catalog.event_window_days` (14). A trace
  with 1970 timestamps silently reports **0 requests**; anchor it to `now`.
- `router backtest` needs a trace in `data/log.ndjson`. A clean checkout has none,
  so it prints zeros until you run `python3 bench/trace.py`.
- The batch window is **local time = UTC + `queue.utc_offset_hours`**. With the
  default offset of 0 and a `22:00-06:00` window, a run at 14:00 UTC has nothing to
  dispatch and `router queue next` is empty -- that is the feature, not a bug. Use
  `--queue-tier flex` or a short `--in` deadline to test dispatch at any hour.
- `queue add` ignores any id you pass: the id is assigned under the append lock, so
  two identical jobs in the same second cannot collide. See the Fixed entry above.
