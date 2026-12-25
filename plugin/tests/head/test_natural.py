"""헤드 제어 문구 해석(`head.natural`) 시험. 기존 자연어 제어 문구와 겹치지 않는지도 본다."""

from __future__ import annotations

import pytest

from harness import async_test, make_env
from hejo_app.head.natural import HeadCommand, describe, parse
from hejo_app.natural_control import _HIRE, _LEAD, _RENAME, _SET, _TOGGLE, NaturalControl
from seed import Seeder

ASSIGN = [
    "atlas를 헤드로 지정해줘",
    "atlas 헤드로 바꿔줘",
    "헤드를 atlas로 지정해줘",
    "헤드를 atlas로 바꿔줘",
    "atlas를 헤드로 지정해 줘",
    "atlas를 헤드로 지정해주세요.",
    "atlas를 헤드로 좀 지정해줄래?",
    "  헤드를 atlas로 바꿔 주세요!  ",
    "헤드 atlas로 지정 해줘",
    "atlas를 헤드로 지정해",
]
CLEAR = [
    "헤드 해제해줘",
    "헤드 지정 해제해줘",
    "헤드 없애줘",
    "헤드 지정을 해제해 주세요.",
    "헤드를 좀 없애 줘",
    "헤드 해제해",
]
SCOPE_OFF = [
    "mira 헤드 관리 꺼줘",
    "mira를 헤드 관리에서 빼줘",
    "mira 헤드 관리 제외해줘",
    "mira를 헤드 관리 대상에서 빼 주세요.",
    "mira 헤드 관리 좀 꺼 줘",
    "mira의 헤드 관리를 꺼줘",
]
SCOPE_ON = [
    "mira 헤드 관리 켜줘",
    "mira를 헤드 관리에 넣어줘",
    "mira 헤드 관리 포함해줘",
    "mira를 헤드 관리 대상에 넣어 주세요",
    "mira 헤드 관리 켜 줘!",
]
STATUS = [
    "헤드 상태",
    "헤드 상태 알려줘",
    "헤드 기억 상태 보여줘",
    "헤드가 누구야",
    "헤드 누구야",
    "헤드 상태?",
    "지금 헤드가 누구야?",
    "헤드 상태 좀 알려 주세요.",
]
REBUILD = [
    "헤드 기억 다시 만들어줘",
    "헤드 기억 재생성해줘",
    "헤드 기억 전체 다시 만들어줘",
    "헤드 기억을 다시 만들어 주세요.",
    "헤드 기억 전체를 재생성해 줘",
    "헤드 기억 좀 다시 만들어줄래?",
]
NOT_HEAD = [
    "헤드 기억이 뭐야?",
    "헤드폰 추천해줘",
    "atlas를 프로젝트 담당으로 지정해줘",
    "헤드 관리가 뭔지 설명해줘",
    "어제 헤드가 뭐라고 했지",
    "web 도구 켜줘",
    "atlas를 담당으로 지정해줘",
    "리서처 example2 고용해줘",
    "atlas를 헤드로 지정해줘 그리고 web 도구 켜줘",
    "헤드 기억 다시 만들어줘 그리고 요약도 보내줘",
    "mira 헤드 관리 꺼줘 다음에 오늘 일정 알려줘",
    "헤드 상태 알려줘\n그리고 하나 더",
    "Atlas를 헤드로 지정해줘",
    "헤드",
    "",
    "   ",
]


@pytest.mark.parametrize("text", ASSIGN)
def test_assign(text):
    assert parse(text) == HeadCommand("assign", profile="atlas")


@pytest.mark.parametrize("text", CLEAR)
def test_clear(text):
    assert parse(text) == HeadCommand("clear")


@pytest.mark.parametrize("text", SCOPE_OFF)
def test_scope_off(text):
    assert parse(text) == HeadCommand("scope", profile="mira", managed=False)


@pytest.mark.parametrize("text", SCOPE_ON)
def test_scope_on(text):
    assert parse(text) == HeadCommand("scope", profile="mira", managed=True)


