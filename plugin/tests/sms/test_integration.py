"""헤드 문자의 전체 길(헤드 도구 → 카드 → HTTP → 도우미, 새 문자 → 깨우기 턴 → 답). 도우미만 대역이고 나머지는 실제 조립이다.

보호하는 계약: 1.9.1절 **문자 다루기**, 5절 `SmsCard`, 6절 **헤드 문자**. 갈래별 시험은 `test_cards.py`·`test_watch.py`·`test_tool_sms.py`.
"""

from __future__ import annotations

import asyncio
import json
from contextlib import asynccontextmanager

import pytest

from fake_hermes import Complete, Delta, Gate, Raise, Wait
from harness import async_test, make_env, messages, wait_for
from head.test_acceptance_delegation import ask_head
from head.test_acceptance_head import HEAD, assign
from hejo_app import runtime as rt_mod
from hejo_app.clock import format_ts
from hejo_app.constants import HEAD_SMS_RETRY_MINUTES, HEAD_WAKE_MARKER, HEAD_WAKE_TOPIC_TITLE
from hejo_app.push import rules
from hejo_app.sms import ALERTS_NEED_SMS, FIRST_TIME, HELP, NOT_IN_ALERT, SMS_OFF
from hejo_app.sms.client import LinkError

FRIEND, STRANGER = "+821000000001", "+821000000002"


class Helper:
    """도우미 대역. 대화 하나(김하나)와 그 문자를 갖고, 받은 요청을 적는다."""

    def __init__(self, clock):
        self.clock, self.calls, self.rows, self.broken, self.send_error = clock, [], [], None, None

    def text(self, text, *, from_me=False, chat_id=7):
        self.rows.append({"id": len(self.rows) + 1, "chat_id": chat_id, "chat_name": "김하나", "sender": "" if from_me else "김하나",
                          "from_me": from_me, "at": format_ts(self.clock.now()), "text": text, "attachments": 0, "is_reaction": False})

    def sent(self):
        return [params for method, params in self.calls if method == "send"]

    def call(self, method, **params):
        self.calls.append((method, params))
        if self.broken:
            raise LinkError(self.broken)
        return getattr(self, "on_" + method)(**params)

    def on_status(self):
        return {"version": "1", "database": "ok", "contacts": True}

    def on_chats(self, *, limit, unread_only, query=None, chat_id=None):
        chat = {"chat_id": 7, "name": "김하나", "handles": [FRIEND], "is_group": False, "unread": 1, "last_at": "2026-01-01T00:00:00Z"}
        if chat_id not in (None, 7):
            raise LinkError("not_found")
        return {"chats": [chat] if query is None or query in ("하나", "010-0000-0001", FRIEND) else []}

    def on_find_contact(self, *, name):
        return {"contacts": [{"name": "김하나", "handle": FRIEND}] if name == "하나" else []}

    def on_history(self, *, chat_id, limit, before=None):
        return {"messages": [r for r in self.rows if r["chat_id"] == chat_id and (before is None or r["id"] < before)][-limit:]}

    def on_search(self, *, query, limit):
        return {"messages": [r for r in self.rows if query in r["text"]][:limit]}

    def on_after(self, *, since_rowid, limit):
        found = [r for r in self.rows if r["id"] > since_rowid]
        return {"messages": found[:limit], "next_rowid": found[:limit][-1]["id"] if found else since_rowid,
                "has_more": len(found) > limit, "generation": "g1"}

    def on_latest(self):
        return {"rowid": len(self.rows), "generation": "g1"}

    def on_send(self, **_params):
        if self.send_error:
            raise self.send_error
        return {"sent": True}


