"""86차. 카드 발급부터 사이트 확인과 재개까지 잇는 연결 시나리오.

헤드는 정해진 대본대로 도구를 부르고 가짜 사이트의 표식(data-auth, data-order)을 읽는 시험 코드다.
실제 모델의 판단은 이 시험의 관측 대상이 아니다. 시스템이 그 판단에 필요한 결과와 상태를 정확히 주는지만 본다.

저장소 최상위에서 HEJO_TEST_BROWSER를 지정하고
plugin/.venv/bin/python -I -B tests/acceptance/secure_input_86.py 로 실행한다.
"""
import asyncio
import json
import secrets
import sys
from pathlib import Path
from unittest.mock import patch

TEXT = {"mode": "text", "label": "인증번호"}
WAIT = {"mode": "wait", "label": "휴대폰 앱에서 승인"}
KEYPAD = {"mode": "keypad", "label": "결제 비밀번호"}


def site(code):
    """인증번호가 맞으면 data-auth=ok가 되는 가짜 사이트. 주문 표식은 따로 바뀐다."""
    return """
        (() => {
            document.body.dataset.auth = 'no';
            document.body.dataset.order = 'pending';
            recipient.addEventListener('input', () => {
                document.body.dataset.auth = recipient.value === %s ? 'ok' : 'no';
            });
            recipient.focus();
            return document.activeElement === recipient;
        })()
    """ % json.dumps(code)


AUTH, ORDER = "document.body.dataset.auth", "document.body.dataset.order"
PAD = """
    (() => {
        const pad = document.createElement('div');
        pad.id = 'pad'; window.presses = [];
        for (const n of '1234567890') {
            const b = document.createElement('button');
            b.textContent = n; b.onclick = () => presses.push(n);
            pad.append(b);
        }
        document.body.append(pad); return true;
    })()
"""


async def resume(flow, tab, js, ctx):
    """정상 재개. 입력 뒤 사이트가 인증됨을 대본이 직접 읽고 다음 단계로 간다."""
    code = secrets.token_hex(3)
    assert await js(site(code))
    card = await flow.request(TEXT, tab)
    assert (await flow.post(card, {"value": code})).status_code == 200
    answer = await flow.result()
    assert answer == {"status": "entered", "length": len(code)}
    assert await js(AUTH) == "ok"
    # 인증 성공과 결제 완료는 별개다. 도구 결과에는 주문 상태가 없다.
    assert set(answer) == {"status", "length"} and await js(ORDER) == "pending"
    await flow.finish()
    assert code not in "".join(flow.raws) and flow_absent(flow, code)


async def confirmed_but_not_authenticated(flow, tab, js, ctx):
    """완료를 눌러도 서버는 성공을 말하지 않는다. 미인증이면 같은 전달에서 다시 기다릴 수 있다."""
    assert await js(site("x"))
    card = await flow.request(WAIT, tab)
    assert (await flow.post(card, {"action": "done"})).status_code == 200
    assert (await flow.result()) == {"status": "done"}
    assert await js(AUTH) == "no"
    again = await flow.request(WAIT, tab)
    assert again and again["id"] != card["id"], "대기 종료 뒤 같은 전달에서 다시 요청할 수 있어야 한다"
    assert await js("document.body.dataset.auth = 'ok', history.pushState({}, '', '/child?done=1'), true")
    assert (await flow.result(timeout=4)) == {"status": "done"}
    assert await js(AUTH) == "ok"
    await flow.finish()


async def unrelated_change(flow, tab, js, ctx):
    """무관한 화면 변화도 done일 뿐이다. 인증 표식은 그대로 미인증이다."""
    assert await js(site("x"))
    card = await flow.request(WAIT, tab)
    assert card
    assert await js("history.pushState({}, '', '/child?banner=1'), true")
    assert (await flow.result(timeout=4)) == {"status": "done"}
    assert await js(AUTH) == "no"
    assert await flow.request(WAIT, tab) is not None
    assert (await flow.post((await flow.cards())[0], {}, "/cancel")).status_code == 200
    assert (await flow.result()) == {"status": "cancelled"}
    await flow.finish()


