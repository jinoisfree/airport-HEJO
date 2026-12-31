"""엔진·제품 어댑터·가짜 게이트웨이를 이어 보는 재시작과 끊김(계약 10절 **재시작과 전달**).

어떤 순서에서도 글 하나는 Hermes에서 한 번만 실행되고(`Session.messages`의 사용자 행이 하나), 끝나면 도는 전달과 줄 선 전달이 남지 않는다.
"""

from __future__ import annotations

import asyncio
import threading
from contextlib import asynccontextmanager

import pytest

from fake_gateway import Approve, Complete, Delta, Hold, Refusal
from fake_hermes import FakeHermes
from harness import TestClock, async_test, make_env, new_topic, send, wait_for
from hejo_app.adapter import GatewayRunner
from hejo_app.hermes_gateway import GatewayPool, HermesCompat
from hejo_app.runner import HermesUnavailable, SessionRef, TurnRequest
from stage6_util import agent_replies, ok_message, upload

PORT = ("open_session", "run_turn", "steer", "interrupt", "respond_approval", "apply_settings")


class Server:
    """켤 때마다 새 연결 계층·어댑터·엔진이고 폴더(DB)와 게이트웨이는 남는다."""

    def __init__(self, home, gateway) -> None:
        self.home, self.gateway, self.clock = home, gateway, TestClock()

    @asynccontextmanager
    async def run(self):
        pool = GatewayPool(attach=self.gateway.attach, compat=HermesCompat())
        pool.watch_backoff = (0.02,)
        fake, runner = FakeHermes.with_team(), GatewayRunner(pool)
        for name in PORT:
            setattr(fake, name, getattr(runner, name))
        try:
            async with make_env(self.home, fake=fake, clock=self.clock) as env:
                runner.auto_turn_listener = env.runtime.engine.accept_auto_turn
                env.runtime.engine.bind_loop()
                yield env
        finally:
            pool.close()

    def asked(self) -> list[str]:
        """Hermes가 실행한 사람 글의 전달 번호."""
        return [m["display_metadata"]["submission_id"] for s in self.gateway.sessions.values() for m in s.messages
                if m["role"] == "user" and (m.get("display_metadata") or {}).get("submission_id")]

    async def started(self, count: int = 1) -> None:
        await wait_for(lambda: len(self.asked()) == count, timeout=10)


@pytest.fixture
def server(hermes_home, fake_gateway):
    return Server(hermes_home, fake_gateway)


def left(env) -> list[str]:
    return [r["state"] for r in env.runtime.store.all("SELECT state FROM deliveries WHERE state IN ('queued', 'running') ORDER BY rowid")]


async def answers(env, tid) -> list[tuple[str, str]]:
    return [(m["text"], m["state"]) for m in await agent_replies(env, tid)]


@pytest.mark.parametrize("ended", ["later", "while_off"])
@async_test
async def test_running_and_waiting_messages_survive_two_restarts(server, ended):
    gate = threading.Event()
    server.gateway.script("mira", Delta("앞"), Hold(gate), Complete(text="첫 답"))
    server.gateway.script("mira", Complete(text="둘째 답"))
    async with server.run() as env:
        _, tid = await new_topic(env, ("mira",))
        first = (await send(env, tid, "하나", ["mira"]))["deliveries"][0]["id"]
        await server.started()
        second = (await send(env, tid, "둘", ["mira"]))["deliveries"][0]["id"]
    async with server.run() as env:
        assert left(env) == ["running", "queued"] and len(await answers(env, tid)) == 1
    if ended == "while_off":
        gate.set()
        await wait_for(lambda: not any(s.pumping for s in server.gateway.sessions.values()), timeout=10)
    async with server.run() as env:
        gate.set()
        await env.idle()
        assert await answers(env, tid) == [("첫 답", "completed"), ("둘째 답", "completed")]
        assert left(env) == [] and server.asked() == [first, second]
    assert [call["submission_id"] for call in server.gateway.calls_of("prompt.submit")] == [first, second]  # 다시 켜도 다시 보내지 않는다
    assert server.gateway.violations == []


