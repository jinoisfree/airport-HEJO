"""헤드 기억 저장소(`memory_store.MemoryStore`) 단위 시험. 임시 DB만 쓴다."""

from __future__ import annotations

import json

import pytest

from hejo_app.head.memory_store import MemoryStore
from hejo_app.head.types import HeadState, MemorySource, MemoryLink, ConnectResult


@pytest.fixture
def ms(store) -> MemoryStore:
    return MemoryStore(store)


@pytest.fixture
def topic(seed):
    pid = seed.project("앱")
    return pid, seed.topic(pid, "정산 화면")


# -- 상태 ---------------------------------------------------------------------------------------------------------
def test_state_default_and_roundtrip(ms):
    assert ms.state() == HeadState()
    st = HeadState(profile="mira", memory_profile="atlas", revision=3, maint_session_id="s1", paused_until="2026-01-01T01:00:00Z",
                   pause_reason="rate_limit", hour_window="2026-01-01T00", hour_turns=2)
    ms.save_state(st)
    assert ms.state() == st
    assert MemoryStore(ms.store).state() == st


def test_scope_rows(ms):
    assert ms.scope_rows() == {}
    ms.set_scope("atlas", False)
    ms.set_scope("mira", True)
    ms.set_scope("atlas", True)
    assert ms.scope_rows() == {"atlas": True, "mira": True}


def test_fts_attribute_follows_store_and_can_be_overridden(store):
    ms = MemoryStore(store)
    assert ms.fts is store.head_fts
    ms.fts = False
    assert ms.fts is False and MemoryStore(store).fts is store.head_fts


# -- 항목 추가·수정·이력·되돌리기 ---------------------------------------------------------------------------------
def test_add_update_history_restore(ms, topic, clock):
    pid, tid = topic
    src = (MemorySource(tid, 1, 4, ("atlas", "mira")),)
    item = ms.add(kind="decision", line="정산은 월말", body="본문", keywords=("정산", "월말"), project_id=pid, topic_id=tid,
                  sensitive=True, sources=src, run_id="s_1", reason="summary")
    assert item.id.startswith("mem_") and len(item.id) == 16
    assert (item.version, item.status, item.keywords, item.sensitive, item.user_confirmed) == (1, "active", ("정산", "월말"), True, False)
    assert item.created_at == item.updated_at == "2026-01-01T00:00:00Z"
    assert ms.sources(item.id) == src
    assert ms.store.scalar("SELECT keywords FROM head_memory WHERE id = ?", (item.id,)) == "정산\n월말"
    h = ms.history(item.id)
    assert [(e.version, e.snapshot, e.run_id, e.reason) for e in h] == [(1, None, "s_1", "summary")]

    clock.advance(60)
    new_src = (MemorySource(tid, 5, 6, ("mira",)),)
    up = ms.update(item.id, run_id="c_1", reason="edit", sources=new_src, line="정산은 15일", keywords=("정산",),
                   user_confirmed=True)
    assert (up.version, up.line, up.keywords, up.user_confirmed, up.updated_at) == (2, "정산은 15일", ("정산",), True, "2026-01-01T00:01:00Z")
    assert up.created_at == "2026-01-01T00:00:00Z"
    assert ms.sources(item.id) == new_src
    h = ms.history(item.id)
    assert [(e.version, e.run_id, e.reason) for e in h] == [(1, "s_1", "summary"), (2, "c_1", "edit")]
    snap = h[1].snapshot
    assert snap["line"] == "정산은 월말" and snap["keywords"] == ["정산", "월말"] and snap["version"] == 1
    assert snap["sources"] == [{"topic_id": tid, "seq_from": 1, "seq_to": 4, "profiles": ["atlas", "mira"]}]

    ms.restore(h[1])
    back = ms.get(item.id)
    assert (back.version, back.line, back.keywords, back.user_confirmed) == (3, "정산은 월말", ("정산", "월말"), False)
    assert ms.sources(item.id) == src
    assert ms.history(item.id)[-1].reason == "revert"

    ms.restore(h[0])  # 첫 이력(snapshot None) → 항목이 없어진다
    assert ms.get(item.id) is None and ms.history(item.id) == () and ms.sources(item.id) == ()


