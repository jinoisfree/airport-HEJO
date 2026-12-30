"""주제 묶음의 화면(수준 2): 실제 플러그인 라우터 + 가짜 직원 + 시험 전용 Chromium. 무대는 test_webapp_drawer.py의 것을 함께 쓴다.

모델에 제목을 보내는 일은 하지 않는다. 분류 창은 보내기 전에 알리는 것까지만 본다.
"""

from __future__ import annotations

import asyncio
import os
from typing import Any

import pytest

from fake_hermes import Approval
from harness import async_test
from hejo_app.topic_groups import assign_titled
from test_webapp_drawer import API, NAME, ROW, PROJECT, MORE, SHEET, Room, becomes, browser, css, frames, lists, open_drawer, opened, resize, settled  # noqa: F401  # browser는 fixture다
from webapp_cdp import HEIGHT, WIDTH, Page

GROUPS = API + r"/projects/[^/]+/topic-groups"
TOPICS = API + r"/projects/[^/]+/topics"
TAB, FILTER, SEEK, FIND, MENU = css("group-tab"), css("group-filter"), css("group-seek"), css("group-search"), css("group-more")
ROWS = "document.querySelectorAll('.drawer-item').length"
DESK = "콘텐츠 작업"
FLAT = {"top": 0, "bottom": 0, "left": 0, "right": 0}
SCREENS = {"390": (WIDTH, HEIGHT, None), "320": (320, 568, FLAT), "wide": (1280, 860, FLAT)}
WORK = ["표지 그림의 색을 다시 고르기", "알림이 두 번 울리는 문제", "다음 주 촬영 일정 맞추기", "머리말 문장을 짧게 다듬기", "경쟁 서비스의 요금표 비교", "사진 목록을 월별로 나누기"]


async def desk(s: Room, *, count: int = 12, pins: int = 0, busy: bool = True) -> str:
    """주제 `count`개를 다섯 묶음과 미분류에 고루 나눈 프로젝트. 하나는 허락을 기다리고 하나는 새 답이 있다."""
    env = s.env
    project = await s.add_project(DESK, "nova")
    ids = [await s.add_topic(project, f"{WORK[n % 6]} {n + 1}", n + 5) for n in range(count)]
    with s.server.store.txn():
        if count == 200:
            s.server.store.run("UPDATE topics SET flight_no = 1000 WHERE id = ?", (ids[4],))
        for n, topic in enumerate(ids):
            if n % 6 < 5:  # 직원이 제목과 함께 고른 것과 같은 길이다. 묶음은 처음 쓰일 때 생긴다
                assign_titled(s.server.store, topic, f"G{n % 6 + 1}")
    for topic in ids[4:4 + pins]:
        await env.ok(await env.put(f"/topics/{topic}/pin", {"pinned": True}))
    if busy:
        await s.answer("다듬었어요.", "문장을 줄여 줘", topic=ids[9], profile="nova")
        await s.waits(ids[8], "nova", Approval(request_id="req_groups"))
    return project


async def enter(page: Page) -> None:
    await open_drawer(page)
    await page.tap(MORE)
    await page.tap(PROJECT, DESK)
    await page.shows(MENU)
    await settled(page)


async def layout(page: Page) -> dict[str, Any]:
    return await page.evaluate("""(() => {
        const all = (selector) => [...document.querySelectorAll(selector)].filter((el) => el.getClientRects().length);
        const box = (el) => el.getBoundingClientRect();
        const shelf = box(document.querySelector('.drawer-tabs')), scroll = document.querySelector('.drawer-scroll'), panel = box(document.querySelector('.drawer-panel'));
        return {
            cut: all('.drawer-tab').filter((el) => box(el).right > shelf.right + .5 || box(el).left < shelf.left - .5).map((el) => el.innerText),
            low: all('.drawer-tab, .drawer-filter, .drawer-choose, .drawer-seek, .drawer-row').filter((el) => box(el).height < 43.5 || box(el).width < 36).map((el) => el.className + ' ' + el.innerText),
            wide: scroll.scrollWidth - scroll.clientWidth, panel: panel.width,
            out: all('.drawer-panel button').filter((el) => box(el).right > panel.right + .5).map((el) => el.innerText),
            title: Math.min(...all('.drawer-item .drawer-name').map((el) => box(el).width)),
        };
    })()""")


