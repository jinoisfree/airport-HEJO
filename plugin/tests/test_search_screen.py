"""T10b. 루프백 가짜 CDP에서 한 번만 읽고 대상·문서·결과 불일치 때 폐기하는지 검사한다."""

import asyncio
import base64
import hashlib
import json

import pytest

from harness import async_test
from hejo_app.head import search_screen
from test_browser_cdp import FakeCdp

_URL = "https://search.shopping.naver.com/search/all?query=%EC%9D%98%EC%9E%90"
_CLIP = {"x": 10, "y": 110, "width": 420, "height": 220, "scale": 1}
# SOF0의 420×220 크기 표본. 실제 디코딩과 픽셀 대조는 Chromium 시험에서 한다.
_FRAME = bytes.fromhex("ffd8 ffc0 0011 08 00dc 01a4 03 011100 021101 031101 ffd9")


class SearchCdp(FakeCdp):
    def __init__(self, change="", url=_URL):
        super().__init__()
        self.change = change
        self.url = url
        self.photos = []

    def _targets(self):
        pages = super()._targets()
        page = dict(pages[2], url=self.url)
        other = dict(pages[3], url="https://example.com/account")
        if self.change == "foreign":
            page["webSocketDebuggerUrl"] = "ws://example.com/devtools/page/P1"
        if self.change == "duplicate" or (self.photos and self.change == "duplicate-after"):
            other["url"] = self.url
        if self.photos and self.change == "gone":
            return [other]
        return [other, page]

    async def handle(self, ws):
        async for raw in ws:
            message = json.loads(raw)
            method = message["method"]
            self.calls.append(method)
            change = self.change if self.photos else ""
            if method == "Page.enable":
                if self.change == "timeout":
                    await ws.wait_closed()
                    return
                result = {}
            elif method == "Target.getTargetInfo":
                result = {"targetInfo": {"type": "page", "url": self.url,
                                         "targetId": "P2" if change == "target" else "P1"}}
            elif method == "Page.getFrameTree":
                frame = {"id": "top", "url": self.url, "loaderId": "new" if change == "reload" else "old"}
                if change == "navigate":
                    frame["url"] = "https://example.com/login"
                result = {"frameTree": {"frame": frame}}
            elif method == "Page.createIsolatedWorld":
                result = {"executionContextId": 4}
            elif method == "Runtime.evaluate":
                view = {"url": self.url, "ratio": 1, "clip": dict(_CLIP)}
                if change == "move":
                    view["clip"]["y"] += 1
                if change == "risk" or self.change == "no-list":
                    view = None
                result = {"result": {"value": view}}
            elif method == "Page.captureScreenshot":
                self.photos.append(message["params"])
                frame = _FRAME
                if self.change == "oversize":
                    frame = frame[:-2] + bytes(524288) + frame[-2:]
                if self.change == "full":
                    frame = frame.replace(b"\x01\xa4", b"\x04\x00")
                result = {"data": base64.b64encode(frame).decode()}
            else:
                raise AssertionError(method)
            await ws.send(json.dumps({"id": message["id"], "result": result}))


async def _run(cdp, url=None, target=None):
    async with cdp.running() as endpoint:
        return await search_screen.capture_search(endpoint, hashlib.sha256((url or cdp.url).encode()).hexdigest(),
                                                   hashlib.sha256(target.encode()).hexdigest() if target else None)


@async_test
async def test_replacement_tab_with_identical_url_is_not_the_reported_target():
    cdp = SearchCdp()
    assert await _run(cdp, target="earlier-tab") is None
    assert not cdp.calls
    assert await _run(SearchCdp(), target="P1") == _FRAME


@async_test
async def test_one_crop_from_exact_second_page():
    cdp = SearchCdp()
    assert await _run(cdp) == _FRAME
    photo, = cdp.photos
    assert photo["clip"] == _CLIP and photo["format"] == "jpeg"
    assert photo["captureBeyondViewport"] is False


@pytest.mark.parametrize("change", ["duplicate", "foreign", "no-list"])
@async_test
async def test_no_first_tab_fallback(change):
    cdp = SearchCdp(change)
    assert await _run(cdp) is None
    assert not cdp.photos


@async_test
async def test_silent_debugger_times_out_without_shooting():
    cdp = SearchCdp("timeout")
    assert await asyncio.wait_for(_run(cdp), 5) is None
    assert cdp.calls == ["Page.enable"] and not cdp.photos


@async_test
async def test_no_normalization_or_non_loopback():
    cdp = SearchCdp()
    assert await _run(cdp, _URL + "&page=1") is None
    assert not cdp.calls
    assert await search_screen.capture_search("http://example.com", hashlib.sha256(_URL.encode()).hexdigest()) is None


@pytest.mark.parametrize("change", ["target", "reload", "navigate", "move", "risk", "duplicate-after",
                                    "gone", "oversize", "full"])
@async_test
async def test_discard_without_retry(change):
    cdp = SearchCdp(change)
    assert await _run(cdp) is None
    assert len(cdp.photos) == 1


@pytest.mark.parametrize("url", [
    _URL.replace("https:", "http:"), _URL.replace(".com/", ".com.example.com/"),
    _URL.replace("https://", "https://user@"), _URL.replace("https://", "https://user:pass@"),
    _URL.replace("/search/all", "/login"), _URL.replace("/all", "/all%2f..%2fcheckout"),
    _URL + "&token=synthetic", _URL + "&query=test", _URL + "#account", _URL + "&redirect=login",
    _URL.split("=")[0] + "=", _URL + "%40example.com", _URL + "password", _URL + "010-0000-0000",
    _URL + "%EA%B2%B0%EC%A0%9C", _URL + "%2526token", _URL + "%0A", _URL + "%00",
])
@async_test
async def test_unsafe_exact_url_does_not_open_debugger(url):
    cdp = SearchCdp(url=url)
    assert await _run(cdp) is None
    assert not cdp.calls
