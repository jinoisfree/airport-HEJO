"""헤드 기억 저장소(`memory_store.MemoryStore`) 단위 시험. 임시 DB만 쓴다."""

from __future__ import annotations

import sqlite3
from dataclasses import replace

import pytest

from hejo_app.head.api_ops import memory_json
from hejo_app.head.memory_store import MemoryStore
from hejo_app.head.scope import Scope
from hejo_app.head.search import Search
from hejo_app.head.types import (
    HeadState,
    MemoryItem,
    MemoryLink,
    MemorySource,
    ReplyInfo,
    ZoneMark,
    zone_digest,
    zone_new,
    zone_parse,
    zone_renew,
    zone_tag,
)
from hejo_app.store import Store


@pytest.fixture
def ms(store) -> MemoryStore:
    return MemoryStore(store)


@pytest.fixture
def topic(seed):
    pid = seed.project("앱")
    return pid, seed.topic(pid, "정산 화면")


# -- 상태 ---------------------------------------------------------------------------------------------------------
def test_state_default_and_roundtrip(ms):
    assert ms.state() == HeadState()
    st = HeadState(profile="mira", memory_profile="atlas", revision=3, maint_session_id="s1", paused_until="2026-01-01T01:00:00Z",
                   pause_reason="rate_limit", hour_window="2026-01-01T00", hour_turns=2)
    ms.save_state(st)
    assert ms.state() == st
    assert MemoryStore(ms.store).state() == st


def test_scope_rows(ms):
    assert ms.scope_rows() == {}
    ms.set_scope("atlas", False)
    ms.set_scope("mira", True)
    ms.set_scope("atlas", True)
    assert ms.scope_rows() == {"atlas": True, "mira": True}


def test_usage_window_scope_and_deletion(ms, topic, clock):
    pid, tid = topic
    scope = Scope(ms)
    scope.assign("mira", "")
    search = Search(ms, scope)
    empty = {"recent": 0, "unused": 0, "archived": 0}
    assert search.usage() == empty
    used = ms.add(kind="decision", line="정산 일정", project_id=pid, topic_id=tid,
                  sources=(MemorySource(tid, 1, 1, ("atlas",)),))
    unused = ms.add(kind="decision", line="별도 일정", project_id=pid, topic_id=tid)
    ms.touch([used.id])
    ms.touch([used.id])
    ms.update(used.id, status="archived")
    ms.update(unused.id, status="archived")
    clock.advance(30 * 86400)
    assert search.usage() == {"recent": 1, "unused": 1, "archived": 2}
    scope.set_managed("atlas", False)
    assert search.usage() == {"recent": 0, "unused": 1, "archived": 1}
    scope.set_managed("atlas", True)
    clock.advance(1)
    assert search.usage() == {"recent": 0, "unused": 1, "archived": 2}
    ms.update(unused.id, status="removed")
    ms.delete(used.id)
    assert search.usage() == empty


def test_fts_attribute_follows_store_and_can_be_overridden(store):
    ms = MemoryStore(store)
    assert ms.fts is store.head_fts
    ms.fts = False
    assert ms.fts is False and MemoryStore(store).fts is store.head_fts


# -- 항목 추가·수정·이력·되돌리기 ---------------------------------------------------------------------------------
def test_add_update_history_restore(ms, topic, clock):
    pid, tid = topic
    src = (MemorySource(tid, 1, 4, ("atlas", "mira")),)
    item = ms.add(kind="decision", line="정산은 월말", body="본문", keywords=("정산", "월말"), project_id=pid, topic_id=tid,
                  sensitive=True, sources=src, run_id="s_1", reason="summary")
    assert item.id.startswith("mem_") and len(item.id) == 16
    assert (item.version, item.status, item.keywords, item.sensitive, item.user_confirmed) == (1, "active", ("정산", "월말"), True, False)
    assert item.created_at == item.updated_at == "2026-01-01T00:00:00Z"
    assert ms.sources(item.id) == src
    assert ms.store.scalar("SELECT keywords FROM head_memory WHERE id = ?", (item.id,)) == "정산\n월말"
    h = ms.history(item.id)
    assert [(e.version, e.snapshot, e.run_id, e.reason) for e in h] == [(1, None, "s_1", "summary")]

    clock.advance(60)
    new_src = (MemorySource(tid, 5, 6, ("mira",)),)
    up = ms.update(item.id, run_id="c_1", reason="edit", sources=new_src, line="정산은 15일", keywords=("정산",),
                   user_confirmed=True)
    assert (up.version, up.line, up.keywords, up.user_confirmed, up.updated_at) == (2, "정산은 15일", ("정산",), True, "2026-01-01T00:01:00Z")
    assert up.created_at == "2026-01-01T00:00:00Z"
    assert ms.sources(item.id) == new_src
    h = ms.history(item.id)
    assert [(e.version, e.run_id, e.reason) for e in h] == [(1, "s_1", "summary"), (2, "c_1", "edit")]
    snap = h[1].snapshot
    assert snap["line"] == "정산은 월말" and snap["keywords"] == ["정산", "월말"] and snap["version"] == 1
    assert snap["sources"] == [{"topic_id": tid, "seq_from": 1, "seq_to": 4, "profiles": ["atlas", "mira"]}]

    ms.restore(h[1])
    back = ms.get(item.id)
    assert (back.version, back.line, back.keywords, back.user_confirmed) == (3, "정산은 월말", ("정산", "월말"), False)
    assert ms.sources(item.id) == src
    assert ms.history(item.id)[-1].reason == "revert"

    ms.restore(h[0])  # 첫 이력(snapshot None) → 항목이 없어진다
    assert ms.get(item.id) is None and ms.history(item.id) == () and ms.sources(item.id) == ()


def test_update_errors(ms):
    item = ms.add(kind="user_fact", line="커피를 좋아함")
    with pytest.raises(ValueError):
        ms.update(item.id, nope=1)
    with pytest.raises(ValueError):
        ms.update(item.id, version=5)
    with pytest.raises(KeyError):
        ms.update("mem_missing", line="x")
    assert ms.get(item.id).version == 1


def test_restore_deleted_item_recreates(ms, topic):
    pid, tid = topic
    item = ms.add(kind="open_item", line="할 일", topic_id=tid, project_id=pid, sources=(MemorySource(tid, 1, 2),))
    ms.update(item.id, status="removed", run_id="c_9")
    entry = ms.run_entries("c_9")[0]
    ms.delete(item.id)
    ms.restore(entry)
    again = ms.get(item.id)
    assert (again.status, again.line, again.topic_id) == ("active", "할 일", tid)
    assert ms.sources(item.id) == (MemorySource(tid, 1, 2),)


def test_touch_keeps_version_and_updated_at(ms, clock):
    a = ms.add(kind="user_fact", line="가")
    clock.advance(30)
    ms.touch([a.id, a.id, "mem_missing"])
    got = ms.get(a.id)
    assert (got.use_count, got.last_used_at, got.version, got.updated_at) == (1, "2026-01-01T00:00:30Z", 1, "2026-01-01T00:00:00Z")
    assert len(ms.history(a.id)) == 1


# -- 구역 소속(`zone`) ----------------------------------------------------------------------------------------------
def test_zone_value_round_trip(ms):
    src = (MemorySource("t1", 1, 4, ("mira",)), MemorySource("t2", 2, 2))
    item = MemoryItem(id="mem_a", kind="decision", line="줄", body="본문", keywords=("가", "나"))
    values = [zone_new(route, item, src) for route in ("note", "auto", "put", "auto")]
    assert [zone_parse(v).route for v in values] == ["note", "auto", "put", "auto"]
    assert len({zone_tag(v) for v in values}) == 4  # 표는 넣을 때마다 새것
    assert {zone_parse(v).digest for v in values} == {zone_digest(item, src)}
    assert zone_parse(values[1]) == ZoneMark("auto", zone_tag(values[1]), zone_digest(item, src))
    for value in ("", "out", "dev:", "dev:0123456789ab:" + "0" * 32, "dev:edit:0123456789ab:" + "0" * 32, values[0] + "0"):
        assert zone_parse(value) is None and zone_tag(value) is None
        assert zone_renew(replace(item, zone=value), src) == value  # 없는 소속은 생기지 않는다
    with pytest.raises(ValueError):
        zone_new("edit", item, src)


