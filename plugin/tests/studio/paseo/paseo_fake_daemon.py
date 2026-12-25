"""시험용 가짜 Paseo 데몬(표준 라이브러리, 스레드). 임의 루프백 포트나 지정한 유닉스 소켓에서만 연다.

유닉스 소켓(unix_path)에서는 새 Paseo의 전용 소켓처럼 인증 없는 hello만 받고, auth 키가 있으면 거절한다.

@getpaseo/server 0.21.1의 봉투를 흉내 낸다: 클라이언트 → {"type":"hello",…} / {"type":"session","message":{…,"requestId"}},
데몬 → {"type":"session","message":{"type":"status","payload":{"status":"server_info",…}}} 와
{"type":"session","message":{"type":"<응답>","payload":{"requestId",…}}}, 거절은 {"type":"hello.rejected"} 뒤 4401로 닫는다.
생성(idempotencyKey)과 메시지(agentId+messageId)는 실제 데몬처럼 지문을 비교해 중복을 막는다.
"""

from __future__ import annotations

import base64
import hashlib
import json
import os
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
    def __init__(self, token: str, *, local_credential_auth: bool | None = True, features: dict | None = None,
                 unix_path: str | None = None, reject_hello: bool = False, mute: str | None = None):
        """local_credential_auth None이면 server_info에서 그 필드를 뺀다. mute는 연결만 받고 "handshake" 또는
        "hello"부터 답하지 않는다."""
        self.token = token
        self.local_credential_auth = local_credential_auth
        self.unix_path = unix_path
        self.reject_hello = reject_hello
        self.mute = mute
        self.hello_auth_present: list[bool] = []   # 받은 hello 원문마다 auth 키가 있었는지
        self._accepted: list[int] = []             # 받은 TCP 연결의 상대 포트(받은 순서)
        self._probes = 0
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
        # 작업 공간 기록(workspace.create·보관·해제): id → {"id", "workspaceKind", "directory", "title",
        # "archivedAt", "archivingAt", "archivedAgents"}
        self.ws_info: dict[str, dict] = {}
        self.ws_creations: dict[str, dict] = {}   # creation.subscribe kind workspace의 기록
        self.ws_create_reply: dict | None = None  # workspace.create.response payload를 이것으로 바꾼다
        self.archive_ws_reply: dict | None = None  # archive_workspace_response payload(보관하지 않음)
        self.undo_reply: dict | None = None        # workspace.archive.undo.response payload(되살리지 않음)
        self.errors: dict[str, str] = {}           # 요청 종류 → rpc_error 원문
        self._created_seq = 0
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
        self.hold_response: dict[str, int] = {}    # 이 종류의 응답을 release까지 붙잡는다(n회)
        self.release = threading.Event()
        self.refuse = False                        # 받은 연결을 인사 전에 바로 끊는다
        self._open = 0                             # 지금 열려 있는 소켓 수
        self._open_changed = threading.Condition()
        self.delay: dict[str, float] = {}          # 응답 전 지연
        self.ping_first = False                    # 응답 전에 ping 프레임을 보낸다
        self.fragment = False                      # 응답을 조각 프레임으로 보낸다
        self.oversize_next = 0                     # 다음 응답 앞에 이 크기의 텍스트 프레임을 보낸다
        if unix_path is not None:
            self._srv = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
            self._srv.bind(unix_path)
            os.chmod(unix_path, 0o600)
            self.port = 0
        else:
            self._srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
            self._srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            self._srv.bind(("127.0.0.1", 0))
            self.port = self._srv.getsockname()[1]
        self._srv.listen(16)
        self._stop = False
        self._thread = threading.Thread(target=self._accept, daemon=True)
        self._thread.start()

    @property
    def endpoint(self) -> str:
        return f"unix://{self.unix_path}" if self.unix_path is not None else f"127.0.0.1:{self.port}"

    def tcp_connections(self) -> int:
        """지금까지 받은 TCP 연결 수. 대기열에 남은 연결을 놓치지 않도록, 확인용 연결을 하나 넣고 그것이 받아질
        때까지 기다린 뒤 센다(받는 순서는 들어온 순서다). 확인용 연결은 세지 않는다."""
        before = len(self._accepted)
        with socket.create_connection(("127.0.0.1", self.port), timeout=5.0) as probe:
            port = probe.getsockname()[1]
            deadline = time.monotonic() + 5.0
            while port not in self._accepted[before:]:
                assert time.monotonic() < deadline, "probe connection was not accepted"
                time.sleep(0.005)
        self._probes += 1
        return len(self._accepted) - self._probes

    def wait_open(self, count: int, timeout: float = 5.0) -> bool:
        """열려 있는 소켓이 count개가 될 때까지 기다린다(닫힘은 데몬에 조금 늦게 보인다)."""
        with self._open_changed:
            return self._open_changed.wait_for(lambda: self._open == count, timeout)

    def _count_open(self, step: int) -> None:
        with self._open_changed:
            self._open += step
            self._open_changed.notify_all()

    def stop(self) -> None:
        self._stop = True
        self.release.set()
        try:
            self._srv.close()
        except OSError:
            pass

    # ---- 시나리오 도우미 ----
    def add_agent(self, *, status: str = "idle", last_usage: dict | None = None, model: str = "opus",
                  workspace: str | None = None, title: str | None = None, archived: bool = False,
                  subagent: bool = False) -> str:
        aid = str(uuid.uuid4())
        with self.lock:
            self.agents[aid] = self._agent(aid, {"provider": "claude", "cwd": "/w", "model": model, "title": title},
                                           status)
            if last_usage is not None:
                self.agents[aid]["lastUsage"] = last_usage
            if workspace is not None:
                self.agents[aid]["workspaceId"] = workspace
            if archived:
                self.agents[aid]["archivedAt"] = "2026-12-15T01:00:00.000Z"
            if subagent:
                # 실제 데몬은 상위 에이전트 표시가 붙은 세션을 하위 에이전트로 본다.
                self.agents[aid]["labels"] = {"paseo.parent-agent-id": "parent"}
                self.agents[aid]["_subagent"] = True
            self.timelines[aid] = []
        return aid

    def add_workspace(self, *, kind: str = "directory", archived: bool = False, archiving: bool = False,
                      directory: str = "/work/tool") -> str:
        wid = "wks_" + uuid.uuid4().hex[:16]
        with self.lock:
            self.ws_info[wid] = {"id": wid, "workspaceKind": kind, "directory": directory, "title": None,
                                 "archivedAt": "2026-12-15T01:00:00.000Z" if archived else None,
                                 "archivingAt": "2026-12-15T01:00:00.000Z" if archiving else None,
                                 "archivedAgents": []}
        return wid

    def types(self) -> list[str]:
        return [r["type"] for r in self.requests]

    def of_type(self, typ: str) -> list[dict]:
        return [r for r in self.requests if r["type"] == typ]

    def _agent(self, aid: str, config: dict, status: str = "idle") -> dict:
        now = "2026-12-15T00:00:00.000Z"
        self._created_seq += 1
        n = self._created_seq     # 만든 순서대로 커지는 시각(3600개까지)
        created = f"2026-12-15T00:{n // 60 % 60:02d}:{n % 60:02d}.000Z"
        return {"id": aid, "provider": config.get("provider", "claude"), "cwd": config.get("cwd", "/"),
                "model": config.get("model"), "thinkingOptionId": config.get("thinkingOptionId"),
                "createdAt": created, "updatedAt": now, "lastUserMessageAt": None, "status": status,
                "capabilities": {}, "currentModeId": config.get("modeId"), "availableModes": [],
                "pendingPermissions": [], "persistence": None, "title": config.get("title"), "labels": {},
                "_config": config}

    # ---- 연결 ----
    def _accept(self) -> None:
        while not self._stop:
            try:
                sock, peer = self._srv.accept()
            except OSError:
                return
            if self.unix_path is None:
                self._accepted.append(peer[1])
            if self.refuse:
                sock.close()
                continue
            self._count_open(1)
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
            if self.mute == "handshake":
                while sock.recv(4096):
                    pass
                return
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
            self._count_open(-1)

    def _hello(self, peer: _Peer, msg: dict) -> bool:
        auth = msg.get("auth") or {}
        ok = auth.get("kind") == "localCredential" and auth.get("token") == self.token
        record = dict(msg, auth={"kind": auth.get("kind"), "matched": ok})
        if self.unix_path is not None:
            ok = "auth" not in msg                 # 전용 소켓은 소켓 권한이 인증이다
        with self.lock:
            self.hellos.append(record)
            self.hello_auth_present.append("auth" in msg)
        if self.mute == "hello":
            return True
        if not ok or self.reject_hello:
            peer.send_json({"type": "hello.rejected", "reason": "incorrect_password", "accepts": ["password"]})
            peer.close(4401, "Incorrect password")
            return False
        info = {"status": "server_info", "protocolVersion": 1, "serverId": "srv-fake", "hostname": "fake",
                "version": "0.21.1", "localCredentialAuth": self.local_credential_auth, "features": self.features}
        if self.local_credential_auth is None:
            del info["localCredentialAuth"]
        peer.send_json({"type": "session", "message": {"type": "status", "payload": info}})
        # 요청하지 않은 방송도 섞어 보낸다(연결부는 무시해야 한다).
        peer.send_json({"type": "session", "message": {"type": "status", "payload": {"status": "noise"}}})
        return True

    def _reply(self, peer: _Peer, typ: str, payload: dict, req_type: str) -> bool:
        if self.delay.get(req_type):
            time.sleep(self.delay[req_type])
        if self.hold_response.get(req_type):
            self.hold_response[req_type] -= 1
            self.release.wait(30.0)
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
        if t in self.errors:
            return self._reply(peer, "rpc_error", {"requestId": rid, "requestType": t, "code": "handler_error",
                                                   "error": self.errors[t]}, t)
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
            table = self.ws_creations if m.get("kind") == "workspace" else self.creations
            rec = table.get(m["idempotencyKey"])
            snap = dict(rec["snapshot"]) if rec else None
        return "creation.subscribe.response", {"snapshot": snap, "error": None}

    # ---- 작업 공간(0.21.1 workspace.create·archive·undo·archive.list·fetch_workspace) ----
    def _descriptor(self, w: dict) -> dict:
        return {"id": w["id"], "projectId": "prj_1", "projectDisplayName": "tool", "projectRootPath": w["directory"],
                "workspaceDirectory": w["directory"], "projectKind": "git", "workspaceKind": w["workspaceKind"],
                "name": w["title"] or "main", "title": w["title"], "archivingAt": w["archivingAt"],
                "status": "done"}

    def _h_workspace_create_request(self, m):
        key = m.get("idempotencyKey") or m["requestId"]
        intent = {k: v for k, v in m.items() if k not in ("requestId", "type", "subscribe", "idempotencyKey")}
        fp = digest(intent)
        if self.ws_create_reply is not None:
            return "workspace.create.response", dict(self.ws_create_reply)
        with self.lock:
            rec = self.ws_creations.get(key)
            if rec and rec["fingerprint"] != fp:
                return "workspace.create.response", {"workspace": None, "setupTerminalId": None,
                                                     "error": "workspace_request_key_conflict"}
            if not rec:
                src = m["source"]
                wid = "wks_" + uuid.uuid4().hex[:16]
                self.ws_info[wid] = {"id": wid, "workspaceKind": "checkout", "directory": src["path"],
                                     "title": m.get("title"), "archivedAt": None, "archivingAt": None,
                                     "archivedAgents": []}
                agent_in = m.get("agent") or {}
                aid = str(uuid.uuid4())
                self.agents[aid] = self._agent(aid, agent_in["config"])
                self.agents[aid]["workspaceId"] = wid
                self.timelines[aid] = []
                if agent_in.get("initialPrompt"):
                    self.delivered.append({"agentId": aid, "text": agent_in["initialPrompt"],
                                           "messageId": agent_in.get("clientMessageId")})
                rec = {"fingerprint": fp, "snapshot": {"kind": "workspace", "idempotencyKey": key, "revision": 5,
                                                       "phase": "completed", "workspaceId": wid, "agentId": aid,
                                                       "error": None}}
                self.ws_creations[key] = rec
            snap = rec["snapshot"]
            w = self.ws_info.get(snap["workspaceId"])
            agent = self.public(self.agents[snap["agentId"]])
            workspace = self._descriptor(w) if w else None
        return "workspace.create.response", {"workspace": workspace, "agent": agent,
                                             "creation": dict(snap, agent=agent, workspace=workspace),
                                             "setupTerminalId": None, "error": None}

    def _h_fetch_workspace_request(self, m):
        # 실제 데몬은 보관되지 않은 작업 공간만 돌려준다(없으면 workspace null).
        w = self.ws_info.get(m["workspaceId"])
        live = w is not None and not w["archivedAt"]
        return "fetch_workspace_response", {"workspace": self._descriptor(w) if live else None, "error": None}

    def _h_workspace_archive_list_request(self, m):
        rows = [{"workspaceId": w["id"], "projectId": "prj_1", "projectName": "tool", "name": w["title"] or "main",
                 "branch": None, "archivedAt": w["archivedAt"], "agents": []}
                for w in self.ws_info.values() if w["archivedAt"]
                and (m.get("workspaceId") is None or w["id"] == m["workspaceId"])]
        return "workspace.archive.list.response", {"workspaces": rows[:m["limit"]], "hasMore": len(rows) > m["limit"]}

    def _h_archive_workspace_request(self, m):
        wid = m["workspaceId"]
        if self.archive_ws_reply is not None:
            return "archive_workspace_response", dict(self.archive_ws_reply, workspaceId=wid)
        with self.lock:
            w = self.ws_info.get(wid)
            if w is None:
                return "archive_workspace_response", {"workspaceId": wid, "archivedAt": None,
                                                      "error": f"Workspace not found: {wid}"}
            at = "2026-12-15T02:00:00.000Z"
            w["archivedAt"] = at
            w["archivedAgents"] = []
            for a in self.agents.values():
                if a.get("workspaceId") == wid and not a.get("archivedAt"):
                    a["archivedAt"] = at
                    a["status"] = "closed"     # 보관은 세션을 닫는다. 보관 취소 뒤에도 닫힌 채다(0.21.1 실측)
                    w["archivedAgents"].append(a["id"])
        return "archive_workspace_response", {"workspaceId": wid, "archivedAt": at, "error": None,
                                              "removedDirectory": False}

    def _h_workspace_archive_undo_request(self, m):
        wid = m["workspaceId"]
        if self.undo_reply is not None:
            return "workspace.archive.undo.response", dict(self.undo_reply, workspaceId=wid)
        with self.lock:
            w = self.ws_info.get(wid)
            if w is None or not w["archivedAt"]:
                return "workspace.archive.undo.response", {"workspaceId": wid, "accepted": False,
                                                           "error": "Workspace is not archived"}
            w["archivedAt"] = None
            for aid in w["archivedAgents"]:
                if aid in self.agents:
                    self.agents[aid]["archivedAt"] = None
            w["archivedAgents"] = []
        return "workspace.archive.undo.response", {"workspaceId": wid, "accepted": True, "error": None}

    # ---- 세션 보관·다시 불러오기·목록 ----
    def _h_archive_agent_request(self, m):
        a = self.agents.get(m["agentId"])
        if a is None:
            return "rpc_error", {"requestType": m["type"], "code": "handler_error",
                                 "error": f"Agent not found: {m['agentId']}"}
        a["archivedAt"] = "2026-12-15T03:00:00.000Z"
        a["status"] = "closed"
        return "agent_archived", {"agentId": a["id"], "archivedAt": a["archivedAt"]}

    def _h_refresh_agent_request(self, m):
        a = self.agents.get(m["agentId"])
        if a is None:
            return "rpc_error", {"requestType": m["type"], "code": "handler_error",
                                 "error": f"Agent not found: {m['agentId']}"}
        a["archivedAt"] = None
        a["status"] = "idle"     # 다시 불러오기는 실행 중인 세션을 멈춘다
        return "status", {"status": "agent_refreshed", "agentId": a["id"], "timelineSize": 0}

    def _h_fetch_agents_request(self, m):
        f = m.get("filter") or {}
        rows = [a for a in self.agents.values()
                if (f.get("workspaceId") is None or a.get("workspaceId") == f["workspaceId"])
                and (not f.get("excludeSubagents") or not a.get("_subagent"))
                and (f.get("includeArchived") is True or not a.get("archivedAt"))]
        if m.get("sort"):
            rows.sort(key=lambda a: a["createdAt"])
        else:
            rows.sort(key=lambda a: a["createdAt"], reverse=True)
        page = m.get("page") or {}
        limit = page.get("limit") or 200
        start = int(page.get("cursor") or 0)
        chunk = rows[start:start + limit]
        more = start + limit < len(rows)
        entries = [{"agent": self.public(a), "project": {"workspaceId": a.get("workspaceId")}} for a in chunk]
        return "fetch_agents_response", {"entries": entries,
                                         "pageInfo": {"nextCursor": str(start + limit) if more else None,
                                                      "prevCursor": None, "hasMore": more,
                                                      "totalCount": len(rows)}}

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
