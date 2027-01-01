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


# Ported from jobctl's palette so the two tools look like siblings.
THEMES: tuple[Theme, ...] = (
    _t("Mint", False, bg=0x121823, fg=0xE2E8F0, muted=0x8C9BB4, border=0x3D4C60,
       selection=0x233848, accent=0x67E8C3, info=0x8ACBFF, ok=0x67E8C3, warning=0xFFD580, error=0xFF8787),
    _t("Tokyo Night", False, bg=0x1A1B26, fg=0xC0CAF5, muted=0x98A4CE, border=0x51597C,
       selection=0x292E42, accent=0x7AA2F7, info=0x7DCFFF, ok=0x9ECE6A, warning=0xE0AF68, error=0xF7768E),
    _t("Catppuccin Mocha", False, bg=0x1E1E2E, fg=0xCDD6F4, muted=0xA6ADC8, border=0x585B70,
       selection=0x313244, accent=0xCBA6F7, info=0x89DCEB, ok=0xA6E3A1, warning=0xF9E2AF, error=0xF38BA8),
    _t("Dracula", False, bg=0x282A36, fg=0xF8F8F2, muted=0xB0B8DC, border=0x6272A4,
       selection=0x44475A, accent=0xFF79C6, info=0x8BE9FD, ok=0x50FA7B, warning=0xF1FA8C, error=0xFF6969),
    _t("Nord", False, bg=0x2E3440, fg=0xECEFF4, muted=0xB7C2D5, border=0x65758C,
       selection=0x434C5E, accent=0x88C0D0, info=0x81A1C1, ok=0xA3BE8C, warning=0xEBCB8B, error=0xEA888E),
    _t("Gruvbox Dark", False, bg=0x282828, fg=0xEBDBB2, muted=0xBDAE93, border=0x665C54,
       selection=0x3C3836, accent=0xFABD2F, info=0x83A598, ok=0xB8BB26, warning=0xFE9D55, error=0xFB7271),
    _t("Solarized Light", True, bg=0xFDF6E3, fg=0x344E56, muted=0x536B73, border=0x98A49C,
       selection=0xEEE8D5, accent=0x006E74, info=0x185E9A, ok=0x547100, warning=0x925800, error=0xBC302C),
    _t("GitHub Light", True, bg=0xFFFFFF, fg=0x1F2328, muted=0x59636E, border=0xAFB8C1,
       selection=0xDDF4FF, accent=0x0550AE, info=0x6639BA, ok=0x116329, warning=0x953800, error=0xCF222E),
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
        """Inverted accent: reads as a chip rather than as coloured prose."""
        if not self.enabled:
            return f"[{text}]"
        rgb_bg = self.theme.rgb("accent")
        if rgb_bg is None:
            return f"\033[7m{text}\033[0m"
        fg = self.theme.rgb("bg") or (0, 0, 0)
        if self.depth == 3:
            return f"\033[1m\033[48;2;{rgb_bg[0]};{rgb_bg[1]};{rgb_bg[2]}m\033[38;2;{fg[0]};{fg[1]};{fg[2]}m {text} \033[0m"
        if self.depth == 2:
            return f"\033[1m\033[48;5;{_nearest_256(rgb_bg)}m\033[38;5;{_nearest_256(fg)}m {text} \033[0m"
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
