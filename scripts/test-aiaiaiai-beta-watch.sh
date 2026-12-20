#!/usr/bin/env bash
# © 2026 aiaiaiai · aiaiaiai.org
#
# Mocked tests for deploy/aiaiaiai-site-snapshots/watch-beta.sh and the beta
# alias guard in stage.sh; no Docker daemon, registry or GitHub needed.
set -Eeuo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
t="$(mktemp -d)"
trap 'rm -rf "$t"' EXIT
mkdir -p "$t/bin" "$t/home"
export HOME="$t/home" MOCK="$t" PATH="$t/bin:$PATH" GH_TOKEN=host-token
base="$HOME/.local/share/aiaiaiai-infra/aiaiaiai-site"
image=ghcr.io/aiaiaiai-org/aiaiaiai.org
a=$(printf 'a%.0s' {1..40})
b=$(printf 'b%.0s' {1..40})
c=$(printf 'c%.0s' {1..40})
digest_of() { printf 'sha256:%s' "$(printf '%s' "$1" | sha256sum | cut -d' ' -f1)"; }

cat > "$t/bin/hostname" <<'EOF'
#!/usr/bin/env bash
echo edge-dev-1
EOF
cat > "$t/bin/id" <<'EOF'
#!/usr/bin/env bash
echo deploy
EOF
# GitHub API: $MOCK/master is the head, $MOCK/api holds ok|403|429|low|down.
cat > "$t/bin/curl" <<'EOF'
#!/usr/bin/env bash
set -Eeuo pipefail
out="" headers="" fmt="" inm="" url=""
while (($#)); do
  case "$1" in
    -o) out=$2; shift ;;
    -D) headers=$2; shift ;;
    -w) fmt=$2; shift ;;
    -H) [[ "$2" != If-None-Match:* ]] || inm="${2#If-None-Match: }"; shift ;;
    --connect-timeout|--max-time) shift ;;
    -*) ;;
    *) url=$1 ;;
  esac
  shift
done
printf '%s inm=%s\n' "$url" "$inm" >> "$MOCK/curl.log"
mode="$(cat "$MOCK/api" 2>/dev/null || echo ok)"
[[ "$mode" != down ]] || exit 7
head="$(cat "$MOCK/master")"
reset=$(( $(date +%s) + 1800 ))
status=200 remaining=50 extra=""
case "$url" in
  */branches/master) body="{\"commit\":{\"sha\":\"$head\"}}"; etag="\"e-$head\""
    [[ "$inm" != "$etag" ]] || { status=304; body=""; } ;;
  */attestations/*) body='{"attestations":[{"bundle":{"mock":true}}]}'; etag='"att"' ;;
  *) exit 22 ;;
esac
case "$mode" in
  403) status=403 remaining=0 body='{}' ;;
  429) status=429 extra="Retry-After: 120" body='{}' ;;
  low) remaining=3 ;;
esac
if [[ -z "$fmt" ]]; then # stage.sh: curl -fsS URL
  [[ "$status" == 200 ]] || exit 22
  printf '%s' "$body"
  exit 0
fi
printf '%s' "$body" > "$out"
{
  printf 'HTTP/2 %s\r\nETag: %s\r\nX-RateLimit-Remaining: %s\r\nX-RateLimit-Reset: %s\r\n' \
    "$status" "$etag" "$remaining" "$reset"
  [[ -z "$extra" ]] || printf '%s\r\n' "$extra"
  printf '\r\n'
} > "$headers"
printf '%s' "$status"
EOF
# Registry and archive container; $MOCK/published lists pullable commits.
cat > "$t/bin/docker" <<'EOF'
#!/usr/bin/env bash
set -Eeuo pipefail
echo "$*" >> "$MOCK/docker.log"
digest_of() { printf 'sha256:%s' "$(printf '%s' "$1" | sha256sum | cut -d' ' -f1)"; }
case "$1 ${2:-}" in
  "pull -q")
    sha="${3##*:}"
    grep -qx "$sha" "$MOCK/published" 2>/dev/null || { echo 'manifest unknown' >&2; exit 1; } ;;
  "image inspect")
    if [[ "$3" == --format ]]; then sha="${5##*:}"; echo "ghcr.io/aiaiaiai-org/aiaiaiai.org@$(digest_of "$sha")"; fi ;;
  "create "*) echo cid ;;
  "cp "*) mkdir -p "$3/beta"; echo '<main id="awakening"></main>' | tee "$3/index.html" > "$3/beta/index.html" ;;
  "inspect -f") echo true ;;
  "port "*) ;;
  *) ;;
esac
EOF
# gh: $MOCK/gh_old drops --deny-self-hosted-runners, $MOCK/gh_fail fails.
cat > "$t/bin/gh" <<'EOF'
#!/usr/bin/env bash
if [[ "$*" == *--help* ]]; then
  printf '%s\n' --bundle --signer-workflow --source-ref --source-digest
  [[ -e "$MOCK/gh_old" ]] || echo --deny-self-hosted-runners
  exit 0
fi
[[ "$1" == --version ]] && { echo 'gh version 2.0.0'; exit 0; }
echo "$*" >> "$MOCK/gh.log"
# The host's own credentials must never reach the verification.
[[ "${DOCKER_CONFIG:-}" == */docker && "$DOCKER_CONFIG" != "$HOME/.docker" && -z "${GH_TOKEN:-}${GITHUB_TOKEN:-}" ]] ||
  { echo 'the provided token was denied access' >&2; exit 1; }
