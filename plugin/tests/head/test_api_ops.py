"""`head.api_ops`(입력 검증·멱등·응답 모양) 시험. 기억 저장소는 실제 `MemoryStore`, 나머지 형제는 작은 대역이다."""

from __future__ import annotations

import json

import pytest

from harness import REPO_ROOT, async_test
from hejo_app.errors import ApiError
from hejo_app.head.api_ops import HeadApi, job_json, memory_json, parse_head_put, parse_hire_template, parse_scope_put
from hejo_app.head.types import (
    JOB_REBUILD,
    KIND_CONFLICT,
    KIND_DECISION,
    KIND_OPEN_ITEM,
    KIND_PROJECT_SUMMARY,
    KIND_RECORD,
    KIND_TOPIC_SUMMARY,
    KIND_USER_FACT,
    PAUSE_RATE_LIMIT,
    STATUS_ARCHIVED,
    STATUS_REMOVED,
    STATUS_STALE,
    STATUS_SUPERSEDED,
    FormatError,
    HeadState,
    MemorySource,
    ModelError,
)

from .test_worker import office  # noqa: F401 - 고정 장치다

MEMORY_KEYS ={"id", "kind", "line", "body", "keywords", "project_id", "topic_id", "sensitive", "status", "valid_from",
               "valid_to", "superseded_by", "user_confirmed", "use_count", "last_used_at", "version", "gen", "created_at",
               "updated_at"}
DETAIL_KEYS = MEMORY_KEYS | {"sources", "links", "history"}
JOB_KEYS = {"id", "kind", "target", "state", "attempts", "error_code", "created_at", "updated_at"}


# -- 대역 ----------------------------------------------------------------------------------------------------------------
class FakeScope:
    def __init__(self, mem, head: str = "mira"):
        self.mem, self._head, self.off = mem, head, set()

    def head(self) -> str:
        return self._head

    def is_managed(self, profile: str) -> bool:
        return profile == self._head or profile not in self.off

    def visible(self, item, sources) -> bool:
        return item.status != STATUS_REMOVED and all(p not in self.off for s in sources for p in s.profiles)


class FakeSearch:
    def __init__(self, mem):
        self.mem, self.calls = mem, []

    def usage(self):
        self.calls.append("usage")
        return {"recent": 2, "unused": 4, "archived": 1}

    def search(self, query, *, kind=None, include_old=False, limit=None, touch=True, topic_id=None):
        self.calls.append({"query": query, "kind": kind, "include_old": include_old, "limit": limit, "touch": touch,
                           "topic_id": topic_id})
        statuses = ("active", "stale", "archived", "superseded") if include_old else ("active", "stale")
        items = self.mem.items(kinds=(kind,) if kind else None, statuses=statuses, topic_id=topic_id)
        return [i for i in items if query in i.line][:limit]


class FakeWorker:
    def __init__(self, mem):
        self.mem, self.calls = mem, []

    def request_rebuild(self, scope, topic_id, request_id, digest):
        self.calls.append((scope, topic_id, request_id))
        return self.mem.enqueue(JOB_REBUILD, topic_id or scope, request_id=request_id, digest=digest)


class FakeConsolidator:
    def __init__(self):
        self.calls = []

    async def run(self, *, dry_run=False):
        self.calls.append(dry_run)
        return {"run_id": "c_1", "dry_run": dry_run, "changes": []}

    def revert(self, run_id):
        if run_id != "c_1":
            raise KeyError(run_id)
        return {"run_id": run_id, "reverted": 2}


def fake_clean(line, body, keywords):
    line = line.strip()
    if line == "비움":  # 정리 뒤 빈 줄 흉내
        return None
    return line, body.strip(), tuple(k.strip() for k in keywords if k.strip())


@pytest.fixture
def env(mem, clock, seed):
    pid = seed.project()
    t1, t2 = seed.topic(pid, "첫 주제"), seed.topic(pid, "둘째 주제")
    sc = FakeScope(mem)
    api = HeadApi(mem, sc, FakeSearch(mem), FakeWorker(mem), FakeConsolidator(), fake_clean)

    def add(line, *, kind=KIND_DECISION, topic=t1, profiles=("mira",), status=None, **kw):
        clock.advance(1)
        item = mem.add(kind=kind, line=line, body=f"{line} 본문", keywords=("낱말",), project_id=pid, topic_id=topic,
                       sources=(MemorySource(topic, 1, 2, tuple(profiles)),) if topic else (), **kw)
        if status:
            clock.advance(1)
            item = mem.update(item.id, status=status, reason="test")
        return item

    class E:
        pass

    e = E()
    e.mem, e.clock, e.scope, e.api, e.add, e.pid, e.t1, e.t2 = mem, clock, sc, api, add, pid, t1, t2
    return e


def _err(exc_info) -> tuple[int, str, dict | None]:
    e = exc_info.value
    return e.status, e.code, e.details


def test_usage_requires_assigned_head_before_search(env):
    assert env.api.usage() == {"recent": 2, "unused": 4, "archived": 1}
    env.scope._head = ""
    with pytest.raises(ApiError) as ei:
        env.api.usage()
    assert _err(ei) == (409, "head_not_assigned", None)
    assert env.api.search.calls == ["usage"]


