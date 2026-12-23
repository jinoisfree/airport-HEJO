"""세션마다 Hermes가 실행하는 차례를 이벤트 순서로 따라가며 자동 차례를 넘긴다(계약 2절 **자동 차례**).

`GatewayPool.on_event`가 연결 스레드에서 턴의 수신 콜백보다 먼저 이벤트를 준다. `Buffer`를 빼면 모든 상태를 그 스레드에서만 만진다.
차례의 순서를 여기서만 알 수 있으므로 '이 자동 차례 바로 앞에 실행된 내 전달'과 '시작되면 멈출 내 차례'도 여기서 정한다.
"""

from __future__ import annotations

import asyncio
import logging
import threading
from dataclasses import dataclass, field
from typing import Any, AsyncIterator

from .gateway_frames import FrameTranslator
from .hermes_gateway import SessionState
from .runner import AutoTurn, HermesError, SessionRef, TurnEvent

RECOVERY_SECONDS = 300.0  # 끊긴 뒤 이만큼 잇지 못하면 열린 자동 차례를 닫는다(감시의 가장 긴 대기 120초보다 길게)
FOLLOW_UP_KINDS = ("process_complete", "async_delegation_complete")
REQUESTS = frozenset({"approval.request", "approval.settled", "clarify.request", "clarify.settled"})
LOST = "Hermes가 스스로 시작한 차례의 끝을 받지 못했습니다."

log = logging.getLogger("hejo_app")


def foreign(admission: Any, params: dict[str, Any]) -> bool:
    """다른 접수의 이벤트인지. 어느 한쪽에 번호가 없으면 가르지 않는다(계약 2절 **접수 구분**)."""
    other = params.get("admission_id")
    return bool(admission) and bool(other) and other != admission


def prompt_of(params: dict[str, Any]) -> Any:
    payload = params.get("payload")
    return payload.get("prompt_id") if isinstance(payload, dict) else None


class Buffer:
    """연결 스레드가 넣고 다른 이벤트 루프가 읽는다. 읽기가 늦게 시작돼도 처음부터 모두 준다."""

    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._items: list[TurnEvent] = []
        self._reader: tuple[asyncio.AbstractEventLoop, asyncio.Event] | None = None

    def put(self, event: TurnEvent) -> None:
        with self._lock:
            self._items.append(event)
            if self._reader is not None:
                loop, ready = self._reader
                try:
                    loop.call_soon_threadsafe(ready.set)
                except RuntimeError:  # 읽던 루프가 닫혔다
                    self._reader = None

    async def events(self) -> AsyncIterator[TurnEvent]:
        ready = asyncio.Event()
        with self._lock:
            self._reader = (asyncio.get_running_loop(), ready)
        while True:
            with self._lock:
                ready.clear()
                items, self._items = self._items, []
            for event in items:
                yield event
                if event["type"] == "completed":
                    return
            await ready.wait()


@dataclass(eq=False)
class Submission:
    """HEJO가 낸 접수 하나. 시작되거나 취소될 때까지 세션의 `waiting`에 있다."""

    delivery: str
    admission: str | None = None  # 영수증을 받기 전에는 모른다
    stop: bool = False            # 시작되면 바로 중단한다


@dataclass(eq=False)
class _Open:
    admission: Any
    generation: int | None
    translator: FrameTranslator
    buffer: Buffer


@dataclass(eq=False)
class _Session:
    waiting: list[Submission] = field(default_factory=list)
    last: str | None = None  # 마지막으로 시작된 내 전달
    early: tuple[str, int | None] | None = None  # 영수증을 기다리는 동안 시작된 모르는 접수와 그 세대(끝났으면 None)
    open: _Open | None = None
    timer: asyncio.TimerHandle | None = None
    asked: dict[str, dict[str, Any]] = field(default_factory=dict)  # 넘기지 않은 차례의 풀리지 않은 허락·질문
    doubted: set[str] = field(default_factory=set)  # 끊길 때 `asked`에 있던 번호. 그새 풀렸을 수 있다
    stopped: tuple[int, asyncio.Future] | None = None  # 중단을 보낸 마지막 세대와 그 응답


