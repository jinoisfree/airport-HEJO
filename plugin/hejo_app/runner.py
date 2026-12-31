"""계약 2절: 플러그인 ↔ Hermes 인터페이스. 플러그인의 나머지 코드는 Hermes를 직접 import하지 않고
이 모듈의 `HermesRunner`·`HermesAdmin`·`CustomerSessionReader`만 쓴다. 실제 구현은 `adapter.py`·`hermes_admin.py`·`customer_reader.py`
(연결 계층 `hermes_gateway.py`, 지연 import), 시험용은 `tests/fake_hermes.py`."""

from __future__ import annotations

from dataclasses import dataclass, field
from typing import Any, AsyncIterator, Callable, Literal, Protocol, Sequence

ApprovalChoice = Literal["once", "session", "always", "deny"]


class HermesUnavailable(Exception):
    """Hermes에 연결하지 못함 → 전달 `failed`(`hermes_unavailable`), HTTP 503."""

    reason: str | None = None  # 로그용 사유 코드(원인 예외의 클래스 이름). 값·경로는 담지 않는다


class HermesError(Exception):
    """Hermes가 오류로 응답함 → 전달 `failed`(`hermes_error`), HTTP 502."""

    reason: str | None = None  # 로그용 사유 코드(원인 예외의 클래스 이름). 값·경로는 담지 않는다


class HermesConfirmationRequired(HermesError):
    """Hermes가 변경에 확인을 요구함(비싼 모델 등). `str(exc)`가 Hermes가 준 확인 문구다. HTTP 409 `confirmation_required`."""


class HermesUnsupported(HermesError):
    """선택 표면(Hermes 메서드 장부 `undecided`)이 이 Hermes에 없음(`-32601`). 그 기능만 '이 Hermes에서 지원 안 함'(HTTP 502
    `hermes_error`)으로 끝나고 다른 기능은 영향이 없다(계약 1.1절)."""


class HermesProfileExists(HermesError):
    """같은 이름의 프로필이 이미 있음(고용). HTTP 409 `profile_exists`."""


class NotSubmitted(HermesError):
    """이어 들으려던 전달(`TurnRequest.resumed`)을 Hermes가 받은 적이 없음. 엔진은 이때만 같은 번호로 처음부터 보낸다."""


@dataclass(frozen=True)
class HermesProfile:
    name: str
    display_name: str
    role: str | None = None
    model: str | None = None


@dataclass(frozen=True)
class OpenedSession:
    hermes_session_id: str  # 저장용 id(Hermes `stored_session_id`)


@dataclass(frozen=True)
class SessionRef:
    profile: str
    hermes_session_id: str


@dataclass(frozen=True)
class SteerRef(SessionRef):
    """엔진이 끼워 넣기를 요청한 차례. 일반 답은 전달 번호, 자동 후속 답은 Hermes 접수 번호로 확인한다."""

    delivery_id: str
    admission_id: str | None = None
    redirect: bool = False


@dataclass(frozen=True)
class RunnerAttachment:
    """전달에 붙일 첨부 하나. `path`는 플러그인 개인 칸의 파일 경로(어댑터가 읽어 Hermes에 보낸다)."""

    kind: Literal["image", "file"]
    name: str
    mime: str
    path: str


@dataclass(frozen=True)
class TurnRequest:
    session: SessionRef
    delivery_id: str
    text: str
    context_block: str | None = None
    attachments: tuple[RunnerAttachment, ...] = ()
    voice_turn: bool = False  # 빠른 음성 답(계약 1.5절 **음성 턴**). 참일 때만 `prompt.submit`에 싣는다
    resumed: bool = False  # 다시 시작하기 전에 낸 전달. 보내지 않고 그 번호를 찾아 이어 듣는다. 없으면 `NotSubmitted`
    before_submit: Callable[[], None] | None = None


@dataclass(frozen=True)
class ModelRef:
    provider: str
    id: str


@dataclass(frozen=True)
class RunnerSettings:
    model: ModelRef | None = None
    reasoning: Literal["low", "medium", "high", "max"] | None = None
    yolo: bool | None = None
    inherited_model: bool = False  # 직원 기본값 복귀가 실패하면 엔진이 그 턴의 전송을 막는다


@dataclass(frozen=True)
class AppliedItem:
    applied: bool
    reason: str | None = None


@dataclass(frozen=True)
class AppliedSettings:
    """항목마다 `applied`와 `reason`(전달하지 않은 항목은 `None`)."""

    model: AppliedItem | None = None
    reasoning: AppliedItem | None = None
    yolo: AppliedItem | None = None


