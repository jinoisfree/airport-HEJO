"""시험용 가짜 Hermes(`HermesRunner`·`HermesAdmin` 둘 다 구현, 계약 13절 U3의 대역).

- 프로필·툴셋·스킬·모델 목록과 세션 생성 결과는 `docs/api-examples/hermes/`의 예시에서 읽는다.
- 턴의 허락·질문·취소·완료·조각은 같은 폴더의 `ws-push-*` 프레임을 고쳐 만들고 **실제 어댑터가 쓰는 변환**
  (`hejo_app.gateway_frames.FrameTranslator`)을 거쳐 `TurnEvent`가 된다. 그래서 예시 프레임과 변환이 함께 시험된다.
- 두 전달의 스트림은 `Gate`로 엇갈린 순서로 흘릴 수 있다. 허락·질문 단계는 `respond_*`가 불릴 때까지 멈춘다.
- 전달 번호마다 접수를 기억한다. 엔진이 꺼져도(듣던 작업이 취소돼도) 차례는 남아 있고, 같은 번호로 다시 부르면 새로 실행하지 않고 이어
  듣거나 끝난 답을 준다. 새 실행만 `calls_of("run_turn")`에, 이어 듣기는 `calls_of("resume_turn")`에 적는다.
- 동기 메서드는 `asyncio.to_thread`에서 불리므로 스레드 안전하게 쓴다.
"""

from __future__ import annotations

import asyncio
import copy
import hashlib
import itertools
import json
import threading
from dataclasses import dataclass, field, replace
from pathlib import Path
from types import SimpleNamespace
from typing import Any, AsyncIterator, Callable, Sequence

from hejo_app import secret
from hejo_app.adapter import GatewayRunner
from hejo_app.gateway_frames import FrameTranslator
from hejo_app.runner import (
    AgentConfigSnapshot,
    AppliedItem,
    AppliedSettings,
    AutoTurn,
    HermesConfirmationRequired,
    HermesError,
    HermesProfile,
    HermesProfileExists,
    HermesUnavailable,
    HermesUnsupported,
    ModelOption,
    ModelRef,
    NotSubmitted,
    OpenedSession,
    RunnerAttachment,
    RunnerSettings,
    SessionRef,
    Skill,
    Toolset,
    TurnEvent,
    TurnRequest,
    read_question_timeout,
    voice_config_values,
)

EXAMPLES = Path(__file__).resolve().parents[2] / "docs" / "api-examples"


def example(name: str) -> dict[str, Any]:
    return json.loads((EXAMPLES / name).read_text(encoding="utf-8"))


def model_provider(slug: str, **fields: Any) -> dict[str, Any]:
    """계약 예시의 인증된 제공자와 현재 사용량 창을 바탕으로 model.options 응답을 만든다."""
    provider = example("hermes/ws-model-options.json")["response"]["result"]["providers"][0]
    return {**provider, "slug": slug, "is_current": False, **fields}


# -- 턴 스크립트 단계 ---------------------------------------------------------------------------------------------
class Gate:
    """열릴 때까지 한 전달의 스트림을 멈춰 두는 문(두 전달의 도착 순서를 시험이 정한다). 이벤트 루프 안에서 만든다."""

    def __init__(self) -> None:
        self._event = asyncio.Event()

    def open(self) -> None:
        self._event.set()

    async def wait(self) -> None:
        await self._event.wait()


@dataclass
class Delta:
    text: str


@dataclass
class Wait:
    gate: Gate


@dataclass
class Approval:
    request_id: str = "req_1"
    tool_name: str | None = "terminal"
    command: str = "rm -rf ./build"
    description: str = "빌드 폴더를 지우는 명령"
    pattern_key: str | None = "terminal:rm"
    offers: tuple[str, ...] = ("once", "session", "always", "deny")
    cancel_reason: str | None = None  # 주면 응답을 기다리지 않고 Hermes가 그 이유로 요청을 닫는다(시간 초과 등)


@dataclass
class Question:
    request_id: str = "srv_q1"
    questions: list[dict[str, Any]] = field(default_factory=lambda: [
        {"qid": "q1", "question": "지출 분류를 어떤 단위로 나눌까요?", "choices": ["월별", "카테고리별"], "multi_select": False}
    ])
    cancel_reason: str | None = None


@dataclass
class Cancel:
    request_id: str
    reason: str = "timeout"


@dataclass
class Usage:
    used: int
    limit: int | None = 200000


@dataclass
class Complete:
    text: str | None = None
    status: str = "complete"
    error: str | None = None
    used: int | None = None
    limit: int | None = 200000
    tokens: int | None = None  # 완료 이벤트의 `tokens`(어댑터가 계산한 이 턴의 토큰, 계약 2절 '턴 토큰 측정')


