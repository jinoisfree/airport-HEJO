"""Apple 알림 서버로 보내는 연결. 넘겨주기를 따르지 않고 환경 변수의 프록시를 쓰지 않는다."""

from __future__ import annotations

import asyncio
import logging
from contextvars import ContextVar

import httpx

TIMEOUT_SECONDS = 15

# `httpx`는 보낸 주소를 INFO로 적는다. 알림 주소는 비밀이므로 이 모듈이 보내는 동안의 기록만 막는다(다른 곳의 `httpx` 기록은 그대로다).
_sending: ContextVar[bool] = ContextVar("hejo_push_sending", default=False)


def _not_sending(record: logging.LogRecord) -> bool:
    return not _sending.get()


for _name in ("httpx", "httpcore.connection", "httpcore.http11", "httpcore.http2", "httpcore.proxy", "httpcore.socks"):
    logging.getLogger(_name).addFilter(_not_sending)


class Sender:
    def __init__(self) -> None:
        self._client = httpx.AsyncClient(follow_redirects=False, trust_env=False, timeout=TIMEOUT_SECONDS)

    async def post(self, url: str, headers: dict[str, str], body: bytes) -> tuple[int, str | None]:
        """(상태 코드, `Retry-After` 글자 그대로). 연결 실패와 시간 초과는 `(0, None)`이다."""
        quiet = _sending.set(True)
        try:
            async with asyncio.timeout(TIMEOUT_SECONDS):
                response = await self._client.post(url, headers=headers, content=body)
            return response.status_code, response.headers.get("retry-after")
        except Exception:  # noqa: BLE001 - 예외의 글에 주소가 들어 있을 수 있어 밖으로 내지 않는다
            return 0, None
        finally:
            _sending.reset(quiet)

    async def close(self) -> None:
        await self._client.aclose()
