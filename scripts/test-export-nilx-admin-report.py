# © 2026 aiaiaiai · aiaiaiai.org

import base64
import hashlib
import importlib.util
import json
from pathlib import Path
import tempfile
import unittest
from unittest import mock

spec = importlib.util.spec_from_file_location(
    "admin_export", Path(__file__).with_name("export-nilx-admin-report.py"),
)
export = importlib.util.module_from_spec(spec)
spec.loader.exec_module(export)


class ExportTests(unittest.TestCase):
    def test_pinned_sqlite_helper_has_no_network_and_no_writable_db(self):
        with mock.patch.object(export, "capture", side_effect=[b"", b"[42,42]"]) as capture:
            self.assertEqual(export.read_admins("nilxone-identity-fresh-data", "123"), [42])
        command, query = capture.call_args.args
        self.assertEqual(command[command.index("--network") + 1], "none")
        self.assertIn("--read-only", command)
        self.assertIn("type=volume,source=nilxone-identity-fresh-data,target=/data,readonly", command)
        self.assertIn("file:/data/identity.db?mode=ro", command[-2])
        self.assertIn(b"r.role = 'admin'", query)

    def test_local_bot_handoff_preview_and_send_only_expose_counts(self):
        request = base64.b64encode(b'{"schema":1,"args":["list","bonds"]}').decode()
        for mode in ["preview", "send"]:
            with self.subTest(mode=mode), tempfile.TemporaryDirectory() as directory:
                root = Path(directory) / "nilxone-operator.0123456789"
                root.mkdir()
                (root / "nilxone-identity-operator").write_bytes(b"fixture")
                receipt = {"row_count": 1, "eligible": 1, "ready": 1,
                           "sent": int(mode == "send"), "skipped": 0, "unconfirmed": 0}
                with mock.patch.object(export, "Path", side_effect=lambda _: root), \
                     mock.patch.object(export.os, "uname", return_value=mock.Mock(nodename="edge-dev-1")), \
                     mock.patch.object(export, "find_identity", return_value=("image", "volume")), \
                     mock.patch.object(export, "bot_exec", return_value=["bot"]), \
                     mock.patch.object(export, "read_addresses", return_value=["0x1alice"]), \
                     mock.patch.object(export, "read_admins", return_value=[42]), \
                     mock.patch.object(export, "reserve_send") as reserve, \
                     mock.patch.object(export, "capture", side_effect=[
                         b"0x1-admin-export-v1 123", json.dumps(receipt).encode(),
                     ]) as capture:
                    result = export.run("/tmp/nilxone-operator.0123456789", request,
                                        hashlib.sha256(b"fixture").hexdigest(), "111", mode)
                self.assertEqual(result, receipt)
                self.assertEqual(reserve.call_count, int(mode == "send"))
                self.assertEqual(capture.call_args.args[0], ["bot", f"--operator-export-{mode}"])
                handoff = json.loads(capture.call_args.args[1])
                self.assertEqual(handoff["addresses"], ["0x1alice"])
                self.assertEqual(handoff["chat_ids"], [42])
                self.assertNotIn("0x1alice", json.dumps(result))

    def test_send_marker_prevents_reuse_after_uncertain_delivery(self):
        with tempfile.TemporaryDirectory() as directory, \
             mock.patch.object(export.Path, "home", return_value=Path(directory)):
            export.reserve_send("123")
            with self.assertRaisesRegex(export.ExportError, "already attempted"):
                export.reserve_send("123")


if __name__ == "__main__":
    unittest.main()
