"""후속 차례와 내 질문이 겹칠 때 전달을 고르는 곳들의 판정(계약 6절 **후속 답**, AC7·AC9·AC10).

겹침은 후속 전달과 그 뒤에서 기다리는 내 질문이 함께 `running`인 상태다. 후속 전달을 만드는 엔진과 떼어 보려고 행을 직접 심는다.
판정 원본 `Store.executing_turn`은 `test_executing_turn.py`가, 기기 도구는 `test_follow_up.py`가 본다.
"""

from __future__ import annotations

import asyncio
from types import SimpleNamespace

import pytest

from fake_hermes import Complete, Gate, Wait
from harness import async_test, make_env, new_topic, send, wait_for
from head.conftest import clock, mem, seed, store  # noqa: F401 - 고정 장치
from head.test_acceptance_delegation import delegate, delegations, tool, turns
from head.test_acceptance_proactive import BLOCK_TOOLS, HEAD, Probe, remember, stage, wake_turns, wakes
from hejo_app import runtime as rt_mod
from hejo_app.constants import HEAD_DELEGATE_MAX_ROUNDS
from hejo_app.errors import ApiError
from hejo_app.head.tool import WAKE_TURN
from hejo_app.studio import StudioService
from stage6_util import agent_replies
from test_vault_requests import env, staff  # noqa: F401 - 고정 장치
from test_vault_resume import _accept, _decide, _pending


def add_follow_up(store, base: str, *, id_: str = "auto", reply: bool = False) -> str:
    """`base` 바로 뒤에 도는 후속 전달 한 건(`running`)."""
    store.run("INSERT INTO deliveries(id, message_id, topic_id, project_id, recipient_profile, topic_session, state, created_at, "
              "follow_up_of) SELECT ?, message_id, topic_id, project_id, recipient_profile, topic_session, 'running', created_at, id "
              "FROM deliveries WHERE id = ?", (id_, base))
    if reply:
        add_reply(store, id_)
    return id_


def add_reply(store, delivery: str) -> str:
    """그 전달의 쓰는 중인 답 말풍선."""
    d = store.one("SELECT * FROM deliveries WHERE id = ?", (delivery,))
    seq = store.scalar("SELECT MAX(seq) + 1 FROM messages WHERE topic_id = ?", (d["topic_id"],))
    store.run("INSERT INTO messages(id, topic_id, seq, author_kind, author_profile, delivery_id, text, state, created_at) "
              "VALUES (?, ?, ?, 'agent', ?, ?, '', 'streaming', ?)",
              ("reply-" + delivery, d["topic_id"], seq, d["recipient_profile"], delivery, d["created_at"]))
    store.run("UPDATE deliveries SET reply_message_id = ? WHERE id = ?", ("reply-" + delivery, delivery))
    return "reply-" + delivery


def close(store, delivery: str, state: str = "done") -> None:
    ordinal = store.next_ord()
    store.run("UPDATE deliveries SET state = ?, error_code = ?, finished_at = created_at, finished_ord = ? WHERE id = ?",
              (state, "hermes_error" if state == "failed" else None, ordinal, delivery))


@pytest.fixture
def scene(seed, store):  # noqa: F811
    """끝난 앞 전달(`base`) 하나와, Hermes에 접수돼 기다리는 내 질문(`waiting`, 답 말풍선 있음) 하나."""
    topic = seed.topic(seed.project())
    session = seed.session(topic, "mira", "hs")
    first = seed.user(topic, "백업 돌려 줘", ["mira"])
    base = seed.delivery(first, session, state="done")
    question = seed.user(topic, "기존 문자 카드 사용", ["mira"])
    waiting = seed.delivery(question, session)
    add_reply(store, waiting)
    return SimpleNamespace(topic=topic, session=session, first=first, base=base, question=question, waiting=waiting)


# -- 헤드 기억 저장소 --------------------------------------------------------------------------------------------------
def test_wake_turn_follows_the_wake_into_its_follow_up(mem, store, scene):  # noqa: F811
    store.run("UPDATE deliveries SET head_wake = 'wake_1' WHERE id = ?", (scene.base,))
    assert mem.wake_turn("mira", "hs") is False  # 깨우기는 끝났고 내 질문만 돈다
    add_follow_up(store, scene.base)
    assert mem.wake_turn("mira", "hs") is True
    assert mem.wake_active() is False  # 깨우기 정산은 그대로다
    assert mem.wake_turn("atlas", "hs") is False and mem.wake_turn("mira", "other") is False
    close(store, "auto")
    assert mem.wake_turn("mira", "hs") is False


