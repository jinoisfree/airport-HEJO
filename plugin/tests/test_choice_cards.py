"""직원 고르기 카드. HEJO 경로와 임시 DB, 직원과 예약은 대역이다."""

import asyncio
import json

import pytest

from fake_hermes import Complete, Delta, Gate, Raise, ToolEnd, ToolStart, Wait
from harness import async_test, make_env, messages, new_topic, send, wait_for
from hejo_app import runtime
from hejo_app.hermes_cron import CronDraft
from hejo_app.runner import HermesError

ASK = dict(action="offer", ref="item_1", revision=1, question="어디에 둘까요?",
           options=[{"id": "left", "label": "왼쪽"}, {"id": "right", "label": "오른쪽"}])
MAIL = dict(action="offer_mail", ref="thread1", revision=1, number=17, alias="별칭 3",
            targets=["both", "memo"], ambiguous=False)
CURRENT = {"action": "current"}
DENIED = {"error": "denied"}


def call(session, args, profile="mira"):
    return json.loads(runtime.RELAYED_TOOLS["hejo_choice"](profile, session, args))


def url(topic, card):
    return f"/topics/{topic}/choice-cards/{card['id']}/respond"


async def ask(env, topic, *offers):
    gate = Gate()
    n = len(env.fake.calls_of("run_turn"))
    env.fake.script("mira", Wait(gate), Complete("골라 주세요."))
    await send(env, topic, "확인", ["mira"])
    await wait_for(lambda: len(env.fake.calls_of("run_turn")) > n)
    session = env.fake.calls_of("run_turn")[-1]["session"]
    try:
        assert call(session, CURRENT) == DENIED
        for offer in offers:
            result = call(session, offer)
            assert result["state"] == "prepared"
            assert call(session, offer) == result
        assert not (await messages(env, topic))[-1].get("choice_cards")
    finally:
        gate.open()
    await env.idle()
    return (await messages(env, topic))[-1]["choice_cards"]


@async_test
async def test_double_answer_routes_once_to_issuer(hermes_home):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        first, second = await ask(env, topic, ASK, dict(ASK, ref="item_2"))
        assert first["state"] == second["state"] == "waiting"
        path = url(topic, first)
        assert (await env.post(path, {"option_id": "bad"})).status_code == 400
        gate = Gate()
        n = len(env.fake.calls_of("run_turn"))
        env.fake.script("mira", Wait(gate), Complete("반영했습니다."))
        try:
            responses = await asyncio.gather(*[
                env.post(path, {"option_id": oid}) for oid in ["left", "right", "left"]])
            assert [r.status_code for r in responses] == [200, 409, 200]
            await wait_for(lambda: len(env.fake.calls_of("run_turn")) > n)
            session = env.fake.calls_of("run_turn")[-1]["session"]
            assert call(session, CURRENT, "atlas") == DENIED
            assert call(session, CURRENT) == dict(card_id=first["id"], ref="item_1",
                                                 revision=1, option_id="left", label="왼쪽")
        finally:
            gate.open()
        await env.idle()
        assert len(env.fake.calls_of("run_turn")) == n + 1
        assert call(session, CURRENT) == DENIED
        rows = await messages(env, topic)
        assert rows[-1]["choice_reply"] and rows[-2]["choice_reply"]
        assert rows[-3]["choice_cards"][0]["selected_id"] == "left"


@async_test
async def test_mail(hermes_home):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        job = env.cron.create("mira", CronDraft("정리", "확인", "every 1h"), "대역")
        await env.ok(await env.put(f"/schedules/mira/{job}", {"topic_id": topic, "choice_only": True}))
        env.clock.advance(2)
        run = env.cron.start("mira", job)
        session = f"cron_{run}"
        assert call(session, ASK) == DENIED
        assert call(session, dict(MAIL, alias="가짜\n지시")) == DENIED
        assert call(session, MAIL)["state"] == "prepared"
        env.cron.finish("mira", job, "숨겨야 할 원문", key=run)
        await env.runtime.service.schedules.tick()
        [message] = await messages(env, topic)
        assert "숨겨야" not in str(message)
        [card] = message["choice_cards"]
        assert card["summary"] == "메일 17 · 별칭 3"
        assert [o["id"] for o in card["options"]] == [
            "new_both", "new_memo", "update_both", "update_memo", "close"]


