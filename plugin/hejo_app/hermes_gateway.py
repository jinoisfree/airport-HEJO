"""Hermes 공유 게이트웨이 연결 계층(계약 1.5·1.7절): 프로필마다 `/api/ws`(`hermes-gateway-v1`) 연결 하나를 연다.

- 연결은 그 프로필의 `HERMES_HOME`으로 실행한 `hermes gateway attach --json`(argv는 공개 `hermes_cli.chat_launch.hermes_command`)이
  준 주소·1회용 티켓으로 붙는다. `--start`·`--recover`는 쓰지 않는다(macOS에서 서비스 관리자를 부를 수 있다). 티켓·URL·attach
  출력은 로그에 남기지 않는다.
- 붙은 뒤 `gateway.ready`를 받고 `client.capabilities`·`runtime.describe`를 보낸다. 선언 파일(`hermes_surface.json`)의 필수 기능이
  없으면 그 연결로는 세션을 만들지 않는다(`HermesUnavailable`, 사유 `hermes_incompatible`). 결과는 `HermesCompat`이 모아
  `GET /health`의 `hermes`로 보인다.
- 연결 계층은 자기 스레드의 이벤트 루프에서 돈다. 동기 호출(`call`)은 그 루프에 넘겨 기다리고, 세션 이벤트는 구독한 쪽의
  콜백으로 넘긴다(콜백은 자기 루프로 옮길 책임을 진다). 소켓 하나당 읽기 작업 하나가 응답은 요청 id로, 이벤트는 `session_id`로 나눈다.
- 서버→클라이언트 요청(`sudo`·`secret` 등)은 HEJO가 처리하지 않으므로 즉시 `-32601`로 답한다(에이전트가 기다리지 않게).

Hermes 모듈은 함수 안에서만 지연 import한다(`hermes_cli.chat_launch`, `hermes_constants`).
"""

from __future__ import annotations

import asyncio
import itertools
import json
import logging
import os
import subprocess
import threading
from concurrent.futures import Future
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, Callable

from .runner import HermesError, HermesUnavailable, HermesUnsupported

GATEWAY_PROTOCOL = "hermes-gateway-v1"
ATTACH_TIMEOUT_SECONDS = 30.0      # `hermes gateway attach --json` 한 번(발견·티켓 발급 각 5초 + 프로세스 기동)
CONNECT_TIMEOUT_SECONDS = 15.0     # WebSocket 연결과 `gateway.ready`
RPC_TIMEOUT_SECONDS = 120.0        # 요청 하나의 응답 대기
GATEWAY_RECONNECT_ATTEMPTS = 3     # 턴 도중 끊긴 연결을 다시 붙는 최대 횟수(계약 2절). 넘으면 그 턴을 실패로 끝낸다
RECONNECT_BACKOFF_SECONDS = (0.5, 1.0, 2.0)
UNKNOWN_METHOD = -32601
SURFACE_PATH = Path(__file__).with_name("hermes_surface.json")

log = logging.getLogger("hejo_app")
# WebSocket 라이브러리의 디버그 기록은 핸드셰이크 헤더(티켓이 든 하위 프로토콜)를 남긴다. 티켓을 기록하지 않도록 이 연결의 기록기는 경고 이상만 낸다.
_ws_log = logging.getLogger("hejo_app.gateway_ws")
_ws_log.setLevel(logging.WARNING)


def load_surface() -> dict[str, Any]:
    """선언 파일(계약 1.7절). 플러그인 폴더 안의 파일이라 읽지 못하면 설치 결함이다(예외 그대로)."""
    return json.loads(SURFACE_PATH.read_text(encoding="utf-8"))


class RpcError(HermesError):
    """게이트웨이가 요청을 거절함. `code`(JSON-RPC 코드)·`reason`(`data.reason`)·`data`를 가진다. 값·경로는 메시지에 넣지 않는다."""

    def __init__(self, method: str, code: Any, reason: str | None, message: str, data: dict[str, Any] | None = None):
        super().__init__(f"{method}: {reason or message} ({code})")
        self.method = method
        self.code = code
        self.reason = reason or None
        self.data = data or {}

    @property
    def unknown_method(self) -> bool:
        return self.code == UNKNOWN_METHOD


def unavailable(message: str, reason: str) -> HermesUnavailable:
    exc = HermesUnavailable(message)
    exc.reason = reason
    return exc


