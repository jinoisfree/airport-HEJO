"""직원별 Hermes 예약(cron)에 닿는 유일한 곳(계약 1.1절, 6절 **예약**).

- 목록은 게이트웨이 `cron.manage`의 `list`, 쓰기와 메모장·문제 기록은 공식 명령 `hermes cron …`, 끝난 실행은 공개 저장 읽기다.
  모두 선택 표면이라 없으면 그 기능만 `HermesUnsupported`로 끝난다.
- 명령에는 `--json`이 없다. 종료 코드만으로 성공으로 보지 않고 정해진 문구나 다시 읽은 목록으로 확인한다.
- 모든 함수는 막히는 호출이다. 웹 루프에서는 `asyncio.to_thread`로 부른다. 명령의 출력, 할 일, 메모 내용은 로그에 남기지 않는다.
"""

from __future__ import annotations

from dataclasses import dataclass
from typing import Any

from .runner import HermesUnavailable


@dataclass(frozen=True)
class CronJob:
    """예약 한 개. 시각은 API 시각(`…Z`)이고 없으면 `None`이다."""

    id: str
    name: str
    schedule: str                      # Hermes가 보여 주는 일정 글자
    enabled: bool = True
    state: str | None = None           # scheduled | paused | completed | error …(Hermes 값 그대로)
    next_run_at: str | None = None
    last_run_at: str | None = None
    last_status: str | None = None
    paused_at: str | None = None
    paused_reason: str | None = None


@dataclass(frozen=True)
class CronDraft:
    """만들 내용. 채팅·헤드·옮기기가 쓰는 칸만 있다. 받을 곳은 언제나 `local`이다(결과는 HEJO가 읽어 넣는다)."""

    name: str
    prompt: str
    schedule: str                      # cron식 다섯 칸 | ISO-8601 시각 | `every 3h`
    timezone: str | None = None
    workdir: str | None = None
    grace_minutes: int | None = None   # cron식에만 쓴다


@dataclass(frozen=True)
class CronNote:
    key: str
    value: str
    updated_at: str | None = None
    editable: bool = True              # 거짓이면 값을 정확히 되돌려 쓸 수 없다


@dataclass(frozen=True)
class CronIncident:
    id: str
    state: str                         # detected | alerted | resolved | closed
    job_id: str
    failure_type: str
    first_seen_at: str | None
    last_seen_at: str | None
    error: str


@dataclass(frozen=True)
class CronRun:
    """실행 세션 한 개. `key`는 실행 번호(없으면 세션 id), `text`는 마지막 직원 답이다."""

    key: str
    session_id: str
    started_at: str
    ended_at: str | None
    end_reason: str | None
    text: str


class CronNotFound(Exception):
    """그 직원에게 그 예약(또는 문제 기록)이 없다. HTTP 404 `not_found`."""


class CronConflict(Exception):
    """지금 상태에서 할 수 없다(반복 예약을 되살리기 등). HTTP 409 `conflict`."""


class HermesCron:
    """실패는 `HermesError`(거절), `HermesUnsupported`(이 Hermes에 없음), `HermesUnavailable`(닿지 못함·응답 없음),
    `CronNotFound`, `CronConflict` 가운데 하나다."""

    def __init__(self, pool: Any) -> None:
        self._pool = pool  # `hermes_gateway.GatewayPool`. `None`이면 언제나 `HermesUnavailable`

    def _none(self) -> HermesUnavailable:
        return HermesUnavailable("Hermes 예약에 연결할 수 없습니다.")

    def jobs(self, profile: str) -> list[CronJob]:
        """멈춘 것과 끝난 것까지 모두. 다른 직원의 목록이거나 잘렸으면 `HermesError`."""
        raise self._none()

    def create(self, profile: str, draft: CronDraft, reason: str) -> str:
        """언제나 멈춘 채 만든다(`reason`이 멈춘 이유로 남는다). 예약 번호를 돌려준다."""
        raise self._none()

    def edit(self, profile: str, job_id: str, changes: dict[str, str]) -> None:
        """`name`·`prompt`·`schedule` 가운데 바꿀 것만."""
        raise self._none()

    def pause(self, profile: str, job_id: str) -> None:
        raise self._none()

    def resume(self, profile: str, job_id: str) -> None:
        raise self._none()

    def remove(self, profile: str, job_id: str) -> None:
        raise self._none()

    def run(self, profile: str, job_id: str) -> None:
        """실행을 따로 떼어 시작만 한다. 같은 예약이 이미 떼어 실행 중이면 새로 띄우지 않는다."""
        raise self._none()

    def cancel(self, profile: str, job_id: str, reason: str) -> bool:
        """실행 중이 아니면 거짓."""
        raise self._none()

    def rearm(self, profile: str, job_id: str, at: str) -> str:
        """끝난 한 번짜리를 새 시각으로 되살리고 다음 실행 시각을 돌려준다."""
        raise self._none()

    def notes(self, profile: str, job_id: str) -> list[CronNote]:
        raise self._none()

    def set_note(self, profile: str, job_id: str, key: str, value: str | None) -> None:
        """`value`가 `None`이면 지운다."""
        raise self._none()

    def incidents(self, profile: str) -> list[CronIncident]:
        raise self._none()

    def ack(self, profile: str, incident_id: str) -> None:
        raise self._none()

    def runs(self, profile: str, job_id: str, limit: int = 20) -> list[CronRun]:
        """최근 것부터. 아직 끝나지 않은 실행은 `ended_at`이 `None`이다."""
        raise self._none()