def test_update_errors(ms):
    item = ms.add(kind="user_fact", line="커피를 좋아함")
    with pytest.raises(ValueError):
        ms.update(item.id, nope=1)
    with pytest.raises(ValueError):
        ms.update(item.id, version=5)
    with pytest.raises(KeyError):
        ms.update("mem_missing", line="x")
    assert ms.get(item.id).version == 1


def test_restore_deleted_item_recreates(ms, topic):
    pid, tid = topic
    item = ms.add(kind="open_item", line="할 일", topic_id=tid, project_id=pid, sources=(MemorySource(tid, 1, 2),))
    ms.update(item.id, status="removed", run_id="c_9")
    entry = ms.run_entries("c_9")[0]
    ms.delete(item.id)
    ms.restore(entry)
    again = ms.get(item.id)
    assert (again.status, again.line, again.topic_id) == ("active", "할 일", tid)
    assert ms.sources(item.id) == (MemorySource(tid, 1, 2),)


def test_touch_keeps_version_and_updated_at(ms, clock):
    a = ms.add(kind="user_fact", line="가")
    clock.advance(30)
    ms.touch([a.id, a.id, "mem_missing"])
    got = ms.get(a.id)
    assert (got.use_count, got.last_used_at, got.version, got.updated_at) == (1, "2026-01-01T00:00:30Z", 1, "2026-01-01T00:00:00Z")
    assert len(ms.history(a.id)) == 1


# -- 출처·연결 ----------------------------------------------------------------------------------------------------
def test_sources_of_and_links(ms, topic):
    _, tid = topic
    a = ms.add(kind="decision", line="A", sources=(MemorySource(tid, 1, 2, ("mira",)),))
    b = ms.add(kind="decision", line="B")
    assert ms.sources_of([a.id, b.id, "mem_x"]) == {a.id: (MemorySource(tid, 1, 2, ("mira",)),), b.id: (), "mem_x": ()}
    ms.link(b.id, a.id, "supersedes")
    ms.link(b.id, a.id, "supersedes", "새 결정")
    ms.link(a.id, b.id, "related")
    assert ms.links(a.id) == (MemoryLink(b.id, a.id, "supersedes", "새 결정"), MemoryLink(a.id, b.id, "related", ""))
    assert ms.links(b.id) == ms.links(a.id)
    with pytest.raises(ValueError):
        ms.link(a.id, b.id, "unknown")
    ms.delete(a.id)
    assert ms.links(b.id) == ()


# -- items 거르기·순서 --------------------------------------------------------------------------------------------
def test_items_filters_and_order(ms, seed, clock):
    pid = seed.project("앱")
    t1, t2 = seed.topic(pid, "하나"), seed.topic(pid, "둘")
    a = ms.add(kind="decision", line="a", topic_id=t1, project_id=pid)
    b = ms.add(kind="open_item", line="b", topic_id=t2, project_id=pid)  # 같은 시각 → 만든 순서의 역순
    clock.advance(10)
    c = ms.add(kind="user_fact", line="c")
    d = ms.add(kind="decision", line="d", topic_id=t1, project_id=pid)
    ms.update(d.id, status="archived")
    e = ms.add(kind="decision", line="e")
    ms.update(e.id, status="removed")

    assert [i.line for i in ms.items()] == ["c", "b", "a"]
    assert [i.line for i in ms.items(statuses=("active", "archived"))] == ["d", "c", "b", "a"]
    assert [i.line for i in ms.items(kinds=("decision",))] == ["a"]
    assert [i.line for i in ms.items(topic_id=t1, statuses=("active", "archived"))] == ["d", "a"]
    assert [i.line for i in ms.items(project_id=pid)] == ["b", "a"]
    assert [i.line for i in ms.items(updated_after="2026-01-01T00:00:00Z")] == ["c"]
    assert [i.line for i in ms.items(limit=1, offset=1)] == ["b"]
    assert [i.line for i in ms.items(offset=2)] == ["a"]
    assert ms.count() == 3 and ms.count(kinds=("decision",), statuses=("active", "archived")) == 2
    assert ms.count(statuses=("removed",)) == 1


# -- match --------------------------------------------------------------------------------------------------------
def _match_both(ms, terms):
    first = ms.match(terms)
    fts = ms.fts
    ms.fts = False
    second = ms.match(terms)
    ms.fts = fts
    assert first == second
    return first


