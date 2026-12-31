"""웹앱 수락 시험(수준 2): 실제 플러그인 라우터 + 가짜 직원 + 시험 전용 Chromium의 393×852 화면.

`HEJO_TEST_BROWSER`에 시험용 브라우저 실행 파일을 지정해야 돈다. 건너뛰면 해당 수락 기준은 미충족이다.
`HEJO_WEBAPP_SHOTS`에 폴더를 주면 화면 캡처를 남긴다.
"""

from __future__ import annotations

import asyncio
import json
import os
import time
from contextlib import asynccontextmanager
from pathlib import Path
from typing import Any, AsyncIterator

import httpx
import pytest

from fake_hermes import Approval, Complete, Delta, Gate, Question, Wait
from harness import async_test, send, wait_for
from hejo_app import runtime as rt_mod
from test_secure_input_browser import _executable
from webapp_cdp import HEIGHT, SAFE_AREA, WIDTH, Page, css, launch, open_page
from webapp_server import (
    HEAD, OTHER, OWNER, PROVIDER, SCRIPT_TEXT, User, WebappServer, World, assign_head, build_world, webapp_server,
)

API = "/api/plugins/hejo_app"
INPUT, SEND, STOP = css("composer-input"), css("composer-send"), css("composer-stop")
MESSAGE_TEXT = css("message-text")
LOGIN = css("login-form")
DRAWER = css("drawer")


@pytest.fixture(scope="module")
def browser(tmp_path_factory):
    """시험 파일 전체가 브라우저 하나를 함께 쓴다. 시험마다 새 컨텍스트라 쿠키와 저장소는 섞이지 않는다."""
    with launch(_executable(), tmp_path_factory.mktemp("browser")) as endpoint:
        yield endpoint


@asynccontextmanager
async def opened(browser: str, home: Any, name: str, *, login: bool = True, **options: Any
                 ) -> AsyncIterator[tuple[WebappServer, Page, World]]:
    async with webapp_server(home, **options) as server:
        world = await build_world(server.env)
        async with open_page(browser, server.origin) as page:
            try:
                await page.goto(server.url)
                if login:
                    await sign_in(page)
                    await page.shows(css("stream-state", state="live"))
                yield server, page, world
                await page.assert_clean()
            except BaseException:
                await page.shot(f"failed-{name}")
                raise


async def sign_in(page: Page, user: User = OWNER) -> None:
    await page.type(css("login-username"), user.username)
    await page.type(css("login-password"), user.password)
    await page.tap(css("login-submit"))
    await page.gone(LOGIN)


async def open_drawer(page: Page) -> None:
    """머리의 그림이나 제목을 누르면 나오는 왼쪽 서랍. 최근 대화와 프로젝트, 로그아웃이 여기에 있다."""
    await page.tap(css("header-open"))
    await page.shows(css("project-item"))


async def close_drawer(page: Page) -> None:
    """서랍 오른쪽에 남은 바깥을 누른다."""
    await page.shows(css("drawer-shade"))
    await page._touch("touchStart", WIDTH - 20, HEIGHT / 2)
    await page._touch("touchEnd")
    await page.gone(DRAWER)


async def pick_project(page: Page, project: str) -> None:
    """서랍 안에서 그 프로젝트의 주제 목록을 연다. 주제를 누르기 전에는 보던 대화가 그대로다."""
    await open_drawer(page)
    await page.tap(css("project-item"), project)
    await page.shows(css("drawer-back"))


async def open_topic(page: Page, topic_id: str, project: str = "랜딩 페이지") -> None:
    await pick_project(page, project)
    await page.tap(css("topic-item", topic_id=topic_id))
    await page.gone(DRAWER)
    await page.shows(INPUT)


async def open_account(page: Page) -> None:
    await open_drawer(page)
    await page.tap(css("drawer-account"))
    await page.shows(css("logout"))


async def quiet(server: WebappServer) -> None:
    """화면이 스스로 보내는 읽기(설정, 사용량, 직원 사진 등)가 끝날 때까지 기다린다.

    로그인을 만료시키기 직전에 부른다. 그러지 않으면 늦게 떠난 읽기의 401이 시험하려는 누름보다 먼저 로그인 창을 띄운다.
    """
    seen, since = -1, 0.0

    def still() -> bool:
        nonlocal seen, since
        now = asyncio.get_running_loop().time()
        reads = [r for r in server.requests if r.path.startswith("/api/") and r.path != API + "/events"]
        if len(reads) != seen or any(r.status is None for r in reads):
            seen, since = len(reads), now
        return now - since > 0.3

    await wait_for(still, 10)


async def write(page: Page, text: str) -> None:
    await page.type(INPUT, text)
    await page.tap(SEND)


def rows(server: WebappServer, sql: str, *params: Any) -> list[dict[str, Any]]:
    return [dict(row) for row in server.store.all(sql, params)]


def saved(server: WebappServer, topic_id: str) -> list[tuple[str, str]]:
    return [(r["id"], r["text"]) for r in rows(server, "SELECT id, text FROM messages WHERE topic_id = ? ORDER BY seq", topic_id)]


async def shown(page: Page) -> list[tuple[str, str]]:
    ids = await page.attrs(css("message"), "data-message-id")
    return list(zip(ids, await page.texts(f"{css('message')} {MESSAGE_TEXT}"), strict=True))


async def same_as_saved(server: WebappServer, page: Page, topic_id: str) -> None:
    async def check() -> bool:
        try:
            return await shown(page) == saved(server, topic_id)
        except ValueError:  # 두 번 읽는 사이 글이 늘었다
            return False

    try:
        await page.until(check, "화면과 DB의 글이 같음")
    except AssertionError:
        assert await shown(page) == saved(server, topic_id)
        raise


# -- 대역 서버 자체(브라우저 없이) ------------------------------------------------------------------------------------
@async_test
async def test_stand_in_gate_answers_like_hermes(tmp_path):
    async with webapp_server(tmp_path) as server, httpx.AsyncClient(base_url=server.origin) as client:
        page = await client.get("/dashboard-plugins/hejo_app/webapp/index.html")
        assert (page.status_code, page.headers["content-type"]) == (200, "text/html; charset=utf-8")
        assert "no-store" in page.headers["cache-control"]
        assert (await client.get("/api/status")).json()["auth_required"] is True

        refused = await client.get(API + "/projects")
        assert refused.status_code == 401
        assert refused.json() == {"error": "unauthenticated", "detail": "Unauthorized", "reason": "no_cookie", "login_url": "/login"}
        bounced = await client.get("/sessions?tab=1")
        assert (bounced.status_code, bounced.headers["location"]) == (302, "/login?next=%2Fsessions%3Ftab%3D1")

        form = {"provider": PROVIDER, "username": OWNER.username, "password": "pw_wrong_1", "next": "/"}
        wrong = await client.post("/auth/password-login", json=form)
        assert (wrong.status_code, wrong.json()) == (401, {"detail": "Invalid credentials"})
        accepted = await client.post("/auth/password-login", json={**form, "password": OWNER.password})
        assert (accepted.status_code, accepted.json()) == (200, {"ok": True, "next": "/"})
        for cookie in accepted.headers.get_list("set-cookie"):
            assert "HttpOnly" in cookie and "SameSite=Lax" in cookie
        assert (await client.get("/api/auth/me")).json()["user_id"] == "user_example_1"

        body = {"name": "새 프로젝트", "members": ["mira"]}
        for site in ("same-site", "cross-site"):
            for path in (API + "/projects", "/auth/logout"):
                assert (await client.post(path, json=body, headers={"Sec-Fetch-Site": site})).status_code == 403
        assert (await client.get(API + "/projects", headers={"Sec-Fetch-Site": "cross-site"})).json()["items"] == []
        assert (await client.post(API + "/projects", json=body, headers={"Sec-Fetch-Site": "same-origin"})).status_code == 201

        server.expire_sessions()
        expired = await client.get(API + "/projects")
        assert (expired.status_code, expired.json()["error"]) == (401, "session_expired")

        left = await client.post("/auth/logout")
        assert (left.status_code, left.headers["location"]) == (302, "/login")


