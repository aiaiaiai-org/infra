# © 2026 aiaiaiai · aiaiaiai.org

"""Execute an attested Identity operator request on the target host."""

import base64
import hashlib
import http.client
import json
import os
from pathlib import Path
import re
import subprocess
import sys
from urllib.parse import urlencode
from uuid import uuid4


class OperatorError(ValueError):
    pass


def require(condition, message):
    if not condition:
        raise OperatorError(message)


def docker_command(container, binary, args, volume="nilxone-identity-data"):
    require(container["State"]["Running"], "identity is not running")
    require(container["State"].get("Health", {}).get("Status") == "healthy", "identity is not healthy")
    require(re.fullmatch(r"sha256:[0-9a-f]{64}", container["Image"]), "invalid live image id")
    require(container["Config"].get("User") == "identity", "unexpected identity runtime user")
    env = dict(v.split("=", 1) for v in container["Config"]["Env"] if "=" in v)
    require(env.get("DATABASE_URL") == "sqlite:///data/identity.db", "unexpected production database")
    mounts = [m for m in container["Mounts"] if m["Destination"] == "/data"]
    require(len(mounts) == 1 and mounts[0].get("Type") == "volume"
            and mounts[0].get("Name") == volume, "unexpected production volume")
    read_only = args in [["list", "bonds"], ["list", "business-bonds"]] or (
        len(args) == 3 and args[:2] == ["list", "telegram-admin-recipients"]
        and re.fullmatch(r"[1-9][0-9]{0,15}", args[2]) is not None
    )
    require(read_only or (len(args) == 3 and args[0] == "create-business")
            or (len(args) == 4 and args[0] == "add-member" and args[3] in {"member", "owner"}),
            "unsupported operator operation")
    mount = f"type=volume,source={volume},target=/data"
    if read_only:
        mount += ",readonly"
    return ["docker", "run", "--rm", "--pull", "never", "--network", "none",
            "--read-only", "--cap-drop", "ALL", "--security-opt", "no-new-privileges",
            "--user", "identity", "--env", "DATABASE_URL=sqlite:///data/identity.db",
            "--mount", mount, "--mount", f"type=bind,source={binary},target=/operator,readonly",
            "--entrypoint", "/operator", container["Image"], *args]


def public_receipt(container, result, result_path):
    # infra is public: a registered-user directory is operator data, not a
    # public workflow log or downloadable GitHub artifact.
    return {"image_id": container["Image"],
            "image": container["Config"]["Image"],
            "contract_label": (container["Config"].get("Labels") or {}).get("one.nilx.identity.contract"),
            "volume": "nilxone-identity-data", "result_file": str(result_path),
            "row_count": len(result["bonds"]) if "bonds" in result else None,
            "status": result.get("status", "listed")}


def inspect_container(name):
    return json.loads(subprocess.check_output(
        ["docker", "container", "inspect", name], text=True, stderr=subprocess.DEVNULL,
    ))[0]


def report_identity():
    candidates = subprocess.check_output(
        ["docker", "ps", "--format", "{{.Names}}"], text=True, stderr=subprocess.DEVNULL,
    ).splitlines()
    identities = {"nilxone-identity", "nilxone-identity-fresh"}.intersection(candidates)
    require(len(identities) == 1, "expected exactly one running Identity container")
    identity = inspect_container(identities.pop())
    network = identity["NetworkSettings"]["Networks"].get("nilx-candidate", {})
    require("nilxone-identity" in (network.get("Aliases") or []), "Identity lacks the Web upstream alias")
    require(re.fullmatch(r"ghcr\.io/nilx-one/0x1-identity(?::[0-9a-f]{40}|@sha256:[0-9a-f]{64})",
                         identity["Config"]["Image"]), "unexpected Identity image source")
    volumes = [m["Name"] for m in identity["Mounts"] if m["Destination"] == "/data"
               and m["Type"] == "volume"]
    require(len(volumes) == 1 and volumes[0] in {"nilxone-identity-data", "nilxone-identity-fresh-data"},
            "unexpected live Identity data volume")
    return identity, volumes[0]


def telegram(token, method, body, content_type="application/x-www-form-urlencoded"):
    connection = http.client.HTTPSConnection("api.telegram.org", timeout=30)
    try:
        connection.request("POST", f"/bot{token}/{method}", body, {"Content-Type": content_type})
        response = connection.getresponse()
        require(response.status == 200, f"Telegram {method} failed (HTTP {response.status})")
        data = json.load(response)
        require(data.get("ok") is True and isinstance(data.get("result"), dict), f"Telegram {method} failed")
        return data["result"]
    except (OSError, http.client.HTTPException, ValueError) as error:
        raise OperatorError(f"Telegram {method} could not be confirmed") from error
    finally:
        connection.close()


def report_bot():
    bot = inspect_container("nilx-one-bot")
    require(bot["State"]["Running"], "0x1 Bot runtime is not running")
    tokens = [entry.partition("=")[2] for entry in bot["Config"]["Env"]
              if entry.startswith("TELEGRAM_BOT_TOKEN=")]
    require(len(tokens) == 1 and re.fullmatch(r"[0-9]+:[A-Za-z0-9_-]+", tokens[0]),
            "0x1 Bot credential is unavailable")
    token = tokens[0]
    me = telegram(token, "getMe", b"")
    require(me.get("is_bot") is True and me.get("username", "").lower() == "nilxone_bot",
            "unexpected Telegram bot")
    bot_id = me.get("id")
    require(type(bot_id) is int and 0 < bot_id < 10**16 and str(bot_id) == token.split(":", 1)[0],
            "unexpected Telegram bot ID")
    return token, bot_id


