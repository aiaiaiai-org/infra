#!/usr/bin/env bash
# © 2026 aiaiaiai · aiaiaiai.org
# SPDX-License-Identifier: MPL-2.0
#
# Replaces the image of edge-dev-1's managed public Caddy with the reviewed build that carries the
# Cloudflare DNS module (deploy/edge/Dockerfile). The container keeps its name, ports, network, TLS
# volumes and live Caddyfile, so the route scripts work unchanged. The replaced container is kept,
# stopped, as nilx-public-edge-previous. Every site that answered before must answer afterwards,
# or the previous container is started again. No host name is named here.
#
#   upgrade.sh validate|activate|rollback <release-sha>
#
# Next to this script: build/Dockerfile, and for activate listener.env with the one line
# CF_API_TOKEN=<token>.
set -Eeuo pipefail
umask 077

operation="${1:-}"
release="${2:-}"
case "$operation" in validate | activate | rollback) ;; *) echo 'Expected validate|activate|rollback' >&2; exit 2 ;; esac
[[ "$release" =~ ^[0-9a-f]{40}$ ]] || { echo 'Expected the reviewed release SHA.' >&2; exit 2; }
test "$(hostname)" = edge-dev-1
test "$(id -un)" = deploy

stage="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$HOME/.local/share/aiaiaiai-infra"
live="$root/nilx-public-edge/Caddyfile"
managed=nilx-public-edge-managed
previous=nilx-public-edge-previous
next=nilx-public-edge-next
network=nilx-candidate
image="aiaiaiai-edge-caddy:$release"
token_file="$stage/listener.env"
# caddy validate provisions the DNS module, which refuses an empty token.
placeholder=CF_API_TOKEN=0000000000000000000000000000000000000000

fail() { echo "::error::$*" >&2; exit 1; }
exists() { docker inspect "$1" >/dev/null 2>&1; }

mkdir -p "$root/nilx-public-edge"
exec 9>"$root/nilx-public-edge/upgrade.lock"
flock -n 9 || fail 'Another ingress upgrade is running.'

test -s "$live" && test ! -L "$live" || fail 'The live Caddyfile is missing.'
running="$(docker inspect -f '{{.State.Running}}' "$managed")"
[[ "$running" == true || "$operation" == rollback ]] || fail 'The managed ingress is not running.'
if exists "$next"; then fail "$next exists; inspect the interrupted upgrade first."; fi

# Refuse a container this script would not recreate faithfully.
mounts="$(docker inspect -f '{{range .Mounts}}{{println .Destination}}{{end}}' "$managed" | sed '/^$/d' | sort | tr '\n' ' ')"
[[ "$mounts" == '/config /data /etc/caddy/Caddyfile ' ]] || fail "Unexpected ingress mounts: $mounts"
test "$(docker inspect -f '{{range .Mounts}}{{if eq .Destination "/etc/caddy/Caddyfile"}}{{.Source}}{{end}}{{end}}' "$managed")" = "$(realpath "$live")" ||
  fail 'The ingress does not mount the live Caddyfile.'
data="$(docker inspect -f '{{range .Mounts}}{{if eq .Destination "/data"}}{{.Name}}{{end}}{{end}}' "$managed")"
config="$(docker inspect -f '{{range .Mounts}}{{if eq .Destination "/config"}}{{.Name}}{{end}}{{end}}' "$managed")"
test -n "$data" && test -n "$config" || fail 'The TLS volumes are not named volumes.'
networks="$(docker inspect -f '{{range $name, $_ := .NetworkSettings.Networks}}{{println $name}}{{end}}' "$managed" | sed '/^$/d' | tr '\n' ' ')"
[[ "$networks" == "$network " ]] || fail "Unexpected ingress networks: $networks"
ports="$(docker inspect -f '{{range $port, $bindings := .HostConfig.PortBindings}}{{range $bindings}}{{printf "%s %s:%s\n" $port .HostIp .HostPort}}{{end}}{{end}}' "$managed" | sed '/^$/d' | sort | tr '\n' ' ')"
[[ "$ports" == '443/tcp :443 80/tcp :80 ' ]] || fail "Unexpected published ports: $ports"

answers() {
  local code
  code="$(curl --silent --output /dev/null --write-out '%{http_code}' --connect-timeout 3 --max-time 8 \
    --resolve "$1:443:127.0.0.1" "https://$1/")" || return 1
  [[ -n "$code" && "$code" != 000 && "$code" != 5* ]]
}
# Every literal site of the live file that answers now must answer after a swap.
hosts=()
sites=()
while read -r host; do
  hosts+=("$host")
  if answers "$host"; then sites+=("$host"); fi
