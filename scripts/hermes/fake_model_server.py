"""업데이트 전 호환 검사기(`check-compat.sh`)가 후보 Hermes에 물리는 가짜 모델 서버(OpenAI 호환, 표준 라이브러리만).

외부 모델 대신 `127.0.0.1`의 임의 포트에서 각본대로 답한다. 마지막 사용자 글에 든 표지로 각본을 고른다.

- `[[tool]]`: `terminal` 도구로 안전한 명령(`echo hejo-tool-ok`)을 부른다(도구 활동 확인).
- `[[approve]]`: 허락이 필요한 명령(작업 폴더 안 `rm -rf`)을 부른다(허락 확인).
- `[[clarify]]`: `clarify` 도구로 단일 선택 질문 하나를 낸다(질문 확인).
- `[[multi]]`: `clarify` 도구로 다중 선택 질문 하나를 낸다.
- `[[slow]]`: 글을 천천히 흘린다(끼워 넣기·중단 확인).
- 그 밖: 짧은 글 한 줄.

도구 결과(`role: tool`) 다음 요청에는 마무리 글로 답한다. 요청 본문·키는 기록하지 않고 경로·각본 이름·개수만 `--log`에 쓴다.
"""

from __future__ import annotations

import argparse
import json
import socketserver
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

MODEL_IDS = ("hejo-fake", "hejo-fake-alt")
SLOW_CHUNKS = 60
SLOW_DELAY_SECONDS = 0.25

_log_lock = threading.Lock()
_log_path: str | None = None


def _log(line: str) -> None:
    if not _log_path:
        return
    with _log_lock, open(_log_path, "a", encoding="utf-8") as handle:
        handle.write(f"{time.strftime('%H:%M:%S')} {line}\n")


def _last_user_text(messages: list) -> str:
    for message in reversed(messages):
        if message.get("role") == "user":
            content = message.get("content")
            if isinstance(content, list):
                return " ".join(str(part.get("text") or "") for part in content if isinstance(part, dict))
            return str(content or "")
    return ""


def _plan(body: dict) -> tuple[str, dict]:
    """(각본 이름, 응답 계획). 계획은 `{"text": str}` 또는 `{"tool": (이름, 인자)}`."""
    messages = body.get("messages") or []
    if messages and messages[-1].get("role") == "tool":
        return "after_tool", {"text": "도구 결과를 받았습니다. 끝났습니다."}
    text = _last_user_text(messages)
    if "[[approve]]" in text:
        return "approve", {"tool": ("terminal", {"command": "rm -rf ./hejo-approval-probe"})}
    if "[[tool]]" in text:
        return "tool", {"tool": ("terminal", {"command": "echo hejo-tool-ok"})}
    if "[[clarify]]" in text:
        return "clarify", {"tool": ("clarify", {"questions": [{"question": "어느 색으로 할까요?", "choices": ["파랑", "빨강"]}]})}
    if "[[multi]]" in text:
        return "multi", {"tool": ("clarify", {"questions": [
            {"question": "어느 과일을 담을까요?", "choices": ["사과", "배", "감"], "multi_select": True}]})}
    if "[[slow]]" in text:
        return "slow", {"text": "천천히 " * SLOW_CHUNKS, "slow": True}
    return "text", {"text": "안녕하세요. 가짜 모델의 답입니다."}


def _usage() -> dict:
    return {"prompt_tokens": 120, "completion_tokens": 12, "total_tokens": 132}


