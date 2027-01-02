"""말로 한 푸시(계약 6절). 헤드 대화에 보여 준 승인을, 사용자가 그 대화에 쓴 글과 그 글을 보낸 기기의 서명으로 받는다.

새 승인 방법이 아니다. 승인 기록과 검사, 보내는 순서는 jobs.JobService의 것 하나이고, 여기서는 헤드 대화에 보여 주기와 서명을 기다리는
요청만 맡는다. 요청은 메모리에만 두므로 서버가 다시 시작하면 사라진다. 글의 뜻은 해석하지 않는다.
"""

from __future__ import annotations

import threading
from dataclasses import dataclass
from typing import NoReturn

from ...errors import ApiError
from ..guard import require
from . import approval as approvals
from . import flow as flows
from . import lead as leads
from . import push_reasons

SECONDS = 5 * 60               # 요청이 서명을 기다리는 시간
SUMMARY_CHARS, CHECK_CHARS, CHECKS = 600, 200, 10

# 헤드에게 그대로 가는 거절 문장.
NOT_SAID = "사용자가 이 대화에 직접 쓴 글이 아니어서 푸시를 요청할 수 없습니다."
NOTHING = "이 대화에는 지금 푸시를 기다리는 개발이 없습니다. dev_list로 상태를 확인하세요."
UNREAD = "푸시할 내용을 지금 다시 확인하지 못했습니다. 잠시 뒤 dev_list로 상태를 확인하세요."
SHOWN_AGAIN = "푸시할 내용을 이 대화에 새로 보여 드렸습니다. 아직 푸시하지 않았으니, 사용자에게 확인하고 다시 말씀해 달라고 하세요."
USE_OFFER = "승인 번호가 맞지 않습니다. dev_list로 지금의 offer를 확인하고 그 approval_id로 요청하세요."
SHOWN_LATER = "그 내용은 사용자의 글보다 나중에 보여 드린 것입니다. 사용자에게 확인하고 다시 말씀해 달라고 하세요."
OTHER_KIND = "보여 드린 승인과 다른 동작이라 요청할 수 없습니다."
SAID = "이 글은 이미 푸시 승인에 썼습니다. 다시 푸시하려면 사용자가 다시 말해야 합니다."
ONE_REQUEST = "글 하나로는 하나만 요청할 수 있습니다. 이 글로 서명을 기다리는 요청이 이미 있습니다."
# 요청을 실행하지 않은 이유.
LATE = "5분 안에 지시한 기기의 서명이 오지 않았습니다."
UNSIGNED = "서명을 확인하지 못했습니다. 지시한 기기가 이 서버에 등록돼 있는지 확인해 주세요."
CHANGED = "보여 드린 내용이 그사이 바뀌었거나 24시간이 지났습니다."
RESTARTED = "서명을 기다리는 동안 서버가 다시 시작됐습니다."
FAILED = "보내기 전에 개발 상태를 확인하지 못했습니다."


def offered(job: dict, now: float) -> dict | None:
    """그 헤드 대화에 보여 준, 지금 유효한 승인 기록. 보여 준 글이 아직 저장되지 않았거나 짝이 바뀌었으면 None이다."""
    stored = job["approval"]
    if job["head_topic_id"] is None or not isinstance(stored, dict) or not stored.get("message"):
        return None
    record = approvals.usable(stored, job["revision"], now)
    return record if record is not None and record["topic_id"] == job["head_topic_id"] else None


def _refuse(message: str) -> NoReturn:
    raise ApiError(409, "conflict", message, {})


def _line(text: str, limit: int) -> str:
    return " ".join(text.split())[:limit]


def _name(flight: str | None, title: str) -> str:
    return f"{flight or ''} '{_line(title, len(title))}'".strip()


def _commit(record: dict) -> str:
    """안내 글의 첫머리: 어느 개발의 어느 커밋을 어디에."""
    return f"{_name(record['flight'], record['title'])}의 커밋 {record['commit'][:7]}를 {push_reasons.literal(record['branch'])}에"