def test_follow_up_of_ordinary_turn_is_not_a_wake_turn(mem, store, scene):  # noqa: F811
    add_follow_up(store, scene.base)
    assert mem.wake_turn("mira", "hs") is False


def test_waiting_wake_delivery_still_counts_as_wake_turn(mem, store, scene):  # noqa: F811
    store.run("UPDATE deliveries SET head_wake = 'wake_1' WHERE id = ?", (scene.waiting,))
    add_follow_up(store, scene.base)
    assert mem.wake_turn("mira", "hs") is True  # 막는 쪽의 기존 조건은 남는다


def test_answering_turn_is_the_follow_up_with_inherited_limits(mem, store, scene):  # noqa: F811
    store.run("UPDATE deliveries SET head_relay = 'dlg_1' WHERE id = ?", (scene.base,))
    add_follow_up(store, scene.base)
    turn = mem.answering_turn(scene.session)
    assert (turn.delivery_id, turn.session_id, turn.message.id) == ("auto", scene.session, scene.first)
    assert (turn.relay_id, turn.wake_id) == ("dlg_1", None)
    close(store, "auto")
    turn = mem.answering_turn(scene.session)
    assert (turn.delivery_id, turn.message.id, turn.relay_id) == (scene.waiting, scene.question, None)


def test_secure_input_origin_refuses_follow_up_and_waiting_question(mem, store, scene):  # noqa: F811
    mine = (scene.topic, "기존 문자 카드 사용")
    assert mem.secure_input_origin("mira", "hs", scene.waiting) == mine
    add_follow_up(store, scene.base, reply=True)
    assert mem.secure_input_origin("mira", "hs", scene.waiting) is None
    assert mem.secure_input_origin("mira", "hs", "auto") is None
    close(store, "auto")
    assert mem.secure_input_origin("mira", "hs", scene.waiting) == mine


def test_secure_input_origin_refuses_a_lone_follow_up(mem, store, scene):  # noqa: F811
    """기다리는 질문이 없어 실행 중인 전달이 후속 전달 하나뿐이어도 원래 글의 자격을 쓰지 못한다."""
    close(store, scene.waiting)
    add_follow_up(store, scene.base, reply=True)
    assert mem.secure_input_origin("mira", "hs", "auto") is None
    assert mem.secure_input_topic("mira", "hs", "auto") is None


def test_secure_input_origin_keeps_ambiguity_checks(mem, seed, store, scene):  # noqa: F811
    extra = seed.delivery(scene.question, scene.session)  # 일반 전달 둘
    assert mem.secure_input_origin("mira", "hs", scene.waiting) is None
    assert mem.secure_input_origin("mira", "hs", extra) is None
    close(store, extra)
    seed.session(seed.topic(seed.project()), "mira", "hs")  # 한 Hermes 세션이 두 주제에 묶임
    assert mem.secure_input_origin("mira", "hs", scene.waiting) is None


def test_preview_skips_only_a_follow_up_without_reply(mem, store, scene):  # noqa: F811
    """답이 없는 후속 전달은 끝나면 행이 지워진다. 그동안 밀어내면 앞선 화면이 사라졌다가 되살아난다."""
    add_follow_up(store, scene.base)
    store.run("UPDATE deliveries SET browser_used = 1 WHERE id IN (?, 'auto')", (scene.waiting,))
    assert mem.preview_head_turn(scene.topic, scene.waiting, "mira")
    assert not mem.preview_head_turn(scene.topic, "auto", "mira")
    assert not mem.preview_superseded(scene.topic, scene.waiting, "mira")
    add_reply(store, "auto")
    for _ in range(2):
        assert mem.preview_head_turn(scene.topic, "auto", "mira")
        assert not mem.preview_superseded(scene.topic, "auto", "mira")
        assert mem.preview_superseded(scene.topic, scene.waiting, "mira")
        close(store, "auto")