class _Server(ThreadingHTTPServer):
    daemon_threads = True

    def server_bind(self) -> None:
        # HTTPServer.server_bind는 socket.getfqdn()으로 역방향 조회를 해 네트워크가 막힌 곳에서 멈춘다. 루프백 이름만 쓴다.
        socketserver.TCPServer.server_bind(self)
        self.server_name, self.server_port = "127.0.0.1", self.server_address[1]


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *_args) -> None:  # 기본 접근 기록(표준 오류)은 끈다
        return

    def _json(self, status: int, payload: dict) -> None:
        data = json.dumps(payload).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self) -> None:  # noqa: N802 - http.server 이름 규칙
        path = self.path.split("?", 1)[0].rstrip("/")
        _log(f"GET {path}")
        if path in ("/v1/models", "/models"):
            self._json(200, {"object": "list", "data": [{"id": m, "object": "model", "owned_by": "hejo"} for m in MODEL_IDS]})
            return
        self._json(404, {"error": {"message": "not found"}})

    def do_POST(self) -> None:  # noqa: N802
        path = self.path.split("?", 1)[0].rstrip("/")
        length = int(self.headers.get("Content-Length") or 0)
        raw = self.rfile.read(length) if length else b""
        if path not in ("/v1/chat/completions", "/chat/completions"):
            _log(f"POST {path} 404")
            self._json(404, {"error": {"message": "not found"}})
            return
        try:
            body = json.loads(raw or b"{}")
        except ValueError:
            self._json(400, {"error": {"message": "bad json"}})
            return
        name, plan = _plan(body)
        stream = bool(body.get("stream"))
        _log(f"POST {path} scenario={name} stream={stream} messages={len(body.get('messages') or [])}")
        model = str(body.get("model") or MODEL_IDS[0])
        if stream:
            self._stream(model, plan)
        else:
            self._whole(model, plan)

    def _whole(self, model: str, plan: dict) -> None:
        message: dict = {"role": "assistant", "content": None}
        finish = "stop"
        if "tool" in plan:
            tool_name, args = plan["tool"]
            message["tool_calls"] = [{"id": f"call_{int(time.time() * 1000)}", "type": "function",
                                      "function": {"name": tool_name, "arguments": json.dumps(args, ensure_ascii=False)}}]
            finish = "tool_calls"
        else:
            message["content"] = plan["text"]
        self._json(200, {"id": "chatcmpl-hejo", "object": "chat.completion", "created": int(time.time()), "model": model,
                         "choices": [{"index": 0, "message": message, "finish_reason": finish}], "usage": _usage()})

    def _stream(self, model: str, plan: dict) -> None:
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Cache-Control", "no-cache")
        self.send_header("Connection", "close")
        self.end_headers()
        created = int(time.time())

        def chunk(delta: dict, finish: str | None = None, usage: dict | None = None) -> None:
            payload = {"id": "chatcmpl-hejo", "object": "chat.completion.chunk", "created": created, "model": model,
                       "choices": [{"index": 0, "delta": delta, "finish_reason": finish}]}
            if usage is not None:
                payload["usage"] = usage
            self.wfile.write(f"data: {json.dumps(payload, ensure_ascii=False)}\n\n".encode())
            self.wfile.flush()

        try:
            chunk({"role": "assistant", "content": ""})
            if "tool" in plan:
                tool_name, args = plan["tool"]
                chunk({"tool_calls": [{"index": 0, "id": f"call_{int(time.time() * 1000)}", "type": "function",
                                       "function": {"name": tool_name, "arguments": json.dumps(args, ensure_ascii=False)}}]})
                chunk({}, "tool_calls", _usage())
            elif plan.get("slow"):
                for _ in range(SLOW_CHUNKS):
                    chunk({"content": "천천히 "})
                    time.sleep(SLOW_DELAY_SECONDS)
                chunk({}, "stop", _usage())
            else:
                for piece in plan["text"].split(" "):
                    chunk({"content": piece + " "})
                chunk({}, "stop", _usage())
            self.wfile.write(b"data: [DONE]\n\n")
            self.wfile.flush()
        except (BrokenPipeError, ConnectionResetError):
            _log("stream closed by client")


def main() -> int:
    global _log_path
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--port", type=int, default=0, help="0이면 임의 포트")
    parser.add_argument("--port-file", required=True, help="실제 포트를 적을 파일")
    parser.add_argument("--log", default=None)
    args = parser.parse_args()
    _log_path = args.log
    server = _Server(("127.0.0.1", args.port), Handler)
    with open(args.port_file, "w", encoding="utf-8") as handle:
        handle.write(str(server.server_address[1]))
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    return 0


if __name__ == "__main__":
    sys.exit(main())
