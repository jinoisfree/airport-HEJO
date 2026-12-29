"""신호 시각 계산. Hermes와 DB 없이 API 시각을 넣는다."""

import sys
from datetime import datetime, timedelta
from importlib.util import find_spec
from types import SimpleNamespace

import pytest

from hejo_app.clock import format_ts, next_cron, parse_ts
from hejo_app.schedules.signals import SignalStep, signal_step

SEOUL = "Asia/Seoul"
NINE = parse_ts("2026-01-01T00:00:00Z")


def test_cron_needs_five_fields_and_known_zone():
    with pytest.raises(ValueError, match="다섯 칸"):
        next_cron(NINE, "0 0 9 * * *", SEOUL)
    with pytest.raises(ValueError, match="시간대"):
        next_cron(NINE.replace(tzinfo=None), "0 9 * * *", SEOUL)
    with pytest.raises(ValueError, match="시간대"):
        next_cron(NINE, "0 9 * * *", "Unknown/Zone")


def test_missing_croniter_does_not_guess_a_time(monkeypatch):
    monkeypatch.setitem(sys.modules, "croniter", None)
    with pytest.raises(RuntimeError, match="croniter"):
        next_cron(NINE, "0 9 * * *", SEOUL)


@pytest.mark.skipif(find_spec("croniter") is None, reason="시험 환경에 croniter가 없음")
def test_real_croniter_weekend_and_invalid_expression():
    # 서울 금요일 9시 정각이면 다음 월요일
    assert format_ts(next_cron(parse_ts("2026-01-02T00:00:00Z"), "0 9 * * 1-5", SEOUL)) == "2026-01-05T00:00:00Z"
    with pytest.raises(ValueError):
        next_cron(NINE, "70 9 * * *", SEOUL)


def test_second_fall_back_hour_stays_in_the_future(monkeypatch):
    def iterator(expr, wall):
        assert (expr, wall) == ("30 1 * * *", datetime(2026, 11, 1, 1, 15))
        return SimpleNamespace(get_next=lambda kind: kind(2026, 11, 1, 1, 30))

    monkeypatch.setitem(sys.modules, "croniter", SimpleNamespace(croniter=iterator))
    found = next_cron(parse_ts("2026-11-01T06:15:00Z"), "30 1 * * *", "America/New_York")
    assert format_ts(found) == "2026-11-01T06:30:00Z"


@pytest.mark.parametrize("offset", [None, -61, 1])
def test_absent_too_early_or_future_stamp_does_nothing(offset):
    stamp = NINE + timedelta(seconds=offset) if offset is not None else None
    assert signal_step(due=NINE, last_run_at=stamp, consumed_at=None, now=NINE) is None


def test_early_stamp_waits_until_due_and_cannot_pay_for_two_minutes():
    minute = timedelta(minutes=1)
    assert signal_step(due=NINE, last_run_at=NINE - minute, consumed_at=None, now=NINE - minute) is None
    assert signal_step(due=NINE, last_run_at=NINE - minute, consumed_at=None, now=NINE) == SignalStep(True, None)
    step = signal_step(due=NINE, last_run_at=NINE, consumed_at=None, now=NINE, interval=minute)
    assert step == SignalStep(True, NINE + minute)
    assert signal_step(due=step.next_due, last_run_at=NINE, consumed_at=NINE, now=NINE + minute, interval=minute) is None


@pytest.mark.parametrize("age,deliver", [(3600, True), (3601, False), (3660, False)])
def test_midnight_looks_back_one_hour_by_slot_not_by_completion(age, deliver):
    due = parse_ts("2026-01-01T14:59:00Z")  # 서울 23:59
    now = due + timedelta(seconds=age)
    assert signal_step(due=due, last_run_at=now, consumed_at=None, now=now) == SignalStep(deliver, None)


@pytest.mark.parametrize("start,hours,runs", [("2026-01-01T14:00:00Z", 24, 399), ("2026-01-01T11:00:00Z", 6, 1595)])
def test_interval_follows_hermes_completions_for_400_days(start, hours, runs):
    # 매분 17초에 점검, 1초 뒤 완료. 다음 실행은 완료 + 주기 이후의 첫 점검이다.
    enabled = parse_ts(start)
    interval = timedelta(hours=hours)
    due = enabled + interval
    ran = due + timedelta(seconds=18)
    consumed = None
    seen = delivered = 0
    while ran < enabled + timedelta(days=400):
        now = ran + timedelta(seconds=17)
        step = signal_step(due=due, last_run_at=ran, consumed_at=consumed, now=now, interval=interval)
        assert step is not None
        seen += 1
        delivered += step.deliver
        due, consumed = step.next_due, ran
        assert signal_step(due=due, last_run_at=ran, consumed_at=consumed,
                           now=now + timedelta(seconds=30), interval=interval) is None
        ran += interval + timedelta(minutes=1)
    assert seen == runs
    assert delivered == runs


def test_interval_catches_up_once_and_advances_from_completion():
    ran = parse_ts("2026-01-04T03:00:30Z")
    assert signal_step(due=NINE, last_run_at=ran, consumed_at=None, now=ran, interval=timedelta(hours=3)) == (
        SignalStep(True, parse_ts("2026-01-04T06:00:30Z")))


def test_interval_early_completion_waits_and_does_not_move_the_next_slot_forward():
    early, interval = NINE - timedelta(seconds=60), timedelta(days=1)
    assert signal_step(due=NINE, last_run_at=early, consumed_at=None, now=early, interval=interval) is None
    step = signal_step(due=NINE, last_run_at=early, consumed_at=None, now=NINE, interval=interval)
    assert step == SignalStep(True, NINE + interval)
    assert signal_step(due=step.next_due, last_run_at=NINE, consumed_at=early, now=step.next_due, interval=interval) is None