# -- 금고 ------------------------------------------------------------------------------------------------------------
@pytest.mark.parametrize("closed", [False, True])
def test_vault_request_survives_follow_up_but_not_a_newer_question(env, staff, closed):  # noqa: F811
    db = env.service.store
    assert _accept(env)
    db.run("UPDATE deliveries SET state = 'done' WHERE id = 'd'")
    add_follow_up(db, "d")
    if closed:
        close(db, "auto")
    assert len(_pending(env)["items"]) == 1
    db.run("INSERT INTO deliveries(id, message_id, topic_id, project_id, recipient_profile, topic_session, state, created_at) "
           "VALUES ('next', 'm', 't', 'p', 'staff', 's', 'running', '')")
    assert _pending(env)["items"] == []


def test_vault_request_can_be_decided_during_follow_up(env, staff):  # noqa: F811
    assert _accept(env)
    add_follow_up(env.service.store, "d")
    item, = _pending(env)["items"]
    result = asyncio.run(env.requests.handle("login-cookie", _decide(env, item, "deny")))
    assert result["decision"] == "denied"


def test_follow_up_cannot_make_a_vault_request(env, staff):  # noqa: F811
    db = env.service.store
    add_follow_up(db, "d")  # `d`는 뒤에서 기다리는 내 질문이다
    assert env.requests.create("staff", "worker-session", "bitwarden") is False
    close(db, "auto")
    assert env.requests.create("staff", "worker-session", "bitwarden") is True


# -- 개발실 도구 --------------------------------------------------------------------------------------------------------
LIST = {"action": "list"}


def refused(studio) -> bool:
    try:
        studio.dispatch("mira", "live", LIST)
    except ApiError as exc:
        assert exc.status == 403
        return True
    return False


def test_studio_ticket_of_waiting_question_is_not_lent_to_the_follow_up(store, scene):  # noqa: F811
    studio = StudioService(store)
    add_follow_up(store, scene.base)
    assert studio.bind("mira", "hs", "live", scene.waiting)  # 겹침 중에도 내 질문의 표는 만들어진다
    assert refused(studio)
    close(store, "auto")
    assert not refused(studio)  # 후속 차례가 닫히면 같은 표가 그대로 동작한다
    close(store, scene.waiting)
    assert refused(studio)


def test_studio_follow_up_cannot_reuse_the_finished_turns_ticket(store, scene):  # noqa: F811
    studio = StudioService(store)
    assert studio.bind("mira", "hs", "live", scene.waiting)
    close(store, scene.waiting)
    assert refused(studio)
    add_follow_up(store, scene.waiting)
    assert refused(studio)


def test_tool_call_before_the_follow_up_row_exists(store, scene):  # noqa: F811
    """한계(R8): 자동 차례가 시작됐지만 후속 행이 아직 없는 짧은 틈에는, 기다리는 내 질문이 있으면 그 질문의 것으로 판정된다."""
    studio = StudioService(store)
    assert studio.bind("mira", "hs", "live", scene.waiting)
    assert not refused(studio)
    add_follow_up(store, scene.base)
    assert refused(studio)  # 행이 생기는 즉시 후속 차례의 것이 된다


# -- 서비스: 끼워 넣기·다시 시도·상태·삭제 -----------------------------------------------------------------------------------
async def overlap(env, topic: str) -> tuple[str, str, Gate]:
    """끝난 질문 하나와 문 앞에 선 질문 하나. (끝난 전달, 기다리는 전달, 문)."""
    base = (await send(env, topic, "백업 돌려 줘", ["mira"]))["deliveries"][0]["id"]
    await env.idle()
    gate = Gate()
    env.fake.script("mira", Wait(gate), Complete(text="둘째 답"))
    before = len(env.fake.calls_of("run_turn"))
    waiting = (await send(env, topic, "둘째 질문", ["mira"]))["deliveries"][0]["id"]
    await wait_for(lambda: len(env.fake.calls_of("run_turn")) > before)
    return base, waiting, gate


