"""웹앱 부드러움 시험(수준 2): 393×852, CPU 4배 느리게에서 일곱 장면을 5초씩 잰다(spec "부드러움 기준" 2번).

**이 파일은 혼자 돌린다.** 다른 시험이나 빌드와 동시에 돌리면 컴퓨터가 바빠 값이 흔들린다.

    cd plugin && HEJO_TEST_BROWSER=<경로> uv run pytest tests/test_webapp_smooth.py

장면마다 바로 앞에 빈 페이지를 같은 방법으로 재어 함께 적는다. 빈 페이지가 기준을 못 넘으면 앱이 아니라 측정 환경의 문제이며,
건너뛰지 않고 그 이유로 실패한다. macOS는 백그라운드 서비스가 띄운 프로세스의 타이머를 수십 ms씩 늦추므로, 컴퓨터가 한가한데도
빈 페이지가 초당 60프레임을 못 내면 터미널에서 직접 돌린다.
"""

from __future__ import annotations

import asyncio
import itertools
import re
from contextlib import asynccontextmanager
from dataclasses import dataclass
from typing import Any, AsyncIterator, Awaitable, Callable

import pytest

from harness import async_test
from test_secure_input_browser import _executable
from webapp_cdp import WIDTH, Frames, Page, css, launch, open_page
from webapp_server import OWNER, WebappServer, assign_head, webapp_server

SECONDS = 5
SLOW_CPU = 4
FULL_RATE = 60           # 시험용 브라우저가 초당 그리는 프레임
MAX_SLOW_SHARE = 0.02    # 34ms 넘는 프레임
MIN_RATE_SHARE = 0.9     # 빈 페이지와 견준 프레임 수
PAUSE_MS = 60            # 자체 시험이 일부러 넣는 멈춤

MESSAGES = 200
CHUNKS_PER_SECOND = 30
CHUNKS = 135             # 4.5초. 답이 끝날 때 다시 그리는 것까지 5초 안에 들어온다
MOVING = 0.5             # 창이 다 움직인 뒤 자리를 읽을 때까지

MESSAGE, MESSAGE_TEXT = css("message"), css("message-text")
Point = tuple[float, float]
Act = Callable[[float], Awaitable[None]]           # 끝나는 시각까지 화면을 움직인다
Missing = Callable[[], Awaitable[list[str]]]       # 장면이 일어나지 않은 점. 모두 일어났으면 빈 목록


# -- 재기와 판정 ----------------------------------------------------------------------------------------------------
@dataclass(frozen=True)
class Reading:
    frames: Frames
    seconds: float

    @property
    def rate(self) -> float:
        return self.frames.count / self.seconds

    def __str__(self) -> str:
        count, over = self.frames.count, self.frames.over_34
        return (f"{self.seconds:.1f}초 · 프레임 {count}개(초당 {self.rate:.1f}) · 최장 {self.frames.longest_ms:.1f}ms · "
                f"34ms 초과 {over / max(count, 1):.1%}({over}개) · 50ms 초과 {self.frames.stalls_50}회")


async def measure(page: Page, act: Act) -> Reading:
    """`act`가 움직이는 동안의 프레임. 재는 동안에는 손가락 입력만 보내고 페이지에 아무것도 묻지 않는다."""
    loop = asyncio.get_running_loop()
    await page.frames_start()
    start = loop.time()
    await act(start + SECONDS)
    await asyncio.sleep(start + SECONDS - loop.time())
    seconds = loop.time() - start
    return Reading(await page.frames_stop(), seconds)


async def still(_until: float) -> None:
    """아무것도 하지 않는다."""


def pace(reading: Reading, full_rate: float) -> list[str]:
    frames, found = reading.frames, []
    if frames.stalls_50:
        found.append(f"50ms 넘는 멈춤 {frames.stalls_50}회(최장 {frames.longest_ms:.1f}ms)")
    if frames.over_34 > frames.count * MAX_SLOW_SHARE:
        found.append(f"34ms 넘는 프레임 {frames.over_34}/{frames.count}개(2%까지)")
    if reading.rate < full_rate * MIN_RATE_SHARE:
        found.append(f"초당 {reading.rate:.1f}프레임(초당 {full_rate:.1f}의 90%부터)")
    return found


