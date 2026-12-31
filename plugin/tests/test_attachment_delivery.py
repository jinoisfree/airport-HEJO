"""첨부 HTTP 요청부터 실제 어댑터가 대역 게이트웨이에 보낸 RPC까지 확인한다."""

import pytest

from fake_gateway import Approve, Complete
from fake_hermes import FakeHermes
from harness import async_test, make_env, new_topic, wait_for
from hejo_app.adapter import GatewayRunner
from hejo_app.attachments import attachment_path
from hejo_app.document_guide import GUIDE_TEXT as COMMON
from stage6_util import delivery_state, ok_message, upload


@pytest.fixture
def team(gateway_pool):
    fake = FakeHermes.with_team()
    runner = GatewayRunner(gateway_pool)
    fake.open_session = runner.open_session
    fake.run_turn = runner.run_turn
    fake.steer = runner.steer
    fake.respond_approval = runner.respond_approval
    return fake


async def hold_turn(env, tid, gateway):
    gateway.script("mira", Approve("test"), Complete())
    first = await ok_message(env, tid, to=["mira"], text="첫 요청")
    store = env.runtime.store
    await wait_for(lambda: store.scalar("SELECT COUNT(*) FROM pending WHERE state = 'pending'") == 1)
    return first["deliveries"][0]["id"], store.scalar("SELECT id FROM pending WHERE state = 'pending'")


@pytest.mark.parametrize("mode", ["queue", "steer"])
@async_test
async def test_uploads_before_delivery_to_same_session(hermes_home, team, fake_gateway, mode):
    async with make_env(hermes_home, fake=team) as env:
        _, tid = await new_topic(env)
        image = await upload(env, tid)
        note = await upload(env, tid, "note.txt", "text/plain", b"memo")
        _, pending = await hold_turn(env, tid, fake_gateway)
        sid = fake_gateway.calls_of("prompt.submit")[0]["session_id"]
        start = len(fake_gateway.calls)
        sent = await ok_message(env, tid, to=["mira"], text="비교해줘", mode=mode, attachments=[image["id"], note["id"]])
        delivery_id = sent["deliveries"][0]["id"]
        if mode == "steer":
            await wait_for(lambda: fake_gateway.calls_of("session.redirect"))
        else:
            assert delivery_state(env, delivery_id) == "queued"
        await env.ok(await env.post(f"/pending/{pending}/respond", {"choice": "deny"}))
        await env.idle()
        assert delivery_state(env, delivery_id) == "done"
        target = "session.redirect" if mode == "steer" else "prompt.submit"
        calls = [(profile, method, params) for profile, method, params in fake_gateway.calls[start:]
                 if method in ("image.attach_bytes", "file.attach", "session.redirect", "prompt.submit")]
        assert [method for _, method, _ in calls] == ["image.attach_bytes", "file.attach", target]
        assert all(profile == "mira" and params["session_id"] == sid for profile, _, params in calls)
        assert calls[0][2] == {"session_id": sid, "filename": "a.png", "content_base64": "iVBORw0KGgo="}
        assert calls[1][2] == {"session_id": sid, "name": "note.txt", "data_url": "data:text/plain;base64,bWVtbw=="}
        params = calls[2][2]
        if mode == "steer":
            assert params["text"] == "@file:/fake/mira/attachments/note.txt\n@file:/fake/mira/cache/images/upload_1.png\n비교해줘"
        else:
            assert params["submission_id"] == delivery_id
            assert params["text"] == f"@file:/fake/mira/attachments/note.txt\n{COMMON}\n\n비교해줘"
            assert params["attachments"] == [{"path": "/fake/mira/cache/images/upload_1.png", "mime": "image/png"}]
        assert fake_gateway.violations == []


