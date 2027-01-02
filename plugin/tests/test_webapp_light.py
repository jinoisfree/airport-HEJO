"""웹앱 라이트 모드의 새 기능 시험(수준 2): 실제 플러그인 라우터 + 가짜 직원 + 시험 전용 Chromium.

목록의 원본은 `docs/changes/dcb88176-99e0-4743-8dfe-ad50219070de/contracts.md` 4절이다. 실행 조건은 test_webapp_browser.py와 같다.
시험마다 서버와 브라우저 컨텍스트를 새로 만들므로 순서에 기대지 않고, 나눠서 동시에 돌려도 된다.

"일어나지 않음"은 두 가지로만 확인한다. 정한 시간(`ABSENT`) 뒤에 세거나, 같은 일을 다시 일으킬 신호가 지나간 것을 본 뒤에 센다.
같은 시간 안에 일어나는 대조군은 `test_ac16_hidden_phone_gets_each_kind_once`와 `test_ac2_self_test_*`에 있다.
"""

from __future__ import annotations

import asyncio
import base64
import contextlib
import hashlib
import io
import json
import os
import re
import struct
import time
import zlib
from contextlib import asynccontextmanager
from dataclasses import dataclass, field
from pathlib import Path
from types import SimpleNamespace
from typing import Any, AsyncIterator, Awaitable, Callable

import pytest
from PIL import Image

from fake_customers import card_board
from fake_hermes import Approval, Complete, Delta, Gate, Interim, Question, ToolEnd, ToolStart, Wait, example
from harness import PasskeyDevice, async_test, new_topic, send, sha, wait_for
from hejo_app import runtime as rt_mod
from hejo_app.head import browser_cdp, mac_capture
from hejo_app.head.mac_motion import Motion
from hejo_app.head.types import ShipTurn
from hejo_app.runner import AppliedItem, ModelOption, ModelRef
from hejo_app.topic_groups import assign_titled
from studio.test_development_lead import Native, built, git, landed, origin, push_plugin
from studio.test_device_consent import admin, install  # noqa: F401 (admin은 fixture)
from test_head_dev_integration import attached
from test_secure_input_browser import _executable
from webapp_cdp import HEIGHT, SAFE_AREA, WIDTH, Page, css, launch, open_page
from webapp_server import APP_PATH, HEAD, OTHER, OWNER, User, WebappServer, World, assign_head, build_world, over_https, webapp_server

API = "/api/plugins/hejo_app"
PUSH = API + "/push/subscription"
PRESENCE = API + "/push/presence"
INPUT, SEND, STOP, TEXT = css("composer-input"), css("composer-send"), css("composer-stop"), css("message-text")
LOGIN, SHEET, TOAST = css("login-form"), css("sheet"), css("toast")
CHIP, BAR, PILL = css("attach-item"), css("voice-bar"), css("voice-topic")
DRAWER, PLUS = css("drawer"), ".composer-plus-list"
OPENED = ".drawer[data-open] " + DRAWER   # 닫히는 움직임이 남은 서랍은 빼고, 열린 것만
ASK, ANSWER = "오늘 일정을 알려 줘", "오늘은 회의가 두 개예요."
WEEK_ANSWER = "이번 주 할 일을 정리했어요."   # build_world가 만든 답
BUSY = {"error": {"code": "hermes_unavailable", "message": "시험용 장애", "details": {}}}

ABSENT = 3.0   # 숨은 기기의 알림은 이 안에 온다(대조군). 오지 않아야 할 것도 이만큼 기다린 뒤에 센다
SETTLE = 0.5   # 두 번 보내는 버튼은 이 안에 두 번째 요청이 온다


# -- 무대 ---------------------------------------------------------------------------------------------------------
@pytest.fixture(scope="module")
def browser(tmp_path_factory):
    with launch(_executable(), tmp_path_factory.mktemp("browser")) as endpoint:
        yield endpoint


@pytest.fixture(autouse=True)
def mac_screen(monkeypatch):
    """서버 맥의 화면 대역. 이 컴퓨터에 도우미가 있어도 부르지 않고 합성 그림만 준다."""
    picture = io.BytesIO()
    Image.new("RGB", (640, 400), "#254478").save(picture, "JPEG")
    screen = SimpleNamespace(installed=True, sensitive=False, frame=base64.b64encode(picture.getvalue()).decode())

    async def capture(_location):
        return dict(frame=screen.frame, pointer={"x": 0.5, "y": 0.5}, sensitive=screen.sensitive, blocked=False)

    monkeypatch.setattr(mac_capture, "capture", capture)
    monkeypatch.setattr(mac_capture, "installed", lambda: screen.installed)
    monkeypatch.setattr(mac_capture, "sensitive", lambda: screen.sensitive)
    monkeypatch.setattr(browser_cdp, "cdp_url_for", lambda _: None)
    return screen


@dataclass
class Stage:
    server: WebappServer
    world: World     # 다른 프로젝트 '랜딩 페이지'(mira 담당, atlas)
    project: str     # 관제실
    topic: str       # 관제실의 '오늘 할 일'. 로그인하면 저절로 열린다
    page: Page = None  # type: ignore[assignment]  # 서버를 준비하는 동안에는 없다

    @property
    def env(self) -> Any:
        return self.server.env

    @property
    def fake(self) -> Any:
        return self.server.fake

    def sent(self, method: str, path: str) -> list[Any]:
        return self.server.sent(method, API + path)

    async def only(self, method: str, path: str, *wanted: dict[str, Any] | None) -> list[Any]:
        """그 요청이 정확히 `wanted`의 수만큼 갔고 적은 항목의 값이 같다. None은 본문을 보지 않는다."""
        await wait_for(lambda: len(self.sent(method, path)) >= len(wanted), 10)
        await asyncio.sleep(SETTLE)
        bodies = self.sent(method, path)
        assert len(bodies) == len(wanted), f"{method} {path}: {bodies}"
        for body, want in zip(bodies, wanted, strict=True):
            assert want is None or {key: (body or {}).get(key) for key in want} == want
        return bodies

    def rows(self, sql: str, *params: Any) -> list[dict[str, Any]]:
        return [dict(row) for row in self.server.store.all(sql, params)]

    def files(self, *items: tuple[str, bytes]) -> list[str]:
        folder = self.env.home.with_name(self.env.home.name + "-files")
        folder.mkdir(exist_ok=True)
        for name, data in items:
            (folder / name).write_bytes(data)
        return [str(folder / name) for name, _ in items]


def _name() -> str:
    return re.sub(r"[^\w-]+", "-", os.environ.get("PYTEST_CURRENT_TEST", "test").split("::")[-1].split(" ")[0])


@asynccontextmanager
async def phone(browser: str, server: WebappServer, *, user: User | None = OWNER, push: str | None = None,
                permission: str = "default", voice: bool = False, width: int = WIDTH, https: bool = False) -> AsyncIterator[Page]:
    """새 아이폰 하나. `push`는 'ready'(홈 화면 앱, 알림은 꺼짐)나 'on'(켬). `https`는 passkey를 쓸 수 있는 주소로 연다."""
    async with over_https(server) if https else contextlib.nullcontext(server.origin) as origin, open_page(browser, origin) as page:
        try:
            if width != WIDTH:
                await page.call("Emulation.setDeviceMetricsOverride",
                                {"width": width, "height": HEIGHT, "deviceScaleFactor": 3, "mobile": True})
            if push:
                await page.home_screen(server.apple.subscription(), permission=permission)
            if voice:
                await page.fake_voice()
                await page.call("Page.addScriptToEvaluateOnNewDocument", {"source": VOICE_SPY})
            if https:
                await page.face_id()
            await page.goto(origin + APP_PATH)
            if user:
                await sign_in(page, user)
                await live(page)
            if push == "on":
                await turn_on(page)
            yield page
            await page.assert_clean()
        except BaseException:
            with contextlib.suppress(Exception):
                await page.shot(f"failed-{_name()}")
            raise


@asynccontextmanager
async def stage(browser: str, home: Path, *, before: Callable[[Stage], Awaitable[None]] | None = None,
                voice: bool | str = False, **options: Any) -> AsyncIterator[Stage]:
    """서버, 앞 상태, 아이폰 하나. `voice='off'`는 서버에서 음성대화를 켜지 않은 상태다."""
    home.mkdir(parents=True, exist_ok=True)
    async with webapp_server(home) as server:
        world = await build_world(server.env)
        project, topic = await assign_head(server.env)
        s = Stage(server, world, project, topic)
        await answer(s)
        if voice and voice != "off":
            await s.env.ok(await s.env.put("/head/voice", {}))
        if before:
            await before(s)
        async with phone(browser, server, voice=bool(voice), **options) as page:
            s.page = page
            yield s


async def sign_in(page: Page, user: User = OWNER) -> None:
    await page.type(css("login-username"), user.username)
    await page.type(css("login-password"), user.password)
    await page.tap(css("login-submit"))
    await page.gone(LOGIN)


async def live(page: Page) -> None:
    await page.shows(css("stream-state", state="live"), timeout=20)


async def answer(s: Stage, text: str = ANSWER, ask: str = ASK, *, topic: str | None = None, profile: str = HEAD) -> None:
    """화면을 거치지 않고 서버에서 글 하나를 주고받는다."""
    s.fake.script(profile, Complete(text=text))
    await send(s.env, topic or s.topic, ask)
    await s.env.idle()


async def write(page: Page, text: str) -> None:
    await page.type(INPUT, text)
    await page.tap(SEND)


async def answering(s: Stage, text: str = "생각해 볼게요. ") -> Gate:
    """답을 쓰는 중으로 만든다. 문을 열면 끝난다."""
    gate = Gate()
    s.fake.script(HEAD, Delta(text), Wait(gate), Delta("다 됐어요."), Complete())
    await write(s.page, "천천히 답해 줘")
    await s.page.shows(TEXT, text.strip())
    await s.page.shows(STOP)
    return gate


async def open_sheet(page: Page, button: str, name: str) -> None:
    await page.tap(css(button))
    await page.shows(css("sheet", name=name))


async def close_sheet(page: Page) -> None:
    await page.tap(css("sheet-close"))
    await page.gone(SHEET)


async def open_drawer(page: Page) -> None:
    """왼쪽 서랍을 열고 다 나올 때까지 기다린다. 이미 열려 있으면 그대로 둔다."""
    async def settled() -> bool:
        return await page.count(OPENED) == 1 and (await page.box(DRAWER))["x"] == 0

    if not await page.count(OPENED):
        await page.tap(css("header-open"))
    await page.until(settled, "서랍이 다 열림")


async def close_drawer(page: Page) -> None:
    """서랍의 바깥을 누른다. 막의 가운데는 서랍에 덮여 있어 오른쪽 끝을 누른다."""
    box = await page.box(css("drawer-shade"))
    point = {"x": box["right"] - 20, "y": box["y"] + box["height"] / 2}
    await page.call("Input.dispatchTouchEvent", {"type": "touchStart", "touchPoints": [point]})
    await page.call("Input.dispatchTouchEvent", {"type": "touchEnd", "touchPoints": []})
    await page.gone(DRAWER)


async def pick_project(page: Page, project_id: str) -> None:
    """서랍 안에서 그 프로젝트의 주제 목록으로 들어간다. 보던 대화는 주제를 누를 때까지 그대로다."""
    await open_drawer(page)
    await page.tap(css("project-item", project_id=project_id))
    await page.shows(css("drawer-back"))


async def pick_topic(page: Page, topic_id: str) -> None:
    """열린 서랍에 보이는 주제를 누른다. 그 주제가 열리고 서랍이 닫힌다."""
    await page.tap(css("topic-item", topic_id=topic_id))
    await page.gone(DRAWER)


async def open_topic(s: Stage, topic_id: str) -> None:
    """랜딩 페이지의 주제를 연다."""
    await pick_project(s.page, s.world.project_id)
    await pick_topic(s.page, topic_id)


async def shows_place(page: Page, name: str | None) -> None:
    """머리의 상태 글이 말하는 프로젝트. 관제실이면 이름이 없다(None). 끊긴 동안에는 이름 대신 연결 문제를 보이므로 이어진 때만 본다."""
    async def check() -> bool:
        there = css("stream-state", state="live")
        return await page.count(there) == 1 and await page.texts(there + " .header-place") == ([f"{name} ·"] if name else [])

    await page.until(check, f"머리의 프로젝트 {name or '관제실'}")


async def open_plus(page: Page) -> None:
    """첨부와 지난 글이 있는 더하기 목록."""
    await page.tap(css("composer-plus"))
    await page.shows(PLUS)


async def approval_elsewhere(s: Stage, request_id: str = "req_away") -> None:
    """다른 프로젝트에서 허락을 기다린다. 로그인하기 전에도 부를 수 있다."""
    s.fake.script("mira", Approval(request_id=request_id), Complete(text="끝"))
    await send(s.env, s.world.topic_id, "빌드 폴더를 지워 줘")
    await wait_for(lambda: s.rows("SELECT id FROM pending WHERE state = 'pending' AND project_id = ?", s.world.project_id) != [])


async def second_approval(s: Stage) -> None:
    """다른 프로젝트의 다른 주제에서도 허락을 기다린다. 답할 주제가 둘이 되어야 '확인 필요' 창이 열린다."""
    before = len(s.rows("SELECT id FROM pending WHERE state = 'pending'"))
    s.fake.script("atlas", Approval(request_id="req_second"), Complete(text="끝"))
    await send(s.env, s.world.other_topic_id, "캐시 폴더도 지워 줘", to=["atlas"])
    await wait_for(lambda: len(s.rows("SELECT id FROM pending WHERE state = 'pending'")) > before)


async def two_approvals(s: Stage) -> None:
    await approval_elsewhere(s)
    await second_approval(s)


async def head_approval(s: Stage) -> None:
    """관제실의 주제에서 허락을 기다린다. 화면은 거치지 않는다."""
    s.fake.script(HEAD, Approval(request_id="req_head"), Complete(text="처리했어요."))
    await send(s.env, s.topic, "빌드 폴더를 지워 줘")
    await wait_for(lambda: s.rows("SELECT id FROM pending WHERE state = 'pending' AND project_id = ?", s.project) != [])


async def ask_approval(s: Stage, **options: Any) -> None:
    s.fake.script(HEAD, Approval(request_id="req_here", **options), Complete(text="처리했어요."))
    await write(s.page, "빌드 폴더를 지워 줘")
    await s.page.shows(css("approval-card"))


async def head_settings(s: Stage) -> None:
    """헤드가 답하는 중에 추론은 바로 바꾸고, 승인 방식과 도구 켜기는 한 카드로 묻는다."""
    gate = Gate()
    s.fake.script(HEAD, Wait(gate), Complete(text="추론은 바꿨어요. 나머지는 아래 카드를 눌러 주세요."))
    await send(s.env, s.topic, "atlas 추론은 높음, 승인은 묻지 않기로, web 도구도 켜 줘")
    await wait_for(lambda: s.rows("SELECT id FROM deliveries WHERE topic_id = ? AND state = 'running'", s.topic) != [])
    turn = s.rows("SELECT id, message_id FROM deliveries WHERE topic_id = ? AND state = 'running'", s.topic)[0]
    s.env.runtime.service.head_desk.loop = asyncio.get_running_loop()
    for key, value in (("agent.reasoning", "high"), ("agent.approval_mode", "off"), ("agent.toolset/web", True)):
        await asyncio.to_thread(lambda: s.env.runtime.service.head_settings.set(
            head_profile=HEAD, topic_id=s.topic, delivery_id=turn["id"], origin_key=turn["message_id"], key=key, value=value, profile="atlas"))
    gate.open()
    await s.env.idle()


SMS_TEXT = "내일 오후 3시에 뵐게요.\n\n" + "주차는 건물 뒤쪽에 하시면 돼요. " * 12 + "끝."


async def sms_card(s: Stage) -> None:
    """답하지 않음 표시뿐인 답에 문자 카드가 붙었다. 웹앱만 보는 시험이라 서버의 답 대신 계약 예시의 카드를 준다. 문자는 나가지 않는다."""
    await answer(s, "잠깐만요.", "하나에게 문자 보내 줘")
    messages = await s.env.ok(await s.env.get(f"/topics/{s.topic}/messages"))
    reply = messages["items"][-1]
    waiting = {**example("plugin/messages-list-sms.json")["response"]["items"][-1]["sms_cards"][0], "text": SMS_TEXT, "note": "처음 보내는 번호예요."}
    reply.update(text="[SILENT]", sms_cards=[waiting])
    topic = await s.env.ok(await s.env.get(f"/topics/{s.topic}"))
    s.server.fail("GET", f"{API}/topics/{s.topic}/messages", 200, messages, times=1000)
    done = example("plugin/head-sms-card-send-ok.json")["response"]["card"]
    s.server.fail("POST", f"{API}/head/sms-cards/{waiting['id']}", 200, {"card": {**waiting, "state": done["state"], "resolved_at": done["resolved_at"]}, "topic": topic})


async def choice_card(s: Stage) -> None:
    """직원의 고르기 카드와 접수 결과만 대역으로 넣는다."""
    await answer(s, "선택할 항목이 있어요.", "정리할 항목을 알려 줘")
    messages = await s.env.ok(await s.env.get(f"/topics/{s.topic}/messages"))
    waiting = example("plugin/messages-list-choice.json")["response"]["items"][0]["choice_cards"][0]
    messages["items"][-1]["choice_cards"] = [waiting]
    topic = await s.env.ok(await s.env.get(f"/topics/{s.topic}"))
    s.server.fail("GET", f"{API}/topics/{s.topic}/messages", 200, messages, times=1000)
    done = example("plugin/choice-respond-ok.json")["response"]["card"]
    s.server.fail("POST", f"{API}/topics/{s.topic}/choice-cards/{waiting['id']}/respond", 200, {"card": done, "topic": topic})


def png(width: int = 60, height: int = 40) -> bytes:
    def chunk(name: bytes, data: bytes) -> bytes:
        return struct.pack(">I", len(data)) + name + data + struct.pack(">I", zlib.crc32(name + data))

    rows = b"".join(b"\0" + b"\x30\x80\xd0" * width for _ in range(height))
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b""))


async def lose_answer(s: Stage, held: Any) -> None:
    """서버가 처리한 뒤의 응답을 잃는다."""
    await asyncio.wait_for(held.reached.wait(), 10)
    s.server.go_offline()
    held.release()
    await asyncio.sleep(0.05)
    s.server.go_online()


async def everything(page: Page) -> str:
    """화면에 남은 글과 입력값 전부. 보이지 않는 것도 센다."""
    return await page.evaluate("document.documentElement.outerHTML + [...document.querySelectorAll('input, textarea')].map((e) => e.value).join()")


# -- 통화 ---------------------------------------------------------------------------------------------------------
# 가짜 WebRTC 위에 덧댄다: 받아들인 SDP, 화면 켜 둠, 끄기 전까지 이어지는 헤드의 목소리.
VOICE_SPY = """
(() => {
  Object.assign(window, {__answers: [], __locks: 0, __loud: false});
  const Peer = window.RTCPeerConnection;
  window.RTCPeerConnection = class extends Peer {
    constructor(...args) {
      super(...args);
      const accept = this.setRemoteDescription.bind(this);
      this.setRemoteDescription = (value) => { window.__answers.push(value.sdp); return accept(value); };
    }
  };
  const Sound = window.AudioContext;
  window.AudioContext = class extends Sound {
    constructor(...args) {
      super(...args);
      const make = this.createAnalyser.bind(this);
      this.createAnalyser = () => {
        const analyser = make();
        analyser.getByteTimeDomainData = (buffer) => buffer.fill(window.__loud ? 200 : 128);
        return analyser;
      };
    }
  };
  Object.defineProperty(navigator, 'wakeLock', {configurable: true, value: {
    request: async () => { window.__locks += 1; return {release: async () => { window.__locks -= 1; }}; },
  }});
})()
"""


async def mics(page: Page) -> int:
    return (await page.voice_state())["live_tracks"]


async def closed_mic(page: Page, timeout: float = 5) -> None:
    async def check() -> bool:
        return await mics(page) == 0

    await page.until(check, "열린 마이크 0개", timeout)


async def connected(s: Stage, number: int = 1) -> None:
    """`number`번째 통화가 이어져 듣는 중이 된다."""
    await wait_for(lambda: len(s.server.voice.sessions) >= number, 10)
    await s.page.shows(PILL, "통화 중")
    assert len(s.server.voice.sessions) == number


async def call(s: Stage) -> None:
    await s.page.tap(css("voice-call"))
    await connected(s)


async def call_topic(s: Stage) -> str:
    """통화 줄은 음성 주제에만 보인다. 그 주제를 연다."""
    await s.page.tap(PILL)
    await s.page.shows(css("topic-title"), "음성대화")
    await s.page.shows(BAR)
    return s.rows("SELECT id FROM topics WHERE title LIKE '음성대화%'")[0]["id"]


async def say(s: Stage, text: str, number: int = 1) -> None:
    """헤드에게 일을 맡기는 말 한 마디."""
    start = number * 10_000
    await s.page.voice_event({"type": "input_transcript.added", "item": {"text": text}, "start_ms": start, "end_ms": start + 900})
    await s.page.voice_event({"type": "delegation.created", "item": {"type": "delegation", "target": "client", "id": f"dlg_{number}"}})


async def change_head(s: Stage, profile: str = "nova") -> None:
    revision = (await s.env.ok(await s.env.get("/head")))["revision"]
    await s.env.ok(await s.env.put("/head", {"profile": profile, "revision": revision}))


# -- 알림 ---------------------------------------------------------------------------------------------------------
def devices(server: WebappServer) -> list[str]:
    return [row["endpoint"] for row in server.store.all("SELECT endpoint FROM push_subscriptions")]


def enables(server: WebappServer) -> int:
    """켜기 요청의 수. 종류 바꾸기에는 gate가 없다."""
    return sum("gate" in body for body in server.sent("PUT", PUSH))


def told(server: WebappServer, visible: bool) -> int:
    return sum(r.path == PRESENCE and r.status == 200 and r.body["visible"] is visible for r in server.requests)


async def open_notify(page: Page) -> None:
    """서랍 아래의 종 버튼. 창을 닫으면 서랍이 남아 있다."""
    await open_drawer(page)
    await open_sheet(page, "drawer-notify", "notify")


async def turn_on(page: Page) -> None:
    await open_notify(page)
    await page.tap(css("notify-enable"))
    await page.shows(css("notify-state", state="on"))
    await close_sheet(page)
    await close_drawer(page)


async def shows_off(page: Page) -> None:
    """이 기기가 꺼진 것을 안다: 아이폰의 등록이 없고 창도 꺼짐이다."""
    async def dropped() -> bool:
        return await page.device_subscription() is None

    await page.until(dropped, "아이폰의 등록이 해제됨")
    if not await page.count(css("sheet", name="notify")):
        await open_notify(page)
    await page.shows(css("notify-state", state="off"))
    await page.shows(css("notify-enable"))


async def hide(page: Page, server: WebappServer) -> None:
    """알림을 켠 기기를 숨기고 서버가 그것을 알 때까지 기다린다."""
    before = told(server, False)
    await page.hide()
    await wait_for(lambda: told(server, False) > before)


async def nothing_is_pushed(s: Stage, *pages: Page) -> None:
    """꺼진 기기를 모두 숨기고 답 하나를 끝내도 Apple로 가는 것이 없다."""
    before = len(s.server.apple.sent)
    for page in pages:
        await page.hide()
    await answer(s, "끈 뒤의 답이에요.")
    await asyncio.sleep(ABSENT)
    assert len(s.server.apple.sent) == before
    assert devices(s.server) == []
    for page in pages:
        await page.show()


async def server_key(s: Stage) -> str:
    return (await s.env.ok(await s.env.get("/push")))["public_key"]


async def device_key(page: Page) -> str:
    return await page.evaluate("""(async () => {
        const worker = await navigator.serviceWorker.getRegistration();
        const {options} = await worker.pushManager.getSubscription();
        const bytes = new Uint8Array(options.applicationServerKey.buffer ?? options.applicationServerKey);
        return btoa(String.fromCharCode(...bytes)).replaceAll('+', '-').replaceAll('/', '_').replaceAll('=', '');
    })()""")


# -- 장면 ---------------------------------------------------------------------------------------------------------
@dataclass(frozen=True)
class Scene:
    """버튼이 보이는 화면 하나. `buttons`는 반드시 보여야 하는 버튼이고, 이름표가 없는 것은 '@보이는 이름'이다."""

    buttons: tuple[str, ...]
    arrange: Callable[[Stage], Awaitable[None]]
    within: str = "body"  # 이 안의 버튼을 누른다. 바깥 버튼은 그것이 주인인 장면이 누른다
    options: dict[str, Any] = field(default_factory=dict)


SCENES: dict[str, Scene] = {}


def scene(name: str, *buttons: str, within: str = "body", **options: Any) -> Callable[[Any], Any]:
    def keep(arrange: Any) -> Any:
        SCENES[name] = Scene(buttons, arrange, within, options)
        return arrange
    return keep


@asynccontextmanager
async def on_scene(browser: str, home: Path, name: str) -> AsyncIterator[Stage]:
    found = SCENES[name]
    async with stage(browser, home, **found.options) as s:
        await found.arrange(s)
        yield s


def with_models(s: Stage) -> None:
    s.fake.models[HEAD] = [
        ModelOption("anthropic", "claude-opus-5-6", "Claude Opus 5.6", 200000, "Anthropic", True, subscription_route=True),
        ModelOption("anthropic", "claude-opus-5-1", "Claude Opus 5.1", 200000, "Anthropic", False, subscription_route=True),
        ModelOption("anthropic", "claude-sonnet-5-2", "Claude Sonnet 5.2", 200000, "Anthropic", False, subscription_route=True),
    ]


async def models(s: Stage) -> None:
    with_models(s)


async def skills(s: Stage) -> None:
    s.fake.profile_skills[HEAD] = {"arxiv"}  # example-skill-1은 꺼져 있다


async def no_topic(s: Stage) -> None:
    assert (await s.env.delete(f"/topics/{s.topic}")).status_code < 300


async def some_topics(s: Stage) -> None:
    await s.server.fill(s.project, topics=3, messages=1)  # 처음부터 있던 셋과 함께 여섯. 서랍은 넷까지만 먼저 보인다


async def many_topics(s: Stage) -> None:
    """관제실의 주제가 너무 많고, 두 프로젝트에서 허락을 기다린다."""
    await head_approval(s)
    await approval_elsewhere(s)
    await s.server.fill(s.project, topics=605, messages=1)  # 앱은 30개씩 20쪽까지 저절로 읽는다


async def long_chat(s: Stage) -> None:
    await s.server.fill(s.project, topics=1, messages=80)


async def topics_unread(s: Stage) -> None:
    await two_approvals(s)
    s.server.fail("GET", f"{API}/projects/{s.project}/topics", 503, BUSY)


async def recents_unread(s: Stage) -> None:
    s.server.fail("GET", f"{API}/recent-topics", 503, BUSY, times=50)


async def routed(s: Stage) -> None:
    """내 글이 다른 대화에서 온 것이다."""
    route = {"head_profile": HEAD, "origin_topic_id": s.world.topic_id, "origin_message_id": "msg_example", "authored": "head"}
    s.server.store.run("UPDATE messages SET head_route = ? WHERE topic_id = ? AND author_kind = 'user'", (json.dumps(route), s.topic))


async def approval_from_origin(s: Stage) -> None:
    """지금 대화가 맡긴 다른 주제에서 허락을 기다린다."""
    await approval_elsewhere(s)
    route = {"head_profile": HEAD, "origin_topic_id": s.topic, "origin_message_id": "msg_example", "authored": "head"}
    s.server.store.run("UPDATE messages SET head_route = ? WHERE id = (SELECT d.message_id FROM deliveries d JOIN pending p "
                       "ON p.delivery_id = d.id WHERE p.state = 'pending')", (json.dumps(route),))


async def used_tools(s: Stage) -> None:
    s.fake.script(HEAD, ToolStart("tool_1", "terminal", "ls"), ToolEnd("tool_1", "terminal"), Complete(text="도구를 썼어요."))
    await send(s.env, s.topic, "도구를 써 줘")
    await s.env.idle()


async def failed_answer(s: Stage) -> None:
    s.fake.script(HEAD, Complete(status="error", error="시험용 오류"))
    await send(s.env, s.topic, "실패해 줘")
    await s.env.idle()


def fence(slug: str, kind: str, title: str, content: str = "", extra: str = "") -> str:
    return f'````hejo-artifact id="{slug}" type="{kind}" title="{title}"{extra}\n{content}\n````\n'


async def artifact(s: Stage) -> None:
    await answer(s, "정리했어요.\n\n" + fence("trip", "document", "여행 일정", "# 1일 차"))


async def artifact_file(s: Stage) -> None:
    """파일 결과물은 작업 폴더가 있는 일반 프로젝트에서만 저장된다. 헤드는 다른 주제에서 허락을 기다린다."""
    folder = Path(s.server.store.scalar("SELECT workspace_path FROM projects WHERE id = ?", (s.world.project_id,)))
    assert folder.is_absolute(), "작업 폴더가 없으면 시험 파일이 저장소에 써진다"
    folder.mkdir(parents=True, exist_ok=True)
    (folder / "notes.txt").write_text("메모", encoding="utf-8")
    os.utime(folder / "notes.txt", (time.time() + 60,) * 2)  # 서버는 답이 시작되기 전의 파일을 받지 않는다
    await answer(s, "파일로 만들었어요.\n\n" + fence("notes", "file", "메모 파일", extra=' path="notes.txt"'),
                 topic=s.world.topic_id, profile="mira")
    s.fake.script(HEAD, Approval(request_id="req_here"), Complete(text="처리했어요."))
    await send(s.env, s.topic, "빌드 폴더를 지워 줘")
    await wait_for(lambda: s.rows("SELECT id FROM pending WHERE state = 'pending' AND project_id = ?", s.project) != [])


async def artifact_broken(s: Stage) -> None:
    await artifact(s)
    s.server.fail("GET", API + "/artifacts/.*", 503, BUSY)


async def sent_photo(s: Stage) -> None:
    uploaded = await s.env.ok(await s.env.post(f"/topics/{s.topic}/attachments", {
        "name": "현장.png", "mime": "image/png", "data_base64": base64.b64encode(png()).decode()}), 201)
    s.fake.script(HEAD, Complete(text="사진을 봤어요."))
    await s.env.ok(await s.env.post(f"/topics/{s.topic}/messages", {"text": "사진이에요", "attachments": [uploaded["id"]]}), 201)
    await s.env.idle()


async def photo_broken(s: Stage) -> None:
    await sent_photo(s)
    s.server.fail("GET", f"{API}/topics/{s.topic}/attachments/.*", 503, BUSY, times=2)  # 대화의 작은 그림과 크게 보기


REPLY = ("안녕하세요, 고객 A님. 주문을 확인한 뒤 영업일 기준 2일 안에 발송해 드립니다. 발송되면 송장 번호를 바로 알려 드릴게요. " * 5).strip()


def long_board() -> dict[str, Any]:
    """접히는 길이의 문의와 답장이 있는 인스타그램 승인 카드."""
    question = "배송은 언제 시작되나요? 지난주에 주문했는데 아직 소식이 없어서 여쭤봐요."
    board = card_board(markdown=f"승인 대기 · 인스타그램 DM · 고객 A\n\n고객 (1개)\n\n{question}\n\n보낼 답장\n{REPLY}\n\n근거: 배송 안내 문서 3항")
    board["cards"][0]["sections"] += [
        {"items": [{"kind": "text", "role": "caption", "text": "고객 (1개)"}, {"kind": "text", "role": "body", "text": question}]},
        {"items": [{"kind": "divider"}, {"kind": "text", "role": "caption", "text": "보낼 답장"}, {"kind": "text", "role": "body", "text": REPLY}]},
        {"items": [{"kind": "text", "role": "caption", "text": "근거: 배송 안내 문서 3항"}]},
    ]
    return board


async def add_customer_card(s: Stage, board: dict[str, Any] | None = None) -> str:
    """랜딩 페이지의 고객 주제에 승인을 기다리는 카드가 온다. 그 주제의 id."""
    project = await s.env.ok(await s.env.get(f"/projects/{s.world.project_id}"))
    await s.env.ok(await s.env.put(f"/projects/{project['id']}/customer-channel", {"profile": "mira", "sources": ["instagram"]}))
    root, now = "instagram_" + "1".zfill(32), s.env.clock.now().timestamp()
    s.env.customers.add_session("mira", root, cwd=project["workspace_path"], title="고객 A")
    s.env.customers.add_card("mira", root, board or card_board(), ts=now + 1)
    await s.env.runtime.customers.run_once()
    return customer_topic(s)