def test_interval_skips_old_completion_even_when_a_new_slot_has_passed():
    ran = parse_ts("2026-01-01T14:59:00Z")
    assert signal_step(due=NINE, last_run_at=ran, consumed_at=None, now=ran + timedelta(seconds=3601),
                       interval=timedelta(hours=1)) == SignalStep(False, ran + timedelta(hours=1))


def test_interval_includes_exactly_an_hour_before_now():
    ran = parse_ts("2026-01-01T14:59:00Z")
    hour = timedelta(hours=1)
    assert signal_step(due=NINE, last_run_at=ran, consumed_at=None, now=ran + hour,
                       interval=hour) == SignalStep(True, ran + hour)


def _daily_cron(monkeypatch, hour):
    def iterator(expr, wall):
        assert expr == f"0 {hour} * * *" and wall.tzinfo is None
        slot = wall.replace(hour=hour, minute=0, second=0)
        return SimpleNamespace(get_next=lambda kind: slot if wall < slot else slot + timedelta(days=1))

    monkeypatch.setitem(sys.modules, "croniter", SimpleNamespace(croniter=iterator))


def test_cron_honors_registered_first_due_outside_regular_hours(monkeypatch):
    _daily_cron(monkeypatch, 9)
    due = NINE - timedelta(hours=1)  # 첫 차례는 서울 8시, 이후에는 매일 9시
    assert signal_step(due=due, last_run_at=due, consumed_at=None, now=due,
                       cron="0 9 * * *") == SignalStep(True, NINE)


def test_early_cron_stamp_skips_the_paid_slot_when_computing_next_due(monkeypatch):
    _daily_cron(monkeypatch, 9)
    assert signal_step(due=NINE, last_run_at=NINE - timedelta(seconds=12), consumed_at=None, now=NINE,
                       cron="0 9 * * *") == SignalStep(True, NINE + timedelta(days=1))


@pytest.mark.parametrize("late_seconds", [0, 1])
def test_old_cron_stamp_does_not_pay_for_a_slot_just_outside_the_hour(monkeypatch, late_seconds):
    _daily_cron(monkeypatch, 23)
    slot = parse_ts("2026-01-01T14:00:00Z")
    now = slot + timedelta(hours=1, microseconds=1)
    assert signal_step(due=slot - timedelta(days=1), last_run_at=slot + timedelta(seconds=late_seconds),
                       consumed_at=None, now=now,
                       cron="0 23 * * *") == SignalStep(False, slot + timedelta(days=1))


def test_cron_includes_exact_midnight_when_recovering_old_due(monkeypatch):
    _daily_cron(monkeypatch, 0)
    midnight = parse_ts("2026-01-03T15:00:00Z")
    assert signal_step(due=midnight - timedelta(days=2), last_run_at=midnight, consumed_at=None,
                       now=midnight + timedelta(hours=2), cron="0 0 * * *") == SignalStep(True, midnight + timedelta(days=1))


@pytest.mark.parametrize("hour,deliver", [(8, False), (9, True)])
def test_cron_after_three_days_counts_only_a_slot_already_reached_today(monkeypatch, hour, deliver):
    _daily_cron(monkeypatch, 9)
    ran = datetime.fromisoformat(f"2026-01-04T{hour:02}:00:00+09:00")
    now = datetime.fromisoformat("2026-01-04T22:00:00+09:00")
    expected = parse_ts("2026-01-05T00:00:00Z") if deliver else parse_ts("2026-01-04T00:00:00Z")
    assert signal_step(due=NINE, last_run_at=ran, consumed_at=None, now=now, cron="0 9 * * *") == SignalStep(deliver, expected)


def test_invalid_signal_inputs():
    with pytest.raises(ValueError, match="시간대"):
        signal_step(due=NINE, last_run_at=NINE, consumed_at=None, now=datetime(2026, 1, 1))
    with pytest.raises(ValueError, match="주기"):
        signal_step(due=NINE, last_run_at=NINE, consumed_at=None, now=NINE, interval=timedelta())


def test_cron_and_interval_cannot_be_combined():
    with pytest.raises(ValueError, match="주기"):
        signal_step(due=NINE, last_run_at=NINE, consumed_at=None, now=NINE,
                    cron="0 9 * * *", interval=timedelta(days=1))


@pytest.mark.parametrize("invalid", ["every 1h", "2026-01-01T03:00:00Z"])
def test_cron_argument_cannot_switch_to_a_different_schedule_type(invalid):
    with pytest.raises(ValueError, match="다섯 칸"):
        signal_step(due=NINE, last_run_at=NINE, consumed_at=None, now=NINE, cron=invalid)


@pytest.mark.parametrize("weekly", [True, False])
def test_late_signal_has_one_missed_step_and_no_replay(monkeypatch, weekly):
    # 목요일 9시 예약을 금요일 9시에 확인했다. 미처리 신호 없음(None)과 놓침을 구분한다.
    def iterator(expr, wall):
        assert expr == "0 9 * * 4" and datetime(2026, 1, 1, 9) <= wall < datetime(2026, 1, 8, 9)
        return SimpleNamespace(get_next=lambda kind: kind(2026, 1, 8, 9))

    if find_spec("croniter") is None:
        monkeypatch.setitem(sys.modules, "croniter", SimpleNamespace(croniter=iterator))
    cron = "0 9 * * 4" if weekly else None
    ran = NINE + timedelta(days=1)
    step = signal_step(due=NINE, last_run_at=ran, consumed_at=None, now=ran, cron=cron)
    assert step == SignalStep(False, NINE + timedelta(days=7) if weekly else None)
    assert signal_step(due=NINE, last_run_at=ran, consumed_at=ran, now=ran, cron=cron) is None
