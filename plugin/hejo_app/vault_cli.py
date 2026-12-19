"""직원별 외부 비밀번호 관리자(1Password `op`, Bitwarden `bw`) 공식 CLI 연결 계층.

- 직원마다 `$HERMES_HOME/onepassword`(`OP_CONFIG_DIR`)·`$HERMES_HOME/bitwarden`(`BITWARDENCLI_APPDATA_DIR`)
  전용 설정 폴더만 쓴다. 셸의 세션·공용 데스크톱 연동은 상속하지 않는다.
- 계정 식별자 원문은 반환·기록하지 않는다. 밖으로는 프로세스 소금으로 만든 불투명 해시만 나간다.
- 목록·검색 결과는 불투명 itemRef·라벨·HTTPS 출처만 담는다. 비밀 필드는 담지 않는다.
- 연결 해제·계정 변경 때 세대 번호를 올린다. 이전 세대에 시작한 호출의 늦은 결과와 itemRef는 폐기한다.
- `read_field`만 단일 필드 값을 CLI 표준 출력 파이프에서 bytearray로 읽는다(비밀 소비 주체 규약은 plan 3절 3번).
- 한 관리자 객체의 오류·잠김·시간 초과는 그 객체 안에만 머문다. 객체 사이 공유 상태는 등록표와 소금뿐이다.
"""
from __future__ import annotations

import hashlib
import hmac
import json
import logging
import os
import re
import secrets
import selectors
import stat
import subprocess
import time
from dataclasses import dataclass
from pathlib import Path
from threading import Lock
from typing import Callable
from urllib.parse import urlsplit

from .constants import PROFILE_NAME_PATTERN


log = logging.getLogger(__name__)

STATES = frozenset({"connected", "locked", "signed_out", "reauth_required", "missing", "error"})
FIELDS = frozenset({"username", "password", "totp"})
PREFIX = {"onepassword": "op:", "bitwarden": "bw:"}  # vault_gateway._MANAGERS와 같은 접두사
_CONFIG = {"onepassword": ("OP_CONFIG_DIR", "onepassword"), "bitwarden": ("BITWARDENCLI_APPDATA_DIR", "bitwarden")}
_BINARY = {"onepassword": Path("/opt/homebrew/bin/op"), "bitwarden": Path("/opt/homebrew/bin/bw")}
_PROFILE = re.compile(PROFILE_NAME_PATTERN)
_IDENT = re.compile(r"[A-Za-z0-9][A-Za-z0-9_.@-]{0,127}")
_ENV_NAME = re.compile(r"[A-Za-z0-9_]{1,64}")
_LIST_LIMIT = 8 * 1024 * 1024
_FIELD_LIMIT = 64 * 1024
_ERR_LIMIT = 64 * 1024
_LABEL_MAX = 200
# 계정 해시용 프로세스 소금. 사용자 ID 사전 대입으로 원문을 되찾지 못하게 한다.
_SALT = secrets.token_bytes(32)


class ManagerUnavailable(Exception):
    """관리자를 쓸 수 없다. 메시지에는 상태 단어만 담는다."""

    def __init__(self, state: str):
        self.state = state if state in STATES else "error"
        super().__init__(f"manager unavailable: {self.state}")


@dataclass
class CliResult:
    returncode: int
    stdout: bytearray
    stderr: bytearray


Runner = Callable[..., CliResult]


def _wipe(buf) -> None:
    if isinstance(buf, bytearray):
        buf[:] = b"\0" * len(buf)
        del buf[:]


