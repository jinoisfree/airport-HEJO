"""T-02: 아티팩트 저장소와 서버 경로(계약 5·6·7·10절). 기대값은 계약과 손으로 만든 자료에서 가져온다."""

from __future__ import annotations

import base64
import json
import sqlite3
from datetime import datetime

import pytest

from harness import TestClock, async_test, make_env, shape_diff
from hejo_app import errors
from hejo_app.artifacts import files
from hejo_app.artifacts.files import FileBlob
from hejo_app.artifacts.repo import ArtifactContext, ArtifactRepo, NewVersion
from hejo_app.clock import next_daily
from hejo_app.constants import CURSOR_TTL_SECONDS, PAGE_MAX_BYTES
from hejo_app.store import Store
from seed import EXAMPLES

DAY = 24 * 3600


class World:
    """프로젝트 둘(p1: mira·atlas, p2: mira)과 주제 셋(t1·t2는 p1, t3은 p2). 고객·금융은 이 저장소의 일이 아니다."""

    def __init__(self, store: Store):
        self.store, self.repo, self.clock = store, ArtifactRepo(store), store.clock
        self.n = 0
        for pid, name, members in (("p1", "여행", ("mira", "atlas")), ("p2", "연구", ("mira",))):
            store.run("INSERT INTO projects(id, name, created_at, updated_at) VALUES (?, ?, 't', 't')", (pid, name))
            for profile in members:
                store.run("INSERT INTO project_members(project_id, profile, display_name, joined_at) VALUES (?, ?, ?, 't')",
                          (pid, profile, profile))
        for tid, pid, flight in (("t1", "p1", 1), ("t2", "p1", 2), ("t3", "p2", 31)):
            store.run("INSERT INTO topics(id, project_id, flight_no, title, created_at, updated_at) VALUES (?, ?, ?, 'x', 't', 't')",
                      (tid, pid, flight))
            for profile in ("mira", "atlas"):
                store.run("INSERT INTO topic_sessions(id, topic_id, profile, created_at) VALUES (?, ?, ?, 't')",
                          (f"s-{tid}-{profile}", tid, profile))

    def ask(self, topic: str = "t1", profile: str = "mira", *, state: str = "queued", context: ArtifactContext | None = None,
            text: str = "부탁") -> str:
        """사용자 글과 전달 하나. 글 번호를 돌려준다(전달은 `d-<글>`, 답은 `r-<글>`)."""
        self.n += 1
        mid = f"m{self.n}"
        self.store.run("INSERT INTO messages(id, topic_id, seq, author_kind, text, state, created_at) VALUES (?, ?, ?, 'user', ?, 'completed', 't')",
                       (mid, topic, self.n * 2, text))
        if context is not None:
            with self.store.txn():
                self.repo.add_request(mid, topic, context)
        self.deliver(mid, topic, profile, state, f"d-{mid}")
        self.store.run("INSERT INTO messages(id, topic_id, seq, author_kind, author_profile, delivery_id, state, created_at) "
                       "VALUES (?, ?, ?, 'agent', ?, ?, 'completed', 't')", (f"r-{mid}", topic, self.n * 2 + 1, profile, f"d-{mid}"))
        return mid

    def follow(self, mid: str, state: str = "running", *, topic: str = "t1", profile: str = "mira") -> str:
        """그 글에 이어진 후속 전달 하나와 그 답. 답 번호를 돌려준다."""
        self.n += 1
        did, reply = f"f{self.n}", f"rf{self.n}"
        self.store.run(
            "INSERT INTO deliveries(id, message_id, topic_id, project_id, recipient_profile, topic_session, state, reply_message_id, "
            "created_at, follow_up_of) VALUES (?, ?, ?, 'p', ?, ?, ?, ?, 't', ?)",
            (did, mid, topic, profile, f"s-{topic}-{profile}", state, reply, f"d-{mid}"))
        self.store.run("INSERT INTO messages(id, topic_id, seq, author_kind, author_profile, delivery_id, state, created_at) "
                       "VALUES (?, ?, ?, 'agent', ?, ?, 'completed', 't')", (reply, topic, self.n * 2 + 1, profile, did))
        return reply

    def deliver(self, mid: str, topic: str, profile: str, state: str, did: str) -> None:
        self.store.run(
            "INSERT INTO deliveries(id, message_id, topic_id, project_id, recipient_profile, topic_session, state, reply_message_id, "
            "error_code, error_message, created_at) VALUES (?, ?, ?, 'p', ?, ?, ?, ?, ?, ?, 't')",
            (did, mid, topic, profile, f"s-{topic}-{profile}", state, f"r-{mid}",
             "hermes_error" if state == "failed" else None, "실패" if state == "failed" else None))

    def finish(self, mid: str, state: str = "done") -> None:
        self.store.run("UPDATE deliveries SET state = ? WHERE message_id = ?", (state, mid))

    def save(self, slug: str = "plan", content: str = "내용", *, topic: str = "t1", profile: str = "mira", kind: str = "document",
             title: str | None = None, note: str = "", blob: FileBlob | None = None) -> str:
        """직원 답 하나로 저장하고 아티팩트 id를 돌려준다."""
        mid = self.ask(topic, profile, state="done")
        self.repo.record(topic_id=topic, profile=profile, message_id=f"r-{mid}",
                         items=[NewVersion(slug, kind, title or slug, note, content, blob)])
        return self.store.scalar("SELECT id FROM artifacts WHERE topic_id = ? AND slug = ? AND trashed_at IS NULL", (topic, slug))

    def slugs(self, **query: str) -> list[str]:
        return [a["slug"] for a in self.repo.list(query)["items"]]

    def do(self, action: str, *ids: str, **extra: str) -> list[str]:
        return self.repo.batch({"action": action, "ids": list(ids), **extra})["ids"]


