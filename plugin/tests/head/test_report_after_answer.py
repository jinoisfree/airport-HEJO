"""넘긴 일의 허락·질문에 답을 보내는 사이 사용자가 멈춤: 보고는 그 답이 전해졌는지 정해진 뒤에 한 번 만들어진다.

기대값의 출처는 계약 6절 **위임과 자동 보고**(보고 글의 허락·질문 수)와 `docs/changes/approval-report-fix/handoff.md` 2절이다.
"""

from __future__ import annotations

import asyncio
import gc
import json
import threading
from contextlib import asynccontextmanager
from dataclasses import dataclass
from typing import Any

import pytest

from fake_hermes import Complete, Question
from harness import Env, async_test, make_env, wait_for
from hejo_app import agent_grants
from hejo_app.approval_text import McpRequest
from hejo_app.constants import HEAD_RELAY_MARKER
from hejo_app.runner import HermesUnavailable
from stage6_util import stored_events
from test_agent_grants import hold_answers, mcp
from .test_acceptance_delegation import delegate, delegations, head_texts, reopen, reports, rows, settle, stage

DENIED = "사용자가 거절한 승인"
UNANSWERED = "답하지 않은 채 닫힌 승인·질문"
# 응답 종류 → 내가 보내는 응답 본문(`None`이면 직원 단위 허용의 자동 허락)
ANSWERS: dict[str, dict[str, Any] | None] = {
    "auto": None, "once": {"choice": "allow_once"}, "deny": {"choice": "deny"}, "question": {"answers": {"q1": "월별"}},
}


def report_texts(env: Env) -> list[str]:
    return [t for t in head_texts(env) if t.startswith(HEAD_RELAY_MARKER)]


async def stop(env: Env, item: dict[str, Any]) -> None:
    """그 요청을 낸 일을 멈춘다. 멈춤 요청은 붙잡힌 응답을 기다리지 않고 돌아온다."""
    stopped = await asyncio.wait_for(env.post(f"/topics/{item['topic_id']}/interrupt", {}), 5)
    assert (await env.ok(stopped))["interrupted"] == [item["delivery_id"]]
    target, = rows(env, "SELECT * FROM deliveries WHERE id = ?", (item["delivery_id"],))
    assert (target["state"], target["error_code"]) == ("failed", "interrupted")


@dataclass
class Held:
    """응답이 붙잡힌 일. `worker`는 그 응답을 처리하는 작업이다(내 응답은 API 요청, 자동 허락은 직원의 차례)."""

    env: Env
    release: threading.Event
    worker: asyncio.Future

    def pending(self) -> dict[str, Any]:
        found, = rows(self.env, "SELECT * FROM pending")
        return found

    async def finish(self) -> int | None:
        """붙잡은 응답을 놓아주고 보고까지 끝낸 뒤 그 응답의 상태 코드(자동 허락은 `None`)를 준다."""
        self.release.set()
        response = await asyncio.wait_for(self.worker, 5)
        await self.env.idle()
        return None if response is None else response.status_code

    async def cancel(self) -> None:
        """응답을 처리하던 작업만 취소한다. 응답을 보내는 스레드는 계속 돈다."""
        self.worker.cancel()
        await asyncio.wait({self.worker}, timeout=5)
        assert self.worker.cancelled() and not self.release.is_set()


