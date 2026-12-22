"""CDP 페이지 연결 하나의 화면 수신과 AI 포인터 수집.

책임: 이미 열린 페이지 웹소켓 하나를 소유하고, 전용 수신 작업이 계속 읽는다. 스크린캐스트 프레임은 응답을 기다리지 않고 즉시
ACK한 뒤 최신 한 칸만 덮어쓴다. 명령 응답은 id별 대기자에게 넘기므로 여러 호출이 동시에 진행되어도 수신을 막지 않는다.
탭·문서가 바뀌었다는 CDP 알림이 오면 유효성을 내리고, 호출자가 전체 확인을 다시 통과한 뒤에만 되살린다.
포인터는 최상위 문서의 격리 월드 리스너가 보낸 신뢰 이벤트(`pointermove`·`pointerdown`)만 받는다.

금지: 화면·좌표·입력값을 DB·디스크·로그에 남기지 않는다. 키 이벤트·대상 요소·텍스트는 읽지 않는다.
이 모듈은 `browser_cdp`를 import하지 않는다(의존 방향은 `browser_cdp` → `browser_cast`).
"""

from __future__ import annotations

import asyncio
import base64
import binascii
import contextlib
import json
import math
import secrets
import time
from collections.abc import Callable
from dataclasses import dataclass, replace
from typing import Literal

