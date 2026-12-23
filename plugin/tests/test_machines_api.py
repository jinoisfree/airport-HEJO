"""작업을 맡길 컴퓨터(`GET /machines`, 계약 6절). 가짜 명령과 임시 폴더의 짧은 스크립트만 쓰고 실제 hermes·SSH는 부르지 않는다."""

from __future__ import annotations

import asyncio
import json
import logging
import os
import subprocess
import sys
import threading
import time
import types
from concurrent.futures import Future
from pathlib import Path

import pytest

from harness import async_test, make_env
from hejo_app import machines

LIST = ["machines", "list", "--json"]
TEST = ["machines", "test", "--json"]
UNSUPPORTED = {"supported": False, "items": []}


def _machine(id_: object, label: object = "macbook", kind: object = "ssh", agent_exec: object = True, **extra: object) -> dict:
    return {"id": id_, "label": label, "kind": kind, "target": "user@example.com", "primary": False, "agent_exec": agent_exec, **extra}


def _listing(*items: object) -> str:
    return json.dumps({"primary": "local", "machines": list(items)})


def _results(*items: object) -> str:
    return json.dumps({"results": list(items)})


class FakeCli:
    """`_run_cli` 대역. 값이 예외면 올리고 아니면 stdout으로 돌려준다."""

    def __init__(self, listing: object, results: object = None) -> None:
        self.outputs = {"list": listing, "test": results}
        self.calls: list[list[str]] = []
        self.homes: list[Path] = []

    def __call__(self, args: list[str], hermes_home: Path, timeout: float) -> str:
        assert args in (LIST, TEST), args
        assert timeout > 0
        self.calls.append(args)
        self.homes.append(hermes_home)
        output = self.outputs[args[1]]
        if isinstance(output, BaseException):
            raise output
        assert isinstance(output, str), f"부르면 안 되는 명령: {args}"
        return output


@pytest.fixture
def cli(monkeypatch):
    def install(listing: object, results: object = None) -> FakeCli:
        fake = FakeCli(listing, results)
        monkeypatch.setattr(machines, "_run_cli", fake)
        return fake

    return install


# -- 경로와 정상 응답 ------------------------------------------------------------------------------------------------
@async_test
async def test_ac01_route_returns_name_allowed_reachable(hermes_home, cli):
    fake = cli(_listing(_machine("a"), _machine("b", "workstation", agent_exec=False)),
               _results({"id": "b", "ok": True}, {"id": "a", "ok": True}))
    async with make_env(hermes_home) as env:
        response = await env.get("/machines")
        assert await env.ok(response) == {"supported": True, "items": [
            {"name": "macbook", "allowed": True, "reachable": True},
            {"name": "workstation", "allowed": False, "reachable": True},
        ]}
        assert response.headers["cache-control"] == "no-store"
        assert fake.calls == [LIST, TEST]
        assert set(fake.homes) == {env.runtime.service.store.path.parent.parent}


@async_test
async def test_ac02_failed_check_is_200_and_reachable_false(hermes_home, monkeypatch, tmp_path):
    """`test`가 종료 코드 1로 끝나도 출력은 그대로 쓴다(실제 `_run_cli`로 임시 스크립트를 실행한다)."""
    listing, results = tmp_path / "list.json", tmp_path / "test.json"
    listing.write_text(_listing(_machine("a")), encoding="utf-8")
    results.write_text(_results({"id": "a", "ok": False, "error_kind": "unreachable", "error": "no"}), encoding="utf-8")
    _script_cli(monkeypatch, tmp_path, f'if [ "$2" = list ]; then cat "{listing}"; exit 0; fi\ncat "{results}"\nexit 1\n')
    async with make_env(hermes_home) as env:
        assert await env.ok(await env.get("/machines")) == {
            "supported": True, "items": [{"name": "macbook", "allowed": True, "reachable": False}]}


