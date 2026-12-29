"""설정 줄을 모아 보기·바꾸기·카드 판정·적용·되돌리기를 하는 창구(계약 6절 **헤드가 바꾸는 설정**).

- 도구의 세 메서드(`list`·`set`·`open`)만 다른 스레드에서 불리고, 일은 모두 서버의 이벤트 루프에서 한다.
- 값을 바꾸는 길(`set`·카드·되돌리기)은 잠금 하나로 한 번에 하나씩 지난다. 쓰기 전에 줄을 `unconfirmed`로 적으므로 도중에 꺼져도 결과를
  모르는 채로 남고 다시 쓰지 않는다.
- `head_changed`·`topic_archived`는 잠금을 쥔 쓰기 안에서 불릴 수 있어 잠금을 기다리지 않는다. 적용 중인 줄은 `_applying`으로 지킨다.
"""

from __future__ import annotations

import asyncio
import concurrent.futures
import hashlib
import json
import logging
import re
from datetime import timedelta
from typing import TYPE_CHECKING, Any, Callable, Coroutine, Iterable

from .. import errors
from ..clock import format_ts
from ..constants import HEAD_SETTING_CARD_HOURS, HEAD_SETTING_TIMEOUT_SECONDS
from ..dev_announce import emit_dev
from ..head.types import Refused
from .app_sync import AppSync, Settled
from .changes import CAN_UNDO, NO_UNDO, UNDOING, Changes
from .row import AREAS, UNKNOWN, At, Ctx, Row

if TYPE_CHECKING:
    from ..service import Service

log = logging.getLogger("hejo_app")

UNKNOWN_LABEL = "알 수 없음"
NO_MAC = "맥 앱이 연결되면 바꿔요."
_NOT_READY = "지금은 HEJO 설정을 다룰 수 없습니다. 잠시 뒤 다시 시도하세요."
_SLOW = "앞의 작업이 끝나지 않아 아무것도 바꾸지 않았습니다. 잠시 뒤 다시 시도하세요."
_CHANGED = "그 뒤에 값이 또 바뀌어 되돌리지 않았습니다."
_REPLACED = "같은 글에서 이미 이 값으로 바꿨다가 다른 값으로 다시 바꿨습니다. 어느 값으로 둘지 사용자에게 물어보세요."
_READS = 8  # 목록을 만들 때 한꺼번에 읽는 수
_DEVICE = re.compile(r"[A-Za-z0-9-]{1,64}")


def all_rows() -> tuple[Row, ...]:
    from . import rows_agents, rows_app, rows_head, rows_projects, rows_studio

    rows = (*rows_agents.ROWS, *rows_studio.ROWS, *rows_head.ROWS, *rows_projects.ROWS, *rows_app.ROWS)
    if len({row.key for row in rows}) != len(rows):
        raise ValueError("설정 줄의 key가 겹칩니다.")
    return rows


def _plain(value: Any) -> Any:
    """저장했다 읽은 값과 비교할 수 있게 맞춘 JSON 모양."""
    return json.loads(json.dumps(value))


def _same(now: Any, before: Any) -> bool:
    """읽은 값 둘이 같은가. 모르는 값은 무엇과도 같지 않다."""
    return now is not UNKNOWN and before is not UNKNOWN and _plain(now) == _plain(before)


def _reached(row: Row, now: Any, after: Any) -> bool:
    """읽은 값이 바라는 새 값인가(판정은 줄이 정한다)."""
    return now is not UNKNOWN and bool(row.same(_plain(now), _plain(after)))


def _show(row: Row, value: Any) -> str:
    return UNKNOWN_LABEL if value is UNKNOWN else row.show(value)


def _reason(exc: Exception, fallback: str) -> str:
    """사용자에게 보일 문장. 서비스 오류의 상세와 예상하지 못한 예외의 내용은 옮기지 않는다."""
    if isinstance(exc, Refused):
        return str(exc)
    if isinstance(exc, errors.ApiError):
        return exc.message
    log.warning("설정 처리 실패: %s", type(exc).__name__)
    return fallback


def _answer(change: dict[str, Any], state: str | None = None) -> dict[str, Any]:
    """`settings_set`의 결과(계약 1.9.1절)."""
    result = {"change_id": change["id"], "key": change["key"], "label": change["label"], "target": change["target_label"],
              "before": change["before_label"], "after": change["after_label"], "state": state or change["state"]}
    return result | ({"note": change["note"]} if change["note"] else {})


