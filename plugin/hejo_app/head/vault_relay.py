"""현재 제출의 실시간 공개 이벤트에서 직원 금고 요청을 한 번 추출한다."""

import json
import re
from dataclasses import dataclass
from threading import Lock

from .vault_request_tool import MANAGERS, PAYMENT, TOOL_SCHEMA, UNLOCK, request_kind


@dataclass(frozen=True)
class UnlockCall:
    manager: str
    session: str
    generation: int
    call: str
    request: str


@dataclass(frozen=True)
class PaymentCall:
    """결제 요청 원 호출. 거래 값은 담지 않으며 실행기가 브라우저에서 관측한다."""

    manager: str
    session: str
    generation: int
    call: str
    request: str
    operation: str


# 오래된 번호를 버리고 재사용을 허용하지 않는다. 한도에 닿으면 해당 실행에서 중계를 닫는다.
_MAX_RECEIPTS = 65536
_MAX_CALLS = 256


def _identifier(value):
    return (isinstance(value, str) and 0 < len(value) <= 256
            and value.isprintable() and value == value.strip())


def _locked_managers(payload):
    """목록 내용은 보관하지 않고 모순 없는 잠김 표시만 남긴다."""
    def unique(pairs):
        row = dict(pairs)
        if len(row) != len(pairs):
            raise ValueError
        return row

    if payload.get("is_error") is not False or payload.get("error") not in (None, ""):
        return set()
    result = payload.get("result")
    if isinstance(result, str):
        try:
            result = json.loads(result, object_pairs_hook=unique)
        except (ValueError, RecursionError):
            return set()
    if not isinstance(result, dict) or result.get("success") is not True:
        return set()
    groups = (result.get("locked"), result.get("items"), result.get("errors", []))
    for group in groups:
        if not isinstance(group, list) or not all(
                isinstance(row, dict) and isinstance(row.get("backend"), str) for row in group):
            return set()
    locked, items, errors = groups
    names = [row["backend"] for row in locked]
    excluded = {row["backend"] for group in (items, errors) for row in group}
    return {name for name in MANAGERS if names.count(name) == 1 and name not in excluded}


def _request(result):
    if isinstance(result, str):
        # 직원 도구가 만든 원문만 허용한다. 중복 키가 덮어써지지 않게 JSON 변환 전에 검사한다.
        match = re.fullmatch(r'\{"ok":false,"request":"([0-9a-f]{64})"\}', result)
        return match[1] if match else None
    if isinstance(result, dict) and result.keys() == {"ok", "request"} and result["ok"] is False:
        value = result["request"]
        if isinstance(value, str) and re.fullmatch("[0-9a-f]{64}", value):
            return value
    return None


class VaultRelay:
    """실행 환경이 하나를 소유한다. 접수 번호와 요청 번호는 직원 간에도 재사용할 수 없다."""

    def __init__(self):
        self._lock = Lock()
        self._admissions = set()
        self._requests = set()

    @staticmethod
    def submission(session_id, replay_epoch, last_seq, receipt):
        if (not _identifier(session_id) or not _identifier(replay_epoch)
                or type(last_seq) is not int or last_seq < 0 or not isinstance(receipt, dict)):
            return None
        admission = receipt.get("admission_id")
        generation = receipt.get("execution_generation")
        if "ref" in receipt:
            ref = receipt["ref"]
            if not isinstance(ref, dict) or ref.get("session_id") != session_id:
                return None
        if (not _identifier(admission) or receipt.get("session_id", session_id) != session_id
                or receipt.get("status", "queued") != "queued" or receipt.get("outcome") is not None
                or (generation is not None and (type(generation) is not int or generation <= 0))):
            return None
        return admission, generation

    def begin(self, session_id, replay_epoch, last_seq, receipt):
        submission = self.submission(session_id, replay_epoch, last_seq, receipt)
        if submission is None:
            return None
        admission, generation = submission
        with self._lock:
            if admission in self._admissions or len(self._admissions) >= _MAX_RECEIPTS:
                return None
            self._admissions.add(admission)
        return _Turn(self, session_id, replay_epoch, last_seq, admission, generation)

    def _consume(self, request):
        with self._lock:
            if request in self._requests or len(self._requests) >= _MAX_RECEIPTS:
                return False
            self._requests.add(request)
            return True