done < <(grep -E '^[a-z0-9][a-z0-9.-]*[a-z0-9](, *[a-z0-9][a-z0-9.-]*[a-z0-9])* \{$' "$live" |
  sed 's/ {$//' | tr ',' '\n' | tr -d ' ' | sort -u)
# A total outage has no healthy baseline. Require the restored listener to
# serve all configured literal hosts before discarding the current container.
if [[ "$operation" == rollback && ${#sites[@]} == 0 ]]; then
  sites=("${hosts[@]}")
fi
(( ${#sites[@]} > 0 )) || fail 'No site of the live ingress answers; fix that before an upgrade.'
all_answer() {
  local host
  for _ in $(seq 1 30); do
    local ok=true
    for host in "${sites[@]}"; do answers "$host" || { ok=false; break; }; done
    if [[ "$ok" == true ]]; then return 0; fi
    sleep 2
  done
  echo "::error::$host does not answer." >&2
  return 1
}

# Validate the live file with an image in a throwaway container.
valid_with() {
  docker run --rm --network "$network" "${@:2}" \
    --volume "$live:/etc/caddy/Caddyfile:ro" "$1" \
    caddy validate --config /etc/caddy/Caddyfile >/dev/null
}

if [[ "$operation" == rollback ]]; then
  exists "$previous" || fail 'There is no previous ingress to restore.'
  old_image="$(docker inspect -f '{{.Image}}' "$previous")"
  valid_with "$old_image" --env "$placeholder" ||
    fail 'The previous Caddy cannot load the live Caddyfile. Remove the routes that need the DNS module first.'
  replacement="$previous"
else
  build="$stage/build"
  test -s "$build/Dockerfile" || fail 'The reviewed Dockerfile is missing.'
  docker build --tag "$image" "$build"
  docker run --rm "$image" caddy list-modules | grep -Fx 'dns.providers.cloudflare' >/dev/null ||
    fail 'The built image lacks the Cloudflare DNS module.'
  if [[ "$operation" == validate ]]; then
    valid_with "$image" --env "$placeholder"
    echo "Built $image; the live Caddyfile validates with it; ${#sites[@]} sites answer. Nothing was replaced."
    exit 0
  fi
  [[ -f "$token_file" && "$(wc -l <"$token_file")" == 1 ]] &&
    grep -Eq '^CF_API_TOKEN=[A-Za-z0-9_-]{20,200}$' "$token_file" || fail 'The listener token file is missing or malformed.'
  if exists "$previous"; then fail "$previous exists; inspect it and remove it before another upgrade."; fi
  valid_with "$image" --env-file "$token_file"
  docker create --name "$next" --restart unless-stopped --network "$network" \
    --security-opt no-new-privileges:true --publish 80:80/tcp --publish 443:443/tcp \
    --env-file "$token_file" \
    --volume "$live:/etc/caddy/Caddyfile:ro" --volume "$data:/data" --volume "$config:/config" \
    "$image" >/dev/null
  replacement="$next"
fi

# The running container is set aside under this name until the replacement is proven.
if [[ "$operation" == rollback ]]; then aside="$next"; else aside="$previous"; fi
swapped=false
restore() {
  local code=$?
  trap - EXIT
  if [[ "$swapped" != true ]]; then exit "$code"; fi
  echo '::error::Upgrade failed; starting the ingress that ran before.' >&2
  if exists "$aside"; then
    # The managed name, if taken, now belongs to the replacement.
    if exists "$managed"; then
      docker stop --time 15 "$managed" >/dev/null 2>&1 || true
      docker rename "$managed" "$replacement" || true
    fi
    docker rename "$aside" "$managed"
  fi
  docker start "$managed" >/dev/null || true
  if [[ "$operation" == activate ]]; then docker rm -f "$next" >/dev/null 2>&1 || true; fi
  all_answer || echo '::error::The restored ingress does not answer; use the server console.' >&2
  exit 1
}
trap restore EXIT
trap 'exit 130' INT TERM HUP

swapped=true
if [[ "$running" == true ]]; then docker stop --time 15 "$managed" >/dev/null; fi
docker rename "$managed" "$aside"
docker rename "$replacement" "$managed"
docker start "$managed" >/dev/null
all_answer
swapped=false

if [[ "$operation" == rollback ]]; then
  docker rm "$next" >/dev/null
  echo "Previous ingress restored; ${#sites[@]} sites answer."
else
  echo "Ingress upgraded to $image; ${#sites[@]} sites answer. $previous is kept for rollback."
fi
