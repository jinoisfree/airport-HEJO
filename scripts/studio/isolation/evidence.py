#!/usr/bin/python3 -I
"""Install as seal-input and collect-result in the trusted guest image."""
import base64
import hashlib
import json
import os
from pathlib import Path
import pwd
import re
import stat
import sys
import time

HOME = Path("/run/studio")
WORK = Path("/work")
LIMIT = 2 << 20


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
        if name == "seal-input":
            seal(*sys.argv[1:], group=agent.pw_gid)
        elif name == "collect-result":
            encoded = json.dumps(collect(*sys.argv[1:], group=agent.pw_gid)).encode()
            require(len(encoded) <= LIMIT)
            sys.stdout.buffer.write(encoded)
        else:
            sys.exit(1)
    except Exception:
        sys.exit(1)
