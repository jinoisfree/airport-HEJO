"""시험용 브라우저가 시험이 어떻게 끝나도 남지 않는지 본다(`chromium_process`).

가짜 브라우저 시험은 늘 돌고, 실제 브라우저 시험은 HEJO_TEST_BROWSER를 지정했을 때만 돈다.
"""

from __future__ import annotations

import ast
import os
import re
import shlex
import signal
import subprocess
import sys
import time
from contextlib import contextmanager, suppress
from pathlib import Path
from tempfile import TemporaryDirectory
from typing import Callable, NamedTuple

import pytest

import chromium_process
from test_secure_input_browser import _browser, _executable

ROOT = Path(__file__).resolve().parents[2]
READY_SECONDS, EXIT_SECONDS, GONE_SECONDS = 60, 30, 30
# 종료 방식 → 자식 pytest의 종료 코드
ENDINGS = {"pass": 0, "fail": 1, "SIGINT": 2, "SIGTERM": -signal.SIGTERM, "SIGKILL": -signal.SIGKILL}
BESIDE = "beside"  # 옆에 띄워 두는 다른 브라우저의 폴더

CHILD = """\
import signal, sys
from pathlib import Path

signal.signal(signal.SIGINT, signal.default_int_handler)  # SIGINT를 무시하도록 물려받았어도 중단되게 한다
import home_guard
home_guard.install()
import {module}


def test_child():
    with {call}:
        assert sys.stdin.read() != "fail"  # 바깥 시험이 사라져도 입력이 닫혀 끝난다
"""

FAKE = """\
import os, subprocess, sys, time

owner, stuck = os.getppid(), "--stuck" in sys.argv
child = os.fork() if stuck else subprocess.Popen(["/bin/sh", "-c", "read end"], stdin=subprocess.PIPE)
if child:
    profile = next(arg.partition("=")[2] for arg in sys.argv if arg.startswith("--user-data-dir="))
    os.makedirs(profile)
    with open(profile + "/DevToolsActivePort", "w") as file:
        file.write("1\\n/devtools/browser/fake")
if stuck:  # 본체와 자식 모두 파이프를 보지 않는다. 바깥 시험이 사라지면 끝난다
    for _ in range(600):
        os.kill(owner, 0)
        time.sleep(0.1)
elif "--remote-debugging-pipe" in sys.argv:
    while os.read(3, 4096):
        pass
else:  # 실제 브라우저처럼 인자가 없으면 파이프를 보지 않는다
    time.sleep(60)
"""


# -- 프로세스 찾기 -------------------------------------------------------------------------------------------------
class Process(NamedTuple):
    pid: int
    start: str
    owner: str   # 시험 폴더 바로 아래의 폴더 이름(종료 방식 또는 BESIDE)
    main: bool   # 그 폴더의 프로필로 뜬 브라우저 본체


def _ps(*options: str) -> list[str]:
    return subprocess.run(["/bin/ps", *options], env={"LC_ALL": "C", "TZ": "UTC"}, stdin=subprocess.DEVNULL,
                          capture_output=True, text=True, errors="replace", timeout=20).stdout.splitlines()


