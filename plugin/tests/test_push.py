"""아이폰 알림 서버(계약 6절 **아이폰 알림**, 10절 **아이폰 알림 등록**, 1.13절 10번).

- Apple 알림 서버로는 아무것도 보내지 않는다. `Apple.post`가 대신 받고, 본문은 여기서 따로 구현한 복호화로 푼다(`push/crypto.py`를 쓰지 않는다).
- 40초 보류와 5초·30초 재시도는 `Time`이 시계와 `sleep`을 함께 돌려 확인한다. 0건을 확인할 때는 같은 시간 뒤 1건이 가는 대조를 둔다.
- 문구와 규칙은 맥 앱의 Swift 원본을 읽어 대조한다. 맥 앱에 없는 고객 카드의 규칙은 웹앱 시험의 사례 표를 읽어 함께 쓴다.
"""

from __future__ import annotations

import asyncio
import base64
import hashlib
import hmac
import json
import logging
import os
import re
import secrets
import sys
from contextlib import asynccontextmanager
from dataclasses import dataclass, field, replace
from datetime import timedelta
from pathlib import Path
from typing import Any, AsyncIterator

import httpx
import pytest
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.hazmat.primitives.asymmetric.utils import encode_dss_signature
from cryptography.hazmat.primitives.ciphers.aead import AESGCM

from fake_customers import card_board
from fake_hermes import Approval, Complete, Delta, FakeHermes, Gate, Question, Wait
from harness import MOUNT_PREFIX, REPO_ROOT, Env, TestClock, async_test, make_env, messages, new_topic, send, wait_for
from hejo_app import push as push_mod
from hejo_app.clock import format_ts
from hejo_app.events import EVENT_TYPES
from hejo_app.push import book, create_push, crypto, rules, sender
from hejo_app.runtime import build_runtime, dispatch_head
from hejo_app.store import Store

MAC = REPO_ROOT / "apps" / "macos" / "HejoApp" / "Sources" / "HejoApp"
KINDS = ["approval", "question", "completed", "failed"]
NONE = {"id": None, "kinds": None, "rev": None}


