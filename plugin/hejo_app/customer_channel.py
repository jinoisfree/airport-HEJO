"""계약 6절 '고객 채널'(10단계): 연결된 프로필의 Hermes 고객 세션을 HEJO 주제로 비추고(발견), 고객 채널이 턴 밖에서 붙인 카드·글을
주제의 직원 메시지로 가져온다(가져오기).

- Hermes `state.db`는 `CustomerSessionReader`(읽기 전용, runner.py) 뒤에서만 읽는다. 읽기는 `asyncio.to_thread`로 하고, 플러그인 DB를 쓰는
  구간(주제 만들기·메시지 넣기·이벤트 방출)은 **이벤트 루프 스레드에서 `await` 없이** 이어서 한다(엔진과 같은 규칙. 요청 처리와 엇갈리지 않는다).
- 주기: 시작 때 한 번 + `CUSTOMER_POLL_SECONDS`마다. 한 주기가 실패해도(읽기 실패·예기치 못한 오류) 다음 주기를 막지 않는다.
- 로그에는 고객 이름·제목·글·카드 본문을 쓰지 않는다: 세션 id 앞 8자, 행 id, 개수, 사유 코드만.
- HEJO는 고객 세션 때문에 새 Hermes 세션을 열지 않는다. (주제, 직원) 세션 행을 뿌리 id로 미리 묶어 두고, 사장의 답은 기존 전송 흐름이 그 세션을
  `session.resume {session_id: <뿌리 id>, profile}`로 이어 쓴다(계약 1.9절).
"""

from __future__ import annotations

import asyncio
import json
import logging
import os
import sqlite3
from dataclasses import dataclass
from datetime import datetime, timezone
from typing import Any, Iterator, NamedTuple

from . import status
from .announce import Announcer
from .clock import Clock, format_ts, parse_ts
from .constants import (
    CUSTOMER_CARD_UNREADABLE_TEXT,
    CUSTOMER_DELIVERY_KEY,
    CUSTOMER_POLL_SECONDS,
    CUSTOMER_TITLE_ID_CHARS,
    CUSTOMER_TOOL_NAMES,
    TOPIC_TITLE_MAX_CHARS,
)
from .events import EventBus
from .ids import new_id
from .runner import CustomerRow, CustomerSession, CustomerSessionReader, CustomerSessionsUnavailable
from .store import Store
from .views import Views

log = logging.getLogger("hejo_app")


def short_id(session_id: str) -> str:
    """로그에 쓰는 세션 id 앞 8자."""
    return session_id[:8]


def topic_title(session: CustomerSession) -> str:
    """주제 제목(계약 6절): Hermes 세션 제목의 앞뒤 공백을 정리한 값(120자 제한). 없거나 비면 `고객 <source> <접미>`."""
    title = (session.title or "").strip()
    if title:
        return title[:TOPIC_TITLE_MAX_CHARS].strip() or _fallback_title(session)
    return _fallback_title(session)


def _fallback_title(session: CustomerSession) -> str:
    prefix = f"{session.source}_"
    rest = session.id[len(prefix):] if session.id.startswith(prefix) else session.id
    return f"고객 {session.source} {rest[:CUSTOMER_TITLE_ID_CHARS]}"


def parse_board(arguments: Any) -> tuple[dict[str, Any] | None, str | None]:
    """고객 카드 도구 호출의 `arguments`(JSON 문자열, 이미 풀린 사전도 받는다)를 보드 `{cards, next, markdown}`로 읽는다.

    `(보드, None)` 또는 `(None, 사유 코드)`. 사유: `invalid_json`·`not_an_object`·`invalid_cards`·`invalid_next`·`invalid_markdown`.
    `next`가 없으면 `[]`, `markdown`이 없으면 `""`. 보드 안의 카드는 고치지 않고 그대로 둔다."""
    if isinstance(arguments, str):
        try:
            obj = json.loads(arguments)
        except (ValueError, RecursionError):
            return None, "invalid_json"
    elif isinstance(arguments, dict):
        obj = arguments
    else:
        return None, "invalid_json"
    if not isinstance(obj, dict):
        return None, "not_an_object"
    cards = obj.get("cards")
    if not isinstance(cards, list) or not cards:
        return None, "invalid_cards"
    nxt = obj["next"] if "next" in obj else []
    if not isinstance(nxt, list) or not all(isinstance(v, str) for v in nxt):
        return None, "invalid_next"
    markdown = obj["markdown"] if "markdown" in obj else ""
    if not isinstance(markdown, str):
        return None, "invalid_markdown"
    return {"cards": cards, "next": list(nxt), "markdown": markdown}, None