class Processes:
    """`root` 아래 폴더로 띄운 프로세스를 폴더 이름, 자손, 그룹으로 찾는다. 한 번 찾은 것은 부모가 끝나도 기억한다."""

    def __init__(self, root: Path) -> None:
        self._root = root
        self._seen: dict[tuple[int, str], str] = {}

    def _rows(self) -> list[tuple[int, int, int, str, str, bool]]:
        """`ps` 원문에는 환경 변수가 있으므로 이 함수 밖으로 내보내지 않는다. 예외에도 싣지 않는다."""
        def row(line):
            pid, ppid, pgid, stat, *start, command = line.split(None, 9)
            found = re.search(re.escape(str(self._root)) + r"/(\w+)", command)
            owner = found[1] if found else ""
            main = pid == pgid and f"--user-data-dir={self._root}/{owner}/profile" in command
            return int(pid), int(ppid), int(pgid), " ".join(start), owner, main

        rows = []
        with suppress(Exception):
            rows = [row(line) for line in _ps("-xwwE", "-o", "pid=,ppid=,pgid=,stat=,lstart=,command=")
                    if len(fields := line.split(None, 9)) == 10 and "Z" not in fields[3]]
        if not rows:
            pytest.fail("ps로 프로세스를 볼 수 없다", pytrace=False)
        return rows

    def find(self) -> list[Process]:
        rows = self._rows()
        owners = {pid: owner for pid, _, _, start, mark, _ in rows if (owner := mark or self._seen.get((pid, start)))}
        while True:
            groups = {pgid: owners[pid] for pid, _, pgid, *_ in rows if pid in owners}
            more = {pid: owner for pid, ppid, pgid, *_ in rows
                    if pid not in owners and (owner := owners.get(ppid) or groups.get(pgid))}
            if not more:
                break
            owners |= more
        found = [Process(pid, start, owners[pid], main) for pid, _, _, start, _, main in rows if pid in owners]
        self._seen |= {(process.pid, process.start): process.owner for process in found}
        return found

    def kill(self) -> None:
        """남은 것을 끝낸다. 방금 다시 찾은 것만 하나씩 끝내므로 번호를 물려받은 남의 프로세스는 건드리지 않는다."""
        def gone():
            found = self.find()
            for process in found:
                with suppress(ProcessLookupError, PermissionError):
                    os.kill(process.pid, signal.SIGKILL)
            return not found

        if not _until(GONE_SECONDS, gone):
            pytest.fail(f"정리하지 못한 프로세스: {_describe(self.find())}", pytrace=False)


def _describe(processes: list[Process]) -> str:
    names = {}
    if processes:  # 실행 파일 이름만 묻는다. 환경 변수는 나오지 않는다
        for line in _ps("-ww", "-p", ",".join(str(process.pid) for process in processes), "-o", "pid=,comm="):
            pid, _, path = line.strip().partition(" ")
            names[int(pid)] = Path(path.strip()).name
    return ", ".join(f"{names.get(p.pid, '이름 모름')}(PID {p.pid}, 시작 {p.start})" for p in processes) or "없음"


def _until(seconds: float, check: Callable[[], object]):
    """`check`가 참이 되거나 시간이 다할 때까지 되묻고 마지막 값을 준다."""
    deadline = time.monotonic() + seconds
    while not (value := check()) and time.monotonic() < deadline:
        time.sleep(0.05)
    return value


# -- 시험 틀 -------------------------------------------------------------------------------------------------------
@contextmanager
def _folder():
    """시험 폴더와 거기서 뜬 프로세스. 시험이 실패해도 프로세스를 남기지 않는다."""
    with TemporaryDirectory(prefix="hejo-orphans-", dir="/tmp", ignore_cleanup_errors=True) as name:
        root = Path(name).resolve()
        processes = Processes(root)
        try:
            yield root, processes
        finally:
            processes.kill()


def _child_env() -> dict[str, str]:
    kept = {key: value for key, value in os.environ.items() if not key.startswith(("PYTEST_", "HEJO_"))}
    paths = [str(ROOT / path) for path in ("plugin/tests", "tests/acceptance", "plugin")]
    return {**kept, "PYTHONPATH": os.pathsep.join(paths), "PYTHONDONTWRITEBYTECODE": "1"}


@contextmanager
def _children(root: Path, call: Callable[[Path], str]):
    """종료 방식마다 `call(폴더)`로 브라우저를 띄우고 입력을 기다리는 pytest를 하나씩 동시에 돌린다."""
    children: dict[str, subprocess.Popen] = {}
    try:
        for ending in ENDINGS:
            folder = root / ending
            folder.mkdir()
            code = call(folder)
            (folder / "child.py").write_text(CHILD.format(module=code.partition(".")[0], call=code), encoding="utf-8")
            with (folder / "output.log").open("wb") as output:
                children[ending] = subprocess.Popen(
                    [sys.executable, "-m", "pytest", "-s", "-q", "-p", "no:cacheprovider", "-c", os.devnull,
                     "--rootdir", str(folder), str(folder / "child.py")], cwd=folder, env=_child_env(), bufsize=0,
                    stdin=subprocess.PIPE, stdout=output, stderr=subprocess.STDOUT, start_new_session=True)
        yield children
    finally:
        for child in children.values():
            child.stdin.close()
        _until(10, lambda: all(child.poll() is not None for child in children.values()))
        for child in children.values():
            if child.poll() is None:
                child.kill()
            child.wait(timeout=10)