@dataclass
class Raise:
    exc: BaseException


@dataclass
class Interim:
    text: str
    already_streamed: bool
    segment: int = 0


@dataclass
class ToolStart:
    """`tool.start` 프레임. `args`는 실제 Hermes처럼 같이 오지만 플러그인은 읽지 않는다(시험이 값이 새지 않는지 본다)."""

    tool_id: str
    name: str
    context: str | None = None
    args: dict[str, Any] | None = None


@dataclass
class ToolEnd:
    tool_id: str
    name: str
    error: str | None = None  # 주면 결과가 오류(`failed`)
    args: dict[str, Any] | None = None


@dataclass
class ToolGenerating:
    name: str


@dataclass
class Think:
    """`thinking.delta`(기본) 또는 `reasoning.available` 프레임. 내용은 플러그인이 저장하지 않는다."""

    text: str = "생각 내용 비밀"
    kind: str = "thinking.delta"


@dataclass
class Turn:
    """접수한 차례 하나. `ahead`는 듣는 쪽이 사라져도 이어지는 다음 이벤트, `asked`는 아직 답하지 않은 허락·질문, `last`는 끝난 답이다."""

    events: AsyncIterator[TurnEvent]
    ahead: asyncio.Future | None = None
    asked: dict[str, TurnEvent] = field(default_factory=dict)
    last: TurnEvent | None = None


def deep_merge(base: dict[str, Any], patch: dict[str, Any]) -> dict[str, Any]:
    """Hermes `PUT /api/config`가 디스크 설정에 하는 것과 같은 깊은 합치기(양쪽에 있는 객체는 재귀, 그 밖은 덮어쓰기)."""
    out = copy.deepcopy(base)
    for key, value in patch.items():
        if isinstance(value, dict) and isinstance(out.get(key), dict):
            out[key] = deep_merge(out[key], value)
        else:
            out[key] = copy.deepcopy(value)
    return out


