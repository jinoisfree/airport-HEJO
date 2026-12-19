"""마지막 탐색의 주소 및 도구가 확인한 탭의 지문만 전달한다."""

import ast
import hashlib
import json
from urllib.parse import urlsplit

from ..hermes_gateway import _unique_fields
from .vault_relay import _identifier, _MAX_CALLS, _MAX_RECEIPTS


def _digest(url):
    if (not isinstance(url, str) or not url.startswith("https://") or not url.isprintable()
            or "\\" in url or any(c.isspace() for c in url)):
        return None
    try:
        parsed = urlsplit(url)
        if parsed.hostname and parsed.username is None and parsed.port in (None, 443):
            return hashlib.sha256(url.encode("utf-8")).hexdigest()
    except ValueError:
        pass
    return None


def _navigation(code):
    # 코드를 실행하지 않는다. 리터럴 탐색 한 번과 선택적인 로드 대기만 허용한다.
    # 이스케이프 경고에 코드가 찍히지 않도록 역슬래시도 해석하지 않는다.
    if not isinstance(code, str) or len(code) > 8192 or "\\" in code:
        return None
    try:
        body = ast.parse(code).body
    except (SyntaxError, ValueError, RecursionError):
        return None
    if not 1 <= len(body) <= 2:
        return None
    for index, statement in enumerate(body):
        if not isinstance(statement, ast.Expr) or not isinstance(statement.value, ast.Call):
            return None
        call = statement.value
        if not isinstance(call.func, ast.Name) or call.keywords:
            return None
        if index == 0:
            if (call.func.id not in ("new_tab", "goto_url") or len(call.args) != 1
                    or not isinstance(call.args[0], ast.Constant)):
                return None
            url = call.args[0].value
        elif call.func.id != "wait_for_load" or call.args:
            return None
    return _digest(url)


def _candidate(name, args):
    if not isinstance(args, dict):
        return None
    if name == "browser_exec" and args.keys() == {"code"}:
        return _navigation(args["code"])
    if (name == "browser_cdp" and args.get("method") == "Page.getFrameTree"
            and args.keys() <= {"method", "target_id", "params"} and args.get("params", {}) == {}
            and ("target_id" not in args or _identifier(args["target_id"]))):
        return args["method"]
    return None


def _successful_search(payload, candidate):
    raw = payload.get("result")
    if (not candidate or payload.get("is_error") is not False or payload.get("error")
            or payload.get("truncated") or not isinstance(raw, str)):
        return None
    try:
        result = json.loads(raw, object_pairs_hook=_unique_fields)
    except (ValueError, RecursionError):
        return None
    if (not isinstance(result, dict) or result.get("success") is not True
            or result.get("error") or result.get("truncated")):
        return None
    if payload["name"] == "browser_exec":
        exit_code = result.get("exit_code")
        return (candidate, None) if type(exit_code) is int and exit_code == 0 else None

    target = result.get("target_id")
    if (result.get("method") != candidate or not _identifier(target)
            or payload["args"].get("target_id", target) != target):
        return None
    data = result.get("result")
    if not isinstance(data, dict) or data.get("error"):
        return None
    tree = data.get("frameTree")
    frame = tree.get("frame") if isinstance(tree, dict) else None
    if isinstance(frame, dict) and not any(k in frame for k in ("parentId", "unreachableUrl", "urlFragment")):
        digest = _digest(frame.get("url"))
        if digest:
            return digest, hashlib.sha256(target.encode()).hexdigest()
    return None


