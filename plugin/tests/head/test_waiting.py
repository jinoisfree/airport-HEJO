"""헤드가 아는 대기(계약 1.9.1절 **헤드가 아는 대기**, 승인 줄이기와 헤드 전달 REQ-04 AC-01·02·04).

실제 `MemoryStore`와 심은 대기 행으로 본다. 헤드의 도구 결과에는 직원·종류·시작 시각만 있고 내용과 대기 id는 없다.
"""

from __future__ import annotations

import json

import pytest

from hejo_app.head.types import PendingWait
from .test_tool import NOW, World

LATER = "2026-01-01T00:00:10Z"
SECRETS = {"command": "rm -rf ./비밀명령", "description": "비밀설명", "tool_name": "비밀도구", "pattern_key": "비밀키",
           "questions": [{"qid": "비밀qid", "question": "비밀질문", "choices": ["비밀보기"]}]}


@pytest.fixture
def w(mem, seed, store) -> World:
    return World(mem, seed, store)


def topic_rows(w, **fields):
    return {r["topic_id"]: r for r in w.call({"action": "index", **fields})["rows"] if r["type"] == "topic"}


# -- memory_store.waits ------------------------------------------------------------------------------------------------
def test_waits_groups_open_requests_oldest_first(w, clock):
    w.seed.pending(w.t_work, "mira", "question")
    clock.advance(10)
    w.seed.pending(w.t_fin, "nova")
    w.seed.pending(w.t_work, "mira")
    clock.advance(10)
    w.seed.pending(w.t_work, "mira")
    w.seed.pending(w.t_work, "mira", "question")
    w.seed.pending(w.t_head, "mira")                                                        # 묻지 않은 주제
    w.seed.pending(w.t_fin, "mira", resolved_by="user", resolution={"choice": "deny"})      # 이미 답했다
    w.seed.pending(w.t_fin, "mira", "question", resolved_by="timeout", resolution={"answers": {}})
    assert w.mem.waits([w.t_work, w.t_fin]) == [
        PendingWait(w.t_work, "mira", "question", NOW),
        PendingWait(w.t_fin, "nova", "approval", LATER),
        PendingWait(w.t_work, "mira", "approval", LATER),
    ]
    assert w.mem.waits([]) == [] and w.mem.waits(["t_none"]) == []


def test_waits_stay_sorted_over_many_topics(w, clock):
    last = [f"t_none_{n}" for n in range(1200)] + [w.t_work]
    w.seed.pending(w.t_work, "mira")
    clock.advance(10)
    w.seed.pending(w.t_fin, "nova")
    assert [x.topic_id for x in w.mem.waits([w.t_fin, *last])] == [w.t_work, w.t_fin]


# -- index -------------------------------------------------------------------------------------------------------------
def test_index_shows_waiting_on_the_topic_row(w, clock):
    w.seed.pending(w.t_work, "mira", "question")
    clock.advance(10)
    w.seed.pending(w.t_work, "mira")
    found = topic_rows(w)
    assert found[w.t_work]["waiting"] == [{"profile": "mira", "kind": "question", "since": NOW},
                                          {"profile": "mira", "kind": "approval", "since": LATER}]
    assert all("waiting" not in row for tid, row in found.items() if tid != w.t_work)
    assert "waiting" not in topic_rows(w, project_id=w.pf)[w.t_fin]


def test_unmanaged_waits_are_hidden(w):
    w.seed.pending(w.t_work, "atlas")
    off = w.store.scalar("SELECT id FROM topics WHERE project_id = ?", (w.p_off,))
    w.seed.pending(off, "atlas", "question")
    found = topic_rows(w)
    assert off not in found and all("waiting" not in row for row in found.values())
    for topic in (w.t_work, off):
        assert w.call({"action": "read", "topic_id": topic}) == {"ok": True, "rows": []}
    w.scope.off.clear()  # 관리를 켜면 보인다
    assert topic_rows(w)[w.t_work]["waiting"] == [{"profile": "atlas", "kind": "approval", "since": NOW}]


# -- read --------------------------------------------------------------------------------------------------------------
def test_read_topic_ends_with_waiting_rows(w, clock):
    w.seed.user(w.t_work, "견적 부탁", ["mira"])
    message = {"seq": 1, "author": "user", "text": "견적 부탁", "created_at": NOW}
    assert w.call({"action": "read", "topic_id": w.t_work})["rows"] == [message]
    w.seed.pending(w.t_work, "mira")
    clock.advance(10)
    w.seed.pending(w.t_work, "mira")
    w.seed.pending(w.t_work, "mira", "question")
    waiting = [{"type": "waiting", "profile": "mira", "kind": "approval", "since": NOW},
               {"type": "waiting", "profile": "mira", "kind": "question", "since": LATER}]
    assert w.call({"action": "read", "topic_id": w.t_work})["rows"] == [message, *waiting]
    assert w.call({"action": "read", "topic_id": w.t_work, "seq_from": 5})["rows"] == waiting


def test_read_topic_keeps_waiting_rows_when_text_is_cut(w):
    w.seed.user(w.t_work, "가" * 7000, ["mira"])
    w.seed.pending(w.t_work, "mira")
    text, waiting = w.call({"action": "read", "topic_id": w.t_work})["rows"]
    assert text["truncated"] is True and waiting["type"] == "waiting"


# -- connect -----------------------------------------------------------------------------------------------------------
def test_connect_tells_that_the_agent_is_already_waiting(w):
    w.seed.pending(w.t_work, "mira")
    w.seed.pending(w.t_work, "nova", "question")  # 넘긴 직원의 대기만 알린다
    w.seed.pending(w.t_fin, "mira", "question")   # 다른 주제의 대기는 이 일을 막지 않는다
    row, = w.call({"action": "connect", "profile": "mira", "topic_id": w.t_work})["rows"]
    assert row["waiting"] == [{"profile": "mira", "kind": "approval", "since": NOW}]


def test_connect_without_earlier_waiting_has_no_key(w):
    w.seed.pending(w.t_fin, "mira")
    existing, = w.call({"action": "connect", "profile": "mira", "topic_id": w.t_work})["rows"]
    new, = w.call({"action": "connect", "profile": "mira", "project_id": w.p1, "title": "새 견적"})["rows"]
    assert set(existing) == set(new) == {"topic_id", "message_id", "profile", "created_topic"}


def test_repeated_connect_does_not_report_the_delegated_work_itself(w):
    command = {"action": "connect", "profile": "mira", "topic_id": w.t_work}
    first = w.call(command)
    delivery = w.store.scalar("SELECT target_delivery_id FROM head_delegations")
    w.store.run("UPDATE deliveries SET state = 'running' WHERE id = ?", (delivery,))
    w.seed.pending(w.t_work, "mira", delivery_id=delivery)  # 넘긴 일이 시작된 뒤 스스로 물었다
    assert w.call(command) == first


# -- 내용은 싣지 않는다 ---------------------------------------------------------------------------------------------------
def test_waiting_never_carries_content_or_ids(w):
    ids = [w.seed.pending(w.t_work, "mira", kind, payload=SECRETS) for kind in ("approval", "question")]
    for command in ({"action": "index"}, {"action": "read", "topic_id": w.t_work},
                    {"action": "connect", "profile": "mira", "topic_id": w.t_work}):
        raw = w.ops.handle("hera", "hs-1", {"command": command})
        assert json.loads(raw)["ok"] is True and '"since"' in raw
        assert "비밀" not in raw and all(i not in raw for i in ids), command
