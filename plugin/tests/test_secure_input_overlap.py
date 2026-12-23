"""자동 차례 뒤에서 기다린 내 질문의 보안 입력(수락 기준 AC11·AC12).

영수증은 어느 이벤트 사이에나 올 수 있으므로 장면마다 영수증 자리(`cut`)를 처음부터 끝까지 모두 옮겨 본다.
가짜는 연결 경계(`Overlap`)에만 두고 실제 `GatewayRunner.run_turn`을 통과시킨다.
"""

import asyncio
import json

import pytest

from harness import async_test
from hejo_app.adapter import GatewayRunner
from hejo_app.head import secure_input_relay
from hejo_app.head.secure_input_relay import SecureInputTurn
from hejo_app.head.secure_input_tool import NO_TAB
from hejo_app.hermes_gateway import SessionState
from test_secure_input_relay import ARGS, BINDING, OTHER, REQUEST, TOOL, cancelled, event, numbered, probe

BROWSE = {"name": "hejo_browser", "tool_id": "browse", "args": {"action": "read"}}
SCREEN = dict(TOOL, args=dict(ARGS, mode="screen"))
OWN = 5  # 내 차례의 세대. 앞선 자동 차례는 이보다 작다


def frame(kind, payload, admission, generation, **changes):
    return event(0, kind, payload, admission_id=admission, execution_generation=generation, **changes)


def info(generation):
    """차례 사이의 상태 알림에는 접수번호가 없고 세대는 본문에만 있다."""
    return frame("session.info", {"execution_generation": generation, "pending": []}, None, None)


def used(tool, result):
    return [("tool.start", tool), ("tool.complete", dict(tool, is_error=False, result=json.dumps(result)))]


def probed(call="probe"):
    start, done = probe(call)
    return [("tool.start", start), ("tool.complete", done)]


def auto(number, *tools, start=True, end=True):
    admission = "auto%d" % number
    rows = [frame("message.start", {"display_kind": "process_complete"}, admission, number), info(number)] if start else []
    rows += [frame("message.delta", {"text": "알림"}, admission, number)]
    rows += [frame(kind, payload, admission, number) for kind, payload in tools]
    if end:
        rows += [frame("message.complete", {"status": "complete", "text": "알림 답"}, admission, number), info(number)]
    return rows


def own(*tools, tool=TOOL, generation=OWN):
    return [frame("message.start", {}, "receipt", generation), info(generation),
            *[frame(kind, payload, "receipt", generation) for kind, payload in tools],
            frame("tool.start", tool, "receipt", generation)]


def roundtrip(state):
    current = state.generation
    state.set_generation(99)
    state.set_generation(current)


class Overlap:
    """`frames`의 앞 `cut`개는 영수증보다 먼저, 나머지는 영수증을 처리한 뒤에 도착한다. 호출 가능한 항목은 상태를 바꾼다."""

    def __init__(self, frames, cut, receipt="receipt", generation=1, **fields):
        self.state = SessionState("session", replay_epoch="epoch", last_seq=2, generation=generation,
                                  subscribed=True, vault_cursor=True)
        self.frames, self.cut = frames, cut
        self.receipt = dict(status="queued", ref={"session_id": "session"}, admission_id=receipt, **fields)

    async def wait(self, task):
        return await task

    async def subscribe(self, profile, stored, sink):
        self.sink = sink
        return self.state, None

    async def unsubscribe(self, *args):
        pass

    def deliver(self, rows):
        for row in rows:
            if callable(row):
                row(self.state)
                continue
            generation = row.get("execution_generation")
            if generation is None and row["type"] == "session.info":
                generation = row["payload"].get("execution_generation")
            if type(generation) is int:  # 실제 연결처럼 넘기기 전에 바꾼다
                self.state.set_generation(generation)
            self.sink(row)

    async def rpc(self, profile, method, params):
        assert method == "prompt.submit" and params["submission_id"] == "delivery"
        self.deliver(self.frames[:self.cut])
        # run_turn은 응답부터 큐를 기다릴 때까지 양보하지 않으므로 나머지는 영수증 처리 뒤에 온다.
        asyncio.get_running_loop().call_soon(self.deliver, self.frames[self.cut:])
        return self.receipt


def fresh(rows):
    """영수증 자리마다 새 프레임을 쓴다. 상태를 바꾸는 항목은 순번을 차지하지 않는다."""
    rows = [row if callable(row) else dict(row) for row in rows]
    numbered([row for row in rows if not callable(row)])
    return rows


