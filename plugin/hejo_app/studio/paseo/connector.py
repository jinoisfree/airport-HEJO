"""Paseo 데몬 연결부 D. 데몬 WebSocket(JSON 텍스트 프레임)만 쓴다.

로컬 자격은 연결할 때 `<home>/local-credential`에서 읽어 hello에만 싣고 보관하지 않는다.
압축 프레임 코덱·바이너리 청크는 광고하지 않는다(루프백 연결은 공식 클라이언트도 광고하지 않는다).
"""

from __future__ import annotations

import json
import os
import re
import stat
import time
import uuid
from pathlib import Path
from typing import Any, Callable

from . import policy as _policy
from .ws import Endpoint, WebSocket, WebSocketClosed, WebSocketError, parse_endpoint

PROTOCOL_VERSION = 1
ROLE_WORKFLOW_PLUGIN_ID = "role-workflow"
SUMMARY_CHARS = 200
MAX_CREDENTIAL_BYTES = 4096
_GUEST_TOOL_ID = f"mcp__{_policy.GUEST_SERVER}__{_policy.GUEST_TOOL}"
_AGENT_ID = re.compile(r"^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$", re.IGNORECASE)

# 이 연결부가 이해하는 것만 광고한다. frame_codecs·binary_chunking_v1·plugin_binary_payloads는 넣지 않는다.
HELLO_CAPABILITIES = {
    "hello_rejection": True,
    "evolvable_hello_rejection": True,
    "owned_subscriptions": True,
    "explicit_event_subscriptions": True,
    "selective_agent_timeline": True,
    "provider_subagents": True,
    "projected_subagent_timeline": True,
}
# 정책이 실제로 강제되려면 데몬이 이 기능을 알려야 한다.
REQUIRED_FEATURES = ("creationLifecycle", "toolPolicyEvaluation", "providerOptionControls", "nonAgentMessageQueue")


class PaseoUnavailable(Exception):
    """데몬에 닿지 못했거나 결과를 확인하지 못했다. 메시지에 자격·본문을 넣지 않는다.

    code: unavailable | not_configured | endpoint | auth | unsupported | protocol | timeout |
          not_found | busy | pending | outcome_unknown | conflict | rejected
    """

    def __init__(self, message: str, *, code: str = "unavailable"):
        super().__init__(message)
        self.code = code


def _check_agent_id(session: str) -> str:
    # 데몬은 접두어·제목으로도 찾으므로 완전한 ID만 보낸다.
    if not isinstance(session, str) or not _AGENT_ID.match(session):
        raise ValueError("session must be a full agent id")
    return session


def _check_key(name: str, value: str) -> str:
    if not isinstance(value, str) or not 1 <= len(value) <= 512:
        raise ValueError(f"{name} must be 1..512 characters")
    return value