def run_cli(argv: list[str], *, env: dict, cwd: str, timeout: float, limit: int) -> CliResult:
    """기본 실행기. 표준 출력을 미리 잡은 bytearray에 바로 읽어 불변 사본을 만들지 않는다."""
    proc = subprocess.Popen(argv, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                            env=env, cwd=cwd, close_fds=True, start_new_session=True)
    out_fd, err_fd = proc.stdout.fileno(), proc.stderr.fileno()
    out, err = bytearray(limit), bytearray(_ERR_LIMIT)
    buffers = {out_fd: out, err_fd: err}
    sizes = dict.fromkeys(buffers, 0)
    deadline = time.monotonic() + timeout
    failure: type[Exception] | None = None
    try:
        with selectors.DefaultSelector() as selector:
            for pipe in (proc.stdout, proc.stderr):
                selector.register(pipe, selectors.EVENT_READ)
            while selector.get_map():
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    failure = TimeoutError
                    break
                for key, _ in selector.select(remaining):
                    fd = key.fd
                    with memoryview(buffers[fd]) as whole, whole[sizes[fd]:] as view:
                        if not len(view):
                            failure = ValueError
                            break
                        count = os.readv(fd, [view])
                    if count == 0:
                        selector.unregister(key.fileobj)
                    sizes[fd] += count
                if failure:
                    break
        if failure is None:
            proc.wait(max(0.0, deadline - time.monotonic()))
    except subprocess.TimeoutExpired:
        failure = TimeoutError
    finally:
        if failure is not None or proc.returncode is None:
            proc.kill()
            proc.wait()
        proc.stdout.close()
        proc.stderr.close()
    if failure is not None:
        _wipe(out)
        _wipe(err)
        raise failure
    out[sizes[out_fd]:] = b""
    err[sizes[err_fd]:] = b""
    return CliResult(proc.returncode, out, err)


def _origin(value) -> tuple[str, int] | None:
    """정확한 HTTPS 출처만 (호스트, 포트)로 바꾼다. 경로·질의·사용자 정보가 있으면 출처가 아니다."""
    if not isinstance(value, str) or not value.isascii() or any(c.isspace() for c in value):
        return None
    try:
        parts = urlsplit(value)
        port = parts.port or 443
    except ValueError:
        return None
    host = parts.hostname
    if (parts.scheme.lower() != "https" or not host or parts.username is not None or parts.password is not None
            or parts.path not in ("", "/") or parts.query or parts.fragment or "%" in host):
        return None
    host = host.lower().rstrip(".")
    return (host, port) if host else None


def _item_origin(value) -> tuple[str, int] | None:
    """항목에 저장된 URL은 경로가 붙어 있어도 출처만 취한다. HTTPS가 아니면 버린다."""
    if not isinstance(value, str) or not value.isascii() or any(c.isspace() for c in value):
        return None
    try:
        parts = urlsplit(value)
        port = parts.port or 443
    except ValueError:
        return None
    host = parts.hostname
    if parts.scheme.lower() != "https" or not host or parts.username is not None or "%" in host:
        return None
    host = host.lower().rstrip(".")
    return (host, port) if host else None


def _origin_text(origin: tuple[str, int]) -> str:
    host, port = origin
    return f"https://{host}" if port == 443 else f"https://{host}:{port}"


def _label(value) -> str:
    if not isinstance(value, str):
        return ""
    return "".join(c for c in value if c.isprintable())[:_LABEL_MAX]


def _text(buf: bytearray) -> str:
    return bytes(buf).decode("utf-8", "replace").lower()


@dataclass(frozen=True)
class _Entry:
    generation: int
    account: str
    raw_id: str
    vault: str | None


