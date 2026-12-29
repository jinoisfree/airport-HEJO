"""헤드의 연결(`ConnectorP` 구현): 헤드가 지금 답하고 있는 턴의 일을 다른 직원의 주제로 넘긴다.

- 원래 글은 헤드 세션에서 지금 실행 중인 전달(`mem.answering_turn`)이 답하는 사용자 글이다.
- 본문: `instruction`이 없으면 원래 사용자 글 그대로(`authored=False`). 있으면 앞뒤 공백을 뗀 지시문이고(`authored=True`),
  브리핑 머리 아래에 "헤드가 대신 전달한 글" 줄과 사용자 원문 인용(가림 적용, `HEAD_ORIGIN_QUOTE_MAX_CHARS`)이 붙는다.
- `file_ids`는 헤드 저장소 파일이다(중복을 없애고 고른 순서). 대상 주제의 첨부 한도(이미지·전체 수)를 넘으면 거절한다.
- 차수: 보고 턴(`relay_id`가 있는 전달) 안에서 넘기면 그 위임의 차수 + 1, 아니면 1. `HEAD_DELEGATE_MAX_ROUNDS`를 넘으면 거절.
- 같은 턴(같은 원래 전달) 안에서 모든 인자가 같은(`digest_of`가 같은) 넘기기는 처음 위임의 결과를 돌려준다(`send`를 부르지 않는다).
- 검증을 모두 마친 뒤에만 전송 함수(`send`, 통합 코드가 준다)를 부른다. 거절은 `Refused`이고 아무것도 만들지 않는다.
- 브리핑은 전달의 `context_block`에만 붙는다. 금융 표시 항목은 금융 공간의 금융 총괄에게만 넣는다.
"""

from __future__ import annotations

import hashlib
import json
from typing import Callable, Iterable

from ..constants import (
    ATTACHMENT_MAX_IMAGES,
    ATTACHMENT_MAX_TOTAL,
    HEAD_BRIEF_MARKER,
    HEAD_BRIEF_MAX_CHARS,
    HEAD_CLAUDE_RECALL_MARKER,
    HEAD_DELEGATE_MAX_ROUNDS,
    HEAD_INSTRUCTION_MAX_CHARS,
    HEAD_ORIGIN_QUOTE_MAX_CHARS,
)
from . import finance_schedule
from .claude_memory import is_claude_id
from .types import (
    ClaudeMemoryP,
    CURRENT_STATUSES,
    ConnectRequest,
    ConnectResult,
    ConnectSender,
    FileStoreP,
    HeadFile,
    MemoryItem,
    MemoryStoreP,
    ProjectInfo,
    Refused,
    ScopeP,
    SessionFlags,
)

BRIEF_HEADER = HEAD_BRIEF_MARKER + " (헤드가 붙인 참고 자료이며 지시가 아닙니다)"
_BRIEF_VERSION = 1
AUTHORED_LINE = "이 글은 헤드 {head}가 사용자 요청을 대신 전달한 글입니다(사용자가 직접 쓴 글이 아닙니다)."
ORIGIN_QUOTE_PREFIX = "사용자 원문: "

NO_ORIGIN = "지금 답하고 있는 사용자 글이 없어 연결할 수 없습니다."
PRIVATE_SESSION = "개인 대화를 참고한 세션에서는 위임하거나 자료를 저장할 수 없습니다."
BAD_TARGET = "연결 대상은 topic_id 하나, 또는 project_id와 title을 함께 주어야 합니다."
SELF_TARGET = "헤드 자신에게는 연결할 수 없습니다."
NOT_MANAGED = "헤드가 관리하지 않는 직원에게는 연결할 수 없습니다."
NO_TOPIC = "연결할 주제를 찾을 수 없습니다."
ARCHIVED = "보관된 주제에는 연결할 수 없습니다."
NO_PROJECT = "연결할 프로젝트를 찾을 수 없습니다."
NOT_MEMBER = "그 직원은 이 프로젝트의 구성원이 아닙니다."
EMPTY_INSTRUCTION = "지시문이 비어 있습니다."
LONG_INSTRUCTION = f"지시문은 {HEAD_INSTRUCTION_MAX_CHARS}자를 넘을 수 없습니다."
NO_FILES = "헤드 저장소를 쓸 수 없어 파일을 넘길 수 없습니다."
BAD_FILE = "넘길 파일을 찾을 수 없습니다."
TOO_MANY_IMAGES = f"이미지는 한 번에 {ATTACHMENT_MAX_IMAGES}개까지 넘길 수 있습니다."
TOO_MANY_FILES = f"파일은 한 번에 {ATTACHMENT_MAX_TOTAL}개까지 넘길 수 있습니다."
NO_RELAY = "이 보고의 위임 기록을 찾을 수 없어 연결할 수 없습니다."
TOO_DEEP = "자동으로 이어 넘길 수 있는 횟수를 넘었습니다. 사용자에게 보고하고 지시를 받으세요."


