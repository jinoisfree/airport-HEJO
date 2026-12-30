"""웹앱의 서랍과 새 대화 화면(수준 2): 실제 플러그인 라우터 + 가짜 직원 + 시험 전용 Chromium.

목록의 원본은 `docs/changes/webapp-drawer/design.md` 2절이고 시험 이름의 `ac2_1`은 그 표의 번호다. 실행 조건은 test_webapp_browser.py와 같다.
시험마다 서버와 브라우저 컨텍스트를 새로 만들므로 순서에 기대지 않고, 나눠서 동시에 돌려도 된다.

"일어나지 않음"은 그 일이 일어나면 반드시 남는 자취(`never_opens`의 기록, 옮겨 그린 횟수)를 세고, 바로 뒤나 앞에 같은 방법으로 일어나는 것을 함께 본다.
"""

from __future__ import annotations

import asyncio
import contextlib
import json
import os
import re
import secrets
from contextlib import asynccontextmanager
from dataclasses import dataclass
from datetime import timedelta
from pathlib import Path
from typing import Any, AsyncIterator, Awaitable, Callable, Iterable

import pytest

from fake_customers import card_board
from fake_hermes import Approval, Complete, Delta, Gate, Question, Wait
from harness import async_test, send, wait_for
from hejo_app.clock import format_ts
from test_secure_input_browser import _executable
from webapp_cdp import HEIGHT, SAFE_AREA, WIDTH, Page, css, launch, open_page
from webapp_server import COOKIE, HEAD, OWNER, WebappServer, World, assign_head, build_world, webapp_server

API = "/api/plugins/hejo_app"
RECENT = API + "/recent-topics"
DRAWER, SHADE, OPEN, SHEET = css("drawer"), css("drawer-shade"), css("header-open"), css("sheet")
SEARCH, ROW, PROJECT, MORE = css("drawer-search"), css("topic-item"), css("project-item"), css("drawer-more")
NAME = ROW + " .drawer-name"
INPUT, SEND, TEXT, TITLE = css("composer-input"), css("composer-send"), css("message-text"), css("topic-title")
SCROLLER = "document.querySelector('.chat-scroll')"
BUSY = {"error": {"code": "hermes_unavailable", "message": "시험용 장애", "details": {}}}
HEAD_BOTTOM = SAFE_AREA["top"] + 68  # base.css의 --head
LANDSCAPE = {"width": HEIGHT, "height": WIDTH, "insets": {"top": 0, "bottom": 21, "left": 59, "right": 59}}

NARROW = "표가 좁아요. [안내 문서](https://example.com/guide)를 봐 주세요.\n\n| 때 | 할 일 |\n| --- | --- |\n| 오전 | 회의 |\n| 오후 | 초안 |"
WIDE = ("표가 넓어요.\n\n| 날짜 | 담당 | 할 일 | 장소 | 준비물 | 비고 |\n| --- | --- | --- | --- | --- | --- |\n"
        + "| 2026년 1월 5일 | 헤르메스 담당 | 분기 회의 준비 | 본관 삼층 회의실 | 발표 자료와 명찰 | 점심 포함 일정 |\n" * 2
        + "\n```\n" + "echo 아주-긴-명령-줄 " * 8 + "\n```")
ANSWER = "오늘은 회의가 두 개예요."
LONG = "이번 주에 할 일을 정리했어요. 랜딩 페이지의 첫 문장을 다듬고, 사진을 새로 고르고, 문의 양식의 글자를 확인해요."


# -- 무대 ---------------------------------------------------------------------------------------------------------
@pytest.fixture(scope="module")
def browser(tmp_path_factory):
    with launch(_executable(), tmp_path_factory.mktemp("browser")) as endpoint:
        yield endpoint


@dataclass
class Room:
    server: WebappServer
    world: World     # '랜딩 페이지'(mira 담당, atlas): '주간 계획'과 빈 '헤드라인 후보'
    project: str     # 관제실
    topic: str       # 관제실의 '오늘 할 일'. 열면 이 대화가 보인다
    page: Page = None  # type: ignore[assignment]  # 서버를 준비하는 동안에는 없다

    @property
    def env(self) -> Any:
        return self.server.env

    @property
    def fake(self) -> Any:
        return self.server.fake

    def one(self, sql: str, *params: Any) -> Any:
        return self.server.store.scalar(sql, params)

    def topic_id(self, title: str) -> str:
        return self.one("SELECT id FROM topics WHERE title = ?", title)

    def aged(self, topic_id: str, minutes: int) -> None:
        """마지막 글을 그만큼 전의 것으로 만든다."""
        at = format_ts(self.env.clock.now() - timedelta(minutes=minutes))
        self.server.store.run("UPDATE topics SET last_message_at = ? WHERE id = ?", (at, topic_id))

    async def add_project(self, name: str, *members: str) -> str:
        return (await self.env.ok(await self.env.post("/projects", {"name": name, "members": list(members), "lead": members[0]}), 201))["id"]

    async def add_topic(self, project_id: str, title: str, minutes: int) -> str:
        topic = await self.env.ok(await self.env.post(f"/projects/{project_id}/topics", {"title": title}), 201)
        self.aged(topic["id"], minutes)
        return topic["id"]

    async def answer(self, text: str = ANSWER, ask: str = "오늘 일정을 알려 줘", *, topic: str | None = None, profile: str = HEAD) -> None:
        """화면을 거치지 않고 글 하나를 주고받는다."""
        self.fake.script(profile, Complete(text=text))
        await send(self.env, topic or self.topic, ask, [profile])
        await self.env.idle()

    async def waits(self, topic: str, profile: str, step: Any) -> None:
        """그 주제에서 허락이나 질문이 내 답을 기다린다."""
        count = "SELECT count(*) FROM pending WHERE state = 'pending'"
        before = self.one(count)
        self.fake.script(profile, step, Complete(text="처리했어요."))
        await send(self.env, topic, "이어서 해 줘", [profile])
        await wait_for(lambda: self.one(count) > before)


@asynccontextmanager
async def opened(browser: str, home: Path, *, before: Callable[[Room], Awaitable[None]] | None = None, answers: Iterable[str] = (ANSWER,),
                 screen: dict[str, Any] | None = None, scheme: str = "dark", still: bool = False, voice: bool = False) -> AsyncIterator[Room]:
    """서버, 앞 상태, 로그인한 아이폰 하나. 로그인 화면은 test_webapp_browser.py가 보므로 여기서는 쿠키로 지나간다."""
    async with webapp_server(home) as server:
        world = await build_world(server.env)
        s = Room(server, world, *await assign_head(server.env))
        for text in answers:
            await s.answer(text)
        if voice:
            await s.env.ok(await s.env.put("/head/voice", {}))
        if before:
            await before(s)
        async with open_page(browser, server.origin) as page:
            s.page = page
            token = secrets.token_hex(8)
            server.sessions[token] = OWNER
            await page.call("Network.setCookie", {"name": COOKIE, "value": token, "url": server.origin, "httpOnly": True, "sameSite": "Lax"})
            await page.call("Emulation.setEmulatedMedia", {"features": [
                {"name": "prefers-color-scheme", "value": scheme}, {"name": "prefers-reduced-motion", "value": "reduce" if still else ""}]})
            if screen:
                await resize(page, **screen)
            if voice:
                await page.fake_voice()
            try:
                await page.goto(server.url)
                await page.shows(css("stream-state", state="live"), timeout=20)
                await page.shows(TITLE, "오늘 할 일")
                await settled(page)
                yield s
                await page.assert_clean()
            except BaseException:
                with contextlib.suppress(Exception):
                    name = re.sub(r"[^\w-]+", "-", os.environ.get("PYTEST_CURRENT_TEST", "test").split("::")[-1].split(" ")[0])
                    await page.shot(f"failed-{name}")
                raise


async def seeded(s: Room, *, read: bool = True) -> None:
    """세 프로젝트에 섞인 여섯 주제. 최근순: 오늘 할 일, 영수증 모으기, 주간 계획, 내일 할 일, 헤드라인 후보, 분기 계획."""
    s.aged(s.topic, 2)
    s.aged(s.world.topic_id, 10)
    s.aged(s.world.other_topic_id, 30)
    # 새 글이 있는 주제는 위로 올라간다(계약 6절 priority). 최근순만 보는 시험은 모두 읽은 것으로 시작한다.
    for item in (await s.env.ok(await s.env.get("/unread-topics")))["items"] if read else ():
        await s.env.ok(await s.env.post(f"/topics/{item['topic_id']}/read", {"seq": item["seq"]}))
    accounts = await s.add_project("회계 정리", "nova")
    await s.add_topic(accounts, "영수증 모으기", 5)
    await s.add_topic(accounts, "분기 계획", 40)
    later = await s.add_topic(s.project, "내일 할 일", 20)
    s.server.store.run("UPDATE topics SET flight_no = 0 WHERE id = ?", (later,))  # 편명이 가장 큰 '오늘 할 일'이 저절로 열린다


SEEDED = ["오늘 할 일", "영수증 모으기", "주간 계획", "내일 할 일", "헤드라인 후보", "분기 계획"]


async def long_chat(s: Room) -> None:
    """관제실의 '오늘 할 일'에 화면을 여러 번 넘기는 글을 넣는다."""
    [filled] = await s.server.fill(s.project, topics=1, messages=30)
    with s.server.store.txn():
        s.server.store.run("DELETE FROM messages WHERE topic_id = ?", (s.topic,))
        s.server.store.run("UPDATE messages SET topic_id = ? WHERE topic_id = ?", (s.topic, filled))
    await s.env.ok(await s.env.post(f"/topics/{filled}/archive"))


async def resize(page: Page, width: int = WIDTH, height: int = HEIGHT, insets: dict[str, int] | None = None) -> None:
    await page.call("Emulation.setDeviceMetricsOverride", {"width": width, "height": height, "deviceScaleFactor": 2, "mobile": True})
    await page.call("Emulation.setSafeAreaInsetsOverride", {"insets": insets or SAFE_AREA})


# -- 보기 ---------------------------------------------------------------------------------------------------------
async def frames(page: Page, count: int = 2) -> None:
    await page.evaluate(f"(async () => {{ for (let i = 0; i < {count}; i += 1) await new Promise(requestAnimationFrame); }})()")


async def becomes(page: Page, expression: str, wanted: Any, what: str, timeout: float = 5) -> None:
    last: list[Any] = [None]

    async def check() -> bool:
        last[0] = await page.evaluate(expression)
        return last[0] == wanted

    try:
        await page.until(check, what, timeout)
    except AssertionError as error:
        raise AssertionError(f"{what}: {last[0]!r} != {wanted!r}\n{error}") from None


async def settled(page: Page) -> None:
    """끝이 있는 움직임이 모두 끝났다. 답을 쓰는 동안 오가는 비행기는 1초짜리를 이어 붙인 것이라 뺀다."""
    await frames(page)
    await becomes(page, "document.getAnimations().filter(({playState, effect}) => playState === 'running' && !effect.target?.matches('.chatrow-taxi') "
                  "&& effect.getComputedTiming().endTime !== Infinity).length", 0, "움직임이 끝남")


async def panel(page: Page) -> dict[str, Any]:
    return await page.evaluate("""(() => {
        const layer = document.querySelector('.drawer'), panel = layer.querySelector('.drawer-panel');
        const {left, right, width} = panel.getBoundingClientRect(), side = layer.dataset.side ?? 'left';
        return {shown: 'shown' in layer.dataset, open: 'open' in layer.dataset, side, part: 1 - (side === 'left' ? -left : right - innerWidth) / width, width,
            shade: Number(getComputedStyle(layer.querySelector('.drawer-shade')).opacity)};
    })()""")


