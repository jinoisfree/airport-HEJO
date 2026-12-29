"""다시 볼 날짜와 먼저 말 걸기의 저장 함수(`memory_store.MemoryStore`, V7.8) 단위 시험. 임시 DB만 쓴다(T-B6DB-02)."""

from __future__ import annotations

import pytest

from hejo_app import constants, errors
from hejo_app.head.types import (
    REMIND_FAILED,
    REMIND_PENDING,
    REMIND_SENDING,
    REMIND_SENT,
    SETTLE_LIVE,
    SETTLE_NONE,
    SETTLE_RETRY,
    SETTLE_SENT,
    ProactiveSettings,
)

HEAD = "tower"
NOW = "2026-01-10T00:00:00Z"


@pytest.fixture
def topic(seed):
    pid = seed.project("관제실", members=(HEAD, "mira"))
    return pid, seed.topic(pid, "여행 준비")


def _item(mem, topic, kind="open_item", line="항공권 확인", **kw):
    pid, tid = topic
    return mem.add(kind=kind, line=line, project_id=pid, topic_id=tid, **kw)


def _wake_delivery(seed, store, topic_id, wake_id, state="running", hermes_session_id="hs_wake"):
    sid = seed.session(topic_id, HEAD, hermes_session_id)
    msg = seed.agent(topic_id, HEAD, "안내 글")
    did = seed.delivery(msg, sid, state=state)
    store.run("UPDATE deliveries SET head_wake = ? WHERE id = ?", (wake_id, did))
    return did, sid


# -- 날짜 정하기·지우기 ---------------------------------------------------------------------------------------------
def test_reminder_set_confirms_auto_item_without_new_version(mem, topic, clock):
    item = _item(mem, topic)  # 정리 담당이 만든 항목(user_confirmed 0)
    assert item.user_confirmed is False
    clock.advance(60)
    mem.reminder_set(item.id, "2026-01-05T00:00:00Z", False)
    r = mem.reminder_of(item.id)
    assert (r.memory_id, r.due_at, r.state, r.requested, r.attempts, r.wake_id, r.sent_at, r.item) == (
        item.id, "2026-01-05T00:00:00Z", REMIND_PENDING, False, 0, None, None, None)
    after = mem.get(item.id)
    assert after.user_confirmed is True
    # 본문이 바뀐 것이 아니므로 판 번호·이력·수정 시각은 그대로
    assert (after.version, after.updated_at, len(mem.history(item.id))) == (item.version, item.updated_at, 1)
    # 날짜를 바꾸면 덮어쓴다(행은 하나)
    mem.reminder_set(item.id, "2026-02-01T00:00:00Z", True)
    r = mem.reminder_of(item.id)
    assert (r.due_at, r.requested) == ("2026-02-01T00:00:00Z", True)
    assert mem.store.scalar("SELECT COUNT(*) FROM head_reminders") == 1


@pytest.mark.parametrize("kind", ["decision", "open_item", "user_fact", "record"])
def test_reminder_set_accepts_remindable_kinds(mem, topic, kind):
    item = _item(mem, topic, kind=kind, line=f"{kind} 항목")
    mem.reminder_set(item.id, "2026-01-05T00:00:00Z", False)
    assert mem.reminder_of(item.id).state == REMIND_PENDING


@pytest.mark.parametrize("kind", ["topic_summary", "project_summary", "conflict"])
def test_reminder_set_rejects_summary_and_conflict(mem, topic, kind):
    item = _item(mem, topic, kind=kind, line="요약")
    with pytest.raises(ValueError):
        mem.reminder_set(item.id, "2026-01-05T00:00:00Z", True)
    assert mem.reminder_of(item.id) is None
    assert mem.get(item.id).user_confirmed is False


def test_reminder_set_rejects_missing_and_removed(mem, topic):
    with pytest.raises(ValueError):
        mem.reminder_set("mem_nothere", "2026-01-05T00:00:00Z", False)
    item = _item(mem, topic)
    mem.update(item.id, status="removed", reason="forget")
    with pytest.raises(ValueError):
        mem.reminder_set(item.id, "2026-01-05T00:00:00Z", False)
    assert mem.store.scalar("SELECT COUNT(*) FROM head_reminders") == 0
    assert mem.get(item.id).user_confirmed is False


