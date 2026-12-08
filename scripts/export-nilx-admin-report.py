# © 2026 aiaiaiai · aiaiaiai.org

"""Run only on edge-dev-1. The remote SSH receipt contains aggregate counts."""

import base64
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import time

SQLITE_IMAGE = "docker.io/library/python@sha256:d76f585fb0d5107dd47143da5e61554fd9cae656a30f3470f815cb8475769b6a"
BOT_BIN = "/opt/telegram-runtime/nilx-one-bot"
BOT = "nilx-one-bot"
VOLUMES = {
    "nilxone-identity": "nilxone-identity-data",
    "nilxone-identity-fresh": "nilxone-identity-fresh-data",
}
RECEIPT_KEYS = {"row_count", "eligible", "ready", "sent", "skipped", "unconfirmed"}

# Same stable Bond and Telegram provider checks as the deployed Core admin
# inbox. This temporary projection is local to the host: no password, session
# token, provider subject, or archive of the live database is exported.
ADMIN_SQL = """
    SELECT DISTINCT c.actor_id
    FROM telegram_chat_sessions c
    JOIN product_sessions s ON s.token_hash = c.token_hash
    JOIN public_profiles f ON f.profile_id = s.profile_id
        AND f.issuer = s.issuer AND f.subject = s.subject
    JOIN legacy_bond_bindings b ON b.profile_id = f.profile_id
    JOIN legacy_bond_keys k ON k.bond_id = b.bond_id
    JOIN identities i ON i.pub_dress = k.legacy_pub_dress AND i.identity_kind = 'human'
    JOIN bond_roles r ON r.pub_dress = i.pub_dress AND r.role = 'admin'
    JOIN identity_providers p ON p.pub_dress = i.pub_dress AND p.provider = 'telegram'
        AND p.provider_subject = CAST(c.actor_id AS TEXT)
    WHERE c.workload_subject = ? AND s.expires_at > ?
        AND f.issuer = 'https://auth.aiaiaiai.org' AND c.actor_id > 0
    ORDER BY c.actor_id
    LIMIT 101
"""
SQLITE_HELPER = """
import json, sqlite3, sys, time
with sqlite3.connect("file:/data/identity.db?mode=ro", uri=True, timeout=3) as db:
    db.execute("PRAGMA query_only = ON")
    rows = db.execute(sys.stdin.read(), ("telegram-bot:" + sys.argv[1], int(time.time())))
    print(json.dumps([row[0] for row in rows]))
"""


class ExportError(ValueError):
    pass


def require(condition, message):
    if not condition:
        raise ExportError(message)


def capture(args, data=None):
    try:
        return subprocess.run(args, input=data, stdout=subprocess.PIPE,
                              stderr=subprocess.DEVNULL, check=True, timeout=180).stdout
    except (subprocess.SubprocessError, OSError) as exc:
        # Do not print a child traceback, command output or any provider payload.
        raise ExportError("An isolated export step failed or timed out; do not blindly retry") from exc


def inspect_fields(name, *fields):
    template = "\n".join("{{json " + field + "}}" for field in fields)
    output = capture(["docker", "container", "inspect", "--format", template, name])
    return [json.loads(line) for line in output.splitlines()]


def find_identity():
    running = set(capture(["docker", "ps", "--format", "{{.Names}}"]).decode().splitlines())
    names = running & VOLUMES.keys()
    require(len(names) == 1, "Expected one running 0x1 Identity container")
    name = names.pop()
    state, config_image, image, user, networks, mounts = inspect_fields(
        name, ".State", ".Config.Image", ".Image", ".Config.User",
        ".NetworkSettings.Networks", ".Mounts",
    )
    # Ask Docker only whether the expected URL is present, without reading
    # or printing any other environment variables from the live container.
    db_valid = capture(["docker", "container", "inspect", "--format",
                        '{{range .Config.Env}}{{if eq . "DATABASE_URL=sqlite:///data/identity.db"}}yes{{end}}{{end}}',
                        name]).strip() == b"yes"
    network = networks.get("nilx-candidate", {})
    volume = VOLUMES[name]
    require(state["Running"] and state.get("Health", {}).get("Status") == "healthy"
            and "nilxone-identity" in (network.get("Aliases") or [])
            and re.fullmatch(r"sha256:[a-f0-9]{64}", image)
            and re.fullmatch(r"ghcr\.io/nilx-one/0x1-identity(?::[a-f0-9]{40}|@sha256:[a-f0-9]{64})",
                             config_image)
            and user == "identity" and db_valid, "Unexpected Identity runtime")
    matches = [m for m in mounts if m["Destination"] == "/data"]
    require(len(matches) == 1 and matches[0].get("Type") == "volume"
            and matches[0].get("Name") == volume, "Unexpected Identity data volume")
    return image, volume


