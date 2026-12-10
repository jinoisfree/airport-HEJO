"""계약 3절 오류 본문과 12절 오류 코드. 플러그인이 내는 모든 오류는 `{"error": {code, message, details?}}` 한 가지 모양이다."""

from __future__ import annotations

from typing import Any


class ApiError(Exception):
    """HTTP 오류로 바뀌는 예외. `status`와 `code`는 12절 표를 따른다."""

    def __init__(self, status: int, code: str, message: str, details: dict[str, Any] | None = None):
        super().__init__(f"{code}: {message}")
        self.status = status
        self.code = code
        self.message = message
        self.details = details

    def body(self) -> dict[str, Any]:
        err: dict[str, Any] = {"code": self.code, "message": self.message}
        if self.details is not None:
            err["details"] = self.details
        return {"error": err}


def invalid_request(message: str, field: str | None = None) -> ApiError:
    return ApiError(400, "invalid_request", message, {"field": field} if field else None)


def invalid_value(message: str, field: str) -> ApiError:
    return ApiError(400, "invalid_value", message, {"field": field})


def unsupported_setting(fields: list[str]) -> ApiError:
    return ApiError(400, "unsupported_setting", "지원하지 않는 설정 항목입니다.", {"fields": fields})


def invalid_cursor(message: str = "커서를 해석할 수 없거나 이 목록의 커서가 아닙니다.") -> ApiError:
    return ApiError(400, "invalid_cursor", message)


def cursor_expired(reason: str, message: str) -> ApiError:
    return ApiError(410, "cursor_expired", message, {"reason": reason})


def project_not_found(project_id: str) -> ApiError:
    return ApiError(404, "project_not_found", "프로젝트를 찾을 수 없습니다.", {"project_id": project_id})


def topic_not_found(topic_id: str) -> ApiError:
    return ApiError(404, "topic_not_found", "주제를 찾을 수 없습니다.", {"topic_id": topic_id})


def pending_not_found(pending_id: str) -> ApiError:
    return ApiError(404, "pending_not_found", "대기 항목을 찾을 수 없습니다.", {"pending_id": pending_id})


def profile_not_found(profiles: list[str]) -> ApiError:
    return ApiError(404, "profile_not_found", "Hermes에 없는 프로필입니다.", {"profiles": profiles})


def not_a_member(message: str, profiles: list[str]) -> ApiError:
    return ApiError(422, "not_a_member", message, {"profiles": profiles})


def db_unavailable() -> ApiError:
    return ApiError(503, "db_unavailable", "플러그인 DB를 열 수 없습니다.")


def hermes_unavailable(message: str = "Hermes 표준 API에 연결할 수 없습니다.") -> ApiError:
    return ApiError(503, "hermes_unavailable", message)


def hermes_error(message: str = "Hermes가 오류로 응답했습니다.") -> ApiError:
    return ApiError(502, "hermes_error", message)
