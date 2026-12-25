"""Paseo 전용 소켓 연결 시험(승인 설계 REQ-1, T-1~T-6과 실패표 F1~F11).

구형 경로 함정: 모든 시험에서 정상 동작하는 TCP 가짜 데몬과 올바른 local-credential을 함께 둔다. 새 방식의
실패가 구형 인증으로 넘어가면 ready가 되어 버리므로, TCP 데몬이 받은 연결 수와 local-credential 접근 수를 센다.
"""

from __future__ import annotations

import builtins
import io
import json
import logging
import os
import secrets
import shutil
import socket
import tempfile
import traceback
from pathlib import Path

import pytest

from hejo_app.studio.paseo import PaseoConnector, PaseoUnavailable
from hejo_app.studio.paseo.discovery import Discovery
from paseo_fake_daemon import FakeDaemon

SUPERVISOR, WORKER = 4242, 4343
SERVER_ID = "srv_example"
RECORD = "worker-owner-endpoint.json"


class World:
    """짧은 임시 폴더의 `.paseo`(구형 인증 포함), TCP 데몬(함정), 전용 소켓 데몬."""

    def __init__(self, monkeypatch):
        # macOS 유닉스 소켓 경로는 104바이트까지라 tmp_path 대신 짧은 폴더를 쓴다.
        self.root = Path(tempfile.mkdtemp(prefix="hj", dir="/tmp"))
        self.monkeypatch = monkeypatch
        self.token = "cred-" + secrets.token_hex(16)
        self.home = self.root / ".paseo"
        self.home.mkdir(mode=0o700)
        credential = self.home / "local-credential"
        credential.write_text(self.token + "\n")
        credential.chmod(0o600)
        self.sock_dir = self.root / "s"
        self.sock_dir.mkdir(mode=0o700)
        self.sock = self.sock_dir / "owner.sock"
        self.record = self.home / RECORD
        self.dead: set[int] = set()
        self.environ: dict[str, str] = {}
        self.timeout = 3.0
        self.touches: list[str] = []
        self.daemons: list[FakeDaemon] = []
        self.tcp = self._daemon()
        self.owner: FakeDaemon | None = None
        self._watch()

    def _daemon(self, **kwargs) -> FakeDaemon:
        daemon = FakeDaemon(self.token, **kwargs)
        self.daemons.append(daemon)
        return daemon

    def _watch(self) -> None:
        """local-credential을 열거나 상태를 조회한 횟수를 센다(파일 기술자로 부르는 것은 이미 연 뒤라 제외)."""
        def counted(name, real):
            def call(path, *args, **kwargs):
                if not isinstance(path, int) and os.path.basename(os.fsdecode(path)) == "local-credential":
                    self.touches.append(name)
                return real(path, *args, **kwargs)
            return call
        for module, name in ((os, "open"), (os, "lstat"), (os, "stat"), (os, "access"), (io, "open"),
                             (builtins, "open")):
            self.monkeypatch.setattr(module, name, counted(name, getattr(module, name)))

    def close(self) -> None:
        for daemon in self.daemons:
            daemon.stop()
        for path in (self.root, self.sock_dir, self.home):
            path.chmod(0o700)
        shutil.rmtree(self.root)

    # ---- 준비 ----
    def serve(self, **kwargs) -> FakeDaemon:
        self.owner = self._daemon(unix_path=str(self.sock), **kwargs)
        return self.owner

    def pid(self, **fields) -> None:
        """paseo.pid. 기본 listen은 살아 있는 TCP 데몬이라, 구형 경로로 넘어가면 반드시 연결된다."""
        record = dict(pid=SUPERVISOR, uid=os.getuid(), listen=self.tcp.endpoint, serverId=SERVER_ID, hostname="example.com")
        record.update(fields)
        (self.home / "paseo.pid").write_text(json.dumps(record))

    def worker_fields(self, **fields) -> dict:
        return dict(dict(pid=WORKER, supervisorPid=SUPERVISOR, serverId=SERVER_ID, ownerEndpoint=str(self.sock),
                         startedAt="2026-01-01T00:00:00.000Z"), **fields)

    def worker(self, *, raw: bytes | None = None, mode: int = 0o600, **fields) -> None:
        self.record.write_bytes(json.dumps(self.worker_fields(**fields)).encode() if raw is None else raw)
        self.record.chmod(mode)

    def announce(self, via: str) -> None:
        """새 방식 정보를 pid 파일이나 작업자 기록 한쪽에만 둔다."""
        if via == "pid":
            self.pid(ownerEndpoint=str(self.sock))
        else:
            self.pid()
            self.worker()

    def foreign_owner(self, target: Path) -> None:
        """target의 상태 조회 결과만 다른 사용자 소유로 바꾼다(어느 조회 함수를 쓰든 같다)."""
        st = os.lstat(target)
        key = (st.st_dev, st.st_ino)

        def changed(real):
            def call(*args, **kwargs):
                result = real(*args, **kwargs)
                if (result.st_dev, result.st_ino) != key:
                    return result
                values = list(result)
                values[4] = os.getuid() + 1
                return os.stat_result(values)
            return call
        for name in ("lstat", "stat", "fstat"):
            self.monkeypatch.setattr(os, name, changed(getattr(os, name)))

    # ---- 실행 ----
    def discovery(self) -> Discovery:
        return Discovery(self.environ, user_home=self.root, targets=lambda: {"tool": object()},
                         connect=lambda home, endpoint: PaseoConnector(home, endpoint, timeout=self.timeout),
                         paseo_apps=(), which=lambda name: None, pid_alive=lambda pid: pid not in self.dead)


