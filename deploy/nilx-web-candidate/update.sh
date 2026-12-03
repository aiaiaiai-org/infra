#!/usr/bin/env bash
# © 2026 aiaiaiai · aiaiaiai.org
# Replaces the Web candidate behind the public nilx.one ingress with a newer
# attested image, and restores the previous one on failure or on request.
#   update.sh validate <image>   start the image beside the live candidate,
#                                prove it healthy, remove it; nothing changes
#   update.sh activate <image>   the same proof, then swap; the previous
#                                candidate is kept stopped for rollback
#   update.sh rollback           restore the previous candidate
set -Eeuo pipefail

mode="${1:-}"
image="${2:-}"
case "$mode" in
  validate|activate) [[ "$image" =~ ^ghcr\.io/nilx-one/web@sha256:[0-9a-f]{64}$ ]] ;;
  rollback) test -z "$image" ;;
  *) echo 'Expected validate|activate <image> or rollback' >&2; exit 2 ;;
esac
test "$(hostname)" = edge-dev-1
test "$(id -un)" = deploy

live=nilxone-web-candidate
previous=nilxone-web-candidate-previous
probe=nilxone-web-candidate-next
network=nilx-candidate
docker network inspect "$network" >/dev/null
# The side container never outlives this script, however it ends.
trap 'docker rm --force "$probe" >/dev/null 2>&1 || true' EXIT

healthy_https() {
  curl --fail --silent --show-error --output /dev/null \
    --connect-timeout 4 --max-time 12 \
    --resolve nilx.one:443:127.0.0.1 https://nilx.one/
}

# Every network the live candidate is on, so a replacement reaches the same
# services (the identity service among them) under the same name.
networks() {
  docker inspect -f '{{range $name, $_ := .NetworkSettings.Networks}}{{println $name}}{{end}}' "$1" |
    sed '/^$/d'
}

# Creates `name` from `image` exactly as the staging workflow runs the
# candidate, on every network `like` is on; no published ports.
create_like() {
  local name=$1 like=$2 image=$3 first others
  mapfile -t others < <(networks "$like")
  test "${#others[@]}" -ge 1
  first=$network
  printf '%s\n' "${others[@]}" | grep -qx "$network"
  docker create \
    --name "$name" \
    --network "$first" \
    --restart unless-stopped \
    --security-opt no-new-privileges:true \
    --volume nilx-candidate-map-data:/srv/map-data:ro \
    --env CLIENT_ROOT=/srv/site \
    "$image" >/dev/null
  for net in "${others[@]}"; do
    [[ "$net" == "$first" ]] || docker network connect "$net" "$name"
  done
  test -z "$(docker port "$name")"
}

await_healthy() {
  local name=$1 health
  for _ in $(seq 1 45); do
    health="$(docker inspect --format '{{.State.Health.Status}}' "$name")"
    [[ "$health" == healthy ]] && return 0
    [[ "$health" == unhealthy ]] && return 1
    sleep 2
  done
  return 1
}

probe_map() {
  local name=$1 response
  # BusyBox wget can exit nonzero for a 206 without download-resume mode.
  # The response status proves that Caddy handled the byte range.
  response=$(docker exec "$name" wget -S --spider -T 5 \
    --header 'Range: bytes=0-7' \
    http://127.0.0.1:1927/map/0.1.0/basemap.pmtiles 2>&1) || true
  if ! grep -Eq '^[[:space:]]*HTTP/[0-9.]+ 206([[:space:]]|$)' <<< "$response"; then
    echo "Basemap range request in $name failed: expected HTTP 206." >&2
    printf '%s\n' "$response" >&2
    return 1
  fi
}

# The client routes, and the identity routes the new image proxies: a product
# route must answer JSON from the identity service, never the SPA's HTML.
probe_inside() {
  local name=$1
  for path in /health / /telegram/ /discord/; do
    docker exec "$name" wget -q -O /dev/null "http://127.0.0.1:1927$path"
  done
  docker exec "$name" wget -q -O - "http://127.0.0.1:1927/api/v1/auth/aiaiaiai/config" |
    grep -q '"enabled"'
  probe_map "$name"
}

# Proves `image` on a side container with no public listener, then removes it.
prove() {
  local image=$1
  docker rm --force "$probe" >/dev/null 2>&1 || true
  docker image inspect "$image" >/dev/null
  create_like "$probe" "$live" "$image"
  docker start "$probe" >/dev/null
  await_healthy "$probe"
  probe_inside "$probe"
  docker rm --force "$probe" >/dev/null
  echo "Image proven healthy beside the live candidate: $image"
}

if [[ "$mode" == validate ]]; then
  test "$(docker inspect -f '{{.State.Running}}' "$live")" = true
  healthy_https
  prove "$image"
  echo "Live candidate: $(docker inspect -f '{{.Config.Image}}' "$live"); no changes made."
  exit 0
fi

if [[ "$mode" == activate ]]; then
  test "$(docker inspect -f '{{.State.Running}}' "$live")" = true
  if [[ "$(docker inspect -f '{{.Config.Image}}' "$live")" == "$image" ]]; then
    healthy_https
    probe_map "$live"
    echo 'This image is already the live candidate.'
    exit 0
  fi
  test -z "$(docker inspect -f '{{.Name}}' "$previous" 2>/dev/null || true)" || {
    echo "$previous exists from an earlier update; remove it after review before another update." >&2
    exit 1
  }
  healthy_https
  prove "$image"
  restore() {
    status=$?
    trap - ERR
    docker rm --force "$live" >/dev/null 2>&1 || true
    docker rename "$previous" "$live" >/dev/null 2>&1 || true
    docker start "$live" >/dev/null || true
    healthy_https || echo '::error::Failed to restore the previous candidate.' >&2
    exit "$status"
  }
  # Until this succeeds, the live name still belongs to the original container.
  docker rename "$live" "$previous"
  trap restore ERR
  docker stop --time 15 "$previous" >/dev/null
  create_like "$live" "$previous" "$image"
  docker start "$live" >/dev/null
  await_healthy "$live"
  probe_inside "$live"
  for _ in {1..12}; do
    if healthy_https; then
      trap - ERR
      echo "Candidate updated to $image; previous kept stopped as $previous."
      exit 0
    fi
    sleep 2
  done
  echo '::error::HTTPS through the ingress failed after the swap.' >&2
  false
fi

# rollback
test "$(docker inspect -f '{{.State.Running}}' "$previous")" = false
recover() {
  status=$?
  trap - ERR
  echo '::error::Rollback failed; inspect both candidates by hand.' >&2
  exit "$status"
}
trap recover ERR
failed="nilxone-web-candidate-failed-$(date +%s)"
docker stop --time 15 "$live" >/dev/null || true
docker rename "$live" "$failed"
docker rename "$previous" "$live"
docker start "$live" >/dev/null
await_healthy "$live"
for _ in {1..12}; do
  if healthy_https; then
    trap - ERR
    echo "Previous candidate restored; the replaced one is kept stopped as $failed."
    exit 0
  fi
  sleep 2
done
echo '::error::Rollback HTTPS health probe failed.' >&2
false
