"""계약 8절 상태 판정(주제·직원·프로젝트 요약). DB의 사실(대기 항목·전달·메시지)에서 매번 계산한다.

'고객 카드 대기'(hejo-v1-4)는 이 파일의 `card_waits` 한 곳에서만 판정한다. 주제 상태·직원 상태·`GET /pending`의 `card_topics`와
알림(보관·가져오기·시간이 지남)이 모두 그 결과를 쓴다.
"""

from __future__ import annotations

import json
import sqlite3
from datetime import timedelta
from itertools import groupby
from typing import Any, NamedTuple

from .clock import format_ts
from .constants import CUSTOMER_CARD_ASK_LABELS, CUSTOMER_RESULT_GRACE_SECONDS, CUSTOMER_WAIT_RETURN_DAYS, PROJECT_STATUS_PRIORITY
from .store import Store


class CardWait(NamedTuple):
    """고객 카드 대기인 주제 하나와 아직 답을 기다리는 카드의 작성자들."""

    topic_id: str
    project_id: str
    author_profiles: tuple[str, ...]
    archived: bool
    created_at: str  # 주제의 created_at


def _inquiry_card(card_json: str) -> tuple[set[str], bool]:
    """원본이 명시한 문의 참조와 사장의 답을 기다리는지 여부를 읽는다."""
    try:
        card: Any = json.loads(card_json)
    except ValueError:
        return set(), False
    if not isinstance(card, dict):
        return set(), False
    cards = card.get("cards")
    refs = {ref for item in cards if isinstance(item, dict)
            and isinstance(ref := item.get("ref"), str) and ref.strip()} if isinstance(cards, list) else set()
    nxt = card.get("next")
    return refs, isinstance(nxt, list) and any(label in nxt for label in CUSTOMER_CARD_ASK_LABELS)


def card_waits(store: Store, project_id: str | None = None, topic_id: str | None = None) -> list[CardWait]:
    """D225 고객 문의별 최신 카드로 대기 여부를 구한 뒤 주제별로 모은다.

    참조가 있는 카드는 지목한 문의마다 그 문의 하나만 지목한 새 카드가 올 때까지 남는다. 여럿을 지목한 카드는 다른 문의를
    닫거나 갈음하지 않는다. 답은 그 카드의 버튼 답과, 그 카드가 마지막으로 가져온 카드일 때 쓴 사용자 글이며, 답한 뒤에는
    결과 유예와 카드가 돌아오는 기간을 따른다. 참조 없는 카드는 마지막으로 가져온 글일 때 기존의 최신 글과 결과 유예를 사용한다.
    보관 여부는 결과에 담아 부르는 쪽이 쓴다."""
    now = store.clock.now()
    oldest = format_ts(now - timedelta(days=CUSTOMER_WAIT_RETURN_DAYS))
    due = format_ts(now - timedelta(seconds=CUSTOMER_RESULT_GRACE_SECONDS))
    params = []
    scope = ""
    if project_id is not None:
        scope += " AND t.project_id = ?"
        params.append(project_id)
    if topic_id is not None:
        scope += " AND t.id = ?"
        params.append(topic_id)
    # 고객 주제로 좁히고 CROSS JOIN으로 주제부터 읽게 한다. 아니면 가져온 글이 없는 모든 대화의 메시지를 끝까지 훑는다
    rows = store.all(
        """
        SELECT t.id AS topic_id, t.project_id AS project_id, t.archived AS archived, t.created_at AS created_at,
               m.id, m.author_profile, m.card, m.created_at AS card_at,
               CASE WHEN m.seq = imported.seq THEN (
                   m.seq = last.seq OR (
                       m.created_at > ?
                       AND NOT EXISTS (SELECT 1 FROM deliveries WHERE topic_id = t.id AND state IN ('queued','running'))
                       AND COALESCE((SELECT MAX(finished_at) FROM deliveries WHERE topic_id = t.id AND finished_ord > m.completed_ord),
                                    last.created_at) <= ?))
               ELSE 0 END AS legacy_wait
        FROM topics t
        CROSS JOIN messages imported ON imported.topic_id = t.id
             AND imported.seq = (SELECT MAX(seq) FROM messages WHERE topic_id = t.id AND hermes_message_uid IS NOT NULL)
        CROSS JOIN messages last ON last.topic_id = t.id AND last.seq = (SELECT MAX(seq) FROM messages WHERE topic_id = t.id)
        CROSS JOIN messages m ON m.topic_id = t.id AND m.hermes_message_uid IS NOT NULL AND m.card IS NOT NULL
        WHERE t.origin_session_id IS NOT NULL
        """ + scope + " ORDER BY t.id, m.seq DESC",
        (oldest, due, *params),
    )
    keyed: list[sqlite3.Row] = []
    waiting: list[sqlite3.Row] = []
    for _, cards in groupby(rows, key=lambda row: row["topic_id"]):
        seen: set[str] = set()  # 더 새로운 카드가 하나만 지목한 문의
        for row in cards:
            refs, asks = _inquiry_card(row["card"])
            if not refs:
                if asks and row["legacy_wait"]:
                    waiting.append(row)
                continue
            if asks and not refs <= seen:
                keyed.append(row)
            if len(refs) == 1:
                seen |= refs

    if keyed:
        replies = {r["card_id"]: r for r in store.all(
            """
            SELECT COALESCE(r.customer_card_id,
                            (SELECT c.id FROM messages c WHERE c.topic_id = t.id AND c.seq < r.seq
                             AND c.hermes_message_uid IS NOT NULL AND c.card IS NOT NULL
                             ORDER BY c.seq DESC LIMIT 1)) AS card_id,
                   MAX(COALESCE((SELECT MAX(d.finished_at) FROM deliveries d WHERE d.topic_id = t.id AND d.message_id = r.id),
                                r.created_at)) AS answered_at,
                   MAX(EXISTS (SELECT 1 FROM deliveries d WHERE d.topic_id = t.id AND d.message_id = r.id
                               AND d.state IN ('queued','running'))) AS running
            FROM topics t
            CROSS JOIN messages r ON r.topic_id = t.id AND (r.customer_card_id IS NOT NULL OR r.author_kind = 'user')
            WHERE t.origin_session_id IS NOT NULL
            """ + scope + " GROUP BY card_id",
            tuple(params),
        )}
        for row in keyed:
            reply = replies.get(row["id"])
            if reply is None or (not reply["running"] and row["card_at"] > oldest and reply["answered_at"] <= due):
                waiting.append(row)

    by_topic: dict[str, list[sqlite3.Row]] = {}
    for row in waiting:
        by_topic.setdefault(row["topic_id"], []).append(row)
    return [
        CardWait(topic, cards[0]["project_id"], tuple(dict.fromkeys(r["author_profile"] for r in cards if r["author_profile"])),
                 bool(cards[0]["archived"]), cards[0]["created_at"])
        for topic, cards in by_topic.items()
    ]


