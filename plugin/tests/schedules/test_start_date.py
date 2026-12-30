"""첫 실행 기준을 보존하고, 만들어진 한 예약만 시작한다."""

from __future__ import annotations

from dataclasses import asdict

import pytest

from fake_cron import FakeCron
from harness import TestClock
from hejo_app.clock import parse_ts
from hejo_app.hermes_cron import CronDraft
from hejo_app.runner import HermesUnavailable
from hejo_app.schedules.book import Book
from hejo_app.store import Store


@pytest.fixture
def desk(tmp_path):
    from hejo_app.schedules.timing import Timing

    clock = TestClock("2026-01-01T11:00:00Z")  # 서울 목요일 저녁 8시
    store = Store(tmp_path / "db", clock)
    try:
        yield Timing(Book(store), FakeCron(clock), clock)
    finally:
        store.close()


def created(desk, schedule, first, start=None):
    draft = CronDraft("알림", "읽을 일", schedule, timezone="Asia/Seoul")
    job_id = desk.cron.create("mira", draft, "HEJO a")
    desk.book.begin("a", profile="mira", owner="head", name=draft.name, topic_id=None,
                    draft={**asdict(draft), "first": first, "start": start})
    desk.book.created("a", job_id)
    return job_id


def tick(desk):
    row = desk.book.by_key("a")
    if row.state == "created":
        desk.start(row, desk.cron.jobs("mira")[0])


def test_first_run_boundaries_and_offset():
    from hejo_app.schedules.timing import first_run

    now = parse_ts("2026-01-01T11:00:00Z")
    assert first_run("every 4h", "2026-01-02", now) == ("2026-01-01T15:00:00Z",) * 2
    assert first_run("every 4h", "2026-01-01T23:40:18-04:00", now) == ("2026-01-02T03:40:18Z",) * 2
    assert first_run("every 3h", None, now) == (None, "2026-01-01T14:00:00Z")
    assert first_run("2026-01-01T21:00:00+09:00", None, now) == (None, "2026-01-01T12:00:00Z")
    for bad in ("2025-12-31", "2026-01-01T20:00", "2026-02-30", "2026-W03", "20260102", "", True):
        with pytest.raises(ValueError):
            first_run("every 3h", bad, now)
    with pytest.raises(ValueError):
        first_run("2026-01-02T00:00:00Z", "2026-01-02", now)


def test_start_syntax_for_retry_does_not_consult_current_time():
    from hejo_app.schedules.timing import normalize_start

    assert normalize_start("2025-04-21") == "2025-04-20T15:00:00Z"
    assert normalize_start("2025-04-21T00:00:00+09:00") == "2025-04-20T15:00:00Z"
    for bad in ("20250421", "2025-04-21x11:00", "2025-02-29", None):
        with pytest.raises(ValueError):
            normalize_start(bad)


def test_cron_start_today_exact_or_distant():
    pytest.importorskip("croniter")
    from hejo_app.schedules.timing import first_run

    now = parse_ts("2026-01-01T11:00:00Z")
    assert first_run("0 21 * * *", "2026-01-01", now) == ("2025-12-31T15:00:00Z", "2026-01-01T12:00:00Z")
    assert first_run("0 21 * * 5", "2026-01-02T21:00", now)[1] == "2026-01-02T12:00:00Z"
    assert first_run("0 21 * * 5", "2026-01-02T21:00:01", now)[1] == "2026-01-09T12:00:00Z"
    assert first_run("0 21 * * *", "2030-01-01", now)[1] == "2030-01-01T12:00:00Z"


def test_tomorrow_never_runs_today_and_works_after_restart(desk):
    first = "2026-01-02T12:00:00Z"
    job_id = created(desk, "0 21 * * *", first, "2026-01-01T15:00:00Z")
    tick(desk)
    assert desk.book.by_key("a").pause_note
    desk.clock.advance(3600)
    assert not desk.cron.fire_due()
    desk.clock.advance(1)
    tick(type(desk)(desk.book, desk.cron, desk.clock))
    assert desk.cron.jobs("mira")[0].next_run_at == first
    desk.clock.current = parse_ts(first)
    assert desk.cron.fire_due() == [("mira", job_id)]
    assert desk.cron.fire_due() == []
    assert desk.book.by_key("a").pause_note is None


def test_automatic_first_run_restores_grace_without_detail_lookup(desk):
    first = "2026-01-02T12:00:00Z"
    job_id = created(desk, "0 21 * * *", first, "2026-01-01T15:00:00Z")
    desk.cron.edit("mira", job_id, {"grace_minutes": 45})
    desk.book.patch("a", grace_minutes=45)
    desk.cron.resume("mira", job_id)
    desk.cron.pause("mira", job_id)
    tick(desk)
    desk.clock.advance(3601)
    tick(desk)
    assert desk.cron.stored["mira", job_id].draft.grace_minutes == 45
    assert desk.cron.jobs("mira")[0].next_run_at == first
    assert desk.cron.fire_due() == []
    assert "resume" not in desk.book.by_key("a").draft


def test_periodic_first_due_during_downtime_is_supplemented_once(desk):
    first = "2026-01-01T15:00:00Z"
    job_id = created(desk, "every 3h", first, first)
    tick(desk)
    desk.clock.advance(10800)
    tick(desk)
    assert not desk.cron.fire_due()
    desk.clock.advance(3601)
    tick(desk)
    tick(type(desk)(desk.book, desk.cron, desk.clock))
    assert desk.cron.names().count("run") == 1
    assert desk.cron.jobs("mira")[0].next_run_at == "2026-01-01T18:00:01Z"
    assert desk.book.get("mira", job_id).state == "ready"


