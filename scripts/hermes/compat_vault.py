"""check-compat.sh의 임시 복제본 전용. 공개 Gateway로만 선택 Vault 표면을 검증한다."""
from __future__ import annotations

import base64
import json
import os
import re
import secrets
import socket
import subprocess
import sys
import tempfile
import time
from contextlib import ExitStack, closing, contextmanager
from itertools import count
from pathlib import Path

from check_compat import DECIDED, _resolve, login, validate


METHODS = ("vault.add", "vault.list", "vault.update", "vault.remove", "vault.sources",
           "vault.source.set", "vault.unlock", "vault.lock")
MANAGERS = {"onepassword": "op", "bitwarden": "bw"}
ORIGIN = "https://example.com"


def require(ok, stage):
    if not ok:
        raise ValueError(stage)


def candidates(doc, ledger):
    methods = {m["name"]: m for key in ("methods", "x-canonical-methods") for m in doc.get(key, [])}
    rows = ledger["handlers"] if isinstance(ledger, dict) else ledger
    decisions = {r["handler"]: r["decision"] for r in rows if r["kind"] == "rpc"}
    return {name: methods[name] for name in METHODS
            if name in methods and decisions.get(name) in (*DECIDED, "undecided")}


def secret_markers(canary):
    value = canary.encode()
    return (value, base64.b64encode(value), value.hex().encode())


def checked_rpc(ws, doc, specs, canary):
    ids = count(1)
    markers = secret_markers(canary)

    def call(method, params=None, *, expected_error=None):
        params = params or {}
        spec = specs[method]
        require(not validate(params, spec["params"][0]["schema"], doc), "요청 명세")
        rid = next(ids)
        ws.send(json.dumps(dict(jsonrpc="2.0", method=method, params=params, id=rid)))
        end = time.monotonic() + 45
        while True:
            raw = ws.recv(timeout=end - time.monotonic())
            encoded = raw.encode() if isinstance(raw, str) else raw
            require(not any(marker in encoded for marker in markers), "응답 비밀")
            frame = json.loads(raw)
            if "id" in frame:
                break
        require("method" not in frame and frame["id"] == rid, "응답 대응")
        if expected_error is not None:
            code = frame.get("error", {}).get("code")
            if method == "vault.list" and type(code) is int and code != expected_error:
                print(f"Vault 목록 오류 코드 {code}", flush=True)
            require(type(code) is int and code == expected_error and "result" not in frame, "거절")
            return
        require("error" not in frame, method)
        result = frame["result"]
        require(not validate(result, spec["result"]["schema"], doc), "응답 명세")
        return result

    return call


def probe_local(a, b, canary, *, revisions=False):
    for kind, fields in (
        ("login", dict(identifier_type="email", identifier="user@example.com", password=canary)),
        ("payment", dict(card_number="0000000000000000", exp_month="01", exp_year="2099", cvc="000")),
        ("address", dict(address_line1="sample", city="sample", postal_code="00000", country="KR")),
    ):
        ids = [call("vault.add", dict(kind=kind, label=label, origin=ORIGIN, secret=fields))["id"]
               for call, label in ((a, "first"), (b, "second"))]
        require(all(ids) and ids[0] != ids[1], "독립 ID")
        for own, other, call in ((ids[0], ids[1], a), (ids[1], ids[0], b)):
            call("vault.update", dict(id=other, label="cross"), expected_error=5095)
            require(call("vault.remove", dict(id=other)) == {"removed": False}, "교차 삭제")
            if kind == "login":
                call("vault.update", dict(id=own, secret={"password": ""}), expected_error=5095)
            edit = dict(id=own, label="edited")
            if revisions:
                draft, = call("vault.list")["items"]
                require(draft["id"] == own and type(draft["revision"]) is int, "수정 전 버전")
                edit["expected_revision"] = draft["revision"]
            require(call("vault.update", edit) == {"id": own}, "부분 수정")
            rows = call("vault.list")["items"]
            require(len(rows) == 1 and rows[0]["id"] == own and rows[0]["kind"] == kind
                    and rows[0]["label"] == "edited" and rows[0]["backend"] == "local", "프로필별 목록")
            if revisions:
                require(type(rows[0]["revision"]) is int and rows[0]["revision"] > draft["revision"], "버전 증가")
                call("vault.update", dict(edit, label="stale"), expected_error=5195)
                require(call("vault.list")["items"] == rows, "충돌 후 기존 항목 보존")
        for call, own in zip((a, b), ids):
            require(call("vault.remove", dict(id=own)) == {"removed": True}, "삭제")
            require(call("vault.list")["items"] == [], "삭제 확인")


