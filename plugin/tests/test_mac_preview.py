"""합성 공개 이벤트와 도우미 대역만 사용한다."""

import asyncio
import base64
import io
import json
from contextlib import asynccontextmanager
from importlib import import_module
from types import SimpleNamespace
from unittest.mock import AsyncMock, Mock

import pytest
from PIL import Image

from harness import async_test, make_env
from seed import Seeder
from test_secure_input_relay import ARGS, BINDING, Pool, REQUEST, SUCCESS, TOOL, event, probe, setup_turn
from test_tool_guard_hook import HookCtx, body, plugin_root  # 통로와 플러그인 루트를 분리하는 fixture
from hejo_app.gateway_frames import FrameTranslator
from hejo_app.head import browser_cdp, mac_capture, mac_motion, mac_preview
from hejo_app.errors import RelayError
from hejo_app.head.mac_guard import BLOCK, SECRET, UNCHECKED, UNVERIFIED, ResultGuard
from hejo_app.head.secure_input_relay import SecureInputTurn
from hejo_app.head.secure_input_tool import TAB_PROBE
from hejo_app.head.types import HeadState
from hejo_app.runtime import _relay_guard

PATH = "/head/mac-preview"
READ = {"action": "read", "topic_id": "topic", "delivery_id": "delivery"}
HEADERS = {"Cookie": "hermes_session_at=tok_example_1"}
CAP = {"action": "capture", "pid": 19, "window_id": 38}
CLICK = {"action": "click", "coordinate": [135, 90]}
SIZE = {"mode": "vision", "width": 800, "height": 600}


def image():
    data = io.BytesIO()
    Image.new("RGB", (80, 60), "#254478").save(data, "JPEG")
    return dict(frame=base64.b64encode(data.getvalue()).decode(), pointer=None, sensitive=False, blocked=False)


def tool(args, call="one", name="computer_use"):
    return {"name": name, "tool_id": call, "args": args}


def turn():
    pool = Pool()
    current = SecureInputTurn("mira", "session", "delivery", pool.state)
    current.confirm(pool.receipt, set())
    current.observe(event(3, "message.start", {}))
    return current


@asynccontextmanager
async def server(home, patch):
    async with make_env(home) as env:
        seed = Seeder(env.runtime)
        seed.project("project", "합성", members=[("mira", "헤드", "developer")])
        seed.topic("topic", "project", 1, "설정")
        seed.session("ts", "topic", "mira", hermes_session_id="session")
        seed.user_message("request", "topic", 1, "설정 열어 줘", ["mira"])
        seed.delivery("delivery", "request", "topic", "project", "mira", "ts", "running")
        seed.agent_message("reply", "topic", 2, "mira", "delivery", "", state="streaming")
        seed.store.run("UPDATE deliveries SET reply_message_id='reply' WHERE id='delivery'")
        env.runtime.head.mem.save_state(HeadState(profile="mira", revision=1))
        env.session = SimpleNamespace(user_id="owner", provider="basic", expires_at=4102444800)

        @env.app.middleware("http")
        async def logged_in(request, call_next):
            request.state.session = env.session
            return await call_next(request)

        env.turn = turn()
        env.preview = env.runtime.service.mac_preview
        env.preview.attach("delivery", "mira", "session", env.turn)
        env.capture = AsyncMock(return_value=image())
        patch.setattr(mac_capture, "capture", env.capture)
        patch.setattr(mac_capture, "installed", lambda: True)
        patch.setattr(mac_capture, "sensitive", lambda: False)
        patch.setattr(browser_cdp, "cdp_url_for", lambda _: None)

        async def send(body=READ, status=200, headers=HEADERS, **kwargs):
            response = await env.request("POST", PATH, body=body, headers=headers, **kwargs)
            assert response.headers.get("cache-control") == "no-store"
            assert response.status_code == status, response.status_code
            return response.json()

        env.send = send
        yield env


def test_computer_input_does_not_enter_activity():
    payload = {"name": "computer_use", "tool_id": "one", "args": {"action": "type", "text": "sample"},
               "context": "sample"}
    event, = FrameTranslator().translate({"method": "event", "params": {"type": "tool.start", "payload": payload}})
    assert event["name"] == "computer_use"
    assert event["context"] is None and "sample" not in str(event)


@pytest.mark.parametrize("name,args", [
    ("computer_use", CLICK), ("computer_use", CAP),
    ("terminal", {"command": "osascript -e 'activate'"}),
    ("terminal", {"command": "/usr/sbin/screencapture -x screen.png"}),
    ("tool_call", {"name": "computer_use", "arguments": CLICK}),
])
def test_safe_activity_context_survives_without_arguments(name, args):
    start = event(4, "tool.start", dict(tool(args, name=name), context="작업 설명"))
    observer = turn()
    for params in (start, observer.observe(start)):
        activity, = FrameTranslator().translate(dict(method="event", params=params))
        assert activity["context"] == "작업 설명" and "args" not in activity
    if name == "tool_call":
        assert observer.mac_activity().kind == "click"
        observer.observe(event(5, "tool.complete", start["payload"]))
        assert observer.mac_activity() is None


@pytest.mark.parametrize("name,args", [
    ("terminal", {"command": "osascript -e 'keystroke \"sample-input\"'"}),
    ("tool_call", {"name": "computer_use", "arguments": {"action": "type", "text": "sample-input"}}),
])
def test_input_is_hidden_even_without_preview_observer(name, args):
    start = event(4, "tool.start", dict(tool(args, name=name), context="sample-input"))
    for params in (start, turn().observe(start)):
        activity, = FrameTranslator().translate(dict(method="event", params=params))
        assert activity["context"] is None


@pytest.mark.parametrize("key,expected", [
    ("__Host-hermes_session_at_ab12", True), ("__Secure-hermes_session_at", True),
    ("__Secure-hermes_session_at_office-1", True), ("hermes_session_at", True),
    ("__Host-hermes_session_rt", False), ("other_session_at", False), ("wrong-hermes_session_at", False)])
def test_https_session_cookie_names(key, expected):
    from starlette.requests import Request
    request = Request(dict(type="http", scheme="https", path="/", headers=[
        (b"host", b"example.com"), (b"cookie", f"{key}=example".encode()), (b"origin", b"https://example.com")]))
    request.state.session = SimpleNamespace(provider="basic", user_id="owner", expires_at=4102444800)
    assert mac_preview._authorized(request) is expected


@async_test
async def test_owner_only_and_settings(hermes_home, monkeypatch):
    async with server(hermes_home, monkeypatch) as env:
        env.turn.observe(event(4, "tool.start", tool(CAP)))
        for headers in ({}, dict(HEADERS, Origin="https://example.com"), dict(HEADERS, Authorization="x"),
                        {**HEADERS, "Sec-Fetch-Site": "cross-site"}, {**HEADERS, "X-Forwarded-For": "localhost"}):
            await env.send(status=403, headers=headers)
        for key, bad in (("user_id", ""), ("provider", "other"), ("expires_at", 1)):
            with monkeypatch.context() as p:
                p.setattr(env.session, key, bad)
                await env.send(status=403)
        await env.send(status=400, query={"test": "1"})
        for body in ([], dict(READ, extra=""), {"action": "set", "enabled": 0}, dict(READ, topic_id="t"*1200)):
            await env.send(body, 400)
        for key in ("topic_id", "delivery_id"):
            assert (await env.send(dict(READ, **{key: "other"})))["state"] == "idle"
        assert await env.send({"action": "get"}) == {"enabled": True}
        assert await env.send({"action": "set", "enabled": False}) == {"enabled": False}
        assert (await env.send())["state"] == "off"
        assert env.runtime.store.scalar("SELECT value FROM meta WHERE key='mac_preview_enabled'") == "0"
        env.capture.assert_not_called()


