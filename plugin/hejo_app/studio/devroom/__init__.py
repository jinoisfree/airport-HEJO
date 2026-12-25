"""개발팀장 도구 hejo_devroom(계약 1.9.1 "개발팀장 도구 hejo_devroom", 사용자 결정 U11·U12).

팀장(Hermes 직원)이 HEJO 개발실 대화에서 사용자와 이야기하며 개발을 Paseo 세션에 맡길 때 쓰는 도구 하나다.
- 신원: 등록 프로필 = 호출 프로필 = 홈 프로필이고 핸들러의 session_id가 있어야 한다. 그 뒤 작업 서비스가
  (프로필, Hermes 세션)이 살아 있는 lead 작업의 팀장 대화인지 확인한다(`lead_job_for`). 인자로 작업·프로필·세션을 받지 않는다.
- op는 발주·조회·전달·추천·제안뿐이다. 시작 선택·질문 답·검토 선택·푸시·부여·동의는 사용자가 카드로만 한다(op 없음).
- 결과는 경로·저장소 주소·인증 정보·내부 id 없는 짧은 JSON 문자열이다. 실패는 `{"ok": false, "error": "..."}`.
"""

from __future__ import annotations

import hashlib
import json
import re
from typing import Any

from ...constants import PROFILE_NAME_PATTERN
from ...errors import ApiError, RelayError
from ..development.headlink import HOLD_TEXT
from ..development.jobs import SYNCING

# 로컬 개발실 호출자의 서버 id(api.py의 Caller(server_id="local")와 같다).
LOCAL_SERVER_ID = "local"

OPS = ("order", "status", "read", "tell", "recommend", "library", "history", "propose")
TARGETS = ("tool", "skill", "public")
METHODS = ("solo", "parallel", "cross")
BUILDS = ("single", "parallel")
PROVIDERS = ("claude", "codex")
PROPOSAL_KINDS = ("grant", "trial")

TITLE_MAX = 120
BRIEF_MAX = 8000
TEXT_MAX = 4000
REASON_MAX = 1000
QUERY_MAX = 200
SUMMARY_MAX = 1000
TASK_MAX = 2000
TARGET_NAME_MAX = 200
READ_DEFAULT, READ_MIN, READ_MAX = 20, 1, 50

_PROFILE = re.compile(PROFILE_NAME_PATTERN)
_TOKEN = re.compile(r"^[A-Za-z0-9][A-Za-z0-9_.:/-]{0,99}$")  # 모델 이름(예: provider/model)
_LEVEL = re.compile(r"^[A-Za-z0-9_-]{1,32}$")  # 추론 수준(예: low, high)

_MODEL_SCHEMA = {
    "type": ["object", "null"], "additionalProperties": False, "required": ["provider", "model"],
    "description": "Paseo 에이전트 모델. 모르면 생략하거나 null.",
    "properties": {
        "provider": {"type": "string", "enum": list(PROVIDERS)},
        "model": {"type": "string", "maxLength": 100},
        "thinking": {"type": ["string", "null"], "maxLength": 32, "description": "추론 수준(예: low, medium, high)"},
    },
}

