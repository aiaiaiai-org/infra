#!/usr/bin/env bash
# © 2026 aiaiaiai · aiaiaiai.org
# Runs on edge-dev-1 from the deploy user's crontab, every two minutes. Moves
# beta/current to the aiaiaiai.org master head as soon as its image is published
# and attested, without any credential: the repository, its attestations and
# the GHCR package are public. Only the master head is followed; the scheduled
# Reconcile workflow still backfills older snapshots and releases.
#
#   watch-beta.sh          one watch tick (cron)
#   watch-beta.sh check    preflight used before the cron entry is installed:
#                          tools, gh flags, and a full anonymous verification
#                          of the snapshot beta/current already serves
set -Eeuo pipefail

mode="${1:-watch}"
case "$mode" in watch|check) ;; *) echo 'Expected watch or check' >&2; exit 2 ;; esac
repo=aiaiaiai-org/aiaiaiai.org
image="ghcr.io/$repo"
api="https://api.github.com/repos/$repo"
base="$HOME/.local/share/aiaiaiai-infra/aiaiaiai-site"
# The pinned gh that the reconcile workflow installs comes first.
PATH="$base/bin:$PATH"
log="$base/watch-beta.log"
# "<sha> <etag>": the head beta/current was last moved to, and its ETag.
state_file="$base/watch-beta.state"
# Epoch second before which no GitHub request is made.
backoff_file="$base/watch-beta.backoff"
# "<sha> <digest>" of a candidate whose attestation already verified.
verified_file="$base/watch-beta.verified"

test "$(hostname)" = edge-dev-1
test "$(id -un)" = deploy
install -d -m 0700 "$base"
if [[ "$mode" == watch ]]; then
  # Keep the log bounded; it records only actions and failures.
  if [[ -f "$log" && $(stat -c %s "$log") -gt 1048576 ]]; then
    tail -c 262144 "$log" > "$log.tmp" && mv -f "$log.tmp" "$log"
  fi
  exec >>"$log" 2>&1
fi
say() { printf '%s %s\n' "$(date -u +%FT%TZ)" "$*"; }
trap 'say "failed at line $LINENO"' ERR

for tool in curl jq gh docker flock timeout; do
  command -v "$tool" >/dev/null || { say "missing $tool"; exit 1; }
done
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

verify() { # sha digest -> verifies the public attestation bundle without a login
  local status
  status="$(github "attestations/$2")" || return 1
  [[ "$status" == 200 ]] || { say "GitHub API answered $status for the attestations of $2"; return 1; }
  jq -ce '.attestations[].bundle' "$work/body" > "$work/bundle.jsonl"
  # The same checks as scripts/reconcile-aiaiaiai-site.sh: this repository, its
  # publish.yml, a push to master, exactly this commit, a GitHub-hosted runner.
  # gh reads the image manifest itself: with the deploy user's Docker or gh
  # credentials it would send them to GHCR, so it gets none.
  env -u GH_TOKEN -u GITHUB_TOKEN DOCKER_CONFIG="$work/docker" GH_CONFIG_DIR="$work/gh" \
    timeout 120 gh attestation verify "oci://$image@$2" \
    --bundle "$work/bundle.jsonl" \
    --repo "$repo" \
    --signer-workflow "$repo/.github/workflows/publish.yml" \
    --source-ref refs/heads/master \
    --source-digest "$1" \
    --deny-self-hosted-runners >/dev/null
}

backoff() { # seconds, reason
  printf '%s\n' "$(( $(date +%s) + $1 ))" > "$backoff_file"
  say "$2; next GitHub request in $1 s"
}

github() { # path, [etag] -> HTTP status; body in $work/body, headers in $work/headers
  local args=(-sS --connect-timeout 10 --max-time 30 -o "$work/body" -D "$work/headers"
    -w '%{http_code}' -H 'Accept: application/vnd.github+json' -H 'X-GitHub-Api-Version: 2022-11-28')
  local status remaining reset now retry
  [[ -z "${2:-}" ]] || args+=(-H "If-None-Match: $2")
  status="$(curl "${args[@]}" "$api/$1")" || { backoff 300 "GitHub API unreachable"; return 1; }
  tr -d '\r' < "$work/headers" > "$work/h"
  remaining="$(sed -n 's/^[Xx]-[Rr]ate[Ll]imit-[Rr]emaining: *//p' "$work/h" | tail -n 1)"
  reset="$(sed -n 's/^[Xx]-[Rr]ate[Ll]imit-[Rr]eset: *//p' "$work/h" | tail -n 1)"
  retry="$(sed -n 's/^[Rr]etry-[Aa]fter: *//p' "$work/h" | tail -n 1)"
  now="$(date +%s)"
  if [[ "$status" == 403 || "$status" == 429 ]]; then
    if [[ "$retry" =~ ^[0-9]+$ ]]; then backoff "$retry" "GitHub API answered $status"
    elif [[ "$reset" =~ ^[0-9]+$ && "$reset" -gt "$now" ]]; then backoff "$(( reset - now ))" "GitHub API answered $status"
    else backoff 900 "GitHub API answered $status"; fi
    return 1
  fi
  # Keep a reserve of the 60 unauthenticated requests an hour for the next window.
  if [[ "$remaining" =~ ^[0-9]+$ && "$remaining" -lt 6 && "$reset" =~ ^[0-9]+$ && "$reset" -gt "$now" ]]; then
    backoff "$(( reset - now ))" "only $remaining GitHub API requests left this hour"
  fi
  printf '%s' "$status"
}