# -- 응답 모양 -----------------------------------------------------------------------------------------------------------
def test_memory_and_job_json_keys(env):
    item = env.add("결정 하나")
    assert set(memory_json(item)) == MEMORY_KEYS
    assert memory_json(item)["keywords"] == ["낱말"]
    job = env.mem.enqueue(JOB_REBUILD, "all", request_id="r1", digest="d")
    assert set(job_json(job)) == JOB_KEYS
    assert job_json(job)["state"] == "queued" and job_json(job)["error_code"] is None


def test_head_view_keys_counts_and_no_content(env):
    env.mem.save_state(HeadState(profile="mira", memory_profile="atlas", revision=3, last_summary_at="2026-01-01T00:00:05Z"))
    env.add("비밀스러운 결정 문구")
    env.add("보관된 것", status=STATUS_ARCHIVED)
    env.add("대체된 것", status=STATUS_SUPERSEDED)
    env.add("지운 것", status=STATUS_REMOVED)
    env.mem.enqueue("summarize", env.t1)
    env.mem.enqueue("summarize", env.t2)
    env.mem.claim()  # t1 작업이 실행 중으로
    bad = env.mem.enqueue("backfill", "")
    env.mem.fail(bad.id, "hermes_error")
    view = env.api.head_view("ready")
    assert set(view) == {"profile", "memory_profile", "revision", "tool", "memory"}
    assert set(view["memory"]) == {"items", "queued", "failed", "last_summary_at", "last_consolidated_at", "gen", "paused",
                                   "pause_reason"}
    assert (view["profile"], view["memory_profile"], view["revision"], view["tool"]) == ("mira", "atlas", 3, "ready")
    assert view["memory"] == {"items": 3, "queued": 2, "failed": 1, "last_summary_at": "2026-01-01T00:00:05Z",
                              "last_consolidated_at": None, "gen": 2, "paused": False, "pause_reason": None}
    assert "비밀스러운" not in repr(view)


def test_head_view_paused(env):
    env.mem.save_state(HeadState(profile="mira", paused_until="2026-01-01T00:30:00Z", pause_reason=None))
    assert env.api.head_view("unsupported")["memory"]["paused"] is True
    assert env.api.head_view("unsupported")["tool"] == "unsupported"
    env.mem.save_state(HeadState(profile="mira", paused_until="2025-12-31T23:00:00Z"))
    assert env.api.head_view("ready")["memory"]["paused"] is False
    env.mem.save_state(HeadState(profile="mira", pause_reason=PAUSE_RATE_LIMIT))
    m = env.api.head_view("ready")["memory"]
    assert (m["paused"], m["pause_reason"]) == (True, "rate_limit")


# -- parse 3종 -----------------------------------------------------------------------------------------------------------
def test_parse_head_put_ok():
    assert parse_head_put({"profile": "mira", "revision": 0}) == ("mira", None, 0)
    assert parse_head_put({"profile": "", "revision": 4, "memory_profile": ""}) == ("", "", 4)
    assert parse_head_put({"profile": "mira", "revision": 1, "memory_profile": "keeper-1"}) == ("mira", "keeper-1", 1)


@pytest.mark.parametrize("body, field", [
    (None, None), ([], None),
    ({"profile": "mira"}, "revision"),
    ({"profile": "mira", "revision": -1}, "revision"),
    ({"profile": "mira", "revision": True}, "revision"),
    ({"profile": "mira", "revision": "1"}, "revision"),
    ({"revision": 1}, "profile"),
    ({"profile": None, "revision": 1}, "profile"),
    ({"profile": "Mira!", "revision": 1}, "profile"),
    ({"profile": "mira", "revision": 1, "memory_profile": None}, "memory_profile"),
    ({"profile": "mira", "revision": 1, "memory_profile": "BAD NAME"}, "memory_profile"),
    ({"profile": "mira", "revision": 1, "extra": 1}, "extra"),
])
def test_parse_head_put_errors(body, field):
    with pytest.raises(ApiError) as ei:
        parse_head_put(body)
    assert _err(ei) == (400, "invalid_request", {"field": field} if field else None)


def test_parse_scope_put():
    assert parse_scope_put({"managed": False}) is False
    assert parse_scope_put({"managed": True}) is True
    for body, field in ((None, None), ({}, "managed"), ({"managed": 1}, "managed"), ({"managed": True, "x": 1}, "x")):
        with pytest.raises(ApiError) as ei:
            parse_scope_put(body)
        assert _err(ei) == (400, "invalid_request", {"field": field} if field else None)


def test_parse_hire_template():
    assert parse_hire_template({"profile": "template"}) == "template"
    assert parse_hire_template({"profile": ""}) == ""
    for body, field in (("x", None), ({}, "profile"), ({"profile": 3}, "profile"), ({"profile": "Bad Name"}, "profile"),
                        ({"profile": "a", "b": 1}, "b")):
        with pytest.raises(ApiError) as ei:
            parse_hire_template(body)
        assert _err(ei) == (400, "invalid_request", {"field": field} if field else None)


# -- 범위 ----------------------------------------------------------------------------------------------------------------
def test_scope_view(env):
    env.scope.off.add("atlas")
    view = env.api.scope_view([("mira", "미라"), ("atlas", "아틀라스"), ("nova", "노바")])
    assert view == {"agents": [
        {"profile": "mira", "display_name": "미라", "managed": True, "head": True},
        {"profile": "atlas", "display_name": "아틀라스", "managed": False, "head": False},
        {"profile": "nova", "display_name": "노바", "managed": True, "head": False},
    ]}
    assert env.api.scope_item("atlas", "아틀라스") == {"profile": "atlas", "display_name": "아틀라스", "managed": False,
                                                        "head": False}


