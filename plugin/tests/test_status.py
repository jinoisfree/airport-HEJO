"""상태 계약(8절): 주제 상태 HOLDING > PAGING > BOARDING > DELAYED > DEPARTED, 직원 상태, 프로젝트 요약 상태(OPEN 포함)."""

from __future__ import annotations

import pytest

from harness import async_test, make_env
from hejo_app.status import project_status
from seed import Seeder, contract_world


@pytest.mark.parametrize("states,expected", [
    ([], "OPEN"),
    (["DEPARTED"], "DEPARTED"),
    (["DEPARTED", "BOARDING"], "BOARDING"),
    (["BOARDING", "DELAYED", "DEPARTED"], "DELAYED"),
    (["DELAYED", "PAGING", "BOARDING"], "PAGING"),
    (["PAGING", "HOLDING", "DELAYED", "BOARDING", "DEPARTED"], "HOLDING"),
])
def test_project_status_takes_the_highest_priority(states, expected):
    assert project_status(states) == expected


@async_test
async def test_statuses_from_database_facts_follow_the_rank_order(hermes_home):
    async with make_env(hermes_home) as env:
        contract_world(Seeder(env.runtime))
        get = lambda path: env.get(path)  # noqa: E731
        topic1 = await env.ok(await get("/topics/topic_example_1"))
        assert topic1["status"] == "HOLDING" and topic1["pending_count"] == 1  # 허락 대기 + 진행 중 전달 → 허락이 앞선다
        assert (await env.ok(await get("/topics/topic_example_3")))["status"] == "PAGING"  # 질문 대기
        assert (await env.ok(await get("/topics/topic_example_1001")))["status"] == "BOARDING"  # 진행 중 전달만
        assert (await env.ok(await get("/topics/topic_example_999")))["status"] == "DEPARTED"
        assert (await env.ok(await get("/topics/topic_example_2")))["status"] == "DEPARTED"  # 사용자가 중단한 것(interrupted)은 DELAYED가 아니다
        p1 = await env.ok(await get("/projects/proj_example_1"))
        assert p1["status"] == "HOLDING"
        assert {m["profile"]: m["status"] for m in p1["members"]} == {"mira": "STANDBY", "nova": "STANDBY", "atlas": "HOLDING"}
        p2 = await env.ok(await get("/projects/proj_example_2"))
        assert p2["status"] == "PAGING" and p2["members"][0]["status"] == "PAGING"
        assert (await env.ok(await get("/projects/proj_example_3")))["status"] == "OPEN"  # 주제 없음
        # 진행 중 전달만 있는 직원은 BOARDING, 허락·질문이 없으면 DELAYED/STANDBY는 가장 최근에 끝난 전달로 정한다
        p4 = await env.ok(await get("/projects/proj_example_4"))
        assert p4["status"] == "BOARDING" and p4["members"][0]["status"] == "BOARDING"
        env.runtime.store.run("UPDATE deliveries SET state='failed', error_code='hermes_error', finished_ord=999 WHERE id='dlv_p4_1001'")
        assert (await env.ok(await get("/projects/proj_example_4")))["members"][0]["status"] == "DELAYED"
        env.runtime.store.run("UPDATE deliveries SET error_code='interrupted' WHERE id='dlv_p4_1001'")
        assert (await env.ok(await get("/projects/proj_example_4")))["members"][0]["status"] == "STANDBY"


@pytest.mark.parametrize("profile, state, error_code, expected", [
    ("mira", "done", None, "DEPARTED"),
    ("mira", "failed", "hermes_error", "DELAYED"),
    ("mira", "running", None, "BOARDING"),
    ("mira", "failed", "interrupted", "DEPARTED"),  # 다시 시도한 답을 사용자가 중단했다
    ("atlas", "done", None, "DELAYED"),  # 다른 직원의 성공은 실패를 가리지 않는다
])
@async_test
async def test_delay_counts_only_the_last_delivery_of_each_agent(hermes_home, profile, state, error_code, expected):
    """같은 글에서 mira의 전달이 실패한 뒤에 만든 전달이 `profile`·`state`일 때."""
    async with make_env(hermes_home) as env:
        seed = Seeder(env.runtime)
        seed.project("p", "프로젝트", members=[("mira", "Mira", None), ("atlas", "Atlas", None)])
        seed.topic("t", "p", 1, "주제")
        seed.user_message("m", "t", 1, "해줘", ["mira", "atlas"])
        for name in ("mira", "atlas"):
            seed.session(f"s_{name}", "t", name)
        seed.delivery("first", "m", "t", "p", "mira", "s_mira", "failed", error_code="hermes_error")
        seed.delivery("later", "m", "t", "p", profile, f"s_{profile}", state, error_code=error_code)
        assert (await env.ok(await env.get("/topics/t")))["status"] == expected


@async_test
async def test_archived_topics_do_not_count_in_project_status_or_topic_count(hermes_home):
    async with make_env(hermes_home) as env:
        contract_world(Seeder(env.runtime))
        env.runtime.store.run("UPDATE topics SET archived = 1 WHERE project_id = 'proj_example_4'")
        p4 = await env.ok(await env.get("/projects/proj_example_4"))
        assert (p4["status"], p4["topic_count"]) == ("OPEN", 0)