def test_match_korean_two_chars_keywords_and_case(ms, topic):
    pid, tid = topic
    a = ms.add(kind="decision", line="정산 주기는 월말", body="Billing Cycle 확정", topic_id=tid, project_id=pid)
    b = ms.add(kind="open_item", line="화면 정리", keywords=("결제모듈", "billing"))
    ms.add(kind="user_fact", line="관계없음")
    assert ms.store.head_fts is True
    assert _match_both(ms, ["정산"]) == {a.id: 1}
    assert _match_both(ms, ["결제모듈"]) == {b.id: 1}
    assert _match_both(ms, ["BILLING", "cycle", "정산", "없는말"]) == {a.id: 3, b.id: 1}
    assert _match_both(ms, ["", "  "]) == {}


def test_match_wildcards_and_quotes(ms):
    a = ms.add(kind="decision", line="할인 50% 적용")
    b = ms.add(kind="decision", line="file_name 규칙")
    c = ms.add(kind="decision", line="5000 적용 filexname")
    d = ms.add(kind="decision", line='그가 "좋다"고 함')
    assert _match_both(ms, ["0%"]) == {a.id: 1}
    assert _match_both(ms, ["50% 적용"]) == {a.id: 1}
    assert _match_both(ms, ["e_n"]) == {b.id: 1}
    assert _match_both(ms, ["file_name"]) == {b.id: 1}
    assert _match_both(ms, ['"좋다"']) == {d.id: 1}
    assert _match_both(ms, ["\\"]) == {}
    assert c.id not in _match_both(ms, ["%", "_"])


def test_topic_delete_removes_memory_everywhere(ms, topic):
    pid, tid = topic
    a = ms.add(kind="topic_summary", line="정산 화면 요약입니다", topic_id=tid, project_id=pid, sources=(MemorySource(tid, 1, 1),))
    keep = ms.add(kind="user_fact", line="정산 담당자는 사용자")
    assert set(_match_both(ms, ["정산", "요약입니"])) == {a.id, keep.id}
    with ms.txn():
        ms.store.run("DELETE FROM topics WHERE id = ?", (tid,))
    assert ms.get(a.id) is None
    assert [i.id for i in ms.items()] == [keep.id]
    assert _match_both(ms, ["정산", "요약입니"]) == {keep.id: 1}
    assert ms.store.scalar("SELECT COUNT(*) FROM head_memory_fts WHERE head_memory_fts MATCH '\"요약입니\"'") == 0


# -- runs·trim_history --------------------------------------------------------------------------------------------
def test_runs_and_trim_history(ms):
    a = ms.add(kind="decision", line="v1", run_id="s_1")
    for n in range(2, 6):
        ms.update(a.id, run_id=f"c_{n}", line=f"v{n}")
    assert ms.runs(10) == ["c_5", "c_4", "c_3", "c_2"]
    assert ms.runs(2) == ["c_5", "c_4"]
    assert [e.version for e in ms.run_entries("c_3")] == [3]
    assert ms.trim_history(3, 2) == 2
    assert [(e.version, e.run_id) for e in ms.history(a.id)] == [(3, None), (4, "c_4"), (5, "c_5")]
    assert ms.runs(10) == ["c_5", "c_4"]
    assert ms.trim_history(3, 2) == 0


# -- 작업 ---------------------------------------------------------------------------------------------------------
def test_enqueue_merges_and_request_id(ms):
    j1 = ms.enqueue("summarize", "t1", not_before="2026-01-01T00:00:20Z")
    j2 = ms.enqueue("summarize", "t1", not_before="2026-01-01T00:00:40Z")
    assert j2.id == j1.id and j2.not_before == "2026-01-01T00:00:40Z" and j1.id.startswith("hjob_")
    assert ms.enqueue("summarize", "t1", not_before="2026-01-01T00:00:10Z").not_before == "2026-01-01T00:00:40Z"
    assert ms.enqueue("summarize", "t2").id != j1.id
    r1 = ms.enqueue("rebuild", "all", request_id="req-1", digest="d1")
    r2 = ms.enqueue("rebuild", "all", request_id="req-1", digest="d2")
    assert r2 == r1 and r1.digest == "d1"
    assert ms.enqueue("rebuild", "all", request_id="req-2").id != r1.id
    assert ms.job_by_request("req-1") == r1 and ms.job_by_request("none") is None
    assert ms.job_counts() == {"queued": 4, "running": 0, "failed": 0}