class Office:
    def __init__(self, env, helper, room):
        self.env, self.helper, self.room = env, helper, room
        self.desk = env.runtime.service.head_sms
        self.topic = self.session = self.gate = None

    async def ask(self, text="문자 보내 줘"):
        self.topic = (await self.env.ok(await self.env.post(f"/projects/{self.room}/topics", {"title": "문자"}), 201))["id"]
        _origin, self.session, self.gate = await ask_head(self.env, self.topic, text)

    async def call(self, session=None, **command):
        return json.loads(await asyncio.to_thread(rt_mod.dispatch_head, HEAD, session or self.session, {"command": command}))

    async def ok(self, **command):
        out = await self.call(**command)
        assert out["ok"], out
        return out["rows"]

    async def ok_in(self, session, **command):
        out = await self.call(session, **command)
        assert out["ok"], out
        return out["rows"]

    async def finish(self):
        self.gate.open()
        await self.env.idle()
        return await self.cards()

    async def cards(self, topic=None):
        return [c for m in await messages(self.env, topic or self.topic) for c in m.get("sms_cards", [])]

    async def press(self, card_id, action="send"):
        return await self.env.ok(await self.env.post(f"/head/sms-cards/{card_id}", {"action": action}))

    async def waits(self):
        return [c["topic_id"] for c in (await self.env.ok(await self.env.get("/pending")))["card_topics"]]

    async def card(self, text="내일 봐"):
        await self.ask()
        row, = await self.ok(action="sms_send", chat_id=7, text=text)
        await self.finish()
        return row["card_id"]

    async def alert(self, *steps):
        """묶을 때가 된 새 문자로 깨우기 턴을 하나 만든다."""
        if steps:
            self.env.fake.script(HEAD, *steps)
        self.env.clock.advance(61)
        await self.desk.tick()

    def wakes(self):
        return [dict(r) for r in self.env.runtime.store.all("SELECT * FROM deliveries WHERE head_wake IS NOT NULL ORDER BY seq")]


@asynccontextmanager
async def office(home, *, on=True, alerts=False):
    async with make_env(home) as env:
        service = env.runtime.service
        service.head_desk.loop = asyncio.get_running_loop()
        room = (await assign(env, memory_profile=""))["project_id"]
        rt_mod.mark_guard(HEAD)
        helper = Helper(env.clock)
        service.head_sms.link.call = helper.call
        if on:
            await service.head_sms.set_enabled(True)
        if alerts:
            await service.head_sms.set_alerts(True)
        o = Office(env, helper, room)
        try:
            yield o
        finally:
            if o.gate is not None:
                o.gate.open()
        await env.idle()


# -- 켜기 ---------------------------------------------------------------------------------------------------------------
@async_test
async def test_sms_is_off_until_the_card_is_pressed(hermes_home):
    """AC-14: 처음에는 꺼져 있고, 두 설정을 한 카드로 켜며, 끄기는 바로 된다."""
    async with office(hermes_home, on=False) as o:
        await o.ask("문자 켜 줘")
        assert (await o.call(action="sms_chats"))["error"] == SMS_OFF
        assert (await o.call(action="settings_set", key="head.sms_alerts", value=True))["error"] == ALERTS_NEED_SMS
        first, = await o.ok(action="settings_set", key="head.sms", value=True)
        second, = await o.ok(action="settings_set", key="head.sms_alerts", value=True)
        assert first["state"] == second["state"] == "waiting"
        assert await o.desk.settings() == {"enabled": False, "alerts": False}
        await o.finish()
        change = [c for m in await messages(o.env, o.topic) for c in m.get("setting_changes", [])][0]
        done = await o.env.ok(await o.env.post(f"/head/setting-cards/{change['card_id']}", {"action": "apply"}))
        assert [c["state"] for c in done["changes"]] == ["applied", "applied"]
        assert await o.desk.settings() == {"enabled": True, "alerts": True}
        await o.ask("문자 꺼 줘")
        assert (await o.ok(action="settings_set", key="head.sms", value=False))[0]["state"] == "applied"
        assert await o.desk.settings() == {"enabled": False, "alerts": False}