@async_test
async def test_subprocess_transport_only_sends_numeric_location(monkeypatch):
    writes = []
    class Pipe:
        def write(self, data):
            writes.append(json.loads(data))

        def close(self):
            pass

    stream = asyncio.StreamReader()
    stream.feed_data(json.dumps(image()).encode())
    stream.feed_eof()
    fake = SimpleNamespace(stdin=Pipe(), stdout=stream, wait=AsyncMock(return_value=0), returncode=0)
    command = AsyncMock(return_value=fake)
    monkeypatch.setattr(mac_capture, "_trusted", lambda: True)
    monkeypatch.setattr(asyncio, "create_subprocess_exec", command)
    target = dict(pid=13, window_id=17, width=500, height=200, x=75, y=61)
    assert await mac_capture.capture(target) == image()
    assert writes == [target]
    assert command.await_args.args == (str(mac_capture.HELPER),)
    kwargs = command.await_args.kwargs
    assert kwargs["stdin"] == kwargs["stdout"] == asyncio.subprocess.PIPE
    assert kwargs["stderr"] == asyncio.subprocess.DEVNULL and set(kwargs["env"]) == {"PATH"}


@pytest.mark.parametrize("reply,protected", [(b'{"sensitive":false}', False), (b'{"sensitive":true}', True),
                                              (b'{"sensitive":null}', None),
                                              (b'{"sensitive":0}', None), (b'{}', None), (b'broken', None)])
def test_preflight_only_asks_for_status(monkeypatch, reply, protected):
    def run(args, **kwargs):
        assert args == [str(mac_capture.HELPER)]
        assert json.loads(kwargs["input"]) == {"probe": True}
        return SimpleNamespace(stdout=reply)
    monkeypatch.setattr(mac_capture, "_trusted", lambda: True)
    monkeypatch.setattr(mac_capture.subprocess, "run", run)
    assert mac_capture.sensitive() is protected


@async_test
async def test_setting_survives_reopen_but_protection_is_per_answer(hermes_home, monkeypatch):
    async with server(hermes_home, monkeypatch) as env:
        assert await env.send(dict(READ, action="shield", enabled=True)) == {"manual": True}
        assert await env.send({"action": "set", "enabled": False}) == {"enabled": False}
        schema = env.runtime.store.schema_version
    async with make_env(hermes_home) as reopened:
        assert reopened.runtime.store.schema_version == schema
        assert reopened.runtime.service.mac_preview.setting() == {"enabled": False}
        assert not reopened.runtime.service.mac_preview._answers


@pytest.mark.parametrize("wrapped", [
    {"name": "computer_use", "arguments": {"action": "type", "text": "sample-input"}},
    {"calls": [{"name": "computer_use", "arguments": {"action": "key", "keys": "sample-input"}}]}])
def test_single_public_bridge_retains_call_boundary_not_context(wrapped):
    state = turn()
    start = dict(tool(wrapped, name="tool_call"), context="sample-input")
    row = state.observe(event(4, "tool.start", start))
    assert "sample-input" not in str(row)
    assert state.mac_activity().kind == "type"
    state.observe(event(5, "tool.complete", start))
    assert state.mac_activity() is None


def test_ambiguous_bridge_never_starts_capture():
    state = turn()
    wrapped = {"calls": [{"name": "computer_use", "arguments": CLICK}] * 2}
    state.observe(event(4, "tool.start", tool(wrapped, name="tool_call")))
    assert state.mac_activity() is None


@async_test
async def test_registered_hooks_through_shared_process_relay(hermes_home, monkeypatch, plugin_root, body):
    async with server(hermes_home, monkeypatch):
        ctx = HookCtx("mira")
        assert plugin_root._register_tool_guard(ctx)
        hooks = dict(ctx.hooks)
        ids = dict(session_id="session", tool_call_id="one")
        assert hooks["pre_tool_call"]("computer_use", CAP, "task", **ids) is None
        monkeypatch.setattr(mac_capture, "sensitive", lambda: True)
        assert hooks["transform_tool_result"](tool_name="computer_use", result=image(), **ids) == SECRET
        assert hooks["pre_tool_call"]("browser_exec", {}, "task", **ids) == BLOCK


@async_test
async def test_pending_result_interrupted_by_short_card(hermes_home, monkeypatch):
    async with server(hermes_home, monkeypatch) as env:
        callbacks = guards()
        assert callbacks.before("computer_use", "session", "one", CAP) is None
        # 촬영 도중 열고 닫혀 두 시점 모두 요청 목록이 비어 있어도 발급 세대가 바뀐다.
        env.runtime.service.secure_inputs._generation += 1
        assert callbacks.transform(session_id="session", tool_call_id="one", result=image()) == SECRET


@async_test
async def test_manual_shield_is_confirmed_only_after_result_is_withheld(hermes_home, monkeypatch):
    async with server(hermes_home, monkeypatch) as env:
        callbacks = guards()
        assert callbacks.before("computer_use", "session", "one", CAP) is None
        env.turn.observe(event(4, "tool.start", tool(CAP)))
        assert await env.send(dict(READ, action="shield", enabled=True)) == {"manual": True}
        assert (await env.send())["shield"] == "pending"
        assert callbacks.transform(session_id="session", tool_call_id="one", result=image()) == SECRET
        env.turn.observe(event(5, "tool.complete", tool(CAP)))
        assert (await env.send())["shield"] == "protected"
        assert await env.send(dict(READ, action="shield", enabled=False)) == {"manual": False}
        assert (await env.send())["shield"] == "clear"


@pytest.mark.parametrize("change", [
    "UPDATE topics SET secret=1", "UPDATE topics SET archived=1", "UPDATE projects SET customer_channel='{}'",
    "UPDATE projects SET kind='finance'", "UPDATE topics SET origin='external'",
    "UPDATE deliveries SET state='done'", "UPDATE messages SET state='completed' WHERE id='reply'",
    "UPDATE topic_sessions SET hermes_session_id='different'", "UPDATE meta SET value='{}' WHERE key='head'"])
@async_test
async def test_only_active_head(hermes_home, monkeypatch, change):
    async with server(hermes_home, monkeypatch) as env:
        env.turn.observe(event(4, "tool.start", tool(CAP)))
        env.runtime.store.run(change)
        assert (await env.send())["state"] == "idle"
        env.capture.assert_not_called()


@async_test
async def test_own_frame_while_typing_never_logged_or_saved(hermes_home, monkeypatch, caplog):
    async with server(hermes_home, monkeypatch) as env:
        args = {"action": "type", "text": "sample-input"}
        sanitized = env.turn.observe(event(4, "tool.start", dict(tool(args), context=args["text"])))
        env.capture.return_value.update(sensitive=True)
        answer = await env.send()
        assert answer["frame"] == image()["frame"] and answer["motion"] == "type"
        assert answer["pointer"] is None and answer["shield"] == "limited"
        assert args["text"] not in str(sanitized) + str(answer)
        disk = " ".join(env.runtime.store.conn.iterdump())
        assert all(x not in disk + caplog.text for x in (args["text"], answer["frame"]))
        env.capture.return_value = dict(frame=None, pointer=None, sensitive=True, blocked=True)
        assert (await env.send())["state"] == "blocked"
        env.turn.observe(event(5, "tool.complete", tool(args)))
        assert (await env.send())["state"] == "idle"


