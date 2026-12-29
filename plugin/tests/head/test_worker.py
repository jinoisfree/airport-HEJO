"""헤드 기억 작업기(`head.worker.Worker`): 대기열·합치기·보호 장치·정리 전용 세션·다시 만들기·지난 대화 읽기·관리 끔."""

from __future__ import annotations

import asyncio
import json
from dataclasses import replace

import pytest

from fake_hermes import Approval, Complete, Delta, FakeHermes, Gate, Question, Raise, ToolStart, Usage, Wait
from harness import async_test
from hejo_app.head.api_ops import HeadApi
from hejo_app.head.consolidate import Consolidator
from hejo_app.head.scope import Scope
from hejo_app.head.search import Search
from hejo_app.head.summarizer import Summarizer
from hejo_app.head.tool import HeadOps
from hejo_app.head.types import (
    JOB_CONSOLIDATE,
    JOB_REBUILD,
    JOB_SUMMARIZE,
    KIND_DECISION,
    KIND_OPEN_ITEM,
    KIND_TOPIC_SUMMARY,
    KIND_USER_FACT,
    PAUSE_HERMES_UNAVAILABLE,
    PAUSE_MEMORY_PROFILE_MISSING,
    PAUSE_RATE_LIMIT,
    STATUS_REMOVED,
    STATUSES,
    FormatError,
    MemoryOp,
    MemorySource,
    ModelError,
    PurgePlan,
    zone_tag,
)
from hejo_app.head.worker import Worker
from hejo_app.runner import HermesError, HermesUnavailable

from .test_scope import World


# -- 대역 ------------------------------------------------------------------------------------------------------------
class StubScope:
    approval_epoch = 0

    def __init__(self, head: str = "default", memory_profile: str = "", off: tuple[str, ...] = (),
                 plan: PurgePlan | None = None):
        self._head, self._mp, self.off, self.plan = head, memory_profile, set(off), plan

    def head(self) -> str:
        return self._head

    def memory_profile(self) -> str:
        return self._mp or self._head

    def resolve_maintenance(self, admin, known, conflicts):
        name = self.memory_profile()
        return (name if name in known else ""), None

    def in_scope(self, m) -> bool:
        if m.author_kind == "agent":
            return m.author_profile not in self.off
        return any(p not in self.off for p in m.recipients)

    def filter(self, messages):
        return [m for m in messages if self.in_scope(m)]

    def source_profiles(self, messages) -> tuple[str, ...]:
        out = set()
        for m in self.filter(messages):
            out.update(p for p in (m.author_profile, *m.recipients) if p and p not in self.off)
        return tuple(sorted(out))

    def purge_plan(self, profile: str) -> PurgePlan:
        assert self.plan is not None
        return self.plan


class StubSummarizer:
    """답에 "BAD"가 있으면 형식 오류. 받은 묶음과 반영 출처를 적어 둔다."""

    RETRY_PROMPT = "RETRY"

    def __init__(self):
        self.batches: list[list] = []
        self.applied: list[tuple[str, list[MemoryOp], MemorySource]] = []

    def prompt(self, topic, messages, *, full=False) -> str:
        self.batches.append(list(messages))
        return "PROMPT " + topic.id + " " + ",".join(str(m.seq) for m in messages)

    def parse(self, text: str) -> list[MemoryOp]:
        if "BAD" in text:
            raise FormatError("형식 아님")
        return [MemoryOp("noop")]

    def apply(self, topic, ops, source, *, full=False, run_id=None) -> list[str]:
        self.applied.append((topic.id, ops, source))
        return []


class StubConsolidator:
    def __init__(self):
        self.runs = 0
        self.is_due = True

    def due(self) -> bool:
        return self.is_due

    async def run(self, *, dry_run: bool = False):
        self.runs += 1
        self.is_due = False
        return {"run_id": "c_1", "dry_run": dry_run, "changes": []}


def keep(line, body, keywords):
    return (line, body, tuple(keywords)) if line else None


def op(name: str, line: str, *, dev: bool = True, **fields) -> dict:
    """정리 모델의 답에 든 연산 하나. `dev`가 참이면 개발 표시를 붙인다."""
    return {"op": name, "line": line, "body": f"검수 {line}", "keywords": ["검수"], **({"dev": True} if dev else {}), **fields}


class Office(World):
    """5-2의 공통 자료에 실제 쓰는 길(주제 정리·정리 시간·작업기·헤드 도구·앱)을 붙인 것. 모델만 정해 둔 답을 차례로 준다."""

    def __init__(self, mem, seed, clock):
        super().__init__(mem, seed)
        self.clock = clock
        self.scope.dev_links = lambda: self.links
        self.asked: list[str] = []  # 모델이 받은 물음(모델 차례 하나에 하나)
        self.answers: list = []     # 연산 목록, 글, 또는 물음을 받아 답을 만드는 함수
        self.summarizer = Summarizer(mem, keep, self.scope)
        self.worker = Worker(mem, self.scope, FakeHermes(), self.summarizer, clock=clock)
        self.worker.call_model = self.model
        self.cons = Consolidator(mem, self.scope, self.model, self.summarizer, clock=clock, clean=keep)
        self.search = Search(mem, self.scope)
        self.ops = HeadOps(mem, self.scope, self.search, None, keep)
        self.api = HeadApi(mem, self.scope, self.search, self.worker, self.cons, keep)
        self.room = seed.session(self.t3, "hera", "hs-1")

    def add(self, line, *sources, kind=KIND_DECISION, **fields):
        """쓰는 길이 만든 것처럼 주제와 프로젝트를 붙인다."""
        if sources and kind != KIND_USER_FACT:
            fields.setdefault("topic_id", sources[0].topic_id)
            fields.setdefault("project_id", self.mem.topic(fields["topic_id"]).project_id)
        return super().add(line, *sources, kind=kind, **fields)

    async def model(self, prompt: str, *, previous_prompt: str | None = None, topic_ids=(), epoch=None) -> str:
        self.asked.append(prompt)
        answer = self.answers.pop(0) if self.answers else []
        answer = answer(prompt) if callable(answer) else answer
        return answer if isinstance(answer, str) else json.dumps({"ops": answer}, ensure_ascii=False)

    async def summarize(self, topic_id: str, *ops: dict) -> None:
        """그 주제의 새 글을 정리한다(정리 작업 하나)."""
        self.answers = [list(ops)]
        self.mem.enqueue(JOB_SUMMARIZE, topic_id)
        assert await self.worker.drain() == 1

    async def rebuild(self, topic_id: str, *ops: dict) -> None:
        """그 주제를 처음부터 다시 정리한다(다시 만들기와 그 뒤의 정리)."""
        self.answers = [list(ops)]
        self.mem.enqueue(JOB_REBUILD, topic_id)
        assert await self.worker.drain() == 2

    def say(self, topic_id: str, text: str, who: str = "lead") -> None:
        """그 주제에 새 물음과 답이 온다."""
        self.seed.user(topic_id, text, [who])
        self.seed.agent(topic_id, who, f"{text}의 답")

    def reply_to(self, message_id: str, **values) -> None:
        """헤드가 관제실의 그 글에 답하기 시작한다. `values`는 그 전달의 값이다."""
        store = self.mem.store
        store.run("UPDATE deliveries SET state = 'done' WHERE state = 'running'")
        did = self.seed.delivery(message_id, self.room)
        reply = self.seed.agent(self.t3, "hera", "", state="streaming")
        store.run("UPDATE messages SET delivery_id = ? WHERE id = ?", (did, reply))
        store.run(f"UPDATE deliveries SET {', '.join(f'{k} = ?' for k in ('reply_message_id', *values))} WHERE id = ?",
                  (reply, *values.values(), did))

    def call(self, action: str, **fields) -> dict:
        return json.loads(self.ops.handle("hera", "hs-1", {"command": {"action": action, **fields}}))

    def put(self, memory_id: str, inside: bool = True) -> dict:
        return self.call("zone", memory_id=memory_id, **{"in": inside})

    def counts(self) -> dict:
        """헤드 목차 끝의 구역 행."""
        return self.call("index")["rows"][-1]

    def tag(self, memory_id: str) -> str | None:
        return zone_tag(self.zone(memory_id))

    def rows(self) -> dict[str, list[dict]]:
        """기억에 관한 모든 행."""
        return {t: [dict(r) for r in self.mem.store.all(f"SELECT * FROM {t} ORDER BY rowid")]
                for t in ("head_memory", "head_memory_sources", "head_memory_links", "head_memory_history", "head_reminders")}


