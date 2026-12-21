"""기존 HTTPS 탭 → 별도 프로세스 도구 → 웹 API → 같은 문서의 실제 입력."""

import asyncio
from unittest.mock import Mock

import httpx
import pytest

from harness import MOUNT_PREFIX, async_test
from hejo_app.head import browser_cdp, secure_browser_session
from test_browser_direct_handoff import existing_tab
from test_secure_browser_handoff import gateway
from test_secure_input_browser import _evaluate


HTML = b"""<!doctype html><style>
body{height:3000px;margin:0}input{width:100%;height:90px;outline:none;caret-color:transparent}
</style><input id=field type=password><script>
window.taps = 0;
field.onclick = e => { if(e.isTrusted) taps++ };
</script>"""


@pytest.mark.parametrize("mode", ["screen", "keypad", "text"])
@async_test
async def test_existing_tab_only(tmp_path, monkeypatch, caplog, mode):
    hermes_home = tmp_path / "hermes_root"
    hermes_home.mkdir(mode=0o700)
    monkeypatch.setenv("HERMES_HOME", str(hermes_home))
    monkeypatch.delenv("HERMES_DASHBOARD_SESSION_TOKEN", raising=False)
    launch = Mock(side_effect=AssertionError("unexpected browser launch"))
    monkeypatch.setattr(secure_browser_session, "SecureBrowserRuntime", launch)
    async with existing_tab(HTML) as (conn, session, endpoint, binding):
        monkeypatch.setattr(browser_cdp, "cdp_url_for", lambda profile: endpoint)
        async with gateway(hermes_home) as (call, env, topic):
            paths = []

            async def authenticate(env, topic):
                [item] = (await env.ok(await env.get(f"/topics/{topic}/secure-inputs")))["items"]
                assert item["mode"] == "screen" and item["origin"] == "현재 탭"
                path = "/secure-inputs/" + item["id"]
                screen = path + "/screen"
                paths.append(screen)
                env.client.headers["X-Hejo-Control"] = "ab" * 32
                assert (await env.post(screen, {"start": "https://example.com"})).status_code == 400

                async def apply(**action):
                    response = await env.get(screen)
                    assert response.headers["cache-control"] == "no-store"
                    frame = await env.ok(response)
                    assert set(frame) == {"png", "width", "height", "frame_id", "origin"}
                    assert frame["origin"] == "https://example.com"
                    body = dict(frame_id=frame["frame_id"], **action)
                    if "x" in action:
                        async with httpx.AsyncClient(transport=httpx.ASGITransport(app=env.app),
                                                    base_url=env.client.base_url,
                                                    headers={"X-Hejo-Control": "cd" * 32}) as other:
                            for rejected in (
                                await other.get(MOUNT_PREFIX + screen),
                                await other.post(MOUNT_PREFIX + screen, json=body),
                                await other.post(MOUNT_PREFIX + path, json={"action": "done"}),
                            ):
                                assert rejected.status_code == 409
                                assert rejected.json()["error"]["code"] == "secure_input_stale"
                    assert await env.ok(await env.post(screen, body)) == {"applied": True}
                    assert (await env.post(screen, body)).status_code == 409

                await apply(x=.1, y=.03)
                await apply(text="synthetic-sample")
                await apply(key="Backspace")
                assert await _evaluate(conn, session, "field.value==='synthetic-sampl' && taps===1")
                await apply(scroll=300)
                for _ in range(50):
                    if await _evaluate(conn, session, "scrollY>0"):
                        break
                    await asyncio.sleep(.02)
                assert await _evaluate(conn, session, "scrollY>0")
                assert await env.ok(await env.post(path, {"action": "done"})) == {"state": "done"}

            args = {"mode": mode, "label": "인증"}
            assert await call("hejo_secure_input", args, authenticate, binding=binding) == {"status": "done"}
            assert (await env.get(paths[0])).status_code == 404
            frame = (await conn.call("Page.getFrameTree", {}, session))["frameTree"]["frame"]
            assert (frame["id"], frame["loaderId"]) == binding
            assert not env.runtime.service.secure_inputs.preview_allowed((endpoint, binding[0]))
            assert "synthetic-sample" not in caplog.text
            launch.assert_not_called()