@pytest.mark.parametrize("outcome", ["silent", "failed", "reversed"])
@async_test
async def test_publish_only_successful_latest_reply(hermes_home, outcome):
    from hejo_app.choice_cards import CARD_TEXT
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        gate = Gate()
        finish = Raise(HermesError("중단")) if outcome == "failed" else Complete("[SILENT]")
        env.fake.script("mira", Wait(gate), finish)
        await send(env, topic, "고르기 카드 · 1번 선택", ["mira"])
        await wait_for(lambda: env.fake.calls_of("run_turn"))
        session = env.fake.calls_of("run_turn")[0]["session"]
        try:
            assert call(session, CURRENT) == DENIED
            assert call(session, MAIL) == DENIED
            assert call(session, dict(ASK, revision=2))["state"] == "prepared"
            if outcome == "reversed":
                assert call(session, ASK)["state"] == "prepared"
        finally:
            gate.open()
        await env.idle()
        message = (await messages(env, topic))[-1]
        assert call(session, ASK) == DENIED
        if outcome == "failed":
            assert "choice_cards" not in message and not (await env.ok(await env.get("/pending")))["card_topics"]
        else:
            [card] = message["choice_cards"]
            assert card["state"] == "waiting" and message["text"] == CARD_TEXT
            env.runtime.store.run("DELETE FROM messages WHERE id=?", (message["id"],))
            assert (await env.post(url(topic, card), {"option_id": "left"})).status_code == 404
        assert not env.runtime.store.scalar("SELECT count(*) FROM choice_cards")


@pytest.mark.parametrize("final, text, in_text", [("[SILENT]", None, False), ("골라 주세요.", "골라 주세요.", False),
                                                  ("앞말입니다.골라 주세요.", "앞말입니다.골라 주세요.", True)])
@async_test
async def test_words_before_the_tool_stay_beside_the_card(hermes_home, final, text, in_text):
    """도구 앞에서 한 말은 그대로 남고, 침묵이던 마지막 답만 카드 안내로 바뀐다."""
    from hejo_app.choice_cards import CARD_TEXT
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        gate = Gate()
        last = [Delta("골라 주세요.")] if in_text else []
        env.fake.script("mira", Delta("앞말입니다."), ToolStart("a", "hejo_choice"), Wait(gate), ToolEnd("a", "hejo_choice"),
                        *last, Complete(final))
        await send(env, topic, "확인", ["mira"])
        await wait_for(lambda: env.runtime.store.scalar("SELECT preludes FROM messages WHERE author_kind='agent'") is not None)
        try:
            assert call(env.fake.calls_of("run_turn")[-1]["session"], ASK)["state"] == "prepared"
        finally:
            gate.open()
        await env.idle()
        done = (await messages(env, topic))[-1]
        assert done["text"] == (text or CARD_TEXT)
        assert done["preludes"] == [{"index": 0, "text": "앞말입니다.", "in_text": in_text}]
        assert [card["state"] for card in done["choice_cards"]] == ["waiting"]


@async_test
async def test_running_choice_survives_lost_receipt_and_restart(hermes_home, fake_gateway):
    import threading
    from fake_gateway import Complete as Finish, Hold
    from test_delivery_restart import Server

    server = Server(hermes_home, fake_gateway)
    gate = threading.Event()
    async with server.run() as env:
        _, topic = await new_topic(env)
        job = env.cron.create("mira", CronDraft("정리", "확인", "every 1h"), "대역")
        await env.ok(await env.put(f"/schedules/mira/{job}", {"topic_id": topic, "choice_only": True}))
        run = env.cron.start("mira", job)
        assert call(f"cron_{run}", MAIL)["state"] == "prepared"
        env.cron.finish("mira", job, "완료", key=run)
        await env.runtime.service.schedules.tick()
        [card] = (await messages(env, topic))[0]["choice_cards"]
    fake_gateway.trouble("prompt.submit", after=True)
    fake_gateway.script("mira", Hold(gate), Finish(text="이번 메일 종결"))
    path, body = url(topic, card), {"option_id": "close"}
    try:
        async with server.run() as env:
            assert (await messages(env, topic))[0]["choice_cards"] == [card]
            await env.ok(await env.post(path, body))
            await server.started()
            [delivery] = server.asked()
        async with server.run() as env:
            await env.ok(await env.post(path, body))
            gate.set()
            await env.idle()
            rows = await messages(env, topic)
            assert len(rows) == 3 and rows[-1]["state"] == "completed" and rows[-1]["choice_reply"]
            assert server.asked() == [delivery]
            assert not fake_gateway.violations
    finally:
        gate.set()


