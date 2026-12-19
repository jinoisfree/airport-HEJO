"""AC9: 점진 로딩 — 프로젝트 목록·프로젝트별 주제 목록·주제별 메시지 목록이 모두 `limit`와 불투명 커서(`before`/`after`)로 페이지를 준다.
정렬은 안정적이고 페이지 경계에서 중복·누락이 없다. 페이지 상한(항목 수·바이트)은 계약 상수이고 만료된 커서는 `cursor_expired`다.

보호하는 계약: 3절 상수 표, 7절 페이지 계약(정렬 키·커서·바이트 상한·`cursor_expired` 410·`invalid_cursor` 400)."""

from __future__ import annotations

import json

from harness import TestClock, async_test, make_env, new_topic
from hejo_app import constants
from hejo_app.constants import CURSOR_TTL_SECONDS, PAGE_MAX_BYTES
from hejo_app.pages import CursorScope, ListSource, decode_cursor, encode_cursor
from seed import Seeder

URL_MESSAGES = "/topics/{}/messages"


def seed_messages(env, topic_id: str, count: int, *, text=lambda i: f"메시지 {i}", start: int = 1) -> None:
    seed = Seeder(env.runtime)
    for i in range(start, start + count):
        seed.user_message(f"msg_bulk_{topic_id}_{i}", topic_id, i, text(i), ["mira"])


async def walk(env, url: str, direction: str, first: dict, query: dict | None = None) -> list[list[str]]:
    """커서를 따라 끝까지 가며 페이지마다 항목 id 목록을 모은다."""
    pages = [[i["id"] for i in first["items"]]]
    page = first
    while page["page"][direction]:
        page = await env.ok(await env.get(url, **{direction: page["page"][direction], **(query or {})}))
        pages.append([i["id"] for i in page["items"]])
    return pages


def test_page_constants_are_the_contract_values():
    assert (constants.PROJECTS_LIMIT_DEFAULT, constants.PROJECTS_LIMIT_MAX) == (20, 50)
    assert (constants.TOPICS_LIMIT_DEFAULT, constants.TOPICS_LIMIT_MAX) == (30, 100)
    assert (constants.MESSAGES_LIMIT_DEFAULT, constants.MESSAGES_LIMIT_MAX) == (30, 100)
    assert (PAGE_MAX_BYTES, CURSOR_TTL_SECONDS, constants.PENDING_MAX_ITEMS) == (262144, 3600, 200)


@async_test
async def test_messages_latest_page_first_then_older_pages_without_gaps_or_duplicates(hermes_home):
    async with make_env(hermes_home) as env:
        _, tid = await new_topic(env)
        seed_messages(env, tid, 23)
        latest = await env.ok(await env.get(URL_MESSAGES.format(tid), limit=7))
        assert [m["seq"] for m in latest["items"]] == list(range(17, 24))  # 가장 최신 페이지, 오름차순
        assert latest["page"]["after"] is None and latest["page"]["before"] and latest["page"]["limit"] == 7
        pages = await walk(env, URL_MESSAGES.format(tid), "before", latest, {"limit": 7})
        flat = [i for page in reversed(pages) for i in page]
        assert len(flat) == len(set(flat)) == 23  # 중복도 누락도 없다
        assert flat == [f"msg_bulk_{tid}_{i}" for i in range(1, 24)]
        assert [len(p) for p in pages] == [7, 7, 7, 2]


@async_test
async def test_messages_following_forward_from_an_older_page_and_new_messages_do_not_break_boundaries(hermes_home):
    async with make_env(hermes_home) as env:
        _, tid = await new_topic(env)
        seed_messages(env, tid, 10)
        latest = await env.ok(await env.get(URL_MESSAGES.format(tid), limit=4))  # seq 7..10
        older = await env.ok(await env.get(URL_MESSAGES.format(tid), limit=4, before=latest["page"]["before"]))  # 3..6
        assert [m["seq"] for m in older["items"]] == [3, 4, 5, 6]
        seed_messages(env, tid, 3, start=11)  # 그 사이에 새 메시지가 생겼다
        newer = await env.ok(await env.get(URL_MESSAGES.format(tid), limit=4, after=older["page"]["after"]))  # 따라잡기
        assert [m["seq"] for m in newer["items"]] == [7, 8, 9, 10]
        more = await env.ok(await env.get(URL_MESSAGES.format(tid), limit=4, after=newer["page"]["after"]))
        assert [m["seq"] for m in more["items"]] == [11, 12, 13] and more["page"]["after"] is None
        # 같은 커서를 다시 보내면 같은 결과(그 뒤에 생긴 항목만 더해짐)
        again = await env.ok(await env.get(URL_MESSAGES.format(tid), limit=4, after=older["page"]["after"]))
        assert [m["seq"] for m in again["items"]] == [7, 8, 9, 10]


