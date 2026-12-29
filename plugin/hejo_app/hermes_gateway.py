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
- 게이트웨이 재시작(`hermes gateway restart`) 뒤에도 웹 서비스를 다시 켜지 않고 이어지도록, 다음 경우에 그 연결을 죽은 것으로 표시하고
  소켓을 닫는다(다음 호출이 새 티켓으로 다시 연다): 읽기 작업이 끊김을 봄, 소켓 상태가 열림이 아님, 보내기 실패, 응답 시간 초과
  (Hermes 자체 클라이언트도 '응답 없음'을 잃은 연결로 본다), Hermes의 재시작 거절(`runtime_draining`·`runtime_retired`: "다시 붙어라",
  접수된 것 없음). 세션에 묶이지 않은 요청은 보내지 못했거나 재시작 거절을 받았으면 새 연결로 한 번만 다시 보낸다.
- 새로 열기에 실패하면 상태로 남기지 않고 다음 호출이 다시 시도한다. 다만 같은 프로필에서 그 시도를 기다리던 호출들은 그 실패를
  그대로 받는다(동시에 몰린 호출이 attach를 줄줄이 다시 부르지 않게).
- 묶음 차례의 접수번호는 이벤트를 나눠 주기 전에 맞춘다(`joined_turns.py`).
- 세션의 이벤트는 턴의 수신 콜백(`sinks`)보다 먼저 `GatewayPool.on_event`에 한 번씩 간다(자동 차례를 듣는 곳, 계약 2절). 턴이 없는
  세션도 최근 `FOLLOW_UP_WATCH_HOURS`시간 안에 썼으면 프로필마다 하나인 감시 작업이 끊긴 연결을 다시 열어 놓친 이벤트를 이어 받는다.
  턴이 듣고 있는 세션의 복구는 `run_turn`이 한다. 세션의 수신 위치는 연결이 바뀌어도 pool이 들고 있고, 복구는 세션마다 하나씩만 한다.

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
import time
from concurrent.futures import Future
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, Callable, Sequence

from .constants import FOLLOW_UP_WATCH_HOURS
from .joined_turns import JoinedTurns
from .runner import HermesError, HermesUnavailable, HermesUnsupported

GATEWAY_PROTOCOL = "hermes-gateway-v1"
ATTACH_TIMEOUT_SECONDS = 30.0      # `hermes gateway attach --json` 한 번(발견·티켓 발급 각 5초 + 프로세스 기동)
CONNECT_TIMEOUT_SECONDS = 15.0     # WebSocket 연결과 `gateway.ready`
RPC_TIMEOUT_SECONDS = 120.0        # 요청 하나의 응답 대기
COMPRESS_TIMEOUT_SECONDS = 660.0   # 대화 압축 요청의 응답 대기(Hermes 데스크톱과 같은 값)
WATCH_BACKOFF_SECONDS = (1.0, 2.0, 5.0, 15.0, 30.0)  # 쉬는 세션 감시와 끊긴 턴이 다시 붙기 전 대기. 마지막 값이 상한이다
UNKNOWN_METHOD = -32601
SECRET_SOURCE = "tool"             # 시크릿 세션의 출처. Hermes의 과거 대화 검색에서 빠진다
NO_SECRET = "이 Hermes에서는 도구를 제한하거나 기록을 지울 수 없어 시크릿 대화를 시작하지 않았습니다."
# 세션 생성의 거절이 가리키는 칸 → 사용자에게 보일 이유
SECRET_REFUSED = {
    "toolsets": "이 직원의 Hermes 설정(agent.disabled_toolsets)이 되묻기나 검색을 막아 두어 시크릿 대화를 시작하지 않았습니다.",
    "request_id": "처음 열 때와 직원의 도구 설정이나 작업 폴더가 달라져 이 시크릿 대화를 시작하지 않았습니다. 새 시크릿 대화를 시작해 주세요.",
}
# Hermes가 "이 연결의 주인이 재시작 중이니 새로 붙어라"로 답하는 거절 사유(`hermes_cli.gateway_owner_restart.OWNER_RESTART_REASONS`와 같다).
OWNER_RESTART_REASONS = frozenset({"runtime_draining", "runtime_retired"})
SURFACE_PATH = Path(__file__).with_name("hermes_surface.json")

log = logging.getLogger("hejo_app")
# WebSocket 라이브러리의 디버그 기록은 핸드셰이크 헤더(티켓이 든 하위 프로토콜)를 남긴다. 티켓을 기록하지 않도록 이 연결의 기록기는 경고 이상만 낸다.
_ws_log = logging.getLogger("hejo_app.gateway_ws")
_ws_log.setLevel(logging.WARNING)


