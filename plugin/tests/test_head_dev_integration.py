"""헤드 채팅에서 맡긴 개발이 실제 조립(`runtime._attach_local_studio`)을 거쳐 앱까지 닿는 길.

보호하는 계약: 1.9.1절 `hejo_head`의 `dev_*`가 쓰는 창구, 5절 `Topic.dev_link`, 6절 `card_topics`·**헤드 주제와의 짝**, 11.3절
`topic.updated`. 갈래별 시험(`tests/studio/test_head_link.py`, `tests/test_dev_link_views.py`, `tests/head/test_tool_dev.py`)은 서로를
대역으로 쓴다. 여기서는 실제 채팅 서비스·실제 개발 작업 서비스·실제 주제 응답을 한 번에 잇고, 개발 세션(Paseo)만 가짜다.
"""

from __future__ import annotations

import asyncio
import json
from types import SimpleNamespace

from harness import async_test, make_env, messages, new_topic, settle
from hejo_app import runtime
from hejo_app.errors import ApiError
from hejo_app.studio.development import JobService
from hejo_app.studio.development.lead import HEAD_MARK
from hejo_app.studio.development import Caller

SERVER = "local"
LEAD = "atlas"
HEAD_PROFILE = "mira"
READY = {"state": "ready", "message": "", "guide_url": None}


class Sessions:
    """개발 세션 연결부 대역. 이 시험은 발주하지 않으므로 모델 목록만 답한다."""

    supports_compact = False

    def catalog(self):
        return [dict(id="model-example", label="Model Example", reasoning=[dict(id="medium", label="Medium")],
                     default_reasoning="medium")]


async def attached(env, tmp_path):
    """실제 조립으로 개발 작업 서비스를 붙이고, 개발 세션·대상 정책·준비 상태만 대역으로 바꾼 뒤 팀장을 지정한다."""
    runtime._attach_local_studio(env.runtime)
    service = env.runtime.service
    jobs = service.studio_jobs
    target = SimpleNamespace(key="public", repository="example-public-repository", visibility="public", branch="main",
                             paths=("src",), checkout=str(tmp_path))
    jobs.connector, jobs.targets, jobs._readiness = Sessions(), lambda: {"public": target}, lambda: READY
    service.studio_chat.loop = asyncio.get_running_loop()
    caller = Caller(SERVER, frozenset({LEAD}))
    await asyncio.to_thread(jobs.command, caller, dict(command="lead_set", request_id="req_lead_1", profile=LEAD))
    return service, jobs


async def start(service, head, origin="msg_1", title="글자 크기 고치기", instruction="설정 창 글자를 키워 주세요"):
    return await asyncio.to_thread(lambda: service.head_dev.start(
        head_profile=HEAD_PROFILE, head_topic_id=head, origin_key=origin, title=title, instruction=instruction))


async def topic_of(env, topic_id):
    return await env.ok(await env.get(f"/topics/{topic_id}"))


def dev_events(env, seq, head):
    return [e for e in env.runtime.bus.replay_after(seq)
            if e.type == "topic.updated" and e.data["topic"]["id"] == head and e.data["reason"] == "status"]


def job_row(env, head):
    return env.runtime.store.one("SELECT * FROM studio_jobs WHERE head_topic_id = ?", (head,))


@async_test
async def test_head_start_reaches_the_lead_and_the_head_topic_shows_the_pair(hermes_home, tmp_path):
    """AC-01·06·07: 헤드의 창구로 맡기면 팀장 대화 주제 하나에 글 하나가 가고, 헤드 주제 응답과 갱신 이벤트에 짝이 실린다."""
    async with make_env(hermes_home) as env:
        service, _jobs = await attached(env, tmp_path)
        assert env.runtime.head.ops.dev() is service.head_dev              # 헤드 도구는 늦게 붙은 창구를 찾는다
        _pid, head = await new_topic(env, title="관제실")
        assert (await topic_of(env, head))["dev_link"] is None
        seq = env.runtime.bus.last_seq
        before = await messages(env, head)

        row = await start(service, head)
        await env.idle()
        await settle(env)

        lead_topic = await topic_of(env, row["topic_id"])
        assert row == {"topic_id": lead_topic["id"], "title": "글자 크기 고치기", "created": True,
                       "flight": lead_topic["flight_code"]}
        users = env.runtime.store.all("SELECT text FROM messages WHERE topic_id = ? AND author_kind = 'user'", (lead_topic["id"],))
        assert len(users) == 1 and HEAD_MARK in users[0]["text"] and users[0]["text"].endswith("설정 창 글자를 키워 주세요")
        link = (await topic_of(env, head))["dev_link"]
        assert link == {"job_id": job_row(env, head)["job_id"], "topic_id": lead_topic["id"], "flight": lead_topic["flight_code"],
                        "title": "글자 크기 고치기", "lead": LEAD, "attention": None, "stage": "intake", "status": "boarding",
                        "hold": None}
        assert lead_topic["dev_link"] is None
        events = dev_events(env, seq, head)
        assert events and events[-1].data["topic"]["dev_link"] == link
        assert events[-1].data["takeoff"] is False and events[-1].data["previous_status"] == events[-1].data["topic"]["status"]
        assert await messages(env, head) == before                          # 헤드 주제에는 글도 턴도 생기지 않는다

        listed = await asyncio.to_thread(service.head_dev.jobs, head)
        assert [(r["topic_id"], r["flight"], r["linked"], r["status"]) for r in listed] == [
            (lead_topic["id"], lead_topic["flight_code"], True, "boarding")]
        # 같은 글의 재시도는 같은 작업이고, 같은 헤드 주제의 다른 글로는 새 개발을 만들지 못한다(1:1).
        assert (await start(service, head))["topic_id"] == lead_topic["id"]
        try:
            await start(service, head, origin="msg_2", title="다른 개발")
            raise AssertionError("두 번째 개발이 만들어졌다")
        except ApiError as exc:
            assert exc.status == 409
        assert env.runtime.store.scalar("SELECT COUNT(*) FROM studio_jobs") == 1


