"""아티팩트 저장소. `artifact*` 표에 닿는 유일한 모듈이다(표는 `store.py`가 만든다). 계약 5·6·7·10절."""

from __future__ import annotations

import base64
import hashlib
import json
import re
import secrets
import sqlite3
from bisect import bisect_right
from dataclasses import dataclass
from datetime import timedelta
from typing import Any
from zoneinfo import ZoneInfo

from .. import errors, pages, routing
from ..clock import format_ts
from ..constants import (
    ARTIFACT_BATCH_MAX,
    ARTIFACT_COLLECTION_NAME_MAX_CHARS,
    ARTIFACT_DAILY_TIME,
    ARTIFACT_KINDS,
    ARTIFACT_MAX_CHARS,
    ARTIFACT_PREVIEW_CHARS,
    ARTIFACT_SEARCH_MAX_CHARS,
    ARTIFACT_TITLE_MAX_CHARS,
    ARTIFACT_TRASH_DAYS,
    ARTIFACTS_LIMIT_DEFAULT,
    ARTIFACTS_LIMIT_MAX,
)
from ..ids import new_id
from ..natural_schedule import parse_daily
from ..store import Store
from .files import FileBlob

_SORTS = ("recent", "oldest", "title")
_VIEWS = ("unread", "pinned", "daily", "trash")
_ACTIONS = ("open", "pin", "unpin", "trash", "restore", "collect", "uncollect", "dismiss")
_QUERY_KEYS = {"project_id", "topic_id", "kind", "view", "collection_id", "q", "profiles", "sort", "limit", "after"}
_TOPIC_FILTER_MAX = 100       # `topic_id`에 쉼표로 적는 주제 수
_REQUESTS_MAX = 50            # 목록에 싣는 요청 수
_REQUEST_TITLE_CHARS = 60     # 만들기 요청의 제목으로 쓰는 사용자 글 앞부분
_SLUG_MAX_CHARS = 64
_MATCH_BEFORE, _MATCH_AFTER = 40, 80  # 검색 앞뒤 글
_SEOUL = ZoneInfo("Asia/Seoul")

_DAILY_IDS = "(SELECT artifact_id FROM daily_jobs WHERE artifact_id IS NOT NULL)"

# Artifact 한 건을 그리는 데 드는 것을 한 질의로 읽는다(목록의 N+1 방지). 프로젝트가 살아 있으면 지금 이름을 쓴다.
_ARTIFACT_SQL = f"""
SELECT a.*, COALESCE(p.name, a.project_name) AS shown_project, v.note AS note,
  substr(v.content, 1, {ARTIFACT_PREVIEW_CHARS}) AS preview,
  b.name AS file_name, b.mime AS file_mime, b.size AS file_size,
  a.id IN {_DAILY_IDS} AS daily,
  (a.protected OR EXISTS (SELECT 1 FROM meta WHERE key = 'recall.topic.' || a.topic_id)) AS shown_protected,
  (SELECT group_concat(collection_id) FROM (
     SELECT i.collection_id FROM artifact_collection_items i JOIN artifact_collections c ON c.id = i.collection_id
     WHERE i.artifact_id = a.id ORDER BY c.seq)) AS collection_ids
FROM artifacts a
JOIN artifact_versions v ON v.artifact_id = a.id AND v.version = a.version
LEFT JOIN artifact_blobs b ON b.artifact_id = a.id AND b.version = a.version
LEFT JOIN projects p ON p.id = a.project_id
"""

# 다시 시도한 글은 전달이 여럿이다. 후속 전달은 다시 시도할 수 없으므로 실패와 `delivery_id`는 후속 전달을 뺀 마지막 전달로 정하고,
# 그 전달이나 뒤에 이어진 후속 전달이 끝나지 않았으면 작업 중이다(계약 6절 **요청 상태**).
_WORKING = ("EXISTS (SELECT 1 FROM deliveries w WHERE w.topic_id = r.topic_id AND w.message_id = r.message_id AND w.seq >= d.seq "
            "AND w.state IN ('queued', 'running'))")
_REQUEST_SQL = f"""
SELECT r.message_id, r.topic_id, r.mode, r.artifact_id, r.created_at, t.project_id, t.flight_no, p.name AS project_name,
  d.id AS delivery_id, d.recipient_profile, d.state, d.error_code, d.error_message, {_WORKING} AS working,
  COALESCE(a.title, substr(m.text, 1, {_REQUEST_TITLE_CHARS})) AS title
FROM artifact_requests r
JOIN deliveries d ON d.seq = (
  SELECT MAX(seq) FROM deliveries WHERE topic_id = r.topic_id AND message_id = r.message_id AND follow_up_of IS NULL)
JOIN messages m ON m.id = r.message_id
JOIN topics t ON t.id = r.topic_id
JOIN projects p ON p.id = t.project_id
LEFT JOIN artifacts a ON a.id = r.artifact_id
"""

_COLLECTION_SQL = """
SELECT c.id, c.name, c.created_at, (
  SELECT COUNT(*) FROM artifact_collection_items i JOIN artifacts a ON a.id = i.artifact_id
  WHERE i.collection_id = c.id AND a.trashed_at IS NULL) AS count
FROM artifact_collections c
"""


