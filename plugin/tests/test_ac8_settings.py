"""AC8: 입력창 설정 — (주제, 직원)마다 모델·추론 능력·허용 정도를 저장하고 다음 턴에 Hermes 실행기에 전달한다. 고를 수 있는
모델 목록과 컨텍스트 사용량(모르면 null)을 API로 준다. Hermes가 지원하지 않는 항목은 `applied: false`로 표시한다.

보호하는 계약: 6절 설정·모델·컨텍스트, 1.6절 대응 표, 13절 U1(`Accept edits`·`Plan` 미지원), 12절 `invalid_value`·`unsupported_setting`."""

from __future__ import annotations

import pytest

from fake_hermes import Complete, Delta, FakeHermes, Usage
from harness import async_test, make_env, new_topic, send, TestClock
from hejo_app.runner import AppliedItem, ModelOption, ModelRef, RunnerSettings
from hejo_app.runtime import build_runtime
from hejo_app.settings import view as settings_view


def path(tid: str, profile: str, tail: str) -> str:
    return f"/topics/{tid}/agents/{profile}/{tail}"


@async_test
async def test_defaults_then_partial_save_persists_across_reopen(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env, ("atlas", "mira"))
        default = await env.ok(await env.get(path(tid, "atlas", "settings")))
        assert default["model"] == {"value": None, "applied": True}
        assert default["reasoning"] == {"value": None, "applied": True}
        assert default["permission"] == {"value": "Ask", "applied": True}  # 기본은 Ask
        saved = await env.ok(await env.put(path(tid, "atlas", "settings"), {"reasoning": "High"}))
        assert saved["reasoning"]["value"] == "High" and saved["permission"]["value"] == "Ask"
        saved = await env.ok(await env.put(path(tid, "atlas", "settings"), {"model": {"provider": "example-provider", "id": "model-example-2"}}))
        assert saved["model"] == {"value": {"provider": "example-provider", "id": "model-example-2"}, "applied": True}
        assert saved["reasoning"]["value"] == "High"  # 부분 저장: 보낸 항목만 바뀐다
        other = await env.ok(await env.get(path(tid, "mira", "settings")))  # 직원마다 따로
        assert other["reasoning"]["value"] is None
        cleared = await env.ok(await env.put(path(tid, "atlas", "settings"), {"model": None, "reasoning": None}))
        assert cleared["model"]["value"] is None and cleared["reasoning"]["value"] is None
        await env.ok(await env.put(path(tid, "atlas", "settings"), {"reasoning": "Max", "permission": "Bypass"}))
    runtime = build_runtime(hermes_home, fake, fake, clock=TestClock())
    again = settings_view(runtime.store, tid, "atlas", "x")
    assert again["reasoning"]["value"] == "Max" and again["permission"]["value"] == "Bypass"


@pytest.mark.parametrize("value,applied", [("Ask", True), ("Bypass", True), ("Accept edits", False), ("Plan", False)])
@async_test
async def test_unsupported_permission_is_saved_but_marked_not_applied(hermes_home, value, applied):
    async with make_env(hermes_home) as env:
        _, tid = await new_topic(env, ("atlas",))
        saved = await env.ok(await env.put(path(tid, "atlas", "settings"), {"permission": value}))
        expected = {"value": value, "applied": applied}
        if not applied:
            expected["reason"] = "unsupported_by_hermes"
        assert saved["permission"] == expected  # 응답에 `applied: false`
        assert (await env.ok(await env.get(path(tid, "atlas", "settings"))))["permission"] == expected  # 저장은 된다


@async_test
async def test_invalid_values_and_unknown_fields_are_rejected_without_saving(hermes_home):
    async with make_env(hermes_home) as env:
        _, tid = await new_topic(env, ("atlas",))
        url = path(tid, "atlas", "settings")
        cases = [
            ({"reasoning": "Extreme"}, 400, "invalid_value"), ({"reasoning": "low"}, 400, "invalid_value"),
            ({"permission": "YOLO"}, 400, "invalid_value"), ({"permission": None}, 400, "invalid_value"),
            ({"model": "x"}, 400, "invalid_value"), ({"model": {"provider": "p"}}, 400, "invalid_value"),
            ({"model": {"provider": "example-provider", "id": "없는-모델"}}, 400, "invalid_value"),  # /models 목록에 있어야 한다
            ({"temperature": 0.2}, 400, "unsupported_setting"), ({"reasoning": "High", "temperature": 1}, 400, "unsupported_setting"),
            ({}, 400, "invalid_request"), ([], 400, "invalid_request"),
        ]
        for body, status, code in cases:
            resp = await env.put(url, body)
            assert (resp.status_code, resp.json()["error"]["code"]) == (status, code), body
        assert (await env.ok(await env.get(url)))["reasoning"]["value"] is None
        assert (await env.put(url, {"temperature": 1})).json()["error"]["details"] == {"fields": ["temperature"]}