async def is_open(page: Page) -> None:
    """다 열려 멈췄고 뒤의 대화는 눌리지 않는다."""
    await page.shows(DRAWER)
    await settled(page)
    now = await panel(page)
    assert (now["open"], now["part"], now["shade"]) == (True, 1, 1), now
    assert await page.evaluate("[document.getElementById('room').inert, document.getElementById('drawer').inert]") == [True, False]


async def is_closed(page: Page) -> None:
    await page.gone(DRAWER)
    await settled(page)
    now = await panel(page)
    assert (now["shown"], now["open"], now["part"], now["shade"]) == (False, False, 0, 0), now
    assert await page.evaluate("[document.getElementById('room').inert, document.getElementById('drawer').inert]") == [False, True]


async def names(page: Page) -> list[str]:
    return await page.texts(NAME)


async def lists(page: Page, *titles: str) -> None:
    """서랍에 보이는 주제가 이 순서로 이것뿐이 된다."""
    async def check() -> bool:
        return await names(page) == list(titles)

    try:
        await page.until(check, f"서랍의 줄 {titles}", 6)
    except AssertionError as error:
        raise AssertionError(f"{await names(page)} != {list(titles)}\n{error}") from None


async def status_is(page: Page, text: str, timeout: float = 10) -> None:
    """제목 아래의 상태 글. 칸이 나뉘어 있어 innerText에는 줄바꿈이 섞인다."""
    await becomes(page, f"document.querySelector({json.dumps(css('stream-state'))}).textContent", text, "상태 글", timeout)


async def head_bottom(page: Page) -> float:
    return await page.evaluate(f"document.querySelector({json.dumps(OPEN)}).getBoundingClientRect().bottom")


# -- 손가락 --------------------------------------------------------------------------------------------------------
async def touch(page: Page, kind: str, *points: tuple[float, float]) -> None:
    await page.call("Input.dispatchTouchEvent", {"type": kind, "touchPoints": [{"x": x, "y": y, "id": n} for n, (x, y) in enumerate(points)]})


async def spot(page: Page, selector: str, text: str | None = None) -> tuple[float, float]:
    x, y = await page._point(selector, text)
    return x, y


async def move(page: Page, start: tuple[float, float], dx: float, dy: float, ms: float, fingers: int = 1, lifts: bool = False) -> None:
    """이미 댄 손가락을 `ms` 동안 고르게 옮긴다. 화면이 바빠도 손가락은 제 빠르기로 움직인다. `lifts`면 멈추지 않고 뗀다."""
    loop = asyncio.get_running_loop()
    begin, steps, sent = loop.time(), max(2, round(ms / 16)), []
    for step in range(1, steps + 1):
        await asyncio.sleep(max(0, begin + ms / 1000 * step / steps - loop.time()))
        x, y = start[0] + dx * step / steps, start[1] + dy * step / steps
        sent.append(asyncio.create_task(touch(page, "touchMove", *((x, y + 60 * n) for n in range(fingers)))))
    if lifts:
        sent.append(asyncio.create_task(touch(page, "touchEnd")))
    await asyncio.gather(*sent)


async def drag(page: Page, start: tuple[float, float], dx: float, dy: float = 0, *, ms: float = 250, calm: bool = True) -> None:
    """한 손가락으로 밀고 뗀다. `calm`이면 잠깐 멈췄다 떼어 튕긴 것으로 읽히지 않게 하고, 아니면 멈춤 없이 한 번에 튕긴다.

    천천히 밀 때는 첫 12px이 전해진 뒤에 마저 움직인다. 튕길 때 그렇게 기다리면 그 멈춤이 빠르기에 섞여 느린 밀기가 된다.
    """
    if not calm:
        await touch(page, "touchStart", start)
        await move(page, start, dx, dy, ms, lifts=True)
        return
    first = 12 / max(abs(dx), abs(dy))
    await touch(page, "touchStart", start)
    await move(page, start, dx * first, dy * first, 32)
    await frames(page, 1)
    await move(page, (start[0] + dx * first, start[1] + dy * first), dx * (1 - first), dy * (1 - first), ms)
    await asyncio.sleep(0.1)
    await touch(page, "touchEnd")


async def tap_at(page: Page, x: float, y: float) -> None:
    await touch(page, "touchStart", (x, y))
    await touch(page, "touchEnd")


@asynccontextmanager
async def never_opens(page: Page, what: str) -> AsyncIterator[None]:
    """안의 동작 동안 서랍이 한 프레임도 나오지 않는다. 나오면 `data-shown`이 붙으므로 그 기록을 센다."""
    await settled(page)
    assert (await panel(page))["shown"] is False
    await page.evaluate("""(() => {
        window.__seen = 0;
        window.__watch?.disconnect();
        window.__watch = new MutationObserver(() => { window.__seen += 1; });
        window.__watch.observe(document.querySelector('.drawer'), {attributes: true, attributeFilter: ['data-shown', 'data-open', 'data-dragging']});
    })()""")
    yield
    await frames(page, 3)
    assert await page.evaluate("window.__seen") == 0, f"서랍이 나왔다: {what}"


async def open_drawer(page: Page) -> None:
    await tap_at(page, 50, await head_bottom(page) - 30)
    await is_open(page)


async def close_drawer(page: Page) -> None:
    box = await page.box(DRAWER)
    await tap_at(page, box["right"] + 20, 400)
    await is_closed(page)


async def press(page: Page, key: str, *, shift: bool = False) -> None:
    code = {"Escape": 27, "Enter": 13, "Tab": 9}[key]
    for kind in ("keyDown", "keyUp"):
        await page.call("Input.dispatchKeyEvent", {"type": kind, "key": key, "code": key, "windowsVirtualKeyCode": code, "modifiers": 8 * shift})


async def keyboard(page: Page, height: int | None) -> None:
    """아이폰은 키보드가 열려도 배치 높이를 줄이지 않고 보이는 영역만 줄인다. None이면 닫는다."""
    await page.evaluate("""((height) => {
        if (height === null) delete visualViewport.height;
        else Object.defineProperty(visualViewport, 'height', {configurable: true, get: () => height});
        visualViewport.dispatchEvent(new Event('resize'));
    })(%s)""" % json.dumps(height))


# -- REQ-2 서랍 열고 닫기 -------------------------------------------------------------------------------------------
@async_test
async def test_ac2_1_the_drawer_follows_the_finger_and_settles_by_distance_or_speed(browser, hermes_home):
    async with opened(browser, hermes_home, answers=(NARROW, ANSWER)) as s:
        page = s.page
        bubble = await spot(page, TEXT, ANSWER)
        width = (await panel(page))["width"]
        assert width == 328

        # 손가락을 따라 나온다. 시작을 알아본 자리(12px)부터 센다.
        await touch(page, "touchStart", bubble)
        await move(page, bubble, 12, 0, 32)
        await frames(page)
        for at, to in ((12, 100), (100, 40)):  # 되돌아가는 손가락도 따라간다
            await move(page, (bubble[0] + at, bubble[1]), to - at, 0, 150)
            await frames(page)
            half = await panel(page)
            assert half["shown"] and not half["open"] and half["part"] * width == pytest.approx(to - 12, abs=1), half
            assert half["shade"] == pytest.approx(half["part"], abs=0.01)
        await asyncio.sleep(0.1)
        await touch(page, "touchEnd")
        await is_closed(page)

        await drag(page, bubble, 110)  # 너비의 40%(131px)를 넘지 않았다
        await is_closed(page)
        await drag(page, bubble, 170)
        await is_open(page)
        await drag(page, (300, 500), -90)  # 40%를 넘지 않으면 열린 채로 돌아온다
        await is_open(page)
        await drag(page, (300, 500), -170)
        await is_closed(page)
        await drag(page, bubble, 60, ms=64, calm=False)  # 짧아도 빠르게 튕기면 열린다
        await is_open(page)
        await drag(page, (360, 500), -60, ms=64, calm=False)  # 막 위에서 왼쪽으로 튕긴다
        await is_closed(page)

        # 대화 아무 데서나: 넘치지 않는 표, 말풍선 옆의 빈 곳, 머리의 그림
        blank = await page.evaluate("""(() => {
            for (let y = innerHeight - 200; y > 230; y -= 4) {
                const node = document.elementFromPoint(20, y);
                if (node?.closest('.chat-scroll') && !node.closest('.chatrow-bubble, button')) return [20, y];
            }
            return null;
        })()""")
        for start in (await spot(page, ".md-table"), blank, (120, 130)):
            await drag(page, start, 170, ms=120)
            await is_open(page)
            await close_drawer(page)
        assert await page.count(css("rate-good")) == 1  # 밀기는 누름이 아니라 지난 답의 도구를 꺼내지 않는다


# -- 오른쪽 서랍: 지금 프로젝트의 주제 --------------------------------------------------------------------------------
async def many_topics(s: Room) -> None:
    """관제실에 주제가 서른 개 있고, 다른 프로젝트에도 섞여 있다."""
    await seeded(s)
    for n in range(28):
        topic = await s.add_topic(s.project, f"상담 {n + 1:02}", 60 + n)
        s.server.store.run("UPDATE topics SET flight_no = ? WHERE id = ?", (-1 - n, topic))


CALLS = ["오늘 할 일", "내일 할 일", *(f"상담 {n + 1:02}" for n in range(28))]
LIST_TOP = "document.querySelector('.drawer-scroll').scrollTop"


@async_test
async def test_ac2_5_the_right_drawer_lists_the_topics_of_this_project_and_keeps_its_place(browser, hermes_home):
    async with opened(browser, hermes_home, before=many_topics) as s:
        page = s.page
        bubble = await spot(page, TEXT, ANSWER)
        await touch(page, "touchStart", (380, bubble[1]))
        await move(page, (380, bubble[1]), -12, 0, 32)
        await frames(page)
        await move(page, (368, bubble[1]), -88, 0, 150)
        await frames(page)
        half = await panel(page)
        assert half["side"] == "right" and half["shown"] and not half["open"] and half["part"] * half["width"] == pytest.approx(88, abs=1), half
        await asyncio.sleep(0.1)
        await touch(page, "touchEnd")
        await is_closed(page)

        await drag(page, bubble, -170)
        await is_open(page)
        await lists(page, *CALLS)
        assert [await page.count(what) for what in (PROJECT, SEARCH, css("drawer-back"), css("drawer-account"))] == [0, 0, 0, 0]
        assert await page.attrs(css("drawer-new"), "aria-label") == ["관제실에 새 주제"]
        box = await page.box(DRAWER)
        assert (box["left"], box["right"]) == (WIDTH - 328, WIDTH), box
        await page.shot("drawer-right")

        # 고르면 바로 열리고, 다시 밀면 보던 자리다.
        await page.evaluate(LIST_TOP + " = 700")
        await frames(page)
        await page.tap(ROW, "상담 15")
        await is_closed(page)
        await page.shows(TITLE, "상담 15")
        middle = (300, 500)
        await drag(page, middle, -60, ms=64, calm=False)
        await is_open(page)
        await lists(page, *CALLS)
        assert await page.evaluate(LIST_TOP) == 700
        assert await page.texts(ROW + '[aria-current="true"] .drawer-name') == ["상담 15"]
        await drag(page, (150, 500), 170)
        await is_closed(page)

        # 왼쪽 서랍은 전처럼 최근 대화와 프로젝트다.
        await drag(page, (60, 500), 170)
        await is_open(page)
        assert (await panel(page))["side"] == "left"
        await lists(page, *SEEDED[:4])
        await page.shows(PROJECT, "회계 정리")
        await close_drawer(page)

        # 닫혀 있는 동안 온 주제도 다시 열면 맨 위에 있다. 바깥을 누르거나 Esc로도 닫힌다.
        await s.add_topic(s.project, "새 손님", 0)
        await drag(page, middle, -170)
        await is_open(page)
        await lists(page, "새 손님", *CALLS)
        await tap_at(page, 20, 400)
        await is_closed(page)
        await drag(page, middle, -170)
        await is_open(page)
        await press(page, "Escape")
        await is_closed(page)

        # 다른 프로젝트로 옮기면 그 프로젝트의 주제다.
        await open_drawer(page)
        await page.tap(ROW, "영수증 모으기")
        await is_closed(page)
        await page.shows(TITLE, "영수증 모으기")
        await drag(page, middle, -170)
        await is_open(page)
        await lists(page, "영수증 모으기", "분기 계획")
        assert await page.evaluate(LIST_TOP) == 0