def test_reminder_set_joins_caller_transaction(mem, topic):
    item = _item(mem, topic)
    with pytest.raises(RuntimeError):
        with mem.txn():
            mem.reminder_set(item.id, "2026-01-05T00:00:00Z", False)
            assert mem.reminder_of(item.id) is not None and mem.get(item.id).user_confirmed is True
            raise RuntimeError
    # 바깥 트랜잭션이 되돌려지면 날짜와 사용자 확인이 함께 되돌려진다
    assert mem.reminder_of(item.id) is None
    assert mem.get(item.id).user_confirmed is False
    with mem.txn():
        mem.reminder_set(item.id, "2026-01-05T00:00:00Z", False)
    assert mem.reminder_of(item.id) is not None and mem.get(item.id).user_confirmed is True


@pytest.mark.parametrize("closed", ["done", "failed"])
def test_reminder_set_reopens_closed_row(mem, seed, store, topic, closed):
    _, tid = topic
    item = _item(mem, topic)
    mem.reminder_set(item.id, "2026-01-05T00:00:00Z", False)
    mem.wake_claim("wake_a", [item.id], False, "2026-01-10")
    _wake_delivery(seed, store, tid, "wake_a", state=closed)
    mem.wake_settle("wake_a", NOW, 1, "2026-01-10T00:30:00Z")
    r = mem.reminder_of(item.id)
    assert (r.state, r.attempts) == ((REMIND_SENT, 0) if closed == "done" else (REMIND_FAILED, 1))
    mem.reminder_set(item.id, "2026-03-01T00:00:00Z", True)
    r = mem.reminder_of(item.id)
    assert (r.state, r.attempts, r.wake_id, r.sent_at, r.requested) == (REMIND_PENDING, 0, None, None, True)


def test_reminder_clear_keeps_user_confirmed(mem, topic):
    item = _item(mem, topic)
    assert mem.reminder_clear(item.id) is False
    mem.reminder_set(item.id, "2026-01-05T00:00:00Z", False)
    assert mem.reminder_clear(item.id) is True
    assert mem.reminder_of(item.id) is None
    assert mem.get(item.id).user_confirmed is True
    assert mem.reminder_clear(item.id) is False


def test_remind_dates_pending_only(mem, topic):
    assert mem.remind_dates([]) == {}
    a, b, c = (_item(mem, topic, line=f"항목 {n}") for n in "abc")
    mem.reminder_set(a.id, "2026-01-05T00:00:00Z", False)
    mem.reminder_set(b.id, "2026-01-06T00:00:00Z", False)
    mem.wake_claim("wake_b", [b.id], False, "2026-01-10")
    assert mem.remind_dates([a.id, b.id, c.id, a.id, "mem_nothere"]) == {a.id: "2026-01-05T00:00:00Z"}


# -- 도래 항목 읽기 -------------------------------------------------------------------------------------------------
def test_reminders_due_filters_and_order(mem, topic):
    def make(line, due, requested, status=None):
        it = _item(mem, topic, line=line)
        mem.reminder_set(it.id, due, requested)
        if status:
            mem.store.run("UPDATE head_memory SET status = ? WHERE id = ?", (status, it.id))
        return it.id

    late_req = make("늦은 부탁", "2026-01-09T00:00:00Z", True)
    early = make("이른 것", "2026-01-02T00:00:00Z", False)
    req = make("이른 부탁", "2026-01-03T00:00:00Z", True)
    edge = make("딱 지금", NOW, False)
    stale = make("낡음", "2026-01-04T00:00:00Z", False, "stale")
    make("미래", "2026-01-11T00:00:00Z", True)
    make("보관", "2026-01-02T00:00:00Z", True, "archived")
    make("대체됨", "2026-01-02T00:00:00Z", True, "superseded")
    sending = make("보내는 중", "2026-01-01T00:00:00Z", True)
    mem.wake_claim("wake_x", [sending], False, "2026-01-10")

    got = mem.reminders_due(NOW, False, None, 100)
    assert [r.memory_id for r in got] == [req, late_req, early, stale, edge]
    assert all(r.item is not None and r.item.id == r.memory_id for r in got)
    assert got[0].item.line == "이른 부탁" and got[0].requested is True
    assert [r.memory_id for r in mem.reminders_due(NOW, True, None, 100)] == [req, late_req]
    assert [r.memory_id for r in mem.reminders_due(NOW, False, None, 2)] == [req, late_req]
    assert mem.reminders_due(NOW, False, None, 0) == []


