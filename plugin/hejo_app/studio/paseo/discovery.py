"""Paseo 데몬 위치와 개발 준비 상태 판정.

Paseo 파일(`paseo.pid`, `worker-owner-endpoint.json`, `local-credential`)은 읽기만 하고 쓰거나 고치지 않는다.
설치·데몬 시작·설정 변경도 하지 않는다. 판정 결과(state, message, guide_url)에는 경로·포트·호스트 이름·인증 정보를 싣지 않는다.
"""

from __future__ import annotations

import errno
import json
import os
import shutil
import stat
import threading
import time
from contextlib import ExitStack, contextmanager
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Callable, Iterator, Mapping, Sequence

from .connector import PaseoConnector, PaseoUnavailable, stat_quietly
from .ws import WebSocketError, parse_endpoint

GUIDE_DOWNLOAD = "https://paseo.sh/download"
GUIDE_PROVIDER = "https://paseo.sh/docs/supported-providers/claude-code"
GUIDE_UPDATES = "https://paseo.sh/docs/updates"
DEFAULT_HELPER = "/Applications/HEJO.app/Contents/Helpers/HejoStudioHelper"
# 계약의 판정 순서와 같다. 첫 실패 하나만 알린다. isolation_unavailable은 이전 값 표시용으로만 남고 판정하지 않는다.
STATES = ("paseo_missing", "daemon_stopped", "paseo_denied", "paseo_unsupported", "provider_missing",
          "isolation_unavailable", "targets_missing", "ready")

# 상태별 한국어 안내 한 문장. 경로·주소·인증 정보는 넣지 않는다.
MESSAGES = {
    "paseo_missing": "Paseo가 설치되어 있지 않아 일반 대화로 도와드려요.",
    "daemon_stopped": "Paseo가 실행 중이 아니어서 Paseo를 켤 때까지 일반 대화로 도와드려요.",
    "paseo_denied": "Paseo 연결 권한을 확인할 수 없어 일반 대화로 도와드려요.",
    "paseo_unsupported": "Paseo 버전이 맞지 않아 업데이트 전까지 일반 대화로 도와드려요.",
    "provider_missing": "Paseo에서 쓸 수 있는 모델이 없어 일반 대화로 도와드려요.",
    "isolation_unavailable": "격리 실행 도구를 찾을 수 없어 일반 대화로 도와드려요.",
    "targets_missing": "개발 대상 정책이 없어 일반 대화로 도와드려요.",
    "ready": "개발 준비가 됐어요.",
}
GUIDES = {
    "paseo_missing": GUIDE_DOWNLOAD,
    "daemon_stopped": GUIDE_DOWNLOAD,
    "paseo_unsupported": GUIDE_UPDATES,
    "provider_missing": GUIDE_PROVIDER,
}
# 연결부 오류 코드 → 준비 상태. 목록에 없는 코드는 daemon_stopped다.
_BY_CODE = {
    "unavailable": "daemon_stopped",
    "timeout": "daemon_stopped",
    "not_configured": "daemon_stopped",
    "endpoint": "daemon_stopped",
    "auth": "paseo_denied",
    "unsupported": "paseo_unsupported",
    "protocol": "paseo_unsupported",
    # 모델 목록 요청 자체를 데몬이 거절하면 제공자를 쓸 수 없는 것으로 본다.
    "rejected": "provider_missing",
}
_PID_FILE_LIMIT = 65536


def status(state: str) -> dict:
    """계약 모양의 readiness 객체. 알 수 없는 상태는 daemon_stopped로 닫는다."""
    if state not in STATES:
        state = "daemon_stopped"
    return {"state": state, "message": MESSAGES[state], "guide_url": GUIDES.get(state)}


def _pid_alive(pid: int) -> bool:
    # 0과 음수는 프로세스 묶음 신호가 되므로 부르기 전에 거른다.
    if type(pid) is not int or pid <= 0:
        return False
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    except PermissionError:
        return True
    except OSError:
        return False
    return True


