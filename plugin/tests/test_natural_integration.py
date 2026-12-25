"""사용자 메시지부터 직원 턴과 Hermes 예약까지(계약 1.12절). 실제 검색과 외부 발송은 하지 않는다."""
import itertools
import json
import re
import threading

import pytest

from fake_hermes import Complete
from finance_agent_util import assign, finance_session
from harness import async_test, make_env, messages, new_topic, send
from hejo_app.runner import HermesError, HermesUnavailable
from seed import Seeder

# 시험 시계는 서울 2026-01-01 09:00에서 시작한다
REQUEST = "내일부터 오전9시에 매일 국내스포츠관련기사 검색해서 정보 파악하고 요약해서 나한테 알려줘"
PLAIN = "매일 오전 10시에 어제 회의를 정리해 줘"
FRESH = "매번 새로 시작하므로 이 대화의 앞 내용은 몰라요"
OLD = "0123456789"


async def ask(env, topic, text, profile="mira"):
    await send(env, topic, text, [profile])
    await env.idle()
    reply = max(await messages(env, topic), key=lambda row: row["seq"])
    assert reply["author_profile"] == profile and reply["state"] == "completed", reply
    return reply["text"]


async def confirm(env, topic, text=PLAIN, profile="mira"):
    preview = await ask(env, topic, text, profile)
    return await ask(env, topic, re.search(r"예약 확인 [0-9]{6}", preview)[0], profile)


def number(text):
    return re.search(r"예약 취소 ([0-9a-f]{12})’", text)[1]


def old_row(env, topic):
    env.runtime.store.run("INSERT INTO daily_jobs(id, topic_id, profile, prompt, due) VALUES (?, ?, 'mira', '지난 일을 정리해 줘', ?)",
                          (OLD, topic, "2026-01-02T00:00:00Z"))


def old_count(env):
    return env.runtime.store.scalar("SELECT COUNT(*) FROM daily_jobs")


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
        saved = await ask(env, topic, re.search(r"예약 확인 [0-9]{6}", proposal)[0], "example3")
        assert "web" in env.fake.profile_toolsets["example3"]
        assert list(env.cron.stored) == [("example3", number(saved))]


@async_test
async def test_hired_and_existing_can_enable_search_without_settings(hermes_home):
    async with make_env(hermes_home) as env:
        project, topic = await new_topic(env)
        await env.ok(await env.post("/hire", {"template": "developer", "name": "example2",
                                            "display_name": "Example", "project_id": project}), 201)
        for profile in ("mira", "example2"):
            preview = await ask(env, topic, "웹 검색을 켜줘" if profile == "mira" else "도구 web 켜줘", profile)
            command = re.search(r"설정 확인 [0-9]{6}", preview)[0]
            assert "web" in await ask(env, topic, command, profile)
            assert "web" in env.fake.profile_toolsets[profile]
            assert "예약 확인" in await ask(env, topic, REQUEST, profile)
        assert not env.fake.calls_of("run_turn")


# -- 만들기 -----------------------------------------------------------------------------------------------------------
@async_test
async def test_confirmed_request_becomes_one_hermes_reservation(hermes_home):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        env.fake.profile_toolsets["mira"] = {"web"}
        preview = await ask(env, topic, REQUEST)
        assert "2026-01-02 09:00" in preview and "국내스포츠" in preview and FRESH in preview
        assert env.cron.calls == []  # 확인 전에는 만들지 않는다
        command = re.search(r"예약 확인 [0-9]{6}", preview)[0]
        assert "만료" in await ask(env, topic, command, "atlas")
        assert "만료" in await ask(env, topic, "예약 확인")
        saved = await ask(env, topic, command)
        assert "첫 실행 2026-01-02 09:00 (한국)" in saved and FRESH in saved
        assert "만료" in await ask(env, topic, command)  # 번호는 한 번만 쓴다

        job_id = number(saved)
        (profile, stored_id), entry = next(iter(env.cron.stored.items()))
        assert (len(env.cron.stored), profile, stored_id) == (1, "mira", job_id)
        assert (entry.draft.schedule, entry.draft.timezone) == ("0 9 * * *", "Asia/Seoul")
        assert "국내스포츠" in entry.draft.prompt and "내일부터" not in entry.draft.prompt
        said = next(m for m in await messages(env, topic) if m["text"] == command and m["recipients"] == ["mira"])
        row = env.runtime.service.schedules.book.by_key(f"msg:{said['id']}")
        assert (row.owner, row.topic_id, row.job_id) == ("chat", topic, job_id)
        assert old_count(env) == 0 and not env.fake.calls_of("run_turn")