@async_test
async def test_decision_wait_and_landing_reach_pending_and_events(hermes_home, tmp_path):
    """AC-18·23: 결정 대기는 `card_topics`와 이벤트로, 푸시 반영은 DEPARTED·landed로 보인다(작업 행의 값만 읽는다)."""
    async with make_env(hermes_home) as env:
        service, jobs = await attached(env, tmp_path)
        pid, head = await new_topic(env, title="관제실")
        await start(service, head)
        await env.idle()
        store = env.runtime.store
        job_id = job_row(env, head)["job_id"]
        assert (await env.ok(await env.get("/pending")))["card_topics"] == []

        seq = env.runtime.bus.last_seq
        store.run("UPDATE studio_jobs SET head_view = ? WHERE job_id = ?",
                  (json.dumps({"attention": "start", "stage": "plan", "failed": False}), job_id))
        await asyncio.to_thread(jobs._notify, head)                         # 작업 스레드가 커밋 뒤에 부르는 알림
        await settle(env)
        topic = await topic_of(env, head)
        assert (topic["dev_link"]["attention"], topic["dev_link"]["stage"], topic["dev_link"]["status"]) == ("start", "plan", "paging")
        assert (await env.ok(await env.get("/pending")))["card_topics"] == [
            {"project_id": pid, "topic_id": head, "created_at": topic["created_at"]}]
        assert dev_events(env, seq, head)[-1].data["topic"]["dev_link"] == topic["dev_link"]

        store.run("UPDATE studio_jobs SET state = 'completed', push_state = 'pushed' WHERE job_id = ?", (job_id,))
        landed = (await topic_of(env, head))["dev_link"]
        assert (landed["attention"], landed["stage"], landed["status"]) == (None, "landed", "departed")
        assert (await env.ok(await env.get("/pending")))["card_topics"] == []
        store.run("UPDATE studio_jobs SET push_state = NULL WHERE job_id = ?", (job_id,))
        assert (await topic_of(env, head))["dev_link"] is None              # 푸시 없이 완료 처리한 짝은 기본 모양이다


@async_test
async def test_deleting_either_topic_ends_the_pair(hermes_home, tmp_path):
    """AC-05·19: 헤드 주제를 지우면 작업은 남고 짝만 풀린다. 팀장 대화 주제가 사라진 짝은 대기로 세지 않는다."""
    async with make_env(hermes_home) as env:
        service, _jobs = await attached(env, tmp_path)
        store = env.runtime.store
        _pid, head = await new_topic(env, title="관제실")
        await start(service, head)
        await env.idle()
        job_id = job_row(env, head)["job_id"]
        assert await env.ok(await env.delete(f"/topics/{head}")) == {"id": head, "deleted": True}
        row = store.one("SELECT head_topic_id, head_view, head_hold, state FROM studio_jobs WHERE job_id = ?", (job_id,))
        assert tuple(row) == (None, None, None, "active")
        # 풀린 작업은 다른 헤드 주제의 후보다.
        _pid2, other = await new_topic(env, title="관제실 2", name="프로젝트 2")
        listed = await asyncio.to_thread(service.head_dev.jobs, other)
        assert [r["linked"] for r in listed] == [False]

        _pid3, third = await new_topic(env, title="관제실 3", name="프로젝트 3")
        lead = (await start(service, third, origin="msg_3", title="둘째 개발"))["topic_id"]
        await env.idle()
        store.run("UPDATE studio_jobs SET head_view = ? WHERE head_topic_id = ?",
                  (json.dumps({"attention": "push", "stage": "push", "failed": False}), third))
        assert JobService.head_waits(store.conn) == [third]
        store.run("DELETE FROM topics WHERE id = ?", (lead,))               # 'AI 개발실' 프로젝트를 지운 것과 같은 결과
        assert (await topic_of(env, third))["dev_link"] is None
        assert JobService.head_waits(store.conn) == []
        assert (await env.ok(await env.get("/pending")))["card_topics"] == []


