"""시험용 가짜 Paseo 데몬(표준 라이브러리, 스레드). 임의 루프백 포트에서만 연다.

@getpaseo/server 0.21.1의 봉투를 흉내 낸다: 클라이언트 → {"type":"hello",…} / {"type":"session","message":{…,"requestId"}},
데몬 → {"type":"session","message":{"type":"status","payload":{"status":"server_info",…}}} 와
{"type":"session","message":{"type":"<응답>","payload":{"requestId",…}}}, 거절은 {"type":"hello.rejected"} 뒤 4401로 닫는다.
생성(idempotencyKey)과 메시지(agentId+messageId)는 실제 데몬처럼 지문을 비교해 중복을 막는다.
"""

from __future__ import annotations

import base64
import hashlib
import json
import socket
import struct
import threading
import time
import uuid

GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"


def digest(value) -> str:
    return hashlib.sha256(json.dumps(value, sort_keys=True, separators=(",", ":")).encode()).hexdigest()


def server_frame(opcode: int, payload: bytes, fin: bool = True) -> bytes:
    head = bytearray([(0x80 if fin else 0) | opcode])
    n = len(payload)
    if n < 126:
        head.append(n)
    elif n < 1 << 16:
        head.append(126)
        head += struct.pack("!H", n)
    else:
        head.append(127)
        head += struct.pack("!Q", n)
    return bytes(head) + payload


class _Peer:
    def __init__(self, sock: socket.socket):
        self.sock = sock
        self.buf = bytearray()
        self.lock = threading.Lock()

    def read_exact(self, n: int) -> bytes:
        while len(self.buf) < n:
            chunk = self.sock.recv(65536)
            if not chunk:
                raise ConnectionError
            self.buf += chunk
        out = bytes(self.buf[:n])
        del self.buf[:n]
        return out

    def read_frame(self):
        b0, b1 = self.read_exact(2)
        masked = bool(b1 & 0x80)
        n = b1 & 0x7F
        if n == 126:
            (n,) = struct.unpack("!H", self.read_exact(2))
        elif n == 127:
            (n,) = struct.unpack("!Q", self.read_exact(8))
        key = self.read_exact(4) if masked else b""
        data = self.read_exact(n)
        if masked:
            data = bytes(c ^ key[i % 4] for i, c in enumerate(data))
        return bool(b0 & 0x80), b0 & 0x0F, data, masked

    def send(self, raw: bytes) -> None:
        with self.lock:
            self.sock.sendall(raw)

    def send_json(self, obj, *, fragment: bool = False) -> None:
        data = json.dumps(obj).encode()
        if fragment and len(data) > 4:
            mid = len(data) // 2
            self.send(server_frame(0x1, data[:mid], fin=False) + server_frame(0x9, b"hb")
                      + server_frame(0x0, data[mid:], fin=True))
        else:
            self.send(server_frame(0x1, data))

    def close(self, code: int, reason: str = "") -> None:
        try:
            self.send(server_frame(0x8, struct.pack("!H", code) + reason.encode()))
        except OSError:
            pass
        try:
            self.sock.close()
        except OSError:
            pass


