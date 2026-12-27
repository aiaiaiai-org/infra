# © 2026 aiaiaiai · aiaiaiai.org
"""Opt-in BTC paper capture. Each window owns one socket and one collector."""
import argparse
from concurrent.futures import ThreadPoolExecutor
from decimal import Decimal
import json
import logging
import os
from pathlib import Path
import re
import stat
import subprocess
import time

URL = "wss://ws-live-v2.polymarket.com/ws"
SPOT = "price.crypto"
TWAP = "price.crypto.twap"
FILTER = {"symbol": "btcusd", "provider": "chainlink"}
CHANNELS = {SPOT: FILTER, TWAP: dict(FILTER, window_seconds=60)}
IMAGE = r"ghcr\.io/0xda-market/trading-lab@sha256:[a-f0-9]{64}"


class Gap(Exception):
    pass


def require(ok, reason):
    if not ok:
        raise Gap(reason)


def credentials(path):
    with path.open() as f:
        info = os.fstat(f.fileno())
        require(stat.S_ISREG(info.st_mode) and not info.st_mode & 0o077, "permissions")
        data = json.load(f)
    keys = ("apiKey", "secret", "passphrase", "chainlink_api_key")
    require(all(isinstance(data.get(k), str) and data[k].strip() for k in keys), "keys")
    return {"op": "auth", "rid": "a1", "auth": {k: data[k] for k in keys[:3]},
            "chainlink_api_key": data[keys[3]]}


def receive(ws, deadline):
    remaining = deadline - time.time()
    require(remaining > 0, "deadline")
    frame = json.loads(ws.recv(timeout=remaining))
    require(isinstance(frame, dict) and frame.get("dropped", 0) == 0, "dropped")
    return frame


def forward(ws, auth, start, pipe):
    ws.send(json.dumps(auth))
    ack = receive(ws, start)
    require(ack.get("op") == "authed" and ack.get("rid") == "a1", "auth")
    ws.send(json.dumps({"op": "subscribe", "rid": "s1", "subscriptions": [
        {"channel": ch, "filter": spec} for ch, spec in CHANNELS.items()]}))
    seq = {}
    while True:
        frame = receive(ws, start if len(seq) < 2 else start + 310)
        ch = frame.get("channel")
        require(ch in CHANNELS, "channel")
        if "op" in frame:
            require(frame["op"] == "subscribed" and frame.get("rid") == "s1"
                    and frame.get("provider") == "chainlink" and ch not in seq, "subscription")
            seq[ch] = 0
            continue
        require(ch in seq and frame.get("v") == 1 and type(frame.get("seq")) is int
                and frame["seq"] == seq[ch] + 1, "sequence")
        seq[ch] += 1
        p = frame["payload"]
        require(p.get("source") == "chainlink" and p.get("symbol") == "btcusd", "source")
        if ch == TWAP:
            require(p.get("window_seconds", 60) == 60, "period")
        if frame.get("snapshot") is True:
            require(seq[ch] == 1, "resnapshot")
            continue
        require(frame.get("snapshot", False) is False, "snapshot")
        ms, price = p.get("timestamp"), p.get("full_accuracy_value")
        require(type(ms) is int and ms > 0 and ms % 1000 == 0, "timestamp")
        require(isinstance(price, str) and re.fullmatch(r"[0-9]+(?:\.[0-9]{1,18})?", price)
                and Decimal(price) > 0, "price")
        event = dict(CHANNELS[ch], channel=ch, timestamp=ms, value=price)
        pipe.write(json.dumps(event) + "\n")
        pipe.flush()
        if ch == TWAP and ms == (start + 300) * 1000:
            return


def connect(*args, **kwargs):
    from websockets.sync.client import connect as open_socket
    return open_socket(*args, **kwargs)


def capture(start, root, image, auth):

    folder = root / str(start)
    folder.mkdir(mode=0o700)
    audit = folder / "audit"
    audit.mkdir(mode=0o700)
    name = f"quant-{start}-{os.urandom(6).hex()}"
    env = {"PATH": "/usr/bin:/bin", "HOME": str(Path.home())}
    command = ["docker", "run", "--rm", "--pull=never", "-i", "--name", name,
               "--user", f"{os.getuid()}:{os.getgid()}", "--cap-drop=ALL",
               "--security-opt=no-new-privileges", "--mount", f"type=bind,src={audit},dst=/capture",
               image, "bundle", "exec", "ruby", "bin/trading-lab", "collect-quant",
               str(start), "/capture/audit.jsonl"]
    tmp = folder / "partial"
    try:
        with tmp.open("x") as output:
            proc = subprocess.Popen(command, stdin=subprocess.PIPE, stdout=output,
                                    stderr=subprocess.DEVNULL, text=True, env=env)
            try:
                os.set_blocking(proc.stdin.fileno(), False)
                with connect(URL, proxy=None, compression=None, open_timeout=5,
                             close_timeout=1, max_size=65536) as ws:
                    forward(ws, auth, start, proc.stdin)
                proc.stdin.close()
                require(proc.wait(timeout=max(0, start + 550 - time.time())) == 0, "collector")
            finally:
                if proc.poll() is None:
                    proc.kill()
                    proc.wait()
                    subprocess.run(["docker", "rm", "-f", name], env=env, timeout=10,
                                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
                proc.stdin.close()
        lines = tmp.read_text().splitlines()
        require(len(lines) == 1 and json.loads(lines[0])["start"] == start
                and (audit / "audit.jsonl").stat().st_size > 0, "output")
        tmp.rename(folder / "row.jsonl")
        return "accepted"
    except Exception as err:
        reason = str(err) if isinstance(err, Gap) else type(err).__name__
        (folder / "rejected").write_text(reason + "\n")
        return reason


def schedule(count, run, clock=time.time, sleep=time.sleep):
    start = ((int(clock()) + 319) // 300) * 300
    failures = 0

    def report(t, status):
        nonlocal failures
        failures += status != "accepted"
        print(t, status, flush=True)

    with ThreadPoolExecutor(max_workers=2) as pool:
        pending = {}
        for _ in range(count):
            while (delay := start - 20 - clock()) > 0:
                sleep(min(delay, 5))
            for t in list(pending):
                if pending[t].done():
                    report(t, pending.pop(t).result())
            if clock() >= start or len(pending) == 2:
                report(start, "missed")
            else:
                pending[start] = pool.submit(run, start)
            start += 300
        for t, task in pending.items():
            report(t, task.result())
    return failures


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("keys", type=Path)
    parser.add_argument("root", type=Path)
    parser.add_argument("image")
    parser.add_argument("--windows", type=int, default=1)
    args = parser.parse_args()
    os.umask(0o077)
    logging.disable(logging.CRITICAL)
    root = args.root.resolve()
    require(os.getuid() != 0 and re.fullmatch(IMAGE, args.image), "identity-or-image")
    require(root.is_dir() and not root.stat().st_mode & 0o077 and "," not in str(root)
            and not args.keys.resolve().is_relative_to(root), "capture-directory")
    require(args.windows > 0, "count")
    auth = credentials(args.keys)
    if schedule(args.windows, lambda start: capture(start, root, args.image, auth)):
        raise SystemExit(5)


if __name__ == "__main__":
    try:
        main()
    except Exception as exc:
        raise SystemExit(type(exc).__name__) from None
