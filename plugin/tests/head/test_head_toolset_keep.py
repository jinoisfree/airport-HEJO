"""헤드 툴셋 유지(계약 6절 **헤드 툴셋 되살리기**·**직원 툴셋·스킬 켜기**, 1.12절, 12절 `head_tool_required`).

헤드는 `default`가 아닌 프로필이다. 판정은 응답의 `tool` 값이 아니라 대역의 그 프로필 상태와 `set_toolset` 기록으로 한다.
임시 HERMES_HOME과 가짜 Hermes만 쓴다."""

import asyncio
import re
import threading

import pytest

from fake_hermes import example
from harness import async_test, make_env
from hejo_app import errors
from hejo_app.constants import HEAD_TOOLSET
from hejo_app.natural_control import NaturalControl
from hejo_app.runner import HermesError
from seed import Seeder

HEAD = "mira"
OTHER = "atlas"
REFUSAL = errors.head_tool_required(HEAD).message
OFF_PATH = "/agents/{}/toolsets/" + HEAD_TOOLSET


def writes(env, name=HEAD_TOOLSET):
    return [(c["profile"], c["enabled"]) for c in env.fake.calls_of("set_toolset") if c["name"] == name]


def is_on(env, profile, name=HEAD_TOOLSET):
    return name in env.fake.profile_toolsets.get(profile, set())


def clear_calls(env):
    env.fake.calls.clear()


async def assign(env, profile):
    revision = env.runtime.head.mem.state().revision
    view = await env.ok(await env.put("/head", {"profile": profile, "revision": revision}))
    assert view["profile"] == profile
    return view


async def assign_head_then_turn_off(env, profile=HEAD):
    env.fake.toolset_configured[HEAD_TOOLSET] = True
    await assign(env, profile)
    assert is_on(env, profile)
    env.fake.profile_toolsets[profile].discard(HEAD_TOOLSET)
    clear_calls(env)


async def run_startup(env, monkeypatch):
    """런타임 시작 진입점(`ensure_background`)이 예약한 시작 작업을 끝까지 기다린다."""
    monkeypatch.delenv("HEJO_FINANCE_PORT", raising=False)
    rt = env.runtime
    rt.auto_poll = True
    rt.ensure_background()
    task = rt.secure_toolset_task
    assert task is not None
    await task


def chat_for(env, profile):
    seed = Seeder(env.runtime)
    seed.project("p", "예시", members=[(profile, profile, None)])
    seed.topic("t", "p", 1, "시험")
    control = NaturalControl()

    async def chat(text):
        return await control.handle(env.runtime.service, "t", profile, text)

    return chat


def confirm_of(reply):
    return re.search(r"설정 확인 [0-9]{6}", reply)[0]


# -- AC1·AC2: 시작과 GET /head에서 되살리기 ------------------------------------------------------------------------------
@async_test
async def test_startup_then_get_head_turn_head_tool_back_on(hermes_home, monkeypatch):
    async with make_env(hermes_home) as env:
        await assign_head_then_turn_off(env)
        await run_startup(env, monkeypatch)
        # GET /head 전에 시작 작업만으로 켜졌다.
        assert is_on(env, HEAD)
        assert writes(env) == [(HEAD, True)]

        env.fake.profile_toolsets[HEAD].discard(HEAD_TOOLSET)
        clear_calls(env)
        response = await env.get("/head")
        assert response.status_code == 200
        assert response.json()["profile"] == HEAD
        assert is_on(env, HEAD)
        assert writes(env) == [(HEAD, True)]


@async_test
async def test_already_on_is_not_written_again(hermes_home, monkeypatch):
    """AC2b: 이미 켜져 있으면 시작과 GET /head 모두 쓰지 않는다."""
    async with make_env(hermes_home) as env:
        env.fake.toolset_configured[HEAD_TOOLSET] = True
        await assign(env, HEAD)
        clear_calls(env)
        await run_startup(env, monkeypatch)
        await env.ok(await env.get("/head"))
        assert writes(env) == []
        assert is_on(env, HEAD)


@async_test
async def test_status_chat_and_same_profile_put_do_not_restore(hermes_home):
    """AC2c: 채팅 `헤드 상태`와 지정이 바뀌지 않는 PUT /head의 응답은 툴셋을 쓰지 않는다."""
    async with make_env(hermes_home) as env:
        await assign_head_then_turn_off(env)
        chat = chat_for(env, OTHER)
        reply = await chat("헤드 상태")
        assert reply.startswith(f"헤드 {HEAD}")
        view = await assign(env, HEAD)
        assert view["profile"] == HEAD
        assert writes(env) == []
        assert not is_on(env, HEAD)


