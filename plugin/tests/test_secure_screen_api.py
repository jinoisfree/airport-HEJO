"""전용 인증 화면의 HTTP 경계와 카드 수명. 브라우저는 메모리 대역만 사용한다."""

import asyncio
import threading
import json
from types import SimpleNamespace
from unittest.mock import AsyncMock

import pytest

from harness import MOUNT_PREFIX, async_test, make_env
from hejo_app.head import browser_cdp
from hejo_app.head.browser_stream import MEDIA_TYPE
from hejo_app.head.secure_input import ENTERED, SecureInputs, validate_result
from hejo_app.head.secure_screen_protocol import ScreenStale, ScreenUnconfirmed

PNG = "aW1hZ2U="  # 그림 대역(Base64)
# 화면의 현재 초점에 보내는 글(미리보기와 도움 화면 공용): 1~2000자, 제어 문자는 줄바꿈·탭만.
GOOD_TEXTS = ["첫 줄\n\t둘째 줄\n", "가" * 2000, "😀" * 2000, "\n", "\t"]
BAD_TEXTS = ["", True, None, "a" * 2001, "😀" * 2001, "a\r\nb", "a\rb", "\0", "\x1b", "\x7f", "\x85", "a\u2028b", "a\u2029b",
             "a\n\x07"]


def decode(data: bytes):
    import struct

    size = struct.unpack(">I", data[:4])[0]
    header = json.loads(data[4:4 + size])
    length = struct.unpack(">I", data[4 + size:8 + size])[0]
    return header, data[8 + size:8 + size + length]


class Screen:
    origin = "https://example.com"

    def __init__(self):
        self.closed = 0
        self.calls = []
        self.latest = None
        self.count = 0

    def capture(self):
        self.count += 1
        self.latest = f"frame_{self.count}"
        return {"frame_id": self.latest, "png": PNG, "width": 2, "height": 3,
                "origin": self.origin, "private": "hidden"}

    def apply(self, body):
        if body["frame_id"] != self.latest:
            raise ScreenStale
        self.latest = None
        self.calls.append(body)

    def close(self):
        self.closed += 1


def card(env, screen, *, live=lambda: True, mode="screen"):
    env.client.headers["X-Hejo-Control"] = "ab" * 32
    service = env.runtime.service
    service.head.scope.assign("atlas", "")
    return service.secure_inputs.create(profile="atlas", topic_id="topic_1", session="session_1", mode=mode,
                                        label="인증", focus=screen, live=live)


@async_test
async def test_wheel_sequence_without_another_client_frame(hermes_home):
    from harness import SseStream

    async with make_env(hermes_home) as env:
        screen = Screen()
        screen.wheel_target = ("loader", 800, 600)
        screen.wheel = screen.calls.append
        screen.stream_capture = screen.capture
        path = f"/secure-inputs/{card(env, screen).id}/screen"
        headers = {"Accept": MEDIA_TYPE, "X-Hejo-Control": "ab" * 32}
        async with SseStream(env.app, MOUNT_PREFIX + path, headers=headers) as stream:
            frame, body = decode((await stream._next_message())["body"])
            assert frame["kind"] == "verified" and frame["image"] == "png" and body == b"image"
            assert frame["scroll_seq"] == 0 and "png" not in frame
            wheel = dict(scroll_id=frame["scroll_id"], scroll=12, x=0.3, y=0.6)
            other = {"X-Hejo-Control": "cd" * 32}
            assert (await env.request("POST", path, headers=other, body=dict(wheel, scroll_seq=1))).status_code == 409
            for seq, status in [(1, 200), (1, 409), (3, 409), (2, 200)]:
                assert (await env.post(path, dict(wheel, scroll_seq=seq))).status_code == status
        assert (await env.post(path, dict(wheel, scroll_seq=3))).status_code == 409
        assert [event["scroll_seq"] for event in screen.calls] == [1, 2]


