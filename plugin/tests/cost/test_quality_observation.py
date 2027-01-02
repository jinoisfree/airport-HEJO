"""Distinguish a worker error from the fixed workload's scripted model failure."""

import logging

from harness import async_test
from hejo_app.head.consolidate import Consolidator

from load import CALL_OPERATIONS, MemoryEntry, compare, make_report, markdown, read_workload
from replay import WorkerFailures, replay


def test_duplicate_fact_is_a_regression_even_when_correct_facts_are_unchanged():
    fixture, fingerprint = read_workload()
    fact = MemoryEntry("continuous", "[전시시작은금요일]")
    report = make_report(fixture, fingerprint, "one memory", calls=[], measured=set(CALL_OPERATIONS),
                         entries=[fact], first_saved={})
    repeated = make_report(fixture, fingerprint, "repeated memory", calls=[], measured=set(CALL_OPERATIONS),
                           entries=[fact, fact], first_saved={})

    assert repeated["quality"]["correct"] == report["quality"]["correct"]
    assert repeated["quality"]["duplicates"] == {"전시시작은금요일": 1}
    assert compare(report, repeated)["quality_regressions"] == ["duplicates"]


def test_worker_observer_selects_failure_messages_and_ignores_exception_details():
    observer = WorkerFailures()
    old_exception = (RuntimeError, RuntimeError("synthetic legacy detail"), None)
    logs = (
        ("worker.py", logging.ERROR, "헤드 작업 처리 실패(%s)", ("consolidate",), old_exception),
        ("worker.py", logging.ERROR, "헤드 작업 처리 실패(%s)", ("consolidate",), None),
        ("worker.py", logging.ERROR, "헤드 작업 처리 실패(%s)", ("synthetic unknown detail",), None),
        ("worker.py", logging.ERROR, "헤드 작업기 주기 처리 실패", (), None),
        ("worker.py", logging.ERROR, "헤드 작업 되돌리기 실패", (), None),
        ("worker.py", logging.ERROR, "합성 무관 로그", (), old_exception),
        ("worker.py", logging.WARNING, "헤드 작업 처리 실패(%s)", ("consolidate",), None),
        ("other.py", logging.ERROR, "헤드 작업 처리 실패(%s)", ("consolidate",), None),
    )
    for path, level, msg, args, exc_info in logs:
        observer.handle(logging.LogRecord("hejo_app", level, path, 1, msg, args, exc_info))

    assert observer.counts == {"consolidate": 2, "unknown_job": 1, "worker_loop": 1, "requeue": 1}


@async_test
async def test_replay_reports_worker_exception_after_the_model_returns(hermes_home, monkeypatch, caplog):
    apply_plan = Consolidator._apply
    injected = False

    def fail_once(self, *args, **kwargs):
        nonlocal injected
        if not injected:
            injected = True
            raise RuntimeError("synthetic worker failure")
        return apply_plan(self, *args, **kwargs)

    monkeypatch.setattr(Consolidator, "_apply", fail_once)
    report = await replay(*read_workload(), "synthetic worker failure", hermes_home)

    assert injected
    assert len(report["replay"]["failure_seconds"]) == 1
    assert report["replay"]["unexpected_worker_failures"] == {"consolidate": 1}
    (record,) = [row for row in caplog.records if row.getMessage() == "헤드 작업 처리 실패(consolidate)"]
    assert record.exc_info is None
    assert "synthetic worker failure" not in record.getMessage()
    assert "작업기 예외(changed) consolidate 1건" in markdown(compare(report, report))