@async_test
@pytest.mark.parametrize("name, screen", [
    ("top0", {"width": WIDTH, "height": HEIGHT - 59, "insets": {"top": 0, "bottom": 34, "left": 0, "right": 0}}), ("small", {"width": 320, "height": 568}),
    ("landscape", LANDSCAPE)])
async def test_ac2_5_the_right_drawer_fits_every_screen(browser, hermes_home, name, screen):
    async with opened(browser, hermes_home, before=many_topics, screen=screen, scheme="light") as s:
        page = s.page
        await drag(page, (screen["width"] - 80, screen["height"] / 2), -170)
        await is_open(page)
        await lists(page, *CALLS)
        await page.shot(f"drawer-right-{name}")
        safe = (screen.get("insets") or SAFE_AREA)
        fits = await page.evaluate("""(() => {
            const panel = document.querySelector('.drawer-panel').getBoundingClientRect(), scroll = document.querySelector('.drawer-scroll');
            const inside = [...document.querySelectorAll('.drawer-new, .drawer-path-name, .drawer-row')].filter((node) => node.getClientRects().length).map((node) => node.getBoundingClientRect());
            return {left: panel.left, right: Math.max(...inside.map((box) => box.right)), start: Math.min(...inside.map((box) => box.left)), wide: scroll.scrollWidth - scroll.clientWidth,
                add: document.querySelector('.drawer-new').getBoundingClientRect().toJSON()};
        })()""")
        assert fits["left"] >= 52 and fits["wide"] == 0 and fits["start"] >= fits["left"] + 14, fits
        assert fits["right"] <= screen["width"] - safe["right"] - 14, fits
        # ＋는 서랍의 오른쪽 아래에 떠 있고 노치와 홈 막대를 피한다
        add = fits["add"]
        assert [add["width"], add["height"], add["right"]] == pytest.approx([56, 56, screen["width"] - safe["right"] - 16], abs=0.5), fits
        assert screen["height"] / 2 < add["top"] and add["bottom"] <= screen["height"] - safe["bottom"], fits


async def artifact_chat(s: Room) -> None:
    await s.answer('만들었어요.\n\n````hejo-artifact id="trip" type="document" title="여행 일정"\n# 1일 차\n````\n')


@async_test
async def test_ac2_2_places_and_gestures_that_must_not_open_the_drawer(browser, hermes_home):
    async with opened(browser, hermes_home, answers=(LONG, LONG, NARROW, WIDE, ANSWER)) as s:
        page = s.page
        table = "[data-wide].md-table"
        await page.shows(table)
        for selector in (table, ".md-code pre[data-wide]"):
            left = f"document.querySelector({json.dumps(selector)}).scrollLeft"
            start = await spot(page, selector)
            async with never_opens(page, selector):
                await drag(page, start, 170)   # 이미 왼쪽 끝이다
                await drag(page, start, -120)
                await page.until(lambda left=left: page.evaluate(left + " > 60"), "표나 코드만 옆으로 넘어감")
                await drag(page, start, 60)
        assert await page.evaluate("[document.querySelector('.chat-scroll').scrollLeft, scrollX]") == [0, 0]

        await page.type(INPUT, "쓰던 글")
        async with never_opens(page, "입력칸"):
            await drag(page, (140, (await spot(page, INPUT))[1]), 170)
            await drag(page, (240, (await spot(page, INPUT))[1]), -170)
        await page.evaluate("document.activeElement.blur()")

        await page.evaluate(f"{SCROLLER}.scrollTop = {SCROLLER}.scrollHeight")
        await settled(page)
        bubble = await spot(page, TEXT, ANSWER)
        top = await page.evaluate(SCROLLER + ".scrollTop")
        async with never_opens(page, "세로 스크롤"):
            await drag(page, bubble, 60, 220)
            await page.until(lambda: page.evaluate(f"{SCROLLER}.scrollTop < {top} - 60"), "세로로 움직임")
        await page.evaluate(f"{SCROLLER}.scrollTop = {SCROLLER}.scrollHeight")
        await settled(page)

        bubble = await spot(page, TEXT, ANSWER)
        async with never_opens(page, "글자를 고른 상태"):
            await page.evaluate("getSelection().selectAllChildren([...document.querySelectorAll('.chatrow-text')].at(-1))")
            await drag(page, bubble, 170)
            await page.evaluate("getSelection().selectAllChildren([...document.querySelectorAll('.chatrow-text')].at(-1))")
            await drag(page, bubble, -110)
            await page.evaluate("getSelection().removeAllRanges()")
        async with never_opens(page, "두 손가락"):
            both = (bubble, (bubble[0], bubble[1] + 60))
            await touch(page, "touchStart", *both)
            await move(page, bubble, 170, 0, 250, fingers=2)
            await touch(page, "touchEnd")
        async with never_opens(page, "오래 누른 뒤의 움직임"):
            await touch(page, "touchStart", bubble)
            await asyncio.sleep(0.6)
            await page.evaluate("getSelection().removeAllRanges()")  # 고른 글자가 아니라 누른 시간으로 막는 것을 본다
            await move(page, bubble, 170, 0, 250)
            await touch(page, "touchEnd")
        await page.evaluate("getSelection().removeAllRanges()")

        await drag(page, bubble, 170)  # 같은 자리에서 같은 손짓이면 열린다
        await is_open(page)


@async_test
async def test_ac2_2_nothing_slides_out_over_sheets_confirms_results_and_the_secure_screen(browser, hermes_home):
    async with opened(browser, hermes_home, before=artifact_chat) as s:
        page = s.page
        start = await spot(page, TEXT, "만들었어요.")

        async def blocked(what: str, cover: str) -> None:
            await page.shows(cover)
            await settled(page)
            async with never_opens(page, what):
                await drag(page, start, 170, ms=100)
            await page.shows(cover)

        await page.tap(css("chathead-menu"))
        await blocked("작은 창", css("sheet", name="topicmenu"))
        await page.tap(css("topicmenu-archive"))
        await blocked("확인", css("confirm"))
        await page.tap(css("confirm-cancel"))
        await page.tap(css("setting-model"))
        await blocked("아래 창", css("sheet", name="agent"))
        await page.tap(css("sheet-close"))
        await page.gone(SHEET)
        await page.tap(css("artifact-chip"))
        await blocked("결과물", css("artifact-view"))
        await page.tap(css("artifact-close"))
        await page.gone(css("artifact-view"))
        s.server.secure.add(s.topic, "screen")
        await page.tap(css("secure-open"))
        await blocked("보안 화면", css("screen-view"))
        await page.tap(css("screen-close"))
        await page.gone(css("screen-view"))
        await drag(page, await spot(page, TEXT, "만들었어요."), 170)
        await is_open(page)


@async_test
async def test_ac2_3_tapping_the_picture_or_the_title_opens_and_every_way_out_returns_the_focus(browser, hermes_home):
    async with opened(browser, hermes_home) as s:
        page = s.page
        focus = "document.activeElement?.dataset?.testid ?? null"
        ring = "getComputedStyle(document.activeElement).outlineStyle"
        assert await page.attrs(OPEN, "aria-expanded") == ["false"]
        title = await page.box(TITLE)
        ways = (
            ("관제실 창", (50, SAFE_AREA["top"] + 30), lambda: press(page, "Escape")),
            ("제목", (title["x"] + 20, title["y"] + title["height"] / 2), lambda: tap_at(page, 370, 600)),
            ("상태 글", (250, title["y"] + title["height"] / 2), lambda: drag(page, (250, 600), -200)),
        )
        for name, point, leave in ways:
            await tap_at(page, *point)
            await is_open(page)
            assert await page.evaluate(focus) == "drawer", name  # 검색칸에 초점이 가면 키보드가 뜬다
            assert await page.evaluate(f"document.querySelector({json.dumps(OPEN)}).getAttribute('aria-expanded')") == "true"
            await leave()
            await is_closed(page)
            assert await page.evaluate(focus) == "header-open", name
            assert await page.evaluate(ring) == "none", name  # 손으로 쓰는 동안에는 머리에 테두리가 생기지 않는다
        assert s.server.count("GET", RECENT) == 1 + len(ways)  # 연결할 때와 열 때마다 한 번. 닫을 때는 읽지 않는다
        await press(page, "Tab")
        await press(page, "Tab", shift=True)
        assert [await page.evaluate(focus), await page.evaluate(ring)] == ["header-open", "solid"]  # 자판으로 옮겨 다닐 때는 보인다
        await tap_at(page, 200, 500)
        assert await page.evaluate(f"getComputedStyle(document.querySelector({json.dumps(OPEN)})).outlineStyle") == "none"


@async_test
async def test_ac2_4_opening_keeps_the_place_the_draft_and_following_and_closes_the_keyboard(browser, hermes_home):
    async with opened(browser, hermes_home, before=long_chat) as s:
        page = s.page
        await page.shows(TEXT, "30번 글.")
        await page.type(INPUT, "쓰던 글")
        await keyboard(page, 480)
        await settled(page)
        await drag(page, (60, 250), 170)
        await is_open(page)
        assert await page.evaluate("document.activeElement.dataset.testid") == "drawer"  # 입력칸의 초점이 빠져 키보드가 닫힌다
        await keyboard(page, None)
        await close_drawer(page)

        await page.evaluate(f"{SCROLLER}.scrollTop -= 900")
        await settled(page)
        state =f"[{SCROLLER}.scrollTop, {SCROLLER}.scrollHeight, document.querySelector({json.dumps(INPUT)}).value]"
        before = await page.evaluate(state)
        assert before[2] == "쓰던 글"
        await drag(page, (60, 400), 170)
        await is_open(page)
        assert await page.evaluate(state) == before
        await drag(page, (300, 500), -170)
        await is_closed(page)
        assert await page.evaluate(state) == before and await page.count(css("chat-latest")) == 1

        # 답을 따라가는 중이면 서랍이 덮은 동안에도 따라간다.
        await page.tap(css("chat-latest"))
        first, second = Gate(), Gate()
        s.fake.script(HEAD, Delta("하나.\n\n" * 6), Wait(first), Delta("둘.\n\n" * 12), Wait(second), Delta("셋.\n\n" * 12), Complete())
        await send(s.env, s.topic, "길게 써 줘")
        await page.shows(TEXT, "하나.")
        bottom = f"Math.round({SCROLLER}.scrollHeight - {SCROLLER}.clientHeight - {SCROLLER}.scrollTop)"
        await open_drawer(page)
        first.open()
        await becomes(page, "[...document.querySelectorAll('.chatrow-text')].at(-1).innerText.includes('둘.')", True, "가려진 동안 늘어남")
        await becomes(page, bottom, 0, "가려진 동안 맨 아래")
        await close_drawer(page)
        second.open()
        await page.shows(TEXT, "셋.")
        await s.env.idle()
        await becomes(page, bottom, 0, "닫은 뒤에도 맨 아래")
        assert await page.value(INPUT) == "쓰던 글"


