"""10단계 주기 작업(계약 6절 '고객 채널' 1): 시작 때 한 번 + 주기, 실패 가두기, 연결 직후 바로 한 번, 종료 때 정지."""

from __future__ import annotations

import asyncio

import httpx

from fake_customers import FakeCustomerSessions, card_board
from fake_hermes import FakeHermes
from harness import MOUNT_PREFIX, TestClock, async_test, make_env, mounted_app, wait_for
from hejo_app import runtime as rt_mod
from hejo_app.constants import CUSTOMER_POLL_SECONDS
from hejo_app.runtime import build_runtime
from test_stage10_sync import connect, messages_of, sid, topics_of


def test_poll_interval_is_the_contract_constant():
    assert CUSTOMER_POLL_SECONDS == 5


@async_test
async def test_poller_runs_once_at_start_then_every_interval(tmp_path):
    async with make_env(tmp_path / "h") as env:
        pid, ws = await connect(env)
        env.customers.add_session("mira", sid(1), cwd=ws, title="고객 A", with_card=True)
        sync = env.runtime.customers
        sync.poll_seconds = 0.05
        assert not sync.running
        sync.start()
        assert sync.running
        await wait_for(lambda: env.runtime.store.scalar("SELECT COUNT(*) FROM topics") == 1)  # 시작하자마자 한 번(주기를 기다리지 않는다)
        env.customers.add_session("mira", sid(2), cwd=ws, title="고객 B", with_card=True)
        env.customers.add_card("mira", sid(1), card_board("a"), uid="u1")
        await wait_for(lambda: env.runtime.store.scalar("SELECT COUNT(*) FROM topics") == 2
                       and env.runtime.store.scalar("SELECT COUNT(*) FROM messages") == 3)  # 첫 카드 둘 + 새 카드 하나
        sync.start()  # 이미 돌고 있으면 두 번째 작업을 만들지 않는다
        assert sum(1 for t in asyncio.all_tasks() if "CustomerChannelSync._loop" in repr(t)) == 1


@async_test
async def test_first_cycle_happens_immediately_even_with_a_long_interval(tmp_path):
    async with make_env(tmp_path / "h") as env:
        pid, ws = await connect(env)
        env.customers.add_session("mira", sid(1), cwd=ws, title="고객 A", with_card=True)
        env.runtime.customers.poll_seconds = 3600
        env.runtime.customers.start()
        await wait_for(lambda: env.runtime.store.scalar("SELECT COUNT(*) FROM topics") == 1)


@async_test
async def test_a_failing_cycle_does_not_stop_the_poller(tmp_path):
    async with make_env(tmp_path / "h") as env:
        pid, ws = await connect(env)
        env.customers.add_session("mira", sid(1), cwd=ws, title="고객 A", with_card=True)
        env.customers.fail = RuntimeError("읽기가 두 번 실패한다")
        env.customers.fail_remaining = 2
        env.runtime.customers.poll_seconds = 0.02
        env.runtime.customers.start()
        await wait_for(lambda: env.runtime.store.scalar("SELECT COUNT(*) FROM topics") == 1)
        assert env.runtime.customers.running


@async_test
async def test_an_exception_escaping_run_once_does_not_stop_the_loop(tmp_path):
    async with make_env(tmp_path / "h") as env:
        pid, ws = await connect(env)
        sync = env.runtime.customers
        calls = {"n": 0}
        real = sync.run_once

        async def flaky():
            calls["n"] += 1
            if calls["n"] <= 2:
                raise RuntimeError("주기 전체가 터진다")
            return await real()

        sync.run_once = flaky  # type: ignore[method-assign]
        sync.poll_seconds = 0.02
        sync.start()
        await wait_for(lambda: calls["n"] >= 4)
        assert sync.running


@async_test
async def test_connecting_a_channel_wakes_the_poller_without_waiting_for_the_interval(tmp_path):
    async with make_env(tmp_path / "h") as env:
        sync = env.runtime.customers
        sync.poll_seconds = 3600
        sync.start()
        await asyncio.sleep(0.05)  # 첫 주기(연결 없음)가 끝나고 긴 대기에 들어간다
        project = await env.ok(await env.post("/projects", {"name": "고객", "members": ["mira"], "lead": "mira"}), 201)
        env.customers.add_session("mira", sid(1), cwd=project["workspace_path"], title="고객 A", with_card=True)
        await env.ok(await env.put(f"/projects/{project['id']}/customer-channel", {"profile": "mira", "sources": ["instagram"]}))
        await wait_for(lambda: env.runtime.store.scalar("SELECT COUNT(*) FROM topics") == 1)


