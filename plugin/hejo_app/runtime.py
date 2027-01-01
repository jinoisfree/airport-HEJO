"""플러그인 실행 환경(저장소·이벤트·엔진·서비스)을 한 덩어리로 만들고, 프로세스 안에서 하나만 둔다.

- DB 위치는 **요청 범위가 아니라 프로세스 시작 시점 프로필의 홈** 기준 `$HERMES_HOME/hejo_app/hejo.db`로 고정한다(계약 1.3절).
- 기본값(실제 Hermes 어댑터)은 HEJO 웹 서비스가 켜질 때(`api.py`의 lifespan), 그 밖의 프로세스에서는 첫 요청에서 만든다.
  시험은 `install()`로 가짜 Hermes가 든 환경을 끼운다.
"""

from __future__ import annotations

import asyncio
from concurrent.futures import ThreadPoolExecutor
import json
import logging
import os
import re
import stat
import threading
from dataclasses import dataclass, field
from datetime import timedelta
from pathlib import Path
from typing import Any, Callable

from . import CONTRACT_VERSION, PLUGIN_VERSION, choice_cards, choice_tool, dev_announce
from . import attachments as attachments_mod, workspace as workspace_mod
from .announce import Announcer
from .artifacts.repo import ArtifactRepo
from .clock import Clock, SystemClock, format_ts
from .customer_channel import CustomerChannelSync
from .constants import (EVENT_RETENTION_COUNT, FOLLOW_UP_WATCH_HOURS, FOLLOW_UP_WATCH_MAX_SESSIONS, HEAD_SMS_TICK_SECONDS,
                        SCHEDULE_POLL_SECONDS,
                        SSE_KEEPALIVE_SECONDS, SSE_RETRY_MS)
from .engine import Engine
from .events import EventBus
from .format_guide import _customer_topic
from .hire import load_templates
from .push import Push, create_push
from .hermes_cron import HermesCron
from .runner import CustomerSessionReader, HermesAdmin, HermesRunner, SessionRef
from .schedules import Schedules
from .secret_sessions import SecretSessions
from .service import Service
from .store import Store
from .views import Views

DB_RELATIVE_PATH = Path("hejo_app") / "hejo.db"