# -- 도구 ---------------------------------------------------------------------------------------------------------
def b64(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode()


def unb64(text: str) -> bytes:
    return base64.urlsafe_b64decode(text + "=" * (-len(text) % 4))


def uncompressed(key: Any) -> bytes:
    return key.public_bytes(serialization.Encoding.X962, serialization.PublicFormat.UncompressedPoint)


class Phone:
    """아이폰 한 대의 등록. 본문은 RFC 8291의 받는 쪽 순서를 `hmac`으로 직접 계산해 푼다."""

    def __init__(self, name: str = "a", host: str = "web.push.apple.com"):
        self.private = ec.generate_private_key(ec.SECP256R1())
        self.point = uncompressed(self.private.public_key())
        self.auth = os.urandom(16)
        self.endpoint = f"https://{host}/example-{name}-{secrets.token_hex(8)}"

    def body(self, gate: str, kinds: list[str] | None = None) -> dict[str, Any]:
        return {"gate": gate, "endpoint": self.endpoint, "p256dh": b64(self.point), "auth": b64(self.auth),
                "kinds": KINDS if kinds is None else kinds}

    def open(self, body: bytes) -> bytes:
        salt, size, length = body[:16], int.from_bytes(body[16:20], "big"), body[20]
        point, sealed = body[21:21 + length], body[21 + length:]
        assert size == 4096 and length == 65 and len(sealed) <= size

        def derive(secret: bytes, salt: bytes, info: bytes, count: int) -> bytes:
            key = hmac.digest(salt, secret, hashlib.sha256)
            return hmac.digest(key, info + b"\x01", hashlib.sha256)[:count]

        shared = self.private.exchange(ec.ECDH(), ec.EllipticCurvePublicKey.from_encoded_point(ec.SECP256R1(), point))
        secret = derive(shared, self.auth, b"WebPush: info\x00" + self.point + point, 32)
        plain = AESGCM(derive(secret, salt, b"Content-Encoding: aes128gcm\x00", 16)).decrypt(
            derive(secret, salt, b"Content-Encoding: nonce\x00", 12), sealed, None)
        assert plain[-1] == 2  # 마지막 조각 표시
        return plain[:-1]


@dataclass
class Sent:
    phone: Phone
    headers: dict[str, str]
    payload: dict[str, Any]
    at: Any
    status: int


@dataclass
class Apple:
    clock: TestClock
    phones: dict[str, Phone] = field(default_factory=dict)
    sent: list[Sent] = field(default_factory=list)
    replies: list[tuple[int, str | None]] = field(default_factory=list)  # 비면 201
    gate: asyncio.Event | None = None  # 있으면 열릴 때까지 답하지 않는다

    def phone(self, name: str = "a") -> Phone:
        phone = Phone(name)
        self.phones[phone.endpoint] = phone
        return phone

    async def post(self, url: str, headers: dict[str, str], body: bytes) -> tuple[int, str | None]:
        status, retry_after = self.replies.pop(0) if self.replies else (201, None)
        phone = self.phones[url]
        self.sent.append(Sent(phone, headers, json.loads(phone.open(body)), self.clock.now(), status))
        if self.gate is not None:
            await self.gate.wait()
        return status, retry_after


class Time:
    """시계와 `sleep`을 함께 돌린다. 기다리던 것은 자기 시각에 순서대로 깨어난다."""

    def __init__(self, clock: TestClock):
        self.clock = clock
        self.waiting: list[tuple[Any, asyncio.Future]] = []

    async def sleep(self, seconds: float) -> None:
        entry = (self.clock.now() + timedelta(seconds=seconds), asyncio.get_running_loop().create_future())
        self.waiting.append(entry)
        try:
            await entry[1]
        finally:
            self.waiting.remove(entry)

    async def settle(self) -> None:
        for _ in range(30):
            await asyncio.sleep(0)

    async def advance(self, seconds: float) -> None:
        await self.settle()
        end = self.clock.now() + timedelta(seconds=seconds)
        while due := sorted((entry for entry in self.waiting if entry[0] <= end and not entry[1].done()), key=lambda e: e[0]):
            self.clock.current = max(self.clock.current, due[0][0])
            due[0][1].set_result(None)
            await self.settle()
        self.clock.current = end
        await self.settle()


@dataclass
class World:
    env: Env
    time: Time
    apple: Apple

    @property
    def store(self) -> Store:
        return self.env.runtime.store

    @property
    def push(self) -> push_mod.Push:
        return self.env.runtime.push

    @property
    def key_file(self) -> Path:
        return self.env.home / "hejo_app" / "push_vapid.pem"

    @property
    def listeners(self) -> int:
        return self.env.runtime.bus.subscriber_count

    def rows(self) -> list[dict[str, Any]]:
        return [dict(row) for row in self.store.all("SELECT * FROM push_subscriptions ORDER BY rowid")]

    async def restart(self, *, new_key: bool = False) -> None:
        await self.push.close()
        if new_key:
            self.key_file.unlink()
        rt = self.env.runtime
        rt.push = create_push(rt.store, rt.bus, rt.views, rt.clock, post=self.apple.post, sleep=self.time.sleep)
        rt.push.start()

    # 요청
    async def info(self) -> dict[str, Any]:
        return await self.env.ok(await self.env.get("/push"))

    async def put(self, body: Any) -> dict[str, Any]:
        return await self.env.ok(await self.env.put("/push/subscription", body))

    async def enable(self, phone: Phone, kinds: list[str] | None = None) -> dict[str, Any]:
        return await self.put(phone.body((await self.info())["gate"], kinds))

    async def delete(self, body: Any) -> int:
        return (await self.env.ok(await self.env.request("DELETE", "/push/subscription", body=body)))["removed"]

    async def presence(self, phone: Phone, visible: bool) -> dict[str, Any]:
        answer = await self.env.ok(await self.env.post("/push/presence", {"endpoint": phone.endpoint, "visible": visible}))
        await self.time.settle()
        return answer

    async def test(self, id: str) -> dict[str, Any]:
        return await self.env.ok(await self.env.post("/push/test", {"id": id}))

    async def hidden(self, name: str = "a", kinds: list[str] | None = None) -> tuple[Phone, dict[str, Any]]:
        """알림을 켜고 화면을 가린 아이폰."""
        phone = self.apple.phone(name)
        device = await self.enable(phone, kinds)
        await self.presence(phone, False)
        return phone, device

    # 이벤트
    def finish(self, id: str = "msg_1", **changes: Any) -> None:
        self.env.runtime.bus.emit("message.completed", completed(id, **changes))

    async def ask(self, id: str = "pnd_1", kind: str = "approval") -> str:
        """대기 하나를 DB에 만들고 이벤트를 낸다. 주제 id를 돌려준다."""
        project, topic = await new_topic(self.env, title="비밀 제목")
        self.store.run(
            "INSERT INTO pending(id, kind, project_id, topic_id, delivery_id, profile, payload, state, created_at) "
            "VALUES (?, ?, ?, ?, 'dlv_1', 'mira', '{\"command\": \"비밀 명령\"}', 'pending', 't')", (id, kind, project, topic))
        self.env.runtime.bus.emit(f"{kind}.requested", {"pending": self.env.runtime.views.pending_by_id(id)})
        await self.time.settle()
        return topic


def completed(id: str = "msg_1", *, state: str = "completed", text: str = "비밀 대화", card: Any = None,
              author: str | None = "mira", topic: str = "topic_1", **more: Any) -> dict[str, Any]:
    return {"topic_id": topic, "context": None, "delivery": {"id": "dlv_1", "recipient_profile": "atlas"},
            "message": {"id": id, "topic_id": topic, "author_kind": "agent", "author_profile": author, "state": state, "text": text,
                        "card": card, **more}}


@asynccontextmanager
async def world(home: Path, **kwargs: Any) -> AsyncIterator[World]:
    async with make_env(home, **kwargs) as env:
        it = World(env, Time(env.clock), Apple(env.clock))
        await it.restart()
        yield it


# -- 암호화와 서명 --------------------------------------------------------------------------------------------------
def test_encryption_matches_the_rfc_8291_example_exactly():
    """RFC 8291 5절과 부록 A의 값."""
    private = ec.derive_private_key(int.from_bytes(unb64("yfWPiYE-n46HLnH0KqZOF1fJJU3MYrct3AELtAQ-oRw"), "big"), ec.SECP256R1())
    body = crypto.encrypt(
        b"When I grow up, I want to be a watermelon",
        unb64("BCVxsr7N_eNgVRqvHtD0zTZsEc6-VV-JvLexhqUzORcxaOzi6-AYWXvTBHm4bjyPjs7Vd8pZGH6SRpkNtoIAiw4"),
        unb64("BTBZMqHH6r4Tts7J_aSIgg"), private=private, salt=unb64("DGv6ra1nlYgDCS1FRnbzlw"))
    assert b64(body) == (
        "DGv6ra1nlYgDCS1FRnbzlwAAEABBBP4z9KsN6nGRTbVYI_c7VJSPQTBtkgcy27mlmlMoZIIgDll6e3vCYLocInmYWAmS6TlzAC8wEqKK6PBru3jl7A_"
        "yl95bQpu6cVPTpK4Mqgkf1CXztLVBSt2Ks3oZwbuwXPXLWyouBWLVWGNWQexSgSxsj_Qulcy4a-fN")


def test_every_message_uses_a_new_key_and_salt():
    phone = Phone()
    first, second = (crypto.encrypt(b"x", phone.point, phone.auth) for _ in range(2))
    assert first[:16] != second[:16] and first[21:86] != second[21:86]
    assert phone.open(first) == phone.open(second) == b"x"


def verify_token(header: str, public_key: str) -> dict[str, Any]:
    match = re.fullmatch(r"vapid t=([\w-]+)\.([\w-]+)\.([\w-]+), k=([\w-]+)", header)
    head, claims, signature, key = match.groups()
    assert key == public_key and json.loads(unb64(head)) == {"typ": "JWT", "alg": "ES256"}
    raw = unb64(signature)
    assert len(raw) == 64
    ec.EllipticCurvePublicKey.from_encoded_point(ec.SECP256R1(), unb64(key)).verify(
        encode_dss_signature(int.from_bytes(raw[:32], "big"), int.from_bytes(raw[32:], "big")),
        f"{head}.{claims}".encode(), ec.ECDSA(hashes.SHA256()))
    return json.loads(unb64(claims))


@async_test
async def test_signature_is_valid_and_reused_for_hours(hermes_home):
    async with world(hermes_home) as w:
        _, device = await w.hidden()
        public = (await w.info())["public_key"]
        for wait in (0, 3600, 10 * 3600 - 60, 60, -48 * 3600):  # 마지막은 컴퓨터 시계가 뒤로 바로잡힌 경우
            w.env.clock.advance(wait)
            assert (await w.test(device["id"]))["sent"]
        tokens = [sent.headers["Authorization"] for sent in w.apple.sent]
        assert tokens[0] == tokens[1] == tokens[2] and len({tokens[2], tokens[3], tokens[4]}) == 3
        for sent in w.apple.sent:
            claims = verify_token(sent.headers["Authorization"], public)
            assert claims["aud"] == "https://web.push.apple.com" and claims["sub"] == "mailto:hejo@example.com"
            assert 3600 <= claims["exp"] - sent.at.timestamp() <= 12 * 3600


# -- 맥 원본과 같은 문구와 규칙 ---------------------------------------------------------------------------------------
def test_words_and_kinds_equal_the_mac_source():
    source = (MAC / "Settings" / "Logic" / "NotificationPolicy.swift").read_text(encoding="utf-8")
    # id 접두는 글자 그대로이거나 상수 이름이다. 상수는 원본에 적힌 값으로 푼다. 허락·질문이 여는 주제는 맥의 `answerTopicID`와 같은 답할 주제다(아래 시험).
    constants = dict(re.findall(r'static let (\w+) = "(\w+):"\n', source))
    found = re.findall(
        r'NotificationNotice\(\s*id: (?:"(\w+):"|(\w+)) \+ [\w.]+, kind: \.(\w+), title: "\\\([\w.]+\) · ([^"]+)",\s*'
        r'body: (?:"([^"]+)"|pending\.(flightCode)), topicID: (?:data\.topicID|Pending\.\w+\(pending\)\.answerTopicID)\)', source)
    assert len(found) == 6 == source.count("return NotificationNotice(")
    rows = [(kind, (prefix or constants[name], title, body or flight)) for prefix, name, kind, title, body, flight in found]
    scheduled = {kind: row for kind, row in rows if row[0] == "schedule"}
    mac = {kind: row for kind, row in rows if row[0] != "schedule"}
    assert set(mac) == set(KINDS) == set(rules.KINDS) and len(mac) == 4

    pending = {"id": "p1", "state": "pending", "profile": "mira", "flight_code": "HJ 7", "topic_id": "t1"}
    ours = [rules.notice(f"{kind}.requested", {"pending": pending}) for kind in ("approval", "question")]
    ours += [rules.notice("message.completed", completed("m1", state=state, topic="t1")) for state in ("completed", "failed")]
    for notice in ours:
        prefix, title, body = mac[notice.kind]
        assert notice.id == f"{prefix}:{'p1' if notice.pending_id else 'm1'}" and notice.topic_id == "t1"
        assert notice.title == f"mira · {title}"
        assert notice.body == ("HJ 7" if body == "flightCode" else body)
    assert [notice.kind for notice in ours] == KINDS

    # 예약 결과(계약 5절 `Message.schedule`)는 `message.created`로 온다. 표시가 없는 글은 알리지 않는다
    assert set(scheduled) == {"completed", "failed"}
    for ok, kind in ((True, "completed"), (False, "failed")):
        message = {"id": "m1", "schedule": {"profile": "mira", "job_id": "a1b2c3d4e5f6", "name": "아침 정리", "ok": ok}}
        notice = rules.notice("message.created", {"topic_id": "t1", "message": message, "deliveries": []})
        prefix, title, body = scheduled[kind]
        assert (notice.id, notice.kind, notice.title, notice.body, notice.topic_id) == (f"{prefix}:m1", kind, f"mira · {title}", body, "t1")
    assert rules.notice("message.created", {"topic_id": "t1", "message": {"id": "m1"}, "deliveries": []}) is None


@pytest.mark.parametrize("kind", ["approval", "question"])
def test_a_request_opens_the_topic_to_answer_in(kind):
    """계약 5절 `origin`: 원래 주제가 있으면 그 주제, 없으면 대기의 주제. 나머지는 같다."""
    source = (MAC / "Settings" / "Logic" / "NotificationPolicy.swift").read_text(encoding="utf-8")
    assert f"topicID: Pending.{kind}(pending).answerTopicID)" in source
    pending = {"id": "p1", "state": "pending", "profile": "mira", "flight_code": "HJ 7", "topic_id": "t_work", "project_id": "proj_work"}
    origin = {"topic_id": "t_head", "project_id": "proj_head", "message_id": "m1"}
    plain, handed = (rules.notice(f"{kind}.requested", {"pending": item}) for item in (pending, {**pending, "origin": origin}))
    assert plain.topic_id == "t_work" and handed == replace(plain, topic_id="t_head")
    for empty in (None, {}, {"topic_id": None}):
        assert rules.notice(f"{kind}.requested", {"pending": {**pending, "origin": empty}}) == plain


# 고객 카드의 사례 표. 원본은 웹앱 시험의 배열이고, 웹앱도 같은 표로 시험한다
def card_cases(name: str) -> list:
    source = (REPO_ROOT / "plugin/tests/webapp/push.test.mjs").read_text(encoding="utf-8")
    return json.loads(re.search(rf"^const {name} = (\[\n.*?^\]);", source, re.S | re.M).group(1))


CARD_CASES = card_cases("CARD_CASES")


def card_item(kind: str, text: str | None) -> dict[str, Any]:
    return {"kind": kind, "text": text} if kind == "badge" else {"kind": kind} if kind == "divider" else {"kind": "text", "role": kind, "text": text}


@pytest.mark.parametrize("case", CARD_CASES, ids=[case["name"] for case in CARD_CASES])
def test_customer_cards_are_notified_as_in_the_shared_table(case):
    card = case["card"] if "card" in case else {
        "cards": [{"type": "composed", "sections": [{"items": [card_item(*item) for item in items]} for items in case["sections"]]}],
        "next": case["next"], "markdown": ""}
    message = {"id": "m1", "author_kind": "agent", "author_profile": "atlas", "delivery_id": None, "state": "completed", "card": card,
               **case.get("message", {})}
    notice = rules.notice("message.created", {"topic_id": "t2", "message": message, "deliveries": []}, case.get("topic", "고객 A"))
    if case["want"] is None:
        assert notice is None
        return
    assert [notice.kind, notice.title, notice.body] == case["want"]
    waits = any(label in card["next"] for label in ("승인", "의견")) if isinstance(card.get("next"), list) else False
    assert (notice.id, notice.topic_id, notice.pending_id, notice.card_id) == ("card:m1", "t2", None, "m1" if waits else None)
    assert (notice.ttl, notice.urgency) == (24 * 3600, "high" if notice.kind in ("approval", "question") else "normal")


def test_silent_marks_equal_the_mac_source():
    source = (MAC / "Terminal" / "Logic" / "SilentReply.swift").read_text(encoding="utf-8")
    markers = re.search(r"static let markers: Set<String> = \[(.*)\]\n", source).group(1)
    assert set(re.findall(r'"([^"]+)"', markers)) == set(rules.SILENT_MARKERS)
    assert int(re.search(r"static let maxMarkerBytes = (\d+)\n", source).group(1)) == rules.SILENT_MAX_BYTES
    assert "text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()" in source


@pytest.mark.parametrize("changes, quiet", [
    ({"text": "[SILENT]"}, True), ({"text": " \n No_Reply\t"}, True), ({"text": "\u200bno reply\u3000"}, True), ({"text": "silent" + " " * 58}, True),
    ({"text": "silent" + " " * 59}, False), ({"text": "\x1csilent"}, False), ({"text": "[silent] 그리고 더"}, False), ({"text": ""}, False),
    ({"text": "silent", "state": "failed"}, False), ({"text": "silent", "card": {"next": None}}, False),
    ({"text": "[SILENT]", "sms_cards": [{"id": "smc_1", "state": "waiting"}]}, False),
    ({"state": "cancelled"}, True), ({"state": "streaming"}, True),
])
def test_silent_and_stopped_answers_are_not_notified(changes, quiet):
    assert (rules.notice("message.completed", completed(**changes)) is None) == quiet


def test_other_events_and_settled_requests_are_not_notified():
    data = {**completed(), "pending": {"id": "p", "state": "resolved", "profile": "mira", "flight_code": "HJ 1", "topic_id": "t"}}
    others = set(EVENT_TYPES) - {"message.completed", "approval.requested", "question.requested"}
    assert len(others) == 8
    assert all(rules.notice(event, data) is None for event in (*others, "approval.requested", "question.requested"))
    assert rules.notice("message.completed", completed(author=None)).title == "atlas · 답이 끝났어요"


@pytest.mark.parametrize("scheduled", [True, False])
def test_waiting_choices_replace_the_schedule_or_completion_notice(scheduled):
    data = completed(choice_cards=[{"state": "answered"}, {"state": "waiting", "question": "비밀 질문"}, {"state": "waiting"}])
    if scheduled:
        data["message"]["schedule"] = {"ok": True, "name": "비밀 예약", "profile": "mira"}
    event, other = ("message.created", "message.completed") if scheduled else ("message.completed", "message.created")
    notice = rules.notice(event, data, "비밀 제목")
    assert (notice.id, notice.kind, notice.title, notice.body, notice.topic_id) == (
        "choice:msg_1", "question", "mira · 질문이 있어요", "대화를 열어 확인하세요", "topic_1")
    assert rules.notice(other, data) is None
    data["message"]["choice_cards"] = [{"state": "answered"}, {"state": "stale"}, {"state": "expired"}]
    assert rules.notice(event, data) is None


@pytest.mark.parametrize("retry", [False, True])
@async_test
async def test_choice_checks_each_message_after_visibility_hold_and_sends_once(hermes_home, monkeypatch, retry):
    from hejo_app import choice_cards

    async with world(hermes_home) as w:
        waiting = {"first", "closed"}
        monkeypatch.setattr(choice_cards, "waiting_for_message", lambda store, message_id: message_id in waiting)
        phone = w.apple.phone()
        await w.enable(phone, ["question"])
        await w.hidden("other", ["completed"])
        for message_id in ("first", "first", "closed"):
            w.finish(message_id, choice_cards=[{"state": "waiting", "question": "비밀 질문"}])
        await w.time.settle()
        assert w.apple.sent == []
        waiting.remove("closed")
        if retry:
            w.apple.replies = [(503, None)]
        await w.presence(phone, False)
        waiting.remove("first")
        await w.time.advance(90)
        assert [sent.payload for sent in w.apple.sent] == [
            {"v": 1, "id": "choice:first", "kind": "question", "title": "mira · 질문이 있어요",
             "body": "대화를 열어 확인하세요", "topic_id": "topic_1", "badge": 0},
        ]


# -- 실제 대화에서 아이폰까지 ----------------------------------------------------------------------------------------
@pytest.mark.parametrize("remaining", ["waiting", "answered", "expired"])
@async_test
async def test_choice_waits_per_message_even_when_later_replies_exist(hermes_home, remaining):
    from test_choice_cards import ASK, ask, url

    async with world(hermes_home) as w:
        phone = w.apple.phone()
        await w.enable(phone, ["question"])
        _, topic = await new_topic(w.env)
        cards = await ask(w.env, topic, ASK, dict(ASK, ref="item_2"))
        message_id = (await messages(w.env, topic))[-1]["id"]
        answers = cards if remaining == "answered" else cards[:1]
        for card in answers:
            w.env.fake.script("mira", Complete("반영했습니다."))
            await w.env.ok(await w.env.post(url(topic, card), {"option_id": "left"}))
            await w.env.idle()
        assert not w.apple.sent
        if remaining == "expired":
            w.env.clock.advance(24 * 3600)
        await w.presence(phone, False)
        assert [sent.payload["id"] for sent in w.apple.sent] == ([f"choice:{message_id}"] if remaining == "waiting" else [])


@async_test
async def test_a_conversation_reaches_the_phone_without_its_content(hermes_home):
    fake = FakeHermes.with_team()
    async with world(hermes_home, fake=fake) as w:
        await w.hidden()
        _, topic = await new_topic(w.env, ("mira",), title="비밀 제목")
        flight = (await w.env.ok(await w.env.get(f"/topics/{topic}")))["flight_code"]
        fake.script("mira", Approval(request_id="r1", command="비밀 명령"), Question(), Delta("비밀 답"), Complete())
        await send(w.env, topic, "비밀 질문", ["mira"])
        for count, answer in ((1, {"choice": "allow_once"}), (2, {"answers": {"q1": "월별"}})):
            await wait_for(lambda: len(w.apple.sent) == count)
            pending = w.store.one("SELECT id FROM pending WHERE state = 'pending'")["id"]
            await w.env.ok(await w.env.post(f"/pending/{pending}/respond", answer))
        await w.env.idle()
        await wait_for(lambda: len(w.apple.sent) == 3)
        reply = w.store.scalar("SELECT id FROM messages WHERE author_kind = 'agent'")
        requests = [row["id"] for row in w.store.all("SELECT id FROM pending ORDER BY seq")]
        assert [sent.payload for sent in w.apple.sent] == [
            {"v": 1, "id": f"approval:{requests[0]}", "kind": "approval", "title": "mira · 허락이 필요해요", "body": flight,
             "topic_id": topic, "badge": 1},
            {"v": 1, "id": f"question:{requests[1]}", "kind": "question", "title": "mira · 질문이 있어요", "body": flight,
             "topic_id": topic, "badge": 1},
            {"v": 1, "id": f"completed:{reply}", "kind": "completed", "title": "mira · 답이 끝났어요", "body": "대화를 열어 확인하세요",
             "topic_id": topic, "badge": 1},
        ]
        urgent, normal = {"TTL": "3600", "Urgency": "high"}, {"TTL": "86400", "Urgency": "normal"}
        for sent, expected in zip(w.apple.sent, (urgent, urgent, normal)):
            assert {key: sent.headers[key] for key in expected} == expected
            assert sent.headers["Content-Encoding"] == "aes128gcm"
        row = w.rows()[0]
        assert row["last_ok_at"] == format_ts(w.env.clock.now()) and row["last_error"] is None


@async_test
async def test_requests_of_delegated_work_open_the_head_conversation(hermes_home):
    """헤드가 맡긴 일의 허락·질문은 원래 주제를 연다. 그 주제를 보관하면 `origin`이 빠져 직원 주제를 연다."""
    fake = FakeHermes.with_team()
    fake.toolset_configured["hejo_head"] = True
    async with world(hermes_home, fake=fake) as w:
        await w.hidden(kinds=["approval", "question"])
        revision = (await w.env.ok(await w.env.get("/head")))["revision"]
        await w.env.ok(await w.env.put("/head", {"profile": "default", "revision": revision}))
        project, topic = await new_topic(w.env, ("default", "atlas"), lead="atlas", title="비밀 제목")
        gate = Gate()
        fake.script("default", Wait(gate), Complete())
        fake.script("atlas", Approval(command="비밀 명령"), Question(), Question(request_id="srv_q2"), Complete())
        await send(w.env, topic, "비밀 부탁", ["default"])
        await wait_for(lambda: bool(fake.calls_of("run_turn")))
        linked = json.loads(dispatch_head("default", fake.calls_of("run_turn")[0]["session"], {"command": {
            "action": "connect", "profile": "atlas", "project_id": project, "title": "비밀 일", "instruction": "비밀 지시"}}))
        assert linked["ok"], linked
        work = linked["rows"][0]["topic_id"]
        gate.open()
        flight = (await w.env.ok(await w.env.get(f"/topics/{work}")))["flight_code"]
        for count, answer in ((1, {"choice": "allow_once"}), (2, {"answers": {"q1": "월별"}}), (3, {"answers": {"q1": "월별"}})):
            await wait_for(lambda: len(w.apple.sent) == count)
            pending = w.store.one("SELECT id, topic_id FROM pending WHERE state = 'pending'")
            assert pending["topic_id"] == work != topic
            if count == 2:
                w.store.run("UPDATE topics SET archived = 1 WHERE id = ?", (topic,))
            await w.env.ok(await w.env.post(f"/pending/{pending['id']}/respond", answer))
        await w.env.idle()
        assert [(sent.payload["kind"], sent.payload["title"], sent.payload["body"], sent.payload["topic_id"]) for sent in w.apple.sent] == [
            ("approval", "atlas · 허락이 필요해요", flight, topic),
            ("question", "atlas · 질문이 있어요", flight, topic),
            ("question", "atlas · 질문이 있어요", flight, work),
        ]


@async_test
async def test_an_answer_the_user_stopped_is_not_notified(hermes_home):
    fake = FakeHermes.with_team()
    async with world(hermes_home, fake=fake) as w:
        await w.hidden()
        _, topic = await new_topic(w.env, ("mira",))
        fake.script("mira", Delta("쓰는 중"), Wait(Gate()), Complete())
        await send(w.env, topic, "해줘", ["mira"])
        await wait_for(lambda: w.store.scalar("SELECT text FROM messages WHERE author_profile = 'mira'") == "쓰는 중")
        assert (await w.env.post(f"/topics/{topic}/interrupt")).status_code == 200
        await w.env.idle()
        assert w.store.scalar("SELECT state FROM messages WHERE author_profile = 'mira'") == "cancelled"
        w.finish("msg_control")
        await w.time.advance(120)
        assert [sent.payload["id"] for sent in w.apple.sent] == ["completed:msg_control"]


@async_test
async def test_a_stuck_push_does_not_hold_the_conversation(hermes_home):
    async with world(hermes_home) as w:
        await w.hidden()
        w.apple.gate = asyncio.Event()  # Apple이 답하지 않는다
        _, topic = await new_topic(w.env, ("mira",))
        for index in range(3):
            await send(w.env, topic, f"글 {index}", ["mira"])
            await w.env.idle()
        assert w.store.scalar("SELECT COUNT(*) FROM messages WHERE author_kind = 'agent' AND state = 'completed'") == 3
        await wait_for(lambda: len(w.apple.sent) == 3)


@async_test
async def test_same_notice_goes_once_to_every_phone_that_wants_it(hermes_home, monkeypatch):
    from hejo_app import reads

    calls = []
    unread_topics = reads.unread_topics

    def count(*args):
        calls.append(None)
        return unread_topics(*args)

    monkeypatch.setattr(reads, "unread_topics", count)
    async with world(hermes_home) as w:
        a, _ = await w.hidden("a")
        await w.hidden("b", ["approval"])
        c, _ = await w.hidden("c", ["failed", "completed"])
        w.finish()
        w.finish()  # 끼워 넣은 전달이 닫힐 때 같은 답으로 한 번 더 온다
        await w.time.advance(60)
        assert [sent.phone for sent in w.apple.sent] == [a, c]
        assert len(calls) == 1


# -- 등록은 켜기로만 생긴다 ------------------------------------------------------------------------------------------
@async_test
async def test_only_enabling_with_the_current_gate_creates_a_registration(hermes_home):
    async with world(hermes_home) as w:
        phone, info = w.apple.phone(), await w.info()
        assert len(unb64(info["public_key"])) == 65 and re.fullmatch(r"[0-9a-f]{16}\.[\w-]+", info["gate"])
        assert info["gate"].split(".")[0] == hashlib.sha256(unb64(info["public_key"])).hexdigest()[:16]
        assert await w.presence(phone, True) == NONE and await w.presence(phone, False) == NONE
        assert await w.put({"id": "push_none", "rev": 1, "kinds": KINDS}) == NONE
        assert await w.test("push_none") == {"sent": False, "reason": "unknown"}
        assert await w.delete({"endpoint": phone.endpoint}) == 0
        key, nonce = info["gate"].split(".")
        for gate in ("x", nonce, key, f"{key}.", f"{'0' * 16}.{nonce}", f"{key}.{nonce}x", f"{info['gate']}.x"):
            assert await w.put(phone.body(gate)) == NONE, gate
        w.finish()
        await w.restart()
        assert w.rows() == [] and w.listeners == 0 and w.apple.sent == []
        assert await w.info() == info  # 읽기와 재시작은 gate를 바꾸지 않는다
        device = await w.put(phone.body(info["gate"], ["failed", "approval"]))
        assert device == {"id": device["id"], "kinds": ["failed", "approval"], "rev": 1} and device["id"]
        assert len(w.rows()) == 1


@async_test
async def test_turning_every_phone_off_blocks_enables_that_left_earlier(hermes_home):
    async with world(hermes_home) as w:
        a, b = w.apple.phone("a"), w.apple.phone("b")
        late = [phone.body((await w.info())["gate"]) for phone in (a, b)]
        assert await w.put(late[0]) != NONE
        assert await w.delete({"all": True}) == 1
        assert [await w.put(body) for body in late] == [NONE, NONE]  # 끈 기기의 것도, 다른 기기의 것도

        fresh = b.body((await w.info())["gate"])
        assert await w.delete({"all": True}) == 0  # 지울 줄이 없어도 이미 떠난 요청을 막는다
        await w.restart()
        assert await w.put(fresh) == NONE and w.rows() == []
        w.finish()
        await w.time.advance(120)
        assert w.apple.sent == []
        assert (await w.enable(b))["rev"] == 1  # 대조: 새로 누른 켜기는 된다


@async_test
async def test_turning_off_and_changing_the_gate_happen_together_or_not_at_all(hermes_home, monkeypatch):
    async with world(hermes_home) as w:
        await w.hidden()
        gate = (await w.info())["gate"]

        def broken(size):
            raise RuntimeError

        with monkeypatch.context() as patch:
            patch.setattr(book.secrets, "token_urlsafe", broken)
            assert (await w.env.request("DELETE", "/push/subscription", body={"all": True})).status_code == 500
        assert len(w.rows()) == 1 and (await w.info())["gate"] == gate
        assert await w.delete({"all": True}) == 1 and (await w.info())["gate"] != gate


@async_test
async def test_enabling_the_same_address_again_replaces_the_registration(hermes_home):
    async with world(hermes_home) as w:
        phone = w.apple.phone()
        first = await w.enable(phone)
        await w.put({"id": first["id"], "rev": 1, "kinds": []})
        second = await w.enable(phone, ["failed"])
        assert second["id"] != first["id"] and (second["rev"], second["kinds"]) == (1, ["failed"])
        assert [row["id"] for row in w.rows()] == [second["id"]] and w.listeners == 1
        assert await w.put({"id": first["id"], "rev": 2, "kinds": KINDS}) == NONE


@async_test
async def test_a_late_kind_change_does_not_undo_a_newer_one(hermes_home):
    async with world(hermes_home) as w:
        phone, device = await w.hidden()
        late = {"id": device["id"], "rev": 1, "kinds": KINDS}
        assert await w.put({"id": device["id"], "rev": 1, "kinds": ["approval"]}) == {"id": device["id"], "kinds": ["approval"], "rev": 2}
        assert await w.put({"id": device["id"], "rev": 2, "kinds": []}) == {"id": device["id"], "kinds": [], "rev": 3}
        current = {"id": device["id"], "kinds": [], "rev": 3}
        for rev in (1, 2, 4, 0, -1, 10 ** 30):
            assert await w.put({**late, "rev": rev}) == current
        assert (w.rows()[0]["kinds"], w.rows()[0]["rev"]) == ("[]", 3)
        await w.restart()
        assert await w.put(late) == current and await w.presence(phone, False) == current
        w.finish()
        await w.time.advance(60)
        assert w.apple.sent == []
        await w.put({**current, "kinds": ["completed"]})
        w.finish("msg_2")
        await w.time.advance(60)
        assert len(w.apple.sent) == 1


# -- 앱이 보이는 동안의 보류 -----------------------------------------------------------------------------------------
@async_test
async def test_nothing_is_sent_while_the_app_stays_visible(hermes_home):
    async with world(hermes_home) as w:
        phone = w.apple.phone()
        await w.enable(phone)
        w.finish("msg_1")  # 켠 직후. 아직 보임 알리기가 한 번도 오지 않았다
        await w.time.advance(10)
        await w.presence(phone, True)
        for index in range(4):
            w.finish(f"msg_v{index}")
            await w.time.advance(25)
            await w.presence(phone, True)
        await w.presence(phone, False)
        await w.time.advance(120)
        assert w.apple.sent == []
        w.finish("msg_hidden")  # 대조: 가려진 뒤의 답은 바로 간다
        await w.time.settle()
        assert [sent.payload["id"] for sent in w.apple.sent] == ["completed:msg_hidden"]


@pytest.mark.parametrize("fresh", [True, False], ids=["방금 켬", "보임 소식"])
@async_test
async def test_a_held_notice_goes_when_the_app_hides_or_falls_silent(hermes_home, fresh):
    async with world(hermes_home) as w:
        phone = w.apple.phone()
        await w.enable(phone)
        if not fresh:
            await w.time.advance(300)
            await w.presence(phone, True)
        seen = w.env.clock.now()
        await w.time.advance(5)
        w.finish("msg_1")
        await w.time.advance(34)
        assert w.apple.sent == []
        await w.time.advance(1)
        assert [(sent.at - seen).total_seconds() for sent in w.apple.sent] == [40]

        await w.presence(phone, True)
        w.finish("msg_2")
        await w.time.advance(3)
        assert len(w.apple.sent) == 1
        await w.presence(phone, False)
        assert [sent.payload["id"] for sent in w.apple.sent] == ["completed:msg_1", "completed:msg_2"]


@async_test
async def test_one_phone_in_use_does_not_hold_another(hermes_home):
    async with world(hermes_home) as w:
        a, b = w.apple.phone("a"), w.apple.phone("b")
        for phone in (a, b):
            await w.enable(phone)
        await w.presence(b, False)
        w.finish()
        await w.time.settle()
        assert [sent.phone for sent in w.apple.sent] == [b]
        await w.presence(a, True)
        await w.time.advance(120)
        assert len(w.apple.sent) == 1


# -- 끄기 전에 붙잡힌 알림 --------------------------------------------------------------------------------------------
STAGES = {"보류": 0, "5초 재시도": 1, "30초 재시도": 2}


async def stuck(w: World, stage: str) -> tuple[Phone, dict[str, Any]]:
    """알림 하나를 보류 중이거나 재시도를 기다리는 상태로 만든다."""
    phone = w.apple.phone()
    device = await w.enable(phone)
    if STAGES[stage]:
        await w.presence(phone, False)
        w.apple.replies = [(503, None)] * STAGES[stage]
    w.finish()
    await w.time.advance(5 if STAGES[stage] == 2 else 0)
    assert len(w.apple.sent) == STAGES[stage]
    return phone, device


@pytest.mark.parametrize("stage", STAGES)
@pytest.mark.parametrize("action, more", [("그대로", 1), ("전체 끄기", 0), ("한 대 끄기", 0), ("종류 끄기", 0), ("다시 켜기", 0),
                                          ("다른 종류 끄기", 1), ("재시작", 0)])
@async_test
async def test_a_waiting_notice_is_dropped_once_it_is_turned_off(hermes_home, stage, action, more):
    async with world(hermes_home) as w:
        phone, device = await stuck(w, stage)
        if action == "전체 끄기":
            assert await w.delete({"all": True}) == 1
        elif action == "한 대 끄기":
            assert await w.delete({"endpoint": phone.endpoint}) == 1
        elif action == "종류 끄기":
            await w.put({"id": device["id"], "rev": 1, "kinds": ["approval", "question", "failed"]})
        elif action == "다른 종류 끄기":
            await w.put({"id": device["id"], "rev": 1, "kinds": ["completed"]})
        elif action == "다시 켜기":
            await w.delete({"all": True})
            await w.enable(phone)
        elif action == "재시작":
            await w.restart()
            assert len(w.rows()) == 1
        await w.time.advance(45)
        await w.time.advance(45)
        assert len(w.apple.sent) == STAGES[stage] + more


@pytest.mark.parametrize("stage", STAGES)
@pytest.mark.parametrize("answered", [False, True])
@async_test
async def test_a_request_answered_meanwhile_is_not_sent(hermes_home, stage, answered):
    async with world(hermes_home) as w:
        phone = w.apple.phone()
        await w.enable(phone)
        if STAGES[stage]:
            await w.presence(phone, False)
            w.apple.replies = [(0, None)] * STAGES[stage]
        await w.ask()
        await w.time.advance(5 if STAGES[stage] == 2 else 0)
        assert len(w.apple.sent) == STAGES[stage]
        if answered:
            w.store.run("UPDATE pending SET state = 'resolved'")
        await w.time.advance(90)
        assert len(w.apple.sent) == STAGES[stage] + (0 if answered else 1)


@async_test
async def test_a_request_that_was_allowed_automatically_is_not_sent(hermes_home):
    """주제 허용으로 바로 답한 허락도 `state: pending`인 이벤트로 나온다."""
    async with world(hermes_home) as w:
        await w.hidden()
        await w.ask("pnd_1")
        assert len(w.apple.sent) == 1
        data = {"pending": {**w.env.runtime.views.pending_by_id("pnd_1"), "id": "pnd_2"}}
        w.store.run("INSERT INTO pending(id, kind, project_id, topic_id, delivery_id, profile, payload, state, created_at) "
                    "SELECT 'pnd_2', kind, project_id, topic_id, delivery_id, profile, payload, 'resolved', created_at FROM pending")
        w.env.runtime.bus.emit("approval.requested", data)
        await w.time.advance(90)
        assert len(w.apple.sent) == 1


@async_test
async def test_badge_lookup_failure_keeps_the_notification(hermes_home, monkeypatch):
    from hejo_app import reads

    def unavailable(*args):
        raise RuntimeError("unavailable")

    async with world(hermes_home) as w:
        await w.hidden()
        monkeypatch.setattr(reads, "unread_topics", unavailable)
        w.finish()
        await w.time.settle()
        [sent] = w.apple.sent
        assert sent.payload["kind"] == "completed"
        assert "badge" not in sent.payload


def test_shared_badge_counts():
    from hejo_app.push import _badge_count

    for case in json.loads((Path(__file__).parent / "fixtures/app-badge.json").read_text()):
        unread = [{"topic_id": key} for key in case["unread"]]
        cards = [{"topic_id": key} for key in case.get("cards", [])]
        assert _badge_count(unread, case["pending"], cards) == case["count"], case


@async_test
async def test_badge_ignores_visible_reply_part_until_final_answer(hermes_home):
    from test_head_delegation_views import Rows

    async with world(hermes_home) as w:
        _, device = await w.hidden()
        rows = Rows(w.store)
        project = rows.project()
        topic = rows.topic(project, 1)
        original = rows.message(topic, "user")
        delivery = rows.delivery(original, topic, project, "mira")
        part = rows.message(topic, "agent", profile="mira")
        w.store.run("UPDATE messages SET reply_part_of=? WHERE id=?", (delivery, part))
        rows.message(topic, "user")
        await w.test(device["id"])
        assert w.apple.sent[-1].payload["badge"] == 0
        rows.message(topic, "agent", profile="mira", delivery_id=delivery)
        await w.test(device["id"])
        assert w.apple.sent[-1].payload["badge"] == 1


@async_test
async def test_badge_counts_the_origin_of_delegated_requests(hermes_home):
    from test_head_delegation_views import Rows, _route

    async with world(hermes_home) as w:
        _, device = await w.hidden()
        rows = Rows(w.store)
        project = rows.project()
        origin = rows.topic(project, 1)
        message = rows.message(origin, "user")
        rows.message(origin, "agent", profile="mira")
        for flight, kind in ((2, "approval"), (3, "question")):
            topic = rows.topic(project, flight)
            routed = rows.message(topic, "user", route=_route(origin, message))
            delivery = rows.delivery(routed, topic, project, "mira")
            rows.pending(kind, project, topic, delivery, "mira")
        await w.test(device["id"])
        assert w.apple.sent[-1].payload["badge"] == 1
        w.store.run("UPDATE topics SET archived = 1 WHERE id = ?", (origin,))
        await w.test(device["id"])
        assert w.apple.sent[-1].payload["badge"] == 2


@async_test
async def test_badge_keeps_the_existing_card_topics_until_closed(hermes_home):
    from test_choice_cards import ASK, ask
    from test_dev_link_views import seed_card

    async with world(hermes_home) as w:
        _, device = await w.hidden()
        _, customer = await new_topic(w.env, name="고객 문의")
        _, choice = await new_topic(w.env, name="선택")
        _, decision = await new_topic(w.env, name="개발 결정")
        seed_card(w.env, customer)
        await ask(w.env, choice, ASK)
        w.env.runtime.views.dev_waits = lambda: [decision]
        for topic in (customer, choice):
            await w.env.ok(await w.env.post(f"/topics/{topic}/read", {"seq": 100}))
        assert {item["topic_id"] for item in (await w.env.ok(await w.env.get("/pending")))["card_topics"]} == {customer, choice, decision}
        await w.test(device["id"])
        assert w.apple.sent[-1].payload["badge"] == 3
        await w.time.advance(86400)  # 고르기 카드 만료
        w.store.run("UPDATE topics SET archived = 1 WHERE id = ?", (customer,))
        w.env.runtime.views.dev_waits = lambda: []
        await w.test(device["id"])
        assert w.apple.sent[-1].payload["badge"] == 0


@pytest.mark.parametrize("action", ["승인", "거절", "종결"])
@async_test
async def test_badge_drops_answered_customer_card(hermes_home, action):
    async with world(hermes_home) as w:
        _, device = await w.hidden()
        topic = await connect_customer(w, card_board())
        await w.env.ok(await w.env.post(f"/topics/{topic}/read", {"seq": 100}))
        await w.test(device["id"])
        assert w.apple.sent[-1].payload["badge"] == 1
        w.env.fake.bind_session(CUSTOMER, "mira")
        w.env.fake.script("mira", Complete("처리했습니다."))
        await send(w.env, topic, action, ["mira"])
        await w.env.idle()
        await w.env.ok(await w.env.post(f"/topics/{topic}/read", {"seq": 100}))
        assert (await w.env.ok(await w.env.get("/pending")))["card_topics"] == []
        await w.test(device["id"])
        assert w.apple.sent[-1].payload["badge"] == 0


@async_test
async def test_badge_drops_cancelled_customer_card(hermes_home):
    async with world(hermes_home) as w:
        _, device = await w.hidden()
        topic = await connect_customer(w, card_board())
        await w.env.ok(await w.env.post(f"/topics/{topic}/read", {"seq": 100}))
        await w.test(device["id"])
        assert w.apple.sent[-1].payload["badge"] == 1
        await card_arrives(w, card_board("취소", next_buttons=()))
        await w.env.ok(await w.env.post(f"/topics/{topic}/read", {"seq": 100}))
        assert (await w.env.ok(await w.env.get("/pending")))["card_topics"] == []
        await w.test(device["id"])
        assert w.apple.sent[-1].payload["badge"] == 0


@async_test
async def test_badge_drops_completed_development_decision(hermes_home, tmp_path):
    from test_head_dev_integration import attached, mark_landed, start

    async with world(hermes_home) as w:
        _, device = await w.hidden()
        service, _ = await attached(w.env, tmp_path)
        _, head = await new_topic(w.env, title="개발 결정")
        await start(service, head)
        await w.env.idle()
        w.store.run("UPDATE studio_jobs SET head_view = ? WHERE head_topic_id = ?",
                    (json.dumps({"attention": "start", "stage": "plan", "failed": False}), head))
        # 작업 시작 때 팀장 대화에도 글이 생긴다. 결정 대기만 남도록 모두 읽는다.
        for item in (await w.env.ok(await w.env.get("/unread-topics")))["items"]:
            await w.env.ok(await w.env.post(f"/topics/{item['topic_id']}/read", {"seq": item["seq"]}))
        assert [c["topic_id"] for c in (await w.env.ok(await w.env.get("/pending")))["card_topics"]] == [head]
        await w.test(device["id"])
        assert w.apple.sent[-1].payload["badge"] == 1
        mark_landed(w.env, head)
        assert (await w.env.ok(await w.env.get("/pending")))["card_topics"] == []
        await w.test(device["id"])
        assert w.apple.sent[-1].payload["badge"] == 0


@async_test
async def test_badge_counts_open_requests_of_every_project(hermes_home):
    async with world(hermes_home) as w:
        _, device = await w.hidden()
        await w.ask("pnd_1")
        await w.ask("pnd_2", "question")
        w.store.run("UPDATE pending SET state = 'resolved' WHERE id = 'pnd_1'")
        await w.ask("pnd_3")
        w.finish()
        await w.time.settle()
        await w.test(device["id"])
        assert [sent.payload["badge"] for sent in w.apple.sent] == [1, 2, 2, 2, 2]


# -- 고객 채널의 카드 ------------------------------------------------------------------------------------------------
CUSTOMER = f"instagram_{1:032d}"


async def link_customer(w: World) -> None:
    project = await w.env.ok(await w.env.post("/projects", {"name": "고객 문의", "members": ["mira"], "lead": "mira"}), 201)
    await w.env.ok(await w.env.put(f"/projects/{project['id']}/customer-channel", {"profile": "mira", "sources": ["instagram"]}))
    w.env.customers.add_session("mira", CUSTOMER, cwd=project["workspace_path"], title="고객 A")


async def connect_customer(w: World, board: dict[str, Any], **more: Any) -> str:
    """고객 채널을 잇고 `board`를 가져와 만든 주제의 id."""
    await link_customer(w)
    await card_arrives(w, board, **more)
    return w.store.scalar("SELECT id FROM topics WHERE origin_session_id = ?", (CUSTOMER,))


async def card_arrives(w: World, *boards: dict[str, Any]) -> None:
    for board in boards:
        w.env.customers.add_card("mira", CUSTOMER, board)
    await w.env.runtime.customers.run_once()
    await w.time.settle()


def sent_titles(w: World) -> list[str]:
    return [sent.payload["title"].removeprefix("mira · ") for sent in w.apple.sent]


@pytest.mark.parametrize("written, collected, system, banners", card_cases("CARD_RETURN_CASES"))
@async_test
async def test_customer_card_on_return(hermes_home, written, collected, system, banners):
    async with world(hermes_home) as w:
        phone, _ = await w.hidden()
        await link_customer(w)
        await w.time.advance(written)
        at = w.env.clock.now()
        w.env.customers.add_card("mira", CUSTOMER, card_board("장애", next_buttons=()), ts=at.timestamp())
        elapsed = written
        for second in sorted([collected, 59, 59 + 25]):  # 수집, 복귀, 다음 보임 신호
            await w.time.advance(second - elapsed)
            elapsed = second
            if second == collected:
                await w.env.runtime.customers.run_once()
                await w.time.settle()
            else:
                await w.presence(phone, True)
        await w.time.advance(60)
        [card] = [e.data["message"] for e in w.env.runtime.bus.replay_after(0) if e.type == "message.created"]
        assert card["created_at"] == card["completed_at"] == format_ts(at)
        assert [sent.payload["id"] for sent in w.apple.sent] == [f"card:{card['id']}"] * system
        assert len(w.apple.sent) + banners == 1


@async_test
async def test_an_imported_card_reaches_the_phone_with_the_customer(hermes_home, caplog):
    caplog.set_level(logging.DEBUG)
    example = json.loads((REPO_ROOT / "docs/api-examples/plugin/event-message-created-card.json").read_text(encoding="utf-8"))
    async with world(hermes_home) as w:
        await w.hidden("a")
        await w.hidden("off", ["question", "completed", "failed"])
        topic = await connect_customer(w, example["data"]["message"]["card"])
        card = w.store.scalar("SELECT id FROM messages WHERE topic_id = ?", (topic,))
        [sent] = w.apple.sent  # 허락을 끈 기기에는 가지 않는다
        assert sent.payload == {"v": 1, "id": f"card:{card}", "kind": "approval", "title": "mira · 승인 대기", "body": "고객 A: 배송은 언제 시작되나요?",
                                "topic_id": topic, "badge": 1}
        assert (sent.headers["TTL"], sent.headers["Urgency"]) == ("86400", "high")

        async def leaking(url, headers, body):
            raise RuntimeError("고객 A: 배송은 언제 시작되나요?")

        w.push.post = leaking
        await card_arrives(w, example["data"]["message"]["card"])
    assert "아이폰 알림을 보내지 못했습니다: RuntimeError" in caplog.text
    assert "고객 A" not in caplog.text and "배송은" not in caplog.text


@async_test
async def test_only_the_last_waiting_card_is_sent_but_news_and_trouble_always_are(hermes_home):
    async with world(hermes_home) as w:
        await w.hidden()
        await connect_customer(w, card_board("승인 대기"))
        assert sent_titles(w) == ["승인 대기"]
        await card_arrives(w, card_board("장애", next_buttons=()), card_board("승인 대기"), card_board("소식", next_buttons=()),
                           card_board("확인 필요", next_buttons=("의견", "종결")))
        assert sorted(sent_titles(w)[1:]) == ["소식", "장애", "확인 필요"]
        await card_arrives(w, card_board("승인 대기"), card_board("보냄", next_buttons=()))
        assert len(w.apple.sent) == 4


@pytest.mark.parametrize("label, buttons", [("승인 대기", ("승인", "의견")), ("확인 필요", ("의견", "종결")), ("소식", ()), ("장애", ())])
@pytest.mark.parametrize("meanwhile, drops", [("그대로", False), ("답함", True), ("보관", True), ("글을 지움", True), ("주제를 지움", True)])
@async_test
async def test_a_held_card_is_dropped_once_it_no_longer_waits(hermes_home, caplog, label, buttons, meanwhile, drops):
    async with world(hermes_home) as w:
        phone = w.apple.phone()
        await w.enable(phone)
        topic = await connect_customer(w, card_board(label, next_buttons=buttons))
        assert w.apple.sent == []
        if meanwhile == "답함":
            w.store.run("INSERT INTO messages(id, topic_id, seq, author_kind, text, state, created_at) VALUES ('msg_u', ?, 2, 'user', '승인', 'completed', 't')", (topic,))
        elif meanwhile == "보관":
            w.store.run("UPDATE topics SET archived = 1 WHERE id = ?", (topic,))
        elif meanwhile == "글을 지움":
            w.store.run("DELETE FROM messages WHERE topic_id = ?", (topic,))
        elif meanwhile == "주제를 지움":
            w.store.run("DELETE FROM topics WHERE id = ?", (topic,))
        await w.presence(phone, False)
        assert sent_titles(w) == ([] if drops and buttons else [label])
    assert "아이폰 알림" not in caplog.text


@async_test
async def test_a_card_of_a_topic_deleted_before_it_is_read_does_not_fail(hermes_home, caplog):
    async with world(hermes_home) as w:
        await w.hidden()
        for label, buttons in (("승인 대기", ["승인"]), ("소식", [])):
            message = {"id": f"msg_{label}", "author_kind": "agent", "author_profile": "mira", "delivery_id": None,
                       "card": card_board(label, next_buttons=tuple(buttons))}
            w.env.runtime.bus.emit("message.created", {"topic_id": "topic_gone", "message": message, "deliveries": []})
        await w.time.settle()
        assert [sent.payload["body"] for sent in w.apple.sent] == ["인스타그램 DM · 고객 A"]  # 답을 묻지 않는 소식만 제목 없이 간다
    assert "아이폰 알림" not in caplog.text


# -- 재시도와 정리 --------------------------------------------------------------------------------------------------
@pytest.mark.parametrize("replies, waits, word", [
    ([(503, None), (201, None)], [0, 5], None),
    ([(0, None), (429, None), (201, None)], [0, 5, 35], None),
    ([(500, None), (0, None), (503, None)], [0, 5, 35], "unreachable"),
    ([(429, "7"), (503, "60"), (201, None)], [0, 7, 67], None),
    ([(503, "0"), (201, None)], [0, 0], None),
    ([(503, "61"), (503, "Wed, 21 Oct 2026 07:28:00 GMT"), (201, None)], [0, 5, 35], None),
    ([(503, "-1"), (503, "1.5"), (201, None)], [0, 5, 35], None),
    ([(400, None)], [0], "rejected"), ([(403, "3")], [0], "rejected"), ([(413, None)], [0], "rejected"), ([(302, None)], [0], "rejected"),
])
@async_test
async def test_retry_schedule(hermes_home, replies, waits, word):
    async with world(hermes_home) as w:
        await w.hidden()
        start, w.apple.replies = w.env.clock.now(), list(replies)
        w.finish()
        await w.time.advance(300)
        assert [(sent.at - start).total_seconds() for sent in w.apple.sent] == waits
        assert len({sent.payload["id"] for sent in w.apple.sent}) == 1
        row = w.rows()[0]
        assert row["last_error"] == word and (row["last_ok_at"] is None) == (word is not None)
        w.finish("msg_2")
        await w.time.advance(1)
        assert w.rows()[0]["last_error"] is None and w.rows()[0]["last_ok_at"]


@async_test
async def test_a_retry_waits_again_when_the_app_becomes_visible(hermes_home):
    async with world(hermes_home) as w:
        phone, _ = await w.hidden()
        w.apple.replies = [(503, None)]
        w.finish()
        await w.time.advance(2)
        await w.presence(phone, True)
        await w.time.advance(20)
        await w.presence(phone, True)
        await w.presence(phone, False)
        await w.time.advance(120)
        assert len(w.apple.sent) == 1


@pytest.mark.parametrize("status", [404, 410])
@async_test
async def test_a_phone_apple_no_longer_knows_is_removed(hermes_home, status):
    async with world(hermes_home) as w:
        a, _ = await w.hidden("a")
        b, _ = await w.hidden("b")
        w.apple.replies = [(status, None)]
        w.finish()
        await w.time.advance(120)
        assert [sent.phone for sent in w.apple.sent] == [a, b]
        assert [row["endpoint"] for row in w.rows()] == [b.endpoint] and w.listeners == 1
        assert await w.presence(a, True) == NONE
        w.apple.replies = [(status, None)]
        w.finish("msg_2")
        await w.time.advance(120)
        assert w.rows() == [] and w.listeners == 0


@pytest.mark.parametrize("statuses, stays", [
    ([403, 400], False), ([403, 201, 403], True), ([403, 503, 403], True), ([403, 503, 403, 403], False), ([503, 503, 503], True),
])
@async_test
async def test_a_phone_refused_twice_in_a_row_is_removed(hermes_home, statuses, stays):
    async with world(hermes_home) as w:
        refused, _ = await w.hidden("refused")
        for number, status in enumerate(statuses):
            w.apple.replies = [(status, None)] * (3 if status == 503 else 1)  # 닿지 못하면 두 번 더 보낸다
            w.finish(f"msg_{number}")
            await w.time.advance(120)
        assert len(w.rows()) == w.listeners == int(stays)
        assert (await w.presence(refused, True) == NONE) is not stays  # 앱은 이 답을 보고 꺼졌다고 알린다


@async_test
async def test_a_refused_phone_is_counted_alone_and_across_a_restart(hermes_home):
    async with world(hermes_home) as w:
        _, device = await w.hidden("a")
        other, _ = await w.hidden("b")
        for _ in range(2):
            w.apple.replies = [(403, None)]
            assert await w.test(device["id"]) == {"sent": False, "reason": "rejected"}
            await w.restart()
        assert [row["endpoint"] for row in w.rows()] == [other.endpoint]
        assert await w.test(device["id"]) == {"sent": False, "reason": "unknown"}


@async_test
async def test_a_late_gone_answer_keeps_the_registration_enabled_meanwhile(hermes_home):
    async with world(hermes_home) as w:
        phone, _ = await w.hidden()
        w.apple.gate, w.apple.replies = asyncio.Event(), [(410, None)]
        w.finish()
        await w.time.settle()
        assert len(w.apple.sent) == 1
        again = await w.enable(phone)
        w.apple.gate.set()
        await w.time.settle()
        assert [row["id"] for row in w.rows()] == [again["id"]] and w.listeners == 1


@async_test
async def test_a_phone_not_opened_for_ninety_days_is_removed(hermes_home):
    async with world(hermes_home) as w:
        old, device = await w.hidden("old")
        used, _ = await w.hidden("used")
        w.env.clock.advance(89 * 86400)
        await w.presence(used, False)
        w.finish("msg_1")
        await w.time.settle()
        assert [sent.phone for sent in w.apple.sent] == [old, used]
        w.env.clock.advance(86400)
        assert await w.put({"id": device["id"], "rev": 1, "kinds": KINDS}) == NONE
        assert await w.presence(old, True) == NONE  # 다시 열어도 되살아나지 않는다
        assert [row["endpoint"] for row in w.rows()] == [used.endpoint]
        w.env.clock.advance(90 * 86400)
        w.finish("msg_2")
        await w.time.settle()
        assert len(w.apple.sent) == 2 and w.rows() == []
        await w.restart()
        assert w.listeners == 0


@async_test
async def test_the_eleventh_phone_replaces_the_one_unopened_for_longest(hermes_home):
    async with world(hermes_home) as w:
        phones = [w.apple.phone(str(index)) for index in range(11)]
        for phone in phones[:10]:
            await w.enable(phone)
            w.env.clock.advance(1)
        await w.presence(phones[0], False)
        w.env.clock.advance(-3600)  # 시계가 뒤로 가도 방금 켠 것은 남는다
        await w.enable(phones[10])
        kept = {row["endpoint"] for row in w.rows()}
        assert kept == {phone.endpoint for phone in phones} - {phones[1].endpoint}


# -- 이벤트 구독 ---------------------------------------------------------------------------------------------------
@async_test
async def test_events_are_followed_only_while_a_phone_is_registered(hermes_home):
    async with world(hermes_home) as w:
        assert w.listeners == 0
        a, b = w.apple.phone("a"), w.apple.phone("b")
        await w.enable(a)
        assert w.listeners == 1
        await w.enable(b)
        for _ in range(3):
            w.push.start()
        assert w.listeners == 1
        await w.restart()
        assert w.listeners == 1
        assert await w.delete({"endpoint": a.endpoint}) == 1 and w.listeners == 1
        assert await w.delete({"endpoint": b.endpoint}) == 1 and w.listeners == 0
        await w.enable(a)
        assert await w.delete({"all": True}) == 1 and w.listeners == 0
        await w.enable(a)
        await w.push.close()
        assert w.listeners == 0
        w.push.start()
        assert w.listeners == 0


@async_test
async def test_runtime_starts_on_the_first_request_and_closes_before_the_store(hermes_home):
    async with make_env(hermes_home) as env:  # `auto_poll`이 꺼진 환경(고객 채널 주기 작업 없음)
        phone = Phone()
        gate = (await env.ok(await env.get("/push")))["gate"]
        await env.ok(await env.put("/push/subscription", phone.body(gate)))
        assert env.runtime.bus.subscriber_count == 1
        await env.runtime.shutdown()
        assert env.runtime.bus.subscriber_count == 0

        again = build_runtime(hermes_home, env.fake, env.fake, clock=env.clock)
        try:
            assert again.bus.subscriber_count == 0
            for _ in range(3):
                again.ensure_background()
            assert again.bus.subscriber_count == 1 and not again.auto_poll
        finally:
            await again.shutdown()
        assert again.bus.subscriber_count == 0


def test_starting_outside_the_event_loop_does_nothing(hermes_home):
    fake = FakeHermes.with_team()
    runtime = build_runtime(hermes_home, fake, fake, clock=TestClock())
    runtime.ensure_background()
    assert runtime.bus.subscriber_count == 0 and not (hermes_home / "hejo_app" / "push_vapid.pem").exists()
    runtime.store.close()


# -- 시험 알림 ------------------------------------------------------------------------------------------------------
@async_test
async def test_the_trial_goes_at_once_even_if_visible_or_switched_off(hermes_home):
    async with world(hermes_home) as w:
        phone = w.apple.phone()
        device = await w.enable(phone)
        await w.presence(phone, True)
        await w.put({"id": device["id"], "rev": 1, "kinds": []})
        assert await w.test(device["id"]) == {"sent": True, "reason": None}
        payload = w.apple.sent[0].payload
        assert re.fullmatch(r"test:[0-9a-f]+", payload.pop("id"))
        assert payload == {"v": 1, "kind": "test", "title": "HEJO · 시험 알림", "body": "알림이 켜져 있어요", "topic_id": None, "badge": 0}
        assert await w.test(device["id"]) == {"sent": True, "reason": None}
        assert w.apple.sent[0].payload != w.apple.sent[1].payload  # 매번 다른 id


@pytest.mark.parametrize("status, reason, rows", [(0, "unreachable", 1), (429, "unreachable", 1), (503, "unreachable", 1),
                                                  (400, "rejected", 1), (403, "rejected", 1), (410, "unknown", 0)])
@async_test
async def test_a_failed_trial_is_reported_and_not_repeated(hermes_home, status, reason, rows):
    async with world(hermes_home) as w:
        _, device = await w.hidden()
        w.apple.replies = [(status, "1")]
        assert await w.test(device["id"]) == {"sent": False, "reason": reason}
        await w.time.advance(120)
        assert len(w.apple.sent) == 1 and len(w.rows()) == rows


# -- 서명 열쇠 ------------------------------------------------------------------------------------------------------
@async_test
async def test_key_file_is_private_and_survives_a_restart(hermes_home):
    old = os.umask(0)
    try:
        async with world(hermes_home) as w:
            assert not w.key_file.exists()  # 처음 필요할 때 만든다
            info = await w.info()
            assert w.key_file.stat().st_mode & 0o7777 == 0o600
            content = w.key_file.read_bytes()
            await w.hidden()
            await w.restart()
            assert await w.info() == info and w.key_file.read_bytes() == content and len(w.rows()) == 1
            assert w.rows()[0]["key_id"] == info["gate"].split(".")[0]
            w.finish()
            await w.time.settle()
            assert len(w.apple.sent) == 1
            verify_token(w.apple.sent[0].headers["Authorization"], info["public_key"])
    finally:
        os.umask(old)


@async_test
async def test_a_replaced_key_turns_every_phone_off_until_it_is_enabled_again(hermes_home):
    async with world(hermes_home) as w:
        phone, device = await w.hidden()
        before, late = await w.info(), phone.body((await w.info())["gate"])
        await w.restart(new_key=True)
        assert w.rows() == [] and w.listeners == 0
        after = await w.info()
        assert after["public_key"] != before["public_key"] and after["gate"] != before["gate"]
        assert after["gate"].split(".")[1] == before["gate"].split(".")[1]  # 무작위 값은 그대로여도 늦은 켜기를 막는다
        assert await w.put(late) == NONE
        assert await w.presence(phone, True) == NONE
        assert await w.put({"id": device["id"], "rev": 1, "kinds": KINDS}) == NONE
        w.finish()
        await w.time.advance(120)
        assert w.apple.sent == [] and w.rows() == []
        assert (await w.enable(phone))["rev"] == 1


@async_test
async def test_off_then_replaced_key_stays_off(hermes_home):
    async with world(hermes_home) as w:
        phone, _ = await w.hidden()
        late = phone.body((await w.info())["gate"])
        await w.delete({"all": True})
        await w.restart(new_key=True)
        assert await w.put(late) == NONE and await w.presence(phone, True) == NONE
        assert w.rows() == [] and w.listeners == 0


def pem(key: Any) -> bytes:
    return key.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8, serialization.NoEncryption())


