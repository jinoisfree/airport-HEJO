"""웹앱의 사진 결과물 수락 시험(수준 2): 직원이 만든 PNG·JPG 파일을 결과물 보기 안에서 canvas로 본다.

도구와 실행 방법은 test_webapp_browser.py와 같다.
"""

from __future__ import annotations

import asyncio
import base64
import json
import os
import struct
import time
import zlib
from pathlib import Path
from typing import Any

import pytest

from fake_hermes import Complete
from harness import async_test, wait_for
from test_webapp_browser import (  # browser는 고정물이다
    API, BODY, CHIP, VIEW, answer, assert_nothing_runs, browser, close_view, fence, open_topic, opened, rows,
)
from webapp_cdp import HEIGHT, SAFE_AREA, WIDTH, Page, css
from webapp_server import WebappServer, World, _png

STAGE, ERROR, RETRY, SAVE = css("photo-view"), css("photo-error"), css("photo-retry"), css("artifact-save")
CANVAS = STAGE + " canvas"
INK, PAPER, RED = (200, 120, 60), (48, 128, 208), (220, 30, 40)


def png(width: int, height: int, ink: tuple[int, int, int] = INK) -> bytes:
    """바탕은 `PAPER`, 가운데 셋째 칸은 `ink`인 그림. 가로와 세로는 40의 배수다."""
    def middle(at: int, count: int) -> bool:
        return count / 3 <= at + 0.5 <= count * 2 / 3

    columns, lines = width // 40, height // 40
    return _png([[ink if middle(x, columns) and middle(y, lines) else PAPER for x in range(columns)] for y in range(lines)], 40)


def png_with(width: int, height: int, data: bytes) -> bytes:
    """머리에는 이 크기가 적혀 있고 그림 내용은 `data`인 PNG."""
    def chunk(name: bytes, body: bytes) -> bytes:
        return struct.pack(">I", len(body)) + name + body + struct.pack(">I", zlib.crc32(name + body))

    head = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", head) + chunk(b"IDAT", data) + chunk(b"IEND", b"")


async def jpeg(page: Page, width: int, height: int) -> bytes:
    """시험 브라우저가 만든 같은 그림의 JPG."""
    data = await page.evaluate(f"""(() => {{
        const canvas = Object.assign(document.createElement('canvas'), {{width: {width}, height: {height}}});
        const context = canvas.getContext('2d');
        context.fillStyle = 'rgb{PAPER}';
        context.fillRect(0, 0, {width}, {height});
        context.fillStyle = 'rgb{INK}';
        context.fillRect({width} / 3, {height} / 3, {width} / 3, {height} / 3);
        return canvas.toDataURL('image/jpeg');
    }})()""")
    kind, _, body = data.partition(",")
    assert kind == "data:image/jpeg;base64"
    return base64.b64decode(body)


async def make(server: WebappServer, page: Page, world: World, files: dict[str, bytes], extra: str = "") -> dict[str, str]:
    """직원이 이 파일들을 결과물로 만든다. 결과물의 제목은 확장자를 뺀 이름이다. 제목마다 아이디를 돌려준다."""
    folder = Path(server.store.scalar("SELECT workspace_path FROM projects WHERE id = ?", (world.project_id,)))
    assert folder.is_absolute(), "작업 폴더가 없으면 시험 파일이 저장소에 써진다"
    folder.mkdir(parents=True, exist_ok=True)
    for name, data in files.items():
        (folder / name).write_bytes(data)
        os.utime(folder / name, (time.time() + 60,) * 2)  # 서버는 답이 시작되기 전의 파일을 받지 않는다
    await answer(server, page, "만들었어요.\n" + extra + "".join(
        fence(f"file-{number}", "file", Path(name).stem, extra=f' path="{name}"') for number, name in enumerate(files)))
    await page.shows(css("artifact-chip", state="saved"), Path([*files][-1]).stem)
    return {row["title"]: row["id"] for row in rows(server, "SELECT id, title FROM artifacts")}


def file_path(artifact_id: str) -> str:
    return f"{API}/artifacts/{artifact_id}/versions/1/file"


async def picture(page: Page) -> dict[str, Any]:
    """보이는 사진의 크기와 한가운데·왼쪽 위의 색."""
    await page.shows(CANVAS)
    return await page.evaluate(f"""(() => {{
        const canvas = document.querySelector({json.dumps(CANVAS)}), context = canvas.getContext('2d');
        const color = (x, y) => [...context.getImageData(x, y, 1, 1).data];
        return {{size: [canvas.width, canvas.height], middle: color(canvas.width >> 1, canvas.height >> 1), corner: color(5, 5)}};
    }})()""")


async def open_photo(page: Page, title: str) -> dict[str, Any]:
    await page.tap(CHIP, title)
    return await picture(page)


