# © 2026 aiaiaiai · aiaiaiai.org

"""Runs on the selected Identity host; no deployment, migrations, shell evaluation or database writes for listings."""

import base64
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
from urllib.request import Request, urlopen
from uuid import uuid4


def require(condition, message):
    if not condition:
        raise ValueError(message)


TARGETS = {
    "edge-prod-1": ("nilxone-identity", "nilxone-identity-data"),
    "edge-dev-1": ("nilxone-identity-fresh", "nilxone-identity-fresh-data"),
}


def docker_command(container, binary, args, target="edge-prod-1", *, recipient=None):
    _, volume = TARGETS[target]
    if target == "edge-dev-1":
        require(args == ["list", "bonds"], "only human Bond listing is supported on edge-dev-1")
    require(container["State"]["Running"], "identity is not running")
    require(container["State"].get("Health", {}).get("Status") == "healthy", "identity is not healthy")
    require(re.fullmatch(r"sha256:[0-9a-f]{64}", container["Image"]), "invalid live image id")
    require(container["Config"].get("User") == "identity", "unexpected identity runtime user")
    env = dict(v.split("=", 1) for v in container["Config"]["Env"] if "=" in v)
    require(env.get("DATABASE_URL") == "sqlite:///data/identity.db", "unexpected production database")
    mounts = [m for m in container["Mounts"] if m["Destination"] == "/data"]
    require(len(mounts) == 1 and mounts[0].get("Type") == "volume"
            and mounts[0].get("Name") == volume, "unexpected production volume")
    read_only = args in [["list", "bonds"], ["list", "business-bonds"]]
    require(read_only or (len(args) == 3 and args[0] == "create-business")
            or (len(args) == 4 and args[0] == "add-member" and args[3] in {"member", "owner"}),
            "unsupported operator operation")
    mount = f"type=volume,source={volume},target=/data"
    if read_only:
        mount += ",readonly"
    if recipient is not None:
        require(target == "edge-dev-1", "recipient verification requires edge-dev-1")
        bot_id, chat_id = recipient
        args = ["verify-telegram-recipient", "0x0sky", bot_id, chat_id]
    return ["docker", "run", "--rm", "--pull", "never", "--network", "none",
            "--read-only", "--cap-drop", "ALL", "--security-opt", "no-new-privileges",
            "--user", "identity", "--env", "DATABASE_URL=sqlite:///data/identity.db",
            "--mount", mount, "--mount", f"type=bind,source={binary},target=/operator,readonly",
            "--entrypoint", "/operator", container["Image"], *args]


def public_receipt(container, result, result_path=None, target="edge-prod-1"):
    # infra is public: a registered-user directory is operator data, not a
    # public workflow log or downloadable GitHub artifact.
    return {"image_id": container["Image"],
            "image": container["Config"]["Image"],
            "contract_label": (container["Config"].get("Labels") or {}).get("one.nilx.identity.contract"),
            "volume": TARGETS[target][1],
            **({"result_file": str(result_path)} if result_path is not None else {}),
            "row_count": len(result["bonds"]) if "bonds" in result else None,
            "status": result.get("status", "listed")}


def pub_dress_only(result):
    return {"bonds": [{"pub_dress": row["pub_dress"]} for row in result["bonds"]]}


def bot_token():
    # The product bot holds the Telegram credential. The Identity runtime is
    # token-free (nilx-one/web#692), so its environment never carries it.
    bot = json.loads(subprocess.check_output(
        ["docker", "container", "inspect", "nilx-one-bot"], text=True, stderr=subprocess.DEVNULL,
    ))[0]
    require(bot["State"]["Running"], "0x1 Bot runtime is not running")
    tokens = [entry.partition("=")[2] for entry in bot["Config"]["Env"]
              if entry.startswith("TELEGRAM_BOT_TOKEN=")]
    require(len(tokens) == 1 and re.fullmatch(r"[1-9][0-9]{0,15}:[A-Za-z0-9_-]+", tokens[0]),
            "0x1 Bot credential is unavailable")
    return tokens[0]


