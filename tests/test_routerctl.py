"""Regression tests for routerctl's presentation and post-pick flow.

Run with: python3 -m unittest discover -s tests -v
"""
from __future__ import annotations

import contextlib
import importlib.machinery
import importlib.util
import io
import json
import os
import stat
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "py"))

from routerctl import theme as T  # noqa: E402
from routerctl import tui as TUI  # noqa: E402

loader = importlib.machinery.SourceFileLoader("routerctl_cli", str(ROOT / "routerctl"))
spec = importlib.util.spec_from_loader("routerctl_cli", loader)
rc = importlib.util.module_from_spec(spec)
assert spec.loader is not None
loader.exec_module(rc)


def _tabs() -> tuple[list[TUI.TabSpec], str, str]:
    item = TUI.ListItem(
        value="bedrock/test-model",
        title="bedrock/test-model",
        subtitle="ready",
        status="ok",
        inspector_title="bedrock/test-model",
        inspector_lines=[("model", "bedrock/test-model", "accent")],
    )
    tabs = [
        TUI.TabSpec(name="Providers", badge="1", items=[TUI.ListItem(value="p", title="p")], list_title="Providers"),
        TUI.TabSpec(name="Models", badge="1", items=[item], list_title="Models"),
    ]
    return tabs, "proxy up", "ok"


class PickNextStepsTests(unittest.TestCase):
    def test_pick_shows_harness_agnostic_next_steps(self):
        models = [{
            "ref": "bedrock/test-model",
            "provider": "bedrock",
            "cap": 90,
            "in": 1.0,
            "out": 2.0,
            "bucket": "bedrock_credit",
            "id": "test",
            "source": "test",
        }]
        reg = {"providers": {"bedrock": {"enabled": True}}}
        saved: list[tuple[str, str]] = []
        out = io.StringIO()
        T.configure("never")
        rc.C = rc._palette()
        with mock.patch.object(rc, "load_env", lambda: None), \
             mock.patch.object(rc, "load_catalog", lambda: (models, reg)), \
             mock.patch.object(rc, "ensure_key", lambda *a, **k: True), \
             mock.patch.object(rc, "write_pin", lambda ref, provider="": saved.append((ref, provider))), \
             mock.patch.object(rc, "host_port", lambda: ("127.0.0.1", 4000)), \
             mock.patch.object(rc, "master_key", lambda: "sk-test"), \
             contextlib.redirect_stdout(out):
            code = rc.cmd_pick(["--select", "bedrock/test-model"])
        self.assertEqual(code, 0)
        self.assertEqual(saved, [("bedrock/test-model", "bedrock")])
        text = out.getvalue()
        for phrase in (
            "routerctl clients",
            "routerctl clients --env",
            "http://127.0.0.1:4000/v1",
            "$LITELLM_MASTER_KEY",
            "built-in shell",
            "bedrock/test-model",
        ):
            self.assertIn(phrase, text)
        self.assertNotIn("sk-test", text)
        self.assertNotIn("Start coding: ./routerctl", text)

    def test_pick_shows_default_master_key_literally(self):
        models = [{
            "ref": "bedrock/test-model",
            "provider": "bedrock",
            "cap": 90,
            "in": 1.0,
            "out": 2.0,
            "bucket": "bedrock_credit",
            "id": "test",
            "source": "test",
        }]
        reg = {"providers": {"bedrock": {"enabled": True}}}
        out = io.StringIO()
        T.configure("never")
        rc.C = rc._palette()
        with mock.patch.object(rc, "load_env", lambda: None), \
             mock.patch.object(rc, "load_catalog", lambda: (models, reg)), \
             mock.patch.object(rc, "ensure_key", lambda *a, **k: True), \
             mock.patch.object(rc, "write_pin", lambda ref, provider="": None), \
             mock.patch.object(rc, "host_port", lambda: ("127.0.0.1", 4000)), \
             mock.patch.object(rc, "master_key", lambda: "sk-local-dev"), \
             contextlib.redirect_stdout(out):
            code = rc.cmd_pick(["--select", "bedrock/test-model"])
        self.assertEqual(code, 0)
        self.assertIn("sk-local-dev", out.getvalue())


