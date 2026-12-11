"""7단계(설정 창, SPEC 12절·계약 6절): 직원 목록·기본 설정·툴셋·스킬, 앱 공통 설정(새 프로젝트 기본 폴더), 보관 해제.

보호하는 계약: 6절 `GET /agents`, `GET|PUT /agents/{profile}/config`, `PUT .../toolsets|skills/{name}`, `GET|PUT /settings`,
`POST /topics/{id}/unarchive`; 2절 `HermesAdmin.get_agent_config`·`set_model`·`update_config`·`HermesConfirmationRequired`;
12절 `confirmation_required`. 시험은 임시 HOME·HERMES_HOME에서만 돈다(conftest)."""

from __future__ import annotations

import os
from pathlib import Path

import pytest
from fastapi import FastAPI, Request

from fake_hermes import FakeHermes
from harness import async_test, make_env, new_topic
from hejo_app.runner import HermesError, HermesUnavailable
from stage6_util import stored_events

PREMIUM = ("example-provider", "model-example-premium")
WARNING = "이 모델은 비용이 높습니다. 그래도 사용할까요?"


def home() -> Path:
    return Path(os.path.realpath(os.path.expanduser("~")))


def premium_fake() -> FakeHermes:
    fake = FakeHermes.with_team()
    fake.add_profile("atlas", "Atlas", "developer")
    fake.extra_models.append(PREMIUM)
    fake.expensive_models[PREMIUM] = WARNING
    return fake


def writes(fake: FakeHermes) -> list[str]:
    """Hermes에 나간 쓰기 호출 이름(순서대로)."""
    return [name for name, _ in fake.calls if name in ("set_model", "update_config", "set_toolset", "set_skill")]


async def put_config(env, profile="atlas", **body):
    return await env.put(f"/agents/{profile}/config", body)


# -- GET /agents -----------------------------------------------------------------------------------------------------
@async_test
async def test_agents_list_is_hermes_order_with_hired_names_over_hermes_names(hermes_home):
    async with make_env(hermes_home) as env:
        env.fake.add_profile("atlas", "Atlas", "developer")
        data = await env.ok(await env.get("/agents"))
        assert [i["profile"] for i in data["items"]] == list(env.fake.profiles)
        assert data["items"][list(env.fake.profiles).index("mira")] == {"profile": "mira", "display_name": "Mira", "role": "writer", "avatar_version": None}
        env.runtime.store.run("INSERT INTO hired_profiles(name, display_name, role, created_at) VALUES ('mira', '미라', 'researcher', 'x')")
        mira = next(i for i in (await env.ok(await env.get("/agents")))["items"] if i["profile"] == "mira")
        assert mira == {"profile": "mira", "display_name": "미라", "role": "researcher", "avatar_version": None}


@async_test
async def test_agents_list_reports_hermes_unavailable(hermes_home):
    async with make_env(hermes_home) as env:
        env.fake.unavailable = True
        response = await env.get("/agents")
        assert response.status_code == 503 and response.json()["error"]["code"] == "hermes_unavailable"


# -- GET /agents/{profile}/config --------------------------------------------------------------------------------------
@async_test
async def test_config_get_reads_everything_from_hermes_and_defaults_are_smart_300(hermes_home):
    async with make_env(hermes_home) as env:
        env.fake.add_profile("atlas", "Atlas", "developer")
        data = await env.ok(await env.get("/agents/atlas/config"))
        assert list(data) == ["profile", "model", "reasoning", "approvals", "toolsets", "skills", "format_guide", "format_guide_set"]
        assert data["profile"] == "atlas" and data["reasoning"] is None
        assert data["model"] == {"provider": "example-provider", "id": "model-example-1"}
        assert data["approvals"] == {"mode": "smart", "timeout": 300}
        assert all(set(t) == {"name", "enabled", "configured"} for t in data["toolsets"]) and data["toolsets"]
        assert all(set(s) == {"name", "enabled"} for s in data["skills"]) and data["skills"]
        assert {t["name"]: t["configured"] for t in data["toolsets"]}["code_execution"] is False
        env.fake.profile_config["atlas"] = {"agent": {"reasoning_effort": "high"}, "approvals": {"mode": "off", "timeout": 42}}
        again = await env.ok(await env.get("/agents/atlas/config"))
        assert again["reasoning"] == "high" and again["approvals"] == {"mode": "off", "timeout": 42}