@async_test
async def test_stand_in_assets_never_leave_the_dashboard_folder(tmp_path):
    async def get(path: str) -> int:
        reader, writer = await asyncio.open_connection("127.0.0.1", server.port)
        writer.write(f"GET {path} HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n".encode())
        status = int((await reader.readline()).split()[1])
        writer.close()
        return status

    async with webapp_server(tmp_path) as server:
        root = "/dashboard-plugins/hejo_app"
        assert await get(root + "/webapp/js/main.js") == 200
        assert await get(root + "/plugin_api.py") == 404
        assert await get(root + "/webapp/") == 404
        assert await get(root + "/../plugin.yaml") == 403
        assert await get(root + "/%2e%2e/tests/harness.py") == 403
        assert await get("/dashboard-plugins/other/index.html") == 404


# -- AC1 ----------------------------------------------------------------------------------------------------------
@async_test
async def test_login_read_send_live_answer_and_approve(browser, hermes_home):
    async with opened(browser, hermes_home, "full-flow", login=False) as (server, page, world):
        await page.shows(LOGIN)
        assert await page.evaluate("[innerWidth, innerHeight]") == [WIDTH, HEIGHT]
        await page.shot("01-login")
        await page.type(css("login-username"), OWNER.username)
        await page.type(css("login-password"), "pw_wrong_1")
        await page.tap(css("login-submit"))
        await page.shows(css("login-error"), "아이디나 비밀번호가 맞지 않아요.")
        assert await page.value(css("login-password")) == ""
        await page.type(css("login-password"), OWNER.password)
        await page.tap(css("login-submit"))
        await page.gone(LOGIN)

        await pick_project(page, "랜딩 페이지")
        await page.shows(css("topic-item", topic_id=world.topic_id), "주간 계획")
        await page.shot("02-topics")
        await close_drawer(page)
        await open_topic(page, world.topic_id)
        await page.shows(css("topic-title"), "주간 계획")
        await same_as_saved(server, page, world.topic_id)
        assert [text for _, text in await shown(page)] == ["이번 주 계획을 알려 줘", "이번 주 할 일을 정리했어요."]
        await page.shot("03-chat")

        middle, last = Gate(), Gate()
        server.fake.script("mira", Delta("먼저 확인할게요. "), Wait(middle), Approval(request_id="req_flow"),
                           Delta("허락을 받았어요. "), Wait(last), Delta("다 됐어요."), Complete())
        await write(page, "빌드 폴더를 지워 줘")
        await page.shows(MESSAGE_TEXT, "빌드 폴더를 지워 줘")
        await page.gone(css("outbox-item"))
        assert await page.value(INPUT) == ""
        await page.shows(MESSAGE_TEXT, "먼저 확인할게요.")  # 답이 끝나기 전에 보인다
        assert "허락을 받았어요." not in await page.evaluate("document.body.innerText")

        middle.open()
        await page.shows(css("approval-card"), "rm -rf ./build")
        await page.shot("04-approval")
        await page.tap(css("approval-allow_once"))
        await page.gone(css("approval-card"))
        await page.shows(MESSAGE_TEXT, "허락을 받았어요.")
        last.open()
        await page.shows(MESSAGE_TEXT, "먼저 확인할게요. 허락을 받았어요. 다 됐어요.")
        await same_as_saved(server, page, world.topic_id)
        assert [(c["request_id"], c["choice"]) for c in server.fake.calls_of("respond_approval")] == [("req_flow", "once")]
        assert server.count("POST", f"{API}/topics/{world.topic_id}/messages") == 1
        await page.shot("05-done")
        await page.color_scheme("light")
        await page.shot("06-done-light")


@async_test
async def test_logout_clears_the_screen_and_a_late_response_does_not_bring_it_back(browser, hermes_home):
    async with opened(browser, hermes_home, "logout", login=False) as (server, page, world):
        await send(server.env, world.other_topic_id, "늦게 도착할 글")
        await server.env.idle()
        # 첫 주제는 로그인하면 저절로 열리고 그 대화는 메모리에 남으므로 로그인하기 전에 붙잡는다.
        late = server.hold("GET", f"{API}/topics/{world.other_topic_id}/messages")
        await sign_in(page)
        await page.shows(css("stream-state", state="live"))
        await open_topic(page, world.topic_id)
        await page.shows(MESSAGE_TEXT, "이번 주 할 일을 정리했어요.")
        await page.type(INPUT, "쓰던 비밀 글")
        await open_topic(page, world.other_topic_id)
        await page.shows(css("topic-title"), "헤드라인 후보")
        await asyncio.wait_for(late.reached.wait(), 10)
        assert "늦게 도착할 글" not in await page.evaluate("document.body.innerText")

        await open_account(page)
        await page.tap(css("logout"))
        await page.shows(LOGIN)
        await wait_for(lambda: not server.sessions)
        late.release()
        await page.evaluate("fetch('/api/status').then((r) => r.json()).then(() => null)")

        assert await page.count(css("message")) == 0
        everything = await page.evaluate(
            "document.documentElement.textContent + [...document.querySelectorAll('input, textarea')].map((e) => e.value).join()")
        for text in ("늦게 도착할 글", "이번 주 할 일을 정리했어요.", "쓰던 비밀 글", "주간 계획", "헤드라인 후보", "랜딩 페이지"):
            assert text not in everything
        await wait_for(lambda: server.stream_count == 0)

        await sign_in(page)
        await open_topic(page, world.topic_id)
        await page.shows(MESSAGE_TEXT, "이번 주 할 일을 정리했어요.")
        assert await page.value(INPUT) == ""


@async_test
async def test_unconfirmed_logout_is_told_and_can_be_retried(browser, hermes_home):
    async with opened(browser, hermes_home, "logout-offline") as (server, page, world):
        await open_topic(page, world.topic_id)
        await page.shows(MESSAGE_TEXT, "이번 주 할 일을 정리했어요.")
        await open_account(page)
        server.go_offline()
        await page.tap(css("logout"))
        await page.shows(LOGIN)
        await page.shows(css("logout-retry"))
        assert await page.count(css("message")) == 0
        assert "서버에서 로그아웃됐는지 확인하지 못했어요" in await page.evaluate("document.body.innerText")
        assert len(server.sessions) == 1

        server.go_online()
        await page.tap(css("logout-retry"))
        await page.gone(css("logout-retry"))
        await wait_for(lambda: server.sessions == {})  # 화면을 먼저 비우고 요청은 그 뒤에 보낸다
        assert await page.count(css("logout-retry")) == 0


# -- AC2 ----------------------------------------------------------------------------------------------------------
async def assert_input_inside(page: Page, top: float, bottom: float) -> None:
    """답하는 중이고 쓴 글이 없으면 보내기 자리에 정지 버튼이 온다(design 4절). 보이는 버튼을 모두 잰다."""
    async def check() -> bool:
        await page.shows(f"{SEND}, {STOP}")
        shown_ones = [INPUT, *[button for button in (SEND, STOP) if await page.count(button)]]
        boxes = [await page.box(selector) for selector in shown_ones]
        return len(boxes) > 1 and all(top <= box["top"] and box["bottom"] <= bottom for box in boxes)

    await page.until(check, f"입력칸과 보내기가 {top}~{bottom} 안에 있음")


