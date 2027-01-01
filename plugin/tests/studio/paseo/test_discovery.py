"""개발 준비 상태 판정 시험. 임시 홈·가짜 연결·임의 루프백 포트의 가짜 데몬만 쓴다(실제 Paseo 홈·데몬 미사용)."""

from __future__ import annotations

import json
import os
import secrets
from pathlib import Path

import pytest

from hejo_app.studio.paseo import PaseoConnector, PaseoUnavailable
from hejo_app.studio.paseo.discovery import (GUIDE_DOWNLOAD, GUIDE_PROVIDER, GUIDE_UPDATES, STATES, Discovery,
                                             Location)
from paseo_fake_daemon import FakeDaemon

EXAMPLE = json.loads((Path(__file__).resolve().parents[4]
                      / "docs/api-examples/plugin/studio-jobs-post-list-chat.json").read_text())["response"]["readiness"]
SECRET = "cred-fake-secret-marker-0002"
PORT = 47613


class FakeConnection:
    def __init__(self, result):
        self.result = result

    def catalog(self):
        if isinstance(self.result, BaseException):
            raise self.result
        return self.result


class Setup:
    """임시 사용자 홈과 `.paseo` 폴더를 만든다. 파일 내용은 Paseo가 쓰는 모양을 흉내 낸다."""

    def __init__(self, tmp_path):
        self.tmp = tmp_path
        self.user_home = tmp_path / "user"
        self.user_home.mkdir()
        self.home = self.user_home / ".paseo"
        self.helper = tmp_path / "helper" / "HejoStudioHelper"
        self.helper.parent.mkdir()
        self.helper.write_text("#!/bin/sh\n")
        self.environ = {"HEJO_STUDIO_HELPER": str(self.helper)}
        self.result = [dict(id="opus", label="Opus", reasoning=[], default_reasoning=None)]
        self.connects = []
        self.alive = True
        self.targets = {"tool": object()}
        self.apps = ()
        self.which = None
        self.now = [100.0]

    def install(self, *, listen=f"127.0.0.1:{PORT}", uid=None, pid=4242, credential=True, mode=0o600):
        self.home.mkdir(exist_ok=True)
        record = dict(heartbeat="2026-01-01T00:00:00Z", hostname="example.com", listen=listen, pid=pid,
                      serverId="srv_example", startedAt="2026-01-01T00:00:00Z", uid=os.getuid() if uid is None else uid)
        (self.home / "paseo.pid").write_text(json.dumps(record))
        if credential:
            path = self.home / "local-credential"
            path.write_text(SECRET + "\n")
            path.chmod(mode)

    def connect(self, home, endpoint):
        self.connects.append((home, endpoint))
        return FakeConnection(self.result)

    def discovery(self, **kwargs):
        args = dict(user_home=self.user_home, targets=self._targets, connect=self.connect,
                    paseo_apps=self.apps, which=lambda name: self.which, pid_alive=lambda pid: self.alive,
                    clock=lambda: self.now[0], ttl=10.0)
        args.update(kwargs)
        return Discovery(self.environ, **args)

    def _targets(self):
        if isinstance(self.targets, BaseException):
            raise self.targets
        return self.targets

    def state(self, **kwargs):
        result = self.discovery(**kwargs).readiness(fresh=True)
        assert set(result) == {"state", "message", "guide_url"}
        assert result["state"] in STATES and isinstance(result["message"], str) and result["message"]
        text = json.dumps(result, ensure_ascii=False)
        for forbidden in (SECRET, str(self.tmp), str(PORT), "127.0.0.1", "example.com"):
            assert forbidden not in text
        return result


@pytest.fixture
def setup(tmp_path):
    return Setup(tmp_path)


def test_paseo_missing_matches_contract_example(setup):
    result = setup.state()
    assert result == EXAMPLE
    assert result == {"state": "paseo_missing", "message": "Paseo가 설치되어 있지 않아 일반 대화로 도와드려요.",
                      "guide_url": GUIDE_DOWNLOAD}
    assert setup.connects == []


