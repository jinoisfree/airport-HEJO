"""10단계 보완 1(연결 시점 기준, 계약 6절): `connected_at`을 정하는 규칙(PUT·DELETE·멤버 해제)과, 발견·가져오기가 `connected_at` 이후의
고객 행만 본다는 규칙. 시각은 시험 시계(`env.clock`)로 통제한다. 시험 시계의 시작은 2026-01-01T00:00:00Z(epoch 1767225600)다.
"""

from __future__ import annotations

import json

import pytest

from fake_customers import card_board
from harness import async_test, make_env
from test_stage10_sync import connect, events_after, messages_of, sid, topics_of

T0 = 1767225600.0  # 2026-01-01T00:00:00Z


def at(seconds: int) -> float:
    """시험 시계 시작(00:00:00Z)에서 `seconds`초 뒤의 epoch 초."""
    return T0 + seconds


def ts_at(seconds: int) -> str:
    return f"2026-01-01T{seconds // 3600:02d}:{seconds % 3600 // 60:02d}:{seconds % 60:02d}Z"


def stored(env, pid):
    row = env.runtime.store.one("SELECT customer_channel, customer_connected_at FROM projects WHERE id = ?", (pid,))
    return (json.loads(row["customer_channel"]) if row["customer_channel"] else None), row["customer_connected_at"]


async def put(env, pid, profile="mira", sources=("instagram", "naver_talk")):
    return await env.ok(await env.put(f"/projects/{pid}/customer-channel", {"profile": profile, "sources": list(sources)}))


# -- connected_at을 정하는 규칙 -------------------------------------------------------------------------------------
@async_test
async def test_first_connect_sets_connected_at_to_server_time_in_response_get_and_column(tmp_path):
    async with make_env(tmp_path / "h") as env:
        project = await env.ok(await env.post("/projects", {"name": "고객", "members": ["mira"], "lead": "mira"}), 201)
        pid = project["id"]
        assert project["customer_channel"] is None and stored(env, pid) == (None, None)  # 연결이 없으면 열은 NULL
        env.clock.advance(125)
        body = await put(env, pid)
        assert body["customer_channel"] == {"profile": "mira", "sources": ["instagram", "naver_talk"], "connected_at": "2026-01-01T00:02:05Z"}
        assert list(body["customer_channel"]) == ["profile", "sources", "connected_at"]
        assert stored(env, pid)[1] == "2026-01-01T00:02:05Z"
        assert (await env.ok(await env.get(f"/projects/{pid}")))["customer_channel"] == body["customer_channel"]
        assert (await env.ok(await env.get("/projects")))["items"][0]["customer_channel"] == body["customer_channel"]


@async_test
async def test_same_profile_put_keeps_connected_at_even_when_only_sources_change(tmp_path):
    async with make_env(tmp_path / "h") as env:
        pid, _ = await connect(env, sources=("instagram",))
        first = (await env.ok(await env.get(f"/projects/{pid}")))["customer_channel"]["connected_at"]
        env.clock.advance(300)
        assert (await put(env, pid, sources=("instagram",)))["customer_channel"]["connected_at"] == first  # 같은 값(멱등)
        again = await put(env, pid, sources=("instagram", "naver_talk"))  # 출처 더하기
        assert again["customer_channel"]["connected_at"] == first and again["customer_channel"]["sources"] == ["instagram", "naver_talk"]
        env.clock.advance(300)
        fewer = await put(env, pid, sources=("naver_talk",))  # 출처 빼기
        assert fewer["customer_channel"]["connected_at"] == first
        assert stored(env, pid)[1] == first == "2026-01-01T00:00:00Z"
        assert (await env.ok(await env.get(f"/projects/{pid}")))["updated_at"] == "2026-01-01T00:10:00Z"  # 다른 필드는 평소대로 갱신된다


@async_test
async def test_profile_change_sets_a_new_connected_at(tmp_path):
    async with make_env(tmp_path / "h") as env:
        pid, _ = await connect(env)
        env.clock.advance(90)
        body = await put(env, pid, profile="atlas")
        assert body["customer_channel"]["connected_at"] == "2026-01-01T00:01:30Z" == stored(env, pid)[1]
        env.clock.advance(90)
        assert (await put(env, pid, profile="atlas", sources=("instagram",)))["customer_channel"]["connected_at"] == "2026-01-01T00:01:30Z"


