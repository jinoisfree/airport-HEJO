#!/usr/bin/python3 -I
"""Guest controller entry points, installed under their command names."""
import base64
import hashlib
import json
import os
from pathlib import Path
import pwd
import re
import socket
import stat
import struct
import subprocess
import sys
import time

HOME = Path("/run/studio")
WORK = Path("/work")
LIMIT = 2 << 20
BIN = Path("/opt/studio")
CGROUP = Path("/sys/fs/cgroup/studio-agent")


def require(ok):
    if not ok:
        raise ValueError("invalid job evidence")


def digest(data):
    return hashlib.sha256(data).hexdigest()


def read_file(path, mode, maximum, group=None):
    fd = os.open(path, os.O_RDONLY | os.O_NONBLOCK | os.O_NOFOLLOW)
    with os.fdopen(fd, "rb") as stream:
        meta = os.fstat(fd)
        require(stat.S_ISREG(meta.st_mode) and meta.st_nlink == 1)
        require(meta.st_uid == os.getuid() and stat.S_IMODE(meta.st_mode) == mode)
        require(group is None or meta.st_gid == group)
        data = stream.read(maximum + 1)
        require(len(data) <= maximum)
        return data


def check_home():
    meta = HOME.lstat()
    require(stat.S_ISDIR(meta.st_mode) and meta.st_uid == os.getuid())
    require(stat.S_IMODE(meta.st_mode) == 0o700)


def snapshot(group, writable, sealing):
    # Only the controller owns directory entries. Agent changes are limited to
    # the original inodes, even during implementation.
    files = {}
    total = 0
    mode = 0o660 if writable else 0o440

    def walk(directory):
        nonlocal total
        meta = directory.lstat()
        require(stat.S_ISDIR(meta.st_mode) and meta.st_uid == os.getuid())
        if sealing:
            require(stat.S_IMODE(meta.st_mode) == 0o700)
        else:
            require(stat.S_IMODE(meta.st_mode) == 0o550 and meta.st_gid == group)
        for path in directory.iterdir():
            require(re.fullmatch(r"[A-Za-z0-9_-][A-Za-z0-9_.-]*", path.name))
            if stat.S_ISDIR(path.lstat().st_mode):
                walk(path)
                continue
            meta = path.lstat()
            name = path.relative_to(WORK).as_posix()
            require(len(name) <= 240 and len(files) < 128)
            content = read_file(path, 0o600 if sealing else mode, 512 * 1024,
                                None if sealing else group)
            total += len(content)
            require(total <= LIMIT)
            if sealing:
                os.chown(path, -1, group, follow_symlinks=False)
                path.chmod(mode)
            files[name] = (meta.st_ino, content)
        if sealing:
            os.chown(directory, -1, group, follow_symlinks=False)
            directory.chmod(0o550)

    walk(WORK)
    return files


def hashes(files):
    return {name: digest(value) for name, (_, value) in files.items()}


def publish(name, event):
    data = json.dumps(event, separators=(",", ":")).encode()
    require(len(data) <= LIMIT)
    staging = HOME / (name + ".tmp")
    with os.fdopen(os.open(staging, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600), "wb") as stream:
        stream.write(data)
        stream.flush()
        os.fsync(stream.fileno())
    require(not (HOME / name).exists())
    os.rename(staging, HOME / name)


def image_binary(name):
    path = BIN / name
    meta = path.lstat()
    require(stat.S_ISREG(meta.st_mode) and meta.st_uid == 0 and not meta.st_mode & 0o022)
    require(os.statvfs(path).f_flag & os.ST_RDONLY)
    return path


def cli_support():
    executable = image_binary("paseo")
    for action, options in (("run", ("--model", "--thinking", "--mode", "--json")),
                            ("send", ("--prompt-file",))):
        help_text = subprocess.run(
            [str(executable), action, "--help"], cwd=HOME, stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=3, check=True,
            env={"HOME": str(HOME), "LANG": "C.UTF-8", "PATH": "/opt/studio:/usr/bin:/bin"},
        ).stdout.decode()
        for flag in options:
            require(re.search(r"(?<![\w-])" + re.escape(flag) + r"(?![\w-])", help_text))


