"""실시간 도구 호출 하나와 로컬 요청 하나를 연결한다. 카드와 값은 웹 UI에만 있다.

양쪽이 독립적으로 아는 호출 문맥과 두 난수로 대조한다. 문맥은 별도 자격 증명이
아니므로 웹 UI가 검증한 이벤트와 live 판정이 반드시 함께 있어야 한다.
"""

import hashlib
import hmac
import json
import os
import secrets
import select
import socket
import stat
import struct
import sys
import tempfile
from contextlib import ExitStack, contextmanager
from pathlib import Path
from threading import BoundedSemaphore
from time import monotonic, sleep

from .secure_input import (
    FAILED, FINISH_GRACE_SECONDS, MAX_PENDING, NOT_ENTERED, RESULT_STATES, TTL_SECONDS, UNCONFIRMED, result_body,
    ScreenResult, checked_mode, validate_result,
)
from .secure_input_tool import CDP_TIMEOUT, _parse, failed

_CLIENTS = BoundedSemaphore(MAX_PENDING)
_JOIN_SECONDS = 3.0
_RESULT_SECONDS = TTL_SECONDS + FINISH_GRACE_SECONDS + CDP_TIMEOUT + 5
_POLL = 0.025
_SIZE = 32  # 난수와 SHA-256 대조값
_SCREEN_REDIRECT = 0x80  # 대조값에 포함되는 상태 바이트의 상위 비트. 기존 응답은 그대로 둔다.


def _require(ok):
    if not ok:
        raise ValueError


def _remaining(deadline):
    left = deadline - monotonic()
    if left <= 0:
        raise TimeoutError
    return left


def _endpoint(root, profile, session, args):
    _require(root.is_absolute() and all(isinstance(s, str) and s.strip() for s in (profile, session)))
    _require(_parse(args) is not None)
    identity = json.dumps([profile, session], separators=(",", ":")).encode()
    name = hashlib.sha256(identity).hexdigest()[:32]
    # strip 등 표시용 변환 전 원래 인자를 대조한다. `show`(wait 전용)가 있으면 그것도 대조한다.
    shown = [args["show"]] if "show" in args else []
    context = json.dumps([profile, session, args["mode"], args["label"], *shown], separators=(",", ":")).encode()
    return root / "hejo_app" / "si" / name, context


def _directories(path, create=False):
    info = []
    for folder in (path.parents[2], path.parents[1], path.parent):
        if create and folder != path.parents[2]:
            folder.mkdir(mode=0o700, exist_ok=True)
        entry = folder.lstat()
        _require(stat.S_ISDIR(entry.st_mode) and entry.st_uid == os.geteuid() and not entry.st_mode & 0o022)
        if folder == path.parent:
            _require(stat.S_IMODE(entry.st_mode) == 0o700)
        info.append((entry.st_dev, entry.st_ino))
    return info


def _socket_info(path):
    entry = path.lstat()
    _require(stat.S_ISSOCK(entry.st_mode) and entry.st_uid == os.geteuid())
    return entry


def _remove_socket(path, directory, bound):
    # 권한이 중간에 변경되어도 원래 디렉터리에서 만든 소켓만 제거한다.
    fd = os.open(path.parent, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        info = os.fstat(fd)
        _require(directory == (info.st_dev, info.st_ino))
        current = os.stat(path.name, dir_fd=fd, follow_symlinks=False)
        if stat.S_ISSOCK(current.st_mode) and os.path.samestat(bound, current):
            os.unlink(path.name, dir_fd=fd)
    finally:
        os.close(fd)


def _unchanged(path, directories, bound):
    current = _socket_info(path)
    return (stat.S_IMODE(current.st_mode) == 0o600 and os.path.samestat(bound, current)
            and _directories(path) == directories)


@contextmanager
def _address(path):
    # macOS 임시 홈도 sun_path 한도를 넘는다. 프로세스 cwd는 바꾸지 않고
    # bind/connect 동안만 별칭을 쓴다. 소켓 자체는 항상 원래 개인 폴더에 있다.
    if len(os.fsencode(path)) < (104 if sys.platform == "darwin" else 108):
        yield str(path)
        return
    with tempfile.TemporaryDirectory(dir="/tmp") as short:
        alias = Path(short) / "s"
        alias.symlink_to(path.parent, target_is_directory=True)
        _require(os.path.samestat(alias.stat(), path.parent.lstat()))
        yield str(alias / path.name)


def _peer_uid(channel):
    if sys.platform == "darwin":
        # sys/un.h LOCAL_PEERCRED, struct xucred
        version, uid = struct.unpack_from("=II", channel.getsockopt(0, 1, 128))
        _require(version == 0)
        return uid
    pid, uid, _ = struct.unpack("=iII", channel.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED, 12))
    _require(pid > 0)
    return uid


