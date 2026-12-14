"""Serve one job per VM as the dedicated Linux controller."""
import json
import os
from pathlib import Path
import platform
import pwd
import socket
import struct
import subprocess
import sys
import uuid

LIMIT = 2 << 20
BIN = Path("/opt/studio")
HOME = Path("/run/studio")
WORK = Path("/work")
ENV = {"HOME": str(HOME), "PATH": "/opt/studio:/usr/bin:/bin", "LANG": "C.UTF-8"}


def require(condition):
    if not condition:
        raise ValueError("isolation unavailable")


def encode(obj):
    data = json.dumps(obj, separators=(",", ":")).encode()
    require(len(data) <= LIMIT)
    return data


def read_frame(stream):
    length, = struct.unpack("!I", stream.read(4))
    require(0 < length <= LIMIT)
    body = stream.read(length)
    require(len(body) == length)
    return json.loads(body.decode("utf-8"))


def send_frame(stream, obj):
    payload = encode(obj)
    stream.write(struct.pack("!I", len(payload)) + payload)
    stream.flush()


def invoke(name, data):
    result = subprocess.run(
        [str(BIN / name)], input=encode(data), stdout=subprocess.PIPE,
        stderr=subprocess.DEVNULL, check=True, timeout=50, env=ENV, cwd=WORK,
    )
    require(len(result.stdout) <= LIMIT)
    return json.loads(result.stdout)


def prepare(probe):
    require(platform.machine() == "aarch64" and platform.system() == "Linux")
    require(os.getuid() == pwd.getpwnam("studio-control").pw_uid != 0)
    require(pwd.getpwnam("studio-agent").pw_uid not in (0, os.getuid()))
    require(os.statvfs("/").f_flag & os.ST_RDONLY)
    require(HOME.stat().st_uid == os.getuid() and HOME.stat().st_mode & 0o777 == 0o700)
    require(not (set(os.listdir("/sys/class/net")) - {"lo"}))
    mounts = [line.split() for line in Path("/proc/mounts").read_text().splitlines()]
    require(not any(m[2] in {"9p", "virtiofs", "nfs", "cifs"} for m in mounts))
    for path in (HOME, WORK):
        require(any(m[1] == str(path) and m[2] == "tmpfs" for m in mounts))
    evidence = invoke("prepare-agent", probe)
    require(evidence == {**probe, "kind": "isolated"})


def serve(stream):
    probe = read_frame(stream)
    require(set(probe) == {"kind", "id", "assignment", "mode", "phase", "model", "reasoning"})
    require(str(uuid.UUID(probe["assignment"])).upper() == probe["assignment"])
    require(probe["kind"] == "probe" and probe["mode"] in ("read-only", "approval", "full-access"))
    require(probe["phase"] in ("plan", "plan-review", "implement", "test", "result-review"))
    require(probe["phase"] == "implement" or probe["mode"] == "read-only")
    prepare(probe)
    send_frame(stream, {**probe, "kind": "ready"})
    job = read_frame(stream)
    require(set(job) - {"attachments"} == (set(probe) - {"kind"}) | {"prompt", "files"})
    require(all(job[k] == v for k, v in probe.items() if k != "kind"))
    result = invoke("run-job", job)
    require(result["id"] == job["id"])
    send_frame(stream, {**result, "assignment": probe["assignment"]})


if __name__ == "__main__":
    try:
        os.umask(0o077)
        with socket.socket(socket.AF_VSOCK, socket.SOCK_STREAM) as listener:
            listener.bind((socket.VMADDR_CID_ANY, 4050))
            listener.listen(1)
            connection, peer = listener.accept()
            with connection:
                require(peer[0] == socket.VMADDR_CID_HOST)
                connection.settimeout(60)
                with connection.makefile("rwb") as stream:
                    serve(stream)
    except Exception:
        sys.exit(1)