@async_test
async def test_settings_target_must_exist_and_be_a_member(hermes_home):
    async with make_env(hermes_home) as env:
        _, tid = await new_topic(env, ("atlas",))
        assert (await env.get(path("topic_missing", "atlas", "settings"))).json()["error"]["code"] == "topic_not_found"
        resp = await env.get(path(tid, "mira", "settings"))
        assert (resp.status_code, resp.json()["error"]["code"]) == (422, "not_a_member")
        assert (await env.put(path(tid, "mira", "settings"), {"reasoning": "Low"})).status_code == 422
        assert (await env.get(path(tid, "mira", "context"))).status_code == 422


@async_test
async def test_saved_settings_are_passed_to_hermes_before_the_next_turn(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env, ("atlas",))
        await send(env, tid, "설정 없음", ["atlas"])
        await env.idle()
        assert fake.calls_of("apply_settings") == []  # 저장한 값이 없으면 부르지 않는다
        await env.ok(await env.put(path(tid, "atlas", "settings"), {
            "model": {"provider": "example-provider", "id": "model-example-2"}, "reasoning": "Max", "permission": "Bypass"}))
        await send(env, tid, "설정 있음", ["atlas"])
        await env.idle()
        (call,) = fake.calls_of("apply_settings")
        assert call["settings"] == RunnerSettings(model=ModelRef("example-provider", "model-example-2"), reasoning="max", yolo=True)
        # 호출 순서: 설정 전달 → 턴 시작
        names = [n for n, _ in fake.calls if n in ("apply_settings", "run_turn")]
        assert names == ["run_turn", "apply_settings", "run_turn"]

        await env.ok(await env.put(path(tid, "atlas", "settings"), {"permission": "Plan", "model": None, "reasoning": "Low"}))
        await send(env, tid, "Plan", ["atlas"])
        await env.idle()
        last = fake.calls_of("apply_settings")[-1]["settings"]
        assert last == RunnerSettings(model=None, reasoning="low", yolo=None)  # 미지원 허용 정도는 Hermes로 보내지 않는다
        await env.ok(await env.put(path(tid, "atlas", "settings"), {"permission": "Ask"}))
        await send(env, tid, "Ask", ["atlas"])
        await env.idle()
        assert fake.calls_of("apply_settings")[-1]["settings"].yolo is False


@async_test
async def test_explicit_null_resets_only_that_item_and_is_not_sent_to_hermes_again(hermes_home):
    """계약 6절(S6): 명시적 `null`은 모델·추론을 프로필 기본으로 되돌린다. 항목을 보내지 않는 것과 다르고, `permission`은 null을 받지 않는다."""
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env, ("atlas",))
        url = path(tid, "atlas", "settings")
        await env.ok(await env.put(url, {
            "model": {"provider": "example-provider", "id": "model-example-2"}, "reasoning": "Max", "permission": "Bypass"}))
        # 항목을 보내지 않으면 그대로, null을 보내면 그 항목만 비워진다.
        kept = await env.ok(await env.put(url, {"permission": "Ask"}))
        assert kept["model"]["value"] == {"provider": "example-provider", "id": "model-example-2"} and kept["reasoning"]["value"] == "Max"
        reset = await env.ok(await env.put(url, {"reasoning": None}))
        assert reset["reasoning"] == {"value": None, "applied": True}
        assert reset["model"]["value"] == {"provider": "example-provider", "id": "model-example-2"}
        both = await env.ok(await env.put(url, {"model": None, "reasoning": None}))
        assert both["model"] == {"value": None, "applied": True} and both["reasoning"] == {"value": None, "applied": True}
        # 비운 값은 다음 턴에 Hermes로 다시 지정하지 않는다.
        await send(env, tid, "기본값", ["atlas"])
        await env.idle()
        assert fake.calls_of("apply_settings")[-1]["settings"] == RunnerSettings(model=None, reasoning=None, yolo=False)
        # permission에는 null이 없다(되돌리려면 Ask).
        response = await env.put(url, {"permission": None})
        assert response.status_code == 400 and response.json()["error"]["code"] == "invalid_value"


