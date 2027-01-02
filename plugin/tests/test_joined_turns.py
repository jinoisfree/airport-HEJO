"""Hermes가 한 차례로 묶은 알림과 질문(계약 1.5절 **묶음 차례**, 2절 **접수 구분**, 6절 **내 질문과 겹칠 때**)."""

from __future__ import annotations

import asyncio
import threading
import time

import pytest

from fake_gateway import Approve, Complete, Delta, Hold
from harness import async_test, wait_for as until
from hejo_app.adapter import GatewayRunner
from hejo_app.auto_turns import finished_turns
from hejo_app.hermes_gateway import Connection
from hejo_app.joined_turns import JoinedTurns, join
from hejo_app.runner import SessionRef, TurnRequest
from test_auto_turns import Direct, Listener, row
from test_secure_input_overlap import OWN, TOOL, connected, frame, probed
from test_turn_admission import collect, open_ref


# -- 목록에서 임자 정하기 -------------------------------------------------------------------------------------------
def started(admission, input_id=None, generation=5, **extra):
    return row(admission, input_id, execution_generation=generation, **extra)


@pytest.mark.parametrize("rows,owner", [
    ([started("n1"), started("q1", "dlv_1")], "q1"),
    ([started("q1", "dlv_1"), started("n1")], "q1"),
    ([started("n1"), started("q1", "dlv_1"), started("q2", "dlv_2"), started("n2")], "q2"),
    ([started("q1", "dlv_1"), started("t1", "tui-1")], "q1"),  # 다른 화면의 글보다 HEJO 질문이 먼저다
    ([started("n1"), started("t1", "tui-1"), started("t2", "tui-2")], "t2"),
    ([started("n1"), started("n2")], "n1"),
])
def test_joined_rows_become_one_row_of_their_owner(rows, owner):
    left, owners = join([*rows, row("q9", "dlv_9", "queued")])
    assert [item["admission_id"] for item in left] == [owner, "q9"]
    assert owners == {item["admission_id"]: owner for item in rows if item["admission_id"] != owner}


@pytest.mark.parametrize("rows", [
    [started("n1", generation=4), started("q1", "dlv_1")],            # 세대가 다르다
    [started("q1", "dlv_1"), started("q2", "dlv_2", steering=True)],  # 도는 차례에 끼워 넣는 중
    [row("n1"), row("q1", "dlv_1")],                                  # 세대를 모른다
    [row("n1", status="queued"), row("q1", "dlv_1", "queued")],
])
def test_rows_of_different_turns_are_left_alone(rows):
    assert join(rows) == (rows, {})


@pytest.mark.parametrize("pending", [None, "x", {}, [None, 3, "x"]])
def test_unreadable_list_is_empty(pending):
    assert join(pending) == ([], {})


# -- 이벤트의 번호 맞추기 -------------------------------------------------------------------------------------------
class Stream:
    """한 세션의 이벤트를 넣고 나온 것을 (종류, 접수번호)로 모은다."""

    def __init__(self):
        self.turns, self.out, self.seq, self.sinks, self.heard = JoinedTurns(), [], 0, [], []

    def emit(self, kind, admission=None, **payload):
        self.seq += 1
        self.keep(self.turns.accept({"type": kind, "seq": self.seq, "admission_id": admission, "payload": payload}, self.sinks))

    def catch_up(self, *rows, last=None):
        self.keep(self.turns.catch_up(list(rows), self.seq if last is None else last, self.seq))

    def pending(self, *rows):
        self.emit("session.info", pending=list(rows))

    def keep(self, ready):
        self.out += [(event["type"], event["admission_id"]) for event, _ in ready]
        self.heard += [(event["seq"], sinks) for event, sinks in ready]

    def names(self):
        out, self.out = self.out, []
        return out


WAITING = row("n1", status="queued"), row("q1", "dlv_1", "queued")
JOINED = started("n1"), started("q1", "dlv_1")