@async_test
async def test_config_get_unknown_profile_is_404_and_unavailable_is_503(hermes_home):
    async with make_env(hermes_home) as env:
        missing = await env.get("/agents/ghost/config")
        assert missing.status_code == 404 and missing.json()["error"]["code"] == "profile_not_found"
        env.fake.unavailable = True
        down = await env.get("/agents/mira/config")
        assert down.status_code == 503 and down.json()["error"]["code"] == "hermes_unavailable"


@async_test
async def test_config_get_hermes_error_is_502(hermes_home):
    async with make_env(hermes_home) as env:
        env.fake.config_error = HermesError("GET /api/config: HTTP 500")
        response = await env.get("/agents/mira/config")
        assert response.status_code == 502 and response.json()["error"]["code"] == "hermes_error"


# -- PUT /agents/{profile}/config: 승인·추론 ---------------------------------------------------------------------------
@async_test
async def test_put_approvals_and_reasoning_go_to_hermes_deep_merged_and_the_response_is_read_back(hermes_home):
    async with make_env(hermes_home) as env:
        env.fake.profile_config["mira"] = {"approvals": {"mode": "smart", "timeout": 300, "cron_mode": "deny"}, "display": {"x": 1}}
        data = await env.ok(await put_config(env, "mira", reasoning="xhigh", approvals={"mode": "manual", "timeout": 600}))
        assert env.fake.calls_of("update_config") == [
            {"profile": "mira", "patch": {"agent": {"reasoning_effort": "xhigh"}, "approvals": {"mode": "manual", "timeout": 600}}}]
        assert env.fake.calls_of("set_model") == []  # 모델은 보내지 않았다
        assert data["reasoning"] == "xhigh" and data["approvals"] == {"mode": "manual", "timeout": 600}
        stored = env.fake.profile_config["mira"]  # 깊게 합쳐졌다: 보내지 않은 키는 그대로
        assert stored["approvals"]["cron_mode"] == "deny" and stored["display"] == {"x": 1}
        assert data == await env.ok(await env.get("/agents/mira/config"))  # 다시 읽은 값과 같다


@async_test
async def test_response_reflects_what_hermes_holds_not_what_was_sent(hermes_home):
    async with make_env(hermes_home) as env:
        original = env.fake.update_config

        def clamp(profile, patch):  # Hermes가 값을 다르게 정규화해 저장한 상황
            original(profile, patch)
            env.fake.profile_config[profile]["approvals"]["timeout"] = 3600

        env.fake.update_config = clamp
        data = await env.ok(await put_config(env, "mira", approvals={"timeout": 90}))
        assert data["approvals"]["timeout"] == 3600


@async_test
async def test_partial_approvals_changes_only_what_was_sent(hermes_home):
    async with make_env(hermes_home) as env:
        await env.ok(await put_config(env, "mira", approvals={"mode": "off"}))
        assert env.fake.calls_of("update_config")[-1]["patch"] == {"approvals": {"mode": "off"}}  # off도 서버는 409를 내지 않는다
        data = await env.ok(await put_config(env, "mira", approvals={"timeout": 1}))
        assert data["approvals"] == {"mode": "off", "timeout": 1}


@async_test
async def test_reasoning_null_clears_to_hermes_default(hermes_home):
    async with make_env(hermes_home) as env:
        await env.ok(await put_config(env, "mira", reasoning="high"))
        data = await env.ok(await put_config(env, "mira", reasoning=None))
        assert env.fake.calls_of("update_config")[-1]["patch"] == {"agent": {"reasoning_effort": None}}
        assert data["reasoning"] is None
        assert "reasoning_effort" not in env.fake.profile_config["mira"]["agent"]


@async_test
async def test_empty_body_and_confirm_only_change_nothing_and_return_current_values(hermes_home):
    async with make_env(hermes_home) as env:
        env.fake.profile_config["mira"] = {"agent": {"reasoning_effort": "low"}}
        for body in ({}, {"confirm": True}):
            data = await env.ok(await env.put("/agents/mira/config", body))
            assert data["reasoning"] == "low" and data["profile"] == "mira"
        raw = await env.request("PUT", "/agents/mira/config")  # 본문 없음도 같다
        assert raw.status_code == 200
        assert writes(env.fake) == []


# -- PUT /agents/{profile}/config: 모델과 확인 요구 -----------------------------------------------------------------------
@async_test
async def test_put_model_calls_hermes_model_set_and_returns_the_new_model(hermes_home):
    async with make_env(hermes_home) as env:
        data = await env.ok(await put_config(env, "mira", model={"provider": "example-provider", "id": "model-example-2"}))
        assert env.fake.calls_of("set_model") == [
            {"profile": "mira", "provider": "example-provider", "model": "model-example-2", "confirm": False}]
        assert data["model"] == {"provider": "example-provider", "id": "model-example-2"}
        assert env.fake.calls_of("update_config") == []


