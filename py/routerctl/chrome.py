"""Chrome: the framing around a command's output.

A command should never start cold at the top-left of the screen with no indication
of where you are. These build the header strip and the board that bare `routerctl`
shows, so the tool has a consistent frame.

Presentation only: the facts are passed in, so this module never reaches for state
itself and cannot disagree with the command that called it.
"""
from __future__ import annotations

from . import render as R
from .theme import painter

THEME = "routerctl"


def banner(facts: dict) -> list[str]:
    """One compact strip: where am I, what am I spending, what is running."""
    p = painter()
    parts: list[tuple[str, str, str]] = []

    proxy = facts.get("proxy", "down")
    parts.append(("proxy", proxy, proxy))
    if facts.get("daemon") == "up":
        parts.append(("daemon", "up", "ok"))

    providers = facts.get("providers") or []
    if providers:
        shown = providers if len(providers) <= 3 else [*providers[:3], f"+{len(providers) - 3}"]
        parts.append(("providers", ",".join(shown), "info"))
    else:
        parts.append(("providers", "all", "info"))

    session = facts.get("session") or "-"
    parts.append(("session", session, "accent" if session != "-" else "muted"))

    spend = facts.get("spend")
    if spend is not None:
        parts.append(("spend", f"${spend:.4f}", "ok" if spend == 0 else "accent"))

    line = R.status_line(parts)
    return [line, p.paint("-" * R._width(), "border")]


def dashboard(facts: dict) -> list[str]:
    """The board: everything worth knowing, laid out, with hints at the bottom."""
    p = painter()
    out: list[str] = []
    out.extend(R.header("spend-aware, expiry-first model router", facts.get("version", "")))
    out.append("")

    # -- state ------------------------------------------------------------
    proxy = facts.get("proxy", "down")
    daemon = facts.get("daemon", "down")
    out.append(R.heading("State"))
    out.append(R.kv("proxy", R.tinted(proxy, proxy)))
    out.append(R.kv("daemon", R.tinted(daemon, daemon)))
    providers = facts.get("providers") or []
    if providers:
        out.append(R.kv("providers", ", ".join(providers)))
    else:
        out.append(R.kv("providers", R.muted("all (no data/profile.json)")))
    out.append(R.kv("session", facts.get("session") or R.muted("-")))
    out.append(R.kv("theme", f"{painter().theme.name}{R.muted('  (routerctl theme <name>)')}"))
    out.append("")

    # -- budgets ----------------------------------------------------------
    buckets = facts.get("buckets") or []
    if buckets:
        out.append(R.heading("Budgets", f"{len(buckets)} bucket(s)"))
        rows = []
        for b in buckets:
            pct = b.get("pct")
            rows.append([
                b["id"],
                R.muted(b.get("kind", "")),
                b.get("spent", ""),
                b.get("left", ""),
                R.meter(pct, 10, b.get("status", "")) if pct is not None else R.muted("-"),
                b.get("lambda", ""),
            ])
        out.extend(R.table(
            ["bucket", "kind", "spent", "left", "usage", "lambda"],
            rows,
            aligns=["l", "l", "r", "r", "l", "r"],
        ))
        cache = facts.get("cache")
        if cache:
            out.append("")
            out.append(R.kv("cache", cache))
        out.append(R.kv("events", str(facts.get("events", 0))))
        out.append("")

    # -- queue ------------------------------------------------------------
    queue = facts.get("queue")
    if queue:
        out.append(R.heading("Deferrable queue"))
        out.append(R.kv("pending", str(queue.get("pending", 0))))
        out.append(R.kv("ready", str(queue.get("ready", 0))))
        if queue.get("saving"):
            out.append(R.kv("saving", R.good(queue["saving"]) + R.muted("  if deferred")))
        if queue.get("window"):
            out.append(R.kv("window", queue["window"]))
        out.append("")

    out.append(p.paint("-" * R._width(), "border"))
    out.append("  " + R.footer([
        ("routerctl tui", "fullscreen dashboard"),
        ("routerctl pick", "pick a model"),
        ("routerctl setup", "setup providers"),
    ]))
    return out


def header(title: str, subtitle: str = "") -> list[str]:
    """Top chrome for a framed command: badge, title, dim subtitle."""
    return R.header(title, subtitle)


def help_hints() -> str:
    return "  " + R.footer([
        ("/help", "all commands"),
        ("/model", "pick a model"),
        ("/ledger", "budgets"),
        ("/quit", "exit"),
    ])
