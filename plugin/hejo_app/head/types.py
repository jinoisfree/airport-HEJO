"""헤드 패키지의 갈래가 함께 쓰는 자료 모양과 인터페이스(공유 기반). 이 파일이 모듈 사이 약속의 원본이다.

의존 방향(거꾸로 부르지 않는다):
`tool`·`api_ops`·`natural`·`recall`·`worker`·`consolidate` → `search`·`summarizer`·`scope`·`screen` → `memory_store` → `store`.

- DB에 닿는 헤드 모듈은 `memory_store` 하나다. 다른 모듈은 `MemoryStoreP`만 쓴다(SQL을 쓰지 않는다).
- 범위 판정("이 직원·메시지·기억이 헤드 관리 범위 안인가")은 `scope` 한 곳에서만 한다.
- 다른 모듈의 구현은 생성자 인자로 받는다(아래 Protocol). 모듈 맨 위에서 형제 모듈을 import하지 않아도 되게 한다.
- 시각은 모두 `clock.format_ts` 모양의 문자열(UTC, 초 단위)이다. "지금"은 `mem.now()`로 읽는다.
"""

from __future__ import annotations

import hashlib
import json
import re
import secrets
from dataclasses import dataclass, field, replace
from typing import Any, Callable, Collection, Iterable, Mapping, Protocol

# -- 값 집합 -----------------------------------------------------------------------------------------------------------
KIND_TOPIC_SUMMARY = "topic_summary"      # 주제마다 한 건. 고쳐 쓴다(덧붙이지 않는다)
KIND_PROJECT_SUMMARY = "project_summary"  # 프로젝트마다 한 건(정리 시간이 갱신)
KIND_DECISION = "decision"                # 결정. 새 결정이 대체하면 옛 것은 `superseded`로 남는다
KIND_OPEN_ITEM = "open_item"              # 남은 일. 끝나면 닫힌다(`superseded`, `valid_to`만 있고 `superseded_by`는 없음)
KIND_USER_FACT = "user_fact"              # 사용자에 대한 사실(주제·프로젝트 없음)
KIND_CONFLICT = "conflict"                # 정리 시간이 찾은 모순 표시
KIND_RECORD = "record"                    # 기록(V7.8): 구매·예약·방문처럼 있었던 일. 주제에 딸리고 쌓이며 낡음·보관 전이를 받지 않는다
STATUS_NOTE_PREFIX = "mem_status_"
KINDS = (KIND_TOPIC_SUMMARY, KIND_PROJECT_SUMMARY, KIND_DECISION, KIND_OPEN_ITEM, KIND_USER_FACT, KIND_CONFLICT, KIND_RECORD)
# 다시 볼 날짜를 붙일 수 있는 종류(계약 1.9.1절 **다시 볼 날짜**). 요약과 모순 표시는 붙이지 않는다
REMINDABLE_KINDS = (KIND_DECISION, KIND_OPEN_ITEM, KIND_USER_FACT, KIND_RECORD)

# 알림 상태(`head_reminders.state`, 계약 6절 **먼저 말 걸기**)
REMIND_PENDING = "pending"    # 대기. `Memory.remind_at`은 이 상태인 행의 날짜다
REMIND_SENDING = "sending"    # 깨우기 전달에 묶임
REMIND_SENT = "sent"          # 보냄
REMIND_FAILED = "failed"      # 시도 한도에 닿아 닫힘
# `wake_settle`의 결과
SETTLE_SENT = "sent"          # 전달이 done: 행을 보냄으로 닫았다
SETTLE_LIVE = "live"          # 전달이 queued·running: 그대로 뒀다
SETTLE_RETRY = "retry"        # 전달이 실패했거나 없다: 행을 대기(또는 실패)로 되돌리고 시도를 한 번 올렸다
SETTLE_NONE = "none"          # 바꿀 행이 없다(이미 정산됨)

STATUS_ACTIVE = "active"
STATUS_STALE = "stale"            # 오래 쓰이지 않음. 목차·검색에는 아직 나온다
STATUS_ARCHIVED = "archived"      # 보관. 목차에서 빠지고 검색은 요청할 때만
STATUS_SUPERSEDED = "superseded"  # 대체됨·닫힘. 검색은 요청할 때만
STATUS_REMOVED = "removed"        # 사용자가 지움. 어디에도 나오지 않고 다시 만들어지지 않는다(행은 남는다)
STATUSES = (STATUS_ACTIVE, STATUS_STALE, STATUS_ARCHIVED, STATUS_SUPERSEDED, STATUS_REMOVED)
CURRENT_STATUSES = (STATUS_ACTIVE, STATUS_STALE)   # "현재 항목"
OLD_STATUSES = (STATUS_ARCHIVED, STATUS_SUPERSEDED)  # `include_old`일 때만

JOB_SUMMARIZE = "summarize"      # target = topic_id
JOB_REBUILD = "rebuild"          # target = "all" | "outdated" | topic_id
JOB_BACKFILL = "backfill"        # target = ""(지난 대화 읽기. 한 번에 HEAD_BACKFILL_TOPICS_PER_RUN 주제)
JOB_PURGE = "purge"              # target = 관리를 끈 직원 프로필
JOB_CONSOLIDATE = "consolidate"  # target = ""
JOB_KINDS = (JOB_SUMMARIZE, JOB_REBUILD, JOB_BACKFILL, JOB_PURGE, JOB_CONSOLIDATE)
JOB_QUEUED, JOB_RUNNING, JOB_DONE, JOB_FAILED = "queued", "running", "done", "failed"

RELATIONS = ("related", "supersedes", "conflicts", "merged_into", "derived_from")

# 일시 정지 사유 코드(`GET /head`의 `memory.pause_reason`)
PAUSE_RATE_LIMIT = "rate_limit"                      # 요율 제한으로 보이는 실패
PAUSE_HERMES_UNAVAILABLE = "hermes_unavailable"      # Hermes에 연결되지 않거나 Hermes 쪽에서 끊김
PAUSE_MEMORY_PROFILE_MISSING = "memory_profile_missing"  # 지정된 정리 담당 프로필이 Hermes에서 사라짐

# 「HEJO 개발」 구역의 소속(`head_memory.zone`). 빈 글은 미분류, `dev:<길>:<표>:<지문>`은 구역 안, `out`은 뺀 것이다(헤드가 뺐거나
# 출처에 있던 주제 하나가 영구 삭제됐다).
# 모양을 모르는 값은 미분류로 본다. 팀장 쪽 판정(`ScopeP.dev_zone`)만 읽고 앱의 응답에는 싣지 않는다.
ZONE_OUT = "out"
ZONE_DEV_PREFIX = "dev:"
ZONE_NOTE = "note"                # 헤드가 `note`로 적는 그 순간. 관제실 글이 출처인 기억은 이 길로만 들어간다
ZONE_AUTO = "auto"                # 주제 정리와 정리 시간
ZONE_PUT = "put"                  # 헤드의 `zone`
ZONE_ROUTES = (ZONE_NOTE, ZONE_AUTO, ZONE_PUT)

# 구역 밖인 이유(`ScopeP.dev_zone`의 답)
WHY_REMOVED = "removed"           # 지움
WHY_TAKEN_OUT = "taken_out"       # 뺌(`out`): 헤드가 뺐거나 출처 주제 하나가 지워짐
WHY_FINANCE = "finance"           # 금융 표시
WHY_USER_FACT = "user_fact"       # 사용자에 대한 사실
WHY_NO_SOURCE = "no_source"       # 출처 없음
WHY_SOURCE_GONE = "source_gone"   # 출처 글이 지워짐
WHY_UNMANAGED = "unmanaged"       # 관리 끔
WHY_PRIVATE = "private"           # 개인 자료를 읽은 세션의 답, 그런 세션이 있는 팀장 대화에서 팀장에게 보내지 않은 사용자 글
WHY_OTHER_TARGET = "other_target"  # 도구·스킬 개발
WHY_NOT_LINKED = "not_linked"     # 개발과 이어지지 않음
WHY_MIXED = "mixed"               # 이어진 글과 아닌 글이 섞임
WHY_HEAD_ONLY = "head_only"       # 출처에 관제실 글이 있는데 `note` 길의 소속이 아님
WHY_NEAR_OUT = "near_out"         # 소속이 비었고 같은 종류의 뺀 항목과 출처가 겹침
WHY_NOT_MARKED = "not_marked"     # 소속이 비었거나 모양을 모름
WHY_CHANGED = "changed"           # 넣은 뒤 내용이 바뀜
# 여럿이 맞으면 앞의 것 하나다. 적을 때와 읽을 때가 같은 순서를 쓴다
ZONE_REASONS = (WHY_REMOVED, WHY_TAKEN_OUT, WHY_FINANCE, WHY_USER_FACT, WHY_NO_SOURCE, WHY_SOURCE_GONE, WHY_UNMANAGED,
                WHY_PRIVATE, WHY_OTHER_TARGET, WHY_NOT_LINKED, WHY_MIXED, WHY_HEAD_ONLY, WHY_NEAR_OUT, WHY_NOT_MARKED,
                WHY_CHANGED)


# -- 자료 모양 ---------------------------------------------------------------------------------------------------------
@dataclass(frozen=True)
class HeadState:
    """`meta` 키 `head`의 값. 지정(`profile`·`memory_profile`·`revision`)과 작업기 상태."""

    profile: str = ""               # 헤드 프로필. ""이면 미지정(주입·자동 정리·정리 시간 멈춤, 기억은 남는다)
    memory_profile: str = ""        # 정리 담당 프로필. ""이면 헤드 프로필의 정리 전용 세션에서 돈다
    revision: int = 0
    maint_profile: str = ""         # 지금 정리 전용 세션이 속한 프로필(정리 담당이 바뀌면 세션을 새로 연다)
    maint_session_id: str = ""      # 정리 전용 Hermes 세션 id
    last_summary_at: str | None = None        # 마지막 정리 성공 시각
    last_consolidated_at: str | None = None   # 모델 단계까지 성공한 마지막 정리 시간의 시각
    auto_review_digest: str | None = None    # 마지막으로 적용한 자동 모델 검토 자료의 지문
    auto_review_started_at: str | None = None   # 성공한 자동 검토가 자료를 읽기 시작한 시각
    auto_review_retry: bool = False          # 미확정 실행·실패·범위 변경 뒤에는 이전 비교를 재사용하지 않는다
    late_mark: str = ""                     # 늦은 답 경계를 보존한 작업기의 세대
    paused_until: str | None = None  # 이 시각까지 작업 전체 일시 정지(None이면 정지 아님). 사유가 사라질 때까지면 "9999-…"가 아니라 pause_reason으로 판단
    pause_reason: str | None = None  # PAUSE_* 코드
    hour_window: str = ""           # 정리 턴 수를 세는 시간 창(UTC "YYYY-MM-DDTHH")
    hour_turns: int = 0             # 그 창에서 시작한 정리 턴 수


