"""지운 시크릿 대화의 세션을 Hermes에서 지우는 장부 정리(계약 6절 **시크릿 대화**의 지우기). 가짜 Hermes와 시험 시계로 확인한다."""

from __future__ import annotations

import asyncio
import threading
from typing import Any

import pytest

from fake_customers import FakeCustomerSessions
from fake_hermes import FakeHermes
from harness import Env, TestClock, async_test, make_env, new_topic, wait_for
from hejo_app import secret
from hejo_app.runner import HermesError, HermesUnavailable
from hejo_app.runtime import build_runtime
from hejo_app.secret_sessions import SecretSessions
from hejo_app.store import Store
from stage6_util import ok_message

DAY = 86400


async def secret_topic(env: Env, project: str, profile: str = "mira") -> tuple[str, str]:
    """시크릿 대화를 시작해 답을 받고 (주제, Hermes 세션)을 돌려준다. 세션은 장부에 있다."""
    body = {"text": "안녕", "secret": True, "to": [profile]}
    topic = (await env.ok(await env.post(f"/projects/{project}/topics/start", body), 201))["topic"]["id"]
    await env.idle()
    session = session_of(env, topic)
    secret.remember(env.runtime.store, profile, session)
    return topic, session


async def plain_topic(env: Env, project: str) -> tuple[str, str]:
    topic = (await env.ok(await env.post(f"/projects/{project}/topics", {"title": "일반"}), 201))["id"]
    await ok_message(env, topic, text="안녕", to=["mira"])
    await env.idle()
    return topic, session_of(env, topic)


def session_of(env: Env, topic: str) -> str:
    return env.runtime.store.scalar("SELECT hermes_session_id FROM topic_sessions WHERE topic_id = ?", (topic,))


def ledger(store: Store) -> dict[str, str | None]:
    return {r["hermes_session_id"]: r["deleted_at"] for r in store.all("SELECT hermes_session_id, deleted_at FROM secret_sessions")}


async def tick(env: Env) -> None:
    await SecretSessions(env.runtime.store, env.fake).tick()


def erased(fake: FakeHermes) -> list[tuple[str, list[str]]]:
    """지금까지 Hermes에 지우라고 한 것 전부."""
    return [(call["profile"], call["session_ids"]) for call in fake.calls_of("delete_sessions")]


def fail_for(fake: FakeHermes, monkeypatch: pytest.MonkeyPatch, name: str, profile: str) -> None:
    """그 직원을 부를 때만 실패하게 한다."""
    real = getattr(fake, name)

    def call(target: str, *args: Any) -> Any:
        if target == profile:
            raise HermesError("실패")
        return real(target, *args)

    monkeypatch.setattr(fake, name, call)


# -- 지우는 것(AC-5.1, 5.4) ------------------------------------------------------------------------------------------------
@async_test
async def test_deleting_a_secret_topic_erases_its_session_and_no_other(hermes_home):
    async with make_env(hermes_home) as env:
        project, _ = await new_topic(env, lead="mira")
        gone, gone_session = await secret_topic(env, project)
        _, kept_session = await secret_topic(env, project)
        plain, plain_session = await plain_topic(env, project)
        _, other_session = await plain_topic(env, project)
        env.fake.calls.clear()
        await tick(env)
        assert env.fake.calls == []  # 지운 주제가 없으면 Hermes를 부르지 않는다

        for topic in (gone, plain):
            await env.ok(await env.delete(f"/topics/{topic}"))
        await tick(env)
        assert erased(env.fake) == [("mira", [gone_session])]
        assert set(env.fake.sessions) == {kept_session, plain_session, other_session}
        assert ledger(env.runtime.store) == {gone_session: env.runtime.store.now_ts(), kept_session: None}

        await tick(env)
        assert len(erased(env.fake)) == 1  # 지운 것은 다시 부르지 않는다


@async_test
async def test_deleting_a_project_erases_every_secret_session_in_it(hermes_home):
    async with make_env(hermes_home) as env:
        project, _ = await new_topic(env, lead="mira")
        elsewhere, _ = await new_topic(env, lead="mira", name="다른 프로젝트")
        mira = {(await secret_topic(env, project))[1] for _ in range(2)}
        _, atlas = await secret_topic(env, project, "atlas")
        _, plain = await plain_topic(env, project)
        _, kept = await secret_topic(env, elsewhere)
        await env.ok(await env.delete(f"/projects/{project}"))
        await tick(env)
        assert {profile: set(ids) for profile, ids in erased(env.fake)} == {"mira": mira, "atlas": {atlas}}
        assert len(erased(env.fake)) == 2 and set(env.fake.sessions) == {plain, kept}


