"""아이폰 알림(계약 6절 **아이폰 알림**): 이벤트를 보고 등록된 기기마다 암호화해 Apple 알림 서버로 보낸다.

- 등록은 지금 `gate`를 실은 켜기 요청으로만 생긴다. 다른 어떤 일도 등록을 만들거나 되살리지 않는다.
- 보내기는 답 처리와 따로 돈다. 실패하거나 느려도 대화에는 영향이 없다.
- 주소·열쇠·본문은 로그·이벤트·응답·예외에 넣지 않는다.
"""

from __future__ import annotations

import asyncio
import base64
import json
import logging
import re
from collections import deque
from datetime import datetime, timedelta
from typing import TYPE_CHECKING, Any, Awaitable, Callable, Iterable

from .. import choice_cards, errors
from ..clock import Clock
from ..events import Event, EventBus
from ..store import Store
from ..views import Views
from . import rules
from .book import Book, Device
from .rules import KINDS, Notice

if TYPE_CHECKING:
    from .crypto import SigningKey
    from .sender import Sender

log = logging.getLogger("hejo_app")

Post = Callable[[str, dict[str, str], bytes], Awaitable[tuple[int, str | None]]]
Sleep = Callable[[float], Awaitable[Any]]

KEY_FILE_NAME = "push_vapid.pem"
VISIBLE_SECONDS = 40        # 앱은 보이는 동안 25초마다 알린다
RETRY_SECONDS = (5, 30)
RETRY_AFTER_MAX_SECONDS = 60
HANDLED_NOTICES = 200       # 같은 알림을 한 번만 보내려고 기억하는 수(맥 앱과 같다)
TEXT_MAX_CHARS = 2048

# 소문자·점 위치까지 정해 두어 사용자 정보, 끝 점, 다른 포트, 다른 표기의 호스트가 들어올 자리가 없다.
_ENDPOINT = re.compile(r"https://(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+push\.apple\.com(?::443)?/[A-Za-z0-9._~!$&'()*+,;=:@%/?-]+")
_BASE64URL = re.compile(r"[A-Za-z0-9_-]+={0,2}")
_ENABLE_KEYS = {"gate", "endpoint", "p256dh", "auth", "kinds"}
_CHANGE_KEYS = {"id", "rev", "kinds"}


def _badge_count(unread: Iterable[dict], pending: Iterable[dict], cards: Iterable[dict]) -> int:
    topics = {item["topic_id"] for item in unread}
    topics.update(item["topic_id"] for item in cards)
    separate = 0
    for item in pending:
        topic_id = (item.get("origin") or item)["topic_id"]
        if topic_id:
            topics.add(topic_id)
        else:
            separate += 1
    return len(topics) + separate


def create_push(store: Store, bus: EventBus, views: Views, clock: Clock, *, post: Post | None = None,
                sleep: Sleep = asyncio.sleep) -> Push:
    return Push(store, bus, views, clock, post, sleep)