@async_test
async def test_same_model_is_not_sent_again(hermes_home):
    async with make_env(hermes_home) as env:
        await env.ok(await put_config(env, "mira", model={"provider": "example-provider", "id": "model-example-1"}))
        assert env.fake.calls_of("set_model") == []


@async_test
async def test_expensive_model_needs_confirmation_and_nothing_in_the_request_is_changed(hermes_home):
    async with make_env(hermes_home, fake=premium_fake()) as env:
        body = {"model": {"provider": PREMIUM[0], "id": PREMIUM[1]}, "approvals": {"mode": "manual"}, "reasoning": "max"}
        response = await env.put("/agents/atlas/config", body)
        assert response.status_code == 409
        error = response.json()["error"]
        assert error["code"] == "confirmation_required" and error["message"] == WARNING
        assert env.fake.calls_of("update_config") == []  # 모델이 멈추면 나머지도 바꾸지 않는다
        assert env.fake.main_models.get("atlas") is None
        assert env.fake.profile_config.get("atlas") is None
        # 같은 본문 + confirm:true로 다시 보내면 적용된다
        data = await env.ok(await env.put("/agents/atlas/config", {**body, "confirm": True}))
        assert env.fake.calls_of("set_model")[-1]["confirm"] is True
        assert data["model"] == {"provider": PREMIUM[0], "id": PREMIUM[1]}
        assert data["approvals"]["mode"] == "manual" and data["reasoning"] == "max"
        assert writes(env.fake) == ["set_model", "set_model", "update_config"]  # 처음 시도(거절됨), 확인 뒤 적용, 나머지


@async_test
async def test_confirm_true_is_harmless_when_no_confirmation_is_needed(hermes_home):
    async with make_env(hermes_home) as env:
        data = await env.ok(await put_config(env, "mira", model={"provider": "example-provider", "id": "model-example-2"}, confirm=True))
        assert data["model"]["id"] == "model-example-2"


@async_test
async def test_model_null_is_invalid_value_and_nothing_is_changed_or_sent_to_hermes(hermes_home):
    async with make_env(hermes_home) as env:
        before = env.fake.main_models.get("mira")
        response = await put_config(env, "mira", model=None, reasoning="high", approvals={"mode": "off"})
        assert response.status_code == 400
        assert response.json()["error"]["code"] == "invalid_value" and response.json()["error"]["details"] == {"field": "model"}
        assert writes(env.fake) == []  # Hermes 쓰기 호출이 없다(함께 보낸 추론·승인도 바뀌지 않는다)
        assert env.fake.calls_of("update_config") == [] and env.fake.calls_of("set_model") == []
        assert env.fake.main_models.get("mira") == before and env.fake.profile_config.get("mira", {}) == {}
        again = await env.ok(await env.get("/agents/mira/config"))
        assert again["reasoning"] is None and again["approvals"] == {"mode": "smart", "timeout": 300}


@async_test
async def test_model_null_is_rejected_for_unknown_profile_validation_first(hermes_home):
    async with make_env(hermes_home) as env:
        response = await put_config(env, "nobody", model=None)
        assert response.status_code == 400 and response.json()["error"]["details"] == {"field": "model"}  # 본문 검사가 먼저


