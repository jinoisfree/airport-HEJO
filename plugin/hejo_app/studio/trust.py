"""관리자가 배포한 단기 신뢰 파일에서 앱 동의 전용 연결을 구성한다."""
import ctypes as c
import os
import stat
import struct
import sys
from contextlib import ExitStack
from pathlib import Path
from threading import Lock
from time import time
from typing import Callable

from ..errors import ApiError
from . import identity
from .bridge import StudioBridge
from .guard import require

_ROOT = Path("/private/var/db/hejo-studio")
_RECORD = struct.Struct(">8sQ32s32s20s32s20s20s")
_ERRORS = (ApiError, OSError, AttributeError, ValueError, c.ArgumentError)


def _self_token() -> bytes:
    require(sys.platform == "darwin", 403)
    system = c.CDLL(None)
    task = c.c_uint32.in_dll(system, "mach_task_self_")
    words = (c.c_uint32 * 8)()
    count = c.c_uint32(len(words))
    # mach/task_info.h TASK_AUDIT_TOKEN
    require(system.task_info(task, 15, words, c.byref(count)) == 0 and count.value == len(words), 403)
    return bytes(words)


def _snapshot():
    directory = _ROOT / str(os.geteuid())
    with ExitStack() as stack:
        parent = None
        chain = []
        for name in directory.parts:
            parent = os.open(name, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=parent)
            stack.callback(os.close, parent)
            info = os.fstat(parent)
            require(info.st_uid == 0 and not info.st_mode & 0o022, 403)
            chain.append((info.st_dev, info.st_ino))
        fd = os.open("trust.v1", os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=parent)
        stack.callback(os.close, fd)
        info = os.fstat(fd)
        require(stat.S_ISREG(info.st_mode) and stat.S_IMODE(info.st_mode) == 0o440
                and info.st_uid == 0 and info.st_gid == os.getegid()
                and info.st_nlink == 1 and info.st_size == _RECORD.size, 403)
        data = os.read(fd, _RECORD.size + 1)
        after = os.fstat(fd)
        require(len(data) == _RECORD.size and info.st_ctime_ns == after.st_ctime_ns
                and info.st_mtime_ns == after.st_mtime_ns, 403)

    magic, expiry, server, app, app_hash, python, python_hash, leaf = _RECORD.unpack(data)
    require(magic == b"HEJOTR01" and all(map(any, (server, app, app_hash, python, python_hash, leaf))), 403)
    now = time()
    require(now < expiry <= now + 300, 403)
    require(python == _self_token() and identity._matches(python, python_hash.hex()), 403)
    require(identity._matches(app, app_hash.hex(), leaf_hash=leaf.hex()), 403)
    require(time() < expiry, 403)
    version = (chain, info.st_dev, info.st_ino, info.st_ctime_ns, info.st_mtime_ns, data)
    return directory, (app, app_hash.hex()), version


def load_consent() -> Callable[[str, str, dict], bool] | None:
    try:
        initial = _snapshot()
    except _ERRORS:
        return None
    directory, pin, _ = initial
    bridge = StudioBridge(directory / "session", lambda _: False, lambda _: None, consent_pin=pin)
    lock = Lock()
    revoked = False

    def valid():
        nonlocal revoked
        try:
            if not revoked and _snapshot() == initial:
                return True
        except _ERRORS:
            pass
        revoked = True
        return False

    def consent(profile, operation, body):
        with lock:
            if not valid():
                return False
            try:
                consumed = bridge.consent(profile, operation, body)
            except _ERRORS:
                consumed = False
            return valid() and consumed is True

    return consent
