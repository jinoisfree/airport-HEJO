"""시크릿 대화와 헤드(계약 6절 **시크릿 대화**의 헤드, secret-topic AC-2.2·3.3·3.4).

같은 말이 오간 일반 주제와 시크릿 주제를 나란히 두고, 일반 주제는 그대로 보이고 시크릿 주제만 빠지는지 본다.
도구 시험은 실제 `HeadOps`·`MemoryStore`·`Scope`·`Search`·`Connector`로 한다.
"""

from __future__ import annotations

import json

import pytest

from harness import async_test
from hejo_app.head.connect import NO_TOPIC, Connector
from hejo_app.head.recall import Recall
from hejo_app.head.scope import Scope
from hejo_app.head.screen import clean_item
from hejo_app.head.search import Search
from hejo_app.head.tool import _FIELDS, NOT_FOUND, SECRET_TOPIC, WAKE_ACTIONS, HeadOps
from hejo_app.head.types import KIND_DECISION, KIND_TOPIC_SUMMARY, ConnectRequest, ConnectResult, HeadState, MemorySource
from hejo_app.store import Store
from .test_consolidate import FakeModel, FakeScope, make as make_consolidator, ops as model_ops
from .test_tool import FakeFiles
from .test_worker import make as make_worker

READS = ("index", "search", "read", "files")
SAMPLES = {str: "글", int: 1, bool: True, list: ["x"], object: True}  # 필수 필드의 형 → 형이 맞는 값


def make_secret(store: Store, topic_id: str) -> str:
    store.run("UPDATE topics SET secret = 1 WHERE id = ?", (topic_id,))
    return topic_id


class World:
    """헤드 hera, 직원 mira. 헤드는 일반 주제(hs-open)와 시크릿 주제(hs-secret)에서 각각 사용자 글에 답하는 중이다."""

    def __init__(self, mem, seed, store):
        self.mem, self.seed, self.store = mem, seed, store
        mem.save_state(HeadState(profile="hera"))
        self.project = seed.project("견적", members=("hera", "mira"))
        self.open = seed.topic(self.project, "일반 주제")
        self.secret = make_secret(store, seed.topic(self.project, "시크릿 대화"))
        for topic, word, session in ((self.open, "공개표식", "hs-open"), (self.secret, "비밀표식", "hs-secret")):
            seed.delivery(seed.user(topic, f"견적 {word} 질문", ["hera", "mira"]), seed.session(topic, "hera", session))
            seed.agent(topic, "mira", f"견적 {word} 답")
        self.fact = mem.add(kind=KIND_DECISION, line="견적은 금요일에 보낸다", body="지난주에 정했다", topic_id=self.open,
                            project_id=self.project, sources=(MemorySource(self.open, 1, 2, ("mira",)),))
        mem.add(kind=KIND_TOPIC_SUMMARY, line="견적 이야기", topic_id=self.open, project_id=self.project,
                sources=(MemorySource(self.open, 1, 2, ("mira",)),))
        self.scope, self.files = Scope(mem), FakeFiles()
        self.search = Search(mem, self.scope)
        self.sent: list[ConnectRequest] = []
        self.desks: list[str] = []  # 부른 창구
        connector = Connector(mem, self.scope, self.send, finance_lead=lambda: "")
        self.ops = HeadOps(mem, self.scope, self.search, connector, clean_item, files=self.files, dev=self.desk("dev"),
                           schedules=self.desk("schedules"), settings=self.desk("settings"), sms=self.desk("sms"))

    def desk(self, name: str):
        return lambda: self.desks.append(name)

    def send(self, req: ConnectRequest) -> ConnectResult:
        self.sent.append(req)
        return ConnectResult(req.topic_id, "m_x", "d_x", False, "dg_x")

    def call(self, action: str, session: str = "hs-open", **fields):
        return json.loads(self.ops.handle("hera", session, {"command": {"action": action, **fields}}))

    def dump(self) -> str:
        """DB의 모든 내용(시크릿 주제에서 부른 도구가 아무것도 남기지 않았는지 견준다)."""
        return "\n".join(self.store.conn.iterdump())


@pytest.fixture
def w(mem, seed, store) -> World:
    return World(mem, seed, store)


# -- 저장소: 시크릿 주제는 없는 것이다(AC-3.3) ----------------------------------------------------------------------------
def test_memory_store_treats_the_secret_topic_as_missing(w):
    mem = w.mem
    assert [t.id for t in mem.topics()] == [w.open]
    assert [t.id for t in mem.topics(w.project, include_archived=False)] == [w.open]
    assert mem.topic(w.open).title == "일반 주제" and mem.topic(w.secret) is None
    assert {m.topic_id for m in mem.hejo_candidates("견적")} == {w.open}
    assert (len(mem.messages(w.open)), len(mem.messages(w.secret))) == (2, 0)
    assert (mem.max_seq(w.open), mem.max_seq(w.secret)) == (2, 0)


def test_secret_messages_do_not_push_ordinary_candidates_out(w, clock):
    clock.advance(60)
    for n in range(5):
        w.seed.user(w.secret, f"견적 더 새 글 {n}", ["mira"])
    assert {m.topic_id for m in w.mem.hejo_candidates("견적", limit=2)} == {w.open}