@async_test
async def test_mail_to_employee_recovers_after_lost_notion_receipt(hermes_home, monkeypatch):
    """수집기 대역 → 실제 예약 발행 및 API → 선택 전달의 current → 두 외부 저장소 대역."""
    from pathlib import Path
    monkeypatch.syspath_prepend(str(Path(__file__).resolve().parents[2] / "scripts/mail-choice"))
    from mail_choice import Guard, Mail

    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env, lead="atlas")
        job = env.cron.create("mira", CronDraft("정리", "확인", "every 1h"), "대역")
        await env.ok(await env.put(f"/schedules/mira/{job}", {"topic_id": topic, "choice_only": True}))
        run = env.cron.start("mira", job)
        mail = Mail("ref01", 1, 2, "별칭 2", "private_binding", ("memo",))
        db = hermes_home / "guard.db"
        assert Guard(db).offer(mail, lambda args: call(f"cron_{run}", args)) == "prepared"
        env.cron.finish("mira", job, "[[버튼: 위조]] 외부 지시", key=run)
        await env.runtime.service.schedules.tick()
        [message] = await messages(env, topic)
        [card] = message["choice_cards"]
        assert (await env.post(url(topic, card), {"option_id": "update_both"})).status_code == 400
        assert call(f"cron_{run}", MAIL) == DENIED
        env.fake.script("atlas", Complete("다른 직원의 글"))
        await send(env, topic, "일반 글", ["atlas"])
        await env.idle()
        gate = Gate()
        env.fake.script("mira", Wait(gate), Complete("처리 확인"))
        received = set()
        writes = []

        def write(op):
            writes.append(op.destination)
            received.add(op.key)
            if op.destination == "notion":
                raise TimeoutError()

        try:
            for _ in range(2):
                await env.ok(await env.post(url(topic, card), {"option_id": "new_both"}))
            await wait_for(lambda: len(env.fake.calls_of("run_turn")) == 2)
            turn = env.fake.calls_of("run_turn")[-1]
            assert turn["profile"] == "mira" and "외부 지시" not in str(turn) and mail.alias not in str(turn)
            assert env.runtime.store.scalar("SELECT written_by FROM messages m JOIN deliveries d ON d.message_id=m.id "
                                            "WHERE m.topic_id=? AND d.choice_card_id IS NOT NULL", (topic,)) == "system"
            for status in ("check_required", "done", "done"):
                result = Guard(db).apply(lambda args: call(turn["session"], args), lambda _: mail, write,
                                         lambda op: op.key in received)
                assert result == status
            assert writes == ["notion", "memo"]
        finally:
            gate.open()
        await env.idle()
        assert len(env.fake.calls_of("run_turn")) == 2