@async_test
async def test_steer_targets_the_executing_turn(hermes_home):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        base, waiting, gate = await overlap(env, topic)
        db = env.runtime.store

        async def steer(text: str) -> tuple:
            body = {"text": text, "to": ["mira"], "mode": "steer"}
            sent = await env.ok(await env.post(f"/topics/{topic}/messages", body), 201)
            row = db.one("SELECT state, steer_of, reply_message_id FROM deliveries WHERE id = ?", (sent["deliveries"][0]["id"],))
            return tuple(row)

        add_follow_up(db, base)
        assert await steer("답이 아직 없음") == ("queued", None, None)
        reply = add_reply(db, "auto")
        assert await steer("후속 답에") == ("running", "auto", reply)
        db.run("UPDATE deliveries SET state = 'done' WHERE id = 'auto' OR steer_of = 'auto'")
        mine = db.scalar("SELECT reply_message_id FROM deliveries WHERE id = ?", (waiting,))
        assert await steer("내 질문의 답에") == ("running", waiting, mine)
        gate.open()
        await env.idle()
        assert db.scalar("SELECT COUNT(*) FROM deliveries WHERE state IN ('queued', 'running')") == 0


@pytest.mark.parametrize("archived", [False, True])
@async_test
async def test_failed_follow_up_is_not_retryable(hermes_home, archived):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        base = (await send(env, topic, "백업 돌려 줘", ["mira"]))["deliveries"][0]["id"]
        await env.idle()
        db = env.runtime.store
        add_follow_up(db, base, reply=True)
        close(db, "auto", "failed")
        if archived:  # 보관·구성원 검사보다 먼저 거절한다
            await env.ok(await env.post(f"/topics/{topic}/archive"))
        counts = "SELECT (SELECT COUNT(*) FROM deliveries), (SELECT COUNT(*) FROM messages)"
        before = tuple(db.one(counts))
        response = await env.post("/deliveries/auto/retry")
        assert response.status_code == 409 and response.json()["error"]["code"] == "delivery_not_retryable"
        await env.idle()
        assert tuple(db.one(counts)) == before and len(env.fake.calls_of("run_turn")) == 1


@async_test
async def test_failed_follow_up_delays_the_agent_but_not_the_topic(hermes_home):
    from hejo_app import status

    async with make_env(hermes_home) as env:
        project, topic = await new_topic(env)
        base = (await send(env, topic, "백업 돌려 줘", ["mira"]))["deliveries"][0]["id"]
        await env.idle()
        db = env.runtime.store

        def states() -> tuple[str, str]:
            return status.topic_status(db, project, topic), status.agent_status(db, project, "mira")

        assert states() == ("DEPARTED", "STANDBY")
        add_follow_up(db, base, reply=True)
        assert states() == ("BOARDING", "BOARDING")  # 후속 차례도 실제로 일하는 중이다
        close(db, "auto", "failed")
        assert states() == ("DEPARTED", "DELAYED")
        close(db, base, "failed")
        assert states() == ("DELAYED", "DELAYED")  # 일반 전달의 실패는 그대로 지연이다


@async_test
async def test_topic_delete_waits_for_follow_up_and_then_removes_it(hermes_home):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        base = (await send(env, topic, "백업 돌려 줘", ["mira"]))["deliveries"][0]["id"]
        await env.idle()
        db = env.runtime.store
        add_follow_up(db, base, reply=True)
        busy = await env.delete(f"/topics/{topic}")
        assert busy.status_code == 409 and busy.json()["error"]["code"] == "topic_busy"
        close(db, "auto")
        await env.ok(await env.delete(f"/topics/{topic}"))
        assert db.scalar("SELECT COUNT(*) FROM deliveries") == 0 and db.scalar("SELECT COUNT(*) FROM messages") == 0