@async_test
async def test_reconnect_after_delete_sets_a_new_connected_at_and_delete_clears_the_column(tmp_path):
    async with make_env(tmp_path / "h") as env:
        pid, _ = await connect(env)
        env.clock.advance(60)
        body = await env.ok(await env.delete(f"/projects/{pid}/customer-channel"))
        assert body["customer_channel"] is None and stored(env, pid) == (None, None)
        env.clock.advance(60)
        assert (await put(env, pid))["customer_channel"]["connected_at"] == "2026-01-01T00:02:00Z"
        await env.ok(await env.delete(f"/projects/{pid}/customer-channel"))  # 이미 끊긴 것을 다시 끊어도(멱등) 열은 NULL
        await env.ok(await env.delete(f"/projects/{pid}/customer-channel"))
        assert stored(env, pid) == (None, None)


@async_test
async def test_reconnect_after_the_connected_member_was_removed_sets_a_new_connected_at(tmp_path):
    async with make_env(tmp_path / "h") as env:
        pid, _ = await connect(env)
        await env.ok(await env.delete(f"/projects/{pid}/members/atlas"))  # 연결 직원이 아니면 연결은 그대로
        assert stored(env, pid)[1] == "2026-01-01T00:00:00Z"
        env.clock.advance(60)
        project = await env.ok(await env.delete(f"/projects/{pid}/members/mira"))
        assert project["customer_channel"] is None and stored(env, pid) == (None, None)
        env.clock.advance(60)
        await env.ok(await env.post(f"/projects/{pid}/members", {"profiles": ["mira"]}), 200)
        assert (await put(env, pid))["customer_channel"]["connected_at"] == "2026-01-01T00:02:00Z"


@async_test
async def test_rejected_put_leaves_connected_at_and_channel_untouched(tmp_path):
    async with make_env(tmp_path / "h") as env:
        pid, _ = await connect(env)
        before = stored(env, pid)
        env.clock.advance(60)
        for body, status in [({"profile": "nova", "sources": ["instagram"]}, 422), ({"profile": "mira", "sources": []}, 400),
                             ({"profile": "mira", "sources": ["instagram"], "connected_at": "2026-02-02T00:00:00Z"}, 400)]:
            r = await env.put(f"/projects/{pid}/customer-channel", body)
            assert r.status_code == status, r.text
        assert stored(env, pid) == before  # 200이 아니면 아무것도 저장하지 않는다


@async_test
async def test_connected_at_is_null_exactly_when_the_channel_is_null(tmp_path):
    async with make_env(tmp_path / "h") as env:
        pid, _ = await connect(env)
        other = (await env.ok(await env.post("/projects", {"name": "다른", "members": ["nova"]}), 201))["id"]
        rows = env.runtime.store.all("SELECT customer_channel IS NULL AS c, customer_connected_at IS NULL AS t FROM projects")
        assert all(r["c"] == r["t"] for r in rows) and {r["c"] for r in rows} == {0, 1}
        assert stored(env, other) == (None, None)