@async_test
async def test_no_put_config_path_ever_sends_a_model_key_to_hermes(hermes_home, hermes_app):
    """구조 시험: 실제 어댑터가 `PUT /api/config`로 보낸 모든 본문에 `model` 키가 없다(모델 변경, 추론·승인 변경, 같은 모델 다시 보내기,
    확인 필요, 모델 null 거절, 추론 null을 모두 거친다). 가짜 Hermes HTTP 앱이 받은 본문으로 단정한다."""
    from hejo_app.adapter import GatewayAdapter

    class Bridged(FakeHermes):
        def update_config(self, profile, patch):  # 서비스가 낸 patch를 실제 어댑터로 HTTP 앱에 보낸다
            GatewayAdapter().update_config(profile, patch)
            super().update_config(profile, patch)

    fake = Bridged.with_team()
    fake.add_profile("atlas", "Atlas", "developer")
    fake.extra_models.append(PREMIUM)
    fake.expensive_models[PREMIUM] = WARNING
    async with make_env(hermes_home, fake=fake) as env:
        model = {"provider": "example-provider", "id": "model-example-2"}
        await env.ok(await put_config(env, "atlas", model=model))
        await env.ok(await put_config(env, "atlas", model=model, reasoning="high", approvals={"mode": "manual", "timeout": 9}))
        await env.ok(await put_config(env, "atlas", reasoning=None))
        await env.ok(await put_config(env, "atlas", reasoning="none"))
        await env.ok(await put_config(env, "atlas", approvals={"timeout": 60}))
        assert (await put_config(env, "atlas", model={"provider": PREMIUM[0], "id": PREMIUM[1]}, reasoning="low")).status_code == 409
        await env.ok(await put_config(env, "atlas", model={"provider": PREMIUM[0], "id": PREMIUM[1]}, confirm=True, reasoning="low"))
        assert (await put_config(env, "atlas", model=None)).status_code == 400
        assert (await put_config(env, "atlas", model=None, reasoning="max")).status_code == 400
        await env.ok(await put_config(env, "atlas"))
    puts = [item for item in hermes_app["seen"] if item[0] == "PUT /api/config"]
    assert len(puts) == 5 and len(fake.calls_of("update_config")) == 5  # 추론·승인이 있는 요청만 나갔다
    for _kind, _profile, body in puts:
        assert "model" not in body["config"], body
    assert len(fake.calls_of("set_model")) == 3  # 모델 변경은 set_model만(변경 1 + 확인 필요 시도 1 + 확인 후 1)


@async_test
async def test_model_outside_the_models_list_is_invalid_value_and_hermes_is_not_called(hermes_home):
    async with make_env(hermes_home) as env:
        response = await put_config(env, "mira", model={"provider": "example-provider", "id": "nope"}, approvals={"mode": "manual"})
        assert response.status_code == 400
        assert response.json()["error"]["code"] == "invalid_value" and response.json()["error"]["details"] == {"field": "model"}
        assert writes(env.fake) == []


# -- PUT /agents/{profile}/config: 검증 ---------------------------------------------------------------------------------
@pytest.mark.parametrize("body, code, field", [
    ({"approvals": {"timeout": 0}}, "invalid_value", "approvals.timeout"),
    ({"approvals": {"timeout": 3601}}, "invalid_value", "approvals.timeout"),
    ({"approvals": {"timeout": -5}}, "invalid_value", "approvals.timeout"),
    ({"approvals": {"timeout": True}}, "invalid_value", "approvals.timeout"),
    ({"approvals": {"timeout": 12.5}}, "invalid_value", "approvals.timeout"),
    ({"approvals": {"timeout": "30"}}, "invalid_value", "approvals.timeout"),
    ({"approvals": {"timeout": None}}, "invalid_value", "approvals.timeout"),
    ({"approvals": {"mode": "auto"}}, "invalid_value", "approvals.mode"),
    ({"approvals": {"mode": "OFF"}}, "invalid_value", "approvals.mode"),
    ({"approvals": {"mode": None}}, "invalid_value", "approvals.mode"),
    ({"model": None}, "invalid_value", "model"),
    ({"reasoning": "False"}, "invalid_value", "reasoning"),
    ({"reasoning": "High"}, "invalid_value", "reasoning"),
    ({"reasoning": ""}, "invalid_value", "reasoning"),
    ({"reasoning": 3}, "invalid_request", "reasoning"),
    ({"approvals": "manual"}, "invalid_request", "approvals"),
    ({"approvals": None}, "invalid_request", "approvals"),
    ({"approvals": {"cron_mode": "allow"}}, "invalid_request", "approvals.cron_mode"),
    ({"model": "x"}, "invalid_request", "model"),
    ({"model": {"provider": "p"}}, "invalid_request", "model"),
    ({"model": {"provider": "p", "id": ""}}, "invalid_request", "model"),
    ({"confirm": "yes"}, "invalid_request", "confirm"),
    ({"yolo": True}, "invalid_request", "yolo"),
])
@async_test
async def test_config_put_validation_errors_change_nothing(hermes_home, body, code, field):
    async with make_env(hermes_home) as env:
        response = await env.put("/agents/mira/config", body)
        assert response.status_code == 400, response.text
        error = response.json()["error"]
        assert error["code"] == code and error["details"] == {"field": field}
        assert writes(env.fake) == []  # 모든 검사는 아무것도 바꾸기 전에 한다


