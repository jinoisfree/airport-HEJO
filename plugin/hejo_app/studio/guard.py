from ..errors import ApiError


def require(condition, status=422):
    if not condition:
        code, message = {
            403: ("forbidden", "개발실 권한이 없습니다."),
            404: ("not_found", "개발실 항목을 찾을 수 없습니다."),
            409: ("conflict", "개발실 목록을 다시 확인하세요."),
            422: ("invalid_value", "개발실 입력을 확인하세요."),
            503: ("studio_unavailable", "개발실 연결을 확인하세요."),
        }[status]
        raise ApiError(status, code, message, {})
