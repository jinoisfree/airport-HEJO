"""개발 중인 짝이 있는 헤드 주제의 목록 분류와, 프로젝트 삭제로 짝이 풀린 헤드 주제의 갱신 이벤트.

보호하는 계약: 6절 주제 목록의 `filter`·`counts`(반영 전인 짝이 있으면 active), 11.3절 `topic.updated`.
개발 작업 서비스는 대역이다(저장·판정은 `tests/studio/test_head_link.py`, 실제 조립은 `test_head_dev_integration.py`가 다룬다)."""

from __future__ import annotations

from typing import Any

import pytest

from harness import async_test, make_env, new_topic
from hejo_app.studio.development import JobService

FILTERS = ("all", "active", "done")


def patch_live(monkeypatch, *topic_ids: str) -> list[Any]:
    """`JobService.head_live`를 대역으로 바꾼다. 받은 연결의 목록을 돌려준다."""
    calls: list[Any] = []

    def head_live(db):
        calls.append(db)
        return set(topic_ids)

    monkeypatch.setattr(JobService, "head_live", staticmethod(head_live), raising=False)
    return calls


async def topics(env, pid: str, flt: str, **query: Any) -> dict[str, Any]:
    return await env.ok(await env.get(f"/projects/{pid}/topics", filter=flt, **query))


async def listing(env, pid: str, **query: Any) -> dict[str, dict[str, Any]]:
    return {flt: await topics(env, pid, flt, **query) for flt in FILTERS}


def ids(page: dict[str, Any]) -> list[str]:
    return [t["id"] for t in page["items"]]


# -- 필터와 개수 (AC-28) -----------------------------------------------------------------------------------------------
@async_test
async def test_departed_topic_with_a_live_link_is_active_and_not_done(tmp_path, monkeypatch):
    async with make_env(tmp_path / "h") as env:
        pid, head = await new_topic(env, title="헤드 주제")
        other = (await env.ok(await env.post(f"/projects/{pid}/topics", {"title": "끝난 주제"}), 201))["id"]
        calls = patch_live(monkeypatch, head, "topic_elsewhere")  # 다른 프로젝트의 짝은 이 목록과 무관하다
        got = await listing(env, pid)
        assert ids(got["active"]) == [head] and ids(got["done"]) == [other]
        assert all(page["counts"] == {"all": 2, "active": 1, "done": 1} for page in got.values())
        assert got["active"]["items"][0]["status"] == "DEPARTED"  # 주제 자신의 상태 값은 그대로다
        assert calls == [env.runtime.store.conn] * len(FILTERS)  # 요청마다 한 번만 읽는다


@async_test
async def test_all_filter_and_its_shape_do_not_change_with_a_live_link(tmp_path, monkeypatch):
    async with make_env(tmp_path / "h") as env:
        pid, head = await new_topic(env, title="헤드 주제")
        other = (await env.ok(await env.post(f"/projects/{pid}/topics", {"title": "끝난 주제"}), 201))["id"]
        patch_live(monkeypatch)
        before = await topics(env, pid, "all")
        patch_live(monkeypatch, head)
        after = await topics(env, pid, "all")
        assert ids(after) == [other, head] and after["items"] == before["items"]
        assert set(after) == set(before) and after["counts"]["all"] == before["counts"]["all"] == 2


@async_test
async def test_without_a_live_link_topics_follow_their_own_status(tmp_path, monkeypatch):
    async with make_env(tmp_path / "h") as env:
        pid, tid = await new_topic(env)
        patch_live(monkeypatch, tid)
        assert ids(await topics(env, pid, "active")) == [tid]
        patch_live(monkeypatch)  # 반영됐거나 짝이 풀렸다
        got = await listing(env, pid)
        assert ids(got["active"]) == [] and ids(got["done"]) == [tid]
        assert got["done"]["counts"] == {"all": 1, "active": 0, "done": 1}


@async_test
async def test_topic_active_by_itself_is_counted_once_with_or_without_a_link(tmp_path, monkeypatch):
    async with make_env(tmp_path / "h") as env:
        pid, tid = await new_topic(env)
        monkeypatch.setattr("hejo_app.service.status.topic_status_map", lambda *_args: {tid: "PAGING"})
        for live in ((), (tid,)):
            patch_live(monkeypatch, *live)
            got = await listing(env, pid)
            assert ids(got["active"]) == [tid] and ids(got["done"]) == []
            assert got["active"]["counts"] == {"all": 1, "active": 1, "done": 0}


@async_test
async def test_failing_live_read_falls_back_to_the_topics_own_status(tmp_path, monkeypatch):
    async with make_env(tmp_path / "h") as env:
        pid, tid = await new_topic(env)
        patch_live(monkeypatch)
        expected = await listing(env, pid)

        def broken(_db):
            raise RuntimeError("개발 작업 읽기 실패")

        monkeypatch.setattr(JobService, "head_live", staticmethod(broken), raising=False)
        got = await listing(env, pid)
        for flt in FILTERS:
            assert got[flt]["items"] == expected[flt]["items"] and got[flt]["counts"] == expected[flt]["counts"]
        assert ids(got["done"]) == [tid]


