"""예약의 공용 뼈대: 대역이 실제 접점과 같은 서명인지, 표가 옛 DB에 더해지는지, 맥락의 예외와 메시지 표시."""

from __future__ import annotations

import inspect

import pytest

from fake_cron import FakeCron
from harness import TestClock, async_test, make_env, new_topic
from hejo_app.clock import parse_ts
from hejo_app.context_attach import next_last_seen_seq, plan_context
from hejo_app.hermes_cron import CronDraft, HermesCron
from hejo_app.ids import new_id
from hejo_app.runner import HermesUnavailable
from hejo_app.store import Store

NEWS = CronDraft("아침 정리", "어제 소식을 정리해 줘", "0 9 * * *", timezone="Asia/Seoul")


def test_the_fake_has_every_method_of_the_real_one():
    real = {n: list(inspect.signature(f).parameters) for n, f in inspect.getmembers(HermesCron, inspect.isfunction) if not n.startswith("_")}
    fake = {n: list(inspect.signature(f).parameters) for n, f in inspect.getmembers(FakeCron, inspect.isfunction) if n in real}
    assert real == fake
    with pytest.raises(HermesUnavailable):
        HermesCron(None).jobs("mira")


def test_the_fake_creates_paused_and_computes_the_next_run():
    cron = FakeCron(TestClock("2026-01-01T00:30:00+00:00"))
    job_id = cron.create("mira", NEWS, "HEJO x")
    assert cron.jobs("mira")[0].enabled is False and cron.jobs("mira")[0].paused_reason == "HEJO x"
    cron.resume("mira", job_id)
    assert cron.jobs("mira")[0].next_run_at == "2026-01-02T00:00:00Z"  # 서울 9시
    assert cron.fire_due() == []
    cron.clock.current = parse_ts("2026-01-02T00:00:10Z")
    assert cron.fire_due() == [("mira", job_id)] and cron.fire_due() == []
    cron.fail("pause", HermesUnavailable("x"), after=True)
    with pytest.raises(HermesUnavailable):
        cron.pause("mira", job_id)
    assert cron.jobs("mira")[0].enabled is False


def test_tables_are_added_to_an_older_database_and_kept(tmp_path):
    path = tmp_path / "hejo.db"
    store = Store(path, TestClock())
    version = store.scalar("PRAGMA user_version")
    store.conn.executescript("DROP TABLE schedule_jobs; DROP TABLE schedule_results;")
    store.close()
    store = Store(path, TestClock())
    assert store.scalar("PRAGMA user_version") == version
    store.run("INSERT INTO schedule_jobs(key, profile, owner, state, name, since) VALUES ('k', 'mira', 'app', 'ready', '이름', 'x')")
    store.close()
    store = Store(path, TestClock())
    assert store.scalar("SELECT name FROM schedule_jobs") == "이름"
    store.close()


@async_test
async def test_own_schedule_results_join_the_context_and_carry_the_mark(tmp_path):
    async with make_env(tmp_path / "h") as env:
        _, topic = await new_topic(env)
        store, book = env.runtime.store, env.runtime.service.schedules.book
        ids = [new_id("message") for _ in range(2)]
        for seq, (message_id, text) in enumerate(zip(ids, ("보통 답", "예약 결과")), start=1):
            store.run("INSERT INTO messages(id, topic_id, seq, author_kind, author_profile, text, state, created_at) "
                      "VALUES (?, ?, ?, 'agent', 'mira', ?, 'completed', ?)", (message_id, topic, seq, text, store.now_ts()))
        assert plan_context(store, topic, "mira", 0, "x").block is None
        assert book.record(profile="mira", run_key="r1", job_id="a1", topic_id=topic, message_id=ids[1], name="아침 정리", ok=True)
        plan = plan_context(store, topic, "mira", 0, "x")
        assert plan.block == "mira: 예약 결과"
        # 이번 턴이 도는 동안 들어온 결과는 다음 전달에 붙는다
        assert next_last_seen_seq(store, topic, "mira", 0, "x", 3, plan_context(store, topic, "mira", 2, "x")) == 1
        assert next_last_seen_seq(store, topic, "mira", 0, "x", 3, plan) == 3
        messages = (await env.ok(await env.get(f"/topics/{topic}/messages")))["items"]
        assert [m.get("schedule") for m in messages] == [None, {"profile": "mira", "job_id": "a1", "name": "아침 정리", "ok": True}]
        assert "schedule" not in messages[0]