async def watch_decoding(page: Page) -> None:
    """앱이 푼 그림을 적는다. 관제실이 푸는 WebP는 뺀다."""
    await page.evaluate("""(() => {
        const make = window.createImageBitmap;
        window.__decoded = [];
        window.createImageBitmap = async (source, ...rest) => {
            const item = {type: source instanceof Blob ? source.type : 'bitmap'};
            if (item.type !== 'image/webp') __decoded.push(item);
            return item.bitmap = await make.call(window, source, ...rest);
        };
    })()""")


async def decoded(page: Page) -> list[list[Any]]:
    """푼 그림마다 [형식, 상태]. 닫은 그림의 폭은 0이다."""
    return await page.evaluate("__decoded.map(({type, bitmap}) => [type, !bitmap ? 'pending' : bitmap.width ? 'open' : 'closed'])")


async def frames(page: Page) -> None:
    await page.evaluate("new Promise((done) => requestAnimationFrame(() => requestAnimationFrame(() => done(null))))")


# -- AC-3.1 -------------------------------------------------------------------------------------------------------
@async_test
async def test_ac3_1_photos_are_drawn_and_can_be_zoomed_and_moved(browser, hermes_home):
    async with opened(browser, hermes_home, "photo") as (server, page, world):
        await open_topic(page, world.topic_id)
        await make(server, page, world, {"현장.png": png(1200, 800), "바다.jpg": await jpeg(page, 1200, 800)})
        assert await open_photo(page, "현장") == {"size": [1200, 800], "middle": [*INK, 255], "corner": [*PAPER, 255]}
        await page.shows(BODY, "현장.png")
        await page.shows(BODY, "PNG 파일")
        assert (await page.box(SAVE))["bottom"] <= (await page.box(CANVAS))["top"]
        assert (await page.box(CANVAS))["width"] == pytest.approx(WIDTH, abs=0.5)
        await assert_nothing_runs(page)
        await page.shot("photo-png")

        async def place() -> list[float]:
            return await page.evaluate(f"""(() => {{
                const {{a, e, f}} = new DOMMatrix(getComputedStyle(document.querySelector({json.dumps(CANVAS)})).transform);
                return [a, e, f];
            }})()""")

        async def touch(kind: str, *points: tuple[float, float]) -> None:
            await page.call("Input.dispatchTouchEvent", {"type": kind, "touchPoints": [
                {"x": x, "y": y, "id": number} for number, (x, y) in enumerate(points)]})

        assert await place() == [1, 0, 0]
        stage = await page.box(STAGE)
        x, y = stage["x"] + stage["width"] / 2, stage["y"] + stage["height"] / 2
        await touch("touchStart", (x - 40, y), (x + 40, y))
        for spread in (80, 100, 120):
            await touch("touchMove", (x - spread, y), (x + spread, y))
        await touch("touchEnd")
        await frames(page)
        assert await place() == pytest.approx([3, 0, 0], abs=0.01)
        await touch("touchStart", (x, y))
        for step in (20, 40, 60):
            await touch("touchMove", (x - step, y + step / 2))
        await touch("touchEnd")
        await frames(page)
        assert await place() == pytest.approx([3, -60, 30], abs=0.01)
        await page.shot("photo-zoomed")
        await close_view(page)

        photo = await open_photo(page, "바다")
        assert photo["size"] == [1200, 800]
        assert photo["middle"] == pytest.approx([*INK, 255], abs=3) and photo["corner"] == pytest.approx([*PAPER, 255], abs=3)
        await page.shows(BODY, "JPG 파일")
        await page.color_scheme("light")
        await page.shot("photo-jpg-light")


@async_test
async def test_ac3_1_a_tall_photo_fits_every_screen(browser, hermes_home):
    async with opened(browser, hermes_home, "photo-tall") as (server, page, world):
        await open_topic(page, world.topic_id)
        await make(server, page, world, {"영수증.png": png(600, 3000)})
        assert (await open_photo(page, "영수증"))["size"] == [410, 2048]
        side = {"top": 0, "bottom": 21, "left": 59, "right": 59}
        for width, height, insets in ((WIDTH, HEIGHT, SAFE_AREA), (320, 568, SAFE_AREA), (HEIGHT, WIDTH, side)):
            await page.call("Emulation.setDeviceMetricsOverride", {"width": width, "height": height, "deviceScaleFactor": 2, "mobile": True})
            await page.call("Emulation.setSafeAreaInsetsOverride", {"insets": insets})

            async def fits() -> bool:
                body, canvas, save = [await page.box(selector) for selector in (BODY, CANVAS, SAVE)]
                scroll, room = await page.evaluate("(({scrollHeight, clientHeight}) => [scrollHeight, clientHeight])(document.querySelector('.artifact-body'))")
                return (scroll == room and save["bottom"] <= canvas["top"] and canvas["bottom"] <= min(body["bottom"], height - insets["bottom"])
                        and canvas["height"] > height * 0.4 and abs(canvas["width"] / canvas["height"] - 0.2) < 0.01)

            await page.until(fits, f"세로로 긴 사진이 {width}×{height} 안에 모두 들어옴")
            await page.shot(f"photo-tall-{width}")