@pytest.fixture
def world(tmp_path):
    store = Store(tmp_path / "hejo_app" / "hejo.db", TestClock())
    store.run("PRAGMA synchronous = OFF")  # 작은 트랜잭션이 많아 디스크를 기다리는 시간이 대부분이다
    yield World(store)
    store.close()


def fails(status: int, code: str, call, *args, **details) -> None:
    with pytest.raises(errors.ApiError) as caught:
        call(*args)
    assert (caught.value.status, caught.value.code) == (status, code)
    for key, value in details.items():
        assert (caught.value.details or {}).get(key) == value


REVISE = lambda aid, version=1, quote=None: ArtifactContext("revise", aid, version, quote)  # noqa: E731
CSV = FileBlob("report.csv", "text/csv", b"name,value\r\na,1\r\nb,2\r\n")


# -- 저장과 판 --------------------------------------------------------------------------------------------------------
def test_same_slug_makes_next_version_and_same_content_does_not(world):
    aid = world.save("plan", "하나", title="일정")
    assert world.save("plan", "둘", title="새 일정", note="비 올 때") == aid
    again = world.ask(state="done")
    assert world.repo.record(topic_id="t1", profile="mira", message_id=f"r-{again}",
                             items=[NewVersion("plan", "document", "또 다른 제목", "", "둘")]) == 0
    # 새 판은 없지만 그 답은 이미 있던 판으로 이어진다. 한 번 더 저장해도 하나다
    linked = [(r["slug"], r["version"]) for r in world.repo.refs(f"r-{again}")]
    assert linked == [("plan", world.repo.row(aid)["version"])]
    # 내용이 같다고 '결과물이 없어요'가 남지 않는다
    assert world.repo.list({})["requests"] == []
    d = world.repo.detail(aid)
    assert [(v["version"], v["origin"], v["note"], v["size"], v["message_id"]) for v in d["versions"]] == [
        (2, "agent", "비 올 때", 1, "r-m2"), (1, "agent", "", 2, "r-m1")]
    assert (d["artifact"]["title"], d["artifact"]["version"], d["artifact"]["opened_version"]) == ("새 일정", 2, 0)
    assert d["latest"]["content"] == "둘" and world.repo.content(aid, 1)["content"] == "하나"
    assert world.repo.row(aid)["told_version"] == 2
    # 다른 주제의 같은 slug는 다른 아티팩트다
    assert world.save("plan", "하나", topic="t2") != aid


def test_new_version_follows_kind_and_keeps_title_the_user_chose(world):
    aid = world.save("plan", "a,b", title="처음")
    world.repo.patch(aid, {"title": "  내가 정한 이름  "})
    world.save("plan", "a,b", kind="table", title="직원이 바꾼 이름")  # 내용이 같아도 종류가 다르면 새 판
    art = world.repo.detail(aid)["artifact"]
    assert (art["title"], art["kind"], art["version"]) == ("내가 정한 이름", "table", 2)
    assert world.repo.content(aid, 1)["kind"] == "document"


def test_file_versions_compare_bytes_and_revert_copies_the_file(world):
    aid = world.save("report", "", kind="file", blob=CSV)
    world.save("report", "", kind="file", blob=CSV)
    assert world.repo.row(aid)["version"] == 1
    world.save("report", "", kind="file", blob=FileBlob("report.csv", "text/csv", b"x"))
    d = world.repo.detail(aid)
    assert [v["size"] for v in d["versions"]] == [1, 22]
    assert d["artifact"]["file"] == {"name": "report.csv", "mime": "text/csv", "size": 1} and d["artifact"]["preview"] == ""
    fails(400, "invalid_request", world.repo.add_version, aid, {"base_version": 2, "content": "글"}, field="content")
    d, made = world.repo.add_version(aid, {"base_version": 2, "revert_to": 1})
    assert made and world.repo.blob(aid, 3) == CSV and d["latest"]["file"]["size"] == 22
    assert world.repo.text_of(aid, 3)["file_name"] == "report.csv"
    doc = world.save("doc")
    fails(400, "invalid_request", world.repo.blob, doc, 1, field="version")


def test_record_saves_all_or_nothing_and_refs_keep_order(world):
    mid = world.ask(state="done")
    good, broken = NewVersion("b", "document", "B", "", "1"), NewVersion("c", "없는 종류", "C", "", "1")
    with pytest.raises(sqlite3.IntegrityError):
        world.repo.record(topic_id="t1", profile="mira", message_id=f"r-{mid}", items=[good, broken])
    assert world.repo.list({})["total"] == 0
    second = NewVersion("a", "web", "A", "", "<html>")
    assert world.repo.record(topic_id="t1", profile="mira", message_id=f"r-{mid}", items=[good, second]) == 2
    refs = world.repo.refs(f"r-{mid}")
    assert [(r["slug"], r["kind"], r["title"], r["version"]) for r in refs] == [("b", "document", "B", 1), ("a", "web", "A", 1)]
    assert set(refs[0]) == {"artifact_id", "version", "slug", "kind", "title"}
    assert world.repo.record(topic_id="없음", profile="mira", message_id="x", items=[good]) == 0