@async_test
async def test_applied_false_reported_by_hermes_is_reflected_in_the_response(hermes_home):
    fake = FakeHermes.with_team()
    fake.apply_overrides = {"reasoning": AppliedItem(applied=False, reason="모델이 지원하지 않음")}
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env, ("atlas",))
        await env.ok(await env.put(path(tid, "atlas", "settings"), {"reasoning": "Max"}))
        await send(env, tid, "적용해줘", ["atlas"])
        await env.idle()
        got = await env.ok(await env.get(path(tid, "atlas", "settings")))
        assert got["reasoning"] == {"value": "Max", "applied": False, "reason": "모델이 지원하지 않음"}
        again = await env.ok(await env.put(path(tid, "atlas", "settings"), {"reasoning": "High"}))  # 값을 바꾸면 지난 결과는 지운다
        assert again["reasoning"] == {"value": "High", "applied": True}


@async_test
async def test_models_list_and_errors(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        body = await env.ok(await env.get("/models", agent="atlas"))
        assert body["agent"] == "atlas" and body["current"] == {"provider": "example-provider", "id": "model-example-1"}
        assert [(m["id"], m["context_window"], m["provider_name"]) for m in body["models"]] == [
            ("model-example-1", 200000, "Example Provider"), ("model-example-2", None, "Example Provider")]
        assert (await env.get("/models")).json()["error"]["code"] == "invalid_request"
        assert (await env.get("/models", agent="ghost")).json()["error"] == {
            "code": "profile_not_found", "message": "Hermes에 없는 프로필입니다.", "details": {"profiles": ["ghost"]}}
        fake.unavailable = True
        resp = await env.get("/models", agent="atlas")
        assert (resp.status_code, resp.json()["error"]["code"]) == (503, "hermes_unavailable")


@async_test
async def test_context_usage_is_null_until_hermes_reports_then_follows_usage(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env, ("mira", "atlas"))
        unknown = await env.ok(await env.get(path(tid, "mira", "context")))
        assert unknown == {"topic_id": tid, "profile": "mira", "used": None, "limit": None, "percent": None,
                           "estimated": None, "source": None, "updated_at": None}
        fake.script("mira", Delta("답"), Usage(12840), Complete(used=12840, limit=200000))
        await send(env, tid, "해줘", ["mira"])
        await env.idle()
        known = await env.ok(await env.get(path(tid, "mira", "context")))
        assert (known["used"], known["limit"], known["percent"], known["source"], known["estimated"]) == (12840, 200000, 6, "hermes_usage", False)
        assert known["updated_at"] == "2026-01-01T00:00:00Z"
        # 사용량 보고가 없으면 모델 정보의 한도를 보조 출처로 쓴다(없으면 null)
        before_turn = await env.ok(await env.get(path(tid, "atlas", "context")))
        assert (before_turn["used"], before_turn["limit"], before_turn["source"]) == (None, 200000, "model_info")
        fake.unavailable = True  # Hermes를 못 불러도 오류가 아니다
        degraded = await env.get(path(tid, "mira", "context"))
        assert degraded.status_code == 200 and degraded.json()["used"] == 12840


@async_test
async def test_context_limit_comes_from_the_models_list_for_the_chosen_model(hermes_home):
    fake = FakeHermes.with_team()
    fake.models["atlas"] = [ModelOption("p", "small", "small", 8000, "P", False), ModelOption("p", "big", "big", 1000000, "P", True)]
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env, ("atlas",))
        assert (await env.ok(await env.get(path(tid, "atlas", "context"))))["limit"] == 1000000  # 현재 모델
        await env.ok(await env.put(path(tid, "atlas", "settings"), {"model": {"provider": "p", "id": "small"}}))
        assert (await env.ok(await env.get(path(tid, "atlas", "context"))))["limit"] == 8000  # 고른 모델
