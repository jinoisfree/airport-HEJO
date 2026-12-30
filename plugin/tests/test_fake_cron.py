"""Hermes 예약 대역의 서명과 만들기·멈춤·재개·실행 규칙."""

from __future__ import annotations

import inspect

import pytest

from fake_cron import FakeCron
from harness import TestClock
from hejo_app.clock import parse_ts
from hejo_app.hermes_cron import CronConflict, CronDraft, HermesCron
from hejo_app.runner import HermesError, HermesUnavailable, HermesUnsupported

NEWS = CronDraft("아침 정리", "어제 소식을 정리해 줘", "0 9 * * *", timezone="Asia/Seoul")


def test_the_fake_has_every_method_of_the_real_one():
    real = {n: list(inspect.signature(f).parameters) for n, f in inspect.getmembers(HermesCron, inspect.isfunction) if not n.startswith("_")}
    fake = {n: list(inspect.signature(f).parameters) for n, f in inspect.getmembers(FakeCron, inspect.isfunction) if n in real}
    assert real == fake
    with pytest.raises(HermesUnavailable):
        HermesCron(None).jobs("mira")


def test_the_fake_creates_paused_and_computes_the_next_run():
    cron = FakeCron(TestClock("2026-01-01T00:30:00+00:00"))
    job_id = cron.create("mira", NEWS, "HEJO x")
    assert cron.jobs("mira")[0].enabled is False and cron.jobs("mira")[0].paused_reason == "HEJO x"
    cron.resume("mira", job_id)
    assert cron.jobs("mira")[0].next_run_at == "2026-01-02T00:00:00Z"  # 서울 9시
    assert cron.fire_due() == []
    cron.clock.current = parse_ts("2026-01-02T00:00:10Z")
    assert cron.fire_due() == [("mira", job_id)] and cron.fire_due() == []
    cron.fail("pause", HermesUnavailable("x"), after=True)
    with pytest.raises(HermesUnavailable):
        cron.pause("mira", job_id)
    assert cron.jobs("mira")[0].enabled is False


@pytest.mark.parametrize("schedule", ["every 1h", "0 10 * * *"])
@pytest.mark.parametrize("edit", [False, True])
@pytest.mark.parametrize("late", [0, 30])
def test_fake_resume_keeps_due_recurring_slot_even_after_an_edit(schedule, edit, late):
    cron = FakeCron(TestClock())
    job_id = cron.create("mira", CronDraft("예약", "할 일", schedule, "Asia/Seoul"), "")
    assert cron.jobs("mira")[0].next_run_at is None  # 처음부터 멈춘 채 만든 예약
    cron.resume("mira", job_id)
    cron.pause("mira", job_id)
    if edit:
        cron.edit("mira", job_id, {"schedule": "every 2h"})
    cron.clock.advance(3600 + late)
    assert cron.fire_due() == []
    cron.resume("mira", job_id)
    assert cron.jobs("mira")[0].next_run_at == "2026-01-01T01:00:00Z"
    assert cron.fire_due() == [("mira", job_id)]
    assert cron.fire_due() == []


def test_fake_resume_recomputes_future_slot_and_oneshot():
    cron = FakeCron(TestClock())
    job_id = cron.create("mira", CronDraft("예약", "할 일", "every 1h"), "")
    cron.resume("mira", job_id)
    cron.pause("mira", job_id)
    cron.clock.advance(60)
    cron.resume("mira", job_id)
    assert cron.jobs("mira")[0].next_run_at == "2026-01-01T01:01:00Z"
    cron.pause("mira", job_id)
    cron.clock.advance(3600)
    cron.edit("mira", job_id, {"schedule": "2026-01-02T00:00:00Z"})
    cron.resume("mira", job_id)
    assert cron.jobs("mira")[0].next_run_at == "2026-01-02T00:00:00Z"


def test_fake_resume_oneshot_grace_boundary():
    cron = FakeCron(TestClock())
    job_id = cron.create("mira", CronDraft("예약", "할 일", "2026-01-01T01:00:00Z"), "")
    cron.clock.advance(3600 + 120)
    cron.resume("mira", job_id)
    assert cron.jobs("mira")[0].next_run_at == "2026-01-01T01:00:00Z"
    cron.pause("mira", job_id)
    cron.clock.advance(1)
    with pytest.raises(HermesError, match="지난 시각"):
        cron.resume("mira", job_id)
    assert not cron.jobs("mira")[0].enabled