@pytest.mark.parametrize("pins", (0, 3))
@pytest.mark.parametrize("size", SCREENS)
@async_test
async def test_two_hundred_topics_fit_every_width_in_both_themes(browser, hermes_home, size, pins):
    width, height, insets = SCREENS[size]
    async with opened(browser, hermes_home, before=lambda s: desk(s, count=200, pins=pins), screen={"width": width, "height": height, "insets": insets}) as s:
        page = s.page
        await enter(page)
        await becomes(page, ROWS, 200, "모든 줄", 20)
        for scheme in ("dark", "light"):
            await page.color_scheme(scheme)
            await frames(page)
            await page.shot(f"groups-{size}-pins{pins}-{scheme}")
            fits = await layout(page)
            assert (fits["cut"], fits["low"], fits["wide"], fits["out"]) == ([], [], 0, []), fits
            assert fits["title"] >= 100, fits
        hits = await page.evaluate("""(() => { const add = document.querySelector('[data-testid=drawer-new]'), {left, top, width, height} = add.getBoundingClientRect();
            return [.1, .5, .9].every((part) => add.contains(document.elementFromPoint(left + width / 2, top + height * part))); })()""")
        assert hits, "고정한 줄이 새 주제 단추를 덮는다"
        parts = await page.evaluate("['now', 'pins', 'rest'].map((name) => document.querySelectorAll(`.drawer-${name} [data-testid=topic-item]`).length)")
        assert parts == [2, pins, 198 - pins]
        assert (await page.texts(FILTER))[0].endswith("200")
        # 아래로 내려도 고정한 줄은 위에 남고, 지금 볼 것은 함께 지나간다.
        await page.evaluate("document.querySelector('.drawer-scroll').scrollTop = 3000")
        await frames(page, 3)
        await page.shot(f"groups-{size}-pins{pins}-scrolled")
        seen = await page.evaluate("""(() => { const area = document.querySelector('.drawer-scroll').getBoundingClientRect();
            const inside = (el) => { const {top, bottom, height} = el.getBoundingClientRect(); return height > 0 && bottom > area.top && top < area.bottom; };
            return [inside(document.querySelector('.drawer-now')), inside(document.querySelector('.drawer-pins'))]; })()""")
        assert seen == [False, pins > 0]
        assert await page.evaluate("document.querySelector('.drawer-pins').scrollHeight") >= 50 * pins


@pytest.mark.parametrize("mouse", (False, True), ids=("touch", "mouse"))
@async_test
async def test_a_press_anywhere_on_a_row_opens_it_and_the_flight_code_of_four_digits_stays_clear_of_the_pin(browser, hermes_home, mouse):
    async def before(s: Room) -> None:
        await desk(s, count=8, pins=1, busy=False)
        s.server.store.run("UPDATE topics SET flight_no = 1000 WHERE pin_order IS NOT NULL")

    async with opened(browser, hermes_home, before=before) as s:
        page = s.page
        await enter(page)
        assert any("HJ1000" in text for text in await page.texts(ROW + " .drawer-flight"))
        if mouse:
            await page.call("Emulation.setTouchEmulationEnabled", {"enabled": False})
        assert await page.evaluate("matchMedia('(hover: hover) and (pointer: fine)').matches") is mouse
        clear = await page.evaluate("""[...document.querySelectorAll('.drawer-item [data-testid=topic-item]')].every((row) => {
            row.focus();
            if (document.activeElement !== row) return false;
            const {left, right, top, height} = row.getBoundingClientRect();
            return [left + 6, (left + right) / 2, right - 6].every((x) => row.contains(document.elementFromPoint(x, top + height / 2)));
        })""")
        assert clear, "줄 위의 다른 것이 누름을 가로챈다"
        apart = await page.evaluate("""(() => { const row = document.querySelector('.drawer-pins [data-testid=topic-item]');
            const pin = row.querySelector('.drawer-pin').getBoundingClientRect();
            return [...row.querySelectorAll('.drawer-name, .drawer-flight, .drawer-badge')].filter((el) => el.getClientRects().length).every((el) => {
                const box = el.getBoundingClientRect(); return box.left >= pin.right || box.right <= pin.left || box.top >= pin.bottom || box.bottom <= pin.top; }); })()""")
        assert apart
        if mouse:
            await page.evaluate(f"""[...document.querySelectorAll('{ROW}')].find(
                el => el.getClientRects().length && el.textContent.includes('{WORK[1]}')).focus()""")
            await frames(page)
            assert await page.evaluate("!!document.querySelector('.drawer-item:focus-within .drawer-rowtools')?.getClientRects().length")
            x, y = await page._point(ROW, WORK[1])
            for kind in ("mouseMoved", "mousePressed", "mouseReleased"):
                await page.call("Input.dispatchMouseEvent", {"type": kind, "x": x, "y": y, "button": "left", "clickCount": 1})
        else:
            await page.tap(ROW, WORK[1])
        await page.shows(css("topic-title"), WORK[1])


