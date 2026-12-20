"""같은 실행의 후속 도구에 결정과 실행 상태만 한 번 전달한다."""

import hmac
import json
import os
import re
import socket
import stat
from contextlib import nullcontext
from threading import BoundedSemaphore, Thread
from time import monotonic, sleep

from .vault_request_tool import proof_ref

_LIMIT = BoundedSemaphore(32)
_FINAL = {("approved", "succeeded"), ("approved", "failed"),
          ("approved", "unknown"), ("denied", "not_started")}


def start_wait(*args):
    # API의 기본 스레드 풀을 점유하면 대기 중 정작 결정을 처리할 수 없다.
    if not _LIMIT.acquire(blocking=False):
        return

    def run():
        try:
            serve_wait(*args)
        except Exception:
            # 종료 중인 저장소 등에서 나온 오류 원문은 직원에게 전달하지 않는다.
            pass
        finally:
            _LIMIT.release()

    try:
        Thread(target=run, daemon=True, name="vault-wait").start()
    except RuntimeError:
        _LIMIT.release()


def _directory(path, mask):
    info = path.lstat()
    return stat.S_ISDIR(info.st_mode) and info.st_uid == os.geteuid() and not info.st_mode & mask


def serve_wait(base, profile, session, request, deadline, read, active=None, generation_lock=None):
    if not re.fullmatch("[a-f0-9]{64}", request) or monotonic() >= deadline:
        return False
    folder = base / "vw"
    address = folder / request[:16]
    bound = None
    try:
        if not base.is_absolute() or not _directory(base, 0o022):
            return False
        folder.mkdir(mode=0o700, exist_ok=True)
        if not _directory(folder, 0o077):
            return False
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as listener:
            listener.bind(str(address))
            bound = address.lstat()
            if not stat.S_ISSOCK(bound.st_mode) or bound.st_uid != os.geteuid():
                return False
            listener.listen(2)
            # 직원은 0600을 연결 준비 신호로 본다. 수신 시작 전에 신호를 보내지 않는다.
            address.chmod(0o600)
            listener.settimeout(0.2)
            while monotonic() < deadline:
                if read() is False:
                    return False
                try:
                    client, _ = listener.accept()
                except socket.timeout:
                    continue
                with client:
                    client.settimeout(1)
                    seed = b""
                    end = min(deadline, monotonic() + 1)
                    while len(seed) < 33 and monotonic() < end:
                        chunk = client.recv(33 - len(seed))
                        if not chunk:
                            break
                        seed += chunk
                    if (len(seed) != 32 or monotonic() >= end
                            or not hmac.compare_digest(proof_ref(profile, session, seed), request)):
                        continue
                    while monotonic() < deadline:
                        result = read()
                        if result is None:
                            sleep(0.1)
                            continue
                        if result not in _FINAL or monotonic() >= deadline:
                            return False
                        decision, state = result
                        reply = dict(ok=state == "succeeded", decision=decision, state=state)
                        wire = json.dumps(reply, separators=(",", ":")).encode()
                        # 게이트웨이 루프가 DB나 소켓 쓰기를 기다리지 않도록 한다.
                        # 전송 불가·부분 전송은 재시도 없이 직원 쪽에서 실패로 닫힌다.
                        client.setblocking(False)
                        with generation_lock if generation_lock is not None else nullcontext():
                            if (active is not None and not active()) or monotonic() >= deadline:
                                return False
                            client.sendall(wire)
                        return True
    except OSError:
        return False
    finally:
        if bound is not None:
            try:
                if stat.S_ISSOCK(bound.st_mode) and os.path.samestat(bound, address.lstat()):
                    address.unlink()
            except OSError:
                pass
    return False
