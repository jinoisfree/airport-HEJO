"""금융 총괄이 도구 hejo_finance로 한 장부 변경의 기록과 되돌리기(계약 17절 '변경 기록과 되돌리기').

- 기록은 금융 DB의 키 `finance_changes` 하나에 오래된 것부터 둔다(장부 판 번호 계산에서 뺀다, `finance_store.NON_LEDGER`).
- 명령 종류별 역연산을 두지 않는다. 명령 전후의 장부 자료를 견줘 바뀐 항목만(목록은 id별 행, 사전은 키별 값, 그 밖은 값 통째)
  '바뀌기 전 값'과 '바뀐 뒤 값의 지문'으로 적는다. 되돌릴 때는 그 항목들의 지금 값이 지문과 같은지 보고(다르면 거절) 전 값으로 돌린다.
- 되돌릴 수 있는 상태는 최근 `FINANCE_CHANGE_UNDO_MAX`건만 보관하고 넘친 기록은 전 값을 버린다.
"""

from __future__ import annotations

import copy
import hashlib
import json
import secrets
from fractions import Fraction
from typing import Any, Callable

from .constants import FINANCE_CHANGE_LOG_MAX, FINANCE_CHANGE_UNDO_MAX
from .finance_reports import _display
from .finance_store import NON_LEDGER

KEY = "finance_changes"
CONFLICT = "그 뒤에 바뀐 내용이 있어 자동으로 되돌릴 수 없어요"
_SUMMARY_MAX = 120

_LABELS = {
    "save": "거래 저장", "delete": "거래 삭제", "budget": "월 예산 변경", "rule": "분류 규칙 추가", "unrule": "분류 규칙 삭제",
    "allocation": "월별 배분 변경", "allocation_copy": "월별 배분 복사", "account": "계좌 저장", "account_archive": "계좌 보관",
    "account_restore": "계좌 복원", "account_delete": "계좌 삭제", "movement": "자금 이동 기록", "movement_delete": "자금 이동 삭제",
    "link": "거래 연결", "unlink": "거래 연결 해제", "deposit_transfer": "입금을 내 계좌 간 이체로 처리", "reconcile": "잔액 대조",
    "income": "수입 분류 변경", "duplicate": "중복 표시", "unduplicate": "중복 표시 해제", "answer": "미분류 입금 응답",
    "read": "받은편지함 읽음 처리", "retry": "받은편지함 재시도", "dismiss": "받은편지함 항목 삭제", "configure": "보고 설정 변경",
    "report": "결산 보고 생성",
}
_MOVEMENT_KINDS = {
    "deposit": "입금", "withdraw": "출금", "transfer": "이체", "payment": "카드 대금", "topup": "충전", "purchase": "결제",
    "refund": "환불", "adjustment": "조정",
}
_ANSWERS = {"salary": "급여", "other": "기타 수입", "refund": "환불", "transfer": "내 계좌 간 이체"}


class UndoRefused(ValueError):
    """되돌리기 거절. 메시지는 사용자·직원에게 그대로 보여도 되는 짧은 한국어다(경로·내부 값 없음)."""


# -- 전후 비교 ---------------------------------------------------------------------------------------------------
def _ledger_keys(state: dict) -> list[str]:
    return [key for key in state if key not in NON_LEDGER and key != "ledger_version"]


def snapshot(state: dict) -> dict:
    """명령을 실행하기 전의 장부 자료(비장부 키 제외) 사본."""
    return {key: copy.deepcopy(state[key]) for key in _ledger_keys(state)}


def _print(value: Any) -> str:
    return hashlib.sha256(json.dumps(value, ensure_ascii=False, sort_keys=True, separators=(",", ":")).encode()).hexdigest()


def _ids(value: Any) -> list[str] | None:
    """id로 가릴 수 있는 행 목록이면 그 id들, 아니면 None."""
    if not isinstance(value, list) or not all(isinstance(row, dict) and isinstance(row.get("id"), str) for row in value):
        return None
    ids = [row["id"] for row in value]
    return ids if len(set(ids)) == len(ids) else None


def _diff(before: dict, after: dict) -> list[dict]:
    entries: list[dict] = []
    for key in dict.fromkeys([*before, *after]):
        had, has = key in before, key in after
        old, new = before.get(key), after.get(key)
        if had and has and old == new:
            continue
        old_ids, new_ids = (_ids(old), _ids(new)) if had and has else (None, None)
        if old_ids is not None and new_ids is not None:
            new_rows = {row["id"]: row for row in new}
            known = set(old_ids)
            if [i for i in old_ids if i in new_rows] == [i for i in new_ids if i in known]:  # 남은 행의 순서가 그대로일 때만 행 단위
                rows = []
                for index, row in enumerate(old):
                    current = new_rows.get(row["id"])
                    if current != row:
                        rows.append(dict(id=row["id"], before=row, prev=old_ids[index - 1] if index else "", index=index,
                                         after=None if current is None else _print(current)))
                rows.extend(dict(id=row["id"], before=None, after=_print(row)) for row in new if row["id"] not in known)
                entries.append(dict(key=key, kind="rows", rows=rows))
                continue
        if had and has and isinstance(old, dict) and isinstance(new, dict):
            fields = [
                dict(name=name, had=name in old, before=old.get(name), after=_print(new[name]) if name in new else None)
                for name in dict.fromkeys([*old, *new]) if (name in old) != (name in new) or old.get(name) != new.get(name)
            ]
            entries.append(dict(key=key, kind="fields", fields=fields))
            continue
        entries.append(dict(key=key, kind="value", had=had, before=old, after=_print(new) if has else None))
    return entries


