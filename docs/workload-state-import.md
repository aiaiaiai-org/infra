# Workload state import

A workload whose contract sets `runtime.prepareEnvSecrets: true` keeps its secrets in `runtime.env` on
its host, next to one Docker volume. When it moves from another host, both must arrive together and
before its first delivery. **Import workload state** does that once. Nothing in it names a workload.

## The archive

The producer seals a tar to the target's public key, `spec.encryptionRecipient` in its server contract:

- `runtime.env`: the secret environment, in the form the producer's `runtime.prepareEnv` script accepts;
- `data/`: the contents of the volume, with the numeric owner the service runs as.

It publishes the ciphertext at an HTTPS address and prints its SHA-256 in its own log.

## The run

Dispatch the workflow from `master` with the workload, the address, the hash and `IMPORT`. It

1. takes the server and the volume from the contract;
2. downloads the ciphertext and compares the hash, which is what authenticates the sender: anybody
   can encrypt to a public key;
3. opens it with the server's key in one pipe to the host. The plaintext passes through the runner's
   memory and is never in a file, a log or an artifact there;
4. on the host, `deploy/workload/import-state.sh` refuses a host that already has the workload's
   container, runtime file or volume, creates both, and removes them if anything fails.

It starts nothing. The next step is a normal delivery, whose `prepareEnv` script checks the secrets.

## Moving the identity service (4x-ais)

Each step that changes a server or DNS needs its own explicit approval.

1. Grant `aiaiaiai-org/infra` Read on the package `ghcr.io/aiaiaiai-org/4x-ais`.
2. Run the exporter in the old service's place (`docs/runtime.md` there) and note the hash, the number
   of identities and the signing key `x` from its log.
3. **Import workload state** for `4x-ais`.
4. **Reconcile deliveries** for `4x-ais`. It checks `/healthz` inside the server's network.
5. **Route edge site on edge-dev-1**, `validate`, for `auth.aiaiaiai.org`.
6. Point `auth.aiaiaiai.org` at the server: an `A` record, DNS only. The ingress can obtain the
   certificate only once the name resolves to it, so this comes before activation.
7. **Route edge site on edge-dev-1**, `activate`. If HTTPS does not pass it restores the ingress.
8. Compare `x` in `https://auth.aiaiaiai.org/.well-known/jwks.json` with step 2 and prove a sign-in.

Keep the old volume and variables until step 8 passes and `runtime.env` with the database has an
off-host copy. Do not start the old service again: two live copies of one identity store diverge.

<!-- © 2026 aiaiaiai · aiaiaiai.org -->
