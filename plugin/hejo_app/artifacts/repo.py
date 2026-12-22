"""아티팩트 저장소. `artifact*` 표에 닿는 유일한 모듈이다(표는 `store.py`가 만든다). 계약 5·6·7·10절."""

from __future__ import annotations

import sqlite3
from dataclasses import dataclass
from typing import Any

from ..store import Store
from .files import FileBlob


@dataclass(frozen=True)
class NewVersion:
    """답 하나에서 저장할 판 하나."""

    slug: str
    kind: str
    title: str
    note: str
    content: str
    blob: FileBlob | None = None    # kind == "file"이면 필수


@dataclass(frozen=True)
class ArtifactContext:
    """검사를 마친 요청 맥락(계약 6절 **고치기 맥락**)."""

    mode: str                       # create | revise
    artifact_id: str | None = None
    version: int | None = None
    quote: str | None = None


class ArtifactRepo:
    def __init__(self, store: Store):
        self.store = store

    # -- 경로 응답(계약 5절 모양의 딕셔너리, 오류는 errors.ApiError). `file_preview`는 항상 None으로 두고 api.py가 채운다 --
    def list(self, query: dict[str, str]) -> dict[str, Any]: raise NotImplementedError
    def detail(self, artifact_id: str) -> dict[str, Any]: raise NotImplementedError
    def content(self, artifact_id: str, version: int) -> dict[str, Any]: raise NotImplementedError
    def blob(self, artifact_id: str, version: int) -> FileBlob: raise NotImplementedError
    def patch(self, artifact_id: str, body: Any) -> dict[str, Any]: raise NotImplementedError

    def add_version(self, artifact_id: str, body: Any) -> tuple[dict[str, Any], bool]:
        """직접 고침·되돌리기. (ArtifactDetail, 새 판을 만들었는가)."""
        raise NotImplementedError

    def batch(self, body: Any) -> dict[str, Any]: raise NotImplementedError
    def create_collection(self, body: Any) -> dict[str, Any]: raise NotImplementedError
    def rename_collection(self, collection_id: str, body: Any) -> dict[str, Any]: raise NotImplementedError
    def delete_collection(self, collection_id: str) -> dict[str, Any]: raise NotImplementedError

    # -- 답에서 저장(intake) ------------------------------------------------------------------------------
    def record(self, *, topic_id: str, profile: str, message_id: str, items: list[NewVersion]) -> int:
        """한 트랜잭션으로 저장하고 새로 만든 판의 수를 돌려준다. 직원이 쓴 판이므로 `told_version = version`이 된다."""
        raise NotImplementedError

    def refs(self, message_id: str) -> list[dict[str, Any]]:
        """`Message.artifacts`: 그 답에서 저장된 판 `{artifact_id, version, slug, kind, title}`, 저장한 순서. 없으면 []."""
        raise NotImplementedError

    # -- 요청(service·guide·engine) ------------------------------------------------------------------------
    def check_revise(self, topic_id: str | None, artifact_id: str, version: int) -> sqlite3.Row:
        """고치기를 부탁할 수 있는지 보고 `artifacts` 행을 돌려준다. 없음·없는 판 404, 지움·대화 없음 409 `artifact_unavailable`,
        다른 주제의 것 400, 보관된 주제 409 `topic_archived`, 빠진 직원 422 `not_a_member`. `topic_id`가 None이면 주제 대조를 건너뛴다."""
        raise NotImplementedError

    def revise_block(self, row: sqlite3.Row) -> str | None:
        """`ArtifactDetail.revise_block`."""
        raise NotImplementedError

    def row(self, artifact_id: str) -> sqlite3.Row | None:
        """`artifacts` 행(없으면 None)."""
        raise NotImplementedError

    def add_request(self, message_id: str, topic_id: str, context: ArtifactContext) -> None:
        """요청 한 줄. 부르는 쪽의 트랜잭션 안에서 부른다."""
        raise NotImplementedError

    def request(self, message_id: str) -> dict[str, Any] | None:
        """그 메시지의 요청 원문 `{mode, artifact_id, version, quote}`(없으면 None)."""
        raise NotImplementedError

    def text_of(self, artifact_id: str, version: int) -> dict[str, Any] | None:
        """`{artifact_id, slug, title, kind, version, latest: bool, content, file_name: str|None}`. 없으면 None."""
        raise NotImplementedError

    def untold(self, topic_id: str, profile: str) -> list[dict[str, Any]]:
        """직원이 아직 못 받은, 사용자가 고친 최신 판(9.8절 3번). `text_of`와 같은 모양, 먼저 고친 것부터."""
        raise NotImplementedError

    def mark_told(self, items: list[tuple[str, int]]) -> None:
        """(아티팩트 id, 판)까지 받은 것으로 적는다. 뒤로 가지 않는다."""
        raise NotImplementedError

    # -- 수명 ---------------------------------------------------------------------------------------------
    def purge(self) -> int:
        """지운 지 `ARTIFACT_TRASH_DAYS`일이 지난 것을 완전히 지우고 그 수를 돌려준다."""
        raise NotImplementedError