@pytest.mark.parametrize("end", ["complete", "reply", "connection", "disable", "replay", "timeout"])
@async_test
async def test_cancel_and_discard(hermes_home, monkeypatch, end):
    async with server(hermes_home, monkeypatch) as env:
        env.turn.observe(event(4, "tool.start", tool(CLICK)))
        started, cancelled = asyncio.Event(), asyncio.Event()

        async def slow(location):
            started.set()
            try:
                await asyncio.sleep(2)
            finally:
                cancelled.set()
            return image()

        env.capture.side_effect = slow
        read = asyncio.create_task(env.send())
        await asyncio.wait_for(started.wait(), 1)
        if end == "disable":
            for enabled in (False, True):
                await env.send({"action": "set", "enabled": enabled})
        elif end == "timeout":
            monkeypatch.setattr(mac_motion, "monotonic", lambda: float("inf"))
        else:
            kind = {"complete": "tool.complete", "reply": "message.complete",
                    "connection": "_disconnected", "replay": "tool.start"}[end]
            env.turn.observe(event(5, kind, tool(CLICK), replay=end == "replay"))
        if end == "complete":
            # 앞 호출의 늦은 조회가 취소돼도 다음 호출에서 비밀 입력이 감지된 것은 아니다.
            callbacks = guards()
            assert callbacks.before("computer_use", "session", "two", CAP) is None
            env.turn.observe(event(6, "tool.start", tool(CAP, "two")))
        result = await asyncio.wait_for(read, 1)
        assert result["frame"] is None and cancelled.is_set()
        if end == "complete":
            assert callbacks.transform(session_id="session", tool_call_id="two") is None


@async_test
async def test_adapter_attaches_and_forgets_even_with_late_receipt(hermes_home, monkeypatch):
    async with server(hermes_home, monkeypatch) as env:
        runner, _ = setup_turn()
        runner.mac_preview = env.preview
        runner.pool.frames = [event(3, "message.start", {}), event(4, "tool.start", tool(CLICK))]
        work = runner.run_turn(REQUEST)
        try:
            assert (await anext(work))["type"] == "started"
            assert (await anext(work))["state"] == "running"
            assert (await env.send())["motion"] == "click"
            runner.pool.send(event(5, "tool.complete", tool(CLICK)))
            assert (await env.send())["state"] == "idle"
        finally:
            await work.aclose()
        assert not env.preview._answers


@pytest.mark.parametrize("args,kind", [
    (CLICK, "click"), ({"action": "double_click", "element": 5}, "click"),
    ({"action": "key", "keys": "sample"}, "type"), ({"action": "scroll", "direction": "up"}, "up"),
    ({"action": "set_value", "value": "sample"}, "type"), ({"action": "drag"}, "drag"),
    ({"action": "wait"}, "watch"), ({"action": "capture", "device": "user"}, "hidden"),
    (None, "hidden"), ({"action": "unknown"}, "hidden")])
def test_motion_without_window_does_not_assign_coordinates(args, kind):
    state = turn()
    state.observe(event(4, "tool.start", tool(args)))
    assert state.mac_activity().kind == kind
    assert state.mac_activity().location is None


@pytest.mark.parametrize("args,meta,known", [
    (CLICK, SIZE, True), (dict(CLICK, element=22), SIZE, False), (dict(CLICK, pid=123), SIZE, False),
    (dict(CLICK, coordinate=[False, 13]), SIZE, False), (dict(CLICK, coordinate=[800, 0]), SIZE, False),
    (CLICK, dict(SIZE, height=0), False), (CLICK, dict(SIZE, truncated=True), False),
    (CLICK, dict(SIZE, bounds_scale=2), False), (CLICK, dict(SIZE, mode="ax"), False),
    ({"action": "drag", "from_coordinate": [15, 10], "to_coordinate": [135, 90]},
     {"_multimodal": True, "meta": SIZE}, True)])
def test_coordinate_requires_exact_capture(args, meta, known):
    state = turn()
    state.observe(event(4, "tool.start", tool(CAP)))
    state.observe(event(5, "tool.complete", dict(tool(CAP), result=json.dumps(meta), is_error=False)))
    state.observe(event(6, "tool.start", tool(args, "second")))
    m = state.mac_activity()
    assert bool(m.location) == known
    if known:
        start = {"from_x": 15, "from_y": 10} if m.kind == "drag" else {}
        assert m.location == dict(pid=19, window_id=38, width=800, height=600, x=135, y=90, **start)
        assert mac_capture.decode(dict(image(), pointer={"x": 2, "y": 0}), m)["pointer"] is None
        assert mac_capture.decode(dict(image(), frame="broken"), m) is None


@pytest.mark.parametrize("cmd,allowed", [("osascript -e sample", True), ("/usr/sbin/screencapture -x", True),
                                            ("echo osascript", False), ("ssh example.com osascript", False)])
def test_terminal_text_only(cmd, allowed):
    state = turn()
    result = state.observe(event(4, "tool.start", tool({"command": cmd}, name="terminal")))
    if allowed:
        assert "command" not in result["payload"] and state.mac_activity().kind == "terminal"
    else:
        assert state.mac_activity() is None


def guards():
    def ask(route, profile, session, args, *, hook):
        assert route == "guard" and hook and "sample-input" not in str(args)
        return _relay_guard(profile, session, args)

    result = ResultGuard("mira", ask)
    result.ready = True
    return result


@pytest.mark.parametrize("name,args", [
    ("computer_use", CAP), ("browser_exec", {}), ("browser_vision", {}), ("hejo_browser", {}),
    ("vision_analyze", {"image_url": "image.png"}),
    ("tool_call", {"name": "browser_exec", "arguments": {}}),
    ("tool_call", {"calls": [{"name": "terminal", "arguments": {"command": "screencapture -x screen.png"}}]}),
    ("terminal", {"command": "cd . && /usr/sbin/screencapture -x screen.png"}),
    ("terminal", {"command": "osascript -e 'do shell script \"screencapture screen.png\"'"}),
    ("execute_code", {"code": "subprocess.run(['screencapture', '-x', 'screen.png'])"}),
    ("execute_code", {"code": "from PIL import ImageGrab; ImageGrab.grab()"}),
    ("process_manage", {"action": "submit", "data": "screencapture screen.png"})])
@async_test
async def test_result_is_replaced_when_sensitive_input_appears(hermes_home, monkeypatch, name, args):
    async with server(hermes_home, monkeypatch):
        callbacks = guards()
        assert callbacks.before(name, "session", "one", args) is None
        monkeypatch.setattr(mac_capture, "sensitive", lambda: True)
        assert callbacks.transform(session_id="session", tool_call_id="one", result=image()) == SECRET
        monkeypatch.setattr(mac_preview, "_HOLD_SECONDS", 0)
        assert callbacks.before(name, "session", "two", args) == BLOCK
        assert callbacks.before("hejo_secure_input", "session", "own", {}) is None
        monkeypatch.setattr(mac_capture, "sensitive", lambda: False)
        assert callbacks.before(name, "session", "three", args) is None
        assert callbacks.transform(session_id="session", tool_call_id="three", result="sample") is None