def test_start_waits_for_the_list_and_everything_keeps_its_order():
    s = Stream()
    s.pending(*WAITING)
    s.out.clear()
    s.emit("message.start", "n1")
    s.emit("message.complete", "x9", outcome="cancelled")  # 그 사이 취소된 다른 접수
    assert s.out == []
    s.pending(*JOINED)
    assert s.names() == [("message.start", "q1"), ("message.complete", "x9"), ("session.info", None)]
    s.emit("message.delta", "n1", text="답")
    s.pending()  # 끝난 뒤의 목록이 완료보다 먼저 와도 짝을 기억한다
    s.emit("message.complete", "n1", status="complete")
    assert s.names() == [("message.delta", "q1"), ("session.info", None), ("message.complete", "q1")]


def test_new_joined_question_keeps_the_older_completion_with_its_owner():
    s = Stream()
    s.pending(*JOINED)
    s.pending(started("n2", generation=6), started("q2", "dlv_2", generation=6))
    s.names()
    s.emit("message.complete", "n1", status="complete")
    s.emit("message.complete", "n2", status="complete")
    assert s.names() == [("message.complete", "q1"), ("message.complete", "q2")]


def test_only_a_turn_that_starts_with_someone_elses_waiting_row_is_held():
    s = Stream()
    s.emit("message.start", "모르는 접수")
    s.pending(*reversed(WAITING))
    s.emit("message.start", "q1")  # 내 질문이 맨 앞이면 누구의 차례인지 이미 안다
    assert [kind for kind, _ in s.names()] == ["message.start", "session.info", "message.start"]


def test_payload_carries_the_same_admission_and_the_original_is_untouched():
    turns = JoinedTurns()
    turns.accept({"type": "session.info", "payload": {"pending": list(JOINED)}}, [])
    original = {"type": "tool.start", "admission_id": "n1", "payload": {"admission_id": "n1", "name": "t"}}
    ((event, _),) = turns.accept(original, [])
    assert event["admission_id"] == event["payload"]["admission_id"] == "q1"
    assert original["admission_id"] == original["payload"]["admission_id"] == "n1"


def test_turn_that_ends_without_a_list_is_not_held_forever():
    s = Stream()
    s.pending(*WAITING)
    s.emit("message.start", "n1")
    s.emit("message.complete", "n1", status="complete")
    assert s.names() == [("session.info", None), ("message.start", "n1"), ("message.complete", "n1")]


def test_held_start_is_released_by_the_list_of_a_reconnect():
    s = Stream()
    s.pending(*WAITING)
    s.emit("message.start", "n1")
    s.out.clear()
    s.catch_up(*JOINED)
    s.emit("message.delta", "n1", text="답")
    assert s.names() == [("message.start", "q1"), ("message.delta", "q1")]


def test_nothing_leaves_until_the_snapshot_that_names_the_turn():
    """묶음을 알려 주는 목록을 놓쳤으면, 스냅숏보다 먼저 온 이벤트도 스냅숏으로 짝을 안 뒤에 순서대로 낸다."""
    s = Stream()
    s.turns.pause()
    s.pending(*WAITING)  # 스냅숏보다 오래된 목록. 짝을 되돌리지 않는다
    s.emit("message.delta", "n1", text="하나")
    s.emit("message.delta", "n1", text="둘")
    assert s.out == []
    s.turns.pause()  # 받지 못해 다시 요청해도 모아 둔 것을 잃지 않는다
    s.catch_up(*JOINED, last=2)
    s.emit("message.complete", "n1", status="complete")
    assert s.names() == [("session.info", None), ("message.delta", "q1"), ("message.delta", "q1"), ("message.complete", "q1")]


def test_list_newer_than_the_snapshot_wins():
    s = Stream()
    s.turns.pause()
    s.emit("message.start", "n1")
    s.pending(*JOINED)
    s.catch_up(*WAITING, last=0)
    s.emit("message.delta", "n1", text="답")
    assert s.names() == [("message.start", "q1"), ("session.info", None), ("message.delta", "q1")]


@pytest.mark.parametrize("pending", [None, "x"])
def test_snapshot_without_a_list_still_lets_events_out(pending):
    s = Stream()
    s.turns.pause()
    s.emit("message.delta", "q1", text="답")
    s.keep(s.turns.catch_up(pending, 1, 1))
    assert s.names() == [("message.delta", "q1")]


