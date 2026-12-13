"""승인 창과 같은 신뢰 경계에서만 생성하는 동의 소비 전용 중계."""
import re
import uuid

from ..errors import ApiError
from .consent import OneTimeConsent
from .guard import require
from .identity import pinned_peer
from .ipc import StudioListener, peer, receive, send


class ConsentBroker:
    def __init__(self, directory, client_token, client_cdhash):
        require(directory.is_absolute(), 403)
        self.consent = OneTimeConsent()
        self._listener = StudioListener(directory / "IPC" / "helper.sock", self,
                                        pinned_peer(client_token, client_cdhash))

    def __enter__(self):
        self._listener.start()
        return self

    def __exit__(self, *_):
        try:
            self._listener.close()
        finally:
            self.consent.clear()

    def serve_peer(self, sock, policy):
        request_id = None
        result = None
        try:
            require(peer(sock, policy) is True, 403)
            request = receive(sock, timeout=3)
            require(request.keys() == {"version", "id", "action", "payload"}, 403)
            require(type(request["version"]) is int and request["version"] == 1, 403)
            value = request["id"]
            require(isinstance(value, str) and str(uuid.UUID(value)) == value, 403)
            request_id = value
            # 검증 자료와 실행기는 별도 공급자가 준비되기 전까지 거부한다.
            require(request["action"] == "consume-consent", 503)
            payload = request["payload"]
            require(isinstance(payload, dict) and payload.keys() == {"sha256"}, 403)
            digest = payload["sha256"]
            require(isinstance(digest, str) and re.fullmatch("[a-f0-9]{64}", digest), 403)
            require(self.consent.consume(digest), 403)
            result = {"consumed": digest}
            status = 200
        except ApiError as exc:
            status = exc.status
        except (ValueError, TypeError, OSError, RecursionError):
            status = 403
        sock.settimeout(3)
        send(sock, dict(id=request_id, status=status, result=result))
