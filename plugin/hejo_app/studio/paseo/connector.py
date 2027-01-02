"""Paseo 데몬 연결부 D. 데몬 WebSocket(JSON 텍스트 프레임)만 쓴다.

유닉스 주소(Paseo 전용 소켓)는 소켓 권한이 인증이므로 접속 직전에 소유자·권한을 확인하고 hello에 인증을 싣지 않는다.
TCP 주소(구버전 Paseo)는 연결할 때 `<home>/local-credential`에서 로컬 자격을 읽어 hello에만 싣고 보관하지 않는다.
한 번의 접속에서 둘 중 하나만 쓰고, 실패해도 다른 쪽으로 넘어가지 않는다.
압축 프레임 코덱·바이너리 청크는 광고하지 않는다(루프백 연결은 공식 클라이언트도 광고하지 않는다).
"""

from __future__ import annotations

import errno
import hashlib
import json
import os
import re
import stat
import threading
import time
import uuid
from contextlib import contextmanager
from pathlib import Path
from typing import Any, Callable, Iterator

from . import hub, policy as _policy
from .ws import Endpoint, WebSocket, WebSocketClosed, WebSocketError, WebSocketTimeout, parse_endpoint

PROTOCOL_VERSION = 1
ROLE_WORKFLOW_PLUGIN_ID = "role-workflow"
SUMMARY_CHARS = 200
MAX_CREDENTIAL_BYTES = 4096
_GUEST_TOOL_ID = f"mcp__{_policy.GUEST_SERVER}__{_policy.GUEST_TOOL}"

# 이 연결부가 이해하는 것만 광고한다. frame_codecs·binary_chunking_v1·plugin_binary_payloads는 넣지 않는다.
HELLO_CAPABILITIES = {
    "hello_rejection": True,
    "evolvable_hello_rejection": True,
    "owned_subscriptions": True,
    "explicit_event_subscriptions": True,
    "selective_agent_timeline": True,
    "provider_subagents": True,
    "projected_subagent_timeline": True,
    # 이 둘이 없으면 데몬은 플러그인 기록 항목(type plugin, 예: role-workflow 카드)을 말없이 걸러 낸다(0.21.1 실측).
    "plugin_timeline_items": True,
    "timeline_notifications": True,
}
# 묶음 개발실의 접속만 더하는 것: 연결된 프로젝트가 없는 작업 공간의 세션도 목록·단건 조회로 받는다.
_HUB_CAPABILITIES = {**HELLO_CAPABILITIES, "projectless_workspaces": True}
# role-workflow 플러그인 호출 중 HEJO가 부를 수 있는 것만. 그 밖의 이름은 연결 전에 거절한다.
FLOW_METHODS = frozenset({
    "workflow.select-mode", "workflow.begin-development", "workflow.select-placement", "workflow.select-executor",
    "workflow.select-plan-review", "workflow.follow-up-action", "workflow.control",
    "workflow.cancel-implementation-reservation", "workflow.models", "workflow.review-options", "workflow.status",
    "workflow.push-prepare", "workflow.push-execute", "workflow.push-recheck",
})
TEXT_CHARS = 20000
# user_message 보낸 곳 판별(message_origin). HEJO 서버가 보내는 모든 메시지 id의 접두와 개발 흐름 플러그인의 표시.
ORIGINS = ("hejo", "lead", "workflow", "paseo")
HEJO_MESSAGE_PREFIX = "hejo-"
# 개발팀장이 hejo_devroom order·tell로 보낸 메시지 id 접두(HEJO 접두의 하위 이름공간).
LEAD_MESSAGE_PREFIX = "hejo-lead-"
WORKFLOW_MESSAGE_PREFIX = "role-workflow-"
# role-workflow가 세션에 보내는 지시의 머리말(플러그인 소스 server/engine.ts·start-instructions.ts·general-mode.ts·
# delivery-exits.ts에서 확인한 것만). 추적 전달은 본문 끝에 "\n전달 ID: <id>"를 붙인다.
WORKFLOW_HEADS = (
    "작업 ID:", "역할:", "단독개발을 시작합니다. 진행 방식:", "진행 방식: 병렬개발.", "진행 방식: 교차개발",
    "[병렬개발 · 시작 지시]", "[교차개발", "[다시 보냄] 이전 지시(전달 ID:", "단순 개발을 시작합니다.",
    "현재 대화에서 하위 에이전트에게 맡길 개발 계획", "병렬개발 계획을 작성하고", "단일 개발 계획을 작성하세요.",
    "승인 범위 안의 조정 항목을 확인하세요.", "사용자가 일반개발로 전환했습니다.", "중단된 지점부터 이어서 진행하세요.",
    "직전 계획 응답은 전달 연관성을", "현재 대화의 상태와 이미 끝낸 작업을 확인하고 사용 한도에 막힌 지점부터",
)
WORKFLOW_DELIVERY_MARK = "\n전달 ID: "
# 주제마다 새로 만드는 작업 공간(+주 세션)과 그 작업 공간의 새 탭(세션)의 생성 키 이름공간. 격리 세션(요청 ID
# 그대로)과 겹치지 않는다.
_WORKSPACE_KEY_PREFIX = "hejo-workspace-"
_TAB_KEY_PREFIX = "hejo-tab-"
# 세션 상태 → 계약 state(jobs.py의 대응표와 같은 값). 그 밖은 unknown.
TAB_STATES = {"initializing": "queued", "running": "running", "idle": "waiting", "error": "failed"}
# tabs()가 읽는 세션 수 상한(여러 쪽이어도 여기까지만).
TABS_READ_LIMIT = 200
TAB_TITLE_CHARS = 200
# 보관·해제·작업 공간 생성은 데몬이 실행 중단·정리를 함께 하므로 기본보다 오래 기다린다.
_SLOW_TIMEOUT = 60.0
# 보관 취소 뒤 다시 불러오는 닫힌 세션 수 상한(한 주제의 탭 수 한도와 같다).
_RELOAD_LIMIT = 20
# 공유 문맥(shared) 하나가 읽기를 위해 접속을 시도하는 횟수. 실패한 시도도 센다.
SHARED_ATTEMPTS = 2
# 이 코드로 끝난 읽기의 접속은 다시 쓰지 않는다.
_BROKEN_CODES = ("unavailable", "protocol", "timeout")
# 질문(AskUserQuestion) 닫기. Paseo 앱의 질문 양식 닫기와 같은 응답을 보낸다.
DISMISS_ACTION = {"id": "dismiss", "label": "닫기", "behavior": "deny"}
_QUESTION_ANSWER_CHARS = 4000
# 정책이 실제로 강제되려면 데몬이 이 기능을 알려야 한다.
# 세션 기록 사진(계약 **개발실 사진**). 이름은 200자까지, 읽는 파일은 ATTACHMENT_MAX_BYTES(16 MiB)까지.
IMAGE_NAME_CHARS = 200
IMAGE_READ_LIMIT = 16 * 1024 * 1024
IMAGES_PER_MESSAGE = 20
_IMAGE_ID = re.compile(r"^[A-Za-z0-9][A-Za-z0-9_.:-]{0,255}$")

REQUIRED_FEATURES = ("creationLifecycle", "toolPolicyEvaluation", "providerOptionControls", "nonAgentMessageQueue")


class PaseoUnavailable(Exception):
    """데몬에 닿지 못했거나 결과를 확인하지 못했다. 메시지에 자격·본문을 넣지 않는다.

    code: unavailable | not_configured | endpoint | auth | unsupported | protocol | timeout |
          not_found | busy | pending | outcome_unknown | conflict | rejected |
          refused(보내지 않고 거절: worktree 작업 공간 보관)
    phase: "connect"이면 연결·인사(hello)가 끝나기 전에 실패해 데몬에 어떤 요청도 보내지 않았다(세션 생성 등
           부작용이 없었음이 확실하다). 그 밖은 None(요청을 보낸 뒤일 수 있다).
    """

    def __init__(self, message: str, *, code: str = "unavailable", detail: str | None = None):
        super().__init__(message)
        self.code = code
        self.phase: str | None = None
        # rpc_error의 데몬 원문(내부 판단용). 사용자에게 그대로 보이지 않는다.
        self.detail = detail


def stat_quietly(call: Callable[[Any], os.stat_result], path: Any) -> tuple[os.stat_result | None, int | None]:
    """(결과, None) 또는 (None, errno). OSError에는 경로가 들어 있어 예외 체인에 남지 않게 여기서 끝낸다."""
    try:
        return call(path), None
    except OSError as exc:
        return None, exc.errno
    except ValueError:                             # 경로에 쓸 수 없는 문자
        return None, errno.EINVAL


def _check_agent_id(session: str) -> str:
    # 데몬은 접두어·제목으로도 찾으므로 완전한 ID만 보낸다.
    if not _policy.is_agent_id(session):
        raise ValueError("session must be a full agent id")
    return session


def _check_key(name: str, value: str) -> str:
    if not isinstance(value, str) or not 1 <= len(value) <= 512:
        raise ValueError(f"{name} must be 1..512 characters")
    return value


def _check_target(target: Any) -> tuple[str, str]:
    """보관 대상: ("workspace", 작업 공간 id) 또는 ("session", 세션 id)."""
    if not isinstance(target, tuple) or len(target) != 2:
        raise ValueError("target must be (kind, id)")
    kind, tid = target
    if kind == "session":
        return kind, _check_agent_id(tid)
    if kind == "workspace":
        return kind, _check_key("workspace", tid)
    raise ValueError("target kind must be workspace or session")


def _native_config(*, cwd: str, title: str, model: str | None, reasoning: str | None,
                   prompt: str, message_id: str) -> dict:
    """Paseo 앱에서 직접 만든 세션과 같은 조건의 세션 설정(provider, cwd, title, 선택 model·thinkingOptionId만).
    도구 제한·추가 MCP 서버·시스템 지시·모드는 넣지 않는다. 입력 오류는 연결 전에 ValueError."""
    _check_key("message_id", message_id)
    if not isinstance(cwd, str) or not cwd.startswith("/"):
        raise ValueError("cwd must be an absolute path")
    if not isinstance(title, str) or not title.strip():
        raise ValueError("title must be non-empty")
    if not isinstance(prompt, str) or not prompt.strip():
        raise ValueError("prompt must be non-empty")
    config: dict = {"provider": _policy.SESSION_POLICY["provider"], "cwd": cwd,
                    "title": title.strip()[:_policy.MAX_TITLE_CHARS]}
    if model is not None:
        if not isinstance(model, str) or not model:
            raise ValueError("model must be a non-empty string")
        config["model"] = model
    if reasoning is not None:
        if not isinstance(reasoning, str) or not reasoning:
            raise ValueError("reasoning must be a non-empty string")
        config["thinkingOptionId"] = reasoning
    return config


def _paseo_images(images: Any) -> list[dict]:
    """서비스가 판정한 사진 [{mime, data_base64}] → Paseo 메시지의 images [{data, mimeType}]. 모양이 틀리면 ValueError."""
    if images is None:
        return []
    if not isinstance(images, list):
        raise ValueError("images must be a list")
    out = []
    for item in images:
        if not (isinstance(item, dict) and isinstance(item.get("mime"), str) and item["mime"].startswith("image/")
                and isinstance(item.get("data_base64"), str) and item["data_base64"]):
            raise ValueError("image must have mime and data_base64")
        out.append({"data": item["data_base64"], "mimeType": item["mime"]})
    return out