@pytest.fixture
def office(mem, seed, clock) -> Office:
    return Office(mem, seed, clock)


def make(mem, clock, scope: StubScope | Scope | None = None, fake: FakeHermes | None = None, **kw):
    fake = fake or FakeHermes()  # 예시 프로필 목록에 default가 있지만 시험이 직접 넣어 둔다
    fake.add_profile("default", "Default")
    summ = StubSummarizer()
    w = Worker(mem, scope or StubScope(), fake, summ, clock=clock, **kw)
    w.admin = fake
    w.internal_conflicts = set
    return w, fake, summ


def conversation(seed, n_pairs: int = 1) -> str:
    tid = seed.topic(seed.project())
    for i in range(n_pairs):
        seed.user(tid, f"질문 {i}", ["mira"])
        seed.agent(tid, "mira", f"답 {i}")
    return tid


OK = (Delta("OK"), Complete())
BAD = (Delta("BAD"), Complete())


# -- 작업 등록 -------------------------------------------------------------------------------------------------------
def test_notify_without_head_makes_no_job(mem, seed, clock):
    w, _, _ = make(mem, clock, StubScope(head=""))
    tid = conversation(seed)
    w.notify(tid)
    assert mem.job_counts() == {"queued": 0, "running": 0, "failed": 0}


def test_notify_never_raises(mem, clock):
    class Broken(StubScope):
        def head(self):
            raise RuntimeError("고장")

    w, _, _ = make(mem, clock, Broken())
    w.notify("t_x")  # 예외가 밖으로 나오지 않는다


@async_test
async def test_notifies_merge_into_one_job_and_wait_for_debounce(mem, seed, clock):
    w, fake, summ = make(mem, clock)
    tid = conversation(seed)
    w.notify(tid)
    clock.advance(5)
    w.notify(tid)
    assert mem.job_counts()["queued"] == 1
    clock.advance(19)
    assert await w.run_once() is False
    clock.advance(1)
    assert await w.run_once() is True
    assert len(fake.calls_of("run_turn")) == 1
    assert await w.run_once() is False


# -- 정리 ------------------------------------------------------------------------------------------------------------
@async_test
async def test_summarize_moves_cursor_and_records_time(mem, seed, clock):
    w, fake, summ = make(mem, clock)
    tid = conversation(seed)
    fake.script("default", *OK)
    job = mem.enqueue(JOB_SUMMARIZE, tid)
    clock.advance(10)
    assert await w.run_once() is True
    assert mem.cursor(tid) == 2
    assert mem.state().last_summary_at == "2026-01-01T00:00:10Z"
    assert mem.job(job.id).state == "done"
    assert summ.applied == [(tid, [MemoryOp("noop")], MemorySource(tid, 1, 2, ("mira",)))]
    opened = fake.calls_of("open_session")
    assert [(c["profile"], c["title"]) for c in opened] == [("default", "HEJO 기억 정리")]
    assert opened[0]["idempotency_key"].startswith("hejo-head-maint-")
    turn = fake.calls_of("run_turn")[0]
    assert (turn["profile"], turn["text"], turn["context_block"]) == ("default", "PROMPT " + tid + " 1,2", None)
    assert turn["delivery_id"].startswith("head-maint-")


@async_test
async def test_out_of_scope_messages_are_skipped_but_cursor_moves(mem, seed, clock):
    w, fake, summ = make(mem, clock, StubScope(off=("atlas",)))
    tid = seed.topic(seed.project())
    seed.user(tid, "아틀라스에게", ["atlas"])
    seed.agent(tid, "atlas", "아틀라스 답")
    mem.enqueue(JOB_SUMMARIZE, tid)
    assert await w.run_once() is True
    assert mem.cursor(tid) == 2
    assert fake.calls_of("run_turn") == []
    seed.user(tid, "미라에게", ["mira"])
    seed.agent(tid, "atlas", "아틀라스 답 2")
    fake.script("default", *OK)
    mem.enqueue(JOB_SUMMARIZE, tid)
    assert await w.run_once() is True
    assert [m.seq for m in summ.batches[0]] == [3]
    assert summ.applied[0][2] == MemorySource(tid, 3, 3, ("mira",))
    assert mem.cursor(tid) == 4


@async_test
async def test_format_error_asks_once_more_then_succeeds(mem, seed, clock):
    w, fake, summ = make(mem, clock)
    tid = conversation(seed)
    fake.script("default", *BAD)
    fake.script("default", *OK)
    mem.enqueue(JOB_SUMMARIZE, tid)
    assert await w.run_once() is True
    turns = fake.calls_of("run_turn")
    assert [t["text"] for t in turns] == ["PROMPT " + tid + " 1,2", "RETRY"]
    assert turns[0]["session"] == turns[1]["session"]
    assert mem.cursor(tid) == 2


@async_test
async def test_format_error_twice_retries_later_and_keeps_cursor(mem, seed, clock):
    w, fake, summ = make(mem, clock)
    tid = conversation(seed)
    fake.script("default", *BAD)
    fake.script("default", *BAD)
    job = mem.enqueue(JOB_SUMMARIZE, tid)
    assert await w.run_once() is True
    j = mem.job(job.id)
    assert (j.state, j.error_code, j.attempts, j.not_before) == ("queued", "format", 1, "2026-01-01T00:01:00Z")
    assert mem.cursor(tid) == 0
    assert summ.applied == []
    assert mem.state().last_summary_at is None


