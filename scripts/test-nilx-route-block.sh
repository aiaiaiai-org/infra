#!/usr/bin/env bash
# © 2026 aiaiaiai · aiaiaiai.org
#
# Runs the REAL block functions of deploy/nilx-public-edge/route-workloads.sh
# on the shape of the live ingress (the old nilx.one block first, then the
# sites other scripts appended): replacing the nilx.one block with the reviewed
# one must leave every other site byte for byte as it was.
set -Eeuo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
route="$root/deploy/nilx-public-edge/route-workloads.sh"
reviewed="$root/deploy/nilx-public-edge/Caddyfile"
for fn in nilx_block replace_nilx_block without_nilx_block; do
  line="$(grep -E "^$fn\(\) \{.*\}$" "$route")" || { echo "FAIL: $fn is not a one-line function of route-workloads.sh" >&2; exit 1; }
  eval "$line"
done
fail() { echo "FAIL: $*" >&2; exit 1; }

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
new_block="$tmp/new.block"
nilx_block "$reviewed" >"$new_block"
[[ "$(head -n1 "$new_block")" == 'nilx.one {' && "$(tail -n1 "$new_block")" == '}' ]] || fail "the reviewed block is not one whole site block"
for upstream in nilxone-web nilxone-identity nilxone-telegram nilxone-discord; do
  grep -Fq "reverse_proxy $upstream:1927" "$new_block" || fail "the reviewed block does not route $upstream"
done
grep -Fq 'nilxone-web-candidate' "$new_block" && fail "the reviewed block still routes the candidate"
grep -Fq 'handle /api/v1/* {' "$new_block" || fail "Identity is not under /api/v1/"

# The Telegram runtime upgrade owns the login host routes inside this block:
# exactly one matcher line holding every route it needs, proxied to the host.
upgrade="$root/deploy/telegram-runtime/upgrade.sh"
matchers="$(grep -Ec '^[[:space:]]+@telegram_login path ' "$new_block")"
[[ "$matchers" == 1 ]] || fail "the reviewed block needs exactly one @telegram_login matcher"
[[ "$(grep -Ec '^[[:space:]]+reverse_proxy @telegram_login nilxone-telegram-login-host:1927$' "$new_block")" == 1 ]] ||
  fail "the reviewed block does not proxy @telegram_login to the login host"
routes=" $(grep -E '^[[:space:]]+@telegram_login path ' "$new_block" | sed -E 's/^[[:space:]]+@telegram_login path //') "
needed="/api/v1/telegram/login/start /api/v1/telegram/login/confirm /api/v1/telegram/login/callback $(sed -nE 's/^  local added="([^"]+)"$/\1/p' "$upgrade")"
[[ "$(wc -w <<<"$needed")" -gt 3 ]] || fail "could not read the routes upgrade.sh adds"
for path in $needed; do
  [[ "$routes" == *" $path "* ]] || fail "the reviewed block drops the Telegram route $path"
done

# What is live: the adopted interim block, then sites appended by other scripts.
live="$tmp/live"
{
  printf '# © 2026 aiaiaiai · aiaiaiai.org\n\n# Interim apex only: no Identity, Market or wildcard claim.\n'
  printf 'nilx.one {\n    @telegram_login path /api/v1/telegram/login/start /api/v1/telegram/login/confirm /api/v1/telegram/login/callback\n    reverse_proxy @telegram_login nilxone-telegram-login-host:1927\n    encode zstd gzip\n    reverse_proxy nilxone-web-candidate:1927\n}\n\n'
  printf 'aiaiaiai.org, beta.aiaiaiai.org {\n    reverse_proxy aiaiaiai-site-archive:1927 {\n        health_uri /healthz\n    }\n}\n\n'
  cat "$root/deploy/aiaiaiai-edge-dev-1/api.Caddyfile"
  printf '\nafter.example.test {\n\trespond "after" 200\n}\n'
} >"$live"

candidate="$tmp/candidate"
replace_nilx_block "$live" "$new_block" >"$candidate"
[[ "$(nilx_block "$candidate")" == "$(cat "$new_block")" ]] || fail "the block was not replaced by the reviewed one"
cmp -s <(without_nilx_block "$live") <(without_nilx_block "$candidate") || fail "something outside the nilx.one block changed"
grep -Fq 'respond "after" 200' "$candidate" || fail "the site after the blocks was lost"
grep -Fq 'api.aiaiaiai.org {' "$candidate" || fail "the api site was lost"
[[ "$(grep -Fxc 'nilx.one {' "$candidate")" == 1 ]] || fail "the nilx.one block is not unique"

again="$tmp/again"
replace_nilx_block "$candidate" "$new_block" >"$again"
cmp -s "$candidate" "$again" || fail "replacing the reviewed block with itself is not a no-op"

if command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1; then
  docker run --rm -v "$candidate:/etc/caddy/Caddyfile:ro" caddy:2-alpine caddy validate --config /etc/caddy/Caddyfile >/dev/null ||
    fail "the replaced ingress does not validate"
fi
echo "ok: the live nilx.one block is replaced in place and nothing else changes"