class Listener:
    def __init__(self):
        self.calls = []

    def _record(self, args, live):
        self.calls.append((args, live, live()))

    def __call__(self, profile, session, delivery, args, binding, live):
        assert (profile, session, delivery) == ("mira", "session", "delivery")
        self._record((args, binding), live)
        return "screen" if binding == NO_TAB else args["mode"]

    def browser(self, profile, session, delivery, args, live):
        self._record((args, None), live)
        return True


async def play(rows, cut, **receipt):
    """마지막 도구 시작까지(또는 턴이 끝날 때까지) 소비한다. 활동은 그 도구의 dispatch 뒤에 나온다."""
    pool = Overlap(rows, cut, **receipt)
    runner = GatewayRunner(pool)
    listener = runner.secure_input_listener = Listener()
    turn = runner.run_turn(REQUEST)
    last = [row for row in rows if not callable(row)][-1]
    async with asyncio.timeout(5):
        async for item in turn:
            if item.get("key") == last["payload"].get("tool_id", "") and item.get("state") == "running":
                break
    return pool, listener, turn


async def refused(rows, **receipt):
    for cut in range(len(rows) + 1):
        _, listener, turn = await play(fresh(rows), cut, **receipt)
        assert not listener.calls, cut
        await turn.aclose()


async def connected(rows, args=ARGS, binding=BINDING, **receipt):
    for cut in range(len(rows) + 1):
        pool, listener, turn = await play(fresh(rows), cut, **receipt)
        assert [(call, valid) for call, _, valid in listener.calls] == [((args, binding), True)], cut
        live = listener.calls[0][1]
        assert await asyncio.to_thread(live)
        seq = sum(not callable(row) for row in rows) + 3
        pool.deliver([dict(frame("message.complete", {"status": "complete", "text": "끝"}, "receipt", OWN), seq=seq)])
        assert not live()
        assert [item["text"] async for item in turn if item["type"] == "completed"] == ["끝"]


# -- 거절(AC12) ------------------------------------------------------------------------------------------------

FOREIGN = {
    "in_flight": auto(1, start=False),               # (가) 접수 전부터 돌던 차례
    "started": auto(2),                              # (나)·(다) 영수증 자리에 따라 걸치거나 먼저 끝난다
    "chain": auto(1, start=False) + auto(2) + auto(3),  # (라)
    "cancelled": auto(2, end=False) + [cancelled("note")] + auto(2)[-2:],  # (마) 도는 중
    "cancelled_idle": [cancelled("note")],           # (마) 쉬는 중
}
SCENES = pytest.mark.parametrize("scene", FOREIGN)


@SCENES
@async_test
async def test_generation_roundtrip_anywhere_blocks_listener(scene):
    rows = FOREIGN[scene] + own(*probed())
    for index in range(len(rows)):
        await refused(rows[:index] + [roundtrip] + rows[index:])


@SCENES
@pytest.mark.parametrize("change", [
    {"replay": True}, {"replayed": True}, {"replay_epoch": "old"}, {"session_id": "other"}, {"profile": "other"},
    {"authority_epoch": 8}, "gap", "repeated", "subscribed", "vault_cursor", "effective_id",
])
@async_test
async def test_waiting_keeps_every_stream_check(scene, change):
    """어느 이벤트에서 어긋나든 닫힌다. 앞 차례의 이벤트라고 봐주지 않는다."""
    base = [dict(row, authority_epoch=7) for row in FOREIGN[scene] + own(*probed())]
    # 첫 이벤트의 권한 구간은 비교할 앞 값이 없으므로 두 번째부터 본다.
    for index in range(1, len(base)):
        for cut in (0, index, len(base)):
            rows = fresh(base)
            if isinstance(change, dict):
                rows[index].update(change)
            elif change in ("gap", "repeated"):
                for row in rows[index:]:
                    row["seq"] += 1 if change == "gap" else -1
            else:
                value = "other" if change == "effective_id" else False
                rows.insert(index, lambda state: setattr(state, change, value))
            _, listener, turn = await play(rows, cut)
            assert not listener.calls, (index, cut)
            await turn.aclose()


@SCENES
@pytest.mark.parametrize("name,lost", [("subscribed", False), ("vault_cursor", False), ("effective_id", "other"),
                                       ("replay_epoch", "old")])
@async_test
async def test_subscription_lost_for_one_event_closes_even_if_restored(scene, name, lost):
    rows = FOREIGN[scene] + own(*probed())
    kept = "session" if name == "effective_id" else "epoch" if name == "replay_epoch" else True
    for index in range(len(rows)):
        await refused(rows[:index] + [lambda state: setattr(state, name, lost), rows[index],
                                      lambda state: setattr(state, name, kept)] + rows[index + 1:])