@async_test
async def test_backoff_grows_and_job_fails_after_max_attempts(mem, seed, clock):
    w, fake, _ = make(mem, clock)
    tid = conversation(seed)
    for _ in range(6):
        fake.script("default", Complete(status="error", error="모델 오류"))
    job = mem.enqueue(JOB_SUMMARIZE, tid)
    assert await w.run_once() is True
    assert (mem.job(job.id).error_code, mem.job(job.id).not_before) == ("hermes_error", "2026-01-01T00:01:00Z")
    clock.advance(59)
    assert await w.run_once() is False
    clock.advance(1)
    assert await w.run_once() is True
    assert (mem.job(job.id).attempts, mem.job(job.id).not_before) == (2, "2026-01-01T00:06:00Z")
    clock.advance(300)
    assert await w.run_once() is True
    j = mem.job(job.id)
    assert (j.state, j.error_code, j.attempts) == ("failed", "hermes_error", 3)
    assert mem.job_counts() == {"queued": 0, "running": 0, "failed": 1}
    assert mem.cursor(tid) == 0


@async_test
async def test_hourly_turn_cap_defers_until_next_hour(mem, seed, clock):
    from dataclasses import replace

    w, fake, _ = make(mem, clock)
    tid = conversation(seed)
    mem.save_state(replace(mem.state(), hour_window="2026-01-01T00", hour_turns=60))
    mem.enqueue(JOB_SUMMARIZE, tid)
    assert await w.run_once() is False
    clock.advance(3599)
    assert await w.run_once() is False
    clock.advance(1)
    assert await w.run_once() is True
    s = mem.state()
    assert (s.hour_window, s.hour_turns) == ("2026-01-01T01", 1)


@async_test
async def test_scope_revoked_during_summary_discards_result(mem, seed, clock, monkeypatch):
    from hejo_app.head.scope import Scope

    scope = Scope(mem)
    scope.assign("default", "")
    w, fake, summ = make(mem, clock, scope)
    tid = conversation(seed)
    job = mem.enqueue(JOB_SUMMARIZE, tid)
    original = fake.run_turn

    async def revoke(request):
        scope.set_managed("mira", False)
        async for event in original(request):
            yield event

    monkeypatch.setattr(fake, "run_turn", revoke)
    fake.script("default", *OK)
    await w.run_once()
    assert not summ.applied and mem.cursor(tid) == 0
    assert mem.job(job.id).state == "queued"
    assert not mem.state().maint_session_id
    assert (mem.state().paused_until, mem.state().pause_reason) == (None, None)  # 범위 변경은 쉬지 않는다
    await w.run_once()
    assert not summ.applied and mem.cursor(tid) == 2
    assert len(summ.batches) == 1


@async_test
async def test_deleted_topic_does_not_receive_late_summary(mem, seed, clock, monkeypatch):
    w, fake, summ = make(mem, clock)
    tid = conversation(seed)
    job = mem.enqueue(JOB_SUMMARIZE, tid)
    original = fake.run_turn

    async def delete(request):
        mem.store.run("DELETE FROM topics WHERE id=?", (tid,))
        async for event in original(request):
            yield event

    monkeypatch.setattr(fake, "run_turn", delete)
    fake.script("default", *OK)
    await w.run_once()
    assert not summ.applied and mem.cursor(tid) == 0
    assert mem.job(job.id).state == "done"


@async_test
async def test_format_retry_respects_hourly_limit(mem, seed, clock):
    from dataclasses import replace

    w, fake, summ = make(mem, clock)
    tid = conversation(seed)
    mem.save_state(replace(mem.state(), hour_window="2026-01-01T00", hour_turns=59))
    fake.script("default", *BAD)
    fake.script("default", *OK)
    job = mem.enqueue(JOB_SUMMARIZE, tid)
    await w.run_once()
    assert mem.state().hour_turns == 60
    assert mem.cursor(tid) == 0 and mem.job(job.id).state == "queued"
    assert (mem.state().paused_until, mem.state().pause_reason) == (None, None)  # 시간당 상한은 쉬기로 세지 않는다
    clock.advance(3600)
    await w.run_once()
    assert mem.cursor(tid) == 2 and len(summ.applied) == 1
    assert mem.state().hour_turns == 1


@async_test
async def test_hour_window_counts_turns(mem, seed, clock):
    w, fake, _ = make(mem, clock)
    tid = conversation(seed)
    fake.script("default", *BAD)
    fake.script("default", *OK)
    mem.enqueue(JOB_SUMMARIZE, tid)
    await w.run_once()
    assert (mem.state().hour_window, mem.state().hour_turns) == ("2026-01-01T00", 2)


@async_test
async def test_rate_limit_pauses_everything_and_resumes(mem, seed, clock):
    w, fake, _ = make(mem, clock)
    tid = conversation(seed)
    fake.script("default", Complete(status="error", error="HTTP 429 Too Many Requests"))
    job = mem.enqueue(JOB_SUMMARIZE, tid)
    assert await w.run_once() is True
    s = mem.state()
    assert (s.paused_until, s.pause_reason) == ("2026-01-01T00:30:00Z", PAUSE_RATE_LIMIT)
    j = mem.job(job.id)
    assert (j.state, j.attempts) == ("queued", 0)
    clock.advance(1799)
    assert await w.run_once() is False
    clock.advance(1)
    fake.script("default", *OK)
    assert await w.run_once() is True
    s = mem.state()
    assert (s.paused_until, s.pause_reason) == (None, None)
    assert mem.cursor(tid) == 2


@async_test
async def test_hermes_error_exception_with_quota_words_is_rate_limit(mem, seed, clock):
    from fake_hermes import Raise

    w, fake, _ = make(mem, clock)
    tid = conversation(seed)
    fake.script("default", Raise(HermesError("usage limit reached")))
    mem.enqueue(JOB_SUMMARIZE, tid)
    assert await w.run_once() is True
    assert mem.state().pause_reason == PAUSE_RATE_LIMIT


@async_test
async def test_hermes_down_releases_job_without_using_attempt(mem, seed, clock):
    w, fake, _ = make(mem, clock)
    tid = conversation(seed)
    fake.unavailable = True
    job = mem.enqueue(JOB_SUMMARIZE, tid)
    assert await w.run_once() is True
    j = mem.job(job.id)
    assert (j.state, j.attempts, j.error_code) == ("queued", 0, None)
    assert mem.cursor(tid) == 0
    s = mem.state()
    assert (s.paused_until, s.pause_reason) == ("2026-01-01T00:05:00Z", PAUSE_HERMES_UNAVAILABLE)
    fake.unavailable = False
    fake.script("default", *OK)
    clock.advance(299)
    assert await w.run_once() is False
    clock.advance(1)
    assert await w.run_once() is True
    assert mem.cursor(tid) == 2
    s = mem.state()
    assert (s.paused_until, s.pause_reason) == (None, None)