@dataclass(frozen=True)
class ModelOption:
    provider: str
    id: str
    label: str
    context_window: int | None = None
    provider_name: str = ""
    current: bool = False
    subscription_route: bool = False
    external: bool = False  # 외부 실행기로 도는 제공자(도구 제한을 따르지 않는다). 시크릿 대화에서 고를 수 없다


@dataclass(frozen=True)
class Toolset:
    name: str
    configured: bool
    enabled: bool


@dataclass(frozen=True)
class Skill:
    name: str
    enabled: bool = True
    description: str = ""


@dataclass(frozen=True)
class AgentConfigSnapshot:
    """한 프로필의 디스크 설정에서 7단계(설정 창)가 쓰는 부분. `model`은 없으면 `None`, `reasoning`은 `agent.reasoning_effort`
    (비었으면 `None`), 승인은 Hermes가 정규화한 값(`manual`·`smart`·`off`)과 초 단위 시간 제한이다. 질문 대기 시간과 그 값을 고칠
    설정 키는 `read_question_timeout`의 값이다."""

    model: ModelRef | None
    reasoning: str | None
    approvals_mode: str
    approvals_timeout: int
    question_timeout: int
    question_timeout_key: tuple[str, str]


DEFAULT_QUESTION_TIMEOUT = 90        # Hermes 기본값(config_defaults `agent.clarify_timeout`, 초)


def read_question_timeout(config: dict[str, Any]) -> tuple[int, tuple[str, str]]:
    """직원이 질문의 답을 기다리는 시간(초, 0은 제한 없음)과 그 값이 적히는 설정 키. Hermes `approval/clarify_gateway.py`의
    `resolve_clarify_timeout`과 같은 규칙이다: 옛 키 `clarify.timeout`이 있으면 그 값, 없으면 `agent.clarify_timeout`."""
    clarify, agent = (s if isinstance(s, dict) else {} for s in (config.get("clarify"), config.get("agent")))
    key, raw = ("clarify", "timeout"), clarify.get("timeout")
    if raw is None:
        key, raw = ("agent", "clarify_timeout"), agent.get("clarify_timeout", DEFAULT_QUESTION_TIMEOUT)
    try:
        return max(int(raw), 0), key
    except (TypeError, ValueError, OverflowError):
        return DEFAULT_QUESTION_TIMEOUT, key


# TurnEvent는 `type`으로 구분하는 dict이다(계약 2절 표):
#   started | delta{text} | interim{text} | approval{request_id, tool_name, command, description, pattern_key, offers}
#   | question{request_id, questions[{qid, question, choices, multi_select}]}
#   | request_cancelled{request_id, reason} | usage{used, limit}
#   | activity{key, kind: tool|skill|thinking, name, context, state: running|done|failed}
#   | completed{status, text, error, usage, tokens}  (tokens: 이 턴이 쓴 토큰, 정수 또는 None. 계약 2절 '턴 토큰 측정')
TurnEvent = dict[str, Any]


@dataclass(frozen=True)
class AutoTurn:
    """백그라운드 작업이 끝나 Hermes가 스스로 시작한 차례(계약 2절 **자동 차례**).

    `after`는 이 차례 바로 앞에 Hermes가 실행한 HEJO 전달 id(모르면 `None`). `events`는 `run_turn`과 같은 사전이고 어떻게 끝나든
    `completed`(tokens 포함) 하나로 끝난다. 한 번만 읽는다. `at`은 대화 기록에서 찾은 이미 끝난 차례의 끝난 시각(epoch 초)이고 지금 도는
    차례는 `None`이다."""

    session: SessionRef
    after: str | None
    events: AsyncIterator[TurnEvent]
    at: float | None = None
    admission_id: str | None = None
    input_id: str | None = None


