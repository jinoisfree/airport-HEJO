"""입력면 전환을 시험용 Chromium과 임시 플러그인에서 확인한다."""
import asyncio
import base64
import io
import json
import time

import pytest
from PIL import Image

from fake_hermes import Approval, Complete, Delta, Gate, Wait
from harness import async_test, send, wait_for
from test_webapp_drawer import (  # noqa: F401
    API, HEAD, INPUT, PROJECT, ROW, SEND, TEXT, TITLE, browser, drag, frames, is_closed, is_open, long_chat, move, never_opens, opened, press,
    quiet_customers, resize, seeded, settled, spot, tap_at, touch,
)
from test_webapp_light import SHEET, close_drawer, open_drawer, open_newtopic, png, ready, close_sheet, SONNET
from webapp_cdp import css

NEW, CHAT = '.composer-sides button[data-side="new"]', '.composer-sides button[data-side="chat"]'  # 넓은 화면의 두 단추
SPOKEN = css("composer-switch")  # 폰에서 화면 읽기에만 있는 전환. 보이지도 눌리지도 않는다
FIELD = '.composer ' + css("newtopic-input")
START = '.composer ' + css("newtopic-send")


HINTS = {"Chat": "이어서 대화하기", "New topic": "New topic"}  # 폰에서 빈 칸에 보이는 글


async def side_of(page):
    return {"new": "New topic", "chat": "Chat", "": None}[await page.evaluate("document.querySelector('.composer').dataset.side")]


async def grip(page):
    box = await page.box(".composer-row")
    return (box["left"] + box["width"] / 2, box["top"] + 18)


async def rim(page):
    """카드 위 여백. 조금만 더 내려가도 브라우저가 가까운 글 쓰는 칸을 누른 것으로 본다."""
    box = await page.box(".composer-card")
    return (box["left"] + box["width"] / 2, box["top"] + 3)


async def go(page, side):
    """그 쪽으로 옮긴다. 폰에서는 도구 줄을 밀고, 넓은 화면에서는 단추를 누른다."""
    if await page.count(".composer-sides"):
        await page.tap(NEW if side == "New topic" else CHAT)
    else:
        assert await side_of(page) not in (side, None)
        await drag(page, await grip(page), -120 if side == "New topic" else 120)
    await settled(page)
    assert await side_of(page) == side


async def hint(page):
    """빈 칸에 지금 보이는 안내 글. 글이 있어 보이지 않으면 None."""
    return await page.evaluate("""(() => {
        const field = [...document.querySelectorAll('.composer textarea')].find((el) => el.getClientRects().length);
        return field.matches(':placeholder-shown') ? field.placeholder : null;
    })()""")


async def check_side(page, side, color, scheme):
    style = await page.evaluate("""(() => {
        const panel = document.querySelector('.composer');
        const card = [...panel.querySelectorAll('.composer-face')].find(n => n.getClientRects().length);
        const fill = [...panel.querySelectorAll('.composer-sides [aria-pressed=true]')].find(n => n.getClientRects().length);
        const send = getComputedStyle(card.querySelector('.composer-send'));
        return [panel.dataset.side, fill ? getComputedStyle(fill).backgroundColor : null,
                getComputedStyle(card.querySelector('textarea')).caretColor, send.backgroundColor,
                send.color, getComputedStyle(card).outlineWidth, getComputedStyle(card.querySelector('textarea'), '::placeholder').color,
                [...panel.querySelectorAll('.composer-sides button')].map(n =>
                    [n.innerText, n.childElementCount, getComputedStyle(n, '::after').content])];
    })()""")
    wide = await page.count(".composer-sides") == 1
    ink = color if scheme == "dark" else ("rgb(96, 60, 0)" if side == "chat" else "rgb(36, 50, 74)")
    assert style[:4] == [side, color if wide else None, ink, ink], style
    assert style[4] == ("rgb(255, 255, 255)" if scheme == "light" else ("rgb(10, 13, 18)" if side == "new" else "rgb(26, 20, 0)")), style
    assert style[5:] == ["0px", ink, [["New topic", 0, "none"], ["Chat", 0, "none"]]], style


@pytest.mark.parametrize("width,scheme,still", [(390, "dark", False), (1280, "light", True), (390, "light", True), (1280, "dark", False)])
@async_test
async def test_both_faces_keep_drafts_and_only_send_to_their_own_destination(browser, hermes_home, tmp_path, width, scheme, still):
    async with opened(browser, hermes_home, screen={"width": width, "height": 852}, scheme=scheme, still=still) as room:
        page = room.page
        if width == 390:
            assert await side_of(page) == "Chat"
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
            if not still:
                await settled(page)
            await check_side(page, "chat", "rgb(255, 197, 61)", scheme)
            await page.shot(f"chat-{width}-{scheme}")
            if width == 390:
                await go(page, "New topic")
            else:
                await page.tap(NEW)
                if still:
                    assert await page.evaluate("document.querySelector('.composer-start').getAnimations().length") == 0
                await settled(page)
            assert await page.value(FIELD) == ""
            assert "초안 있음" in (await page.texts(SPOKEN) if width == 390 else await page.attrs(CHAT, "aria-label"))[0]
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
            await check_side(page, "new", "rgb(255, 255, 255)", scheme)
            await page.shot(f"new-{width}-{scheme}")
            await go(page, "Chat")
            assert await page.value(INPUT) == "이어서"
            await page.gone(css("composer-stop"))
            await page.tap(SEND)
            await page.shows(TEXT, "이어서")
            await go(page, "New topic")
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
        assert chat[0].body["mode"] == "steer"
        assert [(r.path, r.body["text"]) for r in starts] == [(f"{API}/projects/{room.project}/topics/start", "새 질문")]
        assert [f["name"] for f in starts[0].body["attachments"]] == ["new.txt"]
        assert "mode" not in starts[0].body
        assert "settings" not in starts[0].body
        if width == 390:
            assert await side_of(page) == "Chat"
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
async def test_marked_text_and_legacy_new_topic_window(browser, hermes_home, tmp_path):
    async with opened(browser, hermes_home) as room:
        page = room.page
        await page.type(INPUT, "기존 ")
        await page.call("Input.imeSetComposition", {"text": "글", "selectionStart": 1, "selectionEnd": 1})
        await drag(page, await grip(page), -120)
        await page.evaluate(f"document.querySelector({SPOKEN!r}).click()")
        assert await side_of(page) == "Chat"
        await page.call("Input.insertText", {"text": "글"})
        await go(page, "New topic")
        await page.type(FIELD, f"@{HEAD} 새 초안")
        await open_newtopic(page)
        assert await page.value(f"{SHEET} {css('newtopic-input')}") == f"@{HEAD} 새 초안"
        file = tmp_path / "draft.txt"
        file.write_text("draft")
        await page.attach(f"{SHEET} {css('newtopic-attach')}", [file])
        await page.shows(f"{SHEET} {css('attach-item', state='ready')}")
        await tap_at(page, 20, 20)
        await page.gone(SHEET)
        await close_drawer(page)
        await open_newtopic(page)
        assert await page.value(f"{SHEET} {css('newtopic-input')}") == f"@{HEAD} 새 초안"
        await page.shows(f"{SHEET} {css('attach-item', state='ready')}", "draft.txt")
        await page.tap(css("newtopic-cancel"))
        await page.gone(SHEET)
        await close_drawer(page)
        await settled(page)
        assert await page.value(INPUT) == "기존 글"
        await go(page, "New topic")
        assert await page.value(FIELD) == f"@{HEAD} 새 초안"
        await page.shows(css("attach-item", state="ready"), "draft.txt")
        assert not any(r.path.endswith(("/topics/start", "/messages")) and r.method == "POST"
                       for r in room.server.requests)