def _takes_card(row: Row, values: list[Any], choices: Any) -> bool:
    """확인 카드를 받을 수 있는 줄인가. 판정하지 못하면 받을 수 있다고 본다."""
    if row.mac_only:
        return True
    if row.items is not None:  # 항목마다 뒤집은 값으로 본다. 항목 목록이 비어 있으면(고용) 줄에게 바로 묻는다
        pairs = [(v, new) for v in values for new in ((True, False) if v is UNKNOWN else (not v,))] or [(None, None)]
    else:
        pairs = [(values[0], new) for new in (*(choices if isinstance(choices, list) else ()), None)]
    try:
        return any(row.card(before, after) for before, after in pairs)
    except Exception as exc:  # noqa: BLE001 - 모르는 값(UNKNOWN)을 다루지 못하는 줄이 있을 수 있다
        log.warning("설정 줄의 카드 판정 실패: %s", type(exc).__name__)
        return True


def _object(body: Any, allowed: tuple[str, ...], actions: tuple[str, ...]) -> dict[str, Any]:
    if not isinstance(body, dict) or set(body) - set(allowed):
        raise errors.invalid_request("요청 본문이 올바르지 않습니다.")
    if body.get("action") not in actions:
        raise errors.invalid_request(f"action은 {', '.join(actions)} 중 하나여야 합니다.", "action")
    return body


def _card_body(body: Any) -> tuple[str, set[str] | None, str | None]:
    body = _object(body, ("action", "only", "device_id"), ("apply", "deny"))
    only, device = body.get("only"), body.get("device_id")
    if "only" in body and not (isinstance(only, list) and all(isinstance(i, str) for i in only)):
        raise errors.invalid_request("only는 변경 id의 배열이어야 합니다.", "only")
    if "device_id" in body and not (isinstance(device, str) and _DEVICE.fullmatch(device)):
        raise errors.invalid_request("device_id가 올바르지 않습니다.", "device_id")
    return body["action"], None if only is None else set(only), device


