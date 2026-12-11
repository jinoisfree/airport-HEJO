"""6단계 활동(SPEC 4·6절): Hermes `tool.*`·`thinking.delta`·`reasoning.available` 프레임 → TurnEvent `activity` → 저장·`message.activity`.

보호하는 계약: 5절 Activity·Message(`activities`·`activities_truncated`), 11절 `message.activity`(보관·재생, 순서 규칙 8),
`args` 원문 미저장, context 120자, skill 구분, 활동 50개 상한."""

from __future__ import annotations

import asyncio
import json
import sys
import types

import pytest

from fake_hermes import Approval, Complete, Delta, FakeHermes, Gate, Think, ToolEnd, ToolGenerating, ToolStart, Wait
from harness import async_test, make_env, new_topic, parse_sse, settle, wait_for
from hejo_app.adapter import GatewayAdapter
from hejo_app.constants import ACTIVITIES_MAX, ACTIVITY_CONTEXT_MAX_CHARS
from hejo_app.engine import clean_context
from hejo_app.gateway_frames import FrameTranslator, activity_kind
from hejo_app.runner import HermesError, SessionRef, TurnRequest
from stage6_util import agent_replies, dump_database_text, ok_message, stored_events

ACTIVITY_KEYS = {"id", "kind", "name", "label", "context", "state", "started_at", "ended_at"}


def frame(event_type: str, payload: dict) -> dict:
    return {"jsonrpc": "2.0", "method": "event", "params": {"type": event_type, "session_id": "rt_1", "payload": payload}}


# -- 프레임 → TurnEvent(순수 변환) ------------------------------------------------------------------------------------
def test_frame_translator_maps_tool_skill_and_thinking_frames_to_activity_events():
    t = FrameTranslator()
    assert t.translate(frame("tool.start", {"tool_id": "call_1", "name": "web_search", "context": "경쟁 사이트"})) == [
        {"type": "activity", "key": "call_1", "kind": "tool", "name": "web_search", "context": "경쟁 사이트", "state": "running"}]
    assert t.translate(frame("tool.complete", {"tool_id": "call_1", "name": "web_search", "result": {"ok": True}, "summary": "3건"})) == [
        {"type": "activity", "key": "call_1", "kind": "tool", "name": "web_search", "context": None, "state": "done"}]
    assert t.translate(frame("tool.generating", {"name": "terminal"})) == [
        {"type": "activity", "key": "gen:terminal", "kind": "tool", "name": "terminal", "context": None, "state": "running"}]
    for kind in ("thinking.delta", "reasoning.available"):
        assert t.translate(frame(kind, {"text": "내용은 버린다"})) == [
            {"type": "activity", "key": "thinking", "kind": "thinking", "name": "thinking", "context": None, "state": "running"}]


@pytest.mark.parametrize("name, kind", [("skill_view", "skill"), ("skills_list", "skill"), ("skill", "skill"),
                                        ("web_search", "tool"), ("terminal", "tool"), ("my_skill_tool", "tool")])
def test_skill_kind_is_decided_by_the_tool_name_prefix(name, kind):
    assert activity_kind(name) == kind
    started = FrameTranslator().translate(frame("tool.start", {"tool_id": "t", "name": name}))
    assert started[0]["kind"] == kind and started[0]["name"] == name


@pytest.mark.parametrize("payload, state", [
    ({"result": {"ok": True}}, "done"),
    ({"result": "plain text result"}, "done"),
    ({"result": {"error": "boom"}}, "failed"),
    ({"result": {"success": False}}, "failed"),
    ({"result": {"status": "error"}}, "failed"),
    ({"error": "tool crashed"}, "failed"),
    ({}, "done"),
])
def test_tool_complete_is_failed_only_when_the_result_reports_an_error(payload, state):
    events = FrameTranslator().translate(frame("tool.complete", {"tool_id": "t", "name": "x", **payload}))
    assert events[0]["state"] == state