class EnvPermissionsTests(unittest.TestCase):
    def test_set_env_var_writes_private_env_file(self):
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            env = root / ".env"
            env.write_text("OLD=1\n", encoding="utf-8")
            env.chmod(0o644)
            with mock.patch.object(rc, "ROOT", root):
                rc.set_env_var("NEW", "secret")
            self.assertEqual(env.read_text(encoding="utf-8"), "OLD=1\nNEW=secret\n")
            mode = env.stat().st_mode & 0o777
            self.assertEqual(mode, 0o600)

    def test_set_env_var_creates_new_private_env_file(self):
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            with mock.patch.object(rc, "ROOT", root):
                rc.set_env_var("API_KEY", "secret")
            env = root / ".env"
            self.assertTrue(env.exists())
            self.assertEqual(env.read_text(encoding="utf-8"), "API_KEY=secret\n")
            mode = env.stat().st_mode & 0o777
            self.assertEqual(mode, 0o600)


class ClientsOutputTests(unittest.TestCase):
    def test_clients_masks_custom_master_key(self):
        out = io.StringIO()
        T.configure("never")
        rc.C = rc._palette()
        with mock.patch.object(rc, "load_env", lambda: None), \
             mock.patch.object(rc, "host_port", lambda: ("127.0.0.1", 4000)), \
             mock.patch.object(rc, "master_key", lambda: "sk-real-secret"), \
             mock.patch.object(rc, "read_pin", lambda: ""), \
             contextlib.redirect_stdout(out):
            code = rc.cmd_clients([])
        self.assertEqual(code, 0)
        text = out.getvalue()
        self.assertIn("$LITELLM_MASTER_KEY", text)
        self.assertNotIn("sk-real-secret", text)

    def test_clients_shows_default_master_key(self):
        out = io.StringIO()
        T.configure("never")
        rc.C = rc._palette()
        with mock.patch.object(rc, "load_env", lambda: None), \
             mock.patch.object(rc, "host_port", lambda: ("127.0.0.1", 4000)), \
             mock.patch.object(rc, "master_key", lambda: "sk-local-dev"), \
             mock.patch.object(rc, "read_pin", lambda: ""), \
             contextlib.redirect_stdout(out):
            code = rc.cmd_clients([])
        self.assertEqual(code, 0)
        self.assertIn("sk-local-dev", out.getvalue())


class _FakeScreen:
    fd = 0

    def __enter__(self):
        return self

    def __exit__(self, *_):
        return False


class _ScriptedKeys:
    def __init__(self, keys: list[str]):
        self.keys = list(keys)

    def read(self, timeout: float):
        if not self.keys:
            return "eof"
        return self.keys.pop(0)


class DashboardClientsOverlayTests(unittest.TestCase):
    def setUp(self):
        T.configure("never")

    def _run(self, keys, *, clients_info=None, initial_clients=False, actions=None):
        frames: list[tuple[str, str, str] | None] = []
        orig = TUI.render_dashboard_screen

        def spy(*args, **kwargs):
            frames.append(kwargs.get("clients"))
            return orig(*args, **kwargs)

        tabs, status_top, status_role = _tabs()
        with mock.patch.object(TUI, "_AltScreen", lambda: _FakeScreen()), \
             mock.patch.object(TUI, "_KeyReader", lambda fd: _ScriptedKeys(keys)), \
             mock.patch.object(TUI, "_term_size", lambda: (100, 28)), \
             mock.patch.object(TUI, "render_dashboard_screen", spy), \
             contextlib.redirect_stdout(io.StringIO()):
            TUI.run_dashboard(
                load_tabs=lambda: (tabs, status_top, status_role),
                actions=actions or {},
                palette_commands=[],
                clients_info=clients_info,
                initial_clients=initial_clients,
            )
        return frames

    def test_renders_client_connection_overlay(self):
        tabs, status_top, status_role = _tabs()
        clients = ("http://127.0.0.1:4000/v1", "sk-test", "bedrock/test-model")
        for w, h in ((100, 30), (60, 20), (40, 12)):
            cv, _ = TUI.render_dashboard_screen(
                w, h, T.find("Atelier"), 0.0, False,
                tabs=tabs, active_tab=0, idx=0, top=0, query="",
                status_top=status_top, status_role=status_role,
                hints=[("jk", "move"), ("q", "quit")],
                clients=clients,
            )
            lines = cv.to_plain().splitlines()
            self.assertEqual(len(lines), h)
            self.assertTrue(all(len(line) <= w for line in lines))
            if w >= 60:
                plain = "\n".join(lines)
                for phrase in (
                    "Use this model",
                    "http://127.0.0.1:4000/v1",
                    "routerctl clients",
                    "--env",
                    "built-in shell",
                    "bedrock/test-model",
                ):
                    self.assertIn(phrase, plain)

    def test_initial_clients_overlay_opens_and_esc_closes(self):
        info = ("http://127.0.0.1:4000/v1", "sk-test", "bedrock/test-model")
        frames = self._run(["esc", "q"], clients_info=lambda: info, initial_clients=True)
        self.assertEqual(frames[0], info)
        self.assertIsNone(frames[1])

    def test_c_key_opens_clients_overlay(self):
        info = ("http://127.0.0.1:4000/v1", "sk-test", "bedrock/test-model")
        frames = self._run(["c", "esc", "q"], clients_info=lambda: info)
        self.assertIsNone(frames[0])
        self.assertEqual(frames[1], info)

    def test_pin_action_opens_clients_overlay(self):
        info = ("http://127.0.0.1:4000/v1", "sk-test", "bedrock/test-model")
        actions = {"enter": lambda tab_i, item: "pinned" if tab_i == 1 else None}
        frames = self._run(["2", "enter", "esc", "q"], clients_info=lambda: info, actions=actions)
        self.assertIn(info, frames)


