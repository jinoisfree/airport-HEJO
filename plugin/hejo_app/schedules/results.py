"""끝난 예약 실행을 HEJO 대화에 한 번만 넣는다(계약 6절 **예약**의 결과 넣기).

Hermes 읽기는 작업 스레드에서, DB 쓰기와 이벤트는 웹 루프에서 한다. 답의 내용은 로그에 남기지 않는다."""

from __future__ import annotations

import asyncio
import logging
import re
import unicodedata
from dataclasses import dataclass, field, replace
from datetime import timedelta

from .. import choice_cards
from ..announce import Announcer
from ..clock import Clock, parse_ts
from ..constants import HEAD_PROJECT_KIND
from ..dev_announce import emit_dev
from ..events import EventBus
from ..follow_up import MARKER_MAX_CHARS, SILENCE_MARKERS, canonical, is_silence, strip_edges, visible
from ..hermes_cron import CronRun, HermesCron
from ..ids import new_id
from ..store import Store
from ..views import Views
from .book import Book, Row
from .maker import Notice, linked_runs
from .signals import signal_target
from .timing import _when

log = logging.getLogger("hejo_app")

_UNREAD_LIMIT = timedelta(minutes=30)  # 이보다 오래 결과를 읽지 못하면 대화와 예약 화면에 알린다
FAILURE_MARKER = "[CRON_FAILURE]"     # Hermes `cron/scheduler_turn_verdict.py`
FAILED_TEXT = "예약한 일을 마치지 못했어요."
NO_ANSWER_TEXT = f"{FAILED_TEXT} 남긴 답이 없어요."
CHOICE_FAILED_TEXT = "고르기 카드를 준비하지 못했어요."


@dataclass
class _Unread:
    reason: str
    since: str
    told: set[str] = field(default_factory=set)  # 같은 장애 동안 안내를 남긴 대화