def test_zone_digest_follows_the_content_only():
    src = (MemorySource("t1", 1, 4, ("mira",)), MemorySource("t2", 2, 2))
    item = MemoryItem(id="mem_a", kind="decision", line="줄", body="본문", keywords=("가", "나"))
    same = zone_digest(item, src)
    assert zone_digest(item, src[::-1]) == same  # 출처를 저장한 순서에 기대지 않는다
    assert zone_digest(item, (replace(src[0], profiles=()), src[1])) == same
    assert zone_digest(replace(item, status="archived", version=9, user_confirmed=True, use_count=3, zone="out"), src) == same
    changed = [zone_digest(replace(item, **f), src) for f in ({"line": "줄."}, {"body": ""}, {"keywords": ("가",)}, {"line": "", "body": "줄본문"})]
    changed += [zone_digest(item, s) for s in ((), src[:1], (replace(src[0], seq_from=2), src[1]), (replace(src[0], seq_to=5), src[1]),
                                               (replace(src[0], topic_id="t3"), src[1]))]
    assert same not in changed and len(set(changed)) == len(changed)


def test_zone_renew_keeps_the_route_and_the_tag():
    src = (MemorySource("t1", 1, 4),)
    item = MemoryItem(id="mem_a", kind="decision", line="줄")
    for route in ("auto", "put"):
        old = zone_new(route, item, src)
        new = zone_parse(zone_renew(replace(item, line="새 줄", zone=old), src))
        assert (new.route, new.tag) == (route, zone_tag(old)) and new.digest == zone_digest(replace(item, line="새 줄"), src)
    note = zone_new("note", item, src)
    assert zone_renew(replace(item, line="새 줄", zone=note), src) == note  # 적은 그대로일 때만 유효하다


def test_zone_writes_touch_nothing_else(ms, topic, clock):
    pid, tid = topic
    src = (MemorySource(tid, 1, 2, ("mira",)),)
    a = ms.add(kind="decision", line="A", topic_id=tid, project_id=pid, sources=src)
    ms.touch([a.id])
    a = ms.get(a.id)
    assert a.zone == ""
    clock.advance(60)
    for value in (zone_new("auto", a, src), "out", "", zone_new("note", a, src)):
        ms.set_zone(a.id, value)
        assert ms.get(a.id) == replace(a, zone=value)
    assert ms.clear_zone(memory_id=a.id) == 1 and ms.clear_zone(memory_id=a.id) == 0
    assert ms.get(a.id) == a and len(ms.history(a.id)) == 1 and ms.sources(a.id) == src
    assert _match_both(ms, ["a"]) == {a.id: 1}
    for bad in ("in", "dev:", "dev:auto:x:y", "OUT"):
        with pytest.raises(ValueError):
            ms.set_zone(a.id, bad)
    with pytest.raises(KeyError):
        ms.set_zone("mem_missing", "out")
    with pytest.raises(ValueError):  # `zone`은 전용 쓰기 셋으로만 바꾼다
        ms.update(a.id, zone="out")
    with pytest.raises(ValueError):
        ms.clear_zone()
    assert ms.get(a.id) == a


def test_clear_zone_by_profile(ms, topic):
    _, tid = topic
    only, shared, second, other, taken, blank = (ms.add(kind="decision", line=str(n), sources=s) for n, s in enumerate((
        (MemorySource(tid, 1, 1, ("atlas",)),),
        (MemorySource(tid, 1, 2, ("atlas", "mira")),),
        (MemorySource(tid, 1, 1, ("mira",)), MemorySource(tid, 3, 3, ("atlas",))),
        (MemorySource(tid, 1, 1, ("mira",)),),
        (MemorySource(tid, 1, 1, ("atlas",)),),
        (MemorySource(tid, 1, 1, ("atlas",)),))))
    for item in (only, shared, second, other):
        ms.set_zone(item.id, zone_new("auto", item, ms.sources(item.id)))
    ms.update(only.id, status="superseded")  # 지난 항목도 거둔다
    ms.set_zone(taken.id, "out")
    ms.store.run("UPDATE head_memory SET zone = 'dev:old:shape' WHERE id = ?", (shared.id,))
    kept = ms.get(other.id).zone

    with pytest.raises(RuntimeError):  # 부르는 쪽 트랜잭션에 합쳐진다
        with ms.txn():
            assert ms.clear_zone(profile="atlas") == 3
            raise RuntimeError
    assert ms.get(only.id).zone and ms.get(second.id).zone
    assert ms.clear_zone(profile="atlas", memory_id=other.id) == 0
    assert ms.clear_zone(profile="atlas") == 3 and ms.clear_zone(profile="atlas") == 0 and ms.clear_zone(profile="") == 0
    assert [ms.get(i.id).zone for i in (only, shared, second, other, taken, blank)] == ["", "", "", kept, "out", ""]


def test_out_zone_before_topics_are_deleted(ms, seed, store, clock):
    """지울 주제와 남는 주제에 걸친 기억만 뺀다. 소속 말고는 아무것도 바뀌지 않는다."""
    pid = seed.project("앱")
    gone, also, kept = (seed.topic(pid, n) for n in ("지울 것", "함께 지울 것", "남는 것"))

    def add(line, *topics, zone=""):
        src = tuple(MemorySource(t, n, n, ("mira",)) for n, t in enumerate(topics, 1))
        item = ms.add(kind="decision", line=line, sources=src)
        ms.set_zone(item.id, zone_new("auto", item, src) if zone == "dev" else zone)
        return item.id

    ids = {
        "걸침": add("걸침", gone, kept), "구역 안": add("구역 안", kept, gone, zone="dev"), "지난 것": add("지난 것", gone, kept, zone="dev"),
        "이미 뺌": add("이미 뺌", gone, kept, zone="out"), "그 주제만": add("그 주제만", gone, gone, zone="dev"),
        "다른 주제만": add("다른 주제만", kept, zone="dev"), "지울 둘": add("지울 둘", gone, also, zone="dev"), "출처 없음": add("출처 없음"),
    }
    ms.update(ids["지난 것"], status="superseded")
    before = {name: ms.get(i) for name, i in ids.items()}
    versions = {name: len(ms.history(i)) for name, i in ids.items()}
    clock.advance(60)

    def changed():
        now = {name: ms.get(i) for name, i in ids.items()}
        assert now == {name: replace(before[name], zone=item.zone) for name, item in now.items()}  # 버전과 고친 시각도 그대로다
        assert {name: len(ms.history(i)) for name, i in ids.items()} == versions
        found = {name for name, item in now.items() if item.zone != before[name].zone}
        assert all(now[name].zone == "out" for name in found)
        return found

    assert ms.out_zone(topic_ids=()) == ms.out_zone(topic_ids=["t_missing"]) == 0 and changed() == set()
    with pytest.raises(RuntimeError):  # 부르는 쪽 트랜잭션에 합쳐진다
        with ms.txn():
            assert ms.out_zone(topic_ids=[gone]) == 4
            assert changed() == {"걸침", "구역 안", "지난 것", "지울 둘"}
            raise RuntimeError
    assert changed() == set()
    # 함께 지울 주제끼리만 걸친 기억은 출처가 남지 않으므로 그대로다
    assert ms.out_zone(topic_ids={gone, also}) == 3 and ms.out_zone(topic_ids={gone, also}) == 0
    assert changed() == {"걸침", "구역 안", "지난 것"}
    store.run("DELETE FROM topics WHERE id IN (?, ?)", (gone, also))
    assert changed() == {"걸침", "구역 안", "지난 것"} and [s.topic_id for s in ms.sources(ids["걸침"])] == [kept]


