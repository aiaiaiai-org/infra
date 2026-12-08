<!-- © 2026 aiaiaiai · aiaiaiai.org -->

# Producer jobs

A repository can ask infra to run **a fixed command that a workload contract declares** inside that
workload's container, with its own input on stdin, and read the result back. It needs no credential
for infra, and infra names no requester: who may ask for what is data in the reviewed contract. It is
the write-side sibling of [Producer diagnostics](producer-diagnostics.md): infra only delivers the
request into the container, the workload decides what it means.

## Declaring a job

```yaml
spec:
  jobs:
    notify:                          # job name, [a-z0-9-]
      command: [bin/notify, --send]  # fixed words; the request cannot change them
      arguments:                     # optional; every declared argument is required
        audience: [admins, everyone] # each becomes `--audience VALUE`, VALUE from this list
      input:                         # optional; without it the job reads no stdin
        maxBytes: 32768              # at most 32768
      requesters:                    # repositories whose default branch may ask
        - example/requester
```

Command words and values are plain words (`[A-Za-z0-9_.:/=-]`, a value never starts with `-`), so
the command line needs no quoting on the server. `scripts/validate-contracts.rb` enforces the shape
(through `scripts/lib/producer_jobs.rb`); only container workloads on exactly one live server run jobs.

## Round trip

1. **The requester asks.** A workflow in the requester creates a GitHub deployment in its own
   repository, environment `jobs/run`, on its default branch, using its own `GITHUB_TOKEN`
   (`deployments: write`), with
   `payload: {"workload": W, "job": J, "arguments": {...}, "input": "..."}`. `arguments` and `input`
   are present exactly when the job declares them; `input` is a UTF-8 string within `maxBytes`.
2. **Infra plans.** **Relay jobs** is scheduled every 15 minutes and runs on dispatch. GitHub runs
   schedules best-effort, in practice often hours apart, so a request stays valid for 12 hours;
   dispatching **Relay jobs** (with the requester repository) runs it at once. `scripts/plan-jobs.rb` takes a
   request only if the contract of `W` declares `J` with this requester, the arguments are exactly the
   declared ones with allowed values, the input fits, the deployment is on the default branch and at most
   12 hours old, and infra has not already recorded it in its own `jobs/<owner>-<repo>` environment. At
   most five requests are planned per run, and they run one at a time. Anything else is ignored.
3. **Infra runs it.** **Run job** first records the request as a deployment of its own, so it runs at
   most once. It then reads the input from the requester's deployment (whose payload cannot change)
   and checks it against the digest the planner saw. Over SSH, in the server's GitHub Environment, it
   runs `docker exec -i W <command> --name value…` with the input on stdin. Finally it settles the
   record as `success` (exit 0) or `failure`, with the run as `log_url`.
4. **The requester reads the answer.** From infra's public API: the `jobs/<owner>-<repo>` deployment
   whose `payload.request` is its request id gives the run (`log_url`) and the final state. The run job's
   check run carries one `notice` annotation titled `job request=ID exit=CODE`, whose message is the
   job's stdout (first 4 KiB). No token is needed.

## What it never does

- It never runs a word the contract does not contain: a request picks a job and argument values from
  the contract's lists, and only adds stdin.
- It never shows stderr, only its line count. **Stdout is public**: a job must print only what may be
  read by anyone, such as counts.
- It adds **no secret**: it uses the existing `SSH_*` credentials of the target server's GitHub
  Environment and the workflow's `GITHUB_TOKEN`. The command runs with the container's own environment.
- It does not retry, and a request older than 12 hours is dropped. A request whose run failed is
  settled `failure`; ask again with a new deployment, and make the job idempotent if a repeat must not
  act twice.

## Onboarding a job

1. Add the job to the workload contract and name the requester (a reviewed change here).
2. Ship the command in the workload's image and deploy it.
3. Add a requester workflow that creates the request deployment and reads the answer back as above.
4. Wait for the next relay run (up to 12 hours), or dispatch **Relay jobs** with the requester repository.
