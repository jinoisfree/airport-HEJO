"""시험 브라우저의 기존 HTTPS 탭에 화면을 발급하고 탭 전환 뒤 입력을 차단한다."""

import asyncio
import base64
import json
import secrets
from contextlib import asynccontextmanager
from pathlib import Path
from tempfile import TemporaryDirectory

import pytest
from websockets.asyncio.client import connect

from harness import MOUNT_PREFIX, SseStream, async_test, messages
from hejo_app.head import browser_cdp
from hejo_app.head.browser_stream import MEDIA_TYPE
from test_secure_browser_handoff import gateway
from test_secure_input_browser import _EXCLUDED_PORTS, _browser, _evaluate, _executable


def _record(data: bytes):
    import struct

    size = struct.unpack(">I", data[:4])[0]
    length = struct.unpack(">I", data[4 + size:8 + size])[0]
    return json.loads(data[4:4 + size]), data[8 + size:8 + size + length]


async def _tab(conn, html):
    target = (await conn.call("Target.createTarget", {"url": "about:blank"}))["targetId"]
    await conn.call("Target.activateTarget", {"targetId": target})
    session = (await conn.call("Target.attachToTarget", {"targetId": target, "flatten": True}))["sessionId"]
    await conn.call("Fetch.enable", {}, session)
    url = "https://example.com/"
    await conn._ws.send(json.dumps({"id": -1, "method": "Page.navigate", "sessionId": session,
                                    "params": {"url": url}}))
    while True:
        event = json.loads(await conn._ws.recv())
        if event.get("method") == "Fetch.requestPaused" and event["sessionId"] == session:
            break
    assert event["params"]["request"]["url"] == url
    await conn.call("Fetch.fulfillRequest", {
        "requestId": event["params"]["requestId"], "responseCode": 200,
        "responseHeaders": [{"name": "Content-Type", "value": "text/html; charset=utf-8"}],
        "body": base64.b64encode(html).decode(),
    }, session)
    while not await _evaluate(conn, session, "location.href==='https://example.com/' && document.readyState==='complete'"):
        await asyncio.sleep(0.02)
    frame = (await conn.call("Page.getFrameTree", None, session))["frameTree"]["frame"]
    assert frame["id"] == target
    return session, (target, frame["loaderId"])


@asynccontextmanager
async def existing_tab(html: bytes):
    """외부 통신을 막은 새 시험 프로필에 합성 페이지를 먼저 열어 둔다."""
    executable = _executable()
    with TemporaryDirectory(dir="/tmp") as directory:
        profile = Path(directory).resolve() / "profile"
        with _browser(executable, profile) as proc:
            path = profile / "DevToolsActivePort"
            async with asyncio.timeout(15):
                while not path.exists() or len(lines := path.read_text().splitlines()) != 2:
                    assert proc.poll() is None
                    await asyncio.sleep(0.02)
            port, path = lines
            assert int(port) not in _EXCLUDED_PORTS and path.startswith("/devtools/browser/")
            address = f"127.0.0.1:{int(port)}"
            async with connect(f"ws://{address}{path}", proxy=None) as ws:
                conn = browser_cdp._Conn(ws)
                async with asyncio.timeout(10):
                    processes = (await conn.call("SystemInfo.getProcessInfo"))["processInfo"]
                    assert [p["id"] for p in processes if p["type"] == "browser"] == [proc.pid]
                    session, binding = await _tab(conn, html)
                yield conn, session, f"http://{address}", binding


async def take_preview(env, preview, *, frame=None):
    if frame is None:
        frame = await env.ok(await env.get(preview))
    env.client.headers["X-Hejo-Control"] = secrets.token_hex(32)
    response = await env.post(preview + "/control", {"action": "take", "frame_id": frame["frame_id"]})
    assert response.headers["cache-control"] == "no-store"
    assert await env.ok(response) == {"owner": "user"}


async def release_preview(env, preview):
    response = await env.post(preview + "/control", {"action": "release"})
    assert response.headers["cache-control"] == "no-store"
    assert await env.ok(response) == {"owner": "ai"}
    assert (await env.get(preview)).status_code == 409
    del env.client.headers["X-Hejo-Control"]


async def _switch_away(conn, session, html):
    async with asyncio.timeout(10):
        other, _ = await _tab(conn, html)
    if _executable().name in {"chrome-headless-shell", "headless_shell", "headless-shell"}:
        # 셸은 각 탭을 독립 창으로 취급해 자동으로 숨기지 않는다.
        await conn.call("Page.setWebLifecycleState", {"state": "frozen"}, session)
    assert await _evaluate(conn, session, "document.hidden || !document.hasFocus()")
    return other


