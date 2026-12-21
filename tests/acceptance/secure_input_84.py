"""84차. 대기 카드의 종료 판정, 본문 분기, 한 번만 점유, 그림 조회의 서버 확인.

저장소 최상위에서 HEJO_TEST_BROWSER를 지정하고
plugin/.venv/bin/python -I -B tests/acceptance/secure_input_84.py 로 실행한다.
"""
import asyncio
import base64
import secrets
import sys
from pathlib import Path
from unittest.mock import patch

WAIT = {"mode": "wait", "label": "휴대폰 앱에서 승인"}
PNG = b"\x89PNG\r\n\x1a\n"
QR = """
    (() => {
        const c = document.createElement('canvas');
        c.id = 'qr'; c.width = 96; c.height = 96;
        window.draw = seed => {
            const g = c.getContext('2d');
            g.fillStyle = '#fff'; g.fillRect(0, 0, 96, 96);
            g.fillStyle = '#000';
            for (let i = 0; i < 36; i++) if ((seed >> (i % 16)) & 1 || i % 5 === seed % 5) g.fillRect((i % 6) * 16, Math.floor(i / 6) * 16, 16, 16);
        };
        draw(1); document.body.append(c); return true;
    })()
"""


async def untouched(js):
    return await js("counts.recipient === 0 && counts.other === 0 && !recipient.value && !other.value")


async def done_by_user(flow, tab, js, ctx):
    card = await flow.request(WAIT, tab)
    assert card and card["mode"] == "wait" and "image" not in card and card["origin"].startswith("http://127.0.0.1")
    response = await flow.post(card, {"action": "done"})
    assert response.status_code == 200 and response.json() == {"state": "done"}
    assert (await flow.result()) == {"status": "done"}
    assert await untouched(js) and not await flow.cards()
    assert (await flow.post(card, {"action": "done"})).status_code == 404
    await flow.finish()


async def _auto(flow, tab, js, change):
    card = await flow.request(WAIT, tab)
    assert card and card["mode"] == "wait"
    await asyncio.sleep(1.5)
    assert await flow.cards(), "변화가 없으면 대기를 유지해야 한다"
    await change()
    started = asyncio.get_running_loop().time()
    assert (await flow.result(timeout=4)) == {"status": "done"}
    elapsed = asyncio.get_running_loop().time() - started
    assert elapsed <= 2.0, f"변화 뒤 2초 안에 끝나야 한다: {elapsed:.2f}s"
    assert (await flow.post(card, {"action": "done"})).status_code == 404
    await flow.finish()


async def done_by_navigation(flow, tab, js, ctx):
    async def change():
        await ctx["conn"].call("Page.navigate", {"url": f"http://127.0.0.1:{ctx['port']}/child?next=1"}, tab)
    await _auto(flow, tab, js, change)


async def done_by_address(flow, tab, js, ctx):
    await _auto(flow, tab, js, lambda: js("history.pushState({}, '', '/child?step=2'), true"))


async def done_by_popup_close(flow, tab, js, ctx):
    async def change():
        await ctx["conn"].call("Runtime.evaluate", {"expression": "window.pop = window.open('/child', '_blank'), true",
                                                    "userGesture": True}, tab)
        await asyncio.sleep(1.5)
        assert await flow.cards(), "팝업이 열린 것만으로는 끝나지 않는다"
        assert await js("pop.close(), true")
    await _auto(flow, tab, js, change)


async def shown_image(flow, tab, js, ctx):
    assert await js(QR)
    card = await flow.request(dict(WAIT, label="QR 코드 로그인", show="#qr"), tab)
    assert card and card["mode"] == "wait" and card["image"] is True
    first = await flow.picture(card["id"])
    assert first.status_code == 200 and set(first.json()) == {"image"}
    assert base64.b64decode(first.json()["image"]).startswith(PNG)
    assert first.headers["cache-control"] == "no-store"
    assert await js("draw(40961), true")
    await asyncio.sleep(1.2)
    assert await flow.cards(), "같은 요소의 그림 갱신은 종료가 아니다"
    second = await flow.picture(card["id"])
    assert second.status_code == 200 and second.json()["image"] != first.json()["image"]
    # 가려지면 그림을 주지 않는다.
    assert await js("(() => { const d = document.createElement('div'); d.id = 'veil';"
                    "d.style.cssText = 'position:fixed;inset:0;background:#fff'; document.body.append(d); return true; })()")
    hidden = await flow.picture(card["id"])
    assert hidden.status_code == 404 and "image" not in hidden.text
    assert await js("veil.remove(), true")
    # 요소가 사라지면 대기가 끝난다.
    assert await js("qr.remove(), true")
    assert (await flow.result(timeout=4)) == {"status": "done"}
    gone = await flow.picture(card["id"])
    assert gone.status_code == 404 and "image" not in gone.text
    await flow.finish()


