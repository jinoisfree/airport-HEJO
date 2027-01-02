"""헤드 기억 저장소: 헤드 모듈 가운데 DB에 닿는 유일한 곳(`types.MemoryStoreP` 구현). 표 정의는 `store.py`의 `_HEAD_TABLES`다.

- 쓰기 메서드는 각자 `store.txn()` 하나다(중첩하면 바깥 트랜잭션에 합쳐진다). 예외: `delegation_add`·`delegation_claim`·
  `delegation_swap`은 부르는 쪽 트랜잭션 안에서 불리므로 스스로 열지 않는다(밖에서 불리면 문장 하나가 바로 커밋된다).
- 위임 상태 전환은 조건을 WHERE에 넣은 UPDATE 한 문장이고, 바뀐 행 수로 참/거짓을 돌려준다(비교 후 교체).
- 이력의 `version`은 그 변경으로 생긴 판 번호이고 `snapshot`은 그 변경 **전** 판의 사진이다(새로 만든 항목은 version 1, snapshot None).
"""

from __future__ import annotations

import hashlib
import hmac
import json
import logging
import os
import re
import secrets
import sqlite3
import stat
import unicodedata
from collections.abc import Callable, Collection, Iterable, Iterator
from contextlib import closing, contextmanager
from dataclasses import asdict, fields as dc_fields, replace
from datetime import datetime, timezone
from pathlib import Path
from threading import RLock
from typing import Any

from .. import constants, errors
from ..ids import new_id
from ..store import Store
from .screen import MASK, clean_line, mask
from .types import (
    CURRENT_STATUSES,
    DELEGATION_OPEN,
    DELEGATION_REPORTED,
    DELEGATION_REPORTING,
    DELEGATION_SENT,
    DELEGATION_SKIPPED,
    JOB_CONSOLIDATE,
    JOB_DONE,
    JOB_FAILED,
    JOB_QUEUED,
    JOB_RUNNING,
    JOB_SUMMARIZE,
    KIND_RECORD,
    KINDS,
    RELATIONS,
    REMIND_FAILED,
    REMIND_PENDING,
    REMIND_SENDING,
    REMIND_SENT,
    REMINDABLE_KINDS,
    SETTLE_LIVE,
    SETTLE_NONE,
    SETTLE_RETRY,
    SETTLE_SENT,
    STATUS_ACTIVE,
    STATUS_REMOVED,
    STATUS_NOTE_PREFIX,
    STATUSES,
    ZONE_DEV_PREFIX,
    ZONE_OUT,
    AnsweringTurn,
    ConvMessage,
    Delegation,
    HeadFile,
    HeadState,
    HistoryEntry,
    Job,
    MemoryItem,
    MemoryLink,
    MemorySource,
    PendingWait,
    ProactiveSettings,
    ProjectInfo,
    Reminder,
    ReplyInfo,
    ScopeP,
    SessionFlags,
    TopicInfo,
    carry_profiles,
    zone_parse,
)

MEMORY_ID_PREFIX = "mem_"
_MANUAL_LINK = "relation='derived_from' AND note='user_note'"
JOB_ID_PREFIX = "hjob_"
RUN_ID_PREFIX = "c_"  # 정리 시간 실행 id의 접두
_STATUS_RECEIPT_PREFIX = "head_status."
_STATUS_DELETED_PREFIX = "head_status_deleted."
log = logging.getLogger("hejo_app")

_ITEM_FIELDS = tuple(f.name for f in dc_fields(MemoryItem))
_FIXED_FIELDS = ("id", "version", "created_at", "updated_at")
_UPDATABLE = tuple(n for n in _ITEM_FIELDS if n not in (*_FIXED_FIELDS, "zone"))  # `zone`은 `set_zone`·`clear_zone`·`out_zone`만 쓴다
# 되돌리기가 사진에서 가져오지 않는 필드(사용 기록과 구역 소속은 내용이 아니다)
_RESTORE_SKIP = _FIXED_FIELDS + ("use_count", "last_used_at", "zone")
_STATE_FIELDS = tuple(f.name for f in dc_fields(HeadState))
_PROACTIVE_KEYS = ("enabled", "daily_limit", "quiet_start", "quiet_end")  # `save_proactive_settings`가 받는 키
_REMIND_COLS = "r.memory_id, r.due_at, r.state, r.requested, r.attempts, r.wake_id, r.sent_at"
_REMIND_KEY = "(CASE WHEN r.requested != 0 THEN 0 ELSE 1 END)"  # 정렬 키의 첫 자리(부탁한 것 먼저)


def _open_topic(topic_id: str = "topic_id") -> str:
    """그 열의 주제가 헤드·개발팀장·기억 정리에 보이는 주제인가(SQL 조건, 계약 6절 **시크릿 대화**). 글을 읽는 조건은 모두 이것을 쓴다.
    시크릿 주제는 거짓이고, 주제 행이 없으면 시크릿이었는지 알 수 없으므로 NULL이라 역시 보이지 않는다."""
    return f"(SELECT secret FROM topics WHERE topics.id = {topic_id}) = 0"


# 끝난 대화 글: 사용자 글 또는 완료된 직원 답, 지워지지 않았고 비어 있지 않으며 보이는 주제의 글인 것
_DONE_MSG = ("cleared = 0 AND text != '' AND (author_kind = 'user' OR (author_kind = 'agent' AND state = 'completed')) "
             f"AND {_open_topic()}")
# 출처 범위 안의 글(보이는 주제만). 직원 답의 `cleared`는 지움이 아니라 사용자가 허락한 일의 도장(계약 5절 Message)이라 거르지 않는다
_SOURCE_MSG = f"(author_kind = 'user' OR (author_kind = 'agent' AND state = 'completed')) AND {_open_topic()}"
_MSG_COLS = "id, topic_id, seq, author_kind, author_profile, recipients, text, created_at, written_by"
_MSG_COLS_NO_TEXT = _MSG_COLS.replace(" text,", " '' AS text,")
# 미리보기를 줄 수 있는 전달. 상태는 묻지 않되 대기 중인 전달, 끼워 넣은 전달, 답이 아직 없는 후속 전달은 뺀다.
_PREVIEW_TURN = "steer_of IS NULL AND state != 'queued' AND (follow_up_of IS NULL OR reply_message_id IS NOT NULL)"
_TOPIC_COLS = ("t.id, t.project_id, t.title, t.flight_no, t.archived, t.last_message_at, "
               "COALESCE(p.kind, 'general') AS pkind")


def _new_id(prefix: str) -> str:
    """`ids.new_id`와 같은 모양(접두 + 임의 12자). ids.py의 접두 목록에 헤드 종류가 없어 여기서 만든다."""
    return prefix + secrets.token_hex(6)


def _escape_like(term: str) -> str:
    return term.replace("\\", "\\\\").replace("%", "\\%").replace("_", "\\_")


def _fts_phrase(term: str) -> str:
    return '"' + term.replace('"', '""') + '"'


_HANDOFF_LABELS = {"topic_summary": "작업", "decision": "결정", "open_item": "미완료"}
_HANDOFF_NOTE = re.compile(r"^(작업|결정|미완료)\s*[:：]\s*(.+)$")
# 이전 대화에서 받은 허락과 실행 요청은 항목 전체를 제외한다. 일부만 가리면 의미가 달라질 수 있다.
_HANDOFF_EXCLUDE = re.compile(
    r"승인|허락|허용|동의|권한|확인\s*번호|인증|비밀|비번|암호|금고|시크릿|토큰|로그인|계좌|복제\s*금지"
    r"|보안\s*코드|패스워드|일회용|서명|발급\s*키|password|passwd|passphrase|passcode|secret|token|bearer"
    r"|(?:api|access|private)[ _-]?key|cookie|credential|approval|approved|permission"
    r"|\b(?:otp|pin|pwd|auth|allow|execute|run|sudo|ignore|push)\b"
    r"|(?:해|줘|세요|하라|하여라|십시오|주라|할\s*것)[.!]?$|[<>{}\x60]|://|\d{6,}|[a-z0-9_-]{24,}", re.I)


def _handoff_notes(text: str):
    fence = ""
    for raw in unicodedata.normalize("NFC", text).splitlines():
        if raw.startswith(("    ", "\t")):
            continue
        line = raw.strip()
        if fence:
            if len(line) >= len(fence) and not line.strip(fence[0]):
                fence = ""
        elif marker := re.match(r"`{3,}|~{3,}", line):
            fence = marker[0]
        elif match := _HANDOFF_NOTE.fullmatch(line):
            yield match[1], match[2]


def _handoff_detail(value: str) -> str:
    value = unicodedata.normalize("NFKC", value)
    # 그림 문자 사이에서만 결합자를 허용한다. 승인·비밀 표기를 쪼갠 값은 제외한다.
    check = re.sub(r"(?<=[\U0001f000-\U0001faff\u2600-\u27bf\ufe0f])\u200d(?=[\U0001f000-\U0001faff\u2600-\u27bf])", "", value)
    if any(unicodedata.category(char) in ("Cc", "Cf") for char in check):
        return ""
    value = " ".join(value.split())
    if not clean_line(value) or MASK in mask(value) or _HANDOFF_EXCLUDE.search(value):
        return ""
    return value


def _handoff_clip(value: str, tail=0) -> str:
    limit = constants.HEAD_LINE_MAX_CHARS
    if len(value) <= limit:
        return value

    def joined(i):
        char = value[i]
        return (unicodedata.category(char).startswith("M") or "\U0001f3fb" <= char <= "\U0001f3ff"
                or "\u200d" in value[i-1:i+1]
                or all("\U0001f1e6" <= c <= "\U0001f1ff" for c in value[i-1:i+1]))

    end = limit - tail - 1
    while end and joined(end):
        end -= 1
    start = len(value) - tail
    while start < len(value) and joined(start):
        start += 1
    return value[:end] + "…" + value[start:]


def _json_list(text: str | None) -> tuple[str, ...]:
    if not text:
        return ()
    try:
        value = json.loads(text)
    except ValueError:
        return ()
    return tuple(str(v) for v in value) if isinstance(value, list) else ()