TOOL_SCHEMA = {
    "name": "hejo_devroom",
    "description": (
        "HEJO 개발실의 개발팀장 도구입니다. 지금 사용자와 나누는 개발실 대화(작업 하나)에만 작용합니다. "
        "op별 용도: order=요청서를 정리해 이 작업의 Paseo 개발 세션을 한 번 만들어 발주(title, target tool|skill|public, "
        "beneficiary=혜택 받을 직원 프로필, brief=요청서 전문, 선택 model·reasoning); status=진행 상태·흐름·대기 질문·최근 보고·"
        "변경 파일·푸시 준비 여부 요약; read=최근 Paseo 기록(limit 1~50); tell=Paseo 세션에 메시지 보내기(text); "
        "recommend=진행 방식(method solo|parallel|cross)·빌드(build single|parallel)·모델 추천과 이유(reason)를 시작 카드에 표시; "
        "library=라이브러리·부여 현황과 진행 중 작업(중복 확인용); history=지난 작업 이력(선택 query); "
        "propose=사용자에게 제안 카드 띄우기(kind grant=등록·부여 제안 data{beneficiary,target,summary}, "
        "kind trial=수혜 직원 시험 과제 제안 data{beneficiary,task}). "
        "규칙: 개발 시작 선택, 질문 답, 계획·후속 검토 선택, 푸시, 부여·동의는 모두 사용자가 카드로 직접 합니다. "
        "이 도구로 대신하거나 tell로 Paseo에 대신 답하지 말고, 사용자에게 카드를 눌러 달라고 안내하세요. "
        "사용자 결정(시작 선택·질문·검토·푸시)을 기다리는 동안과 일시정지 중에는 tell이 거절됩니다. "
        "결과의 ok가 true일 때만 완료를 알리세요."
    ),
    "parameters": {
        "type": "object", "required": ["op"], "additionalProperties": False,
        "properties": {
            "op": {"type": "string", "enum": list(OPS)},
            "title": {"type": "string", "maxLength": TITLE_MAX, "description": "order·propose: 짧은 제목"},
            "target": {"type": "string", "enum": list(TARGETS), "description": "order: 만들 대상 종류"},
            "beneficiary": {"type": ["string", "null"], "maxLength": 64, "description": "order: 혜택 받을 직원 프로필 이름"},
            "brief": {"type": "string", "maxLength": BRIEF_MAX, "description": "order: Paseo에 보낼 요청서 전문"},
            "model": _MODEL_SCHEMA,
            "reasoning": {"type": ["string", "null"], "maxLength": 32, "description": "order: 추론 수준"},
            "limit": {"type": "integer", "minimum": READ_MIN, "maximum": READ_MAX, "description": "read: 가져올 기록 수(기본 20)"},
            "text": {"type": "string", "maxLength": TEXT_MAX, "description": "tell: Paseo 세션에 보낼 메시지"},
            "method": {"type": "string", "enum": list(METHODS), "description": "recommend: 진행 방식"},
            "build": {"type": ["string", "null"], "enum": [*BUILDS, None], "description": "recommend: 빌드 방식"},
            "reason": {"type": "string", "maxLength": REASON_MAX, "description": "recommend: 추천 이유"},
            "query": {"type": ["string", "null"], "maxLength": QUERY_MAX, "description": "history: 찾을 말"},
            "kind": {"type": "string", "enum": list(PROPOSAL_KINDS), "description": "propose: 제안 종류"},
            "data": {"type": "object", "description": "propose: grant면 {beneficiary, target, summary}, trial이면 {beneficiary, task}"},
        },
    },
}

# op마다 필수·선택 필드. 여기 없는 필드가 오면 거부한다.
_FIELDS: dict[str, tuple[set[str], set[str]]] = {
    "order": ({"title", "target", "brief"}, {"beneficiary", "model", "reasoning"}),
    "status": (set(), set()),
    "read": (set(), {"limit"}),
    "tell": ({"text"}, set()),
    "recommend": ({"method", "reason"}, {"build", "model"}),
    "library": (set(), set()),
    "history": (set(), {"query"}),
    "propose": ({"kind", "title", "data"}, set()),
}


class Refusal(Exception):
    """모델에게 돌려줄 짧은 한국어 거부. 경로·토큰·내부 id를 담지 않는다."""


def _text(value: Any, field: str, limit: int) -> str:
    if not isinstance(value, str) or not value.strip():
        raise Refusal(f"{field}는 비어 있지 않은 문자열이어야 합니다.")
    if len(value) > limit:
        raise Refusal(f"{field}는 {limit}자 이하여야 합니다.")
    return value.strip()


def _opt_text(value: Any, field: str, limit: int) -> str | None:
    return None if value is None else _text(value, field, limit)


def _enum(value: Any, field: str, allowed: tuple[str, ...]) -> str:
    if value not in allowed or not isinstance(value, str):
        raise Refusal(f"{field}는 {'·'.join(allowed)} 중 하나여야 합니다.")
    return value


def _profile(value: Any, field: str) -> str:
    if not isinstance(value, str) or not _PROFILE.match(value):
        raise Refusal(f"{field}는 직원 프로필 이름이어야 합니다.")
    return value


def _model(value: Any) -> dict[str, Any] | None:
    if value is None:
        return None
    if not isinstance(value, dict) or not {"provider", "model"} <= value.keys() <= {"provider", "model", "thinking"}:
        raise Refusal("model은 {provider, model, thinking} 객체이거나 null이어야 합니다.")
    provider = _enum(value["provider"], "model.provider", PROVIDERS)
    name = value["model"]
    if not isinstance(name, str) or not _TOKEN.match(name):
        raise Refusal("model.model은 모델 이름이어야 합니다.")
    thinking = value.get("thinking")
    if thinking is not None and (not isinstance(thinking, str) or not _LEVEL.match(thinking)):
        raise Refusal("model.thinking은 추론 수준 이름이거나 null이어야 합니다.")
    return {"provider": provider, "model": name, "thinking": thinking}


