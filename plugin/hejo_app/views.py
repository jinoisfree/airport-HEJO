"""계약 5절 리소스 모양. DB 행 → API 딕셔너리."""

from __future__ import annotations

import json
import logging
import sqlite3
from datetime import timedelta
from typing import TYPE_CHECKING, Any, Callable

from . import agent_grants, attachments as attachments_mod, choice_cards, routing, status, topic_groups, voice_guide
from .clock import format_ts, parse_ts
from .constants import FOLLOW_UP_WATCH_HOURS
from .store import Store

if TYPE_CHECKING:
    from .artifacts.repo import ArtifactRepo
    from .head.types import DelegationLink


log = logging.getLogger("hejo_app")


def topic_flight_code(row: sqlite3.Row) -> str:
    """주제 행의 편명(계약 5절 `Topic.flight_code`). 주제·대기·위임 줄이 모두 이 한 계산을 쓴다."""
    return routing.flight_code(row["flight_no"])


def topic_grant_offered(payload: dict[str, Any]) -> bool:
    """새 요청은 명시된 session만 인정한다. offers 키 자체가 없는 옛 대기 항목만 기존 동작을 유지한다."""
    if "offers" not in payload:
        return True
    offers = payload["offers"]
    return isinstance(offers, (list, tuple)) and "session" in offers


def approval_choices(payload: dict[str, Any]) -> list[str]:
    """대기 항목의 `choices`(계약 5절): `session`이 있으면 세 개, 없으면 `allow_once`·`deny` 두 개."""
    return ["allow_once", "allow_always_topic", "deny"] if topic_grant_offered(payload) else ["allow_once", "deny"]