def _creation_error(error: Any, creation: dict, what: str) -> PaseoUnavailable:
    """작업 공간과 세션 생성 응답의 오류를 공통 코드로 분류한다."""
    text = str(error or "")
    if "outcome_unknown" in text or creation.get("outcomeUnknown"):
        return PaseoUnavailable(f"{what} creation outcome is unknown", code="outcome_unknown")
    if "key_conflict" in text:
        return PaseoUnavailable(f"request id was used with a different {what} config", code="conflict")
    return PaseoUnavailable(f"{what} creation failed", code="rejected")


class _Connection:
    def __init__(self, ws: WebSocket, server_info: dict, timeout: float):
        self.ws = ws
        self.server_info = server_info
        self.timeout = timeout

    @property
    def features(self) -> dict:
        f = self.server_info.get("features")
        return f if isinstance(f, dict) else {}

    def request(self, message: dict, response_type: str, *, timeout: float | None = None,
                request_id: str | None = None, match: Callable[[dict], bool] | None = None,
                on_message: Callable[[str, dict], None] | None = None) -> dict:
        """request_id를 주면 새 ID 대신 그 값을 싣는다(권한 응답처럼 요청 ID가 대상 ID인 메시지).
        match를 주면 response_type 응답 중 그 조건을 만족하는 것만 받는다."""
        rid = request_id if request_id is not None else str(uuid.uuid4())
        body = dict(message, requestId=rid)
        try:
            self.ws.send_text(json.dumps({"type": "session", "message": body}, ensure_ascii=False))
        except WebSocketError:
            raise PaseoUnavailable("daemon send failed") from None
        deadline = time.monotonic() + (self.timeout if timeout is None else timeout)
        while True:
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                self.ws.close(1000)
                raise PaseoUnavailable(f"{message['type']} timed out", code="timeout")
            try:
                frame = self.ws.recv(remaining)
            except TimeoutError:
                raise PaseoUnavailable(f"{message['type']} timed out", code="timeout") from None
            except WebSocketClosed:
                raise PaseoUnavailable("daemon closed the connection") from None
            except WebSocketError:
                raise PaseoUnavailable("daemon connection failed") from None
            if isinstance(frame, bytes):
                if frame[:1] == b"\x31":  # 협상하지 않은 FrameTransport 청크/압축 프레임
                    self.ws.close(1002)
                    raise PaseoUnavailable("daemon sent an unnegotiated frame", code="protocol")
                continue
            try:
                envelope = json.loads(frame)
            except ValueError:
                continue
            if not isinstance(envelope, dict) or envelope.get("type") != "session":
                continue
            inner = envelope.get("message")
            if not isinstance(inner, dict):
                continue
            payload = inner.get("payload")
            if not isinstance(payload, dict) or payload.get("requestId") != rid:
                continue
            if inner.get("type") == "rpc_error":
                raise PaseoUnavailable(f"{message['type']} failed: {str(payload.get('error'))[:200]}",
                                       code="rejected", detail=str(payload.get("error"))[:4000])
            if on_message is not None and isinstance(inner.get("type"), str):
                on_message(inner["type"], payload)
            if inner.get("type") == response_type and (match is None or match(payload)):
                return payload

    def close(self) -> None:
        self.ws.close(1000)


class _SharedReads:
    """공유 문맥 하나의 읽기 접속. 첫 읽기 때 열고, 실패한 시도까지 세어 SHARED_ATTEMPTS번만 접속한다."""

    def __init__(self, connect: Callable[[], _Connection]):
        self._connect = connect
        self._conn: _Connection | None = None
        self._left = SHARED_ATTEMPTS

    def optional(self, fn: Callable[[_Connection], Any]) -> Any:
        """상세 응답을 보강할 때만 쓴다. 새 접속이나 자동 재시도는 하지 않는다."""
        if self._conn is None:
            return None
        try:
            return fn(self._conn)
        except PaseoUnavailable as exc:
            if exc.code in _BROKEN_CODES:
                self.close()
            return None

    def run(self, fn: Callable[[_Connection], Any]) -> Any:
        retried = False
        while True:
            conn = self._conn or self._open(retried)
            try:
                return fn(conn)
            except PaseoUnavailable as exc:
                if exc.code not in _BROKEN_CODES:
                    raise                          # 데몬의 거절: 접속은 멀쩡하다
                self.close()                       # 늦게 온 응답이 다음 읽기에 섞이지 않게 버린다
                if exc.code != "unavailable" or retried or not self._left:
                    raise
            retried = True

    def _open(self, retried: bool) -> _Connection:
        try:
            if not self._left:
                raise PaseoUnavailable("shared connection attempts are used up")
            self._left -= 1
            self._conn = self._connect()
        except PaseoUnavailable as exc:
            if not retried:                        # 다시 하는 읽기는 앞 접속에 이미 실어 보냈다
                exc.phase = "connect"
            raise
        return self._conn

    def close(self) -> None:
        conn, self._conn = self._conn, None
        if conn is not None:
            conn.close()