def _unique_fields(pairs):
    fields = {}
    for key, value in pairs:
        if key in fields:
            raise ValueError("duplicate frame field")
        fields[key] = value
    return fields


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
        self.message = message
        self.data = data or {}

    @property
    def unknown_method(self) -> bool:
        return self.code == UNKNOWN_METHOD

    @property
    def owner_restarting(self) -> bool:
        """이 연결의 게이트웨이 주인이 재시작 중이거나 물러났다(다시 붙으면 후임이 받는다, 접수된 것 없음)."""
        return self.reason in OWNER_RESTART_REASONS or self.message in OWNER_RESTART_REASONS

    @property
    def in_doubt(self) -> bool:
        """처리됐는지 알 수 없거나 잠시 뒤면 되는 거절: 재시작, 저장소 바쁨, 내부 오류(-32603), 새 연결이 아직 이 세션을 듣지 않음."""
        return (self.owner_restarting or self.reason == "storage_unavailable" or self.code == -32603
                or (self.reason == "permission_denied" and self.data.get("field") == "subscription"))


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
        self._mixed_versions = False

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
                current = version.strip()
                if self._version and self._version.removeprefix("v") != current.removeprefix("v"):
                    self._mixed_versions = True
                self._version = current

    def vault_versions_consistent(self) -> bool:
        # 한 직원의 세션 관측으로 다른 직원의 수정 조건을 바꾸지 않는다.
        with self._lock:
            return bool(self._version) and not self._mixed_versions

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
    """세션 구독 상태. 진행 중인 턴은 연결 교체 뒤에도 이 객체의 수신 위치와 호출용 `effective_id`를 이어 쓴다."""

    effective_id: str
    replay_epoch: str | None = None
    last_seq: int = 0
    vault_cursor: bool = False
    revision: int | None = None
    generation: int | None = None
    subscribed: bool = False
    sinks: list[Callable[[dict[str, Any]], None]] = field(default_factory=list)
    replay_idle: bool = False  # 재생 뒤 세션이 끝났으면 소비자는 큐를 비운 뒤 완료 누락을 판정한다.
    generation_lock: threading.Lock = field(default_factory=threading.Lock, init=False, repr=False, compare=False)
    generation_changes: int = field(default=0, init=False, compare=False)
    stored_id: str = ""
    lost: bool = False         # `on_event`에 `_disconnected`를 알렸고 아직 `_recovered`를 알리지 않았다
    needs_snapshot: bool = False  # 재생으로 잇지 못했고 아직 스냅숏으로 맞추지 못했다
    missed: dict[str, Any] | None = field(default=None, repr=False, compare=False)  # 듣는 턴이 아직 못 본, 빈틈을 맞춘 스냅숏(다른 호출이 받았어도 `recover()`가 준다)
    resumed_unseen: bool = False  # 턴이 아닌 호출이 다시 구독해, 다음 턴이 새 스냅숏(토큰 시작값·도구 진행 모드)을 아직 못 봤다
    gate: asyncio.Lock = field(default_factory=asyncio.Lock, repr=False, compare=False)  # 구독·복구는 세션마다 하나씩
    joined: JoinedTurns = field(default_factory=JoinedTurns, repr=False, compare=False)  # 묶음 차례의 접수번호를 임자의 것으로 맞춘다

    def successor(self) -> "SessionState":
        """다른 연결로 옮길 때 수신 위치만 잇는 새 상태. 옛 연결의 상태를 쥔 쪽(금고 등)은 계속 끊긴 것으로 본다."""
        return SessionState(self.effective_id, replay_epoch=self.replay_epoch, last_seq=self.last_seq, revision=self.revision,
                            generation=self.generation, stored_id=self.stored_id, lost=self.lost,
                            needs_snapshot=self.needs_snapshot, gate=self.gate, joined=self.joined)

    def set_generation(self, generation: int) -> None:
        # 직원 결과의 마지막 세대 확인·로컬 송신과 순서를 정한다.
        with self.generation_lock:
            if self.generation != generation:
                # 지연 응답으로 이전 번호가 돌아와도 기존 대기를 되살리지 않는다.
                self.generation_changes += 1
                self.generation = generation


def _int(value: Any) -> int | None:
    return value if isinstance(value, int) and not isinstance(value, bool) else None