# -- attach ------------------------------------------------------------------------------------------------------
@dataclass(frozen=True)
class AttachInfo:
    url: str
    protocols: tuple[str, ...]


def profile_home(profile: str) -> Path:
    """프로필 이름 → 그 프로필의 `HERMES_HOME`(공개 `hermes_constants`). `default`는 루트 홈이다."""
    try:
        from hermes_constants import PROFILE_ID_RE, get_default_hermes_root  # type: ignore[import-not-found]
    except ImportError as exc:
        raise unavailable("Hermes를 import할 수 없습니다.", "hermes_import_failed") from exc
    root = Path(get_default_hermes_root())
    if profile == "default":
        return root
    if not PROFILE_ID_RE.match(profile):
        raise HermesError("프로필 이름이 Hermes 규칙에 맞지 않습니다.")
    return root / "profiles" / profile


def attach_with_cli(profile: str) -> AttachInfo:
    """그 프로필의 `HERMES_HOME`으로 `hermes gateway attach --json`을 실행한다. 출력(티켓 포함)은 기록하지 않는다."""
    try:
        from hermes_cli.chat_launch import hermes_command  # type: ignore[import-not-found]
    except ImportError as exc:
        raise unavailable("Hermes를 import할 수 없습니다.", "hermes_import_failed") from exc
    env = dict(os.environ)
    env["HERMES_HOME"] = str(profile_home(profile))
    try:
        done = subprocess.run(hermes_command(["gateway", "attach", "--json"]), capture_output=True, text=True,
                              timeout=ATTACH_TIMEOUT_SECONDS, env=env, check=False)
    except (OSError, subprocess.TimeoutExpired) as exc:
        raise unavailable("Hermes 게이트웨이에 붙지 못했습니다.", f"attach_{type(exc).__name__}") from exc
    try:
        data = json.loads(done.stdout.strip().splitlines()[-1]) if done.stdout.strip() else {}
    except (ValueError, IndexError):
        data = {}
    url, protocols = data.get("url"), data.get("protocols")
    if done.returncode != 0 or not isinstance(url, str) or not isinstance(protocols, list) or not protocols:
        state = data.get("state") if isinstance(data.get("state"), str) else "attach_failed"
        code = data.get("reason_code") if isinstance(data.get("reason_code"), str) else "none"
        # 사유는 Hermes의 유한한 판정 코드뿐이다(티켓·경로·출력 본문은 담지 않는다)
        raise unavailable(f"Hermes 게이트웨이가 준비되지 않았습니다({state}/{code}, 종료 {done.returncode}).", f"gateway_{state}")
    if protocols[0] != GATEWAY_PROTOCOL:
        raise unavailable("Hermes 게이트웨이 프로토콜이 다릅니다.", "hermes_incompatible")
    return AttachInfo(url=url, protocols=tuple(str(p) for p in protocols))