@async_test
async def test_daily_result_arrives_once_a_day_until_cancelled(hermes_home):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        job_id = number(await confirm(env, topic, "내일부터 매일 오전 9시에 어제 회의를 정리해 줘"))

        async def hour():
            env.cron.fire_due("정리한 답")
            await env.runtime.service.tick_daily()
            await env.runtime.service.schedules.tick()
            env.clock.advance(3600)

        async def answers():
            return [m for m in await messages(env, topic) if m["text"] == "정리한 답"]

        for _ in range(24):
            await hour()
        assert await answers() == []  # 첫 실행일 전에는 돌지 않는다
        for _ in range(48):
            await hour()
        assert [m["schedule"]["job_id"] for m in await answers()] == [job_id, job_id]
        assert not env.fake.calls_of("run_turn")
        assert "취소했습니다" in await ask(env, topic, f"예약 취소 {job_id}")
        assert env.cron.stored == {} and "등록한 예약이 없습니다" in await ask(env, topic, "예약 목록")
        for _ in range(24):
            await hour()
        assert len(await answers()) == 2


@async_test
async def test_confirmation_expires_after_five_minutes(hermes_home):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        for seconds, made in ((299, 1), (300, 1)):
            preview = await ask(env, topic, PLAIN)
            env.clock.advance(seconds)
            reply = await ask(env, topic, re.search(r"예약 확인 [0-9]{6}", preview)[0])
            assert ("첫 실행" in reply) is (seconds == 299) and len(env.cron.stored) == made
        preview = await ask(env, topic, PLAIN)
        assert "취소했습니다" in await ask(env, topic, "예약 취소")
        assert "만료" in await ask(env, topic, re.search(r"예약 확인 [0-9]{6}", preview)[0])


@pytest.mark.parametrize("failure, reason", [
    (HermesUnavailable("끊김"), "연결하지 못해"),
    (HermesError("이미 지난 시각입니다."), "이미 지난 시각입니다."),
])
@async_test
async def test_a_failed_reservation_is_reported_and_leaves_nothing(hermes_home, failure, reason):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        env.cron.fail("create", failure)
        reply = await confirm(env, topic)
        assert "만들지 못했어요" in reply and reason in reply and "첫 실행" not in reply
        assert env.cron.stored == {} and old_count(env) == 0  # 옛 길로 몰래 만들지 않는다
        assert "등록한 예약이 없습니다" in await ask(env, topic, "예약 목록")


@pytest.mark.parametrize("happened", [True, False])
@async_test
async def test_an_unconfirmed_reservation_claims_neither_success_nor_failure(hermes_home, happened):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        preview = await ask(env, topic, PLAIN)
        real = env.cron.create

        def lost(*args):
            """만들기의 답과 그 뒤의 확인을 함께 잃는다."""
            if happened:
                real(*args)
            env.cron.fail("jobs", HermesUnavailable("끊김"))
            raise HermesUnavailable("끊김")

        env.cron.create = lost
        reply = await ask(env, topic, re.search(r"예약 확인 [0-9]{6}", preview)[0])
        assert "예약이 됐는지 확인하고 있어요" in reply and "첫 실행" not in reply and "못했" not in reply
        listed = await ask(env, topic, "예약 목록")
        assert "확인 중" in listed and "어제 회의를 정리해 줘" in listed
        await env.runtime.service.schedules.tick()
        env.clock.advance(301)
        await env.runtime.service.schedules.tick()
        listed = await ask(env, topic, "예약 목록")
        assert ("다음 실행 2026-01-01 10:00 (한국)" in listed) is happened
        assert ("등록한 예약이 없습니다" in listed) is not happened
        assert old_count(env) == 0


