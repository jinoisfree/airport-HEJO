"""플러그인 레이아웃: 설치(3단계)는 `plugin/` 폴더 전체를 `$HERMES_HOME/plugins/hejo_app/`에 복사하는 방식이다.
Hermes 대시보드 로더(매니페스트 읽기 → api 파일 로드 → `router` 마운트)가 그 모양에서 라우터를 찾고 마운트하는지 임시 폴더에서 흉내 낸다.

보호하는 계약: 1.3절 플러그인 마운트(`dashboard/manifest.json`의 `api`, `router`, `/api/plugins/<name>/`), 1.3절 DB 위치 고정.
"""

from __future__ import annotations

import json
import shutil
import sqlite3
import subprocess
import sys
import textwrap
from pathlib import Path
from unittest.mock import Mock, patch

import httpx
import pytest
import yaml

from harness import MOUNT_PREFIX, PLUGIN_ROOT, async_test, load_dashboard_plugin, make_env
from fastapi import FastAPI

IGNORE = shutil.ignore_patterns(".venv", "__pycache__", ".pytest_cache", "tests", "uv.lock")
WEB_SERVICE = "app.hejo.hermes-web"  # `scripts/hermes/lib.sh`의 HEJO_SERVICE_LABEL
COMMIT = "0123456789abcdef0123456789abcdef01234567"


def install_copy(tmp_path: Path) -> Path:
    """3단계 설치 흉내: `plugin/` 폴더를 `<HERMES_HOME>/plugins/hejo_app/`로 복사한다(시험·가상환경은 제외)."""
    target = tmp_path / "hermes_home" / "plugins" / "hejo_app"
    shutil.copytree(PLUGIN_ROOT, target, ignore=IGNORE)
    return target


def test_manifest_declares_api_file_inside_dashboard_folder():
    manifest = json.loads((PLUGIN_ROOT / "dashboard" / "manifest.json").read_text(encoding="utf-8"))
    assert manifest["name"] == "hejo_app"
    api = Path(manifest["api"])
    assert not api.is_absolute()
    resolved = (PLUGIN_ROOT / "dashboard" / api).resolve()
    resolved.relative_to((PLUGIN_ROOT / "dashboard").resolve())  # dashboard 밖이면 로더가 거부한다
    assert resolved.is_file()
    assert manifest["tab"].get("hidden") is True  # 화면 탭을 만들지 않는다


def test_plugin_yaml_is_valid_and_named_hejo_app():
    data = yaml.safe_load((PLUGIN_ROOT / "plugin.yaml").read_text(encoding="utf-8"))
    assert data["name"] == "hejo_app" and data["version"]
    # 계약에 정의된 도구와 훅만 적는다. 실제로 등록하는 것과 같은지는 아래 설치 복사본 시험이 본다.
    from hejo_app.device_tool import TOOL_SCHEMA as DEVICE_SCHEMA
    from hejo_app.choice_tool import TOOL_SCHEMA as CHOICE_SCHEMA
    from hejo_app.finance_tool import TOOL_SCHEMA as FINANCE_SCHEMA
    from hejo_app.head.secure_input_tool import TOOL_SCHEMA as SECURE_SCHEMA
    from hejo_app.head.secure_browser_tool import TOOL_SCHEMA as BROWSER_SCHEMA
    from hejo_app.head.tool import TOOL_SCHEMA as HEAD_SCHEMA
    from hejo_app.head.vault_request_tool import TOOL_SCHEMA as VAULT_SCHEMA, WAIT_SCHEMA
    from hejo_app.hire import plugin_toolsets
    from hejo_app.studio import TOOL_SCHEMA
    from hejo_app.studio.devroom import TOOL_SCHEMA as DEVROOM_SCHEMA

    assert data["provides_tools"] == [
        TOOL_SCHEMA["name"], DEVROOM_SCHEMA["name"], FINANCE_SCHEMA["name"],
        HEAD_SCHEMA["name"], SECURE_SCHEMA["name"], BROWSER_SCHEMA["name"], DEVICE_SCHEMA["name"], VAULT_SCHEMA["name"], WAIT_SCHEMA["name"],
        CHOICE_SCHEMA["name"],
    ] == ["hejo_studio", "hejo_devroom", "hejo_finance", "hejo_head", "hejo_secure_input", "hejo_browser", "hejo_device",
          "hejo_vault_request", "hejo_vault_wait", "hejo_choice"]
    assert plugin_toolsets() == set(data["provides_tools"]) - {"hejo_vault_wait", "hejo_browser"}
    assert data["provides_hooks"] == [
        "pre_tool_call", "transform_tool_result", "post_tool_call", "pre_api_request", "pre_llm_call", "on_session_end", "agent_loop_stopped",
        "post_compaction", "on_skill_lifecycle"]


