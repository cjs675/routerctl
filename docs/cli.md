# CLI

Two entry points: `router` (the engine) and `routerctl` (the control plane).

## routerctl

The one command you need.

```bash
./routerctl install             # one-time: put `routerctl` on PATH
routerctl                       # build + refresh + start proxy + shell
routerctl setup                 # which providers do you actually have?
routerctl pick                  # the model picker (provider -> model -> api key)
routerctl clients               # point opencode / codex / etc at the proxy
routerctl unpin                 # drop a pinned model, back to automatic routing
routerctl doctor                # check the environment
routerctl status                # proxy up/down + health
routerctl down                  # stop the proxy
routerctl chat                  # shell only (assume the proxy is up)
routerctl head | pool | ledger | rebalance   # passthrough to router
```

Flags: `--build` (force a rebuild), `--refresh` (force a catalog refresh),
`--keep-alive` (leave the proxy running on exit), `--no-repl`.

### Which providers do you have?

The router is **tailored to your subscriptions**, not a pile of models. `routerctl
setup` asks which providers you actually have (first run does this automatically):

```
routerctl - which providers do you have?
 [x] bedrock     $200 credit - 2027-07-01        34 models   aws ok
 [x] openrouter  $4 cash / free tier             24 models   needs OPENROUTER_API_KEY
 [x] alibaba     $90 credit - 2027-04-01          5 models   needs DASHSCOPE_API_KEY
 [ ] gemini      $80 credit                       3 models   needs GOOGLE_APPLICATION_CREDENTIALS
 [ ] azure       $100 credit                      0 models   needs AZURE_API_KEY  (manual)
 [ ] copilot     subscription                     0 models   manual entry  (manual)

[space] toggle   [a] all   [enter] save   [q] cancel
```

The selection is saved to `data/profile.json` and applied **everywhere** -- the
picker, `router pick`, and the LiteLLM hook -- so you can't be routed to a provider
you don't have. Unselected providers stay visible but greyed out, and `space` in
the picker toggles them on the spot.

Providers marked **(manual)** have no model catalog to choose from -- Azure
addresses models by the deployment name *you* chose, and Copilot has no official
API. For those the picker asks you for the name and remembers it in
`catalog/manual.json`:

```
azure: models are addressed by the name YOU chose (a deployment), so there is no list to pick from.
AZURE_API_KEY (blank to skip): ****
AZURE_API_BASE (blank to skip): https://my.openai.azure.com/
model or deployment name (e.g. azure/my-deployment): my-deployment
added azure/my-deployment
```

`router profile` shows what the engine is actually routing over.

### Picking a model

`routerctl pick` opens an arrow-key picker:

```
Auto - let the router choose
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

### Pointing your tools at it

`routerctl clients` shows how to send each tool to the proxy, and flags which
instructions are verified against that tool's own docs:

```
point your clients at the router  http://127.0.0.1:4000/v1  (master key: sk-local-dev)

  opencode   [found]   verified
      in opencode:  /connect  ->  choose the LiteLLM gateway  ->  http://127.0.0.1:4000
      then:  /models  and select 'router'
  codex      [found]   unverified
      OPENAI_BASE_URL=http://127.0.0.1:4000/v1
      OPENAI_API_KEY=$LITELLM_MASTER_KEY
```

`routerctl clients --env` writes `OPENAI_BASE_URL` and `OPENAI_API_KEY` into `.env`,
which most OpenAI-compatible clients honour. Anything marked **unverified** means
the tool's config format could not be confirmed from its documentation, so the env
vars are the safe path.

### The shell

| input | effect |
|---|---|
| `<text>` | chat -- routed automatically per task |
| `/model` | open the model picker (provider -> model -> api key) |
| `/providers` | choose which providers you have |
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
router pick "<task>" [--json]   # classify, then pick  (--est-in / --est-out / --auto / --fresh / --tier)
router pool                     # best 3 models per task class
router ledger                   # budgets, spend, lambda, warnings  ([dual] or [heur])
router rebalance                # solve the LP dual -> shadow prices
router compact                  # fold old log events into the snapshot
router backtest [--tier T]      # replay the log under each policy and compare
router serve [--socket PATH]    # daemon for the hook (default .run/router.sock)
router profile                 # which providers are in use
router session                  # show the active model (session affinity)
router newsession               # forget the session; next pick starts fresh
router pin <provider>/<model>   # force one model (overrides cost routing)
router unpin                    # clear the pin, back to automatic routing
router record  --bucket B --model M --class C --in N --out N [--cost USD] [--cached N]
router observe --model M --remaining R --limit L [--reset EPOCH]
router --version | --help
```