def test_period_without_start_is_enabled_even_if_creation_takes_a_second(desk):
    created(desk, "every 3h", "2026-01-01T14:00:00Z")
    desk.clock.advance(1.25)
    tick(desk)
    assert desk.cron.jobs("mira")[0].enabled
    assert not desk.book.by_key("a").pause_note
    assert "run" not in desk.cron.names()


def test_lost_run_response_does_not_repeat_the_first_request(desk):
    first = "2026-01-01T15:00:00Z"
    created(desk, "every 3h", first, first)
    desk.clock.advance(14400)
    desk.cron.fail("run", HermesUnavailable("x"), after=True)
    try:
        tick(desk)
    except HermesUnavailable:
        pass
    fresh = type(desk)(desk.book, desk.cron, desk.clock)
    fresh.recover(desk.book.by_key("a"))
    tick(fresh)
    assert desk.cron.names().count("run") == 1
    assert desk.book.by_key("a").state == "ready"


def test_change_start_only_keep_date_on_edit_and_remove_wait(desk):
    first = "2026-01-01T12:00:00Z"
    job_id = created(desk, "every 1h", first)
    tick(desk)
    desk.change("mira", job_id, schedule="every 1h", start="2026-01-04")
    assert desk.book.by_key("a").draft["start"] == "2026-01-03T15:00:00Z"
    assert not desk.cron.jobs("mira")[0].enabled
    desk.change("mira", job_id, schedule="every 3h")
    assert desk.book.by_key("a").draft["first"] == "2026-01-03T15:00:00Z"
    desk.change("mira", job_id, schedule="every 3h", start=None)
    assert desk.book.by_key("a").draft.get("start") is None
    assert desk.cron.jobs("mira")[0].next_run_at == "2026-01-01T14:00:00Z"
    assert len(desk.cron.stored) == 1


def test_a_start_date_on_a_job_with_unknown_settings_is_refused_but_our_own_job_waits(desk):
    """전문을 읽을 수 없는 배포본에서도 HEJO가 만든 예약은 적어 둔 설정으로 시작일까지 기다린다."""
    from dataclasses import replace

    job_id = created(desk, "every 1h", "2026-01-01T12:00:00Z")
    tick(desk)
    # 주기 일정에 유예를 넣는 명령은 거절되므로 옛 저장값을 직접 준비한다.
    entry = desk.cron.stored["mira", job_id]
    entry.draft = replace(entry.draft, grace_minutes=7)
    desk.book.patch("a", grace_minutes=7)
    desk.change("mira", job_id, schedule="every 1h", start="2026-01-03")
    desk.cron.fail("edit", HermesUnavailable("끊김"), after=True)  # 임시 일정을 넣었지만 답을 잃음
    desk.clock.current = parse_ts("2026-01-02T14:00:10Z")
    with pytest.raises(HermesUnavailable):
        tick(desk)
    desk.recover(desk.book.by_key("a"))
    job, = desk.cron.jobs("mira")
    assert job.enabled and job.schedule == "every 60m" and desk.cron.fire_due() == []
    assert replace(desk.cron.stored["mira", job_id].draft, grace_minutes=None).schedule == "every 1h"


def test_start_on_manually_paused_job_stays_paused(desk):
    job_id = created(desk, "every 3h", "2026-01-01T14:00:00Z")
    tick(desk)
    desk.pause("mira", job_id)
    desk.change("mira", job_id, schedule="every 1h", start="2026-01-02")
    desk.clock.advance(86400)
    tick(desk)
    assert not desk.cron.jobs("mira")[0].enabled
    assert not desk.cron.fire_due()


def test_start_only_on_an_existing_job_preserves_its_timezone(desk):
    pytest.importorskip("croniter")
    desk.cron.verified = True  # 다른 곳에서 만든 예약의 설정은 확인한 판에서만 읽는다
    zone = "America/New_York"
    draft = CronDraft("아침", "일", "0 9 * * *", timezone=zone)
    job_id = desk.cron.create("mira", draft, "")
    desk.cron.resume("mira", job_id)
    desk.change("mira", job_id, schedule=draft.schedule, start="2026-01-04", zone=zone)
    assert desk.book.get("mira", job_id).draft["first"] == "2026-01-04T14:00:00Z"
    assert "edit" not in desk.cron.names()


def test_waiting_cron_changed_externally_to_an_interval_keeps_the_original_start(desk):
    start = "2026-01-03T15:10:00Z"
    job_id = created(desk, "0 21 * * *", "2026-01-04T12:00:00Z", start)
    tick(desk)
    desk.cron.edit("mira", job_id, {"schedule": "every 3h"})
    tick(desk)
    assert desk.book.by_key("a").draft["first"] == start
    desk.clock.current = parse_ts(start)
    tick(desk)
    assert desk.cron.names().count("run") == 1


def test_future_year_with_same_month_day_never_fires_early(desk):
    first = "2030-01-01T12:00:00Z"
    job_id = created(desk, "0 21 * * *", first, "2029-12-31T15:00:00Z")
    for year in range(2026, 2030):
        desk.clock.current = parse_ts(f"{year}-01-01T12:00:00Z")
        tick(desk)
        assert not desk.cron.fire_due()
    desk.clock.current = parse_ts("2030-01-01T00:00:00Z")
    tick(desk)
    desk.clock.current = parse_ts(first)
    assert desk.cron.fire_due() == [("mira", job_id)]
    assert "edit" not in desk.cron.names()