def test_loader_emulation_mounts_router_under_plugin_prefix(tmp_path):
    installed = install_copy(tmp_path)
    app = FastAPI()
    name = load_dashboard_plugin(installed, app)
    assert name == "hejo_app"
    paths = {r.path for r in app.routes}
    assert f"{MOUNT_PREFIX}/health" in paths and f"{MOUNT_PREFIX}/events" in paths
    assert all(p.startswith(f"{MOUNT_PREFIX}/") for p in paths if p.startswith("/api/plugins/"))


@async_test
async def test_mounted_router_serves_requests_through_asgi_client(hermes_home):
    async with make_env(hermes_home) as env:
        assert [r.path for r in env.app.routes if r.path.endswith("/health")] == [f"{MOUNT_PREFIX}/health"]
        body = await env.ok(await env.get("/health"))
        assert body["contract_version"] == "1" and body["schema_version"] == 4


# 깨끗한 인터프리터에서 설치 복사본을 로더 방식으로 읽어 `app`에 붙인다. 뒤에 붙는 시험 줄은 결과를 `out`에 담는다.
LOAD_INSTALLED = """
import importlib.util, json, os, sys
from pathlib import Path
from unittest.mock import Mock, patch
from fastapi import FastAPI
from fastapi.testclient import TestClient

plugin_dir = Path(sys.argv[1])
dashboard = plugin_dir / "dashboard"
manifest = json.loads((dashboard / "manifest.json").read_text(encoding="utf-8-sig"))
api_path = dashboard / manifest["api"]
api_path.resolve().relative_to(dashboard.resolve())
name = f"hermes_dashboard_plugin_{manifest['name']}"
spec = importlib.util.spec_from_file_location(name, api_path)
mod = importlib.util.module_from_spec(spec)
sys.modules[name] = mod
spec.loader.exec_module(mod)
app = FastAPI()
app.include_router(mod.router, prefix="/api/plugins/" + manifest["name"])
"""


def run_installed(installed: Path, hermes_home: Path, script: str, **env: str) -> tuple[dict, str]:
    """설치 복사본을 별도 프로세스에서 읽고 `script`를 돌린다. (`out`, stderr)."""
    # -I: PYTHON* 환경 변수와 현재 폴더를 쓰지 않는다(소스 폴더가 sys.path에 새지 않는다). HERMES_HOME은 임시 폴더.
    proc = subprocess.run(
        [sys.executable, "-I", "-c", LOAD_INSTALLED + textwrap.dedent(script) + "print(json.dumps(out))", str(installed)],
        capture_output=True, text=True, cwd=hermes_home.parent, timeout=60,
        env={"HERMES_HOME": str(hermes_home), "HOME": str(hermes_home.parent), **env},
    )
    assert proc.returncode == 0, proc.stderr[-2000:]
    return json.loads(proc.stdout.strip().splitlines()[-1]), proc.stderr


