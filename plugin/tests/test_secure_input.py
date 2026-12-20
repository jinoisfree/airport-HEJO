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
from hejo_app.head.secure_input import CANCELLED, ENTERED, EXPIRED, FAILED, UNCONFIRMED, WAITING, SecureInputs
from hejo_app.runner import Toolset

SECRET = "731905"
SECRET_TEXT = "pw-Secr3t!"
PAGE = ("P1", "L0")
TOOL_BINDING = ("A" * 32, "B" * 32)
_SERVER_LOG = logging.getLogger("test_secure_input.fake_cdp")
_SERVER_LOG.setLevel(logging.CRITICAL + 1)
_SERVER_LOG.propagate = False  # 가짜 서버가 받은 프레임을 기록하지 않게(값 검사는 플러그인 쪽 로그만 본다)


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
        self.metrics = {"cssVisualViewport": {"clientWidth": 800, "clientHeight": 600}}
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
def _service(clock):
    mem = SimpleNamespace(state=lambda: SimpleNamespace(profile="atlas", revision=1),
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
    service = _service(clock)
    thread, box = _start(service, {"mode": "keypad", "label": "결제 비밀번호"})
    [item] = _pending(service)
    assert snapshots.calls[-1][1] is False  # keypad는 초점 요소를 기억하지 않는다
    assert service.secure_inputs.cancel(item["id"]) is True
    thread.join(5)
    assert box["result"] == {"status": "cancelled"}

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
    assert secure_input_tool.TOOL_SCHEMA["parameters"]["properties"]["mode"]["enum"] == ["text", "keypad"]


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
async def _running_head(env):
    service = env.runtime.service
    service.head.scope.assign("atlas", "")
    _, topic = await new_topic(env, lead="mira")
    gate = Gate()
    env.fake.script("atlas", Wait(gate), Complete(text="종료"))
    count = len(env.fake.calls_of("run_turn"))
    try:
        await send(env, topic, "인증 준비", ["atlas"])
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
