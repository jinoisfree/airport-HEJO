"""가짜 Hermes와 실제 서비스에서 사용자 문장부터 저장 후 조회까지 확인한다."""

import asyncio
import re
from types import SimpleNamespace

import pytest

from harness import async_test, make_env, messages, new_topic
from hejo_app import natural_control
from hejo_app.natural_control import NaturalControl
from seed import Seeder


def _chat(env):
    seed = Seeder(env.runtime)
    seed.project("p", "예시", members=[("atlas", "Atlas", None)])
    seed.topic("t", "p", 1, "시험")
    control = NaturalControl()

    async def chat(text, topic="t", profile="atlas"):
        return await control.handle(env.runtime.service, topic, profile, text)

    return chat


def _confirm(reply):
    return re.search(r"설정 확인 [0-9]{6}", reply)[0]


HEAD = "mira"
OTHER = "atlas"
REBUILD = "헤드 기억 다시 만들어줘"
EXPIRED = "확인번호가 다르거나 만료되었습니다. 변경을 다시 요청해 주세요."
NOTHING_WAITING = "대기 중인 설정 변경이 없습니다."
WRITES = {"set_toolset", "set_skill", "set_model", "update_config"}
# 헤드에게는 넘어가고(None) 다른 직원에게는 예전처럼 답하는 글과 그 답의 일부.
LEFT_TO_HEAD = [
    ("nova를 헤드로 지정해줘", "헤드를 nova로 지정합니다."),
    ("헤드 해제해줘", "헤드 지정을 해제합니다."),
    ("nova 헤드 관리 꺼줘", "nova를 헤드 관리에서 뺍니다."),
    ("nova 헤드 관리 켜줘", "이미 그 상태입니다."),
    ("mira 헤드 관리 꺼줘", "헤드 자신은 헤드 관리에서 뺄 수 없습니다."),
    ("기본 모델을 model-example-2로 바꿔 줘", "2분 안에 ‘설정 확인 "),
    ("이 주제에서만 추론을 중간으로 바꿔줘", "2분 안에 ‘설정 확인 "),
    ("추론 높게 해줘", "변경 범위를 지정해 주세요."),
    ("승인 꺼줘", "승인 해제는 앱에서 직접 확인해 주세요."),
    ("이 주제 승인 해제해줘", "승인 해제는 앱에서 직접 확인해 주세요."),
    ("브라우저 켜줘", "도구 browser 끔 → 켬"),
    ("browser 도구 꺼줘", "이미 요청한 값입니다."),
    ("스킬 arxiv 켜줘", "스킬 arxiv 끔 → 켬"),
    ("도구 unknown 켜줘", "목록에서 정확한 이름 하나를 골라 주세요."),
    ("리서처 example2 고용해줘", "example2 프로필을 새로 만들어 배치합니다."),
    ("주제 제목을 새이름으로 바꿔줘", "주제 제목 시험 → 새이름"),
    ("프로젝트 이름을 새이름으로 바꿔줘", "프로젝트 이름 예시 → 새이름"),
    ("atlas를 담당자로 지정해줘","프로젝트 담당 "),
    ("지금 설정 알려줘", "이 주제 모델 "),
    ("승인 설정 알려줘", "이 주제 모델 "),
    ("직원 목록 알려줘", "nova"),
    ("도구와 스킬 목록 보여줘", "스킬 "),
    ("프로젝트 정보", "예시 · 담당 "),
    ("채팅 관리 도움말", "직원 목록 · 고용 템플릿"),
]


async def _assign(env, profile):
    revision = env.runtime.head.mem.state().revision
    view = await env.ok(await env.put("/head", {"profile": profile, "revision": revision}))
    assert view["profile"] == profile
    env.fake.calls.clear()


def _wrote(env):
    return [call for call in env.fake.calls if call[0] in WRITES]


def _rebuilds(env):
    return env.runtime.store.scalar("SELECT COUNT(*) FROM head_jobs WHERE kind = 'rebuild'")


@pytest.mark.parametrize("text,old_reply", LEFT_TO_HEAD)
@async_test
async def test_head_gets_management_text_and_others_keep_old_reply(hermes_home, text, old_reply):
    """계약 1.12절 **헤드에게 보낸 글**: 넘기는 글은 번호를 만들지도, 기다리던 번호를 지우지도 않는다."""
    async with make_env(hermes_home) as env:
        chat = _chat(env)
        await _assign(env, HEAD)
        assert await chat(text, profile=HEAD) is None
        assert await chat("설정 취소", profile=HEAD) is None  # 번호를 만들지 않았다
        rebuild = _confirm(await chat(REBUILD, profile=HEAD))
        assert await chat(text, profile=HEAD) is None
        assert not _wrote(env)
        assert "시작했습니다" in await chat(rebuild, profile=HEAD)  # 기다리던 번호가 그대로 남았다

        reply = await chat(text, profile=OTHER)
        assert old_reply in reply
        waiting = "‘설정 확인 " in reply and "이미 요청한 값" not in reply
        assert await chat("설정 취소", profile=OTHER) == ("설정 변경을 취소했습니다." if waiting else NOTHING_WAITING)


