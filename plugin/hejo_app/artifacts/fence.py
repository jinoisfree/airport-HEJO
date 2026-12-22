"""답 글에서 아티팩트 펜스와 표시 없는 결과물을 찾는다(계약 6절 **아티팩트**의 펜스). 공통 사례: `docs/artifact-fence-cases.json`."""

from __future__ import annotations

from dataclasses import dataclass


@dataclass(frozen=True)
class Fence:
    slug: str
    kind: str               # ARTIFACT_KINDS
    title: str
    note: str
    content: str            # LF, 끝 줄바꿈 없음. file이면 ""
    path: str | None        # file만
    start: int              # 원문에서 여는 줄의 시작 위치(코드포인트)
    end: int                # 닫는 줄의 끝 위치(그 줄의 줄바꿈 제외)
    detected: bool = False  # 표시 없는 html·svg에서 찾은 것


def parse(text: str) -> list[Fence]:
    """표시한 펜스만. 나온 순서, 최대 `ARTIFACT_PER_REPLY_MAX`개."""
    raise NotImplementedError


def detect(text: str, taken: list[Fence]) -> list[Fence]:
    """표시 없는 html·svg. `taken`(parse 결과)의 안쪽은 보지 않고, 그 slug와 겹치지 않게 하며, 남은 수만큼만 찾는다."""
    raise NotImplementedError


def scan(text: str) -> list[Fence]:
    """parse + detect를 나온 순서로 합친 것. 저장과 화면이 보는 최종 목록."""
    raise NotImplementedError
