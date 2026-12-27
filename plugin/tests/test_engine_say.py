"""정해진 글(`Engine.say`, 계약 6절 **먼저 말 걸기**): AI를 부르지 않고 직원의 답 하나로 남고, 후속 답의 기준이 되지 않는다."""

from __future__ import annotations

from fake_hermes import Complete
from harness import async_test, make_env, messages, new_topic, send
from hejo_app.ids import new_id


def note(env, topic: str, text: str) -> str:
    """마지막 전달과 같은 세션에 정해진 글의 전달을 만들고 남긴다."""
    store = env.runtime.store
    last = store.one("SELECT * FROM deliveries WHERE topic_id = ? ORDER BY seq DESC LIMIT 1", (topic,))
    delivery = new_id("delivery")
    store.run("INSERT INTO deliveries(id, message_id, topic_id, project_id, recipient_profile, topic_session, state, created_at, head_wake) "
              "VALUES (?, ?, ?, ?, ?, ?, 'queued', ?, ?)",
              (delivery, last["message_id"], topic, last["project_id"], last["recipient_profile"], last["topic_session"],
               store.now_ts(), new_id("note")))
    env.runtime.engine.say(delivery, text)
    return delivery


@async_test
async def test_note_is_one_finished_reply_without_a_turn(hermes_home):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        await send(env, topic, "안녕", ["mira"])
        await env.idle()
        seen = []
        env.runtime.engine.bus.emit = lambda name, data, *a, _emit=env.runtime.engine.bus.emit, **k: (seen.append(name), _emit(name, data, *a, **k))[1]
        delivery = note(env, topic, "백업이 멈췄어요.")
        assert [n for n in seen if n.startswith("message.")] == ["message.created", "message.completed"]
        last = (await messages(env, topic))[-1]
        assert (last["text"], last["state"], last["delivery_id"], last["author_profile"]) == ("백업이 멈췄어요.", "completed", delivery, "mira")
        assert env.runtime.store.scalar("SELECT state FROM deliveries WHERE id = ?", (delivery,)) == "done"
        assert len(env.fake.calls_of("run_turn")) == 1 and env.runtime.engine._tasks == set()


@async_test
async def test_note_is_never_what_a_follow_up_answers(hermes_home):
    """정해진 글 뒤에 온 후속 답은 그 앞의 질문에 이어지고, 정해진 글보다 먼저 끝난 놓친 답도 채운다."""
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        asked = await send(env, topic, "빌드해 줘", ["mira"])
        await env.idle()
        env.clock.advance(60)
        ended = env.clock.now().timestamp()
        env.clock.advance(60)
        note(env, topic, "백업이 멈췄어요.")
        env.runtime.engine._start_ord = env.runtime.engine._last_ord()  # 여기까지가 지난 실행이다
        session = env.fake.calls_of("run_turn")[0]["session"]
        env.fake.auto_turn(session, Complete("빌드 끝"), at=ended)
        await env.idle()
        last = (await messages(env, topic))[-1]
        row = env.runtime.store.one("SELECT follow_up_of, message_id FROM deliveries WHERE id = ?", (last["delivery_id"],))
        assert last["text"] == "빌드 끝" and (row["follow_up_of"], row["message_id"]) == (asked["deliveries"][0]["id"], asked["message"]["id"])
