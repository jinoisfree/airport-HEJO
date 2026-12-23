"""공통 시험 환경. 모든 시험은 임시 HOME·HERMES_HOME에서만 돌고, 실제 홈의 `.hermes` 접근은 즉시 실패한다(AC3)."""

from __future__ import annotations

import subprocess
import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).parent))  # 시험 도우미 모듈(home_guard, fake_hermes, harness, seed)

import home_guard  # noqa: E402

home_guard.install()  # 수집 단계부터 감시한다


@pytest.hookimpl(wrapper=True)
def pytest_runtest_makereport(item, call):
    """실패한 하위 명령의 오류 문구를 보고에 붙인다. pytest는 종료 코드만 보여 주어 드문 실패의 원인을 알 수 없다."""
    report = yield
    error = call.excinfo.value if call.excinfo else None
    if report.failed and isinstance(error, subprocess.CalledProcessError) and error.stderr:
        report.sections.append(("하위 명령의 stderr", str(error.stderr)))
    return report


@pytest.fixture
def payment_delegation():
    def add(store, delegation, origin, target):
        store.run(
            "INSERT INTO head_delegations(id, head_profile, origin_topic_id, origin_message_id, "
            "origin_delivery_id, origin_session_id, target_profile, target_topic_id, target_message_id, "
            "target_delivery_id, digest, state, created_at) VALUES (?, 'head', ?, 'msg', 'orig', 's', "
            "'staff', ?, 'target', 'd', 'test', 'reported', ?)",
            (delegation, origin, target, store.now_ts()))
    return add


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


@pytest.fixture
def fake_gateway():
    """`hermes-gateway-v1`을 흉내 내는 가짜 공유 게이트웨이(실제 WebSocket, 임의 루프백 포트)."""
    from fake_gateway import FakeGateway

    gateway = FakeGateway().start()
    yield gateway
    gateway.stop()


@pytest.fixture
def gateway_pool(fake_gateway):
    """가짜 게이트웨이에 붙는 실제 연결 계층(`GatewayPool`). 시험이 끝나면 연결 계층 루프를 닫는다."""
    from hejo_app.hermes_gateway import GatewayPool, HermesCompat

    pool = GatewayPool(attach=fake_gateway.attach, compat=HermesCompat())
    yield pool
    pool.close()


@pytest.fixture
def finance_tools(tmp_path, monkeypatch):
    """플러그인 루트의 `register(ctx)`가 등록한 도구 핸들러(임시 Hermes 루트, 프로필별 문맥)."""
    from finance_agent_util import RegisteredTools

    tools = RegisteredTools(tmp_path, monkeypatch)
    yield tools
    tools.close()
