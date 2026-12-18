"""계약 경계부터 임시 저장소까지. 개인 환경이나 실제 브라우저를 사용하지 않는다."""
import asyncio
import base64
import hashlib
import json
from unittest.mock import Mock

import pytest
from fake_hermes import Complete, Delta
from harness import async_test, make_env, new_topic, send
from starlette.requests import Request

from hejo_app.errors import ApiError
from hejo_app.head.recall_api import dispatch
from hejo_app.head.recall_service import RecallService
from hejo_app.head.types import HeadState, SessionFlags


@pytest.fixture
def service(tmp_path, mem, clock):
    mem.save_state(HeadState(profile="hera"))
    return RecallService(tmp_path, mem, clock, guard=lambda: True)


def request(body, **extra):
    headers = {b"cookie": b"test", b"content-type": b"application/json", b"host": b"example.com"}
    headers.update({k.encode(): v.encode() for k, v in extra.items()})

    async def receive():
        return {"type": "http.request", "body": body, "more_body": False}

    return Request({"type": "http", "method": "POST", "scheme": "https", "path": "/",
                    "headers": list(headers.items()), "state": {"session": object()}}, receive)


def call(service, op, **body):
    return asyncio.run(dispatch(request(json.dumps(dict(op=op, **body)).encode()), service))


REGISTER = dict(source="first", device="local", kind="claude_app", consent=True, model=True, backup=True)


def test_http_roundtrip(service):
    assert call(service, "configure", revision=0, **REGISTER)["revision"] == 1
    chat = [dict(uuid="chat", chat_messages=[dict(uuid="message", sender="human", text="사업 방향 변경")])]
    data = base64.b64encode(json.dumps(chat).encode()).decode()
    for _ in range(2):
        state = call(service, "ingest", revision=1, source="first", device="local",
                     format="json", data=data, confirmed=True)
        assert state["sources"][0]["count"] == 1
    flags = SessionFlags("session", "topic", "hera", None, None)
    row, = service.head_search(flags, "지난번 클로드에서 사업 방향에 대해 무슨 얘기 했었지?", 3)
    assert service.mem.protected("topic.topic")
    assert service.is_private(flags)
    assert call(service, "search", query="사업")["items"] == [row]
    assert call(service, "export", source="first", confirm=True)["items"] == [row]
    assert call(service, "read", id=row["id"])["items"] == [row]
    assert call(service, "refresh", revision=1)["sources"][0]["state"] == "pending"
    name, = call(service, "backup", revision=1, confirm=True)["backups"]
    automatic = service.backups.create(1)
    folder = service.store.root / "backups"
    marker = folder / "current.json"
    assert json.loads(marker.read_bytes()) == dict(name=automatic,
        sha256=hashlib.sha256((folder / automatic).read_bytes()).hexdigest())
    service.mem.save_state(HeadState(profile="hera", revision=2))
    assert service.head_search(flags, "사업", 3) == []
    assert not call(service, "status")["sources"][0]["model"]
    call(service, "forget", revision=1, id=row["id"], confirm=True)
    assert not marker.exists()
    call(service, "restore", revision=2, name=name, confirm=True)
    assert not call(service, "search", query="사업")["items"]
    assert not call(service, "disconnect", source="first", revision=3, confirm=True)["sources"]


def test_preflight_before_decode(service, monkeypatch):
    parser = Mock(side_effect=AssertionError)
    monkeypatch.setattr("hejo_app.head.recall_service.parse_import", parser)
    call(service, "configure", revision=0, **REGISTER)
    params = dict(source="first", revision=1, device="local", format="json", data="abc", confirmed=True)
    for change in (dict(source="unknown"), dict(revision=0), dict(device="wrong"), dict(confirmed=1),
                   dict(confirmed=False), dict(unknown=True), dict(revision=True)):
        with pytest.raises(ApiError) as exc:
            call(service, "ingest", **(params | change))
        assert exc.value.status == (409 if change == dict(revision=0) else 400)
    assert not parser.called


@pytest.mark.parametrize("headers", [{"origin": "null"}, {"sec-fetch-site": "same-origin"}, {"cookie": ""}])
def test_browser_denied(service, headers):
    with pytest.raises(ApiError):
        asyncio.run(dispatch(request(b'{"op":"status"}', **headers), service))


def test_disabled(tmp_path, mem, clock, monkeypatch):
    monkeypatch.delenv("HEJO_RECALL_VOLUME_UUID", raising=False)
    service = RecallService(tmp_path, mem, clock)
    assert call(service, "status")["storage"] == "unconfigured"
    with pytest.raises(ApiError):
        call(service, "configure", revision=0, **REGISTER)
    assert not service.store.root.exists()
    with pytest.raises(ApiError):
        asyncio.run(dispatch(request(b'{"op":"status","op":"status"}'), service))


def test_volume_gate(tmp_path, monkeypatch):
    import plistlib
    import subprocess
    import uuid
    from hejo_app.head.recall_service import volume_guard

    identity = str(uuid.uuid4())
    reply = Mock()
    monkeypatch.setattr(subprocess, "run", lambda *a, **kw: reply)
    valid = dict(VolumeUUID=identity, Internal=False, FileVault=True, SolidState=True, MountPoint=str(tmp_path))
    for bad in [dict(VolumeUUID=str(uuid.uuid4())), dict(Internal=True), dict(FileVault=False),
                dict(SolidState=False)]:
        reply.stdout = plistlib.dumps(valid | bad)
        assert not volume_guard(tmp_path, identity)()
    reply.stdout = plistlib.dumps(valid)
    assert volume_guard(tmp_path, identity)()


@async_test
async def test_private_answer_not_attached_to_staff(hermes_home):
    async with make_env(hermes_home) as env:
        env.fake.toolset_configured["hejo_head"] = True
        await env.ok(await env.put("/head", {"profile": "default", "revision": 0}))
        _, topic = await new_topic(env, members=("default", "atlas"), lead="atlas")
        env.fake.script("default", Delta("보호할 합성 답"), Complete())
        await send(env, topic, "보호할 합성 질문", ["default"])
        await env.idle()
        mem = env.runtime.head.mem
        mem.protect_session(mem.session_for(topic, "default"))
        await send(env, topic, "새 요청", ["atlas"])
        await env.idle()
        turn = env.fake.calls_of("run_turn")[-1]
        assert turn["profile"] == "atlas"
        assert "보호할 합성" not in (turn["context_block"] or "")