@async_test
async def test_ac2_1_the_drawer_opens_during_a_call(browser, hermes_home):
    """통화 단추의 동작은 전과 같고(AC-4.5), 통화는 서랍을 막지 않는다."""
    async with opened(browser, hermes_home, voice=True) as s:
        page = s.page
        await page.tap(css("voice-call"))
        await page.shows(css("voice-topic"), "통화 중")
        assert len(s.server.voice.sessions) == 1
        await drag(page, await spot(page, TEXT, ANSWER), 170)
        await is_open(page)
        assert (await page.voice_state())["live_tracks"] == 1
        await close_drawer(page)
        await page.tap(css("voice-topic"))
        await page.shows(css("voice-bar"))
        await drag(page, (60, 300), 170)
        await is_open(page)
        await close_drawer(page)
        await page.tap(css("voice-hangup"))
        await page.shows(css("voice-call"))


@async_test
async def test_ac7_2_the_drawer_works_with_reduced_motion(browser, hermes_home):
    async with opened(browser, hermes_home, still=True) as s:
        page = s.page
        assert await page.evaluate("matchMedia('(prefers-reduced-motion: reduce)').matches")
        times = "[...document.querySelectorAll('.drawer-panel, .drawer-shade, .office, .header-line')].map((el) => parseFloat(getComputedStyle(el).transitionDuration) < .001)"
        assert await page.evaluate(times) == [True] * 4
        await open_drawer(page)
        await press(page, "Escape")
        await is_closed(page)
        await drag(page, await spot(page, TEXT, ANSWER), 170)
        await is_open(page)
        await drag(page, (300, 500), -170)
        await is_closed(page)


# -- REQ-3 서랍 내용 ------------------------------------------------------------------------------------------------
CUSTOMERS = {"고객 A": "instagram_" + "1".zfill(32), "고객 B": "instagram_" + "2".zfill(32)}


async def customer_card(s: Room, name: str, label: str = "승인 대기", buttons: tuple[str, ...] = ("승인", "거절", "의견", "종결")) -> None:
    s.env.customers.add_card("mira", CUSTOMERS[name], card_board(label, next_buttons=buttons), delivery_id=f"dlv-{label}", ts=s.env.clock.now().timestamp() + 2)
    await s.env.runtime.customers.run_once()


async def quiet_customers(s: Room) -> None:
    """랜딩 페이지에 끝난 고객 대화 둘. 모든 대화의 글을 이미 읽었다."""
    await seeded(s)
    project = await s.env.ok(await s.env.get(f"/projects/{s.world.project_id}"))
    await s.env.ok(await s.env.put(f"/projects/{project['id']}/customer-channel", {"profile": "mira", "sources": ["instagram"]}))
    for name, root in CUSTOMERS.items():
        s.env.customers.add_session("mira", root, cwd=project["workspace_path"], title=name)
        s.env.customers.add_text("mira", root, "문의", ts=s.env.clock.now().timestamp() + 1)
    await s.env.runtime.customers.run_once()
    for minutes, (name, root) in enumerate(CUSTOMERS.items(), 1):
        s.server.store.run("UPDATE topics SET title = ? WHERE origin_session_id = ?", (name, root))
        s.aged(s.topic_id(name), minutes)
    await read_elsewhere(s, "주간 계획", *CUSTOMERS)


async def customers(s: Room) -> None:
    """고객 대화 둘 가운데 하나(고객 A)는 내 답을 기다린다."""
    await quiet_customers(s)
    await customer_card(s, "고객 A")
    s.aged(s.topic_id("고객 A"), 1)


@async_test
async def test_ac3_1_recent_topics_of_every_project_and_opening_one_in_another_project(browser, hermes_home):
    async with opened(browser, hermes_home, before=customers) as s:
        page = s.page
        await open_drawer(page)
        await lists(page, "고객 A", *SEEDED[:3])  # AC-3.8: 처음에는 4줄이다. 끝난 고객 대화(고객 B)는 없다
        rows = await page.texts(ROW)
        assert [row.split("\n")[1:] for row in rows] == [
            ["랜딩 페이지 · 1분 전", "확인 필요"], ["관제실 · 2분 전"], ["회계 정리 · 5분 전"], ["랜딩 페이지 · 10분 전"]], rows
        current = f"[...document.querySelectorAll({json.dumps(ROW + '[aria-current=true]')})].map((el) => el.dataset.topicId)"
        assert await page.evaluate(current) == [s.topic]
        await page.shot("drawer-dark")

        await page.tap(MORE)
        await lists(page, "고객 A", *SEEDED)
        await page.gone(MORE)

        await page.tap(PROJECT, "랜딩 페이지")  # 프로젝트 안에는 끝난 고객 대화도 있다
        await lists(page, "고객 A", "고객 B", "주간 계획", "헤드라인 후보")
        await page.tap(css("drawer-back"))

        await page.tap(ROW, "영수증 모으기")
        await is_closed(page)
        await page.shows(TITLE, "영수증 모으기")
        await status_is(page, "회계 정리 · 쉬는 중")
        await page.shows(css("chat-empty"))
        await open_drawer(page)
        await lists(page, "고객 A", *SEEDED[:3])  # 닫았다 열면 다시 4줄이다
        assert await page.evaluate(current) == [s.topic_id("영수증 모으기")]
        await page.tap(ROW, "주간 계획")
        await is_closed(page)
        await page.shows(TEXT, "이번 주 할 일을 정리했어요.")


@async_test
async def test_ac3_8_no_more_button_with_four_topics(browser, hermes_home):
    async with opened(browser, hermes_home) as s:
        await s.add_topic(s.project, "내일 할 일", 20)
        await open_drawer(s.page)
        await s.page.until(lambda: _count_is(s.page, ROW, 4), "네 줄")
        assert await s.page.count(MORE) == 0
        await close_drawer(s.page)
        await s.add_topic(s.project, "모레 할 일", 30)
        await open_drawer(s.page)
        await s.page.shows(MORE)
        assert await s.page.count(ROW) == 4


async def _count_is(page: Page, selector: str, count: int) -> bool:
    return await page.count(selector) == count


async def crowded(s: Room) -> None:
    await seeded(s)
    for number in range(1, 15):
        await s.add_project(f"보기 프로젝트 {number}", "nova")


@async_test
async def test_ac3_2_inside_a_project_and_back_to_the_same_place(browser, hermes_home):
    async with opened(browser, hermes_home, before=crowded) as s:
        page = s.page
        top = "document.querySelector('.drawer-scroll').scrollTop"
        await open_drawer(page)
        await page.tap(MORE)
        await lists(page, *SEEDED)
        await page.shows(PROJECT, "보기 프로젝트 14")
        await page.evaluate(top + " = 330")
        await frames(page)
        assert await page.evaluate(top) == 330
        await page.tap(PROJECT, "회계 정리")
        await lists(page, "영수증 모으기", "분기 계획")
        assert await page.evaluate(top) == 0 and await page.count(PROJECT) == 0
        assert (await page.texts(ROW + " .drawer-flight"))[0].startswith("HJ")
        assert "5분 전" in await page.evaluate("document.querySelector('.drawer-item .drawer-row').getAttribute('aria-label')")
        await page.tap(css("drawer-back"))
        await lists(page, *SEEDED)
        assert await page.evaluate(top) == 330

        # 새 주제(＋)는 지금 보는 프로젝트에 만든다(AC-3.6).
        await page.tap(PROJECT, "회계 정리")
        await lists(page, "영수증 모으기", "분기 계획")
        assert await page.attrs(css("drawer-new"), "aria-label") == ["회계 정리에 새 주제"]
        await page.tap(css("drawer-new"))
        await page.shows(css("newtopic"))
        await page.tap(css("newtopic-cancel"))
        await page.gone(SHEET)
        await page.shows(css("drawer-back"))  # 그만두면 보던 목록 그대로다
        await page.tap(css("drawer-new"))
        await page.type(css("newtopic-input"), "세금 신고 준비")
        await page.tap(css("newtopic-send"))
        await is_closed(page)
        await page.shows(TEXT, "세금 신고 준비")
        await page.shows(css("stream-state"), "회계 정리")
        made = s.one("SELECT p.name FROM messages m JOIN topics t ON t.id = m.topic_id JOIN projects p ON p.id = t.project_id "
                     "WHERE m.text = '세금 신고 준비'")
        assert made == "회계 정리"


@async_test
async def test_ac3_3_search_across_projects(browser, hermes_home):
    async with opened(browser, hermes_home, before=seeded) as s:
        page, note = s.page, ".drawer-note"
        await open_drawer(page)
        await page.tap(SEARCH)
        await page.call("Input.imeSetComposition", {"text": "계", "selectionStart": 1, "selectionEnd": 1})  # 조합이 끝나지 않은 글자도 찾는다
        await lists(page, "주간 계획", "분기 계획")
        assert await page.value(SEARCH) == "계"
        await page.compose(SEARCH, ["계호", "계획"], "계획")
        await lists(page, "주간 계획", "분기 계획")
        assert await page.value(SEARCH) == "계획"
        assert await page.count(PROJECT) == 0

        held = s.server.hold("GET", RECENT, times=1)
        await page.type(SEARCH, " 없음")
        await asyncio.wait_for(held.reached.wait(), 5)
        await page.shows(note, "찾는 중")
        held.release()
        await page.shows(css("drawer-empty"), "검색 결과가 없어요.")

        await page.tap("[aria-label='검색어 지우기']")
        await lists(page, *SEEDED[:4])
        assert await page.value(SEARCH) == "" and await page.count(PROJECT) == 3
        assert await page.evaluate("document.activeElement.dataset.testid") == "drawer-search"

        # 늦게 온 이전 검색의 답이 새 답을 덮지 않는다.
        late = s.server.hold("GET", RECENT, times=1)
        await page.type(SEARCH, "분기")
        await asyncio.wait_for(late.reached.wait(), 5)
        await page.evaluate(f"document.querySelector({json.dumps(SEARCH)}).select()")
        await page.call("Input.insertText", {"text": "헤드라인"})
        await lists(page, "헤드라인 후보")
        done = sum(r.path == RECENT and r.status == 200 for r in s.server.requests)
        late.release()
        await wait_for(lambda: sum(r.path == RECENT and r.status == 200 for r in s.server.requests) > done)
        await asyncio.sleep(0.3)
        assert await names(page) == ["헤드라인 후보"]

        s.server.fail("GET", RECENT, 503, BUSY)
        await page.evaluate(f"document.querySelector({json.dumps(SEARCH)}).select()")
        await page.call("Input.insertText", {"text": "영수증"})
        await page.shows(note, "검색하지 못했어요.")
        assert await page.count(css("drawer-empty")) == 0
        await page.tap(css("drawer-reload"))
        await lists(page, "영수증 모으기")
        await page.gone(note)
        await page.tap(ROW, "영수증 모으기")
        await is_closed(page)
        await page.shows(TITLE, "영수증 모으기")


