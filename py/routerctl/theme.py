"""Semantic colour and themes.

The rule this module exists to enforce: **nothing outside it writes an escape
sequence.** Commands ask for a role by name (``accent``, ``ok``, ``warning``) and
this decides whether colour is emitted at all.

That matters more than it sounds. Colour used to be hardcoded 4-bit ANSI at every
call site, with no way to turn it off, so ``routerctl doctor > file`` wrote raw
escape bytes into the file. Now:

* ``NO_COLOR`` (when set and non-empty) disables colour, per no-color.org.
* A non-TTY stdout disables colour, so pipes and logs stay clean.
* ``--color=always|never|auto`` overrides both, for when you know better.
* ``TERM=dumb`` disables colour.
* Truecolor when the terminal advertises it, 256-colour or the basic 16 otherwise.

Themes are named, include light ones, and the choice persists to
``$XDG_CONFIG_HOME/routerctl/theme`` written atomically -- a half-written theme
file must never be able to break the tool.
"""
from __future__ import annotations

import os
import sys
import tempfile
from pathlib import Path

# --------------------------------------------------------------------------- roles


ROLES = (
    "bg",
    "fg",
    "muted",
    "border",
    "selection",
    "accent",
    "info",
    "ok",
    "warning",
    "error",
)


class Theme:
    """Ten semantic colour roles. Nothing here knows what a "ledger" is."""

    __slots__ = ("name", "light", "colors")

    def __init__(self, name: str, colors: dict[str, tuple[int, int, int] | None], light: bool = False):
        self.name = name
        self.light = light
        self.colors = colors

    def rgb(self, role: str) -> tuple[int, int, int] | None:
        return self.colors.get(role)


def _t(name: str, light: bool, **kw: int) -> Theme:
    """Build a theme from ``role=0xRRGGBB`` keyword arguments."""
    colors: dict[str, tuple[int, int, int] | None] = {}
    for role in ROLES:
        v = kw.get(role)
        colors[role] = None if v is None else ((v >> 16) & 0xFF, (v >> 8) & 0xFF, v & 0xFF)
    return Theme(name, colors, light)


# A small editorial collection: low-saturation pigments, warm neutrals and one
# restrained accent per theme. Deliberately no neon, no pure black/white.
# Every text role clears 4.5:1 on both bg and selection; borders stay quiet.
THEMES: tuple[Theme, ...] = (
    _t("Atelier", False, bg=0x141816, fg=0xE9E4D8, muted=0x9A9C90, border=0x39413B,
       selection=0x222924, accent=0xC99A76, info=0x93A7B0, ok=0x9AAE97, warning=0xCDAE78, error=0xC9867C),
    _t("Gallery", False, bg=0x141619, fg=0xE6E4DD, muted=0x91959B, border=0x363B40,
       selection=0x22262A, accent=0xB5A582, info=0x8CA0AE, ok=0x96AA9F, warning=0xC9A977, error=0xBF857F),
    _t("Botanica", False, bg=0x101713, fg=0xE3E7DC, muted=0x8E9B8F, border=0x2E3D34,
       selection=0x1D2A22, accent=0xA8B28A, info=0x8BA6A0, ok=0x91B096, warning=0xC7A66A, error=0xC38179),
    _t("Maison", True, bg=0xF4F2EB, fg=0x252A27, muted=0x62675F, border=0xD5D3C8,
       selection=0xE7E4DA, accent=0x8A583C, info=0x405C68, ok=0x4E6451, warning=0x7B5B2B, error=0x8F493F),
    _t("Studio", True, bg=0xF3F4F2, fg=0x22292B, muted=0x5B6468, border=0xD3D8D7,
       selection=0xE5E8E6, accent=0x3F5C67, info=0x416B67, ok=0x4D6650, warning=0x765A2E, error=0x8C423B),
    Theme("Terminal", {r: None for r in ROLES}),
)


DEFAULT_THEME = THEMES[0]


def find(name: str) -> Theme | None:
    wanted = name.strip().replace("-", " ").replace("_", " ").lower()
    for t in THEMES:
        if t.name.lower() == wanted:
            return t
    return None


def config_dir() -> Path:
    base = os.environ.get("XDG_CONFIG_HOME") or (Path.home() / ".config")
    return Path(base) / "routerctl"


def load_theme() -> Theme:
    try:
        name = (config_dir() / "theme").read_text().strip()
    except OSError:
        return DEFAULT_THEME
    return find(name) or DEFAULT_THEME


def save_theme(theme: Theme) -> Path:
    """Write atomically: a reader never sees a partial file."""
    d = config_dir()
    d.mkdir(parents=True, exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=str(d), prefix=".theme.")
    try:
        with os.fdopen(fd, "w") as fh:
            fh.write(theme.name + "\n")
        os.replace(tmp, d / "theme")
    except BaseException:
        Path(tmp).unlink(missing_ok=True)
        raise
    return d / "theme"


# --------------------------------------------------------------------------- capability


def _truecolor() -> bool:
    return os.environ.get("COLORTERM", "").lower() in ("truecolor", "24bit")


def _has_256() -> bool:
    return "256" in os.environ.get("TERM", "")


def _wants_color(mode: str) -> bool:
    if mode == "never":
        return False
    if mode == "always":
        return True
    # per no-color.org: honour NO_COLOR when present and non-empty
    if os.environ.get("NO_COLOR"):
        return False
    if os.environ.get("TERM") == "dumb":
        return False
    try:
        return sys.stdout.isatty()
    except Exception:
        return False