def _read(channel, size, deadline):
    data = bytearray()
    while len(data) < size:
        channel.settimeout(_remaining(deadline))
        chunk = channel.recv(size - len(data))
        _require(chunk)
        data.extend(chunk)
    return bytes(data)


def _tag(context, challenges, role):
    return hmac.digest(context, challenges + role, "sha256")


def _result(status, length, mode):
    return json.dumps(result_body(status, length, mode), separators=(",", ":"))


def _ready(path, deadline):
    while True:
        try:
            directories = _directories(path)
            bound = _socket_info(path)
            if _unchanged(path, directories, bound):
                return directories, bound
        except FileNotFoundError:
            pass  # 아직 이벤트가 도착하지 않았다. connect 이후에는 재시도하지 않는다.
        sleep(min(_POLL, _remaining(deadline)))


def request(root, profile, session, args):
    """등록된 도구에서 한 번 연결한다. 같은 프로세스에서도 웹 런타임을 열지 않는다."""
    if not _CLIENTS.acquire(blocking=False):
        return failed("ipc_busy")
    stage = "ipc_endpoint"
    try:
        deadline = monotonic() + _JOIN_SECONDS
        path, context = _endpoint(root, profile, session, args)
        directories, bound = _ready(path, deadline)
        with socket.socket(socket.AF_UNIX) as channel:
            stage = "ipc_connect"
            with _address(path) as address:
                channel.settimeout(_remaining(deadline))
                channel.connect(address)
            _require(_peer_uid(channel) == os.geteuid() and _unchanged(path, directories, bound))
            stage = "ipc_challenge"
            nonce = secrets.token_bytes(_SIZE)
            channel.sendall(nonce)
            challenges = nonce + _read(channel, _SIZE, deadline)
            # 결과를 기다리기 전에 양쪽이 화면 전환을 대조한다. 일반 입력은 기존 기한을 유지한다.
            proof = _read(channel, _SIZE, deadline)
            redirected = hmac.compare_digest(proof, _tag(context, challenges, b"web-screen"))
            mode = args["mode"]
            if redirected:
                mode = checked_mode(mode, "screen")
                _require(mode != args["mode"])
            else:
                _require(hmac.compare_digest(proof, _tag(context, challenges, b"web")))
            # 마지막 대조값을 보내기 시작하면 상대가 이미 요청을 처리했을 수 있다.
            stage = "ipc_response"
            channel.sendall(_tag(context, challenges, b"tool-screen" if redirected else b"tool"))
            if mode == "screen":
                # 화면 연결과 최초 연결 전 만료는 웹의 요청 저장소가 관리한다.
                # 결과 시작 또는 EOF까지 기다리되, 부분 응답과 끝맺음은 기한 안에 검증한다.
                select.select([channel], [], [])
                deadline = monotonic() + _JOIN_SECONDS
            else:
                deadline = monotonic() + _RESULT_SECONDS
            payload = _read(channel, 2, deadline)
            _require(hmac.compare_digest(_read(channel, _SIZE, deadline), _tag(context, challenges, payload)))
            channel.settimeout(_remaining(deadline))
            _require(not channel.recv(1))
            code, length = payload
            _require(bool(code & _SCREEN_REDIRECT) == redirected)
            result = _result(RESULT_STATES[code & ~_SCREEN_REDIRECT], length, mode)
            return ScreenResult(result) if redirected else result
    except Exception:
        if stage == "ipc_response":
            return _result(UNCONFIRMED, 0, args["mode"])
        return failed(stage)
    finally:
        _CLIENTS.release()


