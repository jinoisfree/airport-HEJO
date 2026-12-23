"""쉬는 세션 감시와 `GatewayPool.on_event`(계약 1.5절 '재연결', 2절 '자동 차례').

턴이 없는 동안 연결이 끊겨도 다시 붙어 이벤트가 빠지거나 겹치지 않는지, 턴의 복구와 함께 돌아도 한 번씩만 가는지 본다.
가짜 게이트웨이의 이벤트는 시험 스레드에서 직접 내고, 기다림은 모두 조건으로 한다.
"""

from __future__ import annotations

import asyncio
import threading
import time
import uuid

import pytest

from fake_gateway import Complete, Delta, Drop, FakeGateway
from harness import async_test
from hejo_app import constants
from hejo_app.adapter import GatewayRunner
from hejo_app.hermes_gateway import WATCH_BACKOFF_SECONDS, Connection, GatewayPool, HermesCompat
from hejo_app.runner import HermesUnavailable, SessionRef, TurnRequest

WAIT = 5.0
LONG = (600.0,)  # 시험이 끝날 때까지 감시가 스스로 나서지 않는 간격


class QuietGateway(FakeGateway):
    """HEJO가 보낸 턴 없이도 세션 이벤트를 내는 가짜 게이트웨이."""

    def _on_loop(self, coro):
        return asyncio.run_coroutine_threadsafe(coro, self._loop).result(10)

    def emit(self, stored: str, text: str) -> int:
        session = self.sessions[stored]
        self._on_loop(self._emit(session, "message.delta", {"text": text}))
        return session.seq

    def new_epoch(self, stored: str, *, running: bool = False) -> None:
        """재생 고리를 잃음(게이트웨이 재시작): 놓친 이벤트를 다시 줄 수 없다."""
        async def reset() -> None:
            session = self.sessions[stored]
            session.epoch, session.seq, session.running = uuid.uuid4().hex[:8], 0, running
            session.ring.clear()

        self._on_loop(reset())

    def go_dark(self) -> None:
        """연결을 끊고 다시 붙지 못하게 한다."""
        self.attach_fail = True
        self.drop_all()

    def resumes(self, stored: str) -> int:
        return len([c for c in self.calls_of("session.resume") if c["session_id"] == stored])


class Recorder:
    """`on_event`로 온 것을 모으고 조건이 될 때까지 기다린다."""

    def __init__(self) -> None:
        self.items: list[tuple[str, str, dict]] = []
        self._changed = threading.Condition()

    def __call__(self, profile: str, stored: str, params: dict) -> None:
        with self._changed:
            self.items.append((profile, stored, params))
            self._changed.notify_all()

    def of(self, stored: str) -> list[dict]:
        return [params for _, sid, params in list(self.items) if sid == stored]

    def flow(self, stored: str) -> list[str]:
        """글은 본문으로, 나머지는 종류로 적은 순서."""
        return [p["payload"]["text"] if p["type"] == "message.delta" else p["type"] for p in self.of(stored)]

    def recovered(self, stored: str) -> list[dict]:
        """이을 때마다 (재생으로 이었는가, 스냅숏이 말하는 실행 중). 더 듣지 않으면 스냅숏이 없어 `None`이다."""
        payloads = [p["payload"] for p in self.of(stored) if p["type"] == "_recovered"]
        return [{"running": p["snapshot"] and p["snapshot"]["running"], "replayed": p["replayed"]} for p in payloads]

    def wait(self, check) -> None:
        with self._changed:
            assert self._changed.wait_for(check, WAIT), [(sid, p.get("type")) for _, sid, p in self.items]


def eventually(check) -> None:
    end = time.monotonic() + WAIT
    while not check():
        assert time.monotonic() < end, "조건이 되지 않았습니다"
        time.sleep(0.005)


@pytest.fixture
def gateway():
    gw = QuietGateway().start()
    yield gw
    gw.stop()


@pytest.fixture
def heard():
    return Recorder()


@pytest.fixture
def pool(gateway, heard):
    p = GatewayPool(attach=gateway.attach, compat=HermesCompat())
    p.connect_timeout = 2.0
    p.watch_backoff = (0.01, 0.02, 0.05)
    p.on_event = heard
    yield p
    p.close()


def opened(pool, name: str = "r1") -> str:
    return pool.run(pool.create_session("mira", name, None))[0]


