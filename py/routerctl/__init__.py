"""routerctl's presentation layer.

Split out of the single-file control plane so that colour, layout and chrome have
one home each instead of being re-invented at every call site. Nothing here knows
how to route a request; nothing outside here writes an escape sequence.
"""
from . import chrome, motion, render, theme, tui  # noqa: F401

__all__ = ["chrome", "motion", "render", "theme", "tui"]