def test_installed_copy_loads_in_a_clean_interpreter_without_hermes(tmp_path, hermes_home):
    """복사본(시험 폴더·`sys.path` 없음)에서 로더 방식으로 읽어도 동작한다: 단독 모듈로 로드되는 `plugin_api.py`가
    플러그인 루트를 `sys.path`에 넣어 `hejo_app` 패키지를 찾고, Hermes가 없으면 Hermes 의존 경로만 503으로 알린다."""
    installed = install_copy(tmp_path)
    out, _ = run_installed(
        installed, hermes_home,
        """
        import hejo_app
        out = {"package_from": str(Path(hejo_app.__file__).resolve().parent.parent)}
        root = importlib.util.spec_from_file_location("installed_plugin", plugin_dir / "__init__.py")
        plugin = importlib.util.module_from_spec(root)
        sys.modules[root.name] = plugin
        root.loader.exec_module(plugin)
        from installed_plugin.hejo_app import adapter
        ctx = Mock(profile_name="default")
        with patch.object(adapter, "tool_home_profile", return_value="default"):
            plugin.register(ctx)
        out["tools"] = [call.kwargs["name"] for call in ctx.register_tool.call_args_list]
        out["hooks"] = [call.args[0] for call in ctx.register_hook.call_args_list]
        with TestClient(app) as client:
            r = client.get("/api/plugins/hejo_app/health")
            out["health"] = [r.status_code, r.json().get("plugin")]
            r = client.post("/api/plugins/hejo_app/projects", json={"name": "임시"})
            out["create"] = r.status_code
            r = client.get("/api/plugins/hejo_app/hire/templates")
            out["templates"] = [r.status_code, r.json()["error"]["code"]]
        out["hermes_loaded"] = sorted(m for m in sys.modules if m.split(".")[0] in ("hermes_cli", "tui_gateway", "hermes_constants"))
        """,
    )
    assert Path(out["package_from"]).resolve() == installed.resolve()  # 복사본의 패키지를 읽었다
    declared = yaml.safe_load((installed / "plugin.yaml").read_text(encoding="utf-8"))
    # 기본 홈에서는 독립 직원에게만 필요한 대기 도구를 등록하지 않는다.
    assert sorted([*out["tools"], "hejo_vault_wait"]) == sorted(declared["provides_tools"])
    assert sorted(out["hooks"]) == sorted(declared["provides_hooks"])
    assert out["health"] == [200, "hejo_app"]
    assert out["create"] == 201
    assert out["templates"] == [503, "hermes_unavailable"]
    assert out["hermes_loaded"] == []
    assert (hermes_home / "hejo_app" / "hejo.db").exists()  # DB는 시작 프로필 홈 아래


# 본체가 켜졌는가: 배경 작업, 직원 도구 통로, 실행 기록
BODY = """
from hejo_app import runtime

folder = Path(os.environ["HERMES_HOME"]) / "hejo_app"
health = "/api/plugins/hejo_app/health"

def body():
    started = runtime._current is not None and bool(runtime._current.tasks)
    return [started, (folder / "tool.sock").exists(), (folder / "running.json").exists()]
"""


@pytest.mark.parametrize("service", [WEB_SERVICE, "ai.hermes.gateway", "0", None])
def test_only_the_web_service_starts_the_body_without_a_request(tmp_path, hermes_home, service):
    """R-01: HEJO 웹 서비스는 켜지기만 해도 본체가 돈다. 게이트웨이 같은 다른 프로세스에서는 첫 플러그인 요청이 켠다."""
    installed = install_copy(tmp_path)
    (installed / ".installed-commit").write_text(COMMIT + "\n", encoding="utf-8")
    out, _ = run_installed(
        installed, hermes_home,
        BODY + textwrap.dedent(
            """
            with TestClient(app) as client:
                out = {"before": body(), "health": client.get(health).status_code, "after": body()}
            out["pid"], out["record"] = os.getpid(), json.loads((folder / "running.json").read_text())
            """
        ),
        **({"XPC_SERVICE_NAME": service} if service else {}),
    )
    assert out["before"] == [service == WEB_SERVICE] * 3
    assert out["health"] == 200 and out["after"] == [True] * 3
    assert (out["record"]["commit"], out["record"]["pid"]) == (COMMIT, out["pid"])


