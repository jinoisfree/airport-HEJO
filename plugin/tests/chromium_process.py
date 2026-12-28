"""시험용 Chromium을 띄우는 유일한 곳. 시험이 어떻게 끝나도 브라우저가 남지 않게 한다.

브라우저는 `--remote-debugging-pipe`로 fd 3을 읽고, 그 파이프의 쓰기 끝은 시험 프로세스만 갖는다. 시험이 SIGTERM이나
SIGKILL로 끝나 정리 코드가 돌지 못해도 운영체제가 파이프를 닫고, 브라우저는 그것을 보고 자식까지 스스로 끝낸다.
파이프로는 아무 명령도 보내지 않는다. 시험의 DevTools 연결은 `--remote-debugging-port`를 그대로 쓴다.

`exec` 없는 `os.fork`(multiprocessing의 fork 방식 포함)로 만든 자식은 쓰기 끝을 함께 가지므로, 그 자식이 끝날 때까지 브라우저가 남는다.
"""

from __future__ import annotations

import os
import signal
import subprocess
from contextlib import contextmanager
from typing import Iterator

_CLOSE_SECONDS = 5


@contextmanager
def running(args: list[str], env: dict[str, str]) -> Iterator[subprocess.Popen]:
    """`args`(실행 파일과 인자)로 브라우저를 띄운다. `pid`는 브라우저 본체의 것이고, 나갈 때 자식까지 끝낸다."""
    # 자식에서만 stdin을 fd 3으로 옮긴다. 응답을 쓰는 fd 4는 버린다. exec이므로 PID가 바뀌지 않는다.
    command = ["/bin/sh", "-c", 'exec 3<&0 4>/dev/null </dev/null; exec "$@"', "chromium",
               args[0], "--remote-debugging-pipe", *args[1:]]
    with subprocess.Popen(command, env=env, start_new_session=True, stdin=subprocess.PIPE,
                          stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL) as proc:
        try:
            yield proc
        finally:
            proc.stdin.close()  # 시험이 강제로 끝났을 때와 같은 길로 끝낸다.
            try:
                proc.wait(timeout=_CLOSE_SECONDS)
            except subprocess.TimeoutExpired:
                _kill_group(proc)
                proc.wait(timeout=_CLOSE_SECONDS)


def _kill_group(proc: subprocess.Popen) -> None:
    """멈춘 브라우저를 끝낸다. 본체를 아직 거두지 않았으므로 그룹 번호가 다른 프로세스에 다시 쓰일 수 없다."""
    try:
        os.killpg(proc.pid, signal.SIGKILL)
    except ProcessLookupError:
        pass
    except PermissionError:
        # macOS에서는 이미 종료된 그룹도 EPERM을 반환할 수 있다.
        if proc.poll() is None:
            raise