@dataclass(frozen=True)
class ClaudeFolder:
    id: str
    path: str
    label: str
    enabled: bool
    state: str
    count: int


@dataclass(frozen=True)
class ClaudeMemory:
    id: str
    folder_id: str
    name: str
    description: str
    type: str
    body: str
    modified_at: str


class ClaudeMemoryP(Protocol):
    def folders(self) -> list[ClaudeFolder]: ...
    def items(self, folder_id: str | None = None) -> list[ClaudeMemory]: ...
    def get(self, memory_id: str, *, fresh: bool = False) -> ClaudeMemory | None: ...
    def search(self, query: str, limit: int) -> list[ClaudeMemory]: ...
    def changed_after(self, previous: dict[str, int]) -> tuple[list[ClaudeMemory], dict[str, int]]: ...
    def discover(self, root: str | None = None) -> list[dict]: ...
    def normalize(self, path: str) -> str | None: ...
    def clear(self) -> None: ...


@dataclass(frozen=True)
class MemoryItem:
    id: str
    kind: str
    line: str                       # 목차 한 줄
    body: str = ""
    keywords: tuple[str, ...] = ()  # DB에는 줄바꿈으로 이은 글자로 저장
    project_id: str | None = None
    topic_id: str | None = None
    sensitive: bool = False         # 금융 표시(금융 공간 주제에서 나온 항목)
    status: str = STATUS_ACTIVE
    valid_from: str | None = None
    valid_to: str | None = None
    superseded_by: str | None = None
    user_confirmed: bool = False    # 사용자가 고쳤거나 사용자 지시로 적은 항목. 자동 정리·정리 시간·다시 만들기가 본문을 바꾸지 않는다
    use_count: int = 0
    last_used_at: str | None = None
    version: int = 1
    gen: int = 1                    # 만들어질 때의 정리 방식 세대(HEAD_MEMORY_GEN)
    rewrites: int = 0               # 마지막 전체 재요약 뒤 고쳐 쓴 횟수(topic_summary)
    created_at: str = ""
    updated_at: str = ""
    zone: str = ""                  # 「HEJO 개발」 구역의 소속(위 `ZONE_*`). 내용이 아니므로 이력·되돌리기·앱의 응답에 없다


@dataclass(frozen=True)
class MemorySource:
    """기억의 출처: 주제의 메시지 번호 범위와 관련 직원. `profiles`는 그 범위의 **범위 안** 메시지에서 답한 직원과
    받는 직원 가운데 그때 관리 켬이던 직원과, 이전 본문에서 이어진 직원이다."""

    topic_id: str
    seq_from: int
    seq_to: int
    profiles: tuple[str, ...] = ()


def carry_profiles(previous: tuple[MemorySource, ...],
                   sources: tuple[MemorySource, ...]) -> tuple[tuple[MemorySource, ...], set[str]]:
    """이전 본문의 관련 직원 중 새 출처에서 빠진 직원을 돌려주고 첫 출처에 한 번만 적는다. 관리 여부는 읽을 때 본다."""
    missing = {p for s in previous for p in s.profiles}
    missing.difference_update(p for s in sources for p in s.profiles)
    if sources and missing:
        profiles = tuple(sorted(missing.union(sources[0].profiles)))
        sources = (replace(sources[0], profiles=profiles), *sources[1:])
    return sources, missing


@dataclass(frozen=True)
class DevLinks:
    """서버가 확인한 개발과 대화의 연결. 개발실이 만들고 조립이 넣어 준다(헤드 모듈은 개발실을 import하지 않는다).
    읽지 못했으면 빈 값이 아니라 `None`을 넘긴다. 그때는 모두 구역 밖이다."""

    lead_topics: Collection[str]       # 대상이 HEJO 저장소인 개발의 팀장 대화 주제(보관된 개발 포함)
    other_topics: Collection[str]      # 도구·스킬 개발의 팀장 대화 주제
    head_messages: Mapping[str, str]   # {관제실 글 id: 그 지시가 나간 개발의 팀장 대화 주제}. 지시로 나간 사용자 글과 그 글에 대한 헤드의 답
    leads: Mapping[str, str] = field(default_factory=dict)  # {`lead_topics`의 주제: 그 대화의 팀장}. 없으면 누가 팀장인지 모르는 것이다


@dataclass(frozen=True)
class ZoneMark:
    """구역 안 소속 값 하나를 푼 것."""

    route: str                       # ZONE_ROUTES 가운데 하나
    tag: str                         # 넣을 때마다 새로 만드는 표. 팀장의 `ref`는 기억 id와 이 표로 만든다
    digest: str                      # 넣을 때 내용의 지문


_ZONE_DEV = re.compile(rf"{ZONE_DEV_PREFIX}({'|'.join(ZONE_ROUTES)}):([0-9a-f]{{12}}):([0-9a-f]{{32}})")


def zone_parse(value: str) -> ZoneMark | None:
    """소속 값을 (길, 표, 지문)으로 푼다. 구역 안의 값이 아니거나 모양을 모르면(길이 없는 옛 모양 포함) None."""
    found = _ZONE_DEV.fullmatch(value or "")
    return ZoneMark(*found.groups()) if found else None


def zone_tag(value: str) -> str | None:
    """소속 값의 표. 구역 안의 값이 아니면 None."""
    mark = zone_parse(value)
    return mark.tag if mark else None


def zone_digest(item: MemoryItem, sources: Iterable[MemorySource]) -> str:
    """지금 내용(한 줄·본문·키워드·출처 범위)의 지문. 출처를 저장한 순서와 관련 직원은 보지 않는다."""
    ranges = sorted({(s.topic_id, int(s.seq_from), int(s.seq_to)) for s in sources})
    content = json.dumps([item.line, item.body, list(item.keywords), ranges], ensure_ascii=False)
    return hashlib.sha256(content.encode("utf-8")).hexdigest()[:32]


def zone_new(route: str, item: MemoryItem, sources: Iterable[MemorySource]) -> str:
    """구역에 넣는 값(새 표). 넣어도 되는지는 부르는 쪽이 먼저 `ScopeP.dev_zone(…, by=route)`로 본다."""
    if route not in ZONE_ROUTES:
        raise ValueError(f"알 수 없는 길: {route}")
    return f"{ZONE_DEV_PREFIX}{route}:{secrets.token_hex(6)}:{zone_digest(item, sources)}"


def zone_renew(item: MemoryItem, sources: Iterable[MemorySource]) -> str:
    """구역 안이던 항목을 고쳐 쓴 뒤의 값: 길과 표는 두고 지문만 지금 내용으로. `item`은 고쳐 쓴 항목이다(`zone`은 그대로 남아 있다).

    고치기 **전에** `dev_zone(…)`이 None이던 항목에만 쓴다. 아니면 거둔 소속이 되살아난다. `note` 길은 적은 그대로일 때만
    유효하므로 값을 바꾸지 않는다(내용이 달라졌으면 `changed`가 된다). 구역 안의 값이 아니어도 그대로 돌려준다."""
    mark = zone_parse(item.zone)
    if mark is None or mark.route == ZONE_NOTE:
        return item.zone
    return f"{ZONE_DEV_PREFIX}{mark.route}:{mark.tag}:{zone_digest(item, sources)}"


@dataclass(frozen=True)
class MemoryLink:
    from_id: str
    to_id: str
    relation: str
    note: str = ""


@dataclass(frozen=True)
class HistoryEntry:
    """바뀌기 **전** 판의 사진. `snapshot`은 `zone`을 뺀 `MemoryItem`의 모든 필드(dict, keywords는 list)에 `sources`(list[dict])를 더한 것.
    새로 만든 항목의 첫 이력은 `snapshot`이 `None`이다(되돌리면 그 항목이 없어진다)."""

    memory_id: str
    version: int
    snapshot: dict[str, Any] | None
    run_id: str | None
    reason: str
    created_at: str


@dataclass(frozen=True)
class ConvMessage:
    """끝난 대화 글 하나(사용자 글 또는 완료된 직원 답). 진행 중·실패·지워진(cleared) 글과 빈 글은 읽지 않는다."""

    id: str
    topic_id: str
    seq: int
    author_kind: str                 # "user" | "agent"
    author_profile: str | None       # 직원 답이면 답한 직원
    recipients: tuple[str, ...]      # 사용자 글이면 받는 직원들
    text: str
    created_at: str
    written_by: str | None = None    # 실제로 쓴 이(`user`·`head`·`system`, 계약 10절). 옛 글과 직원 답은 None이고 사용자로 단정하지 않는다


@dataclass(frozen=True)
class TopicInfo:
    id: str
    project_id: str
    title: str
    flight_no: int
    archived: bool
    finance: bool                    # projects.kind == 'finance'
    last_message_at: str | None


@dataclass(frozen=True)
class ProjectInfo:
    id: str
    name: str
    finance: bool
    lead_profile: str | None
    members: tuple[str, ...]


@dataclass(frozen=True)
class Job:
    id: str
    kind: str
    target: str
    state: str
    attempts: int
    error_code: str | None
    request_id: str | None
    digest: str | None
    not_before: str | None
    result: dict[str, Any] | None
    created_at: str
    updated_at: str


@dataclass(frozen=True)
class SessionFlags:
    """헤드의 (주제, 직원) 세션 하나에 붙인 주입 표시(`topic_sessions.head_*`)."""

    topic_session_id: str
    topic_id: str
    profile: str
    guide_sent_at: str | None
    index_sent_at: str | None
    recall: dict[str, int] = field(default_factory=dict)  # 기억 id → 마지막으로 붙인 턴 번호
    turn_no: int = 0


@dataclass(frozen=True)
class MemoryOp:
    """정리 모델의 답에서 읽은 연산 하나(`summarizer.parse_reply`의 결과)."""

    op: str                          # upsert_summary | add_decision | close_item | add_open_item | noop
    line: str = ""
    body: str = ""
    keywords: tuple[str, ...] = ()
    replaces: str | None = None      # add_decision: 대체할 기존 결정 id
    target: str | None = None        # close_item: 닫을 남은 일 id