class Results:
    def __init__(self, store: Store, book: Book, cron: HermesCron, clock: Clock, bus: EventBus, views: Views, announcer: Announcer) -> None:
        self.store, self.book, self.cron, self.clock = store, book, cron, clock
        self.bus, self.views, self.announcer = bus, views, announcer
        self._unread: dict[tuple[str, str | None], _Unread] = {}
        # (예약, 연결 시각) → 이 실행보다 오래된 것은 모두 처리했다. 다시 켜면 옛 판에서 빠진 결과까지 확인한다.
        self._through: dict[tuple[str, str], str] = {}

    def unread_since(self, profile: str, job_id: str | None) -> str | None:
        """결과를 30분 넘게 읽지 못했으면 처음 못 읽은 시각. 아니면 `None`."""
        unread = self._unread.get((profile, job_id))
        return unread.since if unread and self.clock.now() - parse_ts(unread.since) > _UNREAD_LIMIT else None

    async def tick(self) -> None:
        """연결된 예약의 끝난 실행을 읽어 넣고, 오래 읽지 못한 예약은 대화에 알린다. 한 예약의 실패가 다른 예약을 막지 않는다."""
        staff: dict[str, list[Row]] = {}
        through: dict[tuple[str, str], str] = {}
        for row in self.book.linked():
            staff.setdefault(row.profile, []).append(row)
        for profile, rows in staff.items():
            runs, checked = await asyncio.to_thread(self._read, rows)
            failed: set[str] = set()
            for job_id, run in runs:
                if job_id in failed:
                    continue
                try:
                    self._take(profile, job_id, run)
                except Exception as exc:  # noqa: BLE001 - 다음 점검 때 다시 한다
                    failed.add(job_id)
                    log.warning("예약 결과를 넣지 못함(예약 %s, 실행 %s): %s", job_id, run.key, type(exc).__name__)
            for row in rows:
                if row.job_id in checked and row.job_id not in failed:
                    through[row.key, row.since] = checked[row.job_id]
                try:
                    self._tell_unread(profile, row.job_id)
                except Exception as exc:  # noqa: BLE001 - 다음 점검 때 다시 한다
                    log.warning("예약 결과를 못 읽는다는 안내를 넣지 못함(예약 %s): %s", row.job_id, type(exc).__name__)
        self._through = through

    def say(self, notice: Notice) -> None:
        """예약 안내를 한 번만 넣는다. 신호는 원래 대상에 쓸 수 있을 때까지 안내를 보존한다."""
        topic_id, profile = notice.topic_id, notice.profile
        with self.store.txn():
            row = self.book.by_key(notice.key)
            if row and row.signal:
                draft = row.draft or {}
                stopped = draft.get("lead_stopped")  # 이미 총괄에서 빠진 직원의 예약을 멈췄다는 안내다
                if ((row.state != "ready" and not stopped) or row.topic_id != topic_id or row.profile != profile
                        or draft.get("tell") != notice.text or (not stopped and signal_target(self.store, row) is None)):
                    return
            if not self.book.told(notice.key):
                return
            project_id = self._open_project(topic_id, profile, left=bool(row and (row.draft or {}).get("lead_stopped")))
            if project_id is None:
                return
            message_id = new_id("message")
            self._write(message_id, topic_id, profile, notice.text, self.store.now_ts())
        self._announce(message_id, topic_id, project_id, profile)

    # -- 읽기(작업 스레드) ----------------------------------------------------------------------------------------
    def _read(self, rows: list[Row]) -> tuple[list[tuple[str, CronRun]], dict[str, str]]:
        """먼저 끝난 실행부터 돌려준다. 다음에 어디까지 읽을지는 저장까지 성공한 예약에만 쓴다."""
        found: list[tuple[str, CronRun]] = []
        checked: dict[str, str] = {}
        for row in rows:
            key = (row.profile, row.job_id)
            try:
                runs, through = self._new_runs(row)
                found.extend((row.job_id, run) for run in runs)
                if through is not None:
                    checked[row.job_id] = through
                self._unread.pop(key, None)
            except Exception as exc:  # noqa: BLE001
                reason = type(exc).__name__
                unread = self._unread.setdefault(key, _Unread("", self.store.now_ts()))
                if reason != unread.reason:
                    unread.reason = reason
                    log.warning("예약 실행을 읽지 못함(예약 %s): %s", row.job_id, reason)
        return sorted(found, key=lambda item: item[1].ended_at), checked

    def _new_runs(self, row: Row) -> tuple[list[CronRun], str | None]:
        runs = linked_runs(self.cron, row, self._through.get((row.key, row.since)))
        through = runs[0].key if runs else None
        found = []
        for run in runs:
            if self.book.seen_run(row.profile, run.key):
                continue
            # 세션 압축 뒤의 답이나 장부를 기다리는 실행 중 가장 오래된 것까지 다음에도 읽는다.
            settled = self._settled(row, run) if run.ended_at and run.end_reason != "compression" else None
            if settled is None:
                through = run.key
            else:
                found.append(settled)
        return found, through

    def _settled(self, row: Row, run: CronRun) -> CronRun | None:
        """답 없이 끝난 실행은 사용자가 중지한 것인지 장부에서 본다. 장부가 아직 끝나지 않았으면 다음 점검에서 본다."""
        if run.end_reason != "cron_incomplete_no_output" and (run.end_reason != "cron_complete" or run.text.strip()):
            return run
        status = self.cron.run_status(row.profile, row.job_id, run.key)
        return None if status in ("claimed", "running") else replace(run, stopped=status == "cancelled")

    # -- 넣기(웹 루프) ------------------------------------------------------------------------------------------
    def _take(self, profile: str, job_id: str, run: CronRun) -> None:
        text, ok, reason = verdict(run)
        message_id = None
        with self.store.txn():
            row = self.book.get(profile, job_id)  # 읽는 사이에 연결이 바뀌었을 수 있다
            if row is None or row.signal or row.topic_id is None or run.started_at < row.since:
                return
            project_id = self._open_project(row.topic_id, profile, choice_only=row.choice_only)
            if text is not None and project_id is None:
                text, reason = None, "topic_closed"
            if text is not None:
                message_id = new_id("message")
            if row.choice_only:
                if self.book.seen_run(profile, run.key):
                    return
                # 답과 실패 사유에는 외부 원문이 섞일 수 있다. 도구가 준비한 카드만 공개하고 본문은 서버가 정한다.
                if (row.draft or {}).get("transfer"):  # 새 직원이 이어서 묻는다. 옛 직원의 남은 실행까지 물으면 두 번 묻게 된다
                    choice_cards.discard_run(self.store, profile, job_id, run.key)
                    text, message_id, reason = None, None, "transferred"
                elif message_id and ok:
                    count = choice_cards.publish_run(self.store, profile, job_id, run.key, row.topic_id, row.since,
                                                     message_id, run.ended_at)
                    if count < 0:
                        text, message_id, reason = None, None, "no_new_choices"
                    else:
                        ok = count > 0
                        text = choice_cards.CARD_TEXT if ok else CHOICE_FAILED_TEXT
                else:
                    choice_cards.discard_run(self.store, profile, job_id, run.key)
                    text = CHOICE_FAILED_TEXT if message_id else None
                    reason = "choice_not_published"
            if not self.book.record(profile=profile, run_key=run.key, job_id=job_id, topic_id=row.topic_id, message_id=message_id,
                                    name=row.name, ok=ok):
                return
            if message_id:
                self._write(message_id, row.topic_id, profile, text, run.ended_at)
        if message_id:
            self._announce(message_id, row.topic_id, project_id, profile)
        else:
            log.info("예약 결과를 대화에 넣지 않음(예약 %s, 실행 %s): %s", job_id, run.key, reason)

    def _tell_unread(self, profile: str, job_id: str | None) -> None:
        """같은 대화에 같은 시각부터 읽지 못한 예약이 여럿이어도 예약마다 한 번씩 알린다."""
        since = self.unread_since(profile, job_id)
        unread = self._unread.get((profile, job_id))
        if not since or unread is None:
            return
        text = f"{_when(since)}부터 이 예약의 결과를 대화로 가져오지 못하고 있어요."
        with self.store.txn():
            row = self.book.get(profile, job_id)  # 읽는 사이에 연결이 바뀌었을 수 있다
            if row is None or row.signal or row.topic_id is None or row.topic_id in unread.told:
                return
            project_id = self._open_project(row.topic_id, profile, choice_only=row.choice_only)
            if project_id is None:
                return
            message_id = new_id("message")
            self._write(message_id, row.topic_id, profile, text, self.store.now_ts())
        unread.told.add(row.topic_id)
        self._announce(message_id, row.topic_id, project_id, profile)

    def _open_project(self, topic_id: str, profile: str, *, left: bool = False, choice_only: bool = False) -> str | None:
        """그 직원의 글을 받을 수 있는 대화면 프로젝트 id. 보관한 대화, 고객 주제, 그 직원이 빠진 프로젝트에는 넣지 않는다.
        관제실은 구성원이 아닌 직원의 일반 결과도 받는다. 카드에는 그 예외를 적용하지 않는다. `left`는 빠진 직원의 예약을 멈췄다는 안내다."""
        if choice_only:
            return choice_cards.eligible(self.store, topic_id, profile)
        return self.store.scalar(
            "SELECT p.id FROM topics t JOIN projects p ON p.id = t.project_id WHERE t.id = ? AND t.archived = 0 AND t.origin IS NULL "
            "AND (? OR p.kind = ? OR EXISTS (SELECT 1 FROM project_members m WHERE m.project_id = p.id AND m.profile = ?))",
            (topic_id, left, HEAD_PROJECT_KIND, profile))

    def _write(self, message_id: str, topic_id: str, profile: str, text: str, at: str) -> None:
        seq = int(self.store.scalar("SELECT COALESCE(MAX(seq), 0) + 1 FROM messages WHERE topic_id = ?", (topic_id,)))
        self.store.run(
            "INSERT INTO messages(id, topic_id, seq, author_kind, author_profile, delivery_id, text, state, created_at, completed_at, "
            "completed_ord) VALUES (?, ?, ?, 'agent', ?, NULL, ?, 'completed', ?, ?, ?)",
            (message_id, topic_id, seq, profile, text, at, at, self.store.next_ord()))
        self.store.run("UPDATE topics SET last_message_at = ? WHERE id = ? AND (last_message_at IS NULL OR last_message_at < ?)",
                       (at, topic_id, at))

    def _announce(self, message_id: str, topic_id: str, project_id: str, profile: str) -> None:
        message = self.views.message_by_id(message_id)
        self.bus.emit("message.created", {"topic_id": topic_id, "message": message, "deliveries": []})
        self.announcer.agent(project_id, profile, topic_id)
        if not self.announcer.topic(topic_id, takeoff_allowed=False) and message.get("choice_cards"):
            emit_dev(self.bus, self.views, topic_id)


