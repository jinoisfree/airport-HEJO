"""직원 도구와 훅을 실제 배치처럼 프로세스 둘로 나눠 본다.

HEJO 본체(DB·전송)는 이 시험 프로세스에 있고, 플러그인 루트의 `register(ctx)`가 등록한 도구와 훅은 Hermes 게이트웨이를 대신하는
**다른 프로세스**에서 부른다. 한 프로세스에서만 보던 시험은 본체를 찾지 못하는 고장을 잡지 못했다.
"""

from __future__ import annotations

import asyncio
import importlib.util
import json
import subprocess
import sys
import threading
from contextlib import asynccontextmanager

from fake_hermes import Complete, Gate, Wait
from harness import PLUGIN_ROOT, async_test, make_env, messages, new_topic, wait_for
from hejo_app import runtime as rt_mod
from hejo_app.errors import RelayError
from hejo_app.head.tool import NOT_ALLOWED
from hejo_app.studio.devroom import NO_LEAD_JOB
from hejo_app.tool_relay import Listener
from head.test_acceptance_delegation import HEAD, FakePhotos, ask_head, delegations, rows, stage, turns
from head.test_acceptance_proactive import remember, wake_turns
from test_finance_tool import SAVE, lead_env
from test_head_dev_integration import LEAD, attached, start as start_development

# 게이트웨이 대역: 플러그인 폴더를 Hermes처럼 불러 등록하고, 한 줄에 하나씩 받은 호출을 그대로 부른다.
GATEWAY = """
import importlib.util, json, sys
root, profile = sys.argv[1:3]
spec = importlib.util.spec_from_file_location("gateway_plugin", root + "/__init__.py", submodule_search_locations=[root])
plugin = importlib.util.module_from_spec(spec)
sys.modules["gateway_plugin"] = plugin
spec.loader.exec_module(plugin)
from gateway_plugin.hejo_app import adapter
adapter.tool_home_profile = lambda: profile

class Ctx:
    profile_name = profile
    tools, hooks = {}, {}
    def register_skill(self, *args, **kwargs): pass
    def register_tool(self, *, name, handler, **kwargs): self.tools[name] = handler
    def register_hook(self, name, callback, **kwargs): self.hooks.setdefault(name, callback)

ctx = Ctx()
plugin.register(ctx)
for line in sys.stdin:
    call = json.loads(line)
    if "guard" in call:
        out = ctx.hooks["pre_tool_call"](call["guard"], {}, "", session_id=call["session"])
    elif "hook" in call:
        out = ctx.hooks[call["hook"]](session_id=call["session"], **call["notice"])
    else:
        out = json.loads(ctx.tools[call["tool"]](call["args"], session_id=call["session"]))
    print(json.dumps(out), flush=True)
"""


class Gateway:
    def __init__(self, home, profile=HEAD):
        # 환경 변수(임시 HOME·HERMES_HOME)는 시험 환경을 그대로 물려받는다
        self.process = subprocess.Popen([sys.executable, "-c", GATEWAY, str(PLUGIN_ROOT), profile], text=True,
                                        stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)

    async def call(self, session, **call):
        def exchange():
            self.process.stdin.write(json.dumps({"session": session, **call}) + "\n")
            self.process.stdin.flush()
            return json.loads(self.process.stdout.readline())

        return await asyncio.wait_for(asyncio.to_thread(exchange), 30)

    async def head(self, session, **command):
        return await self.call(session, tool="hejo_head", args={"command": command})

    async def guard(self, session, tool):
        return await self.call(session, guard=tool)

    def close(self):
        """프로세스를 끝내고 그동안의 로그를 돌려준다."""
        return self.process.communicate(timeout=10)[1]


@asynccontextmanager
async def two_processes(hermes_home):
    gateway = Gateway(hermes_home)
    try:
        async with make_env(hermes_home) as env:
            env.runtime.service.head_desk.loop = asyncio.get_running_loop()  # 운영에서는 본체가 켜질 때 건다
            rt_mod._attach_tools(env.runtime, hermes_home)
            yield env, gateway
    finally:
        if gateway.process.poll() is None:
            gateway.close()


@async_test
async def test_head_delegates_from_another_process(hermes_home):
    async with two_processes(hermes_home) as (env, gateway):
        project, topic = await stage(env)
        _, session, gate = await ask_head(env, topic, "atlas에게 맡겨 줘")

        listed = await gateway.head(session, action="index")
        assert listed["ok"], listed
        linked = await gateway.head(session, action="connect", profile="atlas", project_id=project, title="넘긴 일")
        assert linked["ok"], linked

        # 한 번의 호출이 위임 한 건과 직원의 턴 한 번을 만든다
        (made,) = delegations(env)
        assert made["target_profile"] == "atlas"
        target = made["target_topic_id"]
        assert target != topic
        assert len(rows(env, "SELECT id FROM messages WHERE topic_id = ? AND author_kind = 'user'", (target,))) == 1
        await wait_for(lambda: len(turns(env, "atlas")) == 1)
        gate.open()
        await env.idle()