def customer_topic(s: Stage) -> str:
    return s.rows("SELECT id FROM topics WHERE origin_session_id IS NOT NULL")[0]["id"]


async def customer_card(s: Stage) -> None:
    await add_customer_card(s, long_board())


async def open_customer_card(s: Stage) -> str:
    """다른 프로젝트에서 '확인 1'을 눌러 카드가 있는 주제를 바로 연다."""
    topic = customer_topic(s)
    await s.page.shows(css("header-waiting"), "확인 1")
    await s.page.tap(css("header-waiting"))
    await shows_place(s.page, "랜딩 페이지")
    await s.page.shows(css("card-next"), "승인")
    return topic


async def nothing(_: Stage) -> None:
    pass


@scene("room", "header-open", "voice-call", "chathead-menu", "rate-good", "rate-neutral", "rate-bad", "message-copy", "composer-plus",
       "setting-model", "setting-context", voice=True, before=models)
async def _room(s: Stage) -> None:
    await s.page.shows(TEXT, ANSWER)


@scene("past-answer", "@답 평가와 복사", within=".chatrow-when", before=used_tools)
async def _past_answer(s: Stage) -> None:
    """지난 답의 시각. 누르면 평가와 복사가 나온다."""
    await s.page.shows(TEXT, "도구를 썼어요.")


@scene("plus", "composer-attach", "composer-recall", within=PLUS)
async def _plus(s: Stage) -> None:
    await s.page.shows(TEXT, ANSWER)
    await open_plus(s.page)


@scene("wide-plus", "composer-attach", "composer-recall", within=PLUS, width=700)
async def _wide_plus(s: Stage) -> None:
    await _plus(s)


FRESH_SIDE, CHAT_SIDE = (f'.composer-sides button[data-side="{side}"]' for side in ("new", "chat"))


@scene("wide-chat-side", "@New topic, 새 주제 시작", within=FRESH_SIDE, width=700)
async def _wide_chat_side(s: Stage) -> None:
    """넓은 화면의 Chat 쪽. 고르지 않은 쪽의 단추가 입력창을 바꾼다."""
    await s.page.shows(TEXT, ANSWER)


@scene("wide-new-side", "@Chat, 현재 주제에 이어 쓰기", within=CHAT_SIDE, width=700)
async def _wide_new_side(s: Stage) -> None:
    """넓은 화면의 New topic 쪽."""
    await _wide_chat_side(s)
    await s.page.tap(FRESH_SIDE)
    await s.page.shows('.composer[data-side="new"]')


@scene("wide-new-people", "@받는 직원\nHermes", within=".composer-start .composer-pill", width=700)
async def _wide_new_people(s: Stage) -> None:
    """New topic 쪽의 받는 직원 줄. 직원을 고르는 목록이 열린다."""
    await _wide_new_side(s)


@scene("typed", "composer-send", within="#composer")
async def _typed(s: Stage) -> None:
    await s.page.type(INPUT, "쓴 글")


@scene("answering", "composer-stop", "@단계 접기", within="#card")
async def _answering(s: Stage) -> None:
    s.fake.script(HEAD, ToolStart("tool_1", "terminal", "ls"), Wait(Gate()), Complete())
    await write(s.page, "천천히 답해 줘")
    await s.page.shows(STOP)


async def mac_working(s: Stage) -> Any:
    """헤드가 답하며 서버 맥에서 단추를 누르는 중. 실제 추적기 자리에 살아 있는 동작 하나를 붙인다."""
    await answering(s)
    row, = s.rows("SELECT d.id, t.hermes_session_id AS session FROM deliveries d JOIN topic_sessions t ON t.id = d.topic_session"
                  " WHERE d.state = 'running'")
    motion = Motion(1, time.monotonic() + 600, "click", dict(pid=1, window_id=1, width=640, height=400, x=320, y=200))
    turn = SimpleNamespace(mac_live=lambda: True, mac_activity=lambda: motion, mac_step=lambda: 1)
    s.env.runtime.service.mac_preview.attach(row["id"], HEAD, row["session"], turn)
    await s.page.shows(css("mac-preview"), "화면 전체를 보여 주는 중")
    return SimpleNamespace(session=row["session"], answer=s.env.runtime.service.mac_preview._answers[row["id"]])


@scene("mac-preview", "mac-preview-stop", "mac-preview-shield", "mac-preview-zoom", "@서버 맥 화면 크게 보기, 보기 전용",
       within=css("mac-preview"))
async def _mac_preview(s: Stage) -> None:
    await mac_working(s)


@scene("steer", "composer-send", "composer-steer", within="#composer")
async def _steer(s: Stage) -> None:
    await answering(s)
    await s.page.type(INPUT, "이것도 봐 줘")
    await s.page.long_press(SEND)


@scene("used-tools", "@도구 1개 사용", within=css("message-activity"), before=used_tools)
async def _used_tools(s: Stage) -> None:
    await s.page.shows(TEXT, "도구를 썼어요.")


@scene("failed-answer", "message-retry", within=css("message-retry"), before=failed_answer)
async def _failed_answer(s: Stage) -> None:
    await s.page.shows(css("message-state", state="failed"))


@scene("stopped-answer", "message-undo", within=css("message-undo"))
async def _stopped_answer(s: Stage) -> None:
    await answering(s)
    await asyncio.sleep(0.55)
    await s.page.tap(STOP)
    await s.page.shows(css("message-state", state="cancelled"))


@scene("command-menu", "menu-item", within=css("menu"), voice=True, before=skills)
async def _command_menu(s: Stage) -> None:
    await s.page.type(INPUT, "/")


@scene("mention-menu", "menu-item", within=css("menu"))
async def _mention_menu(s: Stage) -> None:
    await open_topic(s, s.world.topic_id)
    await s.page.type(INPUT, "@")


@scene("recipients", "recipient", "recipient-option", within=".composer-card")
async def _recipients(s: Stage) -> None:
    await open_topic(s, s.world.topic_id)
    await s.page.tap(css("recipient"))
    await s.page.tap(css("recipient-option", profile="atlas"))
    await s.page.shows(css("recipient"), "Atlas")


@scene("outbox-failed", "outbox-retry", "outbox-discard", within=css("outbox-item"))
async def _outbox_failed(s: Stage) -> None:
    s.server.fail("POST", f"{API}/topics/{s.topic}/messages", 503, BUSY)
    await write(s.page, "보내지 못할 글")
    await s.page.shows(css("outbox-item", state="failed"))


@scene("attachments", "attach-remove", "attach-retry", "composer-plus", within="#composer")
async def _attachments(s: Stage) -> None:
    await s.page.shows(TEXT, ANSWER)  # 대화가 열려야 붙일 초안이 있다
    await s.page.attach(css("attach-input"), s.files(("보고서.txt", b"ok")))
    await s.page.shows(css("attach-item", state="ready"))
    s.server.fail("POST", f"{API}/topics/{s.topic}/attachments", 500, BUSY)
    await s.page.attach(css("attach-input"), s.files(("실패.txt", b"no")))
    await s.page.shows(css("attach-item", state="failed"))


@scene("older", "older", "chat-reload", "chat-latest", within="#chat", before=long_chat)
async def _older(s: Stage) -> None:
    await s.page.shows(TEXT, "80번 글.")
    s.server.fail("GET", API + "/topics/[^/]+/messages", 503, BUSY)
    for _ in range(40):
        if await s.page.count(css("chat-reload")):
            break
        await s.page.swipe(TEXT, 0, 500)
    await s.page.shows(css("chat-reload"))
    previous: list[Any] = [None]

    async def stopped() -> bool:
        """손을 뗀 뒤 미끄러지는 동안에는 버튼이 제자리에 있지 않다."""
        await asyncio.sleep(0.3)
        now = await s.page.evaluate("document.querySelector('.chat-scroll').scrollTop")
        same, previous[0] = now == previous[0], now
        return same

    await s.page.until(stopped, "스크롤이 멈춤")


async def head_down(s: Stage) -> None:
    """헤드 프로젝트의 주제를 읽지 못한다. 헤드를 읽지 못한 것이면 앱은 다른 프로젝트를 연다."""
    s.server.fail("GET", f"{API}/projects/{s.project}/topics", 503, BUSY)


@scene("not-connected", "chat-connect-retry", within="#chat", before=head_down)
async def _not_connected(s: Stage) -> None:
    await s.page.shows(css("chat-connect", state="error"))


@scene("no-topic", "@주제 고르기", within="#chat", before=no_topic)
async def _no_topic(s: Stage) -> None:
    await s.page.shows(css("chat-empty"))


@scene("drawer", "drawer-new", "topic-item", "project-item", "drawer-notify", "drawer-account", within=DRAWER)
async def _drawer(s: Stage) -> None:
    await s.env.ok(await s.env.post(f"/projects/{s.project}/topics", {"title": "내일 할 일"}), 201)
    await open_drawer(s.page)
    await s.page.shows(css("topic-item"), "내일 할 일")


# 이미 고른 탭과 거르기는 다시 눌러도 그대로다. 누르면 달라지는 것만 장면에 넣는다
UNPICKED = ':not([aria-pressed="true"])'
LIST = f"{DRAWER} button:not(.drawer-tab, .drawer-filter), {DRAWER} :is(.drawer-tab, .drawer-filter){UNPICKED}"


@scene("drawer-project", "drawer-back", "drawer-new", "topic-item", "group-seek", "group-choose", "group-filter", within=LIST)
async def _drawer_project(s: Stage) -> None:
    await pick_project(s.page, s.world.project_id)


async def grouped(s: Stage) -> None:
    """헤드 프로젝트의 주제 넷 가운데 셋을 묶음에 하나씩 넣고 하나는 미분류로 둔다. 직원이 제목과 함께 고른 것과 같은 길이다."""
    await some_topics(s)
    with s.server.store.txn():
        for n, row in enumerate(s.rows("SELECT id FROM topics WHERE project_id = ? ORDER BY flight_no DESC LIMIT 3", s.project)):
            assign_titled(s.server.store, row["id"], f"G{n + 1}")


@scene("groups", "group-tab", "group-more", "group-filter", within=f".drawer-inside :is(.drawer-tab, .drawer-filter){UNPICKED}, {css('group-more')}", before=grouped)
async def _groups(s: Stage) -> None:
    await pick_project(s.page, s.project)
    await s.page.shows(css("group-tab"), "그림 작업")


@scene("groups-tools", "topic-pin", "topic-move", within=".drawer-item:focus-within > .drawer-rowtools", before=grouped)
async def _groups_tools(s: Stage) -> None:
    """마우스를 쓰는 화면에서 줄에 올렸을 때의 도구. 손가락만 쓰는 화면에는 나오지 않는다."""
    await _groups(s)
    await s.page.evaluate("""(() => { for (const sheet of document.styleSheets) for (const rule of sheet.cssRules)
        if (rule.media?.mediaText.includes('hover') && rule.cssText.includes('drawer-rowtools')) rule.media.mediaText = 'all'; })()""")
    await s.page.evaluate("document.querySelector('.drawer-item [data-testid=topic-item]').focus()")


@scene("groups-search", "group-search-close", within=css("group-search-close"), before=grouped)
async def _groups_search(s: Stage) -> None:
    await _groups(s)
    await s.page.tap(css("group-seek"))
    await s.page.shows(css("group-search"))


@scene("groups-none", "drawer-note-action", within=css("drawer-note-action"), before=grouped)
async def _groups_none(s: Stage) -> None:
    await _groups_search(s)
    await s.page.type(css("group-search"), "없는 말")


@scene("groups-choose", "bulk-all", "bulk-pin", "bulk-move", "bulk-cancel", within=".drawer-bulk", before=grouped)
async def _groups_choose(s: Stage) -> None:
    await _groups(s)
    await s.page.tap(css("group-choose"))
    await s.page.tap(css("topic-item"))


@scene("groups-menu", "group-menu-item", "group-edit", within=f"{SHEET} button{UNPICKED}", before=grouped)
async def _groups_menu(s: Stage) -> None:
    await _groups(s)
    await s.page.tap(css("group-more"))
    await s.page.shows(css("group-edit"))


@scene("groups-unread", "group-reload", within=css("group-reload"), before=grouped)
async def _groups_unread(s: Stage) -> None:
    s.server.fail("GET", f"{API}/projects/{s.project}/topic-groups", 503, BUSY, times=99)
    await pick_project(s.page, s.project)
    await s.page.long_press(css("topic-item"))
    await open_sheet(s.page, "topicmenu-move", "movetopics")


@scene("groups-move", "move-target", "sheet-close", within=f"{SHEET} button{UNPICKED}", before=grouped)
async def _groups_move(s: Stage) -> None:
    await _groups_choose(s)
    await open_sheet(s.page, "bulk-move", "movetopics")


@scene("groups-edit", "group-up", "group-down", "group-rename", "group-add", "group-classify", "group-done", "sheet-close", within=SHEET, before=grouped)
async def _groups_edit(s: Stage) -> None:
    await _groups_menu(s)
    await open_sheet(s.page, "group-edit", "editgroups")
    await s.page.shows(css("group-line"), "일정 관리")


@scene("groups-name", "group-back", "group-save", "sheet-close", within=SHEET, before=grouped)
async def _groups_name(s: Stage) -> None:
    await _groups_edit(s)
    await s.page.tap(css("group-add"))
    await s.page.type(css("group-name"), "다음 호 준비")


@scene("groups-classify", "group-back", "classify-start", "sheet-close", within=SHEET, before=grouped)
async def _groups_classify(s: Stage) -> None:
    await _groups_edit(s)
    await s.page.tap(css("group-classify"))
    await s.page.shows(css("classify-facts"), "예상 요청")


@scene("drawer-right", "drawer-new", "topic-item", within=LIST)
async def _drawer_right(s: Stage) -> None:
    await s.page.shows(TEXT, ANSWER)  # 첫 주제가 열리기 전에 만들면 앱이 새 주제를 연다
    await s.env.ok(await s.env.post(f"/projects/{s.project}/topics", {"title": "내일 할 일"}), 201)
    await s.page.swipe(".chat-scroll", -200, 0)
    await s.page.shows(css("topic-item"), "내일 할 일")
    await s.page.until(lambda: s.page.evaluate("document.querySelector('.drawer-panel').getBoundingClientRect().right === innerWidth"), "오른쪽 서랍이 다 열림")


@scene("drawer-empty", "drawer-back", "drawer-new", within=LIST, before=no_topic)
async def _drawer_empty(s: Stage) -> None:
    await pick_project(s.page, s.project)
    await s.page.shows(css("drawer-empty"), "주제가 없어요")


@scene("drawer-search", "@검색어 지우기", within=".drawer-scroll")
async def _drawer_search(s: Stage) -> None:
    await open_drawer(s.page)
    await s.page.type(css("drawer-search"), "없는 주제")
    await s.page.shows(css("drawer-empty"), "검색 결과가 없어요")


@scene("drawer-more", "drawer-more", within=css("drawer-more"), before=some_topics)
async def _drawer_more(s: Stage) -> None:
    await open_drawer(s.page)


@scene("drawer-unread", "drawer-reload", within=css("drawer-reload"), before=recents_unread)
async def _drawer_unread(s: Stage) -> None:
    await open_drawer(s.page)


@scene("drawer-running", "topic-item", "project-item", within=".drawer-home")
async def _drawer_running(s: Stage) -> None:
    await answering(s)
    await open_drawer(s.page)
    await s.page.shows(css("topic-item", topic_id=s.topic), "진행 중")


@scene("drawer-offline", "drawer-reconnect", within=css("drawer-reconnect"))
async def _drawer_offline(s: Stage) -> None:
    await open_drawer(s.page)
    s.server.go_offline()


@scene("account", "logout", "mac-preview-setting", "drawer-passkey", within=".drawer-person")
async def _account(s: Stage) -> None:
    await open_drawer(s.page)
    await s.page.tap(css("drawer-account"))
    await s.page.shows(css("drawer-user"))


@scene("passkey", "passkey-action", "sheet-close", within=SHEET, https=True)
async def _passkey(s: Stage) -> None:
    """아직 허용하지 않은 아이폰. 예시의 열쇠는 다른 주소의 것이다."""
    s.server.fail("POST", f"{API}/studio/consent", 200, example("plugin/studio-consent-post-passkey.json")["response"])
    await _account(s)
    await open_sheet(s.page, "drawer-passkey", "passkey")
    await s.page.shows(css("passkey-state", state="off"))


@scene("passkey-made", "passkey-action", "sheet-close", within=SHEET, https=True)
async def _passkey_made(s: Stage) -> None:
    """Face ID로 열쇠를 만들었고 등록 값을 복사할 차례다."""
    await _passkey(s)
    await s.page.tap(css("passkey-action"))
    await s.page.shows(css("passkey-state", state="made"))
    await s.page.shows(css("passkey-action") + ":not(:active)")  # 같은 버튼을 다시 쓴다. 눌린 동안에는 조금 작다


@scene("waiting-one", "header-waiting", within=css("header-waiting"), before=approval_elsewhere)
async def _waiting_one(s: Stage) -> None:
    await s.page.shows(css("header-waiting"), "확인 1")


@scene("waiting-two", "header-waiting", within=css("header-waiting"), before=two_approvals)
async def _waiting_two(s: Stage) -> None:
    await s.page.shows(css("header-waiting"), "확인 2")


@scene("waiting", "pending-topic", "sheet-close", within=SHEET, before=two_approvals)
async def _waiting(s: Stage) -> None:
    await _waiting_two(s)
    await open_sheet(s.page, "header-waiting", "waiting")


@scene("waiting-more", "topic-more", within=css("topic-more"), before=many_topics)
async def _waiting_more(s: Stage) -> None:
    await _waiting(s)
    await s.page.shows(css("topic-more"), timeout=30)


@scene("waiting-unread", "topic-reload", within=css("topic-reload"), before=topics_unread)
async def _waiting_unread(s: Stage) -> None:
    await _waiting(s)


async def open_newtopic(page: Page) -> None:
    await open_drawer(page)
    await open_sheet(page, "drawer-new", "newtopic")


@scene("newtopic", "newtopic-secret", "newtopic-attach", "newtopic-send", "newtopic-cancel", within=SHEET)
async def _newtopic(s: Stage) -> None:
    await open_newtopic(s.page)
    await s.page.type(css("newtopic-input"), "새로 시작할 일")


@scene("newtopic-secret", "newtopic-secret", "newtopic-send", "newtopic-cancel", within=SHEET)
async def _newtopic_secret(s: Stage) -> None:
    await _newtopic(s)
    await s.page.tap(css("newtopic-secret"))
    await s.page.shows(css("newtopic-guide"), "이 대화는 새로 기억하지 않아요")


@scene("newtopic-unknown", "newtopic-retry", "newtopic-cancel", within=SHEET)
async def _newtopic_unknown(s: Stage) -> None:
    held = s.server.hold("POST", f"{API}/projects/{s.project}/topics/start")
    await _newtopic(s)
    await s.page.tap(css("newtopic-send"))
    await lose_answer(s, held)


@scene("topicmenu", "chathead-copy", "chathead-shield", "@개발실", "topicmenu-pin", "topicmenu-rename", "topicmenu-archive", "topicmenu-delete", "sheet-close", within=SHEET)
async def _topicmenu(s: Stage) -> None:
    await open_sheet(s.page, "chathead-menu", "topicmenu")


@scene("topicmenu-row", "topicmenu-move", "topicmenu-choose", "sheet-close", within=SHEET, before=grouped)
async def _topicmenu_row(s: Stage) -> None:
    """서랍의 줄을 길게 눌러 연 메뉴."""
    await _groups(s)
    await s.page.long_press(css("topic-item"))
    await s.page.shows(css("sheet", name="topicmenu"))


@scene("rename", "rename-save", "sheet-close", within=SHEET)
async def _rename(s: Stage) -> None:
    await _topicmenu(s)
    await open_sheet(s.page, "topicmenu-rename", "rename")
    await s.page.type(css("rename-input"), "바꾼 제목")


@scene("confirm", "confirm-ok", "confirm-cancel", within=css("confirm"))
async def _confirm(s: Stage) -> None:
    await _topicmenu(s)
    await s.page.tap(css("topicmenu-delete"))


@scene("shield", "sheet-close", within=SHEET)
async def _shield(s: Stage) -> None:
    await _topicmenu(s)
    await open_sheet(s.page, "chathead-shield", "shield")
    await s.page.shows(css("shield-guide"))


@scene("agent", "agent-model", "permission-option", "sheet-close", within=SHEET, before=models)
async def _agent(s: Stage) -> None:
    await open_sheet(s.page, "setting-model", "agent")
    await s.page.shows(css("permission-option") + ":not(:disabled)")


@scene("agent-models", "agent-back", "model-option", "@이전 모델 (1)", "sheet-close", within=SHEET, before=models)
async def _agent_models(s: Stage) -> None:
    await _agent(s)
    await s.page.tap(css("agent-model"))
    await s.page.shows(css("model-option"))


async def picked_level(s: Stage) -> None:
    await s.env.ok(await s.env.put(settings_path(s), {"reasoning": "High"}))


@scene("agent-picked", "agent-model", "agent-reasoning-reset", "permission-option", "sheet-close", within=SHEET, before=picked_level)
async def _agent_picked(s: Stage) -> None:
    await _agent(s)


@scene("wide-agent", "agent-model", "permission-option", "sheet-close", within=SHEET, width=700)
async def _wide_agent(s: Stage) -> None:
    await _agent(s)


@scene("context", "context-compress", "sheet-close", within=SHEET)
async def _context(s: Stage) -> None:
    await open_sheet(s.page, "setting-context", "context")


@scene("help", "help-item", "sheet-close", within=SHEET, voice=True, before=skills)
async def _help(s: Stage) -> None:
    await write(s.page, "/help")
    await s.page.shows(css("sheet", name="help"))


@scene("skills", "skill-item", "sheet-close", within=SHEET, before=skills)
async def _skills(s: Stage) -> None:
    await write(s.page, "/skills")
    await s.page.shows(css("sheet", name="skills"))


@scene("skills-unread", "@다시 읽기", within=SHEET)
async def _skills_unread(s: Stage) -> None:
    s.server.fail("GET", f"{API}/agents/{HEAD}/config", 503, BUSY, times=50)
    await _skills(s)


@scene("approval", "approval-allow_once", "approval-allow_always_topic", "approval-deny", within="#approvals")
async def _approval(s: Stage) -> None:
    await ask_approval(s)


@scene("setting-card", "change-undo", "change-check", "change-apply", "change-deny", within=".change", before=head_settings)
async def _setting_card(s: Stage) -> None:
    await s.page.shows(css("change-card"), "승인 방식")


@scene("sms-card", "sms-send", "sms-deny", within=".sms", before=sms_card)
async def _sms_card(s: Stage) -> None:
    await s.page.shows(css("sms-card", state="waiting"), "내일 오후 3시에")


@scene("choice-card", "choice-option", within=".choice-cards", before=choice_card)
async def _choice_card(s: Stage) -> None:
    await s.page.shows(css("choice-card", state="waiting"), "이번 메일 종결")


@scene("approval-origin", "approval-origin", within="#approvals", before=approval_from_origin)
async def _approval_origin(s: Stage) -> None:
    await s.page.shows(css("approval-card"))


@scene("payment", "approval-deny", within="#approvals")
async def _payment(s: Stage) -> None:
    await ask_approval(s, tool_name="browser_vault", pattern_key="vault-payment")


@scene("question", "question-choice", "question-submit", "question-skip", within="#approvals")
async def _question(s: Stage) -> None:
    s.fake.script(HEAD, Question(request_id="srv_light"), Complete(text="알겠어요."))
    await write(s.page, "물어봐 줘")
    await s.page.shows(css("question-card"))
    await s.page.type(css("question-answer"), "직접 쓴 답")


@scene("pending-notice", "@알림 닫기", within="#approvals")
async def _pending_notice(s: Stage) -> None:
    """다른 기기가 먼저 답한 요청에 답했다."""
    await ask_approval(s)
    s.server.stall_streams()
    pending = s.rows("SELECT id FROM pending WHERE state = 'pending'")[0]["id"]
    await s.env.ok(await s.env.post(f"/pending/{pending}/respond", {"choice": "deny"}))
    await s.page.tap(css("approval-deny"))
    await s.page.shows(css("pending-notice"))


@scene("secure-text", "secure-submit", "secure-cancel", within="#secure")
async def _secure_text(s: Stage) -> None:
    s.server.secure.add(s.topic, "text")
    await s.page.type(css("secure-input"), "비밀값")


@scene("secure-keypad", "secure-key", "secure-submit", "secure-cancel", within="#secure")
async def _secure_keypad(s: Stage) -> None:
    s.server.secure.add(s.topic, "keypad")
    await s.page.tap(css("secure-key", key="1"))


@scene("secure-picture", "secure-key", "secure-submit", "secure-cancel", within="#secure")
async def _secure_picture(s: Stage) -> None:
    s.server.secure.add(s.topic, "picture")
    for _ in range(6):
        await s.page.tap(css("secure-picture"))


@scene("secure-picture-unread", "@다시 불러오기", "secure-cancel", within="#secure")
async def _secure_picture_unread(s: Stage) -> None:
    s.server.fail("GET", API + "/secure-inputs/[^/]+/picture", 503, BUSY)
    s.server.secure.add(s.topic, "picture")


@scene("secure-wait", "secure-done", "secure-cancel", within="#secure")
async def _secure_wait(s: Stage) -> None:
    s.server.secure.add(s.topic, "wait", image=True)


@scene("secure-screen", "secure-open", "secure-cancel", within="#secure")
async def _secure_screen(s: Stage) -> None:
    s.server.secure.add(s.topic, "screen")


@scene("screen", "screen-key", "screen-send", "screen-done", "screen-close", within=SHEET)
async def _screen(s: Stage) -> None:
    await _secure_screen(s)
    await s.page.tap(css("secure-open"))
    await s.page.shows(css("screen-view", state="live"))
    await s.page.type(css("screen-text"), "글자")


@scene("screen-confirm", "screen-approve", "screen-close", within=SHEET)
async def _screen_confirm(s: Stage) -> None:
    card = s.server.secure.add(s.topic, "screen")
    await s.page.tap(css("secure-open"))
    await s.page.shows(css("screen-view", state="live"))
    s.server.secure.confirm(card, "https://login.example.com")
    await s.page.shows(css("screen-view", state="confirm"))


@scene("delegated", "message-delegation", within=css("message-delegation"), before=routed)
async def _delegated(s: Stage) -> None:
    await s.page.shows(css("message-delegation"))


@scene("photo-chip", "attachment-chip", within=css("attachment-chip"), before=sent_photo)
async def _photo_chip(s: Stage) -> None:
    await s.page.shows(TEXT, "사진을 봤어요.")


@scene("photo", "sheet-close", within=SHEET, before=sent_photo)
async def _photo(s: Stage) -> None:
    await s.page.tap(css("attachment-chip"))
    await s.page.shows(css("photo-view") + " canvas")


@scene("photo-unread", "photo-retry", "sheet-close", within=SHEET, before=photo_broken)
async def _photo_unread(s: Stage) -> None:
    await s.page.tap(css("attachment-chip"))
    await s.page.shows(css("photo-error"))


@scene("artifact-chip", "artifact-chip", within=css("artifact-chip"), before=artifact)
async def _artifact_chip(s: Stage) -> None:
    await s.page.shows(css("artifact-chip", state="saved"))


@scene("artifact", "artifact-close", "artifact-save", "artifact-pending", within=css("artifact-view"), before=artifact_file)
async def _artifact(s: Stage) -> None:
    await open_topic(s, s.world.topic_id)
    await s.page.tap(css("artifact-chip", state="saved"))
    await s.page.shows(css("artifact-body"), "notes.txt")


@scene("artifact-unread", "artifact-retry", "artifact-close", within=css("artifact-view"), before=artifact_broken)
async def _artifact_unread(s: Stage) -> None:
    await s.page.tap(css("artifact-chip", state="saved"))


@scene("customer-card", "card-next", "card-fold", "card-reply", within=".chatrow-agent", before=customer_card)
async def _customer_card(s: Stage) -> None:
    await open_customer_card(s)


@scene("customer-card-reply", "card-reply-copy", "sheet-close", within=SHEET, before=customer_card)
async def _customer_card_reply(s: Stage) -> None:
    await open_customer_card(s)
    await open_sheet(s.page, "card-reply", "cardreply")


@scene("notify-off", "notify-enable", "notify-disable-all", "sheet-close", within=SHEET, push="ready")
async def _notify_off(s: Stage) -> None:
    await open_notify(s.page)


@scene("notify-on", "notify-kind", "notify-test", "notify-disable", "notify-disable-all", "sheet-close", within=SHEET, push="on")
async def _notify_on(s: Stage) -> None:
    await open_notify(s.page)


@scene("banner", "banner-open", "banner-close", within=css("banner"))
async def _banner(s: Stage) -> None:
    await answer(s, topic=s.world.topic_id, profile="mira")


@scene("voice-off", "voice-enable", "voice-dismiss", within="#voicebar", voice="off")
async def _voice_off(s: Stage) -> None:
    await s.page.tap(css("voice-call"))


@scene("voice-denied", "@허용 방법 보기", "voice-again", "voice-dismiss", within="#voicebar", voice=True)
async def _voice_denied(s: Stage) -> None:
    await s.page.evaluate("navigator.mediaDevices.getUserMedia = async () => { throw new DOMException('거부', 'NotAllowedError'); }")
    await s.page.tap(css("voice-call"))


@scene("voice-guide", "sheet-close", within=SHEET, voice=True)
async def _voice_guide(s: Stage) -> None:
    await _voice_denied(s)
    await s.page.tap(BAR + " button", "허용 방법 보기")


@scene("voice-failed", "voice-again", "voice-dismiss", within="#voicebar", voice=True)
async def _voice_failed(s: Stage) -> None:
    s.server.voice.session_status = 500
    await s.page.tap(css("voice-call"))


@scene("voice-pill", "voice-topic", within="#callbutton", voice=True)
async def _voice_pill(s: Stage) -> None:
    await call(s)


@scene("voice-away", "voice-topic", "voice-mute", "voice-hangup", within="#voicebar", voice=True)
async def _voice_away(s: Stage) -> None:
    await call(s)


@scene("voice-listening", "voice-deep", "voice-mute", "voice-hangup", within="#voicebar", voice=True)
async def _voice_listening(s: Stage) -> None:
    await call(s)
    await call_topic(s)


@scene("voice-thinking-deep", "voice-cancel", "voice-mute", "voice-hangup", within="#voicebar", voice=True)
async def _voice_thinking_deep(s: Stage) -> None:
    await _voice_listening(s)
    await s.page.tap(css("voice-deep"))
    await thinking(s)
    await s.page.shows(css("voice-cancel"))


@scene("voice-speaking", "voice-skip", "voice-mute", "voice-hangup", within="#voicebar", voice=True)
async def _voice_speaking(s: Stage) -> None:
    await _voice_listening(s)
    gate = await thinking(s)
    gate.open()
    await s.env.idle()
    await s.page.evaluate("window.__loud = true")
    await s.page.shows(css("voice-bar", phase="speaking"))


@scene("voice-ended", "voice-again", "voice-dismiss", within="#voicebar", voice=True)
async def _voice_ended(s: Stage) -> None:
    await _voice_listening(s)
    await s.page.tap(BAR + " " + css("voice-hangup"))
    await s.page.shows(css("voice-ended", reason="user"))


@scene("login", "login-submit", within="#login", user=None)
async def _login(s: Stage) -> None:
    await s.page.type(css("login-username"), OWNER.username)
    await s.page.type(css("login-password"), OWNER.password)


@scene("logout-unconfirmed", "logout-retry", within=css("logout-retry"))
async def _logout_unconfirmed(s: Stage) -> None:
    await _account(s)
    s.server.go_offline()
    await s.page.tap(css("logout"))


async def server_down(s: Stage) -> None:
    s.server.fail("GET", "/api/status", 503, {"detail": "시험용 장애"})


@scene("blocked", "blocked-retry", within=css("blocked"), user=None, before=server_down)
async def _blocked(s: Stage) -> None:
    await s.page.shows(css("blocked"))


async def thinking(s: Stage) -> Gate:
    """말로 맡긴 일을 헤드가 처리하는 중."""
    gate = Gate()
    s.fake.script(HEAD, Wait(gate), Complete(text="회의는 두 시예요."))
    await say(s, "회의가 몇 시야?")
    await s.page.shows(css("voice-bar", phase="thinking"))
    return gate


