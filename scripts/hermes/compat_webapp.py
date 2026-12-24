"""웹앱(아이폰 채팅)이 기대는 실제 Hermes의 로그인 게이트·정적 파일·스트림 규칙 검사(표준 라이브러리만). `check-compat.sh`가 부른다.

    python3 -I compat_webapp.py --base http://127.0.0.1:<포트> --username <이름> --password-file <파일>

브라우저가 붙이는 Origin·Sec-Fetch-Site를 그대로 흉내 낸다. 공유 게이트웨이(webapp 표면)는 쿠키를 실은 쓰기에 자기 Origin까지
요구하고 dashboard 표면은 Sec-Fetch-Site만 본다. 두 헤더를 늘 짝 맞춰 보내므로 어느 표면에서도 기대값이 같다.

출력은 항목마다 `PASS|FAIL <항목>: <이유>` 한 줄이다. 비밀번호·쿠키 값·응답 본문은 출력하지 않는다. 하나라도 실패하면 종료 1.
"""

from __future__ import annotations

import argparse
import http.client
import json
import sys
import time
import urllib.parse
from pathlib import Path
from typing import Any, Callable, NamedTuple

sys.path.insert(0, str(Path(__file__).resolve().parent))  # -I 실행에서도 같은 폴더의 도우미를 쓴다
from check_compat import PLUGIN_PREFIX, Report

ASSETS = "/dashboard-plugins/hejo_app"
INDEX = ASSETS + "/webapp/index.html"
SCRIPT_TYPES = ("application/javascript", "text/javascript")
STATIC_FILES = (
    ("js/main.js", SCRIPT_TYPES),
    ("css/base.css", ("text/css",)),
    ("manifest.json", ("application/json", "application/manifest+json")),
    ("icons/icon-180.png", ("image/png",)),
    # 자바스크립트 형식이 아니면 브라우저가 서비스 워커로 등록하지 않는다.
    ("sw.js", SCRIPT_TYPES),
    # 여러 단계 아래 폴더의 파일도 같은 규칙으로 나가야 한다.
    ("js/voice/hermes/voice-live.js", SCRIPT_TYPES),
    ("office/phone.webp", ("image/webp",)),
    ("office/phone.json", ("application/json",)),
    ("office/daylight/sky.png", ("image/png",)),
)
# dashboard 폴더 안의 서버 코드와, 폴더 밖으로 나가려는 경로
PRIVATE_FILES = ("/plugin_api.py", "/webapp/../plugin_api.py", "/..%2Fhejo_app%2Fapi.py", "/..%2Fplugin.yaml")
MISSING_TOPIC = "/topics/topic_compat_missing"


class Write(NamedTuple):
    method: str
    path: str
    body: Any
    code: str  # 게이트를 지나면 플러그인이 404와 함께 주는 오류 코드


# 웹앱이 쓰는 방법마다 하나. 없는 대기와 주제에 보내므로 아무것도 기록되지 않는다.
WRITES = (
    Write("POST", "/pending/pnd_compat_missing/respond", {"choice": "deny"}, "pending_not_found"),
    Write("PUT", MISSING_TOPIC + "/agents/default/settings", {"reasoning": "high"}, "topic_not_found"),
    Write("PATCH", MISSING_TOPIC, {"title": "호환 검사"}, "topic_not_found"),
    Write("DELETE", MISSING_TOPIC, None, "topic_not_found"),
)
# 아이폰 알림 경로(계약 6절). 없는 등록을 가리키므로 게이트가 새더라도 바뀌거나 밖으로 나가는 것이 없다.
MISSING_DEVICE = "https://web.push.apple.com/compat-missing"
PUSH_ROUTES = (
    ("GET", "/push", None),
    ("PUT", "/push/subscription", {"id": "compat-missing", "rev": 1, "kinds": []}),
    ("DELETE", "/push/subscription", {"endpoint": MISSING_DEVICE}),
    ("POST", "/push/presence", {"endpoint": MISSING_DEVICE, "visible": True}),
    ("POST", "/push/test", {"id": "compat-missing"}),
)
SESSION_COOKIE = "hermes_session_at"


class Failure(Exception):
    """항목 실패. 메시지는 그대로 출력되므로 상태 코드와 고정 문구만 담는다."""