def verdict(blank: Reading, scene: Reading, missing: list[str]) -> list[str]:
    """통과하면 빈 목록. 장면이 일어나지 않았거나 측정 환경이 기준을 못 넘으면 장면의 값이 좋아도 실패다."""
    return [*(f"장면이 일어나지 않았다: {text}" for text in missing),
            *(f"측정 환경이 기준을 못 넘어 앱의 결과로 볼 수 없다. 빈 페이지: {text}" for text in pace(blank, FULL_RATE)),
            *(f"장면: {text}" for text in pace(scene, blank.rate))]


def accept(problems: list[str]) -> None:
    if problems:
        pytest.fail("\n".join(problems), pytrace=False)


@pytest.fixture
def report(capsys):
    """통과해도 보이게 적는다. 통합 담당이 이 줄을 기록한다."""
    def write(name: str, blank: Reading, scene: Reading) -> None:
        with capsys.disabled():
            print(f"\n[부드러움] {name}\n  빈 페이지: {blank}\n  장면:      {scene} · 빈 페이지의 {scene.rate / max(blank.rate, 1):.0%}")
    return write


# -- 화면 열기 -----------------------------------------------------------------------------------------------------
@pytest.fixture(scope="module")
def browser(tmp_path_factory):
    with launch(_executable(), tmp_path_factory.mktemp("browser")) as endpoint:
        yield endpoint


@dataclass(frozen=True)
class Stage:
    server: WebappServer
    page: Page
    blank: Reading
    topics: list[str]    # 글이 200개 넘게 든 헤드 프로젝트의 주제. 뒤의 것이 목록의 위에 온다


@asynccontextmanager
async def opened(browser: str, home: Any) -> AsyncIterator[Stage]:
    """빈 페이지를 잰 뒤 같은 페이지에서 앱을 열고 로그인한다. 준비하는 동안에는 CPU를 늦추지 않는다."""
    async with webapp_server(home) as server:
        project_id, empty = await assign_head(server.env)
        await server.env.ok(await server.env.post(f"/topics/{empty}/archive"))  # 서랍의 최근 대화가 긴 주제로만 찬다
        topics = await server.fill(project_id, topics=12, messages=MESSAGES + 90)  # 200개를 펼친 뒤에도 읽어 올 글이 남는다
        async with open_page(browser, server.origin) as page:
            await page.slow_cpu(SLOW_CPU)
            blank = await measure(page, still)
            await page.slow_cpu(1)
            try:
                await page.goto(server.url)
                await page.type(css("login-username"), OWNER.username)
                await page.type(css("login-password"), OWNER.password)
                await page.tap(css("login-submit"))
                await page.gone(css("login-form"))
                await page.shows(css("stream-state", state="live"))
                yield Stage(server, page, blank, topics)
                await page.assert_clean()
            except BaseException:
                await page.shot("failed-smooth")
                raise


async def open_topic(stage: Stage, topic_id: str) -> None:
    """서랍에서 헤드 프로젝트로 들어가 고른다. 최근 대화에는 처음에 네 주제만 있다."""
    page = stage.page
    await page.tap(css("header-open"))
    await page.tap(css("project-item"))
    await page.shows(css("drawer-back"))
    await page.tap(css("topic-item", topic_id=topic_id))
    await page.gone(css("drawer"))
    last = stage.server.store.scalar("SELECT id FROM messages WHERE topic_id = ? ORDER BY seq DESC LIMIT 1", (topic_id,))
    await page.shows(css("message", message_id=last))


async def middle(page: Page, selector: str) -> Point:
    box = await page.box(selector)
    return box["x"] + box["width"] / 2, box["y"] + box["height"] / 2


# -- 손가락 --------------------------------------------------------------------------------------------------------
# page.tap과 page.swipe는 자리가 멈출 때까지 페이지에 되물어 배치를 다시 계산시킨다. 재는 동안에는 미리 읽어 둔 자리에 입력만 보낸다.
async def touch(page: Page, kind: str, *points: Point) -> None:
    await page.call("Input.dispatchTouchEvent", {"type": kind, "touchPoints": [{"x": x, "y": y} for x, y in points]})


async def press(page: Page, point: Point) -> None:
    await touch(page, "touchStart", point)
    await touch(page, "touchEnd")


async def drag(page: Page, start: Point, dx: float, dy: float, seconds: float = 0.16) -> None:
    """화면이 바빠도 손가락은 초당 60번 제 빠르기로 움직인다. 처리됐다는 답은 나중에 모아 받는다."""
    loop = asyncio.get_running_loop()
    await touch(page, "touchStart", start)
    began, steps, moves = loop.time(), round(seconds * FULL_RATE), []
    for step in range(1, steps + 1):
        await asyncio.sleep(began + seconds * step / steps - loop.time())
        moves.append(asyncio.create_task(touch(page, "touchMove", (start[0] + dx * step / steps, start[1] + dy * step / steps))))
    await asyncio.sleep(0)
    await asyncio.gather(*moves, touch(page, "touchEnd"))