def disconnect_cards(store: Store, project_id: str, profile: str, sources: set[str]) -> None:
    """연결을 바꾸는 거래 안에서 해제한 출처의 수입 카드만 비활성화한다."""
    if not sources:
        return
    store.run(
        "UPDATE messages SET customer_card_disconnected=1 "
        "WHERE author_profile=? AND hermes_message_uid IS NOT NULL AND card IS NOT NULL "
        "AND customer_card_disconnected=0 AND topic_id IN ("
        "SELECT id FROM topics WHERE project_id=? AND json_extract(origin,'$.kind')='customer' "
        "AND json_extract(origin,'$.source') IN (SELECT value FROM json_each(?)))",
        (profile, project_id, json.dumps(sorted(sources))),
    )


def valid_button(
    store: Store, topic_id: str, card_id: str, text: str, recipients: list[str], *, before_submit: bool = False,
) -> bool:
    """접수와 실행 직전에 고객 카드의 원본·담당·세션을 대조한다.

    실행 단계에는 접수한 사용자 글이 이미 있으므로 마지막 수입 행을 기준으로 한다.
    """
    imported = " AND m.hermes_message_uid IS NOT NULL" if before_submit else ""
    row = store.one(
        "SELECT m.id, m.author_profile, m.hermes_message_uid, m.card, m.created_at, m.customer_card_disconnected, p.customer_channel, "
        "p.customer_connected_at, t.origin, t.origin_session_id, s.hermes_session_id, member.profile AS member_profile "
        "FROM messages m JOIN topics t ON t.id=m.topic_id JOIN projects p ON p.id=t.project_id "
        "LEFT JOIN project_members member ON member.project_id=t.project_id AND member.profile=m.author_profile "
        "LEFT JOIN topic_sessions s ON s.topic_id=t.id AND s.profile=m.author_profile "
        "WHERE m.topic_id=? AND t.archived=0" + imported + " ORDER BY m.seq DESC LIMIT 1",
        (topic_id,),
    )
    if (not row or row["id"] != card_id or not row["hermes_message_uid"] or not row["member_profile"]
            or recipients != [row["author_profile"]]
            or not row["origin_session_id"] or row["origin_session_id"] != row["hermes_session_id"]):
        return False
    if (row["customer_card_disconnected"] or not row["customer_connected_at"]
            or row["created_at"] < row["customer_connected_at"]):
        return False

    board, _ = parse_board(row["card"])
    if board is None or text not in board["next"]:
        return False
    refs, _ = status._inquiry_card(row["card"])
    try:
        channel = json.loads(row["customer_channel"] or "null")
        origin = json.loads(row["origin"] or "null")
    except (ValueError, RecursionError):
        return False
    sources = channel.get("sources") if isinstance(channel, dict) else None
    return (len(refs) <= 1 and isinstance(sources, list) and channel.get("profile") == row["author_profile"]
            and isinstance(origin, dict) and origin.get("kind") == "customer" and origin.get("source") in sources)


def row_to_message(row: CustomerRow) -> tuple[str, dict[str, Any] | None, str | None] | None:
    """가져올 행 하나를 `(text, card, 읽기 실패 사유)`로 바꾼다. 가져올 수 없는 행(본문 없음)이면 `None`."""
    for call in row.tool_calls:
        function = call.get("function") if isinstance(call, dict) else None
        if isinstance(function, dict) and function.get("name") in CUSTOMER_TOOL_NAMES:
            board, reason = parse_board(function.get("arguments"))
            if board is None:
                return CUSTOMER_CARD_UNREADABLE_TEXT, None, reason
            return board["markdown"], board, None
    if isinstance(row.content, str) and row.content.strip():
        return row.content, None, None
    return None


def is_customer_row(row: CustomerRow) -> bool:
    """고객 채널이 턴 밖에서 붙인 행(계약 6절): `role`이 `assistant`이고 `display_metadata.customer_delivery_id`가 있다."""
    return row.role == "assistant" and isinstance(row.display_metadata, dict) and bool(row.display_metadata.get(CUSTOMER_DELIVERY_KEY))