def test_args_and_results_never_appear_in_the_translated_event():
    secret = "SECRET-ARG-VALUE-9f3"
    frames = [
        frame("tool.start", {"tool_id": "t", "name": "terminal", "context": "ls", "args": {"command": secret}, "args_text": secret}),
        frame("tool.complete", {"tool_id": "t", "name": "terminal", "args": {"command": secret}, "result": {"out": secret},
                                "result_text": secret, "summary": secret}),
    ]
    t = FrameTranslator()
    for f in frames:
        for event in t.translate(f):
            assert set(event) == {"type", "key", "kind", "name", "context", "state"}
            assert secret not in json.dumps(event, ensure_ascii=False)


def test_tool_frames_without_an_id_or_name_still_translate():
    (event,) = FrameTranslator().translate(frame("tool.start", {"name": "web_search"}))
    assert event["key"] == "anon:web_search"
    (event,) = FrameTranslator().translate(frame("tool.start", {"tool_id": "t"}))
    assert event["name"] == "tool"


# -- context 정리 ---------------------------------------------------------------------------------------------------
def test_clean_context_collapses_whitespace_and_cuts_at_120_chars_with_ellipsis():
    assert ACTIVITY_CONTEXT_MAX_CHARS == 120
    assert clean_context("  경쟁   사이트\n\t화면  ") == "경쟁 사이트 화면"
    assert clean_context("가" * 120) == "가" * 120  # 정확히 120자는 그대로
    cut = clean_context("가" * 121)
    assert len(cut) == 120 and cut == "가" * 119 + "…"
    long_text = " ".join(["단어"] * 200)
    assert len(clean_context(long_text)) == 120 and clean_context(long_text).endswith("…")
    assert clean_context("   \n ") is None and clean_context("") is None and clean_context(None) is None and clean_context(5) is None


# -- 시나리오: 저장·이벤트 ---------------------------------------------------------------------------------------------
@async_test
async def test_tool_skill_and_thinking_are_stored_in_order_and_announced_between_created_and_completed(hermes_home):
    secret = "SECRET-ARG-VALUE-7b1"
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env)
        fake.script(
            "mira",
            Think(),
            ToolStart("t1", "web_search", "  경쟁   사이트\n검색 ", args={"query": secret}),
            ToolEnd("t1", "web_search", args={"query": secret}),
            ToolStart("t2", "skill_view", "screenshot-compare"),
            ToolEnd("t2", "skill_view", error="없는 스킬"),
            Delta("정리했어요."),
            Complete(),
        )
        async with env.stream() as stream:
            sent = await ok_message(env, tid, text="찾아줘", to=["mira"])
            dlv = sent["deliveries"][0]["id"]
            await env.idle()
            await stream.read_until(lambda t: '"takeoff":true' in t)
            streamed = stream.text
        (reply,) = await agent_replies(env, tid)
        acts = reply["activities"]
        assert [(a["kind"], a["name"], a["label"], a["context"], a["state"]) for a in acts] == [
            ("thinking", "thinking", "생각 중", None, "done"),
            ("tool", "web_search", "web_search", "경쟁 사이트 검색", "done"),
            ("skill", "skill_view", "skill_view", "screenshot-compare", "failed"),
        ]
        assert all(set(a) == ACTIVITY_KEYS for a in acts)
        assert all(a["id"].startswith("act_") for a in acts) and len({a["id"] for a in acts}) == 3
        assert all(a["started_at"] and a["ended_at"] for a in acts)
        assert reply["activities_truncated"] is False

        # 이벤트: 같은 id의 시작·끝이 한 번씩, 전달·메시지·직원이 달려 있다
        events = stored_events(env)
        types = [e["type"] for e in events]
        created = next(i for i, e in enumerate(events) if e["type"] == "message.created" and e["data"]["message"]["author_kind"] == "agent")
        completed = next(i for i, e in enumerate(events) if e["type"] == "message.completed")
        activity_events = [(i, e["data"]) for i, e in enumerate(events) if e["type"] == "message.activity"]
        assert activity_events and all(created < i < completed for i, _ in activity_events)  # created 뒤, completed 앞
        assert all(d["delivery_id"] == dlv and d["author_profile"] == "mira" and d["message_id"] == reply["id"] and d["topic_id"] == tid
                   for _, d in activity_events)
        assert [(d["activity"]["name"], d["activity"]["state"]) for _, d in activity_events] == [
            ("thinking", "running"), ("thinking", "done"),
            ("web_search", "running"), ("web_search", "done"),
            ("skill_view", "running"), ("skill_view", "failed")]
        for _, d in activity_events:
            assert set(d["activity"]) == ACTIVITY_KEYS
        running = {d["activity"]["id"]: d["activity"] for _, d in activity_events if d["activity"]["state"] == "running"}
        assert all(a["ended_at"] is None for a in running.values())
        # 완료 이벤트의 message에는 running이 남지 않는다
        done_message = events[completed]["data"]["message"]
        assert done_message["activities"] == acts and all(a["state"] != "running" for a in done_message["activities"])
        assert "message.activity" in types
        # 라이브 스트림에도 같은 이벤트가 나갔다
        live = [e for e in parse_sse(streamed)[0] if e.event == "message.activity"]
        assert [e.data["activity"]["id"] for e in live] == [d["activity"]["id"] for _, d in activity_events]

        # args 원문은 어디에도 없다(DB·이벤트·스트림·응답)
        assert secret not in dump_database_text(env) and secret not in streamed and secret not in json.dumps(reply, ensure_ascii=False)
        # thinking 내용도 저장하지 않는다
        assert "생각 내용 비밀" not in dump_database_text(env) and "생각 내용 비밀" not in streamed