HEAD_BOTTOM, LOW_HEAD_BOTTOM = SAFE_AREA["top"] + 68, SAFE_AREA["top"] + 52  # base.css의 --head. 높이가 520px 이하면 낮아진다


async def assert_head(page: Page, height: float, top: float = 0) -> None:
    """머리가 보이는 화면의 맨 위부터 `height`까지다. 서랍을 여는 단추와 제목, ⋯는 늘 보이고 상태 막대에 가리지 않는다."""
    async def check() -> bool:
        opener = await page.box(css("header-open"))
        parts = [await page.box(css(name)) for name in ("topic-title", "chathead-menu")]
        return (opener["top"], opener["bottom"]) == pytest.approx((top, top + height), abs=0.5) and all(
            box["top"] >= top + SAFE_AREA["top"] and box["bottom"] <= top + height for box in parts)

    await page.until(check, f"머리가 {top}부터 {height}만큼")


@async_test
async def test_input_stays_visible_with_keyboard_notch_and_home_bar(browser, hermes_home):
    async with opened(browser, hermes_home, "viewport") as (server, page, world):
        for number in range(12):
            await send(server.env, world.topic_id, f"긴 대화 {number}")
        await server.env.idle()
        await page.tap(css("banner-close"))
        await open_topic(page, world.topic_id)
        await page.shows(MESSAGE_TEXT, "긴 대화 11")
        await assert_head(page, HEAD_BOTTOM)
        await assert_input_inside(page, SAFE_AREA["top"], HEIGHT - SAFE_AREA["bottom"])

        # 아이폰: 키보드가 열리면 배치 높이는 그대로이고 보이는 영역만 줄거나 밀린다.
        await page.tap(INPUT)
        for height, offset in ((480, 0), (480, 200)):
            await page.evaluate(f"""(() => {{
                const define = (name, value) => Object.defineProperty(visualViewport, name, {{configurable: true, get: () => value}});
                define('height', {height});
                define('offsetTop', {offset});
                visualViewport.dispatchEvent(new Event('resize'));
            }})()""")
            await assert_input_inside(page, offset, offset + height)
            await assert_head(page, HEAD_BOTTOM, offset)
        await page.evaluate("(() => { delete visualViewport.height; delete visualViewport.offsetTop; visualViewport.dispatchEvent(new Event('resize')); })()")
        await assert_input_inside(page, SAFE_AREA["top"], HEIGHT - SAFE_AREA["bottom"])
        await assert_head(page, HEAD_BOTTOM)

        # 배치 높이까지 줄어드는 브라우저
        await page.resize(480)
        await assert_input_inside(page, SAFE_AREA["top"], 480)
        await page.shot("07-short-screen")
        await assert_head(page, LOW_HEAD_BOTTOM)  # 낮아도 주제를 바꾸는 길은 남는다
        server.fake.script("mira", Approval(request_id="req_short", command="\n".join(f"echo {n}" for n in range(60))), Complete())
        await write(page, "긴 명령을 실행해 줘")
        await page.shows(css("approval-card"))
        await assert_input_inside(page, SAFE_AREA["top"], 480)  # 긴 카드가 입력칸을 밀어내지 않는다
        assert await page.evaluate("[scrollX, scrollY, document.documentElement.scrollWidth]") == [0, 0, WIDTH]
        await assert_head(page, LOW_HEAD_BOTTOM)
        await page.shot("07-short-screen-card")
        await page.tap(css("approval-deny"))
        await page.gone(css("approval-card"))
        await assert_head(page, LOW_HEAD_BOTTOM)


# -- AC3 ----------------------------------------------------------------------------------------------------------
@async_test
async def test_messages_and_pieces_missed_while_offline_come_back_once(browser, hermes_home):
    async with opened(browser, hermes_home, "offline") as (server, page, world):
        await open_topic(page, world.topic_id)
        first, second, third = Gate(), Gate(), Gate()
        server.fake.script("mira", Delta("하나 "), Wait(first), Delta("둘 "), Wait(second), Delta("셋 "), Wait(third), Delta("넷"), Complete())
        await write(page, "천천히 세어 줘")
        await page.shows(MESSAGE_TEXT, "하나")

        server.go_offline()
        await page.gone(css("stream-state", state="live"))
        first.open()
        await send(server.env, world.topic_id, "다른 기기에서 보낸 글", ["atlas"])
        await wait_for(lambda: any(text == "atlas의 답: 다른 기기에서 보낸 글" for _, text in saved(server, world.topic_id)))
        assert "다른 기기에서 보낸 글" not in await page.evaluate("document.body.innerText")
        server.go_online()

        await page.shows(css("stream-state", state="live"), timeout=20)
        await page.shows(MESSAGE_TEXT, "하나 둘")  # 끊긴 동안의 조각은 재생되지 않지만 진행 중인 답에 보인다
        second.open()
        await page.shows(MESSAGE_TEXT, "하나 둘 셋")
        third.open()
        await page.shows(MESSAGE_TEXT, "하나 둘 셋 넷")
        await server.env.idle()
        await same_as_saved(server, page, world.topic_id)
        assert [text for _, text in saved(server, world.topic_id)][2:] == [
            "천천히 세어 줘", "하나 둘 셋 넷", "다른 기기에서 보낸 글", "atlas의 답: 다른 기기에서 보낸 글"]


@async_test
async def test_returning_after_a_silent_stream_catches_up(browser, hermes_home):
    """화면 잠금: 연결은 살아 있는 것처럼 보이지만 바이트가 오지 않는다. 1분 뒤 돌아온 것처럼 시계를 옮긴다."""
    async with opened(browser, hermes_home, "lock") as (server, page, world):
        await open_topic(page, world.topic_id)
        await page.shows(MESSAGE_TEXT, "이번 주 할 일을 정리했어요.")
        server.stall_streams()
        await send(server.env, world.topic_id, "잠든 사이 온 글")
        await server.env.idle()
        assert "잠든 사이 온 글" not in await page.evaluate("document.body.innerText")

        await page.evaluate("""(() => {
            const real = Date.now;
            Date.now = () => real.call(Date) + 60000;
            window.dispatchEvent(new Event('pageshow'));
        })()""")
        await page.shows(MESSAGE_TEXT, "mira의 답: 잠든 사이 온 글")
        await same_as_saved(server, page, world.topic_id)
        assert server.stream_count == 1


@async_test
async def test_position_older_than_the_kept_events_reloads_the_page(browser, hermes_home):
    async with opened(browser, hermes_home, "expired-cursor", retention=5) as (server, page, world):
        await open_topic(page, world.topic_id)
        await send(server.env, world.topic_id, "끊기기 전 글")  # 이벤트를 받아야 이어받을 위치가 생긴다
        await page.shows(MESSAGE_TEXT, "mira의 답: 끊기기 전 글")
        server.go_offline()
        await page.gone(css("stream-state", state="live"))
        for number in range(4):
            await send(server.env, world.topic_id, f"밀린 글 {number}")
        await server.env.idle()
        server.go_online()
        # 대기 글은 한 번에 답할 수도 있다. 마지막 글이 별도 답의 첫머리라는 가정 없이 복구를 검사한다.
        await page.shows(MESSAGE_TEXT, "밀린 글 3", timeout=20)
        sent = [call["text"] for call in server.fake.calls_of("run_turn") if call["text"].startswith("밀린 글")]
        assert "\n\n".join(sent) == "\n\n".join(f"밀린 글 {i}" for i in range(4))
        assert 410 in [r.status for r in server.requests if r.path == API + "/events"]
        await same_as_saved(server, page, world.topic_id)
        await page.shows(css("stream-state", state="live"))
        await send(server.env, world.topic_id, "다시 이어진 글")
        await page.shows(MESSAGE_TEXT, "mira의 답: 다시 이어진 글")


