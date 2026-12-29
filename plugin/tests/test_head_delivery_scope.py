"""보고와 기억 알림의 설정 적용 도중 가려진 출처는 Hermes 턴에 들어가지 않는다."""

import asyncio
import threading
from contextlib import contextmanager

import pytest

from fake_hermes import Complete, Gate, Wait
from harness import async_test, make_env, wait_for
from head.test_acceptance_delegation import HEAD, ask_head, delegate, delegations, reports, stage, tool, turns
from head.test_acceptance_proactive import remember, wakes
from hejo_app import runtime
from hejo_app.adapter import GatewayRunner
from hejo_app.constants import HEAD_WAKE_RETRY_MINUTES
from hejo_app.head.types import MemorySource
from hejo_app.runner import HermesUnavailable
from test_head_dev_integration import HEAD_PROFILE, LEAD, ended, entrusted


@async_test
async def test_queued_report_skips_before_settings_can_fail(hermes_home, monkeypatch):
    async with make_env(hermes_home) as env:
        project, topic = await stage(env)
        _, session, busy = await ask_head(env, topic, "맡겨")
        assert tool(session, action="connect", profile=LEAD, project_id=project, title="결과", instruction="확인")["ok"]
        await wait_for(lambda: reports(env, "queued"))
        await env.ok(await env.put(f"/head/scope/{LEAD}", {"managed": False}))
        await env.ok(await env.put(f"/topics/{topic}/agents/{HEAD}/settings", {"permission": "Ask"}))
        called = threading.Event()

        def offline(*args):
            called.set()
            raise HermesUnavailable("끊김")

        monkeypatch.setattr(env.fake, "apply_settings", offline)
        busy.open()
        await env.idle()
        assert [d["state"] for d in delegations(env)] == ["skipped"]
        assert not called.is_set() and len(reports(env, "failed")) == 1


@pytest.mark.parametrize("kind,change", [
    ("report", "unmanage"), ("development", "unmanage"), ("wake", "delete"), ("wake", "index"),
])
@pytest.mark.parametrize("when", ["first", "rejoin", "accepted"])
@async_test
async def test_withdrawal_at_gateway_submission(hermes_home, tmp_path, fake_gateway, gateway_pool, monkeypatch, kind, change, when):
    """제품 어댑터의 첫 제출·재접수 대기 중 철회한다. 이미 접수된 요청은 다시 보내지 않고 이어 듣는다."""
    async with make_env(hermes_home) as env:
        gate = Gate()
        if kind == "development":
            topic, origin, lead = await entrusted(env, tmp_path)
            env.fake.script(LEAD, Wait(gate), Complete(text="개발 결과"))
            await ended(env, lead, topic, origin)
        else:
            project, topic = await stage(env)
            if kind == "report":
                env.fake.script(LEAD, Wait(gate), Complete(text="위임 결과"))
                await delegate(env, topic, project, instruction="확인해 줘")
            else:
                runtime.mark_guard(HEAD)
                if change == "index":
                    remember(env.runtime, project, topic, "여권 갱신")
                    env.runtime.head.mem.add(kind="user_fact", line="직원표식", sources=(MemorySource(topic, 1, 1, (LEAD,)),))
                else:
                    remember(env.runtime, project, topic, "삭제될 일정", profiles=(LEAD,))
        if kind != "wake":
            await wait_for(lambda: bool(turns(env, LEAD)) and not env.runtime.store.scalar(
                "SELECT 1 FROM deliveries WHERE topic_id=? AND state IN ('running','queued')", (topic,)))
        runner = GatewayRunner(gateway_pool)
        paused, release = threading.Event(), threading.Event()
        attr = "_prompt_params" if when == "first" else "_rejoin"
        original = getattr(runner, attr)

        async def wait(*args, **kwargs):
            paused.set()
            while not release.is_set():
                await asyncio.sleep(0.005)
            return await original(*args, **kwargs)

        prepared = []

        def run(request):
            if not prepared:
                fake_gateway.add_session(request.session.profile, request.session.hermes_session_id)
            prepared.append(request)
            return runner.run_turn(request)

        monkeypatch.setattr(runner, attr, wait)
        monkeypatch.setattr(env.fake, "run_turn", run)
        if when != "first":
            fake_gateway.trouble("prompt.submit", after=when == "accepted")
        if kind == "wake":
            assert env.runtime.head.reminders.tick()
        else:
            gate.open()
        try:
            await wait_for(paused.is_set)
            if change == "index":
                [request] = prepared
                assert "직원표식" in request.context_block and "직원표식" not in request.text
            if change == "delete":
                assert (await env.delete(f"/topics/{topic}")).status_code in (200, 204)
            else:
                await env.ok(await env.put(f"/head/scope/{LEAD}", {"managed": False}))
        finally:
            release.set()
        await asyncio.wait_for(env.idle(), 10)
        assert len(fake_gateway.calls_of("prompt.submit")) == int(when != "first")
        [delivery] = wakes(env.runtime) if kind == "wake" else reports(env)
        assert delivery["state"] == ("done" if when == "accepted" else "failed")
        if kind != "wake":
            assert delegations(env)[0]["state"] == ("reported" if when == "accepted" else "skipped")
        if change == "index" and when != "accepted":
            env.clock.advance(HEAD_WAKE_RETRY_MINUTES * 60)
            assert env.runtime.head.reminders.tick()
            await env.idle()
            text = fake_gateway.calls_of("prompt.submit")[-1]["text"]
            assert "여권 갱신" in text and "직원표식" not in text
            assert wakes(env.runtime)[-1]["state"] == "done"


