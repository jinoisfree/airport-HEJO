"""직할 갈래의 현재 묶음만 메모리에 둔다. 요청과 이벤트 재생은 Paseo에 접속하지 않는다."""

from __future__ import annotations

import asyncio
import json
import logging
import threading
import time
from collections import deque
from contextlib import aclosing, nullcontext

from .dev_announce import emit_dev
from .format_guide import _customer_topic
from .studio.development.policy import is_hub_owner
from .studio.development.subtasks import _instant, instruction_id, latest_batch, observe, payload, public_item

INTERVAL = 2.0
TIMEOUT = 4.0
# 재접속 횟수와 실패 주기에 따라 옛 상태의 수명이 달라지지 않도록
# 각 갈래의 마지막 확인부터 구독 중과 연결이 끊긴 동안 같은 상한을 쓴다.
CACHE_TTL = 30.0
FIRST_INSTRUCTION_WINDOW = 600
INSTRUCTION_FIELDS = ("instructed_at", "instruction_id")
log = logging.getLogger(__name__)


class _PollResult(dict):
    def __init__(self):
        super().__init__()
        self.evidence = {}
        self.instructions = {}


def _poll(port, topics, previous, stop=None, snapshots=None):
    """조회 중 DB 잠금을 잡지 않는다. 담당·폴더 쌍당 한 번만 읽는다."""
    seen, result = {}, _PollResult()
    deadline = time.monotonic() + TIMEOUT
    if stop and stop.is_set():
        return {}
    by_session = {}
    for owner, prior in (snapshots or {}).items():
        by_session.setdefault(owner[-2:], []).append(prior)

    def may_read_history(session, root, snapshot):
        if stop and stop.is_set():
            return False
        for prior in by_session.get((session, root), ()):
            (_, blocked), delayed = _ordered_snapshot(prior, snapshot)
            if blocked or delayed:
                return False
        return True

    with getattr(port, "shared", nullcontext)():
        for topic, rows in topics.items():
            items = {}
            result[topic] = items
            for key, row in rows.items():
                old = previous.get(key, {})
                if old.get("state") == "done":
                    items[key] = old
                    continue
                root = row["checkout"]["root"]
                values = {}
                for session in (row["implementation"], row.get("verification")):
                    if not session:
                        continue
                    if time.monotonic() >= deadline:
                        return result
                    if (session, root) not in seen:
                        if stop and stop.is_set():
                            return {}
                        seen[session, root] = observe(
                            port, session, root, evidence=result.evidence, deadline=deadline,
                            may_read_history=lambda proof: may_read_history(session, root, proof))
                    values[session] = seen[session, root]
                item = public_item(key, row, values, old)
                # 응답에서 미확인이 확인된 행도 기록한다. 응답 자체가 없을 때만 만료 시각을 유지한다.
                if item is not None or any((session, root) in result.evidence for session in values):
                    items[key] = item
                if item and item["state"] != "done":
                    for session, observation in values.items():
                        if observation and observation.instruction_history:
                            result.instructions[topic, key, session] = tuple(
                                (stamp, instruction_id(key, session, source), direct)
                                for stamp, source, direct in observation.instruction_history if source)
    return result


def _ordered_snapshot(prior, snapshot):
    """같은 담당의 공간과 시각을 확인해 지연 조회가 지난 상태를 되살리지 않게 한다."""
    previous, _ = prior
    if snapshot is None:
        return prior, False
    if not snapshot.matches or (previous and any(
        old and new and old != new
        for old, new in ((previous.server, snapshot.server), (previous.workspace, snapshot.workspace))
    )):
        return (previous, True), False
    # 처음부터 미지원인 값은 허용한다. 이미 확인한 값이 빠지면 지난 만료 시각을 유지한다.
    if previous and (
        (previous.server and not snapshot.server)
        or (previous.workspace and not snapshot.workspace)
        or (previous.updated and (snapshot.updated is None or snapshot.updated < previous.updated))
    ):
        return prior, True
    return (snapshot, False), False


def _new_instructions(history, known):
    """이전에 본 글 뒤에서 새 직접 지시를 찾는다. 자동 보고는 경계로만 쓴다."""
    for index in range(len(history) - 1, -1, -1):
        if history[index][1] in known:
            return [(stamp, number) for stamp, number, direct in history[index + 1:] if direct and number not in known]
    return []


def _with_instruction(item, instruction):
    return {**{key: value for key, value in item.items() if key not in INSTRUCTION_FIELDS}, **instruction}