def test_fake_oneshot_creation_grace_boundary():
    cron = FakeCron(TestClock())
    draft = CronDraft("예약", "할 일", "2026-01-01T00:00:00Z")
    cron.clock.advance(120)
    job_id = cron.create("mira", draft, "")
    assert cron.jobs("mira")[0].next_run_at is None
    cron.resume("mira", job_id)
    assert cron.fire_due() == [("mira", job_id)]
    assert cron.fire_due() == []
    cron.clock.advance(1)
    with pytest.raises(HermesError, match="지난 시각"):
        cron.create("mira", draft, "")
    assert len(cron.jobs("mira")) == 1


def test_fake_enabled_edit_rejects_expired_oneshot_without_changing_draft():
    cron = FakeCron(TestClock())
    job_id = cron.create("mira", NEWS, "")
    cron.resume("mira", job_id)
    original = cron.jobs("mira")[0]
    cron.clock.advance(121)
    with pytest.raises(HermesError, match="지난 시각"):
        cron.edit("mira", job_id, {"schedule": "2026-01-01T00:00:00Z", "name": "바뀐 이름"})
    assert cron.stored["mira", job_id].draft == NEWS
    assert cron.jobs("mira") == [original]
    cron.edit("mira", job_id, {"schedule": "2026-01-01T00:00:01Z"})
    assert cron.jobs("mira")[0].next_run_at == "2026-01-01T00:00:01Z"
    assert cron.fire_due() == [("mira", job_id)]
    assert cron.fire_due() == []


@pytest.mark.parametrize("action", ["pause", "resume"])
def test_fake_completed_job_cannot_fire_again_during_grace(action):
    cron = FakeCron(TestClock())
    job_id = cron.create("mira", CronDraft("예약", "할 일", "2026-01-01T01:00:00Z"), "")
    cron.resume("mira", job_id)
    cron.clock.advance(3600)
    assert cron.fire_due() == [("mira", job_id)]
    with pytest.raises(CronConflict):
        getattr(cron, action)("mira", job_id)
    assert cron.jobs("mira")[0].state == "completed"
    assert cron.fire_due() == []


def test_fake_completed_oneshot_checks_grace_before_resuming():
    cron = FakeCron(TestClock())
    job_id = cron.create("mira", CronDraft("예약", "할 일", "2026-01-01T01:00:00Z"), "")
    cron.resume("mira", job_id)
    cron.clock.advance(3600 + 10)  # 유예의 기준은 완료 시각이 아니라 예정 시각이다.
    assert cron.fire_due() == [("mira", job_id)]
    completed = cron.jobs("mira")[0]
    assert completed.state == "completed" and not completed.enabled
    cron.clock.advance(110)
    with pytest.raises(CronConflict):
        cron.resume("mira", job_id)
    cron.clock.advance(1)
    with pytest.raises(HermesError, match="지난 시각"):
        cron.resume("mira", job_id)
    with pytest.raises(CronConflict):
        cron.pause("mira", job_id)
    assert cron.jobs("mira") == [completed]
    assert cron.fire_due() == []


@pytest.mark.parametrize("schedule,display", [
    ("every 3h", "every 180m"),
    ("every 1d", "every 1440m"),
    ("every 30m", "every 30m"),
    ("0 9 * * *", "0 9 * * *"),
    ("2026-01-02T09:10:45+09:00", "once at 2026-01-02 09:10"),
])
def test_fake_list_shows_hermes_schedule_display(schedule, display):
    cron = FakeCron(TestClock())
    job_id = cron.create("mira", CronDraft("예약", "할 일", schedule), "")
    assert cron.jobs("mira")[0].schedule == display
    assert cron.stored["mira", job_id].draft.schedule == schedule


def test_fake_schedule_display_does_not_change_edited_or_rearmed_instant():
    cron = FakeCron(TestClock())
    job_id = cron.create("mira", NEWS, "")
    cron.resume("mira", job_id)
    cron.edit("mira", job_id, {"schedule": "2026-01-01T09:00:30+09:00"})
    first = cron.jobs("mira")[0]
    assert first.schedule == "once at 2026-01-01 09:00"
    assert first.next_run_at == "2026-01-01T00:00:30Z"
    cron.clock.advance(30)
    assert cron.fire_due() == [("mira", job_id)]
    assert cron.rearm("mira", job_id, "2026-01-01T09:00:59+09:00") == "2026-01-01T00:00:59Z"
    second = cron.jobs("mira")[0]
    assert second.schedule == first.schedule and second.next_run_at == "2026-01-01T00:00:59Z"
    cron.clock.advance(28)
    assert cron.fire_due() == []
    cron.clock.advance(1)
    assert cron.fire_due() == [("mira", job_id)]
    assert cron.fire_due() == []


