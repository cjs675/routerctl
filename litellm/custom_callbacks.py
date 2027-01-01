"""
custom_callbacks.py - the LiteLLM <-> router bridge.

  pre-call : ask `router pick <last user msg> --json` which deployment to use,
             then rewrite data["model"]. Emits warnings when a bucket crosses a
             threshold.
  post-call: `router record` the real token usage against the bucket.

Design rule: FAIL OPEN. If the router binary is missing or errors, the request
still goes through on a safe default model. The router must never break your editor.
"""
from __future__ import annotations

import asyncio
import json
import logging
import os
import subprocess
from pathlib import Path

try:  # allow `python3 -m py_compile` without litellm installed
    from litellm.integrations.custom_logger import CustomLogger
except Exception:  # pragma: no cover
    class CustomLogger:  # type: ignore
        pass

log = logging.getLogger("router.policy")

ROOT = Path(os.environ.get("ROUTER_ROOT", Path(__file__).resolve().parent.parent))
ROUTER_BIN = os.environ.get("ROUTER_BIN", str(ROOT / "zig-out" / "bin" / "router"))
SOCKET = os.environ.get("ROUTER_SOCKET", str(ROOT / ".run" / "router.sock"))
DEFAULT_MODEL = os.environ.get("ROUTER_DEFAULT_MODEL", "openrouter/anthropic/claude-haiku-5.5")
TIMEOUT = float(os.environ.get("ROUTER_TIMEOUT", "5"))


def _load_catalog() -> dict:
    try:
        data = json.loads((ROOT / "catalog" / "models.json").read_text())
        return {m["ref"]: m for m in data.get("models", [])}
    except Exception as e:  # pragma: no cover
        log.warning("router: cannot load catalog: %s", e)
        return {}


CATALOG = _load_catalog()


def _router(args: list[str], timeout: float = TIMEOUT) -> str | None:
    try:
        p = subprocess.run([ROUTER_BIN, *args], capture_output=True, text=True, timeout=timeout)
        if p.returncode != 0:
            log.warning("router: exit %s: %s", p.returncode, (p.stderr or "").strip()[:200])
            return None
        return p.stdout.strip()
    except Exception as e:
        log.warning("router: subprocess failed: %s", e)
        return None


async def _router_async(args: list[str], timeout: float = TIMEOUT) -> str | None:
    """Awaitable `router` call.

    The hooks run on the proxy's event loop, so a blocking `subprocess.run` would
    serialise every concurrent request behind the router. This never blocks.
    """
    try:
        proc = await asyncio.create_subprocess_exec(
            ROUTER_BIN, *args,
            stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.PIPE,
        )
        out, err = await asyncio.wait_for(proc.communicate(), timeout=timeout)
        if proc.returncode != 0:
            log.warning("router: exit %s: %s", proc.returncode, (err or b"").decode()[:200])
            return None
        return (out or b"").decode().strip()
    except Exception as e:
        log.warning("router: subprocess failed: %s", e)
        return None


async def _socket_call(payload: dict) -> str | None:
    """One JSON request/response over the daemon socket. None if unavailable."""
    try:
        reader, writer = await asyncio.open_unix_connection(SOCKET)
        writer.write((json.dumps(payload) + "\n").encode())
        await writer.drain()
        line = await reader.readline()
        writer.close()
        try:
            await writer.wait_closed()
        except Exception:
            pass
        return line.decode().strip() or None
    except Exception:
        return None


async def _pick(text: str, est_in: int) -> str | None:
    """Prefer the resident daemon; fall back to a one-shot process."""
    out = await _socket_call({"cmd": "pick", "task": text, "est_in": est_in, "est_out": 1500})
    if out is not None:
        return out
    return await _router_async(["pick", text, "--json", "--est-in", str(est_in), "--est-out", "1500"])


async def _record(bucket: str, ref: str, in_tok: int, out_tok: int, klass: str, cached: int = 0) -> None:
    ok = await _socket_call({"cmd": "record", "bucket": bucket, "model": ref, "class": klass,
                             "in_tok": in_tok, "out_tok": out_tok, "cost": 0, "cached_tok": cached})
    if ok is not None:
        return
    await _router_async(["record", "--bucket", bucket, "--model", ref, "--class", klass,
                         "--in", str(in_tok), "--out", str(out_tok), "--cached", str(cached)])


async def _observe(ref: str, rem, lim, rst) -> None:
    ok = await _socket_call({"cmd": "observe", "model": ref, "remaining": rem,
                             "limit": lim, "reset_at": rst or 0})
    if ok is not None:
        return
    args = ["observe", "--model", ref]
    if rem is not None:
        args += ["--remaining", str(rem)]
    if lim is not None:
        args += ["--limit", str(lim)]
    if rst is not None:
        args += ["--reset", str(rst)]
    await _router_async(args)


