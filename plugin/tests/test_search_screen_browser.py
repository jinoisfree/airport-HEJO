"""T10b. 격리 Chromium 안에서 가짜 HTTPS 응답을 제공하고 실제 JPEG의 픽셀을 검사한다."""

import asyncio
import base64
import hashlib
import json
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest.mock import patch

from websockets.asyncio.client import connect

from hejo_app.head import browser_cdp, search_screen
from test_secure_input_browser import _browser, _executable, _EXCLUDED_PORTS, _evaluate

_SHOP = "https://search.shopping.naver.com/search/all?query=chair"
_NAVER = "https://search.naver.com/search.naver?query=chair"
_GOOGLE = "https://www.google.com/search?q=chair"


def _html(url):
    region, item = {
        _SHOP: ('class="basicList_list_basis__abc"', 'div class="product_item__abc"'),
        _NAVER: ('id="main_pack"', 'div class="api_subject_bx"'),
        _GOOGLE: ('id="rso"', 'h3'),
    }[url]
    return f"""<!doctype html><meta charset="utf-8">
        <style>
          body {{ margin:0; background:red; height:1600px }}
          header {{ height:120px }}
          section {{ margin-left:80px; width:420px; height:220px; background:lime }}
          a {{ display:block; width:180px; height:75px; color:black }}
          h3 {{ margin:0 }}
        </style>
        <header>로그인 계정 user@example.com</header>
        <section {region}>
          <{item}><a href="https://example.com/a">Chair A 100원</a></{item.split()[0]}>
          <{item}><a href="https://example.com/b">Chair B 200원</a></{item.split()[0]}>
        </section>"""


async def _page(conn, url):
    target = (await conn.call("Target.createTarget", {"url": "about:blank"}))["targetId"]
    attached = await conn.call("Target.attachToTarget", {"targetId": target, "flatten": True})
    session = attached["sessionId"]
    await conn.call("Fetch.enable", {"patterns": [{"urlPattern": "*"}]}, session)
    # 탐색 응답보다 먼저 멈춘 요청에 합성 문서를 돌려준다. 브라우저도 외부 DNS를 막은 상태다.
    await conn._ws.send(json.dumps({"id": -1, "method": "Page.navigate",
                                    "params": {"url": url}, "sessionId": session}))
    while True:
        event = json.loads(await conn._ws.recv())
        if event.get("method") == "Fetch.requestPaused" and event["sessionId"] == session:
            break
    assert event["params"]["request"]["url"] == url
    await conn.call("Fetch.fulfillRequest", {
        "requestId": event["params"]["requestId"], "responseCode": 200,
        "responseHeaders": [{"name": "Content-Type", "value": "text/html; charset=utf-8"}],
        "body": base64.b64encode(_html(url).encode()).decode(),
    }, session)
    while not await _evaluate(conn, session, "document.readyState==='complete' && !!document.querySelector('section')"):
        await asyncio.sleep(0.02)
    return session


async def _pixels(conn, session, jpeg):
    # 합성 페이지 안의 브라우저 디코더로 픽셀을 확인한다. 빨강(헤더·배경)이 한 점도 들어가면 실패다.
    expression = """(async () => {
      const image = new Image();
      image.src = 'data:image/jpeg;base64,""" + base64.b64encode(jpeg).decode() + """';
      await image.decode();
      const canvas = document.createElement('canvas');
      canvas.width = image.width; canvas.height = image.height;
      const ctx = canvas.getContext('2d');
      ctx.drawImage(image,0,0);
      const pixels = ctx.getImageData(0,0,image.width,image.height).data;
      let red = 0, green = 0;
      for (let i=0; i<pixels.length; i+=4) {
        if (pixels[i] > 180 && pixels[i+1] < 80) red++;
        if (pixels[i+1] > 180 && pixels[i] < 80) green++;
      }
      return [image.width,image.height,red,green];
    })()"""
    reply = await conn.call("Runtime.evaluate", {
        "expression": expression, "returnByValue": True, "awaitPromise": True,
    }, session)
    width, height, red, green = reply["result"]["value"]
    assert (width, height, red) == (420, 220, 0)
    assert green > 420 * 220 * 0.9


