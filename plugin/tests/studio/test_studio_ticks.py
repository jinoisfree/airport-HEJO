"""런타임의 개발팀장 진행 알림 주기(_studio_ticks). 독립 검증 지적: 재시작 뒤 앱이 /studio/jobs를 부르기 전에는
일반 채팅 연결(ServiceChat.loop)이 없어 relay가 매번 503으로 건너뛰었다. 주기가 스스로 루프를 걸어 둔다."""
from __future__ import annotations

import asyncio
from types import SimpleNamespace

from hejo_app.runtime import _studio_ticks


def test_ticks_attach_the_running_loop_and_call_jobs_tick():
    calls = []

    async def scenario():
        chat = SimpleNamespace(loop=None)
        jobs = SimpleNamespace(tick=lambda: calls.append(chat.loop) or 0)
        service = SimpleNamespace(studio_jobs=jobs, studio_chat=chat)
        task = asyncio.create_task(_studio_ticks(service, every=0.01))
        for _ in range(200):
            if calls:
                break
            await asyncio.sleep(0.01)
        task.cancel()
        try:
            await task
        except asyncio.CancelledError:
            pass
        return chat.loop, asyncio.get_running_loop()

    attached, running = asyncio.run(scenario())
    assert attached is running
    assert calls and calls[0] is running


def test_ticks_keep_an_existing_loop_and_survive_tick_errors():
    seen = []

    async def scenario():
        other = object()
        chat = SimpleNamespace(loop=other)

        def tick():
            seen.append(chat.loop)
            raise RuntimeError("boom")

        service = SimpleNamespace(studio_jobs=SimpleNamespace(tick=tick), studio_chat=chat)
        task = asyncio.create_task(_studio_ticks(service, every=0.01))
        for _ in range(200):
            if len(seen) >= 2:
                break
            await asyncio.sleep(0.01)
        task.cancel()
        try:
            await task
        except asyncio.CancelledError:
            pass
        return other

    other = asyncio.run(scenario())
    assert len(seen) >= 2 and all(s is other for s in seen)
