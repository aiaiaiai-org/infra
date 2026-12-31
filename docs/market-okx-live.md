# OKX live spot worker on edge-dev-1

`market-okx-live` runs the live worker of `0xda-market/telegram-bot` (`live/README.md` there). It trades
BTC/USDT spot with **real funds** of one owner. It has no port and no route: `1927` is the required
placeholder. The scheduled reconciler skips this manual workload. A named deployment starts a real
worker with `LIVE_ENABLED=yes` and a 50 USDT rolling cap. Treat that dispatch as a live deployment.
The production bot has no live mount, credentials or settings in this change.

Only the worker mounts `market-okx-live-state` (SQLite and its lock) and `market-okx-live-ipc` (the socket).
A read-only mount still permits commands over the socket. Grant that capability only at activation.
`LIVE_CAP_USDT` counts requested transfers, buys and sells over 24 hours, including failed attempts.
The cap does not bound losses. A confirmed stop is exempt.

## Before deployment

1. Verify that the bot repository's default branch contains the manual workflow
   `.github/workflows/publish-okx-live.yml` and that the live image includes its socket HEALTHCHECK.
   The placeholder port cannot establish readiness. Wait for a successful producer CI run on the exact
   commit to publish. Confirm the account owner approved the cap and account scope.
2. The owner creates a dedicated OKX sub-account in Spot mode with borrowing off, and puts only the funds at
   risk into it. A stop attempts to sell all available BTC and return available USDT to Funding.
3. The owner creates an API key of that sub-account with Read and Trade only, never Withdraw, bound to the
   server's outbound address. The expected one is `publicAddress` in `contracts/servers/edge-dev-1.yaml`;
   confirm it from a container on the server first. The worker refuses to start on any other permission set.
4. In the `production` Environment of `0xda-market/telegram-bot` the owner sets `LIVE_CHAT`, `LIVE_UID`,
   `LIVE_KEY`, `LIVE_SECRET` and `LIVE_PASSPHRASE`. They never enter this repository or a chat.
5. With release authorization, run **Publish OKX live worker** on the verified `master`.
6. With deployment authorization, dispatch **Reconcile deliveries** with `workload=market-okx-live`. It
   verifies the provenance of the image and of its envelope.
7. Confirm Docker health. A worker that OKX refuses at start exits and restarts, so read its log.

## Separate bot activation

Obtain explicit approval before enabling live actions. Coordinate the bot producer and infra changes
because the production bot reconciles automatically. Include the same owner ID as `LIVE_CHAT` in
the bot producer's encrypted production envelope and map it as `OKX_LIVE_CHAT=LIVE_CHAT` in
`runtime.secrets`. Never commit its value. Keep the OKX credentials and state exclusive to the worker.

Grant only the production bot `market-okx-live-ipc:/run/live:ro`, set
`OKX_LIVE_SOCKET=/run/live/worker.sock` and `OKX_LIVE_ENABLED=yes`, and update the isolation tests
to allow only those inputs. Verify matching container UIDs, socket connectivity and owner binding
without sending an order or moving funds.

## Operate

- **Pause automation** by disabling bot access and checking pending requests directly in OKX.
  Stopping the container leaves holdings intact. The Mini App stop explicitly sells available BTC
  without a price floor and moves available USDT to Funding. It requires separate owner confirmation.
- **Never** run a second instance, reset the state volume or change its owner. An unresolved request blocks
  new ones across restarts by design; resolve it as `live/README.md` describes.
- **Revoke access** by deleting the key in OKX. That works even when the server does not answer.
- **Roll back** only to an earlier verified digest with **Deploy workload**, with the same volumes and after
  checking OKX for open requests.