@async_test
async def test_turn_cut_by_hermes_releases_job_and_pauses(mem, seed, clock):
    w, fake, _ = make(mem, clock)
    tid = conversation(seed)
    fake.script("default", Complete(status="interrupted"))
    job = mem.enqueue(JOB_SUMMARIZE, tid)
    assert await w.run_once() is True
    assert (mem.job(job.id).state, mem.job(job.id).attempts) == ("queued", 0)
    s = mem.state()
    assert (s.paused_until, s.pause_reason) == ("2026-01-01T00:05:00Z", PAUSE_HERMES_UNAVAILABLE)


# -- 정리 담당 프로필·정리 세션 -----------------------------------------------------------------------------------------
@async_test
async def test_memory_profile_runs_turns_there_and_pauses_when_missing(mem, seed, clock):
    fake = FakeHermes()
    fake.add_profile("keeper", "Keeper")
    scope = Scope(mem)
    scope.assign("default", "keeper")
    w, fake, _ = make(mem, clock, scope, fake)
    tid = conversation(seed)
    fake.script("keeper", *OK)
    mem.enqueue(JOB_SUMMARIZE, tid)
    assert await w.run_once() is True
    assert [c["profile"] for c in fake.calls_of("open_session")] == ["keeper"]
    assert [c["profile"] for c in fake.calls_of("run_turn")] == ["keeper"]
    assert mem.state().maint_profile == "keeper"

    del fake.profiles["keeper"]
    seed.user(tid, "또 질문", ["mira"])
    job = mem.enqueue(JOB_SUMMARIZE, tid)
    assert await w.run_once() is True
    s = mem.state()
    assert (s.pause_reason, s.paused_until) == (PAUSE_MEMORY_PROFILE_MISSING, None)
    assert (mem.job(job.id).state, mem.job(job.id).attempts) == ("queued", 0)
    assert await w.run_once() is False
    assert len(fake.calls_of("run_turn")) == 1  # 헤드 프로필로 대신 돌리지 않는다
    assert [c["profile"] for c in fake.calls_of("open_session")] == ["keeper"]

    fake.add_profile("keeper", "Keeper")
    fake.script("keeper", *OK)
    assert await w.run_once() is True
    assert mem.state().pause_reason is None
    assert mem.cursor(tid) == 3
    assert len(fake.calls_of("open_session")) == 2
    assert not fake.calls_of("create_profile")
    assert mem.state().memory_profile == "keeper"


@async_test
async def test_auto_maintenance_migrates_then_recreates_with_new_session(mem, clock):
    scope = Scope(mem)
    scope.assign("default", "")
    mem.save_state(replace(mem.state(), maint_profile="default", maint_session_id="old"))
    w, fake, _ = make(mem, clock, scope)
    for text in ("이전", "재사용", "다시 만들기"):
        if text == "다시 만들기":
            del fake.profiles["hejo-memory"]
        fake.script("hejo-memory", *OK)
        assert await w.call_model(text) == "OK"
    assert [c["name"] for c in fake.calls_of("create_profile")] == ["hejo-memory", "hejo-memory"]
    assert [c["profile"] for c in fake.calls_of("open_session")] == ["hejo-memory", "hejo-memory"]
    first, second, third = [c["session"] for c in fake.calls_of("run_turn")]
    assert first == second != third and first != "old"
    assert mem.state().memory_profile == ""
    assert w.fallback_reason is None


@async_test
async def test_auto_maintenance_falls_back_to_own_session_until_recovery(mem, clock, monkeypatch):
    scope = Scope(mem)
    scope.assign("default", "")
    w, fake, _ = make(mem, clock, scope)

    def unavailable(*args, **kwargs):
        raise HermesError("비공개 오류")

    with monkeypatch.context() as patch:
        patch.setattr(fake, "create_profile", unavailable)
        fake.script("default", *OK)
        assert await w.call_model("대체") == "OK"
        assert w.fallback_reason == "internal_profile_unavailable"
        assert fake.calls_of("open_session")[0]["title"] == "HEJO 기억 정리"
    fake.script("hejo-memory", *OK)
    assert await w.call_model("복구") == "OK"
    assert w.fallback_reason is None
    first, second = fake.calls_of("run_turn")
    assert (first["profile"], second["profile"]) == ("default", "hejo-memory")
    assert first["session"] != second["session"]


@async_test
async def test_retry_after_automatic_profile_recovery_includes_original_question(mem, clock, seed):
    scope = Scope(mem)
    scope.assign("default", "")
    w, fake, _ = make(mem, clock, scope)
    conflicts = iter([{"hejo-memory"}, set()])
    w.internal_conflicts = lambda: next(conflicts)
    fake.script("default", *BAD)
    fake.script("hejo-memory", *OK)
    tid = conversation(seed)
    mem.enqueue(JOB_SUMMARIZE, tid)
    assert await w.run_once()
    first, second = fake.calls_of("run_turn")
    assert (first["profile"], second["profile"]) == ("default", "hejo-memory")
    assert second["text"] == "RETRY\n\n" + first["text"]
    assert mem.cursor(tid) == 2


@pytest.mark.parametrize("failure", [
    Complete(status="error", error="Unknown provider: example"),
    Complete(status="interrupted"),
    Raise(HermesError("없는 모델")),
    Raise(HermesUnavailable("끊김")),
])
@async_test
async def test_head_is_asked_once_more_when_only_the_dedicated_profile_fails(mem, seed, clock, failure):
    """H-01: 전용 프로필이 답하지 못한 물음은 헤드가 이어받고, 다음 물음부터는 바로 헤드에게 묻는다."""
    scope = Scope(mem)
    scope.assign("default", "")
    w, fake, _ = make(mem, clock, scope)
    t1, t2 = conversation(seed), conversation(seed)
    j1, j2 = mem.enqueue(JOB_SUMMARIZE, t1), mem.enqueue(JOB_SUMMARIZE, t2)
    fake.script("hejo-memory", failure)
    fake.script("default", *OK)
    fake.script("default", *OK)
    assert await w.run_once() is True
    first, second = fake.calls_of("run_turn")
    assert (first["profile"], second["profile"]) == ("hejo-memory", "default")
    assert first["text"] == second["text"] and first["session"] != second["session"]
    assert (mem.job(j1.id).state, mem.job(j1.id).attempts, mem.cursor(t1)) == ("done", 1, 2)
    assert w.fallback_reason == "internal_profile_unavailable"
    assert (mem.state().paused_until, mem.state().pause_reason) == (None, None)

    assert await w.run_once() is True
    assert (mem.job(j2.id).state, mem.cursor(t2)) == ("done", 2)
    assert [c["profile"] for c in fake.calls_of("run_turn")] == ["hejo-memory", "default", "default"]


@async_test
async def test_format_retry_that_moves_to_the_head_carries_the_original_question(mem, seed, clock):
    scope = Scope(mem)
    scope.assign("default", "")
    w, fake, _ = make(mem, clock, scope)
    tid = conversation(seed)
    mem.enqueue(JOB_SUMMARIZE, tid)
    fake.script("hejo-memory", *BAD)
    fake.script("hejo-memory", Raise(HermesError("없는 모델")))
    fake.script("default", *OK)
    assert await w.run_once() is True
    asked = fake.calls_of("run_turn")
    assert [c["profile"] for c in asked] == ["hejo-memory", "hejo-memory", "default"]
    assert asked[2]["text"] == "RETRY\n\n" + asked[0]["text"]
    assert mem.cursor(tid) == 2