@async_test
async def test_a_session_whose_topic_vanished_while_it_was_being_opened_is_erased(hermes_home):
    """엔진은 연 세션을 `topic_sessions`와 장부에 한 트랜잭션으로 적는다. 주제가 이미 없으면 앞의 것은 0줄이고 장부만 남는다."""
    async with make_env(hermes_home) as env:
        project, _ = await new_topic(env, lead="mira")
        store = env.runtime.store
        topic = (await env.ok(await env.post(f"/projects/{project}/topics", {"title": "일반"}), 201))["id"]
        await env.ok(await env.delete(f"/topics/{topic}"))
        opened = env.fake.open_session("mira", idempotency_key="ts_gone", toolsets=[]).hermes_session_id
        with store.txn():
            assert store.run("UPDATE topic_sessions SET hermes_session_id = ? WHERE id = 'ts_gone'", (opened,)).rowcount == 0
            secret.remember(store, "mira", opened)
        await tick(env)
        assert erased(env.fake) == [("mira", [opened])] and opened not in env.fake.sessions


@async_test
async def test_many_sessions_go_in_batches_and_stuck_ones_do_not_hold_the_rest(hermes_home):
    async with make_env(hermes_home) as env:
        store, ids = env.runtime.store, [f"s{n:04}" for n in range(1001)]
        with store.txn():
            for session in ids:
                secret.remember(store, "mira", session)
        env.fake.undeletable = set(ids[:500])
        await tick(env)
        assert [len(batch) for _, batch in erased(env.fake)] == [500, 500, 1]
        assert {session for session, at in ledger(store).items() if at is None} == env.fake.undeletable


# -- 지우지 못한 때(AC-5.2) ------------------------------------------------------------------------------------------------
@pytest.mark.parametrize("fault", ["not connected", "refused"])
@async_test
async def test_a_failure_is_tried_again_and_logs_only_its_kind(hermes_home, caplog, fault):
    async with make_env(hermes_home) as env:
        project, _ = await new_topic(env, lead="mira")
        topic, session = await secret_topic(env, project)
        await env.ok(await env.delete(f"/topics/{topic}"))
        caplog.clear()
        if fault == "not connected":
            env.fake.unavailable = True
        else:
            env.fake.delete_error = HermesError(f"mira {session}")
        await tick(env)
        await tick(env)
        assert ledger(env.runtime.store) == {session: None} and session in env.fake.sessions
        assert (HermesUnavailable if fault == "not connected" else HermesError).__name__ in caplog.text
        assert session not in caplog.text and "mira" not in caplog.text

        env.fake.unavailable, env.fake.delete_error = False, None
        await tick(env)
        assert session not in env.fake.sessions and ledger(env.runtime.store) == {session: env.runtime.store.now_ts()}


@async_test
async def test_a_session_hermes_cannot_delete_yet_is_tried_again(hermes_home, caplog):
    async with make_env(hermes_home) as env:
        project, _ = await new_topic(env, lead="mira")
        stuck_topic, stuck = await secret_topic(env, project)
        topic, session = await secret_topic(env, project)
        for each in (stuck_topic, topic):
            await env.ok(await env.delete(f"/topics/{each}"))
        env.fake.undeletable = {stuck}
        caplog.clear()
        await tick(env)
        assert ledger(env.runtime.store) == {stuck: None, session: env.runtime.store.now_ts()}
        assert "1개" in caplog.text and stuck not in caplog.text

        env.fake.undeletable = set()
        await tick(env)
        assert erased(env.fake)[-1] == ("mira", [stuck]) and stuck not in env.fake.sessions
        assert None not in ledger(env.runtime.store).values()


@async_test
async def test_one_agent_failing_does_not_stop_the_others(hermes_home, monkeypatch):
    async with make_env(hermes_home) as env:
        store = env.runtime.store
        for profile in ("atlas", "mira"):  # 차례대로 부르므로 앞의 직원이 실패한다
            secret.remember(store, profile, f"old-{profile}")
        with monkeypatch.context() as patch:
            fail_for(env.fake, patch, "delete_sessions", "atlas")
            await tick(env)
        assert ledger(store) == {"old-atlas": None, "old-mira": store.now_ts()}
        await tick(env)

        env.clock.advance(8 * DAY)
        for profile in ("atlas", "mira"):
            secret.remember(store, profile, f"new-{profile}")
        fail_for(env.fake, monkeypatch, "clear_deleted", "atlas")
        fail_for(env.fake, monkeypatch, "delete_sessions", "mira")
        await tick(env)
        # 같은 직원 안에서도 지우기와 자취 정리는 서로 막지 않는다
        assert set(ledger(store)) == {"old-atlas", "new-atlas", "new-mira"}
        assert ledger(store)["new-atlas"] == store.now_ts() and ledger(store)["new-mira"] is None