@async_test
async def test_activities_are_replayed_by_since_unlike_deltas_and_survive_reopening(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env)
        marker = env.runtime.bus.last_seq
        fake.script("mira", Delta("a"), ToolStart("t1", "terminal", "ls"), ToolEnd("t1", "terminal"), Delta("b"), Complete())
        await ok_message(env, tid, text="실행", to=["mira"])
        await env.idle()
        since = f"{env.runtime.store.epoch}-{marker}"
        async with env.stream(since=since) as stream:
            await stream.read_until(lambda t: t.count("event: message.completed") >= 1)
            replayed = parse_sse(stream.text)[0]
        names = [e.event for e in replayed]
        assert names.count("message.activity") == 2 and "message.delta" not in names  # 활동은 보관·재생, delta는 아니다
        before = await agent_replies(env, tid)
    async with make_env(hermes_home, fake=fake) as env2:  # 저장소를 다시 연다
        assert await agent_replies(env2, tid) == before
        assert [a["name"] for a in before[0]["activities"]] == ["terminal"]


@async_test
async def test_user_messages_and_agentless_pages_always_carry_empty_activities(hermes_home):
    async with make_env(hermes_home) as env:
        _, tid = await new_topic(env)
        sent = await ok_message(env, tid, text="a", to=["mira"])
        assert sent["message"]["activities"] == [] and sent["message"]["activities_truncated"] is False
        await env.idle()
        items = (await env.ok(await env.get(f"/topics/{tid}/messages")))["items"]
        assert [m["author_kind"] for m in items] == ["user", "agent"]
        assert all(m["activities"] == [] and m["activities_truncated"] is False for m in items)  # 활동 없는 답도 키는 있다


@async_test
async def test_consecutive_thinking_is_one_activity_and_a_new_segment_after_another_activity(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env)
        fake.script(
            "mira",
            Think(), Think(kind="reasoning.available"), Think(),           # 연속 구간 하나
            ToolStart("t1", "terminal", "ls"), ToolEnd("t1", "terminal"),  # 다른 활동이 시작하면 생각이 닫힌다
            Think(), Think(),                                              # 새 구간
            Delta("끝"), Complete(),                                       # 답이 끝나면 열린 생각이 닫힌다
        )
        await ok_message(env, tid, text="a", to=["mira"])
        await env.idle()
        (reply,) = await agent_replies(env, tid)
        assert [(a["kind"], a["state"]) for a in reply["activities"]] == [("thinking", "done"), ("tool", "done"), ("thinking", "done")]
        thinking_events = [e for e in stored_events(env, "message.activity") if e["data"]["activity"]["kind"] == "thinking"]
        assert [e["data"]["activity"]["state"] for e in thinking_events] == ["running", "done", "running", "done"]  # 반복돼도 이벤트는 늘지 않는다


