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
import sqlite3
import threading
from collections import Counter
from dataclasses import dataclass, field, replace
from datetime import datetime, timedelta, timezone
from pathlib import Path
from typing import Any, Awaitable, Callable

from . import agent_grants, attachments, context_attach, document_guide, finance_guide, finance_space, follow_up, format_guide, ratings, routing, secret as secret_mod, settings as settings_mod, topic_groups, topic_title, voice_guide
from .artifacts import files as artifact_files, guide as artifact_guide, intake
from .artifacts.files import FileBlob, FileRejected
from .artifacts.repo import ArtifactRepo
from . import choice_cards, dev_announce
from .announce import Announcer
from .clock import format_ts
from .activity_display import display_fields
from .constants import ACTIVITIES_MAX, FOLLOW_UP_WATCH_HOURS, is_browser_tool
from .events import EventBus
from .ids import PREFIXES, new_id
from .runner import (
    AgentConfigSnapshot, AppliedItem, AppliedSettings, AutoTurn, HermesError, HermesRunner, HermesUnavailable,
    ModelRef, NotSubmitted, RunnerAttachment, RunnerSettings, SessionRef, SteerRef, TurnRequest,
)
from .store import Store
from .views import Views, topic_grant_offered

log = logging.getLogger("hejo_app")

Photo = tuple[bytes, Callable[[], bool]]  # 답에 붙일 사진과, 저장한 뒤에도 남겨도 되는지 다시 보는 확인 함수
SEARCH_PHOTO_TIMEOUT = 3.0
# `meta` 키 머리(뒤는 `topic_sessions.id`). 값 {"n": Hermes 세션을 바꾼 횟수, "intro": 첫 안내를 다시 실을지, "since": 바꾼 때의 마지막 글 순번}
_ROTATED = "session_rotated."
# 끼워 넣기는 전달 번호로 접수 여부를 다시 물을 수 없다. 발송 직전부터 전달을 닫을 때까지만 접수 확인을 남긴다.
_STEER_RECEIPT = "steer_receipt."
STOPPED_BY_USER = "사용자가 중단했습니다."
STOPPED_ON_SCREEN = "Hermes에 연결되지 않아 화면에서만 멈췄습니다."
CLOSED_AT_START = "플러그인이 다시 시작되어 중단되었습니다."
# 정해진 글(`Engine.say`)의 전달을 뺀다. Hermes 차례가 아니므로 후속 답의 기준이 될 수 없다
_HERMES_TURN = f"COALESCE(head_wake, '') NOT GLOB '{PREFIXES['note']}*'"


class _WakeScopeChanged(HermesError):
    """접수 전에 관리 범위가 바뀌어 준비한 알림을 보낼 수 없다."""


def _turn_tokens(value: Any) -> int | None:
    """완료 이벤트의 `tokens`: 0 이상의 정수만 받고 나머지는 모름(`None`)으로 본다."""
    return value if isinstance(value, int) and not isinstance(value, bool) and value >= 0 else None


def moved_replies(store: Store, message_id: str) -> list[dict[str, Any]]:
    """이 사용자 글을 끼워 넣어 글 아래로 옮긴 답들의 `{message_id, seq}`(`seq` 오름차순, 계약 6절 `moved`). 없으면 빈 목록."""
    rows = store.all(
        "SELECT r.id, r.seq FROM messages u JOIN messages r ON r.topic_id = u.topic_id AND r.seq > u.seq WHERE u.id = ? "
        "AND r.id IN (SELECT reply_message_id FROM deliveries WHERE message_id = u.id AND steer_of IS NOT NULL) ORDER BY r.seq",
        (message_id,))
    return [{"message_id": r["id"], "seq": r["seq"]} for r in rows]


def _is_card_button(store: Store, message: Any) -> bool:
    """고객 주제에서 사장이 직접 보낸 글이 그 앞의 마지막으로 가져온 카드의 버튼 글자인가(계약 9.3절 **카드 버튼의 글자**).
    헤드가 넘긴 글은 아니다: 헤드의 말이 고객 답장 승인이 되면 안 된다."""
    if message["author_kind"] != "user" or message["head_route"] or not format_guide._customer_topic(store, message["topic_id"]):
        return False
    card = store.scalar("SELECT card FROM messages WHERE topic_id = ? AND seq < ? AND hermes_message_uid IS NOT NULL ORDER BY seq DESC LIMIT 1",
                        (message["topic_id"], message["seq"]))
    board = json.loads(card) if card else None
    buttons = board.get("next") if isinstance(board, dict) else None
    return isinstance(buttons, list) and message["text"].strip() in buttons


@dataclass
class _ActivityState:
    """한 전달의 활동 대응: Hermes 키(tool_id, `gen:<name>`) → 활동 id, 열린 생각 구간의 활동 id."""

    keys: dict[str, str] = field(default_factory=dict)
    thinking: str | None = None


@dataclass
class _ReplyStream:
    """한 전달의 답 조각 상태: 다음 `message.delta`의 `index`, 내보낸 조각들, 제목 표식 보류(안내를 붙인 전달에만, 9.5절).

    `mark`는 '이 전달을 시작할 때 제목 안내를 붙였는가'이고 실행 중에만 메모리에 있다(저장하지 않는다). `whole`이면 다시 시작한 뒤
    이어 듣는 답이다: 꺼진 사이의 조각이 빠져 있으므로 조각을 내지 않고 끝난 글로 한 번에 바꾼다."""

    topic_id: str
    reply_id: str
    index: int = 0
    chunks: list[str] = field(default_factory=list)
    mark: topic_title.MarkStream | None = None
    whole: bool = False
    admission_id: str | None = None
    split: bool = True
    preludes: list[dict[str, Any]] = field(default_factory=list)
    next_chunk: int = 0
    interim: str = ""
    split_pending: bool = False
    activity_boundary: int = 0
    first_visible: str | None = None
    follow_input_id: str | None = None

    def seal(self) -> dict[str, Any] | None:
        """새 도구 앞의 공개된 글만 닫는다. 본문 조각이 없는 모델에서는 interim을 쓴다."""
        if self.whole or not self.split:
            return None
        raw = "".join(self.chunks[self.next_chunk:])
        in_text = bool(raw.strip())
        text = raw if in_text else self.interim
        self.interim = ""
        if not text.strip():
            return None
        if "```" in text or "~~~" in text:
            self.split = False
            return None
        if follow_up.is_silence(text):
            return None
        if in_text:
            self.next_chunk = len(self.chunks)
        part = {"index": len(self.preludes), "text": text, "in_text": in_text}
        self.preludes.append(part)
        return part


@dataclass(frozen=True)
class _Unfit:
    """개발팀장의 Hermes 세션을 다시 쓰지 않는 까닭(`Engine._withdrawn`)."""

    lost: int     # 건넨 기억 가운데 거둔 것의 수
    merged: bool  # 헤드와 겸하던 때 들어간 헤드에게만 주는 글이 있는가


