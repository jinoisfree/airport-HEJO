"""맥 앱에 바라는 값, 맥별 마지막 보고(표 `app_settings`), 화면 열기 요청(메모리). 표의 유일한 읽기·쓰기 주체다(계약 10절).

저장 모양
- `want` 행: id는 key(한 맥에만 보내는 값은 `key@device_id`), body `{value, change_id, undo, device_id, state, results}`.
  `state`는 `sent`·`applied`·`failed`, `results`는 아직 성공이 없을 때 맥별 보고 `{device_id: {ok, reason}}`다.
- `want` 행 가운데 id가 빈 것 하나: 지금까지 낸 가장 큰 번호. 값이 지워지거나 덮여도 번호가 되돌아가지 않게 한다.
- `mac` 행: id는 device_id, body `{values, active_at, seen_revision, joined, owed}`. `joined`는 처음 본 때의 가장 큰 번호,
  `owed`는 그때 아직 어느 맥에도 적용되지 않았던 번호들이다.
"""

from __future__ import annotations

import asyncio
import json
import logging
import re
from contextlib import suppress
from dataclasses import dataclass
from datetime import datetime, timedelta
from typing import Any, Callable, Iterable, Literal

from ..clock import Clock, format_ts, parse_ts
from ..constants import APP_MAC_KEEP_DAYS, APP_OPEN_SECONDS, APP_OPEN_WAIT_SECONDS
from ..errors import invalid_request
from ..ids import new_id
from ..store import Store
from .row import UNKNOWN

log = logging.getLogger("hejo_app")

COUNTER = ""                # 가장 큰 번호를 두는 `want` 행의 id
MAX_VALUE_BYTES = 4096      # 보고한 값 하나의 JSON 크기
MAX_ITEMS = 100             # 보고 한 번의 값과 결과 수
MAX_REASON_CHARS = 200
MAX_REVISION = 2**53

_DEVICE_ID = re.compile(r"[A-Za-z0-9-]{1,64}")
_TS = re.compile(r"[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z")
_REPORT_FIELDS = {"device_id", "active_at", "seen_revision", "values", "results"}
_RESULT_FIELDS = {"key", "revision", "ok"}


@dataclass(frozen=True)
class Settled:
    """맥의 보고로 정해진 결과 하나. `undo`면 되돌리기로 보낸 값의 결과다."""

    change_id: str
    state: Literal["applied", "failed"]
    undo: bool = False
    reason: str | None = None


@dataclass
class _Open:
    """맥 하나에 부탁한 화면 열기. 메모리에만 있다."""

    id: str
    device_id: str
    screen: str
    topic_id: str
    expires_at: datetime
    loop: asyncio.AbstractEventLoop
    arrived: asyncio.Event
    opened: bool = False


