"""T05a. 가짜 CDP에서 활성 경로의 수신 출처, 재연결, 전송 전 거절과 응답 유실을 구분한다."""

import json
from dataclasses import replace

import pytest

from harness import async_test, make_env
from hejo_app.head import browser_cdp
from test_secure_input import FakePage


@pytest.mark.parametrize("fault", ["none", "missing", "moved", "same_session", "same_origin"])
@async_test
async def test_secure_center_is_verified_in_each_parent_world(fault):
    class Connection:
        secure_input = True

        async def call(self, method, params, session):
            assert session is None
            if method == "DOM.getFrameOwner":
                return {"backendNodeId": {"child": 8, "middle": 7}[params["frameId"]]}
            if method == "DOM.resolveNode":
                assert params["executionContextId"] == {8: 2, 7: 1}[params["backendNodeId"]]
                return {"object": {"objectId": str(params["backendNodeId"])}}
            assert method == "Runtime.callFunctionOn"
            assert params["functionDeclaration"] == browser_cdp._FRAME_POINT_FN
            point = [v["value"] for v in params["arguments"]]
            if params["objectId"] == "8":
                assert point == [10, 12]
                return {"result": {"value": [20, 24]}}
            assert params["objectId"] == "7" and point == [20, 24]
            return {"result": {"value": {"missing": None, "moved": [31, 36]}.get(fault, [30, 36])}}

    conn = Connection()
    keypad = browser_cdp._Keypad(conn)
    origin = "https://example.com"
    child_origin = origin if fault == "same_origin" else "https://localhost"
    path = (browser_cdp._Document("top", "first", origin),
            browser_cdp._Document("middle", "second", origin),
            browser_cdp._Document("child", "third", child_origin))
    session = None if fault == "same_session" else "nested"
    keypad.frames = {"top": (None, {}), "middle": (None, {}), "child": (session, {})}
    keypad._worlds = {(None, "top"): 1, (None, "middle"): 2}
    key = browser_cdp._Key("1", 81, 30, 36, 10, 12)
    if fault == "none":
        assert await browser_cdp._frame_points(conn, keypad, path, key) == (0, [10, 12])
    else:
        with pytest.raises(browser_cdp._Refused):
            await browser_cdp._frame_points(conn, keypad, path, key)


class Frames(FakePage):
    """top 아래 이전 초점이 남은 sibling과 실제 활성 middle → child가 있다."""

    def __init__(self, separate=True):
        super().__init__()
        self.pages = ["top"]
        self.binding = ("top", "loader-top")
        self.separate = separate
        self.connections = 0
        self.origins = {"top": self.origin, "middle": self.origin, "sibling": self.origin, "child": "https://localhost"}
        self.loaders = {name: "loader-" + name for name in self.origins}
        self.active = {"top": "middle", "middle": "child"}
        self.node = 51
        self.worlds = []
        self.focus_calls = []
        self.intercept = None
        self.lose_reply = False
        self.reload_after = False
        self.detached = False
        self.ambiguous = False
        self.session_change = None

    def tree(self, name):
        tree = {"frame": {"id": name, "loaderId": self.loaders[name], "securityOrigin": self.origins[name]}}
        if name == "top":
            tree["childFrames"] = [self.tree("sibling"), self.tree("middle")]
        if name == "middle" and not self.separate:
            tree["childFrames"] = [self.tree("child")]
        return tree

    async def handle(self, ws):
        self.connections += 1
        child_session = f"session-{self.connections}" if self.separate else None
        contexts = {}
        async for raw in ws:
            msg = json.loads(raw)
            method, params, session = msg["method"], msg["params"], msg.get("sessionId")
            result = {}
            if method == "Target.getTargetInfo":
                result = {"targetInfo": {"type": "page", "targetId": "top"}}
            elif method == "Target.setAutoAttach":
                if not session and child_session and not self.detached:
                    for sid in [child_session, "duplicate"] if self.ambiguous else [child_session]:
                        await ws.send(json.dumps({"method": "Target.attachedToTarget", "params": {
                            "sessionId": sid, "targetInfo": {"type": "iframe", "targetId": "child"}}}))
            elif method == "Page.getFrameTree":
                result = {"frameTree": self.tree("child" if session else "top")}
            elif method == "Page.createIsolatedWorld":
                name = params["frameId"]
                self.worlds.append(name)
                assert session == (child_session if name == "child" else None)
                contexts[len(contexts) + 1] = name
                result = {"executionContextId": len(contexts)}
            elif method == "Runtime.evaluate":
                name = contexts[params["contextId"]]
                if params["expression"] == "self.origin":
                    result = {"result": {"value": self.origins[name]}}
                else:
                    result = {"result": {"subtype": "node", "objectId": name}}
            elif method == "DOM.describeNode":
                name = params["objectId"]
                if name in self.active:
                    result = {"node": {"nodeName": "IFRAME", "frameId": self.active[name], "backendNodeId": 12}}
                else:
                    result = {"node": {"nodeName": "INPUT", "backendNodeId": self.node}}
            elif method == "Runtime.callFunctionOn":
                assert params["objectId"] == "child"
                if params["arguments"]:
                    arg, = params["arguments"]
                    self.inserted.append((session, arg["value"]))
                    result = {"result": {"value": "entered"}}
                    if self.reload_after:
                        self.loaders["child"] = "replaced"
                    if self.lose_reply:
                        await ws.close()
                        return
                else:
                    result = {"result": {"value": True}}
                    if self.intercept:
                        self.intercept()
            elif method == "DOM.focus":
                self.focus_calls.append((session, params["backendNodeId"]))
            else:
                raise AssertionError(method)
            reply = {"id": msg["id"], "result": result}
            if session:
                reply["sessionId"] = session
            if method == "Page.getFrameTree" and session:
                if self.session_change == "wrong-session":
                    reply["sessionId"] = "different"
                elif self.session_change == "detach-event":
                    await ws.send(json.dumps({"method": "Target.detachedFromTarget", "params": {"sessionId": session}}))
                elif self.session_change == "late-attach":
                    await ws.send(json.dumps({"method": "Target.attachedToTarget", "params": {
                        "sessionId": "late", "targetInfo": {"type": "iframe", "targetId": "new"}}}))
            await ws.send(json.dumps(reply))