# -- 목록 ----------------------------------------------------------------------------------------------------------------
def test_list_memory_filters(env):
    a = env.add("결정 A")
    b = env.add("요약 B", kind=KIND_TOPIC_SUMMARY, topic=env.t2)
    c = env.add("낡은 C", status=STATUS_STALE)
    d = env.add("보관 D", status=STATUS_ARCHIVED)
    env.add("지운 E", status=STATUS_REMOVED)
    f = env.add("아틀라스 F", profiles=("atlas",))
    u = env.add("사실 U", kind=KIND_USER_FACT, topic=None)
    env.scope.off.add("atlas")  # F는 범위 밖
    ids = lambda r: [i["id"] for i in r["items"]]
    r = env.api.list_memory({})
    assert set(r) == {"items", "total", "limit", "offset"}
    assert ids(r) == [u.id, c.id, b.id, a.id] and r["total"] == 4 and (r["limit"], r["offset"]) == (30, 0)
    assert all(set(i) == MEMORY_KEYS for i in r["items"])
    assert ids(env.api.list_memory({"status": "all"})) == [u.id, d.id, c.id, b.id, a.id]
    assert ids(env.api.list_memory({"kind": KIND_TOPIC_SUMMARY})) == [b.id]
    assert ids(env.api.list_memory({"topic_id": env.t1, "status": "all"})) == [d.id, c.id, a.id]
    env.scope.off.clear()
    assert f.id in ids(env.api.list_memory({}))


def test_list_memory_paging(env):
    made = [env.add(f"결정 {n}") for n in range(5)]
    newest = [m.id for m in reversed(made)]
    r = env.api.list_memory({"limit": "2", "offset": "1"})
    assert [i["id"] for i in r["items"]] == newest[1:3]
    assert (r["total"], r["limit"], r["offset"]) == (5, 2, 1)
    assert env.api.list_memory({"offset": "10"})["items"] == []
    assert env.api.list_memory({"limit": "0" * 5000 + "2"})["limit"] == 2


@pytest.mark.parametrize("query, field", [
    ({"status": "removed"}, "status"), ({"kind": "nope"}, "kind"),
    ({"limit": "0"}, "limit"), ({"limit": "101"}, "limit"), ({"limit": "x"}, "limit"), ({"limit": "-1"}, "limit"),
    ({"offset": "-1"}, "offset"), ({"offset": "1.5"}, "offset"),
    ({"limit": "9" * 5000}, "limit"),
])
def test_list_memory_invalid(env, query, field):
    with pytest.raises(ApiError) as ei:
        env.api.list_memory(query)
    assert _err(ei) == (400, "invalid_request", {"field": field})


def test_list_memory_search(env):
    a = env.add("배포 결정")
    old = env.add("배포 옛 결정", status=STATUS_SUPERSEDED)
    env.add("다른 이야기")
    r = env.api.list_memory({"q": "배포", "kind": KIND_DECISION, "topic_id": env.t1})
    assert [i["id"] for i in r["items"]] == [a.id] and r["total"] == 1
    assert env.api.search.calls[-1] == {"query": "배포", "kind": KIND_DECISION, "include_old": False, "limit": 30,
                                         "touch": False, "topic_id": env.t1}
    r = env.api.list_memory({"q": "배포", "status": "all", "limit": "1", "offset": "1"})
    assert [i["id"] for i in r["items"]] == [a.id] and r["total"] == 2
    assert env.api.search.calls[-1]["include_old"] is True
    assert old.id in [i["id"] for i in env.api.list_memory({"q": "배포", "status": "all"})["items"]]


# -- 상세 ----------------------------------------------------------------------------------------------------------------
def test_get_memory_detail(env):
    a = env.add("결정 A")
    b = env.add("결정 B")
    env.mem.link(b.id, a.id, "related", "")
    env.mem.update(a.id, line="결정 A2", run_id="c_9", reason="consolidate")
    r = env.api.get_memory(a.id)
    assert set(r) == DETAIL_KEYS
    assert r["line"] == "결정 A2"
    assert r["sources"] == [{"topic_id": env.t1, "seq_from": 1, "seq_to": 2, "profiles": ["mira"]}]
    assert r["links"] == [{"from_id": b.id, "to_id": a.id, "relation": "related", "note": ""}]
    assert [set(h) for h in r["history"]] == [{"version", "run_id", "reason", "created_at"}] * 2
    assert [(h["version"], h["run_id"], h["reason"]) for h in r["history"]] == [(1, None, ""), (2, "c_9", "consolidate")]


def test_get_memory_not_found_cases(env):
    gone = env.add("지운 것", status=STATUS_REMOVED)
    hidden = env.add("범위 밖", profiles=("atlas",))
    env.scope.off.add("atlas")
    for mid in ("mem_nope", gone.id, hidden.id):
        with pytest.raises(ApiError) as ei:
            env.api.get_memory(mid)
        assert _err(ei) == (404, "memory_not_found", {"memory_id": mid})


