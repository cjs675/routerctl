"""Zero-dependency truecolor cell-buffer TUI, modelled on jobctl.

Why not curses? Python's curses fights 24-bit RGB, default backgrounds, and
modern multi-byte Unicode (Braille dots, half-blocks, rounded box borders).
Why not WebGL / Open3D / Electron? Terminal tools belong in the terminal:
instant startup, SSH-safe, zero extra runtime, and a 3D twisted ribbon sampled
on the 2 x 4 Braille dot grid gives real shader-like motion right inside your
shell.

Everything draws onto a flat `Canvas` cell grid and flushes as ONE atomic ANSI
write with SGR run coalescing -- zero flicker even at 15 fps.
"""
from __future__ import annotations

import os
import select
import shutil
import signal
import sys
import termios
import time
import tty
from dataclasses import dataclass, field
from typing import Callable

from . import motion
from . import theme as T

RGB = tuple[int, int, int]

# Glyphs used inside the interactive TTY screen (no emojis anywhere).
BOX_TL, BOX_TR, BOX_BL, BOX_BR = "\u256d", "\u256e", "\u2570", "\u256f"
BOX_H, BOX_V = "\u2500", "\u2502"
SEL_BAR = "\u258c"
DOT_ON, DOT_OFF, DOT_WARN, DOT_ERR = "\u25cf", "\u25cb", "\u25c6", "\u00d7"
CHECK_ON, CHECK_OFF = "\u25cf", "\u25cb"
SEP = " | "


# --------------------------------------------------------------------------- cell canvas


def _sgr(fg: RGB | None, bg: RGB | None, bold: bool, dim: bool, depth: int) -> str:
    codes: list[str] = ["0"]
    if bold:
        codes.append("1")
    if dim:
        codes.append("2")
    if depth > 0:
        if fg is not None:
            if depth == 3:
                codes.append(f"38;2;{fg[0]};{fg[1]};{fg[2]}")
            elif depth == 2:
                codes.append(f"38;5;{T._nearest_256(fg)}")
            else:
                codes.append(str(T._basic_sgr(fg, bg=False)))
        if bg is not None:
            if depth == 3:
                codes.append(f"48;2;{bg[0]};{bg[1]};{bg[2]}")
            elif depth == 2:
                codes.append(f"48;5;{T._nearest_256(bg)}")
            else:
                codes.append(str(T._basic_sgr(bg, bg=True)))
    return f"\033[{';'.join(codes)}m"


class Canvas:
    """Flat cell buffer with run-coalesced truecolor ANSI emission."""

    __slots__ = ("w", "h", "chars", "styles", "base_bg")

    def __init__(self, w: int, h: int, base_bg: RGB | None = None):
        self.w = max(1, w)
        self.h = max(1, h)
        self.base_bg = base_bg
        n = self.w * self.h
        self.chars: list[str] = [" "] * n
        self.styles: list[tuple[RGB | None, RGB | None, bool, bool]] = [(None, base_bg, False, False)] * n

    def put(
        self,
        x: int,
        y: int,
        ch: str,
        fg: RGB | None = None,
        bg: RGB | None = None,
        bold: bool = False,
        dim: bool = False,
    ) -> None:
        if 0 <= x < self.w and 0 <= y < self.h:
            i = y * self.w + x
            self.chars[i] = ch
            self.styles[i] = (fg, self.base_bg if bg is None else bg, bold, dim)

    def fill(
        self,
        x: int,
        y: int,
        w: int,
        h: int,
        ch: str = " ",
        fg: RGB | None = None,
        bg: RGB | None = None,
        bold: bool = False,
        dim: bool = False,
    ) -> None:
        x0 = max(0, x)
        y0 = max(0, y)
        x1 = min(self.w, x + w)
        y1 = min(self.h, y + h)
        if x1 <= x0 or y1 <= y0:
            return
        style = (fg, self.base_bg if bg is None else bg, bold, dim)
        for row in range(y0, y1):
            base = row * self.w
            for col in range(x0, x1):
                i = base + col
                self.chars[i] = ch
                self.styles[i] = style

    def text(
        self,
        x: int,
        y: int,
        s: str,
        fg: RGB | None = None,
        bg: RGB | None = None,
        bold: bool = False,
        dim: bool = False,
        max_w: int | None = None,
    ) -> int:
        """Write single-width text; returns number of cells written."""
        if y < 0 or y >= self.h or not s:
            return 0
        limit = self.w - x if max_w is None else min(max_w, self.w - x)
        if limit <= 0:
            return 0
        if len(s) > limit:
            s = s[: max(0, limit - 1)] + ("~" if limit >= 1 else "")
        style = (fg, self.base_bg if bg is None else bg, bold, dim)
        cx = x
        for ch in s:
            if cx >= self.w:
                break
            if cx >= 0:
                i = y * self.w + cx
                self.chars[i] = ch
                self.styles[i] = style
            cx += 1
        return max(0, cx - max(0, x))

    def text_right(
        self,
        x_end: int,
        y: int,
        s: str,
        fg: RGB | None = None,
        bg: RGB | None = None,
        bold: bool = False,
        dim: bool = False,
    ) -> None:
        self.text(x_end - len(s), y, s, fg=fg, bg=bg, bold=bold, dim=dim)

    def hline(self, x: int, y: int, w: int, fg: RGB | None = None, ch: str = BOX_H) -> None:
        if 0 <= y < self.h and w > 0:
            self.fill(x, y, w, 1, ch=ch, fg=fg)

    def box(
        self,
        x: int,
        y: int,
        w: int,
        h: int,
        title: str = "",
        badge: str = "",
        right_label: str = "",
        border_fg: RGB | None = None,
        title_fg: RGB | None = None,
        badge_fg: RGB | None = None,
    ) -> None:
        if w < 2 or h < 2:
            return
        self.put(x, y, BOX_TL, fg=border_fg)
        self.put(x + w - 1, y, BOX_TR, fg=border_fg)
        self.put(x, y + h - 1, BOX_BL, fg=border_fg)
        self.put(x + w - 1, y + h - 1, BOX_BR, fg=border_fg)
        for col in range(x + 1, x + w - 1):
            self.put(col, y, BOX_H, fg=border_fg)
            self.put(col, y + h - 1, BOX_H, fg=border_fg)
        for row in range(y + 1, y + h - 1):
            self.put(x, row, BOX_V, fg=border_fg)
            self.put(x + w - 1, row, BOX_V, fg=border_fg)
        if title:
            tx = x + 2
            tx += self.text(tx, y, f" {title} ", fg=title_fg or border_fg, bold=True, max_w=w - 4)
            if badge and tx + len(badge) + 2 < x + w - 1:
                self.text(tx, y, f"{badge} ", fg=badge_fg or title_fg, max_w=x + w - 1 - tx)
        if right_label and w > len(right_label) + 6:
            self.text_right(x + w - 2, y, f" {right_label} ", fg=title_fg or border_fg, dim=True)

    def overlay_ribbon(self, x: int, y: int, w: int, h: int, phase: float, theme, active: bool = False, signal_role: str | None = None) -> None:
        grid = motion.render_ribbon(w, h, phase, theme, active=active, signal_role=signal_role)
        for r, row in enumerate(grid):
            for c, cell in enumerate(row):
                if cell is not None:
                    ch, rgb = cell
                    self.put(x + c, y + r, ch, fg=rgb)

    def to_ansi(self, depth: int = 3, home: bool = True) -> str:
        """Emit the entire frame as a single string with minimal SGR transitions."""
        out: list[str] = ["\033[H"] if home else []
        if depth > 0:
            prev = (None, self.base_bg, False, False)
        else:
            prev = (None, None, False, False)
        for row in range(self.h):
            base = row * self.w
            if row > 0:
                out.append("\r\n")
            for col in range(self.w):
                i = base + col
                st = self.styles[i]
                key = (st[0], st[1], st[2], st[3]) if depth else (None, None, st[2], st[3])
                if key != prev:
                    out.append(_sgr(key[0], key[1], key[2], key[3], depth))
                    prev = key
                out.append(self.chars[i])
        out.append("\033[0m")
        return "".join(out)

    def to_plain(self) -> str:
        """Plain text snapshot (used for tests and non-colour fallback)."""
        lines = []
        for row in range(self.h):
            base = row * self.w
            lines.append("".join(self.chars[base : base + self.w]).rstrip())
        return "\n".join(lines)