@async_test
async def test_ac3_4_long_press_renames_archives_and_deletes_a_topic_of_another_project(browser, hermes_home):
    async with opened(browser, hermes_home, before=seeded) as s:
        page = s.page
        receipt, weekly = s.topic_id("영수증 모으기"), s.world.topic_id
        await open_drawer(page)

        async def hold(topic_id: str) -> None:
            await page.long_press(css("topic-item", topic_id=topic_id))
            await page.shows(css("sheet", name="topicmenu"))
            await frames(page, 3)
            assert await page.texts(TITLE) == ["오늘 할 일"]  # 손을 떼도 그 주제가 열리지 않는다
            assert await page.count(css("sheet", name="topicmenu")) == 1 and (await panel(page))["open"]
            assert await page.count(css("chathead-copy")) == await page.count(css("chathead-shield")) == 0  # 열린 대화의 것이다

        await hold(receipt)
        await page.tap(css("topicmenu-rename"))
        await page.shows(css("rename-input"))
        assert await page.value(css("rename-input")) == "영수증 모으기"
        await page.call("Input.insertText", {"text": "영수증 정리"})  # 열 때 글이 모두 골라져 있어 바뀐다
        await page.tap(css("rename-save"))
        await page.gone(SHEET)
        await lists(page, "오늘 할 일", "영수증 정리", "주간 계획", "내일 할 일")
        assert s.one("SELECT title FROM topics WHERE id = ?", receipt) == "영수증 정리"
        assert await page.evaluate("document.activeElement.dataset.topicId") == receipt  # 초점은 누른 줄로 돌아온다

        await hold(receipt)
        await page.tap(css("topicmenu-archive"))
        await page.shows(css("confirm"), "영수증 정리")
        await page.tap(css("confirm-cancel"))
        await page.gone(css("confirm"))
        assert s.one("SELECT archived FROM topics WHERE id = ?", receipt) == 0
        await hold(receipt)
        await page.tap(css("topicmenu-archive"))
        await page.tap(css("confirm-ok"))
        await lists(page, "오늘 할 일", "주간 계획", "내일 할 일", "헤드라인 후보")  # 빠진 자리는 다음 줄이 채운다
        assert s.one("SELECT archived FROM topics WHERE id = ?", receipt) == 1

        await hold(weekly)
        await page.tap(css("topicmenu-delete"))
        await page.tap(css("confirm-ok"))
        await lists(page, "오늘 할 일", "내일 할 일", "헤드라인 후보", "분기 계획")
        assert s.one("SELECT count(*) FROM topics WHERE id = ?", weekly) == 0
        await is_open(page)  # 창이 닫혀도 서랍은 열린 채이고 뒤의 대화도 그대로다
        assert await page.texts(TITLE) == ["오늘 할 일"]

        # 움직이다 멈춘 손가락은 길게 누른 것이 아니다.
        row = await spot(page, ROW, "헤드라인 후보")
        await touch(page, "touchStart", row)
        await move(page, row, 0, 16, 60)
        await asyncio.sleep(0.6)
        await touch(page, "touchEnd")
        await frames(page, 3)
        assert await page.count(SHEET) == 0 and (await panel(page))["open"]


@async_test
async def test_ac3_5_the_order_stays_while_open_and_only_the_marks_change(browser, hermes_home):
    async with opened(browser, hermes_home, before=seeded) as s:
        page = s.page
        await open_drawer(page)
        await page.tap(MORE)
        await lists(page, *SEEDED)
        weekly = css("topic-item", topic_id=s.world.topic_id)
        assert await page.texts(weekly + " .drawer-badge") == []

        gate = Gate()
        s.fake.script("mira", Delta("쓰는 중"), Wait(gate), Complete())
        await send(s.env, s.world.topic_id, "이어서 해 줘", ["mira"])
        await page.shows(weekly + " .drawer-badge", "진행 중")
        await page.shows(weekly, "방금")
        assert await names(page) == SEEDED
        gate.open()
        await s.env.idle()
        await page.gone(weekly + " .drawer-badge")
        await page.until(lambda: page.evaluate(f"document.querySelector({json.dumps(weekly)}).ariaLabel.includes('새 글')"), "새 글")
        last = s.one("SELECT last_message_at FROM topics WHERE id = ?", s.world.topic_id)
        await wait_for(lambda: format_ts(s.env.clock.now()) > last)  # 때는 초까지만 적힌다. 같은 초면 순서를 가릴 수 없다
        await s.waits(s.topic_id("분기 계획"), "nova", Approval(request_id="req_quarter"))
        await page.shows(css("topic-item", topic_id=s.topic_id("분기 계획")), "확인 필요")
        assert await names(page) == SEEDED

        await s.env.ok(await s.env.post(f"/topics/{s.topic_id('내일 할 일')}/archive"))  # 다른 기기에서 보관했다. 삭제는 알리는 이벤트가 없다(계약 6절)
        await lists(page, "오늘 할 일", "영수증 모으기", "주간 계획", "헤드라인 후보", "분기 계획")
        await close_drawer(page)
        await open_drawer(page)
        await lists(page, "분기 계획", "주간 계획", "오늘 할 일", "영수증 모으기")  # 다시 열면 새 순서다


@async_test
async def test_ac3_3_and_3_6_failed_reading_and_a_lost_connection_can_be_retried(browser, hermes_home):
    async def fails(s: Room) -> None:
        await seeded(s)
        s.server.fail("GET", RECENT, 503, BUSY, times=2)  # 연결할 때와 서랍을 열 때

    async with opened(browser, hermes_home, before=fails) as s:
        page = s.page
        await open_drawer(page)
        await page.shows(".drawer-note", "최근 대화를 읽지 못했어요.")
        assert await page.count(ROW) == 0 and await page.count(PROJECT) == 3  # 프로젝트로는 들어갈 수 있다
        await page.tap(css("drawer-reload"))
        await lists(page, *SEEDED[:4])
        await page.gone(css("drawer-reload"))

        await page.shows(css("drawer-stream"), "연결됨")
        assert await page.count(css("drawer-reconnect")) == 0
        # 스스로 다시 잇는 타이머를 멀리 미뤄, 이어지면 단추가 한 일이다.
        await page.evaluate("""(() => {
            const real = window.setTimeout;
            window.setTimeout = (fn, ms = 0, ...rest) => real(fn, ms >= 700 && ms <= 40000 ? ms * 100 : ms, ...rest);
        })()""")
        s.server.go_offline()
        await page.shows(css("drawer-stream"), "재연결 중")
        await page.shows(css("drawer-reconnect"))
        await lists(page, *SEEDED[:4])  # 끊겨도 받은 목록은 남는다
        s.server.go_online()
        streams = s.server.count("GET", API + "/events")
        await asyncio.sleep(1.5)
        assert s.server.count("GET", API + "/events") == streams
        await page.tap(css("drawer-reconnect"))
        await page.shows(css("toast"), "다시 연결하고 있어요.")
        await page.shows(css("drawer-stream"), "연결됨")
        await page.gone(css("drawer-reconnect"))


@async_test
async def test_ac3_6_notifications_account_and_a_fresh_drawer_after_closing(browser, hermes_home):
    async with opened(browser, hermes_home, before=crowded) as s:
        page = s.page
        await open_drawer(page)
        assert await page.count(css("drawer-user")) == await page.count(css("logout")) == 0
        await page.tap(css("drawer-notify"))
        await page.shows(css("sheet", name="notify"))
        await page.tap(css("sheet-close"))
        await page.gone(SHEET)
        assert (await panel(page))["open"] and await page.evaluate("document.activeElement.dataset.testid") == "drawer-notify"

        # 펼치고 내리고 들어가고 찾은 것은 닫으면 모두 처음으로 돌아간다.
        await page.tap(css("drawer-account"))
        await page.shows(css("drawer-user"), OWNER.display_name)
        await page.tap(MORE)
        await page.tap(PROJECT, "보기 프로젝트 9")
        await page.shows(css("drawer-empty"), "주제가 없어요.")
        await page.type(SEARCH, "계획")
        await lists(page, "주간 계획", "분기 계획")
        await close_drawer(page)
        await open_drawer(page)
        await lists(page, *SEEDED[:4])
        assert await page.value(SEARCH) == "" and await page.count(css("drawer-back")) == await page.count(css("logout")) == 0
        assert await page.evaluate("document.querySelector('.drawer-scroll').scrollTop") == 0

        await page.tap(css("drawer-account"))
        await page.tap(css("logout"))
        await page.shows(css("login-form"))
        await wait_for(lambda: s.server.sessions == {})
        left = await page.evaluate("document.documentElement.outerHTML")
        assert [word for word in (*SEEDED, "보기 프로젝트", OWNER.display_name) if word in left] == []


# -- 확인 필요와 새 글(docs/changes/customer-waits/design.md 3절) ---------------------------------------------------------
# 점은 읽어 주지 않으므로 켜진 점과 이름표의 '새 글'이 늘 함께인지도 본다.
NEWS = """[...document.querySelectorAll('.drawer [data-testid="topic-item"], .drawer [data-testid="project-item"]')].filter((row) => row.checkVisibility()).flatMap((row) => {
    const name = row.querySelector('.drawer-name').textContent, isLit = row.querySelector('.drawer-dot').matches('.drawer-dot-on');
    const isSaid = row.ariaLabel.split(', ').includes('새 글');
    return isLit !== isSaid ? [`${name}: 점 ${isLit}, 말 ${isSaid}`] : isLit ? [name] : [];
})"""
HEAD_NEWS = """[document.querySelector('.header-dot').checkVisibility(), document.querySelector('.header-open').ariaLabel.includes('다른 대화에 새 글')]"""


async def news(page: Page, *rows: str) -> None:
    """서랍에서 새 글이 있다고 하는 줄이 위에서부터 이것뿐이 된다."""
    await becomes(page, NEWS, list(rows), "새 글이 있는 줄")


async def head_news(page: Page, isNew: bool) -> None:
    await becomes(page, HEAD_NEWS, [isNew, isNew], "머리의 새 글 점")


async def read_elsewhere(s: Room, *titles: str) -> None:
    """다른 기기에서 그 대화를 끝까지 읽었다."""
    for topic_id in map(s.topic_id, titles):
        await s.env.ok(await s.env.post(f"/topics/{topic_id}/read", {"seq": s.one("SELECT max(seq) FROM messages WHERE topic_id = ?", topic_id)}))


def is_read(s: Room, title: str) -> bool:
    """서버에 저장된 읽은 자리가 마지막 글이다."""
    return s.one("SELECT r.read_seq = (SELECT max(seq) FROM messages WHERE topic_id = t.id) FROM topics t JOIN topic_reads r ON r.topic_id = t.id WHERE t.id = ?",
                 s.topic_id(title)) == 1


@async_test
async def test_ac1_5_a_card_that_asks_waits_until_it_is_closed_and_an_auto_answer_is_only_new(browser, hermes_home):
    async with opened(browser, hermes_home, before=quiet_customers) as s:
        page, waiting, badge = s.page, css("header-waiting"), css("topic-item", topic_id=s.topic_id("고객 A")) + " .drawer-badge"
        await head_news(page, False)
        await customer_card(s, "고객 B", "자동 전송", ())
        await head_news(page, True)
        await customer_card(s, "고객 A", "확인 필요", ("의견", "종결"))
        await page.shows(waiting, "확인 1")
        await page.shot("ask-head")

        await open_drawer(page)
        await page.shows(badge, "확인 필요")
        await news(page, "고객 A", "랜딩 페이지")  # 끝난 고객 대화는 최근 대화에 없고 프로젝트 줄이 대신 알린다
        assert await page.texts(".drawer-badge") == ["확인 필요"]
        assert await page.texts(css("project-item", project_id=s.world.project_id) + " .drawer-waiting") == ["확인 필요 1"]
        await page.shot("ask-drawer")
        await page.tap(PROJECT, "랜딩 페이지")
        await news(page, "고객 A", "고객 B")
        assert await page.texts(".drawer-badge") == ["확인 필요", "DEPARTED", "DEPARTED", "DEPARTED"]
        await page.shot("ask-project")
        await close_drawer(page)

        assert await page.texts(waiting) == ["확인 1"]  # 두 카드가 모두 온 뒤에도 자동답변은 세지 않았다
        await page.tap(waiting)
        await page.shows(TITLE, "고객 A")
        s.fake.script("mira", Complete(text="종결했어요."))
        await page.tap(css("card-next"), "종결")
        await page.gone(waiting)
        await page.shows(TEXT, "종결했어요.")
        await open_drawer(page)
        await news(page, "랜딩 페이지")  # 남은 것은 고객 B의 자동답변이다
        assert await page.count(".drawer-badge") == 0


