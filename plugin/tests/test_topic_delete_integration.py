"""한 개인 DB를 쓰는 일반·개발실 삭제와 금고 요청 무효화를 공개 라우터에서 확인한다."""

import asyncio
import base64
import hashlib
from unittest.mock import Mock

import pytest
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec

from harness import async_test, make_env
from hejo_app import attachments, errors
from hejo_app.studio.development import JobService
from hejo_app.studio.paseo import PaseoConnector
from hejo_app.studio.paseo.connector import TABS_READ_LIMIT
from hejo_app.studio.paseo.discovery import status
from hejo_app.studio.service import ServiceChat
from hejo_app.vault_devices import VaultDevices
from hejo_app.vault_types import signing_data
from seed import Seeder


async def _chat_job(env):
    """개발 세션이 없는 대화 모드로 실제 작업과 연결 주제를 한 쌍 만든다."""
    svc = env.runtime.service
    svc.studio_chat = ServiceChat(svc)
    svc.studio_jobs = JobService(
        svc.store.path, connector=None, targets=dict, inspect=None, consent=None, pusher=None, guest_tool=None,
        readiness=lambda: status("paseo_missing"), chat=svc.studio_chat,
    )
    create = dict(command="create", request_id="req_chat_1", developer="mira", beneficiary="mira",
                  target="tool", title="서식", prompt="서식을 살펴봐 줘")
    job = (await env.ok(await env.post("/studio/jobs", create)))["job"]
    await env.idle()
    delete = dict(command="delete", request_id="req_del", job_id=job["job_id"], revision=job["revision"])
    return create, delete, job["topic_id"]


@pytest.mark.parametrize("from_studio", [False, True])
@async_test
async def test_same_deletion_from_each_window(hermes_home, from_studio):
    async with make_env(hermes_home) as env:
        create, delete, tid = await _chat_job(env)
        path = "/topics/" + tid
        jobs = "/studio/jobs"
        store = env.runtime.store
        before = dict(env.fake.sessions)
        # 보관은 가역적이다. 실제 삭제 전까지 일반 연결이 남는다.
        archive = dict(delete, command="archive", request_id="archive_chat")
        archived = (await env.ok(await env.post(jobs, archive)))["job"]
        assert "delete" in archived["capabilities"]
        assert (await env.post(jobs, delete)).status_code == 409
        assert (await env.get(path)).status_code == 200
        delete["revision"] = archived["revision"]
        if from_studio:
            assert await env.ok(await env.post(jobs, delete)) == {"id": delete["job_id"], "deleted": True}
        else:
            assert await env.ok(await env.delete(path)) == {"id": tid, "deleted": True}
        assert (await env.delete(path)).status_code == 404
        assert (await env.post(jobs, delete)).status_code == 404
        assert (await env.get(path + "/messages")).status_code == 404
        assert not (await env.ok(await env.post(jobs, dict(command="list", developer="mira"))))["items"]
        assert not store.scalar("SELECT 1 FROM studio_chat_topics WHERE topic_id=?", (tid,))
        assert not store.scalar("SELECT 1 FROM messages WHERE topic_id=?", (tid,))
        assert not store.all("PRAGMA foreign_key_check")
        assert env.fake.sessions == before
        replay = await env.ok(await env.post(jobs, create), 409)
        assert replay["error"]["code"] == "conflict"
        other = (await env.ok(await env.post(jobs, dict(create, request_id="req_chat_2"))))["job"]
        assert other["job_id"] != delete["job_id"] and other["topic_id"] != tid
        await env.idle()


@async_test
async def test_busy_linked_topic_cannot_bypass_either_entry_point(hermes_home):
    async with make_env(hermes_home) as env:
        _, delete, tid = await _chat_job(env)
        store = env.runtime.store
        store.run("UPDATE deliveries SET state='running' WHERE topic_id=?", (tid,))
        before = list(env.fake.calls)
        refusal = await env.ok(await env.delete("/topics/" + tid), 409)
        assert refusal["error"]["code"] == "topic_busy"
        assert (await env.post("/studio/jobs", delete)).status_code == 409
        assert store.scalar("SELECT 1 FROM topics WHERE id=?", (tid,))
        assert store.scalar("SELECT 1 FROM studio_jobs WHERE topic_id=?", (tid,))
        assert not any(name in ("stop", "cancel", "delete") for name, *_ in env.fake.calls[len(before):])


