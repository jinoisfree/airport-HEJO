"""실시간 브라우저 호출 하나에만 제한 길이의 결과를 한 번 돌려준다."""

import hashlib
import hmac
import json
import os
import secrets
import select
import socket
from time import monotonic

from . import secure_input_ipc as ipc
from .secure_browser_relay import FAILED, MAX_BYTES, parse, validate_result

_RESULT_SECONDS = 30


def _endpoint(root, profile, session, args):
    ipc._require(root.is_absolute() and parse(args) is not None)
    ipc._require(all(type(key) is str and key.strip() and key.isprintable() for key in (profile, session)))
    identity = json.dumps([profile, session], separators=(",", ":")).encode()
    path = root / "hejo_app" / "sb" / hashlib.sha256(identity).hexdigest()[:32]
    context = json.dumps(["hejo_browser", profile, session, args], sort_keys=True, separators=(",", ":")).encode()
    return path, context


def _dumps(result):
    return json.dumps(result, ensure_ascii=False, separators=(",", ":"))


def request(root, profile, session, args):
    if not ipc._CLIENTS.acquire(blocking=False):
        return FAILED
    try:
        deadline = monotonic() + ipc._JOIN_SECONDS
        path, context = _endpoint(root, profile, session, args)
        directories, bound = ipc._ready(path, deadline)
        with socket.socket(socket.AF_UNIX) as channel:
            with ipc._address(path) as address:
                channel.settimeout(ipc._remaining(deadline))
                channel.connect(address)
            ipc._require(ipc._peer_uid(channel) == os.geteuid() and ipc._unchanged(path, directories, bound))
            nonce = secrets.token_bytes(ipc._SIZE)
            channel.sendall(nonce)
            challenges = nonce + ipc._read(channel, ipc._SIZE, deadline)
            proof = ipc._read(channel, ipc._SIZE, deadline)
            ipc._require(hmac.compare_digest(proof, ipc._tag(context, challenges, b"web")))
            channel.sendall(ipc._tag(context, challenges, b"tool"))
            deadline = monotonic() + _RESULT_SECONDS
            header = ipc._read(channel, 4, deadline)
            size = int.from_bytes(header, "big")
            ipc._require(0 < size <= MAX_BYTES)
            payload = ipc._read(channel, size, deadline)
            proof = ipc._read(channel, ipc._SIZE, deadline)
            ipc._require(hmac.compare_digest(proof, ipc._tag(context, challenges, header + payload)))
            channel.settimeout(ipc._remaining(deadline))
            ipc._require(not channel.recv(1))
            return _dumps(validate_result(payload.decode(), args))
    except Exception:
        return FAILED
    finally:
        ipc._CLIENTS.release()


def serve(root, profile, session, args, live, perform):
    """호출·권한·채널 중 하나라도 끊기면 결과를 보내지 않는다."""
    bound = None
    try:
        deadline = monotonic() + ipc._JOIN_SECONDS
        ipc._require(live())
        path, context = _endpoint(root, profile, session, args)
        directories = ipc._directories(path, create=True)
        with socket.socket(socket.AF_UNIX) as listener:
            with ipc._address(path) as address:
                listener.bind(address)
                bound = ipc._socket_info(path)
            listener.listen(1)
            path.chmod(0o600, follow_symlinks=False)
            while not select.select([listener], [], [], min(ipc._POLL, ipc._remaining(deadline)))[0]:
                ipc._require(live() and ipc._unchanged(path, directories, bound))
            listener.setblocking(False)
            channel, _ = listener.accept()
            with channel:
                def connected():
                    try:
                        return (live() and monotonic() < deadline and ipc._unchanged(path, directories, bound)
                                and not select.select([channel, listener], [], [], 0)[0])
                    except Exception:
                        return False

                ipc._require(ipc._peer_uid(channel) == os.geteuid())
                challenges = ipc._read(channel, ipc._SIZE, deadline) + secrets.token_bytes(ipc._SIZE)
                ipc._require(connected())
                channel.sendall(challenges[ipc._SIZE:] + ipc._tag(context, challenges, b"web"))
                proof = ipc._read(channel, ipc._SIZE, deadline)
                ipc._require(hmac.compare_digest(proof, ipc._tag(context, challenges, b"tool")) and connected())
                deadline = monotonic() + _RESULT_SECONDS
                payload = _dumps(validate_result(perform(connected), args)).encode()
                ipc._require(len(payload) <= MAX_BYTES and connected())
                frame = len(payload).to_bytes(4, "big") + payload
                channel.settimeout(ipc._remaining(deadline))
                channel.sendall(frame + ipc._tag(context, challenges, frame))
    except Exception:
        return  # 연결 종료가 실패 신호다. 페이지·인자·오류를 기록하지 않는다.
    finally:
        if bound is not None:
            try:
                ipc._remove_socket(path, directories[-1], bound)
            except (OSError, ValueError):
                pass  # 소유권이 불확실한 소켓은 지우지 않는다.
