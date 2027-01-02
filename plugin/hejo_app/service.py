"""hejo_app 업무 로직(계약 6절). `api.py`는 HTTP를 이 서비스 호출로 바꾸기만 한다.

검증 순서의 원칙: 본문 모양(400) → 대상 존재(404) → 규칙(422·409). 오류는 모두 `errors.ApiError`다.
Hermes를 부르는 동기 호출은 `asyncio.to_thread`로 감싼다(어댑터가 자기 서버를 부르는 경우 루프 교착을 피한다).
"""

from __future__ import annotations

import asyncio
import base64
import os
import binascii
import json
import re
import sqlite3
import unicodedata
from zoneinfo import ZoneInfo
from .natural_control import NaturalControl
from .hire import capability_guide
from datetime import datetime, timedelta, timezone
from typing import Any, AsyncIterator, Callable

import logging

from . import attachments as attachments_mod, errors, format_guide, pages, routing, settings as settings_mod, status, topic_groups, topic_title, workspace as workspace_mod
from . import agent_grants, agent_photo, builtin_space, dev_announce, finance_guide, finance_lead, hire_template, reads, secret as secret_mod, toolset_guide, voice_guide
from . import choice_cards, head_space
from .finance_store import state_for
from .artifacts import guide as artifact_guide
from .artifacts.repo import ArtifactContext, ArtifactRepo
from .announce import Announcer
from .customer_channel import disconnect_cards, mark_deleted_messages, valid_button
from .app_release import AppRelease, AppReleases, ReleaseInvalid, valid_build
from .approval_text import McpRequest
from .clock import Clock, format_ts, local_date, parse_ts
from .constants import (
    ACTIVE_TOPIC_STATUSES,
    APP_RELEASE_CHUNK_BYTES,
    APP_RELEASES_DIR_NAME,
    AGENT_REASONING_VALUES,
    APPROVAL_MODES,
    APPROVAL_TIMEOUT_MAX,
    APPROVAL_TIMEOUT_MIN,
    ATTACHMENT_MAX_BYTES,
    ATTACHMENT_MAX_IMAGES,
    ATTACHMENT_MAX_TOTAL,
    CLIENT_MESSAGE_ID_MAX_CHARS,
    CLIENT_MESSAGE_TTL_SECONDS,
    CUSTOMER_CHANNEL_SOURCES,
    FINANCE_PROJECT_KIND,
    HEAD_PROJECT_KIND,
    HEAD_TOOLSET,
    HIRE_PROFILE,
    MEMBERS_ADD_MAX,
    MEMORY_PROFILE,
    MESSAGES_LIMIT_DEFAULT,
    MESSAGES_LIMIT_MAX,
    PENDING_MAX_ITEMS,
    PROJECT_NAME_MAX_CHARS,
    PROJECTS_LIMIT_DEFAULT,
    PROJECTS_LIMIT_MAX,
    SEND_TEXT_MAX_CHARS,
    SUMMARY_OFFSET_MAX,
    SUMMARY_OFFSET_MIN,
    TOPIC_PIN_LIMIT,
    TOPIC_TITLE_MAX_CHARS,
    TOPICS_LIMIT_DEFAULT,
    TOPICS_LIMIT_MAX,
)
from .engine import Engine, moved_replies
from .events import EventBus
from .hire import RoleTemplate, notify_hired, plan_toolsets, toolset_configured, valid_profile_name
from .ids import new_id
from .runner import (
    HermesAdmin, HermesConfirmationRequired, HermesError, HermesProfile, HermesProfileExists, HermesRunner, HermesUnavailable, HermesUnsupported,
    SessionRef,
)
from .schedules import Book, Schedules
from .store import Store
from .studio.development import JobService
from .views import Views, approval_choices, topic_flight_code


log = logging.getLogger("hejo_app")
RECENT_QUERY_MAX_CHARS = 80  # 최근 대화 검색어(`q`)의 글자 수. 자모를 모은 뒤에 센다
_INTERNAL_ROLES = {HIRE_PROFILE: "hire_template", MEMORY_PROFILE: "memory_profile"}


def _search_form(text: str) -> str:
    """검색 비교용 글: 한글 자모를 모으고(NFC) 소문자로 바꾼다."""
    return unicodedata.normalize("NFC", text).lower()


def _from_customer(topic: Any) -> bool:
    """고객 주제(`origin.kind`가 `customer`)인지."""
    return bool(topic["origin"]) and json.loads(topic["origin"]).get("kind") == "customer"


def _parse_since(value: Any) -> datetime:
    """사용량의 `since`: 시간대가 붙은 ISO 8601 시각(`Z` 또는 `±hh:mm`). 없거나 형식이 틀리거나 시간대가 없으면 400 `invalid_request`."""
    parsed = None
    if isinstance(value, str) and "T" in value:
        try:
            parsed = datetime.fromisoformat(value.strip())
            if parsed.tzinfo is not None:
                parsed = parsed.astimezone(timezone.utc)
        except (ValueError, OverflowError):
            parsed = None
    if parsed is None or parsed.tzinfo is None or parsed.utcoffset() is None:
        raise errors.invalid_request("since는 ISO 8601 시각이어야 합니다.", "since")
    return parsed


def _require_object(body: Any) -> dict[str, Any]:
    if not isinstance(body, dict):
        raise errors.invalid_request("요청 본문은 JSON 객체여야 합니다.")
    return body


def _only_fields(body: dict[str, Any], allowed: set[str]) -> None:
    for key in body:
        if key not in allowed:
            raise errors.invalid_request(f"알 수 없는 필드입니다: {key}", key)


def _text_field(body: dict[str, Any], key: str, max_chars: int, *, required: bool = True) -> str | None:
    if key not in body or body[key] is None:
        if required:
            raise errors.invalid_request(f"{key}는 비어 있지 않은 문자열이어야 합니다.", key)
        return None
    value = body[key]
    if not isinstance(value, str) or not value.strip():
        raise errors.invalid_request(f"{key}는 비어 있지 않은 문자열이어야 합니다.", key)
    if len(value) > max_chars:
        raise errors.invalid_request(f"{key}는 {max_chars}자 이하여야 합니다.", key)
    return value


def _profile_list(body: dict[str, Any], key: str, *, minimum: int = 0, maximum: int | None = None) -> list[str]:
    value = body.get(key)
    if value is None:
        value = []
    if not isinstance(value, list) or not all(isinstance(v, str) and v for v in value):
        raise errors.invalid_request(f"{key}는 프로필 이름 문자열의 배열이어야 합니다.", key)
    unique: list[str] = []
    for v in value:
        if v not in unique:
            unique.append(v)
    if len(unique) < minimum or (maximum is not None and len(unique) > maximum):
        raise errors.invalid_request(f"{key}는 {minimum}~{maximum}개여야 합니다.", key)
    return unique


def _client_message_id(body: dict[str, Any]) -> str | None:
    """`client_message_id`(메시지 전송·주제 시작 공통): 없으면 None, 있으면 1~`CLIENT_MESSAGE_ID_MAX_CHARS`자 문자열(아니면 400)."""
    value = body.get("client_message_id")
    if value is not None and (not isinstance(value, str) or not 1 <= len(value) <= CLIENT_MESSAGE_ID_MAX_CHARS):
        raise errors.invalid_request(f"client_message_id는 1~{CLIENT_MESSAGE_ID_MAX_CHARS}자 문자열이어야 합니다.", "client_message_id")
    return value


def _attachment_fields(body: dict[str, Any]) -> tuple[str, str, str]:
    """첨부 하나의 `name`·`mime`(1~255자)·`data_base64`(문자열) 모양 검사(첨부 올리기·주제 시작 공통). (name, mime, encoded)."""
    name = body.get("name")
    if not isinstance(name, str) or not name.strip() or len(name) > 255:
        raise errors.invalid_request("name은 1~255자 문자열이어야 합니다.", "name")
    mime = body.get("mime")
    if not isinstance(mime, str) or not mime.strip() or len(mime) > 255:
        raise errors.invalid_request("mime은 1~255자 문자열이어야 합니다.", "mime")
    encoded = body.get("data_base64")
    if not isinstance(encoded, str):
        raise errors.invalid_request("data_base64는 문자열이어야 합니다.", "data_base64")
    return name.strip(), mime.strip(), encoded