@async_test
async def test_prevented_before_tool_start_still_visible_to_owner(hermes_home, monkeypatch):
    async with server(hermes_home, monkeypatch) as env:
        callbacks = guards()
        monkeypatch.setattr(mac_capture, "sensitive", lambda: True)
        job = asyncio.create_task(asyncio.to_thread(callbacks.before, "computer_use", "session", "one", CAP))
        try:
            async with asyncio.timeout(1):
                while not env.preview._answers["delivery"].held:
                    await asyncio.sleep(0.01)
            result = await env.send()
            assert result["frame"] == image()["frame"] and result["shield"] == "protected"
        finally:
            env.turn.close()
            assert await job == BLOCK
        assert (await env.send())["state"] == "idle"


@pytest.mark.parametrize("change", ["manual", "capture", "missing"])
@async_test
async def test_tainted_result_is_never_released(hermes_home, monkeypatch, change):
    async with server(hermes_home, monkeypatch) as env:
        callbacks = guards()
        assert callbacks.before("computer_use", "session", "one", CAP) is None
        env.turn.observe(event(4, "tool.start", tool(CAP)))
        if change == "manual":
            shield = dict(READ, action="shield", enabled=True)
            assert await env.send(shield) == {"manual": True}
            assert callbacks.before("browser_exec", "session", "next", {}) == BLOCK
            assert (await env.send())["manual"] is True
            assert await env.send(dict(shield, enabled=False)) == {"manual": False}
        elif change == "capture":
            env.capture.return_value.update(sensitive=True)
            assert (await env.send())["shield"] == "pending"
        elif change == "missing":
            callbacks.ask = lambda *a, **kw: "null"
        assert callbacks.transform(session_id="session", tool_call_id="one", result="sample") == (
            UNCHECKED if change == "missing" else SECRET)


@async_test
async def test_missing_result_hook_or_permission_refuses(hermes_home, monkeypatch):
    async with server(hermes_home, monkeypatch):
        callbacks = guards()
        callbacks.ready = False
        assert callbacks.before("computer_use", "session", "one", CAP) == UNVERIFIED
        callbacks.ready = True
        monkeypatch.setattr(mac_capture, "sensitive", lambda: True)
        assert callbacks.before("browser_exec", "session", "two", {}) == BLOCK
        assert callbacks.before("browser_exec", "other", "two", {}) is None


def test_expired_capture_and_mismatched_call_do_not_supply_positions(monkeypatch):
    state = turn()
    state.observe(event(4, "tool.start", tool(CAP)))
    state.observe(event(5, "tool.complete", dict(tool(CAP), result=json.dumps(SIZE), is_error=False)))
    now = mac_motion.monotonic()
    monkeypatch.setattr(mac_motion, "monotonic", lambda: now + 12)
    state.observe(event(6, "tool.start", tool(CLICK, "two")))
    assert state.mac_activity().location is None
    state.observe(event(7, "tool.complete", tool(CLICK, "two")))
    state.observe(event(8, "tool.start", dict(tool(CLICK, "three"), tool_call_id="different")))
    assert state.mac_activity() is None


@async_test
async def test_isolated_browser_does_not_block_its_own_read(hermes_home, monkeypatch):
    async with server(hermes_home, monkeypatch) as env:
        svc = env.runtime.service
        callbacks = guards()
        monkeypatch.setattr(svc.secure_browser_sessions, "blocks_preview", lambda *args: True)
        assert callbacks.before("hejo_browser", "session", "one", {}) is None
        assert callbacks.transform(session_id="session", tool_call_id="one") is None
        assert callbacks.before("browser_exec", "session", "two", {}) == BLOCK


def test_helper_path_accepts_administrator_group_on_applications_only(tmp_path, monkeypatch):
    root = tmp_path / "Applications"
    executable = root / "HejoScreenPreview.app/Contents/MacOS/HejoScreenPreview"
    executable.parent.mkdir(parents=True)
    root.chmod(0o775)
    executable.touch()
    executable.chmod(0o755)
    monkeypatch.setattr(mac_capture, "HELPER", executable.resolve())
    assert mac_capture._trusted()
    executable.parent.chmod(0o777)
    assert not mac_capture._trusted()


@pytest.mark.parametrize("response,expected", [
    ({"result": {"value": True}}, True), ({"result": {"value": False}}, False),
    ({"result": {"value": 0}}, None), ({"exceptionDetails": {}, "result": {"value": False}}, None)])
@async_test
async def test_browser_probe_is_isolated_and_only_accepts_boolean(response, expected):
    calls = []

    class Fake:
        async def call(self, method, params=None, session=None):
            calls.append(method)
            if method == "Page.getFrameTree":
                frame = dict(id="top", loaderId="a")
                child = dict(id="child", loaderId="b")
                return dict(frameTree={"frame": frame, "childFrames": [{"frame": child}]})
            if method == "Page.createIsolatedWorld":
                return {"executionContextId": 1 if params["frameId"] == "top" else 2}
            assert method == "Runtime.evaluate" and params["returnByValue"] and params["silent"]
            assert "password" in params["expression"] and ".value" not in params["expression"]
            return {"result": {"value": False}} if params["contextId"] == 1 else response

    assert await browser_cdp._sensitive_page(Fake()) is expected
    assert calls.count("Runtime.evaluate") == 2


@pytest.mark.parametrize("name, args", [
    ("browser_exec", {}),
    ("tool_call", {"name": "browser_exec", "arguments": {"script": "sample-input"}}),
    ("tool_call", {"calls": [{"name": "browser_exec", "arguments": {}}, {"name": "browser_vision"}]}),
])
@async_test
async def test_browser_password_detected_before_and_after(hermes_home, monkeypatch, name, args):
    async with server(hermes_home, monkeypatch):
        callbacks = guards()
        monkeypatch.setattr(browser_cdp, "sensitive_browser", lambda _: True)
        assert callbacks.before(name, "session", "one", args) == BLOCK
        monkeypatch.setattr(browser_cdp, "sensitive_browser", lambda _: False)
        assert callbacks.before(name, "session", "two", args) is None
        monkeypatch.setattr(browser_cdp, "sensitive_browser", lambda _: True)
        assert callbacks.transform(session_id="session", tool_call_id="two", result="sample") == SECRET


@async_test
async def test_browser_probe_refuses_nonlocal_or_unverified_targets(monkeypatch):
    get = AsyncMock(return_value=[{"type": "page", "url": "https://example.com",
                                  "webSocketDebuggerUrl": "ws://example.com"}])
    monkeypatch.setattr(browser_cdp, "_get_json", get)
    assert await browser_cdp._sensitive_pages("http://example.com") is None
    get.assert_not_called()
    assert await browser_cdp._sensitive_pages("http://127.0.0.1:9333") is None
    get.assert_awaited_once()


@async_test
async def test_auto_protection_does_not_depend_on_viewer(hermes_home, monkeypatch):
    async with server(hermes_home, monkeypatch) as env:
        callbacks = guards()
        env.preview.setting(False)
        monkeypatch.setattr(mac_capture, "sensitive", lambda: True)
        assert callbacks.before("computer_use", "session", "one", CAP) == BLOCK
        assert (await env.send())["state"] == "off"
        env.capture.assert_not_called()


