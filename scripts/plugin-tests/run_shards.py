"""플러그인 시험을 파일 단위로 나눠 동시에 돌리고, 빠진 시험이 없는지 대조한다.

scripts/test-plugin.sh가 plugin/.venv의 파이썬으로 부른다. 직접 부르지 않는다.
따로 모은 전체 시험 이름과 실제로 끝난 시험 이름이 하나라도 다르면 실패로 끝낸다.

종료 코드: 0 모두 통과, 1 시험 실패 또는 시험 누락, 4 도중 중단(결과 없음).
"""
from __future__ import annotations

import argparse
import collections
import concurrent.futures
import json
import os
import re
import select
import signal
import subprocess
import sys
import threading
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
PLUGIN = ROOT / "plugin"
GROUPS_PER_JOB = 3  # 묶음을 동시 실행 수보다 잘게 나눠, 먼저 끝난 자리가 남은 묶음을 가져가게 한다.
GROUP_TIMEOUT = 900
HEARTBEAT_TIMEOUT = 30  # 보내는 쪽은 5초마다 한 줄을 쓴다.
# 불러올 때마다 새 UUID로 이름을 짓는 시험이 있어, 이름을 대조할 때는 UUID를 같은 글자로 바꾼다.
UUID = re.compile(r"[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}")
OUTCOMES = {"passed": "통과", "failed": "실패", "error": "오류", "skipped": "건너뜀",
            "xfailed": "예상된 실패", "xpassed": "예상 밖 통과"}


def child(out: str, args: list[str]) -> int:
    import pytest

    record: dict = {"collected": [], "finished": [], "counts": {}}

    class Recorder:
        def pytest_collection_finish(self, session):
            record["collected"] = [item.nodeid for item in session.items]

        def pytest_runtest_logfinish(self, nodeid):
            record["finished"].append(nodeid)

        def pytest_unconfigure(self, config):
            reporter = config.pluginmanager.get_plugin("terminalreporter")
            if reporter:
                record["counts"] = {key: len(reporter.stats.get(key, [])) for key in OUTCOMES}

    sys.path[0] = str(PLUGIN)  # `python -m pytest`를 plugin/에서 부른 것과 같게 한다.
    code = int(pytest.main(args, plugins=[Recorder()]))
    Path(out).write_text(json.dumps(record), encoding="utf-8")
    return code


class Pool:
    """시험 프로세스를 띄우고, 중단하면 모두 끝낸다."""

    def __init__(self, work: Path):
        self.work = work
        self.lock = threading.Lock()
        self.running: set[subprocess.Popen] = set()
        self.reason = ""

    def abort(self, reason: str) -> None:
        with self.lock:
            self.reason = self.reason or reason
            for process in self.running:
                kill(process)

    def run(self, name: str, args: list[str]) -> dict:
        temp = self.work / "t" / name  # 유닉스 소켓 경로 길이 제한 때문에 짧게 둔다.
        temp.mkdir(parents=True)
        out, log = self.work / f"{name}.json", self.work / f"{name}.log"
        with log.open("wb") as stream:
            with self.lock:
                if self.reason:
                    return {}
                process = subprocess.Popen(
                    [sys.executable, __file__, "--child", str(out), *args], cwd=PLUGIN,
                    env={**os.environ, "TMPDIR": f"{temp}/"}, stdin=subprocess.DEVNULL,
                    stdout=stream, stderr=subprocess.STDOUT, start_new_session=True)
                self.running.add(process)
            note = ""
            try:
                process.wait(GROUP_TIMEOUT)
            except subprocess.TimeoutExpired:
                note = f"\n{GROUP_TIMEOUT}초 안에 끝나지 않아 멈췄다: {' '.join(args)}\n"
            with self.lock:
                kill(process)  # 끝난 시험이 남긴 하위 프로세스도 정리한다.
                self.running.discard(process)
            code = process.wait()
        try:
            record = json.loads(out.read_text(encoding="utf-8"))
        except (OSError, ValueError):
            record = {"collected": [], "finished": [], "counts": {}}
            note = note or f"\n시험 프로세스가 결과를 남기지 못하고 종료 코드 {code}로 끝났다.\n"
        return {**record, "code": code, "log": log.read_text(encoding="utf-8", errors="replace") + note}


