"""시험 전용 가짜 Hermes 웹앱의 게이트 모드 흉내(표준 라이브러리만). gate-read.sh --self-test 가 쓴다.

  fake_hermes_server.py --port N --home DIR --scenario NAME --state-out FILE --writelog FILE [--busy-mode M]

실제 Hermes·모델·호스트와 아무 관계가 없다. 시나리오(옛 루프백 모드 시나리오는 계약 1.2절에서 없어져 지웠다):
  게이트 모드 흉내(gate-read.sh --self-test): gatemode(로그인 200·쿠키 발급), gatemode-off(auth_required 거짓),
              gatemode-429(로그인이 늘 429), gatemode-incompatible(플러그인 /health의 hermes.status가 incompatible, health.sh 자체 시험). 옵션 --gate-user, --gate-password-file(시험이 만든 가짜 비밀번호 파일),
              --reqlog(받은 요청마다 "메서드 경로" 한 줄), --cookie-out(발급한 쿠키 값, 시험이 출력에 없는지 대조하는 용도).
              로그인은 쿠키 hermes_session_at·hermes_session_rt·hermes_session_provider를 주고, 쿠키가 없거나 틀린 /api/* 는 401.
"""
import argparse
import copy
import json
import os
import queue
import re
import secrets
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

TOKEN = "faketoken"
PFX = "/api/plugins/hejo_app"
TARGET = "hejo-test-1"

LOCK = threading.RLock()
S = {}  # 서버 상태


def init(args):
    S.update(
        args=args,
        cfg={
            "model": {"provider": "fakeprov", "id": "fake-model"},
            "reasoning": None,
            "approvals": {"mode": "smart", "timeout": 300},
            "toolsets": [{"name": "alpha", "enabled": True, "configured": True}, {"name": "zeta", "enabled": False, "configured": False},
                         {"name": "web", "enabled": True, "configured": True}],
            "skills": [{"name": "s1", "enabled": True}, {"name": "s2", "enabled": False}],
        },
        archived=[], posts=[], interrupts=0, writes=0,
        messages=[], subscribers=[], b_posted=threading.Event(), seq=0,
    )
    S["orig"] = copy.deepcopy(S["cfg"])


def dump_state():
    a = S["args"]
    if a.state_out:
        with open(a.state_out, "w") as f:
            json.dump({"cfg": S["cfg"], "orig": S["orig"], "archived": S["archived"], "posts": S["posts"], "interrupts": S["interrupts"], "writes": S["writes"]}, f)


