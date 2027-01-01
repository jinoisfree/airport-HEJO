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
import time
from contextlib import asynccontextmanager
from dataclasses import dataclass
from pathlib import Path
from typing import Any, AsyncIterator, Awaitable, Callable

import pytest

from fake_hermes import Complete, Delta, Gate, Think, ToolEnd, ToolStart, Wait
from harness import async_test, wait_for
from hejo_app.runner import HermesError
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
async def test_ac2_2_my_message_keeps_its_height_after_the_answer(browser, hermes_home):
    """답이 끝나도 읽음 표시가 생기거나 글이 밀리지 않는다. 시각만 남아 좁은 폭에서도 한 줄이다."""
    async with opened(browser, hermes_home) as s:
        page, gate = s.page, Gate()
        s.server.fake.script(HEAD, Delta("생각해 볼게요. "), Wait(gate), Complete())
        await page.type(INPUT, "천천히 답해 줘")
        await page.tap(SEND)
        await page.shows(TEXT, "생각해 볼게요.")
        s.server.fake.steer_error = HermesError("거절")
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
        await page.shows(TEXT, "다음 일도 부탁해")
        assert await page.evaluate(state) == [False, False]
        waiting = await page.evaluate(heights)
        assert len(set(waiting)) == 1  # 40px에서도 시각은 한 줄이다
        gate.open()
        await page.shows(TEXT, "다음 답이에요.")
        assert await page.evaluate(state) == [False, False]
        assert await page.evaluate(heights) == waiting
        await s.server.env.idle()


@pytest.mark.parametrize("expired,total", [(False, 29), (True, 29), (True, 28)])
@pytest.mark.parametrize("top", [0, 110])  # 첫 글 또는 분리될 앞 답을 읽는 중
@async_test
async def test_reconnect_across_reply_page_boundary(browser, hermes_home, monkeypatch, expired, total, top):
    """일반 재연결은 목록이 먼저, 커서 만료는 분리 신호가 먼저 도착한다."""
    from stage6_util import ok_message

    async with opened(browser, hermes_home) as s:
        page, gate, end = s.page, Gate(), Gate()
        s.server.fake.script(HEAD, Delta("앞부분"), Wait(gate), Delta("새로운답"), Wait(end), Complete("새로운답"))
        release, blocked = asyncio.Event(), asyncio.Event()
        bus = s.server.env.runtime.bus
        stream = bus.stream

        async def delayed(*args, **kwargs):
            async for event in stream(*args, **kwargs):
                if "message.created" in event and "reply_part" in event:
                    blocked.set()
                    await release.wait()
                yield event

        latest = older = None
        try:
            await page.type(INPUT, "처음")
            await page.tap(SEND)
            await page.shows(TEXT, "앞부분")
            for i in range(total):
                await ok_message(s.server.env, s.topic, text=f"추가{i}", to=[HEAD], mode="steer")
                await wait_for(lambda: len(s.server.fake.calls_of("steer")) > i)
            await page.shows(TEXT, f"추가{total - 1}")
            await page.evaluate(f"{SCROLLER}.scrollTop = {top}")
            await page.shows(TEXT, "앞부분")
            await page.evaluate(f"""(() => {{
              window.samples = [];
              function sample() {{
                const rows = [...document.querySelectorAll('{TEXT}')];
                samples.push([rows.filter(el => el.innerText === '앞부분').length, {SCROLLER}.scrollTop]);
                window.frame = requestAnimationFrame(sample);
              }}
              sample();
            }})()""")
            if expired:
                latest = s.server.hold("GET", MESSAGES, before=True, times=1)
            else:
                monkeypatch.setattr(bus, "stream", delayed)
            s.server.cut_streams()
            await wait_for(lambda: s.server.stream_count == 0)
            if expired:
                bus.retention = 1
                last = bus.replay_after(0)[-1]
                for _ in range(3):
                    bus.emit(last.type, last.data)
                await asyncio.wait_for(latest.reached.wait(), 10)
                assert any(r.status == 410 and r.path.endswith("/events") for r in s.server.requests)
                gate.open()
                await page.shows(TEXT, "새로운답")
                older = s.server.hold("GET", MESSAGES, before=True, times=1)
                latest.release()
                await asyncio.wait_for(older.reached.wait(), 5)
                await asyncio.sleep(0.3)
                older.release()
            else:
                gate.open()
                await asyncio.wait_for(blocked.wait(), 10)
                await page.shows(TEXT, "새로운답")
            release.set()
            end.open()
            await s.server.env.idle()
            await page.gone(css("composer-stop"))
            samples = await page.evaluate("cancelAnimationFrame(frame); samples")
            assert samples and all(count == 1 and abs(y - top) <= 1 for count, y in samples)
            assert (await page.texts(TEXT)).count("새로운답") == 1
        finally:
            for hold in (latest, older):
                if hold:
                    hold.release()
            release.set()
            gate.open()
            end.open()


