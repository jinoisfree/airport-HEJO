"""후속 답의 아티팩트(계약 6절 **아티팩트**의 저장·파일 사본·요청 상태, 5절 **음성 표시 `voice`**).

후속 답도 완료되면 저장한다. 제외와 파일의 시각은 자기 전달이 아니라 원래 전달(`follow_up_of`)로 판정한다.
"""

from __future__ import annotations

import os
import threading
from pathlib import Path

import pytest

from fake_gateway import Complete as WireComplete
from fake_hermes import Complete, Delta, FakeHermes
from harness import async_test, make_env, new_topic, send, wait_for
from head.test_acceptance_delegation import HEAD, delegate, delegations, stage, turns
from head.test_acceptance_proactive import remember, wake_turns, wakes
from hejo_app import runtime as rt_mod
from hejo_app.adapter import GatewayRunner
from hejo_app.artifacts import files
from stage6_util import agent_replies, ok_message, stored_events
from test_follow_up import answered, follow_rows
from test_follow_up_recovery import crash, texts, world  # noqa: F401 - 고정 장치
from test_voice_turn import room

DOC = '정리했어요.\n\n````hejo-artifact id="plan" type="document" title="일정"\n# 첫날\n````\n'


def file_fence(name: str) -> str:
    return f'````hejo-artifact id="{name}" type="file" title="{name}" path="{name}.csv"\n````\n'


def saved(env) -> list[tuple[str, int]]:
    return [(r["slug"], r["version"]) for r in env.runtime.store.all("SELECT slug, version FROM artifacts ORDER BY seq")]


def workspace(env, tid: str) -> Path:
    folder = Path(env.runtime.store.scalar(
        "SELECT p.workspace_path FROM projects p JOIN topics t ON t.project_id = p.id WHERE t.id = ?", (tid,)))
    folder.mkdir(parents=True, exist_ok=True)
    return folder


def write_csv(folder: Path, name: str, modified: float) -> None:
    (folder / f"{name}.csv").write_text("a,b\n1,2\n")
    os.utime(folder / f"{name}.csv", (modified, modified))


class SlowRead:
    """`files.collect`를 문 앞에 세운다."""

    def __init__(self, monkeypatch) -> None:
        self.started, self.release, self.count = threading.Event(), threading.Event(), 0
        real = files.collect

        def collect(*args):
            self.count += 1
            self.started.set()
            self.release.wait(5)
            return real(*args)

        monkeypatch.setattr(files, "collect", collect)

    async def reading(self) -> None:
        await wait_for(self.started.is_set)


@pytest.fixture
def slow(monkeypatch):
    read = SlowRead(monkeypatch)
    yield read
    read.release.set()


# -- 저장 ------------------------------------------------------------------------------------------------------------
@async_test
async def test_follow_up_is_saved_before_its_completed_event(hermes_home):
    async with make_env(hermes_home) as env:
        tid, base, sid = await answered(env)
        for text in (DOC, DOC.replace("# 첫날", "# 둘째 날")):
            env.fake.auto_turn(sid, Delta("정리했어요.\n"), Complete(text=text), after=base)
            await env.idle()
        assert saved(env) == [("plan", 2)]
        artifact = env.runtime.store.scalar("SELECT id FROM artifacts")
        refs = [[{"artifact_id": artifact, "version": v, "slug": "plan", "kind": "document", "title": "일정"}] for v in (1, 2)]
        done = [e["data"]["message"] for e in stored_events(env, "message.completed")][1:]
        assert [(m["follow_up"], m["artifacts"]) for m in done] == [(True, refs[0]), (True, refs[1])]
        assert [m["artifacts"] for m in (await agent_replies(env, tid))[1:]] == refs


@async_test
async def test_follow_up_that_brings_the_result_closes_the_request(hermes_home):
    async with make_env(hermes_home) as env:
        tid, base, sid = await answered(env)
        env.fake.auto_turn(sid, Complete(text=DOC), after=base)
        await env.idle()
        artifact = env.runtime.store.scalar("SELECT id FROM artifacts")
        env.fake.script("mira", Complete(text="만들고 있어요. 끝나면 알려 드릴게요."))
        sent = await ok_message(env, tid, text="더 짧게", artifact_context={"mode": "revise", "artifact_id": artifact, "version": 1})
        await env.idle()
        request, = (await env.ok(await env.get("/artifacts")))["requests"]
        assert request["state"] == "empty"
        env.fake.auto_turn(sid, Complete(text=DOC.replace("# 첫날", "# 짧게")), after=sent["deliveries"][0]["id"])
        await env.idle()
        assert saved(env) == [("plan", 2)] and (await env.ok(await env.get("/artifacts")))["requests"] == []