def bot_exec():
    running, entrypoint, instance_id = inspect_fields(BOT, ".State.Running", ".Config.Entrypoint", ".Id")
    require(running and entrypoint == [BOT_BIN], "Unexpected Bot runtime")
    require(re.fullmatch(r"[a-f0-9]{64}", instance_id), "Invalid Bot runtime ID")
    return ["docker", "exec", "-i", instance_id, BOT_BIN]


def read_addresses(image, volume, binary):
    command = ["docker", "run", "--rm", "--pull", "never", "--network", "none",
               "--read-only", "--cap-drop", "ALL", "--security-opt", "no-new-privileges",
               "--user", "identity", "--env", "DATABASE_URL=sqlite:///data/identity.db",
               "--mount", f"type=volume,source={volume},target=/data,readonly",
               "--mount", f"type=bind,source={binary},target=/operator,readonly",
               "--entrypoint", "/operator", image, "list", "bonds"]
    rows = json.loads(capture(command))["bonds"]
    return [row["pub_dress"] for row in rows]


def read_admins(volume, bot_id):
    # The pinned helper has no network and mounts only the validated volume.
    capture(["docker", "pull", SQLITE_IMAGE])
    command = ["docker", "run", "--rm", "-i", "--pull", "never", "--network", "none",
               "--read-only", "--cap-drop", "ALL", "--security-opt", "no-new-privileges",
               "--user", "10001:10001", "--pids-limit", "64", "--memory", "128m",
               "--mount", f"type=volume,source={volume},target=/data,readonly",
               "--entrypoint", "python3", SQLITE_IMAGE, "-I", "-c", SQLITE_HELPER, bot_id]
    ids = json.loads(capture(command, ADMIN_SQL.encode()))
    require(isinstance(ids, list) and len(ids) <= 100
            and all(type(chat) is int and chat > 0 for chat in ids), "Invalid administrator projection")
    return sorted(set(ids))


def reserve_send(request_run_id):
    # GitHub reruns are disabled; a new dispatch with the same signed Core
    # request also must not send twice, even if the first receipt was lost.
    state = Path.home() / ".local/state/nilxone-admin-exports"
    state.mkdir(mode=0o700, parents=True, exist_ok=True)
    try:
        fd = os.open(state / request_run_id,
                     os.O_CREAT | os.O_EXCL | os.O_WRONLY | os.O_NOFOLLOW, 0o600)
    except FileExistsError as exc:
        raise ExportError("This Core request already attempted a send; verify delivery first") from exc
    os.close(fd)


def run(directory, encoded, digest, request_run_id, mode):
    require(os.uname().nodename == "edge-dev-1", "Unexpected operator host")
    require(re.fullmatch(r"/tmp/nilxone-operator\.[A-Za-z0-9]{10}", directory), "Invalid operator path")
    require(re.fullmatch(r"[1-9][0-9]{0,19}", request_run_id), "Invalid Core request ID")
    require(mode in {"preview", "send"}, "Invalid export mode")
    binary = Path(directory) / "nilxone-identity-operator"
    require(binary.is_file() and not binary.is_symlink()
            and hashlib.sha256(binary.read_bytes()).hexdigest() == digest, "Invalid operator binary")
    request = json.loads(base64.b64decode(encoded, validate=True))
    require(request == {"schema": 1, "args": ["list", "bonds"]}, "Only human Bond listing is allowed")
    image, volume = find_identity()
    bot = bot_exec()
    capability = capture([*bot, "--operator-export-capability"], b"").strip()
    verified = re.fullmatch(rb"0x1-admin-export-v1 ([1-9][0-9]{0,15})", capability)
    require(verified is not None, "The deployed Bot does not support this export yet")
    bot_id = verified.group(1).decode()
    addresses = read_addresses(image, volume, binary)
    ids = read_admins(volume, bot_id)
    data = json.dumps({"version": 1, "bot_id": int(bot_id), "created_at": int(time.time()),
                       "addresses": addresses, "chat_ids": ids}, ensure_ascii=False).encode()
    require(len(data) <= 4 * 1024 * 1024, "Operator report exceeds Bot limit")
    if mode == "send" and ids:
        reserve_send(request_run_id)
    receipt = json.loads(capture([*bot, f"--operator-export-{mode}"], data))
    require(isinstance(receipt, dict) and set(receipt) == RECEIPT_KEYS
            and all(type(value) is int and value >= 0 for value in receipt.values())
            and receipt["row_count"] == len(addresses) and receipt["eligible"] == len(ids)
            and receipt["ready"] + receipt["skipped"] == len(ids)
            and receipt["sent"] + receipt["unconfirmed"] == (receipt["ready"] if mode == "send" else 0),
            "Bot returned an invalid receipt")
    return receipt


if __name__ == "__main__":
    try:
        print(json.dumps(run(*sys.argv[1:])))
    except ExportError as exc:
        sys.exit(str(exc))
    except Exception:
        sys.exit("Private export unavailable; no record contents were printed")
