"""T11b. CDP 대상과 전송 경계의 고장 주입. 요청 값을 다시 보내거나 성공으로 추정하지 않는다."""

import asyncio
import logging
from contextlib import asynccontextmanager

import pytest

from harness import async_test
from hejo_app.head import auth_watch, browser_cdp as cdp
from hejo_app.head.secure_input import TTL_SECONDS, SecureInputs
from test_auth_watch import Fake, snap
from test_secure_input import Clock, FakePage, PAGE


@pytest.mark.parametrize("end, status", [("gone", "done"), ("cancel", "cancelled"), ("expire", "expired"),
                                         ("gone_cancel", "cancelled"), ("gone_expire", "expired")])
def test_wait_card_survives_failed_node_lookups(monkeypatch, caplog, end, status):
    """노드 조회가 두 번 실패해도 카드는 기다리고, 세 번째 조회 때의 사건(실제 소멸·취소·만료)으로만 끝난다."""
    caplog.set_level(logging.DEBUG)
    browser, clock, secret, seen = Fake(), Clock(), "synthetic-secret-sample", []

    @asynccontextmanager
    async def opener(cdp_url):
        yield browser

    monkeypatch.setattr(auth_watch, "_open", opener)
    store = SecureInputs(clock, poll_seconds=0.01)
    card = store.create(profile="h", session="s", topic_id="t", mode="wait", label="승인", watch=snap("#qr"),
                        origin="https://example.com", image=True, live=lambda: True)

    def lookup(fake):
        seen.append(card.state)
        if len(seen) < 3:
            return
        if "gone" in end:
            fake.refuse.clear()
            fake.alive.clear()
        if "cancel" in end:
            assert store.cancel(card.id)
        if "expire" in end:
            clock.now += TTL_SECONDS

    browser.refuse["DOM.resolveNode"] = secret
    browser.on["DOM.resolveNode"] = lookup
    assert store.wait(card) == {"status": status}
    assert seen == ["waiting"] * 3                                        # 끝난 뒤에는 더 조회하지 않는다
    assert store.list("t") == [] and secret not in caplog.text


@pytest.mark.parametrize("change", ["missing", "duplicate", "socket", "loader", "parent"])
@pytest.mark.parametrize("element", [True, False])
@async_test
async def test_only_unique_bound_page_can_issue_a_card(change, element):
    class Page(FakePage):
        def _answer(self, method, params):
            result = super()._answer(method, params)
            if change == "socket" and method == "Target.getTargetInfo":
                result["targetInfo"]["targetId"] = "P2"
            if change == "parent" and method == "Page.getFrameTree":
                result["frameTree"]["frame"]["parentId"] = "P2"
            return result

    page = Page()
    if change == "missing":
        page.pages = ["P2"]
    if change == "duplicate":
        page.pages *= 2
    binding = ("P1", "other") if change == "loader" else PAGE
    async with page.running() as url:
        assert await cdp.focus_snapshot(url, binding=binding, element=element) is None
    assert "DOM.focus" not in page.methods()
    assert not page.inserted


@pytest.mark.parametrize("children", [None, [None], [{"frame": {}}], [{"frame": {"id": "P1"}}]])
@async_test
async def test_incomplete_keypad_tree_cannot_establish_unique_buttons(children):
    class Page(FakePage):
        def _answer(self, method, params):
            result = super()._answer(method, params)
            if method == "Page.getFrameTree":
                result["frameTree"]["childFrames"] = children
            return result

    page = Page()
    async with page.running() as url:
        focus = await cdp.focus_snapshot(url, binding=PAGE, element=False)
        assert focus is None
    assert "Runtime.evaluate" not in page.methods()
    assert "Input.dispatchMouseEvent" not in page.methods()


@pytest.mark.parametrize("fault", ["timeout", "reply", "document", "no_event", "exception", "denied"])
@async_test
async def test_text_delivery_boundary(monkeypatch, fault, caplog):
    page = FakePage()
    original = cdp._Conn.call
    sample = "synthetic-marker"

    async def call(client, method, *args, **kwargs):
        result = await original(client, method, *args, **kwargs)
        if page.inserted and method == "Runtime.callFunctionOn":
            if fault == "timeout":
                await asyncio.Future()
            if fault == "reply":
                raise ConnectionError(sample)
        if page.inserted and method == "Page.getFrameTree" and fault == "document":
            result["frameTree"]["frame"]["loaderId"] = "replaced"
        if page.inserted and method == "Runtime.callFunctionOn":
            if fault == "no_event":
                result["result"]["value"] = False
            if fault == "exception":
                result["exceptionDetails"] = {"text": sample}
        return result

    async with page.running() as url:
        focus = await cdp.focus_snapshot(url, binding=PAGE)
        monkeypatch.setattr(cdp._Conn, "call", call)
        outcome = await cdp.insert_text(focus, sample, live=lambda: fault != "denied", timeout=1)
    assert outcome == ("stale" if fault == "denied" else "unconfirmed")
    assert len(page.inserted) == (0 if fault == "denied" else 1)
    deliveries = [method for method, params in page.calls if sample in str(params)]
    assert deliveries == ([] if fault == "denied" else ["Runtime.callFunctionOn"])
    assert sample not in caplog.text


