# router

Spend-aware, expiry-first model routing for LLM clients.

[![docs](https://github.com/cjs675/routerctl/actions/workflows/docs.yml/badge.svg)](https://cjs675.github.io/routerctl/)
[![site](https://img.shields.io/badge/docs-cjs675.github.io%2Frouterctl-blue)](https://cjs675.github.io/routerctl/)

`routerctl` is a local control plane that picks models by real cost (including expiring credits), runs a LiteLLM proxy, and exposes a stable CLI/JSON interface for humans and automation.

## Quick start

```bash
uv pip install "litellm[proxy]"
./routerctl install
routerctl
```

`routerctl` builds the engine, starts the proxy, and opens the dashboard. Press `s` for the shell, `c` for client connection details, or `q` to quit.

## Use with your own tool

```bash
routerctl pick
routerctl clients
routerctl clients --env
```

Point any OpenAI-compatible client at the local proxy:

```bash
export OPENAI_BASE_URL="http://127.0.0.1:4000/v1"
export OPENAI_API_KEY="${LITELLM_MASTER_KEY}"   # see routerctl clients
# model: "auto" (routerctl owns routing/pinning)
```

## Common commands

```bash
routerctl status --json                 # machine-readable state
routerctl doctor --json                 # preflight/readiness checks
routerctl ensure --json                 # idempotent start/ready
routerctl pick --select <ref> --json    # pin a model
routerctl unpin --json                  # clear pin
routerctl ledger --json                 # spend/budget state
```

## Docs

Full docs (design, performance, CLI, LiteLLM bridge, jobctl integration): https://cjs675.github.io/routerctl/

Local docs:

```bash
uv run --with-requirements requirements-docs.txt mkdocs serve
```

## Development

```bash
python3 -m py_compile routerctl py/routerctl/*.py
python3 -m unittest discover -s tests -v
zig build test
zig build
```