@async_test
async def test_empty_list_has_no_cursors_and_single_page_has_none(hermes_home):
    async with make_env(hermes_home) as env:
        _, tid = await new_topic(env)
        empty = await env.ok(await env.get(URL_MESSAGES.format(tid)))
        assert empty == {"items": [], "page": {"limit": 30, "before": None, "after": None, "bytes_capped": False}}
        seed_messages(env, tid, 3)
        full = await env.ok(await env.get(URL_MESSAGES.format(tid)))
        assert len(full["items"]) == 3 and full["page"]["before"] is None and full["page"]["after"] is None


@async_test
async def test_projects_are_listed_oldest_first_and_paged_both_ways(hermes_home):
    async with make_env(hermes_home) as env:
        ids = [(await env.ok(await env.post("/projects", {"name": f"P{i}"}), 201))["id"] for i in range(7)]
        first = await env.ok(await env.get("/projects", limit=3))
        assert [p["id"] for p in first["items"]] == ids[:3] and first["page"]["before"] is None
        pages = await walk(env, "/projects", "after", first, {"limit": 3})
        assert [i for p in pages for i in p] == ids and [len(p) for p in pages] == [3, 3, 1]
        last = await env.ok(await env.get("/projects", limit=3, after=first["page"]["after"]))
        back = await env.ok(await env.get("/projects", limit=3, before=last["page"]["before"]))  # 위로 되돌아가기
        assert [p["id"] for p in back["items"]] == ids[:3]
        await env.ok(await env.delete(f"/projects/{ids[3]}"))  # 기준 항목이 사라져도 정렬 키만으로 이어 간다
        resumed = await env.ok(await env.get("/projects", limit=3, after=first["page"]["after"]))
        assert [p["id"] for p in resumed["items"]] == ids[4:7]


@async_test
async def test_topics_are_newest_first_filtered_counted_and_cursors_are_bound_to_the_query(hermes_home):
    async with make_env(hermes_home) as env:
        pid, _ = await new_topic(env, title="1")
        topics = [(await env.ok(await env.post(f"/projects/{pid}/topics", {"title": str(i)}), 201))["id"] for i in range(2, 9)]
        first = await env.ok(await env.get(f"/projects/{pid}/topics", limit=3))
        assert [t["flight_no"] for t in first["items"]] == [8, 7, 6]  # 편명 내림차순(최신이 위)
        assert first["counts"] == {"all": 8, "active": 0, "done": 8}
        pages = await walk(env, f"/projects/{pid}/topics", "after", first, {"limit": 3})
        assert [len(p) for p in pages] == [3, 3, 2]
        await env.ok(await env.post(f"/topics/{topics[2]}/archive"))  # 보관한 주제는 기본에서 빠지고 counts에서도 빠진다
        listed = await env.ok(await env.get(f"/projects/{pid}/topics", limit=100))
        assert len(listed["items"]) == 7 and listed["counts"]["all"] == 7
        with_archived = await env.ok(await env.get(f"/projects/{pid}/topics", limit=100, include_archived="true"))
        assert len(with_archived["items"]) == 8 and with_archived["counts"]["all"] == 7
        # 필터·보관 포함 여부는 커서에 묶인다
        cursor = first["page"]["after"]
        for q in ({"filter": "done"}, {"include_archived": "true"}):
            resp = await env.get(f"/projects/{pid}/topics", after=cursor, **q)
            assert (resp.status_code, resp.json()["error"]["code"]) == (400, "invalid_cursor"), q
        assert (await env.get(f"/projects/{pid}/topics", filter="bogus")).status_code == 400
        assert (await env.get(f"/projects/{pid}/topics", include_archived="yes")).status_code == 400
        assert (await env.ok(await env.get(f"/projects/{pid}/topics", filter="active")))["items"] == []
        other = await env.ok(await env.post("/projects", {"name": "다른"}), 201)
        wrong = await env.get(f"/projects/{other['id']}/topics", after=cursor)  # 다른 프로젝트의 커서
        assert wrong.json()["error"]["code"] == "invalid_cursor"


