"""헤드에서는 직접 접수하고, 독립 직원은 공개 요청 번호와 일회 대기를 제공한다."""

import hashlib
import json
import os
from pathlib import Path
import re
import secrets
import socket
import stat
import sys
import threading
import time

MANAGERS = ("onepassword", "bitwarden")
UNLOCK = "vault.unlock"
PAYMENT = "payment.use"
OPERATIONS = ("execute", "fill")
WAIT_SECONDS = 60
# 헤드는 대기 시작 이벤트에서 로컬 소켓을 연다. 사용자 결정 시간과 구분한다.
_CONNECT_SECONDS = 3
_LIMIT = 128
_MAX_PENDING = 128
_FAILED = '{"ok":false}'
_REFERENCE = "^[0-9a-f]{64}$"
WAIT_SCHEMA = {
    "name": "hejo_vault_wait",
    "description": (
        f"같은 턴의 hejo_vault_request가 반환한 request로 요청 생성부터 최대 {WAIT_SECONDS}초까지 한 번 기다립니다. "
        "decision=approved, state=succeeded, ok=true를 모두 확인하면 해당 업무만 재개하세요. "
        "잠금 해제 승인은 다른 동작에 적용되지 않습니다. "
        "그 외에는(거절, 실패, 대기 중단, 결과 불명 등) 업무를 멈추고 요청이나 대기를 재시도하지 마세요."
    ),
    "parameters": {
        "type": "object",
        "properties": {"request": {"type": "string", "pattern": _REFERENCE}},
        "required": ["request"],
        "additionalProperties": False,
    },
}
TOOL_SCHEMA = {
    "name": "hejo_vault_request",
    "description": "자신의 외부 비밀번호 관리자 잠금을 헤드 대화에 요청합니다. 접수는 실행을 뜻하지 않습니다.",
    "parameters": {
        "type": "object",
        "properties": {"manager": {"type": "string", "enum": list(MANAGERS)}},
        "required": ["manager"],
        "additionalProperties": False,
    },
}


def proof_ref(profile, session, seed):
    scope = json.dumps([profile, session], separators=(",", ":")).encode()
    return hashlib.sha256(scope + seed).hexdigest()


class _Proofs:
    """한 직원 도구 등록에 묶인 증명. 호출이 더 없어도 기한에 폐기한다."""

    def __init__(self):
        self.lock = threading.Lock()
        self.pending = {}
        self.running = False

    def issue(self, profile, session):
        with self.lock:
            if len(self.pending) >= _MAX_PENDING:
                return _FAILED
            deadline = time.monotonic() + WAIT_SECONDS
            seed = secrets.token_bytes(32)
            request = proof_ref(profile, session, seed)
            if not self.running:
                threading.Thread(target=self._expire, daemon=True).start()
                self.running = True
            self.pending[session, request] = deadline, seed
        return json.dumps({"ok": False, "request": request}, separators=(",", ":"))

    def _expire(self):
        while True:
            with self.lock:
                if not self.pending:
                    self.running = False
                    return
                key = next(iter(self.pending))
                delay = self.pending[key][0] - time.monotonic()
                if delay <= 0:
                    del self.pending[key]
                    continue
            time.sleep(delay)

    def take(self, session, request):
        with self.lock:
            return self.pending.pop((session, request), None)


def _remaining(deadline):
    delay = deadline - time.monotonic()
    if delay <= 0:
        raise TimeoutError
    return delay


def _endpoint_ready(path, deadline):
    for node, kind, mode in ((path.parent.parent, stat.S_ISDIR, None),
                             (path.parent, stat.S_ISDIR, 0o700),
                             (path, stat.S_ISSOCK, 0o600)):
        try:
            info = node.lstat()
        except FileNotFoundError:
            return False
        if info.st_uid != os.geteuid() or not kind(info.st_mode):
            raise PermissionError
        if mode is None:
            if info.st_mode & 0o022:
                raise PermissionError
            continue
        if node == path and stat.S_IMODE(info.st_mode) != mode:
            # bind 직후에는 서버가 아직 chmod를 마치지 않았을 수 있다.
            time.sleep(min(0.05, _remaining(deadline)))
            after = node.lstat()
            if not os.path.samestat(info, after) or after.st_uid != os.geteuid() or not kind(after.st_mode):
                raise PermissionError
            info = after
        if stat.S_IMODE(info.st_mode) != mode:
            raise PermissionError
    return True


