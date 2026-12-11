"""실제 Hermes 어댑터: `HermesRunner`·`HermesAdmin`(runner.py)을 Hermes 프로세스 안에서 구현한다.

**실측 확인(3단계, 루프백 모드)**: 이 어댑터는 실제 Hermes v0.21.5 웹앱 안에서 세션·턴·허락·질문·설정 적용·컨텍스트가 동작함을 확인했다(계약 13절 U3). 관리 호출은 4단계에서 프로세스 안 호출로 바꿨다. 계약 2절의
"실제 어댑터가 하는 일"을 소스(`tui_gateway/server.py`의 `dispatch`·`Transport`)를 읽은 대로 옮긴 것이고,
3단계 실측에서 확인·보정한다. 그래서:

- Hermes 모듈 import는 **이 파일의 함수 안에서만**(지연) 한다. 이 파일을 import하는 것만으로는 Hermes가 필요 없다.
- 세션(`session.create`·`session.resume`·`prompt.submit`·`approval.respond`·`request.answer`·`config.set`·`session.interrupt`)은
  Hermes 프로세스 안에서 `tui_gateway.server.dispatch(요청, 전송기)`를 직접 부르고, 서버가 내는 프레임은 우리 전송기가 받는다.
  (대안인 `/api/ws` 내부 클라이언트 방식은 쓰지 않았다.)
- 프로필·모델·툴셋·스킬은 Hermes 표준 REST 핸들러를 **같은 프로세스 안에서** ASGI로 직접 부른다(소켓·세션 토큰·로그인 쿠키를
  쓰지 않으므로 루프백 모드와 게이트 모드에서 똑같이 동작한다. 앱 미들웨어(인증 게이트·Host 검사)만 건너뛰고 라우팅·`?profile=` 범위
  처리·핸들러는 그대로 지난다. 프로세스 밖에서는 이 경로에 도달할 수 없다. 계약 1.8절).
- **(주제, 직원) 세션의 영구 고정은 `idempotency_key`가 아니라 저장한 `hermes_session_id`와 `session.resume`에 의존한다**
  (`idempotency_key`는 Hermes 메모리의 300초 재시도 창 안에서만 같은 세션을 돌려준다. 계약 1.5절).
- 프레임 ↔ `TurnEvent` 변환은 순수 함수(`gateway_frames.py`)로 따로 시험한다.
"""

from __future__ import annotations

import asyncio
import base64
import hashlib
import itertools
import json
import logging
import os
import re
import stat
import threading
import sqlite3
import urllib.parse
from pathlib import Path
from typing import Any, AsyncIterator, Callable

from .constants import AVATAR_MAX_BYTES, PROFILE_NAME_PATTERN
from .gateway_frames import FrameTranslator, config_set_calls, usage_from_payload, usage_total_from_frame, usage_total_from_info
from .runner import (
    AgentConfigSnapshot,
    AppliedItem,
    HermesConfirmationRequired,
    AppliedSettings,
    CustomerRow,
    CustomerSession,
    CustomerSessionsUnavailable,
    HermesError,
    HermesProfile,
    HermesProfileExists,
    HermesUnavailable,
    ModelOption,
    ModelRef,
    OpenedSession,
    RunnerAttachment,
    RunnerSettings,
    SessionRef,
    Skill,
    Toolset,
    TurnEvent,
    TurnRequest,
)

_RPC_TIMEOUT_SECONDS = 120.0
_TOOL_PROGRESS_MODE = "all"  # HEJO 세션의 진행 모드(계약 2절 '도구 진행 이벤트 보장'): 앱이 자체 표시 설정(S15)으로 거른다

log = logging.getLogger("hejo_app")


def _inner_asgi(app: Any) -> Any:
    """앱의 사용자 미들웨어(인증 게이트·Host 검사)를 뺀 안쪽 층: 예외 처리(앱이 등록한 핸들러 그대로) → FastAPI의 비동기
    종료 스택(라우트가 `fastapi_middleware_astack`을 요구한다) → 라우터. FastAPI `build_middleware_stack`의 안쪽 두 층과 같다."""
    from starlette.middleware.exceptions import ExceptionMiddleware

    stack = app.router
    try:
        from fastapi.middleware.asyncexitstack import AsyncExitStackMiddleware

        stack = AsyncExitStackMiddleware(stack)
    except ImportError:  # 이 FastAPI 버전에는 그 층이 없다
        pass
    handlers = {key: value for key, value in app.exception_handlers.items() if key not in (500, Exception)}
    return ExceptionMiddleware(stack, handlers=handlers, debug=app.debug)


