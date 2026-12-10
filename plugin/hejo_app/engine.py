"""전달(delivery) 실행기: 사용자 메시지의 수신자마다 (주제, 직원) Hermes 세션에서 한 턴을 돌리고, 스트림 이벤트를
메시지·대기 항목·상태 이벤트로 바꾼다(계약 6·9·10·11절).

- 한 메시지의 두 전달은 **동시에**(서로 다른 asyncio 작업) 실행된다. 한 (주제, 직원) 세션은 한 번에 한 턴만 돌도록 잠근다.
- 모든 이벤트는 이 모듈이 이벤트 루프 스레드에서 방출한다. DB 읽기·쓰기와 방출은 `await` 없이 이어서 해
  다른 전달의 작업이 끼어들지 않는다. Hermes 호출(`HermesRunner`)은 동기 메서드를 `asyncio.to_thread`로 부른다.
"""

from __future__ import annotations

import asyncio
import json
import logging
from typing import Any, Awaitable, Callable

from . import context_attach, routing, settings as settings_mod
from .announce import Announcer
from .events import EventBus
from .ids import new_id
from .runner import HermesError, HermesRunner, HermesUnavailable, SessionRef, TurnRequest
from .store import Store
from .views import Views

log = logging.getLogger("hejo_app")


class Engine:
    def __init__(self, store: Store, bus: EventBus, views: Views, runner: HermesRunner, announcer: Announcer):
        self.store, self.bus, self.views, self.runner, self.announcer = store, bus, views, runner, announcer
        self._tasks: set[asyncio.Task] = set()
        self._locks: dict[str, asyncio.Lock] = {}

    # -- 작업 관리 ----------------------------------------------------------------------------------------------
    def _spawn(self, coro: Awaitable[Any]) -> asyncio.Task:
        task = asyncio.get_running_loop().create_task(coro)  # type: ignore[arg-type]
        self._tasks.add(task)
        task.add_done_callback(self._tasks.discard)
        return task

    async def idle(self) -> None:
        """진행 중인 모든 전달이 끝날 때까지 기다린다(시험용). 허락·질문 응답을 기다리는 전달이 있으면 끝나지 않는다."""
        while True:
            running = [t for t in self._tasks if not t.done()]  # 끝난 작업은 콜백이 집합에서 빼기 전일 수 있다
            if not running:
                return
            await asyncio.gather(*running, return_exceptions=True)

    async def shutdown(self) -> None:
        for task in list(self._tasks):
            task.cancel()
        await asyncio.gather(*list(self._tasks), return_exceptions=True)

    def _lock(self, topic_session_id: str) -> asyncio.Lock:
        return self._locks.setdefault(topic_session_id, asyncio.Lock())

    async def _call(self, fn: Callable[..., Any], *args: Any, **kwargs: Any) -> Any:
        """동기 `HermesRunner` 메서드를 스레드에서 부른다(어댑터가 자기 서버를 부르는 경우 루프 교착을 피한다)."""
        return await asyncio.to_thread(fn, *args, **kwargs)

    # -- 전송 직후 ----------------------------------------------------------------------------------------------
    def schedule_after_send(self, message_id: str, delivery_ids: list[str]) -> None:
        """전송 응답 직후: 사용자 `message.created`·`topic.updated` 방출, 전달들을 동시에 시작."""
        self._spawn(self._after_send(message_id, delivery_ids))

    async def _after_send(self, message_id: str, delivery_ids: list[str]) -> None:
        try:
            msg = self.store.one("SELECT * FROM messages WHERE id = ?", (message_id,))
            deliveries = [self.store.one("SELECT * FROM deliveries WHERE id = ?", (d,)) for d in delivery_ids]
            if msg is None or any(d is None for d in deliveries):
                return  # 그 사이 프로젝트가 지워짐(대기 중이 아닐 때만 가능하므로 사실상 일어나지 않음)
            self.bus.emit(
                "message.created",
                {"topic_id": msg["topic_id"], "message": self.views.message(msg), "deliveries": [self.views.delivery(d) for d in deliveries]},
            )
            self.announcer.topic(msg["topic_id"])
            for d in deliveries:
                self._spawn(self._run_delivery(d["id"]))
        except Exception:  # pragma: no cover - 방어
            log.exception("전송 후처리 실패")

    # -- 전달 실행 ----------------------------------------------------------------------------------------------
    async def _run_delivery(self, delivery_id: str) -> None:
        d = self.store.one("SELECT * FROM deliveries WHERE id = ?", (delivery_id,))
        if d is None:
            return
        async with self._lock(d["topic_session"]):
            d = self.store.one("SELECT * FROM deliveries WHERE id = ?", (delivery_id,))
            if d is None or d["state"] != "queued":
                return
            reply = self._mark_running(d)
            self.bus.emit("message.created", {"topic_id": d["topic_id"], "message": self.views.message(reply), "deliveries": []})
            self.announcer.agent(d["project_id"], d["recipient_profile"], d["topic_id"])
            self.announcer.topic(d["topic_id"])
            try:
                await self._execute(d, reply)
            except asyncio.CancelledError:
                self._finish(d["id"], message_state="cancelled", delivery_state="failed", error_code="interrupted",
                             error_message="플러그인이 종료되어 중단되었습니다.", text=None)
                raise
            except HermesUnavailable as exc:
                self._finish(d["id"], message_state="failed", delivery_state="failed", error_code="hermes_unavailable",
                             error_message=str(exc) or "Hermes에 연결할 수 없습니다.", text=None)
            except HermesError as exc:
                self._finish(d["id"], message_state="failed", delivery_state="failed", error_code="hermes_error",
                             error_message=str(exc) or "Hermes가 오류로 응답했습니다.", text=None)
            except Exception as exc:
                log.exception("전달 실행 중 예기치 못한 오류")
                self._finish(d["id"], message_state="failed", delivery_state="failed", error_code="hermes_error",
                             error_message=f"내부 오류: {type(exc).__name__}", text=None)

    def _mark_running(self, d: Any) -> Any:
        """전달을 `running`으로 바꾸고 직원 답 메시지(`streaming`, 본문 비어 있음)를 만든다(계약 10절)."""
        now = self.store.now_ts()
        reply_id = new_id("message")
        with self.store.txn():
            seq = int(self.store.scalar("SELECT COALESCE(MAX(seq), 0) + 1 FROM messages WHERE topic_id = ?", (d["topic_id"],)))
            self.store.run(
                "INSERT INTO messages(id, topic_id, seq, author_kind, author_profile, delivery_id, text, state, created_at) "
                "VALUES (?, ?, ?, 'agent', ?, ?, '', 'streaming', ?)",
                (reply_id, d["topic_id"], seq, d["recipient_profile"], d["id"], now),
            )
            self.store.run(
                "UPDATE deliveries SET state = 'running', started_at = ?, reply_message_id = ? WHERE id = ?",
                (now, reply_id, d["id"]),
            )
            self.store.run("UPDATE topics SET last_message_at = ? WHERE id = ?", (now, d["topic_id"]))
        return self.store.one("SELECT * FROM messages WHERE id = ?", (reply_id,))

    async def _execute(self, d: Any, reply: Any) -> None:
        topic_id, profile = d["topic_id"], d["recipient_profile"]
        user_msg = self.store.one("SELECT * FROM messages WHERE id = ?", (d["message_id"],))
        session = self.store.one("SELECT * FROM topic_sessions WHERE id = ?", (d["topic_session"],))
        topic = self.store.one("SELECT * FROM topics WHERE id = ?", (topic_id,))

        # 1) (주제, 직원) Hermes 세션: 저장된 id가 있으면 그것을 쓰고(영구 고정의 근거), 없을 때만 새로 연다.
        hermes_session_id = session["hermes_session_id"]
        if hermes_session_id is None:
            opened = await self._call(
                self.runner.open_session, profile, idempotency_key=session["id"], title=routing.flight_code(topic["flight_no"])
            )
            hermes_session_id = opened.hermes_session_id
            self.store.run("UPDATE topic_sessions SET hermes_session_id = ? WHERE id = ?", (hermes_session_id, session["id"]))
        ref = SessionRef(profile=profile, hermes_session_id=hermes_session_id)

        # 2) 맥락 붙이기와 설정 전달(다음 턴이 시작되기 전)
        plan = context_attach.plan_context(self.store, topic_id, profile, session["last_seen_seq"], user_msg["id"])
        wanted = settings_mod.runner_settings(self.store, topic_id, profile)
        if wanted.model is not None or wanted.reasoning is not None or wanted.yolo is not None:
            applied = await self._call(self.runner.apply_settings, ref, wanted)
            settings_mod.record_apply_result(self.store, topic_id, profile, applied)

        # 3) 턴
        request = TurnRequest(session=ref, delivery_id=d["id"], text=user_msg["text"], context_block=plan.block)
        chunks: list[str] = []
        index = 0
        stream = self.runner.run_turn(request)
        try:
            async for ev in stream:
                kind = ev.get("type")
                if kind == "delta":
                    text = str(ev.get("text", ""))
                    chunks.append(text)
                    self.store.run("UPDATE messages SET text = text || ? WHERE id = ?", (text, reply["id"]))
                    self.bus.emit(
                        "message.delta",
                        {"topic_id": topic_id, "message_id": reply["id"], "delivery_id": d["id"],
                         "author_profile": profile, "index": index, "text": text},
                    )
                    index += 1
                elif kind == "approval":
                    await self._on_approval(d, ref, ev)
                elif kind == "question":
                    self._on_question(d, ev)
                elif kind == "request_cancelled":
                    self._on_cancelled(d, ev)
                elif kind == "usage":
                    self._store_usage(session["id"], ev.get("used"), ev.get("limit"))
                elif kind == "completed":
                    self._on_completed(d, reply, ev, "".join(chunks), plan)
                    return
                # started 등은 직원 답 메시지가 이미 streaming이라 할 일이 없다.
        finally:
            aclose = getattr(stream, "aclose", None)  # 끝난 스트림은 바로 닫아 어댑터가 채널·자원을 정리하게 한다
            if aclose is not None:
                await aclose()
        raise HermesError("Hermes 스트림이 완료 이벤트 없이 끝났습니다.")

    # -- 허락·질문 ----------------------------------------------------------------------------------------------
    async def _on_approval(self, d: Any, ref: SessionRef, ev: dict[str, Any]) -> None:
        topic_id, profile = d["topic_id"], d["recipient_profile"]
        key = ev.get("pattern_key") or ev.get("tool_name")
        payload = {
            "tool_name": ev.get("tool_name"), "command": ev.get("command", ""), "description": ev.get("description", ""),
            "pattern_key": ev.get("pattern_key"), "offers": ev.get("offers") or ["once", "session", "always", "deny"],
        }
        granted = bool(key) and self.store.one("SELECT 1 FROM topic_grants WHERE topic_id = ? AND pattern_key = ?", (topic_id, key)) is not None
        pending_id = new_id("pending")
        now = self.store.now_ts()
        if granted:
            # 같은 주제에서 같은 종류를 이미 `allow_always_topic`으로 허락함 → 묻지 않고 자동 응답(한 주제 안의 다른 직원에게도 적용).
            self.store.run(
                "INSERT INTO pending(id, kind, project_id, topic_id, delivery_id, profile, hermes_request_id, payload, state, "
                "resolution, resolved_by, created_at, resolved_at) VALUES (?, 'approval', ?, ?, ?, ?, ?, ?, 'resolved', ?, 'auto', ?, ?)",
                (pending_id, d["project_id"], topic_id, d["id"], profile, ev.get("request_id"), json.dumps(payload),
                 json.dumps({"choice": "allow_once"}), now, now),
            )
            requested = self.views.pending_by_id(pending_id)
            requested["state"] = "pending"
            self.bus.emit("approval.requested", {"pending": requested})
            await self._call(self.runner.respond_approval, ref, str(ev.get("request_id")), "once")
            self.bus.emit(
                "approval.resolved",
                {"pending_id": pending_id, "topic_id": topic_id, "profile": profile, "delivery_id": d["id"],
                 "choice": "allow_once", "resolved_by": "auto", "resolved_at": now},
            )
            return
        self.store.run(
            "INSERT INTO pending(id, kind, project_id, topic_id, delivery_id, profile, hermes_request_id, payload, state, created_at) "
            "VALUES (?, 'approval', ?, ?, ?, ?, ?, ?, 'pending', ?)",
            (pending_id, d["project_id"], topic_id, d["id"], profile, ev.get("request_id"), json.dumps(payload), now),
        )
        self.bus.emit("approval.requested", {"pending": self.views.pending_by_id(pending_id)})
        self.announcer.agent(d["project_id"], profile, topic_id)
        self.announcer.topic(topic_id)

    def _on_question(self, d: Any, ev: dict[str, Any]) -> None:
        topic_id, profile = d["topic_id"], d["recipient_profile"]
        pending_id = new_id("pending")
        self.store.run(
            "INSERT INTO pending(id, kind, project_id, topic_id, delivery_id, profile, hermes_request_id, payload, state, created_at) "
            "VALUES (?, 'question', ?, ?, ?, ?, ?, ?, 'pending', ?)",
            (pending_id, d["project_id"], topic_id, d["id"], profile, ev.get("request_id"),
             json.dumps({"questions": ev.get("questions") or []}), self.store.now_ts()),
        )
        self.bus.emit("question.requested", {"pending": self.views.pending_by_id(pending_id)})
        self.announcer.agent(d["project_id"], profile, topic_id)
        self.announcer.topic(topic_id)

    def _on_cancelled(self, d: Any, ev: dict[str, Any]) -> None:
        """열린 요청이 응답 없이 닫힘(시간 초과·취소) → 대기 항목을 `timeout`으로 닫는다(허락은 `deny`, 질문은 모두 `null`)."""
        row = self.store.one(
            "SELECT * FROM pending WHERE delivery_id = ? AND hermes_request_id = ? AND state = 'pending'",
            (d["id"], str(ev.get("request_id"))),
        )
        if row is not None:
            self.resolve_timeout(row)
            self.announcer.agent(d["project_id"], d["recipient_profile"], d["topic_id"])
            self.announcer.topic(d["topic_id"])

    def resolve_timeout(self, row: Any) -> None:
        now = self.store.now_ts()
        payload = json.loads(row["payload"])
        if row["kind"] == "approval":
            resolution = {"choice": "deny"}
        else:
            resolution = {"answers": {q["qid"]: None for q in payload.get("questions", [])}}
        self.store.run(
            "UPDATE pending SET state = 'resolved', resolution = ?, resolved_by = 'timeout', resolved_at = ? WHERE id = ? AND state = 'pending'",
            (json.dumps(resolution), now, row["id"]),
        )
        self.emit_resolved(row["id"])

    def emit_resolved(self, pending_id: str) -> None:
        row = self.store.one("SELECT * FROM pending WHERE id = ?", (pending_id,))
        resolution = json.loads(row["resolution"])
        base = {"pending_id": row["id"], "topic_id": row["topic_id"], "profile": row["profile"], "delivery_id": row["delivery_id"]}
        if row["kind"] == "approval":
            self.bus.emit("approval.resolved", {**base, "choice": resolution["choice"], "resolved_by": row["resolved_by"], "resolved_at": row["resolved_at"]})
        else:
            self.bus.emit("question.resolved", {**base, "answers": resolution["answers"], "resolved_by": row["resolved_by"], "resolved_at": row["resolved_at"]})

    def _store_usage(self, session_id: str, used: Any, limit: Any) -> None:
        used = used if isinstance(used, int) and not isinstance(used, bool) else None
        limit = limit if isinstance(limit, int) and not isinstance(limit, bool) and limit > 0 else None
        if used is None and limit is None:
            return
        percent = round(used * 100 / limit) if used is not None and limit else None
        self.store.run(
            "UPDATE topic_sessions SET context_used = COALESCE(?, context_used), context_limit = COALESCE(?, context_limit), "
            "context_percent = COALESCE(?, context_percent), context_updated_at = ? WHERE id = ?",
            (used, limit, percent, self.store.now_ts(), session_id),
        )

    # -- 끝내기 -------------------------------------------------------------------------------------------------
    def _on_completed(self, d: Any, reply: Any, ev: dict[str, Any], accumulated: str, plan: context_attach.ContextPlan) -> None:
        usage = ev.get("usage") or {}
        self._store_usage(d["topic_session"], usage.get("used"), usage.get("limit"))
        status = ev.get("status")
        text = ev.get("text") or accumulated
        if status == "complete":
            self._finish(d["id"], message_state="completed", delivery_state="done", error_code=None, error_message=None, text=text, plan=plan)
        elif status == "interrupted":
            self._finish(d["id"], message_state="cancelled", delivery_state="failed", error_code="interrupted",
                         error_message="사용자가 중단했습니다.", text=text, plan=plan)
        else:
            self._finish(d["id"], message_state="failed", delivery_state="failed", error_code="hermes_error",
                         error_message=ev.get("error") or "Hermes가 오류로 턴을 끝냈습니다.", text=text, plan=plan)

    def _finish(
        self,
        delivery_id: str,
        *,
        message_state: str,
        delivery_state: str,
        error_code: str | None,
        error_message: str | None,
        text: str | None,
        plan: context_attach.ContextPlan | None = None,
    ) -> None:
        """전달을 끝낸다: 직원 답 메시지와 전달을 닫고 `message.completed` → `agent.status` → `topic.updated`를 낸다."""
        d = self.store.one("SELECT * FROM deliveries WHERE id = ?", (delivery_id,))
        if d is None or d["state"] in ("done", "failed"):
            return
        # 응답 없이 남은 대기 항목은 닫는다(끝난 턴에 열린 요청이 있을 수 없다).
        for row in self.store.all("SELECT * FROM pending WHERE delivery_id = ? AND state = 'pending'", (delivery_id,)):
            self.resolve_timeout(row)
        reply = self.store.one("SELECT * FROM messages WHERE id = ?", (d["reply_message_id"],))
        session = self.store.one("SELECT * FROM topic_sessions WHERE id = ?", (d["topic_session"],))
        now = self.store.now_ts()
        with self.store.txn():
            ordinal = self.store.next_ord()
            final_text = reply["text"] if text is None else text
            self.store.run(
                "UPDATE messages SET text = ?, state = ?, error_code = ?, error_message = ?, completed_at = ?, completed_ord = ? WHERE id = ?",
                (final_text, message_state, error_code, error_message, now, ordinal, reply["id"]),
            )
            self.store.run(
                "UPDATE deliveries SET state = ?, error_code = ?, error_message = ?, finished_at = ?, finished_ord = ? WHERE id = ?",
                (delivery_state, error_code, error_message, now, ordinal, delivery_id),
            )
            self.store.run("UPDATE topics SET last_message_at = ? WHERE id = ?", (now, d["topic_id"]))
            if plan is not None:  # Hermes 턴이 실제로 돌았을 때만 이 세션이 본 범위를 올린다
                seen = context_attach.next_last_seen_seq(
                    self.store, d["topic_id"], d["recipient_profile"], session["last_seen_seq"], d["message_id"], reply["seq"], plan
                )
                self.store.run("UPDATE topic_sessions SET last_seen_seq = ? WHERE id = ?", (seen, session["id"]))
        session = self.store.one("SELECT * FROM topic_sessions WHERE id = ?", (d["topic_session"],))
        context = None
        if session["context_used"] is not None or session["context_limit"] is not None:
            context = {"used": session["context_used"], "limit": session["context_limit"]}
        self.bus.emit(
            "message.completed",
            {"topic_id": d["topic_id"], "message": self.views.message_by_id(reply["id"]),
             "delivery": self.views.delivery_by_id(delivery_id), "context": context},
        )
        self.announcer.agent(d["project_id"], d["recipient_profile"], d["topic_id"])
        self.announcer.topic(d["topic_id"])

    # -- 복구 ---------------------------------------------------------------------------------------------------
    def recover(self) -> None:
        """플러그인이 다시 시작될 때: 이전 실행에서 끝나지 못한 전달·대기 항목을 닫는다(`interrupted`·`timeout`).

        Hermes 쪽 턴과의 연결은 끊겼으므로 이어 갈 수 없다. 조용히 두지 않고 상태와 이벤트로 드러낸다.
        """
        stale = self.store.all("SELECT * FROM deliveries WHERE state IN ('queued','running')")
        for row in self.store.all("SELECT * FROM pending WHERE state = 'pending'"):
            self.resolve_timeout(row)
        topics: set[str] = set()
        agents: set[tuple[str, str]] = set()
        for d in stale:
            topics.add(d["topic_id"])
            agents.add((d["project_id"], d["recipient_profile"]))
            if d["reply_message_id"] is None:
                self._mark_running(d)
            self._finish(d["id"], message_state="cancelled", delivery_state="failed", error_code="interrupted",
                         error_message="플러그인이 다시 시작되어 중단되었습니다.", text=None)
        for project_id, profile in agents:
            self.announcer.agent(project_id, profile, None)
        for topic_id in topics:
            self.announcer.topic(topic_id)
