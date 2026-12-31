"""개발 작업 명령의 유일한 판정자. 거절은 guard.require의 상태 코드로만 알린다."""

from __future__ import annotations

import base64
import binascii
import json
import os
from dataclasses import dataclass

from ...constants import ATTACHMENT_MAX_BYTES, ATTACHMENT_MAX_IMAGES, PROFILE_NAME_PATTERN
from ..consent import IDENTIFIER, PUSH_TARGETS
from ..guard import require
from ..paseo.policy import is_agent_id
from ..service import NAME, matches

TARGETS = PUSH_TARGETS
HUB_COMMANDS = ("hub_list", "hub_message", "hub_detail", "hub_answer")
COMMANDS = ("create", "list", "status", "message", "pause", "resume", "cancel", "compact",
            "complete", "reopen", "prepare_push", "access", "approve_scope", "seed", "caller", "apply",
            "flow", "flow_options", "question", "lead", "lead_set", "proposal",
            "archive", "unarchive", "delete", "tab_create", "tab_stop", "image", *HUB_COMMANDS)
# 보관(archive)된 작업이 받는 명령. 그 밖의 명령은 모두 409다.
ARCHIVED_COMMANDS = ("status", "unarchive", "delete")
# 탭(세션) 상태와 한 작업이 싣는 탭 수 한도.
TAB_STATES = ("queued", "running", "waiting", "failed", "unknown")
TAB_LIMIT = 20
TAB_ID_LIMIT = 512
# 개발팀장 지정 명령(작업이 아니라 서버 단위). 작업 판정 없이 모양·프로필만 본다.
LEAD_COMMANDS = ("lead", "lead_set")
# message의 선택 필드 to: lead(기본, 팀장에게) 또는 paseo(Paseo 세션에 직접).
MESSAGE_TO = ("lead", "paseo")
PROPOSAL_ACTIONS = ("accept", "dismiss")
STATES = ("queued", "running", "waiting", "paused", "completed", "cancelled", "failed", "unknown")
ACCESS = ("approve", "auto")
TEXT_LIMIT = 32768
TITLE_LIMIT = 200
APPLY_FILES = 64
INPUT_BYTES = 32 * 1024
# 개발실 사진(계약 **개발실 사진**). create·message·tab_create의 선택 images, 읽기 전용 image 명령.
IMAGE_MIMES = ("image/png", "image/jpeg", "image/gif", "image/webp")
IMAGE_ID = r"[A-Za-z0-9][A-Za-z0-9_.:-]{0,255}"
# Paseo 개발 흐름 명령과 플러그인 호출. 이 밖의 플러그인 호출(푸시 실행·조정 답변 등)은 이 명령으로 보낼 수 없다.
FLOW_ACTIONS = {
    "select_mode": "workflow.select-mode",
    "begin_development": "workflow.begin-development",
    "select_placement": "workflow.select-placement",
    "select_executor": "workflow.select-executor",
    "select_plan_review": "workflow.select-plan-review",
    "follow_up": "workflow.follow-up-action",
    "control": "workflow.control",
    "cancel_reservation": "workflow.cancel-implementation-reservation",
}
CONTROL_ACTIONS = ("pause", "resume", "general", "resend", "retry_compaction", "abandon", "resend_anyway",
                   "accept_result", "answer_executor", "accept_plan_response", "replan")
# 서버가 채우거나(id, requestId, version) 이 명령으로 줄 수 없는(approved) 입력 키.
FORBIDDEN_INPUT = ("id", "requestId", "version", "approved")
_START_KEYS = {"method", "build", "model", "review", "placement", "scope"}
FLOW_OPTIONS = ("models", "review_options")
PROVIDERS = ("claude", "codex")
# Paseo 개발 흐름 명령. capabilities 판정 대신 runtime·흐름·대기 요청으로 판정한다(흐름 유무는 서비스가 본다).
FLOW_COMMANDS = ("flow", "flow_options", "question")