def spoil(path: Path, how: str) -> None:
    good, aside = path.read_bytes(), path.with_name("aside.pem")
    if how in ("0644", "0640", "0700", "0400"):
        path.chmod(int(how, 8))
    elif how == "바로가기":
        path.rename(aside)
        path.symlink_to(aside)
    elif how == "끊어진 바로가기":
        path.unlink()
        path.symlink_to(aside)
    elif how == "이름 둘":
        os.link(path, aside)
    elif how == "폴더":
        path.unlink()
        path.mkdir(mode=0o600)
    else:
        path.write_bytes({"빈 파일": b"", "깨진 글": good[:60], "다른 곡선": pem(ec.generate_private_key(ec.SECP384R1()))}[how])


@pytest.mark.parametrize("how", ["0644", "0640", "0700", "0400", "바로가기", "끊어진 바로가기", "이름 둘", "폴더", "빈 파일", "깨진 글", "다른 곡선"])
@async_test
async def test_a_wrong_key_file_stops_push_but_can_still_be_turned_off(hermes_home, how):
    async with world(hermes_home) as w:
        a, device = await w.hidden("a")
        b, _ = await w.hidden("b")
        gate = (await w.info())["gate"]
        await w.push.close()
        spoil(w.key_file, how)
        state = (w.key_file.lstat().st_mode, w.key_file.lstat().st_ino, w.key_file.lstat().st_mtime_ns)
        await w.restart()

        assert await w.info() == {"public_key": None, "gate": None}
        assert await w.put(w.apple.phone("new").body(gate)) == NONE and len(w.rows()) == 2  # 등록은 지우지도 만들지도 않는다
        w.finish()
        await w.time.advance(120)
        assert await w.test(device["id"]) == {"sent": False, "reason": "unreachable"}
        assert w.apple.sent == [] and w.listeners == 0

        w.env.clock.advance(60)
        assert await w.presence(a, True) == device and w.rows()[0]["seen_at"] == format_ts(w.env.clock.now())
        assert await w.delete({"endpoint": a.endpoint}) == 1
        assert await w.delete({"all": True}) == 1 and w.rows() == []
        assert (w.key_file.lstat().st_mode, w.key_file.lstat().st_ino, w.key_file.lstat().st_mtime_ns) == state
        assert await w.presence(b, True) == NONE