@dataclass(frozen=True)
class NewVersion:
    """답 하나에서 저장할 판 하나."""

    slug: str
    kind: str
    title: str
    note: str
    content: str
    blob: FileBlob | None = None    # kind == "file"이면 필수


@dataclass(frozen=True)
class ArtifactContext:
    """검사를 마친 요청 맥락(계약 6절 **고치기 맥락**)."""

    mode: str                       # create | revise
    artifact_id: str | None = None
    version: int | None = None
    quote: str | None = None


# -- 입력 검사 ------------------------------------------------------------------------------------------------------
def _object(body: Any, allowed: set[str]) -> dict[str, Any]:
    if not isinstance(body, dict):
        raise errors.invalid_request("요청 본문은 JSON 객체여야 합니다.")
    for key in body:
        if key not in allowed:
            raise errors.invalid_request(f"알 수 없는 필드입니다: {key}", key)
    return body


def _line(body: dict[str, Any], key: str, max_chars: int) -> str:
    value = body.get(key)
    text = value.strip() if isinstance(value, str) else ""
    if not 1 <= len(text) <= max_chars:
        raise errors.invalid_request(f"{key}은 1~{max_chars}자여야 합니다.", key)
    return text


def _version(body: dict[str, Any], key: str) -> int:
    value = body.get(key)
    if type(value) is not int or value < 1:
        raise errors.invalid_request(f"{key}에는 1 이상의 정수가 필요합니다.", key)
    return value


def _choice(query: dict[str, str], key: str, allowed: tuple[str, ...]) -> str | None:
    value = query.get(key)
    if value is not None and value not in allowed:
        raise errors.invalid_request(f"{key}는 {', '.join(allowed)} 중 하나여야 합니다.", key)
    return value


def _names(query: dict[str, str], key: str, maximum: int | None = None) -> list[str] | None:
    if key not in query:
        return None
    names = query[key].split(",")
    if not all(names) or (maximum is not None and len(names) > maximum):
        limit = f"{maximum}개 이하의 " if maximum is not None else ""
        raise errors.invalid_request(f"{key}는 쉼표로 나눈 {limit}값이어야 합니다.", key)
    return sorted(set(names))


def _like(term: str) -> str:
    return "%" + term.replace("\\", "\\\\").replace("%", "\\%").replace("_", "\\_") + "%"


def _filters(query: dict[str, str]) -> tuple[str, list[Any], str]:
    """목록의 (WHERE, 매개변수, 커서에 묶는 거르기 값). 검색어가 커서에 그대로 보이지 않게 해시로 묶는다."""
    for key in query:
        if key not in _QUERY_KEYS:
            raise errors.invalid_request(f"알 수 없는 쿼리입니다: {key}", key)
    kind, view = _choice(query, "kind", ARTIFACT_KINDS), _choice(query, "view", _VIEWS)
    topics = _names(query, "topic_id", _TOPIC_FILTER_MAX)
    for key in ("project_id", "collection_id"):
        if query.get(key) == "":
            raise errors.invalid_request(f"{key}가 비어 있습니다.", key)
    q, profiles = query.get("q"), _names(query, "profiles")
    if q is not None and not 1 <= len(q) <= ARTIFACT_SEARCH_MAX_CHARS:
        raise errors.invalid_request(f"q는 1~{ARTIFACT_SEARCH_MAX_CHARS}자여야 합니다.", "q")
    if profiles is not None and q is None:
        raise errors.invalid_request("profiles는 q와 함께만 쓸 수 있습니다.", "profiles")

    where = ["a.trashed_at IS NOT NULL" if view == "trash" else "a.trashed_at IS NULL"]
    params: list[Any] = []
    if view == "unread":
        where.append("a.opened_version < a.version")
    elif view == "pinned":
        where.append("a.pinned = 1")
    elif view == "daily":
        where.append(f"a.id IN {_DAILY_IDS}")
    for key, value in (("project_id", query.get("project_id")), ("kind", kind)):
        if value is not None:
            where.append(f"a.{key} = ?")
            params.append(value)
    if topics is not None:
        where.append("a.topic_id IN (SELECT value FROM json_each(?))")
        params.append(json.dumps(topics))
    if query.get("collection_id") is not None:
        where.append("a.id IN (SELECT artifact_id FROM artifact_collection_items WHERE collection_id = ?)")
        params.append(query["collection_id"])
    if q is not None:
        where.append("(a.title LIKE ? ESCAPE '\\' OR a.flight_code LIKE ? ESCAPE '\\' OR v.content LIKE ? ESCAPE '\\' "
                     "OR a.profile IN (SELECT value FROM json_each(?)))")
        params += [_like(q)] * 3 + [json.dumps(profiles or [])]
    bound = json.dumps([query.get("project_id"), topics, kind, view, query.get("collection_id"), q, profiles])
    return " AND ".join(where), params, hashlib.sha256(bound.encode()).hexdigest()[:16]


# -- 커서(계약 7절). 형식과 만료는 `pages`가 정한다 ----------------------------------------------------------------------
def _mark(row: sqlite3.Row, sort: str) -> tuple[int, str]:
    """기준 항목의 자리: (정수 키, 이름). 이름순은 이름만으로 유일하지 않아 만든 순서를 함께 쓴다."""
    return (row["seq"], row["title"].casefold()) if sort == "title" else (row["updated_ord"], "")