# -- on_event ------------------------------------------------------------------------------------------------------
def test_event_reaches_listener_once_before_sinks_with_the_stored_id():
    order: list = []
    pool = GatewayPool(attach=lambda profile: None, compat=HermesCompat())
    pool.on_event = lambda profile, stored, params: order.append(("listener", profile, stored, params["type"]))
    conn = Connection("mira", None, pool)
    state = conn.bind("stored", {"session_id": "effective", "replay_epoch": "e", "last_sequence": 0})
    state.sinks.append(lambda params: order.append(("sink", params["type"], state.generation)))
    event = {"type": "message.start", "session_id": "effective", "replay_epoch": "e", "seq": 1, "execution_generation": 7}
    conn.accept_event(event)
    conn.accept_event(event)  # 같은 순번
    conn.close_now()
    conn.close_now()
    assert order == [("listener", "mira", "stored", "message.start"), ("sink", "message.start", 7),
                     ("listener", "mira", "stored", "_disconnected"), ("sink", "_disconnected", 7)]


def test_connection_without_pool_still_delivers_to_sinks():
    seen: list = []
    conn = Connection("mira", None)
    conn.bind("s", {"session_id": "s", "replay_epoch": "e", "last_sequence": 0}).sinks.append(seen.append)
    conn.accept_event({"type": "message.start", "session_id": "s", "replay_epoch": "e", "seq": 1})
    conn.close_now()
    assert [p["type"] for p in seen] == ["message.start", "_disconnected"]


def test_listener_failure_does_not_stop_sinks_or_the_read_loop(gateway, pool, caplog):
    stored = opened(pool)
    seen = Recorder()

    def broken(profile, sid, params):
        raise RuntimeError("private-body")

    pool.on_event = broken
    pool.run(pool.subscribe("mira", stored, lambda params: seen("mira", stored, params)))
    gateway.emit(stored, "one")
    gateway.emit(stored, "two")
    seen.wait(lambda: seen.flow(stored) == ["one", "two"])
    assert gateway.attach_count == 1  # 읽기 루프가 살아 있다
    gateway.drop_all()
    seen.wait(lambda: seen.flow(stored)[-1] == "_disconnected")
    assert "RuntimeError" in caplog.text and "private-body" not in caplog.text


# -- 쉬는 동안의 끊김 --------------------------------------------------------------------------------------------------
def test_idle_session_reconnects_without_loss_or_duplicates(gateway, pool, heard):
    stored = opened(pool)
    gateway.emit(stored, "before")
    heard.wait(lambda: heard.flow(stored) == ["before"])
    gateway.go_dark()
    gateway.emit(stored, "missed 1")  # 끊긴 사이 생긴 이벤트
    gateway.emit(stored, "missed 2")
    gateway.attach_fail = False
    heard.wait(lambda: heard.recovered(stored))
    gateway.emit(stored, "after")
    heard.wait(lambda: heard.flow(stored)[-1] == "after")
    assert heard.flow(stored) == ["before", "_disconnected", "missed 1", "missed 2", "_recovered", "after"]
    assert heard.recovered(stored) == [{"running": False, "replayed": True}]
    assert gateway.violations == []


def test_lost_replay_reports_a_snapshot_recovery(gateway, pool, heard):
    stored = opened(pool)
    gateway.emit(stored, "before")
    heard.wait(lambda: heard.flow(stored) == ["before"])
    gateway.go_dark()
    gateway.new_epoch(stored, running=True)
    gateway.emit(stored, "unreachable")
    gateway.attach_fail = False
    heard.wait(lambda: heard.recovered(stored))
    gateway.emit(stored, "after")
    heard.wait(lambda: heard.flow(stored)[-1] == "after")
    assert heard.flow(stored) == ["before", "_disconnected", "_recovered", "after"]
    assert heard.recovered(stored) == [{"running": True, "replayed": False}]


def test_gap_is_not_forgotten_when_the_snapshot_attempt_breaks(gateway, pool, heard, monkeypatch):
    """스냅숏이 필요하다고 안 뒤 끊기면, 그새 받은 새 이벤트 때문에 다음 시도가 '재생으로 이었다'고 하지 않는다."""
    stored = opened(pool)
    gateway.emit(stored, "before")
    heard.wait(lambda: heard.flow(stored) == ["before"])
    original, broken = gateway._call, []

    async def call(ws, profile, method, params):
        if method == "session.resume" and not broken:
            broken.append(True)
            session = gateway.sessions[stored]
            session.subscribers.add(ws)
            await gateway._emit(session, "message.delta", {"text": "new epoch"})
            await ws.close()
        return await original(ws, profile, method, params)

    monkeypatch.setattr(gateway, "_call", call)
    gateway.go_dark()
    gateway.new_epoch(stored)
    gateway.attach_fail = False
    heard.wait(lambda: heard.recovered(stored))
    assert broken and heard.flow(stored) == ["before", "_disconnected", "new epoch", "_recovered"]
    assert heard.recovered(stored) == [{"running": False, "replayed": False}]


