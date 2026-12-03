#!/usr/bin/env bash
# © 2026 aiaiaiai · aiaiaiai.org
#
# Runs on a GitHub runner, never on the server. Shows, grants or revokes one capability of a product's
# service principal in the production prism-hub on edge-dev-1, by running hub-capability.rb inside the
# running hub. Nothing is deployed, restarted or created.
#
# Environment: SSH_HOST SSH_USER SSH_PORT SSH_DIR (id_ed25519 and known_hosts)
#              HUB_CAPABILITY_MODE (show|grant|revoke) HUB_CAPABILITY_PRODUCT HUB_CAPABILITY
set -Eeuo pipefail
shopt -s inherit_errexit
umask 077

: "${SSH_HOST:?}" "${SSH_USER:?}" "${SSH_PORT:?}" "${SSH_DIR:?}"
: "${HUB_CAPABILITY_MODE:?}" "${HUB_CAPABILITY_PRODUCT:?}" "${HUB_CAPABILITY:?}"
[[ "$HUB_CAPABILITY_MODE" =~ ^(show|grant|revoke)$ ]] || { echo '::error::mode must be show, grant or revoke' >&2; exit 2; }
[[ "$HUB_CAPABILITY_PRODUCT" =~ ^[a-z0-9-]{1,64}$ ]] || { echo '::error::the product is not a valid product id' >&2; exit 2; }
[[ "$HUB_CAPABILITY" =~ ^[a-z][a-z0-9._-]*:[a-z][a-z0-9._-]*$ ]] || { echo '::error::the capability is malformed' >&2; exit 2; }

ssh_opts=(-o BatchMode=yes -o IdentitiesOnly=yes -o StrictHostKeyChecking=yes
  -o "UserKnownHostsFile=$SSH_DIR/known_hosts" -o ConnectTimeout=10 -i "$SSH_DIR/id_ed25519")
remote() { ssh -T "${ssh_opts[@]}" -p "$SSH_PORT" "$SSH_USER@$SSH_HOST" "$@"; }

remote 'test "$(hostname)" = edge-dev-1 && test "$(id -un)" = deploy'
remote 'test "$(docker inspect -f "{{.State.Running}}" prism-hub)" = true'

# The values were checked above, so they carry no quote or space into the remote command.
remote "docker exec -i -e HUB_CAPABILITY_MODE=$HUB_CAPABILITY_MODE -e HUB_CAPABILITY_PRODUCT=$HUB_CAPABILITY_PRODUCT -e HUB_CAPABILITY=$HUB_CAPABILITY prism-hub bin/rails runner 'eval(\$stdin.read)'" \
  <"$(dirname "${BASH_SOURCE[0]}")/hub-capability.rb"
