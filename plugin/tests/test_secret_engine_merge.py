"""시크릿 대화(계약 6절)가 세션 바꾸기·재시작 뒤 이어 듣기·끼워 넣기·헤드의 연결과 보고를 만나는 자리. 엔진을 실제로 거친다.

한 길만 보는 시험은 따로 있다: 보내는 길은 `test_secret_delivery.py`, 장부 정리는 `test_secret_sessions.py`, 대기열로 가는 끼워 넣기는
`test_secret_topic.py`, 헤드 도구와 보고 글은 `head/test_secret_reads.py`. 시험의 설명 끝 `[판정]`은 그것을 빼면 그 시험이 실패하는 자리다.
"""

from __future__ import annotations

import json
import threading
from typing import Any

import pytest

from fake_gateway import Complete as WireComplete, Delta as WireDelta, Hold
from fake_hermes import Complete, Delta, FakeHermes, Gate, Wait
from harness import async_test, make_env, messages, new_topic, wait_for
from head.test_acceptance_delegation import HEAD, ask_head, delegations, reports, stage, tool, turns as turns_of
from head.test_secret_reads import hide
from hejo_app import secret
from hejo_app.head.connect import NO_TOPIC
from hejo_app.runner import HermesUnavailable
from hejo_app.secret_sessions import SecretSessions
from stage6_util import delivery_state, ok_message, wait_running
from test_delivery_restart import server  # noqa: F401 - 고정 장치다
from test_secret_delivery import OUTSIDE_MEMORY, failure, ledger, say, secret_env, session_of, turns
from test_secret_topic import MARK, begin, head_room


# -- 세션 바꾸기 ---------------------------------------------------------------------------------------------------------
class Lead:
    """엔진이 전달마다 묻는 개발실(`LeadReads`) 대역. `lost`가 있으면 다음 전달이 Hermes 세션을 바꾼다."""

    def __init__(self) -> None:
        self.lost = 0

    def handed(self, db: Any, topic_id: str, profile: str) -> bool:
        return self.lost > 0

    def withdrawn(self, topic_id: str, profile: str) -> int:
        return self.lost

    def renewed(self, topic_id: str, profile: str, lost: int, merged: bool = False) -> None:
        self.lost = 0

    def guide(self) -> str:
        return "개발팀장 안내"


async def erased(env) -> list[str]:
    """장부를 한 번 점검하고, 지금까지 Hermes에 지우라고 한 세션을 온 순서로 준다."""
    await SecretSessions(env.runtime.store, env.fake).tick()
    return [sid for call in env.fake.calls_of("delete_sessions") for sid in call["session_ids"]]


@async_test
async def test_a_replaced_secret_session_is_limited_too_and_the_old_one_is_erased(hermes_home):
    """[`_execute`가 새로 열 때도 `toolsets`를 넘기고 `remember`로 적는 것]"""
    async with secret_env(hermes_home) as env:
        project, plain = await new_topic(env, lead="mira")
        topic = (await begin(env, project, f"{MARK} 하나"))["topic"]["id"]
        await say(env, plain)
        old, lead = session_of(env, topic), Lead()
        env.runtime.engine.lead = lead
        env.fake.calls.clear()

        lead.lost = 1
        await say(env, topic, "둘")
        new = session_of(env, topic)
        row = env.runtime.store.scalar("SELECT id FROM topic_sessions WHERE topic_id = ?", (topic,))
        [opened] = env.fake.calls_of("open_session")
        assert (opened["stored"], opened["idempotency_key"], opened["toolsets"]) == (new, f"{row}:1", ["clarify"]) and new != old
        assert ledger(env) == [("mira", old), ("mira", new)]
        [turn] = turns(env, topic)
        assert turn["text"] == "둘" and MARK not in turn["context_block"] and turn["context_block"].startswith(secret.guide(head=False))
        assert await erased(env) == [old]

        await say(env, topic, "셋")                          # 바꾼 세션을 이어 쓴다
        assert session_of(env, topic) == new and len(env.fake.calls_of("open_session")) == 1
        await env.ok(await env.delete(f"/topics/{topic}"))
        assert await erased(env) == [old, new]

        lead.lost = 1                                        # 일반 주제는 바꿔도 일반 세션이고 장부에 없다
        await say(env, plain, "넷")
        assert "toolsets" not in env.fake.calls_of("open_session")[-1] and len(env.fake.calls_of("open_session")) == 2
        assert {sid for _, sid in ledger(env)} == {old, new}


