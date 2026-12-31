"""실제 Hermes 세션 어댑터: `HermesRunner`(runner.py)를 공유 게이트웨이 `hermes-gateway-v1`로 구현한다(계약 1.5·1.6·2절).

- 연결·재연결·호환 확인은 `hermes_gateway.GatewayPool`이 맡고, 이 모듈은 HEJO의 세션 동작을 게이트웨이 메서드로 옮긴다.
- **(주제, 직원) 세션의 영구 고정은 저장한 `hermes_session_id`와 `session.resume`에 의존한다.** 생성 중복 방지는 `request_id`
  (= `idempotency_key` = `topic_sessions.id`), 턴 접수 중복 방지는 `submission_id`(= 전달 id)다.
- 이벤트 ↔ `TurnEvent` 변환은 순수 함수(`gateway_frames.py`)로 따로 시험한다.
- Hermes 모듈 import는 이 파일의 함수 안에서만(지연) 한다(`hermes_constants`). 이 파일을 import하는 것만으로는 Hermes가 필요 없다.
"""

from __future__ import annotations

import asyncio
import base64
import logging
import math
import os
import threading
import uuid
from itertools import chain, repeat
from pathlib import Path
from typing import Any, AsyncIterator, Callable, Sequence

from .auto_turns import AutoTurns, Feed, Submission, finished_turns, lost, pending_rows
from .gateway_frames import REASONING_TO_HERMES, usage_from_payload, usage_total_from_frame, usage_total_from_info
from .hermes_gateway import (
    ATTACH_TIMEOUT_SECONDS,
    COMPRESS_TIMEOUT_SECONDS,
    CONNECT_TIMEOUT_SECONDS,
    WATCH_BACKOFF_SECONDS,
    Connection,
    GatewayPool,
    RpcError,
    SessionState,
)
from .joined_turns import hejo_delivery
from .runner import (
    AppliedItem,
    AppliedSettings,
    AutoTurn,
    HermesError,
    HermesProfile,
    HermesUnavailable,
    HermesUnsupported,
    ModelOption,
    NotSubmitted,
    OpenedSession,
    RunnerAttachment,
    RunnerSettings,
    SessionRef,
    SteerRef,
    TurnEvent,
    TurnRequest,
)

BLOCKED = "다른 화면의 멈춘 작업 때문에 보내지 못했습니다"
VERBOSE_ALL = "all"  # HEJO 세션의 도구 진행 모드(계약 2절 '도구 진행 이벤트 보장'): 앱이 자체 표시 설정(S15)으로 거른다

log = logging.getLogger("hejo_app")


def _valid_windows(windows: Any) -> bool:
    """비어 있지 않은 창 목록이고 모든 창의 `used_percent`가 유한한 숫자(불리언 제외)다."""
    if not isinstance(windows, list) or not windows:
        return False
    for window in windows:
        value = window.get("used_percent") if isinstance(window, dict) else None
        if type(value) is not int and not (isinstance(value, float) and math.isfinite(value)):
            return False
    return True


def _subscription_route(provider: dict[str, Any]) -> bool:
    """계약 1.4절. 사용량 수치가 오기 전에는 명시된 구독 인증만 근거로 삼는다.

    `is_current`와 무관하게 판정하고, 계정 자료는 넘기지 않고 불리언 하나만 돌려준다.
    """
    oauth = provider.get("auth_type") in ("oauth", "oauth_external")
    if (provider.get("slug") not in ("anthropic", "openai-codex")
            or provider.get("authenticated") is not True
            or provider.get("is_user_defined", False) is not False
            or ("auth_type" in provider and not oauth)):
        return False
    usage = provider.get("usage")
    if usage is None:
        usage = {}
    if not isinstance(usage, dict) or usage.get("provider", provider["slug"]) != provider["slug"]:
        return False
    if usage.get("unavailable", False) is not False:
        return False
    has_accounts, has_last_known = "accounts" in usage, "last_known" in usage
    if not has_accounts and not has_last_known:
        if usage.get("windows", []) == []:
            return oauth
        return _valid_windows(usage.get("windows"))  # (a) 현재 창
    if (has_accounts and has_last_known) or usage.get("windows", []) != []:
        return False  # 모양이 섞임
    if has_last_known:  # (b) 과거 값
        last_known = usage["last_known"]
        return isinstance(last_known, dict) and _valid_windows(last_known.get("windows"))
    accounts = usage["accounts"]  # (c) 복수 계정
    if not isinstance(accounts, list) or not accounts or not all(isinstance(a, dict) for a in accounts):
        return False
    return any(a.get("state") != "unavailable" and _valid_windows(a.get("windows")) for a in accounts)


def external_process(provider: dict[str, Any]) -> bool:
    """`model.options`의 이 제공자가 외부 실행기로 도는가(도구 제한을 따르지 않는다)."""
    return provider.get("auth_type") == "external_process"


def process_hermes_home() -> Path:
    """프로세스 시작 프로필의 `$HERMES_HOME`(공개 `hermes_constants.get_process_hermes_home()`). 요청 범위의 홈이 아니다.

    Hermes를 import할 수 없으면 환경 변수 `HERMES_HOME`만 쓴다. 둘 다 없으면 추측하지 않고 실패한다
    (임의의 홈 디렉터리에 DB를 만들지 않는다).
    """
    try:
        from hermes_constants import get_process_hermes_home  # type: ignore[import-not-found]

        return Path(get_process_hermes_home())
    except ImportError:
        value = os.environ.get("HERMES_HOME", "").strip()
        if not value:
            raise HermesUnavailable("HERMES_HOME을 알 수 없습니다(Hermes 안에서 실행되지 않음).") from None
        return Path(value)