@contextmanager
def applying(env, profile, monkeypatch):
    entered, release = threading.Event(), threading.Event()
    apply = env.fake.apply_settings

    def pause(session, settings):
        if session.profile == profile:
            entered.set()
            assert release.wait(10)
        return apply(session, settings)

    monkeypatch.setattr(env.fake, "apply_settings", pause)
    try:
        yield entered
    finally:
        release.set()


@pytest.mark.parametrize("dev", [False, True], ids=["delegation", "development"])
@async_test
async def test_unmanaged_while_applying_settings_cancels_report(hermes_home, tmp_path, monkeypatch, dev):
    async with make_env(hermes_home) as env:
        gate = Gate()
        if dev:
            head = HEAD_PROFILE
            topic, origin, lead = await entrusted(env, tmp_path)
            env.fake.script(LEAD, Wait(gate), Complete(text="관리 밖 개발 결과"))
            await ended(env, lead, topic, origin)
        else:
            head = HEAD
            project, topic = await stage(env)
            env.fake.script(LEAD, Wait(gate), Complete(text="관리 밖 답"))
            await delegate(env, topic, project, instruction="확인해 줘")
        await wait_for(lambda: not env.runtime.store.scalar(
            "SELECT 1 FROM deliveries WHERE topic_id=? AND state IN ('running','queued')", (topic,)))
        await env.ok(await env.put(f"/topics/{topic}/agents/{head}/settings", {"permission": "Ask"}))
        before = len(turns(env, head))
        with applying(env, head, monkeypatch) as entered:
            gate.open()
            await wait_for(entered.is_set)
            await env.ok(await env.put(f"/head/scope/{LEAD}", {"managed": False}))
        await env.idle()
        assert len(turns(env, head)) == before
        assert [r["state"] for r in reports(env)] == ["failed"]
        assert [d["state"] for d in delegations(env)] == ["skipped"]


@pytest.mark.parametrize("change", ["unmanage", "delete", "mixed"])
@async_test
async def test_reminder_rechecks_sources_after_settings(hermes_home, monkeypatch, change):
    async with make_env(hermes_home) as env:
        project, topic = await stage(env)
        rt = env.runtime
        runtime.mark_guard(HEAD)
        remember(rt, project, topic, "가려질 일정", profiles=("atlas",))
        if change == "mixed":
            remember(rt, project, topic, "보이는 일정")
        with applying(env, HEAD, monkeypatch) as entered:
            assert rt.head.reminders.tick()
            await wait_for(entered.is_set)
            if change == "delete":
                assert (await env.delete(f"/topics/{topic}")).status_code in (200, 204)
            else:
                await env.ok(await env.put("/head/scope/atlas", {"managed": False}))
        await env.idle()
        if change == "mixed":
            [request] = turns(env, HEAD)
            assert "보이는 일정" in request["text"]
            assert "가려질 일정" not in request["text"] + (request["context_block"] or "")
        else:
            assert not turns(env, HEAD)
            assert [d["state"] for d in wakes(rt)] == ["failed"]
