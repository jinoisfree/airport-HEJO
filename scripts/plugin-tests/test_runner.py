"""scripts/test-plugin.sh가 공용 도구에 넘기는 것, 도구가 없을 때의 실행, 누락 대조, 정리를 가짜 도구와 uv로 시험한다.

실행: cd plugin && .venv/bin/python -m pytest -q -p no:cacheprovider ../scripts/plugin-tests
시험용 컴퓨터로 보내기와 끊김 처리는 도구의 저장소가 시험한다. 여기서는 다른 컴퓨터에 접속하지 않는다.
"""
import json
import os
import signal
import subprocess
import sys
import time
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parents[2]
NO_TOOL = "이 컴퓨터에서 돌림(시험용 컴퓨터 도구가 없음)"
UV = f'''#!/bin/bash
if [ "$1" = python ]; then [ -e "$FAKE/nopython" ] || echo "{sys.executable}"; exit; fi
echo "$*" >> "$FAKE/uv.log"
[ ! -e "$FAKE/nosync" ] || exit 1
while [ "$1" != --directory ]; do shift; done
mkdir -p "$2/.venv/bin"
printf '#!/bin/bash\\nexec "{sys.executable}" "$@"\\n' > "$2/.venv/bin/python"
chmod +x "$2/.venv/bin/python"
'''
# 받은 인자를 적고, 진짜 도구처럼 준비와 명령을 프로젝트 폴더에서 돌린다. $FAKE/remote가 있으면 시험용 컴퓨터인 척한다.
TOOL = '''
import json, os, subprocess, sys
fake, args = os.environ["FAKE"], sys.argv[1:]
with open(fake + "/tool.json", "w") as file:
    json.dump(args, file)
cut = args.index("--")
project, setup = args[args.index("--project") + 1], args[args.index("--setup") + 1]
os.makedirs(fake + "/work")
env = {**os.environ, "TEST_HOST_PLACE": "remote" if os.path.exists(fake + "/remote") else "local",
       "TEST_HOST_WORK": fake + "/work", "TEST_HOST_JOBS": "2"}
if subprocess.run(["/bin/bash", "-c", setup], cwd=project, env=env).returncode:
    sys.exit(3)
code = subprocess.run(args[cut + 1:], cwd=project, env=env).returncode
print("도구가 적은 위치")
sys.exit(code)
'''


class Project:
    def __init__(self, base: Path):
        self.fake, self.root, self.home = base / "bin", base / "repo with space", base / "paseo home"
        self.fake.mkdir()
        (self.fake / "uv").write_text(UV)
        (self.fake / "uv").chmod(0o755)
        for name in ("scripts/test-plugin.sh", "scripts/plugin-tests/run_shards.py"):
            self.write(name, (REPO / name).read_text(encoding="utf-8"))
        self.write("plugin/pyproject.toml", '[tool.pytest.ini_options]\ntestpaths = ["tests"]\n')
        self.write("plugin/tests/test_one.py", "def test_a(): pass\ndef test_b(): pass\n")
        self.write("plugin/tests/sub/test_two.py", "def test_c(): pass\n")
        self.env = {**os.environ, "FAKE": str(self.fake), "PATH": f"{self.fake}:{os.environ['PATH']}",
                    "PASEO_HOME": str(self.home)}
        for name in ("HEJO_TEST_BROWSER", "HEJO_HERMES_AGENT_DIR"):
            self.env.pop(name, None)

    def write(self, name: str, text: str) -> None:
        path = self.root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding="utf-8")

    def install_tool(self) -> None:
        folder = self.home / "airport/modules/test-host"
        folder.mkdir(parents=True)
        (folder / "test-host.py").write_text(TOOL, encoding="utf-8")

    def start(self, *args: str) -> subprocess.Popen:
        return subprocess.Popen(["bash", "scripts/test-plugin.sh", *args], cwd=self.root, env=self.env,
                                stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)

    def run(self, *args: str) -> tuple[int, str, str]:
        process = self.start(*args)
        out, err = process.communicate(timeout=60)
        return process.returncode, out, err

    def given(self) -> list[str]:
        """도구가 받은 인자 중 준비와 명령을 뺀 것."""
        args = json.loads((self.fake / "tool.json").read_text())
        cut = args.index("--setup")
        assert args[cut + 2] == "--"
        return args[:cut]


@pytest.fixture
def project(tmp_path):
    return Project(tmp_path)


@pytest.fixture
def tool(project):
    project.install_tool()
    return project


