"""문자 기능의 창구(계약 6절 **헤드 문자**). 도우미 연결·확인 카드·새 문자 알림을 묶어 도구, 설정 줄, HTTP, 주기 작업에 준다.

- `head.types.SmsP`의 다섯 메서드는 도구 스레드에서 불리는 막히는 호출이다. 나머지는 이벤트 루프에서 부르고 막히는 일은 스레드로 넘긴다.
- 받는 사람의 이름과 번호는 도우미가 준 값만 카드에 적는다.
- 도우미의 오류는 여기서 `HELP`의 문장으로 바꾼다.
"""

from __future__ import annotations

import asyncio
import concurrent.futures
import logging
from pathlib import Path
from typing import TYPE_CHECKING, Any, Awaitable, Callable, Iterable

from .. import errors
from ..dev_announce import emit_dev
from ..head.types import Refused
from . import ALERTS_NEED_SMS, CLOSED, FIRST_TIME, HELP, NOT_IN_ALERT, SMS_OFF
from .cards import Cards, target_of
from .client import Link, LinkError
from .watch import Watch

if TYPE_CHECKING:
    from ..service import Service

log = logging.getLogger("hejo_app")

SOCKET_NAME = "messages.sock"
_POST_SECONDS = 30


def _digits(handle: str) -> str:
    """비교용 번호(국가 번호는 한국으로 본다). 메일은 소문자 그대로."""
    if "@" in handle:
        return handle.strip().lower()
    number = "".join(c for c in handle if c.isdigit())
    return "82" + number[1:] if number.startswith("0") and "+" not in handle else number


def _same(a: str, b: str) -> bool:
    return bool(_digits(a)) and _digits(a) == _digits(b)