@async_test
async def test_photo_waits_outside_the_event_loop_and_lands_on_the_answer(hermes_home):
    async with two_processes(hermes_home) as (env, gateway):
        _, topic = await stage(env)
        loop, started, done = asyncio.get_running_loop(), asyncio.Event(), threading.Event()

        class Slow(FakePhotos):
            def take(self, *call):
                assert threading.current_thread() is not main
                asyncio.run(asyncio.sleep(0))  # 촬영은 이 스레드에서 새 루프를 돌린다
                loop.call_soon_threadsafe(started.set)
                return super().take(*call) if done.wait(10) else "촬영을 기다리는 동안 웹앱이 멈췄다"

        main = threading.current_thread()
        Slow().install(env)
        _, session, gate = await ask_head(env, topic, "예약 화면을 사진으로 남겨 줘")
        shot = asyncio.create_task(gateway.head(session, action="photo", tab="HEJO_TAB " + "a" * 32 + " " + "b" * 32))
        await started.wait()
        await env.ok(await env.get("/head"))  # 찍는 동안에도 웹앱은 답한다
        done.set()
        assert await shot == {"ok": True, "rows": [{"photo": "ready"}]}
        gate.open()
        await env.idle()
        assert [a["name"] for a in (await messages(env, topic))[-1]["attachments"]] == ["결과 화면.jpg"]


@async_test
async def test_only_the_answering_head_session_is_served(hermes_home):
    async with two_processes(hermes_home) as (env, gateway):
        project, topic = await stage(env)
        _, session, gate = await ask_head(env, topic, "안녕")
        connect = {"action": "connect", "profile": "atlas", "project_id": project, "title": "넘긴 일"}
        other = Gateway(hermes_home, "mira")
        try:
            assert (await other.head(session, **connect)) == {"ok": False, "error": NOT_ALLOWED}  # 헤드가 아닌 직원
        finally:
            other.close()
        assert (await gateway.head("sess_unknown", **connect))["error"] == NOT_ALLOWED
        gate.open()
        await env.idle()
        assert (await gateway.head(session, **connect))["error"] == NOT_ALLOWED  # 답이 끝난 대화
        assert delegations(env) == [] and turns(env, "atlas") == []


@async_test
async def test_missing_body_is_reported_and_never_blocks_other_tools(hermes_home):
    gateway = Gateway(hermes_home)
    refused = await gateway.head("sess_private", action="search", query="비밀 낱말")
    assert refused == {"ok": False, "error": RelayError(False, "").message}
    assert await gateway.guard("sess_private", "terminal") is None
    log = gateway.close()
    assert "hejo_head 통로 실패: connect (FileNotFoundError)" in log
    assert "sess_private" not in log and "비밀" not in log and str(hermes_home) not in log


@async_test
async def test_wake_turn_blocks_other_tools_in_the_other_process(hermes_home):
    async with two_processes(hermes_home) as (env, gateway):
        project, topic = await stage(env)
        _, normal, normal_gate = await ask_head(env, topic, "안녕")
        # 게이트웨이의 관문이 본체에 물은 뒤에야 먼저 말을 걸 준비가 된다
        assert rt_mod.guard_ready(HEAD) is False
        assert await gateway.guard(normal, "terminal") is None
        assert rt_mod.guard_ready(HEAD) is True
        normal_gate.open()
        await env.idle()

        remember(env.runtime, project, topic, "백업 확인")
        gate = Gate()
        env.fake.script(HEAD, Wait(gate), Complete(text="알림"))
        env.runtime.head.reminders.tick()
        await wait_for(lambda: len(wake_turns(env)) == 1)
        waking = wake_turns(env)[0]["session"]
        for tool in ("terminal", "write_file", "mcp__mail__send"):
            assert (await gateway.guard(waking, tool))["action"] == "block"
        assert await gateway.guard(waking, "hejo_head") is None
        assert await gateway.guard("sess_other", "terminal") is None
        gate.open()
        await env.idle()
        assert await gateway.guard(waking, "terminal") is None


# 플러그인이 본체에 묻는 도구마다 올바른 인자 하나. 도구를 더하면 여기에도 한 줄을 더한다.
CALLS = {
    "hejo_studio": {"action": "list"},
    "hejo_devroom": {"op": "status"},
    "hejo_finance": {"command": {"action": "snapshot"}},
    "hejo_head": {"command": {"action": "index"}},
    "hejo_device": {"op": "command", "payload": {"name": "date"}},
    "hejo_choice": {"action": "current"},
}