@async_test
async def test_push_resumes_when_the_key_file_is_repaired(hermes_home):
    async with world(hermes_home) as w:
        await w.hidden()
        info = await w.info()
        w.key_file.chmod(0o644)
        assert await w.info() == info  # 실행 중에는 처음 읽은 열쇠를 계속 쓴다
        await w.restart()
        assert w.listeners == 0
        w.key_file.chmod(0o600)
        assert await w.info() == info and w.listeners == 1 and len(w.rows()) == 1


def test_a_failed_key_write_leaves_no_broken_file(tmp_path, monkeypatch):
    path = tmp_path / "push_vapid.pem"

    def full(fd):
        raise OSError(28, "No space left on device")

    with monkeypatch.context() as patch:
        patch.setattr(crypto.os, "fsync", full)
        with pytest.raises(OSError):
            crypto.open_key(path)
    assert not path.exists()
    assert crypto.open_key(path).public == crypto.open_key(path).public


@pytest.mark.parametrize("library, module", [("httpx", "sender"), ("cryptography.hazmat.primitives.asymmetric", "crypto")])
@async_test
async def test_a_missing_library_only_stops_push(hermes_home, monkeypatch, library, module):
    async with world(hermes_home) as w:
        phone, device = await w.hidden()
        monkeypatch.setitem(sys.modules, library, None)
        monkeypatch.delitem(sys.modules, f"hejo_app.push.{module}")
        monkeypatch.delattr(push_mod, module)
        await w.restart()
        assert await w.info() == {"public_key": None, "gate": None}
        assert (await w.env.get("/projects")).status_code == 200
        assert await w.presence(phone, False) == device
        w.finish()
        await w.time.advance(60)
        assert w.apple.sent == [] and w.listeners == 0
        assert await w.delete({"all": True}) == 1


