"""시험 전용 가짜 Hermes 웹앱 + hejo_app 플러그인 서버(루프백, 표준 라이브러리만). test-e2e-settings-guards.sh·test-measure-steer.sh 가 쓴다.

  fake_hermes_server.py --port N --home DIR --scenario NAME --state-out FILE --writelog FILE [--busy-mode M]

실제 Hermes·모델·호스트와 아무 관계가 없다. 시나리오:
  설정 E2E: ok, no-target(hejo-test-1 없음), no-profile-dir, gate(auth_required 참), leak(쓰기 때 다른 프로필 설정 파일을 건드림),
            norestore(복원 쓰기를 무시), no-null(추론 null 거절), slow-toolset(툴셋 쓰기가 느림)
  steer 실측: steer-steered, steer-interrupted, steer-queued-separate, steer-queued-ignored, steer-early-finish,
              steer-no-project, steer-a-never-starts
  게이트 모드 흉내(gate-read.sh --self-test): gatemode(로그인 200·쿠키 발급), gatemode-off(auth_required 거짓),
              gatemode-429(로그인이 늘 429). 옵션 --gate-user, --gate-password-file(시험이 만든 가짜 비밀번호 파일),
              --reqlog(받은 요청마다 "메서드 경로" 한 줄), --cookie-out(발급한 쿠키 값, 시험이 출력에 없는지 대조하는 용도).
              로그인은 쿠키 hermes_session_at·hermes_session_rt·hermes_session_provider를 주고, 쿠키가 없거나 틀린 /api/* 는 401.
세션 토큰은 항상 `faketoken`(시험용 가짜 값).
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


def emit(event, data):
    with LOCK:
        for q in S["subscribers"]:
            q.put((event, data))


def new_msg(**kw):
    with LOCK:
        S["seq"] += 1
        m = {"id": "msg%d" % S["seq"], "seq": S["seq"], "text": "", "state": "completed", "delivery_id": None, "author_profile": None}
        m.update(kw)
        S["messages"].append(m)
        return m


def pub(m):
    return {k: m[k] for k in ("id", "seq", "author_kind", "author_profile", "delivery_id", "text", "state")}


def timeline(topic_id, a_text):
    """A 가 들어온 뒤 시나리오대로 진행하는 가짜 직원."""
    sc = S["args"].scenario
    if sc == "steer-a-never-starts":
        return
    time.sleep(0.3)
    reply = new_msg(author_kind="agent", author_profile=TARGET, delivery_id="dlvA", state="streaming")
    S["a_reply"] = reply
    emit("message.created", {"topic_id": topic_id, "message": pub(reply), "deliveries": []})
    time.sleep(0.2)
    reply["text"] = "1 2 3"
    emit("message.delta", {"topic_id": topic_id, "message_id": reply["id"], "delivery_id": "dlvA", "author_profile": TARGET, "index": 0, "text": "1 2 3"})

    def complete(m, state, text, delivery_id, delivery_state):
        m["text"], m["state"] = text, state
        emit("message.completed", {"topic_id": topic_id, "message": pub(m),
                                   "delivery": {"id": delivery_id, "state": delivery_state}, "context": None})

    if sc == "steer-early-finish":
        complete(reply, "completed", "끝", "dlvA", "done")
        return
    if not S["b_posted"].wait(5):
        complete(reply, "completed", "끝", "dlvA", "done")
        return
    marker = S.get("marker", "")
    time.sleep(0.3)
    if sc == "steer-steered":
        complete(reply, "completed", "1 2 3 4 " + marker, "dlvA", "done")
    elif sc == "steer-interrupted":
        complete(reply, "cancelled", "1 2", "dlvA", "failed")
        r2 = new_msg(author_kind="agent", author_profile=TARGET, delivery_id="dlvB", state="streaming")
        emit("message.created", {"topic_id": topic_id, "message": pub(r2), "deliveries": []})
        time.sleep(0.3)
        complete(r2, "completed", "새 답 " + marker, "dlvB", "done")
    elif sc == "steer-queued-separate":
        complete(reply, "completed", "1 2 3 4 5 6", "dlvA", "done")
        r2 = new_msg(author_kind="agent", author_profile=TARGET, delivery_id="dlvB", state="streaming")
        emit("message.created", {"topic_id": topic_id, "message": pub(r2), "deliveries": []})
        time.sleep(0.3)
        complete(r2, "completed", marker, "dlvB", "done")
    else:  # steer-queued-ignored
        complete(reply, "completed", "1 2 3 4 5 6", "dlvA", "done")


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

    def log_write(self, path):
        with open(S["args"].writelog, "a") as f:
            f.write("%s %s\n" % (self.command, path))
        S["writes"] += 1

    def authed(self):
        return self.headers.get("X-Hermes-Session-Token") == TOKEN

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
        if self.command == "GET" and path == "/":
            return self.send(200, ctype="text/html", raw=('<html><script>window.__HERMES_SESSION_TOKEN__="%s";</script></html>' % TOKEN).encode())
        if self.command == "GET" and path == "/api/status":
            return self.send(200, {"auth_required": sc == "gate", "version": "fake"})
        if not self.authed():
            return self.send(401, {"detail": "Unauthorized"})
        if self.command == "GET" and path == "/api/config":
            return self.send(200, {"display": {"busy_input_mode": S["args"].busy_mode}})
        if not path.startswith(PFX):
            return self.send(404, {"detail": "nf"})
        p = path[len(PFX):]
        if self.command == "GET" and p == "/events":
            return self.sse()  # 락을 잡지 않는다(오래 열려 있다)
        with LOCK:
            return self.plugin(p, q, sc)

    def plugin(self, p, q, sc):
        cfg = S["cfg"]
        if self.command == "GET" and p == "/health":
            return self.send(200, {"plugin": "hejo_app"})
        if self.command == "GET" and p == "/agents":
            items = [{"profile": "other", "display_name": "o", "role": None}]
            if sc != "no-target":
                items.append({"profile": TARGET, "display_name": "t", "role": None})
            return self.send(200, {"items": items})
        m = re.match(r"^/agents/([^/]+)/config$", p)
        if m:
            prof = m.group(1)
            if self.command == "GET":
                return self.send(200, dict(profile=prof, model=cfg["model"], reasoning=cfg["reasoning"], approvals=cfg["approvals"],
                                           toolsets=cfg["toolsets"], skills=cfg["skills"]))
            body = self.body()
            self.log_write("/agents/%s/config" % prof)
            if prof == TARGET and self.apply_put(body, sc) is False:
                return self.err(400, "invalid_value")
            return self.send(200, dict(profile=prof, model=cfg["model"], reasoning=cfg["reasoning"], approvals=cfg["approvals"],
                                       toolsets=cfg["toolsets"], skills=cfg["skills"]))
        m = re.match(r"^/agents/([^/]+)/(toolsets|skills)/([^/]+)$", p)
        if m and self.command == "PUT":
            prof, kind, name = m.groups()
            body = self.body()
            self.log_write("/agents/%s/%s/%s" % (prof, kind, name))
            if sc == "slow-toolset":
                time.sleep(3)
            for t in cfg[kind]:
                if t["name"] == name and prof == TARGET:
                    t["enabled"] = bool(body["enabled"])
                    dump_state()
                    return self.send(200, dict(t))
            return self.err(400, "invalid_value")
        # ---- steer 실측용
        if self.command == "GET" and p == "/projects":
            members = [{"profile": "other"}] + ([{"profile": TARGET}] if sc != "steer-no-project" else [])
            return self.send(200, {"items": [{"id": "proj1", "name": "p", "members": members}], "page": {"limit": 100, "before": None, "after": None, "bytes_capped": False}})
        m = re.match(r"^/projects/([^/]+)/topics$", p)
        if m and self.command == "POST":
            self.log_write(p)
            self.body()
            return self.send(201, {"id": "topic1", "project_id": m.group(1), "title": "t", "archived": False})
        m = re.match(r"^/topics/([^/]+)/messages$", p)
        if m and self.command == "GET":
            items = [pub(x) for x in sorted(S["messages"], key=lambda x: -x["seq"])]
            return self.send(200, {"items": items, "page": {"limit": 50, "before": None, "after": None, "bytes_capped": False}})
        if m and self.command == "POST":
            body = self.body()
            self.log_write(p)
            S["posts"].append({"mode": body.get("mode"), "to": body.get("to")})
            dump_state()
            tid = m.group(1)
            if len(S["posts"]) == 1:
                um = new_msg(author_kind="user", text=body.get("text", ""))
                emit("message.created", {"topic_id": tid, "message": pub(um), "deliveries": []})
                threading.Thread(target=timeline, args=(tid, body.get("text")), daemon=True).start()
                return self.send(201, {"message": pub(um), "deliveries": [{"id": "dlvA", "state": "queued", "reply_message_id": None}], "recipient_rule": "mention"})
            um = new_msg(author_kind="user", text=body.get("text", ""))
            mk = re.search(r"HJ[0-9A-F]{4}", body.get("text", ""))
            S["marker"] = mk.group(0) if mk else ""
            a_reply = S.get("a_reply")
            if sc == "steer-queued-separate":
                dl = {"id": "dlvB", "state": "queued", "reply_message_id": None}
            elif a_reply is not None and a_reply["state"] == "streaming":
                dl = {"id": "dlvB", "state": "running", "reply_message_id": a_reply["id"]}
            else:
                dl = {"id": "dlvB", "state": "queued", "reply_message_id": None}
            S["b_posted"].set()
            return self.send(201, {"message": pub(um), "deliveries": [dl], "recipient_rule": "mention"})
        m = re.match(r"^/topics/([^/]+)/archive$", p)
        if m and self.command == "POST":
            self.log_write(p)
            S["archived"].append(m.group(1))
            dump_state()
            return self.send(200, {"id": m.group(1), "archived": True})
        m = re.match(r"^/topics/([^/]+)/interrupt$", p)
        if m and self.command == "POST":
            self.log_write(p)
            S["interrupts"] += 1
            return self.send(200, {"interrupted": []})
        if self.command == "GET" and p == "/events":
            return self.sse()
        return self.err(404, "not_found")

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
            return self.send(200, {"plugin": "hejo_app", "version": "fake", "contract_version": "1", "schema_version": 3, "db_epoch": "e0"})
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

    def apply_put(self, body, sc):
        cfg = S["cfg"]
        if sc == "leak":
            home = S["args"].home
            with open(os.path.join(home, "profiles", "other", "config.yaml"), "a") as f:
                f.write("# touched\n")
        if "reasoning" in body:
            v = body["reasoning"]
            if v is None and sc == "no-null":
                return False  # 추론 null(되돌리기)을 받지 않는 플러그인
            cfg["reasoning"] = v
        ap = body.get("approvals")
        if ap:
            if sc == "norestore" and "mode" in ap and "timeout" in ap:
                return True  # 복원 쓰기를 조용히 무시한다
            cfg["approvals"].update(ap)
        dump_state()
        return True

    def sse(self):
        q = queue.Queue()
        with LOCK:
            S["subscribers"].append(q)
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Cache-Control", "no-cache")
        self.send_header("Connection", "close")
        self.end_headers()
        try:
            self.wfile.write(b"retry: 3000\n\n")
            self.wfile.flush()
            while True:
                try:
                    ev, data = q.get(timeout=0.5)
                except queue.Empty:
                    self.wfile.write(b": keepalive\n\n")
                    self.wfile.flush()
                    continue
                self.wfile.write(("event: %s\ndata: %s\n\n" % (ev, json.dumps(data))).encode())
                self.wfile.flush()
        except (BrokenPipeError, ConnectionResetError, OSError):
            pass
        finally:
            with LOCK:
                if q in S["subscribers"]:
                    S["subscribers"].remove(q)
            self.close_connection = True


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
