"""업데이트 전 Hermes 호환 검사기의 본체(표준 라이브러리만, 계약 1.7절). `check-compat.sh`가 부른다.

하위 명령:
- `static --hermes-src <후보 복제본> --surface <hermes_surface.json>`: 선언 파일을 후보의 공개 API(`hermes_cli/data/plugin_api.json`),
  OpenRPC 명세(`apps/shared/src/gateway-contract.openrpc.json`), 메서드 장부(`tests/hermes_cli/serve_handler_ledger.json`), 소스와 대조한다.
- `scenario --base <http://127.0.0.1:포트> --cookie-file <파일>`: 띄운 후보 게이트웨이의 HEJO REST(`/api/plugins/hejo_app/…`)로 설계 5절 시나리오를
  돈다. 고객 세션 씨앗은 `--seed-cmd`(후보 Hermes 파이썬으로 도는 `compat_seed.py`)로 만든다. 직원 사진(저장·조회·교체·삭제)은
  메모리에서 만든 무작위 접근값·봉인값으로 확인하고 끝에 지운다.
- `admission --plugin <플러그인 폴더> --state <임시 파일> --stage running|restarted|crashed`: 같은 전달 번호로 다시 접수해도 한 번만
  실행되는지, 새 연결이 돌던 답을 이어 듣는지 본다.

출력은 항목마다 `PASS|FAIL <항목>: <이유>` 한 줄이다. 비밀·토큰·실제 경로·응답 본문은 출력하지 않는다. 하나라도 실패하면 종료 1.
"""

from __future__ import annotations

import argparse
import ast
import base64
import http.cookiejar
import json
import os
import secrets
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path
from typing import Any, Callable

PLUGIN_PREFIX = "/api/plugins/hejo_app"
DECIDED = ("authority", "keep-host-wide")


class Report:
    def __init__(self) -> None:
        self.items: list[tuple[bool, str, str]] = []

    def add(self, ok: bool, name: str, reason: str = "", *, always: bool = False) -> bool:
        """`reason`은 실패일 때만 붙인다(`always`면 통과에도 붙인다: 개수·상태 같은 정보)."""
        self.items.append((ok, name, reason))
        shown = reason if (reason and (not ok or always)) else ""
        print(f"{'PASS' if ok else 'FAIL'} {name}{': ' + shown if shown else ''}", flush=True)
        return ok

    def failed(self) -> int:
        return sum(1 for ok, _, _ in self.items if not ok)


# -- 정적 검사 ----------------------------------------------------------------------------------------------------
def _public_entries(src: Path) -> tuple[set[str], set[tuple[str, str]]]:
    data = json.loads((src / "hermes_cli" / "data" / "plugin_api.json").read_text(encoding="utf-8"))
    entries = [e for group in data.get("groups", []) for e in group.get("entries", [])]
    return {e for e in entries if ":" not in e}, {tuple(e.split(":", 1)) for e in entries if ":" in e}  # type: ignore[misc]


def _module_file(src: Path, module: str) -> Path | None:
    base = src.joinpath(*module.split("."))
    for candidate in (base.with_suffix(".py"), base / "__init__.py"):
        if candidate.is_file():
            return candidate
    return None


def _defines(path: Path, name: str) -> bool:
    """모듈 파일이 `name`을 정의하거나(함수·클래스·대입) 다시 내보내는지(import·`__all__`) AST로 본다(실행하지 않는다)."""
    tree = ast.parse(path.read_text(encoding="utf-8"))
    for node in tree.body:
        if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef, ast.ClassDef)) and node.name == name:
            return True
        if isinstance(node, (ast.Assign, ast.AnnAssign)):
            targets = node.targets if isinstance(node, ast.Assign) else [node.target]
            if any(isinstance(t, ast.Name) and t.id == name for t in targets):
                return True
        if isinstance(node, (ast.Import, ast.ImportFrom)) and any((a.asname or a.name.split(".")[-1]) == name for a in node.names):
            return True
        if isinstance(node, ast.If):  # 조건부 정의(try/if 안)도 본다
            for sub in ast.walk(node):
                if isinstance(sub, (ast.FunctionDef, ast.ClassDef)) and sub.name == name:
                    return True
    return False


def _resolve(schema: dict[str, Any], root: dict[str, Any]) -> dict[str, Any]:
    while isinstance(schema, dict) and "$ref" in schema:
        schema = root["components"]["schemas"][schema["$ref"].split("/")[-1]]
    return schema


def validate(value: Any, schema: dict[str, Any], root: dict[str, Any], where: str = "$") -> list[str]:
    """OpenRPC가 쓰는 JSON 스키마의 부분집합(type·properties·required·additionalProperties·anyOf·items·enum·const)으로 검사한다."""
    schema = _resolve(schema, root)
    if not isinstance(schema, dict) or not schema:
        return []
    if "anyOf" in schema:
        options = [validate(value, option, root, where) for option in schema["anyOf"]]
        return [] if any(not o for o in options) else [f"{where}: anyOf 어느 것에도 맞지 않음"]
    if "allOf" in schema:
        return [e for option in schema["allOf"] for e in validate(value, option, root, where)]
    if "const" in schema and value != schema["const"]:
        return [f"{where}: const 불일치"]
    if "enum" in schema and value not in schema["enum"]:
        return [f"{where}: enum 밖의 값"]
    kind = schema.get("type")
    checks = {"object": lambda v: isinstance(v, dict), "array": lambda v: isinstance(v, list), "string": lambda v: isinstance(v, str),
              "integer": lambda v: isinstance(v, int) and not isinstance(v, bool), "number": lambda v: isinstance(v, (int, float)) and not isinstance(v, bool),
              "boolean": lambda v: isinstance(v, bool), "null": lambda v: v is None}
    if isinstance(kind, list):
        if not any(checks[k](value) for k in kind if k in checks):
            return [f"{where}: 종류 {kind}가 아님"]
    elif kind in checks and not checks[kind](value):
        return [f"{where}: 종류 {kind}가 아님"]
    errors: list[str] = []
    if isinstance(value, dict):
        props = schema.get("properties") or {}
        for key in schema.get("required") or []:
            if key not in value:
                errors.append(f"{where}.{key}: 필수 키 없음")
        for key, item in value.items():
            if key in props:
                errors += validate(item, props[key], root, f"{where}.{key}")
            elif schema.get("additionalProperties") is False:
                errors.append(f"{where}.{key}: 명세에 없는 키")
    if isinstance(value, list) and isinstance(schema.get("items"), dict):
        for index, item in enumerate(value):
            errors += validate(item, schema["items"], root, f"{where}[{index}]")
    return errors


def _valid_hooks(src: Path) -> set[str]:
    """후보 코드를 실행하지 않고 정적 등록 목록만 읽는다."""
    source = _module_file(src, "hermes_cli.plugins")
    if source:
        for node in ast.parse(source.read_text(encoding="utf-8")).body:
            if isinstance(node, (ast.Assign, ast.AnnAssign)):
                targets = node.targets if isinstance(node, ast.Assign) else [node.target]
                if (any(isinstance(t, ast.Name) and t.id == "VALID_HOOKS" for t in targets)
                        and isinstance(node.value, (ast.Set, ast.List, ast.Tuple))):
                    return {v.value for v in node.value.elts if isinstance(v, ast.Constant) and isinstance(v.value, str)}
    return set()


def _call_name(call: ast.Call) -> str:
    return call.func.attr if isinstance(call.func, ast.Attribute) else getattr(call.func, "id", "")


def _first_text(call: ast.Call) -> Any:
    return call.args[0].value if call.args and isinstance(call.args[0], ast.Constant) else None


def _source_literals(path: Path) -> set[str]:
    """Read exact Python string literals, excluding comments and standalone prose."""
    if not path.is_file():
        return set()
    tree = ast.parse(path.read_text(encoding="utf-8"))
    prose = {node.value for node in ast.walk(tree) if isinstance(node, ast.Expr)
             and isinstance(node.value, ast.Constant)}
    return {node.value for node in ast.walk(tree) if isinstance(node, ast.Constant)
            and isinstance(node.value, str) and node not in prose}