@async_test
async def test_scroll_requires_exclusive_fields_and_live_stream(hermes_home, caplog):
    async with make_env(hermes_home) as env:
        screen = Screen()
        path = f"/secure-inputs/{card(env, screen).id}/screen"
        regular = "/topics/topic_1/deliveries/dlv_1/browser-preview/input"
        frame = await env.ok(await env.get(path))
        assert "scroll_id" not in frame and "scroll_seq" not in frame
        wheel = dict(scroll_id="ab" * 16, scroll_seq=1, scroll=800, x=0, y=0.9)
        for endpoint in (regular, path):
            for edits in (dict(scroll_seq=True), dict(scroll_seq=0), dict(scroll_seq=2**31),
                          dict(scroll_id="A" * 32), dict(scroll_id=None), dict(scroll=0),
                          dict(scroll=-801), dict(frame_id="a"), dict(key="Tab"), dict(text="x"),
                          dict(x=True), dict(y=1)):
                denied = await env.post(endpoint, {**wheel, **edits})
                assert denied.status_code == 400
                assert wheel["scroll_id"] not in denied.text
            denied = await env.post(endpoint, wheel)
            assert denied.status_code == 409
            assert wheel["scroll_id"] not in denied.text
        assert screen.calls == [] and wheel["scroll_id"] not in caplog.text


@async_test
async def test_help_stream_keeps_ownership_and_filters_frames(hermes_home):
    from harness import SseStream

    async with make_env(hermes_home) as env:
        screen = Screen()
        stopped = threading.Event()
        screen.stop_stream = stopped.set
        screen.stream_capture = screen.capture
        req = card(env, screen)
        base = f"/secure-inputs/{req.id}"
        path = MOUNT_PREFIX + base + "/screen"
        headers = {"Accept": MEDIA_TYPE, "X-Hejo-Control": "ab" * 32}
        async with SseStream(env.app, path, headers=headers) as stream:
            assert stream.status == 200
            assert stream.response_headers["cache-control"] == "no-store"
            assert stream.response_headers["content-type"] == MEDIA_TYPE
            # 연속 전송을 지원하지 않는 화면은 기존처럼 다시 조회해 입력 가능 화면을 보낸다.
            for number in (1, 2):
                frame, _ = decode((await stream._next_message())["body"])
                assert frame["frame_id"] == f"frame_{number}" and "private" not in frame
                assert frame["kind"] == "verified"
            other = dict(headers, **{"X-Hejo-Control": "cd" * 32})
            async with SseStream(env.app, path, headers=other) as duplicate:
                assert duplicate.status == 409
            assert not stopped.is_set()
            assert (await env.post(base, {"action": "done"})).status_code == 200
            kinds = set()
            while (message := await stream._next_message())["body"]:
                last, _ = decode(message["body"])
                kinds.add(last["kind"])
            assert last == {"kind": "state", "state": "waiting"}
            assert "pointer" not in kinds  # 도움 화면에는 포인터를 싣지 않는다
        for accept in ("application/x-ndjson", "application/json"):
            response = await env.request("GET", base + "/screen", headers={"Accept": accept})
            assert response.status_code == 404  # 끝난 요청. 옛 Accept도 JSON 단건 경로다
        assert stopped.is_set()
        assert screen.closed == 1 and req.result() == {"status": "done"}


@async_test
async def test_preview_input_rejects_ambiguous_or_stale_events(hermes_home, caplog):
    async with make_env(hermes_home) as env:
        path = "/topics/topic_1/deliveries/dlv_1/browser-preview/input"
        for extra in ({"confirmation_id": "x"}, {"x": .1, "y": .3}, {"scroll": 40},
                      {"key": "F12"}, {"scroll": 2, "x": 1, "y": .5}, {"text": "private-marker", "key": "Tab"}):
            response = await env.post(path, dict(frame_id="sample", **extra))
            assert response.status_code == 400
            assert response.headers["cache-control"] == "no-store"
            assert "private-marker" not in response.text
        stale = await env.post(path, {"frame_id": "sample", "text": "private-marker"})
        assert stale.status_code == 409 and stale.json()["error"]["code"] == "preview_stale"
        assert "private-marker" not in stale.text + caplog.text