@asynccontextmanager
async def held_answer(home, monkeypatch, kind: str, *, error: type[Exception] | None = HermesUnavailable, stopped: bool = True):
    """헤드가 atlas에게 맡긴 일의 응답을 붙잡아 둔 채(`stopped`면) 그 일을 멈춘다. 붙잡힌 응답은 `error`로 끝난다."""
    async with make_env(home) as env:
        project, topic = await stage(env)
        body = ANSWERS[kind]
        if body is None:
            agent_grants.add(env.runtime.store, "atlas", McpRequest("notes", "delete_page"))
        env.fake.script("atlas", Question(request_id="r1") if kind == "question" else mcp("r1"), Complete(text="끝"))
        held, release = hold_answers(env, monkeypatch, "answer_question" if kind == "question" else "respond_approval", error=error)

        def turns() -> list[asyncio.Task]:
            return [t for t in env.runtime.engine._tasks if not t.done() and t.get_coro().__qualname__ == "Engine._run_delivery"]

        try:
            await delegate(env, topic, project, instruction="해 줘")
            await wait_for(lambda: len(rows(env, "SELECT id FROM pending")) == 1 and len(turns()) == 1)  # 헤드의 첫 차례는 끝났다
            item, = rows(env, "SELECT * FROM pending")
            worker = turns()[0] if body is None else asyncio.ensure_future(env.post(f"/pending/{item['id']}/respond", body))
            await wait_for(held.is_set)
            if stopped:
                await stop(env, item)
            assert not release.is_set() and not worker.done()
            yield Held(env, release, worker)
        finally:
            release.set()


@pytest.mark.parametrize("later", [False, True], ids=["at-once", "later"])
@pytest.mark.parametrize("kind", ANSWERS)
@async_test
async def test_answer_that_fails_after_the_stop_is_reported_as_unanswered(tmp_path, monkeypatch, kind, later):
    """T-1 (AC-1·2·4)."""
    async with held_answer(tmp_path, monkeypatch, kind) as work:
        if later:
            await asyncio.sleep(0.15)
        made_while_held = len(reports(work.env))
        assert await work.finish() == (None if kind == "auto" else 503)
        assert (work.pending()["state"], work.pending()["resolved_by"]) == ("resolved", "timeout")
        text, = report_texts(work.env)
        assert f"\n{UNANSWERED} 1건\n" in text and DENIED not in text
        assert made_while_held == 0 and [r["state"] for r in reports(work.env)] == ["done"]


@pytest.mark.parametrize("kind", ANSWERS)
@async_test
async def test_answer_that_arrives_after_the_stop_is_reported_as_it_is(tmp_path, monkeypatch, kind):
    """T-2 (AC-3·4)."""
    async with held_answer(tmp_path, monkeypatch, kind, error=None) as work:
        made_while_held = len(reports(work.env))
        assert await work.finish() == (None if kind == "auto" else 200)
        assert (work.pending()["state"], work.pending()["resolved_by"]) == ("resolved", "auto" if kind == "auto" else "user")
        text, = report_texts(work.env)
        assert UNANSWERED not in text and (f"\n{DENIED} 1건\n" in text if kind == "deny" else DENIED not in text)
        assert made_while_held == 0 and [r["state"] for r in reports(work.env)] == ["done"]


@pytest.mark.parametrize("error", [HermesUnavailable, RuntimeError, None], ids=["fails", "breaks", "arrives"])
@pytest.mark.parametrize("kind", ANSWERS)
@async_test
async def test_cancelled_answer_still_settles_before_the_report(tmp_path, monkeypatch, kind, error):
    """V-10: 응답을 처리하던 작업이 취소돼도 보내기는 계속된다. 그 결과가 저장·이벤트·보고에 똑같이 남고 보고는 그 뒤에 온다."""
    complaints: list[dict[str, Any]] = []
    asyncio.get_running_loop().set_exception_handler(lambda _loop, context: complaints.append(context))
    async with held_answer(tmp_path, monkeypatch, kind, error=error) as work:
        await work.cancel()
        await asyncio.sleep(0.05)
        assert reports(work.env) == []
        work.release.set()
        await work.env.idle()
        by = "timeout" if error else "auto" if kind == "auto" else "user"
        assert (work.pending()["state"], work.pending()["resolved_by"]) == ("resolved", by)
        last = stored_events(work.env, "approval.resolved", "question.resolved")[-1]["data"]
        assert (last["pending_id"], last["resolved_by"]) == (work.pending()["id"], by)
        text, = report_texts(work.env)
        assert (f"\n{UNANSWERED} 1건\n" in text) == (error is not None)
        assert (f"\n{DENIED} 1건\n" in text) == (error is None and kind == "deny")
        assert [r["state"] for r in reports(work.env)] == ["done"]
    gc.collect()  # 아무도 받지 않은 예외는 버려질 때 경고가 된다
    assert complaints == []