def _machines_json_commands(src: Path) -> set[str]:
    """후보의 `hermes machines` 하위 명령 중 `--json`을 받는 이름. 실행하지 않고 AST만 읽으며, 확인하지 못하면 빈 집합이다."""
    trees = []
    for module in ("hermes_cli.subcommands.machines", "hermes_cli.machines_cmd"):
        path = _module_file(src, module)
        if path is None:
            return set()
        try:
            trees.append(ast.parse(path.read_text(encoding="utf-8")))
        except (SyntaxError, ValueError):
            return set()
    entry, commands = trees
    if not any(isinstance(n, ast.Call) and _call_name(n) == "add_parser" and _first_text(n) == "machines" for n in ast.walk(entry)):
        return set()
    register = next((n for n in commands.body if isinstance(n, ast.FunctionDef) and n.name == "register_cli"), None)
    if register is None:
        return set()
    parsers: dict[str, Any] = {}  # 파서 변수 → 하위 명령 이름. 변수를 다시 쓸 수 있어 소스 순서대로 본다
    found: set[str] = set()
    nodes = [n for n in ast.walk(register) if isinstance(n, (ast.Assign, ast.Call))]
    for node in sorted(nodes, key=lambda n: (n.lineno, n.col_offset)):
        if isinstance(node, ast.Assign):
            made = isinstance(node.value, ast.Call) and _call_name(node.value) == "add_parser"
            for target in node.targets:
                if isinstance(target, ast.Name):
                    parsers[target.id] = _first_text(node.value) if made else None
            continue
        owner = None
        if _call_name(node) == "add_json_flag" and node.args:
            owner = node.args[0]
        elif _call_name(node) == "add_argument" and isinstance(node.func, ast.Attribute) and _first_text(node) == "--json":
            owner = node.func.value
        if isinstance(owner, ast.Name) and isinstance(parsers.get(owner.id), str):
            found.add(parsers[owner.id])
    return found


def run_static(src: Path, surface_path: Path, report: Report) -> None:
    surface = json.loads(surface_path.read_text(encoding="utf-8"))
    modules, names = _public_entries(src)
    for item in surface["imports"]:
        module, name = item["module"], item.get("name")
        label = f"import {module}" + (f":{name}" if name else "")
        public = module in modules or (name is not None and (module, name) in names)
        path = _module_file(src, module)
        defined = path is not None and (name is None or _defines(path, name))
        ok = public and defined
        reason = "" if ok else ("공개 API 목록(plugin_api.json)에 없음" if not public else "후보 소스에 정의가 없음")
        required = item.get("required", True)
        if not ok and not required:
            reason = "선택 표면 미지원: " + reason
        report.add(ok or not required, label, reason, always=not required)
    context = surface.get("plugin_context")
    if context:
        source = _module_file(src, "hermes_cli.plugins_context")
        members = {}
        if source is not None:
            for node in ast.parse(source.read_text(encoding="utf-8")).body:
                if isinstance(node, ast.ClassDef) and node.name == "PluginContext":
                    members = {child.name: child for child in node.body if isinstance(child, ast.FunctionDef)}
        exposed = ("hermes_cli.plugins", "PluginContext") in names or "hermes_cli.plugins" in modules
        for key in context["members"]:
            ok = exposed and key in members
            if ok and key == "register_tool":
                args = {a.arg for a in members[key].args.args + members[key].args.kwonlyargs}
                ok = {"name", "toolset", "schema", "handler"} <= args
            report.add(ok or not context["required"], "PluginContext." + key,
                       "" if ok else "선택 표면 미확인. 개발실과 기기 도구 미지원", always=True)
        hooks = _valid_hooks(src) if exposed and "register_hook" in members else set()
        for hook in context.get("optional_hooks", []):
            report.add(True, "PluginContext.register_hook " + hook,
                       "선택 훅 확인" if hook in hooks else "선택 훅 미확인", always=True)
    openrpc = json.loads((src / "apps" / "shared" / "src" / "gateway-contract.openrpc.json").read_text(encoding="utf-8"))
    canonical = {m["name"]: m for m in openrpc.get("x-canonical-methods", [])}
    legacy = {m["name"]: m for m in openrpc.get("methods", [])}
    ledger_doc = json.loads((src / "tests" / "hermes_cli" / "serve_handler_ledger.json").read_text(encoding="utf-8"))
    ledger_rows = ledger_doc.get("handlers", []) if isinstance(ledger_doc, dict) else ledger_doc
    ledger = {row["handler"]: row.get("decision") for row in ledger_rows if row.get("kind") == "rpc"}
    for method in surface["gateway"]["methods"]:
        name, required = method["name"], bool(method["required"])
        spec = canonical.get(name) or legacy.get(name)
        if spec is None:
            report.add(not required, f"method {name} 명세", "OpenRPC 명세에 없음" + ("" if required else "(선택 표면: 그 기능만 지원 안 함)"), always=not required)
            continue
        params_schema = spec["params"][0]["schema"] if spec.get("params") else {"type": "object", "additionalProperties": False}
        errors = validate(method["sample_params"], params_schema, openrpc)
        report.add(not errors, f"method {name} 표본 파라미터", f"OpenRPC 명세 불일치 {len(errors)}건")
        decision = ledger.get(name)
        if required:
            report.add(decision in DECIDED, f"method {name} 장부", "authority·keep-host-wide 결정 없음")
        else:
            report.add(True, f"method {name} 장부", "선택 표면, " + ("결정됨" if decision in DECIDED else "미결정"), always=True)
    gateway_literals = set().union(*(_source_literals(path) for folder in ("gateway", "tui_gateway")
                                    for path in (src / folder).rglob("*.py")))
    for capability in surface["gateway"]["required_capabilities"]:
        report.add(capability in gateway_literals, f"capability {capability}", "후보 소스에 없음")
    protocol = surface["gateway"]["protocol"]
    report.add(protocol in gateway_literals, f"protocol {protocol}", "후보 소스에 없음")
    subcommands = src / "hermes_cli" / "subcommands"
    cli_literals = _source_literals(subcommands / "gateway.py")
    report.add({"attach", "--json"} <= cli_literals, "cli gateway attach --json", "후보 CLI에 없음")
    memory_literals = _source_literals(subcommands / "memory.py")
    machines = _machines_json_commands(src)
    for item in surface.get("cli", []):
        if item["argv"][0] == "machines":
            ok = item["argv"][1] in machines
            optional = "" if item["required"] else "(선택)"
            report.add(ok or not item["required"], f"cli {item['name']}", ("있음" if ok else "없음") + optional, always=True)
        elif item["argv"][0] == "memory":
            report.add(item["argv"][1] in memory_literals, f"cli {item['name']}", "후보 CLI에 없음")
    chat_launch = _module_file(src, "hermes_cli.chat_launch")
    report.add(chat_launch is not None and _defines(chat_launch, "hermes_command"), "cli hermes_command(argv)", "공개 hermes_command가 없음")


# -- 실제 시나리오 --------------------------------------------------------------------------------------------------
class Api:
    def __init__(self, base: str, cookie: str, timeout: float = 60.0) -> None:
        self.base = base.rstrip("/")
        self.cookie = cookie
        self.timeout = timeout

    def call(self, method: str, path: str, body: Any = None, query: dict[str, str] | None = None) -> tuple[int, Any]:
        url = self.base + (path if path.startswith("/api/") else PLUGIN_PREFIX + path)
        if query:
            url += "?" + urllib.parse.urlencode(query)
        data = json.dumps(body).encode() if body is not None else None
        request = urllib.request.Request(url, data=data, method=method, headers={
            "Accept": "application/json", "Content-Type": "application/json", "Cookie": self.cookie})
        try:
            with urllib.request.urlopen(request, timeout=self.timeout) as response:
                raw = response.read()
                return response.status, json.loads(raw) if raw else None
        except urllib.error.HTTPError as exc:
            raw = exc.read()
            try:
                return exc.code, json.loads(raw) if raw else None
            except ValueError:
                return exc.code, None
        except (urllib.error.URLError, OSError, TimeoutError):
            return 0, None


