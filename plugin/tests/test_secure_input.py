"""75차 보안 입력 카드: CDP 초점 기억·글자 넣기, 요청 저장소, 헤드 도구 hejo_secure_input, API 3경로.

실제 브라우저 대신 시험 안에서 루프백 임의 포트로 띄운 가짜 CDP 서버만 쓰고, 시간은 가짜 시계로 넘긴다. 넣은 값이 로그·응답·예외
문구에 남지 않는지도 본다.
"""

from __future__ import annotations

import asyncio
import json
import logging
import threading
import time
from contextlib import asynccontextmanager
from http import HTTPStatus
from types import SimpleNamespace

import pytest
from websockets.asyncio.server import serve

from fake_hermes import Complete, Gate, Wait
from harness import async_test, make_env, new_topic, send, wait_for
from hejo_app.head import browser_cdp, secure_input_tool
from hejo_app.head.browser_cdp import Focus
from hejo_app.head.secure_input import (
    CANCELLED, ENTERED, EXPIRED, FAILED, UNCONFIRMED, WAITING, SecureInputs, validate_result,
)
from hejo_app.head.secure_screen_protocol import ScreenStale, ScreenUnconfirmed
from hejo_app.runner import Toolset

SECRET = "731905"
SECRET_TEXT = "pw-Secr3t!"
PAGE = ("P1", "L0")
TOOL_BINDING = ("A" * 32, "B" * 32)
_SERVER_LOG = logging.getLogger("test_secure_input.fake_cdp")
_SERVER_LOG.setLevel(logging.CRITICAL + 1)
_SERVER_LOG.propagate = False  # 가짜 서버가 받은 프레임을 기록하지 않게(값 검사는 플러그인 쪽 로그만 본다)


def test_disconnected_is_only_valid_for_screen_without_length():
    raw = '{"status":"disconnected"}'
    assert validate_result(raw, "screen") == {"status": "disconnected"}
    for mode in ("text", "keypad", "wait"):
        with pytest.raises(ValueError):
            validate_result(raw, mode)
    with pytest.raises(ValueError):
        validate_result('{"status":"disconnected","length":0}', "screen")


def test_stream_wheel_grant_follows_connection_and_target():
    store = SecureInputs()
    sent = []
    screen = SimpleNamespace(capture=lambda: {"frame_id": "frame"}, wheel_target=("doc", 800, 600),
                             wheel=sent.append, apply=sent.append, close=lambda: None)
    revoked = threading.Event()
    req = store.create(profile="atlas", session="session", topic_id="topic", mode="screen",
                       label="확인", focus=screen, live=lambda: not revoked.is_set())
    control = "ab" * 32
    connection = threading.Event()

    def read():
        return store.screen_action(req, None, control=control, stream=True, connection=connection)

    assert "scroll_id" not in store.screen_action(req, None, control=control)
    first = read()
    assert first["scroll_seq"] == 0
    wheel = dict(scroll_id=first["scroll_id"], scroll_seq=1, x=.25, y=.5, scroll=80)
    with pytest.raises(ScreenStale):
        store.screen_action(req, wheel, control="cd" * 32)
    assert store.screen_action(req, wheel, control=control) == {"applied": True}
    for stale in (wheel, dict(wheel, scroll_seq=3), {"frame_id": "frame", "key": "Enter"}):
        with pytest.raises(ScreenStale):
            store.screen_action(req, stale, control=control)
    second = dict(wheel, scroll_seq=2)
    assert store.screen_action(req, second, control=control) == {"applied": True}
    assert read() == dict(first, scroll_seq=2)
    screen.wheel_target = ("doc", 900, 600)
    resized = read()
    assert resized["scroll_seq"] == 0 and resized["scroll_id"] != first["scroll_id"]
    with pytest.raises(ScreenStale):
        store.screen_action(req, dict(wheel, scroll_seq=3), control=control)
    old = connection
    assert store.close_stream(req, old)
    with pytest.raises(ScreenStale):
        read()
    connection = threading.Event()
    fresh = read()
    assert fresh["scroll_id"] != resized["scroll_id"]
    assert not store.close_stream(req, old)
    assert read() == fresh
    revoked.set()
    assert store.screen_action(req, dict(wheel, scroll_id=fresh["scroll_id"]), control=control) is None
    assert sent == [wheel, second]
    assert req.result() == {"status": UNCONFIRMED}


def test_closing_stream_during_capture_disallows_late_frame():
    store = SecureInputs()
    connection = threading.Event()

    def capture():
        assert store.close_stream(req, connection)
        return {"frame_id": "late"}

    screen = SimpleNamespace(capture=capture, wheel_target=("doc", 800, 600), close=lambda: None)
    req = store.create(profile="atlas", session="session", topic_id="topic", mode="screen",
                       label="확인", focus=screen, live=lambda: True)
    with pytest.raises(ScreenStale):
        store.screen_action(req, None, control="ab" * 32, stream=True, connection=connection)
    with pytest.raises(ScreenStale):
        store.claim(req.id, control="ab" * 32)


@pytest.mark.parametrize("stale", [True, False])
def test_wheel_failure_discards_grant_and_never_retries(stale):
    store = SecureInputs()
    calls = []

    def fail(body):
        calls.append(body)
        raise ScreenStale if stale else ScreenUnconfirmed

    screen = SimpleNamespace(capture=lambda: {"frame_id": "frame"}, wheel_target=("doc", 800, 600),
                             wheel=fail, close=lambda: None)
    req = store.create(profile="atlas", session="session", topic_id="topic", mode="screen",
                       label="확인", focus=screen, live=lambda: True)
    control = "ab" * 32
    frame = store.screen_action(req, None, control=control, stream=True, connection=threading.Event())
    wheel = dict(scroll_id=frame["scroll_id"], scroll_seq=1, x=.25, y=.5, scroll=80)
    with pytest.raises(ScreenStale if stale else ScreenUnconfirmed):
        store.screen_action(req, wheel, control=control)
    if stale:
        with pytest.raises(ScreenStale):
            store.screen_action(req, dict(wheel, scroll_seq=2), control=control)
        assert store.cancel(req.id) and req.state == CANCELLED
    else:
        assert store.screen_action(req, wheel, control=control) is None
        assert req.state == UNCONFIRMED
    assert calls == [wheel]


class FakePage:
    """작업 탭의 CDP 연결과 해당 문서의 초점·편집·입력 확인을 흉내 낸다."""

    def __init__(self):
        self.origin = "https://example.com"
        self.focused = True          # 지금 초점이 글자 입력 요소인가
        self.alive = {42}            # 아직 살아 있는 backendNodeId
        self.usable = True           # 요소가 지금 문서에 붙은 입력 요소인가
        self.button_node = 81
        self.presses = []
        self.pages = ["P1"]
        # 실제 프로토콜이 늘 주는 cssLayoutViewport(스크롤 위치)까지 흉내 낸다.
        self.metrics = {"cssVisualViewport": {"clientWidth": 800, "clientHeight": 600},
                        "cssLayoutViewport": {"pageX": 0, "pageY": 0, "clientWidth": 800, "clientHeight": 600}}
        self.calls: list[tuple[str, dict]] = []
        self.inserted: list[str] = []
        self.port = 0

    def ws(self, name="P1"):
        return f"ws://127.0.0.1:{self.port}/devtools/page/{name}"

    def process_request(self, connection, request):
        if request.path == "/json/list":
            targets = [{"id": n, "type": "page", "url": "https://example.com/login", "webSocketDebuggerUrl": self.ws(n)}
                       for n in self.pages]
            return connection.respond(HTTPStatus.OK, json.dumps(targets))
        if request.path.rsplit("/", 1)[-1] in self.pages:
            return None
        return connection.respond(HTTPStatus.NOT_FOUND, "")

    def methods(self):
        return [m for m, _ in self.calls]

    def _answer(self, method, params):
        if method == "Target.getTargetInfo":
            return {"targetInfo": {"type": "page", "targetId": "P1"}}
        if method == "Target.setAutoAttach":
            return {}
        if method == "Runtime.evaluate":
            if params["expression"] in ("self.origin", "location.origin"):
                return {"result": {"type": "string", "value": self.origin}}
            assert params["contextId"] == 9
            if params["returnByValue"]:
                return {"result": {"value": {"1": [[40, 32, "marker"]]}}}
            if self.focused:
                return {"result": {"type": "object", "subtype": "node", "objectId": "obj-focus"}}
            return {"result": {"type": "object", "subtype": "null", "value": None}}
        if method == "Page.getFrameTree":
            return {"frameTree": {"frame": {"id": "P1", "loaderId": "L0", "securityOrigin": self.origin}}}
        if method == "Page.createIsolatedWorld":
            assert params["frameId"] == "P1"
            return {"executionContextId": 9}
        if method == "DOM.getNodeForLocation":
            assert params == {"x": 40, "y": 32}
            return {"backendNodeId": 88, "frameId": "P1"}
        if method == "DOM.resolveNode":
            assert params == {"backendNodeId": 88, "executionContextId": 9}
            return {"object": {"objectId": "obj-child"}}
        if method == "DOM.describeNode":
            if params["objectId"] == "obj-button":
                return {"node": {"backendNodeId": self.button_node, "nodeName": "BUTTON"}}
            assert params == {"objectId": "obj-focus", "depth": 0}
            if 42 not in self.alive:
                return None
            return {"node": {"backendNodeId": 42, "nodeName": "INPUT"}}
        if method == "Runtime.callFunctionOn":
            if params["objectId"] == "obj-child":
                return {"result": {"subtype": "node", "objectId": "obj-button"}}
            if params["objectId"] == "obj-button":
                if params["functionDeclaration"] == browser_cdp._VISIBILITY_FN:
                    assert params["awaitPromise"] is True and params["arguments"] == []
                    return {"result": {"value": True}}
                assert params["functionDeclaration"] == browser_cdp._CLICK_FN
                self.presses.append(self.button_node)
                return {"result": {"value": "entered"}}
            assert params["objectId"] == "obj-focus" and params["returnByValue"] is True
            if params["arguments"]:
                arg, = params["arguments"]
                self.inserted.append(arg["value"])
                return {"result": {"value": "entered"}}
            return {"result": {"type": "boolean", "value": self.usable}}
        if method == "Page.getLayoutMetrics":
            return self.metrics
        return None

    async def handle(self, ws):
        async for raw in ws:
            message = json.loads(raw)
            method, params = message["method"], message.get("params") or {}
            self.calls.append((method, params))
            result = self._answer(method, params)
            reply = {"id": message["id"], **({"error": {"code": -32000, "message": "no"}} if result is None else {"result": result})}
            await ws.send(json.dumps(reply))

    @asynccontextmanager
    async def running(self):
        async with serve(self.handle, "127.0.0.1", 0, process_request=self.process_request, max_size=None,
                         logger=_SERVER_LOG) as server:
            self.port = server.sockets[0].getsockname()[1]
            yield f"http://127.0.0.1:{self.port}"


