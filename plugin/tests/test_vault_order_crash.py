"""가상 주문 실행기 단독 및 제공자 동반 강제 종료. 서명용 임시 개인키는 부모에 남는다."""

import multiprocessing
import os
import signal
from contextlib import contextmanager
from pathlib import Path

import pytest

import home_guard
from harness import TestClock
from test_vault_order import TrialExecutor, trial  # noqa: F401 - 공유 fixture


class _ProviderPipe:
    def __init__(self, pipe):
        self.pipe = pipe

    def call(self, name, *args):
        self.pipe.send((name, args))
        if not self.pipe.poll(15):
            raise RuntimeError("가상 주문 제공자 응답 시간 초과")
        return self.pipe.recv()

    def snapshot(self):
        return self.call("snapshot")

    def submit(self, key, order, deadline):
        return self.call("submit", key, order, deadline)

    def lookup(self, key):
        return self.call("lookup", key)


def _worker(home, pipe):
    home_guard.install()
    assert Path(os.environ["HERMES_HOME"]) == home
    assert Path(os.environ["HOME"]) == home.parent / "home"
    provider = _ProviderPipe(pipe)
    executor = TrialExecutor(home, provider, TestClock())
    with pipe:
        while pipe.poll(15):
            action, args = pipe.recv()
            if action == "stop":
                home_guard.assert_clean()
                return
            if action == "decide":
                result = executor.decide(*args, before_commit=lambda: provider.call("before_commit"))
            else:
                assert action == "reconcile"
                result = executor.reconcile(*args)
            pipe.send(("result", result))
        raise RuntimeError("시험 지시 시간 초과")


@contextmanager
def _spawn(home, target=_worker):
    context = multiprocessing.get_context("spawn")
    parent, child = context.Pipe()
    process = context.Process(target=target, args=(home, child))
    process.start()
    child.close()
    try:
        yield process, parent
        if process.exitcode is None:
            parent.send(("stop", ()))
            process.join(10)
            assert process.exitcode == 0
    finally:
        if process.is_alive():
            process.kill()
            process.join(10)
        parent.close()
        process.close()


def _kill(process):
    process.kill()
    process.join(10)
    assert process.exitcode == -signal.SIGKILL


def _run(worker, provider, action, *args, stop_at=None):
    process, pipe = worker
    pipe.send((action, args))
    while True:
        assert pipe.poll(10), "실행기 단계 도달 시간 초과"
        name, data = pipe.recv()
        if name == "result":
            assert stop_at is None, "지정한 중단 지점을 지나쳤습니다"
            return data
        # 제공자 단계에서 중단할 때는 실행기에게 결과를 전달하지 않는다.
        if name == stop_at or (name == "submit" and stop_at in ("confirmed", "staged")):
            if stop_at in ("confirmed", "staged"):
                assert provider.submit(*data) == stop_at
            _kill(process)
            return
        if name == "before_commit":
            pipe.send(None)
        else:
            assert name in ("snapshot", "submit", "lookup")
            pipe.send(getattr(provider, name)(*data))


@pytest.mark.parametrize("phase", ["snapshot", "before_commit", "submit", "confirmed"])
def test_executor_sigkill_and_fresh_process(hermes_home, trial, phase):
    executor, item, sign = trial
    provider = executor.provider
    ref = item["pendingRef"]
    approval = (ref, "approve", sign(item))
    committed = phase in ("submit", "confirmed")
    sent = phase == "confirmed"
    with _spawn(hermes_home) as first:
        _run(first, provider, "decide", *approval, stop_at=phase)

    assert provider.submissions == provider.confirmations == int(sent)
    with executor.open() as db:
        assert db.scalar("PRAGMA integrity_check") == "ok"
        assert db.scalar("SELECT state FROM pending WHERE id=?", (ref,)) == ("resolved" if committed else "pending")
        row = db.one("SELECT attempt, state FROM trial_attempts WHERE ref=?", (ref,))
        if committed:
            assert row and row["state"] == "unknown"
        else:
            assert row is None

    with _spawn(hermes_home) as fresh:
        expected = ("confirmed" if sent else "unknown") if committed else "absent"
        assert _run(fresh, provider, "reconcile", ref) == expected
        assert provider.submissions == int(sent)
        if committed:
            assert _run(fresh, provider, "decide", *approval) == "closed"
            other = executor.issue(item["device"])
            assert _run(fresh, provider, "decide", other["pendingRef"], "approve", sign(other)) == "blocked"
        else:
            # 미커밋은 자동 재전송하지 않는다. 같은 유효한 결정을 명시적으로 다시 제출한다.
            assert _run(fresh, provider, "decide", *approval) == "confirmed"
            assert _run(fresh, provider, "decide", *approval) == "closed"
        assert _run(fresh, provider, "reconcile", ref) == ("unknown" if phase == "submit" else "confirmed")

    assert provider.submissions == provider.confirmations == int(phase != "submit")
    assert provider.lookups == {"submit": 2, "confirmed": 1}.get(phase, 0)
    with executor.open() as db:
        assert db.scalar("SELECT COUNT(*) FROM trial_attempts") == 1
        final = db.one("SELECT attempt, state FROM trial_attempts WHERE ref=?", (ref,))
        assert final["state"] == ("unknown" if phase == "submit" else "confirmed")
        if committed:
            assert final["attempt"] == row["attempt"]