@async_test
async def test_deleting_the_lead_topic_clears_the_head_topic_at_once(hermes_home, tmp_path):
    """AC-19: 팀장 대화 주제(와 그 작업)를 지우면 헤드 주제의 짝이 사라졌다는 갱신 이벤트가 바로 나간다."""
    async with make_env(hermes_home) as env:
        service, _jobs = await attached(env, tmp_path)
        _pid, head = await new_topic(env, title="관제실")
        lead = (await start(service, head))["topic_id"]
        await env.idle()
        await settle(env)
        assert (await topic_of(env, head))["dev_link"] is not None
        seq = env.runtime.bus.last_seq
        assert await env.ok(await env.delete(f"/topics/{lead}")) == {"id": lead, "deleted": True}
        await settle(env)
        assert env.runtime.store.scalar("SELECT COUNT(*) FROM studio_jobs") == 0
        events = dev_events(env, seq, head)
        assert events and events[-1].data["topic"]["dev_link"] is None
        assert (await topic_of(env, head))["dev_link"] is None


async def listed(env, pid, flt):
    page = await env.ok(await env.get(f"/projects/{pid}/topics?filter={flt}"))
    return [t["id"] for t in page["items"]], page["counts"]


@async_test
async def test_topic_with_an_unlanded_pair_is_listed_as_active(hermes_home, tmp_path):
    """AC-28: 반영 전인 짝이 있는 헤드 주제는 자신이 DEPARTED여도 ACTIVE 목록과 개수에 든다. 반영되면 DONE으로 돌아간다."""
    async with make_env(hermes_home) as env:
        service, _jobs = await attached(env, tmp_path)
        pid, head = await new_topic(env, title="관제실")
        assert (await topic_of(env, head))["status"] == "DEPARTED"
        assert await listed(env, pid, "done") == ([head], {"all": 1, "active": 0, "done": 1})

        await start(service, head)
        await env.idle()
        assert (await topic_of(env, head))["status"] == "DEPARTED"          # 주제 자신의 status는 그대로다
        assert await listed(env, pid, "active") == ([head], {"all": 1, "active": 1, "done": 0})
        assert (await listed(env, pid, "done"))[0] == []
        assert (await listed(env, pid, "all"))[0] == [head]

        env.runtime.store.run("UPDATE studio_jobs SET state = 'completed', push_state = 'pushed' WHERE head_topic_id = ?", (head,))
        assert (await topic_of(env, head))["dev_link"]["status"] == "departed"
        assert await listed(env, pid, "done") == ([head], {"all": 1, "active": 0, "done": 1})
        assert (await listed(env, pid, "active"))[0] == []


@async_test
async def test_deleting_the_project_of_the_lead_topic_clears_the_head_topic(hermes_home, tmp_path):
    """S3: 팀장 대화 주제가 든 프로젝트를 지우면 짝이 풀리고, 남는 헤드 주제에 갱신 이벤트가 나가며, 그 주제에서 새로 맡길 수 있다."""
    async with make_env(hermes_home) as env:
        service, _jobs = await attached(env, tmp_path)
        pid, head = await new_topic(env, title="관제실")
        lead = (await start(service, head))["topic_id"]
        await env.idle()
        await settle(env)
        lead_project = (await topic_of(env, lead))["project_id"]
        assert lead_project != pid
        seq = env.runtime.bus.last_seq

        assert await env.ok(await env.delete(f"/projects/{lead_project}")) == {"id": lead_project, "deleted": True}
        await settle(env)

        assert job_row(env, head) is None                                   # 유령 짝이 남지 않는다
        events = dev_events(env, seq, head)
        assert events and events[-1].data["topic"]["dev_link"] is None
        assert (await topic_of(env, head))["dev_link"] is None
        assert await listed(env, pid, "done") == ([head], {"all": 1, "active": 0, "done": 1})
        again = await start(service, head, origin="msg_2", title="다시 맡기기")
        assert again["created"] is True and again["topic_id"] != lead


@async_test
async def test_refused_instruction_to_a_candidate_leaves_no_pair(hermes_home, tmp_path):
    """S6: 후보에 보낸 지시가 확실히 거절되면(팀장 대화가 보관됨) 새로 맺은 짝이 남지 않고, 거절임이 상세에 표시된다."""
    async with make_env(hermes_home) as env:
        service, _jobs = await attached(env, tmp_path)
        _pid, first = await new_topic(env, title="관제실")
        lead = (await start(service, first))["topic_id"]
        await env.idle()
        await settle(env)
        assert await env.ok(await env.delete(f"/topics/{first}")) == {"id": first, "deleted": True}
        _pid2, head = await new_topic(env, title="관제실 2", name="프로젝트 2")
        await env.ok(await env.post(f"/topics/{lead}/archive"))

        try:
            await asyncio.to_thread(lambda: service.head_dev.tell(
                head_profile=HEAD_PROFILE, head_topic_id=head, origin_key="msg_9", instruction="이어서 해 주세요", topic_id=lead))
            raise AssertionError("보관된 팀장 대화로 지시가 갔다")
        except ApiError as exc:
            assert (exc.status, exc.code, exc.details.get("head")) == (409, "topic_archived", "refused")
        assert job_row(env, head) is None and (await topic_of(env, head))["dev_link"] is None
