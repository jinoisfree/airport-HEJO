"""`hermes-gateway-v1`을 흉내 내는 가짜 공유 게이트웨이(시험 대역, 계약 1.5절).

- 실제 WebSocket 서버(`127.0.0.1`의 임의 포트)를 자기 스레드의 이벤트 루프에서 띄운다. 연결은 `attach(profile)`이 준 1회용 티켓을
  하위 프로토콜로 내야 받아들인다(티켓은 프로필에 묶인다).
- 클라이언트가 보낸 요청 파라미터를 Hermes `v1.0.2` OpenRPC 명세(`apps/shared/src/gateway-contract.openrpc.json`)의 닫힌 키 집합·필수
  키로 검사한다(`additionalProperties: false`). 어긋나면 `violations`에 쌓고 `4001 invalid_params`로 거절한다. 시험은 `violations == []`를 본다.
- 턴은 `script(profile, *steps)`로 정한 각본대로 이벤트를 낸다. 끊김(`Drop`)은 그 세션을 구독한 연결을 모두 닫고, 이벤트는 재생 고리에
  계속 쌓아 `session.events.since`로 다시 받게 한다.
- 한 세션은 접수된 순서대로 차례를 하나씩만 돌린다(FIFO). 이벤트에는 그 차례의 영수증과 같은 접수번호를 찍는다. Hermes가 스스로 시작하는
  차례는 `auto_turn()`, 다른 화면에서 친 글은 `typed_turn()`, 줄 선 접수의 취소 완료는 `cancel_queued()`로 낸다(Hermes
  `gateway/session_authority.py`의 `_stamp_claim`·`_settle_cancelled`).
- 대기 목록(`pending`)과 대화 기록(`messages`)은 실제 Hermes(v1.0.6)에서 본 모양이다. 접수가 줄에 들어가고·시작하고·끝날 때마다 목록을
  담은 `session.info`가 온다(`queued` → `message.start` → `started` → `message.complete` → 빠짐). 기록의 사용자 행은 그 차례가 시작될 때
  생기고 HEJO 질문이면 `display_metadata.submission_id`, 자동 차례면 `display_kind`를 갖는다. 그 행의 `message_id`는 자동 차례면 목록의
  `input_id`, 나머지는 접수번호다. 도는 차례에 끼워 넣은 글에는 `message_id`가 없다.
- 접수 장부: 같은 `submission_id`를 다시 내면 새로 실행하지 않는다. 내용이 같으면 그 접수의 지금 영수증(끝났으면 `terminal`)을, 다르면
  `admission_conflict`(`field: request_id`)를 준다. `crash()`는 게이트웨이가 갑자기 꺼졌다 켜진 모습이다(돌던 접수가 `unknown`, 줄이 멈춤).
  실제 Hermes(v1.0.6·v1.0.8)에서 본 동작이다(`check-compat.sh`의 '다시 접수'). 실행 횟수는 `session.messages`의 사용자 행으로 센다.
- `trouble(메서드, …)`은 그 메서드의 다음 요청 하나를 거절하거나 응답 없이 연결을 끊는다. `after`면 요청을 처리한 뒤에 그런다.
- `session.create`를 같은 `request_id`로 다시 부르면 요청이 모두 같을 때만 그 세션을 준다(Hermes `session_rules/local_create.py`). `session.prune`은
  끝나지 않은 접수가 있는 세션을 건너뛰고, 없는 번호는 세지 않는다(실제 Hermes v1.0.6에서 본 모양). 구독은 지우기를 막지 않는다.
"""

from __future__ import annotations

import asyncio
import itertools
import json
import logging
import threading
import time
import uuid
from dataclasses import dataclass, field
from typing import Any

import websockets

from hejo_app.hermes_gateway import GATEWAY_PROTOCOL, AttachInfo
from hejo_app.runner import HermesUnavailable

# OpenRPC v1.0.2에서 옮긴 파라미터 키 집합(닫힘)과 필수 키. 기대값은 Hermes 명세에서 왔다(구현에서 가져오지 않았다).
PARAMS: dict[str, tuple[set[str], set[str]]] = {
    "runtime.describe": (set(), set()),
    "client.capabilities": ({"client", "desktop_local", "device", "server_requests"}, set()),
    "session.create": ({"accept_hooks", "api_key", "base_url", "checkpoints", "client", "client_env", "cwd", "cwd_explicit", "editor",
                        "follow_profile_config", "hidden", "ignore_rules", "ignore_user_config", "max_turns", "model", "pass_session_id",
                        "profile", "project_id", "provider", "reasoning", "request_id", "row_cwd", "run_budget", "safe_mode", "service_tier",
                        "skills", "source", "title", "toolsets", "verbose", "yolo"}, set()),
    "session.resume": ({"api_key", "cols", "defer_history", "display_projection", "editor", "latest", "omit_messages", "profile",
                        "session_id", "source", "title", "workspace"}, set()),
    "session.events.since": ({"last_seen", "last_sequence", "profile", "replay_epoch", "session_id"}, {"session_id"}),
    "prompt.submit": ({"api_text", "attachments", "clarify_batch", "display_kind", "finite", "hermes_launched", "input_id", "interrupted",
                       "model_override", "profile", "queued", "session_id", "submission_id", "surface", "text", "title_preview",
                       "turn_author", "unattended", "voice_context", "voice_turn"}, {"session_id", "text"}),
    "approval.respond": ({"choice", "execution_generation", "profile", "prompt_id", "session_id"},
                         {"session_id", "execution_generation", "prompt_id", "choice"}),
    "clarify.respond": ({"answer", "execution_generation", "prompt_id", "session_id"}, {"session_id", "execution_generation", "prompt_id", "answer"}),
    "config.set": ({"confirm_expensive_model", "key", "profile", "scope", "session_id", "value"}, {"key"}),
    "session.mutate": ({"expected_generation", "expected_revision", "operation", "payload", "request_id", "session_id"},
                       {"session_id", "request_id", "expected_revision", "operation", "payload"}),
    "session.interrupt": ({"execution_generation", "hold_queue", "profile", "session_id"}, {"session_id", "execution_generation"}),
    "prompt.cancel": ({"admission_id", "session_id"}, {"admission_id", "session_id"}),
    "prompt.resolve_unknown": ({"admission_id", "execution_generation", "session_id"}, {"admission_id", "execution_generation", "session_id"}),
    "session.steer": ({"execution_generation", "profile", "session_id", "text"}, {"session_id", "execution_generation", "text"}),
    "session.redirect": ({"execution_generation", "profile", "session_id", "text"}, {"session_id", "execution_generation", "text"}),
    "session.info": ({"session_id"}, {"session_id"}),
    "session.prune": ({"empty", "filters", "ids", "never_active_days"}, set()),
    "image.attach_bytes": ({"content_base64", "data", "ext", "filename", "profile", "session_id"}, {"session_id"}),
    "file.attach": ({"data_url", "name", "path", "profile", "session_id", "staged_upload"}, {"session_id"}),
    "profiles.list": ({"include_sessions", "profile"}, set()),
    "profiles.create": ({"clone_all", "clone_channels", "clone_config", "clone_from", "description", "mirror_credentials", "model", "name",
                         "no_alias", "no_skills", "profile", "provider", "report", "share_auth", "soul", "sync_imports"}, {"name"}),
    "model.options": ({"explicit_only", "include_unconfigured", "profile", "refresh", "session_id"}, set()),
    "profiles.describe": ({"name", "profile"}, set()),
    "profiles.configure": ({"confirm_expensive_model", "description", "disabled_skills", "enabled_mcp_servers", "enabled_toolsets", "model",
                            "name", "profile", "provider", "soul", "ui_meta", "ui_meta_expected_revisions"}, set()),
    "projects.for_cwd": ({"cwd", "profile"}, set()),
    "projects.create": ({"board_slug", "color", "description", "folders", "icon", "name", "primary_path", "profile", "slug", "use"}, {"name"}),
}
MUTATE_PAYLOAD = {"model": {"model", "provider", "confirm", "reasoning"}, "reasoning": {"effort"}, "workspace": {"cwd"},
                  "compress": {"focus", "preview", "partial", "keep_last"}}