@pytest.mark.parametrize("code", sorted(HELP))
@async_test
async def test_every_helper_problem_reaches_the_head_as_a_sentence(hermes_home, code):
    """AC-15"""
    async with office(hermes_home) as o:
        await o.ask()
        o.helper.broken = code
        assert (await o.call(action="sms_chats"))["error"] == HELP[code]


# -- 보내기 --------------------------------------------------------------------------------------------------------------
@async_test
async def test_a_message_goes_only_when_the_card_is_pressed_and_only_once(hermes_home):
    """AC-3·4·5·17"""
    async with office(hermes_home) as o:
        await o.ask()
        row, = await o.ok(action="sms_send", to="010-0000-0001", text="내일 3시에 봐\n역에서")
        card, = await o.finish()
        assert o.helper.sent() == []
        assert (card["id"], card["name"], card["handle"], card["text"], card["state"], "note" in card) == (
            row["card_id"], "김하나", FRIEND, "내일 3시에 봐\n역에서", "waiting", False)
        assert (await o.env.ok(await o.env.get(f"/topics/{o.topic}")))["setting_waiting"] is True and await o.waits() == [o.topic]
        done = await asyncio.gather(o.press(card["id"]), o.press(card["id"]))
        assert o.helper.sent() == [{"chat_id": 7, "text": "내일 3시에 봐\n역에서"}]
        assert "sent" in {d["card"]["state"] for d in done}
        again = await o.press(card["id"])
        assert again["card"]["state"] == "sent" and "setting_waiting" not in again["topic"]
        assert len(o.helper.sent()) == 1 and await o.waits() == []


@async_test
async def test_a_new_number_is_marked_on_the_card(hermes_home):
    async with office(hermes_home) as o:
        await o.ask()
        await o.ok(action="sms_send", to=STRANGER, text="안녕하세요")
        card, = await o.finish()
        assert (card["name"], card["handle"], card["note"]) == (STRANGER, STRANGER, FIRST_TIME)
        assert (await o.press(card["id"]))["card"]["state"] == "sent" and o.helper.sent() == [{"to": STRANGER, "text": "안녕하세요"}]


@async_test
async def test_a_chat_whose_name_only_looks_like_the_number_is_not_chosen(hermes_home):
    """이름에 번호가 든 다른 대화로 가지 않는다."""
    async with office(hermes_home) as o:
        o.helper.on_chats = lambda **_: {"chats": [{"chat_id": 9, "name": "가게 " + STRANGER, "handles": ["+821000000009"],
                                                    "is_group": False, "unread": 0, "last_at": "2026-01-01T00:00:00Z"}]}
        await o.ask()
        await o.ok(action="sms_send", to=STRANGER, text="안녕하세요")
        card, = await o.finish()
        await o.press(card["id"])
        assert o.helper.sent() == [{"to": STRANGER, "text": "안녕하세요"}]


@async_test
async def test_an_unknown_result_is_not_sent_again(hermes_home):
    """AC-6"""
    async with office(hermes_home) as o:
        card = await o.card()
        o.helper.send_error = LinkError("unavailable", maybe_sent=True)
        assert (await o.press(card))["card"]["state"] == "unconfirmed"
        await o.press(card)
        await o.desk.tick()
        assert len(o.helper.sent()) == 1


@pytest.mark.parametrize("how", ["deny", "archive", "head", "off", "day"])
@async_test
async def test_a_closed_card_never_sends(hermes_home, how):
    """AC-7·14: 취소, 보관, 헤드 교체, 끔, 24시간."""
    async with office(hermes_home, alerts=True) as o:
        card = await o.card()
        if how == "deny":
            await o.press(card, "deny")
        elif how == "archive":
            await o.env.ok(await o.env.post(f"/topics/{o.topic}/archive"))
        elif how == "head":
            await assign(o.env, profile="mira", memory_profile="")
            assert await o.desk.settings() == {"enabled": False, "alerts": False}
        elif how == "off":
            await o.desk.set_enabled(False)
        else:
            o.env.clock.advance(24 * 3600)
            await o.desk.tick()
        assert o.topic not in await o.waits()
        state = (await o.press(card))["card"]["state"]
        assert state == ("denied" if how == "deny" else "expired") and o.helper.sent() == []


