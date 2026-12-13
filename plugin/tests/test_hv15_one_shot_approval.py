"""REQ-HV15-09(사용자 결정 D1): Hermes가 한 번만 허락하게 한 요청(선택지에 `session` 없음)은 주제 허용으로 넘기지 않는다.

- AC-01: 대기 항목 `choices`는 `session`이 있으면 세 개, 없으면 `["allow_once","deny"]`.
- AC-02: 그런 항목에 `allow_always_topic` → 400 `invalid_request`(`details.field: choice`), Hermes 호출·`topic_grants`·상태 변화 없음.
- AC-03: 기록된 주제 허용이 있어도 `session` 없는 새 요청에는 자동 응답하지 않고 묻는다. `session`이 있는 요청의 자동 응답은 그대로다.
"""

from __future__ import annotations

import pytest

from fake_hermes import Approval, Complete, Delta, FakeHermes, example
from harness import async_test, make_env, new_topic, wait_for
from hejo_app.gateway_frames import FrameTranslator
from hejo_app.views import approval_choices
from stage6_util import ok_message

ONE_SHOT = ("once", "deny")


async def _pending(env, tid):
    data = await env.ok(await env.get("/pending", topic_id=tid))
    return data["items"]


def test_only_legacy_pending_rows_without_the_offers_key_keep_the_old_default():
    assert approval_choices({}) == ["allow_once", "allow_always_topic", "deny"]
    assert approval_choices({"offers": None}) == ["allow_once", "deny"]


@pytest.mark.parametrize("choices", [[], None, {"session": True}], ids=["empty", "null", "object"])
def test_malformed_choices_never_offer_topic_grant(choices):
    frame = example("hermes/ws-push-approval-request.json")["response"]
    params = frame["params"]
    payload = {**params["payload"], "choices": choices}
    (event,) = FrameTranslator().translate({**frame, "params": {**params, "payload": payload}})
    assert event["offers"] == []
    assert approval_choices(event) == ["allow_once", "deny"]


@pytest.mark.parametrize("offers", [ONE_SHOT, ()], ids=["once", "empty"])
@async_test
async def test_one_shot_request_offers_two_choices_and_refuses_topic_grant(hermes_home, offers):
    fake = FakeHermes.with_team()
    fake.add_profile("atlas", "Atlas", "developer")
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env, members=("atlas",), lead="atlas")
        fake.script("atlas", Approval(request_id="r_once", pattern_key="terminal:rm", offers=offers), Delta("끝"), Complete())
        await ok_message(env, tid, text="지워", to=["atlas"])
        await wait_for(lambda: env.runtime.store.scalar("SELECT COUNT(*) FROM pending WHERE state = 'pending'") == 1)
        (item,) = await _pending(env, tid)
        assert item["choices"] == ["allow_once", "deny"]  # AC-01
        resp = await env.post(f"/pending/{item['id']}/respond", {"choice": "allow_always_topic"})
        assert resp.status_code == 400
        assert resp.json()["error"]["code"] == "invalid_request" and resp.json()["error"]["details"] == {"field": "choice"}  # AC-02
        assert fake.calls_of("respond_approval") == []
        assert env.runtime.store.scalar("SELECT COUNT(*) FROM topic_grants") == 0
        assert env.runtime.store.scalar("SELECT state FROM pending WHERE id = ?", (item["id"],)) == "pending"
        await env.ok(await env.post(f"/pending/{item['id']}/respond", {"choice": "allow_once"}))
        assert [c["choice"] for c in fake.calls_of("respond_approval")] == ["once"]
        await env.idle()


@pytest.mark.parametrize("offers", [ONE_SHOT, ()], ids=["once", "empty"])
@async_test
async def test_existing_topic_grant_does_not_auto_answer_a_one_shot_request(hermes_home, offers):
    fake = FakeHermes.with_team()
    fake.add_profile("atlas", "Atlas", "developer")
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env, members=("atlas",), lead="atlas")
        # 1) 선택지에 session이 있는 요청에 주제 허용을 준다(기존 동작)
        fake.script("atlas", Approval(request_id="r1", pattern_key="terminal:rm"), Delta("끝"), Complete())
        await ok_message(env, tid, text="지워", to=["atlas"])
        await wait_for(lambda: env.runtime.store.scalar("SELECT COUNT(*) FROM pending WHERE state = 'pending'") == 1)
        (item,) = await _pending(env, tid)
        assert item["choices"] == ["allow_once", "allow_always_topic", "deny"]  # AC-01(세 개 유지)
        await env.ok(await env.post(f"/pending/{item['id']}/respond", {"choice": "allow_always_topic"}))
        await env.idle()
        assert env.runtime.store.scalar("SELECT COUNT(*) FROM topic_grants") == 1
        # 2) 같은 키, session 있는 요청 → 지금처럼 자동 응답
        fake.script("atlas", Approval(request_id="r2", pattern_key="terminal:rm"), Delta("끝"), Complete())
        await ok_message(env, tid, text="또", to=["atlas"])
        await env.idle()
        assert env.runtime.store.scalar("SELECT resolved_by FROM pending WHERE hermes_request_id = 'r2'") == "auto"
        # 3) 같은 키, 한 번만 허락하게 한 요청 → 자동 응답하지 않고 묻는다(AC-03)
        fake.script("atlas", Approval(request_id="r3", pattern_key="terminal:rm", offers=offers), Delta("끝"), Complete())
        await ok_message(env, tid, text="한 번 더", to=["atlas"])
        await wait_for(lambda: env.runtime.store.scalar("SELECT state FROM pending WHERE hermes_request_id = 'r3'") == "pending")
        assert env.runtime.store.scalar("SELECT resolved_by FROM pending WHERE hermes_request_id = 'r3'") is None
        assert [c["request_id"] for c in fake.calls_of("respond_approval")].count("r3") == 0
        (item,) = await _pending(env, tid)
        assert item["choices"] == ["allow_once", "deny"]
        await env.ok(await env.post(f"/pending/{item['id']}/respond", {"choice": "deny"}))
        await env.idle()