class SettingsDesk:
    """`head.types.SettingsP`와 HTTP 경로·주제 수명·주기 작업의 창구."""

    def __init__(self, service: "Service", rows: tuple[Row, ...] | None = None):
        self.service = service
        self.rows = {row.key: row for row in (all_rows() if rows is None else rows)}
        self.changes = Changes(service.store, self._head)
        self.app = AppSync(service.store, service.clock)
        self._lock = asyncio.Lock()
        self._applying: set[str] = set()  # 지금 적용하는 줄(한 카드에서 차례를 기다리는 줄 포함). 헤드 교체·보관이 닫지 않는다

    # -- 헤드 도구(별도 스레드에서 부른다) ------------------------------------------------------------------------------
    def list(self, *, topic_id: str, area: str | None = None, profile: str | None = None,
             project_id: str | None = None) -> list[dict[str, Any]]:
        future = self._start(lambda: self._list(topic_id, area, profile, project_id))
        if not self._wait(future):
            future.cancel()
            raise Refused("설정을 읽는 데 시간이 너무 오래 걸렸습니다. area로 나눠 다시 조회하세요.")
        return self._result(future)

    def set(self, *, head_profile: str, topic_id: str, delivery_id: str, origin_key: str, key: str, value: Any,
            profile: str | None = None, project_id: str | None = None,
            target_topic_id: str | None = None) -> dict[str, Any]:
        progress: dict[str, Any] = {}  # 루프와 나눠 쓴다. `by`를 먼저 적은 쪽이 이긴다(`_claim`)
        future = self._start(lambda: self._set(
            progress, head_profile=head_profile, topic_id=topic_id, delivery_id=delivery_id, origin_key=origin_key, key=key,
            value=value, profile=profile, project_id=project_id, target_topic_id=target_topic_id))
        if not self._wait(future):
            progress["late"] = True
            if progress.setdefault("by", "tool") == "tool":
                raise Refused(_SLOW)
            if "change" in progress and not future.done():
                return _answer(progress["change"], "unconfirmed")  # 뒤에서 끝난 결과가 줄의 상태를 정한다
        try:
            return self._result(future)
        except Refused:
            if progress.get("by") == "loop" and "change" in progress and self.changes.get(progress["change"]["id"]):
                return _answer(progress["change"], "unconfirmed")  # 줄을 만든 뒤의 예상하지 못한 실패
            raise

    def open(self, *, screen: str, topic_id: str, origin_key: str) -> dict[str, Any]:
        from .rows_app import SCREENS

        found = SCREENS.get(screen) if isinstance(screen, str) else None
        if found is None:
            raise Refused(f"열 수 없는 화면입니다. 열 수 있는 screen: {', '.join(SCREENS)}")

        async def ask() -> bool:
            return await self.app.open(screen, topic_id, lambda: self._emit([topic_id]))  # 맥이 이 알림을 받고 요청을 읽는다

        future = self._start(ask)
        opened = self._wait(future) and self._result(future)
        if not future.done():
            future.cancel()
        return {"screen": screen, "label": found[0], "place": found[1], "opened": bool(opened)}

    def _start(self, work: Callable[[], Coroutine[Any, Any, Any]]) -> concurrent.futures.Future:
        """일을 서버의 이벤트 루프에 맡긴다. 그 루프 안에서 부르면 자기를 기다리게 되므로 받지 않는다."""
        loop = self.service.head_desk.loop
        try:
            inside = asyncio.get_running_loop() is loop
        except RuntimeError:
            inside = False
        if loop is None or inside or not loop.is_running():
            raise Refused(_NOT_READY)
        coro = work()
        try:
            return asyncio.run_coroutine_threadsafe(coro, loop)
        except RuntimeError:  # 확인과 넘기기 사이에 루프가 닫혔다
            coro.close()
            raise Refused(_NOT_READY) from None

    @staticmethod
    def _wait(future: concurrent.futures.Future) -> bool:
        concurrent.futures.wait([future], timeout=HEAD_SETTING_TIMEOUT_SECONDS)
        return future.done()

    @staticmethod
    def _result(future: concurrent.futures.Future) -> Any:
        try:
            return future.result()
        except Exception as exc:  # noqa: BLE001 - 도구에는 Refused만 올린다
            raise Refused(_reason(exc, "설정을 처리하지 못했습니다. 잠시 뒤 다시 시도하세요.")) from None

    # -- 대상 -----------------------------------------------------------------------------------------------------------
    def _head(self) -> str:
        return self.service.head_desk.head.scope.head()

    def _topic(self, topic_id: str) -> Any:
        return self.service.store.one("SELECT * FROM topics WHERE id = ?", (topic_id,))

    def _ctx(self, head_profile: str, topic_id: str) -> Ctx:
        return Ctx(service=self.service, app=self.app, head_profile=head_profile, head_topic_id=topic_id)

    def _at(self, row: Row, topic_id: str, *, profile: str, project_id: str | None = None, target_topic_id: str | None = None,
            item: str = "") -> At:
        """줄이 필요로 하는 대상만 채운다(필요 없는 대상이 섞이면 같은 부탁이 달라 보인다)."""
        topic = self._topic(topic_id)
        return At(profile=profile if "agent" in row.needs else None,
                  project_id=(project_id or (topic["project_id"] if topic else None)) if "project" in row.needs else None,
                  topic_id=(target_topic_id or topic_id) if "topic" in row.needs else None, item=item)

    async def _name(self, need: str, at: At) -> str:
        """대상의 보이는 이름. 없는 대상과 내부 프로필은 거절한다."""
        if need == "agent":
            info = (await self.service._profiles()).get(at.profile)
            if info is None:
                raise Refused("없는 직원입니다.")
            return self.service._identity(info)["display_name"]
        if need == "project":
            row = self.service.store.one("SELECT name FROM projects WHERE id = ?", (at.project_id,))
            if row is None:
                raise Refused("없는 프로젝트입니다.")
            return row["name"]
        row = self._topic(at.topic_id)
        if row is None or row["secret"]:  # 헤드에게 시크릿 대화는 없는 주제다
            raise Refused("없는 주제입니다.")
        return row["title"]

    # -- 보기 -----------------------------------------------------------------------------------------------------------
    async def _list(self, topic_id: str, area: str | None, profile: str | None, project_id: str | None) -> list[dict[str, Any]]:
        if area is not None and area not in AREAS:
            raise Refused(f"없는 area입니다. 고를 수 있는 값: {', '.join(AREAS)}")
        head = self._head()
        every = At(profile or head, project_id or (topic["project_id"] if (topic := self._topic(topic_id)) else None), topic_id)
        names: dict[str, str] = {}
        for need, given in (("agent", profile), ("project", project_id), ("topic", None)):
            try:
                names[need] = await self._name(need, every)
            except (Refused, errors.ApiError):
                if given:
                    raise
                names[need] = ""  # 스스로 고른 대상을 읽지 못해도 나머지 줄은 보인다
        gate = asyncio.Semaphore(_READS)
        ctx = self._ctx(head, topic_id)
        return await asyncio.gather(*(
            self._line(ctx, row, self._at(row, topic_id, profile=profile or head, project_id=project_id),
                       " · ".join(names[n] for n in row.needs if names[n]), gate)
            for row in self.rows.values() if area in (None, row.area)))

    async def _line(self, ctx: Ctx, row: Row, at: At, target: str, gate: asyncio.Semaphore) -> dict[str, Any]:
        """설정 한 줄(계약 1.9.1절 `settings_list`). 읽지 못한 부분은 모르는 값으로 보인다."""
        async def attempt(work: Callable[[], Any], fallback: Any) -> Any:
            async with gate:
                try:
                    return await work()
                except Exception as exc:  # noqa: BLE001 - 한 줄의 실패가 나머지를 막지 않는다
                    log.warning("설정 줄 읽기 실패: %s %s", row.key, type(exc).__name__)
                    return fallback

        def shown(value: Any) -> dict[str, Any]:
            try:
                return {"value": None if value is UNKNOWN else value, "value_label": _show(row, value)}
            except Exception as exc:  # noqa: BLE001
                log.warning("설정 값 표시 실패: %s %s", row.key, type(exc).__name__)
                return {"value": value, "value_label": UNKNOWN_LABEL}

        line: dict[str, Any] = {"key": row.key, "label": row.label, "area": row.area} | ({"target": target} if target else {})
        if row.items is None:
            values = [await attempt(lambda: row.read(ctx, at), UNKNOWN)]
            line |= shown(values[0])
        else:
            items = await attempt(lambda: row.items(ctx, at), {})
            values = [value for _name, value in items.values()]
            line["items"] = [{"item": item, **({"label": name} if name != item else {}), **shown(value)}
                             for item, (name, value) in items.items()]
        choices = await attempt(lambda: row.choices(ctx, at), "지금은 고를 수 있는 값을 읽지 못했습니다.")
        return line | {"choices": choices, "card": _takes_card(row, values, choices)}

    # -- 바꾸기 ---------------------------------------------------------------------------------------------------------
    @staticmethod
    def _claim(progress: dict[str, Any], change: dict[str, Any] | None = None) -> None:
        """기록을 남기기 직전의 갈림길. 도구가 이미 기다리기를 그만뒀으면 아무것도 바꾸지 않는다(`setdefault`는 한 번에 끝난다)."""
        if change is not None:
            progress["change"] = change
        if progress.setdefault("by", "loop") != "loop":
            raise Refused(_SLOW)

    async def _set(self, progress: dict[str, Any], *, head_profile: str, topic_id: str, delivery_id: str, origin_key: str, key: str,
                   value: Any, profile: str | None, project_id: str | None, target_topic_id: str | None) -> dict[str, Any]:
        base, _, item = key.partition("/") if isinstance(key, str) else ("", "", "")
        row = self.rows.get(base)
        if row is None or (item and row.items is None):
            raise Refused("없는 설정입니다. settings_list에서 key를 확인하세요.")
        if row.items is not None and not item:
            raise Refused(f"항목 이름이 필요합니다. key를 {base}/항목 꼴로 적으세요.")
        async with self._lock:
            at = self._at(row, topic_id, profile=profile or head_profile, project_id=project_id, target_topic_id=target_topic_id,
                          item=item)
            # 들어온 값 그대로로 같은 부탁을 가린다. 고용처럼 끝난 뒤에는 같은 값이 거절되는 줄도 처음 결과를 돌려준다.
            digest = hashlib.sha256(json.dumps([key, vars(at), value], ensure_ascii=False, sort_keys=True).encode()).hexdigest()
            found = self.changes.find(topic_id, origin_key, digest)
            if found is not None:
                if found["state"] == "applied" and self.changes.is_replaced(found):  # 처음 결과를 돌려주면 지금 값과 다른 보고가 된다
                    raise Refused(_REPLACED)
                return _answer(self.changes.move(found, delivery_id))
            target = " · ".join([await self._name(need, at) for need in row.needs])
            ctx = self._ctx(head_profile, topic_id)
            after = await row.parse(ctx, at, value)
            before = await row.read(ctx, at)
            if row.snapshot is not None:
                after = row.snapshot(ctx, after)
            # 목록에 없는 항목(새로 정한 이름)은 그대로 보인다. 맞는 항목인지는 위의 parse·read가 이미 봤다
            label = f"{row.label}: {(await row.items(ctx, at)).get(item, (item,))[0]}" if item else row.label
            if not self._answering(head_profile, topic_id):
                raise Refused("헤드나 대화가 바뀌어 아무것도 바꾸지 않았습니다.")

            olds = self.changes.open_of(key, at)
            if _reached(row, before, after) and all(old["state"] == "waiting" for old in olds):  # 맥에 보낸 옛 값이 있으면 덮어야 한다
                self._claim(progress)
                self._emit(self._supersede(olds))
                shown = _show(row, after)
                return {"change_id": None, "key": key, "label": label, "target": target, "before": shown, "after": shown,
                        "state": "same"}
            state = "waiting" if row.mac_only or row.card(before, after) else "sent" if row.write is None else "unconfirmed"
            note = row.note(before, after)
            if state == "sent" and not note and not self.app.known_macs():
                note = NO_MAC
            with self.service.store.txn():
                touched = self._supersede(olds)
                change = self.changes.add(
                    head_profile=head_profile, topic_id=topic_id, delivery_id=delivery_id, origin_key=origin_key, digest=digest,
                    key=key, area=row.area, at=at, label=label, target_label=target, before=before, after=after,
                    before_label=_show(row, before), after_label=_show(row, after), note=note, mac_only=row.mac_only,
                    undoable=before is not UNKNOWN and not row.mac_only and row.undo(before, after), state=state)
                self._claim(progress, change)
                if state == "sent":
                    self.app.want(key, after, change_id=change["id"])
            if state != "unconfirmed":
                self._emit([topic_id, *touched])
                return _answer(change)
            self._emit(touched)
            change = await self._apply(row, ctx, change, confirmed=False)
            if change["state"] == "waiting" or progress.get("late"):
                self._emit([topic_id])
            return _answer(change)

    def _answering(self, head_profile: str, topic_id: str) -> bool:
        """새 줄을 남겨도 되는가: 부탁받은 헤드가 지금도 헤드이고 그 대화가 열려 있다."""
        topic = self._topic(topic_id)
        return head_profile == self._head() and topic is not None and not topic["archived"]

    def _supersede(self, olds: list[dict[str, Any]]) -> list[str]:
        """새 부탁이 온 항목의 옛 줄을 닫고 맥에 보낸 값을 거둔다. 바뀐 주제들을 돌려준다."""
        for old in olds:
            if old["state"] != "waiting":
                self.app.drop(old["id"])
            if old["state"] == "applied":  # 되돌리는 중이던 줄은 적용된 채로 남고 되돌리기만 없앤다
                self.changes.set_undo(old, NO_UNDO)
            else:
                self.changes.set_state(old, "stale")
        return [old["topic_id"] for old in olds]

    async def _put(self, row: Row, ctx: Ctx, change: dict[str, Any], value: Any, confirmed: bool) -> tuple[Any, Exception | None]:
        """쓰고 다시 읽는다. (다시 읽은 값 또는 UNKNOWN, 쓰기 예외)."""
        error = None
        try:
            await row.write(ctx, change["at"], value, confirmed)
        except Exception as exc:  # noqa: BLE001 - 예외가 났어도 값이 바뀌었을 수 있어 다시 읽어 정한다
            error = exc
            if not confirmed and getattr(exc, "code", None) == "confirmation_required":
                return UNKNOWN, exc  # 아무것도 바뀌지 않은 것이 확실하다
        try:
            return await row.read(ctx, change["at"]), error
        except Exception as exc:  # noqa: BLE001
            log.warning("바꾼 설정을 다시 읽지 못했습니다: %s", type(exc).__name__)
            return UNKNOWN, error

    async def _apply(self, row: Row, ctx: Ctx, change: dict[str, Any], *, confirmed: bool) -> dict[str, Any]:
        """서버 설정 하나를 적용한다. 부르기 전에 줄은 `unconfirmed`로 적혀 있다."""
        self._applying.add(change["id"])
        try:
            now, error = await self._put(row, ctx, change, change["after"], confirmed)
            if not confirmed and getattr(error, "code", None) == "confirmation_required":
                alive = self._answering(change["head_profile"], change["topic_id"])
                return self.changes.set_state(change, "waiting" if alive else "expired", note=error.message)
            if _reached(row, now, change["after"]):
                return self.changes.set_state(change, "applied")
            note = _reason(error, "설정을 바꾸지 못했습니다.") if error else change["note"]
            if _same(now, change["before"]):
                return self.changes.set_state(change, "failed", note=note if error else "값이 바뀌지 않았습니다.")
            return self.changes.set_state(change, "unconfirmed", note=note)
        finally:
            self._applying.discard(change["id"])

    # -- HTTP 경로(이벤트 루프) ----------------------------------------------------------------------------------------
    # 요청이 끊겨도 적용은 끝까지 한다(shield).
    async def act_change(self, change_id: str, body: Any) -> dict[str, Any]:
        _object(body, ("action",), ("undo",))
        return await asyncio.shield(self._undo(change_id))

    async def act_card(self, card_id: str, body: Any) -> dict[str, Any]:
        action, only, device_id = _card_body(body)
        return await asyncio.shield(self._answer_card(card_id, action, only, device_id))

    def get_app(self, query: dict[str, str]) -> dict[str, Any]:
        return self.app.get(query.get("device_id"))

    async def put_app(self, body: Any) -> dict[str, Any]:
        with self.service.store.txn():  # 맥의 보고와 그 보고로 정해진 상태를 함께 남긴다
            response, settled = self.app.put(body)
            topics = self._settle(settled)
        self._emit(topics)
        return response

    async def _answer_card(self, card_id: str, action: str, only: set[str] | None, device_id: str | None) -> dict[str, Any]:
        async with self._lock:
            lines = self.changes.card(card_id)
            if not lines:
                raise errors.setting_not_found()
            if only is not None and only - {change["id"] for change in lines}:
                raise errors.invalid_request("이 카드에 없는 변경입니다.")
            topic_id, cutoff = lines[0]["topic_id"], self._cutoff()
            latest = {change["id"]: change for change in lines}
            chosen, touched = [], False
            for change in lines:
                if change["state"] != "waiting":
                    continue
                if action == "deny" or (only is not None and change["id"] not in only):
                    state = "denied"
                elif change["created_at"] <= cutoff or change["head_profile"] != self._head():
                    state = "expired"
                else:
                    if not change["mac_only"] or device_id:  # 웹앱에서는 맥 전용 줄이 그대로 기다린다
                        chosen.append(change)
                    continue
                latest[change["id"]] = self.changes.set_state(change, state)
                touched = True
            ids = {change["id"] for change in chosen}
            self._applying |= ids
            try:
                for change in sorted(chosen, key=lambda c: self._turn(c, topic_id)):
                    latest[change["id"]] = await self._apply_line(change, device_id)
            finally:
                self._applying -= ids
            if touched or chosen:
                self._emit([topic_id])
            return self._response(latest.values(), topic_id)

    def _turn(self, change: dict[str, Any], topic_id: str) -> tuple[bool, int]:
        """한 카드에서 적용하는 차례. `last` 줄은 맨 뒤, 그중 이 카드의 기록까지 지우는 삭제는 더 뒤다."""
        row, topic = self.rows.get(change["key"].partition("/")[0]), self._topic(topic_id)
        own = 2 if change["at"].topic_id == topic_id else 1 if topic and change["at"].project_id == topic["project_id"] else 0
        return (True, own) if row is not None and row.last else (False, 0)

    async def _apply_line(self, change: dict[str, Any], device_id: str | None) -> dict[str, Any]:
        """카드의 줄 하나. 지금 값이 카드의 이전 값과 같을 때만 쓴다."""
        row = self.rows.get(change["key"].partition("/")[0])
        if row is None:
            return self.changes.set_state(change, "failed", note="지금은 바꿀 수 없는 설정입니다.")
        ctx = self._ctx(change["head_profile"], change["topic_id"])
        try:
            now = await row.read(ctx, change["at"])
            conditions_changed = row.snapshot is not None and row.snapshot(ctx, change["after"]) != change["after"]
        except Exception as exc:  # noqa: BLE001
            return self.changes.set_state(change, "failed", note=_reason(exc, "지금 값을 확인하지 못해 바꾸지 않았습니다."))
        if self.changes.get(change["id"]) is None:
            return change  # 그 사이 주제가 지워졌다. 기록할 곳이 없으면 쓰지 않는다
        # 원본을 보여 주지 않은 이전 버전의 고용 카드도 새로 확인받는다.
        if conditions_changed or (change["before"] is not UNKNOWN and not _same(now, change["before"])):
            return self.changes.set_state(change, "stale")
        if row.write is not None:
            return await self._apply(row, ctx, self.changes.set_state(change, "unconfirmed"), confirmed=True)
        try:
            with self.service.store.txn():
                sent = self.changes.set_state(change, "sent")
                self.app.want(change["key"], change["after"], change_id=change["id"], device_id=device_id if row.mac_only else None)
            return sent
        except Exception as exc:  # noqa: BLE001 - 한 줄의 실패가 나머지를 막지 않는다
            return self.changes.set_state(change, "failed", note=_reason(exc, "맥 앱에 보내지 못했습니다."))

    async def _undo(self, change_id: str) -> dict[str, Any]:
        async with self._lock:
            change = self.changes.get(change_id)
            if change is None:
                raise errors.setting_not_found()
            row = self.rows.get(change["key"].partition("/")[0])
            if row is None or not self.changes.can_undo(change):
                raise errors.setting_conflict()
            ctx = self._ctx(change["head_profile"], change["topic_id"])
            try:
                now = await row.read(ctx, change["at"])
            except Exception as exc:  # noqa: BLE001
                raise errors.setting_conflict(_reason(exc, "지금 값을 확인하지 못해 되돌리지 않았습니다.")) from None
            change = self.changes.get(change_id)  # 읽는 사이 주제가 지워지거나 헤드가 바뀔 수 있다
            if change is None:
                raise errors.setting_not_found()
            if not self.changes.can_undo(change):
                raise errors.setting_conflict()
            if row.write is None:
                # 맥이 여러 대면 아직 이전 값인 맥이 있을 수 있다. 이전 값도 새 값도 아니거나 더 새로운 요청이 가고 있으면 그 뒤에 바뀐 것이다.
                moved = now is not UNKNOWN and not _reached(row, now, change["after"]) and not _same(now, change["before"])
                if moved or any(c["state"] != "waiting" for c in self.changes.open_of(change["key"], change["at"])):
                    raise errors.setting_conflict(_CHANGED)
                with self.service.store.txn():
                    change = self.changes.set_undo(change, UNDOING)
                    self.app.want(change["key"], change["before"], change_id=change_id, undo=True)
            else:
                if not _reached(row, now, change["after"]):
                    raise errors.setting_conflict(_CHANGED)
                change = await self._undo_server(row, ctx, self.changes.set_state(change, "unconfirmed"))
            self._emit([change["topic_id"]])
            return self._response([change], change["topic_id"])

    async def _undo_server(self, row: Row, ctx: Ctx, change: dict[str, Any]) -> dict[str, Any]:
        self._applying.add(change["id"])
        try:
            now, error = await self._put(row, ctx, change, change["before"], True)
        finally:
            self._applying.discard(change["id"])
        if _same(now, change["before"]):
            return self.changes.set_state(change, "undone")
        note = _reason(error, "되돌리지 못했습니다.") if error else "되돌리지 못했습니다."
        return self.changes.set_state(change, "applied" if _reached(row, now, change["after"]) else "unconfirmed", note=note)

    def _response(self, changes: Iterable[dict[str, Any]], topic_id: str) -> dict[str, Any]:
        """`{changes, topic}`. 줄이 남아 있으면 지금 상태, 주제와 함께 지워졌으면 마지막으로 안 상태다."""
        topic = self._topic(topic_id)
        return {"changes": [self.changes.view(self.changes.get(change["id"]) or change) for change in changes],
                "topic": None if topic is None else self.service.views.topic(topic)}

    # -- 맥의 보고 ------------------------------------------------------------------------------------------------------
    def _settle(self, settled: Iterable[Settled]) -> list[str]:
        """맥의 보고로 정해진 결과를 줄에 옮기고 바뀐 주제들을 돌려준다. 이미 닫힌 줄(`stale` 등)은 그대로 둔다."""
        topics = []
        for result in settled:
            change = self.changes.get(result.change_id)
            if change is None:
                continue
            state, done = change["state"], result.state == "applied"
            if result.undo:
                if state == "applied" and done:
                    self.changes.set_state(change, "undone")
                elif state == "applied" and change["undoable"] == UNDOING:  # 이전 값이 적용되지 않았다: 되돌리기를 다시 준다
                    again = change["head_profile"] == self._head()
                    self.changes.set_undo(change, CAN_UNDO if again else NO_UNDO, note=result.reason or "되돌리지 못했습니다.")
                else:
                    continue
            elif done and state in ("sent", "failed", "unconfirmed"):  # 한 대가 실패한 뒤에도 다른 맥이 성공하면 적용이다
                self.changes.set_state(change, "applied", note=None if state == "failed" or change["note"] == NO_MAC else change["note"])
            elif not done and state in ("sent", "unconfirmed"):
                self.changes.set_state(change, "failed", note=result.reason or "맥 앱에서 바꾸지 못했습니다.")
            else:
                continue
            topics.append(change["topic_id"])
        return topics

    # -- 보기(views). 실패를 올려도 부르는 쪽이 없음으로 본다 -------------------------------------------------------------
    def message_changes(self, delivery_id: str) -> list[dict[str, Any]]:
        return self.changes.views_of(delivery_id)

    def topic_marks(self, topic_ids: list[str]) -> dict[str, set[str]]:
        """주제별 표시: `waiting`(기다리는 카드가 있음), `app`(맥 앱이 `/app-settings`를 읽을 일이 있음)."""
        waiting = set(self.changes.waiting_topics())
        app = {*self.changes.requesting_topics(), *self.app.open_topics()}
        return {t: marks for t in topic_ids
                if (marks := ({"waiting"} if t in waiting else set()) | ({"app"} if t in app else set()))}

    def waiting_topics(self) -> list[str]:
        return self.changes.waiting_topics()

    def _emit(self, topics: Iterable[str]) -> None:
        """커밋 뒤에 부른다. 주제마다 `topic.updated` 하나(지워진 주제는 건너뛴다)."""
        for topic_id in dict.fromkeys(topics):
            emit_dev(self.service.bus, self.service.views, topic_id)

    # -- 수명 -----------------------------------------------------------------------------------------------------------
    def _cutoff(self) -> str:
        return format_ts(self.service.clock.now() - timedelta(hours=HEAD_SETTING_CARD_HOURS))

    def head_changed(self, previous: str) -> None:
        """헤드 지정이 바뀌었다. 이벤트 루프에서 부른다. 예외를 내지 않는다."""
        try:
            self._emit(self.changes.leave_head(previous, keep=self._applying))
        except Exception as exc:  # noqa: BLE001 - 카드를 누를 때 헤드를 다시 본다
            log.warning("이전 헤드의 설정 카드를 닫지 못했습니다: %s", type(exc).__name__)

    def topic_archived(self, topic_id: str) -> None:
        """주제가 보관됐다. 보관을 알리는 `topic.updated`보다 먼저 부른다. 예외를 내지 않는다."""
        try:
            self.changes.expire_topic(topic_id, keep=self._applying)
        except Exception as exc:  # noqa: BLE001
            log.warning("보관한 주제의 설정 카드를 닫지 못했습니다: %s", type(exc).__name__)

    async def tick(self) -> None:
        """주기 작업(약 60초): 만료, 결과 미확인, 30일 지난 맥별 보고. 예외를 내지 않는다."""
        for step in (lambda: self.changes.expire_older(self._cutoff(), keep=self._applying), self._give_up,
                     lambda: self._settle(self.app.tick())):
            try:
                with self.service.store.txn():
                    topics = step()
                self._emit(topics)
            except Exception as exc:  # noqa: BLE001 - 다음 회차에 다시 한다
                log.warning("설정 변경의 주기 작업 실패: %s", type(exc).__name__)

    def _give_up(self) -> list[str]:
        """맥 전용 실행의 결과가 끝내 오지 않았다. 더 보내지 않는다."""
        old = self.changes.old_mac_runs(self._cutoff())
        for change in old:
            self.changes.set_state(change, "unconfirmed")
            self.app.drop(change["id"])
        return [change["topic_id"] for change in old]
