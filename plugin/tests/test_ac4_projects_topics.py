"""AC4: 프로젝트(직원 1~다수) 생성·수정·삭제, 직원 배치·해제, 담당 지정, 주제 생성·보관이 저장되고 다시 불러와도 유지된다.
주제마다 프로젝트 안 일련번호(`flight_no`, 재사용 안 함)와 전체 편명(`flight_code`)이 붙고, 담당을 해제하면 담당은 비게 된다.

보호하는 계약: 6절 프로젝트·주제 규칙, 9.2절 편명, 5절 리소스 모양, 12절 오류 코드."""

from __future__ import annotations

import pytest

from fake_hermes import FakeHermes
from harness import TestClock, async_test, make_env, new_topic, send
from hejo_app.constants import PROJECT_NAME_MAX_CHARS, TOPIC_TITLE_MAX_CHARS
from hejo_app.routing import flight_code
from hejo_app.runtime import build_runtime
from hejo_app.views import Views


@pytest.mark.parametrize("no,code", [(1, "HJ001"), (9, "HJ009"), (10, "HJ010"), (108, "HJ108"), (999, "HJ999"),
                                     (1000, "HJ1000"), (9999, "HJ9999"), (123456, "HJ123456")])
def test_flight_code_boundaries(no, code):
    assert flight_code(no) == code


@async_test
async def test_topics_get_flight_numbers_from_one_and_codes_at_the_boundaries(hermes_home):
    async with make_env(hermes_home) as env:
        project = await env.ok(await env.post("/projects", {"name": "편명"}), 201)
        pid = project["id"]
        first = await env.ok(await env.post(f"/projects/{pid}/topics", {"title": "하나"}), 201)
        assert (first["flight_no"], first["flight_code"]) == (1, "HJ001")
        # 카운터를 경계값 직전으로 옮겨 자릿수가 넘는 경우를 본다
        for seeded, code in [(999, "HJ999"), (1000, "HJ1000"), (123456, "HJ123456")]:
            env.runtime.store.run("UPDATE projects SET next_flight_no = ? WHERE id = ?", (seeded, pid))
            topic = await env.ok(await env.post(f"/projects/{pid}/topics", {"title": str(seeded)}), 201)
            assert (topic["flight_no"], topic["flight_code"]) == (seeded, code)


@async_test
async def test_flight_numbers_are_unique_per_project_and_never_reused_after_archive_or_delete(hermes_home):
    async with make_env(hermes_home) as env:
        pid, t1 = await new_topic(env, title="1")
        t2 = (await env.ok(await env.post(f"/projects/{pid}/topics", {"title": "2"}), 201))["id"]
        t3 = (await env.ok(await env.post(f"/projects/{pid}/topics", {"title": "3"}), 201))["id"]
        await env.ok(await env.post(f"/topics/{t3}/archive"))  # 가장 큰 번호를 보관해도
        t4 = await env.ok(await env.post(f"/projects/{pid}/topics", {"title": "4"}), 201)
        assert t4["flight_no"] == 4 and t4["flight_code"] == "HJ004"
        assert await env.ok(await env.delete(f"/topics/{t4['id']}")) == {"id": t4["id"], "deleted": True}
        t5 = await env.ok(await env.post(f"/projects/{pid}/topics", {"title": "5"}), 201)
        assert t5["flight_no"] == 5
        other = await env.ok(await env.post("/projects", {"name": "다른"}), 201)
        again = await env.ok(await env.post(f"/projects/{other['id']}/topics", {"title": "x"}), 201)
        assert again["flight_no"] == 1  # 일련번호는 프로젝트 안에서 센다
        assert t1 != t2