@async_test
async def test_tool_generating_is_merged_into_the_following_tool_start(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env)
        fake.script(
            "mira",
            ToolGenerating("terminal"), ToolGenerating("terminal"),       # 같은 이름의 반복은 하나
            ToolStart("t1", "terminal", "ls -la"), ToolEnd("t1", "terminal"),
            ToolGenerating("write_file"),                                  # 이어지는 tool.start가 없다 → 답이 끝날 때 닫힌다
            Delta("끝"), Complete(),
        )
        await ok_message(env, tid, text="a", to=["mira"])
        await env.idle()
        (reply,) = await agent_replies(env, tid)
        assert [(a["name"], a["context"], a["state"]) for a in reply["activities"]] == [
            ("terminal", "ls -la", "done"), ("write_file", None, "done")]
        events = [(e["data"]["activity"]["name"], e["data"]["activity"]["state"], e["data"]["activity"]["context"])
                  for e in stored_events(env, "message.activity")]
        assert events == [("terminal", "running", None), ("terminal", "running", "ls -la"), ("terminal", "done", "ls -la"),
                          ("write_file", "running", None), ("write_file", "done", None)]
        ids = {e["data"]["activity"]["id"] for e in stored_events(env, "message.activity") if e["data"]["activity"]["name"] == "terminal"}
        assert len(ids) == 1  # 같은 활동의 상태 갱신이다


@async_test
async def test_complete_without_start_creates_one_finished_activity(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env)
        fake.script("mira", ToolEnd("orphan", "web_search"), ToolEnd("orphan2", "skill_view", error="x"), Complete())
        await ok_message(env, tid, text="a", to=["mira"])
        await env.idle()
        (reply,) = await agent_replies(env, tid)
        assert [(a["kind"], a["state"], a["started_at"] == a["ended_at"]) for a in reply["activities"]] == [
            ("tool", "done", True), ("skill", "failed", True)]
        assert len(stored_events(env, "message.activity")) == 2  # 끝난 활동은 이벤트 한 번


@pytest.mark.parametrize("complete, message_state, activity_state", [
    (Complete(), "completed", "done"),
    (Complete(status="error", error="모델 오류"), "failed", "failed"),
    (Complete(status="interrupted"), "cancelled", "failed"),
])
@async_test
async def test_running_activities_are_closed_before_message_completed(hermes_home, complete, message_state, activity_state):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env)
        fake.script("mira", Think(), ToolStart("t1", "terminal", "sleep 100"), Delta("부분"), complete)  # tool.complete가 오지 않는다
        await ok_message(env, tid, text="a", to=["mira"])
        await env.idle()
        (reply,) = await agent_replies(env, tid)
        assert reply["state"] == message_state
        assert [(a["name"], a["state"]) for a in reply["activities"]] == [("thinking", "done"), ("terminal", activity_state)]
        assert all(a["ended_at"] for a in reply["activities"])
        events = stored_events(env)
        completed = next(i for i, e in enumerate(events) if e["type"] == "message.completed")
        closing = [i for i, e in enumerate(events) if e["type"] == "message.activity" and e["data"]["activity"]["state"] == activity_state
                   and e["data"]["activity"]["name"] == "terminal"]
        assert closing and closing[-1] < completed  # 닫는 이벤트가 completed보다 먼저
        assert all(a["state"] != "running" for a in events[completed]["data"]["message"]["activities"])


