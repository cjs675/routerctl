"""Animated 3D ribbon shader and gradient pixel wordmark for the interactive TUI.

Inspired directly by jobctl's motion header: a twisted ribbon projected onto the
2 x 4 dot grid of Unicode Braille cells (U+2800..U+28FF), giving eight sub-pixels
per terminal cell with smooth depth lighting, a travelling pulse wave, edge fade,
and semantic signal tinting. Zero external dependencies, zero GPU, SSH-safe.
"""
from __future__ import annotations

import math

RGB = tuple[int, int, int]

# Nonconsecutive dot bits for left (col 0) and right (col 1) halves of a Braille cell.
_DOTS = ((0x01, 0x02, 0x04, 0x40), (0x08, 0x10, 0x20, 0x80))

# Braille spinner frames for live/active indicators.
SPINNER = ("\u280b", "\u2819", "\u2839", "\u2838", "\u283c", "\u2834", "\u2826", "\u2807")

# Compact 4-row half-block wordmark ("router", 25 cols) for 80-column terminals,
# keeping generous room for the animated 3D Braille ribbon beside it.
LOGO_ROWS: tuple[str, ...] = (
    "              \u2584          ",
    "\u2588\u2580\u2580 \u2584\u2580\u2580\u2584 \u2588 \u2588 \u2580\u2588\u2580 \u2584\u2580\u2580\u2584 \u2588\u2580\u2580",
    "\u2588   \u2580\u2584\u2584\u2580 \u2580\u2584\u2580  \u2580\u2584 \u2588\u2584\u2584  \u2588  ",
    "                         ",
)

# Full wordmark ("routerctl", 36 cols) for wider terminals.
LOGO_WIDE_ROWS: tuple[str, ...] = (
    "              \u2584                \u2584   \u2588",
    "\u2588\u2580\u2580 \u2584\u2580\u2580\u2584 \u2588 \u2588 \u2580\u2588\u2580 \u2584\u2580\u2580\u2584 \u2588\u2580\u2580 \u2584\u2580\u2580 \u2580\u2588\u2580  \u2588",
    "\u2588   \u2580\u2584\u2584\u2580 \u2580\u2584\u2580  \u2580\u2584 \u2588\u2584\u2584  \u2588   \u2580\u2584\u2584  \u2580\u2584  \u2588",
    "                                    ",
)


def blend(a: RGB, b: RGB, k: float) -> RGB:
    """Linear RGB blend clamped to [0, 1]."""
    if k <= 0.0:
        return a
    if k >= 1.0:
        return b
    return (
        int(a[0] + (b[0] - a[0]) * k),
        int(a[1] + (b[1] - a[1]) * k),
        int(a[2] + (b[2] - a[2]) * k),
    )


def role_rgb(theme, role: str, fallback: RGB = (128, 128, 128)) -> RGB:
    rgb = theme.rgb(role)
    return rgb if rgb is not None else fallback


def logo_lines(width: int, theme) -> list[tuple[str, RGB]]:
    """Return (row_text, rgb) pairs for the gradient wordmark that fits `width`."""
    rows = LOGO_WIDE_ROWS if width >= 40 else LOGO_ROWS
    accent = role_rgb(theme, "accent", (201, 154, 118))
    info = role_rgb(theme, "info", (147, 167, 176))
    n = max(1, len(rows) - 1)
    return [(row, blend(accent, info, i / n)) for i, row in enumerate(rows)]


def render_ribbon(
    width: int,
    height: int,
    phase: float,
    theme,
    active: bool = False,
    signal_role: str | None = None,
) -> list[list[tuple[str, RGB] | None]]:
    """Sample a 3D twisted ribbon into a height x width grid of (braille_char, rgb).

    Returns None for empty cells so callers can overlay cleanly over the background.
    """
    if width <= 2 or height <= 0:
        return []

    strands = max(3, min(11, height + (2 if active else 1)))
    mid = (height * 4 - 1) * 0.5
    max_dot = height * 4 - 1

    c_border = role_rgb(theme, "border", (57, 65, 59))
    c_info = role_rgb(theme, "info", (147, 167, 176))
    c_accent = role_rgb(theme, "accent", (201, 154, 118))
    c_signal = role_rgb(theme, signal_role) if signal_role else None

    grid: list[list[tuple[str, RGB] | None]] = [[None] * width for _ in range(height)]
    denom = max(1.0, float(2 * width - 1))
    s_denom = max(1.0, float(strands - 1))

    for x in range(width):
        col_dots = [0] * height
        col_light = [0.0] * height

        for sub in (0, 1):
            dots = _DOTS[sub]
            u = (2.0 * x + sub) / denom
            ang = 8.0 * u - phase
            center = 0.42 * math.sin(ang) + 0.14 * math.cos(13.0 * u + phase * 0.7)
            twist = math.sin(9.8 * u + phase * 0.6)
            depth = math.cos(9.8 * u + phase * 0.6)

            for i in range(strands):
                s = 2.0 * i / s_denom - 1.0
                bend = (1.0 - s * s) * 0.36
                z = s * depth - bend * twist
                y = center + 0.42 * (s * twist + bend * depth) / (1.12 - z * 0.12)
                dot = int(round((1.0 + y) * mid))
                if dot < 0:
                    dot = 0
                elif dot > max_dot:
                    dot = max_dot
                row = dot >> 2
                col_dots[row] |= dots[dot & 3]
                lum = 0.52 + 0.41 * z + 0.07 * abs(s)
                if lum > col_light[row]:
                    col_light[row] = lum

        u_col = x / max(1.0, float(width - 1))
        fade = min(1.0, min(u_col, 1.0 - u_col) * 7.0)
        mix_k = round(((1.0 + math.cos(u_col * 6.0 - phase)) * 5.0)) / 10.0
        hue = blend(c_info, c_accent, mix_k)
        pulse_base = max(0.0, math.cos(u_col * 9.0 - phase * 2.4))
        pulse = pulse_base ** 10

        if c_signal is not None:
            front = max(0.0, math.cos(u_col * 6.0 + phase * 2.0)) ** 3
            hue = blend(hue, c_signal, 0.25 + 0.75 * front)

        for y in range(height):
            d = col_dots[y]
            if d == 0:
                continue
            light = min(1.0, col_light[y] + 0.22 * pulse) * fade
            quant = round(math.sqrt(max(0.0, light)) * 12.0) / 12.0
            color = blend(c_border, hue, quant)
            grid[y][x] = (chr(0x2800 + d), color)

    return grid


def spinner(phase: float) -> str:
    return SPINNER[int(phase * 11.0) % len(SPINNER)]