async def asgi_call(app: Any, method: str, path: str, query_string: bytes, body: bytes) -> tuple[int, bytes]:
    """ASGI 앱을 같은 프로세스 안에서 직접 호출해 `(상태 코드, 본문)`을 돌려준다.

    앱의 사용자 미들웨어(인증 게이트·Host 검사)를 지나지 않는다. 핸들러가 `request.app`을 쓰므로 `scope["app"]`을 채운다.
    """
    sent_request = False
    messages: list[dict[str, Any]] = []

    async def receive() -> dict[str, Any]:
        nonlocal sent_request
        if not sent_request:
            sent_request = True
            return {"type": "http.request", "body": body, "more_body": False}
        return {"type": "http.disconnect"}

    async def send(message: dict[str, Any]) -> None:
        messages.append(message)

    headers = [(b"host", b"127.0.0.1"), (b"accept", b"application/json")]
    if body:
        headers.append((b"content-type", b"application/json"))
    scope = {
        "type": "http", "asgi": {"version": "3.0"}, "http_version": "1.1", "method": method, "scheme": "http",
        "path": path, "raw_path": path.encode(), "root_path": "", "query_string": query_string, "headers": headers,
        "client": ("127.0.0.1", 0), "server": ("127.0.0.1", 0), "app": app,
    }
    try:
        await _inner_asgi(app)(scope, receive, send)
    except Exception as exc:  # noqa: BLE001 - 처리되지 않은 HTTP 오류는 상태 코드로 바꾼다
        status = getattr(exc, "status_code", None)
        if not isinstance(status, int):
            raise
        detail = getattr(exc, "detail", None)
        if detail is None and hasattr(exc, "errors"):
            detail = "validation error"
        return status, json.dumps({"detail": detail}, ensure_ascii=False, default=str).encode()
    status = next((m["status"] for m in messages if m["type"] == "http.response.start"), 500)
    return status, b"".join(m.get("body", b"") for m in messages if m["type"] == "http.response.body")


def process_hermes_home() -> Path:
    """프로세스 시작 프로필의 `$HERMES_HOME`(Hermes `get_process_hermes_home()`). 요청 범위의 홈이 아니다.

    Hermes를 import할 수 없으면 환경 변수 `HERMES_HOME`만 쓴다. 둘 다 없으면 추측하지 않고 실패한다
    (임의의 홈 디렉터리에 DB를 만들지 않는다).
    """
    try:
        from hermes_constants import get_process_hermes_home  # type: ignore[import-not-found]

        return Path(get_process_hermes_home())
    except ImportError:
        value = os.environ.get("HERMES_HOME", "").strip()
        if not value:
            raise HermesUnavailable("HERMES_HOME을 알 수 없습니다(Hermes 안에서 실행되지 않음).") from None
        return Path(value)


_PNG_SIGNATURE = b"\x89PNG\r\n\x1a\n"


def avatar_profile_home(hermes_home: Path, profile: str) -> Path | None:
    """계약 6절 직원 사진의 프로필 홈: `default`는 `$HERMES_HOME` 자체, 그 밖은 `$HERMES_HOME/profiles/<이름>`. 이름 규칙에 안 맞으면 `None`."""
    if profile == "default":
        return hermes_home
    if not re.fullmatch(PROFILE_NAME_PATTERN, profile):
        return None
    return hermes_home / "profiles" / profile


