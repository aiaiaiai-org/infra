#!/usr/bin/env bash
# © 2026 aiaiaiai · aiaiaiai.org
# SPDX-License-Identifier: MPL-2.0
# Manage only the reviewed Poetry apex and wildcard on the existing edge-dev-1 ingress.
set -Eeuo pipefail
umask 077
operation="${1:-}"
case "$operation" in validate|activate|rollback) ;; *) exit 2 ;; esac
test "$(hostname)" = edge-dev-1
test "$(id -un)" = deploy
root="$HOME/.local/share/aiaiaiai-infra"
live="$root/nilx-public-edge/Caddyfile"
snippet="$(dirname "$(realpath "$0")")/poetry.Caddyfile"
managed=nilx-public-edge-managed
test -s "$live" && test ! -L "$live" && test -s "$snippet"
test "$(docker inspect -f '{{.State.Running}}' "$managed")" = true
test "$(docker inspect -f '{{range .Mounts}}{{if eq .Destination "/etc/caddy/Caddyfile"}}{{.Source}}{{end}}{{end}}' "$managed")" = "$(realpath "$live")"
test "$(docker inspect -f '{{if index .NetworkSettings.Networks "nilx-candidate"}}yes{{end}}' "$managed")" = yes

state="$root/poetry-route"
mkdir -p "$state"
exec 9>"$state/route.lock"
flock -n 9
work="$(mktemp -d "$state/stage.XXXXXX")"
trap 'rm -rf "$work"' EXIT
original="$work/original.Caddyfile"
candidate="$work/candidate.Caddyfile"
cp "$live" "$original"

bash "$(dirname "$snippet")/render-route.sh" "$operation" "$original" "$snippet" >"$candidate"
existing=0
if grep -Fxq '# BEGIN poetry.lol managed route' "$original"; then existing=1; fi
check_dns() {
  local host addresses
  for host in poetry.lol www.poetry.lol ks.poetry.lol kyiv_syntax.poetry.lol kyiv-syntax.poetry.lol kyiv-synantax.poetry.lol poetry-wildcard-probe.poetry.lol; do
    addresses="$(getent ahostsv4 "$host" | awk '{print $1}' | sort -u)" ||
      { echo "DNS resolution failed for $host" >&2; return 1; }
    if [[ "$addresses" != 158.220.74.54 ]]; then
      echo "$host must resolve only to edge-dev-1 (DNS only)." >&2
      return 1
    fi
  done
}
# The provider and credential are required only to enable or update the wildcard.
if [[ "$operation" != rollback ]]; then
  check_dns
  if ! docker exec "$managed" caddy list-modules | grep -Fx 'dns.providers.cloudflare' >/dev/null; then
    echo 'Managed ingress requires the Cloudflare-enabled Caddy image before wildcard routing.' >&2
    exit 1
  fi
  if ! docker exec "$managed" sh -ec 'test -n "${POETRY_CF_API_TOKEN:-}"'; then
    echo 'Managed ingress requires a securely provisioned POETRY_CF_API_TOKEN for the poetry.lol DNS zone.' >&2
    exit 1
  fi
fi
docker exec -i "$managed" caddy validate --config /dev/stdin --adapter caddyfile < "$candidate"

