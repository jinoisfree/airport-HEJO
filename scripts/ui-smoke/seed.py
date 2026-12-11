"""AX 스모크용 시험 DB 시드(임시 HERMES_HOME의 플러그인 DB에만 쓴다).

사용법: python3 -I seed.py <hejo.db 경로> <JSON 설정 파일>
JSON: {"profile": "...", "project_id": "...", "held": ["topic_id", ...], "busy": ["topic_id", ...],
       "customer": {"project_id": "...", "topic_id": "...", "profile": "..."}}      (customer 는 선택, 10단계)

- held 주제마다: 직원 세션, 사용자 메시지, 진행 중(running) 전달, 스트리밍 답 메시지, 허락 대기(approval) 한 건.
  → 주제 상태 HOLDING, 위쪽 막대 '내 답 필요 N'에 잡힌다. 응답하면 플러그인이 approval.resolved 이벤트를 남긴다.
- busy 주제마다: 위와 같되 허락 대기는 없다 → 상태 BOARDING, 작업 줄·정지 버튼 시험용.
Hermes 세션 id는 비워 둔다(실제 Hermes 턴이 없으므로 중단·응답은 플러그인 DB 상태 변화로만 확인한다).
- customer(10단계 고객 채널): 이미 만들어 둔 프로젝트·주제 행(공개 API 로 만든 것)에 고객 채널 모양을 얹는다. 계약 5절·10절의 열
  `projects.customer_channel`(JSON), `topics.origin`·`origin_session_id`(JSON·문자열), `messages.card`(JSON)·`hermes_message_uid` 를 직접 쓴다.
  고객 주제에는 직원 글 하나와 **카드가 마지막 메시지**인 직원 메시지 하나(제목 `CARD_TITLE`, `next` 승인·거절·의견·종결)를 넣는다.
  Hermes 세션 id 는 비워 둬(묶지 않음) 플러그인의 고객 기록 가져오기가 이 주제를 건드리지 않는다. 고객 이름·글은 '고객 A' 같은 가짜 값만 쓴다.
열 이름을 지정해 넣으므로 6단계에서 열이 더해져도 기본값이 있으면 그대로 동작한다. 개인정보·토큰은 다루지 않는다.
"""

from __future__ import annotations

import json
import secrets
import sqlite3
import sys
from datetime import datetime, timezone


def stamp() -> str:
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def new_id(prefix: str) -> str:
    return f"{prefix}_{secrets.token_hex(6)}"


def seed_topic(db: sqlite3.Connection, project_id: str, topic_id: str, profile: str, *, held: bool, order: int) -> None:
    now = stamp()
    session_id = new_id("sess")
    user_msg, agent_msg, delivery = new_id("msg"), new_id("msg"), new_id("dlv")
    db.execute(
        "INSERT INTO topic_sessions(id, topic_id, profile, hermes_session_id, last_seen_seq, created_at) VALUES (?, ?, ?, NULL, 0, ?)",
        (session_id, topic_id, profile, now),
    )
    db.execute(
        "INSERT INTO messages(id, topic_id, seq, author_kind, text, state, recipients, created_at, completed_at) "
        "VALUES (?, ?, 1, 'user', ?, 'completed', ?, ?, ?)",
        (user_msg, topic_id, "시험용 요청입니다", json.dumps([profile]), now, now),
    )
    db.execute(
        "INSERT INTO deliveries(id, message_id, topic_id, project_id, recipient_profile, topic_session, state, reply_message_id, "
        "created_at, started_at) VALUES (?, ?, ?, ?, ?, ?, 'running', ?, ?, ?)",
        (delivery, user_msg, topic_id, project_id, profile, session_id, agent_msg, now, now),
    )
    db.execute(
        "INSERT INTO messages(id, topic_id, seq, author_kind, author_profile, delivery_id, text, state, created_at) "
        "VALUES (?, ?, 2, 'agent', ?, ?, ?, 'streaming', ?)",
        (agent_msg, topic_id, profile, delivery, "작업을 하는 중입니다", now),
    )
    db.execute("UPDATE topics SET last_message_at = ?, updated_at = ? WHERE id = ?", (now, now, topic_id))
    if held:
        payload = {
            "tool_name": "terminal", "command": "echo ui-smoke", "description": "시험용 명령 허락",
            "pattern_key": f"terminal:ui-smoke-{order}", "offers": ["once", "session", "always", "deny"],
        }
        db.execute(
            "INSERT INTO pending(id, kind, project_id, topic_id, delivery_id, profile, hermes_request_id, payload, state, created_at) "
            "VALUES (?, 'approval', ?, ?, ?, ?, ?, ?, 'pending', ?)",
            (new_id("pending"), project_id, topic_id, delivery, profile, f"req_smoke_{order}", json.dumps(payload), now),
        )


CARD_TITLE = "고객 A 답장 승인 요청"
CARD_NEXT = ["승인", "거절", "의견", "종결"]
CUSTOMER_SOURCES = ["instagram", "naver_talk"]


