"""6단계 프로젝트 작업 폴더(SPEC 11절): 기본 폴더 생성, 지정 폴더 검증, 폴더 바꾸기와 세션 이동, 자동완성, Hermes 프로젝트 등록, 이행.

시험은 임시 HOME에서만 폴더를 만든다(conftest가 HOME을 임시 폴더로 바꾼다. 아래 첫 시험이 그것을 확인한다).
보호하는 계약: 5절 Project.workspace_path, 6절 프로젝트 생성·수정·`/fs/complete`, 2절 `open_session(cwd)`·`set_cwd`·`register_project`, 12절 새 오류 코드."""

from __future__ import annotations

import asyncio
import os
import sys
import types
from pathlib import Path

import pytest

from fake_hermes import Complete, FakeHermes, Gate, Wait
from harness import async_test, make_env, new_topic, wait_for
from hejo_app.adapter import GatewayAdapter
from hejo_app.constants import FS_COMPLETE_MAX_ITEMS
from hejo_app.runner import HermesError, SessionRef
from hejo_app.runtime import build_runtime
from hejo_app.workspace import safe_name
from stage6_util import ok_message, wait_running


def home() -> Path:
    return Path(os.path.realpath(os.path.expanduser("~")))


async def make_project(env, name="프로젝트", members=("mira", "atlas"), **extra):
    return await env.ok(await env.post("/projects", {"name": name, "members": list(members), **extra}), 201)


async def fs(env, path):
    return await env.request("GET", "/fs/complete", query={"path": path})


def test_tests_run_with_an_isolated_home(hermes_home, tmp_path):
    """작업 폴더는 임시 HOME 안에만 만들어진다(실제 홈을 건드리지 않는다)."""
    assert home() == Path(os.path.realpath(tmp_path / "home"))
    assert Path.home() == tmp_path / "home" or Path(os.path.realpath(Path.home())) == home()
    assert os.environ["HERMES_HOME"] == str(hermes_home) and str(hermes_home).startswith(str(tmp_path))


# -- 기본 폴더 ------------------------------------------------------------------------------------------------------
@pytest.mark.parametrize("name, expected", [
    ("랜딩 페이지", "랜딩 페이지"), ("a/b:c", "a-b-c"), ("  ..x..  ", "x"), ("...", "project"), ("tab\there", "tab-here"),
    ("a\\b", "a-b"), (" . ", "project"), ("홈/../밖", "홈-..-밖"),
])
def test_safe_folder_names(name, expected):
    assert safe_name(name) == expected


@async_test
async def test_project_without_workspace_gets_a_default_folder_under_home_heJO(hermes_home):
    async with make_env(hermes_home) as env:
        project = await make_project(env, "랜딩 페이지")
        expected = home() / "HEJO" / "랜딩 페이지"
        assert project["workspace_path"] == str(expected) and expected.is_dir()
        assert (await env.ok(await env.get(f"/projects/{project['id']}")))["workspace_path"] == str(expected)
        assert (await env.ok(await env.get("/projects")))["items"][0]["workspace_path"] == str(expected)
        weird = await make_project(env, "a/b:c")
        assert weird["workspace_path"] == str(home() / "HEJO" / "a-b-c") and (home() / "HEJO" / "a-b-c").is_dir()


@async_test
async def test_default_folder_gets_a_numeric_suffix_when_it_exists_on_disk_or_is_used(hermes_home):
    async with make_env(hermes_home) as env:
        (home() / "HEJO" / "겹침").mkdir(parents=True)  # 디스크에 이미 있다(다른 프로젝트가 쓰지 않아도 건너뛴다)
        first = await make_project(env, "겹침")
        second = await make_project(env, "겹침")
        third = await make_project(env, "겹침")
        assert [Path(p["workspace_path"]).name for p in (first, second, third)] == ["겹침 2", "겹침 3", "겹침 4"]
        assert all(Path(p["workspace_path"]).is_dir() for p in (first, second, third))
        (home() / "HEJO" / "지정").mkdir()
        used = await make_project(env, "지정 폴더", workspace_path=str(home() / "HEJO" / "지정"))  # 다른 프로젝트가 쓰는 폴더도 피한다
        other = await make_project(env, "지정")
        assert Path(other["workspace_path"]).name == "지정 2" and used["workspace_path"].endswith("지정")