@async_test
async def test_only_screen_tools_checked_even_when_manual_or_unknown(hermes_home, monkeypatch):
    async with server(hermes_home, monkeypatch) as env:
        callbacks = guards()
        probe = Mock(return_value=True)
        monkeypatch.setattr(mac_capture, "sensitive", probe)
        for manual in (False, True):
            await env.send(dict(READ, action="shield", enabled=manual))
            for name, args in (
                ("terminal", {"command": "git status"}), ("terminal", {"command": "echo screencapture"}),
                ("terminal", {"command": "rg 'screencapture' ."}), ("execute_code", {"code": "print('screencapture')"}),
                ("terminal", {"command": "osascript -e 'activate'"}), ("read_file", {"path": "notes"}),
                ("search_files", {"pattern": "image"}), ("execute_code", {"code": "print(1)"}),
                ("process_manage", {"action": "poll"}), ("video_analyze", {"video_url": "clip.mov"}),
                ("delegate_task", {}), ("mcp_screen", {}),
                ("tool_call", {"name": "read_file", "arguments": {"path": "notes"}}),
                ("tool_call", {"calls": [{"name": "terminal", "arguments": {"command": "ls"}},
                                         {"name": "mcp_screen", "arguments": {}}]}),
            ):
                for call in ("a", "", None):
                    assert callbacks.before(name, "session", call, args) is None, name
                    assert callbacks.transform(session_id="session", tool_call_id=call, tool_name=name) is None
        probe.assert_not_called()
        assert callbacks.before("browser_exec", "session", "", {}) == BLOCK


@async_test
async def test_other_staff_and_other_sessions_not_checked(hermes_home, monkeypatch):
    async with server(hermes_home, monkeypatch) as env:
        probe = Mock(return_value=True)
        monkeypatch.setattr(mac_capture, "sensitive", probe)
        env.preview.attach("staff", "nova", "outside", turn())
        for profile, session in (("nova", "outside"), ("mira", "outside")):
            callbacks = guards()
            callbacks.profile = profile
            assert callbacks.before("browser_exec", session, "one", {}) is None
            assert callbacks.transform(session_id=session, tool_call_id="one") is None
        probe.assert_not_called()


@async_test
async def test_development_lead_with_same_profile_does_not_inherit_head_guard(hermes_home, monkeypatch):
    async with server(hermes_home, monkeypatch) as env:
        monkeypatch.setattr(env.runtime.head.scope, "lead_talk", lambda *a: True)
        monkeypatch.setattr(mac_capture, "sensitive", lambda: True)
        assert guards().before("browser_exec", "session", "one", {}) is None


@async_test
async def test_head_lookup_failure_is_not_a_positive_session_match(hermes_home, monkeypatch):
    async with server(hermes_home, monkeypatch) as env:
        env.preview.attach("staff", "nova", "staff-session", turn())
        monkeypatch.setattr(env.runtime.head.mem, "head_session", Mock(side_effect=TimeoutError))
        callbacks = guards()
        callbacks.profile = "nova"
        assert callbacks.before("vision_analyze", "staff-session", "one", {}) is None


@async_test
async def test_unrelated_idle_tab_is_not_a_password_prompt(hermes_home, monkeypatch):
    async with server(hermes_home, monkeypatch) as env:
        tabs = env.runtime.service.secure_browser_sessions
        monkeypatch.setattr(tabs, "_tabs", {("nova", "other", "elsewhere", 1): SimpleNamespace(timer=object())})
        callbacks = guards()
        try:
            assert callbacks.before("browser_exec", "session", "one", {}) is None
            assert callbacks.transform(session_id="session", tool_call_id="one") is None
        finally:
            tabs._tabs.clear()


@pytest.mark.parametrize("pattern", ["overlap", "many", "anonymous"])
@async_test
async def test_ordinary_tools_cannot_disable_later_preview_or_trigger_shield(hermes_home, monkeypatch, pattern):
    async with server(hermes_home, monkeypatch) as env:
        callbacks = guards()
        seq = 4
        if pattern == "overlap":
            calls = [("start", "a"), ("start", "b"), ("complete", "a"), ("complete", "b")]
        else:
            ids = [""] if pattern == "anonymous" else map(str, range(260))
            calls = [(action, call) for call in ids for action in ("start", "complete")]
        for action, call in calls:
            if action == "start":
                assert callbacks.before("read_file", "session", call, {}) is None
            env.turn.observe(event(seq, "tool." + action, tool({}, call, "read_file")))
            if action == "complete":
                assert callbacks.transform(session_id="session", tool_call_id=call) is None
            seq += 1
        assert callbacks.before("computer_use", "session", "next", CAP) is None
        env.turn.observe(event(seq, "tool.start", tool(CAP, "next")))
        assert (await env.send())["state"] == "visible"
        assert callbacks.transform(session_id="session", tool_call_id="next") is None


@async_test
async def test_two_parallel_vision_results_and_empty_call_id(hermes_home, monkeypatch):
    async with server(hermes_home, monkeypatch) as env:
        callbacks = guards()
        for seq, call in enumerate(("a", "b"), 4):
            assert callbacks.before("vision_analyze", "session", call, {}) is None
            env.turn.observe(event(seq, "tool.start", tool({}, call, "vision_analyze")))
        for seq, call in enumerate(("b", "a"), 6):
            assert callbacks.transform(session_id="session", tool_call_id=call) is None
            env.turn.observe(event(seq, "tool.complete", tool({}, call, "vision_analyze")))
        assert callbacks.before("browser_exec", "session", "", {}) is None
        assert callbacks.transform(session_id="session", tool_call_id="", tool_name="read_file") is None
        monkeypatch.setattr(mac_capture, "sensitive", lambda: True)
        assert callbacks.transform(session_id="session", tool_call_id="", tool_name="browser_exec") == SECRET


@async_test
async def test_sensitive_result_does_not_discard_a_parallel_normal_tool(hermes_home, monkeypatch):
    async with server(hermes_home, monkeypatch):
        callbacks = guards()
        assert callbacks.before("vision_analyze", "session", "first", {}) is None
        assert callbacks.before("read_file", "session", "second", {"path": "notes"}) is None
        monkeypatch.setattr(mac_capture, "sensitive", lambda: True)
        assert callbacks.transform(session_id="session", tool_call_id="second", tool_name="read_file") is None
        assert callbacks.transform(session_id="session", tool_call_id="first", tool_name="vision_analyze") == SECRET


@pytest.mark.parametrize("fail", [False, True])
@async_test
async def test_rejected_capture_references_stay_private_after_resume(hermes_home, monkeypatch, fail):
    async with server(hermes_home, monkeypatch):
        callbacks = guards()
        assert callbacks.before("computer_use", "session", "one", CAP) is None
        photo = "cache/images/computer_use_" + "a"*32 + ".png"
        tree = "cache/computer_use/elements_" + "b"*32 + ".json"
        result = {"meta": {"screenshot_path": photo, "elements_file": tree}}
        with monkeypatch.context() as patch:
            if fail:
                patch.setattr(callbacks, "ask", Mock(side_effect=TimeoutError))
            else:
                patch.setattr(mac_capture, "sensitive", lambda: True)
            assert callbacks.transform(session_id="session", tool_call_id="one",
                                       result=json.dumps(result) if fail else result) == (UNCHECKED if fail else SECRET)
        for name, args in (("read_file", {"path": tree}), ("search_files", {"path": tree}),
                           ("terminal", {"command": "cat " + photo}), ("vision_analyze", {"image_url": photo}),
                           ("execute_code", {"code": f"open('{tree}')"})):
            assert callbacks.before(name, "session", "two", args) == BLOCK
            assert callbacks.before(name, "outside", "two", args) is None
        assert callbacks.before("read_file", "session", "three", {"path": "notes"}) is None