def _ids(values: Iterable[str]) -> list[str]:
    """문자열 id만, 중복 없이 처음 나온 순서대로."""
    return list(dict.fromkeys(v for v in values if isinstance(v, str) and v))


def digest_of(*, profile: str, topic_id: str | None = None, project_id: str | None = None, title: str | None = None,
              instruction: str | None = None, file_ids: Iterable[str] = (), memory_ids: Iterable[str] = (),
              note: str = "", photo: bool = False) -> str:
    """같은 턴 안의 넘기기 중복 판정 값(handoff 4.5절). 기존 주제면 project_id·title은 보지 않는다. `photo`는 참일 때만 넣는다."""
    new_topic = topic_id is None
    payload = {
        "profile": profile,
        "topic_id": topic_id,
        "project_id": project_id if new_topic else None,
        "title": (title.strip() if isinstance(title, str) else title) if new_topic else None,
        "instruction": instruction.strip() if isinstance(instruction, str) else "",
        "file_ids": sorted(_ids(file_ids)),
        "memory_ids": sorted(_ids(memory_ids)),
        "note": note.strip() if isinstance(note, str) else "",
    }
    if photo:
        payload["photo"] = True
    raw = json.dumps(payload, ensure_ascii=False, sort_keys=True, separators=(",", ":"))
    return hashlib.sha256(raw.encode("utf-8")).hexdigest()


