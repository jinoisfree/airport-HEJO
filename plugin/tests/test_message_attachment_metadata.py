"""공개 API와 SSE에서 사용자 메시지의 첨부 순서, 보관 범위, 멱등 재생을 검증한다."""

import json

from harness import async_test, make_env, messages, new_topic
from hejo_app.attachments import sweep
from seed import Seeder


@async_test
async def test_sent_metadata_in_created_event_list_and_replay_after_cleanup(hermes_home):
    async with make_env(hermes_home) as env:
        _, tid = await new_topic(env, lead="mira")
        seed = Seeder(env.runtime)
        seed.attachment("att_a", tid, "note.txt", "text/plain", b"abc")
        seed.attachment("att_b", tid, "screen.png", "image/png")
        path = f"/topics/{tid}/messages"
        body = {"text": "확인해 줘", "attachments": ["att_b", "att_a"], "client_message_id": "cmid_order"}
        expected = [
            {"id": "att_b", "name": "screen.png", "mime": "image/png", "size": 8, "kind": "image"},
            {"id": "att_a", "name": "note.txt", "mime": "text/plain", "size": 3, "kind": "file"},
        ]
        async with env.stream() as stream:
            sent = await env.ok(await env.post(path, body), 201)
            await env.idle()
            assert sent["message"]["attachments"] == expected
            created = (await stream.events(1))[0]
            assert created.event == "message.created"
            assert created.data["message"] == sent["message"]
        user, reply = await messages(env, tid)
        assert user["attachments"] == expected
        assert "attachments" not in reply

        store = env.runtime.store
        for aid in ("att_b", "att_a"):
            store.run("UPDATE attachments SET created_at = '2000-01-01T00:00:00Z' WHERE id = ?", (aid,))
            assert sweep(store) == 1
            current = (await messages(env, tid))[0]
            if aid == "att_b":
                assert current["attachments"] == expected[1:]
            else:
                assert "attachments" not in current
        assert await env.ok(await env.post(path, body), 201) == sent


@async_test
async def test_list_excludes_attachment_from_another_topic(hermes_home):
    async with make_env(hermes_home) as env:
        _, tid = await new_topic(env, lead="mira")
        _, other = await new_topic(env, name="다른 프로젝트")
        Seeder(env.runtime).attachment("att_other", other, "other.txt", "text/plain", b"abc")
        sent = await env.ok(await env.post(f"/topics/{tid}/messages", {"text": "본문"}), 201)
        await env.idle()
        assert "attachments" not in sent["message"]
        env.runtime.store.run("UPDATE messages SET attachment_ids = ? WHERE id = ?",
                              (json.dumps(["att_other"]), sent["message"]["id"]))
        assert "attachments" not in (await messages(env, tid))[0]