async def _switch_tab_blocks_input(tmp_path, monkeypatch, *, secure, manual=False):
    root = tmp_path / "hermes_root"
    root.mkdir(mode=0o700)
    monkeypatch.setenv("HERMES_HOME", str(root))
    html = b'<!doctype html><input id=field style="caret-color:transparent"><script>field.focus()</script>'
    async with existing_tab(html) as (conn, session, endpoint, binding):
        monkeypatch.setattr(browser_cdp, "cdp_url_for", lambda _: endpoint)

        async def switch(env, topic):
            if secure:
                [item] = env.runtime.service.secure_inputs.list(topic)
                assert item["mode"] == "screen" and item["origin"] == "현재 탭"
                path = "/secure-inputs/" + item["id"]
                env.client.headers["X-Hejo-Control"] = "ab" * 32
                read = write = path + "/screen"
                error = "secure_input_stale"
            else:
                [delivery] = [m["delivery_id"] for m in await messages(env, topic) if m["author_kind"] == "agent"]
                read = f"/topics/{topic}/deliveries/{delivery}/browser-preview"
                write = read + "/input"
                error = "preview_stale"
                if manual:
                    await take_preview(env, read)
            frame = await env.ok(await env.get(read))
            assert await _evaluate(conn, session, "document.hasFocus() && document.activeElement===field")
            other = await _switch_away(conn, session, html)
            assert await _evaluate(conn, other, "document.hasFocus() && document.activeElement===field")
            sent = []
            original = browser_cdp._Conn.call

            async def observe(client, method, *args, **kwargs):
                if method.startswith("Input.") or method in {"Page.bringToFront", "Target.activateTarget"}:
                    sent.append(method)
                return await original(client, method, *args, **kwargs)

            monkeypatch.setattr(browser_cdp._Conn, "call", observe)
            if not secure:
                click = await env.post(read + "/click", {"frame_id": frame["frame_id"], "x": .3, "y": .1})
                assert click.status_code == 409 and click.json()["error"]["code"] == error
            body = {"frame_id": frame["frame_id"], "text": "synthetic"}
            response = await env.post(write, body)
            assert response.status_code == 409 and response.json()["error"]["code"] == error
            if secure:
                assert (await env.get(read)).status_code == 409
            assert await _evaluate(conn, other, "document.hasFocus()")
            assert not sent
            for tab in (session, other):
                assert await _evaluate(conn, tab, "field.value===''")
            if secure:
                await env.ok(await env.post(path + "/cancel", {}))
            elif manual:
                await release_preview(env, read)

        async with gateway(root) as (call, env, topic):
            if secure:
                args = {"mode": "keypad", "label": "인증"}
                assert await call("hejo_secure_input", args, switch, binding=binding) == {"status": "cancelled"}
            else:
                await switch(env, topic)
            assert not env.runtime.service.secure_inputs.list(topic)
        assert await _evaluate(conn, session, "field.value===''")