def is_private_chat(token, chat_id):
    chat = telegram(token, "getChat", urlencode({"chat_id": chat_id}).encode())
    return chat.get("id") == chat_id and chat.get("type") == "private"


def send_report(token, chat_id, addresses):
    boundary = uuid4().hex
    fields = {"chat_id": str(chat_id), "protect_content": "true",
              "caption": f"0x1 · Registered Bonds: {len(addresses)}"}
    parts = [
        f'--{boundary}\r\nContent-Disposition: form-data; name="{name}"\r\n\r\n{value}\r\n'.encode()
        for name, value in fields.items()
    ]
    parts.append((f'--{boundary}\r\nContent-Disposition: form-data; name="document"; '
                  'filename="0x1-pub-dress.txt"\r\nContent-Type: text/plain; charset=utf-8\r\n\r\n').encode())
    parts.append(("\n".join(addresses) + "\n").encode())
    parts.append(f"\r\n--{boundary}--\r\n".encode())
    message = telegram(token, "sendDocument", b"".join(parts), f"multipart/form-data; boundary={boundary}")
    require(message.get("chat", {}).get("id") == chat_id and message["chat"].get("type") == "private"
            and isinstance(message.get("message_id"), int) and message.get("document"),
            "Telegram did not confirm private delivery")


def deliver_report(result, admin_chat_ids, token, send):
    addresses = [bond["pub_dress"] for bond in result["bonds"]]
    require(all(isinstance(address, str) and address and address.splitlines() == [address]
                for address in addresses), "invalid pub_dress row")
    recipients = admin_chat_ids()
    receipt = {"row_count": len(addresses), "eligible": len(recipients),
               "ready": 0, "sent": 0, "skipped": 0, "unconfirmed": 0}
    for chat_id in recipients:
        try:
            private = is_private_chat(token, chat_id)
        except OperatorError:
            private = False
        if not private or (send and chat_id not in admin_chat_ids()):
            receipt["skipped"] += 1
            continue
        receipt["ready"] += 1
        if send:
            try:
                send_report(token, chat_id, addresses)
            except OperatorError:
                # Telegram may have accepted the document before an error.
                # Never auto-retry an uncertain delivery.
                receipt["unconfirmed"] += 1
            else:
                receipt["sent"] += 1
    return receipt


def main():
    directory, encoded, digest, *report = sys.argv[1:]
    require(re.fullmatch(r"/tmp/nilxone-operator\.[A-Za-z0-9]{10}", directory), "invalid temporary directory")
    binary = Path(directory) / "nilxone-identity-operator"
    require(binary.is_file() and not binary.is_symlink(), "missing operator binary")
    require(re.fullmatch(r"[0-9a-f]{64}", digest), "invalid tool digest")
    require(hashlib.sha256(binary.read_bytes()).hexdigest() == digest, "uploaded tool digest mismatch")
    request = json.loads(base64.b64decode(encoded, validate=True))
    require(set(request) == {"schema", "args"} and request["schema"] == 1, "unknown request schema")
    args = request["args"]
    require(isinstance(args, list) and all(isinstance(v, str) and 0 < len(v) <= 256 for v in args), "invalid arguments")
    if report:
        require(args == ["list", "bonds"], "export accepts only the human Bond listing")
        require(report in [["preview"], ["send"]], "invalid export mode")
        require(os.uname().nodename == "edge-dev-1", "unexpected report host")
        container, volume = report_identity()
        token, bot_id = report_bot()

        def run_read_only(command_args):
            command = docker_command(container, str(binary), command_args, volume)
            return json.loads(subprocess.check_output(command, text=True, stderr=subprocess.DEVNULL))

        def admin_chat_ids():
            recipients = run_read_only(["list", "telegram-admin-recipients", str(bot_id)])["chat_ids"]
            require(isinstance(recipients, list)
                    and all(type(chat_id) is int and 0 < chat_id < 10**16 for chat_id in recipients),
                    "invalid administrator recipient projection")
            return sorted(set(recipients))

        result = run_read_only(args)
        print(json.dumps(deliver_report(result, admin_chat_ids, token, report == ["send"])))
        return
    container = inspect_container("nilxone-identity")
    command = docker_command(container, str(binary), args)
    result = json.loads(subprocess.check_output(command, text=True))
    result_path = Path(directory) / "result.json"
    fd = os.open(result_path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    with os.fdopen(fd, "w") as output:
        json.dump(result, output, ensure_ascii=False)
    print(json.dumps(public_receipt(container, result, result_path), ensure_ascii=False))


if __name__ == "__main__":
    try:
        main()
    except Exception as error:
        if len(sys.argv) == 4:
            raise
        if isinstance(error, OperatorError):
            print(str(error), file=sys.stderr)
        sys.exit("Private export could not be confirmed. Check with the verified administrators before requesting another export.")