# -- AC4 ----------------------------------------------------------------------------------------------------------
async def assert_sent_once(server: WebappServer, page: Page, topic_id: str, text: str) -> None:
    await page.gone(css("outbox-item"))
    await page.shows(MESSAGE_TEXT, text)
    await server.env.idle()
    stored = rows(server, "SELECT id FROM messages WHERE topic_id = ? AND author_kind = 'user' AND text = ?", topic_id, text)
    assert len(stored) == 1
    assert len(rows(server, "SELECT id FROM deliveries WHERE message_id = ?", stored[0]["id"])) == 1
    assert [c["text"] for c in server.fake.calls_of("run_turn")].count(text) == 1
    await same_as_saved(server, page, topic_id)
    assert [shown_text for _, shown_text in await shown(page)].count(text) == 1


@async_test
async def test_manual_retries_after_lost_responses_send_once(browser, hermes_home):
    async with opened(browser, hermes_home, "retry") as (server, page, world):
        await open_topic(page, world.topic_id)
        posts = f"{API}/topics/{world.topic_id}/messages"
        server.fake.script("mira", Complete(text="한 번만 받았어요."))
        server.drop_sends = 2
        await write(page, "꼭 한 번만 가야 하는 글")
        await page.shows(MESSAGE_TEXT, "꼭 한 번만 가야 하는 글")
        await page.shows(css("outbox-item"), "전달 확인 중")
        assert (await page.evaluate("document.body.innerText")).count("꼭 한 번만 가야 하는 글") == 1
        await page.shot("08-delivery-check")
        await page.tap(css("outbox-retry"))
        await wait_for(lambda: server.count("POST", posts) == 2)
        await page.tap(css("outbox-retry"))
        await assert_sent_once(server, page, world.topic_id, "꼭 한 번만 가야 하는 글")
        assert server.count("POST", posts) == 3


@async_test
async def test_automatic_retry_after_reconnect_sends_once(browser, hermes_home):
    async with opened(browser, hermes_home, "auto-retry") as (server, page, world):
        await open_topic(page, world.topic_id)
        posts = f"{API}/topics/{world.topic_id}/messages"
        server.fake.script("mira", Complete(text="한 번만 받았어요."))
        server.drop_sends = 1
        await write(page, "연결이 끊긴 글")
        await page.shows(css("outbox-retry"))
        server.cut_streams()
        await assert_sent_once(server, page, world.topic_id, "연결이 끊긴 글")
        assert server.count("POST", posts) == 2


# -- AC5 ----------------------------------------------------------------------------------------------------------
@async_test
async def test_expired_session_keeps_the_draft_for_the_same_user(browser, hermes_home):
    async with opened(browser, hermes_home, "expired") as (server, page, world):
        await open_topic(page, world.topic_id)
        await page.type(INPUT, "아직 보내지 않은 글")
        server.expire_sessions()
        server.cut_streams()
        await page.shows(LOGIN)
        assert "로그인이 만료됐어요" in await page.evaluate("document.body.innerText")
        assert await page.value(INPUT) == "아직 보내지 않은 글"
        await page.shot("09-expired")

        await sign_in(page)
        await page.shows(css("stream-state", state="live"))
        await page.shows(MESSAGE_TEXT, "이번 주 할 일을 정리했어요.")
        assert await page.value(INPUT) == "아직 보내지 않은 글"
        await page.tap(SEND)
        await assert_sent_once(server, page, world.topic_id, "아직 보내지 않은 글")


@async_test
async def test_message_refused_by_an_expired_session_goes_once_after_login(browser, hermes_home):
    async with opened(browser, hermes_home, "expired-send") as (server, page, world):
        await open_topic(page, world.topic_id)
        await quiet(server)
        server.expire_sessions()
        await write(page, "만료된 줄 모르고 보낸 글")
        await page.shows(LOGIN)
        assert rows(server, "SELECT id FROM messages WHERE text = '만료된 줄 모르고 보낸 글'") == []
        await sign_in(page)
        await assert_sent_once(server, page, world.topic_id, "만료된 줄 모르고 보낸 글")


@async_test
async def test_another_user_never_sees_or_sends_the_previous_drafts(browser, hermes_home):
    async with opened(browser, hermes_home, "other-user") as (server, page, world):
        await open_topic(page, world.topic_id)
        await page.type(INPUT, "앞 사람이 쓰던 글")
        await open_topic(page, world.other_topic_id)
        await quiet(server)
        server.expire_sessions()
        await write(page, "앞 사람이 보내려던 글")
        await page.shows(LOGIN)

        await sign_in(page, OTHER)
        await page.shows(css("stream-state", state="live"))
        for topic_id in (world.other_topic_id, world.topic_id):
            await open_topic(page, topic_id)
            await page.shows(css("stream-state", state="live"))
            assert await page.value(INPUT) == ""
            assert await page.count(css("outbox-item")) == 0
        assert "앞 사람" not in await page.evaluate("document.documentElement.textContent")
        assert rows(server, "SELECT id FROM messages WHERE text LIKE '앞 사람%'") == []


# -- AC6 ----------------------------------------------------------------------------------------------------------
async def assert_nothing_runs(page: Page) -> None:
    """본문이 실행되거나 그려지거나 다른 곳을 부르는 요소가 되지 않았다.

    SVG는 `#icons` 템플릿의 같은 이름과 완전히 같은 아이콘만 통과한다. 믿을 수 없는 글이 들어가는 자리에는 아이콘도 없어야 한다.
    """
    found = await page.evaluate("""(() => {
        const app = document.getElementById('app');
        const all = [app, ...app.querySelectorAll('*')];
        const icons = document.getElementById('icons').content;
        const untrusted = '[data-testid="message-text"], [data-testid="approval-card"], [data-testid="artifact-body"]';
        const isIcon = (el) => {
            const source = el.dataset.icon && icons.querySelector(`[data-icon="${CSS.escape(el.dataset.icon)}"]`);
            if (!source || el.closest(untrusted)) return false;
            const copy = el.cloneNode(true);
            copy.removeAttribute('aria-hidden');  // 아이콘을 꺼낼 때 붙는 유일한 속성
            return copy.isEqualNode(source);
        };
        return {
            pwned: typeof window.__pwned,
            tags: all.filter((el) => el.matches('script, img, svg, iframe, object, embed, style') && !isIcon(el)).map((el) => el.outerHTML),
            handlers: all.flatMap((el) => el.getAttributeNames().filter((name) => name.startsWith('on') || name === 'srcdoc')),
            links: [...app.querySelectorAll('[href], [src]')].map((el) => el.outerHTML),
        };
    })()""")
    assert found == {"pwned": "undefined", "tags": [], "handlers": [], "links": []}