@async_test
async def test_finding_and_filtering_ask_the_server_nothing_and_leave_the_open_chat_alone(browser, hermes_home):
    async with opened(browser, hermes_home, before=desk) as s:
        page = s.page
        await enter(page)
        await becomes(page, ROWS, 12, "모든 줄")
        before = len(s.server.requests)
        await page.tap(SEEK)
        await page.type(FIND, "일정맞추기")
        await lists(page, f"{WORK[2]} 9", f"{WORK[2]} 3")
        await page.shot("groups-search")
        await page.type(FIND, "없는 말")
        await page.shows(css("drawer-empty"), "일치하는 주제가 없어요")
        await page.shot("groups-search-empty")
        await page.tap(css("drawer-note-action"), "검색 지우기")
        await becomes(page, ROWS, 12, "모든 줄")
        await page.tap(css("group-search-close"))
        await page.tap(TAB, "그림 작업")
        await page.tap(css("group-filter", filter="active"))
        await page.shows(css("drawer-empty"), "이 필터에 맞는 주제가 없어요")
        await page.tap(css("drawer-note-action"), "필터 해제")
        await lists(page, f"{WORK[0]} 1", f"{WORK[0]} 7")
        assert [request.path for request in s.server.requests[before:] if request.path.startswith(API) and not request.path.endswith("/secure-inputs")] == []  # 열린 대화의 보안 입력 확인은 찾기와 무관하게 돈다
        assert await page.texts(css("topic-title")) == ["오늘 할 일"]


@async_test
async def test_moving_choosing_and_editing_change_the_list_at_once(browser, hermes_home):
    async with opened(browser, hermes_home, before=lambda s: desk(s, busy=False)) as s:
        page = s.page
        await enter(page)
        await page.long_press(ROW)
        await page.tap(css("topicmenu-move"))
        await page.shows(css("sheet", name="movetopics"))
        await settled(page)
        await page.shot("groups-move")
        await page.tap(css("move-target"), "자료 조사")
        await page.gone(SHEET)
        await becomes(page, f"document.querySelector('.drawer-item [data-testid=topic-item]').getAttribute('aria-label').split(', ')[0]", "자료 조사", "옮긴 묶음")
        assert s.server.count("POST", GROUPS) == 1

        await page.tap(css("group-choose"))
        for name in ("문제 2", "문제 8"):
            await page.tap(ROW, name)
        await page.shot("groups-choosing")
        await page.tap(css("bulk-move"))
        await page.tap(css("move-target"), "일정 관리")
        await page.gone(css("bulk-cancel"))
        assert s.server.count("POST", GROUPS) == 2
        await page.gone(SHEET)

        await page.tap(MENU)
        await page.shot("groups-menu")
        await page.tap(css("group-edit"))
        await page.shows(css("group-line"), "앱 개발")
        await settled(page)
        await page.shot("groups-edit")
        await page.tap(css("group-add"))
        await page.type(css("group-name"), "앱개발")
        await page.tap(css("group-save"))
        await page.shows(css("group-error"), "같은 이름의 묶음이 있어요.")
        await page.shot("groups-name")
        await page.type(css("group-name"), "다음 호")
        await page.tap(css("group-save"))
        await page.shows(css("group-line"), "다음 호")
        await page.tap(css("group-classify"))
        await page.shows(css("classify-facts"), "예상 요청")
        await settled(page)
        await page.shot("groups-classify")
        assert s.server.count("POST", GROUPS + "/classify") == 0
        assert s.server.count("GET", TOPICS) <= 6


@async_test
async def test_a_server_without_groups_still_lists_and_finds(browser, hermes_home):
    async with opened(browser, hermes_home, before=desk) as s:
        page = s.page
        s.server.fail("GET", GROUPS, 404, {"detail": "Not Found"}, times=9)
        await open_drawer(page)
        await page.tap(MORE)
        await page.tap(PROJECT, DESK)
        await page.shows(ROW, WORK[0])
        await page.gone(css("group-shelf"))
        await page.tap(SEEK)
        await page.type(FIND, "요금표")
        await lists(page, f"{WORK[4]} 5", f"{WORK[4]} 11")