# -- 지정 폴더 검증 -------------------------------------------------------------------------------------------------
@async_test
async def test_given_workspace_is_expanded_realpathed_and_must_exist_under_home(hermes_home, tmp_path):
    async with make_env(hermes_home) as env:
        (home() / "Documents" / "site").mkdir(parents=True)
        project = await make_project(env, "사이트", workspace_path="~/Documents/site")
        assert project["workspace_path"] == str(home() / "Documents" / "site")
        # 심볼릭 링크는 실제 경로로 저장한다
        (home() / "link").symlink_to(home() / "Documents" / "site")
        # 같은 폴더(링크로 접근)는 이미 쓰는 중
        same = await env.post("/projects", {"name": "복제", "workspace_path": str(home() / "link")})
        assert same.status_code == 409
        assert same.json()["error"]["code"] == "workspace_in_use"
        assert same.json()["error"]["details"] == {"field": "workspace_path", "project_id": project["id"]}


@pytest.mark.parametrize("prepare, value, reason", [
    (None, "/etc", "outside_home"),
    (None, "/", "outside_home"),
    (None, "~", "outside_home"),                      # 홈 폴더 자체는 쓰지 않는다
    (None, "~/../escape", "outside_home"),
    (None, "~/nothing/here", "not_found"),
    (None, "relative/path", "not_found"),
    ("file", "~/a_file.txt", "not_a_directory"),
    ("escape_link", "~/escape_link", "outside_home"),  # 홈 밖을 가리키는 링크
])
@async_test
async def test_invalid_workspace_reasons_store_nothing_and_create_no_default_folder(hermes_home, tmp_path, prepare, value, reason):
    async with make_env(hermes_home) as env:
        if prepare == "file":
            (home() / "a_file.txt").write_text("x")
        if prepare == "escape_link":
            outside = tmp_path / "outside_dir"
            outside.mkdir()
            (home() / "escape_link").symlink_to(outside)
        response = await env.post("/projects", {"name": "거절", "workspace_path": value})
        assert response.status_code == 400, response.text
        error = response.json()["error"]
        assert error["code"] == "invalid_workspace" and error["details"] == {"field": "workspace_path", "reason": reason}
        assert env.runtime.store.scalar("SELECT COUNT(*) FROM projects") == 0
        assert not (home() / "HEJO").exists()  # 실패하면 기본 폴더도 만들지 않는다


@pytest.mark.parametrize("value", ["", "   ", 5, ["~"], {"a": 1}])
@async_test
async def test_workspace_path_of_wrong_type_is_invalid_request(hermes_home, value):
    async with make_env(hermes_home) as env:
        response = await env.post("/projects", {"name": "x", "workspace_path": value})
        assert response.status_code == 400 and response.json()["error"]["code"] == "invalid_request"
        assert response.json()["error"]["details"] == {"field": "workspace_path"}


@async_test
async def test_other_member_errors_still_win_and_leave_no_folder(hermes_home):
    async with make_env(hermes_home) as env:
        response = await env.post("/projects", {"name": "x", "members": ["ghost"]})
        assert response.status_code == 404 and response.json()["error"]["code"] == "profile_not_found"
        assert not (home() / "HEJO").exists()