class LiveProviderBalanceTests(unittest.TestCase):
    class _Response:
        def __init__(self, payload):
            self.payload = payload
        def __enter__(self):
            return self
        def __exit__(self, *_):
            return False
        def read(self):
            return json.dumps(self.payload).encode("utf-8")

    def test_openrouter_credits_returns_remaining_without_secret(self):
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            cfg = {"base_url": "https://openrouter.ai/api/v1", "api_key_env": "OPENROUTER_API_KEY"}
            with mock.patch.object(rc, "ROOT", root), \
                 mock.patch.dict(os.environ, {"OPENROUTER_API_KEY": "sk-or-secret"}, clear=False), \
                 mock.patch.object(rc.urllib.request, "urlopen",
                                   return_value=self._Response({"data": {"total_credits": 10.0, "total_usage": 3.25}})):
                result = rc.live_provider_balance("openrouter", cfg)
            self.assertIsNotNone(result)
            self.assertEqual(result["remaining_usd"], 6.75)
            self.assertEqual(result["source"], "live:openrouter")
            self.assertNotIn("sk-or-secret", json.dumps(result))

    def test_openrouter_cache_hit_does_not_poll(self):
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            (root / "data").mkdir()
            (root / "data" / "provider_balances.json").write_text(json.dumps({
                "openrouter": {"provider": "openrouter", "remaining_usd": 4.5,
                               "source": "live:openrouter", "fetched_at": int(rc.time.time())}
            }))
            cfg = {"base_url": "https://openrouter.ai/api/v1", "api_key_env": "OPENROUTER_API_KEY"}
            with mock.patch.object(rc, "ROOT", root), \
                 mock.patch.dict(os.environ, {"OPENROUTER_API_KEY": "sk-or-secret"}, clear=False), \
                 mock.patch.object(rc.urllib.request, "urlopen", side_effect=AssertionError("should use cache")):
                result = rc.live_provider_balance("openrouter", cfg)
            self.assertEqual(result["remaining_usd"], 4.5)


if __name__ == "__main__":
    unittest.main()


class ClientsJsonTests(unittest.TestCase):
    def test_clients_json_reports_endpoint_and_pin_without_secret(self):
        out = io.StringIO()
        with mock.patch.object(rc, "load_env", lambda: None), \
             mock.patch.object(rc, "host_port", lambda: ("127.0.0.1", 4000)), \
             mock.patch.object(rc, "master_key", lambda: "sk-secret-custom"), \
             mock.patch.object(rc, "read_pin", lambda: "bedrock/test-model"), \
             contextlib.redirect_stdout(out):
            code = rc.cmd_clients(["--json"])
        self.assertEqual(code, 0)
        data = json.loads(out.getvalue())
        self.assertEqual(data["schema_version"], 1)
        self.assertEqual(data["endpoint"], "http://127.0.0.1:4000/v1")
        self.assertEqual(data["base_url"], "http://127.0.0.1:4000/v1")
        self.assertEqual(data["model"], "auto")
        self.assertEqual(data["pin"], "bedrock/test-model")
        self.assertEqual(data["master_key_env"], "LITELLM_MASTER_KEY")
        self.assertTrue(data["master_key_set"])
        self.assertFalse(data["master_key_is_default"])
        self.assertNotIn("sk-secret-custom", out.getvalue())
        self.assertNotIn("api_key", data)
        self.assertNotIn("OPENAI_API_KEY", data.get("env", {}))

    def test_clients_json_default_key_is_marked_default(self):
        out = io.StringIO()
        with mock.patch.object(rc, "load_env", lambda: None), \
             mock.patch.object(rc, "host_port", lambda: ("127.0.0.1", 4000)), \
             mock.patch.object(rc, "master_key", lambda: "sk-local-dev"), \
             mock.patch.object(rc, "read_pin", lambda: ""), \
             contextlib.redirect_stdout(out):
            code = rc.cmd_clients(["--json"])
        self.assertEqual(code, 0)
        data = json.loads(out.getvalue())
        self.assertTrue(data["master_key_is_default"])
        self.assertEqual(data["pin"], "")