def test_removed_item_loses_the_zone_for_good(ms, topic):
    _, tid = topic
    src = (MemorySource(tid, 1, 1, ("mira",)),)
    item, taken = (ms.add(kind="decision", line=n, sources=src) for n in ("A", "B"))
    ms.set_zone(item.id, zone_new("auto", item, src))
    ms.set_zone(taken.id, "out")
    for i in (item, taken):
        ms.update(i.id, status="removed", user_confirmed=True)
    assert (ms.get(item.id).zone, ms.get(taken.id).zone) == ("", "out")
    ms.update(item.id, status="active")
    assert ms.get(item.id).zone == ""
    ms.restore(ms.history(taken.id)[-1])
    assert (ms.get(taken.id).status, ms.get(taken.id).zone) == ("active", "out")


def test_history_and_restore_leave_the_zone_alone(ms, topic):
    pid, tid = topic
    src = (MemorySource(tid, 1, 2, ("mira",)),)
    item = ms.add(kind="decision", line="처음", topic_id=tid, project_id=pid, sources=src)
    first = zone_new("auto", item, src)
    ms.set_zone(item.id, first)
    after = ms.update(item.id, line="고침", run_id="c_1")
    renewed = zone_renew(after, src)
    ms.set_zone(item.id, renewed)
    entry = ms.history(item.id)[-1]
    assert "zone" not in entry.snapshot
    ms.restore(entry)
    back = ms.get(item.id)
    assert (back.line, back.zone) == ("처음", renewed)  # 소속은 그대로이고, 지문이 맞는지는 읽을 때 본다
    ms.set_zone(item.id, first)
    assert zone_parse(first).digest == zone_digest(ms.get(item.id), ms.sources(item.id))
    ms.set_zone(item.id, "out")
    ms.restore(replace(entry, snapshot={**entry.snapshot, "zone": first}))  # 사진에 섞여 있어도 쓰지 않는다
    assert ms.get(item.id).zone == "out"
    ms.delete(item.id)
    ms.restore(entry)
    assert ms.get(item.id).zone == ""  # 지워졌다 살아난 항목은 미분류다


def test_zone_is_not_in_the_app_response(ms):
    item = ms.add(kind="decision", line="A")
    ms.set_zone(item.id, "out")
    assert "zone" not in memory_json(ms.get(item.id))


def test_database_without_the_zone_column(tmp_path, clock):
    """K-13 ①: 이 열이 없던 판의 DB를 열면 모두 미분류이고 스키마 번호는 그대로다. 값은 다시 열어도 남는다."""
    path = tmp_path / "old" / "hejo.db"
    old = Store(path, clock)
    items = [MemoryStore(old).add(kind="decision", line=n, sources=()) for n in ("A", "B")]
    before = [tuple(r)[:-1] for r in old.all("SELECT * FROM head_memory ORDER BY seq")]
    tables = {r["name"] for r in old.all("SELECT name FROM sqlite_master WHERE type = 'table'")}
    old.run("DROP INDEX head_memory_zone_out")  # 그 판에는 이 색인도 없었다
    old.run("ALTER TABLE head_memory DROP COLUMN zone")
    old.close()

    new = Store(path, clock)
    column = next(r for r in new.all("PRAGMA table_info(head_memory)") if r["name"] == "zone")
    assert (column["type"], column["notnull"], column["dflt_value"]) == ("TEXT", 1, "''")
    assert new.schema_version == 4
    assert {r["name"] for r in new.all("SELECT name FROM sqlite_master WHERE type = 'table'")} == tables
    assert [tuple(r) for r in new.all("SELECT * FROM head_memory ORDER BY seq")] == [(*r, "") for r in before]
    value = zone_new("auto", items[0], ())
    MemoryStore(new).set_zone(items[0].id, value)
    # 옛 코드의 추가는 열을 모른다
    new.run("INSERT INTO head_memory(id, kind, line, created_at, updated_at) VALUES ('mem_old', 'decision', 'C', 't', 't')")
    new.close()

    again = Store(path, clock)
    try:
        assert {i.id: i.zone for i in MemoryStore(again).items()} == {items[0].id: value, items[1].id: "", "mem_old": ""}
        assert again.schema_version == 4
    finally:
        again.close()


# -- 출처·연결 ----------------------------------------------------------------------------------------------------
def test_source_messages(ms, seed, store):
    tid = seed.topic(seed.project("앱"))
    ids = [seed.user(tid, "물음", ["mira"]), seed.agent(tid, "mira", "답"), seed.agent(tid, "mira", "끊긴 답", state="failed"),
           seed.user(tid, "", ["mira"]), seed.agent(tid, "mira", "허락받은 답"), seed.user(tid, "끝", ["mira"])]
    store.run("UPDATE messages SET cleared = 1 WHERE id = ?", (ids[4],))  # 직원 답의 `cleared`는 허락한 일의 도장이다
    got = ms.source_messages(MemorySource(tid, 1, 6))
    assert [m.id for m in got] == [ids[0], ids[1], ids[3], ids[4], ids[5]]
    assert [m.text for m in got] == ["물음", "답", "", "허락받은 답", "끝"]
    bare = ms.source_messages(MemorySource(tid, 1, 6), text=False)
    assert [m.id for m in bare] == [m.id for m in got] and {m.text for m in bare} == {""}
    assert [m.seq for m in ms.source_messages(MemorySource(tid, 4, 4))] == [4]

    for first, last in ((1, 3), (3, 6), (1, 7), (7, 9), (6, 1)):  # 양 끝은 기억을 적을 때 읽은 글이다
        assert ms.source_messages(MemorySource(tid, first, last)) is None
    assert ms.source_messages(MemorySource("t_none", 1, 1)) is None
    store.run("UPDATE messages SET cleared = 1 WHERE id = ?", (ids[3],))  # 지워진 사용자 글
    assert ms.source_messages(MemorySource(tid, 1, 6)) is None and ms.source_messages(MemorySource(tid, 1, 2)) is not None
    store.run("DELETE FROM messages WHERE id = ?", (ids[1],))
    assert ms.source_messages(MemorySource(tid, 1, 2)) is None


@pytest.mark.parametrize("writer", ["user", "head", "system", None])
def test_every_read_tells_who_wrote_the_text(ms, seed, store, writer):
    tid = seed.topic(seed.project("앱"))
    mid, reply = seed.user(tid, "검수 기준", ["mira"]), seed.agent(tid, "mira", "답")
    store.run("UPDATE messages SET written_by = ? WHERE id = ?", (writer, mid))
    reads = [ms.messages(tid)[0], ms.message(mid), ms.hejo_candidates("검수")[0], ms.source_messages(MemorySource(tid, 1, 2))[0]]
    assert [(m.id, m.written_by) for m in reads] == [(mid, writer)] * 4
    assert ms.message(reply).written_by is None


def test_sources_of_and_links(ms, topic):
    _, tid = topic
    a = ms.add(kind="decision", line="A", sources=(MemorySource(tid, 1, 2, ("mira",)),))
    b = ms.add(kind="decision", line="B")
    assert ms.sources_of([a.id, b.id, "mem_x"]) == {a.id: (MemorySource(tid, 1, 2, ("mira",)),), b.id: (), "mem_x": ()}
    ms.link(b.id, a.id, "supersedes")
    ms.link(b.id, a.id, "supersedes", "새 결정")
    ms.link(a.id, b.id, "related")
    assert ms.links(a.id) == (MemoryLink(b.id, a.id, "supersedes", "새 결정"), MemoryLink(a.id, b.id, "related", ""))
    assert ms.links(b.id) == ms.links(a.id)
    with pytest.raises(ValueError):
        ms.link(a.id, b.id, "unknown")
    ms.delete(a.id)
    assert ms.links(b.id) == ()


