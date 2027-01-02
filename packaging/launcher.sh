#!/bin/sh
set -eu

package_root="${1:?package root is required}"
command_name="${2:?command name is required}"
shift 2

case "$command_name" in
    routerctl|router) ;;
    *) echo "unsupported routerctl launcher command: $command_name" >&2; exit 2 ;;
esac
if [ -z "${HOME:-}" ]; then
    echo "HOME must be set to run a package-managed routerctl install" >&2
    exit 1
fi

data_home="${XDG_DATA_HOME:-$HOME/.local/share}"
case "$data_home" in
    /*) ;;
    *) data_home="$HOME/.local/share" ;;
esac
state_root="$data_home/routerctl"
package_version="$(cat "$package_root/VERSION")"
umask 077
mkdir -p "$state_root"
chmod 700 "$state_root"
lock_dir="$state_root/.install-lock"
attempt=0
until mkdir "$lock_dir" 2>/dev/null; do
    attempt=$((attempt + 1))
    if [ "$attempt" -ge 300 ]; then
        echo "timed out waiting for the routerctl install lock" >&2
        exit 1
    fi
    sleep 0.1
done
trap 'rmdir "$lock_dir" 2>/dev/null || true' EXIT HUP INT TERM

state_version=""
if [ -f "$state_root/.package-version" ]; then
    state_version="$(cat "$state_root/.package-version")"
fi

if [ "$state_version" != "$package_version" ] || [ ! -x "$state_root/zig-out/bin/router" ]; then
    cp "$package_root/routerctl-app.tar.gz" "$state_root/routerctl-app.tar.gz"
    tar -xzf "$state_root/routerctl-app.tar.gz" -C "$state_root"
    printf '%s\n' "$package_version" > "$state_root/.package-version.tmp"
    mv "$state_root/.package-version.tmp" "$state_root/.package-version"
fi

rmdir "$lock_dir"
trap - EXIT HUP INT TERM

if [ "$command_name" = "routerctl" ]; then
    exec python3 "$state_root/routerctl" "$@"
fi
cd "$state_root"
exec "$state_root/zig-out/bin/router" "$@"