@async_test
async def test_a_secret_session_that_cannot_be_replaced_yet_is_still_erased(hermes_home):
    """바꾸다 새 세션을 열지 못해도 옛 세션은 주인이 없어 지워지고, 다음 글이 제한된 새 세션을 연다. 할 수 없는 설정이면 바꾸기도 전에
    멈춘다."""
    async with secret_env(hermes_home) as env:
        project, _ = await new_topic(env, lead="mira")
        topic = (await begin(env, project))["topic"]["id"]
        old, lead = session_of(env, topic), Lead()
        env.runtime.engine.lead = lead

        lead.lost, env.fake.profile_config["mira"] = 1, OUTSIDE_MEMORY
        refused = await say(env, topic, "둘")
        assert failure(env, refused) == ("failed", "hermes_error", secret.refusal(OUTSIDE_MEMORY))
        assert session_of(env, topic) == old and lead.lost == 1 and await erased(env) == []

        env.fake.profile_config["mira"], env.fake.open_error = {}, HermesUnavailable("연결 불가")
        assert delivery_state(env, await say(env, topic, "셋")) == "failed"
        assert session_of(env, topic) is None and await erased(env) == [old]

        env.fake.open_error = None
        assert delivery_state(env, await say(env, topic, "넷")) == "done"
        assert [c["toolsets"] for c in env.fake.calls_of("open_session")] == [["clarify"], ["clarify"]]
        assert ledger(env)[-1] == ("mira", session_of(env, topic)) and await erased(env) == [old]


# -- 재시작 뒤 이어 듣기 ---------------------------------------------------------------------------------------------------
@pytest.mark.parametrize("allowed", [True, False], ids=["allowed", "refused"])
@async_test
async def test_a_message_cut_while_its_session_was_opening_is_checked_again(hermes_home, allowed):
    """세션 id가 적히기 전에 꺼졌으면 이어 들을 세션이 없다. 확인을 처음부터 다시 하고 제한된 세션만 연다.
    [`_execute`의 시크릿 확인이 이어 듣기에서도 도는 것]"""
    fake = FakeHermes.with_team()
    opening, release, opened, original = threading.Event(), threading.Event(), threading.Event(), fake.open_session

    def slow_open(*args: Any, **kwargs: Any) -> Any:
        opening.set()
        release.wait(5)
        try:
            return original(*args, **kwargs)
        finally:
            opened.set()

    fake.open_session = slow_open
    async with secret_env(hermes_home, fake) as env:
        project, _ = await new_topic(env, lead="mira")
        started = await env.ok(await env.post(f"/projects/{project}/topics/start", {"text": "하나", "secret": True}), 201)
        topic, first = started["topic"]["id"], started["deliveries"][0]["id"]
        await wait_for(opening.is_set)
        await env.runtime.engine.shutdown()
        release.set()
        await wait_for(opened.is_set)
        assert (delivery_state(env, first), session_of(env, topic), ledger(env)) == ("running", None, [])
    [cut] = fake.calls_of("open_session")
    fake.open_session, fake.profile_config["mira"] = original, {} if allowed else OUTSIDE_MEMORY
    fake.calls.clear()
    async with secret_env(hermes_home, fake) as env:
        await env.idle()
        again = fake.calls_of("open_session")
        assert len(fake.calls_of("secret_toolsets")) == 1
        if allowed:
            assert [(c["idempotency_key"], c["toolsets"]) for c in again] == [(cut["idempotency_key"], cut["toolsets"])]
            assert ledger(env) == [("mira", session_of(env, topic))] and [c["text"] for c in turns(env, topic)] == ["하나"]
        else:
            assert again == fake.calls_of("run_turn") == ledger(env) == []
            assert failure(env, first) == ("failed", "hermes_error", secret.refusal(OUTSIDE_MEMORY))


@async_test
async def test_a_secret_answer_whose_session_is_gone_does_not_open_another(server):  # noqa: F811
    """이어 들을 세션이 Hermes에서 없어졌다. 실제 어댑터는 그 전달을 실패로 닫고 세션을 새로 열지 않는다. 다음 글도 그렇다."""
    gate = threading.Event()
    server.gateway.script("mira", WireDelta("앞"), Hold(gate), WireComplete(text="답"))
    async with server.run() as env:
        project, _ = await new_topic(env, lead="mira")
        started = await env.ok(await env.post(f"/projects/{project}/topics/start", {"text": "하나", "secret": True}), 201)
        topic, first = started["topic"]["id"], started["deliveries"][0]["id"]
        await server.started()
    gate.set()
    await wait_for(lambda: not any(s.pumping for s in server.gateway.sessions.values()), timeout=10)
    server.gateway.sessions.clear()
    async with server.run() as env:
        await env.idle()
        assert failure(env, first) == ("failed", "hermes_error", "이 주제의 Hermes 대화가 없어졌습니다. 새 주제를 열어 주세요.")
        assert delivery_state(env, await say(env, topic, "둘")) == "failed"
    [created] = server.gateway.calls_of("session.create")
    assert (created["source"], created["toolsets"]) == ("tool", ["clarify"])


