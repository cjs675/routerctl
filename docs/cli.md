# CLI

Two entry points: `router` (the engine) and `routerctl` (the control plane).

## routerctl

The one command you need.

```bash
./routerctl install             # source checkout: put routerctl and router on PATH
routerctl upgrade               # git checkout only: fetch + fast-forward + rebuild
routerctl upgrade --check       # report whether updates are available
routerctl                       # build + refresh + start proxy + dashboard + shell
routerctl tui                   # fullscreen interactive dashboard (alias: ui, board)
routerctl setup                 # which providers do you actually have?
routerctl pick                  # the model picker (provider -> model -> api key)
routerctl models                # list models for your profile (alias: pick --list)
routerctl models --available    # query models accessible to selected provider connections
routerctl models --available --refresh --json  # bypass the inventory cache
routerctl clients               # point opencode / codex / etc at the proxy
routerctl doctor                # check the environment
routerctl status [--json]        # proxy / daemon / litellm state
routerctl ledger [--json]       # budgets as a table, with usage meters
routerctl theme [name]          # list themes, or set one (persisted)
routerctl ensure [--json]       # start proxy/daemon if needed (alias: up)
routerctl unpin [--json]        # clear pinned model
routerctl down [--json]         # stop the proxy
routerctl chat                  # shell only (assume the proxy is up)
routerctl head | pool | rebalance            # passthrough to router
routerctl backtest | queue | profile | session   # ... and the rest of the engine
```

### Installation

The CLI and embeddable Zig library are separate. A prebuilt CLI/engine install
does not require Zig; Zig is needed only for source builds and `zig fetch` library
consumption.

The v0.2.0 release has not been published yet. Its release workflow will publish
the no-Zig installer and package-manager assets. Until then, install from a source
checkout, which requires Zig 0.17.1+ and Python 3.11+.

On Apple Silicon macOS or Linux, install the prebuilt CLI after v0.2.0 is
published:

```bash
curl -fsSL https://github.com/cjs675/routerctl/releases/download/v0.2.0/install.sh | sh
```

It verifies the release archive checksum, installs under
`~/.local/share/routerctl`, and adds launchers under `~/.local/bin`. It supports
Apple Silicon macOS and Linux x86_64/ARM64. Intel Macs need a source build.
Homebrew can install the
release formula with:

```bash
brew install --formula https://github.com/cjs675/routerctl/releases/download/v0.2.0/routerctl.rb
```

For Homebrew and Linux package installs, run `routerctl --version` once before
setting up LiteLLM; the launcher initializes the writable per-user app directory.

Debian/Ubuntu releases include `amd64` and `arm64` `.deb` packages. Download the
asset matching `dpkg --print-architecture`, then install it with
`sudo apt install ./routerctl-linux-<architecture>.deb`. Arch users can download
the v0.2.0 `PKGBUILD` and run `makepkg -si`. Fedora/RHEL and Alpine users can
use the prebuilt tarball installer. These are release
downloads, not indexed in the distributions' default repositories; signed
central repositories and package-index submissions require separate maintainer
setup.

