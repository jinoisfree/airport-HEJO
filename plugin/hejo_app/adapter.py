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
from pathlib import Path
from typing import Any, AsyncIterator, Callable

from .auto_turns import AutoTurns, foreign, prompt_of
from .gateway_frames import REASONING_TO_HERMES, FrameTranslator, usage_from_payload, usage_total_from_frame, usage_total_from_info
from .hermes_gateway import GATEWAY_RECONNECT_ATTEMPTS, RECONNECT_BACKOFF_SECONDS, GatewayPool, RpcError, SessionState
from .runner import (
    AppliedItem,
    AppliedSettings,
    AutoTurn,
    HermesError,
    HermesProfile,
    HermesUnavailable,
    ModelOption,
    OpenedSession,
    RunnerAttachment,
    RunnerSettings,
    SessionRef,
    TurnEvent,
    TurnRequest,
)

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
    """계약 1.4절. 현재 창·과거 값(`last_known`)·복수 계정(`accounts`) 중 정확히 한 모양의 사용량 수치만 근거로 삼는다.

    `is_current`와 무관하게 판정하고, 계정 자료는 넘기지 않고 불리언 하나만 돌려준다.
    """
    if (provider.get("slug") not in ("anthropic", "openai-codex")
            or provider.get("authenticated") is not True
            or provider.get("is_user_defined", False) is not False
            or ("auth_type" in provider and provider["auth_type"] not in ("oauth", "oauth_external"))):
        return False
    usage = provider.get("usage")
    if not isinstance(usage, dict) or usage.get("provider", provider["slug"]) != provider["slug"]:
        return False
    if usage.get("unavailable", False) is not False:
        return False
    has_accounts, has_last_known = "accounts" in usage, "last_known" in usage
    if not has_accounts and not has_last_known:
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