@dataclass(frozen=True)
class Location:
    home: Path
    endpoint: str   # 전용 소켓 "unix:///경로", 구버전 "ws://127.0.0.1:PORT" 또는 "ws://[::1]:PORT"


def _loopback(listen: Any) -> str | None:
    """`host:port`, `[::1]:port`, `localhost:port`만 받아 루프백 ws 주소로 바꾼다. 그 밖은 None."""
    if not isinstance(listen, str) or "://" in listen or listen.strip().startswith("/"):
        return None
    try:
        endpoint = parse_endpoint(listen)
    except WebSocketError:
        return None
    if endpoint.kind != "tcp":
        return None
    host = f"[{endpoint.host}]" if ":" in endpoint.host else endpoint.host
    return f"ws://{host}:{endpoint.port}"


def _read_json(path: Path) -> Any:
    try:
        fd = os.open(path, os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0))
    except OSError:
        return None
    try:
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode) or st.st_size > _PID_FILE_LIMIT:
            return None
        data = os.read(fd, _PID_FILE_LIMIT + 1)
    except OSError:
        return None
    finally:
        os.close(fd)
    return _decode(data)


def _decode(data: bytes) -> Any:
    try:
        return json.loads(data.decode("utf-8"))
    except (UnicodeDecodeError, ValueError, RecursionError):
        return None


# ---- 새 방식(전용 소켓) ----
# 아래 실패는 모두 PaseoUnavailable로 올린다. 구형 인증이나 TCP로 넘어가지 않는다.

def _refuse(message: str, code: str) -> PaseoUnavailable:
    error = PaseoUnavailable(message, code=code)
    error.phase = "connect"                        # 데몬에 붙기도 전이라 보낸 요청이 없다
    return error


def _socket_endpoint(value: Any) -> str:
    """`/절대/경로` 또는 `unix:///절대/경로`만 받아 `unix://` 주소로 바꾼다."""
    path = value.removeprefix("unix://") if isinstance(value, str) else ""
    # 앞뒤 공백은 주소 해석에서 잘려 다른 경로가 되므로 받지 않는다.
    if not path.startswith("/") or path != path.strip() or "\0" in path:
        raise _refuse("owner endpoint format is not supported", "unsupported")
    return f"unix://{path}"


def _read_worker_bytes(path: Path) -> bytes | None:
    """작업자 기록 원문(크기 상한 + 1바이트까지). 안전한 파일이 아니거나 읽지 못하면 None."""
    try:
        # O_NONBLOCK: 조회 뒤 FIFO로 바뀌어도 여는 데서 멈추지 않는다.
        fd = os.open(path, os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_NONBLOCK", 0))
    except OSError:
        return None
    try:
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode) or st.st_uid != os.getuid() or stat.S_IMODE(st.st_mode) & 0o022:
            return None
        return os.read(fd, _PID_FILE_LIMIT + 1)
    except OSError:
        return None
    finally:
        os.close(fd)


def _worker_record(home: Path) -> dict | None:
    """작업자가 남긴 전용 소켓 기록. 파일이 아예 없을 때(ENOENT)만 None이고, 있는데 쓸 수 없으면 거절한다."""
    path = home / "worker-owner-endpoint.json"
    st, error = stat_quietly(os.lstat, path)
    if error == errno.ENOENT:
        return None
    data = _read_worker_bytes(path) if st is not None and stat.S_ISREG(st.st_mode) else None
    if data is None:
        raise _refuse("worker endpoint record is not trusted", "auth")
    record = _decode(data) if len(data) <= _PID_FILE_LIMIT else None
    if not (isinstance(record, dict)
            and all(type(record.get(key)) is int for key in ("pid", "supervisorPid"))
            and all(isinstance(record.get(key), str) for key in ("serverId", "ownerEndpoint", "startedAt"))):
        raise _refuse("worker endpoint record is not supported", "unsupported")
    return record


