"""HEJO 자료 백업을 엔진·제품 어댑터·가짜 게이트웨이·관제실까지 이어 본다(계약 10절 **HEJO 자료 백업**).

백업 하나하나의 규칙은 `test_data_backup.py`가, 다시 켠 뒤의 전달은 `test_delivery_restart.py`가 본다.
"""

from __future__ import annotations

import asyncio
import threading
from dataclasses import replace

import pytest

from fake_gateway import Complete, Delta, Hold
from harness import async_test, make_env, messages, new_topic, send, wait_for
from hejo_app.clock import format_ts
from test_data_backup import calendar, restore, ssd  # noqa: F401 - fixture
from test_delivery_restart import answers, left, server  # noqa: F401 - fixture

GONE = "이 주제의 Hermes 대화가 없어졌습니다. 새 주제를 열어 주세요."


async def head_on(env) -> None:
    env.fake.toolset_configured["hejo_head"] = True
    await env.ok(await env.put("/head", {"profile": "default", "revision": 0}))


@async_test
async def test_copy_made_during_an_answer_goes_on_after_a_restore(server, ssd, calendar, tmp_path):  # noqa: F811
    gateway, gate = server.gateway, threading.Event()
    async with server.run() as env:
        await head_on(env)
        mem = env.runtime.head.mem
        mem.save_state(replace(mem.state(), last_consolidated_at=format_ts(server.clock.now())))  # 오늘 정리는 이미 했다
        gateway.script("mira", Delta("앞"), Hold(gate), Complete(text="첫 답"))
        gateway.script("mira", Complete(text="둘째 답"))
        _, known = await new_topic(env, ("mira",))
        first = (await send(env, known, "하나", ["mira"]))["deliveries"][0]["id"]
        await server.started()
        second = (await send(env, known, "둘", ["mira"]))["deliveries"][0]["id"]
        gateway.script("nova", Delta("앞"), Hold(gate), Complete(text="없어질 답"))
        _, lost = await new_topic(env, ("nova",))
        await send(env, lost, "셋", ["nova"])
        await server.started(2)
        await env.runtime.head.external.data.tick()
        assert left(env) == ["running", "queued", "running"]

    gate.set()  # 옛 서버가 꺼진 뒤에도 Hermes는 답을 끝낸다
    await wait_for(lambda: not any(s.pumping for s in gateway.sessions.values()), timeout=10)
    gone, = [key for key, session in gateway.sessions.items() if session.profile == "nova"]
    del gateway.sessions[gone]  # 새 맥의 Hermes에는 없는 대화
    copy, = ssd.backups.glob("data-*.bin")
    server.home = tmp_path / "new"
    server.home.mkdir()
    done = await asyncio.to_thread(restore, copy, server.home / "hejo_app")
    assert done.returncode == 0, done.stderr

    async with server.run() as env:
        await env.idle()
        assert await answers(env, known) == [("첫 답", "completed"), ("둘째 답", "completed")]
        assert [m["error"]["message"] for m in await messages(env, lost) if m["state"] == "failed"] == [GONE]
        assert left(env) == [] and server.asked() == [first, second]
        env.runtime.head.worker._maybe_consolidate()
        assert env.runtime.store.scalar("SELECT COUNT(*) FROM head_jobs WHERE kind = 'consolidate'") == 0
    assert gateway.violations == []


@pytest.mark.parametrize("restarts", [False, True])
@async_test
async def test_missing_volume_leaves_one_message_in_the_control_room(hermes_home, ssd, calendar, monkeypatch, restarts):  # noqa: F811
    monkeypatch.setattr("pathlib.Path.is_mount", lambda path: False)

    def told(env) -> list[str]:
        topic = env.runtime.head.mem.wake_topic_id()
        return [r["text"] for r in env.runtime.store.all(
            "SELECT text FROM messages WHERE topic_id = ? AND delivery_id IS NOT NULL", (topic,))]  # 주제의 첫 안내 글은 뺀다

    async def day(env, number: int) -> None:
        calendar(number)
        await env.runtime.head.external.data.tick()
        await env.idle()

    async with make_env(hermes_home) as env:
        await head_on(env)
        for number in range(3):
            await day(env, number)
        text, = told(env)
        assert text.startswith("HEJO 자료 백업이 2026-03-01 뒤로 되지 않았어요")
        if not restarts:
            await day(env, 3)
            assert told(env) == [text]
            return
    async with make_env(hermes_home) as env:
        await day(env, 2)
        await day(env, 3)
        assert told(env) == [text]