@async_test
async def test_hermes_errors_and_plugin_restart_also_close_running_activities(hermes_home):
    from hejo_app.runner import HermesUnavailable
    from fake_hermes import Raise

    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env)
        fake.script("mira", ToolStart("t1", "terminal", "x"), Raise(HermesUnavailable("끊김")))
        await ok_message(env, tid, text="a", to=["mira"])
        await env.idle()
        (reply,) = await agent_replies(env, tid)
        assert reply["state"] == "failed" and [(a["name"], a["state"]) for a in reply["activities"]] == [("terminal", "failed")]

        # 플러그인이 다시 시작될 때 끝나지 못한 답의 열린 활동도 닫힌다(복구)
        gate = Gate()
        fake.script("mira", ToolStart("t2", "web_search", "q"), Wait(gate), Complete())
        sent = await ok_message(env, tid, text="b", to=["mira"])
        await wait_for(lambda: env.runtime.store.scalar("SELECT COUNT(*) FROM message_activities WHERE state = 'running'") == 1)
        reply_id = env.runtime.store.scalar("SELECT reply_message_id FROM deliveries WHERE id = ?", (sent["deliveries"][0]["id"],))
        await env.runtime.engine.shutdown()  # 취소로 닫히는 경로
        row = env.runtime.store.one("SELECT state FROM message_activities WHERE message_id = ?", (reply_id,))
        assert row["state"] == "failed"
        assert env.runtime.store.scalar("SELECT state FROM messages WHERE id = ?", (reply_id,)) == "cancelled"


@async_test
async def test_activities_are_capped_at_50_dropping_oldest_and_flagging_truncation(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env)
        assert ACTIVITIES_MAX == 50
        steps = []
        for n in range(60):
            steps += [ToolStart(f"t{n}", f"tool_{n:02d}", f"c{n}"), ToolEnd(f"t{n}", f"tool_{n:02d}")]
        fake.script("mira", *steps, Delta("끝"), Complete())
        fake.script("atlas", *steps[:100], Complete())  # 정확히 50개: 버리지 않는다
        await ok_message(env, tid, text="a", to=["mira", "atlas"])
        await env.idle()
        replies = {r["author_profile"]: r for r in await agent_replies(env, tid)}
        mira = replies["mira"]
        assert len(mira["activities"]) == 50 and mira["activities_truncated"] is True
        assert [a["name"] for a in mira["activities"]] == [f"tool_{n:02d}" for n in range(10, 60)]  # 오래된 10개를 버렸다
        assert all(a["state"] == "done" for a in mira["activities"])
        atlas = replies["atlas"]
        assert len(atlas["activities"]) == 50 and atlas["activities_truncated"] is False
        # 완료 이벤트의 message에도 같은 값이 실린다
        completed = [e["data"]["message"] for e in stored_events(env, "message.completed") if e["data"]["message"]["author_profile"] == "mira"]
        assert completed[0]["activities_truncated"] is True and len(completed[0]["activities"]) == 50
        assert env.runtime.store.scalar("SELECT COUNT(*) FROM message_activities WHERE message_id = ?", (mira["id"],)) == 50


@async_test
async def test_context_is_normalized_and_cut_to_120_chars_in_storage_and_events(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env)
        long_ctx = "가나다 " * 100
        fake.script(
            "mira",
            ToolStart("a", "t_long", long_ctx), ToolEnd("a", "t_long"),
            ToolStart("b", "t_exact", "x" * 120), ToolEnd("b", "t_exact"),
            ToolStart("c", "t_blank", "  \n  "), ToolEnd("c", "t_blank"),
            ToolStart("d", "t_none"), ToolEnd("d", "t_none"),
            Complete(),
        )
        await ok_message(env, tid, text="a", to=["mira"])
        await env.idle()
        (reply,) = await agent_replies(env, tid)
        by_name = {a["name"]: a["context"] for a in reply["activities"]}
        assert len(by_name["t_long"]) == 120 and by_name["t_long"].endswith("…") and by_name["t_long"].startswith("가나다 가나다")
        assert by_name["t_exact"] == "x" * 120
        assert by_name["t_blank"] is None and by_name["t_none"] is None
        for event in stored_events(env, "message.activity"):
            context = event["data"]["activity"]["context"]
            assert context is None or len(context) <= 120


