"""직원별 서식 안내 값: `GET|PUT /agents/{profile}/config`의 `format_guide`·`format_guide_set`과 전달 때의 적용.

보호하는 계약: 5절 `AgentConfig`(`format_guide`는 실제 적용 값, `format_guide_set`은 직원별 값 저장 여부), 6절 직원 기본 설정
(`true`·`false` 저장, `null` 지우기, 그 밖은 `400 invalid_value`, `format_guide`만 바꾸면 Hermes에 쓰지 않음), 9.4절 1항(받는 직원의
실제 값이 켜져 있을 때만 붙임, 고객 채널 주제에는 붙이지 않음), 10절(`meta`의 `format_guide:<profile>`에 `"1"`·`"0"`).
"""

from __future__ import annotations

import pytest

from fake_hermes import FakeHermes
from harness import async_test, make_env, new_topic, send, without_artifact_guide
from hejo_app.document_guide import GUIDE_TEXT as COMMON
from hejo_app import format_guide
from hejo_app.runner import HermesError
from test_stage10_resume import _customer_topic

HERMES_WRITES = ("set_model", "update_config", "set_toolset", "set_skill")


def writes(fake: FakeHermes) -> list[str]:
    return [name for name, _ in fake.calls if name in HERMES_WRITES]


def stored(env, profile="mira"):
    return env.runtime.store.scalar("SELECT value FROM meta WHERE key = ?", (f"format_guide:{profile}",))


def runs(fake, profile):
    return [without_artifact_guide(c["context_block"]) for c in fake.calls_of("run_turn") if c["profile"] == profile]


def sent_at(env, tid, profile):
    return env.runtime.store.scalar("SELECT format_guide_sent_at FROM topic_sessions WHERE topic_id = ? AND profile = ?", (tid, profile))


async def config(env, profile="mira"):
    return await env.ok(await env.get(f"/agents/{profile}/config"))


async def put_guide(env, value, profile="mira"):
    return await env.put(f"/agents/{profile}/config", {"format_guide": value})


# -- GET: 실제 값과 저장 여부 -------------------------------------------------------------------------------------------
@pytest.mark.parametrize("app_wide", [True, False])
@pytest.mark.parametrize("own, effective, is_set", [(None, None, False), (True, True, True), (False, False, True)])
@async_test
async def test_get_shows_the_effective_value_and_whether_an_own_value_is_stored(hermes_home, app_wide, own, effective, is_set):
    async with make_env(hermes_home) as env:
        await env.ok(await env.put("/settings", {"format_guide": app_wide}))
        if own is not None:
            await env.ok(await put_guide(env, own))
        data = await config(env)
        assert data["format_guide"] is (app_wide if effective is None else effective)
        assert data["format_guide_set"] is is_set
        assert (await config(env, "atlas"))["format_guide"] is app_wide  # 다른 직원은 앱 공통 설정 그대로
        assert (await config(env, "atlas"))["format_guide_set"] is False


@async_test
async def test_app_wide_change_moves_only_employees_without_an_own_value(hermes_home):
    async with make_env(hermes_home) as env:
        await env.ok(await put_guide(env, True))
        await env.ok(await env.put("/settings", {"format_guide": False}))
        assert ((await config(env))["format_guide"], (await config(env, "atlas"))["format_guide"]) == (True, False)
        await env.ok(await env.put("/settings", {"format_guide": True}))
        await env.ok(await put_guide(env, False))
        assert ((await config(env))["format_guide"], (await config(env, "atlas"))["format_guide"]) == (False, True)


# -- PUT: 저장·지우기 ------------------------------------------------------------------------------------------------
@async_test
async def test_put_true_false_null_round_trip_through_meta(hermes_home):
    async with make_env(hermes_home) as env:
        await env.ok(await env.put("/settings", {"format_guide": True}))
        off = await env.ok(await put_guide(env, False))
        assert (off["format_guide"], off["format_guide_set"], stored(env)) == (False, True, "0")
        assert off == await config(env)  # 응답은 다시 읽은 값과 같다
        on = await env.ok(await put_guide(env, True))
        assert (on["format_guide"], on["format_guide_set"], stored(env)) == (True, True, "1")
        await env.ok(await env.put("/settings", {"format_guide": False}))
        assert (await config(env))["format_guide"] is True  # 직원별 값이 있으면 앱 공통 설정은 쓰이지 않는다
        cleared = await env.ok(await put_guide(env, None))
        assert (cleared["format_guide"], cleared["format_guide_set"], stored(env)) == (False, False, None)  # 다시 앱 공통 설정(꺼짐)
        again = await env.ok(await put_guide(env, None))  # 지울 것이 없어도 오류가 아니다
        assert (again["format_guide"], again["format_guide_set"]) == (False, False)
        assert (await env.ok(await env.get("/settings")))["format_guide"] is False  # 앱 공통 설정은 건드리지 않는다


@async_test
async def test_format_guide_only_put_writes_nothing_to_hermes(hermes_home):
    async with make_env(hermes_home) as env:
        for value in (False, True, None):
            await env.ok(await put_guide(env, value))
        assert writes(env.fake) == []


