"""사용자가 부탁한 결과 사진(계약 1.9.1절 **결과 사진**, 6절 **인증 화면과 저장 사진의 분리**)과 카드 입력 허용 화면의 촬영.

사진은 답이나 위임에 붙기 전까지 메모리에만 있다. 저장하는 쪽은 `pop`·`capture_only_tab`이 함께 준 확인 함수를 저장 직전과 직후에
부르고, 거짓이면 사진을 남기지 않는다.
"""

from __future__ import annotations

from collections.abc import Callable

Check = Callable[[], bool]
UNAVAILABLE = "지금은 화면을 사진으로 남길 수 없습니다."


class ResultPhotos:
    def __init__(self, screens):
        self._screens = screens

    def take(self, profile: str, delivery_id: str, tab: str) -> str | None:
        """헤드 도구 스레드에서 부른다. 찍어서 그 전달의 사진으로 두면 None, 아니면 사용자에게 보일 거절 문장."""
        return UNAVAILABLE

    def pop(self, delivery_id: str) -> tuple[bytes, Check] | None:
        """그 전달의 사진과 확인 함수. 꺼내면 지운다."""
        return None

    def request(self, delivery_id: str) -> None:
        """위임 대상 전달이 끝나면 결과 사진을 찍으라고 적어 둔다."""

    def requested(self, delivery_id: str) -> bool:
        """그 전달에 결과 사진 요청이 있었는가. 읽으면 지운다."""
        return False

    async def capture_only_tab(self, profile: str) -> tuple[bytes, Check] | None:
        """그 프로필의 작업 탭이 하나로 확정될 때만 찍는다."""
        return None


async def capture_origin(profile: str, origin: str) -> bytes | None:
    """최상위 문서의 출처가 `origin`인 탭이 하나로 확정될 때만 찍는다. 저장하지 않는 카드 입력 허용 화면에 쓴다."""
    return None