# -- 요약 -------------------------------------------------------------------------------------------------------
def _amount(source: dict, row: dict | None) -> str:
    """결산 보고와 같은 금액 표시. 포인트 여부는 자금 이동의 계좌(`source`의 accounts)로 안다."""
    row = row or {}
    try:
        value = int(row.get("amount", ""))
        if (_find(source, "accounts", row.get("account_id")) or {}).get("kind") == "points":
            return f"{value:,}P"
        return _display(row.get("currency") or "KRW", Fraction(value))
    except (KeyError, TypeError, ValueError):  # 금액이 없거나 소수 자리를 모르는 통화: 표시 때문에 장부 명령을 막지 않는다
        return ""


def _find(source: dict, key: str, ident: Any) -> dict | None:
    rows = source.get(key)
    if not isinstance(rows, list):
        return None
    return next((row for row in rows if isinstance(row, dict) and row.get("id") == ident), None)


def _added(before: dict, state: dict, key: str) -> dict | None:
    known = {row.get("id") for row in before.get(key, []) if isinstance(row, dict)}
    return next((row for row in state.get(key, []) if isinstance(row, dict) and row.get("id") not in known), None)


def _summary(action: str, cmd: dict, before: dict, state: dict) -> str:
    text = _LABELS.get(action, action)
    ident = cmd.get("id")
    if action == "save":
        row = _find(state, "transactions", ident) if ident else _added(before, state, "transactions")
        label = "거래 수정" if ident else ("취소 기록" if (row or {}).get("kind") == "cancel" else "거래 추가")
        text = f"{label}: {(row or {}).get('merchant', '')} {_amount(state, row)}"
    elif action == "delete":
        row = _find(before, "transactions", ident)
        text = f"거래 삭제: {(row or {}).get('merchant', '')} {_amount(before, row)}"
    elif action == "account":
        row = _find(state, "accounts", ident) if ident else _added(before, state, "accounts")
        text = f"{'계좌 수정' if ident else '계좌 등록'}: {(row or {}).get('name', '')}"
    elif action in ("account_archive", "account_restore", "account_delete"):
        row = _find(before, "accounts", ident)
        text = f"{text}: {(row or {}).get('name', '')}"
    elif action == "movement":
        row = _find(state, "movements", ident) if ident else _added(before, state, "movements")
        kind = (row or {}).get("kind", "")
        text = f"자금 이동 {'수정' if ident else '기록'}: {_MOVEMENT_KINDS.get(kind, kind)} {_amount(state, row)}"
    elif action == "movement_delete":
        row = _find(before, "movements", ident)
        kind = (row or {}).get("kind", "")
        text = f"자금 이동 삭제: {_MOVEMENT_KINDS.get(kind, kind)} {_amount(before, row)}"
    elif action == "deposit_transfer":
        text = f"입금 {_amount(before, _find(before, 'movements', ident))}을 내 계좌 간 이체로 처리"
    elif action == "answer":
        answer = cmd.get("answer", "")
        text = f"미분류 입금 {_amount(before, _find(before, 'movements', ident))} 응답: {_ANSWERS.get(answer, answer)}"
    elif action == "budget":
        text = f"월 예산 변경: {cmd.get('month', '')}"
    elif action in ("rule", "unrule"):
        text = f"{text}: {cmd.get('merchant', '')}"
    text = " ".join(text.split())
    return text if len(text) <= _SUMMARY_MAX else text[: _SUMMARY_MAX - 1] + "…"


# -- 기록 -------------------------------------------------------------------------------------------------------
def record(state: dict, before: dict, *, actor: str, cmd: dict, at: str) -> None:
    """명령이 성공한 뒤 같은 트랜잭션에서 부른다. 장부 자료가 실제로 바뀌었을 때만 한 건을 남긴다."""
    entries = _diff(before, {key: state[key] for key in _ledger_keys(state)})
    if not entries:
        return
    log = state.setdefault(KEY, [])
    log.append(dict(id="chg_" + secrets.token_hex(8), at=at, profile=actor, action=cmd["action"],
                    summary=_summary(cmd["action"], cmd, before, state), status="undoable", diff=entries))
    for old in log[:-FINANCE_CHANGE_UNDO_MAX]:  # 넘친 기록은 전 값을 버리고 요약만 남긴다
        old.pop("diff", None)
        if old["status"] == "undoable":
            old["status"] = "locked"
    del log[:-FINANCE_CHANGE_LOG_MAX]


