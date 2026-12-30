"""사용자가 다시 켜면 멈춘 동안의 차례를 되살리지 않는다."""

from __future__ import annotations

from dataclasses import replace

import pytest

from fake_cron import FakeCron
from harness import TestClock
from hejo_app.clock import parse_ts
from hejo_app.hermes_cron import CronConflict, CronDraft, CronJob, CronNotFound
from hejo_app.runner import HermesError, HermesUnavailable
from hejo_app.schedules.book import Book
from hejo_app.store import Store


@pytest.fixture
def desk(tmp_path):
    from hejo_app.schedules.timing import Timing

    clock = TestClock()
    store = Store(tmp_path / "db", clock)
    cron = FakeCron(clock)
    cron.verified = True
    try:
        yield Timing(Book(store), cron, clock)
    finally:
        store.close()


@pytest.fixture
def shipped(desk):
    """배포본처럼 전문 조회를 확인하지 않은 판. 0.8.19에서 되던 켜기는 그대로 되어야 한다."""
    desk.cron.verified = False
    return desk


def paused(desk, schedule="every 3h"):
    job_id = desk.cron.create("mira", CronDraft("일정", "일", schedule, timezone="Asia/Seoul"), "")
    desk.cron.resume("mira", job_id)
    desk.cron.pause("mira", job_id)
    desk.cron.calls.clear()
    return job_id


def test_schedule_meaning():
    from hejo_app.schedules.timing import same_schedule

    job = CronJob("a", "표시", "every 180m", True)
    assert same_schedule(job, "every 3h") is True
    assert same_schedule(job, "every 3d") is False
    assert same_schedule(replace(job, schedule=""), "every 3h") is None
    assert same_schedule(replace(job, schedule="    "), "0 3 * * *") is None
    job = replace(job, schedule="once at 2026-01-01 09:30", next_run_at="2026-01-01T00:30:37Z")
    assert same_schedule(job, "2026-01-01T09:30:37+09:00") is True
    assert same_schedule(job, "2026-01-01T09:30:38+09:00") is False
    assert same_schedule(replace(job, enabled=False), "2026-01-01T09:30:37+09:00") is None
    assert same_schedule(replace(job, next_run_at=None), "2026-01-01T09:30:37+09:00") is None


@pytest.mark.parametrize("schedule,expected", [
    ("every 3h", "2026-01-02T03:01:00Z"),
    ("0 10 * * *", "2026-01-02T01:00:00Z"),
    ("0 10 * * 4", "2026-01-08T01:00:00Z"),
])
def test_resume_skips_stale_slot_and_is_idempotent(desk, schedule, expected):
    job_id = paused(desk, schedule)
    desk.clock.advance(86460)
    assert desk.resume("mira", job_id) == expected
    assert desk.cron.fire_due() == []
    assert len(desk.cron.stored) == 1
    assert desk.cron.stored["mira", job_id].draft.schedule == schedule
    desk.cron.calls.clear()
    desk.clock.advance(30)
    assert desk.resume("mira", job_id) == expected
    assert set(desk.cron.names()) == {"jobs"}


@pytest.mark.parametrize("completed", [True, False])
@pytest.mark.parametrize("elapsed", [0, 121])
def test_expired_or_completed_oneshot_never_asks_hermes_to_resume(desk, completed, elapsed):
    job_id = paused(desk, "2026-01-01T00:01:00Z")
    if completed:
        desk.cron.resume("mira", job_id)
    desk.clock.advance(60)
    desk.cron.fire_due()
    desk.clock.advance(elapsed)
    desk.cron.calls.clear()
    with pytest.raises(CronConflict):
        desk.resume("mira", job_id)
    assert "resume" not in desk.cron.names() and "edit" not in desk.cron.names()
    desk.cron.remove("mira", job_id)
    with pytest.raises(CronNotFound):
        desk.resume("mira", job_id)


