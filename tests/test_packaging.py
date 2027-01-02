"""Regression tests for package-managed app initialization and updates."""
from __future__ import annotations

import io
import os
import subprocess
import tarfile
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


def write_app_archive(path: Path, version: str) -> None:
    files = {
        "VERSION": (f"{version}\n".encode(), 0o644),
        "routerctl": (
            b"from pathlib import Path\n"
            b"print(Path(__file__).with_name('VERSION').read_text().strip())\n",
            0o755,
        ),
        "zig-out/bin/router": (b"#!/bin/sh\nexit 0\n", 0o755),
    }
    with tarfile.open(path, "w:gz") as archive:
        for name, (content, mode) in files.items():
            info = tarfile.TarInfo(name)
            info.size = len(content)
            info.mode = mode
            archive.addfile(info, io.BytesIO(content))


class PackageLauncherTests(unittest.TestCase):
    def test_update_preserves_user_data_and_replaces_app_files(self):
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            package_root = root / "package"
            package_root.mkdir()
            state_root = root / "state"
            launcher = ROOT / "packaging" / "launcher.sh"
            env = os.environ | {
                "HOME": str(root / "home"),
                "XDG_DATA_HOME": str(state_root),
            }
            package_root.joinpath("VERSION").write_text("1.0\n")
            write_app_archive(package_root / "routerctl-app.tar.gz", "1.0")

            first = subprocess.run(
                ["sh", str(launcher), str(package_root), "routerctl", "--version"],
                check=True,
                capture_output=True,
                text=True,
                env=env,
            )
            self.assertEqual(first.stdout.strip(), "1.0")

            profile = state_root / "routerctl" / "data" / "profile.json"
            profile.parent.mkdir()
            profile.write_text('{"provider":"openrouter"}\n')
            package_root.joinpath("VERSION").write_text("2.0\n")
            write_app_archive(package_root / "routerctl-app.tar.gz", "2.0")

            second = subprocess.run(
                ["sh", str(launcher), str(package_root), "routerctl", "--version"],
                check=True,
                capture_output=True,
                text=True,
                env=env,
            )
            self.assertEqual(second.stdout.strip(), "2.0")
            self.assertEqual(profile.read_text(), '{"provider":"openrouter"}\n')


if __name__ == "__main__":
    unittest.main()
