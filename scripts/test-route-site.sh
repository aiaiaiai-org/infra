#!/usr/bin/env bash
# © 2026 aiaiaiai · aiaiaiai.org
#
# Runs the REAL deploy/aiaiaiai-edge-dev-1/route-site.sh against a stubbed edge-dev-1 (hostname, id,
# docker, curl, sleep) and a site file rendered from the real contracts: it appends a new host,
# leaves an identical block alone, replaces a block that proxies only to the host's own upstreams,
# refuses any other block, and restores the old configuration when a probe or a neighbour fails.
set -Eeuo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
script="$root/deploy/aiaiaiai-edge-dev-1/route-site.sh"
fail() { echo "FAIL: $*" >&2; exit 1; }

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
stub="$tmp/stub"
bin="$tmp/bin"
mkdir -p "$stub" "$bin" "$tmp/home/.local/share/aiaiaiai-infra/nilx-public-edge"
live="$tmp/home/.local/share/aiaiaiai-infra/nilx-public-edge/Caddyfile"

cat >"$bin/hostname" <<'SH'
#!/usr/bin/env bash
echo edge-dev-1
SH
cat >"$bin/id" <<'SH'
#!/usr/bin/env bash
echo deploy
SH
cat >"$bin/sleep" <<'SH'
#!/usr/bin/env bash
exit 0
SH
cat >"$bin/docker" <<SH
#!/usr/bin/env bash
stub="$stub"
live="$live"
SH
cat >>"$bin/docker" <<'SH'
case "$1" in
  inspect)
    case "$3" in
      *State.Running*) echo true ;;
      *Mounts*) realpath "$live" ;;
      *Networks*) echo yes ;;
    esac ;;
  exec)
    shift
    [[ "$1" == -i ]] && shift
    shift
    case "$1 $2" in
      "wget -q") [[ ! -e "$stub/upstream-down" ]] ;;
      "caddy adapt") cat >/dev/null ;;
      "caddy reload") echo reload >>"$stub/reloads"; touch "$stub/reloaded" ;;
      *) exit 1 ;;
    esac ;;
  *) exit 1 ;;
esac
SH
cat >"$bin/curl" <<SH
#!/usr/bin/env bash
stub="$stub"
SH
cat >>"$bin/curl" <<'SH'
url="${*: -1}"
host="${url#https://}"; path="/${host#*/}"; host="${host%%/*}"
down=false
[[ -e "$stub/down-$host" ]] && down=true
[[ -e "$stub/reloaded" && -e "$stub/down-after-reload-$host" ]] && down=true
unhealthy=false
[[ -e "$stub/reloaded" && -e "$stub/unhealthy-after-reload" ]] && unhealthy=true
fail_flag=false; write_out=false
for arg in "$@"; do
  [[ "$arg" == --fail ]] && fail_flag=true
  [[ "$arg" == --write-out ]] && write_out=true
done
if [[ "$down" == true ]]; then
  [[ "$write_out" == true ]] && printf 000
  exit 7