# -- browser_cdp: 초점 기억 ---------------------------------------------------------------------------------------
@async_test
async def test_focus_snapshot_remembers_target_origin_and_focused_node():
    page = FakePage()
    async with page.running() as url:
        focus = await browser_cdp.focus_snapshot(url, binding=PAGE)
        origin = "https://example.com"
        documents = (browser_cdp._Document("P1", "L0", origin),)
        assert focus == Focus(url, "P1", page.ws(), origin, 42, origin, documents)
        keypad = await browser_cdp.focus_snapshot(url, binding=PAGE, element=False)
        assert keypad.documents == documents and keypad.node is None
        key, = keypad.keys
        assert (key.digit, key.backend, key.x, key.y) == ("1", 81, 40, 32)


@async_test
async def test_focus_snapshot_without_text_focus_or_http_origin_is_none():
    page = FakePage()
    page.focused = False
    async with page.running() as url:
        assert await browser_cdp.focus_snapshot(url, binding=PAGE) is None
        page.focused, page.origin = True, "null"
        assert await browser_cdp.focus_snapshot(url, binding=PAGE) is None
        assert await browser_cdp.focus_snapshot(url, binding=PAGE, element=False) is None
        page.origin = "https://example.com/path"
        assert await browser_cdp.focus_snapshot(url, binding=PAGE, element=False) is None
    assert await browser_cdp.focus_snapshot("http://192.0.2.1:9222", binding=PAGE) is None  # 루프백 이외 연결 거절


# -- browser_cdp: 글자 넣기 ---------------------------------------------------------------------------------------
@async_test
async def test_insert_text_only_addresses_the_focused_element(caplog):
    caplog.set_level(logging.DEBUG)
    page = FakePage()
    async with page.running() as url:
        focus = await browser_cdp.focus_snapshot(url, binding=PAGE)
        assert await browser_cdp.insert_text(focus, SECRET_TEXT) == "entered"
    assert page.inserted == [SECRET_TEXT]
    methods = page.methods()
    assert "DOM.focus" not in methods and "Input.insertText" not in methods
    (method, payload), = [(m, p) for m, p in page.calls if SECRET_TEXT in str(p)]
    assert method == "Runtime.callFunctionOn" and payload["objectId"] == "obj-focus"
    assert payload["arguments"] == [{"value": SECRET_TEXT}]
    assert SECRET_TEXT not in payload["functionDeclaration"] and SECRET_TEXT not in caplog.text


@pytest.mark.parametrize("change", ["origin", "detached", "unusable", "focus_elsewhere", "target_gone"])
@async_test
async def test_insert_text_refuses_when_page_changed_and_inserts_nothing(change, caplog):
    caplog.set_level(logging.DEBUG)
    page = FakePage()
    async with page.running() as url:
        focus = await browser_cdp.focus_snapshot(url, binding=PAGE)
        if change == "origin":
            page.origin = "https://evil.example.com"
        elif change == "detached":
            page.alive = set()
        elif change == "unusable":
            page.usable = False
        elif change == "focus_elsewhere":
            page.focused = False
        else:
            page.pages = ["P2"]
        assert await browser_cdp.insert_text(focus, SECRET_TEXT) == "stale"
    assert page.inserted == [] and "Input.insertText" not in page.methods()
    assert "DOM.focus" not in page.methods()
    assert SECRET_TEXT not in caplog.text


@async_test
async def test_insert_text_without_remembered_element_or_value_is_refused():
    page = FakePage()
    async with page.running() as url:
        keypad = await browser_cdp.focus_snapshot(url, binding=PAGE, element=False)
        assert await browser_cdp.insert_text(keypad, SECRET_TEXT) == "stale"
        focus = await browser_cdp.focus_snapshot(url, binding=PAGE)
        assert await browser_cdp.insert_text(focus, "") == "rejected"
    assert page.inserted == []


@async_test
async def test_press_keypad_rejects_changed_origin_and_invalid_digits_without_clicking():
    page = FakePage()
    async with page.running() as url:
        focus = await browser_cdp.focus_snapshot(url, binding=PAGE, element=False)
        assert await browser_cdp.press_keypad(focus, "12a") == "rejected"
        page.origin = "https://other.example.com"
        assert await browser_cdp.press_keypad(focus, SECRET) == "stale"
    assert "Input.dispatchMouseEvent" not in page.methods()


# -- 저장소 ------------------------------------------------------------------------------------------------------
class Clock:
    def __init__(self):
        self.now = 1_800_000_000.0

    def __call__(self):
        return self.now


def _focus(origin="https://example.com", target="P1"):
    return Focus("http://127.0.0.1:9", target, "ws://127.0.0.1:9/devtools/page/P1", origin, 42)


def test_store_lists_by_topic_and_head_and_expires():
    clock = Clock()
    store = SecureInputs(clock)
    a = store.create(profile="head", session="s1", topic_id="t1", mode="text", label="인증번호", focus=_focus(), live=lambda: True)
    store.create(profile="head", session="s2", topic_id="t2", mode="keypad", label="결제", focus=_focus(), live=lambda: True)
    assert a.id.startswith("sin_")
    assert store.list("t1") == [{"id": a.id, "mode": "text", "label": "인증번호", "origin": "https://example.com",
                                 "expires": int(clock.now + 300)}]
    assert store.list("t1", "other") == [] and store.list("t3") == []
    clock.now += 300
    assert store.list("t1") == [] and store.list("t2") == []
    assert a.state == EXPIRED and a.done.is_set() and a.focus is None
    assert store.get(a.id) is None and store.claim(a.id) is None and store.cancel(a.id) is False


def test_store_new_request_cancels_old_one_of_same_session_and_claims_once():
    store = SecureInputs(Clock())
    args = dict(profile="head", session="s1", topic_id="t1", mode="text", focus=_focus())
    old = store.create(**args, label="첫", live=lambda: True)
    other = store.create(**dict(args, session="s2"), label="다른 세션", live=lambda: True)
    assert store.create(**args, label="끊김", live=lambda: False) is None and old.state == WAITING
    new = store.create(**args, label="둘", live=lambda: True)
    assert old.state == CANCELLED and old.done.is_set() and old.result() == {"status": "cancelled"}
    assert other.state == WAITING and [i["id"] for i in store.list("t1")] == [other.id, new.id]
    claimed = store.claim(new.id)
    assert store.create(**args, label="입력 중", live=lambda: True) is None
    assert claimed is new and store.claim(new.id) is None and store.cancel(new.id) is False
    assert [i["id"] for i in store.list("t1")] == [other.id]
    store.finish(new, ENTERED, 6)
    assert new.result() == {"status": "entered", "length": 6}
    store.finish(new, FAILED)  # 끝난 요청은 다시 바뀌지 않는다
    assert new.result() == {"status": "entered", "length": 6}
    assert store.cancel(other.id) is True and other.result() == {"status": "cancelled"}


# -- 도구 --------------------------------------------------------------------------------------------------------
def _service(clock, message="기존 문자 카드 사용"):
    mem = SimpleNamespace(state=lambda: SimpleNamespace(profile="atlas", revision=1),
                          secure_input_origin=lambda p, s, d: ("topic_1", message),
                          secure_input_topic=lambda p, s, d: "topic_1" if (s, d) == ("sess", "delivery") else None)
    return SimpleNamespace(head=SimpleNamespace(mem=mem),
                           secure_inputs=SecureInputs(clock, poll_seconds=0.01))


@pytest.fixture
def snapshots(monkeypatch):
    """`focus_snapshot` 대역: 호출 인자를 적고 `result`를 돌려준다."""
    state = SimpleNamespace(result=_focus(), calls=[])

    async def fake(url, *, binding, element=True, timeout=4.0):
        assert binding == TOOL_BINDING
        state.calls.append((url, element))
        focus = state.result
        if focus is None or element:
            return focus
        return Focus(focus.cdp_url, focus.target_id, focus.ws_url, focus.origin)

    monkeypatch.setattr(browser_cdp, "focus_snapshot", fake)
    return state


def _call(service, args, *, profile="atlas", session="sess", delivery_id="delivery", live=lambda: True):
    return json.loads(secure_input_tool.handle(service, profile, session, args, binding=TOOL_BINDING, delivery_id=delivery_id,
                                              live=live, cdp_url_for=lambda _p: "http://127.0.0.1:9"))


def _start(service, args, **kw):
    box = {}
    thread = threading.Thread(target=lambda: box.setdefault("result", _call(service, args, **kw)), daemon=True)
    thread.start()
    return thread, box


def _pending(service, topic="topic_1", count=1):
    deadline = time.monotonic() + 5
    while time.monotonic() < deadline:
        items = service.secure_inputs.list(topic)
        if len(items) >= count:
            return items
        time.sleep(0.005)
    raise AssertionError("요청이 만들어지지 않았다")


def test_tool_fails_outside_head_or_without_focus(snapshots):
    clock = Clock()
    service = _service(clock)
    assert _call(service, {"mode": "text", "label": "인증번호"}, profile="mira") == {"status": "failed"}
    assert _call(service, {"mode": "text", "label": "인증번호"}, session="other") == {"status": "failed"}
    assert _call(service, {"mode": "text", "label": "인증번호"}, delivery_id="other") == {"status": "failed"}
    assert _call(service, {"mode": "text", "label": "인증번호"}, live=lambda: False) == {"status": "failed"}
    assert _call(service, {"mode": "text", "label": "x" * 81}) == {"status": "failed"}
    assert _call(service, {"mode": "voice", "label": "인증번호"}) == {"status": "failed"}
    assert _call(service, {"mode": "text", "label": "인증번호", "value": "1"}) == {"status": "failed"}
    assert snapshots.calls == []
    snapshots.result = None
    assert _call(service, {"mode": "text", "label": "인증번호"}) == {"status": "failed"}
    assert snapshots.calls == [("http://127.0.0.1:9", True)] and service.secure_inputs.list("topic_1") == []
    no_url = json.loads(secure_input_tool.handle(service, "atlas", "sess", {"mode": "keypad", "label": "결제"},
                                                 binding=TOOL_BINDING, delivery_id="delivery", live=lambda: True,
                                                 cdp_url_for=lambda _p: None))
    assert no_url == {"status": "failed"}


def test_tool_waits_for_entry_and_returns_only_status_and_length(snapshots):
    service = _service(Clock())
    thread, box = _start(service, {"mode": "text", "label": " 네이버 2단계 인증번호 "})
    [item] = _pending(service)
    assert item["label"] == "네이버 2단계 인증번호" and item["mode"] == "text" and item["origin"] == "https://example.com"
    request = service.secure_inputs.claim(item["id"])
    service.secure_inputs.finish(request, ENTERED, len(SECRET))
    thread.join(5)
    assert box["result"] == {"status": "entered", "length": 6}