def _proposal_data(kind: str, data: Any) -> dict[str, str]:
    keys = {"beneficiary", "target", "summary"} if kind == "grant" else {"beneficiary", "task"}
    if not isinstance(data, dict) or data.keys() != keys:
        raise Refusal(f"{kind} 제안의 data는 {{{', '.join(sorted(keys))}}}만 가져야 합니다.")
    out = {"beneficiary": _profile(data["beneficiary"], "data.beneficiary")}
    if kind == "grant":
        out["target"] = _text(data["target"], "data.target", TARGET_NAME_MAX)
        out["summary"] = _text(data["summary"], "data.summary", SUMMARY_MAX)
    else:
        out["task"] = _text(data["task"], "data.task", TASK_MAX)
    return out


def validate(args: Any) -> tuple[str, dict[str, Any]]:
    """op와 정규화한 인자. 틀리면 Refusal."""
    if not isinstance(args, dict):
        raise Refusal("인자는 객체여야 합니다.")
    op = args.get("op")
    if not isinstance(op, str) or op not in _FIELDS:
        raise Refusal(f"op는 {'·'.join(OPS)} 중 하나여야 합니다.")
    required, optional = _FIELDS[op]
    fields = set(args) - {"op"}
    if not required <= fields:
        raise Refusal(f"{op}에는 {', '.join(sorted(required - fields))} 필드가 필요합니다.")
    if not fields <= required | optional:
        raise Refusal(f"{op}에 쓸 수 없는 필드입니다: {', '.join(sorted(fields - required - optional))}")
    a = args
    if op == "order":
        beneficiary = a.get("beneficiary")
        reasoning = a.get("reasoning")
        if reasoning is not None and (not isinstance(reasoning, str) or not _LEVEL.match(reasoning)):
            raise Refusal("reasoning은 추론 수준 이름이거나 null이어야 합니다.")
        return op, {
            "title": _text(a["title"], "title", TITLE_MAX),
            "target": _enum(a["target"], "target", TARGETS),
            "beneficiary": None if beneficiary is None else _profile(beneficiary, "beneficiary"),
            "brief": _text(a["brief"], "brief", BRIEF_MAX),
            "model": _model(a.get("model")),
            "reasoning": reasoning,
        }
    if op == "read":
        limit = a.get("limit", READ_DEFAULT)
        if limit is None:
            limit = READ_DEFAULT
        if isinstance(limit, bool) or not isinstance(limit, int) or not READ_MIN <= limit <= READ_MAX:
            raise Refusal(f"limit은 {READ_MIN}~{READ_MAX} 정수여야 합니다.")
        return op, {"limit": limit}
    if op == "tell":
        return op, {"text": _text(a["text"], "text", TEXT_MAX)}
    if op == "recommend":
        build = a.get("build")
        if build is not None:
            build = _enum(build, "build", BUILDS)
        return op, {
            "method": _enum(a["method"], "method", METHODS), "build": build,
            "model": _model(a.get("model")), "reason": _text(a["reason"], "reason", REASON_MAX),
        }
    if op == "history":
        return op, {"query": _opt_text(a.get("query"), "query", QUERY_MAX)}
    if op == "propose":
        kind = _enum(a["kind"], "kind", PROPOSAL_KINDS)
        return op, {"kind": kind, "title": _text(a["title"], "title", TITLE_MAX), "data": _proposal_data(kind, a["data"])}
    return op, {}


def tell_key(session: str, text: str) -> str:
    """같은 세션의 같은 문장은 같은 키(Hermes가 도구 호출을 다시 해도 Paseo에 두 번 가지 않는다)."""
    digest = hashlib.sha256(f"hejo-devroom-tell\0{session}\0{text}".encode("utf-8")).hexdigest()
    return "devroom-tell-" + digest[:32]


