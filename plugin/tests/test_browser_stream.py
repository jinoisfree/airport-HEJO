"""ASGI 경계에서 레코드 형식, 화면별 단일 연결, 종류별 한 칸 역압과 종료 처리를 확인한다."""

import asyncio
import json
import struct
from unittest.mock import AsyncMock

import pytest
from starlette.requests import Request

from hejo_app.head import browser_stream as stream
from hejo_app.head.browser_stream import Record

END = object()


def request():
    return Request({"type": "http", "asgi": {"spec_version": "2.4"}})


class Feed:
    """시험이 밀어 넣는 레코드 공급자. 예외를 넣으면 그 자리에서 올린다."""

    def __init__(self, *items):
        self.queue = asyncio.Queue()
        self.closed = 0
        self.push(*items)

    def push(self, *items):
        for item in items:
            self.queue.put_nowait(item)

    async def records(self):
        try:
            while True:
                item = await self.queue.get()
                if item is END:
                    return
                if isinstance(item, BaseException):
                    raise item
                yield item
        finally:
            self.closed += 1


def decode(data):
    out = []
    while data:
        (size,) = struct.unpack(">I", data[:4])
        header = json.loads(data[4:4 + size].decode())
        (length,) = struct.unpack(">I", data[4 + size:8 + size])
        out.append((header, data[8 + size:8 + size + length]))
        data = data[8 + size + length:]
    return out


def bodies(sent):
    assert sent[0]["type"] == "http.response.start"
    return [record for message in sent[1:] for record in decode(message["body"])]


def leftover():
    return [task for task in asyncio.all_tasks() if task is not asyncio.current_task()]


def display(n):
    return Record("display", {"seq": n}, f"img{n}".encode(), "jpeg")


def test_encode_layout():
    data = stream.encode(Record("verified", {"frame_id": "ab", "profile": "안녕"}, b"\x00\xffpng", "png"))
    head = '{"frame_id":"ab","profile":"안녕","kind":"verified","image":"png"}'.encode()
    assert data == struct.pack(">I", len(head)) + head + struct.pack(">I", 5) + b"\x00\xffpng"

    for record in (Record("state", {}), Record("pointer", {"pointer": {"kind": "move", "x": 0.5, "y": 0}})):
        (header, body), = decode(stream.encode(record))
        assert header["kind"] == record.kind and "image" not in header
        assert body == b"" and stream.encode(record).endswith(b"\x00\x00\x00\x00")


@pytest.mark.parametrize("record", [
    Record("display", {}, b"img"),
    Record("state", {}, image="jpeg"),
    Record("display", {}, b"img", "gif"),
    Record("other", {}),
    Record("state", {"pad": "x" * stream.HEADER_MAX}),
    Record("state", {"value": float("nan")}),
])
def test_encode_rejects_bad_records(record):
    with pytest.raises(ValueError):
        stream.encode(record)


def test_first_failure_raises_before_response_and_releases():
    async def run():
        req = request()
        key = ("screen", "denied")
        close = AsyncMock()
        feed = Feed(PermissionError("private"))
        with pytest.raises(PermissionError):
            await stream.stream_response(req, key, feed.records(), close)
        close.assert_awaited_once()
        assert feed.closed == 1

        # 해제됐으므로 같은 화면을 다시 열 수 있다.
        again = Feed(Record("state", {}), END)
        response = await stream.stream_response(req, key, again.records(), AsyncMock())
        await response(req.scope, asyncio.Event().wait, AsyncMock())

    asyncio.run(asyncio.wait_for(run(), 2))


def test_one_stream_per_screen_and_headers():
    async def run():
        req = request()
        key = ("screen", "one")
        close = AsyncMock()
        feed = Feed(Record("state", {"state": "waiting"}))
        response = await stream.stream_response(req, key, feed.records(), close)
        assert response.headers["content-type"] == stream.MEDIA_TYPE
        assert response.headers["cache-control"] == "no-store"
        assert response.headers["x-accel-buffering"] == "no"

        other = Feed(Record("state", {}))
        with pytest.raises(stream.StreamBusy):
            await stream.stream_response(req, key, other.records(), AsyncMock())
        close.assert_not_awaited()

        await response(req.scope, asyncio.Event().wait, AsyncMock(side_effect=BrokenPipeError))
        close.assert_awaited_once()
        assert feed.closed == 1
        response = await stream.stream_response(req, key, Feed(END).records(), AsyncMock())
        await response(req.scope, asyncio.Event().wait, AsyncMock())

    asyncio.run(asyncio.wait_for(run(), 2))