@async_test
async def test_both_entry_points_enforce_permissions_and_single_commit(hermes_home, monkeypatch):
    async with make_env(hermes_home) as env:
        create, delete, tid = await _chat_job(env)
        store, service = env.runtime.store, env.runtime.service
        path = "/topics/" + tid
        file = attachments.save(store, tid, "a.txt", "text/plain", data=b"keep", kind="file")
        blob = attachments.attachment_path(store, file["id"])
        with monkeypatch.context() as patch:
            patch.delitem(env.fake.profiles, create["developer"])
            assert (await env.delete(path)).status_code == 403
            assert (await env.post("/studio/jobs", delete)).status_code == 403
        # 두 종류의 행이 모두 삭제된 시점에 오류를 일으킨다. 별도 커밋이면 원본이 사라진다.
        original = service.studio_jobs.delete_in_transaction

        def fail(db, guard):
            original(db, guard)
            raise errors.ApiError(409, "conflict", "중단")

        with monkeypatch.context() as patch:
            patch.setattr(service.studio_jobs, "delete_in_transaction", fail)
            assert (await env.delete(path)).status_code == 409
            assert (await env.post("/studio/jobs", delete)).status_code == 409
        assert blob.read_bytes() == b"keep"
        assert (await env.get(path)).status_code == 200
        assert store.scalar("SELECT 1 FROM studio_chat_topics WHERE topic_id=?", (tid,))
        assert store.scalar("SELECT 1 FROM studio_jobs WHERE topic_id=?", (tid,))
        assert not store.scalar("SELECT 1 FROM studio_deleted_creates")
        results = await asyncio.wait_for(asyncio.gather(env.post("/studio/jobs", delete), env.delete(path)), timeout=10)
        assert sorted(r.status_code for r in results) == [200, 404]
        assert not blob.exists() and not store.scalar("SELECT 1 FROM topics WHERE id=?", (tid,))
        assert not store.scalar("SELECT 1 FROM studio_jobs WHERE topic_id=?", (tid,))


@async_test
async def test_deleted_session_loses_only_its_vault_request_and_retains_recall_protection(hermes_home):
    async with make_env(hermes_home) as env:
        svc = env.runtime.service
        key = ec.generate_private_key(ec.SECP256R1())
        raw = key.public_key().public_bytes(serialization.Encoding.X962, serialization.PublicFormat.UncompressedPoint)
        device = hashlib.sha256(raw).hexdigest()
        VaultDevices(hermes_home / "hejo_app").register(base64.b64encode(raw).decode(), device)
        svc.head.scope.assign("nova", "")
        svc.head.scope.set_managed("mira", True)
        seed = Seeder(env.runtime)
        seed.project("proj_test", "프로젝트", members=[("mira", "Mira", None)])
        for n, manager in enumerate(("bitwarden", "onepassword"), start=1):
            tid, sid, session = f"topic_{n}", f"tsess_{n}", f"worker_{n}"
            seed.topic(tid, "proj_test", n, "대화")
            seed.session(sid, tid, "mira", hermes_session_id=session)
            assert svc.vault_requests.create("mira", session, manager)
        mem = svc.head.mem
        mem.protect_session(mem.session_flags("tsess_1"))

        async def vault(action, **params):
            return await svc.vault_requests.handle("test", dict(
                profile="nova", action=action, params=dict(device=device, **params)))

        cards = {item["manager"]: item for item in (await vault("approval.pending"))["items"]}
        assert set(cards) == {"bitwarden", "onepassword"}
        old = cards["bitwarden"]
        signature = key.sign(signing_data(old, "approve"), ec.ECDSA(hashes.SHA256()))
        svc.store.run("CREATE TRIGGER reject_topic_delete AFTER DELETE ON topics BEGIN SELECT RAISE(ABORT,'test'); END")
        assert (await env.delete("/topics/topic_1")).status_code == 503
        assert set(svc.vault_requests._pending) == {old["id"], cards["onepassword"]["id"]}
        svc.store.run("DROP TRIGGER reject_topic_delete")
        await env.ok(await env.delete("/topics/topic_1"))
        # 목록 조회 자체도 신원을 다시 확인한다. 조회 전에 실제 대기열에서 제거됐는지 따로 검증한다.
        assert list(svc.vault_requests._pending) == [cards["onepassword"]["id"]]
        assert mem.protected("topic.topic_1") and mem.protected("session.tsess_1")
        assert (await vault("approval.pending"))["items"] == [cards["onepassword"]]
        with pytest.raises(errors.ApiError) as failure:
            await vault("approval.decide", decision="approve", id=old["id"],
                        signature=base64.b64encode(signature).decode())
        assert failure.value.status == 400


def test_deletion_requires_all_tabs_including_archived(monkeypatch):
    connector = PaseoConnector()
    wire = Mock()
    monkeypatch.setattr(connector, "_with", lambda read: read(wire))
    tab = dict(id="closed", status="closed", archivedAt="yesterday", pendingPermissions=[{"id": "waiting"}])
    page = dict(entries=[{"agent": tab}], pageInfo={"hasMore": False, "totalCount": 1})
    wire.request.return_value = page
    assert connector.tabs("workspace") == []
    closed, = connector.tabs("workspace", include_archived=True)
    assert closed["state"] == "closed" and closed["pending"] == 1
    assert wire.request.call_args.args[0]["filter"]["includeArchived"] is True
    for bad in ({"hasMore": True}, {"hasMore": False, "totalCount": 2}, {}):
        wire.request.return_value = dict(page, pageInfo=bad)
        assert connector.tabs("workspace", include_archived=True) is None
    wire.request.return_value = dict(entries=[{"agent": dict(tab, id=str(i))} for i in range(TABS_READ_LIMIT)],
                                     pageInfo={"nextCursor": "more", "hasMore": True})
    assert connector.tabs("workspace", include_archived=True) is None
