"""10단계 묶인 세션 이어 쓰기(계약 6절 고객 채널 3, 1.9절): 사장의 글·버튼은 기존 전송 흐름 그대로이고, 어댑터는 뿌리 id를 `profile`과 함께
`session.resume`에 준다(tip으로 덮어쓰지 않는다)."""

from __future__ import annotations

import sys
import threading
import types

import pytest

from fake_customers import card_board
from harness import async_test, attached, make_env
from hejo_app.adapter import GatewayAdapter
from hejo_app.runner import SessionRef, TurnRequest
from fake_hermes import Complete, Delta
from test_stage10_sync import connect, messages_of, sid, topics_of


async def _customer_topic(env, *, lead="mira"):
    pid, ws = await connect(env, lead=lead)
    env.customers.add_session("mira", sid(1), cwd=ws, title="고객 A")
    env.customers.add_card("mira", sid(1), card_board("승인 대기"), uid="u1")
    await env.runtime.customers.run_once()
    topic = (await topics_of(env, pid))[0]
    env.fake.bind_session(sid(1), "mira")  # 그 프로필의 state.db에 이미 있는 세션
    return pid, topic["id"]


@async_test
async def test_button_text_goes_to_the_bound_session_as_is_without_opening_a_new_hermes_session(tmp_path):
    async with make_env(tmp_path / "h") as env:
        pid, tid = await _customer_topic(env)
        env.fake.script("mira", Delta("승인해서 답장을 보냈어요."), Complete())
        sent = await env.ok(await env.post(f"/topics/{tid}/messages", {"text": "승인"}), 201)  # 카드의 next 버튼 글자 그대로
        assert sent["recipient_rule"] == "last_responder"  # 가져온 카드가 last_responder를 만든다
        assert [d["recipient_profile"] for d in sent["deliveries"]] == ["mira"]
        await env.idle()

        turns = env.fake.calls_of("run_turn")
        assert len(turns) == 1
        assert (turns[0]["profile"], turns[0]["session"], turns[0]["text"]) == ("mira", sid(1), "승인")  # 뿌리 id + 프로필, 글자는 그대로
        assert attached(turns[0]["context_block"]) is None  # 같은 직원의 가져온 카드를 맥락으로 되풀이해 붙이지 않는다
        assert env.fake.calls_of("open_session") == [] and env.fake.calls_of("set_cwd") == []
        assert env.runtime.store.scalar("SELECT hermes_session_id FROM topic_sessions WHERE topic_id = ?", (tid,)) == sid(1)  # 뿌리 id 그대로

        msgs = await messages_of(env, tid)
        assert [(m["author_kind"], m["text"], m["state"]) for m in msgs] == [
            ("agent", card_board("승인 대기")["markdown"], "completed"), ("user", "승인", "completed"),
            ("agent", "승인해서 답장을 보냈어요.", "completed")]
        assert msgs[0]["card"] is not None and msgs[2]["card"] is None


@async_test
async def test_free_text_reply_and_following_cards_keep_using_the_same_session(tmp_path):
    async with make_env(tmp_path / "h") as env:
        pid, tid = await _customer_topic(env)
        for text in ("의견: 더 정중하게", "종결"):
            await env.ok(await env.post(f"/topics/{tid}/messages", {"text": text}), 201)
            await env.idle()
        env.customers.add_card("mira", sid(1), card_board("보냄", next_buttons=()), uid="u2")
        await env.runtime.customers.run_once()
        await env.ok(await env.post(f"/topics/{tid}/messages", {"text": "확인"}), 201)
        await env.idle()
        turns = env.fake.calls_of("run_turn")
        assert [t["text"] for t in turns] == ["의견: 더 정중하게", "종결", "확인"]
        assert {(t["profile"], t["session"]) for t in turns} == {("mira", sid(1))}


@async_test
async def test_hejo_turn_replies_are_not_imported_back_from_the_hermes_history(tmp_path):
    async with make_env(tmp_path / "h") as env:
        pid, tid = await _customer_topic(env)
        await env.ok(await env.post(f"/topics/{tid}/messages", {"text": "승인"}), 201)
        await env.idle()
        # Hermes 기록에는 HEJO 턴의 사용자 글과 답이 남는다(customer_delivery_id 없음) → 가져오지 않는다
        env.customers.add_turn("mira", sid(1), "user", "승인")
        env.customers.add_turn("mira", sid(1), "assistant", "mira의 답: 승인")
        before = len(await messages_of(env, tid))
        await env.runtime.customers.run_once()
        assert len(await messages_of(env, tid)) == before


