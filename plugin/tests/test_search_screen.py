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
                # Chromium에서 최상위 프레임 id는 탭 대상 id와 같다(보호 표식 대조의 전제).
                frame = {"id": "top" if self.change == "frame" else "P1", "url": self.url,
                         "loaderId": "new" if change == "reload" else "old"}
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


async def _shot(cdp, url=None, target=None):
    async with cdp.running() as endpoint:
        cdp.endpoint = endpoint
        return await search_screen.capture_search(endpoint, hashlib.sha256((url or cdp.url).encode()).hexdigest(),
                                                   hashlib.sha256(target.encode()).hexdigest() if target else None)


async def _run(cdp, url=None, target=None):
    """그림만(찍힌 문서는 `_shot`이 확인한다)."""
    shot = await _shot(cdp, url, target)
    if shot is None:
        return None
    frame, document = shot
    assert document == (cdp.endpoint, "P1", "old")
    return frame


@async_test
async def test_replacement_tab_with_identical_url_is_not_the_reported_target():
    cdp = SearchCdp()
    assert await _run(cdp, target="earlier-tab") is None
    assert not cdp.calls
    assert await _run(SearchCdp(), target="P1") == _FRAME


@async_test
async def test_capture_returns_the_document_it_shot():
    """설계 4.6 2단계: 그림과 함께 스크린샷 전후에 같았던 문서 `(cdp_url, target_id, loaderId)`를 준다."""
    cdp = SearchCdp()
    frame, document = await _shot(cdp)
    assert frame == _FRAME and document == (cdp.endpoint, "P1", "old")
    # 최상위 프레임이 탭 대상과 다르면 표식과 대조할 수 없으므로 찍지 않는다.
    other = SearchCdp("frame")
    assert await _shot(other) is None and not other.photos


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


# -- 검색 결과 사진과 인증 화면의 분리(통합 인증 설계 4.6, AC-UA-10·27·28): engine._search_photo -------------------------
class _Docs:
    def __init__(self, documents=frozenset()):
        self.documents = documents

    async def __call__(self, cdp_url):
        return self.documents


async def _photo_turn(hermes_home, monkeypatch, *, documents=frozenset(), shot_document=None, before=None, during=None):
    """헤드의 검색 답 한 턴. 새 SecureInputs는 새 웹 UI 프로세스의 메모리다(재시작 뒤). (첨부 수, 파일 수, 캡처 수)."""
    from harness import make_env, messages
    from head.test_acceptance_delegation import stage
    from hejo_app import attachments
    from hejo_app.head.browser_cdp import Focus
    from hejo_app.head.secure_input import SecureInputs
    from test_search_attachments import ENDPOINT, JPEG, _answer, _runner

    fake, pool = _runner(monkeypatch)
    docs = _Docs(documents)
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await stage(env)
        store = SecureInputs(open_documents=docs)
        env.runtime.service.secure_inputs = env.runtime.engine.secure_inputs = store

        def card(target, *, close=True):
            focus = Focus(ENDPOINT, target, "ws://127.0.0.1:9/devtools/page/x", "https://example.com", 7)
            made = store.create(profile="other", session="s_" + target, topic_id="t", mode="text", label="인증",
                                focus=focus, live=lambda: True, document=(ENDPOINT, target, "L1"))
            if close:
                store.cancel(made.id)

        if before is not None:
            await before(store, docs, card)
        captures = []

        async def capture(endpoint, digest, target_digest):
            captures.append(endpoint)
            if during is not None:
                during(store, docs, card)
            document = shot_document if shot_document is not None else (ENDPOINT, "P1", "L1")
            return None if document == "none" else (JPEG, document)

        monkeypatch.setattr(search_screen, "capture_search", capture)
        await _answer(env, pool, tid)
        reply = (await messages(env, tid))[-1]
        assert reply["state"] == "completed" and reply["text"] == "검색 결과입니다."
        db = env.runtime.store
        count = db.scalar("SELECT count(*) FROM attachments")
        assert ("attachments" in reply) == bool(count)
        return count, len(list(attachments.attachments_dir(db).glob("*"))), len(captures)


@async_test
async def test_search_photo_saved_for_unprotected_document(hermes_home, monkeypatch):
    assert await _photo_turn(hermes_home, monkeypatch) == (1, 1, 1)