# -- 수정 ----------------------------------------------------------------------------------------------------------------
def test_patch_memory(env):
    a = env.add("결정 A")
    r = env.api.patch_memory(a.id, {"line": "  고친 줄  ", "keywords": ["새", " "]})
    assert set(r) == DETAIL_KEYS
    assert (r["line"], r["body"], r["keywords"], r["user_confirmed"], r["version"]) == ("고친 줄", "결정 A 본문", ["새"], True, 2)
    assert r["history"][-1]["reason"] == "user_edit"
    r = env.api.patch_memory(a.id, {"body": "새 본문"})
    assert (r["line"], r["body"], r["keywords"]) == ("고친 줄", "새 본문", ["새"])


@pytest.mark.parametrize("body, field", [
    ("문자열", ""), ({}, ""),
    ({"status": "archived"}, "status"),
    ({"line": 3}, "line"), ({"line": "   "}, "line"), ({"line": "x" * 201}, "line"), ({"line": "비움"}, "line"),
    ({"body": None}, "body"), ({"body": "x" * 2001}, "body"),
    ({"keywords": "낱말"}, "keywords"), ({"keywords": ["a", 1]}, "keywords"),
    ({"keywords": ["k"] * 21}, "keywords"), ({"keywords": ["x" * 41]}, "keywords"),
])
def test_patch_memory_invalid(env, body, field):
    a = env.add("결정 A")
    with pytest.raises(ApiError) as ei:
        env.api.patch_memory(a.id, body)
    assert _err(ei) == (422, "invalid_memory", {"field": field})
    assert env.mem.get(a.id).version == 1


def test_patch_memory_not_found(env):
    gone = env.add("지운 것", status=STATUS_REMOVED)
    for mid in ("mem_nope", gone.id):
        with pytest.raises(ApiError) as ei:
            env.api.patch_memory(mid, {"line": "x"})
        assert _err(ei)[:2] == (404, "memory_not_found")


# -- 다시 볼 날짜(V7.8, REQ-B6DB-02 AC-03·04·05·08·09) ------------------------------------------------------------------
def _reminder_row(env, memory_id):
    return env.mem.store.one("SELECT due_at, state, requested, attempts FROM head_reminders WHERE memory_id = ?", (memory_id,))


def _snapshot(env, memory_id):
    """항목과 알림 행 전체(바뀌지 않았음을 비교할 때)."""
    row = env.mem.store.one("SELECT * FROM head_memory WHERE id = ?", (memory_id,))
    rem = env.mem.store.one("SELECT * FROM head_reminders WHERE memory_id = ?", (memory_id,))
    return dict(row), dict(rem) if rem else None, list(env.mem.history(memory_id))


def test_patch_remind_at_sets_date_without_version(env):
    a = env.add("결정 A")  # 정리 담당이 만든 항목처럼 user_confirmed가 거짓이다
    assert env.mem.get(a.id).user_confirmed is False
    env.clock.advance(60)
    r = env.api.patch_memory(a.id, {"remind_at": "2026-01-09T09:00:00+09:00"})
    assert set(r) == DETAIL_KEYS | {"remind_at"}
    keys = list(r)
    assert keys.index("remind_at") == keys.index("updated_at") + 1 and keys.index("remind_at") + 1 == keys.index("sources")
    assert (r["remind_at"], r["user_confirmed"], r["version"], r["updated_at"]) == ("2026-01-09T00:00:00Z", True, 1, a.updated_at)
    assert [h["reason"] for h in r["history"]] == [""]  # 이력이 늘지 않는다
    row = _reminder_row(env, a.id)
    assert (row["due_at"], row["state"], bool(row["requested"]), row["attempts"]) == ("2026-01-09T00:00:00Z", "pending", True, 0)
    # 오프셋이 없으면 HEAD_TIMEZONE(한국 시간)으로 읽는다. 날짜를 바꾸면 다시 대기·시도 0
    env.mem.store.run("UPDATE head_reminders SET state = 'failed', attempts = 3 WHERE memory_id = ?", (a.id,))
    r = env.api.patch_memory(a.id, {"remind_at": "2026-01-10T08:30"})
    assert r["remind_at"] == "2026-01-09T23:30:00Z" and r["version"] == 1
    row = _reminder_row(env, a.id)
    assert (row["state"], row["attempts"]) == ("pending", 0)
    assert env.api.get_memory(a.id)["remind_at"] == "2026-01-09T23:30:00Z"


@pytest.mark.parametrize("kind", [KIND_DECISION, KIND_OPEN_ITEM, KIND_RECORD, KIND_USER_FACT])
def test_patch_remind_at_confirms_unconfirmed_items(env, kind):
    """REQ-02 AC-08: 정리 담당이 만든 user_confirmed: false 항목도 날짜를 정하면 같은 트랜잭션에서 확인 항목이 된다."""
    a = env.add("정리 담당이 적은 항목", kind=kind, topic=None if kind == KIND_USER_FACT else env.t1)
    r = env.api.patch_memory(a.id, {"remind_at": "2026-02-01"})
    assert (r["user_confirmed"], r["version"], r["remind_at"]) == (True, 1, "2026-01-31T15:00:00Z")
    assert env.mem.get(a.id).user_confirmed is True


