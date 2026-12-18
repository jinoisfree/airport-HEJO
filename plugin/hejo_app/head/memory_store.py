"""헤드 기억 저장소: 헤드 모듈 가운데 DB에 닿는 유일한 곳(`types.MemoryStoreP` 구현). 표 정의는 `store.py`의 `_HEAD_TABLES`다.

- 쓰기 메서드는 각자 `store.txn()` 하나다(중첩하면 바깥 트랜잭션에 합쳐진다). 예외: `delegation_add`·`delegation_claim`·
  `delegation_swap`은 부르는 쪽 트랜잭션 안에서 불리므로 스스로 열지 않는다(밖에서 불리면 문장 하나가 바로 커밋된다).
- 위임 상태 전환은 조건을 WHERE에 넣은 UPDATE 한 문장이고, 바뀐 행 수로 참/거짓을 돌려준다(비교 후 교체).
- 이력의 `version`은 그 변경으로 생긴 판 번호이고 `snapshot`은 그 변경 **전** 판의 사진이다(새로 만든 항목은 version 1, snapshot None).
"""

from __future__ import annotations

import json
import secrets
from dataclasses import asdict, fields as dc_fields
from typing import Any

from .. import constants, errors
from ..ids import new_id
from ..store import Store
from .types import (
    CURRENT_STATUSES,
    DELEGATION_OPEN,
    DELEGATION_REPORTED,
    DELEGATION_REPORTING,
    DELEGATION_SENT,
    DELEGATION_SKIPPED,
    JOB_DONE,
    JOB_FAILED,
    JOB_QUEUED,
    JOB_RUNNING,
    KINDS,
    RELATIONS,
    STATUSES,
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
    ProjectInfo,
    ReplyInfo,
    SessionFlags,
    TopicInfo,
)

MEMORY_ID_PREFIX = "mem_"
JOB_ID_PREFIX = "hjob_"
RUN_ID_PREFIX = "c_"  # 정리 시간 실행 id의 접두

_ITEM_FIELDS = tuple(f.name for f in dc_fields(MemoryItem))
_FIXED_FIELDS = ("id", "version", "created_at", "updated_at")
_UPDATABLE = tuple(n for n in _ITEM_FIELDS if n not in _FIXED_FIELDS)
# 되돌리기가 사진에서 가져오지 않는 필드(사용 기록은 내용이 아니다)
_RESTORE_SKIP = _FIXED_FIELDS + ("use_count", "last_used_at")
_STATE_FIELDS = tuple(f.name for f in dc_fields(HeadState))

# 끝난 대화 글: 사용자 글 또는 완료된 직원 답, 지워지지 않았고 비어 있지 않은 것
_DONE_MSG = ("cleared = 0 AND text != '' AND (author_kind = 'user' OR (author_kind = 'agent' AND state = 'completed'))")
_MSG_COLS = "id, topic_id, seq, author_kind, author_profile, recipients, text, created_at"
_TOPIC_COLS = ("t.id, t.project_id, t.title, t.flight_no, t.archived, t.last_message_at, "
               "COALESCE(p.kind, 'general') AS pkind")


def _new_id(prefix: str) -> str:
    """`ids.new_id`와 같은 모양(접두 + 임의 12자). ids.py의 접두 목록에 헤드 종류가 없어 여기서 만든다."""
    return prefix + secrets.token_hex(6)


def _escape_like(term: str) -> str:
    return term.replace("\\", "\\\\").replace("%", "\\%").replace("_", "\\_")


