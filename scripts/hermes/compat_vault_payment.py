"""check-compat.sh --vault-payment 전용. 임시 복제본·임시 HOME·임시 Ego Lite로 결제 승인 종단을 검사한다.

실제 돈·실계정·운영 데이터는 쓰지 않는다. 운영 Ego 서비스·운영 프로필·다른 프로세스는 조회하지 않고, 이 시험이 띄운
자식(Ego Lite 앱 프로세스 그룹, 가상 결제 제공자, Hermes 게이트웨이)만 다룬다. 출력은 PASS·FAIL·INFO 한 줄씩이며
경로·토큰·식별자·거래 값 원문 대신 일치 여부와 건수만 쓴다.

흐름
1. 설치본 Ego Lite를 임시 프로필·고유 서비스 이름으로 띄우고 분리 증거 (a)(b)(c)를 확인한다.
2. 직원 작업 공간 탭에 루프백 가상 결제 페이지를 연다(직원 모델이 결제 직전까지 준비한 상태를 시험 도구가 대신 만든다).
3. 0600 설정(HEJO_VAULT_EGO_CONFIG)·직원 요청 도구 시범 설정·임시 소프트웨어 P-256 기기 등록 뒤 Hermes 웹앱(플러그인 포함)을 띄운다.
4. 실제 HTTP API로 헤드·직원 고용, 헤드 지정, 프로젝트·주제를 만든다. 가짜 모델이 직원 턴에서 결제 요청 → 대기를 부른다.
5. approval.pending.v2 카드의 거래 조건을 대조하고 서명해 decide.v2를 보낸다. 반례 넷을 함께 본다.
"""
from __future__ import annotations

import base64
import hashlib
import http.client
import json
import os
import re
import secrets
import signal
import subprocess
import sys
import threading
import time
from contextlib import closing
from pathlib import Path

from check_compat import Api, login, wait_until

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts/vault/ego/live"))
sys.path.insert(0, str(ROOT / "plugin"))
try:
    import run_isolated as ego
    from cryptography.hazmat.primitives import hashes, serialization
    from cryptography.hazmat.primitives.asymmetric import ec
    from hejo_app.vault_devices import VaultDevices
    from hejo_app.vault_types import signing_data_v2
finally:
    sys.path.pop(0)
    sys.path.pop(0)

HEAD, STAFF = "hejo-head", "hejo-pay"
ALIAS = ego.ALIAS
EXPECTED = {"action": "payment.use", "operation": "execute", "amountMinor": "1000", "currency": "KRW",
            "payee": "fixture merchant", "product": "fixture item", "last4": "4242", "origin": ALIAS,
            "manager": "onepassword", "profile": STAFF, "head": HEAD}
FAILED = []


def report(ok, name, detail=""):
    print(("PASS " if ok else "FAIL ") + name + (f": {detail}" if detail and not ok else ""), flush=True)
    if not ok:
        FAILED.append(name)
    return ok


def info(text):
    print("INFO " + text, flush=True)


class Stop(Exception):
    """이후 단계가 앞 단계 결과에 기대므로 중단한다(이미 FAIL을 출력했다)."""


def need(ok, name, detail=""):
    if not report(ok, name, detail):
        raise Stop(name)


# -- HTTP ----------------------------------------------------------------------------------------------------------
class Web:
    def __init__(self, addr, password):
        self.addr = addr
        self.cookie = login("http://" + addr, "hejo", password)
        self.api = Api("http://" + addr, self.cookie, timeout=90)

    def vault(self, action, params):
        """POST /vault(헤드 승인 경로). (상태, 본문). 응답 원문은 출력하지 않는다."""
        body = json.dumps({"profile": HEAD, "action": action, "params": params}).encode()
        with closing(http.client.HTTPConnection(self.addr, timeout=90)) as client:
            client.request("POST", "/api/plugins/hejo_app/vault", body, {
                "Cookie": self.cookie, "Content-Type": "application/json", "X-Hejo-Vault": "1"})
            response = client.getresponse()
            raw = response.read()
        try:
            return response.status, json.loads(raw) if raw else None
        except ValueError:
            return response.status, None


class Device:
    """임시 소프트웨어 P-256 키(실제 Secure Enclave 아님). 임시 HERMES_HOME의 기기 등록부에만 등록한다."""

    def __init__(self, base):
        self.key = ec.generate_private_key(ec.SECP256R1())
        raw = self.key.public_key().public_bytes(serialization.Encoding.X962,
                                                 serialization.PublicFormat.UncompressedPoint)
        self.id = hashlib.sha256(raw).hexdigest()
        VaultDevices(base).register(base64.b64encode(raw).decode(), self.id)

    def sign(self, item, decision):
        signature = self.key.sign(signing_data_v2(item, decision), ec.ECDSA(hashes.SHA256()))
        return base64.b64encode(signature).decode()