@async_test
async def test_ac3_3_messages_that_came_while_closed_are_marked_until_the_topic_is_opened(browser, hermes_home):
    async with opened(browser, hermes_home, before=quiet_customers) as s:
        page = s.page

        async def reopen() -> None:
            await page.goto(s.server.url)
            await page.shows(css("stream-state", state="live"), timeout=20)
            await page.shows(TITLE, "오늘 할 일")

        await open_drawer(page)
        await news(page)
        await page.goto("about:blank")
        await s.answer("닫은 사이 정리했어요.", topic=s.world.topic_id, profile="mira")
        await s.answer("닫은 사이 모았어요.", topic=s.topic_id("영수증 모으기"), profile="nova")
        await customer_card(s, "고객 B", "자동 전송", ())

        await reopen()
        await head_news(page, True)
        await settled(page)
        await page.shot("news-head")
        await open_drawer(page)
        await becomes(page, f"{NEWS}.sort()", sorted(["주간 계획", "영수증 모으기", "랜딩 페이지", "회계 정리"]), "새 글이 있는 줄")  # 두 답은 같은 초라 순서를 가릴 수 없다
        await page.shot("news-drawer")

        await page.tap(ROW, "주간 계획")
        await is_closed(page)
        await page.shows(TEXT, "닫은 사이 정리했어요.")
        await wait_for(lambda: is_read(s, "주간 계획"))
        await open_drawer(page)
        await news(page, "영수증 모으기", "랜딩 페이지", "회계 정리")
        await page.tap(PROJECT, "랜딩 페이지")
        await news(page, "고객 B")
        await page.tap(ROW, "고객 B")
        await is_closed(page)
        await wait_for(lambda: is_read(s, "고객 B"))

        await reopen()
        await head_news(page, True)  # 새 글 목록을 다 읽은 뒤다
        await open_drawer(page)
        await news(page, "영수증 모으기", "회계 정리")  # 읽은 둘은 돌아오지 않는다
        await page.tap(ROW, "영수증 모으기")
        await is_closed(page)
        await head_news(page, False)
        await wait_for(lambda: is_read(s, "영수증 모으기"))


@async_test
async def test_ac3_6_a_topic_read_on_another_device_loses_its_mark_when_the_drawer_opens(browser, hermes_home):
    async def two_new(s: Room) -> None:
        await seeded(s, read=False)
        await s.answer("모았어요.", topic=s.topic_id("영수증 모으기"), profile="nova")

    async with opened(browser, hermes_home, before=two_new) as s:
        page = s.page
        streams = s.server.count("GET", API + "/events")
        await open_drawer(page)
        await news(page, "영수증 모으기", "주간 계획", "랜딩 페이지", "회계 정리")
        await close_drawer(page)
        await read_elsewhere(s, "주간 계획")
        await open_drawer(page)
        await news(page, "영수증 모으기", "회계 정리")
        await close_drawer(page)
        await read_elsewhere(s, "영수증 모으기")
        await head_news(page, True)  # 읽음에는 이벤트가 없어 열 때까지는 남는다
        await open_drawer(page)
        await news(page)
        await head_news(page, False)
        assert s.server.count("GET", API + "/events") == streams  # 다시 연결해서 안 것이 아니다


@async_test
async def test_ac3_2_and_3_4_the_open_topic_never_lights_the_head_and_is_read_only_when_uncovered(browser, hermes_home):
    async with opened(browser, hermes_home, before=quiet_customers) as s:
        page = s.page
        await head_news(page, False)
        await page.evaluate("""(() => {
            const dot = document.querySelector('.header-dot');
            window.__lit = false;
            new MutationObserver(() => { window.__lit ||= !dot.hidden; }).observe(dot, {attributes: true, attributeFilter: ['hidden']});
        })()""")  # 잠깐이라도 켜지면 남는다
        await s.answer("보는 동안 끝났어요.")
        await page.shows(TEXT, "보는 동안 끝났어요.")
        await wait_for(lambda: is_read(s, "오늘 할 일"))

        await open_drawer(page)
        await s.answer("가려진 동안 끝났어요.")
        await news(page, "오늘 할 일", "관제실")  # 서랍이 덮은 답은 읽은 것이 아니다
        assert not is_read(s, "오늘 할 일")
        await close_drawer(page)
        await wait_for(lambda: is_read(s, "오늘 할 일"))
        assert await page.evaluate("window.__lit") is False

        await customer_card(s, "고객 B", "자동 전송", ())  # 다른 대화의 글이면 켜진다
        await head_news(page, True)
        assert await page.evaluate("window.__lit") is True


async def banner_arrives(s: Room) -> tuple[dict[str, float], dict[str, float]]:
    """다른 주제의 답이 끝나 뜬 배너와 검색칸의 자리"""
    await s.answer("끝났어요.", topic=s.world.topic_id, profile="mira")
    await s.page.shows(css("banner", kind="completed"))
    await settled(s.page)
    return await s.page.box(css("banner")), await s.page.box(SEARCH)


@async_test
async def test_ac3_3_a_banner_over_the_open_drawer_leaves_the_search_free(browser, hermes_home):
    async with opened(browser, hermes_home, before=seeded) as s:
        page = s.page
        await open_drawer(page)
        assert await page.count(".drawer canvas") == 0  # 관제실 그림은 머리에만 있다
        banner, field = await banner_arrives(s)
        assert banner["top"] >= field["bottom"], (banner, field)
        await page.shot("drawer-banner")
        await page.tap(css("banner-close"))
        await page.gone(css("banner"))

        await page.tap(SEARCH)
        await keyboard(page, 480)
        banner, field = await banner_arrives(s)
        assert banner["top"] >= field["bottom"], (banner, field)
        await spot(page, SEARCH)
        await keyboard(page, None)
        await page.tap(css("banner-close"))
        await page.gone(css("banner"))

        await page.tap(PROJECT, "회계 정리")  # 프로젝트 안에서는 '뒤로'도 가리지 않는다
        await page.shows(css("drawer-back"))
        banner, _ = await banner_arrives(s)
        assert banner["top"] >= (await page.box(css("drawer-back")))["bottom"], banner


OFFICE_TEXT = "document.querySelector('.office').getAttribute('aria-label').replace('관제실, ', '')"


# -- REQ-4 머리 ---------------------------------------------------------------------------------------------------
async def head_stays(page: Page, height: int = 68, top: int = SAFE_AREA["top"], left: int = 12) -> None:
    """관제실 창, 제목과 상태, 단추들이 한 줄에 가운데를 맞춰 서고 겹치지 않는다."""
    await settled(page)
    box = await page.evaluate("""(() => {
        const box = (name) => document.querySelector(name).getBoundingClientRect(), middle = ({top, bottom}) => (top + bottom) / 2;
        const office = box('.office'), line = box('.header-line'), pill = box('.header-pill'), tools = box('#headtools');
        return {button: box('.header-open').bottom, office: [office.left, office.top, office.width, office.height],
            middles: [office, line, pill].map(middle), gaps: [line.left - office.right, tools.left - box('.header-title').right, tools.left - box('.header-status').right]};
    })()""")
    assert box["button"] == top + height, box
    assert box["office"] == pytest.approx([left, top + 3, (height - 9) * 84 / 59, height - 9], abs=0.5), box
    assert max(box["middles"]) - min(box["middles"]) < 1 and min(box["gaps"]) >= 9, box


SAMPLE = """(async (distance) => {
    const scroller = document.querySelector('.chat-scroll'), body = scroller.querySelector('.chat-body'), row = body.querySelector('.chatrow');
    scroller.scrollTop = scroller.scrollHeight - scroller.clientHeight - distance;
    const seen = new Set();
    for (const end = performance.now() + 450; performance.now() < end;) {
        seen.add([scroller.scrollTop, scroller.scrollHeight, body.offsetHeight, row.getBoundingClientRect().top, document.querySelector('.header-open').offsetHeight].join());
        await new Promise(requestAnimationFrame);
    }
    return seen.size;
})(%s)"""


@async_test
async def test_ac4_2_the_head_keeps_its_place_and_never_moves_the_chat(browser, hermes_home):
    async with opened(browser, hermes_home, before=long_chat) as s:
        page = s.page
        await page.shows(TEXT, "30번 글.")
        await head_stays(page)
        for distance in (40, 70, 700, 0):
            assert await page.evaluate(SAMPLE % distance) == 1, distance  # 지난 글을 보아도 머리와 대화의 자리가 한 값이다
        await page.swipe(".chat-scroll", 0, 300)  # 손가락으로 지난 글을 본다
        await head_stays(page)
        await page.tap(css("chat-latest"))

        await page.tap(INPUT)
        await keyboard(page, 480)
        await head_stays(page)
        await page.evaluate("document.activeElement.blur()")
        await keyboard(page, None)

        await s.waits(s.topic, HEAD, Approval(request_id="req_here"))
        await page.shows(css("approval-card"))
        await head_stays(page)
        await page.tap(css("approval-allow_once"))
        await page.gone(css("approval-card"))
        await s.env.idle()

        await resize(page, 700, 900, {"top": 0, "bottom": 0, "left": 0, "right": 0})
        await head_stays(page, top=0)
        await resize(page, 320, 693)  # 아주 좁거나 낮으면 줄어든다
        await head_stays(page, 52)
        await resize(page, **LANDSCAPE)
        await head_stays(page, 52, top=0, left=71)
        assert await page.evaluate("getComputedStyle(document.querySelector('.chat-body')).paddingTop") == "65px"  # 머리 52 + 13


@async_test
async def test_ac4_1_the_window_is_ringed_only_while_the_head_works(browser, hermes_home):
    async with opened(browser, hermes_home) as s:
        page, ring = s.page, "getComputedStyle(document.querySelector('.office')).boxShadow.includes('0px 0px 0px 3px')"
        await becomes(page, ring, False, "쉴 때의 테두리")
        gate = Gate()
        s.fake.script(HEAD, Delta("살펴보고 있어요."), Wait(gate), Complete(text="다 봤어요."))
        await send(s.env, s.topic, "일정을 정리해 줘")
        await becomes(page, ring, True, "일할 때의 테두리", 15)
        assert await page.attrs(css("stream-state"), "data-tone") == ["working"]
        gate.open()
        await s.env.idle()
        await becomes(page, ring, False, "다시 쉴 때의 테두리", 15)


async def many_chips(s: Room) -> None:
    await s.answer("\n\n".join(f'````hejo-artifact id="part-{n}" type="document" title="자료 {n}"\n# {n}\n````' for n in range(1, 11)))


@async_test
async def test_ac4_1_keyboard_focus_never_stays_behind_the_head(browser, hermes_home):
    async with opened(browser, hermes_home, before=many_chips) as s:
        page, chips = s.page, "[...document.querySelectorAll('.artifact-chip')]"
        await page.shows(css("artifact-chip", state="saved"), "자료 10")
        await settled(page)
        # 위쪽이 머리 아래로 나온 첫 칩에 초점을 두고, 바로 앞의 칩을 머리 뒤에 반쯤 숨긴다.
        at = await page.evaluate(f"(() => {{ const at = {chips}.findIndex((el) => el.getBoundingClientRect().top >= {HEAD_BOTTOM}); {chips}[at].focus({{preventScroll: true}}); return at; }})()")
        top = f"{chips}[{at - 1}].getBoundingClientRect().top"
        assert at > 0
        await page.evaluate(f"{SCROLLER}.scrollTop += {await page.evaluate(top)} - {HEAD_BOTTOM - 20}")
        await settled(page)
        assert await page.evaluate(top) < HEAD_BOTTOM
        await press(page, "Tab", shift=True)
        assert await page.evaluate(f"{chips}.indexOf(document.activeElement)") == at - 1
        await settled(page)
        assert await page.evaluate(top) > HEAD_BOTTOM