@pytest.mark.parametrize("attached", [False, True], ids=["text", "file"])
@async_test
async def test_lost_receipt_is_found_and_not_sent_again(server, attached):
    server.gateway.trouble("prompt.submit", after=True)
    server.gateway.script("mira", Complete(text="답"))
    async with server.run() as env:
        _, tid = await new_topic(env, ("mira",))
        files = {"attachments": [(await upload(env, tid))["id"]]} if attached else {}
        mine = (await ok_message(env, tid, text="하나", to=["mira"], **files))["deliveries"][0]["id"]
        await env.idle()
        assert await answers(env, tid) == [("답", "completed")]
        assert left(env) == [] and server.asked() == [mine]


@async_test
async def test_stop_works_at_once_while_hermes_cannot_be_reached(server):
    gate = threading.Event()
    server.gateway.script("mira", Delta("앞"), Hold(gate), Complete(text="늦은 답"))
    server.gateway.script("mira", Complete(text="다음 답"))
    async with server.run() as env:
        _, tid = await new_topic(env, ("mira",))
        mine = (await send(env, tid, "하나", ["mira"]))["deliveries"][0]["id"]
        await server.started()
        server.gateway.attach_fail = True
        server.gateway.drop_all()
        await env.ok(await env.post(f"/topics/{tid}/interrupt", {"profiles": ["mira"]}))
        await env.idle()
        row = env.runtime.store.one("SELECT state, error_code, error_message FROM deliveries WHERE id = ?", (mine,))
        assert tuple(row) == ("failed", "interrupted", "Hermes에 연결되지 않아 화면에서만 멈췄습니다.")
        server.gateway.attach_fail = False
        gate.set()
        await send(env, tid, "둘", ["mira"])
        await env.idle()
        assert (await answers(env, tid))[-1] == ("다음 답", "completed") and left(env) == []
        assert len(server.asked()) == 2


@async_test
async def test_stopped_message_does_not_block_the_next_one_while_its_record_cannot_be_read(server):
    """연결은 살아 있어 중단에는 성공했는데 멈춘 글의 대화 기록이 계속 읽히지 않는다. 다음 글은 기다리지 않고 간다."""
    server.gateway.script("mira", Delta("앞"), Hold(threading.Event()))
    server.gateway.script("mira", Complete(text="다음 답"))
    async with server.run() as env:
        _, tid = await new_topic(env, ("mira",))
        await send(env, tid, "하나", ["mira"])
        await server.started()
        server.gateway.troubles["session.resume"] = [(Refusal(4001, "storage_unavailable"), False)] * 1000
        server.gateway.crash(connected=True)
        await wait_for(lambda: len(server.gateway.troubles["session.resume"]) < 1000)
        await env.ok(await env.post(f"/topics/{tid}/interrupt", {"profiles": ["mira"]}))
        await env.idle()
        await send(env, tid, "둘", ["mira"])
        await env.idle()
        assert server.gateway.troubles["session.resume"] and left(env) == []
        assert (await answers(env, tid))[-1] == ("다음 답", "completed") and len(server.asked()) == 2


@async_test
async def test_message_lost_in_a_hermes_crash_fails_and_can_be_sent_again(server):
    server.gateway.script("mira", Delta("앞"), Hold(threading.Event()))
    server.gateway.script("mira", Complete(text="다시 한 답"))
    async with server.run() as env:
        _, tid = await new_topic(env, ("mira",))
        mine = (await send(env, tid, "하나", ["mira"]))["deliveries"][0]["id"]
        await server.started()
        server.gateway.crash()
        await env.idle()
        row = env.runtime.store.one("SELECT state, error_code, error_message FROM deliveries WHERE id = ?", (mine,))
        assert (row["state"], row["error_code"]) == ("failed", "hermes_error") and "갑자기 꺼져" in row["error_message"]
        await env.ok(await env.post(f"/deliveries/{mine}/retry"), 201)
        await env.idle()
        assert (await answers(env, tid))[-1] == ("다시 한 답", "completed")
        assert left(env) == [] and len(server.asked()) == 2  # 처음 것과 사용자가 다시 시도한 것