@async_test
async def test_head_cancel_only_with_waiting_number(hermes_home):
    async with make_env(hermes_home) as env:
        chat = _chat(env)
        await _assign(env, HEAD)
        assert await chat("설정 취소", profile=HEAD) is None
        number = _confirm(await chat(REBUILD, profile=HEAD))
        assert await chat("설정 취소", profile=HEAD) == "설정 변경을 취소했습니다."
        assert await chat("설정 취소", profile=HEAD) is None
        assert await chat(number, profile=HEAD) == EXPIRED
        assert _rebuilds(env) == 0
        assert await chat("설정 취소", profile=OTHER) == NOTHING_WAITING


@pytest.mark.parametrize("text", ["기본 추론을 최대로 변경해", "도구 browser 켜줘", "주제 제목을 새이름으로 바꿔줘",
                                  "리서처 example2 고용해줘", "nova 헤드 관리 꺼줘", "nova를 헤드로 지정해줘"])
@async_test
async def test_number_from_before_becoming_head_is_dropped(hermes_home, text):
    async with make_env(hermes_home) as env:
        chat = _chat(env)
        number = _confirm(await chat(text))
        await _assign(env, OTHER)
        assert await chat(number) == EXPIRED
        assert await chat("설정 취소") is None  # 번호를 버렸다
        assert not _wrote(env)
        assert env.runtime.service.get_topic("t")["title"] == "시험"
        assert "example2" not in env.fake.profiles
        scope = env.runtime.head.scope
        assert scope.head() == OTHER and scope.is_managed("nova")


@async_test
async def test_rebuild_number_from_before_becoming_head_still_runs(hermes_home):
    async with make_env(hermes_home) as env:
        chat = _chat(env)
        await _assign(env, HEAD)
        number = _confirm(await chat(REBUILD))
        await _assign(env, OTHER)
        assert "시작했습니다" in await chat(number)
        assert _rebuilds(env) == 1
        assert await chat(number) == EXPIRED  # 한 번만 쓴다
        assert _rebuilds(env) == 1


@async_test
async def test_rebuild_number_in_other_chat_still_stops_when_head_changed(hermes_home):
    """헤드가 아닌 직원의 대화에서는 예전 그대로 헤드 지정이 바뀌면 다시 묻는다."""
    async with make_env(hermes_home) as env:
        chat = _chat(env)
        await _assign(env, HEAD)
        number = _confirm(await chat(REBUILD))
        await _assign(env, "nova")
        assert await chat(number) == "대상이나 현재 값이 바뀌었거나 시간이 지났습니다. 다시 요청해 주세요."
        assert _rebuilds(env) == 0


@async_test
async def test_server_without_head_feature_is_unchanged(hermes_home, monkeypatch):
    async with make_env(hermes_home) as env:
        chat = _chat(env)
        service = env.runtime.service
        monkeypatch.setattr(service, "head", None)
        monkeypatch.setattr(service, "head_desk", None)
        assert await chat("설정 취소") == NOTHING_WAITING
        assert await chat("승인 꺼줘") == "승인 해제는 앱에서 직접 확인해 주세요."
        assert "켬" in await chat(_confirm(await chat("도구 browser 켜줘")))
        assert await chat("헤드 상태") is None


@pytest.mark.parametrize("template,source", [("", "hejo-hire"), ("base", "base")])
@async_test
async def test_hire_prompt_matches_clone_source(hermes_home, template, source):
    async with make_env(hermes_home) as env:
        chat = _chat(env)
        if template:
            env.fake.add_profile(template, template)
            await env.ok(await env.put("/hire-template", {"profile": template}))
        prompt = await chat("리서처 example2 고용해줘")
        assert f"{source} 프로필 복제" in prompt
        assert not env.fake.calls_of("create_profile")
        assert "고용과 배치를 확인했습니다" in await chat(_confirm(prompt))
        assert env.fake.calls_of("create_profile")[-1]["clone_from"] == source


@async_test
async def test_hire_confirmation_rejects_changed_source(hermes_home):
    async with make_env(hermes_home) as env:
        chat = _chat(env)
        env.fake.add_profile("base", "base")
        number = _confirm(await chat("리서처 example2 고용해줘"))
        await env.ok(await env.put("/hire-template", {"profile": "base"}))
        assert "다시 요청해 주세요" in await chat(number)
        assert not env.fake.calls_of("create_profile")