def test_the_tool_gets_the_project_and_its_answer_is_the_answer(tool):
    (tool.fake / "remote").touch()
    code, out, err = tool.run()
    assert code == 0, out + err
    assert "전체 3개 중 3개 실행" in out and out.splitlines()[-1] == "도구가 적은 위치"
    assert tool.given() == ["run", "--project", str(tool.root), "--exclude", ".private-patterns"]
    version = "%d.%d" % sys.version_info[:2]
    assert (tool.fake / "uv.log").read_text().splitlines() == [
        f"sync --quiet --frozen --directory plugin --python {version} --no-python-downloads"]


def test_a_failed_test_and_a_failed_setup_are_told_apart(tool):
    tool.write("plugin/tests/test_bad.py", "def test_bad(): assert 1 == 2\n")
    code, out, _ = tool.run()
    assert code == 1 and "assert 1 == 2" in out and "실패 1" in out
    subprocess.run(["rm", "-r", str(tool.fake / "work")], check=True)
    (tool.fake / "nosync").touch()
    assert tool.run()[0] == 3


def test_here_the_environment_is_synced_as_the_project_says(tool):
    assert tool.run("--local", "--jobs", "4")[0] == 0
    assert tool.given() == ["run", "--project", str(tool.root), "--local", "--jobs", "4", "--exclude", ".private-patterns"]
    assert (tool.fake / "uv.log").read_text() == "sync --quiet --frozen --directory plugin\n"


@pytest.mark.parametrize("name", ["HEJO_TEST_BROWSER", "HEJO_HERMES_AGENT_DIR", None])
def test_what_only_this_computer_has_keeps_tests_here(tool, name):
    if name:
        tool.env[name] = "/x"
    else:
        (tool.fake / "nopython").touch()
    code, _, err = tool.run()
    assert code == 0 and "--local" in tool.given() and "이 컴퓨터에서 돌린다" in err


def test_without_the_tool_tests_run_here(project):
    code, out, err = project.run("--jobs", "2")
    assert code == 0, out + err
    assert "전체 3개 중 3개 실행" in out and "동시 2개" in out and out.splitlines()[-1] == NO_TOOL
    assert project.run("--local")[0] == 0
    project.write("plugin/tests/test_bad.py", "def test_bad(): assert 1 == 2\n")
    code, out, _ = project.run()
    assert code == 1 and "assert 1 == 2" in out and out.splitlines()[-1] == NO_TOOL
    (project.fake / "nosync").touch()
    assert project.run()[:2] == (3, NO_TOOL + "\n")


def test_empty_files_do_not_run_the_entire_suite_again(project):
    project.write("plugin/tests/test_empty.py", "")
    project.write("plugin/tests/test_blank.py", "")
    code, out, err = project.run("--jobs", "2")
    assert code == 0, out + err
    assert "전체 3개 중 3개 실행" in out


def test_lost_tests_are_a_failure(project):
    project.write("plugin/tests/test_crash.py", "import os\ndef test_x(): os._exit(0)\ndef test_y(): pass\n")
    code, out, _ = project.run()
    assert code == 1 and "실행되지 않은 시험" in out and "test_crash.py::test_y" in out


def test_names_with_random_uuid_are_matched(project):
    project.write("plugin/tests/test_uuid.py",
                  '''
import uuid
import pytest
@pytest.mark.parametrize("x", [str(uuid.uuid4())])
def test_x(x): pass
''')
    assert project.run()[0] == 0


def test_interrupt_stops_everything_and_cleans_up(project):
    started = project.fake / "started"
    project.write("plugin/tests/test_slow.py",
                  f"import os, time\ndef test_slow():\n    open({str(started)!r}, 'w').write(os.environ['TMPDIR'])\n    time.sleep(40)\n")
    process = project.start()
    deadline = time.monotonic() + 30
    while not (started.exists() and started.read_text()) and time.monotonic() < deadline:
        time.sleep(0.1)
    folder = Path(started.read_text()).parents[1]
    assert folder.parent == Path("/tmp") and folder.name.startswith("hejo-plugin-test.")
    process.send_signal(signal.SIGTERM)
    process.communicate(timeout=20)
    assert process.returncode == 130 and not folder.exists()
    assert not subprocess.run(["pgrep", "-f", str(folder)], capture_output=True, text=True).stdout


@pytest.mark.parametrize("args", [("--jobs", "0"), ("--jobs",), ("--unknown",), ("--remote-off",)])
def test_wrong_usage(project, args):
    assert project.run(*args)[0] == 2
