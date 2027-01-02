"""Hermes가 실행하는 차례의 임자를 정하고, HEJO가 듣지 않는 차례를 넘긴다(계약 2절 **자동 차례**).

추정하지 않고 Hermes의 기록만 본다(계약 1.5절 **대기 목록과 대화 기록**). 임자는 대기 목록의 행이 정하고, 행을 못 본 차례의 이벤트는
행이 올 때까지 모아 둔다. 듣지 못한 구간은 다시 붙을 때 받은 스냅숏 하나로 맞춘다(`_sync`).
`GatewayPool.on_event`가 연결 스레드에서 턴의 수신 콜백보다 먼저 이벤트를 준다. `Buffer`를 빼면 모든 상태를 그 스레드에서만 만진다.
"""

from __future__ import annotations

import asyncio
import logging
import math
import threading
import time
from concurrent.futures import Future
from dataclasses import dataclass, field
from typing import Any, AsyncIterator, NamedTuple

from .constants import FOLLOW_UP_WATCH_HOURS
from .gateway_frames import FrameTranslator
from .hermes_gateway import SessionState
from .joined_turns import hejo_delivery, join
from .runner import AutoTurn, HermesError, SessionRef, TurnEvent

RECOVERY_SECONDS = 300.0  # 끊긴 뒤 이만큼 잇지 못하면 열린 자동 차례를 오류로 닫는다(감시의 가장 긴 대기 30초보다 넉넉히 길게)
SUMMARIES = ("[CONTEXT COMPACTION", "[CONTEXT SUMMARY]", "[PRIOR CONTEXT")  # 압축이 만든 요약의 머리말. 기록에는 다른 표시가 없다
LOST = "Hermes가 스스로 시작한 차례의 끝을 받지 못했습니다."

log = logging.getLogger("hejo_app")


def _by_id(rows: Any, key: str) -> dict[str, dict[str, Any]]:
    """행 목록을 번호로 찾게 한다. 모양이 다른 행은 없는 것으로 본다."""
    rows = rows if isinstance(rows, list) else []
    return {row[key]: row for row in rows if isinstance(row, dict) and isinstance(row.get(key), str) and row[key]}


def pending_rows(source: dict[str, Any]) -> dict[str, dict[str, Any]]:
    """`session.info`나 스냅숏의 대기 목록: 접수번호 → 행."""
    return _by_id(source.get("pending"), "admission_id")


def lost(row: dict[str, Any]) -> bool:
    """결과 모름으로 줄을 막은 접수인가. 자동 접수는 Hermes가 정리하므로 세지 않는다."""
    return row.get("status") == "unknown" and row.get("automation") is not True


class Finished(NamedTuple):
    """대화 기록에서 읽은 끝난 차례. `delivery`도 `auto`도 없으면 다른 화면에서 친 글이다."""

    key: str                  # 차례를 시작한 행의 번호. 자동 차례는 대기 목록의 `input_id`, 나머지는 접수번호다
    delivery: str | None      # HEJO 질문이면 그 전달 id
    auto: bool
    after: str | None         # 바로 앞 HEJO 전달 id
    text: str = ""            # 최종 글
    status: str = "error"     # `complete`·`interrupted`. 최종 글을 찾지 못했으면 `error`
    at: float | None = None   # 끝난 시각(epoch 초)


def finished_turns(snapshot: dict[str, Any]) -> list[Finished]:
    """스냅숏의 대화 기록에서 끝난 차례를 순서대로 뽑는다(순수 함수). 대기 목록에서 아직 도는 차례는 뺀다."""
    turns: list[Finished] = []
    last, messages = None, snapshot.get("messages")
    for row in messages if isinstance(messages, list) else []:
        meta = row.get("display_metadata") if isinstance(row, dict) else None
        meta = meta if isinstance(meta, dict) else {}
        if not isinstance(row, dict) or meta.get("model_only"):  # 압축이 만든 사본이다. 원래 행이 따로 있다
            continue
        kind, key = row.get("display_kind"), row.get("message_id")
        if row.get("role") == "user" and isinstance(key, str) and key:  # 번호가 없으면 도는 차례에 끼워 넣은 글이다
            joined = meta.get("submission_ids")  # 묶음 차례의 질문들. 임자는 마지막 HEJO 질문이다
            asked = joined if isinstance(joined, list) else [meta.get("submission_id")]
            delivery = next(filter(None, map(hejo_delivery, reversed(asked))), None)
            turns.append(Finished(key, delivery, delivery is None and bool(kind), last))
            last = delivery or last
        elif row.get("role") == "assistant" and turns and not str(row.get("content")).startswith(SUMMARIES):
            # 숨긴 행은 답이 아니다. 중단된 차례는 답을 쓰기 전이면 숨긴 빈 행에 `interrupted`만 남긴다.
            text, at, reason = row.get("content"), row.get("timestamp"), row.get("finish_reason")
            text = text if reason != "tool_calls" and kind not in ("hidden", "failed_turn") and isinstance(text, str) else ""
            status = "interrupted" if reason == "interrupted" else "complete" if text.strip() else "error"
            at = at if type(at) is int or type(at) is float and math.isfinite(at) else None
            turns[-1] = turns[-1]._replace(text=text, status=status, at=at)
    running = [row for row in pending_rows(snapshot).values() if row.get("status") != "queued"]
    admissions = {row["admission_id"] for row in running}
    inputs = {row["input_id"] for row in running if isinstance(row.get("input_id"), str)}
    return [turn for turn in turns if turn.key not in (inputs if turn.auto else admissions) and turn.delivery not in inputs]