def source(call, name):
    rows = call("vault.sources")["sources"]
    require(sorted(r["name"] for r in rows) == sorted(["local", *MANAGERS]), "출처 구성")
    return next(row for row in rows if row["name"] == name)


def probe_manager_lock(a, b, name, canary):
    for own, other in ((a, b), (b, a)):
        for enabled in (False, True):
            change = dict(name=name, enabled=enabled)
            require(own("vault.source.set", change) == change, "설정 응답")
            row = source(own, name)
            require(row["installed"] and row["enabled"] is enabled and not row["unlocked"], "설정 적용")
            require(source(other, name)["enabled"], "교차 설정")
        own("vault.unlock", dict(name=name, password=canary + "-wrong"), expected_error=5095)
        require(not source(own, name)["unlocked"] and not own("vault.list")["items"], "해제 실패")
        require(own("vault.unlock", dict(name=name, password=canary)) == dict(name=name, unlocked=True), "해제")
        require(source(own, name)["unlocked"] and not source(other, name)["unlocked"], "교차 해제")
        rows = own("vault.list")["items"]
        require(len(rows) == 1 and rows[0]["backend"] == name and rows[0]["origin"] == ORIGIN
                and rows[0]["id"] == MANAGERS[name] + ":shared", "관리자 목록")
        require(not other("vault.list")["items"], "교차 조회")
        peer, = MANAGERS.keys() - {name}
        require(own("vault.unlock", dict(name=peer, password=canary)) == dict(name=peer, unlocked=True),
                "두 관리자 동시 해제")
        both = own("vault.list")["items"]
        require(len(both) == 2 and {(r["backend"], r["id"]) for r in both} ==
                {(k, v + ":shared") for k, v in MANAGERS.items()}, "관리자별 항목 구분")

        def check_isolation(stage):
            require(source(own, name)["unlocked"] is True and source(own, peer)["unlocked"] is False
                    and own("vault.list")["items"] == rows, stage)

        require(own("vault.lock", dict(name=peer)) == {"locked": True}, "다른 관리자 잠금")
        check_isolation("잠금 격리")
        own("vault.unlock", dict(name=peer, password=canary + "-wrong"), expected_error=5095)
        check_isolation("해제 실패 격리")
        require(own("vault.lock", dict(name=name)) == {"locked": True}, "잠금")
        require(not source(own, name)["unlocked"] and not own("vault.list")["items"], "재잠금")


def probe_installation(profiles, calls, canary):
    installed = set()
    for manager in MANAGERS:
        for profile in profiles:
            install_managers(profile, canary, managers=(manager,))
            installed.add((profile, manager))
            for home, call in zip(profiles, calls):
                for name in MANAGERS:
                    row = source(call, name)
                    require(row["installed"] is ((home, name) in installed)
                            and row["unlocked"] is False, "설치 격리")


def probe_manager_fault(profiles, calls, name, canary):
    # 한 직원이 같은 관리자를 쓰는 동안 다른 직원의 인증과 실행 실패를 각각 주입한다.
    params = dict(name=name, password=canary)
    for index, home in enumerate(profiles):
        own, other = calls[index], calls[1 - index]
        require(other("vault.unlock", params) == dict(name=name, unlocked=True), "다른 직원 해제")
        before = source(other, name)
        rows = other("vault.list")["items"]
        require(before["unlocked"] and len(rows) == 1 and rows[0]["backend"] == name, "다른 직원 초기 상태")

        def check_other(stage):
            require(source(other, name) == before and other("vault.list")["items"] == rows, stage)

        fault = home / (MANAGERS[name] + ".fault")
        for outage in (False, True):
            if outage:
                fault.touch(exist_ok=False)
            try:
                own("vault.unlock", params if outage else dict(params, password=canary + "-wrong"),
                    expected_error=5095)
                if outage:
                    require(fault.read_text() == "failed", "CLI 장애 주입")
            finally:
                if outage:
                    fault.unlink()
            state = source(own, name)
            require(state["installed"] and state["enabled"] and not state["unlocked"]
                    and own("vault.list")["items"] == [], "실패 후 잠금 유지")
            check_other("직원 간 장애 격리" if outage else "직원 간 인증 격리")
        require(own("vault.unlock", params) == dict(name=name, unlocked=True)
                and source(own, name)["unlocked"], "장애 후 해제")
        recovered = own("vault.list")["items"]
        require(len(recovered) == 1 and recovered[0]["backend"] == name
                and recovered[0]["label"] != rows[0]["label"], "직원별 목록 구분")
        require(own("vault.lock", dict(name=name)) == {"locked": True}
                and not source(own, name)["unlocked"] and not own("vault.list")["items"], "직원 재잠금")
        check_other("직원 간 재잠금 격리")
        require(other("vault.lock", dict(name=name)) == {"locked": True}
                and not source(other, name)["unlocked"], "다른 직원 재잠금")