@pytest.fixture
def world(monkeypatch):
    w = World(monkeypatch)
    try:
        yield w
    finally:
        monkeypatch.undo()          # 정리는 원래 파일 함수로 한다
        w.close()
        assert not w.root.exists()


def _untouched(world):
    assert world.tcp.tcp_connections() == 0
    assert world.touches == []


def _chain(exc):
    seen = []
    while exc is not None and exc not in seen:
        seen.append(exc)
        exc = exc.__cause__ or exc.__context__
    return seen


def _refused(world, caplog, code, state):
    """준비 상태와 직접 호출이 표와 같은지, 구형 경로를 건드리지 않고 경로·인증값을 싣지 않는지 본다."""
    discovery = world.discovery()
    with caplog.at_level(logging.DEBUG):
        readiness = discovery.readiness(fresh=True)
        with pytest.raises(PaseoUnavailable) as info:
            discovery.connector().catalog()
    exc = info.value
    assert (readiness["state"], exc.code, exc.phase) == (state, code, "connect")
    _untouched(world)
    if world.owner is not None:
        assert world.owner.requests == []
    shown = [json.dumps(readiness, ensure_ascii=False), caplog.text, *traceback.format_exception(exc)]
    for link in _chain(exc):
        shown += [str(link), repr(link)]
    text = "\n".join(shown)
    # 임시 폴더 이름은 홈·소켓·기록 경로에 모두 들어 있다.
    for secret in (world.root.name, world.sock.name, RECORD, world.token, SERVER_ID, world.tcp.endpoint):
        assert secret not in text


def _ready(world):
    discovery = world.discovery()
    assert discovery.readiness(fresh=True)["state"] == "ready"
    assert [m["id"] for m in discovery.connector().catalog()] == ["opus", "sonnet"]


def _ready_by_socket(world):
    _ready(world)
    assert world.owner.hello_auth_present == [False, False]
    _untouched(world)


# ---- T-1·T-5 전용 소켓, T-2 구버전 대조 ----

@pytest.mark.parametrize("prefix", ["", "unix://"])
def test_owner_socket_ready(world, prefix):
    world.serve()
    world.pid(ownerEndpoint=f"{prefix}{world.sock}")
    _ready_by_socket(world)


@pytest.mark.parametrize("via", ["pid", "worker"])
@pytest.mark.parametrize("listen", ["0.0.0.0:6767", "example.com:6767", "/tmp/paseo.sock"])
def test_owner_socket_ready_with_non_loopback_listen(world, listen, via):
    world.serve()
    endpoint = {"ownerEndpoint": str(world.sock)} if via == "pid" else {}
    if via == "worker":
        world.worker()
    world.pid(listen=listen, **endpoint)
    _ready_by_socket(world)


@pytest.mark.parametrize("mode", [0o600, 0o644])
def test_worker_record_ready(world, mode):
    world.serve()
    world.pid()
    world.worker(mode=mode)
    _ready_by_socket(world)


def test_pid_endpoint_wins_over_worker_record(world):
    world.serve()
    world.pid(ownerEndpoint=str(world.sock))
    world.worker(raw=b"{broken")
    _ready_by_socket(world)


@pytest.mark.parametrize("via", ["pid", "worker"])
def test_legacy_control_uses_tcp_once_new_information_is_gone(world, via):
    """함정이 살아 있음을 보이는 대조: 같은 준비에서 새 방식 정보만 빼면 TCP와 local-credential로 ready다."""
    world.serve()
    world.announce(via)
    _ready_by_socket(world)
    world.pid()
    world.record.unlink(missing_ok=True)
    _ready(world)
    assert world.tcp.tcp_connections() >= 1 and world.touches
    assert all(world.tcp.hello_auth_present) and world.tcp.hellos[-1]["auth"]["matched"] is True
    assert len(world.owner.hellos) == 2                      # 전용 소켓에는 더 붙지 않았다