@dataclass(frozen=True)
class RecallPlan:
    """헤드 전달 하나에 붙일 블록과, Hermes가 턴을 받은 뒤 적을 표시."""

    block: str                       # "" 이면 붙일 것이 없다
    guide: bool                      # 헤드 안내를 붙였는가
    index_full: bool                 # 목차 전체를 붙였는가(거짓이면 변경분 또는 없음)
    memory_ids: tuple[str, ...]      # 관련 기억으로 붙인 항목
    claude_ids: tuple[str, ...] = ()
    claude_revision: int | None = None
    claude_index: dict[str, int] | None = None  # 수락 전에는 파일 시각을 세션 표시에 반영하지 않는다


@dataclass(frozen=True)
class HeadFile:
    """헤드 저장소의 파일 하나(표 `head_files`). 디스크 경로는 여기에 없다(`FileStoreP.path`만 안다)."""

    id: str
    name: str
    mime: str
    size: int
    kind: str                        # "image" | "file"
    source: str                      # "upload"(헤드가 받은 글의 첨부) | "head"(헤드가 `file_save`로 넣음)
    origin_topic_id: str | None
    origin_message_id: str | None
    attachment_id: str | None        # upload로 들어온 원래 첨부 id(첨부 하나에 한 번만 등록)
    created_at: str


DELEGATION_SENT = "sent"            # 넘겼고 보고 전달이 아직 없다
DELEGATION_REPORTING = "reporting"  # 보고 전달이 있고 아직 done이 아니다
DELEGATION_REPORTED = "reported"    # 보고 전달이 done으로 끝났다
DELEGATION_SKIPPED = "skipped"      # 보고하지 않기로 했다(헤드 변경·원래 주제 없음·범위 밖)
DELEGATION_OPEN = (DELEGATION_SENT, DELEGATION_REPORTING)


@dataclass(frozen=True)
class Delegation:
    """위임 기록 한 건(표 `head_delegations`): 헤드가 `connect`로 넘긴 글 하나."""

    id: str
    head_profile: str
    origin_topic_id: str
    origin_message_id: str           # 헤드가 답하던 사용자 글
    origin_delivery_id: str          # 그 넘기기가 일어난 헤드의 전달(보고 턴 안이면 그 보고 전달)
    origin_session_id: str           # 헤드의 (주제, 직원) 세션. 보고 전달도 이 세션으로 간다
    target_profile: str
    target_topic_id: str
    target_message_id: str
    target_delivery_id: str
    created_topic: bool
    digest: str
    round: int                       # 1부터. 보고 턴 안에서 다시 넘기면 그 위임의 차수 + 1
    state: str
    report_delivery_id: str | None   # 지금 보고 전달
    report_attempts: int             # 재시작으로 끊겨 자동으로 다시 만든 횟수
    stopped_by_user: bool            # 사용자가 지금 보고 전달을 중단하려 했다
    created_at: str
    reported_at: str | None


@dataclass(frozen=True)
class AnsweringTurn:
    """헤드의 세션에서 지금 실행 중인 전달."""

    delivery_id: str
    session_id: str
    message: "ConvMessage"           # 그 전달이 답하는 사용자 글
    relay_id: str | None             # 보고 전달이면 그 위임 id(`deliveries.head_relay`)
    wake_id: str | None = None       # 깨우기 전달이면 그 깨우기 id(`deliveries.head_wake`, V7.8). 이 턴에서는 읽기 action만 받는다
    written_by: str | None = None    # `message`를 실제로 쓴 이(`user`·`head`·`system`, 모르면 None. 계약 10절)


@dataclass(frozen=True)
class ShipTurn:
    """푸시 요청(`dev_ship`)을 묶을 사용자 글과 그 대화(계약 1.9.1절 **푸시 요청**). 사용자가 직접 쓴 글일 때만 만든다."""

    head_profile: str
    topic_id: str                    # 헤드 주제
    message_id: str                  # 묶인 글(`bound_message`)
    seq: int                         # 묶인 글의 순번(`messages.seq`)


@dataclass(frozen=True)
class Reminder:
    """다시 볼 날짜와 알림 상태 한 행(`head_reminders`)과 그 기억 항목."""

    memory_id: str
    due_at: str                      # UTC ISO-8601
    state: str                       # REMIND_*
    requested: bool                  # 사용자가 직접 부탁한 알림(하루 한도 예외)
    attempts: int
    wake_id: str | None
    sent_at: str | None
    item: "MemoryItem | None" = None  # 함께 읽은 기억 항목(`reminders_due`·`wake_items`가 채운다)


@dataclass(frozen=True)
class ProactiveSettings:
    """먼저 말 걸기 설정(`meta.head_proactive`). 저장된 적 없으면 기본값과 revision 0."""

    revision: int
    enabled: bool
    daily_limit: int
    quiet_start: str                 # "HH:MM"(HEAD_TIMEZONE)
    quiet_end: str


@dataclass(frozen=True)
class ReplyInfo:
    """끝난 전달의 결과."""

    state: str                       # "done" | "failed"
    text: str                        # 직원 답 본문("" 가능)
    error_code: str | None
    has_vault_activity: bool = False  # 보고 안내용. 승인·실행 여부를 나타내지 않는다.
    activities_truncated: bool = False
    denied: int = 0                  # 사용자가 거절한 허락 수
    timed_out: int = 0               # HEJO에서 답하지 않은 채 닫힌 허락·질문 수(시간 초과·중단·다른 화면의 답). 재시작 뒤 다시 물은 것은 뺀다


@dataclass(frozen=True)
class PendingWait:
    """사용자의 답을 기다리는 허락·질문을 (주제, 직원, 종류)로 묶은 것. 내용과 대기 id는 담지 않는다."""

    topic_id: str
    profile: str
    kind: str                        # "approval" | "question"
    since: str                       # 그중 가장 이른 created_at


@dataclass(frozen=True)
class DelegationLink:
    """헤드의 답 하나에 붙는 위임 줄(계약 5절 `Message.delegations`의 바탕)."""

    id: str
    role: str                        # "sent"(그 답의 전달 중에 넘김) | "report"(그 답이 이 위임의 보고)
    profile: str
    project_id: str
    topic_id: str


@dataclass(frozen=True)
class RelayRequest:
    """`relay.Relay`가 통합 코드(`HeadDesk.report`)에 넘기는 보고 전달 만들기 요청."""

    delegation: Delegation
    replace: str | None = None       # 바꿀 옛 보고 전달 id. None이면 처음 만들기(sent→reporting)
    auto: bool = True                # replace일 때: 자동 복구면 참(시도 +1), 사용자의 다시 시도면 거짓


RelayPoster = Callable[[RelayRequest], "str | None"]
"""통합 코드가 주는 함수(동기, 대시보드 이벤트 루프 안에서 불린다). 전달 행 삽입과 위임 전환(claim/swap)을 한 트랜잭션으로 하고
새 보고 전달 id를 돌려준다. 전환하지 못했으면(이미 누가 가져감·조건 불충족) 아무것도 만들지 않고 None."""


@dataclass(frozen=True)
class ConnectRequest:
    """`connect.Connector`가 검증을 마치고 통합 코드의 전송 함수에 넘기는 것. 전송 함수는 기존 전송 경로로 사용자 글 한 건을 만든다."""

    head_profile: str
    target_profile: str
    topic_id: str | None             # 기존 주제. None이면 project_id+title로 새 주제를 만든다
    project_id: str
    title: str | None
    text: str                        # 넘긴 글의 본문: 지시문이 있으면 지시문, 없으면 원래 사용자 글의 원문 그대로
    origin_topic_id: str
    origin_message_id: str
    brief: str                       # 전달의 context_block에만 붙는 브리핑("" 가능)
    authored: bool = False           # 참이면 본문이 헤드가 쓴 지시문이다(`route.authored: "head"`)
    files: tuple[HeadFile, ...] = () # 대상 주제의 첨부로 사본을 만들 저장소 파일(고른 순서)
    origin_delivery_id: str = ""
    origin_session_id: str = ""
    round: int = 1
    digest: str = ""
    photo: bool = False              # 참이면 대상 전달이 끝날 때 결과 사진을 찍어 보고에 붙인다


@dataclass(frozen=True)
class ConnectResult:
    topic_id: str
    message_id: str
    delivery_id: str
    created_topic: bool
    delegation_id: str = ""


# -- 호출 모양 ---------------------------------------------------------------------------------------------------------
class ModelCaller(Protocol):
    """정리 전용 세션에 보내기 직전 물음에 쓰인 주제들을 확인한다. 실패는 `ModelError`."""

    async def __call__(self, prompt: str, *, topic_ids: Collection[str], epoch: int,
                       ready: Callable[[], bool] = ...) -> str: ...


ConnectSender = Callable[[ConnectRequest], ConnectResult]
"""통합 코드가 주는 전송 함수(동기). 도구 스레드에서 불리며 안에서 대시보드 이벤트 루프로 넘긴다."""


class HeadError(Exception):
    """헤드 모듈이 내는 예외의 뿌리."""


class FormatError(HeadError):
    """정리 모델의 답이 정해진 형식이 아니다."""


class ModelError(HeadError):
    """정리 턴이 실패했다. `code`: hermes_unavailable | hermes_error | rate_limit | tool_use | memory_profile_missing | interrupted."""

    def __init__(self, code: str):
        super().__init__(code)
        self.code = code


class ModelTurnLimit(ModelError):
    """로컬 정리 작업이 이번 시간에 모델 차례를 더 시작할 수 없다."""

    def __init__(self):
        super().__init__("interrupted")


class Refused(HeadError):
    """도구·연결이 거절한다. `str(exc)`는 모델에게 보여도 되는 짧은 한국어 사유다(경로·내부 id·오류 내용 없음)."""


