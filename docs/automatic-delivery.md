<!-- © 2026 aiaiaiai · aiaiaiai.org -->

# Automatic delivery

Infra deploys a producer's verified builds on its own. The producer holds no
credential for infra: no personal access token, no GitHub App key and no
webhook secret. Any repository can publish through infra this way by adding
one block to its workload contract.

## How it works

1. **The producer publishes.** After its CI is green on the delivery branch, a
   producer workflow pushes the verified image to
   `ghcr.io/<owner>/<repository>:<full commit SHA>` and creates a
   [build provenance attestation](https://docs.github.com/actions/security-for-github-actions/using-artifact-attestations)
   for the image digest. Both use the workflow's own `GITHUB_TOKEN` and OIDC,
   with `packages: write`, `id-token: write` and `attestations: write`.
2. **Infra plans.** **Reconcile deliveries** runs every 15 minutes and on
   dispatch. For each contract with `spec.delivery`, `scripts/plan-deliveries.rb`:
   - reads the delivery branch head of the producer repository;
   - resolves the image tagged with exactly that commit;
   - verifies its provenance with `gh attestation verify`. The attestation must
     come from the producer repository and the declared `signerWorkflow`, for
     `refs/heads/<branch>` and that commit, on a GitHub-hosted runner;
   - compares the digest with the last delivery recorded in this repository.
3. **Infra deploys.** **Deliver workload** records a GitHub deployment in the
   `delivery/<workload>` environment. That record holds the image digest, the
   source commit and the run. It then calls **Deploy workload**, the same path
   as a manual deploy, so placement, Environment protection and health checks
   are unchanged, and settles the record as `success` or `failure`.

Only the branch head is ever planned, so a late build of an older commit can
never roll a workload back. An image whose delivery failed is not retried
automatically; dispatch **Reconcile deliveries** with `force` once the cause is
fixed. Rollbacks stay manual: run **Deploy workload** with the earlier
verified digest.

### Retired servers

A server contract with `spec.state: retired` describes a host that no longer
exists. Its `workloads` stay listed only until each moves to a live server, and
no deployment credential is selected for them:

- **Reconcile deliveries** does not plan them, scheduled, forced or named; its
  summary says `placed on retired server <name>; not delivered`, instead of
  failing on SSH to a host that is gone.
- `scripts/resolve-workload-target.rb` refuses such a workload before it writes
  anything. **Deploy workload** takes its GitHub Environment (the SSH
  credentials) only from that resolver, so a manual deploy or a repository
  dispatch for it stops at the resolve step.
- `scripts/assert-live-server.rb` refuses a retired or unknown server named
  directly. **Issue workload encryption recipient** runs it on its by-hand
  path; **Show workload encryption recipient** offers live servers only.
- `scripts/test-retired-targets.rb` pins all of this with negative cases, and
  the contract-shape tests read a retired server's workloads on a copy where it
  is active (`scripts/lib/live_copy.rb`, `scripts/resolve-on-live-copy.rb`).

`edge-prod-1` and `edge-prod-2` are retired (owner, 2026-11-26): `edge-dev-1` is
the one VPS. `4x-ais` is delivered there manually ([state import](workload-state-import.md)).

Not covered yet: workflows that name a retired Environment themselves (debug,
backup, migration, ingress deploy and similar) and the retired servers'
published `encryptionRecipient`. Each is its own decision, because some are the
only way to open data sealed to those hosts.

## Onboarding a producer

1. Add the publish workflow to the producer. It must push the tag above and
   attest the pushed digest (`actions/attest-build-provenance` with
   `push-to-registry: true`). It only publishes what its own CI verified.
2. In the package settings on GitHub (**Package settings → Manage Actions
   access**), give `aiaiaiai-org/infra` **Read** access. Infra reads the
   registry with its own `GITHUB_TOKEN`; this is a setting, not a secret.
3. Add to the workload contract:

   ```yaml
   spec:
     delivery:
       image: ghcr.io/<owner>/<repository>   # the owner's package (see below)
       branch: master
       signerWorkflow: .github/workflows/<publish workflow>.yml
   ```

   `scripts/validate-contracts.rb` enforces the image name, the branch and the
   workflow path. A contract that pins `runtime.image` cannot also deliver
   automatically. For production workloads which must **never** start on the
   scheduled reconciler, add `mode: manual` under `delivery`. This mode keeps
   provenance and envelope verification but excludes the workload from scheduled
   and unfiltered Reconcile deliveries, including unfiltered force runs. To start
   it, explicitly dispatch **Reconcile deliveries** with the precise workload
   name after verifying its image, secrets and dependency readiness. The default
   when `mode` is omitted remains automatic.

   The image is the repository's own package, `ghcr.io/<owner>/<repository>`.
   A repository that delivers more than one workload (`nilx-one/web` delivers
   the 0x1 web client and the 0x1 API) publishes each under another package
   name of the same organization, `ghcr.io/<owner>/<package>`. The name only
   locates the image: **Reconcile deliveries** trusts it only when its
   provenance verifies for exactly the owner repository, the signer workflow
   and the branch, so another repository cannot sign for it. Workloads may
   share a package (one client image for several hosts) only when none of them
   takes secrets, because a commit has one `<sha>.secrets` envelope.

Artifact attestations are available for public repositories. A private producer
needs a plan that offers them.

## Prism platform and independent clients

Prism platform workloads and Prism client workloads have separate ownership and
delivery lifecycles. `prism-state`, `prism-hub` and `prism-ai-tts` are platform
workloads; `prism-hubot` is a client workload, not a platform dependency. Hubot
is intended to be the most feature-complete reference bot, but it is a peer of
`0x0sky/h-ua-bot` and future clients. These examples do not constitute a required
client list. See the [Prism ecosystem contract](https://github.com/aiaiaiai-org/prism/blob/master/docs/ecosystem.md#client-boundary).

Each deployed client has its own workload contract, producer, release history,
health checks and client-scoped configuration and credentials. Deploying or
stopping one client must not require redeploying Hub, another client, or shared
state. Platform health and activation must not depend on any specific client's
availability. A client may depend on the platform's documented public contracts,
not on another client's runtime.

Libraries have no independent production activation just because their source
is a separate repository. Changes to bundled components (for example Porter or
Signal in Hub, or the shared Bot library in client builds) reach production only
through a compatible, verified consumer build with updated pinned dependencies.
Dependency updates must be considered for every actual consumer, not just Hubot.

This distinction does not change a workload's existing `delivery.mode`, target,
credentials or approvals. Each workload remains governed by its own contract;
any change to delivery automation is a separately reviewed change.

## Product secrets

Infra holds only its own `SSH_*` credentials, never a product's secrets. A workload
whose contract names `runtime.secrets` receives them in an envelope the producer
publishes next to its image:

1. Its server contract publishes `spec.encryptionRecipient`, the public half of
   that Environment's `SSH_PRIVATE_KEY`. Run **Issue workload encryption
   recipient** by hand with the server name to print it. The key is public; the
   producer reads it from this repository without any credential.
2. The producer's publish workflow runs in the producer's own Environment,
   writes exactly the secret names the contract maps (one `NAME=value` per
   line), encrypts them with `age` to that recipient and pushes them as a
   one-file image (`FROM scratch`, `/secrets.age`) tagged
   `ghcr.io/<owner>/<repository>:<full commit SHA>.secrets`. It attests that
   digest with the same workflow as the image.
3. **Reconcile deliveries** resolves and verifies the envelope like the image,
   from the same signer workflow, branch and commit. A head without an envelope
   is not delivered yet.
4. **Deploy workload** pulls the envelope by digest and decrypts it only inside
   the target Environment's job. The values go to the workload's runtime
   environment and are kept nowhere in infra. The deployment record holds the
   envelope's digest, never its content.

A workload with no producer of its own, such as a database pinned by digest,
names one with `runtime.secretsFrom`. Deploy workload then takes the envelope
of that workload's last successful delivery and passes only the names this
contract maps. Without such an envelope it stops; it never falls back to the
Environment's secrets.

To rotate a secret, change it in the producer's Environment and re-run its
publish workflow for the head commit. The new envelope digest is a new delivery.
`scripts/validate-contracts.rb` rejects a delivered workload with secrets whose
server publishes no recipient.

The envelope is ciphertext in the producer's package for as long as that tag is
kept. Everything published under the old recipient becomes readable if that
server key leaks, so rotate the key and republish when that happens.

### A workload that prepares its own environment (`delivery.envelope`)

`nilxone-identity` builds its runtime environment with its producer's
`runtime.prepareEnv` script, so it cannot also map `runtime.secrets`: the deploy
script takes either `WORKLOAD_SECRET_ENV` or `WORKLOAD_SECRET_ENV_FILE`. Its
contract lists the names of the producer's envelope under `delivery.envelope`
instead:

```yaml
spec:
  delivery:
    image: ghcr.io/nilx-one/0x1-identity
    branch: master
    signerWorkflow: .github/workflows/package-identity-service.yml
    envelope:
      - TELEGRAM_BOT_TOKEN
      - ...
```

The envelope is resolved, verified and decrypted exactly like any other (steps 3
and 4 above); a head without one is not delivered yet. `prepare-identity-provider-env.rb`
then accepts only the listed provider credentials and the two public client IDs,
which travel in the envelope too, so a delivered Identity needs no
`PROVIDER_*` variable from a caller.

`NATIVE_AUTH_SECRET`, `PASSWORD_PEPPER` and `GITHUB_EVIDENCE_ENCRYPTION_KEY` are
**server-owned**. The host's `runtime.env` keeps them: the producer's
`prepare-runtime-env.sh` reuses the existing values and refuses an override.
`validate-contracts.rb` and the provider-env script both refuse them in an
envelope. Copying them into a GitHub Environment would let one wrong value lock
out every password, end every session and lose every stored GitHub token.

### A workload that makes its own secrets (`runtime.prepareEnvSecrets`)

A service that owns its secrets, such as AIS's signing key, can generate them
on the host instead of taking them from a GitHub Environment or an envelope. Its
contract names a `runtime.prepareEnv` script from the producer and sets
`runtime.prepareEnvSecrets: true`. **Deploy workload** checks out the exact
producer commit being delivered, copies that script to the host, runs it before
the container starts, enforces `0600` on the `runtime.env` it writes, and
injects that file into the container as its secret environment.

Because `runtime.env` lives in the host workload directory separately from the
service's Docker data volume and nothing backs `runtime.env` up by itself, the
producer's script must uphold three invariants:

- generate secrets **only when `runtime.env` does not exist at all**, and only
  when the workload's data volume does not exist yet either, so a lost secrets
  file beside a surviving database stops the deploy loudly;
- keep values already generated across every redeploy;
- refuse a missing, empty, or malformed value in an existing `runtime.env`
  rather than minting or replacing it: rotating a key a product's identifiers
  or password hashes derive from is damage, not a fix.

A workload that already ran elsewhere brings both with it instead: see
[`workload-state-import.md`](workload-state-import.md).

After the first deploy, the operator takes a
[recovery copy](workload-state-import.md#a-recovery-copy) with **Export workload
state**. The host seals it to a key only its owner holds, so nothing secret passes
through infra, GitHub or the registry in the open, and nothing needs rotating
there. `runtime.prepareEnvSecrets` is mutually exclusive with both
`runtime.secrets` and `delivery.envelope`, and `nilxone-identity` keeps its
injection by name.

## What still holds secrets

Infra's own server access is unchanged. `SSH_*` stays in the server
Environments and is used only inside **Deploy workload**. That is all infra
holds. Producers that still
send `repository_dispatch` with a token keep working until they migrate; after
migration, delete their token secrets.

## The 0x1 Telegram runtime

The Telegram login host (`nilx-one/core`) and `@nilxone_bot` (`nilx-one/bot`)
run on edge-dev-1 as static binaries, not images, so they have their own
workflow: **Deliver 0x1 Telegram runtime to edge-dev-1**. It follows the same
rules as above:

- only on manual dispatch, with the reviewed full Core and Bot commit SHAs,
  it checks both still match their respective `master` heads. A merge cannot
  activate a mixed gateway protocol generation. It takes the binaries only
  from the successful push run of `Full CI`
  (`full-ci.yml`) and `Rust CI` (`rust.yml`) for exactly those commits;
- `gh attestation verify` checks each binary against its repository, signer
  workflow, `refs/heads/master` and commit, on a GitHub-hosted runner;
- the release is the digest of its `SHA256SUMS`; the last one is recorded as
  a GitHub deployment in `delivery/telegram-runtime`, and a recorded release
  is not redelivered or retried without `force`;
- only then does a job in the `edge-dev-1` Environment, which alone holds the
  SSH credentials, stage the release and run
  `deploy/telegram-runtime/upgrade.sh`.

`upgrade.sh` preserves each running container's base image, network and named
volumes. For Gateway v2, it extracts only the verified public Bot ID and key
from the candidate Bot binary, strips the old Bot API token from Core's
environment, and refuses an implicit identity/key rotation. Both old
containers remain available for rollback until the new Core accepts the
candidate Bot's signed read-only HTTPS probe and both candidates pass readiness.
The old poller stops before either half changes. A failure restores the prior
pair and ingress, or reports incomplete rollback. The legacy first-activation
and repair workflows still require their own public-authority migration;
do not use them to revert a v2 deployment.

### Publishing a change to the bot or the login host

1. Open a pull request in `nilx-one/bot` or `nilx-one/core` and merge it to
   `master` once its CI is green.
2. Wait for the `master` push run of **Full CI** (bot) or **Rust CI** (core)
   to finish green. It builds and attests the binary; nothing is delivered
   before that.
3. In `aiaiaiai-org/infra`, run **Actions → Deliver 0x1 Telegram runtime to
   edge-dev-1 → Run workflow** on `master`. Enter both reviewed full commit
   SHAs; leave `force` off. Verify the pair and any migration prerequisites
   before dispatch. A changed master head requires fresh review.
4. Read the `deliver` job: each service prints `now runs … from <release>` or
   `already runs this …; left unchanged`. The run is green only if both
   services passed their readiness checks.
5. Check in Telegram: send `/login` to `@nilxone_bot`.

If the `plan` job says a head has no successful CI run yet, step 2 is not
finished: wait and run it again. If it says the release was already
delivered, edge-dev-1 already runs it. To retry a failed delivery, run it
with `force` once the cause is fixed. To roll back, revert the change in the
producer repository and publish again.