class PaseoConnector:
    # 격리 세션 조건(슬래시 명령 끔)에서는 "/compact"가 거절되는 것을 격리 데몬에서 확인했다.
    # 확인된 압축 경로가 생길 때까지 압축을 지원한다고 밝히지 않는다.
    supports_compact = False

    def __init__(self, home: Path | None = None, endpoint: str | None = None, *, timeout: float = 15.0):
        self._home = Path(home) if home is not None else None
        self._endpoint: Endpoint | None = None
        if endpoint is not None:
            try:
                self._endpoint = parse_endpoint(endpoint)
            except WebSocketError as exc:
                raise PaseoUnavailable(str(exc), code="endpoint") from None
        self._timeout = float(timeout)
        self._client_id = f"hejo-studio-{uuid.uuid4().hex}"
        self._local = threading.local()            # WebSocket은 스레드 안전하지 않아 공유 접속도 스레드별이다

    # ---- 연결 ----
    def _resolve(self) -> tuple[Path, Endpoint]:
        home = self._home
        if home is None:
            env = os.environ.get("PASEO_HOME")
            if not env:
                raise PaseoUnavailable("paseo home is not configured", code="not_configured")
            home = Path(env)
        endpoint = self._endpoint
        if endpoint is None:
            env = os.environ.get("PASEO_LISTEN")
            if not env:
                raise PaseoUnavailable("paseo endpoint is not configured", code="not_configured")
            try:
                endpoint = parse_endpoint(env)
            except WebSocketError as exc:
                raise PaseoUnavailable(str(exc), code="endpoint") from None
        return home, endpoint

    @staticmethod
    def _read_credential(home: Path) -> str:
        path = home / "local-credential"
        try:
            fd = os.open(path, os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0))
        except OSError:
            raise PaseoUnavailable("local credential is unavailable", code="auth") from None
        try:
            st = os.fstat(fd)
            if not stat.S_ISREG(st.st_mode) or st.st_size > MAX_CREDENTIAL_BYTES:
                raise PaseoUnavailable("local credential is unavailable", code="auth")
            data = os.read(fd, MAX_CREDENTIAL_BYTES + 1)
        except OSError:
            raise PaseoUnavailable("local credential is unavailable", code="auth") from None
        finally:
            os.close(fd)
        try:
            token = data.decode("utf-8").strip()
        except UnicodeDecodeError:
            raise PaseoUnavailable("local credential is unavailable", code="auth") from None
        if not token:
            raise PaseoUnavailable("local credential is unavailable", code="auth")
        return token

    @staticmethod
    def _check_socket(path: str) -> None:
        """전용 소켓이 이 사용자만 쓸 수 있는 진짜 소켓인지 본다. 소켓이 없으면 unavailable, 그 밖은 auth다."""
        st, error = stat_quietly(os.lstat, path)
        if error == errno.ENOENT:
            raise PaseoUnavailable("daemon socket is missing")
        if st is None:
            raise PaseoUnavailable("daemon socket could not be checked", code="auth")
        if not stat.S_ISSOCK(st.st_mode):          # lstat이므로 심볼릭 링크도 여기서 걸린다
            raise PaseoUnavailable("daemon socket is not a socket", code="auth")
        if st.st_uid != os.getuid() or stat.S_IMODE(st.st_mode) & 0o077:
            raise PaseoUnavailable("daemon socket is not private to this user", code="auth")
        # 부모 폴더를 다른 사용자가 쓸 수 있으면 확인한 소켓이 접속 전에 바뀔 수 있다.
        parent, _ = stat_quietly(os.stat, os.path.dirname(path))
        if parent is None or parent.st_uid != os.getuid() or stat.S_IMODE(parent.st_mode) & 0o022:
            raise PaseoUnavailable("daemon socket folder is not private to this user", code="auth")

    def _connect(self, capabilities: dict = HELLO_CAPABILITIES) -> _Connection:
        home, endpoint = self._resolve()
        owner_socket = endpoint.kind == "unix"
        if owner_socket:
            self._check_socket(endpoint.path)
        try:
            ws = WebSocket.connect(endpoint, timeout=self._timeout)
        except WebSocketError as exc:
            timed_out = owner_socket and isinstance(exc, WebSocketTimeout)
            raise PaseoUnavailable("daemon is unreachable", code="timeout" if timed_out else "unavailable") from None
        try:
            hello = {
                "type": "hello",
                "clientId": self._client_id,
                "clientType": "cli",
                "protocolVersion": PROTOCOL_VERSION,
                "capabilities": dict(capabilities),
                "clientInfo": {"name": "hejo-studio", "appKind": "cli"},
            }
            if not owner_socket:
                hello["auth"] = {"kind": "localCredential", "token": self._read_credential(home)}
            try:
                ws.send_text(json.dumps(hello))
            finally:
                hello.pop("auth", None)
                del hello
            info = self._await_server_info(ws)
        except BaseException:
            ws.close(1000)
            raise
        conn = _Connection(ws, info, self._timeout)
        missing = [f for f in REQUIRED_FEATURES if conn.features.get(f) is not True]
        if missing:
            conn.close()
            raise PaseoUnavailable("daemon lacks required features: " + ",".join(missing), code="unsupported")
        return conn

    def _await_server_info(self, ws: WebSocket) -> dict:
        deadline = time.monotonic() + self._timeout
        while True:
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                raise PaseoUnavailable("hello timed out", code="timeout")
            try:
                frame = ws.recv(remaining)
            except TimeoutError:
                raise PaseoUnavailable("hello timed out", code="timeout") from None
            except WebSocketClosed as exc:
                code = "auth" if exc.code in (4401, 4002) else ("unsupported" if exc.code == 4003 else "unavailable")
                raise PaseoUnavailable(f"daemon refused hello ({exc.code})", code=code) from None
            except WebSocketError:
                raise PaseoUnavailable("daemon connection failed") from None
            if isinstance(frame, bytes):
                continue
            try:
                msg = json.loads(frame)
            except ValueError:
                continue
            if not isinstance(msg, dict):
                continue
            if msg.get("type") == "hello.rejected":
                reason = str(msg.get("reason"))[:64]
                code = "unsupported" if reason == "incompatible_protocol" else "auth"
                raise PaseoUnavailable(f"daemon rejected hello ({reason})", code=code)
            inner = msg.get("message") if msg.get("type") == "session" else None
            if not isinstance(inner, dict) or inner.get("type") != "status":
                continue
            payload = inner.get("payload")
            if not isinstance(payload, dict) or payload.get("status") != "server_info":
                continue
            # 자격 없이도 받아 주는 데몬(비밀번호 미설정)이 있으므로 로컬 자격으로 인증됐는지 확인한다.
            if payload.get("localCredentialAuth") is not True:
                raise PaseoUnavailable("daemon did not accept the local credential", code="auth")
            return payload

    def _with(self, fn: Callable[[_Connection], Any], capabilities: dict = HELLO_CAPABILITIES) -> Any:
        try:
            conn = self._connect(capabilities)
        except PaseoUnavailable as exc:
            exc.phase = "connect"      # 요청을 하나도 보내지 않았다(발주 재시도 판단에 쓴다)
            raise
        try:
            return fn(conn)
        finally:
            conn.close()

    @contextmanager
    def shared(self) -> Iterator[None]:
        """이 스레드의 읽기가 문맥 안에서 접속 하나를 함께 쓴다. 첫 읽기 때 접속하고 나갈 때 닫는다.
        겹쳐 열면 바깥 문맥을 쓴다. 쓰기는 문맥 안에서도 호출마다 따로 접속한다."""
        if getattr(self._local, "reads", None) is not None:
            yield
            return
        reads = self._local.reads = _SharedReads(self._connect)
        try:
            yield
        finally:
            self._local.reads = None
            reads.close()

    def _read(self, fn: Callable[[_Connection], Any]) -> Any:
        """읽기 전용. 끊기면 fn을 처음부터 다시 부를 수 있으므로 쓰기에는 쓰지 않는다."""
        reads = getattr(self._local, "reads", None)
        return self._with(fn) if reads is None else reads.run(fn)

    # ---- 공통 조회 ----
    @staticmethod
    def _fetch_agent(conn: _Connection, session: str, *, timeout: float | None = None) -> dict | None:
        p = conn.request({"type": "fetch_agent_request", "agentId": session}, "fetch_agent_response",
                         **({} if timeout is None else {"timeout": timeout}))
        if p.get("error"):
            raise PaseoUnavailable("agent lookup failed", code="rejected")
        agent = p.get("agent")
        return agent if isinstance(agent, dict) else None

    @staticmethod
    def _parent_entries(conn: _Connection, session: str, limit: int, *, strict: bool = False,
                        timeout: float | None = None, require_complete_tail: bool = False) -> list[dict]:
        p = conn.request({"type": "fetch_agent_timeline_request", "agentId": session, "direction": "tail",
                          "limit": limit}, "fetch_agent_timeline_response", **({} if timeout is None else {"timeout": timeout}))
        if p.get("error"):
            raise PaseoUnavailable("timeline lookup failed", code="not_found")
        entries = p.get("entries")
        if (strict or require_complete_tail) and (p.get("agentId") != session or not isinstance(entries, list) or len(entries) > limit):
            raise hub.Unreadable("timeline")
        if require_complete_tail and (any(p.get(k) for k in ("gap", "staleCursor", "hasNewer", "reset"))
                                      or not all(isinstance(e, dict) for e in entries)):
            raise hub.Unreadable("timeline")
        return [e for e in entries if isinstance(e, dict)] if isinstance(entries, list) else []

    @staticmethod
    def _subagents(conn: _Connection, session: str) -> list[dict]:
        p = conn.request({"type": "agent.provider_subagents.list.request", "parentAgentId": session},
                         "agent.provider_subagents.list.response")
        if p.get("error"):
            raise PaseoUnavailable("subagent lookup failed", code="not_found")
        subs = p.get("subagents")
        return [s for s in subs if isinstance(s, dict) and isinstance(s.get("id"), str)] if isinstance(subs, list) else []

    @staticmethod
    def _sub_rows(conn: _Connection, session: str, sub_id: str, limit: int) -> list[dict]:
        p = conn.request({"type": "agent.provider_subagents.timeline.get.request", "parentAgentId": session,
                          "subagentId": sub_id, "direction": "tail", "limit": limit},
                         "agent.provider_subagents.timeline.get.response")
        if p.get("error"):
            raise PaseoUnavailable("subagent timeline lookup failed", code="not_found")
        rows = p.get("rows")
        return [r for r in rows if isinstance(r, dict)] if isinstance(rows, list) else []

    # ---- 공개 ----
    def catalog(self) -> list[dict]:
        def run(conn: _Connection) -> list[dict]:
            p = conn.request({"type": "list_provider_models_request", "provider": _policy.SESSION_POLICY["provider"]},
                             "list_provider_models_response", timeout=max(self._timeout, 90.0))
            if p.get("error"):
                raise PaseoUnavailable("model catalog failed", code="rejected")
            out = []
            models = p.get("models")
            if not isinstance(models, list):
                return []
            for m in models:
                if not isinstance(m, dict) or not isinstance(m.get("id"), str):
                    continue
                options = m.get("thinkingOptions")
                reasoning = [{"id": t["id"], "label": str(t.get("label", t["id"]))}
                             for t in (options if isinstance(options, list) else [])
                             if isinstance(t, dict) and isinstance(t.get("id"), str)]
                ctx = m.get("contextWindowMaxTokens")
                out.append({
                    "id": m["id"],
                    "label": str(m.get("label", m["id"])),
                    "reasoning": reasoning,
                    "default_reasoning": m.get("defaultThinkingOptionId") if isinstance(m.get("defaultThinkingOptionId"), str) else None,
                    "context_max": int(ctx) if _num(ctx) and ctx > 0 else None,
                })
            return out
        return self._read(run)

    def ensure_session(self, request_id: str, *, cwd: str, title: str, model: str | None,
                       reasoning: str | None, guest_tool: dict) -> dict:
        key = _check_key("request_id", request_id)
        config = _policy.session_config(cwd=cwd, title=title, model=model, reasoning=reasoning, guest_tool=guest_tool)

        def run(conn: _Connection) -> dict:
            # 첫 요청(initialPrompt)은 넣지 않는다.
            return self._create_once(conn, key, lambda: {"config": config})
        return self._with(run)

    def ensure_workspace_session(self, request_id: str, *, cwd: str, title: str, model: str | None,
                                 reasoning: str | None, prompt: str, message_id: str,
                                 images: list[dict] | None = None) -> dict:
        """cwd 폴더를 가리키는 **새** Paseo 작업 공간(제목 title)과 그 안의 주 세션을 만들고 첫 요청을 함께 보낸다.
        세션 설정은 Paseo 앱에서 직접 만든 세션과 같다(_native_config). 같은 request_id는 작업 공간 하나·세션 하나·첫 요청 한 번이다.
        반환 {"workspace": id, "session": id, "created": bool}. 실패 code는 _create_once와 같은 분류
        (rejected, pending, outcome_unknown, conflict, not_found)."""
        _check_key("request_id", request_id)
        config = _native_config(cwd=cwd, title=title, model=model, reasoning=reasoning, prompt=prompt,
                                message_id=message_id)
        key = workspace_key(request_id)
        agent = {"config": config, "initialPrompt": prompt, "clientMessageId": message_id, "labels": {}}
        if images:
            agent["images"] = _paseo_images(images)      # 첫 요청에 함께 싣는 사진(없으면 이전 모양 그대로)

        def run(conn: _Connection) -> dict:
            # 1) 같은 키의 생성 기록부터 조회한다.
            look = conn.request({"type": "creation.subscribe.request", "kind": "workspace", "idempotencyKey": key,
                                 "subscribe": False}, "creation.subscribe.response")
            if look.get("error"):
                raise PaseoUnavailable("creation lookup failed", code="rejected")
            snap = look.get("snapshot")
            if isinstance(snap, dict):
                if snap.get("outcomeUnknown"):
                    raise PaseoUnavailable("workspace creation outcome is unknown", code="outcome_unknown")
                if snap.get("phase") == "completed":
                    wid, aid = snap.get("workspaceId"), snap.get("agentId")
                    if not (isinstance(wid, str) and wid and isinstance(aid, str) and aid):
                        raise PaseoUnavailable("workspace creation record lacks ids", code="outcome_unknown")
                    # 완료 뒤의 조회 거절은 생성 거절이 아니다. 같은 요청의 재시도 지문을 유지한다.
                    if not _policy.is_agent_id(aid) or not wid.strip() or len(wid) > 512:
                        raise PaseoUnavailable("invalid workspace creation record", code="protocol")
                    try:
                        observed = self._fetch_agent(conn, aid)
                    except PaseoUnavailable as exc:
                        if exc.code != "rejected":
                            raise
                        raise PaseoUnavailable("created session lookup rejected", code="protocol") from None
                    if observed is None:
                        raise PaseoUnavailable("created session no longer exists", code="not_found")
                    if observed.get("id") != aid or observed.get("workspaceId") != wid:
                        raise PaseoUnavailable("created session does not match record", code="protocol")
                    return {"workspace": wid, "session": aid, "created": False}
                if snap.get("phase") != "failed":
                    raise PaseoUnavailable("workspace creation is still in progress", code="pending")
                # 확정 실패: 같은 키로 다시 내면 데몬이 같은 기록으로 재시도한다.
            # 2) 생성. 폴더로 중복을 없애지 않고 항상 새 작업 공간을 만든다(force·worktree 없음).
            p = conn.request({"type": "workspace.create.request", "source": {"kind": "directory", "path": cwd},
                              "title": config["title"], "idempotencyKey": key, "agent": agent},
                             "workspace.create.response", timeout=max(self._timeout, _SLOW_TIMEOUT))
            creation = p.get("creation") if isinstance(p.get("creation"), dict) else {}
            if p.get("error") or creation.get("outcomeUnknown"):
                raise _creation_error(p.get("error"), creation, "workspace")
            ws, ag = p.get("workspace"), p.get("agent")
            wid = ws.get("id") if isinstance(ws, dict) else None
            aid = ag.get("id") if isinstance(ag, dict) else None
            if not (isinstance(wid, str) and wid and isinstance(aid, str) and aid):
                raise PaseoUnavailable("workspace creation returned no workspace or session", code="outcome_unknown")
            if not wid.strip() or len(wid) > 512 or not _policy.is_agent_id(aid):
                raise PaseoUnavailable("workspace creation returned invalid ids", code="protocol")
            if (creation.get("workspaceId") not in (None, wid) or creation.get("agentId") not in (None, aid)
                    or ag.get("workspaceId") not in (None, wid)):
                raise PaseoUnavailable("workspace creation returned mismatched ids", code="protocol")
            return {"workspace": wid, "session": aid, "created": True}
        return self._with(run)

    def ensure_tab(self, request_id: str, *, workspace: str, cwd: str, title: str, model: str | None,
                   reasoning: str | None, prompt: str, message_id: str, images: list[dict] | None = None) -> dict:
        """작업 공간 workspace 안에 새 세션(탭)을 만들고 첫 요청을 함께 보낸다. 세션 설정은 주 세션과 같다.
        같은 request_id는 세션 하나·첫 요청 한 번. 반환 {"session": id, "created": bool}."""
        _check_key("request_id", request_id)
        _check_key("workspace", workspace)
        config = _native_config(cwd=cwd, title=title, model=model, reasoning=reasoning, prompt=prompt,
                                message_id=message_id)
        key = tab_key(request_id)
        shown = {"images": _paseo_images(images)} if images else {}

        def run(conn: _Connection) -> dict:
            return self._create_once(conn, key, lambda: {
                "workspaceId": workspace, "config": config, "initialPrompt": prompt,
                "clientMessageId": message_id, "labels": {}, **shown})
        return self._with(run)

    def _hub(self, run: Callable[[_Connection], Any]) -> Any:
        """묶음 개발실의 접속 하나. 응답의 모양이 다르면 protocol로 알린다. 코드 결함의 예외는 그대로 둔다."""
        try:
            return self._with(run, _HUB_CAPABILITIES)
        except hub.Unreadable as exc:
            raise PaseoUnavailable(str(exc), code="protocol") from None
        except RecursionError:
            raise PaseoUnavailable("nested too deeply", code="protocol") from None

    def hub_list(self) -> tuple[list[tuple[str | None, dict]], list[str], int]:
        """([(작업 공간, 표시할 항목)], [읽지 못한 항목마다 어긋난 곳], 받은 항목 수).
        같은 데몬 한 곳에서만 읽는다. 일부 페이지만 성공한 목록을 돌려주지 않는다."""
        def run(conn: _Connection):
            server = hub.server(conn.server_info, PROTOCOL_VERSION)
            rows, broken, seen, cursors, count = [], [], set(), set(), 0
            total = None
            page = {"limit": TABS_READ_LIMIT}
            deadline = time.monotonic() + conn.timeout
            while True:
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    raise PaseoUnavailable("agent list timed out", code="timeout")
                payload = conn.request({"type": "fetch_agents_request", "page": page,
                                        "filter": {"includeArchived": False, "excludeSubagents": True},
                                        "sort": [{"key": "created_at", "direction": "desc"}]},
                                       "fetch_agents_response", timeout=remaining)
                entries, info = payload.get("entries"), payload.get("pageInfo")
                if (payload.get("error") or not isinstance(entries, list) or len(entries) > TABS_READ_LIMIT
                        or not isinstance(info, dict) or type(info.get("hasMore")) is not bool):
                    raise hub.Unreadable("directory")
                # 총수는 일부 쪽에만 올 수 있다. 제외·오류 행도 수신한 원본 수에 포함한다.
                if "totalCount" in info:
                    declared = info["totalCount"]
                    if (type(declared) is not int or not 0 <= declared <= hub.MAX_AGENTS
                            or (total is not None and declared != total)):
                        raise hub.Unreadable("directory total")
                    total = declared
                count += len(entries)
                if count > hub.MAX_AGENTS or (cursors and not entries):
                    raise hub.Unreadable("incomplete directory")
                for entry in entries:
                    agent = entry.get("agent") if isinstance(entry, dict) else None
                    try:
                        row = hub.summary(server, agent)
                    except hub.Unreadable as exc:
                        broken.append(str(exc))
                        continue
                    if agent["id"] in seen:
                        raise hub.Unreadable("duplicate agent")
                    seen.add(agent["id"])
                    if row is not None:
                        rows.append(row)
                cursor = info.get("nextCursor")
                if not info["hasMore"]:
                    if cursor is not None or (total is not None and count != total):
                        raise hub.Unreadable("incomplete directory")
                    return rows, broken, count
                if (not entries or not isinstance(cursor, str) or not cursor.strip() or cursor in cursors
                        or count >= hub.MAX_AGENTS or (total is not None and count >= total)):
                    raise hub.Unreadable("directory cursor")
                cursors.add(cursor)
                page["cursor"] = cursor
        return self._hub(run)

    @staticmethod
    def _hub_target(conn, server, session):
        if hub.server(conn.server_info, PROTOCOL_VERSION) != server:
            raise PaseoUnavailable("wrong host", code="not_found")
        p = conn.request({"type": "fetch_agent_request", "agentId": session}, "fetch_agent_response")
        if p.get("error") or "agent" not in p:
            raise hub.Unreadable("agent lookup")
        row = hub.summary(server, p["agent"]) if p["agent"] is not None else None
        if row is None:
            raise PaseoUnavailable("agent not found", code="not_found")
        workspace, item = row
        if item["agent_id"] != session:
            raise hub.Unreadable("another agent")
        if item["state"] == "disconnected":
            raise PaseoUnavailable("agent is closed")
        agent = p["agent"]
        permissions = agent["pendingPermissions"]
        if len({entry["id"] for entry in permissions}) != len(permissions):
            raise hub.Unreadable("duplicate permission")
        return workspace, agent

    def hub_detail(self, server, session, check):
        def run(conn):
            workspace, agent = self._hub_target(conn, server, session)
            check(workspace)
            cards = [hub.card(server, session, perm, parsed)
                     for perm, parsed in zip(agent["pendingPermissions"], pending_of(agent), strict=True)]
            timeline = []
            for entry in self._parent_entries(conn, session, 40, strict=True):
                item = entry.get("item")
                if isinstance(item, dict) and item.get("type") in ("user_message", "assistant_message"):
                    actor = "user" if item["type"] == "user_message" else "parent"
                    message = hub.message(timeline_item(item, 0, actor, full=True))
                    if message:
                        timeline.append(message)
            check(workspace)
            return dict(state="connected", questions=cards, timeline=timeline)
        return self._hub(run)

    def hub_answer(self, server, session, body, check, reserve):
        def run(conn):
            workspace, agent = self._hub_target(conn, server, session)
            check(workspace)
            question_id = body["question_id"]
            perm = next((p for p in agent["pendingPermissions"] if p["id"] == question_id), None)
            if perm is None:
                return "resolved"
            parsed = pending_of({"pendingPermissions": [perm]})[0]
            card = hub.card(server, session, perm, parsed)
            if card["fingerprint"] != body["fingerprint"]:
                return "changed"
            action = body.get("action_id")
            if action and not any(a["id"] == action for a in card["actions"]):
                return "invalid"
            try:
                response = permission_response(perm, answers=body.get("answers"), action_id=action)
            except ValueError:
                return "invalid"
            if response["behavior"] == "allow" and card["blocked"]:
                return "invalid"
            prior = reserve(workspace)
            if prior:
                return prior
            try:
                self._respond(conn, session, question_id, response)
            except PaseoUnavailable as exc:
                if exc.code == "not_found":
                    return "resolved"
                if exc.code == "rejected":
                    return "rejected"
                raise
            return "accepted"
        return self._hub(run)

    def hub_send(self, server: str, session: str, text: str, *, message_id: str,
                 reserve: Callable[[str | None], bool]) -> None:
        """인사·대상 재조회·한 번의 전송에 같은 접속을 쓴다. 공유 읽기의 재시도를 타지 않는다.

        reserve가 True를 돌려준 뒤의 rejected·conflict는 데몬이 받지 않은 것이 분명한 전송이다(대기열 전송은 대기열에
        넣기 전에만 실패로 답한다. 0.22.3 소스 확인). 그 밖의 실패는 결과를 모른다."""
        _check_agent_id(session)

        def run(conn: _Connection):
            workspace, _ = self._hub_target(conn, server, session)
            if reserve(workspace):
                self._send_message(conn, session, text, message_id, strict=True)
        self._hub(run)

    def tabs(self, workspace: str, *, include_archived: bool = False) -> list[dict] | None:
        """화면에는 보관되지 않은 세션만 제한된 수로 보여 준다.

        삭제 확인 때는 보관된 세션도 필요하다. 목록이 불완전하면 None으로 거절한다.
        include_archived=True의 항목에만 archived(보관 여부)를 싣는다.
        """
        if not isinstance(workspace, str) or not 1 <= len(workspace) <= 512:
            return None

        def run(conn: _Connection) -> list[dict] | None:
            found: list[dict] = []
            cursor: str | None = None
            cursors: set[str] = set()
            while len(found) < TABS_READ_LIMIT:
                req: dict = {"type": "fetch_agents_request",
                             "filter": {"workspaceId": workspace, "excludeSubagents": True, "includeArchived": include_archived},
                             "sort": [{"key": "created_at", "direction": "asc"}],
                             "page": {"limit": TABS_READ_LIMIT}}
                if cursor:
                    req["page"]["cursor"] = cursor
                p = conn.request(req, "fetch_agents_response")
                entries = p.get("entries")
                if p.get("error") or not isinstance(entries, list):
                    raise PaseoUnavailable("agent list is malformed", code="protocol")
                for e in entries:
                    agent = e.get("agent") if isinstance(e, dict) else None
                    if not isinstance(agent, dict) or not isinstance(agent.get("id"), str) or not agent["id"]:
                        if include_archived:
                            return None
                        continue
                    if agent.get("archivedAt") and not include_archived:
                        continue
                    if agent.get("workspaceId") not in (None, workspace):
                        if include_archived:
                            return None
                        continue
                    if include_archived and not isinstance(agent.get("pendingPermissions"), list):
                        return None
                    found.append(agent)
                info = p.get("pageInfo") if isinstance(p.get("pageInfo"), dict) else {}
                nxt = info.get("nextCursor")
                if include_archived and (not isinstance(info.get("hasMore"), bool) or len(found) > TABS_READ_LIMIT):
                    return None
                if not info.get("hasMore"):
                    break
                if not entries or not isinstance(nxt, str) or not nxt or nxt in cursors or len(found) >= TABS_READ_LIMIT:
                    if include_archived:
                        return None
                    break
                cursors.add(nxt)
                cursor = nxt
            if include_archived and info.get("totalCount", len(found)) != len(found):
                return None
            seen: set[str] = set()
            out = []
            for agent in found:
                if agent["id"] in seen:
                    if include_archived:
                        return None
                    continue
                seen.add(agent["id"])
                out.append(agent)
            out.sort(key=lambda a: str(a.get("createdAt") or ""))   # 안정 정렬: 같은 시각은 받은 순서
            tabs = [_tab_of(a) for a in out[:TABS_READ_LIMIT]]
            if include_archived:
                for tab, agent in zip(tabs, out):
                    if agent.get("status") == "closed":
                        tab["state"] = "closed"
                    # 형식을 해석할 수 없는 권한 요청도 삭제를 막는다.
                    tab["pending"] = len(agent["pendingPermissions"])
                    tab["archived"] = bool(agent.get("archivedAt"))
            return tabs
        try:
            return self._read(run)
        except PaseoUnavailable:
            return None

    # ---- 보관 ----
    @staticmethod
    def _fetch_workspace(conn: _Connection, workspace: str) -> dict | None:
        p = conn.request({"type": "fetch_workspace_request", "workspaceId": workspace}, "fetch_workspace_response")
        if p.get("error"):
            raise PaseoUnavailable("workspace lookup failed", code="rejected")
        ws = p.get("workspace")
        return ws if isinstance(ws, dict) else None

    @staticmethod
    def _in_archive_list(conn: _Connection, workspace: str) -> bool:
        p = conn.request({"type": "workspace.archive.list.request", "workspaceId": workspace, "limit": 1},
                         "workspace.archive.list.response")
        rows = p.get("workspaces")
        return isinstance(rows, list) and any(isinstance(w, dict) and w.get("workspaceId") == workspace for w in rows)

    def _workspace_state(self, conn: _Connection, workspace: str) -> tuple[bool | None, dict | None]:
        """(보관 여부, 살아 있는 작업 공간 정보). 살아 있고 보관 진행 중이 아니면 False, 보관 목록에 있으면 True,
        어느 쪽도 아니면 None."""
        ws = self._fetch_workspace(conn, workspace)
        if ws is not None and not ws.get("archivingAt"):
            return False, ws
        return (True if self._in_archive_list(conn, workspace) else None), ws

    def _archived_one(self, conn: _Connection, kind: str, tid: str) -> bool | None:
        if kind == "session":
            agent = self._fetch_agent(conn, tid)
            return None if agent is None else bool(agent.get("archivedAt"))
        return self._workspace_state(conn, tid)[0]

    def archived_of(self, targets: Any) -> dict:
        """대상마다 보관 여부(True/False/None). 연결 하나로 읽는다. 대상 하나의 읽기 실패는 그 대상만 None,
        연결이 안 되면 전부 None. 키는 받은 target 그대로."""
        targets = list(targets)
        out: dict = {}
        checked: list[tuple[Any, str, str]] = []
        for t in targets:
            try:
                out[t] = None
            except TypeError:       # 해시할 수 없는 대상은 결과에 넣을 수 없다
                continue
            try:
                kind, tid = _check_target(t)
            except ValueError:
                continue
            checked.append((t, kind, tid))
        if not checked:
            return out

        def run(conn: _Connection) -> None:
            for t, kind, tid in checked:
                try:
                    out[t] = self._archived_one(conn, kind, tid)
                except PaseoUnavailable as exc:
                    if exc.code in _BROKEN_CODES:
                        raise       # 연결이 끊겼거나 응답이 없다: 읽지 못한 나머지는 None으로 남는다
                    out[t] = None
        try:
            self._read(run)
        except PaseoUnavailable:
            pass
        return out

    def archive(self, target: tuple[str, str]) -> None:
        """대상을 보관한다. 이미 보관됐으면 아무 요청도 보내지 않는다. 작업 공간 보관에는 force를 넣지 않고,
        worktree 종류면 보내지 않고 code refused. 실패는 PaseoUnavailable."""
        kind, tid = _check_target(target)

        def run(conn: _Connection) -> None:
            if kind == "session":
                agent = self._fetch_agent(conn, tid)
                if agent is None:
                    raise PaseoUnavailable("session not found", code="not_found")
                if agent.get("archivedAt"):
                    return
                conn.request({"type": "archive_agent_request", "agentId": tid}, "agent_archived",
                             timeout=max(self._timeout, _SLOW_TIMEOUT))
                return
            state, ws = self._workspace_state(conn, tid)
            if state is True:
                return
            if state is None:
                raise PaseoUnavailable("workspace not found", code="busy" if ws is not None else "not_found")
            if ws.get("workspaceKind") == "worktree":
                raise PaseoUnavailable("worktree workspaces are not archived", code="refused")
            p = conn.request({"type": "archive_workspace_request", "workspaceId": tid}, "archive_workspace_response",
                             timeout=max(self._timeout, _SLOW_TIMEOUT))
            if p.get("error") or p.get("canceled"):
                raise PaseoUnavailable("workspace archive failed", code="rejected")
        self._with(run)

    def unarchive(self, target: tuple[str, str]) -> None:
        """보관을 푼다. 보관되지 않았으면 아무 요청도 보내지 않는다. 세션은 다시 불러오기(refresh)로 풀며
        실행 중인 세션을 멈추므로 보관된 세션에만 보낸다. 실패는 PaseoUnavailable."""
        kind, tid = _check_target(target)

        def run(conn: _Connection) -> None:
            if kind == "session":
                agent = self._fetch_agent(conn, tid)
                if agent is None:
                    raise PaseoUnavailable("session not found", code="not_found")
                if not agent.get("archivedAt"):
                    return
                conn.request({"type": "refresh_agent_request", "agentId": tid}, "status",
                             timeout=max(self._timeout, _SLOW_TIMEOUT),
                             match=lambda p: p.get("status") == "agent_refreshed")
                return
            state, ws = self._workspace_state(conn, tid)
            if state is False:
                return
            if state is None:
                raise PaseoUnavailable("workspace not found", code="busy" if ws is not None else "not_found")
            p = conn.request({"type": "workspace.archive.undo.request", "workspaceId": tid},
                             "workspace.archive.undo.response", timeout=max(self._timeout, _SLOW_TIMEOUT))
            if p.get("accepted") is not True:
                raise PaseoUnavailable("workspace unarchive rejected", code="rejected")
            self._reload_closed(conn, tid)
        self._with(run)

    def _reload_closed(self, conn: _Connection, workspace: str) -> None:
        """보관 취소로 돌아온 세션은 닫힌(closed) 채라 상태를 알 수 없다(0.21.1 실측). 닫힌 세션만 다시 불러와 유휴로
        돌린다(실행 중인 세션에는 보내지 않는다). 보관은 이미 풀렸으므로 여기서의 실패는 무시한다(다음에 그 세션에
        글을 보내면 Paseo가 불러온다)."""
        try:
            p = conn.request({"type": "fetch_agents_request",
                              "filter": {"workspaceId": workspace, "excludeSubagents": True, "includeArchived": False},
                              "page": {"limit": _RELOAD_LIMIT}}, "fetch_agents_response")
            entries = p.get("entries") if isinstance(p.get("entries"), list) else []
            for e in entries[:_RELOAD_LIMIT]:
                agent = e.get("agent") if isinstance(e, dict) else None
                if not isinstance(agent, dict) or agent.get("status") != "closed" or agent.get("archivedAt"):
                    continue
                if not isinstance(agent.get("id"), str) or agent.get("workspaceId") not in (None, workspace):
                    continue
                conn.request({"type": "refresh_agent_request", "agentId": agent["id"]}, "status",
                             timeout=max(self._timeout, _SLOW_TIMEOUT),
                             match=lambda r: r.get("status") == "agent_refreshed")
        except PaseoUnavailable:
            return

    def _create_once(self, conn: _Connection, key: str, body: Callable[[], dict]) -> dict:
        # 1) 같은 키의 생성 기록부터 조회한다(재시작 뒤에도 데몬이 디스크에 남긴다).
        look = conn.request({"type": "creation.subscribe.request", "kind": "agent", "idempotencyKey": key,
                             "subscribe": False}, "creation.subscribe.response")
        if look.get("error"):
            raise PaseoUnavailable("creation lookup failed", code="rejected")
        snap = look.get("snapshot")
        if isinstance(snap, dict):
            agent_id = snap.get("agentId")
            if snap.get("outcomeUnknown"):
                raise PaseoUnavailable("session creation outcome is unknown", code="outcome_unknown")
            if snap.get("phase") == "completed" and isinstance(agent_id, str):
                if self._fetch_agent(conn, _check_agent_id(agent_id)) is None:
                    raise PaseoUnavailable("created session no longer exists", code="not_found")
                return {"session": agent_id, "created": False}
            if snap.get("phase") != "failed":
                raise PaseoUnavailable("session creation is still in progress", code="pending")
            # 확정 실패: 같은 키로 다시 내면 데몬이 같은 기록·같은 ID로 재시도한다.
        # 2) 생성.
        p = conn.request(dict(body(), type="agent.create.request", idempotencyKey=key), "agent.create.response")
        error = p.get("error")
        creation = p.get("creation") if isinstance(p.get("creation"), dict) else {}
        if error or creation.get("outcomeUnknown"):
            raise _creation_error(error, creation, "session")
        agent = p.get("agent")
        agent_id = agent.get("id") if isinstance(agent, dict) else None
        if not isinstance(agent_id, str):
            raise PaseoUnavailable("session creation returned no agent", code="outcome_unknown")
        if creation.get("agentId") not in (None, agent_id):
            raise PaseoUnavailable("session creation returned mismatched ids", code="protocol")
        _check_agent_id(agent_id)
        return {"session": agent_id, "created": True}

    def _apply_model(self, conn: _Connection, session: str, agent: dict, model: str | None,
                     reasoning: str | None) -> None:
        if model is not None and agent.get("model") != model:
            p = conn.request({"type": "set_agent_model_request", "agentId": session, "modelId": model},
                             "set_agent_model_response")
            if not p.get("accepted"):
                raise PaseoUnavailable("model change rejected", code="rejected")
        current = agent.get("effectiveThinkingOptionId") or agent.get("thinkingOptionId")
        if reasoning is not None and current != reasoning:
            p = conn.request({"type": "set_agent_thinking_request", "agentId": session, "thinkingOptionId": reasoning},
                             "set_agent_thinking_response")
            if not p.get("accepted"):
                raise PaseoUnavailable("reasoning change rejected", code="rejected")

    @staticmethod
    def _send_message(conn: _Connection, session: str, text: str, message_id: str,
                      images: list[dict] | None = None, *, strict: bool = False) -> None:
        # strict(묶음 개발실)는 받은 세션과 접수 여부가 분명한 응답만 믿는다. 그 밖은 결과 불명이다.
        # messageId는 데몬의 중복 방지 키다. 대기열 전달은 진행 중인 턴을 끊지 않는다.
        message = {"type": "send_agent_message_request", "agentId": session, "text": text,
                   "messageId": message_id, "activeTurnBehavior": "queue"}
        if images:
            message["images"] = images
        p = conn.request(message, "send_agent_message_response")
        if strict and (p.get("agentId") != session or type(p.get("accepted")) is not bool
                       or (p["accepted"] and p.get("error") is not None)):
            raise PaseoUnavailable("invalid message receipt", code="outcome_unknown")
        if not p.get("accepted"):
            text_err = str(p.get("error") or "")
            if "outcome_unknown" in text_err:
                raise PaseoUnavailable("message delivery outcome is unknown", code="outcome_unknown")
            if "key_conflict" in text_err:
                raise PaseoUnavailable("message id was used with different content", code="conflict")
            raise PaseoUnavailable("message rejected", code="rejected")

    def send(self, session: str, text: str, *, message_id: str,
             model: str | None = None, reasoning: str | None = None, images: list[dict] | None = None) -> None:
        _check_agent_id(session)
        _check_key("message_id", message_id)
        if not isinstance(text, str) or not text.strip():
            raise ValueError("text must be non-empty")
        shown = _paseo_images(images)

        def run(conn: _Connection) -> None:
            if model is not None or reasoning is not None:
                agent = self._fetch_agent(conn, session)
                if agent is None:
                    raise PaseoUnavailable("session not found", code="not_found")
                self._apply_model(conn, session, agent, model, reasoning)
            self._send_message(conn, session, text, message_id, shown)
        self._with(run)

    def interrupt(self, session: str) -> None:
        _check_agent_id(session)

        def run(conn: _Connection) -> None:
            agent = self._fetch_agent(conn, session)
            if agent is None:
                raise PaseoUnavailable("session not found", code="not_found")
            if agent.get("status") != "running":
                return
            p = conn.request({"type": "cancel_agent_request", "agentId": session}, "cancel_agent_response")
            if p.get("error"):
                raise PaseoUnavailable("interrupt rejected", code="rejected")
        self._with(run)

    def compact(self, session: str, *, message_id: str) -> None:
        _check_agent_id(session)
        _check_key("message_id", message_id)

        def run(conn: _Connection) -> None:
            agent = self._fetch_agent(conn, session)
            if agent is None:
                raise PaseoUnavailable("session not found", code="not_found")
            if agent.get("status") != "idle":
                raise PaseoUnavailable("session is not idle", code="busy")
            if _compacting(self._parent_entries(conn, session, 50)):
                raise PaseoUnavailable("compaction already running", code="busy")
            self._send_message(conn, session, "/compact", message_id)
        self._with(run)

    def branch_report(self, session: str, root: str) -> dict | None:
        """해당 작업 사본 담당의 마지막 답만 읽는다. 지시·도구·추론·하위 대화는 넘기지 않는다."""
        _check_agent_id(session)

        def run(conn: _Connection):
            agent = self._fetch_agent(conn, session)
            if not agent or agent.get("id") != session or agent.get("cwd") != root:
                return None
            entries = self._parent_entries(conn, session, 1000, strict=True)
            status = agent.get("status")
            report = None
            for entry in reversed(entries):
                item = entry.get("item")
                if isinstance(item, dict) and item.get("type") == "assistant_message":
                    report = item.get("text")
                    break
            return {"status": status if isinstance(status, str) else "unknown",
                    "report": report if isinstance(report, str) else None}

        return self._read(run)

    def usage_gauge(self, session: str, *, clock: Callable[[], float]) -> dict | None:
        from .usage import LOOKUP_BUDGET_SECONDS, read_gauge
        _check_agent_id(session)
        deadline = time.monotonic() + LOOKUP_BUDGET_SECONDS
        def lookup(conn):
            return read_gauge(conn, session, self._fetch_agent, clock, deadline=deadline)
        shared = getattr(self._local, "reads", None)
        return shared.optional(lookup) if shared is not None else self._read(lookup)

    def snapshot(self, session: str) -> dict:
        _check_agent_id(session)

        def run(conn: _Connection) -> dict:
            agent = self._fetch_agent(conn, session)
            if agent is None:
                return {"exists": False, "status": "missing", "model": None, "reasoning": None,
                        "usage": None, "compacting": False, "archived": None}
            reasoning = agent.get("effectiveThinkingOptionId") or agent.get("thinkingOptionId")
            return {
                "exists": True,
                "archived": bool(agent.get("archivedAt")),
                "status": str(agent.get("status") or "unknown"),
                "model": agent.get("model") if isinstance(agent.get("model"), str) else None,
                "reasoning": reasoning if isinstance(reasoning, str) else None,
                "usage": usage_of(agent.get("lastUsage")),
                "compacting": _compacting(self._parent_entries(conn, session, 50)),
            }
        return self._read(run)

    def timeline(self, session: str, limit: int = 200, *, full: bool = False) -> list[dict]:
        """세션 기록의 최근 limit개(1000까지). full이 참이면 항목의 글을 자르지 않는다(팀장의 전문 읽기만 쓴다)."""
        _check_agent_id(session)
        limit = max(1, min(int(limit), 1000))

        def run(conn: _Connection) -> list[dict]:
            rows: list[tuple[str, int, int, dict]] = []
            for e in self._parent_entries(conn, session, limit):
                item = e.get("item")
                if isinstance(item, dict):
                    seq = e.get("seqStart") if isinstance(e.get("seqStart"), int) else 0
                    actor = "user" if item.get("type") == "user_message" else "parent"
                    rows.append((str(e.get("timestamp") or ""), 0, seq,
                                 timeline_item(item, seq, actor, at=e.get("timestamp"), full=full)))
            for sub in self._subagents(conn, session):
                for r in self._sub_rows(conn, session, sub["id"], limit):
                    item = r.get("item")
                    if isinstance(item, dict):
                        seq = r.get("seq") if isinstance(r.get("seq"), int) else 0
                        rows.append((str(r.get("timestamp") or ""), 1, seq,
                                     timeline_item(item, seq, "child", at=r.get("timestamp"), full=full)))
            rows.sort(key=lambda t: (t[0], t[1], t[2]))
            return [t[3] for t in rows[-limit:]]
        return self._read(run)

    def image(self, session: str, image_id: str) -> dict | None:
        """세션 기록(상위 대화)의 user_message 사진 중 id가 image_id인 것 하나를 읽는다.
        반환 {"id", "name", "mime", "data"(바이트)} 또는 None(기록에 없음, 업로드 폴더 밖, 링크, 읽기 실패, 한도 초과,
        image/가 아닌 mime). 파일은 데몬 데이터 폴더(<home>/uploads) 안의 일반 파일만, 마지막 이름의 링크를 따라가지 않고 연다."""
        _check_agent_id(session)
        if not isinstance(image_id, str) or not _IMAGE_ID.match(image_id):
            return None
        home, _ = self._resolve()

        def run(conn: _Connection) -> dict | None:
            found = None
            for e in self._parent_entries(conn, session, 0):
                item = e.get("item")
                if isinstance(item, dict) and item.get("type") == "user_message" and isinstance(item.get("images"), list):
                    for raw in item["images"]:
                        if isinstance(raw, dict) and raw.get("id") == image_id:
                            found = raw
            return found
        raw = self._read(run)
        if raw is None:
            return None
        shown = _image_of(raw)
        path = raw.get("path")
        if shown is None or not shown["mime"].startswith("image/") or not isinstance(path, str) \
                or not os.path.isabs(path) or "\x00" in path:
            return None
        data = _read_upload(Path(home) / "uploads", path)
        if data is None:
            return None
        return {"id": shown["id"], "name": shown["name"], "mime": shown["mime"], "data": data}

    def caller_of(self, session: str, tool_use_id: str) -> dict | None:
        _check_agent_id(session)
        if not isinstance(tool_use_id, str) or not tool_use_id:
            return None

        def run(conn: _Connection) -> dict | None:
            if tool_use_id in _call_ids(self._parent_entries(conn, session, 0)):
                return {"actor": "parent", "subagent": None}
            for sub in self._subagents(conn, session):
                if tool_use_id in _call_ids(self._sub_rows(conn, session, sub["id"], 0)):
                    return {"actor": "child", "subagent": sub["id"]}
            return None
        return self._read(run)

    def scope_proposal(self, session: str) -> dict | None:
        """상위 세션(개발 담당 본인) 기록에서 마지막 guest 도구 호출 중 op == "propose_scope"인 것.
        반환: {"files": list | None, "reason": str | None, "tool_use_id": str, "seq": int}. 없으면 None.
        하위 에이전트(provider subagent) 기록의 호출은 무시한다. files가 문자열 목록이 아니면 None을 싣는다(판정은 서버가 한다)."""
        _check_agent_id(session)

        def run(conn: _Connection) -> dict | None:
            # 하위 에이전트 기록은 읽지 않는다. 읽기 전용이다.
            return _latest_scope_proposal(self._parent_entries(conn, session, 0))
        return self._read(run)

    def workflow(self, session: str) -> dict | None:
        _check_agent_id(session)

        def run(conn: _Connection) -> dict | None:
            if not self._flow_plugin_running(conn):
                return None
            try:
                out = conn.request({"type": "plugin.rpc.invoke.request", "pluginId": ROLE_WORKFLOW_PLUGIN_ID,
                                    "method": "workflow.status", "input": {}}, "plugin.rpc.invoke.response")
            except PaseoUnavailable as exc:
                if exc.code == "rejected":
                    return None
                raise
            return _workflow_entry(out.get("output"), session)
        return self._read(run)

    # ---- Paseo 개발 흐름(role-workflow) ----
    @staticmethod
    def _flow_plugin_running(conn: _Connection) -> bool:
        listed = conn.request({"type": "plugin.list.request"}, "plugin.list.response")
        plugins = listed.get("plugins")
        if not isinstance(plugins, list) or listed.get("error"):
            raise PaseoUnavailable("plugin list is malformed", code="protocol")
        for plugin in plugins:
            if not isinstance(plugin, dict) or not isinstance(plugin.get("id"), str) or not plugin["id"]:
                raise PaseoUnavailable("plugin entry is malformed", code="protocol")
            if plugin["id"] == ROLE_WORKFLOW_PLUGIN_ID:
                if not isinstance(plugin.get("enabled"), bool) or not isinstance(plugin.get("status"), str):
                    raise PaseoUnavailable("plugin state is malformed", code="protocol")
                return plugin["enabled"] and plugin["status"] == "running"
        return False

    def flow_state(self, session: str) -> dict:
        """{"plugin": "running"|"missing", "workflow": dict|None}. workflow는 workflow.status의 흐름 중
        planAgentId가 이 세션인 원본 보기(가공하지 않음, 경로 값 포함 — 바깥에 내보내기 전에 걸러야 한다)."""
        _check_agent_id(session)

        def run(conn: _Connection) -> dict:
            if not self._flow_plugin_running(conn):
                return {"plugin": "missing", "workflow": None}
            try:
                out = conn.request({"type": "plugin.rpc.invoke.request", "pluginId": ROLE_WORKFLOW_PLUGIN_ID,
                                    "method": "workflow.status", "input": {}}, "plugin.rpc.invoke.response")
            except PaseoUnavailable as exc:
                # 목록과 호출 사이에 플러그인이 내려간 경우("Plugin is not available: …")만 없음으로 본다.
                if exc.code == "rejected" and str(exc.detail or "").removeprefix("Request failed: ") == (
                        f"Plugin is not available: {ROLE_WORKFLOW_PLUGIN_ID}"):
                    return {"plugin": "missing", "workflow": None}
                if exc.code == "rejected":
                    raise PaseoUnavailable("workflow status failed", code="rejected") from None
                raise
            output = out.get("output")
            result = {"plugin": "running", "workflow": _plan_workflow(output, session)}
            fed = output.get("federation") if isinstance(output, dict) else None
            if isinstance(fed, dict) and isinstance(fed.get("available"), bool):
                reason = fed.get("reason")
                result["federation"] = {"available": fed["available"], "reason": reason if isinstance(reason, str) else None}
            return result
        return self._read(run)

    def flow_invoke(self, method: str, payload: dict) -> Any:
        """role-workflow 플러그인 호출 하나. 허용 목록(FLOW_METHODS) 밖의 이름은 연결 전에 ValueError.
        플러그인·데몬 거절은 PaseoUnavailable(code="rejected"), 메시지는 경로 없는 짧은 문장이다.
        반환은 호출의 output 그대로다(예: {"ok": bool, "detail": str})."""
        if method not in FLOW_METHODS:
            raise ValueError("flow method is not allowed")
        if not isinstance(payload, dict):
            raise ValueError("payload must be an object")

        def run(conn: _Connection) -> Any:
            try:
                out = conn.request({"type": "plugin.rpc.invoke.request", "pluginId": ROLE_WORKFLOW_PLUGIN_ID,
                                    "method": method, "input": payload}, "plugin.rpc.invoke.response",
                                   timeout=max(self._timeout, 60.0))
            except PaseoUnavailable as exc:
                if exc.code == "rejected":
                    raise PaseoUnavailable(safe_rpc_message(exc.detail), code="rejected") from None
                raise
            return out.get("output")
        return self._with(run)

    # ---- 사용자 응답 대기(권한·질문) ----
    def pending_questions(self, session: str) -> list[dict]:
        """세션이 사용자 응답을 기다리는 요청 목록(계약 모양). 세션이 없으면 빈 목록."""
        _check_agent_id(session)

        def run(conn: _Connection) -> list[dict]:
            agent = self._fetch_agent(conn, session)
            if agent is not None and not isinstance(agent.get("pendingPermissions"), list):
                raise PaseoUnavailable("pending permissions are malformed", code="protocol")
            return pending_of(agent) if agent is not None else []
        return self._read(run)

    @staticmethod
    def _respond(conn, session, question_id, response):
        try:
            conn.request({"type": "agent_permission_response", "agentId": session, "response": response},
                         "agent_permission_resolved", request_id=question_id,
                         match=lambda p: p.get("agentId") == session)
        except PaseoUnavailable as exc:
            if exc.code == "rejected" and "No pending permission" in str(exc.detail or ""):
                raise PaseoUnavailable("request is not pending", code="not_found") from None
            if exc.code == "rejected":
                raise PaseoUnavailable("answer rejected", code="rejected") from None
            raise

    def answer_question(self, session: str, question_id: str, *, answers: dict[str, str] | None = None,
                        action_id: str | None = None) -> None:
        """대기 중인 요청 하나에 답한다. answers(질문 문장 → 고른 label, kind question)와 action_id 중 정확히 하나.
        Paseo 앱과 같은 응답을 보낸다: 질문 답은 {"behavior":"allow","updatedInput":{…input, "answers":{…}}},
        단추는 {"behavior": allow|deny, "selectedActionId": id}. 대기 중이 아니면 PaseoUnavailable(not_found)."""
        _check_agent_id(session)
        if not isinstance(question_id, str) or not 1 <= len(question_id) <= 512:
            raise ValueError("question_id must be 1..512 characters")
        if (answers is None) == (action_id is None):
            raise ValueError("exactly one of answers or action_id is required")

        def run(conn: _Connection) -> None:
            agent = self._fetch_agent(conn, session)
            if agent is None:
                raise PaseoUnavailable("session not found", code="not_found")
            perm = next((p for p in agent.get("pendingPermissions") or []
                         if isinstance(p, dict) and p.get("id") == question_id), None)
            if perm is None:
                raise PaseoUnavailable("request is not pending", code="not_found")
            response = permission_response(perm, answers=answers, action_id=action_id)
            try:
                self._respond(conn, session, question_id, response)
            except PaseoUnavailable as exc:
                if exc.code != "timeout":
                    raise
                # 해결 알림을 못 받았으면 새 연결로 대기 목록을 다시 본다.
                if self._still_pending(session, question_id):
                    raise
        self._with(run)

    def _still_pending(self, session: str, question_id: str) -> bool:
        def run(conn: _Connection) -> bool:
            agent = self._fetch_agent(conn, session) or {}
            return any(isinstance(p, dict) and p.get("id") == question_id
                       for p in agent.get("pendingPermissions") or [])
        return self._with(run)