# -- 일반 주제에서 부른 도구: 시크릿 주제가 어디에도 나오지 않는다(AC-3.3) ------------------------------------------------------
def test_tool_reads_show_the_ordinary_topic_only(w):
    for topic in (w.open, w.secret):
        w.seed.pending(topic, "mira")
    index = w.call("index")
    assert [(r["topic_id"], "waiting" in r) for r in index["rows"] if r["type"] == "topic"] == [(w.open, True)]
    found = w.call("search", query="표식", kind="conversation")
    assert {r["topic_id"] for r in found["rows"]} == {w.open} and len(found["rows"]) == 2
    memories = w.call("search", query="견적")
    assert {r["topic_id"] for r in memories["rows"]} == {w.open}
    read = w.call("read", topic_id=w.open)
    assert [r.get("text") for r in read["rows"]] == ["견적 공개표식 질문", "견적 공개표식 답", None]
    assert w.call("read", topic_id=w.secret) == {"ok": False, "error": NOT_FOUND}
    shown = json.dumps([index, found, memories, read], ensure_ascii=False)
    assert w.secret not in shown and "비밀표식" not in shown and "시크릿" not in shown


def test_head_cannot_delegate_into_or_note_on_the_secret_topic(w):
    assert w.call("connect", profile="mira", topic_id=w.secret) == {"ok": False, "error": NO_TOPIC}
    assert w.call("note", kind="decision", line="마감 금요일", topic_id=w.secret) == {"ok": False, "error": NOT_FOUND}
    assert w.sent == []
    assert w.call("connect", profile="mira", topic_id=w.open)["ok"] and [r.topic_id for r in w.sent] == [w.open]
    assert w.call("note", kind="decision", line="마감 금요일", topic_id=w.open)["ok"]


# -- 정리: 시크릿 주제의 글은 정리 모델에 가지 않는다(AC-3.3) -------------------------------------------------------------------
@async_test
async def test_summary_backfill_and_rebuild_read_the_ordinary_topic_only(w, clock):
    worker, _fake, summ = make_worker(w.mem, clock)

    async def read_topics() -> list[str]:
        summ.batches.clear()
        clock.advance(3600)
        await worker.drain()
        assert w.mem.job_counts() == {"queued": 0, "running": 0, "failed": 0}
        return [batch[0].topic_id for batch in summ.batches]

    for topic in (w.open, w.secret):
        worker.notify(topic)
    assert await read_topics() == [w.open]
    w.mem.reset_cursors()
    worker.request_backfill()
    assert await read_topics() == [w.open]
    worker.request_rebuild("all", None, "req-all", "d")
    worker.request_rebuild("topic", w.secret, "req-secret", "d")
    assert await read_topics() == [w.open]


@async_test
async def test_consolidation_neither_shows_nor_accepts_the_secret_topic(w, clock):
    clock.advance(86400)
    for topic in (w.open, w.secret):
        w.seed.user(topic, "다음 날 글", ["mira"])
    fact = {"op": "user_fact", "body": "", "keywords": []}
    model = FakeModel(model_ops(
        {**fact, "line": "시크릿 근거", "evidence": [{"topic_id": w.secret, "seq": 1}, {"topic_id": w.secret, "seq": 3}]},
        {**fact, "line": "일반 근거", "evidence": [{"topic_id": w.open, "seq": 1}, {"topic_id": w.open, "seq": 3}]},
    ), json.dumps({"verdicts": [{"index": 1, "ok": True}, {"index": 2, "ok": True}]}))
    consolidator, _, _ = make_consolidator(w.mem, FakeScope("hera"), model, clock=clock)
    result = await consolidator.run()
    assert [c["line"] for c in result["changes"]] == ["일반 근거"]
    asked = "\n".join(model.prompts)
    assert "공개표식" in asked and "비밀표식" not in asked and w.secret not in asked


# -- 시크릿 주제에서 부른 도구 ---------------------------------------------------------------------------------------------
def test_secret_session_reads_existing_memory(w):
    """AC-2.2: 이미 아는 기억은 시크릿 대화에서도 읽는다."""
    def secret(action, **fields):
        out = w.call(action, "hs-secret", **fields)
        assert out["ok"] is True and out["rows"], action
        return out["rows"]

    assert [r["topic_id"] for r in secret("index") if r["type"] == "topic"] == [w.open]
    assert w.fact.id in [r["memory_id"] for r in secret("search", query="견적")]
    assert {r["topic_id"] for r in secret("search", query="표식", kind="conversation")} == {w.open}
    assert secret("read", memory_id=w.fact.id)[0]["body"] == "지난주에 정했다"
    assert secret("read", topic_id=w.open)[0]["text"] == "견적 공개표식 질문"
    assert len(secret("files")) == 2


def test_secret_session_gets_the_index_and_related_memory(w):
    """AC-2.2: 시크릿 주제의 세션도 기억 목차와 관련 기억을 받는다."""
    plan = Recall(w.mem, w.scope, w.search).plan(w.mem.head_session("hera", "hs-secret"), "견적은 언제 보내기로 했지?")
    assert "일반 주제 — 견적 이야기" in plan.block and w.fact.id in plan.memory_ids
    assert "비밀표식" not in plan.block and "시크릿 대화" not in plan.block


def test_only_the_read_actions_are_open_in_a_secret_topic():
    assert WAKE_ACTIONS == READS


@pytest.mark.parametrize("action", [a for a in _FIELDS if a not in READS])
def test_secret_session_refuses_every_other_action(w, action):
    """AC-3.4: 읽기 동작이 아니면 모두 거절한다. 동작이 늘면 이 목록도 저절로 는다."""
    fields = {name: SAMPLES[kind] for name, kind in _FIELDS[action][0].items()}
    before = w.dump()
    assert w.call(action, "hs-secret", **fields) == {"ok": False, "error": SECRET_TOPIC}
    assert w.dump() == before
    assert w.desks == [] and w.sent == [] and w.files.calls == []
    assert w.call(action, "hs-open", **fields).get("error") != SECRET_TOPIC