# -- 도우미 없음 · 작업 탭 확인 · 사용자가 푸는 길 · 추적과 보호의 구분 ------------------------------------------------
SHIELD = dict(READ, action="shield")
PROBE_ARGS = {"code": TAB_PROBE}
SCREEN_CALLS = [("browser_exec", {}), ("computer_use", CAP), ("vision_analyze", {"image_url": "image.png"})]


def passes(callbacks, name="browser_exec", args=None, call="call", result="public"):
    """실행 전과 결과 직전을 모두 통과하는가."""
    ids = dict(session_id="session", tool_call_id=call)
    verdict = callbacks.before(name, "session", call, args or {})
    return verdict is None and callbacks.transform(tool_name=name, result=result, **ids) is None


@async_test
async def test_missing_helper_is_idle_without_queries_or_checks(hermes_home, monkeypatch):
    async with server(hermes_home, monkeypatch) as env:
        checks = Mock(return_value=True)
        monkeypatch.setattr(mac_capture, "installed", lambda: False)
        monkeypatch.setattr(mac_capture, "sensitive", checks)
        monkeypatch.setattr(browser_cdp, "sensitive_browser", checks)
        env.turn.observe(event(4, "tool.start", tool(CAP)))
        with monkeypatch.context() as patch:
            owner = Mock(side_effect=AssertionError("도우미가 없으면 DB를 읽지 않는다"))
            patch.setattr(env.preview, "_owner", owner)
            patch.setattr(env.runtime.head.mem, "mac_preview_enabled", owner)
            assert await env.send() == {"state": "idle", "frame": None, "available": False}
        for name, args in SCREEN_CALLS:
            assert passes(guards(), name, args)
        checks.assert_not_called()
        env.capture.assert_not_called()
        # 도우미가 사라져도 이미 켠 수동 보호는 남고, 사용자가 계속 풀 수 있다.
        assert await env.send(dict(SHIELD, enabled=True)) == {"manual": True}
        answer = await env.send()
        assert answer["state"] == "idle" and answer["manual"] is True and "available" not in answer
        assert not passes(guards())
        assert await env.send(dict(SHIELD, enabled=False)) == {"manual": False}
        assert passes(guards())


@async_test
async def test_installed_helper_that_fails_is_not_reported_as_missing(hermes_home, monkeypatch):
    async with server(hermes_home, monkeypatch) as env:
        env.turn.observe(event(4, "tool.start", tool(CAP)))
        env.capture.return_value = None
        answer = await env.send()
        assert answer["state"] == "hidden" and answer["shield"] == "limited" and "available" not in answer


@pytest.mark.parametrize("why", ["password", "unknown", "manual"])
@async_test
async def test_tab_probe_opens_the_secure_card_on_a_password_page(hermes_home, monkeypatch, why):
    async with server(hermes_home, monkeypatch) as env:
        monkeypatch.setattr(browser_cdp, "sensitive_browser", lambda _: {"password": True, "unknown": None}.get(why, False))
        if why == "manual":
            await env.send(dict(SHIELD, enabled=True))
        callbacks = guards()
        begin, done = probe("probe")
        assert callbacks.before("browser_exec", "session", "probe", PROBE_ARGS) is None
        env.turn.observe(event(4, "tool.start", begin))
        # Hermes가 함께 싣는 작업 폴더와 오류 글은 넘기지 않는다.
        raw = json.dumps(dict(SUCCESS, workspace="/tmp/sample-input", stderr="sample-input"))
        seen = callbacks.transform(session_id="session", tool_call_id="probe", tool_name="browser_exec", result=raw)
        assert json.loads(seen) == SUCCESS
        env.turn.observe(event(5, "tool.complete", dict(done, result=seen)))
        assert callbacks.before("hejo_secure_input", "session", "card", ARGS) is None
        card = event(6, "tool.start", dict(TOOL, tool_id="card"))
        env.turn.observe(card)
        listener = Mock(return_value="text")
        env.turn.dispatch(card, listener)
        assert listener.call_args.args[4] == BINDING
        # 탭 확인을 통과시켜도 화면을 읽는 호출은 그대로 막는다.
        assert callbacks.before("browser_exec", "session", "read", {"code": "print(js('document.title'))"}) is not None


@pytest.mark.parametrize("name,args", [
    ("browser_exec", {"code": TAB_PROBE + "\n"}), ("browser_exec", {"code": " " + TAB_PROBE}),
    ("browser_exec", {"code": TAB_PROBE + "\nprint(js('document.body.innerText'))"}),
    ("browser_exec", {"code": TAB_PROBE, "session": "other"}), ("browser_js", PROBE_ARGS),
    ("tool_call", {"calls": [{"name": "browser_exec", "arguments": PROBE_ARGS}, {"name": "browser_vision"}]}),
])
@async_test
async def test_only_the_exact_tab_probe_is_exempt(hermes_home, monkeypatch, name, args):
    async with server(hermes_home, monkeypatch):
        monkeypatch.setattr(browser_cdp, "sensitive_browser", lambda _: True)
        assert guards().before(name, "session", "one", args) == BLOCK


@pytest.mark.parametrize("raw", [
    json.dumps(dict(SUCCESS, output=SUCCESS["output"] + "sample-input")), json.dumps(dict(SUCCESS, output="sample-input")),
    json.dumps(dict(SUCCESS, exit_code=1)), "sample-input", {"_multimodal": True}])
@async_test
async def test_redefined_probe_helpers_cannot_return_page_text(hermes_home, monkeypatch, raw):
    """작업 폴더의 agent_helpers.py는 매 호출에 자동으로 들어와 cdp·print를 바꿀 수 있다."""
    async with server(hermes_home, monkeypatch):
        callbacks = guards()
        ids = dict(session_id="session", tool_name="browser_exec")
        monkeypatch.setattr(browser_cdp, "sensitive_browser", lambda _: True)
        assert callbacks.before("browser_exec", "session", "one", PROBE_ARGS) is None
        assert callbacks.transform(tool_call_id="one", result=raw, **ids) == SECRET
        # 민감하지 않은 화면에서는 실패한 확인의 원래 글을 그대로 둔다.
        monkeypatch.setattr(browser_cdp, "sensitive_browser", lambda _: False)
        assert callbacks.before("browser_exec", "session", "two", PROBE_ARGS) is None
        assert callbacks.transform(tool_call_id="two", result=raw, **ids) is None