class Reply(NamedTuple):
    status: int
    headers: http.client.HTTPMessage
    body: bytes

    @property
    def media_type(self) -> str:
        return (self.headers.get("Content-Type") or "").split(";")[0].strip().lower()

    def json(self) -> Any:
        try:
            return json.loads(self.body)
        except ValueError:
            return None


class Cookie(NamedTuple):
    name: str
    value: str
    attrs: dict[str, str]

    @property
    def deleted(self) -> bool:
        return not self.value or self.attrs.get("max-age") == "0"


def expect(ok: bool, reason: str) -> None:
    if not ok:
        raise Failure(reason)


def set_cookies(reply: Reply) -> list[Cookie]:
    cookies = []
    for line in reply.headers.get_all("Set-Cookie") or []:
        pair, *rest = line.split(";")
        name, _, value = pair.partition("=")
        attrs = {key.strip().lower(): val.strip() for key, _, val in (part.partition("=") for part in rest)}
        cookies.append(Cookie(name.strip(), value.strip().strip('"'), attrs))
    return cookies


def error_code(reply: Reply) -> Any:
    body = reply.json()
    error = body.get("error") if isinstance(body, dict) else None
    return error.get("code") if isinstance(error, dict) else None


class Browser:
    """쿠키를 기억하고 자동 이동을 하지 않는 요청 도구."""

    def __init__(self, base: str, timeout: float = 30.0) -> None:
        self.origin = base.rstrip("/")
        self.netloc = urllib.parse.urlsplit(self.origin).netloc
        self.timeout = timeout
        self.jar: dict[str, str] = {}

    def _open(self, method: str, path: str, *, body: Any = None, cookies: bool = True, site: str = "same-origin",
              origin: str | None = None, timeout: float | None = None) -> tuple[http.client.HTTPConnection, Any, http.client.HTTPResponse]:
        headers = {"Accept": "*/*", "Sec-Fetch-Site": site}
        if method != "GET":
            headers["Origin"] = origin or self.origin
        if cookies and self.jar:
            headers["Cookie"] = "; ".join(f"{name}={value}" for name, value in self.jar.items())
        data = None
        if body is not None:
            data = json.dumps(body).encode()
            headers["Content-Type"] = "application/json"
        connection = http.client.HTTPConnection(self.netloc, timeout=timeout or self.timeout)
        try:
            connection.request(method, path, body=data, headers=headers)
            sock = connection.sock  # 응답이 연결을 닫는 방식이면 connection.sock이 비므로 먼저 잡는다
            return connection, sock, connection.getresponse()
        except BaseException:
            connection.close()
            raise

    def request(self, method: str, path: str, **options: Any) -> Reply:
        connection, _, response = self._open(method, path, **options)
        try:
            reply = Reply(response.status, response.headers, response.read())
        finally:
            response.close()
            connection.close()
        if options.get("cookies", True):
            for cookie in set_cookies(reply):
                if cookie.deleted:
                    self.jar.pop(cookie.name, None)
                else:
                    self.jar[cookie.name] = cookie.value
        return reply

    def first_byte(self, path: str, limit: float) -> tuple[int, str, bool]:
        """(상태, 종류, 첫 바이트 수신 여부). 헤더와 첫 바이트를 합쳐 `limit`초까지만 기다린다."""
        end = time.monotonic() + limit
        connection, sock, response = self._open("GET", path, timeout=limit)
        try:
            kind = Reply(response.status, response.headers, b"").media_type
            if response.status != 200:
                return response.status, kind, False
            sock.settimeout(max(0.1, end - time.monotonic()))
            try:
                return response.status, kind, bool(response.read(1))
            except TimeoutError:
                return response.status, kind, False
        finally:
            response.close()
            connection.close()

    def signed_in(self) -> bool:
        return any(SESSION_COOKIE in name for name in self.jar)


