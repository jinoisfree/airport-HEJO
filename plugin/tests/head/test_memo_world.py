"""메모월드 공개 경로. 임시 0.8.19 형식 DB와 예약 대역만 쓴다."""

import asyncio
import json
import uuid
from contextlib import asynccontextmanager

import pytest

from harness import async_test, make_env
from hejo_app.head.types import MemorySource
from hejo_app.hermes_cron import CronDraft
from seed import Seeder

PATH = "/head/memo-world"
EMPTY = {"nodes": [], "groups": [], "edges": [], "removed": []}


def owner(env, session=True):
    if session:
        @env.app.middleware("http")
        async def gated(request, call_next):
            request.state.session = object()
            return await call_next(request)

    env.client.headers["cookie"] = "hermes_session_at=tok_example_1"


@asynccontextmanager
async def world(home, *, session=True):
    async with make_env(home) as env:
        owner(env, session)
        head = env.runtime.service.head
        head.scope.assign("default", "")
        seed = Seeder(env.runtime)
        seed.project("project", "별자리", members=[("mira", "Mira", None)])
        seed.topic("one", "project", 1, "관측")
        seed.topic("two", "project", 2, "여행")
        yield env, head, seed


async def call(env, op="graph", status=200, **fields):
    if op == "create":
        fields.setdefault("request_id", uuid.uuid4().hex)
    response = await env.post(PATH, {"op": op, **fields})
    assert response.status_code == status, response.text
    assert response.headers["cache-control"] == "no-store"
    return response.json()


def revisions(graph):
    return {row["id"]: row["rev"] for row in graph["nodes"] + graph["groups"]}


@async_test
async def test_edges_have_evidence_and_body_is_lazy(tmp_path):
    async with world(tmp_path) as (env, head, _):
        add = head.mem.add
        a = add(kind="decision", line="지도", topic_id="one", project_id="project", reason="note")
        b = add(kind="decision", line="새 지도", body="붉은 종이 [[지도]]", topic_id="one", project_id="project")
        c = add(kind="record", line="산행", topic_id="two", project_id="project", body=f"@{b.id}")
        other = add(kind="user_fact", line="산행 취향", body="지도 산행")
        head.mem.update(a.id, status="superseded", superseded_by=b.id)
        head.mem.link(c.id, other.id, "related", "추측")
        graph = await call(env)
        assert len(graph["nodes"]) == 4
        assert {g["title"]: g["count"] for g in graph["groups"]} == {"별자리": 3, "미분류": 1}
        assert all(set(n) == {"id", "title", "group", "version", "rev"} for n in graph["nodes"])
        assert "붉은 종이" not in str(graph)
        edges = {(e["from"], e["to"], e["kind"]) for e in graph["edges"]}
        assert (b.id, a.id, "supersedes") in edges and (b.id, a.id, "link") in edges
        assert (c.id, b.id, "mention") in edges
        assert {frozenset((x, y)) for x, y, k in edges if k == "topic"} == {frozenset((a.id, b.id))}
        assert {i for x, y, k in edges if k == "project" for i in (x, y)} == {a.id, b.id, c.id}
        assert len(edges) == 6
        assert (await call(env, "read", id=b.id))["body"] == "붉은 종이 [[지도]]"
        assert [n["id"] for n in (await call(env, q="종이"))["nodes"]] == [b.id]
        assert [n["id"] for n in (await call(env, groups=["inbox"]))["nodes"]] == [other.id]
        assert await call(env, groups=[]) == EMPTY
        assert await call(env, known=revisions(graph)) == EMPTY
        assert not env.cron.calls


@async_test
async def test_create_edit_and_delta_include_invalidated_links(tmp_path):
    async with world(tmp_path) as (env, head, _):
        schema = env.runtime.store.all("SELECT sql FROM sqlite_master")
        a = await call(env, "create", title="별빛", body="비밀번호: sampleValue")
        assert "sampleValue" not in str(a) and head.mem.get(a["id"]).user_confirmed
        b = await call(env, "create", title="산행", body="[[별빛]]")
        graph = await call(env)
        assert graph["edges"] == [{"from": b["id"], "to": a["id"], "kind": "link"}]
        other = await call(env, "create", title="별빛")
        delta = await call(env, known=revisions(graph))
        assert {n["id"] for n in delta["nodes"]} == {other["id"], b["id"]}
        assert delta["edges"] == []
        graph = await call(env)
        edit = dict(id=a["id"], version=a["version"], title="새 별빛", body="직접 고친 글")
        changed = await call(env, "edit", **edit)
        assert changed["version"] == a["version"] + 1
        await call(env, "edit", status=409, **edit)
        assert head.api.get_memory(a["id"])["body"] == "직접 고친 글"
        head.api.delete_memory(other["id"])
        delta = await call(env, known=revisions(graph))
        assert delta["removed"] == [other["id"]]
        assert head.mem.count() == 2
        assert env.runtime.store.all("SELECT sql FROM sqlite_master") == schema
        await call(env, "create", title="가짜", topic_id="one", status=400)
        await call(env, "create", title=" ", status=422)
        assert head.mem.count() == 2