class HermesRunner(Protocol):
    # 선택: 자동 차례가 시작되면 **연결 스레드에서** 부른다(막지 않아야 한다). 없는 구현은 `hasattr`로 가린다.
    auto_turn_listener: Callable[[AutoTurn], None] | None

    def watch_sessions(self, refs: list[SessionRef]) -> None:
        """쉬는 세션의 자동 차례를 듣기 시작한다. 기다리지 않고, 실패해도 예외를 내지 않는다(선택)."""
        ...

    def list_profiles(self) -> list[HermesProfile]: ...

    def open_session(
        self, profile: str, *, idempotency_key: str, title: str | None = None, cwd: str | None = None,
        toolsets: Sequence[str] | None = None,
    ) -> OpenedSession:
        """`toolsets`가 `None`이 아니면 그 도구만 갖는 시크릿 세션이다(고르는 규칙은 `secret.toolsets`). 다른 대화의 검색에 나오지 않는다. 이 Hermes가
        도구 제한이나 세션 지우기를 지키지 못하면 열지 않고 `HermesUnsupported`를 올린다."""
        ...

    def delete_sessions(self, profile: str, session_ids: Sequence[str]) -> list[str]:
        """HEJO가 연 시크릿 세션을 Hermes에서 지우고, 아직 지우지 못한 id를 돌려준다. 이미 없는 세션은 지운 것이다."""
        ...

    def clear_deleted(self, profile: str) -> None:
        """Hermes가 지운 세션마다 남기는 자취 가운데 7일이 지난 것을 정리한다. 세션은 지우지 않는다."""
        ...

    def run_turn(self, request: TurnRequest) -> AsyncIterator[TurnEvent]: ...

    def respond_approval(self, session: SessionRef, request_id: str, choice: ApprovalChoice) -> None: ...

    def answer_question(self, session: SessionRef, request_id: str, answers: dict[str, str | None]) -> None: ...

    def apply_settings(self, session: SessionRef, settings: RunnerSettings) -> AppliedSettings: ...

    def interrupt(self, session: SessionRef) -> None: ...

    def steer(self, session: SessionRef, text: str, attachments: tuple[RunnerAttachment, ...] = (),
              sending: Callable[[], None] = lambda: None) -> None:
        """진행 중인 차례에 글을 끼워 넣는다. `sending`은 첨부까지 준비하고 보내기 직전에 한 번 부른다."""
        ...

    def set_cwd(self, session: SessionRef, path: str) -> None:
        """쉬고 있는 세션의 작업 폴더를 옮긴다(Hermes `session.mutate operation=workspace`). 진행 중이면 Hermes가 거절한다."""
        ...

    def compress(self, session: SessionRef) -> dict[str, int | None] | None:
        """세션 대화를 압축한다. 압축했으면 `{used, limit}`(모르면 값이 `None`), Hermes가 압축하지 않았으면(중단·잠금) `None`."""
        ...

    def list_models(self, profile: str) -> list[ModelOption]: ...


# 헤드 음성대화가 읽고 쓰는 Hermes 설정 값의 전부(계약 6절 "헤드 음성대화")
VOICE_CONFIG_PATHS = (
    "voice.gpt_live.auth", "voice.gpt_live.voice", "voice.gpt_live.instructions",
    "auxiliary.voice_chat.provider", "auxiliary.voice_chat.model",
)


def voice_config_values(config: Any) -> dict[str, Any]:
    """설정 사전에서 `VOICE_CONFIG_PATHS`의 값만 뽑는다. 적히지 않은 값은 키를 두지 않는다."""
    found: dict[str, Any] = {}
    for path in VOICE_CONFIG_PATHS:
        node = config
        for part in path.split("."):
            if not isinstance(node, dict) or part not in node:
                break
            node = node[part]
        else:
            found[path] = node
    return found