def _result(raw):
    pairs = json.loads(raw.decode("utf-8"), object_pairs_hook=tuple)
    if not isinstance(pairs, tuple) or len(pairs) != 3:
        return _FAILED
    result = dict(pairs)
    decision, state = result.get("decision"), result.get("state")
    if (decision, state) not in (("approved", "succeeded"), ("denied", "not_started"),
                                 ("approved", "failed"), ("approved", "unknown")):
        return _FAILED
    ok = state == "succeeded"
    if result.get("ok") is not ok:
        return _FAILED
    return json.dumps({"ok": ok, "decision": decision, "state": state}, separators=(",", ":"))


def _wait(root, request, deadline, seed, home_profile):
    path = root / "hejo_app" / "vw" / request[:16]
    if len(os.fsencode(path)) >= (104 if sys.platform == "darwin" else 108):
        return _FAILED
    ready_by = min(deadline, time.monotonic() + _CONNECT_SECONDS)
    while not _endpoint_ready(path, ready_by):
        time.sleep(min(0.05, _remaining(ready_by)))
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as channel:
        channel.settimeout(_remaining(ready_by))
        channel.connect(str(path))
        if not home_profile():
            return _FAILED
        channel.settimeout(_remaining(ready_by))
        channel.sendall(seed)
        channel.shutdown(socket.SHUT_WR)
        raw = bytearray()
        while len(raw) <= _LIMIT:
            channel.settimeout(_remaining(deadline))
            part = channel.recv(_LIMIT + 1 - len(raw))
            if not part:
                return _result(raw) if raw else _FAILED
            raw.extend(part)
    return _FAILED


def _staff_home():
    from hermes_constants import PROFILE_ID_RE, get_default_hermes_root, get_process_hermes_home, get_hermes_home

    root = Path(get_default_hermes_root())
    # 공유 게이트웨이는 루트에서 실행되지만 도구 문맥은 직원별로 분리된다.
    home = Path(get_hermes_home())
    process = Path(get_process_hermes_home()).resolve(strict=True)
    if (not root.is_absolute() or not home.is_absolute() or home.parent.name != "profiles"
            or home.name == "default" or not PROFILE_ID_RE.fullmatch(home.name)
            or not home.is_dir()):
        return None
    expected = root.resolve(strict=True) / "profiles" / home.name
    return expected if home.resolve(strict=True) == expected and process in (root.resolve(strict=True), expected) else None


