"""실제 Chromium → 플러그인 ASGI 응답까지의 측정. 네트워크와 앱 표시 시간은 제외한다."""

import asyncio
import json
import secrets
from contextlib import asynccontextmanager
from statistics import median
from time import monotonic

from browser_help_control import SCROLL_HTML
from harness import MOUNT_PREFIX, SseStream, async_test, messages
from hejo_app.head import browser_cdp
from test_browser_direct_handoff import existing_tab, release_preview, take_preview
from test_secure_browser_handoff import gateway
from test_secure_input_browser import _evaluate


@asynccontextmanager
async def frames(env, path, streaming):
    if not streaming:
        async def poll():
            return await env.ok(await env.get(path))

        yield poll
        return

    headers = {"Accept": "application/x-ndjson", "X-Hejo-Control": env.client.headers["X-Hejo-Control"]}
    async with SseStream(env.app, MOUNT_PREFIX + path, headers=headers) as response:
        assert response.status == 200
        assert response.response_headers["content-type"] == "application/x-ndjson"
        assert response.response_headers["cache-control"] == "no-store"

        async def receive():
            message = await response._next_message()
            assert message["type"] == "http.response.body" and message["more_body"]
            line = message["body"]
            assert line.endswith(b"\n") and line.count(b"\n") == 1
            return json.loads(line)

        yield receive


async def measure(env, path, image, conn, session, streaming):
    """같은 휠 이동과 애니메이션을 두 방식으로 실행한다. 속도에 합격선을 두지 않는다."""
    write = path if image == "png" else path + "/input"
    started = monotonic()
    async with frames(env, path, streaming) as read:
        current = await read()
        first = monotonic() - started
        assert current[image]
        previous = await _evaluate(conn, session, "wheels")
        deltas = [120, 160, -80, -200]
        wheel_times = []
        for delta in deltas:
            action = dict(frame_id=current["frame_id"], scroll=delta, x=.8, y=.67)
            sent = monotonic()
            assert await env.ok(await env.post(write, action)) == {"applied": True}
            async with asyncio.timeout(6):
                # 기존 앱도 입력 직후에는 즉시 조회한다. 그 뒤에만 폴링 간격을 둔다.
                updated = await read()
                while updated[image] == current[image]:
                    if not streaming:
                        await asyncio.sleep(.3)
                    updated = await read()
            wheel_times.append(monotonic() - sent)
            assert updated["frame_id"] != action["frame_id"]
            assert (await env.post(write, action)).status_code == 409
            current = updated
        assert await _evaluate(conn, session, "[wheels,pane.scrollTop,scrollY]") == [previous + deltas, 0, 0]

        assert await _evaluate(conn, session, """
            window.motion = document.body.animate(
                [{backgroundColor:'white'}, {backgroundColor:'navy'}],
                {duration:1100, iterations:Infinity, direction:'alternate'});
            true
        """)
        arrivals = [monotonic()]
        while arrivals[-1] - arrivals[0] < 3:
            if not streaming:
                await asyncio.sleep(.3)
            updated = await read()
            if updated[image] != current[image]:
                arrivals.append(monotonic())
            current = updated
            assert monotonic() - arrivals[-1] < 5, "애니메이션 중 화면 갱신 중단"
        assert await _evaluate(conn, session, "motion.cancel(), true")
        elapsed = arrivals[-1] - arrivals[0]
        changes = len(arrivals) - 1
        print(f"{image} {'stream' if streaming else 'poll+300ms'} {current['width']}x{current['height']} "
              f"changed={changes}/{elapsed:.2f}s fps={changes/elapsed:.2f} "
              f"first={first*1000:.1f}ms wheel_to_change_median={median(wheel_times)*1000:.1f}ms")


@async_test
async def test_stream_and_poll_on_existing_document(tmp_path, monkeypatch):
    root = tmp_path / "hermes_root"
    root.mkdir(mode=0o700)
    monkeypatch.setenv("HERMES_HOME", str(root))
    monkeypatch.delenv("HERMES_DASHBOARD_SESSION_TOKEN", raising=False)
    async with existing_tab(SCROLL_HTML) as (conn, session, endpoint, binding):
        monkeypatch.setattr(browser_cdp, "cdp_url_for", lambda _: endpoint)
        # 단건 캡처로만 대체된 실행을 연속 캡처 성능으로 보고하지 않는다.
        received = 0
        take = browser_cdp._Cast.take

        def observe(cast, state):
            nonlocal received
            latest = cast.latest
            picture = take(cast, state)
            if picture is not None and picture is latest:
                received += 1
            return picture

        monkeypatch.setattr(browser_cdp._Cast, "take", observe)

        async def compare(path, image):
            before = received
            await measure(env, path, image, conn, session, False)
            assert received == before
            await measure(env, path, image, conn, session, True)
            assert received > before

        async with gateway(root) as (call, env, topic):
            [delivery] = [m["delivery_id"] for m in await messages(env, topic) if m["author_kind"] == "agent"]
            preview = f"/topics/{topic}/deliveries/{delivery}/browser-preview"
            await take_preview(env, preview)
            await compare(preview, "frame")
            await release_preview(env, preview)

            async def help_user(env, topic):
                [item] = env.runtime.service.secure_inputs.list(topic)
                path = "/secure-inputs/" + item["id"]
                env.client.headers["X-Hejo-Control"] = secrets.token_hex(32)
                await compare(path + "/screen", "png")
                assert await env.ok(await env.post(path, {"action": "done"})) == {"state": "done"}

            args = {"mode": "screen", "label": "화면 도움"}
            assert await call("hejo_secure_input", args, help_user, binding=binding) == {"status": "done"}
        frame = (await conn.call("Page.getFrameTree", {}, session))["frameTree"]["frame"]
        assert (frame["id"], frame["loaderId"]) == binding