async def card(env):
    """떠 있는 허락 카드 하나."""
    rows = env.runtime.store.all("SELECT id FROM pending WHERE state = 'pending'")
    return rows[0]["id"] if len(rows) == 1 else None


@pytest.mark.parametrize("arrived", [False, True])
@async_test
async def test_automatic_approval_cut_by_a_disconnect_keeps_the_answer(server, arrived):
    """이미 허용한 요청에 자동으로 답하는 순간 끊겼다. 답이 닿지 않았으면 카드로 묻고, 어느 쪽이든 그 차례의 답을 끝까지 받는다."""
    server.gateway.script("mira", Approve("make"), Complete(text="첫 답"))
    server.gateway.script("mira", Delta("앞"), Approve("make"), Complete(text="둘째 답"))
    async with server.run() as env:
        _, tid = await new_topic(env, ("mira",))
        await send(env, tid, "하나", ["mira"])
        await wait_for(lambda: env.runtime.store.one("SELECT 1 FROM pending WHERE state = 'pending'") is not None)
        await env.ok(await env.post(f"/pending/{await card(env)}/respond", {"choice": "allow_always_topic"}))
        await env.idle()
        server.gateway.trouble("approval.respond", after=arrived)
        await send(env, tid, "둘", ["mira"])
        if not arrived:
            await wait_for(lambda: env.runtime.store.one("SELECT 1 FROM pending WHERE state = 'pending'") is not None)
            await env.ok(await env.post(f"/pending/{await card(env)}/respond", {"choice": "allow_once"}))
        await env.idle()
        assert await answers(env, tid) == [("첫 답", "completed"), ("둘째 답", "completed")]
        assert left(env) == [] and await card(env) is None and len(server.asked()) == 2


@pytest.mark.parametrize("restarted", [False, True])
@async_test
async def test_turn_stopped_only_on_screen_does_not_block_the_next_message(server, restarted):
    """화면에서만 멈춘 차례가 Hermes에서 허락을 기다린다. 다음 글을 보내면 그 차례부터 취소한다."""
    server.gateway.script("mira", Delta("앞"), Approve("rm"), Complete(text="늦은 답"))
    server.gateway.script("mira", Complete(text="다음 답"))
    async with server.run() as env:
        _, tid = await new_topic(env, ("mira",))
        await send(env, tid, "하나", ["mira"])
        await wait_for(lambda: env.runtime.store.one("SELECT 1 FROM pending WHERE state = 'pending'") is not None)
        server.gateway.attach_fail = True
        server.gateway.drop_all()
        await env.ok(await env.post(f"/topics/{tid}/interrupt", {"profiles": ["mira"]}))
        await env.idle()
        server.gateway.attach_fail = False
        if not restarted:
            await send(env, tid, "둘", ["mira"])
            await env.idle()
            assert (await answers(env, tid))[-1] == ("다음 답", "completed") and left(env) == []
    if restarted:
        async with server.run() as env:
            await send(env, tid, "둘", ["mira"])
            await env.idle()
            assert (await answers(env, tid))[-1] == ("다음 답", "completed") and left(env) == []
    assert len(server.gateway.calls_of("prompt.cancel")) == 1