@async_test
async def test_config_put_boundaries_are_accepted(hermes_home):
    async with make_env(hermes_home) as env:
        for timeout in (1, 3600):
            data = await env.ok(await put_config(env, "mira", approvals={"timeout": timeout}))
            assert data["approvals"]["timeout"] == timeout
        for mode in ("manual", "smart", "off"):
            assert (await env.ok(await put_config(env, "mira", approvals={"mode": mode})))["approvals"]["mode"] == mode
        for level in ("none", "minimal", "low", "medium", "high", "xhigh", "max", "ultra"):  # `none` = 추론 끔(Hermes `parse_reasoning_effort`)
            assert (await env.ok(await put_config(env, "mira", reasoning=level)))["reasoning"] == level


@async_test
async def test_config_put_errors_for_profile_and_hermes(hermes_home):
    async with make_env(hermes_home) as env:
        missing = await put_config(env, "ghost", approvals={"mode": "off"})
        assert missing.status_code == 404 and missing.json()["error"]["code"] == "profile_not_found"
        assert writes(env.fake) == []
        env.fake.config_error = HermesError("PUT /api/config: HTTP 500")
        failed = await put_config(env, "mira", approvals={"mode": "off"})
        assert failed.status_code == 502 and failed.json()["error"]["code"] == "hermes_error"
        env.fake.config_error = None
        env.fake.unavailable = True
        down = await put_config(env, "mira", approvals={"mode": "off"})
        assert down.status_code == 503 and down.json()["error"]["code"] == "hermes_unavailable"


# -- 툴셋·스킬 -----------------------------------------------------------------------------------------------------------
@async_test
async def test_toolset_toggle_goes_to_hermes_and_returns_the_value_read_back(hermes_home):
    async with make_env(hermes_home) as env:
        on = await env.ok(await env.put("/agents/mira/toolsets/web", {"enabled": True}))
        assert on == {"name": "web", "enabled": True, "configured": True}
        assert env.fake.calls_of("set_toolset") == [{"profile": "mira", "name": "web", "enabled": True}]
        off = await env.ok(await env.put("/agents/mira/toolsets/web", {"enabled": False}))
        assert off["enabled"] is False
        config = await env.ok(await env.get("/agents/mira/config"))
        assert {t["name"]: t["enabled"] for t in config["toolsets"]}["web"] is False
        assert "nova" not in env.fake.profile_toolsets  # 다른 직원은 그대로


@async_test
async def test_unconfigured_toolsets_can_be_enabled_and_report_configured_false(hermes_home):
    async with make_env(hermes_home) as env:
        data = await env.ok(await env.put("/agents/mira/toolsets/code_execution", {"enabled": True}))
        assert data == {"name": "code_execution", "enabled": True, "configured": False}


@async_test
async def test_skill_toggle_goes_to_hermes_and_returns_the_value_read_back(hermes_home):
    async with make_env(hermes_home) as env:
        name = env.fake.skill_names[0]
        data = await env.ok(await env.put(f"/agents/mira/skills/{name}", {"enabled": True}))
        assert data == {"name": name, "enabled": True}
        assert env.fake.calls_of("set_skill") == [{"profile": "mira", "name": name, "enabled": True}]
        assert (await env.ok(await env.put(f"/agents/mira/skills/{name}", {"enabled": False})))["enabled"] is False


@pytest.mark.parametrize("kind", ["toolsets", "skills"])
@async_test
async def test_toggle_errors(hermes_home, kind):
    async with make_env(hermes_home) as env:
        unknown = await env.put(f"/agents/mira/{kind}/no-such-name", {"enabled": True})
        assert unknown.status_code == 400
        assert unknown.json()["error"]["code"] == "invalid_value" and unknown.json()["error"]["details"] == {"field": "name"}
        name = (env.fake.skill_names[0] if kind == "skills" else "web")
        for body in ({}, {"enabled": "yes"}, {"enabled": 1}, {"enabled": True, "x": 1}):
            bad = await env.put(f"/agents/mira/{kind}/{name}", body)
            assert bad.status_code == 400 and bad.json()["error"]["code"] == "invalid_request", body
        ghost = await env.put(f"/agents/ghost/{kind}/{name}", {"enabled": True})
        assert ghost.status_code == 404 and ghost.json()["error"]["code"] == "profile_not_found"
        assert writes(env.fake) == []
        env.fake.unavailable = True
        down = await env.put(f"/agents/mira/{kind}/{name}", {"enabled": True})
        assert down.status_code == 503 and down.json()["error"]["code"] == "hermes_unavailable"


