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

`--queue` also queues the same turns as deferrable work, which is how the
deferrable-queue numbers are reproduced:

    python3 bench/trace.py --queue
    router queue list
    python3 tools/queue_run.py --dry-run

The trace is deliberately boring: one coding session, ten turns, four classes,
timestamps inside the prompt-cache TTL so the session policy has a warm prefix to
protect. What it is not is real: it says nothing about your own mix of work.
"""
from __future__ import annotations

import argparse
import json
import subprocess
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
LOG = ROOT / "data" / "log.ndjson"
QUEUE = ROOT / "data" / "queue.ndjson"
BACKUP_SUFFIX = ".trace-backup"
BIN = ROOT / "zig-out" / "bin" / "router"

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


# Task text per class, so a queued job classifies the way the trace says it should.
# `--class` is passed anyway; this is what a real submitter would write.
QUEUE_TASKS = {
    "code": "add a retry to the upload helper",
    "hard": "refactor the ledger fold and fix the race",
    "plan": "design the approach for the scheduler",
    "trivial": "summarise the open issues",
}


def seed_queue(tier: str) -> int:
    """Queue the same turns as deferrable work, so the queue can be measured too."""
    if not BIN.exists():
        print(f"! build first: zig build -Doptimize=ReleaseSafe  ({BIN} missing)")
        return 1
    QUEUE.parent.mkdir(exist_ok=True)
    n = 0
    for cls, in_tok, out_tok in TURNS:
        out = subprocess.run(
            [str(BIN), "queue", "add", QUEUE_TASKS[cls],
             "--class", cls, "--est-in", str(in_tok), "--est-out", str(out_tok),
             "--tier", tier],
            capture_output=True, text=True,
            # The engine resolves catalog/ and data/ relative to the working
            # directory, so this must run from the repo root to work from anywhere.
            cwd=str(ROOT),
        )
        if out.returncode != 0:
            print(f"! queue add failed: {out.stderr.strip()}")
            return 1
        n += 1
    print(f"queued {n} deferrable job(s) in {QUEUE} (tier {tier})")
    return 0


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[1])
    ap.add_argument("--restore", action="store_true",
                    help="restore the log (and queue) saved by a previous run and exit")
    ap.add_argument("--force", action="store_true",
                    help="overwrite existing files without saving a backup")
    ap.add_argument("--queue", action="store_true",
                    help="also queue the same turns as deferrable work")
    ap.add_argument("--queue-tier", default="batch", choices=["batch", "flex", "standard"],
                    help="tier for --queue jobs (batch is held for the window; flex is not)")
    args = ap.parse_args()

    targets = [LOG] + ([QUEUE] if args.queue else [])

    if args.restore:
        restored = 0
        for p in (LOG, QUEUE):
            b = p.with_suffix(p.suffix + BACKUP_SUFFIX)
            if b.exists():
                p.write_bytes(b.read_bytes())
                b.unlink()
                print(f"restored {p}")
                restored += 1
        if not restored:
            print("nothing to restore")
            return 1
        return 0

    for p in targets:
        b = p.with_suffix(p.suffix + BACKUP_SUFFIX)
        if p.exists() and p.stat().st_size > 0 and not args.force:
            if b.exists():
                print(f"! {b} already exists - run --restore first, or pass --force")
                return 1
            b.write_bytes(p.read_bytes())
            print(f"saved your {p.name} to {b.name} (restore: python3 bench/trace.py --restore)")

    LOG.parent.mkdir(exist_ok=True)
    events = build(int(time.time()))
    LOG.write_text("".join(json.dumps(e) + "\n" for e in events))

    classes: dict[str, int] = {}
    for e in events:
        classes[e["class"]] = classes.get(e["class"], 0) + 1
    print(f"wrote {len(events)} synthetic request(s) to {LOG}")
    print(f"  classes: {', '.join(f'{k}={v}' for k, v in sorted(classes.items()))}")
    print("  now: router backtest [--tier flex]")

    if args.queue:
        # A fresh queue, or the demo is not reproducible.
        QUEUE.unlink(missing_ok=True)
        if seed_queue(args.queue_tier) != 0:
            return 1
        print("  now: router queue list && python3 tools/queue_run.py --dry-run")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
