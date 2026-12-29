"""금융 총괄 도구 hejo_finance(계약 1.9.1 "금융 총괄 도구 hejo_finance").

금융 총괄(Hermes 직원)이 금융 주제의 대화에서 금융 자료를 읽고 장부를 처리할 때 쓰는 도구 하나다.
- 인자는 `{"command": {"action": …, 그 밖의 문자열 필드}}` 하나다. command는 `POST /finance` 본문과 같은 문자열 사전이다.
- 신원: 등록 프로필 = 호출 프로필 = 홈 프로필이고 핸들러의 session_id가 있어야 한다(개발팀장 도구와 같은 대조). 그 뒤
  `FinanceOps`가 호출 프로필이 지금의 금융 총괄이고 그 세션이 내장 금융 공간 주제의 (주제, 직원) 세션인지 확인한다.
  인자로 프로필·세션을 받지 않는다.
- 장부는 화면과 같은 `finance.command`로 넘긴다. 금융 예약 위임은 동작 이름만 받아 현재 전달의 권한을 확인한다.
- 결과는 JSON 문자열 `{"ok": true, "rows": [...]}` 또는 `{"ok": false, "error": "짧은 한국어 사유"}`다. 사유에 경로·토큰·
  내부 id를 담지 않는다.
"""

from __future__ import annotations

import asyncio
import json
import threading
from typing import Any

from . import finance, finance_space
from .constants import FINANCE_TOOLSET
from .errors import RelayError
from .finance_changes import UndoRefused
from .finance_lead import NotLead, current
from .finance_store import state_for

TOOL_SCHEMA = {
    "name": FINANCE_TOOLSET,
    "description": (
        "HEJO 금융 창의 금융 총괄 도구입니다. 사용자의 가계부·자산 장부를 읽고 처리합니다. 인자는 command 하나이고 모든 값은 "
        "문자열입니다. 조회: {action: snapshot, month: YYYY-MM}(자산·부채·거래·예산·결제 일정·받은편지함), {action: question_count}, "
        "{action: changes}(이 도구로 한 변경 기록). 장부 처리: save·delete(거래), rule·unrule(분류 규칙), budget, allocation·"
        "allocation_copy, account·account_archive·account_restore·account_delete, movement·movement_delete, link·unlink, "
        "deposit_transfer, answer, reconcile, income, duplicate·unduplicate, read·retry·dismiss(받은편지함), configure, report, "
        "change_undo(id: 변경 기록 한 건 되돌리기). 필드는 금융 창이 쓰는 것과 같고 id는 snapshot 결과의 id를 씁니다. "
        "월은 YYYY-MM, 금액은 통화별 최소 단위 정수 문자열(원화는 원)입니다. 기기 키(device_*), 파일 가져오기(import_*), 가상 수신"
        "(test), chat_* 명령은 이 도구로 할 수 없으니 사용자에게 금융 창 화면에서 하도록 안내하세요. "
        "헤드가 맡긴 금융 예약 관리는 전달받은 schedule_ 동작 이름 하나만 command의 action으로 보내세요. "
        "예약 관리는 가계부 처리 승인이 아닙니다. "
        "결과의 ok가 true일 때만 완료를 알리세요."
    ),
    "parameters": {
        "type": "object", "required": ["command"], "additionalProperties": False,
        "properties": {
            "command": {
                "type": "object", "required": ["action"], "additionalProperties": {"type": "string"},
                "description": "금융 명령 하나. action과 그 명령의 문자열 필드.",
                "properties": {"action": {"type": "string", "description": "명령 이름(예: snapshot, save, deposit_transfer)"}},
            },
        },
    },
}

# 도구로 실행하지 않는 명령: 비밀 토큰이 결과에 나오는 기기 키, 파일 본문을 받는 가져오기, 가상 수신, 금융 총괄 지정.
EXCLUDED_ACTIONS = frozenset({"device_add", "device_rotate", "device_revoke", "import_preview", "import_apply", "test"})
EXCLUDED_PREFIX = "chat_"

NOT_ALLOWED = "이 대화에서는 이 도구를 쓸 수 없습니다. 금융 총괄로 지정된 직원이 금융 창의 대화에서만 쓸 수 있습니다."
EXCLUDED = "이 명령은 도구로 할 수 없어요. 사용자가 금융 창 화면에서 직접 하도록 안내하세요."
INVALID_ARGS = '인자는 {"command": {"action": ..., 그 밖의 문자열 필드}} 하나여야 합니다.'
INVALID = "가계부 입력값과 거래 상태를 확인해 주세요."
UNAVAILABLE = "요청을 처리하지 못했습니다. 잠시 뒤 다시 시도하세요."


