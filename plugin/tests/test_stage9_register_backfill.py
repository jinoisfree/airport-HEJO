"""9단계 F4: 플러그인 시작 때 작업 폴더가 있는 모든 프로젝트를 멤버 프로필마다 Hermes 프로젝트로 등록한다(6단계 이전 프로젝트 보충).

보호하는 동작: 시작 보충(내부 동작, 계약 변경 없음) — 직원 목록이 읽힌 뒤 뒤에서 한 번 하고 그동안의 요청을 막지 않는다. 실패는 프로필
이름·사유 코드만 로그에 남기고 시작을 막지 않는다. 멱등은 어댑터가 맡는다."""

from __future__ import annotations

import asyncio
import logging
import threading
from contextlib import asynccontextmanager

from fake_hermes import FakeHermes
from harness import TestClock, async_test, make_env, wait_for
from head.test_head_toolset_keep import startup_task
from hejo_app import errors
from hejo_app.runner import HermesError
from hejo_app.runtime import build_runtime
from seed import Seeder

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


@asynccontextmanager
async def _started(home, fake):
    """플러그인을 켜고 뒤에서 도는 시작 작업이 끝나기를 기다린 실행 환경."""
    runtime = build_runtime(home, fake, fake, clock=TestClock())
    runtime.auto_poll = True
    runtime.ensure_background()
    try:
        await asyncio.wait_for(startup_task(runtime), 10)
        yield runtime
    finally:
        await runtime.shutdown()


@async_test
async def test_start_registers_every_project_with_a_workspace_for_every_member(hermes_home, tmp_path):
    paths = _seed(hermes_home, tmp_path, no_workspace=False)
    fake = FakeHermes.with_team()
    async with _started(hermes_home, fake):
        calls = fake.calls_of("register_project")
        assert sorted((c["profile"], c["name"], c["path"]) for c in calls) == sorted([
            ("mira", "알파 비공개", paths["p_a"]), ("nova", "알파 비공개", paths["p_a"]), ("atlas", "베타 비공개", paths["p_b"])])


@async_test
async def test_projects_without_a_workspace_or_members_are_not_registered(hermes_home, tmp_path):
    _seed(hermes_home, tmp_path)
    fake = FakeHermes.with_team()
    async with _started(hermes_home, fake) as runtime:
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


@async_test
async def test_one_failing_profile_does_not_stop_the_rest_or_the_start_and_the_log_is_clean(hermes_home, tmp_path, caplog):
    paths = _seed(hermes_home, tmp_path, no_workspace=False)
    fake = _SelectiveFake({"nova"})
    with caplog.at_level(logging.INFO, logger="hejo_app"):
        async with _started(hermes_home, fake):  # 예외 없이 시작한다
            assert sorted(c["profile"] for c in fake.calls_of("register_project")) == ["atlas", "mira"]  # 나머지는 등록됐다
            assert fake.attempted.count("nova") == 1
            text = caplog.text
    assert "nova" in text and "BoomReason" in text
    for secret in ("알파 비공개", "베타 비공개", paths["p_a"], paths["p_b"], "비밀 메시지", "/work/HEJO/secret", str(tmp_path)):
        assert secret not in text
    assert "대상 3쌍, 실패 1" in text  # 개수 요약


@async_test
async def test_every_profile_failing_still_starts(hermes_home, tmp_path):
    _seed(hermes_home, tmp_path, no_workspace=False)
    fake = _SelectiveFake({"mira", "nova", "atlas"})
    async with _started(hermes_home, fake) as runtime:
        assert sorted(fake.attempted) == ["atlas", "mira", "nova"]
        assert runtime.store.scalar("SELECT COUNT(*) FROM projects") == 2


@async_test
async def test_restart_after_migration_repeats_the_same_calls(hermes_home, tmp_path):
    _seed(hermes_home, tmp_path, no_workspace=False)
    fake = FakeHermes.with_team()
    async with _started(hermes_home, fake):
        pass
    async with _started(hermes_home, fake):  # 재시작에도 예외 없이 같은 호출
        pass
    calls = [(c["profile"], c["path"]) for c in fake.calls_of("register_project")]
    assert len(calls) == 6 and sorted(calls[:3]) == sorted(calls[3:])
    # 같은 폴더를 두 번 만들지 않는 멱등은 관리 어댑터가 맡는다(test_hermes_admin.test_register_project_creates_once_per_folder).


@async_test
async def test_requests_are_answered_while_registration_is_stuck(hermes_home, tmp_path, monkeypatch):
    """R-01: Hermes가 등록에 오래 걸려도 다른 요청은 바로 답한다. 풀리면 멤버마다 한 번씩 등록한다."""
    _seed(hermes_home, tmp_path, no_workspace=False)
    fake = FakeHermes.with_team()
    register, asked, release = fake.register_project, [], threading.Event()

    def held(profile, name, path):
        asked.append(profile)
        assert release.wait(5)
        register(profile, name, path)

    monkeypatch.setattr(fake, "register_project", held)
    async with make_env(hermes_home, fake=fake) as env:
        env.runtime.auto_poll = True
        try:
            assert (await env.get("/health")).status_code == 200
            await wait_for(lambda: asked)
            assert (await asyncio.wait_for(env.get("/health"), 2)).status_code == 200
            assert len(asked) == 1 and fake.calls_of("register_project") == []  # 첫 등록이 아직 막혀 있다
        finally:
            release.set()
        await asyncio.wait_for(startup_task(env.runtime), 10)
        assert sorted(asked) == sorted(c["profile"] for c in fake.calls_of("register_project")) == ["atlas", "mira", "nova"]


@async_test
async def test_startup_work_waits_for_the_staff_list_then_runs_once_even_if_a_step_fails(hermes_home, monkeypatch):
    """R-01: 직원 목록이 두 번 읽히지 않으면 그동안 아무것도 하지 않고, 읽히면 차례로 한 번씩 한다. 앞 단계의 실패가 뒤를 막지 않는다."""
    async with make_env(hermes_home) as env:
        rt, done, waited = env.runtime, [], []
        profiles, catch_up, register, sleep = (
            rt.service._profiles, rt.head_catch_up, rt.service.reconcile_workspace_registrations, asyncio.sleep)

        async def late_profiles(**options):
            if len(waited) < 2:
                raise errors.hermes_unavailable("가짜 Hermes: 연결 불가")
            return await profiles(**options)

        async def no_wait(seconds, *result):
            if asyncio.current_task() is startup_task(rt):
                waited.append((seconds, list(done)))
                seconds = 0
            return await sleep(seconds, *result)

        async def broken_toolsets():
            done.append("toolsets")
            raise RuntimeError("툴셋 실패")

        monkeypatch.setattr(asyncio, "sleep", no_wait)
        monkeypatch.setattr(rt.service, "_profiles", late_profiles)
        monkeypatch.setattr(rt.service.head_desk, "sync_head_toolsets", broken_toolsets)
        monkeypatch.setattr(rt, "head_catch_up", lambda: done.append("reports") or catch_up())
        monkeypatch.setattr(rt.service, "reconcile_workspace_registrations", lambda: done.append("projects") or register())
        rt.auto_poll = True
        rt.ensure_background()
        await asyncio.wait_for(startup_task(rt), 10)
        assert waited == [(30, []), (30, [])]
        assert done == ["toolsets", "reports", "projects"] and rt.head_caught_up
        started = list(rt.tasks)
        rt.ensure_background()
        assert rt.tasks == started and done == ["toolsets", "reports", "projects"]