async def check_no_switch(page):
    """전환 단추도 그 자리도 없다. 화면 읽기에만 남은 것은 손가락에 닿지 않는다."""
    assert await page.evaluate("document.querySelectorAll('.composer-mobile, .composer-float').length") == 0
    assert await page.count(".composer-sides") == 0
    found = await page.evaluate(f"""(() => {{
        const flip = document.querySelector({SPOKEN!r}), box = flip.getBoundingClientRect();
        const panel = document.querySelector('.composer').getBoundingClientRect(), card = document.querySelector('.composer-card').getBoundingClientRect();
        const near = [-20, -8, -1, 0, .5, 1, 8, 20];
        const hits = near.flatMap((x) => near.map((y) => document.elementFromPoint(box.x + x, box.y + y))).filter((el) => el && flip.contains(el));
        return {{size: [box.width, box.height], position: getComputedStyle(flip).position, hits: hits.length, above: card.top - panel.top}};
    }})()""")
    assert found == {"size": [1, 1], "position": "absolute", "hits": 0, "above": 0}, found


async def check_mobile_controls(page, side):
    assert await side_of(page) == side
    await check_no_switch(page)
    for name in (("composer-plus", "setting-model", "setting-context", "composer-send") if side == "Chat"
                 else ("newtopic-attach", "setting-model", "newtopic-secret", "newtopic-send")):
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
        await go(page, "New topic")
        await page.type(FIELD, "새 글")
        assert (await page.box(".composer-card"))["height"] == 96
        assert (await page.box(FIELD))["width"] == width - 54
        await check_mobile_controls(page, "New topic")
        await page.shot(f"phone-{width}-new")
        await go(page, "Chat")
        await page.tap(css("setting-model"))
        await page.shows(css("agent-model"))


@async_test
async def test_open_topic_gains_a_recipient_row_when_a_second_member_joins(browser, hermes_home):
    async with opened(browser, hermes_home, before=seeded) as room:
        page = room.page
        await open_drawer(page)
        await page.tap(ROW, "영수증 모으기")
        await page.shows(TITLE, "영수증 모으기")
        await settled(page)
        pill = ".composer-chat-people .composer-pill"
        assert not await page.count(pill)
        topic = room.topic_id("영수증 모으기")
        project = room.one("SELECT project_id FROM topics WHERE id = ?", topic)
        await room.env.ok(await room.env.post(f"/projects/{project}/members", {"profiles": ["atlas"]}))
        # 직원 추가 자체는 이벤트가 없다. 답이 오며 주제 상태가 바뀌면 프로젝트를 다시 읽는다.
        await room.answer("확인했어요.", topic=topic, profile="atlas")
        await page.shows(pill)
        assert (await page.box(".composer-chat-people"))["height"] > 0
        await page.shows(TITLE, "영수증 모으기")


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
        await go(page, "New topic")
        await page.type(FIELD, "질문")
        assert (await page.box(".composer-card"))["height"] == 128
        await check_mobile_controls(page, "New topic")
        await page.shot(f"phone-{width}-members-new")
        await page.tap('.composer-start .composer-pill')
        await page.tap('.composer-start .composer-chip')
        assert (await page.value(FIELD)).startswith("@")
        await go(page, "Chat")
        assert await page.value(INPUT) == "기존 글"


async def safari_touch(page):
    """WebKit 282988처럼 실제 터치의 click만 mouse로 보고한다."""
    await page.evaluate("""(() => {
        const read = Object.getOwnPropertyDescriptor(PointerEvent.prototype, 'pointerType').get;
        Object.defineProperty(PointerEvent.prototype, 'pointerType', {configurable: true, get() {
            const type = read.call(this);
            return this.type === 'click' && type === 'touch' ? 'mouse' : type;
        }});
    })()""")


async def open_keyboard(page):
    """아이폰처럼 보이는 높이만 줄이고, 닫힌 뒤에도 offsetTop을 남긴다."""
    await page.evaluate("""(() => {
        const vv = visualViewport;
        Object.defineProperty(vv, 'offsetTop', {value: 64, configurable: true});
        const resize = height => {
            Object.defineProperty(vv, 'height', {value: height, configurable: true});
            vv.dispatchEvent(new Event('resize'));
        };
        resize(480);
        document.activeElement.addEventListener('blur', () => resize(innerHeight), {once: true});
    })()""")
    await settled(page)


@pytest.mark.parametrize("width, safari", [(390, False), (390, True), (320, True)])
@pytest.mark.parametrize("fresh", [True, False])
@async_test
async def test_touch_send_closes_keyboard_before_reply(browser, hermes_home, fresh, width, safari):
    async with opened(browser, hermes_home, screen={"width": width, "height": 852}) as room:
        page = room.page
        if safari:
            await safari_touch(page)
        path = f"{API}/projects/{room.project}/topics/start" if fresh else f"{API}/topics/{room.topic}/messages"
        held = room.server.hold("POST", path)
        name = ("new" if fresh else "chat") + (f"-safari-{width}" if safari else "")
        room.fake.script(HEAD, Complete(text="일정을 확인했어요"))
        try:
            if fresh:
                await go(page, "New topic")
            editor = FIELD if fresh else INPUT
            single = (await page.box(editor))["height"]
            await page.type(editor, "내일 일정\n확인해 줘")
            await page.call("Input.imeSetComposition", {"text": "요", "selectionStart": 1, "selectionEnd": 1})
            await open_keyboard(page)
            await page.shot(name + "-before")
            await page.tap(START if fresh else SEND)
            await asyncio.wait_for(held.reached.wait(), timeout=10)
            assert await page.evaluate("document.activeElement.matches('.composer')")
            assert await page.evaluate("document.documentElement.style.getPropertyValue('--app-top')") == "0px"
            assert (await page.box(editor))["height"] == single
        finally:
            held.release()
        await page.shows(TEXT, "일정을 확인했어요")
        await settled(page)
        assert [r["text"] for r in room.server.sent("POST", path)] == ["내일 일정\n확인해 줘요"]
        assert await page.value(INPUT) == ""
        assert await page.evaluate("document.activeElement.matches('.composer')")
        assert abs((await page.box(".composer"))["bottom"] - 852) < 2
        await page.shot(name + "-after")
        await page.tap(INPUT)
        assert await page.evaluate("document.activeElement.matches('textarea')")


@async_test
async def test_second_tap_after_keyboard_closes_does_not_select_chat(browser, hermes_home):
    async with opened(browser, hermes_home, screen={"width": 390, "height": 852}) as room:
        page = room.page
        await page.type(INPUT, "두 번 누름")
        await open_keyboard(page)
        point = await spot(page, SEND)
        await tap_at(page, *point)
        await tap_at(page, *point)
        await settled(page)
        assert await page.evaluate("getSelection().toString()") == ""
        assert len(room.server.sent("POST", f"{API}/topics/{room.topic}/messages")) == 1