class SmsDesk:
    def __init__(self, service: "Service", guard_ready: Callable[[str], bool], *, link: Link | None = None):
        self.service = service
        self._guard_ready = guard_ready
        self.link = link or Link(Path(service.store.path).parent / SOCKET_NAME)
        self.watch = Watch(service.store, self.link, service.clock, ready=self._ready, quiet=self._quiet, post=self._post,
                           tell=self._tell)
        self.cards = Cards(service.store, self.link, self._head, self.watch.enabled)

    # -- 헤드 도구(별도 스레드) ------------------------------------------------------------------------------------------
    def chats(self, *, query: str | None, unread: bool, limit: int) -> list[dict[str, Any]]:
        self._need_on()
        asked = {"query": query} if query else {}
        rows = [{"type": "chat", **chat} for chat in self._call("chats", limit=limit, unread_only=unread, **asked)["chats"]]
        if query:
            rows += [{"type": "contact", **contact} for contact in self._call("find_contact", name=query)["contacts"]]
        return rows

    def read(self, *, chat_id: int, limit: int, before: int | None, wake_id: str | None) -> list[dict[str, Any]]:
        self._need_on()
        self._need_in_alert(wake_id, chat_id)
        more = {} if before is None else {"before": before}
        return self._call("history", chat_id=chat_id, limit=limit, **more)["messages"]

    def search(self, *, query: str, limit: int) -> list[dict[str, Any]]:
        self._need_on()
        return self._call("search", query=query, limit=limit)["messages"]

    def send(self, *, head_profile: str, topic_id: str, delivery_id: str, origin_key: str, wake_id: str | None,
             chat_id: int | None, to: str | None, text: str) -> dict[str, Any]:
        self._need_on()
        self._need_in_alert(wake_id, chat_id)
        target, note = self._chat(chat_id) if chat_id is not None else self._address(to or "")
        if wake_id is not None:  # 실패해서 다시 하는 알림은 처음 알림과 같은 부탁이다. 옛 카드가 함께 남지 않는다
            origin_key = self.watch.origin_of(wake_id)
        store = self.service.store
        with store.txn():  # 도우미를 기다리는 사이 보관·헤드 교체·끔이 있었으면 닫을 차례를 지난 카드가 생긴다
            self._need_on()
            if head_profile != self._head() or not store.scalar("SELECT 1 FROM topics WHERE id = ? AND archived = 0", (topic_id,)):
                raise Refused(CLOSED)
            card = self.cards.add(head_profile=head_profile, topic_id=topic_id, delivery_id=delivery_id, origin_key=origin_key,
                                  target=target, text=text, note=note)
        self._emit_soon([topic_id])
        return {"card_id": card["id"], "state": card["state"]}

    def remind(self, *, chat_id: int, message_id: int, remind_at: str | None, wake_id: str | None) -> dict[str, Any]:
        self._need_on()
        try:
            return self.watch.remind(chat_id=chat_id, message_id=message_id, remind_at=remind_at, wake_id=wake_id)
        except LinkError as exc:
            raise Refused(_help(exc.code)) from None

    def _chat(self, chat_id: int) -> tuple[dict[str, Any], None]:
        chats = self._call("chats", limit=1, unread_only=False, chat_id=chat_id)["chats"]
        if not chats:
            raise Refused(HELP["not_found"])
        return target_of(chats[0]), None

    def _address(self, to: str) -> tuple[dict[str, Any], str | None]:
        """번호나 메일. 이미 대화가 있으면 그 대화로 보낸다. 이름만 비슷한 대화를 고르지 않게 번호를 다시 맞춰 본다."""
        for chat in self._call("chats", limit=50, unread_only=False, query=to)["chats"]:
            if not chat["is_group"] and any(_same(to, handle) for handle in chat["handles"]):
                return target_of(chat), None
        contact = next((c for c in self._call("find_contact", name=to)["contacts"] if _same(to, c["handle"])), None)
        return {"to": to, "name": contact["name"] if contact else to, "handle": contact["handle"] if contact else to,
                "is_group": False}, FIRST_TIME

    def _need_on(self) -> None:
        if not self.watch.enabled():
            raise Refused(SMS_OFF)

    def _need_in_alert(self, wake_id: str | None, chat_id: int | None) -> None:
        if wake_id is not None and chat_id not in self.watch.chats_of(wake_id):
            raise Refused(NOT_IN_ALERT)

    def _call(self, method: str, **params: Any) -> dict[str, Any]:
        try:
            return self.link.call(method, **params)
        except LinkError as exc:
            raise Refused(_help(exc.code)) from None

    # -- 설정 줄(이벤트 루프) --------------------------------------------------------------------------------------------
    async def settings(self) -> dict[str, bool]:
        return {"enabled": self.watch.enabled(), "alerts": self.watch.alerts()}

    async def check(self, *, alerts: bool) -> None:
        """켤 수 있는가. 알림은 문자 사용이 켜져 있거나 그 확인 카드가 함께 기다릴 때 물을 수 있다(한 카드에서 차례로 켠다)."""
        if alerts and not self.watch.enabled() and not self.service.store.scalar(
                "SELECT 1 FROM head_setting_changes WHERE key = 'head.sms' AND state = 'waiting' LIMIT 1"):
            raise Refused(ALERTS_NEED_SMS)
        database = (await asyncio.to_thread(self._call, "status")).get("database")
        if database != "ok":
            raise Refused(_help(str(database)))

    async def set_enabled(self, on: bool) -> None:
        await asyncio.to_thread(self.watch.set_enabled, on)
        if not on:
            self._emit(self.cards.expire_all())

    async def set_alerts(self, on: bool) -> None:
        if on and not self.watch.enabled():
            raise Refused(ALERTS_NEED_SMS)
        try:
            await asyncio.to_thread(self.watch.set_alerts, on)
        except LinkError as exc:
            raise Refused(_help(exc.code)) from None

    # -- HTTP(이벤트 루프) ----------------------------------------------------------------------------------------------
    async def act_card(self, card_id: str, body: Any) -> dict[str, Any]:
        if not isinstance(body, dict) or set(body) != {"action"} or not isinstance(body["action"], str):
            raise errors.invalid_request("요청 본문이 올바르지 않습니다.")
        return await asyncio.shield(self._answer(card_id, body["action"]))  # 요청이 끊겨도 결과까지 적는다

    async def _answer(self, card_id: str, action: str) -> dict[str, Any]:
        done = await asyncio.to_thread(self.cards.answer, card_id, action)
        self._emit([done["topic_id"]])
        row = self.service.store.one("SELECT * FROM topics WHERE id = ?", (done["topic_id"],))
        return {"card": done["card"], "topic": None if row is None else self.service.views.topic(row)}

    # -- 보기와 깨우기 턴 ------------------------------------------------------------------------------------------------
    def message_cards(self, delivery_id: str) -> list[dict[str, Any]]:
        return self.cards.views_of(delivery_id)

    def waiting_topics(self) -> list[str]:
        return self.cards.waiting_topics()

    def _head(self) -> str:
        return self.service.head_desk.head.scope.head()

    def _ready(self) -> bool:
        head = self._head()
        return bool(head) and self._guard_ready(head) and not self.service.head_desk.head.mem.wake_active()

    def _quiet(self) -> tuple[str, str]:
        settings = self.service.head_desk.head.mem.proactive_settings()
        return settings.quiet_start, settings.quiet_end

    def _post(self, wake_id: str) -> str | None:
        """알림 틱의 스레드에서 불린다. 전달은 이벤트 루프에서 만든다."""
        async def make() -> str | None:
            return self.service.head_desk.wake_sms(wake_id)

        future = self._on_loop(make())
        if future is None:
            return None
        try:
            return future.result(_POST_SECONDS)
        except concurrent.futures.TimeoutError:
            future.cancel()
            return self.service.store.scalar("SELECT id FROM deliveries WHERE head_wake = ?", (wake_id,))  # 만든 뒤에 늦었을 수 있다

    def _tell(self, text: str) -> None:
        """알림 틱의 스레드에서 불린다. 정해진 글은 이벤트 루프에서 남긴다."""
        async def leave() -> None:
            self._safe("문자를 읽지 못한다는 안내", lambda: self.service.head_desk.leave_note(text))

        self._on_loop(leave())

    # -- 이벤트 ---------------------------------------------------------------------------------------------------------
    def _on_loop(self, work: Awaitable[Any]) -> concurrent.futures.Future | None:
        loop = self.service.head_desk.loop
        if loop is not None and loop.is_running():
            try:
                return asyncio.run_coroutine_threadsafe(work, loop)
            except RuntimeError:  # 확인과 넘기기 사이에 루프가 닫혔다
                pass
        work.close()
        return None

    def _emit(self, topics: Iterable[str]) -> None:
        for topic_id in dict.fromkeys(topics):
            emit_dev(self.service.bus, self.service.views, topic_id)

    def _emit_soon(self, topics: list[str]) -> None:
        async def emit() -> None:
            self._emit(topics)

        self._on_loop(emit())

    # -- 수명(이벤트 루프). 예외를 내지 않는다 ------------------------------------------------------------------------------
    def topic_archived(self, topic_id: str) -> None:
        """보관을 알리는 `topic.updated`보다 먼저 부른다."""
        self._safe("보관한 주제의 문자 카드 닫기", lambda: self.cards.expire_topic(topic_id) and None)

    def head_changed(self) -> None:
        """헤드가 바뀌거나 지정이 풀렸다. 새 헤드는 다시 허락받는다."""
        self._safe("헤드가 바뀐 뒤 문자 끄기", lambda: self.watch.set_enabled(False))
        self._safe("이전 헤드의 문자 카드 닫기", self.cards.expire_all)

    def recover(self) -> None:
        """시작 복구(`engine.recover` 뒤)."""
        self._safe("문자 카드 복구", self.cards.recover)
        self._safe("문자 알림 복구", self.watch.settle)

    async def tick(self) -> None:
        for name, step in (("만료", self.cards.tick), ("새 문자", self.watch.tick)):
            try:
                found = await asyncio.to_thread(step)
            except Exception as exc:  # noqa: BLE001 - 다음 회차에 다시 한다. 내용은 남기지 않는다
                log.warning("문자 주기 작업 실패(%s): %s", name, type(exc).__name__)
                continue
            if step == self.cards.tick:
                self._emit(found)

    def _safe(self, name: str, step: Callable[[], list[str] | None]) -> None:
        try:
            self._emit(step() or [])
        except Exception as exc:  # noqa: BLE001
            log.warning("%s 실패: %s", name, type(exc).__name__)


def _help(code: str) -> str:
    return HELP.get(code, HELP["failed"])
