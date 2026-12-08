#!/usr/bin/env bash
# © 2026 aiaiaiai · aiaiaiai.org
# SPDX-License-Identifier: MPL-2.0
#
# Points nilx.one at the workloads Reconcile deliveries keeps current
# (nilxone-web, -identity, -telegram, -discord) instead of the hand-pinned
# nilxone-web-candidate. Only the nilx.one site block of the live ingress file
# is replaced; every other site in it (aiaiaiai.org, api.aiaiaiai.org, Market,
# the Telegram runtime routes) stays byte for byte. A reload that leaves
# nilx.one unhealthy restores the previous file. The candidate container is
# left running and untouched, so rollback is a reload.
#
#   route-workloads.sh validate|activate|rollback
set -Eeuo pipefail

operation="${1:-}"
case "$operation" in validate | activate | rollback) ;; *) echo 'Expected validate|activate|rollback' >&2; exit 2 ;; esac
test "$(hostname)" = edge-dev-1
test "$(id -un)" = deploy

root="$HOME/.local/share/aiaiaiai-infra"
reviewed="$root/nilx-workload-route/Caddyfile"
candidate="$root/nilx-workload-route/ingress.Caddyfile"
backup="$root/nilx-workload-route/ingress.previous.Caddyfile"
live="$root/nilx-public-edge/Caddyfile"
managed=nilx-public-edge-managed
network=nilx-candidate
test -s "$live"
test ! -L "$live"
test "$(docker inspect -f '{{.State.Running}}' "$managed")" = true
test "$(docker inspect -f '{{range .Mounts}}{{if eq .Destination "/etc/caddy/Caddyfile"}}{{.Source}}{{end}}{{end}}' "$managed")" = "$(realpath "$live")"
test "$(docker inspect -f "{{if index .NetworkSettings.Networks \"$network\"}}yes{{end}}" "$managed")" = yes

# The nilx.one site block of a Caddyfile: its opening line to the first closing brace at column 0.
nilx_block() { awk '$0 == "nilx.one {" { on = 1 } on { print } on && $0 == "}" { exit }' "$1"; }
replace_nilx_block() { awk -v new="$2" '$0 == "nilx.one {" { while ((getline line < new) > 0) print line; skip = 1 } !skip { print } skip && $0 == "}" { skip = 0 }' "$1"; }
without_nilx_block() { awk '$0 == "nilx.one {" { skip = 1 } !skip { print } skip && $0 == "}" { skip = 0 }' "$1"; }

https() {
  curl --silent --show-error --connect-timeout 5 --max-time 20 \
    --resolve nilx.one:443:127.0.0.1 "$@"
}

# What people reach through the ingress: the client, its versioned script, the
# Mini App and Activity, Identity answering JSON (a product route included, so
# never the SPA's HTML), and the basemap's byte ranges.
public_routes_ok() {
  local html asset
  html="$(https --fail https://nilx.one/)" || return 1
  grep -Eiq '<(html|!doctype html)' <<<"$html" || return 1
  asset="$(sed -nE 's/.*src="(\/assets\/[A-Za-z0-9._/-]+\.js)".*/\1/p' <<<"$html" | sed -n '1p')"
  [[ "$asset" =~ ^/assets/[A-Za-z0-9._/-]+\.js$ ]] || return 1
  [[ "$(https --fail --output /dev/null --write-out '%{content_type}' "https://nilx.one$asset")" =~ ^(application|text)/javascript ]] || return 1
  https --fail --output /dev/null https://nilx.one/telegram/ || return 1
  https --fail --output /dev/null https://nilx.one/discord/ || return 1
  https --fail https://nilx.one/api/v1/auth/aiaiaiai/config | grep -q '"enabled"' || return 1
  # The login host refuses an unsigned Gateway call with 401 JSON; Identity has no such route (404).
  [[ "$(https --output /dev/null --write-out '%{http_code} %{content_type}' https://nilx.one/api/v1/telegram/gateway/health)" =~ ^401\ application/json ]] || return 1
  [[ "$(https --output /dev/null --write-out '%{http_code} %{content_type}' https://nilx.one/api/v1/session/activation)" =~ ^401\ application/json ]] || return 1
  [[ "$(https --output /dev/null --write-out '%{http_code}' --header 'Range: bytes=0-7' https://nilx.one/map/0.1.0/basemap.pmtiles)" == 206 ]] || return 1
}

healthy_nilx() { https --fail --output /dev/null https://nilx.one/; }

restore_from() {
  cat "$1" >"$live"
  docker exec "$managed" caddy reload --config /etc/caddy/Caddyfile || true
}

if [[ "$operation" == rollback ]]; then
  test -s "$backup" || { echo 'No previous ingress file to restore' >&2; exit 1; }
  cp -p "$live" "$live.nilx-workload-current.$$"
  cat "$backup" >"$live"
  if ! docker exec "$managed" caddy reload --config /etc/caddy/Caddyfile || ! healthy_nilx; then
    restore_from "$live.nilx-workload-current.$$"
    rm -f "$live.nilx-workload-current.$$"
    echo 'Rollback failed; restored the config that was active' >&2
    exit 1
  fi
  rm -f "$live.nilx-workload-current.$$" "$backup"
  echo 'nilx.one routes to nilxone-web-candidate again.'
  exit 0
fi

# Every upstream is running on the ingress network and answers its health
# route from inside the ingress, before any route points at it.
for workload in nilxone-web nilxone-identity nilxone-telegram nilxone-discord; do
  test "$(docker inspect -f '{{.State.Running}}' "$workload" 2>/dev/null)" = true || {
    echo "$workload is not running; deliver it before the route" >&2
    exit 1
  }
  test "$(docker inspect -f "{{if index .NetworkSettings.Networks \"$network\"}}yes{{end}}" "$workload")" = yes || {
    echo "$workload is not on $network" >&2
    exit 1
  }
  docker exec "$managed" wget -q -T 5 -O /dev/null "http://$workload:1927/health" || {
    echo "$workload does not answer /health from the ingress" >&2
    exit 1
  }
done
docker exec "$managed" wget -q -T 5 -O - http://nilxone-identity:1927/api/v1/auth/aiaiaiai/config | grep -q '"enabled"'
# Telegram sign-in stays on the login host the Telegram runtime delivers.
test "$(docker inspect -f '{{.State.Running}}' nilxone-telegram-login-host 2>/dev/null)" = true || {
  echo 'nilxone-telegram-login-host is not running; deliver the Telegram runtime before the route' >&2
  exit 1
}
test "$(docker inspect -f "{{if index .NetworkSettings.Networks \"$network\"}}yes{{end}}" nilxone-telegram-login-host)" = yes || {
  echo "nilxone-telegram-login-host is not on $network" >&2
  exit 1
}
# BusyBox wget can exit nonzero on a 206; the status line is the proof.
map="$(docker exec "$managed" wget -S --spider -T 5 --header 'Range: bytes=0-7' \
  http://nilxone-web:1927/map/0.1.0/basemap.pmtiles 2>&1)" || true
grep -Eq '^[[:space:]]*HTTP/[0-9.]+ 206([[:space:]]|$)' <<<"$map" || {
  echo 'nilxone-web does not serve the basemap byte range (expected 206)' >&2
  printf '%s\n' "$map" >&2
  exit 1
}

test -s "$reviewed"
[[ "$(grep -Fxc 'nilx.one {' "$live")" == 1 ]] || { echo 'the live config must hold exactly one nilx.one block' >&2; exit 1; }
new_block="$root/nilx-workload-route/nilx.block"
nilx_block "$reviewed" >"$new_block"
[[ "$(head -n1 "$new_block")" == 'nilx.one {' && "$(tail -n1 "$new_block")" == '}' ]]
replace_nilx_block "$live" "$new_block" >"$candidate"
# Outside the nilx.one block nothing may differ.
cmp -s <(without_nilx_block "$live") <(without_nilx_block "$candidate")
image="$(docker inspect -f '{{.Config.Image}}' "$managed")"
docker run --rm --network "$network" \
  --volume "$candidate:/etc/caddy/Caddyfile:ro" "$image" \
  caddy validate --config /etc/caddy/Caddyfile >/dev/null

if [[ "$operation" == validate ]]; then
  healthy_nilx
  echo 'Every workload answers from the ingress and the new nilx.one block validates; no public config changed.'
  exit 0
fi

if cmp -s "$live" "$candidate"; then
  public_routes_ok || { echo 'Route already active, but a public route fails' >&2; exit 1; }
  echo 'Route already active; unchanged.'
  exit 0
fi
test ! -e "$backup" || { echo 'A previous ingress backup exists; roll back or remove it after review' >&2; exit 1; }

umask 077
cp -p "$live" "$backup"
# Overwrite the existing inode: the running container bind-mounts this file.
cat "$candidate" >"$live"
if ! docker exec "$managed" caddy reload --config /etc/caddy/Caddyfile; then
  restore_from "$backup"
  rm -f "$backup"
  echo 'Reload refused; restored the previous ingress file' >&2
  exit 1
fi
for _ in $(seq 1 15); do
  if public_routes_ok; then
    echo 'nilx.one routes to the delivered workloads; every public route answers.'
    exit 0
  fi
  sleep 2
done
restore_from "$backup"
rm -f "$backup"
echo 'A public route failed after the reload; restored the previous ingress file' >&2
exit 1
