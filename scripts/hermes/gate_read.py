"""gate-read.sh 의 본체(표준 라이브러리만). 직접 부르지 않고 gate-read.sh 를 쓴다.

  gate_read.py check --method M --path P --base-url U      허용 목록 판정만(네트워크 없음). 통과하면 전체 경로를 출력
  gate_read.py read  --method M --path P --base-url U --cookie-dir D --username N [--provider NAME]
                                                           비밀번호는 표준 입력 첫 줄로만 받는다

규칙
- 요청은 루프백(127.0.0.1·localhost)의 http 대상에만 보낸다. 프록시 환경 변수를 쓰지 않고 리다이렉트를 따라가지 않는다.
- 보내는 요청은 GET /api/status, GET /api/auth/providers, POST /auth/password-login(로그인 1회), 그리고 허용 목록의 GET 하나뿐이다.
  다시 시도하지 않는다. 로그아웃 등 다른 쓰기 요청은 보내지 않는다.
- 비밀번호·쿠키 값·Set-Cookie 머리·로그인 응답 본문은 어떤 출력에도 쓰지 않는다. 쿠키는 --cookie-dir(권한 700) 안 파일(권한 600)에만 둔다.

종료 코드: 0 성공, 2 사용법·허용 목록 거절·입력 오류, 3 게이트 꺼짐(auth_required 거짓), 4 로그인 401, 5 로그인 429,
          6 연결 실패·예상 밖 응답, 7 대상 GET 이 200 이 아님, 8 로그인 뒤에도 세션이 거부됨(401)
"""
import http.cookies
import json
import os
import re
import sys
import urllib.error
import urllib.parse
import urllib.request

PLUGIN_PREFIX = "/api/plugins/hejo_app"
TIMEOUT = 15
SESSION_COOKIE_RE = re.compile(r"^(__Host-|__Secure-)?hermes_session_[a-z]+$")
ID_RE = r"[A-Za-z0-9_-]{1,128}"
CURSOR_RE = re.compile(r"^[A-Za-z0-9_.~-]{1,512}$")

# 허용 목록: (경로 정규식, 허용 쿼리 {이름: 값 정규식})
ALLOW = [
    (re.compile(r"^/api/status$"), {}),
    (re.compile(r"^" + PLUGIN_PREFIX + r"/health$"), {}),
    (re.compile(r"^" + PLUGIN_PREFIX + r"/projects$"),
     {"limit": re.compile(r"^[0-9]{1,4}$"), "before": CURSOR_RE, "after": CURSOR_RE}),
    (re.compile(r"^" + PLUGIN_PREFIX + r"/projects/" + ID_RE + r"$"), {}),  # 고객 채널 상태는 이 응답의 customer_channel
    (re.compile(r"^" + PLUGIN_PREFIX + r"/summary$"), {"utc_offset_minutes": re.compile(r"^-?[0-9]{1,3}$")}),
]

EXIT_USAGE, EXIT_GATE_OFF, EXIT_LOGIN_401, EXIT_LOGIN_429, EXIT_CONN, EXIT_TARGET, EXIT_SESSION = 2, 3, 4, 5, 6, 7, 8


def fail(code, msg):
    print("오류: " + msg, file=sys.stderr, flush=True)
    raise SystemExit(code)


def normalize(method, raw_path):
    """허용 목록 판정. 통과하면 쿼리 포함 전체 경로, 아니면 종료 코드 2."""
    if method != "GET":
        fail(EXIT_USAGE, "허용하지 않는 메서드다(GET 만 허용). 요청을 보내지 않았다")
    if not raw_path or not raw_path.startswith("/") or any(c in raw_path for c in "#\\ \t\r\n%") or ".." in raw_path:
        fail(EXIT_USAGE, "허용하지 않는 경로 형식이다. 요청을 보내지 않았다")
    path, _, query = raw_path.partition("?")
    if path in ("/health", "/projects", "/summary") or path.startswith("/projects/"):
        path = PLUGIN_PREFIX + path
    for rx, qallow in ALLOW:
        if not rx.match(path):
            continue
        if query:
            try:
                pairs = urllib.parse.parse_qsl(query, keep_blank_values=True, strict_parsing=True)
            except ValueError:
                fail(EXIT_USAGE, "허용하지 않는 쿼리 형식이다. 요청을 보내지 않았다")
            seen = set()
            for k, v in pairs:
                if k not in qallow or k in seen or not qallow[k].match(v):
                    fail(EXIT_USAGE, "허용하지 않는 쿼리다. 요청을 보내지 않았다")
                seen.add(k)
            if "before" in seen and "after" in seen:
                fail(EXIT_USAGE, "before 와 after 는 함께 쓸 수 없다. 요청을 보내지 않았다")
            return path + "?" + urllib.parse.urlencode(pairs)
        return path
    fail(EXIT_USAGE, "허용 목록 밖의 경로다(허용: /api/status, 플러그인 /health·/projects·/projects/<id>·/summary). 요청을 보내지 않았다")