class _Disconnected(Exception):
    pass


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

    def open_session(self, profile: str, *, idempotency_key: str, title: str | None = None, cwd: str | None = None) -> OpenedSession:
        """`session.create`. `title`은 보내지 않는다(같은 제목 세션을 되돌려줄 수 있다, 설계 2절)."""
        stored, snapshot = self.pool.run(self.pool.create_session(profile, idempotency_key, cwd))
        self._start_from_create(stored, snapshot)
        self._set_verbose(profile, stored)
        return OpenedSession(hermes_session_id=stored)

    def _set_verbose(self, profile: str, stored: str) -> None:
        """도구 진행 이벤트 보장(계약 2절): 세션 범위 `config.set verbose=all`. 거절돼도 전달은 계속하고 경고는 한 번만."""
        try:
            async def go() -> None:
                _, state, _ = await self.pool.ensure_session(profile, stored)
                await self.pool.rpc(profile, "config.set", {"session_id": state.effective_id, "key": "verbose", "value": VERBOSE_ALL})

            self.pool.run(go())
        except HermesError as exc:
            with self._lock:
                if self._verbose_warned:
                    return
                self._verbose_warned = True
            log.warning("Hermes 세션의 도구 진행 모드를 둘 수 없습니다(%s). 활동 이벤트가 오지 않을 수 있습니다.", type(exc).__name__)

    studio = None
    vault_requests = None
    vault_relay = None
    secure_input_listener = None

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

    async def _submit(self, profile: str, stored: str, session_id: str, delivery_id: str, text: str,
                      attachments: tuple[RunnerAttachment, ...]) -> Any:
        """접수를 낸다. 연결 스레드에서 돌므로 접수번호를 그 뒤 이벤트보다 먼저 등록한다."""
        own = self._turns.submitting(profile, stored, delivery_id)
        try:
            receipt = await self._send_prompt(profile, session_id, delivery_id, text, attachments)
        except BaseException:
            self._turns.refused(profile, stored, own)
            raise
        self._turns.accepted(profile, stored, session_id, own, receipt)
        return receipt

    async def _send_prompt(self, profile: str, session_id: str, delivery_id: str, text: str, attachments: tuple[RunnerAttachment, ...]) -> Any:
        refs, images = await self._upload(profile, session_id, attachments) if attachments else ([], [])
        params: dict[str, Any] = {"session_id": session_id, "text": "\n".join([*refs, text]) if refs else text, "submission_id": delivery_id}
        if images:
            params["attachments"] = images
        return await self.pool.rpc(profile, "prompt.submit", params)

    # -- 턴 --------------------------------------------------------------------------------------------------------
    async def run_turn(self, request: TurnRequest) -> AsyncIterator[TurnEvent]:
        profile, stored = request.session.profile, request.session.hermes_session_id
        loop = asyncio.get_running_loop()
        queue: asyncio.Queue = asyncio.Queue()
        disconnected = threading.Event()
        finished = threading.Event()
        receipts = {}
        raised: set[Any] = set()  # 듣기 시작한 뒤 온 허락·질문의 번호(연결 스레드에서만 만진다)
        replay_end = object()
        secure_turn = None
        listener = self.secure_input_listener

        def unconfirmed():
            message = "연결이 끊겨 직원의 업무 결과를 확인할 수 없습니다. 금고 처리 결과는 헤드에서 확인하세요."
            return {"type": "completed", "status": "error", "text": message,
                    "error": message, "usage": None, "tokens": None}

        def lost(done=None):
            """완료 이벤트 없이 끝난 턴. 끝값을 모르므로 시작값도 '모름'으로 되돌린다."""
            self._forget_start(stored)
            return unconfirmed() if completion.observed or done is None else {**done, "tokens": None}

        def sink(params: dict[str, Any]) -> None:  # 연결 계층 루프에서 불린다
            if params.get("type") == "_disconnected":
                disconnected.set()
            tokens = self._settle(stored, params) if params.get("type") == "message.complete" else None
            if secure_turn is not None:
                params = secure_turn.observe(params)
            unheard = self._turns.unheard_request(profile, stored, params)
            if unheard:
                raised.add(prompt_of(params))
            loop.call_soon_threadsafe(queue.put_nowait, (params, tokens, unheard))

        async def join() -> tuple[SessionState, dict[str, Any] | None]:
            """듣기 시작한다. 앞에서 도는 보이지 않는 차례가 이미 낸 허락·질문도 함께 받는다."""
            joined = await self.pool.subscribe(profile, stored, sink)
            for params in self._turns.open_requests(profile, stored):
                if prompt_of(params) not in raised:
                    loop.call_soon_threadsafe(queue.put_nowait, (params, None, True))
            return joined

        text = f"{request.context_block}\n\n{request.text}" if request.context_block else request.text
        translator, others = (FrameTranslator(answered=lambda prompt_id: self._was_answered(profile, stored, prompt_id))
                              for _ in range(2))  # 이 턴의 것과 앞에서 도는 다른 접수의 것
        submitted = False  # 접수됐을 수 있는 턴이 있다(끝값을 못 받으면 시작값을 '모름'으로 되돌린다)
        measured = False
        token = None
        reconnects = 0
        try:
            state, snapshot = await self.pool.wait(join())
            if snapshot is not None:
                self._start_from_resume(stored, snapshot)
                await self.pool.wait(self._ensure_verbose_async(profile, state.effective_id))
            if self.studio is not None:
                token = self.studio.bind(profile, stored, state.effective_id, request.delivery_id)
            staff = turn = None
            epoch, seq = getattr(state, "replay_epoch", None), getattr(state, "last_seq", None)
            if (self.vault_requests is not None and self.vault_relay is not None and state.effective_id == stored
                    and getattr(state, "vault_cursor", False) is True):
                try:
                    staff = self.vault_requests.staff_turn(profile, stored, request.delivery_id)
                except Exception:
                    staff = None  # 금고 확인 실패가 일반 대화를 막지 않게 한다.
            if listener is not None and isinstance(state, SessionState) and not disconnected.is_set():
                from .head.secure_input_relay import SecureInputTurn
                secure_turn = SecureInputTurn(profile, stored, request.delivery_id, state)
            search = None
            if isinstance(state, SessionState) and not disconnected.is_set():
                from .head.search_evidence import SearchEvidence
                search = SearchEvidence(request, state)
            submitted = True
            try:
                receipt = await self.pool.wait(self._submit(profile, stored, state.effective_id, request.delivery_id, text,
                                                              request.attachments))
            except HermesError:
                submitted = False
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
            # 영수증을 받은 뒤에 꺼내므로 그보다 먼저 온 이벤트도 여기서 가려진다.
            admission = receipt.get("admission_id") if isinstance(receipt, dict) else None
            own_generation = None
            passed = False  # 시작을 못 봤는데 대기열에도 없다: 지금 돌거나 이미 끝났다
            while True:
                params, tokens, unheard = await queue.get()
                if params is replay_end:
                    if completion.observed:
                        measured = True
                        yield lost()
                        return
                    continue
                if foreign(admission, params):  # 같은 세션의 다른 접수(자동 차례, 취소된 알림 등): 이 턴의 것이 아니다
                    asked = [event for event in self._translate(others, params)
                             if event["type"] in ("approval", "question", "request_cancelled")]
                    if unheard:  # 화면에 보이지 않는 차례의 허락·질문: 여기서 보이지 않으면 뒤의 이 턴까지 멈춘다
                        self._remember_prompt(profile, stored, params)
                        for event in asked:
                            yield event
                    generation = params.get("execution_generation")
                    if type(generation) is not int or not (passed if own_generation is None else generation > own_generation):
                        continue
                    # 차례는 하나씩 돈다. 이 턴보다 뒤 차례가 돌고 있으면 이 턴의 완료를 놓친 것이다(재생할 수 없는 끊김).
                    measured = True
                    yield lost({"type": "completed", "status": "error", "text": "", "usage": None,
                                "error": "다시 붙은 뒤 턴의 끝을 찾지 못했습니다."})
                    return
                if type(params.get("execution_generation")) is int and params.get("admission_id") == admission:
                    own_generation = params["execution_generation"]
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
                    reconnects += 1
                    if reconnects > GATEWAY_RECONNECT_ATTEMPTS:
                        done = {"type": "completed", "status": "error", "text": "", "usage": None,
                                "error": "Hermes 게이트웨이 연결이 끊겨 턴을 끝까지 받지 못했습니다."}
                    else:
                        snapshot = await self._recover(profile, stored, state, sink, reconnects)
                        done = self._ended(snapshot, own_generation, admission)
                        passed = passed or (admission is not None and self._left_queue(snapshot, admission))
                    if done is not None:
                        # 스냅숏의 마지막 답은 이전 턴일 수 있다. 빈 본문도 엔진이 중간 답으로 채운다.
                        # 실제 완료 이벤트를 재생한 경우에는 아래의 일반 이벤트 경로를 따른다.
                        measured = True
                        yield lost(done)
                        return
                    if getattr(state, "replay_idle", False):
                        # sink가 등록한 재생·따라잡기 이벤트보다 뒤에서 확인한다.
                        loop.call_soon(queue.put_nowait, (replay_end, None, False))
                    continue
                verified = completion.observe(params)
                if disconnected.is_set() or not verified:
                    search = None
                fingerprint = search.observe(params) if search is not None else None
                if disconnected.is_set() and completion.observed and params.get("type") == "message.complete" and not verified:
                    measured = True
                    yield unconfirmed()
                    return
                self._remember_prompt(profile, stored, params)
                for event in self._translate(translator, params):
                    if event["type"] == "completed":
                        event = {**event, "tokens": tokens}
                        if fingerprint and not disconnected.is_set():
                            event["search_url_sha256"], target_digest = fingerprint
                            if target_digest:
                                event["search_target_sha256"] = target_digest
                        measured = True
                    yield event
                    if event["type"] == "completed":
                        return
        finally:
            finished.set()
            if secure_turn is not None:
                secure_turn.close()
            if token is not None:
                self.studio.unbind(token)
            try:
                await self.pool.wait(self.pool.unsubscribe(profile, stored, sink))
            except Exception:  # noqa: BLE001 - 정리 실패는 무시한다
                pass
            if submitted and not measured:
                self._forget_start(stored)

    @staticmethod
    def _translate(translator: FrameTranslator, params: dict[str, Any]) -> list[TurnEvent]:
        """`run_turn`과 자동 차례가 함께 쓰는 변환. 결제 확인이 필요한 허락에는 표시를 붙인다."""
        events = translator.translate({"method": "event", "params": params})
        for event in events:
            if event["type"] == "approval" and isinstance(params.get("payload"), dict):
                from .head.vault_payment import requires_payment_confirmation
                if requires_payment_confirmation(params["payload"]):
                    event["surface"] = "vault-payment"
        return events

    async def _ensure_verbose_async(self, profile: str, session_id: str) -> None:
        try:
            await self.pool.rpc(profile, "config.set", {"session_id": session_id, "key": "verbose", "value": VERBOSE_ALL})
        except HermesError as exc:
            with self._lock:
                warned, self._verbose_warned = self._verbose_warned, True
            if not warned:
                log.warning("Hermes 세션의 도구 진행 모드를 둘 수 없습니다(%s). 활동 이벤트가 오지 않을 수 있습니다.", type(exc).__name__)

    async def _recover(self, profile: str, stored: str, state: SessionState, sink: Any, attempt: int) -> dict[str, Any] | None:
        """다시 붙는다(놓친 이벤트는 연결 계층이 `sink`로 차례대로 넘긴다). 스냅숏만 받을 수 있으면 그 스냅숏을 돌려준다.
        다시 붙지 못하면 끊김 표시를 다시 넣어 다음 시도로 넘긴다(시도 수는 `run_turn`이 센다)."""
        await asyncio.sleep(RECONNECT_BACKOFF_SECONDS[min(attempt - 1, len(RECONNECT_BACKOFF_SECONDS) - 1)])
        try:
            return await self.pool.wait(self.pool.recover(profile, stored, state))
        except HermesUnavailable:
            sink({"type": "_disconnected"})
            return None

    @staticmethod
    def _left_queue(snapshot: dict[str, Any] | None, admission: str) -> bool:
        """스냅숏의 대기열에 이 접수가 없는가. 목록이 없으면 모른다."""
        pending = snapshot.get("pending") if snapshot is not None else None
        return isinstance(pending, list) and all(not isinstance(row, dict) or row.get("admission_id") != admission for row in pending)

    @staticmethod
    def _ended(snapshot: dict[str, Any] | None, own_generation: int | None, admission: str | None) -> TurnEvent | None:
        """스냅숏으로 본 턴의 끝. 아직 줄에 있거나 돌고 있거나 이벤트로 이어 받았으면 `None`."""
        if snapshot is None or snapshot.get("running"):
            return None
        rows = [row for row in snapshot.get("pending") or [] if isinstance(row, dict)]
        if admission and any(row.get("admission_id") == admission and row.get("status") == "queued" for row in rows):
            # 앞 차례가 끝나고 아직 시작하지 않은 틈이다: 마지막 답은 앞 차례의 것이다.
            if snapshot.get("queue_held") or any(row.get("status") == "unknown" for row in rows):
                return {"type": "completed", "status": "error", "text": "", "usage": None,
                        "error": "Hermes의 대기열이 멈춰 질문이 아직 시작되지 않았습니다. 대기열이 풀리면 나중에 실행될 수 있습니다."}
            return None
        last = next((m for m in reversed(snapshot.get("messages") or []) if isinstance(m, dict) and m.get("role") == "assistant"), None)
        latest = snapshot.get("execution_generation")
        if own_generation is not None and type(latest) is int and latest > own_generation:
            last = None  # 이 턴 뒤에 다른 차례가 돌았다: 마지막 답은 그 차례의 것이다
        if last is None:
            return {"type": "completed", "status": "error", "text": "", "error": "다시 붙은 뒤 턴의 끝을 찾지 못했습니다.", "usage": None}
        content = last.get("content") if isinstance(last.get("content"), str) else ""
        return {"type": "completed", "status": "complete", "text": content, "error": None, "usage": usage_from_payload((snapshot.get("info") or {}).get("usage"))}

    def _remember_prompt(self, profile: str, stored: str, params: dict[str, Any]) -> None:
        if params.get("type") not in ("approval.request", "clarify.request"):
            return
        payload = params.get("payload") if isinstance(params.get("payload"), dict) else {}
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

    def respond_approval(self, session: SessionRef, request_id: str, choice: str) -> None:
        session_id, generation = self._prompt(session, request_id)
        with self._lock:
            self._answered.add((session.profile, session.hermes_session_id, request_id))
        self.pool.call(session.profile, "approval.respond", {"session_id": session_id, "execution_generation": generation,
                                                             "prompt_id": request_id, "choice": choice})

    def answer_question(self, session: SessionRef, request_id: str, answers: dict[str, str | None]) -> None:
        """요청 하나 = 문항 하나(`qid`는 `q1`). 비운 답(`None`)은 빈 문자열(건너뛰기)이다."""
        session_id, generation = self._prompt(session, request_id)
        answer = next(iter(answers.values()), None) if answers else None
        with self._lock:
            self._answered.add((session.profile, session.hermes_session_id, request_id))
        self.pool.call(session.profile, "clarify.respond", {"session_id": session_id, "execution_generation": generation,
                                                            "prompt_id": request_id, "answer": answer or ""})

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
                    result = mutate("model", {**payload, "confirm": result["confirm"]})  # 사용자가 직접 고른 모델이다
                applied = result.get("status") not in ("confirmation_required",)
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
        """지금 실행 중인 차례(자동 차례 포함)를 멈춘다. 제출했지만 시작 전인 내 차례는 시작되면 바로 멈춘다."""
        async def go() -> None:
            _, state, _ = await self.pool.ensure_session(session.profile, session.hermes_session_id)
            await self._turns.interrupt(session.profile, session.hermes_session_id, state)

        self.pool.run(go())

    def steer(self, session: SessionRef, text: str, attachments: tuple[RunnerAttachment, ...] = ()) -> None:
        """`session.steer`. 첨부는 끼워 넣기에 실을 수 없으므로 올린 뒤 참조(`@file:`)를 글 앞에 붙인다. `rejected`면 `HermesError`."""
        async def go() -> None:
            _, state, _ = await self.pool.ensure_session(session.profile, session.hermes_session_id)
            body = text
            if attachments:
                refs, images = await self._upload(session.profile, state.effective_id, attachments)
                refs += [f"@file:{item['path']}" for item in images]
                body = "\n".join([*refs, text])
            if state.generation is None:
                raise HermesError("session.steer: 실행 세대를 모릅니다.")
            result = await self.pool.rpc(session.profile, "session.steer", {"session_id": state.effective_id, "execution_generation": state.generation, "text": body})
            if not isinstance(result, dict) or result.get("status") not in ("queued", "redirected") or result.get("delivered") is False:
                raise HermesError("끼워 넣지 못했습니다(진행 중인 턴이 받지 않았습니다).")

        self.pool.run(go())

    def set_cwd(self, session: SessionRef, path: str) -> None:
        """`session.mutate operation=workspace`. 진행 중이면 Hermes가 `session_busy`로 거절한다(`HermesError`)."""
        self.pool.run(self.pool.mutate(session.profile, session.hermes_session_id, uuid.uuid4().hex, "workspace", {"cwd": path}))

    def compress(self, session: SessionRef) -> dict[str, int | None] | None:
        """`session.mutate operation=compress`. `noop`이면 `None`, 압축했으면 `session.info`의 `usage`(`{used, limit}`)."""
        profile, stored = session.profile, session.hermes_session_id

        async def go() -> dict[str, int | None] | None:
            result = await self.pool.mutate(profile, stored, uuid.uuid4().hex, "compress", {})
            if result.get("status") in ("noop", "preview"):
                return None
            _, state, _ = await self.pool.ensure_session(profile, stored)
            try:
                info = await self.pool.rpc(profile, "session.info", {"session_id": state.effective_id})
            except RpcError:
                info = None
            return usage_from_payload((info or {}).get("usage") if isinstance(info, dict) else None) or {"used": None, "limit": None}

        return self.pool.run(go())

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
                    subscription_route=subscription_route,
                ))
        return options