@pytest.mark.parametrize("width", [320, 390])
@pytest.mark.parametrize("long_press", [True, False])
@async_test
async def test_safari_touch_while_answering(browser, hermes_home, width, long_press):
    async with opened(browser, hermes_home, screen={"width": width, "height": 852}) as room:
        page = room.page
        await safari_touch(page)
        gate = Gate()
        room.fake.script(HEAD, Delta("답을 쓰는 중"), Wait(gate), Delta("추가 답변"), Complete())
        await send(room.env, room.topic, "먼저")
        try:
            await page.shows(TEXT, "답을 쓰는 중")
            await page.type(INPUT, "추가 질문")
            await open_keyboard(page)
            if long_press:
                await page.long_press(SEND)
                await page.shows(css("composer-steer"))
                assert await page.evaluate("document.activeElement.matches('textarea')")
                await page.tap(css("composer-steer"))
            else:
                await page.tap(SEND)
            await settled(page)
            assert await page.evaluate("document.activeElement.matches('.composer')")
            assert [r["mode"] for r in room.server.sent("POST", f"{API}/topics/{room.topic}/messages")] == ["steer"]
            await wait_for(lambda: room.fake.calls_of("steer"))
            assert [c["text"] for c in room.fake.calls_of("steer")] == ["추가 질문"]
        finally:
            gate.open()
        await room.env.idle()
        await page.shows(TEXT, "추가 답변")
        assert (await page.texts(TEXT))[-3:] == ["답을 쓰는 중", "추가 질문", "추가 답변"]


@pytest.mark.parametrize("width", [320, 390])
@async_test
async def test_safari_touch_rejected_send(browser, hermes_home, width):
    async with opened(browser, hermes_home, screen={"width": width, "height": 852}) as room:
        page = room.page
        await safari_touch(page)
        bad = {"error": {"code": "invalid_value", "details": {"field": "settings"}}}
        room.server.fail("POST", f"{API}/topics/{room.topic}/messages", 400, bad)
        await page.type(INPUT, "실패한 글")
        await open_keyboard(page)
        await page.tap(SEND)
        await page.shows(css("outbox-item", state="failed"), "실패한 글")
        assert await page.evaluate("document.activeElement.matches('.composer')")
        await page.tap(css("outbox-discard"))
        await go(page, "New topic")
        room.server.fail("POST", f"{API}/projects/{room.project}/topics/start", 400, bad)
        await page.type(FIELD, "새 질문")
        await open_keyboard(page)
        await page.tap(START)
        await page.shows(css("newtopic-notice"), "요청을 처리할 수 없어요.")
        assert await page.value(FIELD) == "새 질문"
        assert await page.evaluate("document.activeElement.matches('.composer')")


@pytest.mark.parametrize("width", [320, 390])
@async_test
async def test_safari_touch_command(browser, hermes_home, width):
    async with opened(browser, hermes_home, screen={"width": width, "height": 852}) as room:
        page = room.page
        await safari_touch(page)
        for command, button in [("/rename 새 이름", SEND), ("/copy", SEND), ("/co", css("menu-item", id="copy"))]:
            await page.type(INPUT, command)
            await open_keyboard(page)
            await page.tap(button)
            await settled(page)
            assert await page.value(INPUT) == ""
            assert await page.evaluate("document.activeElement.matches('.composer')")
        await page.shows(TITLE, "새 이름")


@pytest.mark.parametrize("fresh", [True, False])
@async_test
async def test_mouse_send_keeps_typing_in_chat(browser, hermes_home, fresh):
    async with opened(browser, hermes_home, screen={"width": 1024, "height": 852}) as room:
        page = room.page
        await write_draft(page, "New topic" if fresh else "Chat", "실제 자판", True)
        x, y = await spot(page, START if fresh else SEND)
        for kind in ("mousePressed", "mouseReleased"):
            await page.call("Input.dispatchMouseEvent", {"type": kind, "x": x, "y": y, "button": "left", "clickCount": 1})
        await page.shows(TEXT, "실제 자판")
        await settled(page)
        await page.call("Input.insertText", {"text": "다음 글"})
        assert await page.value(INPUT) == "다음 글"


@pytest.mark.parametrize("fresh", [True, False])
@async_test
async def test_phone_keeps_side_during_post_and_a_drag_on_send_does_not_send(browser, hermes_home, fresh):
    async with opened(browser, hermes_home) as room:
        page = room.page
        path = f"{API}/projects/{room.project}/topics/start" if fresh else f"{API}/topics/{room.topic}/messages"
        held = room.server.hold("POST", path)
        try:
            if fresh:
                await go(page, "New topic")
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
                assert await side_of(page) == ("New topic" if fresh else "Chat")
                await page.evaluate(f"document.querySelector({SPOKEN!r}).click()")
                await settled(page)
                assert await side_of(page) == ("New topic" if fresh else "Chat")
                await page.shows('.composer > [role="status"]', "전송 중에는 입력창을 바꿀 수 없어요.")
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
            assert await side_of(page) == "Chat"
            await touch(page, "touchStart", start)
            await move(page, start, -130, 0, 240)
            await frames(page)
            x = await page.evaluate("document.querySelector('.composer-input').getBoundingClientRect().left")
            assert (await page.box(".composer-card"))["left"] == 12
            assert abs(x - (31 if still else 31 - 26 * 122 / (369 * .46))) < 1
            await touch(page, "touchEnd")
            await settled(page)
            assert await side_of(page) == "New topic"
            await page.type(FIELD, "새 글")
            await drag(page, await grip(page), 130)
            await settled(page)
            assert await page.value(INPUT) == "쓰던 글"
            await go(page, "New topic")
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
                assert await side_of(page) == "Chat"
            await touch(page, "touchStart", (x, y))
            await asyncio.sleep(0.6)
            await move(page, (x, y), 135, 0, 100, lifts=True)
            assert await side_of(page) == "Chat"
            await page.evaluate("""(() => {
                const editor = document.querySelector('.composer-input');
                editor.focus(); editor.setSelectionRange(0, 2);
            })()""")
            await drag(page, (x, y), -144)
            assert await side_of(page) == "Chat"
            await drag(page, await spot(page, INPUT), 142)
            assert await side_of(page) == "Chat"
            await page.tap(INPUT)
            await page.call("Input.imeSetComposition", {"text": "가", "selectionStart": 1, "selectionEnd": 1})
            await drag(page, (x, y), 148)
            await page.call("Input.insertText", {"text": "가"})
            assert await side_of(page) == "Chat"
            files = [tmp_path / f"sample-{n}.txt" for n in range(4)]
            for file in files:
                file.write_text("data")
            await page.tap(css("composer-plus"))
            await page.attach(css("composer-attach"), files)
            await page.shows(css("attach-item", state="ready"))
            await settled(page)
            await drag(page, await spot(page, ".composer-strip"), -130)
            assert await side_of(page) == "Chat"
            await go(page, "New topic")
            await page.attach('.composer ' + css("newtopic-attach"), files)
            await page.shows('.composer-start ' + css("attach-item", state="ready"))
            await settled(page)
            await drag(page, await spot(page, ".composer-start .attach-list"), -130)
            assert await page.evaluate("document.querySelector('.composer-start .attach-list').scrollLeft") > 30
            assert await side_of(page) == "New topic"
        assert not any(r.method == "POST" and r.path.endswith(("/messages", "/topics/start"))
                       for r in room.server.requests)


# -- 밀기와 글자 동작, 서랍 ---------------------------------------------------------------------------------------------
FACE = "[...document.querySelectorAll('.composer-face')].find((face) => face.getClientRects().length)"
LONG_DRAFT = "\n".join(f"{n}번째 줄에 적은 긴 글" for n in range(1, 16))