# --------------------------------------------------------------------------- data types


@dataclass
class ListItem:
    value: str
    title: str
    subtitle: str = ""
    right: str = ""
    status: str = "info"          # ok | warning | error | accent | info | muted
    glyph: str = ""               # override left status glyph
    dim: bool = False
    checked: bool | None = None   # None = not a checkbox list
    badge: str = ""               # small tag after title, e.g. "pinned" or "flex"
    inspector_title: str = ""
    inspector_lines: list[tuple[str, str, str]] = field(default_factory=list)  # (label, value, role)
    search_text: str = ""
    meter_pct: float | None = None  # optional inline bar on line 2


@dataclass
class TabSpec:
    name: str
    badge: str = ""
    items: list[ListItem] = field(default_factory=list)
    list_title: str = ""
    empty_hint: str = "Nothing here yet."
    active_count: int = 0
    signal_role: str | None = None
    summary_lines: list[tuple[str, str, str]] = field(default_factory=list)


# --------------------------------------------------------------------------- colour helpers


def _colors(theme) -> dict[str, RGB]:
    return {
        "bg": motion.role_rgb(theme, "bg", (20, 24, 22)),
        "fg": motion.role_rgb(theme, "fg", (233, 228, 216)),
        "muted": motion.role_rgb(theme, "muted", (154, 156, 144)),
        "border": motion.role_rgb(theme, "border", (57, 65, 59)),
        "sel": motion.role_rgb(theme, "selection", (34, 41, 36)),
        "accent": motion.role_rgb(theme, "accent", (201, 154, 118)),
        "info": motion.role_rgb(theme, "info", (147, 167, 176)),
        "ok": motion.role_rgb(theme, "ok", (154, 174, 151)),
        "warning": motion.role_rgb(theme, "warning", (205, 174, 120)),
        "error": motion.role_rgb(theme, "error", (201, 134, 124)),
    }


def _status_color(c: dict[str, RGB], status: str) -> RGB:
    return c.get(status, c["info"])


def _color_depth() -> int:
    p = T.painter()
    if not p.enabled:
        return 0
    if p.theme.name == "Terminal":
        return 1
    if os.environ.get("COLORTERM", "").lower() in ("truecolor", "24bit"):
        return 3
    if "256" in os.environ.get("TERM", ""):
        return 2
    return 3  # modern macOS/Linux terminals accept 24-bit SGR cleanly even when COLORTERM is unset


# --------------------------------------------------------------------------- shared chrome


def _draw_header(
    cv: Canvas,
    c: dict[str, RGB],
    theme,
    phase: float,
    paused: bool,
    status_top: str,
    status_sub: str,
    status_role: str = "ok",
    signal_role: str | None = None,
    active: bool = False,
) -> int:
    """Draw wordmark + live 3D Braille ribbon + right-hand status cluster.
    Returns the y coordinate right below the header."""
    w, h = cv.w, cv.h
    motion_label = "v resume motion" if paused else "v pause motion"
    dot_col = _status_color(c, status_role)

    if h < 14 or w < 72:
        # Compact two-row header for narrow or short terminals.
        chip = " routerctl " if w >= 34 else " rctl "
        cv.text(1, 0, chip, fg=c["accent"], bg=c["sel"], bold=True)
        chip_end = 1 + len(chip)
        avail = w - 2 - (chip_end + 3)
        label = status_top
        if avail < 2:
            label = ""
        elif len(label) > avail:
            label = label[: max(1, avail - 1)] + "~"
        if label:
            start = w - 2 - len(label)
            cv.text(start, 0, label, fg=c["fg"], bold=True)
            if start - 2 > chip_end:
                cv.put(start - 2, 0, DOT_ON, fg=dot_col, bold=True)
        line2 = f"{status_sub}  {motion_label}" if w >= len(status_sub) + len(motion_label) + 6 else status_sub
        if len(line2) > w - 4:
            line2 = line2[: max(0, w - 4)]
        cv.text_right(w - 2, 1, line2, fg=c["muted"], dim=True)
        return 2

    # Full 4-row wordmark + ribbon header (matches jobctl).
    right_w = min(26, max(18, len(status_top) + 6, len(status_sub) + 6, len(motion_label) + 3))
    logo_budget = max(25, w - right_w - 7)
    lines = motion.logo_lines(logo_budget, theme)
    logo_w = max((len(row) for row, _ in lines), default=25)
    for r, (txt, rgb) in enumerate(lines):
        cv.text(1, r, txt, fg=rgb, bold=False)

    # Ribbon sits between wordmark and status cluster with breathing room.
    rx = logo_w + 3
    rw = w - right_w - rx - 3
    if rw >= 10:
        cv.overlay_ribbon(rx, 0, rw, 4, phase, theme, active=active, signal_role=signal_role)

    # Right-hand status cluster.
    sx = w - 2
    glyph = motion.spinner(phase) if (active and not paused) else DOT_ON
    cv.text_right(sx - len(status_top) - 1, 0, glyph, fg=dot_col, bold=True)
    cv.text_right(sx, 0, status_top, fg=c["fg"], bold=True)
    cv.text_right(sx, 1, status_sub, fg=c["accent"])
    cv.text_right(sx, 2, motion_label, fg=c["muted"], dim=True)
    return 4


