"""웹앱 서랍의 최근 대화 `GET /recent-topics`(webapp-drawer AC-1.1~1.4).

보호하는 계약: 6절 `GET /recent-topics`의 순서·거르기·검색·`truncated`·오류, 읽기 전용."""

from __future__ import annotations

import unicodedata

import pytest

from fake_customers import card_board
from harness import Env, async_test, make_env
from hejo_app import finance_space, head_space, status
from stage6_util import dump_database_text
from test_stage10_sync import connect, sid, topics_of


async def add_project(env: Env, name: str = "프로젝트") -> str:
    return (await env.ok(await env.post("/projects", {"name": name, "members": ["mira"]}), 201))["id"]


async def add_topic(env: Env, project_id: str, title: str, at: str | None = None) -> str:
    """주제 하나. `at`은 마지막 글의 때(`HH:MM`)이고 없으면 글이 없는 주제다."""
    topic = await env.ok(await env.post(f"/projects/{project_id}/topics", {"title": title}), 201)
    if at:
        env.runtime.store.run("UPDATE topics SET last_message_at = ? WHERE id = ?", (f"2026-01-02T{at}:00Z", topic["id"]))
    return topic["id"]


async def recent(env: Env, **query) -> dict:
    result = await env.ok(await env.get("/recent-topics", **query))
    assert set(result) == {"items", "truncated"}
    return result


async def titles(env: Env, **query) -> list[str]:
    return [t["title"] for t in (await recent(env, **query))["items"]]


async def rejected(env: Env, code: int, name: str, field: str | None, **query) -> None:
    response = await env.get("/recent-topics", **query)
    error = response.json()["error"]
    assert (response.status_code, error["code"]) == (code, name), response.text
    if field:
        assert error["details"]["field"] == field


async def add_customers(env: Env, buttons: tuple[str, ...] = ("승인", "거절", "의견", "종결")) -> tuple[str, dict[str, str]]:
    """상태가 서로 다른 고객 주제 다섯. (project_id, {상태: 주제 id}). 제목은 상태 이름과 같다. `buttons`는 HOLDING 주제의 카드 버튼."""
    pid, workspace = await connect(env)
    states = ("HOLDING", "PAGING", "BOARDING", "DELAYED", "DEPARTED")
    for no, state in enumerate(states, 1):
        env.customers.add_session("mira", sid(no), cwd=workspace, title=state)
        env.customers.add_text("mira", sid(no), "문의", ts=env.clock.now().timestamp() + 30)
    env.customers.add_card("mira", sid(1), card_board(next_buttons=buttons))
    await env.runtime.customers.run_once()
    store = env.runtime.store
    now = store.now_ts()
    by_session = {r["origin_session_id"]: r["id"] for r in store.all("SELECT id, origin_session_id FROM topics WHERE project_id = ?", (pid,))}
    ids = {state: by_session[sid(no)] for no, state in enumerate(states, 1)}
    for state, tid in ids.items():
        store.run("UPDATE topics SET title = ? WHERE id = ?", (state, tid))
    store.run(
        "INSERT INTO pending(id, kind, project_id, topic_id, delivery_id, profile, payload, state, created_at) "
        "VALUES ('pend_1', 'question', ?, ?, 'dlv_none', 'mira', '{}', 'pending', ?)", (pid, ids["PAGING"], now))
    for state, delivery in (("BOARDING", "queued"), ("DELAYED", "failed")):
        tid = ids[state]
        store.run(
            "INSERT INTO messages(id, topic_id, seq, author_kind, text, state, created_at) "
            "VALUES (?, ?, 1000, 'user', '답장', 'complete', ?)", (f"msg_{state}", tid, now))
        session = store.scalar("SELECT id FROM topic_sessions WHERE topic_id = ?", (tid,))
        store.run(
            "INSERT INTO deliveries(id, message_id, topic_id, project_id, recipient_profile, topic_session, state, created_at) "
            "VALUES (?, ?, ?, ?, 'mira', ?, ?, ?)", (f"dlv_{state}", f"msg_{state}", tid, pid, session, delivery, now))
    assert {t["title"]: t["status"] for t in await topics_of(env, pid)} == {s: s for s in states}  # 준비한 상태가 실제로 그 상태다
    return pid, ids


