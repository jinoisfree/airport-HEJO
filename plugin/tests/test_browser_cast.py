"""CastSession: 즉시 ACK, 최신 한 칸, 응답 짝짓기, 유효성 무효화, 신뢰 포인터 수집(가짜 CDP 서버, 루프백 임의 포트)."""

from __future__ import annotations

import asyncio
import base64
import json
from contextlib import asynccontextmanager

import pytest
from harness import async_test
from websockets.asyncio.client import connect
from websockets.asyncio.server import serve

from hejo_app.head import browser_cast
from hejo_app.head.browser_cast import CastClosed, CastCommandError, CastSession, PointerEvent

JPEG = b"\xff\xd8\xff\xe0" + b"\x00" * 16 + b"\xff\xd9"


def jpeg(tag: int) -> bytes:
    return b"\xff\xd8\xff\xe0" + bytes([tag]) * 8 + b"\xff\xd9"


def frame(number: int, data: bytes = JPEG, *, stamp: object = 1.5, raw: object = None) -> dict:
    return {"method": "Page.screencastFrame", "params": {
        "data": raw if raw is not None else base64.b64encode(data).decode(), "sessionId": number,
        "metadata": {"timestamp": stamp, "deviceWidth": 800, "deviceHeight": 600}}}


class FakeCdp:
    """받은 명령을 기록하고 `reply`가 돌려준 메시지를 보낸다. 기본은 빈 결과 응답."""

    def __init__(self, reply=None):
        self.received: list[dict] = []
        self.reply = reply
        self.ws = None
        self.connected = asyncio.Event()

    async def handle(self, ws):
        self.ws = ws
        self.connected.set()
        try:
            async for raw in ws:
                message = json.loads(raw)
                self.received.append(message)
                out = await self.reply(message) if self.reply else [{"id": message["id"], "result": {}}]
                for item in out or []:
                    await ws.send(json.dumps(item))
        except Exception:
            pass

    async def push(self, message: dict) -> None:
        await self.ws.send(json.dumps(message))

    def methods(self, name: str) -> list[dict]:
        return [m for m in self.received if m["method"] == name]

    async def until(self, check, timeout: float = 2.0) -> None:
        async with asyncio.timeout(timeout):
            while not check():
                await asyncio.sleep(0.005)


@asynccontextmanager
async def opened(fake: FakeCdp, **kwargs):
    async with serve(fake.handle, "127.0.0.1", 0, max_size=None) as server:
        port = server.sockets[0].getsockname()[1]
        ws = await connect(f"ws://127.0.0.1:{port}/devtools/page/P1", proxy=None, compression=None,
                           max_size=16 * 1024 * 1024, ping_interval=None, close_timeout=1)
        await fake.connected.wait()
        session = CastSession(ws, **kwargs)
        try:
            yield session
        finally:
            await session.close()


def ok(message: dict, result: dict | None = None) -> list[dict]:
    return [{"id": message["id"], "result": result or {}}]


@async_test
async def test_ack_is_sent_while_another_call_is_held():
    async def reply(message):
        return [] if message["method"] == "Hold" else ok(message)

    fake = FakeCdp(reply)
    async with opened(fake) as session:
        held = asyncio.create_task(session.call("Hold"))
        await fake.until(lambda: fake.methods("Hold"))
        for number in (1, 2, 3):
            await fake.push(frame(number))
        await fake.until(lambda: len(fake.methods("Page.screencastFrameAck")) == 3)
        assert [m["params"]["sessionId"] for m in fake.methods("Page.screencastFrameAck")] == [1, 2, 3]
        assert not held.done()
        held.cancel()


@async_test
async def test_next_frame_returns_only_latest_and_seq_increases():
    fake = FakeCdp()
    async with opened(fake) as session:
        assert session.latest is None
        for number in (1, 2, 3):
            await fake.push(frame(number, jpeg(number), stamp=float(number)))
        await fake.until(lambda: len(fake.methods("Page.screencastFrameAck")) == 3)
        got = await session.next_frame(0, timeout=1)
        assert got.seq == 3 and got.image == jpeg(3) and got.stamp == 3.0
        assert (got.width, got.height) == (800, 600) and got.received > 0
        assert session.latest is got
        assert await session.next_frame(3, timeout=0.05) is None
        waiting = asyncio.create_task(session.next_frame(3, timeout=1))
        await asyncio.sleep(0.01)
        await fake.push(frame(4, jpeg(4), stamp="bad"))
        newer = await waiting
        assert newer.seq == 4 and newer.image == jpeg(4) and newer.stamp == 0.0