current_alias() { readlink "$base/versions/beta/current" 2>/dev/null || true; }

if [[ "$mode" == check ]]; then
  for flag in --bundle --signer-workflow --source-ref --source-digest --deny-self-hosted-runners; do
    gh attestation verify --help 2>&1 | grep -q -- "$flag" || { say "gh $(gh --version | head -n 1) lacks attestation verify $flag"; exit 1; }
  done
  sha="$(current_alias)"
  [[ "$sha" =~ ^[0-9a-f]{40}$ ]] || { say 'beta/current is not a staged commit yet; run the workflow first'; exit 1; }
  digest="$(sed -n 's|^ghcr\.io/aiaiaiai-org/aiaiaiai\.org@\(sha256:[0-9a-f]\{64\}\)$|\1|p' "$base/manifests/beta/$sha")"
  [[ "$digest" =~ ^sha256:[0-9a-f]{64}$ ]]
  # Anonymous registry access: an empty Docker config holds no credential.
  DOCKER_CONFIG="$work/docker" timeout 120 docker manifest inspect "$image@$digest" >/dev/null
  verify "$sha" "$digest"
  say "preflight passed: anonymous attestation of beta/current $sha verified"
  exit 0
fi

exec 9>"$base/watch-beta.lock"
flock -n 9 || exit 0
until_epoch="$(cat "$backoff_file" 2>/dev/null || echo 0)"
[[ "$until_epoch" =~ ^[0-9]+$ ]] || until_epoch=0
(( $(date +%s) >= until_epoch )) || exit 0

# A 304 is used only while beta/current still points at the head it was last
# moved to. Any other alias, written by anyone, triggers a full request.
read -r state_sha state_etag 2>/dev/null < "$state_file" || true
etag=""
if [[ -n "${state_sha:-}" && "$(current_alias)" == "$state_sha" ]]; then etag="${state_etag:-}"; fi
status="$(github branches/master "$etag")" || exit 0
case "$status" in
  304) exit 0 ;;
  200) ;;
  *) backoff 300 "GitHub API answered $status for branches/master"; exit 0 ;;
esac
sha="$(jq -er '.commit.sha | select(test("^[0-9a-f]{40}$"))' "$work/body")"
new_etag="$(sed -n 's/^[Ee][Tt]ag: *//p' "$work/h" | tail -n 1 | tr -d ' ')"
if [[ "$(current_alias)" == "$sha" ]]; then
  printf '%s %s\n' "$sha" "$new_etag" > "$state_file"
  exit 0
fi

read -r verified_sha verified_digest 2>/dev/null < "$verified_file" || true
if [[ "${verified_sha:-}" == "$sha" && "${verified_digest:-}" =~ ^sha256:[0-9a-f]{64}$ ]]; then
  digest="$verified_digest"
else
  # Not yet published is normal while publish.yml runs; anything else is loud.
  if ! DOCKER_CONFIG="$work/docker" timeout 600 docker pull -q "$image:$sha" >/dev/null 2>"$work/pull"; then
    if grep -Eqi 'manifest unknown|not found' "$work/pull"; then exit 0; fi
    backoff 600 "pull of $image:$sha failed: $(tr '\n' ' ' < "$work/pull")"
    exit 0
  fi
  digest="$(docker image inspect --format '{{range .RepoDigests}}{{println .}}{{end}}' "$image:$sha" \
    | sed -n "s|^$image@\(sha256:[0-9a-f]\{64\}\)$|\1|p" | head -n 1)"
  [[ "$digest" =~ ^sha256:[0-9a-f]{64}$ ]] || { backoff 600 "no registry digest for $sha"; exit 0; }
  if ! verify "$sha" "$digest"; then
    backoff 600 "attestation of $sha ($digest) did not verify"
    exit 0
  fi
  printf '%s %s\n' "$sha" "$digest" > "$verified_file"
fi

# stage.sh re-reads master under its lock before it moves the alias, so a head
# that moved on in the meantime leaves beta/current where it is.
if ! bash "$base/stage.sh" stage beta "$sha" "$image@$digest" ||
   ! bash "$base/stage.sh" activate beta "$sha" "$image@$digest"; then
  backoff 600 "staging $sha failed"
  exit 0
fi
if [[ "$(current_alias)" == "$sha" ]]; then
  printf '%s %s\n' "$sha" "$new_etag" > "$state_file"
  say "beta/current -> $sha ($digest)"
fi
