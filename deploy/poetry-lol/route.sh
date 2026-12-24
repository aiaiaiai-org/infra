#!/usr/bin/env bash
# © 2026 aiaiaiai · aiaiaiai.org
# SPDX-License-Identifier: MPL-2.0
# Append only the reviewed poetry apex and wildcard to the existing edge-dev-1 ingress.
set -Eeuo pipefail
umask 077
operation="${1:-}"
case "$operation" in validate|activate) ;; *) exit 2 ;; esac
test "$(hostname)" = edge-dev-1
test "$(id -un)" = deploy
root="$HOME/.local/share/aiaiaiai-infra"
live="$root/nilx-public-edge/Caddyfile"
snippet="$(dirname "$(realpath "$0")")/poetry.Caddyfile"
managed=nilx-public-edge-managed
network=nilx-candidate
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

# Refuse to overwrite a previously configured poetry host, including an alias.
if grep -Eiq '(^|[[:space:],])([[:alnum:]_*-]+\.)?poetry\.lol([[:space:],:{]|$)' "$original"; then
  echo 'A poetry.lol route already exists; inspect it before changing ingress.' >&2
  exit 1
fi
{ cat "$original"; printf '\n'; cat "$snippet"; } >"$candidate"
cmp -s -n "$(stat -c %s "$original")" "$original" "$candidate"
# Use the running ingress binary and environment; do not expose DNS credentials.
if ! docker exec "$managed" caddy list-modules | grep -Fx 'dns.providers.cloudflare' >/dev/null; then
  echo 'Managed ingress requires the Cloudflare-enabled Caddy image before wildcard routing.' >&2
  exit 1
fi
if ! docker exec "$managed" sh -ec 'test -n "${CF_API_TOKEN:-}"'; then
  echo 'Managed ingress requires a securely provisioned CF_API_TOKEN for the poetry.lol DNS zone.' >&2
  exit 1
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
check_unknown_publisher() {
  local host=poetry-wildcard-probe.poetry.lol
  test "$(curl --silent --show-error --connect-timeout 4 --max-time 12 \
    --resolve "$host:443:127.0.0.1" --output /dev/null --write-out '%{http_code}' "https://$host/")" = 404
}
check_public nilx.one /
if [[ "$operation" == validate ]]; then
  echo 'Candidate validated; live config unchanged.'
  exit 0
fi

# DNS-only A records, then the running workload, before requesting certificates.
for host in poetry.lol www.poetry.lol ks.poetry.lol kyiv_syntax.poetry.lol kyiv-syntax.poetry.lol kyiv-synantax.poetry.lol poetry-wildcard-probe.poetry.lol; do
  test "$(getent ahostsv4 "$host" | awk '{print $1}' | sort -u)" = 158.220.74.54
done
docker exec "$managed" wget -q -T 8 -O /dev/null http://poetry-lol:1927/healthz
cmp -s "$live" "$original" || { echo 'Live config changed during validation; retry.' >&2; exit 1; }
backup="$state/ingress.before-activation.$(date -u +%Y%m%dT%H%M%S).Caddyfile"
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
pending=1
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
cat "$candidate" > "$live"
if ! docker exec "$managed" caddy reload --config /etc/caddy/Caddyfile || ! check_public nilx.one /; then
  exit 1
fi
for _ in $(seq 1 60); do
  if check_200 poetry.lol /healthz && check_200 poetry.lol /eksandr/poems/1703 &&
     check_200 poetry.lol /style.css && check_200 ks.poetry.lol / &&
     check_200 ks.poetry.lol /style.css &&
     check_redirect www.poetry.lol poetry.lol &&
     check_redirect kyiv_syntax.poetry.lol ks.poetry.lol &&
     check_redirect kyiv-syntax.poetry.lol ks.poetry.lol &&
     check_redirect kyiv-synantax.poetry.lol ks.poetry.lol &&
     check_unknown_publisher && check_public nilx.one / &&
     check_200 poetry.lol /publishers/kyiv-syntax; then
    pending=0
    echo "Poetry routes healthy; backup: $backup"
    exit 0
  fi
  sleep 5
done
echo 'Poetry route did not pass HTTPS checks; restoring original config.' >&2
exit 1