class Connection:
    """프로필 하나의 WebSocket. 이 객체의 메서드는 연결 계층 루프 안에서만 부른다."""

    def __init__(self, profile: str, ws: Any, pool: "GatewayPool | None" = None) -> None:
        self.profile = profile
        self.ws = ws
        self.pool = pool
        self.alive = True
        self.describe: dict[str, Any] = {}
        self._ids = itertools.count(1)
        self._pending: dict[int, asyncio.Future] = {}
        self.sessions: dict[str, SessionState] = {}    # 저장 id → 상태
        self._by_effective: dict[str, SessionState] = {}
        self._reader: asyncio.Task | None = None
        self._closer: asyncio.Task | None = None

    def start_reader(self) -> None:
        self._reader = asyncio.get_running_loop().create_task(self._read())

    def check_alive(self) -> bool:
        """아직 쓸 수 있는 연결인지. 읽기 작업이 끊김을 처리하기 전이라도 소켓이 닫히는 중·닫힘이면 지금 죽은 것으로 표시한다."""
        if not self.alive:
            return False
        state = getattr(getattr(self.ws, "state", None), "name", None)
        if state is not None and state != "OPEN":
            self.discard()
            return False
        return True

    def discard(self) -> None:
        """이 연결을 죽은 것으로 표시하고(`close_now`) 소켓을 닫는다. 다음 호출은 새 티켓으로 다시 연다."""
        self.close_now()
        if self._closer is None:
            self._closer = asyncio.get_running_loop().create_task(self._close_socket())

    async def _close_socket(self) -> None:
        try:
            await asyncio.wait_for(self.ws.close(), CONNECT_TIMEOUT_SECONDS)
        except Exception:  # noqa: BLE001 - 이미 끊긴 소켓의 닫기 실패는 무시한다
            pass

    async def request(self, method: str, params: dict[str, Any], timeout: float = RPC_TIMEOUT_SECONDS) -> Any:
        if not self.alive:
            raise unavailable("Hermes 게이트웨이 연결이 끊겼습니다.", "gateway_disconnected")
        rid = next(self._ids)
        fut: asyncio.Future = asyncio.get_running_loop().create_future()
        self._pending[rid] = fut
        try:
            try:
                await self.ws.send(json.dumps({"jsonrpc": "2.0", "id": rid, "method": method, "params": params}, ensure_ascii=False))
            except HermesError:
                raise
            except Exception as exc:  # noqa: BLE001 - 보내기 실패는 연결 실패다(보내지 못했으므로 접수된 것 없음)
                self.discard()
                raise unavailable("Hermes 게이트웨이 연결이 끊겼습니다.", f"send_{type(exc).__name__}") from exc
            try:
                frame = await asyncio.wait_for(fut, timeout)
            except asyncio.TimeoutError:
                # 답이 없는 연결(반쯤 열린 소켓, 멈춘 옛 게이트웨이)을 붙잡고 있으면 매 호출이 시간 초과만 되풀이한다.
                self.discard()
                raise unavailable(f"Hermes 응답 시간 초과: {method}", "rpc_timeout") from None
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
        state.stored_id = stored_id
        state.effective_id = effective
        state.subscribed = True
        epoch = snapshot.get("replay_epoch")
        if isinstance(epoch, str):
            if epoch != state.replay_epoch:
                state.last_seq = 0
            state.replay_epoch = epoch
        seq = _int(snapshot.get("last_sequence"))
        state.vault_cursor = (snapshot.get("session_id") == stored_id
                              and snapshot.get("stored_session_id") == stored_id
                              and isinstance(epoch, str) and bool(epoch)
                              and type(snapshot.get("last_sequence")) is int and snapshot["last_sequence"] >= 0)
        if seq is not None:
            state.last_seq = max(state.last_seq, seq)
        state.revision = _int(snapshot.get("revision")) if _int(snapshot.get("revision")) is not None else state.revision
        gen = _int(snapshot.get("execution_generation"))
        if gen is not None:
            state.set_generation(gen)
        self._by_effective[effective] = state
        self._deliver(state, state.joined.catch_up(snapshot.get("pending"), seq or 0, state.last_seq))
        return state

    def note_fence(self, stored_id: str, result: Any) -> None:
        """`session.mutate` 결과·거절 `data`의 `revision`·`execution_generation`을 기억한다."""
        state = self.sessions.get(stored_id)
        if state is None or not isinstance(result, dict):
            return
        if _int(result.get("revision")) is not None:
            state.revision = result["revision"]
        if _int(result.get("execution_generation")) is not None:
            state.set_generation(result["execution_generation"])

    def accept_event(self, params: dict[str, Any]) -> None:
        """실시간·재생 이벤트를 같은 순번 기준으로 한 번만 반영하고 구독자에게 전달한다."""
        state = self._by_effective.get(str(params.get("session_id") or ""))
        if state is None:
            return
        seq = _int(params.get("seq"))
        epoch = params.get("replay_epoch")
        if isinstance(epoch, str) and epoch != state.replay_epoch:
            state.vault_cursor = False
            state.replay_epoch, state.last_seq = epoch, 0
        if seq is not None:
            if seq <= state.last_seq:
                return
            state.last_seq = seq
        gen = _int(params.get("execution_generation"))
        payload = params.get("payload") if isinstance(params.get("payload"), dict) else {}
        if gen is None and params.get("type") == "session.info":
            gen = _int(payload.get("execution_generation"))
        if gen is not None:
            state.set_generation(gen)
        if params.get("type") == "session.info" and _int(payload.get("revision")) is not None:
            state.revision = payload["revision"]
        self._deliver(state, state.joined.accept(params, state.sinks))

    def _deliver(self, state: SessionState, ready: list[tuple[dict[str, Any], list]]) -> None:
        for event, sinks in ready:
            self._tell(state, event)
            for sink in sinks:
                if sink in state.sinks:
                    sink(event)

    def _tell(self, state: SessionState, params: dict[str, Any]) -> None:
        if self.pool is not None:
            self.pool.tell(self.profile, state.stored_id, params)

    async def catch_up(self, pool: Any, stored_id: str, state: SessionState) -> dict[str, Any]:
        """이 연결에서 `state`의 수신 위치부터 이어 구독하고 스냅숏을 돌려준다. `state.gate`를 쥐고 부른다.

        재생으로 잇지 못했거나 처음 붙으면 대화 기록까지 받는다. 그 스냅숏 하나를 `_recovered`와 듣는 턴(`missed`)이 함께 쓴다."""
        state.stored_id = stored_id
        self.sessions[stored_id] = state  # 응답을 기다리는 동안 온 이벤트도 받게 요청보다 먼저 등록한다
        self._by_effective[state.effective_id] = state
        if state.replay_epoch:
            since = await pool.rpc(self.profile, "session.events.since", {
                "session_id": state.effective_id, "last_sequence": state.last_seq, "replay_epoch": state.replay_epoch})
            if isinstance(since, dict) and not since.get("snapshot_required"):
                for params in since.get("events") or []:
                    if isinstance(params, dict):
                        self.accept_event(params)
            else:
                # 아래에서 끊겨도 남긴다: 그새 받은 새 이벤트가 수신 위치를 옮기면 다음 시도가 빈틈을 알 수 없다.
                state.needs_snapshot = True
        else:
            state.needs_snapshot = True
        needed = state.needs_snapshot
        if needed:
            state.joined.pause()
        if needed and not state.lost:  # 처음 붙는 세션도 듣지 못한 구간이 있다. 응답보다 먼저 온 이벤트를 듣는 쪽이 미루게 한다
            state.lost = True
            self._tell(state, {"type": "_disconnected"})
        snapshot = await pool.rpc(self.profile, "session.resume", {"session_id": stored_id, "omit_messages": not needed})
        if not self.alive:  # 응답 직후 끊겼거나 다른 연결이 답했다: 이 연결은 듣고 있지 않다
            raise unavailable("Hermes 게이트웨이 연결이 끊겼습니다.", "gateway_disconnected")
        snapshot = snapshot if isinstance(snapshot, dict) else {}
        self.bind(stored_id, snapshot)
        state.needs_snapshot = False
        if needed:
            state.missed = snapshot
        if state.lost:
            state.lost = False
            self._tell(state, {"type": "_recovered", "payload": {"replayed": not needed, "snapshot": snapshot}})
        return snapshot

    async def _read(self) -> None:
        try:
            async for raw in self.ws:
                try:
                    frame = json.loads(raw, object_pairs_hook=_unique_fields)
                except ValueError:
                    continue
                if not isinstance(frame, dict):
                    continue
                if "id" in frame and ("result" in frame or "error" in frame) and "method" not in frame:
                    fut = self._pending.get(frame["id"]) if type(frame["id"]) is int else None
                    if fut is not None and not fut.done():
                        fut.set_result(frame)
                    continue
                if frame.get("method") == "event":
                    params = frame.get("params") if isinstance(frame.get("params"), dict) else {}
                    self.accept_event(params)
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
        if self.pool is not None:
            self.pool.kick(self.profile)
        for state in list(self.sessions.values()):
            if state.subscribed and not state.lost:
                state.lost = True
                self._tell(state, {"type": "_disconnected"})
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
        self._failed: dict[str, tuple[float, HermesUnavailable]] = {}  # 프로필 → (마지막 열기 실패 시각, 그 오류)
        self.connect_timeout = CONNECT_TIMEOUT_SECONDS  # 연결·`gateway.ready`·첫 확인 요청 각각의 대기(시험은 줄일 수 있다)
        # 세션 이벤트를 듣는 곳: (프로필, 저장 id, 이벤트). 연결 스레드에서 턴의 sinks보다 먼저 부른다. 끊기거나 앞을 듣지 못한 세션에 처음
        # 붙으면 `_disconnected`, 이었거나 감시를 그만두면(`snapshot`이 `None`) `_recovered {replayed, snapshot}`가 그 짝으로 한 번 온다.
        self.on_event: Callable[[str, str, dict[str, Any]], None] | None = None
        self.watch_backoff: tuple[float, ...] = WATCH_BACKOFF_SECONDS
        self.watch_seconds = FOLLOW_UP_WATCH_HOURS * 3600.0
        self.clock: Callable[[], float] = time.monotonic  # 감시 기한의 시계(시험은 바꿀 수 있다)
        self._closed = False
        # 아래는 연결 계층 루프 안에서만 만진다
        self._states: dict[tuple[str, str], SessionState] = {}  # (프로필, 저장 id) → 지금 상태(연결이 끊겨도 남는다)
        self._used: dict[str, dict[str, float]] = {}            # 프로필 → 저장 id → 마지막으로 쓴 시각(감시 대상)
        self._watchers: dict[str, asyncio.Task] = {}
        self._wakes: dict[str, asyncio.Event] = {}
        self._retries: dict[str, tuple[int, float, bool]] = {}  # 프로필 → (다음 대기 단계, 마지막 시도가 끝난 시각, 성공했는가)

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
        if self._closed:
            coro.close()
            raise unavailable("Hermes 게이트웨이 연결 계층이 닫혔습니다.", "gateway_disconnected")
        return asyncio.run_coroutine_threadsafe(coro, self._ensure_loop())

    def run(self, coro: Any, timeout: float = RPC_TIMEOUT_SECONDS + ATTACH_TIMEOUT_SECONDS + CONNECT_TIMEOUT_SECONDS) -> Any:
        """연결 계층 루프에서 `coro`를 돌리고 결과를 기다린다(동기 호출용). 그 루프 스레드에서 부르면 안 된다."""
        return self.submit(coro).result(timeout)

    async def wait(self, coro: Any) -> Any:
        """호출한 쪽 이벤트 루프에서 연결 계층 루프의 `coro`를 기다린다."""
        return await asyncio.wrap_future(self.submit(coro))

    def close(self) -> None:
        with self._start_lock:
            already, self._closed = self._closed, True
            loop = self._loop
        if loop is None or already:
            return

        async def _close() -> None:
            for task in self._watchers.values():
                task.cancel()
            for conn in list(self._conns.values()):
                try:
                    await conn.ws.close()
                except Exception:  # noqa: BLE001 - 닫기 실패는 무시한다
                    pass
                conn.close_now()
            # 끊김을 본 읽기 작업·기다리던 호출은 스스로 끝난다. 그래도 남은 것(여는 중이던 연결)은 거둔다.
            rest = asyncio.all_tasks() - {asyncio.current_task()}
            if rest:
                _, rest = await asyncio.wait(rest, timeout=1)
            for task in rest:
                task.cancel()
            await asyncio.gather(*rest, return_exceptions=True)

        try:
            asyncio.run_coroutine_threadsafe(_close(), loop).result(5)
        except Exception:  # noqa: BLE001
            pass
        loop.call_soon_threadsafe(loop.stop)

    # -- 연결 ------------------------------------------------------------------------------------------------
    async def connection(self, profile: str) -> Connection:
        lock = self._locks.setdefault(profile, asyncio.Lock())
        asked = time.monotonic()
        async with lock:
            conn = self._conns.get(profile)
            if conn is not None and conn.check_alive():
                return conn
            if self._closed:
                raise unavailable("Hermes 게이트웨이 연결 계층이 닫혔습니다.", "gateway_disconnected")
            failed = self._failed.get(profile)
            if failed is not None and failed[0] > asked:
                # 이 호출이 기다리는 동안 다른 호출의 열기 시도가 방금 실패했다: 같은 실패를 준다(attach를 줄줄이 다시 부르지 않는다).
                raise unavailable(str(failed[1]), failed[1].reason)  # type: ignore[arg-type]
            try:
                conn = await self._open(profile)
            except HermesUnavailable as exc:
                self._failed[profile] = (time.monotonic(), exc)  # 영구 상태가 아니다: 다음 호출은 다시 시도한다
                raise
            if self._closed:  # 여는 동안 닫혔다
                conn.discard()
                raise unavailable("Hermes 게이트웨이 연결 계층이 닫혔습니다.", "gateway_disconnected")
            self._failed.pop(profile, None)
            self._conns[profile] = conn
            if asyncio.current_task() is not self._watchers.get(profile):
                self.kick(profile, now=True)  # 다른 호출이 연결을 열었다: 감시는 기다리지 않고 나머지 세션을 잇는다
            return conn

    async def _open(self, profile: str) -> Connection:
        import websockets  # Hermes 환경에 있는 WebSocket 라이브러리(plugin/pyproject.toml에 선언)

        if self.compat.imports_missing():
            raise unavailable("Hermes에 HEJO가 쓰는 공개 이름이 없습니다.", "hermes_incompatible")
        info = await asyncio.get_running_loop().run_in_executor(None, self._attach, profile)
        wait = self.connect_timeout
        try:
            ws = await asyncio.wait_for(
                websockets.connect(info.url, subprotocols=list(info.protocols), max_size=None, open_timeout=wait, logger=_ws_log),
                wait)
        except Exception as exc:  # noqa: BLE001 - 연결 실패의 종류만 남긴다
            raise unavailable("Hermes 게이트웨이에 연결하지 못했습니다.", f"connect_{type(exc).__name__}") from exc
        if ws.subprotocol != GATEWAY_PROTOCOL:
            await ws.close()
            raise unavailable("Hermes 게이트웨이가 hermes-gateway-v1을 고르지 않았습니다.", "hermes_incompatible")
        try:
            first = json.loads(await asyncio.wait_for(ws.recv(), wait))
        except Exception as exc:  # noqa: BLE001
            await ws.close()
            raise unavailable("Hermes 게이트웨이가 준비되지 않았습니다.", f"ready_{type(exc).__name__}") from exc
        if not (isinstance(first, dict) and (first.get("params") or {}).get("type") == "gateway.ready"):
            await ws.close()
            raise unavailable("Hermes 게이트웨이의 첫 프레임이 gateway.ready가 아닙니다.", "hermes_incompatible")
        conn = Connection(profile, ws, self)
        conn.start_reader()
        try:
            try:  # 선택 표면(장부 undecided): 없으면 서버 요청 알림만 빠진다(HEJO는 서버 요청을 처리하지 않는다)
                await conn.request("client.capabilities", {"server_requests": True}, wait)
            except RpcError as exc:
                if not exc.unknown_method:
                    raise
            describe = await conn.request("runtime.describe", {}, wait)
        except RpcError as exc:
            conn.discard()
            if exc.owner_restarting:  # 재시작을 기다리는 옛 주인에 붙었다: 다음 호출이 후임에 다시 붙는다
                raise unavailable("Hermes 게이트웨이가 다시 시작하는 중입니다.", "gateway_draining") from exc
            if exc.unknown_method:
                self.compat.note_method_missing(profile, exc.method)
            raise unavailable("Hermes 게이트웨이가 HEJO가 쓰는 기능을 갖추지 않았습니다.", "hermes_incompatible") from exc
        except BaseException:
            conn.discard()  # 시간 초과·끊김: 읽기 작업과 소켓을 남기지 않는다
            raise
        conn.describe = describe if isinstance(describe, dict) else {}
        if self.compat.check_describe(profile, conn.describe):
            await ws.close()
            conn.close_now()
            raise unavailable("Hermes 게이트웨이가 HEJO가 쓰는 기능을 갖추지 않았습니다.", "hermes_incompatible")
        return conn

    async def rpc(self, profile: str, method: str, params: dict[str, Any], timeout: float = RPC_TIMEOUT_SECONDS,
                  *, vault_guard: Callable[[Connection], bool] | None = None,
                  before_send: Callable[[Connection], None] | None = None) -> Any:
        # 세션에 묶이지 않은 요청만 새 연결로 다시 보낼 수 있다(세션 요청은 그 연결의 구독이 있어야 하고, 다시 붙기는 호출한 쪽이 한다).
        resendable = "session_id" not in params and not method.startswith(("session.", "vault."))
        for attempt in range(2):
            if vault_guard is None:
                conn = await self.connection(profile)
            else:
                # 승인한 원 연결만 사용한다. 확인과 송신 사이에 다시 연결하지 않는다.
                conn = self._conns.get(profile)
                if (method not in ("vault.unlock", "vault.sources") or conn is None
                        or not conn.check_alive() or vault_guard(conn) is not True):
                    raise unavailable("금고 요청 연결이 변경되었습니다.", "gateway_disconnected")
            if method.startswith("vault.") and not self.compat.vault_versions_consistent():
                raise unavailable("Hermes 버전을 통일하고 웹앱과 게이트웨이를 재시작하세요.", "hermes_incompatible")
            if before_send is not None:
                before_send(conn)  # 연결을 기다리는 동안 끝난 차례를 송신 직전에 걸러낸다.
            try:
                return await conn.request(method, params, timeout)
            except RpcError as exc:
                if exc.unknown_method:
                    if self._required(method):
                        self.compat.note_method_missing(profile, method)
                        raise unavailable("Hermes 게이트웨이에 필요한 메서드가 없습니다.", "hermes_incompatible") from exc
                    raise HermesUnsupported(f"{method}: 이 Hermes에서 지원하지 않습니다.") from exc
                if exc.owner_restarting:
                    conn.discard()  # 물러난(재시작 중인) 주인의 연결: Hermes는 "다시 붙어라"로 답한다(접수된 것 없음)
                    if resendable and attempt == 0:
                        continue
                raise
            except HermesUnavailable as exc:
                if resendable and attempt == 0 and str(exc.reason or "").startswith("send_"):
                    continue  # 보내지 못했다(접수된 것 없음): 새 연결로 한 번 더
                raise
        raise HermesError(f"{method}: 다시 보내도 응답이 없습니다.")  # pragma: no cover - 위 루프가 돌려주거나 올린다

    def call(self, profile: str, method: str, params: dict[str, Any], timeout: float = RPC_TIMEOUT_SECONDS,
             *, vault_guard: Callable[[Connection], bool] | None = None) -> Any:
        if vault_guard is not None:
            return self.run(self.rpc(profile, method, params, timeout, vault_guard=vault_guard))
        return self.run(self.rpc(profile, method, params, timeout))

    def _required(self, method: str) -> bool:
        for item in self.compat.surface.get("gateway", {}).get("methods", []):
            if item.get("name") == method:
                return bool(item.get("required", True))
        return True

    # -- 세션 ------------------------------------------------------------------------------------------------
    async def create_session(self, profile: str, request_id: str, cwd: str | None,
                             toolsets: Sequence[str] | None = None) -> tuple[str, dict[str, Any]]:
        """`toolsets`가 있으면 시크릿 세션이다. 같은 `request_id`로 이미 연 세션은 출처와 도구까지 같은 요청일 때만 돌아온다
        (다르면 Hermes가 `invalid_params`로 거절한다)."""
        conn = await self.connection(profile)
        create = conn.describe.get("session_create") or {}
        parameters = set(create.get("parameters") or [])
        params: dict[str, Any] = {"source": self.compat.surface.get("gateway", {}).get("session_source", "gui"), "request_id": request_id}
        if cwd:
            params["cwd"] = cwd
        if "client" in parameters:
            params["client"] = {"name": "hejo"}
        if toolsets is not None:
            if "toolsets" not in parameters or SECRET_SOURCE not in (create.get("sources") or []):
                raise HermesUnsupported(NO_SECRET)
            params.update(source=SECRET_SOURCE, toolsets=list(toolsets))
            try:
                await self.rpc(profile, "session.prune", {"ids": []})  # 나중에 지울 수 있는지 먼저 본다. 아무것도 지우지 않는다
            except HermesUnsupported as exc:
                raise HermesUnsupported(NO_SECRET) from exc
        try:
            snapshot = await self.rpc(profile, "session.create", params)
        except RpcError as exc:
            reason = SECRET_REFUSED.get(str(exc.data.get("field"))) if toolsets is not None else None
            if reason is not None:
                raise HermesUnsupported(reason) from exc
            raise
        snapshot = snapshot if isinstance(snapshot, dict) else {}
        stored = str(snapshot.get("session_id") or "")
        if not stored:
            raise HermesError("session.create: 세션 id가 없습니다.")
        state = self._states.setdefault((profile, stored), SessionState(stored, stored_id=stored))
        # 이미 듣던 세션이 끊겨 있으면(같은 요청의 재전송) 여기서 위치를 옮기지 않는다: 다음 구독이 놓친 이벤트부터 잇는다.
        if conn.alive and (not state.replay_epoch or conn.state(stored) is state):
            conn.sessions[stored] = state
            conn.bind(stored, snapshot)
        self._touch(profile, stored)
        self.compat.note_version((snapshot.get("info") or {}).get("version"))
        return stored, snapshot

    async def ensure_session(self, profile: str, stored_id: str) -> tuple[Connection, SessionState, dict[str, Any] | None]:
        """그 연결이 세션을 구독하게 한다(아직이면 `session.resume`). (연결, 상태, 새로 받은 스냅숏 또는 None).

        전에 듣던 세션이면 마지막으로 받은 위치부터 놓친 이벤트를 먼저 잇는다."""
        key = (profile, stored_id)
        async with self._states.setdefault(key, SessionState(stored_id, stored_id=stored_id)).gate:
            conn = await self.connection(profile)
            state = self._states.setdefault(key, SessionState(stored_id, stored_id=stored_id))
            if conn.state(stored_id) is state and state.subscribed:
                return conn, state, None
            if not state.sinks and conn.state(stored_id) is not state:
                state = self._states[key] = state.successor()
            snapshot = await conn.catch_up(self, stored_id, state)
            state.resumed_unseen = True
            self._used.setdefault(profile, {}).setdefault(stored_id, self.clock())
            self.compat.note_version((snapshot.get("info") or {}).get("version"))
            return conn, state, snapshot

    async def subscribe(self, profile: str, stored_id: str, sink: Callable[[dict[str, Any]], None]) -> tuple[SessionState, dict[str, Any] | None]:
        self._used.setdefault(profile, {})[stored_id] = self.clock()
        _, state, snapshot = await self.ensure_session(profile, stored_id)
        if not state.sinks:
            state.missed = None  # 이 턴이 듣기 전의 빈틈이다
        if sink not in state.sinks:
            state.sinks.append(sink)
        try:
            if snapshot is None and state.resumed_unseen:
                # 감시 등이 먼저 이었다. 그때의 스냅숏은 낡았을 수 있어 새로 받는다(위치는 옮기지 않는다).
                snapshot = await self.rpc(profile, "session.resume", {"session_id": stored_id, "omit_messages": True})
                snapshot = snapshot if isinstance(snapshot, dict) else {}
            state.resumed_unseen = False
        except BaseException:
            await self.unsubscribe(profile, stored_id, sink)
            raise
        return state, snapshot

    def listen(self, profile: str, stored_id: str, sink: Callable[[dict[str, Any]], None]) -> SessionState:
        """붙지 않고 들을 곳만 건다. 이어 듣는 턴이 이것으로 시작해 `recover()`로 붙는다. 연결 계층 루프에서 부른다."""
        self._used.setdefault(profile, {})[stored_id] = self.clock()
        state = self._states.setdefault((profile, stored_id), SessionState(stored_id, stored_id=stored_id))
        if not state.sinks:
            state.missed = None  # 이 턴이 듣기 전의 빈틈이다
        state.sinks.append(sink)
        state.resumed_unseen = True  # 이어 듣는 턴은 토큰 시작값과 도구 진행 모드를 정하지 않는다
        return state

    async def unsubscribe(self, profile: str, stored_id: str, sink: Callable[[dict[str, Any]], None]) -> None:
        state = self._states.get((profile, stored_id))
        if state is not None and sink in state.sinks:
            state.sinks.remove(sink)
            self._touch(profile, stored_id)

    async def recover(self, profile: str, stored_id: str, state: SessionState) -> dict[str, Any] | None:
        """끊긴 뒤 다시 붙는다: 새 티켓 → `session.events.since`(놓친 이벤트) → `session.resume`(그 뒤 따라잡기 프레임).

        구독 콜백을 먼저 붙이고 놓친 이벤트를 차례대로 그 콜백에 넘긴다. resume 중에 서버가 다시 쓰는 따라잡기 프레임은 같은 `seq`면 버리고
        그 사이에 생긴 이벤트만 넘긴다(순서·중복 없음). 놓친 이벤트를 받을 수 없었으면(`snapshot_required`) 그때 받은 스냅숏을 한 번 돌려준다."""
        async with state.gate:
            state.replay_idle = False
            conn = await self.connection(profile)
            # 같은 프로필의 다른 세션이 먼저 연결을 교체했어도 이 턴이 구독한 위치부터 재생한다.
            latest = await conn.catch_up(self, stored_id, state)
            missed, state.missed = state.missed, None
            state.replay_idle = missed is None and latest.get("running") is False
            return missed

    # -- 쉬는 세션 감시 ----------------------------------------------------------------------------------------
    def tell(self, profile: str, stored_id: str, params: dict[str, Any]) -> None:
        """`on_event`를 부른다. 듣는 쪽의 오류는 종류만 기록하고 연결 계층을 멈추지 않는다."""
        if self.on_event is None:
            return
        try:
            self.on_event(profile, stored_id, params)
        except Exception as exc:  # noqa: BLE001 - 듣는 쪽의 결함이 턴의 전달과 읽기를 끊지 않게 한다
            log.warning("세션 이벤트를 듣는 쪽에서 오류가 났습니다(%s).", type(exc).__name__)

    def watch(self, profile: str, stored_id: str) -> None:
        """그 세션을 감시 대상에 더한다. 어느 스레드에서든 부를 수 있고 기다리지 않으며 예외를 내지 않는다."""
        if self._closed:
            return
        try:
            self._ensure_loop().call_soon_threadsafe(self._touch, profile, stored_id)
        except Exception as exc:  # noqa: BLE001 - 감시를 못 해도 부른 쪽은 이어 간다
            log.warning("세션 감시를 시작하지 못했습니다(%s).", type(exc).__name__)

    def _touch(self, profile: str, stored_id: str) -> None:
        used = self._used.setdefault(profile, {})
        added = stored_id not in used
        used[stored_id] = self.clock()
        if not self.heard(profile, stored_id):
            self.kick(profile, now=added)

    def heard(self, profile: str, stored_id: str) -> bool:
        """지금 살아 있는 연결이 그 세션을 듣고 있는가(놓친 것을 잇는 중이면 아직 아니다). 연결 계층 루프에서 부른다."""
        conn = self._conns.get(profile)
        state = conn.state(stored_id) if conn is not None and conn.alive else None
        return state is not None and state.subscribed and not state.gate.locked()

    def _unheard(self, profile: str) -> list[str]:
        """감시가 다시 이을 세션. 턴이 듣고 있는 세션은 빼고, 기한이 지난 세션은 감시에서 지운다."""
        out: list[str] = []
        for stored_id, used in list(self._used.get(profile, {}).items()):
            state = self._states.get((profile, stored_id))
            if (state is not None and state.sinks) or self.heard(profile, stored_id):
                continue
            resuming = state is not None and state.gate.locked()  # 다른 호출이 지금 잇는 중이면 지우지 않는다
            if self.clock() - used > self.watch_seconds and not resuming:
                self._forget(profile, stored_id)
            else:
                out.append(stored_id)
        return out

    def _forget(self, profile: str, stored_id: str) -> None:
        self._used.get(profile, {}).pop(stored_id, None)
        state = self._states.pop((profile, stored_id), None)
        if state is not None and state.lost:  # 더 듣지 않는다: 끊김을 알린 쪽이 끝을 알게 한다
            state.lost = False
            self.tell(profile, stored_id, {"type": "_recovered", "payload": {"replayed": False, "snapshot": None}})

    def kick(self, profile: str, *, now: bool = False) -> None:
        """다시 이을 세션이 있을 수 있다. 프로필마다 감시 작업 하나를 돌린다. `now`면 이번 대기를 건너뛴다."""
        if self._closed or not self._used.get(profile):
            return
        wake = self._wakes.setdefault(profile, asyncio.Event())
        if now:
            wake.set()
        task = self._watchers.get(profile)
        if task is None or task.done():
            self._watchers[profile] = asyncio.get_running_loop().create_task(self._watch(profile, wake))

    async def _watch(self, profile: str, wake: asyncio.Event) -> None:
        while self._unheard(profile):
            backoff = self.watch_backoff
            step, ended, ok = self._retries.get(profile, (0, 0.0, True))
            if ok and self.clock() - ended > backoff[-1]:
                step = 0  # 붙자마자 다시 끊기는 연결은 간격을 줄이지 않는다
            try:
                await asyncio.wait_for(wake.wait(), backoff[min(step, len(backoff) - 1)])
            except asyncio.TimeoutError:
                pass
            wake.clear()
            if not self._unheard(profile):
                break
            ok = await self._resubscribe(profile)
            self._retries[profile] = (step + 1, self.clock(), ok)
        wake.clear()

    async def _resubscribe(self, profile: str) -> bool:
        ok = True
        for stored_id in self._unheard(profile):
            state = self._states.get((profile, stored_id))
            if (state is not None and state.sinks) or self.heard(profile, stored_id):
                continue  # 앞 세션을 잇는 동안 턴이 시작했거나 다른 호출이 이었다
            try:
                await self.ensure_session(profile, stored_id)
            except Exception as exc:  # noqa: BLE001 - 어떤 실패든 다음 간격에 다시 한다
                ok = False
                log.debug("쉬는 세션을 다시 잇지 못했습니다(%s).", type(exc).__name__)
                if isinstance(exc, RpcError) and exc.reason == "not_found":
                    self._forget(profile, stored_id)  # Hermes에서 지워진 세션
                    continue
                used = self._used.get(profile, {})
                if stored_id in used:
                    used[stored_id] = used.pop(stored_id)  # 늘 실패하는 세션이 다른 세션을 막지 않게 뒤로 돌린다
                conn = self._conns.get(profile)
                if conn is None or not conn.alive:
                    break
        return ok

    async def mutate(self, profile: str, stored_id: str, request_id: str, operation: str, payload: dict[str, Any],
                     timeout: float = RPC_TIMEOUT_SECONDS) -> dict[str, Any]:
        """`session.mutate`. `revision_conflict`·`stale_generation`이면 거절 `data`의 새 값으로 한 번만 다시 보낸다."""
        conn, state, _ = await self.ensure_session(profile, stored_id)
        for attempt in range(2):
            params = {"session_id": state.effective_id, "request_id": f"{request_id}-{attempt}" if attempt else request_id,
                      "expected_revision": state.revision if state.revision is not None else 0, "operation": operation, "payload": payload}
            if state.generation is not None:
                params["expected_generation"] = state.generation
            try:
                result = await self.rpc(profile, "session.mutate", params, timeout)
            except RpcError as exc:
                if attempt == 0 and exc.reason in ("revision_conflict", "stale_generation"):
                    conn.note_fence(stored_id, exc.data)
                    continue
                raise
            result = result if isinstance(result, dict) else {}
            conn.note_fence(stored_id, result)
            return result
        raise HermesError("session.mutate: 다시 보내도 맞지 않습니다.")  # pragma: no cover - 위 루프가 올리거나 돌려준다
