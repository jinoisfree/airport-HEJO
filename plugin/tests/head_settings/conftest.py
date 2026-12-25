"""헤드가 바꾸는 설정 시험의 공용 도우미. 실제 조립(`make_env`)에 헤드(`default`)를 지정하고 줄에 넘길 문맥을 준다."""

from __future__ import annotations

import asyncio
from contextlib import asynccontextmanager
from pathlib import Path
from typing import AsyncIterator

from harness import Env, make_env, new_topic
from hejo_app.head_settings.row import At, Ctx, Row

HEAD = "default"


@asynccontextmanager
async def settings_env(home: Path) -> AsyncIterator[tuple[Env, Ctx]]:
    """임시 `HERMES_HOME`의 서버 하나. `ctx.head_topic_id`는 헤드가 구성원인 일반 프로젝트의 주제다."""
    async with make_env(home) as env:
        service = env.runtime.service
        service.head_desk.loop = asyncio.get_running_loop()
        revision = (await env.ok(await env.get("/head")))["revision"]
        await env.ok(await env.put("/head", {"profile": HEAD, "revision": revision}))
        _project, topic = await new_topic(env, title="설정 바꾸기", members=(HEAD, "atlas", "mira"))
        yield env, Ctx(service=service, app=service.head_settings.app, head_profile=HEAD, head_topic_id=topic)


async def write_then_read(ctx: Ctx, row: Row, at: At, value, *, confirmed: bool = True):
    """줄 하나를 desk가 하는 순서(parse → write → read)로 바꾸고 다시 읽은 값."""
    parsed = await row.parse(ctx, at, value)
    await row.write(ctx, at, parsed, confirmed)
    return await row.read(ctx, at)
