"""AC5: 받는 직원 결정, 저장 관계(사용자 메시지 한 줄·수신자마다 전달 한 줄·직원 답은 자기 전달을 가리키는 한 줄),
(주제, 직원)당 Hermes 세션 하나, 엇갈린 스트림에서도 맞는 작성 직원·전달, 다른 직원 발화의 맥락 붙이기.

보호하는 계약: 9.1절 받는 직원 결정, 9.3절 맥락 붙이기(`CONTEXT_ATTACH_MAX_CHARS`), 10절 저장 관계, 1.5절 세션 고정(영구 고정은
`idempotency_key`가 아니라 저장한 `hermes_session_id`), 11.4절 한 전달 안의 순서, 12절 `no_recipient`·`not_a_member`."""

from __future__ import annotations

import pathlib
import re

from fake_hermes import Complete, Delta, FakeHermes, Gate, Raise, Wait
from harness import TestClock, async_test, attached, make_env, messages, new_topic, parse_sse, send, settle, wait_for
from hejo_app.document_guide import GUIDE_TEXT as COMMON
from hejo_app import constants
from hejo_app.context_attach import USER_LABEL
from hejo_app.runner import HermesError, HermesUnavailable
from hejo_app.runtime import build_runtime
from hejo_app.views import Views


def conversation(block: str) -> str | None:
    """9.3절 한도와 순서를 비교하기 전에 9.4절의 두 안내를 확인해 분리한다."""
    body = attached(block)
    if body == COMMON:
        return None
    assert body and body.startswith(COMMON + "\n\n")
    return body.removeprefix(COMMON + "\n\n")


# -- 필수 시험 1: 두 직원 멘션 ------------------------------------------------------------------------------------------
@async_test
async def test_two_mentions_make_one_user_message_two_deliveries_and_two_distinct_sessions(hermes_home):
    async with make_env(hermes_home) as env:
        _, tid = await new_topic(env)
        sent = await send(env, tid, "@mira @atlas 비교해줘", ["mira", "atlas", "mira"])  # 중복은 제거, 멘션 순서 유지
        assert sent["recipient_rule"] == "mention"
        assert sent["message"]["recipients"] == ["mira", "atlas"]
        assert [d["recipient_profile"] for d in sent["deliveries"]] == ["mira", "atlas"]
        assert {d["state"] for d in sent["deliveries"]} == {"queued"} and all(d["reply_message_id"] is None for d in sent["deliveries"])
        await env.idle()

        store = env.runtime.store
        users = store.all("SELECT * FROM messages WHERE topic_id = ? AND author_kind = 'user'", (tid,))
        assert len(users) == 1 and users[0]["delivery_id"] is None  # 사용자 메시지는 수신자 수와 관계없이 한 줄
        deliveries = store.all("SELECT * FROM deliveries WHERE message_id = ?", (users[0]["id"],))
        assert len(deliveries) == 2
        sessions = store.all("SELECT * FROM topic_sessions WHERE topic_id = ?", (tid,))
        assert len(sessions) == 2
        assert len({s["hermes_session_id"] for s in sessions}) == 2 and None not in {s["hermes_session_id"] for s in sessions}
        # 전달 → topic_sessions로만 Hermes 세션과 연결된다
        by_profile = {s["profile"]: s for s in sessions}
        for d in deliveries:
            assert d["topic_session"] == by_profile[d["recipient_profile"]]["id"]
            assert d["state"] == "done"
        replies = store.all("SELECT * FROM messages WHERE topic_id = ? AND author_kind = 'agent'", (tid,))
        assert {(r["author_profile"], r["delivery_id"]) for r in replies} == {(d["recipient_profile"], d["id"]) for d in deliveries}
        for d in deliveries:
            assert store.scalar("SELECT author_profile FROM messages WHERE id = ?", (d["reply_message_id"],)) == d["recipient_profile"]


