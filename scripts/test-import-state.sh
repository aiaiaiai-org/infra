#!/usr/bin/env bash
# © 2026 aiaiaiai · aiaiaiai.org
# Runs deploy/workload/import-state.sh against the local Docker with throwaway names: it creates the
# volume with the archive's owners and the runtime file, refuses a host that has either, refuses a
# strange archive, and leaves nothing behind when it fails.
set -Eeuo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
fail() { echo "FAIL: $*" >&2; exit 1; }

tmp="$(mktemp -d)"
id="import-test-$$"
volume="$id-data"
trap 'docker volume rm "$volume" >/dev/null 2>&1 || true; rm -rf "$tmp"' EXIT
export HOME="$tmp/home"
dir="$HOME/.local/share/aiaiaiai-infra/workloads/$id"
mkdir -p "$HOME" "$tmp/state/data/nested"
import() { bash "$root/deploy/workload/import-state.sh" "$id" "$volume" <"$1" >"$tmp/output" 2>&1; }
pack() { tar -C "$tmp/state" --numeric-owner --owner=65532 --group=65532 -cf "$1" "${@:2}"; }
nothing_left() {
  [[ ! -e "$dir/runtime.env" ]] || fail "$1 left a runtime file"
  if docker volume inspect "$volume" >/dev/null 2>&1; then fail "$1 left the volume"; fi
  [[ -z "$(find "$HOME" -name '.import.*')" ]] || fail "$1 left its stage"
}

printf 'KEY=not-printed\n' >"$tmp/state/runtime.env"
printf 'rows\n' >"$tmp/state/data/store.db"
printf 'more\n' >"$tmp/state/data/nested/file"
pack "$tmp/good.tar" runtime.env data

pack "$tmp/no-env.tar" data
pack "$tmp/no-data.tar" runtime.env
printf 'x\n' >"$tmp/state/other"
pack "$tmp/other.tar" runtime.env data other
ln -s /etc/passwd "$tmp/state/data/link"
pack "$tmp/link.tar" runtime.env data
rm "$tmp/state/data/link"
head -c 700 "$tmp/good.tar" >"$tmp/cut.tar"
for bad in no-env no-data other link cut; do
  if import "$tmp/$bad.tar"; then fail "$bad was accepted"; fi
  nothing_left "$bad"
done

import "$tmp/good.tar" || { cat "$tmp/output" >&2; fail 'a good archive was refused'; }
if grep -q not-printed "$tmp/output"; then fail 'a secret was printed'; fi
cmp "$tmp/state/runtime.env" "$dir/runtime.env"
[[ "$(stat -c %a "$dir/runtime.env")" == 600 ]] || fail 'the runtime file is not private'
[[ -z "$(find "$HOME" -name '.import.*')" ]] || fail 'the import left its stage'
[[ "$(docker run --rm --volume "$volume:/v:ro" alpine:3.22 cat /v/store.db /v/nested/file)" == $'rows\nmore' ]] || fail 'the data differs'
# The service's user must own the directory too: a database creates files beside itself.
[[ "$(docker run --rm --volume "$volume:/v:ro" alpine:3.22 stat -c %u:%g /v /v/store.db | sort -u)" == 65532:65532 ]] || fail 'the owner was lost'

if import "$tmp/good.tar"; then fail 'a second import was accepted'; fi
grep -q 'already has a runtime file' "$tmp/output" || fail 'refused for another reason'
mv "$dir/runtime.env" "$tmp/kept"
if import "$tmp/good.tar"; then fail 'an existing volume was accepted'; fi
grep -q 'already exists' "$tmp/output" || fail 'refused for another reason'
docker volume inspect "$volume" >/dev/null || fail 'a refused import removed a volume it did not create'
echo 'workload state import: passed'
