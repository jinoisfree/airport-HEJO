"""계약 8절 상태 판정(주제·직원·프로젝트 요약). DB의 사실(대기 항목·전달·메시지)에서 매번 계산한다."""

from __future__ import annotations

from .constants import PROJECT_STATUS_PRIORITY
from .store import Store


def topic_status_map(store: Store, project_id: str, topic_id: str | None = None) -> dict[str, str]:
    """프로젝트(또는 그 안의 주제 하나)의 주제별 상태. 순위: HOLDING > PAGING > BOARDING > DELAYED > DEPARTED."""
    topic_filter = " AND topic_id = ?" if topic_id else ""
    extra: tuple = (topic_id,) if topic_id else ()
    topics = [
        r["id"]
        for r in store.all(
            "SELECT id FROM topics WHERE project_id = ?" + (" AND id = ?" if topic_id else ""),
            (project_id, *extra),
        )
    ]
    holding: set[str] = set()
    paging: set[str] = set()
    for r in store.all(
        "SELECT DISTINCT topic_id, kind FROM pending WHERE project_id = ? AND state = 'pending'" + topic_filter,
        (project_id, *extra),
    ):
        (holding if r["kind"] == "approval" else paging).add(r["topic_id"])
    boarding = {
        r["topic_id"]
        for r in store.all(
            "SELECT DISTINCT topic_id FROM deliveries WHERE project_id = ? AND state IN ('queued','running')"
            + topic_filter,
            (project_id, *extra),
        )
    }
    delayed = {
        r["topic_id"]
        for r in store.all(
            """
            SELECT m.topic_id AS topic_id FROM messages m
            WHERE m.author_kind = 'user'
              AND m.topic_id IN (SELECT id FROM topics WHERE project_id = ?)
              AND m.seq = (SELECT MAX(seq) FROM messages WHERE topic_id = m.topic_id AND author_kind = 'user')
              AND EXISTS (SELECT 1 FROM deliveries d WHERE d.message_id = m.id AND d.state = 'failed'
                          AND COALESCE(d.error_code, '') <> 'interrupted')
            """,
            (project_id,),
        )
    }
    result: dict[str, str] = {}
    for tid in topics:
        if tid in holding:
            result[tid] = "HOLDING"
        elif tid in paging:
            result[tid] = "PAGING"
        elif tid in boarding:
            result[tid] = "BOARDING"
        elif tid in delayed:
            result[tid] = "DELAYED"
        else:
            result[tid] = "DEPARTED"
    return result


def topic_status(store: Store, project_id: str, topic_id: str) -> str:
    return topic_status_map(store, project_id, topic_id).get(topic_id, "DEPARTED")


def agent_status(store: Store, project_id: str, profile: str) -> str:
    """직원 상태: HOLDING > PAGING > BOARDING > DELAYED > STANDBY(한 프로젝트 안에서의 그 직원)."""
    for kind, word in (("approval", "HOLDING"), ("question", "PAGING")):
        if store.one(
            "SELECT 1 FROM pending WHERE project_id = ? AND profile = ? AND kind = ? AND state = 'pending' LIMIT 1",
            (project_id, profile, kind),
        ):
            return word
    if store.one(
        "SELECT 1 FROM deliveries WHERE project_id = ? AND recipient_profile = ? AND state IN ('queued','running') LIMIT 1",
        (project_id, profile),
    ):
        return "BOARDING"
    last = store.one(
        "SELECT state, error_code FROM deliveries WHERE project_id = ? AND recipient_profile = ? "
        "AND state IN ('done','failed') ORDER BY finished_ord DESC, seq DESC LIMIT 1",
        (project_id, profile),
    )
    if last and last["state"] == "failed" and (last["error_code"] or "") != "interrupted":
        return "DELAYED"
    return "STANDBY"


def project_status(topic_states: list[str]) -> str:
    """보관되지 않은 주제들의 상태 중 가장 높은 것. 하나도 없으면 OPEN."""
    if not topic_states:
        return "OPEN"
    for word in PROJECT_STATUS_PRIORITY:
        if word in topic_states:
            return word
    return "DEPARTED"