class _Connection:
    def __init__(self, ws: WebSocket, server_info: dict, timeout: float):
        self.ws = ws
        self.server_info = server_info
        self.timeout = timeout

    @property
    def features(self) -> dict:
        f = self.server_info.get("features")
        return f if isinstance(f, dict) else {}

    def request(self, message: dict, response_type: str, *, timeout: float | None = None) -> dict:
        rid = str(uuid.uuid4())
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
                                       code="rejected")
            if inner.get("type") == response_type:
                return payload

    def close(self) -> None:
        self.ws.close(1000)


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

    def _connect(self) -> _Connection:
        home, endpoint = self._resolve()
        try:
            ws = WebSocket.connect(endpoint, timeout=self._timeout)
        except WebSocketError:
            raise PaseoUnavailable("daemon is unreachable") from None
        try:
            hello = {
                "type": "hello",
                "clientId": self._client_id,
                "clientType": "cli",
                "protocolVersion": PROTOCOL_VERSION,
                "auth": {"kind": "localCredential", "token": self._read_credential(home)},
                "capabilities": dict(HELLO_CAPABILITIES),
                "clientInfo": {"name": "hejo-studio", "appKind": "cli"},
            }
            try:
                ws.send_text(json.dumps(hello))
            finally:
                hello["auth"] = None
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

    def _with(self, fn: Callable[[_Connection], Any]) -> Any:
        conn = self._connect()
        try:
            return fn(conn)
        finally:
            conn.close()

    # ---- 공통 조회 ----
    @staticmethod
    def _fetch_agent(conn: _Connection, session: str) -> dict | None:
        p = conn.request({"type": "fetch_agent_request", "agentId": session}, "fetch_agent_response")
        if p.get("error"):
            raise PaseoUnavailable("agent lookup failed", code="rejected")
        agent = p.get("agent")
        return agent if isinstance(agent, dict) else None

    @staticmethod
    def _parent_entries(conn: _Connection, session: str, limit: int) -> list[dict]:
        p = conn.request({"type": "fetch_agent_timeline_request", "agentId": session, "direction": "tail",
                          "limit": limit}, "fetch_agent_timeline_response")
        if p.get("error"):
            raise PaseoUnavailable("timeline lookup failed", code="not_found")
        entries = p.get("entries")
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
            for m in p.get("models") or []:
                if not isinstance(m, dict) or not isinstance(m.get("id"), str):
                    continue
                reasoning = [{"id": t["id"], "label": str(t.get("label", t["id"]))}
                             for t in (m.get("thinkingOptions") or [])
                             if isinstance(t, dict) and isinstance(t.get("id"), str)]
                ctx = m.get("contextWindowMaxTokens")
                out.append({
                    "id": m["id"],
                    "label": str(m.get("label", m["id"])),
                    "reasoning": reasoning,
                    "default_reasoning": m.get("defaultThinkingOptionId") if isinstance(m.get("defaultThinkingOptionId"), str) else None,
                    "context_max": int(ctx) if isinstance(ctx, (int, float)) and not isinstance(ctx, bool) and ctx > 0 else None,
                })
            return out
        return self._with(run)

    def ensure_session(self, request_id: str, *, cwd: str, title: str, model: str | None,
                       reasoning: str | None, guest_tool: dict) -> dict:
        key = _check_key("request_id", request_id)
        config = _policy.session_config(cwd=cwd, title=title, model=model, reasoning=reasoning, guest_tool=guest_tool)

        def run(conn: _Connection) -> dict:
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
            # 2) 생성. 첫 요청(initialPrompt)은 넣지 않는다.
            p = conn.request({"type": "agent.create.request", "idempotencyKey": key, "config": config},
                             "agent.create.response")
            error = p.get("error")
            creation = p.get("creation") if isinstance(p.get("creation"), dict) else {}
            if error or creation.get("outcomeUnknown"):
                text = str(error or "")
                if "outcome_unknown" in text or creation.get("outcomeUnknown"):
                    raise PaseoUnavailable("session creation outcome is unknown", code="outcome_unknown")
                if "key_conflict" in text:
                    raise PaseoUnavailable("request id was used with a different session config", code="conflict")
                raise PaseoUnavailable("session creation failed", code="rejected")
            agent = p.get("agent")
            agent_id = agent.get("id") if isinstance(agent, dict) else None
            if not isinstance(agent_id, str):
                raise PaseoUnavailable("session creation returned no agent", code="outcome_unknown")
            if creation.get("agentId") not in (None, agent_id):
                raise PaseoUnavailable("session creation returned mismatched ids", code="protocol")
            _check_agent_id(agent_id)
            return {"session": agent_id, "created": True}
        return self._with(run)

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
    def _send_message(conn: _Connection, session: str, text: str, message_id: str) -> None:
        # messageId는 데몬의 중복 방지 키다. 대기열 전달은 진행 중인 턴을 끊지 않는다.
        p = conn.request({"type": "send_agent_message_request", "agentId": session, "text": text,
                          "messageId": message_id, "activeTurnBehavior": "queue"}, "send_agent_message_response")
        if not p.get("accepted"):
            text_err = str(p.get("error") or "")
            if "outcome_unknown" in text_err:
                raise PaseoUnavailable("message delivery outcome is unknown", code="outcome_unknown")
            if "key_conflict" in text_err:
                raise PaseoUnavailable("message id was used with different content", code="conflict")
            raise PaseoUnavailable("message rejected", code="rejected")

    def send(self, session: str, text: str, *, message_id: str,
             model: str | None = None, reasoning: str | None = None) -> None:
        _check_agent_id(session)
        _check_key("message_id", message_id)
        if not isinstance(text, str) or not text.strip():
            raise ValueError("text must be non-empty")

        def run(conn: _Connection) -> None:
            if model is not None or reasoning is not None:
                agent = self._fetch_agent(conn, session)
                if agent is None:
                    raise PaseoUnavailable("session not found", code="not_found")
                self._apply_model(conn, session, agent, model, reasoning)
            self._send_message(conn, session, text, message_id)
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

    def snapshot(self, session: str) -> dict:
        _check_agent_id(session)

        def run(conn: _Connection) -> dict:
            agent = self._fetch_agent(conn, session)
            if agent is None:
                return {"exists": False, "status": "missing", "model": None, "reasoning": None,
                        "usage": None, "compacting": False}
            reasoning = agent.get("effectiveThinkingOptionId") or agent.get("thinkingOptionId")
            return {
                "exists": True,
                "status": str(agent.get("status") or "unknown"),
                "model": agent.get("model") if isinstance(agent.get("model"), str) else None,
                "reasoning": reasoning if isinstance(reasoning, str) else None,
                "usage": usage_of(agent.get("lastUsage")),
                "compacting": _compacting(self._parent_entries(conn, session, 50)),
            }
        return self._with(run)

    def timeline(self, session: str, limit: int = 200) -> list[dict]:
        _check_agent_id(session)
        limit = max(1, min(int(limit), 1000))

        def run(conn: _Connection) -> list[dict]:
            rows: list[tuple[str, int, int, dict]] = []
            for e in self._parent_entries(conn, session, limit):
                item = e.get("item")
                if isinstance(item, dict):
                    seq = e.get("seqStart") if isinstance(e.get("seqStart"), int) else 0
                    actor = "user" if item.get("type") == "user_message" else "parent"
                    rows.append((str(e.get("timestamp") or ""), 0, seq, display_item(item, seq, actor)))
            for sub in self._subagents(conn, session):
                for r in self._sub_rows(conn, session, sub["id"], limit):
                    item = r.get("item")
                    if isinstance(item, dict):
                        seq = r.get("seq") if isinstance(r.get("seq"), int) else 0
                        rows.append((str(r.get("timestamp") or ""), 1, seq, display_item(item, seq, "child")))
            rows.sort(key=lambda t: (t[0], t[1], t[2]))
            return [t[3] for t in rows[-limit:]]
        return self._with(run)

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
        return self._with(run)

    def scope_proposal(self, session: str) -> dict | None:
        """상위 세션(개발 담당 본인) 기록에서 마지막 guest 도구 호출 중 op == "propose_scope"인 것.
        반환: {"files": list | None, "reason": str | None, "tool_use_id": str, "seq": int}. 없으면 None.
        하위 에이전트(provider subagent) 기록의 호출은 무시한다. files가 문자열 목록이 아니면 None을 싣는다(판정은 서버가 한다)."""
        _check_agent_id(session)

        def run(conn: _Connection) -> dict | None:
            # 하위 에이전트 기록은 읽지 않는다. 읽기 전용이다.
            return _latest_scope_proposal(self._parent_entries(conn, session, 0))
        return self._with(run)

    def workflow(self, session: str) -> dict | None:
        _check_agent_id(session)

        def run(conn: _Connection) -> dict | None:
            try:
                listed = conn.request({"type": "plugin.list.request"}, "plugin.list.response")
            except PaseoUnavailable as exc:
                if exc.code == "rejected":
                    return None
                raise
            plugins = listed.get("plugins") if isinstance(listed.get("plugins"), list) else []
            present = any(isinstance(p, dict) and p.get("id") == ROLE_WORKFLOW_PLUGIN_ID and p.get("enabled") is True
                          and p.get("status") == "running" for p in plugins)
            if not present:
                return None
            try:
                out = conn.request({"type": "plugin.rpc.invoke.request", "pluginId": ROLE_WORKFLOW_PLUGIN_ID,
                                    "method": "workflow.status", "input": {}}, "plugin.rpc.invoke.response")
            except PaseoUnavailable as exc:
                if exc.code == "rejected":
                    return None
                raise
            return _workflow_entry(out.get("output"), session)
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
    for key in ("plannerAgentId", "plannerId", "planner"):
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