@async_test
async def test_runtime_shutdown_stops_the_poller(tmp_path):
    async with make_env(tmp_path / "h") as env:
        sync = env.runtime.customers
        sync.poll_seconds = 0.02
        sync.start()
        assert sync.running
        task = sync._task
        await env.runtime.shutdown()
        assert not sync.running and task.done()  # 종료하면 주기 작업이 정지한다
    # make_env가 끝나며 shutdown을 한 번 더 불러도(닫힌 저장소) 오류가 없어야 한다


@async_test
async def test_poller_does_not_start_without_a_reader(tmp_path):
    async with make_env(tmp_path / "h") as env:
        env.runtime.customers.reader = None
        env.runtime.customers.start()
        assert not env.runtime.customers.running


@async_test
async def test_first_request_starts_the_poller_only_for_the_real_adapter_path(tmp_path):
    """`poll=True`로 만든 실행 환경은 이벤트 루프 안에서 처음 `get_runtime()`을 부를 때 주기 작업을 시작한다(= 플러그인 시작). 아니면 시작하지 않는다."""
    fake = FakeHermes.with_team()
    customers = FakeCustomerSessions()
    runtime = build_runtime(tmp_path / "h", fake, fake, clock=TestClock(), customers=customers, poll=True, poll_seconds=0.05)
    rt_mod.configure(lambda: runtime)
    app = mounted_app()
    try:
        assert not runtime.customers.running  # 루프 밖의 구성만으로는 시작하지 않는다
        async with httpx.AsyncClient(transport=httpx.ASGITransport(app=app), base_url="http://127.0.0.1:9119") as client:
            assert (await client.get(MOUNT_PREFIX + "/health")).status_code == 200
            assert runtime.customers.running
            project = (await client.post(MOUNT_PREFIX + "/projects", json={"name": "고객", "members": ["mira"], "lead": "mira"})).json()
            customers.add_session("mira", sid(1), cwd=project["workspace_path"], title="고객 A", with_card=True)
            await client.put(f"{MOUNT_PREFIX}/projects/{project['id']}/customer-channel", json={"profile": "mira", "sources": ["instagram"]})
            await wait_for(lambda: runtime.store.scalar("SELECT COUNT(*) FROM topics") == 1)
    finally:
        await runtime.shutdown()
        rt_mod.reset()

    passive = build_runtime(tmp_path / "p", fake, fake, clock=TestClock(), customers=customers)  # poll 기본 False
    rt_mod.install(passive)
    try:
        async with httpx.AsyncClient(transport=httpx.ASGITransport(app=mounted_app()), base_url="http://127.0.0.1:9119") as client:
            await client.get(MOUNT_PREFIX + "/health")
        assert not passive.customers.running
    finally:
        await passive.shutdown()


@async_test
async def test_poller_and_requests_share_the_database_without_interfering(tmp_path):
    """주기 작업이 도는 동안에도 요청(전송·목록)이 정상이고, 가져온 메시지와 전송한 메시지가 한 순번 줄 안에 섞여 쌓인다."""
    async with make_env(tmp_path / "h") as env:
        pid, ws = await connect(env)
        env.customers.add_session("mira", sid(1), cwd=ws, title="고객 A", with_card=True)
        env.fake.bind_session(sid(1), "mira")
        env.runtime.customers.poll_seconds = 0.01
        env.runtime.customers.start()
        await wait_for(lambda: env.runtime.store.scalar("SELECT COUNT(*) FROM topics") == 1)
        tid = (await topics_of(env, pid))[0]["id"]
        for n in range(5):
            env.customers.add_card("mira", sid(1), card_board(f"c{n}"), uid=f"u{n}")
            await env.ok(await env.post(f"/topics/{tid}/messages", {"text": f"글 {n}", "to": ["mira"]}), 201)
        await env.idle()
        await wait_for(lambda: env.runtime.store.scalar("SELECT COUNT(*) FROM messages WHERE hermes_message_uid IS NOT NULL") == 6)
        seqs = [m["seq"] for m in await messages_of(env, tid)]
        assert seqs == list(range(1, len(seqs) + 1)) and len(seqs) == 16  # 사용자 5 + 직원 답 5 + 카드 5 + 처음 카드 1, 순번 구멍·중복 없음
