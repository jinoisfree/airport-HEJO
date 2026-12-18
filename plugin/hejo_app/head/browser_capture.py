"""전달 전용 EGO Lite 작업 공간의 현재 화면만 메모리로 읽는다."""

import asyncio
import base64
import json
import os
import re
import secrets
import signal
from contextlib import suppress
from pathlib import Path

MAX_FRAME_BYTES = 512 * 1024
_MAX_BASE64 = 4 * ((MAX_FRAME_BYTES + 2) // 3)
_MAX_OUTPUT = _MAX_BASE64 + 16 * 1024  # CLI가 덧붙이는 상태 줄 포함
_TIMEOUT = 4.0
_BRIDGE = Path(__file__).with_name("browser_bridge.js")


async def _run(script: bytes) -> bytes:
    proc = await asyncio.create_subprocess_exec(
        "ego-browser", "nodejs", stdin=asyncio.subprocess.PIPE,
        # CLI의 console.log는 stderr로 전달된다. 양쪽 모두 같은 한도 안에서 읽는다.
        stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.STDOUT,
        start_new_session=True,
    )
    try:
        proc.stdin.write(script)
        await proc.stdin.drain()
        proc.stdin.close()
        try:
            await proc.stdout.readexactly(_MAX_OUTPUT + 1)
        except asyncio.IncompleteReadError as eof:
            return eof.partial if await proc.wait() == 0 else b""
        return b""
    finally:
        if proc.returncode is None:
            with suppress(ProcessLookupError):
                os.killpg(proc.pid, signal.SIGKILL)
            # 한도 초과로 읽기를 중단한 경우 파이프가 가득 차 있을 수 있다.
            while await proc.stdout.read(64 * 1024):
                pass
            await proc.wait()


async def capture(space: str) -> bytes | None:
    if not isinstance(space, str) or not re.fullmatch(r"HEJO-[0-9a-f]{32}", space):
        return None
    # CLI 상태 줄에 포함되는 임의 페이지 제목과 이번 호출의 결과를 구별한다.
    marker = secrets.token_hex(16) + ":"
    args = json.dumps([space, marker, _MAX_BASE64])
    try:
        script = f"const [spaceName, marker, maxLength] = {args};\n".encode() + _BRIDGE.read_bytes()
        async with asyncio.timeout(_TIMEOUT):
            output = await _run(script)
        line = output.partition(b"\n")[0]
        if not line.startswith(marker.encode()):
            return None
        frame = base64.b64decode(line[len(marker):], validate=True)
    except (OSError, TimeoutError, ValueError):
        return None
    if len(frame) > MAX_FRAME_BYTES or not frame.startswith(b"\xff\xd8\xff") or not frame.endswith(b"\xff\xd9"):
        return None
    return frame
