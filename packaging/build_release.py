#!/usr/bin/env python3
"""Create a reproducible platform archive from tracked sources and a Zig binary."""

from __future__ import annotations

import gzip
import hashlib
import os
import subprocess
import sys
import tarfile
from pathlib import Path


def main() -> int:
    if len(sys.argv) != 5:
        raise SystemExit("usage: build_release.py VERSION OS ARCH BINARY")
    version, os_name, arch, binary_arg = sys.argv[1:]
    root = Path(__file__).resolve().parents[1]
    binary = Path(binary_arg).resolve()
    if not binary.is_file():
        raise SystemExit(f"missing engine binary: {binary}")

    timestamp = int(subprocess.check_output(
        ["git", "show", "-s", "--format=%ct", "HEAD"], cwd=root, text=True
    ).strip())
    paths = subprocess.check_output(["git", "ls-files", "-z"], cwd=root).split(b"\0")
    output_dir = root / "dist"
    output_dir.mkdir(exist_ok=True)
    asset = output_dir / f"routerctl-{os_name}-{arch}.tar.gz"

    with asset.open("wb") as raw:
        with gzip.GzipFile(fileobj=raw, mode="wb", mtime=0) as compressed:
            with tarfile.open(fileobj=compressed, mode="w") as archive:
                for encoded in paths:
                    if not encoded:
                        continue
                    relative = Path(os.fsdecode(encoded))
                    if relative.as_posix() == "VERSION":
                        continue
                    add_file(archive, root / relative, relative.as_posix(), timestamp)
                add_bytes(archive, f"{version}\n".encode("ascii"), "VERSION", timestamp, 0o644)
                add_file(archive, binary, "zig-out/bin/router", timestamp, 0o755)

    digest = hashlib.sha256(asset.read_bytes()).hexdigest()
    asset.with_suffix(asset.suffix + ".sha256").write_text(
        f"{digest}  {asset.name}\n", encoding="ascii"
    )
    return 0


def add_file(archive: tarfile.TarFile, path: Path, name: str, timestamp: int, mode: int | None = None) -> None:
    info = archive.gettarinfo(str(path), arcname=name)
    info.uid = info.gid = 0
    info.uname = info.gname = ""
    info.mtime = timestamp
    if mode is not None:
        info.mode = mode
    if info.isfile():
        with path.open("rb") as stream:
            archive.addfile(info, stream)
    else:
        archive.addfile(info)


def add_bytes(archive: tarfile.TarFile, data: bytes, name: str, timestamp: int, mode: int) -> None:
    from io import BytesIO

    info = tarfile.TarInfo(name)
    info.size = len(data)
    info.mode = mode
    info.uid = info.gid = 0
    info.uname = info.gname = ""
    info.mtime = timestamp
    archive.addfile(info, BytesIO(data))


if __name__ == "__main__":
    raise SystemExit(main())
