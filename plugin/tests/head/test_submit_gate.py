"""기억 정리 작업을 다시 시도할 때 세션 복구 중 철회된 글은 게이트웨이에 보내지 않는다."""

from unittest.mock import ANY, patch

import pytest

from fake_gateway import Complete
from harness import async_test
from hejo_app.adapter import GatewayRunner
from hejo_app.constants import HEAD_PAUSE_ON_UNAVAILABLE_MINUTES
from hejo_app.head.scope import Scope
from hejo_app.head.summarizer import Summarizer
from hejo_app.head.types import JOB_SUMMARIZE, PAUSE_HERMES_UNAVAILABLE
from hejo_app.head.worker import Worker
from hejo_app.hermes_admin import HermesAdminAdapter

from .test_worker import keep


@pytest.mark.parametrize("change", ["delete", "unmanage", "none"])
@async_test
async def test_summary_rechecks_sources_during_session_resume(mem, seed, clock, fake_gateway, gateway_pool, monkeypatch, change):
    scope = Scope(mem)
    scope.assign("default", "default")
    worker = Worker(mem, scope, GatewayRunner(gateway_pool), Summarizer(mem, keep, scope), clock=clock)
    worker.admin = HermesAdminAdapter(gateway_pool)
    worker.internal_conflicts = set
    tid = seed.topic(seed.project())
    seed.agent(tid, "mira", "재전송 확인용 글")
    job = mem.enqueue(JOB_SUMMARIZE, tid)

    # 첫 제출은 접수 전에 끊긴다. 정리 턴은 즉시 끝나고 작업기가 같은 작업을 나중에 다시 꺼낸다.
    fake_gateway.trouble("prompt.submit", after=False)
    assert await worker.run_once()
    [first] = fake_gateway.calls_of("prompt.submit")
    assert "재전송 확인용 글" in first["text"]
    assert mem.state().pause_reason == PAUSE_HERMES_UNAVAILABLE
    assert mem.job(job.id).state == "queued"
    clock.advance(HEAD_PAUSE_ON_UNAVAILABLE_MINUTES * 60)

    # 쉬는 세션 감시가 먼저 복구할 수도 있다. 두 번째 턴이 시작된 뒤의 복구 응답 직전에만 바꾼다.
    call = fake_gateway._call
    resumed = None

    async def during_resume(ws, profile, method, params):
        nonlocal resumed
        result = await call(ws, profile, method, params)
        if method == "session.resume" and resumed is None and mem.state().hour_turns == 2:
            resumed = params["session_id"]
            if change == "delete":
                mem.store.run("DELETE FROM topics WHERE id = ?", (tid,))
            elif change == "unmanage":
                scope.set_managed("mira", False)
        return result

    monkeypatch.setattr(fake_gateway, "_call", during_resume)
    fake_gateway.script("default", Complete(text='{"ops": []}'))
    with patch.object(worker, "_on_failure", wraps=worker._on_failure) as failure:
        assert await worker.run_once()

    assert resumed == first["session_id"]
    submits = fake_gateway.calls_of("prompt.submit")
    current = mem.job(job.id)
    assert mem.state().pause_reason is None
    if change == "none":
        _, retry = submits
        assert retry["session_id"] == first["session_id"]
        assert retry["text"] == first["text"]
        assert (current.state, mem.cursor(tid)) == ("done", 1)
    else:
        assert len(submits) == 1
        failure.assert_called_once_with(ANY, "interrupted")
        assert (current.state, current.attempts, mem.cursor(tid)) == ("queued", 0, 0)
