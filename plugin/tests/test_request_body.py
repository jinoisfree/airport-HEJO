"""필수·선택 JSON 본문과 웹앱 시험 서버의 보안 입력을 브라우저 없이 검사한다."""

import json
from unittest.mock import patch

import pytest

from harness import MOUNT_PREFIX, async_test, make_env, new_topic
from webapp_server import FakeSecure


@async_test
async def test_required_body_rejects_before_dispatch_and_keeps_route_validation(hermes_home):
    async with make_env(hermes_home) as env:
        service = env.runtime.service
        schedule = "/schedules/mira/a1b2c3d4e5f6"
        collection = "/artifacts/collections"
        for method, path, target, operation in (
            ("POST", "/projects", service, "create_project"),
            ("POST", collection, service.artifacts, "create_collection"),
            ("PUT", schedule, service.schedules.book, "put"),
        ):
            with patch.object(target, operation) as dispatch:
                for raw in (b"", b" \r\n", b"{", b"\xff", b"[" * 100_000):
                    response = await env.client.request(method, MOUNT_PREFIX + path, content=raw)
                    assert response.status_code == 400
                    assert response.json()["error"]["code"] == "invalid_request"
                    if path != "/projects":
                        assert response.headers["cache-control"] == "no-store"
                dispatch.assert_not_called()

        project = await env.ok(await env.post("/projects", {"name": "계획", "members": ["mira"]}), 201)
        assert project["name"] == "계획"
        created = await env.ok(await env.post(collection, {"name": "모음"}), 201)
        assert created["name"] == "모음" and created["count"] == 0
        for body in ([], {"name": "예약", "extra": True}):
            response = await env.put(schedule, body)
            assert response.status_code == 400 and response.json()["error"]["code"] == "invalid_request"
        assert (await env.ok(await env.get("/schedules")))["schedules"] == []
        linked = await env.ok(await env.put(schedule, {"name": "예약"}))
        assert linked["name"] == "예약" and linked["job_id"] == "a1b2c3d4e5f6"


@async_test
async def test_optional_body_empty_and_present(hermes_home):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        path = f"{MOUNT_PREFIX}/topics/{topic}/interrupt"
        with patch.object(env.runtime.service, "interrupt", wraps=env.runtime.service.interrupt) as interrupt:
            malformed = await env.client.post(path, content=b"{")
            assert malformed.status_code == 400 and malformed.json()["error"]["code"] == "invalid_request"
            interrupt.assert_not_called()
            for raw, expected in ((b"", None), (b" \t\n", None), (b"{}", {}), (b'{"profiles":["mira"]}', {"profiles": ["mira"]})):
                assert await env.ok(await env.client.post(path, content=raw)) == {"interrupted": []}
                interrupt.assert_awaited_with(topic, expected)


@async_test
async def test_specialized_inputs_still_reject_duplicate_keys(hermes_home):
    async with make_env(hermes_home) as env:
        for path, raw in (
            ("/topics/t/deliveries/d/browser-preview/control", b'{"action":"release","action":"release"}'),
            ("/secure-inputs/missing/screen", b'{"frame_id":"f","key":"Enter","key":"Enter"}'),
        ):
            response = await env.client.post(MOUNT_PREFIX + path, content=raw)
            assert response.status_code == 400 and response.json()["error"]["code"] == "invalid_request"
            assert response.headers["cache-control"] == "no-store"


async def _post(secure, path, raw, status):
    scope = {"type": "http", "method": "POST", "path": MOUNT_PREFIX + path, "query_string": b"", "headers": []}
    messages = []

    async def send(message):
        messages.append(message)

    assert await secure.answer(scope, raw, send)
    start, end = messages
    assert start["type"] == "http.response.start" and start["status"] == status
    headers = {key.lower(): value for key, value in start["headers"]}
    assert headers[b"cache-control"] == b"no-store"
    assert end["type"] == "http.response.body" and not end.get("more_body")
    assert int(headers[b"content-length"]) == len(end["body"])
    return json.loads(end["body"])


@pytest.mark.parametrize("bad", [b"", b"{"])
@async_test
async def test_webapp_wait_submit_keeps_card_on_error(bad):
    secure = FakeSecure()
    path = "/secure-inputs/" + secure.add("topic", "wait")
    assert (await _post(secure, path, bad, 400))["error"]["code"] == "invalid_request"
    assert secure.submitted == [] and secure.cancelled == []
    assert await _post(secure, path, b'{"action":"done"}', 200) == {"state": "done"}
    assert secure.submitted == [{"action": "done"}] and secure.cancelled == []


@pytest.mark.parametrize("bad, valid", [(b'{"extra":1}', b""), (b"{", b"{}")])
@async_test
async def test_webapp_wait_cancel_keeps_card_on_error(bad, valid):
    secure = FakeSecure()
    card = secure.add("topic", "wait")
    path = f"/secure-inputs/{card}/cancel"
    assert (await _post(secure, path, bad, 400))["error"]["code"] == "invalid_request"
    assert secure.cancelled == [] and secure.submitted == []
    assert await _post(secure, path, valid, 200) == {"state": "cancelled"}
    assert secure.cancelled == [card] and secure.submitted == []