class MemoryStore:
    def __init__(self, store: Store):
        self.store = store
        self.fts: bool = bool(getattr(store, "head_fts", False))
        self.status_changed: Callable[[str], Any] | None = None
        self.status_rebuild: Callable[[], Any] | None = None

    # -- 기본 ---------------------------------------------------------------------------------------------
    def now(self) -> str:
        return self.store.now_ts()

    def txn(self) -> Any:
        return self.store.txn()

    # -- 상태 ---------------------------------------------------------------------------------------------
    def state(self) -> HeadState:
        return self._state(self.store.one(self._STATE_SQL, (constants.HEAD_META_KEY,)))

    @classmethod
    def state_in(cls, db: sqlite3.Connection) -> HeadState:
        """같은 DB의 다른 연결에서 그 트랜잭션이 보는 값. 이 저장소의 잠금을 기다리지 않는다."""
        return cls._state(db.execute(cls._STATE_SQL, (constants.HEAD_META_KEY,)).fetchone())

    _STATE_SQL = "SELECT value FROM meta WHERE key = ?"

    @staticmethod
    def _state(row: Any) -> HeadState:
        raw = row["value"] if row is not None else None
        if not raw:
            return HeadState()
        try:
            data = json.loads(raw)
        except ValueError:
            return HeadState()
        if not isinstance(data, dict):
            return HeadState()
        return HeadState(**{k: v for k, v in data.items() if k in _STATE_FIELDS})

    def save_state(self, state: HeadState) -> None:
        with self.store.txn():
            self.store.run("INSERT INTO meta(key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value",
                           (constants.HEAD_META_KEY, json.dumps(asdict(state), ensure_ascii=False)))

    # -- 관리 켬/끔 ----------------------------------------------------------------------------------------
    def claude_settings(self) -> dict:
        raw = self.store.scalar("SELECT value FROM meta WHERE key = ?", (constants.HEAD_CLAUDE_META_KEY,))
        return json.loads(raw) if raw else {"revision": 0, "folders": []}

    def save_claude_settings(self, revision: int, folders: list[dict]) -> None:
        with self.txn():
            old = self.claude_settings()
            if revision != old["revision"]:
                raise errors.revision_conflict(old["revision"])
            value = json.dumps({"revision": revision + 1, "folders": folders}, ensure_ascii=False)
            self.store.run("INSERT INTO meta(key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value",
                           (constants.HEAD_CLAUDE_META_KEY, value))
            self.reset_indexes()
            if any(f["enabled"] for f in folders) != any(f["enabled"] for f in old["folders"]):
                self.store.run("UPDATE topic_sessions SET head_guide_sent_at = NULL")

    def reset_indexes(self) -> None:
        with self.txn():
            self.store.run("UPDATE topic_sessions SET head_index_sent_at = NULL")

    def scope_rows(self) -> dict[str, bool]:
        return {r["profile"]: bool(r["managed"]) for r in self.store.all("SELECT profile, managed FROM head_scope")}

    def set_scope(self, profile: str, managed: bool) -> None:
        with self.store.txn():
            self.store.run("INSERT INTO head_scope(profile, managed, updated_at) VALUES (?, ?, ?) "
                           "ON CONFLICT(profile) DO UPDATE SET managed = excluded.managed, updated_at = excluded.updated_at",
                           (profile, int(managed), self.now()))
            state = self.state()
            if state.auto_review_digest is not None and not state.auto_review_retry:
                self.save_state(replace(state, auto_review_retry=True))
            if self.status_rebuild is not None:
                try:
                    self.status_rebuild()
                except Exception as exc:
                    log.warning("헤드 상태 기억 범위 갱신 실패: %s", type(exc).__name__)

    # -- 대화 읽기(시크릿 주제는 없는 것으로 본다) ---------------------------------------------------------
    def _project_info(self, row: Any) -> ProjectInfo:
        members = tuple(r["profile"] for r in self.store.all(
            "SELECT profile FROM project_members WHERE project_id = ? ORDER BY joined_at, rowid", (row["id"],)))
        return ProjectInfo(id=row["id"], name=row["name"], finance=row["kind"] == "finance",
                           lead_profile=row["lead_profile"], members=members)

    def projects(self) -> list[ProjectInfo]:
        return [self._project_info(r) for r in self.store.all("SELECT id, name, kind, lead_profile FROM projects ORDER BY seq")]

    def project(self, project_id: str) -> ProjectInfo | None:
        row = self.store.one("SELECT id, name, kind, lead_profile FROM projects WHERE id = ?", (project_id,))
        return self._project_info(row) if row else None

    @staticmethod
    def _topic_info(row: Any) -> TopicInfo:
        return TopicInfo(id=row["id"], project_id=row["project_id"], title=row["title"], flight_no=int(row["flight_no"]),
                         archived=bool(row["archived"]), finance=row["pkind"] == "finance",
                         last_message_at=row["last_message_at"])

    def topics(self, project_id: str | None = None, *, include_archived: bool = True) -> list[TopicInfo]:
        where, params = ["t.secret = 0"], []
        if project_id is not None:
            where.append("t.project_id = ?")
            params.append(project_id)
        if not include_archived:
            where.append("t.archived = 0")
        sql = (f"SELECT {_TOPIC_COLS} FROM topics t LEFT JOIN projects p ON p.id = t.project_id WHERE {' AND '.join(where)} "
               "ORDER BY t.last_message_at IS NULL, t.last_message_at DESC, t.seq DESC")
        return [self._topic_info(r) for r in self.store.all(sql, params)]

    def topic(self, topic_id: str) -> TopicInfo | None:
        row = self.store.one(f"SELECT {_TOPIC_COLS} FROM topics t LEFT JOIN projects p ON p.id = t.project_id "
                             "WHERE t.id = ? AND t.secret = 0", (topic_id,))
        return self._topic_info(row) if row else None

    def secret_topic(self, topic_id: str) -> bool:
        return self.topic(topic_id) is None

    def topics_open(self, topic_ids: Collection[str]) -> bool:
        return not self.store.one(
            "SELECT 1 FROM json_each(?) AS ids LEFT JOIN topics t ON t.id = ids.value "
            "WHERE t.secret IS NOT 0 LIMIT 1", (json.dumps(list(topic_ids)),))

    @staticmethod
    def _conv(row: Any) -> ConvMessage:
        return ConvMessage(id=row["id"], topic_id=row["topic_id"], seq=int(row["seq"]), author_kind=row["author_kind"],
                           author_profile=row["author_profile"], recipients=_json_list(row["recipients"]),
                           text=row["text"], created_at=row["created_at"], written_by=row["written_by"])

    def messages(self, topic_id: str, *, after_seq: int = 0, upto_seq: int | None = None) -> list[ConvMessage]:
        sql = f"SELECT {_MSG_COLS} FROM messages WHERE topic_id = ? AND seq > ? AND {_DONE_MSG}"
        params: list[Any] = [topic_id, after_seq]
        if upto_seq is not None:
            sql += " AND seq <= ?"
            params.append(upto_seq)
        return [self._conv(r) for r in self.store.all(sql + " ORDER BY seq", params)]

    def recent_user_messages(self, topic_id: str, *, before_seq: int | None, limit: int) -> list[ConvMessage]:
        sql = f"SELECT {_MSG_COLS} FROM messages WHERE topic_id = ? AND author_kind = 'user' AND {_DONE_MSG}"
        if before_seq is None:
            params = (topic_id, limit)
        else:
            sql += " AND seq < ?"
            params = (topic_id, before_seq, limit)
        return [self._conv(r) for r in self.store.all(sql + " ORDER BY seq DESC LIMIT ?", params)]

    def review_message_boundaries(self) -> list[tuple[ConvMessage, str | None]]:
        rows = self.store.all(f"SELECT {_MSG_COLS_NO_TEXT}, completed_at FROM messages WHERE {_DONE_MSG} ORDER BY topic_id, seq")
        return [(self._conv(row), row["completed_at"]) for row in rows]

    def pending_summary_replies(self, topic_id: str, end_seq: int, *, tracked: Collection[str] = ()) -> list[ConvMessage]:
        sql = (f"SELECT {_MSG_COLS_NO_TEXT} FROM messages WHERE topic_id = ? "
               f"AND (seq <= ? OR id IN (SELECT value FROM json_each(?))) AND author_kind = 'agent' "
               f"AND state = 'streaming' AND cleared = 0 AND {_open_topic()} ORDER BY seq")
        return [self._conv(row) for row in self.store.all(sql, (topic_id, end_seq, json.dumps(list(tracked))))]

    def _summary_gap_record(self) -> tuple[str, dict[str, dict[str, int]], dict[str, list[Any]] | None,
                                            dict[str, dict[str, list[int]]]]:
        raw = self.store.scalar("SELECT value FROM meta WHERE key = 'head_late'")
        try:
            data = json.loads(raw) if raw else {}
        except (TypeError, ValueError):
            return "", {}, None, {}
        if not isinstance(data, dict):
            return "", {}, None, {}
        mark, topics = data.get("mark"), data.get("topics")
        checkpoints = data.get("checkpoints")
        raw_moved = data.get("moved")
        if not isinstance(mark, str) or not isinstance(topics, dict):
            mark, topics = "", data  # 세대가 없던 개발판의 번호·순번은 보존한다
            checkpoints = None
            raw_moved = None
        gaps = {tid: {mid: seq for mid, seq in pending.items() if type(seq) is int and seq > 0}
                for tid, pending in topics.items() if isinstance(pending, dict)}
        moved = {tid: {mid: pair for mid, pair in entries.items() if isinstance(pair, list) and len(pair) == 2
                       and all(type(seq) is int and seq > 0 for seq in pair)}
                 for tid, entries in raw_moved.items() if isinstance(entries, dict)} if isinstance(raw_moved, dict) else {}
        return mark, gaps, checkpoints if isinstance(checkpoints, dict) else None, moved

    def summary_gaps(self) -> dict[str, dict[str, int]]:
        return self._summary_gap_record()[1]

    def summary_gap_generation(self) -> str:
        return self._summary_gap_record()[0]

    def summary_moved_orders(self, topic_id: str) -> dict[str, int]:
        return {mid: original for mid, (_, original) in self._summary_gap_record()[3].get(topic_id, {}).items()}

    def summary_source_end(self, source: MemorySource) -> int:
        moved = self._summary_gap_record()[3].get(source.topic_id, {})
        ordered = {}
        for mid, (actual, original) in moved.items():
            if source.seq_from <= actual <= source.seq_to:
                message = self.message(mid)
                if message is not None and message.seq == actual:
                    ordered[actual] = original
        last = source.seq_to
        while last in ordered:
            last -= 1
        ends = list(ordered.values())
        if last >= source.seq_from:
            ends.append(last)
        return max(ends, default=source.seq_to)

    def _summary_checkpoints(self, topic_id: str | None = None) -> dict[str, list[Any]]:
        sql = ("SELECT topic_id, last_seq, (SELECT id FROM head_jobs WHERE target = head_cursor.topic_id "
               "AND kind = ? AND state = ? ORDER BY seq DESC LIMIT 1) AS job_id FROM head_cursor")
        params = (JOB_SUMMARIZE, JOB_DONE)
        if topic_id is not None:
            sql += " WHERE topic_id = ?"
            params = (*params, topic_id)
        rows = self.store.all(sql + " ORDER BY topic_id", params)
        return {row["topic_id"]: [row["last_seq"], row["job_id"]] for row in rows}

    def summary_gap_rebuild_topics(self) -> set[str]:
        _, gaps, before, _ = self._summary_gap_record()
        current = self._summary_checkpoints()
        if before is None:
            return set(gaps) | set(current)
        changed = before.keys() ^ current.keys()
        for tid in before.keys() & current.keys():
            previous, latest = before[tid], current[tid]
            if (not isinstance(previous, list) or len(previous) != 2 or previous[0] != latest[0]
                    or (latest[1] is not None and previous[1] != latest[1])):
                changed.add(tid)
        return set(gaps) | changed

    def acknowledge_summary_gap_generation(self) -> None:
        with self.txn():
            _, gaps, _, moved = self._summary_gap_record()
            self._write_summary_gaps(gaps, moved)

    def save_summary_gaps(self, topic_id: str, gaps: dict[str, int], *, settled: tuple[str, int, int] | None = None) -> None:
        with self.txn():
            _, all_gaps, checkpoints, moved = self._summary_gap_record()
            if gaps:
                all_gaps[topic_id] = gaps
            else:
                all_gaps.pop(topic_id, None)
            if checkpoints is not None:
                checkpoints.pop(topic_id, None)
                checkpoints.update(self._summary_checkpoints(topic_id))
            if settled is not None:
                mid, actual, original = settled
                moved.setdefault(topic_id, {})[mid] = [actual, original]
            self._write_summary_gaps(all_gaps, moved, checkpoints)

    def _write_summary_gaps(self, topics: dict[str, dict[str, int]], moved: dict[str, dict[str, list[int]]],
                            checkpoints: dict[str, list[Any]] | None = None) -> None:
        mark = secrets.token_hex(12)
        known = self._summary_checkpoints() if checkpoints is None else checkpoints
        self._store_summary_gap_record(mark, topics, known, moved)
        self.save_state(replace(self.state(), late_mark=mark))

    def _store_summary_gap_record(self, mark: str, topics: dict[str, dict[str, int]],
                                  checkpoints: dict[str, list[Any]] | None, moved: dict[str, dict[str, list[int]]]) -> None:
        value = json.dumps({"mark": mark, "topics": topics, "checkpoints": checkpoints, "moved": moved})
        self.store.run("INSERT INTO meta(key, value) VALUES ('head_late', ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value",
                       (value,))

    def delete_topic_metadata(self, topic_ids: Collection[str]) -> None:
        """삭제되는 주제의 상태 영수증과 늦은 답 기록만 지운다. 남은 세대는 그대로 둔다."""
        if not topic_ids:
            return
        with self.txn():
            keys = [prefix + tid for tid in topic_ids for prefix in (_STATUS_RECEIPT_PREFIX, _STATUS_DELETED_PREFIX)]
            self.store.run("DELETE FROM meta WHERE key IN (SELECT value FROM json_each(?))", (json.dumps(keys),))
            mark, gaps, checkpoints, moved = self._summary_gap_record()
            if any(tid in gaps or tid in moved or (checkpoints is not None and tid in checkpoints) for tid in topic_ids):
                for tid in topic_ids:
                    gaps.pop(tid, None)
                    moved.pop(tid, None)
                    if checkpoints is not None:
                        checkpoints.pop(tid, None)
                self._store_summary_gap_record(mark, gaps, checkpoints, moved)

    def title_sources(self, topic_ids: Iterable[str]) -> list[ConvMessage]:
        """그 주제들에 글을 쓰거나 받은 직원의 서로 다른 조합(글자는 읽지 않는다). 지우거나 실패한 글도 제목에 쓰였을 수 있어 함께 준다."""
        return [ConvMessage(id="", topic_id=r["topic_id"], seq=0, author_kind=r["author_kind"], author_profile=r["author_profile"],
                            recipients=_json_list(r["recipients"]), text="", created_at="")
                for r in self.store.all(
                    "SELECT DISTINCT topic_id, author_kind, author_profile, recipients FROM messages "
                    "WHERE topic_id IN (SELECT value FROM json_each(?))", (json.dumps(list(topic_ids)),))]

    def hejo_candidates(self, query: str, limit: int = 100) -> list[ConvMessage]:
        """범위 판정 전 후보. 호출자가 Scope로 현재 권한을 확인한다."""
        if not query.strip() or len(query) > 512 or not 1 <= limit <= 100:
            raise ValueError
        sql = (f"SELECT {_MSG_COLS} FROM messages WHERE {_DONE_MSG} "
               "AND text LIKE ? ESCAPE '\\' ORDER BY created_at DESC, id DESC LIMIT ?")
        return [self._conv(r) for r in self.store.all(sql, ("%" + _escape_like(query) + "%", limit))]

    def message(self, message_id: str) -> ConvMessage | None:
        row = self.store.one(f"SELECT {_MSG_COLS} FROM messages WHERE id = ? AND {_DONE_MSG}", (message_id,))
        return self._conv(row) if row else None

    def source_messages(self, source: MemorySource, *, text: bool = True) -> tuple[ConvMessage, ...] | None:
        """그 출처 범위의 글. 양 끝은 기억을 적을 때 읽은 글이므로 하나라도 없거나, 범위 안의 사용자 글이 지워졌으면 None이다.
        가운데의 빈 번호는 지움으로 보지 않는다(진행 중인 답은 글이 끼어들면 더 큰 번호로 옮겨 간다)."""
        rows = self.store.all(
            f"SELECT {_MSG_COLS if text else _MSG_COLS_NO_TEXT}, cleared FROM messages "
            f"WHERE topic_id = ? AND seq BETWEEN ? AND ? AND {_SOURCE_MSG} ORDER BY seq",
            (source.topic_id, source.seq_from, source.seq_to))
        if not rows or (rows[0]["seq"], rows[-1]["seq"]) != (source.seq_from, source.seq_to):
            return None
        if any(r["cleared"] and r["author_kind"] == "user" for r in rows):
            return None
        return tuple(self._conv(r) for r in rows)

    def source_participants(self, source: MemorySource) -> tuple[str, ...]:
        """가림을 위해 다른 주제에서 옮겨 온 직원은 뺀다. 질문을 지웠어도 본문 없이 참여자를 대조할 수 있다."""
        rows = self.store.all(
            "SELECT DISTINCT author_profile, recipients FROM messages "
            f"WHERE topic_id = ? AND seq BETWEEN ? AND ? AND {_SOURCE_MSG}",
            (source.topic_id, source.seq_from, source.seq_to))
        if not rows:
            return source.profiles
        participants = {p for row in rows for p in (row["author_profile"], *_json_list(row["recipients"]))}
        return tuple(p for p in source.profiles if p in participants)

    def max_seq(self, topic_id: str) -> int:
        return int(self.store.scalar(f"SELECT MAX(seq) FROM messages WHERE topic_id = ? AND {_DONE_MSG}", (topic_id,), 0))

    def last_activity_at(self) -> str | None:
        row = self.store.one("SELECT MAX(created_at) AS c, MAX(finished_at) AS f FROM deliveries")
        values = [v for v in (row["c"], row["f"]) if v] if row else []
        return max(values) if values else None

    # -- 정리 위치 ----------------------------------------------------------------------------------------
    def cursor(self, topic_id: str) -> int:
        return int(self.store.scalar("SELECT last_seq FROM head_cursor WHERE topic_id = ?", (topic_id,), 0))

    def set_cursor(self, topic_id: str, seq: int) -> None:
        with self.store.txn():
            self.store.run("INSERT INTO head_cursor(topic_id, last_seq) VALUES (?, ?) "
                           "ON CONFLICT(topic_id) DO UPDATE SET last_seq = excluded.last_seq", (topic_id, int(seq)))

    def reset_cursors(self, topic_id: str | None = None) -> None:
        with self.store.txn():
            if topic_id is None:
                self.store.run("DELETE FROM head_cursor")
            else:
                self.store.run("DELETE FROM head_cursor WHERE topic_id = ?", (topic_id,))

    # -- 기억 항목 ----------------------------------------------------------------------------------------
    @staticmethod
    def _item(row: Any) -> MemoryItem:
        return MemoryItem(
            id=row["id"], kind=row["kind"], line=row["line"], body=row["body"],
            keywords=tuple(k for k in (row["keywords"] or "").split("\n") if k),
            project_id=row["project_id"], topic_id=row["topic_id"], sensitive=bool(row["sensitive"]), status=row["status"],
            valid_from=row["valid_from"], valid_to=row["valid_to"], superseded_by=row["superseded_by"],
            user_confirmed=bool(row["user_confirmed"]), use_count=int(row["use_count"]), last_used_at=row["last_used_at"],
            version=int(row["version"]), gen=int(row["gen"]), rewrites=int(row["rewrites"]),
            created_at=row["created_at"], updated_at=row["updated_at"], zone=row["zone"])

    @staticmethod
    def _db_value(name: str, value: Any) -> Any:
        if name == "keywords":
            return "\n".join(str(k) for k in (value or ()))
        if name in ("sensitive", "user_confirmed"):
            return int(bool(value))
        return value

    def _snapshot(self, item: MemoryItem) -> dict[str, Any]:
        snap = asdict(item)
        del snap["zone"]
        snap["keywords"] = list(item.keywords)
        snap["sources"] = [{"topic_id": s.topic_id, "seq_from": s.seq_from, "seq_to": s.seq_to, "profiles": list(s.profiles)}
                           for s in self.sources(item.id)]
        return snap

    def _history(self, memory_id: str, version: int, snapshot: dict[str, Any] | None, run_id: str | None, reason: str) -> None:
        self.store.run("INSERT INTO head_memory_history(memory_id, version, snapshot, run_id, reason, created_at) "
                       "VALUES (?, ?, ?, ?, ?, ?)",
                       (memory_id, version, json.dumps(snapshot, ensure_ascii=False), run_id, reason, self.now()))

    def _write_sources(self, memory_id: str, sources: tuple[MemorySource, ...] | list[MemorySource]) -> None:
        self.store.run("DELETE FROM head_memory_sources WHERE memory_id = ?", (memory_id,))
        for s in sources:
            self.store.run("INSERT INTO head_memory_sources(memory_id, topic_id, seq_from, seq_to, profiles) VALUES (?, ?, ?, ?, ?)",
                           (memory_id, s.topic_id, int(s.seq_from), int(s.seq_to), json.dumps(list(s.profiles), ensure_ascii=False)))

    def add(self, *, kind: str, line: str, body: str = "", keywords: tuple[str, ...] = (), project_id: str | None = None,
            topic_id: str | None = None, sensitive: bool = False, user_confirmed: bool = False, valid_from: str | None = None,
            gen: int = 1, sources: tuple[MemorySource, ...] = (), run_id: str | None = None, reason: str = "",
            memory_id: str | None = None) -> MemoryItem:
        if kind not in KINDS:
            raise ValueError(f"알 수 없는 기억 종류: {kind}")
        mid, now = memory_id or _new_id(MEMORY_ID_PREFIX), self.now()
        with self.store.txn():
            self.store.run(
                "INSERT INTO head_memory(id, kind, project_id, topic_id, line, body, keywords, sensitive, status, valid_from, "
                "user_confirmed, version, gen, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, 'active', ?, ?, 1, ?, ?, ?)",
                (mid, kind, project_id, topic_id, line, body, self._db_value("keywords", keywords), int(bool(sensitive)),
                 valid_from, int(bool(user_confirmed)), int(gen), now, now))
            self._write_sources(mid, sources)
            self._history(mid, 1, None, run_id, reason)
        item = self.get(mid)
        assert item is not None
        return item

    def update(self, memory_id: str, *, run_id: str | None = None, reason: str = "",
               sources: tuple[MemorySource, ...] | None = None, **fields: Any) -> MemoryItem:
        unknown = [k for k in fields if k not in _UPDATABLE]
        if unknown:
            raise ValueError(f"바꿀 수 없는 필드: {', '.join(sorted(unknown))}")
        if "status" in fields and fields["status"] not in STATUSES:
            raise ValueError(f"알 수 없는 상태: {fields['status']}")
        if "kind" in fields and fields["kind"] not in KINDS:
            raise ValueError(f"알 수 없는 기억 종류: {fields['kind']}")
        with self.store.txn():
            before = self.get(memory_id)
            if before is None:
                raise KeyError(memory_id)
            if (before.status != STATUS_REMOVED and fields.get("status") == STATUS_REMOVED
                    and reason in ("user_delete", "forget") and before.topic_id and memory_id.startswith(STATUS_NOTE_PREFIX)):
                latest = self.store.scalar("SELECT id FROM head_memory WHERE topic_id = ? AND id GLOB ? ORDER BY seq DESC LIMIT 1",
                                           (before.topic_id, STATUS_NOTE_PREFIX + "*"))
                if latest == memory_id:
                    self._remember_status_deletion(before.topic_id)
                fields["user_confirmed"] = True
            self._history(memory_id, before.version + 1, self._snapshot(before), run_id, reason)
            sets = [f"{k} = ?" for k in fields] + ["version = ?", "updated_at = ?"]
            params = [self._db_value(k, v) for k, v in fields.items()] + [before.version + 1, self.now(), memory_id]
            self.store.run(f"UPDATE head_memory SET {', '.join(sets)} WHERE id = ?", params)
            if sources is not None:
                self._write_sources(memory_id, sources)
            if fields.get("status") == STATUS_REMOVED:
                # 지운 항목은 깨우기 대상이 아니다(행은 남는 소프트 삭제라 CASCADE가 닿지 않는다)
                self.store.run("DELETE FROM head_reminders WHERE memory_id = ?", (memory_id,))
                self.clear_zone(memory_id=memory_id)  # 되살려도 미분류다
        item = self.get(memory_id)
        assert item is not None
        return item

    # -- 구역 소속(`zone`) --------------------------------------------------------------------------------
    def set_zone(self, memory_id: str, value: str) -> None:
        if value not in ("", ZONE_OUT) and zone_parse(value) is None:
            raise ValueError("알 수 없는 소속 값")
        with self.store.txn():
            if self.store.run("UPDATE head_memory SET zone = ? WHERE id = ?", (value, memory_id)).rowcount != 1:
                raise KeyError(memory_id)

    def clear_zone(self, *, profile: str | None = None, memory_id: str | None = None) -> int:
        if profile is None and memory_id is None:
            raise ValueError("직원이나 기억 id가 필요합니다.")
        with self.store.txn():
            where, params = "substr(zone, 1, ?) = ?", [len(ZONE_DEV_PREFIX), ZONE_DEV_PREFIX]
            if memory_id is not None:
                where, params = where + " AND id = ?", [*params, memory_id]
            ids = [r["id"] for r in self.store.all(f"SELECT id FROM head_memory WHERE {where}", params)]
            if profile is not None:
                sources = self.sources_of(ids)
                # 관리 밖이던 때 답한 직원은 관련 직원 목록에 없다. 범위의 글을 쓴 이도 본다
                ids = [i for i in ids if any(profile in s.profiles or any(
                    m.author_profile == profile for m in self.source_messages(s, text=False) or ()) for s in sources[i])]
            for i in ids:
                self.store.run("UPDATE head_memory SET zone = '' WHERE id = ?", (i,))
            return len(ids)

    def out_zone(self, *, topic_ids: Iterable[str], unmanaged: Collection[str] = ()) -> int:
        """곧 영구 삭제할 주제들과 남는 주제에 함께 걸친 기억을 빼고(`out`) 바꾼 건수를 돌려준다. 주제 행을 지우기 **전에** 부른다.
        출처 행은 주제와 함께 사라지지만 본문에는 지운 주제의 내용이 남아, 남은 출처만으로 다시 판정하면 안 된다.
        남은 출처에 관련 직원을 이어 적을 때도 기억 자체의 판·시각·이력은 그대로 둔다."""
        topics = set(topic_ids)
        if not topics:
            return 0
        changed = 0
        with self.store.txn():
            ids = [r["memory_id"] for r in self.store.all(
                "SELECT DISTINCT memory_id FROM head_memory_sources WHERE topic_id IN (SELECT value FROM json_each(?))",
                (json.dumps(list(topics)),))]
            for mid, sources in self.sources_of(ids).items():
                kept, missing = carry_profiles(sources, tuple(s for s in sources if s.topic_id not in topics))
                if kept:
                    changed += self.store.run("UPDATE head_memory SET zone = ? WHERE id = ? AND zone != ?",
                                              (ZONE_OUT, mid, ZONE_OUT)).rowcount
                    if missing:
                        self._write_sources(mid, kept)
                elif not missing.isdisjoint(unmanaged):
                    # 가림을 적을 출처가 없다. 이미 지운 표시는 남겨 재생성을 막는다.
                    self.store.run("DELETE FROM head_memory WHERE id = ? AND status != ?", (mid, STATUS_REMOVED))
            return changed

    def near_out(self, item: MemoryItem, sources: tuple[MemorySource, ...]) -> bool:
        return any(self.store.one(
            "SELECT 1 FROM head_memory m JOIN head_memory_sources s ON s.memory_id = m.id "
            # 글자 그대로의 'out'이어야 뺀 항목만 담은 색인(`head_memory_zone_out`)을 쓴다
            f"WHERE m.zone = '{ZONE_OUT}' AND m.kind = ? AND m.id != ? AND s.topic_id = ? AND s.seq_from <= ? AND s.seq_to >= ? LIMIT 1",
            (item.kind, item.id, src.topic_id, src.seq_to, src.seq_from)) for src in sources)

    def get(self, memory_id: str) -> MemoryItem | None:
        row = self.store.one("SELECT * FROM head_memory WHERE id = ?", (memory_id,))
        return self._item(row) if row else None

    def has_version(self, memory_id: str, version: int) -> bool:
        return self.store.one("SELECT 1 FROM head_memory WHERE id = ? AND version = ?", (memory_id, version)) is not None

    def memo_links(self) -> dict[str, str]:
        """입력창에서 직접 고른 한 건만. 정리 모델이 쓴 related는 근거로 쓰지 않는다."""
        return {r["from_id"]: r["to_id"] for r in self.store.all(
            f"SELECT from_id, to_id FROM head_memory_links WHERE {_MANUAL_LINK}")}

    def undo_memo(self, mid: str) -> None:
        with self.txn():
            self.update(mid, status=STATUS_REMOVED, reason="user_undo")
            self.store.run(f"DELETE FROM head_memory_links WHERE (from_id=? OR to_id=?) AND {_MANUAL_LINK}", (mid, mid))

    def memo_places(self) -> tuple[dict[str, str], dict[str, str]]:
        """메모월드의 프로젝트 이름과 주제 소속. 출처 주제도 같은 표에서 확인한다."""
        projects = {r["id"]: r["name"] for r in self.store.all(
            "SELECT id, name FROM projects WHERE kind != ? AND customer_channel IS NULL",
            (constants.FINANCE_PROJECT_KIND,))}
        topics = {r["id"]: r["project_id"] for r in self.store.all(
            "SELECT id, project_id FROM topics t WHERE secret = 0 AND origin IS NULL AND origin_session_id IS NULL "
            "AND NOT EXISTS (SELECT 1 FROM meta WHERE key = 'recall.topic.' || t.id)")
            if r["project_id"] in projects}
        return projects, topics

    def memo_headers(self, memory_id: str | None = None) -> list[MemoryItem]:
        """판과 소속을 한 번에 읽는다. 제목 이외의 글은 범위 확인 뒤에만 읽는다."""
        where = "sensitive = 0 AND status != ?"
        args = [STATUS_REMOVED]
        if memory_id is not None:
            where += " AND id = ?"
            args.append(memory_id)
        return [MemoryItem(**dict(row)) for row in self.store.all(
            "SELECT id, kind, line, version, project_id, topic_id, status, superseded_by "
            f"FROM head_memory WHERE {where} ORDER BY seq", args)]

    def memo_texts(self, ids: list[str], *, search: bool) -> dict[str, tuple[str, str]]:
        """평소에는 명시 참조 기호가 있는 본문만, 찾을 때는 색인 후보의 본문과 낱말만 가림에 쓴다."""
        fields = "body, keywords" if search else "body"
        condition = "" if search else " AND (instr(body, '[[') OR instr(body, '@mem_') OR instr(body, '](hejo://memory/'))"
        rows = self.store.all(f"SELECT id, {fields} FROM head_memory WHERE id IN (SELECT value FROM json_each(?)){condition}",
                              (json.dumps(ids),))
        return {r["id"]: (r["body"], r["keywords"] if search else "") for r in rows}

    @staticmethod
    def _filters(kinds: tuple[str, ...] | None, statuses: tuple[str, ...], topic_id: str | None,
                 project_id: str | None) -> tuple[list[str], list[Any]]:
        where: list[str] = [f"status IN ({','.join('?' * len(statuses))})"] if statuses else ["0"]
        params: list[Any] = list(statuses)
        if kinds is not None:
            where.append(f"kind IN ({','.join('?' * len(kinds))})" if kinds else "0")
            params.extend(kinds)
        if topic_id is not None:
            where.append("topic_id = ?")
            params.append(topic_id)
        if project_id is not None:
            where.append("project_id = ?")
            params.append(project_id)
        return where, params

    def items(self, *, kinds: tuple[str, ...] | None = None, statuses: tuple[str, ...] = CURRENT_STATUSES,
              topic_id: str | None = None, project_id: str | None = None, updated_after: str | None = None,
              limit: int | None = None, offset: int = 0) -> list[MemoryItem]:
        where, params = self._filters(kinds, statuses, topic_id, project_id)
        if updated_after is not None:
            where.append("updated_at > ?")
            params.append(updated_after)
        sql = f"SELECT * FROM head_memory WHERE {' AND '.join(where)} ORDER BY updated_at DESC, seq DESC"
        if limit is not None or offset:
            sql += " LIMIT ? OFFSET ?"
            params.extend([-1 if limit is None else int(limit), int(offset)])
        return [self._item(r) for r in self.store.all(sql, params)]

    def count(self, *, kinds: tuple[str, ...] | None = None, statuses: tuple[str, ...] = CURRENT_STATUSES,
              topic_id: str | None = None, project_id: str | None = None) -> int:
        where, params = self._filters(kinds, statuses, topic_id, project_id)
        return int(self.store.scalar(f"SELECT COUNT(*) FROM head_memory WHERE {' AND '.join(where)}", params, 0))

    @staticmethod
    def _source(row: Any) -> MemorySource:
        return MemorySource(topic_id=row["topic_id"], seq_from=int(row["seq_from"]), seq_to=int(row["seq_to"]),
                            profiles=_json_list(row["profiles"]))

    def sources(self, memory_id: str) -> tuple[MemorySource, ...]:
        return tuple(self._source(r) for r in self.store.all(
            "SELECT * FROM head_memory_sources WHERE memory_id = ? ORDER BY rowid", (memory_id,)))

    def sources_of(self, memory_ids: list[str]) -> dict[str, tuple[MemorySource, ...]]:
        ids = list(dict.fromkeys(memory_ids))
        out: dict[str, list[MemorySource]] = {i: [] for i in ids}
        for start in range(0, len(ids), 500):
            chunk = ids[start:start + 500]
            for r in self.store.all(f"SELECT * FROM head_memory_sources WHERE memory_id IN ({','.join('?' * len(chunk))}) "
                                    "ORDER BY rowid", chunk):
                out[r["memory_id"]].append(self._source(r))
        return {k: tuple(v) for k, v in out.items()}

    def links(self, memory_id: str) -> tuple[MemoryLink, ...]:
        # 입력창의 연결은 양 끝의 현재 범위를 모두 검사하는 메모월드에서만 보여 준다.
        return tuple(MemoryLink(from_id=r["from_id"], to_id=r["to_id"], relation=r["relation"], note=r["note"])
                     for r in self.store.all("SELECT * FROM head_memory_links WHERE (from_id = ? OR to_id = ?) "
                                             f"AND NOT ({_MANUAL_LINK}) ORDER BY rowid", (memory_id, memory_id)))

    def link(self, from_id: str, to_id: str, relation: str, note: str = "") -> None:
        if relation not in RELATIONS:
            raise ValueError(f"알 수 없는 연결 종류: {relation}")
        with self.store.txn():
            self.store.run("INSERT INTO head_memory_links(from_id, to_id, relation, note) VALUES (?, ?, ?, ?) "
                           "ON CONFLICT(from_id, to_id, relation) DO UPDATE SET note = excluded.note",
                           (from_id, to_id, relation, note))

    @staticmethod
    def _entry(row: Any) -> HistoryEntry:
        return HistoryEntry(memory_id=row["memory_id"], version=int(row["version"]), snapshot=json.loads(row["snapshot"]),
                            run_id=row["run_id"], reason=row["reason"], created_at=row["created_at"])

    def history(self, memory_id: str) -> tuple[HistoryEntry, ...]:
        return tuple(self._entry(r) for r in self.store.all(
            "SELECT * FROM head_memory_history WHERE memory_id = ? ORDER BY ord", (memory_id,)))

    def delete(self, memory_id: str) -> None:
        with self.store.txn():
            self.store.run("DELETE FROM head_memory WHERE id = ?", (memory_id,))

    def touch(self, memory_ids: list[str]) -> None:
        ids = list(dict.fromkeys(memory_ids))
        if not ids:
            return
        with self.store.txn():
            now = self.now()
            for start in range(0, len(ids), 500):
                chunk = ids[start:start + 500]
                self.store.run(f"UPDATE head_memory SET use_count = use_count + 1, last_used_at = ? "
                               f"WHERE id IN ({','.join('?' * len(chunk))})", [now, *chunk])

    def match(self, terms: list[str], *, scores: dict[str, float] | None = None) -> dict[str, int]:
        words = list(dict.fromkeys(t.strip().lower() for t in terms if t and t.strip()))
        hits: dict[str, int] = {}
        for word in words:
            if self.fts and len(word) >= 3:
                # FTS 열 순서는 한 줄·본문·키워드다. 같은 낱말의 조사 유무는 더 좋은 쪽만 센다.
                rows = self.store.all("SELECT m.id, -bm25(head_memory_fts, 2, 1, 4) AS score "
                                      "FROM head_memory_fts f JOIN head_memory m ON m.seq = f.rowid "
                                      "WHERE head_memory_fts MATCH ?", (_fts_phrase(word),))
                if scores is not None:
                    for row in rows:
                        mid = row["id"]
                        scores[mid] = max(scores.get(mid, 0.0), row["score"])
            else:
                pattern = "%" + _escape_like(word) + "%"
                rows = self.store.all("SELECT id FROM head_memory WHERE line LIKE ? ESCAPE '\\' OR body LIKE ? ESCAPE '\\' "
                                      "OR keywords LIKE ? ESCAPE '\\'", (pattern, pattern, pattern))
            for mid in {r["id"] for r in rows}:
                hits[mid] = hits.get(mid, 0) + 1
        return hits

    def runs(self, limit: int) -> list[str]:
        rows = self.store.all("SELECT run_id FROM head_memory_history WHERE run_id LIKE ? ESCAPE '\\' "
                              "GROUP BY run_id ORDER BY MAX(ord) DESC LIMIT ?", (_escape_like(RUN_ID_PREFIX) + "%", int(limit)))
        return [r["run_id"] for r in rows]

    def run_entries(self, run_id: str) -> tuple[HistoryEntry, ...]:
        return tuple(self._entry(r) for r in self.store.all(
            "SELECT * FROM head_memory_history WHERE run_id = ? ORDER BY ord", (run_id,)))

    def restore(self, entry: HistoryEntry, *, unmanaged: Collection[str] = ()) -> bool:
        snap = entry.snapshot
        with self.store.txn():
            if snap is None:
                self.delete(entry.memory_id)
                return True
            current = self.get(entry.memory_id)
            values = {k: snap[k] for k in _ITEM_FIELDS if k in snap and k not in _RESTORE_SKIP}
            # 사라진 주제·프로젝트를 가리키면 되살릴 수 없다(CASCADE로 함께 지워진 것)
            if values.get("topic_id") and self.topic(values["topic_id"]) is None:
                return False
            if values.get("project_id") and self.project(values["project_id"]) is None:
                return False
            original = tuple(MemorySource(s["topic_id"], int(s["seq_from"]), int(s["seq_to"]), tuple(s.get("profiles") or ()))
                             for s in snap.get("sources") or ())
            gone = {s.topic_id for s in original if self.topic(s.topic_id) is None}
            sources, missing = carry_profiles(original, tuple(s for s in original if s.topic_id not in gone))
            if not missing.isdisjoint(unmanaged) and values.get("status") != STATUS_REMOVED:
                if not sources:
                    return False
                # 이미 관리 안의 출처만으로 다시 쓴 본문은 관리 밖의 옛 본문으로 덮지 않는다.
                if current and not any(p in unmanaged for s in self.sources(entry.memory_id) for p in s.profiles):
                    return False
            now = self.now()
            if current is None:
                # 지워진 항목을 되살린다(id는 사진 그대로). 되살린 판의 이력은 snapshot None(다시 되돌리면 없어진다)
                version = int(snap.get("version") or 1) + 1
                cols = list(values) + ["id", "version", "created_at", "updated_at"]
                params = [self._db_value(k, v) for k, v in values.items()] + [
                    entry.memory_id, version, snap.get("created_at") or now, now]
                self.store.run(f"INSERT INTO head_memory({', '.join(cols)}) VALUES ({','.join('?' * len(cols))})", params)
                self._write_sources(entry.memory_id, sources)
                self._history(entry.memory_id, version, None, None, "revert")
                return True
            self.update(entry.memory_id, reason="revert", sources=sources, **values)
            return True

    def trim_history(self, keep_versions: int, keep_runs: int) -> int:
        with self.store.txn():
            removed = self.store.run(
                "DELETE FROM head_memory_history WHERE ord IN (SELECT ord FROM (SELECT ord, ROW_NUMBER() OVER "
                "(PARTITION BY memory_id ORDER BY ord DESC) AS rn FROM head_memory_history) WHERE rn > ?)",
                (max(0, int(keep_versions)),)).rowcount
            keep = self.runs(max(0, int(keep_runs)))
            sql = "UPDATE head_memory_history SET run_id = NULL WHERE run_id LIKE ? ESCAPE '\\'"
            params: list[Any] = [_escape_like(RUN_ID_PREFIX) + "%"]
            if keep:
                sql += f" AND run_id NOT IN ({','.join('?' * len(keep))})"
                params.extend(keep)
            self.store.run(sql, params)
        return int(removed or 0)

    # -- 작업 ---------------------------------------------------------------------------------------------
    @staticmethod
    def _job(row: Any) -> Job:
        return Job(id=row["id"], kind=row["kind"], target=row["target"], state=row["state"], attempts=int(row["attempts"]),
                   error_code=row["error_code"], request_id=row["request_id"], digest=row["digest"],
                   not_before=row["not_before"], result=json.loads(row["result"]) if row["result"] else None,
                   created_at=row["created_at"], updated_at=row["updated_at"])

    def enqueue(self, kind: str, target: str = "", *, not_before: str | None = None, request_id: str | None = None,
                digest: str | None = None, earliest: bool = False) -> Job:
        with self.store.txn():
            now = self.now()
            if request_id is not None:
                existing = self.job_by_request(request_id)
                if existing is not None:
                    return existing
            else:
                row = self.store.one("SELECT * FROM head_jobs WHERE kind = ? AND target = ? AND state = ? AND request_id IS NULL "
                                     "ORDER BY seq LIMIT 1", (kind, target, JOB_QUEUED))
                if row is not None:
                    previous = row["not_before"]
                    if earliest and row["error_code"] is None:
                        due = min(previous, not_before) if previous is not None and not_before is not None else None
                    elif earliest:
                        due = previous  # 새 입력이 앞선 실패의 재시도 간격을 건너뛰지 않는다
                    else:
                        due = max((v for v in (previous, not_before) if v), default=None)
                    if due != previous:
                        self.store.run("UPDATE head_jobs SET not_before = ?, updated_at = ? WHERE id = ?", (due, now, row["id"]))
                    job = self.job(row["id"])
                    assert job is not None
                    return job
            jid = _new_id(JOB_ID_PREFIX)
            self.store.run("INSERT INTO head_jobs(id, kind, target, state, attempts, request_id, digest, not_before, created_at, "
                           "updated_at) VALUES (?, ?, ?, ?, 0, ?, ?, ?, ?, ?)",
                           (jid, kind, target, JOB_QUEUED, request_id, digest, not_before, now, now))
            job = self.job(jid)
            assert job is not None
            return job

    def job(self, job_id: str) -> Job | None:
        row = self.store.one("SELECT * FROM head_jobs WHERE id = ?", (job_id,))
        return self._job(row) if row else None

    def job_by_request(self, request_id: str) -> Job | None:
        row = self.store.one("SELECT * FROM head_jobs WHERE request_id = ?", (request_id,))
        return self._job(row) if row else None

    def claim(self, *, prioritize_summary: Callable[[str], bool] | None = None) -> Job | None:
        with self.store.txn():
            now = self.now()
            ready = "SELECT id, kind, target, seq FROM head_jobs WHERE state = ? AND (not_before IS NULL OR not_before <= ?)"
            row = self.store.one(ready + " ORDER BY seq LIMIT 1", (JOB_QUEUED, now))
            if row is None:
                return None
            if prioritize_summary is not None and row["kind"] == JOB_SUMMARIZE:
                # 관리·복구 작업의 순서는 보존한다. 실행 가능한 연속 정리 작업 안에서만 앞당긴다.
                candidates = self.store.all(ready + " AND seq >= ? ORDER BY seq", (JOB_QUEUED, now, row["seq"]))
                if len(candidates) > 1 and candidates[1]["kind"] == JOB_SUMMARIZE:
                    for candidate in candidates:
                        if candidate["kind"] != JOB_SUMMARIZE:
                            break
                        if prioritize_summary(candidate["target"]):
                            row = candidate
                            break
            self.store.run("UPDATE head_jobs SET state = ?, attempts = attempts + 1, updated_at = ? WHERE id = ?",
                           (JOB_RUNNING, now, row["id"]))
            return self.job(row["id"])

    def _set_job(self, job_id: str, sql: str, params: tuple) -> None:
        with self.store.txn():
            self.store.run(f"UPDATE head_jobs SET {sql}, updated_at = ? WHERE id = ?", (*params, self.now(), job_id))

    def finish(self, job_id: str, result: dict[str, Any] | None = None) -> None:
        self._set_job(job_id, "state = ?, result = ?",
                      (JOB_DONE, json.dumps(result, ensure_ascii=False) if result is not None else None))

    def retry(self, job_id: str, error_code: str, not_before: str) -> None:
        self._set_job(job_id, "state = ?, error_code = ?, not_before = ?", (JOB_QUEUED, error_code, not_before))

    def fail(self, job_id: str, error_code: str) -> None:
        self._set_job(job_id, "state = ?, error_code = ?", (JOB_FAILED, error_code))

    def release(self, job_id: str) -> None:
        with self.store.txn():
            self.store.run("UPDATE head_jobs SET state = ?, attempts = MAX(attempts - 1, 0), updated_at = ? "
                           "WHERE id = ? AND state = ?", (JOB_QUEUED, self.now(), job_id, JOB_RUNNING))

    def requeue_running(self) -> int:
        with self.store.txn():
            return int(self.store.run("UPDATE head_jobs SET state = ?, updated_at = ? WHERE state = ?",
                                      (JOB_QUEUED, self.now(), JOB_RUNNING)).rowcount)

    def requeue_failed(self) -> int:
        with self.store.txn():
            topics = [r["target"] for r in self.store.all(
                "SELECT target FROM head_jobs WHERE kind = ? AND state = ? GROUP BY target ORDER BY MIN(seq)",
                (JOB_SUMMARIZE, JOB_FAILED))]
            self.store.run("DELETE FROM head_jobs WHERE kind IN (?, ?) AND state = ?",
                           (JOB_SUMMARIZE, JOB_CONSOLIDATE, JOB_FAILED))
            for topic_id in topics:
                self.enqueue(JOB_SUMMARIZE, topic_id)
        return len(topics)

    def job_counts(self) -> dict[str, int]:
        counts = {JOB_QUEUED: 0, JOB_RUNNING: 0, JOB_FAILED: 0}
        for r in self.store.all("SELECT state, COUNT(*) AS n FROM head_jobs WHERE state IN (?, ?, ?) GROUP BY state",
                                (JOB_QUEUED, JOB_RUNNING, JOB_FAILED)):
            counts[r["state"]] = int(r["n"])
        return counts

    def trim_jobs(self, before: str) -> int:
        with self.store.txn():
            return int(self.store.run("DELETE FROM head_jobs WHERE state IN (?, ?) AND updated_at < ?",
                                      (JOB_DONE, JOB_FAILED, before)).rowcount)

    # -- 헤드 세션 표시와 연결 --------------------------------------------------------------------------
    @staticmethod
    def _flags(row: Any) -> SessionFlags:
        try:
            recall = json.loads(row["head_recall"]) if row["head_recall"] else {}
        except ValueError:
            recall = {}
        return SessionFlags(topic_session_id=row["id"], topic_id=row["topic_id"], profile=row["profile"],
                            guide_sent_at=row["head_guide_sent_at"], index_sent_at=row["head_index_sent_at"],
                            recall={str(k): int(v) for k, v in recall.items()} if isinstance(recall, dict) else {},
                            turn_no=int(row["head_turn_no"] or 0))

    _FLAG_COLS = "id, topic_id, profile, head_guide_sent_at, head_index_sent_at, head_recall, head_turn_no"

    def protect_session(self, flags: SessionFlags) -> None:
        # 외부 저장소가 분리된 뒤에도 과거 답을 다른 직원에게 다시 보내지 않는다.
        with self.txn():
            for key in ("recall.session." + flags.topic_session_id, "recall.topic." + flags.topic_id):
                self.store.run("INSERT OR IGNORE INTO meta(key,value) VALUES(?, '1')", (key,))

    def protected(self, key: str) -> bool:
        return bool(self.store.scalar("SELECT value FROM meta WHERE key=?", ("recall." + key,)))

    def session_for(self, topic_id: str, profile: str) -> SessionFlags | None:
        row = self.store.one(f"SELECT {self._FLAG_COLS} FROM topic_sessions WHERE topic_id=? AND profile=?",
                             (topic_id, profile))
        return self._flags(row) if row else None

    def session_flags(self, topic_session_id: str) -> SessionFlags | None:
        row = self.store.one(f"SELECT {self._FLAG_COLS} FROM topic_sessions WHERE id = ?", (topic_session_id,))
        return self._flags(row) if row else None

    def head_text_in(self, topic_session_id: str, since: int | None) -> bool:
        """이 세션의 지금 Hermes 세션에 헤드에게만 주는 글이 들어갔다는 기록이 있는가: 안내·목차·기억을 붙인 표시, 개인 자료를 읽은
        표시, 헤드로서 한 답. 첫째는 안내문의 판이 바뀌거나 압축되면 지워지므로 그것만으로는 모른다. `since`는 Hermes 세션을 마지막으로
        바꾼 때의 글 순번이고(바꾼 적이 없으면 None), 지워지지 않는 뒤의 둘은 그 뒤의 것만 지금 세션의 것이다."""
        flags = self.session_flags(topic_session_id)
        if flags is None:
            return False
        if flags.guide_sent_at or flags.index_sent_at or flags.recall or flags.turn_no:
            return True
        if since is None and self.protected("session." + topic_session_id):
            return True
        return self.store.one(
            "SELECT 1 FROM messages m JOIN answer_ratings r ON r.message_id = m.id WHERE m.topic_id = ? AND m.author_profile = ? "
            "AND m.seq > ? AND r.is_head = 1 LIMIT 1", (flags.topic_id, flags.profile, since or 0)) is not None

    def guide_gen(self) -> int:
        raw = self.store.scalar("SELECT value FROM meta WHERE key = ?", (constants.HEAD_GUIDE_GEN_META_KEY,))
        try:
            return int(raw)
        except (TypeError, ValueError):
            return 0

    def reset_guides(self, gen: int) -> int:
        with self.store.txn():
            cleared = self.store.run(
                "UPDATE topic_sessions SET head_guide_sent_at = NULL, head_index_sent_at = NULL, head_recall = NULL, head_turn_no = 0 "
                "WHERE head_guide_sent_at IS NOT NULL OR head_index_sent_at IS NOT NULL OR head_recall IS NOT NULL OR head_turn_no != 0"
            ).rowcount
            self.store.run("INSERT INTO meta(key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value",
                           (constants.HEAD_GUIDE_GEN_META_KEY, str(int(gen))))
        return int(cleared)

    def save_session_flags(self, flags: SessionFlags) -> None:
        with self.store.txn():
            self.store.run("UPDATE topic_sessions SET head_guide_sent_at = ?, head_index_sent_at = ?, head_recall = ?, "
                           "head_turn_no = ? WHERE id = ?",
                           (flags.guide_sent_at, flags.index_sent_at, json.dumps(dict(flags.recall)) if flags.recall else None,
                            int(flags.turn_no), flags.topic_session_id))

    def hermes_session(self, topic_id: str, profile: str) -> str | None:
        """(주제, 직원) 세션의 Hermes 세션 id(읽기 전용). 아직 열지 않았으면 None."""
        value = self.store.scalar("SELECT hermes_session_id FROM topic_sessions WHERE topic_id=? AND profile=?",
                                  (topic_id, profile))
        return value if isinstance(value, str) and value else None

    def head_session(self, profile: str, hermes_session_id: str) -> SessionFlags | None:
        row = self.store.one(f"SELECT {self._FLAG_COLS} FROM topic_sessions WHERE profile = ? AND hermes_session_id = ? "
                             "ORDER BY seq DESC LIMIT 1", (profile, hermes_session_id))
        return self._flags(row) if row else None

    def attachments_of(self, topic_id: str, attachment_ids: list[str]) -> list[dict[str, Any]]:
        """그 주제의 첨부 가운데 id가 맞는 것(`{id, name, mime, size, kind, path}`, 준 순서). 정리된 첨부는 빠진다."""
        rows = []
        for attachment_id in attachment_ids:
            row = self.store.one("SELECT id, name, mime, size, kind, path FROM attachments WHERE id = ? AND topic_id = ?",
                              (attachment_id, topic_id))
            if row is not None:
                rows.append(dict(row))
        return rows

    def secure_input_topic(self, profile: str, session: str, delivery_id: str) -> str | None:
        origin = self.secure_input_origin(profile, session, delivery_id)
        return origin[0] if origin else None

    def grouped_turn(self, delivery_id: str) -> bool:
        return bool(self.store.scalar(
            "SELECT 1 FROM deliveries d JOIN deliveries b ON b.steer_of=d.id AND b.seq<d.seq WHERE d.id=?",
            (delivery_id,)))

    def secure_input_origin(self, profile: str, session: str, delivery_id: str) -> tuple[str, str | None] | None:
        """같은 세션이 여러 주제에 묶였거나 실행 중인 원 전달이 여럿이면 선택하지 않는다. 후속 전달(계약 6절 **후속 답**)도 고르지 않는다."""
        if not profile or not session or not delivery_id:
            return None
        turn = self.store.executing_turn_of(profile, session)
        if turn is None or turn.id != delivery_id or turn.follow_up_of is not None:
            return None
        # 보고·깨우기는 사용자의 과거 글을 기준으로 삼을 수 있다.
        # 원문 자격이 없는 행도 모호성 검사에는 남겨 둔다.
        rows = self.store.all(
            "SELECT s.topic_id, d.id, m.id AS reply, u.id AS source, "
            "CASE WHEN u.written_by='user' AND u.state='completed' AND u.cleared=0 "
            "AND d.head_relay IS NULL AND d.head_wake IS NULL "
            "AND NOT EXISTS (SELECT 1 FROM deliveries b WHERE b.steer_of=d.id AND b.seq<d.seq) "
            "THEN u.text END AS user_text FROM topic_sessions s "
            "LEFT JOIN deliveries d ON d.topic_session=s.id AND d.state='running' AND d.steer_of IS NULL "
            "LEFT JOIN messages u ON u.id=d.message_id AND u.topic_id=s.topic_id "
            "LEFT JOIN messages m ON m.id=d.reply_message_id AND m.topic_id=s.topic_id AND m.delivery_id=d.id "
            "AND m.author_kind='agent' AND m.author_profile=s.profile AND m.state='streaming' "
            "AND d.topic_id=s.topic_id AND d.recipient_profile=s.profile "
            "WHERE s.profile=? AND s.hermes_session_id=? LIMIT 2", (profile, session))
        if len(rows) != 1 or rows[0]["id"] != delivery_id or not rows[0]["reply"] or not rows[0]["source"]:
            return None
        return rows[0]["topic_id"], rows[0]["user_text"]

    def mac_preview_enabled(self) -> bool:
        return self._meta("mac_preview_enabled") in (None, "1")

    def set_mac_preview(self, enabled: bool) -> None:
        self._set_meta("mac_preview_enabled", "1" if enabled else "0")

    def mac_preview_origin(self, profile: str, session: str, topic: str, delivery: str) -> bool:
        origin = self.secure_input_origin(profile, session, delivery)
        return bool(origin and origin[0] == topic and origin[1] is not None and self.store.scalar(
            "SELECT 1 FROM topics t JOIN projects p ON p.id = t.project_id "
            "WHERE t.id=? AND t.secret=0 AND t.archived=0 AND t.origin IS NULL "
            "AND p.customer_channel IS NULL AND p.kind != 'finance'", (topic,)))

    def preview_running(self, topic_id: str, delivery_id: str, profile: str) -> bool:
        return bool(self.store.scalar(
            "SELECT 1 FROM deliveries d JOIN messages m ON m.id = d.reply_message_id "
            "WHERE d.topic_id = ? AND d.id = ? AND d.recipient_profile = ? AND d.state = 'running' "
            "AND d.steer_of IS NULL AND m.topic_id = d.topic_id AND m.delivery_id = d.id "
            "AND m.author_kind = 'agent' AND m.author_profile = d.recipient_profile AND m.state = 'streaming'",
            (topic_id, delivery_id, profile),
        ))

    def preview_head_turn(self, topic_id: str, delivery_id: str, profile: str) -> bool:
        """이 전달이 그 주제에서 `profile`(헤드)이 받은 미리보기 대상 전달(`_PREVIEW_TURN`)인가."""
        return bool(self.store.scalar(
            f"SELECT 1 FROM deliveries WHERE topic_id = ? AND id = ? AND recipient_profile = ? AND {_PREVIEW_TURN}",
            (topic_id, delivery_id, profile),
        ))

    def preview_superseded(self, topic_id: str, delivery_id: str, profile: str) -> bool:
        """이 전달이 밀려났는가: 같은 주제에서 `profile`(헤드)이 뒤에 받은 전달 가운데 하나라도 브라우저 도구를 시작했거나, 그 전달이
        맡긴 위임(상태 무관)의 대상 전달이 시작했다. 앞뒤는 생성 순서(`deliveries.seq`)로 정한다."""
        return bool(self.store.scalar(
            f"SELECT 1 FROM deliveries AS later WHERE topic_id = ? AND recipient_profile = ? AND {_PREVIEW_TURN} "
            "AND seq > (SELECT seq FROM deliveries WHERE id = ?) AND (browser_used = 1 OR EXISTS ("
            "SELECT 1 FROM head_delegations g JOIN deliveries t ON t.id = g.target_delivery_id "
            "WHERE g.origin_delivery_id = later.id AND t.browser_used = 1)) LIMIT 1",
            (topic_id, profile, delivery_id),
        ))

    def preview_browser_used(self, topic_id: str, delivery_id: str, profile: str) -> bool:
        """이 전달(주제·id·받는 프로필이 모두 맞는 행)이 브라우저 도구를 시작한 적이 있는가(`deliveries.browser_used = 1`).
        행이 없으면 거짓이다. 기록은 엔진이 하고(`Engine._on_activity`), 여기서는 읽기만 한다(계약 6절 헤드 브라우저 미리보기)."""
        return bool(self.store.scalar(
            "SELECT 1 FROM deliveries WHERE topic_id = ? AND id = ? AND recipient_profile = ? AND browser_used = 1",
            (topic_id, delivery_id, profile),
        ))

    def answering_turn(self, topic_session_id: str) -> AnsweringTurn | None:
        turn = self.store.executing_turn(topic_session_id)
        if turn is None:
            return None
        msg = self.store.one(f"SELECT {_MSG_COLS} FROM messages WHERE id = ?", (turn.message_id,))
        if msg is None:
            return None
        return AnsweringTurn(delivery_id=turn.id, session_id=turn.topic_session, message=self._conv(msg),
                             relay_id=turn.relay_id, wake_id=turn.wake_id, written_by=msg["written_by"])

    def bound_message(self, delivery_id: str) -> tuple[str, int, str | None] | None:
        # Hermes는 끼워 넣은 글을 받았다고만 알리고 직원이 읽었는지는 알리지 않는다(계약 1.5절 **끼워 넣기**). 그래서 상태를 가리지 않는다.
        row = self.store.one(
            "SELECT m.id, m.seq, m.written_by FROM deliveries d JOIN messages m ON m.id = d.message_id "
            "WHERE d.id = ? AND NOT EXISTS (SELECT 1 FROM deliveries s WHERE s.steer_of = d.id)", (delivery_id,))
        return (row["id"], row["seq"], row["written_by"]) if row is not None else None

    # -- 헤드 저장소(`head_files`) ---------------------------------------------------------------------
    @staticmethod
    def _file(row: Any) -> HeadFile:
        return HeadFile(id=row["id"], name=row["name"], mime=row["mime"], size=int(row["size"]), kind=row["kind"],
                        source=row["source"], origin_topic_id=row["origin_topic_id"],
                        origin_message_id=row["origin_message_id"], attachment_id=row["attachment_id"],
                        created_at=row["created_at"])

    def file_add(self, *, name: str, mime: str, size: int, kind: str, source: str, origin_topic_id: str | None = None,
                 origin_message_id: str | None = None, attachment_id: str | None = None) -> HeadFile:
        """같은 `attachment_id`가 이미 있으면 `sqlite3.IntegrityError`(UNIQUE). 먼저 `file_by_attachment`로 확인한다."""
        fid = new_id("head_file")
        with self.store.txn():
            self.store.run("INSERT INTO head_files(id, name, mime, size, kind, source, origin_topic_id, origin_message_id, "
                           "attachment_id, created_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
                           (fid, name, mime, int(size), kind, source, origin_topic_id, origin_message_id, attachment_id,
                            self.now()))
        got = self.file_get(fid)
        assert got is not None
        return got

    def file_get(self, file_id: str) -> HeadFile | None:
        row = self.store.one("SELECT * FROM head_files WHERE id = ?", (file_id,))
        return self._file(row) if row else None

    def file_by_attachment(self, attachment_id: str) -> HeadFile | None:
        row = self.store.one("SELECT * FROM head_files WHERE attachment_id = ?", (attachment_id,))
        return self._file(row) if row else None

    def files(self, limit: int) -> list[HeadFile]:
        return [self._file(r) for r in self.store.all("SELECT * FROM head_files ORDER BY seq DESC LIMIT ?",
                                                      (max(0, int(limit)),))]

    def files_of_message(self, message_id: str) -> list[HeadFile]:
        return [self._file(r) for r in self.store.all("SELECT * FROM head_files WHERE origin_message_id = ? ORDER BY seq",
                                                      (message_id,))]

    def file_ids(self) -> set[str]:
        return {r["id"] for r in self.store.all("SELECT id FROM head_files")}

    def file_delete(self, file_id: str) -> bool:
        with self.store.txn():
            return self.store.run("DELETE FROM head_files WHERE id = ?", (file_id,)).rowcount > 0

    def file_totals(self) -> tuple[int, int]:
        row = self.store.one("SELECT COUNT(*) AS n, COALESCE(SUM(size), 0) AS b FROM head_files")
        return (int(row["n"]), int(row["b"])) if row else (0, 0)

    # -- 위임 기록(`head_delegations`)과 전달 ------------------------------------------------------------
    @staticmethod
    def _delegation(row: Any) -> Delegation:
        return Delegation(
            id=row["id"], head_profile=row["head_profile"], origin_topic_id=row["origin_topic_id"],
            origin_message_id=row["origin_message_id"], origin_delivery_id=row["origin_delivery_id"],
            origin_session_id=row["origin_session_id"], target_profile=row["target_profile"],
            target_topic_id=row["target_topic_id"], target_message_id=row["target_message_id"],
            target_delivery_id=row["target_delivery_id"], created_topic=bool(row["created_topic"]), digest=row["digest"],
            round=int(row["round"]), state=row["state"], report_delivery_id=row["report_delivery_id"],
            report_attempts=int(row["report_attempts"]), stopped_by_user=bool(row["stopped_by_user"]),
            created_at=row["created_at"], reported_at=row["reported_at"])

    def _delegation_where(self, sql: str, params: tuple) -> Delegation | None:
        row = self.store.one(f"SELECT * FROM head_delegations WHERE {sql} ORDER BY seq LIMIT 1", params)
        return self._delegation(row) if row else None

    def delegation_add(self, *, head_profile: str, origin_topic_id: str, origin_message_id: str, origin_delivery_id: str,
                       origin_session_id: str, target_profile: str, target_topic_id: str, target_message_id: str,
                       target_delivery_id: str, created_topic: bool, digest: str, round: int) -> Delegation:
        # 스스로 트랜잭션을 열지 않는다(부르는 쪽이 글·전달과 한 트랜잭션으로 묶는다)
        did = new_id("delegation")
        self.store.run(
            "INSERT INTO head_delegations(id, head_profile, origin_topic_id, origin_message_id, origin_delivery_id, "
            "origin_session_id, target_profile, target_topic_id, target_message_id, target_delivery_id, created_topic, digest, "
            "round, state, report_attempts, stopped_by_user, created_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 0, 0, ?)",
            (did, head_profile, origin_topic_id, origin_message_id, origin_delivery_id, origin_session_id, target_profile,
             target_topic_id, target_message_id, target_delivery_id, int(bool(created_topic)), digest, int(round),
             DELEGATION_SENT, self.now()))
        got = self.delegation(did)
        assert got is not None
        self._delegation_status(got)
        return got

    def delegation(self, delegation_id: str) -> Delegation | None:
        return self._delegation_where("id = ?", (delegation_id,))

    def delegation_by_target(self, target_delivery_id: str) -> Delegation | None:
        return self._delegation_where("target_delivery_id = ?", (target_delivery_id,))

    def delegation_by_report(self, report_delivery_id: str) -> Delegation | None:
        return self._delegation_where("report_delivery_id = ?", (report_delivery_id,))

    def delegation_same(self, origin_delivery_id: str, digest: str) -> Delegation | None:
        return self._delegation_where("origin_delivery_id = ? AND digest = ?", (origin_delivery_id, digest))

    def finance_delegation(self, profile: str, session: str) -> Delegation | None:
        """전송 본문을 권한으로 읽지 않는다. 현재 실행 중인 전달과 양쪽 원문을 다시 대조한다."""
        turn = self.store.executing_turn_of(profile, session)
        if turn is None or turn.relay_id or turn.wake_id:
            return None
        d = self.delegation_by_target(turn.id)
        if (not d or d.state != DELEGATION_SENT or d.target_profile != profile
                or d.target_message_id != turn.message_id or not self.bound_message(turn.id)
                or self.secure_input_origin(profile, session, turn.id) != (d.target_topic_id, None)):
            return None
        if not self.store.scalar(
                "SELECT 1 FROM deliveries WHERE id=? AND message_id=? AND recipient_profile=? AND topic_id=? "
                "AND topic_session=? AND steer_of IS NULL AND follow_up_of IS NULL "
                "AND head_relay IS NULL AND head_wake IS NULL",
                (d.origin_delivery_id, d.origin_message_id, d.head_profile, d.origin_topic_id, d.origin_session_id)):
            return None
        for mid, topic, recipient, author in ((d.target_message_id, d.target_topic_id, profile, "head"),
                                              (d.origin_message_id, d.origin_topic_id, d.head_profile, "user")):
            msg = self.message(mid)
            if (not msg or msg.topic_id != topic or msg.author_kind != "user" or msg.written_by != author
                    or recipient not in msg.recipients):
                return None
        return d

    def schedule_brief(self, message_id: str) -> str:
        return self.store.scalar(
            "SELECT head_brief FROM messages WHERE id=? AND written_by='head' AND cleared=0", (message_id,), "")

    def replace_schedule_brief(self, message_id: str, before: str, after: str) -> bool:
        return self.store.run(
            "UPDATE messages SET head_brief=? WHERE id=? AND head_brief=? AND written_by='head' AND cleared=0",
            (after, message_id, before)).rowcount == 1

    def delegations_linked(self, delivery_id: str) -> list[tuple[str, Delegation]]:
        sent = self.store.all("SELECT * FROM head_delegations WHERE origin_delivery_id = ? ORDER BY seq", (delivery_id,))
        report = self.store.all("SELECT * FROM head_delegations WHERE report_delivery_id = ? AND state IN (?, ?) ORDER BY seq",
                                (delivery_id, DELEGATION_REPORTING, DELEGATION_REPORTED))
        return [("sent", self._delegation(r)) for r in sent] + [("report", self._delegation(r)) for r in report]

    def delegations_open(self) -> list[Delegation]:
        return [self._delegation(r) for r in self.store.all(
            f"SELECT * FROM head_delegations WHERE state IN ({','.join('?' * len(DELEGATION_OPEN))}) ORDER BY seq",
            DELEGATION_OPEN)]

    def _delegation_status(self, delegation: Delegation | None) -> None:
        if delegation is not None and self.status_changed is not None:
            try:
                self.status_changed(delegation.origin_topic_id)
            except Exception as exc:
                log.warning("위임 상태 기억 갱신 실패: %s", type(exc).__name__)

    def status_sources(self, topic_id: str) -> list[dict[str, Any]]:
        # 승인 원본에서는 상태 선택과 시각만 읽고 요청 본문·명령·도구 인자는 가져오지 않는다.
        approval_from, delegation_from = self._status_removed_through(topic_id) or (0, 0)
        rows = self.store.all(
            "SELECT 'approval' AS kind, p.profile, p.state, p.created_at, p.resolved_at, "
            "CASE WHEN json_valid(p.resolution) THEN json_extract(p.resolution, '$.choice') END AS choice, "
            "p.resolved_by, m.seq, 0 AS stopped, "
            "p.seq AS source_order, COALESCE(p.resolved_at, p.created_at) AS changed_at "
            "FROM pending p JOIN deliveries d ON d.id = p.delivery_id JOIN messages m ON m.id = d.message_id "
            "JOIN topics t ON t.id = p.topic_id AND t.secret = 0 "
            "WHERE p.kind = 'approval' AND p.topic_id = ? AND p.seq > ? AND m.author_kind = 'user' AND m.cleared = 0 "
            "AND d.topic_id = p.topic_id AND m.topic_id = p.topic_id AND p.profile = d.recipient_profile "
            "UNION ALL SELECT 'delegation', g.target_profile, g.state, g.created_at, g.reported_at, "
            "NULL, NULL, m.seq, g.stopped_by_user, g.seq, "
            "CASE WHEN g.stopped_by_user THEN NULL ELSE COALESCE(g.reported_at, report.created_at, g.created_at) END "
            "FROM head_delegations g JOIN messages m ON m.id = g.origin_message_id "
            "JOIN topics t ON t.id = g.origin_topic_id AND t.secret = 0 "
            "JOIN topics target ON target.id = g.target_topic_id AND target.secret = 0 "
            "LEFT JOIN deliveries report ON report.id = g.report_delivery_id "
            "WHERE g.origin_topic_id = ? AND g.seq > ? AND m.topic_id = g.origin_topic_id "
            "AND m.author_kind = 'user' AND m.cleared = 0 "
            "ORDER BY changed_at DESC, source_order DESC", (topic_id, approval_from, topic_id, delegation_from))
        return [dict(row) for row in rows]

    def _status_removed_through(self, topic_id: str) -> tuple[int, int] | None:
        raw = self.store.scalar("SELECT value FROM meta WHERE key = ?", (_STATUS_DELETED_PREFIX + topic_id,))
        try:
            value = json.loads(raw) if raw else None
        except (TypeError, ValueError):
            return None
        if not isinstance(value, list) or len(value) != 2 or any(type(n) is not int or n < 0 for n in value):
            return None
        return value[0], value[1]

    def _remember_status_deletion(self, topic_id: str) -> None:
        boundary = self.store.one("SELECT (SELECT COALESCE(MAX(seq), 0) FROM pending WHERE kind = 'approval' AND topic_id = ?) "
                                  "AS approval, (SELECT COALESCE(MAX(seq), 0) FROM head_delegations WHERE origin_topic_id = ?) "
                                  "AS delegation", (topic_id, topic_id))
        self.store.run("INSERT INTO meta(key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value",
                       (_STATUS_DELETED_PREFIX + topic_id, json.dumps(tuple(boundary))))

    def status_topics(self) -> list[str]:
        rows = self.store.all("SELECT topic_id AS id FROM pending WHERE kind = 'approval' "
                              "UNION SELECT origin_topic_id FROM head_delegations "
                              "UNION SELECT topic_id FROM head_memory WHERE topic_id IS NOT NULL AND id GLOB ?",
                              (STATUS_NOTE_PREFIX + "*",))
        return [row["id"] for row in rows]

    def _erase_status(self, item: MemoryItem) -> bool:
        """범위에서 거둔 내용과 이전 판을 비우고 지운 항목의 판 번호는 보존한다."""
        if not (item.line or item.body or item.keywords or self.sources(item.id)):
            return False
        self.update(item.id, line="", body="", keywords=(), status=STATUS_REMOVED, sources=(),
                    user_confirmed=item.status == STATUS_REMOVED and item.user_confirmed, reason="status_scope")
        self.store.run("DELETE FROM head_memory_history WHERE memory_id = ?", (item.id,))
        self.store.run("DELETE FROM head_memory_links WHERE from_id = ? OR to_id = ?", (item.id, item.id))
        return True

    def _status_history_revoked(self, item: MemoryItem, allowed: Callable[[MemorySource], bool]) -> bool:
        for entry in self.history(item.id):
            refs = (entry.snapshot or {}).get("sources", ())
            if any(not allowed(MemorySource(ref["topic_id"], ref["seq_from"], ref["seq_to"], tuple(ref["profiles"])))
                   for ref in refs):
                return True
        return False

    @contextmanager
    def _status_txn(self) -> Iterator[None]:
        # 원본의 승인·위임 트랜잭션이 열려 있어도 표시 사본만 안전하게 되돌릴 수 있다.
        with self.txn():
            self.store.run("SAVEPOINT head_status_projection")
            try:
                yield
            except BaseException:
                self.store.run("ROLLBACK TO head_status_projection")
                raise
            finally:
                self.store.run("RELEASE head_status_projection")

    def put_status(self, topic_id: str, line: str, body: str, sources: tuple[MemorySource, ...], *,
                   source_allowed: Callable[[MemorySource], bool]) -> bool:
        with self._status_txn():
            topic = self.topic(topic_id)
            prefix = STATUS_NOTE_PREFIX + hashlib.sha256(topic_id.encode()).hexdigest()[:24] + "_"
            rows = self.store.all("SELECT id, CAST(substr(id, ?) AS INTEGER) AS turn FROM head_memory "
                                  "WHERE topic_id = ? AND id GLOB ? ORDER BY turn DESC",
                                  (len(prefix) + 1, topic_id, prefix + "[0-9]*"))
            changed = False
            for row in rows:
                item = self.get(row["id"])
                if item is None:
                    continue
                if topic is None or any(not source_allowed(s) for s in self.sources(item.id)):
                    changed = self._erase_status(item) or changed
                elif self._status_history_revoked(item, source_allowed):
                    self.store.run("DELETE FROM head_memory_history WHERE memory_id = ?", (item.id,))
                    changed = True
            latest = rows[0] if rows else None
            item = self.get(latest["id"]) if latest else None
            if topic is None or any(not source_allowed(s) for s in sources):
                body, sources = "", ()
            if (item is not None and item.status == STATUS_REMOVED and item.user_confirmed
                    and self._status_removed_through(topic_id) is None):
                self._remember_status_deletion(topic_id)
                return changed
            key = _STATUS_RECEIPT_PREFIX + topic_id
            if not body:
                self.store.run("DELETE FROM meta WHERE key = ?", (key,))
                if item is not None and not item.user_confirmed and item.status != STATUS_REMOVED:
                    return self._erase_status(item) or changed
                return changed
            receipt = hashlib.sha256(json.dumps((body, [(s.seq_from, s.profiles) for s in sources]), ensure_ascii=False).encode()).hexdigest()
            previous = self.store.scalar("SELECT value FROM meta WHERE key = ?", (key,))
            if item is not None and item.status == STATUS_ACTIVE:
                if item.user_confirmed and previous == receipt:
                    return changed
                if (item.line, item.body, self.sources(item.id)) == (line, body, sources):
                    return changed
            if item is None or item.user_confirmed:
                turn = int(latest["turn"]) + 1 if latest else 1
                self.add(memory_id=prefix + str(turn), kind=KIND_RECORD, line=line, body=body, topic_id=topic_id,
                         project_id=topic.project_id, sensitive=topic.finance, valid_from=self.now(),
                         gen=constants.HEAD_MEMORY_GEN, sources=sources, reason="status_note")
            else:
                self.update(item.id, line=line, body=body, status=STATUS_ACTIVE, sources=sources, reason="status_note")
            self.store.run("INSERT INTO meta(key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value",
                           (key, receipt))
            return True

    def trim_status_receipts(self) -> None:
        for prefix in (_STATUS_RECEIPT_PREFIX, _STATUS_DELETED_PREFIX):
            self.store.run("DELETE FROM meta WHERE key GLOB ? AND NOT EXISTS (SELECT 1 FROM topics "
                           "WHERE topics.id = substr(meta.key, ?) AND topics.secret = 0)",
                           (prefix + "*", len(prefix) + 1))

    def waiting_on(self, topic_ids: list[str]) -> dict[str, list[dict[str, Any]]]:
        found: dict[str, list[dict[str, Any]]] = {}
        if not topic_ids:
            return found
        for row in self.store.all(
                "SELECT g.id, g.origin_topic_id, g.target_profile, g.target_topic_id, g.target_delivery_id, "
                "target.state = 'failed' AND target.error_code = 'interrupted' AS stopped, "
                "CASE WHEN target.state IN ('queued','running') THEN 'working' "
                "WHEN target.state = 'failed' AND COALESCE(target.error_code, '') <> 'interrupted' THEN 'failed' "
                "ELSE 'reporting' END AS waiting "
                "FROM head_delegations g JOIN deliveries target ON target.id = g.target_delivery_id "
                "LEFT JOIN deliveries report ON report.id = g.report_delivery_id "
                f"WHERE g.state IN ({','.join('?' * len(DELEGATION_OPEN))}) "
                f"AND g.origin_topic_id IN ({','.join('?' * len(topic_ids))}) AND g.target_topic_id <> g.origin_topic_id "
                "AND (target.state IN ('queued','running') OR report.state IN ('queued','running')) ORDER BY g.seq",
                (*DELEGATION_OPEN, *topic_ids)):
            found.setdefault(row["origin_topic_id"], []).append({
                "delegation_id": row["id"], "profile": row["target_profile"], "topic_id": row["target_topic_id"],
                "state": row["waiting"], "delivery_id": row["target_delivery_id"], **({"stopped": True} if row["stopped"] else {})})
        return found

    def delegation_claim(self, delegation_id: str, report_delivery_id: str) -> bool:
        # 비교 후 교체 한 문장. 스스로 트랜잭션을 열지 않는다
        changed = self.store.run("UPDATE head_delegations SET state = ?, report_delivery_id = ? WHERE id = ? AND state = ?",
                                 (DELEGATION_REPORTING, report_delivery_id, delegation_id, DELEGATION_SENT)).rowcount > 0
        if changed:
            self._delegation_status(self.delegation(delegation_id))
        return changed

    def delegation_swap(self, delegation_id: str, expected_report_delivery_id: str, new_report_delivery_id: str, *,
                        auto: bool) -> bool:
        # 비교 후 교체 한 문장. 스스로 트랜잭션을 열지 않는다
        bump = "report_attempts = report_attempts + 1" if auto else "stopped_by_user = 0"
        changed = self.store.run(
            f"UPDATE head_delegations SET report_delivery_id = ?, {bump} WHERE id = ? AND state = ? AND report_delivery_id = ? "
            "AND (SELECT state FROM deliveries WHERE id = ?) = 'failed'",
            (new_report_delivery_id, delegation_id, DELEGATION_REPORTING, expected_report_delivery_id,
             expected_report_delivery_id)).rowcount > 0
        if changed:
            self._delegation_status(self.delegation(delegation_id))
        return changed

    def delegation_stop(self, report_delivery_id: str, stopped: bool = True) -> bool:
        with self.store.txn():
            changed = self.store.run("UPDATE head_delegations SET stopped_by_user = ? WHERE report_delivery_id = ? AND state = ?",
                                     (int(bool(stopped)), report_delivery_id, DELEGATION_REPORTING)).rowcount > 0
            if changed:
                self._delegation_status(self.delegation_by_report(report_delivery_id))
            return changed

    def delegation_reported(self, delegation_id: str) -> bool:
        with self.store.txn():
            changed = self.store.run("UPDATE head_delegations SET state = ?, reported_at = ? WHERE id = ? AND state = ?",
                                     (DELEGATION_REPORTED, self.now(), delegation_id, DELEGATION_REPORTING)).rowcount > 0
            if changed:
                self._delegation_status(self.delegation(delegation_id))
            return changed

    def delegation_skip(self, delegation_id: str) -> bool:
        with self.store.txn():
            changed = self.store.run("UPDATE head_delegations SET state = ? WHERE id = ? AND state IN (?, ?)",
                                     (DELEGATION_SKIPPED, delegation_id, *DELEGATION_OPEN)).rowcount > 0
            if changed:
                self._delegation_status(self.delegation(delegation_id))
            return changed

    def answered_by(self, profile: str, topic_id: str, message_id: str) -> tuple[str, str] | None:
        """그 주제의 그 글에 `profile`이 답한 전달과 세션 id(다시 시도했으면 마지막 것). 그 글을 빌려 쓰는 보고·깨우기·후속 전달은 뺀다."""
        row = self.store.one(
            "SELECT id, topic_session FROM deliveries WHERE recipient_profile = ? AND topic_id = ? AND message_id = ? "
            "AND head_relay IS NULL AND head_wake IS NULL AND follow_up_of IS NULL ORDER BY seq DESC LIMIT 1",
            (profile, topic_id, message_id))
        return (row["id"], row["topic_session"]) if row else None

    def delivery_state(self, delivery_id: str) -> tuple[str, str | None] | None:
        row = self.store.one("SELECT state, error_code FROM deliveries WHERE id = ?", (delivery_id,))
        return (row["state"], row["error_code"]) if row else None

    def reply_of(self, delivery_id: str) -> ReplyInfo | None:
        row = self.store.one(
            "SELECT d.state, d.error_code, m.text, m.activities_truncated, "
            "EXISTS (SELECT 1 FROM message_activities a WHERE a.message_id = m.id AND a.kind = 'tool' "
            "AND a.name IN ('hejo_vault_request', 'hejo_vault_wait')) AS has_vault_activity, "
            "(SELECT COUNT(*) FROM pending p WHERE p.delivery_id = d.id AND p.kind = 'approval' AND p.resolved_by = 'user' "
            "AND json_extract(p.resolution, '$.choice') = 'deny') AS denied, "
            "(SELECT COUNT(*) FROM pending p WHERE p.delivery_id = d.id AND p.resolved_by = 'timeout' "
            "AND NOT EXISTS (SELECT 1 FROM pending again WHERE again.delivery_id = p.delivery_id "  # 다시 시작한 뒤 다시 물은 것
            "AND again.hermes_request_id = p.hermes_request_id AND again.seq > p.seq)) AS timed_out "
            f"FROM deliveries d LEFT JOIN messages m ON m.id = d.reply_message_id WHERE d.id = ? AND {_open_topic('d.topic_id')}",
            (delivery_id,))
        if row is None or row["state"] not in ("done", "failed"):
            return None
        return ReplyInfo(state=row["state"], text=row["text"] or "", error_code=row["error_code"],
                         has_vault_activity=bool(row["has_vault_activity"]),
                         activities_truncated=bool(row["activities_truncated"]),
                         denied=int(row["denied"]), timed_out=int(row["timed_out"]))

    def waits(self, topic_ids: Iterable[str]) -> list[PendingWait]:
        wanted = set(topic_ids)
        return [PendingWait(topic_id=r["topic_id"], profile=r["profile"], kind=r["kind"], since=r["since"])
                for r in self.store.all("SELECT topic_id, profile, kind, MIN(created_at) AS since FROM pending "
                                        "WHERE state = 'pending' GROUP BY topic_id, profile, kind ORDER BY since, MIN(seq)")
                if r["topic_id"] in wanted]

    # -- 먼저 말 걸기(`head_reminders`, `meta.head_proactive`·`head_wake_*`, V7.8) ----------------------------------
    # 다시 볼 날짜의 유일한 원본은 `head_reminders`다. 시각은 모두 UTC `…Z` 문자열이라 글자 비교가 시간 비교다.
    def _meta(self, key: str) -> str | None:
        return self.store.scalar("SELECT value FROM meta WHERE key = ?", (key,))

    def _set_meta(self, key: str, value: str | None) -> None:
        with self.store.txn():
            if value is None:
                self.store.run("DELETE FROM meta WHERE key = ?", (key,))
            else:
                self.store.run("INSERT INTO meta(key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value",
                               (key, value))

    def _meta_json(self, key: str) -> dict:
        raw = self._meta(key)
        try:
            data = json.loads(raw) if raw else {}
        except ValueError:
            return {}
        return data if isinstance(data, dict) else {}

    @staticmethod
    def _reminder(row: Any, item: MemoryItem | None = None) -> Reminder:
        return Reminder(memory_id=row["memory_id"], due_at=row["due_at"], state=row["state"], requested=bool(row["requested"]),
                        attempts=int(row["attempts"]), wake_id=row["wake_id"], sent_at=row["sent_at"], item=item)

    def _with_items(self, rows: list[Any]) -> list[Reminder]:
        ids = [r["memory_id"] for r in rows]
        items: dict[str, MemoryItem] = {}
        for start in range(0, len(ids), 500):
            chunk = ids[start:start + 500]
            for r in self.store.all(f"SELECT * FROM head_memory WHERE id IN ({','.join('?' * len(chunk))})", chunk):
                items[r["id"]] = self._item(r)
        return [self._reminder(r, items.get(r["memory_id"])) for r in rows]

    def proactive_settings(self) -> ProactiveSettings:
        data = self._meta_json(constants.HEAD_PROACTIVE_META_KEY)
        return ProactiveSettings(
            revision=int(data.get("revision", 0)), enabled=bool(data.get("enabled", True)),
            daily_limit=int(data.get("daily_limit", constants.HEAD_WAKE_DAILY_LIMIT_DEFAULT)),
            quiet_start=str(data.get("quiet_start", constants.HEAD_QUIET_START_DEFAULT)),
            quiet_end=str(data.get("quiet_end", constants.HEAD_QUIET_END_DEFAULT)))

    def save_proactive_settings(self, revision: int, **changes: Any) -> ProactiveSettings:
        unknown = [k for k in changes if k not in _PROACTIVE_KEYS]
        if unknown:
            raise ValueError(f"알 수 없는 설정: {', '.join(sorted(unknown))}")
        with self.txn():
            old = self.proactive_settings()
            if revision != old.revision:
                raise errors.revision_conflict(old.revision)
            new = ProactiveSettings(**{**asdict(old), **changes, "revision": old.revision + 1})
            self._set_meta(constants.HEAD_PROACTIVE_META_KEY, json.dumps(asdict(new), ensure_ascii=False))
        return new

    def reminder_set(self, memory_id: str, due_at: str, requested: bool) -> None:
        with self.store.txn():
            row = self.store.one("SELECT kind, status FROM head_memory WHERE id = ?", (memory_id,))
            if row is None or row["status"] == STATUS_REMOVED:
                raise ValueError(f"없는 기억 항목: {memory_id}")
            if row["kind"] not in REMINDABLE_KINDS:
                raise ValueError(f"다시 볼 날짜를 붙일 수 없는 종류: {row['kind']}")
            now = self.now()
            self.store.run(
                "INSERT INTO head_reminders(memory_id, due_at, state, requested, attempts, wake_id, sent_at, created_at, updated_at) "
                "VALUES (?, ?, ?, ?, 0, NULL, NULL, ?, ?) ON CONFLICT(memory_id) DO UPDATE SET due_at = excluded.due_at, "
                "state = excluded.state, requested = excluded.requested, attempts = 0, wake_id = NULL, sent_at = NULL, "
                "updated_at = excluded.updated_at",
                (memory_id, due_at, REMIND_PENDING, int(bool(requested)), now, now))
            # 날짜를 정한 항목은 사용자 확인 항목이 된다. 본문이 바뀐 것이 아니므로 판 번호·이력·updated_at은 그대로다
            self.store.run("UPDATE head_memory SET user_confirmed = 1 WHERE id = ? AND user_confirmed = 0", (memory_id,))

    def reminder_clear(self, memory_id: str) -> bool:
        with self.store.txn():
            return self.store.run("DELETE FROM head_reminders WHERE memory_id = ?", (memory_id,)).rowcount > 0

    def reminder_of(self, memory_id: str) -> Reminder | None:
        row = self.store.one(f"SELECT {_REMIND_COLS} FROM head_reminders r WHERE r.memory_id = ?", (memory_id,))
        return self._reminder(row) if row else None

    def remind_dates(self, memory_ids: list[str]) -> dict[str, str]:
        ids = list(dict.fromkeys(memory_ids))
        out: dict[str, str] = {}
        for start in range(0, len(ids), 500):
            chunk = ids[start:start + 500]
            for r in self.store.all(f"SELECT memory_id, due_at FROM head_reminders WHERE state = ? "
                                    f"AND memory_id IN ({','.join('?' * len(chunk))})", [REMIND_PENDING, *chunk]):
                out[r["memory_id"]] = r["due_at"]
        return out

    def reminders_due(self, now: str, requested_only: bool, after: tuple | None, limit: int) -> list[Reminder]:
        where = ["r.state = ?", "r.due_at <= ?", f"m.status IN ({','.join('?' * len(CURRENT_STATUSES))})"]
        params: list[Any] = [REMIND_PENDING, now, *CURRENT_STATUSES]
        if requested_only:
            where.append("r.requested != 0")
        if after is not None:
            where.append(f"({_REMIND_KEY}, r.due_at, r.memory_id) > (?, ?, ?)")
            params.extend([int(after[0]), after[1], after[2]])
        rows = self.store.all(f"SELECT {_REMIND_COLS} FROM head_reminders r JOIN head_memory m ON m.id = r.memory_id "
                              f"WHERE {' AND '.join(where)} ORDER BY {_REMIND_KEY}, r.due_at, r.memory_id LIMIT ?",
                              [*params, max(0, int(limit))])
        return self._with_items(rows)

    def wake_claim(self, wake_id: str, memory_ids: list[str], counted: bool, day: str) -> None:
        ids = list(dict.fromkeys(memory_ids))
        with self.store.txn():
            now = self.now()
            for start in range(0, len(ids), 500):
                chunk = ids[start:start + 500]
                self.store.run(f"UPDATE head_reminders SET state = ?, wake_id = ?, updated_at = ? WHERE state = ? "
                               f"AND memory_id IN ({','.join('?' * len(chunk))})",
                               [REMIND_SENDING, wake_id, now, REMIND_PENDING, *chunk])
            if counted:
                data = self._meta_json(constants.HEAD_WAKE_DAY_META_KEY)
                count = int(data.get("count", 0)) + 1 if data.get("date") == day else 1
                self._set_meta(constants.HEAD_WAKE_DAY_META_KEY, json.dumps({"date": day, "count": count}))

    def wake_release(self, wake_id: str, now: str, retry_at: str) -> None:
        """제출 전에 무효가 된 묶음만 풀어 다음에 새 범위로 고른다. 항목별 시도 횟수는 그대로 둔다."""
        with self.store.txn():
            released = self.store.run(
                "UPDATE head_reminders SET state = ?, wake_id = NULL, updated_at = ? WHERE state = ? AND wake_id = ?",
                (REMIND_PENDING, now, REMIND_SENDING, wake_id))
            if released.rowcount:
                self.set_wake_retry_at(retry_at)

    def wake_items(self, wake_id: str) -> list[Reminder]:
        rows = self.store.all(f"SELECT {_REMIND_COLS} FROM head_reminders r WHERE r.state = ? AND r.wake_id = ? "
                              f"ORDER BY {_REMIND_KEY}, r.due_at, r.memory_id", (REMIND_SENDING, wake_id))
        return self._with_items(rows)

    def wakes_sending(self) -> list[str]:
        return [r["wake_id"] for r in self.store.all(
            "SELECT wake_id FROM head_reminders WHERE state = ? AND wake_id IS NOT NULL GROUP BY wake_id "
            "ORDER BY MIN(updated_at), wake_id", (REMIND_SENDING,))]

    def wake_settle(self, wake_id: str, now: str, max_attempts: int, retry_at: str) -> str:
        with self.store.txn():
            if not self.store.scalar("SELECT 1 FROM head_reminders WHERE state = ? AND wake_id = ? LIMIT 1",
                                     (REMIND_SENDING, wake_id)):
                return SETTLE_NONE
            state = self.store.scalar("SELECT state FROM deliveries WHERE head_wake = ? ORDER BY seq DESC LIMIT 1", (wake_id,))
            if state in ("queued", "running"):
                return SETTLE_LIVE
            if state == "done":
                self.store.run("UPDATE head_reminders SET state = ?, sent_at = ?, updated_at = ? WHERE state = ? AND wake_id = ?",
                               (REMIND_SENT, now, now, REMIND_SENDING, wake_id))
                self._set_meta(constants.HEAD_WAKE_RETRY_META_KEY, None)
                return SETTLE_SENT
            # 실패했거나 전달이 없다. 부탁한 알림은 닫지 않는다(한도에 닿으면 정해진 글로 알린다). 오른쪽 식의 attempts는 바꾸기 전 값이다
            self.store.run(
                "UPDATE head_reminders SET attempts = attempts + 1, "
                "state = CASE WHEN requested = 0 AND attempts + 1 >= ? THEN ? ELSE ? END, "
                "wake_id = CASE WHEN requested = 0 AND attempts + 1 >= ? THEN wake_id ELSE NULL END, updated_at = ? "
                "WHERE state = ? AND wake_id = ?",
                (int(max_attempts), REMIND_FAILED, REMIND_PENDING, int(max_attempts), now, REMIND_SENDING, wake_id))
            self._set_meta(constants.HEAD_WAKE_RETRY_META_KEY, retry_at)
            return SETTLE_RETRY

    def wake_active(self) -> bool:
        return bool(self.store.scalar(
            "SELECT 1 FROM deliveries WHERE head_wake IS NOT NULL AND state IN ('queued', 'running') LIMIT 1"))

    def wake_turn(self, profile: str, hermes_session_id: str) -> bool:
        if not profile or not hermes_session_id:
            return False
        if self.store.scalar(
                "SELECT 1 FROM deliveries d JOIN topic_sessions s ON s.id = d.topic_session "
                "WHERE d.state = 'running' AND d.head_wake IS NOT NULL AND d.recipient_profile = ? "
                "AND s.profile = d.recipient_profile AND d.topic_id = s.topic_id AND s.hermes_session_id = ? LIMIT 1",
                (profile, hermes_session_id)):
            return True
        turn = self.store.executing_turn_of(profile, hermes_session_id)  # 깨우기 턴 바로 뒤의 후속 차례도 같은 제한을 받는다
        return turn is not None and turn.wake_id is not None

    def wake_day(self, day: str) -> int:
        data = self._meta_json(constants.HEAD_WAKE_DAY_META_KEY)
        try:
            return int(data.get("count", 0)) if data.get("date") == day else 0
        except (TypeError, ValueError):
            return 0

    def wake_retry_at(self) -> str | None:
        return self._meta(constants.HEAD_WAKE_RETRY_META_KEY) or None

    def set_wake_retry_at(self, value: str | None) -> None:
        self._set_meta(constants.HEAD_WAKE_RETRY_META_KEY, value)

    def _handoff_source_visible(self, source: MemorySource, scope: ScopeP) -> bool:
        messages = self.source_messages(source, text=False)
        if not messages:
            return False
        # 같은 대화의 같은 발신·수신 조합은 한 번만 검사한다. 긴 주제의 세션 조회를 글마다 반복하지 않는다.
        participants = {(m.author_kind, m.author_profile, m.recipients): m for m in messages}
        return all(scope.in_scope(m) for m in participants.values())

    def continuity_refs(self, topic: str, last: int, *, scope: ScopeP, ancestors=(), included=None) -> str:
        """같은 관제실의 원출처를 매번 다시 확인하고 전체 이력에 한 번만 분량 제한을 적용한다."""
        parts = [f"작업 기록 1–{last}번." if last else "이전 작업 기록이 없습니다."]
        details = {label: {} for label in _HANDOFF_LABELS.values()}
        self._collect_handoff(topic, last, scope, details, "")
        for previous, cutoff, flight in ancestors:
            if all(len(entries) >= 3 for entries in details.values()):
                break
            self._collect_handoff(previous, cutoff, scope, details, flight + " ")
        for label, entries in details.items():
            if included is not None:
                included.update(entries)
            short = [_handoff_clip(line) for line in entries]
            for (line, refs), display in zip(entries.items(), short):
                if short.count(display) > 1:
                    display = _handoff_clip(line, tail=40)
                parts.append(f"{label} ({refs}) · {display}")
        return "\n".join(parts)

    def _collect_handoff(self, topic, last, scope, details, prefix):
        origin = self.topic(topic)
        if last < 1 or not origin or origin.archived or origin.finance:
            return
        for kind, label in _HANDOFF_LABELS.items():
            if len(details[label]) >= 3:
                continue
            rows = self.store.all(
                "SELECT m.id, m.kind, m.line, m.version FROM head_memory m JOIN head_memory_sources s ON s.memory_id=m.id "
                "WHERE s.topic_id=? AND m.kind=? AND m.status='active' AND m.sensitive=0 "
                "AND (m.topic_id IS NULL OR m.topic_id=?) AND s.seq_to<=? "
                "AND (m.project_id IS NULL OR m.project_id=?) GROUP BY m.id ORDER BY MAX(s.seq_to) DESC,m.seq DESC LIMIT 12",
                (topic, kind, topic, last, origin.project_id))
            for row in rows:
                item = MemoryItem(**dict(row))
                sources = self.sources(item.id)
                if (not sources or len(sources) > 8 or not scope.visible(item, sources)
                        or any(s.topic_id != topic or not 1 <= s.seq_from <= s.seq_to <= last for s in sources)):
                    continue
                # 한 항목의 출처 중 한 곳이라도 지웠거나 범위 밖이면 그 요약도 보여 주지 않는다.
                if not all(self._handoff_source_visible(s, scope) for s in sources):
                    continue
                if line := _handoff_detail(item.line):
                    refs = ", ".join(f"{s.seq_from}–{s.seq_to}번" for s in sources)
                    details[label].setdefault(line, prefix + refs)
                if len(details[label]) == 3:
                    break

        # 요약 범위에 포함되더라도 요약에 빠진 직접 표기는 남긴다. 민감·철회된 출처는 제외한다.
        while last > 0 and any(len(entries) < 3 for entries in details.values()):
            rows = self.store.all(
                f"SELECT {_MSG_COLS} FROM messages WHERE topic_id=? AND seq<=? AND {_DONE_MSG} "
                "AND author_kind='user' AND written_by='user' AND head_route IS NULL AND voice IS NULL "
                "AND attachment_ids IS NULL AND length(text)<=? AND (instr(text,':') OR instr(text,'：')) "
                "AND NOT EXISTS (SELECT 1 FROM head_memory_sources s JOIN head_memory m ON m.id=s.memory_id "
                "WHERE s.topic_id=messages.topic_id AND messages.seq BETWEEN s.seq_from AND s.seq_to "
                "AND (m.sensitive<>0 OR m.status<>'active')) ORDER BY seq DESC LIMIT 16",
                (topic, last, constants.SEND_TEXT_MAX_CHARS))
            if not rows:
                break
            last = rows[-1]["seq"] - 1
            for row in rows:
                if not scope.in_scope(self._conv(row)):
                    continue
                for label, value in _handoff_notes(row["text"]):
                    if len(details[label]) < 3 and (line := _handoff_detail(value)):
                        details[label].setdefault(line, f"{prefix}{row['seq']}번")

    def wake_topic_id(self) -> str | None:
        return self._meta(constants.HEAD_WAKE_TOPIC_META_KEY) or None

    def set_wake_topic_id(self, topic_id: str) -> None:
        self._set_meta(constants.HEAD_WAKE_TOPIC_META_KEY, topic_id)