def probe_list_fault(home, call, canary):
    for name in MANAGERS:
        require(call("vault.unlock", dict(name=name, password=canary)) == dict(name=name, unlocked=True),
                "목록 확인 전 해제")
    baseline = call("vault.list")["items"]
    require(len(baseline) == 2 and {row["backend"] for row in baseline} == set(MANAGERS), "전체 목록")
    for binary in MANAGERS.values():
        marker = home / (binary + ".list-fault")
        marker.touch(exist_ok=False)
        try:
            require(call("vault.list", expected_error=5095) is None, "목록 오류 중 결과 반환")
            require(marker.read_text() == "x", "목록 장애 호출 횟수")
        finally:
            marker.unlink()
        recovered = call("vault.list")["items"]
        require(len(recovered) == 2 and all(row in recovered for row in baseline), "재조회 항목 보존")
    for name in MANAGERS:
        require(call("vault.lock", dict(name=name)) == {"locked": True}, "목록 확인 후 잠금")


# 두 대역은 같은 항목 ID를 돌려준다. 대역 파일에는 가상 비밀번호의 해시만 쓴다.
FAKE = """
import hashlib, json, os, sys
from pathlib import Path
binary = Path(sys.argv[0])
op = sys.argv[0].endswith("/op")
session = hashlib.sha256(str(binary).encode()).hexdigest()
if sys.argv[1] == ("signin" if op else "unlock"):
    fault = binary.with_suffix(".fault")
    if fault.exists():
        fault.write_text("failed")
        sys.exit(70)
    password = sys.stdin.readline().strip() if op else os.getenv("HERMES_BW_MASTER", "")
    if hashlib.sha256(password.encode()).hexdigest() != DIGEST:
        sys.exit(1)
    print(session)
elif sys.argv[1:3] == (["item", "list"] if op else ["list", "items"]):
    if os.getenv("OP_SESSION" if op else "BW_SESSION") != session:
        sys.exit(1)
    fault = binary.with_suffix(".list-fault")
    if fault.exists():
        with fault.open("a") as attempts:
            attempts.write("x")
        sys.exit(70)
    origin = "https://example.com"
    label = "sample-" + binary.parent.name
    data = dict(title=label, urls=[dict(href=origin)]) if op else dict(
        name=label, type=1, login=dict(uris=[dict(uri=origin)]))
    print(json.dumps([dict(id="shared", **data)]))
else:
    sys.exit(2)
"""


def install_managers(profile, canary, *, managers=MANAGERS):
    import hashlib

    digest = hashlib.sha256(canary.encode()).hexdigest()
    for manager in managers:
        path = profile / MANAGERS[manager]
        with path.open("x") as f:
            f.write(f"#!{sys.executable} -I\nDIGEST = {digest!r}\n" + FAKE)
        path.chmod(0o700)


def sandbox(root):
    # 자식 프로세스에도 실행 허용 목록을 강제한다. 사용자 자료, 키체인, 앱 실행 서비스는 차단한다.
    # 소스 설치본의 공개 버전 조회가 임시 복제본 태그를 읽을 수 있어야 한다.
    executables = [root / "hermes/.hermes/bin/hermes", Path(sys.executable).resolve(),
                   Path("/Library/Developer/CommandLineTools/usr/bin/git"),
                   Path(sys.base_prefix).resolve() / "Resources/Python.app/Contents/MacOS/Python"]
    executables.extend(root / "probe/.hermes/profiles" / profile / command
                       for profile in ("alpha", "beta") for command in MANAGERS.values())
    literals = " ".join(f'(literal "{path}")' for path in executables)
    policy = f"""
    (version 1)
    (allow default)
    (deny file-read* file-write* (subpath "/Users") (subpath "/Volumes")
          (subpath "/Library/Keychains") (subpath "/Applications"))
    (deny mach-lookup (global-name-regex #"^com.apple.(securityd|secd|lsd|LaunchServices)"))
    (deny network-outbound)
    (allow network-outbound (remote ip "localhost:*") (remote unix-socket (subpath "{root}")))
    (deny process-exec)
    (allow process-exec {literals} (literal "/bin/sh") (literal "/bin/bash") (literal "/bin/zsh"))
    """
    return ["/usr/bin/sandbox-exec", "-p", policy]


