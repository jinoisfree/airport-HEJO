"""명시적인 기기 도구 호출만 처리한다. 일반 작업은 서버에서 실행된다."""

from .. import device_isolation


def choose_location(op: str, workspace: str) -> str | None:
    """실행 후보만 고른다. 실제 화면 접근은 앱에서 요청마다 허락을 받는다."""
    if workspace not in ("auto", "desktop", "isolated"):
        return None
    if op in ("command", "read", "write"):
        return None if workspace == "isolated" else "local"
    if op not in ("observe", "click", "type"):
        return None
    if workspace == "isolated":
        return "isolated" if device_isolation.available() else None
    return "desktop"