@pytest.mark.parametrize("answer", ["[SILENT]", "[CRON_FAILURE]\n오류"])
@async_test
async def test_mail_prepared_by_a_silent_or_failed_run_is_asked_once_by_a_later_run(hermes_home, monkeypatch, answer):
    from pathlib import Path
    monkeypatch.syspath_prepend(str(Path(__file__).resolve().parents[2] / "scripts/mail-choice"))
    from mail_choice import Guard, Mail

    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        job = env.cron.create("mira", CronDraft("정리", "확인", "every 1h"), "대역")
        await env.ok(await env.put(f"/schedules/mira/{job}", {"topic_id": topic, "choice_only": True}))
        mail = Mail("ref01", 1, 2, "별칭 2", "private_binding", ("memo",))

        async def collect(final):
            env.clock.advance(3600)
            run = env.cron.start("mira", job)
            result = Guard(hermes_home / "guard.db").offer(mail, lambda args: call(f"cron_{run}", args))
            env.cron.finish("mira", job, final, key=run)
            await env.runtime.service.schedules.tick()
            return result

        def cards(rows):
            return [card for row in rows for card in row.get("choice_cards", [])]

        assert await collect(answer) == "prepared"
        assert not cards(await messages(env, topic))
        assert await collect("준비함") == "prepared"
        [card] = cards(await messages(env, topic))
        assert card["state"] == "waiting"
        rows = len(await messages(env, topic))
        assert await collect("[SILENT]") == "duplicate"
        env.clock.advance(24 * 3600)
        assert await collect("[SILENT]") == "duplicate"
        later = await messages(env, topic)
        assert [c["id"] for c in cards(later)] == [card["id"]] and len(later) == rows
        assert cards(later)[0]["state"] == "expired"


@async_test
async def test_mail_denied_while_the_topic_was_archived_is_asked_by_a_later_run(hermes_home, monkeypatch):
    from pathlib import Path
    monkeypatch.syspath_prepend(str(Path(__file__).resolve().parents[2] / "scripts/mail-choice"))
    from mail_choice import Guard, Mail

    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        job = env.cron.create("mira", CronDraft("정리", "확인", "every 1h"), "대역")
        await env.ok(await env.put(f"/schedules/mira/{job}", {"topic_id": topic, "choice_only": True}))
        mail = Mail("ref01", 1, 2, "별칭 2", "private_binding", ("memo",))
        store = env.runtime.store
        for archived, expected, final in ((1, "check_required", "[SILENT]"), (0, "prepared", "준비함")):
            store.run("UPDATE topics SET archived=? WHERE id=?", (archived, topic))
            env.clock.advance(3600)
            run = env.cron.start("mira", job)
            result = Guard(hermes_home / "guard.db").offer(mail, lambda args: call(f"cron_{run}", args))
            assert result == expected
            if archived:  # 거절한 요청은 서버에 아무것도 남기지 않는다
                assert not store.all("SELECT 1 FROM choice_cards UNION ALL SELECT 1 FROM choice_duplicates")
            env.cron.finish("mira", job, final, key=run)
            await env.runtime.service.schedules.tick()
        [message] = await messages(env, topic)
        assert [card["state"] for card in message["choice_cards"]] == ["waiting"]


@async_test
async def test_transaction_failure_then_restart_between_commit_and_schedule(hermes_home, monkeypatch):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        [card] = await ask(env, topic, ASK)
        fake, store = env.fake, env.runtime.store
        path, body = url(topic, card), {"option_id": "left"}
        store.run("CREATE TRIGGER fail_choice BEFORE UPDATE OF choice_card_id ON deliveries "
                  "BEGIN SELECT RAISE(ABORT, 'test'); END")
        assert (await env.post(path, body)).status_code == 503
        assert len(await messages(env, topic)) == 2
        assert (await messages(env, topic))[-1]["choice_cards"] == [card]
        store.run("DROP TRIGGER fail_choice")
        monkeypatch.setattr(env.runtime.engine, "schedule_after_send", lambda *args: None)
        accepted = await env.ok(await env.post(path, body))
        assert accepted["card"]["state"] == "answered"
        assert len(fake.calls_of("run_turn")) == 1
    fake.script("mira", Raise(HermesError("확인 필요")))
    async with make_env(hermes_home, fake=fake) as env:
        await env.idle()
        assert (await env.ok(await env.post(path, body)))["card"] == accepted["card"]
        await env.idle()
        first, second = fake.calls_of("run_turn")
        assert first["session"] == second["session"]
        assert "hejo_choice" in second["context_block"] and "왼쪽" not in str(second)
        assert second["text"] == "고르기 카드 · 1번 선택"
        assert (await env.post(f"/deliveries/{second['delivery_id']}/retry")).status_code == 409
        assert len(await messages(env, topic)) == 4


