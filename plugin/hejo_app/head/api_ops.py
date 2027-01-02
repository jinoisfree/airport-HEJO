"""`/head…`·`/hire-template` 경로의 입력 검증·멱등·응답 모양(계약 6절, `types.py` 맨 아래 "응답 모양").

라우터와 서비스 연결은 통합 코드가 한다. 여기서는 SQL을 쓰지 않고 Hermes를 부르지 않는다
(프로필 존재·역할 겹침 검증과 툴셋 켬/끔은 통합 코드의 몫). 형제 모듈은 생성자 인자로 받는다.
"""

from __future__ import annotations

import hashlib
import json
import re
from typing import Any, Callable

from .. import errors
from ..clock import normalize_ts
from ..constants import (
    HEAD_BODY_MAX_CHARS,
    HEAD_KEYWORD_MAX_CHARS,
    HEAD_KEYWORDS_MAX,
    HEAD_LINE_MAX_CHARS,
    HEAD_MEMORY_GEN,
    HEAD_MEMORY_LIMIT_DEFAULT,
    HEAD_MEMORY_LIMIT_MAX,
    HEAD_REQUEST_ID_MAX_CHARS,
    HEAD_SEARCH_LIMIT_MAX,
    HEAD_TIMEZONE,
    PROFILE_NAME_PATTERN,
)
from .types import (
    CURRENT_STATUSES,
    KINDS,
    OLD_STATUSES,
    REMINDABLE_KINDS,
    STATUS_REMOVED,
    ConsolidatorP,
    FormatError,
    Job,
    MemoryItem,
    MemoryStoreP,
    ModelError,
    ScopeP,
    SearchP,
    WorkerP,
)

_PROFILE_RE = re.compile(PROFILE_NAME_PATTERN)
_DIGITS_RE = re.compile(r"[0-9]+")
_REBUILD_SCOPES = ("all", "topic", "outdated")
_PATCH_FIELDS = ("line", "body", "keywords")

Cleaner = Callable[[Any, Any, Any], "tuple[str, str, tuple[str, ...]] | None"]


# -- 응답 모양 ---------------------------------------------------------------------------------------------------------
def memory_json(item: MemoryItem, remind_at: str | None = None) -> dict:
    """types.py의 Memory 모양. `remind_at`(대기 중인 다시 볼 날짜, V7.8)은 있을 때만 `updated_at` 다음에 넣고 없으면 키를 생략한다."""
    out = {
        "id": item.id, "kind": item.kind, "line": item.line, "body": item.body, "keywords": list(item.keywords),
        "project_id": item.project_id, "topic_id": item.topic_id, "sensitive": bool(item.sensitive), "status": item.status,
        "valid_from": item.valid_from, "valid_to": item.valid_to, "superseded_by": item.superseded_by,
        "user_confirmed": bool(item.user_confirmed), "use_count": int(item.use_count), "last_used_at": item.last_used_at,
        "version": int(item.version), "gen": int(item.gen), "created_at": item.created_at, "updated_at": item.updated_at,
    }
    if remind_at is not None:
        out["remind_at"] = remind_at
    return out


def job_json(job: Job) -> dict:
    return {"id": job.id, "kind": job.kind, "target": job.target, "state": job.state, "attempts": int(job.attempts),
            "error_code": job.error_code, "created_at": job.created_at, "updated_at": job.updated_at}


# -- 본문 검사 ---------------------------------------------------------------------------------------------------------
def _require_object(body: Any) -> dict[str, Any]:
    if not isinstance(body, dict):
        raise errors.invalid_request("요청 본문은 JSON 객체여야 합니다.")
    return body


def _only_fields(body: dict[str, Any], allowed: tuple[str, ...]) -> None:
    for key in body:
        if key not in allowed:
            raise errors.invalid_request(f"알 수 없는 필드입니다: {key}", key)