def test_patch_remind_at_null_clears(env):
    a = env.add("결정 A")
    env.api.patch_memory(a.id, {"remind_at": "2026-01-09T00:00:00Z"})
    r = env.api.patch_memory(a.id, {"remind_at": None})
    assert "remind_at" not in r and set(r) == DETAIL_KEYS
    assert _reminder_row(env, a.id) is None
    assert (r["user_confirmed"], r["version"]) == (True, 1)  # 지워도 확인 표시는 그대로
    # 날짜가 없던 항목에 null만 보내도 유효하고, 확인 표시·판 번호를 바꾸지 않는다
    b = env.add("결정 B")
    r = env.api.patch_memory(b.id, {"remind_at": None})
    assert (r["user_confirmed"], r["version"], "remind_at" in r) == (False, 1, False)
    assert env.mem.history(b.id)[-1].version == 1


def test_patch_remind_at_with_content_fields(env):
    a = env.add("결정 A")
    r = env.api.patch_memory(a.id, {"line": "고친 결정", "remind_at": "2026-01-09T00:00:00Z"})
    assert (r["line"], r["version"], r["user_confirmed"], r["remind_at"]) == ("고친 결정", 2, True, "2026-01-09T00:00:00Z")
    assert r["history"][-1]["reason"] == "user_edit"
    r = env.api.patch_memory(a.id, {"body": "새 본문", "remind_at": None})
    assert (r["body"], r["version"], "remind_at" in r) == ("새 본문", 3, False)


@pytest.mark.parametrize("value", [
    "내일", "", "  ", "2026-13-01", "2026-01-09T25:00:00Z", 20260109, 1.5, True, [], {},
    "0001-01-01T00:00:00+09:00", "9999-12-31T23:59:59-01:00",
])
@pytest.mark.parametrize("extra", [{}, {"line": "같이 고칠 줄"}, {"keywords": ["새"]}])
def test_patch_remind_at_invalid_changes_nothing(env, value, extra):
    a = env.add("결정 A")
    b = env.add("결정 B")
    env.api.patch_memory(b.id, {"remind_at": "2026-01-09T00:00:00Z"})
    for item in (a, b):
        before = _snapshot(env, item.id)
        with pytest.raises(ApiError) as ei:
            env.api.patch_memory(item.id, {**extra, "remind_at": value})
        assert _err(ei) == (422, "invalid_memory", {"field": "remind_at"})
        assert _snapshot(env, item.id) == before
    assert env.mem.get(a.id).user_confirmed is False and _reminder_row(env, a.id) is None


@pytest.mark.parametrize("kind", [KIND_TOPIC_SUMMARY, KIND_PROJECT_SUMMARY, KIND_CONFLICT])
@pytest.mark.parametrize("extra", [{}, {"line": "요약을 고침"}])
def test_patch_remind_at_rejected_for_summary_kinds(env, kind, extra):
    """REQ-02 AC-09: 요약·모순 표시는 날짜를 붙일 수 없고, 함께 온 다른 필드도 적용하지 않는다(요약이 확인 항목으로 굳지 않는다)."""
    s = env.add("요약", kind=kind)
    before = _snapshot(env, s.id)
    with pytest.raises(ApiError) as ei:
        env.api.patch_memory(s.id, {**extra, "remind_at": "2026-01-09T00:00:00Z"})
    assert _err(ei) == (422, "invalid_memory", {"field": "remind_at"})
    assert _snapshot(env, s.id) == before
    assert env.mem.get(s.id).user_confirmed is False and _reminder_row(env, s.id) is None
    # null(지우기)은 거절하지 않는다(지울 것이 없을 뿐)
    assert "remind_at" not in env.api.patch_memory(s.id, {"remind_at": None})


def test_patch_unknown_field_with_remind_at(env):
    a = env.add("결정 A")
    with pytest.raises(ApiError) as ei:
        env.api.patch_memory(a.id, {"remind_at": "2026-01-09T00:00:00Z", "requested": True})
    assert _err(ei) == (422, "invalid_memory", {"field": "requested"})
    assert _reminder_row(env, a.id) is None


def test_remind_at_key_only_for_pending(env):
    """REQ-02 AC-05: 다시 볼 날짜가 없는(또는 대기가 아닌) 항목에는 키가 없고 모양은 지금과 같다."""
    a = env.add("결정 A")
    b = env.add("결정 B")
    c = env.add("결정 C")
    env.api.patch_memory(a.id, {"remind_at": "2026-01-09T00:00:00Z"})
    env.api.patch_memory(b.id, {"remind_at": "2026-01-08T00:00:00Z"})
    env.mem.store.run("UPDATE head_reminders SET state = 'sent' WHERE memory_id = ?", (b.id,))
    items = {i["id"]: i for i in env.api.list_memory({})["items"]}
    assert items[a.id]["remind_at"] == "2026-01-09T00:00:00Z" and list(items[a.id])[-1] == "remind_at"
    for mid in (b.id, c.id):
        assert set(items[mid]) == MEMORY_KEYS and list(items[mid]) == list(memory_json(env.mem.get(mid)))
        detail = env.api.get_memory(mid)
        assert set(detail) == DETAIL_KEYS
    assert set(env.api.get_memory(a.id)) == DETAIL_KEYS | {"remind_at"}