def test_reminders_due_pages_with_cursor(mem, topic):
    ids = []
    for n in range(60):
        it = _item(mem, topic, line=f"항목 {n}")
        # 날짜가 겹치게 해서 항목 id가 마지막 정렬 키로 쓰이게 한다
        mem.reminder_set(it.id, f"2026-01-0{1 + n % 4}T00:00:00Z", n % 3 == 0)
        ids.append(it.id)
    expected = sorted((0 if r.requested else 1, r.due_at, r.memory_id) for r in (mem.reminder_of(i) for i in ids))
    seen, after, pages = [], None, 0
    while True:
        page = mem.reminders_due(NOW, False, after, 25)
        if not page:
            break
        pages += 1
        assert len(page) <= 25
        seen.extend((0 if r.requested else 1, r.due_at, r.memory_id) for r in page)
        after = seen[-1]
    assert pages == 3
    assert seen == expected and len(set(seen)) == 60
    # 부탁한 것만 읽을 때도 커서가 같은 키로 동작한다
    req = mem.reminders_due(NOW, True, None, 7)
    rest = mem.reminders_due(NOW, True, (0, req[-1].due_at, req[-1].memory_id), 100)
    assert [r.memory_id for r in req + rest] == [k[2] for k in expected if k[0] == 0]


# -- 깨우기 묶기 ----------------------------------------------------------------------------------------------------
def test_wake_claim_only_pending_and_items(mem, topic):
    a = _item(mem, topic, line="가")
    b = _item(mem, topic, line="나")
    c = _item(mem, topic, line="다")
    mem.reminder_set(a.id, "2026-01-03T00:00:00Z", False)
    mem.reminder_set(b.id, "2026-01-04T00:00:00Z", True)
    mem.reminder_set(c.id, "2026-01-02T00:00:00Z", False)
    mem.wake_claim("wake_1", [c.id], False, "2026-01-10")
    with mem.txn():  # 부르는 쪽 트랜잭션 안에서
        mem.wake_claim("wake_2", [a.id, b.id, c.id, "mem_nothere"], False, "2026-01-10")
    assert mem.reminder_of(c.id).wake_id == "wake_1"  # 이미 sending인 행은 그대로
    items = mem.wake_items("wake_2")
    assert [r.memory_id for r in items] == [b.id, a.id]
    assert all(r.state == REMIND_SENDING and r.wake_id == "wake_2" and r.item is not None for r in items)
    assert mem.wake_items("wake_none") == []
    assert sorted(mem.wakes_sending()) == ["wake_1", "wake_2"]
    assert mem.wake_day("2026-01-10") == 0


def test_wake_claim_counts_day_and_rolls_over(mem, topic):
    item = _item(mem, topic)
    assert mem.wake_day("2026-01-10") == 0
    mem.wake_claim("wake_1", [], True, "2026-01-10")
    mem.wake_claim("wake_2", [item.id], True, "2026-01-10")
    mem.wake_claim("wake_3", [], False, "2026-01-10")
    assert mem.wake_day("2026-01-10") == 2
    assert mem.wake_day("2026-01-11") == 0
    mem.wake_claim("wake_4", [], True, "2026-01-11")  # 날짜가 바뀌면 1부터
    assert (mem.wake_day("2026-01-11"), mem.wake_day("2026-01-10")) == (1, 0)


def test_wake_claim_rolls_back_with_caller(mem, topic):
    item = _item(mem, topic)
    mem.reminder_set(item.id, "2026-01-03T00:00:00Z", False)
    with pytest.raises(RuntimeError):
        with mem.txn():
            mem.wake_claim("wake_1", [item.id], True, "2026-01-10")
            raise RuntimeError
    assert mem.reminder_of(item.id).state == REMIND_PENDING
    assert mem.wake_day("2026-01-10") == 0