class ControlJsonTests(unittest.TestCase):
    def test_unpin_json_clears_pin(self):
        out = io.StringIO()
        pins = []
        with mock.patch.object(rc, "write_pin", lambda ref, prov="": pins.append((ref, prov))), \
             mock.patch.object(rc, "host_port", lambda: ("127.0.0.1", 4000)), \
             contextlib.redirect_stdout(out):
            code = rc.cmd_unpin(["--json"])
        self.assertEqual(code, 0)
        data = json.loads(out.getvalue())
        self.assertEqual(data["schema_version"], 1)
        self.assertEqual(data["ok"], True)
        self.assertEqual(data["pin"], "")
        self.assertEqual(pins, [("", "")])

    def test_down_json_stops_services(self):
        out = io.StringIO()
        calls = []
        with mock.patch.object(rc, "stop_routerd", lambda: calls.append("routerd")), \
             mock.patch.object(rc, "stop_proxy", lambda: calls.append("proxy")), \
             mock.patch.object(rc, "host_port", lambda: ("127.0.0.1", 4000)), \
             contextlib.redirect_stdout(out):
            code = rc.cmd_down(["--json"])
        self.assertEqual(code, 0)
        data = json.loads(out.getvalue())
        self.assertEqual(data["schema_version"], 1)
        self.assertEqual(data["ok"], True)
        self.assertEqual(data["stopped"], ["routerd", "proxy"])
        self.assertEqual(calls, ["routerd", "proxy"])

    def test_ensure_json_starts_when_needed(self):
        out = io.StringIO()
        calls = []
        facts = {"proxy": "up", "daemon": "up", "litellm": "up", "pin": "", "profile": None, "providers": [], "endpoint": "http://127.0.0.1:4000/v1", "schema_version": 1}
        with mock.patch.object(rc, "ensure_build", lambda force=False: calls.append(("build", force))), \
             mock.patch.object(rc, "ensure_config", lambda force=False: calls.append(("config", force))), \
             mock.patch.object(rc, "start_proxy", lambda: calls.append("start_proxy")), \
             mock.patch.object(rc, "wait_healthy", lambda: calls.append("wait_healthy")), \
             mock.patch.object(rc, "start_routerd", lambda: calls.append("start_routerd")), \
             mock.patch.object(rc, "_status_payload", lambda: dict(facts)), \
             contextlib.redirect_stdout(out):
            code = rc.cmd_ensure(["--json"])
        self.assertEqual(code, 0)
        data = json.loads(out.getvalue())
        self.assertEqual(data["schema_version"], 1)
        self.assertEqual(data["ok"], True)
        self.assertEqual(data["proxy"], "up")
        self.assertIn("start_proxy", calls)


