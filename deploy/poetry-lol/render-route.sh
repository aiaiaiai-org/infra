#!/usr/bin/env bash
# © 2026 aiaiaiai · aiaiaiai.org
# SPDX-License-Identifier: MPL-2.0
# Render only the Poetry-owned ingress block; never mutate the live config.
set -Eeuo pipefail
mode="${1:-}"
source_file="${2:-}"
snippet="${3:-}"
case "$mode" in validate|activate|rollback) ;; *) exit 2 ;; esac
test -s "$source_file"
test -s "$snippet"
begin='# BEGIN poetry.lol managed route'
end='# END poetry.lol managed route'
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
# Split the existing block, checking marker cardinality and ordering.
if ! awk -v begin="$begin" -v end="$end" -v base="$work/base" -v owned="$work/owned" '
  $0 == begin { if (inside || seen++) exit 1; inside=1; next }
  $0 == end { if (!inside) exit 1; inside=0; next }
  inside { print > owned; next }
  { print > base }
  END { if (inside) exit 1 }
' "$source_file"; then
  echo 'Malformed Poetry route markers; refusing to change ingress.' >&2
  exit 1
fi
touch "$work/base"
# A marked block must belong to this workload; do not remove foreign site blocks.
if grep -Fxq "$begin" "$source_file"; then
  test -s "$work/owned" || { echo 'Empty Poetry route block.' >&2; exit 1; }
  expected_openings=$'(poetry_reader) {\npoetry.lol {\n*.poetry.lol {'
  openings="$(grep -E '^[^[:space:]#}].*\{$' "$work/owned" || true)"
  test "$openings" = "$expected_openings" || { echo 'Unexpected site in Poetry block.' >&2; exit 1; }
  test "$(awk '$1 == "reverse_proxy" {print $2}' "$work/owned")" = poetry-lol:1927 ||
    { echo 'Unexpected upstream in Poetry block.' >&2; exit 1; }
fi
# Reject any unowned apex, publisher or wildcard block rather than hijacking it.
if grep -Eiq '(^|[[:space:],/])([[:alnum:]_*-]+\.)?poetry\.lol([[:space:],:{]|$)' "$work/base"; then
  echo 'An unmanaged poetry.lol route already exists; inspect it manually.' >&2
  exit 1
fi
if [[ "$mode" != rollback ]]; then
  { printf '%s\n' "$begin"; cat "$snippet"; printf '%s\n' "$end"; } >"$work/replacement"
else
  : >"$work/replacement"
fi
if grep -Fxq "$begin" "$source_file"; then
  # Replace in place, leaving all other sites in their original order.
  awk -v begin="$begin" -v end="$end" -v replacement="$work/replacement" '
    $0 == begin { while ((getline line < replacement) > 0) print line; close(replacement); inside=1; next }
    $0 == end { inside=0; next }
    !inside { print }
  ' "$source_file"
elif [[ "$mode" == rollback ]]; then
  cat "$source_file"
else
  cat "$source_file"
  printf '\n'
  cat "$work/replacement"
fi
