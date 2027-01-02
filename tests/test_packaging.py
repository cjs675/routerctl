"""Regression tests for package-managed app initialization and updates."""
from __future__ import annotations

import io
import os
import subprocess
import sys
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


class HomebrewFormulaTests(unittest.TestCase):
    def test_formula_renders_without_an_intel_macos_archive(self):
        with tempfile.TemporaryDirectory() as td:
            release = Path(td)
            for name in (
                "routerctl-macos-aarch64.tar.gz",
                "routerctl-linux-aarch64.tar.gz",
                "routerctl-linux-x86_64.tar.gz",
            ):
                (release / name).write_bytes(b"release archive")

            subprocess.run(
                [
                    sys.executable,
                    str(ROOT / "packaging" / "render_homebrew.py"),
                    "v0.2.0",
                    str(release),
                ],
                check=True,
                capture_output=True,
                text=True,
            )
            formula = (release / "routerctl.rb").read_text()

            self.assertIn("routerctl-macos-aarch64.tar.gz", formula)
            self.assertIn("routerctl-linux-x86_64.tar.gz", formula)
            self.assertNotIn("routerctl-macos-x86_64.tar.gz", formula)


class InstallerArchitectureTests(unittest.TestCase):
    def test_intel_macos_is_rejected_before_download(self):
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            fake_bin = root / "bin"
            fake_bin.mkdir()
            uname = fake_bin / "uname"
            uname.write_text(
                '#!/bin/sh\ncase "$1" in -s) echo Darwin;; -m) echo x86_64;; esac\n'
            )
            uname.chmod(0o755)
            sysctl = fake_bin / "sysctl"
            sysctl.write_text("#!/bin/sh\necho 0\n")
            sysctl.chmod(0o755)

            result = subprocess.run(
                ["sh", str(ROOT / "packaging" / "install.sh")],
                capture_output=True,
                text=True,
                env=os.environ | {"HOME": str(root), "PATH": f"{fake_bin}:/usr/bin:/bin"},
            )

            self.assertEqual(result.returncode, 1)
            self.assertIn("Intel Macs need a source build", result.stderr)


if __name__ == "__main__":
    unittest.main()
