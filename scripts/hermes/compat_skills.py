"""check-compat.sh --skills: 격리한 실제 Hermes에서 도는 스킬 장터 종단 시험(T7, docs/changes/skill-market/handoff.md 8절).

명령 셋(표준 라이브러리만):
- `public`: 가짜 공개 원문 서버(루프백). 경로표(`routes.json`)대로 답하고, 받은 요청의 경로와 로그인 정보·쿠키 유무만 적는다.
- `prepare`: 임시 HERMES_HOME의 플러그인 사본에서 공개 원문 주소 상수 한 줄만 그 서버로 바꾸고, 시험용 플러그인
  (`PluginLlm` 호출 확인)과 복제본 `optional-skills`의 시험 스킬을 만든다. 게이트웨이를 띄우기 전에 돈다.
- `run --phase main|replaced`: 종단 시험. `replaced`는 플러그인 교체와 재시작 뒤에 `main`이 남긴 값과 대조한다.

기대값은 복제본의 원본 파일, 계약, 시험이 만든 값에서 가져온다. 보고 줄에는 상태 코드·개수·종류만 쓰고 경로·본문·키 값은 쓰지 않는다.
앱이 하는 판단(4.1절 사전 확인·완료 판정, 4.2절 3~5단계)은 같은 규칙을 아래 함수로 옮겨 적은 것이다. 실제 Hermes 응답에서
그 규칙이 요청을 보내지 않는다는 것만 보이며, 앱 코드의 시험(T3)을 대신하지 않는다.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import secrets
import socket
import socketserver
import sqlite3
import subprocess
import sys
import threading
import time
import traceback
from collections import Counter
from datetime import datetime, timedelta, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any, Callable

RAW_LINE = re.compile(r'RAW_BASE\s*=\s*"https://raw\.githubusercontent\.com"\s*')
PROBE_PLUGIN = "hejo_t7_probe"
PRIVATE_MARK = "HEJO_PRIV_MARK_"
PUBLIC_MARK = "HEJO_PUB_MARK_"
FIXTURE_ROOTS = ("hejo-t7-one", "hejo-t7-two", "hejo-t7-new")
TWIN, OWNED = "hejo-twin", "hejo-owned"
EMPLOYEES = {"a": "hejo-sm-a", "b": "hejo-sm-b", "c": "hejo-sm-c", "d": "hejo-sm-d"}
KEY_FILES = (".env", "config.yaml", "auth.json")
RESERVED_NAMES = ("PATH", "PYTHONPATH", "LD_PRELOAD", "HERMES_HOME", "HERMES_CUSTOM_X_API_KEY")
REFERENCED_NAMES = ("HEJO_T7_REF_KEYENV", "HEJO_T7_REF_BRACE")
NEW_KEY, EARLY_KEY, SHARED_KEY = "HEJO_T7_NEW_KEY", "HEJO_T7_EARLY_KEY", "HEJO_T7_SHARED_KEY"
MODEL_KEY_VALUE = "fake-model-key"  # check-compat.sh가 임시 config.yaml의 model.api_key에 넣는 가짜 값
ARCHIVE_DAYS = 30  # Hermes 자동 정리의 보관 기준(curator.archive_after_days 기본값)


# -- 앱 규칙을 옮겨 적은 판단(handoff 4.1·4.2절) ------------------------------------------------------------------
def ledger_entry(ledger: dict, identifier: str, source: str = "") -> dict | None:
    """장부(`hub/sources`의 `installed`)에서 식별자를 찾는다. ClawHub의 짧은 이름만 `clawhub/<이름>`으로 바꿔 찾는다."""
    entry = ledger.get(identifier)
    if entry is None and source == "clawhub" and "/" not in identifier:
        entry = ledger.get("clawhub/" + identifier)
    return entry if isinstance(entry, dict) else None


def precheck(identifier: str, names: list[str], ledger: dict | None, skills: list | None,
             content_status: dict[str, int], source: str = "") -> str:
    """4.1절 사전 확인. `install`일 때만 설치 요청을 보낸다. 하나라도 확인하지 못하면 `unverified`다."""
    if not isinstance(ledger, dict) or not isinstance(skills, list):
        return "unverified"
    entry = ledger_entry(ledger, identifier, source)
    if entry is not None:
        row = next((s for s in skills if s.get("name") == entry.get("name")), None)
        return "already_disabled" if row is not None and row.get("enabled") is False else "already"
    listed = {s.get("name") for s in skills if isinstance(s, dict)}
    if not names or any(not isinstance(name, str) or not name for name in names):
        return "unverified"
    for name in names:
        if name in listed or content_status.get(name) == 200:
            return "name_taken"
        if content_status.get(name) != 404:
            return "unverified"
    return "install"


def verdict(fixed: dict, status: Any, ledger: dict | None, skills: list | None) -> str:
    """4.1절 완료 판정. `done`만 설치 완료다. `fixed`는 시작할 때 고정한 값(식별자·출처·이름·작업 이름·pid)."""
    if not isinstance(ledger, dict) or not isinstance(skills, list):
        return "checking"
    entry = ledger_entry(ledger, fixed["identifier"], fixed.get("source", ""))

    def by_books() -> str | None:
        if entry is None:
            return None
        name = entry.get("name") or fixed["name"]
        row = next((s for s in skills if s.get("name") == name and s.get("provenance") == "hub"), None)
        if row is None:
            return "unlisted"
        return "done" if row.get("enabled") is True else "disabled"

    finished = (isinstance(status, dict) and status.get("name") == fixed["action"] and status.get("pid") == fixed["pid"]
                and status.get("running") is False and type(status.get("exit_code")) is int)
    if not finished:
        # 연결 끊김·재시작·다른 pid: 장부와 목록으로만 판정한다.
        return by_books() or "not_installed"
    if status["exit_code"] != 0:
        return "failed"
    if entry is None:
        return "other_source" if any(s.get("name") == fixed["name"] for s in skills) else "failed"
    return by_books() or "failed"


def key_decision(name: str, requirement: Any, platforms: Any, env: Any) -> str:
    """4.2절 다섯 단계. `save`일 때만 `PUT /api/env`를 보낸다. 확인하지 못한 단계가 있으면 `unverified`다."""
    if not isinstance(requirement, dict) or requirement.get("name") != name:
        return "unverified"
    blocked = requirement.get("blocked", "unverified")
    if blocked is not None:
        return blocked if blocked in ("reserved", "referenced") else "unverified"
    if not isinstance(platforms, list):
        return "unverified"
    for platform in platforms:
        for var in (platform.get("env_vars") or []) if isinstance(platform, dict) else []:
            if isinstance(var, dict) and var.get("key") == name:
                return "messaging"
    if not isinstance(env, dict):
        return "unverified"
    row = env.get(name)
    if row is None:
        return "save"
    if not isinstance(row, dict):
        return "unverified"
    if row.get("provider") or row.get("provider_profiles") or row.get("channel_managed"):
        return "login"
    if row.get("category") == "custom":
        # Hermes는 목록에 없는 이름이 .env에 있으면 custom으로 돌려준다(이 화면에서 넣은 키도 그렇다). 저장 조건은 넓히지 않는다.
        return "set" if row.get("is_set") is True else "unverified"
    if row.get("category") not in ("skill", "tool"):
        return "login"
    return "set" if row.get("is_set") is not False else "save"


# -- 작은 도우미 -------------------------------------------------------------------------------------------------
def sha(data: bytes | str) -> str:
    return hashlib.sha256(data.encode("utf-8") if isinstance(data, str) else data).hexdigest()


def frontmatter_name(text: str) -> str | None:
    """SKILL.md 머리말의 `name`. 머리말이 없으면 `None`."""
    if not text.startswith("---"):
        return None
    block = text[3:].split("\n---", 1)[0]
    for line in block.split("\n"):
        if line.startswith("name:"):
            return line.split(":", 1)[1].strip().strip("\"'") or None
    return None


def has_requirements(text: str) -> bool:
    block = text[3:].split("\n---", 1)[0] if text.startswith("---") else ""
    return any(re.match(r"(required_environment_variables|prerequisites|setup)\s*:", line) for line in block.split("\n"))


def unique_line(text: str) -> str | None:
    """본문에서 한 번만 나오고 따옴표·기호가 없는 가장 긴 줄(도구 결과의 표기 변환에 흔들리지 않게)."""
    body = text[3:].split("\n---", 1)[-1] if text.startswith("---") else text
    lines = [line.strip() for line in body.split("\n")]
    counts = Counter(lines)
    found = [line for line in lines if counts[line] == 1 and 24 <= len(line) <= 160
             and re.fullmatch(r"[A-Za-z0-9 ,.;:()/_-]+", line)]
    return max(found, key=len) if found else None


def tree_hash(folder: Path) -> str:
    if not folder.is_dir():
        return "absent"
    digest = hashlib.sha256()
    for path in sorted(p for p in folder.rglob("*") if p.is_file()):
        digest.update(path.relative_to(folder).as_posix().encode() + b"\0" + path.read_bytes() + b"\0")
    return digest.hexdigest()


def file_hash(path: Path) -> str:
    return sha(path.read_bytes()) if path.is_file() else "absent"


def model_rows(path: Path, offset: int = 0) -> list[dict[str, str]]:
    """가짜 모델 기록에서 `offset` 뒤의 줄을 `키=값` 사전으로 읽는다."""
    if not path.is_file():
        return []
    with path.open("rb") as stream:
        stream.seek(offset)
        text = stream.read().decode("utf-8", "replace")
    return [dict(word.split("=", 1) for word in line.split() if "=" in word) for line in text.splitlines()]


def canonical(value: Any) -> str:
    return json.dumps(value, ensure_ascii=False, sort_keys=True)


def checked_root(root: Path) -> Path:
    """이 도구는 check-compat.sh가 만든 임시 폴더 안에서만 읽고 쓴다."""
    root = root.resolve()
    if root.parent != Path("/tmp").resolve() or not re.fullmatch(r"hcc\.[A-Za-z0-9]{6}", root.name):
        raise SystemExit(2)
    return root


class Stop(Exception):
    """이 검사를 더 진행할 수 없다. 사유에는 상태 코드·종류만 넣는다."""


class Report:
    def __init__(self, debug: Path | None = None) -> None:
        self.failed = 0
        self.total = 0
        self.debug = debug

    def add(self, ok: Any, ac: str, name: str, detail: str = "") -> bool:
        ok = bool(ok)
        self.total += 1
        self.failed += not ok
        print(f"{'PASS' if ok else 'FAIL'} skills [{ac}] {name}" + (f": {detail}" if detail else ""), flush=True)
        return ok

    def observed(self, key: str, value: Any) -> None:
        print(f"OBSERVED skills {key}={value}", flush=True)

    def log(self, text: str) -> None:
        if self.debug is not None:
            with self.debug.open("a", encoding="utf-8") as stream:
                stream.write(text.rstrip("\n") + "\n")

    def step(self, ac: str, name: str, run: Callable[[], None]) -> None:
        """검사 하나가 멈춰도 나머지는 계속한다."""
        try:
            run()
        except Stop as exc:
            self.add(False, ac, name, str(exc))
        except Exception as exc:  # noqa: BLE001 - 예외 글에는 경로나 응답이 섞일 수 있어 종류만 보고한다
            self.log(f"[{ac}] {name}\n{traceback.format_exc()}")
            self.add(False, ac, name, f"검사 중단({type(exc).__name__})")


# -- 가짜 공개 원문 서버 -------------------------------------------------------------------------------------------
class _PublicServer(ThreadingHTTPServer):
    daemon_threads = True

    def server_bind(self) -> None:
        socketserver.TCPServer.server_bind(self)
        self.server_name, self.server_port = "127.0.0.1", self.server_address[1]


def public_handler(directory: Path) -> type[BaseHTTPRequestHandler]:
    lock = threading.Lock()

    class Handler(BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"

        def log_message(self, *_args: Any) -> None:
            return

        def do_GET(self) -> None:  # noqa: N802 - http.server 이름 규칙
            path = self.path.split("?", 1)[0]
            try:
                routes = json.loads((directory / "routes.json").read_text(encoding="utf-8"))
            except (OSError, ValueError):
                routes = {}
            route = routes.get(path) or {}
            auth = any(self.headers.get(name) is not None for name in ("Authorization", "Proxy-Authorization"))
            cookie = self.headers.get("Cookie") is not None
            status = 404
            if route.get("drop"):
                status = 0
            elif route.get("redirect"):
                status = 302
            elif route and (auth or not route.get("auth_only")):
                status = int(route.get("status", 200))
            with lock, (directory / "requests.jsonl").open("a", encoding="utf-8") as stream:
                stream.write(json.dumps({"path": path, "auth": auth, "cookie": cookie, "status": status}) + "\n")
            if status == 0:
                self.close_connection = True
                try:
                    self.connection.shutdown(socket.SHUT_RDWR)
                except OSError:
                    pass
                return
            if route.get("delay"):
                time.sleep(float(route["delay"]))
            body = str(route.get("body", "")).encode("utf-8") if status == 200 else b""
            self.send_response(status)
            if status == 302:
                self.send_header("Location", str(route["redirect"]))
            self.send_header("Content-Type", "text/plain; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

    return Handler


def serve_public(directory: Path) -> int:
    server = _PublicServer(("127.0.0.1", 0), public_handler(directory))
    (directory / "port").write_text(str(server.server_address[1]), encoding="utf-8")
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    return 0


# -- 준비(게이트웨이 기동 전) --------------------------------------------------------------------------------------
PROBE_API = '''"""check-compat.sh --skills 전용. 웹앱 프로세스의 플러그인 경로에서 PluginLlm이 도는지만 본다."""
from fastapi import APIRouter

router = APIRouter()
SCHEMA = {"type": "object", "additionalProperties": False, "required": ["probe"],
          "properties": {"probe": {"type": "string"}}}


@router.post("/llm")
async def llm():
    try:
        from agent.plugin_llm import PluginLlm
    except ImportError:
        return {"ok": False, "stage": "import", "error": "ImportError"}
    try:
        result = await PluginLlm(plugin_id="hejo_app").acomplete_structured(
            instructions="[[skill-llm-probe]] Reply with the JSON object for this compatibility probe.",
            input=[{"type": "text", "text": "probe"}], json_schema=SCHEMA, schema_name="hejo_probe",
            timeout=30, purpose="hejo_t7_probe")
    except Exception as exc:  # noqa: BLE001
        return {"ok": False, "stage": "call", "error": type(exc).__name__}
    parsed = getattr(result, "parsed", None)
    return {"ok": isinstance(parsed, dict) and parsed.get("probe") == "hejo-skill-llm-ok", "stage": "done",
            "error": None, "content_type": str(getattr(result, "content_type", ""))}
'''


def fixture_doc(name: str, note: str, requirements: str = "") -> str:
    return (f"---\nname: {name}\ndescription: Isolated compatibility fixture ({note}).\nversion: 1.0.0\n{requirements}"
            f"metadata:\n  hermes:\n    tags: [Test]\n---\n\n# {name}\n\nThis fixture only exists in the isolated compatibility run ({note}).\n")


def prepare(args: argparse.Namespace) -> int:
    report = Report()
    root = checked_root(args.root)
    home = root / "h/.hermes"
    source = args.plugin_root / "hejo_app/skill_notes.py"
    target = home / "plugins/hejo_app/hejo_app/skill_notes.py"
    lines = source.read_text(encoding="utf-8").split("\n") if source.is_file() and target.is_file() else []
    hits = [index for index, line in enumerate(lines) if RAW_LINE.fullmatch(line)]
    if len(hits) == 1:
        lines[hits[0]] = f'RAW_BASE = "http://127.0.0.1:{args.public_port}"'
        target.write_text("\n".join(lines), encoding="utf-8")
    report.add(len(hits) == 1, "준비", "플러그인 임시 사본에서 공개 원문 주소 상수 한 줄만 루프백으로 바꿈",
               "" if len(hits) == 1 else f"상수 줄 {len(hits)}개" if lines else "skill_notes.py 없음")
    probe = home / "plugins" / PROBE_PLUGIN
    (probe / "dashboard/dist").mkdir(parents=True, exist_ok=True)
    (probe / "plugin.yaml").write_text(f'name: {PROBE_PLUGIN}\nversion: 1.0.0\ndescription: "스킬 장터 호환 검사 전용"\n', encoding="utf-8")
    (probe / "__init__.py").write_text('"""check-compat.sh --skills 전용."""\n\n\ndef register(ctx):\n    return None\n', encoding="utf-8")
    (probe / "dashboard/dist/index.js").write_text("", encoding="utf-8")
    (probe / "dashboard/plugin_api.py").write_text(PROBE_API, encoding="utf-8")
    (probe / "dashboard/manifest.json").write_text(json.dumps({
        "name": PROBE_PLUGIN, "label": "T7", "description": "compat probe", "icon": "Plane", "version": "1.0.0",
        "tab": {"path": "/" + PROBE_PLUGIN, "hidden": True}, "entry": "dist/index.js", "api": "plugin_api.py"}), encoding="utf-8")
    if args.fixtures:
        optional = args.src.resolve() / "optional-skills"
        if not optional.is_relative_to(root) or not optional.is_dir():
            report.add(False, "준비", "복제본 optional-skills에 시험 스킬 추가", "복제본 폴더 없음")
            return 1
        for category, name, note in ((FIXTURE_ROOTS[0], TWIN, "one"), (FIXTURE_ROOTS[1], TWIN, "two"),
                                     (FIXTURE_ROOTS[0], OWNED, "official copy")):
            folder = optional / category / name
            folder.mkdir(parents=True, exist_ok=True)
            (folder / "SKILL.md").write_text(fixture_doc(name, note), encoding="utf-8")
        report.add(True, "준비", "복제본 optional-skills에 이름이 같은 시험 스킬 둘과 비교용 스킬 추가")
    return 1 if report.failed else 0


# -- 종단 시험 ----------------------------------------------------------------------------------------------------
class Counting:
    """요청을 세는 얇은 껍데기(앱 규칙이 요청을 0번 보내는지 볼 때 쓴다)."""

    def __init__(self, api: Any, report: Report) -> None:
        self.api = api
        self.report = report
        self.calls: list[tuple[str, str]] = []

    def call(self, method: str, path: str, body: Any = None, query: dict[str, str] | None = None) -> tuple[int, Any]:
        self.calls.append((method, path))
        status, data = self.api.call(method, path, body, query)
        if status >= 400 or status == 0:
            self.report.log(f"{method} {path} -> {status} {canonical(data)[:600]}")
        return status, data

    def count(self, method: str, path: str) -> int:
        return sum(1 for item in self.calls if item == (method, path))


class Run:
    def __init__(self, args: argparse.Namespace, api: Any, report: Report, tools: Any) -> None:
        self.args = args
        self.report = report
        self.api = Counting(api, report)
        self.tools = tools  # check_compat의 wait_until·completed_reply
        self.root = checked_root(args.root)
        self.hh = self.root / "h/.hermes"
        self.src = args.src.resolve()
        self.model_log = self.root / "model.log"
        self.public = self.root / "public"
        self.state_path = self.root / "skills-state.json"
        self.a, self.b, self.c, self.d = (EMPLOYEES[k] for k in "abcd")
        self.routes: dict[str, dict] = {}
        self.project: str | None = None
        self.official: dict | None = None  # 01에서 설치한 공식 스킬
        self.fresh: dict | None = None  # 06에서 더한 새 스킬
        self.secrets: list[str] = []  # 저장한 키 값(끝에 기록을 뒤져 0건인지 본다)
        self.tracked: dict[str, str] = {}  # 교체 전후에 견줄 스킬 폴더(직원/이름)
        self.stored_identifier: str | None = None

    # -- 공통 ---------------------------------------------------------------------------------------------------
    def home(self, profile: str) -> Path:
        return self.hh if profile == "default" else self.hh / "profiles" / profile

    def key_hashes(self, profiles: tuple[str, ...]) -> dict[str, str]:
        return {f"{profile}/{name}": file_hash(self.home(profile) / name) for profile in profiles for name in KEY_FILES}

    def get(self, path: str, profile: str, **query: str) -> Any:
        status, data = self.api.call("GET", path, query={"profile": profile, **query})
        if status != 200:
            raise Stop(f"{path} HTTP {status}")
        return data

    def skills(self, profile: str) -> list[dict]:
        data = self.get("/api/skills", profile)
        if not isinstance(data, list):
            raise Stop("/api/skills 모양 불명")
        return data

    def ledger(self, profile: str) -> dict:
        data = self.get("/api/skills/hub/sources", profile)
        installed = data.get("installed") if isinstance(data, dict) else None
        if not isinstance(installed, dict):
            raise Stop("hub/sources installed 모양 불명")
        return installed

    def hejo_skills(self, profile: str) -> list[dict]:
        status, data = self.api.call("GET", f"/agents/{profile}/config")
        if status != 200 or not isinstance((data or {}).get("skills"), list):
            raise Stop(f"/agents/config HTTP {status}")
        return data["skills"]

    def content_status(self, profile: str, names: list[str]) -> dict[str, int]:
        return {name: self.api.call("GET", "/api/skills/content", query={"name": name, "profile": profile})[0] for name in names}

    def skill_dir(self, profile: str, name: str) -> Path | None:
        base = self.home(profile) / "skills"
        for path in sorted(base.rglob("SKILL.md")) if base.is_dir() else []:
            if any(part.startswith(".") for part in path.relative_to(base).parts):
                continue
            if frontmatter_name(path.read_text(encoding="utf-8", errors="replace")) == name:
                return path.parent
        return None

    def source_doc(self, identifier: str) -> str:
        """복제본의 원본 SKILL.md(기대값의 근거)."""
        path = self.src / "optional-skills" / identifier.removeprefix("official/") / "SKILL.md"
        return path.read_text(encoding="utf-8")

    def action(self, path: str, body: dict) -> tuple[dict, dict | None]:
        """작업을 시작하고 1초마다 상태를 읽는다 → (시작 응답, 끝난 상태 또는 None)."""
        status, started = self.api.call("POST", path, body)
        if status != 200 or not isinstance(started, dict) or not started.get("name") or type(started.get("pid")) is not int:
            raise Stop(f"{path} HTTP {status}")
        state = None
        for _ in range(180):
            time.sleep(1)
            code, state = self.api.call("GET", f"/api/actions/{started['name']}/status", query={"lines": "50"})
            if code == 200 and isinstance(state, dict) and state.get("running") is False:
                self.report.log(f"action {started['name']} exit={state.get('exit_code')} lines={state.get('lines')}")
                return started, state
        return started, state if isinstance(state, dict) else None

    def install(self, profile: str, identifier: str, name: str) -> tuple[dict, dict | None, str]:
        started, state = self.action("/api/skills/hub/install", {"identifier": identifier, "profile": profile})
        fixed = {"identifier": identifier, "name": name, "action": started["name"], "pid": started["pid"]}
        return fixed, state, verdict(fixed, state, self.ledger(profile), self.skills(profile))

    def checked_install(self, profile: str, identifier: str, extra_names: tuple[str, ...] = ()) -> str:
        """앱과 같은 순서: 사전 확인 → 검사(policy allow) → 설치 → 완료 판정. 돌려주는 값은 판정이다."""
        preview = self.get("/api/skills/hub/preview", profile, identifier=identifier)
        scan = self.get("/api/skills/hub/scan", profile, identifier=identifier)
        names = list(dict.fromkeys([identifier.rsplit("/", 1)[-1], preview.get("name"), scan.get("name"), *extra_names]))
        decision = precheck(identifier, names, self.ledger(profile), self.skills(profile), self.content_status(profile, names))
        if decision != "install":
            return "precheck:" + decision
        if scan.get("policy") != "allow":
            return "scan:" + str(scan.get("policy"))
        return self.install(profile, identifier, str(preview.get("name")))[2]

    def set_routes(self, **routes: dict) -> None:
        self.routes.update(routes)
        temporary = self.public / "routes.json.tmp"
        temporary.write_text(json.dumps(self.routes, ensure_ascii=False), encoding="utf-8")
        os.replace(temporary, self.public / "routes.json")

    def public_requests(self, offset: int = 0) -> list[dict]:
        path = self.public / "requests.jsonl"
        lines = path.read_text(encoding="utf-8").splitlines() if path.is_file() else []
        return [json.loads(line) for line in lines[offset:]]

    def notes(self) -> dict[str, tuple[str, str]]:
        """표 skill_notes의 행(읽기 전용으로 연다)."""
        path = self.hh / "hejo_app/hejo.db"
        if not path.is_file():
            return {}
        connection = sqlite3.connect(f"file:{path}?mode=ro", uri=True, timeout=10)
        try:
            return {row[0]: (row[1], row[2]) for row in connection.execute("SELECT identifier, digest, note FROM skill_notes")}
        except sqlite3.OperationalError:
            return {}
        finally:
            connection.close()

    def explain(self, identifier: str, name: str, generate: bool) -> tuple[int, Any, dict]:
        """쉬운 설명 한 번과 그 사이에 늘어난 호출 수."""
        before = (len(self.public_requests()), self.model_log.stat().st_size if self.model_log.is_file() else 0, self.notes())
        status, data = self.api.call("POST", "/skills/explain", {"identifier": identifier, "name": name, "generate": generate})
        return status, data, self.delta(before)

    def delta(self, before: tuple[int, int, dict]) -> dict:
        requests = self.public_requests(before[0])
        rows = [row for row in model_rows(self.model_log, before[1]) if row.get("scenario") == "skill_explain"]
        notes = self.notes()
        return {"public": len(requests), "ai": len(rows), "rows": rows, "requests": requests,
                "notes": sorted(key for key in notes if notes[key] != before[2].get(key))}

    def snapshot(self) -> tuple[int, int, dict]:
        return len(self.public_requests()), self.model_log.stat().st_size if self.model_log.is_file() else 0, self.notes()

    def ask(self, employee: str, text: str) -> tuple[str, list[dict[str, str]]]:
        """새 주제(새 세션)에서 한 번 묻고 답과 그 사이의 가짜 모델 기록을 돌려준다."""
        offset = self.model_log.stat().st_size if self.model_log.is_file() else 0
        status, started = self.api.call("POST", f"/projects/{self.project}/topics/start", {"text": text, "to": [employee]})
        if status != 201:
            raise Stop(f"주제 시작 HTTP {status}")
        topic, delivery = started["topic"]["id"], started["deliveries"][0]["id"]

        def reply() -> Any:
            code, page = self.api.call("GET", f"/topics/{topic}/messages", query={"limit": "50"})
            return self.tools.completed_reply(page.get("items", []), delivery) if code == 200 else None

        answer = self.tools.wait_until(reply, 150) or {}
        return (answer.get("text") or "").strip(), model_rows(self.model_log, offset)

    # -- 준비 ---------------------------------------------------------------------------------------------------
    def setup(self) -> None:
        status, health = self.api.call("GET", "/health")
        self.report.add(status == 200, "준비", "플러그인 마운트 /health", "" if status == 200 else f"HTTP {status}")
        hired = []
        for name in (self.a, self.b, self.c, self.d):
            code, _ = self.api.call("POST", "/hire", {"template": "assistant", "name": name, "display_name": "장터 시험"})
            hired.append(code)
        self.report.add(all(code == 201 for code in hired), "준비", "직원 넷 고용(A 설치 대상, B 비교, C 값이 같은 기존 키, D 확인 없는 비교)",
                        "" if all(code == 201 for code in hired) else "HTTP " + ",".join(map(str, hired)))
        states = []
        for name in (self.a, self.d):
            code, data = self.api.call("PUT", f"/agents/{name}/toolsets/skills", {"enabled": True})
            states.append(code == 200 and (data or {}).get("enabled") is True)
        self.report.add(all(states), "준비", "A·D의 skills 도구 켜기(기존 PUT /agents/{profile}/toolsets/skills)")
        # 4.2절 2단계의 근거: A의 config.yaml 원본에 key_env와 ${이름} 참조를 둔다(시험이 만든 임시 직원의 파일).
        config = self.home(self.a) / "config.yaml"
        text = config.read_text(encoding="utf-8") if config.is_file() else None
        if text is not None and "hejo_t7_probe:" not in text:
            config.write_text(text.rstrip("\n") + f'\nhejo_t7_probe:\n  key_env: {REFERENCED_NAMES[0]}\n  header: "Bearer ${{{REFERENCED_NAMES[1]}}}"\n',
                              encoding="utf-8")
        # 08 AC-06의 근거: C·D의 .env에 model.api_key와 값이 같은 기존 키를 둔다.
        mirrored = []
        for name in (self.c, self.d):
            env_file = self.home(name) / ".env"
            old = env_file.read_text(encoding="utf-8") if env_file.is_file() else ""
            env_file.write_text(old + ("" if old.endswith("\n") or not old else "\n") + f"{SHARED_KEY}={MODEL_KEY_VALUE}\n", encoding="utf-8")
            profile_config = self.home(name) / "config.yaml"
            mirrored.append(profile_config.is_file() and f"api_key: {MODEL_KEY_VALUE}" in profile_config.read_text(encoding="utf-8"))
        self.report.add(text is not None and all(mirrored), "준비", "A의 설정에 키 이름 참조, C·D에 모델 설정과 값이 같은 기존 키 준비",
                        "" if text is not None and all(mirrored) else "직원 설정에 model.api_key 사본이 없음")
        workspace = self.root / "h/work/skills-project"
        workspace.mkdir(parents=True, exist_ok=True)
        code, project = self.api.call("POST", "/projects", {"name": "장터 검사", "members": [self.a, self.d], "lead": self.a,
                                                           "workspace_path": str(workspace)})
        if self.report.add(code == 201, "준비", "A·D가 있는 프로젝트", "" if code == 201 else f"HTTP {code}"):
            self.project = project["id"]

    def plugin_llm(self) -> None:
        offset = self.model_log.stat().st_size if self.model_log.is_file() else 0
        status, data = self.api.call("POST", f"/api/plugins/{PROBE_PLUGIN}/llm", {})
        rows = [row for row in model_rows(self.model_log, offset) if row.get("scenario") == "skill_probe"]
        data = data if isinstance(data, dict) else {}
        ok = status == 200 and data.get("ok") is True and len(rows) == 1
        self.report.add(ok, "10절 미확정 (가)", "웹앱 프로세스의 플러그인 경로에서 PluginLlm(plugin_id=hejo_app).acomplete_structured 동작",
                        f"HTTP {status}, 단계 {data.get('stage')}, 오류 {data.get('error')}, 가짜 AI 요청 {len(rows)}건, 응답 형식 {data.get('content_type')}")

    # -- 08 키 ---------------------------------------------------------------------------------------------------
    def env_state(self, profile: str) -> dict[str, bool]:
        data = self.get("/api/env", profile)
        return {name: bool(row.get("is_set")) for name, row in data.items() if isinstance(row, dict)}

    def save_key(self, ac: str, label: str, key: str, others: tuple[str, ...]) -> None:
        """A에 새 키 하나를 저장하고 다른 직원의 키 상태와 세 파일 해시가 그대로인지 본다."""
        everyone = (self.a, *others)
        value = "tok_example_t7_" + secrets.token_hex(12)
        self.secrets.append(value)
        files = self.key_hashes(everyone)
        states = {profile: self.env_state(profile) for profile in everyone}
        status, _ = self.api.call("PUT", "/api/env", {"key": key, "value": value, "profile": self.a})
        after_files = self.key_hashes(everyone)
        after_states = {profile: self.env_state(profile) for profile in everyone}
        self.report.add(status == 200 and after_states[self.a].get(key) is True and states[self.a].get(key) is not True,
                        ac, f"{label}: A에 저장되고 GET /api/env의 is_set이 참", f"HTTP {status}")
        env_file = self.home(self.a) / ".env"
        stored = env_file.is_file() and value in env_file.read_text(encoding="utf-8", errors="replace")
        self.report.add(stored, ac, f"{label}: 값이 A의 Hermes 설정(.env)에만 들어감")
        changed_states = sorted(f"{profile}:{name}" for profile in everyone for name in set(states[profile]) | set(after_states[profile])
                                if states[profile].get(name) != after_states[profile].get(name) and (profile, name) != (self.a, key))
        self.report.add(not changed_states, ac, f"{label}: A의 다른 키와 다른 직원의 키 상태가 그대로",
                        f"달라진 상태 {len(changed_states)}건" if changed_states else f"직원 {len(everyone)}명")
        changed_files = sorted(name for name in files if files[name] != after_files[name] and name != f"{self.a}/.env")
        existing = sum(1 for value_ in files.values() if value_ != "absent")
        self.report.add(not changed_files and files[f"{self.a}/.env"] != after_files[f"{self.a}/.env"], ac,
                        f"{label}: B·기본 직원의 .env·config.yaml·auth.json과 A의 config.yaml·auth.json 해시가 그대로",
                        ("바뀐 파일 " + ",".join(changed_files)) if changed_files else f"견준 파일 {len(files)}개 중 있는 파일 {existing}개")

    def early_key(self) -> None:
        self.save_key("10절 미확정 (나)", "직원 A에 새 키 저장", EARLY_KEY, (self.b, "default"))

    def requirements(self, profile: str, names: tuple[str, ...]) -> dict[str, dict]:
        document = "---\nname: hejo-t7-keys\ndescription: Key probe.\nrequired_environment_variables:\n" + "".join(
            f"  - name: {name}\n    prompt: Test key\n" for name in names) + "---\n\n# Keys\n"
        status, data = self.api.call("POST", "/skills/requirements", {"agent": profile, "skill_md": document})
        if status != 200 or not isinstance((data or {}).get("keys"), list):
            raise Stop(f"/skills/requirements HTTP {status}")
        return {row.get("name"): row for row in data["keys"] if isinstance(row, dict)}

    def decide(self, profile: str, name: str, requirement: Any) -> str:
        status, platforms = self.api.call("GET", "/api/messaging/platforms", query={"profile": profile})
        code, env = self.api.call("GET", "/api/env", query={"profile": profile})
        return key_decision(name, requirement, (platforms or {}).get("platforms") if status == 200 else None, env if code == 200 else None)

    def new_key(self) -> None:
        if self.fresh is None:
            raise Stop("새 스킬 설치 미완료(키 칸은 설치가 끝난 스킬에만 연다)")
        requirement = self.requirements(self.a, (NEW_KEY,)).get(NEW_KEY)
        decision = self.decide(self.a, NEW_KEY, requirement)
        if not self.report.add(decision == "save", "08 AC-02", "설치한 스킬이 요구하는 비어 있는 새 키는 다섯 단계를 모두 지남", f"판단 {decision}"):
            return
        self.save_key("08 AC-02", "설치한 스킬의 새 키 저장", NEW_KEY, (self.b, "default", self.c))
        puts = self.api.count("PUT", "/api/env")
        again = self.decide(self.a, NEW_KEY, requirement)
        self.report.add(again == "set" and self.api.count("PUT", "/api/env") == puts, "08 AC-06",
                        "방금 저장한 키는 다시 열면 설정됨이고 저장 칸이 없음(요청 0번)", f"판단 {again}")

    def same_value_key(self) -> None:
        everyone = ("default", self.a, self.b, self.c)
        files = self.key_hashes(everyone)
        puts = self.api.count("PUT", "/api/env")
        requirement = self.requirements(self.c, (SHARED_KEY,)).get(SHARED_KEY)
        env = self.get("/api/env", self.c)
        row = env.get(SHARED_KEY) if isinstance(env, dict) else None
        decision = self.decide(self.c, SHARED_KEY, requirement)
        self.report.add(isinstance(row, dict) and row.get("is_set") is True, "08 AC-06",
                        "모델 설정의 api_key와 값이 같은 기존 키가 C의 GET /api/env에 설정됨으로 나옴",
                        f"분류 {row.get('category') or '없음'}, custom {row.get('custom')}" if isinstance(row, dict) else "키 행 없음")
        self.report.add(decision == "set" and self.api.count("PUT", "/api/env") == puts and self.api.count("DELETE", "/api/env") == 0,
                        "08 AC-06", "그 키를 요구하는 스킬을 열면 설정됨이고 저장·삭제 요청 0번", f"판단 {decision}")
        after = self.key_hashes(everyone)
        changed = sorted(name for name in files if files[name] != after[name])
        self.report.add(not changed, "08 AC-06", "모든 직원의 .env·config.yaml·auth.json 해시가 그대로",
                        ("바뀐 파일 " + ",".join(changed)) if changed else f"견준 파일 {len(files)}개")
        # 비교용: 확인 없이 기존 키를 바꾸면 Hermes가 config.yaml의 같은 값도 바꾸는지(D에서만).
        config = self.home(self.d) / "config.yaml"
        before = file_hash(config)
        status, _ = self.api.call("PUT", "/api/env", {"key": SHARED_KEY, "value": "tok_example_t7_rotated", "profile": self.d})
        self.report.observed("existing_key_change_status", status)
        self.report.observed("existing_key_change_rewrites_config", "yes" if file_hash(config) != before else "no")

    def blocked_keys(self) -> None:
        env = self.get("/api/env", self.a)
        platforms = self.get("/api/messaging/platforms", self.a).get("platforms") or []
        model_key = next((name for name in ("OPENAI_API_KEY", "OPENROUTER_API_KEY", *sorted(env))
                          if isinstance(env.get(name), dict) and (env[name].get("provider") or env[name].get("provider_profiles"))
                          and not env[name].get("is_set")), None)
        messaging = sorted(var.get("key") for platform in platforms for var in platform.get("env_vars") or []
                           if isinstance(var, dict) and isinstance(var.get("key"), str))
        messaging_key = "TELEGRAM_BOT_TOKEN" if "TELEGRAM_BOT_TOKEN" in messaging else (messaging[0] if messaging else None)
        names = (*RESERVED_NAMES, *REFERENCED_NAMES, *(name for name in (model_key, messaging_key) if name))
        rows = self.requirements(self.a, names)
        files = self.key_hashes(("default", self.a, self.b, self.c))
        puts = self.api.count("PUT", "/api/env")
        reserved = {name: (rows.get(name) or {}).get("blocked", "missing") for name in RESERVED_NAMES}
        self.report.add(all(value == "reserved" for value in reserved.values()), "08 AC-07",
                        "PATH·PYTHONPATH·LD_PRELOAD·HERMES_HOME·HERMES_CUSTOM_X_API_KEY는 준비물 응답에서 reserved",
                        ",".join(f"{name}={value}" for name, value in reserved.items() if value != "reserved"))
        referenced = {name: (rows.get(name) or {}).get("blocked", "missing") for name in REFERENCED_NAMES}
        self.report.add(all(value == "referenced" for value in referenced.values()), "08 AC-07",
                        "직원 설정이 key_env와 ${이름}으로 참조하는 이름은 referenced",
                        ",".join(f"{name}={value}" for name, value in referenced.items() if value != "referenced"))
        model_decision = self.decide(self.a, model_key, rows.get(model_key)) if model_key else "이름 없음"
        self.report.add(model_decision in ("login", "reserved", "referenced"), "08 AC-07",
                        "비어 있는 모델 키는 실제 GET /api/env 응답에서 막힘", f"판단 {model_decision}")
        messaging_decision = self.decide(self.a, messaging_key, rows.get(messaging_key)) if messaging_key else "이름 없음"
        self.report.add(messaging_decision in ("messaging", "reserved", "referenced"), "08 AC-07",
                        "비어 있는 메신저 키는 실제 GET /api/messaging/platforms 응답에서 막힘", f"판단 {messaging_decision}")
        decisions = {name: self.decide(self.a, name, rows.get(name)) for name in names}
        after = self.key_hashes(("default", self.a, self.b, self.c))
        self.report.add("save" not in decisions.values() and self.api.count("PUT", "/api/env") == puts and files == after, "08 AC-07",
                        f"막힌 이름 {len(names)}개에 저장 요청 0번, 직원들의 세 파일 해시 그대로",
                        ",".join(name for name, value in decisions.items() if value == "save"))
        # 비교용: 확인 없이 보내면 Hermes가 스스로 거절하는지(D에서만).
        status, _ = self.api.call("PUT", "/api/env", {"key": "PATH", "value": "tok_example_t7_path", "profile": self.d})
        self.report.observed("reserved_name_write_status", status)

    # -- 01 설치와 사용 --------------------------------------------------------------------------------------------
    def pick_official(self) -> dict:
        catalog = self.get("/api/skills/hub/official", self.a).get("skills") or []
        taken = {row.get("name") for row in self.skills(self.a)} | {row.get("name") for row in self.skills(self.d)}
        for row in sorted(catalog, key=lambda item: str(item.get("identifier"))):
            identifier = str(row.get("identifier") or "")
            if any(root in identifier for root in FIXTURE_ROOTS) or row.get("installed"):
                continue
            try:
                text = self.source_doc(identifier)
            except OSError:
                continue
            name, line = frontmatter_name(text), unique_line(text)
            if name and line and name not in taken and not has_requirements(text) and name == identifier.rsplit("/", 1)[-1]:
                return {"identifier": identifier, "name": name, "line": line, "text": text}
        raise Stop("조건에 맞는 공식 스킬 없음")

    def install_official(self) -> None:
        pick = self.pick_official()
        before = (canonical(self.skills(self.b)), canonical(self.hejo_skills(self.b)))
        result = self.checked_install(self.a, pick["identifier"])
        if not self.report.add(result == "done", "03 AC-01", "공식 스킬 설치가 4.1절 판정 셋(종료 코드 0·장부·켜진 hub 목록)을 모두 만족", f"판정 {result}"):
            raise Stop(f"설치 판정 {result}")
        self.official = pick
        self.tracked[f"{self.a}/{pick['name']}"] = ""
        row = next((s for s in self.skills(self.a) if s.get("name") == pick["name"]), None)
        self.report.add(row is not None and row.get("enabled") is True, "01 AC-01",
                        "설치 뒤 GET /api/skills?profile=A에 복제본 SKILL.md의 name이 켜진 상태로 있음",
                        f"provenance {row.get('provenance')}" if row else "목록에 없음")
        hejo = next((s for s in self.hejo_skills(self.a) if s.get("name") == pick["name"]), None)
        self.report.add(hejo is not None and hejo.get("enabled") is True, "01 AC-01",
                        "HEJO GET /agents/A/config의 skills에도 켜진 상태로 있음", "" if hejo else "목록에 없음")
        after = (canonical(self.skills(self.b)), canonical(self.hejo_skills(self.b)))
        self.report.add(before == after, "01 AC-02", "B의 /api/skills와 HEJO 설정 스킬 목록이 설치 전과 글자까지 같음",
                        "" if before == after else "목록이 달라짐")

    def use_official(self) -> None:
        if self.official is None or self.project is None:
            raise Stop("설치 또는 프로젝트 준비 미완료")
        marker = f"[[skill-view:{self.official['name']}:{sha(self.official['line'])}]]"
        answer, rows = self.ask(self.a, "설치한 스킬을 확인합니다 " + marker)
        first = next((row for row in rows if row.get("scenario") in ("skill_view", "skill_view_hidden")), None)
        self.report.add(first is not None and first.get("named") == "yes", "01 AC-03",
                        "A의 새 세션이 가짜 모델에 보낸 첫 요청(시스템 글·도구 설명)에 그 스킬 이름이 있음",
                        f"각본 {first.get('scenario')}, 이름 {first.get('named')}" if first else "요청 기록 없음")
        result = next((row for row in rows if row.get("scenario") == "skill_view_result"), None)
        self.report.add(answer == "HEJO_SKILL_VIEW_OK" and result is not None and result.get("line") == "yes", "01 AC-03",
                        "skill_view 결과에 복제본 원본 파일의 고유한 줄이 있음",
                        f"줄 {result.get('line')}" if result else "도구 결과 요청 없음")
        answer, rows = self.ask(self.d, "설치하지 않은 직원 비교 " + marker)
        first = next((row for row in rows if row.get("scenario") in ("skill_view", "skill_view_hidden")), None)
        self.report.add(first is not None and first.get("named") == "no" and answer != "HEJO_SKILL_VIEW_OK", "01 AC-02",
                        "설치하지 않은 직원 D의 새 세션 첫 요청에는 그 이름이 없고 skill_view도 본문을 주지 않음",
                        f"이름 {first.get('named')}" if first else "요청 기록 없음")

    # -- 03 설치 판정 ----------------------------------------------------------------------------------------------
    def same_name(self) -> None:
        one, two = (f"official/{root}/{TWIN}" for root in FIXTURE_ROOTS[:2])
        result = self.checked_install(self.a, one)
        if not self.report.add(result == "done", "03 AC-01", "이름이 같은 두 스킬 중 첫째 설치", f"판정 {result}"):
            raise Stop("첫째 설치 실패")
        posts = self.api.count("POST", "/api/skills/hub/install")
        again = self.checked_install(self.a, one)
        self.report.add(again == "precheck:already" and self.api.count("POST", "/api/skills/hub/install") == posts, "03 AC-01·04",
                        "이미 설치한 식별자는 장부에서 찾아 설치 요청 0번", f"판단 {again}")
        status = self.content_status(self.a, [TWIN])[TWIN]
        other = self.checked_install(self.a, two)
        self.report.add(other == "precheck:name_taken" and status == 200 and self.api.count("POST", "/api/skills/hub/install") == posts,
                        "03 AC-01·04", "이름이 같고 식별자가 다른 스킬은 목록과 content(404 아님)에서 걸려 설치 요청 0번", f"판단 {other}, content HTTP {status}")
        fixed = {"identifier": two, "name": TWIN, "action": "none", "pid": -1}
        judged = verdict(fixed, None, self.ledger(self.a), self.skills(self.a))
        self.report.add(judged != "done", "03 AC-04", "다른 식별자를 이미 있는 같은 이름으로 성공 판정하지 않음", f"판정 {judged}")
        code, data = self.api.call("PUT", f"/agents/{self.a}/skills/{TWIN}", {"enabled": False})
        row = next((s for s in self.skills(self.a) if s.get("name") == TWIN), None)
        fixed = {"identifier": one, "name": TWIN, "action": "none", "pid": -1}
        off = verdict(fixed, None, self.ledger(self.a), self.skills(self.a))
        self.report.add(code == 200 and row is not None and row.get("enabled") is False and off == "disabled", "03 AC-04",
                        "꺼 둔 스킬은 장부에 있어도 설치 완료가 아니라 '꺼져 있어요'로 판정", f"HTTP {code}, 판정 {off}")
        status = self.content_status(self.a, [TWIN])[TWIN]
        hidden = self.checked_install(self.a, two)
        self.report.add(hidden == "precheck:name_taken" and status == 200 and self.api.count("POST", "/api/skills/hub/install") == posts,
                        "03 AC-04", "꺼진 이름도 사전 확인에서 걸려 설치 요청 0번", f"판단 {hidden}, content HTTP {status}")
        # 비교용(D에서만): 확인 없이 보냈을 때 Hermes가 하는 일과 그 결과의 판정.
        fixed, state, first = self.install(self.d, one, TWIN)
        fixed, state, second = self.install(self.d, two, TWIN)
        code = state.get("exit_code") if isinstance(state, dict) else None
        self.report.observed("same_name_other_identifier_exit_code", code)
        self.report.observed("same_name_other_identifier_in_ledger", "yes" if two in self.ledger(self.d) else "no")
        self.report.add(first == "done" and second != "done", "03 AC-01·04",
                        "확인 없이 보낸 같은 이름·다른 식별자 설치는 종료 코드와 관계없이 성공 판정이 아님", f"종료 코드 {code}, 판정 {second}")
        fixed, state, repeat = self.install(self.d, one, TWIN)
        self.report.observed("already_installed_exit_code", state.get("exit_code") if isinstance(state, dict) else None)
        self.report.observed("already_installed_verdict_by_books", repeat)

    def owned_skill(self) -> None:
        identifier = f"official/{FIXTURE_ROOTS[0]}/{OWNED}"
        mark = PRIVATE_MARK + secrets.token_hex(8)
        document = f"---\nname: {OWNED}\ndescription: Written by the employee.\n---\n\n# {OWNED}\n\n{mark}\n"
        folders = {}
        for profile in (self.a, self.d):
            code, _ = self.api.call("POST", "/api/skills", {"name": OWNED, "content": document, "category": FIXTURE_ROOTS[0], "profile": profile})
            folder = self.skill_dir(profile, OWNED)
            if code != 200 or folder is None:
                raise Stop(f"직원 스킬 만들기 HTTP {code}")
            folders[profile] = (folder, tree_hash(folder))
        posts = self.api.count("POST", "/api/skills/hub/install")
        status = self.content_status(self.a, [OWNED])[OWNED]
        decision = self.checked_install(self.a, identifier)
        folder, before = folders[self.a]
        self.report.add(decision == "precheck:name_taken" and status == 200 and self.api.count("POST", "/api/skills/hub/install") == posts,
                        "03 AC-05", "직원이 만든 같은 이름 스킬이 있으면 content가 404가 아니라서 설치 요청 0번", f"판단 {decision}, content HTTP {status}")
        self.report.add(tree_hash(folder) == before and before != "absent", "03 AC-05", "그 스킬 폴더의 해시가 그대로")
        self.tracked[f"{self.a}/{OWNED}"] = ""
        # 비교용(D에서만): 확인 없이 설치하면 Hermes가 그 폴더를 덮어쓰는지.
        folder, before = folders[self.d]
        fixed, state, result = self.install(self.d, identifier, OWNED)
        current = self.skill_dir(self.d, OWNED)
        text = (current / "SKILL.md").read_text(encoding="utf-8", errors="replace") if current else ""
        self.report.observed("unchecked_install_exit_code", state.get("exit_code") if isinstance(state, dict) else None)
        self.report.observed("unchecked_install_verdict", result)
        self.report.observed("unchecked_install_overwrites_employee_skill", "yes" if mark not in text else "no")

    # -- 06 새 스킬 ------------------------------------------------------------------------------------------------
    def fresh_skill(self) -> None:
        name = "hejo-fresh-" + secrets.token_hex(3)
        identifier = f"official/{FIXTURE_ROOTS[2]}/{name}"

        def listed() -> bool:
            catalog = self.get("/api/skills/hub/official", self.a).get("skills") or []
            return any(row.get("identifier") == identifier for row in catalog)

        absent = not listed()
        requirements = (f"required_environment_variables:\n  - name: {NEW_KEY}\n    prompt: Test key\n    help: https://example.com/keys\n"
                        "prerequisites:\n  commands: [curl, jq]\n")
        document = fixture_doc(name, "added after the first listing", requirements)
        folder = self.src / "optional-skills" / FIXTURE_ROOTS[2] / name
        if not folder.resolve().is_relative_to(self.root):
            raise Stop("복제본이 임시 폴더 밖에 있음")
        folder.mkdir(parents=True)
        (folder / "SKILL.md").write_text(document, encoding="utf-8")
        self.report.add(absent and listed(), "06 AC-01", "복제본 optional-skills에 더한 새 식별자가 다시 읽은 공식 목록에 나옴",
                        "" if absent else "더하기 전에도 목록에 있었음")
        preview = self.get("/api/skills/hub/preview", self.a, identifier=identifier)
        self.report.add(preview.get("skill_md") == document and preview.get("name") == name, "06 AC-02", "새 스킬의 상세(미리보기 본문)가 더한 파일과 같음")
        status, needs = self.api.call("POST", "/skills/requirements", {"agent": self.a, "skill_md": preview.get("skill_md")})
        keys = [(row.get("name"), row.get("blocked")) for row in (needs or {}).get("keys", [])] if status == 200 else []
        self.report.add(status == 200 and keys == [(NEW_KEY, None)] and needs.get("commands") == ["curl", "jq"], "06 AC-02",
                        "새 스킬의 준비물(키와 외부 프로그램)이 실제 미리보기 본문에서 읽힘", f"HTTP {status}, 키 {len(keys)}개")
        result = self.checked_install(self.a, identifier)
        row = next((s for s in self.skills(self.a) if s.get("name") == name), None)
        if self.report.add(result == "done" and row is not None and row.get("enabled") is True, "06 AC-02",
                           "새 스킬을 설치해 A의 스킬 목록에 켜진 상태로 나옴", f"판정 {result}"):
            self.fresh = {"identifier": identifier, "name": name, "text": document}
            self.tracked[f"{self.a}/{name}"] = ""

    # -- 05 쉬운 설명 ----------------------------------------------------------------------------------------------
    def public_doc(self, name: str, private: bool = False) -> str:
        mark = (PRIVATE_MARK if private else PUBLIC_MARK) + secrets.token_hex(8)
        return f"---\nname: {name}\ndescription: Isolated public text {mark}.\n---\n\n# {name}\n\nSummarize notes. {mark}\n"

    def explain_counts(self) -> None:
        from fake_model_server import SKILL_NOTE

        name = "alpha-" + secrets.token_hex(3)
        identifier = f"skills-sh/hejo-pub/skills/{name}"
        route = f"/hejo-pub/skills/HEAD/.claude/skills/{name}/SKILL.md"  # 세 번째로 시도하는 경로
        document = self.public_doc(name)
        self.set_routes(**{route: {"body": document}})
        start = len(self.public_requests())

        def row(label: str, generate: bool, public: Callable[[int], bool], ai: int, expect_note: bool) -> dict:
            status, data, delta = self.explain(identifier, name, generate)
            note = (data or {}).get("explanation") if status == 200 else None
            ok = public(delta["public"]) and delta["ai"] == ai and (note == SKILL_NOTE if expect_note else note is None)
            self.report.add(status == 200 and ok, "05 AC-02", label, f"HTTP {status}, 공개 서버 +{delta['public']}, AI +{delta['ai']}")
            return {**delta, "data": data}

        none, some = (lambda count: count == 0), (lambda count: count >= 1)
        row("저장된 설명 없음, generate:false → 공개 서버 0, AI 0", False, none, 0, False)
        made = row("저장된 설명 없음, generate:true → 공개 서버 1 이상(경로를 차례로 시도), AI 1", True, some, 1, True)
        sent = made["rows"][0].get("parts", "").split(",") if made["rows"] else []
        self.report.add(sha(document) in sent and all(r.get("priv") == "no" for r in made["rows"]), "05 AC-02",
                        "AI가 받은 글 조각이 공개 서버가 준 글과 같음(해시)", f"글 조각 {len(sent)}개")
        self.report.add((made["data"] or {}).get("origin") == "ai", "05 AC-04", "AI가 만든 설명의 origin이 ai")
        stored = self.notes().get(identifier)
        self.report.add(stored is not None and stored[0] == sha(document) and document not in canonical(stored) and name not in stored[1],
                        "05 AC-02", "표 skill_notes에 공개 원문의 SHA-256과 설명만 저장(본문 없음)")
        self.stored_identifier = identifier
        row("저장된 설명 있음, generate:false → 공개 서버 0, AI 0", False, none, 0, True)
        row("저장된 설명 있음, 원문 같음, generate:true → 공개 서버 1 이상, AI 0", True, some, 0, True)
        document = self.public_doc(name)
        self.set_routes(**{route: {"body": document}})
        row("저장된 설명 있음, 원문 바뀜, generate:true → 공개 서버 1 이상, AI 1", True, some, 1, True)
        stored = self.notes().get(identifier)
        self.report.add(stored is not None and stored[0] == sha(document), "05 AC-02", "원문이 바뀌면 그 행의 해시가 새 원문으로 바뀜")
        # 같은 식별자를 동시에 두 번
        other = "beta-" + secrets.token_hex(3)
        other_id = f"hejo-pub/skills/tools/{other}"
        self.set_routes(**{f"/hejo-pub/skills/HEAD/tools/{other}/SKILL.md": {"body": self.public_doc(other), "delay": 0.3}})
        before = self.snapshot()
        results: list[tuple[int, Any]] = []
        threads = [threading.Thread(target=lambda: results.append(self.api.api.call(
            "POST", "/skills/explain", {"identifier": other_id, "name": other, "generate": True}))) for _ in range(2)]
        for thread in threads:
            thread.start()
        for thread in threads:
            thread.join(120)
        delta = self.delta(before)
        both = len(results) == 2 and all(code == 200 and (data or {}).get("explanation") == SKILL_NOTE for code, data in results)
        self.report.add(both and delta["public"] >= 1 and delta["ai"] == 1, "05 AC-02",
                        "저장된 설명 없음, 같은 식별자로 generate:true 동시 두 번 → 공개 서버 1 이상, AI 1",
                        f"응답 {len(results)}개, 공개 서버 +{delta['public']}, AI +{delta['ai']}")
        requests = self.public_requests(start)
        clean = bool(requests) and not any(item.get("auth") or item.get("cookie") for item in requests)
        tokens = all(os.environ.get(key, "").startswith("tok_example_") for key in ("GITHUB_TOKEN", "GH_TOKEN"))
        self.report.add(clean and tokens, "05 AC-02", "공개 서버가 받은 요청에 Authorization·Cookie 없음(환경에 가짜 GITHUB_TOKEN·GH_TOKEN을 넣고)",
                        f"요청 {len(requests)}건" + ("" if tokens else ", 환경에 가짜 토큰 없음"))

    def explain_private(self) -> None:
        cases: list[tuple[str, str, str, tuple[str, ...], dict[str, dict]]] = []

        def case(label: str, identifier: str, name: str, reasons: tuple[str, ...], routes: dict[str, dict]) -> None:
            cases.append((label, identifier, name, reasons, routes))

        def tag() -> str:
            return secrets.token_hex(3)

        name = "gamma-" + tag()
        private = {"body": self.public_doc(name, private=True), "auth_only": True}
        case("(1) skills-sh인데 로그인해야 보이는 저장소", f"skills-sh/hejo-priv/skills/{name}", name, ("not_public",),
             {f"/hejo-priv/skills/HEAD/{root}{name}/SKILL.md": private for root in ("skills/", ".agents/skills/", ".claude/skills/", "")})
        name = "delta-" + tag()
        case("(2) 신뢰 목록 저장소인데 로그인해야 보임", f"anthropics/skills/skills/{name}", name, ("not_public",),
             {f"/anthropics/skills/HEAD/skills/{name}/SKILL.md": {"body": self.public_doc(name, private=True), "auth_only": True}})
        name = "epsilon-" + tag()
        case("(2) 일반 GitHub 저장소인데 로그인해야 보임", f"hejo-any/repo/tools/{name}", name, ("not_public",),
             {f"/hejo-any/repo/HEAD/tools/{name}/SKILL.md": {"body": self.public_doc(name, private=True), "auth_only": True}})
        name = "zeta-" + tag()
        case("(3) official인데 공개 원문 404", f"official/hejo-t7-none/{name}", name, ("not_public",), {})
        for index, identifier in enumerate(("clawhub/" + "eta-" + tag(), "lobehub/" + "eta-" + tag(), "browse-sh/" + "eta-" + tag(),
                                            "well-known:https://example.com/.well-known/skills/eta", "https://example.com/skills/eta/SKILL.md",
                                            "eta-" + tag())):
            case(f"(4-{index + 1}) 공개 주소를 정할 수 없는 식별자", identifier, "eta", ("not_public",), {})
        name = "theta-" + tag()
        case("(5) 이름이 다른 글", f"hejo-pub/skills/tools/{name}", name, ("not_public",),
             {f"/hejo-pub/skills/HEAD/tools/{name}/SKILL.md": {"body": self.public_doc("other-" + tag(), private=True)}})
        name = "iota-" + tag()
        case("(6) 연결 실패", f"hejo-drop/repo/tools/{name}", name, ("unreachable",),
             {f"/hejo-drop/repo/HEAD/tools/{name}/SKILL.md": {"drop": True}})
        name = "kappa-" + tag()
        landing = f"/hejo-landing/repo/HEAD/tools/{name}/SKILL.md"
        case("(6) 다른 주소로 넘김", f"hejo-redir/repo/tools/{name}", name, ("not_public", "unreachable"),
             {f"/hejo-redir/repo/HEAD/tools/{name}/SKILL.md": {"redirect": landing}, landing: {"body": self.public_doc(name, private=True)}})
        for label, identifier, name, reasons, routes in cases:
            self.set_routes(**routes)
            status, data, delta = self.explain(identifier, name, True)
            data = data if isinstance(data, dict) else {}
            followed = any(item["path"] == landing for item in delta["requests"])  # 넘긴 곳까지 따라갔는가
            quiet = delta["public"] == 0 if label.startswith("(4") else delta["public"] >= 1
            ok = (status == 200 and data.get("explanation") is None and data.get("reason") in reasons and delta["ai"] == 0
                  and not delta["notes"] and not followed and quiet)
            self.report.add(ok, "05 AC-08", f"{label}: AI 호출 0, skill_notes 행 0",
                            f"HTTP {status}, reason {data.get('reason')}, 공개 서버 +{delta['public']}, AI +{delta['ai']}, 새 행 {len(delta['notes'])}")
        before = self.snapshot()
        status, data = self.api.call("POST", "/skills/explain", {"identifier": "hejo-pub/skills/tools/lambda", "name": "lambda", "generate": True,
                                                                 "skill_md": "# " + PRIVATE_MARK + tag()})
        error = (data or {}).get("error") if isinstance(data, dict) else None
        delta = self.delta(before)
        self.report.add(status == 400 and isinstance(error, dict) and error.get("code") == "invalid_request" and delta["ai"] == 0
                        and delta["public"] == 0 and not delta["notes"], "05 AC-08", "(7) explain에 skill_md를 넣으면 400 invalid_request, AI 호출 0",
                        f"HTTP {status}")
        # (8) 고친 장터 스킬: 직원 폴더의 본문에 비공개 표식을 넣어도 AI는 공개 원문만 받는다.
        if self.fresh is None:
            raise Stop("(8) 새 스킬 설치 미완료")
        edited = self.fresh["text"] + "\n" + PRIVATE_MARK + tag() + "\n"
        code, _ = self.api.call("PUT", "/api/skills/content", {"name": self.fresh["name"], "content": edited, "profile": self.a})
        public = self.public_doc(self.fresh["name"])
        path = "/NousResearch/hermes-agent/HEAD/optional-skills/" + self.fresh["identifier"].removeprefix("official/") + "/SKILL.md"
        self.set_routes(**{path: {"body": public}})
        status, data, delta = self.explain(self.fresh["identifier"], self.fresh["name"], True)
        sent = delta["rows"][0].get("parts", "").split(",") if delta["rows"] else []
        self.report.add(code == 200 and status == 200 and delta["ai"] == 1 and sha(public) in sent and sha(edited) not in sent
                        and all(r.get("priv") == "no" for r in delta["rows"]), "05 AC-08",
                        "(8) 고친 장터 스킬: AI가 받은 글은 공개 원문이고 직원 폴더의 고친 본문이 아님", f"고치기 HTTP {code}, 설명 HTTP {status}, AI +{delta['ai']}")

    # -- 07 계속 보관 ----------------------------------------------------------------------------------------------
    def keep_locked(self) -> None:
        keep, prune = "hejo-keep-" + secrets.token_hex(3), "hejo-prune-" + secrets.token_hex(3)
        for name in (keep, prune):
            document = f"---\nname: {name}\ndescription: Written for the retention check.\n---\n\n# {name}\n\nRetention check.\n"
            code, _ = self.api.call("POST", "/api/skills", {"name": name, "content": document, "profile": self.a})
            if code != 200 or self.skill_dir(self.a, name) is None:
                raise Stop(f"비교용 스킬 만들기 HTTP {code}")
        # 직원이 익힌 스킬(자동 정리 대상)로 두고 마지막 사용을 40일 전으로 돌린다. 시험이 만든 임시 직원의 사용 기록만 고친다.
        usage_file = self.home(self.a) / "skills/.usage.json"
        usage = json.loads(usage_file.read_text(encoding="utf-8")) if usage_file.is_file() else {}
        old = (datetime.now(timezone.utc) - timedelta(days=ARCHIVE_DAYS + 10)).isoformat()
        hub = self.official["name"] if self.official else None
        for name in filter(None, (keep, prune, hub)):
            record = usage.setdefault(name, {})
            record.update(use_count=1, last_used_at=old, last_viewed_at=None, last_patched_at=None, created_at=old, state="active")
            if name != hub:
                record["created_by"] = "agent"
        usage_file.write_text(json.dumps(usage, indent=2, sort_keys=True), encoding="utf-8")
        code, _ = self.api.call("PUT", "/api/skills/lock", {"name": keep, "locked": True, "profile": self.a})
        rows = {row.get("name"): row for row in self.skills(self.a)}
        self.report.add(code == 200 and (rows.get(keep) or {}).get("locked") is True and (rows.get(prune) or {}).get("locked") is False,
                        "07 AC-02", "PUT /api/skills/lock 뒤 /api/skills의 locked가 참(비교용은 거짓)", f"HTTP {code}")
        result = subprocess.run([str(self.args.hermes_bin), "-p", self.a, "curator", "run"], capture_output=True, text=True, timeout=300,
                                cwd=str(self.root / "h/work"))
        self.report.log(f"curator run rc={result.returncode}\n{result.stdout[-2000:]}\n{result.stderr[-2000:]}")
        rows = {row.get("name"): row for row in self.skills(self.a)}
        archived = (self.home(self.a) / "skills/.archive" / prune).is_dir()
        self.report.add(result.returncode == 0 and keep in rows and self.skill_dir(self.a, keep) is not None, "07 AC-02",
                        f"계속 보관을 켠 스킬은 마지막 사용이 {ARCHIVE_DAYS + 10}일 전이어도 자동 정리 뒤에 남음", f"정리 종료 코드 {result.returncode}")
        self.report.add(result.returncode == 0 and prune not in rows and self.skill_dir(self.a, prune) is None and archived, "07 AC-02",
                        f"잠그지 않은 비교용 스킬은 {ARCHIVE_DAYS}일 규칙으로 보관됨(.archive로 옮겨짐)",
                        f"목록에 {'있음' if prune in rows else '없음'}, 보관 폴더 {'있음' if archived else '없음'}")
        if hub:
            self.report.observed("hub_skill_unused_40_days_survives_without_lock", "yes" if hub in rows else "no")
        self.tracked[f"{self.a}/{keep}"] = ""

    # -- 끝: 기록 검색과 교체 전 값 저장 ------------------------------------------------------------------------------
    def leaks(self) -> None:
        targets = [self.root / "gateway.log", self.model_log]
        for folder in (self.hh / "logs", self.hh / "hejo_app", *(self.hh / "profiles").glob("*/logs")):
            targets += [path for path in folder.rglob("*") if path.is_file()] if folder.is_dir() else []
        blobs = {path: path.read_bytes() for path in targets if path.is_file()}
        hits = sorted({path.name for path, data in blobs.items() for value in self.secrets if value.encode() in data})
        self.report.add(bool(self.secrets) and not hits, "08 AC-03·04",
                        "저장한 키 값이 플러그인 DB·게이트웨이 기록·Hermes 로그·가짜 모델 기록에 0건",
                        ("나온 파일 " + ",".join(hits)) if hits else f"값 {len(self.secrets)}개, 파일 {len(blobs)}개")
        hits = sorted(path.name for path, data in blobs.items() if PRIVATE_MARK.encode() in data)
        leaked = sum(1 for row in model_rows(self.model_log) if row.get("priv") == "yes")
        self.report.add(not hits and leaked == 0, "05 AC-08", "비공개 본문 표식이 플러그인 DB·로그에 0건이고 가짜 AI가 받은 요청에도 0건",
                        (("나온 파일 " + ",".join(hits)) if hits else "") + (f" AI 요청 {leaked}건" if leaked else "") or f"파일 {len(blobs)}개")

    def save_state(self) -> None:
        folders = {}
        for key in self.tracked:
            profile, name = key.split("/", 1)
            folder = self.skill_dir(profile, name)
            folders[key] = tree_hash(folder) if folder else "absent"
        notes = self.notes()
        self.state_path.write_text(json.dumps({"folders": folders, "notes": {key: list(value) for key, value in notes.items()},
                                               "stored": self.stored_identifier, "official": (self.official or {}).get("name")},
                                              ensure_ascii=False), encoding="utf-8")
        self.report.add(bool(folders) and "absent" not in folders.values() and bool(notes), "07 AC-01",
                        "교체 전 값 저장(설치한 스킬·직접 만든 스킬의 폴더 해시와 skill_notes 행)", f"폴더 {len(folders)}개, 행 {len(notes)}개")

    def main(self) -> None:
        step = self.report.step
        step("준비", "직원과 프로젝트 준비", self.setup)
        step("10절 미확정 (가)", "PluginLlm 동작 확인", self.plugin_llm)
        step("10절 미확정 (나)", "새 키 저장 뒤 다른 직원 파일 해시", self.early_key)
        step("01 AC-01~02", "공식 스킬 설치", self.install_official)
        step("01 AC-03", "새 세션에서 스킬 사용", self.use_official)
        step("03 AC-01·04", "이름이 같은 스킬·이미 있음·꺼진 이름", self.same_name)
        step("03 AC-05", "직원이 만든 같은 이름 스킬", self.owned_skill)
        step("06 AC-01·02", "새 스킬 목록·상세·설치", self.fresh_skill)
        step("08 AC-02", "설치한 스킬의 새 키 저장", self.new_key)
        step("08 AC-06", "값이 같은 기존 키", self.same_value_key)
        step("08 AC-07", "막힌 키 이름", self.blocked_keys)
        step("05 AC-02", "쉬운 설명 호출 수", self.explain_counts)
        step("05 AC-08", "공개로 확인되지 않은 본문", self.explain_private)
        step("07 AC-02", "계속 보관과 자동 정리", self.keep_locked)
        step("08 AC-03·04", "기록 검색", self.leaks)
        step("07 AC-01", "교체 전 값 저장", self.save_state)

    def replaced(self) -> None:
        def check() -> None:
            if not self.state_path.is_file():
                raise Stop("교체 전 값 없음")
            state = json.loads(self.state_path.read_text(encoding="utf-8"))
            status, _ = self.api.call("GET", "/health")
            self.report.add(status == 200, "07 AC-01", "교체한 플러그인이 다시 마운트됨", "" if status == 200 else f"HTTP {status}")
            folders = {}
            for key in state["folders"]:
                profile, name = key.split("/", 1)
                folder = self.skill_dir(profile, name)
                folders[key] = tree_hash(folder) if folder else "absent"
            changed = sorted(key.split("/", 1)[1] for key in folders if folders[key] != state["folders"][key])
            self.report.add(bool(folders) and not changed, "07 AC-01", "플러그인 교체 전후 설치한 스킬·직접 만든 스킬의 폴더 해시가 같음",
                            f"달라진 폴더 {len(changed)}개" if changed else f"폴더 {len(folders)}개")
            notes = {key: list(value) for key, value in self.notes().items()}
            self.report.add(bool(notes) and notes == state["notes"], "07 AC-01", "플러그인 교체 전후 skill_notes 행이 같음", f"행 {len(notes)}개")
            names = {row.get("name") for row in self.skills(self.a) if row.get("provenance") == "hub"}
            self.report.add(state["official"] in names, "07 AC-01", "교체 뒤에도 설치한 스킬이 A의 /api/skills에 hub 출처로 있음")
            if state["stored"]:
                expected = json.loads(state["notes"][state["stored"]][1])
                code, data, delta = self.explain(state["stored"], state["stored"].rsplit("/", 1)[-1], False)
                self.report.add(code == 200 and (data or {}).get("explanation") == expected and delta["ai"] == 0 and delta["public"] == 0,
                                "07 AC-01", "교체 뒤 저장된 쉬운 설명이 AI·공개 서버 호출 없이 그대로 나옴", f"HTTP {code}")

        self.report.step("07 AC-01", "플러그인 교체 뒤 대조", check)


def run(args: argparse.Namespace) -> int:
    root = checked_root(args.root)
    if Path(os.environ.get("HERMES_HOME", "")).resolve() != root / "h/.hermes" or not args.base.startswith("http://127.0.0.1:"):
        return 2
    sys.path.insert(0, str(Path(__file__).resolve().parent))
    try:
        import check_compat
    finally:
        sys.path.pop(0)
    report = Report(root / "skills-debug.log")
    try:
        cookie = check_compat.login(args.base, args.username, args.password_file.read_text(encoding="utf-8").strip())
    except Exception as exc:  # noqa: BLE001
        report.add(False, "준비", "HEJO 로그인", f"검사 중단({type(exc).__name__})")
        return 1
    driver = Run(args, check_compat.Api(args.base, cookie, timeout=120.0), report, check_compat)
    sys.path.insert(0, str(Path(__file__).resolve().parent))  # explain_counts가 가짜 모델의 고정 답을 읽는다
    driver.main() if args.phase == "main" else driver.replaced()
    print(f"SUMMARY skills {report.total - report.failed} passed, {report.failed} failed", flush=True)
    return 1 if report.failed else 0


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    commands = parser.add_subparsers(dest="command", required=True)
    public = commands.add_parser("public")
    public.add_argument("--dir", required=True, type=Path)
    ready = commands.add_parser("prepare")
    ready.add_argument("--root", required=True, type=Path)
    ready.add_argument("--plugin-root", required=True, type=Path)
    ready.add_argument("--public-port", required=True, type=int)
    ready.add_argument("--src", type=Path)
    ready.add_argument("--fixtures", action="store_true")
    runner = commands.add_parser("run")
    runner.add_argument("--phase", required=True, choices=("main", "replaced"))
    for option in ("root", "src", "hermes-bin", "password-file", "plugin-root"):
        runner.add_argument("--" + option, required=True, type=Path)
    runner.add_argument("--base", required=True)
    runner.add_argument("--username", required=True)
    args = parser.parse_args()
    if args.command == "public":
        return serve_public(args.dir)
    if args.command == "prepare":
        return prepare(args)
    return run(args)


if __name__ == "__main__":
    sys.exit(main())