@pytest.mark.parametrize("last", [
    Complete(text=DOC, status="error", error="멈춤"), Complete(text=DOC, status="interrupted"), None,
], ids=["error", "interrupted", "stream_ended"])
@async_test
async def test_unfinished_follow_up_saves_nothing(hermes_home, last):
    async with make_env(hermes_home) as env:
        tid, base, sid = await answered(env)
        env.fake.auto_turn(sid, Delta(DOC), *([last] if last else []), after=base)
        await env.idle()
        assert (await agent_replies(env, tid))[-1]["state"] in ("failed", "cancelled") and saved(env) == []


# -- 제외 ------------------------------------------------------------------------------------------------------------
@async_test
async def test_follow_up_of_a_report_saves_nothing(hermes_home):
    async with make_env(hermes_home) as env:
        project, topic = await stage(env)
        await delegate(env, topic, project)
        await env.idle()
        report = delegations(env)[0]["report_delivery_id"]
        env.fake.auto_turn(turns(env, HEAD)[-1]["session"], Complete(text=DOC), after=report)
        await env.idle()
        assert follow_rows(env)[0]["follow_up_of"] == report
        reply = (await agent_replies(env, topic))[-1]
        assert (reply["text"], reply["state"]) == (DOC, "completed") and "artifacts" not in reply and saved(env) == []


@async_test
async def test_follow_up_of_a_wake_saves_nothing(hermes_home):
    async with make_env(hermes_home) as env:
        project, topic = await stage(env)
        rt_mod.mark_guard(HEAD)
        remember(env.runtime, project, topic, "백업 확인")
        env.runtime.head.reminders.tick()
        await env.idle()
        wake, = wakes(env.runtime)
        env.fake.auto_turn(wake_turns(env)[0]["session"], Complete(text=DOC), after=wake["id"])
        await env.idle()
        assert follow_rows(env)[0]["follow_up_of"] == wake["id"]
        reply = (await agent_replies(env, wake["topic_id"]))[-1]
        assert (reply["text"], reply["state"]) == (DOC, "completed") and "artifacts" not in reply and saved(env) == []


@async_test
async def test_follow_up_in_the_finance_space_saves_nothing(hermes_home):
    async with make_env(hermes_home) as env:
        tid, base, sid = await answered(env)
        env.runtime.store.run("UPDATE projects SET kind = 'finance'")
        env.fake.auto_turn(sid, Complete(text=DOC), after=base)
        await env.idle()
        assert await texts(env, tid) == ["첫 답", DOC] and saved(env) == []


@async_test
async def test_silent_follow_up_reads_no_files(hermes_home, slow):
    slow.release.set()
    async with make_env(hermes_home) as env:
        tid, base, sid = await answered(env)
        for steps in ((Complete(text="NO_REPLY"),), (Complete(text=file_fence("f"), status="interrupted"),)):
            env.fake.auto_turn(sid, *steps, after=base)
            await env.idle()
        assert slow.count == 0 and saved(env) == []


# -- 파일의 시각 --------------------------------------------------------------------------------------------------------
@pytest.mark.parametrize("filled", [False, True], ids=["live", "filled"])
@async_test
async def test_files_are_judged_by_the_start_of_the_original_delivery(world, filled):  # noqa: F811
    """원래 질문이 시작한 뒤, 후속 차례가 시작하기(채운 답은 끝나기) 한참 전에 백그라운드 작업이 만든 파일을 받는다."""
    asked = world.at()
    async with world.run() as env:
        tid, base, sid = await answered(env)
        folder = workspace(env, tid)
        write_csv(folder, "before", asked - 60)
        write_csv(folder, "after", asked + 60)
    world.clock.advance(600)
    ended = world.at()
    world.clock.advance(600)
    async with world.run() as env:
        env.fake.auto_turn(sid, Complete(text=file_fence("before") + file_fence("after")), after=base, at=ended if filled else None)
        await env.idle()
        row, = follow_rows(env)
        started, original = (env.runtime.store.scalar("SELECT started_at FROM deliveries WHERE id = ?", (i,)) for i in (row["id"], base))
        assert row["state"] == "done" and started > original
        assert saved(env) == [("after", 1)]


# -- 음성 ------------------------------------------------------------------------------------------------------------
@async_test
async def test_follow_up_of_a_voice_message_has_no_voice(hermes_home):
    async with make_env(hermes_home) as env:
        topic = await room(env)
        sent = await ok_message(env, topic, text="안녕", voice={"route": "fast"})
        await env.idle()
        env.fake.auto_turn(turns(env, HEAD)[-1]["session"], Complete(text=DOC), after=sent["deliveries"][0]["id"])
        await env.idle()
        first, late = await agent_replies(env, topic)
        assert first["voice"] == {"route": "fast"} and "voice" not in late and late["follow_up"] is True
        assert env.runtime.store.scalar("SELECT voice FROM messages WHERE id = ?", (late["id"],)) is None
        for event in stored_events(env, "message.created", "message.completed"):
            message = event["data"]["message"]
            assert ("voice" in message) is (message["id"] != late["id"])
        assert [a["slug"] for a in late["artifacts"]] == ["plan"]  # 음성 글의 후속 답도 결과물은 저장한다


