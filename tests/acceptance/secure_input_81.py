"""81차. CDP 마지막 누름 요청 직전 상위 문서에 가림막을 삽입한다."""
import asyncio
import sys
from pathlib import Path
from unittest.mock import patch


async def exercise(conn, endpoint, port, browser, work):
    from hejo_app.head import browser_cdp as cdp

    target, tab = await harness.open_tab(conn, f"http://127.0.0.1:{port}/child", browser)

    async def js(code):
        return await browser._evaluate(conn, tab, code)

    assert await js("""
        window.frame = document.createElement('iframe');
        frame.src = '/child';
        document.body.replaceChildren(frame);
        window.hits = 0;
        window.presses = 0;
        true
    """)
    async with asyncio.timeout(5):
        while not await js("!!frame.contentDocument?.getElementById('recipient')"):
            await asyncio.sleep(.02)
    assert await js("""
        frame.contentDocument.body.innerHTML = '<button>7</button>';
        frame.contentDocument.addEventListener('click', () => presses++, true);
        true
    """)
    top = (await conn.call("Page.getFrameTree", {}, tab))["frameTree"]["frame"]
    binding = target, top["loaderId"]
    original = cdp._Conn.call
    failures = []
    for cover_at, expected in [(0, ("entered", 1, 0, 1)), (1, ("stale", 0, 0, 1)),
                               (2, ("unconfirmed", 1, 0, 2))]:
        assert await js("document.getElementById('veil')?.remove(); hits = presses = 0; true")
        card = await cdp.focus_snapshot(endpoint, binding=binding, element=False)
        assert card is not None, "보이는 동일 출처 숫자판은 발급해야 한다"
        calls = 0

        async def intercept(client, method, params=None, session=None):
            nonlocal calls
            if method == "Runtime.callFunctionOn" and params["functionDeclaration"] == cdp._CLICK_FN:
                calls += 1
                if calls == cover_at:
                    assert await js("""(() => {
                        const veil = document.createElement('div');
                        veil.id = 'veil';
                        veil.style.cssText = 'position:fixed;inset:0;background:black;z-index:9999';
                        veil.onclick = () => hits++;
                        document.body.append(veil);
                        const r = frame.getBoundingClientRect();
                        return document.elementFromPoint(r.x + 12, r.y + 12) === veil;
                    })()""")
            return await original(client, method, params, session)

        with patch.object(cdp._Conn, "call", intercept):
            status = await cdp.press_keypad(card, "77" if cover_at == 2 else "7")
        actual = (status, await js("presses"), await js("hits"), calls)
        assert await js("!!document.getElementById('veil')") == bool(cover_at)
        print("cover_at", cover_at, actual)
        if actual != expected:
            failures.append(cover_at)
    failures.extend(await external(conn, endpoint, port, browser))
    assert not failures, failures


async def external(conn, endpoint, port, browser):
    """가림막이 포인터를 통과시키는 경우와, 보이지 않지만 클릭을 받는 경우를 분리한다."""
    from hejo_app.head import browser_cdp as cdp

    target = (await conn.call("Target.createTarget", {"url": f"http://127.0.0.1:{port}/top"}))["targetId"]
    await conn.call("Target.activateTarget", {"targetId": target})
    child_url = f"http://localhost:{port}/child"
    async with asyncio.timeout(8):
        while True:
            targets = (await conn.call("Target.getTargets"))["targetInfos"]
            frames = [t for t in targets if t["type"] == "iframe" and t["url"] == child_url]
            if frames:
                break
            await asyncio.sleep(.03)
    child, = frames

    async def attach(tid):
        return (await conn.call("Target.attachToTarget", {"targetId": tid, "flatten": True}))["sessionId"]

    main, nested = await attach(target), await attach(child["targetId"])

    async def js(code):
        return await browser._evaluate(conn, main, code)

    async with asyncio.timeout(5):
        while not await js("document.readyState === 'complete'"):
            await asyncio.sleep(.03)
    await browser._show_child_key(conn, nested)
    top = (await conn.call("Page.getFrameTree", {}, main))["frameTree"]["frame"]
    failures = []
    for name, style in (("clear", "display:none"), ("visual", "background:black;pointer-events:none"),
                        ("pointer", "opacity:0"), ("opaque", "background:black")):
        assert await js("document.getElementById('veil')?.remove(); window.hits=0; true")
        assert await browser._evaluate(conn, nested, "clicks=0; true")
        await asyncio.sleep(.25)
        card = await cdp.focus_snapshot(endpoint, binding=(target, top["loaderId"]), element=False)
        assert card is not None, "보이는 외부 숫자판은 발급해야 한다"
        intercepted = await js("""(() => {
            const veil = document.createElement('div');
            veil.id = 'veil';
            veil.style.cssText = 'position:fixed;inset:0;z-index:9999;""" + style + """';
            veil.onclick = () => hits++;
            document.body.append(veil);
            const r = document.querySelector('iframe').getBoundingClientRect();
            return document.elementFromPoint(r.x + 12, r.y + 12) === veil;
        })()""")
        assert intercepted == (name in ("pointer", "opaque"))
        status = await cdp.press_keypad(card, "7")
        await asyncio.sleep(.3)
        actual = (status, await browser._evaluate(conn, nested, "clicks"), await js("hits"))
        print("external", name, actual)
        expected = ("entered", 1, 0) if name == "clear" else ("stale", 0, 0)
        if actual != expected:
            failures.append(name)
    return failures


if __name__ == "__main__":
    sys.path.insert(0, str(Path(__file__).resolve().parent))
    import secure_input_79 as harness

    with patch.object(harness, "exercise", exercise):
        harness.main()