class SearchEvidence:
    """이미 접수와 메시지를 대조하는 VaultCompletion의 판정에 도구 쌍과 구독 수명을 더한다."""

    def __init__(self, request, state):
        self._state = state
        self._profile = request.session.profile
        self._delivery = request.delivery_id
        with state.generation_lock:
            self._initial = state.generation
            self._changes = state.generation_changes
        self._calls = set()
        self._pending = self._digest = None
        self._closed = True

    def confirm(self, completion, receipt, admissions):
        if not completion.submission or not _identifier(self._profile) or not _identifier(self._delivery):
            return
        self._completion = completion
        self._seq = completion.seq
        self._admission = completion.submission[0]
        self._authority = receipt.get("authority_epoch")
        if (receipt.get("status") != "queued" or not self._matches(receipt)
                or not self._matches(receipt.get("ref", {})) or self._admission in admissions
                or len(admissions) >= _MAX_RECEIPTS):
            return
        admissions.add(self._admission)
        self._closed = False

    def _matches(self, row):
        if "authority_epoch" in row:
            authority = row["authority_epoch"]
            if type(authority) is not int or self._authority not in (None, authority):
                return False
            self._authority = authority
        return (row.get("profile", self._profile) == self._profile
                and row.get("submission_id", self._delivery) == self._delivery
                and row.get("session_id", self._completion.session) == self._completion.session
                and row.get("admission_id", self._admission) == self._admission
                and row.get("replay_epoch", self._completion.epoch) == self._completion.epoch
                and not row.get("replayed") and not row.get("replay"))

    def observe(self, params):
        """호출자는 같은 프레임의 completion.observe 성공과 연결 유지를 먼저 확인한다."""
        if self._closed:
            return None
        self._closed = True
        state, completion = self._state, self._completion
        kind, payload = params.get("type"), params.get("payload")
        gen = completion.generation
        if (not isinstance(payload, dict) or not self._matches(params) or not self._matches(payload)
                or completion.seq != self._seq + 1 or state.subscribed is not True or state.vault_cursor is not True
                or state.effective_id != completion.session or state.replay_epoch != completion.epoch):
            return None
        self._seq = completion.seq
        # 접수 응답이 늦어도 이번 세대로의 전환만 허용한다. 다른 세대를 거쳐 돌아온 경우도 제외한다.
        if (gen is None or self._changes + int(self._initial != gen) != state.generation_changes
                or type(state.generation) is not int or state.generation != gen
                or any(type(g) is not int or g != gen for g in (
                    params.get("execution_generation", gen), payload.get("execution_generation", gen)))):
            return None
        if kind == "message.complete":
            if (not self._pending and payload.get("status") == "complete"
                    and not payload.get("failure_reason") and not payload.get("truncated")):
                return self._digest
            return None
        if kind in ("tool.start", "tool.complete"):
            call, name = payload.get("tool_id"), payload.get("name")
            if (params.get("admission_id") != self._admission or "execution_generation" not in params
                    or not _identifier(call) or not _identifier(name)):
                return None
            if kind == "tool.start":
                if (self._pending or call in self._calls or len(self._calls) >= _MAX_CALLS
                        or payload.get("error") or payload.get("is_error") or payload.get("truncated")):
                    return None
                self._calls.add(call)
                self._digest = None
                candidate = _candidate(name, payload.get("args"))
                # 같은 URL이어도 다른 코드나 다른 탭을 지정한 완료는 인정하지 않는다.
                args_hash = self._args_hash(payload) if candidate else None
                self._pending = (call, name, args_hash, candidate)
            else:
                if not self._pending or self._pending[:2] != (call, name):
                    return None
                _, _, args_hash, candidate = self._pending
                self._pending = None
                if candidate and args_hash == self._args_hash(payload):
                    self._digest = _successful_search(payload, candidate)
        elif kind not in ("message.start", "message.delta", "thinking.delta", "reasoning.available",
                          "session.info", "session.usage"):
            self._digest = None
            if self._pending:
                self._pending = (*self._pending[:2], None, None)
        self._closed = False
        return None

    @staticmethod
    def _args_hash(payload):
        try:
            args = json.dumps(payload.get("args"), sort_keys=True)
        except (ValueError, RecursionError):
            return None
        return hashlib.sha256(args.encode("ascii")).digest()