class VaultCompletion:
    """재연결 시 결과 귀속만 검사한다. 승인 중계나 후속 대기를 다시 열지 않는다."""

    def __init__(self, session, epoch, seq, receipt):
        self.session = session
        self.epoch = epoch
        self.seq = seq
        self.submission = VaultRelay.submission(session, epoch, seq, receipt)
        self.generation = None
        self.observed = False

    def other_completion(self, params):
        # 같은 세션에서 앞 제출의 완료가 늦게 올 수 있다. 현재 제출의 끝으로 소비하지 않는다.
        return (self.observed and self.submission is not None and params.get("type") == "message.complete"
                and params.get("session_id") == self.session and params.get("replay_epoch") == self.epoch
                and _identifier(params.get("admission_id")) and params["admission_id"] != self.submission[0])

    def observe(self, params):
        kind = params.get("type")
        payload = params.get("payload")
        vault = (kind in ("tool.start", "tool.complete", "tool.generating") and isinstance(payload, dict)
                 and payload.get("name") in ("hejo_vault_request", "hejo_vault_wait"))
        self.observed |= vault
        if self.submission is None:
            return False
        admission, expected = self.submission
        seq = params.get("seq")
        generation = params.get("execution_generation")
        if (params.get("session_id") != self.session or params.get("replay_epoch") != self.epoch
                or type(seq) is not int or seq <= self.seq):
            self.submission = None
            return False
        self.seq = seq
        if kind == "session.info" and self.generation is not None:
            nested = payload.get("execution_generation") if isinstance(payload, dict) else None
            if any(g is not None and (type(g) is not int or g != self.generation) for g in (generation, nested)):
                self.submission = None
                return False
        if kind == "message.start" or vault or kind == "message.complete":
            if (not isinstance(payload, dict) or params.get("admission_id") != admission
                    or payload.get("admission_id", admission) != admission
                    or type(generation) is not int or generation <= 0
                    or expected not in (None, generation)):
                self.submission = None
                return False
            if kind == "message.start" and self.generation is None and not self.observed:
                self.generation = generation
            elif kind == "message.start" or generation != self.generation:
                self.submission = None
                return False
        if kind == "message.complete":
            return (payload.get("status") in ("complete", "error", "interrupted")
                    and (payload["status"] != "complete" or (not payload.get("error")
                         and payload.get("outcome", "completed") == "completed"))
                    and isinstance(payload.get("text"), str) and bool(payload["text"].strip()))
        return True