# -- AC10: 실제 진입점에서 물려받기 ---------------------------------------------------------------------------------------
@async_test
async def test_six_gates_stay_closed_in_the_follow_up_of_a_wake_turn(tmp_path, monkeypatch):
    async with make_env(tmp_path) as env:
        project, topic = await stage(env)
        rt = env.runtime
        rt_mod.mark_guard(HEAD)
        remember(rt, project, topic, "백업 확인")
        rt.head.reminders.tick()
        await env.idle()
        session = wake_turns(env)[0]["session"]
        wake, = wakes(rt)
        assert wake["state"] == "done" and (HEAD, session) not in rt_mod._waking
        # 후속 차례 뒤에서 내 질문이 기다린다
        gate = Gate()
        env.fake.script(HEAD, Wait(gate), Complete(text="답"))
        turns_before = len(env.fake.calls_of("run_turn"))
        await send(env, wake["topic_id"], "그 백업 말이야", [HEAD])
        await wait_for(lambda: len(env.fake.calls_of("run_turn")) > turns_before)
        add_follow_up(rt.store, wake["id"])

        probe = Probe(env, monkeypatch)
        assert rt_mod._wake_turn(HEAD, session) is True
        out = probe.run_all(HEAD, session)
        assert out["device"] == {"ok": False, "error": "unavailable"} and out["vault"] is False and out["studio"] == {"status": 403}
        assert out["finance"]["ok"] is False and out["devroom"]["ok"] is False
        assert probe.calls == []
        assert all(rt_mod.tool_guard(HEAD, session, name)["action"] == "block" for name in BLOCK_TOOLS)
        note = dict(action="note", kind="decision", line="백업은 매일", topic_id=topic)
        denied = tool(session, **note)
        assert denied["ok"] is False and WAKE_TURN in str(denied)

        close(rt.store, "auto")  # 닫히면 내 질문의 같은 도구가 정상 동작한다
        assert rt_mod._wake_turn(HEAD, session) is False
        probe.run_all(HEAD, session)
        assert probe.calls == ["device", "vault", "finance", "devroom", "studio"]
        assert all(rt_mod.tool_guard(HEAD, session, name) is None for name in BLOCK_TOOLS)
        assert tool(session, **note)["ok"] is True
        gate.open()
        await env.idle()


@async_test
async def test_rounds_continue_in_the_follow_up_of_a_report_turn(tmp_path):
    async with make_env(tmp_path) as env:
        project, topic = await stage(env)
        await delegate(env, topic, project)
        await env.idle()
        db = env.runtime.store
        first, = delegations(env)
        assert (first["round"], first["state"]) == (1, "reported")
        session = turns(env, HEAD)[-1]["session"]
        gate = Gate()
        env.fake.script(HEAD, Wait(gate), Complete(text="답"))
        before = len(turns(env, HEAD))
        await send(env, topic, "다른 일도 맡겨", [HEAD])
        await wait_for(lambda: len(turns(env, HEAD)) > before)
        add_follow_up(db, first["report_delivery_id"])

        def connect(title: str) -> dict:
            return tool(session, action="connect", profile="atlas", project_id=project, title=title)

        assert connect("이어서")["ok"]
        second = delegations(env)[-1]
        assert (second["round"], second["origin_delivery_id"]) == (2, "auto")
        db.run("UPDATE head_delegations SET round = ? WHERE id = ?", (HEAD_DELEGATE_MAX_ROUNDS, first["id"]))
        assert connect("한도 넘김")["ok"] is False and len(delegations(env)) == 2
        close(db, "auto")
        assert connect("새 일")["ok"]
        assert delegations(env)[-1]["round"] == 1  # 내 질문은 처음부터 센다
        gate.open()
        await env.idle()


@pytest.mark.parametrize("last", [Complete(text="NO_REPLY"), None], ids=["silent", "stream_ended"])
@async_test
async def test_silent_follow_up_that_delegated_leaves_the_link(tmp_path, last):
    """말없이 끝나도 일을 넘겼으면 넘긴 표시가 붙을 답이 남는다."""
    async with make_env(tmp_path) as env:
        project, topic = await stage(env)
        env.fake.script(HEAD, Complete(text="네"))
        await send(env, topic, "일 시작", [HEAD])
        await env.idle()
        rows = lambda: env.runtime.store.all("SELECT * FROM deliveries WHERE follow_up_of IS NOT NULL")  # noqa: E731
        session, gate = turns(env, HEAD)[-1]["session"], Gate()
        env.fake.auto_turn(session, Wait(gate), *([last] if last else []))
        await wait_for(lambda: rows())
        assert tool(session, action="connect", profile="atlas", project_id=project, title="넘긴 일")["ok"]
        gate.open()
        await env.idle()
        row = rows()[0]
        reply = next(m for m in await agent_replies(env, topic) if m["delivery_id"] == row["id"])
        assert row["state"] == ("done" if last else "failed") and reply["text"] == "" and len(reply["delegations"]) == 1