@async_test
async def test_two_hundred_rows_answer_a_search_within_a_tenth_of_a_second(browser, hermes_home):
    """입력에서 결과를 놓고 자리를 다 잴 때까지 100번. 95백분위가 100ms 안이다.

    다음 그림까지의 시간도 재서 알린다. 이 브라우저는 그래픽 장치 없이 그려 몇 번에 한 번 약 0.1초를 더 기다리므로 그 값으로는 막지 않는다.
    """
    async with opened(browser, hermes_home, before=lambda s: desk(s, count=200, pins=3)) as s:
        page = s.page
        await enter(page)
        await becomes(page, ROWS, 200, "모든 줄", 20)
        await page.tap(SEEK)
        rounds = [await page.evaluate("""(async () => {
            const input = document.querySelector('[data-testid=group-search]'), words = ['주', '', '알림', '표', ''], work = [], painted = [], rows = [];
            for (let n = 0; n < 20; n += 1) {
                await new Promise(requestAnimationFrame);
                const from = performance.now();
                input.value = words[n % words.length];
                input.dispatchEvent(new Event('input', {bubbles: true}));
                document.querySelector('.drawer-scroll').getBoundingClientRect();
                work.push(performance.now() - from);
                rows[n % words.length] = document.querySelectorAll('.drawer-item').length;
                await new Promise((done) => requestAnimationFrame(() => { const {port1, port2} = new MessageChannel(); port1.onmessage = done; port2.postMessage(0); }));
                painted.push(performance.now() - from);
            }
            return {work, painted, rows};
        })()""") for _ in range(5)]
        work, painted = (sorted(took for one in rounds for took in one[kind]) for kind in ("work", "painted"))
        for name, times in (("결과까지", work), ("다음 그림까지", painted)):
            print(f"200개 찾기 100번 {name}: 중앙 {times[50]:.1f}ms, 95백분위 {times[94]:.1f}ms, 최대 {times[-1]:.1f}ms")
        assert [one["rows"] for one in rounds] == [[33, 200, 34, 67, 200]] * 5
        assert work[94] <= 100