# -- AC-3.2 -------------------------------------------------------------------------------------------------------
@async_test
async def test_ac3_2_a_lost_connection_can_be_retried(browser, hermes_home):
    async with opened(browser, hermes_home, "photo-offline") as (server, page, world):
        await open_topic(page, world.topic_id)
        ids = await make(server, page, world, {"현장.png": png(600, 400)})
        held = server.hold("GET", file_path(ids["현장"]))
        await page.tap(CHIP, "현장")
        await asyncio.wait_for(held.reached.wait(), 10)
        await page.shows(STAGE, "사진을 불러오는 중…")
        server.go_offline()
        await page.shows(ERROR, "서버에 연결하지 못했어요")
        await page.shows(RETRY, "다시 불러오기")
        await page.shot("photo-offline")
        held.release()
        server.go_online()
        await page.tap(RETRY)
        assert (await picture(page))["middle"] == [*INK, 255]
        assert await page.count(ERROR) == 0
        for kind in ("keyDown", "keyUp"):  # 누른 단추가 사라져도 초점이 보기 안에 남아 Esc로 닫힌다
            await page.call("Input.dispatchKeyEvent", {"type": kind, "key": "Escape", "code": "Escape", "windowsVirtualKeyCode": 27})
        await page.gone(VIEW)


@async_test
async def test_ac3_2_a_broken_file_only_offers_to_save(browser, hermes_home):
    async with opened(browser, hermes_home, "photo-broken") as (server, page, world):
        await open_topic(page, world.topic_id)
        await watch_decoding(page)
        await make(server, page, world, {"내용.png": png_with(60, 40, b"\x01" * 400), "서명.png": b"\x89PNG\r\n\x1a\n" + bytes(2000)})
        for title, tried in (("내용", [["image/png", "pending"]]), ("서명", [])):
            await page.evaluate("void (__decoded.length = 0)")
            await page.tap(CHIP, title)
            await page.shows(ERROR, "사진을 열 수 없어요")
            await page.shows(ERROR, "원본 저장")
            assert await page.count(RETRY) == 0 and await page.count(CANVAS) == 0
            assert await decoded(page) == tried
            await page.shows(SAVE, "원본 저장")
            await page.shot("photo-broken")
            await close_view(page)


# -- AC-3.3 -------------------------------------------------------------------------------------------------------
@async_test
async def test_ac3_3_a_huge_photo_is_not_decoded(browser, hermes_home):
    async with opened(browser, hermes_home, "photo-huge") as (server, page, world):
        await open_topic(page, world.topic_id)
        await watch_decoding(page)
        await make(server, page, world, {"항공.png": png_with(9000, 6000, zlib.compress(bytes(1000)))})
        await page.tap(CHIP, "항공")
        for text in ("9000", "6000", "원본 저장"):
            await page.shows(ERROR, text)
        assert await page.count(RETRY) == 0 and await page.count(CANVAS) == 0
        assert await decoded(page) == []
        await page.shot("photo-huge")


# -- AC-3.4 -------------------------------------------------------------------------------------------------------
@async_test
async def test_ac3_4_a_late_photo_never_appears(browser, hermes_home):
    async with opened(browser, hermes_home, "photo-late") as (server, page, world):
        await open_topic(page, world.topic_id)
        await watch_decoding(page)
        ids = await make(server, page, world, {"현장.png": png(600, 400), "다른.png": png(400, 600, RED)}, fence("memo", "document", "메모", "메모 내용"))
        path = file_path(ids["현장"])

        async def leave_early() -> Any:
            """사진을 받는 사이에 닫는다."""
            held = server.hold("GET", path)
            await page.tap(CHIP, "현장")
            await asyncio.wait_for(held.reached.wait(), 10)
            await page.shows(STAGE, "사진을 불러오는 중…")
            await close_view(page)
            return held

        async def arrives(held: Any, count: int) -> None:
            """늦은 사진이 도착해 풀리고 버려진다. 지금까지 푼 그림이 모두 `count`개다."""
            held.release()

            async def dropped() -> bool:
                return await decoded(page) == [["image/png", "closed"]] * count

            await page.until(dropped, "늦게 온 사진을 풀고 버림")
            await frames(page)

        await arrives(await leave_early(), 1)
        assert await page.count(VIEW) == 0 and await page.evaluate("document.querySelectorAll('#artifact *').length") == 0

        held = await leave_early()
        await page.tap(CHIP, "메모")
        await page.shows(BODY, "메모 내용")
        await arrives(held, 2)
        assert await page.texts(BODY) == ["메모 내용"] and await page.evaluate("document.querySelectorAll('#artifact canvas').length") == 0
        await close_view(page)

        held = await leave_early()
        assert (await open_photo(page, "다른"))["middle"] == [*RED, 255]
        await arrives(held, 4)
        assert await picture(page) == {"size": [400, 600], "middle": [*RED, 255], "corner": [*PAPER, 255]}
        assert await page.count(CANVAS) == 1