@dataclass
class Runtime:
    store: Store
    bus: EventBus
    views: Views
    announcer: Announcer
    engine: Engine
    service: Service
    runner: HermesRunner
    admin: HermesAdmin
    clock: Clock
    customers: CustomerChannelSync | None = None
    keepalive_seconds: float = SSE_KEEPALIVE_SECONDS
    retry_ms: int = SSE_RETRY_MS
    auto_poll: bool = False   # 참이면 이벤트 루프 안에서 처음 `get_runtime()`을 부를 때 배경 작업을 시작한다(실제 어댑터 경로)
    tasks: list[asyncio.Task] = field(default_factory=list)  # `ensure_background`가 시작한 작업. 비어 있으면 아직 시작하지 않은 것이다
    secure_listener: _SecureInputListener | None = None
    receiver: object | None = None  # 가계부 수신기(`open_receiver`)
    studio_listener: Any = None
    tool_listener: Any = None  # 다른 프로세스의 직원 도구를 받는 통로(`tool_relay.Listener`)
    head: Any = None  # `head.Head`: 헤드 기억과 도구(작업기는 `ensure_background`에서 시작한다)
    head_caught_up: bool = False  # 위임 보고의 시작 복구를 했는가(`head_catch_up`, 한 번만)
    push: Push | None = None  # 아이폰 알림. API는 요청 때마다 이 자리를 읽는다
    owner_pid: int = field(default_factory=os.getpid, init=False)

    def attach_studio(self, bridge) -> None:
        """시작 중 신원 정책을 가진 로컬 중계를 한 번만 결합한다."""
        if self.studio_listener is not None:
            raise RuntimeError("개발실 중계가 이미 연결되어 있습니다.")
        studio = self.service.studio
        verified, execute = bridge.verified, bridge.execute
        listener = bridge.listen(studio)
        self.studio_listener = listener
        studio.verified, studio.execute = verified, execute

    def ensure_background(self) -> None:
        """배경 작업을 (아직 없으면) 이벤트 루프 안에서 시작한다. 루프 밖에서 부르면 아무것도 하지 않는다."""
        if self.push is not None:
            self.push.start()  # 고객 채널이 없는 설치에서도 알림은 돈다
        self.engine.bind_loop()  # 연결 스레드가 넘긴 자동 차례를 이 루프에서 돌린다(6절 **후속 답**)
        if not self.auto_poll or self.customers is None or self.tasks:
            return
        try:
            asyncio.get_running_loop()
        except RuntimeError:
            return
        self.engine.start_daily()
        self.customers.start()
        if self.head is not None:
            self.service.head_desk.loop = asyncio.get_running_loop()  # 도구 스레드의 연결 전송이 이 루프로 넘어온다
            self.head.worker.start()
            if self.head.external.sync:
                self.head.external.sync.start()
        self.open_receiver()
        from . import finance
        work = [self._after_gateway(), _schedule_ticks(self.service.schedules),
                finance.scheduler(self.store, self.runner, self.open_receiver)]
        if getattr(self.service, "studio_jobs", None) is not None:
            work.append(_studio_ticks(self.service))
        if getattr(self.service, "vault_staff", None) is not None:
            work.append(_staff_ticks(self.service.vault_staff))
        if self.service.head_settings is not None:
            work.append(_settings_ticks(self.service.head_settings))  # 헤드가 바꾼 설정의 만료
        if self.service.head_sms is not None:
            self.service.head_sms.recover()
            work.append(_sms_ticks(self.service.head_sms))  # 문자 카드의 만료와 새 문자 알림
        work.append(_secret_ticks(SecretSessions(self.store, self.runner)))  # 지운 시크릿 대화의 Hermes 기록
        self.tasks = [asyncio.create_task(each) for each in work]

    def open_receiver(self) -> None:
        """가계부 수신기를 연다. 열려 있으면 그대로 두고, 열지 못하면 가계부 작업이 다음 주기에 다시 부른다."""
        if self.receiver is not None:
            return
        from . import finance
        try:
            self.receiver = finance.ingress.start(lambda token, body: finance.accept(self.store, token, body))
        except (OSError, ValueError, RuntimeError):  # 마지막은 받는 스레드를 만들지 못한 때
            import logging
            logging.getLogger(__name__).error("가계부 수신기 포트를 확인해 주세요.")

    async def _after_gateway(self) -> None:
        """직원 목록이 읽힌 뒤(게이트웨이가 준비된 뒤) 한 번씩 할 시작 작업. 한 단계가 실패해도 다음으로 간다."""
        while True:
            try:
                await self.service._profiles()
                break
            except Exception:  # noqa: BLE001 - 아직 준비되지 않았다
                await asyncio.sleep(30)
        if self.head is not None:
            try:
                # 지금 헤드의 꺼진 hejo_head를 다시 켜고(계약 6절 **헤드 툴셋 되살리기**) 보안 입력 툴셋도 맞춘다(75차). 둘 다 최선 노력.
                await self.service.head_desk.sync_head_toolsets()
            except Exception as exc:  # noqa: BLE001
                import logging
                logging.getLogger("hejo_app").warning("헤드 툴셋을 맞추지 못했습니다: %s", type(exc).__name__)
            self.head_catch_up()
        # 6단계 이전 프로젝트도 Hermes 프로젝트로 등록한다(실패는 경고만)
        await asyncio.to_thread(self.service.reconcile_workspace_registrations)

    def head_catch_up(self) -> int:
        """위임 보고의 시작 복구(계약 6절 **위임과 자동 보고**의 중단과 복구). `engine.recover()`가 끝난 뒤, 전달을 시작할 수 있는
        이벤트 루프 안에서 한 번만 한다. 저장된 상태만 보므로 이 사이에 다시 꺼져도 다음 시작에서 같은 판단을 한다.
        복구가 닫은 위임은 뒤에 찾을 수 없으므로, 알릴 원래 주제(`Topic.waiting_on`)는 복구 전에 모아 둔다."""
        if self.head is None or self.head_caught_up:
            return 0
        self.head_caught_up = True
        made = 0
        try:
            origins = dict.fromkeys(d.origin_topic_id for d in self.head.mem.delegations_open())
            made = self.head.catch_up()
            for topic_id in origins:
                self.announcer.topic(topic_id)
        except Exception:  # noqa: BLE001 - 헤드 쪽 실패가 시작을 막지 않는다
            import logging
            logging.getLogger("hejo_app").warning("위임 보고 복구를 하지 못했습니다.", exc_info=True)
        return made

    async def shutdown(self) -> None:
        # 들어오는 길(자동 차례, 직원 도구)을 먼저 막고 엔진과 저장소를 맨 뒤에 닫는다.
        # 다른 실행 환경이 같은 러너를 이어 쓰면 그쪽 연결은 건드리지 않는다. 남은 후속 답은 `engine.shutdown`이 정리한다
        if self.push is not None:
            await self.push.close()  # 끝내면서 생기는 이벤트로 아이폰을 울리지 않는다
        if getattr(self.runner, "auto_turn_listener", None) == self.engine.accept_auto_turn:
            self.runner.auto_turn_listener = None
        if self.tool_listener is not None:
            await asyncio.to_thread(self.tool_listener.close)
            self.tool_listener = None
        self.service.mac_preview.shutdown()
        if getattr(self.runner, "mac_preview", None) is self.service.mac_preview:
            self.runner.mac_preview = None
        await asyncio.to_thread(self.service.secure_browser_sessions.shutdown)
        await asyncio.to_thread(self.service.secure_screens.shutdown)
        if self.secure_listener is not None:
            self.runner.secure_input_listener = None
            await asyncio.to_thread(self.secure_listener.close)
            self.secure_listener = None
        self.engine.devices.shutdown()
        studio = self.service.studio
        studio.verified = studio.consent = studio.execute = None
        if self.studio_listener is not None:
            await asyncio.to_thread(self.studio_listener.close)
            self.studio_listener = None
        for task in self.tasks:
            task.cancel()
        await asyncio.gather(*self.tasks, return_exceptions=True)
        self.tasks = []
        if self.receiver is not None:  # 가계부 작업이 멈춘 뒤에 닫는다(도는 동안 닫으면 다시 열 수 있다)
            from .finance_ingress import stop
            await asyncio.to_thread(stop, self.receiver)
            self.receiver = None
        if self.customers is not None:
            await self.customers.stop()
        if self.head is not None:
            await self.head.worker.stop()
            if self.head.external.sync:
                await self.head.external.sync.stop()
            self.head.external.store.close()
        await self.engine.shutdown()
        self.store.close()


def db_path_for(home: Path | str) -> Path:
    return Path(home) / DB_RELATIVE_PATH


