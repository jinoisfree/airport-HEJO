"""scripts/hermes 도구 공용 REST 도우미(표준 라이브러리만). e2e_settings.py·measure_steer.py가 쓴다.

규칙: 세션 토큰은 환경 변수 HEJO_E2E_TOKEN 으로만 받는다(인자·출력·로그에 쓰지 않는다). 대상은 루프백(127.0.0.1·localhost)만 허용한다.
"""
import json
import os
import sys
import urllib.error
import urllib.parse
import urllib.request

PLUGIN_PREFIX = "/api/plugins/hejo_app"
TOKEN_ENV = "HEJO_E2E_TOKEN"


def say(msg):
    print(msg, flush=True)


def loopback_only(base):
    host = urllib.parse.urlparse(base).hostname
    if host not in ("127.0.0.1", "localhost"):
        raise SystemExit("대상이 루프백(127.0.0.1)이 아니다")


class Api:
    def __init__(self, base, token=None, timeout=30):
        loopback_only(base)
        self.base = base.rstrip("/")
        self.token = token if token is not None else os.environ.get(TOKEN_ENV, "")
        self.timeout = timeout

    def headers(self, extra=None):
        h = {"Accept": "application/json", "X-Hermes-Session-Token": self.token}
        if extra:
            h.update(extra)
        return h

    def call(self, method, path, body=None, query=None, timeout=None):
        """(HTTP 상태, JSON 또는 None). 연결 실패는 (0, None). 응답 본문·토큰은 어디에도 출력하지 않는다."""
        url = self.base + path
        if query:
            url += "?" + urllib.parse.urlencode(query)
        data = None
        headers = self.headers()
        if body is not None:
            data = json.dumps(body).encode()
            headers["Content-Type"] = "application/json"
        req = urllib.request.Request(url, data=data, method=method, headers=headers)
        try:
            with urllib.request.urlopen(req, timeout=timeout or self.timeout) as resp:
                raw = resp.read()
                status = resp.status
        except urllib.error.HTTPError as exc:
            raw = exc.read()
            status = exc.code
        except (urllib.error.URLError, OSError):
            return 0, None
        try:
            return status, (json.loads(raw) if raw else None)
        except ValueError:
            return status, None

    def plugin(self, method, path, body=None, query=None, timeout=None):
        return self.call(method, PLUGIN_PREFIX + path, body=body, query=query, timeout=timeout)


def error_code(payload):
    """플러그인 오류 응답의 error.code (없으면 None). 메시지·details 는 보지 않는다."""
    if isinstance(payload, dict) and isinstance(payload.get("error"), dict):
        code = payload["error"].get("code")
        return code if isinstance(code, str) else None
    return None


def main_guard():
    if not os.environ.get(TOKEN_ENV):
        print("오류: %s 가 비어 있다" % TOKEN_ENV, file=sys.stderr)
        raise SystemExit(2)