@async_test
async def test_input_box_retry_link_one_new_point_and_undo(tmp_path):
    async with world(tmp_path) as (env, head, _):
        target = head.mem.add(kind="record", line="별자리", topic_id="one", project_id="project")
        initial = await call(env)
        # 프로젝트 이름과 같아도 묶음을 짐작하지 않는다. 동일 전송을 동시에 두 번 보낸다.
        args = dict(title="별자리 관측", body="다음 날", request_id=uuid.uuid4().hex, link_to=target.id)
        created, retry = await asyncio.gather(call(env, "create", **args), call(env, "create", **args))
        assert created == retry and head.mem.count() == 2
        mid = created["id"]
        assert head.mem.get(mid).project_id is None
        delta = await call(env, known=revisions(initial))
        assert [(n["id"], n["group"]) for n in delta["nodes"]] == [(mid, "inbox")]
        assert delta["edges"] == [{"from": mid, "to": target.id, "kind": "manual"}]
        await call(env, "create", **dict(args, title="딴 내용"), status=409)
        await call(env, "undo", id=target.id, request_id=args["request_id"], status=404)
        known = revisions(await call(env))
        assert await call(env, "undo", id=mid, request_id=args["request_id"]) == {"id": mid, "status": "removed"}
        assert set((await call(env, known=known))["removed"]) == {mid, "inbox"}
        assert await call(env) == initial
        assert not head.mem.memo_links()
        await call(env, "create", **args, status=404)
        assert head.mem.count() == 1


@async_test
async def test_group_selection_and_undo_cannot_remove_changed_or_old_memo(tmp_path):
    async with world(tmp_path) as (env, head, _):
        args = dict(title="여행", group="project", request_id=uuid.uuid4().hex)
        a = await call(env, "create", **args)
        assert head.mem.get(a["id"]).project_id == "project"
        assert (await call(env, groups=["project"]))["nodes"][0]["title"] == "여행"
        await call(env, "edit", id=a["id"], version=1, title="수정")
        await call(env, "undo", id=a["id"], request_id=args["request_id"], status=409)
        request_id = uuid.uuid4().hex
        b = await call(env, "create", **dict(args, request_id=request_id))
        env.clock.advance(301)
        await call(env, "undo", id=b["id"], request_id=request_id, status=409)
        assert head.mem.count() == 2
        assert (await env.post(PATH, {"op": "create", "title": "누락"})).status_code == 400
        await call(env, "create", title="거부", group="missing", status=404)
        assert head.mem.count() == 2


@async_test
async def test_hidden_items_cannot_affect_counts_search_links_or_detail(tmp_path):
    async with world(tmp_path) as (env, head, seed):
        public = head.mem.add(kind="record", line="공개", body="[[비공개]]", project_id="project", topic_id="one")
        before = await call(env)
        # 공개 글 자체에도 이 단어가 있다. 뒤에 같은 제목이 생겨도 검색 결과가 바뀌면 안 된다.
        assert await call(env, q="비공개") == before
        db = env.runtime.store
        seed.topic("secret", "project", 3, "숨김")
        db.run("UPDATE topics SET secret=1 WHERE id='secret'")
        seed.topic("customer", "project", 4, "숨김", origin={"kind": "customer", "hermes_session_id": "example"})
        seed.project("bank", "숨김")
        db.run("UPDATE projects SET kind='finance' WHERE id='bank'")
        seed.topic("finance", "bank", 1, "숨김")
        seed.project("support", "숨김", customer_channel={"profile": "mira", "sources": ["example"]})
        seed.session("private", "two", "mira")
        head.mem.protect_session(head.mem.session_for("two", "mira"))
        hidden = []
        for tid in ("secret", "customer", "finance", "two"):
            hidden.append(head.mem.add(kind="decision", line="비공개", body="감춘원문", topic_id=tid))
            hidden.append(head.mem.add(kind="user_fact", line="비공개", sources=(MemorySource(tid, 1, 1, ("mira",)),)))
        hidden.append(head.mem.add(kind="record", line="비공개", sensitive=True))
        hidden.append(head.mem.add(kind="project_summary", line="비공개", project_id="bank"))
        hidden.append(head.mem.add(kind="project_summary", line="비공개", project_id="support"))
        hidden.append(head.mem.add(kind="record", line="비공개"))
        head.api.delete_memory(hidden[-1].id)
        for item in hidden:
            head.mem.link(item.id, public.id, "supersedes")
            missing = await call(env, "read", id="missing", status=404)
            assert await call(env, "read", id=item.id, status=404) == missing
            assert await call(env, "edit", id=item.id, version=1, title="침범", status=404) == missing
            assert await call(env, "create", title="숨은 연결", link_to=item.id, status=404) == missing
        assert await call(env, "create", title="숨은 묶음", group="bank", status=404) == missing
        assert await call(env) == before
        assert await call(env, q="비공개") == before
        assert await call(env, q="감춘원문") == EMPTY
        assert await call(env, known=revisions(before)) == EMPTY
        assert "links" not in await call(env, "read", id=public.id)