@pytest.mark.parametrize("stopped", [True, False], ids=["stopped", "running"])
@pytest.mark.parametrize("kind", ["auto", "deny"])
@async_test
async def test_exit_while_answering_leaves_the_report_to_the_next_start(tmp_path, monkeypatch, kind, stopped):
    """보내는 중에 플러그인이 꺼지면 결과를 알 수 없다. 멈춘 일은 다음 시작의 복구가, 돌던 일은 이어 들은 답이 보고를 한 번 만든다."""
    async with held_answer(tmp_path, monkeypatch, kind, stopped=stopped) as work:
        await work.env.runtime.engine.shutdown()
        await asyncio.wait({work.worker}, timeout=5)
        assert reports(work.env) == [] and [d["state"] for d in delegations(work.env)] == ["sent"]
        monkeypatch.delattr(work.env.fake, "respond_approval")  # 다시 시작한 뒤의 응답은 붙잡지 않는다
        restarted = reopen(work.env)
        assert restarted.head_catch_up() == int(stopped)
        if kind == "deny" and not stopped:  # 응답이 닿지 않은 요청은 Hermes가 다시 묻는다
            await wait_for(lambda: len(rows(work.env, "SELECT id FROM pending WHERE state = 'pending'")) == 1)
            item, = rows(work.env, "SELECT id FROM pending WHERE state = 'pending'")
            await work.env.ok(await work.env.post(f"/pending/{item['id']}/respond", ANSWERS[kind]))
        await settle(restarted)
        assert [r["state"] for r in reports(work.env)] == ["done"] and len(report_texts(work.env)) == 1
        await restarted.shutdown()


@pytest.mark.parametrize("first", ["r1", "r2"], ids=["arrives-first", "fails-first"])
@async_test
async def test_report_waits_for_the_last_of_two_answers(tmp_path, monkeypatch, first):
    """V-11: 한 일의 승인 둘에 보낸 거절이 겹치고 하나(r1)만 전해진다. 어느 쪽이 먼저 끝나든 마지막 뒤에 둘을 맞게 센다."""
    async with make_env(tmp_path) as env:
        project, topic = await stage(env)
        held, release = set(), {"r1": threading.Event(), "r2": threading.Event()}

        def stuck(_session, request_id, _choice):
            held.add(request_id)
            release[request_id].wait(10)
            if request_id == "r2":
                raise HermesUnavailable("연결 끊김")

        monkeypatch.setattr(env.fake, "respond_approval", stuck)
        env.fake._release("r1", "deny")  # 첫 승인에서 멈추지 않고 둘째 승인까지 낸다
        env.fake.script("atlas", mcp("r1"), mcp("r2"), Complete(text="끝"))
        try:
            await delegate(env, topic, project, instruction="해 줘")
            await wait_for(lambda: len(rows(env, "SELECT id FROM pending")) == 2)
            items = {r["hermes_request_id"]: r for r in rows(env, "SELECT * FROM pending")}
            answers = {k: asyncio.ensure_future(env.post(f"/pending/{r['id']}/respond", {"choice": "deny"})) for k, r in items.items()}
            await wait_for(lambda: len(held) == 2)
            await stop(env, items["r1"])
            last = "r2" if first == "r1" else "r1"
            status = {}
            for key in (first, last):
                assert reports(env) == []
                release[key].set()
                status[key] = (await asyncio.wait_for(answers[key], 5)).status_code
            await env.idle()
        finally:
            for event in release.values():
                event.set()
        assert status == {"r1": 200, "r2": 503}
        settled = {r["hermes_request_id"]: (r["resolved_by"], json.loads(r["resolution"])["choice"]) for r in rows(env, "SELECT * FROM pending")}
        assert settled == {"r1": ("user", "deny"), "r2": ("timeout", "deny")}
        text, = report_texts(env)
        assert f"\n{DENIED} 1건 · {UNANSWERED} 1건\n" in text and [r["state"] for r in reports(env)] == ["done"]