# -- 필수 시험 2: 엇갈린 스트림 -----------------------------------------------------------------------------------------
@async_test
async def test_interleaved_streams_keep_each_reply_with_its_author_and_delivery(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env)
        a1, a2, b1 = Gate(), Gate(), Gate()
        fake.script("mira", Delta("미라1 "), Wait(a1), Delta("미라2 "), Wait(a2), Delta("미라3"), Complete())
        fake.script("atlas", Delta("아틀라스1 "), Wait(b1), Delta("아틀라스2"), Complete())
        async with env.stream() as stream:
            sent = await send(env, tid, "둘 다 말해줘", ["mira", "atlas"])
            dlv = {d["recipient_profile"]: d["id"] for d in sent["deliveries"]}
            await wait_for(lambda: len(env.runtime.store.all("SELECT 1 FROM messages WHERE text <> '' AND author_kind='agent'")) == 2)
            b1.open()  # atlas가 먼저 끝난다
            await wait_for(lambda: env.runtime.store.scalar("SELECT state FROM deliveries WHERE id = ?", (dlv["atlas"],)) == "done")
            a1.open()
            await settle(env)
            a2.open()
            await env.idle()
            await settle(env)
            await stream.read_until(lambda t: '"takeoff":true' in t)
            events = parse_sse(stream.text)[0]

        by_msg = {m["delivery_id"]: m for m in await messages(env, tid) if m["author_kind"] == "agent"}
        assert by_msg[dlv["mira"]]["author_profile"] == "mira" and by_msg[dlv["mira"]]["text"] == "미라1 미라2 미라3"
        assert by_msg[dlv["atlas"]]["author_profile"] == "atlas" and by_msg[dlv["atlas"]]["text"] == "아틀라스1 아틀라스2"
        # 스트림 이벤트도 전달 id·작성 직원을 달고 있어 엇갈려도 섞이지 않는다
        deltas = [e.data for e in events if e.event == "message.delta"]
        assert {(d["delivery_id"], d["author_profile"]) for d in deltas} == {(dlv["mira"], "mira"), (dlv["atlas"], "atlas")}
        for d in deltas:
            owner = by_msg[d["delivery_id"]]
            assert d["message_id"] == owner["id"] and d["text"] in owner["text"]
        order = [e.data["delivery"]["recipient_profile"] for e in events
                 if e.event == "message.completed" and e.data["message"]["state"] != "streaming"]
        assert order == ["atlas", "mira"]  # 실제 도착 순서는 엇갈렸다
        # 다시 조회해도 같다
        again = {m["delivery_id"]: m for m in await messages(env, tid) if m["author_kind"] == "agent"}
        assert again == by_msg


@async_test
async def test_results_are_identical_after_opening_the_store_again(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env)
        gate = Gate()
        fake.script("mira", Wait(gate), Delta("늦은 답"), Complete())
        fake.script("atlas", Delta("빠른 답"), Complete())
        await send(env, tid, "둘 다", ["mira", "atlas"])
        await wait_for(lambda: env.runtime.store.scalar("SELECT COUNT(*) FROM deliveries WHERE state='done'") == 1)
        gate.open()
        await env.idle()
        live = await messages(env, tid)
        live_deliveries = [dict(r) for r in env.runtime.store.all("SELECT id, recipient_profile, topic_session, reply_message_id, state FROM deliveries ORDER BY seq")]
    reopened = build_runtime(hermes_home, fake, fake, clock=TestClock())
    views = Views(reopened.store)
    assert [views.message(r) for r in reopened.store.all("SELECT * FROM messages WHERE topic_id = ? ORDER BY seq", (tid,))] == live
    assert [dict(r) for r in reopened.store.all("SELECT id, recipient_profile, topic_session, reply_message_id, state FROM deliveries ORDER BY seq")] == live_deliveries


# -- 필수 시험 3·4: 마지막으로 답을 끝낸 직원, 같은 세션 -----------------------------------------------------------------
@async_test
async def test_message_without_mention_goes_to_the_agent_who_finished_last(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env, lead="mira")
        gate = Gate()
        fake.script("mira", Wait(gate), Delta("느린 미라"), Complete())  # 먼저 시작하지만 나중에 끝낸다
        fake.script("atlas", Delta("빠른 아틀라스"), Complete())
        await send(env, tid, "둘 다", ["mira", "atlas"])
        await wait_for(lambda: env.runtime.store.scalar("SELECT COUNT(*) FROM deliveries WHERE state='done'") == 1)
        gate.open()
        await env.idle()
        topic = await env.ok(await env.get(f"/topics/{tid}"))
        assert topic["default_recipient"] == {"profile": "mira", "reason": "last_responder"}  # 담당(mira)이 아니라도 나중에 끝낸 쪽
        second = await send(env, tid, "이어서 해줘")  # 멘션 없음
        assert second["recipient_rule"] == "last_responder" and second["message"]["recipients"] == ["mira"]
        await env.idle()

        # 이번엔 atlas가 나중에 끝나게
        gate2 = Gate()
        fake.script("mira", Delta("빠른 미라"), Complete())
        fake.script("atlas", Wait(gate2), Delta("느린 아틀라스"), Complete())
        await send(env, tid, "다시 둘 다", ["mira", "atlas"])
        await wait_for(lambda: env.runtime.store.scalar("SELECT COUNT(*) FROM deliveries WHERE state='done'") == 4)
        gate2.open()
        await env.idle()
        third = await send(env, tid, "이어서")
        assert third["message"]["recipients"] == ["atlas"] and third["recipient_rule"] == "last_responder"
        await env.idle()


