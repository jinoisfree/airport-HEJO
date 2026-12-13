"""Swift 동의 시험이 전용 파이프로 시작하는 macOS 플러그인 측 프로세스."""

import ctypes as c
import json
import os
import platform
import re
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[2]))

from hejo_app.errors import ApiError
from hejo_app.studio.bridge import StudioBridge


def self_identity():
    system = c.CDLL(None)
    task = c.c_uint32.in_dll(system, "mach_task_self_")
    token = (c.c_uint32 * 8)()
    count = c.c_uint32(len(token))
    # mach/task_info.h의 TASK_AUDIT_TOKEN. 토큰 내부 필드는 해석하지 않는다.
    if system.task_info(task, 15, token, c.byref(count)) or count.value != len(token) or not any(token):
        raise RuntimeError("audit token")

    # 가상 환경의 실행 링크와 실제 서명된 프로세스 이미지가 다를 수 있다.
    executable = c.create_string_buffer(4096)
    if system.proc_pidpath(os.getpid(), executable, len(executable)) <= 0:
        raise RuntimeError("process image")
    signature = subprocess.run(
        ["/usr/bin/codesign", "-dvvv", "--arch", platform.machine(), os.fsdecode(executable.value)],
        check=True, capture_output=True, timeout=5,
    )
    match = re.search(rb"^CDHash=([0-9a-f]{40})$", signature.stderr, re.MULTILINE)
    if not match:
        raise RuntimeError("code signature")
    return {"token": bytes(token).hex(), "cdhash": match[1].decode("ascii")}


def main():
    base = Path(sys.argv[1])
    print(json.dumps(self_identity()), flush=True)
    helper = json.loads(sys.stdin.readline())
    pin = (bytes.fromhex(helper["token"]), helper["cdhash"])
    bridge = StudioBridge(base, lambda _: False, lambda _: None, consent_pin=pin)
    request = ("atlas", "connections", dict(service="calendar", scopes=["read"], revision=2))
    mode = helper["mode"]
    if mode == "valid":
        if bridge.consent(*request) is not True:
            return False
    elif mode != "reject":
        return False
    try:
        bridge.consent(*request)
    except ApiError as error:
        return error.status == 403 or (mode == "reject" and error.status == 503)
    except (BrokenPipeError, ConnectionResetError, ConnectionAbortedError):
        return mode == "reject"
    return False


if __name__ == "__main__":
    try:
        passed = main()
    except Exception as error:
        # 입력과 경로가 오류 메시지에 담길 수 있어 예외 종류만 알린다.
        print(type(error).__name__, file=sys.stderr)
        passed = False
    sys.exit(0 if passed else 1)