def _draw_tabs(cv: Canvas, y: int, c: dict[str, RGB], tabs: list[TabSpec], active_tab: int, theme_name: str = "") -> None:
    x = 1
    for i, tab in enumerate(tabs):
        extra = f" {tab.badge}" if tab.badge else ""
        label = f" {i + 1} {tab.name}{extra} "
        if i == active_tab:
            cv.text(x, y, label, fg=c["accent"], bg=c["sel"], bold=True)
        else:
            cv.text(x, y, label, fg=c["muted"])
        x += len(label) + 1
    if theme_name:
        tag = f"theme {theme_name}"
        if x + len(tag) + 2 < cv.w:
            cv.text_right(cv.w - 2, y, tag, fg=c["muted"], dim=True)


def _draw_footer(cv: Canvas, y: int, c: dict[str, RGB], hints: list[tuple[str, str]]) -> None:
    # Centered shortcut strip that drops trailing hints rather than overflow.
    keep = list(hints)

    def width(items: list[tuple[str, str]]) -> int:
        return sum(len(k) + len(lbl) + 3 for k, lbl in items) - 2

    while len(keep) > 1 and width(keep) > cv.w - 2:
        drop = len(keep) - 1
        if keep[drop][0] == "q" and drop > 0:
            drop -= 1
        keep.pop(drop)
    total = width(keep)
    x = max(1, (cv.w - total) // 2)
    for k, lbl in keep:
        x += cv.text(x, y, k, fg=c["accent"], bold=True)
        x += cv.text(x, y, f" {lbl}  ", fg=c["muted"])


def _draw_meter(cv: Canvas, x: int, y: int, width: int, pct: float | None, c: dict[str, RGB], status: str = "") -> None:
    if width < 4:
        return
    if pct is None:
        cv.text(x, y, "-" * width, fg=c["border"], dim=True)
        return
    pct = max(0.0, min(100.0, pct))
    filled = int(round(pct / 100.0 * width))
    role = "error" if pct >= 90 else ("warning" if pct >= 75 else ("accent" if status != "ok" else "ok"))
    col = _status_color(c, role)
    for i in range(width):
        cv.put(x + i, y, "\u2501" if i < filled else "\u2500", fg=col if i < filled else c["border"])


def _draw_list_pane(
    cv: Canvas,
    x: int,
    y: int,
    w: int,
    h: int,
    c: dict[str, RGB],
    title: str,
    items: list[ListItem],
    idx: int,
    top: int,
    focused: bool,
    empty_hint: str,
    query: str = "",
) -> int:
    """Draw a rounded pane with 2-line rich rows. Returns clamped `top`."""
    count = str(len(items))
    right = f"filter: {query}" if query else ""
    cv.box(
        x, y, w, h,
        title=title,
        badge=count,
        right_label=right,
        border_fg=c["accent"] if focused else c["border"],
        title_fg=c["fg"],
        badge_fg=c["muted"],
    )
    inner_x = x + 1
    inner_w = w - 2
    inner_y = y + 1
    inner_h = h - 2
    if inner_h <= 0 or inner_w <= 4:
        return top

    if not items:
        msg = empty_hint if not query else f"No matches for '{query}'"
        cv.text(inner_x + max(1, (inner_w - len(msg)) // 2), inner_y + inner_h // 2, msg, fg=c["muted"], dim=True)
        return 0

    # Use 2-line rows (plus optional spacer) when tall enough, compact 1-line otherwise.
    two_line = inner_h >= 6
    stride = 3 if (two_line and inner_h >= 11) else (2 if two_line else 1)
    per_page = max(1, (inner_h + (1 if stride == 3 else 0)) // stride)
    if idx < top:
        top = idx
    if idx >= top + per_page:
        top = idx - per_page + 1
    top = max(0, min(top, max(0, len(items) - per_page)))

    for slot in range(per_page):
        j = top + slot
        if j >= len(items):
            break
        it = items[j]
        ry = inner_y + slot * stride
        if ry >= y + h - 1:
            break
        sel = j == idx
        row_bg = c["sel"] if sel else None
        rows_used = 2 if (two_line and ry + 1 < y + h - 1) else 1

        if sel:
            cv.fill(inner_x, ry, inner_w, rows_used, bg=row_bg)
            for rr in range(rows_used):
                cv.put(inner_x, ry + rr, SEL_BAR, fg=c["accent"], bg=row_bg, bold=True)

        tx = inner_x + 2
        right_str = it.right
        max_title = inner_w - 4 - (len(right_str) + 2 if right_str else 0)

        # Line 1: checkbox / glyph + title + optional tag badge + right-aligned metric
        if it.checked is not None:
            box_ch = CHECK_ON if it.checked else CHECK_OFF
            box_col = c["ok"] if it.checked else c["muted"]
            cv.put(tx, ry, box_ch, fg=box_col, bg=row_bg, bold=it.checked)
            tx += 2
            max_title -= 2
        elif it.glyph:
            cv.put(tx, ry, it.glyph, fg=_status_color(c, it.status), bg=row_bg, bold=True)
            tx += 2
            max_title -= 2
        else:
            cv.put(tx, ry, DOT_ON if it.status == "ok" else DOT_OFF, fg=_status_color(c, it.status), bg=row_bg)
            tx += 2
            max_title -= 2

        title_fg = c["fg"] if sel else (c["muted"] if it.dim else c["fg"])
        written = cv.text(tx, ry, it.title, fg=title_fg, bg=row_bg, bold=sel or (not it.dim and it.checked is True), dim=it.dim and not sel, max_w=max(4, max_title))
        bx = tx + written + 2
        if it.badge and bx + len(it.badge) + 2 < inner_x + inner_w - len(right_str) - 2:
            cv.text(bx, ry, f"[{it.badge}]", fg=c["warning"] if it.badge in ("pinned", "manual") else c["info"], bg=row_bg, bold=sel)

        if right_str:
            cv.text_right(inner_x + inner_w - 1, ry, right_str, fg=c["fg"] if sel else c["muted"], bg=row_bg)

        # Line 2: status dot + subtitle + optional meter bar
        if rows_used == 2:
            sx = inner_x + 4
            s_col = _status_color(c, it.status)
            if it.meter_pct is not None and inner_w >= 46:
                bar_w = 12
                _draw_meter(cv, sx, ry + 1, bar_w, it.meter_pct, c, it.status)
                cv.text(sx + bar_w + 2, ry + 1, it.subtitle, fg=c["muted"] if not sel else c["fg"], bg=row_bg, max_w=inner_w - bar_w - 8)
            else:
                if it.status in ("ok", "warning", "error", "accent"):
                    cv.put(sx, ry + 1, DOT_ON if it.status == "ok" else (DOT_WARN if it.status == "warning" else (DOT_ERR if it.status == "error" else DOT_OFF)), fg=s_col, bg=row_bg)
                    sx += 2
                cv.text(sx, ry + 1, it.subtitle, fg=c["muted"] if not sel else c["fg"], bg=row_bg, dim=it.dim and not sel, max_w=inner_x + inner_w - sx - 1)

    return top


def _draw_inspector(
    cv: Canvas,
    x: int,
    y: int,
    w: int,
    h: int,
    c: dict[str, RGB],
    item: ListItem | None,
    fallback_lines: list[tuple[str, str, str]] | None = None,
    pos_label: str = "",
) -> None:
    if h < 4:
        return
    title = (item.inspector_title or item.title) if item else "Inspector"
    cv.box(x, y, w, h, title=title, right_label=pos_label, border_fg=c["border"], title_fg=c["fg"])
    lines = item.inspector_lines if (item and item.inspector_lines) else (fallback_lines or [])
    inner_x = x + 2
    inner_w = w - 4
    inner_h = h - 2
    if not lines:
        cv.text(inner_x, y + 1, "Highlight an item to inspect details.", fg=c["muted"], dim=True)
        return
    label_w = min(18, max((len(lbl) for lbl, _, _ in lines), default=10) + 2)
    for i, (lbl, val, role) in enumerate(lines[:inner_h]):
        ry = y + 1 + i
        if lbl:
            cv.text(inner_x, ry, lbl, fg=c["muted"], max_w=label_w)
            cv.text(inner_x + label_w, ry, val, fg=_status_color(c, role) if role else c["fg"], bold=(i == 0), max_w=max(4, inner_w - label_w))
        else:
            cv.text(inner_x, ry, val, fg=_status_color(c, role) if role else c["fg"], max_w=inner_w)


def _draw_palette_overlay(cv: Canvas, c: dict[str, RGB], query: str, commands: list[tuple[str, str]], sel: int) -> None:
    pw = min(cv.w - 6, 62)
    ph = min(cv.h - 4, max(7, len(commands) + 5))
    px = (cv.w - pw) // 2
    py = max(2, (cv.h - ph) // 3)
    cv.fill(px, py, pw, ph, bg=c["bg"])
    cv.box(px, py, pw, ph, title="Commands", badge=str(len(commands)), border_fg=c["border"], title_fg=c["fg"], badge_fg=c["muted"])
    cv.text(px + 2, py + 1, f"> {query}", fg=c["accent"], bold=True, max_w=pw - 5)
    if 2 + len(query) + 4 < pw:
        cv.put(px + 4 + len(query), py + 1, SEL_BAR, fg=c["accent"], bold=True)
    cv.put(px, py + 2, "\u251c", fg=c["border"])
    cv.hline(px + 1, py + 2, pw - 2, fg=c["border"])
    cv.put(px + pw - 1, py + 2, "\u2524", fg=c["border"])
    max_rows = ph - 5
    if not commands:
        cv.text(px + 3, py + 3, "no matching commands", fg=c["muted"], dim=True, max_w=pw - 5)
    for i, (name, desc) in enumerate(commands[:max_rows]):
        ry = py + 3 + i
        is_sel = i == sel
        if is_sel:
            cv.fill(px + 1, ry, pw - 2, 1, bg=c["sel"])
            cv.put(px + 1, ry, SEL_BAR, fg=c["accent"], bg=c["sel"], bold=True)
        cv.text(px + 3, ry, name, fg=c["fg"], bg=c["sel"] if is_sel else None, bold=is_sel, max_w=18)
        cv.text(px + 22, ry, desc, fg=c["fg"] if is_sel else c["muted"], bg=c["sel"] if is_sel else None, max_w=pw - 24)
    cv.text(px + 2, py + ph - 2, "Enter run   Esc cancel   type to filter", fg=c["muted"], dim=True, max_w=pw - 4)


def _draw_clients_overlay(
    cv: Canvas,
    c: dict[str, RGB],
    clients: tuple[str, str, str],
) -> None:
    url, key, model = clients
    pw = min(78, cv.w - 4)
    ph = min(12, cv.h - 2)
    if pw < 26 or ph < 6:
        return
    px = (cv.w - pw) // 2
    py = max(1, (cv.h - ph) // 3)
    cv.fill(px, py, pw, ph, bg=c["bg"])
    cv.box(px, py, pw, ph, title="Use this model", border_fg=c["border"], title_fg=c["fg"])
    x = px + 3
    y = py + 2
    inner = pw - 6
    if model and model != "auto":
        model_text = f'"auto"  (pinned: {model})'
    else:
        model_text = '"auto"  (automatic routing)'
    cv.text(x, y, "Your own client - no harness change:", fg=c["accent"], bold=True, max_w=inner)
    y += 1
    for label, value in (("base URL", url), ("API key", key), ("model", model_text)):
        if y > py + ph - 3:
            break
        cv.text(x, y, f"{label:<10}", fg=c["muted"], max_w=10)
        cv.text(x + 11, y, value, fg=c["fg"], max_w=max(4, inner - 11))
        y += 1
    y += 1
    for cmd, desc in (("routerctl clients", "per-tool setup"),
                      ("routerctl clients --env", "write .env")):
        if y > py + ph - 3:
            break
        cv.text(x, y, cmd, fg=c["fg"], bold=True, max_w=min(len(cmd), inner))
        cv.text(x + 24, y, desc, fg=c["muted"], max_w=max(4, inner - 24))
        y += 1
    if y <= py + ph - 3:
        cv.text(x, y, "start ./routerctl  |  built-in shell optional: s", fg=c["muted"], max_w=inner)
    cv.text(px + 2, py + ph - 2, "Enter / Esc close   c toggle   q quit", fg=c["muted"], dim=True, max_w=pw - 4)


# --------------------------------------------------------------------------- terminal loop


class _KeyReader:
    """Buffered decoder for one keypress, including CSI/SS3 sequences.

    Reads in chunks so fast typing or a pasted burst never loses bytes, and an
    ESC that is followed by an ordinary key leaves that key in the buffer.
    """

    _SEQS = {
        "[A": "up", "OA": "up",
        "[B": "down", "OB": "down",
        "[C": "right", "OC": "right",
        "[D": "left", "OD": "left",
        "[Z": "shift-tab",
        "[H": "home", "[1~": "home", "OH": "home",
        "[F": "end", "[4~": "end", "OF": "end",
        "[5~": "pgup", "[6~": "pgdn",
        "[2~": "insert", "[3~": "delete",
    }

    def __init__(self, fd: int):
        self.fd = fd
        self.buf = bytearray()
        self.eof = False

    def _pull(self, timeout: float) -> bool:
        if self.eof:
            return False
        r, _, _ = select.select([self.fd], [], [], timeout)
        if not r:
            return False
        try:
            data = os.read(self.fd, 64)
        except OSError:
            data = b""
        if not data:
            self.eof = True
            return False
        self.buf.extend(data)
        return True

    def read(self, timeout: float) -> str | None:
        if not self.buf and not self._pull(timeout):
            return "eof" if self.eof else None
        if not self.buf:
            return None
        b0 = self.buf[0]
        if b0 == 27:
            if len(self.buf) == 1:
                self._pull(0.02)
            if len(self.buf) >= 2 and self.buf[1] in (ord("["), ord("O")):
                j = 2
                while True:
                    if j < len(self.buf) and 0x40 <= self.buf[j] <= 0x7E:
                        break
                    if j >= len(self.buf):
                        if not self._pull(0.02):
                            break
                    else:
                        j += 1
                if j < len(self.buf):
                    seq = bytes(self.buf[: j + 1])
                    del self.buf[: j + 1]
                else:
                    seq = bytes(self.buf)
                    self.buf.clear()
                body = seq[1:].decode("ascii", "ignore")
                return self._SEQS.get(body, "esc")
            del self.buf[0]
            return "esc"

        del self.buf[0]
        if b0 in (10, 13):
            return "enter"
        if b0 in (127, 8):
            return "backspace"
        if b0 == 9:
            return "tab"
        if b0 == 16:
            return "ctrl-p"
        if b0 == 3:
            return "ctrl-c"
        if b0 == 32:
            return "space"
        if 32 < b0 < 127:
            return chr(b0)
        if b0 >= 0xC0:
            need = 2 if b0 < 0xE0 else (3 if b0 < 0xF0 else 4)
            while len(self.buf) < need - 1 and self._pull(0.005):
                pass
            chunk = bytes([b0]) + bytes(self.buf[: need - 1])
            del self.buf[: need - 1]
            try:
                return chunk.decode("utf-8")
            except UnicodeDecodeError:
                return None
        return None

def _term_size() -> tuple[int, int]:
    sz = shutil.get_terminal_size((100, 30))
    return max(20, sz.columns), max(8, sz.lines)


class _AltScreen:
    """Enter alternate screen + raw mode; restore unconditionally."""

    def __init__(self):
        self.fd = sys.stdin.fileno()
        self.old = None
        self.resized = False
        self._prev_winch = None
        self._prev_signals: dict[int, object] = {}

    def _on_winch(self, *_):
        self.resized = True

    def _on_fatal(self, signum, _frame):
        raise SystemExit(128 + signum)

    def __enter__(self):
        self.old = termios.tcgetattr(self.fd)
        # TCSANOW keeps keys the user typed while startup data was loading.
        tty.setraw(self.fd, termios.TCSANOW)
        try:
            self._prev_winch = signal.signal(signal.SIGWINCH, self._on_winch)
            for sig in (signal.SIGTERM, signal.SIGHUP):
                self._prev_signals[sig] = signal.getsignal(sig)
                signal.signal(sig, self._on_fatal)
        except Exception:
            pass
        sys.stdout.write("\033[?1049h\033[?25l\033[2J\033[H")
        sys.stdout.flush()
        return self

    def __exit__(self, *_):
        try:
            sys.stdout.write("\033[0m\033[?25h\033[?1049l")
            sys.stdout.flush()
        finally:
            if self.old is not None:
                termios.tcsetattr(self.fd, termios.TCSADRAIN, self.old)
            try:
                if self._prev_winch is not None:
                    signal.signal(signal.SIGWINCH, self._prev_winch)
                for sig, prev in self._prev_signals.items():
                    signal.signal(sig, prev)
            except Exception:
                pass


def _cycle_theme(direction: int = 1) -> object:
    cur = T.painter().theme
    names = [t.name for t in T.THEMES]
    idx = names.index(cur.name) if cur.name in names else 0
    nxt = T.THEMES[(idx + direction) % len(T.THEMES)]
    T.save_theme(nxt)
    T.set_theme(nxt)
    return nxt


# --------------------------------------------------------------------------- frame builders


def _draw_body(
    cv: Canvas,
    y: int,
    h: int,
    c: dict[str, RGB],
    title: str,
    items: list[ListItem],
    idx: int,
    top: int,
    focused: bool,
    empty_hint: str,
    query: str,
    inspector: ListItem | None,
    fallback_lines: list[tuple[str, str, str]] | None,
    pos_label: str,
) -> int:
    """Side-by-side list + inspector on wide screens, stacked on narrow ones."""
    if h <= 0:
        return top
    if cv.w >= 112 and h >= 10:
        left_w = max(42, int((cv.w - 4) * 0.44))
        right_x = 1 + left_w + 1
        right_w = cv.w - right_x - 1
        top = _draw_list_pane(cv, 1, y, left_w, h, c, title, items, idx, top, focused, empty_hint, query)
        _draw_inspector(cv, right_x, y, right_w, h, c, inspector, fallback_lines=fallback_lines, pos_label=pos_label)
        return top
    insp_h = min(10, max(5, h // 3)) if h >= 12 else 0
    list_h = max(4, h - insp_h)
    top = _draw_list_pane(cv, 1, y, cv.w - 2, list_h, c, title, items, idx, top, focused, empty_hint, query)
    if insp_h:
        _draw_inspector(cv, 1, y + list_h, cv.w - 2, insp_h, c, inspector, fallback_lines=fallback_lines, pos_label=pos_label)
    return top




def render_list_screen(
    w: int,
    h: int,
    theme,
    phase: float,
    paused: bool,
    title: str,
    items: list[ListItem],
    idx: int,
    top: int,
    status_top: str,
    status_sub: str,
    hints: list[tuple[str, str]],
    query: str = "",
    status_role: str = "ok",
    signal_role: str | None = None,
    tab_label: str = "",
    badge: str = "",
) -> tuple[Canvas, int]:
    c = _colors(theme)
    cv = Canvas(w, h, base_bg=c["bg"] if theme.name != "Terminal" else None)
    hy = _draw_header(cv, c, theme, phase, paused, status_top, status_sub, status_role=status_role, signal_role=signal_role)

    # Single active tab chip.
    if tab_label and h >= 10:
        chip = f" {tab_label} "
        cv.text(1, hy, chip, fg=c["accent"], bg=c["sel"], bold=True)
        if badge:
            cv.text(len(chip) + 2, hy, badge, fg=c["muted"])
        tag = f"theme {theme.name}"
        if w > len(chip) + len(tag) + 18:
            cv.text_right(w - 2, hy, tag, fg=c["muted"], dim=True)
        hy += 1

    body_h = h - hy - 1
    cur = items[idx] if (items and 0 <= idx < len(items)) else None
    pos = f"{idx + 1} / {len(items)}" if items else "0 / 0"
    top = _draw_body(cv, hy, body_h, c, title, items, idx, top, True, "No items.", query, cur, None, pos)
    _draw_footer(cv, h - 1, c, hints)
    return cv, top


def render_dashboard_screen(
    w: int,
    h: int,
    theme,
    phase: float,
    paused: bool,
    tabs: list[TabSpec],
    active_tab: int,
    idx: int,
    top: int,
    query: str,
    status_top: str,
    status_role: str,
    hints: list[tuple[str, str]],
    palette: tuple[str, list[tuple[str, str]], int] | None = None,
    clients: tuple[str, str, str] | None = None,
) -> tuple[Canvas, int]:
    c = _colors(theme)
    cv = Canvas(w, h, base_bg=c["bg"] if theme.name != "Terminal" else None)
    tab = tabs[active_tab]
    status_sub = f"{tab.active_count} active" if active_tab == 0 else (f"{len(tab.items)} items")
    hy = _draw_header(
        cv, c, theme, phase, paused,
        status_top=status_top,
        status_sub=status_sub,
        status_role=status_role,
        signal_role=tab.signal_role,
        active=tab.active_count > 0,
    )
    if h >= 10:
        _draw_tabs(cv, hy, c, tabs, active_tab, theme.name)
        hy += 1

    filtered = [it for it in tab.items if query.lower() in (it.search_text or it.title + " " + it.subtitle).lower()] if query else tab.items
    body_h = h - hy - 1
    cur = filtered[idx] if (filtered and 0 <= idx < len(filtered)) else None
    pos = f"{idx + 1} / {len(filtered)}" if filtered else "0 / 0"
    top = _draw_body(
        cv, hy, body_h, c, tab.list_title or tab.name, filtered, idx, top,
        palette is None, tab.empty_hint, query, cur, tab.summary_lines, pos,
    )
    _draw_footer(cv, h - 1, c, hints)

    if palette is not None:
        pq, cmds, psel = palette
        _draw_palette_overlay(cv, c, pq, cmds, psel)
    if clients is not None:
        _draw_clients_overlay(cv, c, clients)
    return cv, top


# --------------------------------------------------------------------------- interactive runners


def _initial_paused() -> bool:
    return bool(os.environ.get("ROUTERCTL_NO_MOTION"))


def run_multiselect(
    title: str,
    items: list[ListItem],
    checked: list[str],
    status_top: str = "setup",
    tab_label: str = "1 Providers",
) -> list[str] | None:
    """Fullscreen themed provider multi-select with live ribbon & inspector."""
    chosen = set(checked)
    for it in items:
        it.checked = it.value in chosen
        it.dim = not it.checked
    vals = [it.value for it in items]

    idx, top, phase = 0, 0, 0.0
    paused = _initial_paused()
    depth = _color_depth()
    last = time.monotonic()

    with _AltScreen() as scr:
        keys = _KeyReader(scr.fd)
        last_size = (0, 0)
        while True:
            now = time.monotonic()
            if not paused:
                phase = (phase + (now - last) * 0.55) % (6.2831853 * 10.0)
            last = now

            w, h = _term_size()
            if last_size != (0, 0) and last_size != (w, h):
                sys.stdout.write("\033[2J")
            last_size = (w, h)
            theme = T.painter().theme
            hints = [
                ("Space", "toggle"),
                ("a", "all"),
                ("jk", "move"),
                ("t", "theme"),
                ("v", "motion"),
                ("Enter", "save"),
                ("q", "cancel"),
            ]
            sub = f"{len(chosen)} selected"
            cv, top = render_list_screen(
                w, h, theme, phase, paused,
                title=title, items=items, idx=idx, top=top,
                status_top=status_top, status_sub=sub,
                hints=hints, status_role="ok" if chosen else "warning",
                signal_role="ok" if chosen else "warning",
                tab_label=tab_label,
            )
            sys.stdout.write(cv.to_ansi(depth=depth))
            sys.stdout.flush()

            key = keys.read(0.08 if not paused else 0.4)
            if key is None:
                continue
            if key in ("up", "k"):
                idx = (idx - 1) % max(1, len(items))
            elif key in ("down", "j"):
                idx = (idx + 1) % max(1, len(items))
            elif key in ("home", "g"):
                idx = 0
            elif key in ("end", "G"):
                idx = max(0, len(items) - 1)
            elif key == "space" and items:
                it = items[idx]
                if it.value in chosen:
                    chosen.discard(it.value)
                    it.checked = False
                else:
                    chosen.add(it.value)
                    it.checked = True
                it.dim = not it.checked
            elif key == "a":
                all_on = all(v in chosen for v in vals)
                if all_on:
                    chosen.clear()
                else:
                    chosen.update(vals)
                for it in items:
                    it.checked = it.value in chosen
                    it.dim = not it.checked
            elif key == "v":
                paused = not paused
            elif key == "t":
                _cycle_theme()
            elif key == "enter":
                return [v for v in vals if v in chosen]
            elif key in ("q", "esc", "ctrl-c", "eof"):
                return None


def run_select(
    title: str,
    build_items: Callable[[], list[ListItem]],
    status_top: str = "router",
    tab_label: str = "1 Pick",
    on_space: Callable[[str], None] | None = None,
    allow_filter: bool = True,
) -> str | None:
    """Fullscreen themed single-select with live filter, ribbon & inspector."""
    items = build_items()
    idx, top, phase = 0, 0, 0.0
    query = ""
    filtering = False
    paused = _initial_paused()
    depth = _color_depth()
    last = time.monotonic()

    with _AltScreen() as scr:
        keys = _KeyReader(scr.fd)
        last_size = (0, 0)
        while True:
            now = time.monotonic()
            if not paused:
                phase = (phase + (now - last) * 0.55) % (6.2831853 * 10.0)
            last = now

            view = [
                it for it in items
                if query.lower() in (it.search_text or f"{it.title} {it.subtitle} {it.badge}").lower()
            ] if query else items
            if view:
                idx = max(0, min(idx, len(view) - 1))
            else:
                idx = 0

            w, h = _term_size()
            if last_size != (0, 0) and last_size != (w, h):
                sys.stdout.write("\033[2J")
            last_size = (w, h)
            theme = T.painter().theme
            hints = [("jk", "move")]
            if on_space:
                hints.append(("Space", "toggle"))
            if allow_filter:
                hints.append(("/", "find"))
            hints.extend([("t", "theme"), ("v", "motion"), ("Enter", "open"), ("q", "back")])

            cv, top = render_list_screen(
                w, h, theme, phase, paused,
                title=title, items=view, idx=idx, top=top,
                status_top=status_top, status_sub=f"{len(view)} shown",
                hints=hints, query=query, tab_label=tab_label,
            )
            sys.stdout.write(cv.to_ansi(depth=depth))
            sys.stdout.flush()

            key = keys.read(0.08 if not paused else 0.4)
            if key is None:
                continue

            if filtering:
                if key in ("esc", "ctrl-c", "eof"):
                    if key == "esc":
                        query, filtering, idx, top = "", False, 0, 0
                    else:
                        return None
                elif key == "enter":
                    filtering = False
                elif key == "backspace":
                    query, idx, top = query[:-1], 0, 0
                elif key in ("up", "k"):
                    idx = (idx - 1) % max(1, len(view))
                elif key in ("down", "j"):
                    idx = (idx + 1) % max(1, len(view))
                elif key == "home":
                    idx = 0
                elif key == "end":
                    idx = max(0, len(view) - 1)
                elif len(key) == 1 and key.isprintable():
                    query, idx, top = query + key, 0, 0
                continue

            if key in ("up", "k"):
                idx = (idx - 1) % max(1, len(view))
            elif key in ("down", "j"):
                idx = (idx + 1) % max(1, len(view))
            elif key in ("home", "g"):
                idx = 0
            elif key in ("end", "G"):
                idx = max(0, len(view) - 1)
            elif key == "space" and on_space is not None and view:
                on_space(view[idx].value)
                items = build_items()
            elif key == "enter" and view:
                return view[idx].value
            elif key == "/" and allow_filter:
                filtering = True
            elif key == "backspace" and query:
                query, idx, top = query[:-1], 0, 0
            elif key == "v":
                paused = not paused
            elif key == "t":
                _cycle_theme()
            elif key in ("q", "ctrl-c", "eof"):
                return None
            elif key == "esc":
                if query:
                    query, idx, top = "", 0, 0
                else:
                    return None
            elif allow_filter and len(key) == 1 and key.isprintable():
                filtering = True
                query, idx, top = key, 0, 0

def run_dashboard(
    load_tabs: Callable[[], tuple[list[TabSpec], str, str]],
    actions: dict[str, Callable[[int, ListItem | None], str | None]],
    palette_commands: list[tuple[str, str, Callable[[], str | None]]],
    clients_info: Callable[[], tuple[str, str, str]] | None = None,
    initial_clients: bool = False,
) -> str | None:
    """Fullscreen tabbed live dashboard with 3D Braille ribbon & command palette.

    `actions` maps keys like 'enter', 'space', 'u' to callables receiving
    `(tab_index, selected_item)` and returning a short action token (e.g. 'shell',
    'setup', 'pick', 'refresh', 'quit') or None to stay.
    """
    tabs, status_top, status_role = load_tabs()
    active_tab, idx, top, query, filtering = 0, 0, 0, "", False
    phase = 0.0
    paused = _initial_paused()
    palette_open, p_query, p_sel = False, "", 0
    clients_open = bool(initial_clients and clients_info is not None)
    depth = _color_depth()
    last = time.monotonic()
    last_live_refresh = last

    with _AltScreen() as scr:
        keys = _KeyReader(scr.fd)
        last_size = (0, 0)
        while True:
            now = time.monotonic()
            if now - last_live_refresh >= 60.0:
                tabs, status_top, status_role = load_tabs()
                last_live_refresh = now
            tab = tabs[active_tab]
            speed = 1.05 if tab.active_count > 0 else 0.55
            if not paused:
                phase = (phase + (now - last) * speed) % (6.2831853 * 10.0)
            last = now

            view = [
                it for it in tab.items
                if query.lower() in (it.search_text or f"{it.title} {it.subtitle} {it.badge}").lower()
            ] if query else tab.items
            idx = max(0, min(idx, max(0, len(view) - 1)))
            cur_item = view[idx] if view else None

            w, h = _term_size()
            if last_size != (0, 0) and last_size != (w, h):
                sys.stdout.write("\033[2J")
            last_size = (w, h)
            theme = T.painter().theme
            tab_hint = (
                ("Space", "toggle") if active_tab == 0
                else ("Enter", "pin") if active_tab == 1
                else ("r", "refresh")
            )
            hints = [
                ("1-4/Tab", "tabs"),
                ("jk", "move"),
                tab_hint,
                ("/", "find"),
                ("^P", "commands"),
                ("c", "clients"),
                ("t", "theme"),
                ("s", "shell"),
                ("q", "quit"),
            ]
            if active_tab == 1:
                hints.insert(3, ("u", "unpin"))
            pal_tuple = None
            filtered_cmds = []
            if palette_open:
                filtered_cmds = [
                    c for c in palette_commands
                    if p_query.lower() in (c[0] + " " + c[1]).lower()
                ]
                p_sel = max(0, min(p_sel, max(0, len(filtered_cmds) - 1)))
                pal_tuple = (p_query, [(n, d) for n, d, _ in filtered_cmds], p_sel)
            clients_tuple = clients_info() if (clients_open and clients_info is not None) else None

            cv, top = render_dashboard_screen(
                w, h, theme, phase, paused,
                tabs=tabs, active_tab=active_tab, idx=idx, top=top,
                query=query, status_top=status_top, status_role=status_role,
                hints=hints, palette=pal_tuple, clients=clients_tuple,
            )
            sys.stdout.write(cv.to_ansi(depth=depth))
            sys.stdout.flush()

            key = keys.read(0.07 if not paused else 0.4)
            if key is None:
                continue

            if clients_open:
                if key in ("q", "ctrl-c", "eof"):
                    return None
                if key in ("enter", "esc", "c"):
                    clients_open = False
                continue

            if palette_open:
                if key in ("esc", "ctrl-p", "ctrl-c"):
                    palette_open, p_query, p_sel = False, "", 0
                elif key == "eof":
                    return None
                elif key == "up":
                    p_sel = (p_sel - 1) % max(1, len(filtered_cmds))
                elif key == "down":
                    p_sel = (p_sel + 1) % max(1, len(filtered_cmds))
                elif key == "backspace":
                    p_query, p_sel = p_query[:-1], 0
                elif key == "enter" and filtered_cmds:
                    fn = filtered_cmds[p_sel][2]
                    palette_open, p_query, p_sel = False, "", 0
                    res = fn()
                    if res == "refresh":
                        tabs, status_top, status_role = load_tabs()
                    elif res == "clients" and clients_info is not None:
                        clients_open = True
                    elif res:
                        return res
                elif len(key) == 1 and key.isprintable():
                    p_query, p_sel = p_query + key, 0
                continue

            if filtering:
                if key in ("ctrl-c", "eof"):
                    return None
                if key == "esc":
                    filtering, query, idx, top = False, "", 0, 0
                elif key == "enter":
                    filtering = False
                elif key == "backspace":
                    query, idx, top = query[:-1], 0, 0
                elif key in ("up", "k"):
                    idx = (idx - 1) % max(1, len(view))
                elif key in ("down", "j"):
                    idx = (idx + 1) % max(1, len(view))
                elif key == "home":
                    idx = 0
                elif key == "end":
                    idx = max(0, len(view) - 1)
                elif len(key) == 1 and key.isprintable():
                    query, idx, top = query + key, 0, 0
                continue

            if key in ("q", "ctrl-c", "eof"):
                return None
            if key in ("ctrl-p", ":"):
                palette_open, p_query, p_sel = True, "", 0
            elif key == "/":
                filtering = True
            elif key == "tab":
                active_tab = (active_tab + 1) % len(tabs)
                idx, top, query = 0, 0, ""
            elif key == "shift-tab":
                active_tab = (active_tab - 1) % len(tabs)
                idx, top, query = 0, 0, ""
            elif key in ("1", "2", "3", "4"):
                t_i = int(key) - 1
                if t_i < len(tabs):
                    active_tab, idx, top, query = t_i, 0, 0, ""
            elif key in ("up", "k"):
                idx = (idx - 1) % max(1, len(view))
            elif key in ("down", "j"):
                idx = (idx + 1) % max(1, len(view))
            elif key in ("home", "g"):
                idx = 0
            elif key in ("end", "G"):
                idx = max(0, len(view) - 1)
            elif key == "pgup":
                idx = max(0, idx - 10)
            elif key == "pgdn":
                idx = min(max(0, len(view) - 1), idx + 10)
            elif key == "v":
                paused = not paused
            elif key == "t":
                _cycle_theme()
            elif key == "c" and clients_info is not None:
                clients_open = True
            elif key == "r":
                tabs, status_top, status_role = load_tabs()
            elif key == "s":
                return "shell"
            elif key in actions:
                res = actions[key](active_tab, cur_item)
                if res == "refresh":
                    tabs, status_top, status_role = load_tabs()
                elif res == "pinned":
                    tabs, status_top, status_role = load_tabs()
                    if clients_info is not None:
                        clients_open = True
                elif res:
                    return res