# 누르는 것이 아닌 이름표: 자리, 글, 입력칸, 그림
NOT_BUTTONS = {
    "sheet", "sheet-grip", "confirm", "blocked", "artifact-view", "artifact-body", "artifact-save-error", "artifact-note", "login-form",
    "login-username", "login-password", "login-error", "stream-state", "topic-title",
    "drawer", "drawer-shade", "drawer-search", "drawer-empty", "drawer-stream", "drawer-user",
    "group-shelf", "group-search", "group-line", "group-name", "group-error", "group-job", "move-error", "classify-facts",
    "topics-empty", "newtopic", "newtopic-input", "newtopic-recipient",
    "newtopic-notice", "newtopic-guide", "newtopic-place", "agent-reasoning", "office", "office-canvas", "office-setup", "chathead-code", "chathead-status",
    "rename-input", "rename-error", "shield-guide", "chat-empty", "chat-connect", "message", "message-text", "message-state",
    "message-avatar", "message-read", "message-delivery-status", "message-voice", "message-deep", "message-activity", "message-cleared", "rate-error",
    "composer-switch",  # 화면 읽기에만 있다. test_webapp_composer_switch.py가 누른다
    "composer-input", "composer-notice", "outbox-item", "attach-input", "attach-item", "attach-error", "photo-view", "photo-error",
    "context-usage", "setting-notice", "setting-error", "menu", "skill-empty", "approval-card", "payment-guide", "question-card",
    "question-answer", "pending-notice", "secure-card", "secure-input", "secure-picture", "secure-notice", "screen-view", "screen-canvas",
    "screen-origin", "screen-text", "screen-error", "card-reply-text", "voice-bar", "voice-caption", "voice-ended", "voice-error", "notify-state",
    "notify-result", "passkey-state", "passkey-result", "banner", "toast", "change-line", "change-state", "change-card", "sms-card", "sms-state",
    "choice-card", "choice-state",
    "mac-preview",
}


def test_ac2_every_named_button_has_a_scene():
    """새 버튼이 장면 없이 생기면 여기서 드러난다."""
    named = set(json.loads((Path(__file__).parent / "webapp" / "testids.json").read_text(encoding="utf-8")))
    pressed = {button for item in SCENES.values() for button in item.buttons if not button.startswith("@")}
    pressed = {"approval-*" if re.fullmatch("approval-(allow_once|allow_always_topic|deny)", button) else button for button in pressed}
    assert pressed & NOT_BUTTONS == set()
    assert pressed | NOT_BUTTONS == named


@async_test
async def test_mac_preview_shield_outlives_turning_the_monitor_off(browser, hermes_home):
    """확대 → AI 눈 가리기 → 바로 끄기 → 이어서 하기. 끄기는 보호를 풀지 않고, 풀 단추는 남는다."""
    async with stage(browser, hermes_home) as s:
        work = await mac_working(s)
        focused = "document.activeElement?.dataset.testid ?? document.activeElement?.className"
        await s.page.tap(".mac-preview-view")
        await s.page.shows(css("mac-preview-zoom"), "작게 보기")
        assert await s.page.evaluate("document.querySelector('.mac-preview-dialog').open") is True
        assert await s.page.evaluate(focused) == "mac-preview-zoom"
        await s.page.shot("mac-preview-zoom")
        await s.page.tap(css("mac-preview-zoom"))
        await s.page.shows(css("mac-preview-zoom"), "크게 보기")
        assert await s.page.evaluate(focused) == "mac-preview-view"

        await s.page.tap(css("mac-preview-shield"), "AI 눈 가리기")
        await s.page.shows(css("mac-preview-shield"), "이어서 하기")
        await wait_for(lambda: work.answer.manual)
        await s.page.tap(css("mac-preview-stop"))
        await s.page.shows(TOAST, "모든 기기에서 미니 모니터를 껐어요.")
        await s.page.gone(".mac-preview-view")
        await s.page.gone(css("mac-preview-stop"))
        await s.page.shows(css("mac-preview-shield"), "이어서 하기")
        assert work.answer.manual, "끈다고 저절로 풀리지 않는다"
        await s.page.shot("mac-preview-off-shielded")
        await s.page.tap(css("mac-preview-shield"))
        await s.page.gone(css("mac-preview"))
        assert not work.answer.manual


@async_test
async def test_mac_preview_release_after_automatic_block(browser, hermes_home, mac_screen):
    """자동 감지로 막힌 답도 사용자가 자기 기기에서 풀 수 있고, 도우미가 없으면 아무것도 띄우지 않는다."""
    async with stage(browser, hermes_home) as s:
        mac_screen.sensitive = None
        work = await mac_working(s)
        await s.page.shows(css("mac-preview-shield"), "이어서 하기")
        await s.page.shows(css("mac-preview"), "AI 차단 미확인")
        await s.page.shot("mac-preview-auto")
        await s.page.tap(css("mac-preview-shield"))
        await s.page.shows(css("mac-preview-shield"), "AI 눈 가리기")
        assert work.answer.resumed and not work.answer.auto
        mac_screen.installed = False
        await s.page.gone(css("mac-preview"))
        reads = len(s.sent("POST", "/head/mac-preview"))
        await asyncio.sleep(2.5)
        assert len(s.sent("POST", "/head/mac-preview")) == reads


@async_test
async def test_setting_card_applies_only_the_checked_line(browser, hermes_home):
    """헤드 설정 카드: 체크를 끈 줄은 취소되고 남긴 줄만 서버에서 바뀐다. 바로 적용한 줄은 되돌리면 이전 값이 된다."""
    async def config(s: Stage) -> dict[str, Any]:
        return await s.env.ok(await s.env.get("/agents/atlas/config"))

    async with stage(browser, hermes_home, before=head_settings) as s:
        before = await config(s)
        assert before["reasoning"] == "high" and before["approvals"]["mode"] != "off"
        await s.page.shows(css("change-card"), "승인 방식")
        changes = {row["key"]: row["id"] for row in s.rows("SELECT key, id FROM head_setting_changes")}
        await s.page.tap(css("change-check", **{"change-id": changes["agent.toolset/web"]}))
        await s.page.shows(css("change-apply"), "고른 것만 바꾸기")
        await s.page.tap(css("change-apply"))
        await s.page.gone(css("change-card"))
        after = await config(s)
        assert after["approvals"]["mode"] == "off" and after["toolsets"] == before["toolsets"]
        await s.page.shows(css("change-line", state="denied"), "취소함")
        await s.page.tap(css("change-undo"))
        await s.page.shows(css("change-line", state="undone"), "되돌림")
        assert (await config(s))["reasoning"] != "high"
        await s.page.shot("setting-card-done")


@async_test
async def test_sms_card_shows_the_whole_text_and_is_sent_once(browser, hermes_home):
    """헤드 문자 카드: 보낼 글이 잘리지 않고, 조용한 답의 표시는 보이지 않으며, 보내기는 요청 하나다."""
    async with on_scene(browser, hermes_home, "sms-card") as s:
        assert await s.page.evaluate("(() => { const el = document.querySelector('.sms-text'); return [el.textContent, el.scrollHeight <= el.clientHeight, el.scrollWidth <= el.clientWidth]; })()") == [SMS_TEXT, True, True]
        assert "SILENT" not in await s.page.evaluate("document.body.innerText")
        await s.page.tap(css("sms-send"))
        await s.page.shows(css("sms-card", state="sent"), "보냄")
        await s.page.gone(css("sms-send"))
        await s.only("POST", "/head/sms-cards/[^/]+", {"action": "send"})
        await s.page.shot("sms-card-done")


@async_test
async def test_choice_card_accepts_one_option(browser, hermes_home):
    """선택 번호 하나만 보내고 접수한 단추 대신 결과를 남긴다."""
    async with on_scene(browser, hermes_home, "choice-card") as s:
        await s.page.tap(css("choice-option", **{"option-id": "new_memo"}))
        await s.page.shows(css("choice-card", state="answered"), "메모에 새로 만들기")
        await s.page.gone(css("choice-option"))
        await s.only("POST", "/topics/[^/]+/choice-cards/[^/]+/respond", {"option_id": "new_memo"})
        await s.page.shot("choice-card-done")


# -- AC 1: 치수와 화면 ----------------------------------------------------------------------------------------------
async def size(page: Page, selector: str) -> dict[str, float]:
    return await page.evaluate(f"document.querySelector({json.dumps(selector)}).getBoundingClientRect().toJSON()")


@pytest.mark.parametrize("scheme", ["dark", "light"])
@async_test
async def test_ac1_sizes_match_the_design(browser, hermes_home, scheme):
    """답할 것이 하나 있을 때의 머리. 값은 docs/changes/webapp-drawer/design.md 4.3~4.6절의 것이다."""
    async with stage(browser, hermes_home, before=approval_elsewhere) as s:
        await s.page.color_scheme(scheme)
        await s.page.shows(TEXT, ANSWER)
        await s.page.shows(css("header-waiting"), "확인 1")
        heights = {css("office"): 59, css("header-open"): SAFE_AREA["top"] + 68, ".header-line": 59, ".header-pill": 40,
                   css("header-waiting"): 40, css("voice-call"): 40, css("chathead-menu"): 40, css("composer-plus"): 36, SEND: 36}
        boxes = {selector: await size(s.page, selector) for selector in [*heights, "#card", "#chat", "#dock", ".composer-card"]}
        assert {selector: boxes[selector]["height"] for selector in heights} == pytest.approx(heights, abs=0.5)
        # 관제실 창은 시계 아래 왼쪽에 있고, 제목은 그 옆에 있다
        office, line = boxes[css("office")], boxes[".header-line"]
        assert [office["left"], office["top"], office["width"]] == pytest.approx([12, SAFE_AREA["top"] + 3, 84], abs=0.5)
        assert [line["left"] - office["right"], line["top"] - office["top"]] == pytest.approx([14, 0], abs=0.5)
        # 확인 1, 통화, ⋯는 시계 아래의 한 줄이다
        pill, waiting = boxes[".header-pill"], boxes[css("header-waiting")]
        assert [pill["top"], waiting["top"]] == pytest.approx([SAFE_AREA["top"] + 12.5] * 2, abs=0.5)
        assert [WIDTH - pill["right"], pill["left"] - waiting["right"]] == pytest.approx([14, 8], abs=0.5)
        assert [boxes[css(name)]["width"] for name in ("voice-call", "chathead-menu")] == pytest.approx([38, 38], abs=0.5)
        first = await size(s.page, ".chat-list > :first-child")
        assert first["top"] - boxes[css("header-open")]["bottom"] == pytest.approx(13, abs=0.5)
        # 대화는 경계 없이 화면 양옆과 바닥까지 닿고, 입력창은 그 위에 떠서 홈 막대에 닿지 않는다
        for selector in ("#card", "#chat", "#dock"):
            assert [boxes[selector]["left"], boxes[selector]["right"], boxes[selector]["bottom"]] == pytest.approx([0, WIDTH, HEIGHT], abs=0.5)
        composer = boxes[".composer-card"]
        assert [composer["left"], WIDTH - composer["right"], HEIGHT - composer["bottom"]] == pytest.approx([12, 12, SAFE_AREA["bottom"] - 8], abs=0.5)
        await s.page.shot(f"light-sizes-{scheme}")


@async_test
async def test_ac1_the_home_bar_margin_goes_when_ios_leaves_the_bottom_blank(browser, hermes_home):
    """전에 추가한 아이콘(WebKit 313800): 화면이 상태 막대만큼 짧고 그 아래에는 그릴 수 없다. 홈 막대는 그 띠에 있다."""
    async with stage(browser, hermes_home) as s:
        await s.page.shows(TEXT, ANSWER)
        height = HEIGHT - SAFE_AREA["top"]
        await s.page.call("Emulation.setDeviceMetricsOverride", {
            "width": WIDTH, "height": height, "screenWidth": WIDTH, "screenHeight": HEIGHT, "deviceScaleFactor": 3, "mobile": True})

        async def fits() -> bool:
            return abs(height - (await size(s.page, ".composer-card"))["bottom"] - 8) < 0.5
        await s.page.until(fits, "아래 여백 8")


@pytest.mark.parametrize("scheme", ["dark", "light"])
@async_test
async def test_ac1_the_top_edge_is_what_ios_needs_to_leave_the_status_bar_clear(browser, hermes_home, scheme):
    """iOS 26은 맨 위에 불투명한 고정 요소가 없으면 그 자리를 흐린다. 그 요소는 보이지 않고 누름도 막지 않아야 한다."""
    async with stage(browser, hermes_home) as s:
        await s.page.color_scheme(scheme)
        await s.page.shows(TEXT, ANSWER)
        found = await s.page.evaluate("""(() => {
            const edge = document.getElementById('topedge');
            const style = getComputedStyle(edge);
            const box = edge.getBoundingClientRect();
            return [style.position, style.backgroundColor === getComputedStyle(document.body).backgroundColor, style.backgroundClip,
                style.backdropFilter, style.opacity, box.top, box.width === innerWidth, box.height > 10, document.elementFromPoint(100, 5) !== edge];
        })()""")
        assert found == ["fixed", True, "text", "none", "1", 0, True, True, True]


GLASS = """(() => {
    const style = getComputedStyle(document.querySelector('.composer-card'), '::before');
    const alpha = style.backgroundColor.match(/[/,] *([0-9.]+)\\)$/);
    return [style.backdropFilter.startsWith('blur('), style.backgroundColor.startsWith('rgb(') ? 1 : Number(alpha[1])];
})()"""


@pytest.mark.parametrize("scheme, alpha", [("dark", 0.48), ("light", 0.55)])
@async_test
async def test_ac1_the_composer_is_glass_but_an_error_is_read_on_a_solid_colour(browser, hermes_home, scheme, alpha):
    async with on_scene(browser, hermes_home, "attachments") as s:
        await s.page.color_scheme(scheme)
        assert await s.page.evaluate(GLASS) == [True, 1]
    async with stage(browser, hermes_home) as s:
        await s.page.color_scheme(scheme)
        await s.page.shows(TEXT, ANSWER)
        assert await s.page.evaluate(GLASS) == [True, pytest.approx(alpha, abs=0.01)]


@async_test
async def test_ac1_a_setting_error_in_the_composer_is_read_on_a_solid_colour(browser, hermes_home):
    async def broken(s: Stage) -> None:
        s.server.fail("GET", f"{API}/topics/[^/]+/agents/[^/]+/settings", 503, BUSY)
    async with stage(browser, hermes_home, before=broken) as s:
        await s.page.shows(".composer-card " + css("setting-error"))
        assert await s.page.evaluate(GLASS) == [True, 1]


@async_test
async def test_ac1_the_chat_beside_the_call_pill_can_be_touched_and_the_pill_clears_the_home_bar(browser, hermes_home):
    """다른 주제를 보는 동안의 통화 표시는 가운데만 보인다. 양옆에 비치는 대화가 눌리고 끌려야 한다."""
    async with on_scene(browser, hermes_home, "voice-away") as s:
        found = await s.page.evaluate("""(() => {
            const box = document.querySelector('.voice-away .voice-pill').getBoundingClientRect();
            const y = (box.top + box.bottom) / 2;
            const at = (x) => document.elementFromPoint(x, y);
            return [Boolean(at(40).closest('#chat')), Boolean(at(innerWidth - 40).closest('#chat')), Boolean(at(box.left + 20).closest('.voice-pill'))];
        })()""")
        assert found == [True, True, True]
        # 열린 주제가 없으면 입력창이 사라지고 통화 표시가 맨 아래가 된다
        await s.page.evaluate("document.querySelector('.composer').hidden = true")
        pill = await size(s.page, ".voice-away .voice-pill")
        assert HEIGHT - pill["bottom"] == pytest.approx(SAFE_AREA["bottom"] - 8, abs=0.5)


@pytest.mark.parametrize("text", ["짧은 글", "첫 줄\n둘째 줄\n셋째 줄"])
@async_test
async def test_ac1_sending_slides_the_chat_up_by_exactly_what_it_scrolled(browser, hermes_home, text):
    """보내면 입력창이 줄고 새 글이 붙는다. 줄기 전의 높이로 움직임을 걸면 대화가 아래로 떨어졌다가 올라온다."""
    async with stage(browser, hermes_home, before=long_chat) as s:
        await s.page.shows(TEXT, "80번 글.")
        await s.page.evaluate("""(() => {
            const list = document.querySelector('.chat-list');
            const scroller = document.querySelector('.chat-scroll');
            const animate = list.animate;
            window.__slides = [];
            list.animate = function (...args) {
                const top = scroller.scrollTop;
                requestAnimationFrame(() => window.__slides.push(scroller.scrollTop - top));
                return animate.apply(this, args);
            };
        })()""")
        gate = Gate()
        s.fake.script(HEAD, Wait(gate), Complete(text="네."))
        await s.page.type(INPUT, text)
        await s.page.tap(SEND)

        async def slid() -> bool:
            return await s.page.evaluate("window.__slides.length > 0")
        await s.page.until(slid, "새 글이 밀려 올라옴")
        assert await s.page.evaluate("window.__slides[0]") == pytest.approx(0, abs=1)
        gate.open()
        await s.env.idle()


@async_test
async def test_ac1_the_menu_opens_just_above_the_composer_inside_the_screen(browser, hermes_home):
    """입력 카드에 흐림이나 움직임을 걸면 화면에 고정한 목록이 카드를 기준으로 놓여 화면 밖으로 나간다."""
    async with on_scene(browser, hermes_home, "command-menu") as s:
        async def placed() -> bool:
            menu, card = await size(s.page, css("menu")), await size(s.page, ".composer-card")
            return abs(menu["bottom"] - card["top"] + 6) < 1 and abs(menu["left"] - card["left"]) < 1 and menu["top"] >= SAFE_AREA["top"]
        await s.page.until(placed, "목록이 입력창 바로 위, 화면 안에 있음")


@async_test
async def test_ac1_the_last_message_stays_above_a_growing_composer(browser, hermes_home):
    """대화는 입력창 뒤까지 이어지지만 마지막 글은 언제나 그 위에서 끝난다."""
    async with stage(browser, hermes_home, before=long_chat) as s:
        last = "[...document.querySelectorAll('[data-testid=\"message\"]')].at(-1).getBoundingClientRect().bottom"
        top = "document.querySelector('.composer-card').getBoundingClientRect().top"
        await s.page.shows(TEXT, "80번 글.")

        async def above() -> bool:
            gap = await s.page.evaluate(f"{top} - {last}")
            return 8 <= gap <= 24
        await s.page.until(above, "마지막 글이 입력창 바로 위에 있음")
        before = await s.page.evaluate(top)
        await s.page.type(INPUT, "첫 줄\n둘째 줄\n셋째 줄\n넷째 줄\n다섯째 줄")

        async def grown() -> bool:
            return await s.page.evaluate(top) < before - 60 and await above()
        await s.page.until(grown, "입력창이 커진 만큼 마지막 글이 올라감")


@async_test
async def test_ac1_the_banner_leaves_the_header_and_the_chat_head_free(browser, hermes_home):
    async with on_scene(browser, hermes_home, "banner") as s:
        await s.page.shows(css("banner"))

        async def settled() -> bool:
            return (await size(s.page, css("banner")))["top"] >= (await size(s.page, css("header-open")))["bottom"]
        await s.page.until(settled, "배너가 머리 아래에 있음")
        await s.page.shot("light-banner-place")


@pytest.mark.parametrize("name", SCENES)
@async_test
async def test_ac1_each_screen_fits_and_can_be_touched(browser, hermes_home, name):
    """어두운·밝은 화면을 남기고, 옆으로 넘치지 않으며 누르는 자리가 44px 이상인 것을 확인한다."""
    async with on_scene(browser, hermes_home, name) as s:
        await labels(s.page, name)
        for scheme in ("dark", "light"):
            await s.page.color_scheme(scheme)
            await s.page.shot(f"light-{name}-{scheme}")
        assert await s.page.evaluate("Math.max(document.documentElement.scrollWidth, document.querySelector('#app').scrollWidth) - innerWidth") <= 0
        # 작은 창은 조금 작게 시작해 커지며 열린다. 그 움직임이 끝난 뒤의 크기를 잰다
        await s.page.evaluate("Promise.all(document.getAnimations().filter((a) => a.effect.getComputedTiming().endTime !== Infinity).map((a) => a.finished.catch(() => null))).then(() => true)")
        small = await s.page.evaluate("(() => {" + FIND_BUTTONS + """
            return find(%s).map((el) => {
                const box = (el.closest('label') ?? el).getBoundingClientRect();  // 체크 상자는 감싼 줄 전체가 누르는 자리다
                const after = getComputedStyle(el, '::after');
                const grown = after.content !== 'none' && after.position === 'absolute' ? after : {width: '0', height: '0'};
                return [label(el), Math.max(box.width, parseFloat(grown.width) || 0), Math.max(box.height, parseFloat(grown.height) || 0)];
            }).filter(([, width, height]) => width < 43.5 || height < 43.5);
        })()""" % json.dumps(SCENES[name].within))
        if name != "groups-tools":  # 마우스로만 누르는 도구다. 손가락으로는 줄을 길게 눌러 같은 일을 한다
            assert small == []


@async_test
async def test_ac1_dragging_the_grip_closes_the_sheet_and_a_short_drag_does_not(browser, hermes_home):
    async with stage(browser, hermes_home) as s:
        await open_notify(s.page)
        await s.page.swipe(css("sheet-grip"), 0, 40, ms=600)
        await asyncio.sleep(SETTLE)
        assert await s.page.count(css("sheet", name="notify")) == 1
        await s.page.swipe(css("sheet-grip"), 0, 200)
        await s.page.gone(SHEET)
        assert await s.page.count(OPENED) == 1  # 창을 연 서랍은 그대로 있다


# -- AC 2: 버튼 전수 -------------------------------------------------------------------------------------------------
WATCH = 1.2   # 누른 뒤 결과를 기다리는 시간. 누르지 않은 대조도 같은 시간을 잰다

FIND_BUTTONS = """
// 시각이 든 버튼은 시각을 뺀 이름으로 부른다. 돌릴 때마다 달라지지 않게 한다
const timeless = (el) => { const copy = el.cloneNode(true); for (const time of copy.querySelectorAll('time')) time.remove(); return copy.textContent; };
const label = (el) => el.dataset.testid || '@' + (el.getAttribute('aria-label') || (el.querySelector('time') ? timeless(el) : el.innerText)).trim();
const find = (within) => {
  const wanted = 'button, a[href], summary, input[type="checkbox"], input[type="radio"], [role="button"], [role="switch"], [role="link"]';
  const all = [...document.querySelectorAll(within)].flatMap((root) => [...(root.matches(wanted) ? [root] : []), ...root.querySelectorAll(wanted)]);
  return [...new Set(all)].filter((el) => {
    const box = el.getBoundingClientRect();
    return box.width > 0 && box.height > 0 && el.checkVisibility({visibilityProperty: true, opacityProperty: true})
      && !el.matches(':disabled, [aria-disabled="true"]') && !el.closest('[inert]') && !el.matches('.sr-only');  // 화면 읽기에만 있는 단추는 손가락으로 누르지 않는다
  });
};
"""

# 보이는 화면의 사실들. 관제실(머리의 그림과 그 동작을 따라 바뀌는 상태 글), 화면 읽기 글, 누름 표시(class·style·초점)는 넣지 않는다.
LOOK = """(() => {
  const facts = {};
  const walk = (el, path) => {
    if (el.matches('#office, .header-status, .sr-only, script, style, template') || !el.checkVisibility({visibilityProperty: true})) return;
    if (el instanceof SVGElement) { facts[path] = el.innerHTML; return; }
    facts[path] = [...el.childNodes].filter((node) => node.nodeType === 3).map((node) => node.data).join('|');
    for (const {name, value} of el.attributes) if (!/^(class|style|aria-label|tabindex|id)$/.test(name)) facts[`${path}@${name}`] = value;
    if (el.matches('input, textarea')) facts[`${path}=`] = `${el.value}/${el.checked}`;
    if (el.scrollTop || el.scrollLeft) facts[`${path}^`] = `${Math.round(el.scrollTop)}/${Math.round(el.scrollLeft)}`;
    [...el.children].forEach((child, index) => walk(child, `${path}/${child.tagName}${index}`));
  };
  walk(document.body, '');
  return {facts, acts: (window.__acts ||= []).length, url: location.href};
})()"""

# 화면에 남지 않는 결과: 파일 고르기, 내려받기, 클립보드
WATCH_ACTS = """(() => {
  window.__acts = [];
  document.addEventListener('click', (event) => {
    if (!event.target.matches?.('input[type="file"]')) return;
    window.__acts.push('file');
    event.preventDefault();
  }, true);
  const click = HTMLAnchorElement.prototype.click;
  HTMLAnchorElement.prototype.click = function () { if (this.hasAttribute('download')) window.__acts.push('download'); else click.call(this); };
  for (const name of ['write', 'writeText']) {
    const put = navigator.clipboard[name].bind(navigator.clipboard);
    navigator.clipboard[name] = (value) => { window.__acts.push('clipboard'); return put(value); };
  }
})()"""


async def labels(page: Page, name: str) -> list[str]:
    """그 장면에서 누를 버튼들. 있어야 할 버튼이 모두 나타날 때까지 기다린다."""
    found = SCENES[name]

    async def check() -> list[str]:
        now = await buttons(page, found.within)
        return now if set(found.buttons) <= set(now) else []

    return await page.until(check, f"{name}의 버튼 {found.buttons}", 15)


async def buttons(page: Page, within: str) -> list[str]:
    return await page.evaluate("(() => {" + FIND_BUTTONS + f"return find({json.dumps(within)}).map(label); }})()")


class Watcher:
    """누름의 결과를 찾는다. 누르지 않아도 달라지는 것은 먼저 배워 두고 세지 않는다."""

    def __init__(self, s: Stage) -> None:
        self.s = s
        self.noise: set[str] = set()

    async def _look(self) -> dict[str, Any]:
        return await self.s.page.evaluate(LOOK)

    def _requests(self, since: int) -> set[str]:
        """저절로 되풀이되는 읽기와 보임 알리기, 이벤트 스트림은 결과가 아니다."""
        return {f"{r.method} {r.path}" for r in self.s.server.requests[since:]
                if r.path.startswith(("/api/", "/auth/")) and r.path not in (PRESENCE, API + "/events")
                and not (r.method == "GET" and r.path.endswith("/secure-inputs"))}

    def _changes(self, old: dict[str, Any], new: dict[str, Any], since: int) -> set[str]:
        facts = {key for key in old["facts"].keys() | new["facts"].keys() if old["facts"].get(key) != new["facts"].get(key)}
        rest = {key for key in ("acts", "url") if old[key] != new[key]}
        return (facts | rest | self._requests(since)) - self.noise

    async def _watch(self, *, until_change: bool) -> set[str]:
        loop = asyncio.get_running_loop()
        old, since, deadline, seen = self.base, self.since, loop.time() + WATCH, set()
        while loop.time() < deadline and not (seen and until_change):
            await asyncio.sleep(0.05)
            seen |= self._changes(old, await self._look(), since)
        return seen

    async def _start(self) -> None:
        self.base, self.since = await self._look(), len(self.s.server.requests)

    async def rest(self) -> None:
        """누르지 않은 대조. 새로 달라지는 것이 없을 때까지 되풀이한다."""
        for _ in range(8):
            await self._start()
            if not (new := await self._watch(until_change=False)):
                return
            self.noise |= new
        raise AssertionError(f"누르지 않아도 화면이 계속 달라진다: {sorted(new)[:5]}")

    async def problem(self, within: str, number: int) -> str | None:
        """`number`번째 버튼을 누른다. 결과가 있으면 None, 없으면 까닭."""
        page = self.s.page
        find = "(() => {" + FIND_BUTTONS + f"const el = find({json.dumps(within)})[{number}];"
        await page.evaluate(find + "el.scrollIntoView({block: 'nearest', inline: 'nearest'}); })()")
        await self.rest()
        point = await page.evaluate(find + """
            const box = el.getBoundingClientRect();
            const [x, y] = [box.x + box.width / 2, box.y + box.height / 2];
            return el.contains(document.elementFromPoint(x, y)) ? {x, y} : null;
        })()""")
        if point is None:
            return "가려져 누를 수 없다"
        await self._start()
        await page.call("Input.dispatchTouchEvent", {"type": "touchStart", "touchPoints": [point]})
        await page.call("Input.dispatchTouchEvent", {"type": "touchEnd", "touchPoints": []})
        return None if await self._watch(until_change=True) else "아무 일도 없다"


async def watcher(s: Stage) -> Watcher:
    """저절로 사라지는 안내와 막 끝난 답의 "작업 완료"를 누름의 결과로 세지 않게 먼저 보낸다."""
    await s.page.evaluate(WATCH_ACTS)
    await s.page.gone(css("message-state", state="completed"))
    if not s.server.offline:
        await s.page.gone(TOAST)
    return Watcher(s)


@pytest.mark.parametrize("name", SCENES)
@async_test
async def test_ac2_every_button_does_something(browser, hermes_home, name):
    """장면의 버튼을 하나씩, 매번 새 서버와 새 화면에서 누른다."""
    within = SCENES[name].within
    async with on_scene(browser, hermes_home / "list", name) as s:
        found = await labels(s.page, name)
        known = {button for item in SCENES.values() for button in item.buttons}
        assert set(await buttons(s.page, "body")) - known == set(), "어느 장면도 누르지 않는 버튼이 보인다"
    dead = []
    for number, button in enumerate(found):
        async with on_scene(browser, hermes_home / str(number), name) as s:
            assert await labels(s.page, name) == found
            if problem := await (await watcher(s)).problem(within, number):
                dead.append(f"{number} {button}: {problem}")
            elif name == "topicmenu" and button == "@개발실":
                await s.page.shows("#room.hub-open .hub-board", "개발 모니터")
                await s.page.shows(".hub-nav", "채팅 · 헤드")
                await s.page.tap(".hub-nav button:first-child")
                await s.page.until(lambda: s.page.evaluate("!document.querySelector('.hub-shell')"), "개발실 닫힘")
                await s.page.shows(css("chathead-menu"))
    assert dead == []


@pytest.mark.parametrize("name,side,shown", [("wide-chat-side", "new", "New topic, 새 주제 첫 글"), ("wide-new-side", "chat", "메시지 입력")])
@async_test
async def test_ac2_the_wide_side_buttons_change_the_composer(browser, hermes_home, name, side, shown):
    """화면이 달라지는 데 그치지 않고, 누른 쪽의 글 쓰는 칸이 나오고 그 단추가 골라진다."""
    look = """(() => ({
      side: document.querySelector('.composer').dataset.side,
      picked: [...document.querySelectorAll('.composer-sides [aria-pressed="true"]')].map((el) => el.dataset.side),
      inputs: [...document.querySelectorAll('.composer textarea')].filter((el) => el.checkVisibility()).map((el) => el.getAttribute('aria-label')),
    }))()"""
    async with on_scene(browser, hermes_home, name) as s:
        before = await s.page.evaluate(look)
        assert (before["side"], before["picked"], len(before["inputs"])) == ({"new": "chat", "chat": "new"}[side], [{"new": "chat", "chat": "new"}[side]], 1)
        assert before["inputs"] != [shown]
        # 보이는 높이는 28px이다. 위아래 여백을 눌러도 그 단추이고, 카드와 대화의 자리는 빼앗지 않는다
        assert await s.page.evaluate("""((el) => {
            const box = el.getBoundingClientRect(), x = box.x + box.width / 2, seen = el.parentElement.getBoundingClientRect();
            return [seen.top - 9, seen.top - 6, seen.bottom + 6, seen.bottom + 9].map((y) => el.contains(document.elementFromPoint(x, y)));
        })(document.querySelector(%s))""" % json.dumps(SCENES[name].within)) == [False, True, True, False]
        assert await (await watcher(s)).problem(SCENES[name].within, 0) is None
        await s.page.until(lambda: s.page.count(f'.composer[data-side="{side}"]'), "누른 쪽으로 바뀜")
        assert await s.page.evaluate(look) == {"side": side, "picked": [side], "inputs": [shown]}


@async_test
async def test_ac2_call_pill_on_its_own_topic_is_not_a_dead_button(browser, hermes_home):
    """음성 주제를 보고 있을 때의 막대. 돌아갈 곳이 이미 열려 있으므로, 누르는 것이면 다른 결과라도 있어야 한다."""
    async with on_scene(browser, hermes_home, "voice-listening") as s:
        await s.page.shows("#callbutton", "통화 중")
        for number, button in enumerate(await buttons(s.page, "#callbutton")):
            assert (button, await (await watcher(s)).problem("#callbutton", number)) == (button, None)