# -- 정산 ----------------------------------------------------------------------------------------------------------
@pytest.fixture
def claimed(mem, topic):
    a = _item(mem, topic, line="가")
    b = _item(mem, topic, line="나")
    for it in (a, b):
        mem.reminder_set(it.id, "2026-01-03T00:00:00Z", False)
    mem.wake_claim("wake_1", [a.id, b.id], True, "2026-01-10")
    return a.id, b.id


def _states(mem, ids):
    return [(r.state, r.attempts, r.wake_id, r.sent_at) for r in (mem.reminder_of(i) for i in ids)]


def test_wake_settle_done_is_idempotent(mem, seed, store, topic, claimed):
    _wake_delivery(seed, store, topic[1], "wake_1", state="done")
    mem.set_wake_retry_at("2026-01-09T23:50:00Z")
    assert mem.wake_settle("wake_1", NOW, 3, "2026-01-10T00:30:00Z") == SETTLE_SENT
    expected = [(REMIND_SENT, 0, "wake_1", NOW)] * 2
    assert _states(mem, claimed) == expected and mem.wake_retry_at() is None
    for _ in range(2):
        assert mem.wake_settle("wake_1", "2026-01-11T00:00:00Z", 3, "2026-01-11T00:30:00Z") == SETTLE_NONE
    assert _states(mem, claimed) == expected and mem.wake_retry_at() is None
    assert mem.wakes_sending() == []


@pytest.mark.parametrize("delivery", ["failed", None])
def test_wake_settle_failure_three_times_same_result(mem, seed, store, topic, claimed, delivery):
    if delivery:
        _wake_delivery(seed, store, topic[1], "wake_1", state=delivery)
    assert mem.wake_settle("wake_1", NOW, 3, "2026-01-10T00:30:00Z") == SETTLE_RETRY
    expected = [(REMIND_PENDING, 1, None, None)] * 2
    assert _states(mem, claimed) == expected and mem.wake_retry_at() == "2026-01-10T00:30:00Z"
    for n in range(2):  # 다시 시작을 되풀이해도 시도 횟수·다시 시도 시각이 그대로
        assert mem.wake_settle("wake_1", f"2026-01-1{1 + n}T00:00:00Z", 3, f"2026-01-1{1 + n}T00:30:00Z") == SETTLE_NONE
    assert _states(mem, claimed) == expected and mem.wake_retry_at() == "2026-01-10T00:30:00Z"
    assert mem.remind_dates(list(claimed)) == {i: "2026-01-03T00:00:00Z" for i in claimed}


@pytest.mark.parametrize("live", ["queued", "running"])
def test_wake_settle_live_leaves_rows(mem, seed, store, topic, claimed, live):
    mem.set_wake_retry_at("2026-01-09T23:50:00Z")
    did, _ = _wake_delivery(seed, store, topic[1], "wake_1", state=live)
    for _ in range(3):
        assert mem.wake_settle("wake_1", NOW, 3, "2026-01-10T00:30:00Z") == SETTLE_LIVE
    assert _states(mem, claimed) == [(REMIND_SENDING, 0, "wake_1", None)] * 2
    assert mem.wake_retry_at() == "2026-01-09T23:50:00Z"
    store.run("UPDATE deliveries SET state = 'done' WHERE id = ?", (did,))
    assert mem.wake_settle("wake_1", NOW, 3, "2026-01-10T00:30:00Z") == SETTLE_SENT


def test_wake_settle_uses_latest_delivery(mem, seed, store, topic, claimed):
    _, sid = _wake_delivery(seed, store, topic[1], "wake_1", state="failed")
    newer = seed.delivery(seed.agent(topic[1], HEAD, "다음 기준 글"), sid, state="done")
    store.run("UPDATE deliveries SET head_wake = 'wake_1' WHERE id = ?", (newer,))
    assert mem.wake_settle("wake_1", NOW, 3, "2026-01-10T00:30:00Z") == SETTLE_SENT


