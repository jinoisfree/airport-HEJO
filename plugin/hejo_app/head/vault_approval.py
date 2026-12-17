"""앱 직접 조작의 일회용 티켓. 재인증 증명이 없어 헤드 대리 승인은 발급하지 않는다."""

from __future__ import annotations

import hashlib
import secrets
import threading
from collections import OrderedDict
from time import monotonic


_TTL_SECONDS = 60
_MAX_PENDING = 1024


def _digest(value: str) -> bytes:
    return hashlib.sha256(value.encode("utf-8")).digest()


class VaultTickets:
    """프로세스 메모리에만 보관한다. 만료 순으로 정리하고 과부하 때는 가장 오래된 티켓부터 폐기한다."""

    def __init__(self):
        self._lock = threading.Lock()
        self._pending: OrderedDict[bytes, tuple[float, bytes, str, str]] = OrderedDict()

    def issue(self, session: str, profile: str, action: str) -> str:
        ticket = secrets.token_urlsafe(32)
        with self._lock:
            now = monotonic()
            while self._pending:
                if len(self._pending) < _MAX_PENDING and next(iter(self._pending.values()))[0] > now:
                    break
                self._pending.popitem(last=False)
            self._pending[_digest(ticket)] = (now + _TTL_SECONDS, _digest(session), profile, action)
        return ticket

    def consume(self, ticket: str, session: str, profile: str, action: str) -> bool:
        # 실행 시도가 한 번이라도 있으면 불일치·실패·취소 뒤에도 재사용할 수 없다.
        with self._lock:
            entry = self._pending.pop(_digest(ticket), None)
            return entry is not None and monotonic() < entry[0] and entry[1:] == (_digest(session), profile, action)