@pytest.mark.parametrize("scheme", ["dark", "light"])
@async_test
async def test_ac4_1_the_chat_passes_behind_the_head_without_showing_through(browser, hermes_home, scheme):
    async with opened(browser, hermes_home, before=long_chat, scheme=scheme) as s:
        page = s.page
        await page.shows(TEXT, "30번 글.")
        await page.hide()  # 관제실 그림을 멈춰 두 그림을 견줄 수 있게 한다
        await page.evaluate("document.activeElement?.blur()")

        async def look(top: float, height: float) -> str:
            clip = {"x": 0, "y": top, "width": WIDTH, "height": height, "scale": 1}
            return (await page.call("Page.captureScreenshot", {"format": "png", "clip": clip}))["data"]

        async def show_chat(isShown: bool) -> None:
            await page.evaluate(f"document.querySelector('.chat-list').style.visibility = {json.dumps('' if isShown else 'hidden')}")
            await frames(page)

        for name, scroll in (("end", 20), ("past", 700)):
            await page.evaluate(f"{SCROLLER}.scrollTop = {SCROLLER}.scrollHeight - {SCROLLER}.clientHeight - {scroll}")
            await settled(page)
            await page.shot(f"head-{name}-{scheme}")
            bottom = await head_bottom(page)
            behind = "[...document.querySelectorAll('.chatrow')].filter((el) => { const {top, bottom} = el.getBoundingClientRect(); return top < %s && bottom > 0; }).length"
            assert await page.evaluate(behind % bottom) > 0, "머리 뒤에 글이 있어야 뜻이 있다"
            shown = await look(0, bottom - 1), await look(bottom + 16, 120)
            await show_chat(False)
            hidden = await look(0, bottom - 1), await look(bottom + 16, 120)
            await show_chat(True)
            assert shown[0] == hidden[0], f"{name}: 머리에 대화가 비친다"
            assert shown[1] != hidden[1], f"{name}: 머리 바로 아래에는 대화가 보인다"
        await page.show()


@async_test
async def test_ac4_3_and_4_4_the_status_line_and_the_waiting_count(browser, hermes_home):
    async with opened(browser, hermes_home, before=seeded) as s:
        page, status, waiting = s.page, css("stream-state"), css("header-waiting")
        assert await page.texts(status) == [await page.evaluate(OFFICE_TEXT)]  # 헤드 대화는 관제실의 상태다
        assert await page.count(waiting) == 0

        await s.waits(s.world.topic_id, "mira", Approval(request_id="req_week"))
        await page.shows(waiting, "확인 1")
        await page.tap(waiting)  # 하나면 바로 그 주제를 연다
        await page.shows(TITLE, "주간 계획")
        await page.shows(css("approval-card"))
        assert await page.count(SHEET) == 0
        await status_is(page, "랜딩 페이지 · 허락 대기")

        await s.waits(s.topic, HEAD, Question(request_id="req_ask"))
        await page.shows(waiting, "확인 2")
        await page.tap(waiting)  # 여럿이면 목록을 연다
        await page.shows(css("sheet", name="waiting"))
        assert sorted(await page.attrs(css("pending-topic"), "data-topic-id")) == sorted([s.topic, s.world.topic_id])
        await page.tap(css("pending-topic", topic_id=s.topic))
        await page.gone(SHEET)
        await page.shows(css("question-card"))
        await page.tap(css("question-skip"))
        await page.shows(waiting, "확인 1")
        await page.tap(waiting)
        await page.tap(css("approval-allow_once"))
        await page.gone(waiting)
        await s.env.idle()
        await status_is(page, "랜딩 페이지 · 쉬는 중")

        s.server.go_offline()
        await page.shows(status, "재연결 중")  # 연결 문제가 먼저다
        assert "랜딩 페이지" not in (await page.texts(status))[0]
        s.server.go_online()
        await status_is(page, "랜딩 페이지 · 쉬는 중", 20)


@async_test
async def test_ac4_5_everything_in_the_topic_menu_works(browser, hermes_home):
    async with opened(browser, hermes_home, before=seeded) as s:
        page = s.page

        async def menu(name: str) -> None:
            await page.tap(css("chathead-menu"))
            await page.shows(css("sheet", name="topicmenu"))
            await page.tap(css(name))

        await page.tap(css("chathead-menu"))
        await page.shows(css("chathead-code"))
        code = s.one("SELECT flight_no FROM topics WHERE id = ?", s.topic)
        shown = (await page.texts(css("chathead-code")))[0]
        assert shown.endswith(str(code)) and await page.attrs(css("chathead-status"), "aria-label") == ["DEPARTED"]
        await page.tap(css("sheet-close"))
        await page.gone(SHEET)
        assert await page.evaluate("document.activeElement.dataset.testid") == "chathead-menu"

        await menu("chathead-copy")
        await page.shows(css("toast"), "복사")
        copied = await page.clipboard()
        assert ANSWER in copied and "오늘 일정을 알려 줘" in copied and shown in copied
        await menu("chathead-shield")
        await page.shows(css("shield-guide"), "맥 앱에서만")
        await page.tap(css("sheet-close"))
        await page.gone(SHEET)
        await menu("topicmenu-rename")
        await page.shows(css("rename-input"))
        await page.call("Input.insertText", {"text": "오늘 일정 정리"})
        await page.tap(css("rename-save"))
        await page.shows(TITLE, "오늘 일정 정리")
        assert s.one("SELECT title FROM topics WHERE id = ?", s.topic) == "오늘 일정 정리"
        await menu("topicmenu-archive")
        await page.tap(css("confirm-ok"))
        await wait_for(lambda: s.one("SELECT archived FROM topics WHERE id = ?", s.topic) == 1)
        await page.until(lambda: _title_is_not(page, "오늘 일정 정리"), "보관한 주제가 닫힘")

        await open_drawer(page)
        await page.tap(ROW, "주간 계획")
        await is_closed(page)
        await page.shows(TITLE, "주간 계획")
        await page.tap(css("chathead-menu"))
        await page.shows(css("chathead-copy"))
        assert await page.count(css("chathead-shield")) == 0  # 금고는 헤드 프로젝트에만 있다
        await page.tap(css("topicmenu-delete"))
        await page.shows(css("confirm"), "영구 삭제")
        await page.tap(css("confirm-ok"))
        await wait_for(lambda: s.one("SELECT count(*) FROM topics WHERE id = ?", s.world.topic_id) == 0)
        await page.until(lambda: _title_is_not(page, "주간 계획"), "지운 주제가 닫힘")


async def _title_is_not(page: Page, title: str) -> bool:
    return title not in await page.texts(TITLE)


# -- REQ-5 대화 ---------------------------------------------------------------------------------------------------
NAMES = """[...document.querySelectorAll('.chatrow-agent')].map((row) => {
    const name = row.querySelector('.chatrow-name'), head = name.parentElement, face = row.querySelector('[data-testid="message-avatar"]');
    const {width, height} = head.getBoundingClientRect();
    return {name: name.textContent, seen: width > 20 && height > 10, face: face.checkVisibility() && face.getBoundingClientRect().width > 10,
        read: head.checkVisibility() && head.closest('[aria-hidden="true"], [inert]') === null};
})"""


async def staffed(s: Room) -> None:
    """혼자 남은 프로젝트에 나간 직원의 글이 섞여 있고, 랜딩 페이지에는 두 직원이 답했다."""
    await s.answer("아틀라스가 확인했어요.", "아틀라스도 봐 줘", topic=s.world.topic_id, profile="atlas")
    accounts = await s.add_project("회계 정리", "nova", "atlas")
    topic = await s.add_topic(accounts, "영수증 모으기", 5)
    await s.answer("나간 직원의 답이에요.", topic=topic, profile="atlas")
    await s.answer("남은 직원의 답이에요.", topic=topic, profile="nova")
    assert (await s.env.delete(f"/projects/{accounts}/members/atlas")).status_code < 300


@async_test
async def test_ac5_1_names_and_faces_only_where_they_tell_something(browser, hermes_home):
    async with opened(browser, hermes_home, before=staffed) as s:
        page = s.page
        quiet = {"seen": False, "face": False, "read": True}
        told = {"seen": True, "face": True, "read": True}
        assert await page.evaluate(NAMES) == [{"name": "Hermes", **quiet}]
        await open_drawer(page)
        await page.tap(ROW, "영수증 모으기")
        await page.shows(TEXT, "남은 직원의 답이에요.")
        assert await page.evaluate(NAMES) == [{"name": "Atlas", **told}, {"name": "Nova", **quiet}]
        await open_drawer(page)
        await page.tap(ROW, "주간 계획")
        await page.shows(TEXT, "아틀라스가 확인했어요.")
        assert await page.evaluate(NAMES) == [{"name": "Mira", **told}, {"name": "Atlas", **told}]


@async_test
async def test_ac5_2_and_5_4_tools_of_a_past_answer_and_the_width_of_an_answer(browser, hermes_home):
    async with opened(browser, hermes_home, answers=(NARROW, LONG, ANSWER)) as s:
        page = s.page
        ids = [row["id"] for row in s.server.store.all("SELECT id FROM messages WHERE topic_id = ? AND author_kind = 'agent' ORDER BY seq", (s.topic,))]
        linked, past, last = (css("message", message_id=id) for id in ids)
        tools = [css(name) for name in ("rate-good", "rate-neutral", "rate-bad", "message-copy")]

        async def shown(row: str) -> list[int]:
            return [await page.count(f"{row} {tool}") for tool in tools]

        async def height(row: str) -> float:
            return (await page.box(row))["height"]

        assert (await page.box(f"{past} .chatrow-bubble"))["width"] >= 369
        for row in (linked, past, last):  # 시각과 도구는 답 아래에 있다
            assert (await page.box(f"{row} .chatrow-tail"))["top"] >= (await page.box(f"{row} .chatrow-frame"))["bottom"]
            assert await page.count(f"{row} .chatrow-time") == 1
        assert await shown(last) == [1] * 4 and await shown(past) == await shown(linked) == [0] * 4

        before = await height(past)
        await page.tap(f"{past} {TEXT}")
        await page.shows(f"{past} {tools[0]}")
        assert await shown(past) == [1] * 4 and await height(past) == before
        await page.tap(f"{past} {tools[0]}")
        await wait_for(lambda: s.one("SELECT rating FROM answer_ratings WHERE message_id = ?", ids[1]) == "good")
        await page.tap(f"{past} {tools[3]}")
        await page.until(lambda: _copied(page, LONG), "복사")
        assert await shown(past) == [1] * 4  # 도구를 눌러도 닫히지 않는다
        await page.tap(f"{past} {TEXT}")
        await page.gone(f"{past} {tools[0]}")
        assert await height(past) == before

        # 링크를 누르거나 고른 글자를 푸는 누름에는 나오지 않는다. 새 창은 뜨지 않게 막는다.
        await page.evaluate("""(() => {
            window.__links = 0;
            window.addEventListener('click', (event) => { if (event.target.closest('a')) { window.__links += 1; event.preventDefault(); } }, true);
        })()""")
        await page.tap(f"{linked} .md-link")
        assert await page.evaluate("window.__links") == 1
        await frames(page, 3)
        assert await shown(linked) == [0] * 4
        spot_ = await spot(page, f"{past} {TEXT}")
        await page.evaluate(f"getSelection().selectAllChildren(document.querySelector({json.dumps(f'{past} {TEXT}')}))")
        await tap_at(page, *spot_)
        await frames(page, 3)
        assert await shown(past) == [0] * 4
        await page.evaluate("getSelection().removeAllRanges()")
        await page.tap(f"{linked} .md-p")
        await page.shows(f"{linked} {tools[0]}")
        await page.tap(f"{last} {TEXT}")
        await frames(page, 3)
        assert await shown(last) == [1] * 4  # 마지막 답의 도구는 늘 보인다