@async_test
async def test_retrying_the_same_confirmation_does_not_make_a_second(hermes_home):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        schedules = env.runtime.service.schedules
        real = schedules.make

        def broken(*args, **kwargs):
            real(*args, **kwargs)
            raise RuntimeError("답하기 전에 끊김")

        schedules.make = broken
        preview = await ask(env, topic, PLAIN)
        sent = await send(env, topic, re.search(r"예약 확인 [0-9]{6}", preview)[0], ["mira"])
        await env.idle()
        await env.ok(await env.post(f"/deliveries/{sent['deliveries'][0]['id']}/retry"), 201)
        await env.idle()
        reply = max(await messages(env, topic), key=lambda row: row["seq"])
        (_, job_id), = env.cron.stored
        assert reply["state"] == "completed" and job_id in reply["text"] and env.cron.names().count("create") == 1


@async_test
async def test_hermes_calls_run_off_the_web_loop(hermes_home):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        seen = {}
        for name in ("jobs", "create", "resume", "remove"):
            def spy(*args, _real=getattr(env.cron, name), _name=name):
                seen.setdefault(_name, set()).add(threading.current_thread())
                return _real(*args)
            setattr(env.cron, name, spy)
        saved = await confirm(env, topic)
        await ask(env, topic, "예약 목록")
        await ask(env, topic, f"예약 취소 {number(saved)}")
        assert set(seen) == {"jobs", "create", "resume", "remove"}
        assert threading.current_thread() not in set().union(*seen.values())


# -- 목록과 취소 --------------------------------------------------------------------------------------------------------
@async_test
async def test_list_shows_old_and_new_reservations_of_this_topic_and_staff(hermes_home):
    async with make_env(hermes_home) as env:
        project, topic = await new_topic(env)
        old_row(env, topic)
        first = number(await confirm(env, topic))
        waiting = number(await confirm(env, topic, "내일부터 매일 오후 6시에 하루를 돌아봐 줘"))
        other = number(await confirm(env, topic, PLAIN, "atlas"))
        listed = await ask(env, topic, "예약 목록")
        assert f"{OLD} · 매일 2026-01-02 09:00부터 (한국) · 지난 일을 정리해 줘" in listed
        assert f"{first} · 다음 실행 2026-01-01 10:00 (한국) · 어제 회의를 정리해 줘" in listed
        assert f"{waiting} · 다음 실행 2026-01-02 18:00 (한국) · 하루를 돌아봐 줘" in listed
        assert other not in listed and len(listed.splitlines()) == 3

        env.cron.pause("mira", first)
        assert f"{first} · 멈춤 · " in await ask(env, topic, "예약 목록")
        env.cron.fail("jobs", HermesUnavailable("끊김"))
        listed = await ask(env, topic, "예약 목록")
        assert OLD in listed and first in listed and "확인하지 못했어요" in listed
        env.cron.remove("mira", first)  # 다른 곳에서 지웠다
        assert first not in await ask(env, topic, "예약 목록")


@async_test
async def test_cancel_accepts_old_numbers_before_and_after_the_move(hermes_home):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        old_row(env, topic)
        assert "해당 예약이 없습니다" in await ask(env, topic, f"예약 취소 {OLD}", "atlas")
        assert "취소했습니다" in await ask(env, topic, f"예약 취소 {OLD}")
        assert old_count(env) == 0 and env.cron.calls == []

        env.clock.advance(3600)
        old_row(env, topic)
        await env.runtime.service.schedules.tick()
        assert old_count(env) == 0 and len(env.cron.stored) == 1
        assert "해당 예약이 없습니다" in await ask(env, topic, f"예약 취소 {OLD}", "atlas")
        assert "취소했습니다" in await ask(env, topic, f"예약 취소 {OLD}")
        assert env.cron.stored == {} and "해당 예약이 없습니다" in await ask(env, topic, f"예약 취소 {OLD}")


