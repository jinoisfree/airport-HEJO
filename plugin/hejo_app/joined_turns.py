"""Hermes가 한 차례로 묶은 접수를 접수 하나의 차례로 읽는다(계약 1.5절 **묶음 차례**, 2절 **접수 구분**).

v1.0.7부터 줄 선 알림과 질문이 한 차례로 묶여 돌고, 그 이벤트에는 맨 앞 접수의 번호만 찍힌다. 연결 계층이 이벤트를 나눠 주기 전에 여기서
번호를 맞추므로, 그 뒤의 코드(접수 구분·자동 차례·금고·보안 입력)에는 차례마다 접수가 하나다.
"""

from __future__ import annotations

from typing import Any

from .ids import PREFIXES


def hejo_delivery(value: Any) -> str | None:
    return value if isinstance(value, str) and value.startswith(PREFIXES["delivery"]) else None


def join(pending: Any) -> tuple[list[dict[str, Any]], dict[str, str]]:
    """대기 목록에서 묶인 행을 임자 하나로 줄인다. (남은 행, 빠진 접수 → 임자)를 돌려준다."""
    rows = [row for row in pending if isinstance(row, dict)] if isinstance(pending, list) else []
    turns: dict[int, list[dict[str, Any]]] = {}
    for row in rows:
        generation = row.get("execution_generation")
        if row.get("status") == "started" and row.get("steering") is not True and type(generation) is int and isinstance(row.get("admission_id"), str):
            turns.setdefault(generation, []).append(row)
    owners = {}
    for turn in turns.values():
        mine = [row for row in turn if hejo_delivery(row.get("input_id"))]
        typed = [row for row in turn if row.get("automation") is not True]
        owner = (mine or typed or turn[:1])[-1]
        owners.update({row["admission_id"]: owner["admission_id"] for row in turn if row is not owner})
    return [row for row in rows if row.get("admission_id") not in owners], owners


class JoinedTurns:
    """한 세션의 이벤트를 받은 순서대로 내보낸다. 연결 계층 루프에서만 부른다.

    알림이 앞에 선 차례의 `message.start`는 누구의 차례인지 모르므로, 바로 뒤에 오는 목록을 볼 때까지 그 뒤의 이벤트와 함께 쥐고 있는다."""

    def __init__(self) -> None:
        self._rows: dict[str, dict[str, Any]] = {}  # 마지막 대기 목록
        self._owners: dict[str, str] = {}           # 묶여서 빠진 접수 → 임자
        self._held: list[dict[str, Any]] = []

    def accept(self, params: dict[str, Any]) -> list[dict[str, Any]]:
        """이벤트 하나를 받고 지금 내보낼 이벤트들을 돌려준다."""
        payload = params.get("payload")
        if params.get("type") == "session.info" and isinstance(payload, dict) and isinstance(payload.get("pending"), list):
            params = {**params, "payload": {**payload, "pending": self._read(payload["pending"])}}
        self._held.append(params)
        return self._ready()

    def catch_up(self, pending: list) -> list[dict[str, Any]]:
        """받은 이벤트보다 오래되지 않은 스냅숏의 대기 목록으로 맞추고, 그래서 내보낼 수 있게 된 것을 돌려준다."""
        self._read(pending)
        return self._ready()

    def _ready(self) -> list[dict[str, Any]]:
        ready = []
        while self._held and not self._undecided(self._held[0]):
            ready.append(self._rename(self._held.pop(0)))
        return ready

    def _read(self, pending: Any) -> list[dict[str, Any]]:
        rows, owners = join(pending)
        self._rows = {row["admission_id"]: row for row in pending or () if isinstance(row, dict) and isinstance(row.get("admission_id"), str)}
        # 목록에서 빠진 접수의 짝은 남긴다(목록이 완료 이벤트보다 먼저 읽힐 수 있다). 줄로 되돌아온 접수의 짝은 지운다.
        self._owners = owners or {key: owner for key, owner in self._owners.items() if key not in self._rows}
        return rows

    def _undecided(self, params: dict[str, Any]) -> bool:
        admission = params.get("admission_id")
        row = self._rows.get(admission) if params.get("type") == "message.start" and isinstance(admission, str) else None
        if row is None or row.get("status") != "queued" or hejo_delivery(row.get("input_id")) is not None:
            return False
        # 목록 없이 그 차례가 끝났으면 더 기다리지 않는다
        return not any(item.get("type") == "message.complete" and item.get("admission_id") == admission for item in self._held)

    def _rename(self, params: dict[str, Any]) -> dict[str, Any]:
        admission = params.get("admission_id")
        owner = self._owners.get(admission) if isinstance(admission, str) else None
        if owner is None:
            return params
        payload = params.get("payload")
        if isinstance(payload, dict) and payload.get("admission_id") == admission:
            payload = {**payload, "admission_id": owner}
        return {**params, "admission_id": owner, "payload": payload}
