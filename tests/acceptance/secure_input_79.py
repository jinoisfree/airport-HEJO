"""79차 수락 시험. 시험용 Chromium과 가짜 게이트웨이, 별도 등록 도구 프로세스 및 실제 플러그인 API.

HEJO_TEST_BROWSER를 시험 전용 실행 파일로 지정하고 저장소 최상위에서
plugin/.venv/bin/python -I -B tests/acceptance/secure_input_79.py 로 실행한다.
"""
import asyncio
import json
import multiprocessing
import os
from pathlib import Path
import secrets
import sys
from tempfile import TemporaryDirectory
from unittest.mock import patch

PLUGIN = Path(__file__).resolve().parents[2] / "plugin"
PROBE = 'f = cdp("Page.getFrameTree")["frameTree"]["frame"]\nprint("HEJO_TAB", f["id"], f["loaderId"])'
# 상태, HTTP, API 코드, 의도한 탭 입력 횟수, 다른 탭 입력 횟수
EXPECTED = {
    "single": ("entered", 200, "entered", 1, 0),
    "focus_moved": ("failed", 409, "secure_input_stale", 0, 0),
    "too_long": ("failed", 409, "secure_input_rejected", 0, 0),
    "blocked": ("unconfirmed", 409, "secure_input_unconfirmed", 0, 0),
    "lost_reply": ("unconfirmed", 409, "secure_input_unconfirmed", 1, 0),
    "same_origin": ("entered", 200, "entered", 1, 0),
    "no_proof": ("failed", None, None, 0, 0),
    "wrong_document": ("failed", None, None, 0, 0),
}


async def open_tab(conn, url, browser):
    target = (await conn.call("Target.createTarget", {"url": url}))["targetId"]
    tab = (await conn.call("Target.attachToTarget", {"targetId": target, "flatten": True}))["sessionId"]
    async with asyncio.timeout(5):
        while not await browser._evaluate(conn, tab, "document.readyState==='complete' && !!window.counts"):
            await asyncio.sleep(.02)
    assert await browser._evaluate(conn, tab, "recipient.focus(),document.activeElement===recipient")
    return target, tab


async def run_case(case, conn, endpoint, tabs, browser, folder):
    from hejo_app.head import browser_cdp
    from test_secure_input_processes import FakeHermes, GatewayRunner, HEAD, _Pool, _gateway
    from harness import make_env, send, wait_for
    from head.test_acceptance_delegation import stage

    root = folder / "hermes_root"
    root.mkdir(mode=0o700)
    os.environ["HERMES_HOME"] = str(root)
    for tab in tabs:
        assert await browser._evaluate(conn, tab, "recipient.removeAttribute('maxlength'),"
                                        "recipient.value='',counts.recipient=0,recipient.focus(),"
                                        "document.activeElement===recipient")
    if case == "too_long":
        await browser._evaluate(conn, tabs[0], "recipient.maxLength=1,true")
    if case == "blocked":
        await browser._evaluate(conn, tabs[0], "recipient.addEventListener('beforeinput',"
                                "e=>e.preventDefault(),{once:true}),true")

    # 시작과 완료는 공개 프레임 대역이다. 주소나 문서 본문을 도구 출력에 싣지 않는다.
    frame = (await conn.call("Page.getFrameTree", {}, tabs[0]))["frameTree"]["frame"]
    loader = frame["loaderId"] if case != "wrong_document" else "F" * 32
    output = f"HEJO_TAB {frame['id']} {loader}\n"
    probe = dict(name="browser_exec", tool_id="probe", args={"code": PROBE})
    args = {"mode": "text", "label": "시험"}
    tool = dict(name="hejo_secure_input", tool_id="submit", args=args)
    fake, pool = FakeHermes.with_team(), _Pool()
    fake.secure_input_listener = None
    runner = GatewayRunner(pool)
    fake.run_turn = runner.run_turn
    marker = "sample" + secrets.token_hex(4)
    with patch.object(browser_cdp, "cdp_url_for", lambda profile: endpoint):
        async with make_env(root, fake=fake) as env:
            runner.secure_input_listener = fake.secure_input_listener
            _, topic = await stage(env)
            await send(env, topic, "기존 문자 카드 사용", [HEAD])
            await wait_for(lambda: pool.session is not None)
            seq = 5
            if case != "no_proof":
                result = json.dumps(dict(success=True, exit_code=0, output=output))
                pool.event(seq, "tool.start", probe)
                pool.event(seq + 1, "tool.complete", dict(probe, result=result, is_error=False))
                seq += 2
            pool.event(seq, "tool.start", tool)
            ctx = multiprocessing.get_context("spawn")
            rx, tx = ctx.Pipe(duplex=False)
            process = ctx.Process(target=_gateway, args=(folder, pool.session, args, tx))
            process.start()
            tx.close()
            status = code = None
            listing = f"/topics/{topic}/secure-inputs"
            try:
                await wait_for(lambda: env.runtime.service.secure_inputs.list(topic) or rx.poll(), timeout=10)
                cards = (await env.ok(await env.get(listing)))["items"]
                if cards:
                    [card] = cards
                    path = f"/secure-inputs/{card['id']}"
                    if case in ("no_proof", "wrong_document"):
                        # 잘못 발급한 카드에는 입력하지 않는다.
                        await env.ok(await env.post(path + "/cancel", {}))
                    else:
                        if case == "focus_moved":
                            assert await browser._evaluate(conn, tabs[0], "other.focus(),document.activeElement===other")
                        original = browser_cdp._Conn.call

                        async def drop_reply(client, method, *a, **kw):
                            response = await original(client, method, *a, **kw)
                            # 80차부터 요소에 직접 전달해도 실제 합성 값을 보낸 응답만 잃는다.
                            if marker in json.dumps([a, kw]):
                                raise ConnectionError("synthetic reply loss")
                            return response

                        with patch.object(browser_cdp._Conn, "call", drop_reply if case == "lost_reply" else original):
                            response = await env.post(path, {"value": marker})
                        assert marker not in response.text
                        status = response.status_code
                        body = response.json()
                        code = body.get("state") if status == 200 else body["error"]["code"]
                        assert (await env.post(path, {"value": marker})).status_code == 404
                await wait_for(rx.poll, timeout=6)
                pid, raw = rx.recv()
                assert pid != os.getpid() and marker not in raw and marker not in repr(cards)
                answer = json.loads(raw)
                assert set(answer) == ({"status", "length"} if answer["status"] == "entered" else {"status"})
                if answer["status"] == "entered":
                    assert answer["length"] == len(marker)
                assert not (await env.ok(await env.get(listing)))["items"]
                pool.event(seq + 1, "tool.complete", dict(tool, result=raw, is_error=False))
                pool.event(seq + 2, "message.complete", {"status": "complete", "text": "끝"})
                await env.idle()
            finally:
                rx.close()
                await asyncio.to_thread(process.join, 3)
                if process.is_alive():
                    process.terminate()
                    await asyncio.to_thread(process.join, 3)
                assert process.exitcode == 0
    events = [await browser._evaluate(conn, tab, "counts.recipient") for tab in tabs]
    for tab in tabs:
        assert await browser._evaluate(conn, tab, "counts.other===0")
    assert all(marker.encode() not in file.read_bytes() for file in root.rglob("*") if file.is_file())
    return answer["status"], status, code, events[0], sum(events[1:])