class DoctorJsonTests(unittest.TestCase):
    def test_doctor_json_reports_checks_and_blocking(self):
        out = io.StringIO()
        with mock.patch.object(rc, "load_env", lambda: None), \
             mock.patch.object(rc, "litellm_bin", lambda: None), \
             mock.patch.object(rc, "proxy_pid", lambda: None), \
             mock.patch.object(rc, "healthy", lambda: False), \
             mock.patch.object(rc, "load_catalog", lambda: ([], {"providers": {}})), \
             mock.patch.object(rc, "read_profile", lambda: None), \
             mock.patch.object(rc.shutil, "which", lambda name: None), \
             contextlib.redirect_stdout(out):
            code = rc.cmd_doctor(["--json"])
        self.assertEqual(code, 1)
        data = json.loads(out.getvalue())
        self.assertEqual(data["schema_version"], 1)
        self.assertEqual(data["ok"], False)
        self.assertEqual(data["ready"], False)
        self.assertGreater(data["blocking"], 0)
        self.assertTrue(any(c["name"] == "litellm installed" and c["required"] for c in data["checks"]))
        self.assertIn("blocking_checks", data["reasons"])

    def test_doctor_json_ok_when_required_present(self):
        out = io.StringIO()
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            (root / "catalog").mkdir()
            (root / "catalog" / "models.json").write_text("[]")
            (root / "litellm").mkdir()
            (root / "litellm" / "config.yaml").write_text("model_list: []")
            (root / ".env").write_text("OPENAI_API_KEY=secret\n")
            with mock.patch.object(rc, "ROOT", root), \
                 mock.patch.object(rc, "LITELLM_DIR", root / "litellm"), \
                 mock.patch.object(rc, "ROUTER_BIN", root / "router"), \
                 mock.patch.object(rc, "load_env", lambda: None), \
                 mock.patch.object(rc, "litellm_bin", lambda: "/usr/bin/litellm"), \
                 mock.patch.object(rc, "proxy_pid", lambda: 123), \
                 mock.patch.object(rc, "healthy", lambda: True), \
                 mock.patch.object(rc, "load_catalog", lambda: ([], {"providers": {}})), \
                 mock.patch.object(rc, "read_profile", lambda: None), \
                 mock.patch.object(rc.shutil, "which", lambda name: "/usr/bin/zig" if name == "zig" else None), \
                 contextlib.redirect_stdout(out):
                (root / "router").write_text("x")
                code = rc.cmd_doctor(["--json"])
        self.assertEqual(code, 0)
        data = json.loads(out.getvalue())
        self.assertEqual(data["ok"], True)
        self.assertEqual(data["blocking"], 0)
        self.assertNotIn("secret", out.getvalue())

    def test_doctor_json_reports_provider_credential_checks(self):
        reg = {"providers": {"openrouter": {"enabled": True, "api_key_env": "OPENROUTER_API_KEY"}, "ollama": {"enabled": True, "local": True}}}
        out = io.StringIO()
        with mock.patch.object(rc, "load_env", lambda: None), \
             mock.patch.object(rc, "litellm_bin", lambda: "/usr/bin/litellm"), \
             mock.patch.object(rc, "proxy_pid", lambda: 1), \
             mock.patch.object(rc, "healthy", lambda: True), \
             mock.patch.object(rc, "load_catalog", lambda: ([], reg)), \
             mock.patch.object(rc, "read_profile", lambda: ["openrouter"]), \
             mock.patch.dict(os.environ, {"OPENROUTER_API_KEY": "real-secret"}, clear=False), \
             mock.patch.object(rc.shutil, "which", lambda name: "/usr/bin/zig"), \
             contextlib.redirect_stdout(out):
            code = rc.cmd_doctor(["--json"])
        data = json.loads(out.getvalue())
        names = [c["name"] for c in data["checks"]]
        self.assertIn("credential:openrouter", names)
        self.assertNotIn("real-secret", out.getvalue())


class JsonErrorNormalizationTests(unittest.TestCase):
    def test_models_json_empty_has_ok(self):
        out = io.StringIO()
        with mock.patch.object(rc, "load_env", lambda: None), \
             mock.patch.object(rc, "load_catalog", lambda: ([], {"providers": {}})), \
             mock.patch.object(rc, "read_profile", lambda: None), \
             mock.patch.object(rc, "read_pin", lambda: ""), \
             contextlib.redirect_stdout(out):
            code = rc.cmd_models(["--json"])
        self.assertEqual(code, 0)
        data = json.loads(out.getvalue())
        self.assertEqual(data["ok"], True)
        self.assertEqual(data["models"], [])

    def test_clients_json_has_ok(self):
        out = io.StringIO()
        with mock.patch.object(rc, "load_env", lambda: None), \
             mock.patch.object(rc, "host_port", lambda: ("127.0.0.1", 4000)), \
             mock.patch.object(rc, "master_key", lambda: "sk-local-dev"), \
             mock.patch.object(rc, "read_pin", lambda: ""), \
             contextlib.redirect_stdout(out):
            code = rc.cmd_clients(["--json"])
        self.assertEqual(code, 0)
        data = json.loads(out.getvalue())
        self.assertEqual(data["schema_version"], 1)
        self.assertEqual(data["ok"], True)

    def test_unknown_command_json_returns_error(self):
        out = io.StringIO()
        err = io.StringIO()
        with mock.patch.object(sys, "argv", ["routerctl", "bogus", "--json"]), \
             contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            code = rc.main()
        self.assertEqual(code, 2)
        data = json.loads(out.getvalue())
        self.assertEqual(data["schema_version"], 1)
        self.assertEqual(data["ok"], False)
        self.assertEqual(data["error"]["code"], "unknown_command")