def test_list_reads_remind_dates_once(env, monkeypatch):
    made = [env.add(f"결정 {n}") for n in range(4)]
    env.api.patch_memory(made[0].id, {"remind_at": "2026-01-09T00:00:00Z"})
    calls = []
    real = env.mem.remind_dates
    monkeypatch.setattr(env.mem, "remind_dates", lambda ids: calls.append(list(ids)) or real(ids))
    monkeypatch.setattr(env.mem, "reminder_of", lambda mid: pytest.fail("항목마다 조회하지 않는다"))
    r = env.api.list_memory({"limit": "3"})
    assert len(calls) == 1 and calls[0] == [i["id"] for i in r["items"]]
    r = env.api.list_memory({"q": "결정"})
    assert len(calls) == 2 and [i["id"] for i in r["items"] if "remind_at" in i] == [made[0].id]


def test_list_kind_record(env):
    rec = env.add("냉동새우 1kg 구매", kind=KIND_RECORD)
    env.add("결정 A")
    r = env.api.list_memory({"kind": KIND_RECORD})
    assert [i["id"] for i in r["items"]] == [rec.id] and r["total"] == 1
    assert set(r["items"][0]) == MEMORY_KEYS and r["items"][0]["kind"] == "record"


# -- 계약 예시와 같은 응답(통합 담당의 재생 준비와 같은 상태를 단위 층에서 만든다) -------------------------------------------
EXAMPLES = REPO_ROOT / "docs" / "api-examples" / "plugin"


def _example(name):
    return json.loads((EXAMPLES / name).read_text(encoding="utf-8"))


def _seed_example_item(store, item, *, user_confirmed=None, extra_ids=()):
    """예시 응답의 항목 하나를 그대로 DB에 넣는다(프로젝트·주제·출처·연결·이력 포함)."""
    now = "2026-01-01T00:00:00Z"
    if store.one("SELECT 1 FROM projects WHERE id = ?", (item["project_id"],)) is None:
        store.run("INSERT INTO projects(id, name, kind, created_at, updated_at) VALUES (?, '예시', 'general', ?, ?)",
                  (item["project_id"], now, now))
    if store.one("SELECT 1 FROM topics WHERE id = ?", (item["topic_id"],)) is None:
        store.run("INSERT INTO topics(id, project_id, flight_no, title, archived, created_at, updated_at) VALUES (?, ?, 5, '예시', 0, ?, ?)",
                  (item["topic_id"], item["project_id"], now, now))
    confirmed = item["user_confirmed"] if user_confirmed is None else user_confirmed
    store.run(
        "INSERT INTO head_memory(id, kind, project_id, topic_id, line, body, keywords, sensitive, status, valid_from, valid_to, "
        "superseded_by, user_confirmed, use_count, last_used_at, version, gen, created_at, updated_at) "
        "VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
        (item["id"], item["kind"], item["project_id"], item["topic_id"], item["line"], item["body"], "\n".join(item["keywords"]),
         int(item["sensitive"]), item["status"], item["valid_from"], item["valid_to"], item["superseded_by"], int(confirmed),
         item["use_count"], item["last_used_at"], item["version"], item["gen"], item["created_at"], item["updated_at"]))
    for other in extra_ids:
        store.run("INSERT INTO head_memory(id, kind, project_id, topic_id, line, created_at, updated_at) "
                  "VALUES (?, 'decision', ?, ?, '다른 항목', ?, ?)", (other, item["project_id"], item["topic_id"], now, now))
    for s in item.get("sources", []):
        store.run("INSERT INTO head_memory_sources(memory_id, topic_id, seq_from, seq_to, profiles) VALUES (?, ?, ?, ?, ?)",
                  (item["id"], s["topic_id"], s["seq_from"], s["seq_to"], json.dumps(s["profiles"])))
    for link in item.get("links", []):
        store.run("INSERT INTO head_memory_links(from_id, to_id, relation, note) VALUES (?, ?, ?, ?)",
                  (link["from_id"], link["to_id"], link["relation"], link["note"]))
    for h in item.get("history", []):
        store.run("INSERT INTO head_memory_history(memory_id, version, snapshot, run_id, reason, created_at) VALUES (?, ?, 'null', ?, ?, ?)",
                  (item["id"], h["version"], h["run_id"], h["reason"], h["created_at"]))


def test_patch_remind_matches_contract_example(env):
    ex = _example("head-memory-patch-remind.json")
    want = ex["response"]
    item = {k: v for k, v in want.items() if k != "remind_at"}
    # 앞 상태: version 2(사용자가 한 번 고친 결정), 다시 볼 날짜 없음. 시계는 어느 때든 응답이 같다(updated_at을 바꾸지 않는다)
    _seed_example_item(env.mem.store, item, extra_ids=("mem_example_1", "mem_example_3"))
    env.clock.advance(86400 * 3)
    got = env.api.patch_memory("mem_example_2", ex["request"]["body"])
    assert json.dumps(got, ensure_ascii=False) == json.dumps(want, ensure_ascii=False)  # 키 순서까지 같다
    # 같은 항목의 날짜가 없는 상세는 head-memory-patch-ok 응답과 같은 모양이다
    env.api.patch_memory("mem_example_2", {"remind_at": None})
    same = _example("head-memory-patch-ok.json")["response"]
    assert json.dumps(env.api.get_memory("mem_example_2"), ensure_ascii=False) == json.dumps(same, ensure_ascii=False)