@async_test
async def test_direct_keys_and_preview_retention(hermes_home):
    async with make_env(hermes_home) as env:
        store = env.runtime.service.secure_inputs
        env.runtime.service.head.scope.assign("atlas", "")
        env.client.headers["X-Hejo-Control"] = "ab" * 32
        tab = ("http://localhost:8123", "selected", "document")
        screen = Screen()
        request = store.create(profile="atlas", topic_id="topic_1", session="session_1",
                               mode="screen", label="인증", focus=screen, live=lambda: True, document=tab)
        assert request.item()["origin"] == "현재 탭"
        base = f"/secure-inputs/{request.id}"
        path = base + "/screen"
        assert not store.preview_allowed(tab)
        frame = await env.ok(await env.get(path))
        for invalid in ("Control", "F12", "", ["Enter"], 1, None):
            assert (await env.post(path, {"frame_id": frame["frame_id"], "key": invalid})).status_code == 400
        body = {"frame_id": frame["frame_id"], "key": "Backspace"}
        assert (await env.post(path, body)).status_code == 200
        assert (await env.post(path, body)).status_code == 409
        assert screen.calls == [body]
        assert (await env.post(base, {"action": "done"})).status_code == 200
        assert not store.preview_allowed(("http://127.0.0.1:8123", "selected", "later"))
        assert store.preview_allowed((tab[0], "other", None))


@async_test
async def test_only_first_controller_can_read_input_or_finish(hermes_home):
    async with make_env(hermes_home) as env:
        screen = Screen()
        base = f"/secure-inputs/{card(env, screen).id}"
        path = base + "/screen"
        env.client.headers.pop("X-Hejo-Control")
        assert (await env.get(path)).status_code == 409
        owner = {"X-Hejo-Control": "ab" * 32}
        other = {"X-Hejo-Control": "cd" * 32}
        assert (await env.request("GET", path, headers=owner)).status_code == 200
        body = {"frame_id": "frame_1", "scroll": 1}
        for headers in (other, [*owner.items(), *other.items()], {}):
            assert (await env.request("GET", path, headers=headers)).status_code == 409
            assert (await env.request("POST", path, headers=headers, body=body)).status_code == 409
            assert (await env.request("POST", base, headers=headers, body={"action": "done"})).status_code == 409
        assert screen.count == 1 and not screen.calls
        assert (await env.request("POST", path, headers=owner, body=body)).status_code == 200
        assert (await env.request("POST", base, headers=owner, body={"action": "done"})).status_code == 200


@async_test
async def test_screen_refuses_old_card_payloads_without_claiming_or_echoing(hermes_home, caplog):
    async with make_env(hermes_home) as env:
        screen = Screen()
        req = card(env, screen)
        path = f"/secure-inputs/{req.id}"
        for body, marker in [({"value": "sample-secret"}, "sample-secret"), ({"value": "834695"}, "834695"),
                             ({"keys": ["cb" * 16] * 6}, "cb" * 16)]:
            response = await env.post(path, body)
            assert response.status_code == 400 and response.headers["cache-control"] == "no-store"
            error = response.json()["error"]
            assert error["code"] == "invalid_request" and "screen" in error["message"]
            assert marker not in response.text + caplog.text
        assert not screen.calls and screen.count == 0
        assert (await env.ok(await env.get("/topics/topic_1/secure-inputs")))["items"] == [req.item()]
        assert (await env.get(path + "/screen")).status_code == 200
        assert await env.ok(await env.post(path, {"action": "done"})) == {"state": "done"}


