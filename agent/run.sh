#!/bin/sh
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
if ! command -v node >/dev/null 2>&1; then
  echo "Node.js 20+ is required (https://nodejs.org/ or 'pkg install nodejs' on Termux)." >&2
  exit 1
fi
exec node "$HERE/index.mjs" "$@"