def test_a_failed_start_keeps_the_web_service_up_and_the_next_request_starts_the_body(tmp_path, hermes_home):
    """R-01: 켜다 난 예외가 새면 웹 서비스 전체가 뜨지 못한다. 종류만 적고, 다음 플러그인 요청이 다시 켠다."""
    out, log = run_installed(
        install_copy(tmp_path), hermes_home,
        BODY + textwrap.dedent(
            """
            build = runtime.build_runtime

            def fail_once(*args, **options):
                runtime.build_runtime = build
                raise RuntimeError("secret /private/place")

            runtime.build_runtime = fail_once
            app.get("/api/status")(lambda: {})
            with TestClient(app) as client:
                out = {"status": client.get("/api/status").status_code, "before": body(),
                       "health": client.get(health).status_code, "after": body()}
            """
        ),
        XPC_SERVICE_NAME=WEB_SERVICE,
    )
    assert (out["status"], out["before"]) == (200, [False] * 3)
    assert (out["health"], out["after"]) == (200, [True] * 3)
    assert "RuntimeError" in log and "secret" not in log and "/private/place" not in log


@async_test
async def test_studio_lock_at_start_is_retried_on_the_first_request(hermes_home, monkeypatch, caplog):
    """기본 DB는 열리고 개발실의 별도 쓰기 연결만 잠겼다가 첫 요청 전에 풀린다."""
    from hejo_app import api, runtime
    from hejo_app.adapter import GatewayRunner

    monkeypatch.setenv("XPC_SERVICE_NAME", WEB_SERVICE)
    monkeypatch.setattr(runtime.Runtime, "ensure_background", lambda rt: rt.engine.bind_loop())
    watch, tools = Mock(), Mock()
    monkeypatch.setattr(GatewayRunner, "watch_sessions", watch)
    monkeypatch.setattr(runtime, "_attach_tools", tools)
    attach, connect = runtime._attach_local_studio, sqlite3.connect
    attempts = []

    def locked_once(rt):
        attempts.append(rt)
        if len(attempts) == 1:
            def no_wait(path, **kwargs):
                return connect(path, **dict(kwargs, timeout=0))

            with rt.store.txn(), patch.object(sqlite3, "connect", no_wait):
                attach(rt)
        else:
            attach(rt)

    monkeypatch.setattr(runtime, "_attach_local_studio", locked_once)
    app = FastAPI()
    app.include_router(api.router)
    try:
        async with app.router.lifespan_context(app):
            assert "OperationalError" in caplog.text
            async with httpx.AsyncClient(transport=httpx.ASGITransport(app=app), base_url="http://localhost") as client:
                assert [(await client.get("/studio/defaults")).status_code for _ in range(2)] == [200, 200]
            failed, ready = attempts
            with pytest.raises(sqlite3.ProgrammingError):
                failed.store.scalar("SELECT 1")
            assert ready.engine.lead is ready.service.studio_jobs.reads
            tools.assert_called_once_with(ready, hermes_home)
            watch.assert_called_once()
    finally:
        if runtime._current is not None:
            await runtime._current.shutdown()


def test_dependencies_are_declared_for_hermes_compatible_versions():
    """Python·fastapi 요구는 기준 Hermes v1.0.2의 `requires-python`(>=3.11,<3.15)과 `web` 묶음 핀·기본 의존 websockets에 맞춘다(소스 확인 결과)."""
    import tomllib

    data = tomllib.loads((PLUGIN_ROOT / "pyproject.toml").read_text(encoding="utf-8"))
    assert data["project"]["requires-python"] == ">=3.11,<3.15"
    deps = " ".join(data["project"]["dependencies"])
    assert "fastapi==0.133.1" in deps and "starlette==1.9.0" in deps and "websockets==15.0.1" in deps
    assert not any(d.lower().startswith("pyyaml") for d in deps), "Hermes 환경에는 PyYAML이 없다: 런타임 의존에 넣지 않는다"
    assert any(d.startswith("httpx") for d in data["dependency-groups"]["dev"])  # HTTP 시험용
    assert (PLUGIN_ROOT / "uv.lock").is_file()