class Feed:
    """한 차례의 Hermes 이벤트를 `TurnEvent`로 바꾼다(`run_turn`과 자동 차례 공용). 허락·질문은 다시 붙어도 한 번만 낸다."""

    def __init__(self, runner: Any, profile: str, stored: str) -> None:
        self._runner, self._session = runner, (profile, stored)
        self._translator = FrameTranslator(answered=lambda prompt_id: runner._was_answered(profile, stored, prompt_id))  # noqa: SLF001
        self._requests: dict[str, bool] = {}  # 낸 허락·질문 → 아직 열려 있는가

    def take(self, params: dict[str, Any]) -> list[TurnEvent]:
        kind, payload = str(params.get("type")), params.get("payload")
        payload = payload if isinstance(payload, dict) else {}
        prompt, asking = payload.get("prompt_id"), kind in ("approval.request", "clarify.request")
        if asking:
            self._runner._remember_prompt(*self._session, payload)  # noqa: SLF001 - 같은 어댑터의 두 부분이다
            if prompt in self._requests:
                return []
        if prompt and (asking or kind in ("approval.settled", "clarify.settled")):
            self._requests[prompt] = asking
        events = self._translator.translate({"method": "event", "params": params})
        for event in events:
            if event["type"] == "approval":
                from .head.vault_payment import requires_payment_confirmation
                if requires_payment_confirmation(payload):
                    event["surface"] = "vault-payment"
        return events

    def missed(self, snapshot: dict[str, Any]) -> list[TurnEvent]:
        """듣지 못한 사이 풀린 요청과 새로 뜬 요청. 이 차례가 돌고 있을 때의 스냅숏으로, 다시 붙은 뒤의 이벤트를 `take`하기 전에 부른다."""
        prompts = _by_id(snapshot.get("prompts"), "prompt_id")
        gone = [key for key, is_open in self._requests.items() if is_open and key not in prompts]
        frames = [{"type": "approval.settled", "payload": {"prompt_id": key}} for key in gone]
        frames += [{"type": f"{row.get('kind')}.request", "payload": row} for row in prompts.values()]
        return [event for params in frames for event in self.take(params)]


class Buffer:
    """연결 스레드가 넣고 다른 이벤트 루프가 읽는다. 읽기가 늦게 시작돼도 처음부터 모두 준다. 첫 완료 뒤의 것은 버린다."""

    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._items: list[TurnEvent] = []
        self._more: Future = Future()  # 다음 이벤트가 오면 끝난다

    def put(self, event: TurnEvent) -> None:
        with self._lock:
            if self._items and self._items[-1]["type"] == "completed":
                return
            self._items.append(event)
            more, self._more = self._more, Future()
        if more.set_running_or_notify_cancel():  # 읽던 쪽이 그만뒀으면 거짓이다
            more.set_result(None)

    def end(self, status: str = "error", text: str = "", error: str | None = None) -> None:
        self.put({"type": "completed", "status": status, "text": text, "error": error, "usage": None, "tokens": None})

    async def events(self) -> AsyncIterator[TurnEvent]:
        sent = 0
        while True:
            with self._lock:
                items, more = self._items[sent:], self._more
            for event in items:
                yield event
                if event["type"] == "completed":
                    return
            sent += len(items)
            await asyncio.wrap_future(more)


