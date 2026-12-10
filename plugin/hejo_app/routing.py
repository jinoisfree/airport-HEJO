"""계약 9절: 받는 직원 결정(9.1)과 편명(9.2)."""

from __future__ import annotations

import sqlite3

from . import errors
from .store import Store


def flight_code(flight_no: int) -> str:
    """`HJ` + 최소 3자리 0채움 십진수(자릿수가 넘으면 그대로): 1→HJ001, 999→HJ999, 1000→HJ1000."""
    return f"HJ{flight_no:03d}"


def project_members(store: Store, project_id: str) -> list[str]:
    return [r["profile"] for r in store.all("SELECT profile FROM project_members WHERE project_id = ? ORDER BY rowid", (project_id,))]


def last_responder(store: Store, topic_id: str) -> str | None:
    """마지막으로 답을 끝낸 직원: `state='completed'`인 직원 메시지 중 가장 늦게 끝난 것의 작성자.

    `completed_at`은 초 단위라 동률이 흔하므로 끝난 순서를 세는 `completed_ord`로 가린다(실패·취소 답은 제외).
    """
    row = store.one(
        "SELECT author_profile FROM messages WHERE topic_id = ? AND author_kind = 'agent' AND state = 'completed' "
        "AND completed_ord IS NOT NULL ORDER BY completed_ord DESC, seq DESC LIMIT 1",
        (topic_id,),
    )
    return row["author_profile"] if row else None


def default_recipient(store: Store, topic_id: str, project_id: str, lead_profile: str | None) -> dict[str, str] | None:
    """9.1절 2·3번 규칙의 지금 결과(1번 멘션은 요청마다 다르므로 없음)."""
    members = set(project_members(store, project_id))
    last = last_responder(store, topic_id)
    if last and last in members:
        return {"profile": last, "reason": "last_responder"}
    if lead_profile and lead_profile in members:
        return {"profile": lead_profile, "reason": "lead"}
    return None


def resolve_recipients(
    store: Store, topic: sqlite3.Row, project: sqlite3.Row, to: list[str] | None
) -> tuple[list[str], str]:
    """(받는 직원들, `recipient_rule`). 받을 수 없으면 아무것도 저장하지 않도록 오류를 올린다."""
    members = project_members(store, project["id"])
    if to:
        unique: list[str] = []
        for name in to:
            if name not in unique:
                unique.append(name)
        missing = [name for name in unique if name not in members]
        if missing:
            raise errors.not_a_member("멘션한 직원이 이 프로젝트의 멤버가 아닙니다. 아무것도 저장·전달하지 않았습니다.", missing)
        return unique, "mention"
    chosen = default_recipient(store, topic["id"], project["id"], project["lead_profile"])
    if chosen is None:
        raise errors.ApiError(422, "no_recipient", "멘션도, 마지막으로 답을 끝낸 직원도, 프로젝트 담당도 없습니다.")
    return [chosen["profile"]], chosen["reason"]
