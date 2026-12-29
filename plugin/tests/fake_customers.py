"""시험용 가짜 고객 세션 읽기(`CustomerSessionReader` 구현, 계약 2절 `FakeCustomerSessions`).

실제 Hermes `state.db`가 아니라 메모리의 세션·행 목록을 돌려준다. 발견·가져오기 로직 전체를 이 가짜로 덮는다(기본 C4).
고객 이름·글은 "고객 A" 같은 표기만 쓴다. 읽기는 `asyncio.to_thread`에서 불리므로 잠금으로 보호한다.
"""

from __future__ import annotations

import itertools
import json
import threading
from typing import Any

from hejo_app.constants import CUSTOMER_TOOL_NAME
from hejo_app.runner import CustomerRow, CustomerSession, CustomerSessionsUnavailable

DELIVERY_KEY = "customer_delivery_id"


def card_board(label: str = "승인 대기", *, next_buttons: tuple[str, ...] = ("승인", "거절", "의견", "종결"), markdown: str | None = None) -> dict[str, Any]:
    """team-kit `customer_card`가 만드는 모양의 보드(`{cards, next, markdown}`)."""
    text = markdown if markdown is not None else f"{label} · 인스타그램 DM · 고객 A"
    return {
        "cards": [{"type": "composed", "sections": [{"layout": "row", "items": [
            {"kind": "badge", "text": label, "tone": "warning"}, {"kind": "text", "role": "caption", "text": "인스타그램 DM · 고객 A"}]}]}],
        "next": list(next_buttons),
        "markdown": text,
    }


class FakeCustomerSessions:
    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._rows = itertools.count(1)
        self.sessions: dict[str, list[CustomerSession]] = {}              # profile -> 뿌리 세션들(보관 순서)
        self.rows: dict[tuple[str, str], list[CustomerRow]] = {}          # (profile, 뿌리 id) -> 압축 계보 전체 기록
        self.calls: list[tuple[str, str, Any]] = []                       # (메서드, profile, 인자)
        self.fail: BaseException | None = None                             # 있으면 모든 읽기가 이 예외
        self.fail_history_for: set[str] = set()                            # 이 뿌리 id의 기록 읽기만 실패
        self.fail_remaining: int | None = None                             # 주어지면 그 횟수만큼만 실패

    # -- 준비 ---------------------------------------------------------------------------------------------------
    def add_session(self, profile: str, session_id: str, *, source: str = "instagram", cwd: str | None = None,
                    title: str | None = None, with_card: bool = False, card_ts: float = 1767225630.0) -> CustomerSession:
        """뿌리 세션을 더한다. `with_card`면 `card_ts`(기본 2026-01-01T00:00:30Z, 시험 시계 시작 뒤)의 고객 카드 하나를 함께 붙인다
        (연결 뒤 고객 행이 있어야 주제가 만들어진다: 계약 6절 발견)."""
        session = CustomerSession(id=session_id, source=source, cwd=cwd, title=title)
        with self._lock:
            self.sessions.setdefault(profile, []).append(session)
            self.rows.setdefault((profile, session_id), [])
        if with_card:
            self.add_card(profile, session_id, uid=f"first-{session_id}", delivery_id=f"dlv-first-{session_id}", ts=card_ts)
        return session

    def _append(self, profile: str, root: str, row: CustomerRow) -> CustomerRow:
        with self._lock:
            self.rows.setdefault((profile, root), []).append(row)
        return row

    def add_card(self, profile: str, root: str, board: dict[str, Any] | str | None = None, *, uid: str | None = "auto",
                 delivery_id: str | None = "dlv-1", ts: float = 1767225630.0, arguments: Any = None) -> CustomerRow:
        """`append_card`가 붙이는 행(assistant, `content: null`, 고객 카드 도구 호출)을 더한다. `arguments`를 주면 보드 대신 그 값을 쓴다
        (JSON이 아닌 문자열 같은 망가진 인자 시험). 바로 뒤에 `append_card`처럼 `role: "tool"` 행도 붙인다."""
        n = next(self._rows)
        message_uid = f"uid-{n}" if uid == "auto" else uid
        args = arguments if arguments is not None else json.dumps(board or card_board(), ensure_ascii=False)
        row = CustomerRow(
            id=n, role="assistant", message_uid=message_uid, content=None,
            tool_calls=({"id": f"call_{n}", "type": "function", "function": {"name": CUSTOMER_TOOL_NAME, "arguments": args}},),
            display_metadata={DELIVERY_KEY: delivery_id} if delivery_id else None, timestamp=ts,
        )
        self._append(profile, root, row)
        n2 = next(self._rows)
        self._append(profile, root, CustomerRow(id=n2, role="tool", message_uid=None,
                                                content=json.dumps({"ok": True, **(board or {})}, ensure_ascii=False), timestamp=ts))
        return row

    def add_text(self, profile: str, root: str, text: str | None, *, uid: str | None = "auto", delivery_id: str | None = "dlv-t",
                 ts: float = 1767225600.0) -> CustomerRow:
        """`append`가 붙이는 행(assistant 한 줄, 본문 = 글)."""
        n = next(self._rows)
        return self._append(profile, root, CustomerRow(
            id=n, role="assistant", message_uid=f"uid-{n}" if uid == "auto" else uid, content=text,
            display_metadata={DELIVERY_KEY: delivery_id} if delivery_id else None, timestamp=ts))

    def add_turn(self, profile: str, root: str, role: str, text: str, *, ts: float = 1767225700.0) -> CustomerRow:
        """HEJO 턴이 남긴 평범한 행(사용자 글·턴의 직원 답). `customer_delivery_id`가 없으니 가져오지 않는다."""
        n = next(self._rows)
        return self._append(profile, root, CustomerRow(id=n, role=role, message_uid=f"uid-{n}", content=text, timestamp=ts))

    # -- CustomerSessionReader ---------------------------------------------------------------------------------
    def _maybe_fail(self, kind: str, profile: str, root: str | None) -> None:
        with self._lock:
            self.calls.append((kind, profile, root))
            error = self.fail
            if error is None and root is not None and root in self.fail_history_for:
                error = CustomerSessionsUnavailable("db_locked")
            if error is not None and self.fail_remaining is not None:
                if self.fail_remaining <= 0:
                    return
                self.fail_remaining -= 1
        if error is not None:
            raise error

    def list_root_sessions(self, profile: str, sources: tuple[str, ...]) -> list[CustomerSession]:
        self._maybe_fail("list_root_sessions", profile, None)
        with self._lock:
            return [s for s in self.sessions.get(profile, []) if s.source in sources]

    def read_history(self, profile: str, root_session_id: str) -> list[CustomerRow]:
        self._maybe_fail("read_history", profile, root_session_id)
        with self._lock:
            return list(self.rows.get((profile, root_session_id), []))
