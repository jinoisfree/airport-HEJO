"""고객 채널 주제와 첫 전달 서식 안내(계약 9.4절 1항).

고객 채널 주제(`Topic.origin.kind == "customer"`)에는 설정과 무관하게 안내를 붙이지 않고 `format_guide_sent_at`도 바꾸지 않는다.
고객 채널 도구가 카드 뒤 첫 사장 메시지를 버튼 글자와 정확히 비교하기 때문이다. 일반 주제의 동작은 그대로다.
"""

from __future__ import annotations

from fake_hermes import Complete, Delta, FakeHermes
from harness import async_test, make_env, new_topic, send
from hejo_app import constants, format_guide
from hejo_app.adapter import GatewayAdapter
from hejo_app.runner import SessionRef, TurnRequest
from test_stage10_resume import _customer_topic, gateway  # noqa: F401 - pytest 픽스처
from test_stage10_sync import sid


def sent_at(env, tid, profile):
    return env.runtime.store.scalar("SELECT format_guide_sent_at FROM topic_sessions WHERE topic_id = ? AND profile = ?", (tid, profile))


def turns(env, profile="mira"):
    return [c for c in env.fake.calls_of("run_turn") if c["profile"] == profile]


@async_test
async def test_customer_topic_with_the_setting_on_gets_no_guide_and_keeps_the_mark_null(tmp_path):
    async with make_env(tmp_path / "h") as env:
        assert (await env.ok(await env.get("/settings")))["format_guide"] is True
        _, tid = await _customer_topic(env)
        env.fake.script("mira", Delta("승인해서 보냈어요."), Complete())
        await env.ok(await env.post(f"/topics/{tid}/messages", {"text": "승인"}), 201)
        await env.idle()
        (first,) = turns(env)
        assert first["text"] == "승인" and first["text"].encode() == "승인".encode()  # 버튼 글자 그대로
        assert first["context_block"] is None  # 서식 안내도, 맥락 블록도 없다(같은 직원의 카드뿐)
        assert sent_at(env, tid, "mira") is None
        for text in ("거절", "종결"):
            await env.ok(await env.post(f"/topics/{tid}/messages", {"text": text}), 201)
            await env.idle()
        assert [(t["text"], t["context_block"]) for t in turns(env)] == [("승인", None), ("거절", None), ("종결", None)]
        assert sent_at(env, tid, "mira") is None


@async_test
async def test_other_member_joining_a_customer_topic_gets_no_guide_either(tmp_path):
    async with make_env(tmp_path / "h") as env:
        _, tid = await _customer_topic(env)
        await env.ok(await env.post(f"/topics/{tid}/messages", {"text": "@atlas 확인해줘", "to": ["atlas"]}), 201)
        await env.idle()
        (atlas,) = turns(env, "atlas")
        assert constants.FORMAT_GUIDE_MARKER not in (atlas["context_block"] or "")
        assert sent_at(env, tid, "atlas") is None


@async_test
async def test_adapter_submits_the_button_word_byte_for_byte_when_no_block_is_given(gateway):  # noqa: F811
    adapter = GatewayAdapter()
    ref = SessionRef(profile="mira", hermes_session_id=sid(1))
    events = [e async for e in adapter.run_turn(TurnRequest(ref, "dlv_1", "승인", context_block=None))]
    assert events[-1]["type"] == "completed"
    (submit,) = [r for r in gateway.requests if r["method"] == "prompt.submit"]
    assert submit["params"]["text"] == "승인"


@async_test
async def test_ordinary_topic_with_the_setting_on_still_gets_the_guide_once(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        _, tid = await new_topic(env, ("mira",))
        await send(env, tid, "하나", ["mira"])
        await env.idle()
        await send(env, tid, "둘", ["mira"])
        await env.idle()
        assert [t["context_block"] for t in turns(env)] == [format_guide.GUIDE_TEXT, None]
        assert sent_at(env, tid, "mira") is not None


@async_test
async def test_customer_topic_after_compression_still_gets_no_guide_and_the_mark_is_untouched(tmp_path):
    async with make_env(tmp_path / "h") as env:
        _, tid = await _customer_topic(env)
        await env.ok(await env.post(f"/topics/{tid}/messages", {"text": "승인"}), 201)
        await env.idle()
        env.fake.compress_result = {"used": 100, "limit": 200000}
        assert (await env.ok(await env.post(f"/topics/{tid}/agents/mira/compress", {})))["compressed"] is True
        assert sent_at(env, tid, "mira") is None
        await env.ok(await env.post(f"/topics/{tid}/messages", {"text": "종결"}), 201)
        await env.idle()
        assert [(t["text"], t["context_block"]) for t in turns(env)] == [("승인", None), ("종결", None)]
        assert sent_at(env, tid, "mira") is None


@async_test
async def test_clear_mark_leaves_an_existing_customer_topic_mark_as_it_is(tmp_path):
    async with make_env(tmp_path / "h") as env:
        _, tid = await _customer_topic(env)
        store = env.runtime.store
        # 이전 동작으로 이미 표시가 적힌 세션: 압축해도 지우지 않고, 다음 전달에도 안내를 붙이지 않는다
        store.run("UPDATE topic_sessions SET format_guide_sent_at = '2025-12-31T00:00:00Z' WHERE topic_id = ?", (tid,))
        session_id = store.scalar("SELECT id FROM topic_sessions WHERE topic_id = ? AND profile = 'mira'", (tid,))
        format_guide.clear_mark(store, session_id)
        assert sent_at(env, tid, "mira") == "2025-12-31T00:00:00Z"
        await env.ok(await env.post(f"/topics/{tid}/messages", {"text": "승인"}), 201)
        await env.idle()
        assert turns(env)[-1]["context_block"] is None
        assert sent_at(env, tid, "mira") == "2025-12-31T00:00:00Z"


@async_test
async def test_customer_topic_with_the_mark_cleared_directly_still_gets_no_guide(tmp_path):
    async with make_env(tmp_path / "h") as env:
        _, tid = await _customer_topic(env)
        env.runtime.store.run("UPDATE topic_sessions SET format_guide_sent_at = NULL WHERE topic_id = ?", (tid,))
        await env.ok(await env.post(f"/topics/{tid}/messages", {"text": "거절"}), 201)
        await env.idle()
        assert [(t["text"], t["context_block"]) for t in turns(env)] == [("거절", None)]
        assert sent_at(env, tid, "mira") is None
