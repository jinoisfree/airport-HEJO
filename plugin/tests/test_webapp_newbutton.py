"""서랍의 새 글 단추(수준 2): 실제 플러그인 라우터 + 가짜 직원 + 시험 전용 Chromium.

기대값의 원본은 `docs/changes/webapp-screens/handoff.md` 2절의 REQ-4이고 시험 이름의 `ac4_1`은 그 번호다. 무대와 손가락은 test_webapp_drawer.py의 것을 쓴다.
검색 중에 단추가 없는 것(AC-4.4)과 프로젝트가 하나도 없는 카드는 단위 시험(webapp/drawer.test.mjs, webapp/newtopic.test.mjs)이 본다.
"""

from __future__ import annotations

import asyncio
import json
import time
from contextlib import asynccontextmanager
from typing import Any, AsyncIterator

import pytest

from harness import async_test
from test_webapp_drawer import (  # noqa: F401 - browser는 고정 장치
    API, INPUT, LANDSCAPE, PROJECT, ROW, SEARCH, SEND, SHEET, TEXT, Room, browser, drag, is_closed, is_open, keyboard, lists, many_topics, opened, panel,
    press, settled, spot,
)
from webapp_cdp import HEIGHT, SAFE_AREA, WIDTH, Page, css

NEW, PLACE, FIELD, CANCEL = css("drawer-new"), css("newtopic-place"), css("newtopic-input"), css("newtopic-cancel")
SIDES = ("left", "right")
NONE = {"top": 0, "bottom": 0, "left": 0, "right": 0}
SCREENS = {
    "393": {"width": WIDTH, "height": HEIGHT, "insets": SAFE_AREA},
    "320": {"width": 320, "height": 568, "insets": SAFE_AREA},
    "landscape": LANDSCAPE,
    "1024": {"width": 1024, "height": 768, "insets": NONE},
}


async def full(s: Room) -> None:
    """왼쪽은 프로젝트가, 오른쪽은 주제가 화면보다 많다."""
    await many_topics(s)
    for number in range(1, 15):
        await s.add_project(f"보기 프로젝트 {number}", "nova")


async def pull(page: Page, side: str) -> None:
    """대화를 옆으로 밀어 그쪽 서랍을 연다."""
    width, height = await page.evaluate("[innerWidth, innerHeight]")
    start, dx = (80, 170) if side == "left" else (width - 80, -170)
    await drag(page, (start, height / 2), dx)
    await is_open(page)
    assert (await panel(page))["side"] == side


async def shut(page: Page) -> None:
    await press(page, "Escape")
    await is_closed(page)


async def boxes(page: Page) -> dict[str, Any]:
    return await page.evaluate("""(() => {
        const box = (selector) => {
            const node = [...document.querySelectorAll(selector)].filter((item) => item.getClientRects().length).at(-1);
            return node ? node.getBoundingClientRect().toJSON() : null;
        };
        return {all: document.querySelectorAll('.drawer-new').length, button: box('.drawer-new'), panel: box('.drawer-panel'), top: box('.drawer-top'), field: box('.drawer-field'),
            foot: box('.drawer-foot'), row: box('.drawer-row')};
    })()""")


async def in_place(page: Page, side: str, insets: dict[str, int]) -> None:
    """단추 하나가 서랍의 오른쪽 아래에 온전히 보이고 노치, 홈 막대, 위아래 줄과 겹치지 않는다."""
    at = await boxes(page)
    button, drawer = at["button"], at["panel"]
    assert at["all"] == 1 and (button["width"], button["height"]) == (56, 56), at
    assert button["right"] == pytest.approx(drawer["right"] - 16 - (insets["right"] if side == "right" else 0), abs=0.5), at
    assert button["left"] > drawer["left"] and button["top"] >= at["top"]["bottom"], at
    if side == "left":
        assert button["bottom"] == pytest.approx(at["foot"]["top"] - 14, abs=0.5), at
    else:
        assert at["foot"] is None
        assert drawer["bottom"] - insets["bottom"] - 56 < button["bottom"] <= drawer["bottom"] - insets["bottom"], at
    shape = await page.evaluate("""((x, y) => {
        const button = document.querySelector('.drawer-new'), {backgroundColor, borderRadius} = getComputedStyle(button), hits = (dx, dy) => button.contains(document.elementFromPoint(x + dx, y + dy));
        return [backgroundColor, borderRadius, [[0, 0], [-27, 0], [27, 0], [0, -27], [0, 27]].every(([dx, dy]) => hits(dx, dy)), hits(-26, -26)];
    })(%s, %s)""" % (button["x"] + 28, button["y"] + 28))
    assert shape == ["rgb(242, 169, 0)", "50%", True, False], shape