class Engine:
    def __init__(self, store: Store, bus: EventBus, views: Views, runner: HermesRunner, announcer: Announcer,
                 get_agent_config: Callable[[str], AgentConfigSnapshot]):
        from .device import DeviceBroker
        self.devices = DeviceBroker()
        self.store, self.bus, self.views, self.runner, self.announcer = store, bus, views, runner, announcer
        self.get_agent_config = get_agent_config
        self._tasks: set[asyncio.Task] = set()
        self._locks: dict[str, asyncio.Lock] = {}
        self._live: dict[str, asyncio.Event] = {}  # 전달 id → Hermes 턴이 시작되어 끼워 넣을 수 있게 됨(또는 끝남)
        self._steer_pending: dict[str, asyncio.Event] = {}  # 만들어졌지만 아직 Hermes에 끼워 넣지 않은 steer 전달
        self._steer_accepted: set[str] = set()  # 기록 쓰기에 실패해도 접수 응답과 미발송을 구별한다.
        self._interrupting: set[str] = set()  # Hermes에 중단을 보내는 중인 전달(스트림의 `interrupted` 완료가 먼저 와도 중단으로 닫는다)
        self._answering: Counter[str] = Counter()  # 전달 id → Hermes에 보내는 중인 허락·질문 답의 수(`deliver_answer`). 0이면 키가 없다
        self._head_waits: set[str] = set()  # 끝났지만 보내는 중인 답이 있어 헤드에 아직 알리지 않은 전달
        self._acts: dict[str, _ActivityState] = {}
        self._plans: dict[str, context_attach.ContextPlan] = {}
        self._streams: dict[str, _ReplyStream] = {}
        self._follow_inputs: dict[str, str] = {}  # 본문이 오기 전에 취소한 자동 차례도 식별한다.
        self.daily_task: asyncio.Task | None = None
        self.head = None  # `head.Head`(runtime이 넣는다). 없으면 헤드 기억 주입·정리 알림이 없다
        self.lead = None  # `studio.development.lead_reads.LeadReads`(runtime이 넣는다). 개발팀장에게 건넨 기억을 거뒀는지 묻는다
        self.artifacts: ArtifactRepo | None = None  # runtime이 넣는다. 없으면 안내·저장이 없다
        self.secret_toolsets: Callable[[str], list[str]] | None = None  # `HermesAdmin.secret_toolsets`(runtime이 넣는다). 없으면 시크릿 글을 보내지 않는다
        # 연결 스레드에서 온 자동 차례를 넘길 웹 루프. 아직 모르면 `_auto_waiting`에 모았다가 `bind_loop`에서 시작한다
        self._auto_lock = threading.Lock()
        self._loop: asyncio.AbstractEventLoop | None = None
        self._auto_waiting: list[AutoTurn] = []
        self._unfinished: list[str] = []  # 이전 실행에서 끝나지 못해 이어 들을 전달(`recover`가 담고 `bind_loop`가 시작한다)
        self._start_ord = self._last_ord()  # 이 프로세스가 시작할 때까지 끝난 전달의 순서값(`_worth_filling`)
        self._stopped = False

    def start_daily(self) -> None:
        if self.daily_task is None or self.daily_task.done():
            self.daily_task = asyncio.create_task(self._daily_loop())

    async def _daily_loop(self) -> None:
        while True:
            try:
                await self.tick_daily()
            except Exception as exc:
                log.warning("매일 예약 확인 실패: %s", type(exc).__name__)
            self._maintain()
            await asyncio.sleep(15)

    def _maintain(self) -> None:
        """예약과 무관하게 금고 기록과 휴지통을 각각 정리한다."""
        try:
            self.store.expire_vault_history()
        except Exception as exc:
            log.warning("금고 기록 정리 실패: %s", type(exc).__name__)
        try:
            if self.artifacts is not None:
                self.artifacts.purge()
        except Exception as exc:
            log.warning("지운 아티팩트 정리 실패: %s", type(exc).__name__)

    # -- 작업 관리 ----------------------------------------------------------------------------------------------
    def _spawn(self, coro: Awaitable[Any]) -> asyncio.Task:
        task = asyncio.get_running_loop().create_task(coro)  # type: ignore[arg-type]
        self._tasks.add(task)
        task.add_done_callback(self._tasks.discard)
        return task

    async def idle(self) -> None:
        """진행 중인 모든 전달이 끝날 때까지 기다린다(시험용). 허락·질문 응답을 기다리는 전달이 있으면 끝나지 않는다."""
        await asyncio.sleep(0)  # 연결 스레드가 방금 넘긴 자동 차례가 작업이 되게 한다
        while True:
            running = [t for t in self._tasks if not t.done()]  # 끝난 작업은 콜백이 집합에서 빼기 전일 수 있다
            if not running:
                return
            await asyncio.gather(*running, return_exceptions=True)

    async def shutdown(self) -> None:
        """작업을 모두 멈춘다. 끝나지 않은 전달은 저장된 그대로 두고 다음 시작의 `recover`가 잇는다."""
        with self._auto_lock:
            self._stopped = True  # 이 뒤에 온 자동 차례는 받지 않는다(전달 행이 남지 않게)
            self._auto_waiting.clear()
            self._unfinished.clear()
        if self.daily_task is not None:
            self.daily_task.cancel()
            await asyncio.gather(self.daily_task, return_exceptions=True)
            self.daily_task = None
        for task in list(self._tasks):
            task.cancel()
        await asyncio.gather(*list(self._tasks), return_exceptions=True)

    def _lock(self, topic_session_id: str) -> asyncio.Lock:
        return self._locks.setdefault(topic_session_id, asyncio.Lock())

    async def _call(self, fn: Callable[..., Any], *args: Any, **kwargs: Any) -> Any:
        """동기 `HermesRunner` 메서드를 스레드에서 부른다(어댑터가 자기 서버를 부르는 경우 루프 교착을 피한다)."""
        return await asyncio.to_thread(fn, *args, **kwargs)

    # -- 전송 직후 ----------------------------------------------------------------------------------------------
    def schedule_after_send(self, message_id: str, delivery_ids: list[str], client_message_id: str | None = None) -> None:
        """전송 응답 직후: 사용자 `message.created`·`topic.updated` 방출, 전달들을 동시에 시작.
        `client_message_id`는 그 전송 요청이 보낸 값이고 사용자 `message.created`에만 실린다."""
        if self.head is not None:
            self.head.input_saved(message_id)
        # 여기서(저장과 같은 차례에) 읽어 둔다: 이벤트를 낼 때 읽으면 그 사이 끼워 넣은 다음 글이 답을 또 옮겨 응답과 달라질 수 있다
        extra: dict[str, Any] = {}
        if client_message_id is not None:
            extra["client_message_id"] = client_message_id
        moved = moved_replies(self.store, message_id)
        if moved:
            extra["moved"] = moved
        for delivery_id in delivery_ids:  # await 없이 이어서 표시해야 그 사이에 앞 전달이 끝나도 어긋나지 않는다
            row = self.store.one("SELECT state, steer_of FROM deliveries WHERE id = ?", (delivery_id,))
            if row is not None and row["steer_of"] and row["state"] == "running":
                self._steer_pending[delivery_id] = asyncio.Event()
        self._spawn(self._after_send(message_id, delivery_ids, extra))

    def schedule_retry(self, delivery_id: str) -> None:
        """다시 시도한 전달: 사용자 메시지 이벤트 없이 상태만 알리고 `queue` 규칙대로(잠금 순서) 시작한다."""
        d = self.store.one("SELECT * FROM deliveries WHERE id = ?", (delivery_id,))
        self.announcer.agent(d["project_id"], d["recipient_profile"], d["topic_id"])
        self.announcer.topic(d["topic_id"])
        self._spawn(self._run_delivery(delivery_id))

    def session_lock(self, topic_session_id: str) -> asyncio.Lock:
        return self._lock(topic_session_id)

    async def _after_send(self, message_id: str, delivery_ids: list[str], extra: dict[str, Any]) -> None:
        """`extra`는 사용자 `message.created`에 더할 선택 키(`client_message_id`·`moved`)다."""
        try:
            msg = self.store.one("SELECT * FROM messages WHERE id = ?", (message_id,))
            deliveries = [self.store.one("SELECT * FROM deliveries WHERE id = ?", (d,)) for d in delivery_ids]
            if msg is None or any(d is None for d in deliveries):
                return  # 그 사이 프로젝트가 지워짐(대기 중이 아닐 때만 가능하므로 사실상 일어나지 않음)
            self.bus.emit(
                "message.created",
                {"topic_id": msg["topic_id"], "message": self.views.message(msg),
                 "deliveries": [self.views.delivery(d) for d in deliveries], **extra},
            )
            topic = self.store.one("SELECT project_id FROM topics WHERE id = ?", (msg["topic_id"],))
            if topic is not None:  # 사용자 메시지로 고객 카드 대기가 풀리면 그 작성자의 agent.status가 먼저(11.4절 2항)
                self.announcer.recorded_holding(topic["project_id"], msg["topic_id"])
            if not self.announcer.topic(msg["topic_id"]) and any(d["choice_card_id"] for d in deliveries):
                dev_announce.emit_dev(self.bus, self.views, msg["topic_id"])
            for d in deliveries:
                if d["id"] in self._steer_pending:
                    self._spawn(self._run_steer(d["id"]))
                else:
                    self._spawn(self._run_delivery(d["id"]))
        except Exception:  # pragma: no cover - 방어
            log.exception("전송 후처리 실패")

    # -- 전달 실행 ----------------------------------------------------------------------------------------------
    def _settle_steer(self, delivery_id: str) -> None:
        pending = self._steer_pending.pop(delivery_id, None)
        if pending:
            pending.set()

    async def _wait_for_corrections(self, waiting: Any) -> None:
        """앞 답은 끝났어도 거절 응답이 오는 중일 수 있다. 첨부 준비가 다른 사람 글을 막지는 않는다."""
        if not self._steer_pending or format_guide._customer_topic(self.store, waiting["topic_id"]):
            return
        direct = not waiting["head_relay"] and not waiting["head_wake"] and self.store.scalar(
            "SELECT written_by FROM messages WHERE id=?", (waiting["message_id"],)) == "user"
        rows = self.store.all(
            "SELECT d.id FROM deliveries d JOIN messages m ON m.id=d.message_id "
            "JOIN deliveries p ON p.id=d.steer_of WHERE d.topic_session=? AND d.state='running' "
            "AND p.state IN ('done','failed') AND m.written_by='user' AND (NOT ? OR m.attachment_ids IS NULL)",
            (waiting["topic_session"], direct))
        # 짧은 거절은 앞 글과 합친다. 응답이 멎어도 송신 자체를 취소하거나 재전송하지 않는다.
        # 자동 글이 잠금을 먼저 잡았어도 새 사용자 글을 다시 고른다.
        loop = asyncio.get_running_loop()
        deadline = loop.time() + 1
        for row in rows:
            pending = self._steer_pending.get(row["id"])
            while pending and not pending.is_set():
                try:
                    await asyncio.wait_for(pending.wait(), max(0, deadline - loop.time()))
                except asyncio.TimeoutError:
                    if direct or self._next_group(waiting)[0]["id"] != waiting["id"]:
                        return
                    deadline = loop.time() + 1

    def _next_group(self, waiting: Any) -> list[Any]:
        """세션 잠금을 얻은 뒤 직접 쓴 글부터 고른다. 다른 수신자·특수 맥락을 건너뛰어 합치지 않는다."""
        if format_guide._customer_topic(self.store, waiting["topic_id"]):
            return [waiting]
        rows = self.store.all(
            "SELECT d.*, m.text, m.recipients, m.attachment_ids, m.voice, m.finance_context, a.message_id AS artifact "
            "FROM deliveries d JOIN messages m ON m.id=d.message_id LEFT JOIN artifact_requests a ON a.message_id=m.id "
            "WHERE d.topic_session=? AND d.state='queued' AND d.head_relay IS NULL AND d.head_wake IS NULL "
            "AND d.follow_up_of IS NULL AND m.author_kind='user' AND m.written_by='user' "
            "AND m.head_route IS NULL AND m.head_brief IS NULL ORDER BY d.seq", (waiting["topic_session"],))
        group = []
        for row in rows:
            if (row["recipients"] != rows[0]["recipients"] or row["choice_card_id"] or row["attachment_ids"]
                    or row["voice"] or row["finance_context"] or row["artifact"]
                    or self.is_control(row["topic_id"], row["recipient_profile"], row["text"], json.loads(row["recipients"]))):
                break
            group.append(row)
        return group or rows[:1] or [waiting]

    async def _run_delivery(self, delivery_id: str, resumed: bool = False) -> None:
        """줄 선 전달을 시작한다. `resumed`면 이전 실행이 끝내지 못한 전달이고, 이미 돌고 있었으면 그 답 말풍선을 그대로 쓴다."""
        d = self.store.one("SELECT * FROM deliveries WHERE id = ?", (delivery_id,))
        if d is None:
            return
        async with self._lock(d["topic_session"]):
            if d["state"] == "queued":
                await self._wait_for_corrections(d)
            d = self.store.one("SELECT * FROM deliveries WHERE id = ?", (delivery_id,))
            if d is None or d["state"] not in (("queued", "running") if resumed else ("queued",)):
                return
            if d["state"] == "queued":
                group = self._next_group(d)
                if not any(row["id"] == delivery_id for row in group):
                    self._spawn(self._run_delivery(delivery_id, resumed=resumed))
                d = group[-1]
                reply = self._open_reply(d, batch=group[:-1])
                resumed = False  # 보내기 전이어서 이어 들을 접수가 없다
            else:
                if d["steer_of"]:
                    return  # 재시작 때 함께 잡힌 다른 작업이 이미 묶었다
                reply = self.store.one("SELECT * FROM messages WHERE id = ?", (d["reply_message_id"],))
            self._live_event(d["id"])
            await self._closing(d["id"], self._execute(d, reply, resumed))

    async def _closing(self, delivery_id: str, work: Awaitable[None]) -> None:
        """턴 하나(`work`)를 돌린다. 완료 이벤트 없이 끝나면 그 이유로 전달을 닫아 `running`으로 남지 않게 한다.
        작업이 취소되면(플러그인이 꺼짐) 아무것도 적지 않는다. 다음 시작이 같은 전달 번호로 이어 듣는다."""
        asyncio.current_task().set_name(delivery_id)  # 중단이 이 전달의 작업을 찾는 이름(`_interrupt_session`)
        try:
            await work
        except HermesUnavailable as exc:
            self._finish(delivery_id, message_state="failed", delivery_state="failed", error_code="hermes_unavailable",
                         error_message=str(exc) or "Hermes에 연결할 수 없습니다.", text=None)
        except HermesError as exc:
            self._finish(delivery_id, message_state="failed", delivery_state="failed", error_code="hermes_error",
                         error_message=str(exc) or "Hermes가 오류로 응답했습니다.", text=None,
                         release_wake=isinstance(exc, _WakeScopeChanged))
        except Exception as exc:
            log.exception("전달 실행 중 예기치 못한 오류")
            self._finish(delivery_id, message_state="failed", delivery_state="failed", error_code="hermes_error",
                         error_message=f"내부 오류: {type(exc).__name__}", text=None)

    def _open_reply(self, d: Any, at: str | None = None, *, batch=()) -> Any:
        """직원 답 메시지를 만들고 `message.created` → `agent.status` → `topic.updated`를 낸다(계약 11.4절 3·13번)."""
        with self.store.txn():
            reply = self._mark_running(d, at)
            for member in batch:
                self.store.run(
                    "UPDATE deliveries SET state='running', started_at=?, reply_message_id=?, steer_of=? WHERE id=?",
                    (reply["created_at"], reply["id"], d["id"], member["id"]))
        if batch:  # _next_group이 직접 쓴 글만 전달 순서대로 골랐다.
            self.devices.inherit_batch(d["id"], d["topic_id"], d["recipient_profile"], [m["id"] for m in batch])
        for member in batch:
            self.devices.cancel(member["id"])
        self.bus.emit("message.created", {"topic_id": d["topic_id"], "message": self.views.message(reply), "deliveries": []})
        self.announcer.agent(d["project_id"], d["recipient_profile"], d["topic_id"])
        self.announcer.topic(d["topic_id"])
        return reply


    def say(self, delivery_id: str, text: str) -> None:
        """정해진 글(계약 6절 **먼저 말 걸기**)을 그 직원의 답으로 남기고 전달을 닫는다. Hermes와 세션 잠금을 쓰지 않는다. 루프 안에서 부른다."""
        self._open_reply(self.store.one("SELECT * FROM deliveries WHERE id = ?", (delivery_id,)))
        self._finish(delivery_id, message_state="completed", delivery_state="done", error_code=None, error_message=None, text=text)

    def _mark_running(self, d: Any, at: str | None = None) -> Any:
        """전달을 `running`으로 바꾸고 직원 답 메시지(`streaming`, 본문 비어 있음)를 만든다(계약 10절).
        후속 전달은 차례가 시작될 때 이미 `running`이므로 `started_at`을 그대로 둔다. `at`은 놓친 답이 Hermes에서 끝난 시각이다.
        끼워 넣지 못해 줄 섰던 글은 여기서 앞 답과의 연결(`steer_of`)을 지우고 자기 차례가 된다."""
        now = at or self.store.now_ts()
        reply_id = new_id("message")
        # 음성으로 보낸 글의 답에는 `route`만 옮긴다. 보고·깨우기 전달은 그 글의 답이 아니고(9.9절 4번), 후속 답에는 두지 않는다
        voice = None
        if not d["head_relay"] and not d["head_wake"] and not d["follow_up_of"]:
            voice = voice_guide.reply_value(self.store.scalar("SELECT voice FROM messages WHERE id = ?", (d["message_id"],)))
        with self.store.txn():
            seq = int(self.store.scalar("SELECT COALESCE(MAX(seq), 0) + 1 FROM messages WHERE topic_id = ?", (d["topic_id"],)))
            self.store.run(
                "INSERT INTO messages(id, topic_id, seq, author_kind, author_profile, delivery_id, text, state, created_at, voice) "
                "VALUES (?, ?, ?, 'agent', ?, ?, '', 'streaming', ?, ?)",
                (reply_id, d["topic_id"], seq, d["recipient_profile"], d["id"], now, voice),
            )
            self.store.run(
                "UPDATE deliveries SET state = 'running', started_at = COALESCE(started_at, ?), reply_message_id = ?, "
                "steer_of = CASE state WHEN 'queued' THEN NULL ELSE steer_of END WHERE id = ?",
                (now, reply_id, d["id"]),
            )
            self._touch_topic(d["topic_id"], now)
        return self.store.one("SELECT * FROM messages WHERE id = ?", (reply_id,))

    def _touch_topic(self, topic_id: str, when: str) -> None:
        """주제의 마지막 글 시각. 놓친 답은 지난 시각으로 채워지므로 뒤로 돌리지 않는다."""
        self.store.run("UPDATE topics SET last_message_at = MAX(COALESCE(last_message_at, ''), ?) WHERE id = ?", (when, topic_id))

    # -- Hermes 세션 바꾸기 -------------------------------------------------------------------------------------
    # 같은 열쇠로 다시 열면 Hermes가 옛 세션을 돌려준다. 바꾼 횟수를 `meta`에 적어 열쇠를 달리한다. 행의 id는 그대로다(그 행에 묶인 표시와
    # 화면의 글, 이미 본 글의 순번이 남는다). 바꾼 적이 없는 세션의 열쇠는 행의 id 그대로다. 바꾸는 일을 마치면 그때까지의 글 순번
    # `since`를 더한다: 그 행에 묶인 표시 가운데 어디까지가 옛 세션의 것인지 안다.
    def _rotated(self, topic_session_id: str) -> dict[str, Any]:
        value = self.store.scalar("SELECT value FROM meta WHERE key = ?", (_ROTATED + topic_session_id,))
        return json.loads(value) if value is not None else {"n": 0, "intro": False}

    def _set_rotated(self, topic_session_id: str, state: dict[str, Any]) -> None:
        self.store.run("INSERT INTO meta(key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value",
                       (_ROTATED + topic_session_id, json.dumps(state)))

    def _session_key(self, topic_session_id: str) -> str:
        n = self._rotated(topic_session_id)["n"]
        return f"{topic_session_id}:{n}" if n else topic_session_id

    def rotate_session(self, topic_session_id: str) -> None:
        """이 (주제, 직원)의 지금 Hermes 세션을 다시 쓰지 않는다. 다음 전달이 새 열쇠로 새 세션을 열고 첫 안내를 다시 싣는다. 그 세션의
        잠금을 쥐고 부른다."""
        with self.store.txn():
            self._set_rotated(topic_session_id, {"n": self._rotated(topic_session_id)["n"] + 1, "intro": True})
            self.store.run("UPDATE topic_sessions SET hermes_session_id = NULL WHERE id = ?", (topic_session_id,))

    def _settle_rotated(self, topic_session_id: str) -> None:
        """바꾼 뒤의 정리(`lead.renewed`)까지 끝났다: 헤드 주입 표시를 지우고 `since`를 적는다. 그 전에 끊기면 다음 전달이 다시 바꾼다."""
        with self.store.txn():
            if self.head is not None:
                self.head.reset_session(topic_session_id)
            since = self.store.scalar("SELECT MAX(m.seq) FROM messages m JOIN topic_sessions s ON s.topic_id = m.topic_id WHERE s.id = ?",
                                      (topic_session_id,), 0)
            self._set_rotated(topic_session_id, dict(self._rotated(topic_session_id), since=since))

    def _closed_to(self, topic_session_id: str, profile: str) -> bool:
        """개인 기억을 참고한 이전 헤드의 세션인가. 새 질문도 후속 답도 받지 않는다. 그 표시는 지난 답을 가리키므로 지우지 않는다. 그 뒤에
        Hermes 세션을 바꿨으면 지금 세션에는 그 기억이 없다."""
        return (self.head is not None and self.head.mem.protected("session." + topic_session_id)
                and self.head.scope.head() != profile and "since" not in self._rotated(topic_session_id))

    def forget_rotated(self, *, topic_id: str | None = None, project_id: str | None = None) -> None:
        """지워질 주제(또는 그 프로젝트의 주제들)의 세션에 적어 둔 바꾼 횟수를 지운다. 그 행들이 지워지기 전에, 같은 트랜잭션에서 부른다."""
        sessions = ("SELECT id FROM topic_sessions WHERE topic_id = ?" if topic_id is not None else
                    "SELECT s.id FROM topic_sessions s JOIN topics t ON t.id = s.topic_id WHERE t.project_id = ?")
        self.store.run(f"DELETE FROM meta WHERE key IN (SELECT ? || id FROM ({sessions}))",
                       (_ROTATED, topic_id if topic_id is not None else project_id))

    async def _withdrawn(self, topic_id: str, profile: str) -> _Unfit | None:
        """이 직원이 개발팀장이고 그 Hermes 세션에 다시 쓰면 안 되는 글이 들어 있으면 그 까닭, 아니면 None. 까닭은 둘이다: 건넨 기억 가운데
        거둔 것, 헤드와 겸하던 때 들어간 헤드에게만 주는 글. 그 밖의 직원은 저장된 값만 본다."""
        if self.lead is None:
            return None
        lost, merged = 0, False
        if self.head is not None and self.head.scope.lead_talk(topic_id, profile):
            session = self.store.scalar("SELECT id FROM topic_sessions WHERE topic_id = ? AND profile = ?", (topic_id, profile))
            merged = self.head.mem.head_text_in(session, self._rotated(session).get("since"))
        if self.lead.handed(self.store.conn, topic_id, profile):
            lost = await self._call(self.lead.withdrawn, topic_id, profile)
        return _Unfit(lost, merged) if lost or merged else None

    def _head_text(self, profile: str, relay_id: str | None, wake_id: str | None, *, wake_epoch: int | None = None) -> str:
        """보고는 위임의 건너뛰기 조건도 적용한다. 깨우기는 지금 보이는 출처만 쓴다."""
        text = None
        if self.head is not None:
            if relay_id:
                text = self.head.relay_text(relay_id)
            elif wake_id and self.head.scope.head() == profile:
                text = self.head.wake_text(wake_id)
            # 제출 직전에는 본문이 같아도 목차가 달라질 수 있다. 설정 적용 중이나 재시작 뒤에는 이미 모두 가려졌을 수 있다.
            changed = wake_epoch is not None and self.head.scope.approval_epoch != wake_epoch
            if changed or (wake_id and text is None and self.head.reminders.all_hidden(wake_id)):
                raise _WakeScopeChanged("헤드 관리 범위가 바뀌어 알림을 보내지 않았습니다.")
        if text is None:
            raise HermesError("보고 글을 만들 수 없습니다." if relay_id else "알릴 글을 만들 수 없습니다.")
        return text

    def _default_model(self, profile: str, secret: bool) -> ModelRef:
        """입력창과 같이 직원 설정을 우선하고, 지정이 없으면 모델 목록의 현재 선택을 쓴다."""
        model = self.get_agent_config(profile).model
        if model and model.provider not in ("", "auto") and not secret:
            return model
        options = self.runner.list_models(profile)
        if model is None or model.provider in ("", "auto"):
            current = next((m for m in options if m.current), None)
            if not current or (model and model.id != current.id):
                raise HermesError("직원 기본 모델을 확인하지 못했습니다.")
            model = ModelRef(current.provider, current.id)
        if secret:
            matches = [m for m in options if m.provider == model.provider]
            if not matches or any(m.external for m in matches):
                raise HermesError("이 직원의 기본 모델로 시크릿 대화를 이어갈 수 없습니다.")
        return model

    async def _apply_settings(self, topic_id: str, ref: SessionRef, secret: bool) -> None:
        wanted = settings_mod.runner_settings(self.store, topic_id, ref)
        if not wanted.inherited_model and wanted.model is None and wanted.reasoning is None and wanted.yolo is None:
            return
        try:
            if wanted.inherited_model:
                model = await self._call(self._default_model, ref.profile, secret)
                wanted = replace(wanted, model=model)
            applied = await self._call(self.runner.apply_settings, ref, wanted)
        except (HermesError, HermesUnavailable):
            if wanted.inherited_model:
                failed = AppliedSettings(model=AppliedItem(False, "직원 기본 모델을 적용하지 못했습니다."))
                settings_mod.record_apply_result(self.store, topic_id, ref, failed)
            raise
        # 세션에 앞 모델이 남아 있으므로 기본값 적용을 확인하기 전에는 글을 보내지 않는다.
        if wanted.inherited_model and applied.model is None:
            applied = replace(applied, model=AppliedItem(False, "직원 기본 모델 적용을 확인하지 못했습니다."))
        settings_mod.record_apply_result(self.store, topic_id, ref, applied)
        if wanted.inherited_model and applied.model and not applied.model.applied:
            raise HermesError("직원 기본 모델을 적용하지 못해 메시지를 보내지 않았습니다.")

    def _check_customer(self, delivery: Any, message: Any) -> None:
        from .customer_channel import valid_button
        if not self._is_open(delivery["id"]) or not valid_button(
            self.store, delivery["topic_id"], message["customer_card_id"], message["text"],
            [delivery["recipient_profile"]], before_submit=True,
        ):
            raise HermesError("고객 문의나 담당자가 바뀌어 보내지 않았습니다.")

    async def _execute(self, d: Any, reply: Any, resumed: bool) -> None:
        topic_id, profile = d["topic_id"], d["recipient_profile"]
        user_msg = self.store.one("SELECT * FROM messages WHERE id = ?", (d["message_id"],))
        batch = self.store.batch_before(d["id"])
        if batch:
            user_msg = dict(user_msg, text="\n\n".join([row["text"] for row in batch] + [user_msg["text"]]))
        session = self.store.one("SELECT * FROM topic_sessions WHERE id = ?", (d["topic_session"],))
        if resumed and session["hermes_session_id"] is not None:
            # 이전 실행이 보냈을 수 있다: 같은 번호를 Hermes에서 찾아 이어 듣고, 받은 적이 없을 때만 아래에서 처음부터 보낸다.
            # 맥락은 다시 계산하지 않는다(이 직원이 받지 않은 글이 '봄'으로 적힌다). 제목 안내를 붙였는지는 남아 있지 않으므로
            # 표식 줄은 늘 뗀다.
            try:
                await self._listen(
                    d, TurnRequest(session=SessionRef(profile=profile, hermes_session_id=session["hermes_session_id"]),
                                   delivery_id=d["id"], text="", resumed=True),
                    _ReplyStream(topic_id, reply["id"], mark=topic_title.MarkStream(), whole=True), context_attach.ContextPlan(None))
                return
            except NotSubmitted:
                if not self._is_open(d["id"]):
                    return

        if user_msg["customer_card_id"]:
            self._check_customer(d, user_msg)
        topic = self.store.one("SELECT * FROM topics WHERE id = ?", (topic_id,))
        # 시크릿 대화(계약 6절): 설정은 언제든 바뀌므로 글을 보낼 때마다 확인한다. 할 수 없으면 `HermesError(이유)`로 이 전달이 닫힌다
        toolsets: list[str] | None = None
        if topic["secret"]:
            if self.secret_toolsets is None:
                raise HermesError(secret_mod.refusal(None))
            toolsets = await self._call(self.secret_toolsets, profile)
        workspace = self.store.scalar("SELECT workspace_path FROM projects WHERE id = ?", (topic["project_id"],))
        # 보고 전달(헤드가 넘긴 일의 결과를 헤드에게 돌려주는 전달, 계약 6절 **위임과 자동 보고**): 턴의 글은 원래 사용자 글이 아니라
        # 보고 글이다. 만들 수 없으면 실패로 닫는다(원래 글로 대신 보내지 않는다). 관리 요청 해석·첨부·브리핑·저장소 줄도 없다.
        relay_id = d["head_relay"]
        # 깨우기 전달(헤드가 먼저 말을 거는 전달, 계약 6절 **먼저 말 걸기**): 보고 전달과 같은 틀이다. 턴의 글은 깨우기 글이고
        # 기준 글(`message_id`, 직원 글일 수 있다)의 본문·브리핑·첨부는 쓰지 않는다. 보고 전달과 함께 쓰지 않는다.
        wake_id = None if relay_id else d["head_wake"]
        if relay_id or wake_id:
            self._head_text(profile, relay_id, wake_id)  # 세션 열기·설정 실패와 무관하게 이미 철회된 위임은 건너뛴다.
        if batch or relay_id or wake_id or topic["secret"]:  # 말로 하는 설정은 다른 곳에 글을 남긴다
            result, guidance = None, None
        else:
            result, guidance = await self.natural(topic, profile, user_msg)
        if result is not None:
            self._finish(d["id"], message_state="completed", delivery_state="done",
                         error_code=None, error_message=None, text=result)
            return

        # 개발팀장에게 건넨 기억을 거뒀거나 헤드에게만 주는 글이 들어 있으면 그 글이 남은 세션을 다시 쓰지 않는다(계약 1.9.1절 **건넨 것과
        # 세션 교체**). 그 근거는 세션을 비운 뒤에 지운다: 그 사이에 끊기면 다음 전달이 다시 바꾼다.
        if unfit := await self._withdrawn(topic_id, profile):
            self.rotate_session(session["id"])
            await self._call(self.lead.renewed, topic_id, profile, unfit.lost, unfit.merged)
            self._settle_rotated(session["id"])
            session = self.store.one("SELECT * FROM topic_sessions WHERE id = ?", (session["id"],))

        # 1) (주제, 직원) Hermes 세션: 저장된 id가 있으면 그것을 쓰고(영구 고정의 근거), 없을 때만 새로 연다.
        hermes_session_id = session["hermes_session_id"]
        if self._closed_to(session["id"], profile):
            self._finish(d["id"], message_state="failed", delivery_state="failed", error_code="hermes_error",
                         error_message="개인 기억을 참고한 이전 헤드 세션입니다. 새 주제를 열어 주세요.", text=None)
            return
        if hermes_session_id is None:
            opened = await self._call(
                self.runner.open_session, profile, idempotency_key=self._session_key(session["id"]),
                title=routing.flight_code(topic["flight_no"]), cwd=workspace or None,
                **({} if toolsets is None else {"toolsets": toolsets}),
            )
            hermes_session_id = opened.hermes_session_id
            with self.store.txn():
                # 새 Hermes 세션이면 그 세션 기록에는 서식·금융 역할·아티팩트 안내가 없다 → 표시도 지운다(계약 9.4절 6항 b, 9.6절, 9.8절)
                self.store.run(
                    "UPDATE topic_sessions SET hermes_session_id = ?, cwd = ?, format_guide_sent_at = NULL, finance_guide_sent_at = NULL, "
                    "artifact_guide_sent_at = NULL WHERE id = ?", (hermes_session_id, workspace or None, session["id"]))
                if topic["secret"]:  # 여는 사이 주제가 지워졌어도 적는다. 그래야 주인 없는 세션으로 찾아 지운다
                    secret_mod.remember(self.store, profile, hermes_session_id)
            if self.head is not None:
                self.head.reset_session(session["id"])  # 헤드 안내·목차 표시도 같다(9.7절)
            session = self.store.one("SELECT * FROM topic_sessions WHERE id = ?", (session["id"],))
        ref = SessionRef(profile=profile, hermes_session_id=hermes_session_id)
        if workspace and session["cwd"] != workspace:
            # 폴더가 바뀌었거나(이동에 실패했거나) 이전 버전에서 연 세션: 턴을 시작하기 전에 맞춘다. 실패해도 턴은 진행한다.
            try:
                await self._call(self.runner.set_cwd, ref, workspace)
                self.store.run("UPDATE topic_sessions SET cwd = ? WHERE id = ?", (workspace, session["id"]))
            except (HermesError, HermesUnavailable) as exc:
                log.warning("세션 작업 폴더를 맞추지 못했습니다(프로필 %s): %s", profile, type(exc).__name__)

        # 2) 맥락 붙이기와 설정 전달(다음 턴이 시작되기 전)
        if not relay_id and not wake_id and _is_card_button(self.store, user_msg):
            # 고객 채널의 도구는 버튼 글자와 정확히 같은 글만 선택으로 받는다. 본 것으로 적지 않으므로 앞선 발화는 다음 전달에 붙는다
            plan = context_attach.ContextPlan(None)
        else:
            plan = context_attach.plan_context(self.store, topic_id, profile, session["last_seen_seq"], user_msg["id"])
        if self.head is not None and self.head.mem.protected("topic." + topic_id):
            plan.block = None
        await self._apply_settings(topic_id, ref, topic["secret"])
        # 깨우기 턴 직전 확인(6절 **먼저 말 걸기**의 턴): 도구 관문이 준비됐고 이 세션의 자동 허락 끄기가 적용됐을 때만 턴을 시작한다.
        # 사용자 설정을 적용한 뒤에 끄므로 마지막 값이 꺼짐이다. 저장된 사용자 설정(`agent_settings`)은 바꾸지 않는다.
        if wake_id and not await self._wake_ready(ref):
            self._finish(d["id"], message_state="failed", delivery_state="failed", error_code="hermes_error",
                         error_message="먼저 말을 걸 준비가 되지 않았습니다.", text=None)
            return

        # 3) 턴
        if not self._is_open(d["id"]):
            return  # 세션을 여는 동안 사용자가 중단함: Hermes 턴을 시작하지 않는다
        relay_text = self._head_text(profile, relay_id, wake_id) if relay_id or wake_id else None
        if topic["secret"]:
            await self._secret_turn(d, reply, ref, session, user_msg, plan)
            return
        await self._turn(d, reply, ref, session, topic, user_msg, plan, guidance, relay_id, relay_text, wake_id)

    async def _wake_ready(self, ref: SessionRef) -> bool:
        """깨우기 턴을 시작해도 되는가: 관문 준비 다시 확인 + 그 세션에 `yolo=False` 적용이 `applied: true`. 예외는 거짓이다."""
        try:
            if self.head is None or not self.head.guard_ready(ref.profile):
                return False
            applied = await self._call(self.runner.apply_settings, ref, RunnerSettings(yolo=False))
            return bool(applied is not None and applied.yolo is not None and applied.yolo.applied)
        except Exception as exc:  # noqa: BLE001
            log.warning("깨우기 턴의 자동 허락 끄기를 적용하지 못했습니다: %s", type(exc).__name__)
            return False

    async def _secret_turn(self, d: Any, reply: Any, ref: SessionRef, session: Any, user_msg: Any,
                           plan: context_attach.ContextPlan) -> None:
        """시크릿 대화의 턴(계약 6절). 맥락은 시크릿 안내 → (헤드면) 목차와 관련 기억 → 앞선 글 → 서식 안내뿐이고, 답에서 제목·평가·
        검색 결과 사진을 받지 않는다. 안내가 턴마다 맨 앞이어야 Hermes가 로그에 적는 앞부분에 사용자의 글이 들어가지 않는다."""
        profile = d["recipient_profile"]
        is_head = self.head is not None and self.head.scope.is_head(profile, d["topic_id"])
        memory, head_plan = "", None
        if is_head:
            memory, head_plan = self.head.delivery_block(session["id"], profile, user_msg["text"], None, secret=True)
        guide_pending = format_guide.needed(self.store, session)
        parts = (secret_mod.guide(head=is_head), memory, plan.block, format_guide.with_guide(None, profile) if guide_pending else None)
        request = TurnRequest(session=ref, delivery_id=d["id"], text=user_msg["text"], context_block="\n\n".join(filter(None, parts)))

        def accepted() -> None:
            if guide_pending:
                format_guide.mark_sent(self.store, session["id"])
            if head_plan is not None:
                self.head.delivered(session["id"], head_plan)

        await self._listen(d, request, _ReplyStream(d["topic_id"], reply["id"]), plan, accepted=accepted)

    async def _turn(self, d: Any, reply: Any, ref: SessionRef, session: Any, topic: Any, user_msg: Any,
                    plan: context_attach.ContextPlan, guidance: str | None, relay_id: str | None, relay_text: str | None,
                    wake_id: str | None) -> None:
        """턴 하나의 글과 맥락 블록을 만들어 보내고 끝까지 듣는다(`_listen`). 보고·깨우기 전달은 `relay_text`가 턴의 글이다."""
        topic_id, profile = d["topic_id"], d["recipient_profile"]
        special = bool(relay_id or wake_id)  # 사용자 글이 턴의 글이 아닌 전달(보고·깨우기)
        voice_route = None if special else voice_guide.route(user_msg["voice"])  # 음성 전달(9.9절). 보고·깨우기에는 쓰지 않는다
        # 첫 전달(또는 압축 뒤 첫 전달)이고 설정이 켜져 있을 때만. 음성 전달에는 붙이지 않고 표시도 남기지 않는다
        guide_pending = not voice_route and format_guide.needed(self.store, session)
        # 제목 대기 표시가 있는 주제의 둘째 사용자 글까지(9.5절). 보고·깨우기 전달은 사용자 글이 턴의 글이 아니므로 제목 안내를 붙이지 않는다
        title_guide = not special and topic_title.guide_needed(self.store, topic_id, user_msg)
        # 금융 공간의 주제: 역할 안내(세션 첫 전달)와 이 사용자 글의 화면 맥락을 맥락 블록 앞에 둔다(9.6절 자리 규칙)
        finance_topic = finance_space.is_finance(self.store, topic["project_id"])
        finance_pending = finance_topic and finance_guide.needed(session)
        customer = format_guide._customer_topic(self.store, topic_id)
        # 고객 카드의 버튼 글자는 그대로 보낸다. 평가는 9.3 본문의 길이와 읽음 범위에 포함하지 않는다.
        feedback = () if customer else ratings.pending(self.store, topic_id, profile)
        block = plan.block
        if feedback:
            line = ratings.feedback_line(feedback)
            block = line + "\n\n" + block if block else line
        if finance_topic:
            context_line = None if wake_id else finance_guide.line(user_msg["finance_context"])
            block = finance_guide.with_finance(block, guide=finance_pending, context_line=context_line)
        if title_guide:
            block = topic_title.with_guide(block, coded=topic_groups.groupable(self.store, topic_id))
        if guidance:
            block = guidance + "\n\n" + (block or "")
        # 바꾼 세션의 첫 전달: 첫 글에 실어 보낸 개발팀장 안내문이 새 세션에는 없다
        intro_pending = self.lead is not None and self._rotated(session["id"])["intro"]
        if intro_pending:
            block = self.lead.guide() + ("\n\n" + block if block else "")
        # 헤드에게 가는 전달의 헤드 안내·목차·관련 기억과, 헤드가 연결한 글의 브리핑을 기존 블록 앞에 둔다(9.7절 자리 규칙).
        # 헤드가 아니고 브리핑도 없는 전달은 여기서 아무것도 바뀌지 않는다.
        head_plan = None
        wake_epoch = None
        if self.head is not None:
            if relay_id:  # 관련 기억 검색은 원래 사용자 글로 한다(9.7절 8번). 브리핑·저장소 줄은 붙이지 않는다
                extra, head_plan = self.head.delivery_block(session["id"], profile, user_msg["text"], None)
            elif wake_id:  # 관련 기억 검색어는 깨우기 항목들의 한 줄이다(9.7절 9번). 브리핑·저장소 줄은 붙이지 않는다
                # 알림 본문에 없는 직원의 기억도 목차와 관련 기억에 들어갈 수 있다.
                wake_epoch = self.head.scope.approval_epoch
                extra, head_plan = self.head.delivery_block(session["id"], profile, self.head.wake_query(wake_id), None)
            else:
                extra, head_plan = self.head.delivery_block(session["id"], profile, user_msg["text"], user_msg["head_brief"],
                                                            message=user_msg)
            if extra:
                block = extra + "\n\n" + block if block else extra
        if voice_route:  # 공통 작업 안내 대신 음성 블록을 헤드 블록 앞에 둔다(9.9절)
            block = voice_guide.with_guide(block, user_msg["voice"])
        elif not customer:
            block = document_guide.with_guide(block)
        is_head = self.head is not None and self.head.scope.is_head(profile, topic_id)
        # 아티팩트(9.8절): 안내는 서식 안내 바로 뒤, 요청 블록과 사용자가 고친 판은 맥락 블록의 맨 끝이다.
        # 음성 전달의 답도 저장은 하지만, 안내와 고친 판은 붙이지 않고 붙였다는 표시도 남기지 않는다(9.9절 3번).
        guides_artifacts = self._saves_artifacts(d) and not voice_route
        artifact_pending = guides_artifacts and artifact_guide.needed(session)
        if artifact_pending:
            workspace = self.store.scalar("SELECT workspace_path FROM projects WHERE id = ?", (topic["project_id"],))
            block = artifact_guide.with_guide(block, files=bool(workspace))
        if guide_pending:
            block = format_guide.with_guide(block, profile)
        tail = artifact_guide.Tail(None)
        if guides_artifacts:
            tail = artifact_guide.tail(self.artifacts, message_id=user_msg["id"], topic_id=topic_id, profile=profile)
            if tail.text:
                block = block + "\n\n" + tail.text if block else tail.text
        def check_head() -> None:
            # 재접속 뒤에도 이미 만든 맥락에 옛 내용이 남을 수 있어 본문만 바꿔 보내지 않는다.
            if not self._is_open(d["id"]) or self._head_text(profile, relay_id, wake_id, wake_epoch=wake_epoch) != relay_text:
                raise HermesError("보고나 알림의 내용이 바뀌어 보내지 않았습니다.")


        def check_customer() -> None:
            self._check_customer(d, user_msg)

        check = check_head if special else None
        if user_msg["customer_card_id"]:
            check_customer()
            check = check_customer
        if d["choice_card_id"]:
            block = (block or "") + "\n\n이번 선택은 hejo_choice의 current로 확인하세요."
        request = TurnRequest(
            session=ref, delivery_id=d["id"], text=relay_text if special else user_msg["text"],
            before_submit=check,
            context_block=block,
            attachments=() if special else self._runner_attachments(user_msg),
            voice_turn=voice_route == voice_guide.ROUTE_FAST,
        )
        # 표식 줄을 떼는 기준은 '이 전달을 시작할 때 안내를 붙였는가'다(그 뒤 표시가 지워져도 뗀다, 9.5절 5번 가).
        st = _ReplyStream(topic_id, reply["id"], mark=topic_title.MarkStream() if title_guide else None, split=not customer)
        assignment = None
        if (self.head is not None and not relay_id and user_msg["author_kind"] == "user"
                and not user_msg["head_route"] and not user_msg["card"] and not finance_topic):
            assignment = self.head.mem.state()

        def accepted() -> None:
            """붙여 보낸 안내·평가·기억을 적는다."""
            ids = self.head.recall_ids(head_plan) if is_head else ()
            with self.store.txn():
                ratings.record_delivery(self.store, reply["id"], is_head, ids)
                if feedback:
                    ratings.consume(self.store, feedback)
            if guide_pending:
                format_guide.mark_sent(self.store, session["id"])
            if finance_pending:
                finance_guide.mark_sent(self.store, session["id"])
            if artifact_pending:
                artifact_guide.mark_sent(self.store, session["id"])
            if intro_pending:
                self._set_rotated(session["id"], dict(self._rotated(session["id"]), intro=False))
            if tail.told:
                self.artifacts.mark_told(list(tail.told))
            if head_plan is not None:
                self.head.delivered(session["id"], head_plan)

        await self._listen(d, request, st, plan, accepted=accepted, assignment=assignment)

    async def _listen(self, d: Any, request: TurnRequest, st: _ReplyStream, plan: context_attach.ContextPlan, *,
                      accepted: Callable[[], None] = lambda: None, assignment: Any = None) -> None:
        """턴 하나의 스트림 이벤트를 끝까지 처리한다(새로 보낸 턴과 이어 듣는 턴 공용). `accepted`는 Hermes가 새 턴을 받은 뒤
        한 번 부르고, `assignment`는 검색 결과 사진을 붙일 수 있는 헤드 지정 상태다."""
        topic_id, profile, ref = d["topic_id"], d["recipient_profile"], request.session
        self._plans[d["id"]] = plan
        self._streams[d["id"]] = st
        if st.whole:
            # 접수 뒤 첫 조각 전에 꺼진 경우. 이미 나눈 답은 사용자 글보다 순번이 크다.
            st.split_pending = bool(self.store.scalar(
                "SELECT 1 FROM deliveries s JOIN messages u ON u.id=s.message_id "
                "JOIN messages r ON r.id=s.reply_message_id JOIN meta m ON m.key=? || s.id "
                "WHERE s.steer_of=? AND s.seq>? AND u.seq>r.seq AND m.value='accepted' LIMIT 1",
                (_STEER_RECEIPT, d["id"], d["seq"])))
            if st.split_pending:
                self._begin_redirect(st)
        live = self._live_event(d["id"])
        stream = self.runner.run_turn(request)
        # 한 제출의 재생 이벤트에만 적용한다. 다른 직원·턴의 같은 prompt_id는 독립적이다.
        approvals: dict[str, tuple[str, bool]] = {}
        waited: set[str] = set()
        wake = d["head_wake"] is not None
        if wake:  # 깨우기 세션 표시: 도구 관문과 다른 도구 진입점이 이 (프로필, 세션)을 깨우기 턴으로 본다. 끝나면(어떻게 끝나든) 지운다
            self.head.wake_enter(profile, ref.hermes_session_id)
        try:
            async for ev in stream:
                kind = ev.get("type")
                if kind in ("delta", "interim", "completed") and self._steer_pending.keys() - waited:
                    # 접수 응답보다 다음 본문 이벤트가 조금 먼저 올 수 있다. 송신한 글에 한해
                    # 첫 조각에서만 잠깐 양보한다. 첨부 준비나 응답이 멎은 글은 뒤 조각을 막지 않는다.
                    pending = self.store.all(
                        "SELECT id FROM deliveries WHERE steer_of=? AND state='running' AND started_at IS NOT NULL",
                        (d["id"],))
                    events = [self._steer_pending[row["id"]] for row in pending
                              if row["id"] in self._steer_pending and row["id"] not in waited]
                    if events:
                        waited.update(row["id"] for row in pending)
                        try:
                            async with asyncio.timeout(.25):
                                for event in events:
                                    await event.wait()
                        except TimeoutError:
                            pass
                if not self._is_open(d["id"]):
                    if kind == "completed":
                        return  # 사용자가 먼저 중단해 이미 닫힘
                    continue
                if not live.is_set():  # 첫 이벤트가 왔다면 Hermes가 이 턴을 받았다(끼워 넣기 가능)
                    live.set()
                    accepted()
                if kind == "delta":
                    if st.whole:
                        continue
                    text = str(ev.get("text", ""))
                    if st.mark is not None:  # 표식인지 정해질 때까지 앞부분을 붙잡아 둔다
                        text, title = st.mark.feed(text)
                        self._take_title(topic_id, title)
                        if not text:
                            continue
                    self._emit_delta(d, st, text)
                elif kind == "interim" and st.split and not st.whole:
                    text = ev["text"]
                    if st.split_pending and text.strip():
                        self._split_reply(d, st)
                    st.interim = topic_title.strip_mark(text)[0] if st.mark is not None else text
                elif kind in ("approval", "question") and wake:  # 깨우기 턴은 사용자 카드를 만들지 않는다
                    await self._decline(ref, ev)
                elif kind == "completed":
                    ev = self._release_mark(d, st, ev)
                    # 이어 들은 답이 글 없이 끝나면 꺼지기 전에 받은 앞부분이 답이다
                    accumulated = self.store.scalar("SELECT text FROM messages WHERE id = ?", (st.reply_id,))
                    digest = ev.get("search_url_sha256")
                    photo = None
                    if (assignment and assignment.profile == profile and digest and ev.get("status") == "complete"
                            and (ev.get("text") or accumulated).strip() and not any(paid for _, paid in approvals.values())):
                        photo = await self._search_photo(d, ref, assignment.revision, digest,
                                                         ev.get("search_target_sha256"))
                        if not self._is_open(d["id"]):
                            return
                    blobs = None
                    if ev.get("status") == "complete" and self._saves_artifacts(d):
                        blobs = await self._artifact_files(d, ev.get("text") or accumulated)
                        if not self._is_open(d["id"]):  # 파일을 읽는 동안 중단됐다: 읽은 것을 버린다
                            return
                    self._on_completed(d, ev, accumulated, plan, photo, artifacts=blobs)
                    return
                else:
                    await self._on_event(d, st.reply_id, ref, ev, approvals)
        finally:
            try:
                await self._close_stream(stream)
            finally:
                if wake:
                    try:
                        self.head.wake_exit(profile, ref.hermes_session_id)
                    except Exception:  # noqa: BLE001
                        log.exception("깨우기 세션 표시를 지우지 못했습니다.")
        raise HermesError("Hermes 스트림이 완료 이벤트 없이 끝났습니다.")

    async def _on_event(self, d: Any, reply_id: str, ref: SessionRef, ev: dict[str, Any],
                        approvals: dict[str, tuple[str, bool]]) -> None:
        """글 조각과 완료를 뺀 턴 이벤트(내 전달과 후속 전달 공용)."""
        kind = ev.get("type")
        if kind == "approval":
            await self._on_approval(d, ref, ev, approvals)
        elif kind == "question":
            self._on_question(d, ev)
        elif kind == "request_cancelled":
            self._on_cancelled(d, ev)
        elif kind == "usage":
            self._store_usage(d["topic_session"], ev.get("used"), ev.get("limit"))
        elif kind == "activity":
            self._on_activity(d, reply_id, ev)
        # started 등은 할 일이 없다.

    @staticmethod
    async def _close_stream(stream: Any) -> None:
        """끝난 스트림은 바로 닫아 어댑터가 채널·자원을 정리하게 한다."""
        aclose = getattr(stream, "aclose", None)
        if aclose is not None:
            await aclose()

    # -- 답의 아티팩트(계약 6절 **아티팩트**) ------------------------------------------------------------------------
    # 후속 답은 원래 전달로 판정하므로, 두 함수의 `d`에 자기 전달 대신 `follow_up_of`의 전달을 준다.
    def _saves_artifacts(self, d: Any) -> bool:
        """이 전달의 답에서 아티팩트를 저장하는가: 보고·깨우기 전달, 시크릿 대화, 고객 채널, 금융 공간은 아니다."""
        return (self.artifacts is not None and not d["head_relay"] and not d["head_wake"]
                and not secret_mod.is_secret(self.store, d["topic_id"])
                and not format_guide._customer_topic(self.store, d["topic_id"])
                and not finance_space.is_finance(self.store, d["project_id"]))

    async def _artifact_files(self, d: Any, text: str) -> dict[str, FileBlob | FileRejected]:
        """답이 가리킨 파일을 작업 스레드에서 읽는다(**파일 사본**). `d`가 시작한 뒤에 고친 파일만 받는다. 가리킨 파일이 없으면 읽지 않는다.
        헤드의 답은 헤드 저장소의 파일도 번호로 가리킬 수 있다."""
        try:
            fences = intake.file_fences(text)
            if not fences:
                return {}
            cwd = self.store.scalar("SELECT cwd FROM topic_sessions WHERE id = ?", (d["topic_session"],))
            workspace = self.store.scalar("SELECT workspace_path FROM projects WHERE id = ?", (d["project_id"],))
            started_at = self.store.scalar("SELECT started_at FROM deliveries WHERE id = ?", (d["id"],))
            is_head = self.head is not None and self.head.scope.is_head(d["recipient_profile"], d["topic_id"])
            return await asyncio.to_thread(artifact_files.collect, cwd, workspace, fences, started_at,
                                           self.head.files.read if is_head else None)
        except Exception as exc:  # noqa: BLE001  파일을 못 읽어도 답은 완료한다
            log.warning("아티팩트 파일을 읽지 못했습니다: %s", type(exc).__name__)
            return {}

    # -- 후속 답(계약 6절 **후속 답**) ---------------------------------------------------------------------------
    def bind_loop(self) -> None:
        """지금 도는 이벤트 루프를 웹 루프로 기억하고, 끝나지 않은 전달과 루프를 알기 전에 온 자동 차례를 시작한다.
        루프 밖이면 아무것도 하지 않는다."""
        try:
            loop = asyncio.get_running_loop()
        except RuntimeError:
            return
        with self._auto_lock:
            self._loop = loop
            unfinished, self._unfinished = self._unfinished, []
            waiting, self._auto_waiting = self._auto_waiting, []
        for delivery_id in unfinished:
            self._spawn(self._run_delivery(delivery_id, resumed=True))
        for turn in waiting:
            self._start_auto_turn(turn)

    def accept_auto_turn(self, turn: AutoTurn) -> None:
        """Hermes가 스스로 시작한 차례를 받는다. 어느 스레드에서든 부를 수 있고 막지 않는다."""
        with self._auto_lock:
            if self._stopped:
                return
            if self._loop is not None:
                try:
                    self._loop.call_soon_threadsafe(self._start_auto_turn, turn)
                    return
                except RuntimeError:  # 닫힌 루프: 다음 루프를 기다린다
                    self._loop = None
            self._auto_waiting.append(turn)

    def _start_auto_turn(self, turn: AutoTurn) -> None:
        if not self._stopped:
            self._spawn(self._run_auto_turn(turn))

    async def _run_auto_turn(self, turn: AutoTurn) -> None:
        """이미 끝난 차례(`at`)는 세션마다 하나씩, 받은 순서로 채운다. 그 뒤에 온 도는 차례도 채우기가 끝난 다음 시작해
        메시지 순서가 끝난 순서와 같다. asyncio 잠금은 먼저 기다린 쪽이 먼저 잡는다."""
        async with self._lock("fill." + turn.session.hermes_session_id):
            if turn.at is not None:
                await self._take_auto_turn(turn)
                return
        await self._take_auto_turn(turn)

    async def _take_auto_turn(self, turn: AutoTurn) -> None:
        try:
            d = self._open_follow_up(turn)
        except Exception:
            log.exception("후속 전달을 만들지 못했습니다.")
            d = None
        if d is not None:
            if d["reply_message_id"]:
                await self._fill_split_follow_up(d, turn)
                return
            if isinstance(turn.input_id, str) and turn.input_id:
                self._follow_inputs[d["id"]] = turn.input_id
            try:
                await self._closing(d["id"], self._follow(d, turn))
            finally:
                self._follow_inputs.pop(d["id"], None)
            return
        try:  # 붙일 곳이 없는 차례: 어댑터 쪽에 쌓이지 않게 끝까지 읽고 버린다
            async for ev in turn.events:
                await self._decline(turn.session, ev)
        except Exception as exc:  # noqa: BLE001
            log.warning("버리는 자동 차례를 끝까지 읽지 못했습니다: %s", type(exc).__name__)

    async def _decline(self, session: SessionRef, ev: dict[str, Any]) -> None:
        """카드로 보이지 않는 허락·질문은 거절하고 건너뛴다. 두면 그 세션의 다음 질문까지 막힌다."""
        try:
            if ev.get("type") == "approval":
                await self._call(self.runner.respond_approval, session, ev["request_id"], "deny")
            elif ev.get("type") == "question":
                await self._call(self.runner.answer_question, session, ev["request_id"], {})
            else:
                return
        except (HermesError, HermesUnavailable) as exc:
            log.warning("버리는 자동 차례의 요청에 답하지 못했습니다: %s", type(exc).__name__)
            return
        log.info("보일 곳이 없는 요청을 거절했습니다: 종류=%s 직원=%s", ev["type"], session.profile)  # 명령·설명·질문 내용은 적지 않는다

    def _open_follow_up(self, turn: AutoTurn) -> Any | None:
        """자동 차례의 전달 행(`running`, 답 없음). 첫 글보다 먼저 온 도구 호출도 이 차례의 것으로 판정되도록 받자마자 만든다."""
        sessions = self.store.all("SELECT id, topic_id FROM topic_sessions WHERE profile = ? AND hermes_session_id = ? LIMIT 2",
                                  (turn.session.profile, turn.session.hermes_session_id))
        if len(sessions) != 1 or format_guide._customer_topic(self.store, sessions[0]["topic_id"]):
            return None
        if self._closed_to(sessions[0]["id"], turn.session.profile):
            return None  # 새 질문도 거절하는 이전 헤드의 세션이다(`_execute`)
        ordinary = f"SELECT * FROM deliveries WHERE topic_session = ? AND steer_of IS NULL AND follow_up_of IS NULL AND {_HERMES_TURN}"
        base = self.store.one(ordinary + " AND id = ?", (sessions[0]["id"], turn.after)) if turn.after else None
        if base is None:  # 모르면 끝난 마지막 일반 전달. 뒤에서 기다리는 내 질문은 고르지 않는다
            base = self.store.one(ordinary + " AND state IN ('done','failed') ORDER BY finished_ord DESC, seq DESC LIMIT 1",
                                  (sessions[0]["id"],))
        if base is None or turn.session.profile not in routing.project_members(self.store, base["project_id"]):
            return None
        keyed = isinstance(turn.input_id, str) and bool(turn.input_id)
        if keyed and self.store.scalar("SELECT 1 FROM stopped_follow_inputs WHERE topic_session=? AND input_id=?",
                                       (base["topic_session"], turn.input_id)):
            return None
        if keyed and self.store.one(
                "SELECT 1 FROM deliveries d JOIN messages m ON m.id=d.reply_message_id "
                "WHERE d.topic_id=? AND d.topic_session=? AND d.follow_up_of IS NOT NULL "
                "AND ((d.state='done' AND m.state='completed') OR (d.state='failed' AND m.state='cancelled' "
                "AND d.error_code='interrupted' AND d.error_message IN (?,?))) "
                "AND (m.follow_input_id=? OR (m.follow_input_id IS NULL AND EXISTS ("
                "SELECT 1 FROM messages part WHERE part.topic_id=d.topic_id AND part.reply_part_of=d.id "
                "AND part.follow_input_id=?))) LIMIT 1",
                (base["topic_id"], base["topic_session"], STOPPED_BY_USER, STOPPED_ON_SCREEN,
                 turn.input_id, turn.input_id)):
            return None
        now = self.store.now_ts()
        if turn.at is not None:  # 채우는 답의 시각은 모두 Hermes에서 끝난 시각이다
            now = format_ts(datetime.fromtimestamp(turn.at, timezone.utc))
            after = base["seq"] if keyed and turn.after == base["id"] and base["state"] == "done" else None
            if after is not None and base["finished_at"] and now < base["finished_at"]:
                return None
            if not self._worth_filling(base["topic_session"], now, keyed=keyed, after_seq=after):
                return None
            if isinstance(turn.input_id, str) and turn.input_id:
                # 자동 보고 자체를 나눈 뒤 꺼졌다면 같은 기록 행만 이어 쓴다. 본문이나 시각으로 추측하지 않는다.
                matches = self.store.all(
                    "SELECT d.* FROM deliveries d WHERE d.topic_session=? AND d.follow_up_of=? "
                    "AND EXISTS (SELECT 1 FROM messages m WHERE m.topic_id=d.topic_id "
                    "AND m.reply_part_of=d.id AND m.follow_input_id=?) LIMIT 2",
                    (base["topic_session"], base["id"], turn.input_id))
                if len(matches) == 1:
                    old = matches[0]
                    if old["state"] != "failed" or old["error_message"] != CLOSED_AT_START:
                        return None
                    return old
        delivery_id = new_id("delivery")
        self.store.run(
            "INSERT INTO deliveries(id, message_id, topic_id, project_id, recipient_profile, topic_session, state, created_at, "
            "started_at, follow_up_of) VALUES (?, ?, ?, ?, ?, ?, 'running', ?, ?, ?)",
            (delivery_id, base["message_id"], base["topic_id"], base["project_id"], base["recipient_profile"],
             base["topic_session"], now, now, base["id"]),
        )
        return self.store.one("SELECT * FROM deliveries WHERE id = ?", (delivery_id,))

    async def _fill_split_follow_up(self, d: Any, turn: AutoTurn) -> None:
        """같은 자동 차례의 완료 기록이다. 재제출 없이 기존 답을 닫고, 외부 작업을 기다리는 동안에는 전달을 열지 않는다."""
        async for event in turn.events:
            if event.get("type") != "completed" or event.get("status") != "complete":
                continue
            text, _ = topic_title.strip_mark(str(event.get("text") or ""))
            if follow_up.is_blank(text):
                return
            base = self.store.one("SELECT * FROM deliveries WHERE id=?", (d["follow_up_of"],))
            blobs = await self._artifact_files(base, text) if base and self._saves_artifacts(base) else None
            ended = format_ts(datetime.fromtimestamp(turn.at, timezone.utc))
            with self.store.txn():
                changed = self.store.run(
                    "UPDATE deliveries SET state='running', finished_at=NULL, finished_ord=NULL, "
                    "error_code=NULL, error_message=NULL WHERE id=? AND state='failed' "
                    "AND error_code='interrupted' AND error_message=?", (d["id"], CLOSED_AT_START))
                if not changed.rowcount:
                    return
                self.store.run(
                    "UPDATE deliveries SET state='running', finished_at=NULL, finished_ord=NULL, "
                    "error_code=NULL, error_message=NULL WHERE steer_of=? AND reply_message_id=? "
                    "AND state='failed' AND error_code='interrupted' AND error_message=?",
                    (d["id"], d["reply_message_id"], CLOSED_AT_START))
                for member in self.store.all("SELECT id FROM deliveries WHERE steer_of=? AND state='running'", (d["id"],)):
                    self.store.run("INSERT OR REPLACE INTO meta(key,value) VALUES (?, 'accepted')",
                                   (_STEER_RECEIPT + member["id"],))
                    self._steer_accepted.add(member["id"])
            self._streams[d["id"]] = _ReplyStream(d["topic_id"], d["reply_message_id"], whole=True,
                                                   follow_input_id=turn.input_id)
            self._on_completed(d, {**event, "text": text}, text, None, at=ended, artifacts=blobs)
            return

    def _worth_filling(self, topic_session: str, ended: str, *, keyed: bool = False, after_seq: int | None = None) -> bool:
        """`ended`에 끝난 차례가 아직 보이지 않은 최근 답인가(계약 6절 **놓친 답 채우기**). 시각은 모두 초 단위다.

        기준은 이 프로세스가 시작하기 전에 그 세션에서 마지막으로 완료된 전달이다. 실패한 전달은 그때까지의 답을 보았다는 증거가
        아니므로 세지 않는다. 시작한 뒤의 중복은 연결 계층이 막는다."""
        shown = self.store.scalar("SELECT MAX(finished_at) FROM deliveries WHERE topic_session = ? AND state = 'done' AND finished_ord <= ? "
                                  f"AND {_HERMES_TURN} AND (?=0 OR follow_up_of IS NULL OR NOT EXISTS "
                                  "(SELECT 1 FROM messages m WHERE m.topic_id=deliveries.topic_id AND m.follow_input_id<>'' "
                                  "AND (m.id=deliveries.reply_message_id OR m.reply_part_of=deliveries.id))) "
                                  "AND (? IS NULL OR follow_up_of IS NOT NULL OR seq<?)",
                                  (topic_session, self._start_ord, int(keyed), after_seq, after_seq)) or ""
        oldest = format_ts(self.store.clock.now() - timedelta(hours=FOLLOW_UP_WATCH_HOURS))
        return ended >= oldest and ended > shown

    def _last_ord(self) -> int:
        return int(self.store.scalar("SELECT COALESCE(MAX(finished_ord), 0) FROM deliveries"))

    async def _follow(self, d: Any, turn: AutoTurn) -> None:
        """자동 차례의 이벤트를 처리한다. 말풍선은 보일 내용(글·허락·질문)이 처음 올 때 만든다.
        앞 전달이 깨우기면 허락·질문은 보이지 않고 거절한다(깨우기 턴과 같다, `_turn`).

        세션 잠금은 바로 잡힐 때만 잡는다. 잠긴 동안은 내 질문이 Hermes에서 이 차례를 기다리는 중이므로, 여기서도 기다리면
        이 차례의 허락이 화면에 뜨지 않아 둘 다 멈춘다."""
        lock = self._lock(d["topic_session"])
        locked = False
        st: _ReplyStream | None = None
        early: list[dict[str, Any]] = []  # 말풍선보다 먼저 온 활동
        hold = follow_up.SilenceHold()
        # 후속 답은 이전 차례의 제목 안내를 다시 따를 수 있다. 제목을 적용하지 않고 줄만 뗀다.
        mark = topic_title.MarkStream()
        approvals: dict[str, tuple[str, bool]] = {}
        base = self.store.one("SELECT * FROM deliveries WHERE id = ?", (d["follow_up_of"],))
        after_wake = base["head_wake"] is not None
        at = d["started_at"] if turn.at is not None else None  # 이미 끝난 차례의 끝난 시각

        def bubble() -> _ReplyStream:
            nonlocal st
            if st is None:
                reply = self._open_reply(d, at)
                st = self._streams[d["id"]] = _ReplyStream(
                    d["topic_id"], reply["id"], admission_id=turn.admission_id, mark=mark, first_visible=at,
                    follow_input_id=turn.input_id if isinstance(turn.input_id, str) else None)
                is_head = self.head is not None and self.head.scope.is_head(d["recipient_profile"], d["topic_id"])
                ratings.record_delivery(self.store, reply["id"], is_head, ())
                for ev in early:
                    if ev["type"] == "interim":
                        st.interim = ev["text"]
                    else:
                        self._on_activity(d, reply["id"], ev)
            return st

        try:
            try:
                async with asyncio.timeout(0):
                    locked = await lock.acquire()
            except TimeoutError:
                pass
            async for ev in turn.events:
                kind = ev.get("type")
                if not self._is_open(d["id"]):  # 사용자가 먼저 중단함: Hermes가 차례를 끝낼 때까지 읽기만 한다
                    if kind == "completed":
                        return
                    continue
                if kind == "delta":
                    part, _ = (st.mark if st else mark).feed(str(ev.get("text", "")))
                    text = hold.feed(part)
                    if text:
                        self._emit_delta(d, bubble(), text)
                elif kind == "interim":
                    ev = {**ev, "text": topic_title.strip_mark(ev["text"])[0]}
                    if st is None:
                        early.append(ev)
                    else:
                        st.interim = ev["text"]
                elif kind == "activity":
                    if ev.get("kind") != "thinking" and ev.get("state") == "running":
                        part, _ = (st.mark if st else mark).finish()
                        rest = hold.feed(part) + hold.finish()  # 도구가 시작되면 앞 글 덩어리는 끝났다
                        if rest:
                            self._emit_delta(d, bubble(), rest)
                    if st is not None:
                        self._on_activity(d, st.reply_id, ev)
                    elif not early or early[-1] != ev:  # 이어지는 생각 조각은 하나만 둔다
                        early.append(ev)
                elif kind in ("approval", "question") and after_wake:
                    await self._decline(turn.session, ev)
                elif kind in ("approval", "question"):
                    await self._on_event(d, bubble().reply_id, turn.session, ev, approvals)
                elif kind == "completed":
                    shown = "".join(st.chunks) if st is not None else ""
                    part, _ = (st.mark if st else mark).finish()
                    rest = hold.feed(part) + hold.finish()
                    report, _ = topic_title.strip_mark(str(ev.get("text") or ""))
                    text = follow_up.final_text(report, shown, rest, complete=ev.get("status") == "complete")
                    if st is None and follow_up.is_blank(text) and not self._delegated(d["id"]):
                        usage = ev.get("usage") or {}
                        self._store_usage(d["topic_session"], usage.get("used"), usage.get("limit"))
                        if ev.get("status") == "error":
                            log.warning("후속 차례가 보일 내용 없이 오류로 끝났습니다(프로필 %s).", d["recipient_profile"])
                        self._drop_follow_up(d)
                        return
                    blobs = None
                    if ev.get("status") == "complete" and self._saves_artifacts(base):
                        # 말풍선을 만들기 전에 읽는다. 읽는 동안 멈추거나 꺼지면 빈 말풍선 없이 행이 지워지고, 꺼진 사이의 답은 다시 채워진다
                        blobs = await self._artifact_files(base, text)
                        if not self._is_open(d["id"]):
                            return
                    stream = bubble()
                    if shown and rest and text == shown + rest:  # 붙잡아 둔 끝까지가 답이다: 누적 본문에도 넣어 앞말이 본문 안에 남게 한다
                        self._emit_delta(d, stream, rest)
                    self._on_completed(d, {**ev, "text": text}, text, None, at=at, artifacts=blobs)
                    return
                elif kind in ("request_cancelled", "usage"):
                    await self._on_event(d, "", turn.session, ev, approvals)
        finally:
            try:
                await self._close_stream(turn.events)
            finally:
                if locked:
                    lock.release()
        raise HermesError("Hermes 스트림이 완료 이벤트 없이 끝났습니다.")

    def _delegated(self, delivery_id: str) -> bool:
        """이 전달에서 헤드가 일을 넘겼는가. 넘긴 표시는 답에 붙으므로, 말없이 끝난 후속 차례라도 답을 남긴다."""
        return self.head is not None and bool(self.head.mem.delegations_linked(delivery_id))

    def _drop_follow_up(self, d: Any, *, stopped: bool = False) -> None:
        """보일 내용 없이 끝난 후속 전달의 행을 지우고, 그 사이 알린 상태를 되돌린다. 메시지 이벤트는 내지 않는다."""
        with self.store.txn():
            removed = self.store.run("DELETE FROM deliveries WHERE id = ? AND follow_up_of IS NOT NULL AND reply_message_id IS NULL",
                                     (d["id"],))
            if removed.rowcount and stopped and (source := self._follow_inputs.get(d["id"])):
                self.store.run("INSERT OR IGNORE INTO stopped_follow_inputs VALUES (?, ?)", (d["topic_session"], source))
        self._pop_result_photo(d["id"])  # 전달이 닫힌 뒤에 찍힌 사진은 도구가 스스로 버린다
        self.announcer.agent(d["project_id"], d["recipient_profile"], d["topic_id"])
        self.announcer.topic(d["topic_id"])

    # -- 답 조각·제목 표식 -------------------------------------------------------------------------------------
    def _begin_redirect(self, st: _ReplyStream) -> None:
        # 이어 듣기에서 빠진 이전 조각은 추측하지 않는다. 새 요청부터는 온전히 들을 수 있다.
        st.whole = False
        st.split_pending = True
        st.activity_boundary = self.store.scalar(
            "SELECT COALESCE(MAX(ord), 0) FROM message_activities WHERE message_id=?", (st.reply_id,))
        if st.mark is not None:
            st.mark = topic_title.MarkStream(continuation=True)

    def _snapshot(self, d: Any, reply_id: str) -> None:
        self.bus.emit("message.completed", {
            "topic_id": d["topic_id"], "message": self.views.message_by_id(reply_id),
            "delivery": self.views.delivery_by_id(d["id"]), "context": self._context_info(d["topic_session"])})

    def _first_public(self, d: Any, st: _ReplyStream, *, notify: bool = True) -> None:
        """아직 내용이 없던 자리만 첫 공개 시각에 맞춘다. 0.8.20은 created 재수신 때 순번만 갱신한다."""
        if st.first_visible is not None or not st.split:
            return
        old = self.store.one("SELECT seq, created_at, voice, text, preludes FROM messages WHERE id=?", (st.reply_id,))
        if old["text"].strip() or old["preludes"]:
            st.first_visible = old["created_at"]
            return
        st.first_visible = self.store.now_ts()
        last = self.store.scalar("SELECT MAX(seq) FROM messages WHERE topic_id=?", (st.topic_id,))
        # 다른 직원의 빈 답 자리는 아직 새 글이 아니다. 도착 순서가 바뀔 때만 새 번호를 쓴다.
        seq = old["seq"]
        if last > seq and self.store.scalar(
                "SELECT 1 FROM messages WHERE topic_id=? AND seq>? AND "
                "(state!='streaming' OR trim(text)!='' OR preludes IS NOT NULL) LIMIT 1", (st.topic_id, seq)):
            seq = last + 1
        if (seq, st.first_visible) == (old["seq"], old["created_at"]):
            return
        self.store.run("UPDATE messages SET seq=?, created_at=? WHERE id=?", (seq, st.first_visible, st.reply_id))
        if notify:
            if old["voice"]:
                self.bus.emit("message.created", {"topic_id": st.topic_id, "message": self.views.message_by_id(st.reply_id),
                                                  "deliveries": []})
            else:
                self._snapshot(d, st.reply_id)

    def _split_reply(self, d: Any, st: _ReplyStream) -> None:
        """새 답이 보이는 순간에만 나눈다. 진행 중인 id는 도구·허락·평가·결과물과 함께 유지한다."""
        now = self.store.now_ts()
        saved = None
        with self.store.txn():
            old = self.store.one("SELECT * FROM messages WHERE id=?", (st.reply_id,))
            seq = self.store.scalar("SELECT MAX(seq)+1 FROM messages WHERE topic_id=?", (st.topic_id,))
            if old["voice"] and (old["text"].strip() or old["preludes"]):
                # 설치판의 통화는 같은 메시지의 교체 이벤트도 발화 종료로 본다.
                # 앞 발화의 id를 그대로 두고 같은 전달 아래에 이어 읽을 메시지를 연다.
                saved = st.reply_id
                st.reply_id = new_id("message")
                self.store.run(
                    "INSERT INTO messages(id,topic_id,seq,author_kind,author_profile,delivery_id,state,created_at,voice,cleared) "
                    "VALUES(?,?,?,'agent',?,?,'streaming',?,?,?)",
                    (st.reply_id, st.topic_id, seq, d["recipient_profile"], d["id"], now, old["voice"], old["cleared"]))
                self.store.run("UPDATE messages SET delivery_id=NULL, reply_part_of=?, cleared=0 WHERE id=?", (d["id"], saved))
                self.store.run("UPDATE deliveries SET reply_message_id=? WHERE reply_message_id=? AND state='running'",
                               (st.reply_id, saved))
                self.store.run("UPDATE answer_ratings SET message_id=? WHERE message_id=?", (st.reply_id, saved))
                self.store.run("UPDATE message_activities SET message_id=? WHERE message_id=? AND (ord>? OR state='running')",
                               (st.reply_id, saved, st.activity_boundary))
            else:
                self.store.run("UPDATE messages SET seq=?, text='', preludes=NULL, created_at=? WHERE id=?",
                               (seq, now, st.reply_id))
                if old["text"].strip() or old["preludes"]:
                    saved = new_id("message")
                    self.store.run(
                        "INSERT INTO messages(id,topic_id,seq,author_kind,author_profile,text,state,created_at,completed_at,"
                        "preludes,reply_part_of,follow_input_id) VALUES(?,?,?,'agent',?,?,'completed',?,?,?,?,?)",
                        (saved, st.topic_id, old["seq"], d["recipient_profile"], old["text"],
                         st.first_visible or old["created_at"], now, old["preludes"], d["id"], st.follow_input_id))
                    self.store.run("UPDATE message_activities SET message_id=? WHERE message_id=? AND ord<=? AND state!='running'",
                                   (saved, st.reply_id, st.activity_boundary))
        st.split_pending = False
        st.first_visible = now
        st.index = st.next_chunk = 0
        st.chunks.clear()
        st.preludes.clear()
        st.interim = ""
        st.split = True
        if old["voice"]:
            self.bus.emit("message.created", {"topic_id": st.topic_id, "message": self.views.message_by_id(st.reply_id),
                                              "deliveries": []})
            return
        if saved:
            self.bus.emit("message.created", {"topic_id": st.topic_id, "message": self.views.message_by_id(saved), "deliveries": []})
        self._snapshot(d, st.reply_id)

    def _emit_delta(self, d: Any, st: _ReplyStream, text: str) -> None:
        if st.split_pending:
            text = text.lstrip("\r\n")
            if not text.strip():
                return
            self._split_reply(d, st)
        if text.strip():
            self._first_public(d, st)
        st.chunks.append(text)
        self.store.run("UPDATE messages SET text = text || ? WHERE id = ?", (text, st.reply_id))
        self.bus.emit(
            "message.delta",
            {"topic_id": d["topic_id"], "message_id": st.reply_id, "delivery_id": d["id"],
             "author_profile": d["recipient_profile"], "index": st.index, "text": text},
        )
        st.index += 1

    def _take_title(self, topic_id: str, title: str | None) -> None:
        """표식 줄을 알아본 순간: 제목 대기 표시가 있고 보관되지 않았으면 한 번 적용한다(바뀌면 `renamed`, 9.5절 5번 나)."""
        if title is not None:
            topic_title.apply_and_announce(self.store, self.bus, self.views, topic_id, title)

    def _flush_mark(self, d: Any, st: _ReplyStream) -> None:
        """붙잡아 둔 앞부분을 정리해 내보낸다(답이 끝남). 완성된 표식 줄은 떼고 적용하며, 덜 온 표식은 받은 그대로 남긴다."""
        if st.mark is None:
            return
        rest, title = st.mark.finish()
        self._take_title(st.topic_id, title)
        if rest:
            self._emit_delta(d, st, rest)

    def _release_mark(self, d: Any, st: _ReplyStream, ev: dict[str, Any]) -> dict[str, Any]:
        """완료 이벤트 직전: 보류를 풀고, 완료 본문이 있으면 그 본문에서도 표식 줄을 뗀다(조각 없이 완료 본문만 온 경우 여기서 제목을 적용)."""
        if st.mark is None:
            return ev
        # 조각 쪽 판정이 확정됐으면(표식 아님으로 정해져 조각을 내보냈거나, 표식 줄을 이미 알아봤으면) 그 판정을 따른다.
        # 공백뿐이거나 덜 온 앞부분만 붙잡혀 있어 판정이 나지 않았으면 완료 본문이 기준이다.
        streamed = st.mark.done or st.mark.title_seen
        text = ev.get("text")
        if not streamed and text:
            st.mark.done = True  # 붙잡아 둔 앞부분은 내보내지 않는다(완료 본문이 답 전체이고 저장 본문을 대신한다)
        else:
            self._flush_mark(d, st)
        if not text:
            return ev
        if streamed and not st.mark.title_seen and not st.mark.continuation:
            return ev  # 조각에서 표식이 아니라고 정한 답은 한 글자도 바꾸지 않는다
        stripped, title = topic_title.strip_mark(str(text))
        if not streamed:
            st.mark.title_seen = title is not None
            self._take_title(st.topic_id, title)
        return {**ev, "text": stripped}

    # -- 첨부·상태 보조 -----------------------------------------------------------------------------------------
    def _live_event(self, delivery_id: str) -> asyncio.Event:
        return self._live.setdefault(delivery_id, asyncio.Event())

    def _is_open(self, delivery_id: str) -> bool:
        state = self.store.scalar("SELECT state FROM deliveries WHERE id = ?", (delivery_id,))
        return state in ("queued", "running")

    def _runner_attachments(self, user_msg: Any) -> tuple[RunnerAttachment, ...]:
        """보관 기간이 지나 행까지 정리된 첨부만 건너뛴다. 보관 중 파일이 사라지면 전달을 중단한다."""
        raw = user_msg["attachment_ids"]
        if not raw:
            return ()
        items: list[RunnerAttachment] = []
        for attachment_id in json.loads(raw):
            row = self.store.one("SELECT * FROM attachments WHERE id = ?", (attachment_id,))
            if row is None:
                continue
            if not Path(row["path"]).is_file():
                raise HermesError("보관 중인 첨부 파일을 찾을 수 없습니다.")
            items.append(RunnerAttachment(kind=row["kind"], name=row["name"], mime=row["mime"], path=row["path"]))
        return tuple(items)

    def _context_info(self, session_id: str) -> dict[str, Any] | None:
        session = self.store.one("SELECT * FROM topic_sessions WHERE id = ?", (session_id,))
        if session["context_used"] is not None or session["context_limit"] is not None:
            return {"used": session["context_used"], "limit": session["context_limit"]}
        return None

    # -- 활동(도구·스킬·생각) -----------------------------------------------------------------------------------
    def _emit_activity(self, d: Any, message_id: str, row: Any, prelude: dict[str, Any] | None = None) -> None:
        self.bus.emit(
            "message.activity",
            {"topic_id": d["topic_id"], "message_id": message_id, "delivery_id": d["id"],
             "author_profile": d["recipient_profile"], "activity": self.views.activity(row),
             **({"prelude": prelude} if prelude else {})},
        )

    def _seal_prelude(self, d: Any) -> dict[str, Any] | None:
        stream = self._streams.get(d["id"])
        if stream is None:
            return None
        part = stream.seal()
        if part:
            self._first_public(d, stream)
            self.store.run("UPDATE messages SET preludes=? WHERE id=?",
                           (json.dumps(stream.preludes, ensure_ascii=False), stream.reply_id))
        return part

    def _create_activity(self, d: Any, message_id: str, kind: str, name: str, state: str,
                         *, starts_tool: bool = False) -> str:
        now = self.store.now_ts()
        activity_id = new_id("activity")
        name, label, context = display_fields(kind, name)
        with self.store.txn():
            self.store.run(
                "INSERT INTO message_activities(id, message_id, kind, name, label, context, state, started_at, ended_at) "
                "VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)",
                (activity_id, message_id, kind, name, label, context, state, now, None if state == "running" else now),
            )
            prelude = self._seal_prelude(d) if starts_tool else None
            excess = int(self.store.scalar("SELECT COUNT(*) FROM message_activities WHERE message_id = ?", (message_id,), 0)) - ACTIVITIES_MAX
            if excess > 0:  # 오래된 것부터 버리고 알린다
                self.store.run(
                    "DELETE FROM message_activities WHERE ord IN "
                    "(SELECT ord FROM message_activities WHERE message_id = ? ORDER BY ord LIMIT ?)",
                    (message_id, excess),
                )
                self.store.run("UPDATE messages SET activities_truncated = 1 WHERE id = ?", (message_id,))
        self._emit_activity(d, message_id, self.store.one("SELECT * FROM message_activities WHERE id = ?", (activity_id,)), prelude)
        return activity_id

    def _update_activity(self, d: Any, message_id: str, activity_id: str, *, state: str | None = None,
                         starts_tool: bool = False) -> None:
        """상태를 바꾸고 달라졌을 때만 이벤트를 낸다. 50개 상한으로 이미 버려진 활동이면 아무것도 하지 않는다."""
        row = self.store.one("SELECT * FROM message_activities WHERE id = ?", (activity_id,))
        if row is None:
            return
        sets: dict[str, Any] = {}
        if state is not None and state != row["state"] and row["state"] == "running":
            sets["state"] = state
            sets["ended_at"] = self.store.now_ts()
        prelude = self._seal_prelude(d) if starts_tool else None
        if sets:
            self.store.run(f"UPDATE message_activities SET {', '.join(f'{k} = ?' for k in sets)} WHERE id = ?", (*sets.values(), activity_id))
            row = self.store.one("SELECT * FROM message_activities WHERE id = ?", (activity_id,))
        if sets or prelude:
            self._emit_activity(d, message_id, row, prelude)

    def _on_activity(self, d: Any, message_id: str, ev: dict[str, Any]) -> None:
        """`TurnEvent activity`(SPEC 6절) → 활동 행과 `message.activity`. `key`(Hermes tool_id)로 같은 활동을 합친다."""
        st = self._acts.setdefault(d["id"], _ActivityState())
        key, kind, name = str(ev.get("key")), str(ev.get("kind")), str(ev.get("name") or "")
        state = ev.get("state") if ev.get("state") in ("running", "done", "failed") else "running"
        if kind == "thinking":
            if state == "running" and st.thinking is None:
                st.thinking = self._create_activity(d, message_id, "thinking", "thinking", "running")
            return
        if kind not in ("tool", "skill"):
            return
        if kind == "tool" and not key.startswith("gen:") and is_browser_tool(name):
            # 계약 6절 헤드 브라우저 미리보기: `tool.start`(또는 시작 없이 온 `tool.complete`)만 근거다. `tool.generating`(`gen:`)은
            # 시작이 아니다. 이 스트림의 `d`는 답 메시지가 속한 본 전달이다(끼워 넣은 전달은 스트림을 열지 않는다, `_run_steer`).
            # 한번 1이면 0으로 돌리지 않는다. 활동 행 처리는 아래 그대로다.
            self.store.run("UPDATE deliveries SET browser_used = 1 WHERE id = ? AND browser_used = 0", (d["id"],))
        if state == "running":
            self._close_thinking(d, message_id, st)
        activity_id = st.keys.get(key)
        # 준비 신호가 이미 활동을 만들었어도 실제 시작에서 앞말을 한 번 닫는다.
        starts_tool = activity_id is None and state == "running" and not key.startswith("gen:")
        if activity_id is None and not key.startswith("gen:") and f"gen:{name}" in st.keys:
            activity_id = st.keys.pop(f"gen:{name}")  # `tool.generating` 뒤 같은 이름의 `tool.start`·`tool.complete`는 그 활동으로 합친다
            st.keys[key] = activity_id
        if activity_id is None:
            st.keys[key] = self._create_activity(d, message_id, kind, name, state, starts_tool=starts_tool)
        else:
            self._update_activity(d, message_id, activity_id, state=None if state == "running" else state,
                                  starts_tool=starts_tool)

    def _close_thinking(self, d: Any, message_id: str, st: _ActivityState) -> None:
        if st.thinking is not None:
            activity_id, st.thinking = st.thinking, None
            self._update_activity(d, message_id, activity_id, state="done")

    def _close_activities(self, d: Any, message_id: str, *, failed: bool) -> None:
        """답이 끝날 때 아직 `running`인 활동을 닫는다(답이 실패·취소면 `failed`). `message.completed`보다 먼저 낸다."""
        for row in self.store.all("SELECT id FROM message_activities WHERE message_id = ? AND state = 'running' ORDER BY ord", (message_id,)):
            self._update_activity(d, message_id, row["id"], state="failed" if failed else "done")
        self._acts.pop(d["id"], None)

    # -- 허락·질문 ----------------------------------------------------------------------------------------------
    async def _on_approval(self, d: Any, ref: SessionRef, ev: dict[str, Any],
                           approvals: dict[str, tuple[str, bool]]) -> None:
        topic_id, profile = d["topic_id"], d["recipient_profile"]
        key = ev.get("pattern_key") or ev.get("tool_name")
        payload = {
            "tool_name": ev.get("tool_name"), "command": ev.get("command", ""), "description": ev.get("description", ""),
            "pattern_key": ev.get("pattern_key"), "offers": ev.get("offers") or [],
        }
        # 한 번만 허락하게 한 요청(선택지에 `session` 없음)은 기록된 주제 허용이 있어도 사람에게 묻는다(REQ-HV15-09 AC-03).
        from .head.vault_payment import requires_payment_confirmation

        request_id = ev.get("request_id")
        if not isinstance(request_id, str) or not request_id.strip():
            raise HermesError("허락 요청을 식별할 수 없습니다.")
        previous = approvals.get(request_id)
        payment = requires_payment_confirmation(ev)
        if previous and (previous[1] or not payment):
            # 결제 단서가 사라지거나 이미 거절한 요청이 재생돼도 일반 허락으로 되돌리지 않는다.
            return
        if payment:
            # 결제 표시 문자열은 제한에만 사용한다. 카드 별칭, 거래 원문은 대화·이벤트에 복제하지 않는다.
            payload = {"tool_name": "browser_vault", "pattern_key": "vault-payment",
                       "command": "", "description": "결제 정보 사용 요청 · 거래 검증 필요",
                       "offers": ["once", "deny"]}
            granted = False
            if previous:
                # 뒤늦게 확인된 제한은 기존 대기 행에 적용한다. 결정된 행은 다시 열지 않는다.
                pending_id = previous[0]
                approvals[request_id] = (pending_id, True)
                # 응답 전송 중이라도 실패 복구에서 일반 허락을 되살리지 않도록 제한을 남긴다.
                self.store.run(
                    "UPDATE pending SET payload = ? WHERE id = ?",
                    (json.dumps(payload), pending_id),
                )
                if self.store.scalar("SELECT state FROM pending WHERE id = ?", (pending_id,)) == "pending":
                    self.bus.emit("approval.requested", {"pending": self.views.pending_by_id(pending_id)})
                return
        else:
            granted = (bool(key) and topic_grant_offered(payload) and self.store.one(
                "SELECT 1 FROM topic_grants WHERE topic_id = ? AND pattern_key = ?", (topic_id, key)
            ) is not None) or agent_grants.granted(self.store, profile, payload, topic_id)
        pending_id = new_id("pending")
        approvals[request_id] = (pending_id, payment)
        now = self.store.now_ts()
        if granted:
            # 같은 주제에서 같은 종류를 이미 `allow_always_topic`으로 허락했거나(한 주제 안의 다른 직원에게도 적용)
            # 이 직원에게 그 연결 도구를 허용함 → 묻지 않고 자동 응답.
            resolution = json.dumps({"choice": "allow_once"})
            self.store.run(
                "INSERT INTO pending(id, kind, project_id, topic_id, delivery_id, profile, hermes_request_id, payload, state, "
                "resolution, resolved_by, created_at, resolved_at) VALUES (?, 'approval', ?, ?, ?, ?, ?, ?, 'resolved', ?, 'auto', ?, ?)",
                (pending_id, d["project_id"], topic_id, d["id"], profile, ev.get("request_id"), json.dumps(payload),
                 resolution, now, now),
            )
            requested = self.views.pending_by_id(pending_id)
            requested["state"] = "pending"
            self.bus.emit("approval.requested", {"pending": requested})

            async def send() -> None:
                try:
                    await self._call(self.runner.respond_approval, ref, str(ev.get("request_id")), "once")
                except Exception:
                    # 전하지 못한 허락은 허락이 아니다. 차례는 Hermes에서 계속 기다리므로 카드를 되돌려 사용자가 답하게 한다.
                    # 그 사이 차례가 이미 끝났으면(사용자 중단) 여기서 닫는다
                    self.reopen_pending(pending_id, resolution=resolution, resolved_at=now)
                    self.announcer.agent(d["project_id"], profile, topic_id)
                    self.announcer.topic(topic_id)
                    return
                if self.head is not None:
                    self.head.status_changed(topic_id)
                self.bus.emit(
                    "approval.resolved",
                    {"pending_id": pending_id, "topic_id": topic_id, "profile": profile, "delivery_id": d["id"],
                     "choice": "allow_once", "resolved_by": "auto", "resolved_at": now},
                )

            await self.deliver_answer(d["id"], send)
            return
        self.store.run(
            "INSERT INTO pending(id, kind, project_id, topic_id, delivery_id, profile, hermes_request_id, payload, state, created_at) "
            "VALUES (?, 'approval', ?, ?, ?, ?, ?, ?, 'pending', ?)",
            (pending_id, d["project_id"], topic_id, d["id"], profile, ev.get("request_id"), json.dumps(payload), now),
        )
        if self.head is not None:
            self.head.status_changed(topic_id)
        self.bus.emit("approval.requested", {"pending": self.views.pending_by_id(pending_id)})
        self.announcer.agent(d["project_id"], profile, topic_id)
        self.announcer.topic(topic_id)
        consent = getattr(self, "vault_consent", None)
        if payment and consent is not None and not d["follow_up_of"]:  # 후속 차례는 금고를 쓸 수 없다(6절 **후속 답**)
            # 헤드 대화창의 카드 입력 허용 카드. 실패해도 직원 화면의 거절은 그대로 쓸 수 있다.
            try:
                await consent(pending_id, ref, request_id, topic_id, d["id"], ev.get("command"))
            except Exception:  # noqa: BLE001
                log.warning("카드 입력 허용 카드를 만들지 못했습니다.")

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

    async def deliver_answer(self, delivery_id: str, send: Callable[[], Awaitable[None]]) -> None:
        """허락·질문의 답을 Hermes로 보내 결과를 정한다. `send`는 보내기와 그 뒤처리(실패하면 `reopen_pending`, 이벤트)다.
        대기 행을 `resolved`로 적은 뒤 `await` 없이 이어서 부른다.

        결과가 정해지기 전의 `resolved`는 아직 전해졌는지 모르는 값이다. 그동안 전달이 끝나면(사용자 중단) 헤드에 알리는 일만
        미뤘다가 마지막 답의 결과가 정해진 뒤 한 번 알린다. 그래야 보고 글의 허락·질문 수가 저장된 결과와 같다.
        부른 쪽이 취소돼도 보내는 스레드는 멈추지 않으므로, `send`는 따로 도는 작업에서 끝까지 간다."""
        self._answering[delivery_id] += 1
        failure = await asyncio.shield(self._spawn(self._settle_answer(delivery_id, send)))
        if failure is not None:
            raise failure

    async def _settle_answer(self, delivery_id: str, send: Callable[[], Awaitable[None]]) -> Exception | None:
        """`deliver_answer`의 안쪽 작업. 실패는 던지지 않고 돌려준다(부른 쪽이 취소됐으면 받을 곳이 없다).

        이 작업이 취소되는 때는 플러그인이 꺼질 때(`shutdown`)뿐이다. 결과를 모르므로 보내는 중으로 남겨 헤드에 알리지 않고,
        보고는 다음 시작의 `Head.catch_up`이 만든다."""
        failure: Exception | None = None
        try:
            await send()
        except Exception as exc:  # noqa: BLE001
            log.warning("허락·질문의 답을 전하지 못했습니다: %s", type(exc).__name__)
            failure = exc
        self._answering[delivery_id] -= 1
        if not self._answering[delivery_id]:
            del self._answering[delivery_id]
            if delivery_id in self._head_waits:
                self._head_waits.remove(delivery_id)
                self._tell_head(delivery_id)
        return failure

    def reopen_pending(self, pending_id: str, *, resolution: str, resolved_at: str, payload: str | None = None) -> bool | None:
        """Hermes에 전하지 못한 응답의 대기 항목을 되돌린다. 다시 답할 수 있게 열렸으면 `True`, 닫았으면 `False`,
        되돌릴 것이 없었으면 `None`.

        그 응답이 적은 `resolution`(저장한 글자 그대로)과 `resolved_at`이 남아 있을 때만 되돌려, 다른 응답이 정한 결과를 바꾸지 않는다.
        같은 초에 같은 내용으로 답한 다른 시도는 구별하지 못한다. 응답 API는 먼저 적은 쪽만 보내고 나머지는 409라 그런 호출이 없다.
        `payload`를 주면 요청 내용도 그대로여야 한다(그 사이 결제 제한이 붙은 요청은 건드리지 않는다).
        응답을 보내는 사이 그 전달이 끝났으면(사용자 중단) 다시 열지 않고 끝난 턴의 다른 대기처럼 `timeout`으로 닫는다:
        `_finish`는 그때 `resolved`이던 이 항목을 지나쳤으므로 여기서 닫지 않으면 끝난 일의 카드가 남는다.
        """
        with self.store.txn():
            restored = self.store.run(
                "UPDATE pending SET state = 'pending', resolution = NULL, resolved_by = NULL, resolved_at = NULL "
                "WHERE id = ? AND state = 'resolved' AND resolution = ? AND resolved_at = ?"
                + ("" if payload is None else " AND payload = ?"),
                (pending_id, resolution, resolved_at, *(() if payload is None else (payload,))),
            )
            if restored.rowcount != 1:
                return None
            row = self.store.one("SELECT * FROM pending WHERE id = ?", (pending_id,))
            state = self.store.scalar("SELECT state FROM deliveries WHERE id = ?", (row["delivery_id"],))
            if state not in (None, "done", "failed"):
                if row["kind"] == "approval" and self.head is not None:
                    self.head.status_changed(row["topic_id"])
                return True
            self.resolve_timeout(row)
        return False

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
            if self.head is not None:
                self.head.status_changed(row["topic_id"])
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
    async def _search_photo(self, d: Any, ref: SessionRef, revision: int, digest: str,
                            target_digest: str | None) -> Photo | None:
        """다른 전달이 끝나거나 중단되는 동안에도 원래 답에만 사진을 붙인다.

        인증 화면과 저장 사진의 분리(설계 4.6): (1) 찍기 전에 발급 세대 표(`screen_ticket`)를 받고, (2) 찍힌 문서와 함께 그림을
        받고, (3) 돌려주기 직전에 `screen_allowed`를 확인한다. 카드는 다른 스레드에서 발급되므로 같은 확인을 함께 돌려주고,
        `_finish`가 첨부를 저장한 뒤 한 번 더 불러 어긋나면 방금 만든 첨부를 지운다(결제 화면 사진과 같은 순서).
        """
        from .head import browser_cdp, search_screen
        from .head.secure_input import browser_key

        screens = getattr(self, "secure_inputs", None)
        if screens is None:  # 보호 표식을 확인할 수 없으면 찍지 않는다
            return None

        def current() -> bool:
            mem = self.head.mem
            state = mem.state()
            return (state.profile == ref.profile and state.revision == revision
                    and d["id"] not in self._interrupting
                    and mem.secure_input_topic(ref.profile, ref.hermes_session_id, d["id"]) == d["topic_id"]
                    and not mem.delegations_linked(d["id"])
                    and not self.store.scalar("SELECT 1 FROM deliveries WHERE steer_of=? LIMIT 1", (d["id"],)))

        try:
            async with asyncio.timeout(SEARCH_PHOTO_TIMEOUT):
                if not current():
                    return None
                endpoint = await asyncio.to_thread(browser_cdp.cdp_url_for, ref.profile)
                if not endpoint or not current():
                    return None
                ticket = await screens.screen_ticket(endpoint)
                if ticket is None or not current():
                    return None
                shot = await search_screen.capture_search(endpoint, digest, target_digest)
                if not (isinstance(shot, tuple) and len(shot) == 2):
                    return None
                photo, document = shot

                def allowed() -> bool:
                    return screens.screen_allowed(ticket, document)

                if (photo and endpoint == await asyncio.to_thread(browser_cdp.cdp_url_for, ref.profile)
                        and current() and browser_key(document[0]) == browser_key(endpoint) and allowed()):
                    return photo, allowed
        except Exception:
            # 설정, 대상 검증 또는 촬영 실패는 답변 실패가 아니다. 주소와 예외 원문은 기록하지 않는다.
            pass
        return None

    def _pop_result_photo(self, delivery_id: str) -> Photo | None:
        """사용자가 부탁한 결과 사진(계약 1.9.1절 **결과 사진**). 꺼내면 지워지므로 붙이지 않으면 버려진다."""
        photos = getattr(self, "result_photos", None)
        return photos.pop(delivery_id) if photos is not None else None

    def _drop_photo(self, topic_id: str, reply_id: str, name: str) -> None:
        """저장하는 사이 카드가 발급됐다(곧바로 닫혔어도, 설계 4.6). 방금 `name`으로 붙인 사진의 행·연결·파일을 지운다."""
        raw = self.store.scalar("SELECT attachment_ids FROM messages WHERE id = ?", (reply_id,))
        try:
            ids = json.loads(raw) if raw else []
        except ValueError:
            ids = []
        ids = [aid for aid in ids if isinstance(aid, str)
               and self.store.scalar("SELECT 1 FROM attachments WHERE id = ? AND topic_id = ? AND name = ?",
                                     (aid, topic_id, name))]
        if not ids:
            return
        with self.store.txn():
            self.store.run("UPDATE messages SET attachment_ids = NULL WHERE id = ?", (reply_id,))
            for aid in ids:
                self.store.run("DELETE FROM attachments WHERE id = ?", (aid,))
        attachments.remove_files(self.store, ids)

    def _on_completed(self, d: Any, ev: dict[str, Any], accumulated: str, plan: context_attach.ContextPlan | None,
                      photo: Photo | None = None, at: str | None = None,
                      artifacts: dict[str, FileBlob | FileRejected] | None = None) -> None:
        usage = ev.get("usage") or {}
        self._store_usage(d["topic_session"], usage.get("used"), usage.get("limit"))
        status = ev.get("status")
        text = ev.get("text") or accumulated
        tokens = _turn_tokens(ev.get("tokens"))
        if status == "complete":
            self._finish(d["id"], message_state="completed", delivery_state="done", error_code=None, error_message=None, text=text, plan=plan,
                         tokens=tokens, photo=photo, at=at, artifacts=artifacts)
            # 완료 처리가 끝난 뒤 헤드 기억 정리를 예약한다(헤드 쪽 실패는 완료에 영향이 없다). 시크릿 대화는 정리하지 않는다
            if self.head is not None and not secret_mod.is_secret(self.store, d["topic_id"]):
                self.head.completed(d["topic_id"])
        elif status == "interrupted" and d["id"] in self._interrupting:
            # 이 플러그인이 중단을 보내는 중이다(`interrupt`가 표시해 둠): 그 중단과 같은 결과이고 아직 보내지 않은 steer도 함께 닫는다.
            self._finish(d["id"], message_state="cancelled", delivery_state="failed", error_code="interrupted",
                         error_message=STOPPED_BY_USER, text=text, plan=plan, close_pending_steers=True, tokens=tokens, at=at)
        else:
            error = "Hermes가 작업을 멈췄습니다" if status == "interrupted" else ev.get("error") or "Hermes가 오류로 턴을 끝냈습니다."
            self._finish(d["id"], message_state="failed", delivery_state="failed", error_code="hermes_error",
                         error_message=error, text=text, plan=plan, tokens=tokens, at=at)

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
        close_pending_steers: bool = False,
        tokens: int | None = None,
        notify_head: bool = True,
        release_wake: bool = False,
        photo: Photo | None = None,
        at: str | None = None,
        artifacts: dict[str, FileBlob | FileRejected] | None = None,
    ) -> None:
        """전달을 끝낸다: 활동을 닫고, 직원 답 메시지와 전달을 닫고 `message.completed` → `agent.status` → `topic.updated`를 낸다.

        끼워 넣은(steer) 전달이 이 답에 붙어 있으면 같은 결과로 함께 닫는다(자기 답 메시지가 없는 그 전달은 `_close_steered`로만 닫는다).
        `tokens`는 완료 이벤트가 알려 준 이 턴의 토큰 수이고 이 전달 행에만 저장한다(끼워 넣은 전달과 완료 이벤트 없이 닫힌 전달은 NULL,
        계약 2절 '턴 토큰 측정'). `at`은 놓친 답이 Hermes에서 끝난 시각이고, 없으면 지금이다. 순서값(`finished_ord`·`completed_ord`)은 시각과 관계없이 HEJO가 끝낸 순서다.
        `artifacts`는 답에서 아티팩트를 찾아 저장할 때만 준다(읽어 둔 파일, 없으면 빈 dict). `photo`는 검색 결과 사진이다.
        """
        self.devices.cancel(delivery_id)
        result_photo = self._pop_result_photo(delivery_id)  # 어떻게 끝나든 꺼내 메모리에 남기지 않는다
        d = self.store.one("SELECT * FROM deliveries WHERE id = ?", (delivery_id,))
        if d is None or d["state"] in ("done", "failed"):
            return
        if d["follow_up_of"] and d["reply_message_id"] is None:  # 보일 내용이 없던 후속 전달: 어떻게 끝나든 행을 지운다
            if not self._delegated(delivery_id):
                self._drop_follow_up(d, stopped=message_state == "cancelled" and error_code == "interrupted"
                                     and error_message in (STOPPED_BY_USER, STOPPED_ON_SCREEN))
                return
            self._open_reply(d)
            d = self.store.one("SELECT * FROM deliveries WHERE id = ?", (delivery_id,))
        paid = getattr(self, "vault_payment_finished", None)
        if paid is not None and not d["steer_of"]:
            # 카드 입력을 허용한 직원 전달이 끝났다: 결제 후 화면을 한 번 찍어 위임 보고에 붙인다.
            job = paid(delivery_id)
            if job is not None:
                self._spawn(job)
        # 응답 없이 남은 대기 항목은 닫는다(끝난 턴에 열린 요청이 있을 수 없다).
        for row in self.store.all("SELECT * FROM pending WHERE delivery_id = ? AND state = 'pending'", (delivery_id,)):
            self.resolve_timeout(row)
        st = self._streams.pop(delivery_id, None)
        if st is not None:  # 실패·중단으로 끝나면 붙잡아 둔 앞부분을 받은 그대로 남긴다(완성된 표식 줄은 떼고 적용, 9.5절 9번)
            self._flush_mark(d, st)
        if st and st.split_pending:
            shown = self.store.scalar("SELECT text FROM messages WHERE id=?", (st.reply_id,))
            if message_state != "completed" or (text and text.strip() and shown != text):
                if message_state != "completed":
                    self._close_activities(d, st.reply_id, failed=True)
                    if text == shown:
                        text = None
                self._split_reply(d, st)
        if st and text and text.strip():
            self._first_public(d, st, notify=False)
        reply = self.store.one("SELECT * FROM messages WHERE id = ?", (st.reply_id if st else d["reply_message_id"],))
        if st and text and text != reply["text"] and reply["text"].strip():
            # 앞부분 전체를 제외한 나머지가 현재 조각과 일치할 때만 합쳐 온 답이다.
            # 도구 뒤의 독립적인 보고가 같은 인사로 시작하는 경우에는 자르지 않는다.
            rest = text
            for part in self.store.all(
                    "SELECT text FROM messages WHERE topic_id=? AND reply_part_of=? ORDER BY seq", (d["topic_id"], delivery_id)):
                if not part["text"] or not rest.startswith(part["text"]):
                    break
                rest = rest[len(part["text"]):].lstrip("\r\n")
            else:
                if rest == reply["text"] or (st.whole and rest.startswith(reply["text"])):
                    text = rest
        session = self.store.one("SELECT * FROM topic_sessions WHERE id = ?", (d["topic_session"],))
        self._close_activities(d, reply["id"], failed=message_state != "completed")
        self._plans.pop(delivery_id, None)
        now = at or self.store.now_ts()
        photo_name = "검색 결과.jpg"
        if result_photo is not None and message_state == "completed" and result_photo[1]():
            photo, photo_name = result_photo, "결과 화면.jpg"  # 부탁한 사진이 검색 결과 사진보다 먼저다
        image, allowed = photo or (None, None)
        with attachments.reply_transaction(self.store, d["topic_id"], reply["id"], image, photo_name):
            if release_wake:
                # 전달 종료와 함께 묶음을 풀어 완료 통지 전에 꺼져도 실패 정산에 들어가지 않게 한다.
                self.head.reminders.release(d["head_wake"])
            ordinal = self.store.next_ord()
            final_text = reply["text"] if text is None else text
            published = False
            if message_state == "completed":
                published = choice_cards.publish_run(self.store, d["recipient_profile"], None, delivery_id,
                                                      d["topic_id"], None, reply["id"], now) > 0
                if published and (not final_text.strip() or follow_up.is_silence(final_text)):
                    final_text = choice_cards.CARD_TEXT
            else:
                choice_cards.discard_run(self.store, d["recipient_profile"], None, delivery_id)
            # 끼워 넣기 전후를 이은 본문은 도구 앞말도 이미 담고 있다. 마지막 보고만 남을 때만 분리한다.
            preludes = reply["preludes"]
            if preludes and final_text != reply["text"]:
                parts = json.loads(preludes)
                for part in parts:
                    part["in_text"] = False
                preludes = json.dumps(parts, ensure_ascii=False)
            self.store.run(
                "UPDATE messages SET text = ?, preludes = ?, state = ?, error_code = ?, error_message = ?, completed_at = ?, "
                "completed_ord = ?, follow_input_id = COALESCE(?, follow_input_id) WHERE id = ?",
                (final_text, preludes, message_state, error_code, error_message, now, ordinal,
                 st.follow_input_id if st and d["follow_up_of"] else None, reply["id"]),
            )
            self.store.run(
                "UPDATE deliveries SET state = ?, error_code = ?, error_message = ?, finished_at = ?, finished_ord = ?, tokens = ? WHERE id = ?",
                (delivery_state, error_code, error_message, now, ordinal, tokens, delivery_id),
            )
            # 통화 앞부분은 마지막 답과 함께 닫고, 종료 이벤트는 마지막 답부터 보낸다.
            voice_parts = self.store.all(
                "SELECT id FROM messages WHERE topic_id=? AND reply_part_of=? AND state='streaming'",
                (d["topic_id"], delivery_id)) if reply["voice"] else []
            for part in voice_parts:
                self.store.run("UPDATE messages SET state='completed', completed_at=? WHERE id=?", (now, part["id"]))
            self._touch_topic(d["topic_id"], now)
            if plan is not None:  # Hermes 턴이 실제로 돌았을 때만 이 세션이 본 범위를 올린다
                seen = context_attach.next_last_seen_seq(
                    self.store, d["topic_id"], d["recipient_profile"], session["last_seen_seq"], d["message_id"], reply["seq"], plan
                )
                self.store.run("UPDATE topic_sessions SET last_seen_seq = ? WHERE id = ?", (seen, session["id"]))
        self._pop_result_photo(delivery_id)  # 위에서 꺼낸 뒤 전달이 닫히기 전에 찍힌 사진. 닫힌 뒤의 것은 도구가 스스로 버린다
        if allowed is not None and not allowed():  # 카드는 다른 스레드에서 발급되므로 저장 뒤 한 번 더 본다
            self._drop_photo(d["topic_id"], reply["id"], photo_name)
        if artifacts is not None:  # 답 저장과 다른 트랜잭션이라 여기서 실패해도 답은 완료로 남는다
            intake.record_reply(self.artifacts, topic_id=d["topic_id"], profile=d["recipient_profile"], message_id=reply["id"],
                                text=final_text, blobs=artifacts)
        self.bus.emit(
            "message.completed",
            {"topic_id": d["topic_id"], "message": self.views.message_by_id(reply["id"]),
             "delivery": self.views.delivery_by_id(delivery_id), "context": self._context_info(d["topic_session"])},
        )
        for part in voice_parts:
            self._snapshot(d, part["id"])
        for steered in self.store.all("SELECT * FROM deliveries WHERE steer_of = ? AND state = 'running' ORDER BY seq", (delivery_id,)):
            if steered["seq"] > d["seq"] and not close_pending_steers and steered["id"] not in self._steer_accepted:
                if steered["id"] not in self._steer_pending:
                    self._fail_steer(steered, notify_head=notify_head)  # 발송 실패 때 DB 잠금으로 실패 처리도 못 했다.
                continue
            self._close_steered(steered, delivery_state, error_code, error_message)
        live = self._live.pop(delivery_id, None)
        if live is not None:
            live.set()  # 끼워 넣기를 기다리던 작업을 깨운다
        self.announcer.agent(d["project_id"], d["recipient_profile"], d["topic_id"])
        if not self.announcer.topic(d["topic_id"]) and published:
            dev_announce.emit_dev(self.bus, self.views, d["topic_id"])
        # 시작 복구(`recover`)는 이벤트 루프가 없어 헤드에 알리지 않고 `Head.catch_up`이 맡는다.
        if notify_head:
            if delivery_id in self._answering:
                self._head_waits.add(delivery_id)  # 보내는 중인 답의 결과가 정해지면 `_settle_answer`가 알린다
            else:
                self._tell_head(delivery_id)

    def _tell_head(self, delivery_id: str) -> None:
        """전달이 끝났다(done·failed): 헤드가 넘긴 일이면 보고 전달을 만들고, 보고 전달이면 위임을 닫는다(6절 **위임과 자동 보고**).
        헤드 쪽 실패는 이 전달의 완료에 영향이 없다."""
        if self.head is None:
            return
        try:
            self.head.finished(delivery_id)
            # 원래 주제의 기다림(`Topic.waiting_on`)이 바뀌었으면 알린다. 보고 전달을 만들었으면 그 시작이 이미 알려 같은 값이다.
            for topic_id in self.head.waiting_origins(delivery_id):
                self.announcer.topic(topic_id)
        except Exception:  # noqa: BLE001
            log.exception("위임 보고를 처리하지 못했습니다.")

    def _close_steered(self, d: Any, delivery_state: str, error_code: str | None, error_message: str | None) -> None:
        """끼워 넣은 전달을 닫고 같은 답 메시지로 `message.completed`를 한 번 더 낸다(전달만 다르다)."""
        now = self.store.now_ts()
        with self.store.txn():
            self.store.run("DELETE FROM meta WHERE key=?", (_STEER_RECEIPT + d["id"],))
            ordinal = self.store.next_ord()
            changed = self.store.run(
                "UPDATE deliveries SET state = ?, error_code = ?, error_message = ?, finished_at = ?, finished_ord = ? "
                "WHERE id = ? AND state = 'running'",
                (delivery_state, error_code, error_message, now, ordinal, d["id"]),
            ).rowcount
        if not changed:
            return
        self._settle_steer(d["id"])
        self._steer_accepted.discard(d["id"])
        self.devices.cancel(d["id"])
        self.bus.emit(
            "message.completed",
            {"topic_id": d["topic_id"], "message": self.views.message_by_id(d["reply_message_id"]),
             "delivery": self.views.delivery_by_id(d["id"]), "context": self._context_info(d["topic_session"])},
        )
        self.announcer.agent(d["project_id"], d["recipient_profile"], d["topic_id"])
        self.announcer.topic(d["topic_id"])

    # -- 끼워 넣기(steer) ---------------------------------------------------------------------------------------
    def _fail_steer(self, d: Any, *, own_reply: bool = False, notify_head: bool = True) -> None:
        """접수 여부가 불명확하다. 앞 답과의 연결은 남기되 별도 답 생성과 실패를 한 번에 저장한다."""
        with self.store.txn():
            if not own_reply:
                self._open_reply(d)
            self._finish(d["id"], message_state="failed", delivery_state="failed", error_code="hermes_unavailable",
                         error_message="연결이 끊겨 전해졌는지 확인하지 못했어요. 다시 시도해 주세요.", text=None, notify_head=False)
            self.store.run("DELETE FROM meta WHERE key=?", (_STEER_RECEIPT + d["id"],))
        if notify_head:
            self._tell_head(d["id"])

    def _detach_steer(self, delivery_id: str, *, after: str | None = None, recovering: bool = False) -> None:
        """끼워 넣지 못한 전달을 줄 선 일반 전달로 바꾼다. `after`는 아직 이어질 수 있는 앞 답의 전달이다. 자기 차례가 시작될 때까지
        `steer_of`로 남겨, 그 답을 하는 중에 사용자가 말을 더했음을 안다(계약 1.9.1절 **푸시 요청** 조건 1)."""
        self._settle_steer(delivery_id)
        with self.store.txn():
            self.store.run("UPDATE deliveries SET state = 'queued', reply_message_id = NULL, started_at = NULL, steer_of = ? WHERE id = ?",
                           (after, delivery_id))
            self.store.run("DELETE FROM meta WHERE key=?", (_STEER_RECEIPT + delivery_id,))
        self.devices.resolve_steer(delivery_id, accepted=False)
        # 주 응답 상태는 그대로여도 끼워 넣기가 일반 대기열로 옮겨졌다.
        topic_id = self.store.scalar("SELECT topic_id FROM deliveries WHERE id=?", (delivery_id,))
        if topic_id and not recovering:
            self.announcer.topic(topic_id, takeoff_allowed=False, queue_changed=True)

    async def _run_steer(self, delivery_id: str) -> None:
        """진행 중인 답에 사용자 메시지를 끼워 넣는다. 그 답이 끝나면 `_finish`가 이 전달도 같은 결과로 닫는다.
        Hermes가 거절하면 그 답 뒤에 일반 전달로 보내고, 연결이 끊겨 전해졌는지 모르면 자기 답을 실패로 닫아 다시 시도하게 한다."""
        try:
            d = self.store.one("SELECT * FROM deliveries WHERE id = ?", (delivery_id,))
            primary_id = d["steer_of"]
            live = self._live.get(primary_id)
            if live is not None and not live.is_set():
                await live.wait()  # 앞 전달의 Hermes 턴이 시작될 때까지(끝나도 깨어난다)
            lost = await self._withdrawn(d["topic_id"], d["recipient_profile"])
            d = self.store.one("SELECT * FROM deliveries WHERE id = ?", (delivery_id,))
            if d is None or d["state"] != "running":
                return  # 그 사이 중단됨
            primary = self.store.one("SELECT * FROM deliveries WHERE id = ?", (primary_id,))
            if primary is None or primary["state"] != "running" or lost:
                # 진행 중이던 답이 이미 끝났다: 일반 전달(queue)처럼 처음부터 시작한다. 개발팀장에게 건넨 기억을 거뒀을 때도 그 글이 남은
                # 세션에 끼워 넣지 않고, 앞 답이 끝난 뒤 새 세션으로 보낸다.
                self._detach_steer(delivery_id, after=None if lost else primary_id)
                if lost:                               # 앞 답이 끝날 때까지 기다리는 전달이 됐다
                    self.announcer.agent(d["project_id"], d["recipient_profile"], d["topic_id"])
                    self.announcer.topic(d["topic_id"])
                await self._run_delivery(delivery_id)
                return
            user_msg = self.store.one("SELECT * FROM messages WHERE id = ?", (d["message_id"],))
            session = self.store.one("SELECT * FROM topic_sessions WHERE id = ?", (d["topic_session"],))
            stream = self._streams.get(primary_id)
            redirect = (user_msg["written_by"] == "user" and not user_msg["voice"] and not user_msg["head_route"]
                        and not format_guide._customer_topic(self.store, d["topic_id"]))
            ref = SteerRef(d["recipient_profile"], session["hermes_session_id"], primary_id,
                           stream.admission_id if stream else None, redirect=redirect)
            try:
                files = self._runner_attachments(user_msg)

                marked = False

                def sending() -> None:
                    nonlocal marked
                    # 첨부·연결을 기다린 뒤 송신 직전이다. 중단된 글이나 끝난 앞 답에는 보내지 않는다.
                    with self.store.txn():
                        if marked:  # redirect 미지원으로 steer를 보내기 직전에도 중단 여부를 확인한다.
                            if not self._is_open(delivery_id) or not self._is_open(primary_id):
                                raise HermesError("끼워 넣을 차례가 끝났습니다.")
                            return
                        changed = self.store.run(
                            "UPDATE deliveries SET started_at=? WHERE id=? AND state='running' AND steer_of=? AND started_at IS NULL "
                            "AND EXISTS (SELECT 1 FROM deliveries p WHERE p.id=deliveries.steer_of AND p.state='running' "
                            "AND p.reply_message_id=deliveries.reply_message_id)", (self.store.now_ts(), delivery_id, primary_id))
                        if not changed.rowcount:
                            raise HermesError("끼워 넣을 차례가 끝났습니다.")
                        self.store.run("INSERT INTO meta(key, value) VALUES (?, 'sending')", (_STEER_RECEIPT + delivery_id,))
                        marked = True

                await self._call(self.runner.steer, ref, user_msg["text"], files, sending)
            except HermesError:
                if self._is_open(delivery_id):  # 보내는 사이 중단되지 않았다
                    self._detach_steer(delivery_id, after=primary_id)
                    await self._run_delivery(delivery_id)
                return
            except (HermesUnavailable, TimeoutError, sqlite3.Error):
                if self._is_open(delivery_id):
                    self._fail_steer(d)
                return
            else:
                # 접수 응답을 받았다. 기록을 못 해도 앞 답이 이미 끝났는지 아래에서 반드시 확인한다.
                if not self._is_open(delivery_id):
                    return
                self._steer_accepted.add(delivery_id)
                if redirect and stream:
                    self._begin_redirect(stream)
                try:
                    self.store.run("UPDATE meta SET value='accepted' WHERE key=?", (_STEER_RECEIPT + delivery_id,))
                except sqlite3.Error:
                    log.warning("끼워 넣기 접수 확인을 저장하지 못했습니다. delivery=%s", delivery_id)
            primary = self.store.one("SELECT * FROM deliveries WHERE id = ?", (primary_id,))
            d = self.store.one("SELECT * FROM deliveries WHERE id = ?", (delivery_id,))
            if d["state"] == "running" and primary["state"] == "running":
                self.devices.resolve_steer(delivery_id, accepted=True)
            if d["state"] == "running" and primary["state"] in ("done", "failed"):
                # 보내는 사이에 앞 답이 끝났다: 그 결과를 따라 닫는다.
                self._close_steered(d, primary["state"], primary["error_code"], primary["error_message"])
        except asyncio.CancelledError:
            raise
        except Exception:  # pragma: no cover - 방어
            log.exception("끼워 넣기 실패")
        finally:
            self._settle_steer(delivery_id)

    # -- 중단 ---------------------------------------------------------------------------------------------------
    async def interrupt(self, topic_id: str, profiles: list[str] | None) -> list[str]:
        """주제의 진행 중(`running`) 전달을 중단한다. 대기 중(`queued`) 전달은 건드리지 않는다. 중단한 전달 id를 돌려준다.

        Hermes에는 세션마다 한 번 `interrupt`를 부르고, 그 세션의 진행 중 전달(끼워 넣은 것 포함)을 `failed`(`interrupted`),
        답 메시지를 `cancelled`로 닫는다. 이어 대기하던 전달은 잠금이 풀리는 대로(Hermes 턴이 끝나면) 시작한다.

        한 경로로 닫는다: Hermes를 부르기 **전에** 대상을 `_interrupting`에 표시한다. Hermes 호출을 기다리는 사이 스트림의
        `completed(interrupted)`가 먼저 처리되면 `_on_completed`가 그 표시를 보고 아직 보내지 않은 steer까지 닫는다. 호출이 끝나면
        `_finish`(이미 닫혔으면 아무것도 안 함)를 부르고, 어느 쪽이 닫았든 `interrupted`로 끝난 전달을 돌려준다. Hermes가 오류로
        답하면 표시만 지우고 전달은 진행 중으로 남는다(예외는 호출한 쪽이 502로 바꾼다). Hermes에 닿지 않으면 화면에서만 닫는다.

        후속 전달과 그 뒤에서 기다리는 내 질문이 함께 진행 중이면 둘 다 멈춘다. 러너의 `interrupt` 한 번이 실행 중인 차례와
        시작 전인 차례를 모두 멈추므로 세션마다 한 번만 부른다. 답이 없던 후속 전달은 행이 지워지고 돌려주는 목록에도 없다.
        """
        rows = self.store.all(
            "SELECT * FROM deliveries WHERE topic_id = ? AND state = 'running' AND steer_of IS NULL ORDER BY seq", (topic_id,)
        )
        targets = [r for r in rows if profiles is None or r["recipient_profile"] in profiles]
        for topic_session in dict.fromkeys(r["topic_session"] for r in targets):
            await self._interrupt_session(topic_session, [r for r in targets if r["topic_session"] == topic_session])
        interrupted: list[str] = []
        for primary in targets:
            primary_id = primary["id"]
            current = self.store.one("SELECT state, error_code FROM deliveries WHERE id = ?", (primary_id,))
            if current is None or current["state"] != "failed" or current["error_code"] != "interrupted":
                continue  # 답 없이 지워진 후속 전달이거나, 중단이 닿기 전에 스스로 끝남(완료·오류)
            interrupted.append(primary_id)
            interrupted.extend(r["id"] for r in self.store.all(
                "SELECT id FROM deliveries WHERE steer_of = ? AND state = 'failed' AND error_code = 'interrupted' ORDER BY seq",
                (primary_id,)))
        return interrupted

    async def _interrupt_session(self, topic_session: str, rows: list[Any]) -> None:
        """한 세션의 진행 중 전달 `rows`를 Hermes 중단 한 번으로 멈추고 닫는다."""
        ids = [r["id"] for r in rows]
        # 보고 전달이면 Hermes에 중단을 보내기 **전에** 사용자 중단 표시를 적는다(실패로 끝난 보고와 저장 값만으로 가른다).
        # 중단 호출이 실패해 전달이 계속 돌면 표시를 되돌린다(6절 **위임과 자동 보고**의 중단과 복구).
        relays = [r["id"] for r in rows if r["head_relay"]] if self.head is not None else []
        unreachable = False
        self._interrupting.update(ids)
        try:
            for delivery_id in ids:
                self.devices.cancel(delivery_id)
            for delivery_id in relays:
                self.head.stopping(delivery_id, True)
            session = self.store.one("SELECT * FROM topic_sessions WHERE id = ?", (topic_session,))
            if session["hermes_session_id"] is not None:
                ref = SessionRef(profile=rows[0]["recipient_profile"], hermes_session_id=session["hermes_session_id"])
                try:
                    await self._call(self.runner.interrupt, ref)
                except HermesUnavailable:
                    unreachable = True
                except BaseException:
                    for delivery_id in relays:
                        self.head.stopping(delivery_id, False)
                    raise
            for delivery_id in ids:
                self._finish(
                    delivery_id, message_state="cancelled", delivery_state="failed", error_code="interrupted",
                    error_message=STOPPED_ON_SCREEN if unreachable else STOPPED_BY_USER, text=None, close_pending_steers=True,
                    plan=self._plans.get(delivery_id),  # Hermes 턴이 시작됐다면 그 세션이 본 범위를 올린다
                )
            if unreachable:  # 다시 붙기를 기다리는 작업이 세션 잠금을 계속 잡지 않게 한다
                for task in self._tasks:
                    if task.get_name() in ids:
                        task.cancel()
        finally:
            self._interrupting.difference_update(ids)

    # -- 복구 ---------------------------------------------------------------------------------------------------
    def recover(self) -> None:
        """플러그인이 다시 시작될 때: 이전 실행에서 끝나지 못한 전달을 이어 들을 준비를 한다(계약 10절 **재시작과 전달**).

        Hermes는 플러그인이 꺼진 동안에도 차례를 이어 돌리므로 일반 전달은 닫지 않고 `_unfinished`에 담는다. `bind_loop`가 돌던 것부터
        같은 전달 번호로 시작한다. 대기 항목은 닫고(Hermes가 아직 기다리는 허락·질문은 이어 들을 때 다시 온다) 후속 전달도 닫는다.
        """
        stale = self.store.all("SELECT * FROM deliveries WHERE state IN ('queued','running')")
        for row in self.store.all("SELECT * FROM pending WHERE state = 'pending'"):
            self.resolve_timeout(row)
        for d in self.store.all(
            "SELECT s.*, p.seq AS parent_seq, p.reply_message_id AS parent_reply, p.error_code AS parent_error, m.value AS receipt, "
            "r.message_id AS first_event, u.attachment_ids FROM deliveries s JOIN deliveries p ON p.id=s.steer_of "
            "JOIN messages u ON u.id=s.message_id LEFT JOIN answer_ratings r ON r.message_id=p.reply_message_id "
            "LEFT JOIN meta m ON m.key=? || s.id WHERE s.state='running' ORDER BY s.seq", (_STEER_RECEIPT,)
        ):
            own_reply = d["reply_message_id"] != d["parent_reply"]
            if not own_reply and d["seq"] < d["parent_seq"]:
                continue  # 묶음은 대표의 제출 번호 하나로만 복구한다.
            if not own_reply and d["parent_error"] == "interrupted":
                continue  # 사용자 중단 직후 종료됐다. 아직 발송 전인 글도 아래에서 앞 답과 함께 닫는다.
            # 옛 판은 저장과 동시에 시작 시각을 적었지만 첫 이벤트 때 평가 행을 만들기 전까지는 발송할 수 없었다.
            # 그 뒤의 글은 첨부 준비 도중이었는지 알 수 없어, 첨부 없는 옛 글만 종전대로 앞 답에 붙인다.
            legacy = d["receipt"] is None and d["started_at"] == d["created_at"]
            if own_reply:
                self._fail_steer(d, own_reply=True, notify_head=False)
            elif d["started_at"] is None or (legacy and not d["first_event"]):
                self._detach_steer(d["id"], after=d["steer_of"], recovering=True)
            elif d["receipt"] == "accepted" or (legacy and not d["attachment_ids"]):
                self._steer_accepted.add(d["id"])
            else:
                self._fail_steer(d, notify_head=False)
        for d in self.store.all("SELECT id FROM deliveries WHERE state = 'running' AND follow_up_of IS NOT NULL"):
            self._finish(d["id"], message_state="cancelled", delivery_state="failed", error_code="interrupted",
                         error_message=CLOSED_AT_START, text=None, notify_head=False)
        for d in self.store.all("SELECT s.*, p.state AS ended, p.error_code AS code, p.error_message AS message FROM deliveries s "
                                "JOIN deliveries p ON p.id = s.steer_of WHERE s.state = 'running' AND p.state IN ('done','failed')"):
            self._close_steered(d, d["ended"], d["code"], d["message"])  # 앞 답만 닫히고 꺼졌다
        self._unfinished = [d["id"] for d in self.store.all(
            "SELECT id FROM deliveries WHERE state = 'queued' OR (state = 'running' AND steer_of IS NULL) ORDER BY state = 'queued', seq")]
        for project_id, profile in {(d["project_id"], d["recipient_profile"]) for d in stale}:
            self.announcer.agent(project_id, profile, None)
        for topic_id in {d["topic_id"] for d in stale}:
            self.announcer.topic(topic_id)
