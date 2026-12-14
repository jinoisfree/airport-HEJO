"""금융 DB와 실제 미리보기 검증을 사용하고 모델 경계에서만 송수신을 대체한다."""

import asyncio

import pytest

from harness import async_test, make_env
from hejo_app import finance_ai, finance_chat
from test_finance_chat_integration import ASK
from test_finance_integration import command, select


class Model(finance_ai.FinanceAI):
    def __init__(self):
        super().__init__(None)
        self.sent = []
        self.model = "example"
        self.pause = None
        self.started = asyncio.Event()
        self.resume = asyncio.Event()
        self.ready = True
        self.fail = False

    async def wait(self, stage):
        if self.pause == stage:
            self.started.set()
            await asyncio.wait_for(self.resume.wait(), 5)

    async def capabilities(self, profile):
        await self.wait("before")
        return dict(type="chat_capabilities", profile=profile, model=self.model,
                    provider="demo", ready="true" if self.ready else "false",
                    reason="ready" if self.ready else "missing_key")

    async def analyze(self, caps, payload, *, before_send):
        await self.wait("connected")
        if not await before_send():
            raise RuntimeError
        self.sent.append(payload)
        await self.wait("after")
        if self.fail:
            raise RuntimeError("private error")
        return "소비 패턴 설명"


async def call(env, model, **body):
    return await finance_chat.command(env.runtime.store, env.fake, body, ai=model)


async def prepare(env, model):
    await command(env, "chat_assign", revision="0", profile="nova")
    await command(env, "budget", month=ASK["month"], amount="75300")
    preview, = await call(env, model, **dict(ASK, action="chat_preview"))
    assert not model.sent
    return dict(ASK, action="chat_analyze", consent="true", digest=preview["digest"])


async def messages(env):
    return select(await command(env, "chat_state"), "chat_message")


@async_test
async def test_concurrent_retry_and_restart(hermes_home, monkeypatch):
    model = Model()
    async with make_env(hermes_home) as env:
        body = await prepare(env, model)
        model.pause = "after"
        pending = asyncio.create_task(call(env, model, **body))
        await asyncio.wait_for(model.started.wait(), 5)
        try:
            duplicate, = await call(env, model, **body)
            assert duplicate["reason"] == "duplicate"
            assert not await messages(env)
        finally:
            model.resume.set()
        assert await pending == [dict(type="chat_result", engine="external", reason="ok")]
        await command(env, "chat_stop", revision="1", request_id=body["request_id"])
        _, answer = await messages(env)
        assert "75,300원" in answer["text"] and "소비 패턴 설명" in answer["text"]
        assert len(model.sent) == 1

    monkeypatch.setattr(finance_ai, "_PREVIEW_KEY", b"restarted")
    async with make_env(hermes_home) as env:
        restarted = Model()
        duplicate, = await call(env, restarted, **body)
        assert duplicate["reason"] == "duplicate"
        with pytest.raises(ValueError):
            await call(env, restarted, **dict(body, text="지출"))
        assert not restarted.sent and len(await messages(env)) == 2


@async_test
async def test_interrupted_call_never_replays(hermes_home):
    model = Model()
    async with make_env(hermes_home) as env:
        body = await prepare(env, model)
        model.pause = "after"
        pending = asyncio.create_task(call(env, model, **body))
        await asyncio.wait_for(model.started.wait(), 5)
        pending.cancel()
        with pytest.raises(asyncio.CancelledError):
            await pending
    async with make_env(hermes_home) as env:
        model.pause = None
        duplicate, = await call(env, model, **body)
        assert duplicate["reason"] == "duplicate"
        assert len(model.sent) == 1 and not await messages(env)


@pytest.mark.parametrize("stage", ["before", "connected", "after"])
@pytest.mark.parametrize("change", [
    dict(action="chat_stop", request_id=ASK["request_id"]),
    dict(action="chat_new"),
    dict(action="chat_consent", consent="false"),
    dict(action="chat_assign", profile="mira"),
    "model", "removed",
])
@async_test
async def test_change_blocks_send_or_late_save(hermes_home, stage, change):
    async with make_env(hermes_home) as env:
        model = Model()
        body = await prepare(env, model)
        model.pause = stage
        pending = asyncio.create_task(call(env, model, **body))
        await asyncio.wait_for(model.started.wait(), 5)
        try:
            if change == "model":
                model.model = "other"
            elif change == "removed":
                del env.fake.profiles["nova"]
            else:
                await command(env, revision="1", **change)
        finally:
            model.resume.set()
        with pytest.raises(ValueError):
            await pending
        assert len(model.sent) == int(stage == "after")
        assert not await messages(env)


@async_test
async def test_mismatches_do_not_consume_consent_or_send(hermes_home):
    async with make_env(hermes_home) as env:
        model = Model()
        body = await prepare(env, model)
        for update in (dict(text="가맹점별 합계"), dict(text="구독 내역 삭제"), dict(month="2026-02"),
                       dict(consent="false"), dict(consent=True), dict(digest="A" * 64),
                       dict(digest="f" * 64), dict(request_id="other"), dict(tool="demo")):
            with pytest.raises(ValueError):
                await call(env, model, **dict(body, **update))
        await command(env, "budget", month=ASK["month"], amount="75301")
        with pytest.raises(ValueError):
            await call(env, model, **body)
        assert not model.sent and not await messages(env)


@async_test
async def test_failure_preserves_local_answer_without_retry(hermes_home):
    async with make_env(hermes_home) as env:
        model = Model()
        body = await prepare(env, model)
        model.fail = True
        assert await call(env, model, **body) == [dict(type="chat_result", engine="local", reason="failed")]
        _, answer = await messages(env)
        assert "75,300원" in answer["text"] and "private error" not in answer["text"]
        duplicate, = await call(env, model, **body)
        assert duplicate["reason"] == "duplicate" and len(model.sent) == 1


@async_test
async def test_local_fallback_for_detailed_questions(hermes_home):
    async with make_env(hermes_home) as env:
        model = Model()
        model.ready = False
        await command(env, "chat_assign", revision="0", profile="nova")
        for i, text in enumerate(("가맹점별 합계", "분류별", "구독", "거래 내역", "반복 결제", "월별 비교", "카테고리")):
            body = dict(ASK, text=text, request_id=str(i))
            caps, = await call(env, model, **dict(body, action="chat_preview"))
            assert caps["reason"] == "missing_key"
            await call(env, model, **body)
            assert "순소비 0원" in (await messages(env))[-1]["text"]
        assert not model.sent