async def consecutive(flow, tab, js, ctx):
    """문자 선택 전달에서 글자와 대기, 숫자판 선택 전달에서 글자·그림 숫자판을 연속 검증한다."""
    from hejo_app.head import browser_cdp as cdp

    origin = f"http://127.0.0.1:{ctx['port']}"
    code = secrets.token_hex(3)
    assert await js(site(code))
    card = await flow.request(TEXT, tab)
    assert card["mode"] == "text" and (await flow.post(card, {"value": code})).status_code == 200
    assert (await flow.result())["status"] == "entered" and await js(AUTH) == "ok"

    card = await flow.request(WAIT, tab)
    assert card["mode"] == "wait" and (await flow.post(card, {"action": "done"})).status_code == 200
    assert (await flow.result()) == {"status": "done"}

    from harness import send, wait_for
    from test_secure_input_processes import HEAD

    await flow.finish()
    flow.pool.session = None
    flow.seq = 5
    await send(flow.env, flow.topic, "기존 숫자판 카드 사용", [HEAD])
    await wait_for(lambda: flow.pool.session is not None)

    assert await js(PAD)
    card = await flow.request(KEYPAD, tab)
    assert card["mode"] == "keypad" and (await flow.post(card, {"value": "2580"})).status_code == 200
    assert (await flow.result()) == {"status": "entered", "length": 4}
    assert await js("presses.join('')") == "2580"

    # 글자 숫자판을 치우고 그림 숫자판만 남긴다.
    assert await js("""
        (() => {
            pad.remove();
            const grid = document.createElement('div');
            grid.id = 'pic'; grid.style.cssText = 'display:grid;grid-template-columns:repeat(3,72px)';
            window.hits = [];
            for (let i = 0; i < 10; i++) {
                const key = document.createElement('a');
                key.className = 'pad-key';
                key.style.cssText = 'width:72px;height:48px;cursor:pointer';
                if (i === 9) key.style.gridColumn = '2';
                const c = document.createElement('canvas');
                c.width = 72; c.height = 48;
                const g = c.getContext('2d');
                g.font = '24px sans-serif'; g.fillText(String(i), 27, 32);
                key.style.backgroundImage = 'url(' + c.toDataURL() + ')';
                key.onclick = () => hits.push(i);
                grid.append(key);
            }
            document.body.append(grid); return true;
        })()
    """)
    with patch.object(cdp, "_picture_origin_allowed", lambda top, receiver: top == receiver == origin):
        card = await flow.request(KEYPAD, tab)
        assert card and card["mode"] == "picture", "헤드는 keypad로 요청하고 서버가 그림 모드를 정한다"
        picture = await flow.picture(card["id"])
        assert picture.status_code == 200 and picture.headers["cache-control"] == "no-store"
        keys = picture.json()["keys"]
        grid = {(k["row"], k["column"]): k["id"] for k in keys}
        assert len(keys) == len(grid) == 10 and all(k["png"].startswith("iVBOR") for k in keys)
        assert (await flow.picture(card["id"])).json()["keys"] == keys, "재조회로 배열을 바꾸지 않는다"
        order = [grid[3, 1], grid[0, 0], grid[0, 0], grid[2, 1], grid[1, 2], grid[1, 0]]
        for body in ({"value": "900753"}, {"keys": order[:5]}, {"keys": order[:5] + ["f" * 32]}, {"keys": order + order[:1]}):
            assert (await flow.post(card, body)).status_code == 400, body
        assert await js("hits.length") == 0 and await flow.cards()
        response = await flow.post(card, {"keys": order})
        assert response.status_code == 200 and response.json() == {"state": "entered"}
        assert (await flow.result()) == {"status": "entered", "length": 6}
        assert await js("hits.slice()") == [9, 0, 0, 7, 5, 3]
        closed = await flow.picture(card["id"])
        assert closed.status_code == 404 and "keys" not in closed.text
    await flow.finish()
    joined = "".join(flow.raws)
    assert code not in joined and all(key not in joined for key in order)
    assert flow_absent(flow, code, *order, keys[0]["png"])


async def wrong_code(flow, tab, js, ctx):
    """오입력. 입력은 확인되지만 사이트가 거부하면 대본이 새 카드를 요청한다."""
    code, wrong = secrets.token_hex(3), secrets.token_hex(3)
    assert await js(site(code))
    card = await flow.request(TEXT, tab)
    assert (await flow.post(card, {"value": wrong})).status_code == 200
    assert (await flow.result())["status"] == "entered" and await js(AUTH) == "no"
    assert await js("recipient.value = '', recipient.focus(), document.activeElement === recipient")
    second = await flow.request(TEXT, tab)
    assert second and second["id"] != card["id"]
    assert (await flow.post(second, {"value": code})).status_code == 200
    assert (await flow.result())["status"] == "entered" and await js(AUTH) == "ok"
    await flow.finish()
    assert flow_absent(flow, code, wrong)


async def _stopped(flow, tab, js, status):
    """입력 없이 끝난 뒤에는 같은 전달에서 새 카드를 받지 않는다(새 사용자 지시가 필요하다)."""
    assert await js("counts.recipient === 0 && !recipient.value")
    card = await flow.request(TEXT, tab)
    assert card is None, f"{status} 뒤 같은 전달의 새 카드는 발급되지 않아야 한다"
    assert (await flow.result()) == {"status": "failed"}
    await flow.finish()


async def expired(flow, tab, js, ctx):
    from hejo_app.head import secure_input

    assert await js(site("x"))
    with patch.object(secure_input, "TTL_SECONDS", 2):
        assert await flow.request(TEXT, tab)
        assert (await flow.result(timeout=8)) == {"status": "expired"}
    await _stopped(flow, tab, js, "expired")


async def cancelled(flow, tab, js, ctx):
    """취소(재발급 요청의 시작). 서버는 사이트의 재발급 버튼을 스스로 누르지 않는다."""
    assert await js(site("x") + " && (() => { const b = document.createElement('button'); b.id = 'resend';"
                    "window.resends = 0; b.onclick = () => resends++; document.body.append(b); return true; })()")
    card = await flow.request(TEXT, tab)
    assert (await flow.post(card, {}, "/cancel")).status_code == 200
    assert (await flow.result()) == {"status": "cancelled"}
    assert await js("resends") == 0
    await _stopped(flow, tab, js, "cancelled")


