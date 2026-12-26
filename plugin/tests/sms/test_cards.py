"""문자 확인 카드(계약 6절 **헤드 문자**의 카드, AC-3·AC-5~7). 임시 폴더의 DB와 가짜 도우미만 쓴다."""

from __future__ import annotations

import logging
import sqlite3
import threading
from concurrent.futures import ThreadPoolExecutor

import pytest

from harness import TestClock

from hejo_app.errors import ApiError
from hejo_app.sms import CHANGED, HELP
from hejo_app.sms.cards import Cards
from hejo_app.sms.client import LinkError
from hejo_app.store import Store

DAY = 24 * 3600
START = "2026-01-01T00:00:00Z"
HANA = {"chat_id": 7, "name": "김하나", "handle": "+821000000001", "is_group": False}
NEW = {"to": "+821000000002", "name": "+821000000002", "handle": "+821000000002", "is_group": False}
TEXT = "내일 오후 3시에 뵐게요."
CLOSED = ("sent", "denied", "expired", "stale", "failed", "unconfirmed")


class FakeLink:
    """`Link` 대역. `during`은 도우미가 보내는 동안 할 일, `outcome`은 답 또는 던질 예외다."""

    def __init__(self):
        self.calls, self.outcome, self.during = [], {"sent": True}, lambda: None
        self.chat = {"chat_id": 7, "name": "김하나", "handles": ["+821000000001"], "is_group": False}  # 보내기 직전에 다시 보는 상대

    def call(self, method, **params):
        if method == "chats":
            assert params == {"limit": 1, "unread_only": False, "chat_id": 7}
            if isinstance(self.chat, Exception):
                raise self.chat
            return {"chats": [self.chat]}
        self.calls.append((method, params))
        self.during()
        if isinstance(self.outcome, Exception):
            raise self.outcome
        return self.outcome


class World:
    def __init__(self, path):
        self.clock, self.link, self.head, self.on = TestClock(), FakeLink(), "mira", True
        self.store = Store(path, self.clock)
        self.cards = self.make()
        self.store.run("INSERT INTO projects(id, name, created_at, updated_at) VALUES ('p', 'p', ?, ?)", (START, START))
        for no, topic in enumerate(("t1", "t2"), 1):
            self.store.run("INSERT INTO topics(id, project_id, title, flight_no, created_at, updated_at) VALUES (?, 'p', 't', ?, ?, ?)",
                           (topic, no, START, START))

    def make(self, store=None):
        return Cards(store or self.store, self.link, lambda: self.head, lambda: self.on)

    def add(self, target=HANA, text=TEXT, *, topic="t1", delivery="d1", origin="m1", note=None):
        return self.cards.add(head_profile="mira", topic_id=topic, delivery_id=delivery, origin_key=origin, target=target, text=text,
                              note=note)

    def press(self, card, action="send"):
        out = self.cards.answer(card["id"], action)
        assert out["topic_id"] == "t1" and set(out) == {"card", "topic_id"}
        return out["card"]

    def states(self, delivery="d1"):
        return [card["state"] for card in self.cards.views_of(delivery)]

    def force(self, card, state):
        self.store.run("UPDATE head_sms_cards SET state = ? WHERE id = ?", (state, card["id"]))

    def drop_topic(self):
        self.store.run("DELETE FROM topics WHERE id = 't1'")


@pytest.fixture
def world(tmp_path):
    w = World(tmp_path / "hejo.db")
    yield w
    w.store.close()


# -- 보내기 직전의 상대 확인 ------------------------------------------------------------------------------------------------
GROUP = {"chat_id": 7, "name": "가족", "handles": ["+821000000001", "+821000000002"], "is_group": True}


@pytest.mark.parametrize("target,now,note", [
    (HANA, {"handles": ["+821000000009"]}, CHANGED),
    (HANA, {"handles": ["+821000000001", "+821000000002"], "is_group": True}, CHANGED),
    ({**HANA, "name": "가족", "handle": "2명", "is_group": True}, {**GROUP, "name": "동창"}, CHANGED),
    ({**HANA, "name": "가족", "handle": "2명", "is_group": True}, {**GROUP, "handles": ["+821000000001"] * 3}, CHANGED),
    (HANA, LinkError("not_found", False), HELP["not_found"]),
    (HANA, LinkError("unavailable", True), HELP["unavailable"]),
    (HANA, {"handles": 1}, HELP["failed"]),
])
def test_a_card_never_goes_to_someone_else(world, target, now, note):
    """기록이 새로 만들어져 대화 번호의 주인이 바뀌었거나 확인하지 못하면 보내지 않는다."""
    card = world.add(target)
    world.link.chat = now if isinstance(now, Exception) else {**world.link.chat, **now}
    assert world.press(card) == {**card, "state": "failed", "note": note, "resolved_at": START}
    world.press(card)
    assert world.link.calls == []