def test_tool_cancelled_and_expired(snapshots):
    clock = Clock()
    service = _service(clock, "기존 숫자판 카드 사용")
    thread, box = _start(service, {"mode": "keypad", "label": "결제 비밀번호"})
    [item] = _pending(service)
    assert snapshots.calls[-1][1] is False  # keypad는 초점 요소를 기억하지 않는다
    assert service.secure_inputs.cancel(item["id"]) is True
    thread.join(5)
    assert box["result"] == {"status": "cancelled"}

    service = _service(clock)
    thread, box = _start(service, {"mode": "text", "label": "인증번호"})
    _pending(service)
    clock.now += 301
    thread.join(5)
    assert box["result"] == {"status": "expired"} and service.secure_inputs.list("topic_1") == []


def test_tool_new_request_closes_previous_wait_of_same_session(snapshots):
    service = _service(Clock())
    first, first_box = _start(service, {"mode": "text", "label": "첫 요청"})
    [old] = _pending(service)
    second, second_box = _start(service, {"mode": "text", "label": "새 요청"})
    first.join(5)
    assert first_box["result"] == {"status": "cancelled"}
    [new] = _pending(service)
    assert new["id"] != old["id"] and new["label"] == "새 요청"
    service.secure_inputs.cancel(new["id"])
    second.join(5)


def test_tool_handler_identity_matches_head_tool(monkeypatch):
    ctx = SimpleNamespace(profile_name="atlas")
    seen = []
    confirmed = '{"status":"entered","length":1}'
    handler = secure_input_tool.make_handler(ctx, lambda: "atlas", lambda p, s, a: seen.append((p, s, a)) or confirmed)
    assert handler({"mode": "text", "label": "x"}) == '{"status":"failed"}'  # session_id 없음
    assert handler({"mode": "text", "label": "x", "tool_id": "extra"}, session_id="s") == '{"status":"failed"}'
    assert handler({"mode": "text", "label": "x" * 80 + " "}, session_id="s") == '{"status":"failed"}'
    with monkeypatch.context() as patch:
        patch.setattr(secure_input_tool.os, "getpid", lambda: -1)
        assert handler({"mode": "text", "label": "x"}, session_id="s") == '{"status":"failed"}'
    assert handler({"mode": "text", "label": "x"}, session_id="s") == confirmed
    ctx.profile_name = "mira"
    assert handler({"mode": "text", "label": "x"}, session_id="s") == '{"status":"failed"}'
    assert seen == [("atlas", "s", {"mode": "text", "label": "x"})]
    assert secure_input_tool.TOOL_SCHEMA["parameters"]["additionalProperties"] is False
    # picture는 계속 서버만 정한다. screen은 별도 격리 작업에 한해 요청할 수 있다.
    assert secure_input_tool.TOOL_SCHEMA["parameters"]["properties"]["mode"]["enum"] == ["text", "keypad", "wait", "screen"]
    assert set(secure_input_tool.TOOL_SCHEMA["parameters"]["properties"]) == {"mode", "label", "show"}


# -- 툴셋을 헤드에 따라 켜기 -------------------------------------------------------------------------------------------
@async_test
async def test_follow_head_turns_toolset_on_for_head_and_off_for_previous():
    calls = []
    states = {"atlas": False, "mira": True}

    async def toolsets(profile):
        return [Toolset("hejo_secure_input", True, states[profile]), Toolset("web", True, True)]

    service = SimpleNamespace(_toolsets=toolsets,
                              admin=SimpleNamespace(set_toolset=lambda p, n, e: calls.append((p, n, e))))
    await secure_input_tool.follow_head(service, "mira", "atlas")
    assert calls == [("atlas", "hejo_secure_input", True), ("mira", "hejo_secure_input", False)]
    calls.clear()
    states["atlas"] = True
    await secure_input_tool.follow_head(service, None, "atlas")
    assert calls == []


@async_test
async def test_head_assignment_moves_secure_input_toolset(hermes_home):
    async with make_env(hermes_home) as env:
        env.fake.toolset_configured.update({"hejo_head": True, "hejo_secure_input": True})
        revision = (await env.ok(await env.get("/head")))["revision"]
        head = await env.ok(await env.put("/head", {"profile": "atlas", "revision": revision}))
        assert {"hejo_head", "hejo_secure_input"} <= env.fake.profile_toolsets["atlas"]
        await env.ok(await env.put("/head", {"profile": "mira", "revision": head["revision"]}))
        assert "hejo_secure_input" in env.fake.profile_toolsets["mira"]
        assert "hejo_secure_input" not in env.fake.profile_toolsets["atlas"]


# -- API ---------------------------------------------------------------------------------------------------------
def _seed_request(env, mode="text", target="P1", topic="topic_1", profile="atlas"):
    env.runtime.service.head.scope.assign("atlas", "")
    session = f"sess_{topic}_{profile}_{len(env.runtime.service.secure_inputs._items)}"
    return env.runtime.service.secure_inputs.create(profile=profile, session=session, topic_id=topic, mode=mode,
                                                    label="인증번호", focus=_focus(target=target), live=lambda: True)


@async_test
async def test_api_list_filters_head_topic_and_rejects_query(hermes_home):
    async with make_env(hermes_home) as env:
        assert (await env.ok(await env.get("/topics/topic_1/secure-inputs"))) == {"items": []}
        request = _seed_request(env)
        _seed_request(env, topic="topic_2")
        _seed_request(env, profile="mira")  # 헤드가 아닌 프로필이 만든 요청은 나오지 않는다
        response = await env.get("/topics/topic_1/secure-inputs")
        assert response.headers["cache-control"] == "no-store"
        assert response.json() == {"items": [request.item()]}
        bad = await env.get("/topics/topic_1/secure-inputs", all="1")
        assert bad.status_code == 400 and bad.json()["error"]["code"] == "invalid_request"


@pytest.mark.parametrize("mode, value", [
    ("text", "12\n34"), ("text", ""), ("text", "x" * 65), ("text", 123456), ("text", "a\tb"),
    ("keypad", "12a4"), ("keypad", "1" * 13), ("keypad", ""), ("keypad", " 1234"),
])
@async_test
async def test_api_submit_rejects_bad_value_without_closing(hermes_home, mode, value):
    async with make_env(hermes_home) as env:
        request = _seed_request(env, mode=mode)
        response = await env.post(f"/secure-inputs/{request.id}", {"value": value})
        assert response.status_code == 400 and response.json()["error"]["code"] == "invalid_request"
        assert response.headers["cache-control"] == "no-store"
        if isinstance(value, str) and value:
            assert value not in response.text
        assert request.state == WAITING


@async_test
async def test_api_submit_body_query_and_not_found(hermes_home):
    async with make_env(hermes_home) as env:
        request = _seed_request(env)
        for body in ({"value": SECRET, "extra": 1}, {}, [SECRET]):
            response = await env.post(f"/secure-inputs/{request.id}", body)
            assert response.status_code == 400, body
        response = await env.request("POST", f"/secure-inputs/{request.id}", body={"value": SECRET}, query={"x": "1"})
        assert response.status_code == 400
        missing = await env.post("/secure-inputs/sin_nope", {"value": SECRET})
        assert missing.status_code == 404 and missing.json()["error"]["code"] == "secure_input_not_found"
        assert request.state == WAITING
        cancel_missing = await env.post("/secure-inputs/sin_nope/cancel", {})
        assert cancel_missing.status_code == 404
        assert (await env.post(f"/secure-inputs/{request.id}/cancel", {"x": 1})).status_code == 400


@asynccontextmanager
async def _running_head(env, message="기존 문자 카드 사용"):
    service = env.runtime.service
    service.head.scope.assign("atlas", "")
    _, topic = await new_topic(env, lead="mira")
    gate = Gate()
    env.fake.script("atlas", Wait(gate), Complete(text="종료"))
    count = len(env.fake.calls_of("run_turn"))
    try:
        await send(env, topic, message, ["atlas"])
        await wait_for(lambda: len(env.fake.calls_of("run_turn")) > count)
        turn = env.fake.calls_of("run_turn")[-1]
        yield topic, turn["session"], turn["delivery_id"], gate
    finally:
        gate.open()


@pytest.mark.parametrize("change", ["reassign", "complete", "disconnect", "error"])
@async_test
async def test_pending_call_loses_authority(hermes_home, monkeypatch, snapshots, change):
    async def forbidden(*args, **kwargs):
        pytest.fail("끝난 요청의 브라우저 입력")

    monkeypatch.setattr(browser_cdp, "insert_text", forbidden)
    async with make_env(hermes_home) as env, _running_head(env) as (topic, session, delivery, gate):
        service = env.runtime.service
        connected = threading.Event()
        connected.set()

        def live():
            if not connected.is_set() and change == "error":
                raise ConnectionError()
            return connected.is_set()

        thread, box = _start(service, {"mode": "text", "label": "인증"}, session=session, delivery_id=delivery, live=live)
        [item] = await asyncio.to_thread(_pending, service, topic)
        if change == "reassign":
            service.head.scope.assign("mira", "")
            service.head.scope.assign("atlas", "")
            assert (await env.ok(await env.get(f"/topics/{topic}/secure-inputs")))["items"] == []
        elif change == "complete":
            gate.open()
            await env.idle()
        else:
            connected.clear()
            await asyncio.to_thread(thread.join, 3)
            assert not thread.is_alive()  # 목록이나 제출 없이도 대기를 닫는다.
        assert (await env.post(f"/secure-inputs/{item['id']}", {"value": SECRET_TEXT})).status_code == 404
        await asyncio.to_thread(thread.join, 3)
        assert box["result"] == {"status": "failed"}


@async_test
async def test_wrong_topic_delivery_never_reads_browser(hermes_home, snapshots):
    async with make_env(hermes_home) as env, _running_head(env) as first, _running_head(env) as second:
        service = env.runtime.service
        result = _call(service, {"mode": "text", "label": "인증"}, session=first[1], delivery_id=second[2])
        assert result == {"status": "failed"} and snapshots.calls == []
        assert service.secure_inputs.list(first[0]) == service.secure_inputs.list(second[0]) == []