async def write_draft(page, side, text, focused):
    """그 면의 글 쓰는 칸을 이 글과 초점으로 맞춘다."""
    if await side_of(page) != side:
        await go(page, side)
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
                        await go(page, side)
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
            for start in (await spot(page, editor), await tool_row(), await rim(page)):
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
            for start in (await spot(page, editor), await tool_row(), await rim(page)):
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
        await page.tap(css("composer-plus"))
        await page.shows(css("composer-attach"))
        await page.tap(css("composer-plus"))
        await page.gone(css("composer-attach"))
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
            for start, dx, dy in [((x, y), 120, 0), ((x, y), 30, 0), ((x, y), 110, -110), (await grip(page), 30, 0), (await rim(page), -30, 0)]:
                await drag(page, start, dx, dy)
                await settled(page)
                assert await side_of(page) == "Chat"
            await drag(page, await rim(page), -120)
            await settled(page)
            assert await side_of(page) == "New topic"
            await go(page, "Chat")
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
        # 카드 바로 위는 단추가 있던 오른쪽 끝까지 모두 대화 화면이다.
        above = (await page.box(".composer-card"))["top"] - 14
        for x in (40, width / 2, width - 40):
            assert await page.evaluate(f"Boolean(document.elementFromPoint({x}, {above}).closest('.chat-stage'))"), x
        await drag(page, (40, above), 170)
        await is_open(page)


@async_test
async def test_a_topic_that_cannot_switch_still_keeps_its_finger(browser, hermes_home):
    async with opened(browser, hermes_home) as room:
        page = room.page
        await room.env.ok(await room.env.post(f"/topics/{room.topic}/archive"))
        await page.shows(INPUT + '[placeholder^="보관된 주제"]')
        await settled(page)
        assert await page.count(SPOKEN) == 0
        async with never_opens(page, "전환이 없는 주제"):
            for start in (await spot(page, INPUT), await grip(page)):
                for way in (-120, 120):
                    await drag(page, start, way)
                    await settled(page)
        assert await page.evaluate("document.querySelector('.composer').dataset.side") == ""


# -- 빈 칸의 안내 글과 화면 읽기 -----------------------------------------------------------------------------------------
@pytest.mark.parametrize("scheme", ["dark", "light"])
@pytest.mark.parametrize("width", [320, 390])
@async_test
async def test_the_empty_field_says_which_side_it_is(browser, hermes_home, width, scheme):
    """단추 없이, 빈 칸의 글이 어느 쪽인지 알린다. 글을 치면 사라지고 다 지우면 돌아온다."""
    async with opened(browser, hermes_home, screen={"width": width, "height": 852}, scheme=scheme, before=seeded) as room:
        page = room.page
        await page.shows(css("setting-model"))
        for crew, height in (("one", 96), ("many", 128)):
            if crew == "many":
                await open_drawer(page)
                await page.tap(ROW, "주간 계획")
                await page.shows(TITLE, "주간 계획")
                await settled(page)
            for side, editor in (("Chat", INPUT), ("New topic", FIELD)):
                if await side_of(page) != side:
                    await go(page, side)
                name = f"hint-{width}-{scheme}-{crew}-{'chat' if side == 'Chat' else 'new'}"
                assert await hint(page) == HINTS[side]
                assert await page.evaluate("""(() => {
                    const face = document.querySelector('.composer-face:not([hidden])');
                    const send = face.querySelector('.composer-send');
                    const field = face.querySelector('textarea');
                    return send.disabled && getComputedStyle(send).backgroundColor.startsWith('color(srgb') &&
                        getComputedStyle(send).boxShadow === 'none' &&
                        getComputedStyle(send).color === getComputedStyle(field, '::placeholder').color &&
                        getComputedStyle(face).backgroundColor === 'rgba(0, 0, 0, 0)' &&
                        getComputedStyle(face).boxShadow === 'none' &&
                        getComputedStyle(field).color === getComputedStyle(face).color;
                })()""")
                await check_no_switch(page)
                assert (await page.box(".composer-card"))["height"] == height
                await page.shot(f"{name}-empty")
                await page.compose(editor, ["ㄱ"], "그")
                assert await hint(page) is None
                await settled(page)
                await page.shot(f"{name}-typed")
                assert (await page.box(".composer-card"))["height"] == height
                await page.call("Input.dispatchKeyEvent", {"type": "keyDown", "key": "Backspace", "code": "Backspace", "windowsVirtualKeyCode": 8})
                assert await page.value(editor) == ""
                assert await hint(page) == HINTS[side]


@async_test
async def test_reasons_not_to_send_come_before_the_hint(browser, hermes_home):
    async with opened(browser, hermes_home, before=quiet_customers) as room:
        page = room.page
        # 새 주제로 바꿀 수 없는 고객 대화에는 안내 글만 있다.
        await open_drawer(page)
        await page.tap(PROJECT, "랜딩 페이지")
        await page.tap(ROW, "고객 A")
        await page.shows(TITLE, "고객 A")
        await settled(page)
        assert await side_of(page) is None and await page.count(SPOKEN) == 0
        assert await hint(page) == "이어서 대화하기"
        await page.shot("hint-390-dark-customer")
        # 보관하면 까닭이 먼저다.
        await room.env.ok(await room.env.post(f"/topics/{room.topic_id('고객 A')}/archive"))
        await page.shows(INPUT + '[placeholder="보관된 주제예요"]')


@async_test
async def test_a_new_topic_without_a_lead_says_so(browser, hermes_home):
    async def leaderless(room):
        await seeded(room)
        room.server.store.run("UPDATE projects SET lead_profile = NULL WHERE id = ?", (room.world.project_id,))

    async with opened(browser, hermes_home, before=leaderless) as room:
        page = room.page
        await open_drawer(page)
        await page.tap(ROW, "주간 계획")
        await page.shows(TITLE, "주간 계획")
        await settled(page)
        await go(page, "New topic")
        assert await hint(page) == "받을 직원이 없어요 · @직원으로 지정하세요"


@async_test
async def test_hints_follow_the_screen_and_wide_screens_keep_their_own(browser, hermes_home):
    async with opened(browser, hermes_home) as room:
        page = room.page

        async def says(text):
            await page.until(lambda: is_hint(page, text), text)

        await go(page, "New topic")
        await says("New topic")
        await resize(page, 1280)
        await says("Hermes에게 맡길 일이나 질문 · @직원")
        assert await page.count(SPOKEN) == 0
        await page.tap(CHAT)
        await says("Hermes에게 메시지")
        await resize(page)
        await says("이어서 대화하기")
        await page.shows(SPOKEN)


async def is_hint(page, text):
    return await hint(page) == text


@pytest.mark.parametrize("title", ["오늘 할 일", "주간 계획"])
@async_test
async def test_a_screen_reader_can_still_switch(browser, hermes_home, title):
    """밀기를 쓸 수 없는 사람에게 남긴 단추. 접근성 트리에 단추로 있고, 누르면 바뀌며 바뀐 쪽을 읽어 준다."""
    async with opened(browser, hermes_home, before=seeded) as room:
        page = room.page
        if title != "오늘 할 일":
            await open_drawer(page)
            await page.tap(ROW, title)
            await page.shows(TITLE, title)
            await settled(page)

        async def spoken():
            tree = await page.call("Accessibility.getFullAXTree")
            found = [(node["role"]["value"], node["name"]["value"]) for node in tree["nodes"]
                     if not node["ignored"] and node.get("name", {}).get("value")]
            return ([name for role, name in found if role == "button" and "전환" in name], [name for role, name in found if role == "textbox"])

        assert await page.evaluate("getComputedStyle(document.querySelector('.composer-spoken')).pointerEvents") == "none"
        await page.call("Accessibility.enable")
        # 입력칸의 이름은 안내 글에 기대지 않아 글을 써도 그대로다.
        assert await spoken() == (["New topic으로 전환"], ["메시지 입력"])
        await page.type(INPUT, "쓰던 글")
        assert await spoken() == (["New topic으로 전환"], ["메시지 입력"])
        await page.evaluate(f"document.querySelector({SPOKEN!r}).click()")
        await settled(page)
        assert await side_of(page) == "New topic"
        await page.shows('.composer > [role="status"]', "New topic, 새 주제 시작")
        assert await spoken() == (["이어서 대화하기로 전환, 초안 있음"], ["New topic, 새 주제 첫 글"])
        await page.evaluate(f"document.querySelector({SPOKEN!r}).click()")
        await settled(page)
        assert await side_of(page) == "Chat" and await page.value(INPUT) == "쓰던 글"
        await page.shows('.composer > [role="status"]', "이어서 대화하기")
        # 보이지 않는 단추에 자판의 초점이 머물지 않는다.
        assert await page.attrs(SPOKEN, "tabindex") == ["-1"]


