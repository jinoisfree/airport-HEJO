"""헤드 에이전트와 헤드 기억(계약 1.9.1절·6절·9.7절·10절). 모듈 사이 약속은 `types.py`다.

이 파일은 조립과 접점이다.
- `Head`: 헤드 모듈을 한 번 조립하고 `engine`이 부르는 접점(전달 블록, 완료 알림, 세션 표시 지우기, 전달 끝남·보고 글·중단
  표시)을 준다.
- `HeadDesk`: `/head…`·`/hire-template` 경로와 채팅 자연어 제어가 부르는 지정·범위·연결 전송. Hermes 호출과 다른 역할과의
  겹침 판정은 `Service`의 것을 쓴다(헤드 모듈은 Hermes를 모른다).
"""

from __future__ import annotations

import asyncio
import concurrent.futures
import hashlib
import json
import logging
from typing import TYPE_CHECKING, Any, Awaitable, Callable

from .. import attachments as attachments_mod, errors, head_space, hire_template, routing
from ..constants import (HEAD_FILES_DIR, HEAD_GUIDE_GEN, HEAD_SMS_WAKE_PREFIX, HEAD_TOOLSET, HEAD_WAKE_TOPIC_INTRO,
                         HEAD_WAKE_TOPIC_TITLE)
from ..ids import PREFIXES, new_id
from . import finance_schedule, natural as head_natural, screen, secure_input_tool
from .api_ops import HeadApi, parse_head_put, parse_hire_template, parse_scope_put
from .claude_memory import ClaudeMemoryReader
from .browser_preview import BrowserPreview
from .claude_api import ClaudeMemoryApi
from .connect import BRIEF_HEADER, Connector
from .consolidate import Consolidator
from .files import HeadFiles
from .learning import Learning
from .memory_store import MemoryStore
from .recall import Recall
from .recall_service import RecallService
from .relay import Relay
from .remind import Reminders, WakeRequest
from .scope import Scope
from .status_note import StatusNote
from .search import Search
from .summarizer import Summarizer
from .tool import HeadOps
from .types import JOB_REBUILD, ConnectRequest, ConnectResult, DevP, RecallPlan, Refused, RelayRequest, ScheduleP, SessionFlags, SettingsP
from .worker import Worker

if TYPE_CHECKING:
    from ..sms.desk import SmsDesk

log = logging.getLogger("hejo_app")

CONNECT_TIMEOUT_SECONDS = 30  # 도구 스레드가 대시보드 이벤트 루프의 전송을 기다리는 상한
# 브라우저 안내의 끝에 붙는 결과 사진·단계 설명 안내(계약 9.7절 5번). 탭을 확인하는 코드는 바로 앞 보안 입력 안내의 두 줄이다.
PHOTO_GUIDANCE = (
    f"\n사용자가 끝난 화면의 사진을 부탁했을 때만 그 탭에서 위 작업 탭 확인 코드 두 줄을 단독 실행하고, 출력된 HEJO_TAB 줄을 그대로 "
    f"{HEAD_TOOLSET}의 photo의 tab에 넣으세요. 이 줄도 답변에는 쓰지 마세요. 직원에게 맡긴 일이면 대신 connect에 photo: true를 주세요. "
    "거절되면 결제 페이지를 새로고침하거나 다시 제출하지 말고 사유를 알리세요. 사진을 찍지 못했으면 붙였다고 말하지 마세요. "
    "작업 탭 확인이 아닌 browser_exec 코드의 첫 줄에는 지금 하는 일을 짧은 한국어 주석으로 쓰세요."
)


