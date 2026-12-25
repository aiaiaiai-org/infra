# REPOSITORY.md

Rules for this repository only. The general rules are in `AGENTS.md`.

## Deployment

Repository exception: **Reconcile deliveries** deploys, without per-deploy
authorization, the verified branch-head image of every workload whose contract
declares `spec.delivery` (see `docs/automatic-delivery.md`). Adding or changing
a `delivery` block is the authorization for that workload and needs explicit
approval like any merge. Agents still need explicit user authorization to
dispatch **Deploy workload** or to force a redelivery.

<!-- © 2026 aiaiaiai · aiaiaiai.org -->