def test_direct_edit_checks_base_version_busy_and_content(world):
    aid = world.save("plan", "하나")
    d, made = world.repo.add_version(aid, {"base_version": 1, "content": "둘\r\n셋"})
    assert made and d["latest"]["content"] == "둘\n셋" and d["latest"]["origin"] == "user"
    assert (d["artifact"]["version"], d["artifact"]["opened_version"], d["versions"][0]["message_id"]) == (2, 2, None)
    fails(409, "artifact_version_conflict", world.repo.add_version, aid, {"base_version": 1, "content": "넷"}, version=2)
    assert world.repo.add_version(aid, {"base_version": 2, "content": "둘\n셋"})[1] is False
    assert world.repo.row(aid)["version"] == 2
    for body, field in (({"base_version": 2}, "content"), ({"base_version": 2, "content": "a", "revert_to": 1}, "content"),
                        ({"base_version": True, "content": "a"}, "base_version"), ({"base_version": 2, "content": " \n"}, "content"),
                        ({"base_version": 2, "content": "가" * 100_001}, "content"), ({"base_version": 2, "content": "a", "x": 1}, "x")):
        fails(400, "invalid_request", world.repo.add_version, aid, body, field=field)
    mid = world.ask(context=REVISE(aid, 2), state="running")
    fails(409, "artifact_busy", world.repo.add_version, aid, {"base_version": 2, "content": "넷"}, artifact_id=aid)
    fails(409, "artifact_busy", world.repo.add_version, aid, {"base_version": 2, "revert_to": 1})
    world.finish(mid)
    # 고치기가 아닌 일반 글에 답하는 중에도 막는다. 다른 직원이나 다른 대화의 답은 상관없다
    chat = world.ask(state="running")
    fails(409, "artifact_busy", world.repo.add_version, aid, {"base_version": 2, "content": "넷"}, artifact_id=aid)
    world.finish(chat)
    world.ask(profile="atlas", state="running")
    world.ask(topic="t2", state="running")
    world.ask(state="queued")
    assert world.repo.add_version(aid, {"base_version": 2, "content": "넷"})[1] is True
    assert world.repo.add_version(aid, {"base_version": 3, "content": "가" * 100_000})[1] is True
    fails(404, "artifact_not_found", world.repo.add_version, "art_x", {"base_version": 1, "content": "a"}, artifact_id="art_x")


def test_revert_makes_a_new_version_and_keeps_old_ones(world):
    aid = world.save("plan", "a,b", kind="table")
    world.save("plan", "# 글", kind="document")
    d, made = world.repo.add_version(aid, {"base_version": 2, "revert_to": 1})
    assert made and [(v["version"], v["origin"], v["note"]) for v in d["versions"]] == [
        (3, "revert", "1판으로 되돌림"), (2, "agent", ""), (1, "agent", "")]
    assert (d["latest"]["content"], d["latest"]["kind"], d["artifact"]["kind"]) == ("a,b", "table", "table")
    assert world.repo.content(aid, 2)["content"] == "# 글"
    assert world.repo.add_version(aid, {"base_version": 3, "revert_to": 3})[1] is False
    fails(404, "artifact_version_not_found", world.repo.add_version, aid, {"base_version": 3, "revert_to": 9}, version=9)
    fails(404, "artifact_version_not_found", world.repo.content, aid, 4, version=4)


def test_user_edits_reach_the_agent_once(world):
    first, second = world.save("a", "1"), world.save("b", "1")
    world.save("c", "1", profile="atlas")
    assert world.repo.untold("t1", "mira") == []
    world.repo.add_version(second, {"base_version": 1, "content": "2"})
    world.repo.add_version(first, {"base_version": 1, "content": "2"})
    world.repo.add_version(first, {"base_version": 2, "revert_to": 1})
    waiting = world.repo.untold("t1", "mira")
    assert [(w["slug"], w["version"], w["content"], w["latest"]) for w in waiting] == [("b", 2, "2", True), ("a", 3, "1", True)]
    assert world.repo.untold("t1", "atlas") == [] and world.repo.untold("t2", "mira") == []
    world.repo.mark_told([(first, 3), (second, 2)])
    world.repo.mark_told([(first, 1)])  # 뒤로 가지 않는다
    assert world.repo.untold("t1", "mira") == [] and world.repo.row(first)["told_version"] == 3
    world.repo.add_version(second, {"base_version": 2, "content": "3"})
    world.do("trash", second)
    assert world.repo.untold("t1", "mira") == []
    assert world.repo.text_of(first, 1)["latest"] is False and world.repo.text_of(first, 9) is None


# -- 목록 -----------------------------------------------------------------------------------------------------------
def test_filters_counts_and_totals(world):
    doc = world.save("doc", topic="t1")
    table = world.save("table", "a,b", topic="t2", kind="table")
    web = world.save("web", "<html>", topic="t3", kind="web")
    gone = world.save("gone", topic="t1")
    world.do("open", doc)
    world.do("pin", table, gone)
    world.do("trash", gone)
    world.repo.patch(web, {"daily": True})
    listing = world.repo.list({})
    assert listing["counts"] == {
        "all": 3, "unread": 2, "pinned": 1, "daily": 1, "trash": 1,
        "kinds": {"document": 1, "table": 1, "web": 1, "image": 0, "file": 0},
        "projects": [{"project_id": "p1", "name": "여행", "count": 2}, {"project_id": "p2", "name": "연구", "count": 1}]}
    assert world.slugs() == ["web", "table", "doc"]
    for query, expected in (({"view": "unread"}, ["web", "table"]), ({"view": "pinned"}, ["table"]), ({"view": "daily"}, ["web"]),
                            ({"view": "trash"}, ["gone"]), ({"kind": "table"}, ["table"]), ({"project_id": "p1"}, ["table", "doc"]),
                            ({"topic_id": "t1,t3"}, ["web", "doc"]), ({"project_id": "p1", "kind": "web"}, []),
                            ({"topic_id": "없음"}, []), ({"collection_id": "없음"}, [])):
        assert world.slugs(**query) == expected, query
        assert world.repo.list({**query, "limit": "1"})["total"] == len(expected), query
        assert world.repo.list(query)["counts"] == listing["counts"]