@async_test
async def test_steer_reaches_a_quiet_turn_heard_again_after_a_restart_and_is_not_sent_twice(server):
    gate = threading.Event()
    server.gateway.script("mira", Delta("앞"), Hold(gate), Complete(text="함께 한 답"))
    async with server.run() as env:
        _, tid = await new_topic(env, ("mira",))
        await send(env, tid, "하나", ["mira"])
        await server.started()
        await wait_for(lambda: env.runtime.store.scalar("SELECT text FROM messages WHERE author_kind='agent'") == "앞")
    async with server.run() as env:
        await ok_message(env, tid, text="이것도", to=["mira"], mode="steer")
        await wait_for(lambda: server.gateway.calls_of("session.redirect"), timeout=10)
        # 받았다는 응답을 엔진이 적은 뒤에 끈다. 그 전에 꺼지면 받았는지 모르는 글이라 합쳐지지 않고 따로 실패로 닫힌다.
        await wait_for(lambda: env.runtime.store.scalar(
            "SELECT 1 FROM meta WHERE key LIKE 'steer_receipt.%' AND value = 'accepted'", ()), timeout=10)
    async with server.run() as env:
        gate.set()
        await env.idle()
        assert await answers(env, tid) == [("앞", "completed"), ("함께 한 답", "completed")] and left(env) == []
        assert len(server.asked()) == len(server.gateway.calls_of("session.redirect")) == 1


@pytest.mark.parametrize("retry", [False, True])
@async_test
async def test_before_submit_exception_leaves_run_turn_unchanged(fake_gateway, gateway_pool, retry):
    runner = GatewayRunner(gateway_pool)
    ref = SessionRef("mira", "session")
    fake_gateway.add_session(ref.profile, ref.hermes_session_id)
    if retry:
        fake_gateway.trouble("prompt.submit")
    error = HermesUnavailable("철회")
    checks = []

    def guard():
        checks.append(True)
        if len(checks) > int(retry):
            raise error

    request = TurnRequest(ref, "dlv_1", "취소한 글", before_submit=guard)
    async with asyncio.timeout(10):
        with pytest.raises(HermesUnavailable) as caught:
            async for _ in runner.run_turn(request):
                pytest.fail("철회한 글의 턴이 시작됐습니다.")
    assert caught.value is error and len(checks) == 1 + int(retry)
    assert len(fake_gateway.calls_of("prompt.submit")) == int(retry)


@async_test
async def test_steer_joins_the_visible_auto_admission(server):
    gate = threading.Event()
    async with server.run() as env:
        _, tid = await new_topic(env, ("mira",))
        await send(env, tid, "첫째", ["mira"])
        await env.idle()
        sid = server.gateway.calls_of("prompt.submit")[0]["session_id"]
        server.gateway.auto_turn(sid, Delta("후속 답"), Hold(gate), Complete(text="끝"))
        await wait_for(lambda: env.runtime.store.scalar("SELECT 1 FROM deliveries WHERE follow_up_of IS NOT NULL AND reply_message_id IS NOT NULL"))
        await ok_message(env, tid, text="덧붙임", to=["mira"], mode="steer")
        try:
            await wait_for(lambda: server.gateway.calls_of("session.redirect"))
        finally:
            gate.set()
        await env.idle()
        assert len(server.asked()) == 1 and not left(env)


@async_test
async def test_steer_reconnecting_first_does_not_join_another_admission(server, monkeypatch):
    first_gate, auto_gate = threading.Event(), threading.Event()
    paused, release = asyncio.Event(), asyncio.Event()
    original = GatewayRunner._rejoin

    async def delayed(self, *args, **kwargs):
        paused.set()
        await release.wait()
        return await original(self, *args, **kwargs)

    monkeypatch.setattr(GatewayRunner, "_rejoin", delayed)
    server.gateway.script("mira", Delta("시작"), Hold(first_gate), Complete(text="첫 답"))
    async with server.run() as env:
        _, tid = await new_topic(env, ("mira",))
        first = (await send(env, tid, "첫째", ["mira"]))["deliveries"][0]["id"]
        store = env.runtime.store
        await wait_for(lambda: store.scalar("SELECT text FROM messages WHERE delivery_id=?", (first,)) == "시작")
        sid = server.gateway.calls_of("prompt.submit")[0]["session_id"]
        server.gateway.drop_all()
        await wait_for(paused.is_set)
        other = server.gateway.auto_turn(sid, Delta("후속"), Hold(auto_gate), Complete(text="후속 답"))
        first_gate.set()
        await wait_for(lambda: server.gateway.sessions[sid].admission == other)
        assert store.scalar("SELECT state FROM deliveries WHERE id=?", (first,)) == "running"
        sent = await ok_message(env, tid, text="둘째", to=["mira"], mode="steer")
        steered = sent["deliveries"][0]["id"]
        await wait_for(lambda: steered not in env.runtime.engine._steer_pending)
        auto_gate.set()
        release.set()
        await env.idle()
        assert not server.gateway.calls_of("session.redirect")
        assert server.asked() == [first, steered] and not left(env)


