#!/usr/bin/env bash
# © 2026 aiaiaiai · aiaiaiai.org
# Runs deploy/workload/export-state.sh against the local Docker with throwaway names. A database that
# another container keeps writing is copied whole and the writer goes on; only the recovery key opens
# the archive; import-state.sh takes it back as it was; a crashed and a stopped service export too;
# what cannot be copied safely is refused, and says why.
set -Eeuo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
fail() { echo "FAIL: $*" >&2; exit 1; }

tmp="$(mktemp -d)"
id="export-test-$$"
image="$id:ci"
volume="$id-data"
cleanup() {
  docker rm --force "$id-writer" >/dev/null 2>&1 || true
  docker volume rm "$id-data" "$id-restored" >/dev/null 2>&1 || true
  docker image rm "$image" >/dev/null 2>&1 || true
  rm -rf "$tmp"
}
trap cleanup EXIT
docker build --quiet --tag "$image" "$root/deploy/workload/export" >/dev/null

export HOME="$tmp/home"
workloads="$HOME/.local/share/aiaiaiai-infra/workloads"
mkdir -p "$workloads/$id"
printf 'KEY=not-printed\n' >"$workloads/$id/runtime.env"
ssh-keygen -q -t ed25519 -N '' -f "$tmp/recovery"
ssh-keygen -q -t ed25519 -N '' -f "$tmp/other"
recipient="$(cut -d' ' -f1,2 "$tmp/recovery.pub")"

container() { docker run --rm --interactive --network none "$@"; }
in_volume() { container --user "$1" --volume "$id-data:/data" --entrypoint sh "$image" -c "$2"; }
# Bounded: a copy that starts again with every write of a busy service would never end.
export_state() {
  timeout 60 bash "$root/deploy/workload/export-state.sh" "$id" "$volume" "$image" "$recipient" \
    >"$tmp/state.age" 2>"$tmp/log"
}
exported() { export_state || { cat "$tmp/log" >&2; fail "$1 was not exported"; }; }
refused() {
  if export_state; then fail "exported although: $1"; fi
  grep -qF "$1" "$tmp/log" || { cat "$tmp/log" >&2; fail "refused for another reason than: $1"; }
  [[ ! -s "$tmp/state.age" ]] || fail "a refused export wrote an archive: $1"
}
open_with() { container --volume "$tmp/$1:/key:ro" --entrypoint age "$image" --decrypt --identity /key <"$tmp/state.age"; }
# The newest transaction, or 0 unless every one up to it is there with both of its rows.
newest='SELECT CASE WHEN max(n) = count(*) AND max(n) = (SELECT max(n) FROM a)
  AND count(*) + 40000 = (SELECT count(*) FROM a) THEN max(n) ELSE 0 END FROM b;'
newest_in() {
  container --user "$service" --volume "$1:/data" --entrypoint sqlite3 "$image" -cmd '.timeout 10000' \
    /data/nested/store.db "$newest"
}
newest_in_copy() {
  open_with recovery | tar -xOf - data/nested/store.db >"$tmp/copy.db"
  container --volume "$tmp/copy.db:/copy.db:ro" --entrypoint sqlite3 "$image" 'file:/copy.db?immutable=1' "$newest"
}

# 40 MB and a writer that hardly pauses: SQLite cannot copy it between two commits.
service=65532:65532
in_volume 0:0 "mkdir /data/nested && chmod 750 /data /data/nested && chown -R $service /data"
in_volume "$service" 'sqlite3 /data/nested/store.db >/dev/null && chmod 640 /data/nested/store.db' <<'SQL'
PRAGMA journal_mode = WAL;
CREATE TABLE a (n INTEGER, pad BLOB);
CREATE TABLE b (n INTEGER);
WITH RECURSIVE c (i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM c WHERE i < 40000)
INSERT INTO a SELECT 0, randomblob(1000) FROM c;
SQL
# Numbers its transactions from <first> on, until it is killed.
start_writer() {
  docker run --detach --name "$id-writer" --network none --user "$service" --volume "$id-data:/data" \
    --entrypoint sh "$image" -c 'i=$1; {
      echo "PRAGMA synchronous = OFF;"
      while :; do
        echo "BEGIN IMMEDIATE; INSERT INTO a (n) VALUES ($i); INSERT INTO b VALUES ($i); COMMIT;"
        i=$((i + 1))
      done
    } | sqlite3 -bail -cmd ".timeout 10000" /data/nested/store.db' - "$1" >/dev/null
  for _ in $(seq 1 20); do
    if (( $(newest_in "$id-data") >= $1 )); then return; fi
    sleep 0.5
  done
  fail 'the writer did not start'
}
export_while_writing() {
  exported "$1"
  copied="$(newest_in_copy)"
  written="$(newest_in "$id-data")"
  (( written > copied && copied > 0 )) || fail "$1: $copied copied, then $written written"
}