class Push:
    def __init__(self, store: Store, bus: EventBus, views: Views, clock: Clock, post: Post | None, sleep: Sleep):
        self.store = store
        self.views = views
        self._badges: dict[str, int | None] = {}
        self.bus = bus
        self.clock = clock
        self.book = Book(store, clock)
        self.post: Post = post or self._post
        self._sleep = sleep
        self._path = store.path.parent / KEY_FILE_NAME
        self._signing: SigningKey | None = None
        self._warned = False
        self._sender: Sender | None = None
        self._started = self._closed = False
        self._queue: asyncio.Queue[Event] | None = None
        self._listener: asyncio.Task | None = None
        self._tasks: set[asyncio.Task] = set()
        self._handled: deque[str] = deque(maxlen=HANDLED_NOTICES)
        # 앱이 보이는지는 메모리에만 둔다: 등록 id → 이때까지 보이는 것으로 본다 / 붙잡아 둔 알림들
        self._visible: dict[str, datetime] = {}
        self._held: dict[str, set[asyncio.Future[bool]]] = {}

    # -- 시작과 끝 ------------------------------------------------------------------------------------------------
    def start(self) -> None:
        """요청마다 불린다. 이벤트 루프 안에서 한 번만 시작하고, 실패해도 그 요청을 막지 않는다."""
        if self._started or self._closed:
            return
        try:
            asyncio.get_running_loop()
        except RuntimeError:
            return
        try:
            self._sync()
        except Exception as exc:  # noqa: BLE001 - 다음 요청에서 다시 시작한다
            log.warning("아이폰 알림을 시작하지 못했습니다: %s", type(exc).__name__)
            return
        self._started = True

    async def close(self) -> None:
        """아직 보내지 못한 알림은 버린다."""
        self._closed = True
        tasks = [*self._tasks, *([self._listener] if self._listener else [])]
        self._stop_listening()
        for task in tasks:
            task.cancel()
        await asyncio.gather(*tasks, return_exceptions=True)
        if self._sender is not None:
            await self._sender.close()
            self._sender = None

    def _sync(self) -> None:
        """보낼 수 있는 등록이 있을 때만 이벤트를 듣는다. 등록이 생기거나 사라질 수 있는 일마다 부른다."""
        devices = self.book.devices()
        if devices and self._key() is not None:
            devices = self.book.devices()  # 열쇠를 처음 읽으면 다른 열쇠의 등록이 지워진다
        ids = {device.id for device in devices}
        self._visible = {id: until for id, until in self._visible.items() if id in ids}
        if not ids or self._signing is None or self._closed:
            self._stop_listening()
        elif self._listener is None:
            self._queue = self.bus.subscribe()
            self._listener = asyncio.create_task(self._listen(self._queue))

    def _stop_listening(self) -> None:
        if self._listener is not None:
            self.bus.unsubscribe(self._queue)
            self._listener.cancel()
            self._queue = self._listener = None

    def _key(self) -> SigningKey | None:
        """서명 열쇠. 한 번 읽으면 계속 쓴다. 라이브러리가 없거나 파일이 틀리면 `None`이고 등록과 파일은 그대로 둔다."""
        if self._signing is None:
            try:
                from . import crypto, sender  # noqa: F401 - `httpx`가 없는 것도 여기서 안다

                key = crypto.open_key(self._path)
            except Exception as exc:  # noqa: BLE001
                if not self._warned:
                    self._warned = True
                    log.warning("아이폰 알림을 쓸 수 없습니다. 서명 열쇠 파일과 라이브러리를 확인하세요: %s", type(exc).__name__)
                return None
            self.book.keep_key(key.id)
            self._signing = key
        return self._signing

    # -- API ------------------------------------------------------------------------------------------------------
    def info(self) -> dict[str, Any]:
        key = self._key()
        self._sync()
        if key is None:
            return {"public_key": None, "gate": None}
        return {"public_key": key.public, "gate": f"{key.id}.{self.book.gate()}"}

    def put(self, body: Any) -> dict[str, Any]:
        """켜기 또는 종류 바꾸기(본문의 키로 가른다)."""
        if _keys(body) == _CHANGE_KEYS:
            if type(body["rev"]) is not int:
                raise _invalid("rev")
            device = self.book.change(_text(body, "id"), body["rev"], _kinds(body, 0))
            self._sync()
            return _answer(device)
        if _keys(body) != _ENABLE_KEYS:
            raise _invalid()
        gate, endpoint, kinds = _text(body, "gate"), _endpoint(body), _kinds(body, 1)
        point, auth = _raw(body, "p256dh", 65), _raw(body, "auth", 16)
        key = self._key()
        key_id, _, nonce = gate.partition(".")
        if key is None or key_id != key.id:
            return _answer(None)
        from . import crypto

        try:
            crypto.device_key(point)
        except ValueError:
            raise _invalid("p256dh") from None
        device = self.book.add(nonce, key.id, endpoint, crypto.b64(point), crypto.b64(auth), kinds)
        if device is not None:
            self._visible[device.id] = self.clock.now() + timedelta(seconds=VISIBLE_SECONDS)  # 방금 켠 사람은 앱을 보고 있다
        self._sync()
        return _answer(device)

    def delete(self, body: Any) -> dict[str, int]:
        if _keys(body) == {"all"}:
            if body["all"] is not True:
                raise _invalid("all")
            removed = self.book.clear()
        elif _keys(body) == {"endpoint"}:
            removed = self.book.remove(_endpoint(body))
        else:
            raise _invalid()
        self._sync()
        return {"removed": removed}

    def presence(self, body: Any) -> dict[str, Any]:
        """보임 알리기. 계속 보이면 붙잡아 둔 알림을 버리고(앱 안 배너로 보였다), 가려졌으면 바로 보낸다."""
        if _keys(body) != {"endpoint", "visible"}:
            raise _invalid()
        visible = body["visible"]
        if type(visible) is not bool:
            raise _invalid("visible")
        device = self.book.seen(_endpoint(body))
        if device is not None:
            if visible:
                self._visible[device.id] = self.clock.now() + timedelta(seconds=VISIBLE_SECONDS)
            else:
                self._visible.pop(device.id, None)
            for held in self._held.pop(device.id, ()):
                if not held.done():
                    held.set_result(visible)
        self._sync()
        return _answer(device)

    async def test(self, body: Any) -> dict[str, Any]:
        """시험 알림. 앱이 보여도, 종류를 껐어도 바로 한 번 보낸다."""
        if _keys(body) != {"id"}:
            raise _invalid()
        id = _text(body, "id")
        if self.book.get(id) is not None and self._key() is None:
            return {"sent": False, "reason": "unreachable"}
        device = self.book.get(id)
        outcome = "unknown" if device is None else (await self._send(device, rules.test_notice()))[0]
        if outcome == "gone":
            outcome = "unknown"  # Apple이 없는 기기라고 해서 방금 등록을 지웠다
        return {"sent": outcome == "sent", "reason": None if outcome == "sent" else outcome}

    # -- 이벤트에서 전송까지 ----------------------------------------------------------------------------------------
    async def _listen(self, queue: asyncio.Queue[Event]) -> None:
        while True:
            event = await queue.get()
            try:
                self._on_event(event)
            except Exception as exc:  # noqa: BLE001 - 이벤트 하나 때문에 알림이 멈추지 않는다
                log.warning("아이폰 알림을 준비하지 못했습니다: %s", type(exc).__name__)

    def _on_event(self, event: Event) -> None:
        title = None
        if event.type == "message.created" and event.data["message"].get("card"):
            title = self.store.scalar("SELECT title FROM topics WHERE id = ?", (event.data["topic_id"],))
        notice = rules.notice(event.type, event.data, title)
        if notice is None or notice.id in self._handled:
            return
        self._handled.append(notice.id)
        for device in self.book.devices():
            if notice.kind in device.kinds:
                task = asyncio.create_task(self._deliver(device.id, notice))
                self._tasks.add(task)
                task.add_done_callback(self._tasks.discard)

    async def _deliver(self, id: str, notice: Notice) -> None:
        try:
            await self._attempts(id, notice)
        except Exception as exc:  # noqa: BLE001 - 예외의 글에는 주소가 들어 있을 수 있어 종류만 적는다
            log.warning("아이폰 알림을 보내지 못했습니다: %s", type(exc).__name__)

    async def _attempts(self, id: str, notice: Notice) -> None:
        for pause in (*RETRY_SECONDS, None):
            if not await self._unseen(id):
                return
            device = self._still_wanted(id, notice)
            if device is None:
                return
            outcome, retry_after = await self._send(device, notice)
            if outcome != "unreachable" or pause is None:
                return
            await self._sleep(pause if retry_after is None else retry_after)

    async def _unseen(self, id: str) -> bool:
        """앱이 보이는 동안 알림을 붙잡는다. 다음 소식도 '보임'이면 거짓, 가려졌거나 소식이 끊기면 참."""
        until = self._visible.get(id)
        left = (until - self.clock.now()).total_seconds() if until else 0
        if left <= 0:
            return True
        news: asyncio.Future[bool] = asyncio.get_running_loop().create_future()
        self._held.setdefault(id, set()).add(news)
        silence = asyncio.ensure_future(self._sleep(min(left, VISIBLE_SECONDS)))
        try:
            await asyncio.wait({news, silence}, return_when=asyncio.FIRST_COMPLETED)
        finally:
            silence.cancel()
            waiting = self._held.get(id, set())
            waiting.discard(news)
            if not waiting:
                self._held.pop(id, None)
        return not (news.done() and news.result())

    def _still_wanted(self, id: str, notice: Notice) -> Device | None:
        """보내기 직전 확인. 그 사이 끈 등록·종류와 이미 답한 대기·카드의 알림은 버린다."""
        device = self.book.get(id)
        if device is None or notice.kind not in device.kinds:
            return None
        if notice.pending_id and self.store.scalar("SELECT state FROM pending WHERE id = ?", (notice.pending_id,)) != "pending":
            return None
        if notice.card_id and not self.store.scalar(
                "SELECT 1 FROM messages m JOIN topics t ON t.id = m.topic_id WHERE m.id = ? AND t.archived = 0 "
                "AND m.seq = (SELECT MAX(seq) FROM messages WHERE topic_id = m.topic_id)", (notice.card_id,)):
            return None
        if notice.choice_message_id and not choice_cards.waiting_for_message(self.store, notice.choice_message_id):
            return None
        return device

    def _badge(self, notice_id: str) -> int | None:
        from .. import reads

        if notice_id not in self._badges:
            # 함께 보내는 기기는 계산을 공유한다. 뒤늦게 보내거나 재시도할 때는 다시 읽는다.
            asyncio.get_running_loop().call_soon(self._badges.pop, notice_id, None)
            count = None
            try:
                unread = reads.unread_topics(self.store, self.views.sms_cards_of)
                rows = self.store.all("SELECT topic_id, delivery_id FROM pending WHERE state = 'pending'")
                origins = {}
                for row in rows:
                    delivery_id = row["delivery_id"]
                    if delivery_id not in origins:
                        origins[delivery_id] = self.views.pending_origin(delivery_id)
                pending = ({"topic_id": row["topic_id"], "origin": origins[row["delivery_id"]]} for row in rows)
                count = _badge_count(unread, pending, self.views.card_topics())
            except Exception:
                # 숫자를 생략하면 워커가 기존 숫자를 유지한다. 알림은 그대로 보낸다.
                log.warning("아이콘 숫자를 읽지 못했습니다.")
            self._badges[notice_id] = count
        return self._badges[notice_id]

    async def _send(self, device: Device, notice: Notice) -> tuple[str, int | None]:
        """한 번 보내고 결과를 적는다. (결과 낱말, 다시 보낼 때까지 기다릴 초)."""
        from . import crypto

        payload = {"v": 1, "id": notice.id, "kind": notice.kind, "title": notice.title, "body": notice.body,
                   "topic_id": notice.topic_id}
        count = self._badge(notice.id)
        if count is not None:
            payload["badge"] = count
        text = json.dumps(payload, ensure_ascii=False, separators=(",", ":"))
        status, retry_after = await self.post(device.endpoint, {
            "Authorization": self._signing.authorization(device.endpoint, self.clock.now()),
            "Content-Encoding": "aes128gcm",
            "Content-Type": "application/octet-stream",
            "TTL": str(notice.ttl),
            "Urgency": notice.urgency,
        }, crypto.encrypt(text.encode(), crypto.unb64(device.p256dh), crypto.unb64(device.auth)))
        outcome = _outcome(status)
        if outcome == "sent":
            self.book.sent(device.id)
        else:
            if outcome == "gone":
                self.book.drop(device.id)
            else:
                self.book.failed(device.id, outcome)  # 두 번 이어진 거절이면 등록이 사라진다
            self._sync()
        return outcome, _seconds(retry_after)

    async def _post(self, url: str, headers: dict[str, str], body: bytes) -> tuple[int, str | None]:
        if self._sender is None:
            from .sender import Sender

            self._sender = Sender()
        return await self._sender.post(url, headers, body)


