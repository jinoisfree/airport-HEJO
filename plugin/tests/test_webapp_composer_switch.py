"""입력면 전환을 시험용 Chromium과 임시 플러그인에서 확인한다."""
import asyncio

import pytest

from fake_hermes import Complete, Delta, Gate, Wait
from harness import async_test, send
from test_webapp_drawer import (  # noqa: F401
    API, HEAD, INPUT, ROW, SEND, TEXT, TITLE, browser, drag, frames, move, never_opens, opened, settled, spot, touch,
)
from test_webapp_light import SHEET, close_drawer, open_drawer, open_newtopic
from webapp_cdp import css

NEW = ':is(.composer-sides button[data-side="new"], .composer-mobile[data-next="new"])'
CHAT = ':is(.composer-sides button[data-side="chat"], .composer-mobile[data-next="chat"])'
MOBILE = '.composer-mobile'
FIELD = '.composer ' + css("newtopic-input")
START = '.composer ' + css("newtopic-send")


async def check_side(page, side, color, thickness):
    style = await page.evaluate("""(() => {
        const panel = document.querySelector('.composer');
        const card = [...panel.querySelectorAll('.composer-face')].find(n => n.getClientRects().length);
        const fill = panel.querySelector('.composer-mobile span') || panel.querySelector('.composer-sides [aria-pressed=true]');
        const send = getComputedStyle(card.querySelector('.composer-send'));
        return [panel.dataset.side, getComputedStyle(fill).backgroundColor,
                getComputedStyle(card.querySelector('textarea')).caretColor, send.backgroundColor,
                send.color, getComputedStyle(card).outlineWidth,
                [...panel.querySelectorAll('.composer-sides button')].map(n =>
                    [n.innerText, n.childElementCount, getComputedStyle(n, '::after').content])];
    })()""")
    assert style[:4] == [side, color, color, color], style
    assert style[4] in ("rgb(10, 13, 18)", "rgb(26, 20, 0)"), style
    assert style[5:] == [thickness, [["New topic", 0, "none"], ["Chat", 0, "none"]]], style


@pytest.mark.parametrize("width,scheme,still", [(390, "dark", False), (1280, "light", True), (390, "light", True), (1280, "dark", False)])
@async_test
async def test_both_faces_keep_drafts_and_only_send_to_their_own_destination(browser, hermes_home, tmp_path, width, scheme, still):
    async with opened(browser, hermes_home, screen={"width": width, "height": 852}, scheme=scheme, still=still) as room:
        page = room.page
        if width == 390:
            assert await page.texts(MOBILE) == ["Chat"]
            assert not await page.count(".composer-sides")
        else:
            assert await page.texts(NEW) == ["New topic"]
            assert await page.texts(CHAT) == ["Chat"]
            left, right = await page.box(NEW), await page.box(CHAT)
            assert left["right"] == right["left"] and left["width"] == right["width"]
            assert right["right"] <= width
        gate = Gate()
        room.fake.script(HEAD, Delta("답을 쓰는 중"), Wait(gate), Complete(text="원래 답 완료"))
        await send(room.env, room.topic, "먼저 보낸 글")
        try:
            await page.shows(TEXT, "답을 쓰는 중")
            await page.compose(INPUT, ["ㅇ", "이"], "이")
            await page.call("Input.insertText", {"text": "어서"})
            chat_file = tmp_path / "chat.txt"
            chat_file.write_text("chat")
            await page.tap(css("composer-plus"))
            await page.attach(css("composer-attach"), [chat_file])
            await page.shows(css("attach-item", state="ready"))
            await page.shows(SEND + ":enabled")
            await check_side(page, "chat", "rgb(255, 197, 61)", "2px")
            await page.shot(f"chat-{width}-{scheme}")
            await page.tap(NEW)
            if still:
                assert await page.evaluate("document.querySelector('.composer-start').getAnimations().length") == 0
            await settled(page)
            assert await page.value(FIELD) == ""
            assert "초안 있음" in (await page.attrs(CHAT, "aria-description" if width == 390 else "aria-label"))[0]
            await page.type(FIELD, "새 질문")
            first_file = tmp_path / "new.txt"
            first_file.write_text("new")
            await page.attach('.composer ' + css("newtopic-attach"), [first_file])
            await page.shows('.composer-start ' + css("attach-item", state="ready"))
            await page.shows(START + ":enabled")
            await page.tap('.composer ' + css("newtopic-secret"))
            await page.shows(START + ":disabled")
            await page.tap('.composer ' + css("newtopic-secret"))
            await page.shows(START + ":enabled")
            await settled(page)
            await check_side(page, "new", "rgb(255, 255, 255)", "1px")
            await page.shot(f"new-{width}-{scheme}")
            await page.tap(CHAT)
            await settled(page)
            assert await page.value(INPUT) == "이어서"
            await page.shows(css("composer-stop"))
            await page.tap(SEND)
            await page.shows(TEXT, "이어서")
            await page.tap(NEW)
            await settled(page)
            assert await page.value(FIELD) == "새 질문"
            assert not any(r.path.endswith("/topics/start") for r in room.server.requests)
        finally:
            gate.open()
        await page.shows(TEXT, "원래 답 완료")
        await page.tap(START)
        await page.shows(TEXT, "새 질문")
        posts = [r for r in room.server.requests if r.method == "POST"]
        chat = [r for r in posts if r.path.endswith("/messages")]
        starts = [r for r in posts if r.path.endswith("/topics/start")]
        assert [(r.path, r.body["text"]) for r in chat] == [(f"{API}/topics/{room.topic}/messages", "이어서")]
        assert len(chat[0].body["attachments"]) == 1
        assert chat[0].body["mode"] == "queue"
        assert [(r.path, r.body["text"]) for r in starts] == [(f"{API}/projects/{room.project}/topics/start", "새 질문")]
        assert [f["name"] for f in starts[0].body["attachments"]] == ["new.txt"]
        assert "mode" not in starts[0].body
        if width == 390:
            assert await page.texts(MOBILE) == ["Chat"]
        else:
            assert await page.attrs(CHAT, "aria-pressed") == ["true"]


