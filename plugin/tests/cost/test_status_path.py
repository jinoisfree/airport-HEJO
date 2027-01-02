"""M18: create and resolve real approval and delegation records through the public routes."""

from __future__ import annotations

import pytest

from fake_hermes import Approval, Complete, FakeHermes, Gate, Wait
from harness import async_test, make_env, new_topic, send, wait_for
from head.test_acceptance_delegation import delegate, delegations, reports, stage
from hejo_app.runner import SessionRef, TurnRequest


async def records(env, topic):
    return (await env.ok(await env.get("/head/memory", topic_id=topic, kind="record")))["items"]


async def only_record(env, topic):
    found = await records(env, topic)
    assert len(found) == 1, "공개 조회에 상태 항목이 한 건 있어야 합니다"
    return found[0]


async def open_approval(env, topic, profile, request_id):
    gate = Gate()
    env.fake.script(profile, Approval(request_id=request_id, command="합성 미리 보기", description="합성 확인"),
                    Wait(gate), Complete(text="합성 작업 결과"))
    await send(env, topic, "도구 실행 여부를 확인해 주세요.", [profile])
    await wait_for(lambda: env.runtime.store.scalar("SELECT COUNT(*) FROM pending WHERE state = 'pending'") > 0)
    (pending,) = (await env.ok(await env.get("/pending")))["items"]
    return pending["id"], gate


def messages_in(env, topic):
    return env.runtime.store.scalar("SELECT COUNT(*) FROM messages WHERE topic_id = ?", (topic,))


def approval_delivery(env, approval):
    return env.runtime.store.scalar("SELECT delivery_id FROM pending WHERE id = ?", (approval,))


def assert_model_deliveries(env, *expected):
    actual = [turn["delivery_id"] for turn in env.fake.calls_of("run_turn")]
    assert actual == list(expected), "예상한 대화와 위임 외 모델 호출이 있습니다"


async def rebuild(env, topic, request_id):
    await env.ok(await env.post("/head/memory/rebuild", {"scope": "topic", "topic_id": topic, "request_id": request_id}), 202)
    await env.runtime.head.worker.drain()


async def release_approval(env, approval, gate):
    await env.post(f"/pending/{approval}/respond", {"choice": "deny"})
    gate.open()
    await env.idle()


@pytest.mark.parametrize(("choice", "state_label", "wire"), [("allow_once", "한 번", "once"), ("deny", "거절", "deny")])
@async_test
async def test_m18_pending_resolution_repeated_signal_and_reopen(tmp_path, choice, state_label, wire):
    fake = FakeHermes.with_team()
    async with make_env(tmp_path, fake=fake) as env:
        _, topic = await stage(env)
        approval, gate = await open_approval(env, topic, "atlas", "status-one")
        delivery = approval_delivery(env, approval)
        try:
            before = await only_record(env, topic)
            assert "대기" in before["body"] and "합성 미리 보기" not in before["body"]
            assert_model_deliveries(env, delivery)
            count = messages_in(env, topic)
            url = f"/pending/{approval}/respond"
            await env.ok(await env.post(url, {"choice": choice}))
            after = await only_record(env, topic)
            assert after["id"] == before["id"] and state_label in after["body"]
            assert messages_in(env, topic) == count
            other = await env.post(url, {"choice": choice})
            assert other.status_code == 409
            assert await records(env, topic) == [after]
            assert [call["choice"] for call in fake.calls_of("respond_approval")] == [wire]
            assert_model_deliveries(env, delivery)
        finally:
            await release_approval(env, approval, gate)
    async with make_env(tmp_path, fake=fake) as reopened:
        reopened.runtime.head_catch_up()
        assert await records(reopened, topic) == [after]
        assert_model_deliveries(reopened, delivery)


@async_test
async def test_m18_public_patch_preserves_user_body_and_deleted_current_stays_deleted(tmp_path):
    fake = FakeHermes.with_team()
    user_body = "허락됨\n사용자 확인 문장  두 칸"
    async with make_env(tmp_path, fake=fake) as env:
        _, topic = await stage(env)
        approval, gate = await open_approval(env, topic, "atlas", "status-keep")
        delivery = approval_delivery(env, approval)
        try:
            first = await only_record(env, topic)
            item_url = f"/head/memory/{first['id']}"
            edited = await env.ok(await env.request("PATCH", item_url, body={"body": user_body}))
            assert edited["body"] == user_body
            pending = (await env.ok(await env.get("/pending")))["items"]
            assert [item["id"] for item in pending] == [approval]
            assert fake.calls_of("respond_approval") == []
            count = messages_in(env, topic)
            await env.ok(await env.post(f"/pending/{approval}/respond", {"choice": "deny"}))
            assert messages_in(env, topic) == count
            assert_model_deliveries(env, delivery)
            rows = {row["id"]: row for row in await records(env, topic)}
            assert rows.pop(first["id"])["body"] == user_body
            (second,) = rows.values()
            assert "거절" in second["body"]
            assert [call["choice"] for call in fake.calls_of("respond_approval")] == ["deny"]
        finally:
            await release_approval(env, approval, gate)
    async with make_env(tmp_path, fake=fake) as reopened:
        reopened.runtime.head_catch_up()
        assert (await reopened.ok(await reopened.get(item_url)))["body"] == user_body
        assert {r["id"] for r in await records(reopened, topic)} == {first["id"], second["id"]}
        assert_model_deliveries(reopened, delivery)
        await rebuild(reopened, topic, "status-rebuild-one")
        assert (await reopened.ok(await reopened.get(item_url)))["body"] == user_body
        assert {r["id"] for r in await records(reopened, topic)} == {first["id"], second["id"]}
        await reopened.ok(await reopened.delete(f"/head/memory/{second['id']}"))
        await rebuild(reopened, topic, "status-rebuild-two")
        assert [r["id"] for r in await records(reopened, topic)] == [first["id"]]