async def exercise(conn, endpoint, port, browser, work):
    import httpx
    url = f"http://127.0.0.1:{port}/child"
    target, session = await open_tab(conn, url, browser)
    targets = {target: session}
    failures = []
    for case, expected in EXPECTED.items():
        if case == "same_origin":
            target, session = await open_tab(conn, url, browser)
            targets[target] = session
        # 두 탭은 주소와 입력칸이 같다. 목록의 첫 탭이 아닌 쪽을 작업 탭으로 지정한다.
        async with httpx.AsyncClient(trust_env=False) as client:
            pages = (await client.get(endpoint + "/json/list")).raise_for_status().json()
        tabs = [targets[p["id"]] for p in reversed(pages) if p["id"] in targets]
        assert len(tabs) == len(targets)
        folder = work / case
        folder.mkdir()
        actual = await run_case(case, conn, endpoint, tabs, browser, folder)
        print(case, "PASS" if actual == expected else "FAIL", actual, flush=True)
        if actual != expected:
            failures.append(case)
    if failures:
        raise SystemExit("수락 기준 미충족: " + ", ".join(failures))


def main():
    if not __debug__:
        raise RuntimeError("수락 시험에는 assert가 필요합니다.")
    with TemporaryDirectory(dir="/tmp") as temp:
        work = Path(temp).resolve()
        home = work / "home"
        home.mkdir(mode=0o700)
        os.environ.update(HOME=str(home), USERPROFILE=str(home), HERMES_HOME=str(home), TMPDIR=str(work))
        for name in ("HEJO_HERMES_AGENT_DIR", "BROWSER_CDP_URL", "HERMES_DASHBOARD_SESSION_TOKEN"):
            os.environ.pop(name, None)
        sys.path[:0] = [str(PLUGIN), str(PLUGIN / "tests")]
        import home_guard
        home_guard.install()
        import test_secure_input_browser as browser

        completed = False

        async def scenario(conn, endpoint, port):
            nonlocal completed
            await exercise(conn, endpoint, port, browser, work)
            completed = True

        try:
            with patch.object(browser, "_exercise", scenario):
                browser.test_secure_input_only_once_in_focused_cross_site_frame()
            assert completed, "브라우저가 수락 시험을 실행하지 않았습니다."
        finally:
            home_guard.assert_clean()


if __name__ == "__main__":
    main()
