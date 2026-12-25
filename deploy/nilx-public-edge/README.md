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

## Routing nilx.one to the delivered workloads

The adoption routed the apex to a hand-pinned `nilxone-web-candidate`, so a
build that Reconcile deliveries put on `nilxone-web` was not public.
**Route nilx.one to the delivered workloads on edge-dev-1**
(`route-workloads.sh`, manual dispatch from Infra `master`) replaces only the
`nilx.one` block of the live ingress file with the one in this directory's
`Caddyfile`: `/telegram/*` to `nilxone-telegram`, `/discord/*` to
`nilxone-discord`, `/api/v1/*` to `nilxone-identity`, everything else to
`nilxone-web` (the layout of `deploy/edge/Caddyfile`). Every other site in the
file stays byte for byte.

- **validate** (default): every upstream runs on `nilx-candidate` and answers
  `/health` from inside the ingress, Identity answers its config as JSON,
  `nilxone-web` serves the basemap byte range (206), and the replaced file
  validates with the running Caddy. Nothing live changes.
- **activate**: requires `ACTIVATE` and the `edge-dev-1` Environment. Keeps
  the live file as `ingress.previous.Caddyfile`, writes the new one into the
  same inode and reloads Caddy (a refused reload changes nothing). Then the
  client and its versioned script, `/telegram/`, `/discord/`, Identity
  (`/api/v1/auth/aiaiaiai/config` as JSON and `/api/v1/session/activation`
  as a 401 JSON) and the basemap range must answer through the ingress, or
  the previous file is restored. A failed public smoke from the runner runs
  `rollback`.
- **rollback**: requires `ROLLBACK`. Restores the previous file and reloads.

From then on a delivered build is public as soon as Reconcile delivers it.
`nilxone-web-candidate` keeps running, unrouted, as the rollback target;
removing it and `deploy/nilx-web-candidate/` is a separate cleanup.

## Upgrading the listener for DNS-01

**Upgrade edge-dev-1 ingress** (`upgrade.sh`, manual dispatch from Infra `master`)
replaces the managed Caddy's image with the build of `deploy/edge/Dockerfile`,
which carries the Cloudflare DNS module, and passes it the `CF_API_TOKEN` secret
of the `edge-dev-1` Environment. Name, ports, network, TLS volumes and the live
Caddyfile stay the same. The token is visible through `docker inspect` to whoever
can use Docker on the server.

- **validate** (default): builds the image on the server and validates the live
  Caddyfile with it. No container is replaced.
- **activate**: requires `ACTIVATE` and a separate deploy authorization. Every
  site behind the listener is down for a few seconds. If a site that answered
  before does not answer afterwards, the previous container is started again.
  It is kept, stopped, as `nilx-public-edge-previous`; remove it after review,
  before a later upgrade.
- **rollback**: requires `ROLLBACK`. Restores the previous container. It refuses
  while the live Caddyfile needs the DNS module: remove those routes first.

After an upgrade, the adoption workflow above no longer applies to a live file
that needs the DNS module.