# -- memory_store ------------------------------------------------------------------------------------------------------
class MemoryStoreP(Protocol):
    """`memory_store.MemoryStore(store)`가 구현한다. 쓰기 메서드는 각자 한 트랜잭션이다(`store.txn()`, 중첩 가능)."""

    fts: bool  # 글자 조각 색인이 있는가(`store.head_fts`)

    def now(self) -> str: ...
    def txn(self) -> Any:
        """`with mem.txn():` 여러 쓰기를 한 트랜잭션으로 묶는다(`store.txn()` 그대로, 중첩 가능). 모델 호출을 기다리는 동안에는 잡지 않는다."""
        ...

    # 지정·작업기 상태(`meta` 키 `head`)
    def state(self) -> HeadState: ...
    def save_state(self, state: HeadState) -> None: ...
    def claude_settings(self) -> dict: ...
    def save_claude_settings(self, revision: int, folders: list[dict]) -> None: ...

    # 먼저 말 걸기(V7.8, 계약 6절 **먼저 말 걸기**). 날짜의 유일한 원본은 `head_reminders`다
    def proactive_settings(self) -> "ProactiveSettings": ...
    def save_proactive_settings(self, revision: int, **changes: Any) -> "ProactiveSettings":
        """`changes`의 키(enabled·daily_limit·quiet_start·quiet_end)만 바꾸고 revision을 1 올린다. 판이 다르면 `errors.revision_conflict`. 값 검증은 부르는 쪽이 한다."""
        ...
    def reminder_set(self, memory_id: str, due_at: str, requested: bool) -> None:
        """날짜를 정하거나 바꾼다(상태 pending, 시도 0, wake_id·sent_at 비움). 같은 트랜잭션에서 그 항목의 `user_confirmed`를 1로 올린다.
        항목이 없거나(`removed` 포함) 종류가 `REMINDABLE_KINDS`가 아니면 `ValueError`. 부르는 쪽 트랜잭션 안에서도 쓸 수 있다."""
        ...
    def reminder_clear(self, memory_id: str) -> bool:
        """행을 지운다(있었으면 참). `user_confirmed`는 되돌리지 않는다."""
        ...
    def reminder_of(self, memory_id: str) -> "Reminder | None": ...
    def remind_dates(self, memory_ids: list[str]) -> dict[str, str]:
        """대기(pending)인 항목의 날짜만 `{memory_id: due_at}`로. 응답의 `remind_at`에 쓴다."""
        ...
    def reminders_due(self, now: str, requested_only: bool, after: tuple | None, limit: int) -> list["Reminder"]:
        """pending·`due_at <= now`·현재 항목(active·stale)을 (부탁한 것 먼저, due_at, memory_id) 순으로 `limit`건, `item`을 채워 돌려준다.
        `after`는 앞 쪽 마지막 행의 정렬 키 `(0 if requested else 1, due_at, memory_id)`(None이면 처음부터). 관리 범위는 거르지 않는다(부르는 쪽이 `Scope`로)."""
        ...
    def wake_claim(self, wake_id: str, memory_ids: list[str], counted: bool, day: str) -> None:
        """고른 pending 행을 sending으로 바꾸고 wake_id를 적는다. `counted`면 `head_wake_day`를 그 날짜로 +1(날짜가 바뀌었으면 1부터). 부르는 쪽 트랜잭션 안에서 쓴다."""
        ...
    def wake_release(self, wake_id: str, now: str, retry_at: str) -> None:
        """제출하지 않은 묶음의 sending 행을 시도 횟수를 바꾸지 않고 pending으로 돌리고 다시 시도 시각을 적는다."""
        ...
    def wake_items(self, wake_id: str) -> list["Reminder"]:
        """그 깨우기의 sending 행을 (부탁한 것 먼저, due_at, memory_id) 순으로, `item`을 채워."""
        ...
    def wakes_sending(self) -> list[str]: ...
    def wake_settle(self, wake_id: str, now: str, max_attempts: int, retry_at: str) -> str:
        """그 깨우기의 전달(`deliveries.head_wake`) 상태로 정산한다(한 트랜잭션, 멱등). done → 행을 sent(`sent_at = now`)로 하고 다시 시도 시각을 지운다(SETTLE_SENT).
        queued·running → 그대로(SETTLE_LIVE). 그 밖(failed, 전달 없음) → pending으로 되돌리고 시도 +1(부탁하지 않은 것은 시도가 `max_attempts`에 닿으면 failed), 다시 시도 시각을 `retry_at`으로 적는다(SETTLE_RETRY).
        `state = sending AND wake_id = ?`인 행만 바꾼다. 바꿀 행이 없으면 아무것도(다시 시도 시각도) 건드리지 않는다(SETTLE_NONE)."""
        ...
    def wake_active(self) -> bool:
        """`head_wake`가 있는 queued·running 전달이 있는가."""
        ...
    def wake_turn(self, profile: str, hermes_session_id: str) -> bool:
        """그 프로필·Hermes 세션에 `head_wake`가 있는 running 전달이 있거나, 깨우기 턴 바로 뒤의 후속 차례가 실행 중인가(도구 관문·진입점 거절용)."""
        ...
    def wake_day(self, day: str) -> int: ...
    def wake_retry_at(self) -> str | None: ...
    def set_wake_retry_at(self, value: str | None) -> None: ...
    def wake_topic_id(self) -> str | None: ...
    def set_wake_topic_id(self, topic_id: str) -> None: ...
    def reset_indexes(self) -> None: ...

    # 관리 켬/끔(`head_scope`). 행이 없으면 켬이다
    def scope_rows(self) -> dict[str, bool]: ...
    def set_scope(self, profile: str, managed: bool) -> None: ...

    # 대화 읽기(헤드가 보는 원본). 시크릿 주제와 그 글은 어느 읽기에서도 없는 것이다(계약 6절 **시크릿 대화**)
    def projects(self) -> list[ProjectInfo]: ...
    def project(self, project_id: str) -> ProjectInfo | None: ...
    def topics(self, project_id: str | None = None, *, include_archived: bool = True) -> list[TopicInfo]:
        """최근 활동 순(last_message_at 내림차순, 없으면 뒤)."""
        ...
    def topic(self, topic_id: str) -> TopicInfo | None: ...
    def topics_open(self, topic_ids: Collection[str]) -> bool:
        """모든 주제가 남아 있고 시크릿이 아닌가."""
        ...
    def secret_topic(self, topic_id: str) -> bool:
        """시크릿 주제인가. 지워졌거나 없는 주제는 시크릿이었는지 알 수 없으므로 참이다."""
        ...
    def messages(self, topic_id: str, *, after_seq: int = 0, upto_seq: int | None = None) -> list[ConvMessage]:
        """`after_seq < seq <= upto_seq`의 끝난 글, seq 오름차순. 고객 채널에서 온 글(author_kind가 user·agent가 아닌 것)은 뺀다."""
        ...
    def recent_user_messages(self, topic_id: str, *, before_seq: int | None, limit: int) -> list[ConvMessage]:
        """`before_seq`보다 작은 끝난 사용자 글의 최신순 묶음. 관리 범위는 부르는 쪽에서 판정한다."""
        ...
    def review_message_boundaries(self) -> list[tuple[ConvMessage, str | None]]:
        """자동 검토에서 쓸 완료 글의 순번·출처·완료 경계. 원문은 읽지 않는다."""
        ...
    def pending_summary_replies(self, topic_id: str, end_seq: int, *, tracked: Collection[str] = ()) -> list[ConvMessage]: ...
    def summary_gaps(self) -> dict[str, dict[str, int]]: ...
    def save_summary_gaps(self, topic_id: str, gaps: dict[str, int], *, settled: tuple[str, int, int] | None = None) -> None: ...
    def summary_gap_generation(self) -> str: ...
    def summary_moved_orders(self, topic_id: str) -> dict[str, int]: ...
    def summary_source_end(self, source: MemorySource) -> int: ...
    def summary_gap_rebuild_topics(self) -> set[str]: ...
    def acknowledge_summary_gap_generation(self) -> None: ...
    def delete_topic_metadata(self, topic_ids: Collection[str]) -> None: ...
    def status_sources(self, topic_id: str) -> list[dict[str, Any]]: ...
    def status_topics(self) -> list[str]: ...
    def put_status(self, topic_id: str, line: str, body: str, sources: tuple[MemorySource, ...], *,
                   source_allowed: Callable[[MemorySource], bool]) -> bool: ...
    def trim_status_receipts(self) -> None: ...
    def message(self, message_id: str) -> ConvMessage | None: ...
    def source_messages(self, source: MemorySource, *, text: bool = True) -> tuple[ConvMessage, ...] | None:
        """그 출처 범위의 사용자 글과 완료된 직원 답(seq 오름차순). 지워진 글이 있으면 None. `text`가 거짓이면 본문을 읽지 않고 비워 둔다."""
        ...
    def source_participants(self, source: MemorySource) -> tuple[str, ...]:
        """출처의 관련 직원 가운데 그 범위에서 답했거나 글을 받은 직원."""
        ...
    def max_seq(self, topic_id: str) -> int:
        """그 주제의 끝난 글 가운데 가장 큰 seq(없으면 0)."""
        ...
    def last_activity_at(self) -> str | None:
        """모든 주제에서 마지막 전달이 만들어지거나 끝난 시각(정리 시간의 "조용한가" 판정)."""
        ...

    # 정리 위치(`head_cursor`)
    def cursor(self, topic_id: str) -> int: ...
    def set_cursor(self, topic_id: str, seq: int) -> None: ...
    def reset_cursors(self, topic_id: str | None = None) -> None:
        """정리 위치를 0으로(다시 만들기). None이면 전부."""
        ...

    # 기억 항목. 바꾸는 메서드는 바뀌기 전 판을 이력에 남기고 `version`을 1 올린다
    def add(self, *, kind: str, line: str, body: str = "", keywords: tuple[str, ...] = (), project_id: str | None = None,
            topic_id: str | None = None, sensitive: bool = False, user_confirmed: bool = False, valid_from: str | None = None,
            gen: int = 1, sources: tuple[MemorySource, ...] = (), run_id: str | None = None, reason: str = "",
            memory_id: str | None = None) -> MemoryItem: ...
    def update(self, memory_id: str, *, run_id: str | None = None, reason: str = "",
               sources: tuple[MemorySource, ...] | None = None, **fields: Any) -> MemoryItem:
        """`fields`의 키는 `MemoryItem` 필드 이름(id·version·created_at·updated_at·zone 제외). `sources`를 주면 출처를 통째로 바꾼다.
        상태를 `removed`로 바꾸면 구역 소속(`dev:`)도 함께 지운다. 없는 id면 `KeyError`."""
        ...
    def set_zone(self, memory_id: str, value: str) -> None:
        """구역 소속을 적는다(빈 글, `out`, `zone_new`·`zone_renew`의 값). 이력·version·updated_at·사용 기록은 바꾸지 않는다.
        모르는 모양이면 `ValueError`, 없는 id면 `KeyError`. `zone`을 쓰는 곳은 이것과 `clear_zone`·`out_zone`뿐이다."""
        ...
    def clear_zone(self, *, profile: str | None = None, memory_id: str | None = None) -> int:
        """구역 소속(`dev:`)을 미분류로 되돌리고 지운 건수를 돌려준다(`out`은 둔다). `profile`은 그 직원이 출처의 관련 직원에 들었거나
        출처 범위 안에서 답한 모든 항목, `memory_id`는 그 항목. 둘 다 없으면 `ValueError`. 부르는 쪽 트랜잭션 안에서도 쓸 수 있다."""
        ...
    def out_zone(self, *, topic_ids: Iterable[str], unmanaged: Collection[str] = ()) -> int:
        """곧 영구 삭제할 주제들과 남는 주제에 함께 걸친 기억을 `out`으로 적고 바꾼 건수를 돌려준다(이미 `out`인 것은 세지 않는다).
        주제 행을 지우기 전에, 그 삭제와 같은 트랜잭션에서 부른다. 사라지는 출처의 관련 직원은 남는 출처에 이어 적는다."""
        ...
    def near_out(self, item: MemoryItem, sources: tuple[MemorySource, ...]) -> bool:
        """같은 종류의 다른 `out` 항목 가운데 출처 범위가 겹치는 것이 있는가(상태는 거르지 않는다)."""
        ...
    def get(self, memory_id: str) -> MemoryItem | None: ...
    def has_version(self, memory_id: str, version: int) -> bool:
        """방금 읽은 기억이 같은 판으로 남아 있는가."""
        ...
    def items(self, *, kinds: tuple[str, ...] | None = None, statuses: tuple[str, ...] = CURRENT_STATUSES,
              topic_id: str | None = None, project_id: str | None = None, updated_after: str | None = None,
              limit: int | None = None, offset: int = 0) -> list[MemoryItem]:
        """updated_at 내림차순(같으면 만든 순서의 역순). `topic_id`·`project_id`는 그 값과 같은 행만."""
        ...
    def count(self, *, kinds: tuple[str, ...] | None = None, statuses: tuple[str, ...] = CURRENT_STATUSES,
              topic_id: str | None = None, project_id: str | None = None) -> int: ...
    def sources(self, memory_id: str) -> tuple[MemorySource, ...]: ...
    def sources_of(self, memory_ids: list[str]) -> dict[str, tuple[MemorySource, ...]]:
        """여러 항목의 출처를 한 번에(없는 id는 빈 튜플)."""
        ...
    def links(self, memory_id: str) -> tuple[MemoryLink, ...]:
        """그 항목에서 나가거나 들어오는 연결 모두."""
        ...
    def link(self, from_id: str, to_id: str, relation: str, note: str = "") -> None:
        """같은 (from, to, relation)이 있으면 note만 바꾼다."""
        ...
    def history(self, memory_id: str) -> tuple[HistoryEntry, ...]:
        """오래된 판부터."""
        ...
    def delete(self, memory_id: str) -> None:
        """행을 실제로 지운다(출처·연결·이력 함께). 관리 끔의 삭제와 되돌리기에서만 쓴다. 사용자가 지우는 것은 `update(status=removed)`다."""
        ...
    def touch(self, memory_ids: list[str]) -> None:
        """사용 횟수 +1, 마지막 사용 시각 = 지금. 이력·version·updated_at은 바꾸지 않는다."""
        ...
    def match(self, terms: list[str], *, scores: dict[str, float] | None = None) -> dict[str, int]:
        """낱말마다 line·body·keywords에서 찾아 {기억 id: 맞은 낱말 수}를 돌려준다(상태·범위는 거르지 않는다, 대소문자 무시).
        세 글자 이상 낱말은 색인(`MATCH`, 낱말을 따옴표로 감싼 구문)으로, 세 글자 미만과 색인이 없을 때는 `LIKE`(와일드카드 이스케이프)로 찾는다."""
        ...
    def runs(self, limit: int) -> list[str]:
        """이력에 남은 정리 시간 실행 id(run_id가 "c_"로 시작), 최근 것부터."""
        ...
    def run_entries(self, run_id: str) -> tuple[HistoryEntry, ...]: ...
    def restore(self, entry: HistoryEntry, *, unmanaged: Collection[str] = ()) -> bool:
        """이력의 사진으로 그 항목을 되돌린다(snapshot이 None이면 항목을 지운다). 되돌릴 수 없으면 거짓이다."""
        ...
    def trim_history(self, keep_versions: int, keep_runs: int) -> int:
        """항목마다 최근 `keep_versions`판만 남기고, 최근 `keep_runs`개보다 오래된 실행의 run_id를 비운다. 지운 판 수를 돌려준다."""
        ...

    # 작업(`head_jobs`)
    def enqueue(self, kind: str, target: str = "", *, not_before: str | None = None, request_id: str | None = None,
                digest: str | None = None, earliest: bool = False) -> Job:
        """`request_id`가 없으면 같은 (kind, target)의 대기 작업에 합친다(있으면 그 작업의 not_before만 늦추고 그것을 돌려준다).
        `earliest`이면 실패 재시도 시각을 보존하고, 다른 대기 작업은 먼저 온 시각을 사용한다.
        `request_id`가 있고 이미 있으면 그 작업을 그대로 돌려준다(digest 비교는 부르는 쪽)."""
        ...
    def job(self, job_id: str) -> Job | None: ...
    def job_by_request(self, request_id: str) -> Job | None: ...
    def claim(self, *, prioritize_summary: Callable[[str], bool] | None = None) -> Job | None:
        """실행 시각에 도달한 작업 중 하나를 claim한다. 맨 앞의 연속 정리 작업만 우선 판정으로 순서를 바꿀 수 있다."""
        ...
    def finish(self, job_id: str, result: dict[str, Any] | None = None) -> None: ...
    def retry(self, job_id: str, error_code: str, not_before: str) -> None:
        """대기로 되돌린다(attempts는 그대로)."""
        ...
    def fail(self, job_id: str, error_code: str) -> None: ...
    def release(self, job_id: str) -> None:
        """실행 중이던 작업을 시도 수를 되돌려(attempts -1) 대기로 돌린다(Hermes 끊김·일시 정지)."""
        ...
    def requeue_running(self) -> int:
        """실행 중으로 남은 작업을 모두 대기로(플러그인 다시 시작). 돌린 수."""
        ...
    def requeue_failed(self) -> int:
        """실패로 남은 `summarize`·`consolidate` 기록을 지우고, 지운 `summarize`의 주제만 다시 대기로 넣는다(주제마다 하나). 넣은 주제 수."""
        ...
    def job_counts(self) -> dict[str, int]:
        """{"queued": n, "running": n, "failed": n}."""
        ...
    def trim_jobs(self, before: str) -> int:
        """`before`보다 먼저 끝난(done·failed) 작업 기록을 지운다. 지운 수."""
        ...

    # 헤드 세션 표시(`topic_sessions.head_*`)와 연결(`messages.head_route`·`head_brief`)
    def guide_gen(self) -> int:
        """마지막으로 맞춘 헤드 안내문 판 번호(`meta`의 `head_guide_gen`). 적힌 적이 없으면 0."""
        ...
    def reset_guides(self, gen: int) -> int:
        """모든 (주제, 직원) 세션의 헤드 주입 표시(안내·목차·기억별 턴·턴 번호)를 지우고 판 번호를 적는다(한 트랜잭션).
        다음 헤드 전달에 안내와 목차 전체가 다시 붙는다. 표시를 지운 세션 수."""
        ...
    def session_for(self, topic_id: str, profile: str) -> SessionFlags | None: ...
    def protected(self, key: str) -> bool:
        """개인 자료를 읽었다는 표시가 있는가. `key`는 `session.<세션 id>`나, 그런 세션이 있는 주제의 `topic.<주제 id>`다."""
        ...
    def hejo_candidates(self, query: str, limit: int = 100) -> list[ConvMessage]: ...
    def session_flags(self, topic_session_id: str) -> SessionFlags | None: ...
    def save_session_flags(self, flags: SessionFlags) -> None: ...
    def head_session(self, profile: str, hermes_session_id: str) -> SessionFlags | None:
        """그 프로필의 (주제, 직원) 세션 가운데 Hermes 세션 id가 같은 것."""
        ...
    def answering_turn(self, topic_session_id: str) -> AnsweringTurn | None:
        """그 세션에서 지금 실행 중인 전달(끼워 넣은 것 제외, 가장 먼저 시작한 것)과 그 전달이 답하는 사용자 글(없으면 None).
        사용자 글은 `messages` 행 그대로 읽는다(끝난 글 조건을 적용하지 않는다)."""
        ...
    def bound_message(self, delivery_id: str) -> tuple[str, int, str | None] | None:
        """그 전달이 답하고 있는 글의 (id, 순번, `written_by`). 그 답에 끼워 넣은 글이 하나라도 있거나(Hermes가 받았든 아니든 헤드가
        읽었는지 알 수 없다) 없는 전달이면 None."""
        ...

    def attachments_of(self, topic_id: str, attachment_ids: list[str]) -> list[dict[str, Any]]:
        """그 주제의 첨부 가운데 id가 맞는 것(`{id, name, mime, size, kind, path}`, 준 순서). 정리된 첨부는 빠진다."""
        ...

    # 헤드 저장소(`head_files`). 디스크는 `files.HeadFiles`가 맡는다
    def file_add(self, *, name: str, mime: str, size: int, kind: str, source: str, origin_topic_id: str | None = None,
                 origin_message_id: str | None = None, attachment_id: str | None = None) -> HeadFile: ...
    def file_get(self, file_id: str) -> HeadFile | None: ...
    def file_by_attachment(self, attachment_id: str) -> HeadFile | None: ...
    def files(self, limit: int) -> list[HeadFile]:
        """최근에 넣은 것부터 `limit`개."""
        ...
    def files_of_message(self, message_id: str) -> list[HeadFile]:
        """그 사용자 글의 첨부에서 들어온 파일(넣은 순서)."""
        ...
    def file_ids(self) -> set[str]: ...
    def file_delete(self, file_id: str) -> bool:
        """행을 지운다. 지웠으면 참."""
        ...
    def file_totals(self) -> tuple[int, int]:
        """(파일 수, 바이트 합)."""
        ...

    # 위임 기록(`head_delegations`)과 전달
    def delegation_add(self, *, head_profile: str, origin_topic_id: str, origin_message_id: str, origin_delivery_id: str,
                       origin_session_id: str, target_profile: str, target_topic_id: str, target_message_id: str,
                       target_delivery_id: str, created_topic: bool, digest: str, round: int) -> Delegation:
        """상태 `sent`로 한 건을 넣는다. 부르는 쪽의 트랜잭션 안에서 불린다(스스로 트랜잭션을 열지 않는다)."""
        ...
    def delegation(self, delegation_id: str) -> Delegation | None: ...
    def schedule_brief(self, message_id: str) -> str: ...
    def replace_schedule_brief(self, message_id: str, before: str, after: str) -> bool: ...
    def finance_delegation(self, profile: str, session: str) -> Delegation | None: ...
    def delegation_by_target(self, target_delivery_id: str) -> Delegation | None: ...
    def delegation_by_report(self, report_delivery_id: str) -> Delegation | None:
        """그 전달이 **지금** 보고 전달인 위임(옛 보고 전달은 찾지 않는다)."""
        ...
    def delegation_same(self, origin_delivery_id: str, digest: str) -> Delegation | None:
        """같은 원래 전달에서 같은 `digest`로 넘긴 위임(가장 먼저 만든 것)."""
        ...
    def delegations_linked(self, delivery_id: str) -> list[tuple[str, Delegation]]:
        """그 전달에 붙는 위임들: ("sent", 그 전달 중에 넘긴 것)을 만든 순서로, 이어서 ("report", 그 전달이 지금 보고 전달이고
        상태가 reporting·reported인 것)."""
        ...
    def delegations_open(self) -> list[Delegation]:
        """상태가 sent 또는 reporting인 위임(만든 순서)."""
        ...
    def waiting_on(self, topic_ids: list[str]) -> dict[str, list[dict[str, Any]]]:
        """원래 주제별로 헤드가 기다리는 직원(계약 5절 **WaitingOn**의 모양, 만든 순서). 기다리는 것이 없는 주제는 키가 없다.
        대상 전달이나 보고 전달이 아직 `queued`·`running`인 열린 위임만이다. 대상 주제가 원래 주제와 같은 위임은 뺀다."""
        ...
    def delegation_claim(self, delegation_id: str, report_delivery_id: str) -> bool:
        """sent → reporting(보고 전달을 적는다). sent가 아니면 아무것도 바꾸지 않고 거짓. 한 UPDATE이고 부르는 쪽 트랜잭션 안."""
        ...
    def delegation_swap(self, delegation_id: str, expected_report_delivery_id: str, new_report_delivery_id: str, *,
                        auto: bool) -> bool:
        """비교 후 교체(한 UPDATE, 부르는 쪽 트랜잭션 안): 상태가 reporting이고, 지금 보고 전달이 `expected…`이며, 그 전달(표
        `deliveries`)의 상태가 failed일 때만 지금 보고 전달을 새 것으로 바꾸고 참. `auto`면 `report_attempts`를 1 올리고,
        아니면(사용자의 다시 시도) `stopped_by_user`를 0으로 돌린다. 조건이 맞지 않으면 아무것도 바꾸지 않고 거짓."""
        ...
    def delegation_stop(self, report_delivery_id: str, stopped: bool = True) -> bool:
        """그 전달이 지금 보고 전달인 reporting 위임의 `stopped_by_user`를 적는다. 바꾼 행이 있으면 참."""
        ...
    def delegation_reported(self, delegation_id: str) -> bool:
        """reporting → reported(`reported_at`을 적는다). reporting이 아니면 거짓."""
        ...
    def delegation_skip(self, delegation_id: str) -> bool:
        """sent·reporting → skipped. 그 밖이면 거짓."""
        ...
    def delivery_state(self, delivery_id: str) -> tuple[str, str | None] | None:
        """전달의 (state, error_code). 없으면 None."""
        ...
    def reply_of(self, delivery_id: str) -> ReplyInfo | None:
        """끝난(done·failed) 전달의 결과. 본문은 그 전달의 답 글(`reply_message_id`)의 text. 끝나지 않았거나 없으면 None."""
        ...
    def waits(self, topic_ids: Iterable[str]) -> list[PendingWait]:
        """그 주제들에서 아직 답하지 않은 허락·질문(`pending`)을 (주제, 직원, 종류)로 묶은 것, 오래된 것부터. 범위는 거르지 않는다."""
        ...