# -- items 거르기·순서 --------------------------------------------------------------------------------------------
def test_items_filters_and_order(ms, seed, clock):
    pid = seed.project("앱")
    t1, t2 = seed.topic(pid, "하나"), seed.topic(pid, "둘")
    a = ms.add(kind="decision", line="a", topic_id=t1, project_id=pid)
    b = ms.add(kind="open_item", line="b", topic_id=t2, project_id=pid)  # 같은 시각 → 만든 순서의 역순
    clock.advance(10)
    c = ms.add(kind="user_fact", line="c")
    d = ms.add(kind="decision", line="d", topic_id=t1, project_id=pid)
    ms.update(d.id, status="archived")
    e = ms.add(kind="decision", line="e")
    ms.update(e.id, status="removed")

    assert [i.line for i in ms.items()] == ["c", "b", "a"]
    assert [i.line for i in ms.items(statuses=("active", "archived"))] == ["d", "c", "b", "a"]
    assert [i.line for i in ms.items(kinds=("decision",))] == ["a"]
    assert [i.line for i in ms.items(topic_id=t1, statuses=("active", "archived"))] == ["d", "a"]
    assert [i.line for i in ms.items(project_id=pid)] == ["b", "a"]
    assert [i.line for i in ms.items(updated_after="2026-01-01T00:00:00Z")] == ["c"]
    assert [i.line for i in ms.items(limit=1, offset=1)] == ["b"]
    assert [i.line for i in ms.items(offset=2)] == ["a"]
    assert ms.count() == 3 and ms.count(kinds=("decision",), statuses=("active", "archived")) == 2
    assert ms.count(statuses=("removed",)) == 1


# -- match --------------------------------------------------------------------------------------------------------
def _match_both(ms, terms):
    first = ms.match(terms)
    fts = ms.fts
    ms.fts = False
    second = ms.match(terms)
    ms.fts = fts
    assert first == second
    return first


def test_match_korean_two_chars_keywords_and_case(ms, topic):
    pid, tid = topic
    a = ms.add(kind="decision", line="정산 주기는 월말", body="Billing Cycle 확정", topic_id=tid, project_id=pid)
    b = ms.add(kind="open_item", line="화면 정리", keywords=("결제모듈", "billing"))
    ms.add(kind="user_fact", line="관계없음")
    assert ms.store.head_fts is True
    assert _match_both(ms, ["정산"]) == {a.id: 1}
    assert _match_both(ms, ["결제모듈"]) == {b.id: 1}
    assert _match_both(ms, ["BILLING", "cycle", "정산", "없는말"]) == {a.id: 3, b.id: 1}
    assert _match_both(ms, ["", "  "]) == {}


def test_match_wildcards_and_quotes(ms):
    a = ms.add(kind="decision", line="할인 50% 적용")
    b = ms.add(kind="decision", line="file_name 규칙")
    c = ms.add(kind="decision", line="5000 적용 filexname")
    d = ms.add(kind="decision", line='그가 "좋다"고 함')
    assert _match_both(ms, ["0%"]) == {a.id: 1}
    assert _match_both(ms, ["50% 적용"]) == {a.id: 1}
    assert _match_both(ms, ["e_n"]) == {b.id: 1}
    assert _match_both(ms, ["file_name"]) == {b.id: 1}
    assert _match_both(ms, ['"좋다"']) == {d.id: 1}
    assert _match_both(ms, ["\\"]) == {}
    assert c.id not in _match_both(ms, ["%", "_"])


def test_topic_delete_removes_memory_everywhere(ms, topic):
    pid, tid = topic
    a = ms.add(kind="topic_summary", line="정산 화면 요약입니다", topic_id=tid, project_id=pid, sources=(MemorySource(tid, 1, 1),))
    keep = ms.add(kind="user_fact", line="정산 담당자는 사용자")
    assert set(_match_both(ms, ["정산", "요약입니"])) == {a.id, keep.id}
    with ms.txn():
        ms.store.run("DELETE FROM topics WHERE id = ?", (tid,))
    assert ms.get(a.id) is None
    assert [i.id for i in ms.items()] == [keep.id]
    assert _match_both(ms, ["정산", "요약입니"]) == {keep.id: 1}
    assert ms.store.scalar("SELECT COUNT(*) FROM head_memory_fts WHERE head_memory_fts MATCH '\"요약입니\"'") == 0


# -- runs·trim_history --------------------------------------------------------------------------------------------
def test_runs_and_trim_history(ms):
    a = ms.add(kind="decision", line="v1", run_id="s_1")
    for n in range(2, 6):
        ms.update(a.id, run_id=f"c_{n}", line=f"v{n}")
    assert ms.runs(10) == ["c_5", "c_4", "c_3", "c_2"]
    assert ms.runs(2) == ["c_5", "c_4"]
    assert [e.version for e in ms.run_entries("c_3")] == [3]
    assert ms.trim_history(3, 2) == 2
    assert [(e.version, e.run_id) for e in ms.history(a.id)] == [(3, None), (4, "c_4"), (5, "c_5")]
    assert ms.runs(10) == ["c_5", "c_4"]
    assert ms.trim_history(3, 2) == 0


# -- 작업 ---------------------------------------------------------------------------------------------------------
def test_enqueue_merges_and_request_id(ms):
    j1 = ms.enqueue("summarize", "t1", not_before="2026-01-01T00:00:20Z")
    j2 = ms.enqueue("summarize", "t1", not_before="2026-01-01T00:00:40Z")
    assert j2.id == j1.id and j2.not_before == "2026-01-01T00:00:40Z" and j1.id.startswith("hjob_")
    assert ms.enqueue("summarize", "t1", not_before="2026-01-01T00:00:10Z").not_before == "2026-01-01T00:00:40Z"
    assert ms.enqueue("summarize", "t2").id != j1.id
    r1 = ms.enqueue("rebuild", "all", request_id="req-1", digest="d1")
    r2 = ms.enqueue("rebuild", "all", request_id="req-1", digest="d2")
    assert r2 == r1 and r1.digest == "d1"
    assert ms.enqueue("rebuild", "all", request_id="req-2").id != r1.id
    assert ms.job_by_request("req-1") == r1 and ms.job_by_request("none") is None
    assert ms.job_counts() == {"queued": 4, "running": 0, "failed": 0}


def test_claim_order_not_before_retry_release_fail(ms, clock):
    late = ms.enqueue("summarize", "t1", not_before="2026-01-01T00:01:00Z")
    first = ms.enqueue("backfill")
    second = ms.enqueue("consolidate")
    got = ms.claim()
    assert (got.id, got.state, got.attempts) == (first.id, "running", 1)
    assert ms.claim().id == second.id
    assert ms.claim() is None  # late는 아직
    ms.release(first.id)
    assert (ms.job(first.id).state, ms.job(first.id).attempts) == ("queued", 0)
    assert ms.claim().id == first.id
    ms.retry(first.id, "hermes_error", "2026-01-01T00:05:00Z")
    j = ms.job(first.id)
    assert (j.state, j.attempts, j.error_code, j.not_before) == ("queued", 1, "hermes_error", "2026-01-01T00:05:00Z")
    clock.advance(60)
    assert ms.claim().id == late.id
    assert ms.claim() is None
    ms.fail(second.id, "format")
    ms.finish(late.id, {"items": 2, "글": "값"})
    assert ms.job(late.id).result == {"items": 2, "글": "값"} and ms.job(late.id).state == "done"
    assert ms.job_counts() == {"queued": 1, "running": 0, "failed": 1}


def test_requeue_running_and_trim_jobs(ms, clock):
    a, b, c = ms.enqueue("backfill"), ms.enqueue("consolidate"), ms.enqueue("purge", "atlas")
    ms.claim(), ms.claim()
    assert ms.requeue_running() == 2
    assert {ms.job(a.id).state, ms.job(b.id).state} == {"queued"} and ms.job(a.id).attempts == 1
    ms.claim()
    ms.finish(a.id)
    ms.claim()
    ms.fail(b.id, "x")
    clock.advance(100)
    ms.claim()
    ms.finish(c.id)
    assert ms.trim_jobs("2026-01-01T00:01:00Z") == 2
    assert ms.job(a.id) is None and ms.job(b.id) is None and ms.job(c.id) is not None


