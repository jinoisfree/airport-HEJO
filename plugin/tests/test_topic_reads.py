"""주제마다 읽은 자리와 새 글(customer-waits AC-2.1~2.4).

보호하는 계약: 6절 `GET /unread-topics`·`POST /topics/{topic_id}/read`, 10절 **읽은 자리**(첫 채우기와 수명)."""

from __future__ import annotations

import sqlite3

import pytest

from fake_customers import card_board
from fake_hermes import Complete, Delta, Gate, Raise, Wait
from harness import Env, TestClock, async_test, make_env, messages, new_topic, send, wait_for
from hejo_app import finance_space, head_space
from hejo_app.hermes_cron import CronDraft
from hejo_app.runner import HermesError
from hejo_app.runtime import db_path_for
from hejo_app.store import Store, StoreError
from stage6_util import dump_database_text
from test_stage10_sync import connect, sid, topics_of

AUTO_CARD = card_board("자동 전송", next_buttons=())


async def unread(env: Env) -> dict[str, int]:
    """{주제: 마지막 새 글의 순번}. 응답의 모양과 프로젝트도 함께 본다."""
    result = await env.ok(await env.get("/unread-topics"))
    assert set(result) == {"items"}
    for item in result["items"]:
        assert set(item) == {"topic_id", "project_id", "seq"}
        assert item["project_id"] == env.runtime.store.scalar("SELECT project_id FROM topics WHERE id = ?", (item["topic_id"],))
    found = {item["topic_id"]: item["seq"] for item in result["items"]}
    assert len(found) == len(result["items"])  # 주제마다 하나
    return found


async def mark(env: Env, topic: str, seq: int) -> int:
    result = await env.ok(await env.post(f"/topics/{topic}/read", {"seq": seq}))
    assert result == {"topic_id": topic, "seq": result["seq"]}
    return result["seq"]


def put(env: Env, topic: str, text: str = "답", *, author: str = "agent", state: str = "completed", card: str | None = None) -> int:
    """전달 없는 글 하나를 바로 넣고 순번을 돌려준다."""
    store = env.runtime.store
    seq = store.scalar("SELECT MAX(seq) FROM messages WHERE topic_id = ?", (topic,), default=0) + 1
    store.run(
        "INSERT INTO messages(id, topic_id, seq, author_kind, author_profile, text, state, card, created_at) "
        "VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)",
        (f"msg_{topic}_{seq}", topic, seq, author, "mira" if author == "agent" else None, text, state, card, store.now_ts()))
    return seq


def rows(env: Env) -> dict[str, int]:
    return {r["topic_id"]: r["read_seq"] for r in env.runtime.store.all("SELECT * FROM topic_reads")}


# -- AC-2.1 새 글의 뜻 ---------------------------------------------------------------------------------------------
@async_test
async def test_an_answer_is_new_only_after_it_is_finished_and_until_it_is_read(hermes_home):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env, lead="mira")
        gate = Gate()
        env.fake.script("mira", Delta("부분"), Wait(gate), Complete())
        await send(env, topic, "질문")
        await wait_for(lambda: env.runtime.store.scalar("SELECT 1 FROM messages WHERE author_kind = 'agent'") is not None)
        assert await unread(env) == {}
        gate.open()
        await env.idle()
        assert [(m["seq"], m["state"]) for m in await messages(env, topic)] == [(1, "completed"), (2, "completed")]
        assert await unread(env) == {topic: 2}
        assert await mark(env, topic, 2) == 2
        assert await unread(env) == {}


@pytest.mark.parametrize("last,state", [(Raise(HermesError("스트림 오류")), "failed"), (Complete(status="interrupted"), None)])
@async_test
async def test_failed_and_stopped_answers_are_not_new(hermes_home, last, state):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env, lead="mira")
        env.fake.script("mira", Delta("하다가"), last)
        await send(env, topic, "질문")
        await env.idle()
        answer = (await messages(env, topic))[-1]
        assert answer["author_kind"] == "agent" and answer["state"] != "completed" and state in (None, answer["state"])
        assert await unread(env) == {}


@async_test
async def test_customer_messages_count_even_when_no_answer_is_needed(hermes_home):
    async with make_env(hermes_home) as env:
        pid, workspace = await connect(env)
        env.customers.add_session("mira", sid(1), cwd=workspace)
        env.customers.add_card("mira", sid(1), AUTO_CARD)
        await env.runtime.customers.run_once()
        topic, = await topics_of(env, pid)
        first, = await messages(env, topic["id"])
        assert (topic["status"], first["delivery_id"], first["card"]["next"]) == ("DEPARTED", None, [])
        assert await unread(env) == {topic["id"]: 1}
        await mark(env, topic["id"], 1)
        assert await unread(env) == {}
        env.customers.add_text("mira", sid(1), "고객 글")
        await env.runtime.customers.run_once()
        assert await unread(env) == {topic["id"]: 2}