@async_test
async def test_every_tool_and_hook_reaches_the_body_from_another_process(hermes_home, monkeypatch):
    spec = importlib.util.spec_from_file_location("plugin_table", PLUGIN_ROOT / "__init__.py")
    plugin = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(plugin)
    assert len(CALLS) == len(plugin.RELAYED_TOOLS)
    assert set(CALLS) | {"hejo_vault_request", "guard", "post_compaction", "on_skill_lifecycle"} == set(rt_mod.RELAYED_TOOLS)
    async with two_processes(hermes_home) as (_, gateway):
        seen = []
        for name in rt_mod.RELAYED_TOOLS:
            answer = "true" if name == "hejo_vault_request" else json.dumps({"from": name})
            monkeypatch.setitem(rt_mod.RELAYED_TOOLS, name,
                                lambda *call, name=name, answer=answer: seen.append((name, *call)) or answer)
        for name, args in CALLS.items():
            assert await gateway.call("sess_1", tool=name, args=args) == {"from": name}
            assert seen.pop() == (name, HEAD, "sess_1", args)
        assert await gateway.call("sess_1", tool="hejo_vault_request", args={"manager": "bitwarden"}) == {"ok": True}
        assert seen.pop() == ("hejo_vault_request", HEAD, "sess_1", "bitwarden")
        await gateway.call("sess_1", hook="on_skill_lifecycle",
                           notice={"action": "created", "skill_name": "sample", "body": "비밀"})
        assert seen.pop() == ("on_skill_lifecycle", HEAD, "sess_1",
                              {"old_session_id": None, "action": "created", "skill_name": "sample"})
        await gateway.call("", hook="post_compaction", notice={"old_session_id": "sess_0"})  # 새 번호가 없는 압축
        assert seen.pop()[:3] == ("post_compaction", HEAD, "sess_0")
        assert seen == []


@async_test
async def test_missing_body_is_answered_by_every_tool(hermes_home):
    gateway = Gateway(hermes_home)
    try:
        told = {"ok": False, "error": RelayError(False, "").message}
        expected = {"hejo_studio": {"status": 503}, "hejo_device": {"ok": False, "error": "unavailable"},
                    "hejo_choice": {"error": "unavailable"}}
        for name, args in CALLS.items():
            assert await gateway.call("sess_1", tool=name, args=args) == expected.get(name, told)
        assert await gateway.call("sess_1", tool="hejo_vault_request", args={"manager": "bitwarden"}) == {"ok": False}
    finally:
        gateway.close()


@async_test
async def test_finance_lead_reads_and_writes_from_another_process(hermes_home, monkeypatch):
    async with lead_env(hermes_home, monkeypatch) as (env, session):
        listener = Listener(hermes_home, rt_mod.RELAYED_TOOLS).start()
        gateway, other = Gateway(hermes_home, "nova"), Gateway(hermes_home, "mira")
        try:
            read = {"command": {"action": "snapshot"}}
            saved = await gateway.call(session, tool="hejo_finance", args={"command": dict(SAVE)})
            assert saved["ok"], saved
            rows = (await gateway.call(session, tool="hejo_finance", args=read))["rows"]
            assert any(row.get("merchant") == SAVE["merchant"] for row in rows)
            assert (await other.call(session, tool="hejo_finance", args=read))["ok"] is False  # 총괄이 아닌 직원
        finally:
            gateway.close(), other.close(), listener.close()


# -- 개발(계약 1.9.1절 **개발**, **개발팀장 도구 hejo_devroom**). 개발 작업 서비스는 실제 조립이고 개발 세션(Paseo)만 가짜다 --------
DEV_LIST = {"action": "dev_list"}
DEV_START = {"action": "dev_start", "title": "글자 크기 고치기", "instruction": "설정 창 글자를 키워 주세요"}
DEV_TELL = {"action": "dev_tell", "instruction": "색도 넣어 주세요"}
ORDER = {"op": "order", "title": "글자 크기 고치기", "target": "public", "brief": "설정 창 글자를 키운다"}
PROPOSE = {"op": "propose", "kind": "trial", "title": "시험 과제",
           "data": {"beneficiary": "mira", "task": "글자 크기를 확인해 줘"}}


def lead_texts(env, topic):
    """팀장 대화에 들어간 지시 글."""
    return [r["text"] for r in rows(env, "SELECT text FROM messages WHERE topic_id = ? AND author_kind = 'user' ORDER BY seq",
                                    (topic,))]


