# © 2026 aiaiaiai · aiaiaiai.org

import copy
import hashlib
import importlib.util
import io
import json
from pathlib import Path
import tempfile
import unittest
from unittest import mock


def module(name):
    spec = importlib.util.spec_from_file_location(name, Path(__file__).with_name(name + ".py"))
    value = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(value)
    return value


request = module("identity-operator-request")
execute = module("execute-identity-operator")


class OperatorTests(unittest.TestCase):
    def run_record(self):
        return {"actor": {"id": 1}, "triggering_actor": {"id": 1},
                "head_repository": {"full_name": "nilx-one/core"},
                "path": ".github/workflows/identity-create-business.yml",
                "event": "workflow_dispatch", "head_branch": "master",
                "status": "completed", "conclusion": "success", "run_attempt": 1,
                "head_sha": "a" * 40}

    def container(self):
        return {"State": {"Running": True, "Health": {"Status": "healthy"}},
                "Image": "sha256:" + "a" * 64,
                "Config": {"User": "identity", "Image": "verified-image", "Env": ["DATABASE_URL=sqlite:///data/identity.db"]},
                "Mounts": [{"Destination": "/data", "Type": "volume", "Name": "nilxone-identity-data"}]}

    def test_only_trusted_successful_master_requests_are_accepted(self):
        valid = self.run_record()
        request.validate_run(valid, {1}, 1)
        for key, value in [("head_branch", "feature/evil"), ("event", "pull_request"),
                           ("conclusion", "failure"), ("run_attempt", 2),
                           ("path", ".github/workflows/rust.yml"),
                           ("head_repository", {"full_name": "attacker/core"}),
                           ("actor", {"id": 2}), ("triggering_actor", {"id": 2})]:
            record = copy.deepcopy(valid)
            record[key] = value
            with self.subTest(key=key), self.assertRaises(ValueError):
                request.validate_run(record, {1}, 1)
        with self.assertRaises(ValueError):
            request.validate_run(valid, {1}, 2)

    def test_oci_source_and_run_are_verified_before_extraction(self):
        record = self.run_record()
        digest = "sha256:" + "b" * 64
        labels = {"one.nilx.operator.run-id": "22", "org.opencontainers.image.revision": record["head_sha"]}
        responses = [json.dumps({"digest": digest}), json.dumps([{"Config": {"Labels": labels}}]), "c" * 64]
        with tempfile.TemporaryDirectory() as path, \
             mock.patch.object(request.subprocess, "check_output", side_effect=responses), \
             mock.patch.object(request.subprocess, "run") as run:
            pinned = request.download_bundle("22", record, Path(path) / "bundle")
            self.assertTrue(pinned.endswith(digest))
            verify = run.call_args_list[0].args[0]
            self.assertEqual(verify[:3], ["gh", "attestation", "verify"])
            self.assertIn("--deny-self-hosted-runners", verify)
            self.assertEqual(verify[verify.index("--source-digest") + 1], record["head_sha"])
            self.assertEqual(verify[verify.index("--source-ref") + 1], "refs/heads/master")
            self.assertEqual(run.call_args_list[1].args[0], ["docker", "pull", pinned])
            self.assertEqual(run.call_args_list[2].args[0][:2], ["docker", "cp"])
            self.assertEqual(run.call_args_list[3].args[0][:2], ["docker", "rm"])
        responses = [json.dumps({"digest": digest}), json.dumps([{"Config": {"Labels": {}}}])]
        with tempfile.TemporaryDirectory() as path, \
             mock.patch.object(request.subprocess, "check_output", side_effect=responses), \
             mock.patch.object(request.subprocess, "run") as run, self.assertRaises(ValueError):
            request.download_bundle("22", record, Path(path) / "bundle")

    def test_listing_workflow_cannot_carry_a_write_and_owner_is_required(self):
        workflow = ".github/workflows/identity-list-bonds.yml"
        request.validate_request({"schema": 1, "args": ["list", "bonds"]}, workflow)
        with self.assertRaises(ValueError):
            request.validate_request({"schema": 1, "args": ["create-business", "0xdtest", "0x1alice"]}, workflow)
        with self.assertRaises(ValueError):
            request.validate_request({"schema": 1, "args": ["create-business", "0xdtest"]},
                                     ".github/workflows/identity-create-business.yml")
        for args in [["freed", "0xdtest"], ["hire", "0xdtest", "0x1alice"],
                     ["add-member", "0xdtest", "0x1alice", "maintainer"]]:
            with self.assertRaises(ValueError):
                request.validate_request({"schema": 1, "args": args},
                                         ".github/workflows/identity-add-member.yml")

    def test_corrupt_or_extra_artifact_files_are_rejected(self):
        with tempfile.TemporaryDirectory() as path:
            directory = Path(path)
            contents = {"nilxone-identity-operator": b"binary", "request.json": b'{}'}
            for name, content in contents.items():
                (directory / name).write_bytes(content)
            (directory / "SHA256SUMS").write_text("".join(
                f"{hashlib.sha256(value).hexdigest()}  {name}\n" for name, value in contents.items()))
            request.verify_bundle(directory)
            (directory / "request.json").write_text('{"tampered":true}')
            with self.assertRaises(ValueError):
                request.verify_bundle(directory)
            (directory / "request.json").write_bytes(contents["request.json"])
            (directory / "extra").write_text("unexpected")
            with self.assertRaises(ValueError):
                request.verify_bundle(directory)

    def test_runtime_must_match_actual_production_database_and_nonroot_user(self):
        valid = self.container()
        for mutate in [lambda c: c["State"].update(Running=False),
                       lambda c: c["State"]["Health"].update(Status="unhealthy"),
                       lambda c: c["Config"].update(User="root"),
                       lambda c: c["Config"].update(Env=["DATABASE_URL=sqlite:///tmp/identity.db"]),
                       lambda c: c["Mounts"][0].update(Name="test-data"),
                       lambda c: c["Mounts"][0].update(Type="bind")]:
            container = copy.deepcopy(valid)
            mutate(container)
            with self.assertRaises(ValueError):
                execute.docker_command(container, "/tmp/operator", ["list", "bonds"])

    def test_read_only_listing_and_no_shell_or_deployment(self):
        listing = execute.docker_command(self.container(), "/tmp/operator", ["list", "bonds"])
        self.assertIn("type=volume,source=nilxone-identity-data,target=/data,readonly", listing)
        owner = "0x1alice;not-a-shell-command"
        mutation = execute.docker_command(self.container(), "/tmp/operator",
                                         ["create-business", "0xdtest", owner])
        self.assertEqual(mutation[-1], owner)
        self.assertIn("type=volume,source=nilxone-identity-data,target=/data", mutation)
        self.assertNotIn("sh", mutation)
        self.assertNotIn("--privileged", mutation)
        self.assertIn("--read-only", mutation)
        self.assertEqual(mutation[mutation.index("--network") + 1], "none")
        self.assertEqual(mutation[mutation.index("--pull") + 1], "never")

    def test_fresh_listing_and_admin_lookup_use_only_the_read_only_volume(self):
        container = self.container()
        container["Mounts"][0]["Name"] = "nilxone-identity-fresh-data"
        for args in [["list", "bonds"], ["list", "telegram-admin-recipients", "123"]]:
            command = execute.docker_command(container, "/tmp/operator", args, "edge-dev-1")
            self.assertIn("type=volume,source=nilxone-identity-fresh-data,target=/data,readonly", command)
            self.assertEqual(command[command.index("--network") + 1], "none")
        for args in [["list", "business-bonds"], ["create-business", "0x1biz", "0x0sky"],
                     ["list", "telegram-admin-recipients", "0"]]:
            with self.assertRaises(ValueError):
                execute.docker_command(container, "/tmp/operator", args, "edge-dev-1")
        with self.assertRaises(ValueError):
            execute.docker_command(self.container(), "/tmp/operator",
                                   ["list", "telegram-admin-recipients", "123"])

    def test_public_receipt_never_exports_registered_users(self):
        result = {"bonds": [{"pub_dress": "0x1private-directory-entry", "global_role": "admin"}]}
        receipt = execute.public_receipt(self.container(), result, "/tmp/private/result.json")
        self.assertEqual(receipt["row_count"], 1)
        self.assertEqual(receipt["result_file"], "/tmp/private/result.json")
        self.assertNotIn("private-directory-entry", json.dumps(receipt))
        self.assertNotIn("global_role", json.dumps(receipt))
        fresh_receipt = execute.public_receipt(self.container(), result, target="edge-dev-1")
        self.assertNotIn("result_file", fresh_receipt)
        self.assertNotIn("private-directory-entry", json.dumps(fresh_receipt))

    def test_preview_counts_private_admin_chats_without_sending(self):
        payload = {"bonds": [{"pub_dress": "0x1небо"}]}
        with mock.patch.object(execute, "is_private_chat", side_effect=[True, False, True]), \
             mock.patch.object(execute, "send_report") as send:
            receipt = execute.deliver_report(payload, lambda: [42, 43, 44], "token", False)
        send.assert_not_called()
        self.assertEqual(receipt, {"row_count": 1, "eligible": 3, "ready": 2,
                                   "sent": 0, "skipped": 1, "unconfirmed": 0})

    def test_send_rechecks_roles_and_reports_uncertain_delivery_without_retrying(self):
        payload = {"bonds": [{"pub_dress": "0x1небо"}]}
        admins = mock.Mock(side_effect=[[42, 43, 44], [42, 44], [42, 44], [42, 44]])
        with mock.patch.object(execute, "is_private_chat", return_value=True), \
             mock.patch.object(execute, "send_report", side_effect=[None, execute.OperatorError("unknown")]) as send:
            receipt = execute.deliver_report(payload, admins, "token", True)
        self.assertEqual(send.call_args_list, [mock.call("token", 42, ["0x1небо"]),
                                                mock.call("token", 44, ["0x1небо"])])
        self.assertEqual(receipt, {"row_count": 1, "eligible": 3, "ready": 2,
                                   "sent": 1, "skipped": 1, "unconfirmed": 1})

    def test_telegram_delivery_is_private_and_sends_only_the_address_file(self):
        bot = {"State": {"Running": True}, "Config": {"Env": ["TELEGRAM_BOT_TOKEN=123:dummy"]}}
        me = {"is_bot": True, "username": "nilxone_bot", "id": 123}
        chat = {"id": 42, "type": "private"}
        message = {"chat": chat, "message_id": 1, "document": {"file_id": "fixture"}}
        payload = {"bonds": [{"pub_dress": "0x1небо", "global_role": "operator-only"}]}
        with mock.patch.object(execute, "inspect_container", return_value=bot), \
             mock.patch.object(execute, "telegram", side_effect=[me, chat, message]) as api:
            token, bot_id = execute.report_bot()
            self.assertEqual(bot_id, 123)
            receipt = execute.deliver_report(payload, lambda: [42], token, True)
        self.assertEqual(receipt["sent"], 1)
        self.assertEqual([call.args[1] for call in api.call_args_list], ["getMe", "getChat", "sendDocument"])
        document = api.call_args.args[2].decode()
        self.assertIn("0x1небо\n", document)
        self.assertIn('name="protect_content"\r\n\r\ntrue', document)
        self.assertNotIn("operator-only", document)
        for rejected in [{"id": 42, "type": "group"}, {"id": 456, "type": "private"}]:
            with mock.patch.object(execute, "telegram", return_value=rejected):
                self.assertFalse(execute.is_private_chat("token", 42))


    def test_fresh_preview_does_not_persist_or_print_addresses_and_chat_ids(self):
        directory = "/tmp/nilxone-operator.0123456789"
        payload = execute.base64.b64encode(b'{"schema":1,"args":["list","bonds"]}').decode()
        container = self.container()
        container["Mounts"][0]["Name"] = "nilxone-identity-fresh-data"
        listing = {"bonds": [{"pub_dress": "0x1alice"}]}
        argv = ["operator", directory, payload, hashlib.sha256(b"tool").hexdigest(),
                "edge-dev-1", "preview"]
        with mock.patch.object(execute.sys, "argv", argv), \
             mock.patch.object(Path, "is_file", return_value=True), \
             mock.patch.object(Path, "is_symlink", return_value=False), \
             mock.patch.object(Path, "read_bytes", return_value=b"tool"), \
             mock.patch.object(execute.os, "uname", return_value=mock.Mock(nodename="edge-dev-1")), \
             mock.patch.object(execute, "inspect_container", return_value=container), \
             mock.patch.object(execute, "report_bot", return_value=("token", 123)), \
             mock.patch.object(execute, "is_private_chat", return_value=True), \
             mock.patch.object(execute, "send_report") as send, \
             mock.patch.object(execute.subprocess, "check_output", side_effect=[
                 json.dumps(listing), json.dumps({"chat_ids": [67890, 67890]}),
             ]), \
             mock.patch.object(execute.os, "open") as open_file, \
             mock.patch.object(execute.sys, "stdout", new_callable=io.StringIO) as output:
            execute.main()
        open_file.assert_not_called()
        send.assert_not_called()
        result = output.getvalue()
        self.assertNotIn("0x1alice", result)
        self.assertNotIn("67890", result)
        self.assertEqual(json.loads(result)["eligible"], 1)


if __name__ == "__main__":
    unittest.main()