@async_test
async def test_api_end_to_end_with_tool_entered_and_value_nowhere(hermes_home, monkeypatch, snapshots, caplog):
    caplog.set_level(logging.DEBUG)
    inserted = []

    async def fake_insert(focus, value, *, live):
        assert live()
        inserted.append((focus.target_id, value))
        return "entered"

    monkeypatch.setattr(browser_cdp, "insert_text", fake_insert)
    async with make_env(hermes_home) as env, _running_head(env) as (topic, session, delivery, _):
        service = env.runtime.service
        service.secure_inputs.poll_seconds = 0.01
        thread, box = _start(service, {"mode": "text", "label": "인증번호"}, session=session, delivery_id=delivery)
        await wait_for(lambda: bool(service.secure_inputs.list(topic)))
        [item] = (await env.ok(await env.get(f"/topics/{topic}/secure-inputs")))["items"]
        response = await env.post(f"/secure-inputs/{item['id']}", {"value": SECRET_TEXT})
        assert response.status_code == 200 and response.json() == {"state": "entered"}
        assert response.headers["cache-control"] == "no-store"
        await asyncio.to_thread(thread.join, 5)
        assert box["result"] == {"status": "entered", "length": len(SECRET_TEXT)}
        assert inserted == [("P1", SECRET_TEXT)]
        again = await env.post(f"/secure-inputs/{item['id']}", {"value": SECRET_TEXT})
        assert again.status_code == 404
        assert (await env.ok(await env.get(f"/topics/{topic}/secure-inputs"))) == {"items": []}
        for text in (response.text, again.text, json.dumps(box["result"]), caplog.text):
            assert SECRET_TEXT not in text


@async_test
async def test_only_one_submit_can_enter_while_cdp_is_busy(hermes_home, monkeypatch):
    entered, release = asyncio.Event(), asyncio.Event()
    writes = []

    async def insert(focus, value, *, live):
        assert live()
        writes.append(value)
        entered.set()
        await release.wait()
        return "entered"

    monkeypatch.setattr(browser_cdp, "insert_text", insert)
    async with make_env(hermes_home) as env:
        request = _seed_request(env)
        path = f"/secure-inputs/{request.id}"
        first = asyncio.create_task(env.post(path, {"value": SECRET_TEXT}))
        try:
            await asyncio.wait_for(entered.wait(), 2)
            assert (await env.post(path, {"value": SECRET})).status_code == 404
            assert (await env.post(path + "/cancel", {})).status_code == 404
        finally:
            release.set()
        assert (await first).status_code == 200
        assert writes == [SECRET_TEXT]


@pytest.mark.parametrize("outcome", ["unconfirmed", "connection_error", True, 1, None, "unexpected"])
@async_test
async def test_unverified_result_never_claims_success_or_reopens_card(hermes_home, monkeypatch, caplog, outcome):
    writes = []

    async def insert(_focus, value, *, live):
        assert live()
        writes.append(value)
        if outcome == "connection_error":
            raise ConnectionError(value)
        return outcome

    monkeypatch.setattr(browser_cdp, "insert_text", insert)
    async with make_env(hermes_home) as env:
        card = _seed_request(env)
        path = f"/secure-inputs/{card.id}"
        response = await env.post(path, {"value": SECRET_TEXT})
        assert response.status_code == 409 and response.json()["error"]["code"] == "secure_input_unconfirmed"
        assert response.headers["cache-control"] == "no-store"
        assert card.done.is_set() and card.result() == {"status": "unconfirmed"}
        assert card.focus is None and card.length is None
        assert (await env.post(path, {"value": SECRET_TEXT})).status_code == 404
        assert writes == [SECRET_TEXT]
        assert SECRET_TEXT not in response.text + caplog.text


@async_test
async def test_cancelled_http_task_closes_busy_card_as_unconfirmed(hermes_home, monkeypatch):
    started = asyncio.Event()

    async def pending(_focus, _value, *, live):
        assert live()
        started.set()
        await asyncio.Future()

    monkeypatch.setattr(browser_cdp, "press_keypad", pending)
    async with make_env(hermes_home) as env:
        card = _seed_request(env, mode="keypad")
        path = f"/secure-inputs/{card.id}"
        task = asyncio.create_task(env.post(path, {"value": SECRET}))
        await asyncio.wait_for(started.wait(), 2)
        task.cancel()
        with pytest.raises(asyncio.CancelledError):
            await task
        assert card.done.is_set() and card.result() == {"status": "unconfirmed"}
        assert (await env.post(path, {"value": SECRET})).status_code == 404


@async_test
async def test_lost_waiter_during_browser_call_wins_over_late_acknowledgement(hermes_home, monkeypatch):
    checks = []
    async with make_env(hermes_home) as env:
        store = env.runtime.service.secure_inputs
        card = _seed_request(env)

        async def insert(_focus, _value, *, live):
            checks.append(live())
            checks.append(store.abandon(card))
            checks.append(live())
            return "entered"

        monkeypatch.setattr(browser_cdp, "insert_text", insert)
        response = await env.post(f"/secure-inputs/{card.id}", {"value": SECRET_TEXT})
        assert checks == [True, {"status": "unconfirmed"}, False]
        assert response.status_code == 409 and response.json()["error"]["code"] == "secure_input_unconfirmed"
        assert card.result() == {"status": "unconfirmed"}


@pytest.mark.parametrize("error", [False, True])
def test_revoked_after_claim_is_not_authorized_to_send(error):
    active = True

    def live():
        if not active and error:
            raise ConnectionError
        return active

    store = SecureInputs()
    card = store.create(profile="atlas", session="a", topic_id="t", mode="text", label="인증", focus=_focus(), live=live)
    assert store.claim(card.id) is card and store.can_send(card)
    active = False
    assert not store.can_send(card)


def test_disconnected_between_validation_and_claim_closes_only_that_card():
    store = SecureInputs()
    connected = threading.Event()
    connected.set()
    args = dict(profile="atlas", topic_id="t", mode="text", label="인증", focus=_focus())
    first = store.create(**args, session="a", live=connected.is_set)
    other = store.create(**args, session="b", live=lambda: True)
    assert store.get(first.id) is first
    connected.clear()
    assert store.claim(first.id) is None and first.result() == {"status": "failed"}
    assert store.list("t") == [other.item()]


@async_test
async def test_api_stale_and_keypad_not_found_close_request_as_failed(hermes_home, monkeypatch, caplog):
    caplog.set_level(logging.DEBUG)

    async def fake_insert(focus, value, *, live):
        return "stale"

    async def fake_keypad(focus, digits, *, live):
        return "keypad_not_found"

    monkeypatch.setattr(browser_cdp, "insert_text", fake_insert)
    monkeypatch.setattr(browser_cdp, "press_keypad", fake_keypad)
    async with make_env(hermes_home) as env:
        text = _seed_request(env)
        response = await env.post(f"/secure-inputs/{text.id}", {"value": SECRET_TEXT})
        assert response.status_code == 409 and response.json()["error"]["code"] == "secure_input_stale"
        assert text.result() == {"status": "failed"} and text.done.is_set()
        keypad = _seed_request(env, mode="keypad")
        response2 = await env.post(f"/secure-inputs/{keypad.id}", {"value": SECRET})
        assert response2.status_code == 409 and response2.json()["error"]["code"] == "keypad_not_found"
        assert keypad.result() == {"status": "failed"}
        for body in (response.text, response2.text, caplog.text):
            assert SECRET_TEXT not in body and SECRET not in body


@async_test
async def test_api_keypad_entered_and_cancel(hermes_home, monkeypatch):
    pressed = []

    async def fake_keypad(focus, digits, *, live):
        assert live()
        pressed.append(digits)
        return "entered"

    monkeypatch.setattr(browser_cdp, "press_keypad", fake_keypad)
    async with make_env(hermes_home) as env:
        keypad = _seed_request(env, mode="keypad")
        assert (await env.ok(await env.post(f"/secure-inputs/{keypad.id}", {"value": SECRET}))) == {"state": "entered"}
        assert pressed == [SECRET] and keypad.result() == {"status": "entered", "length": 6}
        other = _seed_request(env)
        response = await env.post(f"/secure-inputs/{other.id}/cancel", {})
        assert response.status_code == 200 and response.json() == {"state": "cancelled"}
        assert response.headers["cache-control"] == "no-store"
        assert other.result() == {"status": "cancelled"}
        assert (await env.post(f"/secure-inputs/{other.id}/cancel", {})).status_code == 404


def test_expired_request_is_not_found_for_api_and_tool_gets_expired():
    clock = Clock()
    store = SecureInputs(clock, poll_seconds=0.01)
    request = store.create(profile="atlas", session="s", topic_id="t", mode="text", label="x", focus=_focus(), live=lambda: True)
    clock.now += 300
    assert store.get(request.id) is None and store.claim(request.id) is None
    assert store.wait(request) == {"status": "expired"}


def test_busy_request_waits_past_expiry_then_rejects_late_success():
    clock = Clock()
    store = SecureInputs(clock, poll_seconds=0.01)
    request = store.create(profile="atlas", session="s", topic_id="t", mode="text", label="x", focus=_focus(), live=lambda: True)
    assert store.claim(request.id) is request
    clock.now += 301
    timer = threading.Timer(0.05, lambda: store.finish(request, ENTERED, 4))
    timer.start()
    assert store.wait(request) == {"status": "entered", "length": 4}  # 만료 직전 시작한 입력은 결과를 기다린다
    stuck = store.create(profile="atlas", session="s2", topic_id="t", mode="text", label="x", focus=_focus(), live=lambda: True)
    store.claim(stuck.id)
    clock.now += 301
    ticker = threading.Timer(0.05, lambda: setattr(clock, "now", clock.now + 30))
    ticker.start()
    assert store.wait(stuck) == {"status": "unconfirmed"}
    assert not store.can_send(stuck)
    assert store.finish(stuck, ENTERED, 4) == UNCONFIRMED
    assert stuck.result() == {"status": "unconfirmed"} and stuck.length is None


# == 통합 인증(83~89차): 그림 숫자판·대기 카드·사진 보호 =================================================================
# 합성 표식. 실제 값·그림이 아니며, 어디에도 남지 않아야 한다(AC-UA-19).
KEY_MARK = "synthetic-key-png"
IMAGE_MARK = b"synthetic-qr-image"
URL = "http://127.0.0.1:9"


def _keys(prefix="a"):
    import base64
    import secrets

    return [{"id": secrets.token_hex(16), "row": i // 3 if i < 9 else 3, "column": i % 3 if i < 9 else 1,
             "png": base64.b64encode(f"{KEY_MARK}-{prefix}-{i}".encode()).decode()} for i in range(10)]


class _Picture:
    def __init__(self, keys):
        self.keys = keys
        self.calls = 0

    def public_keys(self):
        self.calls += 1
        return [dict(k) for k in self.keys]


def _picture_focus(keys=None, target="P1", loader="L1"):
    """그림 숫자판을 고정한 Focus 대역(CDP 갈래의 `Focus.picture`)."""
    return SimpleNamespace(cdp_url=URL, target_id=target, ws_url=f"ws://127.0.0.1:9/devtools/page/{target}",
                           origin="https://pay.example.com", node=None, top_origin="https://example.com",
                           documents=(SimpleNamespace(frame_id=target, loader_id=loader, origin="https://example.com"),),
                           keys=(), picture=_Picture(keys or _keys()))