def test_requeue_failed_keeps_one_summary_per_failed_topic(ms):
    def failed(kind, target=""):
        job = ms.enqueue(kind, target)
        ms.fail(job.id, "hermes_error")
        return job

    gone = [failed("summarize", "topic_a"), failed("summarize", "topic_a"), failed("summarize", "topic_b"), failed("consolidate")]
    kept = [failed("rebuild", "all"), failed("purge", "atlas"), failed("backfill")]
    waiting = ms.enqueue("summarize", "topic_b", not_before="2026-01-01T00:00:20Z")
    done = ms.enqueue("summarize", "topic_c")
    ms.finish(done.id)
    assert ms.requeue_failed() == 2
    assert all(ms.job(j.id) is None for j in gone)
    assert all(ms.job(j.id).state == "failed" for j in kept) and ms.job(done.id).state == "done"
    queued = ms.store.all("SELECT id, target, attempts, error_code FROM head_jobs WHERE state = 'queued' ORDER BY target")
    assert [(r["target"], r["attempts"], r["error_code"]) for r in queued] == [("topic_a", 0, None), ("topic_b", 0, None)]
    assert queued[1]["id"] == waiting.id  # 이미 기다리는 작업에 합친다
    assert ms.requeue_failed() == 0
    assert ms.job_counts() == {"queued": 2, "running": 0, "failed": 3}


# -- 대화 읽기 ----------------------------------------------------------------------------------------------------
def test_messages_filters(ms, seed, store):
    pid = seed.project("금융", kind="finance", lead="mira")
    tid = seed.topic(pid, "가계부")
    u1 = seed.user(tid, "정산 해줘", ["mira"])
    a1 = seed.agent(tid, "mira", "했어요")
    seed.agent(tid, "mira", "진행 중", state="streaming")
    seed.agent(tid, "mira", "실패", state="failed")
    cleared = seed.user(tid, "지운 글", ["mira"])
    store.run("UPDATE messages SET cleared = 1 WHERE id = ?", (cleared,))
    seed.agent(tid, "mira", "")
    seed._message(tid, "customer", None, None, "고객 글", "completed")
    u2 = seed.user(tid, "다음", ["mira", "atlas"])
    got = ms.messages(tid)
    assert [(m.id, m.seq, m.author_kind) for m in got] == [(u1, 1, "user"), (a1, 2, "agent"), (u2, 8, "user")]
    assert got[0].recipients == ("mira",) and got[1].recipients == () and got[1].author_profile == "mira"
    assert [m.id for m in ms.messages(tid, after_seq=1, upto_seq=7)] == [a1]
    assert ms.max_seq(tid) == 8 and ms.max_seq("none") == 0
    assert ms.message(cleared) is None and ms.message(u2).text == "다음"
    t = ms.topic(tid)
    assert (t.finance, t.title, t.flight_no, t.archived) == (True, "가계부", 1, False)
    p = ms.project(pid)
    assert (p.finance, p.lead_profile, p.members) == (True, "mira", ("mira", "atlas"))


def test_topics_order_and_archived(ms, seed, clock):
    pid = seed.project("앱")
    t1, t2, t3 = seed.topic(pid, "하나"), seed.topic(pid, "둘"), seed.topic(pid, "셋", archived=True)
    seed.user(t1, "a", ["mira"])
    clock.advance(5)
    seed.user(t3, "b", ["mira"])
    assert [t.id for t in ms.topics()] == [t3, t1, t2]
    assert [t.id for t in ms.topics(pid, include_archived=False)] == [t1, t2]
    assert ms.topics("none") == [] and [p.id for p in ms.projects()] == [pid]


def test_cursor(ms, topic):
    _, tid = topic
    assert ms.cursor(tid) == 0
    ms.set_cursor(tid, 4)
    ms.set_cursor(tid, 7)
    assert ms.cursor(tid) == 7
    ms.reset_cursors(tid)
    assert ms.cursor(tid) == 0
    ms.set_cursor(tid, 2)
    ms.reset_cursors()
    assert ms.cursor(tid) == 0


def test_last_activity_at(ms, seed, store, clock):
    assert ms.last_activity_at() is None
    pid = seed.project("앱")
    tid = seed.topic(pid)
    sid = seed.session(tid, "mira")
    did = seed.delivery(seed.user(tid, "a", ["mira"]), sid)
    assert ms.last_activity_at() == "2026-01-01T00:00:00Z"
    store.run("UPDATE deliveries SET finished_at = ? WHERE id = ?", ("2026-01-01T00:09:00Z", did))
    assert ms.last_activity_at() == "2026-01-01T00:09:00Z"


# -- 세션 표시·answering_turn ------------------------------------------------------------------------------------
def test_session_flags_and_head_session(ms, seed):
    pid = seed.project("앱")
    tid = seed.topic(pid)
    sid = seed.session(tid, "mira", "h-1")
    f = ms.session_flags(sid)
    assert (f.topic_id, f.profile, f.guide_sent_at, f.recall, f.turn_no) == (tid, "mira", None, {}, 0)
    ms.save_session_flags(type(f)(sid, tid, "mira", "2026-01-01T00:00:00Z", None, {"mem_a": 3}, 4))
    assert ms.session_flags(sid).recall == {"mem_a": 3} and ms.session_flags(sid).turn_no == 4
    assert ms.head_session("mira", "h-1").topic_session_id == sid
    assert ms.head_session("atlas", "h-1") is None and ms.session_flags("none") is None


def test_answering_turn(ms, seed, store):
    pid = seed.project("앱")
    tid = seed.topic(pid)
    sid = seed.session(tid, "mira")
    assert ms.answering_turn(sid) is None
    m1 = seed.user(tid, "첫 질문", ["mira"])
    seed.delivery(m1, sid, state="done")
    m2 = seed.user(tid, "둘째 질문", ["mira"])
    d2 = seed.delivery(m2, sid)
    m3 = seed.user(tid, "끼어든 말", ["mira"])
    d3 = seed.delivery(m3, sid)
    store.run("UPDATE deliveries SET steer_of = ? WHERE id = ?", (d2, d3))
    turn = ms.answering_turn(sid)
    assert (turn.delivery_id, turn.session_id, turn.message.id, turn.message.text, turn.relay_id) == (d2, sid, m2, "둘째 질문", None)
    store.run("UPDATE deliveries SET state = 'done' WHERE id = ?", (d2,))
    assert ms.answering_turn(sid) is None

    # 보고 전달: relay_id는 deliveries.head_relay. 사용자 글은 끝난 글 조건 없이 읽는다(지운 글이어도)
    m4 = seed.user(tid, "원래 요청", ["mira"])
    d4 = seed.delivery(m4, sid)
    store.run("UPDATE deliveries SET head_relay = 'dlg_x' WHERE id = ?", (d4,))
    store.run("UPDATE messages SET cleared = 1 WHERE id = ?", (m4,))
    turn = ms.answering_turn(sid)
    assert (turn.delivery_id, turn.message.id, turn.relay_id) == (d4, m4, "dlg_x")
    assert ms.message(m4) is None