# -- 파일을 읽는 동안 --------------------------------------------------------------------------------------------------
@pytest.mark.parametrize("shown", [False, True], ids=["hidden", "shown"])
@async_test
async def test_stopping_while_files_are_read_saves_nothing(hermes_home, slow, shown):
    async with make_env(hermes_home) as env:
        tid, base, sid = await answered(env)
        env.fake.auto_turn(sid, *([Delta("쓰다가")] if shown else []), Complete(text=DOC + file_fence("f")), after=base)
        await slow.reading()
        assert len(await agent_replies(env, tid)) == (2 if shown else 1)
        stopped = (await env.ok(await env.post(f"/topics/{tid}/interrupt", {})))["interrupted"]
        slow.release.set()
        await env.idle()
        replies = [(m["text"], m["state"]) for m in (await agent_replies(env, tid))[1:]]
        assert saved(env) == [] and len(stopped) == len(replies) == int(shown)
        assert replies == ([("쓰다가", "cancelled")] if shown else [])
        assert [r["state"] for r in follow_rows(env)] == (["failed"] if shown else [])
        # 다음 질문과 다음 후속 답은 그대로 온다
        await send(env, tid, "둘째", ["mira"])
        env.fake.auto_turn(sid, Complete(text=DOC), after=base)
        await env.idle()
        assert saved(env) == [("plan", 1)]
        assert env.runtime.store.scalar("SELECT COUNT(*) FROM deliveries WHERE state = 'running'") == 0


@pytest.mark.parametrize("crashed", [False, True], ids=["shutdown", "crash"])
@pytest.mark.parametrize("filled", [False, True], ids=["live", "filled"])
@async_test
async def test_answer_cut_while_files_are_read_is_filled_once(world, slow, crashed, filled):  # noqa: F811
    answer = DOC + file_fence("f")
    async with world.run() as env:
        tid, base, sid = await answered(env)
        write_csv(workspace(env, tid), "f", world.at(5))
        world.clock.advance(60)
        ended = world.at()
        world.clock.advance(60)
        env.fake.auto_turn(sid, Complete(text=answer), after=base, at=ended if filled else None)
        await slow.reading()
        if crashed:
            crash(env)
        await env.runtime.engine.shutdown()
        slow.release.set()
        assert len(follow_rows(env)) == int(crashed) and await texts(env, tid) == ["첫 답"] and saved(env) == []
    for _ in range(2):
        world.clock.advance(60)
        async with world.run() as env:
            env.fake.auto_turn(sid, Complete(text=answer), after=base, at=ended)
            await env.idle()
            assert await texts(env, tid) == ["첫 답", answer] and saved(env) == [("plan", 1), ("f", 1)]
            assert [r["state"] for r in follow_rows(env)] == ["done"]


@async_test
async def test_losing_the_connection_while_files_are_read_keeps_the_session_heard(hermes_home, gateway_pool, fake_gateway, slow):
    """제품 어댑터와 가짜 게이트웨이로 본다: 읽는 동안 끊겨도 받은 답은 완료되고, 다시 붙은 뒤의 자동 차례도 온다."""
    fake, runner = FakeHermes.with_team(), GatewayRunner(gateway_pool)
    for name in ("open_session", "run_turn", "steer", "interrupt", "respond_approval", "apply_settings"):
        setattr(fake, name, getattr(runner, name))
    async with make_env(hermes_home, fake=fake) as env:
        runner.auto_turn_listener = env.runtime.engine.accept_auto_turn
        fake_gateway.script("mira", WireComplete(text="첫 답"))
        _, tid = await new_topic(env, ("mira",))
        await send(env, tid, "시작", ["mira"])
        await env.idle()
        write_csv(workspace(env, tid), "f", env.clock.current.timestamp() + 5)
        session = fake_gateway.calls_of("prompt.submit")[0]["session_id"]
        fake_gateway.auto_turn(session, WireComplete(text=DOC + file_fence("f")))
        await slow.reading()
        fake_gateway.drop_all()
        slow.release.set()
        await env.idle()
        assert saved(env) == [("plan", 1), ("f", 1)] and [r["state"] for r in follow_rows(env)] == ["done"]
        fake_gateway.auto_turn(session, WireComplete(text="이어서"))
        await wait_for(lambda: [r["state"] for r in follow_rows(env)] == ["done", "done"], timeout=20)
        assert await texts(env, tid) == ["첫 답", DOC + file_fence("f"), "이어서"]
        assert fake_gateway.violations == []