@async_test
async def test_a_schedule_result_counts(hermes_home):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        schedules = env.runtime.service.schedules
        job = env.cron.create("mira", CronDraft("아침 정리", "정리해 줘", "0 9 * * *", timezone="Asia/Seoul"), "HEJO x")
        schedules.book.put("mira", job, {"name": "아침 정리", "topic_id": topic})
        env.clock.advance(60)
        env.cron.finish("mira", job, "소식 세 가지")
        env.clock.advance(60)
        await schedules.tick()
        message, = await messages(env, topic)
        assert message["schedule"]["ok"] and message["delivery_id"] is None
        assert await unread(env) == {topic: 1}


@pytest.mark.parametrize("text,extra,new", [
    ("답", {}, True), ("", {}, True),
    ("답", {"state": "failed"}, False), ("답", {"state": "interrupted"}, False), ("답", {"state": "streaming"}, False),
    ("[SILENT]", {}, False), (" no_reply\n", {}, False),
    ("[SILENT]", {"card": '{"cards": [], "next": [], "markdown": ""}'}, True),
    ("[SILENT] 라고 적었어요", {}, True), ("silent" + " " * 59, {}, True),  # 64바이트를 넘으면 표시로 보지 않는다
    ("가" * 5000, {}, True),
])
@async_test
async def test_what_counts_as_new(hermes_home, text, extra, new):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        put(env, topic, "앞 글")
        await mark(env, topic, 1)
        seq = put(env, topic, text, **extra)
        assert await unread(env) == ({topic: seq} if new else {})


@async_test
async def test_the_last_new_message_is_reported_and_a_user_message_does_not_read_it(hermes_home):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        _, other = await new_topic(env, name="다른")
        put(env, topic)
        put(env, topic)
        put(env, topic, "[SILENT]")
        put(env, topic, state="failed")
        put(env, other)
        assert await unread(env) == {topic: 2, other: 1}  # 뒤의 세지 않는 글은 순번에 들어가지 않는다
        put(env, topic, "내 글", author="user")  # 답을 쓰는 중에 보냈거나 헤드가 대신 넣은 글일 수 있다
        assert await unread(env) == {topic: 2, other: 1}
        assert rows(env) == {}
        assert put(env, topic) == 6
        assert await unread(env) == {topic: 6, other: 1}


# -- AC-2.2 목록의 범위 --------------------------------------------------------------------------------------------
@async_test
async def test_archived_topics_and_the_finance_space_are_left_out(hermes_home):
    async with make_env(hermes_home) as env:
        assert await unread(env) == {}
        store = env.runtime.store
        _, topic = await new_topic(env)
        ids = {}
        for name, space in (("관제실", head_space), ("금융", finance_space)):
            path = f"/projects/{space.ensure(store)}/topics"
            ids[name] = (await env.ok(await env.post(path, {"title": name}), 201))["id"]
        for tid in (topic, *ids.values()):
            put(env, tid)
        assert await unread(env) == {topic: 1, ids["관제실"]: 1}
        await env.ok(await env.post(f"/topics/{topic}/archive"))
        assert await unread(env) == {ids["관제실"]: 1}
        await env.ok(await env.post(f"/topics/{topic}/unarchive"))
        assert await unread(env) == {topic: 1, ids["관제실"]: 1}
        await env.ok(await env.post(f"/topics/{topic}/archive"))
        assert await mark(env, topic, 1) == 1  # 보관한 주제도 받는다
        await env.ok(await env.post(f"/topics/{topic}/unarchive"))
        assert await unread(env) == {ids["관제실"]: 1}


@async_test
async def test_the_list_is_one_query_that_never_loads_long_text_or_read_messages(hermes_home, monkeypatch):
    async with make_env(hermes_home) as env:
        for no in range(3):
            _, topic = await new_topic(env, name=f"프로젝트 {no}")
            put(env, topic, "읽은 글")
            await mark(env, topic, 1)
            put(env, topic, "가" * 100_000, card='{"markdown": "' + "나" * 100_000 + '"}')
        store, loaded = env.runtime.store, []
        real = store.all

        def spy(sql, params=()):
            loaded.append(real(sql, params))
            return loaded[-1]

        monkeypatch.setattr(store, "all", spy)
        changes = store.conn.total_changes
        assert len(env.runtime.service.unread_topics()["items"]) == 3
        assert [len(found) for found in loaded] == [3]
        assert all(len(str(value)) < 100 for row in loaded[0] for value in tuple(row))
        assert store.conn.total_changes == changes


# -- AC-2.3 읽은 자리 옮기기 ---------------------------------------------------------------------------------------
@async_test
async def test_the_position_only_moves_forward_and_stops_at_the_last_message(hermes_home):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        assert await mark(env, topic, 5) == 0 and rows(env) == {}  # 글이 없으면 적을 자리도 없다
        for _ in range(3):
            put(env, topic)
        events = [e.seq for e in env.runtime.bus.replay_after(0)]
        assert await mark(env, topic, 2) == 2
        assert await unread(env) == {topic: 3}
        assert await mark(env, topic, 2) == 2
        assert await mark(env, topic, 1) == 2
        assert rows(env) == {topic: 2}
        assert await mark(env, topic, 10 ** 30) == 3  # DB 정수보다 큰 값도 마지막 글로 자른다
        assert rows(env) == {topic: 3} and await unread(env) == {}
        assert put(env, topic) == 4
        assert await unread(env) == {topic: 4}  # 너무 큰 값이 뒤에 올 글까지 읽은 것으로 만들지 않는다
        assert [e.seq for e in env.runtime.bus.replay_after(0)] == events