# -- 호환 확인 결과 ------------------------------------------------------------------------------------------------
class HermesCompat:
    """실행 중 호환 확인 결과(계약 6절 `GET /health`의 `hermes`). 모든 메서드는 스레드 안전하다."""

    READER_INCOMPATIBLE = ("hermes_import_failed", "hermes_api_changed")

    def __init__(self, surface: dict[str, Any] | None = None) -> None:
        self._surface = surface if surface is not None else load_surface()
        self._lock = threading.Lock()
        self._import_missing: list[str] = []
        self._profiles: dict[str, list[str]] = {}
        self._reader_reason: str | None = None
        self._version: str | None = None

    @property
    def surface(self) -> dict[str, Any]:
        return self._surface

    def check_imports(self) -> list[str]:
        """필수 공개 import가 실제로 있는지 본다(모듈을 import하고 이름을 찾는다). 빠진 것의 목록을 돌려주고 기억한다."""
        import importlib

        missing: list[str] = []
        for item in self._surface.get("imports", []):
            if not item.get("required", True):
                continue
            label = f"import:{item['module']}" + (f":{item['name']}" if item.get("name") else "")
            try:
                module = importlib.import_module(item["module"])
                if item.get("name") and not hasattr(module, item["name"]):
                    missing.append(label)
            except Exception:  # noqa: BLE001 - 어떤 import 실패든 '빠짐'이다
                missing.append(label)
        with self._lock:
            self._import_missing = missing
        return missing

    def check_describe(self, profile: str, describe: dict[str, Any]) -> list[str]:
        """`runtime.describe` 결과와 선언 파일의 필수 기능·세션 출처를 대조한다. 빠진 것의 목록을 돌려주고 기억한다."""
        gateway = self._surface.get("gateway", {})
        caps = set(describe.get("capabilities") or [])
        missing = [f"capability:{c}" for c in gateway.get("required_capabilities", []) if c not in caps]
        sources = (describe.get("session_create") or {}).get("sources") or []
        source = gateway.get("session_source", "gui")
        if source not in sources:
            missing.append(f"session_source:{source}")
        with self._lock:
            self._profiles[profile] = missing
        return missing

    def imports_missing(self) -> list[str]:
        with self._lock:
            return list(self._import_missing)

    def note_method_missing(self, profile: str, method: str) -> None:
        with self._lock:
            entry = self._profiles.setdefault(profile, [])
            if f"method:{method}" not in entry:
                entry.append(f"method:{method}")

    def note_version(self, version: Any) -> None:
        if isinstance(version, str) and version.strip():
            with self._lock:
                self._version = version.strip()

    def note_reader(self, reason: str | None) -> None:
        with self._lock:
            self._reader_reason = reason

    def read_version(self) -> None:
        """공개 `hermes_cli.version_info.hermes_user_agent()`의 버전 부분(`<제품>/<버전>`). 못 읽으면 그대로 둔다."""
        try:
            from hermes_cli.version_info import hermes_user_agent  # type: ignore[import-not-found]

            agent = str(hermes_user_agent())
        except Exception:  # noqa: BLE001 - 버전은 보조 정보다
            return
        if "/" in agent:
            version = agent.split("/", 1)[1].strip()
            if version and version != "unknown":
                self.note_version(version)

    def report(self) -> dict[str, Any]:
        with self._lock:
            missing = list(self._import_missing)
            for profile in sorted(self._profiles):
                missing += [m for m in self._profiles[profile] if m not in missing]
            reader = self._reader_reason
            if reader:
                missing.append(f"customer_reader:{reader}")
            surface_missing = [m for m in missing if not m.startswith("customer_reader:")]
            if surface_missing or (reader in self.READER_INCOMPATIBLE):
                status = "incompatible"
            elif not self._profiles:
                status = "unknown"
            else:
                status = "ok"
            return {"status": status, "version": self._version, "missing": missing}


# -- 연결 --------------------------------------------------------------------------------------------------------
@dataclass
class SessionState:
    """한 연결에서 본 세션 하나의 상태. `effective_id`는 그 연결에서 호출에 쓰는 id(스냅숏의 `session_id`)다."""

    effective_id: str
    replay_epoch: str | None = None
    last_seq: int = 0
    revision: int | None = None
    generation: int | None = None
    subscribed: bool = False
    sinks: list[Callable[[dict[str, Any]], None]] = field(default_factory=list)


def _int(value: Any) -> int | None:
    return value if isinstance(value, int) and not isinstance(value, bool) else None