def send_owner_export(container, binary, args, chat_id, export):
    require(re.fullmatch(r"[1-9][0-9]{0,15}", chat_id), "invalid owner chat")
    token = bot_token()
    bot_id = token.split(":", 1)[0]
    verification = docker_command(container, binary, args, "edge-dev-1", recipient=(bot_id, chat_id))
    verified = subprocess.run(verification, capture_output=True, text=True, check=False)
    require(verified.returncode == 0, "Core operator could not verify the Telegram recipient")
    proof = json.loads(verified.stdout)
    require(isinstance(proof, dict) and proof.get("verified") is True,
            "recipient does not have a verified 0x0sky session on this bot")

    def telegram(method, payload, content_type):
        request = Request(f"https://api.telegram.org/bot{token}/{method}", data=payload,
                          headers={"Content-Type": content_type})
        with urlopen(request, timeout=30) as response:
            body = json.load(response)
        require(body.get("ok") is True, "Telegram rejected the request")
        return body["result"]

    me = telegram("getMe", b"{}", "application/json")
    require(me.get("is_bot") is True and me.get("id") == int(bot_id)
            and me.get("username", "").lower() == "nilxone_bot", "unexpected Telegram bot")
    chat = telegram("getChat", json.dumps({"chat_id": int(chat_id)}).encode(), "application/json")
    require(chat.get("id") == int(chat_id) and chat.get("type") == "private",
            "configured Telegram recipient is not a private chat")

    boundary = uuid4().hex
    prefix = (
        f'--{boundary}\r\nContent-Disposition: form-data; name="chat_id"\r\n\r\n{chat_id}\r\n'
        f'--{boundary}\r\nContent-Disposition: form-data; name="protect_content"\r\n\r\ntrue\r\n'
        f'--{boundary}\r\nContent-Disposition: form-data; name="document"; filename="pub_dress.json"\r\n'
        'Content-Type: application/json\r\n\r\n'
    ).encode()
    payload = prefix + json.dumps(export, ensure_ascii=False).encode() + f'\r\n--{boundary}--\r\n'.encode()
    message = telegram("sendDocument", payload, f"multipart/form-data; boundary={boundary}")
    require(message.get("chat", {}).get("id") == int(chat_id) and "document" in message,
            "Telegram did not confirm owner delivery")


def main():
    directory, encoded, digest, target, owner_chat_id = sys.argv[1:]
    require(target in TARGETS, "unknown operator target")
    require(re.fullmatch(r"/tmp/nilxone-operator\.[A-Za-z0-9]{10}", directory), "invalid temporary directory")
    binary = Path(directory) / "nilxone-identity-operator"
    require(binary.is_file() and not binary.is_symlink(), "missing operator binary")
    require(re.fullmatch(r"[0-9a-f]{64}", digest), "invalid tool digest")
    require(hashlib.sha256(binary.read_bytes()).hexdigest() == digest, "uploaded tool digest mismatch")
    request = json.loads(base64.b64decode(encoded, validate=True))
    require(set(request) == {"schema", "args"} and request["schema"] == 1, "unknown request schema")
    args = request["args"]
    require(isinstance(args, list) and all(isinstance(v, str) and 0 < len(v) <= 256 for v in args), "invalid arguments")
    container = json.loads(subprocess.check_output(["docker", "inspect", TARGETS[target][0]], text=True))[0]
    command = docker_command(container, str(binary), args, target)
    result = json.loads(subprocess.check_output(command, text=True))
    if target == "edge-dev-1":
        result = pub_dress_only(result)
        receipt = public_receipt(container, result, target=target)
        try:
            send_owner_export(container, str(binary), args, owner_chat_id, result)
            receipt["telegram_delivery"] = "sent"
        except (OSError, ValueError, KeyError, TypeError):
            # Telegram errors can contain the token-bearing request URL.
            receipt["telegram_delivery"] = "unconfirmed"
    else:
        result_path = Path(directory) / "result.json"
        fd = os.open(result_path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        with os.fdopen(fd, "w") as output:
            json.dump(result, output, ensure_ascii=False)
        receipt = public_receipt(container, result, result_path, target)
    print(json.dumps(receipt, ensure_ascii=False))


if __name__ == "__main__":
    main()
