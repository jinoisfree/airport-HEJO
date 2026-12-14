"""HTTP 금융 주제의 담당·선택·완료 경계와 진행 중 분석 무효화."""

import asyncio

import pytest

from harness import async_test, make_env
from test_finance_ai_flow import Model, call, prepare
from test_finance_chat_integration import ASK, invalid
from test_finance_integration import command, select


@async_test
async def test_owner_selection_completion_and_legacy_revision(hermes_home):
    async with make_env(hermes_home) as env:
        assert await command(env, "chat_topics", revision="0") == []
        await invalid(env, action="chat_new", revision="0")
        await command(env, "chat_assign", revision="0", profile="nova")
        first, = await command(env, "chat_topics", revision="1")
        topic = first["topic_id"]
        await command(env, **dict(ASK, topic_id=topic))
        messages = select(await command(env, "chat_state"), "chat_message")
        await command(env, "chat_complete", revision="1", topic_id=topic)
        await invalid(env, **dict(ASK, revision="2", request_id="late"))
        await invalid(env, **dict(ASK, action="chat_entry_preview", topic_id=topic,
                                  revision="2", text="커피 4500원 추가"))
        await command(env, "chat_new", revision="2")
        second, completed = await command(env, "chat_topics", revision="3")
        assert first["selected"] == second["selected"] == "true"
        assert completed["completed"] == "true" and completed["selected"] == "false"
        assert completed["title"] == ASK["text"] and completed["preview"]
        assert not select(await command(env, "chat_state"), "chat_message")
        await invalid(env, **ASK)
        for action in ("chat_ask", "chat_preview"):
            await invalid(env, **dict(ASK, action=action, revision="3", topic_id=topic))
        await invalid(env, action="chat_stop", request_id="demo", revision="3", topic_id=topic)
        await invalid(env, action="chat_reopen", revision="3", topic_id=topic)
        await command(env, "chat_select", revision="3", topic_id=topic)
        await command(env, "chat_assign", revision="4", profile="mira")
        other, = await command(env, "chat_topics", revision="5")
        assert other["topic_id"] not in {topic, second["topic_id"]}
        assert not other["preview"]
        await invalid(env, action="chat_select", revision="5", topic_id=topic)
        await command(env, "chat_assign", revision="5", profile="nova")

    async with make_env(hermes_home) as env:
        current = await command(env, "chat_topics", revision="6")
        assert current == [dict(second, selected="false"), dict(completed, selected="true")]
        assert select(await command(env, "chat_state"), "chat_message") == messages
        await command(env, "chat_reopen", revision="6", topic_id=topic)
        await command(env, **dict(ASK, revision="7"))
        assert select(await command(env, "chat_state"), "chat_message") == messages
        del env.fake.profiles["nova"]
        await invalid(env, action="chat_topics", revision="7")
        await invalid(env, action="chat_select", topic_id=topic, revision="7")


@pytest.mark.parametrize("stage", ["connected", "after"])
@async_test
async def test_switch_back_cannot_reuse_consent_or_save_late_answer(hermes_home, stage):
    async with make_env(hermes_home) as env:
        model = Model()
        body = await prepare(env, model)
        first, = await command(env, "chat_topics", revision="1")
        with pytest.raises(ValueError):
            await call(env, model, **dict(body, topic_id="wrong"))
        model.pause = stage
        pending = asyncio.create_task(call(env, model, **dict(body, topic_id=first["topic_id"])))
        try:
            await asyncio.wait_for(model.started.wait(), 5)
            await command(env, "chat_new", revision="1")
            await command(env, "chat_select", revision="2", topic_id=first["topic_id"])
        finally:
            model.resume.set()
        with pytest.raises(ValueError):
            await pending
        with pytest.raises(ValueError):
            await call(env, model, **dict(body, revision="3"))
        assert len(model.sent) == int(stage == "after")
        assert not select(await command(env, "chat_state"), "chat_message")
