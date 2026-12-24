<!-- © 2026 aiaiaiai · aiaiaiai.org -->

# Poetry.lol on edge-dev-1

This change prepares a separate reader workload on the existing nilx-candidate network. It neither publishes the reader image nor changes the live ingress. Use the existing Deploy workload workflow with a verified, attested image digest from 0x0sky/poetry.lol. No delivery block is configured, so Reconcile deliveries cannot automatically activate it.

## DNS and TLS

The active server contract names 158.220.74.54 as the public address. After confirming the address at activation time, add A records for poetry.lol and kyiv-syntax.poetry.lol pointing there. Keep other DNS records intact and use DNS-only during initial Caddy certificate validation. Do not add an AAAA record without a verified IPv6 address.

The publisher hostname with a hyphen is the initial HTTPS address. The requested kyiv_syntax spelling remains a product alias; a publicly trusted certificate for the literal underscore hostname must not be assumed. Enable it only after verifying DNS, wildcard TLS and browser compatibility separately.

## Deploy and route

1. Verify the exact image digest and its provenance from the product's manual Publish reader image workflow. Grant infra package read access if needed. Run Deploy workload for poetry-lol using that digest after explicit deployment authorization. The named volume poetry-lol-data holds reader SQLite data; preserve it across releases.
2. From the existing managed ingress, verify http://poetry-lol:1927/healthz on nilx-candidate. Never start another public Caddy.
3. Once both DNS names resolve correctly, stage deploy/poetry-lol/poetry.Caddyfile alongside the live Caddyfile. The existing Caddyfile is the base, not the checked-in partial snapshot. Validate the appended candidate with the running ingress image before reload. Reject duplicate hosts, preserve all existing host blocks byte for byte, and retain a backup.
4. Activate only when authorized, using the reviewed fragment. Confirm HTTPS /healthz, /eksandr/poems/1703, /style.css on the main host, the publisher catalogue and its CSS on the publisher host, and existing nilx.one health. Restore the previous configuration on failure.
5. The reader starts with the public prologue only. Account sign-in requires a registered AIS client; payments and full manuscript remain disabled. Back up the data volume before enabling paid access. Separate work is required for the private manuscript mount and payment provider.

The candidate route is also present in deploy/nilx-public-edge/Caddyfile for CI validation; merging this PR never modifies the VPS.