@async_test
async def test_reopen_reuses_memory_and_retry_does_not_make_a_copy(tmp_path):
    async with make_env(tmp_path) as env:
        head = env.runtime.service.head
        head.scope.assign("default", "")
        original = head.mem.add(kind="decision", line="기존 결정", reason="note")
        schema = env.runtime.store.all("SELECT sql FROM sqlite_master")
    args = dict(request_id=uuid.uuid4().hex, title="새 메모", link_to=original.id)
    for _ in range(2):
        async with make_env(tmp_path) as env:
            owner(env)
            created = await call(env, "create", **args)
            graph = await call(env)
            assert len(graph["nodes"]) == 2
            assert graph["edges"] == [{"from": created["id"], "to": original.id, "kind": "manual"}]
            old_list = await env.get("/head/memory")
            assert old_list.json()["total"] == 2
            assert env.runtime.store.all("SELECT sql FROM sqlite_master") == schema


@async_test
async def test_revocation_removes_outgoing_edge_and_legacy_detail_does_not_reveal_it(tmp_path):
    async with world(tmp_path) as (env, head, _):
        target = head.mem.add(kind="record", line="여행", sources=(MemorySource("one", 1, 1, ("mira",)),))
        memo = await call(env, "create", title="여행 안내", link_to=target.id)
        before = await call(env)
        head.scope.set_managed("mira", False)
        delta = await call(env, known=revisions(before))
        assert delta["removed"] == [target.id] and delta["edges"] == []
        assert [n["id"] for n in delta["nodes"]] == [memo["id"]]
        assert not head.api.get_memory(memo["id"])["links"]


@async_test
async def test_scope_revocation_and_mask_before_search(tmp_path):
    async with world(tmp_path) as (env, head, _):
        item = head.mem.add(kind="record", line="비밀번호: sampleValue", body="토큰: hiddenValue",
                            sources=(MemorySource("one", 1, 1, ("mira",)),))
        graph = await call(env)
        assert graph["nodes"][0]["title"] == "비밀번호: [가림]"
        assert "hiddenValue" not in str(await call(env, "read", id=item.id))
        assert await call(env, q="hiddenValue") == EMPTY
        head.scope.set_managed("mira", False)
        assert await call(env) == EMPTY
        assert set((await call(env, known=revisions(graph)))["removed"]) == {item.id, "inbox"}
        await call(env, "read", id=item.id, status=404)
        head.scope.assign("", "")
        await call(env, status=409)


@pytest.mark.parametrize("deny", ["session", "cookie", "origin", "sec-fetch-site", "authorization", "remote"])
@async_test
async def test_no_counts_without_owner_app(tmp_path, deny):
    async with world(tmp_path, session=deny != "session") as (env, head, _):
        head.mem.add(kind="record", line="비공개")
        if deny == "cookie":
            del env.client.headers["cookie"]
        elif deny == "remote":
            env.client.base_url = "http://example.com"
        elif deny != "session":
            env.client.headers[deny] = "example"
        assert await call(env, status=400) == {"error": {"code": "invalid_request", "message": "기억 요청을 확인해 주세요."}}
        await call(env, "create", title="차단", status=400)
        assert head.mem.count() == 1