@contextmanager
def gateway(profile, binary, root, canary, *, browser_stub=None):
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        port = sock.getsockname()[1]
    require(port != 9119, "포트")
    addr = f"127.0.0.1:{port}"
    env = dict(os.environ, HOME=str(profile.parent), HERMES_HOME=str(profile),
               PATH="/Library/Developer/CommandLineTools/usr/bin:/usr/bin:/bin",
               HERMES_RUNTIME_DIR=str(root / "h/.hermes/tools"),
               HERMES_GATEWAY_LOCK_DIR=str(profile / "locks"), PYTHON_KEYRING_BACKEND="keyring.backends.fail.Keyring")
    if browser_stub:
        env["BROWSER_CDP_URL"] = browser_stub
    (profile / "locks").mkdir()
    command = sandbox(root) + [str(binary), "gateway"]
    with tempfile.TemporaryFile(dir=root) as startup, subprocess.Popen(
            command + ["run", "--listen", addr], cwd=profile, env=env,
            stdout=startup, stderr=startup) as proc:
        try:
            deadline = time.monotonic() + 180
            while proc.poll() is None and time.monotonic() < deadline:
                try:
                    with socket.create_connection(("127.0.0.1", port), timeout=1):
                        break
                except OSError:
                    time.sleep(0.25)
            else:
                print("FAIL Vault gateway", proc.poll())
                raise ValueError("기동")
            yield command, env, addr
        finally:
            proc.terminate()
            try:
                proc.wait(timeout=10)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait()
            startup.seek(0)
            output = startup.read()
            require(not any(marker in output for marker in secret_markers(canary)), "프로세스 출력")


@contextmanager
def connection(profile, command, env, addr):
    from websockets.sync.client import connect

    deadline = time.monotonic() + 120
    while True:
        attach = subprocess.run(command + ["attach", "--json"], cwd=profile,
                                env=dict(env, HERMES_HOME=str(profile)),
                                capture_output=True, timeout=30)
        if not attach.returncode or time.monotonic() >= deadline:
            break
        if not attach.stdout or json.loads(attach.stdout.splitlines()[-1]).get("state") != "starting":
            break
        time.sleep(0.5)
    if attach.returncode:
        tags = ("inaccessible", "not_running", "missing", "invalid", "starting", "permission", "Permission",
                "Operation not permitted", "incompatible", "profile_mismatch", "parked", "not_found",
                "control", "socket", "multiplex", "busy", "unavailable", "environment", "install", "Traceback")
        print("FAIL Vault attach", attach.returncode, *(t for t in tags if t.encode() in attach.stdout + attach.stderr))
        raise ValueError("연결 실패")
    data = json.loads(attach.stdout.splitlines()[-1])
    require(data["url"] == f"ws://{addr}/api/ws" and data["protocols"][0] == "hermes-gateway-v1", "주소")
    require(data["endpoint"]["profile_id"] == str(profile), "프로필")
    with connect(data["url"], subprotocols=data["protocols"], open_timeout=20) as ws:
        require(ws.subprotocol == "hermes-gateway-v1"
                and json.loads(ws.recv(timeout=20))["params"]["type"] == "gateway.ready", "연결")
        yield ws