@pytest.mark.parametrize("chosen", ["keeper", "hejo-memory"])
@async_test
async def test_profile_chosen_by_the_user_is_never_replaced(mem, seed, clock, chosen):
    scope = Scope(mem)
    scope.assign("default", chosen)
    w, fake, _ = make(mem, clock, scope)
    fake.add_profile(chosen, "정리 담당")
    job = mem.enqueue(JOB_SUMMARIZE, conversation(seed))
    fake.script(chosen, Complete(status="error", error="Unknown provider: example"))
    assert await w.run_once() is True
    assert [c["profile"] for c in fake.calls_of("run_turn")] == [chosen]
    assert (mem.job(job.id).state, mem.job(job.id).error_code, mem.job(job.id).attempts) == ("queued", "hermes_error", 1)
    assert w.fallback_reason is None


@async_test
async def test_rate_limited_dedicated_profile_is_not_replaced(mem, seed, clock):
    scope = Scope(mem)
    scope.assign("default", "")
    w, fake, _ = make(mem, clock, scope)
    mem.enqueue(JOB_SUMMARIZE, conversation(seed))
    fake.script("hejo-memory", Complete(status="error", error="HTTP 429 Too Many Requests"))
    assert await w.run_once() is True
    assert [c["profile"] for c in fake.calls_of("run_turn")] == ["hejo-memory"]
    assert mem.state().pause_reason == PAUSE_RATE_LIMIT


@async_test
async def test_dedicated_profile_is_kept_when_all_of_hermes_is_down(mem, seed, clock, monkeypatch):
    """직원 목록도 읽히지 않으면 전용 프로필의 문제가 아니다: 쉬었다가 전용 프로필에 다시 묻는다."""
    scope = Scope(mem)
    scope.assign("default", "")
    w, fake, _ = make(mem, clock, scope)
    tid = conversation(seed)
    mem.enqueue(JOB_SUMMARIZE, tid)
    original = fake.run_turn

    async def goes_down(request):
        fake.unavailable = True
        async for event in original(request):
            yield event

    with monkeypatch.context() as patch:
        patch.setattr(fake, "run_turn", goes_down)
        assert await w.run_once() is True
    assert mem.state().pause_reason == PAUSE_HERMES_UNAVAILABLE
    fake.unavailable = False
    clock.advance(300)
    fake.script("hejo-memory", *OK)
    assert await w.run_once() is True
    assert [c["profile"] for c in fake.calls_of("run_turn")] == ["hejo-memory"]
    assert mem.cursor(tid) == 2 and w.fallback_reason is None


@async_test
async def test_head_is_not_asked_after_the_scope_changed(mem, seed, clock, monkeypatch):
    """전용 프로필에 묻는 동안 헤드 관리를 끈 직원의 글이 두 번째 물음으로 나가지 않는다."""
    scope = Scope(mem)
    scope.assign("default", "")
    w, fake, summ = make(mem, clock, scope)
    tid = conversation(seed)
    job = mem.enqueue(JOB_SUMMARIZE, tid)
    original = fake.run_turn

    async def revoke(request):
        scope.set_managed("mira", False)
        async for event in original(request):
            yield event

    monkeypatch.setattr(fake, "run_turn", revoke)
    fake.script("hejo-memory", Raise(HermesError("없는 모델")))
    assert await w.run_once() is True
    assert [c["profile"] for c in fake.calls_of("run_turn")] == ["hejo-memory"]
    assert (mem.job(job.id).state, mem.job(job.id).attempts) == ("queued", 0)
    assert not summ.applied and mem.state().paused_until is None


@async_test
async def test_daily_consolidation_tries_the_dedicated_profile_again(mem, seed, clock):
    class Asking(StubConsolidator):
        async def run(self, *, dry_run: bool = False):
            await w.call_model("하루 정리")
            return await super().run(dry_run=dry_run)

    scope = Scope(mem)
    scope.assign("default", "")
    w, fake, _ = make(mem, clock, scope, consolidator=Asking())
    mem.enqueue(JOB_SUMMARIZE, conversation(seed))
    mem.enqueue(JOB_CONSOLIDATE, "")
    mem.enqueue(JOB_SUMMARIZE, conversation(seed))
    fake.script("hejo-memory", Raise(HermesError("없는 모델")))
    for profile in ("default", "hejo-memory", "hejo-memory"):
        fake.script(profile, *OK)
    assert await w.drain() == 3
    assert [c["profile"] for c in fake.calls_of("run_turn")] == ["hejo-memory", "default", "hejo-memory", "hejo-memory"]
    assert w.fallback_reason is None


@async_test
async def test_maint_session_is_reused_and_rotated_over_usage(mem, clock):
    w, fake, _ = make(mem, clock)
    fake.script("default", *OK)
    fake.script("default", Usage(used=130000, limit=200000), Delta("OK"), Complete())
    fake.script("default", *OK)
    fake.script("default", Delta("OK"), Complete(used=121000, limit=200000))
    fake.script("default", *OK)
    assert await w.call_model("하나") == "OK"
    first = mem.state().maint_session_id
    assert first != ""
    assert await w.call_model("둘") == "OK"  # 같은 세션에서 돌고, 사용률이 65%라 끝난 뒤 비운다
    assert mem.state().maint_session_id == ""
    assert await w.call_model("셋") == "OK"
    second = mem.state().maint_session_id
    assert await w.call_model("넷") == "OK"  # 완료 이벤트의 사용률 60.5%
    assert mem.state().maint_session_id == ""
    await w.call_model("다섯")
    sessions = [c["session"] for c in fake.calls_of("run_turn")]
    assert sessions[0] == sessions[1] == first
    assert sessions[2] == sessions[3] == second != first
    assert sessions[4] not in (first, second)
    assert len(fake.calls_of("open_session")) == 3


@async_test
async def test_approval_is_denied_and_question_skipped(mem, clock):
    w, fake, _ = make(mem, clock)
    fake.script("default", Approval(request_id="a1", tool_name=None), Question(request_id="q1x"), Delta("OK"), Complete())
    assert await w.call_model("물음") == "OK"
    assert [(c["request_id"], c["choice"]) for c in fake.calls_of("respond_approval")] == [("a1", "deny")]
    assert [(c["request_id"], c["answers"]) for c in fake.calls_of("answer_question")] == [("q1x", {"q1": None})]


@async_test
async def test_turn_that_used_a_tool_fails(mem, seed, clock):
    w, fake, _ = make(mem, clock)
    tid = conversation(seed)
    fake.script("default", ToolStart("t1", "terminal"), Delta("OK"), Complete())
    job = mem.enqueue(JOB_SUMMARIZE, tid)
    assert await w.run_once() is True
    j = mem.job(job.id)
    assert (j.state, j.error_code, j.attempts) == ("queued", "tool_use", 1)
    assert mem.cursor(tid) == 0