@pytest.mark.parametrize("secure", [True, False])
@async_test
async def test_wheel_after_tab_switch_or_return(tmp_path, monkeypatch, secure):
    root = tmp_path / "hermes_root"
    root.mkdir(mode=0o700)
    monkeypatch.setenv("HERMES_HOME", str(root))
    html = b'<!doctype html><body style="height:300vh"><script>window.count=0; onwheel=()=>count++</script>'
    async with existing_tab(html) as (conn, session, endpoint, binding):
        monkeypatch.setattr(browser_cdp, "cdp_url_for", lambda _: endpoint)

        async def check(env, read):
            write = read if secure else read + "/input"
            error = "secure_input_stale" if secure else "preview_stale"
            headers = {"Accept": MEDIA_TYPE, "X-Hejo-Control": env.client.headers["X-Hejo-Control"]}
            async with SseStream(env.app, MOUNT_PREFIX + read, headers=headers) as stream:
                assert stream.status == 200
                async with asyncio.timeout(10):
                    while True:
                        message = await stream._next_message()
                        assert message["type"] == "http.response.body" and message["more_body"]
                        frame, body = _record(message["body"])
                        if frame["kind"] == "state":
                            assert frame in ({"kind": "state", "state": "waiting"}, {"kind": "state"})
                            continue
                        if frame["kind"] == "display":
                            assert "frame_id" not in frame and body and frame["width"] > 0 and frame["height"] > 0
                            continue
                        assert frame["kind"] == "verified" and frame.get("frame_id") and body
                        assert frame["image"] == ("png" if secure else "jpeg")
                        assert frame.get("scroll_id") and frame.get("scroll_seq") == 0
                        break
                wheel = dict(scroll_id=frame["scroll_id"], scroll_seq=1, scroll=80, x=.5, y=.5)
                other = await _switch_away(conn, session, html)
                rejected = await env.post(write, wheel)
                assert rejected.status_code == 409 and rejected.json()["error"]["code"] == error
                assert await _evaluate(conn, other, "document.hasFocus()")
                if secure:
                    await env.ok(await env.post(read.removesuffix("/screen") + "/cancel", {}))
                    assert (await env.post(write, wheel)).status_code == 404
                else:
                    await release_preview(env, read)
                    env.client.headers["X-Hejo-Control"] = headers["X-Hejo-Control"]
                    assert (await env.post(write, wheel)).status_code == 409
            for tab in (session, other):
                assert await _evaluate(conn, tab, "[count,scrollY]") == [0, 0]

        async with gateway(root) as (call, env, topic):
            if not secure:
                [delivery] = [m["delivery_id"] for m in await messages(env, topic) if m["author_kind"] == "agent"]
                preview = f"/topics/{topic}/deliveries/{delivery}/browser-preview"
                await take_preview(env, preview)
                await check(env, preview)
                return

            async def help_user(env, topic):
                [item] = env.runtime.service.secure_inputs.list(topic)
                env.client.headers["X-Hejo-Control"] = secrets.token_hex(32)
                await check(env, "/secure-inputs/" + item["id"] + "/screen")

            args = {"mode": "screen", "label": "화면 도움"}
            assert await call("hejo_secure_input", args, help_user, binding=binding) == {"status": "cancelled"}


@async_test
async def test_changed_pixels_require_new_click_on_same_tab(tmp_path, monkeypatch):
    root = tmp_path / "hermes_root"
    root.mkdir(mode=0o700)
    monkeypatch.setenv("HERMES_HOME", str(root))
    html = b"""<!doctype html><body><script>
    window.events = [];
    for (const type of ['mousedown', 'mouseup', 'click'])
        document.addEventListener(type, e => { if (e.isTrusted) events.push(type) });
    </script>"""
    async with existing_tab(html) as (conn, session, endpoint, binding):
        monkeypatch.setattr(browser_cdp, "cdp_url_for", lambda _: endpoint)

        async def operate(env, topic):
            [item] = env.runtime.service.secure_inputs.list(topic)
            path = "/secure-inputs/" + item["id"]
            screen = path + "/screen"
            env.client.headers["X-Hejo-Control"] = secrets.token_hex(32)
            first = await env.ok(await env.get(screen))
            click = {"frame_id": first["frame_id"], "x": .5, "y": .5}
            # 같은 문서, 초점, 위치에서 픽셀만 바뀌어도 이전 입력은 폐기한다.
            await _evaluate(conn, session, "document.body.style.background = 'navy'")
            stale = await env.post(screen, click)
            assert stale.status_code == 409 and stale.json()["error"]["code"] == "secure_input_stale"
            fresh = await env.ok(await env.get(screen))
            assert fresh["frame_id"] != first["frame_id"] and fresh["png"] != first["png"]
            assert await _evaluate(conn, session, "events") == []
            click["frame_id"] = fresh["frame_id"]
            assert await env.ok(await env.post(screen, click)) == {"applied": True}
            assert (await env.post(screen, click)).status_code == 409
            assert await _evaluate(conn, session, "events") == ["mousedown", "mouseup", "click"]
            assert await env.ok(await env.post(path, {"action": "done"})) == {"state": "done"}

        async with gateway(root) as (call, env, topic):
            args = {"mode": "screen", "label": "화면 도움"}
            assert await call("hejo_secure_input", args, operate, binding=binding) == {"status": "done"}
        frame = (await conn.call("Page.getFrameTree", {}, session))["frameTree"]["frame"]
        assert (frame["id"], frame["loaderId"]) == binding


@async_test
async def test_switch_tab_blocks_input(tmp_path, monkeypatch):
    await _switch_tab_blocks_input(tmp_path, monkeypatch, secure=True)


@pytest.mark.parametrize("manual", [False, True])
@async_test
async def test_switch_tab_blocks_preview_input(tmp_path, monkeypatch, manual):
    await _switch_tab_blocks_input(tmp_path, monkeypatch, secure=False, manual=manual)