# -- scope -------------------------------------------------------------------------------------------------------------
@dataclass(frozen=True)
class PurgePlan:
    delete_ids: tuple[str, ...]      # 그 직원에게서만 나온 기억(지운다)
    rebuild_topics: tuple[str, ...]  # 다른 직원과 섞인 주제(범위 밖 글을 빼고 다시 정리한다)


class ScopeP(Protocol):
    """`scope.Scope(mem)`가 구현한다. 관리 범위와 정리 담당을 결정한다. 역할 충돌은 서비스에서 받는다."""

    @property
    def approval_epoch(self) -> int: ...

    def head(self) -> str:
        """지금의 헤드 프로필("" = 미지정)."""
        ...
    def is_head(self, profile: str, topic_id: str) -> bool:
        """이 주제에서 이 직원이 헤드로 답하는가. 헤드 기억 블록과 도구 `hejo_head`는 이 판정이 참인 대화에만 들어간다."""
        ...
    def resolve_maintenance(self, admin, known: set[str], conflicts: set[str]) -> tuple[str, str | None]: ...
    def memory_profile(self) -> str:
        """정리 턴이 돌 프로필: `state.memory_profile`이 있으면 그것, 없으면 헤드. 헤드가 없으면 ""."""
        ...
    def assign(self, profile: str, memory_profile: str) -> HeadState:
        """지정을 저장하고 revision을 1 올린다(검증은 부르는 쪽). 정리 담당이 바뀌면 정리 세션 표시와 정리 담당 관련 일시 정지를 지운다.
        헤드에서 내려온 직원이 관리 끔이면 그 직원이 출처에 낀 구역 소속도 지운다."""
        ...
    def is_managed(self, profile: str) -> bool:
        """그 직원의 헤드 관리가 켬인가(행이 없으면 켬). 헤드 자신은 늘 켬이다."""
        ...
    def set_managed(self, profile: str, managed: bool) -> None:
        """끄면 같은 트랜잭션에서 그 직원이 출처에 낀 구역 소속을 지운다. 정리 작업보다 먼저 다시 켜도 되살아나지 않는다."""
        ...
    def in_scope(self, message: ConvMessage) -> bool:
        """직원 답은 답한 직원이 관리 켬일 때만, 사용자 글은 받는 직원 가운데 관리 켬이 하나라도 있을 때만 참."""
        ...
    def filter(self, messages: list[ConvMessage]) -> list[ConvMessage]: ...
    def source_profiles(self, messages: list[ConvMessage]) -> tuple[str, ...]:
        """범위 안 메시지의 답한 직원과 받는 직원 가운데 관리 켬인 직원(중복 없이, 정렬)."""
        ...
    def managed_parts(self, source: MemorySource) -> tuple[MemorySource, ...]:
        """그 출처 범위에서 관리 밖의 글(끈 직원의 답, 끈 직원에게만 보낸 사용자 글)을 뺀 이어진 조각들. 관련 직원은 그대로 둔다.
        범위의 글이 지워졌거나 남는 글이 없으면 받은 범위 하나다."""
        ...
    def visible(self, item: MemoryItem, sources: tuple[MemorySource, ...]) -> bool:
        """그 기억을 헤드에게 보여도 되는가: 출처의 관련 직원이 모두 관리 켬이고 상태가 `removed`가 아니다.
        (관리를 끈 직후 purge가 끝나기 전에도 바로 빠지게 하는 판정)"""
        ...
    def dev_zone(self, item: MemoryItem, sources: tuple[MemorySource, ...], links: DevLinks | None, *, by: str | None = None,
                 marked: bool | None = None) -> str | None:
        """그 기억이 「HEJO 개발」 구역 안이면 None, 아니면 이유 하나(`ZONE_REASONS`에서 먼저 나오는 것). 팀장 쪽 판정은 이것 하나다.
        `by` 없이 부르면 저장된 소속을 검사하고, `by`(`ZONE_ROUTES`)를 주면 그 길로 지금 넣어도 되는지 본다. `marked`는 쓴 쪽의
        "개발 이야기만 담았다"는 표시이고 `note`·`auto`에 필요하다. `links`가 None이면 언제나 구역 밖이다."""
        ...
    def links(self) -> DevLinks | None:
        """조립이 넣어 준 함수(`dev_links`)로 읽은 지금의 연결. 함수가 없거나 읽지 못했으면 None(모두 구역 밖)."""
        ...
    def source_text_ok(self, source: MemorySource, links: DevLinks | None) -> bool:
        """그 출처 범위의 원문을 팀장에게 줄 수 있는가: 남아 있는 글이 모두 HEJO 개발의 팀장 대화 글일 때만. 관제실 글은 언제나 거짓."""
        ...
    def lead_texts(self, messages: list[ConvMessage], links: DevLinks | None) -> list[ConvMessage]:
        """팀장 대화의 글 가운데 그 대화의 팀장이 원문을 읽어도 되는 것. 팀장이 쓴 글과 직접 받은 글은 그대로이고, 나머지는 기억의
        출처(`dev_zone`)와 같은 판정으로 뺀다. 글의 본문은 보지 않는다."""
        ...
    def private_answers(self, topic_id: str, profile: str) -> bool:
        """그 주제에서 그 직원이 한 답이 개인 자료 보호 상태인가. `dev_zone`과 `lead_texts`가 직원의 답에 쓰는 보호 판정이고, 관리
        여부는 묻지 않는다. 다만 그 세션이 없거나(주제가 지워짐) 판정할 곳이 없으면 여기서는 참이다."""
        ...
    def purge_plan(self, profile: str) -> PurgePlan:
        """그 직원이 출처에 든 기억을 나눈다: 출처의 관련 직원이 그 직원뿐이면 삭제, 다른 직원도 있으면 그 주제를 다시 정리."""
        ...