def test_slow_receiver_gets_latest_display_and_keeps_other_kinds():
    async def run():
        req = request()
        gate = asyncio.Event()
        blocked = asyncio.Event()
        sent = []

        async def send(message):
            sent.append(message)
            if message["type"] == "http.response.body" and not gate.is_set():
                blocked.set()
                await gate.wait()

        first = Record("state", {"state": "loading"})
        feed = Feed(first)
        response = await stream.stream_response(req, ("preview", "slow"), feed.records(), AsyncMock())
        task = asyncio.create_task(response(req.scope, asyncio.Event().wait, send))
        await blocked.wait()

        verified = Record("verified", {"frame_id": "f"}, b"exact", "jpeg")
        click = Record("pointer", {"pointer": {"kind": "click", "x": 0.1, "y": 0.2}})
        move = Record("pointer", {"pointer": {"kind": "move", "x": 0.3, "y": 0.4}})
        state = Record("state", {"state": "ready"})
        feed.push(verified, *(display(n) for n in range(10)), click, move, state)
        await asyncio.sleep(0.05)
        assert feed.queue.empty()  # 공급자는 수신자를 기다리지 않는다
        gate.set()
        feed.push(END)
        await task

        # 첫 상태로 시작한 바퀴를 마저 돌고 새 상태는 다음 바퀴에 간다.
        assert bodies(sent) == [
            ({"state": "loading", "kind": "state"}, b""),
            ({"frame_id": "f", "kind": "verified", "image": "jpeg"}, b"exact"),
            ({"seq": 9, "kind": "display", "image": "jpeg"}, b"img9"),
            ({"pointer": {"kind": "click", "x": 0.1, "y": 0.2}, "kind": "pointer"}, b""),
            ({"pointer": {"kind": "move", "x": 0.3, "y": 0.4}, "kind": "pointer"}, b""),
            ({"state": "ready", "kind": "state"}, b""),
        ]
        assert sent[-1] == {"type": "http.response.body", "body": b"", "more_body": False}

    asyncio.run(asyncio.wait_for(run(), 2))


def test_verified_clears_older_display_but_not_newer():
    async def run():
        slots = stream._Slots()
        verified = Record("verified", {"frame_id": "f"}, b"v", "png")
        slots.put(display(1))
        slots.put(verified)
        assert [decode(await slots.take())[0][0]["kind"]] == ["verified"]
        slots.finish()
        assert await slots.take() is None

        slots = stream._Slots()
        slots.put(verified)
        slots.put(display(2))
        slots.finish()
        taken = []
        while (data := await slots.take()) is not None:
            taken.append(decode(data)[0][0])
        assert taken == [{"frame_id": "f", "kind": "verified", "image": "png"},
                         {"seq": 2, "kind": "display", "image": "jpeg"}]

    asyncio.run(run())


def test_round_robin_does_not_starve_other_kinds():
    async def run():
        slots = stream._Slots()
        slots.put(display(1))
        slots.put(Record("state", {"n": 1}))
        first = decode(await slots.take())[0][0]
        slots.put(Record("state", {"n": 2}))  # 같은 바퀴의 새 상태는 그림 뒤로 간다
        second = decode(await slots.take())[0][0]
        third = decode(await slots.take())[0][0]
        assert [first["kind"], second["kind"], third] == ["state", "display", {"n": 2, "kind": "state"}]

    asyncio.run(run())


def test_repeats_are_skipped_and_heartbeat_resends_state(monkeypatch):
    monkeypatch.setattr(stream, "HEARTBEAT", 0.05)

    async def run():
        req = request()
        sent = []
        times = []

        async def send(message):
            sent.append(message)
            times.append(asyncio.get_running_loop().time())

        state = Record("state", {"frame": None})
        feed = Feed(state, state, display(1), display(1))
        response = await stream.stream_response(req, ("preview", "beat"), feed.records(), AsyncMock())
        task = asyncio.create_task(response(req.scope, asyncio.Event().wait, send))
        await asyncio.sleep(0.13)
        feed.push(END)
        await task

        got = bodies(sent)
        assert got[:2] == [({"frame": None, "kind": "state"}, b""),
                           ({"seq": 1, "kind": "display", "image": "jpeg"}, b"img1")]
        beats = got[2:]
        assert 1 <= len(beats) <= 3
        # 그림을 보낸 뒤의 연결 확인은 그 전의 화면 없음 상태를 되살리지 않는다(내용 없는 상태).
        assert all(record == ({"kind": "state"}, b"") for record in beats)
        assert times[3] - times[2] >= 0.04

    asyncio.run(asyncio.wait_for(run(), 2))


