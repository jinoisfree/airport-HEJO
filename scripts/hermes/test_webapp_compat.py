"""실제 Hermes 없이 웹앱 호환 검사기의 판정만 시험한다. 대역은 규칙을 지키는 서버이고, 시험마다 규칙 하나를 어긴다."""
import io
import json
import subprocess
import sys
import tempfile
import threading
import unittest
from contextlib import redirect_stdout
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlsplit

sys.path.insert(0, str(Path(__file__).resolve().parent))
import compat_webapp
from check_compat import Report

PASSWORD = "fixture-password"
TOKEN = "fixture-session-value"
API = "/api/plugins/hejo_app"
WEBAPP = "/dashboard-plugins/hejo_app/webapp"
FILES = {
    WEBAPP + "/index.html": ("text/html; charset=utf-8", b'<script type="module" src="./js/main.js"></script>'),
    WEBAPP + "/js/main.js": ("application/javascript", b"export {}"),
    WEBAPP + "/css/base.css": ("text/css; charset=utf-8", b":root{}"),
    WEBAPP + "/manifest.json": ("application/json", b"{}"),
    WEBAPP + "/icons/icon-180.png": ("image/png", b"\x89PNG"),
    WEBAPP + "/sw.js": ("application/javascript", b"self"),
    WEBAPP + "/js/voice/hermes/voice-live.js": ("application/javascript", b"export {}"),
    WEBAPP + "/office/phone.webp": ("image/webp", b"RIFF"),
    WEBAPP + "/office/phone.json": ("application/json", b"{}"),
    WEBAPP + "/office/daylight/sky.png": ("image/png", b"\x89PNG"),
}
ALL_ITEMS = [
    "웹앱 로그인 없이 첫 화면", "웹앱 로그인 없이 js/main.js", "웹앱 로그인 없이 css/base.css", "웹앱 로그인 없이 manifest.json",
    "웹앱 로그인 없이 icons/icon-180.png", "웹앱 로그인 없이 sw.js", "웹앱 로그인 없이 js/voice/hermes/voice-live.js",
    "웹앱 로그인 없이 office/phone.webp", "웹앱 로그인 없이 office/phone.json", "웹앱 로그인 없이 office/daylight/sky.png",
    "웹앱 서버 코드 비공개", "웹앱 로그인 없이 API 401", "웹앱 로그인 없이 이벤트 401", "웹앱 로그인 없이 알림 경로 401",
    "웹앱 비밀번호 로그인", "웹앱 로그인 next 유지", "웹앱 쿠키 HttpOnly·SameSite", "웹앱 로그인 뒤 API 200", "웹앱 로그인 뒤 알림 열쇠",
    "웹앱 같은 출처 쓰기 통과", "웹앱 same-site 쓰기 403", "웹앱 cross-site 쓰기 403",
    "웹앱 같은 출처 PUT 통과", "웹앱 same-site PUT 403", "웹앱 cross-site PUT 403",
    "웹앱 같은 출처 PATCH 통과", "웹앱 same-site PATCH 403", "웹앱 cross-site PATCH 403",
    "웹앱 같은 출처 DELETE 통과", "웹앱 same-site DELETE 403", "웹앱 cross-site DELETE 403",
    "웹앱 DELETE 본문 전달", "웹앱 이벤트 첫 바이트", "웹앱 로그아웃 뒤 401",
]
PUSH_ROUTES = (("GET", "/push"), ("PUT", "/push/subscription"), ("DELETE", "/push/subscription"), ("POST", "/push/presence"), ("POST", "/push/test"))


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    @property
    def broken(self):
        return self.server.broken

    def reply(self, status, body, kind="application/json", headers=()):
        data = body if isinstance(body, bytes) else json.dumps(body).encode()
        self.send_response(status)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(data)))
        for name, value in headers:
            self.send_header(name, value)
        self.end_headers()
        self.wfile.write(data)

    def signed_in(self):
        return f"hermes_session_at_fixture={TOKEN}" in (self.headers.get("Cookie") or "")

    def refused(self):
        """공유 게이트웨이 규칙: 쿠키를 실은 쓰기는 자기 Origin과 same-origin 판정이 모두 필요하다."""
        site = self.headers.get("Sec-Fetch-Site")
        own = self.headers.get("Origin") == f"http://127.0.0.1:{self.server.server_port}"
        return self.signed_in() and not (own and site == "same-origin") and self.broken != f"{site} {self.command} 허용"

    def allowed(self):
        return self.signed_in() or self.broken == f"로그인 없이 {self.command} {self.path.removeprefix(API)}"

    def do_GET(self):
        url = urlsplit(self.path)
        if url.path in FILES and not (self.broken == "하위 폴더 없음" and url.path.count("/") > WEBAPP.count("/") + 2):
            kind, body = FILES[url.path]
            if self.broken == "스크립트 종류" and url.path.endswith(".js"):
                kind = "text/plain"
            if self.broken == "그림 종류" and url.path.endswith(".webp"):
                kind = "application/octet-stream"
            if self.broken == "다른 첫 화면" and url.path.endswith(".html"):
                body = b"<title>Hermes</title>"
            cache = [] if self.broken == "no-store 없음" else [("Cache-Control", "no-store, no-cache")]
            return self.reply(200, body, kind, cache)
        if url.path.startswith("/dashboard-plugins/"):
            return self.reply(200 if self.broken == "서버 코드 노출" else 404, {"detail": "File not found"})
        if url.path == "/login":
            target = parse_qs(url.query).get("next", [""])[0]
            shown = "" if self.broken == "화면이 next 버림" else target
            return self.reply(200, f'<input name="next" value="{shown}">'.encode(), "text/html")
        if not self.allowed() and self.broken != "로그인 없이 허용":
            return self.reply(401, {"error": "unauthenticated"})
        if url.path == API + "/projects":
            return self.reply(200, {"items": []})
        if url.path == API + "/push" and self.broken != "알림 경로 없음":
            value = None if self.broken == "알림 사용 불가" else "fixture-key"
            return self.reply(200, {"public_key": value, "gate": value})
        if url.path == API + "/events":
            self.send_response(200)
            self.send_header("Content-Type", "application/json" if self.broken == "스트림 종류" else "text/event-stream")
            self.end_headers()
            if self.broken != "스트림 무응답":
                self.wfile.write(b"retry: 3000\n\n")
            self.server.stopping.wait(10)
            return None
        return self.reply(404, {"detail": "Not Found"})

    def do_POST(self):
        raw = self.rfile.read(int(self.headers.get("Content-Length") or 0))
        body = json.loads(raw) if raw else {}
        attributes = {"HttpOnly 없음": "Path=/; SameSite=lax", "SameSite 없음": "Path=/; HttpOnly"}.get(
            self.broken, "Path=/; HttpOnly; SameSite=lax")
        if self.path == "/auth/password-login":
            if body.get("password") != PASSWORD:
                return self.reply(401, {"detail": "Invalid credentials"})
            target = "/" if self.broken == "응답이 next 버림" else body.get("next")
            return self.reply(200, {"ok": True, "next": target},
                              headers=[("Set-Cookie", f"hermes_session_at_fixture={TOKEN}; Max-Age=600; {attributes}")])
        if self.refused() or (self.broken == f"같은 출처 {self.command} 거절" and self.signed_in() and self.path.startswith(API)):
            return self.reply(403, {"detail": "other page"})
        if self.path == "/auth/logout":
            cleared = [] if self.broken == "쿠키 안 지움" else [("Set-Cookie", 'hermes_session_at_fixture=""; Max-Age=0; Path=/')]
            return self.reply(302, b"", "text/html", [("Location", "/login"), *cleared])
        if not self.allowed():
            return self.reply(401, {"error": "unauthenticated"})
        if self.command == "DELETE" and self.path == API + "/push/subscription":
            if self.broken == "DELETE 본문 버림" or "endpoint" not in body:
                return self.reply(400, {"error": {"code": "invalid_request", "message": "-"}})
            return self.reply(200, {"removed": 0})
        missing = "pending_not_found" if self.command == "POST" else "topic_not_found"
        return self.reply(404, {"error": {"code": missing, "message": "-"}})

    do_PUT = do_PATCH = do_DELETE = do_POST