_SERVER_LOG = logging.getLogger("fake_gateway.server")  # 가짜 서버의 핸드셰이크 기록(티켓 포함)은 시험 기록에 남기지 않는다
_SERVER_LOG.setLevel(logging.WARNING)
CAPABILITIES = ["durable-admission-v1", "event-replay-v1", "clarify-batch-v1", "session-client-v1", "client-identity-v1"]


# -- 각본 단계 --------------------------------------------------------------------------------------------------
@dataclass
class Delta:
    text: str


@dataclass
class Tool:
    name: str
    context: str | None = None
    error: bool = False


@dataclass
class Approve:
    command: str
    choices: tuple[str, ...] = ("once", "deny", "session", "always")
    settle: bool = False  # 참이면 HEJO의 답 없이 다른 곳에서 풀린 것처럼 닫는다(시간 초과 등)


@dataclass
class Clarify:
    question: str
    choices: tuple[str, ...] | None = None
    multi_select: bool = False


@dataclass
class Drop:
    """그 세션을 구독한 연결을 모두 끊는다(이벤트는 계속 재생 고리에 쌓인다)."""


@dataclass
class Sleep:
    seconds: float


@dataclass
class Hold:
    """시험이 `gate.set()`을 부르거나 중단될 때까지 그 차례를 붙잡아 둔다."""

    gate: threading.Event


@dataclass
class Complete:
    text: str = "끝났습니다."
    status: str = "complete"
    total: int | None = 100
    context: tuple[int, int] | None = (1000, 128000)


@dataclass
class Session:
    id: str
    profile: str
    request_id: str
    cwd: str | None
    revision: int = 0
    generation: int = 0
    running: bool = False
    epoch: str = field(default_factory=lambda: uuid.uuid4().hex[:8])
    ring: list[dict[str, Any]] = field(default_factory=list)
    seq: int = 0
    subscribers: set[Any] = field(default_factory=set)
    prompts: dict[str, asyncio.Future] = field(default_factory=dict)
    prompt_meta: dict[str, dict[str, Any]] = field(default_factory=dict)
    interrupted: bool = False
    steers: list[str] = field(default_factory=list)
    usage_total: int = 0
    model: str = "model-example-1"
    messages: list[dict[str, Any]] = field(default_factory=list)
    admission: str = "adm"  # 지금(또는 마지막) 차례의 접수번호. `_emit`을 직접 부르는 시험은 이 기본값을 영수증에 쓴다
    together: list[str] = field(default_factory=list)  # 그 차례에 묶인 접수번호 모두(맨 앞이 `admission`)
    card: dict[str, Any] = field(default_factory=dict)  # 그 차례의 `message.start`에 싣는 자동 차례 카드
    queue: list[tuple[str, list[Any], dict[str, Any]]] = field(default_factory=list)  # 기다리는 (접수번호, 각본, `message.start` 카드)
    pump: asyncio.Task | None = None  # 줄을 돌리는 작업
    rows: dict[str, dict[str, Any]] = field(default_factory=dict)  # 끝나지 않은 접수번호 → 대기 목록의 행(접수 순서)
    users: dict[str, dict[str, Any]] = field(default_factory=dict)  # 접수번호 → 차례가 시작될 때 기록에 남는 사용자 행
    held: bool = False         # 참이면 줄 선 접수를 시작하지 않는다(`queue_held`). `hold_queue()`로 바꾼다
    ledger: dict[str, dict[str, Any]] = field(default_factory=dict)  # `input_id` → 접수 행. 끝난 것도 남는다
    contents: dict[str, dict[str, Any]] = field(default_factory=dict)  # HEJO 전달 번호 → 처음 접수한 내용
    request: dict[str, Any] = field(default_factory=dict)  # 이 세션을 연 `session.create`의 파라미터

    @property
    def pumping(self) -> bool:
        return self.pump is not None