class ManagerCLI:
    """한 직원·한 관리자의 공식 CLI 연결. 객체끼리 상태를 공유하지 않는다."""

    def __init__(self, manager: str, profile: str, *, home: Path, binary: Path | None = None,
                 account: str | None = None, expected_user: str | None = None, scope: str | None = None,
                 session: Callable[[], bytearray | None] | None = None, runner: Runner | None = None,
                 clock: Callable[[], float] | None = None, timeout: float = 10.0):
        if manager not in PREFIX:
            raise ValueError("unknown manager")
        if not isinstance(profile, str) or not _PROFILE.match(profile) or profile == "default":
            raise ValueError("invalid profile")
        for value in (account, expected_user, scope):
            if value is not None and (not isinstance(value, str) or not _IDENT.fullmatch(value)):
                raise ValueError("invalid binding")
        self.manager = manager
        self.profile = profile
        self._home = Path(home)
        self._binary = Path(binary) if binary is not None else _BINARY[manager]
        self._account = account
        self._expected_user = expected_user
        self._scope = scope
        self._session = session
        self._runner = runner or run_cli
        self._clock = clock or time.monotonic
        self._timeout = float(timeout)
        self._lock = Lock()
        self._generation = 0
        self._pinned: str | None = None
        self._refs: dict[str, _Entry] = {}
        self._by_raw: dict[tuple[str, str | None], str] = {}

    def __repr__(self) -> str:
        return f"ManagerCLI(manager={self.manager!r}, profile={self.profile!r}, generation={self._generation})"

    # -- 공개 표면 ------------------------------------------------------------------------------------------
    @property
    def generation(self) -> int:
        with self._lock:
            return self._generation

    def status(self) -> dict:
        with self._lock:
            generation = self._generation
        state, account = self._probe(generation)
        return {"manager": self.manager, "state": state, "account": account if state == "connected" else None}

    def list_items(self) -> list[dict]:
        return self._items(None)

    def search(self, origin: str) -> list[dict]:
        target = _origin(origin)
        if target is None:
            raise ValueError("origin must be an exact https origin")
        return self._items(target)

    def disconnect(self) -> None:
        """세대를 올려 이전 호출의 늦은 결과·itemRef·계정 고정을 모두 무효로 만든다."""
        with self._lock:
            self._generation += 1
            self._pinned = None
            self._refs.clear()
            self._by_raw.clear()
        log.info("vault manager disconnected: %s", self.manager)

    # -- 내부 -----------------------------------------------------------------------------------------------
    def _config(self) -> Path | None:
        """직원 홈과 전용 설정 폴더가 실행 사용자 전용인지 매번 확인한다."""
        home = self._home
        try:
            if (not home.is_absolute() or ".." in home.parts or home.name != self.profile
                    or home.parent.name != "profiles" or home.resolve(strict=True) != home):
                return None
            directory = home / _CONFIG[self.manager][1]
            for info in (home.lstat(), directory.lstat()):
                if not stat.S_ISDIR(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o077:
                    return None
            return directory
        except (OSError, RuntimeError, ValueError):
            return None

    def _env(self, directory: Path) -> dict:
        variable = _CONFIG[self.manager][0]
        env = {"HOME": str(self._home), "HERMES_HOME": str(self._home), variable: str(directory),
               "PATH": f"{self._binary.parent}:/usr/bin:/bin", "LC_ALL": "C"}
        if self.manager == "onepassword":
            env["OP_BIOMETRIC_UNLOCK_ENABLED"] = "false"
        if self._session is not None:
            token = self._session()
            if isinstance(token, bytearray) and token:
                try:
                    # 세션 토큰은 CLI가 문서로 요구하는 환경 변수로만 넘긴다. 기록하지 않는다.
                    if self.manager == "bitwarden":
                        env["BW_SESSION"] = token.decode("ascii")
                    elif self._account and _ENV_NAME.fullmatch(self._account):
                        env[f"OP_SESSION_{self._account}"] = token.decode("ascii")
                except UnicodeDecodeError:
                    pass
                finally:
                    _wipe(token)
        return env

    def _argv(self, *args: str) -> list[str]:
        argv = [str(self._binary), *args]
        if self.manager == "onepassword" and self._account:
            argv += ["--account", self._account]
        if self.manager == "bitwarden":
            argv.append("--nointeraction")
        return argv

    def _run(self, args: list[str], limit: int) -> CliResult | str:
        """CLI를 한 번 실행한다. 실패면 상태 단어를 돌려준다. 값·출력은 기록하지 않는다."""
        directory = self._config()
        if directory is None:
            return "error"
        if not self._binary.is_absolute() or not self._binary.is_file():
            return "missing"
        started = self._clock()
        try:
            result = self._runner(self._argv(*args), env=self._env(directory), cwd=str(directory),
                                  timeout=self._timeout, limit=limit)
        except FileNotFoundError:
            return "missing"
        except Exception:
            return "error"
        if self._clock() - started > self._timeout:
            _wipe(result.stdout)
            _wipe(result.stderr)
            return "error"
        return result

    def _account_hash(self, *parts: str) -> str:
        digest = hmac.new(_SALT, "\0".join((self.manager, self.profile, *parts)).encode(), hashlib.sha256)
        return "acct_" + digest.hexdigest()[:24]

    def _classify_error(self, stderr: bytearray) -> str:
        text = _text(stderr)
        _wipe(stderr)
        if "session expired" in text or "session has expired" in text or "invalid session" in text:
            return "reauth_required"
        if "locked" in text:
            return "locked"
        if ("not logged in" in text or "not currently signed in" in text or "not signed in" in text
                or "no account found" in text or "no accounts configured" in text):
            return "signed_out"
        return "error"

    def _identity(self, result: CliResult) -> tuple[str, str | None]:
        """상태 명령 출력에서 (상태, 계정 해시)를 얻는다. 원문 식별자는 이 함수 밖으로 나가지 않는다."""
        if result.returncode:
            return self._classify_error(result.stderr), None
        _wipe(result.stderr)
        try:
            data = json.loads(result.stdout)
        except (ValueError, RecursionError):
            return "error", None
        finally:
            _wipe(result.stdout)
        if not isinstance(data, dict):
            return "error", None
        if self.manager == "onepassword":
            user, account = data.get("user_uuid"), data.get("account_uuid")
            if not all(isinstance(v, str) and _IDENT.fullmatch(v) for v in (user, account)):
                return "error", None
            server = ""
        else:
            state = data.get("status")
            if state == "unauthenticated":
                return "signed_out", None
            user, server = data.get("userId"), data.get("serverUrl") or ""
            if state not in ("locked", "unlocked") or not isinstance(user, str) or not _IDENT.fullmatch(user):
                return "error", None
            if not isinstance(server, str):
                return "error", None
            if state == "locked":
                return "locked", None
            account = ""
        if self._expected_user is not None and not hmac.compare_digest(user, self._expected_user):
            return "reauth_required", None
        return "connected", self._account_hash(user, account, server)

    def _probe(self, generation: int) -> tuple[str, str | None]:
        result = self._run(["whoami", "--format=json"] if self.manager == "onepassword" else ["status"], _ERR_LIMIT)
        if isinstance(result, str):
            state, account = result, None
        else:
            state, account = self._identity(result)
        with self._lock:
            if generation != self._generation:
                return "signed_out", None  # 연결 해제 뒤 도착한 결과
            if state == "connected":
                if self._pinned is None:
                    self._pinned = account
                elif self._pinned != account:
                    # 연결 중 계정이 바뀌었다. 이전 참조를 모두 폐기하고 재인증을 요구한다.
                    self._generation += 1
                    self._refs.clear()
                    self._by_raw.clear()
                    state, account = "reauth_required", None
            elif state == "signed_out" and self._pinned is not None:
                state = "reauth_required"
        if state != "connected":
            log.info("vault manager state: %s %s", self.manager, state)
        return state, account

    def _ready(self) -> tuple[int, str]:
        with self._lock:
            generation = self._generation
        state, account = self._probe(generation)
        if state != "connected" or account is None:
            raise ManagerUnavailable(state)
        return generation, account

    def _list_args(self, target: tuple[str, int] | None) -> list[str]:
        if self.manager == "onepassword":
            args = ["item", "list", "--categories", "Login", "--format=json"]
            if self._scope:
                args += ["--vault", self._scope]
            return args
        args = ["list", "items"]
        if target is not None:
            args += ["--search", target[0]]
        if self._scope:
            args += ["--collectionid", self._scope]
        return args

    def _rows(self, data) -> list[tuple[str, str | None, str, list]]:
        """(원 ID, 금고 ID, 라벨, URL 목록). 비밀 필드는 읽지 않는다."""
        rows = []
        if not isinstance(data, list):
            raise ValueError
        for item in data:
            if not isinstance(item, dict) or not isinstance(item.get("id"), str) or not _IDENT.fullmatch(item["id"]):
                continue
            if self.manager == "onepassword":
                vault = item.get("vault")
                vault_id = vault.get("id") if isinstance(vault, dict) else None
                if item.get("category") != "LOGIN" or not isinstance(vault_id, str) or not _IDENT.fullmatch(vault_id):
                    continue
                if self._scope and vault_id != self._scope:
                    continue
                urls = [u.get("href") for u in item.get("urls") or [] if isinstance(u, dict)]
                rows.append((item["id"], vault_id, _label(item.get("title")), urls))
            else:
                login = item.get("login")
                if item.get("type") != 1 or not isinstance(login, dict):
                    continue
                if self._scope and self._scope not in (item.get("collectionIds") or []):
                    continue
                urls = [u.get("uri") for u in login.get("uris") or [] if isinstance(u, dict)]
                rows.append((item["id"], None, _label(item.get("name")), urls))
        return rows

    def _items(self, target: tuple[str, int] | None) -> list[dict]:
        generation, account = self._ready()
        result = self._run(self._list_args(target), _LIST_LIMIT)
        if isinstance(result, str):
            raise ManagerUnavailable(result)
        if result.returncode:
            _wipe(result.stdout)
            raise ManagerUnavailable(self._classify_error(result.stderr))
        _wipe(result.stderr)
        try:
            rows = self._rows(json.loads(result.stdout))
        except (ValueError, RecursionError, TypeError, AttributeError):
            raise ManagerUnavailable("error") from None
        finally:
            # Bitwarden 목록 출력에는 비밀 필드가 섞여 있다. 파싱 직후 버퍼를 덮어쓴다.
            _wipe(result.stdout)
        found = []
        for raw_id, vault, label, urls in rows:
            origins = [o for o in map(_item_origin, urls) if o is not None]
            if target is not None:
                if target not in origins:
                    continue
                origin = target
            else:
                origin = origins[0] if origins else None
            found.append((raw_id, vault, label, origin))
        items = []
        with self._lock:
            if generation != self._generation or account != self._pinned:
                raise ManagerUnavailable("signed_out")  # 연결 해제·계정 교체 이전에 시작한 호출
            for raw_id, vault, label, origin in found:
                key = (raw_id, vault)
                ref = self._by_raw.get(key)
                if ref is None:
                    ref = PREFIX[self.manager] + secrets.token_urlsafe(18)
                    self._by_raw[key] = ref
                    self._refs[ref] = _Entry(generation, account, raw_id, vault)
                items.append({"itemRef": ref, "label": label, "origin": _origin_text(origin) if origin else ""})
        return items

    def _field_args(self, entry: _Entry, field: str) -> list[str]:
        if self.manager == "onepassword":
            if field == "totp":
                return ["item", "get", entry.raw_id, "--vault", entry.vault, "--otp"]
            return ["item", "get", entry.raw_id, "--vault", entry.vault, "--fields", f"label={field}", "--reveal"]
        return ["get", field, entry.raw_id]

    def read_field(self, item_ref: str, field: str) -> bytearray | None:
        if field not in FIELDS or not isinstance(item_ref, str):
            return None
        with self._lock:
            entry = self._refs.get(item_ref)
        if entry is None:
            return None
        try:
            generation, account = self._ready()
        except ManagerUnavailable:
            return None
        if generation != entry.generation or account != entry.account:
            return None
        result = self._run(self._field_args(entry, field), _FIELD_LIMIT)
        if isinstance(result, str):
            return None
        value = result.stdout
        if result.returncode:
            _wipe(value)
            log.info("vault manager read failed: %s %s", self.manager, self._classify_error(result.stderr))
            return None
        _wipe(result.stderr)
        if value.endswith(b"\r\n"):
            del value[-2:]
        elif value.endswith(b"\n"):
            del value[-1:]
        with self._lock:
            current = self._refs.get(item_ref) is entry and self._generation == generation
        if not current or not value:
            _wipe(value)
            return None
        return value


# -- read_field 고정 규약(plan 6.1) ---------------------------------------------------------------------------
_REGISTRY: dict[tuple[str, str], ManagerCLI] = {}
_REGISTRY_LOCK = Lock()


def register(cli: ManagerCLI) -> None:
    """read_field가 찾을 직원·관리자 연결을 등록한다. 같은 조합은 새 객체로 교체한다."""
    if not isinstance(cli, ManagerCLI):
        raise TypeError("ManagerCLI required")
    with _REGISTRY_LOCK:
        _REGISTRY[(cli.manager, cli.profile)] = cli


def unregister(manager: str, profile: str) -> None:
    with _REGISTRY_LOCK:
        cli = _REGISTRY.pop((manager, profile), None)
    if cli is not None:
        cli.disconnect()


def read_field(manager: str, profile: str, item_ref: str, field: str) -> bytearray | None:
    """등록된 직원 연결에서 단일 필드를 읽는다. 계정 불일치·잠김·재인증 필요·다른 직원 참조면 None."""
    if manager not in PREFIX or not isinstance(item_ref, str) or not item_ref.startswith(PREFIX[manager]):
        return None
    with _REGISTRY_LOCK:
        cli = _REGISTRY.get((manager, profile))
    if cli is None:
        return None
    try:
        return cli.read_field(item_ref, field)
    except Exception:
        log.info("vault manager read failed: %s error", manager)
        return None


__all__ = ["ManagerCLI", "ManagerUnavailable", "CliResult", "STATES", "FIELDS", "PREFIX",
           "run_cli", "register", "unregister", "read_field"]