class Checks:
    def __init__(self, base: str, username: str, password: str, stream_timeout: float = 20.0) -> None:
        self.browser = Browser(base)
        self.credentials = {"provider": "basic", "username": username, "password": password}
        self.stream_timeout = stream_timeout
        self.login_reply: Reply | None = None

    # -- 로그인 전 --
    def index(self) -> None:
        reply = self.browser.request("GET", INDEX, cookies=False)
        expect(reply.status == 200, f"HTTP {reply.status}")
        expect(reply.media_type == "text/html", "Content-Type이 text/html이 아님")
        expect("no-store" in (reply.headers.get("Cache-Control") or "").lower(), "Cache-Control에 no-store 없음")
        # Hermes 자체 화면도 200 text/html이라 우리 파일인지 따로 본다.
        expect(b"js/main.js" in reply.body, "웹앱 첫 화면이 아닌 문서")

    def static_file(self, name: str, kinds: tuple[str, ...]) -> None:
        reply = self.browser.request("GET", f"{ASSETS}/webapp/{name}", cookies=False)
        expect(reply.status == 200, f"HTTP {reply.status}")
        expect(reply.media_type in kinds, f"Content-Type이 {kinds[0]}이 아님")

    def private_files(self) -> None:
        for path in PRIVATE_FILES:
            status = self.browser.request("GET", ASSETS + path, cookies=False).status
            expect(status in (403, 404), f"{path} HTTP {status}")

    def api_needs_login(self) -> None:
        reply = self.browser.request("GET", PLUGIN_PREFIX + "/projects", cookies=False)
        expect(reply.status == 401, f"HTTP {reply.status}")
        expect(reply.media_type == "application/json" and isinstance(reply.json(), dict), "JSON 본문이 아님")

    def events_need_login(self) -> None:
        status, _, _ = Browser(self.browser.origin).first_byte(PLUGIN_PREFIX + "/events", self.stream_timeout)
        expect(status == 401, f"HTTP {status}")

    def push_needs_login(self) -> None:
        for method, path, body in PUSH_ROUTES:
            status = self.browser.request(method, PLUGIN_PREFIX + path, body=body, cookies=False).status
            expect(status == 401, f"{method} {path} HTTP {status}")

    # -- 로그인 --
    def login(self) -> None:
        reply = self.browser.request("POST", "/auth/password-login", body={**self.credentials, "next": INDEX})
        self.login_reply = reply
        expect(reply.status == 200, f"HTTP {reply.status}")
        expect(self.browser.signed_in(), "세션 쿠키 없음")

    def _logged_in(self) -> Reply:
        expect(self.login_reply is not None and self.browser.signed_in(), "로그인하지 못해 확인하지 못함")
        assert self.login_reply is not None
        return self.login_reply

    def next_kept(self) -> None:
        page = self.browser.request("GET", "/login?" + urllib.parse.urlencode({"next": INDEX}), cookies=False)
        expect(page.status == 200, f"로그인 화면 HTTP {page.status}")
        expect(INDEX.encode() in page.body, "로그인 화면이 next를 버림")
        body = self._logged_in().json()
        expect(isinstance(body, dict) and body.get("next") == INDEX, "로그인 응답의 next가 다름")

    def cookie_attributes(self) -> None:
        for cookie in set_cookies(self._logged_in()):
            if cookie.deleted:
                continue
            expect("httponly" in cookie.attrs, "HttpOnly 없음")
            expect(cookie.attrs.get("samesite", "").lower() in ("lax", "strict"), "SameSite가 Lax·Strict가 아님")

    # -- 로그인 뒤 --
    def api_after_login(self) -> None:
        self._logged_in()
        reply = self.browser.request("GET", PLUGIN_PREFIX + "/projects")
        expect(reply.status == 200, f"HTTP {reply.status}")
        body = reply.json()
        expect(isinstance(body, dict) and isinstance(body.get("items"), list), "프로젝트 목록 모양이 아님")

    def push_after_login(self) -> None:
        """게이트는 없는 경로에도 401을 준다. 로그인 뒤의 답까지 봐야 경로가 실제로 있는 것을 안다."""
        self._logged_in()
        reply = self.browser.request("GET", PLUGIN_PREFIX + "/push")
        expect(reply.status == 200, f"HTTP {reply.status}")
        body = reply.json()
        expect(isinstance(body, dict) and body.keys() == {"public_key", "gate"}, "응답 모양이 아님")
        expect(all(isinstance(value, str) and value for value in body.values()), "서버에서 알림을 쓸 수 없음")

    def delete_with_body(self) -> None:
        """알림 끄기는 DELETE의 본문으로 대상을 알린다. 없는 주소라 지워지는 것은 없다."""
        self._logged_in()
        reply = self.browser.request("DELETE", PLUGIN_PREFIX + "/push/subscription", body={"endpoint": MISSING_DEVICE})
        expect(reply.status == 200, f"HTTP {reply.status}")
        expect(reply.json() == {"removed": 0}, "응답이 {removed: 0}이 아님")

    def write_same_origin(self, write: Write) -> None:
        self._logged_in()
        reply = self.browser.request(write.method, PLUGIN_PREFIX + write.path, body=write.body)
        expect(reply.status == 404 and error_code(reply) == write.code,
               f"플러그인의 404 {write.code}가 아님(HTTP {reply.status})")

    def write_other_page(self, write: Write, site: str, origin: str) -> None:
        self._logged_in()
        reply = self.browser.request(write.method, PLUGIN_PREFIX + write.path, body=write.body, site=site, origin=origin)
        expect(reply.status == 403, f"HTTP {reply.status}")
        expect(error_code(reply) is None, "게이트가 아니라 플러그인이 답함")

    def events_first_byte(self) -> None:
        self._logged_in()
        status, kind, received = self.browser.first_byte(PLUGIN_PREFIX + "/events", self.stream_timeout)
        expect(status == 200, f"HTTP {status}")
        expect(kind == "text/event-stream", "Content-Type이 text/event-stream이 아님")
        expect(received, f"{self.stream_timeout:g}초 안에 첫 바이트 없음")

    def logout(self) -> None:
        self._logged_in()
        reply = self.browser.request("POST", "/auth/logout")
        expect(200 <= reply.status < 400, f"HTTP {reply.status}")
        expect(not self.browser.signed_in(), "세션 쿠키를 지우지 않음")
        status = self.browser.request("GET", PLUGIN_PREFIX + "/projects").status
        expect(status == 401, f"로그아웃 뒤 HTTP {status}")

    def write_items(self, write: Write) -> list[tuple[str, Callable[[], None]]]:
        label = "쓰기" if write.method == "POST" else write.method
        sibling = "http://127.0.0.1:1"  # 같은 사이트의 다른 포트
        return [
            (f"같은 출처 {label} 통과", lambda: self.write_same_origin(write)),
            (f"same-site {label} 403", lambda: self.write_other_page(write, "same-site", sibling)),
            (f"cross-site {label} 403", lambda: self.write_other_page(write, "cross-site", "https://example.com")),
        ]

    def items(self) -> list[tuple[str, Callable[[], None]]]:
        return [
            ("로그인 없이 첫 화면", self.index),
            *((f"로그인 없이 {name}", lambda name=name, kinds=kinds: self.static_file(name, kinds)) for name, kinds in STATIC_FILES),
            ("서버 코드 비공개", self.private_files),
            ("로그인 없이 API 401", self.api_needs_login),
            ("로그인 없이 이벤트 401", self.events_need_login),
            ("로그인 없이 알림 경로 401", self.push_needs_login),
            ("비밀번호 로그인", self.login),
            ("로그인 next 유지", self.next_kept),
            ("쿠키 HttpOnly·SameSite", self.cookie_attributes),
            ("로그인 뒤 API 200", self.api_after_login),
            ("로그인 뒤 알림 열쇠", self.push_after_login),
            *(item for write in WRITES for item in self.write_items(write)),
            ("DELETE 본문 전달", self.delete_with_body),
            ("이벤트 첫 바이트", self.events_first_byte),
            ("로그아웃 뒤 401", self.logout),
        ]


def run(checks: Checks, report: Report) -> None:
    for name, check in checks.items():
        reason = ""
        try:
            check()
        except Failure as exc:
            reason = str(exc)
        except TimeoutError:
            reason = "응답 시간 초과"
        except Exception as exc:  # 예외 메시지에는 경로나 응답이 섞일 수 있어 종류만 남긴다
            reason = f"검사 중단({type(exc).__name__})"
        report.add(not reason, f"웹앱 {name}", reason)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--base", required=True)
    parser.add_argument("--username", required=True)
    parser.add_argument("--password-file", required=True, type=Path)
    args = parser.parse_args(argv)
    if not args.base.startswith(("http://127.0.0.1:", "http://localhost:")):
        parser.error("대상은 루프백만 허용한다")
    report = Report()
    try:
        password = args.password_file.read_text(encoding="utf-8").strip()
    except OSError:
        report.add(False, "웹앱 검사 준비", "비밀번호 파일을 읽지 못함")
    else:
        run(Checks(args.base, args.username, password), report)
    print(f"SUMMARY {len(report.items) - report.failed()} passed, {report.failed()} failed", flush=True)
    return 1 if report.failed() else 0


if __name__ == "__main__":
    sys.exit(main())