def _profile_or_empty(value: Any, field: str) -> str:
    """"" 또는 프로필 이름 규칙에 맞는 문자열."""
    if not isinstance(value, str) or (value and not _PROFILE_RE.match(value)):
        raise errors.invalid_request(f"{field}는 빈 문자열 또는 프로필 이름이어야 합니다.", field)
    return value


def _is_int(value: Any) -> bool:
    return isinstance(value, int) and not isinstance(value, bool)


def parse_head_put(body: Any) -> tuple[str, str | None, int]:
    """`PUT /head` 본문 → (profile, memory_profile 또는 None(본문에 없음 = 지금 값 유지), revision)."""
    body = _require_object(body)
    _only_fields(body, ("profile", "revision", "memory_profile"))
    if "profile" not in body:
        raise errors.invalid_request("profile은 빈 문자열 또는 프로필 이름이어야 합니다.", "profile")
    profile = _profile_or_empty(body["profile"], "profile")
    revision = body.get("revision")
    if not _is_int(revision) or revision < 0:
        raise errors.invalid_request("revision은 0 이상의 정수여야 합니다.", "revision")
    memory_profile = _profile_or_empty(body["memory_profile"], "memory_profile") if "memory_profile" in body else None
    return profile, memory_profile, revision


def parse_scope_put(body: Any) -> bool:
    """`PUT /head/scope/{agent_profile}` 본문 `{"managed": bool}`."""
    body = _require_object(body)
    _only_fields(body, ("managed",))
    if not isinstance(body.get("managed"), bool):
        raise errors.invalid_request("managed는 true 또는 false여야 합니다.", "managed")
    return body["managed"]


def parse_hire_template(body: Any) -> str:
    """`PUT /hire-template` 본문 `{"profile": str}`. ""는 미지정(기본 프로필 복제)."""
    body = _require_object(body)
    _only_fields(body, ("profile",))
    if "profile" not in body:
        raise errors.invalid_request("profile은 빈 문자열 또는 프로필 이름이어야 합니다.", "profile")
    return _profile_or_empty(body["profile"], "profile")


def _query_int(query: dict[str, str], key: str, default: int, low: int, high: int | None) -> int:
    raw = query.get(key)
    if raw is None or raw == "":
        return default
    value = None
    if isinstance(raw, str) and _DIGITS_RE.fullmatch(raw):
        try:
            value = int(raw.lstrip("0") or "0")
        except ValueError:  # 파이썬의 십진수 변환 자릿수 한도를 넘은 경우
            pass
    if value is None or value < low or (high is not None and value > high):
        span = f"{low}~{high} 사이의 정수" if high is not None else f"{low} 이상의 정수"
        raise errors.invalid_request(f"{key}는 {span}여야 합니다.", key)
    return value


def _query_text(query: dict[str, str], key: str) -> str | None:
    raw = query.get(key)
    return raw if isinstance(raw, str) and raw != "" else None


def _digest(scope: str, topic_id: str | None) -> str:
    """다시 만들기 본문을 정규화한 값의 sha256(같은 request_id의 본문 비교용)."""
    text = json.dumps({"scope": scope, "topic_id": topic_id}, sort_keys=True, ensure_ascii=False, separators=(",", ":"))
    return hashlib.sha256(text.encode("utf-8")).hexdigest()