def build_runtime(
    home: Path | str,
    runner: HermesRunner,
    admin: HermesAdmin,
    *,
    clock: Clock | None = None,
    retention: int = EVENT_RETENTION_COUNT,
    keepalive_seconds: float = SSE_KEEPALIVE_SECONDS,
    recover: bool = True,
    customers: CustomerSessionReader | None = None,
    poll: bool = False,
    poll_seconds: float | None = None,
    hermes_status: Callable[[], dict[str, Any]] | None = None,
    studio_bridge=None,
    cron: HermesCron | None = None,
    local: bool = False,
) -> Runtime:
    """`home`(시작 프로필의 `$HERMES_HOME`) 아래 DB를 열어(없으면 만들고, 있으면 이행) 실행 환경을 만든다.

    `customers`는 고객 세션 읽기 구현(10단계). 없으면 고객 채널 발견·가져오기를 하지 않는다. `poll`이 참이면 첫 `get_runtime()`에서
    주기 작업이 시작된다(시험은 거짓으로 두고 `runtime.customers.run_once()`를 직접 부른다). `hermes_status`는 `GET /health`의
    `hermes`(계약 6절)를 주는 함수다. 없으면 `runner.compat_report`, 그것도 없으면 `unknown`. `cron`은 Hermes 예약의 접점이다(없으면 예약
    기능만 `hermes_unavailable`)."""
    clock = clock or SystemClock()
    store = Store(db_path_for(home), clock)
    bus = EventBus(store, retention=retention)
    views = Views(store)
    announcer = Announcer(store, bus, views)
    engine = Engine(store, bus, views, runner, announcer, admin.get_agent_config)
    engine.secret_toolsets = admin.secret_toolsets
    sync = CustomerChannelSync(store, bus, views, announcer, customers, clock, **({} if poll_seconds is None else {"poll_seconds": poll_seconds}))
    service = Service(
        store=store, bus=bus, views=views, runner=runner, admin=admin, engine=engine, announcer=announcer,
        templates=load_templates(), clock=clock, plugin_version=PLUGIN_VERSION, contract_version=CONTRACT_VERSION, customers=sync,
        hermes_status=hermes_status or getattr(runner, "compat_report", None) or _unknown_hermes,
    )
    engine.artifacts = service.artifacts = views.artifacts = ArtifactRepo(store)
    service.schedules = Schedules(store, cron or HermesCron(None), clock, bus, views, announcer, service=service)
    views.schedule_mark = service.schedules.book.mark
    head = _build_head(store, runner, clock, service)
    engine.head = service.head = head
    from .head.secure_input import SecureInputs
    from .head.secure_screen_protocol import SecureScreens
    from .head.secure_browser_session import SecureBrowserSessions
    from .head.mac_preview import MacPreview

    service.mac_preview = MacPreview(service)
    if hasattr(runner, "mac_preview"):
        runner.mac_preview = service.mac_preview
    service.secure_browser_sessions = SecureBrowserSessions()
    service.secure_screens = SecureScreens()
    service.secure_inputs = SecureInputs()  # 75차 보안 입력 요청(메모리만)
    engine.secure_inputs = service.secure_inputs  # 검색 결과 사진의 인증 화면 보호(설계 4.6)
    from .head.result_photo import ResultPhotos
    # 사용자가 부탁한 결과 사진(메모리만). 도구가 찍고 엔진이 답에 붙인다.
    service.result_photos = engine.result_photos = head.ops.photos = ResultPhotos(service.secure_inputs)
    from .head.vault_requests import VaultRequests
    service.vault_requests = VaultRequests(service)
    from .skill_notes import SkillNotes
    service.skill_notes = SkillNotes(service)  # 스킬 장터 보조(준비물·쉬운 설명)
    from .skill_catalog import SkillCatalog
    from .skill_words import SkillWords
    service.skill_catalog = SkillCatalog(Path(home) / DB_RELATIVE_PATH.parent)  # 공개 스킬 전체 목록(대화 DB와 다른 파일)
    service.skill_words = SkillWords(store)  # 한글 검색어 풀이
    engine.vault_consent = service.vault_requests.consent_from_hermes
    engine.vault_payment_finished = service.vault_requests.payment_finished
    workspace_mod.ensure_all(store)  # 작업 폴더가 없는 프로젝트(스키마 이행 직후 등)에 기본 폴더를 만든다
    attachments_mod.sweep(store)  # 7일 지난 첨부 정리(시작 때)
    runtime = Runtime(store, bus, views, announcer, engine, service, runner, admin, clock, customers=sync,
                      keepalive_seconds=keepalive_seconds, auto_poll=poll and customers is not None, head=head,
                      push=create_push(store, bus, views, clock))
    # 개발실의 별도 DB 연결까지 성공해야 복구할 전달을 꺼내고 세션 감시를 시작할 수 있다.
    # 조립 중에는 아직 배경 작업과 수신기가 없으므로 실패하면 열린 저장소만 닫는다.
    try:
        if local:
            _attach_local_studio(runtime)
            _attach_staff(runtime)
        if recover:
            choice_cards.expire(store)
            engine.recover()
        sessions = _recent_sessions(store, clock) if hasattr(runner, "watch_sessions") else None
        if local:
            _attach_tools(runtime, Path(home))
    except BaseException:
        head.external.store.close()
        store.close()
        raise
    if hasattr(runner, "secure_input_listener"):
        runtime.secure_listener = _SecureInputListener(runtime, Path(home))
        runner.secure_input_listener = runtime.secure_listener
    if hasattr(runner, "auto_turn_listener"):  # 러너가 자동 차례를 내기 시작하기(`watch_sessions`) 전에 연결한다
        engine.bind_loop()
        runner.auto_turn_listener = engine.accept_auto_turn
    if sessions is not None:
        runner.watch_sessions(sessions)
    if studio_bridge is not None:
        from .errors import ApiError
        try:
            runtime.attach_studio(studio_bridge)
        except (OSError, ApiError):
            import logging
            logging.getLogger("hejo_app").warning("개발실 중계가 준비되지 않아 실행을 차단했습니다.")
    return runtime