@async_test
async def test_artifact_refresh_stays_with_hejo_and_can_be_cancelled_in_chat(hermes_home):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        env.fake.script("mira", Complete('````hejo-artifact id="plan" type="document" title="일정"\n# 첫날\n````\n'))
        await ask(env, topic, "일정 짜줘")
        artifact = (await env.ok(await env.get("/artifacts")))["items"][0]
        await env.ok(await env.request("PATCH", f"/artifacts/{artifact['id']}", body={"daily": True}))
        env.clock.advance(3600)
        await env.runtime.service.schedules.tick()
        listed = await ask(env, topic, "예약 목록")
        assert "매일 2026-01-02 08:00부터 (한국)" in listed and "일정" in listed and env.cron.stored == {}
        assert "취소했습니다" in await ask(env, topic, f"예약 취소 {listed.split()[0]}")
        assert (await env.ok(await env.get(f"/artifacts/{artifact['id']}")))["artifact"]["daily"] is False


@async_test
async def test_cancelling_while_moving_leaves_no_reservation(hermes_home):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        env.clock.advance(3600)
        old_row(env, topic)
        env.cron.fail("create", HermesUnavailable("끊김"), after=True)  # Hermes에는 생겼는데 번호를 적지 못했다
        tick = env.runtime.service.schedules.tick
        await tick()
        assert len(env.cron.stored) == 1 and old_count(env) == 1
        assert (await ask(env, topic, "예약 목록")).splitlines() == [f"{OLD} · 매일 2026-01-02 09:00부터 (한국) · 지난 일을 정리해 줘"]
        assert "취소했습니다" in await ask(env, topic, f"예약 취소 {OLD}")
        await tick()
        assert env.cron.stored == {} and "등록한 예약이 없습니다" in await ask(env, topic, "예약 목록")


@async_test
async def test_a_cancel_that_cannot_be_confirmed_is_not_called_done(hermes_home):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        job_id = number(await confirm(env, topic))
        env.cron.fail("remove", HermesUnavailable("끊김"))
        reply = await ask(env, topic, f"예약 취소 {job_id}")
        assert "확인하지 못했어요" in reply and "취소했습니다" not in reply
        assert job_id in await ask(env, topic, "예약 목록")
        assert "취소했습니다" in await ask(env, topic, f"예약 취소 {job_id}") and env.cron.stored == {}


# -- 도구가 대화의 세션에 묶인 직원 ----------------------------------------------------------------------------------------
@async_test
async def test_finance_reservations_run_in_the_finance_topic(hermes_home):
    """가계부 도구는 금융 주제의 세션에서만 되므로 Hermes 예약으로 만들지 않는다."""
    async with make_env(hermes_home) as env:
        await assign(env, "mira")
        topic, _ = await finance_session(env, "mira")
        preview = await ask(env, topic, "매일 오전 10시에 어제 쓴 돈을 알려 줘")
        assert FRESH not in preview
        saved = await ask(env, topic, re.search(r"예약 확인 [0-9]{6}", preview)[0])
        old_id = re.search(r"예약 취소 ([0-9a-f]{10})’", saved)[1]
        assert "첫 실행 2026-01-01 10:00 (한국)" in saved and FRESH not in saved and old_id in await ask(env, topic, "예약 목록")
        for _ in range(25):
            env.clock.advance(3600)
            await env.runtime.service.schedules.tick()
            await env.runtime.service.tick_daily()
            await env.idle()
        asked = [m for m in await messages(env, topic) if m["text"].startswith(f"[HEJO 매일 실행 {old_id}]")]
        assert len(asked) == 2 and env.cron.calls == []
        assert "취소했습니다" in await ask(env, topic, f"예약 취소 {old_id}") and old_count(env) == 0