def test_operator_override_stays_tcp(world):
    world.serve()
    world.announce("pid")
    world.environ.update(HEJO_PASEO_HOME=str(world.home), HEJO_PASEO_ENDPOINT=world.tcp.endpoint)
    _ready(world)
    assert world.tcp.tcp_connections() >= 1 and world.owner.hellos == []


@pytest.mark.parametrize("fields", [{"listen": None}, {"listen": ""}, {"pid": 0}, {"uid": os.getuid() + 1}, "dead"])
def test_daemon_not_ready_is_stopped(world, fields):
    world.serve()
    if fields == "dead":
        world.dead.add(SUPERVISOR)
        fields = {}
    world.pid(ownerEndpoint=str(world.sock), **fields)
    discovery = world.discovery()
    assert discovery.locate() is None
    assert discovery.readiness(fresh=True)["state"] == "daemon_stopped"
    assert world.owner.hellos == []
    _untouched(world)


def test_tcp_handshake_timeout_code_is_unchanged(world):
    mute = world._daemon(mute="handshake")
    with pytest.raises(PaseoUnavailable) as exc:
        PaseoConnector(world.home, mute.endpoint, timeout=0.3).catalog()
    assert (exc.value.code, exc.value.phase) == ("unavailable", "connect")


# ---- T-3 실패표 F1~F10 (T-6 비노출은 _refused가 함께 본다) ----

@pytest.mark.parametrize("via", ["pid", "worker"])
@pytest.mark.parametrize("missing", ["socket", "folder"])
def test_f1_socket_missing(world, caplog, via, missing):
    world.announce(via)
    if missing == "folder":
        world.sock = world.sock_dir / "gone" / "owner.sock"
        world.announce(via)
    _refused(world, caplog, "unavailable", "daemon_stopped")


@pytest.mark.parametrize("via", ["pid", "worker"])
def test_f2_connection_refused(world, caplog, via):
    world.announce(via)
    stale = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    stale.bind(str(world.sock))
    stale.close()
    world.sock.chmod(0o600)
    _refused(world, caplog, "unavailable", "daemon_stopped")


@pytest.mark.parametrize("mute", ["handshake", "hello"])
def test_f2_no_answer(world, caplog, mute):
    world.serve(mute=mute)
    world.announce("pid")
    world.timeout = 0.3
    _refused(world, caplog, "timeout", "daemon_stopped")


@pytest.mark.parametrize("via", ["pid", "worker"])
@pytest.mark.parametrize("mode", [0o640, 0o620, 0o610, 0o604, 0o602, 0o601, 0o777])
def test_f3_socket_open_to_others(world, caplog, via, mode):
    world.serve()
    world.sock.chmod(mode)
    world.announce(via)
    _refused(world, caplog, "auth", "paseo_denied")
    assert world.owner.hellos == []


def test_f4_socket_owned_by_someone_else(world, caplog):
    world.serve()
    world.announce("pid")
    world.foreign_owner(world.sock)
    _refused(world, caplog, "auth", "paseo_denied")
    assert world.owner.hellos == []


@pytest.mark.parametrize("how", ["owner", 0o720, 0o702, 0o777])
def test_f5_untrusted_socket_folder(world, caplog, how):
    world.serve()
    world.announce("pid")
    if how == "owner":
        world.foreign_owner(world.sock_dir)
    else:
        world.sock_dir.chmod(how)
    _refused(world, caplog, "auth", "paseo_denied")
    assert world.owner.hellos == []


@pytest.mark.parametrize("kind", ["file", "folder", "fifo", "symlink"])
def test_f6_not_a_socket(world, caplog, kind):
    world.serve()                                            # 링크가 가리키는 소켓은 살아 있다
    fake = world.sock_dir / "fake.sock"
    if kind == "file":
        fake.touch(mode=0o600)
    elif kind == "folder":
        fake.mkdir(mode=0o700)
    elif kind == "fifo":
        os.mkfifo(fake, 0o600)
    else:
        fake.symlink_to(world.sock)
        if os.chmod in os.supports_follow_symlinks:          # 링크 자체의 권한 때문에 걸리는 것이 아니게 한다
            os.chmod(fake, 0o600, follow_symlinks=False)
    world.pid(ownerEndpoint=str(fake))
    _refused(world, caplog, "auth", "paseo_denied")
    assert world.owner.hellos == []


BAD_TEXT = ["", " ", "relative/owner.sock", "unix://relative/owner.sock", "unix://", "pipe://owner", r"\\.\pipe\owner",
            "ws://127.0.0.1:6767", "127.0.0.1:6767", "/tmp/a\0b", " /tmp/owner.sock"]


@pytest.mark.parametrize("value", [None, 0, 1, True, [], {}, *BAD_TEXT])
def test_f7_unknown_endpoint_in_pid_file(world, caplog, value):
    world.serve()
    world.pid(ownerEndpoint=value)
    world.worker()                                           # 올바른 작업자 기록이 있어도 pid 파일의 값만 쓴다
    _refused(world, caplog, "unsupported", "paseo_unsupported")
    assert world.owner.hellos == []