def _recent_sessions(store: Store, clock: Clock) -> list[SessionRef]:
    """시작할 때 다시 들을 세션(계약 6절 **후속 답**의 재시작): 최근에 전달이 끝난 순서. 고객 채널 주제는 후속 답이 없으므로 뺀다.
    보관된 주제는 뺄 근거가 없다: 보관 뒤에 끝난 백그라운드 작업의 답도 그 주제에 남는다(실행 중일 때와 같다)."""
    since = format_ts(clock.now() - timedelta(hours=FOLLOW_UP_WATCH_HOURS))
    rows = store.all(
        "SELECT s.profile, s.hermes_session_id, s.topic_id FROM topic_sessions s JOIN deliveries d ON d.topic_session = s.id "
        "WHERE s.hermes_session_id IS NOT NULL AND d.state IN ('done','failed') AND d.finished_at >= ? "
        "GROUP BY s.id ORDER BY MAX(d.finished_ord) DESC", (since,))
    refs = [SessionRef(r["profile"], r["hermes_session_id"]) for r in rows if not _customer_topic(store, r["topic_id"])]
    return refs[:FOLLOW_UP_WATCH_MAX_SESSIONS]


def _build_head(store: Store, runner: HermesRunner, clock: Clock, service: Service):
    """헤드 모듈을 조립하고 서비스에 지정·범위·연결 전송 창구(`head_desk`)를 건다."""
    from .finance_lead import current
    from .finance_store import state_for
    from .head import Head, HeadDesk
    from .head_schedule import HeadSchedule
    from .head_settings.desk import SettingsDesk
    from .sms.desk import SmsDesk

    def finance_lead() -> str:
        with state_for(store, read_only=True) as state:
            return current(state)[0]

    head_schedule = HeadSchedule(service)
    head = Head(store, runner, clock, send=lambda request: service.head_desk.send(request), finance_lead=finance_lead,
                post=lambda request: service.head_desk.report(request),
                wake=lambda request: service.head_desk.wake(request),
                guard_ready=guard_ready, wake_enter=wake_enter, wake_exit=wake_exit,
                dev=lambda: getattr(service, "head_dev", None),  # 개발 작업 서비스는 헤드보다 늦게 붙는다
                schedules=lambda: head_schedule,
                settings=lambda: service.head_settings,
                sms=lambda: service.head_sms)
    head.worker.admin = service.admin
    head.worker.internal_conflicts = service.internal_conflicts
    head.worker.groups = service.groups
    service.head_desk = HeadDesk(service, head)
    head.external.data.tell = service.head_desk.leave_note
    service.views.head_links = head.relay.links  # 헤드 답의 위임 줄(계약 5절 `Message.delegations`)
    service.views.head_waiting = head.mem.waiting_on  # 헤드가 맡기고 기다리는 직원(계약 5절 `Topic.waiting_on`)
    settings = service.head_settings = SettingsDesk(service)
    service.views.setting_changes = settings.message_changes
    service.views.setting_marks = settings.topic_marks
    service.views.setting_waits = settings.waiting_topics
    sms = service.head_sms = SmsDesk(service, guard_ready)
    service.views.sms_cards = sms.message_cards
    service.views.sms_waits = sms.waiting_topics
    try:
        head.files.sweep()  # 헤드 저장소의 행 없는 파일(쓰다 만 것) 정리(시작 때)
    except Exception:  # noqa: BLE001 - 저장소 정리 실패가 시작을 막지 않는다
        import logging
        logging.getLogger("hejo_app").warning("헤드 저장소를 정리하지 못했습니다.")
    return head


def _unknown_hermes() -> dict[str, Any]:
    return {"status": "unknown", "version": None, "missing": []}


_lock = threading.Lock()
_current: Runtime | None = None
_factory: Callable[[], Runtime] | None = None


def install(runtime: Runtime) -> None:
    """이미 만든 실행 환경을 쓰게 한다(시험)."""
    global _current
    with _lock:
        _current = runtime


def configure(factory: Callable[[], Runtime] | None) -> None:
    """첫 요청에서 실행 환경을 만들 공장을 바꾼다(시험: DB를 열 수 없는 경우 등). `None`이면 기본(실제 어댑터)."""
    global _factory
    with _lock:
        _factory = factory


def reset() -> None:
    global _current, _factory
    with _lock:
        _current = None
        _factory = None
    with _guard_lock:
        _guard_profiles().clear()
        _waking.clear()


# -- 먼저 말 걸기의 도구 관문(계약 1.9.1절 **도구 관문**, 6절 **먼저 말 걸기**) ---------------------------------------------
# 관문 준비 상태(훅 등록이 성공한 프로필)와 깨우기 세션 표시((프로필, Hermes 세션))는 프로세스 메모리에만 둔다.
# 준비 상태는 `sys.modules`의 공용 자리에 둔다: 훅을 등록하는 플러그인 루트(`plugin/__init__.py`)는 이 모듈과 다른 모듈 인스턴스로
# 올라올 수 있고, 대시보드가 이 런타임을 불러오기 전에 등록이 끝날 수도 있다. 같은 프로세스면 불러온 순서와 무관하게 같은 집합을 본다.
_guard_lock = threading.Lock()


def _guard_profiles() -> set:
    import sys
    import types

    from .constants import HEAD_GUARD_STATE_MODULE

    state = sys.modules.get(HEAD_GUARD_STATE_MODULE)
    if state is None or not isinstance(getattr(state, "profiles", None), set):
        state = types.ModuleType(HEAD_GUARD_STATE_MODULE)
        state.profiles = set()
        sys.modules[HEAD_GUARD_STATE_MODULE] = state
    return state.profiles


_waking: set[tuple[str, str]] = set()
WAKE_TOOL_BLOCKED = "먼저 말을 거는 턴에서는 도구를 쓸 수 없습니다. 알리는 글만 써 주세요."


