#!/usr/bin/env python3
"""Render a versioned Arch PKGBUILD using platform archive checksums."""

from __future__ import annotations

import hashlib
import sys
from pathlib import Path


def checksum(path: Path) -> str:
    hasher = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            hasher.update(block)
    return hasher.hexdigest()


def main() -> int:
    if len(sys.argv) != 3:
        raise SystemExit("usage: render_arch_pkgbuild.py VERSION RELEASE_DIRECTORY")
    version = sys.argv[1].removeprefix("v")
    release_dir = Path(sys.argv[2])
    x86 = checksum(release_dir / "routerctl-linux-x86_64.tar.gz")
    arm = checksum(release_dir / "routerctl-linux-aarch64.tar.gz")
    content = f"""pkgname=routerctl
pkgver={version}
pkgrel=1
pkgdesc='Spend-aware model routing control plane and engine'
arch=('x86_64' 'aarch64')
url='https://github.com/cjs675/routerctl'
license=('MIT')
depends=('python')
optdepends=('uv: create a virtual environment and install the LiteLLM proxy')

if [[ "$CARCH" == "aarch64" ]]; then
  _asset='routerctl-linux-aarch64.tar.gz'
  _sha256='{arm}'
else
  _asset='routerctl-linux-x86_64.tar.gz'
  _sha256='{x86}'
fi

source=("routerctl-app.tar.gz::https://github.com/cjs675/routerctl/releases/download/v${{pkgver}}/${{_asset}}")
noextract=('routerctl-app.tar.gz')
sha256sums=("$_sha256")

prepare() {{
  mkdir -p "$srcdir/app"
  tar -xzf "$srcdir/routerctl-app.tar.gz" -C "$srcdir/app"
}}

package() {{
  install -d "$pkgdir/usr/lib/routerctl"
  install -m 0644 "$srcdir/routerctl-app.tar.gz" "$pkgdir/usr/lib/routerctl/routerctl-app.tar.gz"
  printf '%s\\n' "$pkgver" > "$pkgdir/usr/lib/routerctl/VERSION"
  install -m 0755 "$srcdir/app/packaging/launcher.sh" "$pkgdir/usr/lib/routerctl/launcher.sh"
  install -D -m 0755 "$srcdir/app/packaging/linux/routerctl" "$pkgdir/usr/bin/routerctl"
  install -D -m 0755 "$srcdir/app/packaging/linux/router" "$pkgdir/usr/bin/router"
}}
"""
    (release_dir / "PKGBUILD").write_text(content, encoding="utf-8")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
