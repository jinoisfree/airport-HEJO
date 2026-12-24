"""직원 단위 허용(계약 6절 **직원 단위 허용**). `agent_grants` 표에 닿는 유일한 모듈이다.

단위는 (직원, 서버, 도구)이고 이름만 둔다. 카드의 버튼, 응답 검사, 자동 응답이 모두 `offer` 하나로 판정하므로
버튼이 보이는 조건과 자동으로 허락하는 조건이 갈라지지 않는다.
"""

from __future__ import annotations

from typing import Any, Mapping

from .approval_text import McpRequest, mcp_request
from .format_guide import _customer_topic
from .ids import new_id
from .store import Store


def offer(store: Store, payload: Mapping[str, Any], topic_id: str) -> McpRequest | None:
    """이 허락 요청을 직원 단위로 줄 수 있으면 그 서버와 도구, 아니면 None. 선택지를 모르는 옛 대기도 주지 않는다."""
    from .head.vault_payment import requires_payment_confirmation

    request, offers = mcp_request(payload), payload.get("offers")
    if request is None or not isinstance(offers, (list, tuple)) or "session" not in offers:
        return None
    if requires_payment_confirmation(payload) or _customer_topic(store, topic_id):
        return None
    return request


def granted(store: Store, profile: str, payload: Mapping[str, Any], topic_id: str) -> bool:
    request = offer(store, payload, topic_id)
    return request is not None and store.one(
        "SELECT 1 FROM agent_grants WHERE profile = ? AND server = ? AND tool = ?", (profile, *request)) is not None


def add(store: Store, profile: str, request: McpRequest) -> None:
    store.run("INSERT OR IGNORE INTO agent_grants(id, profile, server, tool, created_at) VALUES (?, ?, ?, ?, ?)",
              (new_id("agent_grant"), profile, *request, store.now_ts()))


def listing(store: Store, profile: str) -> dict[str, Any]:
    """`GET /agents/{profile}/grants`의 모양. 최근 것부터다."""
    rows = store.all("SELECT id, server, tool, created_at FROM agent_grants WHERE profile = ? ORDER BY created_at DESC, rowid DESC",
                     (profile,))
    return {"items": [dict(r) for r in rows]}


def remove(store: Store, profile: str, grant_id: str) -> None:
    store.run("DELETE FROM agent_grants WHERE profile = ? AND id = ?", (profile, grant_id))


def forget(store: Store, profile: str) -> None:
    """같은 이름의 새 직원이 이전 직원의 허용을 물려받지 않게 모두 지운다."""
    store.run("DELETE FROM agent_grants WHERE profile = ?", (profile,))