@pytest.mark.parametrize("after", [True, False])
@pytest.mark.parametrize("method,nth", [("edit", 1), ("resume", 1), ("edit", 2)])
def test_resume_recovers_after_interruption(desk, monkeypatch, method, nth, after):
    job_id = paused(desk)
    desk.clock.advance(14400)
    original = getattr(desk.cron, method)
    seen = 0

    def interrupt(*args, **kwargs):
        nonlocal seen
        seen += 1
        if seen != nth:
            return original(*args, **kwargs)
        if after:
            original(*args, **kwargs)
        raise HermesUnavailable("끊김")

    monkeypatch.setattr(desk.cron, method, interrupt)
    with pytest.raises(HermesUnavailable):
        desk.resume("mira", job_id)
    assert desk.cron.fire_due() == []
    fresh = type(desk)(desk.book, desk.cron, desk.clock)
    row = desk.book.get("mira", job_id)
    assert row.draft.get("resume")
    fresh.recover(row)
    assert not desk.book.get("mira", job_id).draft.get("resume")
    job, = desk.cron.jobs("mira")
    assert job.enabled and job.next_run_at == "2026-01-01T07:00:00Z"
    desk.clock.advance(10800)
    assert desk.cron.fire_due() == [("mira", job_id)]
    assert desk.cron.fire_due() == []


def test_pause_outlasts_interrupted_ordinary_resume(desk):
    job_id = paused(desk)
    desk.cron.fail("resume", HermesUnavailable("끊김"))
    with pytest.raises(HermesUnavailable):
        desk.resume("mira", job_id)
    desk.clock.advance(14400)
    fresh = type(desk)(desk.book, desk.cron, desk.clock)
    fresh.recover(desk.book.get("mira", job_id))
    assert desk.cron.fire_due() == []
    assert desk.cron.jobs("mira")[0].next_run_at == "2026-01-01T07:00:00Z"


@pytest.mark.parametrize("after", [False, True])
def test_recovery_never_overwrites_an_external_edit(desk, after):
    job_id = paused(desk)
    desk.clock.advance(14400)
    desk.cron.fail("edit", HermesUnavailable("끊김"), after=after)
    with pytest.raises(HermesUnavailable):
        desk.resume("mira", job_id)
    row = desk.book.get("mira", job_id)
    temporary = row.draft["resume"]["temporary"]
    # 표시에는 초가 없으므로 임시 시각과 같은 분이어도 다른 예약일 수 있다.
    other = temporary.replace(":00Z", ":30Z") if after else "every 12h"
    desk.cron.edit("mira", job_id, {"schedule": other})
    desk.cron.calls.clear()
    with pytest.raises(CronConflict):
        desk.recover(row)
    assert "edit" not in desk.cron.names() and "resume" not in desk.cron.names()
    assert desk.book.get("mira", job_id).draft["resume"] == row.draft["resume"]


def test_lost_temporary_edit_receipt_does_not_cause_another_edit(desk):
    job_id = paused(desk)
    desk.clock.advance(14400)
    desk.cron.fail("edit", HermesUnavailable("끊김"), after=True)
    with pytest.raises(HermesUnavailable):
        desk.resume("mira", job_id)
    desk.recover(desk.book.get("mira", job_id))
    assert desk.cron.names().count("edit") == 2


@pytest.mark.parametrize("left,edits", [(59, 2), (60, 2), (61, 0)])
def test_resume_at_one_minute_boundary(desk, left, edits):
    job_id = paused(desk, "every 3h")
    desk.clock.advance(10800 - left)
    desk.resume("mira", job_id)
    assert desk.cron.names().count("edit") == edits


@pytest.mark.parametrize("total,completed", [(1, 0), (7, 3), (None, 3)])
@pytest.mark.parametrize("grace", [45, 0, None])
def test_resume_restores_grace_time_zone_and_total_not_remaining_count(desk, total, completed, grace):
    draft = CronDraft("매일", "확인", "0 20 * * *", timezone="America/New_York", grace_minutes=grace,
                      catch_up=False, repeat=total, completed=completed)
    job_id = desk.cron.create("mira", draft, "")
    desk.cron.resume("mira", job_id)
    desk.cron.pause("mira", job_id)
    desk.clock.advance(3601)
    assert desk.resume("mira", job_id) == "2026-01-02T01:00:00Z"
    assert desk.cron.detail("mira", job_id) == draft
    current, = desk.cron.jobs("mira")
    assert (current.repeat, current.completed) == (total, completed)
    assert desk.resume("mira", job_id) == current.next_run_at
    assert desk.cron.names().count("edit") == (2 if grace is None else 3)
    assert desk.cron.fire_due() == []
    desk.clock.current = parse_ts(current.next_run_at)
    assert desk.cron.fire_due() == [("mira", job_id)]
    assert desk.cron.fire_due() == []


