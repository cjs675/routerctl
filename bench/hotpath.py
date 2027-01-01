#!/usr/bin/env python3
"""
hotpath.py - measure what the LiteLLM hook actually pays per request.

The pre-call hook shells out to `router pick` and the success hook to
`router record`, so both are on the critical path of every single inference
request. This quantifies it, and demonstrates how the ledger behaves under
concurrency. Restores your ledger when it finishes.

    python3 bench/hotpath.py
"""
from __future__ import annotations

import json
import shutil
import statistics
import subprocess
import time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
BIN = ROOT / "zig-out" / "bin" / "router"
DATA = ROOT / "data"
LEDGER = DATA / "ledger.json"

TASK = "refactor the caching layer and fix the race"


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


def seed_ledger(n_events: int) -> None:
    DATA.mkdir(exist_ok=True)
    LEDGER.write_text(json.dumps({
        "updated_at": 0,
        "buckets": [{"id": "bedrock_credit", "spent_usd": 0.0, "spent_7d_usd": 0.0}],
        "observed": [],
        "events": [
            {"ts": 0, "bucket": "bedrock_credit", "model": "bedrock/x",
             "class": "code", "in_tok": 8000, "out_tok": 1500, "cost": 0.0001}
            for _ in range(n_events)
        ],
    }))


def main() -> int:
    if not BIN.exists():
        print(f"build first: zig build -Doptimize=ReleaseSafe  ({BIN} missing)")
        return 1

    saved = LEDGER.read_bytes() if LEDGER.exists() else None
    try:
        print(f"\n=== the hook's hot path (n=200, {BIN.name}) ===\n")

        # 1) pick - the pre-call decision, spawned once per request
        seed_ledger(0)
        ts = ms(lambda: run("pick", TASK, "--json"), 200)
        print(f"  router pick   (subprocess)   {stats(ts)}")

        # 2) head - same engine, no ledger write
        ts = ms(lambda: run("head", "--json"), 100)
        print(f"  router head   (subprocess)   {stats(ts)}")

        # 3) record - the success hook, rewrites the WHOLE ledger each call
        for n in (0, 100, 1000, 5000):
            seed_ledger(n)
            ts = ms(lambda: run("record", "--bucket", "bedrock_credit",
                                "--model", "bedrock/x", "--class", "code",
                                "--in", "8000", "--out", "1500"), 30)
            print(f"  router record (ledger n={n:<4})    {stats(ts)}")

        # 4) concurrency: independent records racing on the same JSON file
        seed_ledger(0)
        N = 64
        with ThreadPoolExecutor(16) as ex:
            list(ex.map(lambda _: run("record", "--bucket", "bedrock_credit",
                                      "--model", "bedrock/x", "--class", "code",
                                      "--in", "8000", "--out", "1500"), range(N)))
        got = len(json.loads(LEDGER.read_text())["events"])
        lost = N - got
        print(f"\n=== concurrency: {N} parallel `record` calls ===")
        print(f"  events recorded {got}/{N}   ->   {lost} LOST UPDATES "
              f"({'read-modify-write race' if lost else 'ok'})")

        print("\n  interpretation: every ms above is paid per inference request,")
        print("  and `record` grows with ledger size because it rewrites the file.\n")
    finally:
        if saved is not None:
            LEDGER.write_bytes(saved)
        else:
            LEDGER.unlink(missing_ok=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
