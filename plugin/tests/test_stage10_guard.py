"""10단계 시험 방어(`home_guard`)의 읽기 허용 범위: 사용자가 읽기를 허용한 라이브러리 소스 폴더는 읽기만 되고, 쓰기·그 밖의 `.hermes`는 그대로 막힌다."""

from __future__ import annotations

import os

import pytest

import home_guard


@pytest.fixture
def fake_hermes_root(tmp_path, monkeypatch):
    root = tmp_path / "fake_real_home" / ".hermes"
    lib = root / "agent-lib"
    lib.mkdir(parents=True)
    (lib / "mod.py").write_text("X = 1\n")
    (root / "config.yaml").write_text("secret: no\n")
    monkeypatch.setattr(home_guard, "FORBIDDEN_ROOTS", (os.path.abspath(root), os.path.realpath(root)))
    yield root, lib
    home_guard.clear_read_only()


def test_registered_library_folder_is_read_only_and_everything_else_stays_forbidden(fake_hermes_root):
    root, lib = fake_hermes_root
    home_guard.allow_read_only(lib)
    with home_guard.expecting_violation():
        assert (lib / "mod.py").read_text() == "X = 1\n"  # 읽기
        assert os.listdir(lib) == ["mod.py"] and os.stat(lib / "mod.py").st_size > 0
        with pytest.raises(home_guard.RealHermesAccess):
            (lib / "new.pyc").write_bytes(b"x")  # 쓰기
        with pytest.raises(home_guard.RealHermesAccess):
            os.mkdir(lib / "__pycache__")
        with pytest.raises(home_guard.RealHermesAccess):
            os.remove(lib / "mod.py")
        with pytest.raises(home_guard.RealHermesAccess):
            open(lib / "mod.py", "a")
        with pytest.raises(home_guard.RealHermesAccess):
            (root / "config.yaml").read_text()  # 허용 폴더 밖의 .hermes
        with pytest.raises(home_guard.RealHermesAccess):
            os.listdir(root)


def test_nothing_is_readable_before_registration_or_after_clearing(fake_hermes_root):
    root, lib = fake_hermes_root
    with home_guard.expecting_violation():
        with pytest.raises(home_guard.RealHermesAccess):
            (lib / "mod.py").read_text()
        home_guard.allow_read_only(lib)
        assert (lib / "mod.py").read_text() == "X = 1\n"
        home_guard.clear_read_only()
        with pytest.raises(home_guard.RealHermesAccess):
            (lib / "mod.py").read_text()
