# Edge sites from contracts

A public host on edge-dev-1's managed ingress is described only by contracts. A new client adds yaml; no
script, test list or planner case names it.

## What a client adds

1. **Workload contract** in `contracts/services/<name>.yaml`:
   - `spec.placement.target: edge-dev-1`: the server it belongs on. The validator refuses a workload that a
     server lists but whose contract names another server (or, without the field, whose owner belongs on
     another edge), so moving a workload changes both contracts on purpose.
   - `spec.delivery.after: [...]`: workloads whose current release must be delivered first. A secret donor
     (`runtime.secretsFrom`) is always waited for. The validator refuses unknown names, names without
     delivery, a workload after itself, and cycles.
2. **Server list**: the name in `contracts/servers/edge-dev-1.yaml` `spec.workloads`.
3. **Routes**: entries in `contracts/edges/aiaiaiai-dev-edge.yaml` with `host`, `pathPrefix`, `stripPrefix`,
   `upstream`, `health`, and optionally `redirectBare: true` (a bare `/x` answers 308 to `/x/` with its
   query, for addresses such as `/bot?provider=telegram`).

## Activation

Dispatch **Route edge site on edge-dev-1** with the host: `validate` changes nothing, `activate` needs its
confirmation word. A new host's DNS must already resolve to the server, or it cannot obtain a certificate
and the activation is rolled back. The workflow runs:

```sh
ruby scripts/render-edge-site.rb aiaiaiai-dev-edge <host> > <host>.site
# on edge-dev-1, as deploy:
bash route-site.sh validate <host>.site
bash route-site.sh activate <host>.site
```

The site file starts with `#@` directives (host, upstreams with their health paths, public probes), then the
Caddy block. Longer prefixes come first and the root last; a stripped prefix is `handle_path`, a kept one
`handle`.

`route-site.sh`:

- checks every upstream from inside the ingress before anything changes;
- appends the block for a host the ingress does not serve yet;
- leaves a block that differs only in comments and blank lines alone (no write, no reload);
- replaces an existing block only when every `reverse_proxy` in it is one of the host's own upstreams, and
  refuses any other block, or a site label that serves the host together with others;
- after the reload requires every other host that answered before to answer still, and the host's probes to
  pass, or restores the previous configuration.

`scripts/test-edge-site.rb` renders a made-up tenth client and the real `market.nilx.one`;
`scripts/test-route-site.sh` runs the real script against a stubbed edge-dev-1.
