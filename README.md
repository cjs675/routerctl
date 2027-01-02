# router

A spend-aware, **expiry-first** model router. It picks the cheapest model that
clears the capability bar for a task, and a *head* (most capable, cheapest of the
capable) for planning turns -- across OpenRouter, Bedrock, Alibaba (Qwen),
Vertex/Gemini, Azure and Copilot. You tell it which ones you actually have; it
routes only over those.

[![docs](https://github.com/cjs675/routerctl/actions/workflows/docs.yml/badge.svg)](https://cjs675.github.io/routerctl/)
[![site](https://img.shields.io/badge/docs-cjs675.github.io%2Frouterctl-blue)](https://cjs675.github.io/routerctl/)

```bash
routerctl          # build + start the proxy + fullscreen dashboard, all in one
```

The point is not "cheapest per token". Every provider budget here is a different
*kind* of money -- cash, expiring trial credits, a subscription -- and the router
prices each with a **shadow price** $\lambda$ (the dual of a min-cost allocation
LP), so it burns the credits you would otherwise waste and only spends cash when
nothing free-or-expiring can do the job.

The **session has no loyalty**: by default the router takes the cheapest candidate
and stays on the current model only when staying is genuinely cheaper -- because the
prompt prefix is already warm at the provider, or because it is the cheapest anyway.
A credit that starts to drain stops being free, and the router moves off it rather
than holding on out of habit. See
[Performance](docs/perf.md#the-session-default-cheapest-wins).

| provider | kind | amount | expires | $\lambda$ |
|---|---|---:|---|---|
| OpenRouter `:free` | rate-limited quota | -- | daily | ~0 |
| Alibaba (Qwen) | prepaid credit | \$90 | 90 days | 0 if we'd waste it |
| Copilot Pro | subscription | -- | monthly | ~0 |
| Bedrock native | prepaid credit | \$100 | 2027-07-01 | 0 if we'd waste it |
| GCP -> Vertex | prepaid credit | ~\$80 | ? | 0 if we'd waste it |
| Azure (students) | prepaid credit | \$100 | ? | 0 if we'd waste it |
| OpenRouter cash | real money | ~\$4 | never | 1 |

Deferrable work can be routed to a provider's **flex/batch tier** for about half
price: `router pick "<task>" --tier flex`. The discount is applied *per provider*,
because a multiplier applied to every provider would scale all candidates equally
and change nothing about where the work goes. Measured: `router backtest --tier flex`
cuts the session policy from \$0.1419 to **\$0.0710** (-50.0%) on the reference
trace. See [Performance](docs/perf.md#5-batch-flex-scheduling-done).

## The interface

`routerctl` is the control plane, and it is meant to be looked at. It ships a
zero-dependency truecolor terminal UI modelled on `jobctl`: a gradient
half-block wordmark, a live 3D twisted ribbon shader projected onto Braille dots,
rounded split panes with a live inspector, five editorial themes, and a
command palette.

```bash
routerctl tui                   # fullscreen dashboard: providers, models, budgets, queue
routerctl setup                 # provider multi-select with live ribbon & inspector
routerctl pick                  # provider -> model picker with capability & cache inspector
routerctl models                # list models for your profile (alias: pick --list)
routerctl clients               # point your own tool at the proxy
routerctl theme                 # list themes
routerctl theme "maison"        # set one; it persists
routerctl ledger                # budgets as a table, with usage meters
routerctl status --json         # machine-readable state for scripts/integrations
routerctl doctor --json         # readiness/credential preflight for scripts/integrations
routerctl clients --json        # connection details for scripts/integrations
routerctl ensure --json         # idempotent start/ready check
routerctl pick --select <ref> --json  # pin a model non-interactively
routerctl unpin --json          # clear pin
routerctl down --json           # stop services
```

Six themes ship: Atelier (default), Gallery and Botanica in dark, Maison and
Studio in light, plus Terminal. Press `t` inside any screen to cycle themes
live, `v` to pause motion (or set `ROUTERCTL_NO_MOTION=1`), `/` to filter,
`Enter` to pin a model, and `Ctrl+P`
(or `:`) for the command palette. The dashboard tabs toggle providers and unpin
models without leaving the screen, `c` opens the client connection panel, and
`s` drops into the chat shell. Picking a model opens that panel automatically:
it shows the proxy base URL, key and model name for your existing harness, with
`routerctl clients` / `routerctl clients --env` for per-tool setup, so you never
have to adopt the built-in shell. Colour is
**only emitted when it belongs there**: `NO_COLOR` is honoured when non-empty, a
piped stdout is left clean (`routerctl doctor > file` writes no escape bytes),
and `--color=always` overrides both when you want it anyway. The engine stays
plain text on purpose -- it is the scripting surface; the control plane is the
human one.

Routing decides *where* a turn goes; it cannot decide *when*. So there is a queue
for work that can wait:

```bash
router queue add "summarise every open issue" --tier batch   # held until off-peak
router queue list                                            # deferring saves $0.070970
python3 tools/queue_run.py --dry-run                         # then drain it
```

`batch` jobs wait for the off-peak window (configurable, local time) and are
promoted out of it if a deadline would otherwise be missed -- a deadline beats a
discount. `flex` jobs are never held. Dispatching is a command you supply, so the
engine stays transport-free.

## Get started

Three commands. That is the whole thing.

```bash
uv pip install "litellm[proxy]"     # 1. the transport that talks to providers
./routerctl install                 # 2. put `routerctl` and `router` on PATH (once)
routerctl                           # 3. go
```

Updating later is one command: `routerctl upgrade` fetches `origin`, fast-forwards
safely (it refuses dirty trees and divergent branches), rebuilds the engine and
restarts nothing behind your back -- if the proxy was up it tells you to restart
it. `routerctl upgrade --check` reports whether updates are available. Prefer git
by hand? `git -C /path/to/router pull --ff-only` does the same pull, then run
`routerctl` or `routerctl --build`.

`routerctl` builds the engine, works out the cheapest model that can do the job,
starts the proxy in the background and opens the fullscreen dashboard. Press `s`
for the chat shell, or pick **shell** from the command palette:

```
you> write me a haiku about caching
```

Type `/help` for the other commands, `/quit` to leave.

**Do I need an API key?** Yes, one. The first run asks which providers you have,
then asks for the key and saves it. Pick whichever one you have.

**Something not working?**

```bash
routerctl doctor
```

That checks everything in order and tells you the one thing that is missing.

**What does it cost?** Nothing until you send a message. `routerctl ledger` shows
what has been spent and when each credit expires. `routerctl down` stops
everything.

## Components

- **`router` (Zig)** -- the policy brain: pure, tested decision logic and the
  shadow-price solver. `src/policy.zig`.
- **LiteLLM** -- the transport: an OpenAI-compatible endpoint that streams to the
  providers. `litellm/`.
- **`routerctl` (Python)** -- the control plane: one command, manages the proxy,
  gives you a shell.

Restarting from cold? `routerctl` builds, refreshes the catalog, starts the
proxy in the background, and opens the fullscreen dashboard (press `s` for the
shell) -- no second terminal.

Point your editor at it with `routerctl clients`.

## Docs

Full design, the routing LP and its dual, and the command reference:

### -> **https://cjs675.github.io/routerctl/**

Prefer them locally: `routerctl docs`.

Hot-path numbers and the optimisation roadmap live in
[`docs/perf.md`](docs/perf.md); measure them yourself with `python3 bench/hotpath.py`.

Change history, the current state of the project and what is left to do:
[`CHANGELOG.md`](CHANGELOG.md).

## Layout

```
routerctl                  control plane (one command)
py/routerctl/              its presentation layer: theme, render, chrome, motion, tui
src/core.zig               classifier
src/catalog.zig            typed catalog + ledger + lambda-set I/O
src/policy.zig             lambda, effective cost, bars, ranked/pick, rebalance (LP dual)
src/main.zig               CLI
src/decide.zig             the pick decision, shared by the CLI and the daemon
src/serve.zig              daemon serving the hook over a Unix socket
src/backtest.zig           replay a trace under each policy and compare
src/queue.zig              deferrable-work queue: the time-shifting scheduler
tools/build_catalog.py     catalog generator (live sources)
tools/queue_run.py         dispatch the queue, then close each job
bench/hotpath.py           hot-path micro-benchmark
bench/trace.py             reproducible synthetic demand trace for the backtest
litellm/                   config generator + callbacks + run script
catalog/*.json             quality (curated) - buckets (curated) - models (generated) - manual (yours)
docs/                      the docs site (MkDocs Material)
data/*.json, *.ndjson      runtime state: profile, pin, session, log + snapshot (gitignored)
```

## Tests

```bash
zig build test                               # engine: 50 passing
python3 -m unittest discover -s tests -v     # presentation regression tests
```

Policy numbers (the backtest) are reproducible from a clean checkout:

```bash
zig build -Doptimize=ReleaseSafe
python3 bench/trace.py        # write the synthetic demand trace
router backtest               # interactive (standard) tier
router backtest --tier flex   # deferrable tier
```

The deferrable queue is reproducible the same way:

```bash
python3 bench/trace.py --queue   # queue the same work as batch jobs
router queue list                # held, with the projected saving
python3 tools/queue_run.py --dry-run
```