@async_test
async def test_activities_during_an_approval_wait_keep_order_and_steered_turn_shares_activities(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env)
        gate = Gate()
        fake.script("mira", ToolStart("t1", "terminal", "rm"), Approval(request_id="req_a"), ToolEnd("t1", "terminal"),
                    ToolStart("t2", "web_search", "q"), Wait(gate), ToolEnd("t2", "web_search"), Complete())
        a = await ok_message(env, tid, text="a", to=["mira"])
        await wait_for(lambda: env.runtime.store.scalar("SELECT COUNT(*) FROM pending WHERE state = 'pending'") == 1)
        pending = (await env.ok(await env.get("/pending")))["items"][0]
        await env.ok(await env.post(f"/pending/{pending['id']}/respond", {"choice": "allow_once"}))
        await wait_for(lambda: env.runtime.store.scalar("SELECT COUNT(*) FROM message_activities WHERE name = 'web_search'") == 1)
        await ok_message(env, tid, text="끼어들기", to=["mira"], mode="steer")
        await wait_for(lambda: fake.calls_of("steer") != [])
        gate.open()
        await env.idle()
        (reply,) = await agent_replies(env, tid)  # 끼워 넣어도 답 메시지는 하나, 활동은 그 답에 쌓인다
        assert [(x["name"], x["state"]) for x in reply["activities"]] == [("terminal", "done"), ("web_search", "done")]
        assert reply["delivery_id"] == a["deliveries"][0]["id"]


# -- 어댑터: 실제 tui_gateway 모양의 프레임과 첨부·끼워 넣기 호출 ---------------------------------------------------------
class _Gateway:
    """`tui_gateway.server.dispatch`의 가짜. 첨부·끼워 넣기 RPC 모양은 `methods_prompt.py`를 읽은 대로다(`image.attach_bytes`:
    `content_base64`·`filename` → `{attached}`, `file.attach`: `name`·`data_url` → `{ref_text}`, `prompt.submit`: 진행 중이면 `status`가 steered|queued)."""

    def __init__(self) -> None:
        self.requests: list[dict] = []
        self.busy = False

    def dispatch(self, req: dict, transport):
        self.requests.append(req)
        method, params, rid = req["method"], req["params"], req["id"]
        ok = lambda result: {"jsonrpc": "2.0", "id": rid, "result": result}  # noqa: E731
        if method == "client.capabilities":
            return ok({"server_requests": ["clarify", "approval"]})
        if method == "session.resume":
            return ok({"session_id": "rt_9"})
        if method == "image.attach_bytes":
            return ok({"attached": True, "count": 1})
        if method == "file.attach":
            return ok({"attached": True, "ref_text": "@file:attachments/" + params["name"]})
        if method == "prompt.submit":
            if self.busy:
                return ok({"status": "steered"})

            def push() -> None:
                sid = params["session_id"]
                frames = [
                    ("message.start", {}),
                    ("thinking.delta", {"text": "음…"}),
                    ("tool.start", {"tool_id": "call_1", "name": "skill_view", "context": "x", "args": {"name": "비밀"}}),
                    ("tool.complete", {"tool_id": "call_1", "name": "skill_view", "args": {"name": "비밀"}, "result": {"ok": True}}),
                    ("message.complete", {"text": "끝", "status": "complete"}),
                ]
                for event_type, payload in frames:
                    transport.write({"jsonrpc": "2.0", "method": "event", "params": {"type": event_type, "session_id": sid, "payload": payload}})

            import threading

            threading.Thread(target=push).start()
            return ok({"status": "streaming"})
        return {"jsonrpc": "2.0", "id": rid, "error": {"code": -32601, "message": "unknown"}}


@pytest.fixture
def gateway(monkeypatch):
    fake = _Gateway()
    server = types.ModuleType("tui_gateway.server")
    server.dispatch = fake.dispatch
    package = types.ModuleType("tui_gateway")
    package.server = server
    monkeypatch.setitem(sys.modules, "tui_gateway", package)
    monkeypatch.setitem(sys.modules, "tui_gateway.server", server)
    return fake


