#!/bin/sh
# Runs the server as PUID:PGID so files written to /music match Navidrome.
set -eu

PUID="${PUID:-1000}"
PGID="${PGID:-1000}"
DATA_DIR="${DATA_DIR:-/data}"

if [ "$(id -u)" = "0" ]; then
  if ! getent group "$PGID" >/dev/null 2>&1; then
    groupadd --gid "$PGID" companion
  fi
  if ! getent passwd "$PUID" >/dev/null 2>&1; then
    useradd --uid "$PUID" --gid "$PGID" --home-dir "$DATA_DIR" \
      --no-create-home --shell /usr/sbin/nologin companion
  fi
  mkdir -p "$DATA_DIR"
  # Only the data directory is ours; /music belongs to the library owner.
  chown -R "$PUID:$PGID" "$DATA_DIR"
  export HOME="$DATA_DIR"
  exec gosu "$PUID:$PGID" "$@"
fi

exec "$@"