INJECT = """((act, cover) => {
  const place = (el, top) => {
    for (const [key, value] of Object.entries({position: 'fixed', left: '100px', top, width: '140px', height: '44px', 'z-index': '9999'})) el.style.setProperty(key, value);
    document.body.append(el);
  };
  const button = Object.assign(document.createElement('button'), {id: 'injected', textContent: '시험 버튼'});
  button.addEventListener('click', () => act(button));
  place(button, '300px');
  if (cover) place(document.createElement('div'), '300px');
})"""


async def press_injected(s: Stage, act: str, cover: bool = False) -> str | None:
    await s.page.shows(TEXT, ANSWER)
    await s.page.evaluate(f"{INJECT}({act}, {json.dumps(cover)})")
    return await (await watcher(s)).problem("#injected", 0)


IDLE = {
    "nothing": "() => {}",
    "focus-only": "(el) => el.focus()",
    "pressed-look-only": "(el) => { el.classList.add('pressed'); el.style.setProperty('opacity', '0.5'); }",
    "office-only": "() => { document.querySelector('#office').dataset.step = 'walk'; document.querySelector('#office').append('그림'); }",
    "presence-only": "() => fetch('/api/plugins/hejo_app/push/presence', {method: 'POST', body: '{}', headers: {'Content-Type': 'application/json'}})",
    "secure-poll-only": "() => fetch('/api/plugins/hejo_app/topics/top_example/secure-inputs')",
    "screen-reader-only": "() => { const el = document.createElement('p'); el.className = 'sr-only'; el.textContent = '안내'; document.body.append(el); }",
}
ACTIVE = {
    "text": "(el) => { el.textContent = '눌렸음'; }",
    "request": "() => fetch('/api/status')",
    "clipboard": "() => navigator.clipboard.writeText('복사')",
    "file": "() => { const el = document.createElement('input'); el.type = 'file'; document.body.append(el); el.click(); }",
    "download": "() => { const el = document.createElement('a'); el.href = '#'; el.download = 'a.txt'; el.click(); }",
}


@pytest.mark.parametrize("act", IDLE)
@async_test
async def test_ac2_self_test_idle_button_is_caught(browser, hermes_home, act):
    async with stage(browser, hermes_home) as s:
        assert await press_injected(s, IDLE[act]) == "아무 일도 없다"


@pytest.mark.parametrize("act", ACTIVE)
@async_test
async def test_ac2_self_test_working_button_passes(browser, hermes_home, act):
    async with stage(browser, hermes_home) as s:
        assert await press_injected(s, ACTIVE[act]) is None


@async_test
async def test_ac2_self_test_covered_button_is_caught(browser, hermes_home):
    async with stage(browser, hermes_home) as s:
        assert await press_injected(s, ACTIVE["text"], cover=True) == "가려져 누를 수 없다"


@async_test
async def test_ac2_self_test_change_without_a_press_is_not_a_result(browser, hermes_home):
    async with stage(browser, hermes_home) as s:
        await s.page.evaluate("""(() => {
            const clock = Object.assign(document.createElement('p'), {textContent: '0'});
            document.body.append(clock);
            setInterval(() => { clock.textContent = String(Number(clock.textContent) + 1); }, 200);
        })()""")
        assert await press_injected(s, IDLE["nothing"]) == "아무 일도 없다"


@async_test
async def test_ac2_button_list_agrees_with_the_browser_tool(browser, hermes_home):
    async with on_scene(browser, hermes_home, "room") as s:
        mine = await labels(s.page, "room")
        theirs = [button.testid or "@" + button.name for button in await s.page.buttons() if not button.disabled]
        assert sorted(theirs) == sorted(mine)


# -- AC 3·4: 프로젝트와 개수 -----------------------------------------------------------------------------------------
@async_test
async def test_ac3_first_topic_of_the_head_project_opens_by_itself(browser, hermes_home):
    async with stage(browser, hermes_home) as s:
        await s.page.shows(css("topic-title"), "오늘 할 일")
        await shows_place(s.page, None)
        await s.page.shows(TEXT, ANSWER)


@async_test
async def test_ac3_project_item_changes_name_counts_topic_recipient_and_mentions(browser, hermes_home):
    async def running_elsewhere(s: Stage) -> None:
        s.fake.script("mira", Delta("쓰는 중"), Wait(Gate()), Complete())
        await send(s.env, s.world.other_topic_id, "천천히 써 줘")

    async def mentions(page: Page) -> list[str | None]:
        await page.type(INPUT, "@")
        await page.shows(css("menu", kind="mention"))
        return await page.attrs(css("menu-item"), "data-id")

    async def shield(page: Page) -> int:
        await open_sheet(page, "chathead-menu", "topicmenu")
        await page.shows(css("topicmenu-rename"))
        found = await page.count(css("chathead-shield"))
        await close_sheet(page)
        return found

    async with stage(browser, hermes_home, before=running_elsewhere) as s:
        page = s.page
        assert await mentions(page) == [HEAD]
        assert await shield(page) == 1
        await open_drawer(page)
        await page.shows(css("project-item", project_id=s.world.project_id), "진행 중")
        [head] = await page.texts(css("project-item", project_id=s.project))
        assert "진행 중" not in head
        await pick_project(page, s.world.project_id)
        await page.shows(css("topic-title"), "오늘 할 일")  # 주제를 누르기 전에는 보던 대화가 그대로다
        await page.shows(css("topic-item", topic_id=s.world.other_topic_id), "진행 중")
        await pick_topic(page, s.world.other_topic_id)
        await shows_place(page, "랜딩 페이지")
        await page.shows(css("stream-state"), "작업 중")
        await page.shows(css("topic-title"), "헤드라인 후보")
        await page.shows(css("recipient"), "Mira")
        await page.shows(TEXT, "쓰는 중")
        assert sorted(await mentions(page)) == ["atlas", "mira"]
        assert await shield(page) == 0  # 방패는 관제실에만 있다
        await open_drawer(page)
        await page.shows(css("project-item", project_id=s.world.project_id), "진행 중 1")


@async_test
async def test_ac3_message_after_changing_project_goes_to_that_project(browser, hermes_home):
    async with stage(browser, hermes_home) as s:
        await open_topic(s, s.world.topic_id)
        s.fake.script("mira", Complete(text="받았어요."))
        await write(s.page, "랜딩 페이지에 보내는 글")
        await s.only("POST", f"/topics/{s.world.topic_id}/messages", {"text": "랜딩 페이지에 보내는 글"})
        assert s.sent("POST", f"/topics/{s.topic}/messages") == []
        await s.page.shows(TEXT, "받았어요.")
        assert s.fake.calls_of("run_turn")[-1]["profile"] == "mira"


@pytest.mark.parametrize("asked", ["one", "two"])
@async_test
async def test_ac3_approval_of_another_project_shows_a_count_and_a_row(browser, hermes_home, asked):
    """'확인 N'은 모든 프로젝트의 것이다. 하나면 그 주제를 바로 열고, 둘이면 목록을 연다."""
    async with stage(browser, hermes_home) as s:
        await s.page.shows(TEXT, ANSWER)
        assert await s.page.count(css("header-waiting")) == 0
        await approval_elsewhere(s)
        await s.page.shows(css("header-waiting"), "확인 1")
        await open_drawer(s.page)
        await s.page.shows(css("topic-item", topic_id=s.world.topic_id), "확인 필요")
        await s.page.shows(css("project-item", project_id=s.world.project_id), "확인 필요 1")
        await close_drawer(s.page)
        if asked == "one":
            await s.page.tap(css("header-waiting"))
        else:
            await second_approval(s)
            await s.page.shows(css("header-waiting"), "확인 2")
            await open_sheet(s.page, "header-waiting", "waiting")
            assert await s.page.count(css("pending-topic")) == 2
            await s.page.tap(css("pending-topic", topic_id=s.world.topic_id), "랜딩 페이지")
            await s.page.gone(SHEET)
        await shows_place(s.page, "랜딩 페이지")
        await s.page.shows(css("topic-title"), "주간 계획")
        assert await s.page.count(SHEET) == 0
        await s.page.shows(css("approval-card"))


async def delegate_approval(s: Stage) -> None:
    """헤드가 관제실 대화에서 atlas에게 맡긴 일이 랜딩 페이지에서 허락을 기다린다. 화면은 거치지 않는다."""
    gate = Gate()
    s.fake.script(HEAD, Wait(gate), Complete(text="맡겼어요."))
    s.fake.script("atlas", Approval(request_id="req_delegated"), Complete(text="처리했어요."))
    before = len(s.fake.calls_of("run_turn"))
    await send(s.env, s.topic, "atlas에게 맡겨 줘")
    await wait_for(lambda: len(s.fake.calls_of("run_turn")) > before)
    linked = json.loads(rt_mod.dispatch_head(HEAD, s.fake.calls_of("run_turn")[-1]["session"], {"command": {
        "action": "connect", "profile": "atlas", "project_id": s.world.project_id, "title": "넘긴 일", "instruction": "빌드를 정리해 줘"}}))
    assert linked["ok"], linked
    gate.open()
    await wait_for(lambda: s.rows("SELECT id FROM pending WHERE state = 'pending'") != [])


@pytest.mark.parametrize("way", ["waiting-button", "waiting-list", "notification", "staff-topic"])
@async_test
async def test_delegated_approval_opens_and_answers_in_the_head_topic(browser, hermes_home, way):
    """맡긴 일의 허락은 맡긴 대화의 것이다. 버튼·목록·알림이 그 대화를 열고, 직원 주제를 바로 열어도 답할 수 있다."""
    async with stage(browser, hermes_home, push="on") as s:
        page = s.page
        await open_topic(s, s.world.topic_id)
        await hide(page, s.server)
        await delegate_approval(s)
        [pending] = (await s.env.ok(await s.env.get("/pending")))["items"]
        assert pending["topic_id"] != s.topic and pending["project_id"] == s.world.project_id
        assert (pending["origin"]["topic_id"], pending["origin"]["project_id"]) == (s.topic, s.project)
        sent = await s.server.apple.wait(1)
        await page.show()

        await page.shows(css("header-waiting"), "확인 1")
        others = 0
        if way == "waiting-button":
            # 지금 보는 랜딩 페이지가 아니라 관제실의 일이다
            await open_drawer(page)
            await page.shows(css("project-item", project_id=s.project), "확인 필요 1")
            [staff] = await page.texts(css("project-item", project_id=s.world.project_id))
            assert "확인 필요" not in staff
            await close_drawer(page)
            await page.tap(css("header-waiting"))
        elif way == "waiting-list":
            s.fake.script("mira", Approval(request_id="req_own"), Complete(text="끝"))
            await send(s.env, s.world.other_topic_id, "캐시 폴더를 지워 줘", to=["mira"])
            others = 1
            await page.shows(css("header-waiting"), "확인 2")
            await open_sheet(page, "header-waiting", "waiting")
            assert sorted(await page.attrs(css("pending-topic"), "data-topic-id")) == sorted([s.topic, s.world.other_topic_id])
            await page.shows(css("pending-topic", topic_id=s.topic), "Atlas")
            await page.tap(css("pending-topic", topic_id=s.topic))
        elif way == "notification":
            [notice] = [item.payload for item in sent if item.payload["kind"] == "approval"]
            assert notice["topic_id"] == s.topic
            await page.push(notice)
            [shown] = await page.notifications()
            await page.press_notification(shown["tag"])
        else:
            await open_topic(s, pending["topic_id"])
        await page.gone(SHEET)
        if way == "staff-topic":
            await shows_place(page, "랜딩 페이지")
            await page.shows(css("topic-title"), "넘긴 일")
        else:
            await shows_place(page, None)
            await page.shows(css("topic-title"), "오늘 할 일")
        await page.shows(css("header-waiting"), f"확인 {others + 1}")

        await page.shows(css("approval-card"), "Atlas")
        await page.tap(css("approval-allow_once"))
        await s.only("POST", f"/pending/{pending['id']}/respond", {"choice": "allow_once"})
        await page.gone(css("approval-card"))
        if others:
            await page.shows(css("header-waiting"), f"확인 {others}")
        else:
            await page.gone(css("header-waiting"))
        assert [(c["profile"], c["choice"]) for c in s.fake.calls_of("respond_approval")] == [("atlas", "once")]


@pytest.mark.parametrize("when", ["before-login", "while-open"])
@async_test
async def test_ac3_customer_card_of_another_project_shows_a_count_and_a_row(browser, hermes_home, when):
    """허락·질문이 아니라 고객 카드의 승인을 기다리는 주제. 목록 읽기와 이벤트의 두 길이 같다."""
    async with stage(browser, hermes_home, before=add_customer_card if when == "before-login" else None) as s:
        if when == "while-open":
            await s.page.shows(TEXT, ANSWER)
            assert await s.page.count(css("header-waiting")) == 0
            await add_customer_card(s)
        await s.page.shows(css("header-waiting"), "확인 1")
        await open_drawer(s.page)
        await s.page.shows(css("topic-item", topic_id=customer_topic(s)), "랜딩 페이지")
        await s.page.shows(css("topic-item", topic_id=customer_topic(s)), "확인 필요")
        await close_drawer(s.page)
        await second_approval(s)  # 둘이 되면 목록이 열린다
        await s.page.shows(css("header-waiting"), "확인 2")
        await open_sheet(s.page, "header-waiting", "waiting")
        await s.page.shows(css("pending-topic", topic_id=customer_topic(s)), "랜딩 페이지")
        assert await s.page.count(css("pending-topic")) == 2


# -- 고객 카드 -----------------------------------------------------------------------------------------------------
CARD_BUTTONS = ["승인", "거절", "의견", "종결"]


def user_texts(s: Stage, topic: str) -> list[str]:
    return [row["text"] for row in s.rows("SELECT text FROM messages WHERE topic_id = ? AND author_kind = 'user' ORDER BY seq", topic)]


async def card_buttons(page: Page, *, on: bool) -> None:
    """네 버튼이 모두 켜져 있거나 모두 꺼져 있다."""
    async def check() -> bool:
        return await page.evaluate(f"[...document.querySelectorAll({json.dumps(css('card-next'))})].map((el) => [el.innerText.trim(), !el.matches(':disabled')])") == [
            [label, on] for label in CARD_BUTTONS]

    await page.until(check, f"카드 버튼 4개가 {'켜짐' if on else '꺼짐'}", 10)


@async_test
async def test_card_scene_shows_the_board_and_unfolds(browser, hermes_home):
    """글 말풍선이 아니라 카드로 보이고, 접힌 글을 펼칠 수 있으며, 답장은 원문 그대로 따로 볼 수 있다."""
    async with on_scene(browser, hermes_home, "customer-card") as s:
        await card_buttons(s.page, on=True)
        shown = (await s.page.texts(TEXT))[-1]
        assert "승인 대기" in shown and "인스타그램 DM · 고객 A" in shown and "보낼 답장" in shown
        assert "맥" not in shown
        folded = await size(s.page, TEXT)
        assert folded["width"] == pytest.approx(min(360, WIDTH - 32), abs=0.5)  # 말풍선보다 넓은 카드 폭
        assert (await size(s.page, ".card-folded"))["height"] == pytest.approx(190, abs=0.5)  # 맥 CustomerCardLayout.foldedHeight
        await s.page.tap(css("card-fold"), "더 보기")
        await s.page.shows(css("card-fold"), "접기")
        await asyncio.sleep(SETTLE)
        opened = await size(s.page, TEXT)
        assert opened["height"] > folded["height"]
        assert opened["top"] == pytest.approx(folded["top"], abs=1)  # 펼쳐도 읽던 자리에 있다
        await s.page.tap(css("card-reply"))
        await s.page.shows(css("sheet", name="cardreply"))
        assert (await s.page.texts(css("card-reply-text")))[0].strip() == REPLY
        await s.page.tap(css("card-reply-copy"))

        async def copied() -> bool:
            return await s.page.clipboard() == REPLY

        await s.page.until(copied, "답장 원문이 복사됨")
        assert user_texts(s, customer_topic(s)) == []


@pytest.mark.parametrize("label", CARD_BUTTONS)
@async_test
async def test_card_button_sends_label_once(browser, hermes_home, label):
    async with stage(browser, hermes_home, before=add_customer_card) as s:
        topic = await open_customer_card(s)
        card_id = await s.page.evaluate("document.querySelector('[data-testid=card-next]').closest('[data-message-id]').dataset.messageId")
        s.fake.script("mira", Complete(text="버튼을 받았어요."))
        await s.page.tap(css("card-next"), label)
        await s.page.shows(TEXT, "버튼을 받았어요.")
        await s.page.gone(css("card-next"))  # 마지막 글이 카드가 아니다
        await s.only("POST", f"/topics/{topic}/messages", {"text": label, "mode": "queue", "customer_card_id": card_id})
        assert user_texts(s, topic) == [label]
        assert [turn["text"] for turn in s.fake.calls_of("run_turn")].count(label) == 1


@async_test
async def test_card_button_from_another_project(browser, hermes_home):
    """주제가 너무 많아 목록에서 아직 읽지 못한 고객 주제도 버튼이 보이고 전송된다."""
    async def buried(s: Stage) -> None:
        await add_customer_card(s)
        await s.server.fill(s.world.project_id, topics=605, messages=1)

    async with stage(browser, hermes_home, before=buried) as s:
        topic = await open_customer_card(s)
        await card_buttons(s.page, on=True)
        s.fake.script("mira", Complete(text="버튼을 받았어요."))
        await s.page.tap(css("card-next"), "승인")
        await s.page.shows(TEXT, "버튼을 받았어요.")
        await s.only("POST", f"/topics/{topic}/messages", {"text": "승인"})
        assert user_texts(s, topic) == ["승인"]


@async_test
async def test_card_button_lost_reply_is_saved_once(browser, hermes_home):
    """승인이 저장됐는데 응답을 잃었다. 실패한 글을 지우고 다시 눌러도 승인은 한 번이다."""
    async with stage(browser, hermes_home, before=add_customer_card) as s:
        topic = await open_customer_card(s)
        s.fake.script("mira", Complete(text="버튼을 받았어요."))
        s.server.stall_streams()  # 저장됐다는 이벤트가 오지 않는다
        s.server.drop_sends = 1
        await s.page.tap(css("card-next"), "승인")
        await s.page.shows(css("outbox-discard"))
        assert await s.page.count(css("outbox-retry")) == 0
        await card_buttons(s.page, on=False)
        await s.page.tap(css("outbox-discard"))
        await s.page.gone(css("outbox-item"))
        await card_buttons(s.page, on=True)
        await s.page.tap(css("card-next"), "승인")
        first, second = await s.only("POST", f"/topics/{topic}/messages", {"text": "승인"}, {"text": "승인"})
        assert first == second
        assert user_texts(s, topic) == ["승인"]


@async_test
async def test_card_button_of_an_old_card_never_approves_the_next_one(browser, hermes_home):
    """승인이 서버에 닿지 못한 사이 새 카드가 왔다. 연결이 돌아와도 옛 승인은 가지 않는다."""
    async with stage(browser, hermes_home, before=add_customer_card) as s:
        topic = await open_customer_card(s)
        s.server.fail("POST", f"{API}/topics/{topic}/messages", 503, BUSY)
        await s.page.tap(css("card-next"), "승인")
        await s.page.shows(css("outbox-discard"))
        s.env.customers.add_card("mira", "instagram_" + "1".zfill(32), card_board("새 카드"), delivery_id="dlv-2", ts=s.env.clock.now().timestamp() + 2)
        await s.env.runtime.customers.run_once()
        await s.page.shows(TEXT, "새 카드")
        s.server.cut_streams()
        await live(s.page)
        await asyncio.sleep(SETTLE)
        assert s.server.count("POST", f"{API}/topics/{topic}/messages") == 1
        assert user_texts(s, topic) == []
        assert await s.page.count(css("outbox-retry")) == 0


@async_test
async def test_card_buttons_wait_for_the_new_message(browser, hermes_home):
    """전송은 끝났는데 새 글이 아직 오지 않은 동안 다른 버튼을 누를 수 없다."""
    async with stage(browser, hermes_home, before=add_customer_card) as s:
        topic = await open_customer_card(s)
        s.fake.script("mira", Complete(text="버튼을 받았어요."))
        s.server.stall_streams()
        await s.page.tap(css("card-next"), "승인")
        await s.only("POST", f"/topics/{topic}/messages", {"text": "승인"})
        await s.page.gone(css("outbox-item"))
        await card_buttons(s.page, on=False)
        await asyncio.sleep(SETTLE)
        await card_buttons(s.page, on=False)
        assert user_texts(s, topic) == ["승인"]


@async_test
async def test_ac4_count_is_unknown_until_every_topic_is_read(browser, hermes_home):
    held: list[Any] = []

    async def slow(s: Stage) -> None:
        await head_approval(s)
        held.append(s.server.hold("GET", f"{API}/projects/{s.project}/topics"))

    async with stage(browser, hermes_home, before=slow) as s:
        await asyncio.wait_for(held[0].reached.wait(), 10)
        await s.page.shows(css("header-waiting"), "확인 1")  # 답할 것은 주제 목록을 기다리지 않는다
        await open_drawer(s.page)
        await head_marks(s, "확인 필요")
        held[0].release()
        await head_marks(s, "확인 필요 1")


async def head_marks(s: Stage, wanted: str) -> None:
    """서랍의 관제실 줄에 붙은 표시. 개수를 확정하지 못하면 숫자 없이 이름만 보인다."""
    async def check() -> bool:
        return await s.page.texts(css("project-item", project_id=s.project) + " .drawer-marks") == ([wanted] if wanted else [])

    await s.page.until(check, f"관제실 줄의 표시 {wanted!r}")


@async_test
async def test_ac4_count_stays_unknown_when_the_list_is_too_long_to_finish(browser, hermes_home):
    async with on_scene(browser, hermes_home, "waiting-more") as s:  # 스스로 읽기를 멈췄다
        await close_sheet(s.page)
        await open_drawer(s.page)
        await head_marks(s, "확인 필요")
        await close_drawer(s.page)
        await open_sheet(s.page, "header-waiting", "waiting")
        await s.page.tap(css("topic-more"))
        await s.page.gone(css("topic-more"))
        await close_sheet(s.page)
        await open_drawer(s.page)
        await head_marks(s, "확인 필요 1")


@async_test
async def test_ac4_running_count_follows_the_answer(browser, hermes_home):
    async with stage(browser, hermes_home) as s:
        await s.page.shows(TEXT, ANSWER)
        await open_drawer(s.page)
        await head_marks(s, "")
        await close_drawer(s.page)
        gate = await answering(s)
        await open_drawer(s.page)
        await head_marks(s, "진행 중 1")
        await s.page.shows(css("topic-item", topic_id=s.topic), "진행 중")
        gate.open()
        await head_marks(s, "")
        assert not any("진행 중" in text for text in await s.page.texts(css("topic-item")))


@async_test
async def test_drawer_reconnect_opens_exactly_one_stream(browser, hermes_home):
    async with stage(browser, hermes_home) as s:
        await open_drawer(s.page)
        await s.page.shows(css("drawer-stream", state="live"), "연결됨")
        s.server.go_offline()
        await s.page.shows(css("drawer-reconnect"))
        await asyncio.sleep(8)  # 저절로 다시 거는 간격(1·2·4초)이 지나 다음까지 8초가 남는다
        before = s.server.count("GET", API + "/events")
        s.server.go_online()
        await s.page.tap(css("drawer-reconnect"))
        await live(s.page)
        await asyncio.sleep(1)
        assert s.server.count("GET", API + "/events") == before + 1
        assert s.server.stream_count == 1
        await s.page.gone(css("drawer-reconnect"))
        await s.page.shows(css("drawer-stream", state="live"), "연결됨")


# -- AC 7: 새 주제 --------------------------------------------------------------------------------------------------
def started(s: Stage) -> str:
    return f"/projects/{s.project}/topics/start"


def topic_count(s: Stage) -> int:
    return len(s.rows("SELECT id FROM topics WHERE project_id = ?", s.project))


@asynccontextmanager
async def unknown_start(browser: str, home: Path) -> AsyncIterator[Stage]:
    """첨부까지 넣어 보낸 새 주제의 응답을 잃었다. 서버에는 주제가 생겼다."""
    async with stage(browser, home) as s:
        held = s.server.hold("POST", API + started(s))
        await _newtopic(s)
        await s.page.attach(f"{SHEET} {css('attach-input')}", s.files(("보고서.txt", b"report")))
        await s.page.shows(f"{SHEET} {CHIP}")
        await s.page.tap(css("newtopic-send"))
        await lose_answer(s, held)
        await s.page.shows(css("newtopic-retry"))
        yield s


async def assert_locked(page: Page) -> None:
    """결과를 모르는 동안에는 글과 첨부를 바꿀 수 없고 다시 보내기만 된다."""
    assert await page.evaluate(f"document.querySelector({json.dumps(css('newtopic-input'))}).readOnly") is True
    assert await page.evaluate(f"document.querySelector({json.dumps(css('newtopic-attach'))}).disabled") is True
    assert await page.count(css("newtopic-send")) == 0
    assert await page.count(f"{SHEET} {css('attach-remove')}:not(:disabled)") == 0
    assert await page.count(css("newtopic-retry")) == 1


@async_test
async def test_ac7_newtopic_send_starts_one_topic_with_the_attachment(browser, hermes_home):
    async with stage(browser, hermes_home) as s:
        await _newtopic(s)
        await s.page.attach(f"{SHEET} {css('attach-input')}", s.files(("보고서.txt", b"report")))
        await s.page.shows(f"{SHEET} {CHIP}")
        s.fake.script(HEAD, Complete(text="새 주제를 시작했어요."))
        await s.page.tap(css("newtopic-send"))
        await s.page.gone(SHEET)
        await s.page.gone(DRAWER)  # 만든 주제가 열리면 서랍도 비킨다
        await s.page.shows(TEXT, "새로 시작할 일")
        await s.page.shows(TEXT, "새 주제를 시작했어요.")
        [body] = await s.only("POST", started(s), {"text": "새로 시작할 일"})
        assert [(item["name"], base64.b64decode(item["data_base64"])) for item in body["attachments"]] == [("보고서.txt", b"report")]
        assert topic_count(s) == 2


@async_test
async def test_ac7_newtopic_retry_after_a_lost_answer_makes_one_topic(browser, hermes_home):
    async with unknown_start(browser, hermes_home) as s:
        await assert_locked(s.page)
        await live(s.page)
        await s.page.tap(css("newtopic-retry"))
        await s.page.gone(SHEET)
        first, second = await s.only("POST", started(s), None, None)
        assert first == second and first["client_message_id"]
        assert topic_count(s) == 2
        await s.page.shows(TEXT, "새로 시작할 일")


@async_test
async def test_ac7_refused_newtopic_can_be_edited_and_gets_a_new_number(browser, hermes_home):
    async with stage(browser, hermes_home) as s:
        s.server.fail("POST", API + started(s), 400, {"error": {"code": "invalid_request", "message": "시험용 거절", "details": {}}})
        await _newtopic(s)
        await s.page.tap(css("newtopic-send"))
        await s.page.shows(css("newtopic-notice"))
        assert await s.page.count(css("newtopic-retry")) == 0
        await s.page.type(css("newtopic-input"), " 고침")
        await s.page.tap(css("newtopic-send"))
        await s.page.gone(SHEET)
        first, second = await s.only("POST", started(s), {"text": "새로 시작할 일"}, {"text": "새로 시작할 일 고침"})
        assert first["client_message_id"] != second["client_message_id"]
        assert topic_count(s) == 2


@async_test
async def test_ac7_error_without_a_contract_body_keeps_the_newtopic_locked(browser, hermes_home):
    """프록시가 준 4xx처럼 계약 모양이 아니면 거절됐다고 볼 수 없다."""
    async with stage(browser, hermes_home) as s:
        s.server.fail("POST", API + started(s), 400, {"detail": "Bad Request"})
        await _newtopic(s)
        await s.page.tap(css("newtopic-send"))
        await s.page.shows(css("newtopic-retry"))
        await assert_locked(s.page)


@async_test
async def test_ac7_unknown_newtopic_survives_an_expired_login(browser, hermes_home):
    async with unknown_start(browser, hermes_home) as s:
        await live(s.page)
        s.server.expire_sessions()
        with contextlib.suppress(AssertionError):  # 저절로 되풀이되는 읽기의 401이 먼저 로그인 창을 띄울 수 있다
            await s.page.tap(css("newtopic-retry"))
        await s.page.shows(LOGIN)
        await assert_locked(s.page)
        await sign_in(s.page)
        await assert_locked(s.page)
        await live(s.page)
        await s.page.tap(css("newtopic-retry"))
        await s.page.gone(SHEET)
        bodies = s.sent("POST", started(s))
        assert len(bodies) >= 2 and all(body == bodies[0] for body in bodies)
        assert topic_count(s) == 2


@async_test
async def test_ac7_newtopic_cancel_sends_nothing(browser, hermes_home):
    async with stage(browser, hermes_home) as s:
        await _newtopic(s)
        await s.page.tap(css("newtopic-cancel"))
        await s.page.gone(SHEET)
        await s.only("POST", started(s))
        assert topic_count(s) == 1


@async_test
async def test_secret_newtopic_refused_by_an_old_server_is_told_and_can_be_sent_plain(browser, hermes_home):
    """시크릿을 켜고 글을 모두 지웠다 다시 써도 본문에 실린다. 모르는 서버면 까닭을 알리고, 끄면 일반 주제로 보낸다."""
    async with stage(browser, hermes_home) as s:
        s.server.fail("POST", API + started(s), 400, {"error": {"code": "invalid_request", "message": "시험용 거절", "details": {"field": "secret"}}})
        await _newtopic_secret(s)
        await s.page.evaluate(f"""(() => {{
            const input = document.querySelector({json.dumps(css('newtopic-input'))});
            input.value = '';
            input.dispatchEvent(new Event('input', {{bubbles: true}}));
        }})()""")
        await s.page.type(css("newtopic-input"), "다시 쓴 일")
        await s.page.tap(css("newtopic-send"))
        await s.page.shows(css("newtopic-notice"), "서버의 HEJO를 업데이트하면 쓸 수 있어요. 글은 보내지 않았어요.")
        assert topic_count(s) == 1
        await s.page.tap(css("newtopic-secret"))
        await s.page.tap(css("newtopic-send"))
        await s.page.gone(SHEET)
        first, second = await s.only("POST", started(s), {"text": "다시 쓴 일", "secret": True}, {"text": "다시 쓴 일"})
        assert "secret" not in second and topic_count(s) == 2


@async_test
async def test_secret_newtopic_opens_as_a_marked_conversation(browser, hermes_home):
    """실제 서버까지 이어 본다: 켜고 보내면 시크릿 주제가 만들어지고, 머리에 표시되고, 답에는 복사만 있다."""
    async with stage(browser, hermes_home) as s:
        await _newtopic_secret(s)
        await s.page.tap(css("newtopic-send"))
        await s.page.gone(SHEET)
        await s.page.shows(css("stream-state"), "시크릿 · ")
        await s.page.shows(css("header-open"), "시크릿 대화")
        await s.page.shows(css("message-copy"))
        assert not await s.page.evaluate(f"document.querySelector({json.dumps(css('rate-good'))}).checkVisibility()")
        await s.only("POST", started(s), {"text": "새로 시작할 일", "secret": True})