class AppSync:
    def __init__(self, store: Store, clock: Clock, *, keys: Iterable[str] | None = None,
                 open_wait: float = APP_OPEN_WAIT_SECONDS):
        """`keys`(보고를 받을 key)와 `open_wait`(화면이 열리기를 기다리는 초)는 시험에서만 바꾼다."""
        self.store, self.clock = store, clock
        self._keys = None if keys is None else frozenset(keys)
        self._open_wait = open_wait
        self._request: _Open | None = None

    def value(self, key: str) -> Any:
        """가장 최근에 쓴 맥이 보고한 값. 보고가 없으면 `UNKNOWN`."""
        _revision, _wants, macs = self._load()
        latest = _latest(macs)
        return UNKNOWN if latest is None else macs[latest]["values"].get(key, UNKNOWN)

    def known_macs(self) -> int:
        """마지막 연결이 30일 안인 맥의 수."""
        _revision, _wants, macs = self._load()
        return len(macs)

    def want(self, key: str, value: Any, *, change_id: str, undo: bool = False, device_id: str | None = None) -> int:
        """맥에 바라는 값을 적고 그 번호(1부터 늘어남)를 돌려준다. `device_id`가 있으면 그 맥에만 보인다."""
        row_id = key if device_id is None else f"{key}@{_device(device_id)}"
        with self.store.txn():
            revision = self._load()[0] + 1
            self._save("want", COUNTER, revision, {})
            self._save("want", row_id, revision, {"value": value, "change_id": change_id, "undo": undo, "device_id": device_id,
                                                  "state": "sent", "results": {}})
        return revision

    def drop(self, change_id: str) -> None:
        """그 변경의 바라는 값을 거둔다(더 보내지 않는다)."""
        with self.store.txn():
            for row_id, want in self._load()[1].items():
                if want["change_id"] == change_id:
                    self._delete_want(row_id)

    async def open(self, screen: str, topic_id: str, announce: Callable[[], Any] | None = None) -> bool:
        """가장 최근에 쓴 맥 하나에 화면 열기를 부탁하고, 그 맥이 잠시 안에 받아 가면 True.

        `announce`는 요청을 둔 직후 한 번 부른다(맥에게 읽을 일이 있다고 알리는 자리). 맥이 없으면 요청도 알림도 없다.
        """
        _revision, _wants, macs = self._load()
        device = _latest(macs)
        if device is None:
            return False
        request = _Open(new_id("app_open"), device, screen, topic_id, self.clock.now() + timedelta(seconds=APP_OPEN_SECONDS),
                        asyncio.get_running_loop(), asyncio.Event())
        self._request = request
        if announce is not None:
            try:
                announce()
            except Exception as exc:  # noqa: BLE001 - 알림이 실패해도 요청은 남아 있어 맥이 다음 연결 때 읽는다
                log.warning("화면 열기 요청을 알리지 못했습니다: %s", type(exc).__name__)
        with suppress(asyncio.TimeoutError):
            await asyncio.wait_for(request.arrived.wait(), self._open_wait)
        return request.opened

    def open_topics(self) -> list[str]:
        """아직 받아 가지 않은 화면 열기 요청이 있는 주제들."""
        request = self._pending_open()
        return [request.topic_id] if request else []

    def get(self, device_id: str | None) -> dict[str, Any]:
        """`GET /app-settings`의 응답."""
        return self._answer(_device(device_id))

    def put(self, body: Any) -> tuple[dict[str, Any], list[Settled]]:
        """`PUT /app-settings`: 맥의 보고를 적고 (응답, 이 보고로 정해진 결과들)을 돌려준다."""
        device = self._check(body)
        known = self._known_keys()
        values = {key: value for key, value in body["values"].items() if key in known}
        with self.store.txn():
            self._forget_old_macs()
            revision, wants, macs = self._load()
            if body["seen_revision"] > revision:  # DB를 옛 백업으로 되돌렸다. 다음 요청이 맥이 이미 본 번호보다 뒤가 되게 한다
                revision = body["seen_revision"]
                self._save("want", COUNTER, revision, {})
            mac = macs.get(device) or {
                "joined": revision, "owed": [w["revision"] for w in wants.values() if w["state"] != "applied"]}
            macs[device] = {"values": values, "active_at": body["active_at"], "seen_revision": body["seen_revision"],
                            "joined": mac["joined"], "owed": mac["owed"]}
            self._save("mac", device, 0, macs[device])
            for result in body["results"]:
                self._note_result(wants, device, result)
            settled = self._judge(wants, macs)
        self._note_opened(device, body.get("opened"))
        return self._answer(device), settled

    def tick(self) -> list[Settled]:
        """30일 지난 맥별 보고를 지우고, 남은 맥으로 다시 정해진 결과를 돌려준다."""
        with self.store.txn():
            if not self._forget_old_macs():
                return []
            _revision, wants, macs = self._load()
            return self._judge(wants, macs)

    # -- 판정 -----------------------------------------------------------------------------------------------------------
    @staticmethod
    def _note_result(wants: dict[str, dict[str, Any]], device: str, result: dict[str, Any]) -> None:
        """지금 바라는 번호의 보고만 적는다. 덮인 옛 번호의 보고와, 이미 성공을 알린 맥의 뒤따른 실패는 버린다."""
        for want in wants.values():
            current = (want["key"], want["revision"]) == (result["key"], result["revision"])
            if current and not want["results"].get(device, {}).get("ok"):
                want["results"][device] = {"ok": result["ok"], "reason": result.get("reason")}

    def _judge(self, wants: dict[str, dict[str, Any]], macs: dict[str, Any]) -> list[Settled]:
        """하나라도 성공이면 `applied`, 알려진 맥이 모두 실패면 `failed`, 아니면 그대로. 새로 정해진 것만 돌려준다."""
        settled = []
        for row_id, want in wants.items():
            if want["state"] == "applied":
                continue
            voters = [want["device_id"]] if want["device_id"] else list(macs)
            results = {device: result for device, result in want["results"].items() if device in voters}
            before = want["state"]
            if any(result["ok"] for result in results.values()):
                want["state"], results = "applied", {}
            elif voters and len(results) == len(voters):
                want["state"] = "failed"
            want["results"] = results
            if want["state"] != before:
                reason = next((r["reason"] for r in results.values() if r["reason"]), None)
                settled.append(Settled(want["change_id"], want["state"], want["undo"], reason))
            if want["device_id"] and want["state"] != "sent":
                self._delete_want(row_id)
            else:
                self._save("want", row_id, want["revision"], {k: v for k, v in want.items() if k not in ("key", "revision")})
        return settled

    # -- 응답 -----------------------------------------------------------------------------------------------------------
    def _answer(self, device: str) -> dict[str, Any]:
        revision, wants, macs = self._load()
        mac = macs.get(device)
        values = {}
        for want in sorted(wants.values(), key=lambda w: w["revision"]):
            if want["device_id"]:
                visible = want["device_id"] == device
            elif mac is None:
                visible = want["state"] != "applied"
            else:
                visible = want["revision"] > mac["joined"] or want["revision"] in mac["owed"]
            if visible:
                values[want["key"]] = {"value": want["value"], "revision": want["revision"]}
        answer: dict[str, Any] = {"revision": revision, "values": values}
        request = self._pending_open()
        if request and request.device_id == device:
            answer["open"] = {"id": request.id, "screen": request.screen, "expires_at": format_ts(request.expires_at)}
        return answer

    # -- 화면 열기 ------------------------------------------------------------------------------------------------------
    def _pending_open(self) -> _Open | None:
        """아직 열리지 않았고 기한이 남은 요청."""
        request = self._request
        return request if request and not request.opened and self.clock.now() < request.expires_at else None

    def _note_opened(self, device: str, opened: str | None) -> None:
        request = self._request
        if request and opened == request.id and device == request.device_id:
            request.opened = True
            with suppress(RuntimeError):  # 기다리던 이벤트 루프가 이미 닫혔다
                request.loop.call_soon_threadsafe(request.arrived.set)

    # -- 본문 검사 ------------------------------------------------------------------------------------------------------
    def _known_keys(self) -> frozenset[str]:
        if self._keys is not None:
            return self._keys
        from . import rows_app

        return frozenset(row.key for row in rows_app.ROWS if not row.mac_only)

    @staticmethod
    def _check(body: Any) -> str:
        """보고의 모양을 검사하고 device_id를 돌려준다. 오류 문장에 받은 값을 담지 않는다."""
        if not isinstance(body, dict):
            raise invalid_request("요청 본문은 JSON 객체여야 합니다.")
        device = _device(body.get("device_id"))
        if not _REPORT_FIELDS <= body.keys() <= _REPORT_FIELDS | {"opened"}:
            raise invalid_request("빠졌거나 알 수 없는 필드가 있습니다.")
        if not _is_ts(body["active_at"]):
            raise invalid_request("active_at은 UTC 시각이어야 합니다.", "active_at")
        if not _is_revision(body["seen_revision"]):
            raise invalid_request("seen_revision은 0 이상의 정수여야 합니다.", "seen_revision")
        values, results = body["values"], body["results"]
        if not isinstance(values, dict) or len(values) > MAX_ITEMS or not all(map(_fits, values.values())):
            raise invalid_request("values의 모양이나 크기가 올바르지 않습니다.", "values")
        if not isinstance(results, list) or len(results) > MAX_ITEMS or not all(map(_is_result, results)):
            raise invalid_request("results의 모양이나 크기가 올바르지 않습니다.", "results")
        if "opened" in body and not (isinstance(body["opened"], str) and 0 < len(body["opened"]) <= 64):
            raise invalid_request("opened는 화면 요청의 id여야 합니다.", "opened")
        return device

    # -- 저장 -----------------------------------------------------------------------------------------------------------
    def _load(self) -> tuple[int, dict[str, dict[str, Any]], dict[str, dict[str, Any]]]:
        """(가장 큰 번호, 바라는 값들, 알려진 맥들). 한 번에 읽어 서로 어긋나지 않고, 30일 지난 맥은 아직 안 지웠어도 뺀다."""
        revision, wants, macs = 0, {}, {}
        rows = self.store.all("SELECT kind, id, revision, body FROM app_settings WHERE kind = 'want' OR seen_at >= ? "
                              "ORDER BY kind, id", (self._oldest(),))
        for row in rows:
            body = json.loads(row["body"])
            if row["kind"] == "mac":
                macs[row["id"]] = body
            elif row["id"] == COUNTER:
                revision = row["revision"]
            else:
                wants[row["id"]] = {**body, "key": row["id"].partition("@")[0], "revision": row["revision"]}
        return revision, wants, macs

    def _save(self, kind: str, row_id: str, revision: int, body: dict[str, Any]) -> None:
        self.store.run("INSERT OR REPLACE INTO app_settings(kind, id, revision, body, seen_at) VALUES (?, ?, ?, ?, ?)",
                       (kind, row_id, revision, json.dumps(body), format_ts(self.clock.now())))

    def _delete_want(self, row_id: str) -> None:
        self.store.run("DELETE FROM app_settings WHERE kind = 'want' AND id = ?", (row_id,))

    def _forget_old_macs(self) -> int:
        return self.store.run("DELETE FROM app_settings WHERE kind = 'mac' AND seen_at < ?", (self._oldest(),)).rowcount

    def _oldest(self) -> str:
        return format_ts(self.clock.now() - timedelta(days=APP_MAC_KEEP_DAYS))