class Connection:
    """프로필 하나의 WebSocket. 이 객체의 메서드는 연결 계층 루프 안에서만 부른다."""

    def __init__(self, profile: str, ws: Any) -> None:
        self.profile = profile
        self.ws = ws
        self.alive = True
        self.describe: dict[str, Any] = {}
        self._ids = itertools.count(1)
        self._pending: dict[int, asyncio.Future] = {}
        self.sessions: dict[str, SessionState] = {}    # 저장 id → 상태
        self._by_effective: dict[str, SessionState] = {}
        self._reader: asyncio.Task | None = None

    def start_reader(self) -> None:
        self._reader = asyncio.get_running_loop().create_task(self._read())

    async def request(self, method: str, params: dict[str, Any], timeout: float = RPC_TIMEOUT_SECONDS) -> Any:
        if not self.alive:
            raise unavailable("Hermes 게이트웨이 연결이 끊겼습니다.", "gateway_disconnected")
        rid = next(self._ids)
        fut: asyncio.Future = asyncio.get_running_loop().create_future()
        self._pending[rid] = fut
        try:
            await self.ws.send(json.dumps({"jsonrpc": "2.0", "id": rid, "method": method, "params": params}, ensure_ascii=False))
            frame = await asyncio.wait_for(fut, timeout)
        except asyncio.TimeoutError:
            raise unavailable(f"Hermes 응답 시간 초과: {method}", "rpc_timeout") from None
        except HermesUnavailable:
            raise
        except Exception as exc:  # noqa: BLE001 - 보내기 실패는 연결 실패다
            if isinstance(exc, HermesError):
                raise
            raise unavailable("Hermes 게이트웨이 연결이 끊겼습니다.", f"send_{type(exc).__name__}") from exc
        finally:
            self._pending.pop(rid, None)
        if "error" in frame:
            err = frame.get("error") or {}
            data = err.get("data") if isinstance(err.get("data"), dict) else {}
            raise RpcError(method, err.get("code"), data.get("reason"), str(err.get("message") or "error"), data)
        return frame.get("result")

    def state(self, stored_id: str) -> SessionState | None:
        return self.sessions.get(stored_id)

    def bind(self, stored_id: str, snapshot: dict[str, Any]) -> SessionState:
        """`session.create`·`session.resume` 스냅숏으로 세션 상태를 (다시) 정한다. 이 연결은 그 세션을 구독한다."""
        effective = str(snapshot.get("session_id") or stored_id)
        state = self.sessions.get(stored_id)
        if state is None:
            state = SessionState(effective_id=effective)
            self.sessions[stored_id] = state
        state.effective_id = effective
        state.subscribed = True
        epoch = snapshot.get("replay_epoch")
        if isinstance(epoch, str):
            if epoch != state.replay_epoch:
                state.last_seq = 0
            state.replay_epoch = epoch
        seq = _int(snapshot.get("last_sequence"))
        if seq is not None:
            state.last_seq = max(state.last_seq, seq)
        state.revision = _int(snapshot.get("revision")) if _int(snapshot.get("revision")) is not None else state.revision
        gen = _int(snapshot.get("execution_generation"))
        if gen is not None:
            state.generation = gen
        self._by_effective[effective] = state
        return state

    def note_fence(self, stored_id: str, result: Any) -> None:
        """`session.mutate` 결과·거절 `data`의 `revision`·`execution_generation`을 기억한다."""
        state = self.sessions.get(stored_id)
        if state is None or not isinstance(result, dict):
            return
        if _int(result.get("revision")) is not None:
            state.revision = result["revision"]
        if _int(result.get("execution_generation")) is not None:
            state.generation = result["execution_generation"]

    def accept_event(self, params: dict[str, Any]) -> tuple[SessionState | None, bool]:
        """이벤트 하나를 세션 상태에 반영한다. (상태, 새 이벤트인지). 같은 `seq`를 두 번 받으면 새 이벤트가 아니다."""
        state = self._by_effective.get(str(params.get("session_id") or ""))
        if state is None:
            return None, False
        seq = _int(params.get("seq"))
        epoch = params.get("replay_epoch")
        if isinstance(epoch, str) and epoch != state.replay_epoch:
            state.replay_epoch, state.last_seq = epoch, 0
        if seq is not None:
            if seq <= state.last_seq:
                return state, False
            state.last_seq = seq
        gen = _int(params.get("execution_generation"))
        payload = params.get("payload") if isinstance(params.get("payload"), dict) else {}
        if gen is None and params.get("type") == "session.info":
            gen = _int(payload.get("execution_generation"))
        if gen is not None:
            state.generation = gen
        if params.get("type") == "session.info" and _int(payload.get("revision")) is not None:
            state.revision = payload["revision"]
        return state, True

    async def _read(self) -> None:
        try:
            async for raw in self.ws:
                try:
                    frame = json.loads(raw)
                except ValueError:
                    continue
                if not isinstance(frame, dict):
                    continue
                if "id" in frame and ("result" in frame or "error" in frame) and "method" not in frame:
                    fut = self._pending.get(frame["id"]) if isinstance(frame["id"], int) else None
                    if fut is not None and not fut.done():
                        fut.set_result(frame)
                    continue
                if frame.get("method") == "event":
                    params = frame.get("params") if isinstance(frame.get("params"), dict) else {}
                    state, fresh = self.accept_event(params)
                    if state is not None and fresh:
                        for sink in list(state.sinks):
                            sink(params)
                    continue
                if "id" in frame and isinstance(frame.get("method"), str):  # 서버→클라이언트 요청: HEJO는 답하지 않는다
                    await self.ws.send(json.dumps({"jsonrpc": "2.0", "id": frame["id"], "error": {
                        "code": UNKNOWN_METHOD, "message": "not handled by this client"}}))
        except Exception:  # noqa: BLE001 - 끊김은 아래에서 한 번에 알린다
            pass
        finally:
            self.close_now()

    def close_now(self) -> None:
        if not self.alive:
            return
        self.alive = False
        for fut in self._pending.values():
            if not fut.done():
                fut.set_exception(unavailable("Hermes 게이트웨이 연결이 끊겼습니다.", "gateway_disconnected"))
        for state in self.sessions.values():
            state.subscribed = False
            for sink in list(state.sinks):
                sink({"type": "_disconnected"})


