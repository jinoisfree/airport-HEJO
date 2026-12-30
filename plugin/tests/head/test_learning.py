"""헤드 학습 알림의 프로필·세션 경계와 공개 목록을 실제 대시보드 경로로 확인한다."""

import importlib
from types import SimpleNamespace
from unittest.mock import Mock

import pytest

from harness import async_test, make_env, new_topic, send
from hejo_app import runtime
from hejo_app.constants import HEAD_GUIDE_MARKER, HEAD_INDEX_MARKER
from hejo_app.head.types import KIND_USER_FACT
from hejo_app.runner import HermesError, Skill
from test_tool_guard_hook import ROOT_NAME, body, plugin_root  # noqa: F401

SKILL = "on_skill_lifecycle"
COMPACT = "post_compaction"
PRIVATE = {"body": "secret-body-marker", "path": "private-path-marker"}


@pytest.fixture
def register(plugin_root, body, monkeypatch):
    adapter = importlib.import_module(ROOT_NAME + ".hejo_app.adapter")
    monkeypatch.setattr(adapter, "tool_home_profile", lambda: "default")

    def load(profile="default", unsupported=()):
        ctx = Mock(profile_name=profile)
        hooks = {}

        def add(name, callback):
            if name in unsupported:
                raise RuntimeError(str(PRIVATE))
            hooks[name] = callback

        ctx.register_hook = Mock(side_effect=add) if unsupported is not None else None
        plugin_root.register(ctx)
        assert ctx.register_skill.called and ctx.register_tool.called
        return hooks

    return load


@pytest.mark.parametrize("unsupported", [None, (SKILL,), (COMPACT,), (SKILL, COMPACT)])
def test_optional_hooks_fail_independently(register, unsupported, caplog):
    hooks = register(unsupported=unsupported)
    activity = {"transform_tool_result", "post_tool_call", "pre_api_request", "pre_llm_call", "on_session_end", "agent_loop_stopped"}
    assert set(hooks) == (set() if unsupported is None else ({SKILL, COMPACT, "pre_tool_call"} | activity) - set(unsupported))
    assert all(marker not in caplog.text for marker in PRIVATE.values())


async def start(env):
    env.fake.toolset_configured["hejo_head"] = True
    await env.ok(await env.put("/head", {"profile": "default", "revision": 0}))
    _, topic = await new_topic(env, members=("default", "atlas"), lead="atlas")
    env.runtime.head.mem.add(kind=KIND_USER_FACT, line="목차의 첫 항목")
    await ask(env, topic, "atlas")
    staff = env.fake.calls_of("run_turn")[-1]["session"]
    first = await ask(env, topic)
    assert HEAD_GUIDE_MARKER in first and HEAD_INDEX_MARKER in first
    return topic, staff, env.fake.calls_of("run_turn")[-1]["session"]


async def ask(env, topic, profile="default"):
    await send(env, topic, "질문", [profile])
    await env.idle()
    return env.fake.calls_of("run_turn")[-1]["context_block"] or ""


@pytest.mark.parametrize("old", [False, True])
@async_test
async def test_compaction_restores_one_full_index(hermes_home, register, old):
    async with make_env(hermes_home) as env:
        topic, staff, session = await start(env)
        notify = register()[COMPACT]
        notify(session_id=staff, old_session_id="")
        register("atlas")[COMPACT](session_id=session)
        assert HEAD_GUIDE_MARKER not in await ask(env, topic)
        notify(session_id="next" if old else session, old_session_id=session if old else "")
        block = await ask(env, topic)
        assert HEAD_GUIDE_MARKER in block and HEAD_INDEX_MARKER in block and "목차의 첫 항목" in block
        assert "변경분:" not in block
        assert HEAD_GUIDE_MARKER not in await ask(env, topic)