# -- 그 밖의 형제 모듈 인터페이스 --------------------------------------------------------------------------------------
class SearchP(Protocol):
    """`search.Search(mem, scope)`."""

    def usage(self) -> dict[str, int]: ...

    def search(self, query: str, *, kind: str | None = None, include_old: bool = False, limit: int | None = None,
               touch: bool = True, topic_id: str | None = None, recall_topic_id: str | None = None) -> list[MemoryItem]:
        """범위 안(`scope.visible`)의 항목을 계약 6절 순위로. 자동 주입은 현재 결과가 없을 때만 보관까지,
        `include_old`면 보관·대체 항목도. `touch`면 결과 항목의 사용 횟수를 올린다. 빈 질의는 빈 결과."""
        ...


class WorkerP(Protocol):
    """`worker.Worker(mem, scope, runner, summarizer=..., clock=...)`."""

    def notify(self, topic_id: str) -> None:
        """직원 답이 끝났다. 미처리 입력의 첫 시각을 기준으로 자동 정리 작업을 합친다."""
        ...
    def input_saved(self, message_id: str) -> None:
        """새 사용자 글의 저장 직후 자동 정리를 등록한다. 긴급 입력이면 대기 중인 작업기를 깨운다."""
        ...
    def request_rebuild(self, scope: str, topic_id: str | None, request_id: str, digest: str) -> Job: ...
    def request_purge(self, profile: str) -> Job: ...
    def request_backfill(self) -> Job: ...
    async def call_model(self, prompt: str, *, previous_prompt: str | None = None, topic_ids: Collection[str] = (),
                         epoch: int | None = None) -> str: ...
    async def run_once(self) -> bool:
        """지금 처리할 수 있는 작업 하나를 처리한다. 한 일이 있으면 참."""
        ...
    async def drain(self, limit: int = 100) -> int:
        """처리할 것이 없을 때까지 `run_once`(시험·수동 실행). 처리한 수."""
        ...
    def start(self) -> None: ...
    async def stop(self) -> None: ...


