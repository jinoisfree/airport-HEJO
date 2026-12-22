"""끝난 직원 답에서 아티팩트를 저장한다(계약 6절 **아티팩트**의 저장). 언제 부를지는 `engine.py`가 정한다."""

from __future__ import annotations

import logging

from ..constants import ARTIFACT_FILES_PER_REPLY_MAX
from .fence import Fence, scan
from .files import FileBlob, FileRejected
from .repo import ArtifactRepo, NewVersion

log = logging.getLogger("hejo_app")


def file_fences(text: str) -> list[Fence]:
    """저장 대상 중 파일 종류만, 앞에서부터 `ARTIFACT_FILES_PER_REPLY_MAX`개. 비면 엔진이 작업 스레드를 쓰지 않는다."""
    return [fence for fence in scan(text) if fence.kind == "file"][:ARTIFACT_FILES_PER_REPLY_MAX]


def record_reply(repo: ArtifactRepo, *, topic_id: str, profile: str, message_id: str, text: str,
                 blobs: dict[str, FileBlob | FileRejected]) -> int:
    """`text`의 아티팩트를 저장하고 새 판의 수를 돌려준다. 어떤 예외도 올리지 않으며 종류 이름만 기록한다(제목·내용 금지).
    `blobs`에 없거나 거절된 파일은 저장하지 않는다."""
    try:
        items: list[NewVersion] = []
        for fence in scan(text):
            blob = blobs.get(fence.slug) if fence.kind == "file" else None
            if fence.kind == "file" and not isinstance(blob, FileBlob):
                continue
            items.append(NewVersion(slug=fence.slug, kind=fence.kind, title=fence.title, note=fence.note,
                                    content=fence.content, blob=blob))
        if not items:
            return 0
        return repo.record(topic_id=topic_id, profile=profile, message_id=message_id, items=items)
    except Exception as exc:
        log.warning("아티팩트를 저장하지 못했습니다: %s", type(exc).__name__)
        return 0