@async_test
async def test_card_requests_are_checked(hermes_home):
    async with office(hermes_home) as o:
        for body in ({}, {"action": "apply"}, {"action": "send", "text": "다른 글"}, []):
            assert (await o.env.post("/head/sms-cards/smc_none", body)).status_code == 400
        assert (await o.env.post("/head/sms-cards/smc_none", {"action": "send"})).json()["error"]["code"] == "sms_card_not_found"


# -- 새 문자 알림 ----------------------------------------------------------------------------------------------------------
@async_test
async def test_an_important_message_is_told_with_a_reply_card(hermes_home):
    """AC-8·12: 알림 턴에서 그 대화에만 답장 카드를 낼 수 있고, 글이 [SILENT]여도 카드는 숨기지 않는다."""
    async with office(hermes_home, alerts=True) as o:
        o.helper.text("내일 몇 시에 볼까?")
        gate = Gate()
        await o.alert(Wait(gate), Delta("[SILENT]"), Complete())
        def alerts():
            return [c for c in o.env.fake.calls_of("run_turn") if (c["text"] or "").startswith(HEAD_WAKE_MARKER)]
        await wait_for(alerts)
        turn, = alerts()
        assert "내일 몇 시에 볼까?" in turn["text"] and turn["profile"] == HEAD
        wake, = o.wakes()
        session = o.env.runtime.store.scalar("SELECT hermes_session_id FROM topic_sessions WHERE id = ?", (wake["topic_session"],))
        await wait_for(lambda: o.wakes()[0]["state"] == "running")
        assert not (await o.call(session, action="sms_send", to=STRANGER, text="응"))["ok"]
        assert (await o.call(session, action="sms_read", chat_id=8))["error"] == NOT_IN_ALERT
        assert not (await o.call(session, action="note", kind="open_item", line="x", body=""))["ok"]
        made = await o.call(session, action="sms_send", chat_id=7, text="3시 어때?")
        assert made["ok"], made
        gate.open()
        await o.env.idle()
        reply = (await messages(o.env, wake["topic_id"]))[-1]
        assert reply["sms_cards"][0]["text"] == "3시 어때?" and not rules.silent(reply)
        listed = (await o.env.ok(await o.env.get("/unread-topics")))["items"]
        assert {"topic_id": wake["topic_id"], "project_id": listed[0]["project_id"], "seq": reply["seq"]} in listed  # 보이는 카드이므로 새 글이다
        assert o.env.runtime.store.scalar("SELECT title FROM topics WHERE id = ?", (wake["topic_id"],)) == HEAD_WAKE_TOPIC_TITLE
        assert await o.waits() == [wake["topic_id"]] and o.helper.sent() == []


@async_test
async def test_an_unimportant_message_stays_quiet_and_is_read_once(hermes_home):
    """AC-8"""
    async with office(hermes_home, alerts=True) as o:
        o.helper.text("ㅋㅋㅋ")
        await o.alert(Delta("[SILENT]"), Complete())
        await o.env.idle()
        wake, = o.wakes()
        assert wake["state"] == "done" and rules.silent((await messages(o.env, wake["topic_id"]))[-1])
        for _ in range(3):
            o.env.clock.advance(600)
            await o.desk.tick()
        assert len(o.wakes()) == 1