def check_base(base):
    u = urllib.parse.urlparse(base)
    if u.scheme != "http" or u.hostname not in ("127.0.0.1", "localhost") or u.path not in ("", "/") or u.query or u.username:
        fail(EXIT_USAGE, "대상은 http://127.0.0.1:<포트> 또는 http://localhost:<포트> 만 허용한다")
    try:
        u.port
    except ValueError:
        fail(EXIT_USAGE, "대상 포트가 올바르지 않다")
    return base.rstrip("/")


class _NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *a, **kw):
        return None


OPENER = urllib.request.build_opener(urllib.request.ProxyHandler({}), _NoRedirect())


def request(base, method, path, body=None, cookie=None):
    """(상태, 머리, 본문 바이트). 연결 실패는 종료 코드 6. 예외 글은 출력하지 않는다."""
    headers = {"Accept": "application/json"}
    data = None
    if body is not None:
        data = json.dumps(body).encode("utf-8")
        headers["Content-Type"] = "application/json"
    if cookie:
        headers["Cookie"] = cookie
    req = urllib.request.Request(base + path, data=data, method=method, headers=headers)
    try:
        with OPENER.open(req, timeout=TIMEOUT) as resp:
            return resp.status, resp.headers, resp.read()
    except urllib.error.HTTPError as exc:
        try:
            raw = exc.read()
        except OSError:
            raw = b""
        return exc.code, exc.headers, raw
    except (urllib.error.URLError, OSError, ValueError):
        fail(EXIT_CONN, "대상에 연결하지 못했다(%s %s)" % (method, path.split("?")[0]))


def as_json(raw):
    try:
        return json.loads(raw) if raw else None
    except ValueError:
        return None


def error_code(payload):
    if isinstance(payload, dict):
        e = payload.get("error")
        if isinstance(e, dict) and isinstance(e.get("code"), str):
            return e["code"]
        if isinstance(e, str):
            return e
    return None


def read_password():
    line = sys.stdin.buffer.readline(65536)
    try:
        pw = line.decode("utf-8")
    except UnicodeDecodeError:
        fail(EXIT_USAGE, "비밀번호가 UTF-8 이 아니다")
    pw = pw.rstrip("\r\n")
    if not pw:
        fail(EXIT_USAGE, "비밀번호가 비어 있다")
    return pw


def pick_provider(base, wanted):
    st, _, raw = request(base, "GET", "/api/auth/providers")
    if st != 200:
        fail(EXIT_CONN, "로그인 방식 목록(/api/auth/providers)을 읽지 못했다(HTTP %d)" % st)
    data = as_json(raw) or {}
    names = [p.get("name") for p in data.get("providers") or [] if isinstance(p, dict) and p.get("supports_password")]
    names = [n for n in names if isinstance(n, str) and n]
    if wanted:
        if wanted not in names:
            fail(EXIT_USAGE, "지정한 로그인 방식이 비밀번호 로그인 목록에 없다")
        return wanted
    if len(names) == 1:
        return names[0]
    if not names:
        fail(EXIT_CONN, "비밀번호 로그인 방식이 없다")
    fail(EXIT_USAGE, "비밀번호 로그인 방식이 여러 개다. --provider 로 하나를 고른다")


