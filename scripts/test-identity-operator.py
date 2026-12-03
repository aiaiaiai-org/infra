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

    def test_fresh_listing_exports_only_addresses_and_rejects_writes(self):
        container = self.container()
        target = "edge-dev-1"
        container["Mounts"][0]["Name"] = "nilxone-identity-fresh-data"
        listing = execute.docker_command(container, "/tmp/operator", ["list", "bonds"], target)
        self.assertIn("type=volume,source=nilxone-identity-fresh-data,target=/data,readonly", listing)
        with self.assertRaises(ValueError):
            execute.docker_command(container, "/tmp/operator", ["create-business", "0xdtest", "0x1alice"], target)
        with self.assertRaises(ValueError):
            execute.docker_command(self.container(), "/tmp/operator", ["list", "bonds"], target)
        result = {"bonds": [{"pub_dress": "0x1alice", "global_role": "admin"}]}
        self.assertEqual(execute.pub_dress_only(result), {"bonds": [{"pub_dress": "0x1alice"}]})
        self.assertEqual(execute.pub_dress_only({"bonds": []}), {"bonds": []})

    def test_export_is_sent_only_to_the_configured_private_chat(self):
        container = self.container()
        container["Mounts"][0]["Name"] = "nilxone-identity-fresh-data"
        # The Identity runtime is token-free: the credential is the bot's.
        self.assertNotIn("TELEGRAM_BOT_TOKEN", json.dumps(container["Config"]["Env"]))
        bot = json.dumps([{"State": {"Running": True}, "Config": {"Env": ["TELEGRAM_BOT_TOKEN=123:fake"]}}])
        args = (container, "/tmp/operator", ["list", "bonds"], "42", {"bonds": [{"pub_dress": "0x1alice"}]})
        me = {"ok": True, "result": {"id": 123, "is_bot": True, "username": "nilxone_bot"}}
        with mock.patch.object(execute.subprocess, "check_output", return_value=bot), \
             mock.patch.object(execute.subprocess, "run", return_value=mock.Mock(
                 returncode=0, stdout='{"verified":false}',
             )), mock.patch.object(execute, "urlopen") as open_url:
            with self.assertRaises(ValueError):
                execute.send_owner_export(*args)
            open_url.assert_not_called()
        with mock.patch.object(execute.subprocess, "check_output", return_value=bot), \
             mock.patch.object(execute.subprocess, "run", return_value=mock.Mock(
                 returncode=0, stdout='{"verified":true}',
             )) as verify, mock.patch.object(execute, "urlopen") as open_url, \
             mock.patch.object(execute.json, "load", side_effect=[
                 me,
                 {"ok": True, "result": {"id": 42, "type": "private"}},
                 {"ok": True, "result": {"chat": {"id": 42}, "document": {}}},
                 me,
                 {"ok": True, "result": {"id": 42, "type": "supergroup"}},
             ]):
            execute.send_owner_export(*args)
            self.assertEqual(verify.call_args.args[0][-4:], ["verify-telegram-recipient", "0x0sky", "123", "42"])
            self.assertEqual(open_url.call_count, 3)
            delivery = open_url.call_args.args[0]
            self.assertTrue(delivery.full_url.endswith("/sendDocument"))
            self.assertIn(b"0x1alice", delivery.data)
            with self.assertRaises(ValueError):
                execute.send_owner_export(*args)
            self.assertEqual(open_url.call_count, 5)
        # Another bot's token, or no running bot, sends nothing.
        for wrong in (
            {"ok": True, "result": {"id": 123, "is_bot": True, "username": "someother_bot"}},
        ):
            with mock.patch.object(execute.subprocess, "check_output", return_value=bot), \
                 mock.patch.object(execute.subprocess, "run", return_value=mock.Mock(
                     returncode=0, stdout='{"verified":true}',
                 )), mock.patch.object(execute, "urlopen") as open_url, \
                 mock.patch.object(execute.json, "load", side_effect=[wrong]):
                with self.assertRaises(ValueError):
                    execute.send_owner_export(*args)
                self.assertEqual(open_url.call_count, 1)
        stopped = json.dumps([{"State": {"Running": False}, "Config": {"Env": ["TELEGRAM_BOT_TOKEN=123:fake"]}}])
        with mock.patch.object(execute.subprocess, "check_output", return_value=stopped), \
             mock.patch.object(execute, "urlopen") as open_url:
            with self.assertRaises(ValueError):
                execute.send_owner_export(*args)
            open_url.assert_not_called()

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

    def test_fresh_export_never_writes_a_result_file(self):
        directory = "/tmp/nilxone-operator.0123456789"
        payload = execute.base64.b64encode(b'{"schema":1,"args":["list","bonds"]}').decode()
        container = self.container()
        container["Mounts"][0]["Name"] = "nilxone-identity-fresh-data"
        listing = {"bonds": [{"pub_dress": "0x1alice"}]}
        for error, status in [(None, "sent"), (OSError(), "unconfirmed")]:
            with self.subTest(status=status), \
                 mock.patch.object(execute.sys, "argv", ["operator", directory, payload, hashlib.sha256(b"tool").hexdigest(), "edge-dev-1", "42"]), \
                 mock.patch.object(Path, "is_file", return_value=True), \
                 mock.patch.object(Path, "is_symlink", return_value=False), \
                 mock.patch.object(Path, "read_bytes", return_value=b"tool"), \
                 mock.patch.object(execute.subprocess, "check_output", side_effect=[json.dumps([container]), json.dumps(listing)]), \
                 mock.patch.object(execute, "send_owner_export", side_effect=error), \
                 mock.patch.object(execute.os, "open") as open_file, \
                 mock.patch.object(execute.sys, "stdout", new_callable=io.StringIO) as output:
                execute.main()
                open_file.assert_not_called()
                receipt = json.loads(output.getvalue())
                self.assertEqual(receipt["telegram_delivery"], status)
                self.assertNotIn("result_file", receipt)


if __name__ == "__main__":
    unittest.main()
