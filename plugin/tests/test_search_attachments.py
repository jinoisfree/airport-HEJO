"""실시간 게이트웨이 도구 쌍부터 헤드 사진과 완료 이벤트, 재조회 및 만료까지."""
import asyncio
import base64
import hashlib
import json
from unittest.mock import AsyncMock

import pytest

from fake_hermes import FakeHermes
from harness import async_test, make_env, messages, new_topic, parse_sse, send, wait_for
from head.test_acceptance_delegation import HEAD, stage
from hejo_app import attachments, engine
from hejo_app.adapter import GatewayRunner
from hejo_app.head import browser_cdp, search_screen
from test_secure_input_processes import _Pool

URL = "https://example.com/search?q=synthetic"
ENDPOINT = "http://127.0.0.1:9"
JPEG = b"\xff\xd8\xffsynthetic-pixels\xff\xd9"
DIGEST = hashlib.sha256(URL.encode()).hexdigest()


def _runner(monkeypatch):
    pool = _Pool()
    fake = FakeHermes.with_team()
    fake.run_turn = GatewayRunner(pool).run_turn
    monkeypatch.setattr(browser_cdp, "cdp_url_for", lambda profile: ENDPOINT)
    return fake, pool


async def _answer(env, pool, topic, profile=HEAD, status="complete"):
    await send(env, topic, "검색", [profile])
    await wait_for(lambda: pool.session is not None)
    tool = dict(name="browser_exec", tool_id="call", args={"code": f"new_tab('{URL}')"})
    pool.event(5, "tool.start", tool)
    pool.event(6, "tool.complete", dict(tool, result=json.dumps(
        {"success": True, "exit_code": 0, "output": "private-result"}), is_error=False))
    pool.event(7, "message.complete", {"status": status, "text": "검색 결과입니다."})
    await env.idle()


@async_test
async def test_completed_search_attachment(hermes_home, monkeypatch, caplog):
    fake, pool = _runner(monkeypatch)
    capture = AsyncMock(return_value=JPEG)
    monkeypatch.setattr(search_screen, "capture_search", capture)
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await stage(env)
        async with env.stream() as stream:
            await _answer(env, pool, tid)
            await stream.read_until(lambda t: "event: message.completed" in t)
            await stream.close()
        capture.assert_awaited_once_with(ENDPOINT, DIGEST, None)
        _, reply = await messages(env, tid)
        [photo] = reply["attachments"]
        assert photo == {"id": photo["id"], "name": "검색 결과.jpg", "mime": "image/jpeg",
                         "size": len(JPEG), "kind": "image"}
        [event] = [e for e in parse_sse(stream.text)[0] if e.event == "message.completed"]
        assert event.data["message"] == reply
        for marker in (URL, DIGEST, "private-result", "synthetic-pixels", base64.b64encode(JPEG).decode()):
            assert marker not in stream.text + caplog.text + repr(reply)
        store = env.runtime.store
        aid = photo["id"]
        path = f"/topics/{tid}/attachments/{aid}"
        data = await env.ok(await env.get(path))
        assert base64.b64decode(data["data_base64"]) == JPEG
        assert attachments.attachment_path(store, aid).stat().st_mode & 0o777 == 0o600
        _, other = await new_topic(env, name="다른 주제")
        assert (await env.get(f"/topics/{other}/attachments/{aid}")).status_code == 404
        blocked = await env.post(f"/topics/{tid}/messages", {"text": "다시", "attachments": [aid]})
        assert blocked.status_code == 404 and blocked.json()["error"]["code"] == "attachment_not_found"
        assert len(await messages(env, tid)) == 2
        env.runtime.engine._finish(reply["delivery_id"], message_state="completed", delivery_state="done",
                                   error_code=None, error_message=None, text="중복", photo=JPEG)
        assert (await messages(env, tid))[-1] == reply
        assert len(list(attachments.attachments_dir(store).iterdir())) == 1
        env.clock.advance(7 * 86400 + 1)
        assert "attachments" not in (await messages(env, tid))[-1]
        assert (await env.get(path)).status_code == 404
        assert attachments.sweep(store) == 1
        assert not attachments.attachment_path(store, aid).exists()


@pytest.mark.parametrize("case", ["other", "interrupted", "timeout", "exception", "storage", "row",
                                 "rotation", "endpoint", "pending", "delegated", "closed"])
@async_test
async def test_omitted_or_failed_photo_does_not_break_delivery(hermes_home, monkeypatch, case):
    fake, pool = _runner(monkeypatch)
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await stage(env)
        store = env.runtime.store

        def fail(*args):
            raise OSError("no storage")

        async def capture(*args):
            if case == "timeout":
                await asyncio.sleep(2)
            if case == "exception":
                raise ValueError("no capture")
            if case == "rotation":
                head = env.runtime.head
                head.scope.assign("atlas", "")
                head.scope.assign(HEAD, "")
            if case == "endpoint":
                monkeypatch.setattr(browser_cdp, "cdp_url_for", lambda _: None)
            if case == "closed":
                delivery = store.scalar("SELECT id FROM deliveries WHERE state='running'")
                env.runtime.engine._finish(delivery, message_state="cancelled", delivery_state="failed",
                                           error_code="interrupted", error_message="중단", text=None)
            return JPEG

        shot = AsyncMock(side_effect=capture)
        monkeypatch.setattr(search_screen, "capture_search", shot)
        if case == "timeout":
            monkeypatch.setattr(engine, "SEARCH_PHOTO_TIMEOUT", .1)
        if case in ("storage", "row"):
            monkeypatch.setattr(attachments, "write_file" if case == "storage" else "insert_row", fail)
        if case == "pending":
            monkeypatch.setattr(env.runtime.engine, "secure_input_pending", lambda _: True)
        if case == "delegated":
            monkeypatch.setattr(env.runtime.head.mem, "delegations_linked", lambda _: [object()])
        await _answer(env, pool, tid, profile="atlas" if case == "other" else HEAD,
                      status="interrupted" if case == "interrupted" else "complete")
        reply = (await messages(env, tid))[-1]
        assert "attachments" not in reply
        assert reply["state"] == ("cancelled" if case in ("interrupted", "closed") else "completed")
        if reply["state"] == "completed":
            assert reply["text"] == "검색 결과입니다."
        assert shot.await_count == int(case not in ("other", "interrupted", "pending", "delegated"))
        assert store.scalar("SELECT count(*) FROM attachments") == 0
        assert not list(attachments.attachments_dir(store).glob("*"))
