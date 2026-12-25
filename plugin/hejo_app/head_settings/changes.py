"""표 `head_setting_changes`(계약 10절)의 유일한 읽기·쓰기 주체. 값 검사와 적용은 하지 않는다(`desk.py`의 일)."""

from __future__ import annotations

from typing import Any

from ..store import Store

FINAL_STATES = ("applied", "denied", "expired", "stale", "failed", "undone")


class Changes:
    def __init__(self, store: Store):
        self.store = store

    def views_of(self, delivery_id: str) -> list[dict[str, Any]]:
        """그 전달의 답에 붙는 `SettingChange[]`(계약 5절, 만든 순서)."""
        return []

    def waiting_topics(self) -> list[str]:
        """기다리는 카드가 있는 주제들."""
        return []

    def requesting_topics(self) -> list[str]:
        """맥 앱에 보냈고 결과를 기다리는 줄(`sent`)이 있는 주제들."""
        return []
