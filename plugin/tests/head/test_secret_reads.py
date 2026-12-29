"""보이지 않는 주제의 글·답·제목이 나갈 수 있는 길(계약 6절 **시크릿 대화**의 헤드). `test_secret_topic.py`가 보지 않는 길만 본다.

길마다 먼저 보이는 것을 확인한 뒤 같은 주제를 세 가지로 감춘다(`hide`): 시크릿이 됨, 주제가 도중에 지워짐, 주제 행만 없음(시크릿이었는지
알 수 없음). 시크릿 여부는 만들 때 정해지고 바뀌지 않으므로 실제로는 처음부터 감춰져 있다. 여기서는 막는 판정이 그 길에 있는지를 본다.
시험의 설명 끝 `[판정]`은 그것을 빼면 그 시험이 실패하는 자리다.
"""

from __future__ import annotations

import json

import pytest

from harness import async_test
from hejo_app.head.connect import NO_TOPIC
from hejo_app.head.dev_knowledge import DevKnowledge, Refused
from hejo_app.head.recall import Recall
from hejo_app.head.relay import Relay
from hejo_app.head.tool import NOT_FOUND, SECRET_TOPIC
from hejo_app.head.types import KIND_DECISION, MemorySource
from hejo_app.store import Store

from .test_consolidate import FakeModel, FakeScope, make as make_consolidator
from .test_scope import World as ZoneWorld
from .test_secret_topic import World, make_secret
from .test_worker import make as make_worker, office  # noqa: F401 - office는 고정 장치다


def hide(store: Store, topic_id: str, how: str) -> None:
    if how == "secret":
        make_secret(store, topic_id)
        return
    if how == "no_row":  # 글과 기억은 남고 주제 행만 없다
        store.run("PRAGMA foreign_keys = OFF")
    store.run("DELETE FROM topics WHERE id = ?", (topic_id,))
    store.run("PRAGMA foreign_keys = ON")


hidden = pytest.mark.parametrize("how", ["secret", "deleted", "no_row"])


class Reads(World):
    """감출 주제는 `open`(글 1·2에 "공개표식")이고, 헤드는 다른 일반 주제 `room`(세션 hs-room)에서 답하는 중이다."""

    def __init__(self, mem, seed, store):
        super().__init__(mem, seed, store)
        self.room = seed.topic(self.project, "관제실")
        self.asked = seed.user(self.room, "견적 관제실표식", ["hera"])
        self.turn = seed.delivery(self.asked, seed.session(self.room, "hera", "hs-room"))
        question, answer = (m.id for m in mem.messages(self.open))
        self.words = (question, answer)
        self.done = seed.delivery(question, seed.session(self.open, "mira", "hs-mira"), state="done")
        store.run("UPDATE deliveries SET reply_message_id = ? WHERE id = ?", (answer, self.done))

    def ask(self, action: str, **fields):
        return self.call(action, "hs-room", **fields)


@pytest.fixture
def r(mem, seed, store) -> Reads:
    return Reads(mem, seed, store)


# -- 저장소의 읽기 -------------------------------------------------------------------------------------------------------
@hidden
def test_no_read_of_the_store_gives_a_word_of_the_topic(r, how):
    """글을 읽는 함수 전부와 넘긴 일의 답. [`_open_topic`: `_DONE_MSG`(messages·candidates·message·max_seq), `_SOURCE_MSG`(source·
    source_meta), `reply_of`]"""
    mem, source = r.mem, MemorySource(r.open, 1, 2)
    reads = {
        "messages": lambda: mem.messages(r.open),
        "candidates": lambda: [m for m in mem.hejo_candidates("표식") if m.topic_id == r.open],
        "message": lambda: [m for m in map(mem.message, r.words) if m],
        "max_seq": lambda: mem.max_seq(r.open),
        "source": lambda: mem.source_messages(source),
        "source_meta": lambda: mem.source_messages(source, text=False),
        "reply": lambda: mem.reply_of(r.done),
        "topic": lambda: mem.topic(r.open),
        "topics": lambda: [t for t in mem.topics() if t.id == r.open],
    }
    assert all(read() for read in reads.values()) and mem.secret_topic(r.open) is False
    hide(r.store, r.open, how)
    assert [name for name, read in reads.items() if read()] == []
    assert mem.secret_topic(r.open) is True
    assert {m.topic_id for m in mem.hejo_candidates("표식")} == {r.room}  # 보이는 주제는 그대로다


