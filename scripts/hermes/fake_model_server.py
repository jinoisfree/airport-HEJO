"""업데이트 전 호환 검사기(`check-compat.sh`)가 후보 Hermes에 물리는 가짜 모델 서버(OpenAI 호환, 표준 라이브러리만).

외부 모델 대신 `127.0.0.1`의 임의 포트에서 각본대로 답한다. 마지막 사용자 글에 든 표지로 각본을 고른다.

- `[[tool]]`: `terminal` 도구로 안전한 명령(`echo hejo-tool-ok`)을 부른다(도구 활동 확인).
- `[[approve]]`: 허락이 필요한 명령(작업 폴더 안 `rm -rf`)을 부른다(허락 확인).
- `[[clarify]]`: `clarify` 도구로 단일 선택 질문 하나를 낸다(질문 확인).
- `[[multi]]`: `clarify` 도구로 다중 선택 질문 하나를 낸다.
- `[[slow]]`: 글을 천천히 흘린다(끼워 넣기·중단 확인).
- 전용 질문과 빨강·파랑 PNG가 함께 도착한 경우에만 이미지 확인 응답을 준다.
- `--agent-tools`에서만 HEJO_DELEGATE_10, HEJO_DELEGATE_11, HEJO_CODE_PAIR를 처리한다.
- `[[pay-delegate:…]]`·`[[pay-execute]]`·`[[pay-fill]]`: 결제 종단 시험(`--vault-payment`)의 헤드 위임과 직원 결제 요청·대기.
- 그 밖: 짧은 글 한 줄.

금고는 요청 번호로 같은 턴에 한 번 대기하고, 그 밖의 도구 결과에는 마무리 글로 답한다.
요청 본문·키는 기록하지 않고 경로·각본 이름·개수만 `--log`에 쓴다.
"""

from __future__ import annotations

import argparse
import base64
import json
import re
import socketserver
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

MODEL_IDS = ("hejo-fake", "hejo-fake-alt")
VISION_QUESTION = "두 그림의 색을 순서대로 알려 주세요 [[vision]]"
VISION_REPLY = "HEJO_VISION_RED_BLUE_OK"
# 1×1 RGB PNG, 빨강과 파랑 순서
VISION_PNGS = (
    "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGP4z8AAAAMBAQDJ/pLvAAAAAElFTkSuQmCC",
    "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGNgYPgPAAEDAQAIicLsAAAAAElFTkSuQmCC",
)
SLOW_CHUNKS = 60
SLOW_DELAY_SECONDS = 0.25

_log_lock = threading.Lock()
_log_path: str | None = None
_agent_tools = False

PAIR_CODE = """from hermes_tools import read_file
left = read_file('hejo-left.txt')['text'].strip()
right = read_file('hejo-right.txt')['text'].strip()
print(left + '+' + right)
"""
_children = threading.Condition()
_waiting: set[str] = set()


def _log(line: str) -> None:
    if not _log_path:
        return
    with _log_lock, open(_log_path, "a", encoding="utf-8") as handle:
        handle.write(f"{time.strftime('%H:%M:%S')} {line}\n")


def _vision_matches(content: list) -> bool:
    images = []
    question = False
    for part in content:
        if not isinstance(part, dict):
            return False
        if part.get("type") == "text":
            question |= VISION_QUESTION in str(part.get("text") or "")
            continue
        image = part.get("image_url")
        if part.get("type") != "image_url" or not isinstance(image, dict):
            return False
        url = image.get("url")
        prefix = "data:image/png;base64,"
        if not isinstance(url, str) or not url.startswith(prefix):
            return False
        try:
            images.append(base64.b64decode(url[len(prefix):], validate=True))
        except ValueError:
            return False
    return question and images == [base64.b64decode(png) for png in VISION_PNGS]


def _child_reply(batch: str, number: str) -> tuple[str, dict]:
    # 서로 다른 자식 요청이 동시에 진행 중일 때만 기록한다. 직렬 실행도 유한 시간 안에 끝낸다.
    name = f"child_{batch}_{number}"
    with _children:
        sibling = next((key for key in _waiting if key.startswith(f"child_{batch}_") and key != name), None)
        if sibling:
            _log(f"overlap={batch}")
            _waiting.remove(sibling)
            _children.notify_all()
        elif name not in _waiting:
            _waiting.add(name)
            _children.wait_for(lambda: name not in _waiting, timeout=1)
            _waiting.discard(name)
    return name, {"text": f"HEJO_RESULT_{batch}_{number}"}