def serve(root, profile, session, args, live, perform, *, effective_mode=None):
    """검증된 tool.start 작업 스레드 전용. 추가 연결·데이터·EOF는 대기를 무효화한다."""
    bound = None
    stage = "ipc_bind"
    try:
        deadline = monotonic() + _JOIN_SECONDS
        _require(live())
        path, context = _endpoint(root, profile, session, args)
        mode = checked_mode(args["mode"], effective_mode)
        redirect = _SCREEN_REDIRECT if mode != args["mode"] else 0
        directories = _directories(path, create=True)
        # 도구는 EOF 직후 같은 세션으로 다시 요청할 수 있다. 경로를 먼저 정리하고 연결을 닫는다.
        with socket.socket(socket.AF_UNIX) as listener, ExitStack() as connections:
            try:
                with _address(path) as address:
                    listener.bind(address)
                    bound = _socket_info(path)
                listener.listen(1)
                path.chmod(0o600, follow_symlinks=False)
                stage = "ipc_accept"
                while not select.select([listener], [], [], min(_POLL, _remaining(deadline)))[0]:
                    _require(live() and _unchanged(path, directories, bound))
                listener.setblocking(False)
                channel, _ = listener.accept()
                connections.enter_context(channel)
                stage = "ipc_peer"
                _require(_peer_uid(channel) == os.geteuid() and _unchanged(path, directories, bound))
                challenges = _read(channel, _SIZE, deadline) + secrets.token_bytes(_SIZE)
                _require(live() and not select.select([channel, listener], [], [], 0)[0])
                channel.sendall(challenges[_SIZE:] + _tag(context, challenges, b"web-screen" if redirect else b"web"))
                proof = _tag(context, challenges, b"tool-screen" if redirect else b"tool")
                _require(hmac.compare_digest(_read(channel, _SIZE, deadline), proof))
                _remaining(deadline)
                deadline = None if mode == "screen" else monotonic() + _RESULT_SECONDS

                def intact():
                    """통로 자체가 그대로다(기한 안, 같은 소켓 파일, 추가 연결·데이터 없음)."""
                    try:
                        return ((deadline is None or monotonic() < deadline) and _unchanged(path, directories, bound)
                                and not select.select([channel, listener], [], [], 0)[0])
                    except (OSError, ValueError):
                        return False

                def connected():
                    try:
                        return intact() and live()
                    except Exception:  # 권한을 알 수 없으면 끊긴 것으로 본다.
                        return False

                stage = "ipc_card"
                _require(intact())
                # 권한이 카드를 만들기 전에 사라졌으면 아무것도 입력하지 않은 것이 확정이다(failed로 알린다).
                raw = perform(connected) if connected() else _result(FAILED, 0, mode)
                result = validate_result(raw, mode)
                payload = bytes((redirect | RESULT_STATES.index(result["status"]), result.get("length", 0)))
                stage = "ipc_send"
                # 화면 연결이 끊겨도 IPC가 온전하면 미입력이 확정된 결과는 권한·전달 상태와 무관하게 그대로 보낸다.
                # 입력했을 수 있는 결과는 권한까지 다시 확인하고, 보내지 못하면 도구는 unconfirmed다.
                _require(intact() if result["status"] in NOT_ENTERED else connected())
                channel.setblocking(False)
                channel.sendall(payload + _tag(context, challenges, payload))
            finally:
                if bound is not None:
                    try:
                        _remove_socket(path, directories[-1], bound)
                    except (OSError, ValueError):
                        failed("ipc_cleanup")
    except Exception:
        failed(stage)