[[ ! -e "$MOCK/gh_fail" ]]
EOF
chmod +x "$t/bin/"*

fail() { echo "FAIL: $*" >&2; [[ ! -f "$base/watch-beta.log" ]] || cat "$base/watch-beta.log" >&2; exit 1; }
alias_is() { [[ "$(readlink "$base/versions/beta/current" 2>/dev/null || true)" == "$1" ]] || fail "$2: beta/current is '$(readlink "$base/versions/beta/current" 2>/dev/null)', want '$1'"; }
reset_host() {
  rm -rf "$HOME/.local" "$t"/*.log "$t/api" "$t/gh_old" "$t/gh_fail" "$t/published"
  install -d "$base/versions/beta" "$base/manifests/beta"
  cp "$root/deploy/aiaiaiai-site-snapshots/stage.sh" "$root/deploy/aiaiaiai-site-snapshots/watch-beta.sh" "$base/"
  echo ':1927 {}' > "$base/archive.Caddyfile"
}
snapshot() { # sha: an already staged, immutable snapshot
  install -d "$base/versions/beta/$1"
  printf '%s@%s\n' "$image" "$(digest_of "$1")" > "$base/manifests/beta/$1"
}
point() { ln -sfn "$1" "$base/versions/beta/current"; }
watch() { bash "$base/watch-beta.sh" "$@"; }

# 1. Two writers: once beta follows a newer master head, a delayed
# activation of the older head leaves it alone; an unknown master refuses.
reset_host; snapshot "$a"; snapshot "$b"; point "$a"; echo "$b" > "$t/master"
bash "$base/stage.sh" activate beta "$b" "$image@$(digest_of "$b")" >/dev/null
alias_is "$b" 'master head activation'
bash "$base/stage.sh" activate beta "$a" "$image@$(digest_of "$a")" > "$t/out" ||
  fail 'stale activation should exit 0'
grep -q 'no longer the master head' "$t/out" || fail 'stale activation message'
alias_is "$b" 'stale activation after the newer one'
snapshot "$c"; echo down > "$t/api"
if bash "$base/stage.sh" activate beta "$c" "$image@$(digest_of "$c")" 2>/dev/null; then
  fail 'activation without a master answer must fail'
fi
alias_is "$b" 'unknown master'

# 1b. The lock really serialises: the queued writer re-reads master only
# after the holder releases it.
reset_host; snapshot "$a"; snapshot "$b"; point "$b"; echo "$a" > "$t/master"
exec 7>"$base/stage.lock"; flock 7
bash "$base/stage.sh" activate beta "$a" "$image@$(digest_of "$a")" > "$t/out" 2>&1 &
queued=$!
sleep 0.3
[[ ! -s "$t/curl.log" ]] || fail 'queued writer read master before taking the lock'
echo "$b" > "$t/master" # the holder's work: master moved to b, alias already b
flock -u 7; exec 7>&-
wait "$queued" || fail 'queued writer failed'
grep -q 'no longer the master head' "$t/out" || fail 'queued writer did not re-read master'
alias_is "$b" 'queued stale writer'

# 2. A new published head moves beta, and the state records it.
reset_host; snapshot "$a"; point "$a"; echo "$b" > "$t/master"; echo "$b" > "$t/published"
watch
alias_is "$b" 'new head'
[[ "$(cat "$base/watch-beta.state")" == "$b \"e-$b\"" ]] || fail 'state after move'
[[ "$(cut -d' ' -f1 "$base/watch-beta.verified")" == "$b" ]] || fail 'verified cache'

# 3. Unchanged head with a matching alias: a conditional request, nothing else.
: > "$t/curl.log"; : > "$t/docker.log"
watch
grep -q "branches/master inm=\"e-$b\"" "$t/curl.log" || fail 'expected If-None-Match'
[[ "$(wc -l < "$t/curl.log")" == 1 ]] || fail 'more than one request on 304'
! grep -q pull "$t/docker.log" || fail 'pulled on 304'

# 4. Stale alias plus a cached ETag: someone moved beta back. The ETag is
# dropped and the head is applied again.
snapshot "$a"; point "$a"; : > "$t/curl.log"
watch
grep -q 'branches/master inm=$' "$t/curl.log" || fail 'stale alias still sent If-None-Match'
alias_is "$b" 'stale alias with 304'

# 5. Missing alias plus a cached ETag.
rm -f "$base/versions/beta/current"; : > "$t/curl.log"
watch
grep -q 'branches/master inm=$' "$t/curl.log" || fail 'missing alias still sent If-None-Match'
alias_is "$b" 'missing alias with 304'

# 6. Not yet published: quiet, no backoff, alias unchanged.
echo "$c" > "$t/master"
watch
alias_is "$b" 'unpublished head'
[[ ! -e "$base/watch-beta.backoff" ]] || fail 'backoff while publish runs'

# 7. A failed attestation backs off and leaves beta alone; once it verifies,
# beta moves.
echo "$c" >> "$t/published"; touch "$t/gh_fail"
watch
alias_is "$b" 'unverified head'
[[ -s "$base/watch-beta.backoff" ]] || fail 'no backoff after failed verification'
grep -q 'did not verify' "$base/watch-beta.log" || fail 'verification failure not logged'
: > "$t/curl.log"; watch
[[ ! -s "$t/curl.log" ]] || fail 'request made during backoff'
rm -f "$t/gh_fail" "$base/watch-beta.backoff"
watch
alias_is "$c" 'verified head'

# 8. Rate limits: Retry-After, the reset time, and the low reserve.
for mode in 429 403; do
  rm -f "$base/watch-beta.backoff" "$base/watch-beta.state"; echo "$mode" > "$t/api"
  now=$(date +%s); watch
  until_epoch=$(cat "$base/watch-beta.backoff")
  if [[ "$mode" == 429 ]]; then want=120; else want=1800; fi
  (( until_epoch >= now + want - 2 && until_epoch <= now + want + 2 )) || fail "$mode backoff $((until_epoch - now)) s, want $want"
  : > "$t/curl.log"; watch
  [[ ! -s "$t/curl.log" ]] || fail "request during $mode backoff"
done
rm -f "$base/watch-beta.backoff"; echo low > "$t/api"; watch
[[ -s "$base/watch-beta.backoff" ]] || fail 'no backoff with a low reserve'
alias_is "$c" 'low reserve still answers'
rm -f "$base/watch-beta.backoff"; echo down > "$t/api"; watch
[[ -s "$base/watch-beta.backoff" ]] || fail 'no backoff when GitHub is unreachable'

# 9. Preflight: the full anonymous verification of the current snapshot, and
# a refusal for a gh without the required flags.
rm -f "$base/watch-beta.backoff" "$t/api"; snapshot "$c"
watch check > "$t/out" || fail 'preflight should pass'
grep -q "preflight passed" "$t/out" || fail 'preflight message'
grep -q -- "--source-digest $c" "$t/gh.log" || fail 'preflight did not verify the current commit'
touch "$t/gh_old"
if watch check >/dev/null 2>&1; then fail 'preflight passed with an old gh'; fi
rm -f "$base/versions/beta/current"; rm -f "$t/gh_old"
if watch check >/dev/null 2>&1; then fail 'preflight passed without beta/current'; fi

# 10. The pinned gh in $base/bin wins over any gh on the host's PATH.
snapshot "$c"; point "$c"; install -d "$base/bin"
printf '#!/usr/bin/env bash\necho "$*" >> "$MOCK/pinned.log"\nexec "$MOCK/bin/gh" "$@"\n' > "$base/bin/gh"
chmod +x "$base/bin/gh"
watch check >/dev/null || fail 'preflight with the pinned gh'
grep -qs 'attestation verify' "$t/pinned.log" || fail 'watcher did not use the pinned gh'

echo 'beta watch tests passed'
