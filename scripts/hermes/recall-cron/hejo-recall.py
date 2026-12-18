"""Silent Hermes no-agent job. Only the Mac app can authorize a wake-up."""

import json
import os
import re
import secrets
import stat
import sys
import time
from contextlib import ExitStack


REQUEST = "cron-request.json"
TICK = "cron-tick.json"


def private_file(info):
    return (stat.S_ISREG(info.st_mode) and info.st_uid == os.getuid()
            and stat.S_IMODE(info.st_mode) == 0o600 and info.st_nlink == 1)


def tick(root):
    fd = os.open(REQUEST, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=root)
    with os.fdopen(fd, "rb") as source:
        info = os.fstat(fd)
        if not private_file(info) or info.st_size > 512:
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
    home = os.environ.get("HERMES_HOME", "")
    if not os.path.isabs(home):
        return 1
    with ExitStack() as stack:
        root = None
        for part in (os.path.normpath(home), "hejo_app", "recall"):
            root = os.open(part, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=root)
            stack.callback(os.close, root)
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
    except (OSError, ValueError):
        sys.exit(1)
