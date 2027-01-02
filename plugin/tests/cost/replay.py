"""Replay the fixed U3 workload through interfaces present in the baseline."""

from __future__ import annotations

from collections import Counter, defaultdict
from datetime import timedelta
import logging
import re

from fake_hermes import Raise
from harness import TestClock
from head.conftest import Seed
from hejo_app.head import Head
from hejo_app.head.types import JOB_KINDS, MemorySource
from hejo_app.runner import HermesError
from hejo_app.store import Store

from drive import ObservedHermes, WorkerTicks, observe_daily, reply
from load import OPERATIONS, MemoryEntry, make_report, memory_events, messages


_FACT = re.compile(r"\[([가-힣]+)\]")
_REPLACES = {"전시시작은금요일": "전시시작은수요일"}
_POLL_SECONDS = 10
_JOB_FAILURE = "헤드 작업 처리 실패(%s)"
_WORKER_FAILURES = {
    "헤드 작업기 주기 처리 실패": "worker_loop",
    "헤드 작업 되돌리기 실패": "requeue",
}


class WorkerFailures(logging.Handler):
    def __init__(self):
        super().__init__(level=logging.ERROR)
        self.counts = Counter()

    def emit(self, record):
        if record.module != "worker" or record.levelno < logging.ERROR or not isinstance(record.msg, str):
            return
        if record.msg == _JOB_FAILURE:
            kind = record.args[0] if isinstance(record.args, tuple) and len(record.args) == 1 else None
            self.counts[kind if kind in JOB_KINDS else "unknown_job"] += 1
        elif record.msg in _WORKER_FAILURES:
            self.counts[_WORKER_FAILURES[record.msg]] += 1


def topic_ops(prompt):
    before, sep, conversation = prompt.partition("\n[새 대화]\n")
    if not sep:
        before, _, conversation = prompt.partition("\n[대화 전체]\n")
    current = dict((fact, item_id) for item_id, fact in
                   re.findall(r"^- ([^ :]+): .*?\[([가-힣]+)\]$", before, re.MULTILINE))
    facts = list(dict.fromkeys(_FACT.findall(conversation)))
    replaced = {_REPLACES[fact] for fact in facts if fact in _REPLACES}
    ops = [{"op": "upsert_summary", "line": "합성 대화 진행 기록", "body": "", "keywords": ["진행 기록"]}]
    ops.extend({"op": "add_decision", "line": f"[{fact}]", "body": "", "keywords": [fact],
                "replaces": current.get(_REPLACES.get(fact))}
               for fact in facts if fact not in replaced and fact not in current)
    return ops


class ReplayModel:
    def __init__(self, workload, clock):
        self.workload, self.clock = workload, clock
        self.started = clock.now()
        self.failures = []

    def __call__(self, operation, prompt):
        failure = self.workload["failure"]
        topic = self.workload["topics"][failure["topic"]]["title"]
        second = int((self.clock.now() - self.started).total_seconds())
        if (operation == failure["operation"] and second >= failure["after_second"]
                and len(self.failures) < failure["count"]
                and any(line.startswith("[주제] ") and line.endswith(" " + topic) for line in prompt.splitlines())):
            self.failures.append(second)
            return [Raise(HermesError("합성 일시 실패"))]
        if operation in ("topic_summary", "full_resummary"):
            return reply({"ops": topic_ops(prompt)})
        if operation == "daily_consolidation":
            project = re.search(r"\n- (p_[0-9]+): .+ — ", prompt)
            ops = [{"op": "project_summary", "project_id": project[1], "line": "합성 전시 작업 진행",
                    "body": "합성 전시의 작업 진행에 관한 대화가 있었다.", "keywords": ["전시"]}] if project else []
            return reply({"ops": ops})
        if operation == "source_check":
            return reply({"verdicts": [{"index": 1, "ok": "원문 발췌:\n" in prompt}]})
        if operation == "study_review":
            return reply({"proposals": []})
        return reply({"ops": []})


