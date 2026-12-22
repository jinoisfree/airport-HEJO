"""일반 확대·도움 화면 공통 이진 레코드 전송. 공급자가 밀어 주고 전송은 종류별 한 칸만 둔다."""

import asyncio
import json
import struct
import threading
from collections.abc import AsyncIterator, Awaitable, Callable
from dataclasses import dataclass
from time import monotonic
from typing import Literal

import anyio
from starlette.requests import Request
from starlette.responses import StreamingResponse
from starlette.types import Receive, Scope, Send

MEDIA_TYPE = "application/vnd.hejo.screen-frames"
HEADER_MAX = 65536
HEARTBEAT = 2.0

_KINDS = ("display", "verified", "pointer", "state")
_IMAGES = ("jpeg", "png")
# 한 바퀴에 칸마다 최대 한 번, 이 순서로 보낸다. 포인터는 누름이 이동에 덮어쓰이지 않게 칸을 나눈다.
_ORDER = ("state", "verified", "display", "click", "move")
_LENGTH = struct.Struct(">I")
_active: set[tuple[str, ...]] = set()
_lock = threading.Lock()


@dataclass(frozen=True)
class Record:
    kind: Literal["display", "verified", "pointer", "state"]
    header: dict  # 그림 필드를 뺀 기존 성공 객체(+선택 필드). kind·image는 encode가 넣는다
    body: bytes = b""
    image: Literal["jpeg", "png"] | None = None


def encode(record: Record) -> bytes:
    """u32be 헤더 길이, UTF-8 JSON 헤더, u32be 본문 길이, 본문 순서로 한 레코드를 만든다."""
    if record.kind not in _KINDS:
        raise ValueError("unknown record kind")
    if bool(record.body) != (record.image is not None):
        raise ValueError("image must be given exactly when the record has a body")
    if record.image is not None and record.image not in _IMAGES:
        raise ValueError("unknown image type")
    header = dict(record.header, kind=record.kind)
    if record.body:
        header["image"] = record.image
    head = json.dumps(header, ensure_ascii=False, allow_nan=False,
                      separators=(",", ":")).encode()
    if len(head) > HEADER_MAX:
        raise ValueError("record header too large")
    body = bytes(record.body)
    return b"".join((_LENGTH.pack(len(head)), head, _LENGTH.pack(len(body)), body))


class StreamBusy(Exception):
    """같은 화면을 이미 전송 중이다."""


def _slot(record: Record) -> str:
    if record.kind != "pointer":
        return record.kind
    pointer = record.header.get("pointer")
    return "click" if isinstance(pointer, dict) and pointer.get("kind") == "click" else "move"


_ALIVE = encode(Record("state", {}))


class _Slots:
    """종류별 최신 한 칸. 느린 수신자에게 중간 그림을 쌓지 않는다(그림은 칸마다 최대 한 장)."""

    def __init__(self):
        self._slots: dict[str, bytes | None] = dict.fromkeys(_ORDER)
        self._round: set[str] = set()
        self._changed = asyncio.Event()
        self._state = _ALIVE
        self._last: bytes | None = None
        self._sent_at = monotonic()
        self._done = False

    def put(self, record: Record) -> None:
        data = encode(record)
        name = _slot(record)
        if name == "verified":
            # 확인된 그림보다 먼저 온 표시 전용 그림은 더 오래된 화면이다.
            self._slots["display"] = None
        elif name == "state":
            self._state = data
        self._slots[name] = data
        self._changed.set()

    def fail(self, record: Record) -> None:
        # 전송 중 권한 상실은 응답 코드를 바꿀 수 없다. 남은 그림을 버리고 무효화 상태만 보낸다.
        self._slots = dict.fromkeys(_ORDER)
        self._slots["state"] = self._state = encode(record)
        self.finish()

    def finish(self) -> None:
        self._done = True
        self._changed.set()

    @property
    def finished(self) -> bool:
        return self._done

    def _pop(self) -> bytes | None:
        for _ in range(2):
            for name in _ORDER:
                data = self._slots[name]
                if data is not None and name not in self._round:
                    self._round.add(name)
                    self._slots[name] = None
                    if name in ("display", "verified"):
                        # 그림을 보낸 뒤의 연결 확인이 그 전의 화면 없음·대기 상태를 되살리지 않게 한다.
                        self._state = _ALIVE
                    return data
            self._round.clear()
        return None

    async def take(self) -> bytes | None:
        """보낼 다음 레코드. 공급이 끝나고 칸이 비면 None이다."""
        while True:
            data = self._pop()
            # 직전에 보낸 것과 같은 레코드는 다시 보내지 않는다.
            while data is not None and data == self._last:
                data = self._pop()
            if data is None and self._done:
                return None
            if data is None:
                # 칸이 모두 비면 바퀴를 새로 시작한다(다음 레코드는 다시 순서대로).
                self._round.clear()
                self._changed.clear()
                wait = self._sent_at + HEARTBEAT - monotonic()
                if wait > 0:
                    try:
                        async with asyncio.timeout(wait):
                            await self._changed.wait()
                    except TimeoutError:
                        pass
                    continue
                # 화면이 멈춰도 연결을 확인한다. 마지막으로 보낸 것이 상태면 그 상태를, 그림이면 내용 없는 상태를 보낸다.
                data = self._state
            self._last = data
            return data

    def sent(self) -> None:
        self._sent_at = monotonic()


class _Frames(StreamingResponse):
    def __init__(self, frames, release):
        super().__init__(frames, media_type=MEDIA_TYPE,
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


async def stream_response(request: Request, key: tuple[str, ...], records: AsyncIterator[Record],
                          close: Callable[[], Awaitable[None]]) -> StreamingResponse:
    with _lock:
        if key in _active:
            raise StreamBusy
        _active.add(key)

    pump: list[asyncio.Task] = []

    async def release():
        try:
            for task in pump:
                task.cancel()
                await asyncio.wait([task])
            aclose = getattr(records, "aclose", None)
            if aclose is not None:
                await aclose()
        finally:
            try:
                await close()
            finally:
                with _lock:
                    _active.discard(key)

    slots = _Slots()
    # 인증·소유권 오류는 기존 GET과 같은 상태로 API에서 처리한다.
    try:
        try:
            slots.put(await records.__anext__())
        except StopAsyncIteration:
            slots.finish()
    except BaseException:
        with anyio.CancelScope(shield=True):
            await release()
        raise

    clear = Record("state", {"frame": None} if key[0] == "preview" else {"state": "waiting"})

    async def supply():
        try:
            async for record in records:
                slots.put(record)
        except Exception:
            slots.fail(clear)
        else:
            slots.finish()

    async def frames():
        if not slots.finished:
            pump.append(asyncio.create_task(supply()))
        while (data := await slots.take()) is not None:
            yield data
            slots.sent()

    return _Frames(frames(), release)
