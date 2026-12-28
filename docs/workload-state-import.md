# Workload state: import and recovery copy

A workload whose contract sets `runtime.prepareEnvSecrets: true` keeps its secrets in `runtime.env` on
its host, next to one Docker volume. When it moves from another host, both must arrive together and
before its first delivery. **Import workload state** does that once, and **Export workload state** takes
[a recovery copy](#a-recovery-copy) of both while the workload runs. Neither names a workload.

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

## A recovery copy

Once the workload runs, its state exists on one disk. **Export workload state** copies it off the host
without stopping the service. Dispatch it from `master` with the workload; the server, the volume and
the key come from the contracts. It

1. builds the exporter (`deploy/workload/export/`) on the runner and loads it on the host, where the
   next two steps happen in a container without a network;
2. copies every database in the volume through SQLite, each as one consistent snapshot, and checks it;
3. seals `runtime.env` and those copies to `spec.recoveryRecipient` in the server contract. The open
   copy exists only in that container's memory;
4. leaves nothing on the host, and keeps the ciphertext for one day as the artifact of the run, with
   its SHA-256 in the summary.

It refuses a volume that holds anything but SQLite databases, because other files can change halfway
through a copy. Everything together must fit in 1 GiB. A database in WAL mode takes writes all the
while. In any other mode they wait until it is copied, and after a crash the service must open its
database again before a copy.

This repository is public, so anybody signed in to GitHub can download the artifact on that day. Only
the recovery key protects it:

- its owner makes it on their own device:
  `ssh-keygen -t ed25519 -a 100 -C 'workload state recovery' -f ~/.ssh/workload-state-recovery`;
- a reviewed change of the server contract publishes the public half. The private half goes to no server
  and nowhere in GitHub. Keep a second copy of it elsewhere: without it no recovery copy opens;
- a new key opens only the copies made after it.

After each run download the artifact, compare the hash, store the file outside GitHub and prove that it
opens. It must list `runtime.env` and the databases under `data/`:

```sh
age --decrypt --identity ~/.ssh/workload-state-recovery <file>.age | tar -tvf -
```

A copy is as old as its run, and nothing schedules one. Take one after the first delivery and before
every change that touches the state.

### Restoring it

It is the archive described above, sealed to another key. Its owner seals it again, to the
`encryptionRecipient` of the server it goes to:

```sh
age --decrypt --identity ~/.ssh/workload-state-recovery <file>.age |
  age --encrypt --recipient '<encryptionRecipient>' >state.age
```

Then put `state.age` at an HTTPS address that answers without a redirect or a query, and run **Import
workload state** with it and its SHA-256. The import refuses a host that still has the workload's
container, runtime file or volume; removing those is a decision of its own.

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

Keep the old volume and variables until step 8 passes and a [recovery copy](#a-recovery-copy) opens.
Do not start the old service again: two live copies of one identity store diverge.

<!-- © 2026 aiaiaiai · aiaiaiai.org -->