class GatewayRunner:
    """`HermesRunner` 구현. 인스턴스 하나를 프로세스 안에서 공유한다."""

    def __init__(self, pool: GatewayPool | None = None) -> None:
        self.pool = pool or GatewayPool()
        self._lock = threading.Lock()
        self._verbose_warned = False
        # 열린 허락·질문: (프로필, 저장 세션 id, prompt_id) → 실행 세대. 답할 때 실행 세대가 필요하다.
        self._prompts: dict[tuple[str, str, str], int] = {}
        self._answered: set[tuple[str, str, str]] = set()
        # 턴 토큰 측정(계약 2절): 저장 세션 id → 마지막으로 아는 누적 `total`(시작값). 키가 없으면 '모름'. 메모리에만 둔다.
        self._token_starts: dict[str, int] = {}
        # 저장 세션 id → 마지막으로 반영한 완료의 ((재생 구간, 순번), 그 차례의 토큰). 같은 완료를 두 번 재지 않는다.
        self._settled: dict[str, tuple[tuple[str, int], int | None]] = {}
        self._secure_admissions: set[str] = set()
        self._search_admissions: set[str] = set()
        self.auto_turn_listener: Callable[[AutoTurn], None] | None = None
        self._turns = AutoTurns(self)
        if hasattr(self.pool, "on_event"):
            self.pool.on_event = self._turns.on_event

    def watch_sessions(self, refs: list[SessionRef]) -> None:
        """쉬는 세션의 자동 차례를 듣기 시작한다. 기다리지 않고 예외를 내지 않는다."""
        watch = getattr(self.pool, "watch", None)
        if watch is None:
            return
        for ref in refs:
            try:
                watch(ref.profile, ref.hermes_session_id)
            except Exception as exc:  # noqa: BLE001 - 듣지 못해도 다른 기능은 그대로 쓴다
                log.warning("쉬는 세션을 듣지 못합니다(%s).", type(exc).__name__)

    def compat_report(self) -> dict[str, Any]:
        return self.pool.compat.report()

    # -- 세션 열기·이어 쓰기 -----------------------------------------------------------------------------------------
    def list_profiles(self) -> list[HermesProfile]:
        data = self.pool.call("default", "profiles.list", {"include_sessions": False}) or {}
        return [
            # 역할은 Hermes 프로필 설명(`description`)이다(공유 게이트웨이의 프로필 행에는 `role`이 없다). 고용한 직원은 플러그인 DB의 역할이 앞선다.
            HermesProfile(name=p["name"], display_name=(p.get("display_name") or p["name"]),
                          role=(p.get("role") or p.get("description") or None), model=p.get("model") or None)
            for p in data.get("profiles", []) if isinstance(p, dict) and p.get("name")
        ]

    def open_session(self, profile: str, *, idempotency_key: str, title: str | None = None, cwd: str | None = None,
                     toolsets: Sequence[str] | None = None) -> OpenedSession:
        """`session.create`. `title`은 보내지 않는다(같은 제목 세션을 되돌려줄 수 있다, 설계 2절)."""
        stored, snapshot = self.pool.run(self.pool.create_session(profile, idempotency_key, cwd, toolsets))
        self._start_from_create(stored, snapshot)
        self.pool.run(self._ensure_verbose(profile, stored))
        return OpenedSession(hermes_session_id=stored)

    # -- 시크릿 세션 지우기 ------------------------------------------------------------------------------------------
    def delete_sessions(self, profile: str, session_ids: Sequence[str]) -> list[str]:
        """`session.prune {ids}`. 끝나지 않은 접수가 있으면 Hermes가 건너뛰므로(`skipped_ids`) HEJO의 접수를 거두고 한 번 더 지운다.
        붙어 있는 연결과 구독은 지우기를 막지 않는다."""
        async def prune(ids: list[str]) -> list[str]:
            result = await self.pool.rpc(profile, "session.prune", {"ids": ids})
            skipped = result.get("skipped_ids") if isinstance(result, dict) else None
            if not isinstance(skipped, list):
                raise HermesError("session.prune: 지우지 못한 세션을 알 수 없습니다.")
            return skipped

        async def go() -> list[str]:
            left = await prune(list(session_ids))
            if not left:
                return []
            for stored in left:
                try:
                    await self._release(profile, stored)
                except HermesError as exc:  # 한 세션의 실패가 다른 세션을 막지 않는다
                    log.warning("지울 세션의 접수를 정리하지 못했습니다(%s).", type(exc).__name__)
            return await prune(left)

        return self.pool.run(go())

    async def _release(self, profile: str, stored: str) -> None:
        """지울 세션에 남은 HEJO의 접수를 끝낸다. 결과 모름을 풀면 줄 선 글이 실행되므로 그 글부터 모두 거둔다."""
        snapshot = await self.pool.rpc(profile, "session.resume", {"session_id": stored, "omit_messages": True}) or {}
        state, rows = SessionState(str(snapshot.get("session_id") or stored)), pending_rows(snapshot)
        waiting = [key for key, row in rows.items() if row.get("status") != "unknown" and hejo_delivery(row.get("input_id")) is not None]
        if all([await self._withdraw(profile, stored, state.effective_id, admission) for admission in waiting]):
            await self._clear_unknown(profile, stored, state, rows)

    def clear_deleted(self, profile: str) -> None:
        """`session.prune {filters}`. 없는 출처와 100년을 함께 걸어 세션은 하나도 맞지 않고, 이때 Hermes가 7일 지난 삭제 자취를 정리한다."""
        self.pool.call(profile, "session.prune", {"filters": {"source": "hejo-none", "older_than_days": 36500}})

    async def _ensure_verbose(self, profile: str, stored: str, state: SessionState | None = None) -> None:
        """도구 진행 이벤트 보장(계약 2절): 세션 범위 `config.set verbose=all`. 거절돼도 전달은 계속하고 경고는 한 번만."""
        try:
            if state is None:
                _, state, _ = await self.pool.ensure_session(profile, stored)
            await self.pool.rpc(profile, "config.set", {"session_id": state.effective_id, "key": "verbose", "value": VERBOSE_ALL})
        except HermesError as exc:
            with self._lock:
                warned, self._verbose_warned = self._verbose_warned, True
            if not warned:
                log.warning("Hermes 세션의 도구 진행 모드를 둘 수 없습니다(%s). 활동 이벤트가 오지 않을 수 있습니다.", type(exc).__name__)

    studio = None
    vault_requests = None
    vault_relay = None
    secure_input_listener = None
    mac_preview = None

    # -- 턴 토큰 측정(계약 2절) ------------------------------------------------------------------------------------
    def _start_from_create(self, stored: str, snapshot: dict[str, Any]) -> None:
        """규칙 1: 이미 아는 세션이면 그대로 둔다. 모르는 세션이고 `message_count`가 0이면 시작값 0, 아니면 '모름'."""
        count = snapshot.get("message_count")
        with self._lock:
            if stored in self._token_starts:
                return
            if isinstance(count, int) and not isinstance(count, bool) and count == 0:
                self._token_starts[stored] = 0

    def _start_from_resume(self, stored: str, snapshot: dict[str, Any]) -> None:
        """규칙 2·5: `session.resume` 스냅숏의 `info.usage.total`이 숫자면 그것이 시작값, 없으면 '모름'."""
        total = usage_total_from_info(snapshot.get("info"))
        with self._lock:
            settled = self._settled.get(stored)
            last = snapshot.get("last_sequence")
            if settled is not None and snapshot.get("replay_epoch") == settled[0][0] and type(last) is int and last < settled[0][1]:
                return  # 스냅숏 뒤에 끝난 차례를 이미 반영했다
            if total is None:
                self._token_starts.pop(stored, None)
            else:
                self._token_starts[stored] = total

    def _settle(self, stored: str, params: dict[str, Any]) -> int | None:
        """규칙 3·4: 완료 이벤트의 끝값을 **도착한 순서대로 한 번만** 반영하고 그 차례의 토큰을 돌려준다. 누구의 차례든 같다.
        연결 스레드에서 부른다. 같은 완료를 자동 차례 쪽과 턴 쪽이 함께 받으므로 (재생 구간, 순번)으로 한 번만 잰다."""
        payload = params.get("payload") if isinstance(params.get("payload"), dict) else {}
        end = usage_total_from_frame({"method": "event", "params": params})
        epoch, seq = params.get("replay_epoch"), params.get("seq")
        key = (epoch, seq) if isinstance(epoch, str) and type(seq) is int else None
        with self._lock:
            settled = self._settled.get(stored)
            if key is not None and settled is not None and settled[0] == key:
                return settled[1]
            tokens = None
            if end is not None:
                start = self._token_starts.get(stored)
                self._token_starts[stored] = end
                if start is not None:
                    tokens = end - start if end >= start else end
            elif payload.get("status") is not None or payload.get("outcome") not in ("cancelled", "steered"):
                self._token_starts.pop(stored, None)  # 돌았지만 얼마를 썼는지 모른다. 시작 전에 끝난 접수는 쓴 것이 없다
            if key is not None:
                self._settled[stored] = (key, tokens)
            return tokens

    def _forget_start(self, stored: str) -> None:
        with self._lock:
            self._token_starts.pop(stored, None)

    # -- 첨부 -----------------------------------------------------------------------------------------------------
    async def _upload(self, profile: str, session_id: str, attachments: tuple[RunnerAttachment, ...]) -> tuple[list[str], list[dict[str, str]]]:
        """이미지는 `image.attach_bytes`로 올려 돌려받은 `{path, mime}`을, 파일은 `file.attach`로 올려 `ref_text`를 돌려준다.
        바이트는 로그에 남기지 않는다."""
        refs: list[str] = []
        images: list[dict[str, str]] = []
        for item in attachments:
            try:
                raw = await asyncio.to_thread(Path(item.path).read_bytes)
            except OSError as exc:
                raise HermesError(f"첨부를 읽을 수 없습니다: {type(exc).__name__}") from exc
            encoded = base64.b64encode(raw).decode("ascii")
            if item.kind == "image":
                result = await self.pool.rpc(profile, "image.attach_bytes", {"session_id": session_id, "content_base64": encoded, "filename": item.name})
                path = result.get("path") if isinstance(result, dict) else None
                if not isinstance(path, str) or not path.strip() or result.get("attached") is False:
                    raise HermesError("이미지 업로드 결과에 유효한 경로가 없습니다.")
                images.append({"path": path, "mime": str(result.get("mime") or item.mime)})
            else:
                result = await self.pool.rpc(profile, "file.attach", {
                    "session_id": session_id, "name": item.name,
                    "data_url": f"data:{item.mime or 'application/octet-stream'};base64,{encoded}"})
                ref = result.get("ref_text") if isinstance(result, dict) else None
                if not isinstance(ref, str) or not ref.strip() or result.get("attached") is False:
                    raise HermesError("파일 업로드 결과에 유효한 참조가 없습니다.")
                refs.append(ref)
        return refs, images

    async def _prompt_params(self, profile: str, state: SessionState, text: str,
                             attachments: tuple[RunnerAttachment, ...], voice_turn: bool) -> dict[str, Any]:
        """첨부를 올려 접수할 내용을 만든다. 다시 접수할 때도 이것을 그대로 낸다: 또 올리면 첨부 이름이 달라져 다른 내용이 된다."""
        refs, images = await self._upload(profile, state.effective_id, attachments) if attachments else ([], [])
        content: dict[str, Any] = {"text": "\n".join([*refs, text]) if refs else text}
        if images:
            content["attachments"] = images
        if voice_turn:  # 이 턴만 Hermes의 음성용 모델로 답한다(계약 1.5절). 아니면 키를 보내지 않는다
            content["voice_turn"] = True
        return content

    async def _submit(self, profile: str, stored: str, state: SessionState, own: Submission, content: dict[str, Any],
                      before_submit: Callable[[], None] | None) -> tuple[Any, bool]:
        """접수를 내고 (영수증, 이미 접수된 번호인가)를 돌려준다. 영수증이 없으면 `_rejoin`이 찾는다: 접수됐는지 모르거나, 그 번호가 이미
        끝났거나, 다른 내용으로 접수돼 있다. 그 밖의 거절은 접수되지 않은 것이므로 그대로 올린다."""
        checking = False

        def check(_: Connection) -> None:
            nonlocal checking
            if before_submit is not None:
                checking = True
                before_submit()
                checking = False

        try:
            if not await self._clear_unknown(profile, stored, state, self._turns.session(profile, stored).rows):
                raise HermesError(BLOCKED)
            for row in list(self._turns.session(profile, stored).rows.values()):
                if row.get("status") != "unknown" and hejo_delivery(row.get("input_id")) not in (None, own.delivery):
                    await self._withdraw(profile, stored, state.effective_id, row["admission_id"])  # 화면에서만 멈춘 차례가 남아 있다
            state.missed = None  # 접수 전에 받은 스냅숏에는 이 질문이 없다
            options = {"before_send": check} if before_submit is not None else {}
            receipt = await self.pool.rpc(profile, "prompt.submit", {"session_id": state.effective_id, "submission_id": own.delivery, **content},
                                          **options)
        except (HermesUnavailable, RpcError) as exc:
            if checking:
                raise  # 자격 확인에서 난 예외는 접수 결과 모름이 아니므로 재접속하지 않는다.
            refused = isinstance(exc, RpcError)
            taken = refused and exc.reason == "admission_conflict" and exc.data.get("field") == "request_id"
            if hejo_delivery(own.delivery) is None or (refused and not taken and not exc.in_doubt):
                raise
            return None, taken
        receipt = receipt if isinstance(receipt, dict) else {}
        await self._admit(profile, stored, state, own, receipt.get("admission_id"))
        return (None, True) if receipt.get("status") == "terminal" else (receipt, False)

    async def _admit(self, profile: str, stored: str, state: SessionState, own: Submission, admission: str | None) -> None:
        """내 접수번호를 알았다. 그 전에 누른 중지가 있으면 바로 취소한다. 중지와 엇갈리지 않게 연결 스레드에서 부른다."""
        own.admission = admission
        if own.stop and admission:
            await self._withdraw(profile, stored, state.effective_id, admission)

    async def _clear_unknown(self, profile: str, stored: str, state: SessionState, rows: dict[str, dict[str, Any]]) -> bool:
        """결과 모름(게이트웨이가 갑자기 꺼져 끝을 모름)으로 줄을 막은 HEJO의 접수를 푼다. 다시 실행되지 않는다. 다른 화면의 것이 남으면
        거짓이다."""
        clear = True
        for row in filter(lost, rows.values()):
            if hejo_delivery(row.get("input_id")) is None:
                clear = False
                continue
            await self.pool.rpc(profile, "prompt.resolve_unknown", {
                "session_id": state.effective_id, "admission_id": row["admission_id"], "execution_generation": row.get("execution_generation")})
        return clear

    async def _withdraw(self, profile: str, stored: str, session_id: str, admission: str) -> bool:
        """내 접수를 취소한다. 취소됐는지 돌려주고 예외를 내지 않는다."""
        try:
            receipt = await self._turns.once(profile, stored, "prompt.cancel", session_id=session_id, admission_id=admission)
            return receipt.get("outcome") == "cancelled"
        except Exception as exc:  # noqa: BLE001 - 이미 끝난 접수일 수 있다
            log.warning("질문의 접수를 취소하지 못했습니다(%s).", type(exc).__name__)
            return False

    # -- 턴 --------------------------------------------------------------------------------------------------------
    async def run_turn(self, request: TurnRequest) -> AsyncIterator[TurnEvent]:
        profile, stored = request.session.profile, request.session.hermes_session_id
        loop = asyncio.get_running_loop()
        queue: asyncio.Queue = asyncio.Queue()
        disconnected = threading.Event()
        finished = threading.Event()
        receipts = {}
        own = Submission(request.delivery_id)
        replay_end = object()
        secure_turn = None
        listener = self.secure_input_listener
        preview = self.mac_preview

        def unconfirmed():
            message = "연결이 끊겨 직원의 업무 결과를 확인할 수 없습니다. 금고 처리 결과는 헤드에서 확인하세요."
            return {"type": "completed", "status": "error", "text": message,
                    "error": message, "usage": None, "tokens": None}

        def sink(params: dict[str, Any]) -> None:  # 연결 계층 루프에서 불린다
            if params.get("type") == "_disconnected":
                disconnected.set()
            tokens = self._settle(stored, params) if params.get("type") == "message.complete" else None
            if secure_turn is not None:
                params = secure_turn.observe(params)
            loop.call_soon_threadsafe(queue.put_nowait, (params, tokens))

        async def join() -> tuple[SessionState, dict[str, Any] | None]:
            """듣기 시작한다. 보안 입력도 같은 순간부터 관측한다: 연결 스레드에서 이어서 만들어 그 사이 이벤트가 끼어들지 못한다."""
            nonlocal secure_turn
            self._turns.session(profile, stored).issued[own.delivery] = own  # 접수 전에 누른 중지도 알게 한다
            if request.resumed:  # 붙는 것은 `_rejoin`이 한다
                return self.pool.listen(profile, stored, sink), None
            state, snapshot = await self.pool.subscribe(profile, stored, sink)
            if listener is not None and isinstance(state, SessionState) and not disconnected.is_set():
                from .head.secure_input_relay import SecureInputTurn
                secure_turn = SecureInputTurn(profile, stored, request.delivery_id, state)
            return state, snapshot

        text = f"{request.context_block}\n\n{request.text}" if request.context_block else request.text
        feed = Feed(self, profile, stored)
        unmeasured = False  # 접수됐을 수 있는데 완료 이벤트를 못 받았다. 끝값을 모르므로 끝날 때 시작값도 '모름'으로 되돌린다
        token = content = receipt = None
        admitted = False
        if request.resumed:
            disconnected.set()  # 재시작도 끊김이다: 금고 중계처럼 끊기지 않은 연결이 있어야 하는 것은 쓰지 않는다
        try:
            state, snapshot = await self.pool.wait(join())
            if secure_turn is not None and preview is not None:
                preview.attach(request.delivery_id, profile, stored, secure_turn)
            if snapshot is not None:
                self._start_from_resume(stored, snapshot)
                await self.pool.wait(self._ensure_verbose(profile, stored, state))
            if self.studio is not None and not request.resumed:
                token = self.studio.bind(profile, stored, state.effective_id, request.delivery_id)
            staff = turn = None
            epoch, seq = getattr(state, "replay_epoch", None), getattr(state, "last_seq", None)
            if (not request.resumed and self.vault_requests is not None and self.vault_relay is not None and state.effective_id == stored
                    and getattr(state, "vault_cursor", False) is True):
                try:
                    staff = self.vault_requests.staff_turn(profile, stored, request.delivery_id)
                except Exception:
                    staff = None  # 금고 확인 실패가 일반 대화를 막지 않게 한다.
            search = None
            if isinstance(state, SessionState) and not disconnected.is_set():
                from .head.search_evidence import SearchEvidence
                search = SearchEvidence(request, state)
            unmeasured = True
            if not request.resumed:
                try:
                    content = await self.pool.wait(self._prompt_params(profile, state, text, request.attachments, request.voice_turn))
                    receipt, admitted = await self.pool.wait(self._submit(profile, stored, state, own, content, request.before_submit))
                except HermesError:
                    unmeasured = False
                    raise
            from .head.vault_relay import VaultCompletion
            completion = VaultCompletion(stored, epoch, seq, receipt)
            if search is not None:
                with self._lock:
                    search.confirm(completion, receipt, self._search_admissions)
            if secure_turn is not None:
                with self._lock:
                    secure_turn.confirm(receipt, self._secure_admissions)
            if staff is not None:
                turn = self.vault_relay.begin(stored, epoch, seq, receipt)
            rejoin = receipt is None
            # 접수번호를 안 뒤에 꺼내므로 그보다 먼저 온 이벤트도 여기서 가려진다.
            while True:
                if rejoin:
                    if hejo_delivery(request.delivery_id) is None:  # 헤드 기억 정리의 차례는 기다리지 않는다. 부른 쪽이 나중에 다시 한다
                        raise HermesUnavailable("Hermes 게이트웨이 연결이 끊겨 답을 끝까지 받지 못했습니다.")
                    for event in await self._rejoin(request, state, feed, own, content, admitted, patient=not completion.observed):
                        if event["type"] == "completed":
                            # 빈 본문은 엔진이 중간 답으로 채운다. 실제 완료 이벤트를 재생했으면 아래의 일반 이벤트 경로를 따른다.
                            yield unconfirmed() if completion.observed else {**event, "tokens": None}
                            return
                        yield event
                    if getattr(state, "replay_idle", False):
                        # sink가 등록한 재생·따라잡기 이벤트보다 뒤에서 확인한다.
                        loop.call_soon(queue.put_nowait, (replay_end, None))
                    rejoin = admitted = False
                params, tokens = await queue.get()
                if params is replay_end:
                    if completion.observed:
                        yield unconfirmed()
                        return
                    continue
                if params.get("type") == "session.info":
                    rows = self._turns.session(profile, stored).rows
                    status = rows.get(own.admission, {}).get("status")
                    stuck = own.stopped or (params.get("payload") or {}).get("queue_held") or any(lost(row) for row in rows.values())
                    if status == "unknown" or status == "queued" and stuck:
                        rejoin = admitted = True  # 끝을 Hermes도 모르거나, 줄이 멈췄거나, 중단한 글이 줄에 남았다. 기록을 보고 푼다
                        continue
                if own.admission and params.get("admission_id") and params["admission_id"] != own.admission:
                    continue  # 같은 세션의 다른 접수(자동 차례, 취소된 알림 등)다. 어느 한쪽에 번호가 없으면 가르지 않는다
                if disconnected.is_set():
                    turn = None
                elif secure_turn is not None and params.get("type") == "tool.start":
                    secure_turn.dispatch(params, listener)
                if turn is not None:
                    try:
                        manager = turn.accept(params)
                        if manager:
                            generation = getattr(manager, "generation", None)

                            def live(conn=None, *, expected=generation, state=state):
                                return (not disconnected.is_set() and state.effective_id == stored
                                        and (conn is None or conn.sessions.get(stored) is state)
                                        and state.vault_cursor and state.replay_epoch == epoch
                                        and (expected is None or (state.subscribed and state.generation == expected)))

                            def capture(req, reference=turn.issued_request):
                                receipts[reference] = req

                            staff(manager, live, capture=capture)
                        ref = turn.wait_request
                        if ref and ref in receipts:
                            def active(original=turn, reference=ref, source=state, changes=state.generation_changes):
                                return (not finished.is_set() and not disconnected.is_set()
                                        and original.waiting(reference) and source.subscribed
                                        and source.effective_id == stored and source.replay_epoch == epoch
                                        and source.vault_cursor and source.generation == original.generation
                                        and source.generation_changes == changes)

                            self.vault_requests.wait_for_result(receipts.pop(ref), ref, active, state.generation_lock)
                    except Exception:
                        finished.set()
                        turn = None
                if params.get("type") == "_disconnected":
                    if token is not None:
                        self.studio.unbind(token)
                        token = None
                    rejoin = True
                    continue
                verified = completion.observe(params)
                if disconnected.is_set() or not verified:
                    search = None
                fingerprint = search.observe(params) if search is not None else None
                if disconnected.is_set() and completion.observed and params.get("type") == "message.complete" and not verified:
                    unmeasured = False
                    yield unconfirmed()
                    return
                for event in feed.take(params):
                    if event["type"] == "completed":
                        event = {**event, "tokens": tokens}
                        if fingerprint and not disconnected.is_set():
                            event["search_url_sha256"], target_digest = fingerprint
                            if target_digest:
                                event["search_target_sha256"] = target_digest
                        unmeasured = False
                    yield event
                    if event["type"] == "completed":
                        return
        finally:
            finished.set()
            own.heard = False
            if secure_turn is not None:
                secure_turn.close()
                if preview is not None:
                    preview.detach(request.delivery_id, secure_turn)
            if token is not None:
                self.studio.unbind(token)
            if unmeasured:
                self._forget_start(stored)
            try:
                await self.pool.wait(self.pool.unsubscribe(profile, stored, sink))
            except Exception:  # noqa: BLE001 - 정리 실패는 무시한다
                pass

    async def _rejoin(self, request: TurnRequest, state: SessionState, feed: Feed, own: Submission, content: dict[str, Any] | None,
                      admitted: bool, patient: bool) -> list[TurnEvent]:
        """같은 번호로 다시 잇는다: 끊겼을 때, 다시 시작해 이어 들을 때, 접수됐는지 모를 때, 내 접수가 결과 모름일 때.

        놓친 이벤트를 모두 재생했으면(연결 계층이 `sink`로 차례대로 넘긴다) 이벤트를 계속 기다린다. 아니면 스냅숏에서 이 전달 id만 찾아
        (계약 2절 **접수 구분**) 끝났으면 완료를, 도는 중이면 그새 달라진 허락·질문을 준다. 접수된 적이 없을 때만 들고 있던 `content`로 다시
        접수하고, 없으면 `NotSubmitted`다. 빈 목록이면 이벤트를 계속 기다린다. `admitted`면 이미 접수된 번호이므로 이벤트가 아니라 기록을 본다.

        닿지 않으면 한도 없이 되풀이한다. 실패로 닫으면 다시 시도가 새 번호로 가서 같은 글이 두 번 실행된다. `patient`가 아니면 한 번만 한다."""
        def ended(status: str, text: str = "", error: str | None = None, usage: Any = None) -> list[TurnEvent]:
            return [{"type": "completed", "status": status, "text": text, "error": error, "usage": usage_from_payload(usage)}]

        async def records() -> dict[str, Any]:
            return await self.pool.wait(self.pool.rpc(profile, "session.resume", {"session_id": stored, "omit_messages": False})) or {}

        profile, stored = request.session.profile, request.session.hermes_session_id
        crashed, error = "Hermes가 갑자기 꺼져 작업을 끝내지 못했습니다", "다시 붙은 뒤 턴의 끝을 찾지 못했습니다."
        for wait in chain(WATCH_BACKOFF_SECONDS, repeat(WATCH_BACKOFF_SECONDS[-1])):
            await asyncio.sleep(wait)
            try:
                snapshot = await self.pool.wait(self.pool.recover(profile, stored, state))
                if snapshot is None:
                    if own.admission and not admitted:
                        await self.pool.wait(self._admit(profile, stored, state, own, own.admission))  # 재생한 이벤트로 번호를 알았을 수 있다
                        return []
                    snapshot = await records()
                rows = pending_rows(snapshot)
                row = next((row for row in rows.values() if row.get("input_id") == own.delivery), None)
                if row is not None:
                    admitted = True
                    await self.pool.wait(self._admit(profile, stored, state, own, row["admission_id"]))
                    if row.get("status") == "started":
                        return [{"type": "started"}, *feed.missed(snapshot)]
                    clear = await self.pool.wait(self._clear_unknown(profile, stored, state, rows))
                    if row.get("status") == "unknown":
                        error = crashed
                        snapshot = await records()  # 풀면서 답이 기록되기도 한다
                    elif clear and not snapshot.get("queue_held") and not own.stopped:
                        return []
                    # 줄이 멈췄거나 중단한 글이다. 두면 끝없이 기다리고, 취소하지 못한 채 닫으면 나중에 실행된다.
                    elif await self.pool.wait(self._withdraw(profile, stored, state.effective_id, row["admission_id"])):
                        return ended("interrupted") if own.stopped else ended("error", error=BLOCKED)
                    else:
                        continue
            except (HermesUnavailable, HermesError) as exc:
                if not patient:
                    return ended("error", error=error)
                if own.stopped:  # 화면에서는 이미 끝났다. 기록을 읽을 때까지 기다리면 다음 글이 막힌다. 줄에 보이는 것만 취소를 확인한다
                    left = self._turns.session(profile, stored).queued(own.delivery)
                    if left is None or await self.pool.wait(self._withdraw(profile, stored, state.effective_id, left)):
                        return ended("interrupted")
                    continue
                if exc.reason == "not_found":
                    return ended("error", error="이 주제의 Hermes 대화가 없어졌습니다. 새 주제를 열어 주세요.")
                if isinstance(exc, HermesUnavailable) and await self._dismissed(profile):
                    return ended("error", error="직원이 Hermes에서 지워져 답을 받을 수 없습니다.")
                continue
            turn = next((turn for turn in finished_turns(snapshot) if turn.delivery == own.delivery), None)
            if turn is not None and turn.status != "error":
                return ended(turn.status, turn.text, usage=(snapshot.get("info") or {}).get("usage"))
            if turn is not None or admitted or own.admission:
                return ended("error", error=error)
            if own.stopped:
                return ended("interrupted")  # 중단한 글은 다시 접수하지 않는다
            if own.stop:
                continue  # 중단의 결과를 기다린다. 거절되면 다시 접수한다
            if content is None:
                raise NotSubmitted("Hermes가 받은 적이 없는 전달입니다.")
            receipt, admitted = await self.pool.wait(self._submit(profile, stored, state, own, content, request.before_submit))
            if receipt is not None:
                return []

    async def _dismissed(self, profile: str) -> bool:
        """직원이 Hermes에서 지워졌는가. 목록을 읽지 못했으면 거짓이다."""
        try:
            names = [p.name for p in await asyncio.to_thread(self.list_profiles)]
        except Exception:  # noqa: BLE001 - 게이트웨이가 꺼져 있다
            return False
        return bool(names) and profile not in names

    def _remember_prompt(self, profile: str, stored: str, payload: dict[str, Any]) -> None:
        """답할 때 쓸 실행 세대를 기억한다(`Feed`가 허락·질문마다 부른다)."""
        prompt_id, generation = payload.get("prompt_id"), payload.get("execution_generation")
        if isinstance(prompt_id, str) and isinstance(generation, int):
            with self._lock:
                key = (profile, stored, prompt_id)
                self._prompts[key] = generation if self._prompts.get(key, generation) == generation else -1

    def _was_answered(self, profile: str, stored: str, prompt_id: str) -> bool:
        with self._lock:
            return (profile, stored, prompt_id) in self._answered

    def _prompt(self, session: SessionRef, prompt_id: str) -> tuple[str, int]:
        """(그 연결의 세션 id, 실행 세대). 이 프로세스가 본 적 없는 요청이면 `session.resume` 스냅숏의 `prompts`에서 찾는다."""
        with self._lock:
            known = self._prompts.get((session.profile, session.hermes_session_id, prompt_id))

        async def find() -> tuple[str, int]:
            _, state, snapshot = await self.pool.ensure_session(session.profile, session.hermes_session_id)
            if known is not None:
                if known < 0:
                    raise HermesError("요청 실행 세대를 확인할 수 없습니다.")
                return state.effective_id, known
            if snapshot is None:
                snapshot = await self.pool.rpc(session.profile, "session.resume", {"session_id": session.hermes_session_id, "omit_messages": True}) or {}
            for item in snapshot.get("prompts") or []:
                if isinstance(item, dict) and item.get("prompt_id") == prompt_id and isinstance(item.get("execution_generation"), int):
                    return state.effective_id, item["execution_generation"]
            raise HermesError("열린 요청을 찾지 못했습니다.")

        return self.pool.run(find())

    def _respond(self, session: SessionRef, method: str, request_id: str, **reply: str) -> None:
        session_id, generation = self._prompt(session, request_id)
        with self._lock:
            self._answered.add((session.profile, session.hermes_session_id, request_id))
        self.pool.call(session.profile, method, {"session_id": session_id, "execution_generation": generation, "prompt_id": request_id, **reply})

    def respond_approval(self, session: SessionRef, request_id: str, choice: str) -> None:
        self._respond(session, "approval.respond", request_id, choice=choice)

    def answer_question(self, session: SessionRef, request_id: str, answers: dict[str, str | None]) -> None:
        """요청 하나 = 문항 하나(`qid`는 `q1`). 비운 답(`None`)은 빈 문자열(건너뛰기)이다."""
        self._respond(session, "clarify.respond", request_id, answer=next(iter((answers or {}).values()), None) or "")

    # -- 설정·중단·끼워 넣기·작업 폴더·압축 ---------------------------------------------------------------------------
    def apply_settings(self, session: SessionRef, settings: RunnerSettings) -> AppliedSettings:
        profile, stored = session.profile, session.hermes_session_id
        outcome: dict[str, AppliedItem] = {}

        def mutate(operation: str, payload: dict[str, Any]) -> dict[str, Any]:
            return self.pool.run(self.pool.mutate(profile, stored, uuid.uuid4().hex, operation, payload))

        if settings.model is not None:
            payload = {"model": settings.model.id, "provider": settings.model.provider}
            try:
                result = mutate("model", payload)
                if result.get("status") == "confirmation_required" and result.get("confirm"):
                    result = mutate("model", {**payload, "confirm": result["confirm"]})
                applied = result.get("status") != "confirmation_required"
                outcome["model"] = AppliedItem(applied=applied, reason=None if applied else "confirmation_required")
            except HermesError as exc:
                outcome["model"] = AppliedItem(applied=False, reason=str(exc))
        if settings.reasoning is not None:
            try:
                mutate("reasoning", {"effort": REASONING_TO_HERMES[settings.reasoning]})
                outcome["reasoning"] = AppliedItem(applied=True)
            except HermesError as exc:
                outcome["reasoning"] = AppliedItem(applied=False, reason=str(exc))
        if settings.yolo is not None:
            try:
                async def yolo() -> None:
                    _, state, _ = await self.pool.ensure_session(profile, stored)
                    await self.pool.rpc(profile, "config.set", {"session_id": state.effective_id, "key": "yolo", "value": "on" if settings.yolo else "off"})

                self.pool.run(yolo())
                outcome["yolo"] = AppliedItem(applied=True)
            except HermesError as exc:
                outcome["yolo"] = AppliedItem(applied=False, reason=str(exc))
        return AppliedSettings(model=outcome.get("model"), reasoning=outcome.get("reasoning"), yolo=outcome.get("yolo"))

    def interrupt(self, session: SessionRef) -> None:
        """지금 실행 중인 차례(자동 차례 포함)를 멈추고, 제출했지만 시작 전인 내 차례는 취소한다. 듣는 차례가 다시 붙는 중이면 기다리지 않고
        바로 `HermesUnavailable`을 낸다."""
        profile, stored = session.profile, session.hermes_session_id

        async def go() -> None:
            s = self._turns.session(profile, stored)
            if (s.open is not None or any(own.heard for own in s.issued.values())) and not self.pool.heard(profile, stored):
                raise HermesUnavailable("Hermes 게이트웨이에 다시 붙는 중입니다.")
            _, state, _ = await self.pool.ensure_session(profile, stored)
            await self._turns.interrupt(profile, stored, state)

        self.pool.run(go())

    def steer(self, session: SessionRef, text: str, attachments: tuple[RunnerAttachment, ...] = (),
              sending: Callable[[], None] = lambda: None) -> None:
        """직접 쓴 글은 `session.redirect`, 음성·고객 등은 `session.steer`. 첨부는 끼워 넣기에 실을 수 없으므로 올린 뒤 참조(`@file:`)를 글 앞에 붙인다. `rejected`면 `HermesError`.
        `sending`은 첨부까지 준비하고 보내기 직전에 부른다."""
        async def go() -> None:
            conn, state, _ = await self.pool.ensure_session(session.profile, session.hermes_session_id)
            sid, generation, changes = state.effective_id, state.generation, state.generation_changes
            turns = self._turns.session(session.profile, session.hermes_session_id)
            if isinstance(session, SteerRef):
                own = turns.issued.get(session.delivery_id)
                admission = session.admission_id or (own.admission if own and own.heard else None)
            else:  # 전달 번호 없이 직접 부르면 지금 듣는 질문이 하나일 때만 그 접수를 쓴다.
                heard = [o.admission for o in turns.issued.values() if o.heard]
                admission = heard[0] if len(heard) == 1 else None

            def same_turn() -> bool:
                row = turns.rows.get(admission) if admission else None
                return (generation is not None and row is not None and row.get("status") == "started"
                        and row.get("execution_generation") == generation)

            if not same_turn():
                raise HermesError("session.steer: 처음 차례의 접수를 확인할 수 없습니다.")
            body = text
            if attachments:
                refs, images = await self._upload(session.profile, sid, attachments)
                refs += [f"@file:{item['path']}" for item in images]
                body = "\n".join([*refs, text])

            def check(current: Connection) -> None:
                if current is not conn or state.effective_id != sid or state.generation_changes != changes or not same_turn():
                    raise HermesError("session.steer: 처음 차례가 바뀌었습니다.")
                sending()

            method = "session.redirect" if isinstance(session, SteerRef) and session.redirect else "session.steer"
            # 같은 연결에서 조회를 먼저 송신하되, 결과는 거절을 해석할 때만 기다린다.
            # 자동 보고가 시작된 뒤 다시 조회하면 다른 세대의 실행 방식을 보게 된다.
            async def execution_mode():
                try:
                    async with asyncio.timeout(5):
                        info = await conn.request("session.info", {"session_id": sid})
                    if (isinstance(info, dict) and info.get("lazy") is False
                            and info.get("execution_generation", generation) == generation):
                        return info.get("api_mode")
                except (HermesError, HermesUnavailable, TimeoutError):
                    pass
                return None

            lookup = None
            try:
                if method == "session.redirect":
                    lookup = asyncio.create_task(execution_mode())
                    await asyncio.sleep(0)  # 조회가 송신에 들어간 뒤 check가 세대와 접수를 다시 대조한다.
                params = {"session_id": sid, "execution_generation": generation, "text": body}
                try:
                    try:
                        result = await self.pool.rpc(session.profile, method, params, before_send=check)
                    except HermesUnsupported as exc:
                        # 선택 메서드가 없다는 JSON-RPC -32601만 미접수로 확정한다.
                        if method != "session.redirect" or not isinstance(exc.__cause__, RpcError) or not exc.__cause__.unknown_method:
                            raise
                        method = "session.steer"
                        result = await self.pool.rpc(session.profile, method, params, before_send=check)
                except RpcError as exc:
                    if exc.in_doubt and not exc.owner_restarting:
                        raise HermesUnavailable("끼워 넣기 접수를 확인하지 못했습니다.") from exc
                    raise
                if isinstance(result, dict) and (result.get("status") == "rejected" or result.get("delivered") is False):
                    if result.get("delivered") is True:
                        raise HermesUnavailable("끼워 넣기 접수를 확인하지 못했습니다.")
                    if method == "session.redirect" and result.get("delivered") is not False:
                        # 일반 redirect는 넣기 전에만 거절한다. Codex의 네이티브 turn/steer는
                        # 송신 후 시간 초과도 거절이다. 새 연결이나 다음 세대의 설정은 증거가 아니다.
                        mode = await lookup
                        if (not isinstance(mode, str) or not mode.strip() or mode == "codex_app_server"
                                or result.get("execution_generation", generation) != generation):
                            raise HermesUnavailable("끼워 넣기 접수를 확인하지 못했습니다.")
                    raise HermesError("끼워 넣지 못했습니다(진행 중인 턴이 받지 않았습니다).")
                if not isinstance(result, dict) or result.get("status") not in ("queued", "redirected"):
                    raise HermesUnavailable("끼워 넣기 접수를 확인하지 못했습니다.")
            finally:
                if lookup is not None and not lookup.done():
                    lookup.cancel()

        self.pool.run(go())

    def set_cwd(self, session: SessionRef, path: str) -> None:
        """`session.mutate operation=workspace`. 진행 중이면 Hermes가 `session_busy`로 거절한다(`HermesError`)."""
        self.pool.run(self.pool.mutate(session.profile, session.hermes_session_id, uuid.uuid4().hex, "workspace", {"cwd": path}))

    def compress(self, session: SessionRef) -> dict[str, int | None] | None:
        """`session.mutate operation=compress`. `noop`이면 `None`, 압축했으면 `session.info`의 `usage`(`{used, limit}`)."""
        profile, stored = session.profile, session.hermes_session_id

        async def go() -> dict[str, int | None] | None:
            result = await self.pool.mutate(profile, stored, uuid.uuid4().hex, "compress", {}, COMPRESS_TIMEOUT_SECONDS)
            if result.get("status") in ("noop", "preview"):
                return None
            _, state, _ = await self.pool.ensure_session(profile, stored)
            try:
                info = await self.pool.rpc(profile, "session.info", {"session_id": state.effective_id})
            except RpcError:
                info = None
            return usage_from_payload((info or {}).get("usage") if isinstance(info, dict) else None) or {"used": None, "limit": None}

        return self.pool.run(go(), COMPRESS_TIMEOUT_SECONDS + ATTACH_TIMEOUT_SECONDS + CONNECT_TIMEOUT_SECONDS)

    def list_models(self, profile: str) -> list[ModelOption]:
        """`model.options`(직원 프로필의 연결). 모델별 한도는 `capabilities[<id>].context_window`가 있을 때만 쓴다(계약 1.4절)."""
        data = self.pool.call(profile, "model.options", {}) or {}
        options: list[ModelOption] = []
        for provider in data.get("providers", []) if isinstance(data, dict) else []:
            if not isinstance(provider, dict) or not provider.get("slug"):
                continue
            caps = provider.get("capabilities") if isinstance(provider.get("capabilities"), dict) else {}
            subscription_route = _subscription_route(provider)
            for model_id in provider.get("models", []):
                cap = caps.get(model_id) if isinstance(caps.get(model_id), dict) else {}
                window = cap.get("context_window")
                window = window if isinstance(window, int) and not isinstance(window, bool) and window > 0 else None
                is_current = bool(provider.get("is_current")) and model_id == data.get("model")
                options.append(ModelOption(
                    provider=provider["slug"], id=model_id, label=model_id, context_window=window,
                    provider_name=provider.get("name") or provider["slug"], current=is_current,
                    subscription_route=subscription_route, external=external_process(provider),
                ))
        return options

def tool_home_profile() -> str:
    """직원 도구를 부른 프로필(요청 범위 홈). 프로세스 홈이 루트이거나 그 프로필 홈일 때만 인정한다(공유 게이트웨이 대응)."""
    from hermes_constants import get_hermes_home

    scoped = Path(get_hermes_home()).resolve(strict=True)
    name = _profile_at(scoped)
    process = process_hermes_home().resolve(strict=True)
    if process not in (scoped, _profile_root()):
        raise HermesUnavailable("직원 프로필 문맥을 확인하지 못했습니다.")
    return name


def _profile_root() -> Path:
    from .hermes_gateway import profile_home

    return profile_home("default").resolve(strict=True)


def _profile_at(home: Path) -> str:
    from .hermes_gateway import profile_home

    root = _profile_root()
    if home == root:
        return "default"
    if home.parent == root / "profiles" and profile_home(home.name) == home:
        return home.name
    raise HermesUnavailable("직원 프로필 문맥을 확인하지 못했습니다.")
