"""계약 경계부터 임시 저장소까지. 개인 환경이나 실제 브라우저를 사용하지 않는다."""
import asyncio
import base64
import hashlib
import json
import plistlib
import subprocess
import uuid
from concurrent.futures import wait
from pathlib import Path
from unittest.mock import Mock

import pytest
from fake_hermes import Complete, Delta
from harness import async_test, make_env, new_topic, send
from starlette.requests import Request

from hejo_app.errors import ApiError
from hejo_app.head.recall_api import dispatch
from hejo_app.head.recall_service import RecallService
from hejo_app.head.types import HeadState, SessionFlags
from hejo_app.runtime import dispatch_head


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


def test_summary_is_per_input_and_rejected_files_do_not_change_storage(service):
    call(service, "configure", revision=0, **REGISTER)
    chats = [
        dict(uuid="chat", chat_messages=[
            dict(uuid="a", sender="human", text="질문"),
            dict(uuid="b", sender="assistant", text="무시할 사본", content=[
                dict(type="text", text=" "), dict(type="future", text="숨긴 자료"),
                dict(type="text", text="답변")])]),
        dict(uuid="blank", chat_messages=[]),
        dict(uuid="no-user", chat_messages=[dict(uuid="c", sender="assistant", text="단독 답변")]),
    ]

    def submit():
        data = base64.b64encode(json.dumps(chats).encode()).decode()
        return call(service, "ingest", revision=1, source="first", device="local",
                    format="json", data=data, confirmed=True)

    for _ in range(2):
        result = submit()
        assert result.pop("import_summary") == dict(conversations=1, messages=2,
                                                   skipped_conversations=2, blank_blocks=1,
                                                   unsupported_blocks=1)
        assert result == call(service, "status")
        assert result["sources"][0]["count"] == 2
    assert {r["text"] for r in call(service, "export", source="first", confirm=True)["items"]} == {"질문", "답변"}
    chats[0]["uuid"] = "other"
    chats[-1]["chat_messages"][0]["automated"] = True
    with pytest.raises(ApiError) as exc:
        submit()
    assert exc.value.status == 400
    assert call(service, "status") == result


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
    assert call(service, "status") == dict(storage="unconfigured", revision=0, items=[], sources=[], backups=[])
    with pytest.raises(ApiError):
        call(service, "configure", revision=0, **REGISTER)
    assert not service.store.root.exists()
    with pytest.raises(ApiError):
        asyncio.run(dispatch(request(b'{"op":"status","op":"status"}'), service))


def test_volume_gate(tmp_path, monkeypatch):
    from hejo_app.head.recall_volume import volume_guard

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


def test_dedicated_volume_isolates_db_backup_and_revocation(tmp_path, monkeypatch, mem, clock):
    legacy = tmp_path / "legacy"
    legacy.mkdir()
    marker = legacy / "hejo.db"
    marker.write_bytes(b"unchanged")
    mount = tmp_path.resolve() / "external"
    parent = mount / "hejo_app"
    parent.mkdir(mode=0o700, parents=True)
    identity = str(uuid.uuid4())
    meta = dict(VolumeUUID=identity, Internal=False, FileVault=True, SolidState=True,
                GlobalPermissionsEnabled=True, MountPoint=str(mount))
    monkeypatch.setenv("HEJO_RECALL_MOUNT", str(mount))
    monkeypatch.setenv("HEJO_RECALL_VOLUME_UUID", identity)
    monkeypatch.setattr(Path, "is_mount", lambda p: p == mount)

    def inspect(args, **kwargs):
        assert args == ["/usr/sbin/diskutil", "info", "-plist", str(mount)]
        return Mock(stdout=plistlib.dumps(meta))

    monkeypatch.setattr(subprocess, "run", inspect)
    mem.save_state(HeadState(profile="hera"))
    service = RecallService(legacy, mem, clock)
    root = parent / "recall"
    assert call(service, "status")["storage"] == "ready"
    assert not root.exists()
    call(service, "configure", revision=0, **REGISTER)
    chat = [dict(uuid="one", chat_messages=[dict(uuid="two", sender="human", text="합성 기록")])]
    call(service, "ingest", revision=1, source="first", device="local", format="json",
         data=base64.b64encode(json.dumps(chat).encode()).decode(), confirmed=True)
    assert (root / "recall.db").is_file()
    name, = call(service, "backup", revision=1, confirm=True)["backups"]
    assert (root / "backups" / name).is_file()
    assert len(call(service, "search", query="합성")["items"]) == 1
    assert call(service, "status")["data_backup"] == dict(day=None, cloud=None, trouble=None)
    asyncio.run(service.data.tick())
    state = call(service, "status")
    assert state["backups"] == [name]
    assert (root / "backups" / f"data-{state['data_backup'].pop('day')}.bin").is_file()
    assert state["data_backup"] == dict(cloud=None, trouble=None)
    meta["GlobalPermissionsEnabled"] = False
    assert call(service, "status")["storage"] == "unavailable"
    with pytest.raises(ApiError):
        call(service, "search", query="합성")
    meta["GlobalPermissionsEnabled"] = True
    assert call(service, "status")["sources"][0]["count"] == 1
    mount.rename(tmp_path / "offline")
    parent.mkdir(mode=0o700, parents=True)
    assert call(service, "status")["storage"] == "unavailable"
    with pytest.raises(ApiError):
        call(service, "configure", revision=0, **REGISTER)
    assert not root.exists()
    assert list(legacy.iterdir()) == [marker] and marker.read_bytes() == b"unchanged"


