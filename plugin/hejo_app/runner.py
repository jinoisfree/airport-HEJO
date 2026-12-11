"""계약 2절: 플러그인 ↔ Hermes 인터페이스. 플러그인의 나머지 코드는 Hermes를 직접 import하지 않고
이 모듈의 `HermesRunner`·`HermesAdmin`만 쓴다. 실제 구현은 `adapter.py`(지연 import), 시험용은 `tests/fake_hermes.py`."""

from __future__ import annotations

from dataclasses import dataclass, field
from typing import Any, AsyncIterator, Literal, Protocol

ApprovalChoice = Literal["once", "session", "always", "deny"]


class HermesUnavailable(Exception):
    """Hermes에 연결하지 못함 → 전달 `failed`(`hermes_unavailable`), HTTP 503."""


class HermesError(Exception):
    """Hermes가 오류로 응답함 → 전달 `failed`(`hermes_error`), HTTP 502."""


class HermesProfileExists(HermesError):
    """같은 이름의 프로필이 이미 있음(고용). HTTP 409 `profile_exists`."""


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


@dataclass(frozen=True)
class ModelRef:
    provider: str
    id: str


@dataclass(frozen=True)
class RunnerSettings:
    model: ModelRef | None = None
    reasoning: Literal["low", "medium", "high", "max"] | None = None
    yolo: bool | None = None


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


@dataclass(frozen=True)
class Toolset:
    name: str
    configured: bool
    enabled: bool


@dataclass(frozen=True)
class Skill:
    name: str
    enabled: bool = True


# TurnEvent는 `type`으로 구분하는 dict이다(계약 2절 표):
#   started | delta{text} | approval{request_id, tool_name, command, description, pattern_key, offers}
#   | question{request_id, questions[{qid, question, choices, multi_select}]}
#   | request_cancelled{request_id, reason} | usage{used, limit}
#   | activity{key, kind: tool|skill|thinking, name, context, state: running|done|failed}
#   | completed{status, text, error, usage}
TurnEvent = dict[str, Any]


class HermesRunner(Protocol):
    def list_profiles(self) -> list[HermesProfile]: ...

    def open_session(
        self, profile: str, *, idempotency_key: str, title: str | None = None, cwd: str | None = None
    ) -> OpenedSession: ...

    def run_turn(self, request: TurnRequest) -> AsyncIterator[TurnEvent]: ...

    def respond_approval(self, session: SessionRef, request_id: str, choice: ApprovalChoice) -> None: ...

    def answer_question(self, session: SessionRef, request_id: str, answers: dict[str, str | None]) -> None: ...

    def apply_settings(self, session: SessionRef, settings: RunnerSettings) -> AppliedSettings: ...

    def interrupt(self, session: SessionRef) -> None: ...

    def steer(self, session: SessionRef, text: str, attachments: tuple[RunnerAttachment, ...] = ()) -> None: ...

    def set_cwd(self, session: SessionRef, path: str) -> None:
        """쉬고 있는 세션의 작업 폴더를 옮긴다(Hermes `session.cwd.set`). 진행 중이면 Hermes가 거절한다."""
        ...

    def compress(self, session: SessionRef) -> dict[str, int | None] | None:
        """세션 대화를 압축한다. 압축했으면 `{used, limit}`(모르면 값이 `None`), Hermes가 압축하지 않았으면(중단·잠금) `None`."""
        ...

    def list_models(self, profile: str) -> list[ModelOption]: ...


class HermesAdmin(Protocol):
    def create_profile(self, name: str, *, description: str | None) -> None: ...

    def list_toolsets(self, profile: str) -> list[Toolset]: ...

    def set_toolset(self, profile: str, name: str, enabled: bool) -> None: ...

    def list_skills(self, profile: str) -> list[Skill]: ...

    def set_skill(self, profile: str, name: str, enabled: bool) -> None: ...

    def register_project(self, profile: str, name: str, path: str) -> None:
        """작업 폴더를 그 프로필의 Hermes 프로젝트(`hermes_cli.projects_db`)로 등록한다. 같은 폴더가 이미 있으면 건너뛴다."""
        ...


@dataclass
class UsageInfo:
    used: int | None = None
    limit: int | None = None
    percent: int | None = None
    extra: dict[str, Any] = field(default_factory=dict)