@pytest.mark.parametrize("query, field", [
    ({"sort": "size"}, "sort"), ({"kind": "pdf"}, "kind"), ({"view": "all"}, "view"), ({"before": "x"}, "before"),
    ({"topic_id": ",".join(f"t{i}" for i in range(101))}, "topic_id"), ({"topic_id": "a,,b"}, "topic_id"), ({"project_id": ""}, "project_id"),
    ({"q": ""}, "q"), ({"q": "가" * 201}, "q"), ({"profiles": "mira"}, "profiles"), ({"limit": "0"}, "limit"), ({"limit": "x"}, "limit")])
def test_bad_queries_are_rejected(world, query, field):
    fails(400, "invalid_request", world.repo.list, query, field=field)


def test_search_title_content_flight_and_profiles(world):
    world.save("one", "# 정리\n\n2단 레이아웃을 권합니다.", title="Trip Plan")
    world.save("two", "x" * 300 + " 앞글 100%_할인 뒷글 " + "y" * 300, title="가격", topic="t3")
    world.save("three", "없음", title="기타", profile="atlas")
    assert world.slugs(q="trip") == ["one"] and world.slugs(q="hj031") == ["two"]
    assert world.slugs(q="권합", profiles="atlas,nova") == ["three", "one"]
    found = world.repo.list({"q": "권합"})["items"][0]
    assert found["match"] == "정리 2단 레이아웃을 권합니다."
    assert world.repo.list({"q": "trip"})["items"][0]["match"] is None and world.repo.list({})["items"][0]["match"] is None
    snippet = world.repo.list({"q": "100%_"})["items"][0]["match"]
    assert "앞글 100%_할인 뒷글" in snippet and len(snippet) < 200
    # LIKE의 특수 글자는 글자 그대로 찾는다
    assert world.slugs(q="%") == ["two"] and world.slugs(q="_") == ["two"] and world.slugs(q="\\") == []
    assert world.slugs(q="100%할인") == [] and world.slugs(q="' OR 1=1 --") == []


def test_search_looks_only_at_the_latest_version(world):
    world.save("plan", "예전 낱말")
    world.save("plan", "새 글")
    assert world.slugs(q="예전") == [] and world.slugs(q="새 글") == ["plan"]


def test_sorts_follow_versions_and_names(world):
    world.save("a", title="나비")
    world.save("b", title="가방")
    world.save("c", title="나비")
    world.save("a", "둘", title="나비")
    assert world.slugs() == ["a", "c", "b"] and world.slugs(sort="oldest") == ["b", "c", "a"]
    assert world.slugs(sort="title") == ["b", "a", "c"]  # 이름이 같으면 먼저 만든 것부터
    world.repo.patch(world.save("d", title="바다"), {"title": "가가"})
    assert world.slugs() == ["d", "a", "c", "b"]


@pytest.mark.parametrize("sort", ["recent", "oldest", "title"])
def test_pages_have_no_gap_or_duplicate(world, sort):
    for i in range(7):
        world.save(f"s{i}", title=["나", "가", "나", "다", "가", "나", "나"][i])
    everything = world.slugs(sort=sort)
    assert len(everything) == 7
    first = world.repo.list({"sort": sort, "limit": "3"})
    seen, after = [a["slug"] for a in first["items"]], first["page"]["after"]
    while after is not None:
        page = world.repo.list({"sort": sort, "limit": "3", "after": after})
        assert page["total"] == 7 and page["page"]["limit"] == 3
        seen += [a["slug"] for a in page["items"]]
        after = page["page"]["after"]
    assert seen == everything
    # 기준 항목이 사라져도 그 자리부터 이어진다
    world.store.run("DELETE FROM artifacts WHERE slug = ?", (everything[2],))
    rest = world.repo.list({"sort": sort, "after": first["page"]["after"]})["items"]
    assert [a["slug"] for a in rest] == everything[3:]


def test_cursor_is_bound_to_query_and_expires(world):
    for i in range(3):
        world.save(f"s{i}", title=f"제목{i}")
    for sort in ("recent", "title"):
        after = world.repo.list({"sort": sort, "limit": "1", "q": "제목"})["page"]["after"]
        assert len(world.repo.list({"sort": sort, "q": "제목", "after": after})["items"]) == 2
        for other in ({"sort": sort}, {"sort": "oldest", "q": "제목"}, {"sort": sort, "q": "제목", "view": "unread"},
                      {"sort": sort, "q": "제목", "topic_id": "t1"}):
            fails(400, "invalid_cursor", world.repo.list, {**other, "after": after})
        for broken in ("", "!!", "e30", after[:-4]):
            fails(400, "invalid_cursor", world.repo.list, {"sort": sort, "q": "제목", "after": broken})
        world.clock.advance(CURSOR_TTL_SECONDS + 1)
        fails(410, "cursor_expired", world.repo.list, {"sort": sort, "q": "제목", "after": after}, reason="ttl")
    after = world.repo.list({"limit": "1"})["page"]["after"]
    world.store.run("UPDATE meta SET value = 'other' WHERE key = 'db_epoch'")
    fails(410, "cursor_expired", world.repo.list, {"after": after}, reason="epoch")