# -- GET|PUT /settings ---------------------------------------------------------------------------------------------------
@async_test
async def test_settings_default_is_home_heJO_and_put_creates_the_folder_and_is_read_back(hermes_home):
    async with make_env(hermes_home) as env:
        assert await env.ok(await env.get("/settings")) == {"workspace_root": str(home() / "HEJO"), "format_guide": True}
        assert not (home() / "HEJO").exists()  # 읽기만 해서는 만들지 않는다
        saved = await env.ok(await env.put("/settings", {"workspace_root": "~/Work/아래/프로젝트"}))
        expected = home() / "Work" / "아래" / "프로젝트"
        assert saved == {"workspace_root": str(expected), "format_guide": True} and expected.is_dir()  # 상위 폴더까지 만든다
        assert await env.ok(await env.get("/settings")) == saved
        row = env.runtime.store.one("SELECT value FROM meta WHERE key = 'workspace_root'")
        assert row["value"] == str(expected)  # 플러그인 DB meta에 저장
        again = await env.ok(await env.put("/settings", {"workspace_root": str(expected)}))  # 이미 있는 폴더, 멱등
        assert again == saved


@async_test
async def test_new_projects_use_the_saved_root_and_existing_projects_keep_their_folder(hermes_home):
    async with make_env(hermes_home) as env:
        old = await env.ok(await env.post("/projects", {"name": "옛 프로젝트", "members": ["mira"]}), 201)
        assert old["workspace_path"] == str(home() / "HEJO" / "옛 프로젝트")
        await env.ok(await env.put("/settings", {"workspace_root": "~/Projects"}))
        new = await env.ok(await env.post("/projects", {"name": "새 프로젝트", "members": ["mira"]}), 201)
        assert new["workspace_path"] == str(home() / "Projects" / "새 프로젝트") and Path(new["workspace_path"]).is_dir()
        dup = await env.ok(await env.post("/projects", {"name": "새 프로젝트", "members": ["mira"]}), 201)
        assert dup["workspace_path"] == str(home() / "Projects" / "새 프로젝트 2")
        assert (await env.ok(await env.get(f"/projects/{old['id']}")))["workspace_path"] == old["workspace_path"]  # 바뀌지 않는다
        explicit = home() / "Explicit"
        explicit.mkdir()
        given = await env.ok(await env.post("/projects", {"name": "지정", "members": [], "workspace_path": str(explicit)}), 201)
        assert given["workspace_path"] == str(explicit)  # 직접 지정한 폴더가 우선


@async_test
async def test_settings_put_persists_across_a_runtime_restart(hermes_home):
    async with make_env(hermes_home) as env:
        await env.ok(await env.put("/settings", {"workspace_root": "~/Keep"}))
    async with make_env(hermes_home) as env:
        assert await env.ok(await env.get("/settings")) == {"workspace_root": str(home() / "Keep"), "format_guide": True}


@async_test
async def test_settings_put_rejections_save_and_create_nothing(hermes_home, tmp_path):
    outside = tmp_path / "outside_dir"
    outside.mkdir()
    (home() / "link").symlink_to(outside)
    (home() / "a_file").write_text("x")
    async with make_env(hermes_home) as env:
        cases = [
            ({"workspace_root": str(tmp_path / "elsewhere" / "x")}, "outside_home"),
            ({"workspace_root": "/"}, "outside_home"),
            ({"workspace_root": str(home())}, "outside_home"),  # 홈 폴더 자체는 아니다(아래의 폴더여야 한다)
            ({"workspace_root": "~/link/inner"}, "outside_home"),  # 심볼릭 링크로 홈 밖
            ({"workspace_root": "~/a_file"}, "not_a_directory"),
            ({"workspace_root": "~/a_file/child"}, "not_found"),  # 만들 수 없는 위치
        ]
        for body, reason in cases:
            response = await env.put("/settings", body)
            assert response.status_code == 400, body
            error = response.json()["error"]
            assert error["code"] == "invalid_workspace" and error["details"] == {"field": "workspace_root", "reason": reason}, body
        assert not (tmp_path / "elsewhere").exists() and not (outside / "inner").exists()
        assert env.runtime.store.one("SELECT 1 FROM meta WHERE key = 'workspace_root'") is None
        assert await env.ok(await env.get("/settings")) == {"workspace_root": str(home() / "HEJO"), "format_guide": True}
        for body in ({}, {"workspace_root": ""}, {"workspace_root": 3}, {"workspace_root": None}, {"workspace_root": "~/x", "extra": 1}):
            bad = await env.put("/settings", body)
            assert bad.status_code == 400 and bad.json()["error"]["code"] == "invalid_request", body