def observe(action, request):
    # One guest-local control socket. No task-selected address, path or command.
    path = HOME / "observer.sock"
    meta = path.lstat()
    require(stat.S_ISSOCK(meta.st_mode) and meta.st_uid == os.getuid())
    require(stat.S_IMODE(meta.st_mode) == 0o600)
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as client:
        client.settimeout(30)
        client.connect(str(path))
        credentials = client.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED, 12)
        pid, uid, gid = struct.unpack("3i", credentials)
        require(pid > 1 and uid == os.getuid() and gid == os.getgid())
        require(os.path.samefile(f"/proc/{pid}/exe", image_binary("studio-observer")))
        payload = json.dumps(dict(action=action, request=request)).encode()
        require(len(payload) <= LIMIT)
        client.sendall(struct.pack("!I", len(payload)) + payload)
        with client.makefile("rb") as stream:
            size, = struct.unpack("!I", stream.read(4))
            require(0 < size <= LIMIT)
            body = stream.read(size)
            require(len(body) == size)
    response = json.loads(body.decode())
    require(response["request"] == request and response["action"] == action)
    return response["observations"]


def check_stopped():
    meta = CGROUP.lstat()
    require(stat.S_ISDIR(meta.st_mode) and meta.st_uid == 0 and not meta.st_mode & 0o022)
    require("populated 0" in (CGROUP / "cgroup.events").read_text().splitlines())


def prepare_agent(probe, agent):
    check_home()
    require(probe["kind"] == "probe" and not any(WORK.iterdir()))
    require(probe["mode"] in ("read-only", "approval", "full-access"))
    require(probe["phase"] in ("plan", "plan-review", "implement", "test", "result-review"))
    require(probe["phase"] == "implement" or probe["mode"] == "read-only")
    require(agent.pw_gid in os.getgroups() and agent.pw_gid not in (0, os.getgid()))
    cli_support()
    report = observe("probe", probe)
    require(type(report["uid"]) is int and type(report["gid"]) is int)
    require(report["uid"] == agent.pw_uid and report["gid"] == agent.pw_gid)
    require(report["capability"] == [probe["model"], probe["reasoning"], probe["mode"]])
    for key in ("daemonReady", "relayReady", "noPrivilege", "networkDenied",
                "hostDenied", "remoteWriteDenied", "controllerDenied", "workConfined"):
        require(report[key] is True)
    check_stopped()
    publish("prepared.json", probe)
    return {**probe, "kind": "isolated"}


def complete_agent(job, task, phase, agent):
    check_home()
    probe = json.loads(read_file(HOME / "prepared.json", 0o600, LIMIT))
    sealed = json.loads(read_file(HOME / "sealed.json", 0o600, LIMIT))
    for data in (probe, sealed):
        require((data["id"], data["phase"]) == (job, phase))
    require(sealed["writable"] == (phase == "implement" and probe["mode"] != "read-only"))
    request = dict(probe=probe, task=task, inputs=sealed["inputs"])
    observed = observe("wait", request)
    require(type(observed["uid"]) is int and observed["uid"] == agent.pw_uid)
    require(observed["state"] == "exited")
    require(type(observed["exitCode"]) is int and observed["exitCode"] == 0)
    check_stopped()
    files = snapshot(agent.pw_gid, sealed["writable"], False)
    require(sealed["inodes"] == {name: inode for name, (inode, _) in files.items()})
    outputs = hashes(files)
    require(observed["outputs"] == outputs)
    require(sealed["writable"] or outputs == sealed["inputs"])
    output = observed["output"]
    require(isinstance(output, str))
    event = dict(id=job, task=task, phase=phase, state="exited", writersStopped=True,
                 exitCode=observed["exitCode"], inputs=sealed["inputs"], outputs=outputs,
                 output=output, outputSHA256=digest(output.encode()))
    if phase == "test":
        test = observed["test"]
        require(test["targets"] == outputs and test["task"] == task)
        require(type(test["exitCode"]) is int and test["exitCode"] == 0)
        event["testExitCode"] = test["exitCode"]
    if phase in ("plan-review", "result-review"):
        require(observed["review"] == dict(task=task, targets=outputs, verdict="APPROVED"))
        event["review"] = observed["review"]
    publish("completion.json", event)