def card_wait_authors(store: Store, project_id: str, topic_id: str) -> tuple[str, ...]:
    """주제에서 답을 기다리는 고객 카드를 쓴 직원들(보관 여부와 무관)."""
    waits = card_waits(store, project_id, topic_id)
    return waits[0].author_profiles if waits else ()


def pending_card_topics(store: Store, project_id: str | None = None, topic_id: str | None = None) -> list[dict[str, str]]:
    """`GET /pending`의 `card_topics`(계약 6절): 보관되지 않은 고객 카드 대기 주제, 주제 created_at·topic_id 오름차순(자르기 전)."""
    live = sorted((w for w in card_waits(store, project_id, topic_id) if not w.archived), key=lambda w: (w.created_at, w.topic_id))
    return [{"project_id": w.project_id, "topic_id": w.topic_id, "created_at": w.created_at} for w in live]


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
    holding.update(w.topic_id for w in card_waits(store, project_id, topic_id))  # 고객 카드 대기도 HOLDING(1순위)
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
                          AND COALESCE(d.error_code, '') <> 'interrupted'
                          AND d.seq = (SELECT MAX(seq) FROM deliveries WHERE message_id = m.id AND recipient_profile = d.recipient_profile
                                       AND follow_up_of IS NULL AND head_relay IS NULL AND head_wake IS NULL))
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
    """직원 상태: HOLDING > PAGING > BOARDING > DELAYED > STANDBY(한 프로젝트 안에서의 그 직원).

    HOLDING: 이 직원의 대기 중인 허락, 또는 보관되지 않은 주제의 고객 카드 대기 중 이 직원이 쓴 카드."""
    def has_pending(kind: str) -> bool:
        return store.one(
            "SELECT 1 FROM pending WHERE project_id = ? AND profile = ? AND kind = ? AND state = 'pending' LIMIT 1",
            (project_id, profile, kind),
        ) is not None

    if has_pending("approval") or any(not w.archived and profile in w.author_profiles for w in card_waits(store, project_id)):
        return "HOLDING"
    if has_pending("question"):
        return "PAGING"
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