# -- POST /topics/{id}/unarchive -----------------------------------------------------------------------------------------
@async_test
async def test_unarchive_restores_the_topic_emits_one_event_and_is_idempotent(hermes_home):
    async with make_env(hermes_home) as env:
        pid, tid = await new_topic(env)
        await env.ok(await env.post(f"/topics/{tid}/archive"))
        listed = await env.ok(await env.get(f"/projects/{pid}/topics"))
        assert listed["items"] == [] and listed["counts"]["all"] == 0
        before = len(stored_events(env, "topic.updated"))

        topic = await env.ok(await env.post(f"/topics/{tid}/unarchive"))
        assert topic["id"] == tid and topic["archived"] is False
        events = stored_events(env, "topic.updated")
        assert len(events) == before + 1
        data = events[-1]["data"]
        assert data["reason"] == "unarchived" and data["takeoff"] is False and data["topic"]["archived"] is False
        assert data["previous_status"] == topic["status"]
        listed = await env.ok(await env.get(f"/projects/{pid}/topics"))
        assert [t["id"] for t in listed["items"]] == [tid] and listed["counts"]["all"] == 1

        again = await env.ok(await env.post(f"/topics/{tid}/unarchive", {}))  # 멱등: 200, 이벤트 없음
        assert again["archived"] is False and len(stored_events(env, "topic.updated")) == before + 1
        sent = await env.post(f"/topics/{tid}/messages", {"text": "다시 시작", "to": ["mira"]})
        assert sent.status_code == 201  # 보관이 풀려 메시지를 보낼 수 있다
        await env.idle()


@async_test
async def test_unarchive_on_a_never_archived_topic_changes_nothing_and_unknown_topic_is_404(hermes_home):
    async with make_env(hermes_home) as env:
        _, tid = await new_topic(env)
        before = len(stored_events(env))
        topic = await env.ok(await env.post(f"/topics/{tid}/unarchive"))
        assert topic["archived"] is False and len(stored_events(env)) == before
        missing = await env.post("/topics/topic_missing/unarchive")
        assert missing.status_code == 404 and missing.json()["error"]["code"] == "topic_not_found"


# -- 어댑터: 실제 Hermes 라우터 모양에 맞춘 호출 ------------------------------------------------------------------------------
def _fake_hermes_app(state: dict):
    app = FastAPI()

    @app.get("/api/config")
    async def get_config(profile: str = ""):
        state.setdefault("seen", []).append(("GET /api/config", profile))
        return state["config"]  # 실제처럼 `model`은 문자열로 납작하다

    @app.get("/api/model/auxiliary")
    async def aux(profile: str = ""):
        state["seen"].append(("GET /api/model/auxiliary", profile))
        return {"tasks": [], "main": state["main"]}

    @app.post("/api/model/set")
    async def model_set(request: Request, profile: str = ""):
        body = await request.json()
        state["seen"].append(("POST /api/model/set", profile, body))
        if body["model"] in state.get("expensive", ()) and not body["confirm_expensive_model"]:
            return {"ok": False, "scope": "main", "provider": body["provider"], "model": body["model"],
                    "confirm_required": True, "confirm_message": WARNING}  # 실제 Hermes: HTTP 200
        return state.get("model_set_result", {"ok": True, "scope": "main", "provider": body["provider"], "model": body["model"]})

    @app.put("/api/config")
    async def put_config_route(request: Request, profile: str = ""):
        state["seen"].append(("PUT /api/config", profile, await request.json()))
        return {"ok": True}

    return app


@pytest.fixture
def hermes_app(monkeypatch):
    import sys
    import types

    state: dict = {"config": {}, "main": {"provider": "", "model": ""}, "seen": []}
    module = types.ModuleType("hermes_cli.web_server")
    module.app = _fake_hermes_app(state)
    monkeypatch.setitem(sys.modules, "hermes_cli", types.ModuleType("hermes_cli"))
    monkeypatch.setitem(sys.modules, "hermes_cli.web_server", module)
    return state