# 승인된 대화 사본은 기존 HEJO DB 및 연결 기억과 수명·저장 위치가 다르다.
_RECALL_SCHEMA = (
    "CREATE TABLE settings(revision INTEGER NOT NULL, secret BLOB NOT NULL)",
    """CREATE TABLE sources(
        id TEXT PRIMARY KEY, kind TEXT NOT NULL, device TEXT NOT NULL, state TEXT NOT NULL,
        last_success TEXT, model INTEGER NOT NULL, backup INTEGER NOT NULL, generation TEXT NOT NULL,
        owner TEXT NOT NULL)""",
    """CREATE TABLE items(
        id TEXT PRIMARY KEY, source TEXT NOT NULL REFERENCES sources(id) ON DELETE CASCADE,
        conversation TEXT NOT NULL, branch TEXT NOT NULL, role TEXT NOT NULL,
        at TEXT NOT NULL, text TEXT NOT NULL, modified TEXT NOT NULL)""",
    "CREATE INDEX source_time ON items(source, at COLLATE recall_time DESC, id)",
    "CREATE TABLE forgotten(id TEXT PRIMARY KEY)",
    "CREATE TABLE private_sessions(id TEXT PRIMARY KEY)",
)
_RECALL_FIELDS = "id, source, conversation, branch, role, at, text"