@async_test
async def test_hire_source_cannot_change_during_profile_lookup(hermes_home, monkeypatch):
    async with make_env(hermes_home) as env:
        chat = _chat(env)
        env.fake.add_profile("base", "base")
        number = _confirm(await chat("리서처 example2 고용해줘"))
        service = env.runtime.service
        profiles = service._profiles

        async def change_during_lookup(*, internal=False):
            known = await profiles(internal=internal)
            if internal:
                monkeypatch.setattr(service, "_profiles", profiles)
                await env.ok(await env.put("/hire-template", {"profile": "base"}))
            return known

        monkeypatch.setattr(service, "_profiles", change_during_lookup)
        reply = await chat(number)
        assert not env.fake.calls_of("create_profile")
        assert "다시 요청" in reply


@async_test
async def test_queries_and_unrelated_messages(hermes_home):
    async with make_env(hermes_home) as env:
        chat = _chat(env)
        assert "atlas" in await chat("직원 목록 알려 줘")
        assert "browser" in await chat("쓸 수 있는 직원과 도구를 알려 줘")
        assert "arxiv" in await chat("직원 정보")
        assert "리서처" in await chat("고용 템플릿 보여줘")
        assert "browser 끔 (연결 필요)" in await chat("도구와 스킬 목록 보여 주세요")
        assert "arxiv" in await chat("스킬은?")
        assert "model-example-2" in await chat("쓸 수 있는 모델 알려줘")
        assert "이 주제" in await chat("기본 모델은?")
        assert "미상" in await chat("맥락이 얼마나 남았어?")
        assert "최근 주제\n시험" in await chat("현재 주제 리스트")
        assert "최근 주제\n시험" in await chat("지금 주제목록 보여줘")
        assert "최근 프로젝트\n예시" in await chat("프로젝트 리스트")
        assert "예시 · 담당" in await chat("프로젝트 정보")
        for text in ("글을 써 줘", "‘도구 web 켜줘’", "도구 web 켜줘\n다음", "도구 web 켜지 마", "매주 보고 예약해"):
            assert await chat(text) is None
        assert "직접" in await chat("승인 꺼줘")
        assert "범위" in await chat("추론 높게 해줘")
        assert "정확한" in await chat("도구 unknown 켜줘")
        assert not env.fake.calls_of("set_toolset")
        assert not env.fake.calls_of("update_config")


@async_test
async def test_help_without_a_head_keeps_staff_commands_and_reservation_screen(hermes_home):
    async with make_env(hermes_home) as env:
        assert not env.runtime.head.scope.head()
        shown = await _chat(env)("채팅 관리 도움말")
        assert "헤드에게 변경을 부탁" not in shown
        assert "예약 화면" in shown
        for example in ("web 도구 켜줘", "이 주제 추론을 중간으로 바꿔줘", "리서처 example2 고용해줘", "주제 제목을 새 이름으로 바꿔줘"):
            assert example in shown


@async_test
async def test_help_sends_reservations_to_the_head(hermes_home):
    async with make_env(hermes_home) as env:
        shown = await _chat(env)("채팅 관리 도움말")
        assert "예약은 헤드에게 말해 주세요" in shown and "금융 예약은 헤드가 금융 총괄에게 맡깁니다" in shown
        assert "금융 공간의 예약은 아직 만들 수 없어요" not in shown
        assert "예약 확인" not in shown and "매일" not in shown


@pytest.mark.parametrize("writer", ["head", "system", None])
@async_test
async def test_only_text_the_user_wrote_is_a_management_request(hermes_home, writer):
    """계약 1.12절: 같은 문구라도 사용자가 직접 쓰지 않았으면 설정을 바꾸지 않고 원문 그대로 직원에게 간다."""
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env, title="원래 제목")
        service = env.runtime.service

        def said():
            return [turn["text"] for turn in env.fake.calls_of("run_turn")]

        async def write(text, written_by, to=(OTHER,)):
            service.send_message(topic, {"text": text, "to": list(to)}, written_by=written_by)
            await env.idle()
            return max(await messages(env, topic), key=lambda row: row["seq"])["text"]

        request = "주제 제목을 새이름으로 바꿔줘"
        number = _confirm(await write(request, "user"))
        assert said() == []
        others = [request, number, "설정 취소", "모델 목록", "도구 browser 켜줘"]
        for text in others:
            assert await write(text, writer) == f"{OTHER}의 답: {text}"
        await write(number, "user", (OTHER, HEAD))  # 여럿에게 보낸 글도 관리 입력이 아니다
        assert said() == [*others, number, number]
        assert service.get_topic(topic)["title"] == "원래 제목" and not _wrote(env)
        assert "저장 완료" in await write(number, "user")  # 기다리던 번호는 그대로 남아 있었다
        assert service.get_topic(topic)["title"] == "새이름" and len(said()) == len(others) + 2