@pytest.mark.parametrize("text", STATUS)
def test_status(text):
    assert parse(text) == HeadCommand("status")


@pytest.mark.parametrize("text", REBUILD)
def test_rebuild(text):
    assert parse(text) == HeadCommand("rebuild")


@pytest.mark.parametrize("text", NOT_HEAD)
def test_not_head(text):
    assert parse(text) is None


def test_profile_name_variants():
    assert parse("dev-2를 헤드로 지정해줘") == HeadCommand("assign", profile="dev-2")
    assert parse("my_bot 헤드 관리 꺼줘") == HeadCommand("scope", profile="my_bot", managed=False)
    assert parse("헤드를 a로 바꿔줘") == HeadCommand("assign", profile="a")


def test_long_text_is_none():
    assert parse("헤드 상태 " + "아" * 300) is None


@pytest.mark.parametrize("text", ASSIGN + CLEAR + SCOPE_OFF + SCOPE_ON + STATUS + REBUILD)
def test_head_phrases_do_not_hit_existing_patterns(text):
    # natural_control.handle과 같은 정리 뒤에 기존 정규식에 걸리지 않아야 한다.
    cleaned = text.strip().rstrip("?!。.")
    for pattern in (_SET, _TOGGLE, _HIRE, _RENAME, _LEAD):
        assert pattern.fullmatch(cleaned) is None, (pattern.pattern, text)


@async_test
async def test_head_chat_keeps_only_status_and_rebuild(hermes_home):
    """계약 1.12절 **헤드에게 보낸 글**: 헤드 문구 가운데 상태 조회와 기억 다시 만들기만 남고 나머지는 헤드에게 간다."""
    async with make_env(hermes_home) as env:
        await env.ok(await env.put("/head", {"profile": "mira", "revision": 0}))
        seed = Seeder(env.runtime)
        seed.project("p", "예시", members=[("mira", "Mira", None), ("atlas", "Atlas", None)])
        seed.topic("t", "p", 1, "시험")
        control = NaturalControl()

        async def chat(profile, text):
            return await control.handle(env.runtime.service, "t", profile, text)

        for text in ASSIGN + CLEAR + SCOPE_OFF + SCOPE_ON:
            assert await chat("mira", text) is None, text
            assert await chat("atlas", text), text
        for text in STATUS:
            assert (await chat("mira", text)).startswith("헤드 mira"), text
            assert await chat("mira", text) == await chat("atlas", text), text
        for text in REBUILD:
            for profile in ("mira", "atlas"):
                assert "설정 확인 " in await chat(profile, text), (profile, text)


def test_describe():
    assert describe(HeadCommand("assign", profile="atlas")) == "헤드를 atlas로 지정합니다. 이전 헤드의 헤드 도구는 꺼집니다."
    assert describe(HeadCommand("clear")) == "헤드 지정을 해제합니다. 기억은 지우지 않고 자동 정리와 주입이 멈춥니다."
    assert describe(HeadCommand("scope", profile="mira", managed=False)) == (
        "mira를 헤드 관리에서 뺍니다. 이 직원에게서만 나온 헤드 기억은 지워지고 섞인 주제는 다시 정리됩니다."
    )
    assert describe(HeadCommand("scope", profile="mira", managed=True)) == (
        "mira를 헤드 관리에 넣습니다. 이 직원의 지난 대화가 다시 정리됩니다."
    )
    assert describe(HeadCommand("rebuild")) == "헤드 기억을 대화 원문에서 다시 만듭니다. 사용자가 고친 항목은 그대로 둡니다."
    assert describe(HeadCommand("status")) == ""


def test_parse_then_describe():
    assert describe(parse("헤드를 atlas로 지정해줘")) == "헤드를 atlas로 지정합니다. 이전 헤드의 헤드 도구는 꺼집니다."
    assert describe(parse("mira 헤드 관리 켜줘")) == "mira를 헤드 관리에 넣습니다. 이 직원의 지난 대화가 다시 정리됩니다."


def test_command_is_frozen():
    command = HeadCommand("status")
    with pytest.raises(AttributeError):
        command.kind = "clear"