class _Watch:
    """auth_watch.Watch 대역(불변, 값 없음)."""

    def __init__(self, target="P1", loader="L1", show=None):
        self.cdp_url, self.target_id, self.loader_id, self.show = URL, target, loader, show


@pytest.fixture
def watches(monkeypatch):
    """WATCH 갈래 `head/auth_watch.py`의 고정 인터페이스 대역. 호출을 적고 결과를 바꿀 수 있다."""
    import sys
    import types

    import hejo_app.head as head_pkg

    state = SimpleNamespace(watch=_Watch(), snapshots=[], changed=False, captures=0, image=IMAGE_MARK,
                            documents=frozenset(), opened=[])
    fake = types.ModuleType("hejo_app.head.auth_watch")

    async def snapshot(cdp_url, *, binding, show=None, timeout=10.0):
        state.snapshots.append((cdp_url, binding, show))
        if state.watch is not None:
            state.watch.show = show
        return state.watch

    async def changed(watch, *, timeout=4.0):
        if isinstance(state.changed, Exception):
            raise state.changed
        return state.changed

    async def open_documents(cdp_url, *, timeout=4.0):
        state.opened.append(cdp_url)
        return state.documents

    async def capture(watch, *, timeout=4.0):
        state.captures += 1
        hook = getattr(state, "during_capture", None)
        if hook is not None:
            hook()
        image = state.image
        return None if image is None else image + b"-%d" % state.captures

    fake.snapshot, fake.changed, fake.open_documents, fake.capture = snapshot, changed, open_documents, capture
    fake.origin = lambda watch: "https://example.com"
    monkeypatch.setitem(sys.modules, "hejo_app.head.auth_watch", fake)
    monkeypatch.setattr(head_pkg, "auth_watch", fake, raising=False)
    return state


def _card(env, mode, *, live=lambda: True, image=False, keys=None, target="P1", loader="L1", profile="atlas",
          topic="topic_1"):
    env.runtime.service.head.scope.assign("atlas", "")
    store = env.runtime.service.secure_inputs
    session = f"sess_{mode}_{len(store._items)}_{target}"
    common = dict(profile=profile, session=session, topic_id=topic, live=live, document=(URL, target, loader))
    if mode == "wait":
        return store.create(mode="wait", label="휴대폰 앱에서 로그인 승인", watch=_Watch(target, loader),
                            origin="https://example.com", image=image, **common)
    if mode == "picture":
        return store.create(mode="picture", label="결제 비밀번호", focus=_picture_focus(target=target, loader=loader),
                            keys=keys or _keys(), **common)
    return store.create(mode=mode, label="인증번호", focus=_focus(target=target), **common)


@pytest.fixture
def no_browser(monkeypatch):
    """브라우저 전달 함수가 불리면 기록한다(입력 0회 확인)."""
    calls = []

    async def record(*args, **kwargs):
        calls.append(args)
        return "entered"

    for name in ("insert_text", "press_keypad"):
        monkeypatch.setattr(browser_cdp, name, record)
    monkeypatch.setattr(browser_cdp, "press_picture", record, raising=False)
    return calls


# -- 저장소: 모드·목록 항목·종료 ----------------------------------------------------------------------------------
def test_store_items_for_picture_and_wait_and_fixed_keys():
    from hejo_app.head.secure_input import DONE

    store = SecureInputs(Clock())
    keys = _keys()
    picture = store.create(profile="h", session="p", topic_id="t", mode="picture", label="결제", live=lambda: True,
                           focus=_picture_focus(keys), keys=keys)
    plain = store.create(profile="h", session="w", topic_id="t", mode="wait", label="승인", watch=_Watch(),
                         origin="https://example.com", live=lambda: True)
    shown = store.create(profile="h", session="q", topic_id="t", mode="wait", label="QR", watch=_Watch(show="#qr"),
                         origin="https://example.com", image=True, live=lambda: True)
    items = store.list("t")
    assert [set(i) for i in items] == [{"id", "mode", "label", "origin", "expires"}] * 2 + [
        {"id", "mode", "label", "origin", "expires", "image"}]
    assert [i["mode"] for i in items] == ["picture", "wait", "wait"] and items[2]["image"] is True
    assert items[0]["origin"] == "https://pay.example.com" and KEY_MARK not in json.dumps(items)
    assert store.picture_keys(picture) == keys and store.picture_keys(plain) is None
    keys[0]["id"] = "changed"  # 발급 뒤 바깥 목록이 바뀌어도 카드의 키는 그대로다
    assert store.picture_keys(picture)[0]["id"] != "changed"
    with pytest.raises(ValueError):
        store.finish(plain, ENTERED, 1)
    with pytest.raises(ValueError):
        store.finish(picture, DONE)
    assert store.claim(plain.id) is plain and store.finish(plain, DONE) == DONE
    assert plain.result() == {"status": "done"} and plain.watch is None
    assert store.cancel(picture.id) and picture.keys is None and picture.focus is None
    assert store.cancel(shown.id) and shown.watch is None


@pytest.mark.parametrize("args", [
    dict(mode="wait", focus=_focus(), watch=_Watch(), origin="https://example.com"),
    dict(mode="wait", watch=_Watch()),
    dict(mode="wait", watch=None, origin="https://example.com"),
    dict(mode="picture", focus=_focus()),
    dict(mode="text", focus=_focus(), keys=_keys()),
    dict(mode="text", focus=_focus(), watch=_Watch()),
    dict(mode="keypad", focus=_focus(), image=True),
    dict(mode="voice", focus=_focus()),
])
def test_store_refuses_inconsistent_cards(args):
    store = SecureInputs(Clock())
    before = store._generation
    assert store.create(profile="h", session="s", topic_id="t", label="x", live=lambda: True, **args) is None
    assert store.list("t") == [] and store._generation == before


def test_wait_card_closes_done_on_page_change_and_ignores_cdp_errors():
    clock = Clock()
    seen = []
    answers = iter([RuntimeError("cdp"), False, True])

    def changed(watch):
        seen.append(watch)
        answer = next(answers)
        if isinstance(answer, Exception):
            raise answer
        return answer

    store = SecureInputs(clock, poll_seconds=0.01, changed=changed)
    watch = _Watch()
    card = store.create(profile="h", session="s", topic_id="t", mode="wait", label="승인", watch=watch,
                        origin="https://example.com", live=lambda: True)
    assert store.wait(card) == {"status": "done"}
    assert seen == [watch] * 3 and card.watch is None and store.list("t") == []


def test_wait_card_change_never_overrides_cancel_or_expiry():
    clock = Clock()
    store = SecureInputs(clock, poll_seconds=0.01, changed=lambda watch: True)
    card = store.create(profile="h", session="s", topic_id="t", mode="wait", label="승인", watch=_Watch(),
                        origin="https://example.com", live=lambda: True)
    assert store.cancel(card.id)
    assert store.wait(card) == {"status": "cancelled"}
    late = store.create(profile="h", session="s", topic_id="t", mode="wait", label="승인", watch=_Watch(),
                        origin="https://example.com", live=lambda: True)
    clock.now += 300
    assert store.wait(late) == {"status": "expired"}


# -- 도구: 대기·그림 숫자판 ----------------------------------------------------------------------------------------
@pytest.mark.parametrize("args", [
    {"mode": "text", "label": "인증", "show": "#qr"}, {"mode": "keypad", "label": "결제", "show": "#qr"},
    {"mode": "wait", "label": "승인", "show": ""}, {"mode": "wait", "label": "승인", "show": "x" * 201},
    {"mode": "wait", "label": "승인", "show": 1}, {"mode": "wait", "label": "승인", "show": "#a\n#b"},
    {"mode": "wait", "label": "승인", "target": "P1"}, {"mode": "picture", "label": "결제"},
])
def test_tool_rejects_show_outside_wait_and_other_arguments(snapshots, watches, args):
    service = _service(Clock())
    assert _call(service, args) == {"status": "failed"}
    assert snapshots.calls == [] and watches.snapshots == [] and service.secure_inputs.list("topic_1") == []


@pytest.mark.parametrize("show", [None, "#qr"])
def test_tool_wait_mode_watches_tab_and_returns_done(snapshots, watches, show):
    service = _service(Clock())
    args = {"mode": "wait", "label": "휴대폰 앱에서 로그인 승인"} | ({"show": show} if show else {})
    thread, box = _start(service, args)
    [item] = _pending(service)
    assert snapshots.calls == []  # 대기 카드는 입력 대상을 고정하지 않는다
    assert watches.snapshots == [(URL, TOOL_BINDING, show)]
    assert item["mode"] == "wait" and item["origin"] == "https://example.com"
    assert item.get("image") is (True if show else None)
    request = service.secure_inputs.claim(item["id"])
    from hejo_app.head.secure_input import DONE
    assert service.secure_inputs.finish(request, DONE) == DONE
    thread.join(5)
    assert box["result"] == {"status": "done"}


def test_tool_wait_mode_page_change_finishes_done(snapshots, watches):
    service = _service(Clock())
    thread, box = _start(service, {"mode": "wait", "label": "승인"})
    _pending(service)
    watches.changed = True
    thread.join(5)
    assert box["result"] == {"status": "done"} and service.secure_inputs.list("topic_1") == []


def test_tool_wait_without_unique_show_element_has_no_card(snapshots, watches):
    service = _service(Clock())
    watches.watch = None
    assert _call(service, {"mode": "wait", "label": "QR", "show": "#qr"}) == {"status": "failed"}
    assert service.secure_inputs.list("topic_1") == [] and service.secure_inputs._generation == 0


def test_tool_keypad_request_becomes_picture_card(monkeypatch):
    service = _service(Clock(), "기존 숫자판 카드 사용")
    focus = _picture_focus()
    seen = []

    async def snapshot(url, *, binding, element=True, timeout=4.0):
        seen.append(element)
        return focus

    monkeypatch.setattr(browser_cdp, "focus_snapshot", snapshot)
    thread, box = _start(service, {"mode": "keypad", "label": "결제 비밀번호"})
    [item] = _pending(service)
    assert seen == [False] and item["mode"] == "picture" and "image" not in item
    request = service.secure_inputs.get(item["id"])
    assert service.secure_inputs.picture_keys(request) == focus.picture.keys and focus.picture.calls == 1
    claimed = service.secure_inputs.claim(item["id"])
    service.secure_inputs.finish(claimed, ENTERED, 6)
    thread.join(5)
    assert box["result"] == {"status": "entered", "length": 6}


@pytest.mark.parametrize("damage", ["count", "duplicate", "field", "id", "type"])
def test_tool_refuses_malformed_picture_keys(monkeypatch, damage):
    service = _service(Clock(), "기존 숫자판 카드 사용")
    keys = _keys()
    if damage == "count":
        keys = keys[:9]
    elif damage == "duplicate":
        keys[1]["id"] = keys[0]["id"]
    elif damage == "field":
        keys[0]["x"] = 1
    elif damage == "id":
        keys[0]["id"] = keys[0]["id"].upper()
    else:
        keys[0]["row"] = "0"
    focus = _picture_focus(keys)

    async def snapshot(url, *, binding, element=True, timeout=4.0):
        return focus

    monkeypatch.setattr(browser_cdp, "focus_snapshot", snapshot)
    assert _call(service, {"mode": "keypad", "label": "결제"}) == {"status": "failed"}
    assert service.secure_inputs.list("topic_1") == []