def mark_guard(profile: str) -> None:
    """그 프로필의 `pre_tool_call` 훅 등록이 성공했다(플러그인 `register`가 부른다)."""
    if isinstance(profile, str) and profile:
        with _guard_lock:
            _guard_profiles().add(profile)


def guard_ready(profile: str) -> bool:
    """그 프로필의 도구 관문이 준비됐는가. 준비되지 않으면 깨우기 턴을 시작하지 않는다."""
    if not isinstance(profile, str) or not profile:
        return False
    with _guard_lock:
        return profile in _guard_profiles()


def wake_enter(profile: str, session_id: str) -> None:
    """엔진이 깨우기 턴을 시작하기 직전에 적는다."""
    with _guard_lock:
        _waking.add((profile, session_id))


def wake_exit(profile: str, session_id: str) -> None:
    """엔진이 깨우기 턴이 끝나면(어떻게 끝나든) 지운다."""
    with _guard_lock:
        _waking.discard((profile, session_id))


def _wake_status(profile: Any, session_id: Any) -> bool | None:
    """깨우기 여부. 조회 오류로 불명확한 경우(None)는 기기 도구의 예외도 허용하지 않는다."""
    if not (isinstance(profile, str) and profile and isinstance(session_id, str) and session_id):
        return False
    with _guard_lock:
        if (profile, session_id) in _waking:
            return True
    with _lock:
        current = _current
    if current is None or current.head is None:
        return False
    try:
        return bool(current.head.mem.wake_turn(profile, session_id))
    except Exception:  # 깨우기 표시는 후속 차례까지 남지 않는다. 같은 세션의 현재 전달을 다시 확인한다.
        try:
            turn = current.store.executing_turn_of(profile, session_id)
            if turn and not (turn.wake_id or turn.follow_up_of or turn.relay_id):
                if current.store.scalar("SELECT written_by FROM messages WHERE id=?", (turn.message_id,)) == "user":
                    return False
        except Exception:
            pass
        return None


def _wake_turn(profile: Any, session_id: Any) -> bool:
    return _wake_status(profile, session_id) is not False


def _device_turn(current, profile, session_id, *, waking):
    turn = current.store.executing_turn_of(profile, session_id)
    if turn and (waking or turn.wake_id or turn.follow_up_of):
        # 자동 차례의 예외는 그 차례에서 직접 접수한 사용자 글의 맥에만 적용한다.
        if not current.engine.devices.has_accepted_channel(turn.id):
            return None
    return turn


def tool_guard(profile: str, session_id: str, tool_name: str) -> dict | None:
    """`pre_tool_call` 훅. 깨우기 턴에서는 헤드 도구와 사용자가 직접 이은 기기 도구만 허용한다.
    Hermes는 훅의 예외를 거부로 보지 않으므로 어떤 경우에도 예외를 밖으로 내지 않는다."""
    try:
        from .constants import HEAD_TOOLSET

        if tool_name == HEAD_TOOLSET:
            return None  # action별 거절은 헤드 도구가 한다
        waking = _wake_status(profile, session_id)
        if waking is False:
            return None
        if waking is True and tool_name == "hejo_device":
            with _lock:
                current = _current
            if current and _device_turn(current, profile, session_id, waking=True):
                return None
    except Exception:  # 훅의 예외를 Hermes에 넘기면 호출이 허용된다.
        pass
    return {"action": "block", "message": WAKE_TOOL_BLOCKED}


def _attach_local_studio(runtime: Runtime) -> None:
    from .studio.device_consent import DeviceConsent
    from .studio.packages import LocalPackages

    packages = LocalPackages()
    studio = runtime.service.studio
    # 부여·연결과 푸시가 같은 일회 번호와 등록부를 쓴다(계약 6절 **기기 서명**).
    consent = runtime.service.studio_consent = DeviceConsent()
    studio.consent = consent.verify
    studio.verified = packages.verified
    studio.execute = packages.execute
    from .studio.service import ServiceChat, StudioAdmin, build_jobs, studio_library

    from .dev_announce import DevNotifier
    from .dev_defaults import DevDefaults
    from .head_dev import HeadDev
    from .studio.development import JobService

    service = runtime.service
    store, views = service.store, service.views
    chat = service.studio_chat = ServiceChat(service)
    # 짝인 작업의 표시 값이 바뀌면 그 헤드 주제의 `topic.updated`를 서버의 이벤트 루프에서 낸다(계약 11.3절).
    jobs = service.studio_jobs = build_jobs(store.path, consent, chat=chat,
                                            admin=StudioAdmin(service, chat), library=studio_library(service, chat),
                                            notify=DevNotifier(service.bus, views, lambda: chat.loop))
    service.dev_defaults = jobs.defaults = DevDefaults(store, jobs.flow_models)  # 모델 목록은 개발실에서 읽는다
    # 헤드 주제와 개발 작업의 짝(계약 5절 `Topic.dev_link`·`offers`·`sign_request`, 6절 `card_topics`): 주제 응답은 저장된 작업 행만 읽는다.
    views.dev_links = lambda head_topic_id: jobs.ship.link(store.conn, head_topic_id)
    views.dev_waits = lambda: JobService.head_waits(store.conn)
    service.head_dev = HeadDev(service)  # 헤드 도구의 dev_list·dev_start·dev_tell·dev_ship이 쓰는 창구
    # dev_lead 고용 뒤 지정된 팀장이 없으면 새 팀장으로 삼는다(계약 '개발팀장과 외주').
    runtime.service.on_hired = lambda template, profile: jobs.adopt_hired_lead("local", profile)
    runtime.engine.lead = jobs.reads  # 팀장에게 글을 보내기 전에 거둔 기억이 있는지 묻는다
    if (head := runtime.head) is not None:
        # 개발팀장의 읽기(계약 1.9.1절). 개발실은 헤드 DB를 열지 않고 이 읽기 서비스만 받는다. 구역의 연결은 개발실의 저장된 작업에서 읽는다.
        from .head.dev_knowledge import DevKnowledge
        from .studio.development.material import veil

        jobs.reads.knowledge = DevKnowledge(head.mem, head.scope, mask=veil)
        jobs.reads.head_profile = head.scope.head
        jobs.reads.branch_allowed = lambda topic, profile, lead: (
            head.scope.is_head(profile, topic) and head.scope.is_managed(lead)
            and not head.scope.private_answers(topic, profile))
        head.scope.dev_links = jobs.zone_links
        head.scope.lead_talk = jobs.lead_talk
        head.learning.lead = jobs.reads.compacted


