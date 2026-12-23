# OKX demo execution on edge-dev-1

The production Telegram bot and production AIS serve one authorized private chat.
The separate market-okx-demo container runs the Market worker from
0xda-market/telegram-bot. It uses virtual funds only. No public route or TCP
listener is needed. The process contract uses 1927 as the required placeholder.
The bot starts normally without the worker. No other workload may mount either
demo volume.

## Before activation

1. Merge the producer changes and this contract after review. Confirm the bot
   is running the matching revision with market-okx-demo-ipc mounted read-only
   at /run/okx-demo. Reconcile the bot if its existing release predates the mount.
2. Verify that the dedicated empty OKX Demo Trading account supports ETH-USDT-SWAP,
   isolated 1× net mode, attached stops and reduce-only orders. Check the minimum
   order, tick size and any regional constraints. The virtual budget is 50 USDT.
   Review the pilot defaults before use. Planned loss is limited to 1 USDT per
   entry and 5 USDT cumulative losses. Stop at 2%, additional exit slippage
   allowance 0.5%, maximum price drift 1%, quote age 3 s, signal age 90 s,
   confirmation lifetime 60 s and missing evidence alert after 20 s. These
   estimates cannot guarantee a fill or bound actual losses.
3. In the producer's production environment configure DEMO_CHAT, DEMO_UID,
   DEMO_KEY, DEMO_SECRET and DEMO_PASSPHRASE. Use read and trade permissions
   on a demo key with no withdrawal access. Keep secrets out of infra and chat.
4. With release authorization, run Publish OKX demo worker on the current
   verified master. Verify both GHCR digests and attestations against the
   contract signer and commit. Confirm infra can pull both artifacts.
5. With deployment authorization, dispatch **Reconcile deliveries** with the
   workload name `market-okx-demo`. It verifies the provenance of the image and
   of its envelope before it deploys them. Scheduled and unfiltered runs skip
   this manual contract. Use **Deploy workload** only to roll back to an earlier
   verified digest. Keep the worker independent of Telegram deployments.

## Verify and recover

Confirm Docker health and a single worker. The probe checks the socket and a
recent monitor heartbeat. No exchange order is needed for health. Verify /okx
and /login in the designated chat and no demo button elsewhere. Use /okx_status
after deleting a card. For an authorized demo trade, confirm the fill and stop
on OKX, the leader's matching exit, net receipt and zero residual orders.
Rehearse restart recovery with the synthetic producer CI test before the pilot.

The private market-okx-demo-ledger volume holds the lock, pairing and SQLite
journal. Preserve it and its WAL. The market-okx-demo-ipc volume carries only
the socket and chat selector. Do not change account, instrument or chat on an
existing ledger. To pause, create /var/lib/okx-demo/pause in the worker.
Verify outstanding entries independently. Continue monitoring and exits.
If health fails, check worker logs and reconcile client order IDs, fills, stops
and positions on OKX before any restart. Never replay an unknown order.
Roll back only to a compatible verified worker and matching envelope with
the original volumes, after reviewing open positions. Remove the pause file
only once reconciliation has succeeded and resumption is authorized.