class FakeDaemon:
    def __init__(self, token: str, *, local_credential_auth: bool = True, features: dict | None = None):
        self.token = token
        self.local_credential_auth = local_credential_auth
        self.features = {
            "creationLifecycle": True, "toolPolicyEvaluation": True, "providerOptionControls": True,
            "nonAgentMessageQueue": True, "providerSubagents": True, "projectedSubagentTimeline": True,
            "binaryChunkingV1": True, "frameCodecs": ["deflate-raw"],
        }
        if features:
            self.features.update(features)
        self.lock = threading.Lock()
        self.requests: list[dict] = []
        self.hellos: list[dict] = []
        self.unmasked_frames = 0
        self.pongs = 0
        self.agents: dict[str, dict] = {}
        self.creations: dict[str, dict] = {}
        self.receipts: dict[tuple[str, str], str] = {}
        self.delivered: list[dict] = []
        self.timelines: dict[str, list[dict]] = {}
        self.subagents: dict[str, list[dict]] = {}
        self.sub_rows: dict[tuple[str, str], list[dict]] = {}
        self.plugins: list[dict] = []
        self.plugin_output = None
        self.plugin_outputs: dict = {}            # 호출 이름 → output(또는 input을 받는 함수)
        self.plugin_errors: dict[str, str] = {}   # 호출 이름 → rpc_error 원문
        self.workspaces: dict[str, str] = {}
        self.permission_responses: list[dict] = []
        self.silent_permission_resolved = False   # 권한 해결 알림을 보내지 않는다
        self.models = [
            {"provider": "claude", "id": "opus", "label": "Opus", "contextWindowMaxTokens": 200000,
             "thinkingOptions": [{"id": "low", "label": "Low"}, {"id": "high", "label": "High"}],
             "defaultThinkingOptionId": "low"},
            {"provider": "claude", "id": "sonnet", "label": "Sonnet"},
        ]
        # 시나리오 조작
        self.drop_response: dict[str, int] = {}   # 이 종류를 처리한 뒤 응답 없이 끊는다(n회)
        self.delay: dict[str, float] = {}          # 응답 전 지연
        self.ping_first = False                    # 응답 전에 ping 프레임을 보낸다
        self.fragment = False                      # 응답을 조각 프레임으로 보낸다
        self.oversize_next = 0                     # 다음 응답 앞에 이 크기의 텍스트 프레임을 보낸다
        self._srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        self._srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        self._srv.bind(("127.0.0.1", 0))
        self._srv.listen(16)
        self.port = self._srv.getsockname()[1]
        self._stop = False
        self._thread = threading.Thread(target=self._accept, daemon=True)
        self._thread.start()

    @property
    def endpoint(self) -> str:
        return f"127.0.0.1:{self.port}"

    def stop(self) -> None:
        self._stop = True
        try:
            self._srv.close()
        except OSError:
            pass

    # ---- 시나리오 도우미 ----
    def add_agent(self, *, status: str = "idle", last_usage: dict | None = None, model: str = "opus") -> str:
        aid = str(uuid.uuid4())
        with self.lock:
            self.agents[aid] = self._agent(aid, {"provider": "claude", "cwd": "/w", "model": model}, status)
            if last_usage is not None:
                self.agents[aid]["lastUsage"] = last_usage
            self.timelines[aid] = []
        return aid

    def types(self) -> list[str]:
        return [r["type"] for r in self.requests]

    def _agent(self, aid: str, config: dict, status: str = "idle") -> dict:
        now = "2026-12-15T00:00:00.000Z"
        return {"id": aid, "provider": config.get("provider", "claude"), "cwd": config.get("cwd", "/"),
                "model": config.get("model"), "thinkingOptionId": config.get("thinkingOptionId"),
                "createdAt": now, "updatedAt": now, "lastUserMessageAt": None, "status": status,
                "capabilities": {}, "currentModeId": config.get("modeId"), "availableModes": [],
                "pendingPermissions": [], "persistence": None, "title": config.get("title"), "labels": {},
                "_config": config}

    # ---- 연결 ----
    def _accept(self) -> None:
        while not self._stop:
            try:
                sock, _ = self._srv.accept()
            except OSError:
                return
            threading.Thread(target=self._serve, args=(sock,), daemon=True).start()

    def _handshake(self, peer: _Peer) -> bool:
        raw = bytearray()
        while b"\r\n\r\n" not in raw:
            chunk = peer.sock.recv(4096)
            if not chunk:
                return False
            raw += chunk
        head, _, rest = bytes(raw).partition(b"\r\n\r\n")
        peer.buf += rest
        headers = {}
        for line in head.decode("latin-1").split("\r\n")[1:]:
            k, _, v = line.partition(":")
            headers[k.strip().lower()] = v.strip()
        key = headers.get("sec-websocket-key", "")
        accept = base64.b64encode(hashlib.sha1((key + GUID).encode()).digest()).decode()
        peer.send((
            "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
            f"Sec-WebSocket-Accept: {accept}\r\n\r\n").encode())
        return True

    def _serve(self, sock: socket.socket) -> None:
        peer = _Peer(sock)
        try:
            if not self._handshake(peer):
                return
            hello_done = False
            while True:
                fin, op, data, masked = peer.read_frame()
                if not masked:
                    self.unmasked_frames += 1
                if op == 0x8:
                    peer.close(1000)
                    return
                if op == 0x9:
                    peer.send(server_frame(0xA, data))
                    continue
                if op == 0xA:
                    self.pongs += 1
                    continue
                msg = json.loads(data.decode())
                if not hello_done:
                    if msg.get("type") != "hello":
                        peer.close(4002, "Session message before hello")
                        return
                    if not self._hello(peer, msg):
                        return
                    hello_done = True
                    continue
                if msg.get("type") == "ping":
                    peer.send_json({"type": "pong"})
                    continue
                inner = msg.get("message") or {}
                with self.lock:
                    self.requests.append(inner)
                if not self._handle(peer, inner):
                    return
        except (ConnectionError, OSError, ValueError):
            pass
        finally:
            try:
                sock.close()
            except OSError:
                pass

    def _hello(self, peer: _Peer, msg: dict) -> bool:
        auth = msg.get("auth") or {}
        ok = auth.get("kind") == "localCredential" and auth.get("token") == self.token
        record = dict(msg, auth={"kind": auth.get("kind"), "matched": ok})
        with self.lock:
            self.hellos.append(record)
        if not ok:
            peer.send_json({"type": "hello.rejected", "reason": "incorrect_password", "accepts": ["password"]})
            peer.close(4401, "Incorrect password")
            return False
        info = {"status": "server_info", "protocolVersion": 1, "serverId": "srv-fake", "hostname": "fake",
                "version": "0.21.1", "localCredentialAuth": self.local_credential_auth, "features": self.features}
        peer.send_json({"type": "session", "message": {"type": "status", "payload": info}})
        # 요청하지 않은 방송도 섞어 보낸다(연결부는 무시해야 한다).
        peer.send_json({"type": "session", "message": {"type": "status", "payload": {"status": "noise"}}})
        return True

    def _reply(self, peer: _Peer, typ: str, payload: dict, req_type: str) -> bool:
        if self.delay.get(req_type):
            time.sleep(self.delay[req_type])
        if self.drop_response.get(req_type):
            self.drop_response[req_type] -= 1
            peer.sock.shutdown(socket.SHUT_RDWR)
            peer.sock.close()
            return False
        if self.ping_first:
            peer.send(server_frame(0x9, b"are-you-there"))
        if self.oversize_next:
            peer.send(server_frame(0x1, b"x" * self.oversize_next))
            self.oversize_next = 0
        # 다른 요청 ID의 응답을 먼저 섞는다.
        peer.send_json({"type": "session", "message": {"type": typ, "payload": dict(payload, requestId="other")}})
        peer.send_json({"type": "session", "message": {"type": typ, "payload": payload}}, fragment=self.fragment)
        return True

    # ---- 요청 처리 ----
    def _handle(self, peer: _Peer, m: dict) -> bool:
        t = m.get("type")
        rid = m.get("requestId")
        h = getattr(self, "_h_" + str(t).replace(".", "_"), None)
        if h is None:
            return self._reply(peer, "rpc_error", {"requestId": rid, "requestType": t, "error": "unknown"}, t)
        typ, payload = h(m)
        if typ is None:
            return True
        payload["requestId"] = rid
        return self._reply(peer, typ, payload, t)

    def _h_list_provider_models_request(self, m):
        return "list_provider_models_response", {"provider": m["provider"], "models": self.models,
                                                 "fetchedAt": "2026-12-15T00:00:00Z", "error": None}

    def _h_creation_subscribe_request(self, m):
        with self.lock:
            rec = self.creations.get(m["idempotencyKey"])
            snap = dict(rec["snapshot"]) if rec else None
        return "creation.subscribe.response", {"snapshot": snap, "error": None}

    def _h_agent_create_request(self, m):
        key = m.get("idempotencyKey") or m["requestId"]
        intent = {k: v for k, v in m.items() if k not in ("requestId", "type", "subscribe", "idempotencyKey")}
        fp = digest(intent)
        with self.lock:
            rec = self.creations.get(key)
            if rec and rec["fingerprint"] != fp:
                return "agent.create.response", {"agent": None, "error": "agent_request_key_conflict"}
            if not rec:
                aid = str(uuid.uuid4())
                self.agents[aid] = self._agent(aid, m["config"])
                self.agents[aid]["workspaceId"] = m.get("workspaceId")
                self.timelines[aid] = []
                if m.get("initialPrompt"):
                    # 실제 데몬처럼 생성과 함께 첫 요청을 한 번만 보낸다.
                    self.delivered.append({"agentId": aid, "text": m["initialPrompt"],
                                           "messageId": m.get("clientMessageId")})
                rec = {"fingerprint": fp, "snapshot": {"kind": "agent", "idempotencyKey": key, "revision": 3,
                                                       "phase": "completed", "workspaceId": m.get("workspaceId"),
                                                       "agentId": aid, "error": None}}
                self.creations[key] = rec
            agent = self.public(self.agents[rec["snapshot"]["agentId"]])
            snap = dict(rec["snapshot"], agent=agent)
        return "agent.create.response", {"agent": agent, "error": None, "creation": snap}

    @staticmethod
    def public(agent: dict) -> dict:
        return {k: v for k, v in agent.items() if not k.startswith("_")}

    def _h_fetch_agent_request(self, m):
        a = self.agents.get(m["agentId"])
        return "fetch_agent_response", {"agent": self.public(a) if a else None, "project": None, "error": None}

    def _h_fetch_agent_timeline_request(self, m):
        aid = m["agentId"]
        if aid not in self.agents:
            return "fetch_agent_timeline_response", {"agentId": aid, "agent": None, "entries": [],
                                                     "error": f"Agent not found: {aid}"}
        entries = self.timelines.get(aid, [])
        limit = m.get("limit") or 0
        if limit:
            entries = entries[-limit:]
        return "fetch_agent_timeline_response", {"agentId": aid, "agent": self.public(self.agents[aid]),
                                                 "direction": m.get("direction", "tail"), "projection": "projected",
                                                 "epoch": "e1", "reset": False, "staleCursor": False, "gap": False,
                                                 "entries": entries, "error": None}

    def _h_agent_provider_subagents_list_request(self, m):
        pid = m["parentAgentId"]
        return "agent.provider_subagents.list.response", {"parentAgentId": pid,
                                                          "subagents": self.subagents.get(pid, []), "error": None}

    def _h_agent_provider_subagents_timeline_get_request(self, m):
        rows = self.sub_rows.get((m["parentAgentId"], m["subagentId"]), [])
        return "agent.provider_subagents.timeline.get.response", {
            "parentAgentId": m["parentAgentId"], "subagentId": m["subagentId"], "provider": "claude",
            "direction": "tail", "epoch": "e1", "reset": False, "staleCursor": False, "gap": False,
            "hasOlder": False, "hasNewer": False, "rows": rows, "error": None}

    def _h_send_agent_message_request(self, m):
        aid = m["agentId"]
        if aid not in self.agents:
            return "send_agent_message_response", {"agentId": aid, "accepted": False, "error": "Agent not found"}
        request = {"prompt": m["text"], "activeTurnBehavior": m.get("activeTurnBehavior")}
        with self.lock:
            mid = m.get("messageId")
            if mid:
                prev = self.receipts.get((aid, mid))
                if prev is not None and prev != digest(request):
                    return "send_agent_message_response", {"agentId": aid, "accepted": False,
                                                           "error": "agent_request_key_conflict"}
                if prev is not None:
                    return "send_agent_message_response", {"agentId": aid, "accepted": True, "error": None}
                self.receipts[(aid, mid)] = digest(request)
            self.delivered.append({"agentId": aid, "text": m["text"], "messageId": mid})
        return "send_agent_message_response", {"agentId": aid, "accepted": True, "error": None}

    def _h_cancel_agent_request(self, m):
        a = self.agents.get(m["agentId"])
        if a:
            a["status"] = "idle"
        return "cancel_agent_response", {"agentId": m["agentId"], "agent": self.public(a) if a else None,
                                         "error": None}

    def _h_set_agent_model_request(self, m):
        self.agents[m["agentId"]]["model"] = m["modelId"]
        return "set_agent_model_response", {"agentId": m["agentId"], "accepted": True, "error": None}

    def _h_set_agent_thinking_request(self, m):
        self.agents[m["agentId"]]["thinkingOptionId"] = m["thinkingOptionId"]
        return "set_agent_thinking_response", {"agentId": m["agentId"], "accepted": True, "error": None}

    def _h_plugin_list_request(self, m):
        return "plugin.list.response", {"plugins": self.plugins}

    def _h_plugin_rpc_invoke_request(self, m):
        if m.get("pluginId") not in {p.get("id") for p in self.plugins if p.get("status") == "running"}:
            return "rpc_error", {"requestType": m["type"], "code": "handler_error",
                                 "error": f"Request failed: Plugin is not available: {m.get('pluginId')}"}
        err = self.plugin_errors.get(m.get("method"))
        if err is not None:
            return "rpc_error", {"requestType": m["type"], "code": "handler_error", "error": err}
        out = self.plugin_outputs.get(m.get("method"), self.plugin_output)
        return "plugin.rpc.invoke.response", {"output": out(m["input"]) if callable(out) else out}

    def _h_open_project_request(self, m):
        cwd = m["cwd"]
        with self.lock:
            wid = self.workspaces.setdefault(cwd, "wks_" + uuid.uuid4().hex[:16])
        return "open_project_response", {"workspace": {"id": wid, "workspaceDirectory": cwd, "name": "main"},
                                         "error": None}

    def add_permission(self, aid: str, perm: dict) -> None:
        with self.lock:
            self.agents[aid]["pendingPermissions"].append(perm)

    def _h_agent_permission_response(self, m):
        # 실제 데몬처럼 요청 ID가 권한 ID이고, 해결되면 agent_permission_resolved, 없으면 rpc_error다.
        aid, pid = m["agentId"], m["requestId"]
        with self.lock:
            agent = self.agents.get(aid)
            perms = agent["pendingPermissions"] if agent else []
            hit = next((p for p in perms if p.get("id") == pid), None)
            if hit is None:
                return "rpc_error", {"requestType": m["type"], "code": "handler_error",
                                     "error": f"Request failed: No pending permission request with id '{pid}'"}
            perms.remove(hit)
            self.permission_responses.append({"agentId": aid, "requestId": pid, "response": m["response"]})
        if self.silent_permission_resolved:
            return None, {}
        return "agent_permission_resolved", {"agentId": aid, "resolution": m["response"]}
