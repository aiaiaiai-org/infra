#!/usr/bin/env bash
# © 2026 aiaiaiai · aiaiaiai.org
# Usage: export-state.sh <workload> <volume> <image> <recipient>   (the sealed archive on stdout)
#
# Copies the state that exists only on this host, a workload's `runtime.env` and its volume, while the
# workload runs. Opened, the archive is the one import-state.sh takes (docs/workload-state-import.md).
# The open copy exists only in the memory of a container without a network, and nothing stays behind.
set -Eeuo pipefail

workload="${1:-}"
volume="${2:-}"
image="${3:-}"
recipient="${4:-}"
[[ "$workload" =~ ^[a-z0-9][a-z0-9-]*$ ]] || { echo 'invalid workload' >&2; exit 2; }
[[ "$volume" =~ ^[a-z0-9][a-z0-9_.-]*$ ]] || { echo 'invalid volume' >&2; exit 2; }
[[ "$image" =~ ^[a-z0-9][a-z0-9-]*:[a-z0-9-]+$ ]] || { echo 'invalid image' >&2; exit 2; }
[[ "$recipient" =~ ^ssh-ed25519\ [A-Za-z0-9+/]{68}$ ]] || { echo 'invalid recipient' >&2; exit 2; }

runtime="$HOME/.local/share/aiaiaiai-infra/workloads/$workload/runtime.env"
[[ -f "$runtime" && ! -L "$runtime" ]] || { echo "$workload has no runtime file here." >&2; exit 1; }
# Naming a missing volume in `docker run` would create it.
docker volume inspect "$volume" >/dev/null 2>&1 || { echo "There is no volume $volume here." >&2; exit 1; }

owner="$(docker run --rm --network none --volume "$volume:/volume:ro" --entrypoint stat "$image" -c %u:%g /volume)"
# A reader of a live SQLite database takes its locks in the -shm file beside it. So the volume is
# mounted writable, for its own owner; snapshot.sh opens every database read-only.
docker run --rm --interactive --network none --read-only --cap-drop ALL \
  --security-opt no-new-privileges:true --user "$owner" --tmpfs /stage:mode=1777,size=1g \
  --volume "$volume:/volume" "$image" "$recipient" <"$runtime"