# -- 프로세스 --------------------------------------------------------------------------------------------------------
def free_port():
    import socket
    while True:
        with socket.socket() as sock:
            sock.bind(("127.0.0.1", 0))
            port = sock.getsockname()[1]
        if port != 9119:
            return port


def stop_group(proc, wait=10):
    if proc is None or proc.poll() is not None:
        return True
    for sig in (signal.SIGTERM, signal.SIGKILL):
        try:
            os.killpg(proc.pid, sig)
        except (ProcessLookupError, PermissionError):
            pass
        try:
            proc.wait(timeout=wait)
            return True
        except subprocess.TimeoutExpired:
            continue
    return proc.poll() is not None


class NetWatch(threading.Thread):
    """이 시험이 띄운 PID만 lsof로 2초마다 본다. 루프백 밖 연결 수만 센다."""

    def __init__(self, pids):
        super().__init__(daemon=True)
        self.pids = ",".join(str(p) for p in pids)
        self.seen, self.external, self.failed = 0, set(), False
        self.stop = threading.Event()

    def run(self):
        while not self.stop.is_set():
            try:
                out = subprocess.run(["/usr/sbin/lsof", "-nP", "-a", "-p", self.pids, "-i"], capture_output=True,
                                     text=True, timeout=20, check=False).stdout
            except (OSError, subprocess.TimeoutExpired):
                self.failed = True
                return
            for line in out.splitlines()[1:]:
                name = line.split()[8] if len(line.split()) > 8 else ""
                self.seen += 1
                if not re.search(r"127\.0\.0\.1|localhost|\[::1\]|\*:", name):
                    self.external.add(name)
            self.stop.wait(2)


# -- 헤드 도구 진단(임시 설치 사본에만) ---------------------------------------------------------------------------------
# 값은 남기지 않고 조건별 일치 여부만 diag 파일에 한 줄씩 쓴다. 저장소의 제품 코드는 바꾸지 않는다.
_DIAG_HELPERS = '''

def _hejo_diag(stage, **flags):
    try:
        import json as _json, os as _os, sys as _sys
        from pathlib import Path as _Path
        here = _Path(__file__).resolve()
        plugin = here.parents[2]
        runtime = _sys.modules.get("hejo_app.runtime")
        flags["copy_root"] = plugin.parents[2].name != "profiles"
        flags["runtime_loaded"] = (runtime is not None
                                   and _Path(runtime.__file__).resolve() == here.parents[1] / "runtime.py"
                                   and getattr(runtime, "_current", None) is not None)
        try:
            from hermes_constants import get_default_hermes_root, get_hermes_home, get_process_hermes_home
            root = _Path(get_default_hermes_root()).resolve()
            flags["runtime_present"] = runtime is not None
            flags["runtime_is_root_install"] = runtime is not None and _Path(runtime.__file__).resolve() == (
                root / "plugins" / "hejo_app" / "hejo_app" / "runtime.py")
            for name, value in (("process_home", get_process_hermes_home()), ("request_home", get_hermes_home())):
                home = _Path(value).resolve()
                flags[name] = "root" if home == root else "profile" if home.parent == root / "profiles" else "other"
        except Exception as exc:
            flags["home_error"] = type(exc).__name__
        flags["pid"] = _os.getpid()
        with open(DIAG_PATH, "a") as stream:
            stream.write(_json.dumps({"stage": stage, **flags}) + "\\n")
    except Exception:
        pass
'''