def is_new_customer_row(row: CustomerRow, connected_epoch: float) -> bool:
    """발견·가져오기가 보는 행(10단계 보완 1): 고객 행이면서 `timestamp ≥ connected_at`(epoch 초 비교. `connected_at`은 초 단위로 내리므로
    같은 초의 행은 들어온다). 시각이 없거나 숫자가 아닌 행은 연결 뒤의 행으로 보지 않는다."""
    if not is_customer_row(row):
        return False
    try:
        return float(row.timestamp) >= connected_epoch
    except (TypeError, ValueError):
        return False


def mark_deleted_messages(store: Store, topic_id: str, origin_session_id: str) -> None:
    """삭제 트랜잭션에서 실제로 가져온 행만 표시한다. 채널이 해제돼도 작성자는 메시지에 남아 있다."""
    store.run(
        "INSERT INTO customer_deleted_messages(profile, origin_session_id, hermes_message_uid, deleted_at) "
        "SELECT author_profile, ?, hermes_message_uid, ? FROM messages "
        "WHERE topic_id = ? AND hermes_message_uid IS NOT NULL "
        "ON CONFLICT(profile, origin_session_id, hermes_message_uid) DO NOTHING",
        (origin_session_id, store.now_ts(), topic_id),
    )


class Channel(NamedTuple):
    profile: str
    sources: tuple[str, ...]
    workspace_path: str | None
    connected_at: str
    connected_epoch: float


def _epoch_ts(value: float, fallback: str) -> str:
    try:
        return format_ts(datetime.fromtimestamp(float(value), timezone.utc)) if value else fallback
    except (OverflowError, OSError, ValueError, TypeError):
        return fallback


@dataclass
class CycleStats:
    topics: int = 0       # 이번 주기에 새로 만든 고객 주제
    messages: int = 0     # 이번 주기에 가져온 메시지
    revived: int = 0      # 되살린 보관 주제
    skipped: int = 0      # 읽기 실패 등으로 건너뛴 프로젝트·주제