def _rank(mark: tuple[int, str], sort: str) -> tuple[Any, ...]:
    key, title = mark
    return (title, key) if sort == "title" else (-key if sort == "recent" else key,)


def _decode(cursor: str, sort: str, variant: str, epoch: str, now: int) -> tuple[int, str]:
    title = ""
    if sort == "title":  # 기준 항목이 지워지거나 이름이 바뀌어도 이어 가도록 커서가 이름을 담고 있다
        try:
            title = json.loads(base64.b64decode(cursor + "=" * (-len(cursor) % 4), altchars=b"-_", validate=True))["p"]
        except (ValueError, KeyError, TypeError, RecursionError):
            raise errors.invalid_cursor() from None
        if not isinstance(title, str):
            raise errors.invalid_cursor()
    return pages.decode_cursor(cursor, pages.CursorScope("artifacts", title, variant), epoch, now), title


# -- 응답 조각 ------------------------------------------------------------------------------------------------------
def _file(row: sqlite3.Row) -> dict[str, Any] | None:
    if row["file_name"] is None:
        return None
    return {"name": row["file_name"], "mime": row["file_mime"], "size": row["file_size"]}


def _match(content: str, q: str) -> str | None:
    """내용에서 처음 걸린 곳의 앞뒤 글 한 줄(공백은 하나로, 제목 표시 `#`는 뺀다)."""
    found = re.search(re.escape(q), content, re.IGNORECASE)
    if found is None:
        return None

    def plain(text: str) -> str:
        return re.sub(r"\s+", " ", re.sub(r"(?m)^#{1,6}\s+", "", text))

    start, end = found.span()
    around = plain(content[max(0, start - _MATCH_BEFORE):start]), found[0], plain(content[end:end + _MATCH_AFTER])
    return re.sub(r"\s+", " ", "".join(around)).strip()


def _artifact(row: sqlite3.Row, match: str | None = None) -> dict[str, Any]:
    return {
        "id": row["id"], "topic_id": row["topic_id"], "project_id": row["project_id"],
        "project_name": row["shown_project"], "flight_code": row["flight_code"], "profile": row["profile"],
        "slug": row["slug"], "kind": row["kind"], "title": row["title"], "version": row["version"],
        "opened_version": row["opened_version"], "note": row["note"], "preview": row["preview"], "file": _file(row),
        "match": match, "pinned": bool(row["pinned"]), "protected": bool(row["shown_protected"]), "daily": bool(row["daily"]),
        "collection_ids": row["collection_ids"].split(",") if row["collection_ids"] else [],
        "trashed_at": row["trashed_at"], "created_at": row["created_at"], "updated_at": row["updated_at"],
    }


def _request(row: sqlite3.Row) -> dict[str, Any]:
    state = "working" if row["working"] else "failed" if row["state"] == "failed" else "empty"
    error = None
    if state == "failed" and row["error_code"]:
        error = {"code": row["error_code"], "message": row["error_message"] or ""}
    return {
        "message_id": row["message_id"], "topic_id": row["topic_id"], "project_id": row["project_id"],
        "project_name": row["project_name"], "flight_code": routing.flight_code(row["flight_no"]),
        "profile": row["recipient_profile"], "delivery_id": row["delivery_id"], "mode": row["mode"],
        "artifact_id": row["artifact_id"], "title": row["title"], "state": state, "error": error,
        "created_at": row["created_at"],
    }


