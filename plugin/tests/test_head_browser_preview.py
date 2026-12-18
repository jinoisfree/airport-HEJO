"""헤드 미리보기의 전달 격리·수명·동시성. 실제 브라우저는 호출하지 않는다."""

import asyncio
import base64
import re
import sys
from types import SimpleNamespace
from unittest.mock import AsyncMock, Mock

import pytest

from hejo_app.head.browser_preview import BrowserPreview
from harness import async_test, make_env, new_topic, send, wait_for
from fake_hermes import Complete, Gate, Wait

JPEG = b"\xff\xd8\xfftest\xff\xd9"
EMPTY = {"frame": None}


@async_test
async def test_head_turn_preview_route(hermes_home, capture):
    async with make_env(hermes_home) as env:
        env.fake.toolset_configured["hejo_head"] = True
        await env.ok(await env.put("/head", {"profile": "default", "revision": 0}))
        _, topic = await new_topic(env, members=("default", "atlas"), lead="atlas")
        gate = Gate()
        env.fake.script("default", Wait(gate), Complete(text="완료"))
        sent = await send(env, topic, "웹 확인", ["default"])
        delivery = sent["deliveries"][0]["id"]
        path = f"/topics/{topic}/deliveries/{delivery}/browser-preview"
        try:
            await wait_for(lambda: bool(env.fake.calls_of("run_turn")))
            block = env.fake.calls_of("run_turn")[-1]["context_block"]
            response = await env.get(path)
            assert response.headers["cache-control"] == "no-store"
            assert response.json() == {"frame": base64.b64encode(JPEG).decode()}
            assert capture.await_args.args[0] in block
            assert (await env.get(path.replace(topic, "topic_other"))).json() == EMPTY
        finally:
            gate.open()
        await env.idle()
        assert (await env.get(path)).json() == EMPTY
        capture.assert_awaited_once()


@pytest.fixture
def capture(monkeypatch):
    fake = AsyncMock(return_value=JPEG)
    monkeypatch.setitem(sys.modules, "hejo_app.head.browser_capture", SimpleNamespace(capture=fake))
    return fake


@pytest.fixture
def head():
    head = Mock()
    head.scope.head.return_value = "chief"
    head.mem.preview_running.side_effect = lambda t, d, p: (t, d, p) == ("topic", "delivery", "chief")
    return head


def test_delivery_spaces_and_no_frame_cache(head, capture):
    preview = BrowserPreview()
    space = preview.register("delivery")
    assert re.fullmatch(r"HEJO-[0-9a-f]{32}", space)
    assert preview.register("delivery") == space
    assert preview.register("other") != space
    capture.side_effect = [JPEG, None]
    assert asyncio.run(preview.read(head, "topic", "delivery")) == {"frame": base64.b64encode(JPEG).decode()}
    capture.assert_awaited_once_with(space)
    assert asyncio.run(preview.read(head, "topic", "delivery")) == EMPTY
    assert capture.await_count == 2


def test_unregistered_wrong_topic_or_non_head_never_capture(head, capture):
    preview = BrowserPreview()
    assert asyncio.run(preview.read(head, "topic", "delivery")) == EMPTY
    preview.register("delivery")
    assert asyncio.run(preview.read(head, "other", "delivery")) == EMPTY
    for profile in ("staff", ""):
        head.scope.head.return_value = profile
        assert asyncio.run(preview.read(head, "topic", "delivery")) == EMPTY
    capture.assert_not_awaited()


@pytest.mark.parametrize("change", ["head", "completed", "evicted"])
def test_discard_if_scope_changes_during_capture(head, capture, monkeypatch, change):
    monkeypatch.setattr("hejo_app.head.browser_preview._MAX_SPACES", 1)
    preview = BrowserPreview()
    space = preview.register("delivery")

    async def change_while_capturing(_):
        if change == "head":
            head.scope.head.return_value = "other"
        elif change == "completed":
            head.mem.preview_running.side_effect = None
            head.mem.preview_running.return_value = False
        else:
            preview.register("other")
            assert preview.register("delivery") != space
        return JPEG

    capture.side_effect = change_while_capturing
    assert asyncio.run(preview.read(head, "topic", "delivery")) == EMPTY
    capture.assert_awaited_once_with(space)


def test_busy_drops_poll_and_cancellation_releases_capture(head, capture):
    preview = BrowserPreview()
    space = preview.register("delivery")

    async def scenario():
        started = asyncio.Event()

        async def hold(_):
            started.set()
            await asyncio.Future()

        capture.side_effect = hold
        task = asyncio.create_task(preview.read(head, "topic", "delivery"))
        await started.wait()
        assert await preview.read(head, "topic", "delivery") == EMPTY
        capture.assert_awaited_once_with(space)
        task.cancel()
        with pytest.raises(asyncio.CancelledError):
            await task
        capture.side_effect = None
        assert (await preview.read(head, "topic", "delivery"))["frame"]

    asyncio.run(asyncio.wait_for(scenario(), timeout=2))