@asynccontextmanager
async def sheets_opened(page: Page) -> AsyncIterator[list[str]]:
    """안의 동작 동안 열린 창의 이름. 열렸다 바로 닫힌 창도 남는다. 목록은 끝난 뒤에 채운다."""
    await page.evaluate("""(() => {
        window.__sheets = [];
        window.__watching?.disconnect();
        window.__watching = new MutationObserver((records) => {
            for (const {addedNodes} of records) for (const node of addedNodes) window.__sheets.push(node.querySelector('[data-testid="sheet"]').dataset.name);
        });
        window.__watching.observe(document.getElementById('sheet'), {childList: true});
    })()""")
    names: list[str] = []
    yield names
    await asyncio.sleep(0.5)  # 손을 뗀 뒤 늦게 오는 누름까지
    names += await page.evaluate("window.__sheets")


# -- 자리 ---------------------------------------------------------------------------------------------------------
@pytest.mark.parametrize("name", SCREENS)
@async_test
async def test_ac4_1_and_4_6_the_button_floats_at_the_lower_right_of_both_drawers(browser, hermes_home, name):
    screen = SCREENS[name]
    async with opened(browser, hermes_home, before=full, screen=screen) as s:
        page = s.page
        for side in SIDES:
            await pull(page, side)
            await in_place(page, side, screen["insets"])
            await page.shot(f"new-{name}-{side}")
            await shut(page)


@async_test
async def test_ac4_1_the_search_box_takes_the_whole_row_and_the_button_rises_with_the_bottom_line(browser, hermes_home):
    async with opened(browser, hermes_home) as s:
        page = s.page
        await pull(page, "left")
        before = await boxes(page)
        assert (before["field"]["left"], before["field"]["right"]) == (before["row"]["left"], before["row"]["right"]), before

        await page.tap(css("drawer-account"))  # 이름과 로그아웃이 나와 아래 줄이 높아진다
        await page.shows(css("logout"))
        assert (await boxes(page))["foot"]["top"] < before["foot"]["top"] - 40
        await in_place(page, "left", SAFE_AREA)

        await page.type(SEARCH, "주간")
        await lists(page, "주간 계획")
        assert await page.count(NEW) == 0


@pytest.mark.parametrize("name", ["393", "landscape"])
@async_test
async def test_ac4_2_the_last_row_clears_the_button(browser, hermes_home, name):
    async with opened(browser, hermes_home, before=full, screen=SCREENS[name]) as s:
        page = s.page

        async def ends(row: str) -> None:
            await page.shows(".drawer-row", row)
            assert await page.evaluate("""((scroll) => {
                scroll.scrollTop = 99999;
                return scroll.scrollTop > 0;
            })(document.querySelector('.drawer-scroll'))""")
            await settled(page)
            assert (await page.texts(".drawer-row .drawer-name"))[-1] == row
            at = await boxes(page)
            assert at["top"]["bottom"] < at["row"]["bottom"] <= at["button"]["top"], at

        await pull(page, "left")
        await ends("보기 프로젝트 14")
        await page.shot(f"new-end-{name}-left")
        await shut(page)
        await pull(page, "right")
        await ends("상담 28")
        await page.shot(f"new-end-{name}-right")


# 아이폰은 키보드가 열려도 배치 높이가 그대로다. 눕힌 화면은 160px, 작은 세로 화면(배치 높이 568px)은 270px만 보인다.
KEYBOARDS = {"landscape": (LANDSCAPE, 160), "small": ({"width": 320, "height": 568, "insets": NONE}, 270)}