def test_text_request_never_becomes_picture(monkeypatch):
    service = _service(Clock())

    focus = _picture_focus()

    async def snapshot(url, *, binding, element=True, timeout=4.0):
        return focus

    monkeypatch.setattr(browser_cdp, "focus_snapshot", snapshot)
    thread, _box = _start(service, {"mode": "text", "label": "인증"})
    [item] = _pending(service)
    assert item["mode"] == "text" and focus.picture.calls == 0
    service.secure_inputs.cancel(item["id"])
    thread.join(5)


# -- API: 목록·제출·그림 조회 ---------------------------------------------------------------------------------------
@async_test
async def test_api_list_shows_new_modes_like_the_contract_example(hermes_home, watches):
    """AC83d: 구버전 호환을 위한 헤더 없이 목록에 picture·wait가 그대로 실린다. image는 show가 있는 wait에만."""
    async with make_env(hermes_home) as env:
        cards = [_card(env, "picture"), _card(env, "wait"), _card(env, "wait", image=True, target="P2")]
        response = await env.get("/topics/topic_1/secure-inputs")
        assert response.headers["cache-control"] == "no-store"
        items = response.json()["items"]
        assert items == [c.item() for c in cards]
        assert [sorted(i) for i in items] == [sorted(["id", "mode", "label", "origin", "expires"])] * 2 + [
            sorted(["id", "mode", "label", "origin", "expires", "image"])]
        assert KEY_MARK not in response.text


_BAD_BODIES = {
    "text": [{"keys": ["0" * 32] * 6}, {"action": "done"}, {"value": "x", "action": "done"}],
    "keypad": [{"keys": ["0" * 32] * 6}, {"action": "done"}, {"value": 123456}],
    "picture": [{"value": "123456"}, {"action": "done"}, "five", "seven", "foreign", "coords", "ints", "string",
                "extra", "nested"],
    "wait": [{"value": "000000"}, {"keys": ["0" * 32] * 6}, {"action": "cancel"}, {"action": "done", "value": "x"},
             {"action": True}],
}


def _bad_body(card, body):
    ids = [k["id"] for k in card.keys] if card.keys else []
    return {
        "five": {"keys": ids[:5]}, "seven": {"keys": ids[:7]}, "foreign": {"keys": [k["id"] for k in _keys()][:6]},
        "coords": {"keys": [{"row": 0, "column": 0}] * 6}, "ints": {"keys": [1, 2, 3, 4, 5, 6]},
        "string": {"keys": "".join(ids[:6])}, "extra": {"keys": ids[:6], "value": "1"},
        "nested": {"keys": [ids[:6]]},
    }.get(body, body) if isinstance(body, str) else body


@pytest.mark.parametrize("mode", list(_BAD_BODIES))
@async_test
async def test_api_body_must_match_card_mode_before_claim(hermes_home, watches, no_browser, mode):
    """AC-UA-04: 모드와 맞지 않거나 형식이 틀린 본문은 선점 전 400이고 카드는 그대로 남는다."""
    async with make_env(hermes_home) as env:
        card = _card(env, mode)
        for body in _BAD_BODIES[mode]:
            body = _bad_body(card, body)
            response = await env.post(f"/secure-inputs/{card.id}", body)
            assert response.status_code == 400, body
            assert response.json()["error"]["code"] == "invalid_request"
            assert card.state == WAITING
            assert KEY_MARK not in response.text and all(k["id"] not in response.text for k in card.keys or ())
        assert (await env.ok(await env.get("/topics/topic_1/secure-inputs")))["items"] == [card.item()]
        assert no_browser == []


@async_test
async def test_api_picture_keys_with_repeats_are_pressed_once(hermes_home, monkeypatch):
    pressed = []

    async def press(focus, keys, *, live=None, timeout=8.0):
        assert live()
        pressed.append((focus, list(keys)))
        return "entered"

    monkeypatch.setattr(browser_cdp, "press_picture", press, raising=False)
    async with make_env(hermes_home) as env:
        card = _card(env, "picture")
        focus = card.focus
        ids = [k["id"] for k in card.keys]
        chosen = [ids[9], ids[0], ids[0], ids[6], ids[5], ids[3]]
        response = await env.post(f"/secure-inputs/{card.id}", {"keys": chosen})
        assert response.status_code == 200 and response.json() == {"state": "entered"}
        assert response.headers["cache-control"] == "no-store"
        assert pressed == [(focus, chosen)]
        assert card.result() == {"status": "entered", "length": 6} and card.keys is None
        assert (await env.post(f"/secure-inputs/{card.id}", {"keys": chosen})).status_code == 404


@pytest.mark.parametrize("outcome, code", [
    ("stale", "secure_input_stale"), ("unconfirmed", "secure_input_unconfirmed"), ("rejected", "secure_input_rejected"),
    ("keypad_not_found", "secure_input_unconfirmed"), ("error", "secure_input_unconfirmed"), (None, "secure_input_unconfirmed"),
])
@async_test
async def test_api_picture_outcome_mapping(hermes_home, monkeypatch, outcome, code):
    async def press(focus, keys, *, live=None, timeout=8.0):
        if outcome == "error":
            raise ConnectionError(" ".join(keys))
        return outcome

    monkeypatch.setattr(browser_cdp, "press_picture", press, raising=False)
    async with make_env(hermes_home) as env:
        card = _card(env, "picture")
        ids = [k["id"] for k in card.keys][:6]
        response = await env.post(f"/secure-inputs/{card.id}", {"keys": ids})
        assert response.status_code == 409 and response.json()["error"]["code"] == code
        assert card.result() == {"status": "failed" if outcome in ("stale", "rejected") else "unconfirmed"}
        assert all(i not in response.text for i in ids)


@async_test
async def test_api_wait_done_enters_nothing(hermes_home, watches, no_browser, snapshots):
    """AC-UA-01: 대기 카드의 완료 → 200 done, 도구 결과 done, 브라우저 입력 0회."""
    async with make_env(hermes_home) as env, _running_head(env) as (topic, session, delivery, _):
        service = env.runtime.service
        service.secure_inputs.poll_seconds = 0.01
        thread, box = _start(service, {"mode": "wait", "label": "휴대폰 앱에서 로그인 승인"}, session=session,
                             delivery_id=delivery)
        await wait_for(lambda: bool(service.secure_inputs.list(topic)))
        [item] = (await env.ok(await env.get(f"/topics/{topic}/secure-inputs")))["items"]
        response = await env.post(f"/secure-inputs/{item['id']}", {"action": "done"})
        assert response.status_code == 200 and response.json() == {"state": "done"}
        assert response.headers["cache-control"] == "no-store"
        await asyncio.to_thread(thread.join, 5)
        assert box["result"] == {"status": "done"}
        assert no_browser == [] and snapshots.calls == []
        assert (await env.post(f"/secure-inputs/{item['id']}", {"action": "done"})).status_code == 404


@pytest.mark.parametrize("end", ["cancel", "expire"])
@async_test
async def test_wait_cancel_and_expiry_enter_nothing(hermes_home, watches, no_browser, snapshots, end):
    """AC-UA-03: 대기 카드 취소는 cancelled, 300초 경과는 expired. 둘 다 브라우저 입력이 없다."""
    async with make_env(hermes_home) as env, _running_head(env) as (topic, session, delivery, _):
        service = env.runtime.service
        clock = Clock()
        service.secure_inputs._clock = clock
        service.secure_inputs.poll_seconds = 0.01
        thread, box = _start(service, {"mode": "wait", "label": "승인", "show": "#qr"}, session=session,
                             delivery_id=delivery)
        await wait_for(lambda: bool(service.secure_inputs.list(topic)))
        [item] = service.secure_inputs.list(topic)
        if end == "cancel":
            assert (await env.ok(await env.post(f"/secure-inputs/{item['id']}/cancel", {}))) == {"state": "cancelled"}
        else:
            clock.now += 300
        await asyncio.to_thread(thread.join, 5)
        assert box["result"] == {"status": "cancelled" if end == "cancel" else "expired"}
        assert no_browser == [] and watches.captures == 0
        assert (await env.get(f"/secure-inputs/{item['id']}/picture")).status_code == 404


@async_test
async def test_picture_closed_between_lookup_and_body_check_is_not_found(hermes_home, monkeypatch):
    from hejo_app import api

    async with make_env(hermes_home) as env:
        card = _card(env, "picture")
        body = {"keys": [key["id"] for key in card.keys][:6]}
        lookup = api._secure_pending

        def close_after_lookup(store, head, request_id):
            pending = lookup(store, head, request_id)
            assert pending is card and store.cancel(request_id)
            return pending

        monkeypatch.setattr(api, "_secure_pending", close_after_lookup)
        response = await env.post(f"/secure-inputs/{card.id}", body)
        assert response.status_code == 404
        assert response.json()["error"]["code"] == "secure_input_not_found"


@pytest.mark.parametrize("mode", ["text", "picture", "wait"])
@async_test
async def test_concurrent_submissions_enter_at_most_once(hermes_home, monkeypatch, watches, mode):
    """AC-UA-05·21(서버): 같은 카드에 여러 요청이 동시에 오면 하나만 200, 나머지는 404이고 브라우저 입력은 한 번이다."""
    started, release = asyncio.Event(), asyncio.Event()
    writes = []

    async def slow(focus, value, *, live=None, timeout=8.0):
        assert live()
        writes.append(value)
        started.set()
        await release.wait()
        return "entered"

    monkeypatch.setattr(browser_cdp, "insert_text", slow)
    monkeypatch.setattr(browser_cdp, "press_picture", slow, raising=False)
    async with make_env(hermes_home) as env:
        card = _card(env, mode)
        body = {"text": {"value": SECRET_TEXT}, "wait": {"action": "done"}}.get(mode) or {
            "keys": [k["id"] for k in card.keys][:6]}
        path = f"/secure-inputs/{card.id}"
        tasks = [asyncio.create_task(env.post(path, body)) for _ in range(5)]
        if mode != "wait":
            await asyncio.wait_for(started.wait(), 2)
            late = await env.post(path, body)  # 응답 유실 뒤 늦게 도착한 같은 요청
            assert late.status_code == 404
        release.set()
        responses = await asyncio.gather(*tasks)
        assert sorted(r.status_code for r in responses) == [200, 404, 404, 404, 404]
        assert all(r.json()["error"]["code"] == "secure_input_not_found" for r in responses if r.status_code == 404)
        assert len(writes) == (0 if mode == "wait" else 1)