def test_listener_that_joins_while_a_start_is_held_hears_only_later_events():
    """늦게 듣기 시작한 턴에 이미 지난 순번을 주면 보안 입력이 순서가 어긋난 것으로 보고 닫힌다."""
    s = Stream()
    s.pending(row("n1", status="queued"))
    s.emit("message.start", "n1")
    s.sinks.append("내 턴")
    s.pending(started("n1"))
    assert s.heard == [(1, []), (2, []), (3, ["내 턴"])]


def test_start_with_an_earlier_question_waits_when_another_question_is_queued():
    s = Stream()
    s.pending(row("q1", "dlv_1", "queued"), row("q2", "dlv_2", "queued"))
    s.emit("message.start", "q1")
    s.pending(started("q1", "dlv_1"), started("q2", "dlv_2"))
    assert s.names() == [("session.info", None), ("message.start", "q2"), ("session.info", None)]


def test_row_that_went_back_to_the_queue_is_no_longer_joined():
    s = Stream()
    s.pending(*JOINED)
    s.pending(*WAITING)
    s.emit("message.start", "n1")
    s.pending(started("n1", generation=6), WAITING[1])  # 이번에는 알림만 돈다
    assert s.names()[-2:] == [("message.start", "n1"), ("session.info", None)]


def test_history_row_of_a_joined_turn_answers_the_last_question():
    def user(key, **meta):
        return {"role": "user", "message_id": key, "content": "글", "timestamp": 1, "display_metadata": meta}

    messages = [user("n1", submission_id="tui-1", submission_ids=["tui-1", "dlv_1", "dlv_2", "tui-2"]),
                {"role": "assistant", "content": "답", "timestamp": 2, "finish_reason": "stop"}]
    (turn,) = finished_turns({"messages": messages})
    assert (turn.delivery, turn.auto, turn.text) == ("dlv_2", False, "답")


# -- 끝까지(가짜 게이트웨이) ------------------------------------------------------------------------------------------
class Scene:
    """질문 1이 끝나고 알림 차례가 도는 동안 줄을 세운 뒤, 줄 선 것을 한 차례로 묶어 돌린다."""

    def __init__(self, fake, pool):
        fake.joins = True
        self.fake, self.pool, self.gate = fake, pool, threading.Event()
        self.runner = GatewayRunner(pool)

    async def open(self, on_event=None):
        self.ref = await open_ref(self.runner)
        self.session = self.fake.sessions[self.ref.hermes_session_id]
        self.listener = Listener(self.runner, on_event)
        self.fake.script("mira", Complete("답 1", total=100))
        await collect(self.runner, self.ref, "dlv_1")
        await self.notice(Hold(self.gate), Complete("앞선 알림", total=110))
        await until(lambda: self.session.running)

    async def notice(self, *steps):
        waiting = len(self.session.queue)
        await asyncio.to_thread(self.fake.auto_turn, self.session.id, *steps)
        if self.session.running:
            await until(lambda: len(self.session.queue) > waiting)

    async def ask(self, delivery, *steps):
        waiting = len(self.session.queue)
        self.fake.script("mira", *steps)
        turn = asyncio.create_task(collect(self.runner, self.ref, delivery))
        await until(lambda: len(self.session.queue) > waiting)
        return turn

    def answers(self):
        return [(turn.after, events[-1]["text"], events[-1]["status"]) for turn, events in zip(self.listener.turns, self.listener.events)]


@pytest.fixture
def scene(fake_gateway, gateway_pool, monkeypatch):
    monkeypatch.setattr("hejo_app.adapter.WATCH_BACKOFF_SECONDS", (0.05,))
    gateway_pool.watch_backoff = (0.01,)
    return Scene(fake_gateway, gateway_pool)


@pytest.mark.parametrize("order", [("알림", "질문"), ("질문", "알림"), ("알림", "알림", "질문", "알림")])
@async_test
async def test_question_joined_with_notices_gets_the_one_answer(scene, order):
    await scene.open()
    for item in order:
        if item == "질문":
            turn = await scene.ask("dlv_2", Delta("묶인 "), Complete("묶인 답", total=150))
        else:
            await scene.notice(Complete("나오면 안 되는 알림 답"))
    scene.gate.set()
    async with asyncio.timeout(5):
        events = await turn
        await scene.notice(Complete("다음 알림", total=170))
        await scene.listener.finished(2)
    assert [e["type"] for e in events] == ["started", "delta", "usage", "completed"]
    assert (events[-1]["text"], events[-1]["status"], events[-1]["tokens"]) == ("묶인 답", "complete", 40)
    assert scene.answers() == [("dlv_1", "앞선 알림", "complete"), ("dlv_2", "다음 알림", "complete")]