@pytest.mark.parametrize("height", [HEIGHT, 480, 367], ids=["full", "keyboard", "small-phone-keyboard"])
@async_test
async def test_secret_newtopic_card_keeps_its_rows_apart_on_a_narrow_phone(browser, hermes_home, height):
    """폭 375px에서 붙인 파일과 거절 까닭까지 보일 때 줄이 겹치지 않고, 키보드가 올라와도 모두 누를 수 있다."""
    async with stage(browser, hermes_home, width=375) as s:
        await _newtopic(s)
        await s.page.attach(f"{SHEET} {css('attach-input')}", s.files(("보고서.txt", b"report")))
        await s.page.shows(f"{SHEET} {CHIP}")
        await s.page.call("Emulation.setDeviceMetricsOverride", {"width": 375, "height": height, "deviceScaleFactor": 3, "mobile": True})
        await s.page.tap(css("newtopic-secret"))
        await s.page.shows(css("newtopic-notice"), "시크릿 대화에는 파일과 사진을 붙일 수 없어요.")
        assert await s.page.evaluate("document.activeElement.dataset.testid") == "newtopic-input", "스위치를 눌러도 키보드가 닫히지 않는다"
        rows = [css(name) for name in ("newtopic-input", "newtopic-notice", "newtopic-secret", "newtopic-guide", "newtopic-cancel")]
        for scheme in ("dark", "light"):
            await s.page.color_scheme(scheme)
            await s.page.shot(f"newtopic-secret-{height}-{scheme}")
        boxes = [await size(s.page, row) for row in rows]
        assert all(above["bottom"] <= below["top"] for above, below in zip(boxes, boxes[1:]))
        assert boxes[2]["height"] >= 44 and all(box["left"] >= 0 and box["right"] <= 375 for box in boxes)
        await s.page.tap(f"{SHEET} {css('attach-remove')}")
        await s.page.gone(css("newtopic-notice"))
        await s.page.tap(css("newtopic-attach"))
        await s.page.shows(css("newtopic-notice"), "시크릿 대화에는 파일과 사진을 붙일 수 없어요.")
        await s.page.tap(css("newtopic-secret"))
        await s.page.gone(css("newtopic-guide"))
        await s.page.tap(css("newtopic-cancel"))
        await s.page.gone(SHEET)


# -- AC 8: 첨부 -----------------------------------------------------------------------------------------------------
@pytest.mark.parametrize("case", ["eleven-images", "twenty-one-files", "too-big", "empty"])
@async_test
async def test_ac8_attachment_limits_are_told_and_not_uploaded(browser, hermes_home, case):
    items, kept, told_text = {
        "eleven-images": ([(f"사진{n}.png", png()) for n in range(11)], 10, "이미지는 한 메시지에 10개까지"),
        "twenty-one-files": ([(f"파일{n}.txt", b"x") for n in range(21)], 20, "첨부는 한 메시지에 20개까지"),
        "too-big": ([("큰 파일.bin", b"0" * (16 * 1024 * 1024 + 1))], 0, "파일 하나는 16MB까지"),
        "empty": ([("빈 파일.txt", b"")], 0, "빈 파일은 올릴 수 없어요"),
    }[case]
    async with stage(browser, hermes_home) as s:
        await s.page.shows(TEXT, ANSWER)  # 대화가 열려야 붙일 초안이 있다
        await s.page.attach(css("attach-input"), s.files(*items))
        await s.page.shows(css("attach-error"), told_text)

        async def ready() -> bool:
            return await s.page.count(css("attach-item", state="ready")) == kept

        await s.page.until(ready, f"올린 첨부 {kept}개", 20)
        await s.only("POST", f"/topics/{s.topic}/attachments", *[None] * kept)
        assert await s.page.count(CHIP) == kept


@async_test
async def test_ac8_attach_retry_uploads_again_and_the_message_carries_it(browser, hermes_home):
    async with stage(browser, hermes_home) as s:
        s.server.fail("POST", f"{API}/topics/{s.topic}/attachments", 500, BUSY)
        await s.page.shows(TEXT, ANSWER)  # 대화가 열려야 붙일 초안이 있다
        await s.page.attach(css("attach-input"), s.files(("보고서.txt", b"report")))
        await s.page.shows(css("attach-item", state="failed"))
        await s.page.type(INPUT, "첨부와 함께")
        assert await s.page.count(f"{SEND}:not(:disabled)") == 0  # 올리지 못한 첨부를 두고 보내지 않는다
        await s.page.tap(css("attach-retry"))
        await s.page.shows(css("attach-item", state="ready"))
        await s.only("POST", f"/topics/{s.topic}/attachments", None, None)
        await s.page.tap(SEND)
        await s.page.gone(CHIP)
        [upload] = s.rows("SELECT id FROM attachments WHERE topic_id = ?", s.topic)
        await s.only("POST", f"/topics/{s.topic}/messages", {"text": "첨부와 함께", "attachments": [upload["id"]]})


@async_test
async def test_ac8_attach_remove_leaves_it_out(browser, hermes_home):
    async with stage(browser, hermes_home) as s:
        await s.page.shows(TEXT, ANSWER)  # 대화가 열려야 붙일 초안이 있다
        await s.page.attach(css("attach-input"), s.files(("보고서.txt", b"report")))
        await s.page.shows(css("attach-item", state="ready"))
        await s.page.tap(css("attach-remove"))
        await s.page.gone(CHIP)
        await write(s.page, "첨부 없이")
        [body] = await s.only("POST", f"/topics/{s.topic}/messages", {"text": "첨부 없이"})
        assert not body.get("attachments")


@async_test
async def test_ac8_sent_photo_can_be_viewed(browser, hermes_home):
    async with stage(browser, hermes_home) as s:
        await s.page.shows(TEXT, ANSWER)  # 대화가 열려야 붙일 초안이 있다
        await s.page.attach(css("attach-input"), s.files(("현장.png", png(60, 40))))
        await s.page.shows(css("attach-item", state="ready"))
        await write(s.page, "사진이에요")
        await s.page.tap(css("attachment-chip"))
        await s.page.shows(css("photo-view") + " canvas")
        # 원본 크기와 색 그대로다. 작은 그림을 늘린 것이 아니다.
        assert await s.page.evaluate("""(() => {
            const canvas = document.querySelector('[data-testid="photo-view"] canvas');
            return [canvas.width, canvas.height, ...canvas.getContext('2d').getImageData(30, 20, 1, 1).data];
        })()""") == [60, 40, 0x30, 0x80, 0xD0, 255]


@async_test
async def test_ac8_photo_retry_shows_the_photo(browser, hermes_home):
    async with on_scene(browser, hermes_home, "photo-unread") as s:
        await s.page.tap(css("photo-retry"))
        await s.page.shows(css("photo-view") + " canvas")
        await s.page.gone(css("photo-error"))


# -- AC 9: 보내기, 정지, 평가, 주제 관리 --------------------------------------------------------------------------------
@async_test
async def test_ac9_composer_send_posts_once(browser, hermes_home):
    async with stage(browser, hermes_home) as s:
        await write(s.page, "안녕하세요")
        await s.page.shows(TEXT, "안녕하세요")
        await s.page.gone(css("outbox-item"))
        [body] = await s.only("POST", f"/topics/{s.topic}/messages", {"text": "안녕하세요"})
        assert body.get("mode", "queue") == "queue"
        assert len(s.rows("SELECT id FROM messages WHERE topic_id = ? AND text = '안녕하세요'", s.topic)) == 1


@async_test
async def test_ac9_composer_send_while_answering_redirects(browser, hermes_home):
    async with stage(browser, hermes_home) as s:
        gate = await answering(s)
        turns = len(s.fake.calls_of("run_turn"))
        await write(s.page, "다음 일도 부탁해")
        await s.only("POST", f"/topics/{s.topic}/messages", None, {"text": "다음 일도 부탁해", "mode": "steer"})
        await wait_for(lambda: s.fake.calls_of("steer"))
        assert [call["text"] for call in s.fake.calls_of("steer")] == ["다음 일도 부탁해"]
        gate.open()
        await s.server.env.idle()
        assert len(s.fake.calls_of("run_turn")) == turns


@async_test
async def test_ac9_composer_steer_joins_the_answer_being_written(browser, hermes_home):
    async with on_scene(browser, hermes_home, "steer") as s:
        await s.page.tap(css("composer-steer"))
        await s.only("POST", f"/topics/{s.topic}/messages", None, {"text": "이것도 봐 줘", "mode": "steer"})
        assert [item["text"] for item in s.fake.calls_of("steer")] == ["이것도 봐 줘"]
        await s.page.shows(TEXT, "이것도 봐 줘")
        # 이미 보인 부분은 새 사용자 글 위에 남는다.
        assert (await s.page.texts(TEXT))[-2:] == ["생각해 볼게요.", "이것도 봐 줘"]
        assert await s.page.value(INPUT) == ""


@async_test
async def test_ac9_composer_double_tap_does_not_interrupt(browser, hermes_home):
    async with stage(browser, hermes_home) as s:
        gate = await answering(s)
        try:
            await s.page.type(INPUT, "그리고")
            # tap은 전환이 끝날 때까지 기다리므로 처음 잰 좌표를 그대로 두 번 누른다.
            point = await s.page._point(SEND)
            for _ in range(2):
                await s.page._touch("touchStart", *point)
                await s.page._touch("touchEnd")
            assert await s.page.value(INPUT) == ""
            await asyncio.sleep(0.6)
            assert not any(r.path.endswith("/interrupt") for r in s.server.requests)
            await s.page.shows(STOP)
        finally:
            gate.open()


@async_test
async def test_ac9_composer_stop_interrupts_once(browser, hermes_home):
    async with stage(browser, hermes_home) as s:
        await answering(s)
        await asyncio.sleep(0.55)
        await s.page.tap(STOP)
        await s.only("POST", f"/topics/{s.topic}/interrupt", None)
        await s.page.shows(css("message-state", state="cancelled"), "중단됨")
        await s.page.gone(STOP)
        assert len(s.fake.calls_of("interrupt")) == 1


@async_test
async def test_ac9_message_retry_retries_that_delivery_once(browser, hermes_home):
    async with on_scene(browser, hermes_home, "failed-answer") as s:
        [failed] = s.rows("SELECT id FROM deliveries WHERE state = 'failed'")
        s.fake.script(HEAD, Complete(text="이번에는 됐어요."))
        await s.page.tap(css("message-retry"))
        await s.only("POST", f"/deliveries/{failed['id']}/retry", None)
        assert len(s.sent("POST", "/deliveries/[^/]+/retry")) == 1
        await s.page.shows(TEXT, "이번에는 됐어요.")


@async_test
async def test_ac9_message_undo_asks_that_agent_once(browser, hermes_home):
    async with on_scene(browser, hermes_home, "stopped-answer") as s:
        s.fake.script(HEAD, Complete(text="바꾼 것은 없어요."))
        await s.page.tap(css("message-undo"))
        await s.only("POST", f"/topics/{s.topic}/messages", None,
                     {"text": "이미 바꾼 것을 먼저 목록으로 보여 주고, 확인 뒤 되돌려 줘", "to": [HEAD]})
        await s.page.shows(css("message-undo"), "되돌리기 요청함")
        assert await s.page.count(css("message-undo") + ":not(:disabled)") == 0
        await s.page.shows(TEXT, "바꾼 것은 없어요.")


@pytest.mark.parametrize("value", ["good", "neutral", "bad"])
@async_test
async def test_ac9_rate_is_saved_and_the_second_press_clears_it(browser, hermes_home, value):
    async with stage(browser, hermes_home) as s:
        button, path = css(f"rate-{value}"), "/messages/[^/]+/rating"

        async def pressed(wanted: str) -> None:
            async def check() -> bool:
                return await s.page.attrs(button, "aria-pressed") == [wanted] and await s.page.count(f"{button}:not(:disabled)") == 1
            await s.page.until(check, f"{value} 눌림 {wanted}")

        await s.page.tap(button)
        await s.only("PUT", path, {"rating": value})
        await pressed("true")
        [message] = [m for m in await _messages(s) if m["author_kind"] == "agent"]
        assert message["rating"] == value
        await s.page.tap(button)
        await s.only("PUT", path, {"rating": value}, {"rating": None})
        await pressed("false")


async def _messages(s: Stage) -> list[dict[str, Any]]:
    return (await s.env.ok(await s.env.get(f"/topics/{s.topic}/messages")))["items"]


@async_test
async def test_ac9_late_page_does_not_undo_a_rating(browser, hermes_home):
    async with stage(browser, hermes_home) as s:
        await s.page.shows(TEXT, ANSWER)
        late = s.server.hold("GET", f"{API}/topics/{s.topic}/messages")
        s.server.cut_streams()  # 다시 이어지면 대화를 새로 읽는다. 그 답에는 평가가 없다
        await asyncio.wait_for(late.reached.wait(), 10)
        await s.page.tap(css("rate-good"))
        await s.only("PUT", "/messages/[^/]+/rating", {"rating": "good"})
        late.release()
        await live(s.page)
        await asyncio.sleep(SETTLE)
        assert await s.page.attrs(css("rate-good"), "aria-pressed") == ["true"]


@async_test
async def test_ac9_topicmenu_delete_asks_first_and_deletes_once(browser, hermes_home):
    async with on_scene(browser, hermes_home, "confirm") as s:
        await s.page.shows(css("confirm"), "연결된 개발팀장 작업 기록")
        await s.only("DELETE", f"/topics/{s.topic}")
        await s.page.tap(css("confirm-ok"))
        await s.only("DELETE", f"/topics/{s.topic}", None)
        await s.page.gone(TEXT)
        assert s.rows("SELECT id FROM topics WHERE id = ?", s.topic) == []


@async_test
async def test_text_left_in_a_topic_deleted_elsewhere_can_be_copied(browser, hermes_home):
    async with stage(browser, hermes_home) as s:
        await s.page.type(INPUT, "쓰던 글")
        await s.env.ok(await s.env.request("DELETE", f"/topics/{s.topic}"))
        s.server.cut_streams()
        await s.page.shows(css("confirm"), "쓰던 글")
        await s.page.tap(css("confirm-ok"), "쓰던 글 복사")
        assert await _clipboard(s.page) == "쓰던 글"
        await s.page.shows(TOAST, "쓰던 글을 복사했어요")


@async_test
async def test_a_new_version_on_the_server_is_offered_once_and_opened(browser, hermes_home):
    """실제 서버처럼 정적 파일에 `etag`를 싣는다. 새로 설치하면 값이 바뀐다."""
    version = ['"1"']

    async def tagged(s: Stage) -> None:
        asset = s.server._asset

        async def answer_with_tag(path: str, send_: Any) -> None:
            async def add(message: dict[str, Any]) -> None:
                if message["type"] == "http.response.start":
                    message = {**message, "headers": [*message["headers"], (b"etag", version[0].encode())]}
                await send_(message)

            await asset(path, add)

        s.server._asset = answer_with_tag

    async def reopened() -> bool:
        return await s.page.evaluate("window.__old !== true")

    async with stage(browser, hermes_home, before=tagged) as s:
        await s.page.evaluate("window.__old = true")
        version[0] = '"2"'
        s.server.cut_streams()
        await s.page.shows(css("confirm"), "새 판이 있어요")
        await s.page.tap(css("confirm-ok"), "다시 열기")
        await s.page.until(reopened, "다시 연 화면")
        await live(s.page)
        assert await s.page.count(css("confirm")) == 0


@async_test
async def test_ac9_topicmenu_delete_cancelled_deletes_nothing(browser, hermes_home):
    async with on_scene(browser, hermes_home, "confirm") as s:
        await s.page.tap(css("confirm-cancel"))
        await s.page.gone(css("confirm"))
        await s.only("DELETE", f"/topics/{s.topic}")
        await s.page.shows(TEXT, ANSWER)


@async_test
async def test_ac9_topicmenu_archive_posts_once(browser, hermes_home):
    async with stage(browser, hermes_home) as s:
        await _topicmenu(s)
        await s.page.tap(css("topicmenu-archive"))
        await s.page.shows(css("confirm"))
        await s.only("POST", f"/topics/{s.topic}/archive")
        await s.page.tap(css("confirm-ok"))
        await s.only("POST", f"/topics/{s.topic}/archive", None)
        await open_drawer(s.page)
        await s.page.shows(css("topic-item", topic_id=s.world.topic_id))
        await s.page.gone(css("topic-item", topic_id=s.topic))
        await pick_project(s.page, s.project)
        await s.page.shows(css("drawer-empty"), "주제가 없어요")
        assert s.rows("SELECT archived FROM topics WHERE id = ?", s.topic) == [{"archived": 1}]


@async_test
async def test_ac9_rename_save_patches_once(browser, hermes_home):
    async with stage(browser, hermes_home) as s:
        await _topicmenu(s)
        await open_sheet(s.page, "topicmenu-rename", "rename")
        await s.page.evaluate("document.querySelector('[data-testid=\"rename-input\"]').select()")
        await s.page.call("Input.insertText", {"text": "내일 할 일"})
        await s.page.tap(css("rename-save"))
        await s.only("PATCH", f"/topics/{s.topic}", {"title": "내일 할 일"})
        await s.page.gone(SHEET)
        await s.page.shows(css("topic-title"), "내일 할 일")


@async_test
async def test_ac9_failed_rename_is_told_and_keeps_the_text(browser, hermes_home):
    async with on_scene(browser, hermes_home, "rename") as s:
        s.server.fail("PATCH", f"{API}/topics/{s.topic}", 503, BUSY)
        written = await s.page.value(css("rename-input"))
        await s.page.tap(css("rename-save"))
        await s.page.shows(css("rename-error"))
        assert await s.page.value(css("rename-input")) == written


@async_test
async def test_ac9_message_copy_puts_the_answer_on_the_clipboard(browser, hermes_home):
    async with stage(browser, hermes_home, before=used_tools) as s:
        await s.page.shows(TEXT, "도구를 썼어요.")
        await s.page.shows(css("setting-model"))
        await asyncio.sleep(SETTLE)
        before = {f"{r.method} {r.path}" for r in s.server.requests}
        assert await s.page.count(css("message-copy")) == 1  # 지난 답의 버튼은 말풍선을 눌러야 나온다
        await s.page.tap(TEXT, ANSWER)
        await s.page.shows(".chatrow-when[aria-expanded=\"true\"]")
        await s.page.tap(css("message-copy"))
        assert await _clipboard(s.page) == ANSWER  # 첫 답의 원문
        assert {f"{r.method} {r.path}" for r in s.server.requests} - before <= {f"GET {API}/topics/{s.topic}/secure-inputs"}


@async_test
async def test_copy_only_after_picking_a_prelude(browser, hermes_home):
    async with stage(browser, hermes_home) as s:
        gate = Gate()
        s.fake.script(HEAD, Interim("준비할게요.", False), ToolStart("a", "read_file"), ToolEnd("a", "read_file"),
                      Interim("확인할게요.", False, segment=1), ToolStart("b", "read_file"), Wait(gate), Complete("결과입니다."))
        try:
            await write(s.page, "확인해 줘")
            await s.page.shows(".chatrow-bubble", "확인할게요.")
            row = ".chatrow-agent:has(.chatrow-text > .chatrow-bubble)"
            await s.page.tap(f"{row} .chatrow-when")
            await s.page.shows(f'{row} .chatrow-when[aria-expanded="true"]')
            copy = f"{row} {css('message-copy')}"
            assert await s.page.count(copy) == 0
            await s.page.tap(".chatrow-bubble", "준비할게요.")
            await s.page.tap(copy)
            assert await _clipboard(s.page) == "준비할게요."
        finally:
            gate.open()


@async_test
async def test_copy_middle_bubble_after_tools(browser, hermes_home):
    async def split_answer(s: Stage) -> None:
        s.fake.script(HEAD, Delta("잠깐만요."), ToolStart("a", "read_file"), ToolEnd("a", "read_file"),
                      Delta("확인할게요."), ToolStart("b", "read_file"), ToolEnd("b", "read_file"),
                      Complete(text="결과입니다."))
        await send(s.env, s.topic, "확인해 줘")
        await s.env.idle()

    async with stage(browser, hermes_home, before=split_answer) as s:
        await s.page.shows(TEXT, "결과입니다.")
        await s.page.tap(".chatrow-bubble", "확인할게요.")
        await s.page.tap(css("message-copy"))
        assert await _clipboard(s.page) == "확인할게요."


async def _clipboard(page: Page) -> str:
    return await page.until(page.clipboard, "클립보드의 글")


@async_test
async def test_ac9_chathead_copy_copies_the_whole_conversation_and_only_reads(browser, hermes_home):
    async with stage(browser, hermes_home, before=long_chat) as s:
        await s.page.shows(TEXT, "80번 글.")
        await s.only("POST", "/topics/[^/]+/read", {"seq": 80})  # 읽음 표시는 글이 보인 뒤에 나간다
        writes = [r for r in s.server.requests if r.path.startswith(API) and r.method != "GET"]
        await _topicmenu(s)
        await s.page.tap(css("chathead-copy"))
        await s.page.shows(TOAST, "대화 80개를 복사했어요")
        text = await _clipboard(s.page)
        assert [f"{number}번 글." in text for number in range(1, 81)] == [True] * 80  # 화면에 읽지 않은 앞의 글도 있다
        assert [r for r in s.server.requests if r.path.startswith(API) and r.method != "GET"] == writes


@async_test
async def test_ac9_composer_recall_brings_back_past_messages(browser, hermes_home):
    async def two(s: Stage) -> None:
        await answer(s, "두 번째 답", "두 번째 글")

    async with stage(browser, hermes_home, before=two) as s:
        await s.page.shows(TEXT, "두 번째 답")
        await open_plus(s.page)
        for wanted in ("두 번째 글", ASK, ""):  # 목록은 이어 누를 수 있게 열려 있다
            await s.page.tap(css("composer-recall"))
            assert await s.page.value(INPUT) == wanted
        await s.only("POST", f"/topics/{s.topic}/messages")


@async_test
async def test_ac9_chat_latest_goes_to_the_bottom(browser, hermes_home):
    async with stage(browser, hermes_home, before=long_chat) as s:
        await s.page.shows(TEXT, "80번 글.")
        for _ in range(3):
            await s.page.swipe(TEXT, 0, 400)
        await s.page.tap(css("chat-latest"))
        await s.page.gone(css("chat-latest"))

        async def at_bottom() -> bool:
            last = (await s.page.evaluate("[...document.querySelectorAll('[data-testid=\"message\"]')].at(-1).getBoundingClientRect().bottom"))
            return last <= (await size(s.page, "#composer"))["top"] + 1

        await s.page.until(at_bottom, "마지막 글이 입력칸 위에 있음")


# -- 허락과 질문 ------------------------------------------------------------------------------------------------------
@pytest.mark.parametrize("choice", ["allow_once", "allow_always_topic", "deny"])
@async_test
async def test_approval_answers_once_with_the_pressed_choice(browser, hermes_home, choice):
    async with on_scene(browser, hermes_home, "approval") as s:
        wanted = {"allow_once": "한 번 허락", "allow_always_topic": "이 주제에서 항상", "deny": "거절"}[choice]
        await s.page.shows(css(f"approval-{choice}"), wanted)
        await s.page.tap(css(f"approval-{choice}"))
        await s.only("POST", "/pending/[^/]+/respond", {"choice": choice})
        await s.page.gone(css("approval-card"))
        assert len(s.fake.calls_of("respond_approval")) == 1


@async_test
async def test_payment_can_only_be_denied(browser, hermes_home):
    async with on_scene(browser, hermes_home, "payment") as s:
        await s.page.shows(css("payment-guide"), "결제 허락은 맥 앱에서 해 주세요")
        assert await s.page.evaluate("[...document.querySelectorAll('#approvals button')].map((el) => el.dataset.testid)") == [
            "approval-origin", "approval-deny"]
        assert await s.page.count(css("approval-origin")) == 0
        await s.page.tap(css("approval-deny"))
        await s.only("POST", "/pending/[^/]+/respond", {"choice": "deny"})


@pytest.mark.parametrize("button", ["choice", "written", "skip"])
@async_test
async def test_question_answers_once_with_the_given_value(browser, hermes_home, button):
    async with stage(browser, hermes_home) as s:
        s.fake.script(HEAD, Question(request_id="srv_light"), Complete(text="알겠어요."))
        await write(s.page, "물어봐 줘")
        await s.page.shows(css("question-choice"))
        [qid] = await s.page.attrs(css("question-answer"), "data-qid")
        assert await s.page.count(css("question-submit") + ":not(:disabled)") == 0  # 답이 없으면 보낼 수 없다
        value = None
        if button == "choice":
            value = (await s.page.texts(css("question-choice")))[0]
            await s.page.tap(css("question-choice"), value)
        elif button == "written":
            value = "직접 쓴 답"
            await s.page.type(css("question-answer"), value)
        await s.page.tap(css("question-skip" if value is None else "question-submit"))
        await s.only("POST", "/pending/[^/]+/respond", {"answers": {qid: value}})
        await s.page.gone(css("question-card"))
        await s.page.shows(TEXT, "알겠어요.")


# -- AC 10: 모델, 추론, 허용, 압축 -------------------------------------------------------------------------------------
def settings_path(s: Stage) -> str:
    return f"/topics/{s.topic}/agents/{HEAD}/settings"


async def saved_settings(s: Stage) -> dict[str, Any]:
    return await s.env.ok(await s.env.get(settings_path(s)))


AGENT, SHEET_BODY = css("sheet", name="agent"), ".sheet-body"
LEVELS = ("Low", "Medium", "High", "Max")
LEVEL = ".agent-level .agent-value"   # 막대 위의 글자. 고른 값이나 `High (기본)`이다
ROW = css("permission-option")
KEYS = {"Tab": 9, "ArrowLeft": 37, "ArrowUp": 38, "ArrowRight": 39, "ArrowDown": 40, "End": 35, "Home": 36, "Escape": 27}
SONNET = {"provider": "anthropic", "id": "claude-sonnet-5-2"}
LONG = {"provider": "anthropic", "id": "claude-sonnet-5-2-very-long-example-name-for-a-model-that-never-fits"}   # 규칙 밖의 ID는 그대로 보인다


def base_level(s: Stage, effort: str | None) -> None:
    """직원의 Hermes 기본 추론. None은 정하지 않은 것이다."""
    s.fake.profile_config[HEAD] = {"agent": {"reasoning_effort": effort}} if effort else {}


async def set_agent(s: Stage, **change: Any) -> None:
    """화면을 거치지 않고 바꾼다. 다른 기기에서 고른 것과 같고 `only`가 세지 않는다."""
    await s.env.ok(await s.env.put(settings_path(s), change))


def ready(effort: str | None = "high", *, refused: str | None = None, **change: Any) -> Callable[[Stage], Awaitable[None]]:
    """직원 기본 모델은 Opus 5.6이다. `refused`는 저장됐지만 직원이 쓰지 못한 항목이다(답 하나가 끝나야 드러난다)."""
    async def before(s: Stage) -> None:
        with_models(s)
        if change.get("model") == LONG:
            s.fake.models[HEAD].append(ModelOption("anthropic", LONG["id"], LONG["id"], 200000, "Anthropic", False, subscription_route=True))
        s.fake.main_models[HEAD] = ModelRef("anthropic", "claude-opus-5-6")
        base_level(s, effort)
        if change:
            await set_agent(s, **change)
        if refused:
            s.fake.apply_overrides = {refused: AppliedItem(applied=False, reason="모델이 지원하지 않음")}
            await answer(s)
    return before


async def view(page: Page, width: int, height: int = HEIGHT) -> None:
    await page.call("Emulation.setDeviceMetricsOverride", {"width": width, "height": height, "deviceScaleFactor": 3, "mobile": True})


async def finger(page: Page, kind: str, *point: float) -> None:
    await page._touch(f"touch{kind}", *point)


async def places(page: Page) -> list[tuple[float, float]]:
    """막대의 네 단계 가운데. 손잡이는 막대의 양 끝에서 반지름만큼 안쪽을 다닌다. 창이 다 열린 뒤에 잰다."""
    await page._point(".agent-bar")
    box = await page.box(".agent-bar")
    radius = box["height"] / 2
    return [(box["left"] + radius + (box["width"] - 2 * radius) * index / 3, box["top"] + radius) for index in range(4)]


async def colour(page: Page, x: float, y: float) -> tuple[int, int, int]:
    """화면에 실제로 그려진 점 하나의 색."""
    shot = await page.call("Page.captureScreenshot", {"format": "png", "clip": {"x": x, "y": y, "width": 1, "height": 1, "scale": 1}})
    data, at, packed = base64.b64decode(shot["data"]), 8, b""
    while at < len(data):
        length = struct.unpack(">I", data[at:at + 4])[0]
        if data[at + 4:at + 8] == b"IDAT":
            packed += data[at + 8:at + 8 + length]
        at += length + 12
    return tuple(zlib.decompress(packed)[1:4])  # 첫 화소는 어느 필터로 적어도 제 값이다


async def knobs(page: Page) -> list[str]:
    """흰 손잡이가 그려진 단계. 가운데의 점을 피해 위쪽을 본다."""
    return [level for level, (x, y) in zip(LEVELS, await places(page), strict=True) if min(await colour(page, x, y - 10)) > 240]


async def press_key(page: Page, key: str) -> None:
    for kind in ("keyDown", "keyUp"):
        await page.call("Input.dispatchKeyEvent", {"type": kind, "key": key, "code": key, "windowsVirtualKeyCode": KEYS[key]})


async def focused(page: Page) -> str | None:
    return await page.evaluate("document.activeElement?.dataset.testid ?? null")


async def reopen(s: Stage, shown: str, *, effort: str | None, level: str | None = None) -> None:
    """서버의 값을 바꾸고 창을 다시 연다. 창은 열 때 새로 읽는다."""
    if await s.page.count(AGENT):
        await close_sheet(s.page)
    base_level(s, effort)
    await set_agent(s, reasoning=level)
    await open_sheet(s.page, "setting-model", "agent")

    async def told() -> bool:
        return any(text == shown or text.startswith(shown + " · ") for text in await s.page.texts(LEVEL))
    await s.page.until(told, f"막대의 글자 {shown}")


async def rows_at(page: Page) -> list[float]:
    """막대와 허용 정도 네 줄의 위쪽."""
    return await page.evaluate(f"[...document.querySelectorAll({json.dumps('.agent-bar, ' + ROW)})].map((el) => el.getBoundingClientRect().top)")


async def checked(page: Page) -> list[str | None]:
    """허용 정도에서 체크가 보이는 줄."""
    return [value for value, isOn in await page.evaluate(
        f"[...document.querySelectorAll({json.dumps(ROW)})].map((el) => [el.dataset.value, el.querySelector('.setting-check').checkVisibility({{visibilityProperty: true}})])") if isOn]


@pytest.mark.parametrize("before, level, spoken", [
    (ready("medium", reasoning="High"), "High", ("Opus 5.6", "High", "Ask")),
    (ready("high"), "High", ("Opus 5.6", "High", "Ask")),
    (ready(None), "추론 기본", ("Opus 5.6", "Hermes 기본", "Ask")),
    (ready("high", permission="Plan"), "High", ("Opus 5.6", "High", "Plan (미적용)")),
    (ready("medium", refused="reasoning", reasoning="High"), "미적용", ("Opus 5.6", "High (미적용)", "Ask")),
    (ready("high", refused="model", model=SONNET), "미적용", ("Sonnet 5.2 (미적용)", "High", "Ask")),
], ids=["picked", "agent-default", "hermes-default", "plan", "refused-level", "refused-model"])
@async_test
async def test_ac10_the_chip_tells_the_model_and_the_level(browser, hermes_home, before, level, spoken):
    async with stage(browser, hermes_home, before=before) as s:
        chip = css("setting-model")
        want = f"{spoken[0].removesuffix(' (미적용)')} · {level}"

        async def told() -> bool:
            return await s.page.evaluate(f"document.querySelector({json.dumps(chip)}).textContent") == want
        await s.page.until(told, f"칩의 글자 {want}")
        [name] = await s.page.attrs(chip, "aria-label")
        model, reasoning, permission = name.split(", ")
        assert all(want in part for want, part in zip(spoken, (model, reasoning, permission), strict=True)), name
        assert name.count("(미적용)") == sum("(미적용)" in part for part in spoken)


@async_test
async def test_ac10_the_window_is_named_after_the_agent_and_saves_only_for_that_agent(browser, hermes_home):
    async with stage(browser, hermes_home) as s:
        await _recipients(s)  # 랜딩 페이지에서 담당 mira가 아닌 atlas에게 쓴다
        await open_sheet(s.page, "setting-model", "agent")
        assert await s.page.texts(".sheet-title") == ["Atlas 설정"]
        note = ".agent-note"
        assert await s.page.texts(note) == ["이 대화에서 이 직원에게만 적용돼요."]
        order = [css("agent-model"), ".agent-bar", *(css("permission-option", value=value) for value in ("Ask", "Accept edits", "Plan", "Bypass")), note]
        boxes = [await size(s.page, selector) for selector in order]
        assert all(above["bottom"] <= below["top"] for above, below in zip(boxes, boxes[1:]))
        await finger(s.page, "Start", *(await places(s.page))[1])
        await finger(s.page, "End")
        await s.only("PUT", f"/topics/{s.world.topic_id}/agents/atlas/settings", {"reasoning": "Medium"})
        await s.only("PUT", ".*/settings", None)