# ---- 순수 함수 ----
def _num(v: Any) -> bool:
    return isinstance(v, (int, float)) and not isinstance(v, bool) and v == v and v not in (float("inf"), float("-inf"))


def usage_of(last_usage: Any) -> dict | None:
    """lastUsage의 contextWindowUsedTokens/MaxTokens 쌍이 0 < max, 0 <= used <= max일 때만."""
    if not isinstance(last_usage, dict):
        return None
    used, mx = last_usage.get("contextWindowUsedTokens"), last_usage.get("contextWindowMaxTokens")
    if not (_num(used) and _num(mx)):
        return None
    if not (0 < mx and 0 <= used <= mx):
        return None
    return {"used": int(used), "max": int(mx)}


def _compacting(entries: list[dict]) -> bool:
    for e in reversed(entries):
        item = e.get("item") if isinstance(e, dict) else None
        if isinstance(item, dict) and item.get("type") == "compaction":
            return item.get("status") == "loading"
    return False


def _short(text: Any) -> str:
    s = " ".join(str(text or "").split())
    return s if len(s) <= SUMMARY_CHARS else s[: SUMMARY_CHARS - 1] + "…"


def display_item(item: dict, seq: int, actor: str) -> dict:
    kind = str(item.get("type") or "unknown")
    call_id = None
    status = None
    if kind in ("user_message", "assistant_message", "reasoning"):
        summary = _short(item.get("text"))
    elif kind == "tool_call":
        call_id = item.get("callId") if isinstance(item.get("callId"), str) else None
        status = item.get("status") if isinstance(item.get("status"), str) else None
        summary = _short(item.get("name"))
    elif kind == "compaction":
        status = item.get("status") if isinstance(item.get("status"), str) else None
        trigger = item.get("trigger")
        summary = _short(f"compaction {trigger}" if isinstance(trigger, str) else "compaction")
    elif kind in ("error", "notification"):
        summary = _short(item.get("message"))
    elif kind == "todo":
        items = item.get("items") if isinstance(item.get("items"), list) else []
        done = sum(1 for t in items if isinstance(t, dict) and t.get("completed"))
        summary = f"todo {done}/{len(items)}"
    else:
        summary = kind
    return {"seq": seq, "kind": kind, "actor": actor, "summary": summary, "call_id": call_id, "status": status}