def _ready(root: Path, owner: str, found: list[Process]) -> bool:
    """DevTools가 열렸고, 본체와 그 자식(종료 방식 폴더에서는 자식 pytest까지)이 보인다."""
    port = root / owner / "profile" / "DevToolsActivePort"
    mine = [process for process in found if process.owner == owner]
    return (port.is_file() and len(port.read_text().splitlines()) == 2
            and sum(process.main for process in mine) == 1 and len(mine) >= (2 if owner == BESIDE else 3))


def _check_endings(point: str, call: Callable[[Path], str], beside) -> None:
    """다섯 방식으로 동시에 끝내, 각자의 브라우저는 자식까지 사라지고 `beside`로 띄운 브라우저는 그대로인지 본다."""
    with _folder() as (root, processes):
        (root / BESIDE).mkdir()
        with beside(root / BESIDE / "profile") as other, _children(root, call) as children:
            def log(ending):
                return (root / ending / "output.log").read_text(encoding="utf-8", errors="replace")[-3000:]

            def waiting():
                found = processes.find()
                return [owner for owner in (BESIDE, *ENDINGS) if not _ready(root, owner, found)]

            def dead():
                return [ending for ending, child in children.items() if child.poll() is not None]

            _until(READY_SECONDS, lambda: dead() or not waiting())
            if late := sorted({*waiting(), *dead()}):
                pytest.fail("\n".join(f"{point}, {owner}: 끝내기 전에 브라우저가 준비되지 않았다\n"
                                      f"{log(owner) if owner in children else ''}" for owner in late), pytrace=False)
            neighbor = [process for process in processes.find() if process.owner == BESIDE and process.main]

            for ending, child in children.items():
                if ending.startswith("SIG"):
                    child.send_signal(signal.Signals[ending])
                    continue
                with suppress(BrokenPipeError):  # 먼저 죽었으면 아래 종료 코드가 알린다
                    child.stdin.write(b"fail" if ending == "fail" else b"")
                child.stdin.close()
            _until(EXIT_SECONDS, lambda: len(dead()) == len(children))
            problems = [f"{point}, {ending}: 자식 pytest의 종료 코드가 {child.poll()}이다(기대 {ENDINGS[ending]})\n"
                        f"{log(ending)}" for ending, child in children.items() if child.poll() != ENDINGS[ending]]

            def left():
                return [process for process in processes.find() if process.owner != BESIDE]

            _until(GONE_SECONDS, lambda: not left())
            remaining = left()
            for ending in ENDINGS:
                if mine := [process for process in remaining if process.owner == ending]:
                    problems.append(f"{point}, {ending}: 남은 프로세스 {_describe(mine)}")
            now = [process for process in processes.find() if process.owner == BESIDE and process.main]
            if other.poll() is not None or now != neighbor or now[0].pid != other.pid:
                problems.append(f"{point}: 옆에 띄운 다른 브라우저가 바뀌었다. 전 {neighbor}, 후 {now}")
            if problems:
                pytest.fail("\n".join(problems), pytrace=False)


# -- 시험 ----------------------------------------------------------------------------------------------------------
@pytest.fixture
def fake(tmp_path) -> str:
    """가짜 브라우저. 파이썬 경로에 공백이 있어도 되도록 셸로 띄운다."""
    script, launcher = tmp_path / "fake.py", tmp_path / "fake"
    script.write_text(FAKE, encoding="utf-8")
    launcher.write_text(f'#!/bin/sh\nexec {shlex.quote(sys.executable)} -I -S {shlex.quote(str(script))} "$@"\n')
    launcher.chmod(0o755)
    return str(launcher)


def test_no_fake_browser_survives_any_ending(fake):
    def arguments(profile):
        return [fake, f"--user-data-dir={profile}"], {"TMPDIR": str(profile.parent)}

    def call(folder):
        args, env = arguments(folder / "profile")
        return f"chromium_process.running({args!r}, {env!r})"

    _check_endings("가짜 브라우저", call, lambda profile: chromium_process.running(*arguments(profile)))


