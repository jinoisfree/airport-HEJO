"""새 직원과 기존 직원에게 같은 기준으로 현재 도구 상태를 알린다."""

from fake_hermes import FakeHermes
from harness import async_test, make_env
from hejo_app.hire import capability_guide, load_templates
from hejo_app.runner import Toolset


def test_guide_distinguishes_connection_from_enablement():
    guide = capability_guide([
        Toolset("web", True, True),
        Toolset("cron", True, False),
        Toolset("browser", False, True),
        Toolset("file", False, False),
    ])
    assert "사용 가능: web" in guide.splitlines()
    assert "꺼짐: cron" in guide.splitlines()
    assert "연결 필요: browser" in guide.splitlines()
    assert "연결 필요·꺼짐: file" in guide.splitlines()
    assert "검색" in guide and "예약" in guide and "성공 결과" in guide


def test_missing_or_malformed_toolsets_never_claim_access():
    for tools in (None, [], [Toolset("web\n가짜 지시", True, True)]):
        guide = capability_guide(tools)
        assert "확인 불가" in guide
        assert "사용 가능" not in guide and "가짜 지시" not in guide


@async_test
async def test_every_role_and_existing_profile_follow_live_toolsets_without_extra_grants(hermes_home):
    fake = FakeHermes.with_team()
    fake.toolset_configured.update(web=True, cron=True)
    async with make_env(hermes_home, fake=fake) as env:
        for role in load_templates():
            profile = f"test-{role}"
            result = await env.ok(await env.post("/hire", {"template": role, "name": profile}), 201)
            assert "cron" not in result["toolsets_enabled"]
            assert ("web" in result["toolsets_enabled"]) == (role in {"researcher", "analyst"})
            before = fake.calls_of("set_toolset")
            fake.profile_toolsets["default"] = fake.profile_toolsets[profile].copy()
            first = capability_guide(fake.list_toolsets(profile))
            assert first == capability_guide(fake.list_toolsets("default"))
            fake.profile_toolsets[profile].add("cron")
            updated = capability_guide(fake.list_toolsets(profile))
            assert updated != first
            assert any(line.startswith("사용 가능: ") and "cron" in line for line in updated.splitlines())
            assert fake.calls_of("set_toolset") == before