@async_test
async def test_concurrent_calls_pair_by_id_even_when_replies_swap():
    held: list[dict] = []

    async def reply(message):
        if message["method"] == "A":
            held.append(message)
            return []
        if message["method"] == "B":
            return ok(message, {"who": "B"}) + ok(held.pop(), {"who": "A"})
        if message["method"] == "Bad":
            return [{"id": message["id"], "error": {"code": -32000, "message": "no"}}]
        return ok(message)

    fake = FakeCdp(reply)
    async with opened(fake) as session:
        first = asyncio.create_task(session.call("A"))
        await fake.until(lambda: held)
        second = asyncio.create_task(session.call("B"))
        assert await first == {"who": "A"}
        assert await second == {"who": "B"}
        with pytest.raises(CastCommandError):
            await session.call("Bad")


@async_test
async def test_response_from_other_session_is_refused():
    async def reply(message):
        return [{"id": message["id"], "sessionId": "OTHER", "result": {}}]

    fake = FakeCdp(reply)
    async with opened(fake) as session:
        with pytest.raises(CastCommandError):
            await session.call("Page.getFrameTree")


@async_test
async def test_connection_close_fails_pending_calls():
    async def reply(message):
        if message["method"] == "Close":
            await fake.ws.close()
        return []

    fake = FakeCdp(reply)
    async with opened(fake) as session:
        pending = asyncio.create_task(session.call("Wait"))
        await fake.until(lambda: fake.methods("Wait"))
        with pytest.raises(CastClosed):
            await session.call("Close")
        with pytest.raises(CastClosed):
            await pending
        assert not session.valid and session.invalidated.is_set()
        with pytest.raises(CastClosed):
            await session.next_frame(0, timeout=1)
        with pytest.raises(CastClosed):
            await session.call("After")


@async_test
async def test_send_keeps_write_order():
    fake = FakeCdp()
    async with opened(fake) as session:
        futures = await asyncio.gather(*(session.send(f"M{n}", {"n": n}) for n in range(10)))
        await asyncio.gather(*futures)
        sent = [m for m in fake.received if m["method"].startswith("M")]
        assert [m["method"] for m in sent] == [f"M{n}" for n in range(10)]
        ids = [m["id"] for m in sent]
        assert ids == sorted(ids)


@async_test
async def test_start_retries_without_options_then_marks_unsupported():
    async def reply(message):
        if message["method"] == "Page.startScreencast" and "sendLastFrame" in message["params"]:
            return [{"id": message["id"], "error": {"code": -32602}}]
        return ok(message)

    fake = FakeCdp(reply)
    async with opened(fake) as session:
        await session.start(small=True)
        assert session.supported and not session.last_frame_option
        first, second = fake.methods("Page.startScreencast")
        assert first["params"]["maxFramesInFlight"] and first["params"]["sendLastFrame"] is True
        assert second["params"] == {"format": "jpeg", "everyNthFrame": 2, "quality": 60,
                                    "maxWidth": 816, "maxHeight": 816}

    async def refuse(message):
        return [{"id": message["id"], "error": {"code": -32601}}]

    fake = FakeCdp(refuse)
    async with opened(fake) as session:
        await session.start(small=False)
        assert not session.supported and not session.last_frame_option
        assert len(fake.methods("Page.startScreencast")) == 2
        assert "maxWidth" not in fake.methods("Page.startScreencast")[1]["params"]

    fake = FakeCdp()
    async with opened(fake) as session:
        await session.start(small=False)
        assert session.supported and session.last_frame_option
        assert fake.methods("Page.startScreencast")[0]["params"]["everyNthFrame"] == 1


