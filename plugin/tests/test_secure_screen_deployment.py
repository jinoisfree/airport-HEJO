"""실제 git archive와 임시 복사 설치로 플러그인 교환 경계를 검사한다."""

import importlib.util
from pathlib import Path
import shutil
import subprocess
import sys

import pytest


SCRIPT = Path(__file__).resolve().parents[2] / "scripts/secure-screen/deploy.py"


@pytest.fixture
def installation(isolated_home, tmp_path, monkeypatch):
    home = isolated_home.resolve()
    monkeypatch.setenv("HERMES_HOME", str(home))
    repo = tmp_path / "source"
    source = repo / "plugin"
    source.mkdir(parents=True)
    script = repo / "scripts/secure-screen/deploy.py"
    script.parent.mkdir(parents=True)
    shutil.copyfile(SCRIPT, script)

    def git(*args):
        return subprocess.check_output(["git", *args], cwd=repo, text=True).strip()

    def revision():
        git("add", "plugin")
        # 임시 저장소에만 참조 없는 시험용 객체를 만든다.
        return git("-c", "user.name=fixture", "-c", "user.email=user@example.com",
                   "commit-tree", git("write-tree"), "-m", "fixture")

    git("init", "-q")
    (source / "plugin.yaml").write_text("name: hejo_app\n")
    (source / "__init__.py").write_text("old")
    old = revision()
    live = home / "plugins/hejo_app"
    shutil.copytree(source, live)
    (live / ".installed-commit").write_text(old + "\n")
    (live / "__pycache__").mkdir()
    (live / "__pycache__/old.pyc").write_bytes(b"cache")
    (source / "__init__.py").write_text("new")
    (source / "nested").mkdir()
    (source / "nested/file").write_text("added")
    new = revision()
    (source / "__init__.py").write_text("uncommitted")

    def cli(*args, success=True):
        result = subprocess.run([sys.executable, "-I", str(script), *args],
                                capture_output=True, text=True)
        assert (result.returncode == 0) == success, result.stderr
        assert str(home) not in result.stderr

    return cli, old, new, live, home / f".hejo-screen-{old}-{new}", revision


def test_plugin_only_roundtrip(installation):
    cli, old, new, live, spare, _ = installation
    siblings = [live.parent / "other", live.parents[1] / "hejo_app/hejo.db"]
    for path in siblings:
        path.parent.mkdir(exist_ok=True)
        path.write_bytes(b"untouched")
    cli("verify", old)
    cli("stage", old, new)
    assert (live / "__init__.py").read_text() == "old"
    cli("install", old, new)
    cli("verify", new)
    assert (live / "__init__.py").read_text() == "new"
    assert (live / "nested/file").read_text() == "added"
    assert (live / ".installed-commit").read_text() == new + "\n"
    assert (spare / "__pycache__/old.pyc").read_bytes() == b"cache"
    cli("rollback", old, new)
    cli("verify", old)
    assert (live / "__pycache__/old.pyc").read_bytes() == b"cache"
    assert all(path.read_bytes() == b"untouched" for path in siblings)


def test_reject_changed_live_and_spare(installation):
    cli, old, new, live, spare, _ = installation
    cli("verify", new, success=False)
    cli("stage", old, new)
    (live / "__init__.py").write_text("bad")
    cli("install", old, new, success=False)
    assert (live / "__init__.py").read_text() == "bad"
    (live / "__init__.py").write_text("old")
    (spare / "extra").touch()
    cli("install", old, new, success=False)
    cli("verify", old)


def test_links_are_never_followed(installation, tmp_path):
    cli, old, new, live, spare, revision = installation
    (tmp_path / "source/plugin/link").symlink_to("__init__.py")
    cli("stage", old, revision(), success=False)
    for path in (live / ".installed-commit", live / "__pycache__", live, live.parent):
        outside = tmp_path / "outside"
        path.rename(outside)
        path.symlink_to(outside)
        cli("stage", old, new, success=False)
        path.unlink()
        outside.rename(path)
        assert not spare.exists()
    spare.symlink_to(live)
    cli("stage", old, new, success=False)
    cli("verify", old)


def test_failed_postcheck_restores_old_copy(installation, monkeypatch):
    cli, old, new, live, spare, _ = installation
    cli("stage", old, new)
    script = live.parents[2] / "source/scripts/secure-screen/deploy.py"
    spec = importlib.util.spec_from_file_location("deploy", script)
    deploy = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(deploy)
    original = deploy.exchange

    def inject_disk_failure(left, right):
        original(left, right)
        if (left / "__init__.py").read_text() == "new":
            (left / "nested/file").unlink()

    monkeypatch.setattr(deploy, "exchange", inject_disk_failure)
    with pytest.raises(ValueError, match="누락"):
        deploy.run(live.parents[1], "install", old, new)
    cli("verify", old)
    assert (spare / "__init__.py").read_text() == "new"
