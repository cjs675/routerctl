#!/bin/sh
set -eu

repo="cjs675/routerctl"
version="${ROUTERCTL_VERSION:-latest}"
system="$(uname -s)"
machine="$(uname -m)"
: "${HOME:?HOME must be set to install routerctl}"

case "$system" in
    Linux) os="linux" ;;
    Darwin) os="macos" ;;
    *) echo "routerctl prebuilt installs support Linux and macOS, not $system" >&2; exit 1 ;;
esac

if [ "$system" = "Darwin" ] && [ "$machine" = "x86_64" ]; then
    arm_capable="$(sysctl -n hw.optional.arm64 2>/dev/null || printf '0')"
    if [ "$arm_capable" = "1" ]; then
        machine="arm64"
    fi
fi

case "$machine" in
    x86_64|amd64) arch="x86_64" ;;
    aarch64|arm64) arch="aarch64" ;;
    *) echo "routerctl prebuilt installs do not support architecture $machine" >&2; exit 1 ;;
esac

if [ "$os" = "macos" ] && [ "$arch" = "x86_64" ]; then
    echo "prebuilt routerctl supports Apple Silicon Macs only; Intel Macs need a source build" >&2
    exit 1
fi

command -v curl >/dev/null 2>&1 || { echo "curl is required" >&2; exit 1; }
command -v tar >/dev/null 2>&1 || { echo "tar is required" >&2; exit 1; }
command -v python3 >/dev/null 2>&1 || { echo "Python 3 is required to run routerctl" >&2; exit 1; }
python3 -c 'import sys; sys.exit(0 if sys.version_info >= (3, 11) else 1)' || {
    echo "Python 3.11 or newer is required to run routerctl" >&2
    exit 1
}
if command -v sha256sum >/dev/null 2>&1; then
    checksum_cmd="sha256sum"
elif command -v shasum >/dev/null 2>&1; then
    checksum_cmd="shasum"
else
    echo "sha256sum or shasum is required to verify the download" >&2
    exit 1
fi

if [ "$version" = "latest" ]; then
    release_url="https://github.com/$repo/releases/latest/download"
else
    release_url="https://github.com/$repo/releases/download/${version}"
fi
asset="routerctl-${os}-${arch}.tar.gz"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT HUP INT TERM

curl -fsSL "$release_url/$asset" -o "$tmp/$asset"
curl -fsSL "$release_url/$asset.sha256" -o "$tmp/$asset.sha256"
expected="$(awk '{print $1}' "$tmp/$asset.sha256")"
if [ "$checksum_cmd" = "sha256sum" ]; then
    actual="$(sha256sum "$tmp/$asset" | awk '{print $1}')"
else
    actual="$(shasum -a 256 "$tmp/$asset" | awk '{print $1}')"
fi
if [ -z "$expected" ] || [ "$actual" != "$expected" ]; then
    echo "download checksum did not match" >&2
    exit 1
fi

mkdir "$tmp/app"
tar -xzf "$tmp/$asset" -C "$tmp/app"
data_home="${XDG_DATA_HOME:-$HOME/.local/share}"
case "$data_home" in
    /*) ;;
    *) data_home="$HOME/.local/share" ;;
esac
install_dir="${ROUTERCTL_INSTALL_DIR:-$data_home/routerctl}"
mkdir -p "$install_dir"
cp -R "$tmp/app/." "$install_dir/"

bin_dir="${ROUTER_BIN_DIR:-$HOME/.local/bin}"
original_path="$PATH"
PATH="$bin_dir:$PATH" ROUTER_BIN_DIR="$bin_dir" "$install_dir/routerctl" install
case ":$original_path:" in
    *":$bin_dir:"*) ;;
    *) echo "Add $bin_dir to PATH in your shell profile to run routerctl from anywhere." ;;
esac
echo "routerctl ${version} installed under $install_dir"
echo "Install the proxy dependency with: cd \"$install_dir\" && uv venv .venv && uv pip install --python .venv/bin/python 'litellm[proxy]'"