@pytest.mark.parametrize("error", [False, True], ids=["empty", "internal_error"])
@async_test
async def test_missing_steer_receipt_is_not_a_rejection(server, monkeypatch, error):
    """이미 넣은 글의 응답이 망가져도 일반 전달로 다시 보내지 않는다."""
    gate, original = threading.Event(), server.gateway._call
    server.gateway.script("mira", Delta("앞"), Hold(gate), Complete(text="첫 답"))

    async def missing(ws, profile, method, params):
        result = await original(ws, profile, method, params)
        if method == "session.redirect" and error:
            raise Refusal(-32603, "internal_error")
        return {} if method == "session.redirect" else result

    monkeypatch.setattr(server.gateway, "_call", missing)
    async with server.run() as env:
        _, tid = await new_topic(env, ("mira",))
        first = (await send(env, tid, "첫째", ["mira"]))["deliveries"][0]["id"]
        await server.started()
        sent = await ok_message(env, tid, text="둘째", to=["mira"], mode="steer")
        steered = sent["deliveries"][0]["id"]
        await wait_for(lambda: server.gateway.calls_of("session.redirect"))
        gate.set()
        await env.idle()
        assert server.asked() == [first] and len(server.gateway.calls_of("session.redirect")) == 1
        row = env.runtime.store.one("SELECT * FROM deliveries WHERE id=?", (steered,))
        assert (row["state"], row["steer_of"]) == ("failed", first)


@pytest.mark.parametrize("stop", [True, False], ids=["interrupt", "finish"])
@async_test
async def test_delayed_upload_never_steers_the_next_turn(server, monkeypatch, stop):
    first_gate, next_gate = threading.Event(), threading.Event()
    uploading, release = threading.Event(), threading.Event()
    original = GatewayRunner._upload
    finished, steer = threading.Event(), GatewayRunner.steer

    def tracked(*args, **kwargs):
        try:
            return steer(*args, **kwargs)
        finally:
            finished.set()

    async def delayed(*args, **kwargs):
        result = await original(*args, **kwargs)
        uploading.set()
        while not release.is_set():
            await asyncio.sleep(0.01)
        return result

    monkeypatch.setattr(GatewayRunner, "_upload", delayed)
    monkeypatch.setattr(GatewayRunner, "steer", tracked)
    server.gateway.script("mira", Delta("앞"), Hold(first_gate), Complete(text="첫 답"))
    server.gateway.script("mira", Delta("다음"), Hold(next_gate), Complete(text="다음 답"))
    server.gateway.script("mira", Complete(text="파일 답"))
    async with server.run() as env:
        _, tid = await new_topic(env, ("mira",))
        first = (await send(env, tid, "하나", ["mira"]))["deliveries"][0]["id"]
        await server.started()
        file = (await upload(env, tid))["id"]
        sent = await ok_message(env, tid, text="이 파일도", to=["mira"], mode="steer", attachments=[file])
        steered = sent["deliveries"][0]["id"]
        await wait_for(uploading.is_set)
        store = env.runtime.store
        if stop:
            await env.ok(await env.post(f"/topics/{tid}/interrupt", {"profiles": ["mira"]}))
        else:
            first_gate.set()
        await wait_for(lambda: store.scalar("SELECT state FROM deliveries WHERE id=?", (first,)) != "running")
        following = (await send(env, tid, "다음", ["mira"]))["deliveries"][0]["id"]
        await server.started(2)
        release.set()
        await wait_for(finished.is_set)
        next_gate.set()
        await env.idle()
        assert not server.gateway.calls_of("session.redirect")
        assert server.asked() == [first, following] + ([] if stop else [steered])
        assert store.scalar("SELECT state FROM deliveries WHERE id=?", (steered,)) == ("failed" if stop else "done")
        assert not left(env)