class ConsolidatorP(Protocol):
    """`consolidate.Consolidator(mem, scope, model, clock=...)`."""

    def due(self) -> bool:
        """자동 실행 조건: 헤드 지정, 마지막 실행 뒤 HEAD_CONSOLIDATE_INTERVAL_HOURS 경과, 마지막 전달 뒤 HEAD_CONSOLIDATE_IDLE_MINUTES 경과."""
        ...
    def discard_resummary(self) -> None:
        """중지할 때 미완료 재요약을 버린다."""
        ...
    async def run(self, *, dry_run: bool = False, auto: bool = False) -> dict[str, Any]:
        """보고 `{"run_id": str, "dry_run": bool, "changes": [{"action": str, "memory_id": str|None, "kind": str, "line": str}]}`.
        `dry_run`이면 아무것도 바꾸지 않는다(모델 단계의 물음은 보낼 수 있다). 모델 단계가 실패하면 `ModelError`·`FormatError`를 그대로 올린다."""
        ...
    def revert(self, run_id: str) -> dict[str, Any]:
        """그 실행 전으로 되돌린다. `{"run_id": str, "reverted": n}`. 되돌릴 수 없는 id면 `KeyError`."""
        ...


class ConnectorP(Protocol):
    """`connect.Connector(mem, scope, send, finance_lead=...)`."""

    def connect(self, flags: SessionFlags, *, profile: str, topic_id: str | None = None, project_id: str | None = None,
                title: str | None = None, memory_ids: tuple[str, ...] = (), note: str = "",
                instruction: str | None = None, file_ids: tuple[str, ...] = (), photo: bool = False) -> ConnectResult:
        """거절은 `Refused`."""
        ...
    def schedule(self, flags: SessionFlags, desk: ScheduleP, action: str, **kwargs: Any) -> dict[str, Any] | None:
        """금융 예약이면 위임 접수 또는 겸임 처리 결과를 준다. 일반 예약이면 None."""
        ...


class DevP(Protocol):
    """개발 작업 서비스의 헤드 쪽 어댑터(조립이 만든다). 행에는 `flight`가 붙어 있다. 거절은 `errors.ApiError`."""

    def is_lead(self, profile: str) -> bool:
        """`connect` 대신 `dev_*`로만 맡길 개발팀장인가. 개발실이 없거나 팀장이 지정되지 않았으면 거짓."""
        ...
    def branch(self, profile: str, topic: str, **fields) -> dict[str, Any]:
        ...

    def branch_list(self, profile: str, topic: str) -> list[dict[str, Any]]:
        ...

    def jobs(self, head_topic_id: str) -> list[dict[str, Any]]:
        """그 헤드 주제의 짝 또는 후보. 짝의 푸시를 보여 준 승인 기록이 지금 유효하면 그 행에 `offer`로 붙는다."""
        ...
    def start(self, *, head_profile: str, head_topic_id: str, origin_key: str, title: str, instruction: str,
              start: bool | dict[str, Any] = True) -> dict[str, Any]:
        """`start`: `True`는 개발 기본값, 객체는 이 개발에서만 바꿀 항목, `False`는 시작 카드. 내용은 개발 작업 서비스가 검사하고,
        그 까닭으로 거절하면 상세의 `head`가 `start`다."""
        ...
    def tell(self, *, head_profile: str, head_topic_id: str, origin_key: str, instruction: str,
             topic_id: str | None = None) -> dict[str, Any]: ...
    def close(self, *, head_topic_id: str, origin_key: str, topic_id: str | None = None,
              force: bool = False) -> dict[str, Any]: ...

    def ship(self, turn: ShipTurn, do: str, approval_id: str) -> dict[str, Any]:
        """푸시 요청 하나. 실행이 아니라 사용자 기기의 서명을 기다리는 요청이다. 거절의 문장은 헤드에게 그대로 간다.
        `approval_id`가 빈 글이면 유효하지 않은 기록과 같다(다시 검사해 보여 주고 거절한다)."""
        ...


SCHEDULE_UNSET = object()  # schedule_change의 start 생략. None은 시작 기준을 지운다.
INTERNAL_NAME = "hejo-recall"
INTERNAL = f"이름이 {INTERNAL_NAME}로 시작하는 예약은 HEJO가 쓰는 것이라 만들거나 바꾸거나 지울 수 없습니다."


def check_schedule_name(name: str) -> None:
    """위임을 접수하기 전과 예약을 실행하기 전에 같은 이름 규칙을 적용한다."""
    if name.lower().startswith(INTERNAL_NAME):
        raise Refused(INTERNAL)


class ScheduleP(Protocol):
    """Hermes 예약의 헤드 쪽 창구(`head_schedule.HeadSchedule`). 행은 계약 1.9.1절의 모양 그대로이고 거절은 `Refused`다.
    막히는 호출이라 도구 스레드에서만 부른다. 턴 조건과 관리 범위는 부르는 쪽(도구)이 먼저 본다."""

    def staff(self) -> list[str]:
        """Hermes에 있는 직원(내부 프로필 제외)."""
        ...
    def jobs(self, profiles: list[str], *, here: str) -> list[dict[str, Any]]: ...
    def job(self, profile: str, job_id: str, *, here: str) -> dict[str, Any]: ...
    def is_finance(self, profile: str, job_id: str) -> bool: ...
    def finance_topic(self, profile: str, job_id: str) -> str | None: ...
    def finance_version(self, profile: str, job_id: str) -> str: ...
    def validate_schedule(self, *, when: str | None = None, start: Any = SCHEDULE_UNSET,
                          profile: str | None = None, job_id: str | None = None) -> None: ...
    def add(self, *, origin_key: str, profile: str, topic_id: str, name: str, prompt: str, when: str, here: str,
            start: str | None = None, finance: bool = False) -> dict[str, Any]:
        """`origin_key`는 헤드가 답하고 있는 사용자 글의 id. 같은 글의 같은 내용이면 이미 만든 예약을 돌려준다."""
        ...
    def change(self, profile: str, job_id: str, *, here: str, name: str | None = None, prompt: str | None = None,
               when: str | None = None, start: Any = SCHEDULE_UNSET, topic_id: str | None = None,
               to_profile: str | None = None, finance: bool = False) -> dict[str, Any]: ...
    def pause(self, profile: str, job_id: str, *, here: str, finance: bool = False) -> dict[str, Any]: ...
    def resume(self, profile: str, job_id: str, *, here: str, finance: bool = False) -> dict[str, Any]: ...
    def run(self, profile: str, job_id: str, *, here: str, finance: bool = False) -> dict[str, Any]: ...
    def stop(self, profile: str, job_id: str, reason: str, *, here: str) -> dict[str, Any]: ...
    def remove(self, profile: str, job_id: str, *, here: str, finance: bool = False) -> dict[str, Any]: ...


class SettingsP(Protocol):
    """HEJO 설정의 헤드 쪽 창구(`head_settings.desk.SettingsDesk`). 거절은 `Refused`다. 서버의 이벤트 루프를 기다리는 막히는 호출이라
    도구 스레드에서만 부른다. 턴 조건은 부르는 쪽(도구)이 먼저 본다. 행은 계약 1.9.1절 **설정 다루기**의 모양 그대로다."""

    def list(self, *, topic_id: str, area: str | None = None, profile: str | None = None,
             project_id: str | None = None) -> list[dict[str, Any]]:
        """`topic_id`는 헤드가 답하고 있는 주제. 대상을 안 주면 그 주제와 그 프로젝트, 헤드 자신을 본다."""
        ...
    def set(self, *, head_profile: str, topic_id: str, delivery_id: str, origin_key: str, key: str, value: Any,
            profile: str | None = None, project_id: str | None = None,
            target_topic_id: str | None = None) -> dict[str, Any]:
        """`topic_id`·`delivery_id`·`origin_key`는 헤드가 답하고 있는 주제·전달·사용자 글. 같은 글의 같은 부탁이면 처음 행을 돌려준다."""
        ...
    def open(self, *, screen: str, topic_id: str, origin_key: str) -> dict[str, Any]: ...