def _offer_text(record: dict, report: dict | None, reasons: list[dict]) -> str:
    """헤드 대화에 보여 주는 글. report는 개발의 마지막 보고이고, reasons는 지금 서명할 기기가 없는 이유다.

    맥은 커밋과 대상 브랜치 줄에 그려진 글자를 이 기록의 값과 견줘 서명하므로, 두 값은 글자 그대로 그려져야 한다(커밋은 16진수다)."""
    summary = _line(report["summary"], SUMMARY_CHARS) if report else ""
    checks = [found for check in (report["checks"] if report else []) if (found := _line(check, CHECK_CHARS))][:CHECKS]
    tested = ["- 시험 결과: 마지막 보고에 적힌 검사입니다. HEJO가 다시 돌린 것은 아닙니다.", *(f"  - {check}" for check in checks)] \
        if checks else ["- 시험 결과: 마지막 보고에 적힌 검사가 없습니다. HEJO도 시험을 돌리지 않았습니다."]
    lines = [f"{_name(record['flight'], record['title'])}의 푸시 준비가 됐습니다.",
             f"- 바뀐 점: {summary or '마지막 보고에 요약이 없습니다.'}", *tested,
             f"- 커밋: {record['commit'][:7]}", f"- 대상 브랜치: {push_reasons.literal(record['branch'])}",
             "푸시만 합니다. 릴리스는 하지 않습니다."]
    if reasons:
        lines += ["지금은 푸시를 승인할 수 없습니다.", push_reasons.relay(reasons)]
    return "\n".join(lines)


@dataclass(eq=False)
class _Request:
    """서명을 기다리는 요청 하나. signing은 서명이 와서 처리하는 중, sent는 푸시를 보내기 시작한 것이다."""
    topic_id: str
    message_id: str
    record: dict
    until: float
    signing: bool = False
    sent: bool = False


