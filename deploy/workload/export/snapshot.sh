#!/bin/sh
# © 2026 aiaiaiai · aiaiaiai.org
# Usage: snapshot.sh <age recipient>   (runtime.env on stdin, the sealed archive on stdout)
#
# Runs in the exporter image as the owner of the volume at /volume, with a tmpfs at /stage. It copies
# only what stays whole while the service writes: SQLite databases, through SQLite itself. Anything
# else in the volume stops it, because a torn copy is worse than none. The log is public, so a
# refusal names no file.
set -euo pipefail
umask 077
# Otherwise SQLite puts its temporary files in the current directory: the service's own volume.
export SQLITE_TMPDIR=/stage

fail() {
  echo "export: $1" >&2
  exit 1
}

recipient="${1:?age recipient is required}"
cat >/stage/runtime.env
[ -s /stage/runtime.env ] || fail 'the runtime file is empty'

cd /volume
owner="$(id -u):$(id -g)"
databases=0
# Names only: the service may remove a journal at any moment, and that is no error.
find . -ignore_readdir_race >/stage/names
while IFS= read -r name; do
  # A database's own journals: SQLite reads what they hold into the copy.
  case "$name" in
    *-wal | *-shm | *-journal) if [ -f "${name%-*}" ]; then continue; fi ;;
  esac
  [ ! -L "$name" ] || fail 'the volume holds something other than files'
  [ "$(stat -c %u:%g "$name")" = "$owner" ] || fail 'the volume holds files of another owner'
  if [ -d "$name" ]; then
    mkdir -p "/stage/data/$name"
  else
    [ -f "$name" ] || fail 'the volume holds something other than files'
    [ "$(head -c 15 "$name")" = 'SQLite format 3' ] || fail 'the volume holds a file that is not an SQLite database'
    # The open read transaction keeps one snapshot for the whole copy. Without it every write of the
    # service would start the copy again.
    sqlite3 -readonly -cmd '.timeout 10000' "$name" \
      'BEGIN; SELECT count(*) FROM sqlite_schema;' '.backup /stage/copy' >/dev/null
    [ "$(sqlite3 'file:/stage/copy?immutable=1' 'PRAGMA integrity_check;')" = ok ] || fail 'a database is damaged'
    mv /stage/copy "/stage/data/$name"
    databases=$((databases + 1))
  fi
  chmod "$(stat -c %a "$name")" "/stage/data/$name"
done </stage/names
[ "$databases" -gt 0 ] || fail 'the volume holds no database'

tar -C /stage --numeric-owner -cf - runtime.env data | age --encrypt --recipient "$recipient"
echo "export: the runtime file and $databases checked database(s), sealed to the recovery key" >&2
