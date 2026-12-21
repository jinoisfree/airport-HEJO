"""84~86차 수락 시험이 함께 쓰는 실행기. 79차 격리 실행기 위에서 한 전달 안의 여러 카드를 차례로 다룬다.

단독으로 실행하지 않는다. 시험용 Chromium, 가짜 게이트웨이, 별도 도구 프로세스, 실제 플러그인 API를 쓴다.
"""
import asyncio
from contextlib import asynccontextmanager
import json
import multiprocessing
import os
from unittest.mock import patch

import secure_input_79 as harness

RESULT_KEYS = {"status", "length"}


class Flow:
    """대본 헤드. 작업 탭 증명 뒤 도구를 부르고, 앱 경로로 응답한 뒤 도구 결과를 받는다."""

    def __init__(self, env, pool, topic, folder, conn):
        self.env, self.pool, self.topic, self.folder, self.conn = env, pool, topic, folder, conn
        self.seq, self.count, self.pending, self.raws = 5, 0, None, []
        self.listing = f"/topics/{topic}/secure-inputs"

    @property
    def store(self):
        return self.env.runtime.service.secure_inputs

    async def cards(self):
        return (await self.env.ok(await self.env.get(self.listing)))["items"]

    async def request(self, args, tab, *, timeout=12):
        """증명과 도구 시작을 보내고 카드(없으면 None)를 돌려준다."""
        from test_secure_input_processes import _gateway
        from harness import wait_for

        assert self.pending is None, "앞 도구 결과를 먼저 받아야 한다"
        frame = (await self.conn.call("Page.getFrameTree", {}, tab))["frameTree"]["frame"]
        self.count += 1
        probe = dict(name="browser_exec", tool_id=f"probe{self.count}", args={"code": harness.PROBE})
        tool = dict(name="hejo_secure_input", tool_id=f"auth{self.count}", args=args)
        output = json.dumps(dict(success=True, exit_code=0, output=f"HEJO_TAB {frame['id']} {frame['loaderId']}\n"))
        self.pool.event(self.seq, "tool.start", probe)
        self.pool.event(self.seq + 1, "tool.complete", dict(probe, result=output, is_error=False))
        self.pool.event(self.seq + 2, "tool.start", tool)
        self.seq += 2
        ctx = multiprocessing.get_context("spawn")
        rx, tx = ctx.Pipe(duplex=False)
        process = ctx.Process(target=_gateway, args=(self.folder, self.pool.session, args, tx))
        process.start()
        tx.close()
        self.pending = tool, rx, process
        await wait_for(lambda: self.store.list(self.topic) or rx.poll(), timeout=timeout)
        cards = await self.cards()
        assert len(cards) <= 1
        return cards[0] if cards else None

    async def result(self, *, timeout=8):
        """도구 프로세스의 반환값을 받아 완료 이벤트를 보낸다."""
        from harness import wait_for

        tool, rx, process = self.pending
        try:
            await wait_for(rx.poll, timeout=timeout)
            pid, raw = rx.recv()
        finally:
            rx.close()
            await asyncio.to_thread(process.join, 4)
            if process.is_alive():
                process.terminate()
                await asyncio.to_thread(process.join, 3)
        assert process.exitcode == 0 and pid != os.getpid()
        self.pending = None
        answer = json.loads(raw)
        assert set(answer) <= RESULT_KEYS and (("length" in answer) == (answer["status"] == "entered")), answer
        self.raws.append(raw)
        self.pool.event(self.seq + 1, "tool.complete", dict(tool, result=raw, is_error=False))
        self.seq += 2
        return answer

    async def post(self, card, body, suffix=""):
        return await self.env.post(f"/secure-inputs/{card['id']}{suffix}", body)

    async def picture(self, card_id):
        return await self.env.get(f"/secure-inputs/{card_id}/picture")

    async def finish(self):
        self.pool.event(self.seq + 1, "message.complete", {"status": "complete", "text": "끝"})
        await self.env.idle()


@asynccontextmanager
async def stack(folder, endpoint, conn):
    """임시 HERMES_HOME에서 실제 플러그인과 가짜 게이트웨이를 세우고 헤드 전달 하나를 연다."""
    from hejo_app.head import browser_cdp
    from test_secure_input_processes import FakeHermes, GatewayRunner, HEAD, _Pool
    from harness import make_env, send, wait_for
    from head.test_acceptance_delegation import stage

    root = folder / "hermes_root"
    root.mkdir(mode=0o700)
    os.environ["HERMES_HOME"] = str(root)
    fake, pool = FakeHermes.with_team(), _Pool()
    fake.secure_input_listener = None
    runner = GatewayRunner(pool)
    fake.run_turn = runner.run_turn
    with patch.object(browser_cdp, "cdp_url_for", lambda profile: endpoint):
        async with make_env(root, fake=fake) as env:
            runner.secure_input_listener = fake.secure_input_listener
            _, topic = await stage(env)
            await send(env, topic, "기존 문자 카드 사용", [HEAD])
            await wait_for(lambda: pool.session is not None)
            flow = Flow(env, pool, topic, folder, conn)
            flow.root = root
            try:
                yield flow
            finally:
                if flow.pending is not None:
                    _, rx, process = flow.pending
                    rx.close()
                    process.terminate()
                    await asyncio.to_thread(process.join, 3)


def absent(root, *markers):
    """합성 표식이 임시 HERMES_HOME의 어느 파일에도 없는지 본다."""
    blobs = [file.read_bytes() for file in root.rglob("*") if file.is_file()]
    return all(str(marker).encode() not in blob for marker in markers for blob in blobs)


async def run(cases, conn, endpoint, port, browser, work):
    """경우마다 새 탭과 새 플러그인 환경에서 돌리고 결과를 한 줄씩 적는다."""
    failures = []
    for name, case in cases.items():
        folder = work / name
        folder.mkdir()
        target, tab = await harness.open_tab(conn, f"http://127.0.0.1:{port}/child", browser)

        async def js(code, tab=tab):
            return await browser._evaluate(conn, tab, code)

        try:
            async with stack(folder, endpoint, conn) as flow:
                await case(flow, tab, js, dict(target=target, endpoint=endpoint, port=port, conn=conn, browser=browser))
            print(name, "PASS", flush=True)
        except AssertionError as error:
            print(name, "FAIL", repr(error)[:300], flush=True)
            failures.append(name)
        finally:
            try:
                await conn.call("Target.closeTarget", {"targetId": target})
            except Exception:
                pass
    if failures:
        raise SystemExit("수락 기준 미충족: " + ", ".join(failures))


def main(cases):
    async def exercise(conn, endpoint, port, browser, work):
        await run(cases, conn, endpoint, port, browser, work)

    with patch.object(harness, "exercise", exercise):
        harness.main()