@pytest.mark.parametrize("fault, expected, count", [
    ("normal", "entered", 2), ("reply", "unconfirmed", 1), ("replacement", "stale", 0),
    ("partial", "unconfirmed", 1), ("missing", "keypad_not_found", 0),
])
@async_test
async def test_button_identity_and_delivery_boundary(monkeypatch, fault, expected, count):
    page = FakePage()
    original = cdp._Conn.call

    async def call(client, method, *args, **kwargs):
        result = await original(client, method, *args, **kwargs)
        if len(page.presses) == 1 and method == "Runtime.callFunctionOn":
            if fault == "reply":
                raise ConnectionError()
            if fault == "partial":
                page.button_node = 82
        return result

    async with page.running() as url:
        focus = await cdp.focus_snapshot(url, binding=PAGE, element=False)
        assert focus is not None
        if fault == "replacement":
            page.button_node = 82
        monkeypatch.setattr(cdp._Conn, "call", call)
        assert await cdp.press_keypad(focus, "12" if fault == "missing" else "11") == expected
    assert page.presses == [81] * count
    assert "Input.dispatchMouseEvent" not in page.methods()


@pytest.mark.parametrize("fault", [
    "unsupported", "hidden", "malformed", "exception", "disconnect", "timeout", "cancel",
    "revoked", "revoked_late", "document", "replacement", "layout", "covered", "partial",
])
@async_test
async def test_visibility_failure_never_schedules_a_click(monkeypatch, fault):
    page = FakePage()
    original = cdp._Conn.call
    observations = 0
    paused = asyncio.Event()
    permitted = True

    async def call(client, method, params=None, session=None):
        nonlocal observations, permitted
        result = await original(client, method, params, session)
        if method == "Runtime.callFunctionOn" and params["functionDeclaration"] == cdp._VISIBILITY_FN:
            observations += 1
            if fault == "unsupported":
                return {"result": {}}
            if fault == "hidden" or (fault == "partial" and observations == 2):
                return {"result": {"value": False}}
            if fault == "malformed":
                return {"result": {"value": 1}}
            if fault == "exception":
                result["exceptionDetails"] = {}
            if fault == "disconnect":
                raise ConnectionError()
            if fault in ("timeout", "cancel"):
                paused.set()
                await asyncio.Future()
            if fault == "revoked":
                permitted = False
            if fault == "replacement":
                page.button_node += 1
        elif observations:
            if method == "Page.getFrameTree" and fault == "document":
                result["frameTree"]["frame"]["loaderId"] = "changed"
            if method == "Runtime.evaluate" and fault == "layout" and params["expression"] == cdp._SECURE_KEYPAD_JS:
                result["result"]["value"]["2"] = [[40, 32, "added"]]
            if method == "DOM.getNodeForLocation" and fault == "covered":
                result["frameId"] = "other"
            if fault == "revoked_late":
                permitted = False
        return result

    async with page.running() as url:
        focus = await cdp.focus_snapshot(url, binding=PAGE, element=False)
        monkeypatch.setattr(cdp._Conn, "call", call)
        task = asyncio.create_task(cdp.press_keypad(focus, "11", live=lambda: permitted, timeout=1))
        if fault == "cancel":
            await asyncio.wait_for(paused.wait(), 1)
            task.cancel()
            with pytest.raises(asyncio.CancelledError):
                await task
        else:
            assert await task == ("unconfirmed" if fault == "partial" else "stale")
    assert observations == (2 if fault == "partial" else 1)
    assert page.presses == ([81] if fault == "partial" else [])
    assert "Input.dispatchMouseEvent" not in page.methods()


@async_test
async def test_each_of_twelve_presses_requires_a_fresh_observation():
    page = FakePage()
    async with page.running() as url:
        focus = await cdp.focus_snapshot(url, binding=PAGE, element=False)
        assert await cdp.press_keypad(focus, "1" * 12) == "entered"
    calls = [p["functionDeclaration"] for m, p in page.calls
             if m == "Runtime.callFunctionOn" and p["objectId"] == "obj-button"]
    assert calls == [cdp._VISIBILITY_FN, cdp._CLICK_FN] * 12
    assert page.presses == [81] * 12
