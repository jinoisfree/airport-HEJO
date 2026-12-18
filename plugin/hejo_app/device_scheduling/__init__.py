"""명시적인 기기 도구 호출만 처리한다. 일반 작업은 서버에서 실행된다."""

from .. import device_isolation


def choose_location(op: str, workspace: str, *, bound_workspace: str | None = None) -> str | None:
    """poll 모드를 발신 당시 모드와 대조한다. 미협상 발신은 로컬 작업만 허용한다."""
    if workspace not in ("auto", "desktop", "isolated"):
        return None
    if bound_workspace is not None and bound_workspace != workspace:
        return None
    if op in ("command", "read", "write"):
        return None if workspace == "isolated" else "local"
    if bound_workspace is None or op not in ("observe", "click", "type"):
        return None
    if workspace == "desktop":
        return "desktop"
    return "isolated" if device_isolation.available() else None