class Views:
    def __init__(self, store: Store):
        self.store = store
        # 헤드 답의 위임 줄(계약 5절 `Message.delegations`). 통합 코드가 `relay.links`를 넣는다. 이 파일은 head 표를 읽지 않는다
        self.head_links: Callable[[str], list[DelegationLink]] | None = None
        # 주제별로 헤드가 맡기고 기다리는 직원(계약 5절 `Topic.waiting_on`). 통합 코드가 헤드 기억 저장소의 읽기를 넣는다
        self.head_waiting: Callable[[list[str]], dict[str, list[dict[str, Any]]]] | None = None
        # 헤드 주제와 짝인 개발 작업(계약 5절 `Topic.dev_link`·`offers`·`sign_request`)과 개발 결정 대기가 있는 헤드 주제들(계약 6절 `card_topics`).
        # 조립 코드가 개발 작업 서비스의 읽기를 넣는다. 둘 다 저장된 작업 행만 읽고 외부를 부르지 않는다
        self.dev_links: Callable[[str], dict[str, Any] | None] | None = None
        self.dev_waits: Callable[[], list[str]] | None = None
        # 헤드가 바꾼 설정(계약 6절 **헤드가 바꾸는 설정**): 답 아래의 줄, 주제별 표시, 확인 카드가 기다리는 주제들.
        # 조립 코드가 `head_settings/desk.py`의 읽기를 넣는다
        self.setting_changes: Callable[[str], list[dict[str, Any]]] | None = None
        self.setting_marks: Callable[[list[str]], dict[str, set[str]]] | None = None
        self.setting_waits: Callable[[], list[str]] | None = None
        # 문자 확인 카드(`sms/desk.py`): 답 하나의 카드들, 기다리는 카드가 있는 주제들
        self.sms_cards: Callable[[str], list[dict[str, Any]]] | None = None
        self.sms_waits: Callable[[], list[str]] | None = None
        self.artifacts: ArtifactRepo | None = None  # runtime이 만든 뒤 넣는다
        # 예약 결과로 들어온 글의 표시(계약 5절 `Message.schedule`). 조립 코드가 `schedules/book.py`의 읽기를 넣는다
        self.schedule_mark: Callable[[str], dict[str, Any] | None] | None = None

    # -- 메시지·전달 ----------------------------------------------------------------------------------------
    def rated_message(self, row: sqlite3.Row) -> dict[str, Any]:
        """글 목록 전용. 이벤트에서도 쓰는 message에는 평가를 넣지 않는다."""
        message = self.message(row)
        if row["author_kind"] == "agent":
            choice = self.store.one("SELECT rating FROM answer_ratings WHERE message_id=? AND revision>0", (row["id"],))
            if choice is not None:
                message["rating"] = choice["rating"]  # 취소는 명시적인 null
        return message

    def message(self, row: sqlite3.Row) -> dict[str, Any]:
        error = None
        if row["error_code"]:
            error = {"code": row["error_code"], "message": row["error_message"] or ""}
        recipients = json.loads(row["recipients"]) if row["recipients"] else None
        message = {
            "id": row["id"],
            "topic_id": row["topic_id"],
            "seq": row["seq"],
            "author_kind": row["author_kind"],
            "author_profile": row["author_profile"],
            "delivery_id": row["delivery_id"],
            "text": row["text"],
            "state": row["state"],
            "recipients": recipients,
            "cleared": bool(row["cleared"]),
            "error": error,
            "created_at": row["created_at"],
            "completed_at": row["completed_at"],
            "activities": self.activities(row["id"]) if row["author_kind"] == "agent" else [],
            "activities_truncated": bool(row["activities_truncated"]),
            "card": json.loads(row["card"]) if row["card"] else None,
        }
        if row["reply_part_of"]:
            # 앞서 공개한 부분은 완료 알림·카드·결과물이 없는 표시용 글이다.
            # 기존 화면이 도구 앞말을 나눠 그릴 수 있도록 원 전달 번호를 보낸다.
            message["delivery_id"] = row["reply_part_of"]
            message["reply_part"] = True
        if row["preludes"]:
            message["preludes"] = json.loads(row["preludes"])
        if row["author_kind"] == "user" and row["attachment_ids"]:
            attachments = self._message_attachments(row["topic_id"], json.loads(row["attachment_ids"]))
            if attachments:
                message["attachments"] = attachments
        elif row["author_kind"] == "agent" and row["state"] == "completed" and row["attachment_ids"]:
            ids = json.loads(row["attachment_ids"])
            if len(ids) == 1:
                image = attachments_mod.find_live(self.store, row["topic_id"], ids[0])
                if image and image["kind"] == "image" and image["mime"] == "image/jpeg":
                    message["attachments"] = [{k: image[k] for k in ("id", "name", "mime", "size", "kind")}]
        if row["head_route"]:  # 헤드가 연결한 글에만(계약 5절 Message.route). 저장 값의 내부 표시(new_topic)는 내지 않는다
            route = json.loads(row["head_route"])
            message["route"] = {k: route[k] for k in ("head_profile", "origin_topic_id", "origin_message_id")}
            if route.get("authored") == "head":  # 헤드가 대신 쓴 지시(V7.7). 원문 그대로 넘긴 글에는 키가 없다
                message["route"]["authored"] = "head"
        if (row["author_kind"] == "agent" and row["delivery_id"]
                and self.store.scalar("SELECT follow_up_of FROM deliveries WHERE id = ?", (row["delivery_id"],))):
            message["follow_up"] = True  # 후속 답에만(계약 5절). 다른 메시지에는 키가 없다
        choice_cards.decorate(self.store, row, message)
        voice_route = voice_guide.route(row["voice"])
        if voice_route:  # 음성으로 보낸 글과 그 답에만(계약 5절 Message.voice). 저장된 통화 맥락은 내지 않는다
            message["voice"] = {"route": voice_route}
        if row["author_kind"] == "agent" and row["delivery_id"] and self.head_links is not None:
            delegations = self._delegations(row["delivery_id"], row["topic_id"])
            if delegations:
                message["delegations"] = delegations
        if row["author_kind"] == "agent" and row["delivery_id"] and self.setting_changes is not None:
            changes = self._setting_changes(row["delivery_id"])
            if changes:  # 헤드가 설정을 바꾼 답에만. 다른 메시지에는 키가 없다
                message["setting_changes"] = changes
        if row["author_kind"] == "agent" and row["delivery_id"]:
            cards = self.sms_cards_of(row["delivery_id"])
            if cards:  # 헤드가 문자 카드를 만든 답에만. 다른 메시지에는 키가 없다
                message["sms_cards"] = cards
        if row["author_kind"] == "agent" and row["state"] == "completed" and self.artifacts is not None:
            saved = self.artifacts.refs(row["id"])
            if saved:
                message["artifacts"] = saved
        if row["author_kind"] == "agent" and not row["delivery_id"] and self.schedule_mark is not None:
            schedule = self.schedule_mark(row["id"])
            if schedule:  # 예약 결과 글에만. 다른 메시지에는 키가 없다
                message["schedule"] = schedule
        return message

    def _delegations(self, delivery_id: str, topic_id: str | None = None) -> list[dict[str, Any]]:
        """헤드 답 하나의 위임 줄(계약 5절 `Message.delegations`). 주제가 지워진 줄은 뺀다. 읽기 실패는 줄 없음으로 본다."""
        try:
            links = list(self.head_links(delivery_id) or [])
        except Exception:  # 위임 줄은 덧붙임이다. 실패해도 메시지 자체는 그대로 낸다
            return []
        out: list[dict[str, Any]] = []
        for link in links:
            topic = self.store.one("SELECT flight_no, title FROM topics WHERE id = ?", (link.topic_id,))
            if topic is None:
                continue
            entry = {
                "id": link.id, "role": link.role, "profile": link.profile, "project_id": link.project_id,
                "topic_id": link.topic_id, "flight_code": topic_flight_code(topic), "title": topic["title"],
            }
            if link.role == "report" and topic_id:
                screen = self._payment_screen(topic_id, link.id)
                if screen:
                    entry["screen_attachment_id"] = screen
            out.append(entry)
        return out

    def _setting_changes(self, delivery_id: str) -> list[dict[str, Any]]:
        try:
            return self.setting_changes(delivery_id)
        except Exception:  # 설정 줄은 덧붙임이다. 실패해도 메시지 자체는 그대로 낸다
            return []

    def sms_cards_of(self, delivery_id: str) -> list[dict[str, Any]]:
        """이 전달의 답에 붙은 문자 카드(계약 5절 `SmsCard`)."""
        try:
            return self.sms_cards(delivery_id) if self.sms_cards is not None else []
        except Exception:  # 카드는 덧붙임이다. 실패해도 메시지 자체는 그대로 낸다
            return []

    def _sms_waiting(self, topic_id: str) -> bool:
        try:
            return self.sms_waits is not None and topic_id in self.sms_waits()
        except Exception:  # 표시는 덧붙임이다. 실패해도 주제 자체는 그대로 낸다
            return False

    def _setting_marks(self, topic_id: str) -> set[str]:
        if self.setting_marks is None:
            return set()
        try:
            return self.setting_marks([topic_id]).get(topic_id, set())
        except Exception:  # 표시는 덧붙임이다. 실패해도 주제 자체는 그대로 낸다
            return set()

    def _payment_screen(self, topic_id: str, delegation_id: str) -> str | None:
        """그 위임에서 카드 입력을 허용한 뒤 찍은 결제 후 화면(보관 기간 안의 첨부)."""
        attachment_id = self.store.scalar("SELECT attachment_id FROM payment_screens WHERE delegation_id = ?",
                                          (delegation_id,))
        if attachment_id and attachments_mod.find_live(self.store, topic_id, attachment_id) is not None:
            return attachment_id
        return None

    def _message_attachments(self, topic_id: str, ids: list[str]) -> list[dict[str, Any]]:
        """같은 주제에 남은 메타데이터만 한 번에 읽고 전송 순서로 돌려준다."""
        if not ids:
            return []
        placeholders = ",".join("?" for _ in ids)
        rows = self.store.all(
            f"SELECT id, name, mime, size, kind FROM attachments WHERE topic_id = ? AND id IN ({placeholders})",
            (topic_id, *ids),
        )
        by_id = {r["id"]: dict(r) for r in rows}
        return [by_id[aid] for aid in ids if aid in by_id]

    def activity(self, row: sqlite3.Row) -> dict[str, Any]:
        from .activity_display import display_fields
        name, label, context = display_fields(row["kind"], row["name"])
        return {
            "id": row["id"], "kind": row["kind"], "name": name, "label": label, "context": context,
            "state": row["state"], "started_at": row["started_at"], "ended_at": row["ended_at"],
        }

    def activities(self, message_id: str) -> list[dict[str, Any]]:
        """직원 답의 활동(시작 순). 저장은 `message_activities` 표다."""
        return [self.activity(r) for r in self.store.all("SELECT * FROM message_activities WHERE message_id = ? ORDER BY ord", (message_id,))]

    def message_by_id(self, message_id: str) -> dict[str, Any]:
        return self.message(self.store.one("SELECT * FROM messages WHERE id = ?", (message_id,)))

    def delivery(self, row: sqlite3.Row) -> dict[str, Any]:
        error = None
        if row["error_code"]:
            error = {"code": row["error_code"], "message": row["error_message"] or ""}
        return {
            "id": row["id"],
            "message_id": row["message_id"],
            "recipient_profile": row["recipient_profile"],
            "topic_session_id": row["topic_session"],
            "state": row["state"],
            "reply_message_id": row["reply_message_id"],
            "error": error,
        }

    def delivery_by_id(self, delivery_id: str) -> dict[str, Any]:
        return self.delivery(self.store.one("SELECT * FROM deliveries WHERE id = ?", (delivery_id,)))

    # -- 대기(허락·질문) ------------------------------------------------------------------------------------
    def pending(self, row: sqlite3.Row) -> dict[str, Any]:
        topic = self.store.one("SELECT flight_no FROM topics WHERE id = ?", (row["topic_id"],))
        payload = json.loads(row["payload"])
        base = {
            "id": row["id"],
            "kind": row["kind"],
            "state": row["state"],
            "project_id": row["project_id"],
            "topic_id": row["topic_id"],
            "flight_code": topic_flight_code(topic) if topic else "",
            "profile": row["profile"],
            "delivery_id": row["delivery_id"],
        }
        if row["kind"] == "approval":
            base.update({
                "tool_name": payload.get("tool_name"),
                "command": payload.get("command", ""),
                "description": payload.get("description", ""),
                "pattern_key": payload.get("pattern_key"),
                "choices": approval_choices(payload),
            })
        else:
            base["questions"] = payload.get("questions", [])
        base["created_at"] = row["created_at"]
        grant = agent_grants.offer(self.store, payload, row["topic_id"]) if row["kind"] == "approval" else None
        if grant is not None:
            base["agent_grant"] = grant._asdict()
        origin = self.pending_origin(row["delivery_id"])
        if origin is not None:
            base["origin"] = origin
        return base

    def pending_origin(self, delivery_id: str | None) -> dict[str, Any] | None:
        """넘긴 글의 전달이나 거기서 자동으로 이어진 전달에서 생긴 대기의 원래 대화(계약 5절 `Pending.origin`).
        넘긴 글이 없거나 원래 주제가 지워졌거나 보관됐으면 None."""
        if not delivery_id:
            return None
        msg = self.store.one(
            "SELECT m.head_route, d.topic_session, d.created_at, d.follow_up_of FROM deliveries d "
            "JOIN messages m ON m.id = d.message_id WHERE d.id = ?", (delivery_id,)
        )
        if msg is not None and msg["follow_up_of"]:
            # 앞 전달(`follow_up_of`)은 바로 앞에 실행된 것일 뿐 작업을 시작한 글이 아니다. 거기까지의 가장 최근 넘긴 글을 찾는다.
            # 그 뒤의 글은 Hermes에서 차례를 기다리는 중이라 이 작업을 시작했을 수 없다.
            # 기준이 이 전달의 시각이라 나중에 읽어도 값이 같다.
            oldest = format_ts(parse_ts(msg["created_at"]) - timedelta(hours=FOLLOW_UP_WATCH_HOURS))
            msg = self.store.one(
                "SELECT m.head_route FROM deliveries d JOIN messages m ON m.id = d.message_id WHERE d.topic_session = ? "
                "AND d.seq <= (SELECT seq FROM deliveries WHERE id = ?) AND d.created_at >= ? AND d.follow_up_of IS NULL AND m.head_route IS NOT NULL ORDER BY d.seq DESC LIMIT 1",
                (msg["topic_session"], msg["follow_up_of"], oldest),
            )
        if msg is None or not msg["head_route"]:
            return None
        route = json.loads(msg["head_route"])
        origin_topic = self.store.one("SELECT project_id FROM topics WHERE id = ? AND archived = 0", (route.get("origin_topic_id"),))
        if origin_topic is None:
            return None
        return {
            "topic_id": route["origin_topic_id"],
            "project_id": origin_topic["project_id"],
            "message_id": route.get("origin_message_id"),
        }

    def pending_by_id(self, pending_id: str) -> dict[str, Any]:
        return self.pending(self.store.one("SELECT * FROM pending WHERE id = ?", (pending_id,)))

    def card_topics(self, project_id: str | None = None, topic_id: str | None = None) -> list[dict[str, str]]:
        """고객·고르기 카드 대기 주제에 개발 결정 대기와 설정·문자 확인 카드가 있는 헤드 주제를 합친다(보관 제외, 주제당 한 번, created_at·topic_id
        오름차순, 자르기 전)."""
        found = status.pending_card_topics(self.store, project_id, topic_id)
        waiting = choice_cards.waiting_topics(self.store)
        for read in (self.dev_waits, self.setting_waits, self.sms_waits):
            if read is None:
                continue
            try:
                waiting.update(read())
            except Exception as exc:  # 한쪽 읽기 실패가 기존 대기 목록을 막지 않는다
                log.warning("카드 대기 읽기 실패: %s", type(exc).__name__)
        for waiting_id in waiting - {c["topic_id"] for c in found}:
            row = self.store.one("SELECT id, project_id, created_at FROM topics WHERE id = ? AND archived = 0", (waiting_id,))
            if row is None or (project_id and row["project_id"] != project_id) or (topic_id and row["id"] != topic_id):
                continue
            found.append({"project_id": row["project_id"], "topic_id": row["id"], "created_at": row["created_at"]})
        return sorted(found, key=lambda c: (c["created_at"], c["topic_id"]))

    # -- 주제 -----------------------------------------------------------------------------------------------
    def topic(self, row: sqlite3.Row, project: sqlite3.Row | None = None, state: str | None = None,
              waiting: list[dict[str, Any]] | None = None, groups: dict[str, str | None] | None = None) -> dict[str, Any]:
        """`state`·`waiting`·`groups`는 여러 주제를 그리는 쪽이 한 번에 읽어 둔 값이다. 없으면 이 주제 것만 읽는다."""
        project = project or self.store.one("SELECT * FROM projects WHERE id = ?", (row["project_id"],))
        if state is None:
            state = status.topic_status(self.store, row["project_id"], row["id"])
        if waiting is None:
            waiting = self.waiting_on([row["id"]]).get(row["id"], [])
        agents = [
            r["profile"]
            for r in self.store.all("SELECT profile FROM topic_sessions WHERE topic_id = ? ORDER BY seq", (row["id"],))
        ]
        pending_count = int(
            self.store.scalar("SELECT COUNT(*) FROM pending WHERE topic_id = ? AND state = 'pending'", (row["id"],), 0)
        )
        view = {
            "id": row["id"],
            "project_id": row["project_id"],
            "title": row["title"],
            "flight_no": row["flight_no"],
            "flight_code": topic_flight_code(row),
            "status": state,
            "archived": bool(row["archived"]),
            "agents": agents,
            "default_recipient": routing.default_recipient(
                self.store, row["id"], row["project_id"], project["lead_profile"] if project else None
            ),
            "pending_count": pending_count,
            "created_at": row["created_at"],
            "updated_at": row["updated_at"],
            "last_message_at": row["last_message_at"],
            "origin": json.loads(row["origin"]) if row["origin"] else None,
            **self._dev_link(row["id"]),
        }
        if row["pin_order"] is not None:
            view["pin_order"] = row["pin_order"]
        if groups is None:
            groups = topic_groups.memberships(self.store, [row["id"]])
        if row["id"] in groups:  # 묶는 주제에만 키가 있다(계약 5절)
            view["group_id"] = groups[row["id"]]
        if row["secret"]:  # 시크릿 대화에만 키가 있다(계약 5절)
            view["secret"] = True
        if waiting:  # 기다리는 직원이 있을 때만 키가 있다(계약 5절)
            view["waiting_on"] = waiting
        marks = self._setting_marks(row["id"])  # 표시가 있을 때만 키가 있다(계약 5절)
        if "waiting" in marks or self._sms_waiting(row["id"]) or choice_cards.waiting(self.store, row["id"]):
            view["setting_waiting"] = True
        if "app" in marks:
            view["app_request"] = True
        return view

    def waiting_on(self, topic_ids: list[str]) -> dict[str, list[dict[str, Any]]]:
        """주제별로 헤드가 기다리는 직원. 기다리지 않는 주제는 키가 없다. 읽기 실패는 기다림 없음으로 본다."""
        if self.head_waiting is None:
            return {}
        try:
            return self.head_waiting(topic_ids)
        except Exception:  # 기다림은 덧붙임이다. 실패해도 주제 자체는 그대로 낸다
            return {}

    def _dev_link(self, head_topic_id: str) -> dict[str, Any]:
        """이 헤드 주제와 짝인 개발 작업이 채우는 키(계약 5절): 늘 있는 `dev_link`와, 있을 때만 있는 `offers`·`offer_messages`·
        `sign_request`. 짝이 없거나 팀장 대화 주제가 지워졌으면 `dev_link`는 null이고 나머지는 없다. 읽기 실패도 짝 없음으로 본다."""
        if self.dev_links is None:
            return {"dev_link": None}
        try:
            link = self.dev_links(head_topic_id)
            if link is None:
                return {"dev_link": None}
            lead_topic = self.store.one("SELECT flight_no FROM topics WHERE id = ?", (link["topic_id"],))
            if lead_topic is None:
                return {"dev_link": None}
            shown = {
                "job_id": link["job_id"], "topic_id": link["topic_id"], "flight": topic_flight_code(lead_topic), "title": link["title"],
                "lead": link["lead"], "attention": link["attention"], "stage": link["stage"], "status": link["status"], "hold": link["hold"],
            }
            return {"dev_link": shown, **{key: link[key] for key in ("offers", "offer_messages", "sign_request") if key in link}}
        except Exception:  # 짝은 덧붙임이다. 실패해도 주제 자체는 그대로 낸다
            return {"dev_link": None}

    def topic_by_id(self, topic_id: str) -> dict[str, Any]:
        return self.topic(self.store.one("SELECT * FROM topics WHERE id = ?", (topic_id,)))

    # -- 프로젝트·멤버 ----------------------------------------------------------------------------------------
    def member(self, row: sqlite3.Row, reply_count: int) -> dict[str, Any]:
        return {
            "profile": row["profile"],
            "display_name": row["display_name"],
            "role": row["role"],
            "status": status.agent_status(self.store, row["project_id"], row["profile"]),
            "joined_at": row["joined_at"],
            "reply_count": reply_count,
        }

    def _reply_counts(self, project_id: str) -> dict[str, int]:
        """직원별로 이 프로젝트에서 끝낸 답의 수(계약 5절 `Member.reply_count`). 끼워 넣은 전달은 답이 같으므로 한 번만 센다."""
        return {r["recipient_profile"]: int(r["replies"]) for r in self.store.all(
            "SELECT recipient_profile, COUNT(DISTINCT reply_message_id) AS replies FROM deliveries "
            "WHERE project_id = ? AND state = 'done' GROUP BY recipient_profile", (project_id,))}

    def project(self, row: sqlite3.Row) -> dict[str, Any]:
        members = self.store.all("SELECT * FROM project_members WHERE project_id = ? ORDER BY rowid", (row["id"],))
        replies = self._reply_counts(row["id"])
        states = status.topic_status_map(self.store, row["id"])
        live = [
            states[t["id"]]
            for t in self.store.all("SELECT id FROM topics WHERE project_id = ? AND archived = 0", (row["id"],))
        ]
        return {
            "id": row["id"],
            "name": row["name"],
            "description": row["description"],
            "workspace_path": row["workspace_path"] or "",
            "kind": row["kind"],
            "lead_profile": row["lead_profile"],
            "customer_channel": (
                {**json.loads(row["customer_channel"]), "connected_at": row["customer_connected_at"]} if row["customer_channel"] else None
            ),
            "status": status.project_status(live),
            "topic_count": len(live),
            "members": [self.member(m, replies.get(m["profile"], 0)) for m in members],
            "created_at": row["created_at"],
            "updated_at": row["updated_at"],
        }

    def project_by_id(self, project_id: str) -> dict[str, Any]:
        return self.project(self.store.one("SELECT * FROM projects WHERE id = ?", (project_id,)))