# -- 판정 ----------------------------------------------------------------------------------------------------------
def verdict(run: CronRun) -> tuple[str | None, bool, str]:
    """(대화에 넣을 글, 성공 여부, 사유 코드). 글이 `None`이면 처리한 것으로만 적는다.
    Hermes의 머리말·꼬리말은 메신저로 보낼 때만 붙어 세션의 답에는 없다."""
    if run.stopped:
        return None, False, "stopped"  # 사용자가 스스로 멈춘 실행이라 알리지 않는다
    if run.end_reason == "cron_incomplete_no_output":
        return NO_ANSWER_TEXT, False, "no_output"
    if run.end_reason == "cron_suppressed":
        return None, True, "suppressed"
    if run.end_reason != "cron_complete":
        return None, False, f"unknown_end:{run.end_reason}"
    text = run.text.strip()
    if not text:
        return NO_ANSWER_TEXT, False, "empty"
    first, *rest = text.splitlines()
    if first.rstrip() == FAILURE_MARKER:  # Hermes처럼 침묵보다 먼저 본다
        evidence = "\n".join(rest).strip()
        return f"{FAILED_TEXT}\n\n{evidence}".rstrip(), False, "declared_failure"
    if silent(text):
        return None, True, "silent"
    return text, True, "answer"