def probe_plugin(addr, canary, *, revisions):
    """임시 웹앱의 비밀번호 로그인과 실제 HEJO 경계도 같이 검사한다."""
    import http.client

    cookie = login("http://" + addr, "hejo", os.environ["HERMES_DASHBOARD_BASIC_AUTH_PASSWORD"])
    require(bool(cookie), "로그인")

    def post(profile, action, params, ticket=None, expected=200):
        body = dict(profile=profile, action=action, params=params)
        if ticket:
            body["ticket"] = ticket
        with closing(http.client.HTTPConnection(addr, timeout=60)) as client:
            client.request("POST", "/api/plugins/hejo_app/vault", json.dumps(body).encode(), {
                "Cookie": cookie, "Content-Type": "application/json", "X-Hejo-Vault": "1"})
            response = client.getresponse()
            raw = response.read()
            require(not any(marker in raw for marker in secret_markers(canary)), "HTTP 비밀")
            if response.status != expected:
                stage = "version" if "버전".encode() in raw else "request"
                print("FAIL Vault HTTP", stage, action, response.status)
                raise ValueError("HTTP")
            require(response.getheader("Cache-Control") == "no-store", "캐시")
            return json.loads(raw)

    def execute(profile, action, expected=200, **params):
        ticket = post(profile, "prepare", {"action": action})["ticket"]
        result = post(profile, action, params, ticket, expected)
        post(profile, action, params, ticket, 400)
        return result

    require(post("alpha", "approval.pending", {"device": "a" * 64}) == {"registered": False, "items": []},
            "미등록 기기 차단")
    saved = execute("alpha", "add", kind="login", label="sample", origin=ORIGIN,
                    secret=dict(identifier_type="email", identifier="user@example.com", password=canary))
    require(execute("beta", "list")["items"] == [], "다른 직원")
    rows = execute("alpha", "list")["items"]
    require(len(rows) == 1 and rows[0]["id"] == saved["id"] and "identifier" not in rows[0], "표시 정보")
    if revisions:
        edit = dict(id=saved["id"], expected_revision=rows[0]["revision"])
        execute("alpha", "update", label="first", **edit)
        conflict = execute("alpha", "update", expected=409, label="second", **edit)
        require(conflict["error"]["code"] == "vault_revision_conflict", "충돌 응답")
        require(execute("alpha", "list")["items"][0]["label"] == "first", "충돌 후 보존")
        print("PASS Vault 실제 플러그인 수정 충돌 409·기존 값 유지", flush=True)
    require(execute("alpha", "remove", id=saved["id"])["removed"], "삭제")
    print("PASS Vault 실제 플러그인 로그인·일회 티켓·직원 격리·삭제", flush=True)