# 모델 목록 ----
@async_test
async def test_ac10_the_model_list_takes_the_place_of_the_settings(browser, hermes_home):
    async with on_scene(browser, hermes_home, "agent") as s:
        height = (await size(s.page, ".sheet-panel"))["height"]
        for turn in (1, 2):
            read = s.server.count("GET", API + "/models")
            await s.page.tap(css("agent-model"))
            await s.page.shows(css("model-option", value="anthropic/claude-sonnet-5-2"))
            await wait_for(lambda: s.server.count("GET", API + "/models") > read, 10)
            await asyncio.sleep(SETTLE)
            assert s.server.count("GET", API + "/models") == read + 1, f"{turn}번째로 연 목록"
            assert await focused(s.page) == "agent-back"
            assert await s.page.count(".agent-bar") == 0
            assert (await size(s.page, ".sheet-panel"))["height"] >= height - 0.5
            if turn == 2:
                await s.page.type(".setting-search", "sonnet")
                await s.page.gone(css("model-option", value="anthropic/claude-opus-5-6"))
                assert await s.page.count(css("model-option")) == 1
                assert (await size(s.page, ".sheet-panel"))["height"] >= height - 0.5
            await s.page.tap(css("agent-back"))
            await s.page.shows(css("agent-model"))
            assert await focused(s.page) == "agent-model"
            assert await s.page.count(css("model-option")) == 0
        await s.only("PUT", settings_path(s))


@async_test
async def test_ac10_picking_a_model_saves_it_once_and_returns_to_the_settings(browser, hermes_home):
    async with stage(browser, hermes_home, before=ready()) as s:
        await _agent_models(s)
        await s.page.tap(css("model-option", value="anthropic/claude-sonnet-5-2"))
        await s.page.shows(css("agent-model"), "Sonnet 5.2")
        await s.only("PUT", settings_path(s), {"model": SONNET})
        assert await s.page.count(AGENT) == 1 and await focused(s.page) == "agent-model"
        assert (await saved_settings(s))["model"]["value"]["id"] == "claude-sonnet-5-2"
        await s.page.tap(css("agent-model"))
        await s.page.shows(css("model-option", value="default"), "직원 기본값으로")
        await s.page.tap(css("model-option", value="default"))
        await s.page.shows(css("agent-model"), "Opus 5.6 (기본)")
        await s.only("PUT", settings_path(s), {"model": SONNET}, {"model": None})


@pytest.mark.parametrize("returned", [False, True], ids=["list", "back-in-settings"])
@async_test
async def test_ac10_escape_closes_the_window_at_once(browser, hermes_home, returned):
    async with on_scene(browser, hermes_home, "agent-models") as s:
        if returned:
            await s.page.tap(css("agent-back"))
            await s.page.shows(css("agent-model"))
        await press_key(s.page, "Escape")
        await s.page.gone(SHEET)


@async_test
async def test_ac10_the_last_model_can_be_reached_above_the_keyboard(browser, hermes_home):
    """검색칸을 누르면 키보드가 열려 보이는 높이가 준다. 열기 전의 높이를 붙들면 창의 아래가 화면 밖에 남는다."""
    names = "alpha bravo charlie delta echo foxtrot golf hotel india juliett kilo lima mike november".split()   # 이름이 달라야 `이전 모델`로 접히지 않는다

    async def many(s: Stage) -> None:
        s.fake.models[HEAD] = [ModelOption("anthropic", f"claude-{name}-5-2", f"Claude {name} 5.2", 200000, "Anthropic", name == "alpha",
                                           subscription_route=True) for name in names]
    async with stage(browser, hermes_home, before=many) as s:
        await _agent(s)
        await s.page.tap(css("agent-model"))
        last = css("model-option", value="anthropic/claude-november-5-2")
        await s.page.shows(last)
        assert len(await s.page.texts(css("model-option"))) == len(names)
        await view(s.page, WIDTH, 480)

        async def shrunk() -> bool:
            return (await size(s.page, ".sheet-panel"))["bottom"] <= 480.5
        await s.page.until(shrunk, "창이 줄어든 화면 안에 있음")
        await s.page.evaluate(f"(() => {{ const body = document.querySelector('{SHEET_BODY}'); body.scrollTop = body.scrollHeight; }})()")
        await asyncio.sleep(SETTLE)
        assert (await size(s.page, last))["bottom"] <= 480
        await s.page.tap(last)
        await s.only("PUT", settings_path(s), {"model": {"provider": "anthropic", "id": "claude-november-5-2"}})


@async_test
async def test_ac10_the_model_command_opens_the_list_and_back_leads_to_the_settings(browser, hermes_home):
    async with stage(browser, hermes_home, before=models) as s:
        await write(s.page, "/모델")
        await s.page.shows(css("model-option"))
        assert await s.page.texts(".sheet-title") == ["모델"]
        await s.page.tap(css("agent-back"))
        await s.page.shows(css("agent-model"))
        assert await focused(s.page) == "agent-model"
        [name] = await s.page.texts(".sheet-title")
        assert name.endswith(" 설정")


@pytest.mark.parametrize("width", [320, 393])
@pytest.mark.parametrize("picked", [SONNET, LONG], ids=["short", "long"])
@async_test
async def test_ac10_a_picked_model_never_widens_the_window(browser, hermes_home, picked, width):
    """모델을 직접 골라야 되돌리기 줄이 생긴다. 고르지 않은 상태로 재면 고치기 전에도 통과한다."""
    assert len(LONG["id"]) >= 50
    async with stage(browser, hermes_home, before=ready(model=picked), width=width) as s:
        await _agent(s)
        found = await s.page.evaluate(f"""(() => {{
            const row = document.querySelector('{css("agent-model")}');
            return [row.scrollWidth - row.clientWidth, row.lastElementChild.getBoundingClientRect().right - row.getBoundingClientRect().right];
        }})()""")
        assert found[0] <= 0 and found[1] <= 0, f"모델 줄의 넘침과 화살표 {found}"
        await s.page.tap(css("agent-model"))
        await s.page.shows(css("model-option", value="default"))
        await s.page.shows(css("model-option", value=f"anthropic/{picked['id']}"))
        found = await s.page.evaluate(f"""(() => {{
            const body = document.querySelector('{SHEET_BODY}'), rows = [...body.querySelectorAll('.setting-rows')].find((el) => el.checkVisibility());
            const edge = rows.getBoundingClientRect().right;
            const checks = [...body.querySelectorAll('.setting-check')].filter((el) => el.checkVisibility({{visibilityProperty: true}}));
            return {{content: body.scrollWidth, room: body.clientWidth, checks: checks.map((el) => el.getBoundingClientRect().right - edge)}};
        }})()""")
        print("넘침", found)
        assert len(found["checks"]) == 1
        assert found["content"] <= found["room"], found
        assert max(found["checks"]) <= 0, found


MANY = ("claude-opus-5-6", "claude-sonnet-5-2", "claude-haiku-5-5", "claude-fable-5-2", "claude-alpha-5", "claude-beta-5", "claude-gamma-5", "claude-delta-5")


@pytest.mark.parametrize("count, row", [(3, 1), (8, 4), (8, 5), (8, 6)], ids=["over-the-bar", "over-ask", "over-edits", "over-plan"])
@async_test
async def test_ac10_pressing_a_model_twice_changes_only_the_model(browser, hermes_home, count, row):
    """두 번째 누름은 목록이 사라진 자리에 나온 막대나 허용 줄에 닿는다."""
    async def before(s: Stage) -> None:
        await ready("low", permission="Bypass")(s)
        s.fake.models[HEAD] = [ModelOption("anthropic", name, name, 200000, "Anthropic", False, subscription_route=True) for name in MANY[:count]]
    async with stage(browser, hermes_home, before=before) as s:
        await _agent_models(s)
        chosen = css("model-option", value=f"anthropic/{MANY[row]}")
        point = await s.page._point(chosen)
        for _ in range(2):
            await finger(s.page, "Start", *point)
            await finger(s.page, "End")
            await asyncio.sleep(0.12)
        await s.page.shows(css("agent-model"))
        under = await s.page.evaluate("((x, y) => [...document.querySelectorAll('.agent-bar, .setting-row')].some((el) => {"
                                      " const box = el.getBoundingClientRect(); return box.top < y && y < box.bottom && box.left < x && x < box.right; }))(%s, %s)" % tuple(point))
        assert under, "두 번째 누름의 자리에 고를 것이 없다"
        await s.only("PUT", settings_path(s), {"model": {"provider": "anthropic", "id": MANY[row]}})
        assert await s.page.count(css("confirm")) == 0
        await s.page.tap(css("permission-option", value="Ask"))  # 잠깐 뒤에는 다시 눌린다
        await s.only("PUT", settings_path(s), None, {"permission": "Ask"})


@async_test
async def test_ac10_the_focus_ring_is_drawn_inside_the_cards(browser, hermes_home):
    """카드는 넘친 것을 자른다. 바깥에 그린 테두리는 보이지 않는다."""
    async with on_scene(browser, hermes_home, "agent") as s:
        for selector in (css("agent-model"), css("permission-option", value="Plan")):
            await press_key(s.page, "Tab")  # Tab을 쓰면 테두리를 그린다
            ring = await s.page.evaluate(f"""(() => {{
                const node = document.querySelector({json.dumps(selector)});
                node.focus();
                const {{outlineStyle, outlineWidth, outlineOffset}} = getComputedStyle(node);
                return [node.matches(':focus-visible'), outlineStyle, parseFloat(outlineWidth) + parseFloat(outlineOffset)];
            }})()""")
            assert ring[:2] == [True, "solid"] and ring[2] <= 0, ring


# 추론 막대 ----
@async_test
async def test_ac10_pressing_a_level_saves_it_once_even_where_the_knob_already_stands(browser, hermes_home):
    """기본이 Low면 손잡이는 이미 Low에 서 있다. 고르지 않은 것이므로 Low도 저장해야 한다."""
    async with stage(browser, hermes_home, before=ready("low")) as s:
        sent: list[dict[str, Any]] = []
        for index, level in enumerate(LEVELS):
            await reopen(s, "Low (기본)", effort="low")
            await finger(s.page, "Start", *(await places(s.page))[index])
            await finger(s.page, "End")
            sent.append({"reasoning": level})
            assert await s.only("PUT", settings_path(s), *sent) == sent
            await s.page.shows(LEVEL, level)
            assert await knobs(s.page) == [level]
            assert (await saved_settings(s))["reasoning"]["value"] == level


@async_test
async def test_ac10_the_agents_own_level_can_be_picked_but_the_picked_one_is_not_sent_again(browser, hermes_home):
    async with stage(browser, hermes_home, before=ready("high")) as s:
        await reopen(s, "High (기본)", effort="high")
        for _ in range(2):
            await finger(s.page, "Start", *(await places(s.page))[2])
            await finger(s.page, "End")
            assert await s.only("PUT", settings_path(s), None) == [{"reasoning": "High"}]


@async_test
async def test_ac10_sliding_away_and_back_saves_only_where_the_finger_left(browser, hermes_home):
    async with stage(browser, hermes_home, before=ready("low")) as s:
        await reopen(s, "Low (기본)", effort="low")
        at = await places(s.page)
        await finger(s.page, "Start", *at[0])
        for index in (1, 2, 1, 0):
            await finger(s.page, "Move", *at[index])
            await s.page.shows(LEVEL, LEVELS[index])
        await s.only("PUT", settings_path(s))
        await finger(s.page, "End")
        assert await s.only("PUT", settings_path(s), None) == [{"reasoning": "Low"}]


@async_test
async def test_ac10_a_value_from_elsewhere_does_not_move_the_knob_under_the_finger(browser, hermes_home):
    async with stage(browser, hermes_home, before=ready("low")) as s:
        await reopen(s, "Low (기본)", effort="low")
        at = await places(s.page)
        await finger(s.page, "Start", *at[0])
        await finger(s.page, "Move", *at[3])
        await s.page.shows(LEVEL, "Max")
        await set_agent(s, reasoning="Medium")
        s.server.cut_streams()
        await s.page.shows(css("setting-model"), "Medium", timeout=20)  # 새 값이 화면까지 왔다
        await asyncio.sleep(SETTLE)
        assert [text[:3] for text in await s.page.texts(LEVEL)] == ["Max"] and await knobs(s.page) == ["Max"]
        await finger(s.page, "End")
        assert await s.only("PUT", settings_path(s), None) == [{"reasoning": "Max"}]
        await s.page.shows(css("setting-model"), "Max")
        assert await knobs(s.page) == ["Max"]


@async_test
async def test_ac10_a_mouse_can_leave_the_bar_while_sliding(browser, hermes_home):
    """손가락과 달리 마우스는 막대가 붙잡아야 밖에서 떼어도 막대로 온다."""
    async with stage(browser, hermes_home, before=ready("low")) as s:
        await reopen(s, "Low (기본)", effort="low")
        at = await places(s.page)

        async def mouse(kind: str, x: float, y: float) -> None:
            await s.page.call("Input.dispatchMouseEvent", {
                "type": kind, "x": x, "y": y, "button": "left", "buttons": 0 if kind == "mouseReleased" else 1, "clickCount": 1})
        await mouse("mousePressed", *at[1])
        for kind, point in (("mouseMoved", at[2]), ("mouseMoved", (at[2][0], at[2][1] + 60)), ("mouseReleased", (at[2][0], at[2][1] + 60))):
            await mouse(kind, *point)
        await s.only("PUT", settings_path(s), {"reasoning": "High"})
        for kind in ("mousePressed", "mouseReleased"):
            await mouse(kind, *at[3])
        await s.only("PUT", settings_path(s), None, {"reasoning": "Max"})


@pytest.mark.parametrize("begin", [".agent-bar", css("permission-option", value="Plan")], ids=["level", "permission"])
@async_test
async def test_ac10_scrolling_the_window_saves_nothing(browser, hermes_home, begin):
    async with stage(browser, hermes_home, before=ready("low")) as s:
        await view(s.page, WIDTH, 480)
        await reopen(s, "Low (기본)", effort="low")
        x, y = (await places(s.page))[2] if begin == ".agent-bar" else await s.page._point(begin)
        top = f"document.querySelector('{SHEET_BODY}').scrollTop"
        start = await s.page.evaluate(top)  # 누를 자리를 재며 이미 조금 내려가 있을 수 있다
        await finger(s.page, "Start", x, y)
        for step in range(1, 13):
            await finger(s.page, "Move", x, y - 10 * step)
            await asyncio.sleep(0.02)
        await finger(s.page, "End")

        async def scrolled() -> bool:
            return await s.page.evaluate(top) > start + 40
        await s.page.until(scrolled, "창이 스크롤됨")
        await s.only("PUT", settings_path(s))
        assert await s.page.texts(LEVEL) == ["Low (기본)"]
        await s.page.evaluate(f"{top} = 0")
        assert await knobs(s.page) == ["Low"]
        assert await checked(s.page) == ["Ask"]


@async_test
async def test_ac10_sliding_down_onto_the_permissions_saves_only_the_level(browser, hermes_home):
    async with stage(browser, hermes_home, before=ready("low")) as s:
        await reopen(s, "Low (기본)", effort="low")
        at, bypass = await places(s.page), await s.page._point(css("permission-option", value="Bypass"))
        await finger(s.page, "Start", *at[0])
        for point in (at[1], at[2], at[3], (at[3][0], bypass[1])):
            await finger(s.page, "Move", *point)
        await finger(s.page, "End")
        assert await s.only("PUT", settings_path(s), None) == [{"reasoning": "Max"}]
        assert await s.page.count(css("confirm")) == 0 and await checked(s.page) == ["Ask"]


@pytest.mark.parametrize("effort, shown, picked, key, saved", [
    ("high", "High (기본)", None, "ArrowLeft", "Medium"), ("high", "High (기본)", None, "ArrowRight", "Max"),
    ("high", "High (기본)", None, "ArrowDown", "Medium"), ("high", "High (기본)", None, "ArrowUp", "Max"),
    ("high", "High (기본)", None, "Home", "Low"), ("high", "High (기본)", None, "End", "Max"),
    ("low", "Low (기본)", None, "ArrowLeft", "Low"), ("max", "Max (기본)", None, "ArrowRight", "Max"),
    ("xhigh", "Extra High (기본)", None, "ArrowLeft", "Low"), ("xhigh", "Extra High (기본)", None, "ArrowRight", "Low"),
    (None, "Hermes 기본", None, "ArrowLeft", "Low"), (None, "Hermes 기본", None, "ArrowRight", "Low"),
    ("high", "Low", "Low", "ArrowLeft", None), ("high", "Low", "Low", "ArrowRight", "Medium"),
])
@async_test
async def test_ac10_keys_move_the_level_by_one(browser, hermes_home, effort, shown, picked, key, saved):
    async with stage(browser, hermes_home, before=ready(effort)) as s:
        await reopen(s, shown, effort=effort, level=picked)
        await s.page.evaluate(f"document.querySelector('{css('agent-reasoning')}').focus()")
        await press_key(s.page, key)
        wanted = [{"reasoning": saved}] if saved else []
        assert await s.only("PUT", settings_path(s), *wanted) == wanted
        await s.page.shows(LEVEL, saved or picked)


@async_test
async def test_ac10_three_quick_keys_end_at_the_last_level(browser, hermes_home):
    """화면은 다음 프레임에 그려진다. 그려 둔 값에서 세면 세 번 눌러도 한 칸만 간다."""
    async with stage(browser, hermes_home, before=ready("high")) as s:
        await reopen(s, "Low", effort="high", level="Low")
        await s.page.evaluate(f"document.querySelector('{css('agent-reasoning')}').focus()")
        await asyncio.gather(*(press_key(s.page, "ArrowRight") for _ in range(3)))
        await wait_for(lambda: s.sent("PUT", settings_path(s))[-1:] == [{"reasoning": "Max"}], 10)
        await asyncio.sleep(SETTLE)
        assert s.sent("PUT", settings_path(s))[-1] == {"reasoning": "Max"}
        assert (await saved_settings(s))["reasoning"]["value"] == "Max"


@async_test
async def test_ac10_the_same_level_twice_at_once_is_sent_once(browser, hermes_home):
    """그려 둔 값과 견주면 다음 프레임 전의 두 번째 키가 한 번 더 보낸다."""
    async with stage(browser, hermes_home, before=ready("high")) as s:
        await reopen(s, "Low", effort="high", level="Low")
        await s.page.evaluate(f"document.querySelector('{css('agent-reasoning')}').focus()")
        await asyncio.gather(*(press_key(s.page, "End") for _ in range(2)))
        await s.only("PUT", settings_path(s), {"reasoning": "Max"})


@async_test
async def test_ac10_a_screen_reader_can_change_the_level_without_keys(browser, hermes_home):
    """화면 읽기는 키나 누름 없이 range의 값을 바꾼다."""
    async with stage(browser, hermes_home, before=ready("low")) as s:
        await reopen(s, "Low (기본)", effort="low")
        await s.page.evaluate(f"""(() => {{
            const range = document.querySelector('{css("agent-reasoning")}');
            range.value = '2';
            for (const type of ['input', 'change']) range.dispatchEvent(new Event(type, {{bubbles: true}}));
        }})()""")
        await s.only("PUT", settings_path(s), {"reasoning": "High"})
        await s.page.shows(LEVEL, "High")


@pytest.mark.parametrize("scheme", ["dark", "light"])
@async_test
async def test_ac10_an_unpicked_level_is_grey_and_an_unknown_one_has_no_knob(browser, hermes_home, scheme):
    async with stage(browser, hermes_home, before=ready("high")) as s:
        await s.page.color_scheme(scheme)

        async def track() -> list[tuple[int, int, int]]:
            """Low와 Medium 사이, High와 Max 사이의 막대 색."""
            at = await places(s.page)
            return [await colour(s.page, (at[left][0] + at[left + 1][0]) / 2, at[left][1] - 10) for left in (0, 2)]

        await reopen(s, "High (기본)", effort="high")
        assert await knobs(s.page) == ["High"]
        filled, empty = await track()
        assert max(filled) - min(filled) <= 30 and filled != empty, "고르지 않은 막대는 회색"
        for effort, shown in (("xhigh", "Extra High (기본)"), ("none", "추론 끔 (기본)"), (None, "Hermes 기본")):
            await reopen(s, shown, effort=effort)
            assert await s.page.texts(LEVEL) == [shown]
            assert set(await track()) == {empty}
            assert {await colour(s.page, x, y - 10) for x, y in await places(s.page)} == {empty}, f"{shown}에는 손잡이가 없음"
        await reopen(s, "High", effort="high", level="High")
        assert await knobs(s.page) == ["High"]
        red, green, blue = (await track())[0]
        assert green > red + 30 and green > blue + 30, "고른 막대는 초록"


@async_test
async def test_ac10_the_level_can_be_given_back_to_the_agent(browser, hermes_home):
    async with stage(browser, hermes_home, before=ready("high")) as s:
        reset = css("agent-reasoning-reset")
        await reopen(s, "High (기본)", effort="high")
        assert await s.page.count(reset) == 0 and "agent-reasoning-reset" not in await buttons(s.page, "body")
        await reopen(s, "Low", effort="high", level="Low")
        assert await s.page.texts(reset) == ["직원 기본값으로"]
        await s.page._point(reset)  # 창이 다 올라온 뒤에 잰다
        tall = await s.page.evaluate(f"""(() => {{
            const el = document.querySelector('{reset}'), box = el.getBoundingClientRect(), x = box.x + box.width / 2, y = box.y + box.height / 2;
            return [-21.5, 21.5].map((dy) => document.elementFromPoint(x, y + dy) === el);
        }})()""")
        assert tall == [True, True], "위아래로 43px이 모두 이 버튼"
        await s.page.tap(reset)
        assert await s.only("PUT", settings_path(s), None) == [{"reasoning": None}]
        assert await s.page.texts(LEVEL) == ["High (기본)"]
        assert await focused(s.page) == "agent-reasoning"
        assert await s.page.count(reset) == 0


# 허용 정도 ----
@async_test
async def test_ac10_permissions_are_saved_with_the_window_open(browser, hermes_home):
    async with on_scene(browser, hermes_home, "agent") as s:
        sent: list[dict[str, Any]] = []
        for value in ("Accept edits", "Plan", "Ask"):
            await s.page.tap(css("permission-option", value=value))
            sent.append({"permission": value})
            assert await s.only("PUT", settings_path(s), *sent) == sent
            assert await s.page.count(AGENT) == 1 and await checked(s.page) == [value]
            assert (await saved_settings(s))["permission"]["value"] == value
            marked = [text for text in await s.page.texts(ROW) if "(미적용)" in text]
            assert [text.splitlines()[0] for text in marked] == ([] if value == "Ask" else [f"{value} (미적용)"])


@pytest.mark.parametrize("current, agreed", [("Ask", True), ("Ask", False), ("Plan", False)])
@async_test
async def test_ac10_bypass_is_saved_only_after_the_question(browser, hermes_home, current, agreed):
    async with stage(browser, hermes_home, before=ready(permission=current)) as s:
        await _agent(s)
        await s.page.tap(css("permission-option", value="Bypass"))
        await s.page.shows(css("confirm"), "Bypass로 바꿀까요?")
        await s.only("PUT", settings_path(s))
        await s.page.tap(css("confirm-ok" if agreed else "confirm-cancel"))
        await s.page.gone(css("confirm"))
        await s.only("PUT", settings_path(s), *([{"permission": "Bypass"}] if agreed else []))
        assert await s.page.count(AGENT) == 1 and await checked(s.page) == ["Bypass" if agreed else current]


@async_test
async def test_ac10_nothing_can_be_picked_until_the_setting_is_read(browser, hermes_home):
    held: list[Any] = []

    async def slow(s: Stage) -> None:
        held.append(s.server.hold("GET", API + settings_path(s)))
    async with stage(browser, hermes_home, before=slow) as s:
        await open_sheet(s.page, "setting-model", "agent")
        assert await s.page.count(ROW + ":disabled") == 4
        row = await s.page.box(css("permission-option", value="Plan"))
        await s.page.shows(LEVEL, "미확인")
        assert await knobs(s.page) == [] and await s.page.count(css("agent-reasoning") + ":disabled") == 1
        for point in ((row["left"] + 100, row["top"] + 20), (await places(s.page))[0]):
            await finger(s.page, "Start", *point)
            await finger(s.page, "End")
        await s.only("PUT", settings_path(s))
        held[0].release()
        await s.page.gone(ROW + ":disabled")
        assert await checked(s.page) == ["Ask"]
        await finger(s.page, "Start", *(await places(s.page))[0])
        await finger(s.page, "End")
        await s.only("PUT", settings_path(s), {"reasoning": "Low"})


@pytest.mark.parametrize("refused, change, place, shown", [
    ("reasoning", {"reasoning": "High"}, LEVEL, "High (미적용)"), ("model", {"model": SONNET}, css("agent-model"), "Sonnet 5.2 (미적용)"),
], ids=["level", "model"])
@async_test
async def test_ac10_the_window_marks_what_was_saved_but_not_used(browser, hermes_home, refused, change, place, shown):
    async with stage(browser, hermes_home, before=ready("low", refused=refused, **change)) as s:
        await _agent(s)
        await s.page.shows(place, shown)
        [page] = await s.page.texts(f"{AGENT} .agent-page")
        assert page.count("(미적용)") == 1


# 오류와 안내 ----
@pytest.mark.parametrize("width", [320, 393])
@async_test
async def test_ac10_a_failed_save_is_told_in_both_places_and_the_values_return(browser, hermes_home, width):
    async with stage(browser, hermes_home, before=ready("low", reasoning="Medium"), width=width) as s:
        await _agent(s)
        at, rows = await places(s.page), await rows_at(s.page)
        room = await s.page.box(".agent-page > .setting-lines")
        assert room["height"] > 30, room  # 글이 없어도 두 줄 자리가 있다
        s.server.fail("PUT", API + settings_path(s), 503, BUSY, times=2)
        await finger(s.page, "Start", *at[3])
        await finger(s.page, "End")
        for place in (AGENT, ".composer-card"):
            await s.page.shows(f"{place} {css('setting-error')}", "설정을 저장하지 못했어요")
        reason, room = await s.page.box(f"{AGENT} {css('setting-error')}"), await s.page.box(".agent-page > .setting-lines")
        assert reason["top"] + reason["height"] <= room["top"] + room["height"], (reason, room)
        await s.page.shows(LEVEL, "Medium")
        assert await knobs(s.page) == ["Medium"] and await rows_at(s.page) == rows
        await s.page.tap(css("permission-option", value="Plan"))
        await s.only("PUT", settings_path(s), {"reasoning": "Max"}, {"permission": "Plan"})
        await s.page.shows(f"{AGENT} {css('setting-error')}", "설정을 저장하지 못했어요")
        assert await checked(s.page) == ["Ask"] and await rows_at(s.page) == rows


@pytest.mark.parametrize("width, height", [(320, 568), (HEIGHT, 393)], ids=["small", "landscape"])
@async_test
async def test_ac10_a_failed_save_is_seen_without_scrolling_on_a_low_screen(browser, hermes_home, width, height):
    async with stage(browser, hermes_home, before=ready("low", reasoning="Medium")) as s:
        await view(s.page, width, height)
        await _agent(s)
        s.server.fail("PUT", API + settings_path(s), 503, BUSY)
        await finger(s.page, "Start", *(await places(s.page))[3])
        await finger(s.page, "End")
        error = f"{AGENT} {css('setting-error')}"
        await s.page.shows(error, "설정을 저장하지 못했어요")
        found = await s.page.evaluate(f"""(() => {{
            const box = document.querySelector({json.dumps(error)}).getBoundingClientRect();
            const covers = (y) => Boolean(document.elementFromPoint(box.x + 20, y)?.closest('.setting-lines'));
            return [box.top, box.bottom, innerHeight, covers(box.bottom - 4), covers(innerHeight - 4)];
        }})()""")
        assert 0 < found[0] and found[1] <= found[2] and found[3:] == [True, True], found  # 아래로 다른 줄이 비치지 않는다


@pytest.mark.parametrize("width", [320, 393])
@async_test
async def test_ac10_a_change_while_answering_is_told_in_both_places_and_moves_nothing(browser, hermes_home, width):
    async with stage(browser, hermes_home, before=ready("low"), width=width) as s:
        await answering(s)
        await _agent(s)
        at, rows = await places(s.page), await rows_at(s.page)
        await finger(s.page, "Start", *at[2])
        await finger(s.page, "End")
        await s.only("PUT", settings_path(s), {"reasoning": "High"})
        for place in (AGENT, ".composer-card"):
            await s.page.shows(f"{place} {css('setting-notice')}", "다음 답부터 적용돼요")
        assert await rows_at(s.page) == rows
        # 안내가 있는 채로 실패하면 창에는 오류만 남는다
        s.server.fail("PUT", API + settings_path(s), 503, BUSY)
        await s.page.tap(css("permission-option", value="Plan"))
        await s.page.shows(f"{AGENT} {css('setting-error')}", "설정을 저장하지 못했어요")
        assert await s.page.count(f"{AGENT} {css('setting-notice')}") == 0
        assert await rows_at(s.page) == rows


# 자리 ----
@async_test
async def test_ac10_the_plus_list_has_only_the_file_and_the_past_chat(browser, hermes_home):
    async with on_scene(browser, hermes_home, "plus") as s:
        assert await s.page.texts(PLUS + " button") == ["파일 첨부", "지난 글 불러오기"]


@pytest.mark.parametrize("level, options", [
    ("High", {"reasoning": "High"}), ("Medium", {"reasoning": "Medium"}), ("추론 기본", {"effort": None}), ("Extra High", {"effort": "xhigh"}),
    ("미적용", {"reasoning": "High", "refused": "reasoning"}),
])
@async_test
async def test_ac10_the_level_is_never_cut_on_the_narrowest_screen(browser, hermes_home, level, options):
    async with stage(browser, hermes_home, before=ready(**options, model=LONG), width=320) as s:
        await answering(s)
        await s.page.type(INPUT, "이것도")
        await s.page.shows(SEND)
        await s.page.gone(STOP)
        await s.page.shows(css("setting-model"), level)
        found = await s.page.evaluate(f"""(() => {{
            const chip = document.querySelector('{css("setting-model")}');
            const text = [...chip.querySelectorAll('span')].find((el) => el.textContent === {json.dumps(level)});
            const [box, room, ring] = [text, chip, document.querySelector('{css("setting-context")}')].map((el) => el.getBoundingClientRect());
            return {{left: box.left - room.left, right: room.right - box.right, ring: ring.left - box.right, cut: text.scrollWidth - text.clientWidth,
                page: Math.max(document.documentElement.scrollWidth, document.querySelector('#app').scrollWidth) - innerWidth}};
        }})()""")
        print("칩", level, found)
        assert found["left"] >= 0 and found["right"] >= 0 and found["ring"] >= 0, found
        assert found["cut"] <= 0 and found["page"] <= 0, found


@pytest.mark.parametrize("many", [False, True], ids=["one", "many"])
@pytest.mark.parametrize("width", [320, 390])
@async_test
async def test_ac10_the_model_name_gives_way_before_the_level(browser, hermes_home, width, many):
    """가장 긴 수준에서도 이름만 줄어든다. 직원이 한 명이든 여럿이든, 쉴 때와 답하는 중 글을 쓸 때 모두 그렇다."""
    async def before(s: Stage) -> None:
        if many:  # 관제실에는 직원을 더할 수 없어 다른 프로젝트를 만든다
            s.project, s.topic = await new_topic(s.env, (HEAD, "mira"), HEAD, title="함께 하는 일")
        await ready("xhigh", model=LONG)(s)

    async with stage(browser, hermes_home, before=before, width=width) as s:
        if many:
            await open_drawer(s.page)
            await s.page.tap(css("topic-item"), "함께 하는 일")
        for busy in (False, True):
            if busy:
                await answering(s)
                await s.page.type(INPUT, "이것도")
                await s.page.shows(SEND)
                await s.page.gone(STOP)
            await s.page.shows(".composer-compact:not(.composer-solo)" if many else ".composer-compact.composer-solo")
            await s.page.shows(css("setting-model"), LONG["id"])
            await s.page.shows(css("setting-model"), "Extra High")
            found = await s.page.evaluate(f"""(() => {{
                const chip = document.querySelector('{css("setting-model")}');
                const [name, level] = ['.setting-label', '.setting-level'].map((part) => chip.querySelector(part));
                const [a, b, room, ring] = [name, level, chip, document.querySelector('{css("setting-context")}')].map((el) => el.getBoundingClientRect());
                return {{name: a.width, shortened: name.scrollWidth > name.clientWidth, cut: level.scrollWidth - level.clientWidth,
                    gap: b.left - a.right, right: room.right - b.right, ring: ring.left - room.right}};
            }})()""")
            print("이름", width, many, busy, found)
            await s.page.shot(f"level-{width}-{'many' if many else 'one'}-{'busy' if busy else 'idle'}")
            assert found["shortened"] and found["name"] >= 28, found  # 이름의 앞 글자와 줄임표는 남는다
            assert found["cut"] <= 0 and min(found["gap"], found["right"], found["ring"]) >= 0, found


