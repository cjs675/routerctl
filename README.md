# router

A spend-aware, **expiry-first** model router. It picks the cheapest model that
clears the capability bar for a task, and a *head* (most capable, cheapest of the
capable) for planning turns -- across OpenRouter, Bedrock, Alibaba (Qwen),
Vertex/Gemini, Azure and Copilot. You tell it which ones you actually have; it
routes only over those.

[![docs](https://github.com/cjs675/routerctl/actions/workflows/docs.yml/badge.svg)](https://cjs675.github.io/routerctl/)
[![site](https://img.shields.io/badge/docs-cjs675.github.io%2Frouterctl-blue)](https://cjs675.github.io/routerctl/)

```bash
routerctl          # build + start the proxy + interactive shell, all in one
```

The point is not "cheapest per token". Every provider budget here is a different
*kind* of money -- cash, expiring trial credits, a subscription -- and the router
prices each with a **shadow price** $\lambda$ (the dual of a min-cost allocation
LP), so it burns the credits you would otherwise waste and only spends cash when
nothing free-or-expiring can do the job.

| provider | kind | amount | expires | $\lambda$ |
|---|---|---:|---|---|
| OpenRouter `:free` | rate-limited quota | -- | daily | ~0 |
| Alibaba (Qwen) | prepaid credit | \$90 | 90 days | 0 if we'd waste it |
| Copilot Pro | subscription | -- | monthly | ~0 |
| Bedrock native | prepaid credit | \$100 | 2027-07-01 | 0 if we'd waste it |
| GCP -> Vertex | prepaid credit | ~\$80 | ? | 0 if we'd waste it |
| Azure (students) | prepaid credit | \$100 | ? | 0 if we'd waste it |
| OpenRouter cash | real money | ~\$4 | never | 1 |

## Quickstart

```bash
git clone https://github.com/cjs675/routerctl && cd routerctl
uv pip install "litellm[proxy]"     # the transport
./routerctl install                 # one-time: puts `routerctl` on your PATH
routerctl                           # build + proxy + shell, from anywhere
```

No key yet? `routerctl` first asks which providers you have, then opens the picker.

`routerctl doctor` tells you exactly what's missing.

## Components

- **`router` (Zig)** -- the policy brain: pure, tested decision logic and the
  shadow-price solver. `src/policy.zig`.
- **LiteLLM** -- the transport: an OpenAI-compatible endpoint that streams to the
  providers. `litellm/`.
- **`routerctl` (Python)** -- the control plane: one command, manages the proxy,
  gives you a shell.

Restarting from cold? `routerctl` builds, refreshes the catalog, starts the
proxy in the background, and drops you into a shell -- no second terminal.

Point your editor at it with `routerctl clients`.

## Docs

Full design, the routing LP and its dual, and the command reference:

### -> **https://cjs675.github.io/routerctl/**

Prefer them locally: `routerctl docs`.

Hot-path numbers and the optimisation roadmap live in
[`docs/perf.md`](docs/perf.md); measure them yourself with `python3 bench/hotpath.py`.

## Layout

```
routerctl                  control plane (one command)
src/core.zig               classifier
src/catalog.zig            typed catalog + ledger + lambda-set I/O
src/policy.zig             lambda, effective cost, bars, ranked/pick, rebalance (LP dual)
src/main.zig               CLI
src/decide.zig             the pick decision, shared by the CLI and the daemon
src/serve.zig              daemon serving the hook over a Unix socket
tools/build_catalog.py     catalog generator (live sources)
bench/hotpath.py           hot-path micro-benchmark
litellm/                   config generator + callbacks + run script
catalog/*.json             quality (curated) - buckets (curated) - models (generated) - manual (yours)
docs/                      the docs site (MkDocs Material)
data/*.json, *.ndjson      runtime state: profile, pin, session, log + snapshot (gitignored)
```

## Tests

```bash
zig build test        # 20 passing
```
