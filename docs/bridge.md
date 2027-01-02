# LiteLLM bridge

The router decides **what** to call; LiteLLM does the calling. `litellm/` is the
glue.

```
litellm/
  gen_config.py        generates config.yaml (one deployment per catalog model)
  custom_callbacks.py  the pre-call / success hooks
  run.sh               build + refresh catalog + launch the proxy
  .env.example         provider keys
```

## Deployments

`gen_config.py` emits one deployment per catalog model, with `model_name` set to
the **router ref** so the hook can simply assign `data["model"] = <ref>`:

```yaml
model_list:
  - model_name: "openrouter/anthropic/claude-haiku-5.5"
    litellm_params:
      model: "openrouter/anthropic/claude-haiku-5.5"
      api_key: os.environ/OPENROUTER_API_KEY
  - model_name: "bedrock/amazon.nova-lite-v1:0"
    litellm_params:
      model: "bedrock/us.amazon.nova-lite-v1:0"   # Nova via inference profile
      aws_region_name: us-east-2

litellm_settings:
  callbacks: custom_callbacks.proxy_handler_instance
  drop_params: true
```

Re-run it whenever the catalog changes (`routerctl --refresh` does this).

## The hook

```python
class _PolicyHandler(CustomLogger):
    async def async_pre_call_hook(self, user_api_key_dict, cache, data, call_type):
        out = _router(["pick", <last user message>, "--json", "--est-in", ...])
        data["model"] = json.loads(out)["ref"]      # rewrite the target
        return data

    async def async_log_success_event(self, kwargs, response_obj, start_time, end_time):
        _router(["record", "--bucket", ..., "--in", ..., "--out", ...])
```

Two rules the bridge follows:

1. **Fail open.** If the router binary is missing or errors, `data["model"]` falls
   back to `ROUTER_DEFAULT_MODEL` and the request still goes through. The router
   must never break your editor.
2. **Observe, don't guess.** Rate-limit headers returned by the provider are read
   after each call and fed to `router observe`, which is what makes the 50 / 75 %
   warnings trustworthy.

## Running it

The v0.2.0 prebuilt release has not been published yet. Until it is available,
install from a source checkout. The commands below apply after the release is
published.

```bash
# For a prebuilt CLI install, from its app directory:
uv venv .venv --python 3.12
uv pip install --python .venv/bin/python "litellm[proxy]"
routerctl doctor
routerctl
```

The prebuilt CLI/engine does not require Zig. The source checkout's
`./litellm/run.sh` builds the Zig engine and therefore does require Zig; use that
script for development rather than for a prebuilt install. Copy
`litellm/.env.example` to `.env` and fill in the provider credentials if you
manage the environment file yourself; `routerctl setup` can configure provider
credentials interactively.

Then point any OpenAI-compatible client at `http://127.0.0.1:4000` with
`Authorization: Bearer $LITELLM_MASTER_KEY`. Because the hook rewrites the model
on every call, clients can just send `model: "auto"`. `routerctl clients` prints
the exact steps per tool and can write the universal env vars for you.

The whole thing is managed for you by [`routerctl`](cli.md#routerctl) -- no second
terminal. That includes `router serve`, a small daemon on `.run/router.sock` that
answers routing decisions over a Unix socket (0.15 ms, versus ~2.6 ms to spawn a
process per request). The hook prefers the socket and falls back to spawning if
the daemon is not running, so it works either way.

The daemon request also takes a `tier` field (`standard`, `flex` or `batch`), so a
deferrable scheduler can ask for the cheaper tier over the same socket; an
unrecognised name falls back to `standard`. The interactive hook does not send one,
so nothing changes for it -- an editor session is always priced at standard list.

## Deferrable work: the queue's transport

An editor session is never deferred, so the queue is a separate path rather than a
hook. `router queue add` writes a job; the engine decides *when* it may run and *at
which tier*; and the submission step is left to you, because it depends on which
provider you are actually talking to:

```
router queue next --json        ->  [ {id, task, class, tier, model, bucket, cost_usd, ...} ]
                                       |
                                       v   tools/queue_run.py --cmd '<your transport>'
                                    submit to the provider's batch endpoint
                                       |
router queue done <id> --model M  <-  {"model": "...", "cost": 0.012, "cached_tok": 1234}
```

That is the whole boundary: one JSON object in, one JSON object out. `queue done`
books the spend into `data/log.ndjson`, so deferred work lands in the same ledger
the shadow prices are computed from -- the queue cannot quietly spend outside the
budgets. A dispatcher that fails marks the job failed with the reason rather than
losing it.

## Providers

| router provider | LiteLLM prefix | notes |
|---|---|---|
| `openrouter` | `openrouter/` | live prices; `:free` models |
| `bedrock` | `bedrock/` | Nova via `us.` inference profile |
| `alibaba` | `dashscope/` | Qwen only, international endpoint |
| `gemini` | `vertex_ai/` | route via Vertex so GCP credits apply |
| `azure` | `azure/` | *manual*: enter your deployment name |
| `copilot` | `github_copilot/` | *manual*: no official API |

Only providers in your [profile](cli.md#which-providers-do-you-have) are ever
routed to, so the hook cannot pick one you don't have. Providers marked *manual*
(Azure, Copilot) take their model name from your entry in `catalog/manual.json`
rather than from a generated catalog.

`routerctl models --available` currently verifies live account access for
OpenRouter and Bedrock only. Other selected providers are labeled unsupported;
catalog membership alone does not mean a credential can use that model.

!!! warning "What the Bedrock credits do *not* cover"
    Claude **and** OpenAI GPT-5.x/6.x are billed through AWS Marketplace, so they
    live in their own `bedrock_spend` bucket at $\lambda = 1$ -- real money. The
    credits cover only natively-priced models (Nova, DeepSeek, Qwen, gpt-oss, GLM,
    Kimi, Mistral, ...).