def _decode_attachment(encoded: str) -> bytes:
    """base64를 디코드한다. 16 MiB 초과는 413, 깨진 base64·빈 파일은 400(첨부 올리기·주제 시작 공통)."""
    if len(encoded) > (ATTACHMENT_MAX_BYTES // 3 + 2) * 4:
        raise errors.attachment_too_large(ATTACHMENT_MAX_BYTES)  # 디코드하기 전에도 확실히 한도를 넘는다
    try:
        data = base64.b64decode(encoded, validate=True)
    except (binascii.Error, ValueError):
        raise errors.invalid_request("data_base64가 올바른 base64가 아닙니다.", "data_base64") from None
    if len(data) > ATTACHMENT_MAX_BYTES:
        raise errors.attachment_too_large(ATTACHMENT_MAX_BYTES)
    if not data:
        raise errors.invalid_request("data_base64가 비어 있습니다.", "data_base64")
    return data


def _attachment_kind(mime: str) -> str:
    return "image" if mime.lower().startswith("image/") else "file"


def _check_attachment_counts(kinds: list[str]) -> None:
    """이미지 `ATTACHMENT_MAX_IMAGES`개·전체 `ATTACHMENT_MAX_TOTAL`개 초과는 400 `too_many_attachments`."""
    images = sum(1 for k in kinds if k == "image")
    if images > ATTACHMENT_MAX_IMAGES:
        raise errors.too_many_attachments("image", ATTACHMENT_MAX_IMAGES, images)
    if len(kinds) > ATTACHMENT_MAX_TOTAL:
        raise errors.too_many_attachments("total", ATTACHMENT_MAX_TOTAL, len(kinds))


def _secret_attachments() -> errors.ApiError:
    """시크릿 대화는 첨부를 받지 않는다: Hermes가 올린 파일의 사본을 남기고 지울 방법을 주지 않는다."""
    return errors.invalid_request("시크릿 대화에는 파일과 사진을 붙일 수 없습니다.", "attachments")


START_KEY_PREFIX = "topic_start:"


def _start_key(project_id: str, client_message_id: str) -> str:
    return f"{START_KEY_PREFIX}{project_id}:{client_message_id}"


def _live_start_record(value: str | None, cutoff: str) -> dict[str, Any] | None:
    """시작 멱등 기록 값을 읽는다. 없거나, 읽을 수 없거나, 만든 시각이 `cutoff` 이전(24시간 지남)이면 None(없는 것으로 취급)."""
    if value is None:
        return None
    try:
        record = json.loads(value)
        created = record["created_at"]
        if record.get("deleted") is not True:
            record["response"]
    except (ValueError, TypeError, KeyError):
        return None
    if not isinstance(created, str) or created <= cutoff:
        return None
    return record


class Service:
    def __init__(
        self,
        *,
        store: Store,
        bus: EventBus,
        views: Views,
        runner: HermesRunner,
        admin: HermesAdmin,
        engine: Engine,
        announcer: Announcer,
        templates: dict[str, RoleTemplate],
        clock: Clock,
        plugin_version: str,
        contract_version: str,
        customers: Any = None,
        hermes_status: Any = None,
    ):
        from .studio import StudioService

        self.studio = StudioService(store)
        self.studio_jobs = None  # 로컬 개발실 연결 뒤에만 생긴다(runtime._attach_local_studio)
        self.studio_chat = None  # 개발 준비가 안 된 동안의 대화 모드 연결(같은 시점에 생긴다)
        self.dev_defaults = None  # `dev_defaults.DevDefaults`(같은 시점에 생긴다)
        if hasattr(runner, "studio"):
            runner.studio = self.studio
        self.hermes_status = hermes_status  # `GET /health`의 `hermes`(계약 6절)를 주는 함수
        self.customers = customers  # `customer_channel.CustomerChannelSync`(없으면 고객 채널 발견·가져오기를 하지 않는다)
        self.store, self.bus, self.views, self.runner, self.admin = store, bus, views, runner, admin
        self.engine, self.announcer, self.templates, self.clock = engine, announcer, templates, clock
        self.control = NaturalControl()
        self.live_moves: set[str] = set()
        self.head = None       # `head.Head`(runtime이 만든 뒤 넣는다). 없으면 헤드 기능 전체가 없다
        self.groups = topic_groups.TopicGroups(store, bus, lambda: self.head)
        self.artifacts: ArtifactRepo | None = None  # runtime이 만든 뒤 넣는다
        self.head_desk = None  # `head.HeadDesk`
        self.head_settings = None  # `head_settings.desk.SettingsDesk`(runtime이 넣는다)
        self.head_sms = None  # `sms.desk.SmsDesk`(runtime이 넣는다)
        self.schedules: Schedules | None = None  # runtime이 만든 뒤 넣는다
        engine.natural = self.natural
        engine.is_control = self._is_control
        engine.tick_daily = self.tick_daily
        self.plugin_version, self.contract_version = plugin_version, contract_version
        self.app_releases = AppReleases(store.path.parent / APP_RELEASES_DIR_NAME)  # 게시 스크립트 소유 폴더, 읽기만

    # -- Hermes 호출 보조 ------------------------------------------------------------------------------------------
    async def _hermes(self, fn: Callable[..., Any], *args: Any, **kwargs: Any) -> Any:
        try:
            return await asyncio.to_thread(fn, *args, **kwargs)
        except HermesUnavailable as exc:
            raise errors.hermes_unavailable(str(exc) or "Hermes 표준 API에 연결할 수 없습니다.") from exc
        except HermesConfirmationRequired as exc:
            raise errors.confirmation_required(str(exc)) from exc
        except HermesError as exc:
            raise errors.hermes_error(str(exc) or "Hermes가 오류로 응답했습니다.") from exc

    async def _profiles(self, *, internal: bool = False) -> dict[str, HermesProfile]:
        """직원 목록의 출처. 내부 프로필(고용 템플릿, 헤드 기억 정리 담당)은 이 한 곳에서 뺀다(직원 목록·구성원 추가·받는 직원·
        헤드 관리 범위·금융 총괄과 개발팀장 후보에 나오지 않는다). 그 프로필들의 지정을 검증할 때와 고용의 이름 충돌 확인만
        `internal=True`로 거르지 않은 목록을 본다."""
        known = {p.name: p for p in await self._hermes(self.runner.list_profiles)}
        if internal:
            return known
        hidden = self._internal_profiles(known)
        return {name: info for name, info in known.items() if name not in hidden}

    def _internal_profiles(self, known: dict[str, HermesProfile] | None = None) -> set[str]:
        names = {hire_template.get(self.store)}
        if self.head is not None:
            names.add(self.head.mem.state().memory_profile)
        if known is None or _INTERNAL_ROLES.keys() & known.keys():
            names.update(_INTERNAL_ROLES.keys() - self.internal_conflicts())
        return names - {""}

    def _assigned_roles(self) -> dict[str, str]:
        state = self.head.mem.state() if self.head is not None else None
        with state_for(self.store, read_only=True) as finance_state:
            finance = finance_lead.current(finance_state)[0]
        jobs = self.studio_jobs
        return {
            "head": state.profile if state else "",
            "memory_profile": state.memory_profile if state else "",
            "hire_template": hire_template.get(self.store),
            "finance_lead": finance,
            "dev_lead": (jobs._designated("local") if jobs is not None else None) or "",
        }

    def internal_conflicts(self) -> set[str]:
        """다른 역할을 맡은 전용 이름은 기존 배정을 유지하고 자동 확보에서 제외한다."""
        conflicts = {holder for role, holder in self._assigned_roles().items()
                     if holder in _INTERNAL_ROLES and _INTERNAL_ROLES[holder] != role}
        # 프로젝트에 배치하지 않은 기존 고용 직원도 자동 원본이나 정리 담당으로 삼지 않는다.
        conflicts.update(row["profile"] for row in self.store.all(
            "SELECT profile FROM project_members WHERE profile IN (?, ?) "
            "UNION SELECT name FROM hired_profiles WHERE name IN (?, ?)",
            (HIRE_PROFILE, MEMORY_PROFILE, HIRE_PROFILE, MEMORY_PROFILE),
        ))
        return conflicts

    def _role(self, profile: str, *, skip: str = "") -> str | None:
        """명시한 역할과 기존 구성원이 자동 내부 역할보다 우선한다. `skip`은 지금 지정하려는 역할이다."""
        for role, holder in self._assigned_roles().items():
            if role != skip and holder == profile:
                return role
        if self.store.one("SELECT 1 FROM project_members WHERE profile = ? LIMIT 1", (profile,)):
            return "member"
        role = _INTERNAL_ROLES.get(profile)
        if role and self.store.one("SELECT 1 FROM hired_profiles WHERE name = ?", (profile,)):
            return None
        return role if role != skip else None

    def refuse_head_and_lead(self, profile: str, role: str, db: sqlite3.Connection | None = None) -> None:
        """헤드(`head`)와 개발팀장(`dev_lead`)은 한 직원이 함께 맡지 못한다. 헤드는 대화 전체의 기억을, 팀장은 그 가운데 개발 구역의
        것만 받는다. 둘 가운데 `role`로 지정하려는 직원이 다른 하나를 맡고 있으면 409다. 두 역할을 지정하는 길은 모두 여기에 묻는다.

        툴셋을 건드리기 전에 한 번, 저장하는 쓰기 트랜잭션 안에서 그 연결(`db`)로 다시 묻는다. 두 지정은 같은 DB에 서로 다른 연결로
        쓰므로, 쓰기 잠금을 쥔 동안에는 먼저 저장된 쪽이 보이고 그 뒤에 다른 쪽이 끼어들지 못한다."""
        other = {"head": "dev_lead", "dev_lead": "head"}[role]
        if db is None:
            holder = self._assigned_roles()[other]
        elif other == "head":
            holder = self.head.mem.state_in(db).profile if self.head is not None else ""
        else:
            holder = JobService.lead_in(db, "local") if self.studio_jobs is not None else ""
        if profile and holder == profile:
            raise errors.role_conflict(profile, other)

    def _now_epoch(self) -> int:
        return int(self.clock.now().timestamp())

    async def _web(self, profile: str):
        return next((t for t in await self._toolsets(profile) if t.name == "web"), None)

    def _is_head(self, profile: str, topic_id: str) -> bool:
        return self.head is not None and self.head.scope.is_head(profile, topic_id)

    def _is_control(self, topic_id: str, profile: str, text: str, recipients: list[str]) -> bool:
        if recipients != [profile]:
            return False
        from .head import continuity
        if continuity.command(text) and self.store.scalar(
                "SELECT 1 FROM topics t JOIN projects p ON p.id=t.project_id "
                "WHERE t.id=? AND p.kind=? AND t.secret=0 AND t.archived=0", (topic_id, HEAD_PROJECT_KIND)):
            return True
        topic = self.store.one("SELECT origin, archived, secret FROM topics WHERE id=?", (topic_id,))
        return bool(topic and not (topic["origin"] or topic["archived"] or topic["secret"])
                    and self.control.intent(self, topic_id, profile, text) is not None)

    async def natural(self, topic, profile, message):
        """(직원 턴 대신 할 답, 턴에 붙일 안내). 사용자가 직접 쓴 글만 관리 입력으로 해석한다(계약 1.12절). 헤드의 글, 개발 알림, 글쓴이를
        모르는 글은 어떤 문구가 들어 있어도 원문 그대로 직원에게 보낸다(사용자 없이 설정을 바꾸는 길을 막는다)."""
        text = message["text"].strip()
        daily = message["written_by"] == "system" and text.startswith("[HEJO 매일 실행 ")
        if (not (daily or message["written_by"] == "user") or topic["origin"] or topic["archived"]
                or message["attachment_ids"] or json.loads(message["recipients"]) != [profile]):
            return None, ""
        if daily:
            # 아티팩트 예약의 글에는 직원이 지은 제목이 들어 있다. 제목의 낱말은 검색 부탁이 아니다.
            if self.artifacts.request(message["id"]) is None and re.search("검색|뉴스|기사", text):
                web = await self._web(profile)
                if not web or not web.enabled or not web.configured:
                    return "web 도구가 꺼져 있거나 연결되지 않아 오늘 검색을 실행하지 못했습니다.", ""
            return None, ("원래 주제에만 답하세요. 외부 전송이나 새 예약은 하지 마세요. "
                          "기사나 뉴스는 웹 검색 도구로 확인하고 날짜와 출처 링크를 함께 요약하세요. "
                          "검색에 실패하면 실패를 알리고 추측하지 마세요.")
        self._require_member(topic["project_id"], profile)
        from .head import continuity
        if (continuity.command(text) and not message["voice"] and not message["head_route"]
                and topic["project_id"] == head_space.project_id(self.store)):
            return continuity.move(self, topic, profile, message), ""
        result = await self.control.handle(self, topic["id"], profile, text)
        if result is None and re.search(r"검색|뉴스|기사|예약|도구", text):
            try:
                return None, capability_guide(await self._toolsets(profile), head=self._is_head(profile, topic["id"]))
            except errors.ApiError:
                return None, capability_guide(None, head=self._is_head(profile, topic["id"]))
        return result, ""

    async def tick_daily(self):
        """옛 실행기: 아직 Hermes로 넘어가지 않은 매일 예약. 한 예약의 실패가 다른 예약을 막지 않는다."""
        now = self.clock.now().astimezone(ZoneInfo("Asia/Seoul"))
        for job in Book(self.store).due_dailies(format_ts(now)):
            try:
                self._run_daily(job, now)
            except Exception as exc:  # noqa: BLE001 - 차례를 넘기지 않았으므로 다음 점검에서 다시 한다
                log.warning("매일 예약 실행 실패(예약 %s): %s", job["id"], type(exc).__name__)

    def _run_daily(self, job: Any, now: datetime) -> None:
        due = parse_ts(job["due"]).astimezone(now.tzinfo)
        today = due.replace(year=now.year, month=now.month, day=now.day)
        fire = today <= now
        next_due = today + timedelta(days=int(fire))
        profile, topic_id = job["profile"], job["topic_id"]
        with self.store.txn():
            if not self.store.run("UPDATE daily_jobs SET due=? WHERE id=? AND due=?",
                                  (format_ts(next_due), job["id"], job["due"])).rowcount:
                return
            topic = self.store.one("SELECT * FROM topics WHERE id=?", (topic_id,))
            if (not fire or not topic or topic["origin"] or topic["archived"]
                    or profile not in routing.project_members(self.store, topic["project_id"])):
                return
            context = None
            if job["artifact_id"]:  # 매일 새로 만들기: 최신 판을 고쳐 달라는 요청으로 보낸다. 지운 것은 다음 날로 넘긴다
                artifact = self.artifacts.row(job["artifact_id"])
                if artifact is None or self.artifacts.revise_block(artifact) is not None:
                    return
                context = ArtifactContext("revise", artifact["id"], artifact["version"])
            prompt = f"[HEJO 매일 실행 {job['id']}] {job['prompt']}"
            message, deliveries = self._insert_user_message(
                topic_id, topic["project_id"], prompt, [profile], [], "queue", format_ts(now), written_by="system")
            if context is not None:
                self.artifacts.add_request(message, topic_id, context)
        self.engine.schedule_after_send(message, deliveries)

    # -- 조회 보조 ------------------------------------------------------------------------------------------------
    def _project_row(self, project_id: str) -> Any:
        row = self.store.one("SELECT * FROM projects WHERE id = ?", (project_id,))
        if row is None:
            raise errors.project_not_found(project_id)
        return row

    def _topic_row(self, topic_id: str) -> Any:
        row = self.store.one("SELECT * FROM topics WHERE id = ?", (topic_id,))
        if row is None:
            raise errors.topic_not_found(topic_id)
        return row

    def _require_member(self, project_id: str, profile: str, message: str = "이 프로젝트의 멤버가 아닙니다.") -> None:
        if profile not in routing.project_members(self.store, project_id):
            raise errors.not_a_member(message, [profile])

    # -- health ---------------------------------------------------------------------------------------------------
    def health(self) -> dict[str, Any]:
        return {
            "plugin": "hejo_app",
            "version": self.plugin_version,
            "contract_version": self.contract_version,
            "supports_reply_split": True,
            "schema_version": self.store.schema_version,
            "db_epoch": self.store.epoch,
            "hermes": self.hermes_status() if self.hermes_status else {"status": "unknown", "version": None, "missing": []},
        }

    # -- 앱 자체 갱신(계약 6절) --------------------------------------------------------------------------------------
    async def app_release(self) -> dict[str, Any]:
        try:
            release = await asyncio.to_thread(self.app_releases.current)
        except ReleaseInvalid:
            raise errors.app_release_not_found() from None
        return release.public()

    async def app_release_archive(self, query: dict[str, str]) -> tuple[AppRelease, AsyncIterator[bytes], Callable[[], None]]:
        """검사 순서 400(`build`) → 404(릴리스) → 409(빌드 다름). 돌려주는 것: 릴리스, 본문 조각, 핸들 닫기(여러 번 불러도 된다)."""
        build = query.get("build")
        if not valid_build(build):
            raise errors.invalid_request("build는 1~12자리 숫자여야 합니다.", "build")
        try:
            release, handle = await asyncio.to_thread(self.app_releases.open_archive)
        except ReleaseInvalid:
            raise errors.app_release_not_found() from None
        if release.build != build:
            handle.close()
            raise errors.app_release_changed(release.build)
        return release, self._archive_chunks(handle, release.size), handle.close

    async def _archive_chunks(self, handle: Any, size: int) -> AsyncIterator[bytes]:
        """연 파일에서 `size` 바이트를 조각으로 읽어 보낸다(통째로 메모리에 올리지 않는다). 보내는 중에 파일이 짧아지면 사유 코드를
        한 줄 남기고 예외 없이 일찍 끝난다. 본문이 `size`보다 짧으면 응답(`api.ExactLengthResponse`)이 끝맺지 않고 연결을 끊는다."""
        remaining = size
        try:
            while remaining > 0:
                try:
                    chunk = await asyncio.to_thread(handle.read, min(APP_RELEASE_CHUNK_BYTES, remaining))
                except OSError:
                    chunk = b""
                if not chunk:
                    self.app_releases.note_truncated()
                    return
                remaining -= len(chunk)
                yield chunk
        finally:
            handle.close()

    # -- 프로젝트 ---------------------------------------------------------------------------------------------------
    def list_projects(self, query: dict[str, str]) -> dict[str, Any]:
        limit = pages.parse_limit(query.get("limit"), PROJECTS_LIMIT_DEFAULT, PROJECTS_LIMIT_MAX)
        return pages.build_page(
            self.store,
            pages.SqlSource(self.store, "projects", "seq", "kind NOT IN (?, ?)", builtin_space.KINDS),  # 내장 공간(금융·관제실)은 목록에 없다
            pages.CursorScope("projects", ""),
            limit=limit, before=query.get("before"), after=query.get("after"),
            default_to_end=False, render=self.views.project, now=self._now_epoch(),
        )

    async def create_project(self, body: Any) -> dict[str, Any]:
        body = _require_object(body)
        _only_fields(body, {"name", "description", "members", "lead", "workspace_path"})
        name = _text_field(body, "name", PROJECT_NAME_MAX_CHARS)
        description = body.get("description", "")
        if description is None:
            description = ""
        if not isinstance(description, str):
            raise errors.invalid_request("description은 문자열이어야 합니다.", "description")
        members = _profile_list(body, "members")
        lead = body.get("lead")
        if lead is not None and (not isinstance(lead, str) or not lead):
            raise errors.invalid_request("lead는 프로필 이름 문자열이어야 합니다.", "lead")
        if lead is not None and lead not in members:
            raise errors.not_a_member("담당으로 지정한 직원이 이 프로젝트의 멤버가 아닙니다.", [lead])
        requested = body.get("workspace_path")
        workspace = workspace_mod.validate(self.store, requested) if requested is not None else None  # 아무것도 저장하기 전에 검사
        infos = await self._resolve_members(members)
        if workspace is None:
            workspace = workspace_mod.create_default(self.store, name.strip())  # `~/HEJO/<안전한 이름>`
        now = self.store.now_ts()
        project_id = new_id("project")
        with self.store.txn():
            self.store.run(
                "INSERT INTO projects(id, name, description, lead_profile, next_flight_no, workspace_path, created_at, updated_at) "
                "VALUES (?, ?, ?, ?, 1, ?, ?, ?)",
                (project_id, name.strip(), description, lead, workspace, now, now),
            )
            for profile in members:
                self._insert_member(project_id, profile, infos[profile], now)
        await self._register_workspace(name.strip(), workspace, members)
        return self.views.project_by_id(project_id)

    async def _register_workspace(self, name: str, path: str, profiles: list[str]) -> None:
        """작업 폴더를 각 직원 프로필의 Hermes 프로젝트로 등록한다. 실패는 요청을 막지 않고 진행하되 조용히 삼키지 않고 플러그인 로그에 남긴다
        (프로필 이름과 사유 코드=예외 클래스 이름만. 경로·프로젝트 이름·본문·예외 메시지는 쓰지 않는다)."""
        for profile in profiles:
            try:
                await asyncio.to_thread(self.admin.register_project, profile, name, path)
            except Exception as exc:  # noqa: BLE001 - 등록 실패는 경고만 남기고 진행한다
                log.warning("Hermes 프로젝트 등록 실패(프로필 %s): %s", profile, getattr(exc, "reason", None) or type(exc).__name__)

    def reconcile_workspace_registrations(self) -> tuple[int, int]:
        """플러그인 시작 때: 작업 폴더가 있는 모든 프로젝트를 그 멤버 프로필마다 Hermes 프로젝트로 등록한다(6단계 이전 프로젝트 보충).
        이미 등록된 폴더는 어댑터가 건너뛴다(멱등). 실패는 프로필 이름과 사유 코드만 경고로 남기고 다음으로 넘어가며 시작을 막지 않는다.
        돌려주는 값은 (대상 쌍 수, 실패 수)."""
        targets: list[tuple[str, str, str]] = []
        try:
            rows = self.store.all("SELECT id, name, workspace_path FROM projects WHERE workspace_path IS NOT NULL AND workspace_path != '' ORDER BY seq")
            for row in rows:
                for profile in routing.project_members(self.store, row["id"]):
                    targets.append((profile, row["name"], row["workspace_path"]))
        except Exception as exc:  # noqa: BLE001 - 보충은 부가 동작이라 시작을 막지 않는다
            log.warning("Hermes 프로젝트 등록 보충 건너뜀: %s", type(exc).__name__)
            return 0, 0
        failed = 0
        for profile, name, path in targets:
            try:
                self.admin.register_project(profile, name, path)
            except Exception as exc:  # noqa: BLE001 - 등록 실패는 경고만 남기고 다음 프로필로
                failed += 1
                log.warning("Hermes 프로젝트 등록 실패(프로필 %s): %s", profile, getattr(exc, "reason", None) or type(exc).__name__)
        log.info("Hermes 프로젝트 등록 보충: 대상 %d쌍, 실패 %d", len(targets), failed)
        return len(targets), failed

    async def _resolve_members(self, profiles: list[str]) -> dict[str, tuple[str, str | None]]:
        """Hermes에 있는 프로필인지 확인하고 (표시 이름, 역할)을 돌려준다. 없으면 404 `profile_not_found`."""
        if not profiles:
            return {}
        known = await self._profiles()
        missing = [p for p in profiles if p not in known]
        if missing:
            raise errors.profile_not_found(missing)
        result: dict[str, tuple[str, str | None]] = {}
        for p in profiles:
            hired = self.store.one("SELECT display_name, role FROM hired_profiles WHERE name = ?", (p,))
            if hired:
                result[p] = (hired["display_name"], hired["role"])
            else:
                result[p] = (known[p].display_name or p, known[p].role)
        return result

    def _insert_member(self, project_id: str, profile: str, info: tuple[str, str | None], now: str) -> None:
        self.store.run(
            "INSERT OR IGNORE INTO project_members(project_id, profile, display_name, role, joined_at) VALUES (?, ?, ?, ?, ?)",
            (project_id, profile, info[0], info[1], now),
        )

    def get_project(self, project_id: str) -> dict[str, Any]:
        return self.views.project(self._project_row(project_id))

    def project_usage(self, project_id: str, query: dict[str, str]) -> dict[str, Any]:
        """`GET /projects/{project_id}/usage?since=`(계약 6절): 그 프로젝트의 주제에 속한 전달 가운데 끝난 시각(`deliveries.finished_at`)이
        `since` 이상인 것의 `tokens` 합(`NULL`은 0)과 수. 토큰 값은 로그에 남기지 않는다."""
        since = _parse_since(query.get("since"))
        self._project_row(project_id)
        # `finished_at`은 초 단위 UTC 문자열이다. `since`에 초 미만이 있으면 다음 초부터가 '같거나 뒤'다.
        comparison = ">" if since.microsecond else ">="
        bound = format_ts(since)
        row = self.store.one(
            "SELECT COALESCE(SUM(d.tokens), 0) AS total, COUNT(*) AS turns FROM deliveries d JOIN topics t ON t.id = d.topic_id "
            f"WHERE t.project_id = ? AND d.finished_at IS NOT NULL AND d.finished_at {comparison} ?",
            (project_id, bound),
        )
        return {"project_id": project_id, "since": bound, "total_tokens": int(row["total"]), "turns": int(row["turns"])}

    async def update_project(self, project_id: str, body: Any) -> dict[str, Any]:
        row = self._project_row(project_id)
        builtin_space.reject_change(row)
        body = _require_object(body)
        _only_fields(body, {"name", "description", "workspace_path"})
        if not body:
            raise errors.invalid_request("name, description, workspace_path 중 하나 이상이 필요합니다.")
        sets: dict[str, Any] = {}
        if "name" in body:
            sets["name"] = _text_field(body, "name", PROJECT_NAME_MAX_CHARS).strip()
        if "description" in body:
            if not isinstance(body["description"], str):
                raise errors.invalid_request("description은 문자열이어야 합니다.", "description")
            sets["description"] = body["description"]
        moved: str | None = None
        if "workspace_path" in body:
            real = workspace_mod.validate(self.store, body["workspace_path"], exclude_project=project_id)  # 자기 폴더는 허용
            if not row["workspace_path"] or os.path.realpath(row["workspace_path"]) != real:
                running = int(self.store.scalar(
                    "SELECT COUNT(*) FROM deliveries WHERE project_id = ? AND state = 'running'", (project_id,), 0))
                if running:
                    raise errors.ApiError(409, "project_busy", "실행 중인 전달이 있어 작업 폴더를 바꿀 수 없습니다.", {"active_deliveries": running})
                sets["workspace_path"] = moved = real
        sets["updated_at"] = self.store.now_ts()
        assignments = ", ".join(f"{k} = ?" for k in sets)
        self.store.run(f"UPDATE projects SET {assignments} WHERE id = ?", (*sets.values(), row["id"]))
        if moved is not None:
            await self._move_sessions(project_id, moved)
            await self._register_workspace(sets.get("name", row["name"]), moved, list(routing.project_members(self.store, project_id)))
        return self.views.project_by_id(project_id)

    async def _move_sessions(self, project_id: str, path: str) -> None:
        """쉬고 있는 (주제, 직원) 세션을 새 폴더로 옮긴다. 옮기지 못한 세션은 다음 턴 시작 때 엔진이 다시 맞춘다."""
        sessions = self.store.all(
            "SELECT s.* FROM topic_sessions s JOIN topics t ON s.topic_id = t.id "
            "WHERE t.project_id = ? AND s.hermes_session_id IS NOT NULL", (project_id,))
        for s in sessions:
            try:
                await self._hermes(self.runner.set_cwd, SessionRef(profile=s["profile"], hermes_session_id=s["hermes_session_id"]), path)
                self.store.run("UPDATE topic_sessions SET cwd = ? WHERE id = ?", (path, s["id"]))
            except errors.ApiError as exc:
                log.warning("세션 작업 폴더 이동 실패(프로필 %s): %s", s["profile"], exc.code)

    def fs_complete(self, query: dict[str, str]) -> dict[str, Any]:
        return workspace_mod.complete(query.get("path"))

    def _busy_counts(self, project_id: str, profile: str | None = None) -> tuple[int, int]:
        extra, params = ("", (project_id,)) if profile is None else (" AND {col} = ?", (project_id, profile))
        deliveries = int(self.store.scalar(
            "SELECT COUNT(*) FROM deliveries WHERE project_id = ? AND state IN ('queued','running')" + extra.format(col="recipient_profile"),
            params, 0))
        pending = int(self.store.scalar(
            "SELECT COUNT(*) FROM pending WHERE project_id = ? AND state = 'pending'" + extra.format(col="profile"), params, 0))
        return deliveries, pending

    def delete_project(self, project_id: str) -> dict[str, Any]:
        from .head.memory_store import MemoryStore
        from .head.scope import unmanaged_profiles

        builtin_space.reject_change(self._project_row(project_id))
        active, pending = self._busy_counts(project_id)
        if active or pending:
            raise errors.ApiError(
                409, "project_busy", "대기 중이거나 실행 중인 전달·허락·질문이 있어 삭제할 수 없습니다.",
                {"active_deliveries": active, "pending": pending},
            )
        files = [r["id"] for r in self.store.all(
            "SELECT a.id FROM attachments a JOIN topics t ON a.topic_id = t.id WHERE t.project_id = ?", (project_id,))]
        with self.store.txn():
            topics = {r["id"] for r in self.store.all("SELECT id FROM topics WHERE project_id = ?", (project_id,))}
            # 이 프로젝트에 맡긴 일은 위임 행도 함께 지워진다. 기다리던 다른 프로젝트의 원래 주제들(위임 행이 지워지기 전에)
            waiting = dict.fromkeys(
                d.origin_topic_id for d in (self.head.mem.delegations_open() if self.head is not None else ())
                if d.target_topic_id in topics and d.origin_topic_id not in topics)
            # 주제들과 짝인 개발 작업을 푼다(주제 행이 지워지기 전에). 팀장 대화만 이 프로젝트에 있던 짝의 헤드 주제를 돌려받는다
            unlinked = JobService.unlink_head_project(self.store.conn, project_id)
            topic_title.clear_project(self.store, project_id)  # 주제들의 제목 대기 표시(주제 행이 지워지기 전에)
            self.engine.forget_rotated(project_id=project_id)  # 세션을 바꾼 횟수(세션 행이 지워지기 전에)
            prefix = _start_key(project_id, "")
            self.store.run("DELETE FROM meta WHERE substr(key, 1, ?) = ?", (len(prefix), prefix))  # 시작 멱등 기록
            mem = self.head.mem if self.head is not None else MemoryStore(self.store)
            mem.out_zone(topic_ids=topics, unmanaged=unmanaged_profiles(mem))
            mem.delete_topic_metadata(topics)
            for row in self.store.all("SELECT id FROM topics WHERE project_id = ? AND secret = 1", (project_id,)):
                self.bus.forget_topic(row["id"])  # 시크릿 대화의 글은 이벤트 기록에도 남기지 않는다
            # 외래 키 연쇄 삭제. 여기서 Hermes 세션은 지우지 않는다(시크릿 대화의 세션은 장부 `secret_sessions`를 보고 따로 지운다)
            Book(self.store).detach_project(project_id)
            self.store.run("DELETE FROM projects WHERE id = ?", (project_id,))
        for head_topic_id in unlinked or ():
            dev_announce.emit_dev(self.bus, self.views, head_topic_id)  # 남는 헤드 주제의 `dev_link`가 사라졌다
        for origin_topic_id in waiting:
            self.announcer.topic(origin_topic_id)  # 남는 원래 주제의 `waiting_on`에서 이 프로젝트에 맡긴 일이 빠졌다
        attachments_mod.remove_files(self.store, files)
        return {"id": project_id, "deleted": True}

    async def add_members(self, project_id: str, body: Any) -> dict[str, Any]:
        row = self._project_row(project_id)
        builtin_space.reject_change(row)
        body = _require_object(body)
        _only_fields(body, {"profiles"})
        profiles = _profile_list(body, "profiles", minimum=1, maximum=MEMBERS_ADD_MAX)
        infos = await self._resolve_members(profiles)
        now = self.store.now_ts()
        with self.store.txn():
            for profile in profiles:
                self._insert_member(project_id, profile, infos[profile], now)
            self.store.run("UPDATE projects SET updated_at = ? WHERE id = ?", (now, project_id))
        if row["workspace_path"]:
            await self._register_workspace(row["name"], row["workspace_path"], profiles)
        return self.views.project_by_id(project_id)

    def remove_member(self, project_id: str, profile: str) -> dict[str, Any]:
        row = self._project_row(project_id)
        builtin_space.reject_change(row)
        if profile in routing.project_members(self.store, project_id):
            active, pending = self._busy_counts(project_id, profile)
            if active or pending:
                raise errors.ApiError(
                    409, "member_busy", "이 직원에게 대기 중이거나 실행 중인 전달·허락·질문이 있습니다.", {"profile": profile}
                )
            with self.store.txn():
                self.store.run("DELETE FROM project_members WHERE project_id = ? AND profile = ?", (project_id, profile))
                closed = choice_cards.expire_member(self.store, project_id, profile)
                if row["lead_profile"] == profile:
                    self.store.run("UPDATE projects SET lead_profile = NULL WHERE id = ?", (project_id,))  # 대체하지 않는다
                channel = json.loads(row["customer_channel"]) if row["customer_channel"] else None
                if channel and channel.get("profile") == profile:  # 연결 직원을 해제하면 고객 채널도 비게 된다(만든 주제는 그대로)
                    self._disconnect_customer_cards(project_id, channel)
                    self.store.run(
                        "UPDATE projects SET customer_channel = NULL, customer_connected_at = NULL WHERE id = ?", (project_id,))
                self.store.run("UPDATE projects SET updated_at = ? WHERE id = ?", (self.store.now_ts(), project_id))
            for changed in closed:
                dev_announce.emit_dev(self.bus, self.views, changed)
        return self.views.project_by_id(project_id)

    def set_lead(self, project_id: str, body: Any) -> dict[str, Any]:
        builtin_space.reject_change(self._project_row(project_id))
        body = _require_object(body)
        _only_fields(body, {"profile"})
        profile = body.get("profile")
        if not isinstance(profile, str) or not profile:
            raise errors.invalid_request("profile은 프로필 이름 문자열이어야 합니다.", "profile")
        self._require_member(project_id, profile, "담당으로 지정한 직원이 이 프로젝트의 멤버가 아닙니다.")
        self.store.run("UPDATE projects SET lead_profile = ?, updated_at = ? WHERE id = ?", (profile, self.store.now_ts(), project_id))
        return self.views.project_by_id(project_id)

    def clear_lead(self, project_id: str) -> dict[str, Any]:
        builtin_space.reject_change(self._project_row(project_id))
        self.store.run("UPDATE projects SET lead_profile = NULL, updated_at = ? WHERE id = ?", (self.store.now_ts(), project_id))
        return self.views.project_by_id(project_id)

    # -- 고객 채널(10단계) -------------------------------------------------------------------------------------------
    def _disconnect_customer_cards(self, project_id: str, previous: dict, retained: tuple[str, ...] = ()) -> None:
        removed = set(previous["sources"]).difference(retained)
        if removed:
            disconnect_cards(self.store, project_id, previous["profile"], removed)
            if self.customers is not None:
                self.customers.invalidate_read(project_id)

    def put_customer_channel(self, project_id: str, body: Any) -> dict[str, Any]:
        """`PUT /projects/{id}/customer-channel`. 검사 순서: 없는 프로젝트 404 → 본문 형식 400 → `sources` 값 400 → 멤버 422 → 사용 중 409.
        모두 아무것도 저장하기 전에 한다. 멱등(같은 프로젝트에 한해 통째로 바꾼다)."""
        builtin_space.reject_change(self._project_row(project_id))
        body = _require_object(body)
        _only_fields(body, {"profile", "sources"})
        profile = body.get("profile")
        if not isinstance(profile, str) or not profile:
            raise errors.invalid_request("profile은 프로필 이름 문자열이어야 합니다.", "profile")
        sources = body.get("sources")
        if not isinstance(sources, list) or not all(isinstance(v, str) for v in sources):
            raise errors.invalid_request("sources는 문자열의 배열이어야 합니다.", "sources")
        unique = list(dict.fromkeys(sources))  # 겹치면 처음 것만, 순서 유지
        if not unique or any(v not in CUSTOMER_CHANNEL_SOURCES for v in unique):
            raise errors.invalid_value(
                f"고객 채널 출처는 {'·'.join(CUSTOMER_CHANNEL_SOURCES)} 중에서 비어 있지 않게 골라야 합니다.", "sources")
        self._require_member(project_id, profile, "고객 채널로 연결한 직원이 이 프로젝트의 멤버가 아닙니다.")
        for other in self.store.all("SELECT id, customer_channel FROM projects WHERE id <> ? AND customer_channel IS NOT NULL", (project_id,)):
            channel = json.loads(other["customer_channel"])
            if channel.get("profile") == profile:
                raise errors.customer_channel_in_use(profile, other["id"])
        now = self.store.now_ts()
        # 연결 시점(보완 1): 이미 연결돼 있고 프로필이 같으면 값을 유지한다(sources만 바뀌어도). 첫 연결·끊긴 뒤·프로필 변경이면 지금.
        with self.store.txn():
            current = self.store.one("SELECT customer_channel, customer_connected_at FROM projects WHERE id = ?", (project_id,))
            previous = json.loads(current["customer_channel"]) if current["customer_channel"] else None
            keep = previous is not None and previous.get("profile") == profile and current["customer_connected_at"]
            if previous:
                self._disconnect_customer_cards(project_id, previous, tuple(unique) if keep else ())
            self.store.run(
                "UPDATE projects SET customer_channel = ?, customer_connected_at = ?, updated_at = ? WHERE id = ?",
                (json.dumps({"profile": profile, "sources": unique}, ensure_ascii=False),
                 current["customer_connected_at"] if keep else now, now, project_id),
            )
        if self.customers is not None:
            self.customers.kick()  # 다음 주기를 기다리지 않고 바로 찾기 시작한다
        return self.views.project_by_id(project_id)

    def clear_customer_channel(self, project_id: str) -> dict[str, Any]:
        """`DELETE /projects/{id}/customer-channel`(멱등). 만든 주제·가져온 메시지는 그대로 둔다."""
        row = self._project_row(project_id)
        builtin_space.reject_change(row)
        if row["customer_channel"]:
            with self.store.txn():
                self.store.run(
                    "UPDATE projects SET customer_channel = NULL, customer_connected_at = NULL, updated_at = ? WHERE id = ?",
                    (self.store.now_ts(), project_id))
                self._disconnect_customer_cards(project_id, json.loads(row["customer_channel"]))
        return self.views.project_by_id(project_id)

    # -- 주제 -------------------------------------------------------------------------------------------------------
    def _active_topics(self, rows: list[sqlite3.Row], state_of: Callable[[sqlite3.Row], str],
                       waiting: dict[str, list[dict[str, Any]]]) -> set[str]:
        """개발 작업과 짝이거나 위임을 기다리면 주제 상태가 DEPARTED여도 active다."""
        developing = self._developing_topics()
        return {r["id"] for r in rows
                if state_of(r) in ACTIVE_TOPIC_STATUSES or r["id"] in developing or r["id"] in waiting}

    def list_topics(self, project_id: str, query: dict[str, str]) -> dict[str, Any]:
        project = self._project_row(project_id)
        limit = pages.parse_limit(query.get("limit"), TOPICS_LIMIT_DEFAULT, TOPICS_LIMIT_MAX)
        flt = query.get("filter", "all")
        if flt not in ("all", "active", "done"):
            raise errors.invalid_request("filter는 all, active, done 중 하나여야 합니다.", "filter")
        archived_raw = query.get("include_archived", "false")
        if archived_raw not in ("true", "false"):
            raise errors.invalid_request("include_archived는 true 또는 false여야 합니다.", "include_archived")
        include_archived = archived_raw == "true"
        states = status.topic_status_map(self.store, project_id)
        rows = self.store.all("SELECT * FROM topics WHERE project_id = ? ORDER BY flight_no DESC", (project_id,))
        waiting = self.views.waiting_on([r["id"] for r in rows])
        active = self._active_topics(rows, lambda r: states[r["id"]], waiting)
        live = [r for r in rows if not r["archived"]]
        counts = {
            "all": len(live),
            "active": sum(1 for r in live if r["id"] in active),
            "done": sum(1 for r in live if states[r["id"]] == "DEPARTED" and r["id"] not in active),
        }
        selected = [
            r for r in rows
            if (include_archived or not r["archived"])
            and (flt == "all" or (flt == "active") == (r["id"] in active))
        ]
        groups = topic_groups.memberships(self.store, [r["id"] for r in selected])
        scope = pages.CursorScope("topics", project_id, f"{flt}:{archived_raw}")
        result = pages.build_page(
            self.store,
            pages.ListSource(selected, lambda r: r["flight_no"], descending=True),
            scope,
            limit=limit, before=query.get("before"), after=query.get("after"), default_to_end=False,
            render=lambda r: self.views.topic(r, project, states[r["id"]], waiting.get(r["id"], []), groups), now=self._now_epoch(),
        )
        result["counts"] = counts
        return result

    def recent_topics(self, query: dict[str, str]) -> dict[str, Any]:
        """최근 대화(계약 6절 `GET /recent-topics`). priority를 요청한 목록만 고정·진행 중·새 글을 먼저 준다."""
        limit = pages.parse_limit(query.get("limit"), TOPICS_LIMIT_DEFAULT, TOPICS_LIMIT_MAX)
        priority_raw = query.get("priority", "false")
        if priority_raw not in ("true", "false"):
            raise errors.invalid_request("priority는 true 또는 false여야 합니다.", "priority")
        priority = priority_raw == "true"
        q = unicodedata.normalize("NFC", query.get("q", "").strip())
        if len(q) > RECENT_QUERY_MAX_CHARS:
            raise errors.invalid_request(f"q는 {RECENT_QUERY_MAX_CHARS}자 이하여야 합니다.", "q")
        needle = _search_form(q)
        project_id = query.get("project_id")
        if project_id is None:
            where, param = "project_id IN (SELECT id FROM projects WHERE kind <> ?)", FINANCE_PROJECT_KIND
        elif self._project_row(project_id)["kind"] == FINANCE_PROJECT_KIND and not priority:
            raise errors.invalid_request("내장 금융 공간의 주제는 이 목록에 없습니다.", "project_id")
        else:
            where, param = "project_id = ?", project_id
        rows = self.store.all(
            f"SELECT * FROM topics WHERE archived = 0 AND {where} "
            "ORDER BY COALESCE(last_message_at, created_at) DESC, seq DESC", (param,))
        states: dict[str, dict[str, str]] = {}  # 프로젝트별 주제 상태. 고객 주제를 만났거나 내보낼 줄이 있는 프로젝트만 읽는다

        def state_of(row: Any) -> str:
            pid = row["project_id"]
            if pid not in states:
                states[pid] = status.topic_status_map(self.store, pid)
            return states[pid][row["id"]]

        waiting_customers_only = project_id is None and not needle
        picked: list[Any] = []
        for row in rows:
            if needle and needle not in _search_form(row["title"]) and needle not in _search_form(topic_flight_code(row)):
                continue
            if (waiting_customers_only and not (priority and row["pin_order"] is not None)
                    and _from_customer(row) and state_of(row) not in ("HOLDING", "PAGING")):
                continue
            picked.append(row)
            if not priority and len(picked) > limit:
                break
        waiting = self.views.waiting_on([r["id"] for r in (picked if priority else picked[:limit])])
        if priority and picked:
            active = self._active_topics(picked, state_of, waiting)
            unread = {item["topic_id"] for item in self.unread_topics()["items"]}
            hot = active | unread

            def seat(row: Any) -> tuple[int, int]:  # 진행 중·새 글 → 고정한 순서 → 나머지. SQL에서 정한 최근순은 같은 자리 안에서 유지된다
                if row["id"] in hot:
                    return 0, 0
                return (2, 0) if row["pin_order"] is None else (1, row["pin_order"])

            picked.sort(key=seat)
            room = limit - sum(r["pin_order"] is not None for r in picked)  # 고정한 주제는 limit을 넘겨서도 모두 준다
            shown = []
            for row in picked:
                if row["pin_order"] is None:
                    room -= 1
                    if room < 0:
                        continue
                shown.append(row)
        else:
            shown = picked[:limit]
        projects = {pid: self._project_row(pid) for pid in {r["project_id"] for r in shown}}
        groups = topic_groups.memberships(self.store, [r["id"] for r in shown])
        return {
            "items": [self.views.topic(r, projects[r["project_id"]], state_of(r), waiting.get(r["id"], []), groups) for r in shown],
            "truncated": len(shown) < len(picked),
        }

    def unread_topics(self) -> dict[str, Any]:
        """새 글이 있는 주제들(계약 6절 `GET /unread-topics`). 읽기만 한다."""
        return {"items": reads.unread_topics(self.store, self.views.sms_cards_of)}

    def mark_topic_read(self, topic_id: str, body: Any) -> dict[str, Any]:
        """화면에서 읽은 자리를 적는다(계약 6절 `POST /topics/{topic_id}/read`). 이벤트는 내지 않는다."""
        self._topic_row(topic_id)
        body = _require_object(body)
        _only_fields(body, {"seq"})
        seq = body.get("seq")
        if not isinstance(seq, int) or isinstance(seq, bool) or seq < 1:
            raise errors.invalid_request("seq는 1 이상의 정수여야 합니다.", "seq")
        return {"topic_id": topic_id, "seq": reads.mark_read(self.store, topic_id, seq)}

    def _developing_topics(self) -> set[str]:
        """반영 전인 개발 작업과 짝인 헤드 주제들. 읽기 실패는 짝 없음으로 본다(`Views._dev_link`와 같다)."""
        try:
            return set(JobService.head_live(self.store.conn))
        except Exception:  # 짝은 덧붙임이다. 실패해도 목록은 주제 자신의 상태로 낸다
            return set()

    def create_topic(self, project_id: str, body: Any) -> dict[str, Any]:
        project = self._project_row(project_id)
        body = _require_object(body)
        _only_fields(body, {"title"})
        title = _text_field(body, "title", TOPIC_TITLE_MAX_CHARS)
        now = self.store.now_ts()
        topic_id = new_id("topic")
        with self.store.txn():
            self._insert_topic(topic_id, project["id"], title.strip(), now)
        self.announcer.topic(topic_id)  # topic.updated(reason: created, previous_status: null, takeoff: false)
        return self.views.topic_by_id(topic_id)

    def _insert_topic(self, topic_id: str, project_id: str, title: str, now: str, *, secret: bool = False) -> int:
        """다음 편명으로 주제 행을 만들고 프로젝트의 `next_flight_no`를 올린다(부르는 쪽의 트랜잭션 안). 쓴 편명을 돌려준다.
        `secret`을 적는 곳은 여기뿐이다(만든 뒤에는 바뀌지 않는다)."""
        flight_no = int(self.store.scalar("SELECT next_flight_no FROM projects WHERE id = ?", (project_id,)))
        self.store.run("UPDATE projects SET next_flight_no = ?, updated_at = ? WHERE id = ?", (flight_no + 1, now, project_id))
        self.store.run(
            "INSERT INTO topics(id, project_id, flight_no, title, archived, created_at, updated_at, secret) VALUES (?, ?, ?, ?, 0, ?, ?, ?)",
            (topic_id, project_id, flight_no, title, now, now, int(secret)),
        )
        return flight_no

    def _start_record_cutoff(self) -> str:
        return format_ts(self.clock.now() - timedelta(seconds=CLIENT_MESSAGE_TTL_SECONDS))

    def _sweep_start_records(self) -> None:
        """만든 지 24시간(`CLIENT_MESSAGE_TTL_SECONDS`)이 지난 시작 멱등 기록을 지운다. 읽을 수 없는 기록도 지운다."""
        cutoff = self._start_record_cutoff()
        expired: list[str] = []
        for row in self.store.all("SELECT key, value FROM meta WHERE substr(key, 1, ?) = ?", (len(START_KEY_PREFIX), START_KEY_PREFIX)):
            if _live_start_record(row["value"], cutoff) is None:
                expired.append(row["key"])
        if expired:
            with self.store.txn():
                for key in expired:
                    self.store.run("DELETE FROM meta WHERE key = ?", (key,))

    async def start_topic(self, project_id: str, body: Any, *, written_by: str | None = None) -> dict[str, Any]:
        """`POST /projects/{project_id}/topics/start`(계약 6절 **주제와 첫 글 한 번에 만들기**).

        본문 검사 → 프로젝트 확인 → 멱등 조회 → 받는 직원·첨부 검사 → (검사를 모두 통과한 뒤에만) 오래된 첨부 정리 → 파일 쓰기 →
        한 트랜잭션(만료된 시작 기록 정리·편명·주제·직원별 설정·첨부 행·메시지·전달·세션·제목 대기 표시·멱등 기록, 응답 본문도 이 안에서 만든다)
        → 커밋 → 이벤트·전달 실행 예약. 4xx는 커밋 전에만 나고 아무것도 바꾸지 않는다. 어느 단계든 실패하면 이 요청이 쓴 파일을 모두
        지우고 예외를 다시 올린다(DB는 트랜잭션이 되돌린다). 커밋 뒤에는 어떤 경우에도 전달 실행이 예약된다.

        `secret`이 참이면 시크릿 대화다(계약 6절). 제목은 글에서 따지 않고 직원에게 맡기지도 않는다.
        """
        body = _require_object(body)
        _only_fields(body, {"text", "to", "attachments", "client_message_id", "finance_context", "artifact_context", "secret", "settings"})
        secret = body.get("secret", False)
        if not isinstance(secret, bool):
            raise errors.invalid_request("secret은 true 또는 false여야 합니다.", "secret")
        text = _text_field(body, "text", SEND_TEXT_MAX_CHARS)
        to = _profile_list(body, "to") if "to" in body else []
        client_message_id = _client_message_id(body)
        raw_items = body.get("attachments")
        if raw_items is None:
            raw_items = []
        if not isinstance(raw_items, list) or not all(isinstance(item, dict) for item in raw_items):
            raise errors.invalid_request("attachments는 {name, mime, data_base64} 객체의 배열이어야 합니다.", "attachments")
        if secret and raw_items:
            raise _secret_attachments()
        fields = []
        for item in raw_items:
            _only_fields(item, {"name", "mime", "data_base64"})
            fields.append(_attachment_fields(item))
        raw_settings = body.get("settings", {})
        if not isinstance(raw_settings, dict):
            raise errors.invalid_request("settings는 직원별 설정 객체여야 합니다.", "settings")
        # 프로젝트 확인을 멱등 조회보다 먼저 한다: 없는 프로젝트는 키 모양과 무관하게 404다(만든 프로젝트 id에는 `:`가 없다, ids.py).
        project = self._project_row(project_id)
        finance = project["kind"] == FINANCE_PROJECT_KIND
        if secret and finance:
            raise errors.invalid_request("금융 공간에서는 시크릿 대화를 할 수 없습니다.", "secret")
        finance_context = finance_guide.parse(body, finance_project=finance)
        artifact_context = artifact_guide.parse_context(self.artifacts, body, topic_id=None, excluded=finance or secret)

        def previous_response() -> dict[str, Any] | None:
            # 멱등 조회: 24시간 안의 기록이 있으면 처음 응답 그대로(이벤트 없음). 만료된 기록은 없는 것으로 취급한다(지우기는 쓰기 단계에서).
            if client_message_id is not None:
                saved = self.store.scalar("SELECT value FROM meta WHERE key = ?", (_start_key(project_id, client_message_id),))
                record = _live_start_record(saved, self._start_record_cutoff())
                if record is not None:
                    if record.get("deleted") is True:
                        raise errors.ApiError(409, "topic_deleted", "이 요청으로 만든 주제가 삭제되었습니다.")
                    return record["response"]
            return None

        def resolve(project) -> tuple[list[str], str]:
            recipients, rule = routing.resolve_recipients(self.store, {"id": None}, project, to)  # 새 주제: 멘션 또는 담당
            if artifact_context is not None and len(recipients) != 1:
                raise errors.invalid_request("아티팩트는 직원 한 명에게만 부탁할 수 있습니다.", "to")
            if any(profile not in recipients for profile in raw_settings):
                raise errors.invalid_value("첫 글을 받는 직원의 설정만 지정할 수 있습니다.", "settings")
            return recipients, rule

        previous = previous_response()
        if previous is not None:
            return previous
        recipients, rule = resolve(project)
        updates = {}
        for profile, values in raw_settings.items():
            update = settings_mod.parse_update(values)
            for field, value in update.items():
                if value is None:
                    raise errors.invalid_value("새 주제 설정에는 null을 지정할 수 없습니다.", field)
            updates[profile] = update
        models = {profile: update["model"] for profile, update in updates.items() if "model" in update}
        if models:
            for profile, model in models.items():
                await self._check_settings_model(profile, model, secret)
            # 모델 조회 중 같은 키가 처리되거나 담당이 바뀔 수 있다.
            project = self._project_row(project_id)
            previous = previous_response()
            if previous is not None:
                return previous
            recipients, rule = resolve(project)
        kinds = [_attachment_kind(mime) for _name, mime, _encoded in fields]
        _check_attachment_counts(kinds)
        decoded = [_decode_attachment(encoded) for _name, _mime, encoded in fields]
        if sum(len(data) for data in decoded) > ATTACHMENT_MAX_BYTES:
            raise errors.attachment_too_large(ATTACHMENT_MAX_BYTES)  # 한 요청의 첨부 전체 크기
        # -- 여기부터 쓰기. 검사는 모두 끝났다. --
        if decoded:
            attachments_mod.sweep(self.store)  # 첨부 올리기와 같은 정리(보관 기간이 지난 첨부). 새 파일을 쓰기 전에 한다.
        written: list[str] = []
        try:
            for data in decoded:
                written.append(attachments_mod.write_file(self.store, data))
            now = self.store.now_ts()
            topic_id = new_id("topic")
            with self.store.txn():
                self._sweep_start_records()  # 만료된 기록만 지운다(같은 키의 만료 기록 자리에 새 기록을 넣을 수 있게). 실패하면 함께 되돌려진다.
                title = secret_mod.TITLE if secret else topic_title.derive_title(text)
                self._insert_topic(topic_id, project["id"], title, now, secret=secret)
                for profile, update in updates.items():
                    settings_mod.save(self.store, topic_id, profile, update)
                for attachment_id, (name, mime, _encoded), data, kind in zip(written, fields, decoded, kinds):
                    attachments_mod.insert_row(self.store, attachment_id, topic_id, name, mime, len(data), kind)
                message_id, delivery_ids = self._insert_user_message(
                    topic_id, project["id"], text, recipients, written, "queue", now, finance_context=finance_context,
                    written_by=written_by)
                if artifact_context is not None:
                    self.artifacts.add_request(message_id, topic_id, artifact_context)
                if not secret:
                    topic_title.mark_pending(self.store, topic_id)
                response = {"topic": self.views.topic_by_id(topic_id), **self._message_response(message_id, delivery_ids, rule)}
                if client_message_id is not None:
                    self.store.run(
                        "INSERT INTO meta(key, value) VALUES (?, ?)",
                        (_start_key(project["id"], client_message_id),
                         json.dumps({"response": response, "created_at": now}, ensure_ascii=False)),
                    )
        except BaseException:
            attachments_mod.remove_files(self.store, written)
            raise
        # -- 커밋 뒤: 여기서 난 오류는 5xx다(만든 것은 그대로 남고, 같은 키의 재전송은 처음 응답을 받는다). --
        try:
            self.announcer.topic(topic_id)  # topic.updated(reason: created, previous_status: null, takeoff: false)
        finally:  # 알림이 실패해도 전달은 반드시 예약한다(같은 키의 재전송은 저장된 응답만 돌려주므로 여기서 놓치면 전달이 영영 queued다)
            # 사용자 message.created → 전달 실행(11.4절 3번부터)
            self.engine.schedule_after_send(message_id, delivery_ids, client_message_id)
        return response

    def get_topic(self, topic_id: str) -> dict[str, Any]:
        return self.views.topic(self._topic_row(topic_id))

    def pin_topic(self, topic_id: str, body: Any) -> dict[str, Any]:
        body = _require_object(body)
        _only_fields(body, {"pinned"})
        pinned = body.get("pinned")
        if not isinstance(pinned, bool):
            raise errors.invalid_request("pinned는 true 또는 false여야 합니다.", "pinned")
        # 동시에 요청해도 한도 검사와 순번 부여가 같은 쓰기 트랜잭션에서 일어난다.
        with self.store.txn():
            row = self._topic_row(topic_id)
            if row["archived"]:
                raise errors.ApiError(409, "topic_archived", "보관된 주제는 고정할 수 없습니다.")
            changed = (row["pin_order"] is not None) != pinned
            order = None
            if changed and pinned:
                count = self.store.scalar("SELECT COUNT(pin_order) FROM topics WHERE project_id = ?", (row["project_id"],))
                if count >= TOPIC_PIN_LIMIT:
                    raise errors.ApiError(409, "topic_pin_limit", f"프로젝트마다 주제를 {TOPIC_PIN_LIMIT}개까지 고정할 수 있습니다.")
                order = self.store.scalar("SELECT MAX(pin_order) FROM topics", default=0) + 1
            if changed:
                self.store.run("UPDATE topics SET pin_order = ?, updated_at = ? WHERE id = ?", (order, self.store.now_ts(), topic_id))
        topic = self.views.topic_by_id(topic_id)
        if changed:
            self.bus.emit("topic.updated", {"topic": topic, "previous_status": topic["status"], "reason": "status", "takeoff": False})
        return topic

    def rename_topic(self, topic_id: str, body: Any) -> dict[str, Any]:
        row = self._topic_row(topic_id)
        body = _require_object(body)
        _only_fields(body, {"title"})
        title = _text_field(body, "title", TOPIC_TITLE_MAX_CHARS).strip()
        if row["archived"]:
            raise errors.ApiError(409, "topic_archived", "보관된 주제는 제목을 바꿀 수 없습니다.")
        now = self.store.now_ts()
        with self.store.txn():  # 제목 쓰기와 제목 대기 표시 지우기는 한 트랜잭션(그 뒤 직원의 표식은 적용되지 않는다, 9.5절)
            self.store.run("UPDATE topics SET title = ?, updated_at = ? WHERE id = ?", (title, now, topic_id))
            topic_title.clear_pending(self.store, topic_id)
        return topic_title.emit_renamed(self.bus, self.views, topic_id)

    def _topic_busy(self, topic_id: str) -> bool:
        return bool(self.store.scalar(
            "SELECT EXISTS(SELECT 1 FROM deliveries WHERE topic_id = ? AND state IN ('queued','running')) "
            "OR EXISTS(SELECT 1 FROM pending WHERE topic_id = ? AND state = 'pending')", (topic_id, topic_id)))

    def _forget_topic_start(self, project_id: str, topic_id: str) -> None:
        prefix = _start_key(project_id, "")
        for row in self.store.all("SELECT key, value FROM meta WHERE substr(key, 1, ?) = ?", (len(prefix), prefix)):
            record = _live_start_record(row["value"], "")
            if record and record.get("response", {}).get("topic", {}).get("id") == topic_id:
                marker = {"deleted": True, "created_at": record["created_at"]}
                self.store.run("UPDATE meta SET value = ? WHERE key = ?", (json.dumps(marker), row["key"]))

    def delete_topic_in_transaction(self, topic_id: str) -> list[str]:
        """공통 삭제 트랜잭션 안에서 주제를 지우고 커밋 뒤 제거할 첨부 ID만 돌려준다."""
        from .head.memory_store import MemoryStore
        from .head.scope import unmanaged_profiles

        row = self._topic_row(topic_id)
        mem = self.head.mem if self.head is not None else MemoryStore(self.store)
        if (self._topic_busy(topic_id) or status.card_waits(self.store, topic_id=topic_id)
                or any(topic_id in (d.origin_topic_id, d.target_topic_id) for d in mem.delegations_open())):
            raise errors.ApiError(409, "topic_busy", "진행 중인 작업이나 응답 대기가 있어 주제를 삭제할 수 없습니다.")
        files = [r["id"] for r in self.store.all("SELECT id FROM attachments WHERE topic_id = ?", (topic_id,))]
        recipients = self.store.all("SELECT DISTINCT recipient_profile FROM deliveries WHERE topic_id = ?", (topic_id,))
        if row["origin_session_id"] is not None:
            mark_deleted_messages(self.store, topic_id, row["origin_session_id"])
        topic_title.clear_pending(self.store, topic_id)
        self.engine.forget_rotated(topic_id=topic_id)
        from .head.continuity import forget
        forget(self.store, topic_id)
        self._forget_topic_start(row["project_id"], topic_id)
        self.bus.forget_topic(topic_id)
        self.store.run("DELETE FROM topic_departures WHERE topic_id = ?", (topic_id,))
        mem.out_zone(topic_ids=[topic_id], unmanaged=unmanaged_profiles(mem))
        mem.delete_topic_metadata([topic_id])
        Book(self.store).detach_topic(topic_id)
        self.store.run("DELETE FROM topics WHERE id = ?", (topic_id,))
        # 마지막 실패·성공이 사라지면 다음 상태 이벤트의 비교 기준도 달라진다.
        for recipient in recipients:
            self.announcer.baseline_agent(row["project_id"], recipient["recipient_profile"])
        return files

    def clear_topic_offers(self, topic_id: str) -> None:
        """삭제 커밋 후에만 설정 변경 확인 대기를 비운다."""
        self.control.discard_topic(topic_id)

    def archive_topic(self, topic_id: str) -> dict[str, Any]:
        row = self._topic_row(topic_id)
        if not row["archived"]:
            if self._topic_busy(topic_id):
                raise errors.ApiError(409, "topic_busy", "대기 중이거나 실행 중인 전달·허락·질문이 있어 보관할 수 없습니다.")
            with self.store.txn():
                self.store.run("UPDATE topics SET archived = 1, pin_order = NULL WHERE id = ?", (topic_id,))
                choice_cards.expire_topic(self.store, topic_id)
            if self.head_settings is not None:
                self.head_settings.topic_archived(topic_id)  # 기다리는 설정 카드를 닫는다(아래 알림이 바뀐 값을 싣는다)
            if self.head_sms is not None:
                self.head_sms.topic_archived(topic_id)
            self.announcer.card_author(topic_id)  # 고객 카드 대기 주제면 작성자가 HOLDING에서 빠진다: agent.status가 먼저(11.4절 7항)
            self.announcer.topic(topic_id)
        return self.views.topic_by_id(topic_id)

    def unarchive_topic(self, topic_id: str) -> dict[str, Any]:
        """보관 해제(멱등). 실제로 바뀔 때만 `topic.updated`(reason `unarchived`)를 낸다."""
        row = self._topic_row(topic_id)
        if row["archived"]:
            self.store.run("UPDATE topics SET archived = 0 WHERE id = ?", (topic_id,))
            self.announcer.card_author(topic_id)
            self.announcer.topic(topic_id)
        return self.views.topic_by_id(topic_id)

    # -- 메시지 -----------------------------------------------------------------------------------------------------
    def list_messages(self, topic_id: str, query: dict[str, str]) -> dict[str, Any]:
        self._topic_row(topic_id)
        limit = pages.parse_limit(query.get("limit"), MESSAGES_LIMIT_DEFAULT, MESSAGES_LIMIT_MAX)
        page = pages.build_page(
            self.store,
            pages.SqlSource(self.store, "messages", "seq", "topic_id = ?", (topic_id,)),
            pages.CursorScope("messages", topic_id),
            limit=limit, before=query.get("before"), after=query.get("after"),
            default_to_end=True, render=self.views.rated_message, now=self._now_epoch(),
        )
        if query.get("include_queue") == "1" and not query.get("before") and not query.get("after"):
            rows = self.store.all(
                "SELECT * FROM deliveries WHERE topic_id=? AND state IN ('queued','running') "
                "AND (steer_of IS NULL OR state='queued') AND follow_up_of IS NULL AND head_relay IS NULL AND head_wake IS NULL "
                "AND choice_card_id IS NULL ORDER BY state='running' DESC, seq", (topic_id,))
            page["delivery_queue"] = [self.views.delivery(row) for row in rows]
        return page

    def _check_customer_button(self, topic_id: str, card_id: str, text: str, recipients: list[str]) -> None:
        # 판정과 사용자 글 저장은 같은 트랜잭션이다.
        if not valid_button(self.store, topic_id, card_id, text, recipients):
            raise errors.invalid_request("현재 고객 카드와 담당자를 다시 확인하세요.", "customer_card_id")

    def _attachment_rows(self, topic_id: str, ids: list[str]) -> list[Any]:
        """전송에 쓸 첨부 행들. 없는 id·다른 주제의 첨부는 404, 이미지 10개·전체 20개 초과는 400(둘 다 아무것도 저장하기 전)."""
        rows = []
        for attachment_id in ids:
            row = self.store.one("SELECT * FROM attachments WHERE id = ? AND topic_id = ?", (attachment_id, topic_id))
            if row is None or attachments_mod.belongs_to_reply(self.store, topic_id, attachment_id):
                raise errors.attachment_not_found(attachment_id)
            rows.append(row)
        _check_attachment_counts([r["kind"] for r in rows])
        return rows

    def send_message(self, topic_id: str, body: Any, *, device_channel: str | None = None,
                     device_workspace: str | None = None, written_by: str | None = None,
                     direct_input: bool = False) -> dict[str, Any]:
        topic = self._topic_row(topic_id)
        project = self._project_row(topic["project_id"])
        body = _require_object(body)
        _only_fields(body, {"text", "to", "client_message_id", "attachments", "mode", "finance_context", "voice", "artifact_context",
                            "customer_card_id"})
        card_id = body.get("customer_card_id")
        if "customer_card_id" in body and (
                not isinstance(card_id, str) or not card_id or written_by != "user"
                or body.get("mode", "queue") != "queue" or body.get("attachments")
                or any(body.get(k) is not None for k in ("finance_context", "voice", "artifact_context"))):
            raise errors.invalid_request("고객 카드 요청을 확인하세요.", "customer_card_id")
        finance_context = finance_guide.parse(body, finance_project=project["kind"] == FINANCE_PROJECT_KIND)
        voice = voice_guide.parse(body, head_project=project["kind"] == HEAD_PROJECT_KIND)
        if voice is not None and body.get("artifact_context") is not None:  # 아티팩트 조회보다 먼저: 없는 아티팩트여도 404가 아니라 400이다
            raise errors.invalid_request("artifact_context는 voice와 함께 쓸 수 없습니다.", "voice")
        if voice is not None and topic["secret"]:
            raise errors.invalid_request("시크릿 대화에서는 음성으로 말할 수 없습니다.", "voice")
        text = _text_field(body, "text", SEND_TEXT_MAX_CHARS)
        to = _profile_list(body, "to") if "to" in body else []
        client_message_id = _client_message_id(body)
        mode = body.get("mode")
        if mode is None:
            mode = "queue"
        if mode not in ("queue", "steer"):
            raise errors.invalid_request("mode는 queue 또는 steer여야 합니다.", "mode")
        attachment_ids = body.get("attachments")
        if attachment_ids is None:
            attachment_ids = []
        if not isinstance(attachment_ids, list) or not all(isinstance(a, str) and a for a in attachment_ids):
            raise errors.invalid_request("attachments는 첨부 id 문자열의 배열이어야 합니다.", "attachments")
        if attachment_ids and topic["secret"]:
            raise _secret_attachments()
        attachment_ids = list(dict.fromkeys(attachment_ids))
        now = self.store.now_ts()
        cutoff = format_ts(self.clock.now() - timedelta(seconds=CLIENT_MESSAGE_TTL_SECONDS))
        self.store.run("DELETE FROM client_messages WHERE created_at <= ?", (cutoff,))  # 24시간이 지난 멱등 키는 새 요청으로 취급
        if client_message_id is not None:
            saved = self.store.one(
                "SELECT response, customer_card_id FROM client_messages WHERE topic_id = ? AND client_message_id = ?", (topic_id, client_message_id)
            )
            if saved is not None:
                if saved["customer_card_id"] != card_id:
                    raise errors.invalid_request("처음 요청한 고객 카드와 다릅니다.", "customer_card_id")
                if card_id:
                    receipt = json.loads(saved["response"])["message"]
                    if receipt["text"] != text or (to and receipt["recipients"] != to):
                        raise errors.invalid_request("처음 요청한 고객 카드 선택과 다릅니다.", "customer_card_id")
                return json.loads(saved["response"])  # 처음 응답 그대로. 아무것도 새로 만들지 않고 이벤트도 내지 않는다.
        if topic["archived"]:
            raise errors.ApiError(409, "topic_archived", "보관된 주제에는 메시지를 보낼 수 없습니다.")
        head = self.head.scope.head() if voice is not None and self.head is not None else ""
        if voice is not None and (not head or to not in ([], [head])):  # 멤버 검사보다 먼저: 다른 직원이면 400이다(계약 6절)
            raise voice_guide.wrong_target()
        artifact_context = artifact_guide.parse_context(
            self.artifacts, body, topic_id=topic_id,
            excluded=bool(topic["secret"]) or format_guide._customer_topic(self.store, topic_id) or project["kind"] == FINANCE_PROJECT_KIND)
        if artifact_context is not None:  # 고치기는 그 아티팩트를 만든 직원 한 명에게만, 새 전달로 간다(계약 6절 **고치기 맥락**)
            if mode != "queue":
                raise errors.invalid_request("artifact_context는 mode: steer와 함께 쓸 수 없습니다.", "mode")
            owner = self.artifacts.row(artifact_context.artifact_id)["profile"]
            if to not in ([], [owner]):
                raise errors.invalid_request("이 아티팩트를 만든 직원에게만 고치기를 부탁할 수 있습니다.", "to")
            to = [owner]
        self._attachment_rows(topic_id, attachment_ids)
        recipients, rule = routing.resolve_recipients(self.store, topic, project, to)  # 실패하면 아무것도 저장하지 않는다
        if voice is not None and recipients != [head]:
            raise voice_guide.wrong_target()
        from .head import continuity
        direct_move = (direct_input and written_by == "user" and project["kind"] == HEAD_PROJECT_KIND
                       and not topic["secret"] and not attachment_ids and not voice and not artifact_context and continuity.command(text)
                       and not self._topic_busy(topic_id))
        with self.store.txn():  # 사용자 메시지 한 줄 + 수신자마다 전달 한 줄 + (주제, 직원) 세션 행: 한 트랜잭션
            if card_id:
                self._check_customer_button(topic_id, card_id, text, recipients)
            message_id, delivery_ids = self._insert_user_message(
                topic_id, project["id"], text, recipients, attachment_ids, mode, now, finance_context=finance_context, voice=voice,
                written_by=written_by)
            if card_id:
                self.store.run("UPDATE messages SET customer_card_id=? WHERE id=?", (card_id, message_id))
            if artifact_context is not None:
                self.artifacts.add_request(message_id, topic_id, artifact_context)
            response = self._message_response(message_id, delivery_ids, rule)
            if client_message_id is not None:
                self.store.run(
                    "INSERT INTO client_messages(topic_id, client_message_id, response, created_at, customer_card_id) VALUES (?, ?, ?, ?, ?)",
                    (topic_id, client_message_id, json.dumps(response, ensure_ascii=False), now, card_id),
                )
        if direct_move:
            self.live_moves.add(message_id)
        if device_channel and written_by == "user":
            # 거래가 성공한 새 글만 처리한다. 끼워 넣기는 접수 결과가 나오기 전까지 예약만 한다.
            for row in self.store.all(
                "SELECT id, seq, recipient_profile, steer_of FROM deliveries WHERE message_id = ?", (message_id,),
            ):
                if row["steer_of"]:
                    self.engine.devices.reserve_steer(row["id"], row["steer_of"], topic_id, row["recipient_profile"],
                                                      device_channel, device_workspace, seq=row["seq"])
                else:
                    self.engine.devices.bind(row["id"], topic_id, row["recipient_profile"], device_channel, device_workspace)
        self.engine.schedule_after_send(message_id, delivery_ids, client_message_id)  # 이벤트와 전달 실행은 응답 직후
        return response

    def _insert_user_message(
        self, topic_id: str, project_id: str, text: str, recipients: list[str], attachment_ids: list[str], mode: str, now: str,
        *, finance_context: str | None = None, head_route: str | None = None, head_brief: str | None = None,
        voice: str | None = None, written_by: str | None = None,
    ) -> tuple[str, list[str]]:
        """사용자 메시지 한 줄 + 수신자마다 (주제, 직원) 세션 행과 전달 한 줄을 만든다(부르는 쪽의 트랜잭션 안, 메시지 전송·주제 시작 공통).
        `finance_context`는 검사를 마친 금융 화면 맥락(JSON 문자열)이며 전달의 맥락으로만 쓰인다(리소스에는 나타나지 않는다).
        `head_route`(JSON)·`head_brief`는 헤드가 연결한 글에만 있다: 앞은 리소스의 `route`, 뒤는 전달에만 붙는 브리핑이다.
        `voice`는 검사를 마친 음성 표시(JSON)다: 리소스에는 `route`만 나타나고 `context`는 전달의 맥락으로만 쓰인다.
        `written_by`는 글을 실제로 쓴 이(`user`·`head`·`system`, 모르면 None, 계약 10절)다. 여기서만 적고 리소스에는 내지 않는다.
        (메시지 id, 전달 id들)을 돌려준다."""
        message_id = new_id("message")
        delivery_ids: list[str] = []
        seq = int(self.store.scalar("SELECT COALESCE(MAX(seq), 0) + 1 FROM messages WHERE topic_id = ?", (topic_id,)))
        self.store.run(
            "INSERT INTO messages(id, topic_id, seq, author_kind, text, state, recipients, created_at, completed_at, attachment_ids, "
            "finance_context, head_route, head_brief, voice, written_by) "
            "VALUES (?, ?, ?, 'user', ?, 'completed', ?, ?, ?, ?, ?, ?, ?, ?, ?)",
            (message_id, topic_id, seq, text, json.dumps(recipients), now, now, json.dumps(attachment_ids) if attachment_ids else None,
             finance_context, head_route, head_brief, voice, written_by),
        )
        steer = mode == "steer" and not secret_mod.is_secret(self.store, topic_id)  # Hermes는 끼워 넣은 글의 원문을 로그에 적는다
        for profile in recipients:
            self.store.run(
                "INSERT OR IGNORE INTO topic_sessions(id, topic_id, profile, created_at) VALUES (?, ?, ?, ?)",
                (new_id("topic_session"), topic_id, profile, now),
            )
            session = self.store.one("SELECT id FROM topic_sessions WHERE topic_id = ? AND profile = ?", (topic_id, profile))
            delivery_id = new_id("delivery")
            delivery_ids.append(delivery_id)
            # 진행 중인 답이 있으면 그 답에 끼워 넣는다(수신자마다 따로 판단). 실행 중인 차례에 답이 아직 없으면 대기열로 간다
            running = self.store.executing_turn(session["id"]) if steer else None
            if (running and written_by == "user" and not attachment_ids
                    and self._is_control(topic_id, profile, text, recipients)):
                running = None
            if running is not None and running.reply_message_id is not None:
                self.store.run(  # `started_at`은 비워 둔다. Hermes에 보내기 직전에 엔진이 적는다(`Engine._run_steer`)
                    "INSERT INTO deliveries(id, message_id, topic_id, project_id, recipient_profile, topic_session, state, "
                    "reply_message_id, steer_of, created_at) VALUES (?, ?, ?, ?, ?, ?, 'running', ?, ?, ?)",
                    (delivery_id, message_id, topic_id, project_id, profile, session["id"],
                     running.reply_message_id, running.id, now),
                )
            else:
                self.store.run(
                    "INSERT INTO deliveries(id, message_id, topic_id, project_id, recipient_profile, topic_session, state, created_at) "
                    "VALUES (?, ?, ?, ?, ?, ?, 'queued', ?)",
                    (delivery_id, message_id, topic_id, project_id, profile, session["id"], now),
                )
        # 일반 글은 접수가 확정되고 새 본문이 나올 때 엔진이 나눈다. 고객·음성은 기존 순서를 따른다.
        if written_by == "user" and not voice and not head_route and not format_guide._customer_topic(self.store, topic_id):
            self.store.run("UPDATE topics SET last_message_at = ? WHERE id = ?", (now, topic_id))
            return message_id, delivery_ids
        for reply in self.store.all(
            "SELECT id FROM messages WHERE state = 'streaming' AND id IN "
            "(SELECT reply_message_id FROM deliveries WHERE message_id = ? AND steer_of IS NOT NULL) ORDER BY seq", (message_id,),
        ):
            self.store.run(
                "UPDATE messages SET seq = (SELECT MAX(seq) + 1 FROM messages WHERE topic_id = ?) WHERE id = ?", (topic_id, reply["id"]))
        self.store.run("UPDATE topics SET last_message_at = ? WHERE id = ?", (now, topic_id))
        return message_id, delivery_ids

    def _message_response(self, message_id: str, delivery_ids: list[str], rule: str) -> dict[str, Any]:
        """전송·주제 시작의 응답. `moved`는 옮긴 답이 있을 때만 있다."""
        response = {
            "message": self.views.message_by_id(message_id),
            "deliveries": [self.views.delivery_by_id(d) for d in delivery_ids],
            "recipient_rule": rule,
        }
        moved = moved_replies(self.store, message_id)
        if moved:
            response["moved"] = moved
        return response

    def _retry_report(self, old: Any) -> dict[str, Any]:
        """보고 전달의 다시 시도(계약 6절 **전달 다시 시도**): 그 전달이 위임의 지금 보고 전달이고 위임이 `reporting`이며 그 전달이
        `failed`일 때만 새 보고 전달로 바꾼다(삽입과 교체는 `HeadDesk.report`의 한 트랜잭션). 아니면 409이고 아무것도 만들지 않는다.
        원래 사용자 글을 보통 전달로 다시 보내는 길은 없다."""
        new_id_ = None
        if self.head is not None and self.head_desk is not None:
            # 건너뛰기 조건(헤드 변경·원래 주제 보관·대상 직원 관리 꺼짐)이면 위임을 닫고 받지 않는다(범위 밖 글이 헤드에게 가지 않게)
            new_id_ = self.head.relay.retry(old["head_relay"], old["id"])
        if new_id_ is None:
            raise errors.delivery_not_retryable(old["id"], old["state"])
        return {
            "message": self.views.message_by_id(old["message_id"]),
            "deliveries": [self.views.delivery_by_id(new_id_)],
            "recipient_rule": "retry",
        }

    def retry_delivery(self, delivery_id: str, body: Any) -> dict[str, Any]:
        """실패한 전달을 같은 사용자 메시지·같은 직원으로 다시 시작한다(새 전달 한 줄, `queued`). 사용자 메시지는 새로 만들지 않는다.
        이미 다시 시도한 전달이 있으면(두 번 누름) 새로 만들지 않고 그것을 돌려준다."""
        if body is not None:
            _only_fields(_require_object(body), set())
        old = self.store.one("SELECT * FROM deliveries WHERE id = ?", (delivery_id,))
        if old is None:
            raise errors.delivery_not_found(delivery_id)
        if old["state"] != "failed":
            raise errors.delivery_not_retryable(delivery_id, old["state"])
        if old["head_wake"]:
            # 깨우기 전달(V7.8)은 사용자가 다시 시도하지 않는다(주제·구성원과 무관하게 409). 플러그인이 실패 뒤 간격이 지나면 스스로 다시 깨운다
            raise errors.delivery_not_retryable(delivery_id, old["state"])
        if (old["follow_up_of"] or old["choice_card_id"]
                or self.store.scalar("SELECT customer_card_id FROM messages WHERE id=?", (old["message_id"],))):
            raise errors.delivery_not_retryable(delivery_id, old["state"])
        topic = self._topic_row(old["topic_id"])
        if topic["archived"]:
            raise errors.ApiError(409, "topic_archived", "보관된 주제의 전달은 다시 시도할 수 없습니다.")
        self._require_member(topic["project_id"], old["recipient_profile"])
        if old["head_relay"]:
            return self._retry_report(old)
        with self.store.txn():
            if old["steer_of"]:
                parent = self.store.one("SELECT * FROM deliveries WHERE id=?", (old["steer_of"],))
                if parent and old["seq"] < parent["seq"] and old["reply_message_id"] == parent["reply_message_id"]:
                    old = parent
            retried = self.store.scalar(
                "SELECT id FROM deliveries WHERE message_id = ? AND recipient_profile = ? AND seq > ? AND state IN ('queued','running','done') "
                "AND follow_up_of IS NULL AND head_relay IS NULL AND head_wake IS NULL ORDER BY seq DESC LIMIT 1",
                (old["message_id"], old["recipient_profile"], old["seq"]))
            new_id_ = retried or new_id("delivery")
            if retried is None:
                for member in [*self.store.batch_before(old["id"]), old]:
                    self.store.run(
                        "INSERT INTO deliveries(id, message_id, topic_id, project_id, recipient_profile, topic_session, state, created_at) "
                        "VALUES (?, ?, ?, ?, ?, ?, 'queued', ?)",
                        (new_id_ if member is old else new_id("delivery"), member["message_id"], old["topic_id"], old["project_id"],
                         old["recipient_profile"], old["topic_session"], self.store.now_ts()),
                    )
        response = {
            "message": self.views.message_by_id(old["message_id"]),
            "deliveries": [self.views.delivery_by_id(new_id_)],
            "recipient_rule": "retry",
        }
        if retried is None:
            self.engine.schedule_retry(new_id_)
        return response

    # -- 첨부·중단 --------------------------------------------------------------------------------------------------
    def upload_attachment(self, topic_id: str, body: Any) -> dict[str, Any]:
        topic = self._topic_row(topic_id)
        body = _require_object(body)
        _only_fields(body, {"name", "mime", "data_base64"})
        if topic["secret"]:
            raise _secret_attachments()
        name, mime, encoded = _attachment_fields(body)
        if topic["archived"]:
            raise errors.ApiError(409, "topic_archived", "보관된 주제에는 첨부를 올릴 수 없습니다.")
        data = _decode_attachment(encoded)
        attachments_mod.sweep(self.store)
        return attachments_mod.save(self.store, topic_id, name, mime, data, _attachment_kind(mime))

    async def read_attachment_image(self, topic_id: str, attachment_id: str) -> dict[str, Any]:
        """`GET /topics/{topic_id}/attachments/{attachment_id}`: 같은 주제의 보관 중인 사진 첨부 바이트(읽기 전용, 보관된 주제도).
        정리(`sweep`)를 부르지 않고 DB·파일·이벤트를 바꾸지 않는다. 바이트·경로·id는 로그에 남기지 않는다."""
        self._topic_row(topic_id)
        row = attachments_mod.find_live(self.store, topic_id, attachment_id)
        if row is None:
            raise errors.attachment_not_found(attachment_id)
        if row["kind"] != "image":
            raise errors.invalid_request("사진이 아닌 첨부는 읽을 수 없습니다.", "attachment_id")
        data = await asyncio.to_thread(attachments_mod.read_bytes, self.store, row["id"], int(row["size"]))
        if data is None:
            raise errors.attachment_not_found(attachment_id)
        return {"id": row["id"], "name": row["name"], "mime": row["mime"], "size": len(data),
                "data_base64": base64.b64encode(data).decode("ascii")}

    async def interrupt(self, topic_id: str, body: Any) -> dict[str, Any]:
        self._topic_row(topic_id)
        body = {} if body is None else _require_object(body)
        _only_fields(body, {"profiles"})
        profiles = body.get("profiles")
        if profiles is not None:
            profiles = _profile_list(body, "profiles")
        try:
            return {"interrupted": await self.engine.interrupt(topic_id, profiles)}
        except HermesUnavailable as exc:
            raise errors.hermes_unavailable(str(exc) or "Hermes 표준 API에 연결할 수 없습니다.") from exc
        except HermesError as exc:
            raise errors.hermes_error(str(exc) or "Hermes가 오류로 응답했습니다.") from exc

    # -- 대기(허락·질문) ---------------------------------------------------------------------------------------------
    def list_pending(self, query: dict[str, str]) -> dict[str, Any]:
        kind = query.get("kind")
        if kind is not None and kind not in ("approval", "question"):
            raise errors.invalid_request("kind는 approval 또는 question이어야 합니다.", "kind")
        where, params = ["state = 'pending'"], []
        for key in ("project_id", "topic_id"):
            if query.get(key):
                where.append(f"{key} = ?")
                params.append(query[key])
        if kind:
            where.append("kind = ?")
            params.append(kind)
        rows = self.store.all(
            f"SELECT * FROM pending WHERE {' AND '.join(where)} ORDER BY created_at, seq LIMIT ?", (*params, PENDING_MAX_ITEMS + 1)
        )
        # 고객 카드 대기·개발 결정 대기 주제(계약 6절 `card_topics`): 허락·질문만 묻는 조회(`kind`)면 비운다
        card_topics = [] if kind else self.views.card_topics(query.get("project_id") or None, query.get("topic_id") or None)
        truncated = len(rows) > PENDING_MAX_ITEMS or len(card_topics) > PENDING_MAX_ITEMS
        items = [self.views.pending(r) for r in rows[:PENDING_MAX_ITEMS]]
        return {"items": items, "count": len(items), "truncated": truncated, "card_topics": card_topics[:PENDING_MAX_ITEMS]}

    def respond_choice(self, topic_id: str, card_id: str, body: Any) -> dict[str, Any]:
        with self.store.txn():
            card, target = choice_cards.claim(self.store, topic_id, card_id, body)
            if target:
                project_id, profile, number = target
                message, deliveries = self._insert_user_message(
                    topic_id, project_id, f"고르기 카드 · {number}번 선택", [profile], [], "queue",
                    card["resolved_at"], written_by="system")
                self.store.run("UPDATE deliveries SET choice_card_id=? WHERE id=?", (card_id, deliveries[0]))
        if target:
            self.engine.schedule_after_send(message, deliveries)
        return {"card": card, "topic": self.views.topic_by_id(topic_id)}

    async def respond_pending(self, pending_id: str, body: Any) -> dict[str, Any]:
        body = _require_object(body)
        row = self.store.one("SELECT * FROM pending WHERE id = ?", (pending_id,))
        if row is None:
            raise errors.pending_not_found(pending_id)
        if row["state"] != "pending":
            raise errors.ApiError(
                409, "already_resolved", "이미 응답된 요청입니다.",
                {"resolved_by": row["resolved_by"], "resolved_at": row["resolved_at"]},
            )
        payload = json.loads(row["payload"])
        from .head.vault_payment import requires_payment_confirmation

        payment = row["kind"] == "approval" and requires_payment_confirmation(payload)
        payment_notice = "결제 승인은 HEJO를 업데이트한 뒤 헤드 대화창에서 진행해 주세요."
        grant: McpRequest | None = None  # `scope: "agent"`일 때 허용할 서버와 도구
        if row["kind"] == "approval":
            _only_fields(body, {"choice", "scope"})
            if "scope" in body:
                grant = agent_grants.offer(self.store, payload, row["topic_id"])
                if body["scope"] != "agent" or body.get("choice") != "allow_always_topic" or grant is None:
                    raise errors.invalid_request("이 요청은 직원 단위로 허용할 수 없습니다.", "scope")
            if payment and body.get("choice") in ("allow_once", "allow_always_topic"):
                raise errors.invalid_request(payment_notice)
            choice = body.get("choice")
            if choice not in ("allow_once", "allow_always_topic", "deny"):
                raise errors.invalid_request("choice는 allow_once, allow_always_topic, deny 중 하나여야 합니다.", "choice")
            if choice not in approval_choices(payload):  # 한 번만 허락하게 한 요청: 아무것도 바꾸지 않고 거절(REQ-HV15-09 AC-02)
                raise errors.invalid_request("이 허락은 Hermes가 한 번만 허락하게 했습니다. allow_once 또는 deny로 답하세요.", "choice")
            resolution: dict[str, Any] = {"choice": choice, **({"scope": "agent"} if grant is not None else {})}
        else:
            _only_fields(body, {"answers"})
            answers = body.get("answers")
            qids = [q["qid"] for q in payload.get("questions", [])]
            if (
                not isinstance(answers, dict)
                or set(answers) != set(qids)
                or not all(v is None or isinstance(v, str) for v in answers.values())
            ):
                raise errors.invalid_request("answers는 모든 qid를 가진 {qid: 문자열 또는 null} 객체여야 합니다.", "answers")
            resolution = {"answers": {qid: answers[qid] for qid in qids}}

        delivery = self.store.one("SELECT * FROM deliveries WHERE id = ?", (row["delivery_id"],))
        session = self.store.one("SELECT * FROM topic_sessions WHERE id = ?", (delivery["topic_session"],))
        ref = SessionRef(profile=row["profile"], hermes_session_id=session["hermes_session_id"])
        now = self.store.now_ts()
        stored = json.dumps(resolution)
        # 먼저 `resolved`로 선점해 같은 요청의 중복 응답을 막고(두 번째는 409), 그다음 Hermes로 전달한다.
        # 조회 이후 결제 제한이 추가됐다면 이전 일반 허락으로 선점하지 않는다.
        claimed = self.store.run(
            "UPDATE pending SET state = 'resolved', resolution = ?, resolved_by = 'user', resolved_at = ? "
            "WHERE id = ? AND state = 'pending' AND payload = ?",
            (stored, now, pending_id, row["payload"]),
        )
        if claimed.rowcount != 1:
            current = self.store.one("SELECT * FROM pending WHERE id = ?", (pending_id,))
            if current is None:
                raise errors.pending_not_found(pending_id)
            if current["state"] == "pending":
                if (current["kind"] == "approval" and resolution.get("choice") != "deny"
                        and requires_payment_confirmation(json.loads(current["payload"]))):
                    raise errors.invalid_request(payment_notice)
                raise errors.invalid_request("요청이 변경되었습니다. 다시 확인해 주세요.")
            raise errors.ApiError(409, "already_resolved", "이미 응답된 요청입니다.",
                                  {"resolved_by": current["resolved_by"], "resolved_at": current["resolved_at"]})
        # 먼저 상태·이벤트를 확정한다: Hermes로 보내는 순간 직원의 턴이 이어질 수 있으므로 `resolved` 이벤트가 그 뒤 이벤트보다 앞서야 한다.
        # 여기부터 `deliver_answer`까지 `await`를 두지 않는다: 그 틈에 일이 멈추면 헤드가 아직 정해지지 않은 결과를 보고받는다.
        with self.store.txn():
            if row["kind"] == "approval":
                if resolution["choice"] in ("allow_once", "allow_always_topic") and delivery["reply_message_id"]:
                    self.store.run("UPDATE messages SET cleared = 1 WHERE id = ?", (delivery["reply_message_id"],))
                key = payload.get("pattern_key") or payload.get("tool_name")
                if grant is not None:  # 주제 허용에는 쓰지 않는다. 취소하면 이 주제에서도 다시 묻는다
                    agent_grants.add(self.store, row["profile"], grant)
                elif resolution["choice"] == "allow_always_topic" and key:
                    self.store.run(
                        "INSERT OR IGNORE INTO topic_grants(topic_id, pattern_key, created_at) VALUES (?, ?, ?)",
                        (row["topic_id"], key, now),
                    )
        self.engine.emit_resolved(pending_id)
        self.announcer.agent(row["project_id"], row["profile"], row["topic_id"])
        self.announcer.topic(row["topic_id"])
        if payment:
            # 직원 화면에서 카드 입력 확인을 거절했다. 헤드 대화창의 같은 카드를 내린다.
            requests = getattr(self, "vault_requests", None)
            if requests is not None:
                requests.staff_denied(pending_id)
        if row["kind"] == "approval" and isinstance(payload.get("hejo_vault"), dict):
            # 이전 판이 만든 HEJO 결제 결정 행이다. Hermes 프롬프트가 없으므로 거절만 기록하고 전달하지 않는다.
            return {"id": pending_id, "kind": row["kind"], "state": "resolved", **resolution,
                    "resolved_by": "user", "resolved_at": now}

        async def send() -> None:
            try:
                if row["kind"] == "approval":
                    if resolution["choice"] == "allow_once" or grant is not None:  # 직원 단위 허용은 Hermes 세션에 남기지 않는다
                        hermes_choice = "once"
                    elif resolution["choice"] == "deny":
                        hermes_choice = "deny"
                    else:  # allow_always_topic: `choices`에 있을 때만 받으므로 Hermes가 `session`을 제공했다(REQ-HV15-09)
                        hermes_choice = "session"
                    await self._hermes(self.runner.respond_approval, ref, row["hermes_request_id"], hermes_choice)
                else:
                    await self._hermes(self.runner.answer_question, ref, row["hermes_request_id"], resolution["answers"])
            except Exception:
                if payment:
                    # 이미 전달된 거절을 다시 열지 않는다.
                    raise
                # Hermes가 응답을 받지 못했다: 대기 항목을 되돌리고 다시 알려(requested 재방출) 사용자가 다시 답하게 한다.
                # 그 사이 전달이 끝났으면(사용자 중단) 다시 열지 않고 닫힌다. 닫는 이벤트는 엔진이 낸다.
                reopened = self.engine.reopen_pending(pending_id, resolution=stored, resolved_at=now, payload=row["payload"])
                if reopened is None:
                    raise
                if reopened:
                    self.bus.emit("approval.requested" if row["kind"] == "approval" else "question.requested",
                                  {"pending": self.views.pending_by_id(pending_id)})
                self.announcer.agent(row["project_id"], row["profile"], row["topic_id"])
                self.announcer.topic(row["topic_id"])
                raise

        await self.engine.deliver_answer(row["delivery_id"], send)
        out: dict[str, Any] = {"id": pending_id, "kind": row["kind"], "state": "resolved"}
        out.update(resolution)
        out.update({"resolved_by": "user", "resolved_at": now})
        return out

    # -- 설정·모델·컨텍스트 ------------------------------------------------------------------------------------------
    def _agent_target(self, topic_id: str, profile: str) -> Any:
        topic = self._topic_row(topic_id)
        self._require_member(topic["project_id"], profile)
        return topic

    def get_settings(self, topic_id: str, profile: str) -> dict[str, Any]:
        topic = self._agent_target(topic_id, profile)
        return settings_mod.view(self.store, topic_id, profile, topic["created_at"])

    async def _check_settings_model(self, profile: str, model: dict[str, str], secret: bool) -> None:
        allowed = {(m.provider, m.id): m for m in await self._hermes(self.runner.list_models, profile)}
        chosen = allowed.get((model["provider"], model["id"]))
        if chosen is None:
            raise errors.invalid_value("model은 /models 목록에 있는 모델이어야 합니다.", "model")
        if chosen.external and secret:
            raise errors.invalid_value("이 모델은 도구 제한을 따르지 않는 외부 실행기로 돌아 시크릿 대화에서 쓸 수 없습니다.", "model")

    async def put_settings(self, topic_id: str, profile: str, body: Any) -> dict[str, Any]:
        topic = self._agent_target(topic_id, profile)
        update = settings_mod.parse_update(body)
        if update.get("model") is not None:
            await self._check_settings_model(profile, update["model"], topic["secret"])
        settings_mod.save(self.store, topic_id, profile, update)
        return settings_mod.view(self.store, topic_id, profile, topic["created_at"])

    async def models(self, query: dict[str, str]) -> dict[str, Any]:
        agent = query.get("agent")
        if not agent:
            raise errors.invalid_request("agent 쿼리가 필요합니다.", "agent")
        if agent not in await self._profiles():
            raise errors.profile_not_found([agent])
        options = await self._hermes(self.runner.list_models, agent)
        current = next(({"provider": m.provider, "id": m.id} for m in options if m.current), None)
        return {
            "agent": agent,
            "current": current,
            "models": [
                {"provider": m.provider, "provider_name": m.provider_name or m.provider, "id": m.id,
                 "label": m.label or m.id, "context_window": m.context_window,
                 "subscription_route": m.subscription_route}
                for m in options
            ],
        }

    async def context(self, topic_id: str, profile: str) -> dict[str, Any]:
        """컨텍스트 사용량. 모르면 해당 값이 `null`이고 오류가 아니다. Hermes 조회 실패도 `null`로 둔다."""
        self._agent_target(topic_id, profile)
        session = self.store.one("SELECT * FROM topic_sessions WHERE topic_id = ? AND profile = ?", (topic_id, profile))
        used = session["context_used"] if session else None
        limit = session["context_limit"] if session else None
        updated_at = session["context_updated_at"] if session else None
        source = "hermes_usage" if (used is not None or limit is not None) else None
        estimated: bool | None = False if source else None
        if limit is None:
            window = await self._model_window(topic_id, profile)
            if window is not None:
                limit = window
                source = source or "model_info"
        # 사용량과 한도가 각각 갱신되면 저장된 비율은 이전 값일 수 있다.
        percent = round(used * 100 / limit) if used is not None and limit else None
        return {
            "topic_id": topic_id, "profile": profile, "used": used, "limit": limit, "percent": percent,
            "estimated": estimated, "source": source, "updated_at": updated_at,
        }

    async def _model_window(self, topic_id: str, profile: str) -> int | None:
        try:
            options = await self._hermes(self.runner.list_models, profile)
        except errors.ApiError:
            return None
        chosen = self.store.one("SELECT model_provider, model_id FROM agent_settings WHERE topic_id = ? AND profile = ?", (topic_id, profile))
        for m in options:
            if chosen and chosen["model_id"] is not None:
                if (m.provider, m.id) == (chosen["model_provider"], chosen["model_id"]):
                    return m.context_window
            elif m.current:
                return m.context_window
        return None

    def _identity(self, info: HermesProfile) -> dict[str, Any]:
        """직원의 표시 이름·역할. 고용 때 정한 값(플러그인 DB)이 Hermes 값보다 앞선다."""
        hired = self.store.one("SELECT display_name, role FROM hired_profiles WHERE name = ?", (info.name,))
        return {
            "display_name": hired["display_name"] if hired else (info.display_name or info.name),
            "role": hired["role"] if hired else info.role,
        }

    async def _known_profile(self, profile: str) -> HermesProfile:
        known = await self._profiles()
        if profile not in known:
            raise errors.profile_not_found([profile])
        return known[profile]

    async def _toolsets(self, profile: str) -> list[Any]:
        """읽기 화면의 툴셋 목록. 툴셋 표면이 이 Hermes에 없으면(선택 표면, 계약 1.1절) 빈 목록이다(다른 항목은 그대로 보인다)."""
        try:
            return await asyncio.to_thread(self.admin.list_toolsets, profile)
        except HermesUnsupported:
            return []
        except HermesUnavailable as exc:
            raise errors.hermes_unavailable(str(exc) or "Hermes 표준 API에 연결할 수 없습니다.") from exc
        except HermesError as exc:
            raise errors.hermes_error(str(exc) or "Hermes가 오류로 응답했습니다.") from exc

    async def agent_info(self, profile: str) -> dict[str, Any]:
        info = await self._known_profile(profile)
        toolsets = await self._toolsets(profile)
        skills = await self._hermes(self.admin.list_skills, profile)
        return {
            "profile": profile,
            **self._identity(info),
            "toolsets": [
                {"name": t.name, "configured": bool(t.configured), "enabled": bool(t.enabled), "description": toolset_guide.describe(t.name)}
                for t in toolsets
            ],
            "skills": [{"name": s.name, "enabled": bool(s.enabled)} for s in skills],
        }

    # -- 직원 설정(7단계 설정 창, SPEC 12절) -------------------------------------------------------------------------------
    async def list_agents(self) -> dict[str, Any]:
        """`GET /agents`: Hermes 프로필 전부(이름·표시 이름·역할·사진 판)."""
        known = await self._profiles()
        return {"items": [
            {"profile": name, **self._identity(info), "avatar_version": await self._avatar_version(name)} for name, info in known.items()
        ]}

    async def _avatar_version(self, profile: str) -> str | None:
        """사진 판정은 직원 목록을 실패시키지 않는다(계약 6절 직원 사진)."""
        try:
            return await self._hermes(self.admin.avatar_version, profile)
        except errors.ApiError:
            return None

    async def agent_avatar(self, profile: str) -> bytes:
        """`GET /agents/{profile}/avatar`: 그 프로필 홈의 `assets/avatar.png` 바이트. 읽기만 하고 바이트·경로는 저장·기록하지 않는다."""
        await self._known_profile(profile)
        data = await self._hermes(self.admin.read_avatar, profile)
        if data is None:
            raise errors.avatar_not_found(profile)
        return data

    async def agent_photo(self, profile: str, method: str, raw: bytearray) -> dict[str, Any]:
        digest, sealed = agent_photo.parse(raw, upload=method == "PUT")
        if profile not in await self._profiles():
            raise errors.ApiError(404, "profile_not_found", "Hermes에 없는 직원입니다.", {"profiles": [profile]})
        key = (profile, digest)
        if method == "POST":
            value = self.store.scalar("SELECT sealed FROM agent_photos WHERE profile = ? AND access_hash = ?", key)
            return {"sealed": base64.b64encode(value).decode("ascii") if value is not None else None}
        if method == "PUT":
            self.store.run(
                "INSERT INTO agent_photos(profile, access_hash, sealed) VALUES (?, ?, ?) "
                "ON CONFLICT(profile, access_hash) DO UPDATE SET sealed = excluded.sealed",
                (*key, sealed),
            )
        elif method == "DELETE":
            self.store.run("DELETE FROM agent_photos WHERE profile = ? AND access_hash = ?", key)
        else:
            raise agent_photo.invalid("body")
        return {"ok": True}

    async def _agent_config_view(self, profile: str) -> dict[str, Any]:
        config = await self._hermes(self.admin.get_agent_config, profile)
        toolsets = await self._toolsets(profile)
        skills = await self._hermes(self.admin.list_skills, profile)
        return {
            "profile": profile,
            "model": {"provider": config.model.provider, "id": config.model.id} if config.model else None,
            "reasoning": config.reasoning,
            "approvals": {"mode": config.approvals_mode, "timeout": config.approvals_timeout,
                          "question_timeout": config.question_timeout},
            "toolsets": [
                {"name": t.name, "enabled": bool(t.enabled), "configured": bool(t.configured), "description": toolset_guide.describe(t.name)}
                for t in toolsets
            ],
            "skills": [{"name": s.name, "enabled": bool(s.enabled)} for s in skills],
            "format_guide": format_guide.effective(self.store, profile),
            "format_guide_set": format_guide.get_for_profile(self.store, profile) is not None,
        }

    async def agent_config(self, profile: str) -> dict[str, Any]:
        await self._known_profile(profile)
        return await self._agent_config_view(profile)

    async def agent_grants(self, profile: str) -> dict[str, Any]:
        await self._known_profile(profile)
        return agent_grants.listing(self.store, profile)

    async def delete_agent_grant(self, profile: str, grant_id: str) -> dict[str, Any]:
        """이미 없는 id도 오류가 아니다. 남은 목록을 돌려준다."""
        await self._known_profile(profile)
        agent_grants.remove(self.store, profile, grant_id)
        return agent_grants.listing(self.store, profile)

    @staticmethod
    def _parse_config_update(body: Any) -> tuple[dict[str, Any], bool]:
        """`PUT /agents/{profile}/config` 본문 검사(아무것도 바꾸기 전에). 모르는 필드·타입 오류는 `400 invalid_request`(`details.field`),
        허용 집합·범위 위반은 `400 invalid_value`(`details.field`: `model`(null)·`approvals.mode`·`approvals.timeout`·
        `approvals.question_timeout`·`reasoning`·`format_guide`).
        `model: null`은 `400 invalid_value`(`details.field`=`model`)다: 프로필의 모델 지정 자체가 기본값이라 되돌릴 대상이 없고, Hermes에
        `model`을 지우라고 보낼 방법도 없다(8단계 B1). `update`에서 `reasoning`의 `None`은 '지워서 기본으로 되돌림'이다(Hermes `PUT /api/config`에
        `agent.reasoning_effort: ""`). 보낼 항목이 없으면 `update`가 비어 있다(오류 아님)."""
        body = {} if body is None else _require_object(body)
        _only_fields(body, {"model", "reasoning", "approvals", "format_guide", "confirm"})
        confirm = body.get("confirm", False)
        if confirm is None:
            confirm = False
        if not isinstance(confirm, bool):
            raise errors.invalid_request("confirm은 true 또는 false여야 합니다.", "confirm")
        update: dict[str, Any] = {}
        if "model" in body:
            model = body["model"]
            if model is None:
                raise errors.invalid_value("model은 null로 지울 수 없습니다. 직원의 모델은 /models 목록의 모델로만 바꿉니다.", "model")
            if (not isinstance(model, dict) or set(model) != {"provider", "id"}
                    or not all(isinstance(model[k], str) and model[k].strip() for k in ("provider", "id"))):
                raise errors.invalid_request("model은 {provider, id} 문자열 객체여야 합니다.", "model")
            update["model"] = (model["provider"].strip(), model["id"].strip())
        if "reasoning" in body:
            value = body["reasoning"]
            if value is not None and not isinstance(value, str):
                raise errors.invalid_request("reasoning은 문자열이거나 null이어야 합니다.", "reasoning")
            if value is not None and value not in AGENT_REASONING_VALUES:
                raise errors.invalid_value(f"reasoning은 {', '.join(AGENT_REASONING_VALUES)} 중 하나이거나 null이어야 합니다.", "reasoning")
            update["reasoning"] = value
        if "approvals" in body:
            approvals = body["approvals"]
            if not isinstance(approvals, dict):
                raise errors.invalid_request("approvals는 {mode?, timeout?, question_timeout?} 객체여야 합니다.", "approvals")
            for key in approvals:
                if key not in ("mode", "timeout", "question_timeout"):
                    raise errors.invalid_request(f"알 수 없는 필드입니다: approvals.{key}", f"approvals.{key}")
            parsed: dict[str, Any] = {}
            if "mode" in approvals:
                if not isinstance(approvals["mode"], str) or approvals["mode"] not in APPROVAL_MODES:
                    raise errors.invalid_value(f"approvals.mode는 {', '.join(APPROVAL_MODES)} 중 하나여야 합니다.", "approvals.mode")
                parsed["mode"] = approvals["mode"]
            for key in ("timeout", "question_timeout"):
                if key not in approvals:
                    continue
                timeout = approvals[key]
                if (not isinstance(timeout, int) or isinstance(timeout, bool)
                        or not APPROVAL_TIMEOUT_MIN <= timeout <= APPROVAL_TIMEOUT_MAX):
                    raise errors.invalid_value(
                        f"approvals.{key}은 {APPROVAL_TIMEOUT_MIN} 이상 {APPROVAL_TIMEOUT_MAX} 이하의 정수여야 합니다.", f"approvals.{key}")
                parsed[key] = timeout
            if parsed:
                update["approvals"] = parsed
        if "format_guide" in body:  # 플러그인 DB에만 둔다(None이면 직원별 값 지우기). Hermes에는 보내지 않는다
            update["format_guide"] = format_guide.parse_for_profile(body["format_guide"])
        return update, confirm

    async def put_agent_config(self, profile: str, body: Any) -> dict[str, Any]:
        """부분 저장. 모델은 Hermes `POST /api/model/set`, 승인·추론은 `PUT /api/config?profile=`로 바꾼 뒤 다시 읽어 돌려준다.
        Hermes가 확인을 요구하면 **그 요청의 아무것도 바꾸지 않고** `409 confirmation_required`(같은 본문 + `confirm: true`로 다시 보내면 적용).
        보낼 항목이 없으면(`{}`·`confirm`뿐) 아무것도 바꾸지 않고 현재 값을 돌려준다."""
        update, confirm = self._parse_config_update(body)
        await self._known_profile(profile)
        patch: dict[str, Any] = {}  # `PUT /api/config`로 보낼 것. `model` 키는 절대 넣지 않는다(모델은 `set_model`만)
        if "model" in update:
            provider, model_id = update["model"]
            current = (await self._hermes(self.admin.get_agent_config, profile)).model
            if current is None or (current.provider, current.id) != (provider, model_id):
                allowed = {(m.provider, m.id) for m in await self._hermes(self.runner.list_models, profile)}
                if (provider, model_id) not in allowed:
                    raise errors.invalid_value("model은 /models 목록에 있는 모델이어야 합니다.", "model")
                # 모델을 먼저: 확인이 필요하면 여기서 409로 멈춰 이 요청의 나머지도 바꾸지 않는다
                await self._hermes(self.admin.set_model, profile, provider, model_id, confirm=confirm)
                saved = (await self._hermes(self.admin.get_agent_config, profile)).model
                if saved is None or (saved.provider, saved.id) != (provider, model_id):
                    raise errors.hermes_error("저장된 모델이 요청과 다릅니다.")
        if "reasoning" in update:
            patch["agent"] = {"reasoning_effort": update["reasoning"]}  # None이면 지우기
        if "approvals" in update:
            approvals = dict(update["approvals"])
            question_timeout = approvals.pop("question_timeout", None)
            if approvals:
                patch["approvals"] = approvals
            if question_timeout is not None:  # 승인 설정이 아니라 Hermes가 질문에 쓰는 키에 적는다
                section, key = (await self._hermes(self.admin.get_agent_config, profile)).question_timeout_key
                patch.setdefault(section, {})[key] = question_timeout
        if patch:
            await self._hermes(self.admin.update_config, profile, patch)
        if "format_guide" in update:  # Hermes 쪽 변경이 다 끝난 뒤에(확인 요구·오류로 멈추면 이것도 바꾸지 않는다)
            format_guide.set_for_profile(self.store, profile, update["format_guide"])
        return await self._agent_config_view(profile)

    @staticmethod
    def _parse_enabled(body: Any) -> bool:
        body = _require_object(body)
        _only_fields(body, {"enabled"})
        enabled = body.get("enabled")
        if not isinstance(enabled, bool):
            raise errors.invalid_request("enabled는 true 또는 false여야 합니다.", "enabled")
        return enabled

    async def put_agent_toolset(self, profile: str, name: str, body: Any) -> dict[str, Any]:
        enabled = self._parse_enabled(body)
        await self._known_profile(profile)
        if name not in {t.name for t in await self._hermes(self.admin.list_toolsets, profile)}:
            raise errors.invalid_value("Hermes에 없는 툴셋입니다.", "name")

        async def write() -> None:
            await self._hermes(self.admin.set_toolset, profile, name, enabled)

        if name == HEAD_TOOLSET and self.head_desk is not None:
            await self.head_desk.put_tool(profile, enabled, write)  # 지금 헤드의 끄기 거절, 헤드 지정과 같은 순서(계약 6절)
        else:
            await write()
        after = next((t for t in await self._hermes(self.admin.list_toolsets, profile) if t.name == name), None)
        if after is None:  # 바꾸는 사이에 사라졌다
            raise errors.hermes_error("바꾼 뒤 툴셋 상태를 읽지 못했습니다.")
        return {
            "name": after.name, "enabled": bool(after.enabled), "configured": bool(after.configured),
            "description": toolset_guide.describe(after.name),
        }

    async def put_agent_skill(self, profile: str, name: str, body: Any) -> dict[str, Any]:
        enabled = self._parse_enabled(body)
        await self._known_profile(profile)
        if name not in {s.name for s in await self._hermes(self.admin.list_skills, profile)}:
            raise errors.invalid_value("Hermes에 없는 스킬입니다.", "name")
        await self._hermes(self.admin.set_skill, profile, name, enabled)
        after = next((s for s in await self._hermes(self.admin.list_skills, profile) if s.name == name), None)
        if after is None:
            raise errors.hermes_error("바꾼 뒤 스킬 상태를 읽지 못했습니다.")
        return {"name": after.name, "enabled": bool(after.enabled)}

    # -- 플러그인 설정(프로젝트 기본 폴더) -------------------------------------------------------------------------------------
    def workspace_settings(self) -> dict[str, Any]:
        return {"workspace_root": workspace_mod.get_root(self.store), "format_guide": format_guide.get(self.store)}

    def put_workspace_settings(self, body: Any) -> dict[str, Any]:
        """`workspace_root`·`format_guide` 가운데 보낸 항목만 저장한다(하나 이상). 검증이 하나라도 실패하면 아무것도 저장·생성하지 않는다."""
        body = _require_object(body)
        _only_fields(body, {"workspace_root", "format_guide"})
        guide = format_guide.parse(body)
        if "workspace_root" not in body and guide is None:
            raise errors.invalid_request("workspace_root 또는 format_guide가 필요합니다.")
        with self.store.txn():
            if "workspace_root" in body:
                workspace_mod.set_root(self.store, body["workspace_root"])  # 검사에 실패하면 아무것도 만들지 않고 예외
            if guide is not None:
                format_guide.set_enabled(self.store, guide)
        return self.workspace_settings()

    async def compress(self, topic_id: str, profile: str, body: Any) -> dict[str, Any]:
        """(주제, 직원) 세션의 대화를 Hermes `session.compress`로 압축하고 컨텍스트 값을 갱신해 돌려준다."""
        topic = self._agent_target(topic_id, profile)
        if body is not None:
            _only_fields(_require_object(body), set())
        session = self.store.one("SELECT * FROM topic_sessions WHERE topic_id = ? AND profile = ?", (topic_id, profile))
        compressed = False
        if session is not None and session["hermes_session_id"] is not None:
            if self.store.one("SELECT 1 FROM deliveries WHERE topic_session = ? AND state = 'running'", (session["id"],)):
                raise errors.agent_busy(profile)
            ref = SessionRef(profile=profile, hermes_session_id=session["hermes_session_id"])
            async with self.engine.session_lock(session["id"]):  # 압축하는 동안 새 전달이 시작되지 않는다
                if topic["secret"]:  # Hermes는 압축할 때의 설정을 읽는다. 지금 설정으로 시크릿 대화를 할 수 없으면 이유를 돌려주고 끝낸다
                    await self._hermes(self.admin.secret_toolsets, profile)
                result = await self._hermes(self.runner.compress, ref)
            if result is not None:
                compressed = True
                self.engine._store_usage(session["id"], result.get("used"), result.get("limit"))
                format_guide.clear_mark(self.store, session["id"])  # 압축 뒤 첫 전달에 서식 안내를 다시 붙인다
                finance_guide.clear_mark(self.store, session["id"])  # 금융 역할 안내도 같다(금융 주제가 아니면 쓰이지 않는 표시)
                artifact_guide.clear_mark(self.store, session["id"])  # 아티팩트 안내도 같다(9.8절)
                if self.head is not None:
                    self.head.reset_session(session["id"])  # 헤드 안내와 목차 전체도 다시 붙인다(9.7절)
        ctx = await self.context(topic_id, profile)
        return {"topic_id": ctx.pop("topic_id"), "profile": ctx.pop("profile"), "compressed": compressed, **ctx}

    # -- 고용 -------------------------------------------------------------------------------------------------------
    async def hire_templates(self) -> dict[str, Any]:
        toolsets = {t.name: t for t in await self._toolsets("default")}
        return {
            "templates": [
                {
                    "id": t.id, "label": t.label, "description": t.description,
                    "toolsets": [{"name": n, "configured": toolset_configured(n, toolsets.get(n))} for n in t.toolsets],
                    "skills": list(t.skills),
                }
                for t in self.templates.values()
            ]
        }

    async def hire(self, body: Any, *, expected_source: str | None = None) -> dict[str, Any]:
        body = _require_object(body)
        _only_fields(body, {"template", "name", "display_name", "project_id"})
        template_id = body.get("template")
        if not isinstance(template_id, str) or not template_id:
            raise errors.invalid_request("template은 문자열이어야 합니다.", "template")
        name = body.get("name")
        if not valid_profile_name(name):
            raise errors.invalid_request("name은 소문자 영숫자로 시작하는 1~64자(영숫자, _, -)여야 합니다.", "name")
        display_name = body.get("display_name")
        if display_name is not None and (not isinstance(display_name, str) or not display_name.strip() or len(display_name) > 60):
            raise errors.invalid_request("display_name은 1~60자 문자열이어야 합니다.", "display_name")
        project_id = body.get("project_id")
        if project_id is not None and (not isinstance(project_id, str) or not project_id):
            raise errors.invalid_request("project_id는 문자열이어야 합니다.", "project_id")
        template = self.templates.get(template_id)
        if template is None:
            raise errors.ApiError(404, "template_not_found", "역할 템플릿을 찾을 수 없습니다.", {"template": template_id})
        if project_id is not None:
            builtin_space.reject_change(self._project_row(project_id))  # 내장 공간의 구성원은 지정 역할만 따른다
        known = await self._profiles(internal=True)
        if name in known:
            raise errors.ApiError(409, "profile_exists", "같은 이름의 Hermes 프로필이 이미 있습니다.", {"name": name})
        if name in _INTERNAL_ROLES:
            raise errors.invalid_request("내부 프로필 이름으로 직원을 고용할 수 없습니다.", "name")
        clone_from = await asyncio.to_thread(
            hire_template.resolve_source, self.store, self.admin, known, self.internal_conflicts(), expected_source=expected_source
        )

        # 이 이름의 직원은 아직 없다. 만든 뒤에는 어디서 실패해도 직원이 남고 다시 고용할 수 없으므로 만들기 전에 지운다.
        agent_grants.forget(self.store, name)
        try:
            await self._hermes_exists_aware(self.admin.create_profile, name, description=template.description, clone_from=clone_from)
        except HermesProfileExists:
            raise errors.ApiError(409, "profile_exists", "같은 이름의 Hermes 프로필이 이미 있습니다.", {"name": name}) from None
        available = {t.name: t for t in await self._toolsets(name)}
        # 플러그인 툴셋(hejo_devroom 등)은 Hermes 목록에 있으면 연결된 것으로 보고 켠다(hire.plan_toolsets).
        plan = plan_toolsets(template, available)
        for ts in plan.to_enable:
            await self._hermes(self.admin.set_toolset, name, ts, True)
        toolsets_enabled, toolsets_unavailable = list(plan.enabled), list(plan.unavailable)
        needs_connection = [{"toolset": ts} for ts in plan.needs_connection]  # 켜지 않고 목록으로만 알린다
        skills = {s.name: s for s in await self._hermes(self.admin.list_skills, name)}
        skills_enabled, skills_unavailable = [], []
        for sk in template.skills:
            if sk not in skills:
                skills_unavailable.append(sk)
            else:
                await self._hermes(self.admin.set_skill, name, sk, True)
                skills_enabled.append(sk)
        shown = display_name.strip() if display_name else name
        now = self.store.now_ts()
        with self.store.txn():
            self.store.run(
                "INSERT OR REPLACE INTO hired_profiles(name, display_name, role, created_at) VALUES (?, ?, ?, ?)",
                (name, shown, template.id, now),
            )
            if project_id is not None:
                self._insert_member(project_id, name, (shown, template.id), now)
                self.store.run("UPDATE projects SET updated_at = ? WHERE id = ?", (now, project_id))
        # dev_lead 고용이면 지정된 팀장이 없을 때 개발실이 새 팀장으로 삼는다(계약 '개발팀장과 외주'). 실패해도 고용은 유지한다.
        await asyncio.to_thread(notify_hired, getattr(self, "on_hired", None), template.id, name)
        return {
            "profile": {"name": name, "display_name": shown, "role": template.id},
            "project_id": project_id,
            "toolsets_enabled": toolsets_enabled,
            "toolsets_unavailable": toolsets_unavailable,
            "needs_connection": needs_connection,
            "skills_enabled": skills_enabled,
            "skills_unavailable": skills_unavailable,
        }

    async def _hermes_exists_aware(self, fn: Callable[..., Any], *args: Any, **kwargs: Any) -> Any:
        try:
            return await asyncio.to_thread(fn, *args, **kwargs)
        except HermesProfileExists:
            raise
        except HermesUnavailable as exc:
            raise errors.hermes_unavailable(str(exc) or "Hermes 표준 API에 연결할 수 없습니다.") from exc
        except HermesError as exc:
            raise errors.hermes_error(str(exc) or "Hermes가 오류로 응답했습니다.") from exc

    # -- 요약 -------------------------------------------------------------------------------------------------------
    def summary(self, query: dict[str, str]) -> dict[str, Any]:
        raw = query.get("utc_offset_minutes", "0")
        try:
            offset = int(raw)
        except ValueError:
            offset = None  # type: ignore[assignment]
        if offset is None or not (SUMMARY_OFFSET_MIN <= offset <= SUMMARY_OFFSET_MAX):
            raise errors.invalid_request(
                f"utc_offset_minutes는 {SUMMARY_OFFSET_MIN} 이상 {SUMMARY_OFFSET_MAX} 이하의 정수여야 합니다.", "utc_offset_minutes"
            )
        today = local_date(self.clock.now(), offset)
        count = sum(
            1 for r in self.store.all("SELECT departed_at FROM topic_departures")
            if local_date(parse_ts(r["departed_at"]), offset) == today
        )
        return {"date": today, "utc_offset_minutes": offset, "departed_today": count}