@async_test
async def test_ac3_4_saving_keeps_the_photo(browser, hermes_home, tmp_path):
    async with opened(browser, hermes_home, "photo-save") as (server, page, world):
        await open_topic(page, world.topic_id)
        await watch_decoding(page)
        data = png(2400, 1200)
        await make(server, page, world, {"현장.png": data})
        before = await open_photo(page, "현장")
        assert before == {"size": [2048, 1024], "middle": [*INK, 255], "corner": [*PAPER, 255]}
        assert await decoded(page) == [["image/png", "closed"], ["bitmap", "closed"]]
        await page.evaluate(f"void (window.__canvas = document.querySelector({json.dumps(CANVAS)}))")
        await page.call("Page.setDownloadBehavior", {"behavior": "allow", "downloadPath": str(tmp_path / "saved")})
        saved = tmp_path / "saved" / "현장.png"
        for _ in range(2):  # 두 번째 저장은 앞의 임시 주소를 버린다
            await page.tap(SAVE)
            await wait_for(lambda: saved.is_file() and saved.read_bytes() == data)
            await page.shows(SAVE, "원본 저장")
            saved.unlink()
        assert await picture(page) == before
        assert await page.evaluate(f"document.querySelector({json.dumps(CANVAS)}) === __canvas")
        await close_view(page)
        assert await page.evaluate("[__canvas.width, __canvas.height]") == [0, 0]


# -- AC-3.5 -------------------------------------------------------------------------------------------------------
@async_test
async def test_ac3_5_other_artifacts_stay_as_they_were(browser, hermes_home):
    async with opened(browser, hermes_home, "photo-others") as (server, page, world):
        await open_topic(page, world.topic_id)
        lines = [f"<p>{number}번째 줄</p>" for number in range(1, 201)]
        ids = await make(server, page, world, {"그림.png": png(600, 400)}, fence("long", "web", "긴 화면", "\n".join(lines)))
        server.store.run("UPDATE artifact_blobs SET mime = 'image/svg+xml' WHERE artifact_id = ?", (ids["그림"],))
        await page.tap(CHIP, "그림")
        await page.shows(BODY, "미리 볼 수 없는 파일이에요. '원본 저장'을 누르면 열어 볼 수 있어요.")
        await frames(page)
        assert await page.evaluate("document.querySelectorAll('#artifact canvas, #artifact .attach-stage').length") == 0
        assert server.count("GET", file_path(ids["그림"])) == 0
        await close_view(page)

        await page.tap(CHIP, "긴 화면")
        await page.shows(css("artifact-note"), "맥 앱에서 열면 화면으로 볼 수 있어요")
        assert await page.evaluate("document.querySelector('.artifact-body pre').textContent") == "\n".join(lines)
        top, bottom, last = await page.evaluate("""(() => {
            const body = document.querySelector('.artifact-body');
            body.scrollTop = body.scrollHeight;
            const text = body.querySelector('pre code').firstChild, range = document.createRange();
            range.setStart(text, text.length - 5);
            range.setEnd(text, text.length);
            return [body.scrollTop, body.getBoundingClientRect().bottom, range.getBoundingClientRect().bottom];
        })()""")
        assert top > 0 and last <= bottom


# -- AC-3.6 -------------------------------------------------------------------------------------------------------
@async_test
async def test_ac3_6_a_chat_photo_opens_again(browser, hermes_home):
    async with opened(browser, hermes_home, "photo-chat") as (server, page, world):
        await open_topic(page, world.other_topic_id)
        uploaded = await server.env.ok(await server.env.post(f"/topics/{world.other_topic_id}/attachments", {
            "name": "현장.png", "mime": "image/png", "data_base64": base64.b64encode(png(600, 400)).decode()}), 201)
        server.fake.script("mira", Complete(text="사진을 봤어요."))
        await server.env.ok(await server.env.post(f"/topics/{world.other_topic_id}/messages", {"text": "사진이에요", "attachments": [uploaded["id"]]}), 201)
        for _ in range(2):
            await page.tap(css("attachment-chip"))
            assert await picture(page) == {"size": [600, 400], "middle": [*INK, 255], "corner": [*PAPER, 255]}
            await page.tap(css("sheet-close"))
            await page.gone(STAGE)