def test_page_limits_and_byte_cap(world):
    # 목록 한 항목에서 가장 큰 것은 내용 앞부분과 검색 앞뒤 글이다. 이모지 하나가 JSON에서 4바이트다.
    for i in range(41):
        world.save(f"s{i}", "😀" * 700, title="😀" * 120)
    assert len(world.repo.list({})["items"]) == 24
    page = world.repo.list({"limit": "100"})
    assert page["page"]["limit"] == 40 and len(page["items"]) == 40 and page["page"]["bytes_capped"] is False
    assert len(json.dumps(page["items"], ensure_ascii=False).encode()) < PAGE_MAX_BYTES
    assert all(len(a["preview"]) == 600 for a in page["items"])
    # 묶음이 아주 많이 붙은 항목으로 상한을 넘긴다
    world.store.run("WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 900) "
                    "INSERT INTO artifact_collections(id, name, created_at) SELECT printf('acol_%010d', i), 'x', 't' FROM n")
    world.store.run("INSERT INTO artifact_collection_items SELECT c.id, a.id FROM artifact_collections c, artifacts a")
    capped = world.repo.list({"limit": "40"})
    assert capped["page"]["bytes_capped"] and 1 <= len(capped["items"]) < 40 and capped["page"]["after"]
    following = world.repo.list({"limit": "40", "after": capped["page"]["after"]})["items"]
    assert following[0]["slug"] == f"s{40 - len(capped['items'])}"


# -- 요청 상태 --------------------------------------------------------------------------------------------------------
def test_request_states_follow_the_last_delivery(world):
    aid = world.save("plan", "하나", title="일정")
    create = world.ask(context=ArtifactContext("create"), text="표 " + "가" * 100)
    revise = world.ask(context=REVISE(aid, 1, "고른 글"), state="running")
    assert world.repo.request(revise) == {"mode": "revise", "artifact_id": aid, "version": 1, "quote": "고른 글"}
    assert world.repo.request(create) == {"mode": "create", "artifact_id": None, "version": None, "quote": None}
    assert world.repo.request("없음") is None

    def states() -> list[tuple[str, str]]:
        return [(r["message_id"], r["state"]) for r in world.repo.list({})["requests"]]

    assert states() == [(revise, "working"), (create, "working")]
    first, second = world.repo.list({})["requests"]
    assert (first["title"], first["artifact_id"], first["profile"], first["flight_code"]) == ("일정", aid, "mira", "HJ001")
    assert (second["title"], second["delivery_id"], second["project_name"]) == ("표 " + "가" * 58, f"d-{create}", "여행")
    assert world.repo.detail(aid)["working"]["message_id"] == revise
    world.finish(create, "failed")
    world.store.run("UPDATE deliveries SET error_code = 'interrupted', error_message = '멈춤' WHERE message_id = ?", (create,))
    assert world.repo.list({})["requests"][1]["error"] == {"code": "interrupted", "message": "멈춤"}
    world.deliver(create, "t1", "mira", "queued", "d-retry")  # 다시 시도
    again = world.repo.list({})["requests"][1]
    assert (again["state"], again["delivery_id"], again["error"]) == ("working", "d-retry", None)
    world.finish(create)
    world.finish(revise)
    assert states() == [(revise, "empty"), (create, "empty")] and world.repo.detail(aid)["working"] is None
    world.repo.record(topic_id="t1", profile="mira", message_id=f"r-{revise}", items=[NewVersion("plan", "document", "일정", "", "둘")])
    assert states() == [(create, "empty")]


def test_follow_up_keeps_the_request_working_but_never_becomes_the_one_to_retry(world):
    def shown() -> list[tuple[str, str]]:
        return [(r["state"], r["delivery_id"]) for r in world.repo.list({})["requests"]]

    def end(state: str) -> None:
        world.store.run("UPDATE deliveries SET state = ? WHERE follow_up_of IS NOT NULL AND state = 'running'", (state,))

    asked = world.ask(context=ArtifactContext("create"), state="done")
    first = world.follow(asked)
    assert shown() == [("working", f"d-{asked}")] and world.do("dismiss", asked) == []
    end("failed")
    assert shown() == [("empty", f"d-{asked}")]  # 후속 답의 실패는 다시 시도할 수 없다
    world.store.run("UPDATE deliveries SET state = 'failed', error_code = 'interrupted', error_message = '멈춤' WHERE id = ?", (f"d-{asked}",))
    world.follow(asked, "done")
    failed, = world.repo.list({})["requests"]
    assert (failed["state"], failed["delivery_id"], failed["error"]) == ("failed", f"d-{asked}", {"code": "interrupted", "message": "멈춤"})
    saved = world.follow(asked)
    assert shown() == [("working", f"d-{asked}")] and saved != first
    world.repo.record(topic_id="t1", profile="mira", message_id=saved, items=[NewVersion("n", "document", "n", "", "1")])
    end("done")
    assert shown() == []


def test_dismiss_skips_working_and_finished_requests_never_come_back(world):
    done, working = world.ask(context=ArtifactContext("create"), state="done"), world.ask(context=ArtifactContext("create"))
    assert world.do("dismiss", done, working, "없음") == [done] and world.do("dismiss", done) == [done]
    assert [r["message_id"] for r in world.repo.list({})["requests"]] == [working]
    world.finish(working)
    world.repo.record(topic_id="t1", profile="mira", message_id=f"r-{working}", items=[NewVersion("n", "document", "n", "", "1")])
    assert world.repo.list({})["requests"] == []
    world.do("trash", world.repo.list({})["items"][0]["id"])
    world.clock.advance(31 * DAY)
    assert world.repo.purge() == 1 and world.repo.list({})["requests"] == []