@async_test
async def test_script_text_is_shown_as_text_and_never_runs(browser, hermes_home):
    async with opened(browser, hermes_home, "script") as (server, page, world):
        title = "<img src=x onerror=\"window.__pwned = 5\">"
        topic = await server.env.ok(await server.env.post(f"/projects/{world.project_id}/topics", {"title": title}), 201)
        server.fake.script("mira", Delta(SCRIPT_TEXT[:40]), Approval(request_id="req_script", command=SCRIPT_TEXT, description=title),
                           Delta(SCRIPT_TEXT[40:]), Complete())
        await open_topic(page, topic["id"])
        await write(page, SCRIPT_TEXT)
        await page.shows(css("approval-card"), "<script>window.__pwned = 1</script>")
        await assert_nothing_runs(page)
        await page.tap(css("approval-allow_once"))
        await server.env.idle()

        async def both() -> bool:
            texts = await page.texts(MESSAGE_TEXT)
            return len(texts) == 2 and all("<script>window.__pwned = 1</script>" in t and "<svg onload=" in t for t in texts)

        await page.until(both, "사용자와 직원의 글이 글자 그대로 보임")
        await page.shows(css("topic-title"), title)
        await page.shot("10-script")
        await assert_nothing_runs(page)


# -- 결과물(계약 1.11절·6절 **아티팩트**) ------------------------------------------------------------------------------
CHIP, VIEW, BODY = css("artifact-chip"), css("artifact-view"), css("artifact-body")
TRIP = ("일정을 정리했어요.\n\n````hejo-artifact id=\"trip\" type=\"document\" title=\"여행 일정\"\n# 1일 차\n\n- **해변** 산책\n\n"
        "```bash\nls\n```\n````\n\n더 필요하면 말해 주세요.")


def fence(slug: str, kind: str, title: str, content: str = "", extra: str = "") -> str:
    return f'````hejo-artifact id="{slug}" type="{kind}" title="{title}"{extra}\n{content}\n````\n'


async def answer(server: WebappServer, page: Page, text: str, ask: str = "정리해 줘") -> None:
    """직원이 `text`로 답을 끝낸다. 결과물은 실제 플러그인이 저장한다."""
    def received() -> list[int | None]:
        return [r.status for r in server.requests if r.method == "POST" and r.path.endswith("/messages")]
    server.fake.script("mira", Complete(text=text))
    before = len(received())
    await write(page, ask)
    await wait_for(lambda: all(received()[before:]) and len(received()) > before, 10)  # 글을 받기 전에는 할 일이 없어 idle이 바로 끝난다
    await server.env.idle()


async def open_chip(page: Page, title: str, content: str) -> None:
    await page.tap(CHIP, title)
    await page.shows(BODY, content)


async def close_view(page: Page) -> None:
    await page.tap(css("artifact-close"))
    await page.gone(VIEW)


@async_test
async def test_artifact_becomes_a_chip_and_opens_that_version(browser, hermes_home):
    async with opened(browser, hermes_home, "artifact") as (server, page, world):
        await open_topic(page, world.topic_id)
        gate = Gate()
        head, tail = TRIP.split("- **해변**")
        server.fake.script("mira", Delta(head), Wait(gate), Delta("- **해변**" + tail), Complete())
        await write(page, "일정을 짜 줘")
        await page.shows(css("artifact-chip", state="making"), "여행 일정\n만드는 중")
        assert "1일 차" not in await page.evaluate("document.body.textContent")
        await page.shot("15-artifact-making")
        making = await page.box(CHIP)
        gate.open()

        await page.shows(css("artifact-chip", state="saved"), "여행 일정\n문서")
        assert await page.texts(MESSAGE_TEXT) == [
            "이번 주 계획을 알려 줘", "이번 주 할 일을 정리했어요.", "일정을 짜 줘", "일정을 정리했어요.\n\n여행 일정\n문서\n\n더 필요하면 말해 주세요."]
        assert await page.attrs(CHIP, "aria-label") == ["여행 일정, 문서, 열기"]
        box = await page.box(CHIP)
        assert box["height"] == pytest.approx(making["height"], abs=0.1) and box["height"] >= 44  # 놓인 자리에 따라 소수점 아래가 조금 다르다
        assert await page.evaluate("document.querySelector('.chat-live').textContent") == "Mira: 일정을 정리했어요.\n여행 일정, 문서\n더 필요하면 말해 주세요."
        await answer(server, page, TRIP.replace("1일 차", "고친 1일 차"), "조금 고쳐 줘")
        await page.shows(CHIP, "문서, 2판")
        assert [text for _, text in saved(server, world.topic_id)][-1] == TRIP.replace("1일 차", "고친 1일 차")
        await page.type(INPUT, "쓰던 글")

        # 앞의 칩은 앞 판을 연다. 문서는 서식으로 보인다.
        await open_chip(page, "여행 일정\n문서", "1일 차")
        assert "고친" not in (await page.texts(BODY))[0]
        assert await page.evaluate("[...document.querySelectorAll('.artifact-paper h3, .artifact-paper strong, .artifact-paper pre')].map((el) => el.textContent)") == [
            "1일 차", "해변", "ls"]
        await page.shot("16-artifact-document")
        assert await page.evaluate("['header', 'chat', 'approvals', 'composer'].every((id) => document.getElementById(id).closest('[inert]') !== null)")
        assert (await page.box(css("artifact-close")))["top"] >= SAFE_AREA["top"]
        await close_view(page)
        assert await page.evaluate("document.activeElement.getAttribute('aria-label')") == "여행 일정, 문서, 열기"
        assert await page.value(INPUT) == "쓰던 글"

        await page.tap(CHIP, "2판")
        await page.shows(BODY, "고친 1일 차")
        await page.shows(VIEW, "문서, 2판")
        for kind in ("keyDown", "keyUp"):
            await page.call("Input.dispatchKeyEvent", {"type": kind, "key": "Escape", "code": "Escape", "windowsVirtualKeyCode": 27})
        await page.gone(VIEW)
        await page.color_scheme("light")
        await page.shot("17-artifact-chips-light")
        await open_chip(page, "2판", "고친 1일 차")
        await page.shot("18-artifact-document-light")