# -- 수정 ------------------------------------------------------------------------------------------------------------
@async_test
async def test_patch_workspace_validates_allows_own_folder_and_moves_resting_sessions(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        pid, tid = await new_topic(env)
        project = await env.ok(await env.get(f"/projects/{pid}"))
        old = project["workspace_path"]
        await ok_message(env, tid, text="안녕", to=["mira", "atlas"])
        await env.idle()
        assert {(c["profile"], c["cwd"]) for c in fake.calls_of("open_session")} == {("mira", old), ("atlas", old)}
        assert fake.calls_of("set_cwd") == []
        (home() / "Documents" / "new").mkdir(parents=True)
        moved = await env.ok(await env.request("PATCH", f"/projects/{pid}", body={"workspace_path": "~/Documents/new"}))
        new = str(home() / "Documents" / "new")
        assert moved["workspace_path"] == new
        assert sorted((c["profile"], c["path"]) for c in fake.calls_of("set_cwd")) == [("atlas", new), ("mira", new)]  # 쉬는 세션이 옮겨졌다
        assert {r["cwd"] for r in env.runtime.store.all("SELECT cwd FROM topic_sessions")} == {new}
        # 같은 폴더를 다시 지정해도 되고(자기 자신), 바뀐 게 없으니 세션을 다시 옮기지 않는다
        again = await env.ok(await env.request("PATCH", f"/projects/{pid}", body={"workspace_path": new, "name": "이름도"}))
        assert again["name"] == "이름도" and len(fake.calls_of("set_cwd")) == 2
        # 이후 새 세션은 새 폴더로 연다
        t2 = (await env.ok(await env.post(f"/projects/{pid}/topics", {"title": "둘째"}), 201))["id"]
        await ok_message(env, t2, text="새 주제", to=["mira"])
        await env.idle()
        assert fake.calls_of("open_session")[-1]["cwd"] == new
        # 이름만 바꾸면 폴더는 그대로
        renamed = await env.ok(await env.request("PATCH", f"/projects/{pid}", body={"name": "또 이름"}))
        assert renamed["workspace_path"] == new


@async_test
async def test_patch_workspace_errors_invalid_in_use_and_busy_leave_everything_unchanged(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        pid, tid = await new_topic(env)
        other = await make_project(env, "다른 프로젝트")
        before = (await env.ok(await env.get(f"/projects/{pid}")))["workspace_path"]
        bad = await env.request("PATCH", f"/projects/{pid}", body={"workspace_path": "~/nope"})
        assert bad.status_code == 400 and bad.json()["error"]["details"]["reason"] == "not_found"
        used = await env.request("PATCH", f"/projects/{pid}", body={"workspace_path": other["workspace_path"]})
        assert used.status_code == 409 and used.json()["error"]["details"] == {"field": "workspace_path", "project_id": other["id"]}
        wrong = await env.request("PATCH", f"/projects/{pid}", body={"workspace_path": 3})
        assert wrong.status_code == 400 and wrong.json()["error"]["code"] == "invalid_request"
        (home() / "Documents" / "busy").mkdir(parents=True)
        gate = Gate()
        fake.script("mira", Wait(gate), Complete())
        sent = await ok_message(env, tid, text="진행", to=["mira"])
        await wait_running(env, sent["deliveries"][0]["id"])
        busy = await env.request("PATCH", f"/projects/{pid}", body={"workspace_path": "~/Documents/busy"})
        assert busy.status_code == 409 and busy.json()["error"]["code"] == "project_busy"
        assert busy.json()["error"]["details"] == {"active_deliveries": 1}
        # 진행 중이어도 이름 수정이나 같은 폴더 지정은 막지 않는다
        await env.ok(await env.request("PATCH", f"/projects/{pid}", body={"name": "진행 중 이름", "workspace_path": before}))
        assert (await env.ok(await env.get(f"/projects/{pid}")))["workspace_path"] == before
        assert fake.calls_of("set_cwd") == []
        gate.open()
        await env.idle()
        moved = await env.ok(await env.request("PATCH", f"/projects/{pid}", body={"workspace_path": "~/Documents/busy"}))  # 끝난 뒤에는 된다
        assert moved["workspace_path"] == str(home() / "Documents" / "busy")


@async_test
async def test_failed_session_move_is_a_warning_and_the_next_turn_realigns_the_session(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        pid, tid = await new_topic(env)
        await ok_message(env, tid, text="a", to=["mira"])
        await env.idle()
        (home() / "Documents" / "x").mkdir(parents=True)
        fake.set_cwd_error = HermesError("옮기지 못함")
        moved = await env.ok(await env.request("PATCH", f"/projects/{pid}", body={"workspace_path": "~/Documents/x"}))
        new = moved["workspace_path"]  # PATCH는 성공(경고만)
        assert env.runtime.store.scalar("SELECT cwd FROM topic_sessions") != new
        fake.set_cwd_error = None
        await ok_message(env, tid, text="b", to=["mira"])
        await env.idle()
        assert [(c["profile"], c["path"]) for c in fake.calls_of("set_cwd")] == [("mira", new)]  # 턴을 시작하기 전에 맞춘다
        assert env.runtime.store.scalar("SELECT cwd FROM topic_sessions") == new
        # 맞추지 못해도 턴은 진행한다
        (home() / "Documents" / "y").mkdir()
        await env.ok(await env.request("PATCH", f"/projects/{pid}", body={"workspace_path": "~/Documents/y"}))
        fake.set_cwd_error = HermesError("또 실패")
        await ok_message(env, tid, text="c", to=["mira"])
        await env.idle()
        assert env.runtime.store.scalar("SELECT state FROM deliveries ORDER BY seq DESC LIMIT 1") == "done"


@async_test
async def test_sessions_opened_before_the_workspace_existed_are_aligned_on_their_next_turn(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        pid, tid = await new_topic(env)
        await ok_message(env, tid, text="a", to=["mira"])
        await env.idle()
        env.runtime.store.run("UPDATE topic_sessions SET cwd = NULL")  # 이전 버전이 연 세션(폴더 정보 없음)
        await ok_message(env, tid, text="b", to=["mira"])
        await env.idle()
        workspace = (await env.ok(await env.get(f"/projects/{pid}")))["workspace_path"]
        assert [c["path"] for c in fake.calls_of("set_cwd")] == [workspace]


# -- Hermes 프로젝트 등록 ---------------------------------------------------------------------------------------------
@async_test
async def test_workspace_is_registered_as_a_hermes_project_per_member_and_failures_only_warn(hermes_home, caplog):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        project = await make_project(env, "등록 시험", members=("mira", "atlas"))
        calls = fake.calls_of("register_project")
        assert sorted((c["profile"], c["name"], c["path"]) for c in calls) == [
            ("atlas", "등록 시험", project["workspace_path"]), ("mira", "등록 시험", project["workspace_path"])]
        (home() / "Documents" / "reg").mkdir(parents=True)
        await env.ok(await env.request("PATCH", f"/projects/{project['id']}", body={"workspace_path": "~/Documents/reg"}))
        assert len(fake.calls_of("register_project")) == 4 and fake.calls_of("register_project")[-1]["path"].endswith("Documents/reg")
        await env.ok(await env.post(f"/projects/{project['id']}/members", {"profiles": ["nova"]}))
        assert fake.calls_of("register_project")[-1]["profile"] == "nova"
        fake.register_error = HermesError("DB 잠김")
        failing = await make_project(env, "실패해도 진행", members=("mira",))  # 등록이 실패해도 프로젝트는 만들어진다
        assert failing["workspace_path"] and Path(failing["workspace_path"]).is_dir()
        assert str(home()) not in caplog.text  # 경로를 로그에 쓰지 않는다
        fake.register_error = None
        fake.unavailable = True
        no_members = await env.ok(await env.post("/projects", {"name": "멤버 없음"}), 201)  # 직원이 없으면 등록할 프로필이 없다
        assert no_members["workspace_path"]


@async_test
async def test_register_failure_is_logged_with_profile_and_reason_code_only(hermes_home, caplog):
    """F4: 등록 실패는 요청을 막지 않되 조용히 사라지지 않는다. 로그에는 프로필 이름과 사유 코드(예외 클래스 이름)만 남는다."""
    import logging

    class LockedError(Exception):
        reason = "OperationalError"  # 어댑터가 원인 예외의 클래스 이름을 실어 보내는 자리

    fake = FakeHermes.with_team()
    fake.register_error = LockedError("민감한 본문 /private/secret-path 비밀프로젝트")
    async with make_env(hermes_home, fake=fake) as env:
        with caplog.at_level(logging.WARNING, logger="hejo_app"):
            project = await make_project(env, "비밀프로젝트", members=("mira", "nova"))
        assert project["workspace_path"]  # 프로젝트는 만들어진다
        records = [r for r in caplog.records if r.name == "hejo_app" and r.levelno == logging.WARNING]
        messages = sorted(r.getMessage() for r in records)
        assert messages == [
            "Hermes 프로젝트 등록 실패(프로필 mira): OperationalError", "Hermes 프로젝트 등록 실패(프로필 nova): OperationalError"]
        for text in (caplog.text,):
            assert "비밀프로젝트" not in text and "secret-path" not in text and "민감한 본문" not in text
            assert project["workspace_path"] not in text
        caplog.clear()
        fake.register_error = RuntimeError("x")  # reason이 없으면 예외 클래스 이름
        with caplog.at_level(logging.WARNING, logger="hejo_app"):
            await make_project(env, "다른 프로젝트", members=("mira",))
        assert [r.getMessage() for r in caplog.records if r.levelno == logging.WARNING] == ["Hermes 프로젝트 등록 실패(프로필 mira): RuntimeError"]


# -- /fs/complete ----------------------------------------------------------------------------------------------------
@async_test
async def test_fs_complete_lists_only_matching_folders_sorted_hiding_dot_folders(hermes_home):
    async with make_env(hermes_home) as env:
        for name in ("Documents", "Docker", "Downloads", "Desktop", ".dotdir", ".docs"):
            (home() / name).mkdir()
        (home() / "Doc_file.txt").write_text("x")  # 파일은 제외
        (home() / "doc_lower").mkdir()               # 대소문자는 구분한다
        got = await env.ok(await fs(env, "~/Do"))
        assert got["path"] == "~/Do" and got["truncated"] is False  # 요청값 그대로
        assert [(i["name"], i["path"]) for i in got["items"]] == [
            ("Docker", str(home() / "Docker")), ("Documents", str(home() / "Documents")), ("Downloads", str(home() / "Downloads"))]
        assert [i["name"] for i in (await env.ok(await fs(env, "~/D")))["items"]] == ["Desktop", "Docker", "Documents", "Downloads"]
        # 숨김 폴더는 접두가 `.`일 때만
        assert [i["name"] for i in (await env.ok(await fs(env, "~/.")))["items"]] == [".docs", ".dotdir"]
        assert [i["name"] for i in (await env.ok(await fs(env, "~/.do")))["items"]] == [".docs", ".dotdir"]
        no_hidden = (await env.ok(await fs(env, "~/")))["items"]
        assert ".dotdir" not in [i["name"] for i in no_hidden] and "Doc_file.txt" not in [i["name"] for i in no_hidden]
        assert [i["name"] for i in (await env.ok(await fs(env, "~")))["items"]] == [i["name"] for i in no_hidden]
        absolute = await env.ok(await fs(env, str(home() / "Docu")))
        assert [i["path"] for i in absolute["items"]] == [str(home() / "Documents")] and absolute["path"] == str(home() / "Docu")
        assert (await env.ok(await fs(env, "~/Documents/")))["items"] == []  # 비어 있는 폴더 안


@async_test
async def test_fs_complete_caps_at_20_sets_truncated_and_handles_missing_parents_and_outside(hermes_home, tmp_path):
    async with make_env(hermes_home) as env:
        for n in range(25):
            (home() / f"proj{n:02d}").mkdir()
        got = await env.ok(await fs(env, "~/proj"))
        assert FS_COMPLETE_MAX_ITEMS == 20 and len(got["items"]) == 20 and got["truncated"] is True
        assert [i["name"] for i in got["items"]] == [f"proj{n:02d}" for n in range(20)]
        exact = await env.ok(await fs(env, "~/proj0"))
        assert len(exact["items"]) == 10 and exact["truncated"] is False
        assert (await env.ok(await fs(env, "~/없는폴더/ab")))["items"] == []  # 부모가 없으면 빈 목록
        for outside in ("/var/lo", "/", "/etc/", "~/../x", "relative"):
            response = await fs(env, outside)
            assert response.status_code == 400, outside
            assert response.json()["error"] == {"code": "invalid_workspace", "message": response.json()["error"]["message"],
                                                "details": {"field": "path", "reason": "outside_home"}}
        (home() / "esc").symlink_to(tmp_path)  # 홈 밖을 가리키는 링크 안은 볼 수 없다
        assert (await fs(env, "~/esc/")).status_code == 400
        missing = await env.request("GET", "/fs/complete")
        assert missing.status_code == 400 and missing.json()["error"]["code"] == "invalid_request"
        assert (await fs(env, "")).status_code == 400


# -- 이행·시작 -------------------------------------------------------------------------------------------------------
@async_test
async def test_projects_without_a_workspace_get_default_folders_at_start_and_never_twice(hermes_home):
    fake = FakeHermes.with_team()
    async with make_env(hermes_home, fake=fake) as env:
        env.runtime.store.run("INSERT INTO projects(id, name, next_flight_no, created_at, updated_at) VALUES ('p_a', '옛/프로젝트', 1, 't', 't')")
        env.runtime.store.run("INSERT INTO projects(id, name, next_flight_no, created_at, updated_at) VALUES ('p_b', '옛/프로젝트', 1, 't', 't')")
        assert (await env.ok(await env.get("/projects/p_a")))["workspace_path"] == ""  # 아직 시작 전: 키는 있고 값은 빈 문자열
    runtime = build_runtime(hermes_home, fake, fake)  # 플러그인 시작
    try:
        paths = {r["id"]: r["workspace_path"] for r in runtime.store.all("SELECT id, workspace_path FROM projects")}
        assert paths == {"p_a": str(home() / "HEJO" / "옛-프로젝트"), "p_b": str(home() / "HEJO" / "옛-프로젝트 2")}
        assert all(Path(p).is_dir() for p in paths.values())
    finally:
        runtime.store.close()
    again = build_runtime(hermes_home, fake, fake)
    try:
        assert {r["id"]: r["workspace_path"] for r in again.store.all("SELECT id, workspace_path FROM projects")} == paths  # 다시 시작해도 그대로
        assert sorted(p.name for p in (home() / "HEJO").iterdir()) == ["옛-프로젝트", "옛-프로젝트 2"]
    finally:
        again.store.close()


# -- 어댑터 ----------------------------------------------------------------------------------------------------------
class _SessionGateway:
    def __init__(self) -> None:
        self.requests: list[dict] = []

    def dispatch(self, req: dict, transport):
        self.requests.append(req)
        rid, method = req["id"], req["method"]
        ok = lambda result: {"jsonrpc": "2.0", "id": rid, "result": result}  # noqa: E731
        if method == "client.capabilities":
            return ok({})
        if method == "session.create":
            return ok({"session_id": "rt_1", "stored_session_id": "stored_1"})
        if method == "session.resume":
            return ok({"session_id": "rt_1"})
        if method == "session.cwd.set":
            return ok({"cwd": req["params"]["cwd"]})
        return {"jsonrpc": "2.0", "id": rid, "error": {"code": -32601, "message": "unknown"}}


def _install_gateway(monkeypatch, gateway) -> None:
    server = types.ModuleType("tui_gateway.server")
    server.dispatch = gateway.dispatch
    package = types.ModuleType("tui_gateway")
    package.server = server
    monkeypatch.setitem(sys.modules, "tui_gateway", package)
    monkeypatch.setitem(sys.modules, "tui_gateway.server", server)


@async_test
async def test_adapter_opens_sessions_with_cwd_and_moves_them_with_session_cwd_set(monkeypatch):
    gateway = _SessionGateway()
    _install_gateway(monkeypatch, gateway)
    adapter = GatewayAdapter()
    await asyncio.to_thread(adapter.open_session, "mira", idempotency_key="k", title="HJ001", cwd="/work/dir")
    create = next(r for r in gateway.requests if r["method"] == "session.create")["params"]
    assert create == {"profile": "mira", "idempotency_key": "k", "title": "HJ001", "cwd": "/work/dir"}
    await asyncio.to_thread(adapter.open_session, "mira", idempotency_key="k2")
    assert "cwd" not in [r for r in gateway.requests if r["method"] == "session.create"][-1]["params"]  # 폴더가 없으면 넘기지 않는다
    await asyncio.to_thread(adapter.set_cwd, SessionRef("mira", "stored_1"), "/new/dir")
    call = next(r for r in gateway.requests if r["method"] == "session.cwd.set")["params"]
    assert call == {"session_id": "rt_1", "cwd": "/new/dir"}


class _FakeProjectsDb:
    """`hermes_cli/projects_db.py`를 읽은 대로의 모양(connect_closing·find_by_primary_path·create_project)을 흉내 낸다."""

    def __init__(self) -> None:
        self.created: list[dict] = []
        self.homes: list[str] = []
        self.current_home: list[str] = []

    class _Conn:
        def __enter__(self):
            return "conn"

        def __exit__(self, *exc):
            return False

    def connect_closing(self):
        self.homes.append(self.current_home[-1] if self.current_home else "")
        return self._Conn()

    def find_by_primary_path(self, conn, path):
        return next((c for c in self.created if c["primary_path"] == path), None)

    def create_project(self, conn, *, name, primary_path=None, **kw):
        self.created.append({"name": name, "primary_path": primary_path})
        return "p_1"


def _install_hermes_modules(monkeypatch, db: _FakeProjectsDb, fail: bool = False) -> None:
    cli = types.ModuleType("hermes_cli")
    projects = types.ModuleType("hermes_cli.projects_db")
    projects.connect_closing = db.connect_closing
    projects.find_by_primary_path = db.find_by_primary_path
    projects.create_project = (lambda *a, **k: (_ for _ in ()).throw(RuntimeError("DB 오류"))) if fail else db.create_project
    profiles = types.ModuleType("hermes_cli.profiles")
    profiles.get_profile_dir = lambda name: f"/profiles/{name}"
    cli.projects_db, cli.profiles = projects, profiles
    constants = types.ModuleType("hermes_constants")

    def set_override(path):
        db.current_home.append(str(path))
        return len(db.current_home)

    def reset_override(token):
        db.current_home.pop()

    constants.set_hermes_home_override, constants.reset_hermes_home_override = set_override, reset_override
    for name, module in (("hermes_cli", cli), ("hermes_cli.projects_db", projects), ("hermes_cli.profiles", profiles), ("hermes_constants", constants)):
        monkeypatch.setitem(sys.modules, name, module)


def test_adapter_registers_the_workspace_in_the_profile_scoped_projects_db_once(monkeypatch):
    db = _FakeProjectsDb()
    _install_hermes_modules(monkeypatch, db)
    adapter = GatewayAdapter()
    adapter.register_project("mira", "랜딩", "/work/HEJO/랜딩")
    adapter.register_project("mira", "랜딩", "/work/HEJO/랜딩")  # 같은 폴더는 건너뛴다
    adapter.register_project("atlas", "다른 이름", "/work/HEJO/다른")
    assert db.created == [{"name": "랜딩", "primary_path": "/work/HEJO/랜딩"}, {"name": "다른 이름", "primary_path": "/work/HEJO/다른"}]
    assert db.homes[0] == "/profiles/mira" and db.homes[-1] == "/profiles/atlas"  # 그 프로필 범위의 DB
    assert db.current_home == []  # 홈 덮어쓰기는 되돌려졌다


def test_adapter_register_failure_is_a_hermes_error_and_restores_the_home_override(monkeypatch):
    db = _FakeProjectsDb()
    _install_hermes_modules(monkeypatch, db, fail=True)
    with pytest.raises(HermesError) as failed:
        GatewayAdapter().register_project("mira", "x", "/p")
    assert failed.value.reason == "RuntimeError" and "/p" not in str(failed.value.reason)  # 사유 코드 = 원인 예외 클래스 이름
    assert db.current_home == []
    monkeypatch.setitem(sys.modules, "hermes_cli", None)  # import 불가
    with pytest.raises(Exception) as info:
        GatewayAdapter().register_project("mira", "x", "/p")
    assert type(info.value).__name__ == "HermesUnavailable" and info.value.reason in ("ImportError", "ModuleNotFoundError")