The router engine is bundled, but the LiteLLM proxy is installed separately in a
Python virtual environment. Install [uv](https://docs.astral.sh/uv/getting-started/installation/)
if needed; the Homebrew formula installs it as a dependency:

```bash
cd "${XDG_DATA_HOME:-$HOME/.local/share}/routerctl"
uv venv .venv --python 3.12
uv pip install --python .venv/bin/python "litellm[proxy]"
routerctl doctor
```

Package-manager launchers keep writable profile, credential, and runtime state
under the user's XDG data directory. Reinstall the latest Homebrew formula or
Linux release package to update a package-manager install; rerunning the curl
installer updates a curl installation.

### Live available-model inventory

`routerctl models --available` queries the selected providers for models accessible
to the configured connection, rather than treating the checked-in routing catalog
as proof of account access:

- OpenRouter uses the API-key-scoped `/models/user` endpoint.
- Bedrock checks active foundation models against the authenticated AWS
  principal's authorization, entitlement, agreement and region availability.
- Other selected providers are reported as unsupported until a live inventory
  adapter is available; their catalog entries are not presented as verified
  account access.

Results are cached for five minutes per credential identity. `--refresh` bypasses
that cache, and `--json` emits provider status and model metadata. The `in router
catalog` column distinguishes account-accessible models that still need routing
metadata (capability and policy price) before the automatic router or picker can
use them.

The Providers dashboard also shows a live OpenRouter credit/key balance when that
provider is selected and its credential is configured. The balance snapshot is
cached for 60 seconds; other providers do not yet have live balance adapters.

Flags: `--build` (force a rebuild), `--refresh` (force a catalog refresh),
`--keep-alive` (leave the proxy running on exit), `--no-repl` (start everything,
show the board, return).

Global flags, before the command:

| flag | effect |
|---|---|
| `--color auto\|always\|never` | `auto` (default) colours only a TTY and honours `NO_COLOR`; `always` forces it, `never` forbids it |
| `--theme <name>` | use a theme for this run only, without saving it |

### Upgrading

`routerctl upgrade` updates Git-checkout installs only:

1. `git fetch --prune` on the upstream remote.
2. Compare `HEAD` with the upstream branch. If nothing is behind, it says so
   (and notes any local unpushed commits).
3. If an update is waiting and the worktree has tracked changes, or the local
   branch has diverged from upstream (local commits ahead *and* upstream commits
   behind), it stops and prints the git command to resolve it -- it never merges
   or rewrites your work.
4. Otherwise it fast-forwards (`git merge --ff-only`) and prints the new commits.
5. It rebuilds the engine when `src/` or the build files changed, regenerates the
   LiteLLM config when the catalog changed, and warns you to restart the proxy if
   one was running.

`routerctl upgrade --check` stops after the fetch and tells you how many updates
are waiting without changing anything. By hand, the equivalent is
`git -C <repo> pull --ff-only`, then `routerctl --build`.

For prebuilt installs, reinstall the latest Homebrew formula or Linux package,
or rerun the curl installer. Do not use `routerctl upgrade` on a package-managed
or curl-installed copy.

### Updating the Zig package

For applications that embed the Zig module, run this from the application's
directory and substitute the desired release tag:

```bash
zig fetch --save git+https://github.com/cjs675/routerctl#v0.2.0
zig build
```

`zig fetch --save` updates the dependency URL and hash in `build.zig.zon`.
Keep the version tag in the URL to make dependency updates reproducible; no
change to the `build.zig` module import is needed.

### The fullscreen dashboard

`routerctl tui` (aliases: `ui`, `board`) opens the fullscreen terminal UI; bare
`routerctl` on a TTY opens it after the proxy starts. It is built from a
double-buffered truecolor cell grid, so it starts instantly, works over SSH, and
needs no external runtime.

```
+--------------------------------------------------------------------------+
| routerctl   ~~~ live 3D Braille ribbon ~~~                proxy up       |
|  1 Providers 6   2 Models 66   3 Budgets 8   4 Queue 10    theme Atelier   |
+-----------------------------------------+--------------------------------+
| > alibaba                    5 models   | Provider  alibaba              |
|   funding   $90 credit - 2027-04-01     | credentials  needs key         |
|   flex      no                          | models       5 in catalog      |
+-----------------------------------------+--------------------------------+
| jk move   Space toggle   / find   ^P commands   t theme   q quit        |
+--------------------------------------------------------------------------+
```

Four tabs share the header, a split list/inspector body, and a shortcut footer:

| tab | shows | actions |
|---|---|---|
| `1 Providers` | providers, credentials, funding, models, pin/flex badges | `Space` or `Enter` toggles the provider in `data/profile.json` |
| `2 Models` | models from selected providers, capability, price, bucket | `Enter` pins a model, `u` unpins (auto-route) |
| `3 Budgets` | spend, remaining credit, shadow price, usage meters, cache | live from `router ledger --json` |
| `4 Queue` | deferrable jobs, state, tier, projected saving | `r` refreshes |

The header draws a 4-row half-block gradient wordmark and a live 3D twisted
ribbon rasterized onto Braille cells. Press `v` (or set `ROUTERCTL_NO_MOTION=1`)
to stop the motion; the status cluster still shows the proxy, daemon, and active
count. All screens share these keys:

| key | effect |
|---|---|
| `Up`/`Down` or `j`/`k` | move the selection |
| `Home`/`g`, `End`/`G`, `PgUp`/`PgDn` | jump / page |
| `1`-`4`, `Tab` / `Shift-Tab` | switch tabs (dashboard) |
| `/` | filter the current list; `Esc` clears, `Enter` applies |
| `Enter` | open, pin, or toggle the highlighted item |
| `Space` | toggle a provider |
| `t` | cycle themes live and persist the choice |
| `v` | pause / resume ribbon motion |
| `Ctrl+P` or `:` | command palette (`shell`, `setup`, `pick`, `unpin`, `rebalance`, `refresh`, `quit`) |
| `r` | reload catalog, ledger and queue |
| `c` | open the client connection panel (base URL, key, model, setup commands) |
| `s` | open the chat shell (return to the dashboard when the shell exits) |
| `q` / `Esc` / `Ctrl-C` | leave the screen and restore the terminal |

### The board and the shell

When stdout is not a TTY (or you pass `--no-repl`), `routerctl` shows the
pipe-safe **board** instead:

```
  [routerctl] spend-aware, expiry-first model router  0.2.0

State --------------------------------------------------------------------------
  proxy         up
  daemon        up
  session       bedrock/qwen.qwen3-235b-a22b-2507-v1:0
  theme         Atelier  (routerctl theme <name>)

Budgets                                                            8 bucket(s)
  bucket           kind                       spent       left  usage         lambda
  openrouter_cash  cash              $0.0000 / 4.00      $4.00  [----------]    1.00
  bedrock_credit   prepaid_credit  $0.0000 / 100.00    $100.00  [----------]    0.00
  bedrock_spend    cash                     $0.0000  unmetered  -               1.00
```

In the shell, `:` opens the **command palette**: `:led` runs `/ledger` when only
one command matches, and `:` alone lists everything with descriptions.

### Themes

Six themes ship: five low-saturation editorial palettes -- Atelier (default),
Gallery and Botanica in dark, Maison and Studio in light -- plus Terminal, which
inherits your terminal colours. The palettes use warm neutrals and one restrained
accent each instead of neon, and every text role clears 4.5:1 contrast on both
the background and the selection wash.

```
routerctl theme                 # list, with colour swatches
routerctl theme "maison"        # set and persist to ~/.config/routerctl/theme
```

The choice is written atomically, so a half-written file can never break the tool.
Truecolor is used when the terminal advertises it, with a 256-colour and then a
basic-16 fallback, so a theme still reads on a limited terminal.

### Which providers do you have?

The router is **tailored to your subscriptions**, not a pile of models. `routerctl
setup` opens the same fullscreen TUI as the dashboard, with a checkbox list on the
left and a live provider inspector on the right (funding, expiry, credentials,
flex/batch support, model count). First run does this automatically:

```
+-----------------------------------------+--------------------------------+
| > [x] bedrock          [flex]  34 models | Provider  bedrock              |
|   [ ] openrouter               24 models | funding     $100 credit ...    |
|   [ ] alibaba                   5 models | credentials run: aws login     |
|   [ ] gemini         [flex]     3 models | flex / batch yes (~50% off)    |
+-----------------------------------------+--------------------------------+
| Space toggle   a all   jk move   t theme   v motion   Enter save   q cancel |
+-----------------------------------------+--------------------------------+
```

`Space` toggles a provider, `a` selects or clears all, `j`/`k` move, `t` cycles
themes, `v` pauses motion, `Enter` saves, and `q` cancels. Unchecked rows are
dimmed. The selection is saved to `data/profile.json` and applied **everywhere**
-- the picker, `router pick`, and the LiteLLM hook -- so you can't be routed to a
provider you don't have. Unselected providers stay visible but greyed out, and
`Space` in the picker toggles them on the spot.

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

`routerctl pick` opens the fullscreen TUI picker with the same header, ribbon,
themes and inspector: **Auto** at the top, then each provider, then **+ add /
remove providers...** which opens `routerctl setup`.

```
Auto - let the router choose                         Automatic routing
bedrock       34 models   run: aws login             mode       automatic
openrouter    24 models   needs OPENROUTER_API_KEY   policy     expiry-first shadow pricing
alibaba        5 models   needs DASHSCOPE_API_KEY    tiers      per-provider flex / batch
gemini         3 models   needs GOOGLE_APPLICATION_CREDENTIALS
```

`j`/`k` or arrows move, `/` (or typing) filters, `Space` toggles provider
selection in place, `t` cycles themes, `v` pauses motion, `Enter` opens the
provider, then pick a model sorted by capability. The model screen shows price,
capability, bucket, prompt-cache rate and flex eligibility in the live inspector.
If the provider's key is not set you are prompted for it (hidden) and it is
written to `.env`. Picking a model **pins** it: the router will use it, and still
falls back to automatic routing if that model's budget runs out. Clear it with
`routerctl unpin`, or choose **Auto** in the picker.

After a pick, `routerctl` prints how to use it from your **existing** harness
rather than pushing you into the bundled shell:

```
  Use it from your own client - no harness to reimplement.
    base URL  http://127.0.0.1:4000/v1
    API key   sk-local-dev
    model     "auto"  (pinned route: bedrock/qwen.qwen3-32b)
    routerctl clients        per-tool setup (opencode, codex, ...)
    routerctl clients --env  write OPENAI_BASE_URL and OPENAI_API_KEY to .env
  start the proxy with ./routerctl; the built-in shell is optional (press s, or run routerctl chat).
```

Inside the dashboard, pinning a model on the Models tab opens the same information
in a **Use this model** panel; `c` opens it any time from any tab. The built-in
shell stays optional (`s` or `routerctl chat`).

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
  pinned route: bedrock/qwen.qwen3-32b (client model stays "auto")

  opencode   [found]   verified
      in opencode:  /connect  ->  choose the LiteLLM gateway  ->  http://127.0.0.1:4000
      then:  /models  and select 'router'
  codex      [found]   unverified
      OPENAI_BASE_URL=http://127.0.0.1:4000/v1
      OPENAI_API_KEY=$LITELLM_MASTER_KEY
```

`routerctl clients --env` writes `OPENAI_BASE_URL` and `OPENAI_API_KEY` into `.env`,
which most OpenAI-compatible clients honour. The client always sends
`model: "auto"`; the router applies the pinned model or automatic policy per
request, so no harness change is needed. Anything marked **unverified** means the
tool's config format could not be confirmed from its documentation, so the env
vars are the safe path.

### Machine-readable output

For scripts and integrations (including jobctl), routerctl emits JSON:

```bash
routerctl status --json                # proxy/daemon/litellm/pin/profile/providers/endpoint
routerctl clients --json               # endpoint/model/pin + master-key presence (no secret)
routerctl clients --env --json         # write .env and report the same payload
routerctl ledger --json                # bucket spend, shadow prices, cache, window
routerctl models --json                # curated models for the selected profile
routerctl models --available --json    # account-accessible models (OpenRouter/Bedrock)
routerctl pick --list --json           # same as models --json
routerctl pick --select <ref> --json   # pin a model, return selection/pin/endpoint
routerctl pick --auto --json           # clear pin, return auto-routing state
routerctl ensure --json                # idempotent start/ready check
routerctl unpin --json                 # clear pin (idempotent)
routerctl down --json                  # stop services (idempotent)
routerctl queue list --json            # queued jobs (passthrough to router engine)
```

JSON output contains no secret values (custom master keys are redacted).

Contract (schema_version 1):

- Every routerctl JSON payload includes `schema_version`.
- Success payloads include command-specific fields; control/read commands include `ok`.
- `status --json` includes `ready` (bool) and `reasons` (e.g. `proxy_down`, `daemon_down`, `litellm_down`) for machine health checks.
- `doctor --json` reports `ready`, `blocking`, `reasons`, and `checks` (name/ok/required/detail; no secret values).
- Failures in JSON mode return nonzero and `{"schema_version":1,"ok":false,"error":{"code":"...","message":"..."},...}`.
- Stable exit codes: `0` success/ready, `1` not ready or operational failure, `2` usage/input error.
- `model` is the value clients should send (`"auto"`); the pinned route is reported separately as `pin`/`selected`.
- This is a local control-plane contract; JSON is intentionally human-debuggable and stable. No protobuf/binary protocol is needed.

### jobctl integration

Use routerctl as the local control plane and keep jobctl decoupled from the TUI:

```bash
routerctl ensure --json
routerctl doctor --json                 # preflight credentials/readiness
routerctl clients --json                # endpoint + key presence (no secret)
```

Configure the worker with the reported endpoint and master key (from `.env` / `LITELLM_MASTER_KEY`), and keep model selection on routerctl:

```bash
export OPENAI_BASE_URL="$(routerctl clients --json | jq -r .base_url)"
export OPENAI_API_KEY="${LITELLM_MASTER_KEY}"   # or: routerctl clients --env
# send model "auto"; routerctl owns pinning/routing
routerctl status --json                 # health check: ready/reasons
```

### The shell

| input | effect |
|---|---|
| `<text>` | chat -- routed automatically per task |
| `/tui` | open the fullscreen dashboard (returns to the shell on `s` or `q`) |
| `/model` | open the model picker (provider -> model -> api key) |
| `/providers` | choose which providers you have |
| `/clients` | point your own harness at the proxy |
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
router queue add "<task>" ...   # defer work into a cheap tier (see below)
router queue list | next | done | fail | cancel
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
above are from that trace -- see [Performance](perf.md#5-batch-flex-scheduling-done).

### `queue`: deferrable work

`--tier` decides *where* a turn goes; the queue decides *when*. Anything that can
wait -- overnight jobs, bulk summaries, test triage -- goes in the queue and is
released into the cheap tier:

```console
$ router queue add "summarise every open issue in the tracker" --tier batch
queued q-1798836396-11  [trivial]  tier batch
  would use   bedrock/amazon.nova-micro-v1:0  (cap 55)
  projected   $0.000140 vs $0.000280 interactive  (saves $0.000140)
  dispatch    router queue next   (or: python3 tools/queue_run.py)
```

| command | what |
|---|---|
| `router queue add "<task>"` | defer a job. `--tier batch\|flex\|standard` (default `batch`), `--in SECONDS` or `--by EPOCH` for a deadline, `--est-in` / `--est-out` to state the size, `--class` if you know it |
| `router queue list` | every job, its tier, the model it would use, and what waiting saves. `--json` |
| `router queue next` | what may be dispatched **now**, and why. `--json` for the transport |
| `router queue done <id> --model M` | close a job and book its spend to the ledger |
| `router queue fail <id> --note T` | close a job as failed, recording why |
| `router queue cancel <id>` | drop a job that has not run |

**Two tiers, two behaviours.** `flex` is cheap and available, so it is never held.
`batch` is the cheapest, and is held until the off-peak window
(`queue.batch_window_*` in `catalog/buckets.json`, in local time via
`utc_offset_hours`). That wait *is* the time-shift:

```console
$ router queue list

DEFERRABLE QUEUE  (10 job(s), 10 pending)
  id                     state     tier      class   model                                  cost (list)     saving  note
  q-1798836396-1         pending   batch     code    bedrock/qwen.qwen3-32b-v1:0            $  0.002225 $ 0.002225  outside_window
  ...
  ready now: 0  projected saving $0.000000
  deferring everything pending saves $0.070970 against running it interactively
  batch window (UTC 22:00-6:00) opens in 2h
```

**A deadline beats a discount.** A job that cannot afford to wait for the window is
promoted to a tier that runs immediately, rather than arriving too late:

```console
$ router queue add "summarise the incident timeline" --tier batch --in 600
$ router queue next

READY TO DISPATCH (1 job(s), projected saving $0.000140)
  q-1798836396-11  [trivial] tier flex (deadline_promoted)
      bedrock/amazon.nova-micro-v1:0  $0.000140  (interactive $0.000280, saves $0.000140)
```

Dispatching is not the engine's job, because it depends on which provider you are
actually talking to. `tools/queue_run.py` is the loop, and the submission step is a
command you supply:

```bash
python3 tools/queue_run.py --dry-run                  # show the plan, change nothing
python3 tools/queue_run.py --cmd './submit.sh'        # pipe each job to your script
python3 tools/queue_run.py --cmd '...' --max 5        # dispatch at most 5
```

Each job arrives on the dispatcher's stdin as one JSON object. The dispatcher must
print a JSON object with at least `{"model": "<provider>/<id>"}`, and may add
`{"cost": 0.012, "cached_tok": 1234}`. The job is then closed with
`router queue done`, which books the spend to the ledger -- so work the queue ran
still shows up in the budgets the shadow prices come from. A dispatcher that exits
non-zero, or prints no model, **fails** the job with the reason recorded instead of
losing it.

The queue is an append-only log (`data/queue.ndjson`), folded on read, like the
spend ledger. `router queue done` writes the spend into `data/log.ndjson`, so the
queue and the router share one view of what has been spent.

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