@async_test
async def test_split_frames(browser, hermes_home, monkeypatch):
    """둘째 신호를 보류하여 두 신호 사이에도 실제로 그린다."""
    async with opened(browser, hermes_home, before=two_days) as s:
        page, fake = s.page, s.server.fake
        gate = Gate()
        fake.script(HEAD, Delta("앞부분"), Wait(gate), Delta("새로운답"), Complete("새로운답"))
        await page.type(INPUT, "긴 일")
        await page.tap(SEND)
        await page.shows(TEXT, "앞부분")
        await page.type(INPUT, "새 질문")
        await page.tap(SEND)
        await wait_for(lambda: fake.calls_of("steer"))
        await page.shows(TEXT, "새 질문")
        await page.evaluate(f"{SCROLLER}.scrollTop = 1000")
        await page.evaluate(f"""(() => {{
          const rows = () => [...document.querySelectorAll('{TEXT}')].filter(el => el.innerText.includes('앞부분'));
          const old = rows()[0];
          window.samples = [];
          function sample() {{
            samples.push([rows().length, {SCROLLER}.scrollTop, !old.isConnected || !old.innerText.includes('앞부분')]);
            window.frame = requestAnimationFrame(sample);
          }}
          sample();
        }})()""")
        bus = s.server.env.runtime.bus
        emit, held = bus.emit, []
        first = True

        def pause(kind, data, **kwargs):
            nonlocal first
            if not first:
                held.append((kind, data, kwargs))
                return ""
            if kind in ("message.created", "message.completed"):
                first = False
            return emit(kind, data, **kwargs)

        with monkeypatch.context() as patch:
            patch.setattr(bus, "emit", pause)
            gate.open()
            await page.until(lambda: page.evaluate("samples.filter(s => s[2]).length >= 3"), "분리 중 세 프레임")
        for kind, data, kwargs in held:
            emit(kind, data, **kwargs)
        await page.shows(TEXT, "새로운답")
        samples = await page.evaluate("cancelAnimationFrame(frame); samples")
        print("split frames", samples)
        assert all(count == 1 for count, _, _ in samples)
        assert max(y for _, y, _ in samples) - min(y for _, y, _ in samples) <= 1