class H(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *a):  # 조용히
        pass

    # -- 공통
    def send(self, status, payload=None, ctype="application/json", raw=None):
        body = raw if raw is not None else (json.dumps(payload).encode() if payload is not None else b"")
        self.send_response(status)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def err(self, status, code):
        self.send(status, {"error": {"code": code, "message": "x", "details": {}}})

    def body(self):
        n = int(self.headers.get("Content-Length") or 0)
        raw = self.rfile.read(n) if n else b""
        return json.loads(raw) if raw else {}

    # -- 라우팅
    def do_GET(self):
        self.route()

    def do_PUT(self):
        self.route()

    def do_POST(self):
        self.route()

    def route(self):
        u = urlparse(self.path)
        path, q = u.path, parse_qs(u.query)
        sc = S["args"].scenario
        if sc.startswith("gatemode"):
            return self.gate_route(path, q, sc)
        return self.send(404, {"detail": "gate scenarios only"})

    # -- 게이트 모드 흉내(gate-read.sh 자체 시험용). 값은 모두 시험이 만든 가짜다.
    def gate_route(self, path, q, sc):
        a = S["args"]
        if a.reqlog:
            with LOCK, open(a.reqlog, "a") as f:
                f.write("%s %s\n" % (self.command, path))
        if self.command == "GET" and path == "/api/status":
            return self.send(200, {"version": "fake", "auth_required": sc != "gatemode-off", "overall": "ok"})
        if self.command == "GET" and path == "/api/auth/providers":
            if sc == "gatemode-off":
                return self.send(503, {"detail": "no auth providers registered"})
            return self.send(200, {"providers": [{"name": "example-password", "display_name": "Example Password", "supports_password": True}]})
        if self.command == "POST" and path == "/auth/password-login":
            try:
                body = self.body()
            except ValueError:
                body = {}
            with LOCK:
                S["logins"] = S.get("logins", 0) + 1
            if sc == "gatemode-429":
                return self.send(429, {"detail": "Too many login attempts. Try again shortly."})
            if body.get("provider") != "example-password":
                return self.send(404, {"detail": "Unknown provider"})
            with open(a.gate_password_file, encoding="utf-8") as f:
                want = f.readline().rstrip("\r\n")
            if body.get("username") != a.gate_user or body.get("password") != want:
                return self.send(401, {"detail": "Invalid credentials"})
            at, rt = "at" + secrets.token_hex(16), "rt" + secrets.token_hex(16)
            with LOCK:
                S["gate_at"] = at
            if a.cookie_out:
                with open(a.cookie_out, "a") as f:
                    f.write("%s\n%s\n" % (at, rt))
            out = json.dumps({"ok": True, "next": "/"}).encode()
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(out)))
            for c in ("hermes_session_at=%s; Path=/; HttpOnly; SameSite=Lax" % at,
                      "hermes_session_rt=%s; Path=/; HttpOnly; SameSite=Lax" % rt,
                      "hermes_session_provider=example-password; Path=/; HttpOnly; SameSite=Lax"):
                self.send_header("Set-Cookie", c)
            self.end_headers()
            self.wfile.write(out)
            return None
        if not path.startswith("/api/"):
            return self.send(404, {"detail": "nf"})
        jar = {}
        for part in (self.headers.get("Cookie") or "").split(";"):
            k, _, v = part.strip().partition("=")
            if k:
                jar[k] = v
        if not S.get("gate_at") or jar.get("hermes_session_at") != S.get("gate_at"):
            return self.send(401, {"error": "unauthenticated", "detail": "Unauthorized", "reason": "no_session", "login_url": "/login"})
        if not path.startswith(PFX) or self.command != "GET":
            return self.send(404, {"detail": "nf"})
        p = path[len(PFX):]
        page = {"limit": 50, "before": None, "after": None, "bytes_capped": False}
        if p == "/health":
            hermes = ({"status": "incompatible", "version": None, "missing": ["method:session.mutate"]} if sc == "gatemode-incompatible"
                      else {"status": "ok", "version": "1.0.2", "missing": []})
            return self.send(200, {"plugin": "hejo_app", "version": "fake", "contract_version": "1", "schema_version": 3, "db_epoch": "e0",
                                   "hermes": hermes})
        if p == "/projects":
            return self.send(200, {"items": [{"id": "proj_example_1", "name": "example", "customer_channel": None}], "page": page})
        m = re.match(r"^/projects/([^/]+)$", p)
        if m:  # GET /projects/<id>: 고객 채널 상태는 응답의 customer_channel 로 읽는다(GET …/customer-channel 은 계약에 없다)
            if m.group(1) != "proj_example_1":
                return self.err(404, "project_not_found")
            return self.send(200, {"id": "proj_example_1", "name": "example", "customer_channel": {
                "profile": "mira", "sources": ["instagram"], "connected_at": "2026-01-01T00:00:00Z"}})
        if p == "/summary":
            off = int((q.get("utc_offset_minutes") or ["0"])[0])
            return self.send(200, {"date": "2026-01-01", "utc_offset_minutes": off, "departed_today": 0})
        return self.err(404, "not_found")

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--port", type=int, required=True)
    ap.add_argument("--home", required=True)
    ap.add_argument("--scenario", default="ok")
    ap.add_argument("--state-out", default="")
    ap.add_argument("--writelog", required=True)
    ap.add_argument("--busy-mode", default="interrupt")
    ap.add_argument("--gate-user", default="")
    ap.add_argument("--gate-password-file", default="")
    ap.add_argument("--reqlog", default="")
    ap.add_argument("--cookie-out", default="")
    args = ap.parse_args()
    init(args)
    dump_state()
    srv = ThreadingHTTPServer(("127.0.0.1", args.port), H)
    srv.daemon_threads = True
    srv.serve_forever()


if __name__ == "__main__":
    main()