@pytest.mark.parametrize("body,field", [
    ({}, "seq"), ({"seq": None}, "seq"), ({"seq": 0}, "seq"), ({"seq": -1}, "seq"), ({"seq": True}, "seq"), ({"seq": False}, "seq"),
    ({"seq": "1"}, "seq"), ({"seq": 1.0}, "seq"), ({"seq": [1]}, "seq"), ({"seq": 1, "more": 1}, "more"), ([1], None), (None, None),
])
@async_test
async def test_rejects_bad_bodies_without_writing(hermes_home, body, field):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        put(env, topic)
        before = dump_database_text(env)
        response = await env.post(f"/topics/{topic}/read", body)
        error = response.json()["error"]
        assert (response.status_code, error["code"]) == (400, "invalid_request"), response.text
        assert field is None or error["details"]["field"] == field
        assert dump_database_text(env) == before


@async_test
async def test_an_unknown_topic_is_not_found(hermes_home):
    async with make_env(hermes_home) as env:
        for body in ({"seq": 1}, {"seq": 0}):  # 없는 주제가 먼저다(`PATCH /topics/{topic_id}`와 같다)
            response = await env.post("/topics/topic_missing/read", body)
            assert (response.status_code, response.json()["error"]["code"]) == (404, "topic_not_found")


# -- AC-2.4 표의 첫 채우기와 수명 -----------------------------------------------------------------------------------
@async_test
async def test_messages_already_there_start_as_read_and_later_starts_change_nothing(hermes_home):
    async with make_env(hermes_home) as env:
        _, busy = await new_topic(env)
        _, archived = await new_topic(env, name="보관")
        _, empty = await new_topic(env, name="빈")
        for topic in (busy, busy, archived):
            put(env, topic)
        await env.ok(await env.post(f"/topics/{archived}/archive"))
        env.runtime.store.run("DROP TABLE topic_reads")  # 이 표가 없던 판의 DB
        old = dump_database_text(env)
    async with make_env(hermes_home) as env:
        assert rows(env) == {busy: 2, archived: 1}
        assert await unread(env) == {}
        store = env.runtime.store
        assert store.schema_version == 4
        added = set(dump_database_text(env).splitlines()) - set(old.splitlines())
        assert added and all("topic_reads" in line for line in added)  # 기존 표와 행은 그대로다
        put(env, busy)
        put(env, busy)
        put(env, empty)
        await mark(env, busy, 3)
    async with make_env(hermes_home) as env:
        assert rows(env) == {busy: 3, archived: 1}
        assert await unread(env) == {busy: 4, empty: 1}


def test_a_failed_first_fill_leaves_no_table_and_the_next_start_fills_it(tmp_path, monkeypatch):
    path = db_path_for(tmp_path)
    store = Store(path, TestClock())
    store.run("INSERT INTO projects(id, name, created_at, updated_at) VALUES ('p', 'n', 't', 't')")
    store.run("INSERT INTO topics(id, project_id, flight_no, title, created_at, updated_at) VALUES ('t', 'p', 1, 'x', 't', 't')")
    store.run("INSERT INTO messages(id, topic_id, seq, author_kind, state, created_at) VALUES ('m', 't', 7, 'agent', 'completed', 't')")
    store.run("DROP TABLE topic_reads")
    store.close()

    real = Store.run

    def broken(self, sql, params=()):
        if sql.startswith("INSERT INTO topic_reads"):
            raise sqlite3.OperationalError("디스크 오류")
        return real(self, sql, params)

    with monkeypatch.context() as patch:
        patch.setattr(Store, "run", broken)
        with pytest.raises(StoreError, match="읽은 자리"):
            Store(path, TestClock())
    raw = sqlite3.connect(path)
    assert raw.execute("SELECT COUNT(*) FROM sqlite_master WHERE name = 'topic_reads'").fetchone() == (0,)
    raw.close()
    store = Store(path, TestClock())
    assert [tuple(r) for r in store.all("SELECT * FROM topic_reads")] == [("t", 7)]
    store.close()


@async_test
async def test_the_position_goes_away_with_its_topic_or_project(hermes_home):
    async with make_env(hermes_home) as env:
        project, first = await new_topic(env)
        second = (await env.ok(await env.post(f"/projects/{project}/topics", {"title": "둘째"}), 201))["id"]
        _, kept = await new_topic(env, name="남는")
        for topic in (first, second, kept):
            put(env, topic)
            await mark(env, topic, 1)
            put(env, topic)
        await env.ok(await env.delete(f"/topics/{first}"))
        assert rows(env) == {second: 1, kept: 1} and await unread(env) == {second: 2, kept: 2}
        await env.ok(await env.delete(f"/projects/{project}"))
        assert rows(env) == {kept: 1} and await unread(env) == {kept: 2}
