#!/usr/bin/env python3
"""
queue_run.py - drain the deferrable queue.

`router queue next` says which jobs may be dispatched now, at which tier and on
which model. Deciding that is the engine's job; *submitting* is not, because it
depends on which provider you are actually talking to. So the submission step is
a command you supply:

    python3 tools/queue_run.py --dry-run              # show the plan, change nothing
    python3 tools/queue_run.py --cmd './submit.sh'    # pipe each job to your script
    python3 tools/queue_run.py --cmd '...' --max 5    # dispatch at most 5

Each job is written to the command's stdin as one JSON object. The command must
print a JSON object on stdout with at least {"model": "<provider>/<id>"}, and may
add {"cost": 0.012, "cached_tok": 1234}. The job is then closed with
`router queue done`, which books the spend against the ledger -- so work the queue
ran still shows up in the budgets the shadow prices are computed from.

A dispatcher that exits non-zero, or prints no model, fails the job (with the
reason recorded) rather than losing it.
"""
from __future__ import annotations

import argparse
import json
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DEFAULT_ROUTER = ROOT / "zig-out" / "bin" / "router"


def router(binary: Path, *args: str) -> str:
    # cwd matters: the engine resolves catalog/ and data/ relative to the working
    # directory, so this has to work from any directory.
    out = subprocess.run([str(binary), *args], capture_output=True, text=True, cwd=str(ROOT))
    if out.returncode != 0:
        raise SystemExit(f"router {' '.join(args)} failed: {out.stderr.strip()}")
    return out.stdout


def next_jobs(binary: Path) -> list[dict]:
    text = router(binary, "queue", "next", "--json").strip()
    if not text:
        return []
    return json.loads(text)


def dispatch(cmd: str, job: dict) -> dict:
    """Run the dispatcher, handing it the job on stdin."""
    proc = subprocess.run(
        cmd, shell=True, input=json.dumps(job), capture_output=True, text=True,
        cwd=str(ROOT),
    )
    if proc.returncode != 0:
        raise RuntimeError((proc.stderr or proc.stdout or "non-zero exit").strip()[:200])
    line = proc.stdout.strip().splitlines()[-1] if proc.stdout.strip() else ""
    try:
        result = json.loads(line)
    except Exception:
        raise RuntimeError(f"dispatcher printed no JSON: {line[:120]!r}")
    if not result.get("model"):
        raise RuntimeError("dispatcher JSON has no 'model'")
    return result


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[1])
    ap.add_argument("--cmd", default="", help="dispatcher command; gets the job JSON on stdin")
    ap.add_argument("--dry-run", action="store_true",
                    help="show what would be dispatched and stop")
    ap.add_argument("--max", type=int, default=0, help="dispatch at most N jobs")
    ap.add_argument("--router", default=str(DEFAULT_ROUTER), help="path to the router binary")
    args = ap.parse_args()

    binary = Path(args.router)
    if not binary.exists():
        print(f"build first: zig build -Doptimize=ReleaseSafe  ({binary} missing)")
        return 1
    if not args.dry_run and not args.cmd:
        print("nothing to do: pass --cmd '<dispatcher>' or --dry-run")
        return 1

    jobs = next_jobs(binary)
    if not jobs:
        print("nothing to dispatch now")
        return 0
    if args.max > 0:
        jobs = jobs[: args.max]

    dispatched = 0
    saving = 0.0
    failed = 0

    for job in jobs:
        label = f"{job['id']}  [{job['class']}] tier {job['tier']} ({job['reason']})"
        if args.dry_run:
            print(f"  would dispatch  {label}")
            print(f"      {job['model']}  ${job['cost_usd']:.6f}  "
                  f"(interactive ${job['standard_cost_usd']:.6f}, "
                  f"saves ${job['saving_usd']:.6f})")
            dispatched += 1
            saving += job["saving_usd"]
            continue

        try:
            result = dispatch(args.cmd, job)
        except RuntimeError as e:
            router(binary, "queue", "fail", job["id"], "--note", str(e))
            print(f"  FAILED          {label}: {e}")
            failed += 1
            continue

        cmd = ["queue", "done", job["id"], "--model", result["model"]]
        if result.get("cost") is not None:
            cmd += ["--cost", str(result["cost"])]
        if result.get("cached_tok"):
            cmd += ["--cached", str(int(result["cached_tok"]))]
        router(binary, *cmd)
        print(f"  dispatched      {label} -> {result['model']}")
        dispatched += 1
        saving += job["saving_usd"]

    verb = "would dispatch" if args.dry_run else "dispatched"
    print(f"\n{verb} {dispatched} job(s), {failed} failed, "
          f"projected saving ${saving:.6f}")
    if args.dry_run:
        print("dry run: nothing was submitted and no job was closed")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
