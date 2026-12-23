"""웹앱 모듈의 단위 시험(`tests/webapp/*.test.mjs`)을 node로 돌린다. node가 없으면 건너뛴다(해당 수락 기준은 미충족)."""

from __future__ import annotations

import os
import re
import shutil
import subprocess
from pathlib import Path

import pytest

FOLDER = Path(__file__).resolve().parent / "webapp"


def test_webapp_modules_pass_under_node(tmp_path):
    node = shutil.which("node")
    if node is None:
        pytest.skip("node 없음. 웹앱 단위 시험(수준 1) 미도달")
    files = sorted(str(p) for p in FOLDER.glob("*.test.mjs"))
    assert files, "웹앱 단위 시험 파일이 없다"
    # 멈춘 시험은 node가 먼저 끊어 어느 파일인지 알려 준다.
    done = subprocess.run([node, "--test", "--test-timeout=60000", "--test-reporter=tap", *files], cwd=tmp_path,
                          capture_output=True, text=True, timeout=180, env={"PATH": os.environ["PATH"], "HOME": str(tmp_path)})
    totals = {name: int(value) for name, value in re.findall(r"^# (tests|pass|fail|cancelled|skipped|todo) (\d+)$", done.stdout, re.MULTILINE)}
    failures = "\n".join(re.findall(r"^\s*not ok .*$", done.stdout, re.MULTILINE))
    assert done.returncode == 0, f"{totals}\n{failures}\n{done.stderr[-2000:]}"
    assert {name: totals.get(name) for name in ("fail", "cancelled", "skipped", "todo")} == {"fail": 0, "cancelled": 0, "skipped": 0, "todo": 0}
    assert totals["tests"] == totals["pass"] >= len(files)