def test_connection_opened_by_another_call_resumes_idle_sessions_at_once(gateway, pool, heard):
    pool.watch_backoff = LONG
    first, second = opened(pool), opened(pool, "r2")
    gateway.drop_all()
    heard.wait(lambda: len(heard.items) == 2)
    gateway.emit(first, "missed")
    pool.call("mira", "profiles.list", {"include_sessions": False})
    heard.wait(lambda: heard.recovered(first) and heard.recovered(second))
    assert heard.flow(first) == ["_disconnected", "missed", "_recovered"]
    assert gateway.attach_count == 2


# -- 턴과의 공존 ------------------------------------------------------------------------------------------------------
@async_test
async def test_running_turn_and_idle_session_recover_side_by_side(gateway, pool, heard, monkeypatch):
    monkeypatch.setattr("hejo_app.adapter.RECONNECT_BACKOFF_SECONDS", (0.05,))
    stored, _ = await pool.wait(pool.create_session("mira", "r1", None))
    idle, _ = await pool.wait(pool.create_session("mira", "r2", None))
    gateway.script("mira", Delta("one"), Drop(), Delta("two"), Complete(text="done"))
    runner = GatewayRunner(pool)
    adapter_listener = pool.on_event  # 어댑터가 듣는 곳을 맡았으면 함께 부른다

    def both(profile, sid, params):
        heard(profile, sid, params)
        if adapter_listener is not None and adapter_listener is not heard:
            adapter_listener(profile, sid, params)

    pool.on_event = both
    async with asyncio.timeout(WAIT):
        events = [e async for e in runner.run_turn(TurnRequest(SessionRef("mira", stored), "d1", "hi"))]
    assert [e["text"] for e in events if e["type"] == "delta"] == ["one", "two"]
    assert events[-1]["type"] == "completed" and events[-1]["text"] == "done"
    await asyncio.to_thread(heard.wait, lambda: heard.recovered(idle) and heard.recovered(stored))
    seqs = [p["seq"] for p in heard.of(stored) if "seq" in p]
    assert seqs == list(range(1, gateway.sessions[stored].seq + 1))
    for sid in (stored, idle):
        assert len(heard.recovered(sid)) == 1
        assert heard.flow(sid).count("_disconnected") == 1
    assert gateway.attach_count == 2 and gateway.resumes(stored) == 1  # 턴의 세션은 감시가 건드리지 않았다


def test_watch_leaves_a_listening_turn_alone_and_takes_over_after_it(gateway, pool, heard):
    stored, idle = opened(pool), opened(pool, "r2")

    def sink(params):
        pass

    pool.run(pool.subscribe("mira", stored, sink))
    gateway.drop_all()
    heard.wait(lambda: heard.recovered(idle))
    assert gateway.resumes(stored) == 0 and not heard.recovered(stored)
    gateway.emit(stored, "missed")
    pool.run(pool.unsubscribe("mira", stored, sink))  # 턴이 다시 붙지 못하고 끝났다
    heard.wait(lambda: heard.recovered(stored))
    assert heard.flow(stored) == ["_disconnected", "missed", "_recovered"]


def test_new_turn_on_a_broken_session_keeps_missed_events(gateway, pool, heard):
    """새 턴이 감시보다 먼저 이으면 놓친 이벤트는 `on_event`로만 가고, 턴에는 구독한 뒤의 것만 간다."""
    pool.watch_backoff = LONG
    stored = opened(pool)
    gateway.drop_all()
    heard.wait(lambda: heard.flow(stored) == ["_disconnected"])
    gateway.emit(stored, "missed")
    turn = Recorder()
    state, snapshot = pool.run(pool.subscribe("mira", stored, lambda params: turn("mira", stored, params)))
    assert snapshot is not None and state.last_seq == 1
    gateway.emit(stored, "live")
    turn.wait(lambda: turn.flow(stored))
    assert turn.flow(stored) == ["live"]
    assert heard.flow(stored) == ["_disconnected", "missed", "_recovered", "live"]