@async_test
async def test_adapter_attaches_images_and_files_before_prompt_submit_and_translates_tool_frames(gateway, tmp_path):
    from hejo_app.runner import RunnerAttachment

    image = tmp_path / "att_img"
    image.write_bytes(b"\x89PNG\r\n\x1a\nIMG")
    report = tmp_path / "att_file"
    report.write_bytes(b"%PDF-1.4 FILE")
    adapter = GatewayAdapter()
    ref = SessionRef("mira", "stored_1")
    request = TurnRequest(ref, "dlv_1", "비교해줘", attachments=(
        RunnerAttachment("image", "shot.png", "image/png", str(image)),
        RunnerAttachment("file", "report.pdf", "application/pdf", str(report))))
    events = [e async for e in adapter.run_turn(request)]
    methods = [r["method"] for r in gateway.requests]
    assert methods.index("image.attach_bytes") < methods.index("prompt.submit") and methods.index("file.attach") < methods.index("prompt.submit")
    attach = next(r for r in gateway.requests if r["method"] == "image.attach_bytes")["params"]
    assert attach["session_id"] == "rt_9" and attach["filename"] == "shot.png"
    import base64
    assert base64.b64decode(attach["content_base64"]) == b"\x89PNG\r\n\x1a\nIMG"
    file_call = next(r for r in gateway.requests if r["method"] == "file.attach")["params"]
    assert file_call["name"] == "report.pdf" and file_call["data_url"].startswith("data:application/pdf;base64,")
    assert base64.b64decode(file_call["data_url"].split(",", 1)[1]) == b"%PDF-1.4 FILE"
    submit = next(r for r in gateway.requests if r["method"] == "prompt.submit")["params"]
    assert submit["text"] == "@file:attachments/report.pdf\n비교해줘"  # 파일은 `@file:` 참조를 본문 앞에 붙여야 직원이 읽는다
    kinds = [(e["type"], e.get("kind"), e.get("state")) for e in events]
    assert kinds == [("started", None, None), ("activity", "thinking", "running"), ("activity", "skill", "running"),
                     ("activity", "skill", "done"), ("completed", None, None)]
    assert "비밀" not in json.dumps(events, ensure_ascii=False)  # args는 어댑터에서 이미 버려진다


@async_test
async def test_adapter_steer_sends_prompt_submit_with_attachments_and_without_opening_a_channel(gateway, tmp_path):
    from hejo_app.runner import RunnerAttachment

    gateway.busy = True
    shot = tmp_path / "att_img"
    shot.write_bytes(b"IMG")
    adapter = GatewayAdapter()
    ref = SessionRef("mira", "stored_1")
    await asyncio.to_thread(adapter.steer, ref, "방향 바꿔", (RunnerAttachment("image", "s.png", "image/png", str(shot)),))
    assert [r["method"] for r in gateway.requests if r["method"] in ("image.attach_bytes", "prompt.submit")] == ["image.attach_bytes", "prompt.submit"]
    assert next(r for r in gateway.requests if r["method"] == "prompt.submit")["params"]["text"] == "방향 바꿔"
    await asyncio.to_thread(adapter.steer, ref, "또 한마디")  # 첨부 없이도
    assert [r["params"]["text"] for r in gateway.requests if r["method"] == "prompt.submit"] == ["방향 바꿔", "또 한마디"]


@async_test
async def test_adapter_unreadable_attachment_is_a_hermes_error_without_leaking_the_path(gateway, tmp_path):
    from hejo_app.runner import RunnerAttachment

    adapter = GatewayAdapter()
    with pytest.raises(HermesError) as info:
        await asyncio.to_thread(adapter.steer, SessionRef("mira", "stored_1"), "x",
                                (RunnerAttachment("file", "n.txt", "text/plain", str(tmp_path / "missing")),))
    assert str(tmp_path) not in str(info.value)
