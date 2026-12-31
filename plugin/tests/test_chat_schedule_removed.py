"""채팅 글은 예약을 만들지도 보지도 지우지도 않는다(계약 1.12절). 예약처럼 보이는 글도 원문 그대로 직원에게 가고, 이미 있던
매일 예약은 계속 돈다. 글을 실제로 쓴 이(계약 10절 `messages.written_by`)는 서버만 정한다.
"""

from __future__ import annotations

import pytest

from finance_agent_util import assign, finance_session
from harness import async_test, make_env, messages, new_topic, send
from head.test_acceptance_delegation import ask_head, delegations, stage, tool, turns

HEAD, STAFF = "mira", "atlas"
# 막혔던 첫 글과 같은 모양: 여러 줄 가운데 한 줄이 예약 문장이다
MANY_LINES = ("화면 문구를 이렇게 바꿔 주세요.\n\n- 제목: 아침 소식\n- 본문: 아래 줄 그대로\n"
              "매일 오전 9시 뉴스 검색해서 알려줘\n\n다른 줄은 그대로 둡니다.")
TEXTS = [
    MANY_LINES,
    "매일 오전 10시에 어제 회의를 정리해 줘",
    "내일부터 오전9시에 매일 국내스포츠관련기사 검색해서 정보 파악하고 요약해서 나한테 알려줘",
    "매일 25시에 정리해 줘",
    "예약 확인 342878",
    "예약 확인",
    "예약 목록",
    "예약 취소 0123456789",
    "예약 취소 0123456789ab",
    "예약 취소",
]
JOB = "0123456789"


async def head_and_staff(env) -> tuple[str, str]:
    """헤드 하나와 일반 직원 하나가 있는 프로젝트. (프로젝트, 주제)."""
    revision = (await env.ok(await env.get("/head")))["revision"]
    await env.ok(await env.put("/head", {"profile": HEAD, "revision": revision}))
    return await new_topic(env, (HEAD, STAFF))


def nothing_reserved(env) -> None:
    store = env.runtime.store
    assert [store.scalar(f"SELECT COUNT(*) FROM {table}") for table in ("daily_jobs", "schedule_jobs")] == [0, 0]
    assert env.cron.calls == [] and env.cron.stored == {}


def written(env, message_id: str) -> str | None:
    return env.runtime.store.scalar("SELECT written_by FROM messages WHERE id = ?", (message_id,))


# -- 예약처럼 보이는 글 ---------------------------------------------------------------------------------------------------
@pytest.mark.parametrize("profile", [HEAD, STAFF])
@pytest.mark.parametrize("text", TEXTS)
@async_test
async def test_text_that_looks_like_a_reservation_goes_to_the_staff_verbatim(hermes_home, text, profile):
    async with make_env(hermes_home) as env:
        project, topic = await head_and_staff(env)
        await send(env, topic, text, [profile])
        started = await env.ok(await env.post(f"/projects/{project}/topics/start", {"text": text, "to": [profile]}), 201)
        await env.idle()
        assert [turn["text"] for turn in turns(env, profile)] == [text, text]
        for where in (topic, started["topic"]["id"]):
            said, reply = await messages(env, where)
            assert said["text"] == text and (reply["state"], reply["text"]) == ("completed", f"{profile}의 답: {text}")
        nothing_reserved(env)


@async_test
async def test_staff_are_told_where_a_reservation_can_be_made(hermes_home):
    async with make_env(hermes_home) as env:
        _, topic = await head_and_staff(env)
        for profile, told in ((HEAD, "schedule_*"), (STAFF, "예약은 헤드에게 말해 주세요")):
            await send(env, topic, "예약 목록", [profile])
            await env.idle()
            guide = turns(env, profile)[-1]["context_block"]
            assert told in guide and "금융 예약은 헤드가 금융 총괄에게 맡깁니다" in guide


@async_test
async def test_text_the_head_hands_over_reaches_the_staff_verbatim(hermes_home):
    async with make_env(hermes_home) as env:
        project, topic = await stage(env)
        _, session, gate = await ask_head(env, topic, "atlas에게 그대로 전해 줘")
        assert tool(session, action="connect", profile="atlas", project_id=project, title="문구", instruction=MANY_LINES)["ok"]
        gate.open()
        await env.idle()
        assert [turn["text"] for turn in turns(env, "atlas")] == [MANY_LINES]
        assert written(env, delegations(env)[0]["target_message_id"]) == "head"
        nothing_reserved(env)


