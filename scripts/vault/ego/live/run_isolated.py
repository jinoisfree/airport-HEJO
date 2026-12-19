"""설치본 Ego Lite 격리 실행 드라이버(증거 3). run-isolated.sh가 부르고, check-compat의 결제 종단 시험이 헬퍼를 재사용한다.

표준 입력 첫 줄의 JSON으로 임시 폴더·전용 서비스 이름·CLI 경로를 받는다. 브라우저 연결은 항상
그 전용 서비스 이름으로만 하고, 기본 서비스 탐색은 하지 않는다. 출력에는 경로·키 같은 값을 쓰지 않고
일치 여부와 결과 단어만 쓴다.

재사용 헬퍼(운영 Ego 서비스·운영 프로필·다른 프로세스는 조회하지 않는다. 자신이 띄운 자식만 다룬다):
- launch_app(temp): 설치본 앱을 임시 사용자 데이터 폴더·임시 HOME·고유 서비스 이름으로 새 프로세스 그룹에 띄운다.
- child_has_profile(proc, profile): (a) 자식 자신의 명령줄에 임시 폴더가 있는지.
- wait_ready / make_setup: 전용 서비스 이름으로만 연결하는 실행기.
- prove_isolation(setup, profile, fixture): (b) 브라우저 보고 프로필 경로, (c) 저장소 표식.
- open_checkout(setup, space, url): 직원 작업 공간 탭에 가상 결제 페이지를 연다.
- stop_app(proc): 자식 프로세스 그룹 종료.
"""

import hashlib
import json
import os
import re
import secrets
import shutil
import signal
import subprocess
import sys
import time
import uuid
from pathlib import Path

ROOT = Path(__file__).resolve().parents[4]
sys.path.insert(0, str(ROOT / "plugin"))

from hejo_app.head.vault_ego import EgoInstance, EgoOrderProvider  # noqa: E402

ALIAS = "https://example.com"  # 루프백 가상 페이지의 서명용 별칭(시험 구성)
APP_DIR = Path("/Applications/ego lite.app")


def say(text):
    print(text, flush=True)


class Blocked(RuntimeError):
    """설치본 실행 차단. 메시지는 고정 문구만 쓴다."""


def fail(text):
    say("중단: " + text)
    raise SystemExit(1)


def installed_app():
    """(앱 실행 파일, 같은 판의 CLI, 판). 없으면 Blocked."""
    app = APP_DIR / "Contents/MacOS/ego lite"
    try:
        out = subprocess.run(["/usr/libexec/PlistBuddy", "-c", "Print :KSVersion", str(APP_DIR / "Contents/Info.plist")],
                             capture_output=True, text=True, timeout=10, check=False).stdout.strip()
    except (OSError, subprocess.TimeoutExpired):
        out = ""
    if not re.fullmatch(r"[0-9][0-9.]{0,31}", out):
        raise Blocked("설치본 없음")
    # 앱과 같은 판의 CLI를 쓴다(PATH의 ego-browser는 다른 판을 가리킬 수 있다).
    cli = APP_DIR / f"Contents/Frameworks/ego Framework.framework/Versions/{out}/Helpers/ego-browser"
    if not (os.access(app, os.X_OK) and os.access(cli, os.X_OK)):
        raise Blocked("설치본 없음")
    return app, cli, out