@pytest.mark.parametrize("name", KEYBOARDS)
@async_test
async def test_ac4_6_the_button_never_hides_under_the_search_box_while_the_keyboard_is_open(browser, hermes_home, name):
    """키보드가 열려 자리가 없는 동안 단추를 숨기고 아래 줄은 화면 안에 둔다. 배치 높이가 아니라 보이는 높이로 가린다."""
    screen, seen = KEYBOARDS[name]
    async with opened(browser, hermes_home, before=full, screen=screen) as s:
        page = s.page
        await pull(page, "left")
        await page.tap(css("drawer-account"))  # 이름과 로그아웃, 푸시 허용이 나오면 아래 줄이 가장 높다
        await page.shows(css("logout"))
        await page.shows(css("drawer-passkey"))
        await page.tap(SEARCH)
        await keyboard(page, seen)
        await page.until(lambda: page.evaluate("document.querySelector('.drawer-new').getClientRects().length === 0"), "＋가 숨음")
        await settled(page)
        at = await boxes(page)
        assert at["foot"]["bottom"] <= seen, at
        if name == "small":
            assert at["field"]["bottom"] <= at["foot"]["top"], at
        await page.shot(f"new-{name}-keyboard")
        await keyboard(page, None)
        await page.shows(NEW)
        await page.shows(css("drawer-passkey"))
        await in_place(page, "left", screen["insets"])


@async_test
async def test_ac4_6_the_button_stays_while_the_keyboard_leaves_room(browser, hermes_home):
    """보통 아이폰의 세로 화면은 키보드가 열려도 자리가 남는다. 단추는 검색칸과 아래 줄 사이에 그대로 있다."""
    async with opened(browser, hermes_home, before=full, screen={"width": WIDTH, "height": HEIGHT, "insets": NONE}) as s:
        page = s.page
        await pull(page, "left")
        await page.tap(css("drawer-account"))
        await page.shows(css("drawer-passkey"))
        await page.tap(SEARCH)
        await keyboard(page, HEIGHT - 336)
        await settled(page)
        await page.shows(NEW)
        await in_place(page, "left", NONE)


# -- 누르기 --------------------------------------------------------------------------------------------------------
LONG_NAME = "이름이 아주 길어서 한 줄에 모두 들어가지 않는 보기 프로젝트"


@async_test
async def test_ac4_3_the_card_names_the_project_it_will_be_made_in(browser, hermes_home):
    async def before(s: Room) -> None:
        await many_topics(s)
        await s.add_project(LONG_NAME, "nova")

    async with opened(browser, hermes_home, before=before) as s:
        page = s.page

        async def names(project: str) -> None:
            """창이 열리고 '무엇을 할까요?' 바로 아래에 그 프로젝트의 이름이 있다."""
            await page.shows(css("newtopic"))
            await settled(page)
            assert await page.texts(PLACE) == [project]
            title, place, field = await page.box(".newtopic-title"), await page.box(PLACE), await page.box(FIELD)
            assert title["bottom"] <= place["top"] and place["bottom"] <= field["top"] and place["right"] <= field["right"], (title, place, field)

        # 처음 화면이면 지금 대화의 프로젝트, 프로젝트 화면이면 그 프로젝트다.
        await pull(page, "left")
        await page.tap(NEW)
        await names("관제실")
        await page.shot("new-card")
        await page.tap(CANCEL)
        await page.gone(SHEET)
        await page.tap(PROJECT, LONG_NAME)
        await page.tap(NEW)
        await names(LONG_NAME)
        assert await page.evaluate("(({scrollWidth, clientWidth}) => scrollWidth <= clientWidth)(document.querySelector('.sheet-body'))")
        await page.tap(CANCEL)
        await page.gone(SHEET)
        await page.tap(css("drawer-back"))
        await page.tap(PROJECT, "회계 정리")
        await lists(page, "영수증 모으기", "분기 계획")
        await page.tap(NEW)
        await names("회계 정리")
        await page.type(FIELD, "세금 신고 준비")
        await page.tap(css("newtopic-send"))
        await is_closed(page)
        await page.shows(TEXT, "세금 신고 준비")
        accounts = s.one("SELECT id FROM projects WHERE name = '회계 정리'")
        starts = [r.path for r in s.server.requests if r.path.endswith("/topics/start")]
        assert starts == [f"{API}/projects/{accounts}/topics/start"]
        await s.env.idle()

        # 이제 지금 대화가 회계 정리의 것이다. 두 서랍과 /새주제가 모두 그 프로젝트를 가리킨다.
        for side in SIDES:
            await pull(page, side)
            await page.tap(NEW)
            await names("회계 정리")
            await page.tap(CANCEL)
            await page.gone(SHEET)
            await shut(page)
        await page.type(INPUT, "/새주제")
        await page.tap(SEND)
        await names("회계 정리")

        # 열려 있는 사이 프로젝트가 지워지면 이름 줄도 없다. 지운 것은 다시 이어질 때 읽는다.
        await s.env.ok(await s.env.delete(f"/projects/{accounts}"))
        s.server.cut_streams()
        await page.gone(PLACE)
        await page.shows(css("newtopic"))


