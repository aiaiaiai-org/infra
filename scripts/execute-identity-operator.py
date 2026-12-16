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


SLUG = re.compile(r"[a-z_]{1,24}")
POINT = re.compile(r"-?[0-9]{1,10},-?[0-9]{1,10}")


def walk_route_args(args):
    if args == ["list", "walk-routes"]:
        return True
    if len(args) == 2 and args[0] == "retire-walk-route":
        return SLUG.fullmatch(args[1]) is not None
    return (len(args) >= 4 and args[0] == "add-walk-route" and SLUG.fullmatch(args[1]) is not None
            and all(POINT.fullmatch(point) for point in args[2:]))


def require(condition, message):
    if not condition:
        raise ValueError(message)


def docker_command(container, binary, args):
    volume = "nilxone-identity-data"
    require(container["State"]["Running"], "identity is not running")
    require(container["State"].get("Health", {}).get("Status") == "healthy", "identity is not healthy")
    require(re.fullmatch(r"sha256:[0-9a-f]{64}", container["Image"]), "invalid live image id")
    require(container["Config"].get("User") == "identity", "unexpected identity runtime user")
    env = dict(v.split("=", 1) for v in container["Config"]["Env"] if "=" in v)
    require(env.get("DATABASE_URL") == "sqlite:///data/identity.db", "unexpected production database")
    mounts = [m for m in container["Mounts"] if m["Destination"] == "/data"]
    require(len(mounts) == 1 and mounts[0].get("Type") == "volume"
            and mounts[0].get("Name") == volume, "unexpected production volume")
    read_only = args in [["list", "bonds"], ["list", "business-bonds"], ["list", "walk-routes"]]
    require(read_only or (len(args) == 3 and args[0] == "create-business")
            or (len(args) == 4 and args[0] == "add-member" and args[3] in {"member", "owner"})
            or walk_route_args(args),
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
            "volume": "nilxone-identity-data",
            "result_file": str(result_path),
            "row_count": len(result["bonds"]) if "bonds" in result
            else len(result["routes"]) if "routes" in result else None,
            "status": result.get("status", "listed")}


def main():
    directory, encoded, digest = sys.argv[1:]
    require(re.fullmatch(r"/tmp/nilxone-operator\.[A-Za-z0-9]{10}", directory), "invalid temporary directory")
    binary = Path(directory) / "nilxone-identity-operator"
    require(binary.is_file() and not binary.is_symlink(), "missing operator binary")
    require(re.fullmatch(r"[0-9a-f]{64}", digest), "invalid tool digest")
    require(hashlib.sha256(binary.read_bytes()).hexdigest() == digest, "uploaded tool digest mismatch")
    request = json.loads(base64.b64decode(encoded, validate=True))
    require(set(request) == {"schema", "args"} and request["schema"] == 1, "unknown request schema")
    args = request["args"]
    require(isinstance(args, list) and all(isinstance(v, str) and 0 < len(v) <= 256 for v in args), "invalid arguments")
    container = json.loads(subprocess.check_output(["docker", "inspect", "nilxone-identity"], text=True))[0]
    command = docker_command(container, str(binary), args)
    result = json.loads(subprocess.check_output(command, text=True))
    result_path = Path(directory) / "result.json"
    fd = os.open(result_path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    with os.fdopen(fd, "w") as output:
        json.dump(result, output, ensure_ascii=False)
    receipt = public_receipt(container, result, result_path)
    print(json.dumps(receipt, ensure_ascii=False))


if __name__ == "__main__":
    main()
