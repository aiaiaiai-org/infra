#!/usr/bin/env bash
# © 2026 aiaiaiai · aiaiaiai.org
# Runs on edge-dev-1 from the deploy user's crontab, every two minutes. Moves
# beta/current to the aiaiaiai.org master head as soon as its image is published
# and attested, without any credential: the repository, its attestations and
# the GHCR package are public. Only the master head is followed; the scheduled
# Reconcile workflow still backfills older snapshots and releases.
set -Eeuo pipefail

repo=aiaiaiai-org/aiaiaiai.org
image="ghcr.io/$repo"
api="https://api.github.com/repos/$repo"
base="$HOME/.local/share/aiaiaiai-infra/aiaiaiai-site"
log="$base/watch-beta.log"
etag_file="$base/watch-beta.etag"

test "$(hostname)" = edge-dev-1
test "$(id -un)" = deploy
install -d -m 0700 "$base"
# Keep the log bounded; it records only actions and failures.
if [[ -f "$log" && $(stat -c %s "$log") -gt 1048576 ]]; then
  tail -c 262144 "$log" > "$log.tmp" && mv -f "$log.tmp" "$log"
fi
exec >>"$log" 2>&1
say() { printf '%s %s\n' "$(date -u +%FT%TZ)" "$*"; }
trap 'say "failed at line $LINENO"' ERR

exec 9>"$base/watch-beta.lock"
flock -n 9 || exit 0
for tool in curl jq gh docker flock; do
  command -v "$tool" >/dev/null || { say "missing $tool"; exit 1; }
done

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

github() { # path, [etag] -> HTTP status; body in $work/body, headers in $work/headers
  local args=(-sS -o "$work/body" -D "$work/headers" -w '%{http_code}'
    -H 'Accept: application/vnd.github+json' -H 'X-GitHub-Api-Version: 2022-11-28')
  [[ -z "${2:-}" ]] || args+=(-H "If-None-Match: $2")
  curl "${args[@]}" "$api/$1"
}

# A 304 does not count against GitHub's unauthenticated rate limit. The ETag
# is kept only once beta/current matches the head, so a head whose image is
# not yet published is asked for again on the next run.
etag="$(cat "$etag_file" 2>/dev/null || true)"
status="$(github branches/master "$etag")"
case "$status" in
  304) exit 0 ;;
  200) ;;
  *) say "GitHub API answered $status for branches/master"; exit 1 ;;
esac
sha="$(jq -er '.commit.sha | select(test("^[0-9a-f]{40}$"))' "$work/body")"
new_etag="$(tr -d '\r' < "$work/headers" | sed -n 's/^[Ee][Tt]ag: //p' | tail -n 1)"
current="$(readlink "$base/versions/beta/current" 2>/dev/null || true)"
if [[ "$current" == "$sha" ]]; then
  printf '%s\n' "$new_etag" > "$etag_file"
  exit 0
fi

# Not yet published is normal while publish.yml runs; anything else is loud.
if ! docker pull -q "$image:$sha" >/dev/null 2>"$work/pull"; then
  if grep -Eqi 'manifest unknown|not found' "$work/pull"; then exit 0; fi
  say "pull of $image:$sha failed: $(tr '\n' ' ' < "$work/pull")"
  exit 1
fi
digest="$(docker image inspect --format '{{range .RepoDigests}}{{println .}}{{end}}' "$image:$sha" \
  | sed -n "s|^$image@\(sha256:[0-9a-f]\{64\}\)$|\1|p" | head -n 1)"
[[ "$digest" =~ ^sha256:[0-9a-f]{64}$ ]] || { say "no registry digest for $sha"; exit 1; }

status="$(github "attestations/$digest")"
[[ "$status" == 200 ]] || { say "GitHub API answered $status for the attestations of $digest"; exit 1; }
jq -ce '.attestations[].bundle' "$work/body" > "$work/bundle.jsonl"
# The same checks as scripts/reconcile-aiaiaiai-site.sh: this repository, its
# publish.yml, a push to master, exactly this commit, a GitHub-hosted runner.
GH_CONFIG_DIR="$work/gh" gh attestation verify "oci://$image@$digest" \
  --bundle "$work/bundle.jsonl" \
  --repo "$repo" \
  --signer-workflow "$repo/.github/workflows/publish.yml" \
  --source-ref refs/heads/master \
  --source-digest "$sha" \
  --deny-self-hosted-runners >/dev/null

# Never move the alias to a head that is no longer the head.
status="$(github branches/master)"
[[ "$status" == 200 ]] || { say "GitHub API answered $status for branches/master"; exit 1; }
if [[ "$(jq -r '.commit.sha' "$work/body")" != "$sha" ]]; then
  say "master moved past $sha during verification; next run follows it"
  exit 0
fi

bash "$base/stage.sh" stage beta "$sha" "$image@$digest"
bash "$base/stage.sh" activate beta "$sha" "$image@$digest"
printf '%s\n' "$new_etag" > "$etag_file"
say "beta/current -> $sha ($digest)"
