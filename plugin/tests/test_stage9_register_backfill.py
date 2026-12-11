"""9단계 F4: 플러그인 시작 때 작업 폴더가 있는 모든 프로젝트를 멤버 프로필마다 Hermes 프로젝트로 등록한다(6단계 이전 프로젝트 보충).

보호하는 동작: 시작 보충(내부 동작, 계약 변경 없음) — 실패는 프로필 이름·사유 코드만 로그에 남기고 시작을 막지 않는다. 멱등은 어댑터가 맡는다."""

from __future__ import annotations

import logging

from fake_hermes import FakeHermes
from harness import TestClock
from hejo_app.adapter import GatewayAdapter
from hejo_app.runner import HermesError
from hejo_app.runtime import build_runtime
from seed import Seeder
from test_stage6_workspace import _FakeProjectsDb, _install_hermes_modules

WS_A, WS_B = "/work/HEJO/alpha-dir", "/work/HEJO/beta-dir"


class _SelectiveFake(FakeHermes):
    """지정한 프로필의 등록만 실패시키는 가짜 Hermes."""

    def __init__(self, failing: set[str]) -> None:
        super().__init__()
        self.failing = failing
        self.attempted: list[str] = []

    def register_project(self, profile: str, name: str, path: str) -> None:
        self.attempted.append(profile)
        if profile in self.failing:
            failure = HermesError("비밀 메시지 /work/HEJO/secret")
            failure.reason = "BoomReason"
            raise failure
        super().register_project(profile, name, path)


def _seed(home, tmp_path, *, no_workspace=True):
    """6단계 이전처럼 프로젝트·멤버만 DB에 두고 닫는다(작업 폴더는 시드가 정한 값)."""
    fake = FakeHermes.with_team()
    runtime = build_runtime(home, fake, fake, clock=TestClock())
    seeder = Seeder(runtime)
    seeder.project("p_a", "알파 비공개", members=[("mira", "Mira", None), ("nova", "Nova", None)], workspace=str(tmp_path / "alpha"))
    seeder.project("p_b", "베타 비공개", members=[("atlas", "Atlas", None)], workspace=str(tmp_path / "beta"))
    if no_workspace:
        seeder.project("p_c", "폴더없음", members=[("mira", "Mira", None)])
        runtime.store.run("UPDATE projects SET workspace_path = NULL WHERE id = 'p_c'")
    paths = {r["id"]: r["workspace_path"] for r in runtime.store.all("SELECT id, workspace_path FROM projects")}
    runtime.store.close()
    return paths


def _start_without_default_folder(home, fake, admin=None):
    """`ensure_all`이 기본 폴더를 채우지 못하게 폴더 없는 프로젝트를 그대로 두고 싶을 때가 아니면 그냥 시작한다."""
    return build_runtime(home, fake, admin or fake, clock=TestClock())


def test_start_registers_every_project_with_a_workspace_for_every_member(hermes_home, tmp_path):
    paths = _seed(hermes_home, tmp_path, no_workspace=False)
    fake = FakeHermes.with_team()
    runtime = _start_without_default_folder(hermes_home, fake)
    try:
        calls = fake.calls_of("register_project")
        assert sorted((c["profile"], c["name"], c["path"]) for c in calls) == sorted([
            ("mira", "알파 비공개", paths["p_a"]), ("nova", "알파 비공개", paths["p_a"]), ("atlas", "베타 비공개", paths["p_b"])])
    finally:
        runtime.store.close()