@async_test
async def test_only_the_contents_follow_the_finger(browser, hermes_home):
    async with opened(browser, hermes_home, before=seeded) as room:
        page = room.page
        start = await grip(page)
        still = await page.box(".composer")
        await touch(page, "touchStart", start)
        await move(page, start, -90, 0, 150)
        await frames(page)
        assert (await page.box(".composer-card"))["left"] == 12
        assert await page.evaluate("document.querySelector('.composer-input').getBoundingClientRect().left < 31")
        assert await page.box(".composer") == still
        await touch(page, "touchEnd")
        await settled(page)
        assert await side_of(page) == "New topic"


@pytest.mark.parametrize("width", [320, 390])
@async_test
async def test_the_last_message_and_floating_things_come_down_to_the_card(browser, hermes_home, width):
    """단추의 줄이 없어진 만큼 대화의 마지막 글, 대기 글, 승인 카드가 카드 바로 위까지 내려온다."""
    async with opened(browser, hermes_home, screen={"width": width, "height": 852}, before=long_chat) as room:
        page = room.page
        gap = """((selector) => document.querySelector('.composer-card').getBoundingClientRect().top
            - Math.max(...[...document.querySelectorAll(selector)].filter((el) => el.checkVisibility()).map((el) => el.getBoundingClientRect().bottom)))(%r)"""
        assert 8 <= await page.evaluate(gap % css("message")) <= 24
        gate = Gate()
        room.fake.script(HEAD, Wait(gate), Approval(request_id="req_float"), Complete(text="끝"))
        held = room.server.hold("POST", f"{API}/topics/{room.topic}/messages")
        await page.type(INPUT, "먼저 보낸 글")
        await page.tap(SEND)
        try:
            await page.shows(css("outbox-item"))
            await settled(page)
            assert await page.evaluate(gap % ".composer-outbox") == 8
        finally:
            held.release()
        gate.open()
        await page.shows(".approval-card")
        await settled(page)
        assert 0 <= await page.evaluate(gap % ".approval-card") <= 24
        await page.shot(f"above-{width}-approval")


@async_test
async def test_partial_swipe_blends_then_returns_and_short_flick_switches(browser, hermes_home):
    async with opened(browser, hermes_home) as room:
        page = room.page
        start = await grip(page)
        await touch(page, "touchStart", start)
        await move(page, start, -93, 0, 220)
        await frames(page)
        assert await page.evaluate("""(() => {
            const active = document.querySelector('.composer-face:not([hidden]):not(.composer-preview)');
            const next = document.querySelector('.composer-preview');
            const half = el => Math.abs(Number(getComputedStyle(el).opacity) - .5) < .04;
            const a = active.querySelector('textarea'), b = next.querySelector('.composer-input');
            const left = el => el.getBoundingClientRect().left;
            return next.inert && half(a) && half(b) && Math.abs(left(a) - 16) < 1 && Math.abs(left(b) - 123) < 1 &&
                [active, next].every((face, i) => {
                    const style = getComputedStyle(face.querySelector('.composer-settings'));
                    const matrix = new DOMMatrix(style.transform);
                    return Number(style.opacity) < .04 && Math.abs(matrix.m41 - (i ? 7 : -7)) < .3 && matrix.m42 === 0;
                }) &&
                half(active.querySelector('.composer-send')) && half(next.querySelector('.composer-send')) &&
                left(active.querySelector('.composer-plus')) === left(next.querySelector('.composer-plus')) &&
                left(active.querySelector('.composer-send')) === left(next.querySelector('.composer-send'));
        })()""")
        await move(page, (start[0] - 93, start[1]), -43, 0, 200)
        await frames(page)
        assert await page.evaluate("""(() => {
            const field = document.querySelector('.composer-preview .composer-input');
            return field.placeholder === 'New topic' && Number(getComputedStyle(field).opacity) > .7 &&
                Number(getComputedStyle(document.querySelector('.composer-input')).opacity) < .3;
        })()""")
        await move(page, (start[0] - 136, start[1]), 70, 0, 240)
        await asyncio.sleep(.1)
        await touch(page, "touchEnd")
        await settled(page)
        assert await side_of(page) == "Chat"
        # 서버의 프레임 간격과 무관하게 55ms 동안 52px을 튕긴 터치 시각을 보낸다.
        begin = time.time() - .055
        for kind, ms, dx in [("touchStart", 0, 0), ("touchMove", 19, 18), ("touchMove", 53, 52), ("touchEnd", 55, 52)]:
            points = [] if kind == "touchEnd" else [{"x": start[0] - dx, "y": start[1], "id": 0}]
            await page.call("Input.dispatchTouchEvent", {"type": kind, "touchPoints": points, "timestamp": begin + ms / 1000})
        await settled(page)
        assert await side_of(page) == "New topic"
        # playState가 finished로 바뀐 다음 브라우저가 완료 콜백을 전달한다.
        await page.gone(".composer-preview", timeout=1)
        assert not await page.evaluate("Boolean(document.querySelector('.composer-preview'))")


@async_test
async def test_tall_draft_moves_glass_and_approval_together(browser, hermes_home):
    async with opened(browser, hermes_home, before=long_chat) as room:
        page = room.page
        room.fake.script(HEAD, Approval(request_id="req_glass"), Complete(text="끝"))
        await send(room.env, room.topic, "확인 요청")
        await page.shows(".approval-card")
        await page.type(INPUT, "길게 쓴 초안 " * 36)
        await settled(page)
        positions = '''(() => {
            const rect = s => document.querySelector(s).getBoundingClientRect();
            const glass = document.querySelector('.composer-glass');
            const top = glass ? glass.getBoundingClientRect().top : rect('.composer-card').top;
            return [top, rect('.approval-card').bottom, rect('.composer-face:not([hidden]):not(.composer-preview) .composer-row').bottom];
        })()'''
        for dx in (-180, 180):
            start = await grip(page)
            before = await page.evaluate(positions)
            await touch(page, "touchStart", start)
            half = 93 if dx > 0 else -93
            await move(page, start, half, 0, 180)
            await frames(page)
            middle = await page.evaluate(positions)
            await move(page, (start[0] + half, start[1]), dx - half, 0, 180)
            await frames(page)
            held = await page.evaluate(positions)
            await touch(page, "touchEnd")
            await frames(page, 1)
            released = await page.evaluate(positions)
            await settled(page)
            after = await page.evaluate(positions)
            assert abs(after[0] - before[0]) > 60
            for i in (0, 1, 2):
                assert abs(middle[i] - (before[i] + after[i]) / 2) <= 2
            for point in (held, released):
                assert abs(point[0] - after[0]) <= 1
                assert abs(point[1] - after[1]) <= 1
            assert abs(after[2] - before[2]) <= 1


