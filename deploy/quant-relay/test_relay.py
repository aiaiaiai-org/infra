# © 2026 aiaiaiai · aiaiaiai.org
import io
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import relay as r


class Socket:
    def __init__(self):
        self.sent = []
        self.frames = [{"op": "authed", "rid": "a1"}]
        for ch in r.CHANNELS:
            self.frames.extend([
                dict(op="subscribed", rid="s1", channel=ch, provider="chainlink"),
                dict(v=1, channel=ch, seq=1, snapshot=True,
                     payload=dict(source="chainlink", symbol="btcusd", data=[]))])
        for ch, ms in [(r.SPOT, 547000), (r.TWAP, 600000)]:
            self.frames.append(dict(v=1, channel=ch, seq=2, payload=dict(
                source="chainlink", symbol="btcusd", timestamp=ms,
                full_accuracy_value="64126.000000000000000001", value=64126.0)))

    def send(self, data):
        self.sent.append(json.loads(data))

    def recv(self, timeout):
        if not self.frames:
            raise EOFError
        return json.dumps(self.frames.pop(0))


class RelayTest(unittest.TestCase):
    def setUp(self):
        self.ws = Socket()
        self.out = io.StringIO()

    def run_feed(self):
        with patch.object(r.time, "time", return_value=279):
            r.forward(self.ws, {"secret": "private"}, 300, self.out)

    def test_exact_live_rows_only(self):
        self.run_feed()
        self.assertEqual(len(self.ws.sent), 2)
        self.assertEqual(self.ws.sent[1]["subscriptions"][1]["filter"]["provider"], "chainlink")
        self.assertNotIn("private", self.out.getvalue())
        spot, avg = map(json.loads, self.out.getvalue().splitlines())
        self.assertEqual(spot["value"], "64126.000000000000000001")
        self.assertEqual(avg["window_seconds"], 60)
        self.assertEqual(avg["timestamp"], 600000)

    def test_fail_closed(self):
        for index, changes in [(0, dict(op="error")), (1, dict(provider="pyth")),
                               (3, dict(rid="wrong")), (5, dict(seq=1)), (5, dict(seq=3)),
                               (5, dict(dropped=1)), (5, dict(snapshot=True))]:
            with self.subTest(changes=changes), self.assertRaises(r.Gap):
                self.ws = Socket()
                self.ws.frames[index].update(changes)
                self.run_feed()

    def test_payload_checks(self):
        for change in [dict(source="pyth"), dict(symbol="ethusd"), dict(timestamp=600010),
                       dict(window_seconds=30), dict(full_accuracy_value=64126.0)]:
            with self.subTest(change=change), self.assertRaises(r.Gap):
                self.ws = Socket()
                self.ws.frames[-1]["payload"].update(change)
                self.run_feed()

    def test_disconnect(self):
        self.ws.frames.pop()
        with self.assertRaises(EOFError):
            self.run_feed()

    def test_keys(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "keys"
            path.write_text("{}")
            path.chmod(0o600)
            with self.assertRaises(r.Gap):
                r.credentials(path)
            path.write_text(json.dumps(dict(apiKey="a", secret="s", passphrase="p",
                                            chainlink_api_key="k")))
            self.assertEqual(r.credentials(path)["chainlink_api_key"], "k")
            path.chmod(0o644)
            with self.assertRaises(r.Gap):
                r.credentials(path)

    def test_aligned_windows(self):
        now = [281]
        def advance(delay):
            now[0] += delay
        with patch("builtins.print") as log:
            failures = r.schedule(2, lambda t: "accepted" if t == 600 else "collector",
                                  lambda: now[0], advance)
        self.assertEqual(failures, 1)
        self.assertEqual([c.args[0] for c in log.call_args_list], [600, 900])

    def test_publish_only_matching_success(self):
        import subprocess
        import sys
        from contextlib import nullcontext

        real_popen = subprocess.Popen
        for code, epoch in [(0, 300), (5, 300), (0, 600)]:
            with self.subTest(code=code, epoch=epoch), tempfile.TemporaryDirectory() as tmp:
                root = Path(tmp)
                folder = root / "300"

                def launch(command, **kwargs):
                    self.assertNotIn("private", str(command) + str(kwargs["env"]))
                    (folder / "audit/audit.jsonl").write_text("{}\n")
                    script = ("import sys, json; assert len(sys.stdin.readlines()) == 2; "
                              f"print(json.dumps(dict(start={epoch}))); sys.exit({code})")
                    return real_popen([sys.executable, "-c", script], **kwargs)

                with patch.object(r, "connect", return_value=nullcontext(Socket())), \
                     patch.object(r.time, "time", return_value=279), \
                     patch.object(r.subprocess, "Popen", side_effect=launch):
                    result = r.capture(300, root, "image", {"secret": "private"})
                    ok = code == 0 and epoch == 300
                    self.assertEqual(result == "accepted", ok)
                    self.assertEqual((folder / "row.jsonl").exists(), ok)
                    self.assertEqual((folder / "rejected").exists(), not ok)
                    with self.assertRaises(FileExistsError):
                        r.capture(300, root, "image", {})
