"""Silent Hermes no-agent job. Only the Mac app can authorize a wake-up."""

import json
import os
import plistlib
import re
import secrets
import stat
import subprocess
import sys
import time
from contextlib import ExitStack
from uuid import UUID
from xml.parsers.expat import ExpatError


REQUEST = "cron-request.json"
TICK = "cron-tick.json"


def private_file(info):
    return (stat.S_ISREG(info.st_mode) and info.st_uid == os.getuid()
            and stat.S_IMODE(info.st_mode) == 0o600 and info.st_nlink == 1)


def directory(stack, name, parent=None):
    fd = os.open(name, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=parent)
    stack.callback(os.close, fd)
    return fd


def dedicated_root(stack, mount):
    expected = os.environ.get("HEJO_RECALL_VOLUME_UUID", "").lower()
    if (not mount.startswith("/") or mount.startswith("//") or mount == "/"
            or os.path.normpath(mount) != mount or str(UUID(expected)) != expected):
        raise ValueError
    root = directory(stack, "/")
    for part in mount[1:].split("/"):
        root = directory(stack, part, root)
    volume = os.fstat(root)
    result = subprocess.run(
        ["/usr/sbin/diskutil", "info", "-plist", mount], check=True, timeout=5,
        stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
    )
    data = plistlib.loads(result.stdout)
    if (not isinstance(data, dict) or data.get("MountPoint") != mount
            or not isinstance(data.get("VolumeUUID"), str)
            or data["VolumeUUID"].lower() != expected
            or data.get("FileVault") is not True or data.get("SolidState") is not True
            or data.get("Internal") is not False or data.get("GlobalPermissionsEnabled") is not True
            or data.get("Locked", False) is not False or data.get("Writable", True) is not True
            or data.get("Encryption", True) is not True
            or not os.path.samestat(volume, os.lstat(mount))):
        raise PermissionError
    for name in ("hejo_app", "recall"):
        root = directory(stack, name, root)
        info = os.fstat(root)
        if (info.st_dev != volume.st_dev or info.st_uid != os.getuid()
                or stat.S_IMODE(info.st_mode) != 0o700):
            raise PermissionError
    return root


def tick(root, mount=None):
    fd = os.open(REQUEST, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=root)
    with os.fdopen(fd, "rb") as source:
        info = os.fstat(fd)
        if (not private_file(info) or info.st_size > 512
                or (mount is not None and info.st_dev != os.fstat(root).st_dev)):
            raise PermissionError
        pairs = json.loads(source.read(513).decode(), object_pairs_hook=lambda items: tuple(items))
    if not isinstance(pairs, tuple) or len(pairs) != 2:
        raise ValueError
    request = dict(pairs)
    nonce, expires = request.get("nonce"), request.get("expires")
    if (not isinstance(nonce, str) or not re.fullmatch("[0-9a-f]{32}", nonce)
            or type(expires) is not int):
        raise ValueError
    now = int(time.time())
    if expires <= now or expires > now + 86400:
        return
    try:
        previous = os.stat(TICK, dir_fd=root, follow_symlinks=False)
    except FileNotFoundError:
        pass
    else:
        if not private_file(previous):
            raise PermissionError
    temporary = ".tick-" + secrets.token_hex(16)
    fd = os.open(temporary, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600, dir_fd=root)
    try:
        with os.fdopen(fd, "w") as output:
            os.fchmod(fd, 0o600)
            json.dump({"nonce": nonce, "at": now}, output)
        if mount is not None:
            with ExitStack() as stack:
                verified = dedicated_root(stack, mount)
                if not os.path.samestat(os.fstat(root), os.fstat(verified)):
                    raise PermissionError
        current = os.stat(REQUEST, dir_fd=root, follow_symlinks=False)
        if (private_file(current) and os.path.samestat(info, current)
                and current.st_ctime_ns == info.st_ctime_ns and expires > time.time()):
            os.replace(temporary, TICK, src_dir_fd=root, dst_dir_fd=root)
            return
    finally:
        try:
            os.unlink(temporary, dir_fd=root)
        except FileNotFoundError:
            pass


def main():
    with ExitStack() as stack:
        mount = os.environ.get("HEJO_RECALL_MOUNT")
        if mount is not None:
            tick(dedicated_root(stack, mount), mount)
            return 0
        home = os.environ.get("HERMES_HOME", "")
        if not os.path.isabs(home):
            return 1
        root = None
        for part in (os.path.normpath(home), "hejo_app", "recall"):
            root = directory(stack, part, root)
            info = os.fstat(root)
            if info.st_uid != os.getuid() or info.st_mode & 0o022:
                raise PermissionError
        if stat.S_IMODE(info.st_mode) != 0o700:
            raise PermissionError
        tick(root)
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except FileNotFoundError:
        pass  # The app has not opted in or has removed the request.
    except (OSError, ValueError, subprocess.SubprocessError, plistlib.InvalidFileException,
            ExpatError):
        sys.exit(1)
