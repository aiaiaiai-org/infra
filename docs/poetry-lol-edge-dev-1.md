<!-- © 2026 aiaiaiai · aiaiaiai.org -->

# Poetry.lol on edge-dev-1

This change prepares a separate reader workload on the existing nilx-candidate network. It neither publishes the reader image nor changes the live ingress. Use the existing Deploy workload workflow with a verified, attested image digest from 0x0sky/poetry.lol. No delivery block is configured, so Reconcile deliveries cannot automatically activate it.

## DNS and TLS

The active server contract names 158.220.74.54 as the public address. After confirming the address at activation time, add DNS-only A records for the apex (`@`) and wildcard (`*`) pointing there. No per-publisher DNS record or separate Caddy site block is necessary. An existing explicit `www` A/AAAA/CNAME may override the wildcard: replace only the obsolete explicit `www` record at the authorized DNS cutover, or point it at edge-dev-1. Verify actual resolution before activation. Keep other DNS records intact and use DNS-only during initial Caddy certificate validation. Do not add an AAAA record without a verified IPv6 address.

Follow the nilx.one wildcard Caddy pattern: the apex and `*.poetry.lol` proxy to the same reader, retaining Host. The reader resolves registered publishers; unknown subdomains return 404. The canonical publisher hostname is `ks.poetry.lol`. The application catalog returns a permanent 308 redirect from `kyiv_syntax.poetry.lol`, `kyiv-syntax.poetry.lol` and `kyiv-synantax.poetry.lol` to the canonical host, preserving the request URI. The reader also redirects `www.poetry.lol` to the apex. Caddy forwards all wildcard hosts without publisher-specific rules. The initial workload contract sets PRESS_LIVE=0. Once route activation and trusted HTTPS verification succeed, submit a separate reviewed contract change to PRESS_LIVE=1 and redeploy the verified image; only then does the apex publisher page redirect and move into the publisher-host sitemap.

Wildcard certificates require DNS-01. The existing managed ingress adoption procedure uses stock Caddy, so first verify the actual listener has the Cloudflare DNS module (the repository's deploy/edge/Dockerfile builds it) and a securely provisioned CF_API_TOKEN scoped to the poetry.lol DNS zone (zone read and DNS edit). Do not replace the shared listener or alter its credentials as part of this route workflow; an authorized ingress upgrade is a prerequisite if they are absent. Never pass the token as a workflow input or print it.

## Deploy and route

1. Verify the exact image digest and its provenance from the product's manual Publish reader image workflow. Grant infra package read access if needed. Run Deploy workload for poetry-lol using that digest after explicit deployment authorization. The named volume poetry-lol-data holds reader SQLite data; preserve it across releases.
2. From the existing managed ingress, verify http://poetry-lol:1927/healthz on nilx-candidate. Never start another public Caddy.
3. Run **Validate or activate poetry.lol routes** from master with operation validate. It validates the appended candidate against the existing ingress binary/environment without changing the live Caddyfile. Missing DNS module or credential fails validation.
4. Once the apex, publisher aliases and a wildcard probe resolve to edge-dev-1 and the workload is healthy, run the same workflow with operation activate and confirmation ACTIVATE POETRY, only after explicit authorization. It checks the apex, the still-active apex publisher fallback, canonical publisher and CSS, each publisher alias and `www` returning 308 with the expected Location, a 404 for an unknown subdomain, and existing nilx.one health. A failed activation restores the previous configuration if no concurrent change occurred. It retains a timestamped backup for manual recovery.
5. The reader starts with the public prologue only. Account sign-in requires a registered AIS client; payments and full manuscript remain disabled. Back up the data volume before enabling paid access. Separate work is required for the private manuscript mount and payment provider.

The single route source is deploy/poetry-lol/poetry.Caddyfile. CI composes it with deploy/nilx-public-edge/Caddyfile and validates it with the Cloudflare-enabled Caddy build. Merging this PR never modifies the VPS.
