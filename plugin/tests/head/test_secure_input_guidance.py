"""헤드 보안 입력 안내와 툴셋 전환. 임시 DB와 가짜 Hermes만 쓴다."""

import asyncio

import pytest

from harness import async_test, make_env, new_topic, send
from hejo_app import errors
from hejo_app.constants import HEAD_GUIDE_MARKER, HEAD_RELAY_MARKER
from hejo_app.head import secure_input_tool
from hejo_app.runner import HermesError

from .test_acceptance_delegation import HEAD, delegate, stage, turns
from .test_head_toolset_keep import startup_task

# 간접 호출(tool_call)에서 형식 확인이 탭 확인과 보안 입력 사이에 끼지 않게 하는 안내(AC-08).
BRIDGE_ORDER = ("이 도구를 tool_call로 불러야 하면 형식 확인(tool_search·tool_describe)은 작업 탭 확인 전에 끝내고, "
                "확인 성공 직후에는 tool_call로 이 도구 하나만 호출하세요.")


@async_test
async def test_secure_guidance_on_first_and_later_head_answers_only(hermes_home):
    async with make_env(hermes_home) as env:
        project, topic = await stage(env)
        await send(env, topic, "로그인 준비", [HEAD])
        await env.idle()
        await delegate(env, topic, project, instruction="일정을 확인해 줘")
        await env.idle()
        first, later, report = turns(env, HEAD)
        assert HEAD_GUIDE_MARKER in first["context_block"]
        assert first["session"] == later["session"]
        assert HEAD_GUIDE_MARKER not in later["context_block"]
        for turn in (first, later):
            block = turn["context_block"]
            assert "browser_vault" in block and "사용자가 헤드 대화창에서 허용" in block
            assert "결제 실행 승인을 대신하지 않습니다" in block
            assert "Hermes 브라우저 도구로 작업하세요" in block
            assert "failed가 오면 내부 코드를 노출하지 말고 필요한 도움과 화면을 연결하지 못한 사실을 알린 뒤 중지" in block
            assert "입력 결과 불명(unconfirmed)으로 바꾸지 마세요" in block
            assert block.count(secure_input_tool.INPUT_GUIDANCE) == 1
        for text in (first["context_block"], later["context_block"], secure_input_tool.TOOL_SCHEMA["description"]):
            assert "OTP·인증번호·결제 비밀번호를 채팅으로 묻거나 받지 마세요" in text
            assert "작업 탭을 확인한 직후 mode=screen을 단독으로 요청하세요" in text
            assert "hejo_browser를 사용하지 마세요" in text and "같은 탭" in text
            assert "공유 탭에서 결제를 실행하기 전에" not in text
            assert "실패만 보고 원인이나 주문 여부를 단정하지 마세요" in text
            assert "현재 원 전달의 사용자 원문 전체가 앞뒤 공백을 제외하고 정확히" in text
            assert "‘기존 문자 카드 사용’일 때만 mode=text" in text
            assert "‘기존 숫자판 카드 사용’일 때만 mode=keypad" in text
            assert "입력 칸을 눌러 커서를" in text and "화면 숫자판을 여세요" in text
            assert "label에는 값 없이" in text and "다시 읽지 마세요" in text
            assert "entered일 때만 다음 단계로 진행" in text
            assert 'f = cdp("Page.getFrameTree")["frameTree"]["frame"]\nprint("HEJO_TAB", f["id"], f["loaderId"])' in text
            assert "browser_exec" in text and "성공 직후 다른 도구 없이" in text
            assert BRIDGE_ORDER in secure_input_tool.INPUT_GUIDANCE and BRIDGE_ORDER in text
            assert "실패·취소·만료·결과 불명 뒤에는 다른 방식으로 대체하거나 자동으로 재요청하지 마세요" in text
            assert "unconfirmed" in text and "다시 보내지 마세요" in text
            assert "로그인 상태나 해당 주문 접수·완료 표시를 별도로 확인" in text
            assert "로그인·주문·결제를 반복하지 마세요" in text and "결제 승인을 대신하지 않습니다" in text
            assert "사용자가 새로 지시한 경우에만" in text and "한 번 더 요청" not in text
        assert report["text"].startswith(HEAD_RELAY_MARKER)
        staff, = turns(env, "atlas")
        for turn in (staff, report):
            assert "hejo_browser" not in (turn["context_block"] or "")
            assert "hejo_secure_input" not in (turn["context_block"] or "")
            assert "mode=keypad" not in (turn["context_block"] or "")
            assert "HEJO_TAB" not in (turn["context_block"] or "")