@pytest.mark.parametrize("how", ["home", "app", "which"])
def test_installed_but_daemon_stopped(setup, how):
    if how == "home":
        setup.home.mkdir()
    elif how == "app":
        app = setup.tmp / "Paseo.app"
        app.mkdir()
        setup.apps = (app,)
    else:
        setup.which = "/usr/local/bin/paseo"
    result = setup.state()
    assert result["state"] == "daemon_stopped" and result["guide_url"] == GUIDE_DOWNLOAD
    assert setup.connects == []


@pytest.mark.parametrize("listen", ["0.0.0.0:6767", "example.com:6767", "ws://127.0.0.1:6767", "/tmp/paseo.sock",
                                    "127.0.0.1", "127.0.0.1:0", "", 6767, None])
def test_non_loopback_or_malformed_listen_rejected(setup, listen):
    setup.install(listen=listen)
    assert setup.discovery().locate() is None
    assert setup.state()["state"] == "daemon_stopped" and setup.connects == []


@pytest.mark.parametrize("listen,endpoint", [(f"127.0.0.1:{PORT}", f"ws://127.0.0.1:{PORT}"),
                                             (f"127.0.0.2:{PORT}", f"ws://127.0.0.2:{PORT}"),
                                             (f"localhost:{PORT}", f"ws://127.0.0.1:{PORT}"),
                                             (f"[::1]:{PORT}", f"ws://[::1]:{PORT}")])
def test_locate_loopback_forms(setup, listen, endpoint):
    setup.install(listen=listen)
    assert setup.discovery().locate() == Location(setup.home, endpoint)
    # PaseoConnector가 그대로 받는 모양이어야 한다.
    PaseoConnector(setup.home, endpoint)


def test_daemon_stopped_cases(setup):
    setup.install()
    assert setup.state()["state"] == "ready"
    setup.alive = False                                               # 기록은 있지만 프로세스가 없다
    assert setup.state()["state"] == "daemon_stopped"
    setup.alive = True
    setup.install(uid=os.getuid() + 1)                                # 다른 사용자의 데몬
    assert setup.state()["state"] == "daemon_stopped"
    setup.install(pid=0)
    assert setup.state()["state"] == "daemon_stopped"
    setup.install()
    (setup.home / "paseo.pid").write_text("{not json")
    assert setup.state()["state"] == "daemon_stopped"
    setup.install()
    for code in ("unavailable", "timeout", "not_configured", "endpoint"):
        setup.result = PaseoUnavailable("daemon is unreachable", code=code)
        assert setup.state()["state"] == "daemon_stopped"
    setup.result = RuntimeError("unexpected " + SECRET)
    assert setup.state()["state"] == "daemon_stopped"

    def broken(pid):
        raise OSError("boom")

    setup.result = [dict(id="opus")]
    assert setup.state(pid_alive=broken)["state"] == "daemon_stopped"


def test_paseo_denied_cases(setup):
    setup.install(credential=False)
    assert setup.state() == {"state": "paseo_denied", "message": setup.state()["message"], "guide_url": None}
    assert setup.connects == []                                       # 자격이 없으면 연결하지 않는다
    setup.install(mode=0o644)
    assert setup.state()["state"] == "paseo_denied"
    real = setup.tmp / "elsewhere"
    real.write_text(SECRET)
    real.chmod(0o600)
    (setup.home / "local-credential").unlink()
    (setup.home / "local-credential").symlink_to(real)
    assert setup.state()["state"] == "paseo_denied" and setup.connects == []
    (setup.home / "local-credential").unlink()
    setup.install()
    setup.result = PaseoUnavailable("daemon refused hello (4401)", code="auth")
    assert setup.state()["state"] == "paseo_denied"


@pytest.mark.parametrize("code", ["unsupported", "protocol"])
def test_paseo_unsupported(setup, code):
    setup.install()
    setup.result = PaseoUnavailable("daemon lacks required features", code=code)
    result = setup.state()
    assert result["state"] == "paseo_unsupported" and result["guide_url"] == GUIDE_UPDATES


@pytest.mark.parametrize("result", [[], None, PaseoUnavailable("model catalog failed", code="rejected")])
def test_provider_missing(setup, result):
    setup.install()
    setup.result = result
    state = setup.state()
    assert state["state"] == "provider_missing" and state["guide_url"] == GUIDE_PROVIDER