def login(base: str, username: str, password: str) -> str:
    """비밀번호 로그인으로 세션 쿠키를 받는다(계약 1.2절). 쿠키는 메모리에만 둔다."""
    jar = http.cookiejar.CookieJar()
    opener = urllib.request.build_opener(urllib.request.HTTPCookieProcessor(jar))
    body = json.dumps({"provider": "basic", "username": username, "password": password, "next": ""}).encode()
    request = urllib.request.Request(base.rstrip("/") + "/auth/password-login", data=body, method="POST",
                                     headers={"Content-Type": "application/json", "Accept": "application/json"})
    with opener.open(request, timeout=30) as response:
        if response.status != 200:
            raise ValueError("로그인 실패")
    return "; ".join(f"{c.name}={c.value}" for c in jar)


def wait_until(check: Callable[[], Any], timeout: float, interval: float = 0.5) -> Any:
    end = time.monotonic() + timeout
    while time.monotonic() < end:
        value = check()
        if value:
            return value
        time.sleep(interval)
    return None


def completed_reply(items: list[dict], delivery_id: str) -> dict | None:
    return next((m for m in items if m.get("delivery_id") == delivery_id
                 and m.get("author_kind") == "agent" and m.get("state") == "completed"), None)


def _b64(data: bytes) -> str:
    return base64.b64encode(data).decode("ascii")


def _error_code(body: Any) -> Any:
    error = body.get("error") if isinstance(body, dict) else None
    return error.get("code") if isinstance(error, dict) else None


def check_agent_photo(api: Api, report: Report, employee: str) -> None:
    """직원 사진 저장·조회·교체·삭제(계약 6절 직원 사진). 접근값·봉인값은 메모리의 무작위 바이트이고 출력하지 않는다."""
    path = f"/agents/{employee}/photo"
    access = _b64(secrets.token_bytes(32))
    first = _b64(secrets.token_bytes(64))
    second = _b64(secrets.token_bytes(96))

    def read() -> tuple[int, Any]:
        status_, body = api.call("POST", path + "/read", {"access": access})
        return status_, (body.get("sealed", "missing") if isinstance(body, dict) else "missing")

    status, sealed = read()
    report.add(status == 200 and sealed is None, "직원 사진: 빈 조회", f"HTTP {status}")
    status, body = api.call("PUT", path, {"access": access, "sealed": first})
    report.add(status == 200 and isinstance(body, dict) and body.get("ok") is True, "직원 사진: 저장", f"HTTP {status}")
    status, sealed = read()
    report.add(status == 200 and sealed == first, "직원 사진: 조회(저장한 값과 일치)", f"HTTP {status}")
    status, body = api.call("PUT", path, {"access": access, "sealed": second})
    report.add(status == 200 and isinstance(body, dict) and body.get("ok") is True, "직원 사진: 교체", f"HTTP {status}")
    status, sealed = read()
    report.add(status == 200 and sealed == second, "직원 사진: 조회(교체한 값과 일치)", f"HTTP {status}")
    status, body = api.call("DELETE", path, {"access": access})
    report.add(status == 200 and isinstance(body, dict) and body.get("ok") is True, "직원 사진: 삭제", f"HTTP {status}")
    status, sealed = read()
    report.add(status == 200 and sealed is None, "직원 사진: 삭제 뒤 빈 조회", f"HTTP {status}")
    if status != 200 or sealed is not None:
        api.call("DELETE", path, {"access": access})  # 남은 사진이 없게 한 번 더 지운다
    missing = "hejo-compat-missing-" + secrets.token_hex(4)
    status, body = api.call("POST", f"/agents/{missing}/photo/read", {"access": access})
    report.add(status == 404 and _error_code(body) == "profile_not_found", "직원 사진: 없는 직원 404 profile_not_found", f"HTTP {status}")
    status, body = api.call("POST", path + "/read", {"access": _b64(secrets.token_bytes(31))})
    report.add(status == 400 and _error_code(body) == "invalid_value", "직원 사진: 잘못된 접근값 400 invalid_value", f"HTTP {status}")


def check_vision(api: Api, report: Report, tid: str, send: Callable, reply_done: Callable) -> None:
    # -I 실행에서도 같은 폴더의 대역과 합성 입력을 공유한다.
    sys.path.insert(0, str(Path(__file__).resolve().parent))
    try:
        from fake_model_server import VISION_PNGS, VISION_QUESTION, VISION_REPLY
    finally:
        sys.path.pop(0)

    label = "이미지 두 장과 질문 전달(native)"
    ids = []
    for index, png in enumerate(VISION_PNGS):
        status, image = api.call("POST", f"/topics/{tid}/attachments",
                                 {"name": f"vision-{index}.png", "mime": "image/png", "data_base64": png})
        if status != 201 or not (image or {}).get("id"):
            report.add(False, label, f"첨부 올리기 HTTP {status}")
            return
        ids.append(image["id"])
    status, sent = send(VISION_QUESTION, attachments=ids)
    if status != 201 or not (sent or {}).get("deliveries"):
        report.add(False, label, f"전달 실패 HTTP {status}")
        return
    answer = wait_until(lambda: reply_done(sent), 120)
    report.add(bool(answer) and (answer.get("text") or "").strip() == VISION_REPLY,
               label, "이미지 확인 응답 불일치" if answer else "완료 응답 없음")


def check_device(api: Api, report: Report, pid: str, employee: str, toolsets: list[dict]) -> None:
    """후보가 등록한 도구의 실제 왕복을 확인한다. 앱 대역은 파일을 읽지 않고 난수만 돌려준다."""
    if not any(item.get("name") == "hejo_device" for item in toolsets):
        report.add(True, "기기 도구 선택 표면", "미지원. 툴셋 없음, 호출 미검증", always=True)
        return
    status, data = api.call("PUT", f"/agents/{employee}/toolsets/hejo_device", {"enabled": True})
    if not report.add(status == 200 and (data or {}).get("enabled") is True, "hejo_device 활성화", f"HTTP {status}"):
        return
    status, topic = api.call("POST", f"/projects/{pid}/topics", {"title": "기기 도구 검사"})
    if not report.add(status == 201, "기기 검사 주제", f"HTTP {status}"):
        return
    tid = topic["id"]
    path = f"/topics/{tid}/messages"
    channel = secrets.token_hex(32)
    poll = {"action": "poll", "channel": channel, "profiles": [employee], "workspace": "auto"}
    try:
        status, sent = api.call("POST", path, {"text": "[[hejo_device]]", "to": [employee], "device_channel": channel})
        if not report.add(status == 201, "기기 검사 전달", f"HTTP {status}"):
            return
        delivery = sent["deliveries"][0]["id"]
        def progress():
            request = (api.call("POST", "/device", poll)[1] or {}).get("request")
            if request:
                return request
            reply = completed_reply((api.call("GET", path)[1] or {}).get("items", []), delivery)
            return {"refusal": reply.get("text")} if reply else None

        request = wait_until(progress, 60)
        matched = bool(request) and all(request.get(k) == v for k, v in {
            "profile": employee, "delivery_id": delivery, "topic_id": tid,
            "op": "read", "payload": {"path": "example.txt"},
        }.items())
        reason = (request or {}).get("refusal")
        if reason not in ("unavailable", "denied", "invalid_tool_result"):
            reason = "no_request" if not request else "mismatch"
        if not report.add(matched, "hejo_device 호출(profile_name·session_id·활성 전달)", reason):
            return
        output = secrets.token_hex(16)
        status, result = api.call("POST", "/device", {"action": "result", "channel": channel, "id": request["id"],
                                                      "ok": True, "output": output, "error": ""})
        if not report.add(status == 200 and (result or {}).get("accepted") is True, "기기 결과 수신", f"HTTP {status}"):
            return
        reply = wait_until(lambda: completed_reply((api.call("GET", path)[1] or {}).get("items", []), delivery), 60)
        report.add(((reply or {}).get("text") or "").strip() == output, "hejo_device 모델 회신", "대역 결과 불일치")
    finally:
        api.call("POST", "/device", {"action": "close", "channel": channel})