def test_bound_message_is_the_text_being_answered(ms, seed, store):
    """계약 1.9.1절 **푸시 요청** 조건 1: 묶는 글은 답하고 있는 글이다. 뒤에 줄 선 글과 다른 차례에 끼워 넣은 글은 상관없다."""
    tid = seed.topic(seed.project("앱"))
    sid = seed.session(tid, "mira")

    def follow(text, *, steer_of=None, state="running", writer="user"):
        message = seed.user(tid, text, ["mira"])
        delivery = seed.delivery(message, sid, state=state)
        store.run("UPDATE deliveries SET steer_of = ? WHERE id = ?", (steer_of, delivery))
        store.run("UPDATE messages SET written_by = ? WHERE id = ?", (writer, message))
        return (message, store.scalar("SELECT seq FROM messages WHERE id = ?", (message,)), writer), delivery

    first, main = follow("첫 질문")
    assert ms.bound_message(main) == first
    waiting, own = follow("뒤에 줄 선 글", state="queued")
    follow("다른 차례에 끼워 넣은 글", steer_of="d_other")
    assert ms.bound_message(main) == first and ms.bound_message(own) == waiting
    unknown, other = follow("누가 썼는지 모르는 글", writer=None)
    assert ms.bound_message(other) == unknown
    assert ms.bound_message("d_none") is None


@pytest.mark.parametrize("writer", ["user", "head", None])
@pytest.mark.parametrize("state,started_at,error_code", [
    ("running", None, None),                          # 저장만 됐거나 보내는 중이다
    ("running", "2026-01-01T00:00:00Z", None),        # Hermes가 받았다
    ("failed", None, "hermes_error"),                 # Hermes가 거절했다
    ("failed", None, "hermes_unavailable"),           # 보냈지만 답을 듣지 못했다
], ids=["sending", "taken", "rejected", "no_answer"])
def test_no_text_is_bound_once_a_text_was_steered_into_the_turn(ms, seed, store, state, started_at, error_code, writer):
    """계약 1.9.1절 **푸시 요청** 조건 1: Hermes가 받은 글도 헤드가 읽었는지는 알 수 없다. 그 글에도 앞 글에도 묶지 않는다."""
    tid = seed.topic(seed.project("앱"))
    sid = seed.session(tid, "mira")
    first = seed.user(tid, "첫 질문", ["mira"])
    main = seed.delivery(first, sid)
    assert ms.bound_message(main)[0] == first
    message = seed.user(tid, "아니, 하지 마", ["mira"])
    store.run("UPDATE messages SET written_by = ? WHERE id = ?", (writer, message))
    store.run("UPDATE deliveries SET steer_of = ?, started_at = ?, state = ?, error_code = ? WHERE id = ?",
              (main, started_at, state, error_code, seed.delivery(message, sid)))
    assert ms.bound_message(main) is None


@pytest.mark.parametrize("writer", ["user", "head", "system", None])
def test_the_running_turn_tells_who_wrote_the_text(ms, seed, store, writer):
    """보안 입력은 사용자가 직접 쓴 글의 원문만 근거로 쓴다. 다른 이의 글이면 주제만 알려 준다."""
    tid = seed.topic(seed.project("앱"))
    sid = seed.session(tid, "mira", "h-1")
    message = seed.user(tid, "기존 문자 카드 사용", ["mira"])
    store.run("UPDATE messages SET written_by = ? WHERE id = ?", (writer, message))
    delivery, reply = seed.delivery(message, sid), seed.agent(tid, "mira", "", state="streaming")
    store.run("UPDATE messages SET delivery_id = ? WHERE id = ?", (delivery, reply))
    store.run("UPDATE deliveries SET reply_message_id = ? WHERE id = ?", (reply, delivery))
    assert ms.answering_turn(sid).written_by == writer
    assert ms.secure_input_origin("mira", "h-1", delivery) == (tid, "기존 문자 카드 사용" if writer == "user" else None)


# -- 헤드 저장소 ----------------------------------------------------------------------------------------------------
def test_files_add_get_list_totals_delete(ms, topic, clock):
    _, tid = topic
    assert ms.files(10) == [] and ms.file_totals() == (0, 0) and ms.file_ids() == set()
    a = ms.file_add(name="a.png", mime="image/png", size=100, kind="image", source="upload", origin_topic_id=tid,
                    origin_message_id="msg_1", attachment_id="att_1")
    clock.advance(1)
    b = ms.file_add(name="b.txt", mime="text/plain", size=20, kind="file", source="head")
    c = ms.file_add(name="c.pdf", mime="application/pdf", size=5, kind="file", source="upload", origin_topic_id=tid,
                    origin_message_id="msg_1", attachment_id="att_2")
    assert a.id.startswith("hfile_") and len(a.id) == 18
    assert (a.name, a.mime, a.size, a.kind, a.source, a.origin_topic_id, a.origin_message_id, a.attachment_id, a.created_at) == (
        "a.png", "image/png", 100, "image", "upload", tid, "msg_1", "att_1", "2026-01-01T00:00:00Z")
    assert (b.origin_topic_id, b.origin_message_id, b.attachment_id, b.created_at) == (None, None, None, "2026-01-01T00:00:01Z")
    assert ms.file_get(a.id) == a and ms.file_get("hfile_none") is None
    assert ms.file_by_attachment("att_2") == c and ms.file_by_attachment("att_none") is None
    assert [f.id for f in ms.files(10)] == [c.id, b.id, a.id]
    assert [f.id for f in ms.files(2)] == [c.id, b.id]
    assert [f.id for f in ms.files_of_message("msg_1")] == [a.id, c.id] and ms.files_of_message("msg_x") == []
    assert ms.file_ids() == {a.id, b.id, c.id}
    assert ms.file_totals() == (3, 125)

    assert ms.file_delete(b.id) is True and ms.file_delete(b.id) is False
    assert ms.file_get(b.id) is None and ms.file_ids() == {a.id, c.id} and ms.file_totals() == (2, 105)


def test_file_attachment_id_is_unique(ms):
    first = ms.file_add(name="a.png", mime="image/png", size=1, kind="image", source="upload", attachment_id="att_1")
    with pytest.raises(sqlite3.IntegrityError):
        ms.file_add(name="a2.png", mime="image/png", size=2, kind="image", source="upload", attachment_id="att_1")
    assert ms.file_totals() == (1, 1) and ms.file_by_attachment("att_1") == first
    # attachment_id 없는 행(헤드가 넣은 것)은 여러 개 둘 수 있다
    ms.file_add(name="x", mime="text/plain", size=1, kind="file", source="head")
    ms.file_add(name="y", mime="text/plain", size=1, kind="file", source="head")
    assert ms.file_totals() == (3, 3)


# -- 위임 기록 ------------------------------------------------------------------------------------------------------
@pytest.fixture
def deleg(seed, store, ms):
    """헤드(mira)의 원래 주제와 대상(atlas) 주제, 각 세션과 전달을 심고 위임을 만드는 함수를 돌려준다."""
    pid = seed.project("앱")
    origin_t, target_t = seed.topic(pid, "관제"), seed.topic(pid, "대상")
    head_sid, atlas_sid = seed.session(origin_t, "mira"), seed.session(target_t, "atlas")
    origin_msg = seed.user(origin_t, "atlas에게 맡겨", ["mira"])
    origin_dlv = seed.delivery(origin_msg, head_sid)

    class D:
        pass

    d = D()
    d.pid, d.origin_t, d.target_t, d.head_sid, d.atlas_sid = pid, origin_t, target_t, head_sid, atlas_sid
    d.origin_msg, d.origin_dlv = origin_msg, origin_dlv

    def make(digest="dg1", origin_delivery=None, round=1):
        tm = seed.user(target_t, "지시", ["atlas"])
        td = seed.delivery(tm, atlas_sid)
        return ms.delegation_add(head_profile="mira", origin_topic_id=origin_t, origin_message_id=origin_msg,
                                 origin_delivery_id=origin_delivery or origin_dlv, origin_session_id=head_sid,
                                 target_profile="atlas", target_topic_id=target_t, target_message_id=tm,
                                 target_delivery_id=td, created_topic=False, digest=digest, round=round)

    def report_delivery(state="running", error_code=None):
        rd = seed.delivery(origin_msg, head_sid, state=state)
        store.run("UPDATE deliveries SET error_code = ? WHERE id = ?", (error_code, rd))
        return rd

    d.make, d.report_delivery = make, report_delivery
    return d