def test_projects_without_a_workspace_or_members_are_not_registered(hermes_home, tmp_path):
    _seed(hermes_home, tmp_path)
    fake = FakeHermes.with_team()
    runtime = build_runtime(hermes_home, fake, fake, clock=TestClock())
    try:
        # p_c는 작업 폴더가 없었으므로 시작 때 기본 폴더가 채워진다(ensure_all이 먼저). 그 폴더도 등록 대상이다.
        default = runtime.store.scalar("SELECT workspace_path FROM projects WHERE id = 'p_c'")
        assert default
        assert sum(1 for c in fake.calls_of("register_project") if c["path"] == default) == 1
        runtime.store.run("INSERT INTO projects(id, name, next_flight_no, workspace_path, created_at, updated_at) VALUES ('p_d', '멤버없음', 1, '/work/HEJO/nomember', 't', 't')")
        runtime.store.run("INSERT INTO projects(id, name, next_flight_no, workspace_path, created_at, updated_at) VALUES ('p_e', '빈폴더', 1, '', 't', 't')")
        runtime.store.run("INSERT INTO project_members(project_id, profile, display_name, role, joined_at) VALUES ('p_e', 'nova', 'Nova', NULL, 't')")
        before = len(fake.calls_of("register_project"))
        assert runtime.service.reconcile_workspace_registrations() == (4, 0)  # 폴더 없는 p_e와 멤버 없는 p_d는 대상 쌍이 아니다
        new_calls = fake.calls_of("register_project")[before:]
        assert not any(c["path"] in ("/work/HEJO/nomember", "") for c in new_calls)
        assert not any(c["name"] in ("멤버없음", "빈폴더") for c in new_calls)
    finally:
        runtime.store.close()


def test_one_failing_profile_does_not_stop_the_rest_or_the_start_and_the_log_is_clean(hermes_home, tmp_path, caplog):
    paths = _seed(hermes_home, tmp_path, no_workspace=False)
    fake = _SelectiveFake({"nova"})
    with caplog.at_level(logging.INFO, logger="hejo_app"):
        runtime = _start_without_default_folder(hermes_home, fake)  # 예외 없이 시작한다
    try:
        assert sorted(c["profile"] for c in fake.calls_of("register_project")) == ["atlas", "mira"]  # 나머지는 등록됐다
        assert fake.attempted.count("nova") == 1
        text = caplog.text
        assert "nova" in text and "BoomReason" in text
        for secret in ("알파 비공개", "베타 비공개", paths["p_a"], paths["p_b"], "비밀 메시지", "/work/HEJO/secret", str(tmp_path)):
            assert secret not in text
        assert "대상 3쌍, 실패 1" in text  # 개수 요약
    finally:
        runtime.store.close()


def test_every_profile_failing_still_starts(hermes_home, tmp_path):
    _seed(hermes_home, tmp_path, no_workspace=False)
    fake = FakeHermes.with_team()
    fake.unavailable = True
    runtime = _start_without_default_folder(hermes_home, fake)
    try:
        assert runtime.store.scalar("SELECT COUNT(*) FROM projects") == 2
    finally:
        runtime.store.close()


def test_restart_after_migration_repeats_the_same_calls_and_the_adapter_creates_each_folder_once(hermes_home, tmp_path, monkeypatch):
    paths = _seed(hermes_home, tmp_path, no_workspace=False)
    fake = FakeHermes.with_team()
    first = _start_without_default_folder(hermes_home, fake)
    first.store.close()
    second = _start_without_default_folder(hermes_home, fake)  # 재시작에도 예외 없이 같은 호출
    second.store.close()
    calls = [(c["profile"], c["path"]) for c in fake.calls_of("register_project")]
    assert len(calls) == 6 and sorted(calls[:3]) == sorted(calls[3:])
    # 어댑터가 멱등을 맡는다: 같은 폴더·프로필이 두 번 들어와도 Hermes 프로젝트 생성은 폴더마다 1회
    db = _FakeProjectsDb()
    _install_hermes_modules(monkeypatch, db)
    adapter = GatewayAdapter()
    for _ in range(2):
        runtime = _start_without_default_folder(hermes_home, fake, adapter)
        runtime.store.close()
    assert sorted(c["primary_path"] for c in db.created) == sorted([paths["p_a"], paths["p_b"]])  # 프로필별 DB가 아니라 이 대역은 폴더로 구분
    assert db.current_home == []
