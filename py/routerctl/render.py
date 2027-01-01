"""Presentation primitives.

Every command draws through these, so the tool has one visual language instead of
each command inventing its own spacing and colour. All ASCII: no box-drawing
characters, no emoji, no typographic quotes.
"""
from __future__ import annotations

from .theme import painter

# --------------------------------------------------------------------------- marks


def mark(level: str) -> str:
    """A short status token. `ok` reads as success at a glance; `!!` does not."""
    p = painter()
    table = {
        "ok": ("ok", "ok"),
        "warn": ("!!", "warning"),
        "error": ("xx", "error"),
        "info": ("--", "info"),
        "todo": ("..", "muted"),
        "run": (">>", "accent"),
    }
    text, role = table.get(level, ("--", "info"))
    return p.paint(text, role, bold=level in ("error", "warn"))


def tinted(text: str, status: str) -> str:
    p = painter()
    return p.paint(text, p.tint(status))


def badge(text: str) -> str:
    return painter().badge(text)


def accent(text: str, bold: bool = False) -> str:
    return painter().paint(text, "accent", bold=bold)


def muted(text: str) -> str:
    return painter().paint(text, "muted")


def strong(text: str) -> str:
    return painter().paint(text, "fg", bold=True)


def good(text: str) -> str:
    return painter().paint(text, "ok")


def bad(text: str) -> str:
    return painter().paint(text, "error")


def warn_text(text: str) -> str:
    return painter().paint(text, "warning")


# --------------------------------------------------------------------------- layout


def rule(title: str = "", width: int = 0) -> str:
    """A section rule: a title, then a dim line to the margin."""
    if not width:
        width = _width()
    if not title:
        return muted("-" * width)
    head = f"{strong(title)} "
    fill = max(0, width - len(title) - 1)
    return head + painter().paint("-" * fill, "border")


def heading(title: str, subtitle: str = "") -> str:
    """A rule, optionally with a dim subtitle on the right."""
    line = rule(title)
    if subtitle:
        pad = max(1, _width() - len(title) - len(subtitle) - 2)
        line = f"{strong(title)}{' ' * pad}{muted(subtitle)}"
    return line


def kv(label: str, value: str, label_width: int = 14, indent: int = 2) -> str:
    return f"{' ' * indent}{muted(label.ljust(label_width))}{value}"


def bullet(text: str, indent: int = 2) -> str:
    return f"{' ' * indent}{muted('-')} {text}"


def table(
    headers: list[str],
    rows: list[list[str]],
    aligns: list[str] | None = None,
    indent: int = 2,
    gap: int = 2,
) -> list[str]:
    """Left/right aligned columns. `rows` may contain already-painted cells."""
    if not headers:
        return []
    n = len(headers)
    aligns = aligns or ["l"] * n
    widths = [len(h) for h in headers]
    for row in rows:
        for i in range(n):
            cell = row[i] if i < len(row) else ""
            widths[i] = max(widths[i], _visible(cell))

    def render(cells: list[str], header: bool) -> str:
        out = []
        for i in range(n):
            cell = cells[i] if i < len(cells) else ""
            pad = widths[i] - _visible(cell)
            out.append((" " * pad + cell) if aligns[i] == "r" else (cell + " " * pad))
        line = (" " * gap).join(out).rstrip()
        return f"{' ' * indent}{line}" if header else f"{' ' * indent}{line}"

    lines = [render([muted(h) for h in headers], True)]
    for row in rows:
        lines.append(render(row, False))
    return lines


def meter(pct: float | None, width: int = 12, status: str = "") -> str:
    """An ASCII usage bar. Unmeasurable shows as a dim placeholder, not as 0%."""
    if pct is None:
        return muted("[" + "?" * width + "]")
    pct = max(0.0, min(100.0, pct))
    filled = int(round(pct / 100.0 * width))
    role = painter().tint(status) if status else _meter_role(pct)
    bar = painter().paint("#" * filled, role) + painter().paint("-" * (width - filled), "border")
    return f"[{bar}]"


def _meter_role(pct: float) -> str:
    if pct >= 90:
        return "error"
    if pct >= 75:
        return "warning"
    if pct > 0:
        return "accent"
    return "muted"


def footer(hints: list[tuple[str, str]]) -> str:
    """Keybind hints: `[q] quit  [t] theme`."""
    parts = []
    for key, what in hints:
        parts.append(f"{painter().paint('[' + key + ']', 'accent', bold=True)} {muted(what)}")
    return "  ".join(parts)


def header(title: str, subtitle: str = "") -> list[str]:
    """Top chrome: a badge, a name, and a dim subtitle."""
    line = f"  {badge('routerctl')} {strong(title)}"
    if subtitle:
        line += f"  {muted(subtitle)}"
    return [line]


def status_line(parts: list[tuple[str, str, str]]) -> str:
    """A horizontal strip of `(label, value, status)` facts."""
    chunks = []
    for label, value, status in parts:
        chunks.append(f"{muted(label)} {tinted(value, status)}")
    return "  " + painter().paint(" | ", "border").join(chunks)


def _width(default: int = 78) -> int:
    try:
        import shutil as _sh

        return max(40, min(_sh.get_terminal_size().columns, 100))
    except Exception:
        return default


def _visible(s: str) -> int:
    """Length ignoring ANSI escapes, so padding survives colour."""
    n, i = 0, 0
    while i < len(s):
        if s[i] == "\033":
            j = s.find("m", i)
            if j == -1:
                break
            i = j + 1
            continue
        n += 1
        i += 1
    return n
