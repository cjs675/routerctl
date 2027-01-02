#!/bin/sh
set -eu

if [ "$#" -ne 4 ]; then
    echo "usage: build_deb.sh VERSION ARCH APP_ARCHIVE OUTPUT" >&2
    exit 2
fi

version="$1"
arch="$2"
archive="$3"
output="$4"
root="$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT HUP INT TERM
package="$tmp/package"

mkdir -p "$package/DEBIAN" "$package/usr/lib/routerctl"
cp "$archive" "$package/usr/lib/routerctl/routerctl-app.tar.gz"
printf '%s\n' "$version" > "$package/usr/lib/routerctl/VERSION"
install -m 0755 "$root/packaging/launcher.sh" "$package/usr/lib/routerctl/launcher.sh"
install -m 0755 "$root/packaging/linux/routerctl" "$package/usr/bin/routerctl"
install -m 0755 "$root/packaging/linux/router" "$package/usr/bin/router"
cat > "$package/DEBIAN/control" <<EOF
Package: routerctl
Version: $version
Architecture: $arch
Maintainer: routerctl contributors
Depends: python3 (>= 3.11)
Section: utils
Priority: optional
Description: Spend-aware model routing control plane and engine
 Prebuilt router engine and CLI for macOS/Linux-compatible clients.
EOF

mkdir -p "$(dirname "$output")"
dpkg-deb --build --root-owner-group "$package" "$output"