def test_claim_order_not_before_retry_release_fail(ms, clock):
    late = ms.enqueue("summarize", "t1", not_before="2026-01-01T00:01:00Z")
    first = ms.enqueue("backfill")
    second = ms.enqueue("consolidate")
    got = ms.claim()
    assert (got.id, got.state, got.attempts) == (first.id, "running", 1)
    assert ms.claim().id == second.id
    assert ms.claim() is None  # late는 아직
    ms.release(first.id)
    assert (ms.job(first.id).state, ms.job(first.id).attempts) == ("queued", 0)
    assert ms.claim().id == first.id
    ms.retry(first.id, "hermes_error", "2026-01-01T00:05:00Z")
    j = ms.job(first.id)
    assert (j.state, j.attempts, j.error_code, j.not_before) == ("queued", 1, "hermes_error", "2026-01-01T00:05:00Z")
    clock.advance(60)
    assert ms.claim().id == late.id
    assert ms.claim() is None
    ms.fail(second.id, "format")
    ms.finish(late.id, {"items": 2, "글": "값"})
    assert ms.job(late.id).result == {"items": 2, "글": "값"} and ms.job(late.id).state == "done"
    assert ms.job_counts() == {"queued": 1, "running": 0, "failed": 1}


def test_requeue_running_and_trim_jobs(ms, clock):
    a, b, c = ms.enqueue("backfill"), ms.enqueue("consolidate"), ms.enqueue("purge", "atlas")
    ms.claim(), ms.claim()
    assert ms.requeue_running() == 2
    assert {ms.job(a.id).state, ms.job(b.id).state} == {"queued"} and ms.job(a.id).attempts == 1
    ms.claim()
    ms.finish(a.id)
    ms.claim()
    ms.fail(b.id, "x")
    clock.advance(100)
    ms.claim()
    ms.finish(c.id)
    assert ms.trim_jobs("2026-01-01T00:01:00Z") == 2
    assert ms.job(a.id) is None and ms.job(b.id) is None and ms.job(c.id) is not None


# -- 대화 읽기 ----------------------------------------------------------------------------------------------------
def test_messages_filters(ms, seed, store):
    pid = seed.project("금융", kind="finance", lead="mira")
    tid = seed.topic(pid, "가계부")
    u1 = seed.user(tid, "정산 해줘", ["mira"])
    a1 = seed.agent(tid, "mira", "했어요")
    seed.agent(tid, "mira", "진행 중", state="streaming")
    seed.agent(tid, "mira", "실패", state="failed")
    cleared = seed.user(tid, "지운 글", ["mira"])
    store.run("UPDATE messages SET cleared = 1 WHERE id = ?", (cleared,))
    seed.agent(tid, "mira", "")
    seed._message(tid, "customer", None, None, "고객 글", "completed")
    u2 = seed.user(tid, "다음", ["mira", "atlas"])
    got = ms.messages(tid)
    assert [(m.id, m.seq, m.author_kind) for m in got] == [(u1, 1, "user"), (a1, 2, "agent"), (u2, 8, "user")]
    assert got[0].recipients == ("mira",) and got[1].recipients == () and got[1].author_profile == "mira"
    assert [m.id for m in ms.messages(tid, after_seq=1, upto_seq=7)] == [a1]
    assert ms.max_seq(tid) == 8 and ms.max_seq("none") == 0
    assert ms.message(cleared) is None and ms.message(u2).text == "다음"
    t = ms.topic(tid)
    assert (t.finance, t.title, t.flight_no, t.archived) == (True, "가계부", 1, False)
    p = ms.project(pid)
    assert (p.finance, p.lead_profile, p.members) == (True, "mira", ("mira", "atlas"))


def test_topics_order_and_archived(ms, seed, clock):
    pid = seed.project("앱")
    t1, t2, t3 = seed.topic(pid, "하나"), seed.topic(pid, "둘"), seed.topic(pid, "셋", archived=True)
    seed.user(t1, "a", ["mira"])
    clock.advance(5)
    seed.user(t3, "b", ["mira"])
    assert [t.id for t in ms.topics()] == [t3, t1, t2]
    assert [t.id for t in ms.topics(pid, include_archived=False)] == [t1, t2]
    assert ms.topics("none") == [] and [p.id for p in ms.projects()] == [pid]