@pytest.mark.parametrize("event", [
    {"method": "Page.frameNavigated", "params": {"frame": {"id": "F"}}},
    {"method": "Page.frameDetached", "params": {"frameId": "F"}},
    {"method": "Page.screencastVisibilityChanged", "params": {"visible": False}},
    {"method": "Target.targetInfoChanged", "params": {"targetInfo": {}}},
    {"method": "Target.detachedFromTarget", "params": {"sessionId": "S"}},
    frame("not int"),
])
@async_test
async def test_validity_events_invalidate_until_revalidate(event):
    fake = FakeCdp()
    async with opened(fake) as session:
        await fake.push(frame(1))
        assert (await session.next_frame(0, timeout=1)).seq == 1
        before = session.generation
        await fake.push(event)
        await session.call("Sync")
        assert not session.valid and session.invalidated.is_set() and session.generation == before + 1
        assert session.latest is None
        await fake.push(frame(2))  # 무효 동안의 그림은 칸에 넣지 않는다(ACK는 한다)
        await session.call("Sync")
        assert session.latest is None
        session.revalidate()
        assert session.valid and not session.invalidated.is_set()
        await fake.push(frame(3))
        assert (await session.next_frame(1, timeout=1)).seq > 1


@async_test
async def test_visible_true_keeps_validity_and_attached_events_are_capped():
    fake = FakeCdp()
    async with opened(fake) as session:
        await fake.push({"method": "Page.screencastVisibilityChanged", "params": {"visible": True}})
        for n in range(browser_cast._MAX_EVENTS + 5):
            await fake.push({"method": "Target.attachedToTarget", "params": {"sessionId": f"S{n}"}})
        await session.call("Sync")
        assert session.valid and session.generation == 0
        assert len(session.attached) == browser_cast._MAX_EVENTS == 256


@async_test
async def test_bad_frames_are_acked_but_not_stored():
    fake = FakeCdp()
    big = b"\xff\xd8\xff" + b"\x00" * browser_cast.MAX_FRAME_BYTES + b"\xff\xd9"
    async with opened(fake) as session:
        await fake.push(frame(1, big))
        await fake.push(frame(2, b"not a jpeg"))
        await fake.push(frame(3, raw="%%%not base64%%%"))
        await fake.push(frame(4, b"\x89PNG\r\n\x1a\n" + b"\x00" * 4 + b"IEND\xaeB`\x82"))
        await fake.until(lambda: len(fake.methods("Page.screencastFrameAck")) == 4)
        await session.call("Sync")
        assert session.latest is None and session.valid


async def pointer_reply(message):
    results = {
        "Page.addScriptToEvaluateOnNewDocument": {"identifier": "S1"},
        "Page.getFrameTree": {"frameTree": {"frame": {"id": "F1", "loaderId": "L1"}}},
        "Page.createIsolatedWorld": {"executionContextId": 7},
        "Runtime.evaluate": {"result": {"type": "undefined"}},
    }
    return ok(message, results.get(message["method"], {}))


def binding(session: CastSession, *, name=None, **changes) -> dict:
    watch = session._watch
    payload = {"kind": "click", "x": 0.25, "y": 0.5, "created": 1_700_000_000_000.5, "skew": 3.0,
               "generation": watch.generation, "mark": watch.mark}
    payload.update(changes)
    return {"method": "Runtime.bindingCalled",
            "params": {"name": name or watch.name, "payload": json.dumps(payload), "executionContextId": 7}}