@SCENES
@pytest.mark.parametrize("tools", [used(dict(TOOL, tool_id="theirs"), {"status": "entered", "length": 2}),
                                   used(dict(BROWSE, tool_id="theirs"), {"status": "ok", "text": "", "controls": []})])
@async_test
async def test_automatic_turn_tools_never_reach_listener(scene, tools):
    """자동 차례의 탭 확인·보안 입력·브라우저 도구는 0회이고, 내 도구는 그 근거를 물려받지 않는다."""
    rows = FOREIGN[scene] + auto(4, *probed("theirs-tab"), *tools, *probed("theirs-again"))
    await refused(rows + own(tool=OTHER))
    await refused(rows + own(tool=dict(TOOL, args={"mode": "wait", "label": "승인"})))
    await connected(rows + own(tool=SCREEN), args=SCREEN["args"], binding=NO_TAB)


@async_test
async def test_unfinished_probe_of_automatic_turn_is_not_completed_by_mine():
    start, done = probed()
    await refused(auto(2, start, end=False) + own(done))


@SCENES
@pytest.mark.parametrize("intruder", [
    frame("message.complete", {"status": "complete", "text": ""}, "auto1", OWN),
    frame("message.start", {}, "auto9", OWN + 1),
    frame("tool.start", OTHER, "auto1", OWN),
    frame("message.delta", {"text": "x"}, "auto1", OWN),
    frame("agent.step", {}, "auto1", OWN),
], ids=lambda row: row["type"] + "-" + row["admission_id"])
@async_test
async def test_other_admission_after_my_start_closes(scene, intruder):
    before, mine = FOREIGN[scene], own(*probed())
    for index in range(1, len(mine)):
        await refused(before + mine[:index] + [intruder] + mine[index:])


@pytest.mark.parametrize("fault", [
    "no_start", "two_starts", "same_generation", "older_generation", "bad_generation", "payload_admission",
    "payload_generation", "tool_without_admission", "start_without_admission", "complete_without_admission",
    "foreign_without_generation", "concurrent", "failed_probe",
])
@async_test
async def test_ambiguous_overlap_never_reaches_listener(fault):
    before, mine = auto(2), own(*probed())
    if fault == "no_start":
        del mine[0]
    elif fault == "two_starts":
        mine.insert(1, mine[0])
    elif fault == "same_generation":
        mine = own(*probed(), generation=2)
    elif fault == "older_generation":
        # 번호가 되돌아가도 변경 횟수는 이벤트마다 하나씩이라 횟수만으로는 드러나지 않는다.
        before.append(info(OWN + 1))
    elif fault == "bad_generation":
        mine[0] = dict(mine[0], execution_generation=True)
    elif fault == "payload_admission":
        mine[0] = dict(mine[0], payload={"admission_id": "other"})
    elif fault == "payload_generation":
        mine[0] = dict(mine[0], payload={"execution_generation": OWN + 1})
    elif fault == "tool_without_admission":
        before.insert(2, frame("tool.start", OTHER, None, 2))
    elif fault == "start_without_admission":
        before[0] = dict(before[0], admission_id=None)
    elif fault == "complete_without_admission":
        # 번호 없는 완료는 run_turn도 내 완료로 읽으므로 이 클래스만 본다.
        before.append(frame("message.complete", {"text": ""}, None, None))
        for cut in range(len(before + mine) + 1):
            assert not direct(before + mine, cut).calls
        return
    elif fault == "foreign_without_generation":
        before[2] = dict(before[2], execution_generation=None)
    elif fault == "concurrent":
        mine.insert(-1, frame("tool.start", OTHER, "receipt", OWN))
    elif fault == "failed_probe":
        mine[3] = dict(mine[3], payload=dict(mine[3]["payload"], is_error=True))
    await refused(before + mine)


@pytest.mark.parametrize("fields", [{"execution_generation": 2}, {"execution_generation": OWN + 1}, {"authority_epoch": 8}])
@async_test
async def test_receipt_that_disagrees_with_my_start_closes(fields):
    rows = [dict(row, authority_epoch=7) for row in auto(2) + own(*probed())]
    await refused(rows, **fields)