async def _transient_changes(conn, session, endpoint, digest):
    # 첫 검사 뒤에만 위험 표시를 띄우고 실제 JPEG가 도착하자마자 되돌린다.
    original = browser_cdp._Conn.call
    for show, hide in (
        ("document.body.append(document.createElement('dialog')),document.querySelector('dialog').showModal()",
         "document.querySelector('dialog').remove()"),
        ("history.replaceState(null,'','/checkout')", f"history.replaceState(null,'','{_SHOP}')"),
    ):
        changed = []

        async def intercept(client, method, params=None, session_id=None):
            if method != "Page.captureScreenshot":
                return await original(client, method, params, session_id)
            assert await _evaluate(conn, session, show + ",true")
            try:
                return await original(client, method, params, session_id)
            finally:
                assert await _evaluate(conn, session, hide + ",true")
                changed.append(method)

        with patch.object(browser_cdp._Conn, "call", intercept):
            assert await search_screen.capture_search(endpoint, digest) is None
        assert changed == ["Page.captureScreenshot"]
        assert await search_screen.capture_search(endpoint, digest)


async def _document(conn, session):
    """실제 Chromium의 그 탭 (대상 id, 최상위 문서 loaderId). 최상위 프레임 id가 대상 id와 같다는 전제도 확인한다."""
    info = (await conn.call("Target.getTargetInfo", None, session))["targetInfo"]
    frame = (await conn.call("Page.getFrameTree", None, session))["frameTree"]["frame"]
    assert frame["id"] == info["targetId"]
    return info["targetId"], frame["loaderId"]


async def _exercise(conn, endpoint):
    for url in (_NAVER, _GOOGLE, _SHOP):
        session = await _page(conn, url)
        digest = hashlib.sha256(url.encode()).hexdigest()
        shot = await search_screen.capture_search(endpoint, digest)
        assert shot, url
        jpeg, document = shot
        # 설계 4.6 2단계: 찍힌 문서를 그림과 함께 준다.
        assert document == (endpoint, *await _document(conn, session))
        await _pixels(conn, session, jpeg)
    await _evaluate(conn, session, "scrollTo(0,60), scrollY")
    await _pixels(conn, session, (await search_screen.capture_search(endpoint, digest))[0])
    assert await _evaluate(conn, session, "scrollY") == 60
    for marker in ('<input name="otp">', '<input placeholder="인증번호">'):
        await _evaluate(conn, session, "document.querySelector('header').insertAdjacentHTML("
                                      f"'beforeend',{json.dumps(marker)}),true")
        assert await search_screen.capture_search(endpoint, digest) is None
        await _evaluate(conn, session, "document.querySelector('header input').remove(),true")
    await _evaluate(conn, session, "document.querySelector('section').lastElementChild.hidden=true")
    assert await search_screen.capture_search(endpoint, digest) is None
    await _evaluate(conn, session, "document.querySelector('section').lastElementChild.hidden=false")
    for overlay in (
        '<dialog open>로그인</dialog>', '<iframe></iframe>', '<input type=password>',
        '<input autocomplete=one-time-code>', '<div>결제하기</div>', '<div>user@example.com</div>',
        '<div class=profile>비공개</div>', '<aside style="position:fixed;top:90px">개인</aside>',
    ):
        await _evaluate(conn, session, "document.querySelector('section').insertAdjacentHTML("
                                      f"'afterbegin',{json.dumps(overlay)}),true")
        assert await search_screen.capture_search(endpoint, digest) is None, overlay
        await _evaluate(conn, session, "document.querySelector('section').firstElementChild.remove(),true")
    await _transient_changes(conn, session, endpoint, digest)
    await _page(conn, _SHOP)
    assert await search_screen.capture_search(endpoint, digest) is None


async def _run(proc, profile):
    active = profile / "DevToolsActivePort"
    while True:
        assert proc.poll() is None
        if active.exists() and len(lines := active.read_text().splitlines()) == 2:
            break
        await asyncio.sleep(0.05)
    port, path = lines
    assert int(port) not in _EXCLUDED_PORTS and path.startswith("/devtools/browser/")
    address = f"127.0.0.1:{int(port)}"
    async with connect(f"ws://{address}{path}", proxy=None) as ws:
        conn = browser_cdp._Conn(ws)
        processes = (await conn.call("SystemInfo.getProcessInfo"))["processInfo"]
        assert [p["id"] for p in processes if p["type"] == "browser"] == [proc.pid]
        args = (await conn.call("Browser.getBrowserCommandLine"))["arguments"]
        assert [a for a in args if a.startswith("--user-data-dir=")] == [f"--user-data-dir={profile}"]
        await _exercise(conn, f"http://{address}")


def test_only_visible_results_are_captured():
    executable = _executable()
    with TemporaryDirectory(dir="/tmp") as directory:
        profile = Path(directory).resolve() / "profile"
        with _browser(executable, profile) as proc:
            asyncio.run(asyncio.wait_for(_run(proc, profile), timeout=40))
