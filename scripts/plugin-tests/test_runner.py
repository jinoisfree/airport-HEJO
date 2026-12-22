"""scripts/test-plugin.sh의 실행 위치 선택, 끊김 처리, 누락 대조, 정리를 가짜 ssh·uv·pmset으로 시험한다.

실행: cd plugin && .venv/bin/python -m pytest -q -p no:cacheprovider ../scripts/plugin-tests
"""
import os
import re
import signal
import subprocess
import sys
import time
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parents[2]
REMOTE, HERE = "시험용 컴퓨터에서 돌림", "이 컴퓨터에서 돌림"
FAKES = {
    # 옵션을 건너뛰고 남은 명령을 이 컴퓨터에서 실행한다. drop은 시험 도중 연결이 사라진 상황이다.
    "ssh": '''#!/bin/bash
while [ $# -gt 0 ]; do case "$1" in -S|-o) shift 2;; -*) shift;; *) break;; esac; done
shift
echo "$*" >> "$FAKE/ssh.log"
[ ! -e "$FAKE/down" ] || exit 255
export ON_TEST_HOST=1
case "$*" in
  *--on-test-host*)
    if [ -e "$FAKE/drop" ]; then
      bash -c "$*" < <(sleep 2) > /dev/null 2>&1 &
      sleep 2; exit 255
    fi;;
esac
exec bash -c "$*"
''',
    "uv": f'''#!/bin/bash
if [ "$1" = python ]; then echo "{sys.executable}"; exit; fi
[ ! -e "$FAKE/nosync" ] || [ -z "$ON_TEST_HOST" ] || exit 1
while [ "$1" != --directory ]; do shift; done
mkdir -p "$2/.venv/bin"
printf '#!/bin/bash\\nexec "{sys.executable}" "$@"\\n' > "$2/.venv/bin/python"
chmod +x "$2/.venv/bin/python"
''',
    "pmset": '#!/bin/bash\ncat "$FAKE/power" 2>/dev/null\n',
}


class Project:
    def __init__(self, base: Path):
        self.fake, self.root = base / "bin", base / "repo with space"
        self.fake.mkdir()
        for name, text in FAKES.items():
            (self.fake / name).write_text(text)
            (self.fake / name).chmod(0o755)
        for name in ("scripts/test-plugin.sh", "scripts/plugin-tests/run_shards.py"):
            self.write(name, (REPO / name).read_text(encoding="utf-8"))
        self.write("plugin/pyproject.toml", '[tool.pytest.ini_options]\ntestpaths = ["tests"]\n')
        self.write("plugin/tests/test_one.py", "def test_a(): pass\ndef test_b(): pass\n")
        self.write("plugin/tests/sub/test_two.py", "def test_c(): pass\n")
        self.write(".gitignore", ".venv/\n__pycache__/\n.private-patterns\n")
        self.write("note.txt", "old\n")
        self.git("init", "-q")
        self.commit()
        self.git("config", "hejo.testHost", "user@example.com")
        self.env = {**os.environ, "FAKE": str(self.fake), "PATH": f"{self.fake}:{os.environ['PATH']}"}
        for name in ("HEJO_TEST_BROWSER", "HEJO_HERMES_AGENT_DIR", "ON_TEST_HOST"):
            self.env.pop(name, None)

    def write(self, name: str, text: str) -> None:
        path = self.root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding="utf-8")

    def git(self, *args: str) -> None:
        subprocess.run(["git", "-c", "user.name=t", "-c", "user.email=user@example.com", *args],
                       cwd=self.root, check=True, capture_output=True)

    def commit(self) -> None:
        self.git("add", "-A")
        self.git("commit", "-qm", "change")

    def start(self, *args: str) -> subprocess.Popen:
        return subprocess.Popen(["bash", "scripts/test-plugin.sh", "--jobs", "2", *args], cwd=self.root, env=self.env,
                                stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)

    def run(self, *args: str) -> tuple[int, str, str]:
        process = self.start(*args)
        out, err = process.communicate(timeout=60)
        return process.returncode, out, err

    def log(self) -> str:
        path = self.fake / "ssh.log"
        return path.read_text() if path.exists() else ""

    def host_folders(self) -> set[Path]:
        return {Path(name) for name in re.findall(r"/tmp/hejo-plugin-test\.\w+", self.log())}


@pytest.fixture
def project(tmp_path):
    return Project(tmp_path)


def gone(paths, seconds=10) -> bool:
    deadline = time.monotonic() + seconds
    while any(path.exists() for path in paths) and time.monotonic() < deadline:
        time.sleep(0.1)
    return not any(path.exists() for path in paths)


def test_runs_uncommitted_files_with_history_on_the_test_host(project):
    project.write("note.txt", "committed later\n")
    project.write("removed.txt", "x")
    project.commit()
    (project.root / "removed.txt").unlink()
    project.write(".private-patterns", "secret")
    project.write("note.txt", "not committed\n")
    project.write("새 파일.txt", "untracked")
    project.write("plugin/tests/test_sent.py", '''
import os, subprocess
from pathlib import Path
ROOT = Path(__file__).resolve().parents[2]
def test_sent():
    assert os.environ["ON_TEST_HOST"] == "1"
    assert (ROOT / "note.txt").read_text() == "not committed\\n"
    assert (ROOT / "새 파일.txt").exists()
    assert not (ROOT / "removed.txt").exists()
    assert not (ROOT / ".private-patterns").exists()
    assert subprocess.check_output(["git", "show", "HEAD~1:note.txt"], cwd=ROOT) == b"old\\n"
    changed = subprocess.check_output(["git", "-c", "core.quotepath=off", "status", "--short"], cwd=ROOT, text=True)
    assert changed.splitlines() == [" M note.txt", " D removed.txt", "?? plugin/tests/test_sent.py", '?? "새 파일.txt"']
''')
    code, out, err = project.run()
    assert code == 0, out + err
    assert out.splitlines()[-1] == REMOTE and "전체 4개 중 4개 실행" in out and "@@" not in out
    assert project.host_folders() and gone(project.host_folders(), 0)