async def repeat(until: float, seconds: float, steps: Any) -> None:
    """한 번에 `seconds`쯤 걸리는 동작을 시간이 남은 동안 차례로 한다."""
    loop = asyncio.get_running_loop()
    for step in steps:
        if loop.time() + seconds > until:
            return
        await step()


# -- 일곱 장면 -----------------------------------------------------------------------------------------------------
# 장면은 화면을 준비하고 (움직이는 함수, 일어났는지 보는 함수)를 돌려준다. 일어난 일은 페이지 안의 듣기가 `__seen`에 적어 두고
# 다 잰 뒤에 읽는다. 듣기는 바뀐 때만 불리고, 프레임을 늦추지 않게 배치를 새로 계산시키지 않는다.
SCROLLER = """(() => {
  let node = document.querySelector('[data-testid="message"]');
  while (node && !(node.scrollHeight > node.clientHeight && /auto|scroll/.test(getComputedStyle(node).overflowY))) node = node.parentElement;
  return node;
})()"""


async def scroll(stage: Stage) -> tuple[Act, Missing]:
    """메시지 200개를 펼쳐 놓고 위아래로 넘긴다. 위로 가다가 이전 글이 더 붙는 순간도 들어간다."""
    page = stage.page
    await open_topic(stage, stage.topics[-1])
    rows = f"document.querySelectorAll({MESSAGE!r}).length"

    async def spread() -> bool:
        await page.evaluate(f"{SCROLLER}.scrollTop = 0")
        return await page.evaluate(rows) >= MESSAGES

    await page.until(spread, f"글 {MESSAGES}개가 펼쳐짐", timeout=30)
    await page.evaluate(f"{SCROLLER}.scrollTop = 1200")
    await asyncio.sleep(MOVING)
    before = await page.evaluate(rows)
    await page.evaluate(f"""(() => {{
        const scroller = {SCROLLER};
        const from = scroller.scrollTop = 1200;
        const seen = window.__seen = {{ moves: 0, top: from, bottom: from, height: scroller.clientHeight }};
        requestAnimationFrame(() => requestAnimationFrame(() => scroller.addEventListener('scroll', () => {{
            const at = scroller.scrollTop; // 스크롤 알림은 배치를 마친 뒤에 와서 다시 계산시키지 않는다
            seen.moves += 1;
            if (at < seen.top) seen.top = at;
            if (at > seen.bottom) seen.bottom = at;
        }}, {{ passive: true }})));
    }})()""")
    x, y = await middle(page, "#chat")

    async def act(until: float) -> None:
        def move(dy: float) -> Callable[[], Awaitable[None]]:
            async def step() -> None:
                await drag(page, (x, y - dy / 2), 0, dy)
                await asyncio.sleep(0.25)
            return step
        await repeat(until, 0.45, itertools.cycle([move(240)] * 4 + [move(-240)] * 4))

    async def missing() -> list[str]:
        seen, found = await page.evaluate("window.__seen"), []
        if seen["moves"] < 30 or seen["bottom"] - seen["top"] < seen["height"]:
            found.append(f"scrollTop이 화면 하나만큼 움직이지 않았다 {seen}")
        if (count := await page.evaluate(rows)) <= before:
            found.append(f"이전 글이 붙지 않아 글이 {count}개 그대로다")
        return found

    return act, missing