@async_test
async def test_every_kind_of_artifact_is_shown_without_running_it(browser, hermes_home, tmp_path):
    async with opened(browser, hermes_home, "artifact-kinds") as (server, page, world):
        folder = Path(server.store.scalar("SELECT workspace_path FROM projects WHERE id = ?", (world.project_id,)))
        folder.mkdir(parents=True, exist_ok=True)
        data = "\ufeff이름,값\r\n가,1\r\n".encode()
        (folder / "report.csv").write_bytes(data)
        (folder / "photo.png").write_bytes(b"\x89PNG\r\n\x1a\n" + bytes(2000))
        for name in ("report.csv", "photo.png"):  # 직원이 답하는 동안 만든 파일이어야 받는다. 답이 시작되기까지 걸린 시간에 기대지 않는다
            os.utime(folder / name, (time.time() + 60,) * 2)
        web = f"<!doctype html><title>계산기</title>{SCRIPT_TEXT}"
        svg = "<svg onload=\"window.__pwned = 6\"><script>window.__pwned = 7</script></svg>"
        await open_topic(page, world.topic_id)
        await answer(server, page, "모두 만들었어요.\n" + fence("table", "table", "요금표", '항목,"값, 원"\n"두\n줄",1000\n짧음')
                     + fence("page", "web", "요금 화면", web) + f"```html\n{web}\n```\n```svg\n{svg}\n```\n```html\n<div>조각</div>\n```\n"
                     + fence("csv", "file", "보고서", extra=' path="report.csv"') + fence("photo", "file", "사진", extra=' path="photo.png"')
                     + fence("gone", "file", "없는 파일", extra=' path="none.pdf"'))
        await page.shows(css("artifact-chip", state="missing"), "없는 파일\n파일을 가져오지 못했어요")
        assert await page.texts(CHIP) == [
            "요금표\n표", "요금 화면\n웹페이지", "계산기\n웹페이지", "그림\n그림", "보고서\n파일", "사진\n파일", "없는 파일\n파일을 가져오지 못했어요"]
        assert (await page.texts(f"{MESSAGE_TEXT} pre"))[-1] == "<div>조각</div>"
        await page.shot("19-artifact-kinds")

        # 맨 아래를 볼 때 첫 결과물은 머리 뒤에 있다. 조금 올리면 드러난다.
        await page.evaluate("""(() => {
            const chat = document.querySelector('.chat-scroll');
            chat.addEventListener('scrollend', () => chat.dataset.stopped = 'yes', {once: true});
        })()""")
        await page.swipe("#chat", 0, 200)
        await page.until(lambda: page.evaluate("document.querySelector('.chat-scroll').dataset.stopped === 'yes'"), "대화 스크롤 멈춤")
        await open_chip(page, "요금표", "항목")
        assert await page.evaluate("[...document.querySelectorAll('.artifact-paper tr')].map((row) => [...row.cells].map((cell) => [cell.tagName, cell.textContent]))") == [
            [["TH", "항목"], ["TH", "값, 원"]], [["TD", "두\n줄"], ["TD", "1000"]], [["TD", "짧음"], ["TD", ""]]]
        await page.shot("20-artifact-table")
        await close_view(page)

        for title, content in (("요금 화면", web), ("계산기", web), ("그림", svg)):
            await page.tap(CHIP, title)
            await page.shows(css("artifact-note"), "맥 앱에서 열면 화면으로 볼 수 있어요")
            await assert_nothing_runs(page)
            assert await page.evaluate("document.querySelector('.artifact-body pre').textContent") == content
            await page.shot(f"21-artifact-{'web' if content is web else 'image'}")
            await close_view(page)

        await open_chip(page, "사진", "사진을 열 수 없어요")
        await page.shows(BODY, "PNG 파일, 2KB")
        assert await page.count(css("photo-retry")) == 0
        await close_view(page)
        await open_chip(page, "보고서", "report.csv")
        assert await page.evaluate("[...document.querySelectorAll('.artifact-paper td')].map((cell) => cell.textContent)") == ["이름", "값", "가", "1"]
        await page.shot("22-artifact-file")

        # 서버가 말한 형식과 상관없이 저장만 한다.
        await page.evaluate("""(() => {
            const make = URL.createObjectURL;
            URL.createObjectURL = (blob) => { window.__type = blob.type; return make.call(URL, blob); };
        })()""")
        await page.call("Page.setDownloadBehavior", {"behavior": "allow", "downloadPath": str(tmp_path / "saved")})
        await page.tap(css("artifact-save"))
        await wait_for(lambda: (tmp_path / "saved" / "report.csv").is_file() and (tmp_path / "saved" / "report.csv").read_bytes() == data)
        assert await page.evaluate("window.__type") == "application/octet-stream"
        await page.shows(css("artifact-save"), "원본 저장")

        server.go_offline()
        await page.tap(css("artifact-save"))
        await page.shows(css("artifact-save-error"), "서버에 연결하지 못했어요")
        await page.shows(BODY, "report.csv")
        server.go_online()
        await assert_nothing_runs(page)


@async_test
async def test_artifact_failures_can_be_retried_and_late_answers_are_dropped(browser, hermes_home):
    async with opened(browser, hermes_home, "artifact-retry") as (server, page, world):
        await open_topic(page, world.topic_id)
        await answer(server, page, fence("a", "document", "첫째", "첫째 내용") + fence("b", "document", "둘째", "둘째 내용"))
        first, second = [row["id"] for row in rows(server, "SELECT id FROM artifacts ORDER BY seq")]
        server.store.run("UPDATE artifacts SET version = 0 WHERE id = ?", (first,))  # 1판이 없는 아티팩트
        await page.tap(CHIP, "첫째")
        await page.shows(BODY, "결과물을 열지 못했어요")
        await page.shows(BODY, "대상을 찾지 못했어요. 지워졌을 수 있어요.")
        assert [r.status for r in server.requests if r.path == f"{API}/artifacts/{first}/versions/1"] == [404]
        await page.shot("23-artifact-failed")
        server.store.run("UPDATE artifacts SET version = 1 WHERE id = ?", (first,))
        await page.tap(css("artifact-retry"))
        await page.shows(BODY, "첫째 내용")
        await close_view(page)

        path = f"{API}/artifacts/{first}/versions/1"
        late = server.hold("GET", path)
        await page.tap(CHIP, "첫째")
        await asyncio.wait_for(late.reached.wait(), 10)
        await page.shows(BODY, "여는 중이에요")
        await close_view(page)
        await open_chip(page, "둘째", "둘째 내용")
        late.release()
        await wait_for(lambda: all(r.status for r in server.requests if r.path == path))
        # 늦은 응답이 도착하고 화면이 다시 그려질 만큼 기다린다.
        await page.evaluate("""fetch('/api/status').then((r) => r.json())
            .then(() => new Promise((done) => requestAnimationFrame(() => requestAnimationFrame(() => done(null)))))""")
        assert await page.texts(BODY) == ["둘째 내용"]
        await close_view(page)
        assert await page.count(VIEW) == 0


@async_test
async def test_artifact_view_survives_only_the_same_user(browser, hermes_home):
    async with opened(browser, hermes_home, "artifact-user") as (server, page, world):
        await open_topic(page, world.topic_id)
        await answer(server, page, fence("a", "document", "비밀 계획", "아무도 모르는 내용") + fence("b", "document", "둘째 계획", "둘째 내용"))
        await open_chip(page, "비밀 계획", "아무도 모르는 내용")
        server.expire_sessions()
        server.cut_streams()
        await page.shows(LOGIN)
        await sign_in(page)
        await page.shows(BODY, "아무도 모르는 내용")
        await close_view(page)

        # 만료된 채로 열면 로그인한 뒤 이어서 읽는다.
        await quiet(server)
        server.expire_sessions()
        await page.tap(CHIP, "둘째 계획")
        await page.shows(LOGIN)
        await sign_in(page)
        await page.shows(BODY, "둘째 내용")

        server.expire_sessions()
        server.cut_streams()
        await page.shows(LOGIN)
        await sign_in(page, OTHER)
        await page.shows(css("stream-state", state="live"))
        for text in ("비밀 계획", "둘째 계획", "둘째 내용"):
            assert text not in await page.evaluate("document.documentElement.textContent")

        await open_topic(page, world.topic_id)
        await open_chip(page, "비밀 계획", "아무도 모르는 내용")
        await close_view(page)
        assert "아무도 모르는 내용" not in await page.evaluate("document.documentElement.textContent")
        await open_account(page)
        await page.tap(css("logout"))
        await page.shows(LOGIN)
        assert "계획" not in await page.evaluate("document.documentElement.textContent")