@async_test
async def test_steer_cut_while_its_file_was_uploading_is_sent_after_the_answer(server, monkeypatch):
    gate, uploading, original = threading.Event(), threading.Event(), server.gateway._call  # noqa: SLF001
    server.gateway.script("mira", Delta("앞"), Hold(gate), Complete(text="첫 답"))
    server.gateway.script("mira", Complete(text="파일을 본 답"))

    async def stuck(ws, profile, method, params):
        if method in ("file.attach", "image.attach_bytes"):
            uploading.set()
            await asyncio.Event().wait()
        return await original(ws, profile, method, params)

    async with server.run() as env:
        _, tid = await new_topic(env, ("mira",))
        await send(env, tid, "하나", ["mira"])
        await server.started()
        file = (await upload(env, tid))["id"]
        with monkeypatch.context() as patch:
            patch.setattr(server.gateway, "_call", stuck)
            await ok_message(env, tid, text="이 파일도", to=["mira"], mode="steer", attachments=[file])
            await wait_for(uploading.is_set, timeout=10)
            await env.runtime.engine.shutdown()
    async with server.run() as env:
        gate.set()
        await env.idle()
        assert await answers(env, tid) == [("첫 답", "completed"), ("파일을 본 답", "completed")]
        assert left(env) == [] and server.gateway.calls_of("session.redirect") == []


@async_test
async def test_restart_during_grouped_reply(server):
    first, second = threading.Event(), threading.Event()
    server.gateway.script("mira", Hold(first), Complete(text="첫 답"))
    server.gateway.script("mira", Hold(second), Complete(text="함께 답"))
    async with server.run() as env:
        _, tid = await new_topic(env, ("mira",))
        ids = []
        for text in ("시작", "둘", "셋"):
            ids.append((await send(env, tid, text, ["mira"]))["deliveries"][0]["id"])
            if len(ids) == 1:
                await server.started()
        first.set()
        await server.started(2)
        assert server.asked() == [ids[0], ids[2]]
    async with server.run() as env:
        second.set()
        await env.idle()
        assert left(env) == []
        assert await answers(env, tid) == [("첫 답", "completed"), ("함께 답", "completed")]
        assert env.runtime.store.scalar("SELECT count(*) FROM deliveries WHERE state='done'") == 3
    assert [c["submission_id"] for c in server.gateway.calls_of("prompt.submit")] == [ids[0], ids[2]]


@pytest.mark.parametrize("mode,confirmed,requeue", [
    ("chat_completions", False, True), ("codex_app_server", True, True),
    ("codex_app_server", False, False), (None, False, False),
])
@async_test
async def test_redirect_rejection_requires_proof_of_non_delivery(server, monkeypatch, mode, confirmed, requeue):
    gate, original = threading.Event(), server.gateway._call
    server.gateway.script("mira", Delta("진행"), Hold(gate), Complete(text="끝"))

    async def reject(ws, profile, method, params):
        if method == "session.info":
            return {"api_mode": mode, "lazy": False}
        if method == "session.redirect":
            return {"status": "rejected", **({"delivered": False} if confirmed else {})}
        return await original(ws, profile, method, params)

    monkeypatch.setattr(server.gateway, "_call", reject)
    async with server.run() as env:
        _, tid = await new_topic(env, ("mira",))
        first = (await send(env, tid, "작업", ["mira"]))["deliveries"][0]["id"]
        await server.started()
        sent = await ok_message(env, tid, text="추가", to=["mira"], mode="steer")
        second = sent["deliveries"][0]["id"]
        await wait_for(lambda: second not in env.runtime.engine._steer_pending)
        gate.set()
        await env.idle()
        assert server.asked() == ([first, second] if requeue else [first])
        assert env.runtime.store.scalar("SELECT state FROM deliveries WHERE id=?", (second,)) == ("done" if requeue else "failed")