@async_test
async def test_screen_only_latest_once_and_explicit_done(hermes_home):
    async with make_env(hermes_home) as env:
        screen = Screen()
        req = card(env, screen)
        base = f"/secure-inputs/{req.id}"
        path = base + "/screen"
        assert (await env.get(base + "/picture")).status_code == 404
        assert (await env.post(base, {"value": "secret"})).status_code == 400
        assert (await env.get(path)).headers["cache-control"] == "no-store"
        assert (await env.get(path)).json() == {"frame_id": "frame_2", "png": PNG, "width": 2, "height": 3,
                                                "origin": "https://example.com"}
        click = {"frame_id": "frame_2", "x": 0, "y": .99}
        old = await env.post(path, dict(click, frame_id="frame_1"))
        assert old.status_code == 409 and old.json()["error"]["code"] == "secure_input_stale"
        assert (await env.post(path, click)).json() == {"applied": True}
        assert (await env.post(path, click)).status_code == 409
        text = {"frame_id": (await env.get(path)).json()["frame_id"], "text": "가🛫" * 32}
        assert (await env.post(path, text)).json() == {"applied": True}
        assert screen.calls == [click, text]
        for delta in (-800, 800, 250):
            scroll = {"frame_id": (await env.get(path)).json()["frame_id"], "scroll": delta}
            if delta == 250:
                scroll.update(x=.125, y=.75)
            assert (await env.post(path, scroll)).json() == {"applied": True}
            assert screen.calls[-1] == scroll
            assert (await env.post(path, scroll)).status_code == 409
        assert (await env.get("/topics/topic_1/secure-inputs")).json()["items"] == [req.item()]
        assert (await env.post(base, {"action": "done"})).json() == {"state": "done"}
        assert req.result() == validate_result('{"status":"done"}', "screen")
        assert screen.closed == 1 and req.focus is None
        assert (await env.get(path)).status_code == (await env.post(path, text)).status_code == 404


@async_test
async def test_screen_refuses_start_and_requires_origin_confirmation(hermes_home, caplog):
    class Prepared(Screen):
        origin = "격리 창"
        confirmed = False

        def capture(self):
            if not self.confirmed:
                return {"state": "confirm", "origin": "https://example.com",
                        "confirmation_id": "latest", "png": "hidden"}
            raise ScreenStale

        def apply(self, body):
            if not self.confirmed and body == {"confirmation_id": "latest"}:
                self.confirmed = True
            else:
                raise ScreenStale

    async with make_env(hermes_home) as env:
        screen = Prepared()
        req = card(env, screen)
        base = f"/secure-inputs/{req.id}"
        path = base + "/screen"
        confirm = {"confirmation_id": "latest"}
        assert (await env.post(path, {"frame_id": "f", "scroll": 1})).status_code == 409
        invalid = await env.post(path, {"start": "https://example.com/private-path"})
        assert invalid.status_code == 400 and invalid.json()["error"]["code"] == "invalid_request"
        assert "private-path" not in invalid.text + caplog.text
        start = {"start": "https://example.com"}
        assert (await env.post(path, start)).status_code == 400
        prompt = await env.get(path)
        assert prompt.headers["cache-control"] == "no-store"
        assert prompt.json() == {"state": "confirm", "origin": "https://example.com", "confirmation_id": "latest"}
        assert (await env.post(path, {"confirmation_id": "old"})).status_code == 409
        assert (await env.post(path, confirm)).json() == {"applied": True}
        assert (await env.post(path, confirm)).status_code == 409
        stale = await env.get(path)
        assert stale.status_code == 409 and stale.json()["error"]["code"] == "secure_input_stale"
        assert (await env.post(base, {"action": "done"})).status_code == 409
        assert (await env.post(base + "/cancel", {})).status_code == 200


@async_test
async def test_connected_before_first_input_frame(hermes_home):
    class Loading(Screen):
        state = "waiting"

        def capture(self):
            if self.state is None:
                return super().capture()
            return {"state": self.state, "frame_id": "hidden", "png": PNG, "width": 2, "height": 3,
                    "origin": self.origin, "private": "hidden"}

    async with make_env(hermes_home) as env:
        screen = Loading()
        store = env.runtime.service.secure_inputs
        start = store._clock()
        request = card(env, screen)
        base = f"/secure-inputs/{request.id}"
        path = base + "/screen"
        for elapsed in range(0, 41, 10):
            store._clock = lambda: start + elapsed
            if elapsed >= 20:
                screen.state = "preview"
            response = await env.get(path)
            assert response.headers["cache-control"] == "no-store"
            expected = {"state": screen.state}
            if screen.state == "preview":
                expected.update(png=PNG, width=2, height=3, origin=screen.origin)
            assert response.json() == expected
            assert (await env.post(path, {"frame_id": "hidden", "key": "Enter"})).status_code == 409
            assert (await env.post(base, {"action": "done"})).status_code == 409
            assert not screen.calls
        screen.state = None
        frame = (await env.get(path)).json()
        assert frame["frame_id"] == "frame_1"
        assert (await env.post(base, {"action": "done"})).json() == {"state": "done"}
        assert store.wait(request) == {"status": "done"}


