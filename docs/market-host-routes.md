# Market host routes

`0xda-market.nilx.one` is one host with one route table, owned by `deploy/edge/Caddyfile`:

| Path | Served by |
| --- | --- |
| `/bot/*` | `market-bot-production` (the prefix is stripped: `/bot/telegram/webhook` is `/telegram/webhook`) |
| `/bot-test/*` | `market-bot-development` |
| `/`, assets, point pages | `nilxone-web` (BusinessBond) |
| everything else, including the Market API | `market-api-production` |

`/bot` and `/bot-test` are reserved. The bots own them; BusinessBond and the Market API do not read or write under
them, and the bots set no host-wide cookie (the Mini App is authorised by Telegram's signed init data). A bot
learns its public address only from its own `PUBLIC_URL` (`https://0xda-market.nilx.one/bot`).

`scripts/check-market-host-routes.rb` runs in CI and fails when

- a bot prefix is not routed by its own `handle_path` to its upstream;
- any other route or matcher claims `/bot` or `/bot-test` (`/botanica` is not a claim);
- a broader `handle` comes before the bot routes (Caddy tries them in file order, so it would swallow them).

After a deploy, `deploy/edge/check-public.sh` probes `/bot/health` and `/bot-test/health` on the public host.

## market.nilx.one

`market.nilx.one` is Market's own site on edge-dev-1 (`contracts/edges/aiaiaiai-dev-edge.yaml`), written by
`deploy/aiaiaiai-edge-dev-1/route-market-production.sh`:

| Path | Served by |
| --- | --- |
| `/bot/*` | `market-bot-production` (prefix stripped) |
| `/bot` | `308` to `/bot/` with the query kept: a messenger's sign-in address is `/bot?provider=<name>` |
| `/api/*` | `market-api-production` (prefix stripped: `/api/v1/products` is `/v1/products`) |
| `/`, everything else | `market-web-production` (`0xda-market/web`: the site and its aiaiaiai AIS sign-in; its session lives under `/auth/`, never `/api/`) |

Workloads reach Core by its private alias, never through `/api/`. Activation replaces only the one earlier
reviewed block (Core at the root) and probes `/health`, `/api/health` and `/bot/health`; any other existing block
stops it. `scripts/test-market-web-production-contract.rb` checks the contracts, the edge routes and the block.