def _outcome(status: int) -> str:
    if 200 <= status < 300:
        return "sent"
    if status in (404, 410):
        return "gone"
    return "unreachable" if status in (0, 429) or status >= 500 else "rejected"


def _seconds(retry_after: str | None) -> int | None:
    """`Retry-After`가 60초 이하의 수일 때만 따른다."""
    if retry_after is None or not re.fullmatch(r"[0-9]{1,2}", retry_after):
        return None
    seconds = int(retry_after)
    return seconds if seconds <= RETRY_AFTER_MAX_SECONDS else None


# -- 요청과 응답의 모양 ---------------------------------------------------------------------------------------------
def _answer(device: Device | None) -> dict[str, Any]:
    if device is None:
        return {"id": None, "kinds": None, "rev": None}
    return {"id": device.id, "kinds": list(device.kinds), "rev": device.rev}


def _invalid(field: str | None = None) -> errors.ApiError:
    return errors.invalid_request("알림 요청이 올바르지 않습니다.", field)


def _keys(body: Any) -> set[str]:
    if not isinstance(body, dict):
        raise _invalid()
    return set(body)


def _text(body: dict[str, Any], field: str) -> str:
    value = body[field]
    if not isinstance(value, str) or not value.isascii() or not 0 < len(value) <= TEXT_MAX_CHARS:
        raise _invalid(field)
    return value


def _endpoint(body: dict[str, Any]) -> str:
    value = _text(body, "endpoint")
    if not _ENDPOINT.fullmatch(value):
        raise _invalid("endpoint")
    return value


def _raw(body: dict[str, Any], field: str, size: int) -> bytes:
    value = _text(body, field)
    if not _BASE64URL.fullmatch(value):
        raise _invalid(field)
    value = value.rstrip("=")
    try:
        data = base64.urlsafe_b64decode(value + "=" * (-len(value) % 4))
    except ValueError:
        raise _invalid(field) from None
    if len(data) != size:
        raise _invalid(field)
    return data


def _kinds(body: dict[str, Any], least: int) -> list[str]:
    value = body["kinds"]
    if (not isinstance(value, list) or len(value) < least or any(kind not in KINDS for kind in value)
            or len(set(value)) != len(value)):
        raise _invalid("kinds")
    return value