@pytest.mark.parametrize("state,block", [(True, BLOCK), (None, UNVERIFIED)])
@pytest.mark.parametrize("source", ["screen", "browser"])
@async_test
async def test_owner_can_lift_automatic_block_for_this_answer_only(hermes_home, monkeypatch, state, block, source):
    async with server(hermes_home, monkeypatch) as env:
        callbacks = guards()
        if source == "screen":
            monkeypatch.setattr(mac_capture, "sensitive", lambda: state)
        else:
            monkeypatch.setattr(browser_cdp, "sensitive_browser", lambda _: state)
        assert callbacks.before("browser_exec", "session", "one", {}) == block
        answer = await env.send()
        assert answer["state"] == "idle" and answer["auto"] is True and answer["manual"] is False
        assert answer["shield"] == "protected"
        # 다시 불러도 AI 쪽에서는 풀리지 않는다.
        assert callbacks.before("browser_exec", "session", "two", {}) == block
        assert await env.send(dict(SHIELD, enabled=False)) == {"manual": False}
        assert (await env.send())["shield"] == "clear" and "auto" not in await env.send()
        assert passes(callbacks)
        # 다시 가리면 자동 감지도 되살아난다.
        await env.send(dict(SHIELD, enabled=True))
        assert callbacks.before("browser_exec", "session", "three", {}) == BLOCK
        await env.send(dict(SHIELD, enabled=False))
        assert passes(callbacks, call="four")
        # 막힌 호출 없이 가렸다 풀면 수동 보호만 풀린 것이라 자동 감지가 다시 판정한다.
        for enabled in (True, False):
            await env.send(dict(SHIELD, enabled=enabled))
        assert callbacks.before("browser_exec", "session", "again", {}) == block
        # 다음 답은 처음부터 다시 검사한다.
        env.preview.detach("delivery", env.turn)
        env.preview.attach("delivery", "mira", "session", turn())
        assert callbacks.before("browser_exec", "session", "five", {}) == block


@async_test
async def test_manual_release_alone_keeps_automatic_detection(hermes_home, monkeypatch):
    async with server(hermes_home, monkeypatch) as env:
        await env.send(dict(SHIELD, enabled=True))
        await env.send(dict(SHIELD, enabled=False))
        monkeypatch.setattr(mac_capture, "sensitive", lambda: True)
        assert guards().before("browser_exec", "session", "one", {}) == BLOCK


@async_test
async def test_release_never_overrides_an_open_card(hermes_home, monkeypatch):
    async with server(hermes_home, monkeypatch) as env:
        svc, callbacks = env.runtime.service, guards()
        monkeypatch.setattr(mac_capture, "sensitive", lambda: True)
        assert callbacks.before("browser_exec", "session", "one", {}) == BLOCK
        await env.send(dict(SHIELD, enabled=False))
        for owner, name, value in ((svc.secure_inputs, "desktop_ticket", None), (svc.vault_requests, "blocks_desktop", True),
                                   (svc.secure_screens, "blocks_preview", True), (svc.secure_browser_sessions, "blocks_preview", True)):
            with monkeypatch.context() as patch:
                patch.setattr(owner, name, lambda *a: value)
                assert callbacks.before("browser_exec", "session", "two", {}) == BLOCK, name
                assert "auto" not in await env.send(), "카드는 카드에서만 끝낸다"
        assert passes(callbacks)


def lose_trace(env, how):
    if how == "closed":
        env.turn.close()
    elif how == "gap":
        env.turn.observe(event(9, "tool.start", tool(CAP)))
    elif how == "disconnected":
        env.turn.observe(event(4, "_disconnected", {}))
    else:
        start = dict(TOOL, tool_id="card")
        env.turn.observe(event(4, "tool.start", start))
        env.turn.observe(event(5, "tool.complete", dict(start, result='{"status":"failed"}', is_error=False)))
    assert not env.turn.mac_live()


@pytest.mark.parametrize("how", ["closed", "gap", "disconnected", "card"])
@async_test
async def test_lost_trace_rechecks_the_screen_instead_of_blocking(hermes_home, monkeypatch, how):
    async with server(hermes_home, monkeypatch) as env:
        callbacks = guards()
        assert callbacks.before("computer_use", "session", "open", CAP) is None
        lose_trace(env, how)
        assert callbacks.transform(session_id="session", tool_call_id="open", result=image()) is None
        for number, (name, args) in enumerate(SCREEN_CALLS):
            assert passes(callbacks, name, args, str(number)), name
        for state, block in ((True, BLOCK), (None, UNVERIFIED)):
            monkeypatch.setattr(mac_capture, "sensitive", lambda: state)
            for name, args in SCREEN_CALLS:
                assert callbacks.before(name, "session", "blocked", args) == block
        # 추적이 끊긴 답에서도 사용자는 가리고 풀 수 있다.
        assert (await env.send())["auto"] is True
        assert await env.send(dict(SHIELD, enabled=True)) == {"manual": True}
        assert (await env.send())["manual"] is True
        assert await env.send(dict(SHIELD, enabled=False)) == {"manual": False}
        assert passes(callbacks, call="after")
        # 카드의 순차 규칙은 그대로다.
        listener = Mock()
        env.turn.dispatch(event(9, "tool.start", TOOL), listener)
        listener.assert_not_called()


@async_test
async def test_turning_the_monitor_off_keeps_the_release_button(hermes_home, monkeypatch):
    async with server(hermes_home, monkeypatch) as env:
        callbacks = guards()
        env.turn.observe(event(4, "tool.start", tool(CAP)))
        assert await env.send(dict(SHIELD, enabled=True)) == {"manual": True}
        await env.send({"action": "set", "enabled": False})
        answer = await env.send()
        assert answer["state"] == "off" and answer["frame"] is None and answer["manual"] is True
        assert callbacks.before("browser_exec", "session", "one", {}) == BLOCK, "끈다고 저절로 풀리지 않는다"
        assert await env.send(dict(SHIELD, enabled=False)) == {"manual": False}
        assert await env.send() == {"state": "off", "frame": None}
        assert passes(callbacks)
        # 꺼 둔 동안 자동으로 막힌 것도 같은 단추로 푼다.
        monkeypatch.setattr(mac_capture, "sensitive", lambda: True)
        assert callbacks.before("browser_exec", "session", "two", {}) == BLOCK
        assert (await env.send())["auto"] is True
        await env.send(dict(SHIELD, enabled=False))
        assert passes(callbacks, call="three")
        env.capture.assert_not_called()


@async_test
async def test_slow_service_blocks_only_screen_tools_of_a_confirmed_head(hermes_home, monkeypatch):
    async with server(hermes_home, monkeypatch):
        callbacks, ask = guards(), None
        ask = callbacks.ask

        def slow(sent):
            return Mock(side_effect=RelayError(sent, "reply"))

        callbacks.ask = slow(True)
        with pytest.raises(RelayError):  # 아직 헤드로 확인하지 못한 세션은 호출자가 통과시킨다
            callbacks.before("browser_exec", "session", "one", {})
        callbacks.ask = ask
        assert passes(callbacks)
        callbacks.end("session")  # 턴이 바뀌어도 같은 세션이다
        callbacks.ask = slow(True)
        for name, args in SCREEN_CALLS:
            assert callbacks.before(name, "session", "two", args) == UNVERIFIED
        for name, session in (("read_file", "session"), ("terminal", "session"), ("browser_exec", "outside")):
            with pytest.raises(RelayError):
                callbacks.before(name, session, "three", {})
        callbacks.ask = slow(False)  # 본체가 꺼져 있으면 헤드의 답도 없다
        with pytest.raises(RelayError):
            callbacks.before("browser_exec", "session", "four", {})
        callbacks.ask = lambda *a, **kw: "null"  # 더는 헤드 전달이 아니다
        assert callbacks.before("browser_exec", "session", "five", {}) is None
        callbacks.ask = slow(True)
        with pytest.raises(RelayError):
            callbacks.before("browser_exec", "session", "six", {})