def direct(rows, cut, receipt="receipt"):
    """run_turn의 거르기에 기대지 않는지 보려고 모든 도구 시작을 그대로 dispatch한다."""
    rows = fresh(rows)
    pool, listener = Overlap(rows, cut, receipt), Listener()
    turn = SecureInputTurn("mira", "session", "delivery", pool.state)
    pending = []

    def sink(row):
        pending.append(turn.observe(row))

    pool.sink = sink

    def drain():
        for row in pending:
            if row["type"] == "tool.start":
                turn.dispatch(row, listener)
        pending.clear()

    pool.deliver(rows[:cut])
    turn.confirm(pool.receipt, set())
    drain()
    for row in rows[cut:]:
        pool.deliver([row])
        drain()
    return listener


@SCENES
@pytest.mark.parametrize("tool", [dict(SCREEN, tool_id="theirs"), dict(BROWSE, tool_id="theirs")])
def test_class_itself_refuses_foreign_tools(scene, tool):
    rows = FOREIGN[scene] + auto(4, *probed("theirs-tab"), ("tool.start", tool), end=False)
    for cut in range(len(rows) + 1):
        assert not direct(rows, cut).calls
    # 끝나지 않은 앞 차례의 도구가 있어도 내 차례는 내 근거로만 연결된다.
    rows += own(*probed())
    for cut in range(len(rows) + 1):
        assert [call for call, _, _ in direct(rows, cut).calls] == [(ARGS, BINDING)], cut


@pytest.mark.parametrize("past", [
    auto(2), auto(2, start=False), auto(2, end=False) + auto(3), [cancelled("auto2")],
    auto(2, start=False, end=False),
], ids=["finished", "in_flight", "superseded", "cancelled", "unseen_start"])
def test_receipt_for_a_passed_admission_closes(past):
    """이미 지나갔거나 시작을 못 본 접수는, 그 번호로 온전한 차례가 다시 와도 내 차례로 삼지 않는다."""
    again = [dict(row, admission_id="auto2") if row.get("admission_id") else row for row in own(*probed())]
    # 시작 없이 지나간 접수는 영수증이 먼저 와 있어도 같다. 시작이 있으면 그것은 정상적인 내 차례다.
    first = len(past) if past[0]["type"] == "message.start" else 0
    for cut in range(first, len(past + again) + 1):
        assert not direct(past + again, cut, receipt="auto2").calls
    # 대조: 같은 자리의 새 접수번호는 연결된다.
    assert len(direct(past + own(*probed()), len(past)).calls) == 1


def test_turn_finished_before_its_receipt_opens_nothing_afterwards():
    """탭 확인까지 마친 내 차례가 영수증보다 먼저 끝났으면, 뒤늦은 도구가 그 근거를 쓰지 못한다."""
    rows = own(*probed()) + [frame("message.complete", {"status": "complete", "text": "끝"}, "receipt", OWN)]
    late = [frame("tool.start", dict(tool, tool_id="late"), "receipt", OWN) for tool in (TOOL, SCREEN, BROWSE)]
    for tool in late:
        for cut in (len(rows), len(rows) + 1):
            assert not direct(rows + [tool], cut).calls
    # 탭 확인만 하고 끝난 차례도 같다.
    done = own(*probed())[:-1] + rows[-1:]
    for tool in late:
        for cut in (len(done), len(done) + 1):
            assert not direct(done + [tool], cut).calls


@SCENES
def test_disconnect_while_waiting_closes(scene):
    rows = FOREIGN[scene] + own(*probed())
    for index in range(len(rows)):
        # 끊김 표시에는 순번이 없다. 순번을 맞춰 넣어 순번 검사가 아니라 종류로 닫히는지 본다.
        broken = rows[:index] + [frame("_disconnected", {}, None, None)] + rows[index:]
        for cut in range(len(broken) + 1):
            assert not direct(broken, cut).calls


# -- 내 차례 중 다른 접수의 취소(AC21) ----------------------------------------------------------------------------

def lives(rows, receipt="receipt"):
    """영수증 자리마다, 모든 이벤트가 온 뒤에도 살아 있는 연결의 인자를 돌려준다."""
    return [[call for call, live, _ in direct(rows, cut, receipt).calls if live()] for cut in range(len(rows) + 1)]


def spots(*rows, before=()):
    """내 시작 바로 뒤부터 입력 요청이 뜬 뒤까지 모든 자리에 끼워 본다. 영수증이 더 늦으면 후보 단계가 된다."""
    mine = own(*probed())
    return [[*before, *mine[:index], *rows, *mine[index:]] for index in range(1, len(mine) + 1)]