def read_avatar_file(profile_home: Path, *, whole: bool) -> tuple[os.stat_result, bytes] | None:
    """`<profile_home>/assets/avatar.png`가 읽을 수 있는 사진이면 `(stat, 바이트)`, 아니면 `None`(예외를 올리지 않는다).

    실제 경로가 `assets`(실제 경로) 안의 일반 파일이고 크기가 1..`AVATAR_MAX_BYTES`이며 PNG 서명으로 시작해야 한다.
    `whole`이 거짓이면 서명만 읽는다. 읽기만 하고, 경로·바이트는 로그에 남기지 않는다."""
    try:
        assets = os.path.realpath(profile_home / "assets")
        target = os.path.realpath(profile_home / "assets" / "avatar.png")
        if target == assets or os.path.commonpath([assets, target]) != assets:
            return None
        fd = os.open(target, os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_NONBLOCK", 0))
        try:
            info = os.fstat(fd)
            if not stat.S_ISREG(info.st_mode) or not 1 <= info.st_size <= AVATAR_MAX_BYTES:
                return None
            want = AVATAR_MAX_BYTES + 1 if whole else len(_PNG_SIGNATURE)
            chunks: list[bytes] = []
            size = 0
            while size < want:
                chunk = os.read(fd, want - size)
                if not chunk:
                    break
                chunks.append(chunk)
                size += len(chunk)
        finally:
            os.close(fd)
    except (OSError, ValueError):
        return None
    data = b"".join(chunks)
    if not data.startswith(_PNG_SIGNATURE) or len(data) > AVATAR_MAX_BYTES:
        return None
    return info, data


class _Sink:
    """`tui_gateway` 전송기(`write(obj) -> bool`, `close()`). 서버가 쓰는 프레임을 응답 대기자나 턴 채널로 나눠 준다.

    `write`는 Hermes 작업 스레드에서 불리므로 이벤트 루프로 넘길 때 `call_soon_threadsafe`를 쓴다.
    """

    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._waiters: dict[str, tuple[threading.Event, dict[str, Any]]] = {}
        self._channels: dict[str, tuple[asyncio.AbstractEventLoop, asyncio.Queue]] = {}

    def expect(self, rid: str) -> tuple[threading.Event, dict[str, Any]]:
        waiter = (threading.Event(), {})
        with self._lock:
            self._waiters[rid] = waiter
        return waiter

    def forget(self, rid: str) -> None:
        with self._lock:
            self._waiters.pop(rid, None)

    def open_channel(self, runtime_session_id: str, loop: asyncio.AbstractEventLoop) -> asyncio.Queue:
        queue: asyncio.Queue = asyncio.Queue()
        with self._lock:
            self._channels[runtime_session_id] = (loop, queue)
        return queue

    def close_channel(self, runtime_session_id: str) -> None:
        with self._lock:
            self._channels.pop(runtime_session_id, None)

    def write(self, obj: dict) -> bool:
        if "id" in obj and ("result" in obj or "error" in obj):
            with self._lock:
                waiter = self._waiters.get(str(obj["id"]))
            if waiter:
                waiter[1].update(obj)
                waiter[0].set()
            return True
        params = obj.get("params") if isinstance(obj.get("params"), dict) else {}
        session_id = str(params.get("session_id") or "")
        with self._lock:
            channel = self._channels.get(session_id)
        if channel:
            loop, queue = channel
            loop.call_soon_threadsafe(queue.put_nowait, obj)
        return True

    def close(self) -> None:
        return None


class GatewayAdapter:
    """`HermesRunner`와 `HermesAdmin`을 함께 구현한다. 인스턴스 하나를 프로세스 안에서 공유한다."""

    def __init__(self) -> None:
        self._sink = _Sink()
        self._ids = itertools.count(1)
        self._runtime_ids: dict[tuple[str, str], str] = {}  # (프로필, 저장 id) → 런타임 세션 id
        self._capabilities_sent = False
        self._state_lock = threading.Lock()
        self._progress_warned = False
        # 턴 토큰 측정(계약 2절 '턴 토큰 측정'): 런타임 세션 id → 그 런타임의 마지막으로 아는 누적 `total`(시작값). 메모리에만 둔다.
        # 키가 없으면 '모름'이다.
        self._token_starts: dict[str, int] = {}

    # -- 게이트웨이(JSON-RPC) -------------------------------------------------------------------------------------
    def _gateway(self) -> Any:
        try:
            from tui_gateway import server as gateway  # type: ignore[import-not-found]
        except ImportError as exc:
            raise HermesUnavailable("Hermes tui_gateway를 import할 수 없습니다.") from exc
        return gateway

    def _rpc(self, method: str, params: dict[str, Any]) -> dict[str, Any]:
        gateway = self._gateway()
        rid = f"hejo-{next(self._ids)}"
        event, box = self._sink.expect(rid)
        try:
            immediate = gateway.dispatch({"jsonrpc": "2.0", "id": rid, "method": method, "params": params}, self._sink)
            if immediate is None:  # 긴 핸들러는 작업 풀에서 돌고 응답은 전송기로 온다
                if not event.wait(_RPC_TIMEOUT_SECONDS):
                    raise HermesUnavailable(f"Hermes 응답 시간 초과: {method}")
                immediate = box
        finally:
            self._sink.forget(rid)
        if "error" in immediate:
            err = immediate["error"] or {}
            raise HermesError(f"{method}: {err.get('message', 'error')} ({err.get('code')})")
        return immediate.get("result") or {}

    def _ensure_capabilities(self) -> None:
        with self._state_lock:
            if self._capabilities_sent:
                return
            self._capabilities_sent = True
        self._rpc("client.capabilities", {"server_requests": True})  # 먼저 보내야 허락·질문이 전달된다

    def _runtime_session(self, ref: SessionRef, *, force_resume: bool = False) -> str:
        key = (ref.profile, ref.hermes_session_id)
        if not force_resume and key in self._runtime_ids:
            return self._runtime_ids[key]
        self._ensure_capabilities()
        # `profile`을 넘겨야 Hermes가 그 프로필의 state.db에서 세션을 찾는다(안 넘기면 시작 프로필 DB만 본다 → 고객 세션은 4007). 저장한 id(고객 세션은 뿌리 id)를
        # 그대로 준다: Hermes가 압축 tip으로 이어 준다(계약 1.9절). tip을 구해 넘기거나 저장 id를 덮어쓰지 않는다.
        result = self._rpc("session.resume", {"session_id": ref.hermes_session_id, "profile": ref.profile})
        runtime_id = str(result["session_id"])
        self._start_from_resume(runtime_id, result)
        self._ensure_tool_progress(runtime_id)
        self._runtime_ids[key] = runtime_id
        return runtime_id

    def _ensure_tool_progress(self, runtime_id: str) -> None:
        """HEJO가 열거나 이어 받은 세션에 한해, Hermes 메모리의 세션 진행 모드(`tool_progress_mode`)를 `all`로 둔다(계약 2절).

        Hermes는 이 값이 `off`면 `tool.start`·`tool.complete`·`tool.generating`을 보내지 않는다. 값은 세션을 만들 때 사용자 설정
        `display.tool_progress`에서 읽히므로 그 세션 기록(`tui_gateway.server._sessions[<런타임 id>]`)만 `_sessions_lock` 아래에서 바꾼다.
        사용자 설정 파일은 쓰지 않고(`config.set` 미사용) 다른 세션은 건드리지 않는다. 구조가 달라 둘 수 없으면 전달은 그대로 진행하고
        경고를 프로세스에서 한 번만 남긴다(예외 종류만, 본문·인자 값은 남기지 않는다)."""
        try:
            gateway = self._gateway()
            sessions = getattr(gateway, "_sessions")
            lock = getattr(gateway, "_sessions_lock")
            with lock:
                record = sessions.get(runtime_id)
                if not isinstance(record, dict):
                    raise LookupError("session record missing")
                record["tool_progress_mode"] = _TOOL_PROGRESS_MODE
        except Exception as exc:  # noqa: BLE001 - 모드를 못 둬도 전달은 계속한다
            with self._state_lock:
                if self._progress_warned:
                    return
                self._progress_warned = True
            log.warning("Hermes 세션의 도구 진행 모드를 둘 수 없습니다(구조 불일치: %s). 활동 이벤트가 오지 않을 수 있습니다.", type(exc).__name__)

    # -- HermesRunner ---------------------------------------------------------------------------------------------
    def open_session(
        self, profile: str, *, idempotency_key: str, title: str | None = None, cwd: str | None = None
    ) -> OpenedSession:
        self._ensure_capabilities()
        params: dict[str, Any] = {"profile": profile, "idempotency_key": idempotency_key}
        if title:
            params["title"] = title
        if cwd:
            params["cwd"] = cwd  # 프로젝트 작업 폴더(존재하는 폴더만 Hermes가 작업 공간으로 인정한다)
        result = self._rpc("session.create", params)
        stored = str(result["stored_session_id"])
        runtime_id = str(result["session_id"])
        self._start_from_create(runtime_id, result)
        self._ensure_tool_progress(runtime_id)
        self._runtime_ids[(profile, stored)] = runtime_id
        return OpenedSession(hermes_session_id=stored)

    # -- 턴 토큰 측정(계약 2절) ------------------------------------------------------------------------------------
    # 이미 받는 응답(`session.create`·`session.resume`·`message.complete`)만 읽는다. 측정 때문에 Hermes를 더 부르지 않고
    # (`session.usage` RPC 없음) 기다리거나 다시 시도하지 않는다. 값은 로그에 남기지 않는다.
    def _start_from_create(self, runtime_id: str, result: dict[str, Any]) -> None:
        """규칙 1: 이미 아는 런타임이면 그대로 둔다. 모르는 런타임이고 `message_count`가 0이면 시작값 0, 아니면 '모름'."""
        count = result.get("message_count")
        with self._state_lock:
            if runtime_id in self._token_starts:
                return
            if isinstance(count, int) and not isinstance(count, bool) and count == 0:
                self._token_starts[runtime_id] = 0

    def _start_from_resume(self, runtime_id: str, result: dict[str, Any]) -> None:
        """규칙 2·5: `session.resume` 응답의 `info.usage.total`이 숫자면 그것이 시작값, 없으면 '모름'."""
        total = usage_total_from_info(result.get("info"))
        with self._state_lock:
            if total is None:
                self._token_starts.pop(runtime_id, None)
            else:
                self._token_starts[runtime_id] = total

    def _measure_turn(self, runtime_id: str, end: int | None) -> int | None:
        """규칙 3·4·4-1: 끝값으로 이 턴의 토큰을 계산하고 시작값을 끝값으로 바꾼다. 끝값이 없으면 시작값을 '모름'으로 되돌린다."""
        with self._state_lock:
            start = self._token_starts.get(runtime_id)
            if end is None:
                self._token_starts.pop(runtime_id, None)
                return None
            self._token_starts[runtime_id] = end
        if start is None:
            return None
        return end - start if end >= start else end

    def _forget_start(self, runtime_id: str) -> None:
        """규칙 4-1: 접수된(또는 접수됐을 수 있는) 턴의 끝값을 받지 못했다 → 그 런타임의 시작값은 '모름'."""
        with self._state_lock:
            self._token_starts.pop(runtime_id, None)

    def _attach(self, runtime_id: str, attachments: tuple[RunnerAttachment, ...]) -> list[str]:
        """첨부를 세션에 붙인다: 이미지는 `image.attach_bytes`(다음 `prompt.submit`에 실려 간다), 파일은 `file.attach`
        (`data_url`로 바이트를 보내고, 돌아온 `ref_text`(`@file:...`)를 프롬프트 앞에 붙여야 직원이 읽는다). 바이트는 로그에 남기지 않는다."""
        refs: list[str] = []
        for item in attachments:
            try:
                raw = Path(item.path).read_bytes()
            except OSError as exc:
                raise HermesError(f"첨부를 읽을 수 없습니다: {type(exc).__name__}") from exc
            encoded = base64.b64encode(raw).decode("ascii")
            if item.kind == "image":
                self._rpc("image.attach_bytes", {"session_id": runtime_id, "content_base64": encoded, "filename": item.name})
            else:
                result = self._rpc("file.attach", {
                    "session_id": runtime_id, "name": item.name,
                    "data_url": f"data:{item.mime or 'application/octet-stream'};base64,{encoded}",
                })
                ref = result.get("ref_text")
                if isinstance(ref, str) and ref:
                    refs.append(ref)
        return refs

    def _submit(self, runtime_id: str, text: str, attachments: tuple[RunnerAttachment, ...]) -> dict[str, Any]:
        refs = self._attach(runtime_id, attachments) if attachments else []
        if refs:
            text = "\n".join([*refs, text])
        return self._rpc("prompt.submit", {"session_id": runtime_id, "text": text})

    async def run_turn(self, request: TurnRequest) -> AsyncIterator[TurnEvent]:
        loop = asyncio.get_running_loop()
        runtime_id = await asyncio.to_thread(self._runtime_session, request.session)
        text = f"{request.context_block}\n\n{request.text}" if request.context_block else request.text
        queue = self._sink.open_channel(runtime_id, loop)
        translator = FrameTranslator()
        submitted = False  # 이 런타임에 보낸 프롬프트가 접수됐을 수 있다(끝값을 못 받으면 시작값을 '모름'으로 되돌린다)
        measured = False
        try:
            try:
                submitted = True
                await asyncio.to_thread(self._submit, runtime_id, text, request.attachments)
            except HermesError as exc:
                submitted = False  # Hermes가 거절했다: 접수된 턴이 없다
                if "4001" not in str(exc):
                    raise
                # 런타임 세션이 사라짐 → 저장 id로 되살려 한 번 다시 보낸다(첨부도 새 세션에 다시 붙인다)
                self._sink.close_channel(runtime_id)
                runtime_id = await asyncio.to_thread(self._runtime_session, request.session, force_resume=True)
                queue = self._sink.open_channel(runtime_id, loop)
                submitted = True
                try:
                    await asyncio.to_thread(self._submit, runtime_id, text, request.attachments)
                except HermesError:
                    submitted = False
                    raise
            while True:
                frame = await queue.get()
                end = usage_total_from_frame(frame)
                for event in translator.translate(frame):
                    if event["type"] == "completed":
                        event = {**event, "tokens": self._measure_turn(runtime_id, end)}
                        measured = True
                    yield event
                    if event["type"] == "completed":
                        return
        finally:
            self._sink.close_channel(runtime_id)
            if submitted and not measured:
                self._forget_start(runtime_id)

    def respond_approval(self, session: SessionRef, request_id: str, choice: str) -> None:
        runtime_id = self._runtime_session(session)
        self._rpc("approval.respond", {"session_id": runtime_id, "request_id": request_id, "choice": choice})

    def answer_question(self, session: SessionRef, request_id: str, answers: dict[str, str | None]) -> None:
        self._rpc("request.answer", {"id": request_id, "result": {"answers": answers}})

    def apply_settings(self, session: SessionRef, settings: RunnerSettings) -> AppliedSettings:
        runtime_id = self._runtime_session(session)
        outcome: dict[str, AppliedItem] = {}
        names = {"model": "model", "reasoning": "reasoning", "yolo": "yolo"}
        for key, value in config_set_calls(settings):
            params: dict[str, Any] = {"session_id": runtime_id, "key": key, "value": value}
            if key == "model":
                params["confirm_expensive_model"] = True  # 사용자가 직접 고른 모델이다
            try:
                self._rpc("config.set", params)
                outcome[names[key]] = AppliedItem(applied=True)
            except HermesError as exc:
                outcome[names[key]] = AppliedItem(applied=False, reason=str(exc))
        return AppliedSettings(model=outcome.get("model"), reasoning=outcome.get("reasoning"), yolo=outcome.get("yolo"))

    def interrupt(self, session: SessionRef) -> None:
        self._rpc("session.interrupt", {"session_id": self._runtime_session(session)})

    def set_cwd(self, session: SessionRef, path: str) -> None:
        """`session.cwd.set`: 쉬고 있는 세션의 작업 폴더를 옮긴다(진행 중이면 Hermes가 4009로 거절 → `HermesError`)."""
        self._rpc("session.cwd.set", {"session_id": self._runtime_session(session), "cwd": path})

    def compress(self, session: SessionRef) -> dict[str, int | None] | None:
        """`session.compress`(진행 중인 턴이 있으면 Hermes가 4009로 거절 → `HermesError`). 결과의 `status`가 `compressed`일 때만
        사용량(`usage`의 `context_used`·`context_max`)을 돌려준다. 압축 본문·메시지 목록은 읽지 않는다."""
        runtime_id = self._runtime_session(session)
        result = self._rpc("session.compress", {"session_id": runtime_id})
        if result.get("status") != "compressed":
            return None
        return usage_from_payload(result.get("usage")) or {"used": None, "limit": None}

    def steer(self, session: SessionRef, text: str, attachments: tuple[RunnerAttachment, ...] = ()) -> None:
        """진행 중인 턴에 끼워 넣기: 같은 `prompt.submit`을 한 번 더 보낸다. Hermes가 진행 중인 세션이면 `display.busy_input_mode`
        설정대로 끼워 넣는다(응답 `status`: steered·redirected·queued). 진행 중인 턴의 프레임은 그 턴의 `run_turn`이 이미 받고 있다."""
        runtime_id = self._runtime_session(session)
        self._submit(runtime_id, text, attachments)

    # -- 표준 REST(루프백) ----------------------------------------------------------------------------------------
    def _rest(self, method: str, path: str, *, query: dict[str, str] | None = None, body: Any = None) -> Any:
        """Hermes 웹 앱의 라우터를 같은 프로세스 안에서 부른다(앱 미들웨어는 지나지 않는다)."""
        try:
            from hermes_cli.web_server import app  # type: ignore[import-not-found]
        except ImportError as exc:
            raise HermesUnavailable("Hermes 웹 서버를 import할 수 없습니다.") from exc
        data = json.dumps(body).encode() if body is not None else b""
        status, raw = asyncio.run(
            asgi_call(app, method, path, urllib.parse.urlencode(query or {}).encode(), data)
        )
        if status >= 400:
            detail = ""
            try:
                detail = str(json.loads(raw).get("detail", ""))
            except (ValueError, AttributeError):
                pass
            if status == 400 and "exist" in detail.lower():
                raise HermesProfileExists(detail)
            raise HermesError(f"{method} {path}: HTTP {status} {detail}".strip())
        return json.loads(raw) if raw else None

    def list_profiles(self) -> list[HermesProfile]:
        data = self._rest("GET", "/api/profiles")
        return [
            HermesProfile(
                name=p["name"], display_name=(p.get("display_name") or p["name"]), role=p.get("role") or None, model=p.get("model") or None
            )
            for p in (data or {}).get("profiles", [])
        ]

    def list_models(self, profile: str) -> list[ModelOption]:
        """`GET /api/model/options`의 모델 목록. 모델별 한도 정보는 소스로 확정하지 못해(계약 1.4절) 현재 모델에만
        `GET /api/model/info`의 `effective_context_length`(0이면 모름)를 붙인다. 나머지는 `None`이다."""
        data = self._rest("GET", "/api/model/options", query={"profile": profile}) or {}
        window: int | None = None
        try:
            info = self._rest("GET", "/api/model/info", query={"profile": profile}) or {}
            value = info.get("effective_context_length")
            window = value if isinstance(value, int) and not isinstance(value, bool) and value > 0 else None
        except HermesError:
            window = None  # 보조 정보라서 실패해도 목록은 준다(연결 실패는 위 호출이 이미 HermesUnavailable로 알린다)
        options: list[ModelOption] = []
        for provider in data.get("providers", []):
            for model_id in provider.get("models", []):
                is_current = bool(provider.get("is_current")) and model_id == data.get("model")
                options.append(ModelOption(
                    provider=provider["slug"], id=model_id, label=model_id, context_window=window if is_current else None,
                    provider_name=provider.get("name") or provider["slug"], current=is_current,
                ))
        return options

    # -- HermesAdmin ----------------------------------------------------------------------------------------------
    def create_profile(self, name: str, *, description: str | None) -> None:
        body: dict[str, Any] = {"name": name, "clone_from_default": True}
        if description:
            body["description"] = description
        self._rest("POST", "/api/profiles", body=body)

    def list_toolsets(self, profile: str) -> list[Toolset]:
        data = self._rest("GET", "/api/tools/toolsets", query={"profile": profile}) or []
        return [Toolset(name=t["name"], configured=bool(t.get("configured")), enabled=bool(t.get("enabled"))) for t in data]

    def set_toolset(self, profile: str, name: str, enabled: bool) -> None:
        self._rest("PUT", f"/api/tools/toolsets/{urllib.parse.quote(name)}", body={"enabled": enabled, "profile": profile})

    def list_skills(self, profile: str) -> list[Skill]:
        data = self._rest("GET", "/api/skills", query={"profile": profile}) or []
        return [Skill(name=s["name"], enabled=bool(s.get("enabled", True))) for s in data]

    def set_skill(self, profile: str, name: str, enabled: bool) -> None:
        self._rest("PUT", "/api/skills/toggle", body={"name": name, "enabled": enabled, "profile": profile})

    def get_agent_config(self, profile: str) -> AgentConfigSnapshot:
        """소스(`web_routers/config_env.py`·`models.py`)를 읽은 대로: `GET /api/config?profile=`는 기본값이 합쳐진 설정을 주지만 `model`을
        문자열(`default`)로 납작하게 만들어 provider를 잃는다. 그래서 모델은 설정만 읽는 `GET /api/model/auxiliary?profile=`의
        `main: {provider, model}`에서 가져온다(`/api/model/info`는 컨텍스트 조회가 최대 5초 걸려 쓰지 않는다). 추론은 `agent.reasoning_effort`
        (`resolve_reasoning_config`가 읽는 키, 기본값 표에는 없다), 승인은 `approvals.mode`(YAML의 맨 `off`는 `False`로 읽히므로 정규화)·`approvals.timeout`."""
        config = self._rest("GET", "/api/config", query={"profile": profile}) or {}
        main = (self._rest("GET", "/api/model/auxiliary", query={"profile": profile}) or {}).get("main") or {}
        model_id = str(main.get("model") or "").strip()
        model = ModelRef(provider=str(main.get("provider") or ""), id=model_id) if model_id else None
        agent = config.get("agent") if isinstance(config.get("agent"), dict) else {}
        raw_effort = agent.get("reasoning_effort")
        if raw_effort is False:
            reasoning: str | None = "none"  # YAML `false` = 추론 끔(Hermes `parse_reasoning_effort`)
        else:
            reasoning = str(raw_effort).strip().lower() or None if isinstance(raw_effort, str) else None
        approvals = config.get("approvals") if isinstance(config.get("approvals"), dict) else {}
        mode = approvals.get("mode", "smart")
        if mode is False:
            mode = "off"
        mode = mode.strip().lower() if isinstance(mode, str) else "manual"
        if mode not in ("manual", "smart", "off"):
            mode = "manual"  # Hermes `_normalize_approval_mode`와 같다
        timeout = approvals.get("timeout", 300)
        timeout = timeout if isinstance(timeout, int) and not isinstance(timeout, bool) else 300
        return AgentConfigSnapshot(model=model, reasoning=reasoning, approvals_mode=mode, approvals_timeout=timeout)

    def set_model(self, profile: str, provider: str, model: str, *, confirm: bool = False) -> None:
        """`POST /api/model/set {scope: "main", provider, model, confirm_expensive_model}`. 비싼 모델이면 Hermes가 **200**으로
        `{ok: false, confirm_required: true, confirm_message}`를 돌려주고 아무것도 쓰지 않는다(`confirm_expensive_model: true`로 다시 보내야 쓴다)."""
        result = self._rest("POST", "/api/model/set", query={"profile": profile}, body={
            "scope": "main", "provider": provider, "model": model, "confirm_expensive_model": bool(confirm), "profile": profile,
        }) or {}
        if result.get("confirm_required"):
            raise HermesConfirmationRequired(str(result.get("confirm_message") or "확인이 필요한 변경입니다."))
        if not result.get("ok"):
            raise HermesError("POST /api/model/set: 모델을 바꾸지 못했습니다.")

    def update_config(self, profile: str, patch: dict[str, Any]) -> None:
        """`PUT /api/config?profile=`은 디스크 설정에 깊게 합쳐 저장하므로 키를 지우는 방법이 없다. 그래서 `None`(지우기)은 Hermes 기본값 표기로 바꿔
        보낸다: `agent.reasoning_effort`는 빈 문자열이 '지정 없음'이다(`hermes_constants.resolve_reasoning_config`→`parse_reasoning_effort("")`=`None`).
        **`model` 키는 어떤 경우에도 보내지 않는다**: Hermes `_deep_merge`는 문자열(`model: ""`)로 `model` 섹션 전체(제공자·base_url 등)를 덮어쓴다.
        모델은 `set_model`(`POST /api/model/set`)로만 바꾼다. 최상위 `model`이 들어오면 아무것도 보내지 않고 `ValueError`(호출한 쪽의 버그)."""
        if "model" in patch:
            raise ValueError("update_config는 model 키를 보내지 않습니다(모델은 set_model로만 바꿉니다).")

        def blank(node: Any) -> Any:
            if node is None:
                return ""
            return {k: blank(v) for k, v in node.items()} if isinstance(node, dict) else node

        self._rest("PUT", "/api/config", query={"profile": profile}, body={"config": blank(patch), "profile": profile})

    def register_project(self, profile: str, name: str, path: str) -> None:
        """작업 폴더를 그 프로필의 Hermes 프로젝트로 등록한다. 소스(`hermes_cli/projects_db.py`)를 읽은 대로: 프로필 홈은
        `hermes_cli.profiles.get_profile_dir`, DB는 `$HERMES_HOME/projects.db`(요청 범위의 홈을 `set_hermes_home_override`로 이 스레드에만
        바꿔 `connect_closing()`이 그 프로필 DB를 연다), 같은 폴더는 `find_by_primary_path`로 건너뛰고 `create_project(conn, name=, primary_path=)`."""
        try:
            from hermes_cli import projects_db as pdb  # type: ignore[import-not-found]
            from hermes_cli.profiles import get_profile_dir  # type: ignore[import-not-found]
            from hermes_constants import reset_hermes_home_override, set_hermes_home_override  # type: ignore[import-not-found]
        except ImportError as exc:
            unavailable = HermesUnavailable("Hermes 프로젝트 DB를 import할 수 없습니다.")
            unavailable.reason = type(exc).__name__
            raise unavailable from exc
        try:
            token = set_hermes_home_override(get_profile_dir(profile))
            try:
                with pdb.connect_closing() as conn:
                    if pdb.find_by_primary_path(conn, path) is None:
                        pdb.create_project(conn, name=name, primary_path=path)
            finally:
                reset_hermes_home_override(token)
        except Exception as exc:  # noqa: BLE001 - 등록 실패는 호출한 쪽이 경고만 남긴다
            failure = HermesError(f"Hermes 프로젝트 등록 실패: {type(exc).__name__}")
            failure.reason = type(exc).__name__
            raise failure from exc

    def _avatar(self, profile: str, *, whole: bool) -> tuple[os.stat_result, bytes] | None:
        """직원 사진(계약 6절): Hermes 모듈 없이 파일만 읽는다. 홈을 모르거나 판정에 걸리면 `None`."""
        try:
            home = avatar_profile_home(process_hermes_home(), profile)
        except HermesUnavailable:
            return None
        return read_avatar_file(home, whole=whole) if home is not None else None

    def avatar_version(self, profile: str) -> str | None:
        found = self._avatar(profile, whole=False)
        if found is None:
            return None
        info = found[0]
        return hashlib.sha256(f"{info.st_size}:{info.st_mtime_ns}".encode()).hexdigest()[:16]

    def read_avatar(self, profile: str) -> bytes | None:
        found = self._avatar(profile, whole=True)
        return found[1] if found is not None else None


class HermesCustomerSessions:
    """`CustomerSessionReader`의 실제 구현(10단계, 계약 2절·16절): 연결 프로필의 Hermes `state.db`를 `hermes_state.SessionDB(read_only=True)`로
    **읽기만** 한다. 프로필 홈은 `register_project`와 같은 `hermes_cli.profiles.get_profile_dir`다. `hermes_state`는 호출 때 지연 import한다.

    라이브러리를 import할 수 없거나·DB가 없지 않은데 열 수 없거나·잠겼거나·Hermes의 이름이 바뀌었으면 `CustomerSessionsUnavailable`(사유 코드)이고
    발견 주기가 그 주기만 건너뛴다. `state.db` 파일이 아직 없으면 오류가 아니라 빈 결과다(고객이 아직 없음).
    """

    PAGE = 200

    def _db_path(self, profile: str) -> Path:
        try:
            from hermes_cli.profiles import get_profile_dir  # type: ignore[import-not-found]
        except ImportError as exc:
            raise CustomerSessionsUnavailable("hermes_import_failed") from exc
        try:
            return Path(get_profile_dir(profile)) / "state.db"
        except Exception as exc:  # noqa: BLE001 - 잘못된 프로필 이름 등
            raise CustomerSessionsUnavailable("profile_dir_unresolved") from exc

    def _read(self, profile: str, work: Callable[[Any], Any], empty: Any) -> Any:
        path = self._db_path(profile)
        try:
            from hermes_state import SessionDB  # type: ignore[import-not-found]
        except ImportError as exc:
            raise CustomerSessionsUnavailable("hermes_import_failed") from exc
        if not path.is_file():
            return empty
        try:
            with SessionDB(path, read_only=True) as db:
                return work(db)
        except CustomerSessionsUnavailable:
            raise
        except (AttributeError, TypeError) as exc:  # Hermes의 이름·시그니처가 바뀜(버전 차이)
            raise CustomerSessionsUnavailable("hermes_api_changed") from exc
        except sqlite3.OperationalError as exc:
            text = str(exc).lower()
            raise CustomerSessionsUnavailable("db_locked" if "locked" in text or "busy" in text else "db_error") from exc
        except sqlite3.Error as exc:
            raise CustomerSessionsUnavailable("db_error") from exc
        except Exception as exc:  # noqa: BLE001 - 읽기 실패는 사유 코드만 올린다(예외 메시지·경로는 올리지 않는다)
            raise CustomerSessionsUnavailable("read_failed") from exc

    def list_root_sessions(self, profile: str, sources: tuple[str, ...]) -> list[CustomerSession]:
        def work(db: Any) -> list[CustomerSession]:
            found: list[tuple[float, CustomerSession]] = []
            offset = 0
            while True:
                page = db.list_sessions_rich(
                    sources=list(sources), include_children=False, project_compression_tips=False,
                    include_archived=True, include_hidden=True, limit=self.PAGE, offset=offset,
                )
                for row in page:
                    session_id = row["id"]
                    lineage = db.get_compression_lineage(session_id)
                    if lineage and lineage[0] != session_id:
                        continue  # 압축으로 이어진 뒤쪽 세션
                    source = row.get("source")
                    if source not in sources:
                        continue
                    found.append((float(row.get("started_at") or 0), CustomerSession(
                        id=str(session_id), source=str(source), cwd=row.get("cwd") or None, title=row.get("title") or None)))
                if len(page) < self.PAGE:
                    break
                offset += self.PAGE
            found.sort(key=lambda item: item[0])  # 오래된 고객부터(편명이 문의 순서를 따르게)
            return [session for _, session in found]

        return self._read(profile, work, [])

    def read_history(self, profile: str, root_session_id: str) -> list[CustomerRow]:
        def work(db: Any) -> list[CustomerRow]:
            rows: list[CustomerRow] = []
            seen: set[Any] = set()
            for segment in db.get_compression_chain(root_session_id):
                for row in db.get_messages(segment, include_compacted=True):
                    if row.get("_compressed_summary"):
                        continue
                    identity = row.get("message_uid") or row["id"]
                    if identity in seen:
                        continue
                    seen.add(identity)
                    metadata = row.get("display_metadata")
                    rows.append(CustomerRow(
                        id=int(row["id"]), role=str(row.get("role") or ""), message_uid=row.get("message_uid") or None,
                        content=row.get("content") if isinstance(row.get("content"), str) else None,
                        tool_calls=tuple(c for c in (row.get("tool_calls") or ()) if isinstance(c, dict)),
                        display_metadata=metadata if isinstance(metadata, dict) else None,
                        timestamp=float(row.get("timestamp") or 0),
                    ))
            return rows

        return self._read(profile, work, [])