def customer_card() -> dict:
    """계약 5절 `CustomerCard` 모양(`cards`·`next`·`markdown`). 제목 heading 하나와 항목 셋 이상."""
    body = "안녕하세요, 고객 A님. 주문 확인 후 영업일 기준 2일 안에 발송해 드립니다."
    return {
        "cards": [{
            "type": "composed",
            "sections": [
                {"items": [{"kind": "text", "role": "heading", "text": CARD_TITLE}]},
                {"layout": "row", "items": [
                    {"kind": "badge", "text": "승인 대기", "tone": "warning"},
                    {"kind": "text", "role": "caption", "text": "인스타그램 DM · 고객 A"},
                ]},
                {"items": [{"kind": "text", "role": "body", "text": "배송은 언제 시작되나요?"}]},
                {"items": [{"kind": "divider"}, {"kind": "text", "role": "caption", "text": "보낼 답장"},
                           {"kind": "text", "role": "body", "text": body}]},
            ],
        }],
        "next": CARD_NEXT,
        "markdown": f"{CARD_TITLE}\n\n배송은 언제 시작되나요?\n\n보낼 답장\n{body}",
    }


def seed_customer(db: sqlite3.Connection, config: dict) -> None:
    """프로젝트에 고객 채널을 연결하고, 그 안의 주제 하나를 인스타 고객 주제(마지막 메시지가 카드)로 만든다."""
    project_id, topic_id, profile = config["project_id"], config["topic_id"], config["profile"]
    now = stamp()
    origin_session = f"instagram_{secrets.token_hex(16)}"
    db.execute(
        "UPDATE projects SET customer_channel = ?, updated_at = ? WHERE id = ?",
        (json.dumps({"profile": profile, "sources": CUSTOMER_SOURCES}), now, project_id),
    )
    db.execute(
        "UPDATE topics SET origin = ?, origin_session_id = ?, updated_at = ?, last_message_at = ? WHERE id = ?",
        (json.dumps({"kind": "customer", "source": "instagram", "hermes_session_id": origin_session}, ensure_ascii=False),
         origin_session, now, now, topic_id),
    )
    db.execute(
        "INSERT INTO topic_sessions(id, topic_id, profile, hermes_session_id, last_seen_seq, created_at) VALUES (?, ?, ?, NULL, 0, ?)",
        (new_id("sess"), topic_id, profile, now),
    )
    card = customer_card()
    rows = [
        (1, "인스타그램 DM 이 도착했어요 · 고객 A", None),
        (2, card["markdown"], card),   # 카드가 있는 메시지의 text 는 카드의 markdown(계약 5절)
    ]
    for seq, text, card in rows:
        db.execute("UPDATE meta SET value = CAST(value AS INTEGER) + 1 WHERE key = 'ord'")
        ordinal = int(db.execute("SELECT value FROM meta WHERE key = 'ord'").fetchone()[0])
        db.execute(
            "INSERT INTO messages(id, topic_id, seq, author_kind, author_profile, text, state, created_at, completed_at, completed_ord, "
            "card, hermes_message_uid) VALUES (?, ?, ?, 'agent', ?, ?, 'completed', ?, ?, ?, ?, ?)",
            (new_id("msg"), topic_id, seq, profile, text, now, now, ordinal,
             json.dumps(card, ensure_ascii=False) if card else None, f"uid-smoke-{secrets.token_hex(4)}-{seq}"),
        )


def main() -> int:
    if len(sys.argv) != 3:
        print("사용법: seed.py <hejo.db> <config.json>", file=sys.stderr)
        return 2
    with open(sys.argv[2], encoding="utf-8") as handle:
        config = json.load(handle)
    db = sqlite3.connect(sys.argv[1], timeout=10, isolation_level=None)
    db.execute("PRAGMA busy_timeout = 10000")
    db.execute("PRAGMA foreign_keys = ON")
    db.execute("BEGIN IMMEDIATE")
    try:
        order = 0
        for topic_id in config["held"]:
            order += 1
            seed_topic(db, config["project_id"], topic_id, config["profile"], held=True, order=order)
            # created_at 이 같은 초라도 /pending 순서(created_at, seq)가 held 목록 순서를 따른다.
        for topic_id in config["busy"]:
            order += 1
            seed_topic(db, config["project_id"], topic_id, config["profile"], held=False, order=order)
        if config.get("customer"):
            seed_customer(db, config["customer"])
        db.execute("COMMIT")
    except Exception as error:  # noqa: BLE001 - 시드 실패는 그대로 알린다
        db.execute("ROLLBACK")
        print(f"시드 실패: {type(error).__name__}: {error}", file=sys.stderr)
        return 1
    finally:
        db.close()
    print(f"시드 완료: held={len(config['held'])} busy={len(config['busy'])} customer={'예' if config.get('customer') else '아니오'}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