@async_test
async def test_a_session_resumed_under_the_wrong_profile_fails_the_delivery(tmp_path):
    """가짜 Hermes는 실제처럼 다른 프로필로는 세션을 못 찾는다(4007) → 전달이 hermes_error로 끝난다. profile 인자가 틀리면 잡힌다."""
    async with make_env(tmp_path / "h") as env:
        pid, tid = await _customer_topic(env)
        env.fake.bind_session(sid(1), "atlas")  # 세션이 사실 다른 프로필의 DB에 있다고 하자
        sent = await env.ok(await env.post(f"/topics/{tid}/messages", {"text": "승인"}), 201)
        await env.idle()
        delivery = (await env.ok(await env.get(f"/topics/{tid}/messages")))["items"][-1]
        assert delivery["state"] == "failed" and delivery["error"]["code"] == "hermes_error"


@async_test
async def test_mentioning_another_member_opens_that_members_own_session(tmp_path):
    async with make_env(tmp_path / "h") as env:
        pid, tid = await _customer_topic(env)
        await env.ok(await env.post(f"/topics/{tid}/messages", {"text": "@atlas 확인해줘", "to": ["atlas"]}), 201)
        await env.idle()
        opened = env.fake.calls_of("open_session")
        assert [o["profile"] for o in opened] == ["atlas"]  # 고객 세션이 아니라 atlas의 (주제, 직원) 세션만 새로 연다
        agents = (await env.ok(await env.get(f"/topics/{tid}")))["agents"]
        assert agents == ["mira", "atlas"]


# -- 어댑터: session.resume {session_id: <뿌리 id>, profile} ---------------------------------------------------------
class _Gateway:
    def __init__(self) -> None:
        self.requests: list[dict] = []

    def dispatch(self, req: dict, transport):
        self.requests.append(req)
        method, params, rid = req["method"], req["params"], req["id"]
        if method == "client.capabilities":
            return {"jsonrpc": "2.0", "id": rid, "result": {}}
        if method == "session.resume":
            if not params.get("profile"):
                return {"jsonrpc": "2.0", "id": rid, "error": {"code": 4007, "message": "session not found"}}
            # 실제 Hermes: 응답의 resumed·session_key는 압축 tip id, session_id는 새 런타임 세션 id(1.9절)
            return {"jsonrpc": "2.0", "id": rid, "result": {"session_id": "rt_new", "resumed": "tip_of_root", "session_key": "tip_of_root"}}
        if method == "prompt.submit":
            def push() -> None:
                sid_ = params["session_id"]
                for kind, payload in [("message.start", {}), ("message.complete", {"text": "ok", "status": "complete"})]:
                    transport.write({"jsonrpc": "2.0", "method": "event", "params": {"type": kind, "session_id": sid_, "payload": payload}})
            threading.Thread(target=push).start()
            return {"jsonrpc": "2.0", "id": rid, "result": {"status": "streaming"}}
        return {"jsonrpc": "2.0", "id": rid, "error": {"code": -32601, "message": "unknown"}}


@pytest.fixture
def gateway(monkeypatch):
    fake = _Gateway()
    server = types.ModuleType("tui_gateway.server")
    server.dispatch = fake.dispatch
    package = types.ModuleType("tui_gateway")
    package.server = server
    monkeypatch.setitem(sys.modules, "tui_gateway", package)
    monkeypatch.setitem(sys.modules, "tui_gateway.server", server)
    return fake


@async_test
async def test_adapter_resumes_a_customer_session_with_root_id_and_profile_and_never_swaps_in_the_tip(gateway):
    adapter = GatewayAdapter()
    ref = SessionRef(profile="black-cow", hermes_session_id=sid(1))
    events = [e async for e in adapter.run_turn(TurnRequest(ref, "dlv_1", "승인"))]
    assert events[-1]["type"] == "completed"
    resumes = [r for r in gateway.requests if r["method"] == "session.resume"]
    assert [r["params"] for r in resumes] == [{"session_id": sid(1), "profile": "black-cow"}]  # 뿌리 id 그대로 + 프로필
    assert not [r for r in gateway.requests if r["method"] in ("session.create", "session.history")]
    submit = [r for r in gateway.requests if r["method"] == "prompt.submit"][0]
    assert submit["params"]["session_id"] == "rt_new"  # 런타임 id로만 제출(tip id를 저장 id처럼 쓰지 않는다)