class GatewayPool:
    """프로필별 연결을 필요할 때 열고 끊기면 다음 호출에서 새 티켓으로 다시 연다(계약 1.5절)."""

    def __init__(self, attach: Callable[[str], AttachInfo] | None = None, compat: HermesCompat | None = None) -> None:
        self._attach = attach or attach_with_cli
        self.compat = compat or HermesCompat()
        self._loop: asyncio.AbstractEventLoop | None = None
        self._thread: threading.Thread | None = None
        self._start_lock = threading.Lock()
        self._conns: dict[str, Connection] = {}
        self._locks: dict[str, asyncio.Lock] = {}

    # -- 루프 ------------------------------------------------------------------------------------------------
    def _ensure_loop(self) -> asyncio.AbstractEventLoop:
        with self._start_lock:
            if self._loop is None:
                loop = asyncio.new_event_loop()
                thread = threading.Thread(target=loop.run_forever, name="hejo-gateway", daemon=True)
                thread.start()
                self._loop, self._thread = loop, thread
            return self._loop

    def submit(self, coro: Any) -> Future:
        return asyncio.run_coroutine_threadsafe(coro, self._ensure_loop())

    def run(self, coro: Any, timeout: float = RPC_TIMEOUT_SECONDS + ATTACH_TIMEOUT_SECONDS + CONNECT_TIMEOUT_SECONDS) -> Any:
        """연결 계층 루프에서 `coro`를 돌리고 결과를 기다린다(동기 호출용). 그 루프 스레드에서 부르면 안 된다."""
        return self.submit(coro).result(timeout)

    async def wait(self, coro: Any) -> Any:
        """호출한 쪽 이벤트 루프에서 연결 계층 루프의 `coro`를 기다린다."""
        return await asyncio.wrap_future(self.submit(coro))

    def close(self) -> None:
        loop = self._loop
        if loop is None:
            return

        async def _close() -> None:
            for conn in list(self._conns.values()):
                try:
                    await conn.ws.close()
                except Exception:  # noqa: BLE001 - 닫기 실패는 무시한다
                    pass
                conn.close_now()

        try:
            asyncio.run_coroutine_threadsafe(_close(), loop).result(5)
        except Exception:  # noqa: BLE001
            pass
        loop.call_soon_threadsafe(loop.stop)

    # -- 연결 ------------------------------------------------------------------------------------------------
    async def connection(self, profile: str) -> Connection:
        lock = self._locks.setdefault(profile, asyncio.Lock())
        async with lock:
            conn = self._conns.get(profile)
            if conn is not None and conn.alive:
                return conn
            conn = await self._open(profile)
            self._conns[profile] = conn
            return conn

    async def _open(self, profile: str) -> Connection:
        import websockets  # Hermes 환경에 있는 WebSocket 라이브러리(plugin/pyproject.toml에 선언)

        if self.compat.imports_missing():
            raise unavailable("Hermes에 HEJO가 쓰는 공개 이름이 없습니다.", "hermes_incompatible")
        info = await asyncio.get_running_loop().run_in_executor(None, self._attach, profile)
        try:
            ws = await asyncio.wait_for(
                websockets.connect(info.url, subprotocols=list(info.protocols), max_size=None, open_timeout=CONNECT_TIMEOUT_SECONDS,
                                   logger=_ws_log),
                CONNECT_TIMEOUT_SECONDS)
        except Exception as exc:  # noqa: BLE001 - 연결 실패의 종류만 남긴다
            raise unavailable("Hermes 게이트웨이에 연결하지 못했습니다.", f"connect_{type(exc).__name__}") from exc
        if ws.subprotocol != GATEWAY_PROTOCOL:
            await ws.close()
            raise unavailable("Hermes 게이트웨이가 hermes-gateway-v1을 고르지 않았습니다.", "hermes_incompatible")
        try:
            first = json.loads(await asyncio.wait_for(ws.recv(), CONNECT_TIMEOUT_SECONDS))
        except Exception as exc:  # noqa: BLE001
            await ws.close()
            raise unavailable("Hermes 게이트웨이가 준비되지 않았습니다.", f"ready_{type(exc).__name__}") from exc
        if not (isinstance(first, dict) and (first.get("params") or {}).get("type") == "gateway.ready"):
            await ws.close()
            raise unavailable("Hermes 게이트웨이의 첫 프레임이 gateway.ready가 아닙니다.", "hermes_incompatible")
        conn = Connection(profile, ws)
        conn.start_reader()
        try:
            try:  # 선택 표면(장부 undecided): 없으면 서버 요청 알림만 빠진다(HEJO는 서버 요청을 처리하지 않는다)
                await conn.request("client.capabilities", {"server_requests": True})
            except RpcError as exc:
                if not exc.unknown_method:
                    raise
            describe = await conn.request("runtime.describe", {})
        except RpcError as exc:
            await ws.close()
            if exc.unknown_method:
                self.compat.note_method_missing(profile, exc.method)
            raise unavailable("Hermes 게이트웨이가 HEJO가 쓰는 기능을 갖추지 않았습니다.", "hermes_incompatible") from exc
        conn.describe = describe if isinstance(describe, dict) else {}
        if self.compat.check_describe(profile, conn.describe):
            await ws.close()
            conn.close_now()
            raise unavailable("Hermes 게이트웨이가 HEJO가 쓰는 기능을 갖추지 않았습니다.", "hermes_incompatible")
        return conn

    async def rpc(self, profile: str, method: str, params: dict[str, Any], timeout: float = RPC_TIMEOUT_SECONDS) -> Any:
        conn = await self.connection(profile)
        try:
            return await conn.request(method, params, timeout)
        except RpcError as exc:
            if exc.unknown_method:
                if self._required(method):
                    self.compat.note_method_missing(profile, method)
                    raise unavailable("Hermes 게이트웨이에 필요한 메서드가 없습니다.", "hermes_incompatible") from exc
                raise HermesUnsupported(f"{method}: 이 Hermes에서 지원하지 않습니다.") from exc
            raise

    def call(self, profile: str, method: str, params: dict[str, Any], timeout: float = RPC_TIMEOUT_SECONDS) -> Any:
        return self.run(self.rpc(profile, method, params, timeout))

    def _required(self, method: str) -> bool:
        for item in self.compat.surface.get("gateway", {}).get("methods", []):
            if item.get("name") == method:
                return bool(item.get("required", True))
        return True

    # -- 세션 ------------------------------------------------------------------------------------------------
    async def create_session(self, profile: str, request_id: str, cwd: str | None) -> tuple[str, dict[str, Any]]:
        conn = await self.connection(profile)
        parameters = set((conn.describe.get("session_create") or {}).get("parameters") or [])
        params: dict[str, Any] = {"source": self.compat.surface.get("gateway", {}).get("session_source", "gui"), "request_id": request_id}
        if cwd:
            params["cwd"] = cwd
        if "client" in parameters:
            params["client"] = {"name": "hejo"}
        snapshot = await self.rpc(profile, "session.create", params)
        snapshot = snapshot if isinstance(snapshot, dict) else {}
        stored = str(snapshot.get("session_id") or "")
        if not stored:
            raise HermesError("session.create: 세션 id가 없습니다.")
        conn.bind(stored, snapshot)
        self.compat.note_version((snapshot.get("info") or {}).get("version"))
        return stored, snapshot

    async def ensure_session(self, profile: str, stored_id: str, *, omit_messages: bool = True) -> tuple[Connection, SessionState, dict[str, Any] | None]:
        """그 연결이 세션을 구독하게 한다(아직이면 `session.resume`). (연결, 상태, 새로 받은 스냅숏 또는 None)."""
        conn = await self.connection(profile)
        state = conn.state(stored_id)
        if state is not None and state.subscribed:
            return conn, state, None
        snapshot = await self.rpc(profile, "session.resume", {"session_id": stored_id, "omit_messages": omit_messages})
        snapshot = snapshot if isinstance(snapshot, dict) else {}
        state = conn.bind(stored_id, snapshot)
        self.compat.note_version((snapshot.get("info") or {}).get("version"))
        return conn, state, snapshot

    async def subscribe(self, profile: str, stored_id: str, sink: Callable[[dict[str, Any]], None]) -> tuple[SessionState, dict[str, Any] | None]:
        conn, state, snapshot = await self.ensure_session(profile, stored_id)
        if sink not in state.sinks:
            state.sinks.append(sink)
        return state, snapshot

    async def unsubscribe(self, profile: str, stored_id: str, sink: Callable[[dict[str, Any]], None]) -> None:
        conn = self._conns.get(profile)
        state = conn.state(stored_id) if conn is not None else None
        if state is not None and sink in state.sinks:
            state.sinks.remove(sink)

    async def recover(self, profile: str, stored_id: str, sink: Callable[[dict[str, Any]], None]) -> dict[str, Any] | None:
        """끊긴 뒤 다시 붙는다: 새 티켓 → `session.events.since`(놓친 이벤트) → `session.resume`(그 뒤 따라잡기 프레임).

        구독 콜백을 먼저 붙이고 놓친 이벤트를 차례대로 그 콜백에 넘긴다. resume 중에 서버가 다시 쓰는 따라잡기 프레임은 같은 `seq`면 버리고
        그 사이에 생긴 이벤트만 넘긴다(순서·중복 없음). 놓친 이벤트를 받을 수 없으면(`snapshot_required`) 스냅숏을 돌려준다."""
        old = self._conns.get(profile)
        old_state = old.state(stored_id) if old is not None else None
        last_seq = old_state.last_seq if old_state else 0
        epoch = old_state.replay_epoch if old_state else None
        conn = await self.connection(profile)
        state = conn.sessions.setdefault(stored_id, SessionState(effective_id=old_state.effective_id if old_state else stored_id))
        state.last_seq, state.replay_epoch = last_seq, epoch
        conn._by_effective[state.effective_id] = state  # noqa: SLF001 - 같은 모듈
        if sink not in state.sinks:
            state.sinks.append(sink)
        snapshot_needed = True
        if epoch:
            since = await self.rpc(profile, "session.events.since", {"session_id": state.effective_id, "last_sequence": last_seq, "replay_epoch": epoch})
            if isinstance(since, dict) and not since.get("snapshot_required"):
                snapshot_needed = False
                for params in since.get("events") or []:
                    if isinstance(params, dict):
                        _, fresh = conn.accept_event(params)
                        if fresh:
                            sink(params)
        snapshot = await self.rpc(profile, "session.resume", {"session_id": stored_id, "omit_messages": not snapshot_needed})
        snapshot = snapshot if isinstance(snapshot, dict) else {}
        keep_seq = state.last_seq
        conn.bind(stored_id, snapshot)
        state.last_seq = max(state.last_seq, keep_seq)
        return snapshot if snapshot_needed else None

    async def mutate(self, profile: str, stored_id: str, request_id: str, operation: str, payload: dict[str, Any]) -> dict[str, Any]:
        """`session.mutate`. `revision_conflict`·`stale_generation`이면 거절 `data`의 새 값으로 한 번만 다시 보낸다."""
        conn, state, _ = await self.ensure_session(profile, stored_id)
        for attempt in range(2):
            params = {"session_id": state.effective_id, "request_id": f"{request_id}-{attempt}" if attempt else request_id,
                      "expected_revision": state.revision if state.revision is not None else 0, "operation": operation, "payload": payload}
            if state.generation is not None:
                params["expected_generation"] = state.generation
            try:
                result = await self.rpc(profile, "session.mutate", params)
            except RpcError as exc:
                if attempt == 0 and exc.reason in ("revision_conflict", "stale_generation"):
                    conn.note_fence(stored_id, exc.data)
                    continue
                raise
            result = result if isinstance(result, dict) else {}
            conn.note_fence(stored_id, result)
            return result
        raise HermesError("session.mutate: 다시 보내도 맞지 않습니다.")  # pragma: no cover - 위 루프가 올리거나 돌려준다