class HermesAdmin(Protocol):
    blanked: set[str]  # 이 서버가 켜진 뒤 `blank_profile`에 성공한 이름(메모리에만 둔다)

    def create_profile(self, name: str, *, description: str | None, clone_from: str = "default", soul: str | None = None) -> None:
        """새 프로필을 만든다. `clone_from`은 복제 원본 프로필(고용 템플릿, 기본은 default). `soul`을 주면 성격 글을 그것으로 만든다."""
        ...

    def blank_profile(self, name: str) -> None:
        """전용 프로필 둘만: 기억을 비우고, 바깥 기억 서비스와 담당 전용 도구를 끈다. 여러 번 불러도 같다. 다른 이름은 거절한다(계약 6절 **고용 템플릿**)."""
        ...

    def list_toolsets(self, profile: str) -> list[Toolset]: ...

    def secret_toolsets(self, profile: str) -> list[str]:
        """이 직원의 시크릿 세션에 넘길 도구 묶음(`secret.toolsets`). 시크릿 대화를 할 수 없는 직원이면 `HermesError(이유)`."""
        ...

    def set_toolset(self, profile: str, name: str, enabled: bool) -> None: ...

    def list_skills(self, profile: str) -> list[Skill]: ...

    def set_skill(self, profile: str, name: str, enabled: bool) -> None: ...

    def register_project(self, profile: str, name: str, path: str) -> None:
        """작업 폴더를 그 프로필의 Hermes 프로젝트로 등록한다(선택 표면 `projects.for_cwd`·`projects.create`). 같은 폴더가 이미 있으면 건너뛴다."""
        ...

    def get_agent_config(self, profile: str) -> AgentConfigSnapshot:
        """그 프로필의 모델·추론·승인 설정을 읽는다(공개 `hermes_cli.config`, 그 프로필 홈 범위)."""
        ...

    def set_model(self, profile: str, provider: str, model: str, *, confirm: bool = False) -> None:
        """그 프로필의 기본 모델을 바꾼다(선택 표면 `profiles.configure`, 새 세션부터 적용). Hermes가 확인을 요구하면(비싼 모델)
        `confirm=True`가 아닌 한 아무것도 바꾸지 않고 `HermesConfirmationRequired(확인 문구)`를 올린다."""
        ...

    def read_voice_config(self, profile: str) -> dict[str, Any]:
        """그 프로필 `config.yaml`에 실제로 적힌 음성 값만 `{"voice.gpt_live.auth": 값, …}`으로 돌려준다(적히지 않은 값은 키가 없다).
        대상은 `VOICE_CONFIG_PATHS` 다섯 개뿐이고 읽기 전용이다."""
        ...

    def update_config(self, profile: str, patch: dict[str, Any]) -> None:
        """그 프로필 설정에 `patch`를 깊게 합쳐 저장한다(공개 `hermes_cli.config`). 값 `None`은 Hermes 기본값 표기로 보낸다(기본으로 되돌림).
        **`model` 키는 받지 않는다**(`ValueError`): 모델은 `set_model`로만 바꾼다."""
        ...

    def avatar_version(self, profile: str) -> str | None:
        """그 프로필 홈의 `assets/avatar.png` 판(크기·수정 시각에서 만든 불투명 문자열). 읽을 수 있는 사진이 없으면 `None`. 읽기 전용."""
        ...

    def read_avatar(self, profile: str) -> bytes | None:
        """그 프로필 홈의 `assets/avatar.png` 바이트. 읽을 수 있는 사진이 없으면 `None`. 읽기 전용."""
        ...


# -- 고객 세션 읽기(10단계, 계약 2절). 쓰기 메서드는 없다 ---------------------------------------------------------------
class CustomerSessionsUnavailable(Exception):
    """연결 프로필의 세션 저장소를 읽지 못함(라이브러리 없음·잠김·손상·Hermes 이름 바뀜). 발견 주기는 이를 잡아 그 주기만 건너뛴다.
    `reason`은 로그용 사유 코드이고 경로·고객 정보를 담지 않는다."""

    def __init__(self, reason: str):
        super().__init__(reason)
        self.reason = reason


@dataclass(frozen=True)
class CustomerSession:
    id: str
    source: str
    cwd: str | None = None
    title: str | None = None


@dataclass(frozen=True)
class CustomerRow:
    """Hermes 기록 행 하나. `timestamp`는 epoch 초, `tool_calls`는 풀린 리스트(`function.arguments`는 JSON 문자열 또는 사전)."""

    id: int
    role: str
    message_uid: str | None = None
    content: str | None = None
    tool_calls: tuple[dict[str, Any], ...] = ()
    display_metadata: dict[str, Any] | None = None
    timestamp: float = 0.0


class CustomerSessionReader(Protocol):
    """연결 프로필의 Hermes 세션 저장소를 **읽기 전용**으로 본다(공개 저장 인터페이스). 읽기 실패는 `CustomerSessionsUnavailable`."""

    def list_root_sessions(self, profile: str, sources: tuple[str, ...]) -> list[CustomerSession]:
        """`source`가 `sources`에 있는 압축 계보의 **뿌리** 세션만(보관·숨김 표시 세션 포함), 오래된 것부터. 저장소가 없으면 `[]`."""
        ...

    def read_history(self, profile: str, root_session_id: str) -> list[CustomerRow]:
        """뿌리부터 압축 계보 전체의 행(오래된 것부터, 요약 행 제외, `message_uid`(없으면 행 id)로 중복 제거). 세션이 없으면 `[]`."""
        ...


@dataclass
class UsageInfo:
    used: int | None = None
    limit: int | None = None
    percent: int | None = None
    extra: dict[str, Any] = field(default_factory=dict)