# -- 발견·가져오기는 연결 뒤의 고객 행만 본다 ---------------------------------------------------------------------------
@async_test
async def test_only_sessions_with_new_customer_rows_become_topics_and_old_cards_are_not_imported(tmp_path):
    """핵심 시나리오: 연결 전 고객 세션 3개(옛 카드) + 연결 뒤 새 세션 1개 + 연결 전부터 있던 옛 세션 1개에 연결 뒤 새 카드 → 주제 2개, 옛 카드 0개."""
    async with make_env(tmp_path / "h") as env:
        project = await env.ok(await env.post("/projects", {"name": "고객 문의", "members": ["mira", "atlas"], "lead": "mira"}), 201)
        pid, ws = project["id"], project["workspace_path"]
        for n in (1, 2, 3):  # 연결 전부터 있던 고객: 연결 전 카드만 있다
            env.customers.add_session("mira", sid(n), cwd=ws, title=f"옛 고객 {n}")
            env.customers.add_card("mira", sid(n), card_board(f"옛 {n}"), uid=f"old-{n}", ts=at(60 * n))
        env.customers.add_session("mira", sid(4), cwd=ws, title="옛 세션 고객")  # 연결 전부터 있던 세션
        env.customers.add_card("mira", sid(4), card_board("옛 4"), uid="old-4", ts=at(100))

        env.clock.advance(600)  # 00:10:00에 연결
        await env.ok(await env.put(f"/projects/{pid}/customer-channel", {"profile": "mira", "sources": ["instagram"]}))
        stats = await env.runtime.customers.run_once()
        assert stats.topics == 0 and stats.messages == 0 and await topics_of(env, pid) == []  # 연결 뒤 고객 행이 없으니 아무 주제도 없다

        env.customers.add_session("mira", sid(5), cwd=ws, title="새 고객")
        env.customers.add_card("mira", sid(5), card_board("새 5"), uid="new-5", ts=at(660))
        env.customers.add_card("mira", sid(4), card_board("새 4"), uid="new-4", ts=at(720))  # 옛 세션에 다시 온 문의
        stats = await env.runtime.customers.run_once()
        assert stats.topics == 2 and stats.messages == 2
        topics = {t["title"]: t for t in await topics_of(env, pid)}
        assert set(topics) == {"새 고객", "옛 세션 고객"}
        assert [m["text"] for m in await messages_of(env, topics["새 고객"]["id"])] == ["새 5 · 인스타그램 DM · 고객 A"]
        assert [m["text"] for m in await messages_of(env, topics["옛 세션 고객"]["id"])] == ["새 4 · 인스타그램 DM · 고객 A"]
        store = env.runtime.store
        assert store.scalar("SELECT COUNT(*) FROM messages WHERE hermes_message_uid LIKE 'old-%'") == 0
        assert store.scalar("SELECT COUNT(*) FROM messages") == 2
        # 이후 주기에도 옛 세션 셋은 주제가 되지 않는다
        stats = await env.runtime.customers.run_once()
        assert (stats.topics, stats.messages) == (0, 0) and len(await topics_of(env, pid)) == 2

        # 옛 고객 1이 다시 문의하면(새 카드) 그때 주제가 생기고 옛 카드는 여전히 가져오지 않는다
        env.customers.add_card("mira", sid(1), card_board("새 1"), uid="new-1", ts=at(900))
        stats = await env.runtime.customers.run_once()
        assert stats.topics == 1 and stats.messages == 1
        tid = next(t["id"] for t in await topics_of(env, pid) if t["title"] == "옛 고객 1")
        assert [m["text"] for m in await messages_of(env, tid)] == ["새 1 · 인스타그램 DM · 고객 A"]
        assert store.scalar("SELECT COUNT(*) FROM messages WHERE hermes_message_uid LIKE 'old-%'") == 0


@async_test
async def test_the_connected_second_is_included_and_one_second_before_is_not(tmp_path):
    async with make_env(tmp_path / "h") as env:
        project = await env.ok(await env.post("/projects", {"name": "고객", "members": ["mira"], "lead": "mira"}), 201)
        pid, ws = project["id"], project["workspace_path"]
        env.clock.advance(600)
        await env.ok(await env.put(f"/projects/{pid}/customer-channel", {"profile": "mira", "sources": ["instagram"]}))  # 00:10:00
        env.customers.add_session("mira", sid(1), cwd=ws, title="한 초 전")
        env.customers.add_card("mira", sid(1), card_board("전"), uid="before", ts=at(599.999))
        env.customers.add_session("mira", sid(2), cwd=ws, title="같은 초")
        env.customers.add_card("mira", sid(2), card_board("같음"), uid="same", ts=at(600))
        stats = await env.runtime.customers.run_once()
        assert stats.topics == 1 and stats.messages == 1
        assert [t["title"] for t in await topics_of(env, pid)] == ["같은 초"]


@async_test
async def test_text_rows_and_non_customer_rows_count_the_same_way_for_discovery(tmp_path):
    async with make_env(tmp_path / "h") as env:
        pid, ws = await connect(env)
        env.clock.advance(600)
        await put(env, pid, profile="atlas")  # 00:10:00에 새로 연결(프로필 변경)
        env.customers.add_session("atlas", sid(1), cwd=ws, title="HEJO 턴만")
        env.customers.add_turn("atlas", sid(1), "assistant", "HEJO 턴의 답", ts=at(700))  # `customer_delivery_id`가 없어 고객 행이 아니다
        env.customers.add_turn("atlas", sid(1), "user", "사용자 글", ts=at(701))
        env.customers.add_text("atlas", sid(1), "표지 없음", uid="x", delivery_id=None, ts=at(702))
        env.customers.add_session("atlas", sid(2), cwd=ws, title="글 알림")
        env.customers.add_text("atlas", sid(2), "알림", uid="note", delivery_id="d", ts=at(700))
        await env.runtime.customers.run_once()
        assert [t["title"] for t in await topics_of(env, pid)] == ["글 알림"]


