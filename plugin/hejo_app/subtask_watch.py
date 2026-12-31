"""직할 갈래의 현재 묶음만 메모리에 둔다. 요청과 이벤트 재생은 Paseo에 접속하지 않는다."""

from __future__ import annotations

import asyncio
import json
import logging
import threading
import time
from contextlib import aclosing, nullcontext

from .dev_announce import emit_dev
from .format_guide import _customer_topic
from .studio.development.policy import is_hub_owner
from .studio.development.subtasks import _instant, latest_batch, observe, payload, public_item

INTERVAL = 2.0
TIMEOUT = 4.0
# 재접속 횟수와 실패 주기에 따라 옛 상태의 수명이 달라지지 않도록
# 각 갈래의 마지막 확인부터 구독 중과 연결이 끊긴 동안 같은 상한을 쓴다.
CACHE_TTL = 30.0
FIRST_INSTRUCTION_WINDOW = 600
log = logging.getLogger(__name__)


def _poll(port, topics, previous, stop=None):
    """조회 중 DB 잠금을 잡지 않는다. 담당·폴더 쌍당 한 번만 읽는다."""
    seen, result = {}, {}
    deadline = time.monotonic() + TIMEOUT
    if stop and stop.is_set():
        return {}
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
                        seen[session, root] = observe(port, session, root)
                    values[session] = seen[session, root]
                if item := public_item(key, row, values, old):
                    items[key] = item
    return result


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

    return render


class SubtaskWatch:
    def __init__(self, service):
        self.service = service
        self.jobs = service.studio_jobs
        self.jobs.new_branches = None
        self.cache = {}
        self.pending = None
        self.deadlines = {}
        self.viewers = 0
        self.task = None
        self.expiry = None
        self.stop = None

    def _publish(self, current, deadlines, fresh=None):
        previous, self.cache = self.cache, current
        self.deadlines = deadlines
        if self.expiry:
            self.expiry.cancel()
        self.expiry = (asyncio.get_running_loop().call_at(min(deadlines.values()), self._expire)
                       if deadlines else None)
        for topic in previous.keys() | current.keys():
            if previous.get(topic) != current.get(topic):
                if fresh and topic in current:
                    value = current[topic][2]
                    items = [dict(i) for i in value["items"]]
                    for item in items:
                        at = _instant(item.get("instructed_at"))
                        if (at and item["state"] != "done" and item["id"] in fresh
                                and fresh[item["id"]] - FIRST_INSTRUCTION_WINDOW <= at.timestamp() <= self.jobs.clock()):
                            del item["instructed_at"]
                    if items != value["items"]:
                        # 실시간 전송 때 권한을 통과한 같은 목록에만 적용한다. HTTP와 재생은 항상 최신값이다.
                        def preview(view, expected=value, first=payload(items)):
                            return dict(view, subtasks=first) if view.get("subtasks") is expected else view
                        emit_dev(self.service.bus, self.service.views, topic, live_topic=preview)
                emit_dev(self.service.bus, self.service.views, topic)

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

    def _refresh(self, rows, values, known, checked):
        current, deadlines = {}, {}
        now = asyncio.get_running_loop().time()
        for topic, (head, lead, batch) in rows.items():
            items = []
            for key, row in batch.items():
                item = values.get(topic, {}).get(key)
                old = known.get(key)
                if item is None and row["state"] == "closed":
                    item = old if old and old["state"] == "done" else public_item(key, row, {})
                until = checked + CACHE_TTL
                if item is None and old and row["state"] == "open":
                    until = self.deadlines.get(key, 0)
                    item = old.copy()
                    if row.get("verification"):
                        item.pop("phase", None)
                if item and until > now:
                    deadlines[key] = until
                    items.append(item)
            if items:
                current[topic] = (head, lead, payload(items))
        return current, deadlines

    async def tick(self):
        self._expire_if_due()
        known = {item["id"]: item for _, _, data in self.cache.values() for item in data["items"]}
        loop = asyncio.get_running_loop()
        fresh = self.jobs.new_branches
        try:
            rows = await self._rows()
            self.jobs.new_branches = None if fresh is None else {}  # 첫 시도에 소진한다.
            checked = loop.time()
            values = {}
            if rows and self.pending is None:
                self.pending = asyncio.create_task(asyncio.to_thread(
                    _poll, self.jobs.connector, {k: v[2] for k, v in rows.items()}, known, self.stop))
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
            current, deadlines = self._refresh(rows, values, known, checked)
            if fresh is None:
                self.jobs.new_branches = {}
        except Exception as exc:
            self.jobs.new_branches = None
            current, deadlines = {}, {}
            log.debug("하위 작업 조회 실패: %s", type(exc).__name__)
        self._publish(current, deadlines, fresh)

    def _finished(self, task):
        self.pending = None
        if not task.cancelled():
            task.exception()  # 시간 제한 뒤의 실패도 회수한다

    async def run(self):
        while True:
            await self.tick()
            await asyncio.sleep(INTERVAL)