# -- 요청 검사 ------------------------------------------------------------------------------------------------------
GOOD_ENDPOINTS = ["https://web.push.apple.com/QGx-_.~abc", "https://api.sandbox.push.apple.com/3/device/a%20b?x=1&y=2",
                  "https://web.push.apple.com:443/a"]
BAD_ENDPOINTS = [
    "http://web.push.apple.com/a", "HTTPS://web.push.apple.com/a", "https://WEB.push.apple.com/a", "https://web.push.apple.COM/a",
    "https://web.push.apple.com:8443/a", "https://web.push.apple.com:80/a", "https://web.push.apple.com:/a", "https://web.push.apple.com:0443/a",
    "https://push.apple.com/a", "https://.push.apple.com/a", "https://webpush.apple.com/a", "https://web.push.apple.com./a",
    "https://web..push.apple.com/a", "https://-web.push.apple.com/a", "https://web_1.push.apple.com/a",
    "https://web.push.apple.com.example.com/a", "https://example.com/web.push.apple.com/a", "https://example.com#.push.apple.com/a",
    "https://example.com?.push.apple.com/a", "https://example.com\\.push.apple.com/a", "https://evilpush.apple.com/a",
    "https://user\x40web.push.apple.com/a", "https://user:pw\x40web.push.apple.com/a", "https://web.push.apple.com\x40example.com/a",
    "https://web.push.apple.com", "https://web.push.apple.com/", "https://web.push.apple.com/a#b", "https://web.push.apple.com/a b",
    "https://web.push.apple.com/a\n", " https://web.push.apple.com/a", "https://web.push.apple.com/\\a", "https://web.push.apple.com/한글",
    "https://ｗeb.push.apple.com/a", "https:///web.push.apple.com/a", "//web.push.apple.com/a", "https://127.0.0.1/a", "https://[::1]/a",
    "https://web.push.apple.com/" + "a" * 2048, "", None, 1, ["https://web.push.apple.com/a"],
]