class SmsP(Protocol):
    """문자의 헤드 쪽 창구(`sms.desk.SmsDesk`). 거절은 `Refused`이고 문장은 그대로 헤드에게 간다. 도우미를 기다리는 막히는 호출이라 도구
    스레드에서만 부른다. 턴 조건은 부르는 쪽(도구)이 먼저 본다. `wake_id`는 문자 알림 턴이면 그 깨우기 id(`swk_…`), 아니면 None이고,
    있으면 그 알림에 든 대화만 받는다. 행은 계약 1.9.1절 **문자 다루기**의 모양 그대로다."""

    def chats(self, *, query: str | None, unread: bool, limit: int) -> list[dict[str, Any]]: ...
    def read(self, *, chat_id: int, limit: int, before: int | None, wake_id: str | None) -> list[dict[str, Any]]: ...
    def search(self, *, query: str, limit: int) -> list[dict[str, Any]]: ...
    def send(self, *, head_profile: str, topic_id: str, delivery_id: str, origin_key: str, wake_id: str | None,
             chat_id: int | None, to: str | None, text: str) -> dict[str, Any]:
        """카드만 만든다: `{"card_id", "state"}`. `origin_key`는 사용자 글의 id, 문자 알림 턴이면 깨우기 id(다시 하는 알림은 받는 쪽이 처음 id로 바꾼다)."""
        ...
    def remind(self, *, chat_id: int, message_id: int, remind_at: str | None, wake_id: str | None) -> dict[str, Any]:
        """`remind_at`은 도구가 UTC로 바꾼 시각(`format_ts` 모양). `wake_id`가 없으면 사용자가 부탁한 것이다."""
        ...


class FileStoreP(Protocol):
    """`files.HeadFiles(mem, root, private_root)`: 헤드 저장소의 디스크 쪽. `root`는 저장소 폴더, `private_root`는 플러그인 개인
    폴더(`$HERMES_HOME/hejo_app`, 이 안의 경로는 `save`가 거절한다)."""

    def register_upload(self, topic_id: str, message_id: str, attachments: list[dict[str, Any]]) -> tuple[list[HeadFile], list[str]]:
        """헤드가 받은 사용자 글의 첨부(`{id, name, mime, size, kind, path}`)를 저장소에 사본으로 넣는다. 이미 넣은 첨부는 그
        파일을 돌려준다. (들어간 파일들, 한도 때문에 못 들어간 이름들). 예외를 내지 않는다."""
        ...
    def save(self, path: str, name: str | None) -> HeadFile:
        """헤드가 만든 파일을 저장소에 넣는다. 거절은 `Refused`(아무것도 남기지 않는다)."""
        ...
    def list(self) -> list[HeadFile]:
        """최근 것부터 `HEAD_FILES_LIST_MAX`개. 디스크에 파일이 없는 행은 뺀다."""
        ...
    def delete(self, file_id: str) -> bool: ...
    def path(self, file_id: str) -> Any:
        """그 파일의 디스크 경로(`pathlib.Path`). 행이나 파일이 없으면 `Refused`. 통합 코드(사본 만들기)만 쓴다."""
        ...
    def get(self, file_id: str) -> HeadFile:
        """행과 디스크 파일이 모두 있는 파일. 없으면 `Refused`."""
        ...
    def read(self, file_id: str) -> tuple[str, bytes]:
        """(이름, 내용). 없거나 답에 붙일 수 있는 크기를 넘으면 `Refused`."""
        ...
    def note(self, message_id: str, missed: tuple[str, ...] = ()) -> str:
        """헤드 전달 맥락에 붙일 저장소 줄(`HEAD_FILES_MARKER`로 시작). 그 글에서 들어온 파일도 못 들어간 것도 없으면 ""."""
        ...
    def sweep(self) -> int:
        """행 없는 디스크 파일을 지운다. 지운 수."""
        ...


class RelayP(Protocol):
    """`relay.Relay(mem, scope, post, mask)`: 자동 보고의 판정·글·복구. `post`는 `RelayPoster`, `mask`는 비밀 값 가림 함수."""

    def completed(self, delivery_id: str) -> None:
        """전달 하나가 끝났다(done·failed). 위임의 대상 전달이면 보고를 만들고(또는 건너뛰고), 지금 보고 전달이 done이면
        reported로 닫는다. 그 밖의 전달이면 아무것도 하지 않는다. 예외를 내지 않는다."""
        ...
    def catch_up(self) -> int:
        """시작 복구(`engine.recover` 뒤). 저장된 상태만 보고 판단한다. 새로 만든 보고 전달 수."""
        ...
    def retry(self, delegation_id: str, old_delivery_id: str) -> "str | None":
        """사용자의 다시 시도: 건너뛰기 조건이면 skipped로 닫고 None, 아니면 옛 보고 전달을 새 것으로 바꾼 id(못 바꾸면 None)."""
        ...
    def stopped(self, delivery_id: str, stopped: bool = True) -> None:
        """사용자가 그 전달을 중단하려 한다(거짓이면 중단 실패로 되돌림). 보고 전달이 아니면 아무것도 하지 않는다."""
        ...
    def text(self, delegation_id: str) -> str | None:
        """보고 턴의 글(`HEAD_RELAY_MARKER`로 시작). 만들 수 없으면 None."""
        ...
    def links(self, delivery_id: str) -> list[DelegationLink]: ...


# -- 응답 모양(계약 6절과 같다. `api_ops`·통합 코드·계약 예시·HejoCore가 이 모양을 쓴다) --------------------------------
# GET /head, PUT /head  →  Head
#   {"profile": str, "memory_profile": str, "revision": int, "tool": "ready"|"unsupported",
#    "memory": {"items": int, "queued": int, "failed": int, "last_summary_at": ts|null, "last_consolidated_at": ts|null,
#               "gen": int, "paused": bool, "pause_reason": str|null}}
#   PUT 본문 {"profile": str, "revision": int, "memory_profile"?: str}  (memory_profile을 빼면 지금 값을 유지)
#   오류: 404 profile_not_found, 409 revision_conflict, 409 role_conflict, 400 invalid_request
# GET /head/scope  →  {"agents": [{"profile": str, "display_name": str, "managed": bool, "head": bool}]}
# PUT /head/scope/{agent_profile} 본문 {"managed": bool}  →  {"profile": str, "display_name": str, "managed": bool, "head": bool}
#   오류: 404 profile_not_found, 409 head_scope_conflict
# GET /head/memory?kind=&topic_id=&q=&status=&limit=&offset=  →  {"items": [Memory], "total": int, "limit": int, "offset": int}
#   status: "current"(기본) | "all"(보관·대체 포함). removed는 나오지 않는다. q가 있으면 검색 순위, 없으면 최근 갱신 순.
# Memory = {"id","kind","line","body","keywords":[str],"project_id":str|null,"topic_id":str|null,"sensitive":bool,"status",
#           "valid_from":ts|null,"valid_to":ts|null,"superseded_by":str|null,"user_confirmed":bool,"use_count":int,
#           "last_used_at":ts|null,"version":int,"gen":int,"created_at":ts,"updated_at":ts}
# GET /head/memory/{memory_id}  →  Memory + {"sources": [{"topic_id","seq_from","seq_to","profiles":[str]}],
#           "links": [{"from_id","to_id","relation","note"}], "history": [{"version":int,"run_id":str|null,"reason":str,"created_at":ts}]}
# PATCH /head/memory/{memory_id} 본문 {"line"?: str, "body"?: str, "keywords"?: [str]} (하나 이상)  →  Memory 상세(user_confirmed=true)
#   오류: 404 memory_not_found, 422 invalid_memory(모르는 필드·빈 line·형이 틀림·한도 초과)
# DELETE /head/memory/{memory_id}  →  {"id": str, "status": "removed"}
# POST /head/memory/rebuild 본문 {"scope": "all"|"topic"|"outdated", "topic_id"?: str, "request_id": str}
#   →  202 {"job": {"id","kind","target","state","attempts","error_code":str|null,"created_at","updated_at"}}
#   같은 request_id·같은 본문은 같은 job, 다른 본문은 409 request_conflict. scope=topic은 topic_id 필수(없는 주제는 404 topic_not_found).
#   헤드 미지정이면 409 head_not_assigned.
# POST /head/memory/consolidations 본문 {"dry_run"?: bool}  →  {"run_id","dry_run","changes":[{"action","memory_id":str|null,"kind","line"}]}
# POST /head/memory/consolidations/{run_id}/revert  →  {"run_id": str, "reverted": int}   오류: 404 consolidation_not_found
# GET /hire-template, PUT /hire-template 본문 {"profile": str}  →  {"profile": str}
#   오류: 404 profile_not_found, 409 role_conflict
# Message.route (연결된 글에만):  {"head_profile": str, "origin_topic_id": str, "origin_message_id": str}
#
# 도구 hejo_head 결과(JSON 문자열): {"ok": true, "rows": [...]} | {"ok": false, "error": "짧은 한국어 사유"}
#   index   → rows: [{"type":"project","project_id","name","line"} | {"type":"topic","topic_id","project_id","code","title","line","agents":[str]}
#                    | {"type":"agent","profile","projects":[project_id]}]
#   search  → rows: [{"memory_id","kind","line","topic_id","project_id","status","updated_at"}]
#   read    → memory_id: rows [{"memory_id","kind","line","body","keywords","status","sources":[…],"links":[…]}]
#             topic_id:  rows [{"seq","author":"user"|프로필,"text","created_at"}] (범위 안 글만, HEAD_READ_MAX_CHARS)
#   connect → rows: [{"topic_id","message_id","profile","created_topic":bool}]
#             (V7.7) 인자에 instruction?(헤드가 쓴 지시문), file_ids?(저장소 파일 id들)
#   files       → rows: [{"file_id","name","mime","size","source":"upload"|"head","created_at"}] (경로 없음)
#   file_save   → {path, name?}  rows: [파일 행 하나]
#   file_delete → {file_id}      rows: [{"file_id","status":"deleted"}]
#   dev_list  → {}  rows: [{"topic_id","flight","title","state","attention","stage","status","hold":문장|null,"updated_at","linked":bool,
#                         "ended":bool,"offer"?:{"approval_id","commit","branch","shown_at"}}]
#   dev_start → {title, instruction, start?}  rows: [{"topic_id","flight","title","created":bool,"start":시작할 값|null}]
#   dev_tell  → {instruction, topic_id?}  rows: [{"topic_id","flight","title","reopened":bool}] (topic_id는 팀장 대화 주제)
#   dev_close → {topic_id?, force?}  rows: [{"topic_id","flight","title","closed":bool,"reason":str|null}]
#   dev_ship  → {do, approval_id}  rows: [{"state":"waiting","approval_id","flight","title","commit","branch"}]와 최상위 note(아직 푸시 전)
#   note    → rows: [{"memory_id","kind","line"}]
#   forget  → rows: [{"memory_id","status":"removed"}]
