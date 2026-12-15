"""개발 작업 명령의 유일한 판정자. 거절은 guard.require의 상태 코드로만 알린다."""

from __future__ import annotations

from dataclasses import dataclass

from ...constants import PROFILE_NAME_PATTERN
from ..consent import BRANCH, IDENTIFIER, OBJECT, PUSH_FIELDS, PUSH_TARGETS
from ..guard import require
from ..service import NAME, matches

TARGETS = PUSH_TARGETS
COMMANDS = ("create", "list", "status", "message", "pause", "resume", "cancel", "compact",
            "complete", "reopen", "prepare_push", "recheck", "access", "approve_scope", "seed", "caller", "apply")
STATES = ("queued", "running", "waiting", "paused", "completed", "cancelled", "failed", "unknown")
ACCESS = ("approve", "auto")
TEXT_LIMIT = 32768
TITLE_LIMIT = 200
APPLY_FILES = 64

_CONTROL = {"command", "request_id", "job_id", "revision"}
# 명령별로 받을 수 있는 필드. 그 밖의 필드(경로, 세션, 토큰, 승인 여부 등)는 모두 422다.
_FIELDS = {
    "create": ({"command", "request_id", "developer", "beneficiary", "target", "title", "prompt"},
               {"model", "reasoning", "access"}),
    "list": ({"command", "developer"}, set()),
    "status": ({"command", "job_id"}, set()),
    "recheck": ({"command", "job_id"}, set()),
    "message": (_CONTROL | {"text"}, {"model", "reasoning", "access"}),
    **{name: (_CONTROL, set()) for name in
       ("pause", "resume", "cancel", "compact", "complete", "reopen", "prepare_push")},
    "access": (_CONTROL | {"access"}, set()),
    "approve_scope": (_CONTROL | {"proposal_sha256"}, set()),
    "seed": ({"command", "job_id", "generation"}, set()),
    "caller": ({"command", "job_id", "generation", "session", "tool_use_id"}, set()),
    "apply": ({"command", "request_id", "job_id", "generation", "files"}, set()),
    "push": (set(PUSH_FIELDS), set()),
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
# 대화 모드(chat) 작업의 상태별 명령. 개발 세션·푸시 명령(compact, resume, prepare_push, recheck)은 없다.
_CHAT_BY_STATE = {
    "running": ("status", "message", "pause", "cancel"),
    "waiting": ("status", "message", "complete", "cancel"),
    "completed": ("status", "reopen"),
    "cancelled": ("status",),
    "unknown": ("status", "cancel"),
}
# 정책 파일에서 대상이 빠져도 볼 수 있는 읽기 명령.
_READ_ONLY = {"status", "recheck"}


@dataclass(frozen=True)
class Caller:
    server_id: str            # 서버가 확인한 앱 신원 범위
    profiles: frozenset[str]  # 이 호출자가 개발 담당으로 배정받은 프로필


def capabilities(job: dict) -> list[str]:
    """job은 저장 행에 화면 상태(state)를 더한 내부 사전이다."""
    if job.get("mode") == "chat":
        return list(_CHAT_BY_STATE.get(job["state"], ("status",)))
    if job.get("push_state") == "unknown":
        return [] if job.get("pushing") else ["status", "recheck"]
    if job.get("session") is None and job["state"] not in ("completed", "cancelled"):
        return ["status", "cancel"]
    return list(_BY_STATE.get(job["state"], ("status",)))


def _optional(value, pattern):
    return value is None or matches(value, pattern)


def _shape(command: str, body: dict) -> None:
    require(isinstance(body, dict))
    required, optional = _FIELDS[command]
    keys = set(body)
    require(required <= keys and keys <= required | optional)
    for key in ("request_id", "job_id", "approval_id"):
        if key in body:
            require(matches(body[key], IDENTIFIER))
    for key in ("developer", "beneficiary"):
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
    if command == "push":
        require(matches(body["remote"], NAME) and matches(body["branch"], BRANCH))
        require(matches(body["commit"], OBJECT) and (body["base"] == "" or matches(body["base"], OBJECT)))
        require(matches(body["checks_sha256"], r"[a-f0-9]{64}"))
    if "target" in body:
        require(isinstance(body["target"], str))
    if "access" in body:
        require(body["access"] in ACCESS)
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


def authorize(caller: Caller, job: dict | None, command: str, body: dict, targets: dict, *,
              mode: str = "develop") -> None:
    """모든 명령은 이 함수를 지나야 한다. job은 저장 행과 현재 상태(state)를 담은 사전이다.

    mode는 create에서만 쓴다(만들 작업의 방식). 기존 작업은 저장 행의 mode를 따른다.
    """
    require(isinstance(caller, Caller) and isinstance(caller.server_id, str) and caller.server_id, 403)
    require(command in COMMANDS or command == "push")
    _shape(command, body)
    if command == "list":
        require(body["developer"] in caller.profiles, 403)
        return
    if command == "create":
        require(job is None, 409)
        require(body["developer"] in caller.profiles, 403)
        require(body["target"] in TARGETS, 403)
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
    if command in SCOPE_COMMANDS:
        # 대화 모드에는 개발 세션·작업 사본이 없다.
        require(not chat, 409)
    if command == "push":
        require(not chat, 409)
        require(body["target"] == job["target"], 403)
    if command not in _READ_ONLY and not chat:
        require(job["target"] in TARGETS and job["target"] in targets, 403)
    if chat and command == "message":
        require(body.get("model") is None and body.get("reasoning") is None)
    if "revision" in body:
        require(body["revision"] == job["revision"], 409)
    if command == "push":
        # 최종 실행은 준비된 승인이 있고 세션이 유휴이며 결과 불명이 아닐 때만 판정한다.
        require(job.get("push_state") is None and not job.get("pushing"), 409)
        require(job["state"] == "waiting", 409)
        return
    if command in SCOPE_COMMANDS:
        require(job["state"] not in _SCOPE_BLOCKED[command], 409)
        if command == "approve_scope":
            require(job.get("session") is not None, 409)
        return
    require(command in capabilities(job), 409)