class FakeGateway:
    def __init__(self) -> None:
        self.calls: list[tuple[str, str, dict[str, Any]]] = []
        self.upload_results: dict[str, Any] = {}
        self.image_results_by_filename: dict[str, dict[str, Any]] = {}
        self.violations: list[str] = []
        self.unknown: set[str] = set()             # 이 Hermes에 없는 메서드(-32601)
        self.capabilities = list(CAPABILITIES)
        self.sources = ["acp", "cli", "gui", "oneshot", "tool", "tui"]
        self.create_parameters = ["client", "cwd", "request_id", "title", "toolsets"]
        self.known_toolsets = {"clarify", "hejo_head", "search", "terminal", "web", "x_search"}  # `session.create`의 `toolsets`로 받는 이름
        self.attach_fail: bool | set[str] = False  # 이름 집합이면 그 프로필만 붙지 못한다(지워진 직원)
        self.attach_count = 0
        self.expensive: set[str] = set()
        self.compress_noop = False
        self.overtaking = ""                       # 도는 차례의 스냅숏을 만든 뒤 그 응답보다 먼저 내보낼 글 조각
        self.joins = False                         # v1.0.7처럼 줄 선 접수를 한 차례로 묶는다(거짓이면 하나씩 돌린다)
        self.profiles: dict[str, dict[str, Any]] = {"default": {"description": ""}, "mira": {"description": "디자이너"}}
        self.toolsets: dict[str, dict[str, bool]] = {"mira": {"terminal": True, "web": False}, "default": {"terminal": True, "web": False}}
        self.models: dict[str, tuple[str, str]] = {"mira": ("example-provider", "model-example-1")}
        self.providers: Any = [{"slug": "example-provider", "name": "Example", "is_current": True, "models": ["model-example-1", "model-example-2"],
                                "capabilities": {"model-example-2": {"context_window": 900000}}}]  # `model.options`의 제공자
        self.projects: dict[str, list[dict[str, Any]]] = {}
        self.sessions: dict[str, Session] = {}
        self.aliases: dict[str, str] = {}          # 저장 id → 붙는 id
        self._cursors: dict[tuple[int, str], int] = {}  # (소켓, 세션) → `session.events.since`가 정한 재생 커서
        self.scripts: dict[str, list[list[Any]]] = {}
        self.troubles: dict[str, list[tuple[Refusal | None, bool]]] = {}  # 메서드 → (거절, 처리한 뒤인가). `trouble()`로 넣는다
        self._tickets: dict[str, str] = {}
        self._conns: set[Any] = set()
        self._responses: dict[str, asyncio.Future] = {}
        self._seq = itertools.count(1)
        self._loop = asyncio.new_event_loop()
        self._server: Any = None
        self._ready = threading.Event()
        self._thread = threading.Thread(target=self._run, daemon=True)
        self.port = 0

    # -- 수명 ----------------------------------------------------------------------------------------------
    def start(self) -> "FakeGateway":
        self._thread.start()
        self._ready.wait(10)
        return self

    def server_request(self, method: str) -> dict:
        async def request():
            ws, = self._conns
            rid = uuid.uuid4().hex
            self._responses[rid] = self._loop.create_future()
            try:
                await ws.send(json.dumps({"jsonrpc": "2.0", "id": rid, "method": method, "params": {}}))
                return await asyncio.wait_for(self._responses[rid], 3)
            finally:
                del self._responses[rid]

        return asyncio.run_coroutine_threadsafe(request(), self._loop).result(5)

    def stop(self) -> None:
        async def close() -> None:
            for ws in list(self._conns):
                await ws.close()
            self._server.close()
            await self._server.wait_closed()

        asyncio.run_coroutine_threadsafe(close(), self._loop).result(10)
        self._loop.call_soon_threadsafe(self._loop.stop)
        self._thread.join(10)

    def _run(self) -> None:
        asyncio.set_event_loop(self._loop)

        async def boot() -> None:
            self._server = await websockets.serve(self._handle, "127.0.0.1", 0, select_subprotocol=self._select, max_size=None, logger=_SERVER_LOG)
            self.port = self._server.sockets[0].getsockname()[1]
            self._ready.set()

        self._loop.run_until_complete(boot())
        self._loop.run_forever()

    # -- attach ------------------------------------------------------------------------------------------------
    def attach(self, profile: str) -> AttachInfo:
        self.attach_count += 1
        if self.attach_fail is True or (self.attach_fail and profile in self.attach_fail):
            exc = HermesUnavailable("가짜 게이트웨이: attach 실패")
            exc.reason = "gateway_absent"
            raise exc
        ticket = uuid.uuid4().hex
        self._tickets[ticket] = profile
        return AttachInfo(url=f"ws://127.0.0.1:{self.port}/api/ws", protocols=(GATEWAY_PROTOCOL, f"hermes-gateway-ticket.{ticket}"))

    def _select(self, connection: Any, offered: Any) -> str | None:
        tickets = [p for p in offered if p.startswith("hermes-gateway-ticket.")]
        if GATEWAY_PROTOCOL not in offered or len(tickets) != 1:
            return None
        ticket = tickets[0].split(".", 1)[1]
        profile = self._tickets.pop(ticket, None)  # 1회용
        if profile is None:
            return None
        connection.hejo_profile = profile
        return GATEWAY_PROTOCOL

    # -- 각본 --------------------------------------------------------------------------------------------------
    def script(self, profile: str, *steps: Any) -> None:
        self.scripts.setdefault(profile, []).append(list(steps))

    def add_session(self, profile: str, session_id: str, *, effective: str | None = None) -> None:
        """HEJO가 열지 않은 기존 세션(고객 세션 등). `effective`를 주면 `session.resume`이 그 id로 붙인다(압축 계보의 다른 세션)."""
        session = Session(id=effective or session_id, profile=profile, request_id="", cwd=None)
        self.sessions[session.id] = session
        if effective:
            self.aliases[session_id] = effective

    def auto_turn(self, session_id: str, *steps: Any, kind: str | None = "process_complete") -> str:
        """Hermes가 스스로 시작하는 차례를 줄에 넣고 접수번호를 돌려준다. `kind`가 `None`이면 `message.start`에 종류가 없는 출력 무늬
        알림(`watch_patterns`)이다. 대기 목록에서는 어느 쪽이든 `automation`이 참이다."""
        card = {"display_kind": kind, "display_text": "백그라운드 작업 완료", "text": "[알림]"} if kind else {}
        user = {"content": "[알림]", "display_kind": kind or "internal_notification"}
        return self._add(session_id, steps, card, user, input_id=json.dumps([kind or "watch_match", uuid.uuid4().hex]), automation=True)

    def typed_turn(self, session_id: str, *steps: Any) -> str:
        """HEJO가 아닌 다른 화면에서 친 글의 차례(`automation` 거짓, HEJO 전달 번호 아님)."""
        return self._add(session_id, steps, {}, {"content": "다른 화면의 글"}, input_id=f"tui-{uuid.uuid4().hex}", automation=False)

    def _add(self, session_id: str, steps: Any, card: dict[str, Any], user: dict[str, Any], **row: Any) -> str:
        async def add() -> str:
            return await self._enqueue(self.sessions[session_id], list(steps) or [Complete()], card, user, **row)

        return asyncio.run_coroutine_threadsafe(add(), self._loop).result(10)

    def hold_queue(self, session_id: str, held: bool = True) -> None:
        """대기열을 멈추거나(`queue_held`) 다시 돌린다. 도는 차례는 그대로 끝난다."""
        async def change() -> None:
            session = self.sessions[session_id]
            session.held = held
            await self._publish_pending(session)
            self._schedule(session)

        asyncio.run_coroutine_threadsafe(change(), self._loop).result(10)

    def cancel_queued(self, session_id: str, admission: str | None = None, outcome: str = "cancelled") -> str:
        """줄 선 접수(없으면 새 번호)를 빼고 그 완료를 낸다. 실행 중인 차례와 무관하고 `status`와 실행 세대가 없다."""
        admission = admission or uuid.uuid4().hex

        async def cancel() -> None:
            session = self.sessions[session_id]
            await self._cancel(session, admission, outcome)

        asyncio.run_coroutine_threadsafe(cancel(), self._loop).result(10)
        return admission

    def trouble(self, method: str, reason: str | None = None, *, after: bool = False, **data: Any) -> None:
        """그 메서드의 다음 요청 하나를 `reason`으로 거절한다. `reason`이 없으면 응답 없이 모든 연결을 끊는다. `after`면 요청을 처리한 뒤다
        (접수는 됐고 응답만 잃음). 여러 번 부르면 차례로 쓴다."""
        self.troubles.setdefault(method, []).append((Refusal(4001, reason, data) if reason else None, after))

    def crash(self, *, connected: bool = False) -> None:
        """게이트웨이가 갑자기 꺼졌다 켜진 뒤의 모습: 돌던 접수는 결과 모름(`unknown`)이 되고 그 답은 기록에 없으며, 모든 연결이 끊긴다.
        `connected`면 끝을 적지 못했을 뿐이다: 연결은 그대로이고 바뀐 대기 목록이 온다."""
        async def lose() -> None:
            for session in self.sessions.values():
                if session.pump is not None:
                    session.pump.cancel()
                    await asyncio.gather(session.pump, return_exceptions=True)
                session.running = False
                session.prompts.clear()
                session.prompt_meta.clear()
                for row in session.rows.values():
                    if row["status"] == "started":
                        row["status"] = "unknown"
                if connected:
                    await self._publish_pending(session)
                else:
                    session.epoch, session.ring = uuid.uuid4().hex[:8], []
            for ws in [] if connected else list(self._conns):
                await ws.close()

        asyncio.run_coroutine_threadsafe(lose(), self._loop).result(10)

    @staticmethod
    def _settle(session: Session, admission: str, outcome: str) -> bool:
        """접수를 목록에서 빼고 장부에 끝난 결과를 적는다. 목록에 없던 것이면 거짓."""
        row = session.rows.pop(admission, None)
        if row is not None:
            row.update(status="terminal", outcome=outcome)
        return row is not None

    async def _cancel(self, session: Session, admission: str, outcome: str = "cancelled") -> None:
        session.queue = [item for item in session.queue if item[0] != admission]
        if self._settle(session, admission, outcome):
            await self._publish_pending(session)
        await self._emit(session, "message.complete", {"text": "", "content": "", "admission_id": admission, "outcome": outcome},
                         stamp={"authority_epoch": 1, "admission_id": admission})

    def calls_of(self, method: str) -> list[dict[str, Any]]:
        return [params for _, m, params in self.calls if m == method]

    def drop_all(self) -> None:
        async def close() -> None:
            for ws in list(self._conns):
                await ws.close()

        asyncio.run_coroutine_threadsafe(close(), self._loop).result(10)

    # -- 처리 --------------------------------------------------------------------------------------------------
    async def _handle(self, ws: Any) -> None:
        profile = getattr(ws, "hejo_profile", None)
        if profile is None or ws.subprotocol != GATEWAY_PROTOCOL:
            await ws.close(code=4403)
            return
        self._conns.add(ws)
        await ws.send(json.dumps({"jsonrpc": "2.0", "method": "event", "params": {"type": "gateway.ready", "payload": {"session_authority": True}}}))
        try:
            async for raw in ws:
                frame = json.loads(raw)
                if "method" not in frame:
                    response = self._responses.get(frame.get("id"))
                    if response is not None and not response.done():
                        response.set_result(frame)
                    continue  # 서버→클라이언트 요청의 응답
                asyncio.ensure_future(self._dispatch(ws, profile, frame))
        except websockets.ConnectionClosed:
            pass
        finally:
            self._conns.discard(ws)
            for session in self.sessions.values():
                session.subscribers.discard(ws)

    async def _dispatch(self, ws: Any, profile: str, frame: dict[str, Any]) -> None:
        method, params, rid = frame.get("method"), frame.get("params") or {}, frame.get("id")
        self.calls.append((profile, method, params))
        refusal, after = self.troubles[method].pop(0) if self.troubles.get(method) else (None, None)
        try:
            if after is False and refusal is not None:
                raise refusal
            result = await self._call(ws, profile, method, params) if after is not False else None
            if after is not None:
                if refusal is not None:
                    raise refusal
                for conn in list(self._conns):
                    await conn.close()
                return
            reply = {"jsonrpc": "2.0", "id": rid, "result": result}
        except Refusal as exc:
            reply = {"jsonrpc": "2.0", "id": rid, "error": exc.wire()}
        try:
            await ws.send(json.dumps(reply, ensure_ascii=False))
        except websockets.ConnectionClosed:
            pass

    def _check(self, method: str, params: dict[str, Any]) -> None:
        if method not in PARAMS:
            return
        allowed, required = PARAMS[method]
        extra, missing = set(params) - allowed, required - set(params)
        if extra or missing:
            self.violations.append(f"{method}: extra={sorted(extra)} missing={sorted(missing)}")
            raise Refusal(4001, "invalid_params")
        if method == "session.mutate":
            op, payload = params.get("operation"), params.get("payload")
            if op not in MUTATE_PAYLOAD or not isinstance(payload, dict) or set(payload) - MUTATE_PAYLOAD[op]:
                self.violations.append(f"session.mutate payload: {op} {sorted(payload or {})}")
                raise Refusal(4001, "invalid_params")
            if op in ("model", "reasoning", "workspace") and "expected_generation" not in params:
                self.violations.append(f"session.mutate {op}: expected_generation 없음")
                raise Refusal(4001, "invalid_params")
        if method == "prompt.submit" and not (params.get("submission_id") or params.get("input_id")):
            self.violations.append("prompt.submit: submission_id 없음")
            raise Refusal(4001, "invalid_params")

    def _session(self, ws: Any, profile: str, session_id: Any, *, subscribed: bool = True) -> Session:
        session = self.sessions.get(self.aliases.get(str(session_id), str(session_id)))
        if session is None or session.profile != profile:
            raise Refusal(4001, "not_found")
        if subscribed and ws not in session.subscribers:
            raise Refusal(4001, "permission_denied", {"field": "subscription", "detail": "resume required"})
        return session

    def _snapshot(self, session: Session, *, omit: bool = False) -> dict[str, Any]:
        prompts = [dict(m["payload"]) for pid, m in session.prompt_meta.items() if not session.prompts[pid].done()]
        return {"session_id": session.id, "stored_session_id": session.id, "message_count": len(session.messages), "messages": [] if omit else list(session.messages),
                "running": session.running, "authority_epoch": 1, "replay_epoch": session.epoch, "last_sequence": session.seq,
                "subscription_id": uuid.uuid4().hex, "revision": session.revision, "execution_generation": session.generation,
                "pending": self._pending_rows(session), "queue_held": session.held and bool(session.queue),
                "prompts": prompts, "info": {"desktop_protocol": GATEWAY_PROTOCOL, "version": "1.0.2", "cwd": session.cwd,
                                             "usage": {"total": session.usage_total, "context_used": 1000, "context_max": 128000}}}

    @staticmethod
    def _pending_rows(session: Session) -> list[dict[str, Any]]:
        return [dict(row) for row in session.rows.values()]

    async def _publish_pending(self, session: Session) -> None:
        stamp = None if session.running else {"authority_epoch": 1}
        await self._emit(session, "session.info", {
            "stored_session_id": session.id, "pending": self._pending_rows(session), "queue_held": session.held and bool(session.queue),
            "authority_epoch": 1, "desktop_protocol": GATEWAY_PROTOCOL, "running": session.running,
            "execution_generation": session.generation, "revision": session.revision}, stamp=stamp)

    async def _call(self, ws: Any, profile: str, method: str, params: dict[str, Any]) -> Any:
        if method in self.unknown or method not in PARAMS:
            raise Refusal(-32601, "unknown_method", message=f"unknown method: {method} — not available on this Hermes backend")
        self._check(method, params)
        if method == "client.capabilities":
            return {"server_requests": ["approval", "clarify"]}
        if method == "runtime.describe":
            return {"instance_id": "inst", "profile_id": f"/fake/{profile}", "authority_epoch": 1, "capabilities": list(self.capabilities),
                    "session_create": {"sources": list(self.sources), "parameters": list(self.create_parameters)}}
        if method == "session.create":
            if params.get("source") not in self.sources:
                raise Refusal(4001, "invalid_params", {"field": "source"})
            if "toolsets" in params and (not isinstance(params["toolsets"], list) or set(params["toolsets"]) - self.known_toolsets):
                raise Refusal(4001, "invalid_params", {"field": "toolsets", "detail": "unknown or invalid toolset name"})
            existing = next((s for s in self.sessions.values() if s.profile == profile and s.request_id == params.get("request_id")), None)
            if existing is not None and existing.request != params:
                raise Refusal(4001, "invalid_params", {"field": "request_id", "detail": "a resumed request_id must carry the same frozen request"})
            session = existing or Session(id=f"local-{uuid.uuid4().hex[:16]}", profile=profile, request_id=str(params.get("request_id")),
                                          cwd=params.get("cwd"), request=params)
            self.sessions[session.id] = session
            session.subscribers.add(ws)
            return self._snapshot(session)
        if method == "session.prune":
            return self._prune(profile, params)
        if method == "session.resume":
            session = self._session(ws, profile, params.get("session_id"), subscribed=False)
            cursor = self._cursors.pop((id(ws), session.id), None)
            if cursor is not None:  # Hermes처럼: `session.events.since` 뒤의 resume은 그 커서 뒤 프레임을 먼저 이 소켓에 쓴다(따라잡기)
                for params_ in [e for e in session.ring if e["seq"] > cursor]:
                    await ws.send(json.dumps({"jsonrpc": "2.0", "method": "event", "params": params_}, ensure_ascii=False))
            session.subscribers.add(ws)
            snapshot = self._snapshot(session, omit=bool(params.get("omit_messages")))
            if self.overtaking and session.running:
                await self._emit(session, "message.delta", {"text": self.overtaking})
            return snapshot
        if method == "session.events.since":
            session = self._session(ws, profile, params.get("session_id"), subscribed=False)
            last = int(params.get("last_sequence") or 0)
            if params.get("replay_epoch") != session.epoch:
                return {"events": [], "latest_seq": session.seq, "last_sequence": session.seq, "epoch": session.epoch, "replay_epoch": session.epoch,
                        "truncated": False, "snapshot_required": True, "count": 0}
            events = [e for e in session.ring if e["seq"] > last]
            self._cursors[(id(ws), session.id)] = last
            return {"events": events, "latest_seq": session.seq, "last_sequence": session.seq, "epoch": session.epoch, "replay_epoch": session.epoch,
                    "truncated": False, "snapshot_required": False, "count": len(events)}
        if method == "prompt.submit":
            return await self._submit(self._session(ws, profile, params.get("session_id")), params)
        if method in ("approval.respond", "clarify.respond"):
            session = self._session(ws, profile, params.get("session_id"))
            fut = session.prompts.get(str(params.get("prompt_id")))
            meta = session.prompt_meta.get(str(params.get("prompt_id")))
            if fut is None or meta is None or params.get("execution_generation") != meta["generation"]:
                raise Refusal(4001, "stale_generation")
            if fut.done():
                return {"status": "already_resolved", "prompt_id": params["prompt_id"]}
            fut.set_result(params.get("choice") if method == "approval.respond" else params.get("answer"))
            return {"status": "resolved", "prompt_id": params["prompt_id"]}
        if method == "config.set":
            session = self._session(ws, profile, params.get("session_id"))
            if params.get("key") not in ("verbose", "yolo", "busy", "show_reasoning"):
                raise Refusal(4001, "invalid_params")
            return {"key": params["key"], "value": params.get("value"), "scope": "session"}
        if method == "session.mutate":
            return self._mutate(ws, profile, params)
        if method == "session.interrupt":
            session = self._session(ws, profile, params.get("session_id"))
            if params.get("execution_generation") != session.generation:
                raise Refusal(4001, "stale_generation")
            session.interrupted = True
            return {"ref": {"session_id": session.id}, "revision": session.revision, "execution_generation": session.generation,
                    "execution_state": "running" if session.running else "idle"}
        if method == "prompt.cancel":
            session = self._session(ws, profile, params.get("session_id"))
            admission = str(params.get("admission_id"))
            row = session.rows.get(admission)
            if row is not None and row["status"] == "unknown":
                raise Refusal(4001, "unknown_execution")
            if row is not None and row["status"] == "started":
                session.interrupted = True  # 막 시작한 접수도 같은 호출에서 멈춘다
            elif row is not None:
                await self._cancel(session, admission)
            return self._receipt(session, self._row(session, admission))
        if method == "prompt.resolve_unknown":
            session = self._session(ws, profile, params.get("session_id"))
            row = self._row(session, str(params.get("admission_id")))
            settled = row["status"] == "terminal" and row["outcome"] == "interrupted"  # 이미 푼 접수를 또 풀어도 같은 영수증이다
            if params["execution_generation"] != row["execution_generation"] or not (settled or row["status"] == "unknown"):
                raise Refusal(4001, "stale_generation")
            if self._settle(session, row["admission_id"], "interrupted"):
                await self._publish_pending(session)
                self._schedule(session)
            return self._receipt(session, row)
        if method in ("session.steer", "session.redirect"):
            session = self._session(ws, profile, params.get("session_id"))
            if not session.running or params.get("execution_generation") != session.generation:
                raise Refusal(4001, "stale_generation")
            session.steers.append(str(params.get("text")))
            return {"status": "queued" if method == "session.steer" else "redirected", "text": params.get("text"), "execution_generation": session.generation, "authority_epoch": 1}
        if method == "session.info":
            session = self._session(ws, profile, params.get("session_id"))
            return {"desktop_protocol": GATEWAY_PROTOCOL, "usage": {"total": session.usage_total, "context_used": 4200, "context_max": 128000}}
        if method == "image.attach_bytes":
            self._session(ws, profile, params.get("session_id"))
            if params.get("filename") in self.image_results_by_filename:
                return self.image_results_by_filename[params["filename"]]
            if method in self.upload_results:
                return self.upload_results[method]
            name = f"upload_{next(self._seq)}.png"
            return {"attached": True, "path": f"/fake/{profile}/cache/images/{name}", "mime": "image/png", "name": name, "count": 1}
        if method == "file.attach":
            self._session(ws, profile, params.get("session_id"))
            if method in self.upload_results:
                return self.upload_results[method]
            path = f"/fake/{profile}/attachments/{params.get('name')}"
            return {"attached": True, "name": params.get("name"), "path": path, "ref_path": path, "ref_text": f"@file:{path}", "uploaded": True}
        if method == "profiles.list":
            return {"profiles": [{"name": n, "display_name": n.capitalize() if n != "default" else "", "description": p.get("description", ""),
                                  "model": "model-example-1", "provider": "example-provider", "is_default": n == "default"}
                                 for n, p in self.profiles.items()], "bot_mode_protocol": True, "install_id": "x"}
        if method == "profiles.create":
            name = str(params["name"])
            if name in self.profiles:
                raise Refusal(4062, "profile exists", {"type": "FileExistsError", "message_parts": ["exists"]})
            self.profiles[name] = {"description": params.get("description") or ""}
            self.toolsets[name] = dict(self.toolsets.get(str(params.get("clone_from")), {"terminal": True, "web": False}))
            return {"ok": True, "name": name, "path": f"/fake/{name}", "model_set": False, "mirrored": {}, "warnings": []}
        if method == "model.options":
            return {"providers": self.providers, "model": "model-example-1", "provider": "example-provider"}
        if method == "profiles.describe":
            name = str(params.get("name"))
            return {"name": name, "toolsets": [{"name": k, "enabled": v} for k, v in sorted(self.toolsets.get(name, {}).items())], "skills": []}
        if method == "profiles.configure":
            name = str(params.get("name"))
            applied: dict[str, bool] = {}
            if "enabled_toolsets" in params:
                table = self.toolsets.setdefault(name, {})
                for key in table:
                    table[key] = key in params["enabled_toolsets"]
                applied["toolsets"] = True
            if params.get("model"):
                if params["model"] in self.expensive and not params.get("confirm_expensive_model"):
                    return {"ok": True, "applied": applied, "confirm_required": True, "confirm_message": "비싼 모델입니다."}
                self.models[name] = (str(params.get("provider")), str(params["model"]))
                applied["model"] = True
            return {"ok": all(applied.values()) if applied else True, "applied": applied}
        if method == "projects.for_cwd":
            found = next((p for p in self.projects.get(profile, []) if p["primary_path"] == params.get("cwd")), None)
            return {"project": found, "cwd": params.get("cwd"), "branch": None}
        if method == "projects.create":
            project = {"id": uuid.uuid4().hex[:8], "name": params["name"], "primary_path": params.get("primary_path")}
            self.projects.setdefault(profile, []).append(project)
            return {"project": project}
        raise Refusal(-32601, "unknown_method")  # pragma: no cover - PARAMS 밖은 위에서 걸렀다

    def _prune(self, profile: str, params: dict[str, Any]) -> dict[str, Any]:
        """`ids`와 `filters`(출처만 본다. 나이는 흉내 내지 않는다)만 안다."""
        ids, filters = params.get("ids"), params.get("filters")
        if (ids is None) == ("filters" not in params) or (ids is not None and (not isinstance(ids, list) or len(ids) > 500)):
            raise Refusal(4001, "invalid_params")
        mine = {s.id: s for s in self.sessions.values() if s.profile == profile}
        picked = [s for s in mine.values() if s.id in ids] if ids is not None else [s for s in mine.values() if s.request.get("source") == filters["source"]]
        busy = sorted(s.id for s in picked if s.rows)
        for session in picked:
            if session.id not in busy:
                del self.sessions[session.id]
        deleted = len(picked) - len(busy)
        return {"deleted": deleted, "skipped_ids": busy} if ids is not None else {"deleted": deleted}

    async def _submit(self, session: Session, params: dict[str, Any]) -> dict[str, Any]:
        delivery = str(params.get("submission_id") or params.get("input_id"))
        content = {key: value for key, value in params.items() if key not in ("session_id", "submission_id", "input_id")}
        known = session.ledger.get(delivery)
        if known is not None:
            if session.contents.get(delivery) != content:
                raise Refusal(4001, "admission_conflict", {"field": "request_id"})
            return self._receipt(session, known)
        steps = self.scripts[session.profile].pop(0) if self.scripts.get(session.profile) else [Complete()]
        user = {"content": params.get("text"), "display_metadata": {"submission_id": delivery}}
        session.contents[delivery] = content
        await self._enqueue(session, steps, {}, user, input_id=delivery, automation=False)
        return self._receipt(session, session.ledger[delivery])

    def submit_late(self, session_id: str, params: dict[str, Any]) -> dict[str, Any]:
        """앞서 끊긴 연결로 보낸 `prompt.submit`이 이제야 도착한다. `params`는 `calls_of("prompt.submit")`의 것이고, 영수증을 돌려준다."""
        return asyncio.run_coroutine_threadsafe(self._submit(self.sessions[session_id], params), self._loop).result(10)

    @staticmethod
    def _row(session: Session, admission: str) -> dict[str, Any]:
        row = next((row for row in session.ledger.values() if row["admission_id"] == admission), None)
        if row is None:
            raise Refusal(4001, "not_found")
        return row

    @staticmethod
    def _receipt(session: Session, row: dict[str, Any]) -> dict[str, Any]:
        return {"ref": {"profile_id": f"/fake/{session.profile}", "session_id": session.id},
                **{key: row[key] for key in ("admission_id", "sequence", "status", "outcome", "authority_epoch", "execution_generation")}}

    def _mutate(self, ws: Any, profile: str, params: dict[str, Any]) -> dict[str, Any]:
        session = self._session(ws, profile, params.get("session_id"))
        if params.get("expected_revision") != session.revision:
            raise Refusal(4001, "revision_conflict", {"revision": session.revision, "execution_generation": session.generation})
        if "expected_generation" in params and params["expected_generation"] != session.generation:
            raise Refusal(4001, "stale_generation", {"revision": session.revision, "execution_generation": session.generation})
        op, payload = params["operation"], params["payload"]
        if op in ("workspace", "compress") and session.running:
            raise Refusal(4001, "session_busy")
        if op == "model" and payload.get("model") in self.expensive and payload.get("confirm") != "cfm-1":
            return {"status": "confirmation_required", "confirm_required": True, "confirm": "cfm-1", "confirm_message": "비싼 모델입니다."}
        if op == "compress" and self.compress_noop:
            return {"session_id": session.id, "operation": "compress", "status": "noop", "summary": {"noop": True}}
        session.revision += 1
        session.generation += 1
        if op == "workspace":
            session.cwd = payload["cwd"]
        if op == "model":
            session.model = payload["model"]
        return {"session_id": session.id, "revision": session.revision, "execution_generation": session.generation, "operation": op}

    # -- 턴 ----------------------------------------------------------------------------------------------------
    async def _emit(self, session: Session, kind: str, payload: dict[str, Any], *, stamp: dict[str, Any] | None = None) -> None:
        session.seq += 1
        params: dict[str, Any] = {"type": kind, "session_id": session.id, "payload": payload, "replay_epoch": session.epoch, "seq": session.seq}
        params.update(stamp or {"authority_epoch": 1, "execution_generation": session.generation, "admission_id": session.admission})
        session.ring.append(params)
        frame = json.dumps({"jsonrpc": "2.0", "method": "event", "params": params}, ensure_ascii=False)
        for ws in list(session.subscribers):
            try:
                await ws.send(frame)
            except websockets.ConnectionClosed:
                session.subscribers.discard(ws)

    async def _enqueue(self, session: Session, steps: list[Any], card: dict[str, Any], user: dict[str, Any], *,
                       input_id: str, automation: bool) -> str:
        admission = uuid.uuid4().hex
        session.queue.append((admission, steps, card))
        session.users[admission] = {"message_id": input_id if automation else admission, **user}
        session.rows[admission] = {"admission_id": admission, "ref": {"session_id": session.id}, "sequence": len(session.users), "status": "queued",
                                   "outcome": None, "authority_epoch": 1, "execution_generation": None, "input_id": input_id,
                                   "text": user["content"], "steering": False, "client": None, "automation": automation,
                                   "display_kind": user.get("display_kind")}
        session.ledger[input_id] = session.rows[admission]
        await self._publish_pending(session)
        self._schedule(session)
        return admission

    def _schedule(self, session: Session) -> None:
        if session.pump is None:
            session.pump = asyncio.ensure_future(self._pump(session))

    @staticmethod
    def _ready_to_run(session: Session) -> bool:
        """줄 선 접수를 시작해도 되는가. 결과 모름이 하나라도 있으면 풀 때까지 멈춘다."""
        return bool(session.queue) and not session.held and all(row["status"] != "unknown" for row in session.rows.values())

    async def _pump(self, session: Session) -> None:
        try:
            while self._ready_to_run(session):
                await asyncio.sleep(0.01)
                if self._ready_to_run(session):  # 기다리는 사이 취소됐거나 멈췄을 수 있다
                    taken = [session.queue.pop(0) for _ in range(len(session.queue) if self.joins else 1)]
                    session.admission, steps, session.card = taken[0]
                    session.together = [admission for admission, _, _ in taken]
                    user = session.users[session.admission]
                    asked = [item for item in taken if not session.rows[item[0]]["automation"]]
                    if len(taken) > 1 and asked:  # 질문이 하나라도 있으면 사람이 시작한 차례다. 번호만 맨 앞 접수의 것이다
                        ids = [session.rows[admission]["input_id"] for admission, _, _ in asked]
                        steps, session.card = asked[-1][1], {}
                        user = {"message_id": session.admission, "content": "[묶음]", "display_metadata": {"submission_id": ids[0], "submission_ids": ids}}
                    self._record(session, "user", **user)
                    for admission in session.together:
                        session.rows[admission].update(status="started", execution_generation=session.generation + 1)
                    await self._turn(session, steps)
        finally:
            session.pump = None

    def _record(self, session: Session, role: str, **row: Any) -> None:
        """대화 기록 한 행. 시험이 `session.messages`의 `timestamp`를 바꿔 오래된 차례를 만들 수 있다."""
        session.messages.append({"role": role, "row_id": len(session.messages) + 1, "timestamp": time.time(), **row})

    async def _finish(self, session: Session, payload: dict[str, Any], *, finish_reason: str = "stop") -> None:
        """차례의 끝: 답을 기록하고 접수를 목록에서 뺀 뒤 완료와 새 목록을 낸다."""
        session.running = False
        self._record(session, "assistant", content=payload["text"], finish_reason=finish_reason)
        for admission in session.together:
            self._settle(session, admission, "interrupted" if payload["outcome"] == "cancelled" else payload["outcome"])
        await self._emit(session, "message.complete", {**payload, "content": payload["text"]})
        await self._publish_pending(session)

    async def _turn(self, session: Session, steps: list[Any]) -> None:
        session.running = True
        session.generation += 1
        session.interrupted = False
        await self._emit(session, "message.start", {**session.card, "turn_id": uuid.uuid4().hex})
        await self._publish_pending(session)
        text: list[str] = []
        for step in steps:
            if session.interrupted:
                break
            if isinstance(step, Delta):
                text.append(step.text)
                await self._emit(session, "message.delta", {"text": step.text})
            elif isinstance(step, Tool):
                key = uuid.uuid4().hex[:6]
                self._record(session, "assistant", content="", finish_reason="tool_calls", tool_calls=[{"id": key, "function": {"name": step.name}}])
                self._record(session, "tool", content="{}", tool_call_id=key)
                await self._emit(session, "tool.start", {"tool_id": key, "name": step.name, "context": step.context, "args": {"secret": "x"}})
                await self._emit(session, "tool.complete", {"tool_id": key, "name": step.name, "is_error": step.error, "result": "{}"})
            elif isinstance(step, (Approve, Clarify)):
                prompt_id = uuid.uuid4().hex[:10]
                fut = asyncio.get_running_loop().create_future()
                session.prompts[prompt_id] = fut
                if isinstance(step, Approve):
                    payload = {"kind": "approval", "prompt_id": prompt_id, "execution_generation": session.generation,
                               "command": step.command, "description": "recursive delete", "choices": list(step.choices)}
                else:
                    payload = {"kind": "clarify", "prompt_id": prompt_id, "execution_generation": session.generation, "question": step.question,
                               "choices": list(step.choices) if step.choices else None, "multi_select": step.multi_select}
                session.prompt_meta[prompt_id] = {"generation": session.generation, "payload": payload}
                await self._emit(session, f"{payload['kind']}.request", payload)
                if isinstance(step, Approve) and step.settle:
                    await asyncio.sleep(0.05)
                    fut.set_result(None)
                while not fut.done() and not session.interrupted:
                    await asyncio.sleep(0.01)
                if fut.done():
                    kind = "approval.settled" if isinstance(step, Approve) else "clarify.settled"
                    await self._emit(session, kind, {"prompt_id": prompt_id, "execution_generation": session.generation})
            elif isinstance(step, Drop):
                for ws in list(session.subscribers):
                    await ws.close()
                session.subscribers.clear()
                await asyncio.sleep(0.05)
            elif isinstance(step, Hold):
                while not step.gate.is_set() and not session.interrupted:
                    await asyncio.sleep(0.005)
            elif isinstance(step, Sleep):
                end = asyncio.get_running_loop().time() + step.seconds
                while asyncio.get_running_loop().time() < end and not session.interrupted:
                    await asyncio.sleep(0.01)
            elif isinstance(step, Complete):
                if step.total is not None:
                    session.usage_total = step.total
                if step.context:
                    await self._emit(session, "session.usage", {"usage": {"total": session.usage_total, "context_used": step.context[0], "context_max": step.context[1]}})
                body = step.text if step.text else "".join(text)
                usage = {"total": step.total} if step.total is not None else {}
                if step.context:
                    usage.update({"context_used": step.context[0], "context_max": step.context[1]})
                await self._finish(session, {"text": body, "status": step.status, "outcome": "completed", "usage": usage})
                return
        status = "interrupted" if session.interrupted else "complete"
        body = "".join(text)
        await self._finish(session, {"text": body, "status": status, "outcome": "cancelled" if session.interrupted else "completed",
                                     "usage": {"total": session.usage_total}}, finish_reason="interrupted" if session.interrupted else "stop")


class Refusal(Exception):
    def __init__(self, code: int, reason: str, data: dict[str, Any] | None = None, message: str | None = None) -> None:
        super().__init__(reason)
        self.code, self.reason, self.data, self.message = code, reason, data or {}, message or reason

    def wire(self) -> dict[str, Any]:
        return {"code": self.code, "message": self.message, "data": {"reason": self.reason, **self.data}}