@async_test
async def test_calling_the_same_agent_again_uses_the_same_session_and_stored_id_not_idempotency_key(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env)
        await send(env, tid, "첫 번째", ["mira"])
        await env.idle()
        await send(env, tid, "두 번째", ["mira"])
        await env.idle()
        runs = [c for c in fake.calls_of("run_turn") if c["profile"] == "mira"]
        assert len(runs) == 2 and runs[0]["session"] == runs[1]["session"]
        assert len(fake.calls_of("open_session")) == 1  # 두 번째 호출은 새로 열지 않는다
        open_call = fake.calls_of("open_session")[0]
        tsess = env.runtime.store.scalar("SELECT id FROM topic_sessions WHERE topic_id = ? AND profile = 'mira'", (tid,))
        assert open_call["idempotency_key"] == tsess  # 생성 요청 중복 방지용으로만 쓴다
        stored = env.runtime.store.scalar("SELECT hermes_session_id FROM topic_sessions WHERE id = ?", (tsess,))
        assert stored == open_call["stored"] == runs[0]["session"]
        assert env.runtime.store.scalar("SELECT COUNT(*) FROM topic_sessions WHERE topic_id = ?", (tid,)) == 1

    # 플러그인과 Hermes가 다시 시작돼 `idempotency_key` 창(300초)이 사라진 상태: 저장한 id로 그대로 이어 간다
    fresh = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fresh) as env2:
        await send(env2, tid, "세 번째", ["mira"])
        await env2.idle()
        assert fresh.calls_of("open_session") == []
        assert fresh.calls_of("run_turn")[0]["session"] == stored


