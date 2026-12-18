"""명시적인 기기 도구 호출만 처리한다. 일반 작업은 서버에서 실행된다."""


def choose_location(op: str, workspace: str, *, bound_workspace: str | None = None) -> str | None:
    """poll 모드를 발신 당시 모드와 대조한다. 미협상 발신은 로컬 작업만 허용한다."""
    if workspace not in ("auto", "desktop") or bound_workspace not in (None, workspace):
        return None
    if op in ("command", "read", "write"):
        return "local"
    if bound_workspace == "desktop" and op in ("observe", "click", "type"):
        return "desktop"
    return None
