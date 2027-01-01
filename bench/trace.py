#!/usr/bin/env python3
"""
trace.py - write a reproducible synthetic demand trace into data/log.ndjson.

`router backtest` replays whatever is in the append-only log, and a real log is
personal and machine-specific, so it cannot be committed. That makes the numbers
in docs/perf.md impossible to reproduce from a clean checkout. This writes a
fixed synthetic coding trace instead, so anyone can regenerate them:

    python3 bench/trace.py                 # write the trace
    router backtest                        # interactive (standard) tier
    router backtest --tier flex            # deferrable tier
    python3 bench/trace.py --restore       # put your own log back

The trace is deliberately boring: one coding session, ten turns, four classes,
timestamps inside the prompt-cache TTL so the session policy has a warm prefix to
protect. What it is not is real: it says nothing about your own mix of work.
"""
from __future__ import annotations

import argparse
import json
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
LOG = ROOT / "data" / "log.ndjson"
BACKUP = ROOT / "data" / "log.ndjson.trace-backup"

# (class, in_tokens, out_tokens) per turn. 40k in / 1.5k out is a realistic
# coding turn: a big resent prefix and a short answer.
TURNS: list[tuple[str, int, int]] = [
    ("code", 40000, 1500),
    ("code", 40000, 1500),
    ("code", 40000, 1500),
    ("code", 40000, 1500),
    ("code", 40000, 1500),
    ("code", 40000, 1500),
    ("hard", 40000, 1500),
    ("hard", 40000, 1500),
    ("plan", 40000, 1500),
    ("plan", 40000, 1500),
]

# Inside catalog/buckets.json `cache_ttl_seconds` (300), so the prefix stays warm.
GAP_SECONDS = 60


def build(now: int) -> list[dict]:
    start = now - len(TURNS) * GAP_SECONDS
    out = []
    for i, (cls, in_tok, out_tok) in enumerate(TURNS):
        out.append({
            "t": "e",
            "ts": start + i * GAP_SECONDS,
            "bucket": "bedrock_credit",
            "model": "trace",
            "class": cls,
            "in_tok": in_tok,
            "out_tok": out_tok,
            "cost": 0.0,
        })
    return out


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[1])
    ap.add_argument("--restore", action="store_true",
                    help="restore the log saved by a previous run and exit")
    ap.add_argument("--force", action="store_true",
                    help="overwrite an existing log without saving a backup")
    args = ap.parse_args()

    if args.restore:
        if not BACKUP.exists():
            print(f"nothing to restore: {BACKUP} does not exist")
            return 1
        LOG.write_bytes(BACKUP.read_bytes())
        BACKUP.unlink()
        print(f"restored your log from {BACKUP}")
        return 0

    if LOG.exists() and LOG.stat().st_size > 0 and not args.force:
        if BACKUP.exists():
            print(f"! {BACKUP} already exists - run --restore first, or pass --force")
            return 1
        BACKUP.write_bytes(LOG.read_bytes())
        print(f"saved your log to {BACKUP} (restore with: python3 bench/trace.py --restore)")

    LOG.parent.mkdir(exist_ok=True)
    events = build(int(time.time()))
    LOG.write_text("".join(json.dumps(e) + "\n" for e in events))

    classes: dict[str, int] = {}
    for e in events:
        classes[e["class"]] = classes.get(e["class"], 0) + 1
    print(f"wrote {len(events)} synthetic request(s) to {LOG}")
    print(f"  classes: {', '.join(f'{k}={v}' for k, v in sorted(classes.items()))}")
    print("  now: router backtest [--tier flex]")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