check_public() {
  local host="$1" path="$2"
  curl --fail --silent --show-error --connect-timeout 4 --max-time 12 \
    --resolve "$host:443:127.0.0.1" "https://$host$path" >/dev/null
}
check_200() {
  local host="$1" path="$2"
  test "$(curl --silent --show-error --connect-timeout 4 --max-time 12 \
    --resolve "$host:443:127.0.0.1" --output /dev/null --write-out '%{http_code}' "https://$host$path")" = 200
}
check_redirect() {
  local host="$1" target="$2"
  local path="/?ref=alias-probe"
  test "$(curl --silent --show-error --connect-timeout 4 --max-time 12 \
    --resolve "$host:443:127.0.0.1" --output /dev/null \
    --write-out '%{http_code} %{redirect_url}' "https://$host$path")" = "308 https://$target$path"
}
check_catalog() {
  # A first activation requires the apex fallback. A later reactivation may
  # preserve an already promoted publisher's verified canonical redirect.
  local path=/publishers/kyiv-syntax
  if check_200 poetry.lol "$path"; then return 0; fi
  [[ "$existing" == 1 ]] &&
    test "$(curl --silent --show-error --connect-timeout 4 --max-time 12 \
      --resolve 'poetry.lol:443:127.0.0.1' --output /dev/null \
      --write-out '%{http_code} %{redirect_url}' "https://poetry.lol$path")" = '308 https://ks.poetry.lol/'
}
check_unknown_publisher() {
  local host=poetry-wildcard-probe.poetry.lol
  test "$(curl --silent --show-error --connect-timeout 4 --max-time 12 \
    --resolve "$host:443:127.0.0.1" --output /dev/null --write-out '%{http_code}' "https://$host/")" = 404
}
check_public nilx.one /
# Snapshot other reachable literal sites; do not let a Poetry change break them.
neighbours=()
while read -r host; do
  [[ "$host" == poetry.lol || "$host" == *.poetry.lol ]] && continue
  if check_public "$host" /; then neighbours+=("$host"); fi
done < <(grep -E '^[a-z0-9][a-z0-9.-]*[a-z0-9](, *[a-z0-9][a-z0-9.-]*[a-z0-9])* \{$' "$original" |
    sed 's/ {$//' | tr ',' '\n' | tr -d ' ' | sort -u)
check_neighbours() {
  local host
  for host in "${neighbours[@]}"; do check_public "$host" / || return 1; done
  check_public nilx.one /
}
if [[ "$operation" == validate ]]; then
  echo 'Candidate validated; live config unchanged.'
  exit 0
fi

if [[ "$operation" == rollback ]]; then
  if [[ "$existing" == 0 ]]; then
    echo 'No managed Poetry route to roll back.'
    exit 0
  fi
else
  # Recheck the running workload before requesting certificates.
  docker exec "$managed" wget -q -T 8 -O /dev/null http://poetry-lol:1927/healthz
fi
cmp -s "$live" "$original" || { echo 'Live config changed during validation; retry.' >&2; exit 1; }
backup="$(mktemp "$state/ingress.before-change.XXXXXX.Caddyfile")"
cp -p "$original" "$backup"
restore() {
  if cmp -s "$live" "$candidate"; then
    cat "$backup" > "$live"
    docker exec "$managed" caddy reload --config /etc/caddy/Caddyfile
  else
    echo "Concurrent ingress change; backup retained at $backup. Inspect manually." >&2
    return 1
  fi
}

# Restore on a failed reload, health check, or interruption after the write.
pending=0
finish() {
  local code=$?
  trap - EXIT
  if [[ "$pending" == 1 ]]; then
    restore || code=1
  fi
  rm -rf "$work"
  exit "$code"
}
trap finish EXIT
trap 'exit 130' INT TERM
if ! cmp -s "$original" "$candidate"; then
  pending=1
  cat "$candidate" > "$live"
  docker exec "$managed" caddy reload --config /etc/caddy/Caddyfile
fi
check_neighbours
if [[ "$operation" == rollback ]]; then
  pending=0
  echo "Poetry managed route removed; backup: $backup"
  exit 0
fi
for _ in $(seq 1 60); do
  if check_200 poetry.lol /healthz && check_200 poetry.lol /eksandr/poems/1703 &&
     check_200 poetry.lol /style.css && check_200 ks.poetry.lol / &&
     check_200 ks.poetry.lol /style.css &&
     check_redirect www.poetry.lol poetry.lol &&
     check_redirect kyiv_syntax.poetry.lol ks.poetry.lol &&
     check_redirect kyiv-syntax.poetry.lol ks.poetry.lol &&
     check_redirect kyiv-synantax.poetry.lol ks.poetry.lol &&
     check_unknown_publisher && check_neighbours && check_catalog; then
    pending=0
    echo "Poetry routes healthy; backup: $backup"
    exit 0
  fi
  sleep 5
done
echo 'Poetry route did not pass HTTPS checks; restoring original config.' >&2
exit 1