@async_test
async def test_ac10_a_wide_screen_keeps_the_window_narrow_and_centred(browser, hermes_home):
    async with stage(browser, hermes_home, before=models, width=1024) as s:
        for arrange in (_agent, None):
            if arrange:
                await arrange(s)
            else:
                await s.page.tap(css("agent-model"))
                await s.page.shows(css("model-option"))
            left, right = await s.page.evaluate(f"""(() => {{
                const boxes = [...document.querySelectorAll('{SHEET_BODY} :is(button, input, p, .agent-bar)')].map((el) => el.getBoundingClientRect()).filter((box) => box.width > 0);
                return [Math.min(...boxes.map((box) => box.left)), Math.max(...boxes.map((box) => box.right))];
            }})()""")
            assert right - left <= 560
            assert left == pytest.approx(1024 - right, abs=1)


@async_test
async def test_ac10_context_compress_posts_once_and_cannot_overlap(browser, hermes_home):
    async with on_scene(browser, hermes_home, "context") as s:
        path = f"/topics/{s.topic}/agents/{HEAD}/compress"
        held = s.server.hold("POST", API + path)
        await s.page.tap(css("context-compress"))
        await asyncio.wait_for(held.reached.wait(), 10)
        await s.page.shows(css("context-compress"), "압축하는 중…")
        assert await s.page.count(css("context-compress") + ":not(:disabled)") == 0
        held.release()
        await s.page.shows(css("context-compress"), "대화 압축")
        await s.only("POST", path, None)
        assert len(s.fake.calls_of("compress")) == 1


@async_test
async def test_ac10_context_compress_is_refused_while_answering(browser, hermes_home):
    async with stage(browser, hermes_home) as s:
        await answering(s)
        await open_sheet(s.page, "setting-context", "context")
        await s.page.shows(f"{SHEET} {css('setting-error')}")
        assert await s.page.count(css("context-compress") + ":not(:disabled)") == 0
        await s.only("POST", f"/topics/{s.topic}/agents/{HEAD}/compress")


@async_test
async def test_ac10_busy_answer_from_the_server_is_told(browser, hermes_home):
    """맥에서 같은 세션을 쓰는 중이면 이 화면은 모르고 누른다."""
    async with on_scene(browser, hermes_home, "context") as s:
        s.server.fail("POST", f"{API}/topics/{s.topic}/agents/{HEAD}/compress", 409,
                      {"error": {"code": "agent_busy", "message": "시험용", "details": {}}})
        await s.page.tap(css("context-compress"))
        await s.page.shows(f"{SHEET} {css('setting-error')}")
        await s.only("POST", f"/topics/{s.topic}/agents/{HEAD}/compress", None)


# -- AC 11: 명령 ----------------------------------------------------------------------------------------------------
def opens(name: str) -> Callable[[Stage], Awaitable[None]]:
    async def check(s: Stage) -> None:
        await s.page.shows(css("sheet", name=name))
    return check


def _opens_agent(place: str) -> Callable[[Stage], Awaitable[None]]:
    """직원 설정 창의 설정(`agent-model`)이나 모델 목록(`agent-back`)이 바로 보인다."""
    async def check(s: Stage) -> None:
        await s.page.shows(f'{css("sheet", name="agent")} {css(place)}')
    return check


async def _stops(s: Stage) -> None:
    await s.only("POST", f"/topics/{s.topic}/interrupt", None)
    await s.page.shows(css("message-state", state="cancelled"))


async def _compresses(s: Stage) -> None:
    await s.only("POST", f"/topics/{s.topic}/agents/{HEAD}/compress", None)
    await s.page.shows(TOAST, "대화를 압축했어요.")


async def _copies(s: Stage) -> None:
    await s.page.shows(TOAST, "복사했어요")
    assert ANSWER in await _clipboard(s.page)


async def _opens_drawer(s: Stage) -> None:
    await s.page.shows(OPENED)
    await s.page.shows(css("project-item", project_id=s.world.project_id), "랜딩 페이지")


async def _calls(s: Stage) -> None:
    await connected(s)


async def _asks_archive(s: Stage) -> None:
    await s.page.shows(css("confirm"), "보관")
    await s.only("POST", f"/topics/{s.topic}/archive")


COMMANDS: dict[str, tuple[str, Callable[[Stage], Awaitable[None]]]] = {
    "new": ("새주제", opens("newtopic")), "project": ("프로젝트", _opens_drawer), "model": ("모델", _opens_agent("agent-back")),
    "effort": ("추론", _opens_agent("agent-model")), "permission": ("권한", _opens_agent("agent-model")), "stop": ("중지", _stops),
    "context": ("사용량", opens("context")), "compress": ("압축", _compresses), "rename": ("제목", opens("rename")),
    "copy": ("복사", _copies), "call": ("통화", _calls), "archive": ("보관", _asks_archive), "help": ("도움말", opens("help")),
    "skills": ("스킬", opens("skills")),
}


@pytest.mark.parametrize("language", ["korean", "english"])
@pytest.mark.parametrize("command", COMMANDS)
@async_test
async def test_ac11_command_runs_by_either_name(browser, hermes_home, command, language):
    name, check = COMMANDS[command]
    async with stage(browser, hermes_home, voice=True, before=skills) as s:
        await s.page.shows(TEXT, ANSWER)
        if command == "stop":
            await answering(s)
        before = len(s.sent("POST", f"/topics/{s.topic}/messages"))
        await write(s.page, "/" + (command if language == "english" else name))
        await check(s)
        assert await s.page.value(INPUT) == ""
        assert len(s.sent("POST", f"/topics/{s.topic}/messages")) == before


@async_test
async def test_ac11_command_menu_lists_every_command_and_runs_the_pressed_one(browser, hermes_home):
    async with stage(browser, hermes_home) as s:
        await s.page.type(INPUT, "/")
        await s.page.shows(css("menu", kind="command"))
        assert await s.page.attrs(css("menu-item"), "data-id") == list(COMMANDS)
        await s.page.tap(css("menu-item", id="model"))
        await s.page.shows(css("sheet", name="agent"))
        assert await s.page.value(INPUT) == ""


@async_test
async def test_ac11_help_lists_every_command(browser, hermes_home):
    async with on_scene(browser, hermes_home, "help") as s:
        assert await s.page.attrs(css("help-item"), "data-id") == list(COMMANDS)


@pytest.mark.parametrize("text", ["/usr/local 폴더를 봐 줘", "/압축 파일을 풀어 줘"])
@async_test
async def test_ac11_text_that_only_looks_like_a_command_is_sent_as_is(browser, hermes_home, text):
    async with stage(browser, hermes_home) as s:
        await write(s.page, text)
        await s.only("POST", f"/topics/{s.topic}/messages", {"text": text})
        await s.only("POST", f"/topics/{s.topic}/agents/{HEAD}/compress")
        await s.page.shows(TEXT, text)


@async_test
async def test_ac11_rename_command_takes_the_title(browser, hermes_home):
    async with stage(browser, hermes_home) as s:
        await write(s.page, "/제목 이번 주 정리")
        await s.only("PATCH", f"/topics/{s.topic}", {"title": "이번 주 정리"})
        await s.page.shows(css("topic-title"), "이번 주 정리")
        await s.only("POST", f"/topics/{s.topic}/messages")


@async_test
async def test_ac11_skill_item_inserts_a_sentence_and_only_enabled_ones_are_listed(browser, hermes_home):
    async with on_scene(browser, hermes_home, "skills") as s:
        assert await s.page.attrs(css("skill-item"), "data-id") == ["arxiv"]
        await s.page.tap(css("skill-item"))
        await s.page.gone(SHEET)
        assert await s.page.value(INPUT) == "arxiv 스킬을 써서 도와줘"
        await s.only("POST", f"/topics/{s.topic}/messages")


# -- AC 12: 한글 조합 ------------------------------------------------------------------------------------------------
async def compose_open(page: Page, selector: str, before: str, text: str) -> None:
    """`before`를 쓴 뒤 `text`를 조합하는 중에 멈춘다(확정하지 않는다)."""
    await page.type(selector, before)
    for end in range(1, len(text) + 1):
        await page.call("Input.imeSetComposition", {"text": text[:end], "selectionStart": end, "selectionEnd": end})

    async def written() -> bool:
        return await page.value(selector) == before + text

    await page.until(written, "조합 중인 글")


async def stays(page: Page, selector: str, value: str) -> None:
    """늦게 확정된 글자가 다시 들어오지 않는다."""
    assert await page.value(selector) == value
    await asyncio.sleep(SETTLE)
    assert await page.value(selector) == value


@async_test
async def test_ac12_composed_text_is_sent_once_and_whole(browser, hermes_home):
    async with stage(browser, hermes_home) as s:
        await s.page.compose(INPUT, ["ㅎ", "하", "한", "한ㄱ", "한그", "한글"], "한글")
        await s.page.tap(SEND)
        await s.only("POST", f"/topics/{s.topic}/messages", {"text": "한글"})
        await stays(s.page, INPUT, "")


@async_test
async def test_ac12_send_while_composing_loses_and_repeats_nothing(browser, hermes_home):
    async with stage(browser, hermes_home) as s:
        await compose_open(s.page, INPUT, "안녕 ", "하세요")
        await s.page.tap(SEND)
        await s.only("POST", f"/topics/{s.topic}/messages", {"text": "안녕 하세요"})
        await stays(s.page, INPUT, "")
        await s.page.type(INPUT, "다음 글")
        await stays(s.page, INPUT, "다음 글")


@async_test
async def test_ac12_mention_while_composing_replaces_only_the_typed_part(browser, hermes_home):
    async with stage(browser, hermes_home) as s:
        await open_topic(s, s.world.topic_id)
        await compose_open(s.page, INPUT, "안녕 @", "at")
        await s.page.tap(css("menu-item", id="atlas"))
        await stays(s.page, INPUT, "안녕 @atlas ")


@async_test
async def test_ac12_command_while_composing_leaves_no_letters(browser, hermes_home):
    async with stage(browser, hermes_home) as s:
        await compose_open(s.page, INPUT, "/", "모")
        await s.page.tap(css("menu-item", id="model"))
        await s.page.shows(css("sheet", name="agent"))
        await stays(s.page, INPUT, "")
        await s.only("POST", f"/topics/{s.topic}/messages")


@async_test
async def test_ac12_newtopic_send_while_composing_loses_and_repeats_nothing(browser, hermes_home):
    async with stage(browser, hermes_home) as s:
        await open_newtopic(s.page)
        await compose_open(s.page, css("newtopic-input"), "새로 ", "시작해")
        await s.page.tap(css("newtopic-send"))
        await s.only("POST", started(s), {"text": "새로 시작해"})
        await s.page.gone(SHEET)


# -- AC 13: 보안 입력 ------------------------------------------------------------------------------------------------
SECRET = "Example-9f3c-VALUE"


@async_test
async def test_ac13_secure_submit_sends_once_and_leaves_no_value(browser, hermes_home):
    async with stage(browser, hermes_home) as s:
        card = s.server.secure.add(s.topic, "text")
        await s.page.type(css("secure-input"), SECRET)
        await s.page.tap(css("secure-submit"))
        await s.only("POST", f"/secure-inputs/{card}", {"value": SECRET})
        assert s.server.secure.submitted == [{"value": SECRET}]
        await s.page.gone(css("secure-card"))
        await s.page.shows(css("secure-notice"), "입력을 확인했습니다.")
        assert SECRET not in await everything(s.page)
        assert SECRET not in json.dumps(await _messages(s), ensure_ascii=False)


@async_test
async def test_ac13_lost_answer_is_not_sent_again(browser, hermes_home):
    async with stage(browser, hermes_home) as s:
        card = s.server.secure.add(s.topic, "text")
        s.server.secure.next_result("drop")
        await s.page.type(css("secure-input"), SECRET)
        await s.page.tap(css("secure-submit"))
        await s.page.shows(css("secure-notice"), "결과 불명")
        polls = len(s.sent("GET", f"/topics/{s.topic}/secure-inputs"))
        await wait_for(lambda: len(s.sent("GET", f"/topics/{s.topic}/secure-inputs")) >= polls + 2, 10)  # 앱이 목록을 두 번 더 읽었다
        await s.only("POST", f"/secure-inputs/{card}", {"value": SECRET})
        assert SECRET not in await everything(s.page)


@async_test
async def test_ac13_undelivered_value_is_cleared_and_can_be_typed_again(browser, hermes_home):
    """서버가 형식을 받지 않아 아무것도 하지 않은 때. 카드는 남지만 값은 남지 않는다."""
    async with stage(browser, hermes_home) as s:
        card = s.server.secure.add(s.topic, "text")
        s.server.fail("POST", f"{API}/secure-inputs/{card}", 400,
                      {"error": {"code": "invalid_request", "message": "시험용 거절", "details": {}}})
        await s.page.type(css("secure-input"), SECRET)
        await s.page.tap(css("secure-submit"))
        await s.page.shows("#secure", "전달되지 않았습니다")
        assert await s.page.value(css("secure-input")) == "" and SECRET not in await everything(s.page)
        await s.only("POST", f"/secure-inputs/{card}", {"value": SECRET})  # 저절로 다시 보내지 않는다
        await s.page.type(css("secure-input"), SECRET)
        await s.page.tap(css("secure-submit"))
        await s.page.gone(css("secure-card"))
        assert s.server.secure.submitted == [{"value": SECRET}]


@async_test
async def test_ac13_secure_cancel_cancels_once_and_submits_nothing(browser, hermes_home):
    async with stage(browser, hermes_home) as s:
        card = s.server.secure.add(s.topic, "text")
        await s.page.type(css("secure-input"), SECRET)
        await s.page.tap(css("secure-cancel"))
        await s.only("POST", f"/secure-inputs/{card}/cancel", None)
        await s.page.shows(css("secure-notice"), "요청을 취소했습니다.")
        assert (s.server.secure.cancelled, s.server.secure.submitted) == ([card], [])
        assert SECRET not in await everything(s.page)


@async_test
async def test_ac13_keypad_keys_build_the_value(browser, hermes_home):
    async with stage(browser, hermes_home) as s:
        s.server.secure.add(s.topic, "keypad")
        for key in ("1", "0", "7", "delete", "9"):
            await s.page.tap(css("secure-key", key=key))
        await s.page.tap(css("secure-submit"))
        await s.page.gone(css("secure-card"))
        assert s.server.secure.submitted == [{"value": "109"}]


@async_test
async def test_ac13_picture_keys_are_sent_in_the_picked_order(browser, hermes_home):
    async with stage(browser, hermes_home) as s:
        card = s.server.secure.add(s.topic, "picture")
        await s.page.shows(css("secure-picture"))
        keys = (await s.page.evaluate(f"fetch('{API}/secure-inputs/{card}/picture').then((r) => r.json())"))["keys"]
        places = {(key["row"], key["column"]): key["id"] for key in keys}
        picks = [(0, 0), (2, 1), (3, 1), (1, 2), (0, 0), (2, 0)]
        box = await s.page.box(css("secure-picture"))
        for row, column in [*picks, (1, 1)]:  # 여섯 개를 고른 뒤의 누름은 세지 않는다
            point = {"x": box["x"] + 26 + column * 58, "y": box["y"] + 20 + row * 46}  # 칸 52×40, 간격 6
            await s.page.call("Input.dispatchTouchEvent", {"type": "touchStart", "touchPoints": [point]})
            await s.page.call("Input.dispatchTouchEvent", {"type": "touchEnd", "touchPoints": []})
        await s.page.tap(css("secure-submit"))
        await s.page.gone(css("secure-card"))
        assert s.server.secure.submitted == [{"keys": [places[pick] for pick in picks]}]


@async_test
async def test_ac13_secure_done_finishes_the_waiting_card(browser, hermes_home):
    async with stage(browser, hermes_home) as s:
        card = s.server.secure.add(s.topic, "wait")
        await s.page.tap(css("secure-done"))
        await s.only("POST", f"/secure-inputs/{card}", {"action": "done"})
        await s.page.gone(css("secure-card"))


@async_test
async def test_ac13_screen_is_not_read_before_secure_open(browser, hermes_home):
    async with stage(browser, hermes_home) as s:
        card = s.server.secure.add(s.topic, "screen")
        await s.page.shows(css("secure-open"))
        await asyncio.sleep(ABSENT)
        assert s.sent("GET", f"/secure-inputs/{card}/screen") == []
        await s.page.tap(css("secure-open"))
        await wait_for(lambda: len(s.sent("GET", f"/secure-inputs/{card}/screen")) >= 2, ABSENT)
        await s.page.shows(css("screen-view", state="live"))


async def touch_screen(s: Stage) -> None:
    """그림을 새로 읽는 사이의 누름은 앱이 보내지 않고 알린다(가짜 화면은 읽을 때마다 다른 그림이다). 그때만 다시 누른다."""
    async def settled() -> bool:
        return bool(s.server.secure.screen_inputs) or await s.page.count(css("screen-error")) == 1

    for _ in range(10):
        await s.page.tap(css("screen-canvas"))
        await asyncio.sleep(SETTLE)
        await s.page.until(settled, "보냈거나, 보내지 않았다고 알림")
        if s.server.secure.screen_inputs:
            return
    raise AssertionError("열 번을 눌러도 화면에 전해지지 않았다")


@pytest.mark.parametrize("action", ["touch", "scroll", "key", "send"])
@async_test
async def test_ac13_screen_input_is_sent_once(browser, hermes_home, action):
    async with on_scene(browser, hermes_home, "screen") as s:
        if action == "touch":
            await touch_screen(s)
        elif action == "scroll":
            await s.page.swipe(css("screen-canvas"), 0, -100)
        elif action == "key":
            await s.page.tap(css("screen-key", key="Tab"))
        else:
            await s.page.tap(css("screen-send"))
        [body] = await s.only("POST", "/secure-inputs/[^/]+/screen", None)
        assert s.server.secure.screen_inputs == [body] and body.pop("frame_id")
        if action == "touch":
            assert body == {"x": pytest.approx(0.5, abs=0.01), "y": pytest.approx(0.5, abs=0.01)}  # 그림 안의 비율
        elif action == "scroll":
            assert set(body) == {"x", "y", "scroll"} and body["scroll"] > 0  # 손가락을 올리면 화면은 내려간다
        else:
            assert body == ({"key": "Tab"} if action == "key" else {"text": "글자"})
        assert await s.page.value(css("screen-text")) == ("" if action == "send" else "글자")


@async_test
async def test_ac13_screen_text_keeps_every_line_and_a_refused_one_stays(browser, hermes_home):
    """W-01: 보낼 수 없는 글은 이유를 보이고 입력칸에 남는다."""
    field, posts = css("screen-text"), "/secure-inputs/[^/]+/screen"
    async with stage(browser, hermes_home) as s:
        await _secure_screen(s)
        await s.page.tap(css("secure-open"))
        await s.page.shows(css("screen-view", state="live"))
        await s.page.type(field, "가" * 2001)
        await s.page.tap(css("screen-send"))
        await s.page.shows(css("screen-error"), "2,000자까지")
        await stays(s.page, field, "가" * 2001)
        assert s.sent("POST", posts) == []

        await s.page.evaluate(f"document.querySelector({json.dumps(field)}).select()")
        text = "가" * 65 + "\n\t둘째 줄"
        await s.page.call("Input.insertText", {"text": text})
        height = (await size(s.page, field))["height"]
        await s.page.tap(css("screen-send"))
        await s.only("POST", posts, {"text": text})
        await stays(s.page, field, "")
        await s.page.gone(css("screen-error"))
        assert (await size(s.page, field))["height"] == 44 < height <= 88  # 세 줄까지 커지고, 보내면 한 줄로 돌아온다


@async_test
async def test_ac13_screen_send_while_composing_loses_and_repeats_nothing(browser, hermes_home):
    async with stage(browser, hermes_home) as s:
        await _secure_screen(s)
        await s.page.tap(css("secure-open"))
        await s.page.shows(css("screen-view", state="live"))
        await compose_open(s.page, css("screen-text"), "안녕 ", "하세요")
        await s.page.tap(css("screen-send"))
        await s.only("POST", "/secure-inputs/[^/]+/screen", {"text": "안녕 하세요"})
        await stays(s.page, css("screen-text"), "")


@async_test
async def test_ac13_screen_done_uses_the_same_control_as_every_read(browser, hermes_home):
    async with on_scene(browser, hermes_home, "screen") as s:
        secure = s.server.secure
        await wait_for(lambda: len(secure.controls) >= 2)
        await s.page.tap(css("screen-key", key="Enter"))
        await wait_for(lambda: len(secure.screen_inputs) == 1)
        await s.page.shows(css("screen-view", state="live"))
        await s.page.tap(css("screen-done"))
        await s.only("POST", "/secure-inputs/[^/]+", {"action": "done"})
        assert secure.submitted == [{"action": "done"}]
        [done] = [r for r in s.server.requests if r.method == "POST" and re.fullmatch(API + "/secure-inputs/[^/]+", r.path)]
        assert done.status == 200
        assert len(set(secure.controls)) == 1 and re.fullmatch("[0-9a-f]{64}", secure.controls[0])
        await s.page.gone(SHEET)


@async_test
async def test_ac13_reopened_screen_keeps_its_control(browser, hermes_home):
    async with on_scene(browser, hermes_home, "screen") as s:
        await s.page.tap(css("screen-close"))
        await s.page.gone(SHEET)
        before = len(s.server.secure.controls)
        await s.page.tap(css("secure-open"))
        await s.page.shows(css("screen-view", state="live"))
        await wait_for(lambda: len(s.server.secure.controls) >= before + 2)
        assert len(set(s.server.secure.controls)) == 1
        reads = [r.status for r in s.server.requests if r.method == "GET" and r.path.endswith("/screen")]
        assert set(reads) <= {200, None} and reads.count(200) >= 2


@async_test
async def test_ac13_screen_approve_confirms_the_new_address_once(browser, hermes_home):
    async with stage(browser, hermes_home) as s:
        card = s.server.secure.add(s.topic, "screen")
        await s.page.tap(css("secure-open"))
        await s.page.shows(css("screen-view", state="live"))
        number = s.server.secure.confirm(card, "https://login.example.com")
        await s.page.shows(css("screen-view", state="confirm"), "https://login.example.com")
        assert s.server.secure.screen_inputs == []
        await s.page.tap(css("screen-approve"))
        await s.only("POST", f"/secure-inputs/{card}/screen", {"confirmation_id": number})
        await s.page.shows(css("screen-view", state="live"))
        await s.page.shows(css("screen-origin"), "https://login.example.com")


# -- AC 14: 통화 ----------------------------------------------------------------------------------------------------
@async_test
async def test_ac14_voice_call_connects_once_after_the_gate(browser, hermes_home):
    async with stage(browser, hermes_home, voice=True) as s:
        await call(s)
        [session] = s.server.voice.sessions
        assert session["profile"] == HEAD and session["sdp"]
        assert len(await s.page.evaluate("window.__answers")) == 1
        assert (await s.page.voice_state())["peers"] == 1 and await mics(s.page) == 1
        await call_topic(s)
        await s.page.shows(css("voice-bar", phase="listening"))


@pytest.mark.parametrize("gate", ["not-enabled", "other-account", "old-hermes", "moved-account", "other-protocol"])
@async_test
async def test_ac14_voice_call_is_blocked_without_the_subscription(browser, hermes_home, gate):
    """관문이 하나라도 어긋나면 받은 SDP를 쓰지 않고 마이크도 남기지 않는다."""
    async with stage(browser, hermes_home, voice="off" if gate == "not-enabled" else True) as s:
        voice, asked = s.server.voice, 0
        if gate == "other-account":
            voice.status = {**voice.status, "engines": {"gpt-live": {**voice.status["engines"]["gpt-live"], "auth": "api_key"}}}
        elif gate == "old-hermes":
            s.server.hermes_version = "1.0.3"
        elif gate == "moved-account":
            voice.session, asked = {**voice.session, "auth_fallback": {"from": "subscription", "to": "api_key"}}, 1
        elif gate == "other-protocol":
            voice.session, asked = {**voice.session, "protocol": "live"}, 1
        await s.page.tap(css("voice-call"))
        phase = "failed" if gate in ("other-account", "moved-account", "other-protocol") else "needsSetup"
        await s.page.shows(css("voice-bar", phase=phase), "요금 보호" if phase == "failed" else None)
        await closed_mic(s.page)
        await asyncio.sleep(SETTLE)
        assert len(voice.sessions) == asked
        assert await s.page.evaluate("window.__answers") == []


@async_test
async def test_ac14_voice_enable_turns_it_on_once_and_calls(browser, hermes_home):
    async with on_scene(browser, hermes_home, "voice-off") as s:
        await s.page.shows(css("voice-enable"))
        await s.only("PUT", "/head/voice")
        assert await mics(s.page) == 0
        await s.page.tap(css("voice-enable"))
        await connected(s)
        await s.only("PUT", "/head/voice", None)


@async_test
async def test_ac14_voice_hangup_closes_the_mic_and_lets_the_screen_sleep(browser, hermes_home):
    async with stage(browser, hermes_home, voice=True) as s:
        await call(s)
        assert await s.page.evaluate("window.__locks") == 1
        await s.page.tap(css("voice-hangup"))
        await closed_mic(s.page)

        async def released() -> bool:
            return (await s.page.voice_state())["peers"] == 0 and await s.page.evaluate("window.__locks") == 0

        await s.page.until(released, "연결 0개, 화면 켜 두기 0개", 2)
        await s.page.shows(css("voice-call"))


@async_test
async def test_ac14_second_call_works_after_hanging_up(browser, hermes_home):
    async with on_scene(browser, hermes_home, "voice-ended") as s:
        await s.page.tap(css("voice-again"))
        await connected(s, 2)
        await s.page.shows(css("voice-bar", phase="listening"))
        assert await mics(s.page) == 1
        assert len(s.rows("SELECT id FROM topics WHERE title LIKE '음성대화%'")) == 1  # 오늘의 음성 주제를 다시 쓴다


@async_test
async def test_ac14_voice_mute_turns_the_track_off_and_on(browser, hermes_home):
    async with on_scene(browser, hermes_home, "voice-listening") as s:
        mute = f"{BAR} {css('voice-mute')}"

        async def expect(enabled: bool) -> None:
            async def check() -> bool:
                return await s.page.voice_microphones() == [enabled]
            await s.page.until(check, f"마이크 소리 {enabled}")

        await expect(True)
        await s.page.tap(mute)
        await expect(False)
        await s.page.shows(BAR, "음소거됨")
        await s.page.tap(mute)
        await expect(True)


@async_test
async def test_ac14_spoken_request_reaches_the_head_once(browser, hermes_home):
    async with on_scene(browser, hermes_home, "voice-listening") as s:
        [topic] = s.rows("SELECT id FROM topics WHERE title LIKE '음성대화%'")
        gate = await thinking(s)
        [body] = await s.only("POST", f"/topics/{topic['id']}/messages", {"text": "회의가 몇 시야?"})
        assert body["voice"]["route"] != "deep"
        gate.open()
        await s.page.shows(TEXT, "회의는 두 시예요.")


@async_test
async def test_ac14_voice_deep_marks_only_the_next_request(browser, hermes_home):
    async with on_scene(browser, hermes_home, "voice-listening") as s:
        [topic] = s.rows("SELECT id FROM topics WHERE title LIKE '음성대화%'")
        await s.page.tap(css("voice-deep"))
        await s.page.shows(css("voice-deep") + '[aria-pressed="true"]')
        await s.only("POST", f"/topics/{topic['id']}/messages")
        gate = await thinking(s)
        [body] = await s.only("POST", f"/topics/{topic['id']}/messages", {"text": "회의가 몇 시야?"})
        assert body["voice"]["route"] == "deep"
        gate.open()
        await s.page.shows(css("message-deep"))
        await s.page.shows(css("voice-deep") + '[aria-pressed="false"]')


@async_test
async def test_ac14_voice_cancel_interrupts_only_the_head(browser, hermes_home):
    async with on_scene(browser, hermes_home, "voice-thinking-deep") as s:
        [topic] = s.rows("SELECT id FROM topics WHERE title LIKE '음성대화%'")
        await s.page.tap(css("voice-cancel"))
        await s.only("POST", f"/topics/{topic['id']}/interrupt", {"profiles": [HEAD]})
        await s.page.shows(css("voice-bar", phase="listening"))
        assert await mics(s.page) == 1  # 답만 멈추고 통화는 이어진다


@async_test
async def test_ac14_voice_skip_stops_the_speech_but_not_the_call(browser, hermes_home):
    """소리가 계속 와도 더는 말하는 중이 아니다. 답을 취소하지는 않는다."""
    async with on_scene(browser, hermes_home, "voice-speaking") as s:
        await s.page.tap(css("voice-skip"))
        await s.page.gone(css("voice-bar", phase="speaking"))
        await s.only("POST", "/topics/[^/]+/interrupt")
        assert await mics(s.page) == 1
        await s.page.shows(TEXT, "회의는 두 시예요.")


@async_test
async def test_ac14_leaving_the_app_closes_the_mic(browser, hermes_home):
    async with on_scene(browser, hermes_home, "voice-listening") as s:
        await s.page.hide()
        await closed_mic(s.page)
        await s.page.show()
        await s.page.shows(css("voice-ended", reason="screenLocked"))
        assert len(s.server.voice.sessions) == 1  # 저절로 다시 걸지 않는다


@pytest.mark.parametrize("found", ["by-itself", "at-the-next-request"])
@async_test
async def test_ac14_changing_the_head_closes_the_mic(browser, hermes_home, found):
    async with on_scene(browser, hermes_home, "voice-listening") as s:
        [topic] = s.rows("SELECT id FROM topics WHERE title LIKE '음성대화%'")
        await change_head(s)
        if found == "at-the-next-request":
            await say(s, "회의가 몇 시야?")
        await closed_mic(s.page, 40 if found == "by-itself" else 8)  # 통화 중에는 30초마다 헤드를 확인한다
        await s.only("POST", f"/topics/{topic['id']}/messages")


# -- AC 16: 알림 ----------------------------------------------------------------------------------------------------
KINDS = {
    "approval": "허락이 필요해요", "question": "질문이 있어요", "completed": "답이 끝났어요", "failed": "답하지 못했어요",
}


async def cause(s: Stage, kind: str) -> None:
    steps = {"approval": [Approval(request_id="req_push"), Complete()], "question": [Question(request_id="srv_push"), Complete()],
             "completed": [Complete(text=ANSWER)], "failed": [Complete(status="error", error="시험용 오류")]}[kind]
    s.fake.script(HEAD, *steps)
    await send(s.env, s.topic, "알림을 일으키는 글")


@pytest.mark.parametrize("kind", KINDS)
@async_test
async def test_ac16_hidden_phone_gets_each_kind_once(browser, hermes_home, kind):
    """숨은 기기의 대조군이기도 하다: 알림은 `ABSENT` 안에 온다."""
    async with stage(browser, hermes_home, push="on") as s:
        await hide(s.page, s.server)
        await cause(s, kind)
        await s.server.apple.wait(1, ABSENT)
        await asyncio.sleep(ABSENT)
        [sent] = s.server.apple.sent
        flight = (await s.env.ok(await s.env.get(f"/topics/{s.topic}")))["flight_code"]
        assert sent.payload["title"] == f"{HEAD} · {KINDS[kind]}"
        assert sent.payload["body"] == (flight if kind in ("approval", "question") else "대화를 열어 확인하세요")
        for private in (ANSWER, "오늘 할 일", "알림을 일으키는 글", "rm -rf"):
            assert private not in json.dumps(sent.payload, ensure_ascii=False)
        await s.page.show()