@async_test
async def test_picture_route_gives_fixed_keys_only_while_waiting(hermes_home, watches):
    """AC-UA-07·AC83d: 그림 키는 대기 중인 현재 헤드의 카드에만, 재조회로 갱신하지 않는다."""
    async with make_env(hermes_home) as env:
        card = _card(env, "picture")
        keys = [dict(k) for k in card.keys]
        first = await env.get(f"/secure-inputs/{card.id}/picture")
        assert first.status_code == 200 and first.headers["cache-control"] == "no-store"
        assert first.json() == {"keys": keys}
        assert (await env.ok(await env.get(f"/secure-inputs/{card.id}/picture"))) == {"keys": keys}
        bad = await env.get(f"/secure-inputs/{card.id}/picture", x="1")
        assert bad.status_code == 400 and KEY_MARK not in bad.text


@async_test
async def test_picture_route_recaptures_wait_image_each_time(hermes_home, watches):
    import base64

    async with make_env(hermes_home) as env:
        card = _card(env, "wait", image=True)
        first = await env.ok(await env.get(f"/secure-inputs/{card.id}/picture"))
        second = await env.ok(await env.get(f"/secure-inputs/{card.id}/picture"))
        assert set(first) == {"image"} and base64.b64decode(first["image"]) == IMAGE_MARK + b"-1"
        assert base64.b64decode(second["image"]) == IMAGE_MARK + b"-2" and watches.captures == 2


async def _not_found_without_picture(env, request_id):
    response = await env.get(f"/secure-inputs/{request_id}/picture")
    assert response.status_code == 404 and response.json() == {"error": {
        "code": "secure_input_not_found", "message": "보안 입력 요청이 없거나 이미 끝났습니다.", "details": {}}}
    assert response.headers["cache-control"] == "no-store"
    return response


@pytest.mark.parametrize("case", ["unknown", "busy", "finished", "cancelled", "expired", "head_changed", "delivery_ended",
                                  "text", "keypad", "wait_plain", "capture_none", "closed_during_capture",
                                  "head_changed_during_capture", "oversize"])
@async_test
async def test_picture_route_refuses_everything_else(hermes_home, watches, case):
    """AC-UA-07: 서버 확인 중 하나라도 어긋나면 404이고 본문에 그림·키가 없다."""
    live = threading.Event()
    live.set()
    async with make_env(hermes_home) as env:
        store = env.runtime.service.secure_inputs
        mode = {"text": "text", "keypad": "keypad", "wait_plain": "wait", "busy": "picture", "finished": "picture",
                "cancelled": "picture", "expired": "picture", "head_changed": "picture",
                "delivery_ended": "picture"}.get(case, "wait")
        card = _card(env, mode, image=mode == "wait" and case != "wait_plain", live=live.is_set)
        request_id = "sin_unknown" if case == "unknown" else card.id
        if case == "busy":
            store.claim(card.id)
        elif case == "finished":
            store.finish(store.claim(card.id), ENTERED, 6)
        elif case == "cancelled":
            store.cancel(card.id)
        elif case == "expired":
            clock = Clock()
            clock.now = card.expires
            store._clock = clock
        elif case == "head_changed":
            env.runtime.service.head.scope.assign("mira", "")
        elif case == "delivery_ended":
            live.clear()
        elif case == "capture_none":
            watches.image = None
        elif case == "oversize":
            watches.image = b"x" * (512 * 1024)
        elif case == "closed_during_capture":
            watches.during_capture = lambda: store.cancel(card.id)
        elif case == "head_changed_during_capture":
            watches.during_capture = lambda: env.runtime.service.head.scope.assign("mira", "")
        response = await _not_found_without_picture(env, request_id)
        assert KEY_MARK not in response.text and b"synthetic" not in response.content


# -- 사진 보호 표식(설계 4.6) ----------------------------------------------------------------------------------------
class _Docs:
    def __init__(self, documents=frozenset()):
        self.documents = documents
        self.calls = 0
        self.hook = None

    async def __call__(self, cdp_url):
        self.calls += 1
        if self.hook is not None:
            self.hook()
        return self.documents


def _photo_allowed(store, document, url=URL):
    ticket = asyncio.run(store.screen_ticket(url))
    return ticket is not None and store.screen_allowed(ticket, document)


def test_startup_marks_block_open_documents_until_they_change():
    """AC-UA-27(저장소): 처음 다루는 CDP 주소의 열린 문서는 모두 보호되고, 목록을 못 읽으면 전부 막는다."""
    docs = _Docs(None)
    store = SecureInputs(Clock(), open_documents=docs)
    fresh = (URL, "P3", "L3")
    assert asyncio.run(store.screen_ticket(URL)) is None and not store.screen_allowed(0, fresh)
    docs.documents = frozenset({("P1", "L1"), ("P2", "L2")})
    assert not _photo_allowed(store, (URL, "P1", "L1")) and not _photo_allowed(store, (URL, "P2", "L2"))
    assert _photo_allowed(store, fresh)
    docs.documents = frozenset({("P1", "L9"), ("P2", "L2")})  # P1이 다른 문서로 이동했다
    assert _photo_allowed(store, (URL, "P1", "L9")) and not _photo_allowed(store, (URL, "P2", "L2"))
    docs.documents = None  # 시작 표식을 만든 뒤 읽기 실패는 표식을 지우지 않는다
    assert not _photo_allowed(store, (URL, "P2", "L2")) and _photo_allowed(store, (URL, "P1", "L9"))
    assert not _photo_allowed(store, ("http://127.0.0.1:8", "P1", "L9"))  # 시작 표식이 없는 다른 주소
    docs.documents = frozenset({("P1", "L1"), "broken"})
    assert asyncio.run(store.screen_ticket("http://127.0.0.1:7")) is None


@pytest.mark.parametrize("mode, close", [
    (mode, close) for mode in ("text", "keypad", "picture", "wait")
    for close in ("done" if mode == "wait" else "entered", "cancel", "expire", "abandon", "delivery_end", "replaced")
])
def test_card_marks_survive_every_close_until_the_document_changes(mode, close):
    """AC-UA-10(저장소): 카드가 어떤 결과로 닫혀도 그 문서는 이동·탭 종료 전까지 사진으로 저장하지 않는다."""
    from hejo_app.head.secure_input import DONE

    clock = Clock()
    docs = _Docs(frozenset({("P1", "L1"), ("P2", "L2")}))
    store = SecureInputs(clock, open_documents=docs)
    assert asyncio.run(store.screen_ticket(URL)) is not None  # 시작 표식(이 시험의 두 문서)
    docs.documents = frozenset({("P1", "L5"), ("P2", "L6")})
    asyncio.run(store.screen_ticket(URL))  # 둘 다 이동해 시작 표식이 풀린 상태에서 시작
    live = threading.Event()
    live.set()
    args = dict(profile="h", session="s", topic_id="t", label="x", live=live.is_set, document=(URL, "P1", "L5"))
    if mode == "wait":
        card = store.create(mode="wait", watch=_Watch(), origin="https://example.com", **args)
    elif mode == "picture":
        card = store.create(mode="picture", focus=_picture_focus(), keys=_keys(), **args)
    else:
        card = store.create(mode=mode, focus=_focus(), **args)
    assert asyncio.run(store.screen_ticket(URL)) is None  # 대기 중인 카드가 있으면 찍지 않는다
    if close in ("entered", "done"):
        store.finish(store.claim(card.id), ENTERED if close == "entered" else DONE, 6 if close == "entered" else None)
    elif close == "cancel":
        store.cancel(card.id)
    elif close == "expire":
        clock.now += 300
    elif close == "abandon":
        store.abandon(card)
    elif close == "delivery_end":
        live.clear()
    else:
        store.create(mode="text", focus=_focus(), **dict(args, document=(URL, "P2", "L6"), live=lambda: True))
        store.cancel(next(iter(store._items)))
    store.list("t")
    assert not _photo_allowed(store, (URL, "P1", "L5"))
    assert _photo_allowed(store, (URL, "P2", "L6")) is (close != "replaced")  # 두 탭 연속 인증이면 둘 다 막힌다
    docs.documents = frozenset({("P1", "L7"), ("P2", "L6")})  # 인증한 문서가 이동했다
    assert _photo_allowed(store, (URL, "P1", "L7"))
    docs.documents = frozenset({("P2", "L6")})  # 탭이 닫혔다
    assert asyncio.run(store.screen_ticket(URL)) is not None


@pytest.mark.parametrize("event", ["issued", "issued_and_closed"])
def test_card_issued_between_ticket_and_save_discards_photo(event):
    """AC-UA-28(저장소): 표를 받은 뒤 카드가 발급되면(곧바로 닫혀도) 세대가 달라져 저장하지 않는다."""
    store = SecureInputs(Clock(), open_documents=_Docs(frozenset()))
    ticket = asyncio.run(store.screen_ticket(URL))
    card = store.create(profile="h", session="s", topic_id="t", mode="text", label="x", focus=_focus(target="P9"),
                        live=lambda: True, document=(URL, "P9", "L9"))
    if event == "issued_and_closed":
        store.cancel(card.id)
    assert not store.screen_allowed(ticket, (URL, "P1", "L1"))
    if event == "issued_and_closed":
        assert _photo_allowed(store, (URL, "P1", "L1"))


def test_card_created_while_reading_documents_keeps_its_mark():
    """시작 목록을 읽는 사이 카드가 생겨도(목록에는 그 문서가 없어도) 그 표식은 남는다."""
    docs = _Docs(frozenset())
    store = SecureInputs(Clock(), open_documents=docs)
    docs.hook = lambda: store.cancel(store.create(
        profile="h", session="s", topic_id="t", mode="text", label="x", focus=_focus(target="P2"),
        live=lambda: True, document=(URL, "P2", "L2")).id)
    ticket = asyncio.run(store.screen_ticket(URL))  # 이 목록(빈 목록)은 카드 발급 전에 읽은 것이다
    docs.hook = None
    assert ticket is not None and not store.screen_allowed(ticket, (URL, "P2", "L2"))
    assert store.screen_allowed(ticket, (URL, "P1", "L1"))


def test_old_document_stays_blocked_after_the_tab_moves():
    """이동 직전에 찍기 시작한 옛 문서의 사진은, 이동 뒤 받은 표로도(다른 경로가 목록을 새로 읽었어도) 저장하지 않는다."""
    docs = _Docs(frozenset({("P1", "L1")}))
    store = SecureInputs(Clock(), open_documents=docs)
    asyncio.run(store.screen_ticket(URL))  # P1/L1은 시작 표식
    docs.documents = frozenset({("P1", "L2")})  # 새로 고침·이동
    ticket = asyncio.run(store.screen_ticket(URL))
    assert store.screen_allowed(ticket, (URL, "P1", "L2"))
    assert not store.screen_allowed(ticket, (URL, "P1", "L1"))
    assert not store.screen_allowed(ticket, ("http://localhost:9/", "P1", "L1"))