def _last_user_text(data: dict) -> str:
    for m in reversed(data.get("messages") or []):
        if m.get("role") != "user":
            continue
        c = m.get("content")
        if isinstance(c, str):
            return c
        if isinstance(c, list):
            return " ".join(p.get("text", "") for p in c if isinstance(p, dict))
    return ""


def _chars(data: dict) -> int:
    total = 0
    for m in data.get("messages") or []:
        c = m.get("content")
        if isinstance(c, str):
            total += len(c)
        elif isinstance(c, list):
            total += sum(len(p.get("text", "")) for p in c if isinstance(p, dict))
    return total


def _usage(response_obj) -> tuple[int, int]:
    u = getattr(response_obj, "usage", None)
    if u is None and isinstance(response_obj, dict):
        u = response_obj.get("usage")
    if u is None:
        return (0, 0)

    def get(k: str) -> int:
        v = u.get(k) if isinstance(u, dict) else getattr(u, k, 0)
        return int(v or 0)

    return (get("prompt_tokens"), get("completion_tokens"))


def _cached_tokens(response_obj) -> int:
    """Input tokens the provider billed as a cache read, if it reports them."""
    u = getattr(response_obj, "usage", None)
    if u is None and isinstance(response_obj, dict):
        u = response_obj.get("usage")
    if u is None:
        return 0

    def field(name):
        v = u.get(name) if isinstance(u, dict) else getattr(u, name, None)
        try:
            return int(v) if v else 0
        except Exception:
            return 0

    det = u.get("prompt_tokens_details") if isinstance(u, dict) else getattr(u, "prompt_tokens_details", None)
    if det is not None:
        v = det.get("cached_tokens") if isinstance(det, dict) else getattr(det, "cached_tokens", None)
        if v:
            return int(v)
    return field("cache_read_input_tokens") or field("cached_tokens")


class _PolicyHandler(CustomLogger):
    async def async_pre_call_hook(self, user_api_key_dict, cache, data, call_type):
        try:
            text = _last_user_text(data)
            est_in = max(1, _chars(data) // 4)
            meta: dict = {}
            out = await _pick(text, est_in)
            if out:
                try:
                    meta = json.loads(out)
                except Exception:
                    meta = {}
            ref = meta.get("ref") or DEFAULT_MODEL
            if ref not in CATALOG:
                log.warning("router: pick %s not in catalog; defaulting", ref)
                ref = DEFAULT_MODEL
            data["model"] = ref
            data.setdefault("metadata", {})["router"] = {
                k: meta.get(k)
                for k in (
                    "task_class", "bucket", "kind", "capability", "bar",
                    "lambda", "effective_cost_usd", "cash_cost_usd",
                    "warn_level", "warn_pct", "swapped", "swap_reason",
                    "prev_ref", "session_turns",
                )
            }
            if meta.get("swapped") and meta.get("swap_reason") not in (None, "", "none"):
                log.warning(
                    "router: swapped %s -> %s (%s)",
                    meta.get("prev_ref") or "-", ref, meta.get("swap_reason"),
                )
            if meta.get("warn_level"):
                log.warning(
                    "router: bucket %s at %.0f%% (warn %s%%) -> %s",
                    meta.get("bucket"), meta.get("warn_pct") or 0, meta.get("warn_level"), ref,
                )
        except Exception as e:
            log.warning("router: pre-call hook error: %s", e)
        return data

    async def async_log_success_event(self, kwargs, response_obj, start_time, end_time):
        try:
            ref = kwargs.get("model") or (kwargs.get("litellm_params") or {}).get("model") or ""
            entry = CATALOG.get(ref)
            if not entry:
                return
            in_tok, out_tok = _usage(response_obj)
            if in_tok or out_tok:
                md = (kwargs.get("litellm_params") or {}).get("metadata") or {}
                klass = (md.get("router") or {}).get("task_class") or ""
                await _record(entry["bucket"], ref, in_tok, out_tok, klass, _cached_tokens(response_obj))
            await self._observe_headers(kwargs, ref)
        except Exception as e:
            log.warning("router: log hook error: %s", e)

    @staticmethod
    async def _observe_headers(kwargs, ref: str) -> None:
        """Feed provider rate-limit headers into the ledger (OpenRouter sends these)."""
        try:
            slo = kwargs.get("standard_logging_object") or {}
            hdrs = slo.get("response_headers") or kwargs.get("response_headers")
            if not isinstance(hdrs, dict):
                return
            low = {k.lower(): v for k, v in hdrs.items()}
            rem, lim, rst = low.get("x-ratelimit-remaining"), low.get("x-ratelimit-limit"), low.get("x-ratelimit-reset")
            if rem is None and lim is None:
                return
            await _observe(
                ref,
                int(float(rem)) if rem is not None else None,
                int(float(lim)) if lim is not None else None,
                int(float(rst)) if rst is not None else None,
            )
        except Exception:
            pass


proxy_handler_instance = _PolicyHandler()
