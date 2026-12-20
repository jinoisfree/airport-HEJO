"""80차. 실제 수신 요소를 관찰한다. 79차 격리 실행기와 합성 페이지만 재사용한다."""
import json
import secrets
import sys
from pathlib import Path
from unittest.mock import patch


async def recipients(conn, endpoint, port, browser, work):
    from hejo_app.head import browser_cdp as cdp

    target, tab = await harness.open_tab(conn, f"http://127.0.0.1:{port}/child", browser)
    frame = (await conn.call("Page.getFrameTree", {}, tab))["frameTree"]["frame"]
    binding = target, frame["loaderId"]

    async def evaluate(script):
        return await browser._evaluate(conn, tab, script)

    marker = secrets.token_hex(8)
    original = cdp._Conn.call
    attempted = 0

    async def switched(client, method, params=None, session=None):
        nonlocal attempted
        if marker in json.dumps(params):
            attempted += 1
            assert await evaluate("other.focus(), document.activeElement === other")
        return await original(client, method, params, session)

    focus = await cdp.focus_snapshot(endpoint, binding=binding)
    assert focus is not None
    with patch.object(cdp._Conn, "call", switched):
        status = await cdp.insert_text(focus, marker)
    untouched = await evaluate("!recipient.value && !other.value && !counts.recipient && !counts.other")
    text_ok = attempted == 1 and untouched and status == "stale"
    print("focus_at_dispatch", status, "both_untouched", untouched, "attempts", attempted)

    assert await evaluate("""
        document.body.innerHTML = '<button id="pad">1</button>';
        window.presses = 0;
        document.addEventListener('click', () => presses++, true);
        true
    """)
    keypad = await cdp.focus_snapshot(endpoint, binding=binding, element=False)
    assert keypad is not None
    assert await evaluate("pad.replaceWith(pad.cloneNode(true)), true")
    status = await cdp.press_keypad(keypad, "1")
    count = await evaluate("presses")
    print("keypad_replaced", status, "presses", count)
    assert text_ok and status == "stale" and count == 0, "발급 때 확인한 요소 외에는 입력을 거부해야 한다"


if __name__ == "__main__":
    sys.path.insert(0, str(Path(__file__).resolve().parent))
    import secure_input_79 as harness

    with patch.object(harness, "exercise", recipients):
        harness.main()