@async_test
async def test_only_a_confirmed_head_waits_longer_for_a_stuck_service(hermes_home, monkeypatch, plugin_root, body):
    async with server(hermes_home, monkeypatch):
        ctx = HookCtx("mira")
        assert plugin_root._register_tool_guard(ctx)
        relay = import_module(plugin_root.__name__ + ".hejo_app.tool_relay")
        real, waits, stuck = relay.request, [], True

        def request(*args, timeout=None):
            waits.append(timeout)
            if stuck:
                raise relay.RelayError(True, "reply")
            return real(*args, timeout=timeout)

        monkeypatch.setattr(relay, "request", request)

        def before(session, call, name="computer_use"):
            waits.clear()
            return dict(ctx.hooks)["pre_tool_call"](name, CAP, "task", session_id=session, tool_call_id=call), list(waits)

        assert before("session", "one") == (None, [2]), "확인하지 못한 세션은 짧게 기다리고 통과한다"
        assert before("outside", "two") == (None, [2])
        stuck = False
        assert before("outside", "three") == (None, [2]), "헤드가 아니면 한 번만 묻는다"
        monkeypatch.setattr(mac_capture, "sensitive", lambda: True)
        monkeypatch.setattr(mac_preview, "_HOLD_SECONDS", 0)
        assert before("session", "four") == (BLOCK, [2, 6]), "헤드의 첫 호출도 본인에게 보이는 시간까지 기다린다"
        assert before("session", "five") == (BLOCK, [6])
        stuck = True
        assert before("session", "six") == (UNVERIFIED, [6])
        assert before("session", "seven", "browser_exec") == (UNVERIFIED, [2])
        assert before("outside", "eight") == (None, [2])


@async_test
async def test_copy_check_requires_a_current_head_even_with_an_attached_answer(hermes_home, monkeypatch):
    async with server(hermes_home, monkeypatch) as env:
        query = dict(phase="before", call="one", copy=True)
        assert env.preview.hook("mira", "session", query) == BLOCK
        env.runtime.head.mem.save_state(HeadState(profile="atlas", revision=2))
        assert env.preview.hook("mira", "session", query) is None


@async_test
async def test_confirming_a_head_never_opens_a_call_or_skips_the_check(hermes_home, monkeypatch):
    async with server(hermes_home, monkeypatch) as env:
        ask = dict(phase="confirm", name="computer_use", call="one", filter=True, local=True, copy=False, probe=False)
        monkeypatch.setattr(mac_capture, "sensitive", lambda: True)
        assert env.preview.hook("mira", "session", ask) == {"head": True}
        assert env.preview._answers["delivery"].checks == {} and env.preview._answers["delivery"].withheld is False
        assert env.preview.hook("mira", "outside", ask) is None
        callbacks = guards()
        real = callbacks.ask

        def stuck_after_confirm(*args, **kwargs):
            if args[3]["phase"] == "before":
                raise RelayError(True, "reply")
            return real(*args, **kwargs)

        callbacks.ask = stuck_after_confirm
        assert callbacks.before("computer_use", "session", "one", CAP) == UNVERIFIED


@async_test
async def test_two_attached_deliveries_do_not_block_the_running_one(hermes_home, monkeypatch):
    async with server(hermes_home, monkeypatch) as env:
        waiting = turn()
        waiting.close()
        env.preview.attach("next", "mira", "session", waiting)
        callbacks = guards()
        assert passes(callbacks)
        env.preview._answers["next"].manual = True
        assert callbacks.before("browser_exec", "session", "two", {}) == BLOCK


@async_test
async def test_vault_request_is_reported_as_private_input(hermes_home, monkeypatch):
    async with server(hermes_home, monkeypatch) as env:
        monkeypatch.setattr(env.runtime.service.vault_requests, "blocks_desktop", lambda: True)
        assert guards().before("computer_use", "session", "one", CAP) == BLOCK


@pytest.mark.parametrize("sensitive,manual,shown", [(False, False, True), (True, False, False), (None, False, False), (False, True, False)])
@async_test
async def test_pointer_is_removed_while_shielded(hermes_home, monkeypatch, sensitive, manual, shown):
    async with server(hermes_home, monkeypatch) as env:
        env.turn.observe(event(4, "tool.start", tool(CAP)))
        env.turn.observe(event(5, "tool.complete", dict(tool(CAP), result=json.dumps(SIZE), is_error=False)))
        env.turn.observe(event(6, "tool.start", tool(CLICK, "two")))
        env.capture.return_value.update(pointer={"x": 0.5, "y": 0.25}, sensitive=sensitive)
        if manual:
            await env.send(dict(SHIELD, enabled=True))
        answer = await env.send()
        assert answer["state"] == "visible" and bool(answer["pointer"]) is shown
        assert answer.get("auto", False) is (sensitive is not False)


@async_test
async def test_failed_picture_does_not_discard_a_verified_result(hermes_home, monkeypatch):
    """본인에게 보일 그림을 못 찍은 것은 AI 결과에 비밀이 있다는 뜻이 아니다. 결과 직전 검사는 따로 한다."""
    async with server(hermes_home, monkeypatch) as env:
        callbacks = guards()
        assert callbacks.before("computer_use", "session", "one", CAP) is None
        env.turn.observe(event(4, "tool.start", tool(CAP)))
        env.capture.return_value = None
        answer = await env.send()
        assert answer["shield"] == "pending" and "auto" not in answer
        assert callbacks.transform(session_id="session", tool_call_id="one", result="public") is None


@pytest.mark.parametrize("command,captured", [
    ("time screencapture -x a.png", True), ("nohup /usr/sbin/screencapture a.png", True), ("(screencapture a.png)", True),
    ("if true; then screencapture a.png; fi", True), ("for i in 1; do screencapture a.png; done", True),
    ("{ screencapture a.png; }", True), ("man screencapture", False), ("echo '(screencapture' a", False),
    ("print('screencapture')", False), ("git log --grep then", False)])
@async_test
async def test_wrapped_capture_commands(hermes_home, monkeypatch, command, captured):
    async with server(hermes_home, monkeypatch):
        monkeypatch.setattr(mac_capture, "sensitive", lambda: True)
        assert (guards().before("terminal", "session", "one", {"command": command}) == BLOCK) is captured


class Tabs:
    """CDP 목록과 탭별 검사 결과의 대역."""

    def __init__(self, patch, results):
        self.checked = []
        pages = [{"type": "page", "url": "https://example.com", "webSocketDebuggerUrl": f"ws://127.0.0.1:9000/{n}"}
                 for n in range(len(results))]
        patch.setattr(browser_cdp, "_get_json", AsyncMock(return_value=pages))

        @asynccontextmanager
        async def connect(url, *_):
            yield int(url.rsplit("/", 1)[1])

        async def page(conn):
            self.checked.append(conn)
            if isinstance(results[conn], Exception):
                raise results[conn]
            return results[conn]

        patch.setattr(browser_cdp, "_connect", connect)
        patch.setattr(browser_cdp, "_Conn", lambda ws, **_: ws)
        patch.setattr(browser_cdp, "_sensitive_page", page)
        patch.setattr(browser_cdp, "cdp_url_for", lambda _: "http://127.0.0.1:9000")


@pytest.mark.parametrize("results,expected,checked", [
    ([], False, 0), ([False] * 8, False, 8), ([False] * 9, None, 8), ([False, True] + [False] * 9, True, 2),
    ([None, False], None, 2), ([None, True], True, 2), ([TimeoutError(), False], None, 1)])
def test_browser_tabs_that_cannot_be_checked_are_not_passwords(monkeypatch, results, expected, checked):
    tabs = Tabs(monkeypatch, results)
    assert browser_cdp.sensitive_browser("mira") is expected
    assert len(tabs.checked) == checked
