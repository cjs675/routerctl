#!/usr/bin/env bash
# Build the router, refresh the catalog + LiteLLM config, then run the proxy.
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/.." && pwd)"
cd "$root"

echo "==> building router"
zig build -Doptimize=ReleaseSafe

echo "==> refreshing catalog"
python3 tools/build_catalog.py

echo "==> generating litellm config"
python3 litellm/gen_config.py

if [ -f "$root/.env" ]; then
  echo "==> loading .env"
  set -a; . "$root/.env"; set +a
fi

# cd into litellm/ so the `custom_callbacks` module is importable.
cd "$here"
echo "==> starting litellm on ${HOST:-127.0.0.1}:${PORT:-4000}"
exec litellm --config config.yaml --host "${HOST:-127.0.0.1}" --port "${PORT:-4000}"