def launch_app(temp):
    """temp 아래 home·profile·tmp를 만들고 앱을 새 프로세스 그룹의 자식으로 띄운다. (proc, server, cli, 판)."""
    app, cli, version = installed_app()
    temp = Path(temp)
    for name in ("home", "profile", "tmp"):
        (temp / name).mkdir(mode=0o700, parents=True, exist_ok=True)
    server = "hejo-iso-" + uuid.uuid4().hex[:12]
    home = str(temp / "home")
    proc = subprocess.Popen(
        [str(app), "--user-data-dir=" + str(temp / "profile"), "--ego-server-name=" + server,
         "--no-first-run", "--skip-onboarding", "--no-default-browser-check", "--use-mock-keychain",
         "--disable-sync", "--disable-background-networking", "--disable-component-update",
         "--proxy-server=http://127.0.0.1:9", "--host-resolver-rules=MAP * ~NOTFOUND, EXCLUDE 127.0.0.1"],
        env={"PATH": "/usr/bin:/bin", "HOME": home, "CFFIXED_USER_HOME": home, "TMPDIR": str(temp / "tmp") + "/"},
        stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
    return proc, server, str(cli), version


def child_has_profile(proc, profile):
    """(a) 자신이 띄운 자식 PID 하나의 명령줄만 읽는다."""
    try:
        out = subprocess.run(["/bin/ps", "-o", "command=", "-p", str(proc.pid)], capture_output=True, text=True,
                             timeout=10, check=False).stdout
    except (OSError, subprocess.TimeoutExpired):
        return False
    return ("--user-data-dir=" + str(profile)) in out


def stop_app(proc):
    """자식 프로세스 그룹을 끝낸다. 남았으면 False."""
    if proc is None:
        return True
    for sig, wait in ((signal.SIGTERM, 5), (signal.SIGKILL, 5)):
        try:
            os.killpg(proc.pid, sig)
        except (ProcessLookupError, PermissionError):
            pass
        try:
            proc.wait(timeout=wait)
            break
        except subprocess.TimeoutExpired:
            continue
    try:
        os.killpg(proc.pid, signal.SIGKILL)
    except (ProcessLookupError, PermissionError):
        pass
    return proc.poll() is not None


def make_runner(cli, server, home):
    argv_head = [cli, "--ego-server-name=" + server, "nodejs"]

    def runner(argv, script, timeout):
        # 제품 제공자와 설정 실행 모두 이 전용 서비스 이름으로만 연결한다.
        if argv != argv_head:
            fail("예상하지 않은 실행 인자")
        try:
            # CLI는 파이프에서 스크립트 출력을 표준 오류로 보낸다. 둘을 합쳐 읽는다.
            done = subprocess.run(argv, input=script, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                  timeout=timeout, check=False,
                                  env={"PATH": "/usr/bin:/bin", "HOME": home, "CFFIXED_USER_HOME": home})
        except subprocess.TimeoutExpired as exc:
            raise TimeoutError from exc
        return done.returncode, done.stdout.decode("utf-8", "replace")

    return argv_head, runner


def wait_ready(cli, server, home, proc, attempts=60):
    """전용 서비스 연결 확인. 실패하면 Blocked(고정 문구)."""
    argv_head, runner = make_runner(cli, server, home)
    out = ""
    for _ in range(attempts):
        try:
            _, out = runner(argv_head, b'console.log("HEJO-READY " + typeof createTaskSpace)', 30)
        except TimeoutError:
            out = ""
        if "HEJO-READY function" in out:
            return
        if proc.poll() is not None:
            break
        time.sleep(1)
    if "onboarding" in out:
        raise Blocked("전용 서비스가 첫 실행 안내를 요구함")
    if "bootstrap" in out:
        raise Blocked("전용 서비스를 찾지 못함")
    raise Blocked("전용 서비스 연결 실패")


def make_setup(cli, server, home):
    argv_head, runner = make_runner(cli, server, home)

    def setup(body, data):
        script = ("const D = " + json.dumps(data) + ";\n" + body).encode()
        _, out = runner(argv_head, script, 90)
        lines = [line[6:] for line in out.splitlines() if line.startswith("SETUP ")]
        if len(lines) != 1:
            errors = [line for line in out.splitlines() if "Error" in line or "EGO_" in line]
            # 오류 줄의 종류만 남긴다. 경로·URL 같은 값은 출력하지 않는다.
            kind = (re.sub(r"(https?|file|chrome)://\S+|/\S+", "<값>", errors[0])[:160]
                    if errors else "출력 없음")
            fail("설정 실행 실패(" + kind + ")")
        return json.loads(lines[0])

    return runner, setup


class Fixture:
    """루프백 가상 결제 제공자(provider.mjs) 자식 프로세스."""

    def __init__(self, temp, node=None):
        node = node or shutil.which("node")
        if not node:
            fail("node 없음")
        self.proc = subprocess.Popen([node, str(Path(__file__).with_name("provider.mjs"))], stdin=subprocess.PIPE,
                                     stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True,
                                     env={"PATH": "/usr/bin:/bin", "HOME": str(temp), "TMPDIR": str(temp)})
        line = self.proc.stdout.readline().strip()
        if not line.startswith("origin http://127.0.0.1:"):
            fail("가상 제공자 시작 실패")
        self.origin = line.split(" ", 1)[1]

    def _ask(self, command, prefix):
        self.proc.stdin.write(command + "\n")
        self.proc.stdin.flush()
        line = self.proc.stdout.readline()
        if not line.startswith(prefix + " "):
            fail("가상 제공자 응답 없음")
        return json.loads(line[len(prefix) + 1:])

    def stats(self):
        return self._ask("stats", "stats")

    def order(self, **fields):
        """시험 구성: 다음 문서 요청부터 보일 새 주문 조건(버전은 제공자가 올린다)."""
        return self._ask("order " + json.dumps(fields), "order")

    def close(self):
        try:
            self.proc.stdin.close()
            self.proc.wait(timeout=5)
        except Exception:
            self.proc.kill()


def prove_isolation(setup, profile, fixture):
    """(b)·(c)를 확인하고 작업 공간 정보 {space, context, name}을 돌려준다. 실패하면 SystemExit."""
    name = "hejo-pay-" + secrets.token_hex(6)
    first = setup("""
const task = await createTaskSpace(D.name);
const page = task.page("p1");
await page.goto("chrome://version");
const path = await page.evaluate(() => document.getElementById("profile_path")?.textContent ?? "");
const {targetInfo} = await page.cdp("Target.getTargetInfo");
console.log("SETUP " + JSON.stringify({space: task.spaceId, path, context: targetInfo.browserContextId}));
""", {"name": name})
    space = first["space"]
    reported = Path(first["path"]).resolve()
    base = Path(profile).resolve()
    ok_b = reported == base / "Default" or base in reported.parents
    say("(b) 브라우저 보고 프로필 경로가 임시 폴더 안: " + ("일치" if ok_b else "불일치"))
    if not ok_b:
        fail("분리 확인 실패(b)")

    marker = secrets.token_hex(16)
    setup("""
const task = await useTaskSpace(D.space);
const page = task.page("p1");
await page.goto(D.url + "?marker=" + D.marker);
await page.waitForFunction(() => document.body && document.body.getAttribute("data-done") === "1", undefined, {timeout: 10000});
console.log("SETUP " + JSON.stringify({ok: true}));
""", {"space": space, "url": fixture.origin + "/hejo-storage-fixture", "marker": marker})
    needle = ("hejo-isolation-" + marker).encode()
    found = False
    for _ in range(90):
        for path in base.rglob("*"):
            try:
                if path.is_file() and not path.is_symlink() and path.stat().st_size < 64 << 20:
                    data = path.read_bytes()
                    if needle in data or needle.decode().encode("utf-16-le") in data:
                        found = True
                        break
            except OSError:
                continue
        if found:
            break
        time.sleep(1)
    say("(c) 저장소 표식이 임시 프로필 폴더 안에 생김: " + ("일치" if found else "불일치"))
    if not found:
        fail("분리 확인 실패(c)")
    return {"space": space, "context": first["context"], "name": name}


def open_checkout(setup, space, url):
    """직원 작업 공간의 탭 p1에 가상 결제 페이지를 연다. 활성 직원 탭이 하나인지 돌려준다."""
    ready = setup("""
const task = await useTaskSpace(D.space);
const page = task.page("p1");
await page.goto(D.url);
await page.waitForSelector("button[data-hejo-pay]");
const tabs = await task.tabs();
console.log("SETUP " + JSON.stringify({active: tabs.filter(t => t.active && t.openedBy === "agent").length}));
""", {"space": space, "url": url})
    return ready["active"] == 1


def finish_space(setup, space):
    try:
        setup("""
const task = await useTaskSpace(D.space);
await task.finish({keep: []});
console.log("SETUP " + JSON.stringify({ok: true}));
""", {"space": space})
        return True
    except (SystemExit, TimeoutError, ValueError):
        return False


def main():
    cfg = json.loads(sys.stdin.readline())
    temp, profile, home, cli, server = (cfg[k] for k in ("temp", "profile", "home", "cli", "server"))
    runner, setup = make_setup(cli, server, home)
    fixture = Fixture(temp)
    space = None
    try:
        # (b) SDK로 연결한 브라우저가 보고하는 프로필 경로, (c) 가상 페이지가 남긴 저장소 표식
        info = prove_isolation(setup, profile, fixture)
        space = info["space"]

        # 결제 직전 준비: 직원 작업 공간 탭에서 가상 결제 페이지까지 진행
        if not open_checkout(setup, space, fixture.origin + "/hejo-payment-fixture"):
            fail("활성 탭 확인 실패")

        instance = EgoInstance(server=server, context=info["context"], space=space, name=info["name"], cli=cli)
        provider = EgoOrderProvider("fixture-staff", instance, runner=runner, loopback={fixture.origin: ALIAS},
                                    timeout=60, wait=15)
        assert "exclusive_fill" not in provider.capabilities
        order = provider.snapshot()
        target = provider.target()

        # 시험용 결정 대역: 표시한 거래 필드와 대상 해시가 같을 때만 승인한다.
        approved = (order["targetDigest"] == target.digest(order["origin"]) and order["amountMinor"] == "1000"
                    and order["payee"] == "fixture merchant" and order["origin"] == ALIAS)
        say("시험용 결정 대역: " + ("승인" if approved else "거절"))
        if not approved:
            fail("결정 대역 거절")

        # 실행 직전 재조회(2.2절 3·4번에 해당하는 대조)
        if provider.snapshot() != order or provider.target() != target:
            fail("실행 직전 재조회 불일치")
        order_key = "\0".join(("HEJO-pay-order-v1", "fixture-server", "fixture-staff", order["origin"],
                               order["order_id"]))
        key = hashlib.sha256(b"HEJO-pay-attempt-v1" + hashlib.sha256(order_key.encode()).digest()).hexdigest()
        deadline = min(order["expires"], int(time.time()) + 60)
        first_result = provider.submit(key, order, deadline)
        after_first = fixture.stats()
        say(f"결속 버튼 제출 결과: {first_result} (가상 제공자 제출 {after_first['submissions']}건, "
            f"확정 {after_first['confirmations']}건)")
        again = provider.submit(key, order, deadline)
        after_again = fixture.stats()
        say(f"같은 키 재제출: {again} (추가 제출 {after_again['submissions'] - after_first['submissions']}건, "
            f"재전송 {after_again['replays']}건)")
        looked = provider.lookup(key)
        say("조회: " + looked)

        # 대상 변경 반례: 문서를 새로 고친 뒤 이전 승인 대상으로 제출하면 클릭 0
        setup("""
const task = await useTaskSpace(D.space);
const page = task.page("p1");
await page.reload();
await page.waitForSelector("button[data-hejo-pay]");
console.log("SETUP " + JSON.stringify({ok: true}));
""", {"space": space})
        other = hashlib.sha256(key.encode()).hexdigest()
        changed = provider.submit(other, order, deadline)
        after_change = fixture.stats()
        say(f"문서 교체 뒤 이전 대상 제출: {changed} (추가 제출 "
            f"{after_change['submissions'] - after_again['submissions']}건)")

        ok = (first_result == "confirmed" and after_first["submissions"] == 1 and after_first["confirmations"] == 1
              and again == "confirmed" and after_again["submissions"] == 1 and looked == "confirmed"
              and changed == "changed" and after_change["submissions"] == 1 and after_change["confirmations"] == 1)
        say("판정: " + ("통과" if ok else "실패"))
        return 0 if ok else 1
    finally:
        if space is not None and not finish_space(setup, space):
            say("작업 공간 정리 실패(임시 프로필과 함께 폐기됨)")
        fixture.close()


if __name__ == "__main__":
    if os.environ.get("HEJO_EGO_ISOLATED") != "1":
        print("run-isolated.sh로만 실행한다", file=sys.stderr)
        sys.exit(2)
    sys.exit(main())
