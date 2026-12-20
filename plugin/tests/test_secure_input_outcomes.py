"""T11b. CDP 대상과 전송 경계의 고장 주입. 요청 값을 다시 보내거나 성공으로 추정하지 않는다."""

import asyncio

import pytest

from harness import async_test
from hejo_app.head import browser_cdp as cdp
from test_secure_input import FakePage, PAGE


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