@async_test
async def test_only_apple_push_addresses_are_accepted(hermes_home):
    async with world(hermes_home) as w:
        body = Phone().body((await w.info())["gate"])
        for endpoint in GOOD_ENDPOINTS:
            assert (await w.put({**body, "endpoint": endpoint}))["id"], endpoint
        rows = w.rows()
        assert [row["endpoint"] for row in rows] == GOOD_ENDPOINTS
        for endpoint in BAD_ENDPOINTS:
            for method, path, value in (("PUT", "/push/subscription", {**body, "endpoint": endpoint}),
                                        ("DELETE", "/push/subscription", {"endpoint": endpoint}),
                                        ("POST", "/push/presence", {"endpoint": endpoint, "visible": True})):
                response = await w.env.request(method, path, body=value)
                error = response.json()["error"]
                assert (response.status_code, error["code"], error["details"]) == (400, "invalid_request", {"field": "endpoint"}), endpoint
                assert not isinstance(endpoint, str) or not endpoint or endpoint not in response.text
        assert w.rows() == rows


@async_test
async def test_unknown_keys_and_wrong_types_are_rejected(hermes_home):
    async with world(hermes_home) as w:
        phone, device = await w.hidden()
        enable = Phone("new").body((await w.info())["gate"])
        change = {"id": device["id"], "rev": 1, "kinds": []}
        seen = {"endpoint": phone.endpoint, "visible": True}
        off_curve = b64(b"\x04" + b"\x01" * 64)
        cases = [("PUT", "/push/subscription", body, field) for body, field in [
            ([], None), ({}, None), ({**enable, "x": 1}, None), ({**change, "gate": "x"}, None), ({**change, "x": 1}, None),
            ({key: value for key, value in enable.items() if key != "gate"}, None), ({"id": device["id"], "kinds": []}, None),
            ({**enable, "gate": None}, "gate"), ({**enable, "kinds": []}, "kinds"), ({**enable, "kinds": ["completed", "test"]}, "kinds"),
            ({**enable, "kinds": ["failed", "failed"]}, "kinds"), ({**enable, "kinds": "completed"}, "kinds"), ({**enable, "kinds": [["failed"]]}, "kinds"),
            ({**enable, "p256dh": "a"}, "p256dh"), ({**enable, "p256dh": enable["p256dh"][:-4]}, "p256dh"), ({**enable, "p256dh": off_curve}, "p256dh"),
            ({**enable, "p256dh": "+/" + enable["p256dh"][2:]}, "p256dh"), ({**enable, "auth": b64(b"x" * 15)}, "auth"), ({**enable, "auth": 1}, "auth"),
            ({**change, "rev": "1"}, "rev"), ({**change, "rev": True}, "rev"), ({**change, "rev": 1.0}, "rev"), ({**change, "id": 1}, "id"),
            ({**change, "id": "\ud800"}, "id"), ({**change, "kinds": None}, "kinds"),
        ]]
        cases += [("DELETE", "/push/subscription", body, field) for body, field in [
            ({}, None), ({"all": False}, "all"), ({"all": 1}, "all"), ({"all": True, "endpoint": phone.endpoint}, None), ("all", None)]]
        cases += [("POST", "/push/presence", body, field) for body, field in [
            ({"endpoint": phone.endpoint}, None), ({**seen, "visible": 1}, "visible"), ({**seen, "x": 1}, None)]]
        cases += [("POST", "/push/test", body, field) for body, field in [
            ({}, None), ({"id": None}, "id"), ({"id": device["id"], "x": 1}, None), ({"endpoint": phone.endpoint}, None)]]
        before = (w.rows(), await w.info())
        for method, path, body, field in cases:
            response = await w.env.client.request(method, MOUNT_PREFIX + path, content=json.dumps(body))  # 짝 없는 대리 문자도 보낸다
            error = response.json()["error"]
            assert (response.status_code, error["code"], error.get("details")) == (
                400, "invalid_request", {"field": field} if field else None), (method, path, body)
        for method, path in (("PUT", "/push/subscription"), ("DELETE", "/push/subscription"), ("POST", "/push/presence"), ("POST", "/push/test")):
            assert (await w.env.request(method, path)).status_code == 400
        assert (w.rows(), await w.info()) == before and w.apple.sent == []


