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


def avatar_not_found(profile: str) -> ApiError:
    return ApiError(404, "avatar_not_found", "이 직원의 사진이 없습니다.", {"profile": profile})


def not_a_member(message: str, profiles: list[str]) -> ApiError:
    return ApiError(422, "not_a_member", message, {"profiles": profiles})


def db_unavailable() -> ApiError:
    return ApiError(503, "db_unavailable", "플러그인 DB를 열 수 없습니다.")


def hermes_unavailable(message: str = "Hermes 표준 API에 연결할 수 없습니다.") -> ApiError:
    return ApiError(503, "hermes_unavailable", message)


def hermes_error(message: str = "Hermes가 오류로 응답했습니다.") -> ApiError:
    return ApiError(502, "hermes_error", message)


def invalid_workspace(field: str, reason: str) -> ApiError:
    messages = {
        "workspace_path": "작업 폴더는 서버 Mac의 홈 폴더 아래에 있는 기존 폴더여야 합니다.",
        "workspace_root": "프로젝트 기본 폴더는 서버 Mac의 홈 폴더 아래의 폴더여야 합니다.",
    }
    return ApiError(400, "invalid_workspace", messages.get(field, "홈 폴더 밖의 경로는 찾을 수 없습니다."), {"field": field, "reason": reason})


def confirmation_required(message: str, field: str = "model") -> ApiError:
    """Hermes가 확인을 요구했다(비싼 모델 등). 같은 본문에 `confirm: true`를 붙여 다시 보내면 적용한다."""
    return ApiError(409, "confirmation_required", message or "확인이 필요한 변경입니다.", {"field": field})


def workspace_in_use(field: str, project_id: str) -> ApiError:
    return ApiError(409, "workspace_in_use", "다른 프로젝트가 이미 이 작업 폴더를 쓰고 있습니다.", {"field": field, "project_id": project_id})


def delivery_not_found(delivery_id: str) -> ApiError:
    return ApiError(404, "delivery_not_found", "전달을 찾을 수 없습니다.", {"delivery_id": delivery_id})


def delivery_not_retryable(delivery_id: str, state: str) -> ApiError:
    return ApiError(409, "delivery_not_retryable", "실패한 전달만 다시 시도할 수 있습니다.", {"delivery_id": delivery_id, "state": state})


def agent_busy(profile: str) -> ApiError:
    return ApiError(409, "agent_busy", "이 직원이 지금 답을 만들고 있어 압축할 수 없습니다.", {"profile": profile})


def attachment_not_found(attachment_id: str) -> ApiError:
    return ApiError(404, "attachment_not_found", "첨부를 찾을 수 없습니다.", {"attachment_id": attachment_id})


def attachment_too_large(size_limit: int) -> ApiError:
    return ApiError(413, "attachment_too_large", "첨부가 너무 큽니다.", {"max_bytes": size_limit})


def too_many_attachments(kind: str, maximum: int, count: int) -> ApiError:
    label = "이미지는 한 번에" if kind == "image" else "첨부는 모두 합쳐 한 번에"
    return ApiError(400, "too_many_attachments", f"{label} {maximum}개까지 보낼 수 있습니다.",
                    {"kind": kind, "max": maximum, "count": count})


def customer_channel_in_use(profile: str, project_id: str) -> ApiError:
    return ApiError(409, "customer_channel_in_use", "이 직원은 이미 다른 프로젝트의 고객 채널에 연결되어 있습니다.",
                    {"profile": profile, "project_id": project_id})


def app_release_not_found() -> ApiError:
    return ApiError(404, "app_release_not_found", "서버에 게시된 앱 빌드가 없습니다.")


def app_release_changed(current_build: str) -> ApiError:
    return ApiError(409, "app_release_changed", "서버의 앱 빌드가 바뀌었습니다. 빌드 정보를 다시 읽어 주세요.",
                    {"field": "build", "current_build": current_build})
