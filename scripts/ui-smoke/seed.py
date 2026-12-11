"""AX 스모크용 시험 DB 시드(임시 HERMES_HOME의 플러그인 DB에만 쓴다).

사용법: python3 -I seed.py <hejo.db 경로> <JSON 설정 파일>
JSON: {"profile": "...", "project_id": "...", "held": ["topic_id", ...], "busy": ["topic_id", ...]}

- held 주제마다: 직원 세션, 사용자 메시지, 진행 중(running) 전달, 스트리밍 답 메시지, 허락 대기(approval) 한 건.
  → 주제 상태 HOLDING, 위쪽 막대 '내 답 필요 N'에 잡힌다. 응답하면 플러그인이 approval.resolved 이벤트를 남긴다.
- busy 주제마다: 위와 같되 허락 대기는 없다 → 상태 BOARDING, 작업 줄·정지 버튼 시험용.
Hermes 세션 id는 비워 둔다(실제 Hermes 턴이 없으므로 중단·응답은 플러그인 DB 상태 변화로만 확인한다).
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
        db.execute("COMMIT")
    except Exception as error:  # noqa: BLE001 - 시드 실패는 그대로 알린다
        db.execute("ROLLBACK")
        print(f"시드 실패: {type(error).__name__}: {error}", file=sys.stderr)
        return 1
    finally:
        db.close()
    print(f"시드 완료: held={len(config['held'])} busy={len(config['busy'])}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