@async_test
async def test_screen_validation_before_apply(hermes_home):
    async with make_env(hermes_home) as env:
        screen = Screen()
        path = f"/secure-inputs/{card(env, screen).id}/screen"
        assert (await env.get(path, extra="1")).status_code == 400
        frame = (await env.get(path)).json()["frame_id"]
        good = {"frame_id": frame, "text": "secret"}
        assert (await env.request("POST", path, body=good, query={"extra": "1"})).status_code == 400
        for body in [[], {}, dict(good, frame_id=""), dict(good, x=0, y=0), dict(good, extra=0),
                     {"start": ""}, {"start": True}, {"start": "https://example.com", "extra": 0},
                     {"confirmation_id": ""}, {"confirmation_id": 1}, {"confirmation_id": "a\n"},
                     dict(good, confirmation_id="a"), dict(good, scroll=1),
                     {"frame_id": frame, "scroll": 40, "x": 0},
                     *[{"frame_id": frame, "scroll": 20, "x": 0, "y": v} for v in (True, -1, 1, None)],
                     *[{"frame_id": frame, "scroll": v} for v in (0, 801, -801, True, "1", 1.0, None)],
                     *[dict(good, text=t) for t in BAD_TEXTS],
                     *[{"frame_id": frame, "x": x, "y": 0} for x in (1, -.01, True, "0", None)]]:
            response = await env.post(path, body)
            assert response.status_code == 400 and response.json()["error"]["code"] == "invalid_request"
            assert response.headers["cache-control"] == "no-store" and "secret" not in response.text
        for raw in [r'{"frame_id":"f","text":"\ud800"}', '{"frame_id":"f","x":NaN,"y":0}',
                    '{"frame_id":"f","text":"a","text":"b"}', '{"confirmation_id":"a","confirmation_id":"b"}',
                    '{"start":"a","start":"b"}']:
            assert (await env.client.post(MOUNT_PREFIX + path, content=raw)).status_code == 400
        assert screen.calls == []
        for text in GOOD_TEXTS:
            body = {"frame_id": (await env.get(path)).json()["frame_id"], "text": text}
            # 글자마다 \u 표기로 불어난 본문도 통과한다.
            assert (await env.client.post(MOUNT_PREFIX + path, content=json.dumps(body))).status_code == 200
        assert [call["text"] for call in screen.calls] == GOOD_TEXTS
        assert (await env.post(path.removesuffix("/screen") + "/cancel", {})).status_code == 200


@async_test
async def test_preview_text_shares_the_screen_rule(hermes_home, caplog):
    async with make_env(hermes_home) as env:
        path = "/topics/topic_1/deliveries/dlv_1/browser-preview/input"
        send = env.runtime.service.head.browser_preview.input = AsyncMock(return_value={"applied": True})
        for text in BAD_TEXTS:
            response = await env.post(path, {"frame_id": "sample", "text": text})
            assert response.status_code == 400 and response.json()["error"]["code"] == "invalid_request"
        send.assert_not_awaited()
        for text in GOOD_TEXTS:
            response = await env.client.post(MOUNT_PREFIX + path, content=json.dumps({"frame_id": "sample", "text": text}))
            assert response.status_code == 200
        assert [call.args[3]["text"] for call in send.await_args_list] == GOOD_TEXTS
        assert GOOD_TEXTS[0] not in caplog.text


@async_test
async def test_text_card_keeps_64_characters_on_one_line(hermes_home, monkeypatch):
    async with make_env(hermes_home) as env:
        send = AsyncMock(return_value=ENTERED)
        monkeypatch.setattr(browser_cdp, "insert_text", send)
        request = card(env, SimpleNamespace(origin="https://example.com"), mode="text")
        for value in ("가" * 65, "a\nb", "a\tb", "a\u2028b", ""):
            response = await env.post(f"/secure-inputs/{request.id}", {"value": value})
            assert response.status_code == 400 and response.json()["error"]["code"] == "invalid_request"
        send.assert_not_awaited()
        assert (await env.post(f"/secure-inputs/{request.id}", {"value": "가" * 64})).status_code == 200
        send.assert_awaited_once()