@async_test
async def test_long_answers_and_big_artifacts_stay_light(browser, hermes_home):
    async with opened(browser, hermes_home, "artifact-big") as (server, page, world):
        await open_topic(page, world.topic_id)
        big = "**긴 문서** " + "가나다라 " * 6000
        await answer(server, page, "**굵게**\n" + fence("big", "document", "긴 문서", big))
        await page.shows(CHIP, "긴 문서")
        assert await page.evaluate("document.querySelector('[data-state=saved]').parentElement.querySelector('strong').textContent") == "굵게"
        await open_chip(page, "긴 문서", "가나다라")
        assert await page.evaluate("document.querySelector('.artifact-paper strong').textContent") == "긴 문서"
        await close_view(page)

        # 결과물을 뺀 글이 길면 나뉜 조각도 모두 서식 없이 그린다.
        half = "**글** " * 2500
        await answer(server, page, half + "\n" + fence("mid", "document", "가운데", "안") + half, "길게 써 줘")
        await page.shows(CHIP, "가운데")
        assert await page.evaluate("[...document.querySelectorAll('[data-testid=message-text]')].at(-1).querySelectorAll('strong, .md-plain').length") == 2

        wide = "\n".join([",".join(["칸"] * 3000)] + ["1"] * 20000)
        await answer(server, page, fence("wide", "table", "큰 표", wide) + fence("line", "web", "긴 줄", "<html>" + "a" * 99000), "크게 써 줘")
        await page.shows(CHIP, "큰 표")
        await open_chip(page, "큰 표", "표가 커서 앞부분만 보여요")
        assert await page.evaluate("[document.querySelectorAll('.artifact-paper tr').length, document.querySelectorAll('.artifact-paper th').length]") == [100, 200]
        await close_view(page)
        await open_chip(page, "긴 줄", "aaaa")
        assert await page.evaluate("document.documentElement.scrollWidth") == WIDTH


# -- AC9·AC10 -----------------------------------------------------------------------------------------------------
@async_test
async def test_head_conversation_is_first_and_works(browser, hermes_home):
    async with opened(browser, hermes_home, "head", login=False) as (server, page, world):
        project_id, topic_id = await assign_head(server.env)
        await sign_in(page)
        await page.shows(css("topic-title"), "오늘 할 일")  # 고르지 않아도 헤드 프로젝트의 첫 주제가 열린다
        await page.shows(INPUT)
        await open_drawer(page)
        await page.shows(css("project-item"), "관제실")
        assert (await page.attrs(css("project-item"), "data-project-id"))[0] == project_id
        assert (await page.attrs(css("project-item", project_id=project_id), "aria-current")) == ["true"]
        await close_drawer(page)
        await open_topic(page, topic_id, "관제실")
        gate = Gate()
        server.fake.script(HEAD, Delta("일정을 "), Wait(gate), Delta("정리했어요."), Complete())
        await write(page, "오늘 할 일을 알려 줘")
        await page.shows(MESSAGE_TEXT, "일정을")
        gate.open()
        await page.shows(MESSAGE_TEXT, "일정을 정리했어요.")
        await server.env.idle()
        await same_as_saved(server, page, topic_id)
        assert [c["profile"] for c in server.fake.calls_of("run_turn") if c["text"] == "오늘 할 일을 알려 줘"] == [HEAD]
        await page.shot("11-head")


@pytest.mark.parametrize("head", ["unavailable", "unassigned"])
@async_test
async def test_projects_work_without_the_head(browser, hermes_home, head):
    async with opened(browser, hermes_home, f"head-{head}", login=False) as (server, page, world):
        if head == "unavailable":
            await assign_head(server.env)
            server.head_unavailable = True
        else:
            assert (await server.env.ok(await server.env.get("/head")))["project_id"] is None
        await sign_in(page)
        await open_topic(page, world.topic_id)
        assert await page.count(css("blocked")) == 0
        await open_drawer(page)
        await page.shows(css("project-item"), "랜딩 페이지")
        await page.shows(DRAWER, "헤드를 확인하지 못했어요" if head == "unavailable" else "헤드가 지정되지 않았어요")
        assert not any("헤드" in text for text in await page.texts(css("project-item")))
        await close_drawer(page)
        await page.shows(css("stream-state"), "랜딩 페이지 · ")  # 머리에는 헤드의 상태가 아니라 이 프로젝트가 보인다
        await write(page, "헤드 없이 보낸 글")
        await page.shows(MESSAGE_TEXT, "mira의 답: 헤드 없이 보낸 글")
        await server.env.idle()
        await same_as_saved(server, page, world.topic_id)
        assert {r.status for r in server.requests if r.path == API + "/head"} == {503 if head == "unavailable" else 200}


# -- AC11 ---------------------------------------------------------------------------------------------------------
QUESTIONS = [
    {"qid": "q1", "question": "언제까지 할까요?", "choices": ["오늘", "이번 주"], "multi_select": False},
    {"qid": "q2", "question": "어떤 화면을 볼까요?", "choices": ["로그인", "대화", "목록"], "multi_select": True},
    {"qid": "q3", "question": "더 알려 줄 것이 있나요?", "choices": None, "multi_select": False},
]


async def ask(server: WebappServer, page: Page, topic_id: str) -> None:
    server.fake.question_sets["srv_many"] = QUESTIONS
    server.fake.script("mira", Question(request_id="srv_many"), Complete(text="알려 준 대로 할게요."))
    await open_topic(page, topic_id)
    await write(page, "화면을 점검해 줘")
    await page.shows(css("question-card"), "언제까지 할까요?")


@async_test
async def test_choices_several_choices_and_typed_answer_reach_the_staff(browser, hermes_home):
    async with opened(browser, hermes_home, "question") as (server, page, world):
        await ask(server, page, world.topic_id)
        await page.tap(css("question-choice", qid="q1"), "오늘")
        await page.tap(css("question-choice", qid="q1"), "이번 주")  # 하나만 고르는 문항은 마지막 것이 남는다
        await page.tap(css("question-choice", qid="q2"), "로그인")
        await page.tap(css("question-choice", qid="q2"), "목록")
        await page.type(css("question-answer", qid="q3"), "서두르지 않아도 돼요")
        await page.shot("12-question")
        await page.tap(css("question-submit"))
        await page.gone(css("question-card"))
        await page.shows(MESSAGE_TEXT, "알려 준 대로 할게요.")
        assert [c["answers"] for c in server.fake.calls_of("answer_question")] == [
            {"q1": "이번 주", "q2": "로그인, 목록", "q3": "서두르지 않아도 돼요"}]


@async_test
async def test_skipping_a_question_sends_null_for_every_item(browser, hermes_home):
    async with opened(browser, hermes_home, "question-skip") as (server, page, world):
        await ask(server, page, world.topic_id)
        await page.tap(css("question-skip"))
        await page.gone(css("question-card"))
        await page.shows(MESSAGE_TEXT, "알려 준 대로 할게요.")
        assert [c["answers"] for c in server.fake.calls_of("answer_question")] == [{"q1": None, "q2": None, "q3": None}]


@async_test
async def test_a_press_while_new_rows_push_the_chat_up_still_counts(browser, hermes_home):
    """새 줄이 대화를 밀어 올리는 동안 눌러도 버튼이 손가락 밑에서 빠져나가지 않는다. 움직임을 스무 배 느리게 해서 본다."""
    async with opened(browser, hermes_home, "press-while-moving") as (server, page, world):
        await page.resize(730)  # 대화가 화면을 넘쳐야 새 줄이 밀어 올린다
        await open_topic(page, world.topic_id)
        await answer(server, page, fence("a", "document", "첫째", "첫째 내용"))
        await page.shows(CHIP, "첫째")
        await page.evaluate("""(() => {
            const list = document.querySelector('.chat-list');
            const start = list.animate.bind(list);
            list.animate = (...how) => { const moving = start(...how); moving.playbackRate = .05; window.__moving = moving; return moving; };
        })()""")
        gate = Gate()
        server.fake.script("mira", Wait(gate), Complete(text="끝"))
        await write(page, "하나 더")

        async def moving() -> bool:
            return await page.evaluate("window.__moving?.playState === 'running'")

        await page.until(moving, "대화가 밀려 올라가는 중")
        box = await page.box(CHIP)
        # 자리를 잰 뒤에도 버튼은 올라간다. 아래쪽 끝을 누르면 바쁜 컴퓨터에서 손가락이 닿기 전에 빠져나가므로 가운데를 누른다.
        await page._touch("touchStart", box["left"] + box["width"] / 2, box["top"] + box["height"] / 2)
        await asyncio.sleep(2.5)
        await page._touch("touchEnd")
        await page.shows(BODY, "첫째 내용")
        assert await page.evaluate("window.__moving.playState") != "paused"  # 손을 떼면 마저 올라간다
        gate.open()
        await server.env.idle()