def patch_head_tool(plugin, diag_path, *, fix):
    """임시 설치 사본의 head/tool.py에 거절 조건 표식을 넣는다. fix면 __init__.py의 헤드 도구 홈 판정을 수정안으로 바꾼다."""
    tool = plugin / "hejo_app/head/tool.py"
    source = tool.read_text()
    edits = (
        ("    registered = ctx.profile_name\n    origin = home_profile()\n",
         "    registered = ctx.profile_name\n    origin = home_profile()\n"
         "    _hejo_diag('register', registered_eq_origin=registered == origin,"
         " registered_is_default=registered == 'default', origin_is_default=origin == 'default')\n"),
        ("            if not (isinstance(session, str) and session.strip()):\n                return refuse(NOT_ALLOWED)\n"
         "            if not (registered and registered == origin == ctx.profile_name == home_profile()):\n"
         "                return refuse(NOT_ALLOWED)\n",
         "            if not (isinstance(session, str) and session.strip()):\n"
         "                _hejo_diag('handler_session_empty')\n                return refuse(NOT_ALLOWED)\n"
         "            try:\n                _now = home_profile()\n            except Exception:\n                _now = None\n"
         "            if not (registered and registered == origin == ctx.profile_name == _now):\n"
         "                _hejo_diag('handler_identity_mismatch', registered_eq_origin=registered == origin,"
         " registered_eq_ctx=registered == ctx.profile_name, registered_eq_home_now=registered == _now,"
         " origin_eq_ctx=origin == ctx.profile_name, origin_eq_home_now=origin == _now,"
         " ctx_eq_home_now=ctx.profile_name == _now, home_now_error=_now is None,"
         " registered_is_default=registered == 'default', origin_is_default=origin == 'default',"
         " ctx_is_default=ctx.profile_name == 'default', home_now_is_default=_now == 'default')\n"
         "                return refuse(NOT_ALLOWED)\n"
         "            _hejo_diag('handler_identity_ok')\n"),
        ("        if profile != self.scope.head():\n            return None\n"
         "        return self.mem.head_session(profile, session)\n",
         "        if profile != self.scope.head():\n            _hejo_diag('flags_not_head')\n            return None\n"
         "        found = self.mem.head_session(profile, session)\n"
         "        try:\n"
         "            rows = self.mem.store.all('SELECT hermes_session_id FROM topic_sessions WHERE profile = ?', (profile,))\n"
         "        except Exception:\n            rows = []\n"
         "        _hejo_diag('flags_ok' if found else 'flags_session_missing', head_rows=len(rows) > 0,"
         " session_in_db=any(r['hermes_session_id'] == session for r in rows))\n"
         "        return found\n"),
    )
    for old, new in edits:
        require_once = source.count(old) == 1
        if not require_once:
            raise Stop("진단 표식 위치")
        source = source.replace(old, new)
    tool.write_text(source + f"\nDIAG_PATH = {str(diag_path)!r}\n" + _DIAG_HELPERS)
    if fix:
        init = plugin / "__init__.py"
        text = init.read_text()
        anchors = (
            ("        from .hejo_app.adapter import studio_home_profile\n"
             "        from .hejo_app.head.tool import TOOL_SCHEMA as HEAD_SCHEMA",
             "        from .hejo_app.adapter import device_home_profile, studio_home_profile\n"
             "        from .hejo_app.head.tool import TOOL_SCHEMA as HEAD_SCHEMA"),
            ("make_head_handler(ctx, studio_home_profile, dispatch_head)",
             "make_head_handler(ctx, device_home_profile, dispatch_head)"),
            # 고용 때 복제된 프로필 사본의 도구도 같은 프로세스의 루트 설치 런타임으로만 중계한다.
            ("        def dispatch_head(profile, session, args):\n"
             "            runtime = sys.modules.get(\"hejo_app.runtime\")\n"
             "            expected = Path(__file__).resolve().parent / \"hejo_app\" / \"runtime.py\"\n",
             "        def dispatch_head(profile, session, args):\n"
             "            runtime = sys.modules.get(\"hejo_app.runtime\")\n"
             "            from hermes_constants import get_default_hermes_root\n"
             "            expected = (Path(get_default_hermes_root()).resolve() / \"plugins\" / \"hejo_app\""
             " / \"hejo_app\" / \"runtime.py\")\n"),
        )
        for old, new in anchors:
            if text.count(old) != 1:
                raise Stop("수정안 위치")
            text = text.replace(old, new)
        init.write_text(text)


def read_diag(path, gateway_pid):
    """진단 줄을 단계별로 묶어 INFO로 낸다(pid는 웹앱 프로세스와의 일치 여부로만 바꾼다)."""
    if not path.exists():
        info("진단 헤드 도구 표식 없음")
        return []
    rows = []
    for line in path.read_text().splitlines():
        row = json.loads(line)
        row["webapp_process"] = row.pop("pid", None) == gateway_pid
        rows.append(row)
    seen = {}
    for row in rows:
        key = json.dumps(row, sort_keys=True, ensure_ascii=False)
        seen[key] = seen.get(key, 0) + 1
    for key, count in seen.items():
        info(f"진단 헤드 도구 ×{count} {key}")
    return rows


# -- 시나리오 도우미 -------------------------------------------------------------------------------------------------
def card_matches(item):
    checks = {key: item.get(key) == value for key, value in EXPECTED.items()}
    checks["fields"] = set(item) == {
        "server", "device", "session", "head", "profile", "requester", "topicRef", "deliveryRef", "generation",
        "sourceRef", "action", "manager", "id", "nonce", "expires", "origin", "instrumentRef", "last4",
        "targetDigest", "pendingRef", "payee", "product", "currency", "amountMinor", "operation"}
    return all(checks.values()), ",".join(k for k, v in checks.items() if not v)


