"""현재 원 전달에 사용자가 직접 적은 선택만 기존 입력 카드에 적용한다."""

from .memory_store import MemoryStore


_CHOICES = {"text": "기존 문자 카드 사용", "keypad": "기존 숫자판 카드 사용"}


def effective_mode(mem: MemoryStore, profile: str, session: str, delivery_id: str, requested: str) -> str | None:
    """호출자가 secure_input_topic으로 권한을 확인한 뒤 요청 방식을 결정한다."""
    if requested in ("screen", "wait"):
        return requested
    if requested not in _CHOICES:
        return None
    origin = mem.secure_input_origin(profile, session, delivery_id)
    if origin is None:
        return None
    _, text = origin
    return requested if text and text.strip() == _CHOICES[requested] else "screen"