def test_fake_detail_and_limited_repeat_survive_temporary_oneshot():
    cron = FakeCron(TestClock())
    draft = CronDraft("예약", "일" * 101, "0 10 * * *", "Asia/Seoul", grace_minutes=10, catch_up=False, repeat=3)
    key = cron.create("mira", draft, "")
    assert cron.jobs("mira")[0].prompt_preview == "일" * 100 + "..."
    with pytest.raises(HermesUnsupported):  # 배포본처럼 확인하지 않은 판에서는 읽히지 않는다
        cron.detail("mira", key)
    cron.verified = True
    assert cron.detail("mira", key) == draft
    cron.resume("mira", key)
    cron.clock.advance(3600)
    assert cron.fire_due() == [("mira", key)]
    cron.pause("mira", key)
    cron.edit("mira", key, {"schedule": "2050-01-01T10:00+09:00"})
    once = cron.detail("mira", key)
    assert once.grace_minutes is None and once.completed == 1
    cron.resume("mira", key)
    with pytest.raises(HermesError, match="grace_minutes only applies to cron schedules"):
        cron.edit("mira", key, {"schedule": draft.schedule, "grace_minutes": "10", "catch_up": False, "repeat": "3"})
    assert cron.detail("mira", key) == once
    cron.edit("mira", key, {"schedule": draft.schedule, "catch_up": False, "repeat": "3"})
    cron.edit("mira", key, {"grace_minutes": "10"})
    restored = cron.detail("mira", key)
    assert (restored.completed, restored.repeat, restored.grace_minutes, restored.catch_up) == (1, 3, 10, False)
    for day in (2, 3):
        cron.clock.advance(86400)
        assert cron.fire_due() == [("mira", key)]
        assert cron.jobs("mira")[0].completed == day
    assert cron.jobs("mira")[0].state == "completed"
    with pytest.raises(CronConflict):
        cron.edit("mira", key, {"schedule": "every 1d"})


def test_fake_manual_finish_marks_time_but_does_not_count_or_move_future_slot():
    cron = FakeCron(TestClock())
    key = cron.create("mira", NEWS, "")
    cron.resume("mira", key)
    due = cron.jobs("mira")[0].next_run_at
    cron.clock.advance(30)
    cron.run("mira", key)
    cron.finish("mira", key, "끝", key=cron.stored["mira", key].runs[0].key)
    job = cron.jobs("mira")[0]
    assert job.last_run_at == "2026-01-01T00:00:30Z"
    assert (job.next_run_at, job.completed) == (due, 0)
    cron.clock.advance(86400)
    cron.finish("mira", key, "또 끝")
    assert cron.jobs("mira")[0].next_run_at == "2026-01-03T00:00:00Z"


def test_fake_signal_has_no_detail_and_uses_no_agent():
    cron = FakeCron(TestClock())
    key = cron.create("mira", CronDraft("금융 예약", "", "every 1h", signal="finance"), "HEJO req")
    job = cron.jobs("mira")[0]
    assert (job.script, job.no_agent, job.prompt_preview) == ("hejo-signal.py", True, "")
    with pytest.raises(HermesUnsupported):
        cron.detail("mira", key)
    with pytest.raises(HermesUnsupported):
        cron.edit("mira", key, {"prompt": "시그널에는 내용을 넣을 수 없음"})
    with pytest.raises(HermesUnsupported):
        cron.edit("mira", key, {"catch_up": False})


def test_fake_rearm_refuses_completed_repeat():
    cron = FakeCron(TestClock())
    key = cron.create("mira", CronDraft("마침", "끝내기", "every 1h", repeat=1), "")
    cron.resume("mira", key)
    cron.clock.advance(3600)
    assert cron.fire_due() == [("mira", key)]
    with pytest.raises(CronConflict):
        cron.rearm("mira", key, "2026-01-02T00:00:00Z")


def test_fake_unreadable_schedule_does_not_change_the_job():
    cron = FakeCron(TestClock())
    key = cron.create("mira", NEWS, "")
    cron.resume("mira", key)
    with pytest.raises(HermesError):
        cron.edit("mira", key, {"schedule": "안 되는 일정"})
    assert cron.stored["mira", key].draft == NEWS