@async_test
async def test_redirect_unknown_method_steers_once(server, monkeypatch):
    gate, original = threading.Event(), server.gateway._call
    server.gateway.script("mira", Delta("진행"), Hold(gate), Complete(text="끝"))
    calls = []

    async def old(ws, profile, method, params):
        if method in ("session.redirect", "session.steer"):
            calls.append((method, params["text"]))
        if method == "session.redirect":
            raise Refusal(-32601, "unknown_method")
        return await original(ws, profile, method, params)

    monkeypatch.setattr(server.gateway, "_call", old)
    async with server.run() as env:
        _, tid = await new_topic(env, ("mira",))
        await send(env, tid, "작업", ["mira"])
        await server.started()
        sent = await ok_message(env, tid, text="추가", to=["mira"], mode="steer")
        await wait_for(lambda: sent["deliveries"][0]["id"] not in env.runtime.engine._steer_pending)
        gate.set()
        await env.idle()
        assert calls == [("session.redirect", "추가"), ("session.steer", "추가")]
        assert len(server.asked()) == 1
        assert env.runtime.store.scalar("SELECT count(*) FROM deliveries WHERE state='done'") == 2


@pytest.mark.parametrize("delay", [0.15, 6, 0.4])
@async_test
async def test_redirect_rejected_across_auto_generation(server, monkeypatch, delay):
    gate, seen = threading.Event(), threading.Event()
    server.gateway.script("mira", Delta("옛 답"), Hold(gate), Complete(text="옛 답"))
    server.gateway.script("mira", Complete(text="새 답"))
    original = server.gateway._call

    if delay == 0.4:
        # 응답만 늦춘다. 서버는 두 요청을 순서대로 읽는다.
        from hejo_app.hermes_gateway import Connection
        request = Connection.request

        async def delayed_info(self, method, *args, **kwargs):
            answer = await request(self, method, *args, **kwargs)
            if method == "session.info":
                await asyncio.sleep(delay)
            return answer

        monkeypatch.setattr(Connection, "request", delayed_info)

    async def race(ws, profile, method, params):
        if method == "session.info":
            return {"lazy": False, "api_mode": "codex_app_server" if seen.is_set() else "chat_completions"}
        if method == "session.redirect":
            seen.set()
            gate.set()
            await asyncio.sleep(delay)
            return {"status": "rejected", "execution_generation": params["execution_generation"]}
        return await original(ws, profile, method, params)

    monkeypatch.setattr(server.gateway, "_call", race)
    async with server.run() as env:
        _, tid = await new_topic(env, ("mira",))
        first = (await send(env, tid, "하던 일", ["mira"]))["deliveries"][0]["id"]
        await server.started()
        sid = server.gateway.calls_of("prompt.submit")[0]["session_id"]
        server.gateway.auto_turn(sid, Complete(text="자동 보고"))
        sent = await ok_message(env, tid, text="긴급", to=["mira"], mode="steer")
        second = sent["deliveries"][0]["id"]
        await wait_for(lambda: seen.is_set() and second not in env.runtime.engine._steer_pending, timeout=12)
        await env.idle()
        assert server.asked() == [first, second]
        assert not left(env) and ("새 답", "completed") in await answers(env, tid)