def _version(text: Any) -> tuple[int, ...]:
    parts = str(text or "").lstrip("vV").split("+")[0].split("-")[0].split(".")
    return tuple(int(p) for p in parts[:3]) if len(parts) >= 3 and all(p.isdigit() for p in parts[:3]) else ()


def check_voice(api: Api, report: Report, employee: str) -> None:
    """헤드 음성대화: 음성 턴의 모델, 재시작 없는 설정 반영, 프로필마다 다른 계정 방식, 되돌리기(T-09).
    실제 통화는 열지 않는다. 세션 요청도 보내지 않는다."""
    version = ((api.call("GET", "/health")[1] or {}).get("hermes") or {}).get("version")
    if _version(version) < (1, 0, 4):
        report.add(True, "헤드 음성대화 선택 표면", "미지원. Hermes 1.0.4 미만이거나 버전 미확인", always=True)
        return
    status, head = api.call("GET", "/head")
    status, head = api.call("PUT", "/head", {"profile": employee, "revision": (head or {}).get("revision", 0)})
    if not report.add(status == 200 and bool((head or {}).get("project_id")), "음성: 헤드 지정", f"HTTP {status}"):
        return

    def live(profile: str) -> dict[str, Any]:
        code, data = api.call("GET", "/api/audio/voice-live/status", query={"profile": profile})
        return ((data or {}).get("engines") or {}).get("gpt-live") or {} if code == 200 else {}

    status, before = api.call("GET", "/head/voice")
    report.add(status == 200 and (before or {}).get("auth") == "auto" and before.get("ready") is False, "음성: 켜기 전 상태", f"HTTP {status}")
    voice_model = "hejo-fake-voice"
    status, on = api.call("PUT", "/head/voice", {"model": {"provider": "custom", "id": voice_model}, "voice": "maple",
                                                 "instructions": "짧게"})
    if not report.add(status == 200 and (on or {}).get("ready") is True, "음성: 켜기(atomic_config_write)", f"HTTP {status}"):
        return
    # 재시작 없이 새 값이 읽히고, 다른 프로필은 그대로다. 로그인이 없으므로 준비된 상태는 아니다.
    mine, other = live(employee), live("default")
    report.add(mine.get("auth") == "subscription" and mine.get("available") is False and mine.get("voice") == "maple",
               "음성: 상태가 헤드 프로필의 새 값을 읽음(재시작 없음)", f"auth={mine.get('auth')} available={mine.get('available')}")
    report.add(other.get("auth") == "auto", "음성: 다른 프로필의 계정 방식은 그대로", f"auth={other.get('auth')}")
    status, topic = api.call("POST", f"/projects/{head['project_id']}/topics", {"title": "음성대화 검사"})
    if not report.add(status == 201, "음성: 관제실 주제", f"HTTP {status}"):
        return
    path = f"/topics/{topic['id']}/messages"

    def ask(voice: dict[str, Any] | None) -> str:
        code, sent = api.call("POST", path, {"text": "어느 모델이야 [[model]]", "to": [employee], **({"voice": voice} if voice else {})})
        if code != 201:
            return f"HTTP {code}"
        delivery = sent["deliveries"][0]["id"]
        reply = wait_until(lambda: completed_reply((api.call("GET", path)[1] or {}).get("items", []), delivery), 120)
        return ((reply or {}).get("text") or "답 없음").strip()

    plain, fast, deep, again = ask(None), ask({"route": "fast", "context": "사용자: 안녕"}), ask({"route": "deep"}), ask(None)
    main = plain.split(" ")[0]
    report.add(main.startswith("HEJO_MODEL=") and main != f"HEJO_MODEL={voice_model}", "음성: 글 전달은 헤드의 원래 모델", plain)
    report.add(fast.split(" ")[0] == f"HEJO_MODEL={voice_model}", "음성: 빠른 답은 음성 모델(prompt.submit voice_turn)", fast, always=True)
    report.add(fast.split(" ")[1:] != plain.split(" ")[1:], "음성: 빠른 답은 헤드의 추론 설정을 쓰지 않음", f"글 {plain} / 빠른 답 {fast}")
    report.add(deep == plain, "음성: 고급 답은 헤드의 원래 모델·추론", deep, always=True)
    report.add(again == plain, "음성: 다음 글 전달은 원래 모델로 돌아옴", again)
    status, off = api.call("DELETE", "/head/voice")
    restored = (off or {}).get("voice") or {}
    report.add(status == 200 and restored.get("auth") == "auto" and restored.get("model") is None and restored.get("restorable") is False,
               "음성: 끄기로 켜기 전 값 복귀", f"HTTP {status}")
    report.add(live(employee).get("auth") == "auto", "음성: 되돌린 값을 Hermes가 기본값으로 읽음", f"auth={live(employee).get('auth')}")


def run_head(api: Api, report: Report, workspace: Path, employee: str) -> None:
    """운영과 같은 배치(웹앱과 게이트웨이가 다른 프로세스)에서 헤드가 직원에게 일을 넘기는지 본다."""
    status, _ = api.call("POST", "/hire", {"template": "developer", "name": employee, "display_name": "시험 직원"})
    if not report.add(status == 201, "헤드 전달: 직원 고용", f"HTTP {status}"):
        return
    head = "default"
    revision = (api.call("GET", "/head")[1] or {}).get("revision")
    status, state = api.call("PUT", "/head", {"profile": head, "revision": revision})
    if not report.add(status == 200 and (state or {}).get("profile") == head, "헤드 전달: 헤드 지정", f"HTTP {status}"):
        return
    workspace.mkdir(parents=True, exist_ok=True)
    status, project = api.call("POST", "/projects", {"name": "헤드 검사", "members": [head, employee], "lead": employee,
                                                     "workspace_path": str(workspace)})
    if not report.add(status == 201, "헤드 전달: 프로젝트", f"HTTP {status}"):
        return
    pid = project["id"]
    status, started = api.call("POST", f"/projects/{pid}/topics/start",
                               {"text": f"[[hejo_head:{pid}:{employee}]]", "to": [head]})
    if not report.add(status == 201, "헤드 전달: 헤드에게 보내기", f"HTTP {status}"):
        return

    def replies(topic_id: str) -> list[dict]:
        items = (api.call("GET", f"/topics/{topic_id}/messages", query={"limit": "50"})[1] or {}).get("items", [])
        return [m for m in items if m.get("author_kind") == "agent" and m.get("state") == "completed"]

    origin = started["topic"]["id"]
    answer = ((wait_until(lambda: replies(origin), 120) or [{}])[0].get("text") or "답 없음").strip()
    if not report.add(answer == "hejo_head:ok", "헤드 전달: hejo_head가 웹앱의 본체에 닿음", answer[:80]):
        return

    def handed() -> list[dict]:
        topics = (api.call("GET", f"/projects/{pid}/topics")[1] or {}).get("items", [])
        return [m for topic in topics if topic["id"] != origin for m in replies(topic["id"])]

    report.add(bool(wait_until(handed, 120)), "헤드 전달: 직원이 받아 답함", "직원 답 없음")
    report.add(bool(wait_until(lambda: len(replies(origin)) > 1, 120)), "헤드 전달: 결과가 헤드에게 돌아옴", "보고 답 없음")