# -- 밀기와 길게 누르기 ----------------------------------------------------------------------------------------------
async def flick(page: Page, start: tuple[float, float], dx: float) -> None:
    """64ms 동안 옆으로 튕긴다. 짧은 거리는 컴퓨터가 바쁘면 느린 밀기로 읽히므로 손가락이 움직인 때를 함께 보낸다."""
    begin = time.time() - 0.064
    for step in range(5):
        point = {"x": start[0] + dx * step / 4, "y": start[1]}
        await page.call("Input.dispatchTouchEvent", {"type": "touchMove" if step else "touchStart", "touchPoints": [point], "timestamp": begin + 0.016 * step})
    await page.call("Input.dispatchTouchEvent", {"type": "touchEnd", "touchPoints": [], "timestamp": begin + 0.064})


@async_test
async def test_ac4_5_a_swipe_on_the_button_only_closes_the_drawer(browser, hermes_home):
    async with opened(browser, hermes_home, before=full) as s:
        page = s.page
        await pull(page, "left")
        button = await spot(page, NEW)
        async with sheets_opened(page) as sheets:
            await drag(page, button, -90)  # 너비의 40%를 넘지 않으면 서랍이 열린 채로 돌아온다
            await is_open(page)
        assert sheets == []
        async with sheets_opened(page) as sheets:
            await drag(page, button, -170)
            await is_closed(page)
        assert sheets == []
        await pull(page, "left")
        async with sheets_opened(page) as sheets:
            await flick(page, button, -60)
            await is_closed(page)
        assert sheets == []

        await pull(page, "right")
        button = await spot(page, NEW)
        async with sheets_opened(page) as sheets:
            await flick(page, button, 40)  # 단추에서 화면 끝까지 60px쯤이다
            await is_closed(page)
        assert sheets == []

        # 같은 자리를 누르면 열린다.
        await pull(page, "right")
        async with sheets_opened(page) as sheets:
            await page.tap(NEW)
            await page.shows(css("newtopic"))
        assert sheets == ["newtopic"]


@pytest.mark.parametrize("side", SIDES)
@async_test
async def test_ac4_5_a_long_press_on_the_button_never_opens_the_menu_of_the_row_behind(browser, hermes_home, side):
    async with opened(browser, hermes_home, before=full) as s:
        page = s.page
        await pull(page, side)
        if side == "left":
            await page.tap(PROJECT, "관제실")
        await page.shows(ROW, "상담 28")
        await settled(page)
        x, y = await spot(page, NEW)
        behind = await page.evaluate(f"document.elementsFromPoint({x}, {y}).map((node) => node.closest({json.dumps(ROW)})?.dataset.topicId).filter(Boolean)")
        assert behind, "단추 뒤에 주제 줄이 있어야 뜻이 있다"

        async with sheets_opened(page) as sheets:
            await page.long_press(NEW, 700)
        assert "topicmenu" not in sheets
        if await page.count(css("newtopic")):  # 손을 뗀 것이 누름이 되는 기기도 있다
            await page.tap(CANCEL)
            await page.gone(SHEET)

        # 단추가 가리지 않은 줄을 길게 누르면 메뉴가 열린다.
        async with sheets_opened(page) as sheets:
            await page.long_press(css("topic-item", topic_id=s.topic))
        assert sheets == ["topicmenu"]