# -- AC3: 건너뛰기 -------------------------------------------------------------------------------------------------------
@pytest.mark.parametrize("case", ["unassigned", "unlisted", "unsupported"])
@async_test
async def test_skip_cases_write_nothing(hermes_home, monkeypatch, case):
    async with make_env(hermes_home) as env:
        if case == "unlisted":
            env.fake.toolset_configured.pop(HEAD_TOOLSET, None)
            await assign(env, HEAD)
        elif case == "unsupported":
            env.fake.toolsets_unsupported = True
            await assign(env, HEAD)
        clear_calls(env)
        await run_startup(env, monkeypatch)
        response = await env.get("/head")
        assert response.status_code == 200
        assert response.json()["profile"] == ("" if case == "unassigned" else HEAD)
        assert writes(env) == []


# -- AC4: 켜기 실패 ------------------------------------------------------------------------------------------------------
@async_test
async def test_restore_failure_keeps_assignment_and_secure_input(hermes_home, monkeypatch):
    async with make_env(hermes_home) as env:
        env.fake.toolset_configured["hejo_secure_input"] = True
        await assign_head_then_turn_off(env)
        env.fake.profile_toolsets[HEAD].discard("hejo_secure_input")
        change = env.fake.set_toolset
        attempts = []

        def fail_head_tool(profile, name, enabled):
            if name == HEAD_TOOLSET and enabled:
                attempts.append(profile)
                raise HermesError("켜기 실패")
            change(profile, name, enabled)

        monkeypatch.setattr(env.fake, "set_toolset", fail_head_tool)
        response = await env.get("/head")
        assert response.status_code == 200
        assert response.json()["profile"] == HEAD
        assert env.runtime.head.scope.head() == HEAD
        assert attempts == [HEAD]

        await run_startup(env, monkeypatch)
        assert attempts == [HEAD, HEAD]
        assert writes(env, "hejo_secure_input") == [(HEAD, True)]
        assert is_on(env, HEAD, "hejo_secure_input")
        assert not is_on(env, HEAD)
        assert env.runtime.head.scope.head() == HEAD


# -- AC5: 헤드의 hejo_head 끄기 거절 -------------------------------------------------------------------------------------
@async_test
async def test_turning_off_head_tool_of_head_is_refused(hermes_home):
    async with make_env(hermes_home) as env:
        env.fake.toolset_configured[HEAD_TOOLSET] = True
        env.fake.profile_toolsets.setdefault(OTHER, set()).add(HEAD_TOOLSET)
        env.fake.profile_toolsets.setdefault(HEAD, set()).add("web")
        await assign(env, HEAD)
        clear_calls(env)

        refused = await env.put(OFF_PATH.format(HEAD), {"enabled": False})
        assert refused.status_code == 409
        expected = example("plugin/agent-toolset-put-head-tool-required.json")
        assert refused.status_code == expected["status"]
        body = refused.json()
        assert body["error"]["code"] == "head_tool_required"
        assert body["error"]["details"]["profile"] == HEAD
        shape = expected["response"]
        assert body == {"error": {**shape["error"], "details": {"profile": HEAD}}}
        assert is_on(env, HEAD)
        assert writes(env) == []
        assert env.runtime.head.scope.head() == HEAD

        other = await env.ok(await env.put(OFF_PATH.format(OTHER), {"enabled": False}))
        assert other["enabled"] is False and not is_on(env, OTHER)
        on = await env.ok(await env.put(OFF_PATH.format(HEAD), {"enabled": True}))
        assert on["enabled"] is True and is_on(env, HEAD)
        web = await env.ok(await env.put(f"/agents/{HEAD}/toolsets/web", {"enabled": False}))
        assert web["enabled"] is False and not is_on(env, HEAD, "web")
        assert writes(env) == [(OTHER, False), (HEAD, True)]


# -- AC6: 채팅 관리 ------------------------------------------------------------------------------------------------------
@pytest.mark.parametrize("already_off", [False, True])
@async_test
async def test_chat_refuses_head_tool_off_without_confirmation(hermes_home, already_off):
    async with make_env(hermes_home) as env:
        env.fake.toolset_configured[HEAD_TOOLSET] = True
        await assign(env, HEAD)
        if already_off:
            env.fake.profile_toolsets[HEAD].discard(HEAD_TOOLSET)
        clear_calls(env)
        chat = chat_for(env, HEAD)
        reply = await chat(f"도구 {HEAD_TOOLSET} 꺼줘")
        assert reply == REFUSAL
        assert "설정 확인" not in reply
        for number in ("000000", "123456", "999999"):
            assert "만료" in await chat(f"설정 확인 {number}")
        assert writes(env) == []
        assert is_on(env, HEAD) is not already_off
        assert env.runtime.head.scope.head() == HEAD