def save_cookies(cookie_dir, headers):
    jar = []
    for h in headers.get_all("Set-Cookie") or []:
        c = http.cookies.SimpleCookie()
        try:
            c.load(h)
        except http.cookies.CookieError:
            continue
        for name, morsel in c.items():
            if SESSION_COOKIE_RE.match(name) and morsel.value:
                jar.append((name, morsel.value))
    if not jar:
        fail(EXIT_CONN, "로그인 응답에 세션 쿠키(hermes_session_*)가 없다")
    path = os.path.join(cookie_dir, "cookies")
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    with os.fdopen(fd, "w") as f:
        for name, value in jar:
            f.write("%s\t%s\n" % (name, value))
    return path


def load_cookie_header(path):
    with open(path) as f:
        pairs = [line.rstrip("\n").split("\t", 1) for line in f if "\t" in line]
    return "; ".join("%s=%s" % (k, v) for k, v in pairs)


def cmd_read(a):
    full = normalize(a.method, a.path)
    base = check_base(a.base_url)
    st_mode = os.stat(a.cookie_dir).st_mode & 0o777
    if st_mode != 0o700:
        fail(EXIT_USAGE, "쿠키 임시 폴더 권한이 700 이 아니다")
    password = read_password()

    st, _, raw = request(base, "GET", "/api/status")
    if st != 200:
        fail(EXIT_CONN, "/api/status 가 200 이 아니다(HTTP %d)" % st)
    status = as_json(raw)
    if not isinstance(status, dict) or "auth_required" not in status:
        fail(EXIT_CONN, "/api/status 응답에 auth_required 가 없다")
    if status.get("auth_required") is not True:
        fail(EXIT_GATE_OFF, "게이트가 꺼져 있다(/api/status auth_required=false). 로그인하지 않았다. 루프백 모드 도구(health.sh 등)를 쓴다")

    provider = pick_provider(base, a.provider)
    st, headers, raw = request(base, "POST", "/auth/password-login",
                               body={"provider": provider, "username": a.username, "password": password, "next": ""})
    password = None
    if st == 401:
        fail(EXIT_LOGIN_401, "로그인 실패(HTTP 401): 사용자 이름 또는 비밀번호가 맞지 않는다. 다시 시도하지 않았다")
    if st == 429:
        fail(EXIT_LOGIN_429, "로그인 횟수 제한(HTTP 429): 잠시 뒤 직접 다시 실행한다. 다시 시도하지 않았다")
    if st != 200:
        fail(EXIT_CONN, "로그인 응답이 예상 밖이다(HTTP %d). 다시 시도하지 않았다" % st)
    body = as_json(raw)
    if not isinstance(body, dict) or body.get("ok") is not True:
        fail(EXIT_CONN, "로그인 응답 형식이 예상 밖이다(ok 가 참이 아님)")
    cookie_path = save_cookies(a.cookie_dir, headers)
    print("로그인 성공(쿠키는 임시 폴더에만 있고 끝나면 지운다)", file=sys.stderr, flush=True)

    st, _, raw = request(base, "GET", full, cookie=load_cookie_header(cookie_path))
    payload = as_json(raw)
    if st == 401:
        fail(EXIT_SESSION, "로그인 뒤에도 세션이 거부됐다(HTTP 401, %s)" % (error_code(payload) or "코드 없음"))
    if st != 200:
        fail(EXIT_TARGET, "GET %s: HTTP %d (%s)" % (full.split("?")[0], st, error_code(payload) or "코드 없음"))
    if payload is None:
        fail(EXIT_TARGET, "GET %s: 200 이지만 JSON 이 아니다" % full.split("?")[0])
    print("GET %s: HTTP 200" % full.split("?")[0], file=sys.stderr, flush=True)
    print(json.dumps(payload, ensure_ascii=False, indent=2))
    return 0


def main(argv):
    import argparse
    ap = argparse.ArgumentParser(prog="gate_read.py")
    ap.add_argument("mode", choices=("check", "read"))
    ap.add_argument("--method", default="GET")
    ap.add_argument("--path", required=True)
    ap.add_argument("--base-url", required=True)
    ap.add_argument("--cookie-dir")
    ap.add_argument("--username")
    ap.add_argument("--provider")
    a = ap.parse_args(argv)
    if a.mode == "check":
        full = normalize(a.method, a.path)
        check_base(a.base_url)
        print(full)
        return 0
    if not a.cookie_dir or not a.username:
        fail(EXIT_USAGE, "read 에는 --cookie-dir 와 --username 이 필요하다")
    return cmd_read(a)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