# 모델에게 돌려주지 않는 키(경로·저장소 주소·인증 정보·내부 id).
_HIDDEN_KEYS = frozenset({
    "path", "paths", "cwd", "workspace", "worktree", "workdir", "home", "repo", "repository", "remote", "remote_url",
    "url", "token", "secret", "password", "credential", "credentials", "cookie", "api_key", "key",
    "server_id", "job_id", "session", "session_id", "hermes_session", "hermes_session_id", "agent_id", "paseo_session",
})
_LOOKS_PRIVATE = re.compile(r"^(?:/|~/|[A-Za-z]:\\|file:|https?://|ssh://|git@)\S*$")
# 글 안에 섞인 절대 경로·주소(작업 사본 밖 경로, worktree, 홈 등). 값 전체가 경로인 경우는 _LOOKS_PRIVATE가 뺀다.
# 앞 글자 검사는 ASCII만 본다(한글에 바로 붙은 경로, "cwd:/…"도 가린다). 홈 아래 경로는 이름에 공백이 있어도 통째로,
# 스킴 없는 저장소 주소(host/owner/repo, user@host:path)와 URL 인코딩된 경로도 가린다(독립 재검증 지적).
_INLINE_PRIVATE = re.compile(
    r"/(?:Users|home)/[^/\n]{1,80}/[^\s'\"`<>()\[\]{},;]*"
    r"|(?<![A-Za-z0-9_./~-])(?:~|/[^\s/'\"`<>()\[\]{},;]+)(?:/[^\s'\"`<>()\[\]{},;]*)+"
    r"|(?:file:|https?://|ssh://|git@)[^\s'\"`<>()\[\]{},;]+"
    r"|\b(?:github\.com|gitlab\.com|bitbucket\.org)[/:][^\s'\"`<>()\[\]{},;]+"
    r"|\b[A-Za-z0-9_.-]+@[A-Za-z0-9.-]+:[^\s'\"`<>()\[\]{},;]+"
    r"|[^\s'\"`<>()\[\]{},;]*%2[Ff][^\s'\"`<>()\[\]{},;]*")
_MAX_ITEMS = 50
_MAX_DEPTH = 6


def scrub(value: Any, depth: int = 0) -> Any:
    """작업 서비스 결과에서 숨길 키와 경로·주소처럼 보이는 값을 뺀다(방어선, 원본 책임은 작업 서비스)."""
    if depth > _MAX_DEPTH:
        return None
    if isinstance(value, dict):
        out = {}
        for k, v in value.items():
            if not isinstance(k, str) or k.lower() in _HIDDEN_KEYS:
                continue
            if isinstance(v, str) and _LOOKS_PRIVATE.match(v):
                continue
            out[k] = scrub(v, depth + 1)
        return out
    if isinstance(value, (list, tuple)):
        return [scrub(v, depth + 1) for v in value[:_MAX_ITEMS] if not (isinstance(v, str) and _LOOKS_PRIVATE.match(v))]
    if isinstance(value, str):
        return _INLINE_PRIVATE.sub("…", value)
    if value is None or isinstance(value, (bool, int, float)):
        return value
    return str(value) if not isinstance(value, (bytes, bytearray)) else None


def _dumps(body: dict[str, Any]) -> str:
    return json.dumps(body, ensure_ascii=False, separators=(",", ":"))


def ok(op: str, result: Any) -> str:
    return _dumps({"ok": True, "op": op, "result": scrub(result)})


def refuse(message: str) -> str:
    return _dumps({"ok": False, "error": message})


_STATUS_MESSAGES = {
    400: "입력을 확인하세요.",
    403: "이 대화에서는 이 일을 할 수 없습니다.",
    404: "대상을 찾을 수 없습니다.",
    409: "지금 상태에서는 할 수 없습니다. status로 현재 상태를 확인하세요.",
    422: "입력을 확인하세요.",
    503: "개발실 연결을 확인하세요.",
}
# 사용자 결정 2026-12-15: 결정 대기(시작 선택·질문·검토·푸시)·일시정지·세션 없음일 때 tell 거절 안내.
TELL_BLOCKED = ("지금은 Paseo에 보낼 수 없어요. 사용자 결정(시작 선택·질문·검토·푸시)을 기다리는 중이거나 일시정지·발주 전입니다. "
                "결정은 사용자가 카드로 직접 하니, 사용자에게 무엇을 고르면 되는지 쉽게 설명하세요.")
_CODE = re.compile(r"^[a-z][a-z0-9_]{0,39}$")