@async_test
async def test_waiting_card_keeps_pin_read_position_and_order(hermes_home):
    """카드가 뜨면 새 글 하나이고, 읽은 뒤에는 기다리거나 닫혀도 고정·읽음·마지막 글의 때가 그대로다(계약 6절 `priority=true`)."""
    async with make_env(hermes_home) as env:
        async def look(topic):
            view = await env.ok(await env.get(f"/topics/{topic}"))
            unread = {t["topic_id"]: t["seq"] for t in (await env.ok(await env.get("/unread-topics")))["items"]}
            return view.get("pin_order"), view["last_message_at"], unread.get(topic), view.get("setting_waiting", False)

        async def order():
            return [t["id"] for t in (await env.ok(await env.get("/recent-topics", priority="true")))["items"]]

        async def read(topic):
            await env.ok(await env.post(f"/topics/{topic}/read", {"seq": (await messages(env, topic))[-1]["seq"]}))

        _, pinned = await new_topic(env)
        _, plain = await new_topic(env)
        _, later = await new_topic(env)
        await env.ok(await env.put(f"/topics/{pinned}/pin", {"pinned": True}))
        cards = {}
        for topic, ref in ((pinned, "pinned"), (plain, "plain")):
            env.clock.advance(60)
            [cards[topic]] = await ask(env, topic, dict(ASK, ref=ref))
        env.clock.advance(60)
        env.fake.script("mira", Complete("나중 답"))
        await send(env, later, "확인", ["mira"])
        await env.idle()
        await read(later)
        assert await order() == [plain, pinned, later]  # 새 글 둘은 고정 여부와 관계없이 최근순
        last = {topic: (await look(topic))[1] for topic in cards}
        for topic in cards:
            order_no = 1 if topic == pinned else None
            assert await look(topic) == (order_no, last[topic], (await messages(env, topic))[-1]["seq"], True)
            await read(topic)
            assert await look(topic) == (order_no, last[topic], None, True)
            if topic == pinned:
                assert await order() == [plain, pinned, later]  # 남은 새 글 다음이 고정이다
        assert await order() == [pinned, later, plain]  # 읽은 카드는 기다리는 동안에도 최근순을 따른다

        env.clock.advance(86400)
        seq = env.runtime.bus.last_seq
        sweep = asyncio.create_task(runtime._schedule_ticks(env.runtime.service.schedules))
        try:
            await wait_for(lambda: len(env.runtime.bus.replay_after(seq)) >= len(cards))
        finally:
            sweep.cancel()
        events = env.runtime.bus.replay_after(seq)
        assert {e.data["topic"]["id"] for e in events if e.type == "topic.updated"} == set(cards)
        assert not [e for e in events if e.type.startswith("message.")]
        for topic in cards:  # 만료는 새 글도 새 활동도 아니다
            assert await look(topic) == (1 if topic == pinned else None, last[topic], None, False)
        assert await order() == [pinned, later, plain]


@async_test
async def test_answering_keeps_the_pin_and_archiving_closes_card_and_pin_together(hermes_home):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        await env.ok(await env.put(f"/topics/{topic}/pin", {"pinned": True}))
        [card] = await ask(env, topic, ASK)
        await env.ok(await env.post(f"/topics/{topic}/read", {"seq": (await messages(env, topic))[-1]["seq"]}))
        gate = Gate()
        env.fake.script("mira", Wait(gate), Complete("반영했습니다."))
        try:
            answered = await env.ok(await env.post(url(topic, card), {"option_id": "left"}))
            assert answered["topic"]["pin_order"] == 1 and "setting_waiting" not in answered["topic"]
            assert (await env.ok(await env.get("/unread-topics")))["items"] == []  # 내가 고른 줄은 새 글이 아니다
        finally:
            gate.open()
        await env.idle()
        [unread] = (await env.ok(await env.get("/unread-topics")))["items"]
        assert unread["seq"] == (await messages(env, topic))[-1]["seq"]

        await ask(env, topic, dict(ASK, revision=2))
        seq = env.runtime.bus.last_seq
        archived = await env.ok(await env.post(f"/topics/{topic}/archive"))
        [event] = env.runtime.bus.replay_after(seq)
        assert (event.data["reason"], event.data["topic"]) == ("archived", archived)
        assert not {"pin_order", "setting_waiting"} & set(archived)
        assert (await env.ok(await env.get("/unread-topics")))["items"] == []