@async_test
async def test_archived_topic_with_a_live_link_stays_out_of_counts_and_the_default_list(tmp_path, monkeypatch):
    async with make_env(tmp_path / "h") as env:
        pid, tid = await new_topic(env)
        await env.ok(await env.post(f"/topics/{tid}/archive"))
        patch_live(monkeypatch, tid)
        got = await listing(env, pid)
        assert all(ids(page) == [] and page["counts"] == {"all": 0, "active": 0, "done": 0} for page in got.values())
        shown = await listing(env, pid, include_archived="true")
        assert ids(shown["active"]) == [tid] and ids(shown["done"]) == []
        assert shown["active"]["counts"] == {"all": 0, "active": 0, "done": 0}


@async_test
async def test_active_pages_with_live_links_keep_order_and_cursor(tmp_path, monkeypatch):
    async with make_env(tmp_path / "h") as env:
        pid, first = await new_topic(env, title="1")
        made = [first] + [(await env.ok(await env.post(f"/projects/{pid}/topics", {"title": str(n)}), 201))["id"] for n in range(2, 6)]
        patch_live(monkeypatch, made[0], made[2], made[4])
        page = await topics(env, pid, "active", limit=2)
        assert ids(page) == [made[4], made[2]]
        assert ids(await topics(env, pid, "active", limit=2, after=page["page"]["after"])) == [made[0]]


# -- 프로젝트 삭제 뒤 알림 (S3) ----------------------------------------------------------------------------------------
def patch_unlink(monkeypatch, result: Any) -> None:
    monkeypatch.setattr(JobService, "unlink_head_project", staticmethod(lambda _db, _project_id: result), raising=False)


@async_test
async def test_project_delete_announces_each_remaining_head_topic_once_after_commit(tmp_path, monkeypatch):
    async with make_env(tmp_path / "h") as env:
        _pid, one = await new_topic(env, name="하나")
        _pid2, two = await new_topic(env, name="둘")
        lead_pid, _lead = await new_topic(env, name="팀장 대화")
        store, bus = env.runtime.store, env.runtime.bus
        patch_unlink(monkeypatch, [one, two])
        at_emit: list[tuple[bool, bool]] = []
        emit = bus.emit

        def spy(*args, **kwargs):
            at_emit.append((store.conn.in_transaction, store.one("SELECT 1 FROM projects WHERE id = ?", (lead_pid,)) is None))
            return emit(*args, **kwargs)

        monkeypatch.setattr(bus, "emit", spy)
        seq = bus.last_seq
        assert await env.ok(await env.delete(f"/projects/{lead_pid}")) == {"id": lead_pid, "deleted": True}
        events = bus.replay_after(seq)
        assert [(e.type, e.data["topic"]["id"], e.data["reason"], e.data["takeoff"]) for e in events] == [
            ("topic.updated", one, "status", False), ("topic.updated", two, "status", False)]
        assert at_emit == [(False, True)] * 2  # 커밋이 끝나고 프로젝트가 사라진 뒤에 낸다
        # 이벤트만 낸다: 헤드 주제에 글이나 전달을 만들지 않는다
        assert store.scalar("SELECT COUNT(*) FROM messages") == store.scalar("SELECT COUNT(*) FROM deliveries") == 0


@pytest.mark.parametrize("result", [None, []])
@async_test
async def test_project_delete_without_remaining_head_topics_announces_nothing(tmp_path, monkeypatch, result):
    async with make_env(tmp_path / "h") as env:
        await new_topic(env, name="남는 프로젝트")
        pid, _tid = await new_topic(env, name="지울 프로젝트")
        patch_unlink(monkeypatch, result)
        seq = env.runtime.bus.last_seq
        await env.ok(await env.delete(f"/projects/{pid}"))
        assert env.runtime.bus.replay_after(seq) == []


@async_test
async def test_failed_announcement_does_not_fail_the_project_delete(tmp_path, monkeypatch):
    async with make_env(tmp_path / "h") as env:
        _pid, head = await new_topic(env, name="하나")
        lead_pid, _lead = await new_topic(env, name="팀장 대화")
        patch_unlink(monkeypatch, ["topic_gone", head])

        def broken(*_args, **_kwargs):
            raise RuntimeError("방출 실패")

        monkeypatch.setattr(env.runtime.bus, "emit", broken)
        assert await env.ok(await env.delete(f"/projects/{lead_pid}")) == {"id": lead_pid, "deleted": True}
        assert env.runtime.store.one("SELECT 1 FROM projects WHERE id = ?", (lead_pid,)) is None


@async_test
async def test_rolled_back_project_delete_announces_nothing(tmp_path, monkeypatch):
    async with make_env(tmp_path / "h") as env:
        _pid, head = await new_topic(env, name="하나")
        lead_pid, _lead = await new_topic(env, name="팀장 대화")
        patch_unlink(monkeypatch, [head])

        def broken(*_args):
            raise RuntimeError("삭제 실패")

        monkeypatch.setattr("hejo_app.service.topic_title.clear_project", broken)
        seq = env.runtime.bus.last_seq
        assert (await env.delete(f"/projects/{lead_pid}")).status_code == 500
        assert env.runtime.bus.replay_after(seq) == []
        assert env.runtime.store.one("SELECT 1 FROM projects WHERE id = ?", (lead_pid,)) is not None