def refuse_api(exc: ApiError) -> str:
    """ApiError는 상태별 고정 문구와 오류 코드만 알린다(메시지·details에는 경로가 섞일 수 있다).

    예외 하나: details의 hold가 정해진 멈춤 사유 코드면 그 표의 문장과 코드를 알린다(오류의 문장은 옮기지 않는다)."""
    body: dict[str, Any] = {"ok": False, "error": _STATUS_MESSAGES.get(exc.status, "요청을 처리하지 못했습니다.")}
    if isinstance(exc.code, str) and _CODE.match(exc.code):
        body["code"] = exc.code
    hold = exc.details.get("hold") if isinstance(exc.details, dict) else None
    if isinstance(hold, str) and hold in HOLD_TEXT:
        body.update(error=HOLD_TEXT[hold], hold=hold)
    return _dumps(body)


# 취소·보관된 lead 작업은 살아 있는 작업이 아니다(lead_job_for가 None). 보관·탭 op는 없다(사용자만 한다).
NO_LEAD_JOB = ("이 대화는 진행 중인 개발팀장 작업과 연결되어 있지 않습니다(작업이 취소되었거나 보관되었을 수 있습니다). "
               "사용자가 개발실에서 팀장과 대화를 시작하거나 보관을 해제해야 합니다.")


class DevroomOps:
    """작업 서비스(JobService)의 팀장 경계 함수만 부른다."""

    def __init__(self, jobs: Any, server_id: str = LOCAL_SERVER_ID):
        self.jobs = jobs
        self.server_id = server_id

    def handle(self, profile: str, session: str, args: Any) -> str:
        try:
            if not (isinstance(profile, str) and profile and isinstance(session, str) and session.strip()):
                raise Refusal("이 대화에서는 이 도구를 쓸 수 없습니다.")
            op, a = validate(args)
            job = self.jobs.lead_job_for(self.server_id, profile, session)
            if not job:
                raise Refusal(NO_LEAD_JOB)
            try:
                return ok(op, self._run(op, a, job, session))
            except ApiError as exc:
                if op == "tell" and exc.status == 409:
                    # 작업 사본을 맞추는 중이면 사용자 결정과 상관없이 잠시 뒤 다시 보내면 된다.
                    raise Refusal(SYNCING if exc.message == SYNCING else TELL_BLOCKED) from None
                raise
        except Refusal as exc:
            return refuse(str(exc))
        except ApiError as exc:
            return refuse_api(exc)
        except Exception:  # noqa: BLE001 - 내부 오류 내용(경로 등)은 모델에게 보이지 않는다
            return refuse("요청을 처리하지 못했습니다. 잠시 뒤 다시 시도하세요.")

    def _run(self, op: str, a: dict[str, Any], job: str, session: str) -> Any:
        jobs = self.jobs
        if op == "order":
            return jobs.lead_order(job, title=a["title"], target=a["target"], beneficiary=a["beneficiary"],
                                   brief=a["brief"], model=a["model"], reasoning=a["reasoning"])
        if op == "status":
            return jobs.lead_status(job)
        if op == "read":
            return jobs.lead_read(job, limit=a["limit"])
        if op == "tell":
            return jobs.lead_tell(job, a["text"], tell_key(session, a["text"]))
        if op == "recommend":
            return jobs.lead_recommend(job, method=a["method"], build=a["build"], model=a["model"], reason=a["reason"])
        if op == "library":
            return jobs.lead_library(self.server_id)
        if op == "history":
            return jobs.lead_history(self.server_id, query=a["query"])
        if op == "propose":
            return jobs.lead_propose(job, kind=a["kind"], title=a["title"], data=a["data"])
        raise Refusal("지원하지 않는 op입니다.")  # validate가 막으므로 오지 않는다


def make_handler(ctx, home_profile, relay=None):
    """hejo_studio와 같은 신원 대조: 등록 프로필 == ctx.profile_name == 홈 프로필, session_id 필수."""
    registered = ctx.profile_name
    origin = home_profile()

    def handler(args, **kwargs):
        try:
            session = kwargs.get("session_id")
            if not (isinstance(session, str) and session.strip()):
                return refuse("이 대화에서는 이 도구를 쓸 수 없습니다.")
            if not (registered and registered == origin == ctx.profile_name == home_profile()):
                return refuse("이 직원은 이 도구를 쓸 수 없습니다.")
            validate(args)
            if relay is None:
                return refuse(_STATUS_MESSAGES[503])
            result = relay(registered, session, args)
            return result if isinstance(result, str) else refuse(_STATUS_MESSAGES[503])
        except Refusal as exc:
            return refuse(str(exc))
        except RelayError as exc:
            return refuse(exc.message)
        except ApiError as exc:
            return refuse_api(exc)
        except Exception:  # noqa: BLE001
            return refuse(_STATUS_MESSAGES[503])

    return handler
