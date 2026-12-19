"""보안 입력 권한은 현재 구독에서 관측한 한 호출의 수명에만 묶인다."""

from threading import Lock

from .secure_input_tool import TOOLSET, _parse, failed
from .vault_relay import VaultRelay, _identifier, _MAX_CALLS, _MAX_RECEIPTS


class SecureInputTurn:
    """연결 루프가 관측하고 전달 루프가 인계하며 카드 스레드가 유효성을 읽는다."""

    def __init__(self, profile, session, delivery, state):
        self._lock = Lock()
        self._profile = profile
        self._session = session
        self._delivery = delivery
        self._state = state
        self._epoch = state.replay_epoch
        self._cursor = self._seq = state.last_seq
        self._admission = self._generation = self._changes = None
        self._expected = None
        self._pending = None
        self._calls = {}
        self._active = None
        self._closed = not all(map(_identifier, (profile, session, delivery, self._epoch))) or not (
            type(self._seq) is int and self._seq >= 0 and self._connected())

    def _connected(self):
        state = self._state
        return (state.subscribed is True and state.vault_cursor is True
                and state.effective_id == self._session and state.replay_epoch == self._epoch
                and (self._generation is None or (state.generation == self._generation
                     and type(state.generation) is int and state.generation_changes == self._changes)))

    def _matches(self, data):
        return (data.get("submission_id", self._delivery) == self._delivery
                and data.get("profile", self._profile) == self._profile
                and data.get("session_id", self._session) == self._session)

    def confirm(self, receipt, admissions):
        """호출자가 실행 환경의 접수 번호 집합을 잠근다. 응답보다 이벤트가 먼저 올 수 있다."""
        with self._lock:
            submission = VaultRelay.submission(self._session, self._epoch, self._cursor, receipt)
            if (not submission or not self._matches(receipt) or receipt.get("status") != "queued"
                    or submission[0] in admissions or len(admissions) >= _MAX_RECEIPTS):
                self._closed = True
                return
            admission, generation = submission
            admissions.add(admission)
            if (self._admission not in (None, admission)
                    or (generation is not None and self._generation not in (None, generation))):
                self._closed = True
            self._admission = admission
            self._expected = generation

    def close(self):
        with self._lock:
            self._closed = True

    def observe(self, params):
        # 큐 소비가 지연되어도 종료·중복 이벤트가 도착한 순간부터 이전 호출은 무효다.
        with self._lock:
            if not self._closed:
                self._closed = not self._accept(params)

    def _accept(self, params):
        kind, seq, payload = params.get("type"), params.get("seq"), params.get("payload")
        if (not _identifier(kind) or kind in ("_disconnected", "message.complete")
                or not self._connected() or params.get("session_id") != self._session
                or params.get("replay_epoch") != self._epoch or type(seq) is not int or seq <= self._seq
                or not isinstance(payload, dict) or not self._matches(params)):
            return False
        self._seq = seq
        generation, admission = params.get("execution_generation"), params.get("admission_id")
        if kind not in ("message.start", "tool.start", "tool.complete"):
            nested = payload.get("execution_generation") if kind == "session.info" else None
            return self._generation is None or (
                admission in (None, self._admission)
                and all(g is None or (type(g) is int and g == self._generation) for g in (generation, nested)))
        if (not _identifier(admission) or self._admission not in (None, admission)
                or type(generation) is not int or generation <= 0 or not self._matches(payload)
                or payload.get("admission_id", admission) != admission
                or type(payload.get("execution_generation", generation)) is not int
                or payload.get("execution_generation", generation) != generation):
            return False
        if kind == "message.start":
            if self._generation is not None or self._expected not in (None, generation):
                return False
            self._admission = admission
            self._generation = generation
            self._changes = self._state.generation_changes
            return self._connected()
        call, name = payload.get("tool_id"), payload.get("name")
        if generation != self._generation or not _identifier(call) or not _identifier(name):
            return False
        if kind == "tool.complete":
            if self._calls.get(call) != name:
                return False
            self._calls[call] = None
            if name == TOOLSET:
                self._active = None
                self._pending = None
            return True
        if call in self._calls or len(self._calls) >= _MAX_CALLS:
            return False
        self._calls[call] = name
        if name == TOOLSET:
            args = payload.get("args")
            if self._active is not None or _parse(args) is None:
                return False
            self._active = seq
            self._pending = dict(args)
        return True

    def dispatch(self, params, listener):
        seq = params.get("seq")

        def live():
            with self._lock, self._state.generation_lock:
                return not self._closed and self._active == seq and self._connected()

        with self._lock:
            if self._closed or seq != self._active or self._pending is None:
                payload = params.get("payload")
                if isinstance(payload, dict) and payload.get("name") == TOOLSET:
                    failed("event")
                return
            args, self._pending = self._pending, None
        if live():
            try:
                listener(self._profile, self._session, self._delivery, args, live)
            except Exception:  # 중계 실패 시 호출 정보는 기록하지 않고 일반 응답은 계속 받는다.
                failed("listener")
                self.close()