@async_test
async def test_chat_confirm_after_target_became_head_is_refused_in_apply(hermes_home, monkeypatch):
    """AC6(b): 확인번호를 받은 뒤 대상이 헤드가 되면 적용 단계(`put_tool`)에서 같은 문구로 거절한다."""
    async with make_env(hermes_home) as env:
        env.fake.toolset_configured[HEAD_TOOLSET] = True
        env.fake.profile_toolsets.setdefault(HEAD, set()).add(HEAD_TOOLSET)
        chat = chat_for(env, HEAD)
        number = confirm_of(await chat(f"도구 {HEAD_TOOLSET} 꺼줘"))
        await assign(env, HEAD)
        assert is_on(env, HEAD)
        desk = env.runtime.service.head_desk
        put_tool = desk.put_tool
        guarded = []

        async def spy(profile, enabled, write):
            guarded.append((profile, enabled))
            return await put_tool(profile, enabled, write)

        monkeypatch.setattr(desk, "put_tool", spy)
        clear_calls(env)
        assert await chat(number) == REFUSAL
        assert guarded == [(HEAD, False)]
        assert is_on(env, HEAD)
        assert (HEAD, False) not in writes(env)


@async_test
async def test_chat_other_api_errors_keep_general_reply(hermes_home, monkeypatch):
    """AC6(c): 다른 ApiError는 기존 일반 문구다."""
    async with make_env(hermes_home) as env:
        env.fake.toolset_configured[HEAD_TOOLSET] = True
        await assign(env, OTHER)  # 헤드가 아닌 HEAD 프로필의 hejo_head 끄기
        env.fake.profile_toolsets.setdefault(HEAD, set()).add(HEAD_TOOLSET)
        chat = chat_for(env, HEAD)
        number = confirm_of(await chat(f"도구 {HEAD_TOOLSET} 꺼줘"))

        def fail(profile, name, enabled):
            raise HermesError("쓰기 실패")

        monkeypatch.setattr(env.fake, "set_toolset", fail)
        reply = await chat(number)
        assert reply == "설정 처리 결과를 확인하지 못했습니다 (hermes_error). 현재 값을 다시 조회해 주세요."


# -- AC7: 지정 교체·해제는 이전 헤드의 것을 끈다 ------------------------------------------------------------------------------
@async_test
async def test_replace_and_release_turn_previous_head_tool_off(hermes_home):
    async with make_env(hermes_home) as env:
        env.fake.toolset_configured[HEAD_TOOLSET] = True
        await assign(env, OTHER)
        clear_calls(env)
        await assign(env, HEAD)
        assert writes(env) == [(HEAD, True), (OTHER, False)]
        assert not is_on(env, OTHER) and is_on(env, HEAD)
        clear_calls(env)
        await assign(env, "")
        assert writes(env) == [(HEAD, False)]
        assert not is_on(env, HEAD)


# -- AC8: 헤드 지정과 끄기 요청의 순서 ---------------------------------------------------------------------------------------
@async_test
async def test_off_request_during_assignment_waits_and_is_refused(hermes_home, monkeypatch):
    async with make_env(hermes_home) as env:
        env.fake.toolset_configured[HEAD_TOOLSET] = True
        change = env.fake.set_toolset
        reached, release = threading.Event(), threading.Event()

        def hold_after_enable(profile, name, enabled):
            change(profile, name, enabled)
            if (profile, name, enabled) == (HEAD, HEAD_TOOLSET, True) and not reached.is_set():
                reached.set()  # 새 헤드의 hejo_head를 켠 직후, 지정 저장 전에 멈춘다
                assert release.wait(5)

        monkeypatch.setattr(env.fake, "set_toolset", hold_after_enable)
        lock = env.runtime.service.head_desk._assignment_lock
        assignment = asyncio.create_task(env.put("/head", {"profile": HEAD, "revision": 0}))
        off = None
        try:
            assert await asyncio.to_thread(reached.wait, 5)
            off = asyncio.create_task(env.put(OFF_PATH.format(HEAD), {"enabled": False}))
            # 끄기 요청이 끝났거나(잠금이 없으면) 지정 잠금을 기다리기 시작할 때까지 돌린다.
            for _ in range(500):
                if off.done() or getattr(lock, "_waiters", None):
                    break
                await asyncio.sleep(0.01)
        finally:
            release.set()
        assigned = await env.ok(await assignment)
        refused = await off
        assert assigned["profile"] == HEAD
        assert refused.status_code == 409
        assert refused.json()["error"]["code"] == "head_tool_required"
        assert env.runtime.head.scope.head() == HEAD
        assert is_on(env, HEAD)
        assert (HEAD, False) not in writes(env)


@async_test
async def test_off_before_assignment_ends_on(hermes_home):
    async with make_env(hermes_home) as env:
        env.fake.toolset_configured[HEAD_TOOLSET] = True
        env.fake.profile_toolsets.setdefault(HEAD, set()).add(HEAD_TOOLSET)
        off = await env.ok(await env.put(OFF_PATH.format(HEAD), {"enabled": False}))
        assert off["enabled"] is False
        await assign(env, HEAD)
        assert env.runtime.head.scope.head() == HEAD
        assert is_on(env, HEAD)
        assert writes(env) == [(HEAD, False), (HEAD, True)]