def _registered(jobs, head, lead):
    # 지시 배열은 필요 없다. 한 번의 읽기에서 현재 묶음에 필요한 열만 고른다.
    grouped = {}
    with jobs._reader() as db:
        for row in db.execute("""SELECT topic_id, branch_id, json_extract(data,'$.batch') AS batch,
                json_extract(data,'$.title') AS title, json_extract(data,'$.state') AS state,
                json_extract(data,'$.implementation') AS implementation, json_extract(data,'$.verification') AS verification,
                json_extract(data,'$.checkout.root') AS root, json_extract(data,'$.checkout.branch') AS branch
                FROM studio_branches WHERE server_id='local' AND head=? AND lead=? ORDER BY rowid""", (head, lead)):
            item = dict(row)
            item["checkout"] = dict(root=item.pop("root"), branch=item.pop("branch"))
            grouped.setdefault(item.pop("topic_id"), {})[item.pop("branch_id")] = item
    return {topic: latest_batch(rows) for topic, rows in grouped.items()}


def for_request(rt, request):
    """소유자의 주제 조회와 구독에서 같은 캐시를 읽는다."""
    if not is_hub_owner(request) or rt.service.studio_jobs is None or rt.head is None:
        return None
    request.state.no_store = True
    watch = getattr(rt.service, "subtask_watch", None)
    if watch is None:
        watch = rt.service.subtask_watch = SubtaskWatch(rt.service)

    def render(topic):
        if not (topic.get("archived") or topic.get("secret") or topic.get("origin")) and is_hub_owner(request):
            value = watch.get(topic["id"])
            if value:
                return dict(topic, subtasks=value)
        return topic

    def at_event(topic, seq):
        return watch.at_event(render(topic), seq)

    render.at_event = at_event
    return render