def _latest(macs: dict[str, dict[str, Any]]) -> str | None:
    """사용자가 가장 최근에 쓴 맥. 시각 문자열은 길이가 같아 그대로 견준다."""
    return max(macs, key=lambda device: macs[device]["active_at"], default=None)


def _device(value: Any) -> str:
    if not isinstance(value, str) or not _DEVICE_ID.fullmatch(value):
        raise invalid_request("device_id가 필요합니다.")
    return value


def _is_ts(value: Any) -> bool:
    if not isinstance(value, str) or not _TS.fullmatch(value):
        return False
    try:
        parse_ts(value)
    except ValueError:
        return False
    return True


def _is_revision(value: Any) -> bool:
    return type(value) is int and 0 <= value <= MAX_REVISION


def _fits(value: Any) -> bool:
    """JSON으로 저장할 수 있고(NaN·깨진 글자 아님) 크기가 상한 안인가."""
    try:
        return len(json.dumps(value, ensure_ascii=False, allow_nan=False).encode()) <= MAX_VALUE_BYTES
    except (ValueError, RecursionError):
        return False


def _is_result(result: Any) -> bool:
    if not isinstance(result, dict) or not _RESULT_FIELDS <= result.keys() <= _RESULT_FIELDS | {"reason"}:
        return False
    reason = result.get("reason", "")
    return (isinstance(result["key"], str) and _is_revision(result["revision"]) and isinstance(result["ok"], bool)
            and isinstance(reason, str) and len(reason) <= MAX_REASON_CHARS and _fits(reason))