@pytest.mark.parametrize("target,now", [
    (HANA, {"name": "하나 (회사)"}),  # 연락처 이름만 고쳤다
    ({**HANA, "name": "가족", "handle": "2명", "is_group": True}, GROUP),
])
def test_the_same_person_or_group_still_gets_it(world, target, now):
    card = world.add(target)
    world.link.chat = {**world.link.chat, **now}
    assert world.press(card)["state"] == "sent" and [name for name, _ in world.link.calls] == ["send"]


# -- 만들기 -------------------------------------------------------------------------------------------------------------
def test_add_only_makes_a_card(world):
    card = world.add(note="처음 보내는 번호입니다.")
    assert card.pop("id").startswith("smc_")
    assert card == {"name": "김하나", "handle": "+821000000001", "is_group": False, "text": TEXT, "state": "waiting",
                    "note": "처음 보내는 번호입니다.", "created_at": START, "resolved_at": None}
    assert world.link.calls == [] and world.cards.waiting_topics() == ["t1"]
    assert world.store.scalar("SELECT target FROM head_sms_cards") == '{"chat_id": 7}'


def test_view_leaves_out_an_empty_note_and_keeps_the_order(world):
    first = world.add({**HANA, "name": "가족", "handle": "3명", "is_group": True})
    second = world.add(NEW)
    assert "note" not in first and first["is_group"] is True
    assert world.cards.views_of("d1") == [first, second] and world.cards.views_of("d2") == []


def test_a_retried_answer_keeps_one_pressable_card(world):
    """답을 다시 시도하면 같은 카드는 새 답으로 옮기고, 글이 달라졌으면 옛 카드를 닫는다. 두 장을 눌러 두 통이 나가지 않는다."""
    first = world.add()
    assert world.add(delivery="d2")["id"] == first["id"]
    assert world.states("d1") == [] and world.states("d2") == ["waiting"]
    changed = world.add(text="다른 글", delivery="d3")
    assert world.states("d2") == ["stale"] and world.states("d3") == ["waiting"]
    world.press(first), world.press(changed)
    assert len(world.link.calls) == 1


@pytest.mark.parametrize("state", ["waiting", "sending", *(state for state in CLOSED if state != "stale")])
def test_same_request_gets_the_first_card(world, state):
    card = world.add()
    world.force(card, state)
    again = world.add(delivery="d2")  # 다시 시도하면 전달만 새것이다
    assert (again["id"], again["state"]) == (card["id"], state)
    assert world.store.scalar("SELECT COUNT(*) FROM head_sms_cards") == 1 and world.link.calls == []


def test_different_requests_get_their_own_cards(world):
    cards = [world.add(), world.add(origin="m2", delivery="d2"), world.add(topic="t2", delivery="d3"), world.add(NEW)]
    assert len({card["id"] for card in cards}) == 4
    assert world.states() == ["waiting", "waiting"] and world.states("d2") == world.states("d3") == ["waiting"]
    assert world.cards.waiting_topics() == ["t1", "t2"]


def test_new_card_to_the_same_person_replaces_the_waiting_one(world):
    old, other = world.add(), world.add(NEW)
    new = world.add(text="4시에 뵐게요.")
    assert world.states() == ["stale", "waiting", "waiting"]
    assert world.press(old)["state"] == "stale" and world.link.calls == []
    back = world.add()  # `stale`은 같은 부탁으로 치지 않는다
    assert back["id"] not in (old["id"], other["id"], new["id"])
    assert world.states() == ["stale", "waiting", "stale", "waiting"]


@pytest.mark.parametrize("state", ["sending", "sent", "denied"])
def test_only_a_waiting_card_becomes_stale(world, state):
    world.force(world.add(), state)
    world.add(text="4시에 뵐게요.")
    assert world.states() == [state, "waiting"]