# -- 시간 제한 -------------------------------------------------------------------------------------------------------
@pytest.mark.parametrize("list_seconds", [0.5, 5.0, 11.0])
def test_ac03_slow_check_is_null_within_twelve_seconds(tmp_path, monkeypatch, list_seconds):
    now = [100.0]
    calls = []

    def run(args, _home, timeout):
        calls.append(args)
        if args == LIST:
            assert timeout <= 12
            now[0] += list_seconds
            return _listing(_machine("a"))
        now[0] += timeout
        raise subprocess.TimeoutExpired(args, timeout)

    monkeypatch.setattr(machines, "_run_cli", run)
    monkeypatch.setattr(machines, "_monotonic", lambda: now[0])
    assert machines.read(tmp_path) == {"supported": True, "items": [{"name": "macbook", "allowed": True, "reachable": None}]}
    assert calls == [LIST, TEST]
    assert now[0] - 100.0 <= 12


def test_ac03_check_is_skipped_when_no_time_is_left(tmp_path, monkeypatch):
    now = [100.0]
    calls = []

    def run(args, _home, _timeout):
        calls.append(args)
        now[0] += 12
        return _listing(_machine("a"))

    monkeypatch.setattr(machines, "_run_cli", run)
    monkeypatch.setattr(machines, "_monotonic", lambda: now[0])
    assert machines.read(tmp_path)["items"][0]["reachable"] is None
    assert calls == [LIST]


@pytest.mark.parametrize("results", [
    OSError("x"), RuntimeError("x"), "", "not json", "[]", "{}", '{"results": 3}', _results(), _results(None, 1, {"ok": True}),
    _results({"id": "other", "ok": True}), _results({"id": "a"}), _results({"id": "a", "ok": "yes"}), _results({"id": ["a"], "ok": True}),
])
def test_ac03_unusable_check_output_is_null(tmp_path, cli, results):
    cli(_listing(_machine("a")), results)
    assert machines.read(tmp_path) == {"supported": True, "items": [{"name": "macbook", "allowed": True, "reachable": None}]}


# -- 지원하지 않음 ----------------------------------------------------------------------------------------------------
@pytest.mark.parametrize("listing", [
    ImportError("x"), FileNotFoundError("x"), PermissionError("x"), RuntimeError("x"), subprocess.TimeoutExpired(LIST, 12),
    "", "usage: hermes", "[" * 200_000, "[]", "null", "{}", '{"machines": null}', '{"machines": {}}',
    json.dumps({"ok": False, "error": "registry locked"}),
])
@async_test
async def test_ac04_unsupported_is_200(hermes_home, cli, listing):
    fake = cli(listing)
    async with make_env(hermes_home) as env:
        assert await env.ok(await env.get("/machines")) == UNSUPPORTED
    assert fake.calls == [LIST]


def test_ac04_missing_hermes_is_unsupported(tmp_path, monkeypatch):
    """실제 `_run_cli`에서 Hermes를 import할 수 없는 경우와 실행 파일이 없는 경우."""
    monkeypatch.setitem(sys.modules, "hermes_cli", None)
    assert machines.read(tmp_path) == UNSUPPORTED
    _fake_hermes_command(monkeypatch, lambda args: [str(tmp_path / "missing"), *args])
    assert machines.read(tmp_path) == UNSUPPORTED


# -- 개인정보 --------------------------------------------------------------------------------------------------------
@pytest.mark.parametrize("failure", ["check_false", "check_raises", "list_raises", "list_error"])
@async_test
async def test_ac05_private_values_stay_out_of_response_and_logs(hermes_home, cli, caplog, failure):
    secrets = ["secret-user", "secret-host.example.com", "/example/secret-key", "secret-error-body", "secret-id"]
    text = " ".join(secrets)
    machine = _machine("secret-id", "my-private-mac", target="secret-user@secret-host.example.com", user="secret-user",
                       hostname="secret-host.example.com", key_path="/example/secret-key")
    result = {"id": "secret-id", "label": "my-private-mac", "target": "secret-user@secret-host.example.com",
              "ok": False, "error_kind": "secret-error-body", "error": text}
    cli({"list_raises": OSError(text + " my-private-mac"),
         "list_error": json.dumps({"ok": False, "error": text})}.get(failure, _listing(machine)),
        subprocess.TimeoutExpired([text, "my-private-mac"], 1, output=text) if failure == "check_raises" else _results(result))
    caplog.set_level(logging.DEBUG)
    async with make_env(hermes_home) as env:
        response = await env.get("/machines")
    data = await env.ok(response)
    if failure.startswith("check"):
        assert data["items"] == [{"name": "my-private-mac", "allowed": True, "reachable": False if failure == "check_false" else None}]
    else:
        assert data == UNSUPPORTED
    assert not [s for s in secrets if s in response.text]
    assert not [s for s in [*secrets, "my-private-mac"] if s in caplog.text]