@pytest.mark.parametrize("listing", ["unreadable", "open_at_start"])
@async_test
async def test_search_photo_blocked_after_restart(hermes_home, monkeypatch, listing):
    """AC-UA-27: 재시작한 웹 UI가 처음 보는 CDP 주소의 열린 문서는 저장하지 않는다. 목록을 못 읽으면 찍지도 않는다."""
    documents = None if listing == "unreadable" else frozenset({("P1", "L1")})
    assert await _photo_turn(hermes_home, monkeypatch, documents=documents) == (0, 0, int(listing != "unreadable"))


@async_test
async def test_search_photo_saved_after_protected_tab_moves(hermes_home, monkeypatch):
    async def before(store, docs, card):
        docs.documents = frozenset({("P1", "L1")})
        assert await store.screen_ticket("http://127.0.0.1:9") is not None  # 시작 표식
        docs.documents = frozenset({("P1", "L2")})  # 그 탭이 다른 문서로 이동했다

    assert await _photo_turn(hermes_home, monkeypatch, before=before, shot_document=("http://127.0.0.1:9", "P1", "L2")) == (1, 1, 1)


@pytest.mark.parametrize("case", ["closed_card", "waiting_card", "two_tabs", "other_tab"])
@async_test
async def test_search_photo_skips_auth_documents(hermes_home, monkeypatch, case):
    """AC-UA-10: 카드가 떴던 문서는 닫힌 뒤에도, 두 탭 연속 인증이면 두 탭 모두 저장하지 않는다. 다른 탭은 저장한다."""
    async def before(store, docs, card):
        await store.screen_ticket("http://127.0.0.1:9")
        docs.documents = frozenset({("P1", "L1"), ("P2", "L1"), ("P3", "L1")})
        if case == "two_tabs":
            card("P2")
            card("P1")
        else:
            card("P3" if case == "other_tab" else "P1", close=case != "waiting_card")

    expected = (1, 1, 1) if case == "other_tab" else (0, 0, int(case != "waiting_card"))
    assert await _photo_turn(hermes_home, monkeypatch, before=before) == expected


@pytest.mark.parametrize("spelling", ["http://localhost:9", "http://localhost:9/", "HTTP://127.0.0.1:9/",
                                      "http://[::1]:9", "ws://127.0.0.1:9/devtools/browser/x"])
@async_test
async def test_search_photo_blocked_for_same_browser_spelled_differently(hermes_home, monkeypatch, spelling):
    """F9: 다른 프로필이 같은 브라우저를 다른 철자로 가리켜도 카드가 떴던 문서는 저장하지 않는다."""
    from hejo_app.head.browser_cdp import Focus

    async def before(store, docs, card):
        await store.screen_ticket(spelling)
        docs.documents = frozenset({("P1", "L1")})
        focus = Focus(spelling, "P1", "ws://127.0.0.1:9/devtools/page/P1", "https://example.com", 7)
        made = store.create(profile="other", session="s", topic_id="t", mode="text", label="인증", focus=focus,
                            live=lambda: True, document=(spelling, "P1", "L1"))
        store.cancel(made.id)

    assert await _photo_turn(hermes_home, monkeypatch, before=before) == (0, 0, 1)


@pytest.mark.parametrize("close", [False, True])
@async_test
async def test_search_photo_removed_when_card_issued_while_saving(hermes_home, monkeypatch, close):
    """F10: 저장 확인 뒤 첨부를 쓰는 사이 다른 스레드에서 카드가 발급되면(곧바로 닫혀도) 저장 뒤 다시 확인해 지운다."""
    from hejo_app import attachments

    original = attachments.write_file
    stores = []

    async def before(store, docs, card):
        stores.append(card)

    def write(store, data):
        written = original(store, data)
        stores[0]("P9", close=close)  # 첨부 파일을 쓴 직후, 커밋 전
        return written

    monkeypatch.setattr(attachments, "write_file", write)
    assert await _photo_turn(hermes_home, monkeypatch, before=before) == (0, 0, 1)


@pytest.mark.parametrize("case", ["issued", "issued_and_closed", "navigated"])
@async_test
async def test_search_photo_discarded_when_auth_starts_during_capture(hermes_home, monkeypatch, case):
    """AC-UA-28: 캡처 도중 카드 발급(곧바로 닫혀도)이나 문서 이동이 있으면 첨부가 없다(저장 뒤 남은 파일도 없다)."""
    def during(store, docs, card):
        if case != "navigated":
            card("P9", close=case == "issued_and_closed")

    shot = "none" if case == "navigated" else None  # 스크린샷 전후 문서가 다르면 캡처 함수가 그림을 주지 않는다
    assert await _photo_turn(hermes_home, monkeypatch, during=during, shot_document=shot) == (0, 0, 1)