@async_test
async def test_a_retried_alert_leaves_one_pressable_card(hermes_home):
    """카드를 만든 뒤 실패한 알림을 다시 해도 같은 답장이 두 번 나가지 않는다."""
    async with office(hermes_home, alerts=True) as o:
        o.helper.text("내일 몇 시에 볼까?")
        made = []
        for text, last in (("3시 어때?", Raise(RuntimeError("x"))), ("3시 어때?", Raise(RuntimeError("x"))), ("4시 어때?", Complete())):
            gate = Gate()
            count = len(o.wakes())
            await o.alert(Wait(gate), Delta("[SILENT]"), last)
            await wait_for(lambda: len(o.wakes()) == count + 1 and o.wakes()[-1]["state"] == "running")
            session = o.env.runtime.store.scalar("SELECT hermes_session_id FROM topic_sessions WHERE id = ?", (o.wakes()[-1]["topic_session"],))
            made.append((await o.ok_in(session, action="sms_send", chat_id=7, text=text))[0]["card_id"])
            gate.open()
            await o.env.idle()
            o.env.clock.advance(HEAD_SMS_RETRY_MINUTES * 60)
        assert made[0] == made[1] != made[2]
        rows = o.env.runtime.store.all("SELECT id, state FROM head_sms_cards ORDER BY seq")
        assert [tuple(r) for r in rows] == [(made[0], "stale"), (made[2], "waiting")]


@async_test
async def test_a_failed_alert_comes_back_later(hermes_home):
    async with office(hermes_home, alerts=True) as o:
        o.helper.text("병원 예약 확인해 주세요")
        await o.alert(Raise(RuntimeError("x")))
        await o.env.idle()
        assert [w["state"] for w in o.wakes()] == ["failed"]
        o.env.clock.advance(29 * 60)
        await o.desk.tick()
        assert len(o.wakes()) == 1
        o.env.clock.advance(2 * 60)
        await o.desk.tick()
        await o.env.idle()
        assert [w["state"] for w in o.wakes()] == ["failed", "done"]


@async_test
async def test_a_long_trouble_is_left_once_without_a_turn(hermes_home):
    """새 문자를 10분 넘게 읽지 못하면 `챙길 일`에 정해진 글이 한 번 남는다. AI는 부르지 않는다."""
    async with office(hermes_home, alerts=True) as o:
        o.helper.text("비밀 이야기 하나")
        o.helper.broken = "no_permission"
        for _ in range(11):  # 처음 실패는 09:01, 마지막은 꼭 10분 뒤다
            o.env.clock.advance(60)
            await o.desk.tick()
        await o.env.idle()
        assert o.wakes() == []
        for _ in range(5):
            o.env.clock.advance(60)
            await o.desk.tick()
            await o.env.idle()
        note, = o.wakes()
        assert (note["state"], note["recipient_profile"], note["head_wake"][:5]) == ("done", HEAD, "note_")
        assert o.env.runtime.store.scalar("SELECT title FROM topics WHERE id = ?", (note["topic_id"],)) == HEAD_WAKE_TOPIC_TITLE
        last = (await messages(o.env, note["topic_id"]))[-1]
        assert (last["author_profile"], last["state"], last["text"]) == (
            HEAD, "completed", "2026-01-01 09:01부터 새 문자를 확인하지 못하고 있어요. " + HELP["no_permission"])
        assert o.env.fake.calls_of("run_turn") == []
        assert await o.desk.settings() == {"enabled": True, "alerts": True}


# -- 남는 것 --------------------------------------------------------------------------------------------------------------
@async_test
async def test_received_text_is_not_stored_and_cards_go_with_the_topic(hermes_home):
    async with office(hermes_home, alerts=True) as o:
        o.helper.text("비밀 이야기 하나")
        await o.alert(Delta("[SILENT]"), Complete())
        await o.env.idle()
        store = o.env.runtime.store
        for table in ("head_sms_cards", "head_sms_state", "head_sms_reminders", "deliveries", "messages"):
            assert "비밀 이야기" not in json.dumps([dict(r) for r in store.all(f"SELECT * FROM {table}")], ensure_ascii=False)
        card = await o.card()
        store.run("DELETE FROM topics WHERE id = ?", (o.topic,))
        assert (await o.env.post(f"/head/sms-cards/{card}", {"action": "send"})).status_code == 404 and o.helper.sent() == []