def test_list_record_matches_contract_example(env):
    ex = _example("head-memory-list-record.json")
    want = ex["response"]
    item = dict(want["items"][0], sources=[{"topic_id": want["items"][0]["topic_id"], "seq_from": 1, "seq_to": 2,
                                            "profiles": ["atlas", "mira"]}])
    _seed_example_item(env.mem.store, item)
    got = env.api.list_memory({key: str(value) for key, value in ex["request"]["query"].items()})
    assert json.dumps(got, ensure_ascii=False) == json.dumps(want, ensure_ascii=False)


# -- 지우기 --------------------------------------------------------------------------------------------------------------
def test_delete_memory(env):
    a = env.add("결정 A")
    assert env.api.delete_memory(a.id) == {"id": a.id, "status": "removed"}
    item = env.mem.get(a.id)
    assert (item.status, item.user_confirmed) == ("removed", True)
    assert env.mem.history(a.id)[-1].reason == "user_delete"
    assert env.api.list_memory({"status": "all"})["items"] == []
    for call in (lambda: env.api.get_memory(a.id), lambda: env.api.delete_memory(a.id)):
        with pytest.raises(ApiError) as ei:
            call()
        assert _err(ei) == (404, "memory_not_found", {"memory_id": a.id})


# -- 다시 만들기 ---------------------------------------------------------------------------------------------------------
def test_rebuild_idempotent(env):
    r1 = env.api.rebuild({"scope": "all", "request_id": "req_1"})
    assert set(r1) == {"job"} and set(r1["job"]) == JOB_KEYS
    assert (r1["job"]["kind"], r1["job"]["target"], r1["job"]["state"]) == ("rebuild", "all", "queued")
    r2 = env.api.rebuild({"request_id": "req_1", "scope": "all"})
    assert r2 == r1
    assert len(env.api.worker.calls) == 1
    with pytest.raises(ApiError) as ei:
        env.api.rebuild({"scope": "outdated", "request_id": "req_1"})
    assert _err(ei) == (409, "request_conflict", {"request_id": "req_1"})
    t = env.api.rebuild({"scope": "topic", "topic_id": env.t1, "request_id": "req_2"})
    assert t["job"]["target"] == env.t1
    with pytest.raises(ApiError) as ei:
        env.api.rebuild({"scope": "topic", "topic_id": env.t2, "request_id": "req_2"})
    assert _err(ei)[1] == "request_conflict"


@pytest.mark.parametrize("body, field", [
    (None, None),
    ({"request_id": "r"}, "scope"),
    ({"scope": "some", "request_id": "r"}, "scope"),
    ({"scope": "all"}, "request_id"),
    ({"scope": "all", "request_id": ""}, "request_id"),
    ({"scope": "all", "request_id": "r" * 65}, "request_id"),
    ({"scope": "all", "request_id": 5}, "request_id"),
    ({"scope": "topic", "request_id": "r"}, "topic_id"),
    ({"scope": "all", "topic_id": "t", "request_id": "r"}, "topic_id"),
    ({"scope": "all", "request_id": "r", "extra": True}, "extra"),
])
def test_rebuild_invalid(env, body, field):
    with pytest.raises(ApiError) as ei:
        env.api.rebuild(body)
    assert _err(ei) == (400, "invalid_request", {"field": field} if field else None)
    assert env.api.worker.calls == []


def test_rebuild_topic_not_found_and_unassigned(env):
    with pytest.raises(ApiError) as ei:
        env.api.rebuild({"scope": "topic", "topic_id": "topic_nope", "request_id": "r"})
    assert _err(ei) == (404, "topic_not_found", {"topic_id": "topic_nope"})
    env.scope._head = ""
    with pytest.raises(ApiError) as ei:
        env.api.rebuild({"scope": "all", "request_id": "r"})
    assert _err(ei) == (409, "head_not_assigned", None)
    assert env.api.worker.calls == []


# -- 정리 시간 -----------------------------------------------------------------------------------------------------------
@async_test
async def test_consolidate_and_revert(mem, clock, seed):
    sc = FakeScope(mem)
    cons = FakeConsolidator()
    api = HeadApi(mem, sc, FakeSearch(mem), FakeWorker(mem), cons, fake_clean)
    assert await api.consolidate(None) == {"run_id": "c_1", "dry_run": False, "changes": []}
    assert await api.consolidate({"dry_run": True}) == {"run_id": "c_1", "dry_run": True, "changes": []}
    assert await api.consolidate({}) == {"run_id": "c_1", "dry_run": False, "changes": []}
    assert cons.calls == [False, True, False]
    for body, field in (({"dry_run": "yes"}, "dry_run"), ({"x": 1}, "x"), ([], None)):
        with pytest.raises(ApiError) as ei:
            await api.consolidate(body)
        assert _err(ei) == (400, "invalid_request", {"field": field} if field else None)
    assert api.revert("c_1") == {"run_id": "c_1", "reverted": 2}
    with pytest.raises(ApiError) as ei:
        api.revert("c_nope")
    assert _err(ei) == (404, "consolidation_not_found", {"run_id": "c_nope"})
    sc._head = ""
    with pytest.raises(ApiError) as ei:
        await api.consolidate({"dry_run": True})
    assert _err(ei) == (409, "head_not_assigned", None)
    assert cons.calls == [False, True, False]