@pytest.mark.parametrize("failure", ["interrupt", "reject", "ignored", "lost_reply"])
def test_recovery_only_restores_missing_grace(desk, monkeypatch, failure):
    draft = CronDraft("매일", "확인", "0 10 * * *", timezone="Asia/Seoul", grace_minutes=0,
                      repeat=7, completed=3, catch_up=True)
    job_id = desk.cron.create("mira", draft, "")
    desk.cron.resume("mira", job_id)
    desk.cron.pause("mira", job_id)
    desk.clock.advance(3601)
    edit = desk.cron.edit

    def faulty(profile, key, changes, **kwargs):
        if changes == {"grace_minutes": 0}:
            if failure == "reject":
                raise HermesError("거절")
            if failure == "ignored":
                return
        edit(profile, key, changes, **kwargs)
        if ((failure == "interrupt" and changes.get("schedule") == draft.schedule)
                or (failure == "lost_reply" and changes == {"grace_minutes": 0})):
            raise HermesUnavailable("끊김")

    with monkeypatch.context() as patch:
        patch.setattr(desk.cron, "edit", faulty)
        expected = {"reject": HermesError, "ignored": CronConflict}.get(failure, HermesUnavailable)
        with pytest.raises(expected):
            desk.resume("mira", job_id)
    row = desk.book.get("mira", job_id)
    assert row.draft["resume"]["original"]["grace_minutes"] == 0
    assert desk.cron.jobs("mira")[0].next_run_at == "2026-01-02T01:00:00Z"
    assert desk.cron.fire_due() == []
    desk.cron.calls.clear()
    desk.recover(row)
    assert desk.cron.names().count("edit") == (0 if failure == "lost_reply" else 1)
    assert "resume" not in desk.cron.names()
    assert "resume" not in desk.book.get("mira", job_id).draft
    assert desk.cron.detail("mira", job_id) == draft
    assert desk.resume("mira", job_id) == "2026-01-02T01:00:00Z"


@pytest.mark.parametrize("schedule", ["every 3h", "0 10 * * *", "0 10 * * 4"])
@pytest.mark.parametrize("known", [False, True])
def test_a_long_paused_schedule_is_turned_on_as_before_when_its_settings_cannot_be_read(shipped, schedule, known):
    desk, job_id = shipped, paused(shipped, schedule)
    if known:
        desk.book.put("mira", job_id, {"name": "일정"})
    before = desk.cron.stored["mira", job_id].draft
    desk.clock.advance(8 * 86400)
    desk.resume("mira", job_id)
    assert desk.cron.names().count("resume") == 1 and "edit" not in desk.cron.names()
    assert desk.cron.stored["mira", job_id].draft == before and desk.cron.jobs("mira")[0].enabled
    # Hermes는 지난 차례를 한 번으로 합친다. 몰아서 돌지 않는다.
    assert len(desk.cron.fire_due()) <= 1 and desk.cron.fire_due() == []
    row = desk.book.get("mira", job_id)
    assert not row or not (row.draft or {}).get("resume")


def test_a_one_shot_is_turned_on_or_explained_without_its_settings(shipped):
    from hejo_app.schedules.timing import PastOneShot

    desk, job_id = shipped, paused(shipped, "2026-01-01T09:30:37+09:00")
    assert desk.resume("mira", job_id) == "2026-01-01T00:30:37Z"
    desk.cron.pause("mira", job_id)
    desk.clock.advance(3 * 3600)
    with pytest.raises(PastOneShot):
        desk.resume("mira", job_id)
    assert not desk.cron.jobs("mira")[0].enabled and desk.book.get("mira", job_id) is None