# -- AC-1.1 순서와 범위 --------------------------------------------------------------------------------------------
@async_test
async def test_orders_by_last_message_across_projects_and_falls_back_to_creation(hermes_home):
    async with make_env(hermes_home) as env:
        assert await recent(env) == {"items": [], "truncated": False}
        a, b = await add_project(env, "가"), await add_project(env, "나")
        await add_topic(env, a, "이른 글", "01:00")
        await add_topic(env, b, "늦은 글", "03:00")
        await add_topic(env, a, "같은 때 먼저", "02:00")
        await add_topic(env, b, "같은 때 나중", "02:00")
        silent = await add_topic(env, a, "글 없음")
        env.runtime.store.run("UPDATE topics SET created_at = '2026-01-02T02:30:00Z' WHERE id = ?", (silent,))
        archived = await add_topic(env, a, "보관", "05:00")
        await env.ok(await env.post(f"/topics/{archived}/archive"))

        result = await recent(env)
        assert [t["title"] for t in result["items"]] == ["늦은 글", "글 없음", "같은 때 나중", "같은 때 먼저", "이른 글"]
        assert result["items"][1]["last_message_at"] is None
        for item in result["items"]:  # 모양은 `GET /topics/{id}`와 같다
            assert item == await env.ok(await env.get(f"/topics/{item['id']}"))
        assert await titles(env, project_id=a) == ["글 없음", "같은 때 먼저", "이른 글"]
        assert await titles(env, project_id=a, q="보관") == []


@async_test
async def test_includes_the_control_room_but_never_the_finance_space(hermes_home):
    async with make_env(hermes_home) as env:
        store = env.runtime.store
        head, finance = head_space.ensure(store), finance_space.ensure(store)
        general = await add_project(env)
        await add_topic(env, finance, "금융 이야기", "03:00")
        await add_topic(env, head, "관제실 이야기", "02:00")
        await add_topic(env, general, "일반 이야기", "01:00")
        assert await titles(env) == await titles(env, q="이야기") == ["관제실 이야기", "일반 이야기"]
        assert await titles(env, project_id=head) == ["관제실 이야기"]
        await rejected(env, 400, "invalid_request", "project_id", project_id=finance)


# -- AC-1.2 고객 주제 ----------------------------------------------------------------------------------------------
@pytest.mark.parametrize("buttons", [("승인", "거절", "의견", "종결"), ("의견", "종결")], ids=["approve", "opinion"])
@async_test
async def test_customer_topics_appear_only_while_waiting_unless_asked_for(hermes_home, buttons):
    async with make_env(hermes_home) as env:
        pid, ids = await add_customers(env, buttons)
        everyone = set(ids)
        assert set(await titles(env)) == {"HOLDING", "PAGING"}
        assert set(await titles(env, q="  ")) == {"HOLDING", "PAGING"}  # 빈 검색어는 없는 것과 같다
        assert set(await titles(env, project_id=pid)) == everyone
        assert set(await titles(env, q="hj")) == everyone
        assert await titles(env, q="departed") == ["DEPARTED"]


@async_test
async def test_limit_counts_after_customer_topics_are_filtered(hermes_home):
    async with make_env(hermes_home) as env:
        _, ids = await add_customers(env)
        for state, tid in ids.items():  # 빠질 고객 주제가 맨 앞에 온다
            hour = "02" if state in ("HOLDING", "PAGING") else "09"
            env.runtime.store.run("UPDATE topics SET last_message_at = ? WHERE id = ?", (f"2026-01-02T{hour}:00:00Z", tid))
        await add_topic(env, await add_project(env), "일반", "01:00")
        first = await recent(env, limit=2)
        assert ({t["title"] for t in first["items"]}, first["truncated"]) == ({"HOLDING", "PAGING"}, True)
        whole = await recent(env, limit=3)
        assert (whole["items"][-1]["title"], len(whole["items"]), whole["truncated"]) == ("일반", 3, False)
        # 남은 것이 걸러질 고객 주제뿐이면 넘친 것이 아니다
        env.runtime.store.run("UPDATE topics SET last_message_at = '2026-01-01T00:00:00Z' WHERE id = ?", (ids["DEPARTED"],))
        assert (await recent(env, limit=3))["truncated"] is False


@async_test
async def test_reads_each_status_once_and_only_where_needed(hermes_home, monkeypatch):
    async with make_env(hermes_home) as env:
        customer, _ = await add_customers(env)
        near, far = await add_project(env, "가까운"), await add_project(env, "먼")
        for no in range(5):
            await add_topic(env, near, f"가까운 {no}", f"05:0{no}")
            await add_topic(env, far, f"먼 {no}", f"01:0{no}")
        read: list[str] = []
        real = status.topic_status_map
        monkeypatch.setattr(status, "topic_status_map", lambda store, pid, *rest: read.append(pid) or real(store, pid, *rest))
        drawn: list[str] = []
        view = env.runtime.service.views.topic
        monkeypatch.setattr(env.runtime.service.views, "topic", lambda row, *rest: drawn.append(row["id"]) or view(row, *rest))
        assert len((await recent(env, limit=3))["items"]) == len(drawn) == 3
        assert read == [near]
        read.clear()
        await recent(env)
        assert sorted(read) == sorted([customer, near, far])


