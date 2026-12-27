"""웹앱의 날짜 줄과 내 글의 시각(수준 2): 실제 플러그인 라우터 + 가짜 직원 + 시험 전용 Chromium. 실행 조건은 test_webapp_browser.py와 같다.

글의 시각은 DB에 직접 적고 브라우저의 시간대를 서울로 고정한다. 여기서는 줄의 수·자리·높이만 본다. 줄의 글자는 해가 바뀌면 달라지므로
지금 시각을 정할 수 있는 webapp/chat.test.mjs가 `docs/chat-day-cases.json`으로 본다.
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
from pathlib import Path
from typing import Any, AsyncIterator, Awaitable, Callable

import pytest

from fake_hermes import Complete, Delta, Gate, Wait
from harness import async_test
from test_secure_input_browser import _executable
from webapp_cdp import Page, css, launch, open_page
from webapp_server import COOKIE, HEAD, OWNER, WebappServer, assign_head, webapp_server

MESSAGES = "/api/plugins/hejo_app/topics/[^/]+/messages"
INPUT, SEND, TEXT = css("composer-input"), css("composer-send"), css("message-text")
SCROLLER = "document.querySelector('.chat-scroll')"
# 목록에 그려진 차례. 글은 앞에 적힌 번호이고 날짜 줄은 0이다.
ORDER = """[...document.querySelector('.chat-list').children].map((el) => (
    el.matches('.chat-day') ? 0 : parseInt(el.querySelector('[data-testid="message-text"]').innerText)))"""


# -- 무대 ---------------------------------------------------------------------------------------------------------
@pytest.fixture(scope="module")
def browser(tmp_path_factory):
    with launch(_executable(), tmp_path_factory.mktemp("browser")) as endpoint:
        yield endpoint


@dataclass
class Room:
    server: WebappServer
    topic: str    # 관제실의 주제. 열면 이 대화가 보인다
    page: Page = None  # type: ignore[assignment]  # 서버를 준비하는 동안에는 없다


@asynccontextmanager
async def opened(browser: str, home: Path, *, before: Callable[[WebappServer, str], Awaitable[str]] | None = None) -> AsyncIterator[Room]:
    """서버와 로그인한 아이폰 하나. `before`는 관제실에 글을 넣고 열릴 주제의 id를 돌려준다."""
    async with webapp_server(home) as server:
        project, topic = await assign_head(server.env)
        s = Room(server, await before(server, project) if before else topic)
        async with open_page(browser, server.origin) as page:
            s.page = page
            token = secrets.token_hex(8)
            server.sessions[token] = OWNER
            await page.call("Network.setCookie", {"name": COOKIE, "value": token, "url": server.origin, "httpOnly": True, "sameSite": "Lax"})
            await page.call("Emulation.setTimezoneOverride", {"timezoneId": "Asia/Seoul"})
            try:
                await page.goto(server.url)
                await page.shows(css("stream-state", state="live"), timeout=20)
                yield s
                await page.assert_clean()
            except BaseException:
                with contextlib.suppress(Exception):
                    name = re.sub(r"[^\w-]+", "-", os.environ.get("PYTEST_CURRENT_TEST", "test").split("::")[-1].split(" ")[0])
                    await page.shot(f"failed-{name}")
                raise


async def becomes(page: Page, expression: str, wanted: Any, what: str) -> None:
    async def check() -> bool:
        return await page.evaluate(expression) == wanted

    await page.until(check, what)


async def two_days(server: WebappServer, project: str) -> str:
    """서울의 자정을 사이에 둔 글 60개. 1~10번은 앞날, 11~60번은 뒷날이고 UTC로는 모두 같은 날이다. 화면은 30개씩 받는다."""
    [topic] = await server.fill(project, topics=1, messages=60)
    with server.store.txn():
        for seq in range(1, 61):
            at = f"2026-12-20T14:{49 + seq}:00Z" if seq <= 10 else f"2026-12-20T15:{seq - 11:02}:00Z"
            server.store.run("UPDATE messages SET created_at = ?, completed_at = ? WHERE topic_id = ? AND seq = ?", (at, at, topic, seq))
    return topic


# -- 날짜 줄 -------------------------------------------------------------------------------------------------------
@async_test
async def test_ac2_4_older_messages_move_the_day_line_but_not_what_is_being_read(browser, hermes_home):
    """손을 댄 채로 이전 글을 받으면 아무것도 움직이지 않고, 손을 떼면 붙으면서 날짜 줄이 그날 첫 글 앞으로 간다."""
    async with opened(browser, hermes_home, before=two_days) as s:
        page = s.page
        await becomes(page, ORDER, [0, *range(31, 61)], "처음 받은 글과 날짜 줄 하나")
        older = s.server.hold("GET", MESSAGES)
        await page.evaluate(f"{SCROLLER}.scrollTop = 1000")
        await asyncio.sleep(0.3)
        assert not older.reached.is_set()

        await page._touch("touchStart", 200, 300)
        for step in range(1, 21):
            await page._touch("touchMove", 200, 300 + step * 20)
        await asyncio.wait_for(older.reached.wait(), 10)
        await asyncio.sleep(0.3)  # 관성이 끝난 것으로 보는 시간이 지나도 손은 아직 대고 있다
        # 스크롤 자리를 고친 횟수와, 화면에 그려진 뒤의 보던 글(머리 아래로 보이는 첫 글)의 자리를 적는다.
        await page.evaluate(f"""(() => {{
            const scroller = {SCROLLER};
            const {{get, set}} = Object.getOwnPropertyDescriptor(Element.prototype, 'scrollTop');
            window.__writes = 0;
            Object.defineProperty(scroller, 'scrollTop', {{get, set(top) {{ window.__writes += 1; set.call(this, top); }}}});
            const row = [...document.querySelectorAll('.chatrow')].find((el) => el.getBoundingClientRect().top > 140);
            window.__tops = [];
            const tick = () => {{ setTimeout(() => window.__tops.push(row.getBoundingClientRect().top)); requestAnimationFrame(tick); }};
            tick();
        }})()""")
        older.release()

        async def arrived() -> bool:
            return await page.evaluate("performance.getEntriesByType('resource').some(({name, responseEnd}) => name.includes('before=') && responseEnd > 0)")

        await page.until(arrived, "이전 글이 옴")
        await asyncio.sleep(0.5)
        assert await page.evaluate("window.__writes") == 0
        assert await page.evaluate(ORDER) == [0, *range(31, 61)]

        await page._touch("touchEnd")
        await becomes(page, ORDER, [0, *range(1, 11), 0, *range(11, 61)], "이전 글이 모두 붙고 날짜 줄이 날마다 하나")
        await asyncio.sleep(0.3)
        assert await page.evaluate("window.__writes") > 0  # 자리를 고친 횟수를 세고 있었다
        tops = await page.evaluate("window.__tops")
        assert len(tops) >= 5 and max(tops) - min(tops) <= 1  # 이전 글 30개는 프레임마다 6개씩 붙는다
        assert s.server.count("GET", MESSAGES) == 2


@async_test
async def test_the_day_line_sits_centered_with_the_same_gap_as_messages(browser, hermes_home):
    async with opened(browser, hermes_home, before=two_days) as s:
        await becomes(s.page, ORDER, [0, *range(31, 61)], "처음 받은 글과 날짜 줄 하나")
        await s.page.evaluate(f"{SCROLLER}.scrollTop = 0")
        await becomes(s.page, ORDER, [0, *range(1, 11), 0, *range(11, 61)], "모두 붙음")
        lines = await s.page.evaluate("""(() => {
            const list = document.querySelector('.chat-list').getBoundingClientRect();
            return [...document.querySelectorAll('.chat-day')].map((el) => {
                const box = el.getBoundingClientRect(), text = document.createRange();
                text.selectNodeContents(el);
                const words = text.getBoundingClientRect();
                return {role: el.getAttribute('role'), height: box.height, center: words.x + words.width / 2 - list.x - list.width / 2,
                        above: el.previousElementSibling && box.top - el.previousElementSibling.getBoundingClientRect().bottom,
                        below: el.nextElementSibling.getBoundingClientRect().top - box.bottom, first: box.top - list.top};
            });
        })()""")
        assert [line.pop("role") for line in lines] == ["separator"] * 2
        assert (lines[0].pop("above"), lines[0].pop("first")) == (None, pytest.approx(0, abs=0.5))
        assert lines[0] == pytest.approx({"height": 16, "center": 0, "below": 14}, abs=0.5)
        lines[1].pop("first")
        assert lines[1] == pytest.approx({"height": 16, "center": 0, "above": 14, "below": 14}, abs=0.5)


# -- 내 글의 시각 --------------------------------------------------------------------------------------------------
@async_test
async def test_ac2_2_my_message_keeps_its_height_when_it_is_read(browser, hermes_home):
    """앞의 답을 기다리는 글은 아직 읽지 않은 것이다. 아래 줄이 넘칠 만큼 좁은 폭까지 잰다."""
    async with opened(browser, hermes_home) as s:
        page, gate = s.page, Gate()
        s.server.fake.script(HEAD, Delta("생각해 볼게요. "), Wait(gate), Complete())
        await page.type(INPUT, "천천히 답해 줘")
        await page.tap(SEND)
        await page.shows(TEXT, "생각해 볼게요.")
        s.server.fake.script(HEAD, Complete(text="다음 답이에요."))
        await page.type(INPUT, "다음 일도 부탁해")
        await page.tap(SEND)
        mine = "[...document.querySelectorAll('.chatrow-mine')].find((el) => el.innerText.includes('다음 일도 부탁해'))"
        state = f"[Boolean({mine}?.querySelector('.chatrow-unread')), Boolean({mine}?.querySelector({json.dumps(css('message-read'))}))]"
        heights = f"""(() => {{
            const row = {mine}, line = row.querySelector('.chatrow-receipt');
            const found = [row.offsetHeight];
            for (let width = 40; width <= 160; width += 4) {{ line.style.maxWidth = `${{width}}px`; found.push(row.offsetHeight); }}
            line.style.maxWidth = '';
            return found;
        }})()"""
        await becomes(page, state, [True, False], "아직 읽지 않음")
        waiting = await page.evaluate(heights)
        assert len(set(waiting)) > 1  # 줄이 넘치는 폭이 섞여 있다
        gate.open()
        await becomes(page, state, [False, True], "읽음")
        assert await page.evaluate(heights) == waiting
        await s.server.env.idle()