def test_mount_without_identity_never_enables_storage(tmp_path, monkeypatch, mem, clock):
    monkeypatch.setenv("HEJO_RECALL_MOUNT", str(tmp_path / "offline"))
    monkeypatch.delenv("HEJO_RECALL_VOLUME_UUID", raising=False)
    service = RecallService(tmp_path, mem, clock)
    assert not service.enabled
    assert call(service, "status")["storage"] == "unconfigured"
    assert not (tmp_path / "offline").exists()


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


@pytest.mark.parametrize("read", ["hejo_candidates", "messages"])
@async_test
async def test_a_topic_deleted_while_the_head_reads_it_gives_no_private_answer(hermes_home, read):
    """헤드의 대화 검색(`hejo_candidates`)과 주제 읽기(`messages`)가 글을 읽은 직후, 거르기 전에 사용자가 그 주제를 지운다."""
    async with make_env(hermes_home) as env:
        env.fake.toolset_configured["hejo_head"] = True
        await env.ok(await env.put("/head", {"profile": "default", "revision": 0}))
        topics = {}
        for name in ("보호할", "남는"):
            _, topics[name] = await new_topic(env, members=("default", "atlas"), lead="atlas")
            env.fake.script("default", Delta(f"{name} 합성 답"), Complete())
            await send(env, topics[name], f"{name} 합성 질문", ["default"])
            await env.idle()
        mem, loop, topic = env.runtime.head.mem, asyncio.get_running_loop(), topics["보호할"]
        mem.protect_session(mem.session_for(topic, "default"))
        session = env.fake.calls_of("run_turn")[-1]["session"]
        command = dict(action="read", topic_id=topic) if read == "messages" else \
            dict(action="search", kind="conversation", query="합성")

        def use():
            """헤드의 도구는 이벤트 루프 밖의 스레드에서 돈다(`tool_relay`)."""
            return asyncio.to_thread(lambda: json.loads(dispatch_head("default", session, {"command": command})))

        usual = await use()
        texts = [row["text"] for row in usual["rows"]]
        assert "보호할 합성 질문" in texts and "보호할 합성 답" not in texts
        real, deleting = getattr(mem, read), []

        def racing(*args, **kwargs):
            found = real(*args, **kwargs)
            if not deleting:
                deleting.append(asyncio.run_coroutine_threadsafe(env.delete(f"/topics/{topic}"), loop))
                wait(deleting, timeout=1)              # 삭제가 거르기가 끝날 때까지 기다리게 되면 여기서는 끝나지 않는다
            return found

        setattr(mem, read, racing)
        assert await use() == usual
        await env.ok(await asyncio.wrap_future(deleting[0]))
        assert mem.session_for(topic, "default") is None and mem.messages(topic) == []
        after = await use()
        assert "보호할 합성" not in json.dumps(after, ensure_ascii=False) and after["ok"] is (read != "messages")
