# BTC paper relay

Opt-in, finite collection for 0xda-market/trading-lab#91. No service, automatic
delivery, signing key, order submission or settlement override is installed.
Use only after authorization for data access, retention and operation.

On a clock-synchronized Linux host use Python 3.12 with websockets==16.0 in
a dedicated virtual environment. Run as a dedicated non-root user with access
to the local Docker daemon (privileged access). Preload and verify a Trading Lab
image containing collect-quant. Use a local filesystem with standard UID mapping.
Keep the capture directory private (0700) and the JSON credentials file (0600)
outside it and outside the checkout. The file needs four nonempty strings:
apiKey, secret, passphrase (CLOB) and chainlink_api_key (Data Streams username).
Do not supply wallet keys. Disable core dumps and keep WebSocket debug logs off.

From this directory, after approval, run a single supervised window first:

    python3 relay.py /run/secrets/polybolt.json /srv/private/captures ghcr.io/0xda-market/trading-lab@sha256:<verified-digest>

Use --windows N for a bounded series. Each process starts 20 seconds before
the next eligible UTC five-minute boundary. Two concurrent sessions may be
needed at rollover. The socket closes on the final live TWAP while the collector
polls Gamma. The collector enforces tick coverage, receipt times and settlement.
There is no reconnect or snapshot backfill. On interruption check for orphaned
quant- containers before restarting. Existing epoch directories are never reused.

Count every scheduled window including missed starts, rejections and interrupted
directories. Inspect exit status (5 for rejected/missed windows), stdout and
each epoch's audit/audit.jsonl. Only concatenate row.jsonl files in numeric
epoch order. Ignore partial files. Validate provider access, clock offset,
decision latency and coverage before drawing conclusions from replay.

Offline checks: python3 -m unittest discover
Protocol: https://docs.polymarket.com/api-reference/live-data/overview

<!-- © 2026 aiaiaiai · aiaiaiai.org -->