# -- 입력 한도 ---------------------------------------------------------------------------------------------------------
@async_test
async def test_long_input_is_split_oldest_first(mem, seed, clock):
    w, fake, summ = make(mem, clock)
    tid = seed.topic(seed.project())
    seed.user(tid, "가" * 15000, ["mira"])
    seed.agent(tid, "mira", "나" * 15000)
    seed.user(tid, "다" * 30000, ["mira"])
    for _ in range(3):
        fake.script("default", *OK)
    mem.enqueue(JOB_SUMMARIZE, tid)
    assert await w.run_once() is True
    assert mem.cursor(tid) == 1
    assert mem.job_counts()["queued"] == 1
    assert await w.run_once() is True
    assert mem.cursor(tid) == 2
    assert await w.run_once() is True
    assert mem.cursor(tid) == 3
    assert [[(m.seq, len(m.text)) for m in b] for b in summ.batches] == [[(1, 15000)], [(2, 15000)], [(3, 24000)]]
    assert [a[2] for a in summ.applied] == [MemorySource(tid, 1, 1, ("mira",)), MemorySource(tid, 2, 2, ("mira",)),
                                            MemorySource(tid, 3, 3, ("mira",))]
    assert await w.run_once() is False


# -- 다시 만들기·지난 대화 읽기·관리 끔 -------------------------------------------------------------------------------
def _items(mem, tid, gen: int = 1):
    keep = mem.add(kind=KIND_DECISION, line="사용자 확인", topic_id=tid, user_confirmed=True, gen=gen)
    gone = mem.add(kind=KIND_TOPIC_SUMMARY, line="자동 요약", topic_id=tid, gen=gen)
    removed = mem.add(kind=KIND_DECISION, line="지운 결정", topic_id=tid, gen=gen)
    mem.update(removed.id, status=STATUS_REMOVED)
    return keep.id, gone.id, removed.id


@async_test
async def test_rebuild_all_keeps_user_confirmed_and_removed(mem, seed, clock):
    w, _, _ = make(mem, clock)
    t1, t2 = conversation(seed), conversation(seed)
    k1, g1, r1 = _items(mem, t1)
    k2, g2, r2 = _items(mem, t2)
    mem.set_cursor(t1, 2)
    mem.set_cursor(t2, 2)
    job = w.request_rebuild("all", None, "req-1", "digest-1")
    assert (job.kind, job.target, job.request_id, job.digest) == ("rebuild", "all", "req-1", "digest-1")
    assert w.request_rebuild("all", None, "req-1", "digest-1").id == job.id
    assert await w.run_once() is True
    assert mem.job(job.id).result == {"topics": 2}
    assert [mem.get(i) is not None for i in (k1, g1, r1, k2, g2, r2)] == [True, False, True, True, False, True]
    assert mem.get(r1).status == "removed"
    assert (mem.cursor(t1), mem.cursor(t2)) == (0, 0)
    assert mem.job_counts()["queued"] == 1  # 지난 대화 읽기 작업 하나(주제별 정리는 그 작업이 정해진 수만큼씩 등록한다)
    assert await w.run_once() is True
    assert mem.job_counts()["queued"] == 2  # 두 주제의 정리 작업


@async_test
async def test_rebuild_topic_touches_only_that_topic(mem, seed, clock):
    w, _, _ = make(mem, clock)
    t1, t2 = conversation(seed), conversation(seed)
    k1, g1, _ = _items(mem, t1)
    k2, g2, _ = _items(mem, t2)
    mem.set_cursor(t1, 2)
    mem.set_cursor(t2, 2)
    job = w.request_rebuild("topic", t1, "req-2", "d")
    assert job.target == t1
    assert await w.run_once() is True
    assert mem.job(job.id).result == {"topics": 1}
    assert [mem.get(i) is not None for i in (k1, g1, k2, g2)] == [True, False, True, True]
    assert (mem.cursor(t1), mem.cursor(t2)) == (0, 2)


@async_test
async def test_rebuild_outdated_only_topics_with_old_generation(mem, seed, clock):
    w, _, _ = make(mem, clock)
    t1, t2 = conversation(seed), conversation(seed)
    k1, g1, _ = _items(mem, t1, gen=1)
    k2, g2, _ = _items(mem, t2, gen=2)
    mem.set_cursor(t1, 2)
    mem.set_cursor(t2, 2)
    job = w.request_rebuild("outdated", None, "req-3", "d")
    assert await w.run_once() is True
    assert mem.job(job.id).result == {"topics": 1}
    assert [mem.get(i) is not None for i in (k1, g1, k2, g2)] == [True, False, True, True]
    assert (mem.cursor(t1), mem.cursor(t2)) == (0, 2)


@async_test
async def test_backfill_registers_a_limited_batch_and_continues_after_restart(mem, seed, clock):
    w, fake, summ = make(mem, clock)
    pid = seed.project()
    topics = []
    for i in range(12):
        tid = seed.topic(pid, f"주제 {i}")
        seed.user(tid, f"질문 {i}", ["mira"])
        clock.advance(1)
        topics.append(tid)
    done = topics[0]
    mem.set_cursor(done, 1)  # 이미 정리된 주제는 고르지 않는다
    job = w.request_backfill()
    assert await w.run_once() is True
    assert mem.job(job.id).result == {"topics": 10, "remaining": 1}
    assert mem.job_counts()["queued"] == 11

    # 다시 시작: 새 작업기가 이어 간다
    w2, fake2, summ2 = make(mem, clock)
    mem.requeue_running()
    assert await w2.drain() == 12
    assert [mem.cursor(t) for t in topics] == [1] * 12
    assert sorted(b[0].topic_id for b in summ2.batches) == sorted(topics[1:])
    assert summ2.batches[0][0].topic_id == topics[11]  # 최근 활동 순
    assert mem.job_counts() == {"queued": 0, "running": 0, "failed": 0}


@async_test
async def test_purge_deletes_and_rebuilds_mixed_topics(mem, seed, clock):
    w, _, _ = make(mem, clock)
    t1, t2 = conversation(seed), conversation(seed)
    only = mem.add(kind=KIND_DECISION, line="아틀라스만", topic_id=t1)
    k2, g2, r2 = _items(mem, t2)
    mem.set_cursor(t2, 2)
    w.scope.plan = PurgePlan(delete_ids=(only.id, "m_missing"), rebuild_topics=(t2,))
    job = w.request_purge("atlas")
    assert (job.kind, job.target) == ("purge", "atlas")
    assert await w.run_once() is True
    assert mem.job(job.id).result == {"deleted": 1, "topics": 1}
    assert [mem.get(i) is not None for i in (only.id, k2, g2, r2)] == [False, True, False, True]
    assert mem.cursor(t2) == 0
    assert mem.job_counts()["queued"] == 1


# -- 개발 기억 구역: 다시 정리와 관리 끔 정리 ---------------------------------------------------------------------------------
def removed_lines(prompt: str) -> str:
    """정리 물음의 "사용자가 지운 항목" 칸."""
    return prompt.split("[사용자가 지운 항목 — 다시 만들지 말 것]\n")[1].split("\n\n")[0]