def test_wake_settle_fails_at_max_attempts(mem, topic, claimed):
    a, b = claimed
    for n in range(1, 4):
        wid = f"wake_{n}"
        if n > 1:
            mem.wake_claim(wid, [a, b], False, "2026-01-10")
        assert mem.wake_settle(wid, NOW, 3, f"2026-01-10T0{n}:00:00Z") == SETTLE_RETRY
        assert mem.wake_settle(wid, NOW, 3, "2026-01-12T00:00:00Z") == SETTLE_NONE
        assert [mem.reminder_of(i).attempts for i in (a, b)] == [n, n]
    assert [mem.reminder_of(i).state for i in (a, b)] == [REMIND_FAILED] * 2
    assert mem.wake_retry_at() == "2026-01-10T03:00:00Z"
    assert mem.reminders_due(NOW, False, None, 10) == [] and mem.remind_dates([a, b]) == {}


def test_wake_settle_keeps_requested_items_pending_at_max_attempts(mem, topic):
    """한 깨우기에 섞여 있어도 부탁하지 않은 항목만 닫고, 부탁한 항목은 대기로 남긴다."""
    asked, plain = _item(mem, topic, line="부탁한 일"), _item(mem, topic, line="부탁하지 않은 일")
    mem.reminder_set(asked.id, "2026-01-03T00:00:00Z", True)
    mem.reminder_set(plain.id, "2026-01-03T00:00:00Z", False)
    for n in range(1, 4):
        mem.wake_claim(f"wake_{n}", [asked.id, plain.id], False, "2026-01-10")
        assert mem.wake_settle(f"wake_{n}", NOW, 3, "2026-01-10T00:30:00Z") == SETTLE_RETRY
    assert _states(mem, [asked.id, plain.id]) == [(REMIND_PENDING, 3, None, None), (REMIND_FAILED, 3, "wake_3", None)]
    assert [r.memory_id for r in mem.reminders_due(NOW, False, None, 10)] == [asked.id]


def test_wake_settle_only_touches_its_wake(mem, topic, claimed):
    other = _item(mem, topic, line="다른 깨우기")
    mem.reminder_set(other.id, "2026-01-03T00:00:00Z", False)
    mem.wake_claim("wake_9", [other.id], False, "2026-01-10")
    assert mem.wake_settle("wake_1", NOW, 3, "2026-01-10T00:30:00Z") == SETTLE_RETRY
    assert _states(mem, [other.id]) == [(REMIND_SENDING, 0, "wake_9", None)]
    assert mem.wakes_sending() == ["wake_9"]


# -- 전달 조회 -----------------------------------------------------------------------------------------------------
def test_wake_active_and_wake_turn(mem, seed, store, topic):
    _, tid = topic
    assert mem.wake_active() is False and mem.wake_turn(HEAD, "hs_wake") is False
    # 보통 전달은 해당하지 않는다
    sid = seed.session(tid, "mira", "hs_mira")
    seed.delivery(seed.user(tid, "질문", ["mira"]), sid, state="running")
    assert mem.wake_active() is False and mem.wake_turn("mira", "hs_mira") is False
    did, _ = _wake_delivery(seed, store, tid, "wake_1", state="queued")
    assert mem.wake_active() is True and mem.wake_turn(HEAD, "hs_wake") is False  # queued는 턴이 아니다
    store.run("UPDATE deliveries SET state = 'running' WHERE id = ?", (did,))
    assert mem.wake_active() is True and mem.wake_turn(HEAD, "hs_wake") is True
    assert mem.wake_turn(HEAD, "hs_other") is False and mem.wake_turn("mira", "hs_wake") is False
    assert mem.wake_turn(HEAD, "") is False
    store.run("UPDATE deliveries SET state = 'done' WHERE id = ?", (did,))
    assert mem.wake_active() is False and mem.wake_turn(HEAD, "hs_wake") is False


def test_answering_turn_reports_wake_id(mem, seed, store, topic):
    did, sid = _wake_delivery(seed, store, topic[1], "wake_1")
    turn = mem.answering_turn(sid)
    assert (turn.delivery_id, turn.relay_id, turn.wake_id) == (did, None, "wake_1")
    sid2 = seed.session(topic[1], "mira", "hs_m")
    seed.delivery(seed.user(topic[1], "질문", ["mira"]), sid2)
    assert mem.answering_turn(sid2).wake_id is None


