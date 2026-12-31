"""0.8.19에서 만든 임시 DB를 새 서버 → 옛 서버 → 새 서버로 연다."""

import io
import os
from pathlib import Path
import sqlite3
import subprocess
import sys
import tarfile
from contextlib import closing

import pytest

from test_upgrade_from_0818 import db_path_for, open_once


# 시험용 컴퓨터에 태그가 복사되지 않아도 같은 릴리스의 DB로 확인한다.
RELEASE = "b7b84b2f7b732c3b6f6a1895c7e4f740e3ec76f0"  # v0.8.19


def test_round_trip(hermes_home, tmp_path):
    root = Path(__file__).resolve().parents[2]
    if subprocess.run(["git", "cat-file", "-e", RELEASE + "^{commit}"], cwd=root, capture_output=True).returncode:
        pytest.skip("v0.8.19 기록 없음")
    packed = subprocess.check_output(["git", "archive", RELEASE, "plugin", "docs/api-examples"], cwd=root)
    with tarfile.open(fileobj=io.BytesIO(packed)) as tar:
        tar.extractall(tmp_path, filter="data")

    def old(topic=""):
        code = """from pathlib import Path
import os, sys
sys.path[:0] = ['.', 'tests', 'tests/studio']
import asyncio
from harness import make_env, new_topic
from hejo_app import runtime

async def run():
    async with make_env(Path(os.environ['HERMES_HOME'])) as env:
        runtime._attach_local_studio(env.runtime)
        topic = sys.argv[1] or (await new_topic(env, title="이전 주제"))[1]
        data = await env.ok(await env.get("/topics/" + topic))
        assert data["title"] == "이전 주제" and "subtasks" not in data
        print(topic)

asyncio.run(run())
"""
        return subprocess.check_output([sys.executable, "-B", "-c", code, topic], cwd=tmp_path / "plugin", text=True,
                       env=dict(PATH=os.environ["PATH"], HOME=str(tmp_path), HERMES_HOME=str(hermes_home))).strip().splitlines()[-1]

    topic = old()
    db = db_path_for(hermes_home)
    with closing(sqlite3.connect(db)) as conn:
        assert not conn.execute("PRAGMA table_info(studio_branches)").fetchall()
    open_once(hermes_home)
    with closing(sqlite3.connect(db)) as conn:
        assert conn.execute("SELECT count(*) FROM studio_branches").fetchone()[0] == 0
        conn.execute("INSERT INTO studio_branches VALUES(?,?,?,?,?,?)",
                     ("br_example", "local", topic, "mira", "atlas", '{"state":"closed"}'))
        conn.commit()
    assert old(topic) == topic
    open_once(hermes_home)
    with closing(sqlite3.connect(db)) as conn:
        assert conn.execute("SELECT data FROM studio_branches").fetchone()[0] == '{"state":"closed"}'
        assert conn.execute("PRAGMA integrity_check").fetchone()[0] == "ok"
        assert not conn.execute("PRAGMA foreign_key_check").fetchall()