# 침묵 판정. Hermes `gateway/response_filters.py`의 `is_autonomous_silence_response`(1.0.2와 1.0.6이 같다)와 같은 규칙이다.
# 표시의 목록과 비교 모양은 채팅의 침묵 판정(`follow_up.py`)과 같고, 예약의 답에는 더 넓게 적용한다.
_BRACKETED = tuple(marker for marker in SILENCE_MARKERS if marker.startswith("["))
_DAMAGED = re.compile(r"\[\s*([^\s\[\]]*)\s*(\]?)")


def silent(text: str) -> bool:
    """답 전체나 첫 줄·마지막 줄이 침묵 표시이거나, 괄호로 된 표시로 시작하거나, 표시가 한 글자쯤 깨진 답."""
    text = visible(text).strip()
    if not text:
        return False
    lines = [line for line in text.splitlines() if line.strip()]
    return (canonical(_first_code_span(text)).startswith(_BRACKETED) or _damaged(text)
            or any(is_silence(part) or is_silence(_unwrap(part)) for part in (text, lines[0], lines[-1])))


def _unwrap(text: str) -> str:
    """전체를 감싼 코드 블록과 백틱을 벗긴다."""
    text = text.strip()
    if text.startswith("```") and text.endswith("```") and len(text) >= 6:
        inner = text[3:-3]
        text = (inner.split("\n", 1)[1] if "\n" in inner else inner).strip()
    while len(text) >= 2 and text[0] == text[-1] == "`":
        text = text.strip("`").strip()
    return text


def _first_code_span(text: str) -> str:
    """백틱으로 시작하면 그 안의 글. 줄을 넘는 코드 블록은 내용으로 본다."""
    run = len(text) - len(text.lstrip("`"))
    close = text.find("`" * run, run) if run else -1
    return text[run:close].strip() if close != -1 and "\n" not in text[run:close] else text


def _damaged(text: str) -> bool:
    """답 전체가 잘리거나(`[SIL`) 한 글자 틀린(`[SLENT]`) 표시인가."""
    form = strip_edges(_unwrap(unicodedata.normalize("NFKC", visible(text)).casefold()))
    shape = _DAMAGED.fullmatch(form) if len(form) <= MARKER_MAX_CHARS else None
    if shape is None:
        return False
    letters, closed = shape.groups()
    return (not closed and "silent".startswith(letters)) or _one_edit(letters, "silent")


def _one_edit(a: str, b: str) -> bool:
    """한 글자가 빠지거나 더해지거나 바뀌거나, 이웃한 두 글자가 자리를 바꾼 만큼만 다른가."""
    if len(a) == len(b):
        diffs = [i for i, (x, y) in enumerate(zip(a, b)) if x != y]
        return len(diffs) <= 1 or (len(diffs) == 2 and diffs[1] == diffs[0] + 1 and a[diffs[0]] == b[diffs[1]] and a[diffs[1]] == b[diffs[0]])
    short, long = sorted((a, b), key=len)
    return len(long) - len(short) == 1 and any(long[:i] + long[i + 1:] == short for i in range(len(long)))