def test_cursor(ms, topic):
    _, tid = topic
    assert ms.cursor(tid) == 0
    ms.set_cursor(tid, 4)
    ms.set_cursor(tid, 7)
    assert ms.cursor(tid) == 7
    ms.reset_cursors(tid)
    assert ms.cursor(tid) == 0
    ms.set_cursor(tid, 2)
    ms.reset_cursors()
    assert ms.cursor(tid) == 0


def test_last_activity_at(ms, seed, store, clock):
    assert ms.last_activity_at() is None
    pid = seed.project("앱")
    tid = seed.topic(pid)
    sid = seed.session(tid, "mira")
    did = seed.delivery(seed.user(tid, "a", ["mira"]), sid)
    assert ms.last_activity_at() == "2026-01-01T00:00:00Z"
    store.run("UPDATE deliveries SET finished_at = ? WHERE id = ?", ("2026-01-01T00:09:00Z", did))
    assert ms.last_activity_at() == "2026-01-01T00:09:00Z"


# -- 세션 표시·answering·routed ------------------------------------------------------------------------------------
def test_session_flags_and_head_session(ms, seed):
    pid = seed.project("앱")
    tid = seed.topic(pid)
    sid = seed.session(tid, "mira", "h-1")
    f = ms.session_flags(sid)
    assert (f.topic_id, f.profile, f.guide_sent_at, f.recall, f.turn_no) == (tid, "mira", None, {}, 0)
    ms.save_session_flags(type(f)(sid, tid, "mira", "2026-01-01T00:00:00Z", None, {"mem_a": 3}, 4))
    assert ms.session_flags(sid).recall == {"mem_a": 3} and ms.session_flags(sid).turn_no == 4
    assert ms.head_session("mira", "h-1").topic_session_id == sid
    assert ms.head_session("atlas", "h-1") is None and ms.session_flags("none") is None


def test_answering(ms, seed, store, clock):
    pid = seed.project("앱")
    tid = seed.topic(pid)
    sid = seed.session(tid, "mira")
    assert ms.answering(sid) is None
    m1 = seed.user(tid, "첫 질문", ["mira"])
    seed.delivery(m1, sid, state="completed")
    m2 = seed.user(tid, "둘째 질문", ["mira"])
    d2 = seed.delivery(m2, sid)
    m3 = seed.user(tid, "끼어든 말", ["mira"])
    d3 = seed.delivery(m3, sid)
    store.run("UPDATE deliveries SET steer_of = ? WHERE id = ?", (d2, d3))
    assert ms.answering(sid).id == m2
    store.run("UPDATE deliveries SET state = 'completed' WHERE id = ?", (d2,))
    assert ms.answering(sid) is None


def test_routed(ms, seed, store):
    pid = seed.project("앱")
    origin_t, other_t, new_t = seed.topic(pid, "헤드"), seed.topic(pid, "기존"), seed.topic(pid, "새 주제")
    origin = seed.user(origin_t, "atlas에게 물어봐", ["mira"])

    def routed_msg(tid, to, new_topic):
        mid = seed.user(tid, "atlas에게 물어봐", to)
        store.run("UPDATE messages SET head_route = ? WHERE id = ?", (json.dumps(
            {"head_profile": "mira", "origin_topic_id": origin_t, "origin_message_id": origin, "new_topic": new_topic}), mid))
        return mid

    m_old = routed_msg(other_t, ["atlas"], False)
    d_old = seed.delivery(m_old, seed.session(other_t, "atlas"))
    m_new = routed_msg(new_t, ["atlas"], True)
    sid_new = seed.session(new_t, "atlas")
    d_new = seed.delivery(m_new, sid_new)
    seed.delivery(m_new, sid_new, state="queued")
    routed_msg(other_t, ["atlas", "mira"], False)

    assert ms.routed(origin, "atlas", other_t) == ConnectResult(other_t, m_old, d_old, False)
    assert ms.routed(origin, "atlas", None) == ConnectResult(new_t, m_new, d_new, True)
    assert ms.routed(origin, "mira", other_t) is None
    assert ms.routed(origin, "atlas", origin_t) is None
    assert ms.routed("msg_none", "atlas", None) is None