@async_test
async def test_schedule_opt_in_rechecks_topic_and_profile(tmp_path):
    async with world(tmp_path) as (env, head, _):
        job = env.cron.create("mira", CronDraft("뉴스", "할 일", "0 9 * * *"), "시험")
        env.runtime.service.schedules.book.put("mira", job, {"topic_id": "one"})
        schedule = {"profile": "mira", "job_id": job}
        path = f"/schedules/mira/{job}/notepad"
        assert (await env.put(path, {"key": "여행", "value": "토큰: sampleValue"})).status_code == 200
        assert await call(env) == EMPTY
        graph = await call(env, schedule=schedule)
        note, = graph["nodes"]
        assert note["title"] == "여행" and "sampleValue" not in str(graph)
        assert (await call(env, "read", id=note["id"], schedule=schedule))["body"] == "토큰: [가림]"
        head.scope.set_managed("mira", False)
        env.cron.calls.clear()
        await call(env, schedule=schedule, status=404)
        head.scope.set_managed("mira", True)
        env.runtime.store.run("UPDATE topics SET secret=1 WHERE id='one'")
        await call(env, schedule=schedule, status=404)
        assert not env.cron.calls


@async_test
async def test_revoke_while_rendering_discards_graph(tmp_path, monkeypatch):
    from hejo_app.head import memo_world

    async with world(tmp_path) as (env, head, _):
        head.mem.add(kind="record", line="숨김", sources=(MemorySource("one", 1, 1, ("mira",)),))
        render = memo_world._graph

        def changed(*args):
            graph = render(*args)
            head.scope.set_managed("mira", False)
            return graph

        monkeypatch.setattr(memo_world, "_graph", changed)
        assert set(await call(env, status=404)) == {"error"}


@async_test
async def test_explicit_links_only_and_hidden_groups_do_not_resolve_ambiguous_titles(tmp_path):
    async with world(tmp_path) as (env, head, _):
        a = head.mem.add(kind="record", line="지도", project_id="project")
        head.mem.add(kind="decision", line="지도")
        b = head.mem.add(kind="record", line="산행", project_id="project",
                         body=f"[[지도]] [지도](hejo://memory/{a.id}) @[[지도]] @[[산행]]")
        graph = await call(env, groups=["project"])
        assert {(e["kind"], e["from"], e["to"]) for e in graph["edges"]} == {
            ("link", b.id, a.id), ("project", b.id, a.id)}
        head.mem.update(b.id, body=f"[[{a.id}]] [[{a.id}]] @[[지도]]")
        assert (await call(env, groups=["project"]))["edges"] == graph["edges"]


@async_test
async def test_schedule_link_to_former_member_is_not_read(tmp_path):
    async with world(tmp_path) as (env, head, _):
        job = env.cron.create("mira", CronDraft("뉴스", "할 일", "0 9 * * *"), "시험")
        env.runtime.service.schedules.book.put("mira", job, {"topic_id": "one"})
        env.runtime.store.run("DELETE FROM project_members WHERE project_id='project'")
        env.cron.calls.clear()
        await call(env, schedule={"profile": "mira", "job_id": job}, status=404)
        assert not env.cron.calls


@async_test
async def test_schedule_binding_is_checked_again_after_read(tmp_path, monkeypatch):
    async with world(tmp_path) as (env, head, _):
        job = env.cron.create("mira", CronDraft("뉴스", "할 일", "0 9 * * *"), "시험")
        book = env.runtime.service.schedules.book
        book.put("mira", job, {"topic_id": "one"})
        original = env.cron.notes

        def moved(profile, job_id):
            result = original(profile, job_id)
            book.put(profile, job_id, {"topic_id": "two"})
            return result

        monkeypatch.setattr(env.cron, "notes", moved)
        response = await call(env, schedule={"profile": "mira", "job_id": job}, status=404)
        assert set(response) == {"error"}


@async_test
async def test_3000_nodes_sparse_no_bodies_and_one_edit(tmp_path):
    async with world(tmp_path) as (env, head, _):
        with head.mem.txn():
            for i in range(3000):
                item = head.mem.add(kind="record", line=f"여행 {i}", body="원문" * 900, topic_id="one", project_id="project")
        graph = await call(env)
        assert len(graph["nodes"]) == 3000 and len(graph["edges"]) == 5998
        assert graph["groups"][0]["count"] == 3000
        wire = json.dumps(graph, ensure_ascii=False).encode()
        assert b"body" not in wire and len(wire) < 1_000_000
        head.mem.update(item.id, body="변경")
        delta = await call(env, known=revisions(graph))
        assert [row["id"] for row in delta["nodes"]] == [item.id]
        assert not delta["groups"] and not delta["removed"]