class Ship:
    """JobService.ship. 요청은 헤드 대화마다 하나이고, 새 글로 다시 지시하면 그 요청으로 바뀐다."""

    def __init__(self, jobs):
        self.jobs = jobs
        self._guard = threading.Lock()                 # 아래 둘을 지킨다. 쥔 채로 다른 것을 부르지 않는다
        self._requests: dict[str, _Request] = {}       # 헤드 주제 → 요청
        self._unsaid: dict[str, tuple[str, str]] = {}  # 들어갔는지 모르는 안내 글: 키 → (헤드 주제, 글)
        self._began = self._seen_at = jobs.clock()     # 이 서버가 시작한 때와, 시간이 지난 것을 마지막으로 본 때

    # ---- 읽기 ----

    def _pair(self, db, topic_id: str) -> dict | None:
        rows = db.execute("""SELECT server_id, job_id FROM studio_jobs WHERE head_topic_id=? AND archived=0
            AND state<>'cancelled' LIMIT 2""", (topic_id,)).fetchall()
        return self.jobs._row(db, rows[0]["server_id"], job_id=rows[0]["job_id"]) if len(rows) == 1 else None

    def _paired_offer(self, db, job: dict | None, now: float) -> dict | None:
        """보여 준 승인이 현재의 짝과 팀장 대화에 연결되어 있을 때만 돌려준다."""
        record = offered(job, now) if job is not None else None
        if record is None or record["job_id"] != job["job_id"]:
            return None
        try:
            self.jobs._check_push_pair(db, job)
        except ApiError:
            return None
        return record

    def _offer(self, topic_id: str) -> dict | None:
        with self.jobs._txn() as db:
            return self._paired_offer(db, self._pair(db, topic_id), self.jobs.clock())

    def _waiting(self, topic_id: str, record: dict | None) -> dict | None:
        """서명을 기다리는 요청의 응답 모양. record는 그 대화에 지금 보이는 승인이다."""
        with self._guard:
            request = self._requests.get(topic_id)
            if (request is None or request.signing or self.jobs.clock() >= request.until
                    or record is None or record["approval_id"] != request.record["approval_id"]):
                return None
            return {"message_id": request.message_id, "approval_id": record["approval_id"]}

    def offers(self, topic_id: str) -> list[dict]:
        """그 대화에 보여 준, 지금 유효한 승인 기록들."""
        record = self._offer(topic_id)
        return [record] if record is not None else []

    def sign_request(self, topic_id: str) -> dict | None:
        return self._waiting(topic_id, self._offer(topic_id))

    def link(self, db, topic_id: str) -> dict | None:
        """주제 응답이 읽는 값: 짝의 화면 값과, 연결이 유효할 때만 offers·offer_messages·sign_request.
        offer_messages는 승인마다 그것을 보여 준 글이다. 기록의 열네 키는 서명하는 값이라 거기 넣지 않는다."""
        found = self.jobs.head_view(db, topic_id, "approval", "server_id")
        if found is None:
            return None
        stored, server_id = found.pop("approval"), found.pop("server_id")
        if stored is None:
            return found
        job = self._pair(db, topic_id)
        if (job is None or job["server_id"] != server_id or job["job_id"] != found["job_id"]
                or job["topic_id"] != found["topic_id"]):
            return found
        record = self._paired_offer(db, job, self.jobs.clock())
        if record is None:
            return found
        waiting = self._waiting(topic_id, record)
        return dict(found, offers=[record], offer_messages={record["approval_id"]: job["approval"]["message"]},
                    **({"sign_request": waiting} if waiting is not None else {}))

    def _written(self, db, topic_id: str, message_id: str) -> dict | None:
        """사용자가 그 대화에 직접 쓴 글 {seq, at(초)}. 아니면 None이다."""
        row = db.execute("""SELECT seq, created_at FROM messages WHERE id=? AND topic_id=? AND author_kind='user'
            AND written_by='user'""", (message_id, topic_id)).fetchone() if self.jobs._has_topics(db) else None
        return dict(seq=row["seq"], at=flows.instant(row["created_at"])) if row is not None else None

    @staticmethod
    def _shown_before(db, job: dict, seq: int) -> bool:
        """승인을 보여 준 글이 그 순번보다 앞인지."""
        row = db.execute("SELECT seq FROM messages WHERE id=? AND topic_id=?",
                         (job["approval"]["message"], job["head_topic_id"])).fetchone()
        return row is not None and row["seq"] < seq

    # ---- 보여 주기 ----

    def show(self, job: dict, review: dict) -> None:
        """검사한 결과(JobService._review)를 헤드 대화에 보여 준다. 작업 잠금을 쥐고 부른다. 같은 내용은 되풀이하지 않는다.

        글이 저장된 것을 확인한 뒤에만 보여 준 승인으로 적는다. 넣었는지 모르면 503이고 다음 감시가 같은 키로 다시 넣는다."""
        jobs, stored, topic_id = self.jobs, job["approval"], job["head_topic_id"]
        if not review["conflicts"] and stored.get("message"):
            return
        reasons = jobs._reasons(review, passkey=True)
        if review["conflicts"]:
            with jobs._txn() as db:
                name = _name(jobs._flight(db, job), job["title"])
            mark = leads.key_hash([topic_id, review["commit"], [r["code"] for r in reasons]])
            jobs._chat("notice", topic_id, f"push-blocked:{job['job_id']}:{mark}",
                       f"{name}의 푸시가 막혀 있습니다.\n{push_reasons.relay(reasons)}")
            return
        text = _offer_text(stored["record"], jobs._clean(job, jobs._last_report(job)), reasons)
        message_id = jobs._chat("notice", topic_id, f"push-offer:{stored['record']['approval_id']}", text)
        if message_id is None:
            return                                     # 넣을 곳이 없다(보관한 대화, 바뀐 헤드)
        with jobs._txn() as db:
            current = jobs._row(db, job["server_id"], job_id=job["job_id"])
            if current is not None and current["approval"] == stored and current["head_topic_id"] == topic_id:
                jobs._update(db, current, approval=dict(stored, message=message_id), updated_at=current["updated_at"])

    # ---- 요청 ----

    def ask(self, turn, do: str, approval_id: str) -> dict:
        """헤드의 푸시 요청(계약 1.9.1절 **푸시 요청**의 조건 2~5). 서명을 기다리게만 하고 실행하지 않는다. 거절의 문장은 헤드에게 그대로
        간다. turn은 묶인 글(head.types.ShipTurn)이고, 사용자가 쓴 글인지는 부른 쪽을 믿지 않고 여기서도 본다."""
        jobs, now = self.jobs, self.jobs.clock()
        with jobs._txn() as db:
            wrote = self._written(db, turn.topic_id, turn.message_id)
            job = self._pair(db, turn.topic_id) if wrote is not None else None
            record = self._paired_offer(db, job, now)
            before = record is not None and self._shown_before(db, job, wrote["seq"])
            used = approvals.used(db, approvals.said(turn.message_id))
        if wrote is None:
            _refuse(NOT_SAID)
        if record is None or record["approval_id"] != approval_id:
            _refuse(self._again(job, wrote["seq"]))
        if not before:
            _refuse(SHOWN_LATER)
        if do != record["kind"]:
            _refuse(OTHER_KIND)
        if used:
            _refuse(SAID)
        missing = jobs._reasons(dict(conflicts=[], branch=record["branch"]), passkey=True)
        with jobs._txn() as db:
            current = self._paired_offer(db, self._pair(db, turn.topic_id), jobs.clock())
            if current != record:
                _refuse(CHANGED)
            with self._guard:
                kept = self._requests.get(turn.topic_id)
                repeated = kept is not None and kept.message_id == turn.message_id and now < kept.until
                if not repeated and not missing:
                    self._requests[turn.topic_id] = _Request(turn.topic_id, turn.message_id, record, now + SECONDS)
        if repeated and kept.record["approval_id"] != approval_id:
            _refuse(ONE_REQUEST)
        if not repeated:
            if missing:
                _refuse(" ".join(f"{r['title']} {r['action']}" for r in missing))
            jobs._announce([turn.topic_id])
        return dict(state="waiting", **{k: record[k] for k in ("approval_id", "flight", "title", "commit", "branch")})

    def _again(self, job: dict | None, seq: int) -> str:
        """유효하지 않은 승인으로 온 요청이다. 다시 검사해 헤드 대화에 보여 주고 거절할 문장을 돌려준다."""
        if job is None:
            return NOTHING
        jobs = self.jobs
        topic_id = job["head_topic_id"]
        try:
            with jobs._alone(job["server_id"], job["job_id"]):
                with jobs._txn() as db:
                    job = jobs._row(db, job["server_id"], job_id=job["job_id"])
                    require(topic_id is not None and job is not None and job["head_topic_id"] == topic_id, 409)
                    jobs._check_push_pair(db, job)
                    old = offered(job, jobs.clock())
                targets = jobs._targets()
                at = jobs._outlook(job, targets)
                if job["push_state"] is not None or at["asks"] != "push":
                    return NOTHING
                review = jobs._review(job, at["raw"], targets)
                jobs._check_push_source(job, at["raw"], targets, review)
                self.show(jobs._offer(job, review, again=True), review)
                with jobs._txn() as db:
                    job = self._pair(db, topic_id)
                    record = self._paired_offer(db, job, jobs.clock())
                    before = record is not None and self._shown_before(db, job, seq)
        except ApiError:
            return UNREAD
        if review["conflicts"]:
            titles = " ".join(r["title"] for r in push_reasons.reasons(review["conflicts"], review["branch"]))
            return f"푸시가 막혀 있습니다. {titles} 할 일은 이 대화에 보여 드렸습니다."
        if record is None:
            return UNREAD
        return USE_OFFER if record == old and before else SHOWN_AGAIN

    # ---- 서명 ----

    def sign(self, approval_id: str, consent, message_id: str, *, caller) -> dict:
        """그 글을 보낸 기기의 서명으로 실행한다. 승인의 순서(JobService._approve)를 그대로 돌고, 기다리는 요청이 없으면 409다."""
        jobs = self.jobs
        with self._guard:
            request = next((r for r in self._requests.values() if r.message_id == message_id and not r.signing
                            and r.record["approval_id"] == approval_id and jobs.clock() < r.until), None)
            if request is not None:
                request.signing = True
        if request is None:
            self._outlived(caller, approval_id, message_id)
            require(False, 409)
        try:
            if request.record in self.offers(request.topic_id):
                jobs._announce([request.topic_id])     # 보이던 sign_request가 없어졌다
            return jobs._approve(caller, dict(approval_id=approval_id, consent=consent, message_id=message_id),
                                 lambda: self._started(request))
        except Exception as exc:
            if not request.sent:
                self._failed(request, exc)
            raise
        finally:
            with self._guard:
                if self._requests.get(request.topic_id) is request:
                    del self._requests[request.topic_id]

    def _started(self, request: _Request) -> None:
        """보내기 바로 앞이다. 뒤의 실패는 실행하지 않은 것이 아니다."""
        request.sent = True
        self._say(request.topic_id, f"push-start:{request.record['approval_id']}", f"{_commit(request.record)} 푸시합니다.")

    def _failed(self, request: _Request, exc: Exception) -> None:
        status, details = getattr(exc, "status", None), getattr(exc, "details", None) or {}
        if status in (403, 422):
            self._stop(request, UNSIGNED)
        elif details.get("reasons"):
            self._stop(request, "\n" + push_reasons.relay(details["reasons"]))
        else:
            self._stop(request, CHANGED if status == 409 else FAILED)

    def _stop(self, request: _Request, reason: str) -> None:
        """실행하지 않았다고 한 번 알린다. 버튼이나 다른 글로 먼저 승인된 것이면 그렇게 알린다."""
        jobs = self.jobs
        with jobs._guard:                              # 먼저 온 승인은 쓴 것으로 적히기 전에도 이 요청을 막는다(_alone)
            sending = any(job_id == request.record["job_id"] for _, job_id in jobs._pushing)
        with jobs._txn() as db:
            taken = ((sending or approvals.used(db, request.record["approval_id"]))
                     and not approvals.used(db, approvals.said(request.message_id)))
        text = (f"{_commit(request.record)} 푸시하는 승인을 먼저 받아 이 요청은 쓰지 않았습니다." if taken else
                f"{_commit(request.record)} 푸시하지 않았습니다.\n이유: {reason}\n푸시하려면 확인하고 이 대화에 다시 말씀해 주세요.")
        self._say(request.topic_id, f"push-stop:{request.message_id}:{int(request.until)}", text)

    def _outlived(self, caller, approval_id: str, message_id: str) -> None:
        """서버가 다시 시작하기 전에 지시한 글의 서명이면, 요청이 사라져 실행하지 않았다고 한 번 알린다."""
        jobs, now = self.jobs, self.jobs.clock()
        with jobs._txn() as db:
            job_id = approvals.owner(db, caller.server_id, approval_id)
            job = jobs._row(db, caller.server_id, job_id=job_id) if job_id is not None else None
            record = offered(job, now) if job is not None and job["developer"] in caller.profiles else None
            wrote = self._written(db, record["topic_id"], message_id) if record is not None else None
            # 글의 시각은 초까지만 있을 수 있다.
            if (wrote is None or record["approval_id"] != approval_id or wrote["at"] is None or wrote["at"] + 1 > self._began
                    or approvals.used(db, approvals.said(message_id))):
                return
        self._stop(_Request(record["topic_id"], message_id, record, 0), RESTARTED)

    # ---- 알림과 정리 ----

    def _say(self, topic_id: str, key: str, text: str) -> None:
        """안내 글을 한 번 넣는다. 들어갔는지 모르면 다음 주기에 같은 키로 다시 넣는다. 실패해도 푸시의 결과를 바꾸지 않는다."""
        try:
            self.jobs._chat("notice", topic_id, key, text)
            done = True
        except ApiError:
            done = False
        with self._guard:
            if done:
                self._unsaid.pop(key, None)
            else:
                self._unsaid[key] = (topic_id, text)

    def tick(self) -> None:
        """주기마다: 못 넣은 안내 글을 다시 넣고, 5분이 지났거나 승인이 없어진 요청을 버리며 알리고, 시간이 지나 없어진 것이 있는 헤드
        주제를 알린다. 커밋으로 없어진 승인은 그 커밋이 이미 알렸다."""
        jobs, now = self.jobs, self.jobs.clock()
        with self._guard:
            unsaid, requests = dict(self._unsaid), list(self._requests.values())
        for key, (topic_id, text) in unsaid.items():
            self._say(topic_id, key, text)
        since, self._seen_at = self._seen_at, now
        with jobs._txn() as db:
            rows = db.execute("""SELECT server_id, job_id FROM studio_jobs WHERE head_topic_id IS NOT NULL
                AND approval IS NOT NULL AND archived=0 AND state<>'cancelled'""").fetchall()
            pairs = [jobs._row(db, row["server_id"], job_id=row["job_id"]) for row in rows]
        live = {job["head_topic_id"]: record for job in pairs if (record := offered(job, now)) is not None}
        gone = {job["head_topic_id"] for job in pairs if job["head_topic_id"] not in live and offered(job, since) is not None}
        for request in requests:
            there = live.get(request.topic_id) == request.record
            if there and now < request.until:
                continue
            with self._guard:
                if request.signing or self._requests.get(request.topic_id) is not request:
                    continue
                del self._requests[request.topic_id]
            if there:
                gone.add(request.topic_id)
            self._stop(request, LATE if there else CHANGED)
        jobs._announce(gone)
