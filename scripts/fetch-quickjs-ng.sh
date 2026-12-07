#!/usr/bin/env bash
set -euo pipefail

TAG="v0.18.0"
COMMIT="d7215b0ad3fc2c562e8317fd9bca058fd4863804"
ARCHIVE_URL="https://github.com/quickjs-ng/quickjs/archive/${COMMIT}.tar.gz"
ARCHIVE_SHA256="a49defe70cbcae9226d9fac025af116e87ebae2440dcff1ca3c80b79e1cdef0b"

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DEST="$ROOT/native/quickjs-ng"
CACHE_DIR="$ROOT/.build/quickjs-ng"
ARCHIVE_PATH="${QUICKJS_NG_ARCHIVE:-$CACHE_DIR/quickjs-${COMMIT}.tar.gz}"
MARKER="$DEST/.quickjs-ng-revision"
EXPECTED_MARKER="${COMMIT} ${ARCHIVE_SHA256}"

REQUIRED_FILES=(
  LICENSE
  dtoa.c
  libregexp.c
  libunicode.c
  quickjs.c
  builtin-array-fromasync.h
  builtin-iterator-zip-keyed.h
  builtin-iterator-zip.h
  cutils.h
  dtoa.h
  libregexp-opcode.h
  libregexp.h
  libunicode-table.h
  libunicode.h
  list.h
  quickjs-atom.h
  quickjs-c-atomics.h
  quickjs-opcode.h
  quickjs.h
)

is_ready() {
  if [[ ! -f "$MARKER" ]] || [[ "$(< "$MARKER")" != "$EXPECTED_MARKER" ]]; then
    return 1
  fi
  local file
  for file in "${REQUIRED_FILES[@]}"; do
    if [[ ! -s "$DEST/$file" ]]; then
      return 1
    fi
  done
  return 0
}

sha256_file() {
  local target="$1"
  if command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$target" | awk '{print $1}'
  elif command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$target" | awk '{print $1}'
  else
    echo "Neither shasum nor sha256sum is available." >&2
    return 1
  fi
}

if is_ready; then
  exit 0
fi

mkdir -p "$DEST"
LOCK_DIR="$DEST/.fetch.lock"
LOCK_HELD=0
EXTRACT_TMP=""
ARCHIVE_TMP=""

cleanup() {
  if [[ -n "$ARCHIVE_TMP" && -f "$ARCHIVE_TMP" ]]; then
    rm -f -- "$ARCHIVE_TMP"
  fi
  if [[ -n "$EXTRACT_TMP" && -d "$EXTRACT_TMP" ]]; then
    rm -rf -- "$EXTRACT_TMP"
  fi
  if [[ "$LOCK_HELD" -eq 1 && -d "$LOCK_DIR" ]]; then
    rmdir "$LOCK_DIR" 2>/dev/null || rm -rf -- "$LOCK_DIR"
  fi
}
trap cleanup EXIT

attempts=0
while ! mkdir "$LOCK_DIR" 2>/dev/null; do
  attempts=$((attempts + 1))
  if [[ "$attempts" -ge 300 ]]; then
    echo "Timed out waiting for QuickJS-ng fetch lock at $LOCK_DIR" >&2
    exit 1
  fi
  sleep 0.2
done
LOCK_HELD=1

if is_ready; then
  exit 0
fi

need_download=0
if [[ -f "$ARCHIVE_PATH" ]]; then
  actual_sha="$(sha256_file "$ARCHIVE_PATH")"
  if [[ "$actual_sha" != "$ARCHIVE_SHA256" ]]; then
    if [[ -n "${QUICKJS_NG_ARCHIVE:-}" ]]; then
      echo "Checksum mismatch for QUICKJS_NG_ARCHIVE=$ARCHIVE_PATH: expected $ARCHIVE_SHA256, got $actual_sha" >&2
      exit 1
    fi
    rm -f -- "$ARCHIVE_PATH"
    need_download=1
  fi
else
  if [[ -n "${QUICKJS_NG_ARCHIVE:-}" ]]; then
    echo "QUICKJS_NG_ARCHIVE does not exist: $ARCHIVE_PATH" >&2
    exit 1
  fi
  need_download=1
fi

if [[ "$need_download" -eq 1 ]]; then
  mkdir -p "$CACHE_DIR"
  ARCHIVE_TMP="$CACHE_DIR/quickjs-${COMMIT}.tar.gz.tmp.$$"
  curl -fsSL --retry 3 --retry-delay 2 "$ARCHIVE_URL" -o "$ARCHIVE_TMP"
  downloaded_sha="$(sha256_file "$ARCHIVE_TMP")"
  if [[ "$downloaded_sha" != "$ARCHIVE_SHA256" ]]; then
    echo "Checksum mismatch for downloaded QuickJS-ng archive: expected $ARCHIVE_SHA256, got $downloaded_sha" >&2
    exit 1
  fi
  mv -f "$ARCHIVE_TMP" "$ARCHIVE_PATH"
  ARCHIVE_TMP=""
fi

verified_sha="$(sha256_file "$ARCHIVE_PATH")"
if [[ "$verified_sha" != "$ARCHIVE_SHA256" ]]; then
  echo "Checksum mismatch for $ARCHIVE_PATH: expected $ARCHIVE_SHA256, got $verified_sha" >&2
  exit 1
fi

EXTRACT_TMP="$(mktemp -d "${TMPDIR:-/tmp}/quickjs-ng.XXXXXX")"
tar -xzf "$ARCHIVE_PATH" -C "$EXTRACT_TMP"
SRC_DIR="$EXTRACT_TMP/quickjs-${COMMIT}"
if [[ ! -d "$SRC_DIR" ]]; then
  echo "Expected extracted directory not found: $SRC_DIR" >&2
  exit 1
fi

for file in "${REQUIRED_FILES[@]}"; do
  if [[ ! -s "$SRC_DIR/$file" ]]; then
    echo "Missing required QuickJS-ng file in archive: $file" >&2
    exit 1
  fi
done

for file in "${REQUIRED_FILES[@]}"; do
  cp -f "$SRC_DIR/$file" "$DEST/$file"
done

marker_tmp="$MARKER.tmp.$$"
printf '%s\n' "$EXPECTED_MARKER" > "$marker_tmp"
mv -f "$marker_tmp" "$MARKER"

echo "Prepared QuickJS-ng $TAG ($COMMIT)"