def _image_of(raw: Any) -> dict | None:
    """Paseo 기록의 사진 항목 → 계약 모양 {id, name, mime, size}. 경로는 싣지 않는다. 모양이 틀리면 None."""
    if not isinstance(raw, dict):
        return None
    image_id, name, mime, size = raw.get("id"), raw.get("fileName"), raw.get("mimeType"), raw.get("size")
    if not (isinstance(image_id, str) and _IMAGE_ID.match(image_id) and isinstance(mime, str) and mime
            and type(size) is int and size >= 0):
        return None
    name = " ".join(name.split())[:IMAGE_NAME_CHARS] if isinstance(name, str) else ""
    return {"id": image_id, "name": name or "image", "mime": mime[:100], "size": size}


def _read_upload(root: Path, path: str) -> bytes | None:
    """root(데몬 업로드 폴더) 안의 일반 파일이면 IMAGE_READ_LIMIT까지 읽는다. 폴더 밖·링크·특수 파일·초과는 None."""
    try:
        base = os.path.realpath(root)
        folder = os.path.realpath(os.path.dirname(path))
        if os.path.commonpath([base, folder]) != base or folder == base:
            return None
        fd = os.open(os.path.join(folder, os.path.basename(path)),
                     os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_NONBLOCK", 0))
    except (OSError, ValueError):
        return None
    try:
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode) or not 0 < st.st_size <= IMAGE_READ_LIMIT:
            return None
        chunks, total = [], 0
        while total <= IMAGE_READ_LIMIT:
            chunk = os.read(fd, min(1 << 20, IMAGE_READ_LIMIT + 1 - total))
            if not chunk:
                break
            chunks.append(chunk)
            total += len(chunk)
        data = b"".join(chunks)
        return data if 0 < len(data) <= IMAGE_READ_LIMIT else None
    except OSError:
        return None
    finally:
        os.close(fd)