@async_test
async def test_joined_notices_are_one_automatic_turn(scene):
    await scene.open()
    await scene.notice(Complete("결과 둘"))
    await scene.notice(Complete("나오면 안 되는 답"))
    scene.gate.set()
    async with asyncio.timeout(5):
        await scene.listener.finished(2)
        assert (await collect(scene.runner, scene.ref, "dlv_2"))[-1]["status"] == "complete"
    assert scene.answers() == [("dlv_1", "앞선 알림", "complete"), ("dlv_1", "결과 둘", "complete")]


@async_test
async def test_notice_joined_with_text_from_another_screen_is_not_shown(scene):
    await scene.open()
    await scene.notice(Complete("나오면 안 되는 답"))
    await asyncio.to_thread(scene.fake.typed_turn, scene.session.id, Complete("남의 답"))
    scene.gate.set()
    async with asyncio.timeout(5):
        await scene.listener.finished(1)
        assert (await collect(scene.runner, scene.ref, "dlv_2"))[-1]["status"] == "complete"
    assert scene.answers() == [("dlv_1", "앞선 알림", "complete")]


@async_test
async def test_approval_in_a_joined_turn_belongs_to_the_question(scene):
    await scene.open()
    await scene.notice(Complete())
    scene.fake.script("mira", Approve("rm -rf ./x"), Complete("허락 뒤 답"))

    async def answer():
        events = []
        async for event in scene.runner.run_turn(TurnRequest(scene.ref, "dlv_2", "일")):
            events.append(event)
            if event["type"] == "approval":
                await asyncio.to_thread(scene.runner.respond_approval, scene.ref, event["request_id"], "once")
        return events

    turn = asyncio.create_task(answer())
    await until(lambda: len(scene.session.queue) == 2)
    scene.gate.set()
    async with asyncio.timeout(5):
        events = await turn
    assert [e["type"] for e in events] == ["started", "approval", "usage", "completed"]
    assert (events[-1]["text"], scene.answers()) == ("허락 뒤 답", [("dlv_1", "앞선 알림", "complete")])


class Cut:
    """연결을 끊고, `mend`할 때까지 다시 붙지 못하게 한다. `replayable`이 거짓이면 그 사이의 이벤트를 재생할 수 없다."""

    def __init__(self, scene):
        self.scene, self.attach, self.original = scene, threading.Event(), scene.pool._attach  # noqa: SLF001
        scene.pool._attach = self._held  # noqa: SLF001

    def _held(self, profile):
        self.attach.wait(5)
        return self.original(profile)

    def mend(self, replayable):
        if not replayable:
            self.scene.session.epoch, self.scene.session.ring = "restarted", []
        self.attach.set()


@pytest.mark.parametrize("replayable", [True, False])
@async_test
async def test_joined_question_that_ran_while_disconnected_gets_its_answer(scene, replayable):
    """끊긴 사이 묶음 차례가 시작돼 끝나도 재생이나 대화 기록에서 그 질문의 답을 찾는다."""
    await scene.open()
    await scene.notice(Complete())
    turn = await scene.ask("dlv_2", Complete("놓친 답"))
    cut = Cut(scene)
    await asyncio.to_thread(scene.fake.drop_all)
    scene.gate.set()
    async with asyncio.timeout(8):
        await until(lambda: not scene.session.running and not scene.session.queue)
        cut.mend(replayable)
        events = await turn
        await scene.listener.finished(1)
    assert (events[-1]["status"], events[-1]["text"]) == ("complete", "놓친 답")
    assert scene.answers() == [("dlv_1", "앞선 알림", "complete")]