class ArtifactRepo:
    def __init__(self, store: Store):
        self.store = store

    # -- 경로 응답(계약 5절 모양의 딕셔너리, 오류는 errors.ApiError). `file_preview`는 항상 None으로 두고 api.py가 채운다 --
    def list(self, query: dict[str, str]) -> dict[str, Any]:
        where, params, bound = _filters(query)
        sort = _choice(query, "sort", _SORTS) or "recent"
        limit = pages.parse_limit(query.get("limit"), ARTIFACTS_LIMIT_DEFAULT, ARTIFACTS_LIMIT_MAX)
        now, epoch, variant = int(self.store.clock.now().timestamp()), self.store.epoch, f"{sort}:{bound}"
        anchor = _decode(query["after"], sort, variant, epoch, now) if "after" in query else None

        def rank(row: sqlite3.Row) -> tuple[Any, ...]:
            return _rank(_mark(row, sort), sort)

        rows = self.store.all(
            "SELECT a.seq, a.updated_ord, a.title FROM artifacts a "
            f"JOIN artifact_versions v ON v.artifact_id = a.id AND v.version = a.version WHERE {where}", params)
        rows.sort(key=rank)
        total = len(rows)
        if anchor is not None:
            rows = rows[bisect_right(rows, _rank(anchor, sort), key=rank):]
        items = self._items([r["seq"] for r in rows[:limit]], query.get("q"))
        # 자리 번호로 쪽을 자르고(바이트 상한은 `pages`가 지킨다) 다음 커서만 이 목록의 정렬 값으로 만든다.
        page = pages.build_page(
            self.store, pages.ListSource(range(len(rows)), lambda i: i, descending=False), pages.CursorScope("artifacts", ""),
            limit=limit, before=None, after=None, default_to_end=False, render=lambda i: items[rows[i]["seq"]], now=now,
        )
        after = None
        if page["page"]["after"] is not None:
            key, title = _mark(rows[len(page["items"]) - 1], sort)
            after = pages.encode_cursor(pages.CursorScope("artifacts", title, variant), key, now, epoch)
        return {
            "items": page["items"],
            "page": {"limit": limit, "after": after, "bytes_capped": page["page"]["bytes_capped"]},
            "total": total,
            "counts": self._counts(),
            "collections": [dict(r) for r in self.store.all(_COLLECTION_SQL + "ORDER BY c.seq")],
            "requests": [_request(r) for r in self.store.all(
                _REQUEST_SQL + "WHERE r.dismissed_at IS NULL AND NOT (d.state = 'done' AND EXISTS "
                "(SELECT 1 FROM artifact_versions v WHERE v.message_id = d.reply_message_id)) "
                "ORDER BY r.created_at DESC, r.rowid DESC LIMIT ?", (_REQUESTS_MAX,))],
        }

    def _items(self, seqs: list[int], q: str | None) -> dict[int, dict[str, Any]]:
        chosen = "WHERE a.seq IN (SELECT value FROM json_each(?))"
        matches: dict[int, str | None] = {}
        if q is not None:
            matches = {r["seq"]: _match(r["content"], q) for r in self.store.all(
                "SELECT a.seq, v.content FROM artifacts a JOIN artifact_versions v ON v.artifact_id = a.id "
                f"AND v.version = a.version {chosen}", (json.dumps(seqs),))}
        return {r["seq"]: _artifact(r, matches.get(r["seq"])) for r in self.store.all(_ARTIFACT_SQL + chosen, (json.dumps(seqs),))}

    def _counts(self) -> dict[str, Any]:
        counts: dict[str, Any] = {"all": 0, "unread": 0, "pinned": 0, "daily": 0, "trash": 0, "kinds": dict.fromkeys(ARTIFACT_KINDS, 0)}
        for row in self.store.all(
                "SELECT trashed_at IS NOT NULL AS trashed, kind, COUNT(*) AS n, SUM(opened_version < version) AS unread, "
                f"SUM(pinned) AS pinned, SUM(id IN {_DAILY_IDS}) AS daily FROM artifacts GROUP BY 1, 2"):
            if row["trashed"]:
                counts["trash"] += row["n"]
                continue
            counts["all"] += row["n"]
            counts["kinds"][row["kind"]] = row["n"]
            for key in ("unread", "pinned", "daily"):
                counts[key] += row[key]
        counts["projects"] = [dict(r) for r in self.store.all(
            "SELECT a.project_id, COALESCE(p.name, a.project_name) AS name, COUNT(*) AS count FROM artifacts a "
            "LEFT JOIN projects p ON p.id = a.project_id WHERE a.trashed_at IS NULL GROUP BY 1, 2 "
            "ORDER BY p.seq IS NULL, p.seq, 2")]
        return counts

    def detail(self, artifact_id: str) -> dict[str, Any]:
        row = self.store.one(_ARTIFACT_SQL + "WHERE a.id = ?", (artifact_id,))
        if row is None:
            raise errors.artifact_not_found(artifact_id)
        versions = self.store.all(
            "SELECT v.version, v.origin, v.note, v.message_id, COALESCE(b.size, length(v.content)) AS size, v.created_at "
            "FROM artifact_versions v LEFT JOIN artifact_blobs b ON b.artifact_id = v.artifact_id AND b.version = v.version "
            "WHERE v.artifact_id = ? ORDER BY v.version DESC", (artifact_id,))
        working = self._working(artifact_id)
        return {
            "artifact": _artifact(row), "versions": [dict(v) for v in versions], "latest": self._content(artifact_id, row["version"]),
            "revise_block": self.revise_block(row), "working": _request(working) if working else None,
        }

    def content(self, artifact_id: str, version: int) -> dict[str, Any]:
        self._require(artifact_id, version)
        return self._content(artifact_id, version)

    def _content(self, artifact_id: str, version: int) -> dict[str, Any]:
        row = self.store.one(
            "SELECT v.*, b.name AS file_name, b.mime AS file_mime, b.size AS file_size FROM artifact_versions v "
            "LEFT JOIN artifact_blobs b ON b.artifact_id = v.artifact_id AND b.version = v.version "
            "WHERE v.artifact_id = ? AND v.version = ?", (artifact_id, version))
        return {
            "artifact_id": artifact_id, "version": version, "kind": row["kind"], "content": row["content"], "file": _file(row),
            "file_preview": None, "origin": row["origin"], "note": row["note"], "created_at": row["created_at"],
        }

    def blob(self, artifact_id: str, version: int) -> FileBlob:
        self._require(artifact_id, version)
        row = self.store.one("SELECT name, mime, bytes FROM artifact_blobs WHERE artifact_id = ? AND version = ?", (artifact_id, version))
        if row is None:
            raise errors.invalid_request("파일 종류의 아티팩트가 아닙니다.", "version")
        return FileBlob(name=row["name"], mime=row["mime"], data=row["bytes"])

    def patch(self, artifact_id: str, body: Any) -> dict[str, Any]:
        with self.store.txn():
            row = self._require(artifact_id)
            body = _object(body, {"title", "daily"})
            if not body:
                raise errors.invalid_request("title 또는 daily가 필요합니다.")
            title = _line(body, "title", ARTIFACT_TITLE_MAX_CHARS) if "title" in body else row["title"]
            if "daily" in body and not isinstance(body["daily"], bool):
                raise errors.invalid_request("daily는 true 또는 false여야 합니다.", "daily")
            if row["trashed_at"] is not None:
                raise errors.artifact_unavailable("trashed")
            if "title" in body:
                self.store.run("UPDATE artifacts SET title = ?, title_by_user = 1 WHERE id = ?", (title, artifact_id))
                self._retitle_daily(artifact_id, title)
            if body.get("daily") is True:
                self.check_revise(None, artifact_id, row["version"])
                self._start_daily(row, title)
            elif "daily" in body:
                self.store.run("DELETE FROM daily_jobs WHERE artifact_id = ?", (artifact_id,))
            return self.detail(artifact_id)

    @staticmethod
    def _daily_prompt(artifact_id: str, title: str) -> str:
        return f"아티팩트 새로 만들기 {artifact_id}: {title}"

    def _start_daily(self, row: sqlite3.Row, title: str) -> None:
        if self.store.one("SELECT 1 FROM daily_jobs WHERE artifact_id = ?", (row["id"],)) is not None:
            return
        # 다음 시각 계산은 채팅의 매일 예약과 같은 것을 쓴다(오늘 그 시각이 지났으면 내일).
        first = parse_daily(f"매일 {ARTIFACT_DAILY_TIME} 새로 만들기", self.store.clock.now().astimezone(_SEOUL)).first
        self.store.run(
            "INSERT INTO daily_jobs(id, topic_id, profile, prompt, due, artifact_id) VALUES (?, ?, ?, ?, ?, ?)",
            (secrets.token_hex(5), row["topic_id"], row["profile"], self._daily_prompt(row["id"], title), format_ts(first), row["id"]))

    def _retitle_daily(self, artifact_id: str, title: str) -> None:
        """'예약 목록'에 보이는 글이 지금 제목과 맞게 한다."""
        self.store.run("UPDATE daily_jobs SET prompt = ? WHERE artifact_id = ?", (self._daily_prompt(artifact_id, title), artifact_id))

    def add_version(self, artifact_id: str, body: Any) -> tuple[dict[str, Any], bool]:
        """직접 고침·되돌리기. (ArtifactDetail, 새 판을 만들었는가)."""
        with self.store.txn():
            row = self._require(artifact_id)
            body = _object(body, {"base_version", "content", "revert_to"})
            base = _version(body, "base_version")
            if ("content" in body) == ("revert_to" in body):
                raise errors.invalid_request("content와 revert_to 중 하나만 보내야 합니다.", "content")
            target = _version(body, "revert_to") if "revert_to" in body else None
            content = body.get("content")
            if target is None:
                content = content.replace("\r\n", "\n") if isinstance(content, str) else ""
                if not content.strip() or len(content) > ARTIFACT_MAX_CHARS:
                    raise errors.invalid_request(f"content는 비어 있지 않은 {ARTIFACT_MAX_CHARS}자 이하의 문자열이어야 합니다.", "content")
            if row["trashed_at"] is not None:
                raise errors.artifact_unavailable("trashed")
            if target is None and row["kind"] == "file":
                raise errors.invalid_request("파일 종류의 내용은 직접 고칠 수 없습니다.", "content")
            if base != row["version"]:
                raise errors.artifact_version_conflict(row["version"])
            # 답하는 중인 직원은 지금 고친 내용을 모른 채 새 판을 내고, 그러면 고친 내용이 그 판에 묻힌다
            if self._working(artifact_id) is not None or self.store.one(
                    "SELECT 1 FROM deliveries WHERE topic_id = ? AND recipient_profile = ? AND state = 'running' LIMIT 1",
                    (row["topic_id"], row["profile"])) is not None:
                raise errors.artifact_busy(artifact_id)
            if target is None:
                new = NewVersion(row["slug"], row["kind"], row["title"], "", content)
            else:
                old = self.content(artifact_id, target)
                new = NewVersion(row["slug"], old["kind"], row["title"], f"{target}판으로 되돌림", old["content"],
                                 self.blob(artifact_id, target) if old["kind"] == "file" else None)
            changed = not self._same_as_latest(row, new)
            if changed:
                self._push(row, new, origin="user" if target is None else "revert")
            return self.detail(artifact_id), changed

    def batch(self, body: Any) -> dict[str, Any]:
        body = _object(body, {"action", "ids", "collection_id"})
        action, ids, collection_id = body.get("action"), body.get("ids"), body.get("collection_id")
        if action not in _ACTIONS:
            raise errors.invalid_request(f"action은 {', '.join(_ACTIONS)} 중 하나여야 합니다.", "action")
        if (not isinstance(ids, list) or not 1 <= len(ids) <= ARTIFACT_BATCH_MAX
                or not all(isinstance(i, str) and i for i in ids)):
            raise errors.invalid_request(f"ids는 1~{ARTIFACT_BATCH_MAX}개의 id 배열이어야 합니다.", "ids")
        collecting = action in ("collect", "uncollect")
        if collecting and not (isinstance(collection_id, str) and collection_id):
            raise errors.invalid_request("collection_id가 필요합니다.", "collection_id")
        if not collecting and collection_id is not None:
            raise errors.invalid_request("collection_id는 collect와 uncollect에만 쓸 수 있습니다.", "collection_id")
        with self.store.txn():
            if collecting:
                self._collection(collection_id)
            if action == "dismiss":
                sql = f"{_REQUEST_SQL}WHERE NOT {_WORKING} AND r.message_id IN (SELECT value FROM json_each(?))"
                found = {r["message_id"] for r in self.store.all(sql, (json.dumps(ids),))}
            else:
                found = {r["id"] for r in self.store.all(
                    "SELECT id FROM artifacts WHERE id IN (SELECT value FROM json_each(?))", (json.dumps(ids),))}
            done = [i for i in dict.fromkeys(ids) if i in found]
            for item in done:
                self._apply(action, item, collection_id)
        return {"ids": done}

    def _apply(self, action: str, item: str, collection_id: str | None) -> None:
        run, now = self.store.run, self.store.now_ts()
        if action == "open":
            run("UPDATE artifacts SET opened_version = version WHERE id = ?", (item,))
        elif action in ("pin", "unpin"):
            run("UPDATE artifacts SET pinned = ? WHERE id = ?", (int(action == "pin"), item))
        elif action == "trash":
            run("UPDATE artifacts SET trashed_at = ? WHERE id = ? AND trashed_at IS NULL", (now, item))
        elif action == "restore":
            row = self.row(item)
            if row["trashed_at"] is not None:
                run("UPDATE artifacts SET trashed_at = NULL, slug = ? WHERE id = ?", (self._free_slug(row), item))
        elif action == "collect":
            run("INSERT OR IGNORE INTO artifact_collection_items(collection_id, artifact_id) VALUES (?, ?)", (collection_id, item))
        elif action == "uncollect":
            run("DELETE FROM artifact_collection_items WHERE collection_id = ? AND artifact_id = ?", (collection_id, item))
        else:
            run("UPDATE artifact_requests SET dismissed_at = COALESCE(dismissed_at, ?) WHERE message_id = ?", (now, item))

    def _free_slug(self, row: sqlite3.Row) -> str:
        """되살릴 때 쓸 slug: 같은 주제의 지우지 않은 것과 겹치면 `-2`, `-3`을 붙인다."""
        slug, n = row["slug"], 1
        while self._by_slug(row["topic_id"], slug) is not None:
            n += 1
            slug = f"{row['slug'][:_SLUG_MAX_CHARS - len(str(n)) - 1]}-{n}"
        return slug

    # -- 묶음 ---------------------------------------------------------------------------------------------
    def _collection(self, collection_id: str) -> dict[str, Any]:
        row = self.store.one(_COLLECTION_SQL + "WHERE c.id = ?", (collection_id,))
        if row is None:
            raise errors.collection_not_found(collection_id)
        return dict(row)

    def create_collection(self, body: Any) -> dict[str, Any]:
        name, collection_id = self._collection_name(body), new_id("artifact_collection")
        self.store.run("INSERT INTO artifact_collections(id, name, created_at) VALUES (?, ?, ?)", (collection_id, name, self.store.now_ts()))
        return self._collection(collection_id)

    def rename_collection(self, collection_id: str, body: Any) -> dict[str, Any]:
        self._collection(collection_id)
        self.store.run("UPDATE artifact_collections SET name = ? WHERE id = ?", (self._collection_name(body), collection_id))
        return self._collection(collection_id)

    def delete_collection(self, collection_id: str) -> dict[str, Any]:
        self._collection(collection_id)
        self.store.run("DELETE FROM artifact_collections WHERE id = ?", (collection_id,))
        return {"id": collection_id, "deleted": True}

    @staticmethod
    def _collection_name(body: Any) -> str:
        return _line(_object(body, {"name"}), "name", ARTIFACT_COLLECTION_NAME_MAX_CHARS)

    # -- 답에서 저장(intake) ------------------------------------------------------------------------------
    def record(self, *, topic_id: str, profile: str, message_id: str, items: list[NewVersion]) -> int:
        """한 트랜잭션으로 저장하고 새로 만든 판의 수를 돌려준다. 직원이 쓴 판이므로 `told_version = version`이 된다."""
        made = repeated = 0
        with self.store.txn():
            topic = self.store.one(
                "SELECT t.project_id, t.flight_no, p.name FROM topics t JOIN projects p ON p.id = t.project_id WHERE t.id = ?", (topic_id,))
            if topic is None:
                return 0
            for item in items:
                row = self._by_slug(topic_id, item.slug)
                if row is None:
                    self._create(topic_id, topic, profile, message_id, item)
                elif self._same_as_latest(row, item):
                    self.store.run("INSERT OR IGNORE INTO artifact_repeats(message_id, artifact_id, version) VALUES (?, ?, ?)",
                                   (message_id, row["id"], row["version"]))
                    repeated += 1
                    continue
                else:
                    self._push(row, item, origin="agent", message_id=message_id)
                made += 1
            if made or repeated:
                # 결과가 저장됐거나 이미 있던 판에 이어진 요청은 여기서 닫는다. 그 아티팩트가 나중에 완전히 지워져도 '결과물이 없어요'로 되살아나지 않는다.
                self.store.run(
                    "UPDATE artifact_requests SET dismissed_at = ? WHERE dismissed_at IS NULL AND message_id IN "
                    "(SELECT d.message_id FROM messages m JOIN deliveries d ON d.id = m.delivery_id WHERE m.id = ?)",
                    (self.store.now_ts(), message_id))
        return made

    def _create(self, topic_id: str, topic: sqlite3.Row, profile: str, message_id: str, item: NewVersion) -> None:
        artifact_id, now = new_id("artifact"), self.store.now_ts()
        self.store.run(
            "INSERT INTO artifacts(id, topic_id, project_id, project_name, flight_code, profile, slug, kind, title, "
            "created_at, updated_at, updated_ord) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
            (artifact_id, topic_id, topic["project_id"], topic["name"], routing.flight_code(topic["flight_no"]), profile,
             item.slug, item.kind, item.title, now, now, self.store.next_ord()))
        self._write(artifact_id, 1, item, "agent", message_id, now)

    def _push(self, row: sqlite3.Row, new: NewVersion, *, origin: str, message_id: str | None = None) -> None:
        """다음 판을 만든다. 직원이 쓴 판은 직원이 아는 것으로, 사용자가 만든 판은 사용자가 열어 본 것으로 친다."""
        version, now = row["version"] + 1, self.store.now_ts()
        title = row["title"] if row["title_by_user"] else new.title
        self.store.run(
            f"UPDATE artifacts SET kind = ?, title = ?, version = ?, {'told' if origin == 'agent' else 'opened'}_version = ?, "
            "updated_at = ?, updated_ord = ? WHERE id = ?",
            (new.kind, title, version, version, now, self.store.next_ord(), row["id"]))
        if title != row["title"]:
            self._retitle_daily(row["id"], title)
        self._write(row["id"], version, new, origin, message_id, now)

    def _write(self, artifact_id: str, version: int, new: NewVersion, origin: str, message_id: str | None, now: str) -> None:
        self.store.run(
            "INSERT INTO artifact_versions(artifact_id, version, kind, content, origin, note, message_id, created_at) "
            "VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
            (artifact_id, version, new.kind, "" if new.kind == "file" else new.content, origin, new.note, message_id, now))
        if new.kind == "file":
            self.store.run(
                "INSERT INTO artifact_blobs(artifact_id, version, name, mime, size, bytes) VALUES (?, ?, ?, ?, ?, ?)",
                (artifact_id, version, new.blob.name, new.blob.mime, len(new.blob.data), new.blob.data))

    def _same_as_latest(self, row: sqlite3.Row, new: NewVersion) -> bool:
        if new.kind != row["kind"]:
            return False
        if new.kind == "file":
            return self.blob(row["id"], row["version"]).data == new.blob.data
        return self._content(row["id"], row["version"])["content"] == new.content

    def _by_slug(self, topic_id: str | None, slug: str) -> sqlite3.Row | None:
        return self.store.one("SELECT * FROM artifacts WHERE topic_id = ? AND slug = ? AND trashed_at IS NULL", (topic_id, slug))

    def refs(self, message_id: str) -> list[dict[str, Any]]:
        """`Message.artifacts`: 그 답에서 저장된 판 `{artifact_id, version, slug, kind, title}`, 저장한 순서. 같은 내용을 다시 낸 것은
        이미 있던 판으로 뒤에 붙는다. 없으면 []."""
        found = "SELECT v.artifact_id, v.version, a.slug, v.kind, a.title FROM artifact_versions v JOIN artifacts a ON a.id = v.artifact_id "
        rows = self.store.all(f"{found}WHERE v.message_id = ? ORDER BY v.rowid", (message_id,))
        rows += self.store.all(
            f"{found}JOIN artifact_repeats r ON r.artifact_id = v.artifact_id AND r.version = v.version "
            "WHERE r.message_id = ? ORDER BY r.rowid", (message_id,))
        return [dict(r) for r in rows]

    # -- 요청(service·guide·engine) ------------------------------------------------------------------------
    def check_revise(self, topic_id: str | None, artifact_id: str, version: int) -> sqlite3.Row:
        """고치기를 부탁할 수 있는지 보고 `artifacts` 행을 돌려준다. 없음·없는 판 404, 지움·대화 없음 409 `artifact_unavailable`,
        다른 주제의 것 400, 보관된 주제 409 `topic_archived`, 빠진 직원 422 `not_a_member`. `topic_id`가 None이면 주제 대조를 건너뛴다."""
        row = self._require(artifact_id, version)
        block = self.revise_block(row)
        if block in ("trashed", "topic_deleted"):
            raise errors.artifact_unavailable(block)
        if topic_id is not None and row["topic_id"] != topic_id:
            raise errors.invalid_request("이 주제의 아티팩트가 아닙니다.", "artifact_context")
        if block == "topic_archived":
            raise errors.ApiError(409, "topic_archived", "보관된 주제의 아티팩트는 고치기를 부탁할 수 없습니다.")
        if block == "not_member":
            raise errors.not_a_member("이 아티팩트를 만든 직원이 이 프로젝트의 멤버가 아닙니다.", [row["profile"]])
        return row

    def revise_block(self, row: sqlite3.Row) -> str | None:
        """`ArtifactDetail.revise_block`."""
        if row["trashed_at"] is not None:
            return "trashed"
        topic = self.store.one("SELECT project_id, archived FROM topics WHERE id = ?", (row["topic_id"],))
        if topic is None:
            return "topic_deleted"
        if topic["archived"]:
            return "topic_archived"
        return None if row["profile"] in routing.project_members(self.store, topic["project_id"]) else "not_member"

    def row(self, artifact_id: str) -> sqlite3.Row | None:
        """`artifacts` 행(없으면 None)."""
        return self.store.one("SELECT * FROM artifacts WHERE id = ?", (artifact_id,))

    def _require(self, artifact_id: str, version: int | None = None) -> sqlite3.Row:
        row = self.row(artifact_id)
        if row is None:
            raise errors.artifact_not_found(artifact_id)
        if version is not None and not 1 <= version <= row["version"]:
            raise errors.artifact_version_not_found(artifact_id, version)
        return row

    def _working(self, artifact_id: str) -> sqlite3.Row | None:
        """지금 이 아티팩트를 고치는 중인 요청(없으면 None)."""
        return self.store.one(
            f"{_REQUEST_SQL}WHERE r.artifact_id = ? AND {_WORKING} ORDER BY r.created_at DESC, r.rowid DESC LIMIT 1", (artifact_id,))

    def add_request(self, message_id: str, topic_id: str, context: ArtifactContext) -> None:
        """요청 한 줄. 부르는 쪽의 트랜잭션 안에서 부른다."""
        self.store.run(
            "INSERT INTO artifact_requests(message_id, topic_id, mode, artifact_id, version, quote, created_at) VALUES (?, ?, ?, ?, ?, ?, ?)",
            (message_id, topic_id, context.mode, context.artifact_id, context.version, context.quote, self.store.now_ts()))

    def request(self, message_id: str) -> dict[str, Any] | None:
        """그 메시지의 요청 원문 `{mode, artifact_id, version, quote}`(없으면 None)."""
        row = self.store.one("SELECT mode, artifact_id, version, quote FROM artifact_requests WHERE message_id = ?", (message_id,))
        return dict(row) if row else None

    def text_of(self, artifact_id: str, version: int) -> dict[str, Any] | None:
        """`{artifact_id, slug, title, kind, version, latest: bool, content, file_name: str|None}`. 없으면 None."""
        row = self.store.one(
            "SELECT v.artifact_id, a.slug, a.title, v.kind, v.version, v.version = a.version AS latest, v.content, b.name AS file_name "
            "FROM artifact_versions v JOIN artifacts a ON a.id = v.artifact_id "
            "LEFT JOIN artifact_blobs b ON b.artifact_id = v.artifact_id AND b.version = v.version "
            "WHERE v.artifact_id = ? AND v.version = ?", (artifact_id, version))
        return {**dict(row), "latest": bool(row["latest"])} if row else None

    def untold(self, topic_id: str, profile: str) -> list[dict[str, Any]]:
        """직원이 아직 못 받은, 사용자가 고친 최신 판(9.8절 3번). `text_of`와 같은 모양, 먼저 고친 것부터."""
        rows = self.store.all(
            "SELECT id, version FROM artifacts WHERE topic_id = ? AND profile = ? AND trashed_at IS NULL "
            "AND told_version < version ORDER BY updated_ord", (topic_id, profile))
        return [self.text_of(r["id"], r["version"]) for r in rows]

    def mark_told(self, items: list[tuple[str, int]]) -> None:
        """(아티팩트 id, 판)까지 받은 것으로 적는다. 뒤로 가지 않는다."""
        with self.store.txn():
            for artifact_id, version in items:
                self.store.run("UPDATE artifacts SET told_version = ? WHERE id = ? AND told_version < ?", (version, artifact_id, version))

    # -- 수명 ---------------------------------------------------------------------------------------------
    def purge(self) -> int:
        """지운 지 `ARTIFACT_TRASH_DAYS`일이 지난 것을 완전히 지우고 그 수를 돌려준다."""
        # 대화가 지워진 뒤에도 마지막 이름이 남도록, 프로젝트 이름이 바뀌었으면 사본을 맞춘다(주기마다 불리는 유일한 자리다).
        self.store.run(
            "UPDATE artifacts SET project_name = (SELECT name FROM projects p WHERE p.id = project_id) "
            "WHERE EXISTS (SELECT 1 FROM projects p WHERE p.id = project_id AND p.name <> project_name)")
        cutoff = format_ts(self.store.clock.now() - timedelta(days=ARTIFACT_TRASH_DAYS))
        return self.store.run("DELETE FROM artifacts WHERE trashed_at <= ?", (cutoff,)).rowcount
