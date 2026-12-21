"""같은 Chromium 탭 하나에서 기기 독점과 인증 종료 뒤의 AI 접근을 검사한다."""

import httpx
import pytest

from harness import MOUNT_PREFIX, async_test, wait_for
from secure_browser_handoff import OPEN, READ, site
from test_secure_browser_handoff import gateway


@pytest.mark.parametrize("result, allowed", [
    (b"<p>Finished</p>", True),
    (b"<p>Finished</p><input type=password hidden>", False),
])
@async_test
async def test_same_tab_only_returns_after_safe_result(site, result, allowed):
    site.result = result
    async with gateway(site.root) as (call, env, topic):
        assert await call("hejo_browser", OPEN) == {"status": "ok"}
        [broker] = site.brokers
        previous = broker.connect_ai()
        [target] = previous.tabs()
        original = previous.binding(target)
        [button] = (await call("hejo_browser", READ))["controls"]
        click = {"action": "click", "ref": button["ref"]}
        assert await call("hejo_browser", click) == {"status": "ok"}

        async def authenticate(env, topic):
            [card] = (await env.ok(await env.get(f"/topics/{topic}/secure-inputs")))["items"]
            path = "/secure-inputs/" + card["id"]
            screen = path + "/screen"
            env.client.headers["X-Hejo-Control"] = "ab" * 32
            first = await env.ok(await env.get(screen))
            tap = {"frame_id": first["frame_id"], "x": .5, "y": .5}
            async with httpx.AsyncClient(transport=httpx.ASGITransport(app=env.app),
                                         base_url=env.client.base_url,
                                         headers={"X-Hejo-Control": "cd" * 32}) as second:
                for response in (
                    await second.get(MOUNT_PREFIX + screen),
                    await second.post(MOUNT_PREFIX + screen, json=tap),
                    await second.post(MOUNT_PREFIX + path, json={"action": "done"}),
                ):
                    assert response.status_code == 409
                    assert response.json()["error"]["code"] == "secure_input_stale"
            assert await env.ok(await env.post(screen, tap)) == {"applied": True}
            focused = await env.ok(await env.get(screen))
            text = {"frame_id": focused["frame_id"], "text": "sample"}
            assert await env.ok(await env.post(screen, text)) == {"applied": True}
            await wait_for(lambda: site.hits, timeout=3)
            with pytest.raises(PermissionError):
                previous.act(target, READ)
            with pytest.raises(PermissionError):
                broker.connect_ai()
            site.navigate.set()
            await wait_for(site.loaded.is_set, timeout=3)
            last = await env.ok(await env.get(screen))
            assert last["origin"] == first["origin"] == site.origin
            assert last["frame_id"] != focused["frame_id"]
            with pytest.raises(PermissionError):
                broker.connect_ai()
            assert await env.ok(await env.post(path, {"action": "done"})) == {"state": "done"}
            assert (await env.get(screen)).status_code == 404

        args = {"mode": "screen", "label": "인증"}
        assert await call("hejo_secure_input", args, authenticate) == {"status": "done"}
        with pytest.raises(PermissionError):
            previous.act(target, READ)
        if allowed:
            current = broker.connect_ai()
            assert current.tabs() == [target]
            assert current.binding(target) != original
            assert await call("hejo_browser", READ) == {"status": "ok", "text": "Finished", "controls": []}
        else:
            with pytest.raises(PermissionError):
                broker.connect_ai()
            assert await call("hejo_browser", READ) == {"status": "failed"}
        assert site.brokers == [broker]
        assert site.hits == ["/hit"] and site.visits == ["/", "/done"]