@pytest.mark.parametrize(("key", "clear"), [
    (("preview", "topic", "delivery"), {"frame": None, "kind": "state"}),
    (("screen", "request"), {"state": "waiting", "kind": "state"}),
])
def test_supply_failure_invalidates_screen_and_ends(key, clear):
    async def run():
        req = request()
        sent = []
        gate = asyncio.Event()

        async def send(message):
            sent.append(message)
            if message["type"] == "http.response.body" and not gate.is_set():
                await gate.wait()

        close = AsyncMock()
        feed = Feed(display(1))
        response = await stream.stream_response(req, key, feed.records(), close)
        task = asyncio.create_task(response(req.scope, asyncio.Event().wait, send))
        await asyncio.sleep(0.01)
        # 권한 상실 직전에 쌓인 그림은 보내지 않는다.
        feed.push(display(2), PermissionError("private"))
        await asyncio.sleep(0.01)
        gate.set()
        await task

        assert bodies(sent) == [({"seq": 1, "kind": "display", "image": "jpeg"}, b"img1"), (clear, b"")]
        assert sent[-1]["more_body"] is False
        close.assert_awaited_once()
        assert feed.closed == 1
        assert leftover() == []

    asyncio.run(asyncio.wait_for(run(), 2))


def test_failure_after_same_clear_state_is_not_repeated():
    async def run():
        req = request()
        sent = []

        async def send(message):
            sent.append(message)

        feed = Feed(Record("state", {"state": "waiting"}))
        response = await stream.stream_response(req, ("screen", "same"), feed.records(), AsyncMock())
        task = asyncio.create_task(response(req.scope, asyncio.Event().wait, send))
        await asyncio.sleep(0.01)
        feed.push(PermissionError())
        await task
        assert bodies(sent) == [({"state": "waiting", "kind": "state"}, b"")]

    asyncio.run(asyncio.wait_for(run(), 2))


@pytest.mark.parametrize("cancel", [True, False])
def test_disconnect_during_blocked_send_cancels_supply_and_releases(cancel):
    async def run():
        req = request()
        key = ("screen", "blocked")
        blocked = asyncio.Event()
        disconnect = asyncio.Event()
        closed = []

        async def close():
            await asyncio.sleep(0)
            closed.append(True)

        async def send(message):
            if message["type"] == "http.response.body":
                blocked.set()
                await asyncio.Event().wait()

        async def receive():
            await disconnect.wait()
            return {"type": "http.disconnect"}

        feed = Feed(display(1))
        response = await stream.stream_response(req, key, feed.records(), close)
        task = asyncio.create_task(response(req.scope, receive, send))
        await blocked.wait()
        feed.push(*(display(n) for n in range(2, 6)))
        await asyncio.sleep(0.01)
        if cancel:
            task.cancel()
            with pytest.raises(asyncio.CancelledError):
                await task
        else:
            disconnect.set()
            await task
        assert closed == [True]
        assert feed.closed == 1
        assert leftover() == []
        response = await stream.stream_response(req, key, Feed(END).records(), AsyncMock())
        await response(req.scope, asyncio.Event().wait, AsyncMock())

    asyncio.run(asyncio.wait_for(run(), 2))


def test_cancel_before_headers_releases():
    async def run():
        req = request()
        key = ("screen", "early")
        started = asyncio.Event()
        close = AsyncMock()

        async def send(message):
            started.set()
            await asyncio.Event().wait()

        feed = Feed(display(1))
        response = await stream.stream_response(req, key, feed.records(), close)
        task = asyncio.create_task(response(req.scope, asyncio.Event().wait, send))
        await started.wait()
        task.cancel()
        with pytest.raises(asyncio.CancelledError):
            await task
        close.assert_awaited_once()
        assert feed.closed == 1
        assert leftover() == []
        with pytest.raises(PermissionError):
            await stream.stream_response(req, key, Feed(PermissionError()).records(), AsyncMock())

    asyncio.run(asyncio.wait_for(run(), 2))


def test_cancellation_during_close_keeps_slot_until_cleanup_finishes():
    async def run():
        req = request()
        key = ("screen", "closing")
        started = asyncio.Event()
        finish = asyncio.Event()
        closed = asyncio.Event()

        async def close():
            started.set()
            await finish.wait()
            closed.set()

        feed = Feed(Record("state", {"state": "waiting"}))
        response = await stream.stream_response(req, key, feed.records(), close)
        task = asyncio.create_task(response(req.scope, asyncio.Event().wait,
                                            AsyncMock(side_effect=BrokenPipeError)))
        await started.wait()
        task.cancel()
        await asyncio.sleep(0)
        with pytest.raises(stream.StreamBusy):
            await stream.stream_response(req, key, Feed().records(), close)
        finish.set()
        with pytest.raises(asyncio.CancelledError):
            await task
        assert closed.is_set()

    asyncio.run(asyncio.wait_for(run(), 2))