class PickJsonTests(unittest.TestCase):
    def test_pick_select_json_pins_and_reports(self):
        models = [
            {"ref": "bedrock/m2", "provider": "bedrock", "cap": 90, "in": 1.0, "out": 2.0, "bucket": "br", "id": "m2", "source": "test"},
        ]
        reg = {"providers": {"bedrock": {"enabled": True, "auth": "aws-iam"}}}
        out = io.StringIO()
        pins = []
        with mock.patch.object(rc, "load_env", lambda: None), \
             mock.patch.object(rc, "load_catalog", lambda: (models, reg)), \
             mock.patch.object(rc, "aws_ok", lambda: True), \
             mock.patch.object(rc, "write_pin", lambda ref, prov="": pins.append((ref, prov))), \
             mock.patch.object(rc, "host_port", lambda: ("127.0.0.1", 4000)), \
             contextlib.redirect_stdout(out):
            code = rc.cmd_pick(["--select", "bedrock/m2", "--json"])
        self.assertEqual(code, 0)
        data = json.loads(out.getvalue())
        self.assertEqual(data["schema_version"], 1)
        self.assertEqual(data["ok"], True)
        self.assertEqual(data["selected"], "bedrock/m2")
        self.assertEqual(data["provider"], "bedrock")
        self.assertEqual(data["pin"], "bedrock/m2")
        self.assertEqual(data["model"], "auto")
        self.assertEqual(data["endpoint"], "http://127.0.0.1:4000/v1")
        self.assertEqual(pins, [("bedrock/m2", "bedrock")])

    def test_pick_auto_json_clears_pin(self):
        out = io.StringIO()
        pins = []
        with mock.patch.object(rc, "load_env", lambda: None), \
             mock.patch.object(rc, "load_catalog", lambda: ([], {"providers": {}})), \
             mock.patch.object(rc, "write_pin", lambda ref, prov="": pins.append((ref, prov))), \
             mock.patch.object(rc, "host_port", lambda: ("127.0.0.1", 4000)), \
             contextlib.redirect_stdout(out):
            code = rc.cmd_pick(["--auto", "--json"])
        self.assertEqual(code, 0)
        data = json.loads(out.getvalue())
        self.assertEqual(data["schema_version"], 1)
        self.assertEqual(data["ok"], True)
        self.assertEqual(data["pin"], "")
        self.assertEqual(data["model"], "auto")
        self.assertEqual(pins, [("", "")])

    def test_pick_select_json_unknown_provider(self):
        out = io.StringIO()
        with mock.patch.object(rc, "load_env", lambda: None), \
             mock.patch.object(rc, "load_catalog", lambda: ([], {"providers": {}})), \
             mock.patch.object(rc, "host_port", lambda: ("127.0.0.1", 4000)), \
             contextlib.redirect_stdout(out):
            code = rc.cmd_pick(["--select", "nope/m", "--json"])
        self.assertEqual(code, 2)
        data = json.loads(out.getvalue())
        self.assertEqual(data["schema_version"], 1)
        self.assertEqual(data["ok"], False)
        self.assertEqual(data["error"]["code"], "unknown_provider")


