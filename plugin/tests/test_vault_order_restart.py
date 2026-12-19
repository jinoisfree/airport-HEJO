"""실행기와 가상 주문 제공자의 임시 DB를 분리하고 둘 다 강제 종료한다."""

import os
import sqlite3
from contextlib import closing
from pathlib import Path

import pytest

import home_guard
from fake_order_provider import SQLiteOrderProvider
from harness import TestClock
from test_vault_order import trial  # noqa: F401 - 공유 fixture
from test_vault_order_crash import _ProviderPipe, _kill, _run, _spawn


def _serve(home, pipe):
    home_guard.install()
    assert Path(os.environ["HERMES_HOME"]) == home
    assert Path(os.environ["HOME"]) == home.parent / "home"

    def pause():
        pipe.send("staged")
        # 부모가 강제 종료해야 한다. 대기 실패도 커밋하지 않는다.
        pipe.poll(15)
        raise RuntimeError("제공자 트랜잭션 중단 실패")

    with pipe, closing(SQLiteOrderProvider(home / "provider.db", TestClock())) as provider:
        while pipe.poll(15):
            name, args = pipe.recv()
            if name == "stop":
                home_guard.assert_clean()
                return
            if name == "stage":
                result = provider.submit(*args, before_commit=pause)
            else:
                assert name in ("seed", "snapshot", "submit", "lookup", "confirmed_keys")
                result = getattr(provider, name)(*args)
            pipe.send(result)
        raise RuntimeError("가상 주문 제공자 시험 시간 초과")


class _RemoteProvider(_ProviderPipe):
    def __init__(self, pipe, *, stage=False):
        super().__init__(pipe)
        self.stage = stage
        self.sent = []
        self.queries = []

    def submit(self, key, order, deadline):
        self.sent.append(key)
        return self.call("stage" if self.stage else "submit", key, order, deadline)

    def lookup(self, key):
        self.queries.append(key)
        return super().lookup(key)


@pytest.mark.parametrize("phase", ["staged", "confirmed", "recorded"])
def test_both_processes_restart_with_independent_databases(hermes_home, trial, phase):
    executor, item, sign = trial
    ref = item["pendingRef"]
    approval = (ref, "approve", sign(item))
    order = executor.provider.snapshot()
    other = executor.issue(item["device"])
    with _spawn(hermes_home, _serve) as (server, pipe), _spawn(hermes_home) as worker:
        provider = _RemoteProvider(pipe, stage=phase == "staged")
        provider.call("seed", order)
        if phase == "recorded":
            assert _run(worker, provider, "decide", *approval) == "confirmed"
            _kill(worker[0])
        else:
            _run(worker, provider, "decide", *approval, stop_at=phase)
        _kill(server)
        key, = provider.sent

    with closing(sqlite3.connect(hermes_home / "provider.db")) as db:
        assert db.execute("PRAGMA integrity_check").fetchone() == ("ok",)
    with executor.open() as db:
        assert db.scalar("PRAGMA integrity_check") == "ok"
        assert db.scalar("SELECT state FROM pending WHERE id=?", (ref,)) == "resolved"
        row = db.one("SELECT attempt, state FROM trial_attempts WHERE ref=?", (ref,))
        assert row["attempt"] == key
        assert row["state"] == ("confirmed" if phase == "recorded" else "unknown")

    # 새 자식에게는 홈 경로와 새 파이프만 전달한다. 제공자 데이터는 다시 주입하지 않는다.
    with _spawn(hermes_home, _serve) as (_, pipe), _spawn(hermes_home) as fresh:
        restored = _RemoteProvider(pipe)
        assert restored.snapshot() == order
        confirmed = phase != "staged"
        expected = "confirmed" if confirmed else "unknown"
        assert restored.call("confirmed_keys") == ([key] if confirmed else [])
        assert _run(fresh, restored, "reconcile", ref) == expected
        assert _run(fresh, restored, "decide", *approval) == "closed"
        assert _run(fresh, restored, "decide", other["pendingRef"], "approve", sign(other)) == "blocked"
        assert _run(fresh, restored, "reconcile", ref) == expected
        assert restored.sent == []
        assert restored.queries == [key] * {"staged": 2, "confirmed": 1, "recorded": 0}[phase]

        # 실행기 재전송과 구별해 제공자 자체의 중복 방지도 직접 확인한다.
        if confirmed:
            assert restored.submit(key, order, item["expires"]) == "confirmed"
            assert restored.submit(key, dict(order, amountMinor="1"), item["expires"]) == "conflict"
            assert restored.submit("other", order, item["expires"]) == "conflict"
            assert restored.lookup(key) == "confirmed"
            assert restored.call("confirmed_keys") == [key]
        else:
            assert restored.lookup(key) == "unknown"

    with executor.open() as db:
        assert db.scalar("SELECT COUNT(*) FROM trial_attempts") == 1
        assert db.scalar("SELECT state FROM trial_attempts WHERE attempt=?", (key,)) == expected