def check_answered_customer(api: Api, report: Report, pid: str, employee: str, seed_cmd: list[str]) -> None:
    """HEJO에서 답한 고객의 주제를 지운 뒤 새 카드가 오면 다시 나타나는가. Hermes가 이어받은 세션의 `source`를 바꾸므로 id로 찾는다(계약 6절)."""

    def seed(n: int) -> str:
        done = subprocess.run([*seed_cmd, str(n)], capture_output=True, text=True, timeout=120)
        return done.stdout.strip() if done.returncode == 0 else f"종료 {done.returncode}"

    def found() -> dict[str, Any] | None:
        status, page = api.call("GET", f"/projects/{pid}/topics", query={"filter": "all", "limit": "50"})
        items = (page or {}).get("items", []) if status == 200 else []
        return next((t for t in items if (t.get("origin") or {}).get("hermes_session_id", "").endswith("b1")), None)

    def messages(topic_id: str) -> list[dict[str, Any]]:
        status, page = api.call("GET", f"/topics/{topic_id}/messages", query={"limit": "50"})
        return (page or {}).get("items", []) if status == 200 else []

    before = seed(1)
    topic = wait_until(found, 30)
    if not report.add(bool(topic), "답할 고객 세션 발견", before):
        return
    api.call("POST", f"/topics/{topic['id']}/messages", {"text": "승인", "to": [employee]})
    answered = wait_until(lambda: any(m.get("author_kind") != "user" and not m.get("card") and m.get("state") == "completed"
                                      for m in messages(topic["id"])), 90)
    status, _ = api.call("DELETE", f"/topics/{topic['id']}")
    report.add(bool(answered) and status == 200, "답한 고객 주제 삭제", f"HTTP {status}")
    after = seed(2)
    report.add(after == "source=desktop", "HEJO에서 답한 고객 세션의 source가 desktop으로 바뀜", after)
    again = wait_until(found, 30)
    cards = [m for m in messages(again["id"]) if m.get("card")] if again else []
    report.add(bool(again) and again["id"] != topic["id"] and again["origin"]["source"] == "instagram" and len(cards) == 1,
               "답한 고객의 새 카드가 새 주제로 옴", f"카드 {len(cards)}개")


def run_scenario(api: Api, report: Report, seed_cmd: list[str] | None, workspace: Path, employee: str) -> None:
    status, health = api.call("GET", "/health")
    report.add(status == 200 and isinstance(health, dict), "마운트 /health", f"HTTP {status}")
    status, hired = api.call("POST", "/hire", {"template": "developer", "name": employee, "display_name": "시험 직원"})
    report.add(status == 201, "관리: 고용(profiles.create·툴셋·스킬)", f"HTTP {status}")
    status, agents = api.call("GET", "/agents")
    report.add(status == 200 and employee in [a["profile"] for a in (agents or {}).get("items", [])], "관리: 직원 목록(profiles.list)", f"HTTP {status}")
    workspace.mkdir(parents=True, exist_ok=True)
    status, project = api.call("POST", "/projects", {"name": "호환 검사", "members": [employee], "lead": employee, "workspace_path": str(workspace)})
    if not report.add(status == 201, "프로젝트 만들기(작업 폴더·Hermes 프로젝트 등록)", f"HTTP {status}"):
        return
    pid = project["id"]
    status, started = api.call("POST", f"/projects/{pid}/topics/start", {"text": "안녕 [[tool]]", "to": [employee]})
    if not report.add(status == 201, "주제 시작(session.create·prompt.submit)", f"HTTP {status}"):
        return
    tid = started["topic"]["id"]

    def reply_done(sent: dict) -> dict[str, Any] | None:
        status_, page = api.call("GET", f"/topics/{tid}/messages", query={"limit": "50"})
        if status_ != 200:
            return None
        return completed_reply(page.get("items", []), sent["deliveries"][0]["id"])

    def pending(kind: str) -> dict[str, Any] | None:
        status_, data = api.call("GET", "/pending", query={"topic_id": tid, "kind": kind})
        items = (data or {}).get("items", []) if status_ == 200 else []
        return items[0] if items else None

    def running() -> bool:
        status_, page = api.call("GET", f"/topics/{tid}/messages", query={"limit": "50"})
        return status_ == 200 and any(m.get("state") == "streaming" for m in page.get("items", []))

    def idle() -> bool:
        return wait_until(lambda: not running(), 120) is not None or not running()

    first = wait_until(lambda: reply_done(started), 120)
    report.add(bool(first) and first.get("state") == "completed", "스트리밍 답 완료", "완료 응답 없음")
    activities = (first or {}).get("activities") or []
    report.add(any(a.get("name") == "terminal" for a in activities), "도구 활동(tool.start·tool.complete)", f"활동 {len(activities)}개")

    def send(text: str, **extra: Any) -> tuple[int, Any]:
        return api.call("POST", f"/topics/{tid}/messages", {"text": text, "to": [employee], **extra})

    check_vision(api, report, tid, send, reply_done)
    status, _ = send("지워 줘 [[approve]]")
    item = wait_until(lambda: pending("approval"), 90)
    if report.add(bool(item) and status == 201, "허락 요청(approval.request)", f"HTTP {status}"):
        status, _ = api.call("POST", f"/pending/{item['id']}/respond", {"choice": "deny"})
        report.add(status == 200, "허락 응답(approval.respond)", f"HTTP {status}")
    idle()
    status, _ = send("물어봐 [[clarify]]")
    item = wait_until(lambda: pending("question"), 90)
    if report.add(bool(item), "질문(clarify.request)", ""):
        qid = item["questions"][0]["qid"]
        status, _ = api.call("POST", f"/pending/{item['id']}/respond", {"answers": {qid: item["questions"][0]["choices"][0]}})
        report.add(status == 200, "질문 응답(clarify.respond)", f"HTTP {status}")
    idle()
    status, _ = send("길게 [[slow]]")
    wait_until(running, 30)
    time.sleep(2)
    status, steered = send("짧게 해 주세요", mode="steer")
    report.add(status == 201, "끼워 넣기(session.steer)", f"HTTP {status}")
    time.sleep(1)
    status, interrupted = api.call("POST", f"/topics/{tid}/interrupt", {})
    report.add(status == 200 and bool((interrupted or {}).get("interrupted")), "중단(session.interrupt)", f"HTTP {status}")
    idle()
    status, settings = api.call("PUT", f"/topics/{tid}/agents/{employee}/settings", {"reasoning": "High", "permission": "Ask"})
    report.add(status == 200 and (settings or {}).get("reasoning", {}).get("value") == "High", "설정 저장(추론·허용)", f"HTTP {status}")
    status, models = api.call("GET", "/models", query={"agent": employee})
    model_items = (models or {}).get("models", []) if status == 200 else []
    report.add(bool(model_items), "모델 목록(model.options)", f"HTTP {status} {len(model_items)}개")
    current = (models or {}).get("current") or {}
    other = next((m for m in model_items if (m.get("provider"), m.get("id")) != (current.get("provider"), current.get("id"))), None)
    if other:
        status, applied = api.call("PUT", f"/topics/{tid}/agents/{employee}/settings", {"model": {"provider": other["provider"], "id": other["id"]}})
        report.add(status == 200, "설정 저장(모델)", f"HTTP {status}")
    status, sent = send("설정 뒤 한 번 더")
    after = status == 201 and wait_until(lambda: reply_done(sent), 120)
    report.add(bool(after), "설정 뒤 새 전달 완료", f"HTTP {status}, 새 전달 완료 미확인")
    status, settings = api.call("GET", f"/topics/{tid}/agents/{employee}/settings")
    applied_ok = status == 200 and all((settings or {}).get(k, {}).get("applied") is not False for k in ("model", "reasoning"))
    report.add(applied_ok, "설정 적용(session.mutate model·reasoning, config.set yolo)", f"HTTP {status}")
    moved = workspace.parent / (workspace.name + "-moved")
    moved.mkdir(exist_ok=True)
    status, _ = api.call("PATCH", f"/projects/{pid}", {"workspace_path": str(moved)})
    report.add(status == 200, "작업 폴더 이동(session.mutate workspace)", f"HTTP {status}")
    status, compressed = api.call("POST", f"/topics/{tid}/agents/{employee}/compress", {})
    report.add(status == 200, "대화 압축(session.mutate compress)", f"HTTP {status}")
    png = base64.b64encode(bytes.fromhex("89504e470d0a1a0a0000000d49484452000000010000000108060000001f15c4890000000d49444154789c6300010000000500010d0a2db40000000049454e44ae426082")).decode()
    status, image = api.call("POST", f"/topics/{tid}/attachments", {"name": "a.png", "mime": "image/png", "data_base64": png})
    status2, doc = api.call("POST", f"/topics/{tid}/attachments", {"name": "n.txt", "mime": "text/plain", "data_base64": base64.b64encode(b"hello").decode()})
    if report.add(status == 201 and status2 == 201, "첨부 올리기", f"HTTP {status}/{status2}"):
        status, sent = send("첨부를 보세요", attachments=[image["id"], doc["id"]])
        last = status == 201 and wait_until(lambda: reply_done(sent), 120)
        report.add(status == 201 and bool(last), "첨부 전달(image.attach_bytes·file.attach)", f"HTTP {status}")
    status, context = api.call("GET", f"/topics/{tid}/agents/{employee}/context")
    report.add(status == 200, "컨텍스트 사용량", f"HTTP {status}")
    # 관리 기능
    status, config = api.call("GET", f"/agents/{employee}/config")
    report.add(status == 200 and isinstance(config, dict) and "approvals" in config, "관리: 직원 설정 읽기(hermes_cli.config)", f"HTTP {status}")
    status, config = api.call("PUT", f"/agents/{employee}/config", {"reasoning": "low", "approvals": {"mode": "manual", "timeout": 120}})
    report.add(status == 200 and (config or {}).get("reasoning") == "low" and (config or {}).get("approvals", {}).get("timeout") == 120,
               "관리: 직원 설정 쓰기(atomic_config_write)", f"HTTP {status}")
    toolsets = (config or {}).get("toolsets") or []
    check_device(api, report, pid, employee, toolsets)
    if toolsets:
        target = toolsets[0]
        status, flipped = api.call("PUT", f"/agents/{employee}/toolsets/{target['name']}", {"enabled": not target["enabled"]})
        report.add(status == 200 and (flipped or {}).get("enabled") == (not target["enabled"]), "관리: 툴셋 켜기·끄기(profiles.describe·configure)", f"HTTP {status}")
    else:
        report.add(False, "관리: 툴셋 목록(profiles.describe)", "툴셋이 비었음")
    skills = (config or {}).get("skills") or []
    if skills:
        target = skills[0]
        status, flipped = api.call("PUT", f"/agents/{employee}/skills/{target['name']}", {"enabled": not target["enabled"]})
        report.add(status == 200 and (flipped or {}).get("enabled") == (not target["enabled"]), "관리: 스킬 켜기·끄기(find_all_skills·skills.disabled)", f"HTTP {status}")
    else:
        report.add(False, "관리: 스킬 목록(find_all_skills)", "스킬이 비었음")
    if model_items:
        # 직원 기본 모델은 이름 있는 제공자의 모델로 바꾼다(이름 없는 `custom` 끝점은 Hermes가 base_url 없이 프로필에 고정하지 않는다)
        target = next((m for m in model_items if m.get("provider") not in ("custom", current.get("provider"))), other or model_items[0])
        status, _ = api.call("PUT", f"/agents/{employee}/config", {"model": {"provider": target["provider"], "id": target["id"]}})
        if status == 409:
            status, _ = api.call("PUT", f"/agents/{employee}/config", {"model": {"provider": target["provider"], "id": target["id"]}, "confirm": True})
        report.add(status == 200, "관리: 직원 기본 모델(profiles.configure, 비싼 모델 확인)", f"HTTP {status}")
    check_agent_photo(api, report, employee)
    # 고객 채널(공개 저장 인터페이스로 만든 가짜 메시징 세션)
    if seed_cmd:
        status, _ = api.call("PUT", f"/projects/{pid}/customer-channel", {"profile": employee, "sources": ["instagram"]})
        report.add(status == 200, "고객 채널 연결", f"HTTP {status}")
        time.sleep(1.2)  # connected_at(초 단위) 뒤의 행이 되게
        seeded = subprocess.run([*seed_cmd, str(moved)], capture_output=True, text=True, timeout=120)
        report.add(seeded.returncode == 0, "고객 세션 씨앗(공개 저장 API, 압축 계보 2구간·요약 행·중복 uid·카드)", f"종료 {seeded.returncode}")

        def customer_topic() -> dict[str, Any] | None:
            status_, page = api.call("GET", f"/projects/{pid}/topics", query={"filter": "all", "limit": "50"})
            items = (page or {}).get("items", []) if status_ == 200 else []
            return next((t for t in items if t.get("origin")), None)

        topic = wait_until(customer_topic, 30)
        if report.add(bool(topic), "고객 세션 발견(open_persistence_reader·list_sessions·lineage)", ""):
            status, page = api.call("GET", f"/topics/{topic['id']}/messages", query={"limit": "50"})
            cards = [m for m in (page or {}).get("items", []) if m.get("card")]
            texts = [m for m in (page or {}).get("items", []) if m.get("author_kind") != "user" and not m.get("card")]
            report.add(len(cards) == 1, "고객 카드 가져오기(read_transcript·중복 uid 제거)", f"카드 {len(cards)}개")
            report.add(len(texts) == 1, "고객 글 가져오기(요약 행 제외)", f"글 {len(texts)}개")
            status, sent = api.call("POST", f"/topics/{topic['id']}/messages", {"text": "승인", "to": [employee]})
            ok = status == 201 and wait_until(lambda: (lambda s, p: s == 200 and any(
                m.get("author_kind") != "user" and m.get("state") == "completed" and not m.get("card") and m.get("seq", 0) > 2
                for m in (p or {}).get("items", [])))(*api.call("GET", f"/topics/{topic['id']}/messages", query={"limit": "50"})), 90)
            report.add(bool(ok), "고객 세션 이어 쓰기(뿌리 id session.resume)", f"HTTP {status}")
        check_answered_customer(api, report, pid, employee, [*seed_cmd, str(moved)])
    check_voice(api, report, employee)
    status, health = api.call("GET", "/health")
    hermes = (health or {}).get("hermes") if isinstance(health, dict) else None
    report.add(status == 200 and isinstance(hermes, dict) and hermes.get("status") == "ok", "/health hermes.status == ok",
               f"HTTP {status}, 호환 상태 미확인")
    report.add(isinstance(hermes, dict) and isinstance(hermes.get("version"), str), "/health hermes.version", "버전 문자열 없음")


