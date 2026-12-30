"""서명된 서버 도우미와 단발 통신. 입력은 숫자만, 그림은 표준 출력 파이프에서만 읽는다."""

import asyncio
import json
import os
import stat
import subprocess
from contextlib import suppress
from pathlib import Path

from ..hermes_gateway import _unique_fields
from .browser_cdp import _jpeg

HELPER = Path("/Applications/HejoScreenPreview.app/Contents/MacOS/HejoScreenPreview")
_LIMIT = 512 * 1024 + 1024
_ENV = {"PATH": "/usr/bin:/bin"}


def installed():
    return HELPER.exists()


def _trusted():
    # 프로필의 도구 경로나 환경 변수로 실행 파일을 고르게 하지 않는다.
    if HELPER.resolve(strict=True) != HELPER:
        return False
    # /Applications 자체는 관리자 그룹에 쓰기를 허용한다. 번들 안에는 그룹 쓰기도 금지한다.
    if HELPER.parents[3].stat().st_mode & 0o002:
        return False
    for path in (HELPER, *HELPER.parents[:3]):
        info = path.lstat()
        if info.st_uid not in (0, os.geteuid()) or info.st_mode & 0o022:
            return False
    return stat.S_ISREG(HELPER.stat().st_mode) and os.access(HELPER, os.X_OK)


def sensitive():
    """민감하면 True, 아니면 False, 확인하지 못했으면 None. 도구 훅의 스레드에서 부르며 화면을 찍지 않는다."""
    try:
        if _trusted():
            reply = subprocess.run([str(HELPER)], input=b'{"probe":true}', stdout=subprocess.PIPE,
                                   stderr=subprocess.DEVNULL, timeout=1, env=_ENV, check=True)
            status = json.loads(reply.stdout, object_pairs_hook=_unique_fields)
            if checked(status):
                return status["sensitive"]
    except (OSError, ValueError, subprocess.SubprocessError, RuntimeError):
        pass
    return None


async def capture(location):
    if not _trusted():
        return None
    process = await asyncio.create_subprocess_exec(
        str(HELPER), stdin=asyncio.subprocess.PIPE, stdout=asyncio.subprocess.PIPE,
        stderr=asyncio.subprocess.DEVNULL, env=_ENV, limit=_LIMIT)
    try:
        process.stdin.write(json.dumps(location or {}).encode("ascii"))
        process.stdin.close()
        data = await process.stdout.readline()
        if len(data) > _LIMIT or await process.stdout.read(1) or await process.wait() != 0:
            return None
        return json.loads(data, object_pairs_hook=_unique_fields)
    finally:
        if process.returncode is None:
            with suppress(ProcessLookupError):
                process.kill()
            await process.wait()


def checked(data):
    """도우미가 화면 상태를 답했는가. null은 확인하지 못했다는 답이다."""
    return isinstance(data, dict) and "sensitive" in data and type(data["sensitive"]) in (bool, type(None))


def decode(data, motion):
    if not checked(data):
        return None
    frame = data.get("frame")
    if (data.get("blocked") is not False or not isinstance(frame, str) or len(frame) > 512 * 1024
            or _jpeg(frame) is None):
        return None
    point = data.get("pointer")
    keys = {"x", "y", "from_x", "from_y"} if motion.kind == "drag" else {"x", "y"}
    if (not motion.location or not isinstance(point, dict) or point.keys() != keys
            or not all(type(v) in (int, float) and 0 <= v <= 1 for v in point.values())):
        point = None
    return dict(state="visible", frame=frame, motion=motion.kind, step=motion.step, pointer=point)
