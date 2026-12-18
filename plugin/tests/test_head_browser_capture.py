"""실제 EGO 세션 없이 표준 입력 스크립트와 자식 프로세스 경계를 함께 시험한다."""

import asyncio
import base64
import sys

import pytest

from hejo_app.head import browser_capture

SPACE = "HEJO-" + "ab" * 16
JPEG = b"\xff\xd8\xfftest\xff\xd9"
_SPAWN = asyncio.create_subprocess_exec

_NODE = """
import { readFileSync } from "node:fs";
import assert from "node:assert/strict";
console.log = console.error;
const mode = process.argv[1];
const name = process.argv[2];
let used = 0, captured = 0;
const entry = {name, id: 1, ownership: "agent"};
if (mode === "other") entry.name += "x";
if (mode === "user") entry.ownership = "user";
if (mode === "handoff") entry.ownership = "agentDelegatedToUser";
const listTaskSpaces = async () => mode === "duplicate" ? [entry, entry] : [entry];
const page = {
  label: mode === "missing" ? "p2" : "p1",
  spaceId: 1,
  openedBy: mode === "manual" ? "unknown" : "agent",
  async cdp(method, options) {
    captured++;
    if (mode === "takeover") entry.ownership = "agentDelegatedToUser";
    assert.equal(method, "Page.captureScreenshot");
    assert.equal(options.format, "jpeg");
    assert.equal(options.captureBeyondViewport, false);
    return {data: Buffer.from([255,216,255,116,101,115,116,255,217]).toString("base64")};
  },
};
const useTaskSpace = async requested => {
  used++;
  assert.equal(requested, name);
  return {...entry, spaceId: mode === "replaced" ? 2 : 1,
          tabs: async () => [{...page, page}]};
};
const AsyncFunction = (async () => {}).constructor;
await new AsyncFunction("listTaskSpaces", "useTaskSpace", readFileSync(0, "utf8"))(
    listTaskSpaces, useTaskSpace);
assert.equal(used, ["other","duplicate","user","handoff"].includes(mode) ? 0 : 1);
assert.equal(captured, ["ok", "takeover"].includes(mode) ? 1 : 0);
console.log("[status line]");
"""


@pytest.mark.parametrize("mode", ["ok", "other", "duplicate", "user", "handoff", "takeover", "missing", "manual", "replaced"])
def test_only_existing_agent_p1(monkeypatch, mode):
    processes = []

    async def fake_cli(*cmd, **kwargs):
        assert cmd == ("ego-browser", "nodejs")
        assert kwargs["stderr"] == asyncio.subprocess.STDOUT
        proc = await _SPAWN("node", "--input-type=module", "-e", _NODE, mode, SPACE, **kwargs)
        processes.append(proc)
        return proc

    monkeypatch.setattr(asyncio, "create_subprocess_exec", fake_cli)
    assert asyncio.run(browser_capture.capture(SPACE)) == (JPEG if mode == "ok" else None)
    assert [proc.returncode for proc in processes] == [0]


def test_invalid_space_never_starts_cli(monkeypatch):
    monkeypatch.setattr(asyncio, "create_subprocess_exec", lambda *a, **kw: pytest.fail("unexpected CLI"))
    for space in ("", SPACE.upper(), SPACE + "\n", SPACE[:-1], "p1", SPACE + "'"):
        assert asyncio.run(browser_capture.capture(space)) is None


@pytest.mark.parametrize("size", [512 * 1024, 512 * 1024 + 1])
def test_decoded_limit(monkeypatch, size):
    data = b"\xff\xd8\xff" + bytes(size - 5) + b"\xff\xd9"
    monkeypatch.setattr(browser_capture.secrets, "token_hex", lambda n: "result")

    async def run(script):
        return b"result:" + base64.b64encode(data) + b"\n"

    monkeypatch.setattr(browser_capture, "_run", run)
    assert asyncio.run(browser_capture.capture(SPACE)) == (data if size == 512 * 1024 else None)


@pytest.mark.parametrize("output", [
    b"result:!", b"result:" + base64.b64encode(b"bad"),
    b"result:" + base64.b64encode(JPEG[:-1]), b"[title]\nresult:" + base64.b64encode(JPEG),
])
def test_bad_frame_or_title_is_ignored(monkeypatch, output):
    async def run(script):
        return output

    monkeypatch.setattr(browser_capture.secrets, "token_hex", lambda n: "result")
    monkeypatch.setattr(browser_capture, "_run", run)
    assert asyncio.run(browser_capture.capture(SPACE)) is None


@pytest.mark.parametrize("mode", ["cancel", "timeout", "overflow"])
def test_child_reaped(monkeypatch, mode):
    async def exercise():
        started = asyncio.Event()
        children = []

        async def fake_cli(*cmd, **kwargs):
            code = "import time; time.sleep(15)"
            if mode == "overflow":
                code = "import sys; sys.stdout.buffer.write(bytes(2**22)); " + code
            proc = await _SPAWN(sys.executable, "-I", "-c", code, **kwargs)
            children.append(proc)
            started.set()
            return proc

        monkeypatch.setattr(asyncio, "create_subprocess_exec", fake_cli)
        if mode == "timeout":
            monkeypatch.setattr(browser_capture, "_TIMEOUT", 0.3)
        request = asyncio.create_task(browser_capture.capture(SPACE))
        await asyncio.wait_for(started.wait(), 2)
        if mode == "cancel":
            request.cancel()
            with pytest.raises(asyncio.CancelledError):
                await request
        else:
            assert await asyncio.wait_for(request, 2) is None
        assert children[0].returncode < 0

    asyncio.run(exercise())