def _contract_auth_sentences():
    """계약 9.7절 5번 단락의 '다음 문장을 글자 그대로 넣는다:' 뒤 큰따옴표 문장들."""
    import re

    from harness import REPO_ROOT

    text = (REPO_ROOT / "docs" / "api-contract.md").read_text(encoding="utf-8")
    line, = [row for row in text.splitlines() if "브라우저 안내에는 다음 문장을 글자 그대로 넣는다:" in row]
    quoted = line.split("브라우저 안내에는 다음 문장을 글자 그대로 넣는다:", 1)[1].split("있는 것만 이 순서로", 1)[0]
    return re.findall(r'"([^"]+)"', quoted)


def test_auth_guidance_equals_contract_text_verbatim():
    """AC-UA-17: 안내 문장 여덟 개가 계약 9.7절과 글자·순서 그대로이고 헤드 브라우저 안내와 도구 설명에 들어 있다."""
    sentences = _contract_auth_sentences()
    assert len(sentences) == 8
    assert list(secure_input_tool.AUTH_GUIDANCE) == sentences
    for sentence in sentences:
        assert sentence in secure_input_tool.INPUT_GUIDANCE
        assert sentence in secure_input_tool.TOOL_SCHEMA["description"]
    joined = " ".join(sentences)
    assert joined in secure_input_tool.INPUT_GUIDANCE


@async_test
async def test_auth_guidance_reaches_head_browser_block(hermes_home):
    async with make_env(hermes_home) as env:
        _, topic = await stage(env)
        await send(env, topic, "로그인 준비", [HEAD])
        await env.idle()
        first, *_ = turns(env, HEAD)
        for sentence in _contract_auth_sentences():
            assert sentence in first["context_block"]


def transitions(env, tool="hejo_secure_input"):
    return [(c["profile"], c["enabled"]) for c in env.fake.calls_of("set_toolset") if c["name"] == tool]


@async_test
async def test_assignment_same_conflict_and_release(hermes_home):
    async with make_env(hermes_home) as env:
        env.fake.toolset_configured.update(hejo_head=True, hejo_secure_input=True)
        await env.ok(await env.put("/head", {"profile": "atlas", "revision": 0}))
        await env.ok(await env.put("/head", {"profile": "atlas", "revision": 1}))
        stale = await env.put("/head", {"profile": "mira", "revision": 1})
        assert (stale.status_code, stale.json()["error"]["code"]) == (409, "revision_conflict")
        await env.ok(await env.put("/head", {"profile": "mira", "revision": 2}))
        released = await env.ok(await env.put("/head", {"profile": "", "revision": 3}))
        assert released["profile"] == ""
        assert transitions(env) == [("atlas", True), ("mira", True), ("atlas", False), ("mira", False)]
        assert all("hejo_secure_input" not in enabled for enabled in env.fake.profile_toolsets.values())


@pytest.mark.parametrize("failure", ["disable", "save"])
@async_test
async def test_assignment_failure_reverts_without_moving_secure_input(hermes_home, monkeypatch, failure):
    async with make_env(hermes_home) as env:
        env.fake.toolset_configured.update(hejo_head=True, hejo_secure_input=True)
        await env.ok(await env.put("/head", {"profile": "atlas", "revision": 0}))
        change = env.fake.set_toolset

        def fail_disable(profile, name, enabled):
            if (profile, name, enabled) == ("atlas", "hejo_head", False):
                raise HermesError("지정 해제 실패")
            change(profile, name, enabled)

        def fail_save(profile, memory_profile):
            raise errors.revision_conflict(2)

        if failure == "disable":
            monkeypatch.setattr(env.fake, "set_toolset", fail_disable)
            expected = (502, "hermes_error")
        else:
            monkeypatch.setattr(env.runtime.head.scope, "assign", fail_save)
            expected = (409, "revision_conflict")
        failed = await env.put("/head", {"profile": "mira", "revision": 1})
        assert (failed.status_code, failed.json()["error"]["code"]) == expected
        assert env.runtime.head.scope.head() == "atlas"
        assert "hejo_head" in env.fake.profile_toolsets["atlas"]
        assert "hejo_head" not in env.fake.profile_toolsets["mira"]
        assert transitions(env, "hejo_head").count(("mira", False)) == 1
        assert transitions(env) == [("atlas", True)]


