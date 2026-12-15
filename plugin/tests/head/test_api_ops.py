"""`head.api_ops`(입력 검증·멱등·응답 모양) 시험. 기억 저장소는 실제 `MemoryStore`, 나머지 형제는 작은 대역이다."""

from __future__ import annotations

import pytest

from harness import async_test
from hejo_app.errors import ApiError
from hejo_app.head.api_ops import HeadApi, job_json, memory_json, parse_head_put, parse_hire_template, parse_scope_put
from hejo_app.head.types import (
    JOB_REBUILD,
    KIND_DECISION,
    KIND_TOPIC_SUMMARY,
    KIND_USER_FACT,
    PAUSE_RATE_LIMIT,
    STATUS_ARCHIVED,
    STATUS_REMOVED,
    STATUS_STALE,
    STATUS_SUPERSEDED,
    HeadState,
    MemorySource,
)

MEMORY_KEYS = {"id", "kind", "line", "body", "keywords", "project_id", "topic_id", "sensitive", "status", "valid_from",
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
                              "last_consolidated_at": None, "gen": 1, "paused": False, "pause_reason": None}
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


@pytest.mark.parametrize("query, field", [
    ({"status": "removed"}, "status"), ({"kind": "nope"}, "kind"),
    ({"limit": "0"}, "limit"), ({"limit": "101"}, "limit"), ({"limit": "x"}, "limit"), ({"limit": "-1"}, "limit"),
    ({"offset": "-1"}, "offset"), ({"offset": "1.5"}, "offset"),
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