class _Turn:
    """연결을 소유한 호출자가 한 턴의 실시간 이벤트를 순서대로 전달한다."""

    def __init__(self, relay, session, epoch, seq, admission, generation):
        self._relay = relay
        self._session = session
        self._epoch = epoch
        self._seq = seq
        self._admission = admission
        self._generation = generation
        self._started = False
        self._closed = False
        self._calls = {}
        self._listing = None
        self._locked = None
        self._issued = set()
        self._waiting = {}
        self._event_lock = Lock()
        self.wait_request = None
        self.issued_request = None

    def waiting(self, request):
        with self._event_lock:
            return not self._closed and request in self._waiting

    @property
    def generation(self):
        return self._generation

    def accept(self, params) -> str | UnlockCall | PaymentCall | None:
        with self._event_lock:
            return self._accept(params)

    def _accept(self, params):
        self.wait_request = self.issued_request = None
        if self._closed:
            return None
        # 증거가 불완전한 이벤트 뒤에는 다른 시작·완료를 이어 붙이지 않는다.
        self._closed = True
        if not isinstance(params, dict):
            return None
        kind = params.get("type")
        if not _identifier(kind) or kind in ("message.complete", "_disconnected"):
            return None
        seq = params.get("seq")
        if (params.get("session_id") != self._session or params.get("replay_epoch") != self._epoch
                or type(seq) is not int or seq <= self._seq):
            return None
        self._seq = seq
        if kind not in ("message.start", "tool.start", "tool.complete"):
            payload = params.get("payload")
            nested = payload.get("execution_generation") if kind == "session.info" and isinstance(payload, dict) else None
            for gen in (params.get("execution_generation"), nested):
                if gen is not None and self._started and (type(gen) is not int or gen != self._generation):
                    return None
            self._closed = False
            return None
        generation = params.get("execution_generation")
        if (params.get("admission_id") != self._admission or type(generation) is not int
                or generation <= 0 or self._generation not in (None, generation)):
            return None
        if kind == "message.start":
            if not self._started:
                self._started = True
                self._generation = generation
                self._closed = False
            return None
        payload = params.get("payload")
        if not self._started or not isinstance(payload, dict):
            return None
        # 모델이 정한 호출 ID는 같은 턴에서 두 이벤트를 짝지을 때만 쓴다.
        call, name = payload.get("tool_id"), payload.get("name")
        if not _identifier(call) or not _identifier(name):
            return None
        manager = None
        kind_of = None
        if name == "browser_vault":
            args = payload.get("args")
            listing = isinstance(args, dict) and args.get("action") == "list"
            if listing or call == self._listing:
                if not listing:
                    return None
                if kind == "tool.start":
                    if self._listing or call in self._calls or len(self._calls) >= _MAX_CALLS:
                        return None
                    self._listing = call
                    self._calls[call] = None
                    self._locked = set()
                elif self._listing == call:
                    self._listing = None
                    self._locked = _locked_managers(payload)
                else:
                    return None
                self._closed = False
                return None
        if name == "hejo_vault_wait":
            args = payload.get("args")
            if not isinstance(args, dict) or args.keys() != {"request"} or not isinstance(args["request"], str):
                return None
            ref = args["request"]
            if kind == "tool.start":
                if ref not in self._issued or call in self._calls or len(self._calls) >= _MAX_CALLS:
                    return None
                self._issued.remove(ref)
                self._waiting[ref] = call
                self._calls[call] = None
                self.wait_request = ref
            elif self._waiting.pop(ref, None) != call:
                return None
            self._closed = False
            return None
        if name == TOOL_SCHEMA["name"]:
            args = payload.get("args")
            # 시작과 완료 프레임을 같은 규칙으로 분류해 둘이 다르면 받지 않는다.
            kind_of = request_kind(args, staff=True)
            if kind_of is None:
                return None
            manager = args["manager"]
            # 목록 자체는 승인 요청이 아니다. 관측했다면 같은 턴의 명시적 요청과 대조한다.
            if kind_of == UNLOCK and self._locked is not None and manager not in self._locked:
                return None
        if kind == "tool.start":
            if call not in self._calls and len(self._calls) < _MAX_CALLS:
                self._calls[call] = (name, manager, kind_of)
                self._closed = False
            return None
        if self._calls.get(call) != (name, manager, kind_of):
            return None
        self._calls[call] = None
        self._closed = False
        if manager is None or payload.get("is_error") is not False or payload.get("error") not in (None, ""):
            return None
        request = _request(payload.get("result"))
        if not request or not self._relay._consume(request):
            return None
        self._issued.add(request)
        self.issued_request = request
        if kind_of == UNLOCK:
            return UnlockCall(manager, self._session, generation, call, request)
        if kind_of and kind_of.startswith(PAYMENT + ":"):
            return PaymentCall(manager, self._session, generation, call, request, kind_of.split(":", 1)[1])
        return manager