@dataclass(eq=False)
class Submission:
    """`run_turn` 하나가 듣는 접수."""

    delivery: str
    admission: str | None = None  # 영수증이나 대기 목록의 행을 보기 전에는 모른다
    stop: bool = False            # 영수증을 받으면 바로 취소한다
    stopped: bool = False         # 중단에 성공했다. 화면에서는 이미 끝난 전달이다
    heard: bool = True            # `run_turn`이 아직 듣고 있다


@dataclass(eq=False)
class _Open:
    """넘긴 차례."""

    admission: str
    input_id: str | None
    feed: Feed
    buffer: Buffer


@dataclass(eq=False)
class Session:
    ref: SessionRef
    issued: dict[str, Submission] = field(default_factory=dict)    # 이 프로세스가 내거나 이어 들은 전달 id → 접수
    rows: dict[str, dict[str, Any]] = field(default_factory=dict)  # 마지막 대기 목록
    early: dict[str, list[tuple]] = field(default_factory=dict)    # 지금 돌지만 임자를 모르는 차례의 (이벤트, 토큰)
    held: list[tuple] | None = None  # 듣지 못한 구간을 맞출 때까지 미룬 (이벤트, 토큰). 그런 구간이 없으면 `None`
    past: set[str] = field(default_factory=set)  # 임자를 정했거나 시작 전에 끝난 접수. 다시 열지 않는다
    last: str | None = None     # 마지막으로 시작된 HEJO 전달
    handled_inputs: set[str] = field(default_factory=set)  # 차례를 넘겼거나 중단이 확인된 자동 입력 번호
    open: _Open | None = None
    sent: dict[tuple, asyncio.Future] = field(default_factory=dict)  # 보낸 중단·취소와 그 응답

    def queued(self, delivery: str) -> str | None:
        """대기 목록에서 아직 시작하지 않은 그 전달의 접수번호."""
        return next((key for key, row in self.rows.items() if row.get("input_id") == delivery and row.get("status") == "queued"), None)