def setup(head, seed, workload):
    head.scope.assign("default", "scribe")
    head.scope.set_managed("nova", False)
    project = seed.project("합성 전시", members=("atlas", "nova"))
    topics = {}
    for name, settings in workload["topics"].items():
        topic = topics[name] = seed.topic(project, settings["title"])
        if settings["scope"] == "secret":
            seed.store.run("UPDATE topics SET secret = 1 WHERE id = ?", (topic,))
    for item in workload["initial_memory"]:
        topic = topics[item["topic"]]
        seed.user(topic, item["text"], ["atlas"])
        seq = head.mem.max_seq(topic)
        head.mem.set_cursor(topic, seq)
        head.mem.add(kind="decision", topic_id=topic, project_id=project, line=item["text"],
                     sources=(MemorySource(topic, seq, seq, ("atlas",)),))
    return topics


def record_turn(head, seed, topic, profile, text, response_text):
    seed.user(topic, text, [profile])
    seed.agent(topic, profile, response_text)
    head.completed(topic)


def visible_memory(head, topics):
    topic_names = {topic: name for name, topic in topics.items()}
    items = head.mem.items()
    sources = head.mem.sources_of([item.id for item in items])
    return [MemoryEntry(topic_names.get(item.topic_id, ""), f"{item.line}\n{item.body}")
            for item in items if head.scope.visible(item, sources[item.id])]


async def replay(workload, fingerprint, source, hermes_home):
    clock = TestClock(workload["start_utc"])
    started = clock.now()
    answer = ReplayModel(workload, clock)
    fake = ObservedHermes(answer)
    fake.add_profile("scribe", "Scribe")
    fake.add_profile("nova", "Nova")
    path = hermes_home / "hejo_app" / "hejo.db"

    def open_head():
        store = Store(path, clock)
        head = Head(store, fake, clock, send=lambda request: None, finance_lead=lambda: "")
        head.worker.admin = fake
        head.worker.internal_conflicts = set
        observe_daily(head.consolidator)
        return store, head

    store, head = open_head()
    seed = Seed(store, clock)
    driver = WorkerTicks(head.worker)
    logger = logging.getLogger("hejo_app")
    failures = WorkerFailures()
    logger.addHandler(failures)
    try:
        topics = setup(head, seed, workload)
        events = defaultdict(list)
        for event in messages(workload):
            events[event["second"]].append(event)
        fact_topics = {fact: event["topic"] for fact, event in memory_events(workload)}
        saved = {}
        timings = sorted(set(range(0, workload["duration_seconds"] + 1, _POLL_SECONDS))
                         | events.keys() | set(workload["restarts_seconds"]) | {workload["duration_seconds"]})
        restarts = []
        for second in timings:
            clock.current = started + timedelta(seconds=second)
            if second in workload["restarts_seconds"]:
                await driver.stop()
                head.external.store.close()
                store.close()
                store, head = open_head()
                seed.store = store
                driver = WorkerTicks(head.worker)
                restarts.append(second)
            for event in events[second]:
                topic, text = event["topic"], event["text"]
                profile = "nova" if workload["topics"][topic]["scope"] == "disabled" else "atlas"
                record_turn(head, seed, topics[topic], profile, text, workload["ordinary_messages"]["assistant_reply"])
            if second == 0 or second in workload["restarts_seconds"]:
                await driver.start()
            else:
                await driver.step()
            for item in visible_memory(head, topics):
                for fact in _FACT.findall(item.text):
                    if item.topic == fact_topics.get(fact):
                        saved.setdefault(fact, second)
        entries = visible_memory(head, topics)
        assert len(fake.calls_of("run_turn")) == len(fake.observed), "모델 관측 누락"
        assert len(answer.failures) == workload["failure"]["count"], "실패 각본이 발동하지 않음"
        assert len(fake.observed) > 0 and any(call.response is None for call in fake.observed), "호출·실패 관측 누락"
        report = make_report(workload, fingerprint, source, calls=fake.observed, measured={*OPERATIONS, "unclassified"},
                             entries=entries, first_saved=saved)
        report["replay"] = {"turns": sum(len(batch) for batch in events.values()), "restarts_seconds": restarts,
                            "failure_seconds": answer.failures, "poll_seconds": _POLL_SECONDS,
                            "unexpected_worker_failures": dict(failures.counts)}
        return report
    finally:
        try:
            await driver.stop()
            head.external.store.close()
            store.close()
        finally:
            logger.removeHandler(failures)