@async_test
async def test_rebuilt_items_get_new_ids_and_a_new_judgement(office):
    w = office
    m = w.common()
    old = w.tag(m["M2"])
    assert old and w.why(m["M2"]) is None
    await w.rebuild(w.t1, op("add_decision", "기본 30분, 총 60분"), op("add_decision", "이름은 바다", dev=False))
    marked, plain = (next(i for i in w.mem.items(topic_id=w.t1, kinds=(KIND_DECISION,)) if i.line == line)
                     for line in ("기본 30분, 총 60분", "이름은 바다"))
    assert w.mem.get(m["M1"]) is None and w.mem.get(m["M2"]) is None and marked.id != m["M2"]
    assert w.why(marked.id) is None and w.tag(marked.id) != old
    assert w.why(plain.id) == "not_marked" and plain.zone == ""


@async_test
async def test_rebuild_keeps_taken_out_items_as_ordinary_rows(office):
    """K-11 ②: 뺀 항목은 옛 글 그대로 남고, 같은 뜻으로 다시 만든 쌍둥이는 자동으로 들어가지 않는다."""
    w = office
    m = w.common()
    w.mem.set_zone(m["M2"], "out")
    before = w.mem.get(m["M2"]), w.mem.sources(m["M2"]), w.mem.history(m["M2"])
    await w.rebuild(w.t1, op("add_decision", "검수는 30분, 길어도 60분"), op("add_open_item", "안내문 고치기"))
    assert (w.mem.get(m["M2"]), w.mem.sources(m["M2"]), w.mem.history(m["M2"])) == before
    assert w.why(m["M2"]) == "taken_out" and w.mem.get(m["M1"]) is None
    twin, = (i for i in w.mem.items(topic_id=w.t1, kinds=(KIND_DECISION,)) if i.id != m["M2"])
    other, = w.mem.items(topic_id=w.t1, kinds=(KIND_OPEN_ITEM,))
    assert w.why(twin.id) == "near_out" and twin.zone == ""
    assert w.why(other.id) is None  # 종류가 다르면 뺀 항목과 상관없다
    # 새 글만 읽은 정리는 겹치지 않으므로 평소처럼 판정한다
    w.say(w.t1, "새 글")
    await w.summarize(w.t1, op("add_decision", "새 결정"))
    new, = (i for i in w.mem.items(topic_id=w.t1, kinds=(KIND_DECISION,)) if i.line == "새 결정")
    assert w.why(new.id) is None


@async_test
async def test_taking_out_does_not_change_the_heads_side_of_a_rebuild(office):
    """K-17 ①~⑤."""
    w = office
    m = w.common()
    s1 = w.add("개발 가의 요약", w.src(w.t1, 1, 6), route="auto", kind=KIND_TOPIC_SUMMARY)
    w.mem.link(m["M2"], m["M1"], "supersedes")
    taken = (s1, m["M2"])

    # ① 빼기 앞뒤로 헤드의 검색과 사용 기록이 같다
    def found():
        used = {i.id: (i.use_count, i.last_used_at, i.version, i.updated_at) for i in w.mem.items(statuses=STATUSES)}
        return [i.id for i in w.search.search("검수", include_old=True, limit=30, touch=False)], used

    before = found()
    w.reply_to(w.head[0])
    w.clock.advance(60)
    for mid in taken:
        assert w.put(mid, False) == {"ok": True, "rows": [{"memory_id": mid, "zone": "out"}]}
    assert found() == before and set(taken) <= set(before[0])

    # ② 처음부터 다시 정리, ③ 새 글이 와서 한 번 더: 헤드의 요약은 새 글로 현재 한 건이고 팀장에게는 계속 없다
    def check(line: str) -> None:
        summary, = w.mem.items(topic_id=w.t1, kinds=(KIND_TOPIC_SUMMARY,))
        assert (summary.id, summary.line, summary.body) == (s1, line, f"검수 {line}")
        assert w.mem.get(m["M2"]).line == "기본 30분, 총 60분"
        assert [w.why(mid) for mid in taken] == ["taken_out", "taken_out"]
        assert removed_lines(w.asked[-1]) == "- 지운 것"  # M12만. 뺀 항목은 지운 항목이 아니다
        assert [i.id for i in w.mem.items(statuses=(STATUS_REMOVED,))] == [m["M12"]]
        assert all(i.line and i.body for i in w.mem.items(statuses=STATUSES))

    await w.rebuild(w.t1, op("upsert_summary", "다시 쓴 요약"), op("add_decision", "지운 것"))
    check("다시 쓴 요약")
    w.say(w.t1, "연장은 두 번까지")
    await w.summarize(w.t1, op("upsert_summary", "연장까지 담은 요약"), op("add_decision", "지운 것"))
    check("연장까지 담은 요약")

    # ④ 관리 끔 정리: 뺀 항목의 행·출처·연결·이력이 남지 않는다
    w.scope.set_managed("lead", False)
    w.worker.request_purge("lead")
    await w.worker.drain()
    left = w.rows()
    assert not {r["id"] for r in left["head_memory"]} & set(taken)
    assert not {r["memory_id"] for t in ("head_memory_sources", "head_memory_history") for r in left[t]} & set(taken)
    assert not {i for r in left["head_memory_links"] for i in (r["from_id"], r["to_id"])} & set(taken)

    # ⑤ 다시 켜면 새 판정이다. 뺐던 내용이 새 항목으로 다시 들어온다: 통과가 아니라 "관리 끔으로 뺀 표시가 사라짐"으로 적는 것이다
    w.scope.set_managed("lead", True)
    await w.rebuild(w.t1, op("add_decision", "기본 30분, 총 60분"))
    again, = w.mem.items(topic_id=w.t1, kinds=(KIND_DECISION,))
    assert again.id not in taken and w.why(again.id) is None


@async_test
async def test_purge_of_a_mixed_topic_drops_taken_out_items_of_the_turned_off_profile(office):
    w = office
    w.seed.user(w.t1, "둘에게", ["lead", "mira"])
    w.seed.agent(w.t1, "mira", "미라의 답")
    lead, mixed = (w.add(line, w.src(w.t1, *span)) for line, span in (("팀장만", (1, 2)), ("섞임", (7, 8))))
    confirmed = w.add("사용자가 고친 것", w.src(w.t1, 7, 8), user_confirmed=True)
    for mid in (lead, mixed, confirmed):
        w.mem.set_zone(mid, "out")
    assert w.mem.sources(mixed)[0].profiles == ("lead", "mira")

    w.scope.set_managed("mira", False)
    w.worker.request_purge("mira")
    await w.worker.drain()
    assert [w.mem.get(i) is not None for i in (lead, mixed, confirmed)] == [True, False, True]  # 사용자 확인 항목은 지금의 규칙 그대로
    assert not w.mem.sources(mixed) and not w.mem.history(mixed)
    assert w.zone(lead) == "out"