def run_agent_tools(api: Api, report: Report, workspace: Path, employee: str, binary: Path) -> None:
    """새 직원·새 주제에서만 검사한다. 모델 로그는 각 호출 구간만 읽는다."""
    root = Path(os.environ["HOME"]).resolve()
    home = root / ".hermes/profiles" / employee
    log = root.parent / "model.log"
    if (not root.parent.match("hcc.*") or root.parent.parent != Path("/tmp").resolve()
            or workspace.resolve() != root / "work/agent-tools" or employee != "hejo-tools"
            or not binary.resolve().is_relative_to(root.parent) or home.exists()):
        raise ValueError("isolated runtime required")
    workspace.mkdir()
    for side in ("left", "right"):
        (workspace / f"hejo-{side}.txt").write_text("HEJO" + side.upper(), encoding="utf-8")
    status, _ = api.call("POST", "/hire", {"template": "developer", "name": employee, "display_name": "도구 시험"})
    if not report.add(status == 201, "도구 시험 직원 고용", f"HTTP {status}"):
        return
    # 이 경로만 후보 가상 환경에서 실행한다. 상한은 후보 기본값을 유지한다.
    import yaml
    config = home / "config.yaml"
    if home.is_symlink() or config.is_symlink() or not config.resolve().is_relative_to(root):
        raise ValueError("profile isolation")
    settings = yaml.safe_load(config.read_text(encoding="utf-8"))
    settings.setdefault("delegation", {})["gateway_mode"] = "inline"
    config.write_text(yaml.safe_dump(settings, sort_keys=False), encoding="utf-8")
    status, project = api.call("POST", "/projects", {"name": "직원 도구 검사", "members": [employee],
                                                    "lead": employee, "workspace_path": str(workspace)})
    if not report.add(status == 201, "도구 시험 프로젝트", f"HTTP {status}"):
        return

    def enable(name: str, value: bool) -> bool:
        code, data = api.call("PUT", f"/agents/{employee}/toolsets/{name}", {"enabled": value})
        return report.add(code == 200 and data.get("enabled") is value, f"{name} enabled={value}", f"HTTP {code}")

    def hook(step: str) -> bool:
        command = [sys.executable, "-I", str(Path(__file__).with_name("compat_hooks.py")), step,
                   str(home), str(workspace), "--hermes-bin", str(binary)]
        result = subprocess.run(command, env={**os.environ, "HERMES_HOME": str(home)}, timeout=45,
                                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        return report.add(result.returncode == 0, f"직원 훅 {step}", f"종료 {result.returncode}")

    def probe(marker: str, hidden: bool = False) -> bool:
        offset = log.stat().st_size
        code, sent = api.call("POST", f"/projects/{project['id']}/topics/start",
                              {"text": "HEJO_" + marker, "to": [employee]})
        if code != 201:
            return report.add(False, marker, f"HTTP {code}")

        def reply():
            status, page = api.call("GET", f"/topics/{sent['topic']['id']}/messages", query={"limit": "50"})
            if status == 200:
                return completed_reply(page["items"], sent["deliveries"][0]["id"])
            return None

        answer = wait_until(reply, 150) or {}
        with log.open("rb") as stream:
            stream.seek(offset)
            fields = stream.read().decode("utf-8").split()
        expected = marker + ("_HIDDEN" if hidden else "_OK")
        # 제목 생성 요청에도 같은 사용자 글이 담길 수 있다. 전달 ID에 연결된 답과 대조한다.
        matched = (answer.get("text") or "").strip() == "HEJO_" + expected
        valid = matched and "scenario=" + expected.lower() in fields
        tool = "execute_code" if marker == "CODE_PAIR" else "delegate_task"
        activities = [a for a in answer.get("activities") or [] if a["name"] == tool]
        valid &= len(activities) == (0 if hidden else 1)
        attempts = fields.count("scenario=" + marker.lower())
        valid &= attempts == (0 if hidden else 1)
        children = sum(f.startswith("scenario=child_") for f in fields)
        if marker == "DELEGATE_10":
            valid &= "overlap=10" in fields and all(
                f"scenario=child_10_{i:02}" in fields for i in range(1, 11))
        elif marker == "DELEGATE_11":
            valid &= children == 0
        return report.add(valid, expected, f"답 일치={matched}, 활동={len(activities)}, 호출={attempts}, 자식 요청={children}")

    if enable("delegation", True):
        probe("DELEGATE_10")
        probe("DELEGATE_11")
    if enable("code_execution", False):
        probe("CODE_PAIR", hidden=True)
    if enable("code_execution", True):
        prepared = hook("prepare")
        if probe("CODE_PAIR") and prepared and hook("verify-unapproved") and hook("approve"):
            if probe("CODE_PAIR"):
                hook("verify")


# -- 글 하나는 한 번만 실행 ------------------------------------------------------------------------------------------
ADMISSION_PROFILE = "default"
ADMISSION_WAIT_SECONDS = 180.0  # 느린 답(약 15초) 둘과 게이트웨이 재기동 뒤 첫 연결까지 넉넉한 상한


def run_admission(plugin: Path, state_file: Path, stage: str, report: Report) -> None:
    """HEJO가 끊긴 글을 같은 전달 번호로 다시 찾아 이어 듣는 근거(계약 2절)를 후보 Hermes에서 본다. 후보 가상 환경에서 돈다.

    제품의 연결 계층(`GatewayPool`)만 쓰고 요청은 여기서 직접 만든다. `check-compat.sh`가 게이트웨이를 다시 켜는 사이에 단계를 나눠 부른다.
    - `running`: 도는 중과 끝난 뒤의 다시 접수, 새 연결에서 이어 듣기. 끝에서 느린 글과 그 뒤에 선 글을 남긴다.
    - `restarted`: 정상 종료 뒤 다시 켠 게이트웨이. 끝에서 같은 두 글을 새로 남긴다.
    - `crashed`: 갑자기 꺼진 뒤 다시 켠 게이트웨이. 결과 모름을 풀면 뒤의 글만 실행된다.
    """
    import asyncio

    sys.path.insert(0, str(plugin))
    from hejo_app.auto_turns import finished_turns, pending_rows
    from hejo_app.hermes_gateway import GatewayPool, RpcError

    asyncio.run(_admission(GatewayPool, RpcError, pending_rows, finished_turns, state_file, stage, report))


async def _admission(open_pool: Any, refusal: Any, pending_rows: Any, finished_turns: Any,
                     state_file: Path, stage: str, report: Report) -> None:
    import asyncio

    saved = json.loads(state_file.read_text(encoding="utf-8")) if state_file.is_file() else {}
    pool = open_pool()
    heard: list[dict[str, Any]] = []

    def text(number: str) -> str:
        return ("[[slow]] " if number.startswith("dlv_compat_slow") else "") + "호환 검사 " + number

    async def submit(number: str, body: str | None = None) -> dict[str, Any]:
        params = {"session_id": stored, "text": body or text(number), "submission_id": number}
        try:
            return await pool.wait(pool.rpc(ADMISSION_PROFILE, "prompt.submit", params)) or {}
        except refusal as exc:
            return {"refused": exc.reason, "field": (exc.data or {}).get("field")}

    async def look() -> dict[str, Any]:
        return await pool.wait(pool.rpc(ADMISSION_PROFILE, "session.resume", {"session_id": stored, "omit_messages": False}))

    async def until(check: Callable[[], Any]) -> Any:
        """`check`가 참인 값을 줄 때까지 기다린다. 상한을 넘기면 None."""
        end = time.monotonic() + ADMISSION_WAIT_SECONDS
        while time.monotonic() < end:
            value = check()
            value = await value if asyncio.iscoroutine(value) else value
            if value:
                return value
            await asyncio.sleep(0.3)
        return None

    def event(kind: str, admission: Any) -> bool:
        return any(e.get("type") == kind and e.get("admission_id") == admission for e in list(heard))

    def pending(snapshot: dict[str, Any], number: str) -> dict[str, Any]:
        return next((row for row in pending_rows(snapshot).values() if row.get("input_id") == number), {})

    def answered(snapshot: dict[str, Any], number: str) -> bool:
        return any(turn.delivery == number and turn.status == "complete" and turn.text.strip() for turn in finished_turns(snapshot))

    def asked(snapshot: dict[str, Any], number: str) -> int:
        """대화 기록에서 이 글의 사용자 행 수. 두 번 실행하면 2가 된다."""
        rows = [row for row in snapshot.get("messages") or [] if isinstance(row, dict) and row.get("role") == "user"
                and not (row.get("display_metadata") or {}).get("model_only")]
        return sum(text(number) in str(row.get("content")) for row in rows)

    def refused(receipt: dict[str, Any]) -> bool:
        return receipt.get("refused") == "admission_conflict" and receipt.get("field") == "request_id"

    def shown(receipt: dict[str, Any]) -> str:
        return "/".join(str(receipt.get(k)) for k in ("status", "outcome", "refused", "field"))

    async def once_finished(number: str, when: str) -> None:
        """끝난 글: 같은 내용이면 끝난 영수증, 다른 내용이면 거절이고 어느 쪽도 실행하지 않는다."""
        same, other = await submit(number), await submit(number, "다른 내용")
        report.add(same.get("status") == "terminal", f"다시 접수: {when} 끝난 글은 terminal 영수증", shown(same))
        report.add(refused(other), f"다시 접수: {when} 내용이 다르면 admission_conflict(request_id)", shown(other))
        await asyncio.sleep(2)  # 새로 실행했다면 대기 목록이나 기록에 나타날 시간
        snapshot = await look()
        report.add(asked(snapshot, number) == 1 and not pending(snapshot, number) and answered(snapshot, number),
                   f"다시 접수: {when} 실행 1번, 답은 기록에 있음", f"사용자 행 {asked(snapshot, number)}개")

    async def leave(slow: str, queued: str) -> None:
        """느린 글을 돌리고 그 뒤에 글 하나를 세워 둔 채 끝낸다."""
        admission = (await submit(slow)).get("admission_id")
        started = await until(lambda: event("message.delta", admission))
        waiting = await submit(queued)
        report.add(bool(started) and waiting.get("status") == "queued", "다시 접수: 도는 글과 줄 선 글을 남김", shown(waiting))

    try:
        if stage == "running":
            stored, _ = await pool.wait(pool.create_session(ADMISSION_PROFILE, "hejo-compat-admission", None))
            state_file.write_text(json.dumps({"session": stored}), encoding="utf-8")
        else:
            stored = saved["session"]
        await pool.wait(pool.subscribe(ADMISSION_PROFILE, stored, heard.append))
        if stage == "running":
            number = "dlv_compat_slow_a"
            first = await submit(number)
            admission = first.get("admission_id")
            await until(lambda: event("message.delta", admission))
            again, other = await submit(number), await submit(number, "다른 내용")
            report.add(bool(admission) and again.get("admission_id") == admission, "다시 접수: 도는 중 같은 내용이면 같은 접수", shown(again))
            report.add(refused(other), "다시 접수: 도는 중 내용이 다르면 admission_conflict(request_id)", shown(other))
            pool.close()
            pool, heard = open_pool(), []
            _, snapshot = await pool.wait(pool.subscribe(ADMISSION_PROFILE, stored, heard.append))
            row = pending(snapshot or {}, number)
            report.add(row.get("status") == "started" and row.get("admission_id") == admission, "이어 듣기: 새 연결의 대기 목록에 도는 글", str(row.get("status")))
            report.add(bool(await until(lambda: event("message.complete", admission))), "이어 듣기: 새 연결이 끝까지 받음", "완료 이벤트 없음")
            await once_finished(number, "같은 게이트웨이에서")
            await leave("dlv_compat_slow_b", "dlv_compat_c")
        elif stage == "restarted":
            await once_finished("dlv_compat_slow_a", "다시 켠 뒤")
            receipts = [await submit(number) for number in ("dlv_compat_slow_b", "dlv_compat_c")]
            print("OBSERVED 다시 접수: 정상 종료 때 돌던 글 " + shown(receipts[0]) + ", 줄 선 글 " + shown(receipts[1]), flush=True)

            async def settled() -> dict[str, Any] | None:
                snapshot = await look()
                return snapshot if all(not pending(snapshot, n) and asked(snapshot, n) for n in ("dlv_compat_slow_b", "dlv_compat_c")) else None

            snapshot = await until(settled) or await look()
            for number, name in (("dlv_compat_slow_b", "돌던 글"), ("dlv_compat_c", "줄 선 글")):
                report.add(asked(snapshot, number) == 1, f"다시 켠 뒤: {name}의 실행 1번",
                           f"사용자 행 {asked(snapshot, number)}개, 대기 {pending(snapshot, number).get('status')}")
            report.add(answered(snapshot, "dlv_compat_c"), "다시 켠 뒤: 줄 선 글의 답을 기록에서 찾음", "답 없음")
            await leave("dlv_compat_slow_d", "dlv_compat_e")
        else:
            snapshot = await look()
            lost = pending(snapshot, "dlv_compat_slow_d")
            report.add(lost.get("status") == "unknown", "갑자기 꺼진 뒤: 돌던 글은 결과 모름(unknown)", str(lost.get("status")))
            again = await submit("dlv_compat_slow_d")
            report.add(again.get("admission_id") == lost.get("admission_id") and again.get("status") == "unknown",
                       "갑자기 꺼진 뒤: 같은 번호로 다시 접수해도 새로 실행하지 않음", shown(again))
            freed = await pool.wait(pool.rpc(ADMISSION_PROFILE, "prompt.resolve_unknown", {
                "session_id": stored, "admission_id": lost.get("admission_id"),
                "execution_generation": lost.get("execution_generation")})) or {}
            report.add(freed.get("status") == "terminal", "갑자기 꺼진 뒤: 결과 모름 풀기(prompt.resolve_unknown)", shown(freed))

            async def behind() -> dict[str, Any] | None:
                snapshot = await look()
                return snapshot if answered(snapshot, "dlv_compat_e") else None

            snapshot = await until(behind) or await look()
            report.add(answered(snapshot, "dlv_compat_e") and asked(snapshot, "dlv_compat_e") == 1, "갑자기 꺼진 뒤: 풀면 뒤의 글이 한 번 실행됨",
                       f"사용자 행 {asked(snapshot, 'dlv_compat_e')}개")
            report.add(asked(snapshot, "dlv_compat_slow_d") == 1 and not pending(snapshot, "dlv_compat_slow_d"),
                       "갑자기 꺼진 뒤: 풀린 글은 다시 실행되지 않음", f"사용자 행 {asked(snapshot, 'dlv_compat_slow_d')}개")
    finally:
        pool.close()


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    sub = parser.add_subparsers(dest="command", required=True)
    static = sub.add_parser("static")
    static.add_argument("--hermes-src", required=True, type=Path)
    static.add_argument("--surface", required=True, type=Path)
    scenario = sub.add_parser("scenario")
    scenario.add_argument("--base", required=True)
    scenario.add_argument("--username", required=True)
    scenario.add_argument("--password-file", required=True, type=Path)
    scenario.add_argument("--workspace", required=True, type=Path)
    scenario.add_argument("--employee", default="hejo-compat")
    scenario.add_argument("--agent-tools", type=Path)
    scenario.add_argument("--head", action="store_true", help="헤드 전달만 확인")
    scenario.add_argument("--seed-cmd", default="", help="JSON 배열: 고객 세션 씨앗 명령(작업 폴더 경로가 마지막 인자로 붙는다)")
    sub.add_parser("attach", help="후보 가상 환경에서 gateway attach 종료 코드만 확인")
    admission = sub.add_parser("admission", help="후보 가상 환경에서 같은 전달 번호의 다시 접수와 이어 듣기를 확인")
    admission.add_argument("--plugin", required=True, type=Path)
    admission.add_argument("--state", required=True, type=Path)
    admission.add_argument("--stage", required=True, choices=("running", "restarted", "crashed"))
    validate_cmd = sub.add_parser("validate-params", help="자체 시험: 선언 파일의 표본 파라미터만 후보 OpenRPC로 검사")
    validate_cmd.add_argument("--hermes-src", required=True, type=Path)
    validate_cmd.add_argument("--surface", required=True, type=Path)
    args = parser.parse_args()
    report = Report()
    stage = "정적 검사"
    try:
        if args.command == "attach":
            stage = "gateway attach"
            from hermes_cli.chat_launch import hermes_command
            argv = hermes_command(["gateway", "attach", "--json"])
            return subprocess.run(argv, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=60).returncode
        if args.command in ("static", "validate-params"):
            run_static(args.hermes_src, args.surface, report)
        elif args.command == "admission":
            stage = "다시 접수 " + args.stage
            run_admission(args.plugin, args.state, args.stage, report)
        else:
            stage = "HEJO 로그인"
            if not args.base.startswith(("http://127.0.0.1:", "http://localhost:")):
                raise SystemExit("대상은 루프백만 허용한다")
            cookie = login(args.base, args.username, args.password_file.read_text(encoding="utf-8").strip())
            stage = "HEJO 시나리오"
            seed = json.loads(args.seed_cmd) if args.seed_cmd else None
            if args.head:
                stage = "헤드 전달"
                run_head(Api(args.base, cookie), report, args.workspace, args.employee)
            elif args.agent_tools:
                stage = "직원 도구"
                run_agent_tools(Api(args.base, cookie), report, args.workspace, args.employee, args.agent_tools)
            else:
                run_scenario(Api(args.base, cookie), report, seed, args.workspace, args.employee)
    except FileNotFoundError as exc:
        name = Path(exc.filename or "").name
        public = {"plugin_api.json", "gateway-contract.openrpc.json", "serve_handler_ledger.json", "hermes_surface.json"}
        report.add(False, stage, f"{name} 누락" if name in public else "필수 파일 누락")
    except Exception as exc:
        # CLI 경계에서는 경로·응답 본문을 포함할 수 있는 예외 메시지와 traceback을 출력하지 않는다.
        report.add(False, stage, f"검사 중단({type(exc).__name__})")
    print(f"SUMMARY {len(report.items) - report.failed()} passed, {report.failed()} failed", flush=True)
    return 1 if report.failed() else 0


if __name__ == "__main__":
    sys.exit(main())
