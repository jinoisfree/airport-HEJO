"""사용자 원문 한 건을 기존 직원·주제 서비스에 연결한다. 확인 대기는 프로세스 안에서만 유지한다."""

from __future__ import annotations

import re
import secrets
import time
from dataclasses import dataclass, replace
from typing import TYPE_CHECKING, Any

from .constants import AGENT_REASONING_VALUES, REASONING_VALUES
from . import errors, hire_template
from .errors import ApiError
from .head import natural as head_natural

if TYPE_CHECKING:
    from .service import Service


_ASK = r"[을를은는이가]?\s*(?:좀\s*)?(?:알려|보여|조회해?|확인해?|뭐야|뭐가\s*있어|누구야|누가\s*있어)?\s*(?:줘|주세요|줄래|요)?"
_TOOL = r"(?:도구|툴셋|스킬)"
_TOOL_NAMES = {"웹검색": "web", "인터넷검색": "web", "브라우저": "browser", "터미널": "terminal",
               "파일": "file", "메모리": "memory", "코드실행": "code_execution"}
_HIRE = re.compile(r"(?:새\s*)?(\w+)\s+([a-z0-9][a-z0-9_-]{0,63})(?:을|를)?\s*(?:고용|채용)(?:해)?\s*(?:줘|주세요)?")
_RENAME = re.compile(r"(?:이\s*)?(주제|프로젝트)\s*(?:이름|제목)(?:을|를)?\s+(.+?)(?:으로|로)\s*바꿔\s*(?:줘|주세요)?")
_LEAD = re.compile(r"([a-z0-9][a-z0-9_-]{0,63})(?:을|를)?\s*(?:프로젝트\s*)?담당(?:자)?로\s*(?:지정해|바꿔)\s*(?:줘|주세요)?")
_NAME = r"[\w./:+-]{1,160}?"
_TOGGLE = re.compile(
    rf"(?:({_TOOL})\s+({_NAME})|({_NAME})\s*({_TOOL}))(?:을|를)?\s*"
    r"(켜|꺼|활성화|비활성화)(?:해)?\s*(?:줘|주세요|줄래|요)?"
)
_SET = re.compile(
    rf"(?:(이\s*주제(?:에서만|에서|만)?|기본|직원\s*기본|프로필)\s*)?"
    rf"(모델|추론(?:\s*(?:수준|강도))?)(?:을|를|은|는)?\s+({_NAME})"
    r"(?:으로|로)?\s*(?:바꿔|변경해?|설정해?|돌려|해)\s*(?:줘|주세요|줄래|요)?"
)
_CONFIRM = re.compile(r"설정\s*확인\s+([0-9]+)")
_EFFORT = {"최소": "minimal", "낮게": "low", "낮음": "low", "보통": "medium", "중간": "medium",
           "높게": "high", "높음": "high", "최대": "max", "끔": "none"}


def _display(value: Any) -> str:
    if isinstance(value, dict):
        return f"{value['provider']}/{value['id']}"
    if isinstance(value, bool):
        return "켬" if value else "끔"
    return value or "기본값 따름"


def _connection(item: dict) -> str:
    return " (연결 필요)" if item.get("configured") is False else ""


def _query_kind(text: str) -> str | None:
    def asks(subject: str) -> bool:
        return bool(re.fullmatch(rf"(?:현재\s*|지금\s*|쓸\s*수\s*있는\s*|사용\s*가능한\s*)?(?:{subject})"
                                 rf"(?:\s*(?:목록|상태|리스트))?{_ASK}", text))

    if asks(r"채팅\s*관리\s*도움말|관리\s*기능|채팅으로\s*할\s*수\s*있는\s*일"):
        return "help"
    if asks(r"프로젝트|주제|이 프로젝트|프로젝트 정보|대기|내 답이 필요한 일"):
        return "project"
    if asks(r"직원(?:과\s*도구)?|직원들|프로필"):
        return "agents"
    if asks(r"(?:(?:고용|채용|직원|역할)\s*)?템플릿|고용할\s*수\s*있는\s*직원"):
        return "templates"
    if asks(r"모델\s*(?:목록|리스트)|(?:쓸\s*수\s*있는|사용\s*가능한)\s*모델"):
        return "models"
    if asks(r"(?:내\s*|네\s*|너의\s*|이\s*직원\s*)?(?:도구|툴셋|스킬|도구(?:와|랑|,)\s*스킬|직원\s*정보)"):
        return "tools"
    if asks(r"(?:이\s*주제(?:의)?\s*)?(?:기본\s*|직원\s*|프로필\s*)?(?:설정|모델|추론(?:\s*강도)?|모델과\s*추론|승인\s*설정)"):
        return "settings"
    if asks(r"(?:이\s*주제\s*)?(?:맥락|컨텍스트)(?:\s*사용량|[이가]?\s*얼마나\s*남았어)?"):
        return "context"
    return None


