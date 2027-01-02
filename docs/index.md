# router

A spend-aware, **expiry-first** model router. It picks the cheapest model that
clears the capability bar for a task, and a *head* (most capable, cheapest of the
capable) for planning turns -- across OpenRouter, Bedrock, Alibaba (Qwen),
Vertex/Gemini, Azure and Copilot.

```bash
routerctl          # build + start the proxy + fullscreen dashboard, all in one
```

!!! abstract "The idea in one line"
    Don't route to the *cheapest* model -- route to the cheapest model **given which
    dollars you would otherwise waste**.

## Why that's not the same thing

Every "budget" here is a different kind of money, and it changes what "cheapest"
means:

| funding source | expiry/limit | how routing values it |
|---|---|---|
| Free or rate-limited quota | provider-defined reset | utilization-based |
| Trial or prepaid credit | provider-defined expiry | may be near-free while it would otherwise expire unused |
| Subscription | provider-defined billing cycle/limits | utilization-based |
| Cash | no expiry | real spend |

A naive `min($/token)` sorter burns cash while expiring credits go unused. The
shadow price $\lambda$ of each bucket is computed from its remaining budget and
observed demand; actual balances and expiry dates depend on each user's account.
See [Design](design.md) for the derivation.

## Deferrable work: flex and batch

Work that can wait -- overnight jobs, bulk summaries, test triage -- can go to a
provider's flex/batch tier for about **half price**:

```bash
router pick "summarise every open issue" --tier flex
```