def current_learning():
    """선택 훅에서는 런타임을 새로 만들지 않는다."""
    with _lock:
        current = _current
    if current and current.owner_pid == os.getpid() and current.head:
        return current.head.learning
    return None


def get_runtime() -> Runtime:
    """현재 실행 환경. 없으면 실제 Hermes 어댑터로 만든다(웹 서비스가 켜질 때 또는 첫 요청). 실패하면 `StoreError`."""
    global _current
    with _lock:
        if _current is None and _factory is not None:
            _current = _factory()
        if _current is None:
            # 어댑터만 Hermes를 (지연) import한다(계약 2절). 시작 때 필수 공개 import와 버전을 확인한다(계약 1.7절).
            from .adapter import GatewayRunner, process_hermes_home
            from .customer_reader import PersistenceCustomerSessions
            from .hermes_admin import HermesAdminAdapter
            from .hermes_gateway import GatewayPool, HermesCompat

            compat = HermesCompat()
            compat.check_imports()
            compat.read_version()
            pool = GatewayPool(compat=compat)
            _current = build_runtime(process_hermes_home(), GatewayRunner(pool), HermesAdminAdapter(pool),
                                     customers=PersistenceCustomerSessions(compat), poll=True, hermes_status=compat.report,
                                     cron=HermesCron(pool), local=True)
        current = _current
    current.ensure_background()  # 처음 부를 때(= 플러그인 시작) 배경 작업을 시작한다
    return current

def _attach_tools(runtime: Runtime, home: Path) -> None:
    """직원 도구는 Hermes 게이트웨이 프로세스에서 돈다. 이 실행 환경에 묻는 통로를 연다. 실패해도 앱 화면은 그대로 쓴다.
    통로는 하나이므로 연 쪽이 본체다. 실행 기록(`running.json`)은 본체만 쓴다."""
    from .running_record import write_running_record
    from .tool_relay import Listener

    try:
        runtime.tool_listener = Listener(home, RELAYED_TOOLS).start()
    except Exception as exc:  # noqa: BLE001
        import logging
        logging.getLogger("hejo_app").error("직원 도구 통로를 열지 못했습니다: %s", type(exc).__name__)
        return
    write_running_record(home)


def _attach_staff(runtime):
    from .head.vault_relay import VaultRelay
    from .vault_staff_sync import VaultStaffSync

    path = runtime.store.path.parent / "vault-staff-mode"
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
        with os.fdopen(fd, "rb") as file:
            info = os.fstat(fd)
            if (not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid()
                    or stat.S_IMODE(info.st_mode) != 0o600 or info.st_nlink != 1):
                return
            mode = file.read(128).decode("ascii").removesuffix("\n")
    except (OSError, UnicodeError):
        return
    pilot = re.fullmatch(r"pilot:([a-zA-Z0-9][a-zA-Z0-9_-]{0,63})", mode)
    if not pilot and mode != "managed":
        return
    runtime.service.vault_staff = VaultStaffSync(runtime.service, pilot=pilot[1] if pilot else None,
                                                all_managed=mode == "managed")
    runtime.runner.vault_requests = runtime.service.vault_requests
    runtime.runner.vault_relay = VaultRelay()


async def _schedule_ticks(schedules: Schedules) -> None:
    while True:
        await schedules.tick()  # 실패는 안에서 막고 종류만 남긴다
        try:
            results = schedules.results
            for topic_id in choice_cards.expire(results.store):
                dev_announce.emit_dev(results.bus, results.views, topic_id)
        except Exception as exc:
            logging.getLogger("hejo_app").warning("고르기 카드 만료 처리 실패: %s", type(exc).__name__)
        await asyncio.sleep(SCHEDULE_POLL_SECONDS)


async def _settings_ticks(desk) -> None:
    while True:
        await desk.tick()  # 실패는 안에서 막는다
        await asyncio.sleep(60)


async def _sms_ticks(desk) -> None:
    while True:
        await desk.tick()  # 실패는 안에서 막는다
        await asyncio.sleep(HEAD_SMS_TICK_SECONDS)


async def _secret_ticks(sessions: SecretSessions) -> None:
    while True:
        await sessions.tick()  # 실패는 안에서 막는다
        await asyncio.sleep(60)


async def _staff_ticks(sync):
    while True:
        try:
            await sync.reconcile()
        except Exception:
            # 실패한 회차의 권한은 reconcile에서 폐기한다. 프로필 자료를 로그에 남기지 않는다.
            pass
        await asyncio.sleep(60)