def test_adapter_reads_model_from_auxiliary_and_normalizes_reasoning_and_approvals(hermes_app):
    from hejo_app.adapter import GatewayAdapter

    adapter = GatewayAdapter()
    cfg = adapter.get_agent_config("atlas")  # 설정이 비어 있으면 Hermes 기본
    assert (cfg.model, cfg.reasoning, cfg.approvals_mode, cfg.approvals_timeout) == (None, None, "smart", 300)
    hermes_app["main"] = {"provider": "example-provider", "model": "model-example-1"}
    hermes_app["config"] = {"model": "model-example-1", "agent": {"reasoning_effort": " High "},
                            "approvals": {"mode": False, "timeout": 45}}  # 맨 `off`는 YAML에서 False
    cfg = adapter.get_agent_config("atlas")
    assert (cfg.model.provider, cfg.model.id) == ("example-provider", "model-example-1")
    assert cfg.reasoning == "high" and cfg.approvals_mode == "off" and cfg.approvals_timeout == 45
    hermes_app["config"] = {"agent": {"reasoning_effort": False}, "approvals": {"mode": "bogus", "timeout": True}}
    cfg = adapter.get_agent_config("atlas")
    assert cfg.reasoning == "none" and cfg.approvals_mode == "manual" and cfg.approvals_timeout == 300  # Hermes처럼 모르면 manual
    assert ("GET /api/config", "atlas") in hermes_app["seen"] and ("GET /api/model/auxiliary", "atlas") in hermes_app["seen"]


def test_adapter_set_model_sends_main_scope_and_turns_confirm_required_into_the_exception(hermes_app):
    from hejo_app.adapter import GatewayAdapter
    from hejo_app.runner import HermesConfirmationRequired

    hermes_app["expensive"] = ["model-example-premium"]
    adapter = GatewayAdapter()
    adapter.set_model("atlas", "example-provider", "model-example-2")
    assert hermes_app["seen"][-1] == ("POST /api/model/set", "atlas", {
        "scope": "main", "provider": "example-provider", "model": "model-example-2", "confirm_expensive_model": False, "profile": "atlas"})
    with pytest.raises(HermesConfirmationRequired, match="비용이 높습니다"):
        adapter.set_model("atlas", "example-provider", "model-example-premium")
    adapter.set_model("atlas", "example-provider", "model-example-premium", confirm=True)
    assert hermes_app["seen"][-1][2]["confirm_expensive_model"] is True
    hermes_app["model_set_result"] = {"ok": False}
    with pytest.raises(HermesError):
        adapter.set_model("atlas", "example-provider", "model-example-2")


def test_adapter_update_config_sends_a_nested_patch_and_blanks_cleared_keys(hermes_app):
    from hejo_app.adapter import GatewayAdapter

    adapter = GatewayAdapter()
    adapter.update_config("atlas", {"approvals": {"mode": "manual", "timeout": 5}, "agent": {"reasoning_effort": "low"}})
    assert hermes_app["seen"][-1] == ("PUT /api/config", "atlas", {
        "config": {"approvals": {"mode": "manual", "timeout": 5}, "agent": {"reasoning_effort": "low"}}, "profile": "atlas"})
    adapter.update_config("atlas", {"agent": {"reasoning_effort": None}})
    assert hermes_app["seen"][-1][2]["config"] == {"agent": {"reasoning_effort": ""}}  # 지우기 = 빈 값(Hermes 기본), `agent`의 다른 키는 건드리지 않는다


@pytest.mark.parametrize("patch", [
    {"model": None}, {"model": ""}, {"model": {"provider": "example-provider", "default": "model-example-1"}}, {"model": "model-example-1"},
    {"model": None, "agent": {"reasoning_effort": "low"}}, {"approvals": {"mode": "off"}, "model": None},
])
def test_adapter_update_config_never_sends_a_model_key_and_sends_nothing_at_all(hermes_app, patch):
    """B1: `model: ""`는 Hermes가 model 섹션 전체를 덮어쓴다. 구조적으로 막아 어떤 입력도 PUT 본문에 model을 싣지 못한다."""
    from hejo_app.adapter import GatewayAdapter

    adapter = GatewayAdapter()
    with pytest.raises(ValueError):
        adapter.update_config("atlas", patch)
    assert [item for item in hermes_app["seen"] if item[0] == "PUT /api/config"] == []  # 아무것도 나가지 않았다
    adapter.update_config("atlas", {"agent": {"reasoning_effort": "none"}, "approvals": {"mode": "off"}})
    for item in hermes_app["seen"]:
        if item[0] == "PUT /api/config":
            assert "model" not in item[2]["config"]


def test_unavailable_hermes_raises_from_the_new_admin_calls(monkeypatch):
    import sys

    from hejo_app.adapter import GatewayAdapter

    monkeypatch.setitem(sys.modules, "hermes_cli", None)
    adapter = GatewayAdapter()
    for call in (lambda: adapter.get_agent_config("a"), lambda: adapter.set_model("a", "p", "m"), lambda: adapter.update_config("a", {})):
        with pytest.raises(HermesUnavailable):
            call()