@pytest.mark.parametrize("reason", ["cancel", "expire", "lost", "abandon"])
@pytest.mark.parametrize("sent", [False, True])
def test_screen_disposal(reason, sent):
    live = True
    screen = Screen()
    now = 0
    store = SecureInputs(clock=lambda: now)
    req = store.create(profile="atlas", session="s", topic_id="t", label="인증",
                       mode="screen", focus=screen, live=lambda: live)
    assert store.screen_live(req)
    if sent:
        frame = store.screen_action(req, None, control="ab" * 32)
        store.screen_action(req, {"frame_id": frame["frame_id"], "text": "secret"}, control="ab" * 32)
    if reason == "cancel":
        assert store.cancel(req.id)
    elif reason == "expire":
        now = req.expires
    elif reason == "lost":
        live = False
    else:
        store.abandon(req)
    assert not store.screen_live(req)
    assert store.get(req.id) is None and screen.closed == 1 and req.done.is_set()
    expected = {"cancel": "cancelled", "expire": "expired"}.get(reason, "failed")
    assert store.wait(req) == {"status": "unconfirmed" if sent else expected}


@async_test
async def test_other_mode_and_lost_rights_during_capture(hermes_home):
    async with make_env(hermes_home) as env:
        screen = Screen()
        path = f"/secure-inputs/{card(env, screen, mode='text').id}/screen"
        assert (await env.get(path)).status_code == 404
        assert (await env.post(path, {"frame_id": "f", "text": "secret"})).status_code == 404
        live = threading.Event()
        live.set()
        req = card(env, screen, live=live.is_set)
        capture = screen.capture

        def revoke():
            live.clear()
            return capture()

        screen.capture = revoke
        response = await env.get(f"/secure-inputs/{req.id}/screen")
        assert response.status_code == 404 and PNG not in response.text
        assert screen.closed == 1 and not screen.calls


@async_test
async def test_close_failure_never_returns_done(hermes_home):
    async with make_env(hermes_home) as env:
        screen = Screen()
        req = card(env, screen)
        base = f"/secure-inputs/{req.id}"

        def fail():
            # 폐기 작업이 다른 요청의 잠금을 막지 않는다.
            assert env.runtime.service.secure_inputs.get(req.id) is None
            raise RuntimeError

        assert (await env.get(base + "/screen")).status_code == 200
        screen.close = fail
        response = await env.post(base, {"action": "done"})
        assert response.status_code == 404
        assert req.done.is_set() and req.result() == {"status": "failed"}


@pytest.mark.parametrize("reason", ["cancel", "unknown", "error"])
@async_test
async def test_screen_concurrent_input_and_late_result(hermes_home, caplog, reason):
    async with make_env(hermes_home) as env:
        screen = Screen()
        req = card(env, screen)
        base = f"/secure-inputs/{req.id}"
        path = base + "/screen"
        body = {"frame_id": (await env.get(path)).json()["frame_id"], "text": "sensitive-value"}
        started, release = threading.Event(), threading.Event()

        def slow_apply(data):
            screen.calls.append(data)
            started.set()
            assert release.wait(3)
            if reason == "unknown":
                raise ScreenUnconfirmed(data)
            if reason == "error":
                raise RuntimeError(data)

        screen.apply = slow_apply
        task = asyncio.create_task(env.post(path, body))
        try:
            assert await asyncio.to_thread(started.wait, 2)
            assert (await env.post(path, body)).status_code == 404
            assert (await env.post(base, {"action": "done"})).status_code == 404
            if reason == "cancel":
                assert (await env.post(base + "/cancel", {})).status_code == 200
        finally:
            release.set()
        response = await task
        assert response.status_code == 409 and response.json()["error"]["code"] == "secure_input_unconfirmed"
        assert body["text"] not in response.text + caplog.text
        assert (await env.post(path, body)).status_code == 404
        assert screen.calls == [body] and screen.closed == 1 and req.result() == {"status": "unconfirmed"}