def run(src, binary, *, rpc_only=False):
    import yaml

    root = src.parent
    require(root.parent == Path("/tmp").resolve() and re.fullmatch(r"hcc\.[a-zA-Z0-9]{6}", root.name)
            and src.name == "hermes" and binary == src / ".hermes/bin/hermes"
            and Path(os.environ["HERMES_HOME"]).resolve() == root / "h/.hermes"
            and Path(sys.prefix).resolve() == root / "venv", "임시 복제본")
    doc = json.loads((src / "apps/shared/src/gateway-contract.openrpc.json").read_text())
    ledger = json.loads((src / "tests/hermes_cli/serve_handler_ledger.json").read_text())
    specs = candidates(doc, ledger)
    require(len(specs) == len(METHODS), "후보 누락")
    update = _resolve(specs["vault.update"]["params"][0]["schema"], doc)
    revisions = "expected_revision" in update["properties"]
    print("PASS Vault OpenRPC 및 장부 선택 후보 8개", flush=True)
    config = yaml.safe_load((root / "h/.hermes/config.yaml").read_text())
    config["plugins"]["enabled"] = [] if rpc_only else ["hejo_app"]
    config["browser"] = {"use_real_profile": False}
    canary = secrets.token_hex(24)
    profiles = root / "probe/.hermes/profiles"
    profiles.mkdir(parents=True)
    profiles.parent.chmod(0o700)
    import shutil
    if not rpc_only:
        config["toolsets"] = ["hejo_vault_request", "browser"]
        shutil.copytree(root / "h/.hermes/plugins/hejo_app", profiles.parent / "plugins/hejo_app")
    # 공개 런처가 프로필 루트에서 찾는 이 시험의 설치 기록만 연결한다.
    (profiles.parent / "installs").symlink_to(root / "h/.hermes/installs", target_is_directory=True)
    config["gateway"] = {"multiplex_profiles": True}
    config["vault"] = {"key_storage": "file", **{name: {"enabled": False} for name in MANAGERS}}
    (profiles.parent / "config.yaml").write_text(yaml.safe_dump(config))
    calls = []
    sockets = {}
    for name in ("alpha", "beta"):
        home = profiles / name
        home.mkdir(mode=0o700)
        if not rpc_only:
            shutil.copytree(root / "h/.hermes/plugins/hejo_app", home / "plugins/hejo_app")
        config["vault"] = {"key_storage": "file", **{
            manager: {"binary_path": str(home / command)} for manager, command in MANAGERS.items()}}
        (home / "config.yaml").write_text(yaml.safe_dump(config))
    if not rpc_only:
        from compat_vault_route import install_observer
        install_observer(profiles)
        from compat_vault_guard import install_guard, probe_guard
        install_guard(profiles)
    with ExitStack() as stack:
        browser_stub = None
        if not rpc_only:
            # 브라우저 도구 중 목록만 호출한다. 수신하지 않는 임시 포트를 점유한다.
            stub = stack.enter_context(socket.socket())
            stub.bind(("127.0.0.1", 0))
            port = stub.getsockname()[1]
            require(port != 9119, "브라우저 대역 포트")
            browser_stub = f"ws://127.0.0.1:{port}"
        server = stack.enter_context(gateway(profiles.parent, binary, root, canary, browser_stub=browser_stub))
        for name in ("alpha", "beta"):
            home = profiles / name
            ws = stack.enter_context(connection(home, *server))
            sockets[name] = ws
            call = checked_rpc(ws, doc, specs, canary)
            for manager in MANAGERS:
                require(not source(call, manager)["installed"], "미설치")
            calls.append(call)
        print("PASS Vault 두 프로필 연결 및 관리자 미설치", flush=True)
        probe_local(*calls, canary, revisions=revisions)
        if revisions:
            print("PASS Vault expected_revision 수정·5195 충돌 거절·기존 항목 보존", flush=True)
        homes = [profiles / name for name in sockets]
        for home in homes:
            require((home / "vault/vault.key").is_file() and not (home / "vault/vault.keyref").exists(), "키")
        print("PASS Vault 로그인·결제·주소 변경 및 프로필 격리", flush=True)
        probe_installation(homes, calls, canary)
        print("PASS Vault 대역 직원별·관리자별 설치 격리", flush=True)
        for manager in MANAGERS:
            probe_manager_lock(*calls, manager, canary)
            print(f"PASS Vault {manager} 대역 설정·해제·재잠금 및 다른 관리자 잠금·해제 실패 격리", flush=True)
            probe_manager_fault(homes, calls, manager, canary)
            print(f"PASS Vault {manager} 대역 인증 실패와 실행 장애(모두 5095)·직원별 세션 격리", flush=True)
        for home, call in zip(homes, calls):
            probe_list_fault(home, call, canary)
        print("PASS Vault 두 직원의 관리자별 목록 장애 5095·실패 CLI 재시도 없음·재조회 항목 보존", flush=True)
        if not rpc_only:
            probe_guard(lambda name: connection(profiles / name, *server), profiles, doc, specs, canary)
            probe_plugin(server[2], canary, revisions=revisions)
            def fresh(name):
                return stack.enter_context(connection(profiles / name, *server))

            from compat_vault_route import probe_route
            require(probe_route(sockets, canary, profiles, fresh=fresh), "직원 금고 요청과 대기")
            from compat_vault_unlock import probe_unlock
            probe_unlock(sockets, dict(zip(sockets, calls)), canary, profiles, fresh=fresh)
            from compat_vault_scope import probe_scope
            probe_scope(lambda name: connection(profiles / name, *server), doc, specs, canary)
    markers = secret_markers(canary)
    for path in profiles.parent.rglob("*"):
        if path.is_file() and not path.is_symlink():
            contents = path.read_bytes()
            require(not any(marker in contents for marker in markers), "파일 비밀")
    print("PASS Vault 가상 비밀 응답·프로필 파일 검사")


if __name__ == "__main__":
    try:
        binary = Path(sys.argv[2])
        require(sys.argv[3:] in ([], ["--rpc-only"]), "인수")
        run(Path(sys.argv[1]).resolve(), binary.parent.resolve() / binary.name, rpc_only=bool(sys.argv[3:]))
    except Exception as exc:
        # 외부 예외에는 요청·응답·주소가 포함될 수 있다. 실패 위치만 보고한다.
        import traceback

        files = {Path(__file__), Path(__file__).with_name("compat_vault_guard.py"),
                 Path(__file__).with_name("compat_vault_route.py"),
                 Path(__file__).with_name("compat_vault_unlock.py"), Path(__file__).with_name("compat_vault_scope.py")}
        lines = [f"{Path(f.filename).stem}:{f.lineno}" for f in traceback.extract_tb(exc.__traceback__)
                 if Path(f.filename) in files]
        reason = next((kind.__name__ for kind in (ImportError, FileNotFoundError, PermissionError,
                      subprocess.CalledProcessError, subprocess.TimeoutExpired, TimeoutError, ValueError,
                      KeyError, TypeError, OSError) if isinstance(exc, kind)), "기타")
        print(f"FAIL Vault {reason} 검사 위치 " + "/".join(lines))
        sys.exit(1)