@async_test
async def test_confirmation_scope_concurrency_and_stale_state(hermes_home, monkeypatch):
    async with make_env(hermes_home) as env:
        chat = _chat(env)
        timer = SimpleNamespace(monotonic=lambda: 0)
        monkeypatch.setattr(natural_control, "time", timer)
        command = _confirm(await chat("browser 도구 켜 줘"))
        assert "만료" in await chat(command, topic="other")
        assert "만료" in await chat(command, profile="other")
        assert not env.fake.calls_of("set_toolset")
        results = await asyncio.gather(chat(command), chat(command))
        assert any("켬 (연결 필요)" in r for r in results)
        assert len(env.fake.calls_of("set_toolset")) == 1
        command = _confirm(await chat("도구 browser를 꺼줘"))
        timer.monotonic = lambda: 120
        assert "만료" in await chat(command)
        command = _confirm(await chat("스킬 arxiv 켜주세요"))
        env.fake.profile_skills["atlas"] = {"arxiv"}
        assert "바뀌" in await chat(command)
        assert not env.fake.calls_of("set_skill")
        command = _confirm(await chat("arxiv 스킬을 꺼 줘"))
        assert "취소" in await chat("설정 취소")
        assert "만료" in await chat(command)
        assert "끔" in await chat(_confirm(await chat("arxiv 스킬을 꺼 줘")))
        assert len(env.fake.calls_of("set_skill")) == 1
        assert len(env.fake.calls_of("set_toolset")) == 1


@async_test
async def test_model_cost_requires_new_confirmation_for_same_request(hermes_home):
    async with make_env(hermes_home) as env:
        chat = _chat(env)
        env.fake.expensive_models["example-provider", "model-example-2"] = "요금 경고"
        preview = await chat("기본 모델을 model-example-2로 바꿔 줘")
        assert "앱 밖" in preview and "비용" in preview and "새 세션" in preview
        assert not env.fake.calls_of("set_model")
        warning = await chat(_confirm(preview))
        assert "요금 경고" in warning
        assert _confirm(warning) != _confirm(preview)
        assert env.fake.calls_of("set_model")[0]["confirm"] is False
        assert "저장" in await chat(_confirm(warning))
        first, second = env.fake.calls_of("set_model")
        assert second == {**first, "confirm": True}
        assert "model-example-2" in await chat("현재 설정")


@async_test
async def test_cost_consent_cannot_be_replayed_or_transferred(hermes_home):
    async with make_env(hermes_home) as env:
        chat = _chat(env)
        env.fake.expensive_models["example-provider", "model-example-2"] = "요금 경고"
        first = _confirm(await chat("기본 모델을 model-example-2로 변경해"))
        second = _confirm(await chat(first))
        assert "만료" in await chat(first)
        assert "만료" in await chat(second)
        assert len(env.fake.calls_of("set_model")) == 1
        first = _confirm(await chat("기본 모델을 model-example-2로 변경해"))
        second = _confirm(await chat(first))
        await chat("기본 추론을 최대로 변경해")
        assert "만료" in await chat(second)
        assert not env.fake.calls_of("update_config")
        assert not any(call["confirm"] for call in env.fake.calls_of("set_model"))


@async_test
async def test_topic_and_profile_are_separate(hermes_home):
    async with make_env(hermes_home) as env:
        chat = _chat(env)
        service = env.runtime.service
        assert "저장" in await chat(_confirm(await chat("직원 기본 추론 강도를 높게 설정해 줘")))
        assert "저장" in await chat(_confirm(await chat("이 주제에서만 추론을 중간으로 바꿔줘")))
        preview = await chat("이 주제 모델 example-provider/model-example-2로 설정해")
        assert "비용" in preview and "이 주제" in preview
        assert "저장" in await chat(_confirm(preview))
        topic = service.get_settings("t", "atlas")
        assert topic["reasoning"]["value"] == "Medium"
        assert topic["model"]["value"]["id"] == "model-example-2"
        assert not env.fake.calls_of("set_model")
        assert (await service.agent_config("atlas"))["reasoning"] == "high"
        assert "저장" in await chat(_confirm(await chat("이 주제 추론을 기본값으로 돌려줘")))
        assert service.get_settings("t", "atlas")["reasoning"]["value"] is None
