#!/usr/bin/env bash
# © 2026 aiaiaiai · aiaiaiai.org
# Usage: route-site.sh validate|activate <site-file>
#
# Puts one public host's block, rendered from contracts/edges by scripts/render-edge-site.rb,
# into edge-dev-1's managed ingress. Nothing here names a host or a workload: the site file
# carries the host, the upstreams to check from inside the ingress and the public paths to
# probe after the reload (docs/edge-sites.md).
#
# An existing block for the host is replaced only when every upstream it proxies to is one the
# contract routes for that host; any other block stops it. After the reload every host that
# answered before must still answer, and the host's own probes must pass, or the previous
# configuration is restored.
set -Eeuo pipefail

mode="${1:-}"
site_file="${2:-}"
case "$mode" in validate | activate) ;; *) echo 'usage: route-site.sh validate|activate <site-file>' >&2; exit 2 ;; esac
test -s "$site_file"
test "$(hostname)" = edge-dev-1
test "$(id -un)" = deploy

ingress=nilx-public-edge-managed
live="$HOME/.local/share/aiaiaiai-infra/nilx-public-edge/Caddyfile"
test -s "$live"
test ! -L "$live"
test "$(docker inspect -f '{{.State.Running}}' "$ingress")" = true
test "$(docker inspect -f '{{range .Mounts}}{{if eq .Destination "/etc/caddy/Caddyfile"}}{{.Source}}{{end}}{{end}}' "$ingress")" = "$(realpath "$live")"
test "$(docker inspect -f '{{if index .NetworkSettings.Networks "nilx-candidate"}}yes{{end}}' "$ingress")" = yes

name_pattern='^[a-z0-9]([a-z0-9.-]*[a-z0-9])?$'
upstream_pattern='^[a-z0-9]([a-z0-9-]*[a-z0-9])?:[0-9]{1,5}$'
path_pattern='^/[A-Za-z0-9._/-]*$'

domain="$(sed -n 's/^#@ host //p' "$site_file")"
[[ "$(printf '%s\n' "$domain" | wc -l)" == 1 && "$domain" =~ $name_pattern ]] || { echo 'The site file must name one literal host.' >&2; exit 1; }
upstreams=()
upstream_health=()
while read -r upstream health; do
  [[ "$upstream" =~ $upstream_pattern && "$health" =~ $path_pattern ]] || { echo "Bad upstream directive: $upstream $health" >&2; exit 1; }
  upstreams+=("$upstream")
  upstream_health+=("$health")
done < <(sed -n 's/^#@ upstream //p' "$site_file")
probes=()
while read -r path; do
  [[ "$path" =~ $path_pattern ]] || { echo "Bad probe directive: $path" >&2; exit 1; }
  probes+=("$path")
done < <(sed -n 's/^#@ probe //p' "$site_file")
(( ${#upstreams[@]} > 0 && ${#probes[@]} > 0 )) || { echo 'The site file names no upstream or probe.' >&2; exit 1; }

for index in "${!upstreams[@]}"; do
  docker exec "$ingress" wget -q -T 5 -O /dev/null "http://${upstreams[$index]}${upstream_health[$index]}"
done

work_dir="$(mktemp -d)"
changed=false
finish() {
  if [[ "$changed" == true ]]; then
    if cat "$work_dir/original" >"$live" &&
       docker exec "$ingress" caddy reload --config /etc/caddy/Caddyfile; then
      echo 'Restored the previous ingress configuration.' >&2
    else
      echo 'Could not restore the previous ingress configuration.' >&2
    fi
  fi
  rm -rf "$work_dir"
}
trap finish EXIT

cp "$live" "$work_dir/original"
grep -v '^#@ ' "$site_file" >"$work_dir/site"
test "$(head -n 1 "$work_dir/site")" = "$domain {"
test "$(tail -n 1 "$work_dir/site")" = "}"
# Comments and blank lines do not make two blocks different.
normalize() { grep -v -E '^[[:space:]]*(#|$)' "$1" || true; }

if grep -qx "$domain {" "$work_dir/original"; then
  awk -v opening="$domain {" '$0 == opening { inside = 1 } inside { print } inside && $0 == "}" { exit }' \
    "$work_dir/original" >"$work_dir/current"
  if cmp -s <(normalize "$work_dir/current") <(normalize "$work_dir/site"); then
    cp "$work_dir/original" "$work_dir/candidate"
  else
    while read -r target; do
      printf '%s\n' "${upstreams[@]}" | grep -qx -- "$target" ||
        { echo "The existing $domain block proxies to $target, which its contract does not route there." >&2; exit 1; }
    done < <(awk '$1 == "reverse_proxy" { print $2 }' "$work_dir/current")
    awk -v opening="$domain {" '$0 == opening { skip = 1 } !skip { print } skip && $0 == "}" { skip = 0 }' \
      "$work_dir/original" >"$work_dir/candidate"
    cat "$work_dir/site" >>"$work_dir/candidate"
  fi
elif grep -Eq "(^|[[:space:],/])${domain//./[.]}([[:space:],:{]|$)" "$work_dir/original"; then
  echo "$domain is already served by a block this script does not own." >&2
  exit 1
else
  { cat "$work_dir/original"; printf '\n'; cat "$work_dir/site"; } >"$work_dir/candidate"
fi

docker exec -i "$ingress" caddy adapt --validate --config - --adapter caddyfile <"$work_dir/candidate" >/dev/null

answers() {
  local host="$1" path="$2" code
  code="$(curl --silent --output /dev/null --write-out '%{http_code}' --connect-timeout 3 --max-time 5 \
    --resolve "$host:443:127.0.0.1" "https://$host$path" || true)"
  [[ "$code" != 000 ]]
}
healthy() {
  curl --fail --silent --show-error --connect-timeout 3 --max-time 5 \
    --resolve "$1:443:127.0.0.1" "https://$1$2" >/dev/null
}
# The other sites of this ingress that answer now must answer after the reload.
neighbours=()
while read -r host; do
  [[ "$host" == "$domain" ]] && continue
  answers "$host" / && neighbours+=("$host")
done < <(grep -E '^[a-z0-9][a-z0-9.-]*[a-z0-9](, *[a-z0-9][a-z0-9.-]*[a-z0-9])* \{$' "$work_dir/original" |
         sed 's/ {$//' | tr ',' '\n' | tr -d ' ' | sort -u)

if [[ "$mode" == validate ]]; then
  echo "$domain: ingress configuration and ${#upstreams[@]} private upstreams validated; ${#neighbours[@]} other sites answer."
  exit 0
fi

if ! cmp -s "$work_dir/original" "$work_dir/candidate"; then
  cmp -s "$work_dir/original" "$live" || { echo 'The live ingress changed during validation.' >&2; exit 1; }
  changed=true
  cat "$work_dir/candidate" >"$live"
  docker exec "$ingress" caddy reload --config /etc/caddy/Caddyfile
  for host in "${neighbours[@]}"; do
    answers "$host" / || { echo "$host stopped answering after the reload." >&2; exit 1; }
  done
fi

for _ in $(seq 1 20); do
  passed=true
  for path in "${probes[@]}"; do
    healthy "$domain" "$path" || { passed=false; break; }
  done
  if [[ "$passed" == true ]]; then
    changed=false
    echo "$domain answers over HTTPS on edge-dev-1: ${probes[*]}"
    exit 0
  fi
  sleep 2
done
echo "$domain HTTPS health did not pass." >&2
exit 1
