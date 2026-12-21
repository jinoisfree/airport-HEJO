"""일반 확대·도움 화면 공통 NDJSON 전송. 화면은 수신자가 받을 때 한 장씩 읽는다."""

import asyncio
import json
import threading
from asyncio import sleep
from collections.abc import Awaitable, Callable
from time import monotonic

import anyio
from starlette.requests import Request
from starlette.responses import StreamingResponse
from starlette.types import Receive, Scope, Send

_FRAME_INTERVAL = 1 / 60
_MOTION_TAIL = 0.20
_STILL_INTERVAL = 0.1
_WAIT_INTERVAL = 0.25
_HEARTBEAT = 2.0
_active: dict[tuple[str, ...], asyncio.Event] = {}
_lock = threading.Lock()


def wake_stream(key: tuple[str, ...]) -> None:
    """같은 API 루프에서 휠 전달 직후 정지 화면의 저속 조회를 깨운다."""
    with _lock:
        wake = _active.get(key)
    if wake is not None:
        wake.set()


class StreamBusy(Exception):
    """같은 화면을 이미 전송 중이다."""


class _Frames(StreamingResponse):
    def __init__(self, frames, release):
        super().__init__(frames, media_type="application/x-ndjson",
                         headers={"Cache-Control": "no-store", "X-Accel-Buffering": "no"})
        self._release = release

    async def __call__(self, scope: Scope, receive: Receive, send: Send) -> None:
        # ASGI 2.4에서도 send가 막힌 동안 http.disconnect를 따로 받아야 한다.
        async def transmit():
            try:
                await self.stream_response(send)
            except OSError:
                pass  # 연결이 닫힌 뒤의 send
            finally:
                group.cancel_scope.cancel()

        try:
            async with anyio.create_task_group() as group:
                group.start_soon(transmit)
                await self.listen_for_disconnect(receive)
                group.cancel_scope.cancel()
        finally:
            # 헤더나 본문 전송 중에 취소되면 생성기의 finally만으로는 정리할 수 없다.
            with anyio.CancelScope(shield=True):
                await self.body_iterator.aclose()
                cleanup = asyncio.create_task(self._release())
                try:
                    await asyncio.shield(cleanup)
                except asyncio.CancelledError:
                    await cleanup
                    raise


async def stream_response(request: Request, key: tuple[str, ...],
                          read: Callable[[], Awaitable[dict]],
                          close: Callable[[], Awaitable[None]]) -> StreamingResponse:
    with _lock:
        if key in _active:
            raise StreamBusy
        wake = _active[key] = asyncio.Event()

    async def release():
        try:
            await close()
        finally:
            with _lock:
                del _active[key]

    # 인증·소유권 오류는 기존 GET과 같은 상태로 API에서 처리한다.
    try:
        capture_started = monotonic()
        first = await read()
    except BaseException:
        with anyio.CancelScope(shield=True):
            await release()
        raise

    async def frames(current, captured_at):
        previous = None
        sent_at = moving_until = 0.0
        while True:
            started = monotonic()
            changed = current != previous
            if changed or started >= sent_at + _HEARTBEAT:
                previous, sent_at = current, started
                yield (json.dumps(current, ensure_ascii=False, allow_nan=False,
                                  separators=(",", ":")) + "\n").encode()
            # 합성 프레임이 한 번 반복됐다고 스크롤 도중 100ms씩 멈추지 않는다.
            if changed or wake.is_set():
                moving_until = started + _MOTION_TAIL
            interval = _FRAME_INTERVAL if started < moving_until else _STILL_INTERVAL
            if not current.get("frame") and not current.get("png"):
                interval = _WAIT_INTERVAL
            # 캡처와 전송에 든 시간을 뺀다. 지연된 주기는 건너뛰고 밀린 장면을 따라잡지 않는다.
            delay = max(0, captured_at + interval - monotonic())
            if delay and interval == _STILL_INTERVAL and "scroll_id" in current:
                try:
                    async with asyncio.timeout(delay):
                        await wake.wait()
                except TimeoutError:
                    pass
            else:
                await sleep(delay)
            if wake.is_set():
                moving_until = monotonic() + _MOTION_TAIL
                wake.clear()
            captured_at = monotonic()
            try:
                current = await read()
            except Exception:
                # 전송 중 권한 상실은 응답 코드를 바꿀 수 없다. 조작 가능한 그림을 즉시 무효화한다.
                clear = {"frame": None} if key[0] == "preview" else {"state": "waiting"}
                if current != clear:
                    yield (json.dumps(clear, separators=(",", ":")) + "\n").encode()
                return

    return _Frames(frames(first, capture_started), release)