# -- 사용자가 부탁한 결과 사진의 문서 보호 ---------------------------------------------------------------------------
def _result_store():
    clock = Clock()
    clock.now = 1000.0
    store = SecureInputs(clock, open_documents=_Docs(frozenset({("P1", "L1")})))
    ticket = asyncio.run(store.screen_ticket(URL))
    assert ticket is not None
    return clock, store, ticket


def test_result_photo_ignores_startup_marks_but_needs_a_document_opened_after_start():
    """처음 볼 때 열려 있던 문서는 검색 사진에서는 막지만, 결과 사진은 여는 시각으로만 가린다."""
    _, store, ticket = _result_store()
    document = (URL, "P1", "L1")
    assert not store.screen_allowed(ticket, document)
    assert store.result_allowed(ticket, document, 1000.5)
    for opened in (1000.0, 999.9, float("nan")):  # 서버 시작 전(같은 순간 포함)과 알 수 없는 시각
        assert not store.result_allowed(ticket, document, opened)
    for bad in (None, True, ticket + 1):
        assert not store.result_allowed(bad, document, 1000.5)
    assert not store.result_allowed(ticket, ("http://127.0.0.1:8", "P1", "L1"), 1000.5)  # 표를 받지 않은 주소
    assert not store.result_allowed(ticket, (URL, "P1"), 1000.5)


@pytest.mark.parametrize("mode", ["text", "keypad", "wait"])
def test_result_photo_refuses_the_card_document_and_any_card_after_the_ticket(mode):
    _, store, ticket = _result_store()
    args = dict(profile="h", session="s", topic_id="t", label="x", live=lambda: True, document=(URL, "P1", "L5"))
    card = (store.create(mode="wait", watch=_Watch(), origin="https://example.com", **args) if mode == "wait"
            else store.create(mode=mode, focus=_focus(), **args))
    other = (URL, "P2", "L2")
    assert asyncio.run(store.screen_ticket(URL)) is None
    for opened in (2000.0, None):
        assert not store.result_allowed(ticket, other, opened)  # 대기 중
    store.cancel(card.id)
    for opened in (2000.0, None):
        assert not store.result_allowed(ticket, other, opened)  # 그 사이 발급됐다
    ticket = asyncio.run(store.screen_ticket(URL))
    for opened in (2000.0, None):
        assert store.result_allowed(ticket, other, opened)
        assert not store.result_allowed(ticket, (URL, "P1", "L5"), opened)
        assert not store.result_allowed(ticket, ("http://localhost:9/", "P1", "L5"), opened)
        assert store.result_allowed(ticket, (URL, "P1", "L6"), opened)


def test_result_photo_waits_for_a_document_opened_after_manual_control():
    clock, store, ticket = _result_store()
    tab, document = ("http://localhost:9/", "P1"), (URL, "P1", "L1")
    store.manual_touched(tab, True)
    store.manual_touched((URL, "P1"), True)  # 같은 탭을 겹쳐 조작한다(주소의 철자는 달라도 같은 브라우저)
    clock.now = 1010.0
    store.manual_touched(tab, False)
    clock.now = 1020.0
    assert not store.result_allowed(ticket, document, 1015.0)  # 하나가 아직 조작 중
    assert store.result_allowed(ticket, (URL, "P2", "L2"), 1005.0)  # 다른 탭
    store.manual_touched((URL, "P1"), False)
    assert not store.result_allowed(ticket, document, 1015.0)  # 조작 중에 열렸다
    assert not store.result_allowed(ticket, document, 1020.0)
    assert store.result_allowed(ticket, document, 1020.5)
    # 저장 전후의 확인은 촬영 뒤에 시작한 조작을 보지 않는다.
    store.manual_touched(tab, True)
    assert not store.result_allowed(ticket, document, 1020.5)
    assert store.result_allowed(ticket, document, None)
    # 검색 사진과 미리보기의 판정은 조작 기록과 무관하다.
    assert store.screen_allowed(ticket, (URL, "P1", "L9")) and store.preview_allowed((URL, "P1"))


def test_manual_end_without_a_start_still_counts_and_never_goes_negative():
    clock, store, ticket = _result_store()
    clock.now = 1010.0
    store.manual_touched((URL, "P1"), False)
    assert not store.result_allowed(ticket, (URL, "P1", "L1"), 1005.0)
    store.manual_touched((URL, "P1"), True)
    assert not store.result_allowed(ticket, (URL, "P1", "L1"), 1011.0)


@pytest.mark.parametrize("close", ["done", "cancel", "abandon", "failed", "delivery_end", "expire", "replaced"])
def test_screen_card_counts_as_manual_control_until_it_closes(close):
    clock, store, _ = _result_store()
    live = threading.Event()
    live.set()
    args = dict(profile="h", session="s", topic_id="t", mode="screen", label="x")

    def screen():
        return SimpleNamespace(capture=lambda: {"frame_id": "f"}, close=lambda: None)

    card = store.create(focus=screen(), live=live.is_set, document=(URL, "P1", "L1"), **args)
    assert store._touches[("loopback:9", "P1")][0] == 1
    clock.now = 1010.0
    if close in ("done", "failed"):
        store.screen_action(card, None, control="ab" * 32)
        store.finish(store.claim(card.id, control="ab" * 32), "done" if close == "done" else FAILED)
    elif close == "cancel":
        store.cancel(card.id)
    elif close == "abandon":
        store.abandon(card)
    elif close == "delivery_end":
        live.clear()
        store.list("t")
    elif close == "expire":
        clock.now = card.expires
        store.list("t")
    else:
        store.cancel(store.create(focus=screen(), live=lambda: True, document=(URL, "P9", "L9"), **args).id)
    store.abandon(card)  # 이미 닫힌 카드는 종료를 다시 적지 않는다
    assert store._touches[("loopback:9", "P1")] == (0, clock.now)
    ticket = asyncio.run(store.screen_ticket(URL))
    assert not store.result_allowed(ticket, (URL, "P1", "L2"), clock.now - 1)  # 도움 화면 중에 열린 문서
    assert store.result_allowed(ticket, (URL, "P1", "L3"), clock.now + 1)
    assert not store.result_allowed(ticket, (URL, "P1", "L1"), clock.now + 1)  # 카드가 떴던 문서
    assert not store.screen_allowed(ticket, (URL, "P1", "L3"))  # 검색 사진의 탭 단위 보호는 그대로


def test_manual_touch_never_waits_for_the_store_lock():
    """미리보기 잠금 안에서 불리므로 저장소 잠금을 기다리면 교착이 된다."""
    _, store, _ = _result_store()
    with store._lock:
        worker = threading.Thread(target=store.manual_touched, args=((URL, "P1"), True), daemon=True)
        worker.start()
        worker.join(5)
        assert not worker.is_alive()


# -- 비노출(AC-UA-19) --------------------------------------------------------------------------------------------
@async_test
async def test_values_keys_and_images_stay_out_of_every_record(hermes_home, monkeypatch, watches, caplog):
    """합성 값·그림 키 ID·표시 그림이 입력 직후, 거부 뒤, 취소·만료·done 뒤 도구 결과·로그·SSE·DB·파일에 없다."""
    import base64

    caplog.set_level(logging.DEBUG)
    outcomes = iter(["entered", "stale"])

    async def press(focus, keys, *, live=None, timeout=8.0):
        assert live()
        return next(outcomes)

    monkeypatch.setattr(browser_cdp, "press_picture", press, raising=False)
    picture_keys = _keys("first")
    focus = _picture_focus(picture_keys)

    async def snapshot(url, *, binding, element=True, timeout=4.0):
        focus.picture = _Picture(_keys("next") if focus.picture.calls else picture_keys)
        return focus

    monkeypatch.setattr(browser_cdp, "focus_snapshot", snapshot)
    results, secrets_seen = [], []
    async with make_env(hermes_home) as env, _running_head(env, "기존 숫자판 카드 사용") as (topic, session, delivery, _):
        service = env.runtime.service
        store = service.secure_inputs
        clock = Clock()
        clock.now = time.time()
        store._clock = clock
        store.poll_seconds = 0.01

        def check():
            texts = [json.dumps(results), caplog.text, stream.text]
            blobs = [p.read_bytes() for p in hermes_home.rglob("*") if p.is_file()]
            for marker in secrets_seen:
                assert all(marker not in t for t in texts), marker
                assert all(marker.encode() not in b for b in blobs), marker
            assert all(IMAGE_MARK not in b for b in blobs)
            assert all(base64.b64encode(IMAGE_MARK).decode()[:16] not in t for t in texts)

        async def run(args, act):
            thread, box = _start(service, args, session=session, delivery_id=delivery)
            await wait_for(lambda: bool(store.list(topic)))
            [item] = store.list(topic)
            await act(item)
            await asyncio.to_thread(thread.join, 5)
            results.append(box["result"])
            check()

        async def picture_entry(item):
            keys = (await env.ok(await env.get(f"/secure-inputs/{item['id']}/picture")))["keys"]
            ids = [k["id"] for k in keys]
            secrets_seen.extend(ids + [k["png"] for k in keys])
            response = await env.post(f"/secure-inputs/{item['id']}", {"keys": [ids[1], ids[1], *ids[2:6]]})
            assert response.json() == {"state": "entered"}

        async def picture_rejected(item):
            keys = (await env.ok(await env.get(f"/secure-inputs/{item['id']}/picture")))["keys"]
            secrets_seen.extend(k["id"] for k in keys)
            assert (await env.post(f"/secure-inputs/{item['id']}", {"keys": [k["id"] for k in keys][:6]})).status_code == 409

        async def wait_done(item):
            image = await env.ok(await env.get(f"/secure-inputs/{item['id']}/picture"))
            secrets_seen.append(image["image"])
            assert (await env.post(f"/secure-inputs/{item['id']}", {"action": "done"})).json() == {"state": "done"}

        async def cancel(item):
            await env.ok(await env.post(f"/secure-inputs/{item['id']}/cancel", {}))

        async def expire(item):
            clock.now += 300

        async with env.stream() as stream:
            await run({"mode": "keypad", "label": "결제 비밀번호"}, picture_entry)
            await run({"mode": "keypad", "label": "결제 비밀번호"}, picture_rejected)
            await run({"mode": "wait", "label": "QR 로그인", "show": "#qr"}, wait_done)
            await run({"mode": "wait", "label": "QR 로그인", "show": "#qr"}, cancel)
            await run({"mode": "keypad", "label": "결제 비밀번호"}, expire)
            await stream.close()
        assert results == [{"status": "entered", "length": 6}, {"status": "failed"}, {"status": "done"},
                           {"status": "cancelled"}, {"status": "expired"}]
        check()