# The 16 standard SGR colours, as RGB, for terminals with nothing better.
_BASIC = (
    ((0, 0, 0), (128, 0, 0), (0, 128, 0), (128, 128, 0), (0, 0, 128), (128, 0, 128), (0, 128, 128), (192, 192, 192),
     (128, 128, 128), (255, 0, 0), (0, 255, 0), (255, 255, 0), (0, 0, 255), (255, 0, 255), (0, 255, 255), (255, 255, 255))
)


def _nearest_basic(rgb: tuple[int, int, int]) -> int:
    best, best_d = 0, 1 << 30
    for i, c in enumerate(_BASIC):
        d = sum((a - b) ** 2 for a, b in zip(rgb, c))
        if d < best_d:
            best, best_d = i, d
    return best


def _basic_sgr(rgb: tuple[int, int, int], bg: bool = False) -> int:
    """Valid 16-colour SGR parameter: 30-37/90-97 for fg, 40-47/100-107 for bg."""
    idx = _nearest_basic(rgb)
    base = (100 if idx >= 8 else 40) if bg else (90 if idx >= 8 else 30)
    return base + (idx % 8)


def _nearest_256(rgb: tuple[int, int, int]) -> int:
    r, g, b = rgb

    def q(v: int) -> int:
        return 0 if v < 48 else 1 if v < 115 else (v - 35) // 40

    cube = (36 * q(r) + 6 * q(g) + q(b)) + 16
    # grey ramp can be closer than the cube for near-neutral colours
    grey = (r + g + b) // 3
    if abs(r - grey) < 8 and abs(g - grey) < 8 and abs(b - grey) < 8:
        level = min(23, max(0, (grey - 8) // 10))
        return 232 + level
    return cube


class Painter:
    """Renders roles to escape sequences -- the only place that happens."""

    def __init__(self, theme: Theme, mode: str = "auto"):
        self.theme = theme
        self.mode = mode
        self.enabled = _wants_color(mode)
        self.depth = self._depth()

    def _depth(self) -> int:
        if not self.enabled:
            return 0
        if self.theme.name == "Terminal":
            return 1
        if _truecolor():
            return 3
        if _has_256():
            return 2
        return 1

    def set_theme(self, theme: Theme) -> None:
        """Swap the active theme without changing the configured colour mode."""
        self.theme = theme
        self.depth = self._depth()

    # -- codes -------------------------------------------------------------
    def fg(self, role: str) -> str:
        if not self.enabled:
            return ""
        rgb = self.theme.rgb(role)
        if rgb is None:
            return ""
        if self.depth == 3:
            return f"\033[38;2;{rgb[0]};{rgb[1]};{rgb[2]}m"
        if self.depth == 2:
            return f"\033[38;5;{_nearest_256(rgb)}m"
        return f"\033[{_basic_sgr(rgb, bg=False)}m"

    def bg(self, role: str) -> str:
        if not self.enabled:
            return ""
        rgb = self.theme.rgb(role)
        if rgb is None:
            return ""
        if self.depth == 3:
            return f"\033[48;2;{rgb[0]};{rgb[1]};{rgb[2]}m"
        if self.depth == 2:
            return f"\033[48;5;{_nearest_256(rgb)}m"
        return f"\033[{_basic_sgr(rgb, bg=True)}m"

    def paint(self, text: str, role: str = "fg", bold: bool = False, dim: bool = False) -> str:
        if not self.enabled or not text:
            return text
        prefix = ("\033[1m" if bold else "") + ("\033[2m" if dim else "") + self.fg(role)
        return f"{prefix}{text}\033[0m"

    def badge(self, text: str) -> str:
        """Restrained chip: accent text on a soft selection wash."""
        if not self.enabled:
            return f"[{text}]"
        fg = self.theme.rgb("accent")
        bg = self.theme.rgb("selection")
        if fg is None or bg is None:
            return f"\033[1m\033[7m {text} \033[0m"
        if self.depth == 3:
            return f"\033[1m\033[48;2;{bg[0]};{bg[1]};{bg[2]}m\033[38;2;{fg[0]};{fg[1]};{fg[2]}m {text} \033[0m"
        if self.depth == 2:
            return f"\033[1m\033[48;5;{_nearest_256(bg)}m\033[38;5;{_nearest_256(fg)}m {text} \033[0m"
        return f"\033[1m\033[7m {text} \033[0m"

    # -- domain mapping ----------------------------------------------------
    def tint(self, status: str) -> str:
        """One place that decides what a domain status looks like."""
        s = status.lower()
        if s in ("up", "ok", "ready", "done", "healthy", "verified", "in_window", "immediate"):
            return "ok"
        if s in ("failed", "down", "error", "exhausted", "cancelled"):
            return "error"
        if s in ("draining", "warning", "warn", "blocked", "outside_window", "estimated", "unverified", "degraded"):
            return "warning"
        if s in ("running", "pending", "deferred", "swapped", "ready_to_dispatch"):
            return "accent"
        return "info"


_painter: Painter | None = None


def painter() -> Painter:
    global _painter
    if _painter is None:
        _painter = Painter(load_theme())
    return _painter


def configure(mode: str = "auto", theme_name: str | None = None) -> Painter:
    """Called once from main() before anything prints."""
    global _painter
    theme = find(theme_name) if theme_name else load_theme()
    if theme is None:
        theme = load_theme()
    _painter = Painter(theme, mode)
    return _painter


def set_theme(theme: Theme) -> Painter:
    """Switch the live painter to another theme, keeping its colour mode."""
    global _painter
    if _painter is None:
        _painter = Painter(theme)
    else:
        _painter.set_theme(theme)
    return _painter