# -- 헤드 도구 -----------------------------------------------------------------------------------------------------------
@hidden
def test_head_tools_show_nothing_of_the_topic(r, how):
    """목차, 대화 검색, 주제 읽기, 넘기기(브리핑), 적기. [`_DONE_MSG`의 `_open_topic`: 대화 검색. `topic()`의 `t.secret = 0`: 읽기·
    넘기기·적기. `topics()`의 `t.secret = 0`: 목차]"""
    def listed():
        return [row["topic_id"] for row in r.ask("index")["rows"] if row["type"] == "topic"]

    def found():
        return {row["topic_id"] for row in r.ask("search", query="표식", kind="conversation")["rows"]}

    assert r.open in listed() and found() == {r.open, r.room}
    hide(r.store, r.open, how)
    assert listed() == [r.room] and found() == {r.room}
    assert r.ask("read", topic_id=r.open) == {"ok": False, "error": NOT_FOUND}
    assert r.ask("connect", profile="mira", topic_id=r.open) == {"ok": False, "error": NO_TOPIC}
    assert r.ask("note", kind="decision", line="마감 금요일", topic_id=r.open) == {"ok": False, "error": NOT_FOUND}
    assert r.sent == []


def test_a_title_the_user_gave_to_a_secret_topic_is_not_listed(r):
    """시크릿 주제의 이름은 사용자가 바꿀 수 있다. 제목이 "시크릿 대화"인지로 거르면 안 된다. [`topics()`의 `t.secret = 0`]"""
    r.store.run("UPDATE topics SET title = '비밀제목' WHERE id = ?", (r.secret,))
    plan = Recall(r.mem, r.scope, r.search).plan(r.mem.head_session("hera", "hs-room"), "비밀제목 일을 알려줘")
    for shown in (json.dumps(r.ask("index"), ensure_ascii=False), plan.block):
        assert "일반 주제" in shown and "비밀제목" not in shown and r.secret not in shown


def test_a_topic_deleted_after_the_session_was_read_takes_no_writes(r, monkeypatch):
    """세션을 확인한 뒤 주제가 지워지면 시크릿이었는지 알 수 없다. 쓰기는 받지 않는다. [`secret_topic`이 없는 주제에 참인 것]"""
    flags = r.mem.head_session("hera", "hs-room")
    hide(r.store, r.room, "deleted")
    monkeypatch.setattr(r.mem, "head_session", lambda profile, session: flags)
    before = r.dump()
    for action, fields in (("note", {"kind": "decision", "line": "마감 금요일"}), ("zone", {"memory_id": r.fact.id, "in": True}),
                           ("dev_start", {"title": "일", "instruction": "글"})):
        assert r.ask(action, **fields) == {"ok": False, "error": SECRET_TOPIC}
    assert r.dump() == before and r.desks == []


# -- 중계 ---------------------------------------------------------------------------------------------------------------
@hidden
def test_relay_does_not_carry_the_answer_or_the_title(r, how):
    """넘긴 일의 답과 주제 이름, 자세히 보기 링크. [`reply_of`의 `_open_topic`: 보고 글. `topic()`의 `t.secret = 0`: 링크]"""
    posts = []
    relay = Relay(r.mem, r.scope, posts.append)
    d = r.mem.delegation_add(
        head_profile="hera", origin_topic_id=r.room, origin_message_id=r.asked, origin_delivery_id=r.turn,
        origin_session_id=r.mem.head_session("hera", "hs-room").topic_session_id, target_profile="mira", target_topic_id=r.open,
        target_message_id=r.words[0], target_delivery_id=r.done, created_topic=False, digest="dg", round=0)
    assert "견적 공개표식 답" in relay.text(d.id) and "일반 주제" in relay.text(d.id) and len(relay.links(r.turn)) == 1
    hide(r.store, r.open, how)
    assert relay.text(d.id) is None and relay.links(r.turn) == []
    relay.completed(r.done)
    assert relay.catch_up() == 0 and posts == []


