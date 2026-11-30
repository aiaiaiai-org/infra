<!-- © 2026 aiaiaiai · aiaiaiai.org -->

# Controlled adoption of the sole-VPS nilx.one public ingress

The only available VPS is `edge-dev-1` (`158.220.74.54`).
The operator created `nilx-public-edge` manually using `caddy:2-alpine`,
serving the healthy private `nilxone-web-candidate` over HTTPS.
The certificate data already exists in the volumes
`nilx-public-edge-caddy-data` and `nilx-public-edge-caddy-config`.

The new workflow **Adopt existing nilx.one ingress on edge-dev-1**
is available only via manual dispatch from trusted Infra `master`.
It uses the existing pinned `edge-dev-1` SSH Environment,
not `INFRA_DEPLOY_TOKEN` and not the retired VPS.

- **validate** (default): stage reviewed files, verify the existing image,
  TLS volumes, private network and Web candidate digest, compare the live
  Caddy routes with the reviewed Caddyfile, and test trusted HTTPS.
  A public GitHub-hosted probe fetches the HTML **and its versioned JS asset**,
  requiring a JavaScript MIME type and non-trivial complete response.
  It does **not** stop any container.
- **activate**: requires confirmation `ACTIVATE` plus a separate
  production deploy authorization. Stops `nilx-public-edge`, starts
  `nilx-public-edge-managed` with the existing certificate volumes,
  and validates HTTPS. On local failure the script attempts to restart the old
  ingress. A second public HTTPS + versioned-JS probe runs from the GitHub
  runner; if that probe fails, the workflow also attempts to restore the
  previous container using the SSH-pinned rollback command, then reports
  failure. The old container is retained for rollback. SSH failure or workflow
  cancellation can still prevent automated recovery; retain Termius/Contabo
  console access. Expect a brief interruption while port 443 changes ownership.
- **rollback**: requires `ROLLBACK` and separate authorization; restarts
  the original Caddy, tests HTTPS, and attempts to restore the managed
  container if that rollback fails.

This workflow deliberately preserves the existing Web image digest
`ghcr.io/nilx-one/web@sha256:de655de0c264dfa5b589fa2513d57fe0e9168d02c92a298771e7181d2d609d90`.
It does **not** deploy the newer Web build, create a fresh Identity database,
move Cloudflare DNS or activate Market or Bot services.

**Partial recovery is not full 0x1 production readiness.**
The temporary apex route does not claim functioning Bond subdomains,
legacy Identity, valid sessions, Telegram, Discord, PMTiles terrain,
or Render-backed Market API handoffs.

The historical `edge-prod-1` placement in Infra is obsolete for 0x1
and must be corrected separately, together with identity and data boundaries.
Do not invoke the existing multi-upstream `deploy.yml` against the
nonexistent old server. Never delete the previous ingress container or
its TLS volumes while this handover/rollback is needed.

## Updating the Web candidate

The adoption pinned the candidate image it found. A newer nilx-one/web build
reaches the public apex through **Update the public nilx.one Web candidate on
edge-dev-1** (`deploy/nilx-web-candidate/update.sh`), manual dispatch from
Infra `master`:

- **validate** (default): verify the attested image of nilx-one/web `master`,
  start it beside the live candidate on the same networks with no published
  port, wait for health, probe `/`, `/telegram/`, `/discord/` and the identity
  route `/api/v1/auth/aiaiaiai/config`, remove it, and run the public smoke.
  Nothing live changes.
- **activate**: requires `ACTIVATE` and the `edge-dev-1` Environment. The
  same proof, then the live candidate is renamed
  `nilxone-web-candidate-previous` and stopped, and the new image starts under
  the upstream name the ingress uses. Expect a few seconds of 502 on
  `nilx.one`. A failure on the host restores the previous candidate at once;
  a failed public smoke from the runner runs the rollback.
- **rollback**: requires `ROLLBACK`. Restores
  `nilxone-web-candidate-previous` and keeps the replaced one stopped as
  `nilxone-web-candidate-failed-<time>`.

Only one previous candidate is kept: remove it after review before the next
update. The script never publishes a port, removes a volume or touches the
ingress container.
