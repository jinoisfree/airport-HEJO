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


class RelayError(Exception):
    """직원 도구가 본체의 답을 받지 못했다(`tool_relay`). sent가 False면 실행되지 않은 것이 확실하고, True면 실행됐는지 알 수 없다.
    `message`는 모델에게 그대로 돌려주는 안내이고, 예외 문구는 단계와 예외 종류만 담아 로그에 남겨도 된다."""

    def __init__(self, sent: bool, reason: str):
        super().__init__(reason)
        self.sent = sent
        self.message = (
            "요청은 보냈지만 결과를 확인하지 못했습니다. 다시 시도하기 전에 이미 처리됐는지 먼저 확인하세요." if sent
            else "HEJO 본체에 연결하지 못해 아무것도 실행하지 않았습니다. HEJO 웹앱이 켜져 있는지 확인하세요.")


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


# -- 헤드 에이전트·헤드 기억·고용 템플릿(계약 12절) ---------------------------------------------------------------------
def revision_conflict(current: int) -> ApiError:
    return ApiError(409, "revision_conflict", "그 사이 지정이 바뀌었습니다. 다시 읽어 주세요.", {"revision": current})


def role_conflict(profile: str, role: str) -> ApiError:
    """`role`: head | memory_profile | hire_template | finance_lead | dev_lead | member."""
    return ApiError(409, "role_conflict", "이 프로필은 이미 다른 역할을 맡고 있어 지정할 수 없습니다.", {"profile": profile, "role": role})


def head_scope_conflict(profile: str) -> ApiError:
    return ApiError(409, "head_scope_conflict", "헤드 자신은 헤드 관리에서 뺄 수 없습니다.", {"profile": profile})


def head_tool_required(profile: str) -> ApiError:
    return ApiError(409, "head_tool_required", "헤드 지정을 해제해야 이 도구를 끌 수 있습니다.", {"profile": profile})


def setting_not_found() -> ApiError:
    return ApiError(404, "setting_not_found", "이 설정 변경을 찾을 수 없습니다.")


def setting_conflict(message: str = "이미 처리됐거나 되돌릴 수 없는 변경입니다.") -> ApiError:
    return ApiError(409, "setting_conflict", message)


def sms_card_not_found() -> ApiError:
    return ApiError(404, "sms_card_not_found", "이 문자 카드를 찾을 수 없습니다.")


def head_not_assigned() -> ApiError:
    return ApiError(409, "head_not_assigned", "헤드가 지정되어 있지 않습니다.")


def memory_not_found(memory_id: str) -> ApiError:
    return ApiError(404, "memory_not_found", "기억 항목을 찾을 수 없습니다.", {"memory_id": memory_id})


def consolidation_not_found(run_id: str) -> ApiError:
    return ApiError(404, "consolidation_not_found", "되돌릴 수 있는 정리 시간 실행이 아닙니다.", {"run_id": run_id})


def invalid_memory(message: str, field: str) -> ApiError:
    return ApiError(422, "invalid_memory", message, {"field": field})


def request_conflict(request_id: str) -> ApiError:
    return ApiError(409, "request_conflict", "같은 request_id로 다른 요청이 이미 있습니다.", {"request_id": request_id})


def hire_template_missing(profile: str) -> ApiError:
    return ApiError(409, "hire_template_missing", "지정된 고용 템플릿 프로필이 Hermes에 없습니다.", {"profile": profile})


def not_found(message: str) -> ApiError:
    return ApiError(404, "not_found", message)


def conflict(message: str) -> ApiError:
    return ApiError(409, "conflict", message)


def topic_archived(topic_id: str) -> ApiError:
    return ApiError(409, "topic_archived", "보관한 주제입니다. 보관을 풀고 다시 시도해 주세요.", {"topic_id": topic_id})


def artifact_not_found(artifact_id: str) -> ApiError:
    return ApiError(404, "artifact_not_found", "아티팩트를 찾을 수 없습니다.", {"artifact_id": artifact_id})


def artifact_version_not_found(artifact_id: str, version: int) -> ApiError:
    return ApiError(404, "artifact_version_not_found", "그 판을 찾을 수 없습니다.", {"artifact_id": artifact_id, "version": version})


def collection_not_found(collection_id: str) -> ApiError:
    return ApiError(404, "collection_not_found", "묶음을 찾을 수 없습니다.", {"collection_id": collection_id})


def artifact_version_conflict(latest: int) -> ApiError:
    return ApiError(409, "artifact_version_conflict", "그 사이 새 판이 생겼습니다.", {"version": latest})


def artifact_busy(artifact_id: str) -> ApiError:
    return ApiError(409, "artifact_busy", "직원이 고치거나 답하고 있어 지금은 바꿀 수 없습니다.", {"artifact_id": artifact_id})


def artifact_unavailable(reason: str) -> ApiError:
    """`reason`: `trashed`(지움) 또는 `topic_deleted`(대화가 사라짐)."""
    message = "지운 아티팩트는 고칠 수 없습니다." if reason == "trashed" else "대화가 지워져 고치기를 부탁할 수 없습니다."
    return ApiError(409, "artifact_unavailable", message, {"reason": reason})