@async_test
async def test_unregistered_then_failed_secure_switch_keeps_assignment(hermes_home, monkeypatch):
    async with make_env(hermes_home) as env:
        env.fake.toolset_configured["hejo_head"] = True
        first = await env.ok(await env.put("/head", {"profile": "atlas", "revision": 0}))
        assert first["profile"] == "atlas" and transitions(env) == []
        _, topic = await new_topic(env, members=("mira", "atlas"), lead="mira")
        await send(env, topic, "인증 준비", ["atlas"])
        await env.idle()
        session = env.fake.calls_of("run_turn")[-1]["session"]
        assert env.runtime.head.mem.head_session("atlas", session) is not None
        env.fake.toolset_configured["hejo_secure_input"] = True
        await env.runtime.service.head_desk.sync_head_toolsets()
        change = env.fake.set_toolset
        attempts = []

        def fail_secure(profile, name, enabled):
            if name == "hejo_secure_input":
                attempts.append((profile, enabled))
                raise HermesError("보안 입력 변경 실패")
            change(profile, name, enabled)

        monkeypatch.setattr(env.fake, "set_toolset", fail_secure)
        second = await env.ok(await env.put("/head", {"profile": "mira", "revision": 1}))
        assert second["profile"] == "mira"
        assert attempts == [("mira", True), ("atlas", False)]
        assert "hejo_secure_input" in env.fake.profile_toolsets["atlas"]
        result = secure_input_tool.handle(env.runtime.service, "atlas", session, {"mode": "text", "label": "인증"},
                                          binding=("A" * 32, "B" * 32),
                                          delivery_id=env.fake.calls_of("run_turn")[-1]["delivery_id"], live=lambda: True,
                                          cdp_url_for=lambda _: pytest.fail("옛 헤드의 브라우저 조회"))
        assert result == '{"status":"failed"}'


@pytest.mark.parametrize("profile", ["mira", ""])
@async_test
async def test_startup_overlap_does_not_reenable_old_head(hermes_home, monkeypatch, profile):
    monkeypatch.delenv("HEJO_FINANCE_PORT", raising=False)
    async with make_env(hermes_home) as env:
        rt = env.runtime
        rt.head.scope.assign("atlas", "")
        env.fake.toolset_configured.update(hejo_head=True, hejo_secure_input=True)
        listed, resume = asyncio.Event(), asyncio.Event()
        toolsets = rt.service._toolsets

        async def pause_first_listing(target):
            snapshot = await toolsets(target)
            if target == "atlas" and not listed.is_set():
                listed.set()
                await resume.wait()
            return snapshot

        monkeypatch.setattr(rt.service, "_toolsets", pause_first_listing)
        rt.auto_poll = True
        rt.ensure_background()
        startup = startup_task(rt)
        try:
            await asyncio.wait_for(listed.wait(), 2)
            pending = asyncio.create_task(env.put("/head", {"profile": profile, "revision": 1}))
            # 시작 작업이 옛 프로필의 목록을 읽은 채 멈춘 사이에 변경 요청을 실행한다.
            await asyncio.wait({pending}, timeout=0.1)
        finally:
            resume.set()
        await startup
        assert (await env.ok(await pending))["profile"] == profile
        expected = [("atlas", True)]
        if profile:
            expected.append(("mira", True))
        assert transitions(env) == [*expected, ("atlas", False)]
        assert "hejo_secure_input" not in env.fake.profile_toolsets["atlas"]
        assert ("hejo_secure_input" in env.fake.profile_toolsets.get("mira", set())) == bool(profile)
    assert rt.tasks == []
