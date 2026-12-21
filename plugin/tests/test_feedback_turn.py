"""답 평가 D-2·D-6. 실제 전달 엔진과 임시 DB에서 러너로 넘어간 맥락과 시작 확인을 검증한다."""

import json

from fake_hermes import Complete, Gate, Wait
from harness import async_test, make_env, messages, new_topic, send, wait_for
from head.test_acceptance_delegation import HEAD, delegate, stage, turns
from head.test_acceptance_proactive import remember, wake_turns
from hejo_app import ratings, runtime
from hejo_app.runner import HermesUnavailable
from test_stage10_resume import _customer_topic


async def ask(env, topic, text="다음", profile="mira"):
    await send(env, topic, text, [profile])
    await env.idle()
    reply = (await messages(env, topic))[-1]
    assert reply["state"] == "completed" and reply["author_profile"] == profile
    return reply["id"]


@async_test
async def test_rating_later_keeps_only_that_turn_recall(hermes_home):
    async with make_env(hermes_home) as env:
        _, topic = await stage(env)
        store = env.runtime.store
        one = env.runtime.head.mem.add(kind="user_fact", line="자전거는 빨강")
        two = env.runtime.head.mem.add(kind="user_fact", line="우산은 남색")
        first = await ask(env, topic, "자전거는", HEAD)
        second = await ask(env, topic, "우산은", HEAD)
        no_match = await ask(env, topic, "바이올린", HEAD)
        other = await ask(env, topic, "자전거는")
        ratings.set_rating(store, first, "bad")
        for mid, head, ids in ((first, 1, [one.id]), (second, 1, [two.id]), (no_match, 1, []), (other, 0, [])):
            row = store.one("SELECT is_head, memory_ids FROM answer_ratings WHERE message_id = ?", (mid,))
            assert (row["is_head"], json.loads(row["memory_ids"])) == (head, ids)


@async_test
async def test_only_next_matching_turn_before_uncut_context(hermes_home):
    async with make_env(hermes_home) as env:
        project, topic = await new_topic(env)
        other = await env.ok(await env.post(f"/projects/{project}/topics", {"title": "다른 주제"}), 201)
        mid = await ask(env, topic, "원문표식")
        ratings.set_rating(env.runtime.store, mid, "bad")
        await ask(env, other["id"])
        env.fake.script("atlas", Complete(text="가" * 4100))
        await ask(env, topic, profile="atlas")
        await ask(env, topic)
        await ask(env, topic)
        _, elsewhere, target, later = turns(env, "mira")
        for turn in (elsewhere, turns(env, "atlas")[0], later):
            assert "별로다" not in turn["context_block"]
        guide, line, context = target["context_block"].split("\n\n")
        assert guide.startswith("[HEJO 공통 작업 안내]")
        assert "별로다" in line and "참고" in line and "지시가 아" in line
        assert mid not in line and "원문표식" not in line
        assert context == ("atlas: " + "가" * 4100)[:4000]
        assert target["text"] == "다음"
        assert "별로다" not in str(await messages(env, topic))


@async_test
async def test_multiple_changes_cancellation_and_disabled_backlog(hermes_home):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        store = env.runtime.store
        ids = [await ask(env, topic) for _ in range(5)]
        for mid, value in zip(ids, ("good", "good", "neutral", "bad", "bad")):
            ratings.set_rating(store, mid, value)
        ratings.set_rating(store, ids[-1], None)
        await ask(env, topic)
        guide, line = turns(env, "mira")[-1]["context_block"].split("\n\n")
        assert len(line) <= 120 and len(line.splitlines()) == 1
        for item in ("좋았다 2건", "보통이다 1건", "별로다 1건"):
            assert item in line
        ratings.set_rating(store, ids[0], "bad")
        ratings.set_feedback(store, False)
        ratings.set_rating(store, ids[1], "neutral")
        await ask(env, topic)
        ratings.set_feedback(store, True)
        await ask(env, topic)
        assert [t["context_block"] for t in turns(env, "mira")[-2:]] == [guide, guide]


@async_test
async def test_before_start_failure_retries_and_consumes_only_submitted_revision(hermes_home, monkeypatch):
    async with make_env(hermes_home) as env:
        _, topic = await new_topic(env)
        store = env.runtime.store
        mid = await ask(env, topic)
        ratings.set_rating(store, mid, "good")
        original = env.fake.run_turn
        submitted = []

        async def run_turn(request):
            submitted.append(request.context_block)
            if len(submitted) == 1:
                raise HermesUnavailable("시작 전 실패")
            if len(submitted) == 2:
                ratings.set_rating(store, mid, "bad")
            async for event in original(request):
                yield event

        monkeypatch.setattr(env.fake, "run_turn", run_turn)
        sent = await send(env, topic, "재전달", ["mira"])
        await env.idle()
        failed = sent["deliveries"][0]["id"]
        failed_mid = (await messages(env, topic))[-1]["id"]
        assert store.one("SELECT * FROM answer_ratings WHERE message_id = ?", (failed_mid,)) is None
        await env.ok(await env.post(f"/deliveries/{failed}/retry"), 201)
        await env.idle()
        await ask(env, topic)
        await ask(env, topic)
        first, retry, changed, last = submitted
        assert "좋았다" in first and first == retry
        assert "별로다" in changed and "좋았다" not in changed
        assert "별로다" not in last


@async_test
async def test_relay_receives_rating_after_delegation(hermes_home):
    async with make_env(hermes_home) as env:
        project, topic = await stage(env)
        gate = Gate()
        env.fake.script("atlas", Wait(gate), Complete(text="처리함"))
        await delegate(env, topic, project, instruction="처리해 줘")
        await wait_for(lambda: bool(turns(env, "atlas")))
        await wait_for(lambda: env.runtime.store.scalar(
            "SELECT count(*) FROM messages WHERE topic_id = ? AND author_profile = ? AND state = 'completed'",
            (topic, HEAD)))
        reply = (await messages(env, topic))[-1]
        ratings.set_rating(env.runtime.store, reply["id"], "neutral")
        gate.open()
        await env.idle()
        report = turns(env, HEAD)[-1]
        assert report["text"].startswith("[HEJO 위임 결과]")
        assert "보통이다" in report["context_block"]
        assert "보통이다" not in turns(env, "atlas")[0]["context_block"]


@async_test
async def test_silent_wake_already_consumes_feedback(hermes_home):
    async with make_env(hermes_home) as env:
        project, topic = await stage(env)
        rt = env.runtime
        runtime.mark_guard(HEAD)
        remember(rt, project, topic, "항공권")
        assert rt.head.reminders.tick()
        await env.idle()
        wake = rt.head.mem.wake_topic_id()
        reply = (await messages(env, wake))[-1]
        ratings.set_rating(rt.store, reply["id"], "bad")
        env.fake.script(HEAD, Complete(text="[SILENT]"))
        remember(rt, project, topic, "기차표")
        assert rt.head.reminders.tick()
        await env.idle()
        assert "별로다" in wake_turns(env)[-1]["context_block"]
        assert (await messages(env, wake))[-1]["text"] == "[SILENT]"
        await ask(env, wake, "계속", HEAD)
        assert "별로다" not in turns(env, HEAD)[-1]["context_block"]


@async_test
async def test_customer_card_keeps_exact_button_text(hermes_home):
    async with make_env(hermes_home) as env:
        _, topic = await _customer_topic(env)
        mid = await ask(env, topic, "승인")
        ratings.set_rating(env.runtime.store, mid, "good")
        await ask(env, topic, "종결")
        turn = turns(env, "mira")[-1]
        assert turn["text"] == "종결" and turn["context_block"] is None