def register_staff(ctx):
    """직원 홈에 단독 설치된다. HEJO 실행 환경이나 DB를 불러오지 않는다."""
    try:
        home = _staff_home()
        if home is None or ctx.profile_name != home.name:
            return

        pid = os.getpid()

        def home_profile():
            if _staff_home() == home and ctx.profile_name == home.name and os.getpid() == pid:
                return home.name
            return None

        params = TOOL_SCHEMA["parameters"]
        properties = dict(params["properties"], action={"type": "string", "enum": [UNLOCK, PAYMENT]},
                          operation={"type": "string", "enum": list(OPERATIONS)})
        schema = dict(TOOL_SCHEMA, parameters=dict(params, properties=properties), description=(
            "자신의 외부 비밀번호 관리자 잠금은 action을 생략하고 헤드에 요청합니다. "
            "잠금 해제는 먼저 browser_vault(action=list)의 locked[].backend에서 잠김을 확인하고 "
            "현재 업무에 필요한 관리자만 manager에 지정하세요(action=vault.unlock). "
            "목록 누락이나 조회 오류로 잠금을 추정하지 마세요. "
            "결제는 직원 브라우저에서 결제 버튼 직전까지 준비한 뒤 action=payment.use, operation=execute로 요청하세요. "
            "금액·상품·수취인은 보내지 마세요. HEJO가 화면에서 직접 확인합니다. "
            "operation=fill(카드 정보 입력)은 지원 브라우저에서만 승인될 수 있습니다. "
            "결제 버튼은 직접 누르지 마세요. 승인되면 HEJO가 승인된 버튼만 한 번 누르고 결과를 확인합니다. "
            "비밀번호를 입력하거나 요청하지 마세요. "
            "ok=false여도 request가 있으면 같은 턴에서 그 번호로 hejo_vault_wait를 한 번만 호출하세요. "
            "request가 없으면 중단하고 재시도하지 마세요."
        ))
        proofs = _Proofs()

        def wait(args, **kwargs):
            try:
                if (os.getpid() != pid or not isinstance(args, dict) or args.keys() != {"request"}
                        or not isinstance(args["request"], str) or not re.fullmatch(_REFERENCE, args["request"])
                        or not home_profile()):
                    return _FAILED
                request = args["request"]
                session = kwargs.get("session_id")
                if not isinstance(session, str):
                    return _FAILED
                proof = proofs.take(session, request)
                if proof is None or time.monotonic() >= proof[0]:
                    return _FAILED
                result = _wait(home.parent.parent, request, *proof, home_profile)
                return result if home_profile() and time.monotonic() < proof[0] else _FAILED
            except Exception:
                # 경로·통신 오류와 검증 실패는 같은 고정 응답으로 닫는다.
                return _FAILED

        ctx.register_tool(name=WAIT_SCHEMA["name"], toolset=schema["name"], schema=WAIT_SCHEMA, handler=wait)
        ctx.register_tool(name=schema["name"], toolset=schema["name"], schema=schema,
                          handler=make_handler(ctx, home_profile, None, proofs=proofs))
    except Exception:
        # 공개 프로필 문맥을 확인할 수 없으면 직원 도구를 제공하지 않는다.
        return


def request_kind(args, *, staff):
    """정확한 키 집합으로만 분류한다. 시작과 완료 프레임에 같은 함수를 적용한다."""
    if not isinstance(args, dict) or args.get("manager") not in MANAGERS:
        return None
    keys = args.keys()
    if keys == {"manager"}:
        return "lock"
    if not staff:
        return None
    if keys == {"manager", "action"} and args["action"] == UNLOCK:
        return UNLOCK
    if (keys == {"manager", "action", "operation"} and args["action"] == PAYMENT
            and isinstance(args["operation"], str) and args["operation"] in OPERATIONS):
        return f"{PAYMENT}:{args['operation']}"
    return None


def valid_arguments(args, *, staff):
    return request_kind(args, staff=staff) is not None


def make_handler(ctx, home_profile, relay, *, proofs=None):
    registered_pid = os.getpid()
    registered = ctx.profile_name
    origin = home_profile()

    def handler(args, **kwargs):
        try:
            # 상속된 등록 문맥으로 다른 프로세스의 런타임에 요청하지 않는다.
            if os.getpid() != registered_pid:
                return _FAILED
            session = kwargs.get("session_id")
            if not valid_arguments(args, staff=proofs is not None):
                return _FAILED
            manager = args["manager"]
            if (isinstance(session, str) and session and session.isprintable()
                    and session == session.strip()
                    and isinstance(registered, str) and registered.strip()
                    and registered == origin == ctx.profile_name
                    # 홈 조회 중 호출 프로필이 교체되면 접수하지 않는다.
                    and home_profile() == registered and ctx.profile_name == registered):
                if proofs is not None:
                    # 실제 접수는 HEJO가 현재 세션과 도구 시작·완료를 함께 검증한 뒤 결정한다.
                    return proofs.issue(registered, session)
                if relay is not None and relay(registered, session, manager) is True:
                    return '{"ok":true}'
        except Exception:
            # 호출 환경이나 내부 오류를 모델에 노출하지 않는다.
            return _FAILED
        return _FAILED

    return handler