async def unconfirmed(flow, tab, js, ctx):
    """결과 불명 뒤에는 재전송도, 같은 전달의 새 카드도 없다."""
    from hejo_app.head import browser_cdp as cdp

    marker = "u" + secrets.token_hex(5)
    assert await js(site("x"))
    card = await flow.request(TEXT, tab)
    original = cdp._Conn.call

    async def drop_reply(client, method, *a, **kw):
        response = await original(client, method, *a, **kw)
        if marker in json.dumps([a, kw]):
            raise ConnectionError("synthetic reply loss")
        return response

    with patch.object(cdp._Conn, "call", drop_reply):
        response = await flow.post(card, {"value": marker})
    assert response.status_code == 409 and response.json()["error"]["code"] == "secure_input_unconfirmed"
    assert (await flow.result()) == {"status": "unconfirmed"}
    assert await js("counts.recipient") == 1, "재전송 없이 한 번만 전달된다"
    card = await flow.request(TEXT, tab)
    assert card is None and (await flow.result()) == {"status": "failed"}
    await flow.finish()
    assert flow_absent(flow, marker)


async def reconnect(flow, tab, js, ctx):
    """앱 재접속. 목록을 다시 읽으면 같은 카드가 같은 만료 시각으로 온다."""
    card = await flow.request(WAIT, tab)
    await asyncio.sleep(1.2)
    again = await flow.cards()
    assert again == [card]
    assert (await flow.post(card, {"action": "done"})).status_code == 200
    assert (await flow.result()) == {"status": "done"}
    await flow.finish()


async def settle(value):
    """판정 함수가 동기든 비동기든 결과만 받는다(내부 구조를 고정하지 않는다)."""
    return await value if asyncio.iscoroutine(value) else value


async def photo_guard(flow, tab, js, ctx):
    """카드가 닫혀도 그 문서는 사진으로 저장되지 않고, 문서가 바뀐 뒤에만 풀린다."""
    endpoint, target, conn = ctx["endpoint"], ctx["target"], ctx["conn"]

    async def document():
        frame = (await conn.call("Page.getFrameTree", {}, tab))["frameTree"]["frame"]
        return endpoint, target, frame["loaderId"]

    assert await js("(() => { const c = document.createElement('canvas'); c.id = 'qr'; c.width = c.height = 96;"
                    "c.getContext('2d').fillRect(8, 8, 48, 48); document.body.append(c); return true; })()")
    card = await flow.request(dict(WAIT, show="#qr"), tab)
    assert card and card["image"] is True
    assert await settle(flow.store.screen_ticket(endpoint)) is None, "대기 중에는 사진을 찍지 않는다"
    assert (await flow.post(card, {"action": "done"})).status_code == 200
    assert (await flow.result()) == {"status": "done"}
    await flow.finish()

    marked = await document()
    ticket = await settle(flow.store.screen_ticket(endpoint))
    assert ticket is not None
    assert await settle(flow.store.screen_allowed(ticket, marked)) is False, "카드와 전달이 끝나도 같은 문서는 저장하지 않는다"
    async def loaded():
        async with asyncio.timeout(5):
            while not await ctx["browser"]._evaluate(conn, tab, "document.readyState === 'complete' && !!window.counts"):
                await asyncio.sleep(.05)

    # 같은 출처에서 문서만 새로 받은 경우(새로 고침)도 다른 문서다.
    await conn.call("Page.reload", {}, tab)
    await loaded()
    reloaded = await document()
    assert reloaded != marked
    ticket = await settle(flow.store.screen_ticket(endpoint))
    assert ticket is not None and await settle(flow.store.screen_allowed(ticket, reloaded)) is True
    assert await settle(flow.store.screen_allowed(ticket, marked)) is False, "옛 문서 표식으로는 저장할 수 없다"
    # 시험 서버는 /child 경로만 정확히 받으므로 다른 호스트 이름의 같은 문서로 이동해 교차 출처 이동을 본다.
    await conn.call("Page.navigate", {"url": f"http://localhost:{ctx['port']}/child"}, tab)
    await loaded()
    moved = await document()
    assert moved not in (marked, reloaded)
    ticket = await settle(flow.store.screen_ticket(endpoint))
    assert ticket is not None and await settle(flow.store.screen_allowed(ticket, moved)) is True


def flow_absent(flow, *markers):
    import secure_input_flow

    return secure_input_flow.absent(flow.root, *markers)


CASES = dict(resume=resume, confirmed_but_not_authenticated=confirmed_but_not_authenticated,
             unrelated_change=unrelated_change, consecutive=consecutive, wrong_code=wrong_code, expired=expired,
             cancelled=cancelled, unconfirmed=unconfirmed, reconnect=reconnect, photo_guard=photo_guard)

if __name__ == "__main__":
    sys.path.insert(0, str(Path(__file__).resolve().parent))
    import secure_input_flow

    secure_input_flow.main(CASES)