# -- 비밀이 남지 않는다 -----------------------------------------------------------------------------------------------
@async_test
async def test_addresses_keys_and_bodies_never_reach_logs_events_or_answers(hermes_home, caplog):
    caplog.set_level(logging.DEBUG)
    answers: list[str] = []
    async with world(hermes_home) as w:
        original = w.env.client.request

        async def request(*args, **kwargs):
            response = await original(*args, **kwargs)
            answers.append(response.text + str(response.headers))
            assert response.headers["cache-control"] == "no-store"
            return response

        w.env.client.request = request
        phone, device = await w.hidden()
        await w.test(device["id"])
        w.apple.replies = [(503, None), (400, None)]
        w.finish("msg_1")
        await w.time.advance(60)

        async def leaking(url, headers, body):
            raise RuntimeError(f"{url} {headers} {body!r}")

        w.push.post = leaking
        w.finish("msg_2")
        await w.time.advance(60)
        assert (await w.env.post("/push/test", {"id": device["id"]})).status_code == 500
        await w.env.put("/push/subscription", {**phone.body("x"), "extra": phone.endpoint})
        w.store.run("ALTER TABLE push_subscriptions RENAME TO broken")
        assert (await w.env.post("/push/presence", {"endpoint": phone.endpoint, "visible": True})).status_code == 503
        w.store.run("ALTER TABLE broken RENAME TO push_subscriptions")
        events = "".join(row["data"] for row in w.store.all("SELECT data FROM events"))
        key = w.key_file.read_text().splitlines()[1]
        errors = {row["last_error"] for row in w.rows()}
    assert errors == {"rejected"}
    assert "아이폰 알림을 보내지 못했습니다: RuntimeError" in caplog.text  # 대조: 기록은 되고 있다
    secret = [phone.endpoint, phone.endpoint.rsplit("/", 1)[1], b64(phone.point), b64(phone.auth), key, "vapid t=", "HEJO · 시험 알림",
              "mira · 답이 끝났어요"]
    for text in (caplog.text, events, "".join(answers)):
        assert [value for value in secret if value in text] == []