@pytest.mark.parametrize("size", SCREENS)
@async_test
async def test_development_blocks_stay_between_pin_and_title(browser, hermes_home, size):
    async def linked(s):
        pid = await desk(s, count=30, pins=3)
        views = s.env.runtime.views
        original = views.topic

        def topic(row, *args, **kwargs):
            item = original(row, *args, **kwargs)
            if item["project_id"] == pid:
                n = int(item["title"].split()[-1])
                if n <= 25:
                    item["dev_link"] = {"status": {1: "delayed", 2: "boarding"}.get(n, "departed")}
                    if n == 5:
                        item["flight_no"], item["flight_code"] = 1000, "HJ1000"
                    if n not in (9, 10):
                        item["status"] = "DEPARTED"
            return item

        views.topic = topic

    width, height, insets = SCREENS[size]
    async with opened(browser, hermes_home, before=linked, still=False, screen={"width": width, "height": height, "insets": insets}) as s:
        page = s.page
        await enter(page)
        await becomes(page, ROWS, 30, "개발 표시가 있는 목록")
        assert await page.count(".dev-blocks") == 25
        assert await page.evaluate("""(() => {
            const rows = [...document.querySelectorAll('.drawer-item .drawer-row')];
            const box = el => el.getBoundingClientRect();
            const left = box(rows[0].querySelector('.drawer-name')).left;
            return rows.every(row => {
                const mark = row.querySelector('.dev-blocks'), title = box(row.querySelector('.drawer-name'));
                if (Math.abs(left - title.left) > .5) return false;
                if (!mark) return !row.getAttribute('aria-label').includes('개발 토픽');
                const pin = row.querySelector('.drawer-pin'), number = row.querySelector('.drawer-flight');
                return box(mark).width === 18 && box(mark).height === 18 && box(mark).right <= title.left
                    && box(number).right <= box(mark).left && (pin.hidden || box(pin).right <= box(mark).left)
                    && getComputedStyle(mark).pointerEvents === 'none' && mark.dataset.kind === row.querySelector('.drawer-badge').dataset.kind
                    && !mark.classList.contains('switch-off');
            });
        })()""")
        assert await page.evaluate("""(() => {
            const mark = document.querySelector('.dev-blocks'), box = mark.getBoundingClientRect();
            return document.elementFromPoint(box.left + 9, box.top + 9).closest('button') === mark.closest('button');
        })()""")
        kinds = await page.evaluate("[...new Set([...document.querySelectorAll('.dev-blocks')].map(el => el.dataset.kind))].sort()")
        assert kinds == ["arrived", "boarding", "departed", "error", "paging"]
        for theme in ("dark", "light"):
            await page.color_scheme(theme)
            await frames(page)
            await page.shot(f"blocks-{size}-{theme}")
            assert await page.evaluate("""[...document.querySelectorAll('.dev-blocks')].every(el =>
                getComputedStyle(el).color === getComputedStyle(el.closest('button').querySelector('.drawer-badge')).color)""")
        if size == "wide":
            if os.environ.get("HEJO_WEBAPP_SHOTS"):
                for n in range(30):
                    await page.shot(f"block-live-{n:02}")
                    await asyncio.sleep(.1)
            # 실제로 보이는 줄을 그대로 쓰며, 같은 상태를 거듭 반영해도 꺼짐이 다시 시작되지 않는다.
            assert await page.evaluate("""(async () => {
                const { updateBlocks } = await import('./js/views/drawer.js');
                const slot = document.querySelector('.dev-blocks[data-kind=boarding]').parentNode;
                const mark = slot.firstChild;
                updateBlocks(slot, 'departed', true);
                const first = mark.getAnimations({subtree:true});
                updateBlocks(slot, 'departed', true);
                return first.length === 4 && mark.getAnimations({subtree:true}).every(a => first.includes(a));
            })()""")
            if os.environ.get("HEJO_WEBAPP_SHOTS"):
                for n in range(12):
                    await page.shot(f"block-off-{n:02}")
                    await asyncio.sleep(.1)
            assert await page.evaluate("""(async () => {
                const { updateBlocks } = await import('./js/views/drawer.js');
                const slot = document.querySelector('.dev-blocks[data-kind=departed]').parentNode;
                for (let i = 0; i < 20; i++) {
                    updateBlocks(slot, 'boarding', true);
                    updateBlocks(slot, 'departed', false);
                }
                return slot.children.length === 1 && slot.firstChild.children.length === 4
                    && !slot.firstChild.getAnimations({subtree:true}).length;
            })()""")
        await page.call("Emulation.setEmulatedMedia", {"features": [{"name": "prefers-reduced-motion", "value": "reduce"}]})
        await frames(page)
        assert await page.evaluate("[...document.querySelectorAll('.dev-blocks')].every(el => !el.getAnimations({subtree:true}).length)")
        await page.shot(f"blocks-{size}-still")
        assert await page.evaluate("""(async () => {
            const { updateBlocks } = await import('./js/views/drawer.js');
            const slot = document.querySelector('.dev-slot');
            updateBlocks(slot, 'boarding', true);
            updateBlocks(slot, 'departed', true);
            return !slot.firstChild.classList.contains('switch-off');
        })()""")

        if size == "wide" and os.environ.get("HEJO_WEBAPP_SHOTS"):
            await measure_blocks(page)


async def measure_blocks(page: Page) -> None:
    """같은 20줄을 모두 화면 안에 놓고 두 구간의 렌더러 작업 시간과 배치 횟수를 잰다."""
    await page.color_scheme("dark")
    await page.call("Emulation.setDeviceMetricsOverride", {"width": 1280, "height": 1560, "deviceScaleFactor": 1, "mobile": False})
    await page.call("Performance.enable")
    await page.evaluate("""(() => {
        const list = document.querySelector('.drawer-rest');
        const row = document.querySelector('.drawer-item:has(.dev-blocks[data-kind=departed])');
        const sample = Array.from({length:20}, () => row.cloneNode(true));
        for (const el of document.querySelectorAll('.drawer-pins, .drawer-now')) el.replaceChildren();
        list.replaceChildren(...sample);
    })()""")

    async def metrics():
        return {m["name"]: m["value"] for m in (await page.call("Performance.getMetrics"))["metrics"]}

    for count in (0, 20):
        visible = await page.evaluate(f"""(async () => {{
            const {{ updateBlocks }} = await import('./js/views/drawer.js');
            const rows = [...document.querySelectorAll('.drawer-rest .dev-slot')];
            for (const el of rows) updateBlocks(el, {count} ? 'boarding' : null, true);
            return rows.filter(el => el.getBoundingClientRect().bottom < innerHeight).length;
        }})()""")
        assert visible == 20
        await asyncio.sleep(.4)
        start = await metrics()
        await asyncio.sleep(3)
        end = await metrics()
        print("웹 블록", count, "주 스레드 CPU ms", round(1000 * (end["ThreadTime"] - start["ThreadTime"]), 1) if "ThreadTime" in end else None, "작업 ms", round(1000 * (end["TaskDuration"] - start["TaskDuration"]), 1),
              "배치", end["LayoutCount"] - start["LayoutCount"])