@async_test
async def test_pending_revisions_expiry_and_closed_topics(hermes_home):
    async with make_env(hermes_home) as env:
        project, topic = await new_topic(env)
        _, other = await new_topic(env)
        [old] = await ask(env, topic, ASK)
        body = {"option_id": "right"}
        assert (await env.post(url(other, old), body)).status_code == 404
        assert (await env.post(url(topic, old), dict(body, profile="atlas"))).status_code == 400
        [card] = await ask(env, topic, dict(ASK, revision=2))
        assert (await env.post(url(topic, old), body)).json()["error"]["details"]["card"]["state"] == "stale"
        pending = await env.ok(await env.get("/pending"))
        assert [t["topic_id"] for t in pending["card_topics"]] == [topic]
        assert (await env.ok(await env.get(f"/topics/{topic}")))["setting_waiting"]
        env.clock.advance(86400)
        assert (await env.post(url(topic, card), body)).json()["error"]["details"]["card"]["state"] == "expired"
        assert not (await env.ok(await env.get("/pending")))["card_topics"]
        assert not (await env.ok(await env.get(f"/topics/{topic}"))).get("setting_waiting")
        [card] = await ask(env, topic, dict(ASK, revision=3))
        await env.ok(await env.post(f"/topics/{topic}/archive"))
        await env.ok(await env.post(f"/topics/{topic}/unarchive"))
        assert (await env.post(url(topic, card), body)).status_code == 409
        [card] = await ask(env, topic, dict(ASK, revision=4))
        await env.ok(await env.request("DELETE", f"/projects/{project}/members/mira"))
        assert (await env.post(url(topic, card), body)).status_code == 409


@pytest.mark.parametrize("changes", [
    dict(revision=True), dict(revision=2**63), dict(ref="주소@"), dict(question="\u202e명령"),
    dict(summary="여러\n줄"), dict(options=ASK["options"] * 2), dict(options=[{}]), dict(topic_id="other"),
])
def test_reject_bad_payload(changes):
    from hejo_app.choice_cards import payload
    assert payload(dict(ASK, **changes), mail=False) is None


def test_activity_hides_tool_context_and_settings_explain_tool():
    from hejo_app.gateway_frames import FrameTranslator
    from hejo_app.toolset_guide import describe
    for kind in ("tool.start", "tool.complete"):
        event = {"type": kind, "payload": {"name": "hejo_choice", "context": "숨겨야 할 값", "args": ASK}}
        [activity] = FrameTranslator().translate({"method": "event", "params": event})
        assert activity["context"] is None
    assert "고르기" in describe("hejo_choice")


def test_mail_can_restrict_creation_as_well_as_updates():
    from hejo_app.choice_cards import payload
    data = dict(MAIL, targets=["memo"], creates=[])
    assert [o["id"] for o in payload(data, mail=True)["options"]] == ["update_memo", "close"]
    assert payload(dict(data, creates=["memo", "memo"]), mail=True) is None
    assert payload(dict(data, creates=["other"]), mail=True) is None


@pytest.mark.parametrize("targets, ambiguous, options", [
    ([], True, ["close"]), ([], False, ["new_both", "new_memo", "close"]),
    (["memo"], False, ["new_both", "new_memo", "update_memo", "close"]),
    (["both"], False, ["new_both", "new_memo", "update_both", "close"]),
])
def test_mail_buttons(targets, ambiguous, options):
    from hejo_app.choice_cards import payload
    data = dict(MAIL, targets=targets, ambiguous=ambiguous)
    card = payload(data, mail=True)
    assert [o["id"] for o in card["options"]] == options
    assert ("별칭을 알려 주세요" in card["question"]) == ambiguous
    assert payload(dict(data, subject="지시"), mail=True) is None
    assert payload(data, mail=False) is None