def test_ac05_command_error_output_is_not_passed_through(tmp_path, monkeypatch, capfd, caplog):
    caplog.set_level(logging.DEBUG)
    _script_cli(monkeypatch, tmp_path, "echo secret-error-body >&2\necho secret-error-body\nexit 1\n")
    assert machines.read(tmp_path) == UNSUPPORTED
    captured = capfd.readouterr()
    assert "secret-error-body" not in captured.out + captured.err + caplog.text


# -- 동시 호출 -------------------------------------------------------------------------------------------------------
@pytest.mark.parametrize("fails", [False, True])
@async_test
async def test_ac06_concurrent_requests_share_one_run_and_nothing_is_kept(hermes_home, monkeypatch, fails):
    started, joined, release = threading.Event(), threading.Event(), threading.Event()
    calls = []

    class WatchedFuture(Future):
        def result(self, timeout=None):  # 두 번째 호출이 진행 중인 실행에 붙은 순간을 알린다
            joined.set()
            return super().result(timeout)

    def run(args, _home, _timeout):
        calls.append(args)
        if args == TEST:
            return _results({"id": "a", "ok": True})
        started.set()
        assert release.wait(10)
        if fails:
            raise OSError("x")
        return _listing(_machine("a"))

    monkeypatch.setattr(machines, "Future", WatchedFuture)
    monkeypatch.setattr(machines, "_run_cli", run)
    expected = UNSUPPORTED if fails else {"supported": True, "items": [{"name": "macbook", "allowed": True, "reachable": True}]}
    once = [LIST] if fails else [LIST, TEST]
    async with make_env(hermes_home) as env:
        first = asyncio.create_task(env.get("/machines"))
        try:
            assert await asyncio.to_thread(started.wait, 10)
            second = asyncio.create_task(env.get("/machines"))
            assert await asyncio.to_thread(joined.wait, 10)
        finally:
            release.set()
        assert [await env.ok(r) for r in await asyncio.gather(first, second)] == [expected, expected]
        assert calls == once
        assert await env.ok(await env.get("/machines")) == expected  # 끝난 결과는 보관하지 않는다
        assert calls == once * 2


def test_ac06_different_homes_do_not_share(tmp_path, monkeypatch):
    both = threading.Barrier(2, timeout=10)  # 두 홈의 실행이 동시에 진행돼야 풀린다
    results: dict[str, dict] = {}

    def run(args, home, _timeout):
        if args == TEST:
            return _results()
        both.wait()
        return _listing(_machine("a", home.name))

    monkeypatch.setattr(machines, "_run_cli", run)
    threads = [threading.Thread(target=lambda n=n: results.__setitem__(n, machines.read(tmp_path / n))) for n in ("one", "two")]
    for thread in threads:
        thread.start()
    for thread in threads:
        thread.join(15)
    assert {n: r["items"][0]["name"] for n, r in results.items()} == {"one": "one", "two": "two"}


# -- 항목 고르기 -----------------------------------------------------------------------------------------------------
@pytest.mark.parametrize("kinds", [[], ["local", "remote", "cloud"], [None, 1, ["ssh"]]])
def test_ac07_without_ssh_check_is_not_run(tmp_path, cli, kinds):
    fake = cli(_listing(*(_machine(f"m{i}", kind=k) for i, k in enumerate(kinds))))
    assert machines.read(tmp_path) == {"supported": True, "items": []}
    assert fake.calls == [LIST]


