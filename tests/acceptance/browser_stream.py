"""실제 Chromium → 플러그인 ASGI 응답까지의 측정. 네트워크와 앱 표시 시간은 제외한다."""

import asyncio
import json
import secrets
from contextlib import asynccontextmanager
from statistics import median, quantiles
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


async def measure_scrolling(env, path, image, conn, session, continuous):
    """같은 연결 방식과 휠 궤적으로 단건 입력과 연속 입력을 비교한다."""
    write = path if image == "png" else path + "/input"
    deltas = [12] * 60 + [-12] * 60
    assert await _evaluate(conn, session, "wheels.length=points.length=0, pane.scrollTop===0")
    async with frames(env, path, True) as read:
        current = await read()
        token = current["scroll_id"]
        assert current["scroll_seq"] == 0 and current[image]
        changes = [monotonic()]
        posts = []
        sent = []
        latencies = []

        async def receive():
            nonlocal current
            goal = len(deltas) if continuous else len(sent)
            while len(latencies) < goal:
                updated = await read()
                now = monotonic()
                assert updated.get(image), "스크롤 중 빈 화면"
                assert now - changes[-1] < 5, "스크롤 중 화면 갱신 중단"
                if continuous:
                    assert updated["scroll_id"] == token
                    assert current["scroll_seq"] <= updated["scroll_seq"] <= len(sent)
                if current[image] != updated[image]:
                    changes.append(now)
                    # 그림이 합쳐지면 해당 순번까지 같은 수신 시각을 기록한다.
                    through = updated["scroll_seq"] if continuous else len(sent)
                    latencies.extend(now - t for t in sent[len(latencies):through])
                current = updated

        async with asyncio.TaskGroup() as group:
            if continuous:
                group.create_task(receive())
            for i, delta in enumerate(deltas, 1):
                if sent:
                    await asyncio.sleep(max(0, sent[-1] + 1/60 - monotonic()))
                proof = (dict(scroll_id=token, scroll_seq=i) if continuous
                         else dict(frame_id=current["frame_id"]))
                action = dict(**proof, scroll=delta, x=.8, y=.67)
                sent.append(monotonic())
                assert await env.ok(await env.post(write, action)) == {"applied": True}
                posts.append(monotonic() - sent[-1])
                if not continuous:
                    await receive()
        assert (await env.post(write, action)).status_code == 409
        # 처리 순번은 CDP 전송을 뜻하며 마지막 DOM 이벤트와 합성은 뒤따를 수 있다.
        async with asyncio.timeout(3):
            while not await _evaluate(conn, session, f"wheels.length >= {len(sent)} && pane.scrollTop===0"):
                await asyncio.sleep(.02)
        actual, points, pane, page = await _evaluate(conn, session, "[wheels,points,pane.scrollTop,scrollY]")
        assert actual == deltas and pane == page == 0
        assert all(abs(x - .8*w) <= 1 and abs(y - .67*h) <= 1 for x, y, w, h in points)
        elapsed = changes[-1] - changes[0]
        gap = max(b-a for a, b in zip(changes, changes[1:]))
        print(f"{image} {'continuous' if continuous else 'single'} {current['width']}x{current['height']} "
              f"changed={len(changes)-1}/{elapsed:.2f}s fps={(len(changes)-1)/elapsed:.2f} "
              f"max_gap={gap*1000:.1f}ms blanks=0 "
              f"post_p50/p95={median(posts)*1000:.1f}/{quantiles(posts, n=20)[-1]*1000:.1f}ms "
              f"wheel_to_change_p50/p95={median(latencies)*1000:.1f}/{quantiles(latencies, n=20)[-1]*1000:.1f}ms",
              flush=True)
        if continuous:
            return dict(action, scroll_seq=len(deltas)+1)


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

        async def observe(cast, conn, state):
            nonlocal received
            picture = await take(cast, conn, state)
            if picture is not None and picture is not cast.cached:
                received += 1
            return picture

        monkeypatch.setattr(browser_cdp._Cast, "take", observe)

        async def compare(path, image):
            before = received
            await measure_scrolling(env, path, image, conn, session, False)
            assert received > before
            before = received
            expired = await measure_scrolling(env, path, image, conn, session, True)
            assert received > before
            write = path if image == "png" else path + "/input"
            assert (await env.post(write, expired)).status_code == 409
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
                # 연결 종료 때 늦게 끝난 캡처는 무효이므로 현재 화면으로 완료 권한을 확인한다.
                ready = await env.ok(await env.get(path + "/screen"))
                assert ready.get("frame_id") and ready.get("png") and "state" not in ready
                assert await env.ok(await env.post(path, {"action": "done"})) == {"state": "done"}

            args = {"mode": "screen", "label": "화면 도움"}
            assert await call("hejo_secure_input", args, help_user, binding=binding) == {"status": "done"}
        frame = (await conn.call("Page.getFrameTree", {}, session))["frameTree"]["frame"]
        assert (frame["id"], frame["loaderId"]) == binding
