"""맥 앱에 바라는 값, 맥별 마지막 보고(표 `app_settings`), 화면 열기 요청(메모리). 표의 유일한 읽기·쓰기 주체다(계약 10절)."""

from __future__ import annotations

from dataclasses import dataclass
from typing import Any, Literal

from ..clock import Clock
from ..store import Store
from .row import UNKNOWN


@dataclass(frozen=True)
class Settled:
    """맥의 보고로 정해진 결과 하나. `undo`면 되돌리기로 보낸 값의 결과다."""

    change_id: str
    state: Literal["applied", "failed"]
    undo: bool = False
    reason: str | None = None


class AppSync:
    def __init__(self, store: Store, clock: Clock):
        self.store, self.clock = store, clock

    def value(self, key: str) -> Any:
        """가장 최근에 쓴 맥이 보고한 값. 보고가 없으면 `UNKNOWN`."""
        return UNKNOWN

    def known_macs(self) -> int:
        """마지막 연결이 30일 안인 맥의 수."""
        return 0

    def want(self, key: str, value: Any, *, change_id: str, undo: bool = False, device_id: str | None = None) -> int:
        """맥에 바라는 값을 적고 그 번호(1부터 늘어남)를 돌려준다. `device_id`가 있으면 그 맥에만 보인다."""
        raise NotImplementedError

    def drop(self, change_id: str) -> None:
        """그 변경의 바라는 값을 거둔다(더 보내지 않는다)."""

    async def open(self, screen: str, topic_id: str) -> bool:
        """가장 최근에 쓴 맥 하나에 화면 열기를 부탁하고, 그 맥이 잠시 안에 받아 가면 True."""
        return False

    def open_topics(self) -> list[str]:
        """아직 받아 가지 않은 화면 열기 요청이 있는 주제들."""
        return []

    def get(self, device_id: str | None) -> dict[str, Any]:
        """`GET /app-settings`의 응답."""
        raise NotImplementedError

    def put(self, body: Any) -> tuple[dict[str, Any], list[Settled]]:
        """`PUT /app-settings`: 맥의 보고를 적고 (응답, 이 보고로 정해진 결과들)을 돌려준다."""
        raise NotImplementedError

    def tick(self) -> list[Settled]:
        """30일 지난 맥별 보고를 지우고, 남은 맥으로 다시 정해진 결과를 돌려준다."""
        return []
