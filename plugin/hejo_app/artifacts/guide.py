"""직원에게 가는 아티팩트 안내와 요청 블록(계약 9.8절), 요청 본문의 `artifact_context` 검사(계약 6절 **고치기 맥락**)."""

from __future__ import annotations

from dataclasses import dataclass
from typing import Any

from ..store import Store
from .repo import ArtifactContext, ArtifactRepo


@dataclass(frozen=True)
class Tail:
    """`context_block`의 맨 끝에 붙는 글과, 턴 시작을 확인한 뒤 `repo.mark_told`에 넘길 것."""

    text: str | None
    told: tuple[tuple[str, int], ...] = ()


def needed(session: Any) -> bool:
    """`topic_sessions` 행에 아직 안내를 붙이지 않았는가."""
    raise NotImplementedError


def mark_sent(store: Store, session_id: str) -> None: raise NotImplementedError
def clear_mark(store: Store, session_id: str) -> None: raise NotImplementedError


def with_guide(block: str | None, *, files: bool) -> str:
    """안내를 `block` 앞에 빈 줄 하나로 붙인다. `files`가 거짓이면(작업 폴더 없음) 파일 줄을 뺀다."""
    raise NotImplementedError


def parse_context(repo: ArtifactRepo, body: dict[str, Any], *, topic_id: str | None, excluded: bool) -> ArtifactContext | None:
    """본문의 `artifact_context`. 키가 없거나 null이면 None. `topic_id`가 None이면 주제 시작(`create`만), 있으면 메시지 전송(`revise`만).
    `excluded`(고객 채널·금융 공간)인데 값이 있으면 400. `revise`는 `repo.check_revise`까지 마친다."""
    raise NotImplementedError


def tail(repo: ArtifactRepo, *, message_id: str, topic_id: str, profile: str) -> Tail:
    """그 사용자 글의 요청 블록(있으면)과 사용자가 고친 판(있으면)을 순서대로 잇는다."""
    raise NotImplementedError