async def sheets(stage: Stage) -> tuple[Act, Missing]:
    """열린 서랍에서 알림 창을 열고, 닫기 버튼과 끌어내리기로 번갈아 닫는다."""
    page = stage.page
    await page.tap(css("header-open"))
    await page.shows(css("drawer-notify"))
    await asyncio.sleep(MOVING)
    opener = await middle(page, css("drawer-notify"))
    await page.tap(css("drawer-notify"))
    await page.shows(css("sheet"))
    await asyncio.sleep(MOVING)
    close, grip = await middle(page, css("sheet-close")), await middle(page, css("sheet-grip"))
    await page.tap(css("sheet-close"))
    await page.gone(css("sheet"))
    await page.evaluate("""(() => {
        const seen = window.__seen = { opened: 0, closed: 0 };
        const up = new Set();
        const watch = new IntersectionObserver((entries) => {
            for (const { isIntersecting, target } of entries) {
                if (isIntersecting && !up.has(target)) { up.add(target); seen.opened += 1; }
                else if (!isIntersecting && up.delete(target)) seen.closed += 1;
            }
        }, { threshold: 0.5 });
        new MutationObserver((records) => {
            for (const { addedNodes } of records) for (const node of addedNodes) watch.observe(node.querySelector('[data-testid="sheet"]'));
        }).observe(document.getElementById('sheet'), { childList: true });
    })()""")

    async def act(until: float) -> None:
        def turn(shut: Callable[[], Awaitable[None]]) -> Callable[[], Awaitable[None]]:
            async def step() -> None:
                await press(page, opener)
                await asyncio.sleep(0.4)
                await shut()
                await asyncio.sleep(0.35)
            return step
        await repeat(until, 0.95, itertools.cycle([turn(lambda: press(page, close)), turn(lambda: drag(page, grip, 0, 200))]))

    async def missing() -> list[str]:
        seen = await page.evaluate("window.__seen")
        return [] if min(seen.values()) >= 3 else [f"창이 절반 넘게 보였다가 사라진 것이 3번이 안 된다 {seen}"]

    return act, missing


async def topics(stage: Stage) -> tuple[Act, Missing]:
    """서랍의 최근 대화에서 다른 주제로 옮긴다. 처음 여는 주제와 이미 본 주제, '더 보기'를 눌러야 나오는 주제가 섞여 있다."""
    page = stage.page
    first, *near, far = reversed(stage.topics[-5:])
    await open_topic(stage, first)
    opener = await middle(page, css("header-open"))
    await page.tap(css("header-open"))
    await page.shows(css("topic-item", topic_id=near[-1]))
    await asyncio.sleep(MOVING)
    items = [await middle(page, css("topic-item", topic_id=topic_id)) for topic_id in near]
    more = await middle(page, css("drawer-more"))
    await page.tap(css("drawer-more"))
    hidden = await middle(page, css("topic-item", topic_id=far))
    await press(page, (WIDTH - 20, more[1]))  # 서랍의 바깥
    await page.gone(css("drawer"))
    await page.evaluate("""(() => {
        const chat = document.getElementById('chat');
        const seen = window.__seen = [];
        const watch = new IntersectionObserver((entries) => {
            for (const { isIntersecting, target } of entries) if (isIntersecting) seen.push(target.dataset.messageId);
        });
        let last = null;
        new MutationObserver(() => {
            const row = [...chat.querySelectorAll('[data-testid="message"]')].at(-1);
            if (!row || row === last) return;
            if (last) watch.unobserve(last);
            last = row;
            watch.observe(row);
        }).observe(chat, { childList: true, subtree: true });
    })()""")

    async def act(until: float) -> None:
        def move(item: Point, *, is_far: bool = False) -> Callable[[], Awaitable[None]]:
            async def step() -> None:
                await press(page, opener)
                await asyncio.sleep(0.4)
                if is_far:
                    await press(page, more)
                    await asyncio.sleep(0.1)
                await press(page, item)
                await asyncio.sleep(0.5)
            return step
        await repeat(until, 0.95, [move(items[0]), move(items[1]), move(items[0]), move(hidden, is_far=True), move(items[2])])

    async def missing() -> list[str]:
        ids = await page.evaluate("window.__seen")
        rows = stage.server.store.all(f"SELECT DISTINCT topic_id FROM messages WHERE id IN ({', '.join('?' * len(ids))})", ids)
        return [] if len(rows) >= 3 else [f"마지막 글까지 보인 주제가 {len(rows)}개다"]

    return act, missing


async def drawer(stage: Stage) -> tuple[Act, Missing]:
    """긴 대화에서 손가락으로 서랍을 밀어 열고 닫는다. 서랍의 관제실 그림도 함께 움직인다."""
    page = stage.page
    await open_topic(stage, stage.topics[-1])
    _, y = await middle(page, "#chat")
    await page.evaluate(f"""(() => {{
        const panel = document.querySelector({css('drawer')!r});
        const seen = window.__seen = {{ opened: 0, closed: 0, followed: 0 }};
        let isUp = false;
        new IntersectionObserver((entries) => {{
            for (const {{ isIntersecting }} of entries) {{
                if (isIntersecting === isUp) continue;
                isUp = isIntersecting;
                seen[isUp ? 'opened' : 'closed'] += 1;
            }}
        }}, {{ threshold: 0.5 }}).observe(panel);
        new MutationObserver(() => {{ if (panel.style.transform) seen.followed += 1; }}).observe(panel, {{ attributeFilter: ['style'] }});
    }})()""")

    async def act(until: float) -> None:
        def turn(x: float, dx: float) -> Callable[[], Awaitable[None]]:
            async def step() -> None:
                await drag(page, (x, y), dx, 0, 0.2)
                await asyncio.sleep(0.4)  # 마저 움직이고, 닫힌 서랍을 비우는 것까지
            return step
        await repeat(until, 0.6, itertools.cycle([turn(60, 260), turn(300, -260)]))

    async def missing() -> list[str]:
        seen, found = await page.evaluate("window.__seen"), []
        if min(seen["opened"], seen["closed"]) < 3:
            found.append(f"서랍이 절반 넘게 보였다가 사라진 것이 3번이 안 된다 {seen}")
        if seen["followed"] < 30:
            found.append(f"서랍이 손가락을 따라 움직이지 않았다 {seen}")
        return found

    return act, missing