### `pick`

```console
$ router pick "refactor the caching layer and fix the race"

TASK [hard] "refactor the caching layer and fix the race"
  model       alibaba/qwen3-235b-a22b
  bucket      alibaba_credit  (prepaid_credit)
  capability  84  (bar 80)
  lambda      0.000
  cash cost   ~$0.001762
  effective   ~$0.000000
```

Add `--json` for the machine-readable form the LiteLLM hook consumes:

```json
{"command":"pick","task_class":"hard","ref":"alibaba/qwen3-235b-a22b",
 "bucket":"alibaba_credit","kind":"prepaid_credit","capability":84,"bar":80,
 "lambda":0,"cash_cost_usd":0.001762,"effective_cost_usd":0,
 "price_known":false,"warn_level":0,"warn_pct":0,"tier":"standard","tier_multiplier":1}
```

### Deferrable tiers: `--tier flex|batch`

Flex and batch tiers are the *same models* at roughly **half price**, for work that
can wait. `--tier` routes for one of them:

```console
$ router pick "refactor the caching layer and fix the race" --tier flex

TASK [hard] "refactor the caching layer and fix the race"
  model       bedrock/qwen.qwen3-235b-a22b-2507-v1:0
  bucket      bedrock_credit  (prepaid_credit)
  capability  84  (bar 80)
  lambda      0.000
  cash cost   ~$0.000881
  effective   ~$0.000000
  tier        flex  x0.50
  swapped     from alibaba/qwen3-235b-a22b  (deferred)
```

Read that carefully, because it is the whole feature: the tier did not just halve
the bill, it **changed the model**. `alibaba` has no flex tier, so it is not
discounted -- the router moved the work to `bedrock`, which does. A multiplier
applied to every provider would have scaled all candidates equally, left the choice
alone, and reported a 50 % saving we could not actually buy.

`tier_multiplier` in the JSON is the discount actually applied: `1` for a provider
with no flex tier, whatever the tier asked for. An unrecognised tier name is
reported and falls back to `standard`.

Only providers that declare `flex: true` in `catalog/buckets.json` are discounted
(Bedrock batch inference and Vertex batch prediction are marked; OpenRouter has no
batch tier and is not). Deferrable turns also drop session affinity -- a batch job
is not a conversation, so there is no warm cache to defend.

### `backtest`

```console
$ router backtest

BACKTEST over 10 recorded request(s)
  policy       turns  switches   cost (list)    cached
  session         10         2   $   0.1419    280000
  greedy          10         2   $   0.1419    280000  +0.0%
  cascade         10         2   $   0.2721    280000  +91.7%
  head            10         0   $   0.4750    360000  +234.6%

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

It replays the append-only log, so it describes *your* demand. A clean checkout has
no log; `python3 bench/trace.py` writes a reproducible synthetic one. The numbers
above are from that trace -- see [Performance](perf.md#5-batch-flex-scheduling-routing-half-done).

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
  cache: 9000 of 20000 input tokens served from cache (45.0%)
  events: 17
```

`[dual]` means these are computed LP-dual prices; `[heur]` means the analytic
fallback (no `router rebalance` has run, or it is stale).

`record` and `observe` append to an **append-only log** (`data/log.ndjson`); the
ledger view above is folded from it on read. That makes writes O(1) and means
concurrent writers cannot lose each other's records. A pre-existing
`data/ledger.json` is migrated into the log automatically, once.

Because reads fold the log, run `router compact` now and then -- it folds events
older than the retention window into `data/ledger.snapshot.json` and drops them
from the log, which keeps reads small without changing any totals.

## Catalog maintenance

```bash
python3 tools/build_catalog.py                 # refresh prices from live sources
python3 tools/build_catalog.py --live-bedrock  # also pull Bedrock prices
```

`--live-bedrock` needs AWS credentials (`aws login`); it queries the AWS Price List
API once per model, **caches successes** to `catalog/.bedrock-prices.json`, and
falls back to the static table for anything it cannot price. Models without a live
price keep `price_known: false`, which `router pick` prints as
`! price is ESTIMATED`. The run ends with a provenance breakdown:

```
price sources: {'live:openrouter': 24, 'static:estimated': 42}
```

`catalog/buckets.json` is hand-authored input and is never rewritten by the
generator.

## Local docs

```bash
routerctl docs                  # serve this site at http://127.0.0.1:8000
```
