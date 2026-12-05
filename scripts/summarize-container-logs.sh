#!/usr/bin/env bash
# © 2026 aiaiaiai · aiaiaiai.org
#
# Runs on the target server over SSH (stdin), read-only: `bash -s -- HOURS CONTAINER...`.
# For each container it prints its state and counts of a fixed vocabulary of diagnostic tokens.
# It never prints a log line: tokens are extracted with `grep -o`, so payloads, identifiers and
# secrets that a service may log cannot reach the workflow log. The vocabulary names no product.
set -u
hours="${1:?hours}"
shift
[[ "$hours" =~ ^[0-9]{1,3}$ ]] && (( hours >= 1 && hours <= 168 )) || { echo "hours must be 1-168"; exit 2; }
since="${hours}h"
tokens='rate_limited|(HTTP|http)[ _][0-9]{3}|[a-z]+_code_[0-9]{1,8}|reconnecting in [0-9]+ s|timeout|unavailable|not refreshed|failed'

echo "window: last ${since}, read at $(date -u +%FT%TZ)"
for name in "$@"; do
  [[ "$name" =~ ^[a-z0-9][a-z0-9-]*$ ]] || { echo "refused container name"; continue; }
  echo
  echo "## $name"
  if ! info="$(docker inspect --format 'status={{.State.Status}} restarts={{.RestartCount}} started={{.State.StartedAt}}' "$name" 2>/dev/null)"; then
    echo 'container missing'
    continue
  fi
  echo "$info"
  logs="$(docker logs -t --since "$since" "$name" 2>&1)"
  printf 'log lines: %s\n' "$(printf '%s\n' "$logs" | grep -c .)"
  echo '-- tokens (count token)'
  printf '%s\n' "$logs" | grep -oE "$tokens" | sort | uniq -c | sort -rn | head -20
  echo '-- rate-limit lines per UTC hour (count hour)'
  printf '%s\n' "$logs" | grep -E 'rate_limited|HTTP 429|http_429' | cut -c1-13 | sort | uniq -c | tail -24
done
exit 0
