"""가짜 Hermes와 실제 서비스에서 사용자 문장부터 저장 후 조회까지 확인한다."""

import asyncio
import re
from types import SimpleNamespace

from harness import async_test, make_env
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
        for text in ("글을 써 줘", "‘도구 web 켜줘’", "도구 web 켜줘\n다음", "도구 web 켜지 마", "매주 보고 예약해"):
            assert await chat(text) is None
        assert "직접" in await chat("승인 꺼줘")
        assert "범위" in await chat("추론 높게 해줘")
        assert "정확한" in await chat("도구 unknown 켜줘")
        assert not env.fake.calls_of("set_toolset")
        assert not env.fake.calls_of("update_config")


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