@async_test
async def test_request_that_arrives_while_reading_an_artifact_is_announced_there(browser, hermes_home):
    """결과물 보기가 승인 카드를 덮는다. 보기에서 알리고, 누르면 이 주제의 카드나 다른 주제를 고르는 목록으로 간다."""
    waiting = css("artifact-pending")
    async with opened(browser, hermes_home, "artifact-pending") as (server, page, world):
        await open_topic(page, world.topic_id)
        await answer(server, page, fence("a", "document", "첫째", "첫째 내용"))
        gate = Gate()
        server.fake.question_sets["srv_many"] = QUESTIONS
        server.fake.script("mira", Wait(gate), Question(request_id="srv_many"), Complete(text="알려 준 대로 할게요."))
        await write(page, "화면을 점검해 줘")
        await page.shows(css("message"), "답변을 준비하고 있습니다")
        await open_chip(page, "첫째", "첫째 내용")
        assert await page.count(waiting) == 0
        gate.open()
        await page.shows(waiting, "내 답 필요\n1")
        assert await page.texts(BODY) == ["첫째 내용"]  # 읽던 것은 그대로 둔다
        await page.shot("24-artifact-pending")
        await page.shows(css("banner", kind="question"))  # 가려진 대화의 일은 배너로도 온다. 떠 있어도 보기의 버튼을 덮지 않는다
        await page.tap(waiting)
        await page.gone(VIEW)
        await page.tap(css("question-skip"))
        await page.gone(css("question-card"))
        await page.gone(".approval-leaving")  # 카드가 마저 사라지면 대화가 그 높이만큼 내려온다

        await open_chip(page, "첫째", "첫째 내용")
        assert await page.count(waiting) == 0
        server.fake.script("atlas", Approval(request_id="req_away"), Complete())
        await send(server.env, world.other_topic_id, "다른 주제의 일", ["atlas"])
        await page.shows(css("banner", kind="approval"))
        await page.tap(waiting)
        await page.gone(VIEW)
        await page.tap(css("pending-topic", topic_id=world.other_topic_id))
        await page.shows(css("approval-card"))


# -- AC12 ---------------------------------------------------------------------------------------------------------
APPROVE_BUTTONS = ("approval-allow_once", "approval-allow_always_topic", "approval-deny")


async def buttons(page: Page) -> set[str]:
    return {name for name in APPROVE_BUTTONS if await page.count(css(name))}


@async_test
async def test_payment_card_cannot_be_approved_here(browser, hermes_home):
    async with opened(browser, hermes_home, "payment") as (server, page, world):
        server.fake.script("mira", Approval(request_id="req_pay", tool_name="browser_vault", pattern_key="vault-payment"), Complete())
        await open_topic(page, world.topic_id)
        await write(page, "결제해 줘")
        await page.shows(css("payment-guide"), "맥 앱")
        assert await buttons(page) <= {"approval-deny"}
        await page.shot("13-payment")
        assert server.fake.calls_of("respond_approval") == []


@async_test
async def test_only_the_offered_choices_are_shown(browser, hermes_home):
    async with opened(browser, hermes_home, "choices") as (server, page, world):
        await open_topic(page, world.topic_id)
        server.fake.script("mira", Approval(request_id="req_all"), Complete(text="첫 번째 끝"))
        await write(page, "모두 고를 수 있는 요청")
        await page.shows(css("approval-card"))
        assert await buttons(page) == set(APPROVE_BUTTONS)
        await page.tap(css("approval-allow_always_topic"))
        await page.shows(MESSAGE_TEXT, "첫 번째 끝")

        server.fake.script("mira", Approval(request_id="req_once", pattern_key="terminal:curl", offers=("once", "deny")), Complete(text="두 번째 끝"))
        await write(page, "한 번만 고를 수 있는 요청")
        await page.shows(css("approval-card"))
        assert await buttons(page) == {"approval-allow_once", "approval-deny"}
        await page.tap(css("approval-deny"))
        await page.shows(MESSAGE_TEXT, "두 번째 끝")
        assert [(c["request_id"], c["choice"]) for c in server.fake.calls_of("respond_approval")] == [("req_all", "session"), ("req_once", "deny")]


@async_test
async def test_card_answered_on_another_device_closes_with_a_notice(browser, hermes_home):
    async with opened(browser, hermes_home, "resolved") as (server, page, world):
        server.fake.script("mira", Approval(request_id="req_race"), Complete())
        await open_topic(page, world.topic_id)
        await write(page, "먼저 답한 요청")
        await page.shows(css("approval-card"))
        server.stall_streams()  # 다른 기기의 답이 이 화면에 아직 오지 않았다
        pending = (await server.env.ok(await server.env.get("/pending")))["items"][0]
        await server.env.ok(await server.env.post(f"/pending/{pending['id']}/respond", {"choice": "deny"}))
        await page.tap(css("approval-allow_once"))
        await page.gone(css("approval-card"))
        await page.shows(css("pending-notice"), "이미 처리됐어요")
        assert [r.status for r in server.requests if r.path.endswith("/respond")] == [409]
        assert [c["choice"] for c in server.fake.calls_of("respond_approval")] == ["deny"]


@async_test
async def test_delegated_request_can_be_answered_from_the_origin_topic(browser, hermes_home):
    async with opened(browser, hermes_home, "origin", login=False) as (server, page, world):
        env = server.env
        _, topic_id = await assign_head(env)
        await sign_in(page)
        await open_topic(page, topic_id, "관제실")
        gate = Gate()
        env.fake.script(HEAD, Wait(gate), Complete(text="맡겼어요."))
        env.fake.script("atlas", Approval(request_id="req_origin"), Complete(text="처리했어요."))
        await write(page, "atlas에게 맡겨 줘")
        await wait_for(lambda: any(c["profile"] == HEAD for c in env.fake.calls_of("run_turn")))
        session = env.fake.calls_of("run_turn")[-1]["session"]
        linked = json.loads(rt_mod.dispatch_head(HEAD, session, {"command": {
            "action": "connect", "profile": "atlas", "project_id": world.project_id, "title": "넘긴 일", "instruction": "빌드를 정리해 줘"}}))
        assert linked["ok"], linked
        gate.open()

        await page.shows(css("approval-card"), "Atlas")
        pending = (await env.ok(await env.get("/pending")))["items"][0]
        assert pending["topic_id"] != topic_id and pending["origin"]["topic_id"] == topic_id
        await page.shot("14-origin")
        await page.tap(css("approval-allow_once"))
        await page.gone(css("approval-card"))
        await wait_for(lambda: env.fake.calls_of("respond_approval") != [])
        assert [(c["profile"], c["choice"]) for c in env.fake.calls_of("respond_approval")] == [("atlas", "once")]