@pytest.mark.parametrize("dry_run", [False, True])
@pytest.mark.parametrize("failure, status, code, message", [
    (ModelError("hermes_unavailable"), 503, "hermes_unavailable", "Hermes 표준 API에 연결할 수 없습니다."),
    (ModelError("hermes_error"), 502, "hermes_error", "Hermes가 오류로 응답했습니다."),
    (ModelError("rate_limit"), 502, "hermes_error", "Hermes가 오류로 응답했습니다."),
    (FormatError("not_json"), 502, "hermes_error", "Hermes가 오류로 응답했습니다."),
])
@async_test
async def test_consolidate_failure_is_502_or_503_without_the_cause(env, monkeypatch, dry_run, failure, status, code, message):
    async def run(*, dry_run=False):
        raise failure

    monkeypatch.setattr(env.api.consolidator, "run", run)
    with pytest.raises(ApiError) as ei:
        await env.api.consolidate({"dry_run": dry_run})
    assert ei.value.status == status
    assert ei.value.body() == {"error": {"code": code, "message": message}}


# -- 개발 기억 구역(계약 1.9.1절) -------------------------------------------------------------------------------------------
@pytest.mark.parametrize("body", [
    {"line": "앱에서 고친 줄"}, {"body": "앱에서 고친 본문"}, {"keywords": ["병원"]}, {"line": "고침", "remind_at": "2026-02-01"},
    {"line": "기본 30분, 총 60분"},  # 글자가 그대로여도 사용자가 적은 것이다
])
def test_an_edit_in_the_app_takes_the_item_out_of_the_zone(office, body):  # noqa: F811
    o = office
    m = o.common()
    others = {name: o.zone(mid) for name, mid in m.items() if name != "M2"}
    assert o.why(m["M2"]) is None
    r = o.api.patch_memory(m["M2"], body)
    assert r["version"] == 2 and r["history"][-1]["reason"] == "user_edit"
    assert o.zone(m["M2"]) == "" and o.why(m["M2"]) == "not_marked"
    assert {name: o.zone(mid) for name, mid in m.items() if name != "M2"} == others


def test_changing_only_the_date_keeps_the_zone(office):  # noqa: F811
    o = office
    m = o.common()
    zone = o.zone(m["M2"])
    for value in ("2026-02-01", None):
        o.api.patch_memory(m["M2"], {"remind_at": value})
        assert o.zone(m["M2"]) == zone and o.why(m["M2"]) is None
    # 틀린 요청은 아무것도 바꾸지 않는다
    for body in ({"line": "고침", "remind_at": "틀린 날짜"}, {"line": " "}, {"line": "고침", "zone": ""}):
        with pytest.raises(ApiError):
            o.api.patch_memory(m["M2"], body)
        assert o.zone(m["M2"]) == zone


def test_a_taken_out_item_stays_out_after_an_edit(office):  # noqa: F811
    o = office
    m = o.common()
    o.mem.set_zone(m["M2"], "out")
    o.api.patch_memory(m["M2"], {"line": "앱에서 고친 줄"})
    assert o.zone(m["M2"]) == "out" and o.why(m["M2"]) == "taken_out"


@async_test
async def test_a_deleted_item_comes_back_without_a_mark(office):  # noqa: F811
    """지웠다가 이전 판으로 되돌려 살아나도 미분류다. 다음 정리 시간이 표시를 다시 받아 새 표로 넣는다."""
    o = office
    a, b = (o.add(line, o.src(o.t1, *span), route="auto") for line, span in (("앞 결정", (1, 2)), ("뒤 결정", (3, 4))))
    tag = o.tag(a)
    everything = {"op": "dev", "ids": [a, b]}
    o.answers = [[{"op": "merge", "keep": a, "drop": [b], "line": "합친 결정", "body": ""}],
                 json.dumps({"verdicts": [{"index": 1, "ok": True}]})]
    run = await o.cons.run()
    assert o.why(a) is None and o.tag(a) == tag
    o.api.delete_memory(a)
    assert o.zone(a) == "" and o.why(a) == "removed"
    o.api.revert(run["run_id"])
    back = o.mem.get(a)
    assert (back.status, back.line, back.zone, o.why(a)) == ("active", "앞 결정", "", "not_marked")
    o.answers = [[everything]]
    await o.cons.run()
    assert o.why(a) is None and o.tag(a) not in (None, tag)


@async_test
async def test_the_app_never_sees_the_zone(office):  # noqa: F811
    """목록·검색·상세·수정·정리 시간의 응답과 이력 어디에도 소속이 없다."""
    o = office
    m = o.common()
    o.mem.set_zone(m["M3"], "out")
    listed = o.api.list_memory({"status": "all", "limit": "100"})["items"]
    found = o.api.list_memory({"q": "검수"})["items"]
    assert {i["id"] for i in listed} == set(m.values()) - {m["M12"]} and found
    assert all(set(i) - {"remind_at"} == MEMORY_KEYS for i in listed + found)
    detail = o.api.get_memory(m["M2"])
    assert set(detail) == DETAIL_KEYS
    edited = o.api.patch_memory(m["M14"], {"line": "고친 줄"})
    assert set(edited) == DETAIL_KEYS
    o.answers = [[{"op": "dev", "ids": list(m.values())}]]
    run = await o.api.consolidate(None)
    text = json.dumps([listed, found, detail, edited, run], ensure_ascii=False)
    assert "zone" not in text and "dev:" not in text and "taken_out" not in text
    assert all("zone" not in (h.snapshot or {}) for mid in m.values() for h in o.mem.history(mid))