class AutoTurns:
    """`GatewayRunner`가 하나를 가진다."""

    def __init__(self, runner: Any) -> None:
        self._runner = runner
        self._sessions: dict[tuple[str, str], _Session] = {}
        self._tasks: set[asyncio.Future] = set()

    def _session(self, profile: str, stored: str) -> _Session:
        return self._sessions.setdefault((profile, stored), _Session())

    # -- 내 접수 ---------------------------------------------------------------------------------------------------
    def submitting(self, profile: str, stored: str, delivery: str) -> Submission:
        own = Submission(delivery)
        self._session(profile, stored).waiting.append(own)
        return own

    def refused(self, profile: str, stored: str, own: Submission) -> None:
        self._drop(self._session(profile, stored), own)

    def accepted(self, profile: str, stored: str, session_id: str, own: Submission, receipt: Any) -> None:
        s = self._session(profile, stored)
        admission = receipt.get("admission_id") if isinstance(receipt, dict) else None
        if not isinstance(admission, str) or not admission:
            self._drop(s, own)
            return
        own.admission = admission
        early, s.early = s.early, None
        if early is not None and early[0] == admission:  # 시작이 영수증보다 먼저 왔다
            self._start_own(profile, session_id, s, own, early[1])

    @staticmethod
    def _drop(s: _Session, own: Submission) -> None:
        if own in s.waiting:
            s.waiting.remove(own)
        if not any(o.admission is None for o in s.waiting):
            s.early = None

    def _start_own(self, profile: str, session_id: str, s: _Session, own: Submission, generation: int | None) -> None:
        # 한 세션은 접수 순서대로 실행한다. 앞에 남은 접수는 시작·취소를 놓친 것이다.
        s.waiting = s.waiting[s.waiting.index(own) + 1:]
        s.last = own.delivery
        if own.stop and generation is not None:
            task = asyncio.ensure_future(self._stop_started(profile, session_id, s, generation))
            self._tasks.add(task)
            task.add_done_callback(self._tasks.discard)

    # -- 이벤트 ----------------------------------------------------------------------------------------------------
    def on_event(self, profile: str, stored: str, params: dict[str, Any]) -> None:
        s = self._session(profile, stored)
        kind = params.get("type")
        payload = params.get("payload") if isinstance(params.get("payload"), dict) else {}
        if kind == "_disconnected":
            s.doubted = set(s.asked)
            if s.open is not None and s.timer is None:
                s.timer = asyncio.get_running_loop().call_later(RECOVERY_SECONDS, self._close_lost, stored, s)
            return
        if kind == "_recovered":
            self._cancel_timer(s)
            alive = payload.get("running")
            if not payload.get("replayed"):  # 놓친 이벤트가 있다: 순서와 누적 토큰을 모른다
                self._runner._forget_start(stored)  # noqa: SLF001 - 같은 어댑터의 두 부분이다
                s.last = s.early = None
                # 아직 같은 차례가 돌고 있으면 전체 답이 든 완료가 온다. 중간 글만 빠진다.
                generation = s.open.generation if s.open is not None else None
                same = payload.get("generation") if alive else None
                # 끊긴 뒤 새로 온 요청은 남긴다. 스냅숏은 그 요청보다 먼저 만들어졌을 수 있다.
                settled = s.doubted.difference(payload.get("prompts") or ())
                s.asked = {key: p for key, p in s.asked.items() if key not in settled}
                alive = alive and generation is not None and generation == same
            if not alive:
                self._close_lost(stored, s)
            return
        tokens = self._runner._settle(stored, params) if kind == "message.complete" else None  # noqa: SLF001
        if kind == "message.start":
            self._started(profile, stored, s, params, payload)
        if self.unheard_request(profile, stored, params):
            key = str(payload.get("prompt_id") or "")
            s.asked.pop(key, None)
            if str(kind).endswith(".request"):
                s.asked[key] = params
        turn = s.open
        if turn is not None and not foreign(turn.admission, params):
            self._runner._remember_prompt(profile, stored, params)  # noqa: SLF001
            for event in self._runner._translate(turn.translator, params):  # noqa: SLF001
                if event["type"] == "completed":
                    event = {**event, "tokens": tokens}
                    s.open = None
                    self._cancel_timer(s)
                turn.buffer.put(event)
        if kind == "message.complete":
            admission = params.get("admission_id")
            s.asked = {key: p for key, p in s.asked.items() if foreign(admission, p)}
            s.waiting = [o for o in s.waiting if o.admission is None or o.admission != admission]
            if s.early is not None and s.early[0] == admission:
                s.early = (admission, None)

    def unheard_request(self, profile: str, stored: str, params: dict[str, Any]) -> bool:
        """허락·질문인데 넘긴 자동 차례의 것이 아닌가. 연결 스레드에서 `on_event` 뒤에 부른다."""
        turn = self._session(profile, stored).open
        return params.get("type") in REQUESTS and (turn is None or foreign(turn.admission, params))

    def open_requests(self, profile: str, stored: str) -> list[dict[str, Any]]:
        """이미 와 있는, 아무 데도 보이지 않은 허락·질문. 연결 스레드에서 부른다."""
        return list(self._session(profile, stored).asked.values())

    def _started(self, profile: str, stored: str, s: _Session, params: dict[str, Any], payload: dict[str, Any]) -> None:
        admission, generation = params.get("admission_id"), params.get("execution_generation")
        generation = generation if type(generation) is int else None
        if s.open is not None:
            if admission and admission == s.open.admission:
                return
            self._close_lost(stored, s)  # 차례는 하나씩 돈다: 다음 차례가 시작됐으면 앞 차례는 끝났다
        s.asked = {key: p for key, p in s.asked.items() if not foreign(admission, p)}
        own = next((o for o in s.waiting if admission and o.admission == admission), None)
        if own is not None:
            self._start_own(profile, str(params.get("session_id") or stored), s, own, generation)
            return
        kind = payload.get("display_kind")
        if kind not in FOLLOW_UP_KINDS:
            # 표시 없는 차례는 영수증이 아직 안 온 내 접수일 수 있다.
            if kind is None and admission and any(o.admission is None for o in s.waiting):
                s.early = (admission, generation)
            return
        listener = self._runner.auto_turn_listener
        if listener is None:
            return
        translator = FrameTranslator(answered=lambda prompt_id: self._runner._was_answered(profile, stored, prompt_id))  # noqa: SLF001
        turn = _Open(admission, generation, translator, Buffer())
        try:
            listener(AutoTurn(SessionRef(profile, stored), None if s.early else s.last, turn.buffer.events()))
        except Exception as exc:  # noqa: BLE001 - 받는 쪽의 결함이 연결과 다른 턴을 막지 않게 한다
            log.warning("자동 차례를 넘기지 못했습니다(%s).", type(exc).__name__)
            return
        s.open = turn

    @staticmethod
    def _cancel_timer(s: _Session) -> None:
        if s.timer is not None:
            s.timer.cancel()
            s.timer = None

    def _close_lost(self, stored: str, s: _Session) -> None:
        self._cancel_timer(s)
        turn, s.open = s.open, None
        if turn is not None:
            self._runner._forget_start(stored)  # noqa: SLF001 - 이 차례의 끝값을 모른다
            turn.buffer.put({"type": "completed", "status": "error", "text": "", "error": LOST, "usage": None, "tokens": None})

    # -- 중단 ------------------------------------------------------------------------------------------------------
    async def interrupt(self, profile: str, stored: str, state: SessionState) -> None:
        """지금 실행 중인 차례를 멈추고, 기다리는 내 차례는 시작되면 멈추게 한다. 거절되면 표시도 되돌린다."""
        s = self._session(profile, stored)
        marked = [own for own in s.waiting if not own.stop]
        for own in marked:
            own.stop = True
        try:
            if state.generation is None:
                raise HermesError("session.interrupt: 실행 세대를 모릅니다.")
            await self._stop(profile, state.effective_id, s, state.generation)
        except BaseException:
            for own in marked:
                own.stop = False
            raise

    async def _stop(self, profile: str, session_id: str, s: _Session, generation: int) -> None:
        """한 세대에 한 번만 보낸다. 같은 세대의 다음 호출은 앞 호출의 결과를 같이 받고, 실패했으면 다시 보낼 수 있다."""
        if s.stopped is None or s.stopped[0] != generation:
            s.stopped = (generation, asyncio.ensure_future(self._runner.pool.rpc(
                profile, "session.interrupt", {"session_id": session_id, "execution_generation": generation})))
        sent = s.stopped
        try:
            await asyncio.shield(sent[1])
        except Exception:
            if s.stopped is sent:
                s.stopped = None
            raise

    async def _stop_started(self, profile: str, session_id: str, s: _Session, generation: int) -> None:
        try:
            await self._stop(profile, session_id, s, generation)
        except Exception as exc:  # noqa: BLE001 - 이미 끝난 차례일 수 있다
            log.warning("기다리던 차례를 시작 뒤 중단하지 못했습니다(%s).", type(exc).__name__)
