"""사용자 메시지부터 기존 직원 턴까지. 실제 검색과 외부 발송은 하지 않는다."""
import re

from harness import async_test, make_env, messages, new_topic, send

REQUEST = "내일부터 오전9시에 매일 국내스포츠관련기사 검색해서 정보 파악하고 요약해서 나한테 알려줘"


@async_test
async def test_project_actions_and_new_employee_daily(hermes_home):
    async with make_env(hermes_home) as env:
        project, topic = await new_topic(env)
        for request, expected in (("프로젝트 이름을 새 작업으로 바꿔줘", "저장 완료"),
                                  ("주제 제목을 스포츠로 바꿔줘", "저장 완료"),
                                  ("개발자 example3 고용해줘", "고용과 배치"),
                                  ("example3 담당자로 지정해줘", "저장 완료")):
            proposal = await ask(env, topic, request)
            assert "설정 확인" in proposal, proposal
            assert expected in await ask(env, topic, re.search(r"설정 확인 [0-9]{6}", proposal)[0])
        assert "스포츠" in await ask(env, topic, "주제 목록")
        assert "새 작업" in await ask(env, topic, "프로젝트 목록")
        assert "example3" in await ask(env, topic, "프로젝트 정보")
        proposal = await ask(env, topic, REQUEST, "example3")
        assert "모든 주제" in proposal and "web" not in env.fake.profile_toolsets["example3"]
        confirm = re.search(r"예약 확인 [0-9]{6}", proposal)[0]
        assert "첫 실행" in await ask(env, topic, confirm, "example3")
        assert "web" in env.fake.profile_toolsets["example3"]
        env.fake.profile_toolsets["example3"].remove("web")
        env.clock.advance(86400)
        await env.runtime.service.tick_daily()
        await env.idle()
        assert not env.fake.calls_of("run_turn")
        assert any("오늘 검색을 실행하지 못했습니다" in m["text"] for m in await messages(env, topic))


@async_test
async def test_persistent_job_skips_old_days_and_archived_topic(hermes_home):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        env.fake.profile_toolsets["mira"] = {"web"}
        preview = await ask(env, topic, REQUEST)
        await ask(env, topic, re.search(r"예약 확인 [0-9]{6}", preview)[0])
    async with make_env(hermes_home, fake=env.fake, clock=env.clock) as restarted:
        restarted.clock.advance(3 * 86400 - 1)
        await restarted.runtime.service.tick_daily()
        await restarted.idle()
        assert not restarted.fake.calls_of("run_turn")
        restarted.clock.advance(1)
        await restarted.runtime.service.tick_daily()
        await restarted.idle()
        assert len(restarted.fake.calls_of("run_turn")) == 1
        restarted.runtime.store.run("UPDATE topics SET archived=1 WHERE id=?", (topic,))
        restarted.clock.advance(86400)
        await restarted.runtime.service.tick_daily()
        await restarted.idle()
        assert len(restarted.fake.calls_of("run_turn")) == 1


async def ask(env, topic, text, profile="mira"):
    await send(env, topic, text, [profile])
    await env.idle()
    reply = max(await messages(env, topic), key=lambda row: row["seq"])
    assert reply["author_profile"] == profile and reply["state"] == "completed", reply
    return reply["text"]


@async_test
async def test_daily_delivery_and_cancel(hermes_home):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        env.fake.profile_toolsets["mira"] = {"web"}
        preview = await ask(env, topic, REQUEST)
        assert "2026-01-02 09:00" in preview
        confirm = re.search(r"예약 확인 [0-9]{6}", preview)[0]
        assert "만료" in await ask(env, topic, confirm, "atlas")
        saved = await ask(env, topic, confirm)
        cancel = re.search(r"예약 취소 [0-9a-f]{10}", saved)[0]
        assert "만료" in await ask(env, topic, confirm)
        assert "국내스포츠" in await ask(env, topic, "예약 목록")
        tick = env.runtime.service.tick_daily
        env.clock.advance(86399)
        await tick()
        assert not env.fake.calls_of("run_turn")
        env.clock.advance(1)
        await tick()
        await tick()
        await env.idle()
        calls = env.fake.calls_of("run_turn")
        assert len(calls) == 1 and calls[0]["profile"] == "mira"
        assert "국내스포츠" in calls[0]["text"] and "내일부터" not in calls[0]["text"]
        assert "취소했습니다" in await ask(env, topic, cancel)
        env.clock.advance(86400)
        await tick()
        await env.idle()
        assert len(env.fake.calls_of("run_turn")) == 1


@async_test
async def test_hired_and_existing_can_enable_search_without_settings(hermes_home):
    async with make_env(hermes_home) as env:
        project, topic = await new_topic(env)
        await env.ok(await env.post("/hire", {"template": "developer", "name": "example2",
                                            "display_name": "Example", "project_id": project}), 201)
        for profile in ("mira", "example2"):
            preview = await ask(env, topic, "웹 검색을 켜줘" if profile == "mira" else "도구 web 켜줘", profile)
            confirm = re.search(r"설정 확인 [0-9]{6}", preview)[0]
            assert "web" in await ask(env, topic, confirm, profile)
            assert "web" in env.fake.profile_toolsets[profile]
            assert "예약 확인" in await ask(env, topic, REQUEST, profile)
        assert not env.fake.calls_of("run_turn")
