"""85차. 분리된 인증번호 입력칸과 입력 뒤 가림.

저장소 최상위에서 HEJO_TEST_BROWSER를 지정하고
plugin/.venv/bin/python -I -B tests/acceptance/secure_input_85.py 로 실행한다.
"""
import secrets
import sys
from pathlib import Path

BOXES = """
    (() => {
        document.body.innerHTML = '<form id="code"></form><input id="plain"><input id="secret" type="password">';
        window.typed = 0;
        for (let i = 0; i < 6; i++) {
            const box = document.createElement('input');
            box.maxLength = 1; box.className = 'box';
            box.addEventListener('input', () => typed++);
            code.append(box);
        }
        code.firstChild.focus();
        return document.activeElement === code.firstChild;
    })()
"""
VALUES = "[...document.querySelectorAll('.box')].map(b => b.value).join('|')"


async def boxes(flow, tab, js, ctx):
    """발급한 요소 묶음에 한 칸씩 넣고, 길이가 다르면 아무것도 넣지 않는다."""
    from hejo_app.head import browser_cdp as cdp

    conn, endpoint = ctx["conn"], ctx["endpoint"]
    frame = (await conn.call("Page.getFrameTree", {}, tab))["frameTree"]["frame"]
    binding = ctx["target"], frame["loaderId"]

    assert await js(BOXES)
    focus = await cdp.focus_snapshot(endpoint, binding=binding)
    assert focus is not None
    assert await cdp.insert_text(focus, "12345") == cdp.REJECTED
    assert await js(VALUES) == "|||||" and await js("typed") == 0

    assert await js(BOXES)
    focus = await cdp.focus_snapshot(endpoint, binding=binding)
    code = "".join(secrets.choice("0123456789") for _ in range(6))
    assert await cdp.insert_text(focus, code) == "entered"
    assert await js(VALUES) == "|".join(code) and await js("typed") == 6
    assert await js("[...document.querySelectorAll('.box')].every(b => getComputedStyle(b).webkitTextSecurity === 'disc')")
    assert await js("!plain.value && !secret.value")


async def mask(flow, tab, js, ctx):
    """일반 칸은 입력 뒤 화면에서 가리고 비밀번호 칸은 건드리지 않는다."""
    from hejo_app.head import browser_cdp as cdp

    conn, endpoint = ctx["conn"], ctx["endpoint"]
    frame = (await conn.call("Page.getFrameTree", {}, tab))["frameTree"]["frame"]
    binding = ctx["target"], frame["loaderId"]

    async def shot():
        box = await js("(() => { const r = plain.getBoundingClientRect(); return [r.x, r.y, r.width, r.height]; })()")
        clip = dict(x=box[0], y=box[1], width=box[2], height=box[3], scale=1)
        return (await conn.call("Page.captureScreenshot", {"format": "png", "clip": clip}, tab))["data"]

    assert await js("document.body.innerHTML = '<input id=\"plain\" style=\"font-size:24px\">"
                    "<input id=\"secret\" type=\"password\">', plain.focus(), document.activeElement === plain")
    focus = await cdp.focus_snapshot(endpoint, binding=binding)
    assert await cdp.insert_text(focus, "W8W8W8") == "entered"
    assert await js("plain.value.length") == 6
    assert await js("getComputedStyle(plain).webkitTextSecurity") == "disc"
    assert await js("plain.blur(), true")
    masked = await shot()
    assert await js("plain.style.webkitTextSecurity = 'none', true")
    revealed = await shot()
    assert masked != revealed, "가림이 화면에 반영돼야 한다"

    assert await js("secret.focus(), document.activeElement === secret")
    focus = await cdp.focus_snapshot(endpoint, binding=binding)
    assert await cdp.insert_text(focus, "p4ssw0rd") == "entered"
    assert await js("secret.style.webkitTextSecurity") == ""


async def stack_boxes(flow, tab, js, ctx):
    """앱 경로에서 길이가 칸 수와 다르면 아무것도 넣지 않는다."""
    assert await js(BOXES)
    code = "".join(secrets.choice("0123456789") for _ in range(6))
    card = await flow.request({"mode": "text", "label": "인증번호"}, tab)
    assert card and card["mode"] == "text"
    wrong = await flow.post(card, {"value": code[:4]})
    assert wrong.status_code == 409 and wrong.json()["error"]["code"] == "secure_input_rejected"
    assert await js(VALUES) == "|||||"
    assert (await flow.result()) == {"status": "failed"}
    await flow.finish()
    assert code[:4] not in "".join(flow.raws)


async def stack_entered(flow, tab, js, ctx):
    import secure_input_flow

    assert await js(BOXES)
    code = "".join(secrets.choice("123456789") for _ in range(6))
    card = await flow.request({"mode": "text", "label": "인증번호"}, tab)
    response = await flow.post(card, {"value": code})
    assert response.status_code == 200 and code not in response.text
    assert (await flow.result()) == {"status": "entered", "length": 6}
    assert await js(VALUES) == "|".join(code) and await js("typed") == 6
    await flow.finish()
    assert code not in "".join(flow.raws) and secure_input_flow.absent(flow.root, code)


CASES = dict(boxes=boxes, mask=mask, stack_boxes=stack_boxes, stack_entered=stack_entered)

if __name__ == "__main__":
    sys.path.insert(0, str(Path(__file__).resolve().parent))
    import secure_input_flow

    secure_input_flow.main(CASES)
