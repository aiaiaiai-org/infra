#!/usr/bin/env bash
# © 2026 aiaiaiai · aiaiaiai.org
# SPDX-License-Identifier: MPL-2.0
#
# Runs the REAL deploy/nilx-public-edge/upgrade.sh against a stubbed edge-dev-1. A container is a
# file holding its image; "$stub/running" names the running one.
set -Eeuo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
fail() { echo "FAIL: $*" >&2; exit 1; }
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
export stub="$tmp/stub" HOME="$tmp/home"
bin="$tmp/bin"
live="$HOME/.local/share/aiaiaiai-infra/nilx-public-edge/Caddyfile"
export live
mkdir -p "$stub" "$bin" "$(dirname "$live")" "$tmp/stage/build"
cp "$root/deploy/nilx-public-edge/upgrade.sh" "$tmp/stage/"
cp "$root/deploy/edge/Dockerfile" "$tmp/stage/build/"
sha=0123456789012345678901234567890123456789

printf '#!/usr/bin/env bash\necho edge-dev-1\n' >"$bin/hostname"
printf '#!/usr/bin/env bash\necho deploy\n' >"$bin/id"
printf '#!/usr/bin/env bash\nexit 0\n' >"$bin/sleep"
printf '#!/usr/bin/env bash\nexit 0\n' >"$bin/flock"
cat >"$bin/curl" <<'SH'
#!/usr/bin/env bash
image="$(cat "$stub/c/$(cat "$stub/running")" 2>/dev/null)"
if [[ -z "$image" ]]; then exit 7; fi
if [[ -e "$stub/partial" && "$image" == aiaiaiai-edge-caddy:* ]]; then printf 200; exit 18; fi
if [[ -e "$stub/new-image-is-broken" && "$image" == aiaiaiai-edge-caddy:* ]]; then echo -n 000; else echo -n 200; fi
SH
cat >"$bin/docker" <<'SH'
#!/usr/bin/env bash
case "$1" in
  inspect)
    if [[ "$2" != -f ]]; then [[ -e "$stub/c/$2" ]]; exit; fi
    [[ -e "$stub/c/$4" ]] || exit 1
    case "$3" in
      *State.Running*) if [[ -s "$stub/running" ]]; then echo true; else echo false; fi ;;
      '{{range .Mounts}}{{println .Destination}}{{end}}') printf '/etc/caddy/Caddyfile\n/data\n/config\n' ;;
      *'/etc/caddy/Caddyfile'*) realpath "$live" ;;
      *'"/data"'*) echo caddy-data ;;
      *'"/config"'*) echo caddy-config ;;
      *Networks*) echo nilx-candidate ;;
      *HostIp*) printf '80/tcp %s:80\n443/tcp :443\n' "${bind_ip:-}" ;;
      *PortBindings*) printf '80/tcp\n443/tcp\n' ;;
      '{{.Image}}') cat "$stub/c/$4" ;;
    esac ;;
  build) : ;;
  run)
    if [[ "$*" == *list-modules* ]]; then echo dns.providers.cloudflare; exit 0; fi
    # A stock image cannot load a live file that uses the DNS module.
    [[ "$*" != *'stock caddy validate'* ]] || ! grep -q 'dns cloudflare' "$live" ;;
  create) echo "${@: -1}" >"$stub/c/$3" ;;
  stop) rm -f "$stub/running"; touch "$stub/running" ;;
  start) [[ -e "$stub/c/$2" ]] && echo "$2" >"$stub/running" ;;
  rename) [[ -e "$stub/c/$2" && ! -e "$stub/c/$3" ]] && mv "$stub/c/$2" "$stub/c/$3" ;;
  rm) rm -f "$stub/c/${@: -1}" ;;
  *) exit 1 ;;
esac
SH
chmod +x "$bin"/*
export PATH="$bin:$PATH"

reset() {
  rm -rf "$stub" "$tmp/stage/listener.env"
  mkdir -p "$stub/c"
  echo stock >"$stub/c/nilx-public-edge-managed"
  echo nilx-public-edge-managed >"$stub/running"
  printf '%s\n' 'one.example {' '    respond ok' '}' >"$live"
}
token() { echo 'CF_API_TOKEN=abcdefghijklmnopqrstuvwxyz0123456789ABCD' >"$tmp/stage/listener.env"; }
run() { bash "$tmp/stage/upgrade.sh" "$1" "$sha" >"$tmp/out" 2>&1; }
running() { cat "$stub/c/$(cat "$stub/running")"; }
containers() { ls "$stub/c" | tr '\n' ' '; }

reset
run validate || { cat "$tmp/out"; fail validate; }
[[ "$(running)" == stock && "$(containers)" == 'nilx-public-edge-managed ' ]] || fail 'validate changed containers'

reset
! run activate || fail 'activated without a token'
[[ "$(running)" == stock && "$(containers)" == 'nilx-public-edge-managed ' ]] || fail 'refusal changed containers'

reset; token
run activate || { cat "$tmp/out"; fail activate; }
[[ "$(running)" == "aiaiaiai-edge-caddy:$sha" ]] || fail 'new image is not running'
[[ "$(cat "$stub/c/nilx-public-edge-previous")" == stock ]] || fail 'previous container not kept'
! run activate || fail 'a second upgrade overwrote the previous container'

run rollback || { cat "$tmp/out"; fail rollback; }
[[ "$(running)" == stock && "$(containers)" == 'nilx-public-edge-managed ' ]] || fail 'rollback did not restore'

reset; token; touch "$stub/new-image-is-broken"
! run activate || fail 'a broken image was accepted'
[[ "$(running)" == stock && "$(containers)" == 'nilx-public-edge-managed ' ]] || { cat "$tmp/out"; fail 'failed activation was not restored'; }

reset; token
run activate || fail activate
echo '# dns cloudflare' >>"$live"
! run rollback || fail 'rolled back to a Caddy that cannot load the live file'
[[ "$(running)" == "aiaiaiai-edge-caddy:$sha" ]] || fail 'refused rollback changed the listener'
reset; token
export bind_ip=127.0.0.1
! run activate || fail 'widened loopback bindings'
unset bind_ip
[[ "$(running)" == stock ]] || fail 'changed listener after binding mismatch'

reset; token; touch "$stub/partial"
! run activate || fail 'accepted a truncated HTTP 200 response'
[[ "$(running)" == stock ]] || fail 'partial response did not trigger restoration'

for outage in stopped unresponsive; do
  reset; token
  run activate || fail activate
  if [[ "$outage" == stopped ]]; then : >"$stub/running"; else touch "$stub/new-image-is-broken"; fi
  run rollback || { cat "$tmp/out"; fail "rollback during $outage outage"; }
  [[ "$(running)" == stock ]] || fail 'outage recovery failed'
done
echo 'Ingress upgrade tests passed.'