@async_test
async def test_head_develops_from_another_process(hermes_home, tmp_path, monkeypatch):
    async with two_processes(hermes_home) as (env, gateway):
        await attached(env, tmp_path)
        _, topic = await stage(env)
        _, session, gate = await ask_head(env, topic, "설정 창 글자가 작아")
        other = Gateway(hermes_home, "mira")
        try:
            for command in (DEV_LIST, DEV_START, DEV_TELL):  # 헤드가 아닌 직원
                assert await other.head(session, **command) == {"ok": False, "error": NOT_ALLOWED}
        finally:
            other.close()
        assert rows(env, "SELECT job_id FROM studio_jobs") == []
        assert await gateway.head(session, **DEV_LIST) == {"ok": True, "rows": []}

        # 작업은 만들어졌는데 답이 끊겼다. '실행하지 않았다'고 알리지 않는다
        relayed = rt_mod.RELAYED_TOOLS["hejo_head"]

        def lose_answer(*call):
            relayed(*call)
            raise RuntimeError("답을 보내지 못함")

        with monkeypatch.context() as patch:
            patch.setitem(rt_mod.RELAYED_TOOLS, "hejo_head", lose_answer)
            assert await gateway.head(session, **DEV_START) == {"ok": False, "error": RelayError(True, "").message}
        (made,) = rows(env, "SELECT topic_id, head_topic_id FROM studio_jobs")
        lead_topic = made["topic_id"]
        assert made["head_topic_id"] == topic

        # 확인할 수 있고, 같은 글의 같은 요청은 처음 결과다
        (listed,) = (await gateway.head(session, **DEV_LIST))["rows"]
        assert (listed["topic_id"], listed["linked"]) == (lead_topic, True)
        started = await gateway.head(session, **DEV_START)
        assert started["ok"], started
        assert (started["rows"][0]["topic_id"], started["rows"][0]["created"]) == (lead_topic, True)
        assert len(rows(env, "SELECT job_id FROM studio_jobs")) == 1
        (first,) = lead_texts(env, lead_topic)
        assert first.endswith(DEV_START["instruction"])

        gate.open()
        await env.idle()
        assert await gateway.head(session, **DEV_TELL) == {"ok": False, "error": NOT_ALLOWED}  # 답이 끝난 대화
        _, session, gate = await ask_head(env, topic, "색도 바꿔 줘")
        told = await gateway.head(session, **DEV_TELL)
        assert told["ok"], told
        assert (told["rows"][0]["topic_id"], told["rows"][0]["reopened"]) == (lead_topic, False)
        assert [text.endswith(DEV_TELL["instruction"]) for text in lead_texts(env, lead_topic)] == [False, True]
        gate.open()
        await env.idle()


@async_test
async def test_lead_works_on_its_own_job_from_another_process(hermes_home, tmp_path, monkeypatch):
    async with two_processes(hermes_home) as (env, gateway):
        service, _ = await attached(env, tmp_path)
        _, topic = await new_topic(env, title="관제실")
        lead_topic = (await start_development(service, topic))["topic_id"]
        await env.idle()
        (row,) = rows(env, "SELECT hermes_session_id FROM topic_sessions WHERE topic_id = ? AND profile = ?", (lead_topic, LEAD))
        session = row["hermes_session_id"]
        lead = Gateway(hermes_home, LEAD)
        try:
            # 팀장이 아닌 직원, 팀장의 다른 대화
            refused = {"ok": False, "error": NO_LEAD_JOB}
            assert await gateway.call(session, tool="hejo_devroom", args=PROPOSE) == refused
            assert await lead.call("sess_unknown", tool="hejo_devroom", args=PROPOSE) == refused
            status = await lead.call(session, tool="hejo_devroom", args={"op": "status"})
            assert status["ok"], status
            assert (status["result"]["title"], status["result"]["proposals"]) == ("글자 크기 고치기", [])
            assert (await lead.call(session, tool="hejo_devroom", args=PROPOSE))["ok"] is True
            status = await lead.call(session, tool="hejo_devroom", args={"op": "status"})
            assert [p["title"] for p in status["result"]["proposals"]] == [PROPOSE["title"]]

            # 발주가 들어갔을 수 있으면 그렇게 알리고 다시 보내지 않는다. 본체가 꺼져 있으면 실행하지 않았다고 알린다
            orders = []

            def lose_answer(*call):
                orders.append(call)
                raise RuntimeError("답을 보내지 못함")

            monkeypatch.setitem(rt_mod.RELAYED_TOOLS, "hejo_devroom", lose_answer)
            unknown = await lead.call(session, tool="hejo_devroom", args=ORDER)
            assert unknown == {"ok": False, "error": RelayError(True, "").message}
            assert orders == [(LEAD, session, ORDER)]
            env.runtime.tool_listener.close()
            not_sent = await lead.call(session, tool="hejo_devroom", args=ORDER)
            assert not_sent == {"ok": False, "error": RelayError(False, "").message}
            assert not_sent != unknown and len(orders) == 1
        finally:
            lead.close()
