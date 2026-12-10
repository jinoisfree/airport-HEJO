"""플러그인이 다시 시작되거나 종료될 때: 끝나지 못한 전달·대기 항목을 조용히 두지 않고 닫는다(`interrupted`·`timeout`).

보호하는 계약: 10절(모든 전달은 답 메시지를 갖고 `failed`·`cancelled`로 닫힘), 8절(`interrupted`는 DELAYED가 아님), 11.3절(`timeout`으로 닫힌 요청)."""

from __future__ import annotations

from fake_hermes import Delta, FakeHermes, Gate, Wait
from harness import TestClock, async_test, make_env, messages, new_topic, send, wait_for
from hejo_app.runtime import build_runtime
from seed import Seeder, contract_world


@async_test
async def test_restart_closes_unfinished_deliveries_and_pending_items(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        contract_world(Seeder(env.runtime))
        assert env.runtime.store.scalar("SELECT COUNT(*) FROM deliveries WHERE state = 'running'") == 3
    runtime = build_runtime(hermes_home, fake, fake, clock=TestClock())  # 새 프로세스: 시작할 때 복구한다
    store = runtime.store
    assert store.scalar("SELECT COUNT(*) FROM deliveries WHERE state IN ('queued','running')") == 0
    assert store.scalar("SELECT COUNT(*) FROM pending WHERE state = 'pending'") == 0
    row = store.one("SELECT * FROM deliveries WHERE id = 'dlv_example_4'")
    assert (row["state"], row["error_code"]) == ("failed", "interrupted")
    assert store.scalar("SELECT state FROM messages WHERE id = 'msg_example_6'") == "cancelled"  # 모든 전달은 답 메시지를 갖는다
    resolved = store.one("SELECT * FROM pending WHERE id = 'pnd_example_1'")
    assert (resolved["state"], resolved["resolved_by"]) == ("resolved", "timeout")
    events = [(r["type"], r["data"]) for r in store.all("SELECT type, data FROM events WHERE seq > 105 ORDER BY seq")]
    kinds = [t for t, _ in events]
    assert "approval.resolved" in kinds and "question.resolved" in kinds and kinds.count("message.completed") == 3
    assert "topic.updated" in kinds and "agent.status" in kinds
    from hejo_app.views import Views

    assert Views(store).topic_by_id("topic_example_1")["status"] == "DEPARTED"  # 중단은 DELAYED가 아니다


@async_test
async def test_graceful_shutdown_cancels_running_deliveries_with_a_closed_reply(hermes_home):
    fake = FakeHermes.with_team()
    env_cm = make_env(hermes_home, fake=fake)
    env = await env_cm.__aenter__()
    try:
        _, tid = await new_topic(env, ("mira",))
        fake.script("mira", Delta("하다가"), Wait(Gate()))
        await send(env, tid, "오래 걸리는 일", ["mira"])
        await wait_for(lambda: fake.active_turns == 1)
        await env.runtime.engine.shutdown()
        reply = [m for m in await messages(env, tid) if m["author_kind"] == "agent"][0]
        assert reply["state"] == "cancelled" and reply["text"] == "하다가"
        row = env.runtime.store.one("SELECT state, error_code FROM deliveries")
        assert (row["state"], row["error_code"]) == ("failed", "interrupted")
        assert fake.active_turns == 0  # 스트림을 닫았다
    finally:
        await env_cm.__aexit__(None, None, None)