async def _copied(page: Page, text: str) -> bool:
    return await page.clipboard() == text


TABLES = """[...document.querySelectorAll('.md-table')].map((box) => {
    const table = box.querySelector('table'), bubble = box.closest('.chatrow-bubble'), style = getComputedStyle(bubble);
    const side = (cell, name) => parseFloat(getComputedStyle(cell)[`border${name}Width`]);
    const cells = [...table.querySelectorAll('th, td')], last = [...table.rows].at(-1);
    return {
        fills: Math.abs(box.clientWidth - (bubble.clientWidth - parseFloat(style.paddingLeft) - parseFloat(style.paddingRight))) < 1 && table.offsetWidth >= box.clientWidth,
        bubble: bubble.getBoundingClientRect().width,
        upright: cells.filter((cell) => side(cell, 'Left') || side(cell, 'Right') || side(cell, 'Top')).length,
        lines: cells.filter((cell) => side(cell, 'Bottom')).length === cells.length - last.cells.length,
        wide: box.scrollWidth > box.clientWidth,
    };
})"""


@async_test
async def test_ac5_3_tables_fill_the_bubble_with_rows_only_and_scroll_by_themselves(browser, hermes_home):
    async with opened(browser, hermes_home, answers=(NARROW, WIDE)) as s:
        page = s.page
        await page.shows(".md-table[data-wide]")
        shape = {"fills": True, "bubble": WIDTH - 24, "upright": 0, "lines": True}
        assert await page.evaluate(TABLES) == [{**shape, "wide": False}, {**shape, "wide": True}]
        start = await spot(page, ".md-table[data-wide]")
        await drag(page, start, -150)
        await page.until(lambda: page.evaluate("document.querySelector('.md-table[data-wide]').scrollLeft > 60"), "표만 옆으로 넘어감")
        assert await page.evaluate(f"[{SCROLLER}.scrollLeft, {SCROLLER}.scrollWidth, scrollX]") == [0, WIDTH, 0]


# -- REQ-6 입력창 --------------------------------------------------------------------------------------------------
@async_test
async def test_ac6_1_the_plus_list_keeps_the_keyboard_and_every_item_works(browser, hermes_home):
    async with opened(browser, hermes_home) as s:
        page, plus = s.page, css("composer-plus")
        settings = f"{API}/topics/{s.topic}/agents/{HEAD}/settings"
        focus = "document.activeElement.dataset.testid"
        items = ["composer-attach", "composer-recall"]
        await page.shows(css("setting-context"))
        assert await page.attrs("#composer button", "data-testid") == [
            "composer-switch", "composer-plus", "setting-model", "setting-context", "composer-send",  # 첫 단추는 화면 읽기에만 있다
        ]

        await page.tap(INPUT)
        await page.tap(plus)
        assert await page.evaluate(focus) == "composer-input"
        assert await page.evaluate("[...document.querySelectorAll('[role=menu] [role=menuitem]')].filter((el) => el.checkVisibility()).map((el) => el.dataset.testid)") == items
        await page.tap(css("composer-recall"))
        assert await page.value(INPUT) == "오늘 일정을 알려 줘" and await page.evaluate(focus) == "composer-input"
        await press(page, "Escape")
        await page.gone(css("composer-attach"))
        assert await page.evaluate(focus) == "composer-input"
        await page.tap(plus)
        await tap_at(page, 200, 400)  # 바깥
        await page.gone(css("composer-attach"))

        note = s.env.home / "보고서.txt"
        note.write_text("ok", encoding="utf-8")
        await page.tap(plus)
        await page.attach(css("composer-attach"), [note])
        await page.shows(css("attach-item", state="ready"), "보고서.txt")
        await page.gone(css("composer-attach"))

        # 추론과 허용 정도는 칩이 여는 창에서 고른다. 고르는 동안 창은 열려 있다
        await page.tap(css("setting-model"))
        await page.tap(css("permission-option", value="Plan"))
        await wait_for(lambda: s.server.sent("PUT", settings) == [{"permission": "Plan"}])
        bar = await page.box(".agent-bar")
        await tap_at(page, bar["right"] - 10, bar["top"] + 10)
        await wait_for(lambda: s.server.sent("PUT", settings) == [{"permission": "Plan"}, {"reasoning": "Max"}])
        await page.shows(css("setting-model"), "Max")
        await page.tap(css("sheet-close"))
        await page.gone(SHEET)
        assert await page.evaluate(focus) == "setting-model"


# -- REQ-7 크기 ---------------------------------------------------------------------------------------------------
# 단추마다 가운데에서 네 쪽으로 어디까지 그 단추가 눌리는지 잰다. 다른 단추가 덮으면 그만큼 짧아지므로 44px과 겹침을 함께 본다.
REACH = """((area) => {
    const edge = document.querySelector('.header-open').getBoundingClientRect().bottom + 16, dock = document.querySelector('.composer-card').getBoundingClientRect().top;
    const found = [...document.querySelectorAll(`${area} button:not(.sr-only)`)].filter((el) => {
        const box = el.getBoundingClientRect(), list = el.closest('.chat-list, .drawer-scroll');
        if (!box.width || el.disabled || !el.checkVisibility({visibilityProperty: true, opacityProperty: true}) || el.matches('.header-open')) return false;
        if (el.closest('.chat-list') && (box.top - 10 < edge || box.bottom + 10 > dock - 60)) return false; // 스크롤해야 다 보이는 것
        const pane = el.closest('.drawer-scroll')?.getBoundingClientRect();
        return !pane || (box.top >= pane.top && box.bottom <= pane.bottom);
    });
    const problems = [], label = (el) => el.dataset.testid ?? el.getAttribute('aria-label') ?? el.innerText;
    for (const el of found) {
        const box = el.getBoundingClientRect(), x = box.x + box.width / 2, y = box.y + box.height / 2;
        const isMine = (dx, dy) => { const hit = document.elementFromPoint(x + dx, y + dy); return hit !== null && el.contains(hit); };
        const reach = (dx, dy) => { let far = 0; while (far < 60 && isMine(dx * far, dy * far)) far += .5; return far; };
        const wide = reach(-1, 0) + reach(1, 0), tall = reach(0, -1) + reach(0, 1);
        // 답의 도구(평가·복사)는 자리가 8px씩 겹쳐 가로로 36px만 눌린다. 정한 폭(4.5절)이라 도구끼리의 가로 겹침은 보지 않는다.
        if (tall < 43.5 || wide < (el.matches('.chatrow-tool') ? 35 : 43.5)) problems.push(`${label(el)} ${wide}x${tall}`);
        if (box.left < 0 || box.right > innerWidth || box.bottom > innerHeight) problems.push(`${label(el)} 화면 밖`);
    }
    const isAfloat = (one, two) => one.matches('.drawer-new') && two.closest('.drawer-scroll') !== null; // ＋는 목록 위에 뜬다
    for (const [at, one] of found.entries()) for (const two of found.slice(at + 1)) {
        if (isAfloat(one, two) || isAfloat(two, one)) continue;
        const a = one.getBoundingClientRect(), b = two.getBoundingClientRect();
        if (Math.min(a.right, b.right) - Math.max(a.left, b.left) > .5 && Math.min(a.bottom, b.bottom) - Math.max(a.top, b.top) > .5) problems.push(`${label(one)} / ${label(two)} 겹침`);
    }
    const wider = [document.documentElement, ...document.querySelectorAll('.chat-scroll, .drawer-scroll, #app')].filter((el) => el.scrollWidth > el.clientWidth);
    if (wider.length || scrollX) problems.push(`가로 넘침 ${wider.map((el) => el.className || el.id)}`);
    const title = document.querySelector('.header-title').getBoundingClientRect(), tools = document.getElementById('headtools').getBoundingClientRect();
    if (title.right > tools.left && title.bottom > tools.top && title.top < tools.bottom) problems.push('제목과 단추 겹침');
    return {found: found.map((el) => el.dataset.testid), problems};
})(%s)"""


async def busy_room(s: Room) -> None:
    await seeded(s)
    s.server.store.run("UPDATE topics SET title = ? WHERE id = ?", ("오늘 할 일과 이번 주 회의 준비를 모두 적은 아주 긴 제목", s.topic))
    await s.answer("모았어요.", topic=s.topic_id("영수증 모으기"), profile="nova")  # 머리와 서랍에 새 글의 점도 있다
    await s.waits(s.world.topic_id, "mira", Approval(request_id="req_week"))


SIZES = {"320": {"width": 320, "height": 693}, "375": {"width": 375, "height": 812}, "393": {}, "430": {"width": 430, "height": 932}, "landscape": LANDSCAPE}


@pytest.mark.parametrize("size", SIZES)
@async_test
async def test_ac7_1_every_button_can_be_pressed_and_nothing_overflows(browser, hermes_home, size):
    async with opened(browser, hermes_home, before=busy_room, answers=(LONG, NARROW, WIDE, ANSWER), screen=SIZES[size], voice=True) as s:
        page = s.page
        await page.shows(css("header-waiting"), "확인 1")
        await page.type(INPUT, "쓰던 글")  # 보내기가 켜진다
        await settled(page)

        async def fits(where: str, *wanted: str, area: str = "#room") -> None:
            await settled(page)
            found = await page.evaluate(REACH % json.dumps(area))
            assert found["problems"] == [], f"{size} {where}"
            assert set(wanted) <= set(found["found"]), f"{size} {where}: {found['found']}"

        head = ("header-waiting", "voice-call", "chathead-menu", "composer-plus", "composer-send", "setting-model", "setting-context")
        await fits("맨 아래", *head)
        await page.shot(f"room-{size}")
        await page.tap(css("composer-plus"))
        assert await page.evaluate("""(() => {
            const {left, right, top} = document.querySelector('[role=menu]').getBoundingClientRect();
            return left >= 0 && right <= innerWidth && top >= document.querySelector('.header-open').getBoundingClientRect().bottom;
        })()""")
        await page.tap(css("composer-plus"))
        await page.gone(css("composer-attach"))
        await page.evaluate(f"{SCROLLER}.scrollTop -= 150")
        await fits("지난 글", "chat-latest", *head)
        await page.shot(f"past-{size}")

        title = await page.box(TITLE)
        await tap_at(page, title["x"] + 10, title["y"] + title["height"] / 2)
        await is_open(page)
        await fits("서랍", "drawer-new", "drawer-notify", "drawer-account", "topic-item", area="#drawer")
        await page.shot(f"drawer-{size}")
        width = (await page.box(DRAWER))["width"]
        assert width == min(328 + (59 if size == "landscape" else 0), (SIZES[size] or {"width": WIDTH})["width"] - 52)
        await page.tap(PROJECT, "랜딩 페이지")
        await page.tap(ROW, "헤드라인 후보")
        await is_closed(page)
        await page.shows(css("recipient"), "Mira")
        await fits("여러 직원", "recipient", *(name for name in head if name != "composer-send"))
