"""공통 시험 환경. 모든 시험은 임시 HOME·HERMES_HOME에서만 돌고, 실제 홈의 `.hermes` 접근은 즉시 실패한다(AC3)."""

from __future__ import annotations

import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).parent))  # 시험 도우미 모듈(home_guard, fake_hermes, harness, seed)

import home_guard  # noqa: E402

home_guard.install()  # 수집 단계부터 감시한다


@pytest.fixture(autouse=True)
def isolated_home(tmp_path, monkeypatch):
    """HOME·HERMES_HOME을 임시 폴더로 돌리고, 시험이 끝나면 실제 `.hermes` 접근 기록이 없음을 확인한다."""
    home = tmp_path / "home"
    hermes_home = tmp_path / "hermes_home"
    home.mkdir()
    hermes_home.mkdir()
    monkeypatch.setenv("HOME", str(home))
    monkeypatch.setenv("USERPROFILE", str(home))
    monkeypatch.setenv("HERMES_HOME", str(hermes_home))
    monkeypatch.delenv("HERMES_DASHBOARD_SESSION_TOKEN", raising=False)
    yield hermes_home
    home_guard.clear_read_only()
    home_guard.assert_clean()


@pytest.fixture(autouse=True)
def fresh_runtime_state():
    """플러그인 전역 실행 환경(`runtime`)을 시험마다 비운다."""
    from hejo_app import runtime

    runtime.reset()
    yield
    runtime.reset()


@pytest.fixture
def hermes_home(isolated_home) -> Path:
    return isolated_home