@SCENES
@pytest.mark.parametrize("notes", [
    [cancelled("late")], [info(OWN), cancelled("late")], [cancelled("late"), cancelled("late2")],
], ids=["one", "after_info", "two"])
def test_other_cancellation_during_my_turn_changes_nothing(scene, notes):
    for rows in spots(*notes, before=FOREIGN[scene]):
        assert lives(rows) == [[(ARGS, BINDING)]] * (len(rows) + 1)


@async_test
async def test_other_cancellation_during_my_turn_connects_through_runner():
    mine = own(*probed())
    for index in range(1, len(mine)):
        await connected(auto(2) + mine[:index] + [cancelled("late"), cancelled("late2")] + mine[index:])


def bent(drop=None, payload=None, **changes):
    row = dict(cancelled("late", **(payload or {})), **changes)
    if drop:
        del row["payload"][drop]
    return row


@pytest.mark.parametrize("row", [
    *[bent(payload={"outcome": value}) for value in ("steered", "completed", "Cancelled", None, True)],
    bent("outcome"),
    *[bent(payload={"status": value}) for value in ("cancelled", "complete", None)], bent(status="complete"),
    *[bent(payload={"text": value}) for value in ("글", " ", None, [])], bent("text"),
    *[bent(payload={"content": value}) for value in ("글", None, [])],
    bent(execution_generation=OWN), bent(execution_generation=None), bent(payload={"execution_generation": OWN}),
    bent("admission_id"), bent(payload={"admission_id": "other"}), bent(payload={"admission_id": None}),
    cancelled("receipt"), cancelled(None), cancelled(" late"), cancelled(""), cancelled(7), cancelled("x" * 257),
    *[bent(type=kind) for kind in ("message.start", "message.delta", "tool.start", "tool.complete", "agent.step")],
    bent(replay=True), bent(replayed=True), bent(session_id="other"), bent(replay_epoch="old"),
])
def test_anything_but_an_exact_other_cancellation_closes(row):
    for rows in spots(row):
        assert not any(lives(rows))


def test_passed_cancellation_never_starts_or_becomes_mine():
    late = [dict(row, admission_id="late") if row.get("admission_id") else row for row in own(*probed(), generation=OWN + 1)]
    for rows in spots(cancelled("late"), late[0]):
        assert not any(lives(rows))
    # 앞 차례를 후보로 따라가다 취소된 접수가 내 영수증의 번호여도 같다.
    rows = auto(2, end=False) + [cancelled("late")] + auto(2)[-2:] + late
    assert not any(lives(rows, receipt="late"))


def test_cancellation_does_not_mend_a_broken_candidate():
    foreign = frame("tool.start", OTHER, "auto1", OWN)
    for rows in spots(foreign, cancelled("late")):
        assert not any(lives(rows))


def test_generation_roundtrip_around_cancellation_closes():
    for notes in ([roundtrip, cancelled("late")], [cancelled("late"), roundtrip]):
        for rows in spots(*notes):
            assert not any(lives(rows))


def test_passed_cancellations_keep_the_receipt_limit(monkeypatch):
    monkeypatch.setattr(secure_input_relay, "_MAX_RECEIPTS", 3)
    notes = [cancelled("late%d" % number) for number in range(3)]
    assert all(all(lives(rows)) for rows in spots(*notes[:2]))
    assert not any(any(lives(rows)) for rows in spots(*notes))


# -- 연결(AC11) ------------------------------------------------------------------------------------------------

@SCENES
@async_test
async def test_my_secure_input_connects_once_behind_automatic_turns(scene):
    await connected(FOREIGN[scene] + own(*probed()))
    await connected(FOREIGN[scene] + own(*probed()), execution_generation=OWN)


@async_test
async def test_rule_breaking_automatic_turn_does_not_spend_my_authority():
    """앞 차례의 겹친 도구·실패한 탭 확인은 그 차례의 일이다. 내 차례는 자기 이벤트로만 판정한다."""
    start, done = probed("theirs")
    bad = ("tool.complete", dict(done[1], is_error=True))
    await connected(auto(2, start, ("tool.start", OTHER)) + own(*probed()))
    await connected(auto(2, start, bad) + auto(3, end=False) + own(*probed()))


@async_test
async def test_idle_generation_change_between_turns_is_explained_by_its_event():
    """쉬는 동안의 설정 변경도 세대를 올린다. 상태 알림이 알린 변경은 왕복이 아니다."""
    await connected(auto(2) + [info(3)] + own(*probed()))
    await connected(auto(2) + [info(OWN)] + own(*probed()))
