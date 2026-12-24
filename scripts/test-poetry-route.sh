#!/usr/bin/env bash
# © 2026 aiaiaiai · aiaiaiai.org
# SPDX-License-Identifier: MPL-2.0
set -Eeuo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
render="$root/deploy/poetry-lol/render-route.sh"
snippet="$root/deploy/poetry-lol/poetry.Caddyfile"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
printf '%s\n' 'nilx.one {' '    reverse_proxy nilxone-web:1927' '}' >"$work/base"
bash "$render" activate "$work/base" "$snippet" >"$work/first"
bash "$render" validate "$work/first" "$snippet" >"$work/second"
cmp "$work/first" "$work/second"
# A later unrelated route must survive an update and rollback.
printf '%s\n' 'other.example {' '    reverse_proxy other:1927' '}' >>"$work/first"
sed 's/health_interval 30s/health_interval 20s/' "$snippet" >"$work/new"
bash "$render" activate "$work/first" "$work/new" >"$work/updated"
grep -Fq 'health_interval 20s' "$work/updated"
grep -Fq 'reverse_proxy other:1927' "$work/updated"
bash "$render" rollback "$work/updated" "$work/new" >"$work/rolled-back"
if grep -Fq 'poetry.lol' "$work/rolled-back"; then exit 1; fi
grep -Fq 'reverse_proxy nilxone-web:1927' "$work/rolled-back"
grep -Fq 'reverse_proxy other:1927' "$work/rolled-back"
bash "$render" rollback "$work/rolled-back" "$work/new" >"$work/no-op"
cmp "$work/rolled-back" "$work/no-op"
# Unmanaged or malformed blocks must never be replaced/deleted.
cat "$work/base" "$snippet" >"$work/unmanaged"
if bash "$render" activate "$work/unmanaged" "$snippet" >"$work/rejected"; then echo 'Unexpected acceptance of unsafe config' >&2; exit 1; fi
if bash "$render" rollback "$work/unmanaged" "$snippet" >"$work/rejected"; then echo 'Unexpected acceptance of unsafe config' >&2; exit 1; fi
sed '/# END poetry.lol managed route/d' "$work/first" >"$work/malformed"
if bash "$render" activate "$work/malformed" "$snippet" >"$work/rejected"; then echo 'Unexpected acceptance of unsafe config' >&2; exit 1; fi
sed 's/reverse_proxy poetry-lol:1927/reverse_proxy other:1927/' "$work/first" >"$work/foreign"
if bash "$render" rollback "$work/foreign" "$snippet" >"$work/rejected"; then echo 'Unexpected acceptance of unsafe config' >&2; exit 1; fi
echo 'Poetry route management tests passed.'