@pytest.mark.parametrize("broken", [False, True])
@async_test
async def test_compaction_also_reaches_the_leads_reading(hermes_home, register, monkeypatch, caplog, broken):
    """AC-3: 어느 직원의 압축이든 개발팀장의 읽은 곳을 비우는 쪽에 알린다. 그쪽이 실패해도 헤드의 처리는 전과 같고 까닭의 글은 남지 않는다."""
    async with make_env(hermes_home) as env:
        topic, staff, session = await start(env)
        assert env.runtime.head.learning.lead is None                          # 개발실이 없으면 알릴 곳도 없다
        told = []

        def lead(*args):
            assert not env.runtime.store.conn.in_transaction                   # 다른 연결로 쓴다
            told.append(args)
            if broken:
                raise RuntimeError(str(PRIVATE))

        env.runtime.head.learning.lead = lead
        with monkeypatch.context() as patch:                                   # atlas의 홈에서 도는 프로세스
            patch.setattr(importlib.import_module(ROOT_NAME + ".hejo_app.adapter"), "tool_home_profile", lambda: "atlas")
            register("atlas")[COMPACT](session_id=staff, old_session_id="before")
        assert told == [("atlas", staff, "before")]
        assert HEAD_GUIDE_MARKER not in await ask(env, topic)                  # 다른 직원의 압축은 헤드의 안내를 되돌리지 않는다
        register()[COMPACT](session_id=session)
        assert told[1][:2] == ("default", session)
        block = await ask(env, topic)
        assert HEAD_GUIDE_MARKER in block and HEAD_INDEX_MARKER in block
        assert all(marker not in caplog.text for marker in PRIVATE.values())
        assert ("RuntimeError" in caplog.text) is broken


@async_test
async def test_compaction_before_started(hermes_home, register):
    async with make_env(hermes_home) as env:
        topic, _, session = await start(env)
        head = env.runtime.head
        sid = head.mem.session_for(topic, "default").topic_session_id
        head.reset_session(sid)
        _, plan = head.delivery_block(sid, "default", "질문", None)
        register()[COMPACT](session_id=session)
        head.delivered(sid, plan)
        assert HEAD_GUIDE_MARKER in await ask(env, topic)


@async_test
async def test_missing_body_and_wrong_active_home_are_ignored(hermes_home, register, body, monkeypatch, caplog):
    notify = register()[SKILL]
    async with make_env(hermes_home) as env:
        _, _, session = await start(env)
        args = dict(session_id=session, action="created", skill_name="sample")
        env.fake.list_skills = Mock(return_value=[Skill("sample")])
        body.close()
        notify(**args)
        assert caplog.text == ""  # 본체가 꺼져 있으면 알릴 곳이 없을 뿐이다
        body.start()
        with monkeypatch.context() as patch:
            adapter = importlib.import_module(ROOT_NAME + ".hejo_app.adapter")
            patch.setattr(adapter, "tool_home_profile", lambda: "atlas")
            register()[SKILL](**args)
        assert not (await env.ok(await env.get("/head/skills")))["items"][0]["is_new"]
        notify(**args)
        assert (await env.ok(await env.get("/head/skills")))["items"][0]["is_new"]


@async_test
async def test_skill_source_public_fields_and_restart(hermes_home, register, caplog):
    notify = register()[SKILL]
    notice = dict(skill_name="sample", action="created", **PRIVATE)
    notify(session_id="missing", **notice)
    assert runtime.current_learning() is None
    listed = [SimpleNamespace(name="sample", description="요령", enabled=False, **PRIVATE), Skill("extra")]
    expected = {"items": [{"name": "sample", "description": "요령", "is_new": False},
                          {"name": "extra", "description": "", "is_new": False}]}
    async with make_env(hermes_home) as env:
        topic, staff, session = await start(env)
        env.fake.list_skills = Mock(return_value=listed)
        register("atlas")[SKILL](session_id=session, **notice)
        for unknown in (None, "", staff, "unknown"):
            notify(session_id=unknown, **notice)
        notify(session_id=session, skill_name="sample", action="deleted")
        assert await env.ok(await env.get("/head/skills")) == expected
        notify(session_id=session, **notice)
        notify(session_id=session, skill_name="extra", action="updated")
        assert await env.ok(await env.get("/head/skills")) == {
            "items": [dict(item, is_new=True) for item in expected["items"]]}
        assert env.runtime.head.learning.skills(env.fake, "atlas") == expected
        await ask(env, topic)
        await ask(env, topic, "atlas")
        env.fake.list_skills.side_effect = HermesError(str(PRIVATE))
        response = await env.get("/head/skills")
        assert response.status_code == 502
        events = [r["data"] for r in env.runtime.store.all("SELECT data FROM events")]
        for marker in PRIVATE.values():
            assert marker not in str((response.text, events, caplog.text, env.fake.calls_of("run_turn")))
    runtime.reset()
    async with make_env(hermes_home) as env:
        env.fake.list_skills = Mock(return_value=listed)
        assert await env.ok(await env.get("/head/skills")) == expected
        notify(session_id=session, **notice)
        assert (await env.ok(await env.get("/head/skills")))["items"][0]["is_new"]