@pytest.mark.parametrize("since", ["long-on", "just-on"])
@async_test
async def test_ac16_visible_app_gets_no_push(browser, hermes_home, since):
    """서버는 보이는 기기의 알림을 다음 보임 알리기까지 붙잡는다. 답 뒤에도 보인다고 알리고, 숨긴 것까지 알린 뒤에 센다."""
    async with stage(browser, hermes_home, push="ready" if since == "just-on" else "on") as s:
        if since == "just-on":
            await open_notify(s.page)
            await s.page.tap(css("notify-enable"))
            await wait_for(lambda: len(devices(s.server)) == 1)
        await answer(s, "보는 동안의 답이에요.")
        assert s.server.apple.sent == []
        if since == "just-on":
            await s.page.shows(css("notify-state", state="on"))
        seen = told(s.server, True)
        await s.page.evaluate("document.dispatchEvent(new Event('visibilitychange'))")  # 25초마다의 알리기를 앞당긴다
        await wait_for(lambda: told(s.server, True) > seen)
        await hide(s.page, s.server)
        await asyncio.sleep(ABSENT)
        assert s.server.apple.sent == []
        await s.page.show()


@async_test
async def test_ac16_visible_app_shows_a_banner_that_opens_the_topic(browser, hermes_home):
    async with stage(browser, hermes_home, push="on") as s:
        await answer(s, topic=s.world.topic_id, profile="mira")
        await s.page.shows(css("banner", kind="completed"), "mira · 답이 끝났어요")
        await s.page.tap(css("banner-open"))
        await s.page.gone(css("banner"))
        await s.page.shows(css("topic-title"), "주간 계획")


@pytest.mark.parametrize("over", ["notify-sheet", "artifact"])
@async_test
async def test_ac16_pressed_notification_opens_the_topic_without_reloading(browser, hermes_home, over):
    async with stage(browser, hermes_home, push="on", before=artifact) as s:
        page = s.page
        if over == "artifact":
            await page.tap(css("artifact-chip", state="saved"))
            await page.shows(css("artifact-view"))
        else:
            await open_notify(page)
        await page.evaluate("window.__same_page = true")
        await hide(page, s.server)
        await answer(s, topic=s.world.topic_id, profile="mira")
        [sent] = await s.server.apple.wait(1)
        await page.push(sent.payload)
        [shown] = await page.notifications()
        assert (shown["title"], shown["body"]) == ("mira · 답이 끝났어요", "대화를 열어 확인하세요")
        await page.show()
        await page.press_notification(shown["tag"])
        await page.gone(SHEET)
        await page.gone(DRAWER)
        await page.gone(css("artifact-view"))
        await page.shows(css("topic-title"), "주간 계획")
        await page.shows(TEXT, WEEK_ANSWER)
        assert await page.evaluate("window.__same_page") is True


@async_test
async def test_ac16_notify_test_arrives_even_while_the_app_is_visible(browser, hermes_home):
    async with on_scene(browser, hermes_home, "notify-on") as s:
        await s.page.tap(css("notify-test"))
        [sent] = await s.server.apple.wait(1)
        assert sent.payload["title"] == "HEJO · 시험 알림"
        await s.only("POST", "/push/test", None)
        assert len(s.server.apple.sent) == 1
        await s.page.shows(css("notify-result"), "시험 알림을 보냈어요.")
        await s.page.push(sent.payload)
        assert [item["title"] for item in await s.page.notifications()] == ["HEJO · 시험 알림"]


@pytest.mark.parametrize(("status", "why"), [(0, "연결하지 못했어요"), (503, "연결하지 못했어요"), (400, "받지 않았어요")])
@async_test
async def test_ac16_failed_notify_test_tells_why_and_stays_on(browser, hermes_home, status, why):
    async with on_scene(browser, hermes_home, "notify-on") as s:
        s.server.apple.reply(status)
        await s.page.tap(css("notify-test"))
        await s.page.shows(css("notify-result"), why)
        await s.only("POST", "/push/test", None)
        assert len(s.server.apple.sent) == 1 and len(devices(s.server)) == 1
        assert await s.page.count(css("notify-state", state="on")) == 1


@async_test
async def test_ac16_notify_test_turns_off_a_phone_that_apple_no_longer_knows(browser, hermes_home):
    async with on_scene(browser, hermes_home, "notify-on") as s:
        s.server.apple.reply(410)
        await s.page.tap(css("notify-test"))
        await shows_off(s.page)
        assert devices(s.server) == [] and enables(s.server) == 1


@async_test
async def test_ac16_notify_enable_registers_once_with_the_server_key(browser, hermes_home):
    async with on_scene(browser, hermes_home, "notify-off") as s:
        assert await s.page.device_subscription() is None
        await s.page.tap(css("notify-enable"))
        await s.page.shows(css("notify-state", state="on"))
        endpoint = await s.page.device_subscription()
        await s.only("PUT", "/push/subscription", {"endpoint": endpoint, "kinds": list(KINDS)})
        assert devices(s.server) == [endpoint]
        assert await device_key(s.page) == await server_key(s)


@pytest.mark.parametrize("denied", ["before", "when-asked"])
@async_test
async def test_ac16_denied_permission_registers_nothing_and_tells_how(browser, hermes_home, denied):
    async with stage(browser, hermes_home, push="ready", permission="denied" if denied == "before" else "refuse") as s:
        await open_notify(s.page)
        if denied == "when-asked":
            await s.page.tap(css("notify-enable"))
        await s.page.shows(css("notify-state", state="denied"), "설정 앱의 알림")
        await s.only("PUT", "/push/subscription")
        assert await s.page.count(css("notify-enable")) == 0
        assert devices(s.server) == [] and await s.page.device_subscription() is None


@async_test
async def test_ac16_notify_kind_is_saved_once_and_kept_when_reopened(browser, hermes_home):
    async with on_scene(browser, hermes_home, "notify-on") as s:
        kind = css("notify-kind", kind="completed")
        assert await s.page.attrs(kind, "aria-checked") == ["true"]
        await s.page.tap(kind)
        kept = [name for name in KINDS if name != "completed"]
        first, change = await s.only("PUT", "/push/subscription", {"kinds": list(KINDS)}, {"kinds": kept})
        assert "gate" not in change and change["id"]
        await s.page.goto("about:blank")
        await s.page.goto(s.server.url)
        await live(s.page)
        await open_notify(s.page)
        await s.page.shows(css("notify-state", state="on"))
        assert await s.page.attrs(kind, "aria-checked") == ["false"]
        assert len(s.sent("PUT", "/push/subscription")) == 2


@async_test
async def test_ac16_notify_disable_removes_only_this_phone(browser, hermes_home):
    async with on_scene(browser, hermes_home, "notify-on") as s, phone(browser, s.server, push="on") as other:
        mine = await s.page.device_subscription()
        await s.page.tap(css("notify-disable"))
        await s.only("DELETE", "/push/subscription", {"endpoint": mine})
        await shows_off(s.page)
        assert devices(s.server) == [await other.device_subscription()]


# -- AC 18: 꺼진 알림 -------------------------------------------------------------------------------------------------
async def turn_off_everywhere(page: Page) -> None:
    if not await page.count(css("sheet", name="notify")):
        await open_notify(page)
    await page.tap(css("notify-disable-all"))
    await page.shows(css("notify-result"), "모든 기기에서 껐어요")


@pytest.mark.parametrize("case", ["other-open", "other-closed", "server-restarted", "key-replaced", "other-changes-a-kind"])
@async_test
async def test_ac18_turned_off_everywhere_never_comes_back_by_itself(browser, hermes_home, case):
    async with stage(browser, hermes_home, push="on") as s, phone(browser, s.server, push="on") as other:
        server, kind_changes = s.server, 0
        assert len(devices(server)) == 2 and enables(server) == 2
        if case == "other-changes-a-kind":
            await open_notify(other)
            await other.shows(css("notify-state", state="on"))
            server.fail("POST", PRESENCE, 503, BUSY, times=10_000)
        elif case != "other-open":
            await other.goto("about:blank")
        await turn_off_everywhere(s.page)
        await s.only("DELETE", "/push/subscription", {"all": True})
        assert devices(server) == []

        if case == "other-open":
            await other.hide()
            await other.show()  # 다음 보임 알리기에서 안다
        elif case == "other-changes-a-kind":
            assert await other.device_subscription() is not None
            await other.shows(css("notify-state", state="on"))  # 아직 모른다
            await other.tap(css("notify-kind", kind="failed"))
            kind_changes = 1
        else:
            assert await other.device_subscription() is not None, "남은 등록이 없으면 이 시험은 아무것도 증명하지 못한다"
            if case != "other-closed":
                await server.restart_push(new_key=case == "key-replaced")
            await other.goto(server.url)
            await live(other)
        await shows_off(other)
        await shows_off(s.page)
        changes = [body for body in server.sent("PUT", PUSH) if "gate" not in body]
        assert len(changes) == kind_changes and all(body["id"] for body in changes)
        await nothing_is_pushed(s, s.page, other)
        assert enables(server) == 2


@pytest.mark.parametrize("late", ["this-phone", "other-phone"])
@async_test
async def test_ac18_late_enable_after_turning_off_everywhere_stays_off(browser, hermes_home, late):
    async with stage(browser, hermes_home, push="ready") as s, phone(browser, s.server, push="ready") as other:
        page = s.page if late == "this-phone" else other
        held = s.server.hold("PUT", PUSH, before=True)
        await open_notify(page)
        await page.tap(css("notify-enable"))
        await asyncio.wait_for(held.reached.wait(), 10)
        await page.shows(css("notify-result"), "알림을 켜지 못했어요", timeout=30)  # 앱은 20초 뒤에 그만 기다린다
        await turn_off_everywhere(s.page)
        held.release()
        await wait_for(lambda: all(r.status for r in s.server.requests if r.path == PUSH and r.method == "PUT"), 10)
        await shows_off(page)
        await nothing_is_pushed(s, s.page, other)
        assert enables(s.server) == 1


@async_test
async def test_ac18_late_enable_leaves_no_registration_on_the_phone(browser, hermes_home):
    """켜기가 시간을 넘기면 이 아이폰은 이미 꺼져 있어 "알림 끄기"가 없다. 늦게 처리돼도 아이폰의 등록은 생기지 않는다."""
    async with stage(browser, hermes_home, push="ready") as s:
        held = s.server.hold("PUT", PUSH, before=True)
        await open_notify(s.page)
        await s.page.tap(css("notify-enable"))
        await s.page.shows(css("notify-result"), "알림을 켜지 못했어요", timeout=30)
        assert await s.page.count(css("notify-disable")) == 0
        held.release()
        await wait_for(lambda: all(r.status for r in s.server.requests if r.path == PUSH), 10)
        await shows_off(s.page)
        assert enables(s.server) == 1


@async_test
async def test_ac18_notify_disable_unsubscribes_without_waiting_for_the_server(browser, hermes_home):
    async with on_scene(browser, hermes_home, "notify-on") as s:
        held = s.server.hold("DELETE", PUSH, before=True)
        await s.page.tap(css("notify-disable"))

        async def dropped() -> bool:
            return await s.page.device_subscription() is None

        await s.page.until(dropped, "아이폰의 등록이 해제됨", 3)
        assert len(devices(s.server)) == 1  # 서버는 아직 모른다
        held.release()
        await wait_for(lambda: devices(s.server) == [])
        await shows_off(s.page)


@async_test
async def test_ac18_banner_only_opens_the_sheet_and_enabling_again_is_the_users_press(browser, hermes_home):
    async with stage(browser, hermes_home, push="on") as s, phone(browser, s.server, push="on") as other:
        await turn_off_everywhere(s.page)
        await other.hide()
        await other.show()
        await other.shows(css("banner", kind="lost"), "알림이 꺼졌어요")
        await other.tap(css("banner-open"))
        await other.shows(css("sheet", name="notify"))
        await asyncio.sleep(SETTLE)
        assert enables(s.server) == 2 and devices(s.server) == []
        await other.shows(css("notify-enable"), "다시 켜기")
        await other.tap(css("notify-enable"))
        await other.shows(css("notify-state", state="on"))
        assert enables(s.server) == 3
        endpoint = await other.device_subscription()
        assert devices(s.server) == [endpoint]
        await s.page.hide()
        await hide(other, s.server)
        await answer(s, "다시 켠 뒤의 답이에요.")
        await s.server.apple.wait(1, ABSENT)
        await asyncio.sleep(ABSENT)
        assert [item.endpoint for item in s.server.apple.sent] == [endpoint]
        for page in (s.page, other):
            await page.show()


@async_test
async def test_ac18_phone_that_never_had_notifications_can_turn_the_others_off(browser, hermes_home):
    async with stage(browser, hermes_home) as s, phone(browser, s.server, push="on") as other:
        assert len(devices(s.server)) == 1
        await turn_off_everywhere(s.page)
        await s.only("DELETE", "/push/subscription", {"all": True})
        assert devices(s.server) == []
        await other.hide()
        await other.show()
        await shows_off(other)


@async_test
async def test_ac18_failed_disable_all_is_not_reported_as_done(browser, hermes_home):
    async with stage(browser, hermes_home) as s, phone(browser, s.server, push="on"):
        s.server.fail("DELETE", PUSH, 500, BUSY)
        await open_notify(s.page)
        await s.page.tap(css("notify-disable-all"))
        await s.page.shows(css("notify-disable-all"), "다시 시도")
        assert "모든 기기에서 껐어요" not in await s.page.evaluate("document.body.innerText")
        assert len(devices(s.server)) == 1
        await s.page.tap(css("notify-disable-all"))
        await s.page.shows(css("notify-result"), "모든 기기에서 껐어요")
        assert devices(s.server) == []


@async_test
async def test_ac18_replaced_key_waits_for_the_user_when_reopened(browser, hermes_home):
    async with stage(browser, hermes_home, push="on") as s:
        old = await server_key(s)
        await s.page.goto("about:blank")
        await s.server.restart_push(new_key=True)
        assert await server_key(s) != old
        await s.page.goto(s.server.url)
        await live(s.page)
        await shows_off(s.page)
        assert enables(s.server) == 1
        await s.page.shows(css("notify-enable"), "다시 켜기")
        await s.page.tap(css("notify-enable"))
        await s.page.shows(css("notify-state", state="on"))
        assert enables(s.server) == 2 and len(devices(s.server)) == 1
        assert await device_key(s.page) == await server_key(s)


@async_test
async def test_ac18_replaced_key_with_the_sheet_open_needs_a_second_press(browser, hermes_home):
    async with on_scene(browser, hermes_home, "notify-off") as s:
        await s.page.shows(css("notify-enable") + ":not(:disabled)")
        await s.server.restart_push(new_key=True)
        await s.page.tap(css("notify-enable"))
        await s.page.shows(css("notify-result"), "알림을 켜지 못했어요")
        await s.page.shows(css("notify-enable"), "다시 켜기")
        assert devices(s.server) == [] and await s.page.device_subscription() is None
        await s.page.tap(css("notify-enable"))
        await s.page.shows(css("notify-state", state="on"))
        assert len(devices(s.server)) == 1
        assert await device_key(s.page) == await server_key(s)


# -- AC 18: 로그아웃과 사용자 변경 --------------------------------------------------------------------------------------
@asynccontextmanager
async def busy_phone(browser: str, home: Path) -> AsyncIterator[Stage]:
    """첨부를 올리고, 쓰던 글이 있고, 통화하며, 알림을 켠 상태."""
    async with stage(browser, home, push="on", voice=True) as s:
        await s.page.shows(TEXT, ANSWER)  # 대화가 열려야 붙일 초안이 있다
        await s.page.attach(css("attach-input"), s.files(("비밀 보고서.txt", b"report")))
        await s.page.shows(css("attach-item", state="ready"))
        await s.page.type(INPUT, "쓰던 비밀 글")
        await call(s)
        assert await mics(s.page) == 1 and len(devices(s.server)) == 1
        yield s


async def nothing_left(s: Stage) -> None:
    await closed_mic(s.page)

    async def unplugged() -> bool:
        return (await s.page.voice_state())["peers"] == 0

    async def dropped() -> bool:
        return await s.page.device_subscription() is None

    await s.page.until(unplugged, "연결 0개", 2)
    await wait_for(lambda: devices(s.server) == [], 10)
    await s.page.until(dropped, "아이폰의 등록이 해제됨", 3)  # 서버와 아이폰의 해제는 함께 시작해 끝나는 차례가 없다


async def nothing_shown(s: Stage) -> None:
    await live(s.page)
    await open_drawer(s.page)  # 통화가 만든 음성 주제가 가장 새것이라 먼저 열린다
    await pick_topic(s.page, s.topic)
    await s.page.shows(TEXT, ANSWER)
    assert await s.page.count(CHIP) == 0 and await s.page.value(INPUT) == ""
    text = await everything(s.page)
    assert "비밀 보고서" not in text and "쓰던 비밀 글" not in text
    await nothing_is_pushed(s, s.page)
    assert enables(s.server) == 1


@async_test
async def test_ac18_logout_unregisters_then_logs_out_once_and_leaves_nothing(browser, hermes_home):
    async with busy_phone(browser, hermes_home) as s:
        await _account(s)
        await s.page.tap(css("logout"))
        await s.page.shows(LOGIN)
        await nothing_left(s)
        await wait_for(lambda: s.server.count("POST", "/auth/logout") >= 1)
        await asyncio.sleep(SETTLE)
        assert s.server.count("POST", "/auth/logout") == 1
        order = [r.path for r in s.server.requests if (r.method, r.path) in (("DELETE", PUSH), ("POST", "/auth/logout"))]
        assert order == [PUSH, "/auth/logout"]
        text = await everything(s.page)
        assert all(private not in text for private in ("비밀 보고서", "쓰던 비밀 글", ANSWER))
        await sign_in(s.page)
        await nothing_shown(s)


@async_test
async def test_ac18_another_user_on_the_open_page_finds_nothing(browser, hermes_home):
    async with busy_phone(browser, hermes_home) as s:
        s.server.expire_sessions()  # 되풀이되는 읽기가 401을 받아 로그인 창이 뜬다
        await s.page.shows(LOGIN)
        await sign_in(s.page, OTHER)
        await nothing_left(s)
        await nothing_shown(s)


@async_test
async def test_ac18_logout_unsubscribes_even_if_the_server_is_slow(browser, hermes_home):
    async with stage(browser, hermes_home, push="on") as s:
        held = s.server.hold("DELETE", PUSH, before=True)
        await _account(s)
        await s.page.tap(css("logout"))

        async def dropped() -> bool:
            return await s.page.device_subscription() is None

        await s.page.until(dropped, "아이폰의 등록이 해제됨", 3)
        await s.page.shows(LOGIN)
        held.release()


# -- 말로 지시한 푸시(계약 6절 **말로 한 푸시**) ---------------------------------------------------------------------------
SAY = "그거 푸시해 줘"

COUNT_FACE_ID = """(() => {
  window.__faces = 0;
  navigator.credentials.get = function (options) { window.__faces += 1; return CredentialsContainer.prototype.get.call(this, options); };
})()"""


@dataclass
class Development:
    """관제실에 푸시 승인을 보여 준 개발. 개발 세션(Paseo)만 대역이고, 그 대역의 푸시는 임시 bare 원격에 실제로 올린다."""

    jobs: Any
    bare: Path
    base: str               # 올리기 전의 원격
    record: dict[str, Any]  # 보여 준 승인 기록

    @property
    def pushes(self) -> int:
        return self.jobs.connector.invokes.count("workflow.push-execute")


@asynccontextmanager
async def push_shown(browser: str, home: Path) -> AsyncIterator[tuple[Stage, Development]]:
    """헤드가 맡긴 개발이 커밋을 남겨 관제실에 승인이 보이고, 그 대화를 https로 연 아이폰."""
    shown: list[Development] = []

    async def develop(s: Stage) -> None:
        repo = home.with_name("work") / "tool"
        repo.mkdir(parents=True)
        git(repo, "init", "-q", "-b", "main")
        git(repo, "commit", "-q", "--allow-empty", "-m", "base")
        bare = origin(repo)
        service, jobs = await attached(s.env, repo)
        jobs.connector = session = Native(repo)
        session.replies = push_plugin(lambda _: session.raw)
        await asyncio.to_thread(lambda: service.head_dev.start(
            head_profile=HEAD, head_topic_id=s.topic, origin_key="msg_example_1", title="설정 창 글자 키우기",
            instruction="설정 창 글자를 키워 주세요", start=False))
        await s.env.idle()
        [job] = s.rows("SELECT job_id FROM studio_jobs")
        await asyncio.to_thread(lambda: jobs.lead_order(
            job["job_id"], title="설정 창 글자 키우기", target="public", brief="설정 창 글자를 키운다", model="model-example", reasoning="medium"))
        built(SimpleNamespace(repo=repo, connector=session))
        await asyncio.to_thread(jobs.tick)
        await s.env.idle()
        [record] = jobs.ship.offers(s.topic)
        shown.append(Development(jobs, bare, landed(bare), record))

    async with stage(browser, home, before=develop, https=True) as s:
        await s.page.evaluate(COUNT_FACE_ID)
        yield s, shown[0]
        await s.env.idle()


async def registration(s: Stage) -> str:
    """이 아이폰에서 열쇠를 만들고 복사한 등록 값."""
    await _account(s)
    await open_sheet(s.page, "drawer-passkey", "passkey")
    await s.page.shows(css("passkey-state", state="off"))
    await s.page.tap(css("passkey-action"))
    await s.page.shows(css("passkey-state", state="made"))
    await s.page.tap(css("passkey-action"))
    value = await s.page.until(s.page.clipboard, "복사한 등록 값")
    await close_sheet(s.page)
    return value


def register(admin: Any, value: str) -> None:
    """관리자처럼 임시 등록부에 넣는다. 파일 이름은 열쇠의 지문이다."""
    install(admin.folder / sha(base64.b64decode(value.split(" ")[1])).hex(), value.encode())


async def ask_push(s: Stage, development: Development, text: str) -> str:
    """헤드가 관제실의 그 글로 푸시를 요청했다. 글의 id를 돌려준다."""
    said = "SELECT id, seq FROM messages WHERE topic_id = ? AND author_kind = 'user' AND text = ?"
    await wait_for(lambda: s.rows(said, s.topic, text) != [])
    [message] = s.rows(said, s.topic, text)
    turn = ShipTurn(HEAD, s.topic, message["id"], message["seq"])
    await asyncio.to_thread(development.jobs.ship.ask, turn, "push", development.record["approval_id"])
    return message["id"]


def answered(s: Stage) -> list[int | None]:
    """푸시 승인 요청마다 서버가 준 상태."""
    return [r.status for r in s.server.requests if (r.method, r.path) == ("POST", API + "/studio/approvals")]


@async_test
async def test_a_said_push_is_signed_with_face_id_and_sent_once(browser, hermes_home, admin):
    """AC-P5: 열쇠 만들기부터 서버의 서명 확인까지. 이 아이폰에서 지시한 푸시가 임시 원격에 한 번만 올라간다."""
    async with push_shown(browser, hermes_home) as (s, development):
        register(admin, await registration(s))
        await open_sheet(s.page, "drawer-passkey", "passkey")
        await s.page.shows(css("passkey-state", state="on"))
        await close_sheet(s.page)
        await close_drawer(s.page)

        await write(s.page, SAY)
        message = await ask_push(s, development, SAY)
        await s.page.shows(css("confirm"), development.record["commit"][:7])
        assert landed(development.bare) == development.base and answered(s) == []
        await s.page.tap(css("confirm-ok"))
        await s.page.shows(TOAST, "푸시를 요청했어요")
        await s.page.shows(TEXT, "푸시합니다.")
        await s.only("POST", "/studio/approvals", {"approval_id": development.record["approval_id"], "message_id": message})
        assert answered(s) == [200] and await s.page.evaluate("window.__faces") == 1
        assert landed(development.bare) == development.record["commit"] and development.pushes == 1


@async_test
async def test_a_push_signed_with_another_key_is_refused_and_told_once(browser, hermes_home, tmp_path, admin):
    """등록부에 같은 이름의 다른 열쇠가 있다. 서버가 서명을 거절하고, 원격은 그대로이며, 관제실에 이유가 한 번 나온다."""
    async with push_shown(browser, hermes_home) as (s, development):
        _, _, credential, address = (await registration(s)).split(" ")
        register(admin, PasskeyDevice(tmp_path, address, base64.urlsafe_b64decode(credential + "==")).content)
        await close_drawer(s.page)

        await write(s.page, SAY)
        await ask_push(s, development, SAY)
        await s.page.tap(css("confirm-ok"))
        await s.page.shows(TOAST, "받아들이지 않아 푸시하지 않았어요")
        await s.page.shows(TEXT, "서명을 확인하지 못했습니다")
        await s.only("POST", "/studio/approvals", None)
        assert answered(s) == [403] and landed(development.bare) == development.base and development.pushes == 0
        await asyncio.to_thread(development.jobs.tick)
        assert len(s.rows("SELECT id FROM messages WHERE topic_id = ? AND text LIKE '%푸시하지 않았습니다%'", s.topic)) == 1


@async_test
async def test_a_push_said_on_another_device_never_asks_for_face_id(browser, hermes_home, admin):
    """다른 기기가 보낸 글의 요청은 그냥 지나간다. 대조로 이 아이폰에서 보낸 글에는 묻고, 취소하면 아무것도 보내지 않는다."""
    async with push_shown(browser, hermes_home) as (s, development):
        register(admin, await registration(s))
        await close_drawer(s.page)
        numbers = len(s.sent("POST", "/studio/consent"))
        await write(s.page, "뭐가 남았어?")  # 같은 승인이 보이는 동안 이 아이폰에서 보낸, 푸시를 지시하지 않은 글
        await s.page.shows(TEXT, "의 답: 뭐가 남았어?")

        await send(s.env, s.topic, SAY)
        message = await ask_push(s, development, SAY)
        assert development.jobs.ship.sign_request(s.topic)["message_id"] == message
        await answer(s, "요청 뒤의 답", "요청 뒤의 글")
        await s.page.shows(TEXT, "요청 뒤의 답")  # 이벤트는 순서대로 오므로 요청은 이미 지나갔다
        await asyncio.sleep(SETTLE)
        assert await s.page.count(css("confirm")) == 0 and len(s.sent("POST", "/studio/consent")) == numbers

        await write(s.page, "이제 푸시해 줘")
        await ask_push(s, development, "이제 푸시해 줘")
        await s.page.tap(css("confirm-cancel"))
        await s.page.gone(css("confirm"))
        await asyncio.sleep(SETTLE)
        assert answered(s) == [] and await s.page.evaluate("window.__faces") == 0
        assert landed(development.bare) == development.base and development.pushes == 0


@pytest.mark.parametrize("via_project", [False, True])
@async_test
async def test_last_head_chat_and_back_at_phone_width(browser, hermes_home, via_project):
    async with stage(browser, hermes_home, before=some_topics, width=390) as s:
        page = s.page
        await live(page)
        await pick_project(page, s.project)
        await pick_topic(page, s.topic)
        await page.shows(TEXT, ANSWER)
        if via_project:
            await open_topic(s, s.world.topic_id)
            await shows_place(page, "랜딩 페이지")
            await open_drawer(page)
            await page.tap(css("project-item", project_id=s.project))
            await page.gone(DRAWER)
            await page.shows(TEXT, ANSWER)
        steps = await page.evaluate("history.length")
        await page.call("Page.reload")
        await live(page)
        await page.shows(TEXT, ANSWER)
        assert await page.evaluate("history.length") == steps
        await page.evaluate("history.back()")
        await page.shows(OPENED)
        await page.shows(css("topic-item", topic_id=s.topic))

        await page.goto("about:blank")
        await page.goto(s.server.url)
        await live(page)
        await page.shows(TEXT, ANSWER)
        assert await page.evaluate("Object.keys(localStorage)") == ["hejo.headTopic"]
        await _account(s)
        await page.tap(css("logout"))
        await page.shows(LOGIN)
        assert await page.evaluate("localStorage.length") == 0


async def wait_head_hash(s: Stage, user: User) -> str:
    raw = json.dumps([user.user_id, s.project, s.topic], separators=(",", ":"))
    digest = hashlib.sha256(raw.encode()).hexdigest()
    await s.page.until(lambda: s.page.evaluate(f"localStorage.getItem('hejo.headTopic') === '{digest}'"), "현재 사용자 해시")
    return digest


@pytest.mark.parametrize("order", ["saved", "empty", "during", "switch", "switch-saved", "secret-no-channel"])
@async_test
async def test_last_head_logout_slow_tab(browser, hermes_home, order):
    async with stage(browser, hermes_home, width=390) as s:
        a = s.page
        await a.shows(TEXT, ANSWER)
        await wait_head_hash(s, OWNER)
        outgoing = None
        if order == "secret-no-channel":
            s.fake.script(HEAD, Complete(text="가짜"))
            await s.env.ok(await s.env.post(f"/projects/{s.project}/topics/start", {"text": "가짜", "secret": True}), 201)
            await s.env.idle()
        if order == "during":
            outgoing = s.server.hold("POST", "/auth/logout", before=True, times=1)
            await _account(s)
            await a.tap(css("logout"))
            await asyncio.wait_for(outgoing.reached.wait(), 10)
        elif order not in ("saved", "switch-saved"):
            await a.evaluate("localStorage.clear()")
        cdp = a._cdp
        target = (await cdp.call("Target.createTarget", {
            "url": "about:blank", "browserContextId": a._context, "background": True,
        }))["targetId"]
        tab = (await cdp.call("Target.attachToTarget", {"targetId": target, "flatten": True}))["sessionId"]
        b = Page(cdp, tab, s.server.origin, None, a._context)
        await b.start()
        if order == "secret-no-channel":
            await b.call("Page.addScriptToEvaluateOnNewDocument", {"source": "window.BroadcastChannel = undefined"})
        late = s.server.hold("GET", f"{API}/topics/{s.topic}/messages", times=1)
        expected = None
        try:
            await b.goto(s.server.url)
            await live(b)
            if order == "secret-no-channel":
                await b.shows(css("stream-state"), "시크릿 · ")
                assert await b.evaluate("localStorage.length") == 0
                await pick_project(b, s.project)
                await pick_topic(b, s.topic)
            await asyncio.wait_for(late.reached.wait(), 10)
            if outgoing:
                outgoing.release()
            elif order.startswith("switch"):
                s.server.expire_sessions()
                await a.call("Page.reload")
            else:
                await _account(s)
                await a.tap(css("logout"))
            await a.shows(LOGIN)
            if order.startswith("switch"):
                await sign_in(a, OTHER)
                await live(a)
                expected = await wait_head_hash(s, OTHER)
            else:
                async def signed_out():
                    return not s.server.sessions and await a.evaluate("localStorage.length === 0")
                await a.until(signed_out, "서버 로그아웃과 해시 삭제 완료")
        finally:
            if outgoing:
                outgoing.release()
            late.release()
        await b.shows(TEXT, ANSWER)
        await asyncio.sleep(ABSENT)
        assert await a.evaluate("localStorage.getItem('hejo.headTopic')") == expected


@async_test
async def test_last_head_without_locks(browser, hermes_home):
    async with stage(browser, hermes_home, width=390) as s:
        await s.page.shows(TEXT, ANSWER)
        await wait_head_hash(s, OWNER)
        await s.page.call("Page.addScriptToEvaluateOnNewDocument", {
            "source": "Object.defineProperty(navigator, 'locks', {value: undefined})",
        })
        await s.page.evaluate("localStorage.clear()")
        await s.page.call("Page.reload")
        await live(s.page)
        await s.page.shows(TEXT, ANSWER)
        await asyncio.sleep(ABSENT)
        assert await s.page.evaluate("localStorage.length") == 0


@async_test
async def test_last_head_returns_before_save(browser, hermes_home):
    """첫 두 방문의 저장 확인만 붙잡는다. 세 번째 방문은 기다리지 않고 저장해야 한다."""
    async with stage(browser, hermes_home, before=some_topics, width=390) as s:
        page = s.page
        await live(page)
        await page.until(lambda: page.evaluate("localStorage.length === 1"), "첫 대화 저장")
        await pick_project(page, s.project)
        held = s.server.hold("GET", "/api/auth/me", times=2)
        count = s.server.count("GET", "/api/auth/me")
        try:
            await pick_topic(page, s.topic)
            for visit in (1, 2):
                await page.shows(TEXT, ANSWER)
                await wait_for(lambda: s.server.count("GET", "/api/auth/me") == count + visit)
                await open_topic(s, s.world.topic_id)
                await shows_place(page, "랜딩 페이지")
                await open_drawer(page)
                await page.tap(css("project-item", project_id=s.project))
                await page.gone(DRAWER)
            await page.shows(TEXT, ANSWER)
            await wait_head_hash(s, OWNER)
        finally:
            held.release()
        await page.call("Page.reload")
        await live(page)
        await page.shows(TEXT, ANSWER)
