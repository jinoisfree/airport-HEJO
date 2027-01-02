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

    누구의 차례인지 모르는 `message.start`는 바로 뒤에 오는 목록을 볼 때까지 그 뒤의 이벤트와 함께 쥐고 있는다. 이벤트는 그것이 온 순간의
    받을 곳에만 간다. 쥐고 있는 사이 듣기 시작한 턴에는 이미 지난 순번이다."""

    def __init__(self) -> None:
        self._rows: dict[str, dict[str, Any]] = {}  # 마지막 대기 목록
        self._owners: dict[str, str] = {}           # 묶여서 빠진 접수 → 임자
        self._held: list[tuple[dict[str, Any], list]] = []
        self._early: list[tuple[dict[str, Any], list]] | None = None  # 스냅숏보다 먼저 온 이벤트. 기다리지 않으면 `None`

    def pause(self) -> None:
        """놓친 구간이 있어 스냅숏을 기다린다. 묶음을 알려 주는 목록을 놓쳤을 수 있으므로 `catch_up`까지 아무것도 내보내지 않는다."""
        self._early = self._early or []

    def accept(self, params: dict[str, Any], sinks: list) -> list[tuple[dict[str, Any], list]]:
        """이벤트 하나를 받고 지금 내보낼 (이벤트, 받을 곳)들을 돌려준다."""
        if self._early is None:
            return self._take(params, list(sinks), True)
        self._early.append((params, list(sinks)))
        return []

    def catch_up(self, pending: Any, last: int, newest: int) -> list[tuple[dict[str, Any], list]]:
        """순번 `last`까지 담은 스냅숏의 대기 목록으로 맞추고 쥐고 있던 것을 내보낸다. `newest`는 받은 마지막 순번이다."""
        early, waited, self._early = self._early or [], self._early is not None, None
        if isinstance(pending, list) and (waited or last >= newest):  # 기다리지 않았고 새 이벤트를 받았으면 이미 더 새 목록을 봤다
            self._read(pending)
        ready = self._ready()
        for params, sinks in early:
            ready += self._take(params, sinks, (params.get("seq") or 0) > last)
        return ready

    def _take(self, params: dict[str, Any], sinks: list, newer: bool) -> list[tuple[dict[str, Any], list]]:
        payload = params.get("payload")
        if params.get("type") == "session.info" and isinstance(payload, dict) and isinstance(payload.get("pending"), list):
            pending = payload["pending"]
            params = {**params, "payload": {**payload, "pending": self._read(pending) if newer else join(pending)[0]}}
        self._held.append((params, sinks))
        return self._ready()

    def _ready(self) -> list[tuple[dict[str, Any], list]]:
        ready = []
        while self._held and not self._undecided(self._held[0][0]):
            event, sinks = self._held.pop(0)
            ready.append((self._rename(event), sinks))
        return ready

    def _read(self, pending: list) -> list[dict[str, Any]]:
        rows, owners = join(pending)
        self._rows = {row["admission_id"]: row for row in pending if isinstance(row, dict) and isinstance(row.get("admission_id"), str)}
        # 목록에서 빠진 접수의 짝은 남긴다(목록이 완료 이벤트보다 먼저 읽힐 수 있다). 줄로 되돌아온 접수의 짝은 지운다.
        earlier = {key: owner for key, owner in self._owners.items() if key not in self._rows}
        self._owners = {**earlier, **owners}
        return rows

    def _undecided(self, params: dict[str, Any]) -> bool:
        admission = params.get("admission_id")
        row = self._rows.get(admission) if params.get("type") == "message.start" and isinstance(admission, str) else None
        if row is None or row.get("status") != "queued":
            return False
        if hejo_delivery(row.get("input_id")) and not any(
                other is not row and other.get("status") == "queued" and hejo_delivery(other.get("input_id")) for other in self._rows.values()):
            return False  # 줄 선 HEJO 질문이 이것뿐이면 누구와 묶여도 임자다
        # 목록 없이 그 차례가 끝났으면 더 기다리지 않는다
        return not any(item.get("type") == "message.complete" and item.get("admission_id") == admission for item, _ in self._held)

    def _rename(self, params: dict[str, Any]) -> dict[str, Any]:
        admission = params.get("admission_id")
        owner = self._owners.get(admission) if isinstance(admission, str) else None
        payload = params.get("payload")
        if params.get("type") == "message.complete" and isinstance(payload, dict) and payload.get("status") is not None:
            finished = owner or admission
            self._owners = {key: value for key, value in self._owners.items() if value != finished}
        if owner is None:
            return params
        if isinstance(payload, dict) and payload.get("admission_id") == admission:
            payload = {**payload, "admission_id": owner}
        return {**params, "admission_id": owner, "payload": payload}