@pytest.mark.parametrize("value", BAD_TEXT)
def test_f7_unknown_endpoint_in_worker_record(world, caplog, value):
    world.serve()
    world.pid()
    world.worker(ownerEndpoint=value)
    _refused(world, caplog, "unsupported", "paseo_unsupported")


def test_f7_endpoint_naming_the_live_tcp_daemon(world, caplog):
    world.pid(ownerEndpoint=f"ws://{world.tcp.endpoint}")
    _refused(world, caplog, "unsupported", "paseo_unsupported")


@pytest.mark.parametrize("case", ["supervisor", "server", "pid file without server", "worker exited", "bad pid"])
def test_f8_stale_worker_record(world, caplog, case):
    world.serve()
    world.pid(**({"serverId": None} if case == "pid file without server" else {}))
    world.worker(**{"supervisor": {"supervisorPid": SUPERVISOR + 1}, "server": {"serverId": "srv_other"},
                    "bad pid": {"pid": 0}}.get(case, {}))
    if case == "worker exited":
        world.dead.add(WORKER)
    _refused(world, caplog, "unavailable", "daemon_stopped")
    assert world.owner.hellos == []


@pytest.mark.parametrize("raw", [b"", b"{broken", b"\xff\xfe", b"[]", b"null", b"[" * 60000],
                         ids=["empty", "broken", "not utf-8", "list", "null", "nested"])
def test_f9_broken_worker_record(world, caplog, raw):
    world.serve()
    world.pid()
    world.worker(raw=raw)
    _refused(world, caplog, "unsupported", "paseo_unsupported")


@pytest.mark.parametrize("change", ["missing", "wrong type"])
@pytest.mark.parametrize("field", ["pid", "supervisorPid", "serverId", "ownerEndpoint", "startedAt"])
def test_f9_worker_record_fields(world, caplog, field, change):
    world.serve()
    world.pid()
    fields = world.worker_fields()
    if change == "missing":
        del fields[field]
    else:
        fields[field] = [fields[field]]
    world.worker(raw=json.dumps(fields).encode())
    _refused(world, caplog, "unsupported", "paseo_unsupported")


def test_f9_oversize_worker_record(world, caplog):
    world.serve()
    world.pid()
    world.worker(padding="x" * 70000)                        # 크기만 빼면 올바른 기록이다
    _refused(world, caplog, "unsupported", "paseo_unsupported")


@pytest.mark.parametrize("case", ["symlink", "dangling symlink", "folder", "fifo", "owner", "group writable",
                                  "world writable", "unreadable", "lookup error"])
def test_f10_untrusted_worker_record(world, caplog, case):
    world.serve()
    world.pid()
    world.worker()
    if case == "symlink":
        world.record.rename(world.root / "real.json")
        world.record.symlink_to(world.root / "real.json")
    elif case == "dangling symlink":
        world.record.unlink()
        world.record.symlink_to(world.root / "nowhere.json")
    elif case in ("folder", "fifo"):
        world.record.unlink()
        world.record.mkdir() if case == "folder" else os.mkfifo(world.record, 0o600)
    elif case == "owner":
        world.foreign_owner(world.record)
    elif case == "group writable":
        world.record.chmod(0o620)
    elif case == "world writable":
        world.record.chmod(0o602)
    elif case == "unreadable":
        if os.getuid() == 0:
            pytest.skip("root는 권한과 상관없이 읽는다")
        world.record.chmod(0o000)
    else:
        # ENOENT가 아닌 조회 실패는 "파일 없음"이 아니다.
        def denied(real):
            def call(path, *args, **kwargs):
                if not isinstance(path, int) and os.fspath(path) == str(world.record):
                    raise PermissionError(13, "Permission denied", str(path))
                return real(path, *args, **kwargs)
            return call
        for name in ("lstat", "stat", "open"):
            world.monkeypatch.setattr(os, name, denied(getattr(os, name)))
    _refused(world, caplog, "auth", "paseo_denied")
    assert world.owner.hellos == []


# ---- T-4 F11 인사 단계 거절 ----

@pytest.mark.parametrize("via", ["pid", "worker"])
@pytest.mark.parametrize("options", [{"reject_hello": True}, {"local_credential_auth": False},
                                     {"local_credential_auth": None}], ids=["rejected", "false", "absent"])
def test_f11_owner_not_accepted(world, caplog, options, via):
    world.serve(**options)
    world.announce(via)
    _refused(world, caplog, "auth", "paseo_denied")
    assert world.owner.hello_auth_present == [False, False]  # 붙어서 인사는 했고 요청은 0건이다(_refused)