The discount is applied **per provider**, and that is not a detail. A multiplier
applied to every provider scales all candidates equally, so it cannot change a
single routing decision -- it would only shrink the number on the screen. Only a
provider that really offers the tier is discounted, which is what lets a
flex-capable model overtake a cheaper rival that has no flex tier. Measured on the
reference trace: the session policy goes from \$0.1419 to **\$0.0710**, and the two
`hard` turns change provider rather than just getting cheaper. See
[Performance](perf.md#5-batch-flex-scheduling-done).

Routing decides *where*; it cannot decide *when*, and for deferrable work the when
is the saving. `router queue` is that half -- hold the work, release it into the
window, and promote it out again if a deadline would otherwise be missed:

```bash
router queue add "summarise every open issue" --tier batch
router queue list                     # held: deferring saves $0.070970
python3 tools/queue_run.py --dry-run   # then drain it
```

## Architecture

```
                 your tools (opencode, IDE, curl)
                              |  OpenAI-compatible
                              v
              +-----------------------------------+
              |  LiteLLM proxy   (:4000)          |   transport: auth, SSE,
              |  pre-call hook --------------+    |   retries, catalog deployments
              |  success hook -----------+   |    |
              +--------------------------+---+----+
                                         |   |  `router pick --json`
                                         |   v
              +--------------------------+--------+
              |  router (Zig) -- policy brain      |
              |  classify -> bar -> effective cost  |
              |  ledger - shadow prices (LP dual) |
              +-----------------------------------+
```

- **`router` (Zig)** -- the *policy brain*: pure, tested decision logic and the
  shadow-price solver.
- **LiteLLM** -- the *transport*: an OpenAI-compatible endpoint that streams to the
  providers. See [LiteLLM bridge](bridge.md).
- **`routerctl`** -- the *control plane*: one command, manages the proxy, and
  gives you a fullscreen dashboard and shell.

## Get started

The v0.2.0 release has not been published yet. Its release workflow will publish
the no-Zig installer and package-manager assets. Until then, install from a
source checkout, which requires Zig 0.17.1+ and Python 3.11+. After v0.2.0 is
published, install the prebuilt CLI and engine on Apple Silicon macOS or Linux:

```bash
curl -fsSL https://github.com/cjs675/routerctl/releases/download/v0.2.0/install.sh | sh
```

The proxy uses LiteLLM, installed in the app's Python virtual environment:

```bash
cd "${XDG_DATA_HOME:-$HOME/.local/share}/routerctl"
```

Install [uv](https://docs.astral.sh/uv/getting-started/installation/) if needed
(Homebrew installs it automatically), then:

```bash
uv venv .venv --python 3.12
uv pip install --python .venv/bin/python "litellm[proxy]"
routerctl doctor
```

Then run `routerctl setup` to select providers and configure their credentials.
The CLI starts the proxy and opens the dashboard; press `s` for the chat shell,
or choose **shell** from the command palette. Type `/help` for commands and
`/quit` to leave. Homebrew and Linux package-manager assets are listed in the
[installation guide](cli.md#installation).

**Do I need an API key?** Configure credentials for at least one selected
provider. Most use API keys; Bedrock can use the AWS CLI credential chain.

**Something not working?** Run `routerctl doctor`. It checks everything in order
and tells you the one thing that is missing.

**What does it cost?** routerctl is open-source; provider usage is billed by the
provider. `routerctl ledger` shows recorded spend and configured budget data.
`routerctl down` stops the proxy and routing daemon.

## Quickstart

```bash
# 1. install the prebuilt CLI and engine (no Zig toolchain)
curl -fsSL https://github.com/cjs675/routerctl/releases/download/v0.2.0/install.sh | sh

# 2. install the proxy dependency
cd "${XDG_DATA_HOME:-$HOME/.local/share}/routerctl"
uv venv .venv --python 3.12
uv pip install --python .venv/bin/python "litellm[proxy]"

# 3. configure credentials/providers and start
routerctl setup
routerctl
```

For Zig library consumers or source development, see the [README installation
section](https://github.com/cjs675/routerctl#zig-library).

The dashboard's provider/model counts, balances, and selected model are dynamic
per profile and credentials. A schematic layout:

```
+--------------------------------------------------------------------------+
| routerctl   ~~~ live 3D Braille ribbon ~~~                proxy up       |
|  1 Providers N   2 Models N   3 Budgets N   4 Queue N      theme Atelier   |
+-----------------------------------------+--------------------------------+
| > provider                    N models  | Provider  selected provider    |
|   funding   account-specific           | credentials  configured        |
|   flex      provider-specific          | models       routing catalog    |
+-----------------------------------------+--------------------------------+
| jk move   Space toggle   / find   ^P commands   t theme   q quit        |
+--------------------------------------------------------------------------+
```

Press `s` for the chat shell, or choose **shell** from the command palette
(`Ctrl+P` or `:`). The shell greets you with the current head model and budget:

```
  routerctl  head: <selected model>  bucket: <funding bucket>  lambda: <value>
  type /help for commands, /quit to exit

router> refactor the caching layer
```

The first message is routed by class; `/ledger` shows the spend, `/rebalance`
recomputes the shadow prices, `/head` shows the leader.

## The interface

`routerctl` ships a built-in truecolor terminal UI modelled on
[jobctl](https://docs.jobctl.systems): a gradient half-block wordmark, a live 3D
twisted ribbon shader projected onto Braille dots, rounded split panes, a live
inspector and a command palette. It is terminal-native -- instant startup,
SSH-safe, no WebGL or browser runtime.

- **Dashboard** (`routerctl tui`, aliases `ui`/`board`): four live tabs --
  Providers, Models, Budgets and Queue. `Space` toggles a provider, `Enter` pins
  a model, `u` unpins, `/` filters, `r` reloads, `c` shows how to connect your
  own client, and `Ctrl+P` opens the palette. Picking a model opens the client
  panel automatically, so existing harnesses need no changes.
- **Setup** (`routerctl setup`): the same TUI as a checkbox multi-select with the
  provider inspector alongside.
- **Picker** (`routerctl pick`): Auto/provider list, then a model list with price,
  capability, bucket, prompt-cache rate and flex eligibility in the inspector.
- **Themes**: six themes -- five low-saturation editorial palettes (dark and
  light) plus Terminal. Press `t` in any screen to cycle and persist the choice,
  `v` to pause ribbon motion (or set `ROUTERCTL_NO_MOTION=1`). Colour respects `NO_COLOR` (when non-empty), stays
  clean in pipes, and falls back from truecolor to 256-colour to the basic 16.
- **Safety**: raw mode and the alternate screen are restored on normal exit,
  `Esc`, `Ctrl-C`, `SIGTERM` and resize; `--color=never`/`--theme` still work.

See the [CLI reference](cli.md#the-fullscreen-dashboard) for every keybinding.

Update through the same channel you used to install: reinstall the latest
Homebrew formula or Linux package, or rerun the curl installer. `routerctl
upgrade` is for Git-checkout installs; it fetches and fast-forwards safely,
rebuilds when the engine changed, and warns if a running proxy needs a restart.

Point your editor at it with `routerctl clients`.

`routerctl doctor` tells you exactly what's missing.

## Where to next

- **[Design](design.md)** -- the routing LP, its dual, and the shadow-price solver.
- **[LiteLLM bridge](bridge.md)** -- how requests actually get routed.
- **[CLI](cli.md)** -- every command.