def test_only_fifty_requests_are_listed(world):
    asked = [world.ask(context=ArtifactContext("create"), state="failed") for _ in range(52)]
    assert [r["message_id"] for r in world.repo.list({})["requests"]] == asked[:1:-1]


# -- 일괄·묶음·수명 -----------------------------------------------------------------------------------------------------
def test_batch_actions_are_idempotent_and_skip_missing(world):
    a, b = world.save("a"), world.save("b")
    for action, key, value in (("open", "opened_version", 1), ("pin", "pinned", True), ("unpin", "pinned", False)):
        for _ in range(2):
            assert world.do(action, b, "art_x", a, b) == [b, a]
        assert [i[key] for i in world.repo.list({})["items"]] == [value, value]
    world.do("trash", a)
    when = world.repo.row(a)["trashed_at"]
    world.clock.advance(60)
    assert world.do("trash", a) == [a] and world.repo.row(a)["trashed_at"] == when
    assert world.repo.detail(a)["artifact"]["trashed_at"] == when and world.repo.detail(a)["revise_block"] == "trashed"
    assert world.do("restore", a) == [a] == world.do("restore", a) and world.slugs() == ["b", "a"]
    for body, field in (({"action": "x", "ids": [a]}, "action"), ({"action": "pin", "ids": []}, "ids"), ({"action": "pin", "ids": [1]}, "ids"),
                        ({"action": "pin", "ids": ["a"] * 101}, "ids"), ({"action": "collect", "ids": [a]}, "collection_id"),
                        ({"action": ["pin"], "ids": [a]}, "action")):
        fails(400, "invalid_request", world.repo.batch, body, field=field)


def test_restore_renames_slug_on_conflict(world):
    old = world.save("plan", "1")
    world.do("trash", old)
    middle = world.save("plan", "2")
    world.do("trash", middle)
    now = world.save("plan", "3")
    assert len({old, middle, now}) == 3
    world.do("restore", old, middle)
    assert [world.repo.row(i)["slug"] for i in (now, old, middle)] == ["plan", "plan-2", "plan-3"]
    long = "a" * 64
    first = world.save(long, "1")
    world.do("trash", first)
    world.save(long, "2")
    world.do("restore", first)
    assert world.repo.row(first)["slug"] == "a" * 62 + "-2"


def test_collections(world):
    a, b = world.save("a"), world.save("b")
    first, second = world.repo.create_collection({"name": " 여행 "}), world.repo.create_collection({"name": "여행"})
    assert first["name"] == "여행" and first["count"] == 0 and first["id"].startswith("acol_")
    for _ in range(2):
        assert world.do("collect", a, b, collection_id=second["id"]) == [a, b]
    world.do("collect", a, collection_id=first["id"])
    listing = world.repo.list({"collection_id": second["id"]})
    assert [i["slug"] for i in listing["items"]] == ["b", "a"] and listing["items"][1]["collection_ids"] == [first["id"], second["id"]]
    world.do("trash", b)
    assert [(c["id"], c["count"]) for c in world.repo.list({})["collections"]] == [(first["id"], 1), (second["id"], 1)]
    world.do("uncollect", a, collection_id=first["id"])
    assert world.repo.detail(a)["artifact"]["collection_ids"] == [second["id"]]
    assert world.repo.rename_collection(second["id"], {"name": "제안"}) == {**second, "name": "제안", "count": 1}
    assert world.repo.delete_collection(second["id"]) == {"id": second["id"], "deleted": True}
    assert world.slugs() == ["a"]
    fails(404, "collection_not_found", world.repo.batch, {"action": "collect", "ids": [a], "collection_id": second["id"]})
    fails(404, "collection_not_found", world.repo.rename_collection, second["id"], {"name": "x"})
    for name in ("", "  ", "가" * 61, None, 3):
        fails(400, "invalid_request", world.repo.create_collection, {"name": name}, field="name")


def test_purge_after_thirty_days_even_if_pinned(world):
    aid = world.save("report", "", kind="file", blob=CSV)
    keep = world.save("keep")
    world.repo.patch(aid, {"daily": True})
    world.do("pin", aid)
    world.do("trash", aid)
    world.clock.advance(30 * DAY - 1)
    assert world.repo.purge() == 0 and world.repo.row(aid) is not None
    assert world.repo.detail(aid)["artifact"]["daily"] is True
    world.clock.advance(1)
    assert world.repo.purge() == 1 and world.repo.row(aid) is None and world.repo.row(keep) is not None
    assert world.store.scalar("SELECT COUNT(*) FROM daily_jobs") == 0
    assert not world.store.all("SELECT * FROM schedule_jobs WHERE artifact_id IS NOT NULL OR topic_id IS NOT NULL")
    for table in ("artifact_versions", "artifact_blobs"):
        assert world.store.scalar(f"SELECT COUNT(*) FROM {table} WHERE artifact_id = ?", (aid,)) == 0
    fails(404, "artifact_not_found", world.repo.detail, aid)


