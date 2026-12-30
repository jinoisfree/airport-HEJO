"""입력면 전환을 시험용 Chromium과 임시 플러그인에서 확인한다."""
import asyncio
import json

import pytest

from fake_hermes import Approval, Complete, Delta, Gate, Wait
from harness import async_test, send
from test_webapp_drawer import (  # noqa: F401
    API, HEAD, INPUT, ROW, SEND, TEXT, TITLE, browser, drag, frames, is_closed, is_open, long_chat, move, never_opens, opened, press,
    seeded, settled, spot, touch,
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


# -- 밀기와 글자 동작, 서랍 ---------------------------------------------------------------------------------------------
NEXT = "document.querySelector('.composer-mobile').dataset.next"
FACE = "[...document.querySelectorAll('.composer-face')].find((face) => face.getClientRects().length)"
LONG_DRAFT = "\n".join(f"{n}번째 줄에 적은 긴 글" for n in range(1, 16))


async def side_of(page):
    return {"new": "Chat", "chat": "New topic"}[await page.evaluate(NEXT)]


async def write_draft(page, side, text, focused):
    """그 면의 글 쓰는 칸을 이 글과 초점으로 맞춘다."""
    if await side_of(page) != side:
        await page.tap(MOBILE)
        await settled(page)
    editor = INPUT if side == "Chat" else FIELD
    await page.evaluate(f"""(() => {{
        const field = document.querySelector({editor!r});
        field.focus();
        field.value = {text!r};
        field.setSelectionRange(field.value.length, field.value.length);
        field.dispatchEvent(new InputEvent('input', {{bubbles: true, inputType: 'insertText'}}));
        {'' if focused else 'field.blur();'}
    }})()""")
    await settled(page)
    return editor


@pytest.mark.parametrize("side", ["Chat", "New topic"])
@pytest.mark.parametrize("width", [320, 390])
@pytest.mark.parametrize("like_safari", [False, True])
@async_test
async def test_swiping_on_the_writing_area_switches_only_when_no_text_is_being_edited(browser, hermes_home, width, side, like_safari):
    async with opened(browser, hermes_home, screen={"width": width, "height": 852}) as room:
        page = room.page
        other = "New topic" if side == "Chat" else "Chat"
        # 사파리는 쓰는 글 위를 밀어도 pointercancel을 보내지 않는다(iOS 26.5에서 잰 것). 크로미움에서도 swipe.js의 판정만으로 막는지 본다.
        if like_safari:
            await page.evaluate("""(() => {
                const sheet = new CSSStyleSheet();
                sheet.replaceSync('.composer-input { touch-action: pan-y pinch-zoom !important; }');
                document.adoptedStyleSheets = [sheet];
            })()""")
        async with never_opens(page, "글 쓰는 칸을 밀기"):
            for text, focused, wanted in [("", False, other), ("", True, other), ("쓰던 글", False, other), ("쓰던 글", True, side)]:
                for way in (-1, 1):
                    editor = await write_draft(page, side, text, focused)
                    before = await page.evaluate(f"(() => {{ const f = document.querySelector({editor!r}); return [f.value, f.selectionStart, f.selectionEnd]; }})()")
                    await drag(page, await spot(page, editor), way * 100)
                    await settled(page)
                    assert await side_of(page) == wanted, (text, focused, way)
                    if wanted != side:
                        assert await page.evaluate("document.activeElement.matches('textarea')") is focused
                        await page.tap(MOBILE)
                        await settled(page)
                    assert await page.evaluate(f"(() => {{ const f = document.querySelector({editor!r}); return [f.value, f.selectionStart, f.selectionEnd]; }})()") == before
            # 글을 쓰는 중에도 도구 줄은 밀 수 있다.
            await write_draft(page, side, "쓰던 글", True)
            row = await page.evaluate(f"(() => {{ const b = {FACE}.querySelector('.composer-row').getBoundingClientRect(); return [b.x + b.width / 2, b.y + 18]; }})()")
            await drag(page, tuple(row), 100)
            await settled(page)
            assert await side_of(page) == other


@pytest.mark.parametrize("side", ["Chat", "New topic"])
@pytest.mark.parametrize("width", [320, 390])
@async_test
async def test_text_gestures_always_win_over_swiping(browser, hermes_home, width, side):
    async with opened(browser, hermes_home, screen={"width": width, "height": 852}) as room:
        page = room.page
        picked = "(() => { const f = %s.querySelector('textarea'); return [f.selectionStart, f.selectionEnd]; })()" % FACE

        async def tool_row():
            return tuple(await page.evaluate(f"(() => {{ const b = {FACE}.querySelector('.composer-row').getBoundingClientRect(); return [b.x + b.width / 2, b.y + 18]; }})()"))

        async with never_opens(page, "글자 동작"):
            # 고른 글자가 있으면 어디서 밀어도 그대로이고 고른 범위도 남는다.
            editor = await write_draft(page, side, "가나다라 마바사", True)
            await page.evaluate(f"document.querySelector({editor!r}).setSelectionRange(0, 4)")
            for start in (await spot(page, editor), await tool_row(), await spot(page, MOBILE)):
                await drag(page, start, -100)
                await settled(page)
                assert (await side_of(page), await page.evaluate(picked)) == (side, [0, 4])
            # 누르는 사이에 커서가 움직였다.
            for focused in (True, False):
                await write_draft(page, side, "가나다라 마바사", focused)
                start = await tool_row() if focused else await spot(page, editor)
                await touch(page, "touchStart", start)
                await page.evaluate(f"document.querySelector({editor!r}).setSelectionRange(2, 2)")
                await move(page, start, 110, 0, 150, lifts=True)
                await settled(page)
                assert (await side_of(page), await page.evaluate(picked)) == (side, [2, 2])
            # 길게 누른 뒤에 끌었다.
            for text in ("", "가나다라 마바사"):
                editor = await write_draft(page, side, text, False)
                start = await spot(page, editor)
                await touch(page, "touchStart", start)
                await asyncio.sleep(0.6)
                await move(page, start, 110, 0, 150, lifts=True)
                await settled(page)
                assert await side_of(page) == side
            # 조합 중이다.
            editor = await write_draft(page, side, "", True)
            await page.call("Input.imeSetComposition", {"text": "가", "selectionStart": 1, "selectionEnd": 1})
            for start in (await spot(page, editor), await tool_row(), await spot(page, MOBILE)):
                await drag(page, start, 100)
                assert await side_of(page) == side
            await page.call("Input.insertText", {"text": "가"})
            assert await page.value(editor) == "가"


@pytest.mark.parametrize("side", ["Chat", "New topic"])
@pytest.mark.parametrize("focused", [False, True])
@pytest.mark.parametrize("width", [320, 390])
@async_test
async def test_long_drafts_still_scroll_and_pinch_reaches_the_browser(browser, hermes_home, width, side, focused):
    async with opened(browser, hermes_home, screen={"width": width, "height": 852}) as room:
        page = room.page
        editor = await write_draft(page, side, LONG_DRAFT, focused)
        field = f"document.querySelector({editor!r})"
        await page.evaluate(f"{field}.scrollTop = 0")
        x, y = await spot(page, editor)
        async with never_opens(page, "긴 글 스크롤"):
            await drag(page, (x, y + 40), 6, -80)
            await page.until(lambda: page.evaluate(f"{field}.scrollTop > 30"), "긴 글이 안에서 넘어감")
            assert await side_of(page) == side
            await touch(page, "touchStart", (x - 30, y), (x + 30, y))
            await move(page, (x - 30, y), -60, 0, 150, fingers=2)
            await touch(page, "touchEnd")
            await settled(page)
            assert await side_of(page) == side
        # 확대는 브라우저가 한다. 쓰는 글이 있는 칸은 전처럼 아무것도 막지 않는다.
        assert await page.evaluate(f"getComputedStyle({field}).touchAction") == ("auto" if focused else "pan-y pinch-zoom")


@async_test
async def test_a_finger_taken_by_the_caret_does_not_swallow_the_next_press(browser, hermes_home):
    """iOS 27.0은 커서를 끌기 시작하면 pointerup도 pointercancel도 보내지 않는다(시뮬레이터에서 잰 것)."""
    async with opened(browser, hermes_home) as room:
        page = room.page
        lost = f"""document.querySelector({INPUT!r}).dispatchEvent(new PointerEvent('pointerdown',
            {{bubbles: true, isPrimary: true, pointerId: 99, pointerType: 'touch', button: 0, clientX: 200, clientY: 760}}))"""
        await write_draft(page, "Chat", "", True)
        await page.evaluate(lost)
        await page.tap(MOBILE)
        await settled(page)
        assert await side_of(page) == "New topic"
        await page.tap(MOBILE)
        await settled(page)
        await page.evaluate(lost)
        await drag(page, await grip(page), 120)
        await settled(page)
        assert await side_of(page) == "New topic"


@pytest.mark.parametrize("width", [320, 390])
@async_test
async def test_a_finger_belongs_to_where_it_started(browser, hermes_home, width):
    async with opened(browser, hermes_home, screen={"width": width, "height": 852}) as room:
        page = room.page
        editor = await write_draft(page, "Chat", "쓰던 글", True)
        x, y = await spot(page, editor)
        async with never_opens(page, "입력창에서 시작"):
            for start, dx, dy in [((x, y), 120, 0), ((x, y), 30, 0), ((x, y), 110, -110), (await grip(page), 30, 0), (await spot(page, MOBILE), -30, 0)]:
                await drag(page, start, dx, dy)
                await settled(page)
                assert await side_of(page) == "Chat"
            await drag(page, await spot(page, MOBILE), -120)
            await settled(page)
            assert await side_of(page) == "New topic"
            await page.tap(MOBILE)
            await settled(page)
        # 대화에서 시작했다. 입력창 위에서 떼어도 서랍의 것이다.
        bubble = await spot(page, TEXT)
        await touch(page, "touchStart", bubble)
        await move(page, bubble, 40, 0, 80)
        await move(page, (bubble[0] + 40, bubble[1]), 130, y - bubble[1], 200)
        await asyncio.sleep(0.1)
        await touch(page, "touchEnd")
        await is_open(page)
        assert await side_of(page) == "Chat"
        # 입력창이 있는 높이에서 서랍을 밀어 닫고, 닫히는 동안 다시 민다.
        low = (width - 60, y)
        await touch(page, "touchStart", low)
        await move(page, low, -200, 0, 150, lifts=True)
        await touch(page, "touchStart", low)
        await move(page, low, -110, 0, 100, lifts=True)
        await is_closed(page)
        assert await side_of(page) == "Chat"
        # 띄운 단추 옆의 빈자리는 대화 화면이다.
        flip = await page.box(MOBILE)
        assert await page.evaluate(f"Boolean(document.elementFromPoint(40, {flip['top'] + 10}).closest('.chat-stage'))")
        await drag(page, (40, flip["top"] + 10), 170)
        await is_open(page)


@async_test
async def test_a_topic_that_cannot_switch_still_keeps_its_finger(browser, hermes_home):
    async with opened(browser, hermes_home) as room:
        page = room.page
        await room.env.ok(await room.env.post(f"/topics/{room.topic}/archive"))
        await page.shows(INPUT + '[placeholder^="보관된 주제"]')
        await settled(page)
        assert await page.count(MOBILE) == 0
        async with never_opens(page, "전환이 없는 주제"):
            for start in (await spot(page, INPUT), await grip(page)):
                for way in (-120, 120):
                    await drag(page, start, way)
                    await settled(page)
        assert await page.evaluate("document.querySelector('.composer').dataset.side") == ""


# -- 전환 단추의 자리 --------------------------------------------------------------------------------------------------
OVERLAPS = """((selectors) => {
    const flip = document.querySelector('.composer-mobile');
    const shown = (el) => el && el.checkVisibility({visibilityProperty: true}) && el.getClientRects().length > 0;
    if (!shown(flip)) return 'hidden';
    const a = flip.getBoundingClientRect();
    return selectors.filter((selector) => [...document.querySelectorAll(selector)].filter(shown).some((el) => {
        const b = el.getBoundingClientRect();
        return Math.min(a.right, b.right) - Math.max(a.left, b.left) > .5 && Math.min(a.bottom, b.bottom) - Math.max(a.top, b.top) > .5;
    }));
})(%s)"""
NEIGHBOURS = [".composer-steer", ".composer-outbox", ".composer-plus-list", ".menu", ".chat-latest", "#cards > :not(:empty)", ".composer-notice:not(:empty)",
              ".composer-field", ".composer-strip > *", ".newtopic-guide:not(:empty)", ".composer-start .newtopic-line", ".message-text"]


async def overlaps(page):
    await settled(page)
    return await page.evaluate(OVERLAPS % json.dumps(NEIGHBOURS))


async def check_floating(page, width):
    card, flip, pill = await page.box(".composer-card"), await page.box(MOBILE), await page.box(MOBILE + " span")
    assert card["height"] == 96 and card["right"] == width - 12
    assert pill["right"] == flip["right"] == card["right"]
    assert pill["bottom"] == card["top"] - 4
    assert flip["width"] >= 44 and flip["height"] >= 44
    assert await page.count(".composer-row .composer-mobile, .composer-recipients .composer-mobile") == 0
    assert await overlaps(page) == []
    return [flip[key] for key in ("left", "top", "right", "bottom")] if await side_of(page) == "Chat" else [flip[key] for key in ("top", "right", "bottom")]


@pytest.mark.parametrize("scheme", ["dark", "light"])
@pytest.mark.parametrize("width", [320, 390])
@async_test
async def test_the_switch_floats_outside_for_one_agent_and_sits_inside_for_many(browser, hermes_home, width, scheme):
    async with opened(browser, hermes_home, screen={"width": width, "height": 852}, scheme=scheme, before=seeded) as room:
        page = room.page
        await page.shows(css("setting-model"))
        chat = await check_floating(page, width)
        await page.shot(f"float-{width}-{scheme}-chat")
        # 카드만 손가락을 따라간다.
        start = await grip(page)
        await touch(page, "touchStart", start)
        await move(page, start, -90, 0, 150)
        await frames(page)
        assert (await page.box(".composer-card"))["left"] < 0
        flip = await page.box(MOBILE)
        assert [flip[key] for key in ("left", "top", "right", "bottom")] == chat
        await touch(page, "touchEnd")
        await settled(page)
        assert await side_of(page) == "New topic"
        assert await check_floating(page, width) == chat[1:]
        await page.shot(f"float-{width}-{scheme}-new")
        # 주제를 옮기면 자리도 바로 따라간다.
        for title, floats in (("주간 계획", False), ("오늘 할 일", True)):
            await open_drawer(page)
            await page.tap(ROW, title)
            await page.shows(TITLE, title)
            assert bool(await page.count(".composer-float .composer-mobile")) is floats
            assert bool(await page.count(".composer-chat-people .composer-mobile")) is not floats
            await settled(page)
            await page.shot(f"place-{width}-{scheme}-{'solo' if floats else 'many'}")
        # 직원이 늘어도 따라간다.
        await open_drawer(page)
        await page.tap(ROW, "영수증 모으기")
        await page.shows(TITLE, "영수증 모으기")
        await page.shows(".composer-float .composer-mobile")
        accounts = room.one("SELECT id FROM projects WHERE name = ?", "회계 정리")
        await room.env.ok(await room.env.post(f"/projects/{accounts}/members", {"profiles": ["mira"]}))
        await room.add_topic(accounts, "새 직원 맞이", 1)  # 주제가 생기면 화면이 프로젝트를 다시 읽는다
        await page.shows(".composer-chat-people .composer-mobile")


@pytest.mark.parametrize("width", [320, 390])
@async_test
async def test_the_floating_switch_gives_way_to_everything_above_the_card(browser, hermes_home, width):
    async with opened(browser, hermes_home, screen={"width": width, "height": 852}, before=long_chat) as room:
        page = room.page
        await page.evaluate("document.querySelector('.chat-scroll').scrollTop -= 400")
        await page.shows(css("chat-latest"))
        assert await overlaps(page) == []
        await page.tap(css("chat-latest"))
        await page.gone(css("chat-latest"))
        assert await overlaps(page) == []  # 마지막 글이 가려지지 않는다
        await page.tap(css("composer-plus"))
        assert await overlaps(page) == "hidden"
        await page.shot(f"give-way-{width}-plus")
        await page.tap(css("composer-plus"))
        await page.gone(css("composer-attach"))
        for side, sign in (("Chat", "/"), ("New topic", "@")):
            editor = await write_draft(page, side, sign, True)
            await page.shows(css("menu"))
            assert await overlaps(page) == "hidden"
            await page.shot(f"give-way-{width}-menu-{side}")
            await write_draft(page, side, "", True)
            await page.gone(css("menu"))
            assert await overlaps(page) == [], editor
        await page.tap(MOBILE)
        await settled(page)
        # 보내지 못한 글, 답하는 중의 바로 보내기, 승인 카드
        gate = Gate()
        room.fake.script(HEAD, Wait(gate), Approval(request_id="req_float"), Complete(text="끝"))
        held = room.server.hold("POST", f"{API}/topics/{room.topic}/messages")
        await page.type(INPUT, "먼저 보낸 글")
        await page.tap(SEND)
        try:
            await page.shows(css("outbox-item"))
            assert await overlaps(page) == []
            await page.shot(f"give-way-{width}-outbox")
        finally:
            held.release()
        await page.shows(css("composer-stop"))
        await page.type(INPUT, "끼워 넣을 글")
        await page.long_press(SEND)
        await page.shows(css("composer-steer"))
        assert await overlaps(page) == "hidden"
        await page.shot(f"give-way-{width}-steer")
        await press(page, "Escape")
        await page.gone(css("composer-steer"))
        assert await overlaps(page) == []
        gate.open()
        await page.shows(".approval-card")
        assert await overlaps(page) == []
        await page.shot(f"give-way-{width}-approval")
