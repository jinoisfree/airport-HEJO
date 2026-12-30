"""금융 주제의 전달에 붙는 두 가지(계약 9.6절): 금융 역할 안내와 금융 화면 맥락.

- 역할 안내: 금융 공간 주제의 (주제, 직원) 세션 첫 전달에 한 번. 표시는 `topic_sessions.finance_guide_sent_at`이고 붙이는 때·
  지우는 때는 서식 안내(`format_guide`)와 같다. 서식 안내 설정과 무관하게 금융 주제에는 항상 붙는다.
- 화면 맥락: 사용자 글의 `finance_context`(`messages.finance_context`)를 그 글의 전달에만 한 줄로 붙인다.
둘 다 저장되는 메시지·이벤트·화면에는 나타나지 않는다.
"""

from __future__ import annotations

import json
import re
from typing import Any

from . import errors
from .constants import (
    FINANCE_CONTEXT_MARKER, FINANCE_FOCUS_ID_MAX_CHARS, FINANCE_GUIDE_MARKER, FINANCE_GUIDE_MAX_LINES, FINANCE_TOOLSET,
)
from .store import Store

GUIDE_TEXT = "\n".join([
    f"{FINANCE_GUIDE_MARKER} 이 대화에서 당신은 사용자의 금융 총괄입니다.",
    f"- 금융 자료(자산·부채·거래·예산·결제 일정·받은편지함)는 도구 {FINANCE_TOOLSET}로 읽고 장부 처리도 이 도구로 합니다.",
    '- 인자는 {"command": {"action": ..., 그 밖의 문자열 필드}} 하나입니다. 현황은 {"action": "snapshot", "month": "YYYY-MM"}으로 읽습니다.',
    "- 월은 YYYY-MM, 금액은 통화별 최소 단위 정수 문자열입니다(원화는 원).",
    "- 결과의 ok가 true일 때만 완료했다고 알리고 false면 error의 사유를 전합니다.",
    "- 헤드가 맡긴 금융 예약은 지정된 동작 하나만 hejo_finance의 command.action으로 실행해 보고합니다. 거래 승인과는 별개입니다.",
    '- 장부를 바꾼 일은 변경 기록에 남습니다. {"action": "changes"}로 보고 {"action": "change_undo", "id": ...}로 되돌립니다.',
    "- 기기 키 관리와 파일 가져오기는 이 도구로 할 수 없으니 금융 창 화면에서 하도록 안내합니다.",
])
assert len(GUIDE_TEXT.splitlines()) <= FINANCE_GUIDE_MAX_LINES

# 금융 창의 탭 → 화면 이름
PAGES = {
    "home": "금융 홈", "ledger": "가계부", "assets": "자산 · 부채", "goals": "목표 · 결산", "inbox": "받은편지함",
    "accounts": "계좌 · 카드 관리", "connections": "데이터 연결", "changes": "변경 기록",
}
FOCUS_KINDS = ("transaction", "movement", "inbox")
_MONTH = re.compile(r"(?!0000)[0-9]{4}-(0[1-9]|1[0-2])")
_FIELD = "finance_context"


# -- 역할 안내 ---------------------------------------------------------------------------------------------------
def needed(session: Any) -> bool:
    """금융 주제의 이 세션에 아직(또는 압축·새 Hermes 세션 뒤로는 아직) 역할 안내를 붙이지 않았는지."""
    return session["finance_guide_sent_at"] is None


def mark_sent(store: Store, session_id: str) -> None:
    store.run("UPDATE topic_sessions SET finance_guide_sent_at = ? WHERE id = ?", (store.now_ts(), session_id))


def clear_mark(store: Store, session_id: str) -> None:
    """압축 뒤 첫 전달에 다시 붙이도록 표시를 지운다."""
    store.run("UPDATE topic_sessions SET finance_guide_sent_at = NULL WHERE id = ?", (session_id,))


# -- 화면 맥락 ---------------------------------------------------------------------------------------------------
def _invalid(message: str) -> errors.ApiError:
    return errors.invalid_request(message, _FIELD)


def parse(body: dict[str, Any], *, finance_project: bool) -> str | None:
    """요청 본문의 `finance_context`를 검사해 저장할 JSON 문자열을 돌려준다(없으면 None).

    금융 공간의 주제·프로젝트가 아니거나 모양이 틀리면 400 `invalid_request`(`details.field`). 항목이 실제로 있는지는 보지 않는다."""
    if _FIELD not in body:
        return None
    value = body[_FIELD]
    if not finance_project:
        raise _invalid("finance_context는 금융 주제에만 보낼 수 있습니다.")
    if not isinstance(value, dict) or not {"month", "page"} <= value.keys() <= {"month", "page", "focus"}:
        raise _invalid("finance_context는 {month, page, focus?} 객체여야 합니다.")
    month, page = value["month"], value["page"]
    if not isinstance(month, str) or not _MONTH.fullmatch(month):
        raise _invalid("finance_context.month는 YYYY-MM이어야 합니다.")
    if not isinstance(page, str) or page not in PAGES:
        raise _invalid(f"finance_context.page는 {'·'.join(PAGES)} 중 하나여야 합니다.")
    clean: dict[str, Any] = {"month": month, "page": page}
    if "focus" in value:
        focus = value["focus"]
        if not isinstance(focus, dict) or focus.keys() != {"kind", "id"}:
            raise _invalid("finance_context.focus는 {kind, id} 객체여야 합니다.")
        kind, key = focus["kind"], focus["id"]
        if not isinstance(kind, str) or kind not in FOCUS_KINDS:
            raise _invalid(f"finance_context.focus.kind는 {'·'.join(FOCUS_KINDS)} 중 하나여야 합니다.")
        # 맥락은 한 줄로 붙으므로 줄바꿈·제어 문자가 든 id는 받지 않는다.
        if (not isinstance(key, str) or not 1 <= len(key) <= FINANCE_FOCUS_ID_MAX_CHARS
                or not key.isprintable() or key != key.strip()):
            raise _invalid(f"finance_context.focus.id는 1~{FINANCE_FOCUS_ID_MAX_CHARS}자 문자열이어야 합니다.")
        clean["focus"] = {"kind": kind, "id": key}
    return json.dumps(clean, ensure_ascii=False)


def line(saved: str | None) -> str | None:
    """저장된 `finance_context` → 전달에 붙일 한 줄. 없거나 읽을 수 없으면 None."""
    if not saved:
        return None
    try:
        value = json.loads(saved)
        parts = [f"달 {value['month']}", f"탭 {PAGES[value['page']]}"]
        if "focus" in value:
            parts.append(f"항목 {value['focus']['kind']} {value['focus']['id']}")
    except (ValueError, KeyError, TypeError):
        return None
    return f"{FINANCE_CONTEXT_MARKER} " + " · ".join(parts)


def with_finance(context_block: str | None, *, guide: bool, context_line: str | None) -> str | None:
    """[금융 역할 안내] + [금융 화면 맥락] + [맥락 블록]. 있는 것만 이 순서로 빈 줄 하나로 잇는다."""
    parts = [GUIDE_TEXT if guide else None, context_line, context_block]
    joined = "\n\n".join(p for p in parts if p)
    return joined or None