# -- 보내기와 취소 --------------------------------------------------------------------------------------------------------
@pytest.mark.parametrize("target, where", [(HANA, {"chat_id": 7}), (NEW, {"to": "+821000000002"})])
def test_send(world, target, where):
    card = world.add(target, note="처음 보내는 번호입니다.")
    world.clock.advance(60)
    seen = []
    world.link.during = lambda: seen.append((world.cards.views_of("d1")[0], world.store.conn.in_transaction))
    sent = world.press(card)
    assert seen == [({**card, "state": "sending"}, False)]  # 도우미를 부르기 전에 확정했고 트랜잭션 밖이다
    assert sent == {**card, "state": "sent", "resolved_at": "2026-01-01T00:01:00Z"}
    assert world.link.calls == [("send", {**where, "text": TEXT})]
    assert world.cards.views_of("d1") == [sent] and world.cards.waiting_topics() == []


def test_deny(world):
    card = world.add()
    assert world.press(card, "deny") == {**card, "state": "denied", "resolved_at": START}
    assert world.press(card)["state"] == "denied" and world.link.calls == []


@pytest.mark.parametrize("state", ["sending", *CLOSED])
@pytest.mark.parametrize("action", ["send", "deny"])
def test_answered_card_does_nothing(world, state, action):
    card = world.add()
    world.force(card, state)
    assert world.press(card, action) == {**card, "state": state}
    assert world.link.calls == [] and world.states() == [state]


def test_second_press_while_sending(world):
    card, inside, go = world.add(), threading.Event(), threading.Event()
    world.link.during = lambda: (inside.set(), go.wait(10))
    with ThreadPoolExecutor(1) as pool:
        first = pool.submit(world.press, card)
        try:
            assert inside.wait(10)
            assert world.press(card)["state"] == world.press(card, "deny")["state"] == world.add()["state"] == "sending"
            assert world.cards.expire_all() == world.cards.expire_topic("t1") == [] and world.states() == ["sending"]
        finally:
            go.set()
        assert first.result(10)["state"] == "sent"
    assert len(world.link.calls) == 1


def test_presses_at_the_same_moment_send_once(world):
    with ThreadPoolExecutor(8) as pool:
        for round_ in range(20):
            card, gate = world.add(origin=f"m{round_}", delivery=f"d{round_}"), threading.Barrier(8)
            states = list(pool.map(lambda _: (gate.wait(10), world.press(card)["state"])[1], range(8)))
            assert "sent" in states and set(states) <= {"sent", "sending"}
            assert len(world.link.calls) == round_ + 1


# -- 실패 ---------------------------------------------------------------------------------------------------------------
@pytest.mark.parametrize("code, help_", [("no_automation", "no_automation"), ("unavailable", "unavailable"), ("new_code", "failed")])
def test_certain_failure(world, code, help_):
    world.link.outcome = LinkError(code, False)
    card = world.add(note="처음 보내는 번호입니다.")
    assert world.press(card) == {**card, "state": "failed", "note": HELP[help_], "resolved_at": START}
    assert world.press(card)["state"] == "failed" and len(world.link.calls) == 1


@pytest.mark.parametrize("outcome", [LinkError("failed", True), RuntimeError("x"), {}, {"sent": False}, None])
def test_unknown_result_is_unconfirmed_and_never_sent_again(world, outcome):
    world.link.outcome = outcome
    card = world.add()
    assert world.press(card) == {**card, "state": "unconfirmed", "resolved_at": START}
    world.link.outcome = {"sent": True}
    assert world.press(card)["state"] == world.add()["state"] == "unconfirmed"
    world.clock.advance(DAY)
    assert world.cards.tick() == world.cards.recover() == [] and len(world.link.calls) == 1


def test_result_that_cannot_be_written_is_not_sent_again(world, monkeypatch):
    card, run = world.add(), world.store.run

    def broken(sql, params=()):
        if params and params[0] == "sent":
            raise sqlite3.OperationalError("disk I/O error")
        return run(sql, params)

    monkeypatch.setattr(world.store, "run", broken)
    with pytest.raises(sqlite3.OperationalError):
        world.press(card)
    monkeypatch.undo()
    assert world.press(card)["state"] == "sending" and len(world.link.calls) == 1
    assert world.cards.recover() == ["t1"] and world.states() == ["unconfirmed"]


def test_claim_that_cannot_be_written_sends_nothing(world, monkeypatch):
    card = world.add()
    monkeypatch.setattr(world.store, "run", lambda *_: (_ for _ in ()).throw(sqlite3.OperationalError("disk I/O error")))
    with pytest.raises(sqlite3.OperationalError):
        world.press(card)
    monkeypatch.undo()
    assert world.link.calls == [] and world.states() == ["waiting"]