@async_test
async def test_head_unassigned_leaves_jobs_alone(mem, seed, clock):
    w, _, _ = make(mem, clock, StubScope(head=""))
    tid = conversation(seed)
    job = mem.enqueue(JOB_SUMMARIZE, tid)
    assert await w.run_once() is False
    assert (mem.job(job.id).state, mem.job(job.id).attempts) == ("queued", 0)


# -- 시작·멈춤 --------------------------------------------------------------------------------------------------------
@async_test
async def test_start_requeues_running_jobs_processes_and_stops(mem, seed, clock):
    cons = StubConsolidator()
    w, fake, _ = make(mem, clock, consolidator=cons, poll_seconds=0.01)
    tid = conversation(seed)
    job = mem.enqueue(JOB_SUMMARIZE, tid)
    assert mem.claim().id == job.id  # 지난 실행에서 실행 중으로 남은 작업
    fake.script("default", *OK)
    w.start()
    assert mem.job(job.id).state in ("queued", "running", "done")
    for _ in range(200):
        if mem.job(job.id).state == "done" and cons.runs == 1:
            break
        await asyncio.sleep(0.01)
    await w.stop()
    assert mem.job(job.id).state == "done"
    assert mem.cursor(tid) == 2
    assert cons.runs == 1
    assert mem.job_counts() == {"queued": 0, "running": 0, "failed": 0}
    await w.stop()  # 두 번 불러도 된다


@async_test
async def test_start_resumes_only_topics_whose_summary_failed(mem, seed, clock):
    """H-02: 실패로 남은 정리만 주제마다 하나로 이어지고, 실패 기록이 없는 옛 대화와 헤드 관리를 끈 직원의 글은 모델에 가지 않는다."""
    scope = Scope(mem)
    scope.assign("default", "keeper")
    w, fake, summ = make(mem, clock, scope, poll_seconds=0.01)
    fake.add_profile("keeper", "정리 담당")
    t1, t2, old = conversation(seed), conversation(seed), conversation(seed)
    seed.user(t1, "아틀라스에게만 한 말", ["atlas"])
    seed.agent(t1, "atlas", "아틀라스의 답")
    for tid in (t1, t1, t2):
        mem.fail(mem.enqueue(JOB_SUMMARIZE, tid).id, "hermes_error")
    mem.enqueue(JOB_SUMMARIZE, t2)
    mem.fail(mem.enqueue(JOB_CONSOLIDATE, "").id, "hermes_error")
    assert mem.job_counts() == {"queued": 1, "running": 0, "failed": 4}
    scope.set_managed("atlas", False)
    summ.prompt = lambda topic, messages, *, full=False: "\n".join(m.text for m in messages)
    for _ in range(2):
        fake.script("keeper", *OK)
    w.start()
    for _ in range(200):
        if (mem.cursor(t1), mem.cursor(t2)) == (4, 2):
            break
        await asyncio.sleep(0.01)
    await w.stop()
    assert (mem.cursor(t1), mem.cursor(t2), mem.cursor(old)) == (4, 2, 0)
    assert [c["text"] for c in fake.calls_of("run_turn")] == ["질문 0\n답 0"] * 2
    assert mem.job_counts() == {"queued": 0, "running": 0, "failed": 0}


@async_test
async def test_ticks_stay_on_time_during_a_long_run_and_survive_errors(mem, seed, clock, monkeypatch):
    """H-04: 정리 30건이 밀려 첫 물음에서 기다리는 동안에도 틱은 간격대로 돌고, 틱의 예외는 다음 틱을 막지 않는다."""
    monkeypatch.setattr("hejo_app.head.worker.HEAD_WAKE_TICK_SECONDS", 0.01)
    w, fake, summ = make(mem, clock, poll_seconds=0.01)
    gate = Gate()
    for i in range(30):
        mem.enqueue(JOB_SUMMARIZE, conversation(seed))
        fake.script("default", *((Wait(gate),) if i == 0 else ()), *OK)
    ticks: list[int] = []

    def tick():
        ticks.append(len(summ.applied))
        if len(ticks) == 2:
            raise RuntimeError("틱 실패")

    w.tick = tick
    w.start()
    for _ in range(200):
        if len(ticks) >= 5:
            break
        await asyncio.sleep(0.01)
    assert ticks[:5] == [0] * 5
    gate.open()
    for _ in range(500):
        if len(summ.applied) == 30:
            break
        await asyncio.sleep(0.01)
    await w.stop()
    assert len(summ.applied) == 30
    stopped = len(ticks)
    await asyncio.sleep(0.05)
    assert len(ticks) == stopped


@async_test
async def test_consolidate_job_without_consolidator_just_finishes(mem, clock):
    w, _, _ = make(mem, clock)
    job = mem.enqueue(JOB_CONSOLIDATE, "")
    assert await w.run_once() is True
    assert mem.job(job.id).state == "done"


@async_test
async def test_successful_consolidation_resumes_failed_topics(mem, seed, clock):
    w, fake, _ = make(mem, clock, consolidator=StubConsolidator())
    tid = conversation(seed)
    mem.fail(mem.enqueue(JOB_SUMMARIZE, tid).id, "hermes_error")
    mem.enqueue(JOB_CONSOLIDATE, "")
    assert await w.run_once() is True
    assert mem.job_counts() == {"queued": 1, "running": 0, "failed": 0}
    fake.script("default", *OK)
    assert await w.run_once() is True
    assert mem.cursor(tid) == 2


@pytest.mark.parametrize("error, code", [(ModelError("hermes_error"), "hermes_error"), (FormatError("형식 아님"), "format")])
@async_test
async def test_failed_consolidation_is_a_failed_job_and_waits_a_day(mem, seed, clock, error, code):
    """H-02: 모델 단계가 실패한 하루 정리는 작업의 실패로 남고, 24시간 안에는 새 작업을 만들지 않는다."""
    class Failing(StubConsolidator):
        async def run(self, *, dry_run: bool = False):
            self.runs += 1
            raise error

    cons = Failing()
    w, _, _ = make(mem, clock, consolidator=cons)
    mem.fail(mem.enqueue(JOB_SUMMARIZE, conversation(seed)).id, "hermes_error")
    w._maybe_consolidate()
    for wait in (0, 60, 300):
        clock.advance(wait)
        assert await w.run_once() is True
        w._maybe_consolidate()  # 다시 시도를 기다리는 동안 하나 더 만들지 않는다
    row = mem.store.one("SELECT state, error_code FROM head_jobs WHERE kind = 'consolidate'")
    assert (row["state"], row["error_code"], cons.runs) == ("failed", code, 3)
    assert mem.job_counts() == {"queued": 0, "running": 0, "failed": 2}  # 실패한 정리는 밀린 주제를 다시 넣지 않는다
    clock.advance(24 * 3600 - 1)
    w._maybe_consolidate()
    assert mem.job_counts()["queued"] == 0
    clock.advance(1)
    w._maybe_consolidate()
    assert mem.job_counts()["queued"] == 1
