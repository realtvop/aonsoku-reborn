#!/usr/bin/env bash
# Builds the unified core QuickJS bundle and copies it into the Swift
# package's resources: the same steps as
# `pnpm --filter @aonsoku/core run build:core`, without needing pnpm.
#
# The Aonsoku and AonsokuMac scheme build pre-actions run this before every
# Xcode build (a failure fails the build), and the Apple scripts call it.
# Node is found through NODE_BINARY, then PATH, then common install
# locations, because Xcode opened from the Dock has no shell PATH.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

find_node() {
  if [[ -n "${NODE_BINARY:-}" ]]; then
    echo "$NODE_BINARY"
    return
  fi
  if command -v node >/dev/null 2>&1; then
    command -v node
    return
  fi
  local candidate
  for candidate in \
    "$HOME/.local/share/fnm/aliases/default/bin/node" \
    "$HOME/Library/Application Support/fnm/aliases/default/bin/node" \
    "$HOME/.volta/bin/node" \
    "$HOME/.local/share/mise/shims/node" \
    "$HOME/.asdf/shims/node" \
    /opt/homebrew/bin/node \
    /usr/local/bin/node; do
    if [[ -x "$candidate" ]]; then
      echo "$candidate"
      return
    fi
  done
  candidate="$(find "$HOME/.nvm/versions/node" -path '*/bin/node' \
    2>/dev/null | sort -V | tail -n 1)"
  if [[ -n "$candidate" ]]; then
    echo "$candidate"
    return
  fi
  return 1
}

if ! node="$(find_node)"; then
  echo "error: Node.js was not found to build the unified core bundle." \
    "Set NODE_BINARY or add node to PATH." >&2
  exit 1
fi

echo "Building the unified core bundle with $node"
cd "$ROOT/packages/core"
"$node" ../core-protocol/scripts/build-bundle.mjs \
  src/quickjs-entry.ts dist/aonsoku-core.bundle.js
"$node" scripts/sync-native-bundle.mjs