def device_home_profile() -> str:
    """The current agent may run in a profile scope inside a shared gateway process."""
    from hermes_constants import get_hermes_home

    return _profile_at(Path(get_hermes_home()).resolve(strict=True))


def head_home_profile() -> str:
    """요청 범위 홈의 프로필. 프로세스 홈이 루트이거나 그 프로필 홈일 때만 인정한다(공유 게이트웨이 대응)."""
    from hermes_constants import get_hermes_home

    scoped = Path(get_hermes_home()).resolve(strict=True)
    name = _profile_at(scoped)
    process = process_hermes_home().resolve(strict=True)
    if process not in (scoped, _profile_root()):
        raise HermesUnavailable("헤드 프로필 문맥을 확인하지 못했습니다.")
    return name


def _profile_root() -> Path:
    from .hermes_gateway import profile_home

    return profile_home("default").resolve(strict=True)


def studio_home_profile() -> str:
    """프로세스 홈이 표준 프로필 위치와 일치할 때만 이름을 반환한다."""
    return _profile_at(process_hermes_home().resolve(strict=True))


def _profile_at(home: Path) -> str:
    from .hermes_gateway import profile_home

    root = profile_home("default").resolve(strict=True)
    if home == root:
        return "default"
    if home.parent == root / "profiles" and profile_home(home.name) == home:
        return home.name
    raise HermesUnavailable("개발실 프로필 문맥을 확인하지 못했습니다.")