@async_test
async def test_a_restarted_server_goes_on_from_the_ledger(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        project, _ = await new_topic(env, lead="mira")
        topic, session = await secret_topic(env, project)
        await env.ok(await env.delete(f"/topics/{topic}"))
        fake.unavailable = True
        await tick(env)
    fake.unavailable = False
    async with make_env(hermes_home, fake=fake) as env:
        await tick(env)
        assert erased(fake) == [("mira", [session])] and session not in fake.sessions


# -- 자취(AC-5.3) ----------------------------------------------------------------------------------------------------------
@async_test
async def test_traces_are_cleared_once_eight_days_after_the_deletion(hermes_home):
    async with make_env(hermes_home) as env:
        store = env.runtime.store
        for session in ("a", "b"):
            secret.remember(store, "mira", session)
        await tick(env)
        env.clock.advance(8 * DAY - 1)
        secret.remember(store, "mira", "later")
        await tick(env)
        assert env.fake.calls_of("clear_deleted") == [] and set(ledger(store)) == {"a", "b", "later"}

        env.clock.advance(1)
        env.fake.delete_error = HermesUnavailable()
        await tick(env)
        assert set(ledger(store)) == {"a", "b", "later"}  # 정리하지 못했으면 줄을 남겨 다음에 다시 한다
        env.fake.delete_error = None
        await tick(env)
        await tick(env)
        assert env.fake.calls_of("clear_deleted") == [{"profile": "mira"}] and set(ledger(store)) == {"later"}


# -- 목록에 없는 직원 -----------------------------------------------------------------------------------------------------------
@async_test
async def test_an_agent_missing_from_the_list_is_kept_until_it_is_seen_again(hermes_home, monkeypatch, caplog):
    """이름이 바뀐 직원의 기록은 새 이름 아래 남아 있고, 목록은 잠깐 덜 올 수 있다. 줄을 버리면 영영 지우지 못한다."""
    async with make_env(hermes_home) as env:
        store = env.runtime.store
        project, _ = await new_topic(env, lead="mira")
        _, living = await secret_topic(env, project)
        secret.remember(store, "mira", "orphan")
        listed, sessions = env.fake.list_profiles, SecretSessions(store, env.fake)

        def unreadable() -> list:
            raise HermesUnavailable()

        for listing in (unreadable, list, *[lambda: [p for p in listed() if p.name != "mira"]] * 2):
            monkeypatch.setattr(env.fake, "list_profiles", listing)
            await sessions.tick()
            assert ledger(store) == {living: None, "orphan": None} and erased(env.fake) == []
        assert caplog.text.count("직원이 목록에 없어 미룬 시크릿 세션") == 1  # 1분마다 되풀이해 적지 않는다

        monkeypatch.setattr(env.fake, "list_profiles", listed)
        await sessions.tick()
        left = ledger(store)
        assert left[living] is None and left["orphan"] is not None  # 주인 주제가 있는 줄은 주제를 지울 때까지 남는다


# -- 도는 방식 -------------------------------------------------------------------------------------------------------------
@async_test
async def test_requests_are_answered_while_hermes_is_slow_to_delete(hermes_home, monkeypatch):
    async with make_env(hermes_home) as env:
        secret.remember(env.runtime.store, "mira", "slow")
        asked, go = threading.Event(), threading.Event()

        def delete(profile: str, session_ids: list[str]) -> list[str]:
            asked.set()
            assert go.wait(10)
            return []

        monkeypatch.setattr(env.fake, "delete_sessions", delete)
        work = asyncio.create_task(tick(env))
        try:
            assert await asyncio.to_thread(asked.wait, 5)
            await env.ok(await env.get("/projects"))
            assert not work.done()
        finally:
            go.set()
        await work
        assert ledger(env.runtime.store) == {"slow": env.runtime.store.now_ts()}


@async_test
async def test_a_running_server_erases_without_being_asked(hermes_home):
    fake = FakeHermes.with_team()
    runtime = build_runtime(hermes_home, fake, fake, clock=TestClock(), customers=FakeCustomerSessions(), poll=True)
    try:
        secret.remember(runtime.store, "mira", "orphan")
        runtime.ensure_background()
        await wait_for(lambda: ledger(runtime.store)["orphan"] is not None)
        assert erased(fake) == [("mira", ["orphan"])]
    finally:
        await runtime.shutdown()


@async_test
async def test_a_broken_ledger_read_does_not_end_the_check(hermes_home, monkeypatch, caplog):
    async with make_env(hermes_home) as env:
        secret.remember(env.runtime.store, "mira", "orphan")
        with monkeypatch.context() as patch:
            patch.setattr(env.runtime.store, "all", lambda *args: 1 / 0)
            await tick(env)
        assert "ZeroDivisionError" in caplog.text
        await tick(env)
        assert erased(env.fake) == [("mira", ["orphan"])]