@async_test
async def test_project_crud_members_lead_and_persistence(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        project = await env.ok(await env.post("/projects", {"name": "  랜딩  ", "description": "설명", "members": ["mira", "atlas"], "lead": "atlas"}), 201)
        pid = project["id"]
        assert project["name"] == "랜딩" and project["lead_profile"] == "atlas" and project["status"] == "OPEN"
        assert [m["profile"] for m in project["members"]] == ["mira", "atlas"]
        assert {m["profile"]: m["display_name"] for m in project["members"]} == {"mira": "Mira", "atlas": "Atlas"}

        added = await env.ok(await env.post(f"/projects/{pid}/members", {"profiles": ["nova", "mira"]}))  # 이미 멤버는 무시
        assert [m["profile"] for m in added["members"]] == ["mira", "atlas", "nova"]
        updated = await env.ok(await env.request("PATCH", f"/projects/{pid}", body={"name": "랜딩 v2"}))
        assert updated["name"] == "랜딩 v2" and updated["description"] == "설명"
        assert (await env.ok(await env.put(f"/projects/{pid}/lead", {"profile": "nova"})))["lead_profile"] == "nova"

        # 담당을 해제하면 담당은 비게 된다(묵시적 대체 금지)
        cleared = await env.ok(await env.delete(f"/projects/{pid}/lead"))
        assert cleared["lead_profile"] is None
        assert (await env.ok(await env.delete(f"/projects/{pid}/lead")))["lead_profile"] is None  # 멱등
        await env.ok(await env.put(f"/projects/{pid}/lead", {"profile": "atlas"}))
        removed = await env.ok(await env.delete(f"/projects/{pid}/members/atlas"))  # 담당이던 직원을 해제
        assert removed["lead_profile"] is None and [m["profile"] for m in removed["members"]] == ["mira", "nova"]
        assert (await env.ok(await env.delete(f"/projects/{pid}/members/atlas")))["lead_profile"] is None  # 멤버 아닌 직원 해제는 멱등
        await env.ok(await env.put(f"/projects/{pid}/lead", {"profile": "mira"}))
        topic = await env.ok(await env.post(f"/projects/{pid}/topics", {"title": "유지"}), 201)
        await env.ok(await env.post(f"/topics/{topic['id']}/archive"))

    # 저장소를 새로 열어도 유지된다
    runtime = build_runtime(hermes_home, fake, fake, clock=TestClock())
    again = Views(runtime.store).project_by_id(pid)
    assert again["name"] == "랜딩 v2" and again["lead_profile"] == "mira"
    assert [m["profile"] for m in again["members"]] == ["mira", "nova"]
    assert again["topic_count"] == 0  # 보관된 주제는 세지 않는다
    assert Views(runtime.store).topic_by_id(topic["id"])["archived"] is True


@async_test
async def test_project_validation_and_not_found_errors(hermes_home):
    async with make_env(hermes_home) as env:
        cases = [
            (await env.post("/projects", {"name": "  "}), 400, "invalid_request"),
            (await env.post("/projects", {"name": "x" * (PROJECT_NAME_MAX_CHARS + 1)}), 400, "invalid_request"),
            (await env.post("/projects", {"name": "x", "bogus": 1}), 400, "invalid_request"),
            (await env.post("/projects", {"name": "x", "members": ["mira"], "lead": "atlas"}), 422, "not_a_member"),
            (await env.post("/projects", {"name": "x", "members": ["ghost"]}), 404, "profile_not_found"),
            (await env.post("/projects", {"name": "x", "lead": "mira"}), 422, "not_a_member"),
            (await env.get("/projects/proj_missing"), 404, "project_not_found"),
            (await env.post("/projects/proj_missing/topics", {"title": "t"}), 404, "project_not_found"),
            (await env.get("/topics/topic_missing"), 404, "topic_not_found"),
        ]
        project = await env.ok(await env.post("/projects", {"name": "ok", "members": ["mira"]}), 201)
        pid = project["id"]
        cases += [
            (await env.post(f"/projects/{pid}/topics", {"title": ""}), 400, "invalid_request"),
            (await env.post(f"/projects/{pid}/topics", {"title": "t" * (TOPIC_TITLE_MAX_CHARS + 1)}), 400, "invalid_request"),
            (await env.request("PATCH", f"/projects/{pid}", body={}), 400, "invalid_request"),
            (await env.post(f"/projects/{pid}/members", {"profiles": []}), 400, "invalid_request"),
            (await env.post(f"/projects/{pid}/members", {"profiles": [f"p{i}" for i in range(21)]}), 400, "invalid_request"),
            (await env.post(f"/projects/{pid}/members", {"profiles": ["ghost"]}), 404, "profile_not_found"),
            (await env.put(f"/projects/{pid}/lead", {"profile": "atlas"}), 422, "not_a_member"),
            (await env.put(f"/projects/{pid}/lead", {"profile": 3}), 400, "invalid_request"),
        ]
        for response, status, code in cases:
            assert (response.status_code, response.json()["error"]["code"]) == (status, code), response.text


@async_test
async def test_delete_project_removes_everything_but_is_blocked_while_busy(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        pid, tid = await new_topic(env, ("mira",))
        from fake_hermes import Approval, Complete, Delta

        fake.script("mira", Delta("a"), Approval(request_id="r1"), Complete())
        await send(env, tid, "go", ["mira"])
        from harness import wait_for

        await wait_for(lambda: env.runtime.store.scalar("SELECT COUNT(*) FROM pending WHERE state='pending'") == 1)
        busy = await env.delete(f"/projects/{pid}")
        assert busy.status_code == 409 and busy.json()["error"]["code"] == "project_busy"
        assert busy.json()["error"]["details"]["pending"] == 1 and busy.json()["error"]["details"]["active_deliveries"] == 1
        assert (await env.delete(f"/projects/{pid}/members/mira")).json()["error"]["code"] == "member_busy"
        assert (await env.post(f"/topics/{tid}/archive")).json()["error"]["code"] == "topic_busy"
        pending = (await env.ok(await env.get("/pending")))["items"][0]
        await env.ok(await env.post(f"/pending/{pending['id']}/respond", {"choice": "allow_once"}))
        await env.idle()
        assert (await env.ok(await env.delete(f"/projects/{pid}"))) == {"id": pid, "deleted": True}
        store = env.runtime.store
        for table in ("topics", "messages", "deliveries", "pending", "topic_sessions", "project_members"):
            assert store.scalar(f"SELECT COUNT(*) FROM {table}") == 0, table
        assert (await env.get(f"/projects/{pid}")).status_code == 404
        assert fake.calls_of("interrupt") == []  # Hermes 쪽 세션은 지우지 않는다


@async_test
async def test_deleting_a_topic_or_project_forgets_its_session_rotations(hermes_home):
    """세션을 바꾼 횟수(`meta`의 `session_rotated.<세션>`)는 그 주제나 프로젝트를 지우면 함께 사라지고 다른 주제의 것은 남는다."""
    from fake_hermes import Complete

    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        store, engine = env.runtime.store, env.runtime.engine
        (_, gone), (kept_project, kept) = await new_topic(env, ("mira",)), await new_topic(env, ("mira",), name="남는 곳")
        sessions = {}
        for topic in (gone, kept):
            fake.script("mira", Complete(text="네"))
            await send(env, topic, "안녕", ["mira"])
            await env.idle()
            sessions[topic] = store.scalar("SELECT id FROM topic_sessions WHERE topic_id = ?", (topic,))
            engine.rotate_session(sessions[topic])

        def keys():
            return {r["key"] for r in store.all("SELECT key FROM meta WHERE key LIKE 'session_rotated.%'")}

        assert keys() == {f"session_rotated.{s}" for s in sessions.values()}
        await env.ok(await env.delete(f"/topics/{gone}"))
        assert keys() == {f"session_rotated.{sessions[kept]}"}
        await env.ok(await env.delete(f"/projects/{kept_project}"))
        assert keys() == set()


@async_test
async def test_deleting_a_topic_or_project_takes_shared_memories_out_without_the_head(hermes_home):
    """지운 주제와 남는 주제에 걸친 헤드 기억은 헤드 기능이 없을 때 지워도 개발 기억 구역에서 빠진다(`out`)."""
    from hejo_app.head.memory_store import MemoryStore
    from hejo_app.head.types import MemorySource

    async with make_env(hermes_home) as env:
        env.runtime.service.head = None
        mem = MemoryStore(env.runtime.store)
        (_, topic), (project, inside), (_, kept) = [await new_topic(env, name=name) for name in ("하나", "둘", "남는 곳")]
        shared = [mem.add(kind="decision", line="걸친 결정", sources=(MemorySource(t, 1, 1), MemorySource(kept, 1, 1))).id
                  for t in (topic, inside)]
        assert [mem.get(i).zone for i in shared] == ["", ""]
        await env.ok(await env.delete(f"/topics/{topic}"))
        assert [mem.get(i).zone for i in shared] == ["out", ""]
        await env.ok(await env.delete(f"/projects/{project}"))
        assert [mem.get(i).zone for i in shared] == ["out", "out"]