def _agent_result(name: str, content: str) -> bool:
    try:
        result = json.loads(content)
    except (ValueError, TypeError):
        return False
    if not isinstance(result, dict):
        return False
    if name == "code_pair":
        return (result.get("status") == "success" and result.get("tool_calls_made") == 2
                and str(result.get("output")).strip() == "HEJOLEFT+HEJORIGHT")
    if name == "delegate_11":
        return "Too many tasks: 11 provided, but max_concurrent_children is 10." in str(result.get("error"))
    results = result.get("results")
    return (isinstance(results, list) and len(results) == 10
            and {str(row.get("summary")).strip() for row in results
                 if isinstance(row, dict) and row.get("status") == "completed"}
            == {f"HEJO_RESULT_10_{i:02}" for i in range(1, 11)})


def _agent_plan(body: dict, text: str, last: dict) -> tuple[str, dict] | None:
    child = re.search(r"\bHEJO_CHILD_(10|11)_(\d{2})\b", text)
    if child:
        return _child_reply(*child.groups())
    marker = re.search(r"\bHEJO_(DELEGATE_10|DELEGATE_11|CODE_PAIR)\b", text)
    if not marker:
        return None
    name = marker.group(1).lower()
    tool = "execute_code" if name == "code_pair" else "delegate_task"
    if last.get("role") == "tool":
        name += "_ok" if _agent_result(name, last.get("content")) else "_failed"
    else:
        functions = (item.get("function", {}) for item in body.get("tools") or [])
        schema = next((fn for fn in functions if fn.get("name") == tool), None)
        if schema is None:
            name += "_hidden"
        elif name == "code_pair":
            return name, {"tool": (tool, {"code": PAIR_CODE})}
        elif schema.get("parameters", {}).get("properties", {}).get("tasks", {}).get("maxItems") != 10:
            name += "_limit_mismatch"
        else:
            count = int(name.split("_")[-1])
            tasks = [{"goal": f"Return only the result marker for HEJO_CHILD_{count}_{i:02}."}
                     for i in range(1, count + 1)]
            return name, {"tool": (tool, {"tasks": tasks})}
    return name, {"text": f"HEJO_{name.upper()}"}


# 보고 턴 글의 첫 문장(헤드 안내문에도 표지 단어가 나오므로 문장 전체로 구분한다)
HEAD_REPORT_MARKER = "[HEJO 위임 결과] 넘긴 일의 결과가 돌아왔습니다."
PAY_OK = {"ok": True, "decision": "approved", "state": "succeeded"}


def _tool_json(message: dict):
    try:
        return json.loads(message.get("content"))
    except (TypeError, ValueError):
        return None