async def _query(service: Service, topic: str, profile: str, text: str, kind: str) -> str | None:
    if kind == "help":
        return ("직원 목록 · 고용 템플릿 · 도구와 스킬 · 모델 목록 · 이 주제 설정 · 맥락 사용량\n"
                "예시 — web 도구 켜줘, 이 주제 추론을 중간으로 바꿔줘, 리서처 example2 고용해줘\n"
                "프로젝트 정보 · 주제 목록 · 대기 목록 · 주제 제목을 새 이름으로 바꿔줘\n"
                "헤드가 있으면 예약은 헤드에게 말해 주세요. 헤드가 없어도 예약 화면에서 만들 수 있어요. "
                "금융 예약은 헤드가 금융 총괄에게 맡깁니다.")
    if kind == "project":
        pid = service.get_topic(topic)["project_id"]
        if "주제" in text:
            page = service.list_topics(pid, {})
            return "최근 주제\n" + "\n".join(f"{t['title']} · {t['status']}" for t in page["items"])
        if "대기" in text or "내 답" in text:
            pending = service.list_pending({"project_id": pid})
            return (f"이 프로젝트의 허락·질문 {pending['count']}건, 대기 카드 주제 {len(pending['card_topics'])}개"
                    + (" 이상" if pending["truncated"] else ""))
        if "목록" in text or "리스트" in text:
            return "최근 프로젝트\n" + "\n".join(p["name"] for p in service.list_projects({})["items"])
        project = service.get_project(pid)
        members = ", ".join(m["profile"] for m in project["members"])
        return f"{project['name']} · 담당 {project['lead_profile'] or '없음'} · 멤버 {members}"
    if kind == "agents":
        agents = (await service.list_agents())["items"]
        rows = [f"{a['display_name']} ({a['profile']}) · {a['role'] or '역할 미지정'}" for a in agents]
        if "도구" not in text:
            return "\n".join(rows) or "등록된 직원이 없습니다."
        kind, text = "tools", "도구"
        heading = "\n".join(rows) + "\n"
    else:
        heading = ""
    if kind == "templates":
        templates = (await service.hire_templates())["templates"]
        rows = []
        for t in templates:
            tools = ", ".join(i["name"] + _connection(i) for i in t["toolsets"])
            rows.append(f"{t['label']} ({t['id']}) · {t['description']}\n도구 {tools or '없음'} · 스킬 {', '.join(t['skills']) or '없음'}")
        return "\n".join(rows) or "고용 템플릿이 없습니다."
    if kind == "models":
        models = (await service.models({"agent": profile}))["models"]
        return f"{profile} 모델 목록\n" + ("\n".join(map(_display, models)) or "목록이 비어 있습니다.")
    if kind == "tools":
        info = await service.agent_info(profile)
        rows = [heading + f"{info['display_name']} ({profile}) · {info['role'] or '역할 미지정'}"]
        for field, label in (("toolsets", "도구"), ("skills", "스킬")):
            if label in text or "정보" in text or label == "도구" and "툴셋" in text:
                names = [f"{i['name']} {_display(i['enabled'])}{_connection(i)}" for i in info[field]]
                rows.append(f"{label} " + (", ".join(names) or "목록 없음"))
        return "\n".join(rows)
    if kind == "settings":
        cfg = await service.agent_config(profile)
        settings = service.get_settings(topic, profile)
        approval = cfg["approvals"]
        return (f"{profile} 기본 모델 {_display(cfg['model'])} · 추론 {_display(cfg['reasoning'])} · "
                f"승인 {approval['mode']} ({approval['timeout']}초)\n"
                f"이 주제 모델 {_display(settings['model']['value'])} · 추론 {_display(settings['reasoning']['value'])} · "
                f"허용 {settings['permission']['value']}")
    if kind == "context":
        ctx = await service.context(topic, profile)
        used, limit = (ctx[k] if ctx[k] is not None else "미상" for k in ("used", "limit"))
        return f"{profile} 이 주제의 맥락 사용량 {used} / {limit} 토큰" + (" (추정)" if ctx["estimated"] else "")
    return None


