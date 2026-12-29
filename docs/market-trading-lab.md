<!-- © 2026 aiaiaiai · aiaiaiai.org -->

# Trading Lab private deployment

Workloads: `market-trading-lab` (production, port `1927`) and `market-trading-lab-development` (legacy test, port `1703`, manual only). Application owner: [`0xda-market/trading-lab`](https://github.com/0xda-market/trading-lab).

The production workload runs on `edge-dev-1`, on the private `nilx-candidate` Docker network, alias `market-trading-lab`, port `1927`. No edge host, public DNS name or public route is allocated. Production keeps its research history in Market's database (below); development has none.

```text
Telegram Mini App → market-bot-production → http://market-trading-lab:1927/v1/paper/replays
                                            (private Docker network)
```

The bot validates Telegram initData and resolves a Market Core user before calling Trading Lab. Trading Lab accepts **paper replay only** and authenticates the bot using a shared bearer token. There is no live trading, exchange order API, wallet access, settlement authority or production balance.

## Secret ownership

- Production: `0xda-market/core`, Environment `production`, holds `TRADING_LAB_SERVICE_TOKEN`. Trading Lab is part of production Market and owns no production secret (below).
- Development: `0xda-market/trading-lab`, Environment `development`, holds `TRADING_LAB_SERVICE_TOKEN`.
- `0xda-market/telegram-bot`, Environment `production`: `TRADING_LAB_TOKEN` with the **same** random value.
- The bot's nonsecret configuration is `TRADING_LAB_ORIGIN=http://market-trading-lab:1927`, accepted only as the specifically allowlisted Docker host.

Core and the bot own their production secrets and publish only age-encrypted envelopes to the `edge-dev-1` encryption recipient. Infra owns `SSH_*`, placement, activation and rollback. Trading Lab publishes no production envelope.

Trading Lab holds **no infra token**. Its package `ghcr.io/0xda-market/trading-lab` is public, so infra pulls images and envelopes without registry credentials. GHCR cannot grant a package to a repository of another organization. No server SSH key enters the product repository.

The `market-bot-production` contract has its own production envelope and delivery. Its reconciler waits for the current Core, Trading Lab and WebApp revisions to have successful delivery records.

## Release gate

1. Merge reviewed application and infra changes only after exact-head CI and pre-activation validation.
2. Trading Lab publishes its attested production image at `:production-<sha>` after successful current-master push Full CI.
3. Infra resolves the exact production tag, verifies provenance, and uses the current successful Core delivery's verified envelope, restricted to the consumer's existing secret mapping. See the activation order below.
4. The bot follows only after current Core, Trading Lab and WebApp deliveries have succeeded.

Approval of the automatic delivery contract authorizes the ongoing verified reconciler. Manual recovery or forced redelivery requires explicit authorization.

## Development delivery

`market-trading-lab-development` is legacy manual-only on the retired server and must not be scheduled.
A manually dispatched trading-lab `ci.yml` publish job can push
`ghcr.io/0xda-market/trading-lab:<sha>` and the envelope `:<sha>.secrets`. The envelope holds
`TRADING_LAB_SERVICE_TOKEN` from the trading-lab `development` Environment, encrypted to the
`edge-prod-1` `encryptionRecipient`. Both are attested by that job. The package is public;
infra verifies the attestations, not registry access.

The development bot (`market-bot-test`) reaches it at
`TRADING_LAB_ORIGIN=http://market-trading-lab-development:1703` with `TRADING_LAB_TOKEN`
(the same value) in its own secret envelope.

## Research database (production only)

Trading Lab is part of production Market and runs on its capacity. It has no database, role or password of its own: it connects to Market's database with Core's credentials and keeps its tables in its own schema, `trading_lab`, inside the `market` database. Core's migrations use the `market` schema and never touch it; Trading Lab's migrations stay in `trading_lab`.

```text
market-api-production ── envelope ─┬─> market-trading-lab              TRADING_LAB_SERVICE_TOKEN, TRADING_LAB_DATABASE_URL
                                    ├─> market-trading-lab-okx-collector TRADING_LAB_DATABASE_URL
                                    ├─> market-trading-lab-lead-watcher  TRADING_LAB_DATABASE_URL
                                    └─> market-trading-lab-lead-screener TRADING_LAB_DATABASE_URL
                                          │
                                          └─> market-postgres-production:1927/market, schema trading_lab
market-trading-lab-development            no database
```

- **Secrets come from Core.** Both Trading Lab workloads use `runtime.secretsFrom: market-api-production`. Deploy workload takes the envelope of Core's last successful delivery and passes only the names each contract maps: the service gets `TRADING_LAB_SERVICE_TOKEN` and `MARKET_DATABASE_URL` as `TRADING_LAB_DATABASE_URL`; the collector gets only the URL. Core's publish seals `TRADING_LAB_SERVICE_TOKEN` because `market-api-production` maps it, which `secretsFrom` requires.
- **Trust.** Trading Lab code runs with Market's database role and could, through a bug, reach Market data. That is the price of not separating it from Core. Its schema separation keeps the two migration histories apart; it is not an access boundary.
- **Production only.** `market-trading-lab-development` is legacy manual-only and migrates at boot; given a database it would migrate production data with unreleased code. It keeps simulating without history.
- **Lead position watcher.** `market-trading-lab-lead-watcher` runs the same release image with `bin/trading-lab watch-leaders`: it reads the public OKX lead trader endpoints for the traders listed in `TRADING_LAB_WATCH_LEADERS` (public OKX unique codes in its contract, not a secret) and writes openings and disappearances, with the lag at which it saw them, to the research database. It has no listener, no key, no service token and sends no notification. Run exactly one instance: event ids are a sequence, not commit order. Its delivery waits for the current Trading Lab delivery, like the collector's. Editing the list redeploys the watcher even when the image and secret envelope are unchanged. To stop the watcher, keep the contract and set `TRADING_LAB_WATCH_LEADERS=` to an empty value. Reconciliation stops the existing container without requiring Trading Lab or its image, and saves a successful stop record. A nonempty list enables the watcher again. Keep the contract until the stop is confirmed if the workload is being retired.
- **Lead screener.** `market-trading-lab-lead-screener` runs the release image with `bin/trading-lab screen-leaders`: once a day it replays the recent closed positions of the OKX leaderboard's first 50 traders as a follower would have copied them (public endpoints only, paper only) and writes the screening to the research database; the watcher then also follows the 10 best traders of the latest screening. A screening takes about 10–15 minutes and starts again at every restart. No listener, no key, no service token, no setting; its delivery waits for the current Trading Lab delivery, like the collector's.
- **Collectors.** `market-trading-lab-okx-collector` runs the release image with `bin/trading-lab collect-okx`: read-only public OKX tickers, no listener, health is the process staying up. A Telegram collector joins once a channel list is chosen, as its own contract with `TRADING_LAB_TELEGRAM_CHANNELS` and the same `secretsFrom`.
- **BTC paper capture.** `market-trading-lab-quant` runs the release image with `bin/trading-lab capture-quant`: it records BTC five-minute windows from the public OKX index and public Polymarket data to its own volume. No listener, key, secret, database or order. Its delivery is manual, so a Trading Lab release does not restart it. To update it, dispatch **Reconcile deliveries** with `workload=market-trading-lab-quant`; that restart loses the windows in progress. It records about 0.5 GB a week and does not stop by itself. To end it, stop the container on the server and remove the contract; the volume stays until it is deleted by hand. The `quant-report` job prints the paper totals, requested by Trading Lab's *Request quant report* workflow. `market-trading-lab` mounts the same volume read-only and serves the scored windows privately at `GET /v1/paper/quant`.
- **Growth.** The OKX collector writes about 345,000 rows a day at its defaults. There is no retention yet; watch the volume's disk on edge-dev-1.
- **Backups.** Market's backup (`docs/market-postgres-production.md`, step 3) is a dump of the `market` database, so it covers the `trading_lab` schema too; its restore test must include it.

### Activate and verify the BTC paper mount

A volume-only contract change does not trigger delivery of `market-trading-lab`.
The reconciler can skip an already delivered image even when the mount is missing.

1. After merge, check the running service image on `edge-dev-1` against the verified
   release containing 0xda-market/trading-lab#98. Inspect both running containers
   with `docker inspect --format '{{json .Mounts}}' <container>`. At `/var/lib/quant`
   both must show the named volume `market-trading-lab-quant`, with `RW=false` on
   the service and `RW=true` on the capture.
2. If the service was delivered before the contract and lacks the read-only mount,
   obtain redelivery approval and dispatch **Reconcile deliveries** with
   `workload=market-trading-lab` and `force=true`. Wait for success and repeat
   step 1. Never force or restart `market-trading-lab-quant` for this change.
3. Once the capture has an accepted window, check that UID 10001 in the service
   can read its `/var/lib/quant/<epoch>/row.jsonl`. From the private network, call
   `GET /v1/paper/quant` with the service bearer token. Keep the token out of logs.
   After scoring catches up, require HTTP 200, `complete=true` and
   `windows.recorded > 0`. Check that new accepted windows advance the results.
   Until an accepted window exists, the data check is pending even if health is green.

### Production activation order (automatic after contract approval)

1. **Market first.** The scheduled reconciler updates the running production Core from attested images. Bootstrap `market-postgres-production`, verify an encrypted off-host backup and isolated restore, then explicitly dispatch **Reconcile deliveries** for `workload=market-api-production` and verify successful Core delivery. Although the Trading Lab consumer contracts are valid with this staged producer, their `secretsFrom` resolution fails closed until the producer has a successful delivery record.
2. **Token.** `TRADING_LAB_SERVICE_TOKEN` is in Core's production Environment (at least 32 bytes) and a Core delivery has sealed it. The production Telegram bot's `TRADING_LAB_TOKEN` carries the same value.
3. **Release.** Trading Lab's *Publish Trading Lab production release* publishes only the attested `production-<sha>` image after successful push Full CI on current `master`.
4. **Activate.** Reconcile deliveries verifies the exact production tag and signer and uses the current successfully delivered Core envelope; it activates `market-trading-lab`, then the collector. Bot delivery waits for current Core, WebApp and Trading Lab revisions. Manual recovery still uses Deploy workload with the printed digest, leaving `secrets_image` empty for the Core envelope. The service migrates `trading_lab` at boot. Verify `/health` and, from a disposable client on `nilx-candidate`, that `trading_lab.market_stream_sessions` gains an open session.