def test_other_call_resuming_first_does_not_hide_the_gap_from_the_turn(gateway, pool, heard):
    """턴이 다시 붙기 전에 다른 호출(중단 등)이 먼저 이어도, 턴의 복구는 스냅숏을 받고 `_recovered`는 한 번이다."""
    pool.watch_backoff = LONG
    stored = opened(pool)
    seen: list = []
    state, _ = pool.run(pool.subscribe("mira", stored, seen.append))
    gateway.emit(stored, "before")
    heard.wait(lambda: heard.flow(stored) == ["before"])
    gateway.drop_all()
    heard.wait(lambda: heard.flow(stored)[-1] == "_disconnected")
    gateway.new_epoch(stored)
    _, same, _ = pool.run(pool.ensure_session("mira", stored))
    assert same is state
    assert pool.run(pool.recover("mira", stored, state)) is not None
    assert pool.run(pool.recover("mira", stored, state)) is None  # 한 번 받은 뒤에는 재생으로 잇는다
    assert heard.recovered(stored) == [{"running": False, "replayed": False}]


def test_simultaneous_recoveries_deliver_each_event_once(gateway, pool, heard):
    pool.watch_backoff = LONG
    stored = opened(pool)
    seen = Recorder()
    state, _ = pool.run(pool.subscribe("mira", stored, lambda params: seen("mira", stored, params)))
    gateway.drop_all()
    heard.wait(lambda: heard.flow(stored) == ["_disconnected"])
    for n in range(5):
        gateway.emit(stored, str(n))
    calls = [pool.submit(pool.recover("mira", stored, state)), pool.submit(pool.ensure_session("mira", stored)),
             pool.submit(pool.recover("mira", stored, state))]
    for call in calls:
        call.result(WAIT)
    assert seen.flow(stored) == ["_disconnected", "0", "1", "2", "3", "4"]
    assert heard.flow(stored) == ["_disconnected", "0", "1", "2", "3", "4", "_recovered"]


def test_finished_turns_state_stays_disconnected_after_idle_reconnect(gateway, pool, heard):
    """끝난 턴이 쥔 상태(금고의 원 연결 확인)는 쉬는 동안 다시 이어도 되살아나지 않는다."""
    stored = opened(pool)

    def sink(params):
        pass

    old, _ = pool.run(pool.subscribe("mira", stored, sink))
    pool.run(pool.unsubscribe("mira", stored, sink))
    gateway.drop_all()
    heard.wait(lambda: heard.recovered(stored))
    assert old.subscribed is False
    assert pool._conns["mira"].state(stored) is not old  # noqa: SLF001


# -- watch -----------------------------------------------------------------------------------------------------------
def test_watch_subscribes_once_from_any_thread(gateway, pool, heard):
    gateway.add_session("mira", "old-session")
    threads = [threading.Thread(target=pool.watch, args=("mira", "old-session")) for _ in range(8)]
    for t in threads:
        t.start()
    for t in threads:
        t.join(WAIT)
    eventually(lambda: gateway.sessions["old-session"].subscribers)
    pool.watch("mira", "old-session")
    gateway.emit("old-session", "auto")
    # 처음 붙는 세션도 그 앞을 듣지 못했으므로 기록까지 받아 한 번 맞춘다
    heard.wait(lambda: heard.flow("old-session") == ["_disconnected", "_recovered", "auto"])
    assert heard.recovered("old-session") == [{"running": False, "replayed": False}]
    assert [c["omit_messages"] for c in gateway.calls_of("session.resume")] == [False]
    assert gateway.resumes("old-session") == 1 and gateway.attach_count == 1
    # 감시가 먼저 이었어도 첫 턴은 새 스냅숏을 받고(토큰 시작값·도구 진행 모드), 그다음 턴은 받지 않는다
    assert pool.run(pool.subscribe("mira", "old-session", print))[1]["session_id"] == "old-session"
    assert pool.run(pool.subscribe("mira", "old-session", print))[1] is None


def test_watch_retries_while_the_gateway_is_down(gateway, pool, heard):
    gateway.add_session("mira", "old-session")
    gateway.attach_fail = True
    pool.watch("mira", "old-session")
    eventually(lambda: gateway.attach_count >= 3)
    assert heard.items == []
    gateway.attach_fail = False
    heard.wait(lambda: heard.recovered("old-session"))
    assert heard.flow("old-session") == ["_disconnected", "_recovered"]  # 몇 번 실패했든 한 번만 맞춘다


def test_deleted_session_is_dropped_and_does_not_block_others(gateway, pool, heard):
    gone, kept = opened(pool), opened(pool, "r2")
    gateway.go_dark()
    del gateway.sessions[gone]
    gateway.attach_fail = False
    heard.wait(lambda: heard.recovered(kept) and heard.recovered(gone))
    assert heard.recovered(gone) == [{"running": None, "replayed": False}]
    assert heard.recovered(kept) == [{"running": False, "replayed": True}]
    eventually(lambda: pool._watchers["mira"].done())  # noqa: SLF001