fi
if [[ "$fail_flag" == true && "$unhealthy" == true ]]; then exit 22; fi
[[ "$write_out" == true ]] && printf 200
exit 0
SH
chmod +x "$bin"/*

site="$tmp/market.site"
ruby "$root/scripts/render-edge-site.rb" aiaiaiai-dev-edge market.nilx.one >"$site"
new_block="$(grep -v '^#@ ' "$site")"

others="$(printf 'nilx.one {\n\treverse_proxy nilxone-web:1927\n}\n\nafter.example.test {\n\trespond "after" 200\n}\n')"
run() { env -i PATH="$bin:/usr/bin:/bin" HOME="$tmp/home" bash "$script" "$@"; }
reset() { rm -f "$stub"/*; printf '%s\n' "$1" >"$live"; }
block_of() { awk -v opening="market.nilx.one {" '$0 == opening { inside = 1 } inside { print } inside && $0 == "}" { exit }' "$live"; }
without_market() { awk -v opening="market.nilx.one {" '$0 == opening { skip = 1 } !skip { print } skip && $0 == "}" { skip = 0 }' "$live" | sed '/^$/d'; }

# A host the ingress does not serve yet is appended; validation alone writes nothing.
reset "$others"
run validate "$site" >/dev/null || fail "validation of a new host failed"
[[ "$(cat "$live")" == "$others" && ! -e "$stub/reloads" ]] || fail "validate changed the ingress"
run activate "$site" >/dev/null || fail "activation of a new host failed"
[[ "$(block_of)" == "$new_block" ]] || fail "the rendered block was not appended"
[[ "$(without_market)" == "$(printf '%s\n' "$others" | sed '/^$/d')" ]] || fail "another site changed"

# The same block, comments aside, is left alone: no write, no reload.
commented="$(printf '%s\n' "$new_block" | sed 's|^    redir |    # A messenger signs in at /bot?provider=<name>.\n    redir |')"
reset "$(printf '%s\n\n%s' "$others" "$commented")"
before="$(cat "$live")"
run activate "$site" >/dev/null || fail "re-activating the live block failed"
[[ "$(cat "$live")" == "$before" && ! -e "$stub/reloads" ]] || fail "an identical block was rewritten"

# The earlier block (Core at the root) proxies only to this host's own upstreams: it is replaced in place.
previous="$(printf 'market.nilx.one {\n    encode zstd gzip\n\n    handle_path /bot/* {\n        reverse_proxy market-bot-production:1927\n    }\n\n    handle {\n        reverse_proxy market-api-production:1927\n    }\n}')"
reset "$(printf '%s\n\n%s\n' "$others" "$previous")"
run activate "$site" >/dev/null || fail "the earlier block was not replaced"
[[ "$(block_of)" == "$new_block" ]] || fail "the earlier block was not replaced by the rendered one"
[[ "$(grep -cx 'market.nilx.one {' "$live")" == 1 ]] || fail "the host has more than one block"
[[ "$(without_market)" == "$(printf '%s\n' "$others" | sed '/^$/d')" ]] || fail "another site changed during replacement"

# A block that proxies anywhere the contract does not route this host is refused untouched.
foreign="${previous/market-api-production:1927/someone-else:1927}"
reset "$(printf '%s\n\n%s\n' "$others" "$foreign")"
before="$(cat "$live")"
if run activate "$site" >/dev/null 2>&1; then fail "a foreign block was replaced"; fi
[[ "$(cat "$live")" == "$before" ]] || fail "a refused activation changed the ingress"

# A host served by a block this script does not own is refused.
reset "$(printf '%s\n\nother.example.test, market.nilx.one {\n\trespond "x" 200\n}\n' "$others")"
before="$(cat "$live")"
if run activate "$site" >/dev/null 2>&1; then fail "a shared site label was taken over"; fi
[[ "$(cat "$live")" == "$before" ]] || fail "a refused shared label changed the ingress"

# An upstream that does not answer stops it before anything is written.
reset "$others"; touch "$stub/upstream-down"
if run activate "$site" >/dev/null 2>&1; then fail "activation went ahead with an upstream down"; fi
[[ "$(cat "$live")" == "$others" ]] || fail "an unhealthy upstream still changed the ingress"

# A failed probe after the reload restores the previous configuration.
reset "$others"; touch "$stub/unhealthy-after-reload"
if run activate "$site" >/dev/null 2>&1; then fail "a failed probe was accepted"; fi
[[ "$(cat "$live")" == "$others" ]] || fail "a failed probe did not restore the previous ingress"
[[ "$(wc -l <"$stub/reloads")" == 2 ]] || fail "the restore did not reload"

# A neighbour that answered before and does not after restores it too.
reset "$others"; touch "$stub/down-after-reload-nilx.one"
if run activate "$site" >/dev/null 2>&1; then fail "a neighbour going down was accepted"; fi
[[ "$(cat "$live")" == "$others" ]] || fail "a neighbour going down did not restore the previous ingress"

echo "ok: route-site.sh appends, keeps, replaces, refuses and restores as its contract says"