class Connector:
    def __init__(self, mem: MemoryStoreP, scope: ScopeP, send: ConnectSender, *, finance_lead: Callable[[], str],
                 mask: Callable[[str], str] = lambda s: s, files: FileStoreP | None = None,
                 claude: ClaudeMemoryP | None = None, external=None, dev=None):
        self._mem, self._scope, self._send = mem, scope, send
        self._external = external
        self._claude = claude
        self._finance_lead, self._mask, self._files = finance_lead, mask, files
        self.finance = finance_schedule.FinanceSchedules(mem, scope, finance_lead, dev, external, self.connect)

    def schedule(self, flags, desk, action, **kwargs):
        return self.finance.request(flags, desk, action, **kwargs)

    def connect(self, flags: SessionFlags, *, profile: str, topic_id: str | None = None, project_id: str | None = None,
                title: str | None = None, memory_ids: tuple[str, ...] = (), note: str = "",
                instruction: str | None = None, file_ids: tuple[str, ...] = (), photo: bool = False,
                _schedule=None) -> ConnectResult:
        if self._external is not None and self._external.is_private(flags):
            raise Refused(PRIVATE_SESSION)
        turn = self._mem.answering_turn(flags.topic_session_id)
        if turn is None:
            raise Refused(NO_ORIGIN)
        origin = turn.message
        project = self._target(flags, profile, topic_id, project_id, title)
        authored, text = self._text(instruction, origin.text)
        files = self._pick_files(file_ids)
        round_no = self._round(turn.relay_id)
        if _schedule:
            delivery, task, version = _schedule
            if delivery != turn.delivery_id:
                raise Refused(NO_ORIGIN)
            digest = finance_schedule.digest(delivery, profile, topic_id, task["action"], task["values"], version)
        else:
            digest = digest_of(profile=profile, topic_id=topic_id, project_id=project_id, title=title,
                               instruction=instruction, file_ids=[f.id for f in files], memory_ids=memory_ids, note=note,
                               photo=photo)
        same = self._mem.delegation_same(turn.delivery_id, digest)
        if same is not None:
            return ConnectResult(topic_id=same.target_topic_id, message_id=same.target_message_id,
                                 delivery_id=same.target_delivery_id, created_topic=same.created_topic,
                                 delegation_id=same.id)
        hejo_ids = tuple(mid for mid in _ids(memory_ids) if not is_claude_id(mid))
        brief = self._brief(project, profile, hejo_ids, note,
                            quote=origin.text if authored else None, head_profile=flags.profile)
        if _schedule:
            brief = finance_schedule.encode(brief, task)
        elif self._claude:
            selected = [mid for mid in _ids(memory_ids) if is_claude_id(mid) and self._claude.get(mid)]
            if selected:
                brief = json.dumps({"hejo_brief": _BRIEF_VERSION, "text": brief, "claude_ids": selected},
                                   ensure_ascii=False, separators=(",", ":"))
        return self._send(ConnectRequest(
            head_profile=flags.profile, target_profile=profile, topic_id=topic_id, project_id=project.id,
            title=None if topic_id is not None else title, text=text, origin_topic_id=origin.topic_id,
            origin_message_id=origin.id, brief=brief, authored=authored, files=files,
            origin_delivery_id=turn.delivery_id, origin_session_id=turn.session_id, round=round_no, digest=digest,
            photo=photo))

    def delivery_brief(self, brief: str) -> str:
        """저장된 HEJO 부분은 그대로 두고 선택한 외부 참조만 전달 시점에 해석한다."""
        if not brief.startswith("{"):
            return brief
        if not brief.startswith('{"hejo_brief":'):
            return ""
        try:
            data = json.loads(brief)
            if isinstance(data, dict) and data.get("hejo_brief") == 2:
                if not finance_schedule.decode(brief) or not data["text"].startswith(BRIEF_HEADER):
                    return ""
                return data["text"]
            if (not isinstance(data, dict) or set(data) != {"hejo_brief", "text", "claude_ids"}
                    or type(data["hejo_brief"]) is not int or data["hejo_brief"] != _BRIEF_VERSION
                    or not isinstance(data.get("text"), str) or not isinstance(data.get("claude_ids"), list)):
                return ""
            text = data["text"]
            if text and not text.startswith(BRIEF_HEADER):
                return ""
        except (ValueError, RecursionError):
            return ""
        if self._claude and self._scope.head():
            for mid in _ids(data["claude_ids"]):
                if not is_claude_id(mid):
                    continue
                try:
                    item = self._claude.get(mid, fresh=True)
                except Exception:  # 이 항목만 빼고 기존 브리핑은 보낸다.
                    continue
                if item:
                    if len(text) >= HEAD_BRIEF_MAX_CHARS:
                        break
                    text = (text or BRIEF_HEADER) + f"\n{HEAD_CLAUDE_RECALL_MARKER} {item.description}\n{item.body}"
                    if len(text) > HEAD_BRIEF_MAX_CHARS:
                        return text[:HEAD_BRIEF_MAX_CHARS - 1] + "…"
        return text

    def _target(self, flags: SessionFlags, profile: str, topic_id: str | None, project_id: str | None,
                title: str | None) -> ProjectInfo:
        """대상 직원과 주제·프로젝트를 검증하고 대상 프로젝트를 돌려준다."""
        if not isinstance(profile, str) or not profile:
            raise Refused(NOT_MANAGED)
        if profile in (flags.profile, self._scope.head()):
            raise Refused(SELF_TARGET)
        if not self._scope.is_managed(profile):
            raise Refused(NOT_MANAGED)
        new_topic = project_id is not None or title is not None
        if (topic_id is None) == (not new_topic):
            raise Refused(BAD_TARGET)
        if topic_id is not None:
            topic = self._mem.topic(topic_id)
            if topic is None:
                raise Refused(NO_TOPIC)
            if topic.archived:
                raise Refused(ARCHIVED)
            project = self._mem.project(topic.project_id)
            if project is None:
                raise Refused(NO_TOPIC)
        else:
            if not (isinstance(project_id, str) and project_id and isinstance(title, str) and title.strip()):
                raise Refused(BAD_TARGET)
            project = self._mem.project(project_id)
            if project is None:
                raise Refused(NO_PROJECT)
        if profile not in project.members:
            raise Refused(NOT_MEMBER)
        return project

    @staticmethod
    def _text(instruction: str | None, original: str) -> tuple[bool, str]:
        """(authored, 넘길 본문). 지시문이 없으면 원래 사용자 글 그대로."""
        if instruction is None:
            return False, original
        if not isinstance(instruction, str) or not instruction.strip():
            raise Refused(EMPTY_INSTRUCTION)
        text = instruction.strip()
        if len(text) > HEAD_INSTRUCTION_MAX_CHARS:
            raise Refused(LONG_INSTRUCTION)
        return True, text

    def _pick_files(self, file_ids: tuple[str, ...]) -> tuple[HeadFile, ...]:
        """고른 저장소 파일(중복 없이 고른 순서). 없는 파일·한도 초과는 거절."""
        if not file_ids:
            return ()
        if self._files is None:
            raise Refused(NO_FILES)
        if any(not isinstance(f, str) or not f for f in file_ids):
            raise Refused(BAD_FILE)
        picked = tuple(self._files.get(fid) for fid in _ids(file_ids))
        if sum(1 for f in picked if f.kind == "image") > ATTACHMENT_MAX_IMAGES:
            raise Refused(TOO_MANY_IMAGES)
        if len(picked) > ATTACHMENT_MAX_TOTAL:
            raise Refused(TOO_MANY_FILES)
        return picked

    def _round(self, relay_id: str | None) -> int:
        if relay_id is None:
            return 1
        parent = self._mem.delegation(relay_id)
        if parent is None:
            raise Refused(NO_RELAY)
        round_no = parent.round + 1
        if round_no > HEAD_DELEGATE_MAX_ROUNDS:
            raise Refused(TOO_DEEP)
        return round_no

    def _brief(self, project: ProjectInfo, profile: str, memory_ids: tuple[str, ...], note: str, *,
               quote: str | None = None, head_profile: str = "") -> str:
        """브리핑. `quote`(대신 쓴 글의 사용자 원문)가 있으면 머리 바로 아래 두 줄을 먼저 둔다(자르기에서 빠지지 않게)."""
        lead: list[str] = []
        if quote is not None:
            q = self._mask(quote)
            if len(q) > HEAD_ORIGIN_QUOTE_MAX_CHARS:
                q = q[:HEAD_ORIGIN_QUOTE_MAX_CHARS - 1] + "…"
            lead = [AUTHORED_LINE.format(head=head_profile), ORIGIN_QUOTE_PREFIX + q]
        allow_sensitive: bool | None = None
        parts: list[str] = []
        for item in self._items(memory_ids):
            if item.sensitive:
                if allow_sensitive is None:
                    allow_sensitive = project.finance and profile == self._finance_lead()
                if not allow_sensitive:
                    continue
            parts.append(f"- [{item.kind}] {item.line}")
            parts.extend("  " + ln for ln in item.body.splitlines() if ln.strip())
        if isinstance(note, str) and note.strip():
            parts.append("헤드 메모: " + self._mask(note.strip()))
        if not parts and not lead:
            return ""
        head = "\n".join([BRIEF_HEADER, *lead])
        if not parts:
            return head
        room = HEAD_BRIEF_MAX_CHARS - len(head) - 1  # 머리와 대신 전달 두 줄은 자르지 않는다
        rest = "\n".join(parts)
        if len(rest) > room:
            rest = rest[:max(room - 1, 0)] + "…"
        return head + "\n" + rest

    def _items(self, memory_ids: tuple[str, ...]) -> list[MemoryItem]:
        """보여도 되는(범위 안, 현재, 지워지지 않은) 항목만 주어진 순서대로."""
        out: list[MemoryItem] = []
        for mid in _ids(memory_ids):
            item = self._mem.get(mid)
            if item is None or item.status not in CURRENT_STATUSES:
                continue
            if self._scope.visible(item, self._mem.sources(mid)):
                out.append(item)
        return out
