# CLI

Two entry points: `router` (the engine) and `routerctl` (the control plane).

## routerctl

The one command you need.

```bash
./routerctl install             # one-time: put `routerctl` on PATH
routerctl                       # build + refresh + start proxy + shell
routerctl pick                  # the model picker (provider -> model -> api key)
routerctl unpin                 # drop a pinned model, back to automatic routing
routerctl doctor                # check the environment
routerctl status                # proxy up/down + health
routerctl down                  # stop the proxy
routerctl chat                  # shell only (assume the proxy is up)
routerctl head | pool | ledger | rebalance   # passthrough to router
```

Flags: `--build` (force a rebuild), `--refresh` (force a catalog refresh),
`--keep-alive` (leave the proxy running on exit), `--no-repl`.

### Picking a model

`routerctl pick` opens an arrow-key picker:

```
✨ Auto - let the router choose
  bedrock       34 models   run: aws login
  openrouter    24 models   needs OPENROUTER_API_KEY
  alibaba        5 models   needs DASHSCOPE_API_KEY
  gemini         3 models   needs GOOGLE_APPLICATION_CREDENTIALS
```

Arrow keys to move, type to filter, Enter to open a provider, then pick a model
(sorted by capability). If the provider's key is not set you are prompted for it
(hidden) and it is written to `.env`. Exit and code.

Picking a model **pins** it: the router will use it, and still falls back to
automatic routing if that model's budget runs out. Clear it with
`routerctl unpin`, or choose **Auto** in the picker.

Non-interactive / scriptable:

```bash
routerctl pick --list                          # list providers and models
routerctl pick --select bedrock/openai.gpt-6.1-terra
routerctl pick --select openrouter/x --key sk-or-...   # set the key too
routerctl pick --auto                          # clear the pin
```

### The shell

| input | effect |
|---|---|
| `<text>` | chat — routed automatically per task |
| `/model` | open the model picker (provider → model → api key) |
| `/unpin` | clear the pinned model, back to automatic routing |
| `/session` | show the model this conversation is using |
| `/new` | start a fresh session (drop model affinity) |
| `/head` | cheapest model clearing the head bar |
| `/pick <task>` | classify a task and show the chosen model |
| `/pool` | best model per task class |
| `/ledger` | budgets, spend, shadow prices, warnings |
| `/rebalance` | recompute the LP-dual shadow prices |
| `/status` | proxy status |
| `/reset` | clear the conversation |
| `/help`, `/quit` | help / exit |

## router

```bash
router head                     # cheapest model clearing the head bar
router pick "<task>" [--json]   # classify, then pick  (--est-in / --est-out / --auto / --fresh)
router pool                     # best 3 models per task class
router ledger                   # budgets, spend, λ, warnings  ([dual] or [heur])
router rebalance                # solve the LP dual → shadow prices
router session                  # show the active model (session affinity)
router newsession               # forget the session; next pick starts fresh
router pin <provider>/<model>   # force one model (overrides cost routing)
router unpin                    # clear the pin, back to automatic routing
router record  --bucket B --model M --class C --in N --out N [--cost USD]
router observe --model M --remaining R --limit L [--reset EPOCH]
router --version | --help
```

### `pick`

```console
$ router pick "refactor the caching layer and fix the race"

TASK [hard] "refactor the caching layer and fix the race"
  model       alibaba/qwen3-coder-plus
  bucket      alibaba_credit  (prepaid_credit)
  capability  80  (bar 80)
  lambda      0.000
  cash cost   ~$0.002403
  effective   ~$0.000000
```

Add `--json` for the machine-readable form the LiteLLM hook consumes:

```json
{"command":"pick","task_class":"hard","ref":"alibaba/qwen3-coder-plus",
 "bucket":"alibaba_credit","kind":"prepaid_credit","capability":80,"bar":80,
 "lambda":0,"cash_cost_usd":0.002403,"effective_cost_usd":0,
 "price_known":false,"warn_level":0,"warn_pct":0}
```

### `ledger`

```console
$ router ledger

BUDGET LEDGER
  openrouter_cash    cash            spent $0.0000/4.00   left $4.0000   lam 1.00 [dual] [0%]
  openrouter_free    free_quota      spent $0.0000/0.00   left $0.0000   lam 0.01 [dual] [1%]
  alibaba_credit     prepaid_credit  spent $0.0000/90.00  left $90.0000  lam 0.00 [dual] [0%]
  bedrock_credit     prepaid_credit  spent $0.4200/100.00 left $99.5800 lam 0.00 [dual] [0%]
  bedrock_spend      cash            (unmetered)                lam 1.00 [dual]
  gemini_credit      prepaid_credit  spent $0.0000/80.00  left $80.0000  lam 0.00 [dual] [0%]
  copilot_quota      subscription    (unmetered)                lam 0.00 [dual]
  events: 17
```

`[dual]` means these are computed LP-dual prices; `[heur]` means the analytic
fallback (no `router rebalance` has run, or it is stale).

## Local docs

```bash
routerctl docs                  # serve this site at http://127.0.0.1:8000
```