@pytest.mark.parametrize("outcome", [{"sent": True}, LinkError("failed", False), LinkError("failed", True), RuntimeError(TEXT)])
def test_logs_have_no_text_or_number(world, caplog, outcome):
    caplog.set_level(logging.DEBUG)
    world.link.outcome = outcome
    world.press(world.add())
    assert bool(caplog.records) == isinstance(outcome, Exception)
    assert not any(secret in caplog.text for secret in (TEXT, HANA["name"], HANA["handle"]))


# -- 보내면 안 되는 때 -----------------------------------------------------------------------------------------------------
def test_expiry_edge(world):
    card, late = world.add(), world.add(NEW)
    world.clock.advance(DAY - 1)
    assert world.cards.tick() == [] and world.press(card)["state"] == "sent"
    world.clock.advance(1)  # 정리가 돌기 전에 눌러도 나가지 않는다
    assert world.press(late) == {**late, "state": "expired", "resolved_at": "2026-01-02T00:00:00Z"}
    assert len(world.link.calls) == 1


def test_tick_closes_old_cards(world):
    world.add()
    world.add(NEW)
    world.clock.advance(1)
    world.add(topic="t2", delivery="d2")
    world.clock.advance(DAY - 1)
    assert world.cards.tick() == ["t1"]  # 카드가 둘이어도 주제는 한 번
    assert world.states() == ["expired", "expired"] and world.states("d2") == ["waiting"]
    assert world.cards.tick() == []


@pytest.mark.parametrize("change", [{"head": "atlas"}, {"head": ""}, {"on": False}])
def test_changed_head_or_turned_off(world, change):
    card = world.add()
    vars(world).update(change)
    assert world.press(card)["state"] == "expired"
    vars(world).update(head="mira", on=True)  # 되돌려도 살아나지 않는다
    assert world.press(card)["state"] == "expired" and world.link.calls == []


def test_expire_topic_and_all(world):
    first = world.add()
    world.press(world.add(NEW), "deny")
    world.add(topic="t2", delivery="d2")
    world.add(NEW, topic="t2", delivery="d2")
    assert world.cards.expire_topic("t1") == ["t1"] and world.cards.expire_topic("t1") == []
    assert world.states() == ["expired", "denied"] and world.states("d2") == ["waiting", "waiting"]
    assert world.press(first)["state"] == "expired" and world.link.calls == []
    assert world.cards.expire_all() == ["t2"] and world.cards.expire_all() == [] and world.cards.waiting_topics() == []


# -- 주제 삭제와 재시작 ----------------------------------------------------------------------------------------------------
def test_deleted_topic_takes_its_cards(world):
    card = world.add()
    world.drop_topic()
    assert world.cards.views_of("d1") == [] and world.cards.waiting_topics() == []
    with pytest.raises(ApiError) as error:
        world.press(card)
    assert (error.value.status, error.value.code) == (404, "sms_card_not_found") and world.link.calls == []


@pytest.mark.parametrize("outcome, end", [({"sent": True}, {"state": "sent"}), (LinkError("failed", True), {"state": "unconfirmed"}),
                                          (LinkError("failed", False), {"state": "failed", "note": HELP["failed"]})])
def test_topic_deleted_while_sending(world, outcome, end):
    card = world.add()
    world.link.outcome, world.link.during = outcome, world.drop_topic
    assert world.press(card) == {**card, "resolved_at": START, **end}
    assert world.store.scalar("SELECT COUNT(*) FROM head_sms_cards") == 0


def test_restart_leaves_a_sending_card_unconfirmed(world):
    sending, waiting = world.add(), world.add(NEW)
    world.force(sending, "sending")
    world.store.close()
    world.store = Store(world.store.path, world.clock)
    world.cards = world.make()
    assert world.cards.recover() == ["t1"] and world.cards.recover() == []
    assert world.states() == ["unconfirmed", "waiting"] and world.cards.views_of("d1")[0]["resolved_at"] == START
    assert world.press(sending)["state"] == "unconfirmed" and world.link.calls == []
    assert world.press(waiting)["state"] == "sent"


# -- 틀린 요청 -----------------------------------------------------------------------------------------------------------
@pytest.mark.parametrize("action", ["", "SEND", None, ["send"]])
def test_unknown_action(world, action):
    with pytest.raises(ApiError) as error:
        world.press(world.add(), action)
    assert (error.value.status, error.value.code) == (400, "invalid_request")
    assert world.states() == ["waiting"] and world.link.calls == []