@async_test
async def test_late_start_result_does_not_move_or_clear_chat(browser, hermes_home):
    async with opened(browser, hermes_home, screen={"width": 1280}) as room:
        page = room.page
        held = room.server.hold("POST", f"{API}/projects/{room.project}/topics/start")
        try:
            await page.tap(NEW)
            await page.type(FIELD, "먼저 보낸 새 질문")
            await page.tap(START)
            await asyncio.wait_for(held.reached.wait(), timeout=10)
            await page.tap(CHAT)
            await page.type(INPUT, "이어 쓸 글")
        finally:
            held.release()
        await page.shows(NEW + '[aria-label="New topic, 새 주제 시작"]')
        await page.shows(TITLE, "오늘 할 일")
        assert await page.value(INPUT) == "이어 쓸 글"
        await page.tap(NEW)
        assert await page.value(FIELD) == ""
        await page.tap(CHAT)
        await page.tap(SEND)
        await page.shows(TEXT, "이어 쓸 글")
        assert room.server.sent("POST", f"{API}/topics/{room.topic}/messages")[0]["text"] == "이어 쓸 글"


@async_test
async def test_marked_text_and_legacy_new_topic_window(browser, hermes_home):
    async with opened(browser, hermes_home) as room:
        page = room.page
        await page.type(INPUT, "기존 ")
        await page.call("Input.imeSetComposition", {"text": "글", "selectionStart": 1, "selectionEnd": 1})
        await page.tap(NEW)
        assert await page.texts(MOBILE) == ["Chat"]
        await page.call("Input.insertText", {"text": "글"})
        await page.tap(NEW)
        await settled(page)
        await page.type(FIELD, f"@{HEAD} 새 초안")
        await open_newtopic(page)
        assert await page.value(f"{SHEET} {css('newtopic-input')}") == f"@{HEAD} 새 초안"
        await page.tap(css("newtopic-cancel"))
        await page.gone(SHEET)
        await close_drawer(page)
        await settled(page)
        assert await page.value(INPUT) == "기존 글"
        await page.tap(NEW)
        assert await page.value(FIELD) == ""
        assert not any(r.path.endswith(("/topics/start", "/messages")) and r.method == "POST"
                       for r in room.server.requests)