async def fold(stage: Stage) -> tuple[Act, Missing]:
    """긴 대화에서 위로 밀어 머리가 접히고, 맨 아래로 돌아와 펴진다."""
    page = stage.page
    await open_topic(stage, stage.topics[-1])
    x, y = await middle(page, "#chat")
    await page.evaluate("""(() => {
        const room = document.getElementById('room');
        const seen = window.__seen = { folded: 0, unfolded: 0, moved: 0 };
        new MutationObserver(() => { seen['reading' in room.dataset ? 'folded' : 'unfolded'] += 1; }).observe(room, { attributeFilter: ['data-reading'] });
        document.getElementById('office').addEventListener('transitionend', ({ propertyName }) => { if (propertyName === 'clip-path') seen.moved += 1; });
    })()""")

    async def act(until: float) -> None:
        def move(dy: float) -> Callable[[], Awaitable[None]]:
            async def step() -> None:
                await drag(page, (x, y - dy / 2), 0, dy)
                await asyncio.sleep(0.45)
            return step
        await repeat(until, 0.65, itertools.cycle([move(200), move(-300)]))

    async def missing() -> list[str]:
        seen, found = await page.evaluate("window.__seen"), []
        if min(seen["folded"], seen["unfolded"]) < 3:
            found.append(f"머리가 접혔다가 펴진 것이 3번이 안 된다 {seen}")
        if seen["moved"] < 6:
            found.append(f"머리의 그림이 움직여 접히고 펴진 것이 모두 6번이 안 된다 {seen}")
        return found

    return act, missing


async def answer(stage: Stage) -> tuple[Act, Missing]:
    """초당 30조각으로 오는 답을 그린다."""
    page, topic_id = stage.page, stage.topics[-1]
    await open_topic(stage, topic_id)
    await page.evaluate("""(() => {
        const chat = document.getElementById('chat');
        const seen = window.__seen = {}; // 마지막 글의 id → 달라진 글자 수들
        new MutationObserver(() => {
            const row = [...chat.querySelectorAll('[data-testid="message"]')].at(-1);
            const size = row?.querySelector('[data-testid="message-text"]')?.textContent.length;
            if (!size) return;
            const sizes = seen[row.dataset.messageId] ??= [];
            if (size !== sizes.at(-1)) sizes.push(size);
        }).observe(chat, { childList: true, characterData: true, subtree: true });
    })()""")
    written: list[str] = []

    async def act(_until: float) -> None:
        written.append(await stage.server.write_answer(topic_id, chunks=CHUNKS, per_second=CHUNKS_PER_SECOND))

    async def missing() -> list[str]:
        if not written:
            return ["답이 오지 않았다"]
        [message_id], found = written, []
        text = "".join(await page.texts(f"{css('message', message_id=message_id)} {MESSAGE_TEXT}"))
        if [int(number) for number in re.findall(r"(\d+)번째 조각", text)] != list(range(1, CHUNKS + 1)):
            found.append(f"글이 끝까지 늘어나지 않았다: …{text[-60:]!r}")
        sizes = (await page.evaluate("window.__seen")).get(message_id, [])
        if (grown := sum(after > before for before, after in itertools.pairwise(sizes))) < CHUNKS / 4:
            found.append(f"답이 써지는 모습이 아니다. 글이 {grown}번 늘었다")
        return found

    return act, missing