def test_pinned_survive_topic_delete_with_last_project_name(world):
    pinned, loose = world.save("pinned"), world.save("loose")
    world.do("pin", pinned)
    world.store.run("INSERT INTO meta(key, value) VALUES ('recall.topic.t1', '1')")
    assert world.repo.detail(loose)["artifact"]["protected"] is True
    world.store.run("UPDATE projects SET name = '새 이름' WHERE id = 'p1'")
    assert world.repo.detail(pinned)["artifact"]["project_name"] == "새 이름"
    world.repo.purge()
    world.store.run("DELETE FROM projects WHERE id = 'p1'")
    assert world.slugs() == ["pinned"]
    d = world.repo.detail(pinned)
    art = d["artifact"]
    assert (art["topic_id"], art["project_id"], art["project_name"], art["flight_code"], art["protected"]) == (None, None, "새 이름", "HJ001", True)
    assert d["revise_block"] == "topic_deleted" and d["versions"][0]["message_id"] is None
    assert world.repo.list({})["counts"]["projects"] == [{"project_id": None, "name": "새 이름", "count": 1}]
    # 대화가 없어도 직접 고치기와 되돌리기는 된다
    assert world.repo.add_version(pinned, {"base_version": 1, "content": "새 글"})[1]
    assert world.repo.add_version(pinned, {"base_version": 2, "revert_to": 1})[1]
    fails(409, "artifact_unavailable", world.repo.patch, pinned, {"daily": True}, reason="topic_deleted")


# -- 고치기를 막는 까닭과 매일 새로 만들기 ----------------------------------------------------------------------------------
def test_revise_block_order_and_errors(world):
    aid = world.save("plan")
    check = world.repo.check_revise
    assert world.repo.detail(aid)["revise_block"] is None and check("t1", aid, 1)["id"] == aid and check(None, aid, 1)["id"] == aid
    fails(404, "artifact_not_found", check, "t1", "art_x", 1)
    fails(404, "artifact_version_not_found", check, "t1", aid, 2, version=2)
    fails(400, "invalid_request", check, "t2", aid, 1)
    world.store.run("DELETE FROM project_members WHERE profile = 'mira' AND project_id = 'p1'")
    assert world.repo.revise_block(world.repo.row(aid)) == "not_member"
    fails(422, "not_a_member", check, "t1", aid, 1, profiles=["mira"])
    world.store.run("UPDATE topics SET archived = 1 WHERE id = 't1'")
    assert world.repo.revise_block(world.repo.row(aid)) == "topic_archived"
    fails(409, "topic_archived", check, "t1", aid, 1)
    fails(409, "topic_archived", world.repo.patch, aid, {"daily": True})
    world.do("trash", aid)
    assert world.repo.revise_block(world.repo.row(aid)) == "trashed"
    fails(409, "artifact_unavailable", check, "t1", aid, 1, reason="trashed")
    fails(409, "artifact_unavailable", world.repo.patch, aid, {"title": "x"}, reason="trashed")
    fails(409, "artifact_unavailable", world.repo.add_version, aid, {"base_version": 1, "content": "x"}, reason="trashed")


def test_daily_is_one_schedule_row(world):
    aid = world.save("plan", title="일정")

    def jobs() -> list[tuple]:
        return [tuple(r) for r in world.store.all("SELECT topic_id, profile, prompt, due FROM daily_jobs WHERE artifact_id = ?", (aid,))]

    # 시험 시계는 서울 2026-01-01 09:00이라 첫 실행은 다음 날 08:00(서울) = 1월 1일 23:00Z다
    for _ in range(2):
        assert world.repo.patch(aid, {"daily": True})["artifact"]["daily"] is True
    assert jobs() == [("t1", "mira", f"아티팩트 새로 만들기 {aid}: 일정", "2026-01-01T23:00:00Z")]
    world.repo.patch(aid, {"title": "새 일정"})
    assert jobs()[0][2] == f"아티팩트 새로 만들기 {aid}: 새 일정"
    world.store.run("UPDATE daily_jobs SET due='2026-01-03T03:00:00Z' WHERE artifact_id=?", (aid,))
    world.repo.patch(aid, {"daily": True})
    assert jobs()[0][3] == "2026-01-03T03:00:00Z"
    assert world.store.scalar("SELECT COUNT(*) FROM schedule_jobs") == 0  # 넘기기는 점검이 한다
    assert world.repo.patch(aid, {"daily": False})["artifact"]["daily"] is False and jobs() == []
    assert world.repo.patch(aid, {"daily": False})["artifact"]["daily"] is False and jobs() == []
    world.clock.advance(22 * 3600 + 30 * 60)  # 서울 07:30이면 그날 08:00
    world.repo.patch(aid, {"daily": True})
    assert jobs()[0][3] == "2026-01-01T23:00:00Z"
    world.store.run("DELETE FROM daily_jobs")  # 켬·끔은 이 행이 있는지로 정한다
    assert world.repo.detail(aid)["artifact"]["daily"] is False
    for body, field in (({}, None), ({"title": " "}, "title"), ({"title": "가" * 121}, "title"), ({"daily": 1}, "daily"), ({"pinned": True}, "pinned")):
        fails(400, "invalid_request", world.repo.patch, aid, body, field=field)


def test_daily_and_title_change_commit_together(world, monkeypatch):
    aid = world.save("plan", title="일정")

    def interrupted(*args):
        raise RuntimeError("응답 직전 중단")

    with monkeypatch.context() as scoped:
        scoped.setattr(world.repo, "detail", interrupted)
        with pytest.raises(RuntimeError, match="중단"):
            world.repo.patch(aid, {"title": "새 제목", "daily": True})
    art = world.repo.detail(aid)["artifact"]
    assert art["title"] == "일정" and art["daily"] is False
    assert [world.store.scalar(f"SELECT COUNT(*) FROM {table}") for table in ("daily_jobs", "schedule_jobs")] == [0, 0]


