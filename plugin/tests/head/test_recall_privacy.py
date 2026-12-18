"""합성 대화만 넣은 임시 저장소로 헤드의 근거와 재전달 경계를 확인한다."""

import json
from types import SimpleNamespace

import pytest

from hejo_app.head.connect import Connector, PRIVATE_SESSION
from hejo_app.head.recall import Recall
from hejo_app.head.recall_service import RecallService
from hejo_app.head.scope import Scope
from hejo_app.head.screen import clean_item
from hejo_app.head.search import Search
from hejo_app.head.tool import HeadOps
from hejo_app.head.types import ClaudeMemory


@pytest.fixture
def world(mem, seed, tmp_path, clock):
    service = RecallService(tmp_path, mem, clock, guard=lambda: True)
    scope = Scope(mem, external=service)
    scope.assign("hera", "")
    scope.set_managed("atlas", False)
    topic = seed.topic(seed.project(members=("hera", "atlas", "mira")))
    sid = seed.session(topic, "hera", "session")
    seed.delivery(seed.user(topic, "계획 확인", ["hera"]), sid)
    seed.agent(topic, "atlas", "출시 범위 밖")
    seed.agent(topic, "mira", "출시 작업 완료")
    sent = []
    connector = Connector(mem, scope, sent.append, finance_lead=lambda: "", external=service)
    search = Search(mem, scope)
    ops = HeadOps(mem, scope, search, connector, clean_item, external=service)

    def call(action, **fields):
        return json.loads(ops.handle("hera", "session", {"command": dict(action=action, **fields)}))

    def configure(revision, model):
        service.handle(dict(op="configure", revision=revision, source="first", device="local",
                            consent=True, kind="claude_app", model=model, backup=False))

    configure(0, False)
    rows = []
    for day, (role, text) in enumerate([("assistant", "월요일 제안"), ("user", "화요일 확정"),
                                         ("user", "목요일로 변경"), ("assistant", "금요일 제안")], 1):
        at = f"2026-05-0{day}T00:00:00Z"
        rows.append(dict(id=str(day), conversation="release", branch="main", at=at, modified=at,
                         role=role, text="출시 " + text))
    service.store.ingest(1, "first", "local", rows[::-1], at)
    yield SimpleNamespace(service=service, scope=scope, sent=sent, call=call, configure=configure,
                          flags=mem.session_flags(sid), topic=topic, search=search, connector=connector)
    service.store.close()


def test_conversation_evidence_and_revocation(world, mem):
    w = world
    query = dict(kind="conversation", query="출시")
    recall = Recall(mem, w.scope, w.search, external=w.service)
    assert "목요일" not in recall.plan(w.flags, "출시").block
    local = w.call("search", **query)["rows"]
    assert [r["text"] for r in local] == ["출시 작업 완료"]
    assert not w.service.is_private(w.flags)
    w.configure(1, True)
    rows = w.call("search", **query)["rows"]
    assert rows[0]["text"] == "출시 목요일로 변경"
    assert rows[0]["role"] == "user" and rows[0]["at"] == "2026-05-03T00:00:00Z"
    assert rows[0]["source"] == "first" and rows[0]["branch"] and rows[0]["conversation"]
    assert any(r["role"] == "assistant" and "금요일" in r["text"] for r in rows)
    mid = rows[0]["memory_id"]
    assert w.call("read", memory_id=mid)["rows"] == [rows[0]]
    assert w.call("search", kind="conversation", refresh=True, query="")["ok"]
    assert w.service.status()["sources"][0]["state"] == "pending"
    w.configure(2, False)
    assert not w.call("read", memory_id=mid)["ok"]
    assert w.call("search", **query)["rows"] == local
    assert w.service.is_private(w.flags)


def test_private_retry_and_derived_summary(world, seed, mem):
    w = world
    w.configure(1, True)
    private = w.call("search", kind="conversation", query="출시")["rows"][0]
    seed.agent(w.topic, "hera", "출시 요약은 목요일")
    for _ in range(2):
        for args in ({}, {"instruction": "목요일", "note": "요약", "file_ids": ["f"],
                          "memory_ids": [private["memory_id"]]}):
            assert w.call("connect", topic_id=w.topic, profile="mira", **args)["error"] == PRIVATE_SESSION
    assert w.sent == []
    assert w.call("note", kind="user_fact", line="목요일")["error"] == PRIVATE_SESSION
    assert w.call("file_save", path="unused")["error"] == PRIVATE_SESSION
    assert not mem.items()
    assert "목요일" not in str(w.call("read", topic_id=w.topic))
    assert "목요일" not in str(w.scope.filter(mem.hejo_candidates("요약")))
    assert "목요일" not in w.connector.delivery_brief(json.dumps(
        {"hejo_brief": 1, "text": "", "claude_ids": [private["memory_id"]]}))


def test_joint_auto_budget_and_repeat(world, mem, tmp_path):
    w = world
    w.configure(1, True)
    mem.save_claude_settings(0, [{"path": str(tmp_path), "enabled": True}])
    folder = ClaudeMemory("folder-id", "folder", "memo", "출시 일정", "project", "가" * 1800, "")
    reader = SimpleNamespace(changed_after=lambda previous: ([], {}), search=lambda text, limit: [folder])
    recall = Recall(mem, w.scope, w.search, claude=reader, external=w.service)
    plan = recall.plan(w.flags, "출시")
    assert "목요일" in plan.block and "출시 일정" in plan.block
    assert len(plan.claude_ids) == 3 and len(plan.block[plan.block.index("[클로드 기억]"):]) <= 1200
    assert w.service.is_private(w.flags)
    recall.commit(w.flags, plan)
    again = recall.plan(mem.session_flags(w.flags.topic_session_id), "출시")
    assert not set(plan.claude_ids).intersection(again.claude_ids)
    w.scope.assign("mira", "")
    assert not recall.plan(w.flags, "출시").block
    assert not w.call("search", kind="conversation", query="출시")["ok"]