# -- 기억 정리와 요약 -----------------------------------------------------------------------------------------------------
@hidden
@async_test
async def test_a_topic_hidden_while_its_work_waits_is_not_read_by_the_models(r, clock, how):
    """정리 작업이 등록된 뒤 감춰져도 요약·지난 대화 읽기·다시 만들기·정리 시간의 물음에 글이 없다. 묻는 사이에 지워진 것은
    `test_worker.py`와 `test_consolidate.py`가 본다. [`topic()`·`topics()`의 `t.secret = 0`과 `_DONE_MSG`의 `_open_topic`을 함께 뺄 때]"""
    worker, _fake, summ = make_worker(r.mem, clock)
    for topic in (r.open, r.room):
        worker.notify(topic)
    worker.request_backfill()
    worker.request_rebuild("all", None, "req-all", "d")
    worker.request_rebuild("topic", r.open, "req-open", "d")
    hide(r.store, r.open, how)
    clock.advance(3600)
    await worker.drain()
    assert r.mem.job_counts() == {"queued": 0, "running": 0, "failed": 0}
    read = [m.text for batch in summ.batches for m in batch]
    assert "견적 관제실표식" in read and not [text for text in read if "공개표식" in text]

    model = FakeModel()
    consolidator, _, _ = make_consolidator(r.mem, FakeScope("hera"), model, clock=clock)
    await consolidator.run()
    asked = "\n".join(model.prompts)
    assert "견적 관제실표식" in asked and "공개표식" not in asked


# -- 개발팀장: 「HEJO 개발」 구역, 지식, 팀장 대화의 글 -----------------------------------------------------------------------
@hidden
def test_the_lead_reads_nothing_of_the_topic(office, how):  # noqa: F811
    """팀장 대화(T1)의 결정과 그 원문, 이미 건넨 것, 대화의 글, 시험 과제의 답, 헤드 목차의 구역 건수.
    [`_SOURCE_MSG`의 `_open_topic`: 구역·지식·원문·건넨 것·건수. `Scope.lead_texts`의 `hidden`: 대화의 글.
    `Scope.private_answers`의 `secret_topic`: 시험 과제의 답(세션이 남아 있는 secret·no_row)]"""
    o = office
    know, source = DevKnowledge(o.mem, o.scope), o.src(o.t1, 1, 2)
    mid = ZoneWorld.add(o, "검수는 30분", source, route="auto")  # 주제에 붙이지 않아 주제가 지워져도 항목은 남는다
    o.seed.session(o.t1, "lead")
    row, = know.index().result["rows"]
    mark, texts = row["sources"][0]["source"], o.mem.messages(o.t1)
    given = {"refs": [row["ref"]], "ranges": [[o.t1, 1, 2]]}
    assert o.why(mid) is None and know.source(mark).result["text"] and o.scope.source_text_ok(source, o.links)
    assert know.revoked(given) == 0 and know.talk(texts, o.links) == texts and know.private(o.t1, "lead") is False
    assert o.counts()["in"] == 1

    hide(o.mem.store, o.t1, how)
    assert o.why(mid) == ("no_source" if how == "deleted" else "source_gone")
    assert know.index().result["rows"] == know.search("검수", old=True).result["rows"] == []
    for read, ref in ((know.read, row["ref"]), (know.source, mark)):
        with pytest.raises(Refused):
            read(ref)
    assert know.revoked(given) == 2 and not o.scope.source_text_ok(source, o.links)
    assert know.talk(texts, o.links) == [] and know.private(o.t1, "lead") is True
    assert o.counts()["in"] == 0


@hidden
def test_the_title_of_the_topic_is_not_given_with_another_memory(office, how):  # noqa: F811
    """관제실에서 적은 기억에는 이어진 개발의 이름(팀장 대화의 제목)이 함께 나간다. [`topic()`의 `t.secret = 0`]"""
    o = office
    know = DevKnowledge(o.mem, o.scope)
    o.raw("UPDATE topics SET title = '비밀제목' WHERE id = ?", o.t1)
    item = o.mem.get(ZoneWorld.add(o, "관제실에서 정한 것", o.src(o.t3, 1, 1), route="note", kind=KIND_DECISION))
    row, = know.index().result["rows"]
    assert row["dev"] == ["비밀제목"] and row["line"] == item.line
    hide(o.mem.store, o.t1, how)
    row, = know.index().result["rows"]
    assert row["dev"] == [] and row["line"] == item.line