async def _studio_ticks(service, every: float = 5.0) -> None:
    """개발팀장 진행 알림(relay) 감시. JobService.tick은 일반 채팅 경로를 쓰므로 루프 밖 스레드에서 부른다."""
    import logging
    while True:
        await asyncio.sleep(every)
        jobs = getattr(service, "studio_jobs", None)
        if jobs is None:
            continue
        chat = getattr(service, "studio_chat", None)
        if chat is not None and getattr(chat, "loop", None) is None:
            # 재시작 뒤 앱이 /studio/jobs를 부르기 전에도 relay가 일반 채팅 경로를 쓸 수 있게 이 루프를 걸어 둔다.
            chat.loop = asyncio.get_running_loop()
        try:
            await asyncio.to_thread(jobs.tick)
        except Exception as exc:  # noqa: BLE001 - 한 번의 실패가 감시를 멈추지 않는다
            logging.getLogger(__name__).warning("개발팀장 진행 알림 감시 실패: %s", type(exc).__name__)


def dispatch_studio(profile: str, session_id: str, args: dict) -> str:
    """개발실 도구 hejo_studio. 이미 있는 실행 환경만 사용한다. 부재 시 별도 DB를 열지 않는다."""
    from .errors import ApiError

    if _wake_turn(profile, session_id):  # 깨우기 턴: 신원 확인 실패와 같은 거절(요청·작업을 만들지 않는다)
        return json.dumps({"status": 403})
    with _lock:
        current = _current
    if current is None:
        return json.dumps({"status": 503})
    try:
        return json.dumps(current.service.studio.dispatch(profile, session_id, args), ensure_ascii=False)
    except ApiError as exc:
        return json.dumps({"status": exc.status})


def dispatch_finance(profile: str, session_id: str, args: dict) -> str:
    """금융 총괄 도구 hejo_finance. 이미 있는 실행 환경(같은 저장소·장부)만 쓴다(별도 DB를 열지 않는다)."""
    from .finance_tool import NOT_ALLOWED, UNAVAILABLE, FinanceOps, refuse

    if _wake_turn(profile, session_id):  # 깨우기 턴: 장부를 바꾸지 않는다
        return refuse(NOT_ALLOWED)
    with _lock:
        current = _current
    if current is None:
        return refuse(UNAVAILABLE)
    schedule = current.head.finance_schedule if current.head else None
    return FinanceOps(current.store, current.runner, schedule=schedule).handle(profile, session_id, args)


def dispatch_devroom(profile: str, session_id: str, args: dict) -> str:
    """개발팀장 도구 hejo_devroom. 이미 있는 실행 환경과 개발 작업 서비스만 쓴다(별도 DB를 열지 않는다)."""
    from .errors import ApiError
    from .studio.devroom import DevroomOps, refuse, refuse_api

    if _wake_turn(profile, session_id):  # 깨우기 턴: 신원 확인 실패와 같은 거절(작업을 만들거나 바꾸지 않는다)
        return refuse("이 대화에서는 이 도구를 쓸 수 없습니다.")
    with _lock:
        current = _current
    jobs = getattr(current.service, "studio_jobs", None) if current is not None else None
    if jobs is None:
        return refuse_api(ApiError(503, "studio_unavailable", "개발실 연결을 확인하세요."))
    return DevroomOps(jobs).handle(profile, session_id, args)


def dispatch_choice(profile: str, session_id: str, args: dict) -> str:
    with _lock:
        current = _current
    if not current or current.owner_pid != os.getpid():
        return '{"error":"unavailable"}'
    try:
        if _wake_turn(profile, session_id):
            return json.dumps(choice_cards.DENIED)
        return json.dumps(choice_tool.dispatch(current, profile, session_id, args), ensure_ascii=False)
    except Exception:
        return '{"error":"unavailable"}'


def dispatch_device(profile: str, session_id: str, args: dict) -> str:
    """기기 도구 hejo_device. 이 실행 환경에서 실행 중인 전달만 요청을 보낸 앱에 닿는다."""
    from .device_contract import valid
    with _lock:
        current = _current
    unavailable = '{"ok":false,"error":"unavailable"}'
    if (not current or current.owner_pid != os.getpid() or not valid(args)
            or not profile or not session_id or os.getenv("HEJO_DISABLE_DEVICE") == "1"):
        return unavailable
    waking = _wake_status(profile, session_id)
    if waking is None:
        return unavailable
    try:
        turn = _device_turn(current, profile, session_id, waking=waking)
    except Exception:
        return unavailable
    if turn is None:
        return unavailable
    return json.dumps(current.engine.devices.dispatch(turn.id, args), ensure_ascii=False)


def dispatch_vault_request(profile: str, session_id: str, manager: str) -> bool:
    """이 실행 환경에서 검증된 HEJO 세션만 요청할 수 있다. 깨우기 턴에서는 요청을 만들지 않는다."""
    if _wake_turn(profile, session_id):
        return False
    with _lock:
        current = _current
    if current is None:
        return False
    return current.service.vault_requests.create(profile, session_id, manager)