def message_origin(item: Any, actor: str = "user") -> str | None:
    """user_message 기록 항목을 보낸 곳: hejo | lead | workflow | paseo. 다른 항목은 None(사용자 지시 U13).

    Paseo 기록은 보낸 곳을 남기지 않는다(0.21.1 실측: type, text, clientMessageId, messageId뿐). 그래서
    (1) 메시지 id가 `hejo-lead-`로 시작하면 개발팀장이 hejo_devroom(order·tell)으로 보낸 것(lead), 그 밖의
        `hejo-`는 HEJO가 보낸 것이다(서버의 모든 전송이 이 접두를 쓴다).
    (2) 하위 에이전트 기록의 user_message는 상위 대화가 준 지시라 사람의 글이 아니므로 workflow로 둔다.
    (3) id가 `role-workflow-`로 시작하거나, 본문이 플러그인 지시의 정해진 머리말로 시작하거나, 본문에 플러그인 추적
        전달 표시("\n전달 ID: ")가 있으면 개발 흐름 플러그인의 자동 지시다(플러그인도 `작업 ID:` 머리말로 사람 글과 구분한다).
    (4) 그 밖은 paseo(대개 사용자가 Paseo 앱에서 같은 세션에 직접 보낸 글)다.
    """
    if not isinstance(item, dict) or item.get("type") != "user_message":
        return None
    ids = [v for v in (item.get("clientMessageId"), item.get("messageId")) if isinstance(v, str)]
    if any(v.startswith(LEAD_MESSAGE_PREFIX) for v in ids):
        return "lead"
    if any(v.startswith(HEJO_MESSAGE_PREFIX) for v in ids):
        return "hejo"
    if actor == "child":
        return "workflow"
    if any(v.startswith(WORKFLOW_MESSAGE_PREFIX) for v in ids):
        return "workflow"
    text = item.get("text") if isinstance(item.get("text"), str) else ""
    if text.startswith(WORKFLOW_HEADS) or WORKFLOW_DELIVERY_MARK in text:
        return "workflow"
    return "paseo"


