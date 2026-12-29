"""보안 입력 권한은 현재 구독에서 관측한 한 호출의 수명에만 묶인다."""

import json
import re
from threading import Lock

from ..hermes_gateway import _unique_fields
from . import secure_browser_relay
from .mac_motion import MacActivity, contains_input, screen_command, unpack
from .secure_browser_tool import TOOLSET as BROWSER
from .secure_input import DONE, ENTERED, checked_mode, validate_result
from .secure_input_tool import NO_TAB, TAB_PROBE, TOOLSET, _parse, failed
from .vault_relay import VaultRelay, _identifier, _MAX_CALLS, _MAX_RECEIPTS

BRIDGE = "tool_call"


def _clean(row):
    return (row.get("is_error", False) is False and row.get("error") in (None, "")
            and row.get("truncated", False) is False)


def tab_probe(payload):
    return payload.get("name") == "browser_exec" and payload.get("args") == {"code": TAB_PROBE}


def tab_document(raw):
    if not isinstance(raw, str):
        return None
    try:
        result = json.loads(raw, object_pairs_hook=_unique_fields)
    except (ValueError, RecursionError):
        return None
    if (not isinstance(result, dict) or not _clean(result) or result.get("success") is not True
            or type(result.get("exit_code")) is not int or result["exit_code"] != 0
            or not isinstance(result.get("output"), str)):
        return None
    # Chromium의 최상위 프레임과 문서 토큰 두 개 외에는 어떤 출력도 받지 않는다.
    line = re.fullmatch(r"HEJO_TAB ([A-Fa-f0-9]{32}) ([A-Fa-f0-9]{32})\n?", result["output"])
    return line.groups() if line else None