@async_test
async def test_recipient_rows_crossfade_without_new_controls(browser, hermes_home):
    async with opened(browser, hermes_home, before=seeded) as room:
        page = room.page
        await open_drawer(page)
        await page.tap(ROW, "주간 계획")
        await page.shows(TITLE, "주간 계획")
        await settled(page)
        for dx in (-93, 93):
            start = await grip(page)
            await touch(page, "touchStart", start)
            await move(page, start, dx, 0, 200)
            await frames(page)
            assert await page.evaluate('''(() => {
                const rows = [...document.querySelectorAll('.composer-face:not([hidden]) :is(.composer-chat-people, .composer-recipients)')];
                return rows.length === 2 && rows.every(el => Math.abs(Number(getComputedStyle(el).opacity) - .5) < .04)
                    && rows.filter(el => el.closest('[inert]')).length === 1;
            })()''')
            await move(page, (start[0] + dx, start[1]), dx, 0, 150)
            await touch(page, "touchEnd")
            await settled(page)
            assert await side_of(page) == ("New topic" if dx < 0 else "Chat")


@pytest.mark.parametrize("scheme", ["dark", "light"])
@async_test
async def test_one_action_follows_marked_text_and_ignores_a_changed_press(browser, hermes_home, scheme):
    async with opened(browser, hermes_home, screen={"width": 390, "height": 852}, scheme=scheme) as room:
        page = room.page
        stop = css("composer-stop")

        async def released():
            # 터치가 끝나도 브라우저가 :active를 잠깐 유지한다. 누름 효과가 풀린 뒤 위치와 크기를 잰다.
            return await page.evaluate("""(() => {
                const button = document.querySelector('.composer-action');
                return !button.matches(':active') && getComputedStyle(button).transform === 'none';
            })()""")

        gate = Gate()
        room.fake.script(HEAD, Delta("답을 쓰는 중"), Wait(gate), Complete(text="완료"))
        await send(room.env, room.topic, "먼저 보낸 글")
        try:
            await page.shows(TEXT, "답을 쓰는 중")
            await page.tap(INPUT)
            await asyncio.sleep(0.55)
            box = await page.box(stop)
            assert await page.attrs(stop, "aria-label") == ["정지"]
            assert await page.evaluate("getComputedStyle(document.querySelector('.composer-action')).color") == "rgb(26, 20, 0)"
            assert await page.attrs(stop, "aria-description") == [None]
            await page.shot(f"{scheme}-empty")
            point = await spot(page, stop)
            await touch(page, "touchStart", point)
            await page.call("Input.imeSetComposition", {"text": "ㄱ", "selectionStart": 1, "selectionEnd": 1})
            await page.shows(SEND)
            await page.gone(stop)
            await touch(page, "touchEnd")
            assert await page.value(INPUT) == "ㄱ"
            await page.call("Input.insertText", {"text": "그리고"})
            await page.until(released, "보내기 누름 효과 종료")
            await settled(page)
            assert await page.attrs(SEND, "aria-label") == ["보내기"]
            assert await page.attrs(SEND, "aria-description") == [None]
            assert await page.box(SEND) == box
            await page.shot(f"{scheme}-text")
            await touch(page, "touchStart", point)
            await page.evaluate("document.activeElement.select()")
            await page.call("Input.insertText", {"text": ""})
            await page.shows(stop)
            await asyncio.sleep(0.55)
            await touch(page, "touchEnd")
            await page.gone(SEND)
            await page.until(released, "정지 누름 효과 종료")
            assert await page.box(stop) == box
            assert await page.evaluate("document.activeElement.tagName") == "TEXTAREA"
            assert await page.attrs(stop, "aria-description") == [None]
            await page.shot(f"{scheme}-cleared")
            assert not any(r.method == "POST" and r.path.endswith(("/messages", "/interrupt")) for r in room.server.requests)
        finally:
            gate.open()
        await page.shows(SEND + ":disabled")


async def half_drag(page, dx=-93):
    start = await grip(page)
    await touch(page, "touchStart", start)
    await move(page, start, dx, 0, 180)
    await frames(page)


@pytest.mark.parametrize("scheme", ["dark", "light"])
@async_test
async def test_glass_blurs_text_across_the_join_during_drag(browser, hermes_home, scheme):
    async with opened(browser, hermes_home, scheme=scheme, screen={"width": 390, "height": 852}) as room:
        page = room.page
        await page.type(INPUT, "초안\n" * 6)
        await settled(page)
        # 카드 뒤에 같은 검은 글자를 깔고 앞쪽 아이콘이 없는 구간의 명암차를 잰다.
        await page.evaluate("""(() => {
            const text = document.createElement('div');
            text.textContent = 'H'.repeat(6000);
            Object.assign(text.style, {position:'absolute', inset:'0', overflow:'hidden', zIndex:1,
                background:'white', color:'black', font:'bold 14px/15px monospace', wordBreak:'break-all'});
            document.querySelector('#dock').before(text);
        })()""")
        await half_drag(page)
        await page.shows(".composer-glass")
        box = await page.box(".composer-card")
        data = await page.call("Page.captureScreenshot", {"format": "png"})
        image = Image.open(io.BytesIO(base64.b64decode(data["data"]))).convert("L")
        await page.shot("blur-" + scheme)

        def contrast(bottom):
            y = round((box["bottom"] - bottom) * 2)
            low, high = image.crop((100, y - 10, 118, y + 10)).getextrema()
            return high - low

        assert contrast(240) > 150  # 카드 밖의 원본
        assert contrast(60) < 20
        assert contrast(36) < 20  # 움직이는 유리와 고정된 아랫부분의 경계
        await touch(page, "touchEnd")


@pytest.mark.parametrize("scheme", ["dark", "light"])
@async_test
async def test_customer_action_ink(browser, hermes_home, scheme):
    async with opened(browser, hermes_home, before=quiet_customers, scheme=scheme) as room:
        page = room.page
        await open_drawer(page)
        await page.tap(PROJECT, "랜딩 페이지")
        await page.tap(ROW, "고객 A")
        await page.shows(TITLE, "고객 A")
        await settled(page)
        assert await side_of(page) is None
        gate = Gate()
        room.fake.script("mira", Delta("답을 쓰는 중"), Wait(gate), Complete(text="끝"))
        await send(room.env, room.topic_id("고객 A"), "첫 글", ["mira"])
        try:
            await page.shows(css("composer-stop"))
            await settled(page)
            ink = "getComputedStyle(document.querySelector('.composer-action')).color"
            assert await page.evaluate(ink) == "rgb(26, 20, 0)"
            await page.type(INPUT, "그리고")
            await page.shows(SEND + ":enabled")
            await settled(page)
            await page.shot("customer-" + scheme)
            assert await page.evaluate(ink) == "rgb(26, 20, 0)"
        finally:
            gate.open()


async def attach_photo(page, tmp_path):
    photo = tmp_path / "blue.png"
    photo.write_bytes(png())
    await page.tap(css("composer-plus"))
    await page.attach(css("composer-attach"), [photo])
    await page.shows("canvas.attach-thumb")


@async_test
async def test_fixed_menu_during_drag(browser, hermes_home, tmp_path):
    async with opened(browser, hermes_home) as room:
        page = room.page
        await attach_photo(page, tmp_path)
        await page.type(INPUT, "/")
        await page.shows(".menu")
        await settled(page)
        await half_drag(page)
        await page.shows(".composer-glass")
        await page.shot("menu-drag")
        for phase in ("drag", "cancel"):
            if phase == "cancel":
                await touch(page, "touchCancel")
                await settled(page)
            menu, card = await page.box(".menu"), await page.box(".composer-card")
            assert abs(menu["left"] - card["left"]) < 1
            assert abs(menu["bottom"] - card["top"] + 6) < 1 and menu["top"] >= 0