def timeline_item(item: dict, seq: int, actor: str, at: Any = None, *, full: bool = False) -> dict:
    """display_item에 전문(text)과 플러그인 항목 필드, 기록 시각(at), 보낸 곳(origin)을 더한다.
    text: user_message·assistant_message·reasoning의 전문(TEXT_CHARS까지. full이면 자르지 않는다), 그 밖은 None.
    at: Paseo 기록 항목의 timestamp 문자열 그대로(없거나 문자열이 아니면 None). 개발팀장 작업 타임라인 합치기에 쓴다.
    origin: user_message면 message_origin(hejo, workflow, paseo), 그 밖은 None. 메시지 id 자체는 싣지 않는다.
    images: 사진이 있는 user_message에만 [{id, name, mime, size}](경로 없음). 다른 항목에는 키가 없다.
    플러그인 항목(type plugin): kind "plugin", plugin_id, plugin_kind, plugin_item_id, data(원본 객체).
    다른 항목의 플러그인 필드는 None이다. `<paseo-workflow>` 블록은 여기서 가공하지 않는다."""
    out = display_item(item, seq, actor)
    kind = out["kind"]
    text = item.get("text") if kind in ("user_message", "assistant_message", "reasoning") else None
    out["text"] = (text if full else text[:TEXT_CHARS]) if isinstance(text, str) else None
    out.update(plugin_id=None, plugin_kind=None, plugin_item_id=None, data=None,
               at=at if isinstance(at, str) and at else None, origin=message_origin(item, actor))
    if kind == "user_message" and isinstance(item.get("images"), list):
        shown = [i for i in (_image_of(raw) for raw in item["images"][:IMAGES_PER_MESSAGE]) if i is not None]
        if shown:
            out["images"] = shown                         # 사진이 있는 메시지만(계약 **개발실 사진**)
    if kind == "plugin":
        pkind = item.get("kind") if isinstance(item.get("kind"), str) else None
        out.update(
            summary=_short(pkind or "plugin"),
            plugin_id=item.get("pluginId") if isinstance(item.get("pluginId"), str) else None,
            plugin_kind=pkind,
            plugin_item_id=item.get("id") if isinstance(item.get("id"), str) else None,
            data=item.get("data") if isinstance(item.get("data"), dict) else {},
        )
    return out


def workspace_key(request_id: str) -> str:
    """주제마다 새로 만드는 작업 공간(+주 세션)의 생성 키. tab_key·격리 세션 키와 겹치지 않는다."""
    return _WORKSPACE_KEY_PREFIX + hashlib.sha256(request_id.encode("utf-8")).hexdigest()


def tab_key(request_id: str) -> str:
    """작업 공간에 새 탭(세션)을 만드는 생성 키. workspace_key·격리 세션 키와 겹치지 않는다."""
    return _TAB_KEY_PREFIX + hashlib.sha256(request_id.encode("utf-8")).hexdigest()


def _tab_of(agent: dict) -> dict:
    title = agent.get("title")
    created = agent.get("createdAt")
    return {
        "id": agent["id"],
        "title": " ".join(title.split())[:TAB_TITLE_CHARS] if isinstance(title, str) else "",
        "state": TAB_STATES.get(agent.get("status"), "unknown") if isinstance(agent.get("status"), str) else "unknown",
        "pending": len(pending_of(agent)),
        "created_at": created if isinstance(created, str) and created else None,
    }