async def office(stage: Stage) -> tuple[Act, Missing]:
    """평소 모습의 관제실을 그대로 둔다."""
    page = stage.page
    index = f"document.querySelector({css('office')!r}).dataset.index"
    picture = f"document.querySelector({css('office-canvas')!r}).toDataURL()"
    await open_topic(stage, stage.topics[-1])

    async def playing() -> bool:
        return await page.evaluate(index) != "0"

    await page.until(playing, "관제실 재생이 시작됨", timeout=20)
    await page.evaluate(f"""(() => {{
        const seen = window.__seen = {{ cuts: 0, first: {index}, picture: {picture} }};
        new MutationObserver(() => {{ seen.cuts += 1; }}).observe(document.querySelector({css('office')!r}), {{ attributeFilter: ['data-index'] }});
    }})()""")

    async def missing() -> list[str]:
        found = []
        if (cuts := await page.evaluate("window.__seen.cuts")) < 10:
            found.append(f"index가 {cuts}번 바뀌었다")

        async def another_cut() -> bool:
            return await page.evaluate(f"{index} !== window.__seen.first")

        await page.until(another_cut, "관제실이 다른 컷으로 바뀜")
        if await page.evaluate(f"{picture} === window.__seen.picture"):
            found.append("canvas의 픽셀이 그대로다")
        return found

    return still, missing


SCENES = {"스크롤(메시지 200개)": scroll, "창 여닫기": sheets, "주제 전환": topics, "초당 30조각 답": answer, "관제실 재생": office,
          "서랍 밀어 여닫기": drawer, "머리 접힘과 펴짐": fold}


@pytest.mark.parametrize("name", SCENES, ids=[scene.__name__ for scene in SCENES.values()])
@async_test
async def test_scene_stays_smooth(name, browser, hermes_home, report):
    async with opened(browser, hermes_home) as stage:
        act, missing = await SCENES[name](stage)
        assert await missing(), "화면이 멈춰 있어도 장면이 일어난 것으로 본다"
        await stage.page.slow_cpu(SLOW_CPU)
        scene = await measure(stage.page, act)
        await stage.page.slow_cpu(1)
        report(name, stage.blank, scene)
        accept(verdict(stage.blank, scene, await missing()))


# -- 판정 자체 -----------------------------------------------------------------------------------------------------
@async_test
async def test_a_60ms_pause_is_caught(browser, report):
    async def pause(_until: float) -> None:
        await asyncio.sleep(1)
        await page.evaluate(f"(() => {{ const end = performance.now() + {PAUSE_MS}; while (performance.now() < end); }})()")

    async with open_page(browser, "http://127.0.0.1") as page:
        await page.slow_cpu(SLOW_CPU)
        blank, paused = await measure(page, still), await measure(page, pause)
    report(f"자체 시험: 빈 페이지에 {PAUSE_MS}ms 멈춤 한 번", blank, paused)
    accept(verdict(blank, blank, []))  # 멈춤을 넣지 않은 쪽이 통과해야 넣은 쪽의 실패가 그 멈춤 때문이다
    assert paused.frames.longest_ms >= PAUSE_MS
    assert any(text.startswith("장면: 50ms 넘는 멈춤") for text in verdict(blank, paused, []))


def sample(count: int = 300, *, longest: float = 17, over_34: int = 0, stalls: int = 0) -> Reading:
    return Reading(Frames(count=count, longest_ms=longest, over_34=over_34, stalls_50=stalls), SECONDS)


@pytest.mark.parametrize(("blank", "scene", "missing", "reasons"), [
    pytest.param(sample(), sample(), [], [], id="smooth"),
    pytest.param(sample(), sample(270, longest=40, over_34=5), [], [], id="at-the-limits"),
    pytest.param(sample(), sample(longest=51, over_34=1, stalls=1), [], ["장면: 50ms 넘는 멈춤 1회"], id="one-stall"),
    pytest.param(sample(), sample(longest=35, over_34=7), [], ["장면: 34ms 넘는 프레임 7/300개"], id="slow-frames"),
    pytest.param(sample(), sample(269), [], ["장면: 초당 53.8프레임"], id="few-frames"),
    pytest.param(sample(), sample(), ["글이 그대로다"], ["장면이 일어나지 않았다: 글이 그대로다"], id="nothing-happened"),
    pytest.param(sample(longest=51, over_34=1, stalls=1), sample(), [], ["측정 환경이"], id="blank-stalls"),
    pytest.param(sample(150), sample(150), [], ["측정 환경이"], id="blank-is-slow"),
])
def test_verdict(blank, scene, missing, reasons):
    found = verdict(blank, scene, missing)
    assert len(found) == len(reasons) and all(text.startswith(reason) for text, reason in zip(found, reasons))