class CustomerChannelSync:
    def __init__(
        self, store: Store, bus: EventBus, views: Views, announcer: Announcer, reader: CustomerSessionReader | None, clock: Clock,
        *, poll_seconds: float = CUSTOMER_POLL_SECONDS,
    ):
        self.store, self.bus, self.views, self.announcer, self.reader, self.clock = store, bus, views, announcer, reader, clock
        self.poll_seconds = poll_seconds
        self._task: asyncio.Task | None = None
        self._wake: asyncio.Event | None = None
        self._cycle_lock: asyncio.Lock | None = None
        self._reading_project: str | None = None
        self._discard_read = False
        self._unavailable: dict[str, str] = {}  # 읽기 실패 사유가 그대로면 5초마다 같은 경고를 되풀이하지 않는다

    def invalidate_read(self, project_id: str) -> None:
        # 같은 초에 같은 설정으로 재연결해도 해제 전에 시작한 읽기는 버린다.
        if self._reading_project == project_id:
            self._discard_read = True

    def _warn_unavailable(self, key: str, what: str, reason: str) -> None:
        if self._unavailable.get(key) != reason:
            self._unavailable[key] = reason
            log.warning("%s 읽기 건너뜀: %s", what, reason)  # 사유가 바뀔 때만 경고(그대로면 다음 주기에 조용히 다시 시도)

    # -- 주기 실행 ----------------------------------------------------------------------------------------------
    @property
    def running(self) -> bool:
        return self._task is not None and not self._task.done()

    def start(self) -> None:
        """이벤트 루프 안에서 부른다. 시작하자마자 한 번 돌고 그 뒤 `poll_seconds`마다 돈다. 읽기 구현이 없으면 아무것도 하지 않는다."""
        if self.reader is None or self.running:
            return
        self._wake = asyncio.Event()
        self._task = asyncio.get_running_loop().create_task(self._loop())

    def kick(self) -> None:
        """연결 직후 등 다음 주기를 기다리지 않고 바로 한 번 더 돌게 한다(주기 작업이 돌고 있을 때만 의미가 있다)."""
        if self._wake is not None and self.running:
            self._wake.set()

    async def stop(self) -> None:
        task, self._task = self._task, None
        if task is None:
            return
        task.cancel()
        await asyncio.gather(task, return_exceptions=True)

    async def _loop(self) -> None:
        assert self._wake is not None
        while True:
            try:
                await self.run_once()
            except asyncio.CancelledError:
                raise
            except Exception as exc:  # noqa: BLE001 - 한 주기의 실패가 다음 주기를 막지 않는다
                log.warning("고객 채널 주기 실패: %s", type(exc).__name__)
            try:
                await asyncio.wait_for(self._wake.wait(), timeout=self.poll_seconds)
            except asyncio.TimeoutError:
                pass
            self._wake.clear()

    # -- 한 주기 ------------------------------------------------------------------------------------------------
    async def run_once(self) -> CycleStats:
        """연결된 프로젝트마다 발견 → 가져오기, 그 뒤 달라진 고객 카드 대기 알리기. 프로젝트(와 주제)마다 실패를 가둔다."""
        stats = CycleStats()
        if self.reader is None:
            return stats
        if self._cycle_lock is None:
            self._cycle_lock = asyncio.Lock()
        async with self._cycle_lock:
            self._announce_waits(returning=False)  # 새 카드가 들어온 뒤에 보면 풀렸다가 다시 기다리는 것이 그대로로 보인다
            for row in self.store.all("SELECT id FROM projects WHERE customer_channel IS NOT NULL ORDER BY seq"):
                try:
                    self._reading_project = row["id"]
                    await self._sync_project(row["id"], stats)
                    self._unavailable.pop(row["id"], None)
                except CustomerSessionsUnavailable as exc:
                    stats.skipped += 1
                    self._warn_unavailable(row["id"], f"고객 채널(프로젝트 {row['id']})", exc.reason)
                except Exception as exc:  # noqa: BLE001
                    stats.skipped += 1
                    log.warning("고객 채널 동기화 실패(프로젝트 %s): %s", row["id"], type(exc).__name__)
                finally:
                    self._reading_project = None
                    self._discard_read = False
            self._announce_waits()
        return stats

    def _announce_waits(self, *, returning: bool = True) -> None:
        """마지막으로 알린 상태와 견줘 고객 카드 대기가 되거나 풀린 주제를 알린다(계약 11.4절 10항 (f)). 시간만 지나도 바뀌므로 읽기에 실패한
        주기에도, 연결이 풀린 프로젝트의 주제도 본다. 알린 상태는 DB에 있으므로 플러그인이 꺼진 사이의 변화도 알린다.
        `returning`이 거짓이면 풀린 것만 알린다."""
        waits = {w.topic_id: w for w in status.card_waits(self.store)}
        for row in self.store.all("SELECT id, project_id, announced FROM topics WHERE origin_session_id IS NOT NULL"):
            topic_id, project_id, wait = row["id"], row["project_id"], waits.get(row["id"])
            told = json.loads(row["announced"])["status"] if row["announced"] else None
            if (told == "HOLDING") == (wait is not None) or (wait is not None and not returning):
                continue
            if wait is not None:
                for author in wait.author_profiles:
                    self.announcer.agent(project_id, author, topic_id)
            elif status.topic_status(self.store, project_id, topic_id) == "BOARDING":
                continue  # 사장의 글로 풀렸다. 엔진이 그 글의 message.created 뒤에 알린다
            else:
                self.announcer.recorded_holding(project_id, topic_id)
            self.announcer.topic(topic_id, takeoff_allowed=False)
        if returning and waits:
            # 다른 문의 때문에 주제가 계속 HOLDING이어도 각 작성자의 유예와 대기 기간은 따로 끝난다.
            waiting = {(wait.project_id, author): wait.topic_id for wait in waits.values() if not wait.archived
                       for author in wait.author_profiles}
            projects = {project for project, _ in waiting}
            holding = {(r["project_id"], r["profile"]): r["approval"] for r in self.store.all(
                "SELECT a.project_id, a.profile, EXISTS (SELECT 1 FROM pending p WHERE p.project_id = a.project_id "
                "AND p.profile = a.profile AND p.kind = 'approval' AND p.state = 'pending') AS approval "
                "FROM agent_status a WHERE a.status = 'HOLDING'")}
            for (project, author), topic in waiting.items():
                if (project, author) not in holding:
                    self.announcer.agent(project, author, topic)
            for (project, author), approval in holding.items():
                if project in projects and (project, author) not in waiting and not approval:
                    self.announcer.agent(project, author, None)

    def _channel(self, project_id: str) -> Channel | None:
        row = self.store.one("SELECT customer_channel, customer_connected_at, workspace_path FROM projects WHERE id = ?", (project_id,))
        if row is None or not row["customer_channel"] or not row["customer_connected_at"]:
            return None  # 연결이 없다(연결 시각이 없는 연결은 있을 수 없다: 시작 때 이행이 채운다)
        channel = json.loads(row["customer_channel"])
        return Channel(channel["profile"], tuple(channel["sources"]), row["workspace_path"], row["customer_connected_at"],
                       parse_ts(row["customer_connected_at"]).timestamp())

    def _still(self, project_id: str, channel: Channel) -> bool:
        """연결 시각이 유지돼도 출처나 작업 폴더가 달라지면 이전 조건으로 읽은 결과를 쓰지 않는다."""
        return not self._discard_read and self._channel(project_id) == channel

    async def _sync_project(self, project_id: str, stats: CycleStats) -> None:
        channel = self._channel(project_id)
        if channel is None:
            return
        sessions = await asyncio.to_thread(self.reader.list_root_sessions, channel.profile, channel.sources)  # type: ignore[union-attr]
        if not self._still(project_id, channel):
            return
        candidates = self._candidates(project_id, channel, sessions)
        histories = await self._read_candidates(project_id, channel, candidates, stats)
        if histories is None:
            return
        self._discover(project_id, channel, candidates, histories, stats)
        for topic in self._bound_topics(project_id, channel.profile):
            if not self._still(project_id, channel):
                return
            origin = topic["origin_session_id"]
            try:
                rows = histories.get(origin)  # 이번 주기에 발견하려고 이미 읽은 기록은 다시 읽지 않는다
                if rows is None:
                    rows = await asyncio.to_thread(self.reader.read_history, channel.profile, origin)  # type: ignore[union-attr]
                    if not self._still(project_id, channel):
                        return
                self._import(topic["id"], channel, origin, rows, stats)
                self._unavailable.pop(origin, None)
            except CustomerSessionsUnavailable as exc:
                stats.skipped += 1
                self._warn_unavailable(origin, f"고객 기록(세션 {short_id(origin)})", exc.reason)
            except Exception as exc:  # noqa: BLE001 - 한 주제의 실패가 다른 주제를 막지 않는다
                stats.skipped += 1
                log.warning("고객 기록 가져오기 실패(세션 %s): %s", short_id(origin), type(exc).__name__)

    # -- 발견 ---------------------------------------------------------------------------------------------------
    def _candidates(self, project_id: str, channel: Channel, sessions: list[CustomerSession]) -> list[CustomerSession]:
        """새 주제가 필요하거나 이 프로젝트의 기존 주제에 새 담당을 묶어야 하는 뿌리 세션."""
        if channel.workspace_path is None:
            return []
        workspace = os.path.realpath(channel.workspace_path)
        excluded = {r["origin_session_id"] for r in self.store.all(
            "SELECT t.origin_session_id FROM topics t WHERE t.origin_session_id IS NOT NULL AND "
            "(t.project_id <> ? OR EXISTS (SELECT 1 FROM topic_sessions s "
            "WHERE s.topic_id = t.id AND s.profile = ? AND s.hermes_session_id = t.origin_session_id))",
            (project_id, channel.profile),
        )}
        found: list[CustomerSession] = []
        for session in sessions:
            if session.source not in channel.sources or session.id in excluded:
                continue
            if not session.cwd or not os.path.isabs(session.cwd) or os.path.realpath(session.cwd) != workspace:
                continue
            found.append(session)
        return found

    async def _read_candidates(self, project_id: str, channel: Channel, candidates: list[CustomerSession],
                               stats: CycleStats) -> dict[str, list[CustomerRow]] | None:
        """한 세션을 읽을 때마다 연결을 대조한다. 연결이 바뀌면 그 프로필의 다음 기록을 열지 않는다."""
        histories: dict[str, list[CustomerRow]] = {}
        for session in candidates:
            try:
                histories[session.id] = await asyncio.to_thread(self.reader.read_history, channel.profile, session.id)  # type: ignore[union-attr]
                self._unavailable.pop(session.id, None)
            except CustomerSessionsUnavailable as exc:
                stats.skipped += 1
                self._warn_unavailable(session.id, f"고객 기록(세션 {short_id(session.id)})", exc.reason)
            except Exception as exc:  # noqa: BLE001
                stats.skipped += 1
                log.warning("고객 기록 읽기 실패(세션 %s): %s", short_id(session.id), type(exc).__name__)
            if not self._still(project_id, channel):
                return None
        return histories

    def _eligible_rows(self, channel: Channel, root_id: str, rows: list[CustomerRow]) -> Iterator[tuple[str, CustomerRow]]:
        """원본 읽기가 끝난 뒤 발견과 가져오기 각각에서 최신 삭제 표시를 확인한다."""
        deleted = {r["hermes_message_uid"] for r in self.store.all(
            "SELECT hermes_message_uid FROM customer_deleted_messages WHERE profile = ? AND origin_session_id = ?",
            (channel.profile, root_id),
        )}
        for row in rows:
            if is_new_customer_row(row, channel.connected_epoch):
                uid = row.message_uid or f"id:{row.id}"
                if uid not in deleted:
                    yield uid, row

    def _discover(self, project_id: str, channel: Channel, candidates: list[CustomerSession],
                  histories: dict[str, list[CustomerRow]], stats: CycleStats) -> None:
        for session in candidates:
            rows = histories.get(session.id)
            if rows is None:
                continue
            try:
                topic_id = self._bind_topic(project_id, channel, session, rows)
            except sqlite3.IntegrityError:
                continue  # 같은 세션의 주제가 그 사이 생겼다(UNIQUE)
            if topic_id is None:
                continue
            self.announcer.topic(topic_id)
            stats.topics += 1
            log.info("새 고객 주제(프로젝트 %s, 세션 %s, 출처 %s)", project_id, short_id(session.id), session.source)

    def _bind_topic(self, project_id: str, channel: Channel, session: CustomerSession, rows: list[CustomerRow]) -> str | None:
        """같은 고객의 기존 주제는 그대로 이어 쓰고, 새로 만든 주제만 생성 알림 대상으로 돌려준다."""
        now = self.store.now_ts()
        with self.store.txn():
            if not any(self._eligible_rows(channel, session.id, rows)):
                return None
            existing = self.store.one(
                "SELECT t.id, s.id AS binding FROM topics t LEFT JOIN topic_sessions s ON s.topic_id = t.id AND s.profile = ? "
                "WHERE t.project_id = ? AND t.origin_session_id = ?", (channel.profile, project_id, session.id),
            )
            if existing is not None:
                topic_id = existing["id"]
                if existing["binding"]:
                    # 전에 지목한 직원이면 전달 기록이 달린 행을 유지한다. 전달 중에는 세션을 바꾸지 않는다.
                    self.store.run(
                        "UPDATE topic_sessions SET hermes_session_id = ?, cwd = ?, context_used = NULL, context_limit = NULL, "
                        "context_percent = NULL, context_updated_at = NULL WHERE id = ? AND NOT EXISTS "
                        "(SELECT 1 FROM deliveries WHERE topic_session = topic_sessions.id AND state IN ('queued','running'))",
                        (session.id, channel.workspace_path, existing["binding"]),
                    )
                    return None
            else:
                topic_id = new_id("topic")
                origin = {"kind": "customer", "source": session.source, "hermes_session_id": session.id}
                flight_no = self.store.scalar("SELECT next_flight_no FROM projects WHERE id = ?", (project_id,))
                self.store.run("UPDATE projects SET next_flight_no = ?, updated_at = ? WHERE id = ?", (flight_no + 1, now, project_id))
                self.store.run(
                    "INSERT INTO topics(id, project_id, flight_no, title, archived, created_at, updated_at, origin, origin_session_id) "
                    "VALUES (?, ?, ?, ?, 0, ?, ?, ?, ?)",
                    (topic_id, project_id, flight_no, topic_title(session), now, now, json.dumps(origin, ensure_ascii=False), session.id),
                )
            self.store.run(
                "INSERT INTO topic_sessions(id, topic_id, profile, hermes_session_id, cwd, created_at) VALUES (?, ?, ?, ?, ?, ?)",
                (new_id("topic_session"), topic_id, channel.profile, session.id, channel.workspace_path, now),
            )
        return topic_id if existing is None else None

    # -- 가져오기 -----------------------------------------------------------------------------------------------
    def _bound_topics(self, project_id: str, profile: str) -> list[sqlite3.Row]:
        """고객 세션에 묶인 주제(보관된 것 포함). 연결 프로필의 세션만 읽는다."""
        return self.store.all(
            "SELECT t.id AS id, t.origin_session_id AS origin_session_id FROM topics t "
            "JOIN topic_sessions s ON s.topic_id = t.id AND s.hermes_session_id = t.origin_session_id "
            "WHERE t.project_id = ? AND t.origin_session_id IS NOT NULL AND s.profile = ? ORDER BY t.flight_no",
            (project_id, profile),
        )

    def _import(self, topic_id: str, channel: Channel, root_id: str, rows: list[CustomerRow], stats: CycleStats) -> None:
        profile = channel.profile
        existing = {
            r["hermes_message_uid"]
            for r in self.store.all("SELECT hermes_message_uid FROM messages WHERE topic_id = ? AND hermes_message_uid IS NOT NULL", (topic_id,))
        }
        pending: list[tuple[str, CustomerRow, str, dict[str, Any] | None, str | None]] = []
        for uid, row in self._eligible_rows(channel, root_id, rows):
            if uid in existing:
                continue
            made = row_to_message(row)
            if made is None:
                continue
            existing.add(uid)
            pending.append((uid, row, *made))
        if not pending:
            return
        topic = self.store.one("SELECT archived, project_id FROM topics WHERE id = ?", (topic_id,))
        if topic is None:
            return
        project_id = topic["project_id"]
        # 이 경로의 topic.updated는 DEPARTED로 바뀌어도 이륙이 아니다(takeoff_allowed=False, 계약 8절 이륙 예외)
        if topic["archived"]:  # 고객이 다시 문의했다: agent.status(바뀌면) → topic.updated(unarchived) 뒤에 새 메시지(11.4절 10항 (b))
            self.store.run("UPDATE topics SET archived = 0 WHERE id = ?", (topic_id,))
            self.announcer.card_author(topic_id)
            self.announcer.topic(topic_id, takeoff_allowed=False)
            stats.revived += 1
        before = status.card_wait_authors(self.store, project_id, topic_id)
        for uid, row, text, card, reason in pending:
            if reason is not None:
                log.warning("고객 카드를 읽지 못함(행 %s): %s", row.id, reason)  # 행 id와 사유 코드만. 원문은 저장도 기록도 하지 않는다
            try:
                self._insert_message(topic_id, profile, uid, row, text, card)
            except sqlite3.IntegrityError:
                continue  # 같은 message_uid가 그 사이 들어왔다(UNIQUE)
            stats.messages += 1
        # 새 메시지를 모두 낸 뒤 agent.status(바뀌면) → topic.updated(상태면 status, 아니면 responder). 11.4절 10항 (d)
        for author in dict.fromkeys((*before, profile)):
            self.announcer.agent(project_id, author, topic_id)
        self.announcer.topic(topic_id, takeoff_allowed=False)
        log.info("고객 메시지 가져옴(세션 %s): %d개", short_id(root_id), len(pending))

    def _insert_message(self, topic_id: str, profile: str, uid: str, row: CustomerRow, text: str, card: dict[str, Any] | None) -> None:
        created_at = _epoch_ts(row.timestamp, self.store.now_ts())
        message_id = new_id("message")
        with self.store.txn():
            seq = int(self.store.scalar("SELECT COALESCE(MAX(seq), 0) + 1 FROM messages WHERE topic_id = ?", (topic_id,)))
            self.store.run(
                "INSERT INTO messages(id, topic_id, seq, author_kind, author_profile, delivery_id, text, state, created_at, completed_at, "
                "completed_ord, card, hermes_message_uid) VALUES (?, ?, ?, 'agent', ?, NULL, ?, 'completed', ?, ?, ?, ?, ?)",
                (message_id, topic_id, seq, profile, text, created_at, created_at, self.store.next_ord(),
                 json.dumps(card, ensure_ascii=False) if card is not None else None, uid),
            )
            self.store.run(
                "UPDATE topics SET last_message_at = ? WHERE id = ? AND (last_message_at IS NULL OR last_message_at < ?)",
                (created_at, topic_id, created_at),
            )
        self.bus.emit(
            "message.created", {"topic_id": topic_id, "message": self.views.message_by_id(message_id), "deliveries": []}
        )