@pytest.mark.parametrize("reject_second", [False, True])
@async_test
async def test_two_images_submit_together_or_not_at_all(hermes_home, team, fake_gateway, reject_second):
    async with make_env(hermes_home, fake=team) as env:
        _, tid = await new_topic(env)
        await ok_message(env, tid, to=["mira"], text="첫 요청")
        await env.idle()
        initial, = fake_gateway.calls_of("prompt.submit")
        sid = initial["session_id"]
        start = len(fake_gateway.calls)

        first = await upload(env, tid)
        second = await upload(env, tid, "b.jpg", "image/jpeg", b"\xff\xd8\xff\xd9")
        fake_gateway.image_results_by_filename["b.jpg"] = {
            "attached": not reject_second, "path": "/fake/mira/cache/images/second.jpg", "mime": "image/jpeg",
        }
        sent = await ok_message(env, tid, to=["mira"], text="두 사진의 차이는?", attachments=[first["id"], second["id"]])
        delivery_id = sent["deliveries"][0]["id"]
        await env.idle()

        calls = [(profile, method, params) for profile, method, params in fake_gateway.calls[start:]
                 if method in ("image.attach_bytes", "file.attach", "session.redirect", "prompt.submit")]
        expected = [
            ("mira", "image.attach_bytes", {"session_id": sid, "filename": "a.png", "content_base64": "iVBORw0KGgo="}),
            ("mira", "image.attach_bytes", {"session_id": sid, "filename": "b.jpg", "content_base64": "/9j/2Q=="}),
        ]
        if reject_second:
            assert delivery_state(env, delivery_id) == "failed"
            assert env.runtime.store.scalar("SELECT error_code FROM deliveries WHERE id = ?", (delivery_id,)) == "hermes_error"
        else:
            assert delivery_state(env, delivery_id) == "done"
            expected.append(("mira", "prompt.submit", {
                "session_id": sid, "submission_id": delivery_id, "text": f"{COMMON}\n\n두 사진의 차이는?",
                "attachments": [
                    {"path": "/fake/mira/cache/images/upload_1.png", "mime": "image/png"},
                    {"path": "/fake/mira/cache/images/second.jpg", "mime": "image/jpeg"},
                ],
            }))
        assert calls == expected
        assert fake_gateway.violations == []


@pytest.mark.parametrize("method,result", [
    ("file.attach", {"ref_text": ""}),
    ("file.attach", {"ref_text": 42}),
    ("file.attach", {"ref_text": "@file:note.txt", "attached": False}),
    ("image.attach_bytes", {"attached": True}),
    ("image.attach_bytes", {"path": "  "}),
    ("image.attach_bytes", None),
    (None, None),  # 파일만 사라지고 보관 행은 남은 경우
], ids=["empty_ref", "wrong_type", "rejected", "missing_path", "blank_path", "null_result", "missing_file"])
@async_test
async def test_invalid_upload_never_submits_text(hermes_home, team, fake_gateway, method, result):
    async with make_env(hermes_home, fake=team) as env:
        _, tid = await new_topic(env)
        if method == "file.attach":
            item = await upload(env, tid, "note.txt", "text/plain", b"memo")
        else:
            item = await upload(env, tid)
        if method is None:
            attachment_path(env.runtime.store, item["id"]).unlink()
        else:
            fake_gateway.upload_results[method] = result
        sent = await ok_message(env, tid, to=["mira"], text="읽어줘", attachments=[item["id"]])
        await env.idle()
        if method:
            assert len(fake_gateway.calls_of(method)) == 1
        assert fake_gateway.calls_of("prompt.submit") == []
        delivery = env.runtime.store.one("SELECT state, error_code FROM deliveries WHERE id = ?", (sent["deliveries"][0]["id"],))
        assert (delivery["state"], delivery["error_code"]) == ("failed", "hermes_error")


@async_test
async def test_partial_upload_does_not_steer_and_is_sent_after_the_primary_turn(hermes_home, team, fake_gateway):
    async with make_env(hermes_home, fake=team) as env:
        _, tid = await new_topic(env)
        first, pending = await hold_turn(env, tid, fake_gateway)
        image = await upload(env, tid)
        note = await upload(env, tid, "note.txt", "text/plain", b"memo")
        fake_gateway.upload_results["file.attach"] = {"ref_text": " "}
        sent = await ok_message(env, tid, to=["mira"], text="비교해줘", mode="steer", attachments=[image["id"], note["id"]])
        steered = sent["deliveries"][0]["id"]
        await wait_for(lambda: delivery_state(env, steered) == "queued")
        assert len(fake_gateway.calls_of("image.attach_bytes")) == len(fake_gateway.calls_of("file.attach")) == 1
        assert fake_gateway.calls_of("session.redirect") == []
        del fake_gateway.upload_results["file.attach"]
        await env.ok(await env.post(f"/pending/{pending}/respond", {"choice": "deny"}))
        await env.idle()
        assert delivery_state(env, first) == delivery_state(env, steered) == "done"
        assert len(fake_gateway.calls_of("image.attach_bytes")) == len(fake_gateway.calls_of("file.attach")) == 2  # 보낼 때 다시 올린다
        assert fake_gateway.calls_of("session.redirect") == []
        assert [c["submission_id"] for c in fake_gateway.calls_of("prompt.submit")] == [first, steered]