def _plan_workflow(output: Any, session: str) -> dict | None:
    """workflow.status output의 workflows 중 planAgentId == session. 여럿이면 은퇴하지 않은 것, 그다음 최근 것."""
    flows = output.get("workflows") if isinstance(output, dict) else None
    if not isinstance(flows, list):
        raise PaseoUnavailable("workflow list is malformed", code="protocol")
    found = []
    for workflow in flows:
        if not isinstance(workflow, dict) or not isinstance(workflow.get("planAgentId"), str) or not workflow["planAgentId"]:
            raise PaseoUnavailable("workflow entry is malformed", code="protocol")
        if workflow["planAgentId"] == session:
            found.append(workflow)
    if not found:
        return None
    found.sort(key=lambda w: (not w.get("retired"), str(w.get("updatedAt") or "")))
    return found[-1]


_PATHISH = re.compile(r"[/\\~]|[A-Za-z]:\\")


def safe_rpc_message(detail: Any) -> str:
    """rpc_error 원문을 짧고 안전한 한 줄로. 입력 검증(zod 목록)이면 틀린 입력 위치만, 경로처럼 보이면 일반 문장."""
    generic = "개발 흐름 플러그인이 요청을 거절했어요."
    text = str(detail or "").strip()
    if text.startswith("Request failed:"):
        text = text[len("Request failed:"):].strip()
    if not text:
        return generic
    if text.startswith("["):
        try:
            issues = json.loads(text)
        except ValueError:
            issues = None
        if isinstance(issues, list):
            where = []
            for i in issues:
                path = i.get("path") if isinstance(i, dict) else None
                if isinstance(path, list):
                    dotted = ".".join(str(p) for p in path if isinstance(p, (str, int)) and not isinstance(p, bool))
                    if dotted and not _PATHISH.search(dotted) and dotted not in where:
                        where.append(dotted)
            msg = "입력이 올바르지 않아요" + (f": {', '.join(where)}" if where else ".")
            return msg if len(msg) <= 200 else msg[:199] + "…"
        return generic
    if "\n" in text or len(text) > 200 or _PATHISH.search(text):
        return generic
    return text


_DEFAULT_ACTIONS = {
    "reject": {"id": "reject", "label": "거절", "behavior": "deny"},
    "accept": {"id": "accept", "label": "허용", "behavior": "allow"},
}


def _actions_of(perm: dict) -> list[dict]:
    """Paseo 앱과 같은 단추: 질문은 닫기 하나, 요청이 단추를 주면 그것, 아니면 거절·허용(계획은 구현)."""
    if perm.get("kind") == "question":
        return [dict(DISMISS_ACTION)]
    raw = perm.get("actions")
    if isinstance(raw, list) and raw:
        out = [{"id": a["id"], "label": str(a.get("label") or a["id"])[:SUMMARY_CHARS], "behavior": a["behavior"]}
               for a in raw if isinstance(a, dict) and isinstance(a.get("id"), str) and a["id"]
               and a.get("behavior") in ("allow", "deny")]
        if out:
            return out
    accept = dict(_DEFAULT_ACTIONS["accept"])
    if perm.get("kind") == "plan":
        accept["label"] = "구현"
    return [dict(_DEFAULT_ACTIONS["reject"]), accept]


def _questions_of(perm: dict) -> list[dict]:
    """kind question의 input.questions(Paseo 앱 parseQuestionFormQuestions와 같은 조건). 모양이 틀리면 빈 목록."""
    if perm.get("kind") != "question":
        return []
    inp = perm.get("input")
    raw = inp.get("questions") if isinstance(inp, dict) else None
    if not isinstance(raw, list):
        return []
    out = []
    for q in raw:
        if not isinstance(q, dict) or not isinstance(q.get("question"), str) or not isinstance(q.get("header"), str):
            return []
        opts = q.get("options")
        if not isinstance(opts, list):
            return []
        options = []
        for o in opts:
            if not isinstance(o, dict) or not isinstance(o.get("label"), str):
                return []
            options.append({"label": o["label"],
                            "description": o.get("description") if isinstance(o.get("description"), str) else None})
        out.append({"question": q["question"], "header": q["header"], "multi_select": q.get("multiSelect") is True,
                    "options": options})
    return out


def pending_of(agent: dict) -> list[dict]:
    """에이전트 스냅숏의 pendingPermissions → 계약의 questions 항목.

    요청에 그 요청을 일으킨 도구 호출 id(metadata.toolUseId, Claude 제공자)가 있으면 내부용 tool_use_id를 더한다.
    기록(timeline)의 tool_call call_id와 같은 값이라 서버가 그 질문의 결과(답·닫기)를 기록에서 확인하는 데만 쓴다.
    계약 출력(질문 목록 응답)에는 싣지 않는다(개발 작업 서비스가 flow.questions로 걸러 낸다)."""
    out = []
    for perm in agent.get("pendingPermissions") or []:
        if not isinstance(perm, dict) or not isinstance(perm.get("id"), str) or not perm["id"]:
            continue
        kind = perm.get("kind") if perm.get("kind") in ("question", "tool", "plan", "mode", "other") else "other"
        perm = dict(perm, kind=kind)
        title = perm.get("title") if isinstance(perm.get("title"), str) and perm["title"].strip() else perm.get("name")
        item = {"id": perm["id"], "kind": kind, "title": _short(title or kind),
                "questions": _questions_of(perm), "actions": _actions_of(perm)}
        meta = perm.get("metadata")
        tool_use = meta.get("toolUseId") if isinstance(meta, dict) else None
        if isinstance(tool_use, str) and tool_use and len(tool_use) <= 512:
            item["tool_use_id"] = tool_use
        out.append(item)
    return out


def permission_response(perm: dict, *, answers: dict | None, action_id: str | None) -> dict:
    """agent_permission_response의 response. 입력 오류는 ValueError."""
    if answers is not None:
        if perm.get("kind") != "question":
            raise ValueError("answers apply only to question requests")
        questions = _questions_of(perm)
        if not questions or not isinstance(answers, dict):
            raise ValueError("request has no answerable questions")
        known = {q["question"] for q in questions}
        for k, v in answers.items():
            if not isinstance(k, str) or k not in known:
                raise ValueError("answers must be keyed by question text")
            if not isinstance(v, str) or not v.strip() or len(v) > _QUESTION_ANSWER_CHARS:
                raise ValueError("answers must be non-empty strings")
        if set(answers) != known:
            raise ValueError("every question needs an answer")
        # Paseo 앱 buildQuestionFormAnswers와 같이 header와 질문 문장 둘 다를 키로 싣는다.
        out: dict[str, str] = {}
        for q in questions:
            out[q["header"]] = answers[q["question"]]
            out[q["question"]] = answers[q["question"]]
        base = perm.get("input") if isinstance(perm.get("input"), dict) else {}
        return {"behavior": "allow", "updatedInput": dict(base, answers=out)}
    action = next((a for a in _actions_of(perm) if a["id"] == action_id), None)
    if action is None:
        raise ValueError("action_id is not one of the request's actions")
    if perm.get("kind") == "question":
        # Paseo 앱의 질문 양식 닫기와 같다.
        return {"behavior": "deny", "message": "Dismissed by user"}
    if action["behavior"] == "allow":
        return {"behavior": "allow", "selectedActionId": action["id"]}
    return {"behavior": "deny", "selectedActionId": action["id"], "message": "Denied by user"}


def _call_ids(rows: list[dict]) -> set[str]:
    found: set[str] = set()

    def walk(o: Any) -> None:
        if isinstance(o, list):
            for x in o:
                walk(x)
        elif isinstance(o, dict):
            if o.get("type") == "tool_call" and isinstance(o.get("callId"), str):
                found.add(o["callId"])
            for v in o.values():
                walk(v)
    walk(rows)
    return found


def _is_guest_tool(item: dict) -> bool:
    """tool_call 항목이 MCP 서버 guest의 도구 guest인지. 이름이 합쳐진 꼴(mcp__guest__guest)과
    서버·도구가 나뉜 꼴(name == "guest" + server/serverName == "guest", 항목 또는 metadata) 둘 다 받는다."""
    name = item.get("name")
    if name == _GUEST_TOOL_ID:
        return True
    if name != _policy.GUEST_TOOL:
        return False
    meta = item.get("metadata") if isinstance(item.get("metadata"), dict) else {}
    for src in (item, meta):
        for key in ("server", "serverName", "mcpServer"):
            if src.get(key) == _policy.GUEST_SERVER:
                return True
    return False


def _tool_input(item: dict) -> dict | None:
    """도구 입력. 원본 위치는 detail.input(detail.type == "unknown")이고, 없으면 item.input·item.arguments를 본다.
    문자열이면 JSON으로 푼다. 객체가 아니거나 깨졌으면 None."""
    raw: Any = None
    detail = item.get("detail")
    if isinstance(detail, dict) and "input" in detail:
        raw = detail.get("input")
    if raw is None:
        raw = item.get("input") if item.get("input") is not None else item.get("arguments")
    if isinstance(raw, str):
        try:
            raw = json.loads(raw)
        except ValueError:
            return None
    return raw if isinstance(raw, dict) else None


def _latest_scope_proposal(entries: list[dict]) -> dict | None:
    best: tuple[int, int] | None = None
    found: dict | None = None
    for idx, e in enumerate(entries):
        item = e.get("item") if isinstance(e, dict) else None
        if not isinstance(item, dict) or item.get("type") != "tool_call" or not _is_guest_tool(item):
            continue
        call_id = item.get("callId")
        if not isinstance(call_id, str) or not call_id:
            continue
        args = _tool_input(item)
        if args is None or args.get("op") != "propose_scope":
            continue
        seq = e.get("seqStart") if isinstance(e.get("seqStart"), int) and not isinstance(e.get("seqStart"), bool) else 0
        key = (seq, idx)
        if best is not None and key < best:
            continue
        files = args.get("files")
        reason = args.get("reason")
        best = key
        found = {
            "files": list(files) if isinstance(files, list) and all(isinstance(f, str) for f in files) else None,
            "reason": reason if isinstance(reason, str) else None,
            "tool_use_id": call_id,
            "seq": seq,
        }
    return found


def _workflow_entry(output: Any, session: str) -> dict | None:
    if isinstance(output, dict):
        for key in ("workflows", "entries", "items"):
            if isinstance(output.get(key), list):
                output = output[key]
                break
        else:
            output = [output]
    if not isinstance(output, list):
        return None
    for entry in output:
        if isinstance(entry, dict) and session in _planner_ids(entry):
            return entry
    return None


def _planner_ids(entry: dict) -> set[str]:
    ids: set[str] = set()
    # role-workflow 0.21.1 보기의 계획 대화 ID는 planAgentId다(실측). 나머지는 이전 모양.
    for key in ("planAgentId", "plannerAgentId", "plannerId", "planner"):
        v = entry.get(key)
        if isinstance(v, str):
            ids.add(v)
        elif isinstance(v, dict) and isinstance(v.get("agentId"), str):
            ids.add(v["agentId"])
    for key in ("agents", "roles"):
        v = entry.get(key)
        if isinstance(v, dict):
            p = v.get("planner")
            if isinstance(p, str):
                ids.add(p)
            elif isinstance(p, dict) and isinstance(p.get("agentId"), str):
                ids.add(p["agentId"])
    return ids