def seal(job, phase, mode, group):
    check_home()
    require(phase in ("plan", "plan-review", "implement", "test", "result-review"))
    require(mode in ("approval", "full-access", "read-only"))
    require(phase == "implement" or mode == "read-only")
    writable = phase == "implement" and mode != "read-only"
    require(not (HOME / "completion.json").exists())
    files = snapshot(group, writable, True)
    record = dict(id=job, phase=phase, writable=writable, inputs=hashes(files),
                  inodes={name: inode for name, (inode, _) in files.items()})
    with os.fdopen(os.open(HOME / "sealed.json", os.O_WRONLY | os.O_CREAT | os.O_EXCL,
                           0o600), "w") as stream:
        json.dump(record, stream)


def collect(job, task, phase, group):
    check_home()
    sealed = json.loads(read_file(HOME / "sealed.json", 0o600, LIMIT))
    require((sealed["id"], sealed["phase"]) == (job, phase))
    # Controller publishes a single atomic completion after reaping all writers.
    deadline = time.monotonic() + 35
    while not (HOME / "completion.json").exists():
        require(time.monotonic() < deadline)
        time.sleep(0.1)
    with (HOME / "consumed").open("xb"):
        pass
    event = json.loads(read_file(HOME / "completion.json", 0o600, LIMIT))
    require((event["id"], event["task"], event["phase"]) == (job, task, phase))
    require(event["state"] == "exited" and event["writersStopped"] is True)
    require(type(event["exitCode"]) is int and event["exitCode"] == 0)
    require(event["inputs"] == sealed["inputs"])
    files = snapshot(group, sealed["writable"], False)
    require(sealed["inodes"] == {name: inode for name, (inode, _) in files.items()})
    require(event["outputs"] == hashes(files))
    if not sealed["writable"]:
        require(event["outputs"] == sealed["inputs"])
    if phase == "test":
        require(type(event["testExitCode"]) is int and event["testExitCode"] == 0)
    if phase in ("plan-review", "result-review"):
        require(event["review"] == dict(task=task, targets=sealed["inputs"], verdict="APPROVED"))
    output = event["output"]
    require(isinstance(output, str) and event["outputSHA256"] == digest(output.encode()))
    artifacts = {name: base64.b64encode(data).decode() for name, (_, data) in files.items()
                 if sealed["writable"]}
    return dict(id=job, passed=True, output=output, files=artifacts)


if __name__ == "__main__":
    try:
        os.umask(0o077)
        require(os.getuid() == pwd.getpwnam("studio-control").pw_uid != 0)
        agent = pwd.getpwnam("studio-agent")
        require(agent.pw_uid not in (0, os.getuid()))
        name = Path(sys.argv[0]).name
        if name == "prepare-agent":
            payload = sys.stdin.buffer.read(LIMIT + 1)
            require(len(payload) <= LIMIT)
            print(json.dumps(prepare_agent(json.loads(payload), agent)))
        elif name == "complete-agent":
            complete_agent(*sys.argv[1:], agent=agent)
        elif name == "seal-input":
            seal(*sys.argv[1:], group=agent.pw_gid)
        elif name == "collect-result":
            encoded = json.dumps(collect(*sys.argv[1:], group=agent.pw_gid)).encode()
            require(len(encoded) <= LIMIT)
            sys.stdout.buffer.write(encoded)
        else:
            sys.exit(1)
    except Exception:
        sys.exit(1)
