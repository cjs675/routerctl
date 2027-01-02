#!/usr/bin/env python3
"""Render a Homebrew formula from checksummed release archives."""

from __future__ import annotations

import hashlib
import sys
from pathlib import Path


def digest(path: Path) -> str:
    hasher = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            hasher.update(block)
    return hasher.hexdigest()


def main() -> int:
    if len(sys.argv) != 3:
        raise SystemExit("usage: render_homebrew.py VERSION RELEASE_DIRECTORY")
    version = sys.argv[1].removeprefix("v")
    release_dir = Path(sys.argv[2])

    def asset(os_name: str, arch: str) -> tuple[str, str]:
        filename = f"routerctl-{os_name}-{arch}.tar.gz"
        path = release_dir / filename
        if not path.is_file():
            raise SystemExit(f"missing release archive: {path}")
        return filename, digest(path)

    macos_file, macos_hash = asset("macos", "aarch64")
    linux_arm_file, linux_arm_hash = asset("linux", "aarch64")
    linux_x86_file, linux_x86_hash = asset("linux", "x86_64")
    macos_block = f"""  on_macos do
    on_arm do
      url \"https://github.com/cjs675/routerctl/releases/download/v{version}/{macos_file}\"
      sha256 \"{macos_hash}\"
    end
  end
"""
    linux_block = f"""  on_linux do
    on_arm do
      url \"https://github.com/cjs675/routerctl/releases/download/v{version}/{linux_arm_file}\"
      sha256 \"{linux_arm_hash}\"
    end
    on_intel do
      url \"https://github.com/cjs675/routerctl/releases/download/v{version}/{linux_x86_file}\"
      sha256 \"{linux_x86_hash}\"
    end
  end
"""

    formula = f"""class Routerctl < Formula
  desc \"Spend-aware model routing control plane and engine\"
  homepage \"https://github.com/cjs675/routerctl\"
  version \"{version}\"
  license \"MIT\"
  depends_on \"python@3.12\"
  depends_on \"uv\"

{macos_block}
{linux_block}
  def install
    libexec.mkpath
    system \"tar\", \"-czf\", libexec/\"routerctl-app.tar.gz\", \"-C\", buildpath, \".\"
    (libexec/\"VERSION\").write(version)
    libexec.install \"packaging/launcher.sh\"
    chmod 0755, libexec/\"launcher.sh\"
    (bin/\"routerctl\").write <<~SH
      #!/bin/sh
      export PATH=\"#{{HOMEBREW_PREFIX}}/opt/python@3.12/bin:$PATH\"
      exec \"#{{libexec}}/launcher.sh\" \"#{{libexec}}\" routerctl \"$@\"
    SH
    (bin/\"router\").write <<~SH
      #!/bin/sh
      exec \"#{{libexec}}/launcher.sh\" \"#{{libexec}}\" router \"$@\"
    SH
    chmod 0755, bin/\"routerctl\", bin/\"router\"
  end

  test do
    assert_match version.to_s, shell_output(\"#{{bin}}/routerctl --version\")
  end
end
"""
    (release_dir / "routerctl.rb").write_text(formula, encoding="utf-8")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