@async_test
async def test_the_head_is_told_what_a_reservation_cannot_do(hermes_home):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        assert "헤드 기억" not in await ask(env, topic, PLAIN)
        revision = (await env.ok(await env.get("/head")))["revision"]
        await env.ok(await env.put("/head", {"profile": "mira", "revision": revision}))
        preview = await ask(env, topic, PLAIN)
        assert FRESH in preview and "헤드 기억" in preview


# -- 관리 입력이 아닌 것 --------------------------------------------------------------------------------------------------
@pytest.mark.parametrize("text", ["예약 확인 메일을 써 줘", "예약 취소 규정을 정리해 줘", "예약 목록 화면을 설명해 줘", "오늘 뉴스 요약해 줘"])
@async_test
async def test_ordinary_sentences_go_to_the_staff(hermes_home, text):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        assert await ask(env, topic, text) == f"mira의 답: {text}"
        assert env.cron.calls == []


@async_test
async def test_only_the_users_own_text_to_one_staff_makes_a_reservation(hermes_home):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        service, store = env.runtime.service, env.runtime.store
        command = re.search(r"예약 확인 [0-9]{6}", await ask(env, topic, PLAIN))[0]
        seed, seq = Seeder(env.runtime), itertools.count(100)

        async def natural(message_id, text, **columns):
            seed.user_message(message_id, topic, next(seq), text, columns.pop("recipients", ["mira"]))
            for name, value in columns.items():
                store.run(f"UPDATE messages SET {name} = ? WHERE id = ?", (value, message_id))
            row = store.one("SELECT * FROM topics WHERE id = ?", (topic,))
            return await service.natural(row, "mira", store.one("SELECT * FROM messages WHERE id = ?", (message_id,)))

        by_head = json.dumps({"head_profile": "atlas", "origin_topic_id": topic, "origin_message_id": "m", "authored": "head"})
        for index, text in enumerate((PLAIN, command, "예약 목록", f"예약 취소 {OLD}")):
            assert await natural(f"head{index}", text, head_route=by_head) == (None, "")
        assert await natural("two", command, recipients=["mira", "atlas"]) == (None, "")
        assert await natural("agent", command, author_kind="agent") == (None, "")
        assert env.cron.calls == [] and old_count(env) == 0
        assert "첫 실행" in await ask(env, topic, command)  # 대기 중인 확인은 그대로 남아 있었다


# -- 옛 실행기 ----------------------------------------------------------------------------------------------------------
@async_test
async def test_old_runner_still_runs_rows_that_are_not_moved(hermes_home):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        old_row(env, topic)
    async with make_env(hermes_home, fake=env.fake, clock=env.clock) as restarted:
        tick = restarted.runtime.service.tick_daily

        async def turns():
            await tick()
            await tick()  # 같은 날 두 번 실행하지 않는다
            await restarted.idle()
            return restarted.fake.calls_of("run_turn")

        restarted.clock.advance(3 * 86400 - 1)
        assert not await turns()  # 지난 날짜는 건너뛴다
        restarted.clock.advance(1)
        calls = await turns()
        assert len(calls) == 1 and calls[0]["profile"] == "mira" and "지난 일을 정리해 줘" in calls[0]["text"]
        restarted.runtime.store.run("UPDATE daily_jobs SET prompt = '뉴스를 검색해 줘'")
        restarted.clock.advance(86400)
        assert len(await turns()) == 1
        assert any("오늘 검색을 실행하지 못했습니다" in m["text"] for m in await messages(restarted, topic))
        restarted.runtime.store.run("UPDATE topics SET archived=1 WHERE id=?", (topic,))
        restarted.clock.advance(86400)
        assert len(await turns()) == 1