def test_failure_on_the_test_host_is_the_answer(project):
    project.write("plugin/tests/test_bad.py", "def test_bad(): assert 1 == 2\n")
    code, out, _ = project.run()
    assert code == 1 and "assert 1 == 2" in out and "실패 1" in out and out.splitlines()[-1] == REMOTE


def test_unreachable_host_falls_back_and_is_used_again_later(project):
    (project.fake / "down").touch()
    code, out, _ = project.run()
    assert code == 0 and out.splitlines()[-1].startswith(HERE) and "접속하지 못함" in out
    (project.fake / "down").unlink()
    assert project.run()[1].splitlines()[-1] == REMOTE


def test_lost_connection_discards_the_result_and_starts_over_here(project):
    project.write("plugin/tests/test_slow.py", '''
import os, time
def test_slow():
    if os.environ.get("ON_TEST_HOST"): time.sleep(40)
''')
    (project.fake / "drop").touch()
    code, out, err = project.run()
    assert code == 0, out + err
    assert "연결이 끊김" in out and out.splitlines()[-1].startswith(HERE) and "전체 4개 중 4개 실행" in out
    assert project.host_folders() and gone(project.host_folders())


def test_failed_setup_on_the_test_host_falls_back(project):
    (project.fake / "nosync").touch()
    code, out, _ = project.run()
    assert code == 0 and "준비에 실패함" in out and gone(project.host_folders(), 0)


@pytest.mark.parametrize("source,percent,place", [
    ("Battery Power", 51, REMOTE), ("Battery Power", 50, HERE), ("Battery Power", 9, HERE), ("AC Power", 9, REMOTE)])
def test_low_battery_keeps_tests_here(project, source, percent, place):
    (project.fake / "power").write_text(
        f"Now drawing from '{source}'\n -InternalBattery-0 (id=1)\t{percent}%; discharging; 3:00 remaining\n")
    code, out, _ = project.run()
    assert code == 0 and out.splitlines()[-1].startswith(place)


def test_switch_is_kept_until_turned_on_and_shared_by_worktrees(project, tmp_path):
    project.git("worktree", "add", "-q", str(tmp_path / "other"))
    assert project.run("--remote-off")[0] == 0
    original, project.root = project.root, tmp_path / "other"
    assert "사용을 꺼 둠" in project.run()[1] and not project.log()
    project.root = original
    assert project.run("--remote-on")[0] == 0
    assert "--local로 지정함" in project.run("--local")[1] and not project.log()
    assert project.run()[1].splitlines()[-1] == REMOTE


def test_lost_tests_are_a_failure(project):
    project.write("plugin/tests/test_crash.py", "import os\ndef test_x(): os._exit(0)\ndef test_y(): pass\n")
    code, out, _ = project.run("--local")
    assert code == 1 and "실행되지 않은 시험" in out and "test_crash.py::test_y" in out


def test_names_with_random_uuid_are_matched(project):
    project.write("plugin/tests/test_uuid.py",
                  '''
import uuid
import pytest
@pytest.mark.parametrize("x", [str(uuid.uuid4())])
def test_x(x): pass
''')
    assert project.run("--local")[0] == 0


@pytest.mark.parametrize("args", [(), ("--local",)])
def test_interrupt_stops_everything_and_cleans_up(project, args):
    started = project.fake / "started"
    project.write("plugin/tests/test_slow.py",
                  f"import os, time\ndef test_slow():\n    open({str(started)!r}, 'w').write(os.environ['TMPDIR'])\n    time.sleep(40)\n")
    process = project.start(*args)
    deadline = time.monotonic() + 30
    while not (started.exists() and started.read_text()) and time.monotonic() < deadline:
        time.sleep(0.1)
    folder = Path(re.match(r"/tmp/hejo-plugin-test\.\w+", started.read_text())[0])
    process.send_signal(signal.SIGTERM)
    process.communicate(timeout=20)
    assert process.returncode == 130
    assert gone({folder, *project.host_folders()})
    assert not subprocess.run(["pgrep", "-f", str(folder)], capture_output=True, text=True).stdout


def test_leftovers_of_a_dead_run_are_removed_but_live_ones_stay(project):
    dead, live = (Path(f"/tmp/hejo-plugin-test.{kind}{os.getpid()}") for kind in ("dead", "live"))
    sleeper = subprocess.Popen(["bash", "-c", "sleep 60; :", str(live)])
    try:
        for folder, pid in ((dead, 99999999), (live, sleeper.pid)):
            folder.mkdir()
            (folder / "pid").write_text(str(pid))
        assert project.run()[0] == 0
        assert not dead.exists() and live.exists()
    finally:
        sleeper.kill()
        subprocess.run(["rm", "-rf", str(dead), str(live)])


@pytest.mark.parametrize("args", [("--jobs", "0"), ("--jobs",), ("--unknown",)])
def test_wrong_usage(project, args):
    assert project.run(*args)[0] == 2
