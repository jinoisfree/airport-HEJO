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
}
ALL_ITEMS = [
    "웹앱 로그인 없이 첫 화면", "웹앱 로그인 없이 js/main.js", "웹앱 로그인 없이 css/base.css", "웹앱 로그인 없이 manifest.json",
    "웹앱 로그인 없이 icons/icon-180.png", "웹앱 서버 코드 비공개", "웹앱 로그인 없이 API 401", "웹앱 로그인 없이 이벤트 401",
    "웹앱 비밀번호 로그인", "웹앱 로그인 next 유지", "웹앱 쿠키 HttpOnly·SameSite", "웹앱 로그인 뒤 API 200", "웹앱 같은 출처 쓰기 통과",
    "웹앱 same-site 쓰기 403", "웹앱 cross-site 쓰기 403", "웹앱 이벤트 첫 바이트", "웹앱 로그아웃 뒤 401",
]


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
        return self.signed_in() and not (own and site == "same-origin") and self.broken != f"{site} 허용"

    def do_GET(self):
        url = urlsplit(self.path)
        if url.path in FILES:
            kind, body = FILES[url.path]
            if self.broken == "스크립트 종류" and url.path.endswith(".js"):
                kind = "text/plain"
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
        if not self.signed_in() and self.broken != "로그인 없이 허용":
            return self.reply(401, {"error": "unauthenticated"})
        if url.path == API + "/projects":
            return self.reply(200, {"items": []})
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
        if self.refused() or (self.broken == "같은 출처 거절" and self.path.startswith(API)):
            return self.reply(403, {"detail": "other page"})
        if self.path == "/auth/logout":
            cleared = [] if self.broken == "쿠키 안 지움" else [("Set-Cookie", 'hermes_session_at_fixture=""; Max-Age=0; Path=/')]
            return self.reply(302, b"", "text/html", [("Location", "/login"), *cleared])
        if not self.signed_in():
            return self.reply(401, {"error": "unauthenticated"})
        return self.reply(404, {"error": {"code": "pending_not_found", "message": "-"}})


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
        for broken, expected in (
            ("no-store 없음", ["웹앱 로그인 없이 첫 화면"]),
            ("다른 첫 화면", ["웹앱 로그인 없이 첫 화면"]),
            ("스크립트 종류", ["웹앱 로그인 없이 js/main.js"]),
            ("서버 코드 노출", ["웹앱 서버 코드 비공개"]),
            ("로그인 없이 허용", ["웹앱 로그인 없이 API 401", "웹앱 로그인 없이 이벤트 401", "웹앱 로그아웃 뒤 401"]),
            ("화면이 next 버림", ["웹앱 로그인 next 유지"]),
            ("응답이 next 버림", ["웹앱 로그인 next 유지"]),
            ("HttpOnly 없음", ["웹앱 쿠키 HttpOnly·SameSite"]),
            ("SameSite 없음", ["웹앱 쿠키 HttpOnly·SameSite"]),
            ("같은 출처 거절", ["웹앱 같은 출처 쓰기 통과"]),
            ("same-site 허용", ["웹앱 same-site 쓰기 403"]),
            ("cross-site 허용", ["웹앱 cross-site 쓰기 403"]),
            ("스트림 종류", ["웹앱 이벤트 첫 바이트"]),
            ("스트림 무응답", ["웹앱 이벤트 첫 바이트"]),
            ("쿠키 안 지움", ["웹앱 로그아웃 뒤 401"]),
        ):
            with self.subTest(broken):
                self.assertEqual(self.failures(broken), expected)

    def test_failed_login_never_passes_items_that_need_it(self):
        self.assertEqual(self.failures(password="wrong"), ALL_ITEMS[8:])

    def cli(self, base):
        with tempfile.TemporaryDirectory() as directory:
            password = Path(directory) / "pw"
            password.write_text(PASSWORD)
            return subprocess.run(
                [sys.executable, "-I", compat_webapp.__file__, "--base", base, "--username", "hejo", "--password-file", str(password)],
                capture_output=True, text=True, timeout=60)

    def test_command_line_exit_codes(self):
        good = self.cli(self.serve())
        self.assertEqual((good.returncode, good.stdout.splitlines()[-1]), (0, "SUMMARY 17 passed, 0 failed"))
        bad = self.cli(self.serve("no-store 없음"))
        self.assertEqual(bad.returncode, 1)
        self.assertIn("FAIL 웹앱 로그인 없이 첫 화면: Cache-Control에 no-store 없음", bad.stdout.splitlines())
        self.assertEqual(self.cli("http://example.com:80").returncode, 2)


if __name__ == "__main__":
    unittest.main()
