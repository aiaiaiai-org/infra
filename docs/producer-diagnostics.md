<!-- © 2026 aiaiaiai · aiaiaiai.org -->

# Producer diagnostics

A producer can ask infra for a **read-only summary of its own workloads' logs** and read the answer
back, with no credential for infra and without infra naming the producer. It is the pull-based sibling
of [Automatic delivery](automatic-delivery.md): infra reads public state of the producer, the producer
reads public state of infra.

## Round trip

1. **The producer asks.** A workflow in the producer creates a GitHub deployment in its own repository,
   environment `diagnostics/logs`, with `payload: {"hours": N}` (1-168) on its default branch, using its
   own `GITHUB_TOKEN` (`deployments: write`). Creating it needs write access to the producer.
2. **Infra plans.** **Relay diagnostics** runs every 15 minutes and on dispatch.
   `scripts/plan-diagnostics.rb` takes a request only if all of this holds:
   - a workload contract with `metadata.owner` equal to the producer opts in with
     `spec.diagnostics.logs: true`, on exactly one live server;
   - the deployment's `ref` is the producer's default branch, it is at most an hour old, and its payload is
     exactly `{"hours": N}`;
   - infra has not already recorded that request for that server in its own
     `diagnostics/<owner>-<repo>` environment.
   At most five requests are planned per run. Anything else is ignored, not guessed at.
3. **Infra answers.** **Diagnose workloads** records the request as a deployment of its own, runs
   `scripts/summarize-container-logs.sh` over SSH in the server's GitHub Environment, and settles the
   record `success` or `failure` with the run as `log_url`. The server's `SSH_*` credentials stay where
   they already are.
4. **The producer reads the answer.** From infra's public API: the `diagnostics/<owner>-<repo>`
   deployment whose `payload.request` is its request id gives the run (`log_url`); the run's
   `collect` job check run carries the summary as `notice` annotations
   (`GET /repos/aiaiaiai-org/infra/check-runs/{job_id}/annotations`). No token is needed.

## What it never does

- It never prints a log line. The remote script extracts a fixed vocabulary of tokens with `grep -o`
  (rate limits, `HTTP NNN`, `<word>_code_NNN`, reconnects, timeouts, unavailable, failed) and prints
  counts per container and per UTC hour, plus container state and restart count. A payload, identifier or
  secret a service happens to log cannot reach the workflow log.
- It reads only containers whose contracts opt in, named by the contract, never by the request. The
  request carries only a number of hours.
- It does not deploy, restart, mutate or order anything, and it adds **no secret**: it uses the existing
  `SSH_*` credentials of the target server's GitHub Environment and the workflow's `GITHUB_TOKEN`.

## What this makes public

The summary is published as annotations of a run in this public repository: counts of those tokens,
container names, restart counts and start times. Opt a workload in only if that is acceptable.

## Onboarding a producer

1. Add `spec.diagnostics: {logs: true}` to the workload contracts that may be summarized
   (`scripts/validate-contracts.rb` enforces the shape).
2. Add a producer workflow that creates the request deployment and reads the answer back as above.
3. Wait for the next relay run, or dispatch **Relay diagnostics** with the producer repository.

A request not answered within an hour is dropped; ask again.
