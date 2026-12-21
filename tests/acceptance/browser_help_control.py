"""일반 미리보기에서 조작한 문서를 그대로 인계하고 원래 전달이 완료되는지 확인한다."""

import asyncio
import secrets
import sqlite3
from contextlib import closing

import pytest

from harness import async_test, messages
from hejo_app.head import browser_cdp
from hejo_app.runtime import db_path_for
from test_browser_direct_handoff import _tab, existing_tab, release_preview, take_preview
from test_secure_browser_handoff import gateway
from test_secure_input_browser import _evaluate


HTML = b"""<!doctype html><style>
body {height:300vh; margin:0}
input {position:absolute; left:5vw; top:5vh; width:35vw; height:10vh; caret-color:transparent}
/* Prevent fading scrollbars from changing the secure frame. */
#pane {position:absolute; left:70vw; top:60vh; width:20vw; height:25vh; overflow:auto; scrollbar-width:none}
</style><input id=field><div id=pane><div style="height:300vh">scroll</div></div>
<script>
window.taps = 0;
field.onclick = e => { if(e.isTrusted) taps++ };
</script>"""

# 연속 휠 시험에서는 맞춤법 밑줄 변동을 없애고 스크롤마다 다른 픽셀이 보이게 한다.
SCROLL_HTML = HTML.replace(b"</script>", b"""
field.spellcheck = false;
pane.firstElementChild.style.background = 'linear-gradient(white, navy)';
window.wheels = [];
window.points = [];
pane.addEventListener('wheel', e => {
    if(e.isTrusted) {
        wheels.push(e.deltaY);
        points.push([e.clientX, e.clientY, innerWidth, innerHeight]);
    }
}, {passive:true});
</script>""")


@pytest.mark.parametrize("html,deltas", [(HTML, [120]), (SCROLL_HTML, [120, 160, -80])],
                         ids=["single", "continuous"])
@pytest.mark.parametrize("manual", [False, True])
@async_test
async def test_help_on_same_document_and_delivery(tmp_path, monkeypatch, caplog, manual, html, deltas):
    root = tmp_path / "hermes_root"
    root.mkdir(mode=0o700)
    monkeypatch.setenv("HERMES_HOME", str(root))
    monkeypatch.delenv("HERMES_DASHBOARD_SESSION_TOKEN", raising=False)
    async with existing_tab(html) as (conn, session, endpoint, binding):
        monkeypatch.setattr(browser_cdp, "cdp_url_for", lambda _: endpoint)
        async with gateway(root) as (call, env, topic):
            [reply] = [m for m in await messages(env, topic) if m["author_kind"] == "agent"]
            delivery = reply["delivery_id"]
            preview = f"/topics/{topic}/deliveries/{delivery}/browser-preview"

            async def operate(read, *, secure):
                async def apply(**action):
                    frame = await env.ok(await env.get(read))
                    body = dict(frame_id=frame["frame_id"], **action)
                    click = set(action) == {"x", "y"}
                    write = read if secure else read + ("/click" if click else "/input")
                    response = await env.post(write, body)
                    assert response.headers["cache-control"] == "no-store"
                    if click and not secure:
                        assert await env.ok(response) == {"clicked": True}
                    else:
                        assert await env.ok(response) == {"applied": True}
                    if secure or manual or not click:
                        assert (await env.post(write, body)).status_code == 409

                await apply(x=.3, y=.1)
                assert await _evaluate(conn, session, "document.activeElement===field")
                await apply(text="sample!" if secure else "preview!")
                await apply(key="Backspace")
                assert await _evaluate(conn, session, "[taps,field.value]") == (
                    [2, "previewsample"] if secure else [1, "preview"])
                before = await _evaluate(conn, session, "pane.scrollTop")
                for delta in deltas:
                    await apply(scroll=delta, x=.8, y=.67)
                async with asyncio.timeout(3):
                    while True:
                        pane, page = await _evaluate(conn, session, "[pane.scrollTop, scrollY]")
                        assert page == 0
                        if pane == before + sum(deltas):
                            break
                        await asyncio.sleep(.02)
                if len(deltas) > 1:
                    assert await _evaluate(conn, session, "wheels") == deltas * (2 if secure else 1)

            if manual:
                # 같은 URL과 제목의 복제 탭을 앞에 둬도 마지막으로 본 작업 문서를 가져온다.
                frame = await env.ok(await env.get(preview))
                async with asyncio.timeout(10):
                    other, (other_id, _) = await _tab(conn, html)
                assert await _evaluate(conn, session, "document.hidden")
                fronts = []
                original = browser_cdp._Conn.call

                async def observe(client, method, *args, **kwargs):
                    if method == "Page.bringToFront":
                        fronts.append(method)
                    return await original(client, method, *args, **kwargs)

                monkeypatch.setattr(browser_cdp._Conn, "call", observe)
                await take_preview(env, preview, frame=frame)
                assert await _evaluate(conn, session, "document.hasFocus()")
            await operate(preview, secure=False)
            if manual:
                await release_preview(env, preview)
                assert len(fronts) == 1
                await conn.call("Target.activateTarget", {"targetId": other_id})
                assert await _evaluate(conn, session, "document.hidden")

            async def help_user(env, topic):
                [item] = (await env.ok(await env.get(f"/topics/{topic}/secure-inputs")))["items"]
                path = "/secure-inputs/" + item["id"]
                assert await env.ok(await env.get(preview)) == {"frame": None}
                env.client.headers["X-Hejo-Control"] = secrets.token_hex(32)
                await operate(path + "/screen", secure=True)
                if manual:
                    assert len(fronts) == 2
                    assert await _evaluate(conn, session, "document.hasFocus()")
                    assert await _evaluate(conn, other, "[taps, field.value, pane.scrollTop]") == [0, "", 0]
                [current] = [m for m in await messages(env, topic) if m["author_kind"] == "agent"]
                assert current["id"] == reply["id"] and current["completed_at"] is None
                assert await env.ok(await env.post(path, {"action": "done"})) == {"state": "done"}
                assert (await env.get(path + "/screen")).status_code == 404
                del env.client.headers["X-Hejo-Control"]

            args = {"mode": "screen", "label": "화면 도움"}
            assert await call("hejo_secure_input", args, help_user, binding=binding) == {"status": "done"}
            assert await env.ok(await env.get(preview)) == {"frame": None}
        frame = (await conn.call("Page.getFrameTree", {}, session))["frameTree"]["frame"]
        assert (frame["id"], frame["loaderId"]) == binding
        assert "sample!" not in caplog.text

    # gateway가 도구 반환 뒤 보낸 완료 이벤트가 원래 답에 반영돼야 한다.
    with closing(sqlite3.connect(db_path_for(root).as_uri() + "?mode=ro", uri=True)) as db:
        rows = db.execute(
            "SELECT d.id, d.state, m.id, m.text FROM deliveries d "
            "JOIN messages m ON m.id=d.reply_message_id AND m.delivery_id=d.id WHERE d.topic_id=?",
            (topic,),
        ).fetchall()
        assert rows == [(delivery, "done", reply["id"], "작업 재개")]