class Head:
    browser_preview: BrowserPreview  # 서비스의 인증 화면 상태를 조회할 수 있는 HeadDesk에서 연결한다.
    finance_topic: Callable[[str], str]

    def __init__(self, store, runner, clock, *, send: Callable[[ConnectRequest], ConnectResult], finance_lead: Callable[[], str],
                 post: Callable[[RelayRequest], "str | None"] = lambda request: None,
                 wake: Callable[[WakeRequest], "str | None"] = lambda request: None,
                 guard_ready: Callable[[str], bool] = lambda profile: False,
                 wake_enter: Callable[[str, str], None] = lambda profile, session_id: None,
                 wake_exit: Callable[[str, str], None] = lambda profile, session_id: None,
                 dev: "Callable[[], DevP | None] | None" = None,
                 schedules: "Callable[[], ScheduleP | None] | None" = None,
                 settings: "Callable[[], SettingsP | None] | None" = None,
                 sms: "Callable[[], SmsDesk | None]" = lambda: None):
        self.mem = MemoryStore(store)
        # 먼저 말 걸기(계약 6절): 도구 관문 준비 판정과 깨우기 세션 표시는 runtime(프로세스 메모리)이 갖고 조립 때 넣는다
        self.guard_ready, self.wake_enter, self.wake_exit = guard_ready, wake_enter, wake_exit
        private_root = store.path.parent  # `$HERMES_HOME/hejo_app`
        self.files = HeadFiles(self.mem, private_root / HEAD_FILES_DIR, private_root)
        self.scope = Scope(self.mem)
        self.status_note = StatusNote(self.mem, self.scope, clock=clock)
        self.mem.status_changed = self.status_changed
        self.mem.status_rebuild = self.status_note.rebuild
        self.external = RecallService(private_root, self.mem, clock)
        self.scope.external = self.external
        self.search = Search(self.mem, self.scope)
        self.learning = Learning(self)
        self.summarizer = Summarizer(self.mem, screen.clean_item, self.scope)
        self.worker = Worker(self.mem, self.scope, runner, self.summarizer, clock=clock)
        self.consolidator = Consolidator(self.mem, self.scope, self.worker.call_model, self.summarizer, clock=clock,
                                         clean=screen.clean_item)
        self.worker.consolidator = self.consolidator
        self.claude = ClaudeMemoryReader(self.mem, clock, private_root.parent)
        self.claude_api = ClaudeMemoryApi(self.mem, self.claude)
        from .continuity import handoff
        self.recall = Recall(self.mem, self.scope, self.search, self.claude, external=self.external,
                             source_guide=lambda topic, included: handoff(self.mem, topic, scope=self.scope, included=included))
        self.connector = Connector(self.mem, self.scope, send, finance_lead=finance_lead, mask=screen.mask,
                                   files=self.files, claude=self.claude, external=self.external, dev=dev)
        self.connector.finance.create_topic = lambda project_id: self.finance_topic(project_id)
        self.relay = Relay(self.mem, self.scope, post, screen.mask)
        self.ops = HeadOps(self.mem, self.scope, self.search, self.connector, screen.clean_item,
                           files=self.files, claude=self.claude, external=self.external, dev=dev,
                           schedules=schedules, settings=settings, sms=sms)
        self.sms = sms
        self.api = HeadApi(self.mem, self.scope, self.search, self.worker, self.consolidator, screen.clean_item)
        self.reminders = Reminders(self.mem, self.scope, clock, wake, lambda profile: self.guard_ready(profile), screen.mask)
        self.worker.tick = self.reminders.tick  # 작업 루프가 HEAD_WAKE_TICK_SECONDS마다 부른다
        self._refresh_guides()

    def finance_schedule(self, profile: str, session: str, action: str) -> dict | None:
        desk = self.ops.schedules() if self.ops.schedules else None
        if desk is None:
            return None
        try:
            return self.connector.finance.apply(desk, profile, session, action)
        except Refused:
            return None

    def _refresh_guides(self) -> None:
        """헤드 안내문의 판 번호가 저장된 값과 다르면(플러그인을 올려 안내문이 바뀜) 모든 세션의 주입 표시를 지운다. 이미 대화 중인
        헤드 세션도 다음 전달에 새 안내와 목차 전체를 받는다(계약 9.7절 6번). 실패는 시작을 막지 않는다."""
        try:
            if self.mem.guide_gen() != HEAD_GUIDE_GEN:
                self.mem.reset_guides(HEAD_GUIDE_GEN)
        except Exception:  # noqa: BLE001
            log.warning("헤드 안내문 판 번호를 맞추지 못했습니다.", exc_info=True)

    # -- engine 접점. 어느 것도 예외를 밖으로 내지 않는다(헤드 쪽 고장이 일반 전달을 막지 않는다) -----------------------------
    def delivery_block(self, topic_session_id: str, profile: str, text: str, brief: str | None, *,
                       message: Any = None, secret: bool = False) -> tuple[str, RecallPlan | None]:
        """이 전달의 `context_block` 앞에 둘 글(없으면 "")과, 턴이 받아들여진 뒤 `delivered`에 넘길 계획.
        `message`(그 전달의 사용자 글 행)를 주면 헤드의 전달에서 그 글의 첨부를 헤드 저장소에 넣고 저장소 줄을 붙인다
        (계약 6절 **헤드 저장소**, 9.7절 7번). 보고 전달은 `message` 없이 부른다. `secret`이면 목차와 관련 기억만 준다
        (계약 6절 **시크릿 대화**). 이때도 `message` 없이 부른다."""
        parts: list[str] = []
        plan: RecallPlan | None = None
        is_head = False
        try:
            flags = self.mem.session_flags(topic_session_id)
            if flags is not None and self.scope.is_head(profile, flags.topic_id):
                is_head = True
                self.learning.before_delivery(topic_session_id)
                flags = self.mem.session_flags(topic_session_id)  # 압축된 세션이면 위에서 표시가 지워졌다
                if flags is not None:
                    plan = self.recall.plan(flags, text, secret=secret)
                    if plan.block:
                        parts.append(plan.block)
        except Exception:  # noqa: BLE001
            log.exception("헤드 기억 블록을 만들지 못했습니다.")
            plan = None
        if is_head and message is not None:
            note = self._store_uploads(message)
            if note:
                parts.append(note)
            if self.mem.answering_turn(topic_session_id) is not None:
                parts.append(
                    "대화 내용만으로 충분한 이전 답변의 설명이나 요약에는 브라우저를 열지 마세요. "
                    "이번 요청에 웹 탐색이 필요할 때만 브라우저를 사용하고 이전 전달의 공유 탭을 임의로 열지 마세요. "
                    "Hermes 브라우저 도구로 작업하세요. 일반 미리보기는 HEJO 채팅에 표시됩니다. "
                    "저장된 로그인·카드는 browser_vault로만 입력하세요. 카드 입력은 사용자가 헤드 대화창에서 허용해야 하며 "
                    "이 허용은 결제 실행 승인을 대신하지 않습니다. "
                    "사용자가 화면을 직접 조작해야 하는 단계에 도달하면 작업 탭 확인 직후 hejo_secure_input으로 도움을 요청하세요. "
                    "label에 ‘로그인 화면에서 인증번호를 입력하고 확인을 누르세요’처럼 필요한 위치와 행동을 구체적으로 적으세요. "
                    "도움 요청 중에는 직접 처리 후 권한을 넘겨주시면 제가 이어서 진행하겠다고 짧게 알리세요. "
                    "사용자가 직접 조작하는 동안에는 개입하거나 결과를 확인하지 마세요. "
                    "사용자가 ‘AI에게 권한 넘기기’를 눌러 done이 오면 채팅 답변을 기다리지 말고 즉시 같은 탭에서 "
                    "비밀이 없는 결과 확인부터 재개하세요. 결제는 다시 시도하지 마세요. "
                    "failed가 오면 내부 코드를 노출하지 말고 필요한 도움과 화면을 연결하지 못한 사실을 알린 뒤 중지하세요. 입력 결과 불명(unconfirmed)으로 바꾸지 마세요. "
                    f"{secure_input_tool.INPUT_GUIDANCE}"
                    f"{PHOTO_GUIDANCE}"
                )
        if brief or (message is not None and message["head_route"]):
            parts.append(self.connector.delivery_brief(brief or "") or BRIEF_HEADER)
        return "\n\n".join(parts), plan

    @staticmethod
    def recall_ids(plan: RecallPlan | None) -> tuple[str, ...]:
        """해당 전달에서 실제로 주입한 HEJO 항목만 반환한다."""
        return plan.memory_ids if plan is not None else ()

    def visible_memories(self, ids) -> list[dict[str, str]]:
        if not self.scope.head():
            return []
        result = []
        for mid in dict.fromkeys(ids):
            item = self.mem.get(mid)
            if item is not None and self.scope.visible(item, self.mem.sources(mid)):
                result.append({"id": mid, "line": item.line})
        return result

    def delivered(self, topic_session_id: str, plan: RecallPlan | None) -> None:
        """Hermes가 그 턴을 받았다: 붙인 안내·목차·기억의 표시를 적는다."""
        if plan is None:
            return
        try:
            flags = self.mem.session_flags(topic_session_id)
            if flags is not None:
                self.recall.commit(flags, plan)
        except Exception:  # noqa: BLE001
            log.exception("헤드 주입 표시를 적지 못했습니다.")

    def _store_uploads(self, message: Any) -> str:
        """헤드가 받은 사용자 글의 첨부를 저장소에 넣고(첨부 하나에 한 번만) 저장소 줄을 돌려준다. 실패는 전달을 막지 않는다."""
        try:
            raw = message["attachment_ids"]
            if not raw or message["author_kind"] != "user":
                return ""
            rows = self.mem.attachments_of(message["topic_id"], json.loads(raw))
            if not rows:
                return ""
            _stored, missed = self.files.register_upload(message["topic_id"], message["id"], rows)
            return self.files.note(message["id"], tuple(missed))
        except Exception as exc:  # noqa: BLE001
            log.warning("헤드 저장소에 첨부를 넣지 못했습니다: %s", type(exc).__name__)
            return ""

    def finished(self, delivery_id: str) -> None:
        """전달 하나가 끝났다(done·failed): 위임의 대상 전달이면 보고를 만들고, 보고 전달이면 닫는다(6절 **위임과 자동 보고**).
        깨우기 전달이면 그 알림 상태를 정산한다(6절 **먼저 말 걸기**). 한쪽의 실패가 다른 쪽을 막지 않는다."""
        try:
            self.relay.completed(delivery_id)  # 예외를 내지 않는다
        except Exception:  # noqa: BLE001
            log.exception("위임 보고를 처리하지 못했습니다.")
        try:
            self.reminders.completed(delivery_id)  # 예외를 내지 않는다
        except Exception:  # noqa: BLE001
            log.exception("먼저 말 걸기 정산을 하지 못했습니다.")
        desk = self.sms()
        if desk is not None:
            try:
                desk.watch.settle()
            except Exception as exc:  # noqa: BLE001
                log.warning("문자 알림 정산을 하지 못했습니다: %s", type(exc).__name__)

    def waiting_origins(self, delivery_id: str) -> list[str]:
        """이 전달을 대상이나 지금 보고로 가진 위임의 원래 주제들(그 주제의 `Topic.waiting_on`이 바뀌었을 수 있다)."""
        try:
            found = (self.mem.delegation_by_target(delivery_id), self.mem.delegation_by_report(delivery_id))
            return list(dict.fromkeys(d.origin_topic_id for d in found if d is not None))
        except Exception:  # noqa: BLE001
            log.exception("위임의 원래 주제를 찾지 못했습니다.")
            return []

    def _waker(self, wake_id: str) -> Any:
        """깨우기 id의 앞머리로 나눈다: 문자 알림(`swk_`)과 기억 알림(`wake_`)."""
        return self.sms().watch if wake_id.startswith(HEAD_SMS_WAKE_PREFIX) else self.reminders

    def wake_text(self, wake_id: str) -> str | None:
        """깨우기 전달의 턴 글. 만들 수 없으면 `None`(엔진은 그 전달을 실패로 닫는다)."""
        if wake_id.startswith(PREFIXES["note"]):
            return None  # 남기다 끊긴 정해진 글은 AI 턴으로 돌리지 않는다. 다음 확인 때 다시 남긴다
        try:
            return self._waker(wake_id).text(wake_id)
        except Exception as exc:  # noqa: BLE001 - 본문을 로그에 남기지 않는다
            log.warning("깨우기 글을 만들지 못했습니다: %s", type(exc).__name__)
            return None

    def wake_query(self, wake_id: str) -> str:
        """깨우기 전달의 관련 기억 검색어(항목들의 한 줄). 실패하면 ""."""
        try:
            return self._waker(wake_id).query(wake_id)
        except Exception as exc:  # noqa: BLE001
            log.warning("깨우기 검색어를 만들지 못했습니다: %s", type(exc).__name__)
            return ""

    def relay_text(self, delegation_id: str) -> str | None:
        """보고 전달의 턴 글. 만들 수 없으면 `None`(엔진은 그 전달을 실패로 닫는다. 원래 글로 대신 보내지 않는다)."""
        try:
            return self.relay.text(delegation_id)
        except Exception:  # noqa: BLE001
            log.exception("보고 글을 만들지 못했습니다.")
            return None

    def stopping(self, delivery_id: str, stopped: bool = True) -> None:
        """사용자가 그 전달을 중단하려 한다(Hermes 호출 전). 보고 전달이면 사용자 중단 표시를 적는다."""
        self.relay.stopped(delivery_id, stopped)

    def catch_up(self) -> int:
        """시작 복구(`engine.recover` 뒤, 이벤트 루프 안): 저장된 상태만 보고 빠진 보고를 만들고, 보내는 중이던 깨우기를 정산한다
        (엔진이 이어 듣는 깨우기는 그대로 둔다)."""
        made = self.relay.catch_up()
        self.reminders.recover()  # 예외를 내지 않는다
        try:
            self.status_note.rebuild()
        except Exception:
            log.warning("승인·위임 상태 기억을 다시 만들지 못했습니다.")
        return made

    def status_changed(self, topic_id: str) -> None:
        """승인과 위임의 원본 처리에 기억 사본의 실패가 영향을 미치지 않게 한다."""
        try:
            self.status_note.refresh(topic_id)
        except Exception:
            log.warning("승인·위임 상태 기억을 갱신하지 못했습니다.")

    def input_saved(self, message_id: str) -> None:
        """사용자 글이 저장되면 답변이 끝나기 전에도 긴급 요청을 판별한다."""
        try:
            self.worker.input_saved(message_id)
        except Exception:
            log.warning("입력 후 기억 정리 알림을 처리하지 못했습니다.")

    def completed(self, topic_id: str) -> None:
        """직원 답이 끝났다: 그 주제의 정리 작업을 예약한다(헤드가 없으면 아무것도 하지 않는다)."""
        try:
            self.worker.notify(topic_id)
        except Exception:  # noqa: BLE001
            log.exception("헤드 기억 정리를 예약하지 못했습니다.")

    def reset_session(self, topic_session_id: str) -> None:
        """새 Hermes 세션·압축: 그 세션 기록에는 헤드 안내와 목차가 없다 → 표시를 지워 다음 전달에 다시 붙인다."""
        try:
            flags = self.mem.session_flags(topic_session_id)
            if flags is not None and (flags.guide_sent_at or flags.index_sent_at or flags.recall or flags.turn_no):
                self.mem.save_session_flags(SessionFlags(flags.topic_session_id, flags.topic_id, flags.profile, None, None, {}, 0))
        except Exception:  # noqa: BLE001
            log.exception("헤드 주입 표시를 지우지 못했습니다.")