async def show_rejected(flow, tab, js, ctx):
    # 입력칸은 표시 대상이 될 수 없다. 카드를 만들지 않는다.
    card = await flow.request(dict(WAIT, show="#recipient"), tab)
    assert card is None and (await flow.result()) == {"status": "failed"}
    await flow.finish()


async def show_ambiguous(flow, tab, js, ctx):
    card = await flow.request(dict(WAIT, show="input"), tab)
    assert card is None and (await flow.result()) == {"status": "failed"}
    await flow.finish()


async def show_long_text(flow, tab, js, ctx):
    assert await js("(() => { const p = document.createElement('p'); p.id = 'long';"
                    "p.textContent = '12345678901234567'; document.body.append(p); return true; })()")
    card = await flow.request(dict(WAIT, show="#long"), tab)
    assert card is None and (await flow.result()) == {"status": "failed"}
    await flow.finish()


async def cancelled(flow, tab, js, ctx):
    card = await flow.request(WAIT, tab)
    response = await flow.post(card, {}, "/cancel")
    assert response.status_code == 200 and response.json() == {"state": "cancelled"}
    assert (await flow.result()) == {"status": "cancelled"} and await untouched(js)
    await flow.finish()


async def expired(flow, tab, js, ctx):
    from hejo_app.head import secure_input

    with patch.object(secure_input, "TTL_SECONDS", 2):
        card = await flow.request(WAIT, tab)
        assert card
        assert (await flow.result(timeout=8)) == {"status": "expired"}
    assert await untouched(js) and (await flow.post(card, {"action": "done"})).status_code == 404
    await flow.finish()


async def mismatch(flow, tab, js, ctx):
    card = await flow.request(WAIT, tab)
    for body in ({"value": "000000"}, {"keys": ["0" * 32] * 6}, {"action": "resend"}, {"action": "done", "value": "1"}, {}):
        response = await flow.post(card, body)
        assert response.status_code == 400 and response.json()["error"]["code"] == "invalid_request", body
    assert [c["id"] for c in await flow.cards()] == [card["id"]], "거부된 본문은 카드를 닫지 않는다"
    assert (await flow.post(card, {"action": "done"})).status_code == 200
    assert (await flow.result()) == {"status": "done"}
    await flow.finish()


async def text_mismatch(flow, tab, js, ctx):
    card = await flow.request({"mode": "text", "label": "인증번호"}, tab)
    assert card and card["mode"] == "text"
    for body in ({"action": "done"}, {"keys": ["0" * 32] * 6}):
        assert (await flow.post(card, body)).status_code == 400
    assert (await flow.picture(card["id"])).status_code == 404
    assert await flow.cards() and await untouched(js)
    assert (await flow.post(card, {}, "/cancel")).status_code == 200
    assert (await flow.result()) == {"status": "cancelled"}
    await flow.finish()


async def one_claim(flow, tab, js, ctx):
    marker = "m" + secrets.token_hex(5)
    card = await flow.request({"mode": "text", "label": "인증번호"}, tab)
    responses = await asyncio.gather(*(flow.post(card, {"value": marker}) for _ in range(3)))
    assert sorted(r.status_code for r in responses) == [200, 404, 404]
    assert all(marker not in r.text for r in responses)
    answer = await flow.result()
    assert answer == {"status": "entered", "length": len(marker)}
    assert await js("counts.recipient") == 1 and await js("counts.other") == 0
    await flow.finish()
    assert flow_absent(flow, marker)


async def picture_closed(flow, tab, js, ctx):
    missing = await flow.picture("sin_" + secrets.token_hex(8))
    assert missing.status_code == 404 and missing.json()["error"]["code"] == "secure_input_not_found"
    card = await flow.request(WAIT, tab)
    plain = await flow.picture(card["id"])
    assert plain.status_code == 404 and "image" not in plain.text and "keys" not in plain.text
    assert (await flow.env.get(f"/secure-inputs/{card['id']}/picture?x=1")).status_code == 400
    assert (await flow.post(card, {"action": "done"})).status_code == 200
    assert (await flow.result()) == {"status": "done"}
    await flow.finish()


def flow_absent(flow, *markers):
    import secure_input_flow

    return secure_input_flow.absent(flow.root, *markers) and all(m not in raw for m in markers for raw in flow.raws)


CASES = dict(done_by_user=done_by_user, done_by_navigation=done_by_navigation, done_by_address=done_by_address,
             done_by_popup_close=done_by_popup_close, shown_image=shown_image, show_rejected=show_rejected,
             show_ambiguous=show_ambiguous, show_long_text=show_long_text, cancelled=cancelled, expired=expired,
             mismatch=mismatch, text_mismatch=text_mismatch, one_claim=one_claim, picture_closed=picture_closed)

if __name__ == "__main__":
    sys.path.insert(0, str(Path(__file__).resolve().parent))
    import secure_input_flow

    secure_input_flow.main(CASES)