# -- AC-1.3 검색 ---------------------------------------------------------------------------------------------------
@async_test
async def test_search_ignores_case_and_decomposed_hangul_and_treats_wildcards_as_text(hermes_home):
    async with make_env(hermes_home) as env:
        pid = await add_project(env)
        decomposed = unicodedata.normalize("NFD", "여름 휴가")
        for at, title in (("05:00", "회의 Plan"), ("04:00", decomposed), ("03:00", "할인 50%"), ("02:00", "file_name"), ("01:00", "filename 50")):
            await add_topic(env, pid, title, at)
        assert await titles(env, q=" pLAN ") == ["회의 Plan"]
        assert await titles(env, q=unicodedata.normalize("NFD", "회의")) == ["회의 Plan"]
        assert await titles(env, q="휴가") == [decomposed]
        assert await titles(env, q="%") == ["할인 50%"]
        assert await titles(env, q="_") == ["file_name"]
        assert await titles(env, q="없는 말") == []
        assert len(await titles(env, q="")) == len(await titles(env, q=" \t ")) == 5


@async_test
async def test_search_finds_the_flight_code_shown_to_the_user(hermes_home):
    async with make_env(hermes_home) as env:
        pid, other = await add_project(env), await add_project(env, "다른")
        await add_topic(env, pid, "첫째", "03:00")
        env.runtime.store.run("UPDATE projects SET next_flight_no = 1000 WHERE id = ?", (pid,))
        await add_topic(env, pid, "천째", "02:00")
        await add_topic(env, other, "다른 첫째", "01:00")
        found = (await recent(env, q="hj001"))["items"]
        assert [(t["title"], t["flight_code"]) for t in found] == [("첫째", "HJ001"), ("다른 첫째", "HJ001")]
        assert await titles(env, q="HJ1000") == ["천째"]
        assert await titles(env, q="hj001", project_id=other) == ["다른 첫째"]
        assert await titles(env, q="째HJ") == []  # 제목과 편명을 이어 붙여 찾지 않는다


# -- AC-1.4 넘침·오류·읽기 전용 --------------------------------------------------------------------------------------
@async_test
async def test_truncated_only_when_something_is_left(hermes_home):
    async with make_env(hermes_home) as env:
        pid = await add_project(env)
        for no in range(31):
            await add_topic(env, pid, f"주제 {no:03d}", f"01:{no:02d}")
        for query, count, truncated in (
            ({}, 30, True), ({"limit": 30}, 30, True), ({"limit": 31}, 31, False), ({"limit": 32}, 31, False), ({"limit": 1}, 1, True),
            ({"q": "주제 00", "limit": 10}, 10, False), ({"q": "주제 00", "limit": 9}, 9, True), ({"project_id": pid, "limit": 31}, 31, False),
        ):
            result = await recent(env, **query)
            assert (len(result["items"]), result["truncated"]) == (count, truncated), query
        for no in range(31, 101):
            await add_topic(env, pid, f"주제 {no:03d}")
        result = await recent(env, limit=100000)  # 100을 넘으면 100으로 본다
        assert (len(result["items"]), result["truncated"]) == (100, True)


@async_test
async def test_rejects_bad_queries(hermes_home):
    async with make_env(hermes_home) as env:
        for limit in ("0", "-1", "abc", "1.5", ""):
            await rejected(env, 400, "invalid_request", "limit", limit=limit)
        await rejected(env, 400, "invalid_request", "q", q="가" * 81)
        assert await titles(env, q="가" * 80) == await titles(env, q=f"  {'가' * 80}  ") == []
        assert await titles(env, q=unicodedata.normalize("NFD", "각" * 80)) == []  # 풀어 쓴 글도 모은 글자 수로 센다
        await rejected(env, 404, "project_not_found", None, project_id="proj_missing")


@pytest.mark.parametrize("query,code", [
    ({}, 200), ({"q": "hj"}, 200), ({"limit": 1}, 200), ({"project_id": "own"}, 200),
    ({"limit": 0}, 400), ({"q": "x" * 81}, 400), ({"project_id": "finance"}, 400), ({"project_id": "proj_missing"}, 404),
])
@async_test
async def test_never_writes(hermes_home, query, code):
    async with make_env(hermes_home) as env:
        pid, _ = await add_customers(env)
        ids = {"own": pid, "finance": finance_space.ensure(env.runtime.store)}
        query = {k: ids.get(v, v) for k, v in query.items()}
        before, changes = dump_database_text(env), env.runtime.store.conn.total_changes
        assert (await env.get("/recent-topics", **query)).status_code == code
        assert env.runtime.store.conn.total_changes == changes
        assert dump_database_text(env) == before