def rows(state: dict) -> list[dict[str, str]]:
    """새 것부터. 바뀌기 전 값은 싣지 않는다."""
    return [
        dict(type="change", id=item["id"], at=item["at"], profile=item["profile"], action=item["action"],
             summary=item["summary"], status=item["status"])
        for item in reversed(state.get(KEY, []))
    ]


# -- 되돌리기 ---------------------------------------------------------------------------------------------------
def _check(state: dict, entries: list[dict]) -> None:
    """그 변경이 건드린 자료가 그 뒤에 다시 바뀌었으면 거절한다."""
    for entry in entries:
        value, kind = state.get(entry["key"]), entry["kind"]
        if kind == "rows":
            if _ids(value) is None:
                raise UndoRefused(CONFLICT)
            current = {row["id"]: row for row in value}
            for row in entry["rows"]:
                found = current.get(row["id"])
                if (None if found is None else _print(found)) != row["after"]:
                    raise UndoRefused(CONFLICT)
        elif kind == "fields":
            if not isinstance(value, dict):
                raise UndoRefused(CONFLICT)
            for field in entry["fields"]:
                if (_print(value[field["name"]]) if field["name"] in value else None) != field["after"]:
                    raise UndoRefused(CONFLICT)
        elif (_print(value) if entry["key"] in state else None) != entry["after"]:
            raise UndoRefused(CONFLICT)


def _restore(state: dict, entries: list[dict]) -> None:
    for entry in entries:
        key, kind = entry["key"], entry["kind"]
        if kind == "rows":
            rows_ = state[key]
            for row in entry["rows"]:  # 지워졌던 행은 원래 앞 행 뒤에 다시 넣어 목록 순서를 지킨다(기록은 원래 순서다)
                position = next((i for i, item in enumerate(rows_) if item["id"] == row["id"]), None)
                if row["before"] is None:
                    del rows_[position]
                elif position is not None:
                    rows_[position] = row["before"]
                else:
                    after = next((i for i, item in enumerate(rows_) if item["id"] == row["prev"]), None) if row["prev"] else -1
                    rows_.insert(min(row["index"], len(rows_)) if after is None else after + 1, row["before"])
        elif kind == "fields":
            for field in entry["fields"]:
                if field["had"]:
                    state[key][field["name"]] = field["before"]
                else:
                    state[key].pop(field["name"], None)
        elif entry["had"]:
            state[key] = entry["before"]
        elif key == "allocations":
            # 첫 배분을 통째로 기록한 기존 변경도 빈 배분표로 저장해야 한다.
            state[key] = {}
        else:
            state.pop(key, None)


def _mentions(value: Any, ids: set[str], *, own: bool = False) -> bool:
    """장부 자료 어딘가의 문자열 값이나 사전 키가 그 id 중 하나인지. 행 자신의 `id` 칸은 세지 않는다(`own`)."""
    if isinstance(value, str):
        return not own and value in ids
    if isinstance(value, dict):
        return any(key in ids or _mentions(item, ids, own=key == "id") for key, item in value.items())
    if isinstance(value, list):
        return any(_mentions(item, ids) for item in value)
    return False


def undo(state: dict, change_id: Any, validate: Callable[[dict], None]) -> None:
    """기록 한 건이 건드린 자료만 전 값으로 돌리고 status를 undone으로 바꾼다. 새 기록은 만들지 않는다.

    거절(`UndoRefused`)이면 호출자의 트랜잭션이 저장하지 않으므로 장부는 그대로다."""
    item = next((entry for entry in state.get(KEY, []) if entry["id"] == change_id), None)
    if item is None:
        raise UndoRefused("그 변경 기록을 찾을 수 없어요")
    if item["status"] == "undone":
        raise UndoRefused("이미 되돌린 변경이에요")
    if item["status"] != "undoable" or "diff" not in item:
        raise UndoRefused("오래된 변경이라 자동으로 되돌릴 수 없어요")
    _check(state, item["diff"])
    _restore(state, item["diff"])
    # 되돌리며 없앤 행을 그 뒤에 생긴 다른 자료(취소 거래, 그 계좌의 자금 이동, 수신 건의 연결 등)가 가리키면 거절한다.
    removed = {row["id"] for entry in item["diff"] if entry["kind"] == "rows" for row in entry["rows"] if row["before"] is None}
    if removed and _mentions({key: state[key] for key in _ledger_keys(state)}, removed):
        raise UndoRefused(CONFLICT)
    try:
        validate(state)  # 화면 경로와 같은 장부 검증
    except ValueError:
        raise UndoRefused(CONFLICT) from None
    del item["diff"]
    item["status"] = "undone"