@pytest.mark.parametrize("separate, same_origin", [(False, True), (False, False), (True, False)])
@async_test
async def test_recipient_origin_and_fresh_session(hermes_home, separate, same_origin):
    page = Frames(separate)
    if same_origin:
        page.origins["child"] = "https://example.com"
    async with make_env(hermes_home) as env, page.running() as url:
        focus = await browser_cdp.focus_snapshot(url, binding=page.binding)
        assert focus.top_origin == "https://example.com"
        expected = "https://example.com" if same_origin else "https://localhost"
        assert focus.origin == expected
        service = env.runtime.service
        service.head.scope.assign("atlas", "")
        service.secure_inputs.create(profile="atlas", session="session", topic_id="topic_1", mode="text",
                                     label="code", focus=focus, live=lambda: True)
        item, = (await env.ok(await env.get("/topics/topic_1/secure-inputs")))["items"]
        assert item["origin"] == expected and set(item) == {"id", "mode", "label", "origin", "expires"}
        assert await browser_cdp.insert_text(focus, "synthetic") == "entered"
    recipient = "session-2" if separate else None
    assert page.focus_calls == []
    assert page.inserted == [(recipient, "synthetic")]
    assert "sibling" not in page.worlds


@pytest.mark.parametrize("change", [
    "top-origin", "middle-origin", "child-origin", "top-loader", "middle-loader", "child-loader",
    "node", "sibling", "detached", "ambiguous", "missing-top", "missing-path",
    "wrong-session", "detach-event", "late-attach",
    "intercept-parent", "intercept-node", "intercept-document",
])
@async_test
async def test_stale_path_never_sends(change):
    page = Frames()
    async with page.running() as url:
        focus = await browser_cdp.focus_snapshot(url, binding=page.binding)
        assert focus is not None
        if change.endswith("-origin"):
            page.origins[change.split("-")[0]] = "https://example.com:8443"
        elif change.endswith("-loader"):
            page.loaders[change.split("-")[0]] = "reloaded"
        elif change == "node":
            page.node = 99
        elif change == "sibling":
            page.active["top"] = "sibling"
        elif change == "detached":
            page.detached = True
        elif change == "ambiguous":
            page.ambiguous = True
        elif change in ("wrong-session", "detach-event", "late-attach"):
            page.session_change = change
        elif change == "missing-top":
            focus = replace(focus, top_origin=None)
        elif change == "missing-path":
            focus = replace(focus, documents=())
        elif change == "intercept-parent":
            page.intercept = lambda: page.active.update(top="sibling")
        elif change == "intercept-node":
            page.intercept = lambda: setattr(page, "node", 99)
        elif change == "intercept-document":
            page.intercept = lambda: page.loaders.update(child="reloaded")
        assert await browser_cdp.insert_text(focus, "synthetic") == "stale"
    assert page.focus_calls == []
    assert page.inserted == []


@pytest.mark.parametrize("missing", ["origin", "loader", "session"])
@async_test
async def test_unidentified_recipient_has_no_snapshot(missing):
    page = Frames()
    if missing == "origin":
        page.origins["child"] = "null"
    elif missing == "loader":
        page.loaders["middle"] = ""
    else:
        page.detached = True
    async with page.running() as url:
        assert await browser_cdp.focus_snapshot(url, binding=page.binding) is None
    assert page.inserted == []


@pytest.mark.parametrize("loss", ["connection", "child-document"])
@async_test
async def test_unconfirmed_response_does_not_retry(loss):
    page = Frames()
    page.lose_reply = loss == "connection"
    page.reload_after = loss == "child-document"
    async with page.running() as url:
        focus = await browser_cdp.focus_snapshot(url, binding=page.binding)
        assert await browser_cdp.insert_text(focus, "synthetic") == "unconfirmed"
    assert page.inserted == [("session-2", "synthetic")]
    assert page.connections == 2