@dataclass(frozen=True)
class _Change:
    field: str
    before: Any
    after: Any
    local: bool = False
    item: str = ""
    connection: str = ""
    source: str | None = None

    def describe(self, profile: str) -> str:
        if self.field == "head":
            return self.connection
        if self.field == "hire":
            return f"프로젝트 {self.before}에 {self.item} 프로필을 새로 만들어 배치합니다.\n{self.connection}"
        if self.field in ("title", "name", "lead_profile"):
            label = {"title": "주제 제목", "name": "프로젝트 이름", "lead_profile": "프로젝트 담당"}[self.field]
            return f"{label} {self.before or '없음'} → {self.after}"
        scope = "이 주제에만 적용" if self.local else "직원 기본값으로 앱 밖에도 적용"
        label = {"model": "모델", "reasoning": "추론", "skills": "스킬", "toolsets": "도구"}[self.field]
        item = f" {self.item}" if self.item else ""
        return f"{profile} · {scope}\n{label}{item} {_display(self.before)} → {_display(self.after)}{self.connection}"


async def _prepare(service: Service, topic: str, profile: str, text: str) -> _Change | str | None:
    command = head_natural.parse(text) if service.head_desk is not None else None
    if command is not None and command.kind != "status":  # 헤드 지정·해제, 헤드 관리 켬/끔, 기억 다시 만들기(계약 6절)
        prepared = await service.head_desk.prepare(command)
        if isinstance(prepared, str):
            return prepared
        return _Change("head", prepared[0], command, connection=prepared[1])
    if match := _HIRE.fullmatch(text):
        template, name = match.groups()
        options = (await service.hire_templates())["templates"]
        role = next((t for t in options if template in (t["id"], t["label"])), None)
        if not role:
            return "고용 템플릿 목록에서 역할을 선택해 주세요."
        project = service.get_project(service.get_topic(topic)["project_id"])
        tools = ", ".join(t["name"] + _connection(t) for t in role["toolsets"])
        source = hire_template.source(service.store)
        detail = f"{role['label']} · {source} 프로필 복제 · 도구 {tools} · 스킬 {', '.join(role['skills']) or '없음'}"
        return _Change("hire", project["name"], {"template": role["id"], "name": name, "project_id": project["id"]},
                       item=name, connection=detail, source=source)
    if match := _RENAME.fullmatch(text):
        current = service.get_topic(topic)
        if match[1] == "주제":
            return _Change("title", current["title"], match[2].strip())
        return _Change("name", service.get_project(current["project_id"])["name"], match[2].strip())
    if match := _LEAD.fullmatch(text):
        project = service.get_project(service.get_topic(topic)["project_id"])
        if not any(m["profile"] == match[1] for m in project["members"]):
            return "이 프로젝트 멤버 중에서 담당을 지정해 주세요."
        return _Change("lead_profile", project["lead_profile"], match[1])
    toggle = _TOGGLE.fullmatch(text)
    if toggle:
        kind, name, first, last, verb = toggle.groups()
        field = "skills" if (kind or last) == "스킬" else "toolsets"
        info = await service.agent_info(profile)
        matches = [i for i in info[field] if i["name"] == (name or first)]
        if len(matches) != 1:
            return f"{profile}의 {kind or last} 목록에서 정확한 이름 하나를 골라 주세요."
        item = matches[0]
        return _Change(field, item["enabled"], verb in ("켜", "활성화"), item=item["name"], connection=_connection(item))

    match = _SET.fullmatch(text)
    if not match:
        return None
    scope, kind, raw = match.groups()
    if not scope:
        return "변경 범위를 지정해 주세요. ‘이 주제에서만’ 또는 ‘직원 기본’을 앞에 붙여 주세요."
    local = scope.startswith("이")
    field = "model" if kind == "모델" else "reasoning"
    if raw in ("기본", "기본값", "초기값") and (local or field == "reasoning"):
        after = None
    elif field == "model":
        models = (await service.models({"agent": profile}))["models"]
        options = [m for m in models if raw in (m["id"], _display(m))]
        if len(options) != 1:
            return "모델 목록에서 제공자/모델 이름을 하나 골라 주세요."
        after = {k: options[0][k] for k in ("provider", "id")}
    else:
        effort = _EFFORT.get(raw, raw.lower())
        allowed = REASONING_VALUES if local else AGENT_REASONING_VALUES
        after = effort.capitalize() if local else effort
        if after not in allowed:
            return "선택할 수 있는 추론 수준은 " + ", ".join(allowed) + "입니다."
    before = service.get_settings(topic, profile)[field]["value"] if local else (await service.agent_config(profile))[field]
    return _Change(field, before, after, local)