# -- 받는 직원 결정의 나머지 규칙 ---------------------------------------------------------------------------------------
@async_test
async def test_recipient_rules_lead_fallback_priority_and_errors_store_nothing(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        pid, tid = await new_topic(env, ("mira", "atlas"), lead="atlas")
        store = env.runtime.store

        def counts() -> tuple[int, int, int]:
            return tuple(store.scalar(f"SELECT COUNT(*) FROM {t}") for t in ("messages", "deliveries", "topic_sessions"))

        # 3) 담당
        first = await send(env, tid, "아무에게나")
        assert first["recipient_rule"] == "lead" and first["message"]["recipients"] == ["atlas"]
        await env.idle()
        # 2) 마지막으로 답을 끝낸 직원이 있으면 담당보다 앞선다
        fake.script("mira", Delta("제가요"), Complete())
        await send(env, tid, "미라에게", ["mira"])
        await env.idle()
        assert (await send(env, tid, "이어서"))["message"]["recipients"] == ["mira"]
        await env.idle()
        # 1) 멤버가 아닌 직원을 멘션하면 아무것도 저장·전달하지 않는다
        before = counts()
        bad = await env.post(f"/topics/{tid}/messages", {"text": "@ghost @mira", "to": ["mira", "ghost"]})
        assert bad.status_code == 422 and bad.json()["error"]["code"] == "not_a_member"
        assert bad.json()["error"]["details"]["profiles"] == ["ghost"]
        assert counts() == before and len(fake.calls_of("run_turn")) == 3
        # 본문의 @이름은 파싱하지 않는다(`to`가 유일한 출처)
        plain = await send(env, tid, "@atlas 에게 말하지만 to는 없음")
        assert plain["message"]["text"].startswith("@atlas") and plain["message"]["recipients"] == ["mira"]
        await env.idle()
        # 마지막 직원이 멤버에서 빠지면 담당으로 넘어가고, 담당도 없으면 no_recipient
        await env.ok(await env.delete(f"/projects/{pid}/members/mira"))
        assert (await send(env, tid, "미라 없음"))["message"]["recipients"] == ["atlas"]
        await env.idle()
        await env.ok(await env.delete(f"/projects/{pid}/lead"))
        await env.ok(await env.delete(f"/projects/{pid}/members/atlas"))
        before = counts()
        none = await env.post(f"/topics/{tid}/messages", {"text": "아무도 없다"})
        assert none.status_code == 422 and none.json()["error"]["code"] == "no_recipient"
        assert counts() == before


@async_test
async def test_failed_and_cancelled_replies_do_not_make_a_last_responder(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env, ("mira", "atlas"), lead="atlas")
        fake.script("mira", Delta("부분"), Complete(status="error", error="모델 오류"))
        await send(env, tid, "미라", ["mira"])
        await env.idle()
        assert (await env.ok(await env.get(f"/topics/{tid}")))["default_recipient"] == {"profile": "atlas", "reason": "lead"}
        fake.script("mira", Delta("부분"), Wait(Gate()), Complete())
        await send(env, tid, "미라 다시", ["mira"])
        await wait_for(lambda: len(fake.calls_of("run_turn")) == 2)
        await env.ok(await env.post(f"/topics/{tid}/interrupt", {}))
        await env.idle()
        assert (await send(env, tid, "이어서"))["message"]["recipients"] == ["atlas"]
        await env.idle()


@async_test
async def test_archived_topic_rejects_messages_without_saving(hermes_home):
    async with make_env(hermes_home) as env:
        _, tid = await new_topic(env, lead="mira")
        await env.ok(await env.post(f"/topics/{tid}/archive"))
        resp = await env.post(f"/topics/{tid}/messages", {"text": "안녕"})
        assert resp.status_code == 409 and resp.json()["error"]["code"] == "topic_archived"
        assert env.runtime.store.scalar("SELECT COUNT(*) FROM messages") == 0


@async_test
async def test_send_validation(hermes_home):
    async with make_env(hermes_home) as env:
        _, tid = await new_topic(env, lead="mira")
        for body in ({}, {"text": ""}, {"text": "  "}, {"text": 3}, {"text": "x" * (constants.SEND_TEXT_MAX_CHARS + 1)},
                     {"text": "x", "to": "mira"}, {"text": "x", "to": [3]}, {"text": "x", "extra": 1}, [1, 2]):
            resp = await env.post(f"/topics/{tid}/messages", body)
            assert (resp.status_code, resp.json()["error"]["code"]) == (400, "invalid_request"), body
        ok = await send(env, tid, "x" * constants.SEND_TEXT_MAX_CHARS)  # 경계값은 허용
        assert len(ok["message"]["text"]) == constants.SEND_TEXT_MAX_CHARS
        await env.idle()


# -- 맥락 붙이기 -------------------------------------------------------------------------------------------------------
@async_test
async def test_other_agents_utterances_are_attached_as_context_for_the_next_delivery(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env, ("mira", "atlas", "nova"))
        gate = Gate()
        fake.script("mira", Delta("미라의 시안"), Complete())
        fake.script("atlas", Wait(gate), Delta("아틀라스의 구현"), Complete())
        await send(env, tid, "둘이 해줘", ["mira", "atlas"])
        # 아틀라스의 답이 먼저 끝나면 미라의 첫 전달에 맥락으로 붙는 것이 맞다. 여기서는 미라가 먼저 시작한 경우를 본다.
        await wait_for(lambda: any(c["profile"] == "mira" for c in fake.calls_of("run_turn")))
        gate.open()
        await env.idle()
        await send(env, tid, "아틀라스에게만 따로 말함", ["atlas"])
        await env.idle()
        await send(env, tid, "이제 미라가 정리해줘", ["mira"])
        await env.idle()
        runs = [c for c in fake.calls_of("run_turn") if c["profile"] == "mira"]
        first_mira, second_mira = runs
        assert conversation(first_mira["context_block"]) is None  # 이번 전달의 사용자 메시지는 맥락이 아니다
        block = conversation(second_mira["context_block"]).split("\n")
        # 오래된 것부터, 한 줄에 한 발화 `작성자: 본문`. 미라 자신의 답과 미라가 받았던 사용자 메시지는 이미 세션 안에 있으므로 뺀다.
        assert block == ["atlas: 아틀라스의 구현", f"{USER_LABEL}: 아틀라스에게만 따로 말함", "atlas: atlas의 답: 아틀라스에게만 따로 말함"]
        assert second_mira["text"] == "이제 미라가 정리해줘"  # 사용자 본문은 블록과 따로, 그대로
        # 세 번째 직원은 처음 불리면 지금까지의 다른 발화를 모두 받는다
        await send(env, tid, "노바도 와줘", ["nova"])
        await env.idle()
        nova = [c for c in fake.calls_of("run_turn") if c["profile"] == "nova"][0]
        assert conversation(nova["context_block"]).count("\n") + 1 >= 5 and "mira: 미라의 시안" in conversation(nova["context_block"])


@async_test
async def test_context_attach_limit_drops_oldest_whole_utterances_and_cuts_a_single_oversized_one(hermes_home):
    fake = FakeHermes.with_team()
    limit = constants.CONTEXT_ATTACH_MAX_CHARS
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env, ("mira", "atlas"))
        for i in range(3):  # atlas가 긴 답을 세 번 한다 → 오래된 것부터 통째로 버려진다
            fake.script("atlas", Delta(f"[답{i}]" + "가" * (limit // 2 - 20)), Complete())
            await send(env, tid, f"{i}번째 질문", ["atlas"])
            await env.idle()
        await send(env, tid, "정리해줘", ["mira"])
        await env.idle()
        block = conversation(fake.calls_of("run_turn")[-1]["context_block"])
        assert len(block) <= limit
        assert "[답2]" in block and "[답0]" not in block  # 가장 최근 것은 남고 오래된 것은 통째로 빠진다
        assert all(line.startswith(("atlas: ", f"{USER_LABEL}: ")) for line in block.split("\n"))  # 잘린 발화 조각이 없다

        fake.script("atlas", Delta("나" * (limit * 2)), Complete())  # 혼자 한도를 넘는 발화
        await send(env, tid, "아주 긴 답을 해줘", ["atlas"])
        await env.idle()
        long_text = "정리해줘 " + "다" * 50
        await send(env, tid, long_text, ["mira"])
        await env.idle()
        last = fake.calls_of("run_turn")[-1]
        assert len(conversation(last["context_block"])) == limit and conversation(last["context_block"]).startswith("atlas: 나나")  # 앞에서부터 한도만큼
        assert last["text"] == long_text  # 사용자 본문은 잘리지 않는다


def test_context_attach_limit_is_defined_once_in_the_contract_constants():
    """최대 글자 수는 계약 상수 하나(constants.py)에서만 정의하고 다른 곳은 그 이름을 가져다 쓴다."""
    root = pathlib.Path(__file__).resolve().parents[1] / "hejo_app"
    definitions = [p.name for p in root.glob("*.py") if re.search(r"^CONTEXT_ATTACH_MAX_CHARS\s*=", p.read_text(encoding="utf-8"), re.M)]
    assert definitions == ["constants.py"]
    assert constants.CONTEXT_ATTACH_MAX_CHARS == 4000
    users = [p.name for p in root.glob("*.py") if "CONTEXT_ATTACH_MAX_CHARS" in p.read_text(encoding="utf-8") and p.name != "constants.py"]
    assert users == ["context_attach.py"]
    assert not re.search(r"\b4000\b", (root / "context_attach.py").read_text(encoding="utf-8"))


@async_test
async def test_last_seen_seq_follows_the_reply_and_never_skips_an_unseen_concurrent_reply(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env)
        store = env.runtime.store

        def last_seen(profile: str) -> int:
            return store.scalar("SELECT last_seen_seq FROM topic_sessions WHERE topic_id = ? AND profile = ?", (tid,  profile))

        await send(env, tid, "혼자", ["mira"])
        await env.idle()
        reply_seq = store.scalar("SELECT seq FROM messages WHERE author_profile = 'mira'")
        assert last_seen("mira") == reply_seq  # 단순한 경우: 그 직원 답의 seq(계약 9.3절)

        # 동시에 도는 두 답: 먼저 끝난 쪽의 답은 나중에 끝난 쪽이 보지 못했다 → 다음 전달에서 맥락으로 붙어야 한다
        gate_mira, gate_atlas = Gate(), Gate()
        fake.script("mira", Wait(gate_mira), Delta("미라"), Complete())
        fake.script("atlas", Wait(gate_atlas), Delta("아틀라스"), Complete())
        await send(env, tid, "동시에", ["mira", "atlas"])
        await wait_for(lambda: len(fake.calls_of("run_turn")) == 3)  # 두 전달 모두 맥락을 정하고 턴에 들어갔다
        gate_mira.open()
        await wait_for(lambda: store.scalar("SELECT COUNT(*) FROM deliveries WHERE state='done'") == 2)
        mira_reply = store.scalar("SELECT seq FROM messages WHERE author_profile='mira' ORDER BY seq DESC")
        gate_atlas.open()
        await env.idle()
        assert last_seen("atlas") < mira_reply  # atlas는 미라의 이번 답을 보지 못했다
        assert last_seen("mira") >= mira_reply
        await send(env, tid, "아틀라스 계속", ["atlas"])
        await env.idle()
        assert "mira: 미라" in conversation(fake.calls_of("run_turn")[-1]["context_block"])
        # 그 뒤에는 같은 발화를 다시 붙이지 않는다
        await send(env, tid, "한 번 더", ["atlas"])
        await env.idle()
        assert "mira: 미라" not in (conversation(fake.calls_of("run_turn")[-1]["context_block"]) or "")


# -- 실패 경로 ----------------------------------------------------------------------------------------------------------
@async_test
async def test_hermes_failures_end_the_delivery_with_a_failed_reply_and_delayed_topic(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        pid, tid = await new_topic(env, ("mira", "atlas"))
        fake.open_error = HermesUnavailable("연결 거부")
        sent = await send(env, tid, "안 닿는다", ["mira"])
        await env.idle()
        reply = next(m for m in await messages(env, tid) if m["author_kind"] == "agent")
        assert reply["state"] == "failed" and reply["error"]["code"] == "hermes_unavailable"
        assert env.runtime.store.scalar("SELECT state FROM deliveries WHERE id = ?", (sent["deliveries"][0]["id"],)) == "failed"
        assert (await env.ok(await env.get(f"/topics/{tid}")))["status"] == "DELAYED"
        assert [m for m in (await env.ok(await env.get(f"/projects/{pid}")))["members"] if m["profile"] == "mira"][0]["status"] == "DELAYED"
        assert (await env.ok(await env.get(f"/topics/{tid}")))["default_recipient"] is None  # 실패한 답은 마지막 직원이 아니다
        fake.open_error = None
        fake.script("mira", Raise(HermesError("스트림 오류")))
        await send(env, tid, "다시", ["mira"])
        await env.idle()
        replies = [m for m in await messages(env, tid) if m["author_kind"] == "agent"]
        assert [r["error"]["code"] for r in replies] == ["hermes_unavailable", "hermes_error"]
        await send(env, tid, "이번엔 된다", ["mira"])
        await env.idle()
        assert (await env.ok(await env.get(f"/topics/{tid}")))["status"] == "DEPARTED"  # 가장 최근 사용자 메시지가 성공


@async_test
async def test_turn_hermes_stopped_by_itself_is_failed_and_can_be_tried_again(hermes_home):
    """사용자가 누르지 않았는데 Hermes가 멈춘 답은 실패다(사용자가 중단한 답은 `test_stage6_send`)."""
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env, ("mira",))
        fake.script("mira", Delta("하다가"), Complete(status="interrupted"))
        sent = await send(env, tid, "해줘", ["mira"])
        await env.idle()
        reply = next(m for m in await messages(env, tid) if m["author_kind"] == "agent")
        assert reply["state"] == "failed" and reply["text"] == "하다가"
        assert (reply["error"]["code"], reply["error"]["message"]) == ("hermes_error", "Hermes가 작업을 멈췄습니다")
        delivery = env.runtime.store.one("SELECT * FROM deliveries WHERE id = ?", (sent["deliveries"][0]["id"],))
        assert (delivery["state"], delivery["error_code"]) == ("failed", "hermes_error")
        assert (await env.ok(await env.get(f"/topics/{tid}")))["status"] == "DELAYED"
        await env.ok(await env.post(f"/deliveries/{delivery['id']}/retry"), 201)
        await env.idle()
        assert (await env.ok(await env.get(f"/topics/{tid}")))["status"] == "DEPARTED"