@pytest.mark.parametrize("replayable", [True, False])
@async_test
async def test_joined_question_keeps_running_over_a_disconnect(scene, replayable):
    """묶음 차례가 도는 중에 끊겨도 놓친 글과 그 뒤의 이벤트를 모두 그 질문의 것으로 읽는다."""
    await scene.open()
    await scene.notice(Complete())
    missed, rest, first = threading.Event(), threading.Event(), asyncio.Event()
    scene.fake.script("mira", Delta("하나 "), Hold(missed), Delta("둘 "), Hold(rest), Delta("셋"), Complete("하나 둘 셋"))
    turn = asyncio.create_task(collect(scene.runner, scene.ref, "dlv_2", first))
    await until(lambda: len(scene.session.queue) == 2)
    scene.gate.set()
    async with asyncio.timeout(8):
        await first.wait()
        cut, seq = Cut(scene), scene.session.seq
        await asyncio.to_thread(scene.fake.drop_all)
        missed.set()
        await until(lambda: scene.session.seq > seq)
        cut.mend(replayable)
        await until(lambda: scene.session.subscribers)
        rest.set()
        events = await turn
        await scene.notice(Complete("다음 알림"))
        await scene.listener.finished(2)
    assert "".join(e["text"] for e in events if e["type"] == "delta") == ("하나 둘 셋" if replayable else "하나 셋")
    assert (events[-1]["status"], events[-1]["text"]) == ("complete", "하나 둘 셋")
    assert scene.answers() == [("dlv_1", "앞선 알림", "complete"), ("dlv_2", "다음 알림", "complete")]


@pytest.mark.parametrize("overtaking", ["", "틈 "])
@async_test
async def test_joined_turn_that_began_in_an_unreplayable_gap_is_read_from_the_snapshot(scene, overtaking):
    """스냅숏을 만든 뒤 나온 글 조각이 그 응답보다 먼저 와도 그 질문의 것이다."""
    await scene.open()
    await scene.notice(Complete())
    rest = threading.Event()
    turn = await scene.ask("dlv_2", Delta("놓친 "), Hold(rest), Delta("뒤"), Complete("놓친 뒤"))
    cut = Cut(scene)
    await asyncio.to_thread(scene.fake.drop_all)
    scene.gate.set()
    async with asyncio.timeout(8):
        await until(lambda: scene.session.running and not scene.session.queue)
        scene.fake.overtaking = overtaking
        cut.mend(False)
        await until(lambda: scene.session.subscribers)
        rest.set()
        events = await turn
    assert "".join(e["text"] for e in events if e["type"] == "delta") == overtaking + "뒤"
    assert (events[-1]["status"], events[-1]["text"]) == ("complete", "놓친 뒤")
    assert scene.answers() == [("dlv_1", "앞선 알림", "complete")]


@pytest.mark.parametrize("overtaking", ["", "틈 "])
@async_test
async def test_question_from_before_a_restart_is_followed_through_its_joined_turn(fake_gateway, gateway_pool, monkeypatch, overtaking):
    """HEJO가 다시 시작됐을 때 앞서 낸 질문이 알림과 묶여 돌고 있으면 같은 번호로 그 답을 이어 듣는다. 후속 답으로 넘기지 않는다."""
    monkeypatch.setattr("hejo_app.adapter.WATCH_BACKOFF_SECONDS", (0.01,))
    gateway_pool.watch_backoff = (0.01,)
    fake_gateway.joins, fake_gateway.overtaking = True, overtaking
    fake_gateway.add_session("mira", "local-old")
    session, gate, rest = fake_gateway.sessions["local-old"], threading.Event(), threading.Event()
    await asyncio.to_thread(fake_gateway.auto_turn, "local-old", Hold(gate), Complete("꺼진 사이 끝난 알림"))
    await until(lambda: session.running)
    await asyncio.to_thread(fake_gateway.auto_turn, "local-old", Complete())
    await asyncio.to_thread(fake_gateway._add, "local-old", [Hold(rest), Complete("이어진 답")], {}, {"content": "질문"},  # noqa: SLF001
                            input_id="dlv_1", automation=False)
    gate.set()
    await until(lambda: session.running and not session.queue)
    runner, ref = GatewayRunner(gateway_pool), SessionRef("mira", "local-old")
    listener = Listener(runner)
    runner.watch_sessions([ref])
    async with asyncio.timeout(5):
        await until(lambda: listener.turns)
        turn = asyncio.create_task(collect(runner, ref, "dlv_1", resumed=True))
        await until(lambda: getattr(runner._turns.session("mira", "local-old").issued.get("dlv_1"), "admission", None))  # noqa: SLF001
        rest.set()
        events = await turn
        await listener.finished(1)
    assert (events[-1]["status"], events[-1]["text"]) == ("complete", "이어진 답")
    assert [(turn.after, events[-1]["text"], events[-1]["status"]) for turn, events in zip(listener.turns, listener.events)] == [
        (None, "꺼진 사이 끝난 알림", "complete")]
    assert fake_gateway.calls_of("prompt.submit") == []


