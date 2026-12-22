"""웹앱 수락 시험(수준 2): 실제 플러그인 라우터 + 가짜 직원 + 시험 전용 Chromium의 393×852 화면.

`HEJO_TEST_BROWSER`에 시험용 브라우저 실행 파일을 지정해야 돈다. 건너뛰면 해당 수락 기준은 미충족이다.
`HEJO_WEBAPP_SHOTS`에 폴더를 주면 화면 캡처를 남긴다.
"""

from __future__ import annotations

import asyncio
import json
from contextlib import asynccontextmanager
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
INPUT, SEND = css("composer-input"), css("composer-send")
MESSAGE_TEXT = css("message-text")
LOGIN = css("login-form")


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


async def open_list(page: Page) -> None:
    if await page.count(css("topic-search")) == 0:
        # 열린 주제가 없으면 목록은 프로젝트를 읽은 뒤 저절로 열린다. 그사이에 열렸으면 검색칸을 누르게 되고 결과는 같다.
        await page.tap(f"{css('topic-open')}:not([inert] *), {css('topic-search')}")
        await page.shows(css("topic-search"))


async def open_topic(page: Page, topic_id: str, project: str = "랜딩 페이지") -> None:
    await open_list(page)
    await page.tap(css("project-item"), project)
    await page.tap(css("topic-item", topic_id=topic_id))
    await page.gone(css("topic-search"))
    await page.shows(INPUT)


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

        await open_list(page)
        await page.shows(css("topic-item", topic_id=world.topic_id), "주간 계획")
        await page.shot("02-topics")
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
    async with opened(browser, hermes_home, "logout") as (server, page, world):
        await send(server.env, world.other_topic_id, "늦게 도착할 글")
        await server.env.idle()
        await open_topic(page, world.topic_id)
        await page.shows(MESSAGE_TEXT, "이번 주 할 일을 정리했어요.")
        await page.type(INPUT, "쓰던 비밀 글")
        late = server.hold("GET", f"{API}/topics/{world.other_topic_id}/messages")
        await open_topic(page, world.other_topic_id)
        await asyncio.wait_for(late.reached.wait(), 10)

        await open_list(page)
        await page.tap(css("logout"))
        await page.shows(LOGIN)
        await wait_for(lambda: not server.sessions)
        late.release()
        await page.evaluate("fetch('/api/status').then((r) => r.json()).then(() => null)")

        assert await page.count(css("message")) == 0
        everything = await page.evaluate(
            "document.documentElement.textContent + [...document.querySelectorAll('input, textarea')].map((e) => e.value).join()")
        for text in ("늦게 도착할 글", "이번 주 할 일을 정리했어요.", "쓰던 비밀 글", "주간 계획", "랜딩 페이지"):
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
        await open_list(page)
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
        assert server.sessions == {}


# -- AC2 ----------------------------------------------------------------------------------------------------------
async def assert_input_inside(page: Page, top: float, bottom: float) -> None:
    async def check() -> bool:
        field, button = await page.box(INPUT), await page.box(SEND)
        return all(top <= box["top"] and box["bottom"] <= bottom for box in (field, button))

    await page.until(check, f"입력칸과 보내기가 {top}~{bottom} 안에 있음")


@async_test
async def test_input_stays_visible_with_keyboard_notch_and_home_bar(browser, hermes_home):
    async with opened(browser, hermes_home, "viewport") as (server, page, world):
        for number in range(12):
            await send(server.env, world.topic_id, f"긴 대화 {number}")
        await server.env.idle()
        await open_topic(page, world.topic_id)
        await page.shows(MESSAGE_TEXT, "긴 대화 11")
        assert (await page.box(css("topic-open")))["top"] >= SAFE_AREA["top"]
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
            await page.shows(css("topic-open"))
            assert (await page.box(css("topic-open")))["top"] >= offset
        await page.evaluate("(() => { delete visualViewport.height; delete visualViewport.offsetTop; visualViewport.dispatchEvent(new Event('resize')); })()")
        await assert_input_inside(page, SAFE_AREA["top"], HEIGHT - SAFE_AREA["bottom"])

        # 배치 높이까지 줄어드는 브라우저
        await page.resize(480)
        await assert_input_inside(page, SAFE_AREA["top"], 480)
        await page.shot("07-short-screen")
        server.fake.script("mira", Approval(request_id="req_short", command="\n".join(f"echo {n}" for n in range(60))), Complete())
        await write(page, "긴 명령을 실행해 줘")
        await page.shows(css("approval-card"))
        await assert_input_inside(page, SAFE_AREA["top"], 480)  # 긴 카드가 입력칸을 밀어내지 않는다
        assert await page.evaluate("[scrollX, scrollY, document.documentElement.scrollWidth]") == [0, 0, WIDTH]
        await page.tap(css("approval-deny"))
        await page.gone(css("approval-card"))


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
        await page.shows(MESSAGE_TEXT, "mira의 답: 밀린 글 3", timeout=20)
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
        await page.tap(css("approval-allow_once"))
        await server.env.idle()

        async def both() -> bool:
            texts = await page.texts(MESSAGE_TEXT)
            return len(texts) == 2 and all("<script>window.__pwned = 1</script>" in t and "<svg onload=" in t for t in texts)

        await page.until(both, "사용자와 직원의 글이 글자 그대로 보임")
        await page.shows(css("topic-title"), title)
        await page.shot("10-script")
        found = await page.evaluate("""(() => {
            const app = document.getElementById('app');
            const all = [app, ...app.querySelectorAll('*')];
            return {
                pwned: typeof window.__pwned,
                tags: all.filter((el) => el.matches('script, img, svg, iframe, object, embed, style')).map((el) => el.outerHTML),
                handlers: all.flatMap((el) => el.getAttributeNames().filter((name) => name.startsWith('on') || name === 'srcdoc')),
                links: [...app.querySelectorAll('[href], [src]')].map((el) => el.outerHTML),
            };
        })()""")
        assert found == {"pwned": "undefined", "tags": [], "handlers": [], "links": []}


# -- AC9·AC10 -----------------------------------------------------------------------------------------------------
@async_test
async def test_head_conversation_is_first_and_works(browser, hermes_home):
    async with opened(browser, hermes_home, "head", login=False) as (server, page, world):
        _, topic_id = await assign_head(server.env)
        await sign_in(page)
        await open_list(page)
        await page.shows(css("project-item"), "헤드")
        assert "헤드" in (await page.texts(css("project-item")))[0]
        await open_topic(page, topic_id, "헤드")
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
        assert not any("헤드" in text for text in await page.texts(css("project-item")))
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
        await open_topic(page, topic_id, "헤드")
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