_CONTROL = {"command", "request_id", "job_id", "revision"}
# 명령별로 받을 수 있는 필드. 그 밖의 필드(경로, 세션, 토큰, 승인 여부 등)는 모두 422다.
_FIELDS = {
    "hub_detail": ({"command", "server_id", "agent_id"}, set()),
    "hub_answer": ({"command", "request_id", "server_id", "agent_id", "question_id", "fingerprint"},
                   {"answers", "action_id"}),
    "hub_list": ({"command"}, set()),
    "hub_message": ({"command", "request_id", "server_id", "agent_id", "text"}, set()),
    "create": ({"command", "request_id", "developer", "beneficiary", "target", "title", "prompt"},
               {"model", "reasoning", "access", "images"}),
    "list": ({"command", "developer"}, set()),
    "status": ({"command", "job_id"}, {"tab"}),
    "message": (_CONTROL | {"text"}, {"model", "reasoning", "access", "to", "tab", "images"}),
    **{name: (_CONTROL, set()) for name in
       ("pause", "resume", "cancel", "compact", "complete", "reopen", "prepare_push")},
    "access": (_CONTROL | {"access"}, set()),
    "approve_scope": (_CONTROL | {"proposal_sha256"}, set()),
    "seed": ({"command", "job_id", "generation"}, set()),
    "caller": ({"command", "job_id", "generation", "session", "tool_use_id"}, set()),
    "apply": ({"command", "request_id", "job_id", "generation", "files"}, set()),
    "flow": (_CONTROL | {"action", "input"}, set()),
    "flow_options": ({"command", "job_id", "what"}, {"provider"}),
    "question": (_CONTROL | {"question_id"}, {"answers", "action_id", "tab"}),
    "lead": ({"command"}, set()),
    "lead_set": ({"command", "request_id", "profile"}, set()),
    "proposal": (_CONTROL | {"proposal_id", "action"}, set()),
    "archive": (_CONTROL, set()),
    "unarchive": (_CONTROL, set()),
    "delete": (_CONTROL, set()),
    "tab_create": (_CONTROL | {"prompt"}, {"title", "model", "reasoning", "images"}),
    "image": ({"command", "job_id", "image_id"}, {"tab"}),
    "tab_stop": (_CONTROL | {"tab"}, set()),
    # 푸시 승인(`/studio/approvals`). 명령 이름이 아니다. consent의 모양과 서명은 `DeviceConsent.verify`가 본다.
    # message_id는 말로 지시한 푸시의 글이다.
    "approve": ({"approval_id"}, {"consent", "message_id"}),
}
# 파일 범위와 격리 실행 명령. capabilities에는 넣지 않고(앱 실행 조정자·승인 카드가 보낸다) 여기서 따로 판정한다.
SCOPE_COMMANDS = ("access", "approve_scope", "seed", "caller", "apply")
# 범위 명령을 받지 않는 작업 상태(409). caller는 상태로 거절하지 않고 배정 없음(null)으로 닫는다.
_SCOPE_BLOCKED = {
    "access": ("completed", "cancelled"),
    "approve_scope": ("completed", "cancelled"),
    "seed": ("paused", "completed", "cancelled"),
    "caller": (),
    "apply": ("completed", "cancelled"),
}
_TOOL_USE = r"[A-Za-z0-9][A-Za-z0-9_.:-]{0,255}"
# 상태별로 지금 가능한 명령. 응답의 capabilities와 판정이 같은 표를 쓴다.
_BY_STATE = {
    "queued": ("status", "message", "cancel"),
    "running": ("status", "message", "pause", "cancel"),
    "waiting": ("status", "message", "cancel", "compact", "complete", "prepare_push"),
    "paused": ("status", "resume", "cancel"),
    "completed": ("status", "reopen"),
    "cancelled": ("status",),
    "failed": ("status", "message", "cancel"),
    "unknown": ("status", "cancel"),
}
# 대화 모드(chat) 작업의 상태별 명령. 개발 세션·푸시 명령(compact, resume, prepare_push)은 없다.
_CHAT_BY_STATE = {
    "running": ("status", "message", "pause", "cancel"),
    "waiting": ("status", "message", "complete", "cancel"),
    "completed": ("status", "reopen"),
    "cancelled": ("status",),
    "unknown": ("status", "cancel"),
}
# 정책 파일에서 대상이 빠져도 볼 수 있는 읽기 명령.
_READ_ONLY = {"status", "flow_options", "image"}


@dataclass(frozen=True)
class Caller:
    server_id: str            # 서버가 확인한 앱 신원 범위
    profiles: frozenset[str]  # 이 호출자가 개발 담당으로 배정받은 프로필
    written_by: str = "system"  # 이 호출로 보내는 글을 쓴 이(계약 10절). 사용자의 HTTP 요청만 user, 헤드의 dev_start·dev_tell만 head다
    hub_owner: bool = False    # HTTP에서 관리자로 지정한 로그인 한 명을 확인한 경우만


