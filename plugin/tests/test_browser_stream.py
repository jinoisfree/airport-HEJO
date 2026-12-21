"""ASGI 경계에서 화면별 단일 연결, 전송 속도와 종료 처리를 확인한다."""

def test_wheel_wakes_its_idle_stream(monkeypatch):
    monkeypatch.setattr(stream, "_MOTION_TAIL", 0)
    monkeypatch.setattr(stream, "_STILL_INTERVAL", 20)

    async def run():
        req = request()
        key = ("screen", "idle")
        read = AsyncMock(side_effect=[{"png": "image", "scroll_id": "ab" * 16}, PermissionError])
        response = await stream.stream_response(req, key, read, AsyncMock())

        async def send(message):
            if message.get("body"):
                asyncio.get_running_loop().call_soon(stream.wake_stream, key)

        await response(req.scope, asyncio.Event().wait, send)
        assert read.await_count == 2

    asyncio.run(asyncio.wait_for(run(), 2))


import asyncio
import json
from unittest.mock import AsyncMock

import pytest
from starlette.requests import Request

from hejo_app.head import browser_stream as stream


def request():
    return Request({"type": "http", "asgi": {"spec_version": "2.4"}})


def test_capture_cost_is_included_without_catchup_burst(monkeypatch):
    now = 0.0
    delays = []
    durations = iter([0.080, 0.015])

    async def sleep(seconds):
        nonlocal now
        delays.append(seconds)
        now += seconds

    async def read():
        nonlocal now
        duration = next(durations, None)
        if duration is None:
            raise PermissionError
        now += duration
        return {"frame": str(now)}

    async def run():
        req = request()
        response = await stream.stream_response(req, ("preview", "slow"), read, AsyncMock())
        await response(req.scope, asyncio.Event().wait, AsyncMock())

    monkeypatch.setattr(stream, "monotonic", lambda: now)
    monkeypatch.setattr(stream, "sleep", sleep)
    asyncio.run(asyncio.wait_for(run(), 2))
    assert delays == pytest.approx([0, 1 / 60 - 0.015])


def test_denied_and_competing_reads_cannot_close_another_stream():
    async def run():
        req = request()
        key = ("screen", "one")
        close = AsyncMock()
        denied = AsyncMock(side_effect=PermissionError)
        with pytest.raises(PermissionError):
            await stream.stream_response(req, key, denied, close)
        # 첫 조회 중 취소된 작업이 나중에 권한을 발급하지 않도록 자기 연결만 정리한다.
        close.assert_awaited_once()
        close.reset_mock()

        read = AsyncMock(return_value={"state": "waiting"})
        response = await stream.stream_response(req, key, read, close)
        with pytest.raises(stream.StreamBusy):
            await stream.stream_response(req, key, read, close)
        read.assert_awaited_once()
        close.assert_not_awaited()
        await response(req.scope, asyncio.Event().wait, AsyncMock(side_effect=BrokenPipeError))
        close.assert_awaited_once()
        with pytest.raises(PermissionError):
            await stream.stream_response(req, key, denied, close)

    asyncio.run(asyncio.wait_for(run(), 2))


def test_lines_and_heartbeat_stop_at_revocation(monkeypatch):
    times = [0.0]

    async def sleep(seconds):
        times.append(times[-1] + seconds)

    monkeypatch.setattr(stream, "monotonic", lambda: times[-1])
    monkeypatch.setattr(stream, "sleep", sleep)

    async def run():
        req = request()
        first = {"frame": "abc", "profile": "안\n녕", "frame_id": "one"}
        second = dict(first, frame_id="two")
        waiting = {"frame": None}
        read = AsyncMock(side_effect=[first, first, second, *([waiting] * 9), PermissionError("private")])
        close = AsyncMock()
        response = await stream.stream_response(req, ("preview", "one", "two"), read, close)
        assert response.headers["content-type"] == "application/x-ndjson"
        assert response.headers["cache-control"] == "no-store"
        assert response.headers["x-accel-buffering"] == "no"

        sent = []

        async def send(message):
            sent.append(message)

        await response(req.scope, asyncio.Event().wait, send)
        assert sent[0]["status"] == 200
        assert sent[-1] == {"type": "http.response.body", "body": b"", "more_body": False}
        chunks = [message["body"] for message in sent[1:-1]]
        assert all(chunk.endswith(b"\n") and chunk.count(b"\n") == 1 for chunk in chunks)
        assert [json.loads(chunk.decode()) for chunk in chunks] == [first, second, waiting, waiting]
        assert [b - a for a, b in zip(times, times[1:])] == pytest.approx(
            [1 / 60] * 3 + [0.25] * 9
        )
        close.assert_awaited_once()

    asyncio.run(asyncio.wait_for(run(), 3))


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

        read = AsyncMock(return_value={"state": "waiting"})
        response = await stream.stream_response(req, key, read, close)
        task = asyncio.create_task(response(req.scope, asyncio.Event().wait, AsyncMock(side_effect=BrokenPipeError)))
        await started.wait()
        task.cancel()
        await asyncio.sleep(0)
        with pytest.raises(stream.StreamBusy):
            await stream.stream_response(req, key, read, close)
        finish.set()
        with pytest.raises(asyncio.CancelledError):
            await task
        assert closed.is_set()

    asyncio.run(asyncio.wait_for(run(), 2))


@pytest.mark.parametrize("cancel", [True, False])
def test_blocked_send_does_not_queue_and_releases_on_disconnect(cancel):
    async def run():
        req = request()
        key = ("screen", "blocked")
        read = AsyncMock(return_value={"png": "abc"})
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

        response = await stream.stream_response(req, key, read, close)
        task = asyncio.create_task(response(req.scope, receive, send))
        await blocked.wait()
        await asyncio.sleep(0.12)
        read.assert_awaited_once()
        if cancel:
            task.cancel()
            with pytest.raises(asyncio.CancelledError):
                await task
        else:
            disconnect.set()
            await task
        assert closed == [True]

    asyncio.run(asyncio.wait_for(run(), 2))
