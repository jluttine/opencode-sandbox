#!/usr/bin/env bash
# Build shell.nix and pass the arguments to its sandbox command. Usage:
# run-in-sandbox.sh --foreground bash -c '...'
set -euo pipefail

cd "$(git rev-parse --show-toplevel)"
out="$(nix-build shell.nix --no-out-link)"
script=""
while read -r p; do
  if [ -x "$p/bin/sandbox" ]; then
    script="$p"
  fi
done < <(nix-store -q --references "$out")
if [ -z "$script" ]; then
  echo "run-in-sandbox: no sandbox script found in $out" >&2
  exit 1
fi
exec "$script/bin/sandbox" "$@"
