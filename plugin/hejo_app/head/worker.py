"""헤드 기억 작업기(`WorkerP` 구현): 작업 대기열 처리, 보호 장치(재시도 간격·시간당 상한·일시 정지),
정리 전용 Hermes 세션으로의 모델 호출, 다시 만들기·지난 대화 읽기·관리 끔 정리.

- 저장은 `MemoryStoreP`로만 한다(SQL 없음). 형제 모듈(scope·summarizer·consolidator)은 생성자 인자로 받는다.
- 모델 호출을 기다리는 동안 `mem.txn()`을 잡지 않는다. 동기 러너 메서드는 `asyncio.to_thread`로 부른다.
"""

from __future__ import annotations

import asyncio
import logging
import secrets
from dataclasses import replace
from datetime import datetime, timedelta
from typing import Any, Callable

from ..clock import Clock, format_ts, parse_ts
from ..constants import (
    HEAD_WAKE_TICK_SECONDS,
    HEAD_BACKFILL_TOPICS_PER_RUN,
    HEAD_JOB_MAX_ATTEMPTS,
    HEAD_MAINT_ROTATE_PERCENT,
    HEAD_MAINT_SESSION_TITLE,
    HEAD_MEMORY_GEN,
    HEAD_PAUSE_ON_RATE_LIMIT_MINUTES,
    HEAD_RETRY_BACKOFF_SECONDS,
    HEAD_SUMMARY_DEBOUNCE_SECONDS,
    HEAD_SUMMARY_INPUT_MAX_CHARS,
    HEAD_TURNS_PER_HOUR_MAX,
)
from ..runner import HermesAdmin, HermesError, HermesRunner, HermesUnavailable, SessionRef, TurnRequest
from .types import (
    JOB_BACKFILL,
    JOB_CONSOLIDATE,
    JOB_PURGE,
    JOB_QUEUED,
    JOB_REBUILD,
    JOB_RUNNING,
    JOB_SUMMARIZE,
    PAUSE_MEMORY_PROFILE_MISSING,
    PAUSE_RATE_LIMIT,
    STATUS_REMOVED,
    STATUSES,
    ZONE_OUT,
    ConsolidatorP,
    ConvMessage,
    FormatError,
    Job,
    MemorySource,
    MemoryStoreP,
    ModelError,
    ScopeP,
)

log = logging.getLogger("hejo_app")

_NOT_REMOVED = tuple(s for s in STATUSES if s != STATUS_REMOVED)
# 요율 제한으로 보는 오류 글의 표지(소문자로 비교)
_RATE_LIMIT_MARKS = ("429", "rate limit", "rate_limit", "usage limit", "quota", "overloaded", "요율", "한도")
# 작업을 대기로 되돌리는(시도 수를 쓰지 않는) 실패
_RELEASE_CODES = ("hermes_unavailable", "interrupted")


def _rate_limited(text: str | None) -> bool:
    low = (text or "").lower()
    return any(mark in low for mark in _RATE_LIMIT_MARKS)


def _error_code(text: str | None) -> str:
    return "rate_limit" if _rate_limited(text) else "hermes_error"


def _hour_key(now: datetime) -> str:
    return format_ts(now)[:13]  # UTC "YYYY-MM-DDTHH"