class WebappCompatTests(unittest.TestCase):
    def serve(self, broken=""):
        server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        server.daemon_threads = True
        server.broken = broken
        server.stopping = threading.Event()
        threading.Thread(target=server.serve_forever, kwargs={"poll_interval": 0.02}, daemon=True).start()
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)
        self.addCleanup(server.stopping.set)
        return f"http://127.0.0.1:{server.server_port}"

    def failures(self, broken="", password=PASSWORD):
        report, output = Report(), io.StringIO()
        checks = compat_webapp.Checks(self.serve(broken), "hejo", password, stream_timeout=1.0)
        with redirect_stdout(output):
            compat_webapp.run(checks, report)
        self.assertEqual([name for _, name, _ in report.items], ALL_ITEMS)
        self.assertNotIn(TOKEN, output.getvalue())
        self.assertNotIn(PASSWORD, output.getvalue())
        return [name for ok, name, _ in report.items if not ok]

    def test_correct_server_passes_every_item(self):
        self.assertEqual(self.failures(), [])

    def test_each_broken_rule_fails_only_its_item(self):
        writes = [(method, "쓰기" if method == "POST" else method) for method in ("POST", "PUT", "PATCH", "DELETE")]
        for broken, expected in (
            ("no-store 없음", ["웹앱 로그인 없이 첫 화면"]),
            ("다른 첫 화면", ["웹앱 로그인 없이 첫 화면"]),
            ("스크립트 종류", ["웹앱 로그인 없이 js/main.js", "웹앱 로그인 없이 sw.js", "웹앱 로그인 없이 js/voice/hermes/voice-live.js"]),
            ("그림 종류", ["웹앱 로그인 없이 office/phone.webp"]),
            ("하위 폴더 없음", ["웹앱 로그인 없이 js/voice/hermes/voice-live.js", "웹앱 로그인 없이 office/daylight/sky.png"]),
            ("서버 코드 노출", ["웹앱 서버 코드 비공개"]),
            ("로그인 없이 허용", ["웹앱 로그인 없이 API 401", "웹앱 로그인 없이 이벤트 401", "웹앱 로그인 없이 알림 경로 401", "웹앱 로그아웃 뒤 401"]),
            *((f"로그인 없이 {method} {path}", ["웹앱 로그인 없이 알림 경로 401"]) for method, path in PUSH_ROUTES),
            ("알림 경로 없음", ["웹앱 로그인 뒤 알림 열쇠"]),
            ("알림 사용 불가", ["웹앱 로그인 뒤 알림 열쇠"]),
            ("화면이 next 버림", ["웹앱 로그인 next 유지"]),
            ("응답이 next 버림", ["웹앱 로그인 next 유지"]),
            ("HttpOnly 없음", ["웹앱 쿠키 HttpOnly·SameSite"]),
            ("SameSite 없음", ["웹앱 쿠키 HttpOnly·SameSite"]),
            *((f"{site} {method} 허용", [f"웹앱 {site} {label} 403"]) for method, label in writes for site in ("same-site", "cross-site")),
            *((f"같은 출처 {method} 거절", [f"웹앱 같은 출처 {label} 통과"]) for method, label in writes if method != "DELETE"),
            ("같은 출처 DELETE 거절", ["웹앱 같은 출처 DELETE 통과", "웹앱 DELETE 본문 전달"]),
            ("DELETE 본문 버림", ["웹앱 DELETE 본문 전달"]),
            ("스트림 종류", ["웹앱 이벤트 첫 바이트"]),
            ("스트림 무응답", ["웹앱 이벤트 첫 바이트"]),
            ("쿠키 안 지움", ["웹앱 로그아웃 뒤 401"]),
        ):
            with self.subTest(broken):
                self.assertEqual(self.failures(broken), expected)

    def test_failed_login_never_passes_items_that_need_it(self):
        self.assertEqual(self.failures(password="wrong"), ALL_ITEMS[ALL_ITEMS.index("웹앱 비밀번호 로그인"):])

    def cli(self, base):
        with tempfile.TemporaryDirectory() as directory:
            password = Path(directory) / "pw"
            password.write_text(PASSWORD)
            return subprocess.run(
                [sys.executable, "-I", compat_webapp.__file__, "--base", base, "--username", "hejo", "--password-file", str(password)],
                capture_output=True, text=True, timeout=60)

    def test_command_line_exit_codes(self):
        good = self.cli(self.serve())
        self.assertEqual((good.returncode, good.stdout.splitlines()[-1]), (0, "SUMMARY 34 passed, 0 failed"))
        bad = self.cli(self.serve("no-store 없음"))
        self.assertEqual(bad.returncode, 1)
        self.assertIn("FAIL 웹앱 로그인 없이 첫 화면: Cache-Control에 no-store 없음", bad.stdout.splitlines())
        self.assertEqual(self.cli("http://example.com:80").returncode, 2)


if __name__ == "__main__":
    unittest.main()