@async_test
async def test_limit_default_max_and_invalid_values(hermes_home):
    async with make_env(hermes_home) as env:
        pid, tid = await new_topic(env)
        seed_messages(env, tid, 120)
        assert (await env.ok(await env.get(URL_MESSAGES.format(tid))))["page"]["limit"] == 30
        big = await env.ok(await env.get(URL_MESSAGES.format(tid), limit=1000))
        assert big["page"]["limit"] == 100 and len(big["items"]) == 100  # 최대로 줄여 처리하고 실제 값을 돌려준다
        for bad in ("0", "-1", "abc", "1.5", ""):
            resp = await env.get(URL_MESSAGES.format(tid), limit=bad)
            assert (resp.status_code, resp.json()["error"]["code"]) == (400, "invalid_request"), bad
        cursor = big["page"]["before"]
        both = await env.get(URL_MESSAGES.format(tid), before=cursor, after=cursor)
        assert both.status_code == 400 and both.json()["error"]["code"] == "invalid_request"
        assert (await env.ok(await env.get("/projects")))["page"]["limit"] == 20
        assert (await env.ok(await env.get("/projects", limit=999)))["page"]["limit"] == 50
        assert (await env.ok(await env.get(f"/projects/{pid}/topics")))["page"]["limit"] == 30
        assert (await env.ok(await env.get(f"/projects/{pid}/topics", limit=999)))["page"]["limit"] == 100


@async_test
async def test_byte_cap_limits_items_per_page_and_traversal_still_covers_everything_once(hermes_home):
    async with make_env(hermes_home) as env:
        _, tid = await new_topic(env)
        big = "가" * 40000  # 항목당 약 117 KiB(UTF-8) → 한 페이지에 두 개까지
        seed_messages(env, tid, 7, text=lambda i: f"{i}:" + big)
        page = await env.ok(await env.get(URL_MESSAGES.format(tid), limit=100))
        assert page["page"]["bytes_capped"] is True and 1 <= len(page["items"]) < 7
        assert len(json.dumps(page["items"], ensure_ascii=False, separators=(",", ":")).encode()) <= PAGE_MAX_BYTES
        # 상한에 걸려도 최신 쪽이 처음이고, 앵커에 이어지는 쪽부터 채워 사이에 빈틈이 없다
        assert page["items"][-1]["seq"] == 7
        seen = [m["seq"] for m in page["items"]]
        while page["page"]["before"]:
            page = await env.ok(await env.get(URL_MESSAGES.format(tid), limit=100, before=page["page"]["before"]))
            assert len(json.dumps(page["items"], ensure_ascii=False, separators=(",", ":")).encode()) <= PAGE_MAX_BYTES
            seen = [m["seq"] for m in page["items"]] + seen
        assert seen == list(range(1, 8))  # 중복 없이 전부, 오름차순
        # 가장 오래된 페이지에서 앞으로(after) 따라가도 같은 순서로 한 번씩 나온다
        forward = [m["seq"] for m in page["items"]]
        while page["page"]["after"]:
            page = await env.ok(await env.get(URL_MESSAGES.format(tid), limit=100, after=page["page"]["after"]))
            assert len(json.dumps(page["items"], ensure_ascii=False, separators=(",", ":")).encode()) <= PAGE_MAX_BYTES
            forward += [m["seq"] for m in page["items"]]
        assert forward == list(range(1, 8))


@async_test
async def test_single_item_larger_than_the_cap_is_still_returned_alone(hermes_home):
    async with make_env(hermes_home) as env:
        _, tid = await new_topic(env)
        seed_messages(env, tid, 3, text=lambda i: "가" * 100000 if i == 2 else "짧음")  # 가운데 항목 하나가 상한(256 KiB)을 넘는다
        page = await env.ok(await env.get(URL_MESSAGES.format(tid), limit=100))
        assert [m["seq"] for m in page["items"]] == [3] and page["page"]["bytes_capped"] is True
        middle = await env.ok(await env.get(URL_MESSAGES.format(tid), limit=100, before=page["page"]["before"]))
        assert [m["seq"] for m in middle["items"]] == [2]  # 항목 하나가 단독으로 상한을 넘으면 그 하나만 담는다
        oldest = await env.ok(await env.get(URL_MESSAGES.format(tid), limit=100, before=middle["page"]["before"]))
        assert [m["seq"] for m in oldest["items"]] == [1] and oldest["page"]["before"] is None