def test_state_moved_to_another_connection_still_knows_the_joined_turn():
    snapshot = {"session_id": "s", "replay_epoch": "e", "last_sequence": 1, "pending": list(JOINED)}
    moved = Connection("mira", None).bind("s", snapshot).successor()
    ((event, _),) = moved.joined.accept({"type": "message.delta", "admission_id": "n1", "payload": {}}, [])
    assert event["admission_id"] == "q1"


def test_question_from_before_a_restart_that_ended_in_a_joined_turn_is_not_handed():
    """HEJO가 다시 시작되기 전에 낸 질문이 묶음으로 돌다가, 재생할 수 없는 끊김 사이에 끝났다. 그 답은 기록에서 그 번호로 읽힌다."""
    d = Direct()
    messages = [{"role": "user", "message_id": "n1", "content": "글", "timestamp": time.time(), "display_metadata": {"submission_ids": ["dlv_1"]}},
                {"role": "assistant", "content": "답", "finish_reason": "stop", "timestamp": time.time()}]
    d.start("q1", "dlv_1")
    d.cut()
    d.rejoin(*messages)
    assert d.turns == []
    assert [(t.delivery, t.status, t.text) for t in finished_turns({"messages": messages})] == [("dlv_1", "complete", "답")]
    d.start("a1")
    assert [t.after for t in d.turns] == ["dlv_1"]  # 그 뒤의 자동 차례는 그 질문의 것이다


def test_older_snapshot_does_not_undo_a_newer_list():
    """스냅숏을 기다리는 사이 온 목록이 더 새것이면 스냅숏의 목록은 쓰지 않는다."""
    conn, seen = Connection("mira", None), []
    first = {"session_id": "s", "replay_epoch": "e", "last_sequence": 1, "pending": list(WAITING)}
    conn.bind("s", first).sinks.append(seen.append)
    for seq, (kind, payload) in enumerate([("message.start", {}), ("session.info", {"pending": list(JOINED)})], 2):
        conn.accept_event({"type": kind, "session_id": "s", "replay_epoch": "e", "seq": seq, "admission_id": "n1", "payload": payload})
    conn.bind("s", first)
    conn.accept_event({"type": "message.delta", "session_id": "s", "replay_epoch": "e", "seq": 4, "admission_id": "n1", "payload": {}})
    assert [event["admission_id"] for event in seen if event["type"] != "session.info"] == ["q1", "q1"]


# -- 보안 입력 -------------------------------------------------------------------------------------------------------
def joined_frames():
    """알림이 앞에 선 묶음에서 내 질문이 보안 입력을 부르는 이벤트. 원본에는 알림의 번호만 찍혀 있다."""
    waiting = [row("note", status="queued"), row("receipt", "delivery", "queued")]
    running = [started("note", generation=OWN), started("receipt", "delivery", OWN)]
    raw = [frame("session.info", {"execution_generation": 1, "pending": waiting}, None, None),
           frame("message.start", {}, "note", OWN),
           frame("session.info", {"execution_generation": OWN, "pending": running}, None, None),
           *[frame(kind, payload, "note", OWN) for kind, payload in probed()], frame("tool.start", TOOL, "note", OWN)]
    turns = JoinedTurns()
    return [event for item in raw for event, _ in turns.accept(item, [])]


@async_test
async def test_joined_question_can_use_secure_input_once():
    await connected(joined_frames())