@async_test
async def test_archived_topic_with_only_old_rows_is_not_revived_but_a_new_row_revives_it(tmp_path):
    async with make_env(tmp_path / "h") as env:
        pid, ws = await connect(env)  # 00:00:00 연결
        env.customers.add_session("mira", sid(1), cwd=ws, title="고객 A")
        env.customers.add_card("mira", sid(1), card_board("첫"), uid="u1", ts=at(30))
        await env.runtime.customers.run_once()
        tid = (await topics_of(env, pid))[0]["id"]
        await env.ok(await env.post(f"/topics/{tid}/archive"))

        # 끊었다가 다시 연결해 `connected_at`을 옮긴다: 이전에 가져오지 못한 행(00:01:00)은 새 기준 앞이다
        env.customers.add_card("mira", sid(1), card_board("끊긴 동안"), uid="u-gap", ts=at(60))
        env.clock.advance(120)
        await env.ok(await env.delete(f"/projects/{pid}/customer-channel"))
        env.clock.advance(120)
        await put(env, pid)  # 00:04:00
        seq = env.runtime.bus.last_seq
        stats = await env.runtime.customers.run_once()
        assert stats.revived == 0 and stats.messages == 0 and stats.topics == 0
        assert len(await topics_of(env, pid, include_archived="true")) == 1 and await topics_of(env, pid) == []
        assert env.runtime.bus.last_seq == seq  # 보관된 채, 이벤트도 없다

        env.customers.add_card("mira", sid(1), card_board("다시 문의"), uid="u-new", ts=at(300))
        stats = await env.runtime.customers.run_once()
        assert stats.revived == 1 and stats.messages == 1
        # 보관 당시 마지막이 승인 카드라 보관 해제로 mira가 HOLDING으로 돌아온다: agent.status가 먼저(hejo-v1-4, 11.4절 10항 (b))
        assert [e.type for e in events_after(env, seq)][:3] == ["agent.status", "topic.updated", "message.created"]
        assert (await env.ok(await env.get(f"/topics/{tid}")))["archived"] is False
        texts = [m["text"] for m in await messages_of(env, tid)]
        assert len(texts) == 2 and "끊긴 동안" not in " ".join(texts)  # 이미 가져온 첫 카드 + 새 카드. 끊긴 동안의 행은 가져오지 않는다


@async_test
async def test_reconnect_keeps_imported_rows_and_ignores_rows_from_the_disconnected_period(tmp_path):
    async with make_env(tmp_path / "h") as env:
        pid, ws = await connect(env)
        env.customers.add_session("mira", sid(1), cwd=ws, title="고객 A")
        env.customers.add_card("mira", sid(1), card_board("가져온"), uid="u1", ts=at(30))
        await env.runtime.customers.run_once()
        tid = (await topics_of(env, pid))[0]["id"]
        await env.ok(await env.delete(f"/projects/{pid}/customer-channel"))
        env.clock.advance(300)
        env.customers.add_card("mira", sid(1), card_board("끊긴 동안"), uid="u2", ts=at(120))
        env.customers.add_session("mira", sid(2), cwd=ws, title="끊긴 동안 세션")
        env.customers.add_card("mira", sid(2), card_board("끊긴 동안"), uid="u3", ts=at(150))
        env.clock.advance(300)
        await put(env, pid)  # 00:10:00에 다시 연결
        await env.runtime.customers.run_once()
        assert [m["text"] for m in await messages_of(env, tid)] == [card_board("가져온")["markdown"]]
        assert [t["title"] for t in await topics_of(env, pid)] == ["고객 A"]  # 끊긴 동안 생긴 세션은 새 연결 뒤 행이 있어야 주제가 된다