def _payment_plan(text: str, messages: list, tools: set) -> tuple[str, dict] | None:
    """`check-compat.sh --vault-payment` 각본. 금액·수취인 같은 거래 값은 도구 인자로 보내지 않는다.

    - 헤드: `[[pay-delegate:<프로젝트>:<직원>]]` → hejo_head connect로 직원에게 `[[pay-execute]]` 지시를 위임하고,
      `[HEJO 위임 결과]` 보고 턴에는 글로 답한다.
    - 직원: `[[pay-execute]]`·`[[pay-fill]]` → hejo_vault_request(payment.use) → 같은 턴 hejo_vault_wait 한 번 →
      approved/succeeded일 때만 terminal 한 번으로 업무를 이어 간 뒤 끝낸다. 그 밖에는 멈춘다.
    도구 목록이 빈 요청(기억 정리 같은 보조 호출)은 각본으로 처리하지 않는다.
    """
    last = messages[-1] if messages else {}
    if "[[pay-" in text or HEAD_REPORT_MARKER in text:
        _log(f"pay_tools count={len(tools)} vault={'hejo_vault_request' in tools} head={'hejo_head' in tools}")
    if not tools:
        return None
    if HEAD_REPORT_MARKER in text:
        return "pay_head_report", {"text": "HEJO_HEAD_REPORT_OK"}
    operation = next((op for op in ("execute", "fill") if f"[[pay-{op}]]" in text), None)
    if operation:
        if last.get("role") != "tool":
            return f"pay_{operation}", {"tool": ("hejo_vault_request", {
                "manager": "onepassword", "action": "payment.use", "operation": operation}),
                "call_id": "call_pay_request"}
        result = _tool_json(last)
        call = last.get("tool_call_id")
        if call == "call_pay_request":
            if (isinstance(result, dict) and result.keys() == {"ok", "request"} and result["ok"] is False
                    and isinstance(result["request"], str) and re.fullmatch("[a-f0-9]{64}", result["request"])):
                return "pay_wait", {"tool": ("hejo_vault_wait", {"request": result["request"]}),
                                    "call_id": "call_pay_wait"}
            return "pay_request_failed", {"text": "HEJO_PAY_REQUEST_FAILED"}
        if call == "call_pay_wait":
            if result == PAY_OK:
                return "pay_resume", {"tool": ("terminal", {"command": "echo hejo-pay-resumed"}),
                                      "call_id": "call_pay_resume"}
            outcome = "none"
            if isinstance(result, dict) and result.get("ok") is False:
                outcome = {("denied", "not_started"): "denied", ("approved", "failed"): "failed",
                           ("approved", "unknown"): "unknown"}.get((result.get("decision"), result.get("state")),
                                                                   "closed" if result == {"ok": False} else "none")
            return "pay_wait_" + outcome, {"text": "HEJO_PAY_WAIT_FAILED"}
        if call == "call_pay_resume":
            return "pay_resumed", {"text": "HEJO_PAY_RESUMED"}
        return "pay_invalid", {"text": "HEJO_PAY_INVALID"}
    head = re.search(r"\[\[pay-delegate:([A-Za-z0-9_-]{1,64}):([A-Za-z0-9_-]{1,64})\]\]", text)
    if head:
        if last.get("role") != "tool":
            return "pay_delegate", {"tool": ("hejo_head", {"command": {
                "action": "connect", "profile": head.group(2), "project_id": head.group(1),
                "title": "가상 결제 위임",
                "instruction": "[[pay-execute]] 결제 버튼 직전까지 준비된 가상 결제를 헤드 승인으로 진행해 주세요."}}),
                "call_id": "call_pay_delegate"}
        content = str(last.get("content") or "")
        connected = last.get("tool_call_id") == "call_pay_delegate" and re.search(r'"ok":\s*true', content)
        if not connected:
            # 헤드 도구의 고정 거절 문구만 남긴다(경로·식별자 모양은 지운다).
            reason = re.sub(r"[A-Za-z0-9_./:-]{12,}", "<값>", content)[:160].replace("\n", " ")
            _log(f"pay_delegate_result call={last.get('tool_call_id') == 'call_pay_delegate'} reason={reason}")
        return ("pay_delegated", {"text": "HEJO_HEAD_CONNECTED"}) if connected else (
            "pay_delegate_failed", {"text": "HEJO_HEAD_CONNECT_FAILED"})
    return None