def test_delegation_add_and_lookups(ms, deleg, clock):
    x = deleg.make()
    assert x.id.startswith("dlg_") and len(x.id) == 16
    assert (x.head_profile, x.origin_topic_id, x.origin_message_id, x.origin_delivery_id, x.origin_session_id) == (
        "mira", deleg.origin_t, deleg.origin_msg, deleg.origin_dlv, deleg.head_sid)
    assert (x.target_profile, x.target_topic_id, x.created_topic, x.digest, x.round) == ("atlas", deleg.target_t, False, "dg1", 1)
    assert (x.state, x.report_delivery_id, x.report_attempts, x.stopped_by_user, x.created_at, x.reported_at) == (
        "sent", None, 0, False, "2026-01-01T00:00:00Z", None)
    assert ms.delegation(x.id) == x and ms.delegation("dlg_none") is None
    assert ms.delegation_by_target(x.target_delivery_id) == x and ms.delegation_by_target("dlv_none") is None
    y = deleg.make(digest="dg2")
    deleg.make(digest="dg1", origin_delivery="dlv_other")
    assert ms.delegation_same(deleg.origin_dlv, "dg1") == x
    assert ms.delegation_same(deleg.origin_dlv, "dg2") == y
    assert ms.delegation_same(deleg.origin_dlv, "dg3") is None and ms.delegation_same("dlv_none", "dg1") is None
    # 대상 전달은 위임 하나에만
    with pytest.raises(sqlite3.IntegrityError):
        ms.delegation_add(head_profile="mira", origin_topic_id=deleg.origin_t, origin_message_id=deleg.origin_msg,
                          origin_delivery_id=deleg.origin_dlv, origin_session_id=deleg.head_sid, target_profile="atlas",
                          target_topic_id=deleg.target_t, target_message_id="m", target_delivery_id=x.target_delivery_id,
                          created_topic=True, digest="d", round=2)


def test_delegation_add_and_claim_join_caller_transaction(ms, deleg, store):
    rd = deleg.report_delivery()
    with pytest.raises(RuntimeError):
        with ms.txn():
            x = deleg.make()
            assert ms.delegation_claim(x.id, rd) is True
            raise RuntimeError("되돌림")
    assert ms.delegation(x.id) is None and ms.delegations_open() == []
    # 트랜잭션 밖에서도 동작한다
    y = deleg.make()
    assert ms.delegation_claim(y.id, rd) is True and ms.delegation(y.id).state == "reporting"
    assert not store.conn.in_transaction


def test_delegation_claim_only_once_from_sent(ms, deleg):
    x = deleg.make()
    r1, r2 = deleg.report_delivery(), deleg.report_delivery()
    assert ms.delegation_claim(x.id, r1) is True
    got = ms.delegation(x.id)
    assert (got.state, got.report_delivery_id) == ("reporting", r1)
    assert ms.delegation_claim(x.id, r2) is False
    assert ms.delegation(x.id).report_delivery_id == r1
    assert ms.delegation_claim("dlg_none", r2) is False
    z = deleg.make(digest="dg2")
    assert ms.delegation_skip(z.id) is True
    assert ms.delegation_claim(z.id, r2) is False and ms.delegation(z.id).state == "skipped"


@pytest.mark.parametrize("target, report, closed, expected", [
    (("queued", None), None, None, "working"),
    (("running", None), None, None, "working"),
    (("done", None), None, None, None),                                   # 보고를 만들지 못했다
    (("failed", "hermes_error"), None, None, None),
    (("done", None), ("queued", None), None, "reporting"),
    (("done", None), ("running", None), None, "reporting"),
    (("failed", "hermes_error"), ("queued", None), None, "failed"),
    (("failed", "hermes_unavailable"), ("running", None), None, "failed"),
    (("failed", None), ("running", None), None, "failed"),
    (("failed", "interrupted"), ("running", None), None, "reporting"),    # 멈췄거나 꺼져서 닫힌 것은 오류가 아니다
    (("done", None), ("failed", "hermes_error"), None, None),             # 위임은 reporting에 남지만 보고는 끝났다
    (("done", None), ("done", None), None, None),
    (("done", None), ("done", None), "reported", None),
    (("done", None), ("running", None), "skipped", None),
])
def test_waiting_on_state_table(ms, deleg, store, target, report, closed, expected):
    x = deleg.make()
    store.run("UPDATE deliveries SET state = ?, error_code = ? WHERE id = ?", (*target, x.target_delivery_id))
    if report is not None:
        assert ms.delegation_claim(x.id, deleg.report_delivery(state=report[0], error_code=report[1])) is True
    if closed == "reported":
        assert ms.delegation_reported(x.id) is True
    elif closed == "skipped":
        assert ms.delegation_skip(x.id) is True
    item = {"delegation_id": x.id, "profile": "atlas", "topic_id": deleg.target_t, "state": expected, "delivery_id": x.target_delivery_id}
    if target == ("failed", "interrupted"):
        item["stopped"] = True  # 그 밖에는 키가 없다
    assert ms.waiting_on([deleg.origin_t]) == ({deleg.origin_t: [item]} if expected else {})


def test_waiting_on_reads_many_topics_at_once_in_creation_order(ms, deleg, seed, store):
    x, y = deleg.make(), deleg.make(digest="dg2")
    second = seed.topic(deleg.pid, "다른 원래 주제")
    z = deleg.make(digest="dg3")
    store.run("UPDATE head_delegations SET origin_topic_id = ? WHERE id = ?", (second, z.id))
    own = deleg.make(digest="dg4")  # 원래 주제에 맡긴 일은 그 주제의 상태가 이미 보여 준다
    store.run("UPDATE head_delegations SET target_topic_id = origin_topic_id WHERE id = ?", (own.id,))
    store.run("UPDATE deliveries SET state = 'running'")
    got = ms.waiting_on([second, deleg.origin_t, deleg.target_t, "t_none"])
    assert {topic: [w["delegation_id"] for w in items] for topic, items in got.items()} == {deleg.origin_t: [x.id, y.id], second: [z.id]}
    assert set(ms.waiting_on([second])) == {second} and ms.waiting_on([]) == {}


def test_delegation_swap_conditions(ms, deleg, store):
    x = deleg.make()
    old = deleg.report_delivery(state="failed", error_code="interrupted")
    new = deleg.report_delivery(state="queued")
    # (1) 상태가 reporting이 아님(sent)
    assert ms.delegation_swap(x.id, old, new, auto=True) is False
    assert ms.delegation_claim(x.id, old) is True
    # (2) 기대 전달이 지금 보고 전달과 다름
    other = deleg.report_delivery(state="failed")
    assert ms.delegation_swap(x.id, other, new, auto=True) is False
    # (3) 기대 전달이 failed가 아님
    store.run("UPDATE deliveries SET state = 'running' WHERE id = ?", (old,))
    assert ms.delegation_swap(x.id, old, new, auto=True) is False
    assert ms.delegation(x.id).report_delivery_id == old and ms.delegation(x.id).report_attempts == 0
    # (4) 정상
    store.run("UPDATE deliveries SET state = 'failed' WHERE id = ?", (old,))
    assert ms.delegation_swap(x.id, old, new, auto=True) is True
    got = ms.delegation(x.id)
    assert (got.state, got.report_delivery_id, got.report_attempts) == ("reporting", new, 1)
    # 같은 옛 전달로 두 번째 교체는 거짓(늦은 쪽)
    later = deleg.report_delivery(state="queued")
    assert ms.delegation_swap(x.id, old, later, auto=False) is False
    assert ms.delegation(x.id).report_delivery_id == new
    # reported·skipped에서는 거짓
    store.run("UPDATE deliveries SET state = 'failed' WHERE id = ?", (new,))
    assert ms.delegation_skip(x.id) is True
    assert ms.delegation_swap(x.id, new, later, auto=True) is False
    # 없는 전달을 기대하면 거짓(서브쿼리가 NULL)
    y = deleg.make(digest="dg2")
    assert ms.delegation_claim(y.id, "dlv_missing") is True
    assert ms.delegation_swap(y.id, "dlv_missing", later, auto=True) is False