def test_helper_absence_never_isolation_unavailable(setup):
    # U10: 새 개발 작업은 Paseo 세션을 그대로 쓰므로 격리 실행 도구가 없어도 준비 실패가 아니다.
    setup.install()
    setup.helper.unlink()
    assert setup.state()["state"] == "ready"
    real = setup.tmp / "real-helper"
    real.write_text("#!/bin/sh\n")
    setup.helper.symlink_to(real)
    assert setup.discovery().helper() is None
    assert setup.state()["state"] == "ready"
    setup.environ["HEJO_STUDIO_HELPER"] = "relative/HejoStudioHelper"
    assert setup.discovery().helper() is None
    assert setup.state()["state"] == "ready"
    setup.environ["HEJO_STUDIO_HELPER"] = str(setup.tmp)               # 폴더
    assert setup.discovery().helper() is None
    assert setup.state()["state"] == "ready"
    setup.environ["HEJO_STUDIO_HELPER"] = str(real)
    assert setup.discovery().helper() == str(real)
    assert setup.state()["state"] == "ready"
    # 이전 서버 값은 표에 남아 그대로 그릴 수 있다.
    assert "isolation_unavailable" in STATES


@pytest.mark.parametrize("helper", [True, False])
@pytest.mark.parametrize("targets", [{"tool": object()}, {}])
@pytest.mark.parametrize("result", [[dict(id="opus")], [], PaseoUnavailable("x", code="auth"),
                                    PaseoUnavailable("x", code="unsupported")])
def test_readiness_never_isolation_unavailable(setup, helper, targets, result):
    setup.install()
    if not helper:
        setup.helper.unlink()
    setup.targets = targets
    setup.result = result
    assert setup.state()["state"] != "isolation_unavailable"


@pytest.mark.parametrize("targets", [{}, None, RuntimeError("policy file broken")])
def test_targets_missing(setup, targets):
    setup.install()
    setup.targets = targets
    result = setup.state()
    assert result["state"] == "targets_missing" and result["guide_url"] is None


def test_ready(setup):
    setup.install()
    result = setup.state()
    assert result == {"state": "ready", "message": "개발 준비가 됐어요.", "guide_url": None}
    assert setup.connects == [(setup.home, f"ws://127.0.0.1:{PORT}")]
    assert setup.discovery().connector().catalog() == setup.result


def test_paseo_home_environment(setup):
    other = setup.tmp / "custom-paseo"
    setup.home = other
    setup.install()
    setup.environ["PASEO_HOME"] = str(other)
    assert setup.discovery().locate() == Location(other, f"ws://127.0.0.1:{PORT}")
    assert setup.state()["state"] == "ready"


def test_operator_override(setup):
    override = setup.tmp / "override"
    override.mkdir()
    (override / "local-credential").write_text(SECRET)
    (override / "local-credential").chmod(0o600)
    setup.environ.update(HEJO_PASEO_HOME=str(override), HEJO_PASEO_ENDPOINT=f"127.0.0.1:{PORT + 1}")
    # pid 파일 없이도 지정 값을 그대로 쓴다.
    assert setup.discovery().locate() == Location(override, f"127.0.0.1:{PORT + 1}")
    assert setup.state()["state"] == "ready"
    assert setup.connects[-1] == (override, f"127.0.0.1:{PORT + 1}")
    setup.environ["HEJO_PASEO_ENDPOINT"] = f"example.com:{PORT}"
    assert setup.discovery().locate() is None
    assert setup.state()["state"] == "daemon_stopped"
    setup.environ["HEJO_PASEO_ENDPOINT"] = ""                           # 하나만 있으면 무시하고 pid 파일을 본다
    setup.install()
    assert setup.discovery().locate() == Location(setup.home, f"ws://127.0.0.1:{PORT}")


def test_connector_without_daemon(setup):
    with pytest.raises(PaseoUnavailable) as exc:
        setup.discovery().connector()
    assert exc.value.code == "not_configured"
    assert str(setup.tmp) not in str(exc.value)