@pytest.mark.parametrize("now, at, zone, want", [
    ("2026-01-01T10:00:00+09:00", "08:00", "Asia/Seoul", "2026-01-02T08:00:00+09:00"),        # 지났다
    ("2026-01-01T08:00:00+09:00", "08:00", "Asia/Seoul", "2026-01-02T08:00:00+09:00"),        # 바로 지금
    ("2026-01-01T08:00:00.000001+09:00", "08:00", "Asia/Seoul", "2026-01-02T08:00:00+09:00"),
    ("2026-01-01T07:59:59.999999+09:00", "08:00", "Asia/Seoul", "2026-01-01T08:00:00+09:00"),  # 아직
    ("2025-12-31T23:30:00+09:00", "00:10", "Asia/Seoul", "2026-01-01T00:10:00+09:00"),        # 자정과 해를 넘긴다
    ("2026-01-01T15:30:00+00:00", "00:40", "Asia/Seoul", "2026-01-02T00:40:00+09:00"),        # UTC로는 아직 전날이다
    ("2026-01-01T09:00:00+09:00", "08:00", "America/New_York", "2026-01-01T08:00:00-05:00"),   # 그곳은 전날 19:00이다
    ("2026-03-07T09:00:00-05:00", "08:00", "America/New_York", "2026-03-08T08:00:00-04:00"),   # 서머타임이 시작하는 날
])
def test_next_daily_is_the_first_such_time_after_now(now, at, zone, want):
    found = next_daily(datetime.fromisoformat(now), at, zone)
    assert found == datetime.fromisoformat(want) and found.isoformat() == want


def test_next_daily_needs_a_zone_on_the_current_time():
    with pytest.raises(ValueError):
        next_daily(datetime(2026, 1, 1, 9), "08:00", "Asia/Seoul")


# -- 서버 경로 --------------------------------------------------------------------------------------------------------
def example(name: str) -> dict:
    return json.loads((EXAMPLES / "plugin" / f"artifacts-{name}.json").read_text(encoding="utf-8"))


@async_test
async def test_routes_match_contract_examples(hermes_home, monkeypatch):
    monkeypatch.setattr(files, "preview", lambda name, mime, data: {"rows": [r.split(",") for r in data.decode().split()]})
    async with make_env(hermes_home) as env:
        world = World(env.runtime.store)
        table = world.save("layout-table", "사이트,단 수\n가게 A,2단", kind="table")
        doc = world.save("summary", "# 정리\n\n아직 정하지 않았습니다.")
        world.save("summary", "# 정리\n\n2단 레이아웃을 권합니다.", note="결론 추가")
        report = world.save("report", "", kind="file", blob=CSV, profile="atlas")
        ids = {"art_example_1": table, "art_example_2": doc, "art_example_3": report}
        made = await env.ok(await env.post("/artifacts/collections", {"name": "제안서 모음"}), 201)
        ids["acol_example_1"] = made["id"]
        world.do("collect", doc, collection_id=made["id"])
        world.do("open", doc)
        world.do("pin", doc)
        world.ask(context=ArtifactContext("create"), text="자료 모아줘")

        async def run(name: str) -> dict:
            case = example(name)
            path = case["path"]
            for shown, real in ids.items():
                path = path.replace(shown, real)
            body = case["request"].get("body")
            if body and "ids" in body:
                body = {**body, "ids": [ids.get(i, i) for i in body["ids"]]}
            response = await env.request(case["method"], path, body=body, query=case["request"].get("query"))
            assert response.status_code == case["status"], (name, response.text)
            assert response.headers["cache-control"] == "no-store", name
            actual = response.json()
            assert shape_diff(case["response"], actual) == [], name
            if case["status"] >= 400:
                assert actual["error"]["code"] == case["response"]["error"]["code"], name
                assert actual["error"]["message"] == case["response"]["error"]["message"], name
            return actual

        for name in ("list-ok", "list-invalid", "get-ok", "get-not-found", "version-get-ok", "version-not-found", "file-invalid", "patch-invalid",
                     "batch-ok", "batch-invalid", "collection-create-invalid", "collection-patch-ok", "collection-patch-not-found",
                     "collection-delete-not-found", "version-conflict"):
            await run(name)
        assert [i["match"] for i in (await run("list-search"))["items"]] == [None, "정리 2단 레이아웃을 권합니다."]
        rows = [["name", "value"], ["a", "1"], ["b", "2"]]
        assert (await run("get-file"))["latest"]["file_preview"] == {"rows": rows}
        assert (await run("version-get-file"))["file_preview"] == {"rows": rows}
        assert base64.b64decode((await run("file-ok"))["data_base64"]) == CSV.data
        assert (await run("patch-daily"))["artifact"]["daily"] is True
        assert (await run("patch-ok"))["artifact"]["title"] == "경쟁 분석 요약"
        assert (await run("version-revert-ok"))["latest"]["content"] == "# 정리\n\n아직 정하지 않았습니다."
        busy = world.ask(context=REVISE(table))
        await run("version-busy")
        world.finish(busy)
        assert (await run("version-add-ok"))["artifact"]["version"] == 2
        same = await env.post(f"/artifacts/{table}/versions", {"base_version": 2, "content": "사이트,단 수\n가게 A,2단\n가게 B,3단"})
        assert same.status_code == 200
        await run("collection-create-ok")
        await run("collection-delete-ok")
        for version in ("0", "x", "-1", "9" * 30):
            response = await env.get(f"/artifacts/{table}/versions/{version}")
            assert response.status_code == (404 if version == "0" else 400)
        assert (await env.request("PATCH", f"/artifacts/{table}")).status_code == 400  # 빈 본문