async def check_mobile_controls(page, side):
    assert await page.texts(MOBILE) == [side]
    assert (await page.box(MOBILE + " span"))["height"] == 22
    # 전환 단추의 가운데 44×44 전체가 단추에만 닿는다. 옆 단추의 확장된 터치 영역도 본다.
    assert await page.evaluate("""(() => {
        const button = document.querySelector('.composer-mobile');
        const b = button.getBoundingClientRect();
        if (b.width < 44 || b.height < 44) return false;
        for (const x of [b.left + 1, b.left + b.width / 2, b.right - 1]) {
            for (const y of [b.top + 1, b.top + 22, b.bottom - 1]) {
                const hits = document.elementsFromPoint(x, y).filter(el => el.matches('button, textarea'));
                if (hits.length !== 1 || hits[0] !== button) return false;
            }
        }
        return true;
    })()""")
    for name in (("composer-plus", "setting-model", "setting-context", "composer-send") if side == "Chat"
                 else ("newtopic-attach", "newtopic-secret", "newtopic-send")):
        node = css(name)
        box = await page.box(node)
        assert box["left"] >= 0 and box["right"] <= await page.evaluate("innerWidth")
        await spot(page, node)


@pytest.mark.parametrize("width", [320, 360, 390, 430])
@async_test
async def test_phone_keeps_the_original_writing_area_with_keyboard_and_files(browser, hermes_home, tmp_path, width):
    async with opened(browser, hermes_home, screen={"width": width, "height": 852}) as room:
        page = room.page

        async def measure(name):
            await settled(page)
            card = await page.box(".composer-card")
            editor = await page.box(INPUT)
            await page.shot(f"phone-{width}-{name}")
            return card["height"], editor["width"], card["top"]

        await page.shows(css("setting-model"))
        original = await measure("empty")
        await page.type(INPUT, "첫 줄\n둘째 줄\n셋째 줄")
        # 키보드가 문서 높이는 그대로 두고 보이는 영역만 줄이는 경우를 재현한다.
        await page.evaluate("""(() => {
            Object.defineProperty(visualViewport, 'height', {value: 420, configurable: true});
            visualViewport.dispatchEvent(new Event('resize'));
        })()""")
        await page.shows('[data-keyboard="open"]')
        lines = await measure("keyboard")
        file = tmp_path / "sample.txt"
        file.write_text("data")
        await page.tap(css("composer-plus"))
        await page.attach(css("composer-attach"), [file])
        await page.shows(css("attach-item", state="ready"))
        files = await measure("file")
        # 0.8.19에서 같은 화면·글·첨부로 잰 입력창 높이, 본문 폭, 대화가 보이는 아래 끝.
        assert original == (96, width - 54, 730)
        assert lines == (140, width - 54, 272)
        assert files == (214, width - 54, 198)
        await check_mobile_controls(page, "Chat")
        await page.tap(NEW)
        await settled(page)
        await page.type(FIELD, "새 글")
        assert (await page.box(".composer-card"))["height"] == 96
        assert (await page.box(FIELD))["width"] == width - 54
        await check_mobile_controls(page, "New topic")
        await page.shot(f"phone-{width}-new")
        await page.tap(CHAT)
        await settled(page)
        await page.tap(css("setting-model"))
        await page.shows(css("agent-model"))


@pytest.mark.parametrize("width", [320, 360, 390, 430])
@async_test
async def test_phone_multiple_recipients_use_the_original_recipient_row(browser, hermes_home, width):
    async with opened(browser, hermes_home, screen={"width": width, "height": 680}) as room:
        page = room.page
        await open_drawer(page)
        await page.tap(ROW, "주간 계획")
        await page.shows(TITLE, "주간 계획")
        await settled(page)
        await page.type(INPUT, "기존 글")
        assert (await page.box(".composer-card"))["height"] == 128
        await check_mobile_controls(page, "Chat")
        await page.shot(f"phone-{width}-members")
        await page.tap(NEW)
        await settled(page)
        await page.type(FIELD, "질문")
        assert (await page.box(".composer-card"))["height"] == 128
        await check_mobile_controls(page, "New topic")
        await page.shot(f"phone-{width}-members-new")
        await page.tap('.composer-start .composer-pill')
        await page.tap('.composer-start .composer-chip')
        assert (await page.value(FIELD)).startswith("@")
        await page.tap(CHAT)
        assert await page.value(INPUT) == "기존 글"


async def grip(page):
    box = await page.box(".composer-row")
    return (box["left"] + box["width"] / 2, box["top"] + 18)