class JsonOutputTests(unittest.TestCase):
    def test_status_json_reports_state(self):
        out = io.StringIO()
        reg = {"providers": {
            "openrouter": {"enabled": True, "api_key_env": "OPENROUTER_API_KEY"},
            "bedrock": {"enabled": True, "auth": "aws-iam"},
        }}
        with mock.patch.object(rc, "load_env", lambda: None), \
             mock.patch.object(rc, "proxy_pid", lambda: 123), \
             mock.patch.object(rc, "routerd_pid", lambda: 456), \
             mock.patch.object(rc, "healthy", lambda: True), \
             mock.patch.object(rc, "load_catalog", lambda: ([], reg)), \
             mock.patch.object(rc, "aws_ok", lambda: True), \
             mock.patch.object(rc, "read_pin", lambda: "bedrock/test-model"), \
             mock.patch.object(rc, "read_profile", lambda: ["bedrock"]), \
             mock.patch.object(rc, "host_port", lambda: ("127.0.0.1", 4000)), \
             contextlib.redirect_stdout(out):
            code = rc.cmd_status(["--json"])
        self.assertEqual(code, 0)
        data = json.loads(out.getvalue())
        self.assertEqual(data["schema_version"], 1)
        self.assertEqual(data["proxy"], "up")
        self.assertEqual(data["daemon"], "up")
        self.assertEqual(data["litellm"], "up")
        self.assertEqual(data["pin"], "bedrock/test-model")
        self.assertEqual(data["endpoint"], "http://127.0.0.1:4000/v1")
        self.assertEqual(data["profile"], ["bedrock"])
        names = [p["name"] for p in data["providers"]]
        self.assertIn("bedrock", names)
        bedrock = next(p for p in data["providers"] if p["name"] == "bedrock")
        self.assertTrue(bedrock["ready"])
        self.assertTrue(bedrock["enabled"])

    def test_ledger_json_emits_engine_payload(self):
        payload = {"buckets": [{"id": "b1", "spent_usd": 1.0}], "events": 3}
        out = io.StringIO()
        with mock.patch.object(rc, "router_json", lambda *a: payload), \
             mock.patch.object(rc, "_window_state", lambda: "22:00-06:00 local  (open now)"), \
             contextlib.redirect_stdout(out):
            code = rc.cmd_ledger(["--json"])
        self.assertEqual(code, 0)
        data = json.loads(out.getvalue())
        self.assertEqual(data["schema_version"], 1)
        self.assertEqual(data["buckets"][0]["id"], "b1")
        self.assertEqual(data["events"], 3)
        self.assertEqual(data["window"], "22:00-06:00 local  (open now)")

    def test_pick_list_json_filters_by_profile(self):
        models = [
            {"ref": "openrouter/m1", "provider": "openrouter", "cap": 80, "in": 1.0, "out": 2.0, "bucket": "or", "id": "m1", "source": "test"},
            {"ref": "bedrock/m2", "provider": "bedrock", "cap": 90, "in": 1.0, "out": 2.0, "bucket": "br", "id": "m2", "source": "test"},
        ]
        reg = {"providers": {
            "openrouter": {"enabled": True, "api_key_env": "OPENROUTER_API_KEY"},
            "bedrock": {"enabled": True, "auth": "aws-iam"},
        }}
        out = io.StringIO()
        with mock.patch.object(rc, "load_env", lambda: None), \
             mock.patch.object(rc, "load_catalog", lambda: (models, reg)), \
             mock.patch.object(rc, "read_profile", lambda: ["bedrock"]), \
             mock.patch.object(rc, "read_pin", lambda: "bedrock/m2"), \
             mock.patch.object(rc, "aws_ok", lambda: True), \
             mock.patch.object(rc, "provider_ready", rc.provider_ready), \
             contextlib.redirect_stdout(out):
            code = rc.cmd_pick(["--list", "--json"])
        self.assertEqual(code, 0)
        data = json.loads(out.getvalue())
        self.assertEqual(data["schema_version"], 1)
        self.assertEqual(data["pin"], "bedrock/m2")
        self.assertEqual(data["profile"], ["bedrock"])
        refs = [m["ref"] for m in data["models"]]
        self.assertEqual(refs, ["bedrock/m2"])
        self.assertTrue(data["models"][0]["ready"])
        self.assertTrue(data["models"][0]["pinned"])

    def test_models_command_json_alias(self):
        models = [
            {"ref": "bedrock/m2", "provider": "bedrock", "cap": 90, "in": 1.0, "out": 2.0, "bucket": "br", "id": "m2", "source": "test"},
        ]
        reg = {"providers": {"bedrock": {"enabled": True, "auth": "aws-iam"}}}
        out = io.StringIO()
        with mock.patch.object(rc, "load_env", lambda: None), \
             mock.patch.object(rc, "load_catalog", lambda: (models, reg)), \
             mock.patch.object(rc, "read_profile", lambda: None), \
             mock.patch.object(rc, "read_pin", lambda: ""), \
             mock.patch.object(rc, "aws_ok", lambda: True), \
             mock.patch.object(rc, "provider_ready", rc.provider_ready), \
             contextlib.redirect_stdout(out):
            code = rc.cmd_models(["--json"])
        self.assertEqual(code, 0)
        data = json.loads(out.getvalue())
        self.assertEqual(data["schema_version"], 1)
        self.assertEqual([m["ref"] for m in data["models"]], ["bedrock/m2"])

    def test_json_contract_keys_are_stable(self):
        # Minimal contract lock for jobctl integration: keys must exist.
        status_out = io.StringIO()
        reg = {"providers": {"openrouter": {"enabled": True, "api_key_env": "OPENROUTER_API_KEY"}}}
        with mock.patch.object(rc, "load_env", lambda: None), \
             mock.patch.object(rc, "proxy_pid", lambda: None), \
             mock.patch.object(rc, "routerd_pid", lambda: None), \
             mock.patch.object(rc, "healthy", lambda: False), \
             mock.patch.object(rc, "load_catalog", lambda: ([], reg)), \
             mock.patch.object(rc, "read_pin", lambda: ""), \
             mock.patch.object(rc, "read_profile", lambda: None), \
             mock.patch.object(rc, "host_port", lambda: ("127.0.0.1", 4000)), \
             contextlib.redirect_stdout(status_out):
            rc.cmd_status(["--json"])
        status = json.loads(status_out.getvalue())
        for key in ["schema_version", "proxy", "daemon", "litellm", "pin", "profile", "providers", "endpoint"]:
            self.assertIn(key, status)

        ledger_out = io.StringIO()
        with mock.patch.object(rc, "router_json", lambda *a: {"buckets": [], "events": 0}), \
             mock.patch.object(rc, "_window_state", lambda: "always open"), \
             contextlib.redirect_stdout(ledger_out):
            rc.cmd_ledger(["--json"])
        ledger = json.loads(ledger_out.getvalue())
        for key in ["schema_version", "buckets", "window"]:
            self.assertIn(key, ledger)

        clients_out = io.StringIO()
        with mock.patch.object(rc, "load_env", lambda: None), \
             mock.patch.object(rc, "host_port", lambda: ("127.0.0.1", 4000)), \
             mock.patch.object(rc, "master_key", lambda: "sk-local-dev"), \
             mock.patch.object(rc, "read_pin", lambda: ""), \
             contextlib.redirect_stdout(clients_out):
            rc.cmd_clients(["--json"])
        clients = json.loads(clients_out.getvalue())
        for key in ["schema_version", "endpoint", "base_url", "model", "pin", "master_key_env", "master_key_set", "master_key_is_default"]:
            self.assertIn(key, clients)

    def test_status_json_reports_ready_and_reason(self):
        reg = {"providers": {"openrouter": {"enabled": True, "api_key_env": "OPENROUTER_API_KEY"}}}
        out = io.StringIO()
        with mock.patch.object(rc, "load_env", lambda: None), \
             mock.patch.object(rc, "proxy_pid", lambda: None), \
             mock.patch.object(rc, "routerd_pid", lambda: None), \
             mock.patch.object(rc, "healthy", lambda: False), \
             mock.patch.object(rc, "load_catalog", lambda: ([], reg)), \
             mock.patch.object(rc, "read_pin", lambda: ""), \
             mock.patch.object(rc, "read_profile", lambda: None), \
             mock.patch.object(rc, "host_port", lambda: ("127.0.0.1", 4000)), \
             contextlib.redirect_stdout(out):
            code = rc.cmd_status(["--json"])
        self.assertEqual(code, 0)
        data = json.loads(out.getvalue())
        self.assertEqual(data["ready"], False)
        self.assertIn("proxy_down", data["reasons"])

    def test_ledger_json_no_data_is_error_payload(self):
        out = io.StringIO()
        with mock.patch.object(rc, "router_json", lambda *a: {}), \
             mock.patch.object(rc, "_window_state", lambda: ""), \
             contextlib.redirect_stdout(out):
            code = rc.cmd_ledger(["--json"])
        self.assertEqual(code, 1)
        data = json.loads(out.getvalue())
        self.assertEqual(data["ok"], False)
        self.assertEqual(data["error"]["code"], "ledger_unavailable")

    def test_status_json_no_secret_values(self):
        reg = {"providers": {"openrouter": {"enabled": True, "api_key_env": "OPENROUTER_API_KEY"}}}
        out = io.StringIO()
        with mock.patch.object(rc, "load_env", lambda: None), \
             mock.patch.object(rc, "proxy_pid", lambda: None), \
             mock.patch.object(rc, "routerd_pid", lambda: None), \
             mock.patch.object(rc, "healthy", lambda: False), \
             mock.patch.object(rc, "load_catalog", lambda: ([], reg)), \
             mock.patch.object(rc, "read_pin", lambda: ""), \
             mock.patch.object(rc, "read_profile", lambda: None), \
             mock.patch.object(rc, "host_port", lambda: ("127.0.0.1", 4000)), \
             mock.patch.dict(os.environ, {"OPENROUTER_API_KEY": "super-secret"}, clear=False), \
             contextlib.redirect_stdout(out):
            code = rc.cmd_status(["--json"])
        self.assertEqual(code, 0)
        text = out.getvalue()
        self.assertNotIn("super-secret", text)
        data = json.loads(text)
        self.assertEqual(data["pin"], "")