class _SecureInputListener:
    """공개 호출 이벤트로 시작한 연결만 한 번 받는다. 대기 때문에 턴 처리를 막지 않는다."""

    def __init__(self, runtime: Runtime, home: Path):
        from .head.secure_input import MAX_PENDING

        self.runtime = runtime
        self.home = home
        self.stopped = threading.Event()
        self.slots = threading.BoundedSemaphore(MAX_PENDING)
        self.workers = ThreadPoolExecutor(max_workers=MAX_PENDING, thread_name_prefix="hejo-secure")

    def close(self):
        self.stopped.set()
        self.workers.shutdown(wait=True, cancel_futures=True)

    def _submit(self, serve):
        if not self.slots.acquire(blocking=False):
            return False
        try:
            work = self.workers.submit(serve)
        except RuntimeError:
            self.slots.release()
            return False
        work.add_done_callback(lambda _: self.slots.release())
        return True

    def browser(self, profile, session, delivery_id, args, live):
        from .head import secure_browser_ipc

        rt = self.runtime
        mem = rt.head.mem
        assignment = mem.state()
        if assignment.profile != profile or not live():
            return False
        origin = mem.secure_input_origin(profile, session, delivery_id)
        if not origin or origin[1] is None:
            return False
        key = (profile, session, origin[0], assignment.revision)

        def active():
            return (not self.stopped.is_set() and rt.owner_pid == os.getpid() and live()
                    and not rt.service.secure_screens.blocks_preview(profile, key[2])
                    and mem.state().revision == assignment.revision
                    and mem.secure_input_origin(profile, session, delivery_id) == origin)

        def perform(connected):
            return rt.service.secure_browser_sessions.execute(key, args, connected)

        def serve():
            secure_browser_ipc.serve(self.home, profile, session, args, active, perform)

        return active() and self._submit(serve)

    def __call__(self, profile, session, delivery_id, args, binding, live):
        from .head import secure_input_ipc, secure_input_policy, secure_input_tool

        rt = self.runtime
        if self.stopped.is_set() or rt.owner_pid != os.getpid() or not live():
            return
        mem = rt.head.mem
        state = mem.state()
        if state.profile != profile:
            secure_input_tool.failed("head")
            return
        origin = mem.secure_input_origin(profile, session, delivery_id)
        if not origin:
            secure_input_tool.failed("session")
            return

        # 호출 인자는 IPC 대조에 그대로 쓰고, 실제 권한은 서버에서 원 전달로 결정한다.
        requested = args["mode"]
        mode = secure_input_policy.effective_mode(mem, profile, session, delivery_id, requested)
        if mode is None or binding == secure_input_tool.NO_TAB:
            secure_input_tool.failed("binding")
            return
        if mode == "screen":
            if origin[1] is None:
                secure_input_tool.failed("session")
                return

        def active():
            return (not self.stopped.is_set() and live() and rt.owner_pid == os.getpid()
                    and mem.state().revision == state.revision
                    and mem.secure_input_origin(profile, session, delivery_id) == origin)

        def perform(connected):
            return secure_input_tool.handle(rt.service, profile, session, dict(args, mode=mode), delivery_id=delivery_id,
                                            binding=binding, live=connected)

        def serve():
            try:
                secure_input_ipc.serve(self.home, profile, session, args, active, perform, effective_mode=mode)
            except Exception:
                secure_input_tool.failed("listener")

        if not self._submit(serve):
            secure_input_tool.failed("ipc_busy")
            return
        return mode


def dispatch_head(profile: str, session_id: str, args: dict) -> str:
    """헤드 도구 hejo_head. 이미 있는 실행 환경(같은 저장소·기억)만 쓴다(별도 DB를 열지 않는다)."""
    from .head.tool import UNAVAILABLE, refuse

    with _lock:
        current = _current
    if current is None or current.head is None:
        return refuse(UNAVAILABLE)
    return current.head.ops.handle(profile, session_id, args)


def _relay_head(profile: str, session_id: str, args: Any) -> str:
    """통로로 온 헤드 도구. 지금 답하는 중인 헤드 대화의 요청만 처리한다."""
    from .head.tool import NOT_ALLOWED, refuse

    with _lock:
        current = _current
    if current is not None and current.head is not None:
        flags = current.head.mem.head_session(profile, session_id)
        if flags is None or current.head.mem.answering_turn(flags.topic_session_id) is None:
            return refuse(NOT_ALLOWED)
    return dispatch_head(profile, session_id, args)


def _relay_guard(profile: str, session_id: str, tool_name: Any) -> str:
    """통로로 온 도구 관문의 물음. 물음이 왔다는 것이 그 프로필의 훅이 도구가 도는 곳에서 동작한다는 증거다."""
    mark_guard(profile)
    if isinstance(tool_name, dict):
        from .head.mac_guard import UNVERIFIED

        with _lock:
            current = _current
        verdict = None
        if tool_name.get("phase") != "after":
            verdict = tool_guard(profile, session_id, tool_name.get("name"))
        if not verdict and current is not None:
            try:
                verdict = current.service.mac_preview.hook(profile, session_id, tool_name)
            except Exception:
                verdict = UNVERIFIED
        return json.dumps(verdict, ensure_ascii=False)
    return json.dumps(tool_guard(profile, session_id, tool_name), ensure_ascii=False)


def _relay_vault(profile: str, session_id: str, manager: Any) -> str:
    return json.dumps(dispatch_vault_request(profile, session_id, manager))


def _relay_compaction(profile: str, session_id: str, notice: Any) -> str:
    if learning := current_learning():
        learning.on_compaction(profile, session_id, notice["old_session_id"])
    return ""


def _relay_skill(profile: str, session_id: str, notice: Any) -> str:
    if learning := current_learning():
        learning.on_skill(profile, session_id, notice["action"], notice["skill_name"])
    return ""


# 다른 프로세스에서 이 실행 환경에 물을 수 있는 것 전부. 도구를 더할 때는 여기에 `(프로필, 세션, 인자) -> 글` 한 줄을 더한다.
RELAYED_TOOLS: dict[str, Callable[[str, str, Any], str]] = {
    "hejo_studio": dispatch_studio,
    "hejo_devroom": dispatch_devroom,
    "hejo_finance": dispatch_finance,
    "hejo_head": _relay_head,
    "hejo_device": dispatch_device,
    "hejo_choice": dispatch_choice,
    "hejo_vault_request": _relay_vault,
    # 훅: 도구 관문과 학습 알림
    "guard": _relay_guard,
    "post_compaction": _relay_compaction,
    "on_skill_lifecycle": _relay_skill,
}