class Worker:
    """프로세스에 하나. 작업을 하나씩 처리한다."""

    def __init__(self, mem: MemoryStoreP, scope: ScopeP, runner: HermesRunner, summarizer: Any, *, clock: Clock,
                 consolidator: ConsolidatorP | None = None, poll_seconds: float = 2.0):
        self.mem = mem
        self.scope = scope
        self.runner = runner
        self.admin: HermesAdmin
        self.internal_conflicts: Callable[[], set[str]]
        self._fallback: tuple[int, str | None] | None = None
        self.summarizer = summarizer
        self.clock = clock
        self.consolidator = consolidator
        self.poll_seconds = poll_seconds
        self._task: asyncio.Task | None = None
        self._stop: asyncio.Event | None = None
        self._consolidate_job: str | None = None
        self._backfilled: set[str] = set()  # 이번 지난 대화 읽기에서 이미 등록한 주제(다시 시작하면 비고, 정리 위치로 이어 간다)
        # 먼저 말 걸기의 깨우기 틱(`remind.Reminders.tick`, 조립 때 넣는다). 정리 작업의 일시 정지·시간당 상한과 무관하다
        self.tick: Callable[[], Any] | None = None
        self._last_tick: datetime | None = None

    # -- 작업 등록 -----------------------------------------------------------------------------------------------------
    def notify(self, topic_id: str) -> None:
        try:
            if not self.scope.head():
                return
            not_before = format_ts(self.clock.now() + timedelta(seconds=HEAD_SUMMARY_DEBOUNCE_SECONDS))
            self.mem.enqueue(JOB_SUMMARIZE, topic_id, not_before=not_before)
        except Exception:  # 완료 처리에 영향을 주지 않는다
            log.exception("헤드 정리 작업 등록 실패")

    def request_rebuild(self, scope: str, topic_id: str | None, request_id: str, digest: str) -> Job:
        target = (topic_id or "") if scope == "topic" else scope
        return self.mem.enqueue(JOB_REBUILD, target, request_id=request_id, digest=digest)

    def request_purge(self, profile: str) -> Job:
        return self.mem.enqueue(JOB_PURGE, profile)

    def request_backfill(self) -> Job:
        return self.mem.enqueue(JOB_BACKFILL, "")

    # -- 상태 ----------------------------------------------------------------------------------------------------------
    @property
    def fallback_reason(self) -> str | None:
        if self._fallback and self._fallback[0] == self.mem.state().revision:
            return self._fallback[1]
        return None

    def _update_state(self, **fields: Any) -> None:
        with self.mem.txn():
            self.mem.save_state(replace(self.mem.state(), **fields))

    def _count_turn(self) -> None:
        key = _hour_key(self.clock.now())
        with self.mem.txn():
            s = self.mem.state()
            turns = s.hour_turns + 1 if s.hour_window == key else 1
            if turns > HEAD_TURNS_PER_HOUR_MAX:
                # 형식 재질문과 정리 시간의 모델 호출도 같은 상한을 쓴다.
                raise ModelError("interrupted")
            self.mem.save_state(replace(s, hour_window=key, hour_turns=turns))

    def _drop_session(self, session_id: str) -> None:
        """정리 세션 표시를 비운다(다음 턴에 새 세션). 그사이 바뀌었으면 두지 않는다."""
        with self.mem.txn():
            s = self.mem.state()
            if s.maint_session_id == session_id:
                self.mem.save_state(replace(s, maint_session_id=""))

    async def _profile_names(self) -> set[str]:
        return {p.name for p in await asyncio.to_thread(self.runner.list_profiles)}

    # -- 처리 ----------------------------------------------------------------------------------------------------------
    async def run_once(self) -> bool:
        if not self.scope.head():
            return False
        now = self.clock.now()
        state = self.mem.state()
        if state.paused_until:
            if parse_ts(state.paused_until) > now:
                return False
            self._update_state(paused_until=None, pause_reason=None)
            state = self.mem.state()
        if state.pause_reason == PAUSE_MEMORY_PROFILE_MISSING:
            try:
                names = await self._profile_names()
            except (HermesUnavailable, HermesError):
                return False
            if self.scope.memory_profile() not in names:
                return False
            self._update_state(paused_until=None, pause_reason=None)
            state = self.mem.state()
        if state.hour_window == _hour_key(now) and state.hour_turns >= HEAD_TURNS_PER_HOUR_MAX:
            return False
        job = self.mem.claim()
        if job is None:
            return False
        await self._handle(job)
        return True

    async def drain(self, limit: int = 100) -> int:
        done = 0
        while done < limit and await self.run_once():
            done += 1
        return done

    async def _handle(self, job: Job) -> None:
        try:
            if job.kind == JOB_SUMMARIZE:
                await self._summarize(job)
            elif job.kind == JOB_REBUILD:
                self._rebuild(job)
            elif job.kind == JOB_BACKFILL:
                self._backfill(job)
            elif job.kind == JOB_PURGE:
                self._purge(job)
            elif job.kind == JOB_CONSOLIDATE:
                await self._consolidate(job)
            else:
                self.mem.fail(job.id, "unknown_kind")
        except ModelError as exc:
            self._on_failure(job, exc.code)
        except FormatError:
            self._on_failure(job, "format")
        except Exception:
            log.exception("헤드 작업 처리 실패(%s)", job.kind)
            self._on_failure(job, "internal")

    def _on_failure(self, job: Job, code: str) -> None:
        """실패 처리. 어느 실패에서도 정리 위치는 움직이지 않는다."""
        mem = self.mem
        if code in _RELEASE_CODES:
            mem.release(job.id)
        elif code == PAUSE_RATE_LIMIT:
            until = format_ts(self.clock.now() + timedelta(minutes=HEAD_PAUSE_ON_RATE_LIMIT_MINUTES))
            with mem.txn():
                mem.release(job.id)
                mem.save_state(replace(mem.state(), paused_until=until, pause_reason=PAUSE_RATE_LIMIT))
        elif code == PAUSE_MEMORY_PROFILE_MISSING:
            with mem.txn():
                mem.release(job.id)
                mem.save_state(replace(mem.state(), paused_until=None, pause_reason=PAUSE_MEMORY_PROFILE_MISSING,
                                       maint_session_id=""))
        elif job.attempts >= HEAD_JOB_MAX_ATTEMPTS:
            mem.fail(job.id, code)
        else:
            wait = HEAD_RETRY_BACKOFF_SECONDS[min(max(job.attempts, 1), len(HEAD_RETRY_BACKOFF_SECONDS)) - 1]
            mem.retry(job.id, code, format_ts(self.clock.now() + timedelta(seconds=wait)))

    # -- 정리(summarize) -----------------------------------------------------------------------------------------------
    async def _summarize(self, job: Job) -> None:
        mem, scope = self.mem, self.scope
        topic = mem.topic(job.target)
        if topic is None:
            mem.finish(job.id)
            return
        msgs = mem.messages(topic.id, after_seq=mem.cursor(topic.id))
        if not msgs:
            mem.finish(job.id)
            return
        inside = {m.id for m in scope.filter(msgs)}
        read: list[ConvMessage] = []   # 이번에 읽은 글(범위 밖 포함)
        batch: list[ConvMessage] = []  # 그 가운데 모델에 넣는 범위 안 글
        total = 0
        for m in msgs:
            if m.id in inside:
                size = len(m.text)
                if batch and total + size > HEAD_SUMMARY_INPUT_MAX_CHARS:
                    break
                if size > HEAD_SUMMARY_INPUT_MAX_CHARS:
                    m = replace(m, text=m.text[:HEAD_SUMMARY_INPUT_MAX_CHARS])
                    size = HEAD_SUMMARY_INPUT_MAX_CHARS
                batch.append(m)
                total += size
            read.append(m)
        rest = len(read) < len(msgs)
        end_seq = read[-1].seq
        if not batch:
            with mem.txn():
                mem.set_cursor(topic.id, end_seq)
                mem.finish(job.id)
            return

        prompt = self.summarizer.prompt(topic, batch)
        reply = await self.call_model(prompt)
        try:
            ops = self.summarizer.parse(reply)
        except FormatError:
            if mem.topic(topic.id) is None:
                mem.finish(job.id)
                return
            retry = await self.call_model(self.summarizer.RETRY_PROMPT, previous_prompt=prompt)
            ops = self.summarizer.parse(retry)  # 두 번째 FormatError는 실패("format")

        source = MemorySource(topic.id, batch[0].seq, batch[-1].seq, scope.source_profiles(batch))
        with mem.txn():
            if mem.topic(topic.id) is None:
                mem.finish(job.id)
                return
            self.summarizer.apply(topic, ops, source)
            mem.set_cursor(topic.id, end_seq)
            mem.save_state(replace(mem.state(), last_summary_at=format_ts(self.clock.now())))
            if rest:
                mem.enqueue(JOB_SUMMARIZE, topic.id)
            mem.finish(job.id, {"seq_to": end_seq})

    # -- 다시 만들기·지난 대화 읽기·관리 끔 -----------------------------------------------------------------------------
    def _rebuild_topic(self, topic_id: str, *, enqueue: bool = True) -> None:
        """사용자 확인 항목과 지운 표시, 헤드가 개발 기억 구역에서 뺀 항목(`out`)은 남기고 나머지를 지운 뒤 처음부터 다시 정리한다.
        뺀 항목이라도 출처에 관리를 끈 직원이 있으면 나머지와 같다. `enqueue`가 거짓이면 정리 위치만 되돌리고 정리 작업은
        부르는 쪽이 지난 대화 읽기(한 번에 정해진 주제 수)로 등록한다."""
        mem = self.mem
        with mem.txn():
            for item in mem.items(topic_id=topic_id, statuses=_NOT_REMOVED):
                taken_out = item.zone == ZONE_OUT and self.scope.visible(item, mem.sources(item.id))
                if not (item.user_confirmed or taken_out):
                    mem.delete(item.id)
            mem.reset_cursors(topic_id)
            if enqueue:
                mem.enqueue(JOB_SUMMARIZE, topic_id)

    def _rebuild(self, job: Job) -> None:
        mem = self.mem
        if job.target == "all":
            topics = [t.id for t in mem.topics()]
        elif job.target == "outdated":
            topics = []
            for item in mem.items(statuses=_NOT_REMOVED):
                if item.gen < HEAD_MEMORY_GEN and item.topic_id and item.topic_id not in topics:
                    topics.append(item.topic_id)
        else:
            topics = [job.target] if mem.topic(job.target) is not None else []
        # 여러 주제를 다시 만들 때는 한꺼번에 등록하지 않고 지난 대화 읽기 작업 하나로 넘긴다(REQ-HEAD-10.AC-02: 한 번에
        # HEAD_BACKFILL_TOPICS_PER_RUN 주제, 다시 시작해도 정리 위치로 이어진다).
        batched = job.target in ("all", "outdated")
        with mem.txn():
            for tid in topics:
                self._rebuild_topic(tid, enqueue=not batched)
            if batched and topics:
                mem.enqueue(JOB_BACKFILL, "")
            mem.finish(job.id, {"topics": len(topics)})

    def _backfill(self, job: Job) -> None:
        mem = self.mem
        lagging = [t.id for t in mem.topics()
                   if t.id not in self._backfilled and mem.cursor(t.id) < mem.max_seq(t.id)]
        now_batch, rest = lagging[:HEAD_BACKFILL_TOPICS_PER_RUN], lagging[HEAD_BACKFILL_TOPICS_PER_RUN:]
        with mem.txn():
            for tid in now_batch:
                mem.enqueue(JOB_SUMMARIZE, tid)
            if rest:
                mem.enqueue(JOB_BACKFILL, "")
            mem.finish(job.id, {"topics": len(now_batch), "remaining": len(rest)})
        if rest:
            self._backfilled.update(now_batch)
        else:
            self._backfilled.clear()

    def _purge(self, job: Job) -> None:
        mem = self.mem
        plan = self.scope.purge_plan(job.target)
        with mem.txn():
            deleted = 0
            for memory_id in plan.delete_ids:
                if mem.get(memory_id) is not None:
                    mem.delete(memory_id)
                    deleted += 1
            for tid in plan.rebuild_topics:
                self._rebuild_topic(tid)
            mem.finish(job.id, {"deleted": deleted, "topics": len(plan.rebuild_topics)})

    async def _consolidate(self, job: Job) -> None:
        if self.consolidator is None:
            self.mem.finish(job.id)
            return
        report = await self.consolidator.run()
        self.mem.finish(job.id, {"run_id": report.get("run_id"), "changes": len(report.get("changes") or [])})

    # -- 모델 호출 -----------------------------------------------------------------------------------------------------
    async def call_model(self, prompt: str, *, previous_prompt: str | None = None) -> str:
        """정리 담당 프로필의 정리 전용 세션에 물음 한 건을 보내고 답 글자를 돌려준다. 실패는 `ModelError`."""
        if not self.scope.head():
            raise ModelError("memory_profile_missing")
        epoch = self.scope.approval_epoch

        def check_scope() -> None:
            # 지정이나 관리 범위가 바뀐 뒤에는 이전 물음을 보내거나 그 답을 저장하지 않는다.
            if self.scope.approval_epoch != epoch:
                raise ModelError("interrupted")

        try:
            names = await self._profile_names()
        except HermesUnavailable:
            raise ModelError("hermes_unavailable") from None
        except HermesError as exc:
            raise ModelError(_error_code(str(exc))) from None
        check_scope()
        profile, reason = await asyncio.to_thread(
            self.scope.resolve_maintenance, self.admin, names, self.internal_conflicts())
        check_scope()
        state = self.mem.state()
        self._fallback = (state.revision, reason)
        if not profile:
            raise ModelError("memory_profile_missing")

        # 같은 이름으로 다시 만든 프로필에는 이전 세션이 없다.
        session_id = state.maint_session_id if state.maint_profile == profile and profile in names else ""
        if not session_id:
            if state.maint_session_id:
                self._drop_session(state.maint_session_id)  # 새 세션을 못 열어도 이전 소유자의 세션은 폐기
            if previous_prompt:
                prompt += "\n\n" + previous_prompt
            try:
                opened = await asyncio.to_thread(
                    lambda: self.runner.open_session(profile, idempotency_key="hejo-head-maint-" + secrets.token_hex(8),
                                                     title=HEAD_MAINT_SESSION_TITLE))
            except HermesUnavailable:
                raise ModelError("hermes_unavailable") from None
            except HermesError as exc:
                raise ModelError(_error_code(str(exc))) from None
            session_id = opened.hermes_session_id
            check_scope()
            self._update_state(maint_profile=profile, maint_session_id=session_id)
        self._count_turn()

        ref = SessionRef(profile, session_id)
        request = TurnRequest(session=ref, delivery_id="head-maint-" + secrets.token_hex(8), text=prompt)
        chunks: list[str] = []
        tool_used = False
        rotate = False
        done: dict[str, Any] | None = None

        def over(used: Any, limit: Any) -> bool:
            return isinstance(used, int) and isinstance(limit, int) and limit > 0 and used * 100 > limit * HEAD_MAINT_ROTATE_PERCENT

        stream = self.runner.run_turn(request)
        try:
            async for ev in stream:
                kind = ev.get("type")
                if kind == "delta":
                    chunks.append(str(ev.get("text", "")))
                elif kind == "approval":
                    await asyncio.to_thread(self.runner.respond_approval, ref, str(ev.get("request_id", "")), "deny")
                elif kind == "question":
                    answers = {str(q.get("qid")): None for q in ev.get("questions") or []}
                    await asyncio.to_thread(self.runner.answer_question, ref, str(ev.get("request_id", "")), answers)
                elif kind == "activity":
                    if ev.get("kind") == "tool":
                        tool_used = True
                elif kind == "usage":
                    rotate = rotate or over(ev.get("used"), ev.get("limit"))
                elif kind == "completed":
                    usage = ev.get("usage") or {}
                    rotate = rotate or over(usage.get("used"), usage.get("limit"))
                    done = ev
                    break
        except HermesUnavailable:
            raise ModelError("hermes_unavailable") from None
        except HermesError as exc:
            code = _error_code(str(exc))
            if code == "hermes_error":  # 세션이 Hermes에서 사라졌을 수 있다. 다음에 새로 연다
                rotate = True
            raise ModelError(code) from None
        finally:
            aclose = getattr(stream, "aclose", None)
            if aclose is not None:
                await aclose()
            if rotate:
                self._drop_session(session_id)

        check_scope()
        if done is None:
            raise ModelError("hermes_error")
        status = done.get("status")
        if status == "complete":
            if tool_used:
                raise ModelError("tool_use")
            return str(done.get("text") or "") or "".join(chunks)
        if status == "interrupted":
            raise ModelError("interrupted")
        raise ModelError(_error_code(str(done.get("error") or "")))

    # -- 주기 처리 -----------------------------------------------------------------------------------------------------
    def _maybe_consolidate(self) -> None:
        if self.consolidator is None or not self.consolidator.due():
            return
        if self._consolidate_job:
            job = self.mem.job(self._consolidate_job)
            if job is not None and job.state in (JOB_QUEUED, JOB_RUNNING):
                return
        self._consolidate_job = self.mem.enqueue(JOB_CONSOLIDATE, "").id

    def maybe_tick(self) -> None:
        """마지막 틱에서 `HEAD_WAKE_TICK_SECONDS`가 지났으면 깨우기 틱을 한 번 돈다. 틱의 실패는 기록만 한다(루프를 죽이지 않는다)."""
        if self.tick is None:
            return
        now = self.clock.now()
        if self._last_tick is not None and (now - self._last_tick).total_seconds() < HEAD_WAKE_TICK_SECONDS:
            return
        self._last_tick = now
        try:
            self.tick()
        except Exception as exc:  # noqa: BLE001 - 본문·설정을 로그에 남기지 않는다
            log.warning("먼저 말 걸기 틱 실패: %s", type(exc).__name__)

    async def _loop(self) -> None:
        assert self._stop is not None
        while not self._stop.is_set():
            self.maybe_tick()
            try:
                self._maybe_consolidate()
                await self.drain()
            except Exception:
                log.exception("헤드 작업기 주기 처리 실패")
            try:
                await asyncio.wait_for(self._stop.wait(), self.poll_seconds)
            except asyncio.TimeoutError:
                pass

    def start(self) -> None:
        """이벤트 루프 안에서 부른다. 실행 중으로 남은 작업을 대기로 돌리고 주기 처리를 시작한다."""
        if self._task is not None and not self._task.done():
            return
        try:
            self.mem.requeue_running()
        except Exception:
            log.exception("헤드 작업 되돌리기 실패")
        self._stop = asyncio.Event()
        self._task = asyncio.get_running_loop().create_task(self._loop())

    async def stop(self) -> None:
        task, self._task = self._task, None
        if task is None:
            return
        if self._stop is not None:
            self._stop.set()
        task.cancel()  # 모델 호출 중이면 끊는다(실행 중 작업은 다음 시작 때 대기로 돌아간다)
        try:
            await task
        except asyncio.CancelledError:
            pass
