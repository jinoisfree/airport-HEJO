"""실제 격리 Chromium, 웹 UI 라우터와 별도 프로세스의 등록 도구를 연결한다."""

import pytest

from harness import async_test, wait_for
from secure_browser_handoff import OPEN, READ, site
from test_secure_browser_handoff import gateway


@pytest.mark.parametrize("requested", ["screen", "keypad", "text"])
@async_test
async def test_exclusive_handoff(site, requested):
    async with gateway(site.root) as (call, env, topic):
        assert await call("hejo_browser", OPEN) == {"status": "ok"}
        assert await call("hejo_browser", {"action": "scroll", "delta": 100}) == {"status": "ok"}
        result = await call("hejo_browser", READ)
        [control] = result["controls"]
        assert result == {"status": "ok", "text": "prepare",
                          "controls": [{"label": "prepare", "ref": control["ref"]}]}
        click = {"action": "click", "ref": control["ref"]}
        assert await call("hejo_browser", click) == {"status": "ok"}
        [broker] = site.brokers
        previous = broker.connect_ai()
        [target] = previous.tabs()
        paths = []

        async def authenticate(env, topic):
            env.client.headers["X-Hejo-Control"] = "ab" * 32
            [item] = (await env.ok(await env.get(f"/topics/{topic}/secure-inputs")))["items"]
            assert item["mode"] == "screen" and item["origin"] == "격리 창"
            path = "/secure-inputs/" + item["id"]
            screen = path + "/screen"
            paths.append(screen)
            response = await env.get(screen)
            assert response.headers["cache-control"] == "no-store"
            frame = await env.ok(response)
            assert set(frame) == {"png", "width", "height", "frame_id", "origin"}
            assert frame["origin"] == site.origin
            assert (await env.post(screen, {"start": OPEN["url"]})).status_code == 400
            tap = dict(frame_id=frame["frame_id"], x=0.5, y=0.5)
            assert await env.ok(await env.post(screen, tap)) == {"applied": True}
            assert (await env.post(screen, tap)).status_code == 409
            fresh = await env.ok(await env.get(screen))
            body = dict(frame_id=fresh["frame_id"], text="sample")
            assert not site.hits
            assert await env.ok(await env.post(screen, body)) == {"applied": True}
            assert (await env.post(screen, body)).status_code == 409
            await wait_for(lambda: site.hits, timeout=3)
            with pytest.raises(PermissionError):
                previous.act(target, READ)
            with pytest.raises(PermissionError):
                broker.connect_ai()
            assert await env.ok(await env.post(path, {"action": "done"})) == {"state": "done"}

        args = {"mode": requested, "label": "인증"}
        assert await call("hejo_secure_input", args, authenticate) == {"status": "done"}
        assert (await env.get(paths[0])).status_code == 404
        with pytest.raises(PermissionError):
            broker.connect_ai()
        assert site.visits == ["/"] and site.hits == ["/hit"]