def _dumps(body: dict[str, Any]) -> str:
    return json.dumps(body, ensure_ascii=False, separators=(",", ":"))


def refuse(message: str) -> str:
    return _dumps({"ok": False, "error": message})


def excluded(action: str) -> bool:
    return action in EXCLUDED_ACTIONS or action.startswith(EXCLUDED_PREFIX)


def _await(coro) -> Any:
    """도구 핸들러는 동기 함수다. 이 스레드에 도는 이벤트 루프가 없으면 여기서 돌리고, 있으면 새 스레드에서 돌린다."""
    try:
        asyncio.get_running_loop()
    except RuntimeError:
        return asyncio.run(coro)
    box: dict[str, Any] = {}

    def work() -> None:
        try:
            box["value"] = asyncio.run(coro)
        except BaseException as exc:  # noqa: BLE001 - 부른 스레드에서 다시 올린다
            box["error"] = exc

    thread = threading.Thread(target=work, name="hejo-finance-tool", daemon=True)
    thread.start()
    thread.join()
    if "error" in box:
        raise box["error"]
    return box["value"]


class FinanceOps:
    """HEJO 본체의 실행 환경(저장소·러너)으로 도구 호출 하나를 처리한다."""

    def __init__(self, store, runner, *, schedule=None):
        self.store, self.runner = store, runner
        self.schedule = schedule

    def _authorized(self, profile: str, session: str) -> bool:
        """호출 프로필이 지금의 금융 총괄이고 그 Hermes 세션이 금융 공간 주제의 그 직원 세션인지."""
        with state_for(self.store, read_only=True) as state:
            if current(state)[0] != profile:
                return False
        return finance_space.session_topic(self.store, profile, session) is not None

    def handle(self, profile: Any, session: Any, args: Any) -> str:
        try:
            if not (isinstance(profile, str) and profile and isinstance(session, str) and session.strip()):
                return refuse(NOT_ALLOWED)
            if not self._authorized(profile, session):
                return refuse(NOT_ALLOWED)
            if not isinstance(args, dict) or args.keys() != {"command"}:
                return refuse(INVALID_ARGS)
            cmd = args["command"]
            if not isinstance(cmd, dict) or not isinstance(cmd.get("action"), str):
                return refuse(INVALID_ARGS)
            if excluded(cmd["action"]):
                return refuse(EXCLUDED)
            if cmd["action"].startswith("schedule_"):
                if self.schedule is None or cmd.keys() != {"action"}:
                    return refuse(NOT_ALLOWED)
                row = self.schedule(profile, session, cmd["action"])
                if not isinstance(row, dict):
                    return refuse("현재 위임에서 이 금융 예약 처리를 확인할 수 없습니다.")
                return _dumps({"ok": True, "rows": [row]})
            rows = _await(finance.command(self.store, self.runner, dict(cmd), actor=profile))
            return _dumps({"ok": True, "rows": rows})
        except NotLead:
            return refuse(NOT_ALLOWED)
        except UndoRefused as exc:
            return refuse(str(exc))
        except ValueError:
            return refuse(INVALID)
        except Exception:  # noqa: BLE001 - 내부 오류 내용(경로 등)은 모델에게 보이지 않는다
            return refuse(UNAVAILABLE)


def make_handler(ctx, home_profile, relay=None):
    """hejo_devroom과 같은 신원 대조: 등록 프로필 == ctx.profile_name == 홈 프로필, session_id 필수."""
    registered = ctx.profile_name
    origin = home_profile()

    def handler(args, **kwargs):
        try:
            session = kwargs.get("session_id")
            if not (isinstance(session, str) and session.strip()):
                return refuse(NOT_ALLOWED)
            if not (registered and registered == origin == ctx.profile_name == home_profile()):
                return refuse(NOT_ALLOWED)
            if relay is None:
                return refuse(UNAVAILABLE)
            result = relay(registered, session, args)
            return result if isinstance(result, str) else refuse(UNAVAILABLE)
        except RelayError as exc:
            return refuse(exc.message)
        except Exception:  # noqa: BLE001
            return refuse(UNAVAILABLE)

    return handler
