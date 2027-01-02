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

| provider | kind | amount | expires | $\lambda$ |
|---|---|---:|---|---|
| OpenRouter `:free` | rate-limited quota | -- | daily reset | ~0 |
| Alibaba (Qwen) | prepaid credit | \$90 | **90 days** | 0 if we'd waste it |
| Copilot Pro | subscription | -- | monthly | ~0 |
| Bedrock native | prepaid credit | \$100 | 2027-07-01 | 0 if we'd waste it |
| GCP -> Vertex | prepaid credit | ~\$80 | ? | 0 if we'd waste it |
| Azure (students) | prepaid credit | \$100 | ? | 0 if we'd waste it |
| OpenRouter cash | **real money** | ~\$4 | never | 1 |

A naive `min($/token)` sorter burns your cash and lets expiring credits rot. The
$\lambda$ column is the **shadow price** of each bucket -- its marginal value to
you -- and it is computed, not guessed. See [Design](design.md) for the derivation.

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
              |  pre-call hook --------------+    |   retries, 66 deployments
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

Three commands. That is the whole thing.

```bash
uv pip install "litellm[proxy]"     # 1. the transport that talks to providers
./routerctl install                 # 2. put `routerctl` on your PATH (once)
routerctl                           # 3. go
```

Then just talk to it:

```
you> write me a haiku about caching
```

`routerctl` builds the engine, works out the cheapest model that can do the job,
starts the proxy in the background and opens the fullscreen dashboard. Press `s`
for the chat shell, or choose **shell** from the command palette. Type `/help` for the
other commands, `/quit` to leave.

**Do I need an API key?** Yes, one. The first run asks which providers you have,
then asks for the key and saves it. Pick whichever one you have.

**Something not working?** Run `routerctl doctor`. It checks everything in order
and tells you the one thing that is missing.

**What does it cost?** Nothing until you send a message. `routerctl ledger` shows
what has been spent and when each credit expires. `routerctl down` stops
everything.

## Quickstart

```bash
# 1. prerequisites
git clone https://github.com/cjs675/routerctl && cd routerctl
zig --version                       # 0.17+
uv pip install "litellm[proxy]"     # or: pip install "litellm[proxy]"

# 2. one-time: put it on PATH
./routerctl install

# 3. go - from anywhere
routerctl                           # build + proxy + fullscreen dashboard
```

No key yet? First run asks which providers you have, then opens the picker.

You land in the fullscreen dashboard (or the pipe-safe board when stdout is not a
TTY):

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

Press `s` for the chat shell, or choose **shell** from the command palette
(`Ctrl+P` or `:`). The shell greets you with the current head model and budget:

```
  routerctl  head: bedrock/openai.gpt-6.1-terra  bucket: bedrock_credit  lambda: 0
  type /help for commands, /quit to exit

router> refactor the caching layer
```

The first message is routed by class; `/ledger` shows the spend, `/rebalance`
recomputes the shadow prices, `/head` shows the leader.

## The interface

`routerctl` ships a zero-dependency truecolor terminal UI modelled on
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

Stay current with `routerctl upgrade`: it fetches `origin`, fast-forwards
safely, rebuilds when the engine changed, and warns if a running proxy needs a
restart. `routerctl upgrade --check` just reports what is waiting.

Point your editor at it with `routerctl clients`.

`routerctl doctor` tells you exactly what's missing.

## Where to next

- **[Design](design.md)** -- the routing LP, its dual, and the shadow-price solver.
- **[LiteLLM bridge](bridge.md)** -- how requests actually get routed.
- **[CLI](cli.md)** -- every command.