def test_ac07_only_ssh_items_in_listed_order(tmp_path, cli):
    cli(_listing(_machine("l", "local", "local"), _machine("z", "zeta"), _machine("r", "remote", "remote"),
                 _machine("a", "alpha"), _machine("c", "cloud", "cloud")),
        _results({"id": "l", "ok": True}, {"id": "a", "ok": True}, {"id": "z", "ok": False}))
    assert [(i["name"], i["reachable"]) for i in machines.read(tmp_path)["items"]] == [("zeta", False), ("alpha", True)]


def test_ac13_same_label_is_matched_by_id(tmp_path, cli):
    cli(_listing(_machine("a", "mac"), _machine("b", "mac", agent_exec=False), _machine("c", "mac")),
        _results({"id": "b", "label": "mac", "ok": True}, {"id": "a", "label": "mac", "ok": False}))
    assert machines.read(tmp_path)["items"] == [
        {"name": "mac", "allowed": True, "reachable": False},
        {"name": "mac", "allowed": False, "reachable": True},
        {"name": "mac", "allowed": True, "reachable": None},
    ]


@async_test
async def test_unexpected_value_types_keep_the_response_types(hermes_home, cli):
    cli(_listing(None, "x", _machine(["a"], 7, agent_exec="yes"), _machine(None, None, agent_exec=1), _machine("s", "a\ud800b")),
        _results({"id": None, "ok": True}, {"id": "s", "ok": 1}))
    async with make_env(hermes_home) as env:
        data = await env.ok(await env.get("/machines"))
    assert data == {"supported": True, "items": [
        {"name": "", "allowed": False, "reachable": None},
        {"name": "", "allowed": False, "reachable": None},
        {"name": "a?b", "allowed": True, "reachable": None},
    ]}


# -- 실제 실행(임시 스크립트) -------------------------------------------------------------------------------------------
def _fake_hermes_command(monkeypatch, command) -> None:
    package, module = types.ModuleType("hermes_cli"), types.ModuleType("hermes_cli.chat_launch")
    module.hermes_command = command
    package.chat_launch = module
    monkeypatch.setitem(sys.modules, "hermes_cli", package)
    monkeypatch.setitem(sys.modules, "hermes_cli.chat_launch", module)


def _script_cli(monkeypatch, folder: Path, body: str) -> None:
    script = folder / "fake_cli.sh"
    script.write_text(body, encoding="utf-8")
    _fake_hermes_command(monkeypatch, lambda args: ["/bin/sh", str(script), *args])


def _gone(pid: int) -> bool:
    deadline = time.monotonic() + 5  # 부모를 잃은 자식은 시스템이 곧 회수한다
    while time.monotonic() < deadline:
        try:
            os.kill(pid, 0)
        except ProcessLookupError:
            return True
        time.sleep(0.02)
    return False


def test_run_cli_passes_home_closes_stdin_and_returns_stdout_on_failure(tmp_path, monkeypatch):
    _script_cli(monkeypatch, tmp_path, 'cat\necho "$HERMES_HOME|$*|$$|$(ps -o pgid= -p $$ | tr -d " ")"\nexit 1\n')
    home, args, pid, group = machines._run_cli(LIST, tmp_path / "other home", 10).strip().split("|")
    assert (home, args) == (str(tmp_path / "other home"), "machines list --json")
    assert pid == group  # 새 세션이라 자기 그룹의 첫 프로세스다


@pytest.mark.parametrize("ending", ["wait", "exit 0"], ids=["command_hangs", "only_child_hangs"])
def test_ac14_timeout_leaves_no_command_or_child(tmp_path, monkeypatch, ending):
    pids = tmp_path / "pids"
    _script_cli(monkeypatch, tmp_path, f"trap '' TERM\nsleep 60 &\necho \"$$ $!\" > \"{pids}\"\n{ending}\n")
    begun = time.monotonic()
    with pytest.raises(subprocess.TimeoutExpired):
        machines._run_cli(TEST, tmp_path, 2)
    assert time.monotonic() - begun < 15
    command, child = map(int, pids.read_text().split())
    with pytest.raises(ProcessLookupError):  # 직접 띄운 명령은 돌아올 때 이미 회수돼 있다
        os.kill(command, 0)
    assert _gone(child)