@async_test
async def test_format_guide_with_other_fields_is_stored_after_the_hermes_writes(hermes_home):
    async with make_env(hermes_home) as env:
        data = await env.ok(await env.put("/agents/mira/config", {"format_guide": False, "approvals": {"mode": "off"}}))
        assert writes(env.fake) == ["update_config"]
        assert env.fake.calls_of("update_config")[-1]["patch"] == {"approvals": {"mode": "off"}}  # Hermes에는 format_guide를 보내지 않는다
        assert data["approvals"]["mode"] == "off" and data["format_guide"] is False and stored(env) == "0"


@async_test
async def test_hermes_failure_leaves_the_own_value_unchanged(hermes_home):
    async with make_env(hermes_home) as env:
        env.fake.config_error = HermesError("PUT /api/config: HTTP 500")
        failed = await env.put("/agents/mira/config", {"format_guide": False, "approvals": {"mode": "off"}})
        assert failed.status_code == 502 and stored(env) is None


@pytest.mark.parametrize("body", [
    {"format_guide": "off"},
    {"format_guide": "false"},
    {"format_guide": 0},
    {"format_guide": 1},
    {"format_guide": []},
    {"format_guide": {}},
    {"format_guide": "no", "approvals": {"mode": "off"}},
])
@async_test
async def test_non_boolean_format_guide_is_invalid_value_and_nothing_is_stored(hermes_home, body):
    async with make_env(hermes_home) as env:
        response = await env.put("/agents/mira/config", body)
        assert response.status_code == 400, response.text
        error = response.json()["error"]
        assert error["code"] == "invalid_value" and error["details"] == {"field": "format_guide"}
        assert stored(env) is None and writes(env.fake) == []


@pytest.mark.parametrize("body, field", [
    ({"format_guide": False, "approvals": {"timeout": 0}}, "approvals.timeout"),
    ({"format_guide": True, "reasoning": "High"}, "reasoning"),
    ({"format_guide": None, "model": None}, "model"),
])
@async_test
async def test_valid_format_guide_is_not_stored_when_another_field_is_invalid(hermes_home, body, field):
    async with make_env(hermes_home) as env:
        await env.ok(await put_guide(env, True))
        response = await env.put("/agents/mira/config", body)
        assert response.status_code == 400 and response.json()["error"]["details"] == {"field": field}
        assert stored(env) == "1" and writes(env.fake) == []


@async_test
async def test_unknown_profile_stores_nothing(hermes_home):
    async with make_env(hermes_home) as env:
        response = await put_guide(env, False, "ghost")
        assert response.status_code == 404 and response.json()["error"]["code"] == "profile_not_found"
        assert stored(env, "ghost") is None


# -- 전달 때의 적용 --------------------------------------------------------------------------------------------------
@async_test
async def test_employee_off_with_app_wide_on_gets_no_guide_and_no_mark(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        await env.ok(await env.put("/settings", {"format_guide": True}))
        await env.ok(await put_guide(env, False))
        _, tid = await new_topic(env, ("mira",))
        for text in ("하나", "둘"):
            await send(env, tid, text, ["mira"])
            await env.idle()
        assert runs(fake, "mira") == [COMMON, COMMON] and sent_at(env, tid, "mira") is None
        await env.ok(await put_guide(env, None))  # 지우면 앱 공통 설정(켜짐)을 따라 다음 전달에 한 번 붙는다
        await send(env, tid, "셋", ["mira"])
        await env.idle()
        assert runs(fake, "mira")[-1] == format_guide.GUIDE_TEXT + "\n\n" + COMMON and sent_at(env, tid, "mira") is not None


@async_test
async def test_employee_on_with_app_wide_off_gets_the_guide_once(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        await env.ok(await env.put("/settings", {"format_guide": False}))
        await env.ok(await put_guide(env, True))
        _, tid = await new_topic(env, ("mira",))
        for text in ("하나", "둘", "셋"):
            await send(env, tid, text, ["mira"])
            await env.idle()
        assert runs(fake, "mira") == [format_guide.GUIDE_TEXT + "\n\n" + COMMON, COMMON, COMMON]
        assert sent_at(env, tid, "mira") is not None


@async_test
async def test_two_employees_on_one_topic_follow_their_own_values(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        await env.ok(await env.put("/settings", {"format_guide": True}))
        await env.ok(await put_guide(env, False, "atlas"))
        _, tid = await new_topic(env, ("mira", "atlas"))
        await send(env, tid, "둘 다", ["mira", "atlas"])
        await env.idle()
        (mira,) = runs(fake, "mira")
        (atlas,) = runs(fake, "atlas")
        assert mira is not None and mira.startswith(format_guide.GUIDE_TEXT)
        assert format_guide.GUIDE_TEXT not in (atlas or "")
        assert sent_at(env, tid, "mira") is not None and sent_at(env, tid, "atlas") is None


@async_test
async def test_customer_topic_never_gets_the_guide_even_when_the_employee_value_is_on(tmp_path):
    async with make_env(tmp_path / "h") as env:
        await env.ok(await put_guide(env, True))
        _, tid = await _customer_topic(env)
        await env.ok(await env.post(f"/topics/{tid}/messages", {"text": "승인"}), 201)
        await env.idle()
        assert runs(env.fake, "mira") == [None] and sent_at(env, tid, "mira") is None

