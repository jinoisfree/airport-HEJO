"""check-compat.sh의 임시 관리자·임시 기기로만 직원 해제와 후속 대기를 검증한다."""
import asyncio
import base64
import hashlib
import os
import re
import secrets
import sys
from pathlib import Path
from threading import Event
from types import SimpleNamespace
from unittest.mock import AsyncMock

from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec

from compat_vault import require, secret_markers, source
from compat_vault_route import _context, _turn

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "plugin"))
try:
    from hejo_app import errors
    from hejo_app.clock import SystemClock
    from hejo_app.head.vault_relay import UnlockCall
    from hejo_app.head.vault_requests import VaultRequests
    from hejo_app.hermes_gateway import RpcError
    from hejo_app.store import Store
    from hejo_app.vault_devices import VaultDevices
    from hejo_app.vault_types import signing_data_v2
finally:
    sys.path.pop(0)


class _Probe:
    def __init__(self, store, profile, manager, state, key, device, canary, *, disconnect=False):
        self.disconnect = disconnect
        self.profile, self.manager, self.state = profile, manager, state
        self.store, self.key, self.device = store, key, device
        self.password = canary if state == "succeeded" else canary + "-wrong"
        self.methods = []
        self.rejected = False

    def begin(self, snapshot, ws):
        self.ws = ws
        self.session = snapshot["stored_session_id"]
        require(self.session == snapshot["session_id"], "원 세션")
        run = self.store.run
        run("INSERT INTO projects(id,name,created_at,updated_at) VALUES ('p','test','','')")
        run("INSERT INTO project_members(project_id,profile,display_name,joined_at) VALUES ('p',?,'test','')",
            (self.profile,))
        run("INSERT INTO topics(id,project_id,flight_no,title,created_at,updated_at) VALUES ('t','p',1,'test','','')")
        run("INSERT INTO topic_sessions(id,topic_id,profile,hermes_session_id,created_at) VALUES ('s','t',?,?,'')",
            (self.profile, self.session))
        run("INSERT INTO messages(id,topic_id,seq,author_kind,state,created_at) VALUES ('m','t',1,'user','done','')")
        run("INSERT INTO deliveries(id,message_id,topic_id,project_id,recipient_profile,topic_session,state,created_at) "
            "VALUES ('d','m','t','p',?,'s','running','')", (self.profile,))
        scope = SimpleNamespace(head=lambda: "chief", is_managed=lambda p: p == self.profile, approval_epoch=0)
        service = SimpleNamespace(store=self.store, head=SimpleNamespace(scope=scope),
                                  vault_staff=SimpleNamespace(allowed=scope.is_managed),
                                  _known_profile=AsyncMock(), _profiles=AsyncMock(return_value=["chief", self.profile]),
                                  runner=SimpleNamespace(pool=self))
        self.requests = VaultRequests(service)
        self.accept = self.requests.staff_turn(self.profile, self.session, "d")
        require(self.accept is not None, "제출 전 직원 확인")

    def call(self, profile, method, params, *, timeout, vault_guard):
        require(profile == self.profile and vault_guard(self.ws) is True, "원 연결")
        require(method in ("vault.sources", "vault.unlock"), "허용된 원 연결 RPC")
        self.methods.append(method)
        return self.rpc(10100 + len(self.methods), method, **params)

    def reject(self):
        self.rejected = True
        raise RpcError("vault.unlock", 5095, None, "fixture")

    def decide(self, turn, evidence, reference, rpc):
        require(isinstance(evidence, UnlockCall) and evidence.manager == self.manager
                and evidence.request == reference and evidence.session == self.session, "원 요청")
        self.rpc = rpc
        captured = []

        def active(conn=None):
            return self.ws.close_code is None and (conn is None or conn is self.ws) and turn.waiting(reference)

        require(self.accept(evidence, active, capture=captured.append), "헤드 접수")
        ready, released, stopped = Event(), Event(), Event()

        def wait_active():
            # 결과 확정 뒤 직원에게 보내기 전의 연결 확인에서만 멈춘다.
            if self.disconnect and captured[0].settled.is_set():
                ready.set()
                if not released.wait(15):
                    return False
                if not active():
                    stopped.set()
                    return False
            return active()

        self.requests.wait_for_result(captured[0], reference, wait_active)
        cookie = secrets.token_hex(16)

        def handle(action, **fields):
            body = dict(profile="chief", action=action, params=dict(device=self.device, **fields))
            return asyncio.run(self.requests.handle(cookie, body))

        item, = handle("approval.pending.v2")["items"]
        require(item["profile"] == self.profile and item["action"] == "vault.unlock"
                and item["manager"] == self.manager and item["generation"] == evidence.generation, "해제 카드")
        sig = self.key.sign(signing_data_v2(item, "approve"), ec.ECDSA(hashes.SHA256()))
        fields = dict(id=item["id"], decision="approve", signature=base64.b64encode(sig).decode(),
                      password=self.password)
        try:
            result = handle("approval.decide.v2", **fields)
        except errors.ApiError as exc:
            require(self.state == "unknown" and self.rejected and exc.status == 502, "관리자 거절")
        else:
            require(self.state == "succeeded" and result["state"] == self.state, "해제 성공")
        pending = handle("approval.pending.v2")
        row, = pending["results"]
        require(not pending["items"] and row["id"] == item["id"] and row["decision"] == "approved"
                and row["state"] == self.state, "승인과 실행 결과")
        try:
            handle("approval.decide.v2", **fields)
        except errors.ApiError as exc:
            require(exc.status == 400, "재사용 차단")
        else:
            raise ValueError("중복 승인")
        expected = ["vault.sources", "vault.unlock"]
        if self.state == "succeeded":
            expected.append("vault.sources")
        require(self.methods == expected, "RPC 순서와 횟수")
        if self.disconnect:
            try:
                require(ready.wait(5) and active(), "결과 전달 전 대기")
                self.ws.close()
                require(self.ws.close_code == 1000 and not active(), "원 연결 종료")
            finally:
                released.set()
            require(stopped.wait(5) and handle("approval.pending.v2")["results"] == [row], "종료 후 감사 보존")


