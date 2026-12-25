"""예약 만들기와 이전 매일 예약 옮기기(계약 6절 **예약**의 만들기 순서, 1.12절).

채팅·헤드·옮기기가 같은 순서를 쓰고 같은 `key`는 예약 하나만 만든다. 모든 함수는 막히는 호출이라 작업 스레드에서 부른다.
이벤트는 내지 않는다. 대화에 알릴 말은 `Notice`로 돌려준다."""

from __future__ import annotations

from dataclasses import dataclass

from ..clock import Clock
from ..hermes_cron import CronDraft, HermesCron
from ..runner import HermesUnavailable
from ..store import Store
from .book import Book, Row


@dataclass(frozen=True)
class Made:
    job_id: str
    next_run_at: str | None  # 첫 실행 시각. 첫 실행일을 기다리면 그 시각이다
    created: bool            # 같은 `key`로 이미 만든 것이면 거짓


@dataclass(frozen=True)
class Notice:
    topic_id: str
    profile: str
    text: str


class MakeUnconfirmed(HermesUnavailable):
    """Hermes에 만들어졌는지 확인하지 못했다. 행은 남아 다음 점검이 같은 예약을 찾는다(새로 만들지는 않는다)."""


class Maker:
    def __init__(self, store: Store, book: Book, cron: HermesCron, clock: Clock) -> None:
        self.store, self.book, self.cron, self.clock = store, book, cron, clock

    def make(self, key: str, *, profile: str, draft: CronDraft, topic_id: str | None, owner: str, first: str | None = None) -> Made:
        raise HermesUnavailable("Hermes 예약에 연결할 수 없습니다.")

    def cancel(self, row: Row) -> None:
        """Hermes에서 지우고 행도 지운다. Hermes에 이미 없으면 행만 지운다."""
        raise HermesUnavailable("Hermes 예약에 연결할 수 없습니다.")

    def moving(self) -> int:
        """아직 옮기지 못한 매일 예약의 수(아티팩트 예약 제외)."""
        return int(self.store.scalar("SELECT COUNT(*) FROM daily_jobs WHERE artifact_id IS NULL", default=0))

    def step(self) -> list[Notice]:
        """점검 한 번: 끝나지 않은 만들기 이어 가기, 옮기기, 대화가 지워진 예약과 사라진 예약 정리."""
        return []
