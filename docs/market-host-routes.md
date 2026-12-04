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

`deploy/aiaiaiai-edge-dev-1/route-market-production.sh` writes a separate `market.nilx.one` site that also gives `/bot/*`
to `market-bot-production`. It is not checked by this rule and is not the address the bot is registered under.