# -- 기한과 간격 -------------------------------------------------------------------------------------------------------
def test_session_unused_for_the_watch_window_is_dropped(gateway, pool, heard):
    now = [0.0]
    pool.clock = lambda: now[0]
    assert pool.watch_seconds == constants.FOLLOW_UP_WATCH_HOURS * 3600
    old = opened(pool)
    now[0] = pool.watch_seconds - 10
    recent = opened(pool, "r2")
    now[0] = pool.watch_seconds + 10
    gateway.drop_all()
    heard.wait(lambda: heard.recovered(old) and heard.recovered(recent))
    assert heard.recovered(old) == [{"running": None, "replayed": False}]  # 더 듣지 않는다고 알린다
    assert heard.recovered(recent) == [{"running": False, "replayed": True}]
    assert gateway.resumes(old) == 0 and gateway.resumes(recent) == 1


def attach_times(pool, gateway) -> list[float]:
    times: list[float] = []

    def attach(profile):
        times.append(time.monotonic())
        return gateway.attach(profile)

    pool._attach = attach  # noqa: SLF001 - 시도 시각을 적는다
    return times


def assert_spaced(times: list[float], waits: list[float]) -> None:
    gaps = [b - a for a, b in zip(times, times[1:])]
    assert all(gap >= wait * 0.9 for gap, wait in zip(gaps, waits)), gaps


def test_failed_attempts_back_off_up_to_the_cap(gateway, pool):
    assert list(WATCH_BACKOFF_SECONDS) == sorted(WATCH_BACKOFF_SECONDS) and WATCH_BACKOFF_SECONDS[-1] == 30
    pool.watch_backoff = (0.01, 0.05, 0.1)
    opened(pool)
    times = attach_times(pool, gateway)
    gateway.go_dark()
    eventually(lambda: len(times) >= 5)
    assert_spaced(times[:5], [0.05, 0.1, 0.1, 0.1])


def test_connection_that_keeps_breaking_after_recovery_also_backs_off(gateway, pool, heard):
    now = [0.0]
    pool.clock = lambda: now[0]
    pool.watch_backoff = (0.01, 0.05, 0.1)
    stored = opened(pool)
    times = attach_times(pool, gateway)

    async def drop():
        for ws in list(gateway._conns):
            await ws.close()

    def flapping(profile, sid, params):
        heard(profile, sid, params)
        if params["type"] == "_recovered" and len(times) < 5:
            asyncio.run_coroutine_threadsafe(drop(), gateway._loop)

    pool.on_event = flapping
    gateway.drop_all()
    heard.wait(lambda: len(heard.recovered(stored)) == 5)
    assert_spaced(times, [0.05, 0.1, 0.1, 0.1])
    eventually(lambda: pool._watchers["mira"].done())  # noqa: SLF001
    now[0] = 1.0  # 상한보다 오래 조용했으면 처음 간격부터 다시 센다
    gateway.drop_all()
    heard.wait(lambda: len(heard.recovered(stored)) == 6)
    eventually(lambda: pool._watchers["mira"].done())  # noqa: SLF001
    assert pool._retries["mira"][0] == 1  # noqa: SLF001


# -- 닫기 ------------------------------------------------------------------------------------------------------------
@pytest.mark.parametrize("scene", ["waiting", "attaching", "connected"])
def test_close_ends_the_watch_and_leaves_no_tasks(gateway, pool, heard, scene):
    stored = opened(pool)
    entered, release = threading.Event(), threading.Event()
    if scene == "waiting":
        pool.watch_backoff = LONG
        gateway.drop_all()
        heard.wait(lambda: heard.flow(stored) == ["_disconnected"])
    elif scene == "attaching":
        def attach(profile):
            entered.set()
            release.wait(WAIT)
            return gateway.attach(profile)

        pool._attach = attach  # noqa: SLF001
        gateway.drop_all()
        assert entered.wait(WAIT)
    before = gateway.attach_count
    try:
        pool.close()
        assert asyncio.all_tasks(pool._loop) == set()  # noqa: SLF001
        pool.watch("mira", stored)
        with pytest.raises(HermesUnavailable):
            pool.call("mira", "profiles.list", {})
    finally:
        release.set()
    pool._thread.join(WAIT)  # noqa: SLF001
    assert not pool._thread.is_alive()  # noqa: SLF001
    if scene != "attaching":
        assert gateway.attach_count == before
    assert not heard.recovered(stored)