@dataclass(frozen=True)
class _Pending:
    text: str
    change: _Change
    number: str
    deadline: float
    cost: bool


class NaturalControl:
    def __init__(self) -> None:
        self._pending: dict[tuple[str, str], _Pending] = {}

    def discard_topic(self, topic_id: str) -> None:
        self._pending = {key: change for key, change in self._pending.items() if key[0] != topic_id}

    def _offer(self, key: tuple[str, str], text: str, change: _Change, warning: str = "") -> str:
        # 첫 확인의 재전송이 비용 동의로 해석될 가능성을 없앤다.
        number = f"{secrets.randbelow(500_000) + (500_000 if warning else 0):06d}"
        self._pending[key] = _Pending(text, change, number, time.monotonic() + 120, bool(warning))
        prompt = change.describe(key[1])
        if change.field == "model":
            prompt += "\n비용이 달라질 수 있습니다." + ("" if change.local else " 기본 모델은 새 세션부터 적용됩니다.")
        if warning:
            prompt += f"\n추가 비용 확인이 필요합니다. {warning}"
        return prompt + f"\n2분 안에 ‘설정 확인 {number}’ 또는 ‘설정 취소’를 보내 주세요."

    def _left_to_head(self, service: Service, key: tuple[str, str], text: str) -> bool:
        """받는 직원이 지금의 헤드라서 헤드에게 넘길 글인가(계약 1.12절 **헤드에게 보낸 글**). 이 판정은 여기서만 한다.
        여기 남는 것은 헤드 상태 조회와 기억 다시 만들기, 확인번호 입력, 기다리는 번호가 있을 때의 취소다."""
        if not service._is_head(key[1], key[0]):
            return False
        pending = self._pending.get(key)
        if text == "설정 취소":
            return pending is None or pending.deadline <= time.monotonic()
        if _CONFIRM.fullmatch(text):
            return False
        command = head_natural.parse(text) if service.head_desk is not None else None
        return command is None or command.kind not in ("status", "rebuild")

    def intent(self, service: Service, topic_id: str, profile: str, text: str) -> tuple[str, str] | None:
        """전달 순서를 정할 때와 실행할 때 같은 문법을 쓴다. 확인 번호를 만들거나 소비하지 않는다."""
        text = text.strip()
        if len(text) > 256 or len(text.splitlines()) != 1:
            return None
        key = (topic_id, profile)
        if self._left_to_head(service, key, text):
            return None
        if text == "설정 취소" or _CONFIRM.fullmatch(text):
            return "confirmation", text
        text = text.rstrip("?!。.")
        # 요청 전체가 도구 변경일 때만 한글 이름을 공식 툴셋 이름으로 바꾼다.
        alias = re.fullmatch(r"(웹\s*검색|인터넷\s*검색|브라우저|터미널|파일|메모리|코드\s*실행)"
                             r"(?:\s*(?:도구|기능))?[을를]?\s*((?:켜|꺼|활성화|비활성화)(?:해)?\s*(?:줘|주세요|줄래|요)?)",
                             text)
        if alias:
            name = _TOOL_NAMES["".join(alias[1].split())]
            text = f"도구 {name} {alias[2]}"
        if re.fullmatch(r"(?:이\s*주제(?:에서만)?\s*|기본\s*)?(?:승인|허용|허락)(?:\s*모드)?[을를]?\s*"
                        r"(?:꺼|해제|생략|우회|바이패스|Bypass|off).*", text, re.I):
            return "permission", text
        command = head_natural.parse(text) if service.head_desk is not None else None
        if command is not None and command.kind == "status":
            return "status", text
        if command is not None or any(pattern.fullmatch(text) for pattern in (_SET, _TOGGLE, _HIRE, _RENAME, _LEAD)):
            return "change", text
        kind = _query_kind(text)
        return (kind, text) if kind else None

    async def handle(self, service: Service, topic_id: str, profile: str, text: str) -> str | None:
        key = (topic_id, profile)
        now = time.monotonic()
        self._pending = {k: p for k, p in self._pending.items() if p.deadline > now}
        intent = self.intent(service, topic_id, profile, text)
        if intent is None:
            return None
        kind, text = intent
        if text == "설정 취소":
            return "설정 변경을 취소했습니다." if self._pending.pop(key, None) else "대기 중인 설정 변경이 없습니다."
        try:
            confirm = _CONFIRM.fullmatch(text)
            if confirm:
                if service._is_head(profile, topic_id):
                    pending = self._pending.get(key)
                    if pending and pending.change.field == "head" and pending.change.after.kind == "rebuild":
                        # 헤드로 지정되면 지정 판(revision)이 오른다. 하는 일은 같으므로 지금 판에 맞춰 그대로 실행되게 한다.
                        change = replace(pending.change, before=service.head.mem.state().revision)
                        self._pending[key] = replace(pending, change=change)
                    else:  # 헤드가 되기 전에 받은 번호는 버린다. 그러면 handle이 만료 문장으로 답한다.
                        self._pending.pop(key, None)
                pending = self._pending.pop(key, None)  # 첫 await 전에 소비해 중복 실행을 막는다.
                if not pending or pending.number != confirm[1]:
                    return "확인번호가 다르거나 만료되었습니다. 변경을 다시 요청해 주세요."
                current = await _prepare(service, topic_id, profile, pending.text)
                if current != pending.change or time.monotonic() >= pending.deadline:
                    return "대상이나 현재 값이 바뀌었거나 시간이 지났습니다. 다시 요청해 주세요."
                try:
                    return await self._apply(service, key, pending)
                except ApiError as error:
                    if error.code == "head_tool_required" or (pending.change.field == "hire" and error.code == "setting_conflict"):
                        return error.message
                    raise
            if kind == "permission":
                return "승인 해제는 앱에서 직접 확인해 주세요."
            if kind == "status":
                return await service.head_desk.status_text()
            if kind == "change":
                self._pending.pop(key, None)
                change = await _prepare(service, topic_id, profile, text)
                if not isinstance(change, _Change):
                    return change
                if (change.field == "toolsets" and service.head_desk is not None
                        and service.head_desk.turns_off_head_tool(profile, change.item, change.after)):
                    return errors.head_tool_required(profile).message  # 글을 읽는 사이에 헤드가 됐다. 번호를 내지 않는다
                if change.before == change.after:
                    return f"이미 요청한 값입니다.\n{change.describe(profile)}"
                return self._offer(key, text, change)
            return await _query(service, topic_id, profile, text, kind)
        except ApiError as error:
            return f"설정 처리 결과를 확인하지 못했습니다 ({error.code}). 현재 값을 다시 조회해 주세요."

    async def _apply(self, service: Service, key: tuple[str, str], pending: _Pending) -> str:
        topic, profile = key
        change = pending.change
        field = change.field
        if field == "head":
            return await service.head_desk.apply(change.after)
        body = {field: change.after}
        if field in ("hire", "title", "name", "lead_profile"):
            pid = service.get_topic(topic)["project_id"]
            if field == "hire":
                result = await service.hire(change.after, expected_source=change.source)
                if not any(m["profile"] == change.item for m in service.get_project(pid)["members"]):
                    return "직원 배치를 확인하지 못했습니다. 프로젝트 정보를 확인해 주세요."
                missing = result["needs_connection"] + result["toolsets_unavailable"] + result["skills_unavailable"]
                return f"{change.item} 고용과 배치를 확인했습니다. 연결 또는 확인이 필요한 항목 {len(missing)}개."
            if field == "title":
                service.rename_topic(topic, body)
                saved = service.get_topic(topic)
            else:
                if field == "name":
                    await service.update_project(pid, body)
                else:
                    service.set_lead(pid, {"profile": change.after})
                saved = service.get_project(pid)
            return change.describe(profile) + (" 저장 완료" if saved[field] == change.after else " 저장 확인 실패")
        if change.item:
            put = service.put_agent_toolset if field == "toolsets" else service.put_agent_skill
            result = await put(profile, change.item, {"enabled": change.after})
            if result["name"] != change.item or result["enabled"] != change.after:
                return "변경 후 상태가 요청과 다릅니다. 목록을 다시 확인해 주세요."
            return f"{profile} · {change.item} {_display(result['enabled'])}{_connection(result)}"
        if change.local:
            result = (await service.put_settings(topic, profile, body))[field]
            if not result["applied"]:
                return f"저장했지만 적용되지 않았습니다 ({result.get('reason') or '이유 미상'})."
            actual = result["value"]
        else:
            if pending.cost:
                body["confirm"] = True
            try:
                actual = (await service.put_agent_config(profile, body))[field]
            except ApiError as error:
                if field == "model" and error.code == "confirmation_required" and not pending.cost:
                    return self._offer(key, pending.text, change, error.message)
                raise
        if actual != change.after:
            return f"저장 결과가 요청과 다릅니다. 현재 값은 {_display(actual)}입니다."
        return "저장했습니다.\n" + change.describe(profile)