@asynccontextmanager
async def local_server(reply: bytes | None) -> AsyncIterator[tuple[str, list[bytes]]]:
    """받은 요청을 적고 정한 답을 주는 루프백 서버. `reply`가 없으면 답하지 않는다."""
    received: list[bytes] = []

    async def serve(reader, writer):
        try:
            head = await reader.readuntil(b"\r\n\r\n")
            length = int(re.search(rb"content-length: (\d+)", head, re.I).group(1))
            received.append(head + await reader.readexactly(length))
            if reply is None:
                await reader.read()
            else:
                writer.write(reply)
                await writer.drain()
        finally:
            writer.close()

    server = await asyncio.start_server(serve, "127.0.0.1", 0)
    try:
        yield f"http://127.0.0.1:{server.sockets[0].getsockname()[1]}", received
    finally:
        server.close()


@async_test
async def test_sender_ignores_redirects_and_proxies_and_logs_no_address(caplog, monkeypatch):
    caplog.set_level(logging.DEBUG)
    for name in ("HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "http_proxy", "https_proxy", "all_proxy"):
        monkeypatch.setenv(name, "http://127.0.0.1:9")  # 쓰면 연결에 실패한다
    monkeypatch.delenv("NO_PROXY", raising=False)
    monkeypatch.delenv("no_proxy", raising=False)
    moved = b"HTTP/1.1 302 Found\r\nLocation: /elsewhere-secret\r\nRetry-After: 7\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
    async with local_server(moved) as (base, received):
        it = sender.Sender()
        assert await it.post(f"{base}/device-secret", {"TTL": "5", "Authorization": "header-secret"}, b"\x00\xffbody") == (302, "7")
        assert len(received) == 1 and received[0].startswith(b"POST /device-secret HTTP/1.1\r\n") and received[0].endswith(b"\r\n\r\n\x00\xffbody")
        assert b"ttl: 5\r\n" in received[0].lower()
        await it.close()
        assert "secret" not in caplog.text
        async with httpx.AsyncClient(trust_env=False) as client:  # 대조: 다른 곳의 `httpx` 기록은 막지 않는다
            await client.post(f"{base}/other", content=b"x")
        assert f"{base}/other" in caplog.text


@async_test
async def test_sender_reports_failures_as_zero(monkeypatch):
    async with local_server(None) as (base, received):
        it = sender.Sender()
        monkeypatch.setattr(sender, "TIMEOUT_SECONDS", 0.1)
        assert await it.post(f"{base}/a", {}, b"x") == (0, None)
        assert len(received) == 1
    assert await it.post(f"{base}/a", {}, b"x") == (0, None)
    assert await it.post("https://[broken/a", {}, b"x") == (0, None)
    await it.close()


# -- 저장 -----------------------------------------------------------------------------------------------------------
def test_table_is_added_without_a_new_schema_version(tmp_path):
    path = tmp_path / "hejo.db"
    store = Store(path, TestClock())
    store.run("DROP TABLE push_subscriptions")  # 이 표가 없던 버전의 DB
    epoch = store.epoch
    store.close()
    store = Store(path, TestClock())
    columns = {row["name"]: (row["type"], row["notnull"], row["dflt_value"], row["pk"]) for row in store.all("PRAGMA table_info(push_subscriptions)")}
    assert columns == {
        "id": ("TEXT", 0, None, 1), "endpoint": ("TEXT", 1, None, 0), "p256dh": ("TEXT", 1, None, 0), "auth": ("TEXT", 1, None, 0),
        "key_id": ("TEXT", 1, None, 0), "kinds": ("TEXT", 1, None, 0), "rev": ("INTEGER", 1, "1", 0), "created_at": ("TEXT", 1, None, 0),
        "seen_at": ("TEXT", 1, None, 0), "last_ok_at": ("TEXT", 0, None, 0), "last_error": ("TEXT", 0, None, 0)}
    assert store.schema_version == 4 and store.epoch == epoch
    store.run("INSERT INTO push_subscriptions(id, endpoint, p256dh, auth, key_id, kinds, created_at, seen_at) VALUES ('i','e','p','a','k','[]','t','t')")
    store.close()
    store = Store(path, TestClock())
    assert store.scalar("SELECT COUNT(*) FROM push_subscriptions") == 1  # 다시 열어도 등록은 그대로다
    store.close()


def test_a_registration_is_not_printable():
    device = book.Device("id", "https://web.push.apple.com/secret", "point-secret", "auth-secret", ("failed",), 1)
    assert "secret" not in repr(device) + str(device)