def kill(process: subprocess.Popen) -> None:
    try:
        os.killpg(process.pid, signal.SIGKILL)
    except (ProcessLookupError, PermissionError):
        pass


def watch_sender(pool: Pool) -> None:
    """시험을 맡긴 컴퓨터가 사라지면 멈춘다. 잠들었다 깨어난 경우도 여기서 걸린다."""
    while True:
        ready, _, _ = select.select([0], [], [], HEARTBEAT_TIMEOUT)
        if not ready or not os.read(0, 4096):
            pool.abort("시험을 맡긴 컴퓨터와 연결이 끊겼다")
            return


def split(files: list[Path], groups: int) -> list[list[str]]:
    """큰 파일부터 가장 가벼운 묶음에 넣는다."""
    loads: list[tuple[int, list[str]]] = [(0, []) for _ in range(min(groups, len(files)))]
    for size, name in sorted(((file.stat().st_size, str(file.relative_to(PLUGIN))) for file in files), reverse=True):
        index = min(range(len(loads)), key=lambda i: loads[i][0])
        loads[index] = (loads[index][0] + size, [*loads[index][1], name])
    return [names for _, names in loads]


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--work", type=Path, required=True)
    parser.add_argument("--jobs", type=int, required=True)
    parser.add_argument("--watch-stdin", action="store_true")
    options = parser.parse_args()

    started = time.monotonic()
    pool = Pool(options.work)
    for number in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
        signal.signal(number, lambda *_: threading.Thread(target=pool.abort, args=("중단 요청을 받았다",)).start())
    if options.watch_stdin:
        threading.Thread(target=watch_sender, args=(pool,), daemon=True).start()

    files = [*(PLUGIN / "tests").rglob("test_*.py"), *(PLUGIN / "tests").rglob("*_test.py")]
    groups = split(sorted(set(files)), options.jobs * GROUPS_PER_JOB)
    results = []
    with concurrent.futures.ThreadPoolExecutor(options.jobs) as executor:
        listing = executor.submit(pool.run, "all", ["--collect-only", "-q", "tests"])
        futures = [executor.submit(pool.run, str(i), ["-q", "-rs", *names]) for i, names in enumerate(groups)]
        for done, future in enumerate(concurrent.futures.as_completed(futures), 1):
            results.append(future.result())
            if not pool.reason and (done % 6 == 0 or done == len(futures)):
                print(f"test-plugin: 묶음 {done}/{len(futures)} 끝남", file=sys.stderr, flush=True)
        whole = listing.result()
    if pool.reason:
        print(f"test-plugin: {pool.reason}. 결과를 버린다.", file=sys.stderr, flush=True)
        return 4

    broken = [r for r in results if r["code"] not in (0, 5)]  # 5: 고를 시험이 없는 파일뿐인 묶음
    for result in broken:
        print(result["log"])
    if whole["code"] != 0:
        print(whole["log"])
    for line in sorted({l for r in results for l in r["log"].splitlines() if l.startswith("SKIPPED ")}):
        print(line)

    expected = collections.Counter(UUID.sub("<uuid>", name) for name in whole["collected"])
    finished = collections.Counter(UUID.sub("<uuid>", name) for r in results for name in r["finished"])
    missing, extra = expected - finished, finished - expected
    for label, names in (("실행되지 않은 시험", missing), ("목록에 없거나 두 번 돈 시험", extra)):
        if names:
            print(f"{label} {names.total()}개:")
            print("\n".join(f"  {name}" for name in sorted(names)[:50]))

    counts = collections.Counter()
    for result in results:
        counts.update(result["counts"])
    summary = " · ".join(f"{label} {counts[key]}" for key, label in OUTCOMES.items() if counts[key] or key in ("passed", "failed"))
    ok = not (broken or missing or extra) and whole["code"] == 0 and expected.total() > 0
    print(f"{'모두 통과' if ok else '실패'}: {summary} | 전체 {expected.total()}개 중 {finished.total()}개 실행 "
          f"| {time.monotonic() - started:.0f}초, 동시 {options.jobs}개")
    return 0 if ok else 1


if __name__ == "__main__":
    if sys.argv[1:2] == ["--child"]:
        sys.exit(child(sys.argv[2], sys.argv[3:]))
    sys.exit(main())
