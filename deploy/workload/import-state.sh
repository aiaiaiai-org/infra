#!/usr/bin/env bash
# © 2026 aiaiaiai · aiaiaiai.org
# Usage: import-state.sh <workload> <volume>   (the opened state archive on stdin)
#
# Gives a workload that never ran on this host the state it had elsewhere: a tar with its
# `runtime.env` and the contents of its volume under `data/` (docs/workload-state-import.md).
# It only ever creates. A host that already has the container, the runtime file or the volume is
# refused, and an import that fails removes what it created, so nothing is half imported.
set -Eeuo pipefail
umask 077

workload="${1:-}"
volume="${2:-}"
[[ "$workload" =~ ^[a-z0-9][a-z0-9-]*$ ]] || { echo 'invalid workload' >&2; exit 2; }
[[ "$volume" =~ ^[a-z0-9][a-z0-9_.-]*$ ]] || { echo 'invalid volume' >&2; exit 2; }

dir="$HOME/.local/share/aiaiaiai-infra/workloads/$workload"
if [[ -e "$dir/runtime.env" || -L "$dir/runtime.env" ]]; then
  echo "$workload already has a runtime file here." >&2
  exit 1
fi
containers="$(docker container ls --all --format '{{.Names}}')"
volumes="$(docker volume ls --format '{{.Name}}')"
if grep -Fxq -- "$workload" <<<"$containers"; then echo "$workload already has a container here." >&2; exit 1; fi
if grep -Fxq -- "$volume" <<<"$volumes"; then echo "The volume $volume already exists here." >&2; exit 1; fi

mkdir -p "$dir"
chmod 700 "$dir"
stage="$(mktemp -d "$dir/.import.XXXXXX")"
created=false
finish() {
  rm -rf "$stage"
  if [[ "$created" == true ]]; then
    docker volume rm "$volume" >/dev/null || echo "Could not remove the unfinished volume $volume." >&2
  fi
}
trap finish EXIT

cat >"$stage/state.tar"
# Plain files and directories only: runtime.env, and data/ with at least one file.
listing="$(tar -tvf "$stage/state.tar")"
if grep -Evq '^[-d]' <<<"$listing"; then echo 'The archive holds something other than files.' >&2; exit 1; fi
names="$(tar -tf "$stage/state.tar")"
if grep -Evq '^(runtime\.env|data/.*)$' <<<"$names" || grep -Eq '(^|/)\.\.(/|$)' <<<"$names"; then
  echo 'The archive holds unexpected paths.' >&2
  exit 1
fi
[[ "$(grep -Fxc runtime.env <<<"$names")" == 1 ]] || { echo 'The archive must hold one runtime.env.' >&2; exit 1; }
grep -Eq '^data/.*[^/]$' <<<"$names" || { echo 'The archive holds no data.' >&2; exit 1; }
tar -xOf "$stage/state.tar" runtime.env >"$stage/runtime.env"
test -s "$stage/runtime.env"

created=true
docker volume create "$volume" >/dev/null
# The volume is mounted where the archive has data/, so files and the directory itself keep the
# numeric owner the service runs as.
docker run --rm --interactive --network none --volume "$volume:/state/data" alpine:3.22 \
  tar -C /state -xf - data <"$stage/state.tar"
mv -n "$stage/runtime.env" "$dir/runtime.env"
test ! -e "$stage/runtime.env"
created=false
echo "$workload: state imported into the volume $volume; $(grep -Ec '^data/.*[^/]$' <<<"$names") data file(s)."