def test_delegation_swap_auto_vs_user(ms, deleg, store):
    x = deleg.make()
    r1 = deleg.report_delivery(state="failed", error_code="interrupted")
    assert ms.delegation_claim(x.id, r1) is True
    assert ms.delegation_stop(r1) is True
    assert ms.delegation(x.id).stopped_by_user is True
    # 자동: 시도 +1, stopped_by_user는 그대로
    r2 = deleg.report_delivery(state="failed", error_code="interrupted")
    assert ms.delegation_swap(x.id, r1, r2, auto=True) is True
    got = ms.delegation(x.id)
    assert (got.report_attempts, got.stopped_by_user) == (1, True)
    # 사용자: 시도 그대로, stopped_by_user를 0으로
    r3 = deleg.report_delivery(state="queued")
    assert ms.delegation_swap(x.id, r2, r3, auto=False) is True
    got = ms.delegation(x.id)
    assert (got.report_delivery_id, got.report_attempts, got.stopped_by_user) == (r3, 1, False)


def test_delegation_by_report_only_current(ms, deleg):
    x = deleg.make()
    r1 = deleg.report_delivery(state="failed", error_code="interrupted")
    r2 = deleg.report_delivery(state="queued")
    assert ms.delegation_by_report(r1) is None
    assert ms.delegation_claim(x.id, r1) is True
    assert ms.delegation_by_report(r1).id == x.id
    assert ms.delegation_swap(x.id, r1, r2, auto=True) is True
    assert ms.delegation_by_report(r1) is None
    assert ms.delegation_by_report(r2).id == x.id


def test_delegation_stop_reported_skip(ms, deleg, clock):
    x = deleg.make()
    r1 = deleg.report_delivery()
    assert ms.delegation_stop(r1) is False  # 아직 보고 전달이 아님
    assert ms.delegation_reported(x.id) is False  # sent에서는 거짓
    assert ms.delegation_claim(x.id, r1) is True
    assert ms.delegation_stop(r1) is True and ms.delegation(x.id).stopped_by_user is True
    assert ms.delegation_stop(r1, False) is True and ms.delegation(x.id).stopped_by_user is False
    assert ms.delegation_stop("dlv_none") is False
    clock.advance(5)
    assert ms.delegation_reported(x.id) is True
    got = ms.delegation(x.id)
    assert (got.state, got.reported_at) == ("reported", "2026-01-01T00:00:05Z")
    assert ms.delegation_reported(x.id) is False
    assert ms.delegation_stop(r1) is False  # reported면 표시를 바꾸지 않는다
    assert ms.delegation_skip(x.id) is False  # reported는 닫힌 상태
    y, z = deleg.make(digest="dg2"), deleg.make(digest="dg3")
    assert ms.delegation_skip(y.id) is True and ms.delegation(y.id).state == "skipped"
    assert ms.delegation_skip(y.id) is False
    assert ms.delegation_claim(z.id, deleg.report_delivery()) is True
    assert ms.delegation_skip(z.id) is True and ms.delegation_reported(z.id) is False
    assert ms.delegation_skip("dlg_none") is False


def test_delegations_open_and_linked(ms, deleg):
    a = deleg.make(digest="a")
    b = deleg.make(digest="b")
    c = deleg.make(digest="c")
    d = deleg.make(digest="d", origin_delivery="dlv_other")
    ra, rb = deleg.report_delivery(), deleg.report_delivery()
    assert ms.delegation_claim(a.id, ra) is True
    assert ms.delegation_claim(b.id, rb) is True and ms.delegation_reported(b.id) is True
    assert ms.delegation_skip(c.id) is True
    assert [x.id for x in ms.delegations_open()] == [a.id, d.id]

    # 원래 전달: 그 전달 중에 넘긴 것(만든 순서, 상태 무관)
    assert [(r, x.id) for r, x in ms.delegations_linked(deleg.origin_dlv)] == [("sent", a.id), ("sent", b.id), ("sent", c.id)]
    # 보고 전달: reporting·reported만
    assert [(r, x.id) for r, x in ms.delegations_linked(ra)] == [("report", a.id)]
    assert [(r, x.id) for r, x in ms.delegations_linked(rb)] == [("report", b.id)]
    # 보고 턴 안에서 다시 넘기면 sent가 먼저, report가 뒤
    e = deleg.make(digest="e", origin_delivery=ra, round=2)
    assert [(r, x.id) for r, x in ms.delegations_linked(ra)] == [("sent", e.id), ("report", a.id)]
    assert e.round == 2
    # skipped된 위임의 보고 전달에는 report 줄이 없다
    assert ms.delegation_skip(a.id) is True
    assert [(r, x.id) for r, x in ms.delegations_linked(ra)] == [("sent", e.id)]
    assert ms.delegations_linked("dlv_none") == []


def test_delivery_state_and_reply_of(ms, seed, store):
    pid = seed.project("앱")
    tid = seed.topic(pid)
    sid = seed.session(tid, "atlas")
    m = seed.user(tid, "해줘", ["atlas"])
    running = seed.delivery(m, sid)
    done = seed.delivery(m, sid, state="done")
    failed = seed.delivery(m, sid, state="failed")
    done_noreply = seed.delivery(m, sid, state="done")
    reply = seed.agent(tid, "atlas", "끝났어요")
    partial = seed.agent(tid, "atlas", "", state="failed")
    store.run("UPDATE deliveries SET reply_message_id = ? WHERE id = ?", (reply, done))
    store.run("UPDATE deliveries SET reply_message_id = ?, error_code = 'hermes_error' WHERE id = ?", (partial, failed))
    store.run("UPDATE deliveries SET reply_message_id = ? WHERE id = ?", (reply, running))

    assert ms.delivery_state(running) == ("running", None)
    assert ms.delivery_state(failed) == ("failed", "hermes_error")
    assert ms.delivery_state("dlv_none") is None

    assert ms.reply_of(done) == ReplyInfo("done", "끝났어요", None)
    assert ms.reply_of(failed) == ReplyInfo("failed", "", "hermes_error")
    assert ms.reply_of(done_noreply) == ReplyInfo("done", "", None)
    assert ms.reply_of(running) is None
    assert ms.reply_of(seed.delivery(m, sid, state="queued")) is None
    assert ms.reply_of("dlv_none") is None


def test_reply_of_counts_user_denials_and_timeouts(ms, seed):
    tid = seed.topic(seed.project("앱"))
    sid = seed.session(tid, "atlas")
    m = seed.user(tid, "해줘", ["atlas"])
    done, other = seed.delivery(m, sid, state="done"), seed.delivery(m, sid, state="done")

    def closed(kind, resolved_by, resolution, delivery_id=done):
        seed.pending(tid, "atlas", kind, delivery_id=delivery_id, resolved_by=resolved_by, resolution=resolution)

    closed("approval", "user", {"choice": "deny"})
    closed("approval", "user", {"choice": "deny"})
    closed("approval", "user", {"choice": "allow_once"})
    closed("approval", "auto", {"choice": "allow_once"})
    closed("approval", "auto", {"choice": "deny"})          # 플러그인이 닫은 것은 사용자의 거절이 아니다
    closed("approval", "timeout", {"choice": "deny"})       # 답이 없던 허락도 deny로 적히지만 거절로 세지 않는다
    closed("question", "timeout", {"answers": {"q1": None}})
    closed("question", "timeout", {"answers": {"q1": None}})
    closed("question", "user", {"answers": {"q1": None}})   # 건너뛴 질문
    closed("approval", "user", {"choice": "deny"}, other)
    assert ms.reply_of(done) == ReplyInfo("done", "", None, denied=2, timed_out=3)
    assert ms.reply_of(other) == ReplyInfo("done", "", None, denied=1)
