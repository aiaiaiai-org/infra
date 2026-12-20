<!-- © 2026 aiaiaiai · aiaiaiai.org -->

# aiaiaiai.org snapshots on edge-dev-1

This is the isolated site migration **candidate**, not a deployed public origin.
`nilx.one` already owns public 80/443 on this VPS. Never run a second
public Caddy. The existing `nilx-public-edge-managed` ingress can proxy two
additional hosts to the independent private `aiaiaiai-site-archive` container
on the existing `nilx-candidate` Docker network.

## Routes

| Host/path | Meaning |
|---|---|
| `beta.aiaiaiai.org/` | latest activated beta |
| `beta.aiaiaiai.org/{full 40-char SHA}/` | immutable beta |
| `aiaiaiai.org/` | latest approved release, otherwise HTTP 302 to beta |
| `aiaiaiai.org/{vX.Y.Z}/` | immutable release |

The archive preserves full static site content and per-version assets under
`$HOME/.local/share/aiaiaiai-infra/aiaiaiai-site/versions`; each version has
a verified image-digest manifest outside the public root. Existing versions
with a different digest are rejected. Only `current` symlinks are mutable.
Preserve archive and manifests in VPS backups.

The public ingress config is in `deploy/nilx-public-edge/Caddyfile`. Changing
this file in Git **does not** update the running ingress; it requires a
separately authorized activation with rollback and TLS validation. The private
archive can be staged and tested without changing DNS or public routes.

## Following master within minutes

GitHub runs this repository's 15-minute schedules only every few hours, so a
master merge could wait that long for beta. `deploy/aiaiaiai-site-snapshots/watch-beta.sh`
closes that gap from the host itself, with no credential:

- the deploy user's crontab runs it every two minutes on `edge-dev-1`;
- it reads the aiaiaiai.org master head from the public GitHub API (a
  conditional request; well under the unauthenticated limit of 60 an hour);
- once the image for that exact commit is in GHCR, it pulls it anonymously and
  verifies its attestation exactly as the workflow does (`publish.yml`,
  `refs/heads/master`, that commit, a GitHub-hosted runner), from the public
  attestation bundle;
- it runs the same `stage.sh stage` and `activate` as the workflow. Both
  callers share one lock, and `activate` re-reads the master head inside it,
  so a delayed caller can never move beta back to an older commit: it leaves
  the alias as it is, and refuses when it cannot read master at all.

Its GitHub requests have connect and total timeouts and back off on 403, 429,
`Retry-After`, an unreachable API, or fewer than six requests left in the
hour. A cached ETag is used only while `beta/current` still points at the
commit the watcher last moved it to, so an alias changed by anyone else is
corrected on the next tick. A candidate that verified once is not verified
again.

It needs the GHCR package `aiaiaiai-org/aiaiaiai.org` to be public, anonymous
access to the GitHub API, and `curl`, `jq`, `docker`, `flock`, `timeout` and `crontab` on the host; `stage.sh`
now needs `curl` and `jq` for beta activations too. It follows only the master
head; the scheduled workflow still stages older snapshots and releases. Every
run of the workflow refreshes the script. The cron entry is added only by a
manual dispatch with `install_beta_watcher: true`. That dispatch also installs
the GitHub CLI the watcher verifies with: the release pinned in
`scripts/reconcile-aiaiaiai-site.sh` (`gh_version` and one SHA-256 per
architecture, from the release's checksums file). The runner downloads it,
checks the sum and copies only `bin/gh` to
`~/.local/share/aiaiaiai-infra/aiaiaiai-site/bin/`, which the watcher puts
first on its `PATH`: no sudo, no package repository, no credential. A version
bump is a pull request changing all three values, followed by another such
dispatch. The dispatch then runs
`watch-beta.sh check`: the tools, the `gh` flags, and an anonymous pull and
attestation check of the snapshot `beta/current` already serves. Its log is
`~/.local/share/aiaiaiai-infra/aiaiaiai-site/watch-beta.log`. To stop it,
remove the `# aiaiaiai-beta-watch` line from the deploy user's crontab.
`scripts/test-aiaiaiai-beta-watch.sh` covers the lock, the stale-alias and
rate-limit cases with mocked tools.

## Deployment order and gates

1. Merge Infra PR #143 first, freezing the legacy `edge-prod-2` delivery
   (`mode: manual`) before any new path-scoped image is published. Keep the
   new ingress inactive until separately authorized.
2. Merge website PR #13 next; verify the first master image is signed by the
   push-only `.github/workflows/publish.yml` and its CI output embeds
   `/<full SHA>/_astro/`. For a SemVer release, verify the equivalent
   `/<tag>/_astro/` assets. Both channels trust that exact signer workflow.
3. Run an explicitly authorized manual `Reconcile aiaiaiai site snapshots`
   dispatch to verify private GHCR provenance, stage immutable artifacts and
   test the beta alias without opening public ports.
4. Confirm the private `/{SHA}/` snapshot and latest beta alias. The workflow
   also runs on a best-effort 15-minute schedule from `master` with no
   repository variable; the `edge-dev-1` Environment permits unattended
   execution (verified by the manual run in step 3).
5. Independently activate the additional host routes on the existing 0x1
   ingress; preserve `nilx.one`, the old Caddy config and TLS volumes.
6. Verify TLS readiness and DNS records; cut over the two aiaiaiai hostnames
   only with explicit authorization. Verify root, snapshot assets, rollback,
   and no changes to `nilx.one`, `auth.aiaiaiai.org` (Railway), or Prism.
7. Publish an approved release tag. The release publisher attests its
   Full CI artifact; Infra automatically stages every verified SemVer tag
   and advances the latest release alias without manual selection.

The old `aiaiaiai-site` WorkloadContract remains on `edge-prod-2` for
rollback during migration and is set to manual delivery. It is not the new
archive workload. A later independent cleanup removes legacy routing only
after the new origin has been verified.

No merge, DNS change, rollout, or deployment is implied by this PR.