def _fts_phrase(term: str) -> str:
    return '"' + term.replace('"', '""') + '"'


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

    # -- 기본 ---------------------------------------------------------------------------------------------
    def now(self) -> str:
        return self.store.now_ts()

    def txn(self) -> Any:
        return self.store.txn()

    # -- 상태 ---------------------------------------------------------------------------------------------
    def state(self) -> HeadState:
        raw = self.store.scalar("SELECT value FROM meta WHERE key = ?", (constants.HEAD_META_KEY,))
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

    # -- 대화 읽기 ----------------------------------------------------------------------------------------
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
        where, params = [], []
        if project_id is not None:
            where.append("t.project_id = ?")
            params.append(project_id)
        if not include_archived:
            where.append("t.archived = 0")
        sql = f"SELECT {_TOPIC_COLS} FROM topics t LEFT JOIN projects p ON p.id = t.project_id"
        if where:
            sql += " WHERE " + " AND ".join(where)
        sql += " ORDER BY t.last_message_at IS NULL, t.last_message_at DESC, t.seq DESC"
        return [self._topic_info(r) for r in self.store.all(sql, params)]

    def topic(self, topic_id: str) -> TopicInfo | None:
        row = self.store.one(f"SELECT {_TOPIC_COLS} FROM topics t LEFT JOIN projects p ON p.id = t.project_id WHERE t.id = ?",
                             (topic_id,))
        return self._topic_info(row) if row else None

    @staticmethod
    def _conv(row: Any) -> ConvMessage:
        return ConvMessage(id=row["id"], topic_id=row["topic_id"], seq=int(row["seq"]), author_kind=row["author_kind"],
                           author_profile=row["author_profile"], recipients=_json_list(row["recipients"]),
                           text=row["text"], created_at=row["created_at"])

    def messages(self, topic_id: str, *, after_seq: int = 0, upto_seq: int | None = None) -> list[ConvMessage]:
        sql = f"SELECT {_MSG_COLS} FROM messages WHERE topic_id = ? AND seq > ? AND {_DONE_MSG}"
        params: list[Any] = [topic_id, after_seq]
        if upto_seq is not None:
            sql += " AND seq <= ?"
            params.append(upto_seq)
        return [self._conv(r) for r in self.store.all(sql + " ORDER BY seq", params)]

    def message(self, message_id: str) -> ConvMessage | None:
        row = self.store.one(f"SELECT {_MSG_COLS} FROM messages WHERE id = ? AND {_DONE_MSG}", (message_id,))
        return self._conv(row) if row else None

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
            created_at=row["created_at"], updated_at=row["updated_at"])

    @staticmethod
    def _db_value(name: str, value: Any) -> Any:
        if name == "keywords":
            return "\n".join(str(k) for k in (value or ()))
        if name in ("sensitive", "user_confirmed"):
            return int(bool(value))
        return value

    def _snapshot(self, item: MemoryItem) -> dict[str, Any]:
        snap = asdict(item)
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
            gen: int = 1, sources: tuple[MemorySource, ...] = (), run_id: str | None = None, reason: str = "") -> MemoryItem:
        if kind not in KINDS:
            raise ValueError(f"알 수 없는 기억 종류: {kind}")
        mid, now = _new_id(MEMORY_ID_PREFIX), self.now()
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
            self._history(memory_id, before.version + 1, self._snapshot(before), run_id, reason)
            sets = [f"{k} = ?" for k in fields] + ["version = ?", "updated_at = ?"]
            params = [self._db_value(k, v) for k, v in fields.items()] + [before.version + 1, self.now(), memory_id]
            self.store.run(f"UPDATE head_memory SET {', '.join(sets)} WHERE id = ?", params)
            if sources is not None:
                self._write_sources(memory_id, sources)
        item = self.get(memory_id)
        assert item is not None
        return item

    def get(self, memory_id: str) -> MemoryItem | None:
        row = self.store.one("SELECT * FROM head_memory WHERE id = ?", (memory_id,))
        return self._item(row) if row else None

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
        return tuple(MemoryLink(from_id=r["from_id"], to_id=r["to_id"], relation=r["relation"], note=r["note"])
                     for r in self.store.all("SELECT * FROM head_memory_links WHERE from_id = ? OR to_id = ? ORDER BY rowid",
                                             (memory_id, memory_id)))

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

    def match(self, terms: list[str]) -> dict[str, int]:
        words = list(dict.fromkeys(t.strip().lower() for t in terms if t and t.strip()))
        hits: dict[str, int] = {}
        for word in words:
            if self.fts and len(word) >= 3:
                rows = self.store.all("SELECT m.id FROM head_memory_fts f JOIN head_memory m ON m.seq = f.rowid "
                                      "WHERE head_memory_fts MATCH ?", (_fts_phrase(word),))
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

    def restore(self, entry: HistoryEntry) -> None:
        snap = entry.snapshot
        with self.store.txn():
            if snap is None:
                self.delete(entry.memory_id)
                return
            current = self.get(entry.memory_id)
            values = {k: snap[k] for k in _ITEM_FIELDS if k in snap and k not in _RESTORE_SKIP}
            # 사라진 주제·프로젝트를 가리키면 되살릴 수 없다(CASCADE로 함께 지워진 것)
            if values.get("topic_id") and self.topic(values["topic_id"]) is None:
                return
            if values.get("project_id") and self.project(values["project_id"]) is None:
                return
            sources = tuple(MemorySource(topic_id=s["topic_id"], seq_from=int(s["seq_from"]), seq_to=int(s["seq_to"]),
                                         profiles=tuple(s.get("profiles") or ()))
                            for s in snap.get("sources") or () if self.topic(s["topic_id"]) is not None)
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
                return
            self.update(entry.memory_id, reason="revert", sources=sources, **values)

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
                digest: str | None = None) -> Job:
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
                    later = max(v for v in (row["not_before"], not_before) if v) if (row["not_before"] or not_before) else None
                    if later != row["not_before"]:
                        self.store.run("UPDATE head_jobs SET not_before = ?, updated_at = ? WHERE id = ?", (later, now, row["id"]))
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

    def claim(self) -> Job | None:
        with self.store.txn():
            now = self.now()
            row = self.store.one("SELECT id FROM head_jobs WHERE state = ? AND (not_before IS NULL OR not_before <= ?) "
                                 "ORDER BY seq LIMIT 1", (JOB_QUEUED, now))
            if row is None:
                return None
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

    def session_flags(self, topic_session_id: str) -> SessionFlags | None:
        row = self.store.one(f"SELECT {self._FLAG_COLS} FROM topic_sessions WHERE id = ?", (topic_session_id,))
        return self._flags(row) if row else None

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

    def preview_running(self, topic_id: str, delivery_id: str, profile: str) -> bool:
        return bool(self.store.scalar(
            "SELECT 1 FROM deliveries d JOIN messages m ON m.id = d.reply_message_id "
            "WHERE d.topic_id = ? AND d.id = ? AND d.recipient_profile = ? AND d.state = 'running' "
            "AND d.steer_of IS NULL AND m.topic_id = d.topic_id AND m.delivery_id = d.id "
            "AND m.author_kind = 'agent' AND m.author_profile = d.recipient_profile AND m.state = 'streaming'",
            (topic_id, delivery_id, profile),
        ))

    def answering_turn(self, topic_session_id: str) -> AnsweringTurn | None:
        row = self.store.one("SELECT id, message_id, topic_session, head_relay FROM deliveries WHERE topic_session = ? "
                             "AND state = 'running' AND steer_of IS NULL ORDER BY seq LIMIT 1", (topic_session_id,))
        if row is None:
            return None
        msg = self.store.one(f"SELECT {_MSG_COLS} FROM messages WHERE id = ?", (row["message_id"],))
        if msg is None:
            return None
        return AnsweringTurn(delivery_id=row["id"], session_id=row["topic_session"], message=self._conv(msg),
                             relay_id=row["head_relay"])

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
        return got

    def delegation(self, delegation_id: str) -> Delegation | None:
        return self._delegation_where("id = ?", (delegation_id,))

    def delegation_by_target(self, target_delivery_id: str) -> Delegation | None:
        return self._delegation_where("target_delivery_id = ?", (target_delivery_id,))

    def delegation_by_report(self, report_delivery_id: str) -> Delegation | None:
        return self._delegation_where("report_delivery_id = ?", (report_delivery_id,))

    def delegation_same(self, origin_delivery_id: str, digest: str) -> Delegation | None:
        return self._delegation_where("origin_delivery_id = ? AND digest = ?", (origin_delivery_id, digest))

    def delegations_linked(self, delivery_id: str) -> list[tuple[str, Delegation]]:
        sent = self.store.all("SELECT * FROM head_delegations WHERE origin_delivery_id = ? ORDER BY seq", (delivery_id,))
        report = self.store.all("SELECT * FROM head_delegations WHERE report_delivery_id = ? AND state IN (?, ?) ORDER BY seq",
                                (delivery_id, DELEGATION_REPORTING, DELEGATION_REPORTED))
        return [("sent", self._delegation(r)) for r in sent] + [("report", self._delegation(r)) for r in report]

    def delegations_open(self) -> list[Delegation]:
        return [self._delegation(r) for r in self.store.all(
            f"SELECT * FROM head_delegations WHERE state IN ({','.join('?' * len(DELEGATION_OPEN))}) ORDER BY seq",
            DELEGATION_OPEN)]

    def delegation_claim(self, delegation_id: str, report_delivery_id: str) -> bool:
        # 비교 후 교체 한 문장. 스스로 트랜잭션을 열지 않는다
        return self.store.run("UPDATE head_delegations SET state = ?, report_delivery_id = ? WHERE id = ? AND state = ?",
                              (DELEGATION_REPORTING, report_delivery_id, delegation_id, DELEGATION_SENT)).rowcount > 0

    def delegation_swap(self, delegation_id: str, expected_report_delivery_id: str, new_report_delivery_id: str, *,
                        auto: bool) -> bool:
        # 비교 후 교체 한 문장. 스스로 트랜잭션을 열지 않는다
        bump = "report_attempts = report_attempts + 1" if auto else "stopped_by_user = 0"
        return self.store.run(
            f"UPDATE head_delegations SET report_delivery_id = ?, {bump} WHERE id = ? AND state = ? AND report_delivery_id = ? "
            "AND (SELECT state FROM deliveries WHERE id = ?) = 'failed'",
            (new_report_delivery_id, delegation_id, DELEGATION_REPORTING, expected_report_delivery_id,
             expected_report_delivery_id)).rowcount > 0

    def delegation_stop(self, report_delivery_id: str, stopped: bool = True) -> bool:
        with self.store.txn():
            return self.store.run("UPDATE head_delegations SET stopped_by_user = ? WHERE report_delivery_id = ? AND state = ?",
                                  (int(bool(stopped)), report_delivery_id, DELEGATION_REPORTING)).rowcount > 0

    def delegation_reported(self, delegation_id: str) -> bool:
        with self.store.txn():
            return self.store.run("UPDATE head_delegations SET state = ?, reported_at = ? WHERE id = ? AND state = ?",
                                  (DELEGATION_REPORTED, self.now(), delegation_id, DELEGATION_REPORTING)).rowcount > 0

    def delegation_skip(self, delegation_id: str) -> bool:
        with self.store.txn():
            return self.store.run("UPDATE head_delegations SET state = ? WHERE id = ? AND state IN (?, ?)",
                                  (DELEGATION_SKIPPED, delegation_id, *DELEGATION_OPEN)).rowcount > 0

    def delivery_state(self, delivery_id: str) -> tuple[str, str | None] | None:
        row = self.store.one("SELECT state, error_code FROM deliveries WHERE id = ?", (delivery_id,))
        return (row["state"], row["error_code"]) if row else None

    def reply_of(self, delivery_id: str) -> ReplyInfo | None:
        row = self.store.one("SELECT d.state, d.error_code, m.text FROM deliveries d "
                             "LEFT JOIN messages m ON m.id = d.reply_message_id WHERE d.id = ?", (delivery_id,))
        if row is None or row["state"] not in ("done", "failed"):
            return None
        return ReplyInfo(state=row["state"], text=row["text"] or "", error_code=row["error_code"])
