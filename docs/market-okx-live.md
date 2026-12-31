# OKX live spot worker on edge-dev-1

`market-okx-live` runs the live worker of `0xda-market/telegram-bot` (`live/README.md` there). It trades
BTC/USDT spot with **real funds** of one owner. It has no port and no route: `1927` is the required
placeholder. Merging this contract starts nothing. Delivery is manual, and the bot keeps the feature off
until `OKX_LIVE_ENABLED=yes` is added to its contract in a separate change.

| Holder | What it has |
| --- | --- |
| `market-okx-live` | the OKX key, `market-okx-live-state` (SQLite and its lock), the socket |
| `market-bot-production` | the socket, mounted read-only; no OKX key and no state |

No other workload may mount either volume. `LIVE_CAP_USDT` caps the transfers, buys and sells requested in
24 hours, all added up. It is not a loss limit, and a stop is exempt from it.

## Before activation

1. The owner creates a dedicated OKX sub-account in Spot mode with borrowing off, and puts only the funds at
   risk into it. A stop sells and returns everything that its Trading account holds.
2. The owner creates an API key of that sub-account with Read and Trade only, never Withdraw, bound to the
   server's outbound address. The expected one is `publicAddress` in `contracts/servers/edge-dev-1.yaml`;
   confirm it from a container on the server first. The worker refuses to start on any other permission set.
3. In the `production` Environment of `0xda-market/telegram-bot` the owner sets `LIVE_CHAT`, `LIVE_UID`,
   `LIVE_KEY`, `LIVE_SECRET` and `LIVE_PASSPHRASE`. They never enter this repository or a chat.
4. With release authorization, run **Publish OKX live worker** on the verified `master`.
5. With deployment authorization, dispatch **Reconcile deliveries** with `workload=market-okx-live`. It
   verifies the provenance of the image and of its envelope.
6. Confirm Docker health. A worker that OKX refuses at start exits and restarts, so read its log.
7. Only then turn the bot on in a separate change to `market-bot-production`: `OKX_LIVE_ENABLED=yes` and the
   owner's chat. That chat is personal data and must not be written into this public repository.

## Operate

- **Stop trading** with the stop button in the Mini App, or directly in OKX. Stopping the container does not
  close a holding.
- **Never** run a second instance, reset the state volume or change its owner. An unresolved request blocks
  new ones across restarts by design; resolve it as `live/README.md` describes.
- **Revoke access** by deleting the key in OKX. That works even when the server does not answer.
- **Roll back** only to an earlier verified digest with **Deploy workload**, with the same volumes and after
  checking OKX for open requests.