@async_test
async def test_preview_polling_keeps_help_alive_until_focus_returns(tmp_path, monkeypatch):
    """표시 전용 첫 화면부터 15초 넘게 조회한 뒤 같은 요청에서 입력하고 도구에 반환한다."""
    root = tmp_path / "hermes_root"
    root.mkdir(mode=0o700)
    monkeypatch.setenv("HERMES_HOME", str(root))
    monkeypatch.delenv("HERMES_DASHBOARD_SESSION_TOKEN", raising=False)
    html = HTML + b'<iframe id=popup sandbox srcdoc="<input>"></iframe>'
    async with existing_tab(html) as (conn, session, endpoint, binding):
        monkeypatch.setattr(browser_cdp, "cdp_url_for", lambda _: endpoint)

        async def help_user(env, topic):
            [item] = (await env.ok(await env.get(f"/topics/{topic}/secure-inputs")))["items"]
            path = "/secure-inputs/" + item["id"]
            screen = path + "/screen"
            env.client.headers["X-Hejo-Control"] = secrets.token_hex(32)
            assert await _evaluate(conn, session, "popup.focus(), document.activeElement===popup")

            # 실제 단절 한도(15초)를 넘기는 동안 소유자의 GET만으로 연결을 유지한다.
            for index in range(5):
                if index:
                    await asyncio.sleep(4)
                response = await env.get(screen)
                assert response.headers["cache-control"] == "no-store"
                frame = await env.ok(response)
                assert set(frame) == {"state", "origin", "png", "width", "height"}
                assert frame["state"] == "preview" and frame["origin"] == "https://example.com"
                assert frame["png"] and frame["width"] > 0 and frame["height"] > 0

            for rejected in (
                await env.post(screen, {"frame_id": secrets.token_hex(16), "text": "blocked"}),
                await env.post(path, {"action": "done"}),
            ):
                assert rejected.status_code == 409 and rejected.json()["error"]["code"] == "secure_input_stale"
            assert await _evaluate(conn, session, "popup.remove(), field.focus(), field.value===''")
            ready = await env.ok(await env.get(screen))
            body = {"frame_id": ready["frame_id"], "text": "resumed"}
            assert await env.ok(await env.post(screen, body)) == {"applied": True}
            assert await _evaluate(conn, session, "field.value==='resumed'")
            assert await env.ok(await env.post(path, {"action": "done"})) == {"state": "done"}
            assert (await env.get(screen)).status_code == 404

        async with gateway(root) as (call, env, topic):
            args = {"mode": "screen", "label": "화면 도움"}
            assert await call("hejo_secure_input", args, help_user, binding=binding) == {"status": "done"}
        frame = (await conn.call("Page.getFrameTree", {}, session))["frameTree"]["frame"]
        assert (frame["id"], frame["loaderId"]) == binding
