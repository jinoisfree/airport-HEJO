"""넘긴 일의 허락·질문에 답을 보내는 사이 사용자가 멈춤: 보고는 그 답이 전해졌는지 정해진 뒤에 한 번 만들어진다.

기대값의 출처는 계약 6절 **위임과 자동 보고**(보고 글의 허락·질문 수)와 `docs/changes/approval-report-fix/handoff.md` 2절이다.
"""

from __future__ import annotations

import asyncio
from contextlib import asynccontextmanager
from dataclasses import dataclass
from typing import Any

import pytest

from fake_hermes import Complete, Question
from harness import Env, async_test, make_env, wait_for
from hejo_app import agent_grants
from hejo_app.approval_text import McpRequest
from hejo_app.constants import HEAD_RELAY_MARKER
from test_agent_grants import hold_answers, mcp
from .test_acceptance_delegation import delegate, head_texts, reports, rows, stage

DENIED = "사용자가 거절한 승인"
UNANSWERED = "답하지 않은 채 닫힌 승인·질문"
# 응답 종류 → 내가 보내는 응답 본문(`None`이면 직원 단위 허용의 자동 허락)
ANSWERS: dict[str, dict[str, Any] | None] = {
    "auto": None, "once": {"choice": "allow_once"}, "deny": {"choice": "deny"}, "question": {"answers": {"q1": "월별"}},
}


@dataclass
class Stopped:
    """응답이 붙잡힌 채 멈춘 일. `finish`는 붙잡은 응답을 놓아주고 보고까지 끝낸 뒤 그 응답의 상태 코드(자동 허락은 `None`)를 준다."""

    env: Env
    target: dict[str, Any]
    release: Any
    answer: asyncio.Future | None

    def pending(self) -> dict[str, Any]:
        found, = rows(self.env, "SELECT * FROM pending")
        return found

    def report_texts(self) -> list[str]:
        return [t for t in head_texts(self.env) if t.startswith(HEAD_RELAY_MARKER)]

    async def finish(self) -> int | None:
        self.release.set()
        status = (await asyncio.wait_for(self.answer, 5)).status_code if self.answer is not None else None
        await self.env.idle()
        return status


@asynccontextmanager
async def stopped_while_answering(home, monkeypatch, kind: str, *, arrives: bool = False):
    """헤드가 atlas에게 맡긴 일의 응답을 붙잡아 둔 채 그 일을 멈춘다. 멈춤 요청은 붙잡힌 응답을 기다리지 않고 돌아온다."""
    async with make_env(home) as env:
        project, topic = await stage(env)
        body = ANSWERS[kind]
        if body is None:
            agent_grants.add(env.runtime.store, "atlas", McpRequest("notes", "delete_page"))
        env.fake.script("atlas", Question(request_id="r1") if kind == "question" else mcp("r1"), Complete(text="끝"))
        held, release = hold_answers(env, monkeypatch, "answer_question" if kind == "question" else "respond_approval",
                                     arrives=arrives)
        try:
            _, linked = await delegate(env, topic, project, instruction="해 줘")
            await wait_for(lambda: len(rows(env, "SELECT id FROM pending")) == 1)
            item, = rows(env, "SELECT * FROM pending")
            answer = None if body is None else asyncio.ensure_future(env.post(f"/pending/{item['id']}/respond", body))
            await wait_for(held.is_set)
            stop = await asyncio.wait_for(env.post(f"/topics/{linked['topic_id']}/interrupt", {}), 5)
            assert (await env.ok(stop))["interrupted"] == [item["delivery_id"]]
            assert not release.is_set() and (answer is None or not answer.done())
            target, = rows(env, "SELECT * FROM deliveries WHERE id = ?", (item["delivery_id"],))
            assert (target["state"], target["error_code"]) == ("failed", "interrupted")
            yield Stopped(env, target, release, answer)
        finally:
            release.set()


@pytest.mark.parametrize("later", [False, True], ids=["at-once", "later"])
@pytest.mark.parametrize("kind", ANSWERS)
@async_test
async def test_answer_that_fails_after_the_stop_is_reported_as_unanswered(tmp_path, monkeypatch, kind, later):
    """T-1 (AC-1·2·4)."""
    async with stopped_while_answering(tmp_path, monkeypatch, kind) as work:
        if later:
            await asyncio.sleep(0.15)
        made_while_held = len(reports(work.env))
        assert await work.finish() == (None if kind == "auto" else 503)
        assert (work.pending()["state"], work.pending()["resolved_by"]) == ("resolved", "timeout")
        text, = work.report_texts()
        assert f"\n{UNANSWERED} 1건\n" in text and DENIED not in text
        assert made_while_held == 0 and [r["state"] for r in reports(work.env)] == ["done"]


@pytest.mark.parametrize("kind", ANSWERS)
@async_test
async def test_answer_that_arrives_after_the_stop_is_reported_as_it_is(tmp_path, monkeypatch, kind):
    """T-2 (AC-3·4)."""
    async with stopped_while_answering(tmp_path, monkeypatch, kind, arrives=True) as work:
        made_while_held = len(reports(work.env))
        assert await work.finish() == (None if kind == "auto" else 200)
        assert (work.pending()["state"], work.pending()["resolved_by"]) == ("resolved", "auto" if kind == "auto" else "user")
        text, = work.report_texts()
        assert UNANSWERED not in text and (f"\n{DENIED} 1건\n" in text if kind == "deny" else DENIED not in text)
        assert made_while_held == 0 and [r["state"] for r in reports(work.env)] == ["done"]


@async_test
async def test_report_waits_for_the_last_of_several_answers(tmp_path, monkeypatch):
    """한 일에서 답을 둘 보내는 중이면 먼저 끝난 쪽이 아니라 마지막 쪽이 끝난 뒤에 보고한다."""
    async with stopped_while_answering(tmp_path, monkeypatch, "deny") as work:
        with work.env.runtime.engine.answering(work.target["id"]):
            await work.finish()
            assert reports(work.env) == []
        await work.env.idle()
        assert [r["state"] for r in reports(work.env)] == ["done"] and len(work.report_texts()) == 1