# -- 이미 있던 매일 예약 --------------------------------------------------------------------------------------------------
@async_test
async def test_an_existing_finance_reservation_keeps_running_until_its_topic_goes(hermes_home):
    """옛 금융 예약은 Hermes 신호로 옮긴 뒤에도 원래 금융 대화의 세션에서 돈다."""
    async with make_env(hermes_home) as env:
        await assign(env, HEAD)
        topic, session = await finance_session(env, HEAD)
        store, service = env.runtime.store, env.runtime.service
        store.run("INSERT INTO daily_jobs(id, topic_id, profile, prompt, due) VALUES (?, ?, ?, '어제 쓴 돈을 알려 줘', ?)",
                  (JOB, topic, HEAD, "2026-01-01T01:00:00Z"))  # 시험 시계(서울 09:00)의 한 시간 뒤
        await service.schedules.tick()
        job, = env.cron.jobs(HEAD)
        assert job.name == "금융 예약" and job.next_run_at == "2026-01-01T01:00:00Z"

        async def ran() -> list[dict]:
            env.cron.fire_due()
            await service.tick_daily()
            await service.schedules.tick()
            await service.schedules.tick()
            await env.idle()
            return [turn for turn in turns(env, HEAD) if turn["text"].startswith(f"[HEJO 매일 실행 {job.id}]")]

        env.clock.advance(3599)
        assert await ran() == []
        env.clock.advance(1)
        first, = await ran()
        assert first["session"] == session and "어제 쓴 돈을 알려 줘" in first["text"]
        asked = next(m for m in await messages(env, topic) if m["text"] == first["text"])
        assert written(env, asked["id"]) == "system"
        env.clock.advance(86399)
        assert len(await ran()) == 1
        env.clock.advance(1)
        assert len(await ran()) == 2

        await env.ok(await env.post(f"/topics/{topic}/archive"))
        env.clock.advance(86400)
        assert len(await ran()) == 2
        assert store.scalar("SELECT COUNT(*) FROM schedule_jobs WHERE signal='finance'") == 1
        await env.ok(await env.delete(f"/topics/{topic}"))
        assert store.scalar("SELECT COUNT(*) FROM schedule_jobs WHERE topic_id IS NOT NULL") == 0
        assert all("어제 쓴 돈" not in row["draft"] for row in store.all("SELECT draft FROM schedule_jobs WHERE draft IS NOT NULL"))
        assert store.scalar("SELECT COUNT(*) FROM daily_jobs") == 0
        await service.schedules.tick()
        assert not env.cron.stored and store.scalar("SELECT COUNT(*) FROM schedule_jobs") == 0


# -- 글을 실제로 쓴 이 ----------------------------------------------------------------------------------------------------
@pytest.mark.parametrize("claimed", ["head", "system", None])
@async_test
async def test_the_request_body_cannot_say_who_wrote_it(hermes_home, claimed):
    async with make_env(hermes_home) as env:
        project, topic = await new_topic(env)
        paths = (f"/topics/{topic}/messages", f"/projects/{project}/topics/start")
        body = {"text": "안녕하세요", "to": [STAFF]}
        for path in paths:
            refused = await env.post(path, {**body, "written_by": claimed})
            assert refused.status_code == 400 and refused.json()["error"]["code"] == "invalid_request"
        assert env.runtime.store.scalar("SELECT COUNT(*) FROM messages") == 0
        for path in paths:
            sent = await env.ok(await env.post(path, body), 201)
            assert written(env, sent["message"]["id"]) == "user" and "written_by" not in sent["message"]
        await env.idle()
        said, reply = await messages(env, topic)
        assert "written_by" not in said and "written_by" not in reply and written(env, reply["id"]) is None


@async_test
async def test_sending_again_keeps_the_first_writer(hermes_home):
    async with make_env(hermes_home) as env:
        project, topic = await new_topic(env)
        service = env.runtime.service
        body = {"text": "안녕하세요", "to": [STAFF], "client_message_id": "c-1"}
        sent = service.send_message(topic, body, written_by="system")
        assert service.send_message(topic, body, written_by="user") == sent
        assert written(env, sent["message"]["id"]) == "system"

        started = await service.start_topic(project, body, written_by="system")
        assert await service.start_topic(project, body, written_by="user") == started
        assert written(env, started["message"]["id"]) == "system"
        await env.idle()
        assert len(turns(env, STAFF)) == 2


@async_test
async def test_an_unknown_writer_stays_unknown(hermes_home):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        sent = env.runtime.service.send_message(topic, {"text": "예약 목록", "to": [STAFF]})
        await env.idle()
        assert written(env, sent["message"]["id"]) is None and turns(env, STAFF)[-1]["text"] == "예약 목록"