@async_test
async def test_expired_cursors_ttl_and_epoch_and_malformed_ones(hermes_home):
    clock = TestClock()
    async with make_env(hermes_home, clock=clock) as env:
        _, tid = await new_topic(env)
        seed_messages(env, tid, 10)
        page = await env.ok(await env.get(URL_MESSAGES.format(tid), limit=3))
        cursor = page["page"]["before"]
        clock.advance(CURSOR_TTL_SECONDS)  # 정확히 TTL: 아직 유효
        assert (await env.get(URL_MESSAGES.format(tid), limit=3, before=cursor)).status_code == 200
        clock.advance(1)
        expired = await env.get(URL_MESSAGES.format(tid), limit=3, before=cursor)
        assert expired.status_code == 410 and expired.json()["error"]["code"] == "cursor_expired"
        assert expired.json()["error"]["details"] == {"reason": "ttl"}
        # DB가 교체·복원돼 epoch가 달라지면 만료
        fresh = await env.ok(await env.get(URL_MESSAGES.format(tid), limit=3))
        env.runtime.store.run("UPDATE meta SET value = 'beefbeef' WHERE key = 'db_epoch'")
        swapped = await env.get(URL_MESSAGES.format(tid), limit=3, before=fresh["page"]["before"])
        assert swapped.status_code == 410 and swapped.json()["error"]["details"] == {"reason": "epoch"}
        # 해석 불가·다른 목록의 커서는 400 invalid_cursor
        scope = CursorScope("messages", tid)
        epoch = env.runtime.store.epoch
        for bad in ("not_a_cursor", "", "!!!", encode_cursor(CursorScope("projects", ""), 3, 0, epoch)[:-3],
                    encode_cursor(scope, 2**63, int(clock.now().timestamp()), epoch),
                    encode_cursor(scope, 3, True, epoch),
                    "!!!!" + encode_cursor(scope, 3, int(clock.now().timestamp()), epoch),
                    encode_cursor(CursorScope("projects", ""), 3, int(clock.now().timestamp()), epoch),
                    encode_cursor(CursorScope("messages", "topic_other"), 3, int(clock.now().timestamp()), epoch)):
            resp = await env.get(URL_MESSAGES.format(tid), before=bad)
            assert (resp.status_code, resp.json()["error"]["code"]) == (400, "invalid_cursor"), bad
        good = encode_cursor(scope, 4, int(clock.now().timestamp()), epoch)
        assert [m["seq"] for m in (await env.ok(await env.get(URL_MESSAGES.format(tid), limit=2, before=good)))["items"]] == [2, 3]


def test_cursor_is_opaque_but_round_trips_scope_key_and_validates():
    scope = CursorScope("topics", "proj_x", "all:false")
    cursor = encode_cursor(scope, 42, 1000, "abcd")
    assert "42" not in cursor and "proj_x" not in cursor  # 클라이언트가 해석할 수 없다(불투명)
    assert decode_cursor(cursor, scope, "abcd", 1000 + 5) == 42


def test_list_source_boundaries_for_descending_lists():
    rows = [{"k": n} for n in (9, 8, 6, 5, 2)]
    source = ListSource(rows, lambda r: r["k"], descending=True)
    assert [r["k"] for r in source.first(2)] == [9, 8] and [r["k"] for r in source.last(2)] == [5, 2]
    assert [r["k"] for r in source.after(8, 2)] == [6, 5] and [r["k"] for r in source.before(5, 2)] == [8, 6]
    assert source.has_before(9) is False and source.has_before(8) is True
    assert source.has_after(2) is False and source.has_after(5) is True
    assert [r["k"] for r in source.after(7, 5)] == [6, 5, 2]  # 기준 키가 목록에 없어도(삭제·필터 밖) 키로 이어 간다
    assert [r["k"] for r in source.before(7, 5)] == [9, 8]
