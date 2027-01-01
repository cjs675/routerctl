#!/usr/bin/env python3
"""
hotpath.py - measure what the LiteLLM hook actually pays per request.

The pre-call hook shells out to `router pick` and the success hook to
`router record`, so both are on the critical path of every inference request.
This quantifies it and exercises the append-only ledger under concurrency.
Restores your data/ when it finishes.

    python3 bench/hotpath.py
"""
from __future__ import annotations

import json
import statistics
import subprocess
import time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
BIN = ROOT / "zig-out" / "bin" / "router"
DATA = ROOT / "data"
LOG = DATA / "log.ndjson"
LEDGER = DATA / "ledger.json"

TASK = "refactor the caching layer and fix the race"
EVENT = {"t": "e", "ts": 0, "bucket": "bedrock_credit", "model": "bedrock/x",
         "class": "code", "in_tok": 8000, "out_tok": 1500, "cost": 0.0001}


def ms(fn, n: int) -> list[float]:
    out = []
    for _ in range(n):
        t = time.perf_counter()
        fn()
        out.append((time.perf_counter() - t) * 1000)
    return out


def stats(xs: list[float]) -> str:
    xs = sorted(xs)
    return (f"p50 {statistics.median(xs):7.2f} ms   "
            f"p95 {xs[int(len(xs) * 0.95) - 1]:7.2f} ms   "
            f"max {xs[-1]:7.2f} ms")


def run(*args: str) -> None:
    subprocess.run([str(BIN), *args], capture_output=True)


def seed_log(n: int) -> None:
    """n pre-existing events in the append-only log."""
    DATA.mkdir(exist_ok=True)
    LEDGER.unlink(missing_ok=True)  # retired: state lives in the log now
    LOG.write_text("".join(json.dumps(EVENT) + "\n" for _ in range(n)))


def count_events() -> int:
    if not LOG.exists():
        return 0
    n = 0
    for line in LOG.read_text().splitlines():
        if not line.strip():
            continue
        try:
            if json.loads(line).get("t") == "e":
                n += 1
        except Exception:
            pass
    return n


def record() -> None:
    run("record", "--bucket", "bedrock_credit", "--model", "bedrock/x",
        "--class", "code", "--in", "8000", "--out", "1500")


def main() -> int:
    if not BIN.exists():
        print(f"build first: zig build -Doptimize=ReleaseSafe  ({BIN} missing)")
        return 1

    saved = {p: (p.read_bytes() if p.exists() else None) for p in (LOG, LEDGER)}
    try:
        print(f"\n=== the hook's hot path (n=200, {BIN.name}) ===\n")
        seed_log(0)

        ts = ms(lambda: run("pick", TASK, "--json"), 200)
        print(f"  router pick   (subprocess)   {stats(ts)}")

        ts = ms(lambda: run("head", "--json"), 100)
        print(f"  router head   (subprocess)   {stats(ts)}")

        # append-only: cost must not depend on how big the ledger already is
        for n in (0, 1000, 10000):
            seed_log(n)
            ts = ms(record, 30)
            print(f"  router record (log n={n:<5})    {stats(ts)}")

        seed_log(0)
        N = 64
        with ThreadPoolExecutor(16) as ex:
            list(ex.map(lambda _: record(), range(N)))
        got = count_events()
        lost = N - got
        print(f"\n=== concurrency: {N} parallel `record` calls ===")
        print(f"  events recorded {got}/{N}   ->   {lost} LOST UPDATES "
              f"({'read-modify-write race' if lost else 'ok - append + lock'})")

        print("\n  interpretation: every ms above is paid per inference request;")
        print("  record must stay flat as the ledger grows.\n")
    finally:
        for p, blob in saved.items():
            if blob is None:
                p.unlink(missing_ok=True)
            else:
                p.write_bytes(blob)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