# -- 경로 동작 ---------------------------------------------------------------------------------------------------------
class HeadApi:
    def __init__(self, mem: MemoryStoreP, scope: ScopeP, search: SearchP, worker: WorkerP, consolidator: ConsolidatorP,
                 clean: Cleaner):
        self.mem, self.scope, self.search = mem, scope, search
        self.worker, self.consolidator, self.clean = worker, consolidator, clean

    # 지정·범위
    def require_head(self) -> str:
        profile = self.scope.head()
        if not profile:
            raise errors.head_not_assigned()
        return profile

    def usage(self) -> dict[str, int]:
        self.require_head()
        return self.search.usage()

    def head_view(self, tool: str) -> dict:
        """Head 모양. 기억의 본문·이름은 넣지 않는다."""
        st = self.mem.state()
        counts = self.mem.job_counts()
        paused = bool(st.pause_reason) or (st.paused_until is not None and st.paused_until > self.mem.now())
        return {
            "profile": st.profile, "memory_profile": st.memory_profile, "revision": int(st.revision), "tool": tool,
            "memory": {
                "items": self.mem.count(statuses=CURRENT_STATUSES + OLD_STATUSES),
                "queued": int(counts.get("queued", 0)) + int(counts.get("running", 0)),
                "failed": int(counts.get("failed", 0)),
                "last_summary_at": st.last_summary_at,
                "last_consolidated_at": st.last_consolidated_at,
                "gen": HEAD_MEMORY_GEN,
                "paused": paused,
                "pause_reason": st.pause_reason,
            },
        }

    def scope_item(self, profile: str, display_name: str) -> dict:
        return {"profile": profile, "display_name": display_name, "managed": self.scope.is_managed(profile),
                "head": bool(profile) and self.scope.head() == profile}

    def scope_view(self, agents: list[tuple[str, str]]) -> dict:
        return {"agents": [self.scope_item(p, d) for p, d in agents]}

    # 기억 조회·수정
    def _visible_item(self, memory_id: str) -> MemoryItem:
        """없거나 removed거나 범위 밖이면 404."""
        item = self.mem.get(memory_id)
        if item is None or item.status == STATUS_REMOVED or not self.scope.visible(item, self.mem.sources(memory_id)):
            raise errors.memory_not_found(memory_id)
        return item

    def list_memory(self, query: dict[str, str]) -> dict:
        kind = _query_text(query, "kind")
        if kind is not None and kind not in KINDS:
            raise errors.invalid_request(f"kind는 {', '.join(KINDS)} 중 하나여야 합니다.", "kind")
        topic_id = _query_text(query, "topic_id")
        q = _query_text(query, "q")
        status = _query_text(query, "status") or "current"
        if status not in ("current", "all"):
            raise errors.invalid_request("status는 current 또는 all이어야 합니다.", "status")
        limit = _query_int(query, "limit", HEAD_MEMORY_LIMIT_DEFAULT, 1, HEAD_MEMORY_LIMIT_MAX)
        offset = _query_int(query, "offset", 0, 0, None)
        with self.mem.txn():
            if q is not None:
                found = self.search.search(q, kind=kind, include_old=status == "all", topic_id=topic_id, touch=False,
                                           limit=HEAD_SEARCH_LIMIT_MAX)
                rows = [i for i in found if i.status != STATUS_REMOVED]
            else:
                statuses = CURRENT_STATUSES + OLD_STATUSES if status == "all" else CURRENT_STATUSES
                items = self.mem.items(kinds=(kind,) if kind is not None else None, statuses=statuses, topic_id=topic_id)
                sources = self.mem.sources_of([i.id for i in items])
                rows = [i for i in items if i.status != STATUS_REMOVED and self.scope.visible(i, sources.get(i.id, ()))]
            page = rows[offset:offset + limit]
            dates = self.mem.remind_dates([i.id for i in page]) if page else {}
            return {"items": [memory_json(i, dates.get(i.id)) for i in page], "total": len(rows), "limit": limit,
                    "offset": offset}

    def _detail(self, item: MemoryItem) -> dict:
        sources = self.mem.sources(item.id)
        out = memory_json(item, self.mem.remind_dates([item.id]).get(item.id))
        out["sources"] = [{"topic_id": s.topic_id, "seq_from": int(s.seq_from), "seq_to": int(s.seq_to),
                           "profiles": list(self.mem.source_participants(s))} for s in sources]
        out["links"] = [{"from_id": l.from_id, "to_id": l.to_id, "relation": l.relation, "note": l.note}
                        for l in self.mem.links(item.id)]
        out["history"] = [{"version": int(h.version), "run_id": h.run_id, "reason": h.reason, "created_at": h.created_at}
                          for h in self.mem.history(item.id)]  # snapshot은 내지 않는다
        if not self.scope.visible(item, sources):
            raise errors.memory_not_found(item.id)
        return out

    def get_memory(self, memory_id: str) -> dict:
        with self.mem.txn():
            return self._detail(self._visible_item(memory_id))

    def patch_memory(self, memory_id: str, body: Any) -> dict:
        with self.mem.txn():
            item = self._visible_item(memory_id)
            if not isinstance(body, dict):
                raise errors.invalid_memory("요청 본문은 JSON 객체여야 합니다.", "")
            for key in body:
                if key not in _PATCH_FIELDS and key != "remind_at":
                    raise errors.invalid_memory("고칠 수 없는 필드입니다.", key)
            if not body:
                raise errors.invalid_memory("line, body, keywords, remind_at 중 하나 이상이 필요합니다.", "")
            edit = self.content_edit(item, body) if any(k in body for k in _PATCH_FIELDS) else None
            due = self._remind_value(item, body["remind_at"]) if "remind_at" in body else None
            if not self.scope.visible(item, self.mem.sources(memory_id)):
                raise errors.memory_not_found(memory_id)
            if edit is not None:
                c_line, c_body, c_keywords = edit
                self.mem.update(memory_id, line=c_line, body=c_body, keywords=tuple(c_keywords), user_confirmed=True,
                                reason="user_edit")
                self.mem.clear_zone(memory_id=memory_id)  # 무엇을 더했는지 모른다. 개발 기억 구역에는 새 판정으로만 다시 들어간다
            if "remind_at" in body:
                if due is None:
                    self.mem.reminder_clear(memory_id)
                else:
                    try:  # 사용자가 직접 넣은 날짜는 부탁한 알림이다. 같은 트랜잭션에서 user_confirmed가 참이 된다(판 번호·이력은 그대로)
                        self.mem.reminder_set(memory_id, due, True)
                    except ValueError:
                        raise errors.invalid_memory("이 항목에는 다시 볼 날짜를 붙일 수 없습니다.", "remind_at") from None
            updated = self.mem.get(memory_id)
            assert updated is not None
            return self._detail(updated)

    @staticmethod
    def _remind_value(item: MemoryItem, value: Any) -> str | None:
        """`remind_at` 값 → 저장할 UTC 시각(`null`이면 `None` = 지우기). 틀리면 `422 invalid_memory`(`remind_at`)."""
        if value is None:
            return None
        due = normalize_ts(value, HEAD_TIMEZONE) if isinstance(value, str) else None
        if due is None:
            raise errors.invalid_memory("remind_at은 ISO-8601 시각 또는 null이어야 합니다.", "remind_at")
        if item.kind not in REMINDABLE_KINDS:
            raise errors.invalid_memory("이 종류의 항목에는 다시 볼 날짜를 붙일 수 없습니다.", "remind_at")
        return due

    def content_edit(self, item: MemoryItem | None, body: dict[str, Any]) -> tuple[str, str, tuple[str, ...]]:
        """`line`·`body`·`keywords` 검증과 정리. 틀리면 `422 invalid_memory`."""
        line, text, keywords = (item.line, item.body, list(item.keywords)) if item else ("", "", [])
        if "line" in body:
            line = body["line"]
            if not isinstance(line, str) or not line.strip():
                raise errors.invalid_memory("line은 비어 있지 않은 문자열이어야 합니다.", "line")
            if len(line) > HEAD_LINE_MAX_CHARS:
                raise errors.invalid_memory(f"line은 {HEAD_LINE_MAX_CHARS}자 이하여야 합니다.", "line")
        if "body" in body:
            text = body["body"]
            if not isinstance(text, str):
                raise errors.invalid_memory("body는 문자열이어야 합니다.", "body")
            if len(text) > HEAD_BODY_MAX_CHARS:
                raise errors.invalid_memory(f"body는 {HEAD_BODY_MAX_CHARS}자 이하여야 합니다.", "body")
        if "keywords" in body:
            keywords = body["keywords"]
            if not isinstance(keywords, list) or not all(isinstance(k, str) for k in keywords):
                raise errors.invalid_memory("keywords는 문자열 목록이어야 합니다.", "keywords")
            if len(keywords) > HEAD_KEYWORDS_MAX:
                raise errors.invalid_memory(f"keywords는 {HEAD_KEYWORDS_MAX}개 이하여야 합니다.", "keywords")
            if any(len(k) > HEAD_KEYWORD_MAX_CHARS for k in keywords):
                raise errors.invalid_memory(f"키워드 하나는 {HEAD_KEYWORD_MAX_CHARS}자 이하여야 합니다.", "keywords")
        cleaned = self.clean(line, text, keywords)
        if cleaned is None:
            raise errors.invalid_memory("line은 비어 있지 않은 문자열이어야 합니다.", "line")
        c_line, c_body, c_keywords = cleaned
        return c_line, c_body, tuple(c_keywords)

    def delete_memory(self, memory_id: str) -> dict:
        with self.mem.txn():
            self._visible_item(memory_id)
            self.mem.update(memory_id, status=STATUS_REMOVED, user_confirmed=True, reason="user_delete")
            return {"id": memory_id, "status": STATUS_REMOVED}

    # 다시 만들기·정리 시간
    def rebuild(self, body: Any) -> dict:
        """{"job": job_json}. 통합 코드가 202로 돌려준다."""
        body = _require_object(body)
        _only_fields(body, ("scope", "topic_id", "request_id"))
        scope = body.get("scope")
        if scope not in _REBUILD_SCOPES:
            raise errors.invalid_request("scope는 all, topic, outdated 중 하나여야 합니다.", "scope")
        request_id = body.get("request_id")
        if not isinstance(request_id, str) or not request_id or len(request_id) > HEAD_REQUEST_ID_MAX_CHARS:
            raise errors.invalid_request(f"request_id는 1~{HEAD_REQUEST_ID_MAX_CHARS}자 문자열이어야 합니다.", "request_id")
        topic_id: str | None = None
        if scope == "topic":
            topic_id = body.get("topic_id")
            if not isinstance(topic_id, str) or not topic_id:
                raise errors.invalid_request("scope가 topic이면 topic_id가 필요합니다.", "topic_id")
        elif "topic_id" in body:
            raise errors.invalid_request("topic_id는 scope가 topic일 때만 줄 수 있습니다.", "topic_id")
        self.require_head()
        digest = _digest(scope, topic_id)
        existing = self.mem.job_by_request(request_id)
        if existing is not None:
            if existing.digest != digest:
                raise errors.request_conflict(request_id)
            return {"job": job_json(existing)}
        if topic_id is not None and self.mem.topic(topic_id) is None:
            raise errors.topic_not_found(topic_id)
        return {"job": job_json(self.worker.request_rebuild(scope, topic_id, request_id, digest))}

    async def consolidate(self, body: Any) -> dict:
        if body is None:
            body = {}
        body = _require_object(body)
        _only_fields(body, ("dry_run",))
        dry_run = body.get("dry_run", False)
        if not isinstance(dry_run, bool):
            raise errors.invalid_request("dry_run은 true 또는 false여야 합니다.", "dry_run")
        self.require_head()
        try:
            return await self.consolidator.run(dry_run=dry_run)
        except ModelError as exc:
            if exc.code == "hermes_unavailable":
                raise errors.hermes_unavailable() from None
            raise errors.hermes_error() from None
        except FormatError:
            raise errors.hermes_error() from None

    def revert(self, run_id: str) -> dict:
        try:
            return self.consolidator.revert(run_id)
        except KeyError:
            raise errors.consolidation_not_found(run_id) from None