def test_settings_that_cannot_be_copied_do_not_block_turning_on(desk):
    job_id = paused(desk)
    entry = desk.cron.stored["mira", job_id]
    entry.draft = replace(entry.draft, unsupported=("monitor_url",))
    desk.clock.advance(86460)
    assert desk.resume("mira", job_id) == "2026-01-02T03:01:00Z"
    assert desk.cron.stored["mira", job_id].draft.schedule == "every 3h"


def test_a_start_date_that_could_run_early_is_refused_before_anything_changes(shipped):
    from hejo_app.schedules.timing import Unreadable

    desk, job_id = shipped, paused(shipped, "0 10 * * *")
    desk.cron.resume("mira", job_id)
    before = desk.cron.jobs("mira")
    desk.cron.calls.clear()
    with pytest.raises(Unreadable):
        desk.change("mira", job_id, schedule="0 10 * * *", start="2026-01-05")
    assert set(desk.cron.names()) <= {"jobs", "detail"} and desk.cron.jobs("mira") == before
    assert not (desk.book.get("mira", job_id) and (desk.book.get("mira", job_id).draft or {}).get("resume"))
    # 다음 차례가 곧 첫 차례면 앞당겨 돌 일이 없다
    desk.change("mira", job_id, schedule="0 10 * * *", start="2026-01-01")
    assert desk.cron.jobs("mira")[0].enabled


def test_a_waiting_start_that_can_no_longer_be_read_stops_and_tells_once(desk):
    job_id = paused(desk, "0 10 * * *")
    desk.cron.resume("mira", job_id)
    desk.change("mira", job_id, schedule="0 10 * * *", start="2026-01-05")
    desk.cron.verified = False
    desk.clock.current = parse_ts("2026-01-04T01:00:05Z")
    row = desk.book.get("mira", job_id)
    desk.start(row, desk.cron.jobs("mira")[0])
    row = desk.book.get("mira", job_id)
    assert row.state == "ready" and row.draft["paused"] and "다시 켜" in row.draft["tell"]
    assert not desk.cron.jobs("mira")[0].enabled and desk.cron.fire_due() == []


def test_a_past_one_shot_can_be_explained_separately(desk):
    from hejo_app.schedules.timing import PastOneShot

    job_id = paused(desk, "2026-01-01T00:01:09Z")
    desk.clock.advance(69)
    with pytest.raises(PastOneShot):
        desk.resume("mira", job_id)


def test_automatic_retry_respects_a_subsequent_pause(desk):
    job_id = desk.cron.create("mira", CronDraft("확인", "일", "every 1h"), "HEJO abc")
    row = desk.book.put("mira", job_id, {"name": "확인"})
    row = desk.book.update(row.key, draft={"schedule": "every 1h", "first": "2026-01-01T01:00:00Z"})
    desk.cron.fail("resume", HermesUnavailable("끊김"))
    with pytest.raises(HermesUnavailable):
        desk.start(row, desk.cron.jobs("mira")[0])
    desk.cron.pause("mira", job_id)
    desk.recover(desk.book.by_key(row.key))
    assert not desk.cron.jobs("mira")[0].enabled
    assert "resume" not in desk.book.by_key(row.key).draft


def signal(desk, schedule="every 1h", first="2026-01-01T01:00:00Z"):
    store = desk.book.store
    times = (store.now_ts(), store.now_ts())
    store.run("INSERT INTO projects(id, name, created_at, updated_at) VALUES ('p', '예시', ?, ?)", times)
    store.run("INSERT INTO topics(id, project_id, flight_no, title, created_at, updated_at) "
              "VALUES ('t', 'p', 1, '주제', ?, ?)", times)
    job_id = desk.cron.create("mira", CronDraft("금융 예약", "", schedule, signal="finance"), "HEJO abc")
    desk.book.begin("abc", profile="mira", owner="head", name="금융 예약", topic_id="t",
                    draft={"schedule": schedule, "first": first, "request_id": "abc"}, signal="finance", due=first)
    desk.book.created("abc", job_id)
    return job_id