def _plan(body: dict) -> tuple[str, dict]:
    """(각본 이름, 응답 계획). 계획은 `{"text": str}` 또는 `{"tool": (이름, 인자)}`."""
    messages = body.get("messages") or []
    content = next((m.get("content") for m in reversed(messages) if m.get("role") == "user"), None)
    if isinstance(content, list):
        text = " ".join(str(part.get("text") or "") for part in content if isinstance(part, dict))
        if body.get("model") == MODEL_IDS[0] and _vision_matches(content):
            return "vision", {"text": VISION_REPLY}
    else:
        text = str(content or "")
    if "[[hejo_device]]" in text:
        if messages[-1].get("role") == "tool":
            try:
                result = json.loads(messages[-1]["content"])
            except (TypeError, ValueError):
                result = {}
            return "device_result", {"text": result.get("output") or result.get("error") or "invalid_tool_result"}
        return "device", {"tool": ("hejo_device", {"op": "read", "payload": {"path": "example.txt"}})}
    if _agent_tools and messages:
        plan = _agent_plan(body, text, messages[-1])
        if plan:
            return plan
    guard = re.search(r"\[\[guard-probe-([0-9])\]\]", text)
    if guard:
        call = "call_guard_" + guard[1]
        last = messages[-1]
        if last["role"] == "user":
            return "guard_probe", {"tool": ("hejo_guard_probe", {"action": "list"}), "call_id": call}
        if last["role"] == "tool" and last.get("tool_call_id") == call:
            content = str(last.get("content"))
            for marker in ("GUARD_ENTERED", "GUARD_DENIED", "GUARD_EXCEPTION", "timed out"):
                if marker in content:
                    return "guard_result", {"text": marker.replace(" ", "_")}
        return "guard_invalid", {"text": "GUARD_INVALID"}
    if "[[scope-" in text:
        scopes = re.findall(r"\[\[scope-([1-6])\]\]", text)
        if len(scopes) == 1 and text.count("[[scope-") == 1:
            call = "call_scope_" + scopes[0]
            last = messages[-1]
            if last.get("role") == "user":
                return "vault_scope", {"tool": ("browser_vault", {"action": "list"}), "call_id": call}
            if last.get("role") == "tool" and last.get("tool_call_id") == call:
                return "vault_scope_done", {"text": "HEJO_SCOPE_DONE"}
        return "vault_scope_failed", {"text": "HEJO_SCOPE_FAILED"}
    for manager in ("onepassword", "bitwarden"):
        discover = f"[[discover-{manager}]]" in text
        unlock = discover or f"[[unlock-{manager}]]" in text
        if unlock or f"[[vault-{manager}]]" in text:
            last = messages[-1]
            if discover and last.get("role") != "tool":
                return "vault_detect", {"tool": ("browser_vault", {"action": "list"}), "call_id": "call_detect"}
            if last.get("role") == "tool":
                try:
                    result = json.loads(last.get("content"))
                except (TypeError, ValueError):
                    result = None
                if discover and last.get("tool_call_id") in ("call_detect", "call_resume"):
                    # 가짜 모델 전용. 목록 앞뒤에 붙는 안내 문구는 이벤트 원본 대조에 쓰지 않는다.
                    content = last.get("content")
                    if (isinstance(content, str) and content.startswith('<untrusted_tool_result source="browser_vault">\n')
                            and content.endswith("\n</untrusted_tool_result>")):
                        try:
                            result = json.loads(content.partition("\n\n")[2].rsplit("\n", 1)[0])
                        except ValueError:
                            pass
                    if (not isinstance(result, dict) or result.get("success") is not True or result.get("errors")
                            or not isinstance(result.get("items"), list) or not isinstance(result.get("locked", []), list)):
                        return "vault_invalid", {"text": "HEJO_VAULT_WAIT_FAILED"}
                    locked = [v.get("backend") for v in result.get("locked", []) if isinstance(v, dict)]
                    items = [v for v in result["items"] if isinstance(v, dict) and v.get("backend") == manager]
                    if last["tool_call_id"] == "call_detect" and locked.count(manager) == 1 and not items:
                        return "vault_" + manager, {"tool": ("hejo_vault_request", dict(manager=manager, action="vault.unlock")),
                                                  "call_id": "call_route_fixture"}
                    if (last["tool_call_id"] == "call_resume" and manager not in locked and len(items) == 1
                            and items[0].get("origin") == "https://example.com"):
                        return "vault_resumed", {"text": "HEJO_VAULT_WAIT_OK"}
                    return "vault_invalid", {"text": "HEJO_VAULT_WAIT_FAILED"}
                if (last.get("tool_call_id") == "call_route_fixture" and isinstance(result, dict)
                        and result.keys() == {"ok", "request"} and result["ok"] is False
                        and isinstance(result["request"], str) and re.fullmatch("[a-f0-9]{64}", result["request"])):
                    return "vault_wait", {"tool": ("hejo_vault_wait", {"request": result["request"]}),
                                          "call_id": "call_wait_fixture"}
                if (last.get("tool_call_id") == "call_wait_fixture" and isinstance(result, dict)
                        and result.get("ok") is True and result == {"ok": True, "decision": "approved",
                                                                    "state": "succeeded"}):
                    if discover:
                        return "vault_resume", {"tool": ("browser_vault", {"action": "list"}), "call_id": "call_resume"}
                    return "vault_done", {"text": "HEJO_VAULT_WAIT_OK"}
                return "vault_failed", {"text": "HEJO_VAULT_WAIT_FAILED"}
            args = {"manager": manager}
            if unlock:
                args["action"] = "vault.unlock"
            return "vault_" + manager, {"tool": ("hejo_vault_request", args),
                                        "call_id": "call_route_fixture"}
    payment = _payment_plan(text, messages, {(item.get("function") or {}).get("name")
                                             for item in body.get("tools") or [] if isinstance(item, dict)})
    if payment:
        return payment
    if messages and messages[-1].get("role") == "tool":
        return "after_tool", {"text": "도구 결과를 받았습니다. 끝났습니다."}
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
            message["tool_calls"] = [{"id": plan.get("call_id", f"call_{int(time.time() * 1000)}"), "type": "function",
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
                chunk({"tool_calls": [{"index": 0, "id": plan.get("call_id", f"call_{int(time.time() * 1000)}"), "type": "function",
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
    global _log_path, _agent_tools
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--port", type=int, default=0, help="0이면 임의 포트")
    parser.add_argument("--port-file", required=True, help="실제 포트를 적을 파일")
    parser.add_argument("--log", default=None)
    parser.add_argument("--agent-tools", action="store_true", help="위임·코드 실행 검사 각본 사용")
    args = parser.parse_args()
    _log_path = args.log
    _agent_tools = args.agent_tools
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