@async_test
@pytest.mark.parametrize("mentioned", [False, True])
async def test_profile_change_continues_the_same_customer_topic_and_reply_session(tmp_path, mentioned):
    async with make_env(tmp_path / "h") as env:
        pid, ws = await connect(env)
        env.customers.add_session("mira", sid(1), cwd=ws, title="고객 A")
        env.customers.add_text("mira", sid(1), "첫 문의", uid="first", ts=at(10))
        await env.runtime.customers.run_once()
        topic, = await topics_of(env, pid)
        tid = topic["id"]
        if mentioned:  # 새 담당에게 이 주제에서 이미 따로 물어본 적이 있다.
            await env.ok(await env.post(f"/topics/{tid}/messages", {"text": "확인해줘", "to": ["atlas"]}), 201)
            await env.idle()
        previous = await messages_of(env, tid)
        await env.ok(await env.post(f"/topics/{tid}/archive"))

        env.clock.advance(90)
        await put(env, pid, profile="atlas")
        env.customers.add_session("atlas", sid(1), cwd=ws, title="다른 제목")
        env.customers.add_text("atlas", sid(1), "교체 전", uid="old", ts=at(89))
        env.customers.add_text("mira", sid(1), "이전 담당에게만 온 글", ts=at(91))
        await env.runtime.customers.run_once()
        assert await topics_of(env, pid) == []

        board = card_board("새 문의")
        env.customers.add_card("atlas", sid(1), board, uid="new", ts=at(92))
        stats = await env.runtime.customers.run_once()
        assert (stats.topics, stats.revived, stats.messages) == (0, 1, 1)
        await env.runtime.customers.run_once()
        current, = await topics_of(env, pid)
        assert (current["id"], current["flight_no"], current["title"]) == (tid, topic["flight_no"], "고객 A")
        assert current["default_recipient"] == {"profile": "atlas", "reason": "last_responder"}
        messages = await messages_of(env, tid)
        assert messages[:-1] == previous
        assert (messages[-1]["author_profile"], messages[-1]["card"]) == ("atlas", board)

        env.fake.bind_session(sid(1), "atlas")
        await env.ok(await env.post(f"/topics/{tid}/messages", {"text": "승인"}), 201)
        await env.idle()
        turn = env.fake.calls_of("run_turn")[-1]
        assert (turn["profile"], turn["session"], turn["text"]) == ("atlas", sid(1), "승인")


@async_test
async def test_adding_a_source_later_picks_up_that_sources_sessions_with_rows_after_connected_at(tmp_path):
    """출처만 바꾼 PUT은 `connected_at`을 옮기지 않으므로, 나중에 더한 출처에 연결 뒤 행이 이미 있으면 다음 주기에 주제가 된다(계약 PUT 설명)."""
    async with make_env(tmp_path / "h") as env:
        pid, ws = await connect(env, sources=("instagram",))
        env.customers.add_session("mira", sid(1, "naver_talk"), source="naver_talk", cwd=ws, title="톡톡 고객")
        env.customers.add_card("mira", sid(1, "naver_talk"), card_board("톡톡"), uid="n1", ts=at(30))
        await env.runtime.customers.run_once()
        assert await topics_of(env, pid) == []
        env.clock.advance(600)
        await put(env, pid, sources=("instagram", "naver_talk"))
        assert stored(env, pid)[1] == "2026-01-01T00:00:00Z"
        await env.runtime.customers.run_once()
        assert [t["title"] for t in await topics_of(env, pid)] == ["톡톡 고객"]


@async_test
async def test_a_reconnect_during_a_read_discards_that_cycles_result(tmp_path):
    """읽는 동안 연결이 끊겼다가 같은 프로필로 다시 연결돼 `connected_at`이 바뀌면 이번 읽기 결과(옛 기준)는 쓰지 않는다."""
    async with make_env(tmp_path / "h") as env:
        pid, ws = await connect(env)
        env.customers.add_session("mira", sid(1), cwd=ws, title="고객 A")
        env.customers.add_card("mira", sid(1), card_board("a"), uid="u1", ts=at(30))
        real = env.customers.list_root_sessions
        loop_state = {}

        def reconnecting(profile, sources):
            result = real(profile, sources)
            if not loop_state:
                loop_state["done"] = True
                store = env.runtime.store
                store.run("UPDATE projects SET customer_connected_at = '2026-01-01T01:00:00Z' WHERE id = ?", (pid,))  # 다시 연결한 것과 같다
            return result

        env.customers.list_root_sessions = reconnecting  # type: ignore[method-assign]
        stats = await env.runtime.customers.run_once()
        assert stats.topics == 0 and await topics_of(env, pid) == []