def test_an_interrupted_signal_cannot_undo_backup_restore(desk):
    signal(desk)
    desk.cron.fail("resume", HermesUnavailable("끊김"))
    with pytest.raises(HermesUnavailable):
        desk.start(desk.book.by_key("abc"), desk.cron.jobs("mira")[0])
    desk.clock.advance(10800)
    row = desk.book.patch("abc", consumed_at="2026-01-01T03:00:00Z", first="2026-01-01T04:00:00Z")
    restored = desk.book.update(row.key, due="2026-01-01T04:00:00Z")
    desk.recover(restored)
    row = desk.book.by_key("abc")
    assert row.due == "2026-01-01T04:00:00Z"
    assert not row.draft.get("supplement")
    assert row.draft["consumed_at"] == "2026-01-01T03:00:00Z"


def test_a_paused_signal_removed_during_recovery_is_not_reactivated(desk):
    job_id = signal(desk)
    desk.cron.fail("resume", HermesUnavailable("끊김"))
    with pytest.raises(HermesUnavailable):
        desk.start(desk.book.by_key("abc"), desk.cron.jobs("mira")[0])
    row = desk.book.by_key("abc")
    assert desk.book.detach(row)
    with pytest.raises(CronNotFound):
        desk.recover(row)
    assert not desk.cron.jobs("mira")[0].enabled
    assert not desk.book.get("mira", job_id).due


def test_interrupted_one_shot_resume_rechecks_time_after_restart(desk):
    from hejo_app.schedules.timing import PastOneShot

    job_id = paused(desk, "2026-01-01T00:01:00Z")
    desk.cron.fail("resume", HermesUnavailable("끊김"))
    with pytest.raises(HermesUnavailable):
        desk.resume("mira", job_id)
    desk.clock.advance(61)
    desk.cron.calls.clear()
    with pytest.raises(PastOneShot):
        desk.resume("mira", job_id)
    assert "resume" not in desk.cron.names()
    assert "resume" not in desk.book.get("mira", job_id).draft


def test_auto_start_of_expired_one_shot_tells_once(desk):
    first = "2026-01-01T00:01:00Z"
    signal(desk, first, first)
    desk.cron.fail("resume", HermesUnavailable("끊김"))
    with pytest.raises(HermesUnavailable):
        desk.start(desk.book.by_key("abc"), desk.cron.jobs("mira")[0])
    desk.clock.advance(181)
    desk.recover(desk.book.by_key("abc"))
    row = desk.book.by_key("abc")
    assert row.state == "ready" and not row.draft.get("resume")
    assert row.draft["tell"] == "예약 시각이 지나 이번 차례를 실행하지 못했어요."
    assert row.due is None
    assert not desk.cron.jobs("mira")[0].enabled


def test_resume_signal_moves_the_consumed_cutoff_together_with_the_next_slot(desk):
    job_id = signal(desk, "every 1m", "2026-01-01T00:01:00Z")
    desk.start(desk.book.by_key("abc"), desk.cron.jobs("mira")[0])
    desk.clock.advance(60)
    assert desk.cron.fire_due() == [("mira", job_id)]
    desk.pause("mira", job_id)
    expected = "2026-01-01T00:02:00Z"
    assert desk.resume("mira", job_id) == expected
    row = desk.book.by_key("abc")
    assert row.due == expected and row.draft["consumed_at"] == "2026-01-01T00:01:00Z"
    assert not row.draft.get("supplement")
    assert "detail" not in desk.cron.names()


def test_uncertain_signal_temporary_time_stays_paused_without_a_detail_lookup(desk):
    job_id = signal(desk)
    desk.start(desk.book.by_key("abc"), desk.cron.jobs("mira")[0])
    desk.pause("mira", job_id)
    desk.clock.advance(3600)
    desk.cron.fail("edit", HermesUnavailable("끊김"), after=True)
    with pytest.raises(HermesUnavailable):
        desk.resume("mira", job_id)
    row = desk.book.by_key("abc")
    desk.cron.calls.clear()
    with pytest.raises(CronConflict):
        desk.recover(row)
    assert set(desk.cron.names()) == {"jobs"}
    assert desk.book.by_key("abc") == row and not desk.cron.jobs("mira")[0].enabled