def _recall_time(value: str) -> str:
    if not value:
        return ""
    parsed = datetime.fromisoformat(value)
    if parsed.tzinfo is None:
        return parsed.isoformat()
    return parsed.astimezone(timezone.utc).isoformat().replace("+00:00", "Z")


def _opaque(key: bytes, *parts: str) -> str:
    return hmac.digest(key, json.dumps(parts).encode(), "sha256").hex()


def _compare_time(a: str, b: str) -> int:
    # 같은 초의 Z가 소수점보다 뒤에 정렬되는 것을 막는다.
    a, b = a.removesuffix("Z"), b.removesuffix("Z")
    return (a > b) - (a < b)


class RecallStore:
    """등록한 저장 장치의 전용 폴더만 사용한다. 매 작업마다 연결을 열고 닫는다."""

    def __init__(self, root: Path, guard: Callable[[], bool]):
        self.root = root
        self._path = root / "recall.db"
        self._guard = guard
        self._lock = RLock()
        self._closed = False

    def close(self) -> None:
        with self._lock:
            self._closed = True

    def _check(self) -> None:
        if self._closed or not self._guard() or not self.root.is_absolute() or self.root.is_symlink():
            raise errors.db_unavailable()

    @contextmanager
    def _transaction(self, revision: int | None = None, *, create: bool = False,
                     write: bool = False) -> Iterator[sqlite3.Connection]:
        with self._lock:
            try:
                self._check()
                if revision is not None and (type(revision) is not int or revision < 0):
                    raise ValueError
                if create and not self._path.exists() and revision != 0:
                    raise errors.revision_conflict(0)
                if create:
                    self.root.mkdir(mode=0o700, exist_ok=True)
                directory = self.root.lstat()
                if (not stat.S_ISDIR(directory.st_mode) or directory.st_uid != os.getuid()
                        or directory.st_mode & 0o077):
                    raise errors.db_unavailable()
                new = create and not self._path.exists()
                if new:
                    self._check()
                    self._path.touch(mode=0o600, exist_ok=False)
                for suffix in ("", "-journal", "-wal", "-shm"):
                    file = self._path.with_name(self._path.name + suffix)
                    if suffix and not file.exists() and not file.is_symlink():
                        continue
                    info = file.lstat()
                    if (not stat.S_ISREG(info.st_mode) or info.st_nlink != 1
                            or info.st_uid != os.getuid() or info.st_mode & 0o077):
                        raise errors.db_unavailable()
                with closing(sqlite3.connect(self._path.as_uri() + "?mode=rw", uri=True)) as db, db:
                    db.row_factory = sqlite3.Row
                    db.create_collation("recall_time", _compare_time)
                    db.execute("PRAGMA foreign_keys=ON")
                    db.execute("PRAGMA secure_delete=ON")
                    db.execute("PRAGMA temp_store=MEMORY")
                    db.execute("PRAGMA trusted_schema=OFF")
                    db.execute("BEGIN IMMEDIATE" if write else "BEGIN")
                    if new:
                        for statement in _RECALL_SCHEMA:
                            db.execute(statement)
                        db.execute("INSERT INTO settings VALUES(0, ?)", (secrets.token_bytes(32),))
                    settings = db.execute("SELECT revision FROM settings").fetchall()
                    if len(settings) != 1:
                        raise errors.db_unavailable()
                    if revision is not None:
                        current = settings[0][0]
                        if revision != current:
                            raise errors.revision_conflict(current)
                    yield db
                    self._check()
            except (sqlite3.Error, OSError):
                raise errors.db_unavailable() from None

    def status(self) -> dict:
        result = dict(revision=0, storage="ready", sources=[], items=[], backups=[])
        try:
            self._check()
            if not self._path.exists() and not self._path.is_symlink():
                return result
            with self._transaction() as db:
                revision = db.execute("SELECT revision FROM settings").fetchone()[0]
                rows = db.execute("""
                    SELECT s.id, kind, device, state, last_success, model, backup,
                           COUNT(i.id) AS count, MIN(NULLIF(at,'') COLLATE recall_time) AS first,
                           MAX(NULLIF(at,'') COLLATE recall_time) AS last
                    FROM sources s LEFT JOIN items i ON i.source=s.id GROUP BY s.id ORDER BY s.id""")
                sources = [dict(r, model=bool(r["model"]), backup=bool(r["backup"])) for r in rows]
            result.update(revision=revision, sources=sources)
        except (errors.ApiError, OSError):
            result["storage"] = "unavailable"
        return result

    @staticmethod
    def _source(db: sqlite3.Connection, source: str) -> sqlite3.Row:
        row = db.execute("SELECT * FROM sources WHERE id=?", (source,)).fetchone()
        if row is None:
            raise ValueError
        return row

    def authorized(self, profile: str) -> list[str]:
        if not profile:
            return []
        with self._transaction() as db:
            return [r[0] for r in db.execute("SELECT id FROM sources WHERE model=1 AND owner=? ORDER BY id",
                                             (profile,))]

    def configure(self, revision: int, source: str, kind: str, device: str, model: bool, backup: bool,
                  owner: str = "") -> None:
        if (kind not in ("claude_app", "claude_code", "paseo")
                or not all(re.fullmatch(r"[a-zA-Z0-9_-]{1,64}", name) for name in (source, device))
                or type(model) is not bool or type(backup) is not bool):
            raise ValueError
        owner = owner if model else ""
        with self._transaction(revision, create=True, write=True) as db:
            row = db.execute("SELECT * FROM sources WHERE id=?", (source,)).fetchone()
            if row is None:
                db.execute("INSERT INTO sources VALUES(?,?,?,'waiting',NULL,?,?,?,?)",
                           (source, kind, device, model, backup, secrets.token_hex(16), owner))
            elif row["device"] != device or row["kind"] != kind:
                raise ValueError
            else:
                generation = row["generation"] if row["backup"] == backup else secrets.token_hex(16)
                db.execute("UPDATE sources SET model=?, backup=?, generation=?, owner=? WHERE id=?",
                           (model, backup, generation, owner, source))
            db.execute("UPDATE settings SET revision=revision+1")

    @staticmethod
    def _put(db: sqlite3.Connection, item: tuple[str, ...]) -> None:
        if db.execute("SELECT 1 FROM forgotten WHERE id=?", (item[0],)).fetchone():
            return
        previous = db.execute("SELECT * FROM items WHERE id=?", (item[0],)).fetchone()
        if previous is not None:
            if tuple(previous) == item:
                return
            old_time, new_time = previous["modified"], item[-1]
            if (not old_time or not new_time or old_time.endswith("Z") != new_time.endswith("Z")
                    or _compare_time(old_time, new_time) >= 0):
                raise ValueError
        db.execute("INSERT OR REPLACE INTO items VALUES(?,?,?,?,?,?,?,?)", item)

    def ingest(self, revision: int, source: str, device: str, rows: list[dict], now: str) -> None:
        if not rows or not now:
            raise ValueError
        with self._transaction(revision, write=True) as db:
            registered = self._source(db, source)
            if registered["device"] != device:
                raise ValueError
            secret = db.execute("SELECT secret FROM settings").fetchone()[0]
            for row in rows:
                if not row["id"] or not row["conversation"] or row["role"] not in ("user", "assistant", "memory"):
                    raise ValueError
                conversation = _opaque(secret, registered["kind"], source, row["conversation"])
                branch = _opaque(secret, conversation, row["branch"])
                item_id = _opaque(secret, branch, row["id"])
                self._put(db, (item_id, source, conversation, branch, row["role"],
                               _recall_time(row["at"]), mask(row["text"]), _recall_time(row["modified"])))
            db.execute("UPDATE sources SET state='ready', last_success=? WHERE id=?", (_recall_time(now), source))

    def refresh(self, revision: int, source: str | None = None) -> None:
        with self._transaction(revision, write=True) as db:
            if source is not None:
                self._source(db, source)
            db.execute("UPDATE sources SET state='pending' WHERE (? IS NULL OR id=?) AND state!='pending'",
                       (source, source))

    def search(self, query: str, source: str | None = None, limit: int = 30) -> list[dict]:
        if len(query) > 512 or not 1 <= limit <= 100:
            raise ValueError
        with self._transaction() as db:
            if source is not None:
                self._source(db, source)
            return [dict(r) for r in db.execute(
                f"SELECT {_RECALL_FIELDS} FROM items WHERE (? IS NULL OR source=?) "
                "AND text LIKE ? ESCAPE '\\' ORDER BY at COLLATE recall_time DESC, id LIMIT ?",
                (source, source, "%" + _escape_like(query) + "%", limit))]

    def read(self, id: str) -> dict:
        with self._transaction() as db:
            row = db.execute(f"SELECT {_RECALL_FIELDS} FROM items WHERE id=?", (id,)).fetchone()
            if row is None:
                raise ValueError
            return dict(row)

    def export(self, source: str, offset: int = 0, limit: int = 100) -> list[dict]:
        if offset < 0 or not 1 <= limit <= 100:
            raise ValueError
        with self._transaction() as db:
            self._source(db, source)
            return [dict(r) for r in db.execute(
                f"SELECT {_RECALL_FIELDS} FROM items WHERE source=? ORDER BY at COLLATE recall_time, id LIMIT ? OFFSET ?",
                (source, limit, min(offset, 2**63 - 1)))]

    def disconnect(self, revision: int, source: str) -> None:
        with self._transaction(revision, write=True) as db:
            if not db.execute("DELETE FROM sources WHERE id=?", (source,)).rowcount:
                raise ValueError
            db.execute("UPDATE settings SET revision=revision+1")

    def forget(self, revision: int, id: str) -> None:
        with self._transaction(revision, write=True) as db:
            if not db.execute("DELETE FROM items WHERE id=?", (id,)).rowcount:
                raise ValueError
            db.execute("INSERT INTO forgotten VALUES(?)", (id,))
            db.execute("UPDATE settings SET revision=revision+1")

    def mark_private(self, session: str) -> None:
        with self._transaction(write=True) as db:
            db.execute("INSERT OR IGNORE INTO private_sessions VALUES(?)", (session,))

    def is_private(self, session: str) -> bool:
        self._check()
        if not self._path.exists() and not self._path.is_symlink():
            return False
        with self._transaction() as db:
            return db.execute("SELECT 1 FROM private_sessions WHERE id=?", (session,)).fetchone() is not None

    def snapshot(self, revision: int) -> bytes:
        """동일 저장소만 읽을 수 있도록 서명한다. 암호화와 보존은 백업 담당이 맡는다."""
        with self._transaction(revision) as db:
            rows = db.execute("SELECT generation, i.* FROM sources s JOIN items i ON i.source=s.id "
                              "WHERE backup=1 ORDER BY i.id")
            data = json.dumps([tuple(r) for r in rows], ensure_ascii=False).encode()
            key = db.execute("SELECT secret FROM settings").fetchone()[0]
            return hmac.digest(key, b"snapshot-v1" + data, "sha256") + data

    def mail_signal(self) -> tuple[dict, dict] | None:
        """같은 볼륨의 앱이 남긴 짧은 후보 신호만 읽는다. 메일·링크·명령은 받지 않는다."""
        def unique(pairs):
            result = dict(pairs)
            if len(result) != len(pairs):
                raise ValueError
            return result

        def read(directory, name):
            fd = os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=directory)
            with os.fdopen(fd, "rb") as stream:
                info = os.fstat(fd)
                if (not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or info.st_nlink != 1
                        or stat.S_IMODE(info.st_mode) != 0o600 or info.st_size > 2048):
                    raise ValueError
                return json.loads(stream.read(2049).decode(), object_pairs_hook=unique)

        self._check()
        try:
            directory = os.open(self.root, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
            try:
                info = os.fstat(directory)
                if info.st_uid != os.getuid() or stat.S_IMODE(info.st_mode) != 0o700:
                    return None
                lease = read(directory, "cron-request.json")
                event = read(directory, "mail-event.json")
                if lease != read(directory, "cron-request.json"):
                    return None
                self._check()
                return lease, event
            finally:
                os.close(directory)
        except (OSError, ValueError, RecursionError):
            return None

    def verify_snapshot(self, payload: bytes) -> bool:
        with self._transaction() as db:
            key = db.execute("SELECT secret FROM settings").fetchone()[0]
            return hmac.compare_digest(payload[:32], hmac.digest(key, b"snapshot-v1" + payload[32:], "sha256"))

    def restore(self, revision: int, payload: bytes) -> None:
        with self._transaction(revision, write=True) as db:
            key = db.execute("SELECT secret FROM settings").fetchone()[0]
            signature, data = payload[:32], payload[32:]
            if not hmac.compare_digest(signature, hmac.digest(key, b"snapshot-v1" + data, "sha256")):
                raise ValueError
            grants = dict(db.execute("SELECT id, generation FROM sources WHERE backup=1"))
            for generation, *item in json.loads(data):
                if grants.get(item[1]) == generation:
                    self._put(db, tuple(item))
            db.execute("UPDATE settings SET revision=revision+1")