@pytest.mark.parametrize("fresh", [True, False])
@async_test
async def test_phone_keeps_side_during_post_and_a_drag_on_send_does_not_send(browser, hermes_home, fresh):
    async with opened(browser, hermes_home) as room:
        page = room.page
        path = f"{API}/projects/{room.project}/topics/start" if fresh else f"{API}/topics/{room.topic}/messages"
        held = room.server.hold("POST", path)
        try:
            if fresh:
                await page.tap(NEW)
                await settled(page)
            await page.type(FIELD if fresh else INPUT, "한 번만")
            button = START if fresh else SEND
            async with never_opens(page, "보내기에서 시작"):
                await drag(page, await spot(page, button), -142)
            assert not room.server.sent("POST", path)
            await page.tap(button)
            await asyncio.wait_for(held.reached.wait(), timeout=10)
            async with never_opens(page, "보내는 동안"):
                await drag(page, await grip(page), 142)
                await settled(page)
                await page.tap(MOBILE)
                await settled(page)
                assert await page.texts(MOBILE) == ["New topic" if fresh else "Chat"]
        finally:
            held.release()
        await page.shows(TEXT, "한 번만")
        assert len(room.server.sent("POST", path)) == 1


@pytest.mark.parametrize("still", [False, True])
@async_test
async def test_swiping_follows_then_returns_or_switches_without_sending(browser, hermes_home, still):
    async with opened(browser, hermes_home, still=still) as room:
        page = room.page
        await page.type(INPUT, "쓰던 글")
        async with never_opens(page, "입력창 전환"):
            start = await grip(page)
            await drag(page, start, -24, ms=150)
            await settled(page)
            assert await page.texts(MOBILE) == ["Chat"]
            await touch(page, "touchStart", start)
            await move(page, start, -130, 0, 240)
            await frames(page)
            x = (await page.box(INPUT))["left"]
            if still:
                assert x == 31
            else:
                assert x < 20
            await touch(page, "touchEnd")
            await settled(page)
            assert await page.texts(MOBILE) == ["New topic"]
            await page.type(FIELD, "새 글")
            await drag(page, await grip(page), 130)
            await settled(page)
            assert await page.value(INPUT) == "쓰던 글"
            await page.tap(NEW)
            assert await page.value(FIELD) == "새 글"
        assert not any(r.method == "POST" and r.path.endswith(("/messages", "/topics/start"))
                       for r in room.server.requests)


@async_test
async def test_swipe_does_not_steal_scrolling_selection_composition_or_screen_edges(browser, hermes_home, tmp_path):
    async with opened(browser, hermes_home) as room:
        page = room.page
        await page.type(INPUT, "한글 선택")
        x, y = await grip(page)
        async with never_opens(page, "전환하면 안 되는 자리"):
            for point, dx, dy in [((x, y), 55, -110), ((17, y), 160, 0), ((373, y), -160, 0)]:
                await drag(page, point, dx, dy)
                assert await page.texts(MOBILE) == ["Chat"]
            await touch(page, "touchStart", (x, y))
            await asyncio.sleep(0.6)
            await move(page, (x, y), 135, 0, 100, lifts=True)
            assert await page.texts(MOBILE) == ["Chat"]
            await page.evaluate("""(() => {
                const editor = document.querySelector('.composer-input');
                editor.focus(); editor.setSelectionRange(0, 2);
            })()""")
            await drag(page, (x, y), -144)
            assert await page.texts(MOBILE) == ["Chat"]
            await drag(page, await spot(page, INPUT), 142)
            assert await page.texts(MOBILE) == ["Chat"]
            await page.tap(INPUT)
            await page.call("Input.imeSetComposition", {"text": "가", "selectionStart": 1, "selectionEnd": 1})
            await drag(page, (x, y), 148)
            await page.call("Input.insertText", {"text": "가"})
            assert await page.texts(MOBILE) == ["Chat"]
            files = [tmp_path / f"sample-{n}.txt" for n in range(4)]
            for file in files:
                file.write_text("data")
            await page.tap(css("composer-plus"))
            await page.attach(css("composer-attach"), files)
            await page.shows(css("attach-item", state="ready"))
            await settled(page)
            await drag(page, await spot(page, ".composer-strip"), -130)
            assert await page.texts(MOBILE) == ["Chat"]
            await page.tap(NEW)
            await settled(page)
            await page.attach('.composer ' + css("newtopic-attach"), files)
            await page.shows('.composer-start ' + css("attach-item", state="ready"))
            await settled(page)
            await drag(page, await spot(page, ".composer-start .attach-list"), -130)
            assert await page.evaluate("document.querySelector('.composer-start .attach-list').scrollLeft") > 30
            assert await page.texts(MOBILE) == ["New topic"]
        assert not any(r.method == "POST" and r.path.endswith(("/messages", "/topics/start"))
                       for r in room.server.requests)