class SubtaskWatch:
    def __init__(self, service):
        self.service = service
        self.jobs = service.studio_jobs
        self.jobs.new_branches = None
        self.cache = {}
        self._snapshots = {}
        self._instruction_ids = {}
        self._event_instructions = {}
        self.pending = None
        self.deadlines = {}
        self.viewers = 0
        self.task = None
        self.expiry = None
        self.stop = None

    def _assignments(self, topic):
        assignments = {}
        for owner in self._snapshots:
            if owner[0] == topic:
                assignments.setdefault(owner[3], set()).add(owner[1:])
        return assignments

    def at_event(self, view, seq):
        current = view.get("subtasks")
        if not current:
            return view
        history = self._event_instructions.get(view["id"])
        if not history:
            return view
        shown = next((signals for number, _, signals in reversed(history) if number <= seq), {})
        assignments = self._assignments(view["id"])
        items = []
        for item in current["items"]:
            scope, signal = shown.get(item["id"], (None, {}))
            items.append(_with_instruction(item, signal if assignments.get(item["id"]) == scope else {}))
        return dict(view, subtasks=payload(items)) if items != current["items"] else view

    def _emit_frame(self, topic, frame):
        bus, views = self.service.bus, self.service.views
        emitted = emit_dev(bus, views, topic)
        seq = getattr(bus, "last_seq", None)
        if emitted is not None and type(seq) is int:
            assignments = self._assignments(topic)
            signals = {}
            for item in frame["items"]:
                key = item["id"]
                signals[key] = (assignments.get(key), {name: item[name] for name in INSTRUCTION_FIELDS if name in item})
            now = time.monotonic()
            history = self._event_instructions.setdefault(topic, deque())
            if not history or history[-1][2] != signals:
                history.append((seq, now, signals))
            while len(history) > 1 and history[1][1] <= now - CACHE_TTL:
                history.popleft()

    def _publish(self, current, deadlines, fresh=None, *, instructions=None):
        previous, self.cache = self.cache, current
        self.deadlines = deadlines
        if self.expiry:
            self.expiry.cancel()
        self.expiry = (asyncio.get_running_loop().call_at(min(deadlines.values()), self._expire)
                       if deadlines else None)
        for topic in previous.keys() | current.keys():
            updates = (instructions or {}).get(topic, ())
            if not updates and previous.get(topic) == current.get(topic):
                continue
            if topic not in current:
                self._event_instructions.pop(topic, None)
                emit_dev(self.service.bus, self.service.views, topic)
                continue

            value = current[topic][2]
            items = {item["id"]: item for item in value["items"]}
            if updates:
                prior = previous.get(topic, (None, None, {"items": []}))[2]
                old_signals = {item["id"]: {name: item[name] for name in INSTRUCTION_FIELDS if name in item}
                               for item in prior["items"]}
                for key in {key for key, _, _ in updates}:
                    items[key] = _with_instruction(items[key], old_signals.get(key, {}))

            last = None
            if fresh:
                preview = []
                for key, item in items.items():
                    at = _instant(item.get("instructed_at"))
                    if (at and item["state"] != "done" and key in fresh
                            and fresh[key] - FIRST_INSTRUCTION_WINDOW <= at.timestamp() <= self.jobs.clock()):
                        item = _with_instruction(item, {})
                    preview.append(item)
                if preview != list(items.values()):
                    last = payload(preview)
                    self._emit_frame(topic, last)
            for key, stamp, number in updates:
                items[key] = _with_instruction(items[key], {"instructed_at": stamp, "instruction_id": number})
                last = payload(list(items.values()))
                self._emit_frame(topic, last)
            if last != value:
                self._emit_frame(topic, value)

    def _expire(self):
        now = asyncio.get_running_loop().time()
        live = {key: until for key, until in self.deadlines.items() if until > now}
        current = {}
        for topic, (head, lead, value) in self.cache.items():
            items = [item for item in value["items"] if item["id"] in live]
            if items:
                current[topic] = (head, lead, payload(items))
        self._publish(current, live)

    def _expire_if_due(self):
        # 타이머 콜백보다 목록 요청이나 재구독이 먼저 실행될 수 있다.
        if self.expiry and self.expiry.when() <= asyncio.get_running_loop().time():
            self._expire()

    async def subscribed(self, stream):
        """소유자의 SSE 연결끼리만 조회를 공유한다. 내부 푸시 구독은 세지 않는다."""
        self.viewers += 1
        if self.viewers == 1:
            self._expire_if_due()
            self.stop = threading.Event()
            self.task = asyncio.create_task(self.run())
        try:
            async with aclosing(stream):
                async for chunk in stream:
                    yield chunk
        finally:
            self.viewers -= 1
            if not self.viewers:
                self.jobs.new_branches = None
                task, self.task = self.task, None
                # 이미 보낸 요청은 끝나더라도 작업 스레드가 다음 담당을 읽지 않게 한다.
                self.stop.set()
                self.stop = None
                task.cancel()
                await asyncio.gather(task, return_exceptions=True)

    def _allowed(self, topic, head, lead):
        reads = self.jobs.reads
        db = self.service.store.conn
        return (head and lead and head != lead and reads.head_profile() == head
                and self.jobs.lead_in(db, "local") == lead and reads._branch_topic(db, topic)
                and not self.service.head.mem.protected("topic." + topic)
                and not _customer_topic(self.service.store, topic) and reads.branch_allowed(topic, head, lead))

    def get(self, topic):
        self._expire_if_due()
        cached = self.cache.get(topic)
        if cached:
            head, lead, value = cached
            try:
                if not self._allowed(topic, head, lead):
                    return None
                # 감시 주기 사이에 지워진 갈래는 캐시에서도 즉시 제외한다.
                items = value["items"]
                ids = json.dumps([item["id"] for item in items])
                present = {row[0] for row in self.service.store.all(
                    """SELECT branch_id FROM studio_branches WHERE server_id='local'
                       AND topic_id=? AND head=? AND lead=? AND branch_id IN (SELECT value FROM json_each(?))""",
                    (topic, head, lead, ids))}
                if len(present) == len(items):
                    return value
                return payload([item for item in items if item["id"] in present])
            except Exception as exc:
                log.warning("하위 작업 권한 조회 실패: %s", type(exc).__name__)
        return None

    async def _rows(self):
        db = self.service.store.conn
        if not db.execute("SELECT 1 FROM studio_branches LIMIT 1").fetchone():
            return {}
        head, lead = self.jobs.reads.head_profile(), self.jobs.lead_in(db, "local")
        rows = await asyncio.to_thread(_registered, self.jobs, head, lead)
        return {topic: (head, lead, batch) for topic, batch in rows.items() if self._allowed(topic, head, lead)}

    def _refresh(self, rows, values, known, checked, *, latest=None):
        current, deadlines, instructions = {}, {}, {}
        retained, instruction_ids = {}, {}
        evidence = getattr(values, "evidence", {})
        histories = getattr(values, "instructions", {})
        now = asyncio.get_running_loop().time()
        for topic, (head, lead, batch) in (rows if latest is None else latest).items():
            items = []
            for key, row in batch.items():
                blocked = stale = False
                owners = []
                root = row.get("checkout", {}).get("root")
                for role in ("implementation", "verification"):
                    if not (session := row.get(role)):
                        continue
                    owner = (topic, head, lead, key, role, session, root)
                    owners.append(owner)
                    if owner in self._instruction_ids:
                        instruction_ids[owner] = self._instruction_ids[owner]
                    prior = self._snapshots.get(owner, (None, False))
                    snapshot = evidence.get((session, root)) if topic in rows else None
                    confirmed, delayed = _ordered_snapshot(prior, snapshot)
                    if confirmed != (None, False):
                        retained[owner] = confirmed
                    blocked |= confirmed[1]
                    stale |= delayed
                if topic not in rows:
                    continue
                reported = values.get(topic, {})
                item = None if stale or blocked else reported.get(key)
                old = known.get(key)
                if item and item["state"] != "done":
                    for owner in owners:
                        history = histories.get((topic, key, owner[-2]))
                        if not history:
                            continue
                        identified = instruction_ids.get(owner, frozenset())
                        new = _new_instructions(history, identified)
                        old_number = old.get("instruction_id") if old else None
                        number = item.get("instruction_id")
                        if (not new and number != old_number and number in identified and old_number in identified
                                and any(number == shown and direct for _, shown, direct in history)):
                            # 같은 담당의 과거 기록만 다시 도착하면 최신 확인 번호를 유지한다.
                            item = _with_instruction(item, {name: old[name] for name in INSTRUCTION_FIELDS if name in old})
                        if new:
                            instructions.setdefault(topic, []).extend((key, stamp, number) for stamp, number in new)
                        instruction_ids[owner] = identified.union(number for _, number, _ in history)
                if item is None and row["state"] == "closed":
                    item = old if old and old["state"] == "done" else public_item(key, row, {})
                until = checked + CACHE_TTL
                if (item is None and old and not blocked and row["state"] == "open"
                        and (stale or key not in reported)):
                    until = self.deadlines.get(key, 0)
                    item = old.copy()
                    if row.get("verification"):
                        item.pop("phase", None)
                if item and until > now:
                    deadlines[key] = until
                    items.append(item)
            if items:
                current[topic] = (head, lead, payload(items))
        self._snapshots = retained
        self._instruction_ids = instruction_ids
        return current, deadlines, instructions

    async def tick(self):
        self._expire_if_due()
        known = {item["id"]: item for _, _, data in self.cache.values() for item in data["items"]}
        loop = asyncio.get_running_loop()
        fresh = self.jobs.new_branches
        try:
            rows = await self._rows()
            for topic, _, _, key, role, session, root in self._snapshots:
                if topic in rows and (row := rows[topic][2].get(key)):
                    if row.get(role) != session or row["checkout"]["root"] != root:
                        known.pop(key, None)  # 바뀐 담당에게 이전 담당의 지시와 상태를 넘기지 않는다.
            self.jobs.new_branches = None if fresh is None else {}  # 첫 시도에 소진한다.
            checked = loop.time()
            values, latest = {}, None
            if rows and self.pending is None:
                self.pending = asyncio.create_task(asyncio.to_thread(
                    _poll, self.jobs.connector, {k: v[2] for k, v in rows.items()}, known, self.stop, self._snapshots))
                self.pending.add_done_callback(self._finished)
                try:
                    # 만료 타이머는 조회와 독립적이다. 이미 보낸 요청의 늦은 응답도
                    # 구독이 유지되면 받아 쓰고, 끊긴 뒤에도 끝날 때까지 중복 조회를 막는다.
                    values = await asyncio.shield(self.pending)
                    checked = loop.time()
                except Exception as exc:
                    log.debug("하위 작업 상태 조회 실패: %s", type(exc).__name__)
                # 지연 중 삭제·권한 변경을 확인한다. 바뀐 묶음에는 지난 응답을 쓰지 않는다.
                latest = await self._rows()
                rows = {k: v for k, v in latest.items() if rows.get(k) == v}
            current, deadlines, instructions = self._refresh(rows, values, known, checked, latest=latest)
            if fresh is None:
                self.jobs.new_branches = {}
        except Exception as exc:
            self.jobs.new_branches = None
            current, deadlines, instructions = {}, {}, {}
            log.debug("하위 작업 조회 실패: %s", type(exc).__name__)
        self._publish(current, deadlines, fresh, instructions=instructions)

    def _finished(self, task):
        self.pending = None
        if not task.cancelled():
            task.exception()  # 시간 제한 뒤의 실패도 회수한다

    async def run(self):
        while True:
            await self.tick()
            await asyncio.sleep(INTERVAL)