@async_test
async def test_pointer_install_commands_and_script():
    fake = FakeCdp(pointer_reply)
    async with opened(fake) as session:
        await session.watch_pointer(4, lambda event: True)
        methods = [m["method"] for m in fake.received]
        assert methods[:3] == ["Runtime.enable", "Runtime.addBinding", "Page.addScriptToEvaluateOnNewDocument"]
        assert "Page.createIsolatedWorld" in methods and "Runtime.evaluate" in methods
        added = fake.methods("Runtime.addBinding")[0]["params"]
        script = fake.methods("Page.addScriptToEvaluateOnNewDocument")[0]["params"]
        world = fake.methods("Page.createIsolatedWorld")[0]["params"]
        assert added["executionContextName"] == script["worldName"] == world["worldName"]
        assert world["frameId"] == "F1"
        assert "allFrames" not in json.dumps(fake.received)
        source = script["source"]
        assert fake.methods("Runtime.evaluate")[0]["params"]["expression"] == source
        assert "isTrusted" in source and "timeOrigin" in source and "requestAnimationFrame" in source
        assert "sourceCapabilities == null" in source
        assert "pointermove" in source and "pointerdown" in source
        for banned in ("keydown", "keyup", "value", "target", "innerText", "textContent"):
            assert banned not in source

        first_name = added["name"]  # 이름·표식은 설치마다 난수
        await session.watch_pointer(5, lambda event: True)
        assert fake.methods("Runtime.addBinding")[1]["params"]["name"] != first_name


@async_test
async def test_pointer_accepts_only_matching_events():
    seen: list[PointerEvent] = []

    def accept(event):
        seen.append(event)
        return event.created > 0

    fake = FakeCdp(pointer_reply)
    async with opened(fake) as session:
        await session.watch_pointer(4, accept)
        await fake.push(binding(session, kind="move", x=0.1))
        event = await asyncio.wait_for(session.next_pointer(), 1)
        assert event == PointerEvent(kind="move", x=0.1, y=0.5, created=1_700_000_000.0005, skew=0.003)

        bad = [
            binding(session, name="__other"),
            binding(session, mark="other"),
            binding(session, generation=5),
            binding(session, x=1.0),
            binding(session, y=-0.1),
            binding(session, x=float("nan")),
            binding(session, created="soon"),
            binding(session, skew=None),
            binding(session, kind="key"),
            binding(session, created=-5.0),  # accept가 거절
        ]
        before = len(seen)
        for message in bad:
            await fake.push(message)
        await session.call("Sync")
        assert len(seen) == before + 1  # 검증을 통과한 것만 accept에 묻는다
        with pytest.raises(TimeoutError):
            await asyncio.wait_for(session.next_pointer(), 0.05)

        # 클릭은 뒤이은 이동에 덮어쓰이지 않는다.
        await fake.push(binding(session, kind="click", x=0.3))
        await fake.push(binding(session, kind="move", x=0.4))
        await session.call("Sync")
        assert (await session.next_pointer()).kind == "click"
        assert (await session.next_pointer()).x == 0.4


@async_test
async def test_pointer_after_unwatch_is_dropped():
    fake = FakeCdp(pointer_reply)
    async with opened(fake) as session:
        await session.watch_pointer(4, lambda event: True)
        message = binding(session)
        await session.unwatch_pointer()
        methods = [m["method"] for m in fake.received]
        assert "Page.removeScriptToEvaluateOnNewDocument" in methods and "Runtime.removeBinding" in methods
        assert fake.methods("Page.removeScriptToEvaluateOnNewDocument")[0]["params"] == {"identifier": "S1"}
        assert "_off" in fake.methods("Runtime.evaluate")[-1]["params"]["expression"]
        await fake.push(message)
        await session.call("Sync")
        with pytest.raises(TimeoutError):
            await asyncio.wait_for(session.next_pointer(), 0.05)


@async_test
async def test_unwatch_survives_errors():
    async def reply(message):
        if message["method"] in ("Page.removeScriptToEvaluateOnNewDocument", "Runtime.removeBinding"):
            return [{"id": message["id"], "error": {"code": -1}}]
        return await pointer_reply(message)

    fake = FakeCdp(reply)
    async with opened(fake) as session:
        await session.watch_pointer(1, lambda event: True)
        await session.unwatch_pointer()
        assert session._watch is None


@async_test
async def test_close_cleans_up_receive_task():
    async def silent(message):
        return []

    fake = FakeCdp(silent)
    async with opened(fake) as session:
        pending = asyncio.create_task(session.call("Wait"))
        await fake.until(lambda: fake.methods("Wait"))
        await session.close()
        await session.close()
        with pytest.raises(CastClosed):
            await pending
        assert session._reader.done()
        live = [t for t in asyncio.all_tasks() if t.get_name() == browser_cast._TASK_NAME and not t.done()]
        assert live == []