@async_test
async def test_photo_preview_during_drag(browser, hermes_home, tmp_path):
    async with opened(browser, hermes_home) as room:
        page = room.page
        await attach_photo(page, tmp_path)
        await go(page, "New topic")
        await half_drag(page, 93)
        await page.shot("photo-drag")
        assert await page.evaluate("""(() => {
            const canvases = [...document.querySelectorAll('canvas.attach-thumb')];
            return canvases.length === 2 && canvases[0].toDataURL() === canvases[1].toDataURL();
        })()""")
        await touch(page, "touchEnd")


@pytest.mark.parametrize("width", [320, 1280])
@async_test
async def test_new_topic_uses_its_own_settings_and_keeps_rejected_draft(browser, hermes_home, width):
    async with opened(browser, hermes_home, screen={"width": width, "height": 852}, before=ready()) as room:
        page = room.page
        await go(page, "New topic")
        chip = ".composer-start " + css("setting-model")
        assert await page.count(css("setting-context")) == 0
        await page.shows(chip, "Opus 5.6")
        await page.shows(chip, "기본")
        await page.tap(chip)
        await page.tap(css("agent-model"))
        await page.tap(css("model-option"), "Sonnet 5.2")
        await asyncio.sleep(.45)
        await page.tap(css("permission-option", value="Plan"))
        await page.evaluate("""(() => {
            const slider = document.querySelector('.agent-range');
            slider.value = '3';
            slider.dispatchEvent(new Event('change'));
        })()""")
        await close_sheet(page)
        await page.type(FIELD, "새 일")
        await go(page, "Chat")
        await page.shows(css("setting-model"), "Opus 5.6")
        await go(page, "New topic")
        await page.shows(chip, "Max")
        path = f"{API}/projects/{room.project}/topics/start"
        room.server.fail("POST", path, 400, {"error": {"code": "invalid_value", "details": {"field": "settings"}}})
        await page.tap(START)
        await page.shows(".newtopic-line", "설정")
        assert await page.value(FIELD) == "새 일"
        assert await page.evaluate("document.activeElement.matches('.composer')")
        await page.shows(chip, "Sonnet 5.2")
        posts = [r for r in room.server.requests if r.path == path and r.method == "POST"]
        assert len(posts) == 1
        assert posts[0].body["settings"] == {HEAD: {"model": SONNET, "permission": "Plan", "reasoning": "Max"}}
        assert not any(r.method == "PUT" and r.path.endswith("/settings") for r in room.server.requests)
        # 서버 쪽 구현과 독립적으로 생성 성공 시 초안이 비워지는지 확인한다.
        room.server.fail("POST", path, 201, {"topic": {"id": room.topic, "project_id": room.project},
                                            "message": {"id": "created"}, "deliveries": []})
        await page.tap(START)
        await page.gone(css("newtopic-notice"))
        if await side_of(page) == "Chat":
            await go(page, "New topic")
        await page.shows(chip, "Opus 5.6")
        assert await page.value(FIELD) == ""


@pytest.mark.parametrize("width", [320, 390])
@pytest.mark.parametrize("scheme", ["light", "dark"])
@async_test
async def test_follow_frames(browser, hermes_home, width, scheme):
    async with opened(browser, hermes_home, screen={"width": width, "height": 852}, scheme=scheme, before=ready()) as room:
        page = room.page
        await page.shows(css("setting-model"), "Opus 5.6")
        for side in (0, 1):
            await settled(page)
            x, y = await grip(page)
            span = min(170, (width - 24) * .46)
            await page.shot(f"app-{width}-{scheme}-{side}-0")
            await touch(page, "touchStart", (x, y))
            for step in range(1, 5):
                progress = step / 4
                await touch(page, "touchMove", (x - 8 - span * progress, y))
                await frames(page)
                values = await page.evaluate("""[...document.querySelectorAll('.composer-face:not([hidden])')].map(face => {
                    const field = getComputedStyle(face.querySelector('textarea'));
                    const row = getComputedStyle(face.querySelector('.composer-settings'));
                    return [new DOMMatrix(field.transform).m41, new DOMMatrix(row.transform).m41,
                        Number(row.opacity), face.querySelector('.composer-round').getBoundingClientRect().left];
                })""")
                assert len(values) == 2
                for i, (tx, row, opacity, left) in enumerate(values):
                    assert abs(tx - (i - progress) * (184 if i else 30)) < 1
                    assert abs(row - (i - progress) * 14) < .15
                    assert abs(opacity - max(0, 1 - 2 * abs(progress - i))) < .02
                    assert left == values[0][-1]
                await page.shot(f"app-{width}-{scheme}-{side}-{step}")
            await touch(page, "touchEnd")
            await settled(page)
            assert await side_of(page) == ("Chat" if side else "New topic")


@async_test
async def test_start_choices_follow_the_first_recipient(browser, hermes_home):
    async with opened(browser, hermes_home) as room:
        page = room.page
        await open_drawer(page)
        await page.tap(ROW, "주간 계획")
        await page.shows(TITLE, "주간 계획")
        await settled(page)
        await go(page, "New topic")
        chip = ".composer-start " + css("setting-model")
        await page.tap(chip)
        await page.tap(css("permission-option", value="Plan"))
        await close_sheet(page)
        await page.type(FIELD, "@atlas @mira ")
        await page.shows(chip + '[aria-label*="Ask"]')
        await page.shows(".newtopic-choice", "Plan")
        await page.tap(".newtopic-choice")
        await page.shows(css("permission-option", value="Plan") + '[aria-pressed="true"]')
        await close_sheet(page)
        await page.tap(chip)
        await page.tap(css("permission-option", value="Accept edits"))
        await close_sheet(page)
        await page.tap(FIELD)
        await page.evaluate("document.activeElement.select()")
        await page.call("Input.insertText", {"text": "@mira 확인"})
        await page.shows(chip + '[aria-label*="Plan"]')
        path = f"{API}/projects/{room.world.project_id}/topics/start"
        room.server.fail("POST", path, 400, {"error": {"code": "invalid_value", "details": {"field": "settings"}}})
        await page.tap(START)
        await page.shows(css("newtopic-notice"), "설정")
        [request] = [r for r in room.server.requests if r.path == path and r.method == "POST"]
        assert request.body["settings"] == {"mira": {"permission": "Plan"}}


@async_test
async def test_swipe_resumes_a_returning_spring(browser, hermes_home):
    async with opened(browser, hermes_home) as room:
        page = room.page
        # 같은 프레임에서 다시 잡아 시간 경과로 인한 이동을 제외한다.
        result = await page.evaluate("""(() => {
            const row = document.querySelector('.composer-row');
            const fire = (type, x, id) => row.dispatchEvent(new PointerEvent(type, {
                pointerId:id, pointerType:'touch', isPrimary:true, clientX:x, clientY:600, bubbles:true
            }));
            const pos = () => document.querySelector('.composer-input').getBoundingClientRect().left;
            fire('pointerdown', 180, 71);
            fire('pointermove', 119, 71);
            fire('pointercancel', 119, 71);
            const before = pos();
            fire('pointerdown', 180, 72);
            fire('pointermove', 170, 72);
            const after = pos();
            fire('pointercancel', 170, 72);
            return [before, after];
        })()""")
        assert result[0] < 25 and abs(result[1] - result[0]) < 1
        await settled(page)
        await page.gone(".composer-preview")
        assert await side_of(page) == "Chat"