class SecureInputTurn:
    """연결 루프가 관측하고 전달 루프가 인계하며 카드 스레드가 유효성을 읽는다.

    상태는 기다림 → 내 차례 → 닫힘으로만 간다. 영수증(`_own`)과 같은 접수의 시작을 보아야 내 차례다.
    영수증 전에는 누구 차례인지 모르므로 진행 중인 차례를 후보로 따라가고, 위반은 닫는 대신 `_broken`에 적는다.
    """

    def __init__(self, profile, session, delivery, state):
        self._lock = Lock()
        self._profile = profile
        self._session = session
        self._delivery = delivery
        self._state = state
        self._epoch = state.replay_epoch
        self._cursor = self._seq = state.last_seq
        with state.generation_lock:
            self._base = state.generation
            self._changes = state.generation_changes
        self._authority = None
        self._own = self._expected = None
        self._passed = set()  # 내 차례가 될 수 없는 접수: 끝났거나 시작을 못 봤다
        self._last = 0  # 마지막으로 본 차례의 세대
        self._forget()
        self._closed = not all(map(_identifier, (profile, session, delivery, self._epoch))) or not (
            type(self._seq) is int and self._seq >= 0 and self._connected())

    def _forget(self):
        """따라가던 차례와 그 도구 상태를 모두 지운다. 다음 차례의 근거가 되지 않는다."""
        self._admission = self._generation = None
        self._broken = False
        self._cards_closed = False
        self._calls = set()
        self._running = None
        self._mac = MacActivity()
        self._probe = False
        self._binding = self._args = self._active = self._mode = None

    def _subscribed(self):
        state = self._state
        return (state.subscribed is True and state.vault_cursor is True
                and state.effective_id == self._session and state.replay_epoch == self._epoch)

    def _connected(self):
        state = self._state
        return (self._subscribed()
                and (self._generation is None or (state.generation == self._generation
                     and type(state.generation) is int and state.generation_changes == self._changes)))

    def _advance(self, generation):
        """세대 변경이 이 이벤트 하나로 설명될 때만 기준을 옮긴다. 왕복은 번호가 같아도 횟수가 남는다."""
        if type(generation) is not int or (self._base is not None and generation < self._base):
            return False
        self._changes += int(self._base != generation)
        self._base = generation
        return self._state.generation == generation and self._state.generation_changes == self._changes

    def _matches(self, data):
        if "authority_epoch" in data:
            authority = data["authority_epoch"]
            if type(authority) is not int or self._authority not in (None, authority):
                return False
            self._authority = authority
        return (data.get("submission_id", self._delivery) == self._delivery
                and data.get("profile", self._profile) == self._profile
                and data.get("session_id", self._session) == self._session
                and data.get("replay_epoch", self._epoch) == self._epoch
                and not data.get("replay") and not data.get("replayed"))

    def confirm(self, receipt, admissions):
        """호출자가 실행 환경의 접수 번호 집합을 잠근다. 응답보다 이벤트가 먼저 올 수 있다."""
        with self._lock:
            submission = VaultRelay.submission(self._session, self._epoch, self._cursor, receipt)
            if (self._own is not None or not submission or not self._matches(receipt)
                    or not self._matches(receipt.get("ref", {})) or receipt.get("status") != "queued"
                    or submission[0] in admissions or len(admissions) >= _MAX_RECEIPTS):
                self._invalidate()
                return
            admission, generation = submission
            admissions.add(admission)
            ref = receipt.get("ref", {})
            ref_generation = ref.get("execution_generation")
            if ref_generation is not None:
                if (type(ref_generation) is not int or ref_generation <= 0
                        or generation not in (None, ref_generation)):
                    self._invalidate()
                    return
                generation = ref_generation
            if ref.get("admission_id", admission) != admission or admission in self._passed:
                self._invalidate()
                return
            if self._admission != admission:
                self._forget()  # 후보는 다른 접수의 차례였다. 내 시작을 기다린다.
            elif self._broken or generation not in (None, self._generation):
                self._invalidate()
                return
            self._own = admission
            self._expected = generation

    def _invalidate(self):
        self._closed = True
        self._mac = None
        self._binding = self._args = self._active = self._mode = None

    def mac_live(self):
        with self._lock, self._state.generation_lock:
            return (not self._closed and not self._broken and self._own is not None
                    and self._admission == self._own and self._connected())

    def mac_step(self):
        with self._lock:
            return max(1, self._seq)

    def mac_activity(self):
        with self._lock, self._state.generation_lock:
            if (self._closed or not self._running or self._broken or not self._own
                    or self._admission != self._own or not self._connected()):
                return None
            return self._mac.current()

    def close(self):
        with self._lock:
            self._invalidate()

    def observe(self, params):
        # 큐 소비가 지연되어도 종료·중복 이벤트가 도착한 순간부터 이전 호출은 무효다.
        with self._lock:
            if not self._closed and not self._accept(params):
                self._invalidate()
        # 조회 결과와 디버그 문맥은 여기에서만 소비하고 활동 큐에 넘기지 않는다.
        payload = params.get("payload")
        if isinstance(payload, dict):
            name, args = unpack(payload.get("name"), payload.get("args"))
            if name == "computer_use" or (name == "terminal" and screen_command(args)):
                safe = {k: v for k, v in payload.items() if k in ("tool_id", "is_error", "admission_id")}
                if not contains_input(name, args) and isinstance(payload.get("context"), str):
                    safe["context"] = payload["context"]
                if payload.get("error"):
                    safe["is_error"] = True
                return dict(params, payload=dict(safe, name=name))
        if isinstance(payload, dict) and (tab_probe(payload) or payload.get("name") in (BROWSER, TOOLSET)):
            return dict(params, payload={k: v for k, v in payload.items() if k not in ("context", "result")})
        return params

    def _accept(self, params):
        kind, seq, payload = params.get("type"), params.get("seq"), params.get("payload")
        if (not _identifier(kind) or kind == "_disconnected"
                or not self._subscribed() or params.get("session_id") != self._session
                or params.get("replay_epoch") != self._epoch or type(seq) is not int or seq != self._seq + 1
                or not isinstance(payload, dict) or not self._matches(params) or not self._matches(payload)):
            return False
        self._seq = seq
        if self._own is not None and self._admission == self._own:
            return self._follow(params)
        return self._wait(params)

    def _wait(self, params):
        """내 차례를 기다린다. 다른 접수의 차례와 완료는 지나보내고, 누구 것인지 애매하면 닫는다."""
        kind, payload = params["type"], params["payload"]
        generation, admission = params.get("execution_generation"), params.get("admission_id")
        if generation is None and kind == "session.info":
            generation = payload.get("execution_generation")  # 연결 상태도 이 값으로 바뀐다
        if generation is not None and not self._advance(generation):
            return False
        if admission is None:
            if kind in ("message.start", "message.complete", "tool.start", "tool.complete"):
                return False
        elif (not _identifier(admission) or payload.get("admission_id", admission) != admission
                or (generation is None and kind != "message.complete")):
            return False
        elif kind == "message.start":
            return self._start(admission, generation, payload)
        elif admission != self._admission:
            # 줄에서 취소됐거나 시작을 못 본 차례다. 후보가 깨지는지는 내 차례와 같은 규칙으로 정한다.
            self._broken = not self._follow(params) or self._broken
            self._last = generation or self._last
            return self._pass(admission)
        elif kind == "message.complete":
            self._forget()
            return self._pass(admission)
        if self._admission is not None and not self._broken:
            self._broken = not self._follow(params)
        return True

    def _start(self, admission, generation, payload):
        """차례는 하나씩 돌므로 새 시작은 앞 차례의 끝이다. 영수증 뒤에는 내 접수만 따라간다."""
        if (generation <= self._last or admission == self._admission or admission in self._passed
                or type(payload.get("execution_generation", generation)) is not int
                or payload.get("execution_generation", generation) != generation
                or (self._admission is not None and not self._pass(self._admission))):
            return False
        self._forget()
        self._last = generation
        if self._own in (None, admission):
            if self._expected not in (None, generation):
                return False
            self._admission = admission
            self._generation = generation
        return self._connected()

    def _pass(self, admission):
        self._passed.add(admission)
        return admission != self._own and len(self._passed) < _MAX_RECEIPTS

    def _cancelled(self, params):
        """줄 서 있다 취소된 다른 접수의 완료인가. 실행된 적이 없으므로 상태·세대·본문이 하나라도 있으면 아니다."""
        payload, admission = params["payload"], params.get("admission_id")
        return (params["type"] == "message.complete" and _identifier(admission) and admission != self._admission
                and payload.get("admission_id") == admission and payload.get("outcome") == "cancelled"
                and payload.get("text") == "" and payload.get("content", "") == ""
                and not any(key in row for row in (params, payload) for key in ("status", "execution_generation")))

    def _follow(self, params):
        """시작을 본 한 차례의 이벤트만 잇는다. 끝·새 시작·다른 접수·세대 변경은 모두 위반이다.

        다른 접수가 줄에서 취소된 완료만 예외다. 도는 차례와 무관하므로 도구 상태를 건드리지 않고 지나보낸다."""
        kind, seq, payload = params["type"], params["seq"], params["payload"]
        if not self._connected():
            return False
        if self._cancelled(params):
            return self._pass(params["admission_id"])
        if kind in ("message.start", "message.complete"):
            return False
        generation, admission = params.get("execution_generation"), params.get("admission_id")
        if kind not in ("tool.start", "tool.complete"):
            if kind in ("approval.request", "clarify.request", "session.error", "message.error"):
                self._mac = MacActivity()
            if kind not in ("session.info", "session.usage", "message.delta", "thinking.delta", "reasoning.available"):
                # 모델 호출 차례 경계와 대행 작성 중은 도구 실행이 아니므로 미실행일 때만 근거를 유지한다.
                if self._running or not (kind == "agent.step" or (
                        kind == "tool.generating" and payload.get("name") in (TOOLSET, BROWSER, BRIDGE))):
                    self._binding = None
                    self._probe = False
                    if self._active is not None:
                        return False
            return (all(a in (None, self._admission) for a in (admission, payload.get("admission_id")))
                    and all(g is None or (type(g) is int and g == self._generation)
                            for g in (generation, payload.get("execution_generation"))))
        if (admission != self._admission
                or type(generation) is not int or generation <= 0
                or payload.get("admission_id", admission) != admission
                or type(payload.get("execution_generation", generation)) is not int
                or payload.get("execution_generation", generation) != generation):
            return False
        if (generation != self._generation or not _clean(params)
                or params.get("tool_id", payload.get("tool_id")) != payload.get("tool_id")):
            return False
        return self._tool(kind, seq, payload)

    def _tool(self, kind, seq, payload):
        call, name = payload.get("tool_id"), payload.get("name")
        if not _identifier(name):
            return False
        # 보안 입력 카드는 순차 실행·호출 이력을 모두 증명해야 한다. 병렬 도구나 이력 한도는
        # 카드만 닫는다. 접수·세대·이벤트 순서가 유효한 뒤의 독립된 화면 호출은 계속 추적한다.
        start = kind == "tool.start"
        if not _identifier(call) or (start and (self._running or len(self._calls) >= _MAX_CALLS)):
            self._cards_closed = True
            self._binding = self._args = self._active = self._mode = None
            self._probe = False
            if self._running or not _identifier(call):
                self._mac = MacActivity()
                self._running = None
                return True
        consistent = payload.get("tool_call_id", call) == call and payload.get("tool_name", name) == name
        if not start:
            matched = self._running == (call, name)
            self._mac.complete(payload if matched and consistent and _clean(payload) else {})
            if self._cards_closed:
                self._running = None
                return True
            return matched and self._complete(name, payload)
        if call in self._calls:
            return False
        self._running = (call, name)
        args = payload.get("args")
        self._mac.start(seq, name if consistent else None, args if _clean(payload) else None)
        if self._cards_closed:
            return True
        self._calls.add(call)
        if name == BROWSER:
            self._args = secure_browser_relay.parse(args)
            if not _clean(payload) or self._args is None:
                return False
            self._binding = NO_TAB
            self._active = seq
        elif name == TOOLSET:
            if not _clean(payload) or _parse(args) is None:
                return False
            if self._binding is None:
                # 미확인 호출은 NO_TAB으로 표시한다. 운영 리스너는 모든 방식에서 거절한다.
                if args["mode"] == "wait":
                    return False
                self._binding = NO_TAB
            self._active = seq
            self._args = dict(args)
        else:
            self._binding = None
            self._probe = tab_probe(payload) and _clean(payload)
        return True

    def _complete(self, name, payload):
        self._running = None
        if not self._probe and name not in (TOOLSET, BROWSER):
            return True
        if not _clean(payload) or payload.get("is_error") is not False:
            return False
        raw = payload.get("result")
        if self._probe:
            self._probe = False
            if tab_probe(payload):
                self._binding = tab_document(raw)
            return True
        if self._mode is None or self._args != payload.get("args"):
            return False
        try:
            if name == BROWSER:
                result = secure_browser_relay.validate_result(raw, payload["args"])
            else:
                result = validate_result(raw, self._mode)
        except ValueError:
            return False
        self._binding = self._active = self._args = self._mode = None
        if name == BROWSER:
            return result["status"] == "ok"
        # 확인되지 않은 입력·취소·화면 단절·만료·실패 뒤에는 새 사용자 지시가 있어야 한다. 입력 확인(entered)과 대기 종료(done) 뒤에는
        # 같은 전달에서 이어지는 인증 카드를 요청할 수 있다(기존 방식은 작업 탭 확인을 새로 한다).
        return result["status"] in (ENTERED, DONE)

    def dispatch(self, params, listener):
        seq = params.get("seq")

        def live():
            with self._lock, self._state.generation_lock:
                return not self._closed and self._active == seq and self._connected()

        with self._lock:
            payload = params.get("payload")
            if not isinstance(payload, dict) or payload.get("name") not in (TOOLSET, BROWSER):
                return
            name = payload["name"]
            if (self._closed or self._own is None or self._binding is None or seq != self._active
                    or self._running != (payload.get("tool_id"), name) or payload.get("args") != self._args):
                failed("event")
                return
            binding, self._binding = self._binding, None
            args = dict(self._args)
        if live():
            try:
                if name == BROWSER:
                    accepted = listener.browser(self._profile, self._session, self._delivery, args, live)
                    with self._lock:
                        if self._active == seq:
                            if accepted is True:
                                self._mode = BROWSER
                            else:
                                self._invalidate()
                    return
                effective = listener(self._profile, self._session, self._delivery, args, binding, live)
                with self._lock:
                    if self._active == seq:
                        if effective is None:
                            self._invalidate()
                            return
                        self._mode = checked_mode(self._args["mode"], effective)
                        if binding == NO_TAB and self._mode != "screen":
                            self._invalidate()
            except Exception:  # 중계 실패 시 호출 정보는 기록하지 않고 일반 응답은 계속 받는다.
                failed("listener")
                self.close()
