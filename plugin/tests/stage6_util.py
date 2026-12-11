"""6단계 시험 공용 도우미: 첨부 올리기, 보관된 이벤트 읽기, 메시지 조회, 직원 답 진행 대기."""

from __future__ import annotations

import base64
import json
from typing import Any

from harness import Env, wait_for


async def upload(env: Env, topic_id: str, name: str = "a.png", mime: str = "image/png", data: bytes = b"\x89PNG\r\n\x1a\n") -> dict[str, Any]:
    body = {"name": name, "mime": mime, "data_base64": base64.b64encode(data).decode()}
    return await env.ok(await env.post(f"/topics/{topic_id}/attachments", body), 201)


async def post_message(env: Env, topic_id: str, **body: Any) -> Any:
    """`POST /messages`를 보내고 응답 객체(`httpx.Response`)를 그대로 돌려준다."""
    return await env.post(f"/topics/{topic_id}/messages", body)


async def ok_message(env: Env, topic_id: str, **body: Any) -> dict[str, Any]:
    return await env.ok(await post_message(env, topic_id, **body), 201)


def stored_events(env: Env, *types: str) -> list[dict[str, Any]]:
    """보관된 이벤트(`message.delta` 제외)를 순서대로 `{type, data, seq}`로."""
    rows = env.runtime.store.all("SELECT seq, type, data FROM events ORDER BY seq")
    return [{"seq": r["seq"], "type": r["type"], "data": json.loads(r["data"])} for r in rows if not types or r["type"] in types]


async def agent_replies(env: Env, topic_id: str) -> list[dict[str, Any]]:
    items = (await env.ok(await env.get(f"/topics/{topic_id}/messages", limit=100)))["items"]
    return [m for m in items if m["author_kind"] == "agent"]


def delivery_state(env: Env, delivery_id: str) -> str:
    return env.runtime.store.scalar("SELECT state FROM deliveries WHERE id = ?", (delivery_id,))


async def wait_running(env: Env, delivery_id: str) -> None:
    """그 전달이 `running`이고 Hermes 턴이 실제로 시작될 때까지(가짜 Hermes의 `run_turn` 기록으로 확인)."""
    await wait_for(lambda: delivery_state(env, delivery_id) == "running")
    await wait_for(lambda: any(c["delivery_id"] == delivery_id for c in env.fake.calls_of("run_turn")))


def dump_database_text(env: Env) -> str:
    """DB 전체를 텍스트로(값이 새는지 찾는 용도)."""
    return "\n".join(env.runtime.store.conn.iterdump())