# -- 설정과 메타 ---------------------------------------------------------------------------------------------------
def test_proactive_settings_default_save_conflict(mem):
    default = ProactiveSettings(0, True, constants.HEAD_WAKE_DAILY_LIMIT_DEFAULT, constants.HEAD_QUIET_START_DEFAULT,
                                constants.HEAD_QUIET_END_DEFAULT)
    assert mem.proactive_settings() == default
    saved = mem.save_proactive_settings(0, enabled=False, daily_limit=5)
    assert saved == ProactiveSettings(1, False, 5, default.quiet_start, default.quiet_end)
    assert mem.proactive_settings() == saved
    saved = mem.save_proactive_settings(1, quiet_start="23:00", quiet_end="07:30")
    assert saved == ProactiveSettings(2, False, 5, "23:00", "07:30") == mem.proactive_settings()
    with pytest.raises(errors.ApiError) as exc:
        mem.save_proactive_settings(1, enabled=True)
    assert exc.value.code == "revision_conflict" and exc.value.details == {"revision": 2}
    with pytest.raises(ValueError):
        mem.save_proactive_settings(2, volume=3)
    assert mem.proactive_settings() == saved
    assert mem.save_proactive_settings(2).revision == 3  # 바꿀 것이 없어도 판은 오른다


def test_wake_meta_values(mem):
    assert (mem.wake_retry_at(), mem.wake_topic_id()) == (None, None)
    mem.set_wake_retry_at("2026-01-10T00:30:00Z")
    mem.set_wake_topic_id("t_wake")
    assert (mem.wake_retry_at(), mem.wake_topic_id()) == ("2026-01-10T00:30:00Z", "t_wake")
    mem.set_wake_retry_at(None)
    mem.set_wake_topic_id("t_wake2")
    assert (mem.wake_retry_at(), mem.wake_topic_id()) == (None, "t_wake2")
    mem.store.run("INSERT INTO meta(key, value) VALUES (?, 'broken') ON CONFLICT(key) DO UPDATE SET value = 'broken'",
                  (constants.HEAD_WAKE_DAY_META_KEY,))
    assert mem.wake_day("2026-01-10") == 0


# -- 수명 ----------------------------------------------------------------------------------------------------------
def test_reminder_removed_with_item_topic_and_soft_delete(mem, topic):
    a = _item(mem, topic, line="삭제")
    b = _item(mem, topic, line="지운 표시")
    c = _item(mem, topic, line="주제째")
    keep = mem.add(kind="user_fact", line="주제 없는 사실")
    for it in (a, b, c, keep):
        mem.reminder_set(it.id, "2026-01-03T00:00:00Z", True)
    mem.delete(a.id)
    assert mem.reminder_of(a.id) is None
    mem.update(b.id, status="removed", user_confirmed=True, reason="user_delete")
    assert mem.reminder_of(b.id) is None and mem.get(b.id) is not None
    with mem.txn():
        mem.store.run("DELETE FROM topics WHERE id = ?", (topic[1],))
    assert mem.reminder_of(c.id) is None
    assert [r.memory_id for r in mem.reminders_due(NOW, False, None, 10)] == [keep.id]
    assert mem.store.scalar("SELECT COUNT(*) FROM head_reminders") == 1


def test_other_status_change_keeps_reminder_but_not_due(mem, topic):
    item = _item(mem, topic)
    mem.reminder_set(item.id, "2026-01-03T00:00:00Z", False)
    mem.update(item.id, status="archived", reason="archive")
    assert mem.reminder_of(item.id) is not None
    assert mem.reminders_due(NOW, False, None, 10) == []


def test_rebuild_topic_keeps_reminded_item(mem, topic, clock):
    from hejo_app.head.worker import Worker

    auto = _item(mem, topic, line="자동 항목")
    reminded = _item(mem, topic, kind="record", line="날짜 붙인 자동 항목")
    mem.reminder_set(reminded.id, "2026-01-03T00:00:00Z", False)
    Worker(mem, None, None, None, clock=clock)._rebuild_topic(topic[1], enqueue=False)
    assert mem.get(auto.id) is None
    kept = mem.get(reminded.id)
    assert (kept.line, kept.user_confirmed) == ("날짜 붙인 자동 항목", True)
    assert mem.remind_dates([reminded.id]) == {reminded.id: "2026-01-03T00:00:00Z"}