def is_hub_owner(request) -> bool:
    """Hermes가 확인한 세션과 운영자가 고정한 신원만 쓴다. 요청 본문과 직원 배정은 근거가 아니다."""
    session = getattr(request.state, "session", None)
    provider = os.environ.get("HEJO_DEV_HUB_PROVIDER", "")
    user_id = os.environ.get("HEJO_DEV_HUB_USER_ID", "")
    return bool(provider.strip() and user_id.strip() and getattr(session, "provider", None) == provider
                and getattr(session, "user_id", None) == user_id)


def require_hub_owner(request) -> None:
    require(is_hub_owner(request), 403)
    h = request.headers
    local = (request.client and request.client.host in ("127.0.0.1", "::1")
             and request.url.hostname in ("localhost", "127.0.0.1", "::1")
             and not any(key.startswith(("forwarded", "x-forwarded-")) for key in h))
    require((request.url.scheme == "https" or local) and not request.url.query
            and len(h.getlist("cookie")) == 1 and h["cookie"].strip() and "authorization" not in h
            and len(h.getlist("content-type")) == 1 and h["content-type"].split(";")[0].strip().lower() == "application/json"
            and h.getlist("origin") in ([], [f"{request.url.scheme}://{request.url.netloc}"])
            and h.getlist("sec-fetch-site") in ([], ["same-origin"]), 403)


def capabilities(job: dict) -> list[str]:
    """job은 저장 행에 화면 상태(state)를 더한 내부 사전이다.

    runtime paseo 작업은 화면 사전에 flow(계약 flow 객체 또는 None)와 questions(대기 요청 목록)가 있으면
    flow·flow_options(흐름이 있을 때)와 question(대기 요청이 있을 때)을 뒤에 더한다.

    개발팀장 작업(mode lead)은 발주 전(세션 없음)에는 팀장 대화 상태로 대화 모드 표를 쓰고, 발주 뒤에는 paseo 작업
    표에 팀장에게 말 걸기(message)를 늘 남긴다. 열린 팀장 제안이 있으면 proposal을 맨 뒤에 더한다.

    보관된 작업은 status·unarchive와 가능한 경우 delete를 받는다. 보관되지 않은 작업은 기존 목록 뒤에 archive(푸시 결과 확인
    중이 아닐 때), tab_create(소유 작업 공간 workspace가 있고 종료·푸시 확인 중이 아닐 때), tab_stop(화면 사전의 tabs가
    둘 이상일 때)을 이 순서로 붙인다. 삭제 가능할 때만 delete를 마지막에 붙인다. 푸시를 보내는 중에는 status만 받는다.
    """
    if job.get("archived"):
        return [c for c in ARCHIVED_COMMANDS if c != "delete" or job.get("deletable")]
    if job.get("pushing"):
        return ["status"]
    if job.get("mode") == "chat":
        result = list(_CHAT_BY_STATE.get(job["state"], ("status",)))
    elif job.get("mode") == "lead":
        result = _lead_capabilities(job)
    else:
        result = _develop_capabilities(job)
    checking = job.get("push_state") == "unknown"
    if not checking:
        result.append("archive")
    if (job.get("mode") != "chat" and job.get("workspace") and not checking
            and job["state"] not in ("completed", "cancelled")):
        result.append("tab_create")
    if len(job.get("tabs") or ()) >= 2:
        result.append("tab_stop")
    if job.get("deletable"):
        result.append("delete")
    return result


def _develop_capabilities(job: dict) -> list[str]:
    if job.get("push_state") == "unknown":
        return ["status"]
    if job.get("session") is None and job["state"] not in ("completed", "cancelled"):
        return ["status", "cancel"]
    result = list(_BY_STATE.get(job["state"], ("status",)))
    if job.get("runtime") == "paseo" and job["state"] not in ("completed", "cancelled"):
        if job.get("flow") is not None:
            result += ["flow", "flow_options"]
        if job.get("questions"):
            result.append("question")
    return result


def _lead_capabilities(job: dict) -> list[str]:
    ended = job["state"] in ("completed", "cancelled")
    if job.get("session") is None:
        result = list(_CHAT_BY_STATE.get(job["state"], ("status",)))
    else:
        result = _develop_capabilities(job)
        if not ended and job.get("push_state") != "unknown" and "message" not in result:
            result.insert(1, "message")                # Paseo가 멈춰도 팀장과는 이야기할 수 있다
    # 등록·부여 제안은 푸시가 끝난 완료 작업에서도 받는다(취소된 작업은 아님).
    if job["state"] != "cancelled" and any(isinstance(p, dict) and p.get("state") == "open" for p in job.get("proposals") or ()):
        result.append("proposal")
    return result