@pytest.mark.parametrize("outcome", ["보고 끝", "중단"])
@async_test
async def test_m18_actual_delegation_updates_original_topic_without_user_messages(tmp_path, outcome):
    async with make_env(tmp_path) as env:
        project, topic = await stage(env)
        finish = Gate()
        report_gate = Gate()
        env.fake.script("atlas", Wait(finish), Complete(text="위임 작업 답변"))
        _, linked = await delegate(env, topic, project, text="자료를 확인해 주세요.")
        env.fake.script("default", Wait(report_gate), Complete(text="위임 보고 답변"))
        try:
            assert linked["topic_id"] != topic
            await wait_for(lambda: any(call["profile"] == "atlas" for call in env.fake.calls_of("run_turn")))
            (delegation,) = delegations(env)
            origin_id, target_id = delegation["origin_delivery_id"], delegation["target_delivery_id"]
            assert_model_deliveries(env, origin_id, target_id)
            sent = await only_record(env, topic)
            assert "보냄" in sent["body"] and "atlas" in sent["body"]
            count = env.runtime.store.scalar("SELECT COUNT(*) FROM messages WHERE topic_id = ? AND author_kind = 'user'", (topic,))
            finish.open()
            await wait_for(lambda: len(reports(env, "running")) == 1 and
                           sum(call["profile"] == "default" for call in env.fake.calls_of("run_turn")) == 2)
            (report,) = reports(env, "running")
            if outcome == "중단":
                await env.ok(await env.post(f"/topics/{topic}/interrupt", {"profiles": ["default"]}))
            report_gate.open()
            await env.idle()
            (origin,) = delegations(env)
            assert bool(origin["stopped_by_user"]) is (outcome == "중단")
            current = await only_record(env, topic)
            assert current["id"] == sent["id"] and outcome in current["body"]
            assert env.runtime.store.scalar("SELECT COUNT(*) FROM messages WHERE topic_id = ? AND author_kind = 'user'", (topic,)) == count
            assert_model_deliveries(env, origin_id, target_id, report["id"])
        finally:
            finish.open()
            report_gate.open()
            await env.idle()


@async_test
async def test_m18_secret_and_unmanaged_approvals_do_not_produce_records(tmp_path):
    async with make_env(tmp_path) as env:
        project, _ = await stage(env)
        env.fake.script("atlas", Approval(request_id="secret-status", command="합성 미리 보기"), Complete(text="끝"))
        secret = await env.ok(await env.post(f"/projects/{project}/topics/start", {"text": "합성 비밀 대화", "secret": True,
                                                                                  "to": ["atlas"]}), 201)
        await wait_for(lambda: env.runtime.store.scalar("SELECT COUNT(*) FROM pending WHERE state = 'pending'") == 1)
        (item,) = (await env.ok(await env.get("/pending")))["items"]
        secret_delivery = approval_delivery(env, item["id"])
        assert await records(env, secret["topic"]["id"]) == []
        await env.ok(await env.post(f"/pending/{item['id']}/respond", {"choice": "deny"}))
        await env.idle()
        assert_model_deliveries(env, secret_delivery)
        await env.ok(await env.put("/head/scope/atlas", {"managed": False}))
        _, outside = await new_topic(env, members=("atlas",), lead="atlas")
        pending, gate = await open_approval(env, outside, "atlas", "unmanaged-status")
        outside_delivery = approval_delivery(env, pending)
        try:
            assert await records(env, outside) == []
            await env.ok(await env.post(f"/pending/{pending}/respond", {"choice": "deny"}))
            assert await records(env, outside) == []
        finally:
            await release_approval(env, pending, gate)
        assert_model_deliveries(env, secret_delivery, outside_delivery)


@async_test
async def test_m18_model_observer_catches_unexpected_call_with_any_prompt(tmp_path):
    async with make_env(tmp_path) as env:
        _, topic = await stage(env)
        approval, gate = await open_approval(env, topic, "atlas", "model-observer")
        delivery = approval_delivery(env, approval)
        await release_approval(env, approval, gate)
        assert_model_deliveries(env, delivery)
        fake = env.fake
        session = fake.open_session("default", idempotency_key="m18-observer-control").hermes_session_id
        fake.script("default", Complete(text="합성 정리 대조"))
        request = TurnRequest(SessionRef("default", session), "m18-unexpected-model", "승인 상태를 정리하세요.")
        async for _ in fake.run_turn(request):
            pass
        with pytest.raises(AssertionError, match="예상한 대화와 위임 외 모델 호출"):
            assert_model_deliveries(env, delivery)
