"""스킬 전체 목록의 계기·조회(계약 6절 **스킬 전체 목록과 한글 검색**). P3 갈래가 채운다."""

from __future__ import annotations

from pathlib import Path
from typing import Any

from . import errors

# 목록 주소와 넘김을 허용할 곳. 격리 시험은 플러그인 임시 사본에서 이 두 줄만 루프백 주소로 바꾼다(각각 한 줄로 둔다).
CATALOG_URL = "https://hermes-agent.nousresearch.com/docs/api/skills-index.json"
CATALOG_ORIGINS = ("https://hermes-agent.nousresearch.com", "https://nousresearch.github.io")


class SkillCatalog:
    """`folder`는 `$HERMES_HOME/hejo_app`. 만들 때는 디스크·네트워크를 쓰지 않는다(첫 요청이 계기다)."""

    def __init__(self, folder: Path) -> None:
        self.folder = folder

    async def page(self, body: Any) -> dict[str, Any]:
        raise errors.hermes_unavailable("스킬 전체 목록이 아직 준비되지 않았습니다.")