def probe_unlock(sockets, calls, canary, profiles, *, fresh):
    root = profiles.parents[2]
    require(root.parent == Path("/tmp").resolve() and re.fullmatch(r"hcc\.[a-zA-Z0-9]{6}", root.name)
            and profiles == root / "probe/.hermes/profiles"
            and Path(os.environ["HERMES_HOME"]).resolve() == root / "h/.hermes", "임시 검사 경로")
    base = profiles.parent / "hejo_app"
    directory = profiles.parent / "route"
    key = ec.generate_private_key(ec.SECP256R1())
    raw = key.public_key().public_bytes(serialization.Encoding.X962, serialization.PublicFormat.UncompressedPoint)
    device = hashlib.sha256(raw).hexdigest()
    VaultDevices(base).register(base64.b64encode(raw).decode(), device)
    sessions = set()
    for profile, manager in (("alpha", "onepassword"), ("beta", "bitwarden")):
        for state, disconnect in (("unknown", False), ("succeeded", False), ("succeeded", True)):
            before = {p: call("vault.sources") for p, call in calls.items()}
            require(source(calls[profile], manager)["unlocked"] is False, "잠금 초기 상태")
            store = Store(base / f"{profile}-{state}-{disconnect}.db", SystemClock())
            try:
                probe = _Probe(store, profile, manager, state, key, device, canary, disconnect=disconnect)
                original = fresh(profile) if disconnect else sockets[profile]
                session, _, _, _, replay, binding = _turn(original, manager, secret_markers(canary),
                                                          profile=profile, directory=directory, probe=probe,
                                                          observer=None if disconnect else fresh(profile),
                                                          reconnect=fresh if disconnect else None)
                require(session not in sessions and replay == "matched" and binding[0], "해제 결과와 재생")
                sessions.add(session)
                (directory / "expected").unlink()
                require(_context(directory)[0], "독립 직원 문맥")
                require(source(calls[profile], manager)["unlocked"] is (state == "succeeded"), "해제 후 상태")
                if state == "succeeded":
                    require(calls[profile]("vault.lock", {"name": manager}) == {"locked": True}, "재잠금")
                require(all(call("vault.sources") == before[p] for p, call in calls.items()), "직원·관리자 격리")
                if disconnect:
                    print(f"PASS Vault disconnect {profile} approved/{state} 직원 미수신·재조회 차단·완료 재생", flush=True)
                else:
                    print(f"PASS Vault v2 {profile} {manager} approved/{state} 같은 턴 대기·중복 차단", flush=True)
            finally:
                store.close()