@pytest.mark.parametrize("width", [320, 390])
@async_test
async def test_draft_permission_in_both_editors(browser, hermes_home, width):
    async with opened(browser, hermes_home, before=ready(), screen={"width": width, "height": 852}) as room:
        page = room.page
        await go(page, "New topic")
        await page.type(FIELD, "새 작업")
        chip = ".composer-start " + css("setting-model")
        await page.tap(chip)
        await page.tap(css("permission-option", value="Bypass"))
        await page.tap(css("confirm-ok"))
        await page.gone(css("confirm"))
        await close_sheet(page)
        await settled(page)
        await page.shot(f"bypass-{width}")
        async def check_permission(selector):
            await page.shows(selector, "Bypass")
            assert await page.evaluate(f"""(() => {{
                const tag = document.querySelector({json.dumps(selector + " .setting-permission")});
                const rect = tag.getBoundingClientRect();
                const button = tag.closest('button').getBoundingClientRect();
                return tag.scrollWidth <= tag.clientWidth && rect.left >= button.left && rect.right <= button.right
                    && rect.right <= innerWidth && rect.height > 0;
            }})()""")

        await check_permission(chip)
        await open_newtopic(page)
        await settled(page)
        await page.shot(f"newtopic-{width}")
        modal = SHEET + " " + css("setting-model")
        await check_permission(modal)
        await page.tap(modal)
        await page.tap(css("permission-option", value="Plan"))
        await page.tap(css("sheet-close"))
        await page.shows(modal, "Plan")
        assert await page.value(SHEET + " " + css("newtopic-input")) == "새 작업"
        path = f"{API}/projects/{room.project}/topics/start"
        room.server.fail("POST", path, 503, {"error": {"code": "hermes_unavailable"}})
        await page.tap(SHEET + " " + css("newtopic-send"))
        await page.shows(css("newtopic-notice"), "Hermes")
        await page.shows(modal + ":enabled", "Plan")
        [post] = [r for r in room.server.requests if r.path == path and r.method == "POST"]
        assert post.body["settings"] == {HEAD: {"permission": "Plan"}}
        await page.tap(modal)
        await page.tap(".agent-page .btn", "직원 기본값으로 되돌리기")
        await page.tap(css("sheet-close"))
        await page.shows(modal + '[aria-label*="Ask"]')
        room.server.fail("POST", path, 502, {"error": {"code": "hermes_error"}})
        await page.tap(SHEET + " " + css("newtopic-send"))
        await page.shows(css("newtopic-notice"), "Hermes에서 오류")
        posts = [r for r in room.server.requests if r.path == path and r.method == "POST"]
        assert len(posts) == 2 and "settings" not in posts[-1].body


@async_test
async def test_short_model_flick_does_not_also_open_settings(browser, hermes_home):
    async with opened(browser, hermes_home) as room:
        page = room.page
        x, y = await spot(page, css("setting-model"))
        begin = time.time() - .023
        for kind, ms, dx in [("touchStart", 0, 0), ("touchMove", 18, 11), ("touchEnd", 23, 11)]:
            points = [] if kind == "touchEnd" else [{"x": x - dx, "y": y, "id": 0}]
            await page.call("Input.dispatchTouchEvent", {"type": kind, "touchPoints": points, "timestamp": begin + ms / 1000})
        await settled(page)
        assert await side_of(page) == "New topic"
        assert not await page.count(SHEET)


@pytest.mark.parametrize("scheme", ["light", "dark"])
@async_test
async def test_second_recipient_permission_and_large_text(browser, hermes_home, scheme):
    async with opened(browser, hermes_home, screen={"width": 320, "height": 852}, scheme=scheme) as room:
        page = room.page
        await open_drawer(page)
        await page.tap(ROW, "주간 계획")
        await page.shows(TITLE, "주간 계획")
        await settled(page)
        await go(page, "New topic")
        chip = ".composer-start " + css("setting-model")
        normal = await page.box(".composer-card")
        await page.tap(chip)
        await page.tap(css("permission-option", value="Bypass"))
        await page.tap(css("confirm-ok"))
        await page.gone(css("confirm"))
        await close_sheet(page)
        await settled(page)
        assert (await page.box(".composer-card"))["height"] == normal["height"]
        await page.evaluate("document.querySelector('.composer-start .setting-chip').style.fontSize = '20px'")
        await frames(page)
        large = await page.box(chip)
        bar = await page.box(".composer-start .setting-bar")
        await page.evaluate("document.querySelector('.composer-start .setting-chip').style.removeProperty('font-size')")
        await page.type(FIELD, "@atlas @mira 함께 확인")
        await page.shows(".newtopic-choice", "Bypass")
        await settled(page)
        await page.shot("bypass-two-320-" + scheme)
        box = await page.box(".newtopic-choice")
        color = await page.evaluate(r"""(() => {
            const node = document.querySelector('.newtopic-choice');
            return getComputedStyle(node).color.match(/\d+/g).map(Number);
        })()""")
        data = await page.call("Page.captureScreenshot", {"format": "png"})
        image = Image.open(io.BytesIO(base64.b64decode(data["data"]))).convert("RGB")
        scale = image.width / 320
        background = image.getpixel((round((box["left"] + 3) * scale), round((box["y"] + box["height"] / 2) * scale)))

        def luminance(rgb):
            channels = [value / 255 for value in rgb]
            linear = [c / 12.92 if c <= .04045 else ((c + .055) / 1.055) ** 2.4 for c in channels]
            return .2126 * linear[0] + .7152 * linear[1] + .0722 * linear[2]

        low, high = sorted((luminance(color), luminance(background)))
        assert (high + .05) / (low + .05) >= 4.5, (color, background)
        assert box["height"] >= 44 and box["right"] <= 320
        # 둘째 직원의 한 줄(36px)과 간격(6px)만큼만 늘어난다.
        assert (await page.box(".composer-card"))["height"] == normal["height"] + 42
        assert large["height"] >= 48 and bar["height"] >= large["height"]


@async_test
async def test_newtopic_retry_after_model_errors_keeps_one_request(browser, hermes_home):
    from test_webapp_light import assert_locked, live, started, topic_count, unknown_start

    async with unknown_start(browser, hermes_home) as s:
        await live(s.page)
        for status, code in [(503, "hermes_unavailable"), (502, "hermes_error")]:
            s.server.fail("POST", API + started(s), status, {"error": {"code": code}})
            await s.page.tap(css("newtopic-retry"))
            await s.page.shows(css("newtopic-retry") + ":enabled")
            await assert_locked(s.page)
        await s.page.tap(css("newtopic-retry"))
        await s.page.gone(SHEET)
        bodies = await s.only("POST", started(s), None, None, None, None)
        assert bodies[0]["client_message_id"] and bodies == [bodies[0]] * 4
        assert topic_count(s) == 2  # 원래 주제와 첨부를 넣어 만든 주제 하나


@async_test
async def test_push_leaves_nested_newtopic_settings_and_keeps_draft(browser, hermes_home):
    async with opened(browser, hermes_home, before=seeded) as room:
        page = room.page
        await open_newtopic(page)
        field = SHEET + " " + css("newtopic-input")
        await page.type(field, "쓰던 글")
        await page.tap(SHEET + " " + css("setting-model"))
        await page.shows(css("agent-model"))
        await page.evaluate(f"""navigator.serviceWorker.dispatchEvent(new MessageEvent('message', {{
            data: {{type: 'open', topicId: {json.dumps(room.world.topic_id)}}}, ports: [new MessageChannel().port1]
        }}))""")
        await page.shows(TITLE, "주간 계획")
        await page.gone(SHEET)
        await open_drawer(page)
        await page.tap(ROW, "오늘 할 일")
        await page.shows(TITLE, "오늘 할 일")
        await settled(page)
        await open_newtopic(page)
        assert await page.value(field) == "쓰던 글"