def run(src, binary, port, password_file, node, mode=None):
    root = src.parent
    hh = Path(os.environ["HERMES_HOME"]).resolve()
    if not (root.parent == Path("/tmp").resolve() and re.fullmatch(r"hcc\.[a-zA-Z0-9]{6}", root.name)
            and src.name == "hermes" and binary == src / ".hermes/bin/hermes" and hh == root / "h/.hermes"
            and Path(os.environ["HOME"]).resolve() == root / "h" and port != 9119
            and Path(sys.prefix).resolve() == root / "venv"):
        raise Stop("임시 복제본 경로")
    import yaml

    config = yaml.safe_load((hh / "config.yaml").read_text())
    # 제목 생성 요청이 같은 사용자 글로 각본을 한 번 더 부르지 않게 한다.
    config.setdefault("auxiliary", {})["title_generation"] = {"enabled": False}
    # 운영 설치 재현(대역): 설정 마법사가 저장하는 플랫폼 기본 도구 목록과 install.sh의 배포 커밋 표식.
    # 직원 도구 설치기는 둘 중 하나라도 없으면 설치하지 않는다. 고용 때 이 설정·플러그인이 직원 프로필로 복제된다.
    config["platform_toolsets"] = {"cli": ["hermes-cli"]}
    (hh / "config.yaml").write_text(yaml.safe_dump(config, sort_keys=False))
    commit = subprocess.run(["git", "-C", str(ROOT), "rev-parse", "HEAD"], capture_output=True, text=True,
                            timeout=30, check=False).stdout
    if not re.fullmatch(r"[0-9a-f]{40}\n", commit):
        raise Stop("배포 커밋 표식")
    marker = hh / "plugins/hejo_app/.installed-commit"
    with marker.open("x") as stream:
        stream.write(commit)
    info("대역: 운영 설치 상태 재현(루트 설정 platform_toolsets.cli=[hermes-cli], 플러그인 .installed-commit=저장소 HEAD)")
    diag_path = None
    if mode:
        diag_dir = root / "diag"
        diag_dir.mkdir(mode=0o700)
        diag_path = diag_dir / "head.jsonl"
        patch_head_tool(hh / "plugins/hejo_app", diag_path, fix=mode == "--head-fix")
        info("대역: 임시 설치 사본 head/tool.py에 거절 조건 표식(값 없음)"
             + (", __init__.py 헤드 도구 수정안 적용(홈 판정 device_home_profile, 중계 대상은 루트 설치 런타임)" if mode == "--head-fix" else ""))

    ego_dir = root / "e"
    app = fixture = gateway = watch = None
    space = None
    setup = None
    try:
        # 1. 설치본 Ego Lite 격리 실행(자식 프로세스 그룹)
        try:
            app, server, cli, version = ego.launch_app(ego_dir)
            info(f"Ego Lite 설치본 판 {version}, 고유 서비스 이름·임시 프로필로 자식 실행")
            need(ego.child_has_profile(app, ego_dir / "profile"), "Ego 분리 (a) 자식 명령줄에 임시 프로필")
            ego.wait_ready(cli, server, str(ego_dir / "home"), app)
        except ego.Blocked as exc:
            need(False, "Ego 설치본 실행", str(exc))
        report(True, "Ego 전용 서비스 연결(전용 이름만, 기본 서비스 탐색 없음)")
        runner, setup = ego.make_setup(cli, server, str(ego_dir / "home"))
        fixture = ego.Fixture(ego_dir / "tmp", node)
        try:
            workspace = ego.prove_isolation(setup, ego_dir / "profile", fixture)
        except SystemExit:
            need(False, "Ego 분리 (b)(c)")
        space = workspace["space"]
        report(True, "Ego 분리 (b) 브라우저 보고 프로필 경로·(c) 저장소 표식이 임시 폴더 안")
        checkout = fixture.origin + "/hejo-payment-fixture"
        need(ego.open_checkout(setup, space, checkout), "직원 작업 공간 탭에 루프백 가상 결제 페이지")
        info("대역: 직원 모델이 결제 버튼 직전까지 준비하는 단계는 시험 도구가 직원 작업 공간 탭을 대신 열어 만든다")

        # 2. 0600 설정·시범 직원·기기 등록
        ego_config = root / "ego.json"
        fd = os.open(ego_config, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        with os.fdopen(fd, "w") as stream:
            json.dump({"profiles": {STAFF: {"server": server, "context": workspace["context"], "space": space,
                                            "name": workspace["name"], "cli": cli,
                                            "loopback": {fixture.origin: ALIAS}}}}, stream)
        base = hh / "hejo_app"
        base.mkdir(mode=0o700, exist_ok=True)
        fd = os.open(base / "vault-staff-mode", os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        with os.fdopen(fd, "w") as stream:
            stream.write(f"pilot:{STAFF}\n")
        device = Device(base)
        report(True, "0600 Ego 설정·직원 요청 도구 시범 설정·임시 소프트웨어 P-256 기기 등록")
        info("대역: 기기 서명은 임시 소프트웨어 P-256 키(실제 Secure Enclave 아님), 헤드 앱 화면 대신 시험 도구가 카드 조회·서명")

        # 3. Hermes 웹앱(플러그인 포함)
        work = root / "h/work"
        work.mkdir(exist_ok=True)
        log = open(root / "gateway.log", "ab")
        gateway = subprocess.Popen([str(binary), "gateway", "run", "--listen", f"127.0.0.1:{port}"], cwd=work,
                                   env=dict(os.environ, HEJO_VAULT_EGO_CONFIG=str(ego_config)),
                                   stdin=subprocess.DEVNULL, stdout=log, stderr=log, start_new_session=True)
        log.close()

        def status():
            try:
                with closing(http.client.HTTPConnection("127.0.0.1", port, timeout=3)) as client:
                    client.request("GET", "/api/status")
                    response = client.getresponse()
                    return response.status == 200 and json.loads(response.read()).get("auth_required") is True
            except (OSError, ValueError):
                return False

        need(wait_until(lambda: gateway.poll() is None and status(), 240, 1) is True,
             "Hermes 웹앱 기동(임의 루프백 포트, 비밀번호 로그인, HEJO_VAULT_EGO_CONFIG)")
        watch = NetWatch([gateway.pid, app.pid])
        watch.start()
        web = Web(f"127.0.0.1:{port}", password_file.read_text().strip())
        api = web.api

        # 4. 헤드·직원·프로젝트
        for name, label in ((HEAD, "시험 헤드"), (STAFF, "결제 시험 직원")):
            code, _ = api.call("POST", "/hire", {"template": "developer", "name": name, "display_name": label})
            need(code == 201, f"고용 {name}", f"HTTP {code}")
        code, head = api.call("GET", "/head")
        need(code == 200 and isinstance(head, dict), "헤드 조회", f"HTTP {code}")
        code, head = api.call("PUT", "/head", {"profile": HEAD, "revision": head.get("revision")})
        need(code == 200 and head.get("profile") == HEAD and head.get("project_id"), "헤드 지정(PUT /head)",
             f"HTTP {code}")
        head_project = head["project_id"]

        def staff_state():
            code_, data = web.vault("approval.pending", {"device": device.id})
            return code_ == 200 and (data or {}).get("staff", {}).get(STAFF) == "installed"

        if wait_until(staff_state, 150, 3) is not True:
            # 진단: 상태 단어와 설치기의 고정 문구, 설정 키 유무만 출력한다.
            code, data = web.vault("approval.pending", {"device": device.id})
            state = ((data or {}).get("staff") or {}).get(STAFF, "없음") if code == 200 else f"HTTP {code}"
            reason = "확인 안 함"
            staff_config = yaml.safe_load((hh / "profiles" / STAFF / "config.yaml").read_text()) or {}
            try:
                from hejo_app.vault_staff_install import StaffInstallError, inspect_staff
                reason = inspect_staff(hh / "profiles" / STAFF)
            except StaffInstallError as exc:
                reason = str(exc)
            except Exception as exc:
                reason = type(exc).__name__
            platforms = staff_config.get("platform_toolsets")
            info(f"직원 설정 키: platform_toolsets.cli={'있음' if isinstance(platforms, dict) and 'cli' in platforms else '없음'}"
                 f" toolsets={'있음' if 'toolsets' in staff_config else '없음'}"
                 f" plugins={'있음' if 'plugins' in staff_config else '없음'}"
                 f" 최상위 키={','.join(sorted(map(str, staff_config)))}"
                 f" platform_toolsets 키={','.join(sorted(map(str, platforms))) if isinstance(platforms, dict) else '-'}")
            need(False, "직원 요청 도구 설치(시범 직원, approval.pending staff=installed)",
                 f"상태 {state}, 설치기 판정 {reason}")
        report(True, "직원 요청 도구 설치(시범 직원, approval.pending staff=installed)")
        pay_work = work / "pay"
        pay_work.mkdir()
        code, project = api.call("POST", "/projects", {"name": "가상 결제", "members": [STAFF], "lead": STAFF,
                                                      "workspace_path": str(pay_work)})
        need(code == 201, "프로젝트 만들기", f"HTTP {code}")
        pid = project["id"]

        def cards():
            code_, data = web.vault("approval.pending.v2", {"device": device.id})
            if code_ != 200 or not isinstance(data, dict) or data.get("registered") is not True:
                return None
            return data

        def wait_card(timeout=90):
            found = wait_until(lambda: (lambda d: d and len(d["items"]) == 1 and d["items"][0])(cards()), timeout, 0.5)
            return found or None

        def decide(item, decision, signature=None):
            params = {"device": device.id, "id": item["id"], "decision": decision,
                      "signature": signature or device.sign(item, decision)}
            return web.vault("approval.decide.v2", params), params["signature"]

        def start(project_id, text, to):
            code_, sent = api.call("POST", f"/projects/{project_id}/topics/start", {"text": text, "to": [to]})
            if code_ != 201:
                return None, None
            return sent["topic"]["id"], sent["deliveries"][0]["id"]

        def reply(tid, *, delivery=None, text=None, timeout=150):
            def done():
                code_, page = api.call("GET", f"/topics/{tid}/messages", query={"limit": "50"})
                if code_ != 200:
                    return None
                for m in page.get("items", []):
                    if (m.get("author_kind") == "agent" and m.get("state") == "completed"
                            and (delivery is None or m.get("delivery_id") == delivery)
                            and (text is None or (m.get("text") or "").strip() == text)):
                        return m
                return None
            return wait_until(done, timeout, 1)

        def counts():
            stats = fixture.stats()
            return stats["submissions"], stats["confirmations"]

        info("대역: 반례 (a)(b)(d)는 직원 주제를 HTTP API로 직접 시작하고, 정상 결제는 헤드 주제의 hejo_head connect 위임을 먼저 시도한다")

        # 5-a. 거절 → 클릭 0
        tid, delivery = start(pid, "[[pay-execute]]", STAFF)
        need(tid is not None, "반례(a) 직원 주제 시작")
        item = wait_card()
        ok, bad = card_matches(item or {})
        need(bool(item) and ok, "반례(a) 헤드 카드 1장·거래 조건(금액·통화·수취인·상품·끝 4자리·출처)", bad or "카드 없음")
        before = counts()
        (code, result), _ = decide(item, "deny")
        report(code == 200 and isinstance(result, dict) and (result.get("decision"), result.get("state"))
               == ("denied", "not_started"), "반례(a) deny → denied/not_started", f"HTTP {code}")
        answer = reply(tid, delivery=delivery)
        report(bool(answer) and (answer.get("text") or "").strip() == "HEJO_PAY_WAIT_FAILED",
               "반례(a) 직원 대기 결과 ok:false·업무 중단")
        report(counts() == before == (0, 0), "반례(a) 가상 결제 버튼 클릭 0건")

        # 5-b. 카드 표시 뒤 페이지 금액 변경 → failed·클릭 0
        tid, delivery = start(pid, "[[pay-execute]]", STAFF)
        need(tid is not None, "반례(b) 직원 주제 시작")
        item = wait_card()
        ok, bad = card_matches(item or {})
        need(bool(item) and ok, "반례(b) 헤드 카드 거래 조건", bad or "카드 없음")
        changed = setup("""
const task = await useTaskSpace(D.space);
const page = task.page("p1");
const ok = await page.evaluate(amount => {
  const node = document.getElementById("hejo-order");
  const order = JSON.parse(node.textContent);
  order.amountMinor = amount;
  node.textContent = JSON.stringify(order);
  return JSON.parse(document.getElementById("hejo-order").textContent).amountMinor === amount;
}, D.amount);
console.log("SETUP " + JSON.stringify({ok}));
""", {"space": space, "amount": "990000"})
        need(changed.get("ok") is True, "반례(b) 카드 표시 뒤 가상 페이지 문서의 금액 변경(탐색 없음)")
        before = counts()
        (code, result), _ = decide(item, "approve")
        report(code == 200 and isinstance(result, dict) and (result.get("decision"), result.get("state"))
               == ("approved", "failed"), "반례(b) 승인 서명 → approved/failed", f"HTTP {code}")
        answer = reply(tid, delivery=delivery)
        report(bool(answer) and (answer.get("text") or "").strip() == "HEJO_PAY_WAIT_FAILED",
               "반례(b) 직원 대기 결과 ok:false·업무 중단")
        report(counts() == before == (0, 0), "반례(b) 가상 결제 버튼 클릭 0건")

        # 새 주문으로 페이지를 다시 연다(직원이 새 주문을 결제 직전까지 다시 준비한 상태의 대역).
        need(fixture.order(order_id="fixture-order-2").get("ok") is True
             and ego.open_checkout(setup, space, checkout), "정상 결제용 새 가상 주문 페이지")

        # 4. 정상: 헤드 위임 → 직원 결제 요청 → 카드 → 승인 → 확정 → ok:true → 재개 → 위임 보고
        head_tid, _ = start(head_project, f"[[pay-delegate:{pid}:{STAFF}]]", HEAD)
        need(head_tid is not None, "정상 헤드 주제 시작(관제실)")
        known = {t["id"] for t in (api.call("GET", f"/projects/{pid}/topics", query={"filter": "all", "limit": "50"})[1]
                                   or {}).get("items", [])}

        def head_outcome():
            data = cards()
            if data and len(data["items"]) == 1:
                return "card", data["items"][0]
            if reply(head_tid, text="HEJO_HEAD_CONNECT_FAILED", timeout=0.1):
                return "refused", None
            return None

        outcome = wait_until(head_outcome, 150, 0.5) or ("timeout", None)
        delegated_path = outcome[0] == "card"
        item = outcome[1]
        if not delegated_path:
            # 진단: 헤드 도구 거절 문구는 가짜 모델 기록에 남는다. DB는 건수만 읽는다.
            import sqlite3
            with closing(sqlite3.connect(f"file:{hh / 'hejo_app/hejo.db'}?mode=ro", uri=True)) as db:
                rows = db.execute("SELECT hermes_session_id FROM topic_sessions WHERE profile=?", (HEAD,)).fetchall()
            ids = [r[0] for r in rows if r[0]]
            stores = [p for p in (hh / "profiles" / HEAD).rglob("*.db") if p.is_file()] + \
                     [p for p in hh.glob("*.db") if p.is_file()]
            found = sum(any(i.encode() in p.read_bytes() for p in stores) for i in ids)
            info(f"차단 헤드 위임: hejo_head connect {outcome[0]}(헤드 도구 거절). 헤드 주제 세션 {len(rows)}행·"
                 f"Hermes 세션 ID {len(ids)}개 중 Hermes 저장소에서 찾은 것 {found}개")
            info("대역(폴백): 정상 결제를 직원 주제 직접 시작으로 진행한다. 헤드 위임·위임 보고 판정은 제외한다")
            tid, delivery = start(pid, "[[pay-execute]]", STAFF)
            need(tid is not None, "정상(폴백) 직원 주제 시작")
            item = wait_card()
        ok, bad = card_matches(item or {})
        need(bool(item) and ok, "정상 헤드 카드 1장·거래 조건(금액·통화·수취인·상품·끝 4자리·출처)"
             + ("(헤드 위임 경로)" if delegated_path else "(직원 직접 시작 폴백)"), bad or "카드 없음")
        before = counts()
        (code, result), signature = decide(item, "approve")
        report(code == 200 and isinstance(result, dict) and (result.get("decision"), result.get("state"))
               == ("approved", "succeeded"), "정상 승인 서명 → decide.v2 approved/succeeded", f"HTTP {code}")
        after = counts()
        report(before == (0, 0) and after == (1, 1), "정상 가상 제공자 제출 1건·확정 1건")
        # 5-c. 같은 서명 재전송 → 400·추가 제출 0
        (code, _), _ = decide(item, "approve", signature)
        report(code == 400, "반례(c) 같은 서명 재전송 400", f"HTTP {code}")
        report(counts() == after, "반례(c) 재전송 뒤 추가 제출 0건")

        if delegated_path:
            topics = (api.call("GET", f"/projects/{pid}/topics", query={"filter": "all", "limit": "50"})[1] or {})
            delegated = [t["id"] for t in topics.get("items", []) if t["id"] not in known]
            need(len(delegated) == 1, "정상 위임으로 만든 직원 주제 1개")
            tid = delegated[0]
        answer = reply(tid, text="HEJO_PAY_RESUMED")
        resumed = bool(answer) and any(a.get("name") == "terminal" for a in answer.get("activities") or [])
        report(resumed, "정상 원 직원 업무 재개(같은 턴 대기 ok:true 뒤 도구 1회·완료)")
        if delegated_path:
            report(bool(reply(head_tid, text="HEJO_HEAD_REPORT_OK", timeout=180)),
                   "정상 위임 보고가 헤드 주제로 돌아와 헤드가 답함")

        # 5-d. fill 요청 → 카드 0
        seen = []
        tid, delivery = start(pid, "[[pay-fill]]", STAFF)
        need(tid is not None, "반례(d) 직원 주제 시작")

        def fill_done():
            data = cards()
            seen.append(len(data["items"]) if data else -1)
            return reply(tid, delivery=delivery, timeout=0.1)

        answer = wait_until(fill_done, 120, 0.5)
        report(bool(seen) and max(seen) == 0 and min(seen) == 0, "반례(d) fill 요청 → 헤드 카드 0장",
               f"관측 최대 {max(seen) if seen else '없음'}")
        report(bool(answer) and (answer.get("text") or "").strip() == "HEJO_PAY_WAIT_FAILED",
               "반례(d) 직원 대기 결과 ok:false·업무 중단")
        report(counts() == after, "반례(d) 추가 제출 0건")

        # 결과 목록과 모델 기록 대조
        data = cards() or {}
        rows = [(r.get("decision"), r.get("state")) for r in data.get("results", [])
                if r.get("profile") == STAFF and r.get("action") == "payment.use"]
        report(sorted(rows) == sorted([("denied", "not_started"), ("approved", "failed"), ("approved", "succeeded")]),
               "approval.pending.v2 결과 목록(거절 1·실패 1·성공 1)", f"{len(rows)}건")
        fields = (root / "model.log").read_text().split()
        tally = {name: fields.count("scenario=" + name) for name in (
            "pay_execute", "pay_fill", "pay_wait", "pay_resume", "pay_resumed", "pay_wait_denied", "pay_wait_failed",
            "pay_wait_closed", "pay_delegate", "pay_delegated", "pay_head_report")}
        report(tally["pay_resume"] == 1 and tally["pay_resumed"] == 1,
               "직원 대기 결과 ok:true 1회(재개 각본 1회)", f"재개 {tally['pay_resume']}회")
        report(tally["pay_wait_denied"] == 1 and tally["pay_wait_failed"] == 1 and tally["pay_wait_closed"] == 1,
               "직원 대기 결과 ok:false 3회(거절·실패·fill 대기 종료)",
               f"거절 {tally['pay_wait_denied']}·실패 {tally['pay_wait_failed']}·종료 {tally['pay_wait_closed']}")
        if delegated_path:
            report(tally["pay_delegate"] == 1 and tally["pay_delegated"] == 1, "헤드 hejo_head connect 위임 1회")
        for line in (root / "model.log").read_text().splitlines():
            if " pay_delegate_result " in line:
                info("헤드 도구 결과 " + line.split(" pay_delegate_result ", 1)[1])
        info("모델 각본 횟수 " + " ".join(f"{k}={v}" for k, v in tally.items()))
        stats = fixture.stats()
        info(f"가상 제공자 제출 {stats['submissions']}건·확정 {stats['confirmations']}건·재전송 {stats['replays']}건"
             f"·조회 {stats['lookups']}건·거부 {stats['rejected']}건")
    except Stop:
        pass
    except SystemExit:
        # Ego 설정 실행 헬퍼의 고정 문구 중단(경로·값은 출력하지 않는다)
        report(False, "Ego 설정 실행 중단")
    finally:
        if diag_path is not None and gateway is not None:
            read_diag(diag_path, gateway.pid)
        if FAILED and (root / "model.log").exists():
            # 진단: 결제 각본 요청의 도구 목록 크기와 두 도구 포함 여부 조합별 횟수만 쓴다.
            lines = [line.split(" ", 2)[-1] for line in (root / "model.log").read_text().splitlines()
                     if " pay_tools " in line]
            info("진단 결제 각본 도구 목록 " + " / ".join(f"{k} ×{lines.count(k)}" for k in sorted(set(lines))))
            for line in (root / "model.log").read_text().splitlines():
                if " pay_delegate_result " in line:
                    info("진단 위임 결과 " + line.split(" pay_delegate_result ", 1)[1])
            words = (root / "model.log").read_text().split()
            names = sorted({w[9:] for w in words if w.startswith("scenario=pay")})
            info("진단 각본 " + " ".join(f"{n}={words.count('scenario=' + n)}" for n in names))
        if watch is not None:
            watch.stop.set()
            watch.join(5)
            report(not watch.failed and watch.seen > 0 and not watch.external,
                   "외부 호출 0건(게이트웨이·Ego 앱 프로세스의 루프백 밖 연결, lsof 2초 간격)",
                   f"관측 {watch.seen}·외부 {len(watch.external)}")
        stopped = stop_group(gateway)
        if setup is not None and space is not None and app is not None and app.poll() is None:
            ego.finish_space(setup, space)
        if fixture is not None:
            fixture.close()
        app_stopped = ego.stop_app(app)
        report(stopped and app_stopped and (fixture is None or fixture.proc.poll() is not None),
               "정리: 자식 Hermes 웹앱·Ego Lite·가상 제공자 종료")


if __name__ == "__main__":
    try:
        src, binary = Path(sys.argv[1]).resolve(), Path(sys.argv[2])
        port, password_file, node = int(sys.argv[3]), Path(sys.argv[4]), sys.argv[5]
        mode = sys.argv[6] if len(sys.argv) == 7 else None
        if len(sys.argv) not in (6, 7) or mode not in (None, "--head-diag", "--head-fix") or not os.access(node, os.X_OK):
            raise Stop("인수")
        run(src, binary.parent.resolve() / binary.name, port, password_file, node, mode)
    except Exception as exc:
        # 외부 예외에는 요청·응답·주소가 포함될 수 있다. 실패 위치만 보고한다.
        import traceback

        lines = [f"{Path(f.filename).stem}:{f.lineno}" for f in traceback.extract_tb(exc.__traceback__)
                 if Path(f.filename).name in ("compat_vault_payment.py", "run_isolated.py", "check_compat.py")]
        report(False, f"Vault payment {type(exc).__name__} 검사 위치 " + "/".join(lines))
    print("SUMMARY " + ("PASS" if not FAILED else f"FAIL {len(FAILED)}"), flush=True)
    sys.exit(1 if FAILED else 0)