# -- 끼워 넣기 -----------------------------------------------------------------------------------------------------------
@async_test
async def test_a_steer_stays_a_message_of_its_own_across_a_restart(hermes_home):
    """끼워 넣기로 보낸 글은 처음부터 줄 선 글이다. 앞 답과의 연결(`steer_of`)이 없어 재시작이 되돌릴 것도, 합쳐진 답으로 볼 것도 없다.
    이어 들은 답은 제목 표식이 있어도 주제 이름을 바꾸지 않고 기억 정리를 부르지 않는다.
    [`_insert_user_message`의 `is_secret`. `_on_completed`의 `is_secret`]"""
    fake, gate = FakeHermes.with_team(), Gate()

    def waiting(env, delivery):
        return tuple(env.runtime.store.one("SELECT state, steer_of, reply_message_id, started_at FROM deliveries WHERE id = ?", (delivery,)))

    async with secret_env(hermes_home, fake) as env:
        room = await head_room(env)
        fake.script("mira", Delta(f"[[주제: {MARK}]]\n앞 "), Wait(gate), Delta("뒤"), Complete())
        started = await env.ok(await env.post(f"/projects/{room}/topics/start", {"text": "하나", "secret": True}), 201)
        topic, first = started["topic"]["id"], started["deliveries"][0]["id"]
        await wait_running(env, first)
        await wait_for(lambda: env.runtime.store.scalar("SELECT reply_message_id FROM deliveries WHERE id = ?", (first,)) is not None)
        [second] = (await ok_message(env, topic, text="둘", mode="steer"))["deliveries"]
        assert waiting(env, second["id"]) == ("queued", None, None, None)
    async with secret_env(hermes_home, fake) as env:
        assert waiting(env, second["id"]) == ("queued", None, None, None)
        fake.script("mira", Complete(text="둘째 답"))
        gate.open()
        await env.idle()
        assert [delivery_state(env, d) for d in (first, second["id"])] == ["done", "done"]
        assert fake.calls_of("steer") == [] and [c["text"] for c in fake.calls_of("run_turn")] == ["하나", "둘"]
        replies = [m["text"] for m in await messages(env, topic) if m["author_kind"] == "agent"]
        assert len(replies) == 2 and replies[0].endswith("앞 뒤") and replies[1] == "둘째 답"
        assert (await env.ok(await env.get(f"/topics/{topic}")))["title"] == secret.TITLE
        assert env.runtime.store.all("SELECT * FROM head_jobs") == []


# -- 헤드의 연결과 보고 ----------------------------------------------------------------------------------------------------
@async_test
async def test_the_head_cannot_hand_work_into_a_secret_topic(hermes_home):
    """그 주제의 id를 알아도 브리핑과 글이 가지 않는다. [`Connector._target`이 묻는 `topic()`의 `t.secret = 0`]"""
    async with make_env(hermes_home) as env:
        project, room = await stage(env)
        topic = (await begin(env, project, f"{MARK} 물음", to=["atlas"]))["topic"]["id"]
        before = len(turns_of(env, "atlas"))
        _, session, gate = await ask_head(env, room, "atlas에게 맡겨 줘")
        assert tool(session, action="connect", profile="atlas", topic_id=topic, note="메모") == {"ok": False, "error": NO_TOPIC}
        gate.open()
        await env.idle()
        assert len(turns_of(env, "atlas")) == before == 1 and delegations(env) == []
        assert MARK not in json.dumps(turns_of(env, HEAD), ensure_ascii=False)


@pytest.mark.parametrize("how", ["secret", "no_row"])
@async_test
async def test_a_report_waiting_for_the_head_does_not_carry_a_hidden_answer(hermes_home, how):
    """맡긴 일이 끝나 보고가 헤드의 차례를 기다리는 동안 그 주제가 감춰졌다. 보고 차례와 그 다시 시도는 글 없이 실패로 닫힌다.
    [`reply_of`의 `_open_topic`]"""
    async with make_env(hermes_home) as env:
        project, room = await stage(env)
        env.fake.script("atlas", Complete(text=f"{MARK} 답"))
        _, session, gate = await ask_head(env, room, "atlas에게 맡겨 줘")
        linked = tool(session, action="connect", profile="atlas", project_id=project, title=f"{MARK} 제목")
        await wait_for(lambda: reports(env))
        asked = len(turns_of(env, HEAD))
        hide(env.runtime.store, linked["rows"][0]["topic_id"], how)
        gate.open()
        await env.idle()
        [report] = reports(env)
        assert failure(env, report["id"]) == ("failed", "hermes_error", "보고 글을 만들 수 없습니다.")
        await env.ok(await env.post(f"/deliveries/{report['id']}/retry"), 201)
        await env.idle()
        assert [r["state"] for r in reports(env)] == ["failed", "failed"]
        assert len(turns_of(env, HEAD)) == asked and MARK not in json.dumps(turns_of(env, HEAD), ensure_ascii=False)