def test_stuck_browser_is_killed_with_its_child(fake):
    with _folder() as (root, processes):
        folder = root / "stuck"
        folder.mkdir()
        args = [fake, f"--user-data-dir={folder / 'profile'}", "--stuck"]
        with chromium_process.running(args, {"TMPDIR": str(folder)}) as proc:
            assert _until(READY_SECONDS, lambda: (folder / "profile" / "DevToolsActivePort").is_file())
            found = processes.find()
            assert [process.pid for process in found if process.main] == [proc.pid] and len(found) == 2
        assert proc.returncode == -signal.SIGKILL
        _until(GONE_SECONDS, lambda: not processes.find())
        if remaining := processes.find():
            pytest.fail(f"멈춘 가짜 브라우저: 남은 프로세스 {_describe(remaining)}", pytrace=False)


@pytest.mark.parametrize("point, target", [
    ("webapp_cdp.launch", "."),
    ("test_secure_input_browser._browser", "profile"),
    ("test_auth_watch_browser._browser", "profile"),
    ("browser_stream._browser", "profile"),
])
def test_no_real_browser_survives_any_ending(point, target):
    executable = _executable()
    _check_endings(point, lambda folder: f"{point}(Path({str(executable)!r}), Path({str(folder / target)!r}))",
                   lambda profile: _browser(executable, profile))


_FLAGS = ("--user-data-dir", "--remote-debugging-", "--headless")
_LAUNCH = re.compile(r"subprocess\.(Popen|run|call|check_call|check_output|getoutput|getstatusoutput)"
                     r"|asyncio\.(subprocess\.)?create_subprocess_(exec|shell)|os\.(system|popen)")


def _direct_launches(source: str) -> list[int]:
    """브라우저 인자가 있는 파일에서 프로세스를 띄우는(부르거나 인자로 넘기는) 줄."""
    if not any(flag in source for flag in _FLAGS):
        return []
    nodes = list(ast.walk(ast.parse(source)))
    if not any(isinstance(node, ast.Constant) and isinstance(node.value, str)
               and node.value.lstrip().startswith(_FLAGS) for node in nodes):
        return []
    names = {}  # 이 파일에서 쓰는 이름 → 원래 이름
    for node in nodes:
        if isinstance(node, ast.Import):
            names |= {alias.asname: alias.name for alias in node.names if alias.asname}
        elif isinstance(node, ast.ImportFrom):
            names |= {alias.asname or alias.name: f"{node.module}.{alias.name}" for alias in node.names}

    def launches(node):
        if not isinstance(node, (ast.Name, ast.Attribute)):
            return False
        head, dot, rest = ast.unparse(node).partition(".")
        return _LAUNCH.fullmatch(names.get(head, head) + dot + rest) is not None

    return sorted({node.lineno for node in nodes if isinstance(node, ast.Call)
                   and any(map(launches, [node.func, *node.args, *(keyword.value for keyword in node.keywords)]))})


def test_only_the_helper_launches_browsers():
    for bad in (
        "import subprocess\nsubprocess.Popen([exe, f'--user-data-dir={profile}'])",
        "import subprocess as sp\nsp.run(f'{exe} --headless=new', shell=True)",
        "from subprocess import Popen as start\nstart([exe, '--remote-debugging-port=0'])",
        "import asyncio\nasync def f(): await asyncio.create_subprocess_exec(exe, '--headless')",
        "import functools, subprocess\nfunctools.partial(subprocess.Popen, [exe, '--headless'])",
        "import os\nos.system(exe + ' --headless')",
        "from os import popen\nargs = ['--headless']\ndef f(): popen(' '.join(args))",
    ):
        assert _direct_launches(bad), bad
    for good in (
        "import subprocess\nargs = ['--headless']\ndef f(proc: subprocess.Popen): proc.poll()",
        "import subprocess\nsubprocess.run(['git', 'status'])",
        "import asyncio\nargs = ['--headless']\nasyncio.run(f(args))",
    ):
        assert not _direct_launches(good), good

    found = {}
    for folder in ("plugin/tests", "tests", "scripts"):
        paths = list((ROOT / folder).rglob("*.py"))
        assert paths, folder
        for path in paths:
            if lines := _direct_launches(path.read_text(encoding="utf-8")):
                found[str(path.relative_to(ROOT))] = lines
    # 이 파일은 규칙에 걸려야 정상이다. 걸리지 않으면 검사가 저장소를 제대로 읽지 못한 것이다.
    assert found.pop("plugin/tests/test_chromium_process.py", None)
    direct = {path: lines for path, lines in found.items() if path != "plugin/tests/chromium_process.py"}
    assert not direct, f"브라우저는 chromium_process.running으로 띄운다: {direct}"