def _credential_ok(home: Path) -> bool:
    """`local-credential`이 이 사용자 소유의 일반 파일이고 다른 사용자에게 열려 있지 않은지만 본다. 내용은 읽지 않는다."""
    try:
        st = os.lstat(home / "local-credential")
    except OSError:
        return False
    mode = stat.S_IMODE(st.st_mode)
    return (stat.S_ISREG(st.st_mode) and st.st_uid == os.getuid() and not mode & 0o077 and bool(mode & 0o400)
            and st.st_size > 0)


class Discovery:
    def __init__(self, environ: Mapping[str, str], *, user_home: Path, targets: Callable[[], dict],
                 connect: Callable[[Path, str], Any] = PaseoConnector,
                 paseo_apps: Sequence[Path] = (Path("/Applications/Paseo.app"),),
                 which: Callable[[str], str | None] = shutil.which,
                 pid_alive: Callable[[int], bool] = _pid_alive,
                 clock: Callable[[], float] = time.monotonic, ttl: float = 10.0):
        self.environ = environ
        self.user_home = Path(user_home)
        self.targets = targets
        self._connect = connect
        self.paseo_apps = tuple(Path(p) for p in paseo_apps)
        self.which = which
        self.pid_alive = pid_alive
        self.clock = clock
        self.ttl = float(ttl)
        self._cache: tuple[float, dict, list] | None = None
        self._lock = threading.Lock()
        self._local = threading.local()            # shared() 문맥과 고정한 연결부(스레드별)

    # ---- 위치 ----

    def _override(self) -> tuple[str, str] | None:
        home, endpoint = self.environ.get("HEJO_PASEO_HOME"), self.environ.get("HEJO_PASEO_ENDPOINT")
        return (home, endpoint) if home and endpoint else None

    def _home(self) -> Path:
        override = self._override()
        if override is not None:
            return Path(override[0])
        env = self.environ.get("PASEO_HOME")
        return Path(env) if env else self.user_home / ".paseo"

    def locate(self) -> Location | None:
        """데몬 위치와 접속 방식을 정한다. 데몬이 없거나 준비 전이면 None이다.

        1. 운영자 지정 값이 둘 다 있으면 그대로 쓴다(TCP만).
        2. `<home>/paseo.pid`에서 살아 있는 이 사용자의 데몬을 찾는다.
        3. `ownerEndpoint` 키가 있으면 그 전용 소켓만, 4. 없고 작업자 기록이 있으면 그 기록의 소켓만 쓴다.
           이 둘은 내용이 틀려도 새 방식이므로 PaseoUnavailable로 끝내고 5로 가지 않는다.
        5. 둘 다 없는 구버전만 루프백 TCP를 쓴다.
        """
        override = self._override()
        if override is not None:
            home, endpoint = override
            try:
                parsed = parse_endpoint(endpoint)
            except WebSocketError:
                return None
            if parsed.kind != "tcp" or not os.path.isabs(home):
                return None
            return Location(Path(home), endpoint)
        home = self._home()
        record = _read_json(home / "paseo.pid")
        if not isinstance(record, dict):
            return None
        listen, pid = record.get("listen"), record.get("pid")
        if not isinstance(listen, str) or not listen.strip():
            return None
        if "uid" in record and (type(record["uid"]) is not int or record["uid"] != os.getuid()):
            return None
        if not self._running(pid):
            return None
        if "ownerEndpoint" in record:
            return Location(home, _socket_endpoint(record["ownerEndpoint"]))
        worker = _worker_record(home)
        if worker is not None:
            if (worker["supervisorPid"] != pid or worker["serverId"] != record.get("serverId")
                    or not self._running(worker["pid"])):
                raise _refuse("worker endpoint record is stale", "unavailable")
            return Location(home, _socket_endpoint(worker["ownerEndpoint"]))
        endpoint = _loopback(listen)
        return Location(home, endpoint) if endpoint is not None else None

    def _running(self, pid: Any) -> bool:
        if type(pid) is not int or pid <= 0:
            return False
        try:
            return bool(self.pid_alive(pid))
        except Exception:
            return False

    def helper(self) -> str | None:
        """서명된 격리 실행 도구 위치. 절대 경로의 일반 파일(심볼릭 링크 아님)일 때만 돌려준다."""
        path = self.environ.get("HEJO_STUDIO_HELPER") or DEFAULT_HELPER
        if not os.path.isabs(path):
            return None
        try:
            st = os.lstat(path)
        except OSError:
            return None
        return path if stat.S_ISREG(st.st_mode) else None

    def connector(self):
        """데몬 연결부. shared() 안에서는 같은 스레드에 늘 같은 연결부를 돌려준다."""
        pinned = getattr(self._local, "pinned", None)
        if pinned is not None:
            return pinned
        location = self.locate()
        if location is None:
            raise PaseoUnavailable("paseo daemon is not located", code="not_configured")
        connector = self._connect(location.home, location.endpoint)
        contexts = getattr(self._local, "contexts", None)
        if contexts is not None and hasattr(connector, "shared"):
            contexts.enter_context(connector.shared())
            self._local.pinned = connector
        return connector

    @contextmanager
    def shared(self) -> Iterator[None]:
        """이 스레드에서 connector()로 하는 읽기가 접속 하나를 함께 쓴다. 겹쳐 열면 바깥 문맥을 쓴다.
        연결부는 처음 찾았을 때 고정하므로, 위치를 찾지 못해도 여기서는 실패하지 않고 connector()가 실패한다."""
        if getattr(self._local, "contexts", None) is not None:
            yield
            return
        with ExitStack() as contexts:
            self._local.contexts = contexts
            try:
                yield
            finally:
                self._local.contexts = self._local.pinned = None

    # ---- 준비 상태 ----

    def known_catalog(self):
        """접속이나 준비 검사 잠금을 기다리지 않고, 이미 확인한 상태와 모델만 돌려준다."""
        cached = self._cache
        if cached is not None:
            return cached[1], cached[2]
        if not self._installed(self._home()):
            return status("paseo_missing"), []
        return None, []

    def readiness(self, *, fresh: bool = False) -> dict:
        with self._lock:
            now = self.clock()
            if not fresh and self._cache is not None and now - self._cache[0] < self.ttl:
                return dict(self._cache[1])
            models = []
            try:
                result = status(self._check(models))
            except Exception:
                result = status("daemon_stopped")
            self._cache = (self.clock(), result, models)
            return dict(result)

    def _installed(self, home: Path) -> bool:
        if home.is_dir():
            return True
        if any(app.is_dir() for app in self.paseo_apps):
            return True
        try:
            return self.which("paseo") is not None
        except Exception:
            return False

    def _check(self, found: list) -> str:
        home = self._home()
        if not self._installed(home):
            return "paseo_missing"
        try:
            location = self.locate()
            if location is None:
                return "daemon_stopped"
            # 로컬 자격은 구버전(TCP)에서만 쓴다. 전용 소켓일 때는 파일을 조회하지도 않는다.
            if not location.endpoint.startswith("unix://") and not _credential_ok(location.home):
                return "paseo_denied"
            models = self._connect(location.home, location.endpoint).catalog()
        except PaseoUnavailable as exc:
            return _BY_CODE.get(getattr(exc, "code", None), "daemon_stopped")
        except Exception:
            return "daemon_stopped"
        if not isinstance(models, list) or not models:
            return "provider_missing"
        # 새 개발 작업은 Paseo 세션을 그대로 쓰므로 격리 실행 도구 여부는 준비 조건이 아니다
        # (isolation_unavailable은 이전 서버 값으로만 표에 남는다). 개발 흐름 플러그인이 없는 것도 준비 실패가 아니다.
        try:
            targets = self.targets()
        except Exception:
            return "targets_missing"
        if not isinstance(targets, dict) or not targets:
            return "targets_missing"
        found.extend(models)
        return "ready"