@pytest.mark.parametrize("phase", ["terminal", "thinking", "writing", "finishing"])
@async_test
async def test_urgent_message_before_work_ends(browser, hermes_home, monkeypatch, phase):
    """측정 구간은 웹 탭부터 가짜 에이전트가 글을 받는 시점과 새 답 조각의 화면 표시까지다."""
    async with opened(browser, hermes_home) as s:
        page, fake = s.page, s.server.fake
        await page.call("Emulation.setDeviceMetricsOverride", {"width": 390, "height": 844, "deviceScaleFactor": 1, "mobile": True})
        read, finish = Gate(), Gate()
        loop = asyncio.get_running_loop()
        received = []
        steer = fake.steer

        def redirect(ref, text, files, sending):
            assert ref.redirect and text == "새 질문"
            if phase == "finishing":
                sending()
                loop.call_soon_threadsafe(read.open)
                raise HermesError("이미 끝남")
            steer(ref, text, files, sending)
            received.append(time.monotonic())
            loop.call_soon_threadsafe(read.open)

        monkeypatch.setattr(fake, "steer", redirect)
        before = {"terminal": ToolStart("t", "terminal"), "thinking": Think(),
                  "writing": Delta("앞부분 "), "finishing": Delta("이전 답")}[phase]
        answer = [Delta("새 질문에 대한 답"), Wait(finish), Delta(" 이어서 완료"), Complete("새 질문에 대한 답 이어서 완료")]
        if phase == "finishing":
            fake.script(HEAD, before, Wait(read), Complete())
            fake.script(HEAD, *answer)
        else:
            end_tool = [ToolEnd("t", "terminal")] if phase == "terminal" else []
            fake.script(HEAD, before, Wait(read), *end_tool, *answer)
        await page.type(INPUT, "긴 일")
        await page.tap(SEND)
        await page.shows(css("composer-stop"))
        await wait_for(lambda: fake.calls_of("run_turn"))
        await page.type(INPUT, "새 질문")
        start = time.monotonic()
        await page.tap(SEND)
        if phase == "finishing":
            await wait_for(lambda: len(fake.calls_of("run_turn")) == 2)
            received.append(time.monotonic())

        async def ordered():
            rows = await page.texts(TEXT)
            return "새 질문" in rows and any("새 질문에 대한 답" in row for row in rows[rows.index("새 질문") + 1:])

        await page.until(ordered, "사용자 글 아래에 새 답 조각")
        visible = time.monotonic()
        print(phase, "fake receive / visible ms", round((received[0] - start) * 1000), round((visible - start) * 1000))
        assert not await page.evaluate("document.querySelector('.chatrow-mine .chatrow-receipt').innerText.includes('읽음')")
        assert not fake.calls_of("interrupt")
        finish.open()
        await page.shows(TEXT, "이어서 완료")
        await s.server.env.idle()
        assert len(fake.calls_of("run_turn")) == (2 if phase == "finishing" else 1)
        await page.goto(s.server.url)
        await page.shows(TEXT, "이어서 완료")
        assert not await page.evaluate("document.body.innerText.includes('읽음')")
        if phase == "writing":
            rows = await page.texts(TEXT)
            assert rows.index("새 질문") > next(i for i, row in enumerate(rows) if "앞부분" in row)
            assert "".join(rows).count("앞부분") == "".join(rows).count("새 질문에 대한 답") == 1


@pytest.mark.parametrize("reject", [False, True])
@async_test
async def test_new_reply_stays_in_view_after_long_answer(browser, hermes_home, reject):
    async with opened(browser, hermes_home) as s:
        page, fake = s.page, s.server.fake
        await page.call("Emulation.setDeviceMetricsOverride", {"width": 390, "height": 844, "deviceScaleFactor": 1, "mobile": True})
        gate, finish = Gate(), Gate()
        body = "".join(f"{i}. 지출 항목 {i}번을 정리했어요.\n" for i in range(1, 41))
        tail = "네, 항목과 금액 두 칸으로 바꿀게요."
        if reject:
            fake.steer_error = HermesError("이미 끝난 차례")
            fake.script(HEAD, Delta(body), Wait(gate), Complete(body))
            fake.script(HEAD, Delta(tail), Wait(finish), Complete(tail))
        else:
            fake.script(HEAD, Delta(body), Wait(gate), Delta("\n\n" + tail), Wait(finish), Complete(tail))
        await page.type(INPUT, "지난달 지출을 정리해 줘")
        await page.tap(SEND)
        await page.shows(TEXT, "항목 40번")
        await page.type(INPUT, "표는 두 칸으로 해 줘")
        await page.tap(SEND)
        await page.shows(TEXT, "표는 두 칸으로")
        await wait_for(lambda: not s.server.env.runtime.engine._steer_pending)
        gate.open()
        await page.shows(TEXT, tail)
        await asyncio.sleep(.6)
        rows = await page.texts(TEXT)
        await page.shot("after-finish" if reject else "mid-answer")
        assert next(i for i, r in enumerate(rows) if "항목 40번" in r) < rows.index("표는 두 칸으로 해 줘") < rows.index(tail)
        assert await page.evaluate("""[...document.querySelectorAll('[data-testid="message-text"]')].slice(-2)
          .every(el => el.getBoundingClientRect().top > 0 && el.getBoundingClientRect().bottom < document.querySelector('.chat-scroll').getBoundingClientRect().bottom + 1)""")
        finish.open()
        await s.server.env.idle()
        await page.goto(s.server.url)
        await page.shows(TEXT, tail)
        assert (await page.texts(TEXT))[-2:] == ["표는 두 칸으로 해 줘", tail]