class AutoTurns:
    """`GatewayRunner`가 하나를 가진다."""

    def __init__(self, runner: Any) -> None:
        self._runner = runner
        self._sessions: dict[tuple[str, str], Session] = {}

    def session(self, profile: str, stored: str) -> Session:
        return self._sessions.setdefault((profile, stored), Session(SessionRef(profile, stored)))

    # -- 이벤트 ----------------------------------------------------------------------------------------------------
    def on_event(self, profile: str, stored: str, params: dict[str, Any]) -> None:
        s, kind = self.session(profile, stored), params.get("type")
        if kind == "_disconnected":
            s.held = [] if s.held is None else s.held
            if s.open is not None:
                asyncio.get_running_loop().call_later(RECOVERY_SECONDS, self._expire, s, s.held)
        elif kind == "_recovered":
            self._sync(s, params["payload"])
        else:
            # 끝값은 도착한 순서로 바로 잰다. 다음 턴의 시작값이 된다.
            item = params, self._runner._settle(stored, params) if kind == "message.complete" else None  # noqa: SLF001
            if s.held is None:
                self._route(s, *item)
            else:
                s.held.append(item)

    def _route(self, s: Session, params: dict[str, Any], tokens: int | None) -> None:
        payload = params.get("payload") if isinstance(params.get("payload"), dict) else {}
        admission, done = params.get("admission_id"), params.get("type") == "message.complete"
        if params.get("type") == "session.info":
            if isinstance(payload.get("pending"), list):
                s.rows = pending_rows(payload)
                for key, row in s.rows.items():
                    if key not in s.past and (key in s.early or row.get("status") == "started"):
                        self._decide(s, key)
        elif s.open is not None and admission in (None, "", s.open.admission):
            turn = s.open
            for event in turn.feed.take(params):
                if event["type"] == "completed":
                    event, s.open = {**event, "tokens": tokens}, None
                turn.buffer.put(event)
        elif admission and admission not in s.past:
            row = s.rows.get(admission, {})
            if done and payload.get("status") is None:  # 줄에서 취소된 접수다. 돈 적이 없다
                s.past.add(admission)
            elif row.get("steering") is not True and (
                params.get("type") == "message.start" or admission in s.early or row.get("status") == "started"
            ):
                s.early = {admission: [*s.early.get(admission, []), (params, tokens)]}
                self._decide(s, admission)
        if done and admission in s.past:
            s.rows.pop(admission, None)  # 이 행을 뺀 목록은 나중에 온다

    def _decide(self, s: Session, admission: str) -> None:
        """시작된 것을 안 접수의 임자를 정하고 모아 둔 이벤트를 흘린다. 행을 아직 못 봤으면 다음 이벤트나 목록 때 다시 본다."""
        row = s.rows.get(admission, {})
        if row.get("steering") is True:  # 끼워 넣은 접수는 실행 중인 차례의 임자를 바꾸지 않는다.
            s.early.pop(admission, None)
            return
        own = next((o for o in s.issued.values() if admission == o.admission or o.delivery == row.get("input_id")), None)
        if not row and own is None:
            return
        if row.get("status") != "started" and not any(params.get("type") == "message.start" for params, _ in s.early.get(admission, [])):
            return
        asked = own.delivery if own is not None else hejo_delivery(row.get("input_id"))
        automatic = asked is None and row.get("automation") is True
        raw_input = row.get("input_id")
        input_id = raw_input if automatic and isinstance(raw_input, str) and raw_input else None
        s.past.add(admission)
        if input_id in s.handled_inputs:
            s.early.pop(admission, None)
            return
        self._lost(s)  # 차례는 하나씩 돈다: 다음 차례가 시작됐으면 열려 있던 차례는 끝났다
        s.last = asked or s.last
        if own is not None:
            own.admission = admission
        elif automatic:  # HEJO 질문의 답은 `run_turn`만 듣는다. 듣는 쪽이 없어도 넘기지 않는다
            s.open = _Open(admission, input_id, Feed(self._runner, s.ref.profile, s.ref.hermes_session_id),
                           self._hand(s, s.last, None, admission, input_id))
        for item in s.early.pop(admission, []):
            self._route(s, *item)

    def _hand(self, s: Session, after: str | None, at: float | None, admission: str | None = None,
              input_id: str | None = None) -> Buffer:
        """차례를 넘기고 그 이벤트를 넣을 곳을 돌려준다. 받는 쪽이 없으면 읽히지 않을 뿐이다."""
        buffer, listener = Buffer(), self._runner.auto_turn_listener
        if input_id is not None:
            s.handled_inputs.add(input_id)
        try:
            if listener is not None:
                listener(AutoTurn(s.ref, after, buffer.events(), at, admission, input_id))
        except Exception as exc:  # noqa: BLE001 - 받는 쪽의 결함이 연결과 다른 턴을 막지 않게 한다
            log.warning("자동 차례를 넘기지 못했습니다(%s).", type(exc).__name__)
        return buffer

    def _expire(self, s: Session, held: list[tuple]) -> None:
        """같은 끊김이 아직 이어지면 열린 차례를 닫고 못 본 차례로 되돌린다. 다시 붙으면 그 답이 새 차례로 온다."""
        turn = s.open
        if s.held is held and turn is not None:
            s.past.discard(turn.admission)
            if turn.input_id is not None:
                s.handled_inputs.discard(turn.input_id)
            self._lost(s)

    def _lost(self, s: Session) -> None:
        turn, s.open = s.open, None
        if turn is not None:
            self._runner._forget_start(s.ref.hermes_session_id)  # noqa: SLF001 - 이 차례의 끝값을 모른다
            turn.buffer.end(error=LOST)

    # -- 다시 맞추기 -------------------------------------------------------------------------------------------------
    def _sync(self, s: Session, payload: dict[str, Any]) -> None:
        """듣지 못한 구간을 맞춘다: 끝난 차례를 재생이나 대화 기록으로 넘기고, 스냅숏으로 지금 도는 차례와 열린 요청을 맞춘 뒤, 스냅숏보다
        새로운 이벤트를 흘린다. 스냅숏이 없으면 이 세션을 더 듣지 않는다."""
        held, s.held, snapshot, before = s.held or [], None, payload.get("snapshot") or {}, s.open
        rows, epoch, last = _by_id(join(snapshot.get("pending"))[0], "admission_id"), snapshot.get("replay_epoch"), snapshot.get("last_sequence") or 0
        running = [admission for admission, row in rows.items() if row.get("status") == "started" and row.get("steering") is not True]
        newer = [item for item in held if snapshot and item[0].get("replay_epoch") == epoch and (item[0].get("seq") or 0) > last]
        if payload.get("replayed") or not snapshot:
            for item in held[:len(held) - len(newer)]:
                self._route(s, *item)
        else:  # 앞의 이벤트는 스냅숏에 이미 담겨 있다
            self._runner._forget_start(s.ref.hermes_session_id)  # noqa: SLF001 - 놓친 차례가 쓴 양을 모른다
            s.early = {}
            self._fill(s, snapshot, running)
        s.rows = rows
        for admission in running:
            if admission in s.past:
                s.last = hejo_delivery(rows[admission].get("input_id")) or s.last
            else:
                self._decide(s, admission)
        for event in s.open.feed.missed(snapshot) if snapshot and s.open is not None else ():
            s.open.buffer.put(event)
        for item in newer:
            self._route(s, *item)
        if before is not None and s.open is before and before.admission not in running:
            self._lost(s)  # 놓친 이벤트를 모두 받았는데 끝이 없다

    def _fill(self, s: Session, snapshot: dict[str, Any], running: list[str]) -> None:
        """대화 기록에서 못 본 사이 끝난 차례를 찾는다. 열려 있던 차례는 자기 답으로 닫고 나머지 자동 차례는 끝난 순서대로 넘긴다."""
        turns, turn = finished_turns(snapshot), s.open
        s.last = (turns[-1].delivery or turns[-1].after) if turns else None
        open_input = turn.input_id if turn is not None and turn.admission not in running else None
        oldest = time.time() - FOLLOW_UP_WATCH_HOURS * 3600
        records: dict[str, Finished] = {}
        conflicts: set[str] = set()
        stopped: set[str] = set()
        for record in turns:
            if not record.auto or record.at is None or record.at < oldest:
                continue
            if record.key in s.handled_inputs and record.key != open_input:
                continue
            if record.status == "interrupted":
                stopped.add(record.key)
            if records.setdefault(record.key, record) != record:
                conflicts.add(record.key)
        if turn is not None and turn.admission not in running:
            mine = records.pop(open_input, None) if open_input is not None else None
            if mine is not None and mine.key not in conflicts and mine.status != "error":
                s.open = None
                turn.buffer.end(mine.status, mine.text)
            else:
                self._lost(s)
        s.handled_inputs.update(stopped)
        for record in sorted(records.values(), key=lambda item: item.at):
            if record.key not in conflicts and record.status == "complete":
                self._hand(s, record.after, record.at, input_id=record.key).end(record.status, record.text)

    # -- 중단 ------------------------------------------------------------------------------------------------------
    async def interrupt(self, profile: str, stored: str, state: SessionState) -> None:
        """도는 차례를 멈추고 줄 선 내 접수를 취소한다. 영수증을 기다리는 접수는 받자마자 취소한다. 실패하면 그 표시를 되돌린다.
        도는 차례가 없으면 `session.interrupt`는 아무것도 하지 않는다. 취소를 먼저 보내 그 사이 다음 차례가 시작되지 않게 한다."""
        if state.generation is None:
            raise HermesError("session.interrupt: 실행 세대를 모릅니다.")
        s = self.session(profile, stored)
        heard = [own for own in s.issued.values() if own.heard]
        for own in heard:  # 영수증을 잃었어도 줄에 보이면 취소를 확인해야 한다
            own.admission = own.admission or s.queued(own.delivery)
        queued = [own for own in heard if own.admission not in s.past]
        marked = [own for own in queued if own.admission is None and not own.stop]
        for own in marked:
            own.stop = True
        calls = [self.once(profile, stored, "prompt.cancel", session_id=state.effective_id, admission_id=own.admission)
                 for own in queued if own.admission is not None]
        calls.append(self.once(profile, stored, "session.interrupt", replay_epoch=state.replay_epoch,
                               session_id=state.effective_id, execution_generation=state.generation))
        for result in await asyncio.gather(*calls, return_exceptions=True):  # 하나가 실패해도 나머지는 멈춘다
            if isinstance(result, BaseException):
                for own in marked:
                    own.stop = False
                raise result
        for own in heard:
            own.stopped = True

    async def once(self, profile: str, stored: str, method: str, *, replay_epoch: str | None = None, **params: Any) -> Any:
        """같은 요청은 한 번만 보낸다. 다음 호출은 앞 호출의 결과를 같이 받고, 실패했으면 다시 보낼 수 있다."""
        sent, key = self.session(profile, stored).sent, (method, replay_epoch, *params.values())
        call = sent[key] = sent.get(key) or asyncio.ensure_future(self._runner.pool.rpc(profile, method, params))
        try:
            return await asyncio.shield(call)
        except Exception:
            if sent.get(key) is call:
                del sent[key]
            raise