class HeadDesk:
    """지정·범위·고용 템플릿·연결 전송. `service`의 Hermes 호출·직원 목록·역할 판정·전송 내부 함수를 쓴다."""

    def __init__(self, service, head: Head):
        self.service, self.head = service, head
        head.finance_topic = self._finance_topic

        def blocks_preview(profile: str, topic: str) -> bool:
            # 인계와 복귀 모두 받는 쪽을 먼저 등록한다. 화면 조회 중 복귀한 탭도 확인한다.
            return (service.secure_browser_sessions.blocks_preview(profile, topic)
                    or service.secure_screens.blocks_preview(profile, topic)
                    or service.secure_browser_sessions.blocks_preview(profile, topic))

        # 요청 저장소는 HeadDesk 다음에 초기화되므로 촬영·조작 시점에 조회한다.
        head.browser_preview = BrowserPreview(
            blocked=blocks_preview, allowed=lambda target: service.secure_inputs.preview_allowed(target),
            touched=lambda target, active: service.secure_inputs.manual_touched(target, active)
        )
        self._assignment_lock = asyncio.Lock()
        self.loop: asyncio.AbstractEventLoop | None = None  # 대시보드 이벤트 루프(본체가 켜질 때 걸린다). 도구 스레드의 연결 전송에 쓴다

    # -- 헤드 지정 ---------------------------------------------------------------------------------------------------------
    async def _tool(self) -> str:
        """이 Hermes가 툴셋 hejo_head를 보여 주는가(도구가 등록됐고 켜고 끌 수 있다)."""
        return "ready" if await self._listed("default") else "unsupported"

    async def _listed(self, profile: str) -> bool:
        return any(t.name == HEAD_TOOLSET for t in await self.service._toolsets(profile))

    async def get(self) -> dict[str, Any]:
        """`Head`(계약 5절). 관제실을 지금 지정에 맞춘 뒤(지정돼 있는데 없으면 만든 뒤) 그 id를 싣는다(V7.6)."""
        project = await self._sync_space()
        view = self.head.api.head_view(await self._tool())
        if reason := self.head.worker.fallback_reason:
            view["memory"]["fallback_reason"] = reason
        return {**view, "project_id": project}

    async def _sync_space(self, known: dict | None = None) -> str | None:
        """관제실(계약 6절 **관제실**)의 구성원·담당을 **지금** 헤드 지정에 맞추고 관제실 id(없으면 `None`)를 돌려준다.

        - 지정된 헤드의 표시 이름·역할은 Hermes 프로필에서 읽는다. 읽지 못하면 지금 구성원을 그대로 둔다(`identity: None`).
        - Hermes를 기다린 뒤 지정을 다시 읽는다. 그 사이 `PUT /head`가 지정을 바꿨으면 바뀐 지정으로 맞춘다(옛 헤드로 덮어쓰지 않는다).
          맞추기는 기다림 없이 한 번에 끝나므로 다른 요청이 끼어들지 못한다. 해제 상태도 구성원을 비워 맞춘다.
        - 관제실을 맞추지 못해도(저장소 오류 등) 헤드 지정·응답은 막지 않는다: 기록하고 있는 관제실 id(없으면 `None`)를 돌려준다."""
        svc = self.service
        if known is None and self.head.mem.state().profile:
            try:
                known = await svc._profiles(internal=True)
            except errors.ApiError:
                known = {}
        profile = self.head.mem.state().profile
        info = (known or {}).get(profile) if profile else None
        identity = svc._identity(info) if info is not None else None
        try:
            return head_space.sync(svc.store, profile, identity)
        except Exception as exc:  # noqa: BLE001 — 관제실 실패가 헤드 기능을 막지 않는다
            log.warning("관제실을 헤드 지정에 맞추지 못했습니다: %s", type(exc).__name__, exc_info=True)
            return head_space.project_id(svc.store)

    async def _keep_tool(self) -> None:
        """지금 헤드의 꺼진 hejo_head를 다시 켠다(계약 6절 **헤드 툴셋 되살리기**). `_assignment_lock` 안에서만 부른다.
        목록에 없거나 툴셋 표면이 없거나 이미 켜져 있으면 쓰지 않는다. 실패는 기록만 하고 응답과 헤드 기능을 막지 않는다."""
        try:
            profile = self.head.scope.head()
            if not profile:
                return
            listed = next((t for t in await self.service._toolsets(profile) if t.name == HEAD_TOOLSET), None)
            if listed is not None and not listed.enabled:
                await self.service._hermes(self.service.admin.set_toolset, profile, HEAD_TOOLSET, True)
        except Exception as exc:  # noqa: BLE001 — 툴셋 켬 상태는 헤드 지정의 사본이다
            log.warning("헤드 툴셋을 다시 켜지 못했습니다: %s", type(exc).__name__)

    async def sync_head_toolsets(self) -> None:
        """시작 작업. 지정과 같은 순서로 처리한다(잠금을 얻은 뒤에 읽어야 옛 헤드를 다시 켜지 않는다).
        hejo_head 되살리기와 보안 입력 툴셋 맞추기는 서로의 실패와 무관하게 각각 한다."""
        async with self._assignment_lock:
            await self._keep_tool()
            await secure_input_tool.follow_head(self.service, None, self.head.scope.head())

    async def read(self) -> dict[str, Any]:
        """`GET /head`. 꺼진 헤드 툴셋을 되살린 뒤 `get()`으로 답한다(`PUT /head` 응답과 채팅 상태 조회는 `get()`만 쓴다)."""
        async with self._assignment_lock:
            await self._keep_tool()
        return await self.get()

    async def put_tool(self, profile: str, enabled: bool, write: Callable[[], Awaitable[None]]) -> None:
        """hejo_head 켜기·끄기를 헤드 지정과 같은 순서로 판정하고 쓴다. 지금 헤드의 끄기는 `409 head_tool_required`."""
        async with self._assignment_lock:
            if not enabled and profile == self.head.scope.head():
                raise errors.head_tool_required(profile)
            await write()

    def turns_off_head_tool(self, profile: str, name: str, enabled: bool) -> bool:
        """채팅 안내용 읽기 판정(잠금 없음): 지금 헤드의 hejo_head 끄기인가. 적용 단계의 판정은 `put_tool`이 한다."""
        return name == HEAD_TOOLSET and not enabled and bool(profile) and profile == self.head.scope.head()

    async def put(self, body: Any) -> dict[str, Any]:
        profile, memory_profile, revision = parse_head_put(body)
        async with self._assignment_lock:
            previous = await self._assign(profile, memory_profile, revision)
            if profile != previous:
                await secure_input_tool.follow_head(self.service, previous, profile)
        return await self.get()

    async def _assign(self, profile: str, memory_profile: str | None, revision: int) -> str:
        svc, scope = self.service, self.head.scope
        state = self.head.mem.state()
        if memory_profile is None:
            memory_profile = state.memory_profile
        known = await svc._profiles(internal=True)
        missing = [p for p in dict.fromkeys((profile, memory_profile)) if p and p not in known]
        if missing:
            raise errors.profile_not_found(missing)
        if revision != state.revision:
            raise errors.revision_conflict(state.revision)
        previous = state.profile
        if profile:
            if profile != previous and profile in svc._internal_profiles(known):
                raise errors.role_conflict(profile, svc._role(profile) or "memory_profile")
            if profile != previous:
                svc.refuse_head_and_lead(profile, "head")
            if profile == memory_profile:
                raise errors.role_conflict(profile, "memory_profile")
            if profile == hire_template.get(svc.store):
                raise errors.role_conflict(profile, "hire_template")
        if memory_profile and memory_profile != state.memory_profile:
            role = svc._role(memory_profile, skip="memory_profile")
            if role is not None:
                raise errors.role_conflict(memory_profile, role)
        # 툴셋: 새 헤드에 켜고 이전 헤드에서 끈 뒤 지정을 바꾼다(금융 총괄 지정과 같은 순서). 툴셋 표면이 없으면 건너뛴다.
        turned_on = turned_off = False
        if profile != previous:
            # 두 목록을 모두 읽은 뒤에 켠다. 어느 쪽이든 읽지 못하면 아무것도 바꾸지 않고 거절된다
            turned_off = bool(previous) and previous in known and await self._listed(previous)
            turned_on = bool(profile) and await self._listed(profile)
            if turned_on:
                await svc._hermes(svc.admin.set_toolset, profile, HEAD_TOOLSET, True)
            if turned_off:
                try:
                    await svc._hermes(svc.admin.set_toolset, previous, HEAD_TOOLSET, False)
                except errors.ApiError:
                    await self._revert(profile if turned_on else "", "")
                    raise
        try:
            with svc.store.txn():  # 툴셋을 기다리는 사이 바뀐 것을 저장하는 트랜잭션 안에서 다시 본다
                if self.head.mem.state().revision != revision:
                    raise errors.revision_conflict(self.head.mem.state().revision)
                if profile != previous:
                    svc.refuse_head_and_lead(profile, "head", svc.store.conn)
                scope.assign(profile, memory_profile)
        except BaseException:
            await self._revert(profile if turned_on else "", previous if turned_off else "")
            raise
        if profile != previous and self.service.head_settings is not None:
            self.service.head_settings.head_changed(previous)
        if profile != previous and self.service.head_sms is not None:
            self.service.head_sms.head_changed()
        await self._sync_space(known)
        return previous

    async def _revert(self, off: str, on: str) -> None:
        """지정을 저장하지 못했을 때 툴셋을 이전 상태로 돌린다(최선 노력)."""
        for target, enabled in ((off, False), (on, True)):
            if target:
                try:
                    await asyncio.to_thread(self.service.admin.set_toolset, target, HEAD_TOOLSET, enabled)
                except Exception:  # noqa: BLE001
                    pass

    # -- 헤드 관리 범위 ----------------------------------------------------------------------------------------------------
    async def get_scope(self) -> dict[str, Any]:
        known = await self.service._profiles()
        return self.head.api.scope_view([(name, self.service._identity(info)["display_name"]) for name, info in known.items()])

    async def put_scope(self, profile: str, body: Any) -> dict[str, Any]:
        managed = parse_scope_put(body)
        info = await self.service._known_profile(profile)
        scope = self.head.scope
        if not managed and profile == scope.head():
            raise errors.head_scope_conflict(profile)
        if scope.is_managed(profile) != managed:
            scope.set_managed(profile, managed)
            if managed:
                self._reread(profile)
            else:
                self.head.worker.request_purge(profile)
        return self.head.api.scope_item(profile, self.service._identity(info)["display_name"])

    def _reread(self, profile: str) -> None:
        """관리를 다시 켠 직원이 나온 주제를 다시 정리한다(그 직원의 지난 대화가 정리 대상에 다시 들어간다)."""
        mem = self.head.mem
        for topic in mem.topics():
            if any(m.author_profile == profile or profile in m.recipients for m in mem.messages(topic.id)):
                mem.enqueue(JOB_REBUILD, topic.id)

    # -- 고용 템플릿 -------------------------------------------------------------------------------------------------------
    def get_hire_template(self) -> dict[str, Any]:
        return {"profile": hire_template.get(self.service.store)}

    async def put_hire_template(self, body: Any) -> dict[str, Any]:
        svc = self.service
        profile = parse_hire_template(body)
        if profile and profile != hire_template.get(svc.store):
            if profile not in await svc._profiles(internal=True):
                raise errors.profile_not_found([profile])
            role = svc._role(profile, skip="hire_template")
            if role is not None:
                raise errors.role_conflict(profile, role)
        hire_template.put(svc.store, profile)
        return self.get_hire_template()

    # -- 연결 전송(`connect.Connector`가 검증을 마치고 부른다) -----------------------------------------------------------------
    def _finance_topic(self, project_id: str) -> str:
        def pick():
            # 선택과 생성을 한 루프 안에서 이어 한다. 동시에 도착한 재시도도 같은 주제를 찾는다.
            choices = self.head.mem.topics(project_id, include_archived=False)
            if len(choices) > 1:
                raise Refused(finance_schedule.NO_TOPIC)
            if choices:
                return choices[0].id
            return self.service.create_topic(project_id, {"title": "금융 예약"})["id"]
        return self._on_loop(pick)

    def send(self, request: ConnectRequest) -> ConnectResult:
        return self._on_loop(lambda: self._send(request))

    def _on_loop(self, callback):
        """도구 처리기는 Hermes 스레드에서 동기로 불린다. 전송은 대시보드 이벤트 루프에서 해야 하므로 그 루프로 넘긴다
        (선례: `studio/service.py`의 `run_coroutine_threadsafe`). 이미 그 루프 안이면 바로 한다."""
        try:
            asyncio.get_running_loop()
        except RuntimeError:
            pass
        else:
            return callback()  # try 밖이다. 전송이 낸 RuntimeError를 루프가 없는 것으로 읽지 않는다
        loop = self.loop
        if loop is None or loop.is_closed():
            raise RuntimeError("연결을 전송할 이벤트 루프가 없습니다.")
        future: concurrent.futures.Future = concurrent.futures.Future()

        def run() -> None:
            try:
                future.set_result(callback())
            except BaseException as exc:  # noqa: BLE001 - 부른 스레드에서 다시 올린다
                future.set_exception(exc)

        loop.call_soon_threadsafe(run)
        return future.result(timeout=CONNECT_TIMEOUT_SECONDS)

    def _send(self, request: ConnectRequest) -> ConnectResult:
        """기존 전송 경로의 내부 함수로 대상 주제에 사용자 글 한 건을 만든다(두 번째 전송 경로를 두지 않는다)."""
        svc = self.service
        store = svc.store
        project = svc._project_row(request.project_id)
        now = store.now_ts()
        created = request.topic_id is None
        route = {"head_profile": request.head_profile, "origin_topic_id": request.origin_topic_id,
                 "origin_message_id": request.origin_message_id, "new_topic": created}
        if request.authored:
            route["authored"] = "head"  # 본문이 헤드가 쓴 지시문이다(계약 5절 `route.authored`)
        # 고른 저장소 파일의 사본을 첨부 파일로 먼저 쓴다(행은 아래 트랜잭션에서). 어디서든 실패하면 쓴 파일을 모두 지운다.
        copies: list[tuple[str, Any, int]] = []
        try:
            for item in request.files:
                data = self.head.files.path(item.id).read_bytes()
                copies.append((attachments_mod.write_file(store, data), item, len(data)))
        except Refused:
            attachments_mod.remove_files(store, [c[0] for c in copies])
            raise
        except Exception as exc:  # noqa: BLE001 - 경로·내용을 밖으로 내지 않는다
            attachments_mod.remove_files(store, [c[0] for c in copies])
            log.warning("넘길 파일의 사본을 만들지 못했습니다: %s", type(exc).__name__)
            raise Refused("넘길 파일을 준비하지 못했습니다. 잠시 뒤 다시 시도하세요.") from None
        try:
            with store.txn():
                if request.digest.startswith(finance_schedule.PREFIX):
                    self.head.connector.finance.check_send(request)
                    same = self.head.mem.delegation_same(request.origin_delivery_id, request.digest)
                    if same:
                        return ConnectResult(topic_id=same.target_topic_id, message_id=same.target_message_id,
                                             delivery_id=same.target_delivery_id, created_topic=same.created_topic,
                                             delegation_id=same.id)
                topic_id = request.topic_id
                if created:
                    topic_id = new_id("topic")
                    svc._insert_topic(topic_id, project["id"], (request.title or "").strip(), now)
                topic = svc._topic_row(topic_id)
                recipients, _rule = routing.resolve_recipients(store, topic, project, [request.target_profile])
                for attachment_id, item, size in copies:
                    attachments_mod.insert_row(store, attachment_id, topic_id, item.name, item.mime, size, item.kind)
                message_id, delivery_ids = svc._insert_user_message(
                    topic_id, project["id"], request.text, recipients, [c[0] for c in copies], "queue", now,
                    head_route=json.dumps(route, ensure_ascii=False), head_brief=request.brief or None, written_by="head")
                delegation = self.head.mem.delegation_add(
                    head_profile=request.head_profile, origin_topic_id=request.origin_topic_id,
                    origin_message_id=request.origin_message_id, origin_delivery_id=request.origin_delivery_id,
                    origin_session_id=request.origin_session_id, target_profile=request.target_profile,
                    target_topic_id=topic_id, target_message_id=message_id, target_delivery_id=delivery_ids[0],
                    created_topic=created, digest=request.digest, round=request.round)
        except BaseException:
            attachments_mod.remove_files(store, [c[0] for c in copies])
            raise
        if created:
            svc.announcer.topic(topic_id)
        if topic_id != request.origin_topic_id:  # 자기 주제에 맡기면 기다림이 없다. 여기서 알리면 사용자 글보다 상태가 먼저 나간다
            svc.announcer.topic(request.origin_topic_id)  # 원래 주제가 기다리기 시작했다(계약 11.4절 14번)
        photos = self.head.ops.photos if request.photo else None
        if photos is not None:  # 전달이 바로 끝나도 놓치지 않게 시작을 예약하기 전에 적는다
            photos.request(delivery_ids[0])
        try:
            svc.engine.schedule_after_send(message_id, delivery_ids)
        except BaseException:
            if photos is not None:
                photos.requested(delivery_ids[0])  # 읽으면 지워진다
            raise
        return ConnectResult(topic_id=topic_id, message_id=message_id, delivery_id=delivery_ids[0], created_topic=created,
                             delegation_id=delegation.id)

    # -- 개발 결과(`studio/service.py`의 `ServiceChat.send_ended`가 부른다. 이벤트 루프 안에서만) ----------------------------------
    def follow(self, *, head_topic_id: str, head_message_id: str, target_profile: str, target_topic_id: str,
               target_message_id: str, target_delivery_id: str) -> bool:
        """이미 보낸 개발 끝남 알림의 전달을, 그 일을 맡긴 헤드 글의 위임으로 적는다(계약 6절 **위임과 자동 보고**의 개발 결과).
        그 전달의 위임이 있으면(방금 만들었거나 이미 있었으면) 참. 원래 글이나 대상 전달이 없거나 지금 헤드가 그 글에 답한 적이
        없으면 아무것도 만들지 않고 거짓. 여러 번 불러도 위임과 보고는 하나다."""
        svc = self.service
        mem = self.head.mem
        with svc.store.txn():
            delegation = mem.delegation_by_target(target_delivery_id)
            if delegation is None:
                head = self.head.scope.head()
                from .continuity import result_destination
                destination = result_destination(svc.store, head_topic_id, head_message_id, target_topic_id, head)
                if destination is None:
                    return False
                source, head_topic_id, anchor, session = destination
                answered = mem.answered_by(head, source, head_message_id) if head else None
                if answered is None or mem.delivery_state(target_delivery_id) is None:
                    return False
                delegation = mem.delegation_add(
                    head_profile=head, origin_topic_id=head_topic_id, origin_message_id=anchor,
                    origin_delivery_id=answered[0], origin_session_id=session or answered[1], target_profile=target_profile,
                    target_topic_id=target_topic_id, target_message_id=target_message_id,
                    target_delivery_id=target_delivery_id, created_topic=False,
                    digest=hashlib.sha256(target_delivery_id.encode("utf-8")).hexdigest(), round=1)
        self.head.relay.completed(target_delivery_id)  # 위임을 적기 전에 답이 끝났으면 엔진이 다시 알려 주지 않는다
        svc.announcer.topic(delegation.origin_topic_id)  # 원래 주제의 기다림이 바뀌었으면 알린다(계약 11.4절 14번)
        return True

    # -- 보고 전달(`relay.Relay`와 전달 다시 시도가 부른다. 이벤트 루프 안에서만) ----------------------------------------------
    def report(self, request: RelayRequest) -> str | None:
        """보고 전달 한 건을 만든다: 전달 행 삽입과 위임 전환을 **한 트랜잭션**으로 한다(계약 6절 **위임과 자동 보고**).

        - `replace`가 없으면 처음 만들기(`sent`→`reporting`), 있으면 그 옛 보고 전달을 새 것으로 바꾼다(비교 후 교체).
        - 전환하지 못하면(이미 누가 가져감·조건 불충족) 아무것도 만들지 않고 `None`.
        - 전달은 원래 사용자 글에 대한 전달이고 `head_relay`(위임 id)를 갖는다. 그 턴의 글은 엔진이 `Head.relay_text`로 만든다."""
        svc = self.service
        store = svc.store
        d = request.delegation
        mem = self.head.mem
        topic = store.one("SELECT project_id FROM topics WHERE id = ?", (d.origin_topic_id,))
        session = store.one("SELECT id FROM topic_sessions WHERE id = ?", (d.origin_session_id,))
        message = store.one("SELECT id FROM messages WHERE id = ?", (d.origin_message_id,))
        if topic is None or session is None or message is None:
            return None
        new_delivery = new_id("delivery")

        class _NotClaimed(Exception):
            pass

        try:
            with store.txn():
                store.run(
                    "INSERT INTO deliveries(id, message_id, topic_id, project_id, recipient_profile, topic_session, state, "
                    "created_at, head_relay) VALUES (?, ?, ?, ?, ?, ?, 'queued', ?, ?)",
                    (new_delivery, d.origin_message_id, d.origin_topic_id, topic["project_id"], d.head_profile,
                     d.origin_session_id, store.now_ts(), d.id))
                if request.replace is None:
                    claimed = mem.delegation_claim(d.id, new_delivery)
                else:
                    claimed = mem.delegation_swap(d.id, request.replace, new_delivery, auto=request.auto)
                if not claimed:
                    raise _NotClaimed()
        except _NotClaimed:
            return None
        svc.engine.schedule_retry(new_delivery)  # 사용자 글 이벤트 없이 상태만 알리고 `queue` 규칙대로 시작한다
        return new_delivery

    # -- 안내 글(`studio/service.py`의 `ServiceChat.notice`가 부른다. 이벤트 루프 안에서만) --------------------------------------
    def notice(self, topic_id: str, key: str, text: str) -> str | None:
        """헤드가 쓴 안내 글 한 건을 그 헤드 주제에 넣고 글 id를 준다. 전달을 만들지 않으므로 헤드의 차례도 생기지 않는다.
        글 id는 `key`에서 만들어 같은 `key`면 한 번만 들어가고 같은 id를 준다. 주제가 없거나 보관됐거나, 헤드가 없거나 바뀌어
        지금 헤드가 그 주제에서 일한 적이 없으면 아무것도 넣지 않고 `None`이다."""
        svc = self.service
        store = svc.store
        message_id = PREFIXES["message"] + hashlib.sha256(key.encode("utf-8")).hexdigest()[:12]
        with store.txn():
            if store.one("SELECT 1 FROM messages WHERE id = ?", (message_id,)) is not None:
                return message_id
            head = self.head.scope.head()
            if not head or store.one(
                    "SELECT 1 FROM topics t JOIN topic_sessions s ON s.topic_id = t.id WHERE t.id = ? AND t.archived = 0 AND s.profile = ?",
                    (topic_id, head)) is None:
                return None
            self._insert_notice(message_id, topic_id, head, text)
        svc.bus.emit("message.created", {"topic_id": topic_id, "message": svc.views.message_by_id(message_id), "deliveries": []})
        svc.announcer.topic(topic_id, takeoff_allowed=False)
        return message_id

    def _insert_notice(self, message_id: str, topic_id: str, head: str, text: str) -> None:
        """전달 없이 끝난 헤드의 글 한 줄(부르는 쪽의 트랜잭션 안)."""
        store = self.service.store
        now = store.now_ts()
        seq = int(store.scalar("SELECT COALESCE(MAX(seq), 0) + 1 FROM messages WHERE topic_id = ?", (topic_id,)))
        store.run(
            "INSERT INTO messages(id, topic_id, seq, author_kind, author_profile, delivery_id, text, state, created_at, "
            "completed_at, completed_ord) VALUES (?, ?, ?, 'agent', ?, NULL, ?, 'completed', ?, ?, ?)",
            (message_id, topic_id, seq, head, text, now, now, store.next_ord()))
        store.run("UPDATE topics SET last_message_at = ? WHERE id = ?", (now, topic_id))

    # -- 깨우기 전달(`remind.Reminders.tick`이 부른다. 이벤트 루프 안에서만) -------------------------------------------------
    def wake(self, request: WakeRequest) -> str | None:
        """깨우기 전달 한 건을 만든다(계약 6절 **먼저 말 걸기**의 전달). **한 트랜잭션**으로 (1) 관제실의 `챙길 일` 주제를 맞추고
        (없거나 지워졌거나 보관됐으면 새로 만들고 헤드가 쓴 안내 글 한 건을 넣는다) (2) 헤드의 (주제, 직원) 세션 행을 맞추고
        (3) 헤드에게 가는 `queued` 전달(`message_id` = 그 주제의 가장 최근 글, `head_wake` = 깨우기 id)을 넣고 (4) 고른 알림 상태를
        보내는 중으로 바꾼다(`counted`면 오늘 수 +1). 헤드 미지정·관제실 없음·고른 항목이 더는 대기가 아님이면 아무것도 만들지 않고
        `None`. 새 사용자 메시지와 사용자 `message.created`는 만들지 않는다. 그 턴의 글은 엔진이 `Head.wake_text`로 만든다.
        `text`가 있으면 헤드 차례를 예약하지 않고 그 글을 바로 남긴다."""
        mem = self.head.mem

        def claim() -> bool:
            mem.wake_claim(request.wake_id, list(request.memory_ids), request.counted, request.day)
            return bool(mem.wake_items(request.wake_id))  # 그 사이 항목이 대기가 아니게 됐으면 전달·주제를 남기지 않는다

        delivery = self._wake_delivery(request.wake_id, claim) if request.memory_ids else None
        if delivery is None:
            return None
        if request.text is None:
            self.service.engine.schedule_retry(delivery)  # 사용자 글 이벤트 없이 상태만 알리고 `queue` 규칙대로 시작한다
        else:
            self.service.engine.say(delivery, request.text)
        return delivery

    def wake_sms(self, wake_id: str) -> str | None:
        """문자 알림의 깨우기 전달(계약 6절 **헤드 문자**). 묶음은 `sms/watch.py`가 이미 적어 두었다."""
        delivery = self._wake_delivery(wake_id, lambda: True)
        if delivery is not None:
            self.service.engine.schedule_retry(delivery)
        return delivery

    def leave_note(self, text: str) -> None:
        """`챙길 일`에 **정해진 글**(계약 6절 **먼저 말 걸기**)을 헤드의 글로 남긴다. 헤드가 없거나, 조용한 시간이거나, 그 주제에
        똑같은 글이 이미 있으면 아무것도 하지 않는다. 그래서 부르는 쪽은 조건이 참인 동안 매 주기 불러도 된다."""
        if self.head.reminders.quiet() or self.service.store.scalar(
                "SELECT 1 FROM messages WHERE topic_id = ? AND text = ? LIMIT 1", (self.head.mem.wake_topic_id(), text)):
            return
        delivery = self._wake_delivery(new_id("note"), lambda: True)
        if delivery is not None:
            self.service.engine.say(delivery, text)

    def _wake_delivery(self, wake_id: str, claim: Callable[[], bool]) -> str | None:
        """`챙길 일` 주제·세션·`queued` 전달을 한 트랜잭션으로 맞춘다. 헤드가 없거나 `claim`이 거짓이면 아무것도 남기지 않고 `None`.
        전달을 시작하거나 닫는 것은 부르는 쪽이 한다."""
        svc = self.service
        store = svc.store
        mem = self.head.mem
        head = self.head.scope.head()
        if not head:
            return None
        project_id = head_space.project_id(store)
        if project_id is None:
            return None
        new_delivery = new_id("delivery")

        class _NotClaimed(Exception):
            pass

        created = False
        try:
            with store.txn():
                now = store.now_ts()
                topic_id = mem.wake_topic_id()
                topic = store.one("SELECT project_id, archived FROM topics WHERE id = ?", (topic_id,)) if topic_id else None
                if topic is None or topic["archived"] or topic["project_id"] != project_id:
                    topic_id = new_id("topic")
                    svc._insert_topic(topic_id, project_id, HEAD_WAKE_TOPIC_TITLE, now)
                    mem.set_wake_topic_id(topic_id)
                    created = True
                anchor = store.scalar("SELECT id FROM messages WHERE topic_id = ? ORDER BY seq DESC LIMIT 1", (topic_id,))
                if anchor is None:  # 새 주제(또는 글이 하나도 없는 주제): 헤드가 쓴 안내 글이 첫 기준 글이다
                    anchor = new_id("message")
                    self._insert_notice(anchor, topic_id, head, HEAD_WAKE_TOPIC_INTRO)
                store.run("INSERT OR IGNORE INTO topic_sessions(id, topic_id, profile, created_at) VALUES (?, ?, ?, ?)",
                          (new_id("topic_session"), topic_id, head, now))
                session = store.scalar("SELECT id FROM topic_sessions WHERE topic_id = ? AND profile = ?", (topic_id, head))
                store.run(
                    "INSERT INTO deliveries(id, message_id, topic_id, project_id, recipient_profile, topic_session, state, "
                    "created_at, head_wake) VALUES (?, ?, ?, ?, ?, ?, 'queued', ?, ?)",
                    (new_delivery, anchor, topic_id, project_id, head, session, now, wake_id))
                if not claim():
                    raise _NotClaimed()
        except _NotClaimed:
            return None
        if created:
            svc.announcer.topic(topic_id)
        return new_delivery

    # -- 채팅 자연어 제어(확인 흐름은 `natural_control`) ----------------------------------------------------------------------
    async def prepare(self, command: head_natural.HeadCommand) -> tuple[Any, str] | str:
        """(지금 값, 확인에 보일 설명) 또는 바로 답할 글(바꿀 것이 없거나 할 수 없음)."""
        scope = self.head.scope
        if command.kind in ("assign", "clear"):
            if command.kind == "assign" and command.profile not in await self.service._profiles(internal=True):
                return "Hermes에 없는 프로필입니다. 직원 목록에서 이름을 확인해 주세요."
            if scope.head() == command.profile:
                return "이미 그 상태입니다." if command.profile else "지정된 헤드가 없습니다."
            return scope.head(), head_natural.describe(command)
        if command.kind == "scope":
            if command.profile not in await self.service._profiles():
                return "Hermes에 없는 프로필입니다. 직원 목록에서 이름을 확인해 주세요."
            if not command.managed and command.profile == scope.head():
                return "헤드 자신은 헤드 관리에서 뺄 수 없습니다."
            if scope.is_managed(command.profile) == command.managed:
                return "이미 그 상태입니다."
            return scope.is_managed(command.profile), head_natural.describe(command)
        if not scope.head():
            return "헤드가 지정되어 있지 않습니다."
        return self.head.mem.state().revision, head_natural.describe(command)

    async def apply(self, command: head_natural.HeadCommand) -> str:
        if command.kind in ("assign", "clear"):
            view = await self.put({"profile": command.profile, "revision": self.head.mem.state().revision})
            if view["profile"] != command.profile:
                return "저장 결과가 요청과 다릅니다. ‘헤드 상태’로 확인해 주세요."
            return f"헤드를 {command.profile}로 지정했습니다." if command.profile else "헤드 지정을 해제했습니다."
        if command.kind == "scope":
            item = await self.put_scope(command.profile, {"managed": command.managed})
            return f"{command.profile} · 헤드 관리 {'켬' if item['managed'] else '끔'}"
        job = self.head.api.rebuild({"scope": "all", "request_id": "chat-" + new_id("message")})["job"]
        return f"헤드 기억 다시 만들기를 시작했습니다(작업 {job['state']})."

    async def status_text(self) -> str:
        view = await self.get()
        if not view["profile"]:
            return "지정된 헤드가 없습니다. ‘<프로필>을 헤드로 지정해줘’로 지정할 수 있습니다."
        memory = view["memory"]
        known = await self.service._profiles()
        off = [name for name in known if not self.head.scope.is_managed(name)]
        rows = [f"헤드 {view['profile']} · 도구 {'준비됨' if view['tool'] == 'ready' else '이 Hermes에서 지원 안 함'}",
                f"기억 {memory['items']}건 · 대기 작업 {memory['queued']} · 실패 {memory['failed']}",
                f"마지막 정리 {memory['last_summary_at'] or '없음'} · 마지막 정리 시간 {memory['last_consolidated_at'] or '없음'}"]
        if view["memory_profile"]:
            rows.append(f"정리 담당 {view['memory_profile']}")
        if memory["paused"]:
            rows.append(f"정리 일시 정지 중({memory['pause_reason'] or '사유 미상'})")
        if off:
            rows.append("헤드 관리 끔: " + ", ".join(off))
        return "\n".join(rows)
