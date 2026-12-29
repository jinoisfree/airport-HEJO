"""설정 한 줄의 모양과 그 줄이 받는 문맥(공유 약속).

값은 모두 JSON으로 저장할 수 있어야 한다. 사용자에게 보일 거절은 `Refused(문장)`로 올린다. 서비스 함수가 올린 `ApiError`는 그대로
올려도 된다: `desk`가 문장만 쓰고 상세(`details`)는 옮기지 않는다.
"""

from __future__ import annotations

from dataclasses import dataclass
from typing import TYPE_CHECKING, Any, Awaitable, Callable, Literal

if TYPE_CHECKING:
    from ..service import Service
    from .app_sync import AppSync

Area = Literal["studio", "agent", "head", "project", "topic", "app"]
Need = Literal["agent", "project", "topic"]
AREAS: tuple[Area, ...] = ("studio", "agent", "head", "project", "topic", "app")


class _Unknown:
    """지금 값을 알 수 없음(아직 보고한 맥이 없다). 되돌리기를 줄 수 없다."""

    def __repr__(self) -> str:
        return "UNKNOWN"


UNKNOWN = _Unknown()


@dataclass(frozen=True)
class At:
    """설정의 대상. `item`은 `agent.toolset/web`처럼 key의 `/` 뒤에 오는 이름이다(항목이 없는 줄은 "")."""

    profile: str | None = None
    project_id: str | None = None
    topic_id: str | None = None
    item: str = ""


@dataclass(frozen=True)
class Ctx:
    """줄의 함수가 받는 문맥. 모든 함수는 서버의 이벤트 루프에서 불린다. 막히는 호출은 `asyncio.to_thread`로 넘긴다."""

    service: "Service"
    app: "AppSync"
    head_profile: str = ""      # 부탁을 받은 헤드
    head_topic_id: str = ""     # 헤드가 답하고 있는 주제


async def _same(_ctx: Ctx, _at: At, value: Any) -> Any:
    return value


@dataclass(frozen=True)
class Row:
    key: str                                                     # 예: "agent.model". 항목이 있는 줄은 "/항목" 없이 적는다
    label: str                                                   # 사용자에게 보이는 이름
    area: Area
    read: Callable[[Ctx, At], Awaitable[Any]]                    # 지금 값 또는 UNKNOWN
    show: Callable[[Any], str]                                   # 값의 한국어 표시(None도 받는다)
    choices: Callable[[Ctx, At], Awaitable["list[Any] | str"]]   # 고를 수 있는 값 목록 또는 형식을 설명한 한 문장
    write: Callable[[Ctx, At, Any, bool], Awaitable[None]] | None = None   # 마지막 값은 카드 확인 여부. 맥 앱 줄은 None
    needs: tuple[Need, ...] = ()                                 # 꼭 있어야 하는 대상
    parse: Callable[[Ctx, At, Any], Awaitable[Any]] = _same      # 들어온 값을 저장할 모양으로 바꾼다. 틀리면 Refused
    # 항목이 있는 줄: 항목 → (사용자에게 보이는 이름, 지금 값). 목록에 없는 항목도 받을 수 있다(새 이름). 맞는지는 read·parse가 본다
    items: Callable[[Ctx, At], Awaitable[dict[str, tuple[str, Any]]]] | None = None
    same: Callable[[Any, Any], bool] = lambda now, after: now == after   # (다시 읽은 값, 새 값) → 이미 그 값인가. 적용 확인에도 쓴다
    card: Callable[[Any, Any], bool] = lambda before, after: False   # (지금 값, 새 값) → 확인 카드가 필요한가
    undo: Callable[[Any, Any], bool] = lambda before, after: True    # (지금 값, 새 값) → 되돌릴 수 있는가
    note: Callable[[Any, Any], str | None] = lambda before, after: None   # 카드와 줄에 덧붙일 한 문장
    mac_only: bool = False      # '바꾸기'를 누른 그 맥에서만 실행한다(서버 추가·전환·빼기, 로그아웃, 업데이트 설치)
    last: bool = False          # 한 카드에서 맨 뒤에 적용한다(헤드 교체, 삭제)
    # 요청 값에 서버가 고른 조건을 함께 담는다. 확인할 때 다시 계산해 달라졌으면 카드를 적용하지 않는다.
    snapshot: Callable[[Ctx, Any], Any] | None = None

    def __post_init__(self) -> None:
        if (self.write is None) != (self.area == "app"):
            raise ValueError(f"{self.key}: 맥 앱 줄에만 write가 없어야 합니다.")
        if self.mac_only and self.area != "app":
            raise ValueError(f"{self.key}: mac_only는 맥 앱 줄에만 씁니다.")


def on_off(value: Any) -> str:
    return "알 수 없음" if value is None else ("켬" if value else "끔")