class FakeHermes:
    """`HermesRunner` + `HermesAdmin` 대역."""

    def __init__(self) -> None:
        self._lock = threading.Lock()
        self.calls: list[tuple[str, dict[str, Any]]] = []
        self.unavailable = False  # True면 모든 호출이 HermesUnavailable
        self.open_error: BaseException | None = None
        self.delete_error: BaseException | None = None  # 시크릿 세션을 지우거나 자취를 정리할 때 올릴 예외
        self.undeletable: set[str] = set()  # 아직 지울 수 없는 세션 id(답 도중 죽은 접수가 남은 것 등)
        self.active_turns = 0  # 지금 스트리밍 중인 턴 수(동시성 시험용)
        self.max_active_turns = 0
        self.active_by_session: dict[str, int] = {}
        self.max_active_by_session: dict[str, int] = {}
        self.apply_overrides: dict[str, AppliedItem] = {}
        self.steer_error: BaseException | None = None
        self.interrupt_error: BaseException | None = None
        # 중단 경합 순서 강제(REQ-HV11-11): `hold_interrupted`가 있으면 중단된 턴이 그 문이 열릴 때까지 `interrupted` 완료를 내지 않는다
        # (중단 응답 먼저). `interrupt_waits_for_turn_end`면 `interrupt`가 그 턴의 스트림이 끝나 닫힐 때까지 돌아오지 않는다(완료 이벤트 먼저).
        self.hold_interrupted: Gate | None = None
        self.interrupt_waits_for_turn_end = False
        self._turn_end: dict[str, threading.Event] = {}
        self.compress_error: BaseException | None = None
        self.set_cwd_error: BaseException | None = None
        self.register_error: BaseException | None = None
        self.compress_result: dict[str, int | None] | None = {"used": 3000, "limit": 200000}  # None이면 압축 안 함
        # 7단계(설정 창): 프로필별 디스크 설정(PUT /api/config가 깊게 합치는 대상), 기본 모델 지정, 확인이 필요한 모델
        self.profile_config: dict[str, dict[str, Any]] = {}
        self.main_models: dict[str, ModelRef] = {}
        self.expensive_models: dict[tuple[str, str], str] = {}  # (provider, id) -> Hermes가 돌려주는 확인 문구
        self.extra_models: list[tuple[str, str]] = []  # 목록에 더하는 (provider, id)
        self.config_error: BaseException | None = None
        self.model_set_error: BaseException | None = None
        self._intr: dict[str, tuple[asyncio.AbstractEventLoop, asyncio.Event]] = {}
        self._auto_intr: dict[str, tuple[asyncio.AbstractEventLoop, asyncio.Event]] = {}  # 자동 차례(내 턴과 겹칠 수 있다)
        self.auto_turn_listener: Any = None  # 실행 환경이 `Engine.accept_auto_turn`을 연결한다
        self.watched: list[list[SessionRef]] = []  # `watch_sessions` 호출 기록
        self._scripts: dict[str, list[list[Any]]] = {}
        self._turns: dict[str, Turn] = {}  # 전달 번호 → 접수한 차례
        self.blanked: set[str] = set()
        self.blank_error: BaseException | None = None
        self._waiters: dict[str, tuple[asyncio.AbstractEventLoop, asyncio.Future]] = {}
        self._early: dict[str, Any] = {}
        self._session_counter = itertools.count(1)
        self._rpc_counter = itertools.count(1)
        self.sessions: dict[str, str] = {}  # hermes_session_id -> profile
        self._frames = {
            "approval": example("hermes/ws-push-approval-request.json")["response"],
            "clarify": example("hermes/ws-push-clarify-request.json")["response"],
            "delta": example("hermes/ws-push-message-delta.json")["response"],
            "complete": example("hermes/ws-push-message-complete.json")["response"],
            "start": example("hermes/ws-push-message-start.json")["response"],
        }
        self._session_create = example("hermes/ws-session-create.json")["response"]["result"]
        self.toolsets_unsupported = False  # True면 툴셋 선택 표면이 없는 Hermes(-32601)

        listed = example("hermes/ws-profiles-list.json")["response"]["result"]["profiles"]
        self.profiles: dict[str, HermesProfile] = {
            p["name"]: HermesProfile(p["name"], p["display_name"] or p["name"], p.get("role") or p.get("description") or None, p["model"]) for p in listed
        }
        options = example("hermes/ws-model-options.json")["response"]["result"]
        provider = options["providers"][0]
        # 프로필별 모델 목록
        self.models: dict[str, list[ModelOption]] = {}
        self._model_provider = (provider["slug"], provider["name"], list(provider["models"]), options["model"])
        # 예시의 모든 제공자를 실제 어댑터의 변환으로 읽는다(구독 경로 판정을 대역이 따로 정하지 않는다)
        self._listed_models = GatewayRunner(SimpleNamespace(call=lambda *_args: options)).list_models("atlas")
        # 툴셋: 이름 → configured. 이름은 예시(`profiles.describe`)에서 오고 연결 여부는 대역이 정한다
        # (연결 필요: browser, code_execution). 템플릿이 쓰는 이름을 더한다.
        base = {t["name"]: True for t in example("hermes/ws-profiles-describe.json")["response"]["result"]["toolsets"]}
        for name in ("file", "terminal", "memory", "todo", "clarify"):
            base.setdefault(name, True)
        base["browser"] = False
        base["code_execution"] = False
        self.toolset_configured: dict[str, bool] = base
        self.profile_toolsets: dict[str, set[str]] = {}
        skill_names = ["example-skill-1", "arxiv"]  # 스킬 목록은 공개 모듈(`find_all_skills`)에서 오므로 와이어 예시가 없다
        self.skill_names: list[str] = skill_names
        self.profile_skills: dict[str, set[str]] = {}
        self.avatars: dict[str, bytes] = {}  # 프로필 → 직원 사진 바이트(시험이 정한 가짜 PNG). 없으면 사진 없음

    # -- 준비 ---------------------------------------------------------------------------------------------------
    @classmethod
    def with_team(cls) -> "FakeHermes":
        """계약 예시가 쓰는 직원(mira·nova·atlas)이 있는 가짜 Hermes."""
        fake = cls()
        fake.add_profile("mira", "Mira", "writer")
        fake.add_profile("nova", "Nova", "researcher")
        return fake

    def add_profile(self, name: str, display_name: str, role: str | None = None) -> None:
        self.profiles[name] = HermesProfile(name, display_name, role, "model-example-1")

    def bind_session(self, hermes_session_id: str, profile: str) -> None:
        """그 프로필의 state.db에 이미 있는 세션(고객 세션 등, HEJO가 열지 않음)을 알린다. 다른 프로필로 이어 쓰려 하면 `HermesError`."""
        with self._lock:
            self.sessions[hermes_session_id] = profile

    def script(self, profile: str, *steps: Any) -> None:
        """그 직원의 **다음 턴 하나**의 동작을 정한다(여러 번 부르면 턴 순서대로 쓴다). 없으면 기본 동작."""
        self._scripts.setdefault(profile, []).append(list(steps))

    def _record(self, _kind: str, **info: Any) -> None:
        with self._lock:
            self.calls.append((_kind, info))

    def calls_of(self, name: str) -> list[dict[str, Any]]:
        with self._lock:
            return [info for n, info in self.calls if n == name]

    def _check_up(self) -> None:
        if self.unavailable:
            raise HermesUnavailable("가짜 Hermes: 연결 불가")

    # -- HermesRunner -------------------------------------------------------------------------------------------
    def compat_report(self) -> dict[str, Any]:
        """`GET /health`의 `hermes`(계약 6절). 대역은 맞는 Hermes v1.0.2로 보인다."""
        return {"status": "ok", "version": "1.0.2", "missing": []}

    def list_profiles(self) -> list[HermesProfile]:
        self._check_up()
        return list(self.profiles.values())

    def open_session(self, profile: str, *, idempotency_key: str, title: str | None = None, cwd: str | None = None,
                     toolsets: Sequence[str] | None = None) -> OpenedSession:
        self._check_up()
        if self.open_error is not None:
            raise self.open_error
        if profile not in self.profiles:
            raise HermesError(f"없는 프로필: {profile}")
        stored = f"{self._session_create['session_id']}_{next(self._session_counter)}"
        with self._lock:
            self.sessions[stored] = profile
        self._record("open_session", profile=profile, idempotency_key=idempotency_key, title=title, stored=stored, cwd=cwd,
                     **({} if toolsets is None else {"toolsets": list(toolsets)}))
        return OpenedSession(hermes_session_id=stored)

    def delete_sessions(self, profile: str, session_ids: Sequence[str]) -> list[str]:
        self._check_up()
        if self.delete_error is not None:
            raise self.delete_error
        self._record("delete_sessions", profile=profile, session_ids=list(session_ids))
        left = [sid for sid in session_ids if sid in self.undeletable]
        with self._lock:
            for sid in set(session_ids) - set(left):
                self.sessions.pop(sid, None)
        return left

    def clear_deleted(self, profile: str) -> None:
        self._check_up()
        if self.delete_error is not None:
            raise self.delete_error
        self._record("clear_deleted", profile=profile)

    async def run_turn(self, request: TurnRequest) -> AsyncIterator[TurnEvent]:
        sid = request.session.hermes_session_id
        self.active_turns += 1
        self.max_active_turns = max(self.max_active_turns, self.active_turns)
        self.active_by_session[sid] = self.active_by_session.get(sid, 0) + 1
        self.max_active_by_session[sid] = max(self.max_active_by_session.get(sid, 0), self.active_by_session[sid])
        ended = threading.Event()
        with self._lock:
            self._turn_end[sid] = ended
        try:
            async for event in self._listen(request):
                yield event
        finally:
            self.active_turns -= 1
            self.active_by_session[sid] -= 1
            ended.set()  # 엔진이 완료 이벤트를 처리하고 스트림을 닫았다

    async def _listen(self, request: TurnRequest) -> AsyncIterator[TurnEvent]:
        """그 번호의 차례를 끝까지 듣는다. 듣다 그만두면(엔진 종료) 차례는 남고, 다음에 같은 번호로 부르면 거기서 이어진다."""
        while request.resumed and self.unavailable:  # 이어 듣기는 Hermes가 돌아올 때까지 기다린다
            await asyncio.sleep(0.01)
        turn = self._turns.get(request.delivery_id)
        if turn is None:
            if request.resumed:
                raise NotSubmitted("Hermes가 받은 적이 없는 전달입니다.")
            turn = self._turns[request.delivery_id] = Turn(self._run_turn(request))
        else:
            self._record("resume_turn", profile=request.session.profile, session=request.session.hermes_session_id,
                         delivery_id=request.delivery_id)
            for event in list(turn.asked.values()):
                yield event
        while turn.last is None:
            if turn.ahead is None:
                turn.ahead = asyncio.ensure_future(anext(turn.events))
            try:
                event = await asyncio.shield(turn.ahead)
            except StopAsyncIteration:
                return
            turn.ahead = None
            if event["type"] in ("approval", "question"):
                turn.asked[event["request_id"]] = event
            elif event["type"] == "request_cancelled":
                turn.asked.pop(event["request_id"], None)
            elif event["type"] == "completed":
                turn.last = event
                await turn.events.aclose()
                break
            yield event
        yield turn.last

    async def _run_turn(self, request: TurnRequest) -> AsyncIterator[TurnEvent]:
        self._check_up()
        self._record(
            "run_turn", profile=request.session.profile, session=request.session.hermes_session_id,
            delivery_id=request.delivery_id, text=request.text, context_block=request.context_block,
            attachments=[self._describe(a) for a in request.attachments],
        )
        sid = request.session.hermes_session_id
        owner = self.sessions.get(sid)
        if owner is not None and owner != request.session.profile:
            # 실제 어댑터는 `session.resume {session_id, profile}`로 그 프로필의 state.db에서 세션을 찾는다. 프로필이 다르면 Hermes는 못 찾는다(4007).
            raise HermesError(f"session.resume: session not found in profile {request.session.profile} (4007)")
        intr = asyncio.Event()
        with self._lock:
            self._intr[sid] = (asyncio.get_running_loop(), intr)
        with self._lock:
            queue = self._scripts.get(request.session.profile)
            steps = queue.pop(0) if queue else None
        if steps is None:
            steps = [Delta(f"{request.session.profile}의 답: {request.text}"), Complete()]
        translator = FrameTranslator()
        accumulated: list[str] = []
        try:
            yield {"type": "started"}
            async for ev in self._steps(steps, translator, accumulated, intr):
                yield ev
        finally:
            with self._lock:
                if self._intr.get(sid, (None, None))[1] is intr:
                    self._intr.pop(sid, None)

    # -- 자동 차례(계약 2절) ------------------------------------------------------------------------------------
    def watch_sessions(self, refs: list[SessionRef]) -> None:
        self.watched.append(list(refs))

    def auto_turn(self, session: str, *steps: Any, after: str | None = None, at: float | None = None, input_id: str | None = None) -> AutoTurn:
        """그 세션에서 Hermes가 스스로 시작한 차례를 실제 어댑터처럼 **다른 스레드에서** 알린다. `steps`는 `script`와 같다.
        `Complete` 없이 끝내면 완료 이벤트 없이 닫힌 스트림이 된다."""
        turn = AutoTurn(SessionRef(self.sessions[session], session), after, self._auto_events(session, list(steps)), at,
                        input_id=input_id)
        listener = self.auto_turn_listener
        assert listener is not None, "자동 차례를 받을 곳이 연결되지 않았다"
        thread = threading.Thread(target=listener, args=(turn,))
        thread.start()
        thread.join(5)
        assert not thread.is_alive(), "accept_auto_turn이 연결 스레드를 막았다"
        return turn

    async def _auto_events(self, session: str, steps: list[Any]) -> AsyncIterator[TurnEvent]:
        intr = asyncio.Event()
        with self._lock:
            self._auto_intr[session] = (asyncio.get_running_loop(), intr)
        try:
            yield {"type": "started"}
            async for ev in self._steps(steps, FrameTranslator(), [], intr):
                yield ev
        finally:
            with self._lock:
                if self._auto_intr.get(session, (None, None))[1] is intr:
                    self._auto_intr.pop(session, None)

    async def _race(self, awaitable: Any, intr: asyncio.Event) -> bool:
        """`awaitable`을 기다리되 사용자가 중단하면(`interrupt`) 멈추고 True를 돌려준다."""
        task = asyncio.ensure_future(awaitable)
        stop = asyncio.ensure_future(intr.wait())
        done, pending = await asyncio.wait({task, stop}, return_when=asyncio.FIRST_COMPLETED)
        for other in pending:
            other.cancel()
        return task not in done

    def _complete_events(self, translator: FrameTranslator, accumulated: list[str], step: Complete) -> list[TurnEvent]:
        frame = copy.deepcopy(self._frames["complete"])
        payload = frame["params"]["payload"]
        payload["text"] = step.text if step.text is not None else "".join(accumulated)
        payload["status"] = step.status
        if step.error:
            payload["error"] = step.error
        usage = payload["usage"]
        if step.used is None:
            payload.pop("usage")
        else:
            usage["context_used"], usage["context_max"] = step.used, step.limit
        events = translator.translate(frame)
        return [{**ev, "tokens": step.tokens} if ev["type"] == "completed" else ev for ev in events]

    async def _interrupted_events(self, translator: FrameTranslator, accumulated: list[str]) -> list[TurnEvent]:
        if self.hold_interrupted is not None:
            await self.hold_interrupted.wait()
        return self._complete_events(translator, accumulated, Complete(status="interrupted"))

    async def _steps(self, steps: list[Any], translator: FrameTranslator, accumulated: list[str], intr: asyncio.Event) -> AsyncIterator[TurnEvent]:
        for step in steps:
            if intr.is_set():  # 중단되면 Hermes처럼 `interrupted`로 턴을 끝낸다
                for ev in await self._interrupted_events(translator, accumulated):
                    yield ev
                return
            if isinstance(step, Wait):
                if await self._race(step.gate.wait(), intr):
                    continue
            elif isinstance(step, Delta):
                accumulated.append(step.text)
                for ev in translator.translate(self._event_frame("delta", {"text": step.text})):
                    yield ev
            elif isinstance(step, Interim):
                seal = {"text": step.text, "already_streamed": step.already_streamed, "turn_id": "turn", "segment": step.segment}
                for ev in translator.translate(self._event_frame("delta", seal, "message.interim")):
                    yield ev
            elif isinstance(step, ToolStart):
                payload: dict[str, Any] = {"tool_id": step.tool_id, "name": step.name}
                if step.context is not None:
                    payload["context"] = step.context
                if step.args is not None:
                    payload["args"] = step.args
                for ev in translator.translate(self._event_frame("delta", payload, "tool.start")):
                    yield ev
            elif isinstance(step, ToolEnd):
                payload = {"tool_id": step.tool_id, "name": step.name, "result": {"error": step.error} if step.error else {"ok": True}}
                if step.args is not None:
                    payload["args"] = step.args
                for ev in translator.translate(self._event_frame("delta", payload, "tool.complete")):
                    yield ev
            elif isinstance(step, ToolGenerating):
                for ev in translator.translate(self._event_frame("delta", {"name": step.name}, "tool.generating")):
                    yield ev
            elif isinstance(step, Think):
                for ev in translator.translate(self._event_frame("delta", {"text": step.text}, step.kind)):
                    yield ev
            elif isinstance(step, Approval):
                frame = copy.deepcopy(self._frames["approval"])
                frame["params"]["payload"].update(prompt_id=step.request_id, command=step.command, description=step.description,
                                                  choices=list(step.offers))
                # 실제 Hermes는 허락 요청 앞에 그 도구의 `tool.start`를 낸다(도구 이름의 출처). 대역은 두 값을 허락 프레임에 실어 같은 결과를 낸다.
                if step.tool_name is not None:
                    frame["params"]["payload"]["tool_name"] = step.tool_name
                if step.pattern_key is not None:
                    frame["params"]["payload"]["pattern_key"] = step.pattern_key
                for ev in translator.translate(frame):
                    yield ev
                if step.cancel_reason:
                    for ev in translator.translate(self._cancel_frame(step.request_id, "approval", step.cancel_reason)):
                        yield ev
                else:
                    await self._race(self._wait_response(step.request_id), intr)
            elif isinstance(step, Question):
                frame = copy.deepcopy(self._frames["clarify"])
                question = step.questions[0]
                frame["params"]["payload"].update(prompt_id=step.request_id, question=question["question"], choices=question.get("choices"),
                                                  multi_select=bool(question.get("multi_select", False)))
                for ev in translator.translate(frame):
                    yield ev
                if step.cancel_reason:
                    for ev in translator.translate(self._cancel_frame(step.request_id, "clarify", step.cancel_reason)):
                        yield ev
                else:
                    await self._race(self._wait_response(step.request_id), intr)
            elif isinstance(step, Cancel):
                frame = self._cancel_frame(step.request_id, "approval", step.reason)
                for ev in translator.translate(frame):
                    yield ev
                self._release(step.request_id, "cancelled")
            elif isinstance(step, Usage):
                for ev in [{"type": "usage", "used": step.used, "limit": step.limit}]:
                    yield ev
            elif isinstance(step, Complete):
                for ev in self._complete_events(translator, accumulated, step):
                    yield ev
                return
            elif isinstance(step, Raise):
                raise step.exc
            else:  # pragma: no cover - 시험 작성 실수
                raise AssertionError(f"알 수 없는 단계: {step!r}")
        if intr.is_set():
            for ev in await self._interrupted_events(translator, accumulated):
                yield ev

    def _cancel_frame(self, request_id: str, method: str, reason: str) -> dict[str, Any]:
        """요청이 응답 없이 닫힘. 대역은 이유가 실리는 `request.cancel` 이벤트로 낸다(실제 Hermes의 허락·질문은 `*.settled`로 닫힌다)."""
        return {"jsonrpc": "2.0", "method": "event", "params": {"type": "request.cancel", "session_id": "local-example0000000000000001",
                                                                "payload": {"id": request_id, "method": method, "reason": reason}}}

    def _event_frame(self, kind: str, payload: dict[str, Any], event_type: str | None = None) -> dict[str, Any]:
        frame = copy.deepcopy(self._frames[kind])
        frame["params"]["payload"] = payload
        if event_type is not None:
            frame["params"]["type"] = event_type
        return frame

    async def _wait_response(self, request_id: str) -> Any:
        loop = asyncio.get_running_loop()
        future: asyncio.Future = loop.create_future()
        with self._lock:
            if request_id in self._early:  # 응답이 요청 이벤트 처리 중에 먼저 왔다(자동 허락)
                return self._early.pop(request_id)
            self._waiters[request_id] = (loop, future)
        return await future

    def _release(self, request_id: str, value: Any) -> None:
        with self._lock:
            for turn in self._turns.values():
                turn.asked.pop(request_id, None)
            waiter = self._waiters.pop(request_id, None)
            if waiter is None:
                self._early[request_id] = value
        if waiter:
            loop, future = waiter
            loop.call_soon_threadsafe(lambda: future.done() or future.set_result(value))

    def respond_approval(self, session: SessionRef, request_id: str, choice: str) -> None:
        self._check_up()
        self._record("respond_approval", profile=session.profile, session=session.hermes_session_id, request_id=request_id, choice=choice)
        self._release(request_id, choice)

    def answer_question(self, session: SessionRef, request_id: str, answers: dict[str, str | None]) -> None:
        self._check_up()
        self._record("answer_question", profile=session.profile, session=session.hermes_session_id, request_id=request_id, answers=answers)
        self._release(request_id, answers)

    def apply_settings(self, session: SessionRef, settings: RunnerSettings) -> AppliedSettings:
        self._check_up()
        self._record("apply_settings", profile=session.profile, settings=settings)

        def item(name: str, present: bool) -> AppliedItem | None:
            if not present:
                return None
            return self.apply_overrides.get(name, AppliedItem(applied=True))

        return AppliedSettings(
            model=item("model", settings.model is not None),
            reasoning=item("reasoning", settings.reasoning is not None),
            yolo=item("yolo", settings.yolo is not None),
        )

    @staticmethod
    def _describe(item: RunnerAttachment) -> dict[str, Any]:
        """기록용: 종류·이름·mime·파일 크기(내용은 기록하지 않는다)."""
        path = Path(item.path)
        return {"kind": item.kind, "name": item.name, "mime": item.mime, "size": path.stat().st_size if path.is_file() else None,
                "path": item.path}

    def interrupt(self, session: SessionRef) -> None:
        self._check_up()
        if self.interrupt_error is not None:
            raise self.interrupt_error
        self._record("interrupt", profile=session.profile, session=session.hermes_session_id)
        with self._lock:
            target = self._intr.get(session.hermes_session_id)
            ended = self._turn_end.get(session.hermes_session_id)
            auto = self._auto_intr.get(session.hermes_session_id)
        if auto is not None:  # 실행 중인 자동 차례와 그 뒤에서 기다리는 내 턴을 함께 멈춘다
            auto[0].call_soon_threadsafe(auto[1].set)
        if target is not None:
            loop, event = target
            loop.call_soon_threadsafe(event.set)
            if self.interrupt_waits_for_turn_end and ended is not None:
                assert ended.wait(5), "중단된 턴의 스트림이 닫히지 않았다"

    def set_cwd(self, session: SessionRef, path: str) -> None:
        self._check_up()
        if self.set_cwd_error is not None:
            raise self.set_cwd_error
        self._record("set_cwd", profile=session.profile, session=session.hermes_session_id, path=path)

    def compress(self, session: SessionRef) -> dict[str, int | None] | None:
        self._check_up()
        if self.compress_error is not None:
            raise self.compress_error
        self._record("compress", profile=session.profile, session=session.hermes_session_id)
        return self.compress_result

    def steer(self, session: SessionRef, text: str, attachments: tuple[RunnerAttachment, ...] = (),
              sending: Callable[[], None] = lambda: None) -> None:
        self._check_up()
        sending()
        if self.steer_error is not None:
            raise self.steer_error
        self._record(
            "steer", profile=session.profile, session=session.hermes_session_id, text=text,
            attachments=[self._describe(a) for a in attachments],
        )

    def list_models(self, profile: str) -> list[ModelOption]:
        self._check_up()
        if profile in self.models:
            return list(self.models[profile])
        slug, name, _ids, _current = self._model_provider
        extra = [ModelOption(slug, m_id, m_id, None, name) for prov, m_id in self.extra_models if prov == slug]
        # atlas만 예시의 컨텍스트 한도를 안다(계약 예시 models-ok). 나머지 직원은 모른다(null).
        listed = self._listed_models if profile == "atlas" else [replace(m, context_window=None) for m in self._listed_models]
        return [*listed, *extra]

    # -- HermesAdmin --------------------------------------------------------------------------------------------
    def create_profile(self, name: str, *, description: str | None, clone_from: str = "default", soul: str | None = None) -> None:
        self._check_up()
        if name in self.profiles:
            raise HermesProfileExists(name)
        self._record("create_profile", name=name, description=description, clone_from=clone_from, **({"soul": soul} if soul else {}))
        self.profiles[name] = HermesProfile(name, name, None, "model-example-1")
        self.profile_toolsets[name] = set()
        self.profile_skills[name] = set()

    def blank_profile(self, name: str) -> None:
        self._check_up()
        if self.blank_error is not None:
            raise self.blank_error
        if name not in ("hejo-memory", "hejo-hire") or name not in self.profiles:
            raise HermesError("비울 수 없는 프로필입니다.")
        self._record("blank_profile", name=name)
        self.profile_toolsets.get(name, set()).difference_update(("hejo_head", "hejo_finance", "hejo_devroom", "hejo_secure_input"))
        self.blanked.add(name)

    def list_toolsets(self, profile: str) -> list[Toolset]:
        self._check_up()
        if self.toolsets_unsupported:
            raise HermesUnsupported("profiles.describe: 이 Hermes에서 지원하지 않습니다.")
        enabled = self.profile_toolsets.get(profile, set())
        return [Toolset(n, c, n in enabled) for n, c in self.toolset_configured.items()]

    def secret_toolsets(self, profile: str) -> list[str]:
        """실제 어댑터처럼 그 직원의 설정(`profile_config`)과 켜진 도구에서 정한다."""
        self._check_up()
        self._record("secret_toolsets", profile=profile)
        given = secret.toolsets(self.list_toolsets(profile))
        reason = secret.refusal(self.profile_config.get(profile, {}), {m.provider: m.external for m in self.list_models(profile)}, given)
        if reason is not None:
            raise HermesError(reason)
        return given

    def set_toolset(self, profile: str, name: str, enabled: bool) -> None:
        self._check_up()
        if self.toolsets_unsupported:
            raise HermesUnsupported("profiles.configure: 이 Hermes에서 지원하지 않습니다.")
        self._record("set_toolset", profile=profile, name=name, enabled=enabled)
        bucket = self.profile_toolsets.setdefault(profile, set())
        bucket.add(name) if enabled else bucket.discard(name)

    def list_skills(self, profile: str) -> list[Skill]:
        self._check_up()
        enabled = self.profile_skills.get(profile, set())
        return [Skill(n, n in enabled) for n in self.skill_names]

    def register_project(self, profile: str, name: str, path: str) -> None:
        self._check_up()
        if self.register_error is not None:
            raise self.register_error
        self._record("register_project", profile=profile, name=name, path=path)

    def set_skill(self, profile: str, name: str, enabled: bool) -> None:
        self._check_up()
        self._record("set_skill", profile=profile, name=name, enabled=enabled)
        bucket = self.profile_skills.setdefault(profile, set())
        bucket.add(name) if enabled else bucket.discard(name)

    # -- 7단계(설정 창) 설정 --------------------------------------------------------------------------------------
    def get_agent_config(self, profile: str) -> AgentConfigSnapshot:
        self._check_up()
        if self.config_error is not None:
            raise self.config_error
        self._record("get_agent_config", profile=profile)
        cfg = self.profile_config.get(profile, {})
        slug, _name, _ids, current = self._model_provider
        if "model" in cfg and cfg["model"] is None:
            model = None  # 지워진 지정(Hermes 기본: 모델 없음)
        else:
            model = self.main_models.get(profile, ModelRef(slug, current))
        raw = (cfg.get("agent") or {}).get("reasoning_effort")
        approvals = cfg.get("approvals") or {}
        question_timeout, question_timeout_key = read_question_timeout(cfg)
        return AgentConfigSnapshot(
            model=model, reasoning=(raw.strip() or None) if isinstance(raw, str) else None,
            approvals_mode=approvals.get("mode", "smart"), approvals_timeout=approvals.get("timeout", 300),
            question_timeout=question_timeout, question_timeout_key=question_timeout_key,
        )

    def set_model(self, profile: str, provider: str, model: str, *, confirm: bool = False) -> None:
        self._check_up()
        if self.model_set_error is not None:
            raise self.model_set_error
        self._record("set_model", profile=profile, provider=provider, model=model, confirm=confirm)
        warning = self.expensive_models.get((provider, model))
        if warning is not None and not confirm:
            raise HermesConfirmationRequired(warning)  # Hermes는 아무것도 쓰지 않는다
        self.main_models[profile] = ModelRef(provider, model)
        self.profile_config.get(profile, {}).pop("model", None)

    def avatar_version(self, profile: str) -> str | None:
        data = self.avatars.get(profile)
        return hashlib.sha256(data).hexdigest()[:16] if data else None

    def read_avatar(self, profile: str) -> bytes | None:
        self._record("read_avatar", profile=profile)
        return self.avatars.get(profile)

    def read_voice_config(self, profile: str) -> dict[str, Any]:
        self._check_up()
        if self.config_error is not None:
            raise self.config_error
        self._record("read_voice_config", profile=profile)
        return voice_config_values(copy.deepcopy(self.profile_config.get(profile, {})))

    def update_config(self, profile: str, patch: dict[str, Any]) -> None:
        """실제 어댑터처럼 깊게 합친다. 값 `None`은 그 키를 지운다. `model` 키는 받지 않는다(어댑터도 거절한다)."""
        self._check_up()
        if self.config_error is not None:
            raise self.config_error
        assert "model" not in patch, "update_config는 model 키를 받지 않는다(모델은 set_model로만, 8단계 B1)"
        self._record("update_config", profile=profile, patch=copy.deepcopy(patch))
        config = deep_merge(self.profile_config.get(profile, {}), patch)
        agent = config.get("agent")
        if isinstance(agent, dict) and agent.get("reasoning_effort") is None:
            agent.pop("reasoning_effort", None)
        self.profile_config[profile] = config