start_writer 1
export_while_writing 'a running service'
if grep -q not-printed "$tmp/log" "$tmp/state.age"; then fail 'a secret left the host open'; fi
if open_with other >/dev/null 2>&1; then fail 'another key opened the archive'; fi

open_with recovery >"$tmp/state.tar"
listing="$(tar --numeric-owner -tvf "$tmp/state.tar" | awk '{ print $1, $2, $NF }' | LC_ALL=C sort)"
[[ "$listing" == '-rw------- 65532/65532 runtime.env
-rw-r----- 65532/65532 data/nested/store.db
drwxr-x--- 65532/65532 data/
drwxr-x--- 65532/65532 data/nested/' ]] || fail "the archive holds: $listing"
bash "$root/deploy/workload/import-state.sh" "$id-restored" "$id-restored" <"$tmp/state.tar" >"$tmp/log" 2>&1 ||
  { cat "$tmp/log" >&2; fail 'the import refused the archive'; }
cmp "$workloads/$id/runtime.env" "$workloads/$id-restored/runtime.env"
[[ "$(newest_in "$id-restored")" == "$copied" ]] || fail 'the restored database is not the copied one'

docker kill "$id-writer" >/dev/null
exported 'a crashed service'
copied="$(newest_in_copy)"
# Opening it as the service would folds the journal in and closes the database cleanly.
written="$(newest_in "$id-data")"
(( written == copied && copied > 0 )) || fail "a crashed service: $copied copied of $written written"
before="$(in_volume "$service" 'sha256sum /data/nested/store.db')"
exported 'a stopped service'
[[ "$(newest_in_copy)" == "$written" ]] || fail 'a stopped service lost rows'
[[ "$(in_volume "$service" 'sha256sum /data/nested/store.db')" == "$before" ]] || fail 'the export changed the database'

# SQLite's default: the journal beside the database comes and goes with every transaction.
in_volume "$service" "sqlite3 /data/nested/store.db 'PRAGMA journal_mode = DELETE;'" >/dev/null
docker rm "$id-writer" >/dev/null
start_writer "$((written + 1))"
export_while_writing 'a running service without WAL'
docker kill "$id-writer" >/dev/null
# As the service would when it starts again: takes back the transaction the kill left half done.
newest_in "$id-data" >/dev/null

in_volume "$service" 'echo text >/data/notes'
refused 'a file that is not an SQLite database'
in_volume "$service" 'rm /data/notes && ln -s /etc/passwd /data/link'
refused 'something other than files'
in_volume 0:0 'rm /data/link && chown 0:0 /data/nested/store.db'
refused 'files of another owner'
in_volume 0:0 "chown $service /data/nested/store.db"
in_volume "$service" 'dd if=/dev/zero of=/data/nested/store.db bs=4096 seek=3 count=4 conv=notrunc 2>/dev/null'
refused 'a database is damaged'
in_volume "$service" 'rm /data/nested/*'
refused 'the volume holds no database'
: >"$workloads/$id/runtime.env"
refused 'the runtime file is empty'
rm "$workloads/$id/runtime.env"
refused 'has no runtime file here'
printf 'KEY=not-printed\n' >"$workloads/$id/runtime.env"
volume="$id-missing"
refused 'There is no volume'
if docker volume inspect "$volume" >/dev/null 2>&1; then fail 'a refused export created the volume'; fi

docker rm "$id-writer" >/dev/null
[[ -z "$(docker ps --all --quiet --filter "ancestor=$image")" ]] || fail 'the export left a container'
echo 'workload state export: passed'