def test_cache_ttl(setup):
    setup.install()
    discovery = setup.discovery()
    assert discovery.readiness()["state"] == "ready" and len(setup.connects) == 1
    setup.result = []
    setup.now[0] += 5
    assert discovery.readiness()["state"] == "ready" and len(setup.connects) == 1
    assert discovery.readiness(fresh=True)["state"] == "provider_missing" and len(setup.connects) == 2
    setup.result = [dict(id="opus")]
    setup.now[0] += 9
    assert discovery.readiness()["state"] == "provider_missing" and len(setup.connects) == 2
    setup.now[0] += 2
    assert discovery.readiness()["state"] == "ready" and len(setup.connects) == 3
    first = discovery.readiness()
    first["state"] = "changed"                                         # 돌려준 사전을 고쳐도 캐시는 그대로
    assert discovery.readiness()["state"] == "ready"


def test_never_writes_paseo_files(setup):
    setup.install()
    before = {p.name: (p.stat().st_mtime_ns, p.read_bytes()) for p in setup.home.iterdir()}
    for result in ([dict(id="opus")], [], PaseoUnavailable("x", code="auth")):
        setup.result = result
        setup.state()
    setup.discovery().locate()
    after = {p.name: (p.stat().st_mtime_ns, p.read_bytes()) for p in setup.home.iterdir()}
    assert before == after


def test_credential_never_in_output(setup):
    setup.install()
    outputs = []
    for result in ([dict(id="opus")], [], PaseoUnavailable(f"failed {SECRET}", code="auth"),
                   PaseoUnavailable(f"failed {SECRET}", code="unsupported"), RuntimeError(SECRET)):
        setup.result = result
        outputs.append(setup.state())
    setup.install(credential=False)
    outputs.append(setup.state())
    assert SECRET not in json.dumps(outputs, ensure_ascii=False)
    setup.alive = False
    with pytest.raises(PaseoUnavailable) as exc:
        setup.discovery().connector()
    assert SECRET not in str(exc.value) and str(setup.tmp) not in str(exc.value)


# ---- 실제 연결부와 가짜 데몬 ----

@pytest.fixture
def token():
    return "cred-" + secrets.token_hex(16)


def _live_home(setup, daemon, token):
    setup.home.mkdir(exist_ok=True)
    setup.install(listen=daemon.endpoint, credential=False)
    path = setup.home / "local-credential"
    path.write_text(token + "\n")
    path.chmod(0o600)
    return setup.discovery(connect=lambda home, endpoint: PaseoConnector(home, endpoint, timeout=3.0))


def test_real_connector_ready_and_denied(setup, token):
    daemon = FakeDaemon(token)
    try:
        discovery = _live_home(setup, daemon, token)
        result = discovery.readiness(fresh=True)
        assert result["state"] == "ready"
        assert discovery.connector().catalog()
        (setup.home / "local-credential").write_text("wrong-token\n")
        result = discovery.readiness(fresh=True)
        assert result["state"] == "paseo_denied" and token not in json.dumps(result)
    finally:
        daemon.stop()


def test_real_connector_unsupported_and_stopped(setup, token):
    daemon = FakeDaemon(token, features={"creationLifecycle": False})
    try:
        discovery = _live_home(setup, daemon, token)
        assert discovery.readiness(fresh=True)["state"] == "paseo_unsupported"
    finally:
        daemon.stop()
    assert discovery.readiness(fresh=True)["state"] == "daemon_stopped"


def test_list_does_not_wait_for_discovery_or_repeat_its_catalog(setup):
    import threading
    import time
    from hejo_app.studio.development import Caller
    from hejo_app.studio.service import build_jobs

    setup.install()
    started, release = threading.Event(), threading.Event()
    calls = []

    class SlowConnection:
        def catalog(self):
            calls.append(True)
            started.set()
            assert release.wait(5)
            return setup.result

    discovery = setup.discovery(connect=lambda *_: SlowConnection())
    service = build_jobs(setup.tmp / "jobs.db", lambda *_: False, {}, discovery=discovery)
    caller = Caller("local", frozenset({"atlas"}))

    def listed():
        return service.command(caller, {"command": "list", "developer": "atlas"})

    try:
        first = listed()
        assert started.wait(2)
        assert first["models"] == [] and "readiness" not in first
        assert listed() == first
    finally:
        release.set()
    deadline = time.monotonic() + 3
    while time.monotonic() < deadline:
        page = listed()
        if page["models"]:
            break
        time.sleep(0.01)
    assert page["models"] == setup.result and page["readiness"]["state"] == "ready"
    assert calls == [True]
