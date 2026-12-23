"""말하듯 쓴 한글 검색어 풀이(계약 6절 **스킬 전체 목록과 한글 검색**, 10절 `skill_words`). P2 갈래가 채운다."""

from __future__ import annotations

from typing import Any

from . import errors


class SkillWords:
    def __init__(self, store: Any) -> None:
        self.store = store

    async def terms(self, body: Any) -> dict[str, Any]:
        raise errors.hermes_unavailable("검색어 풀이가 아직 준비되지 않았습니다.")