MAX_FRAME_BYTES = 512 * 1024          # browser_cdp.MAX_FRAME_BYTES와 같다
_MAX_ENCODED = 4 * ((MAX_FRAME_BYTES + 2) // 3)  # 위 상한의 Base64 길이(풀기 전에 거른다)
_QUALITY = 60                         # browser_cdp._QUALITY와 같다
_MAX_EVENTS = 256                     # browser_cdp._MAX_EVENTS와 같다(하위 프레임 붙음 알림 상한)
_SMALL_SIDE = 816                     # 작은 화면의 최대 가로·세로(픽셀)
_FRAMES_IN_FLIGHT = 2                 # ACK를 기다리지 않고 보낼 프레임 수(지원하는 브라우저만)
_MAX_POINTER_PAYLOAD = 1024           # 바인딩 한 건의 문자열 상한
_JPEG_HEAD = b"\xff\xd8\xff"
_JPEG_TAIL = b"\xff\xd9"
_PNG_HEAD = b"\x89PNG\r\n\x1a\n"
_PNG_TAIL = b"IEND\xaeB`\x82"
_TASK_NAME = "hejo-cast-recv"

# 이 알림 중 하나라도 오면 표시·입력을 무효화한다(5.2).
_INVALIDATING = frozenset({"Page.frameNavigated", "Page.frameDetached", "Target.targetInfoChanged",
                           "Target.detachedFromTarget"})


class CastError(Exception):
    """화면 연결 오류(원인 문구는 로그에 쓰지 않는다)."""


class CastCommandError(CastError):
    """브라우저가 명령을 거절했거나 응답 모양이 맞지 않는다."""


class CastClosed(CastError):
    """연결이 닫혀 응답을 받을 수 없다."""


@dataclass(frozen=True)
class CastFrame:
    """스크린캐스트 한 장. `image`는 원본 JPEG/PNG 바이트, `stamp`는 CDP metadata.timestamp(초)."""

    seq: int
    image: bytes
    stamp: float
    width: int
    height: int
    received: float


@dataclass(frozen=True)
class PointerEvent:
    """신뢰 포인터 이벤트 하나. x·y는 0 이상 1 미만 비율, created는 에포크 초, skew는 초."""

    kind: Literal["move", "click"]
    x: float
    y: float
    created: float
    skew: float


@dataclass(frozen=True)
class _Watch:
    name: str
    world: str
    mark: str
    generation: int
    script: str | None = None


def _number(value: object) -> float | None:
    if isinstance(value, bool) or not isinstance(value, (int, float)) or not math.isfinite(value):
        return None
    return float(value)


def _size(value: object) -> int:
    number = _number(value)
    return int(number) if number is not None and 0 <= number < 1_000_000 else 0


def _image(data: object, image_format: str) -> bytes | None:
    """CDP의 Base64를 한 번만 풀고 형식 서명·크기를 확인한다."""
    if not isinstance(data, str) or len(data) > _MAX_ENCODED:
        return None
    try:
        image = base64.b64decode(data, validate=True)
    except (binascii.Error, ValueError):
        return None
    if len(image) > MAX_FRAME_BYTES:
        return None
    if image_format == "png":
        return image if image.startswith(_PNG_HEAD) and image.endswith(_PNG_TAIL) else None
    return image if image.startswith(_JPEG_HEAD) and image.endswith(_JPEG_TAIL) else None


def _listener(watch: _Watch) -> str:
    """최상위 문서의 격리 월드에 둘 리스너. 신뢰 포인터 이벤트의 비율 좌표와 시각만 바인딩에 넘긴다."""
    config = json.dumps({"name": watch.name, "mark": watch.mark, "generation": watch.generation,
                         "key": watch.name + "_off"})
    return r"""(config => {
  try { if (window.top !== window) return; } catch (e) { return; }
  const send = globalThis[config.name];
  if (typeof send !== "function" || globalThis[config.key]) return;
  const options = {capture: true, passive: true};
  let pending = null, scheduled = false;
  const post = (kind, event) => {
    const width = window.innerWidth, height = window.innerHeight;
    if (!(width > 0 && height > 0)) return;
    send(JSON.stringify({
      kind, x: event.clientX / width, y: event.clientY / height,
      created: performance.timeOrigin + event.timeStamp,
      skew: Math.abs(performance.timeOrigin + performance.now() - Date.now()),
      generation: config.generation, mark: config.mark}));
  };
  const flush = () => { scheduled = false; const event = pending; pending = null; if (event) post("move", event); };
  // CDP로 보낸 입력은 입력 장치 정보가 없다(시험 Chromium 145에서 확인). 장치 정보가 있는 이벤트는 받지 않는다.
  const ours = event => event.isTrusted === true && event.sourceCapabilities == null;
  const move = event => {
    if (!ours(event)) return;
    pending = event;
    if (!scheduled) { scheduled = true; requestAnimationFrame(flush); }
  };
  const down = event => { if (!ours(event)) return; pending = null; post("click", event); };
  addEventListener("pointermove", move, options);
  addEventListener("pointerdown", down, options);
  globalThis[config.key] = () => {
    removeEventListener("pointermove", move, options);
    removeEventListener("pointerdown", down, options);
    pending = null;
    globalThis[config.key] = undefined;
  };
})(""" + config + ")"


def _unlistener(watch: _Watch) -> str:
    key = json.dumps(watch.name + "_off")
    return f"(() => {{ const off = globalThis[{key}]; if (typeof off === 'function') off(); }})()"


class CastSession:
    """이미 열린 CDP 페이지 웹소켓 하나. 수신 작업이 즉시 ACK하고 최신 프레임 한 칸과 포인터 칸을 채운다."""

    def __init__(self, ws, *, secure_input: bool = True):
        self._ws = ws
        self.secure_input = secure_input
        self._next = 0
        self._pending: dict[int, tuple[asyncio.Future, str | None]] = {}
        self._write_lock = asyncio.Lock()
        self._closed = False
        self._frame: CastFrame | None = None
        self._seq = 0
        self._frame_wake = asyncio.Event()
        self.image_format = "jpeg"
        self.supported = True
        self.last_frame_option = False
        self.valid = True
        self.generation = 0
        self.invalidated = asyncio.Event()
        self.attached: list[dict] = []
        self._watch: _Watch | None = None
        self._accept: Callable[[PointerEvent], bool] = lambda event: False
        self._move: PointerEvent | None = None
        self._click: PointerEvent | None = None
        self._pointer_wake = asyncio.Event()
        self._reader = asyncio.get_running_loop().create_task(self._read(), name=_TASK_NAME)

    # 명령

    async def send(self, method: str, params: dict | None = None, session: str | None = None) -> asyncio.Future:
        """명령을 쓰고(쓰기 순서 = id 순서) 응답 Future를 돌려준다."""
        future = asyncio.get_running_loop().create_future()
        async with self._write_lock:
            if self._closed:
                raise CastClosed("closed")
            self._next += 1
            call_id = self._next
            message: dict = {"id": call_id, "method": method, "params": params or {}}
            if session:
                message["sessionId"] = session
            self._pending[call_id] = (future, session)
            try:
                await self._ws.send(json.dumps(message))
            except Exception:
                self._pending.pop(call_id, None)
                future.cancel()
                raise CastClosed("write failed") from None
        return future

    async def call(self, method: str, params: dict | None = None, session: str | None = None) -> dict:
        """명령 하나의 결과. 오류 응답은 CastCommandError, 연결 종료는 CastClosed."""
        future = await self.send(method, params, session)
        return await future

    async def _write_ack(self, number: int) -> None:
        async with self._write_lock:
            if self._closed:
                return
            self._next += 1
            await self._ws.send(json.dumps({"id": self._next, "method": "Page.screencastFrameAck",
                                            "params": {"sessionId": number}}))

    # 스크린캐스트

    async def start(self, *, small: bool, image_format: str = "jpeg") -> None:
        """스크린캐스트를 시작한다. 추가 옵션이 거절되면 빼고 다시, 그래도 거절되면 `supported=False`."""
        self.image_format = image_format
        options: dict = {"format": image_format, "everyNthFrame": 2 if small else 1}
        if image_format == "jpeg":
            options["quality"] = _QUALITY
        if small:
            options["maxWidth"] = options["maxHeight"] = _SMALL_SIDE
        try:
            await self.call("Page.startScreencast", {**options, "maxFramesInFlight": _FRAMES_IN_FLIGHT,
                                                     "sendLastFrame": True})
            self.last_frame_option = True
            self.supported = True
            return
        except CastCommandError:
            self.last_frame_option = False
        try:
            await self.call("Page.startScreencast", options)
            self.supported = True
        except CastCommandError:
            self.supported = False

    @property
    def latest(self) -> CastFrame | None:
        return self._frame

    async def next_frame(self, after_seq: int, timeout: float | None = None) -> CastFrame | None:
        """seq가 after_seq보다 큰 최신 프레임. 중간 프레임은 건너뛴다. 시간이 다 되면 None."""
        try:
            async with asyncio.timeout(timeout):
                while True:
                    frame = self._frame
                    if frame is not None and frame.seq > after_seq:
                        return frame
                    if self._closed:
                        raise CastClosed("closed")
                    wake = self._frame_wake
                    await wake.wait()
        except TimeoutError:
            return None

    def _wake_frames(self) -> None:
        wake, self._frame_wake = self._frame_wake, asyncio.Event()
        wake.set()

    async def _on_frame(self, params: object) -> None:
        if not isinstance(params, dict):
            self._invalidate()
            return
        number = params.get("sessionId")
        if type(number) is not int:
            self._invalidate()
            return
        # 응답을 기다리지 않고 ACK부터 쓴다. 그림 검증·칸 교체는 그 뒤에 한다.
        await self._write_ack(number)
        if not self.valid:
            return
        image = _image(params.get("data"), self.image_format)
        if image is None:
            return
        metadata = params.get("metadata")
        metadata = metadata if isinstance(metadata, dict) else {}
        stamp = _number(metadata.get("timestamp"))
        self._seq += 1
        self._frame = CastFrame(seq=self._seq, image=image, stamp=stamp if stamp is not None else 0.0,
                                width=_size(metadata.get("deviceWidth")), height=_size(metadata.get("deviceHeight")),
                                received=time.monotonic())
        self._wake_frames()

    # 유효성

    def _invalidate(self) -> None:
        self.valid = False
        self.generation += 1
        self._frame = None
        self._move = self._click = None
        self.invalidated.set()
        self._wake_frames()

    def revalidate(self) -> None:
        """호출자가 전체 확인을 다시 통과한 뒤 부른다. 프레임 칸은 비운다."""
        if self._closed:
            return
        self.valid = True
        self.invalidated.clear()
        self._frame = None

    # 수신

    async def _read(self) -> None:
        try:
            while True:
                raw = await self._ws.recv()
                try:
                    message = json.loads(raw)
                except (ValueError, TypeError):
                    self._invalidate()
                    continue
                if not isinstance(message, dict):
                    continue
                if message.get("method") == "Page.screencastFrame" and "sessionId" not in message:
                    await self._on_frame(message.get("params"))
                else:
                    self._dispatch(message)
        except asyncio.CancelledError:
            raise
        except Exception:
            pass
        finally:
            self._shutdown()

    def _dispatch(self, message: dict) -> None:
        if "id" in message:
            self._reply(message)
            return
        method = message.get("method")
        params = message.get("params")
        if method in _INVALIDATING:
            self._invalidate()
        elif method == "Page.screencastVisibilityChanged":
            if not isinstance(params, dict) or params.get("visible") is not True:
                self._invalidate()
        elif method == "Target.attachedToTarget":
            if len(self.attached) < _MAX_EVENTS:
                self.attached.append(message)
        elif method == "Runtime.bindingCalled":
            if "sessionId" not in message:
                self._on_binding(params)

    def _reply(self, message: dict) -> None:
        call_id = message["id"]
        if type(call_id) is not int:
            return
        entry = self._pending.pop(call_id, None)
        if entry is None:
            return
        future, session = entry
        if future.done():
            return
        if self.secure_input and message.get("sessionId") != session:
            future.set_exception(CastCommandError("wrong response session"))
            return
        if "error" in message:
            future.set_exception(CastCommandError("cdp error"))
            return
        result = message.get("result")
        if not isinstance(result, dict):
            future.set_exception(CastCommandError("cdp error"))
            return
        future.set_result(result)

    def _shutdown(self) -> None:
        if not self._closed:
            self._closed = True
            self._invalidate()
        self._watch = None
        pending, self._pending = self._pending, {}
        for future, _ in pending.values():
            if not future.done():
                future.set_exception(CastClosed("closed"))
        self._wake_frames()
        self._pointer_wake.set()

    async def close(self) -> None:
        """수신 작업을 멈추고 대기 중인 응답을 모두 CastClosed로 끝낸 뒤 웹소켓을 닫는다. 여러 번 불러도 된다."""
        if not self._reader.done():
            self._reader.cancel()
            with contextlib.suppress(asyncio.CancelledError, Exception):
                await self._reader
        self._shutdown()
        with contextlib.suppress(Exception):
            await self._ws.close()

    # 포인터

    async def watch_pointer(self, generation: int, accept: Callable[[PointerEvent], bool]) -> None:
        """최상위 문서의 격리 월드에 신뢰 포인터 리스너를 설치한다. 실패하면 설치한 것을 걷고 예외를 낸다."""
        await self.unwatch_pointer()
        token = secrets.token_hex(12)
        watch = _Watch(name="__hejo_pointer_" + token, world="hejo_pointer_" + secrets.token_hex(8),
                       mark=secrets.token_hex(16), generation=generation)
        self._accept = accept
        self._watch = watch
        try:
            # Runtime 도메인을 켜지 않으면 bindingCalled가 오지 않는다(실제 Chromium에서 확인).
            await self.call("Runtime.enable")
            await self.call("Runtime.addBinding", {"name": watch.name, "executionContextName": watch.world})
            source = _listener(watch)
            added = await self.call("Page.addScriptToEvaluateOnNewDocument", {"source": source,
                                                                              "worldName": watch.world})
            identifier = added.get("identifier")
            if not isinstance(identifier, str):
                raise CastCommandError("script")
            watch = replace(watch, script=identifier)
            self._watch = watch
            context = await self._top_world(watch)
            result = await self.call("Runtime.evaluate", {"expression": source, "contextId": context, "silent": True})
            if "exceptionDetails" in result:
                raise CastCommandError("listener")
        except BaseException:
            self._watch = watch
            await self.unwatch_pointer()
            raise

    async def _top_world(self, watch: _Watch) -> int:
        tree = await self.call("Page.getFrameTree")
        frame = tree.get("frameTree", {}).get("frame", {}) if isinstance(tree.get("frameTree"), dict) else {}
        frame_id = frame.get("id") if isinstance(frame, dict) else None
        if not isinstance(frame_id, str):
            raise CastCommandError("frame")
        world = await self.call("Page.createIsolatedWorld", {"frameId": frame_id, "worldName": watch.world})
        context = world.get("executionContextId")
        if isinstance(context, bool) or not isinstance(context, int):
            raise CastCommandError("world")
        return context

    async def unwatch_pointer(self) -> None:
        """리스너·바인딩·스크립트를 걷고 포인터 칸을 비운다. 실패해도 예외를 내지 않고, 이후 알림은 모두 버린다."""
        watch, self._watch = self._watch, None
        self._move = self._click = None
        if watch is None or self._closed:
            return
        with contextlib.suppress(Exception):
            if watch.script is not None:
                await self.call("Page.removeScriptToEvaluateOnNewDocument", {"identifier": watch.script})
        with contextlib.suppress(Exception):
            await self.call("Runtime.removeBinding", {"name": watch.name})
        with contextlib.suppress(Exception):
            context = await self._top_world(watch)
            await self.call("Runtime.evaluate", {"expression": _unlistener(watch), "contextId": context,
                                                 "silent": True})

    async def next_pointer(self) -> PointerEvent:
        """다음 포인터 이벤트. 클릭은 이동에 덮어쓰이지 않게 먼저 준다."""
        while True:
            if self._click is not None:
                event, self._click = self._click, None
                return event
            if self._move is not None:
                event, self._move = self._move, None
                return event
            if self._closed:
                raise CastClosed("closed")
            self._pointer_wake.clear()
            await self._pointer_wake.wait()

    def _on_binding(self, params: object) -> None:
        watch = self._watch
        if watch is None or not self.valid or not isinstance(params, dict) or params.get("name") != watch.name:
            return
        payload = params.get("payload")
        if not isinstance(payload, str) or len(payload) > _MAX_POINTER_PAYLOAD:
            return
        try:
            data = json.loads(payload)
        except ValueError:
            return
        if not isinstance(data, dict) or data.get("mark") != watch.mark:
            return
        generation = data.get("generation")
        if type(generation) is not int or generation != watch.generation:
            return
        kind = data.get("kind")
        x, y = _number(data.get("x")), _number(data.get("y"))
        created, skew = _number(data.get("created")), _number(data.get("skew"))
        if (kind not in ("move", "click") or x is None or y is None or created is None or skew is None
                or not 0 <= x < 1 or not 0 <= y < 1 or skew < 0):
            return
        event = PointerEvent(kind=kind, x=x, y=y, created=created / 1000, skew=skew / 1000)
        try:
            accepted = self._accept(event) is True
        except Exception:
            accepted = False
        if not accepted or self._watch is not watch:
            return
        if kind == "click":
            self._click = event
        else:
            self._move = event
        self._pointer_wake.set()