def _optional(value, pattern):
    return value is None or matches(value, pattern)


def images_of(body: dict) -> list[tuple[str, bytes]]:
    """본문의 선택 images를 (mime, 바이트) 목록으로 판정해 돌려준다. 없거나 빈 목록이면 빈 목록이다.
    허용 밖 mime, 빈 사진, base64 디코드 실패, 장수·합계 한도 초과는 422다."""
    value = body.get("images") if isinstance(body, dict) else None
    if value is None:
        return []
    require(isinstance(value, list) and len(value) <= ATTACHMENT_MAX_IMAGES)
    found, total = [], 0
    for item in value:
        require(isinstance(item, dict) and set(item) == {"mime", "data_base64"})
        require(item["mime"] in IMAGE_MIMES and isinstance(item["data_base64"], str))
        # 디코드하기 전에도 확실히 한도를 넘는 길이는 바로 거절한다.
        require(len(item["data_base64"]) <= (ATTACHMENT_MAX_BYTES // 3 + 2) * 4)
        try:
            data = base64.b64decode(item["data_base64"].encode("ascii"), validate=True)
        except (binascii.Error, ValueError, UnicodeEncodeError):
            data = b""
        total += len(data)
        require(data and total <= ATTACHMENT_MAX_BYTES)
        found.append((item["mime"], data))
    return found


def check_shape(command: str, body: dict) -> None:
    require(isinstance(body, dict))
    required, optional = _FIELDS[command]
    keys = set(body)
    require(required <= keys and keys <= required | optional)
    for key in ("request_id", "job_id", "approval_id", "message_id"):
        if key in body:
            require(matches(body[key], IDENTIFIER))
    if command in ("hub_message", "hub_detail", "hub_answer"):
        require(matches(body["server_id"], IDENTIFIER) and is_agent_id(body["agent_id"]))
    if command == "hub_answer":
        require(matches(body["fingerprint"], r"[0-9a-f]{64}"))
    if command == "hub_message":
        require(matches(body["text"], r"[^\ud800-\udfff]*"))
    for key in ("developer", "beneficiary", "profile"):
        if key in body:
            require(matches(body[key], PROFILE_NAME_PATTERN))
    if "revision" in body:
        require(type(body["revision"]) is int and 0 <= body["revision"] < 2**63)
    if "title" in body:
        require(isinstance(body["title"], str) and body["title"].strip() and len(body["title"]) <= TITLE_LIMIT
                and "\x00" not in body["title"])
    for key in ("prompt", "text"):
        if key in body:
            require(isinstance(body[key], str) and body[key].strip() and len(body[key]) <= TEXT_LIMIT
                    and "\x00" not in body[key])
    require(_optional(body.get("model"), r"[A-Za-z0-9][A-Za-z0-9._:/@-]{0,199}"))
    require(_optional(body.get("reasoning"), NAME))
    if "target" in body:
        require(isinstance(body["target"], str))
    if "access" in body:
        require(body["access"] in ACCESS)
    if "to" in body:
        require(body["to"] in MESSAGE_TO)
    if "images" in body:
        images_of(body)
    if "image_id" in body:
        require(matches(body["image_id"], IMAGE_ID))
    if "tab" in body and (body["tab"] is not None or command == "tab_stop"):
        # 탭 id는 그 작업의 현재 탭 목록과 대조한다(서비스, 없으면 404). 여기서는 모양만 본다. null은 탭 없음(주 세션)이다.
        tab = body["tab"]
        require(isinstance(tab, str) and 0 < len(tab) <= TAB_ID_LIMIT and tab.strip() == tab and "\x00" not in tab)
    if command == "proposal":
        require(matches(body["proposal_id"], IDENTIFIER) and body["action"] in PROPOSAL_ACTIONS)
    if "proposal_sha256" in body:
        require(matches(body["proposal_sha256"], r"[a-f0-9]{64}"))
    for key in ("generation", "session"):
        if key in body:
            require(matches(body[key], IDENTIFIER))
    if "tool_use_id" in body:
        require(matches(body["tool_use_id"], _TOOL_USE))
    if "files" in body:
        files = body["files"]
        require(isinstance(files, list) and 1 <= len(files) <= APPLY_FILES)
        for item in files:
            require(isinstance(item, dict) and set(item) == {"path", "sha256", "content"})
            require(isinstance(item["path"], str) and isinstance(item["content"], str))
            require(matches(item["sha256"], r"[a-f0-9]{64}"))
        require(len({item["path"] for item in files}) == len(files))
    if command == "flow":
        _flow_input(body["action"], body["input"])
    if command == "flow_options":
        require(body["what"] in FLOW_OPTIONS)
        require("provider" not in body or (body["what"] == "models" and body["provider"] in PROVIDERS))
    if command in ("question", "hub_answer"):
        require(matches(body["question_id"], _TOOL_USE))
        require(("answers" in body) != ("action_id" in body))
        if "action_id" in body:
            require(matches(body["action_id"], _TOOL_USE))
        else:
            answers = body["answers"]
            require(isinstance(answers, dict) and answers and _size(answers) <= INPUT_BYTES)
            require(all(isinstance(k, str) and k.strip() and isinstance(v, str) for k, v in answers.items()))


def _size(value) -> int:
    try:
        return len(json.dumps(value, ensure_ascii=False, allow_nan=False, separators=(",", ":")).encode())
    except (TypeError, ValueError):
        return INPUT_BYTES + 1


def _worker(value) -> bool:
    if value is None:
        return True
    return (isinstance(value, dict) and set(value) <= {"provider", "model", "thinking"}
            and value.get("provider") in PROVIDERS and isinstance(value.get("model"), str) and value["model"].strip()
            and isinstance(value.get("thinking", ""), str))


def _flow_input(action, value) -> None:
    """flow 명령 입력. 키 이름은 플러그인 호출 입력 그대로이고 서버가 채우는 키·승인 키는 422다.
    세부 조합 규칙(단독개발이면 build·model·review 없음 등)은 플러그인이 다시 판정한다."""
    require(action in FLOW_ACTIONS and isinstance(value, dict) and _size(value) <= INPUT_BYTES)
    require(not any(key in value for key in FORBIDDEN_INPUT))
    if action == "select_mode":
        require(value == {"mode": "brainstorm"})
    elif action == "begin_development":
        require(set(value) == _START_KEYS)
        require(value["method"] in ("solo", "parallel", "cross") and value["build"] in (None, "single", "parallel"))
        require(_worker(value["model"]) and _worker(value["review"]) and value["placement"] in ("worktree", "wait"))
        require(isinstance(value["scope"], str) and value["scope"].strip() and len(value["scope"]) <= 16000)
    elif action == "control":
        require(set(value) <= {"action", "message"} and value.get("action") in CONTROL_ACTIONS)
        require(isinstance(value.get("message", ""), str))


def authorize(caller: Caller, job: dict | None, command: str, body: dict, targets: dict, *,
              mode: str = "develop", check_delete=None) -> None:
    """모든 명령은 이 함수를 지나야 한다. job은 저장 행과 현재 상태(state)를 담은 사전이다.

    mode는 create에서만 쓴다(만들 작업의 방식). 기존 작업은 저장 행의 mode를 따른다.
    """
    require(isinstance(caller, Caller) and isinstance(caller.server_id, str) and caller.server_id, 403)
    require(command in COMMANDS or command == "approve")
    check_shape(command, body)
    if command in HUB_COMMANDS:
        require(caller.hub_owner is True and caller.server_id == "local" and caller.written_by == "user", 403)
        return
    if command == "list":
        require(body["developer"] in caller.profiles, 403)
        return
    if command in LEAD_COMMANDS:
        # 팀장 지정은 이 서버의 직원 중에서만 한다. 모르는 직원은 404다(실제 존재 확인은 서비스가 관리 연결로 한다).
        require(command == "lead" or body["profile"] in caller.profiles, 404)
        return
    if command == "create":
        require(job is None, 409)
        require(body["developer"] in caller.profiles, 403)
        require(body["target"] in TARGETS, 403)
        if mode in ("chat", "lead"):
            # 사진은 Paseo 세션으로 가는 글에만 받는다(대화 모드·팀장에게 가는 첫 요청은 422).
            require(not body.get("images"))
        if mode == "chat":
            # 대화 모드는 개발 대상 정책을 요구하지 않고, 모델·추론은 직원의 기본 설정을 쓴다.
            require(body.get("model") is None and body.get("reasoning") is None)
        else:
            require(body["target"] in targets, 403)
        return
    require(job is not None, 404)
    require(job["server_id"] == caller.server_id, 404)
    require(job["developer"] in caller.profiles, 403)
    chat = job.get("mode") == "chat"
    if command == "image":
        # 읽기 전용 사진 조회. status를 받는 작업(보관 포함)이면 받고, Paseo 세션이 없으면 사진도 없다(404).
        require(not chat and job.get("runtime") == "paseo" and job.get("session") is not None, 404)
        return
    # 보관된 작업의 범위·흐름·푸시 명령 등은 409다.
    require(not job.get("archived") or command in ARCHIVED_COMMANDS, 409)
    if body.get("images") and command in ("message", "tab_create"):
        # 사진은 Paseo 세션으로 가는 글에만 받는다. 대화 모드·이전 격리 실행 작업·팀장에게 가는 글은 422다.
        to_lead = (command == "message" and job.get("mode") == "lead" and body.get("tab") is None
                   and body.get("to", "lead") == "lead")
        require(not chat and job.get("runtime") == "paseo" and not to_lead)
    tab = body.get("tab")
    lead_main = job.get("mode") == "lead" and tab is not None and tab == job.get("session")
    if tab is not None and command == "message" and (tab != job.get("session") or lead_main):
        # 주 세션이 아닌 탭(팀장 작업은 주 세션 탭도)에는 글만 보낸다(그 세션 설정 그대로). 멈춤·종료된 작업에는
        # 보내지 않는다. 팀장 작업의 주 세션 탭은 to paseo와 같은 곳이라 to는 없거나 paseo다.
        require(all(body.get(k) is None for k in ("model", "reasoning", "access")))
        require(body.get("to") is None or (lead_main and body["to"] == "paseo"))
        require(job["state"] not in ("paused", "completed", "cancelled"), 409)
    if command == "tab_stop":
        require(tab != job.get("session"), 422)       # 주 세션은 pause로 멈춘다
    if command in SCOPE_COMMANDS:
        # 대화 모드에는 개발 세션·작업 사본이 없다. Paseo 세션을 그대로 쓰는 작업은 파일 범위·격리 실행이 없다.
        require(not chat and job.get("runtime") != "paseo", 409)
    if command in FLOW_COMMANDS:
        # 개발 흐름은 runtime paseo 작업에만 있다(대화 모드·이전 격리 실행 작업은 409).
        require(not chat and job.get("runtime") == "paseo", 409)
    if command not in _READ_ONLY and not chat:
        require(job["target"] in TARGETS and job["target"] in targets, 403)
    if chat and command == "message":
        require(body.get("model") is None and body.get("reasoning") is None)
    if command == "message" and "to" in body:
        # to lead는 팀장 작업에만, to paseo는 Paseo 세션이 있을 때만(대화 모드·발주 전 팀장 작업은 409) 받는다.
        if body["to"] == "lead":
            require(job.get("mode") == "lead", 409)
        else:
            require(not chat and job.get("runtime") == "paseo" and job.get("session") is not None, 409)
            # 멈춘 작업의 Paseo 세션에는 보내지 않는다(팀장에게 보내는 to lead는 멈춘 동안에도 받는다).
            require(job["state"] != "paused", 409)
    if "revision" in body:
        require(body["revision"] == job["revision"], 409)
    if command == "delete":
        # 저장된 요청과의 충돌을 먼저 확인한다. 잠금 안에서 실제 실행 상태를 별도로 읽는다.
        require(body["request_id"] not in job["commands"] and body["request_id"] not in job["applies"], 409)
        require(check_delete is not None, 409)
        check_delete(job)
        return
    if command == "approve":
        # 최종 실행은 세션이 유휴이고 보내는 중이거나 결과를 모르는 푸시가 없을 때만 받는다. 세션을 읽지 못했으면 503이다.
        require(job.get("push_state") is None and not job.get("pushing"), 409)
        require(job["state"] != "unknown", 503)
        require(job["state"] == "waiting", 409)
        return
    if command in SCOPE_COMMANDS:
        require(job["state"] not in _SCOPE_BLOCKED[command], 409)
        if command == "approve_scope":
            require(job.get("session") is not None, 409)
        return
    if command in FLOW_COMMANDS:
        # 흐름 유무(409)와 대기 요청(409)은 서비스가 연결부에서 읽어 판정한다.
        require(job.get("session") is not None and job["state"] not in ("completed", "cancelled")
                and job.get("push_state") != "unknown" and not job.get("pushing"), 409)
        return
    require(command in capabilities(job), 409)
