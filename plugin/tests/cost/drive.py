"""Drive the actual worker's periodic loop with a fake clock and observe FakeHermes submissions."""

from __future__ import annotations

import asyncio
from contextvars import ContextVar
import json

from fake_hermes import Complete, FakeHermes

from load import ModelCall


_during_daily = ContextVar("during_daily", default=False)
_HEADERS = {
    "너는 HEJO 대화 기록의 정리 담당이다.": "topic_summary",
    "너는 HEJO 기억의 정리 담당이다.": "daily_consolidation",
    "너는 HEJO 기억의 검토 담당이다.": "source_check",
    "너는 HEJO 학습 후보의 검토 담당이다.": "study_review",
}


class ObservedHermes(FakeHermes):
    def __init__(self, answer):
        super().__init__()
        self.answer = answer
        self.observed = []
        self._last_operation = {}

    async def run_turn(self, request):
        session = request.session.hermes_session_id
        first_line = request.text.partition("\n")[0]
        operation = next((name for header, name in _HEADERS.items() if first_line.startswith(header)),
                         "unclassified")
        if operation == "topic_summary" and _during_daily.get():
            operation = "full_resummary"
        if request.text.startswith("앞의 답은 형식이 맞지 않습니다."):
            operation = self._last_operation.get(session, "unclassified")
        self._last_operation[session] = operation
        self.script(request.session.profile, *self.answer(operation, request.text))
        submitted, response = False, None
        stream = super().run_turn(request)
        try:
            async for event in stream:
                if event["type"] == "started":
                    submitted = True
                if event["type"] == "completed" and event.get("status") == "complete":
                    response = event.get("text", "")
                yield event
        finally:
            await stream.aclose()
            if submitted:
                self.observed.append(ModelCall(operation, session, request.text + (request.context_block or ""), response))


def reply(fields):
    return [Complete(text=json.dumps(fields, ensure_ascii=False))]


def observe_daily(consolidator):
    run = consolidator.run

    async def observed_run(*args, **kwargs):
        token = _during_daily.set(True)
        try:
            return await run(*args, **kwargs)
        finally:
            _during_daily.reset(token)

    consolidator.run = observed_run


class WorkerTicks:
    """Pause after the real drain so each poll sees exactly one fake-clock instant."""

    def __init__(self, worker):
        self.worker = worker
        self.settled = asyncio.Event()
        self.proceed = asyncio.Event()
        self.drain = worker.drain

    async def _controlled_drain(self, *args, **kwargs):
        result = await self.drain(*args, **kwargs)
        self.settled.set()
        await self.proceed.wait()
        self.proceed.clear()
        return result

    async def start(self):
        self.worker.drain = self._controlled_drain
        self.worker.poll_seconds = 0
        self.worker.start()
        await asyncio.wait_for(self.settled.wait(), timeout=10)

    async def step(self):
        self.settled.clear()
        self.proceed.set()
        await asyncio.wait_for(self.settled.wait(), timeout=10)

    async def stop(self):
        await self.worker.stop()
        self.worker.drain = self.drain
