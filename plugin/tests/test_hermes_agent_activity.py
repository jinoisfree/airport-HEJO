"""위임·코드 실행의 부모 활동, D225 활동 표시와 과거 기록의 재생."""

import json

import pytest

from fake_hermes import Complete, Delta, FakeHermes, ToolEnd, ToolStart
from harness import async_test, make_env, new_topic, parse_sse
from hejo_app.gateway_frames import FrameTranslator
from stage6_util import agent_replies, dump_database_text, ok_message, stored_events


@pytest.mark.parametrize("name", ["delegate_task", "execute_code"])
@pytest.mark.parametrize("failed, state", [(False, "done"), (True, "failed")])
def test_parent_activity_and_approval_target_survive_interleaved_events(name, failed, state):
    translator = FrameTranslator()

    def emit(kind, **payload):
        params = {"type": kind, "session_id": "rt_1", "payload": payload}
        return translator.translate({"jsonrpc": "2.0", "method": "event", "params": params})

    parent = {"tool_id": "call_1", "name": name}
    activity = {"type": "activity", "kind": "tool", "key": "call_1", "name": name, "context": None}
    args = {"tasks": [{"goal": f"private-goal-{i}"} for i in range(10)]} if name == "delegate_task" else {
        "code": "print('private-code')"}
    assert emit("tool.start", **parent, args=args) == [{**activity, "state": "running"}]
    if name == "delegate_task":
        for phase in ("start", "text", "progress", "complete"):
            for i in range(10):
                assert emit(f"subagent.{phase}", subagent_id=f"child-{i}", name="read_file",
                            text=f"private-child-{i}", tool_id=f"read-{i}") == []
    (approval,) = emit("approval.request", prompt_id="during")
    assert approval["tool_name"] == name
    assert emit("tool.complete", **parent, is_error=failed, result="private-result") == [
        {**activity, "state": state}]
    (after,) = emit("approval.request", prompt_id="after")
    assert after["tool_name"] is None


@async_test
async def test_conversation_pairs_activities_and_keeps_private_values_out_of_storage_stream_and_logs(hermes_home, caplog):
    fake = FakeHermes.with_team()
    caplog.set_level("DEBUG", logger="hejo_app")
    async with make_env(hermes_home, fake=fake) as env:
        _, topic = await new_topic(env)
        steps = []
        expected = []
        for name, kind, label, context, args in (
                ("delegate_task", "tool", "작업 위임", "private-goal-summary", {"tasks": [{"goal": "private-goal"}]}),
                ("execute_code", "tool", "코드 실행", "private-code-summary", {"code": "print('private-code')"}),
                ("skill_view", "skill", "스킬 읽기", "private-skill → refs/private-skill.md", {"file_path": "/tmp/private-skill.md"}),
                ("hejo_secure_input", "tool", "보안 입력", "private-input-summary", {"input": "private-input"})):
            for error, state in ((None, "done"), ("private-error", "failed")):
                key = f"{name}-{state}"
                steps.extend([ToolStart(key, name, context=context, args=args),
                              ToolEnd(key, name, error=error, args=args)])
                expected.append((kind, name, label, None, state))
        fake.script("mira", *steps, Delta("확인했습니다."), Complete())
        async with env.stream() as stream:
            await ok_message(env, topic, text="위임과 코드 실행", to=["mira"])
            await env.idle()
            await stream.read_until(lambda text: "event: message.completed" in text)

        (reply,) = await agent_replies(env, topic)
        activities = reply["activities"]
        assert [(a["kind"], a["name"], a["label"], a["context"], a["state"]) for a in activities] == expected
        assert len({a["id"] for a in activities}) == len(expected)
        events = [e["data"]["activity"] for e in stored_events(env, "message.activity")]
        assert [(a["id"], a["kind"], a["name"], a["state"]) for a in events] == [
            (a["id"], a["kind"], a["name"], state) for a in activities for state in ("running", a["state"])]
        assert "private-" not in dump_database_text(env)
        assert "private-" not in stream.text
        assert "private-" not in caplog.text


@async_test
async def test_legacy_activity_fields_are_filtered_on_list_and_replay_without_rewriting(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        _, topic = await new_topic(env)
        marker = env.runtime.bus.last_seq
        fake.script("mira", ToolStart("a", "browser_exec"), ToolEnd("a", "browser_exec"),
                    ToolStart("b", "unknown"), ToolEnd("b", "unknown", error="failed"), Delta("끝"), Complete())
        await ok_message(env, topic, text="확인", to=["mira"])
        await env.idle()
        (reply,) = await agent_replies(env, topic)
        browser, unknown = reply["activities"]
        originals = {
            browser["id"]: {"name": "browser_exec", "label": "private-old-label", "context": "private-old-path"},
            unknown["id"]: {"name": "private-old-name", "label": "private-old-label", "context": "private-old-error"},
        }
        store = env.runtime.store
        for activity_id, fields in originals.items():
            store.run("UPDATE message_activities SET name=?, label=?, context=? WHERE id=?",
                      (fields["name"], fields["label"], fields["context"], activity_id))
        old_events = {}
        for e in stored_events(env, "message.activity", "message.created", "message.completed"):
            data = e["data"]
            if e["type"] == "message.activity":
                activity = data["activity"]
                activity.update(originals[activity["id"]])
            elif (message := data.get("message") or {}).get("id") == reply["id"]:
                for activity in message["activities"]:
                    activity.update(originals[activity["id"]])
                if e["type"] == "message.created":
                    message["activities"] = [{**browser, **originals[browser["id"]], "state": "running", "ended_at": None}]
            else:
                continue
            old_events[e["seq"]] = json.dumps(data, ensure_ascii=False)
            store.run("UPDATE events SET data=? WHERE seq=?", (old_events[e["seq"]], e["seq"]))
        since = f"{store.epoch}-{marker}"

    async with make_env(hermes_home, fake=fake) as env:
        (reply,) = await agent_replies(env, topic)
        assert [(a["id"], a["name"], a["label"], a["context"], a["state"]) for a in reply["activities"]] == [
            (browser["id"], "browser_exec", "브라우저 조작", "브라우저 명령 실행", "done"),
            (unknown["id"], "tool", "도구 사용", None, "failed"),
        ]
        async with env.stream(since=since) as stream:
            await stream.read_until(lambda text: "event: message.completed" in text)
            replayed = parse_sse(stream.text)[0]
        assert "private-old-" not in stream.text
        activities = [e.data["activity"] for e in replayed if e.event == "message.activity"]
        assert [(a["id"], a["state"]) for a in activities] == [
            (browser["id"], "running"), (browser["id"], "done"), (unknown["id"], "running"), (unknown["id"], "failed")]
        (created,) = (e.data["message"] for e in replayed if e.event == "message.created" and e.data["message"]["id"] == reply["id"])
        assert created["activities"] == [{**reply["activities"][0], "state": "running", "ended_at": None}]
        (completed,) = (e.data["message"] for e in replayed if e.event == "message.completed")
        assert completed["activities"] == reply["activities"]
        store = env.runtime.store
        for activity_id, fields in originals.items():
            assert dict(store.one("SELECT name, label, context FROM message_activities WHERE id=?", (activity_id,))) == fields
        for seq, serialized in old_events.items():
            assert store.scalar("SELECT data FROM events WHERE seq=?", (seq,)) == serialized
