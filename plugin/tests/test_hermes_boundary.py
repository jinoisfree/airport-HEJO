"""Hermes 경계(HV15-01.T1, 계약 1.7절·ARCHITECTURE 3절): 플러그인의 Hermes import는 선언 파일 `hermes_surface.json`의 `imports` 안에만 있고,
Hermes 모듈의 밑줄 이름 접근·속성 대입이 없으며, Hermes import는 함수 안(지연)에서만 한다. 실제 Hermes는 import하지 않는다(AST만 읽는다)."""

from __future__ import annotations

import ast
import json
from pathlib import Path

PACKAGE = Path(__file__).resolve().parents[1] / "hejo_app"
PLUGIN_ROOT = PACKAGE.parent
HERMES_ROOTS = {"hermes_cli", "tui_gateway", "hermes_constants", "hermes_state", "agent", "hermes", "tools", "gateway", "persistence",
                "persistence_assembly", "hermes_state_registry", "storage_errors", "sqlite_support", "cron", "plugins", "providers", "pm", "utils"}


def _surface() -> dict:
    return json.loads((PACKAGE / "hermes_surface.json").read_text(encoding="utf-8"))


def _python_files() -> list[Path]:
    return sorted([*PACKAGE.glob("*.py"), PLUGIN_ROOT / "__init__.py", PLUGIN_ROOT / "dashboard" / "plugin_api.py"])


def _hermes_imports(tree: ast.AST) -> list[tuple[str, str | None, int]]:
    found = []
    for node in ast.walk(tree):
        if isinstance(node, ast.Import):
            found += [(a.name, None, node.lineno) for a in node.names if a.name.split(".")[0] in HERMES_ROOTS]
        elif isinstance(node, ast.ImportFrom) and node.level == 0 and node.module and node.module.split(".")[0] in HERMES_ROOTS:
            found += [(node.module, a.name, node.lineno) for a in node.names]
    return found


def test_every_hermes_import_is_declared_in_the_surface_file():
    declared = {(i["module"], i.get("name")) for i in _surface()["imports"]}
    declared_modules = {m for m, _ in declared}
    undeclared = []
    for path in _python_files():
        for module, name, line in _hermes_imports(ast.parse(path.read_text(encoding="utf-8"))):
            if name is None:
                ok = module in declared_modules  # `import persistence`처럼 모듈째 가져오면 선언된 이름만 속성으로 쓴다(아래 시험)
            elif name in ("messages", "sessions") and module == "persistence.conversation":
                ok = f"{module}.{name}" in declared_modules
            else:
                ok = (module, name) in declared
            if not ok:
                undeclared.append(f"{path.name}:{line} {module}:{name}")
    assert undeclared == []


def test_literal_gateway_methods_are_declared_in_the_surface_file():
    declared = {entry["name"] for entry in _surface()["gateway"]["methods"]}
    method_index = {"rpc": 1, "call": 1, "request": 0}
    undeclared = []
    for path in PACKAGE.rglob("*.py"):
        for node in ast.walk(ast.parse(path.read_text(encoding="utf-8"))):
            if not isinstance(node, ast.Call) or not isinstance(node.func, ast.Attribute):
                continue
            index = method_index.get(node.func.attr)
            if index is None:
                continue
            method = node.args[index] if len(node.args) > index else next(
                (kw.value for kw in node.keywords if kw.arg == "method"), None
            )
            if isinstance(method, ast.Constant) and isinstance(method.value, str) and method.value not in declared:
                undeclared.append(f"{path.name}:{node.lineno} {method.value}")
    assert not undeclared, undeclared


def test_module_imports_only_touch_declared_names_and_no_underscore_names_or_assignments():
    """`import persistence`·`from persistence.conversation import messages as msgs` 뒤의 속성 접근은 선언된 이름만, 밑줄 이름은 없다,
    Hermes 모듈 속성에 대입하지 않는다(core override 금지)."""
    declared: dict[str, set[str]] = {}
    for item in _surface()["imports"]:
        declared.setdefault(item["module"], set()).add(item.get("name"))
    problems = []
    for path in _python_files():
        tree = ast.parse(path.read_text(encoding="utf-8"))
        aliases: dict[str, str] = {}
        for node in ast.walk(tree):
            if isinstance(node, ast.Import):
                for a in node.names:
                    if a.name.split(".")[0] in HERMES_ROOTS:
                        aliases[a.asname or a.name] = a.name
            elif isinstance(node, ast.ImportFrom) and node.module == "persistence.conversation":
                for a in node.names:
                    aliases[a.asname or a.name] = f"persistence.conversation.{a.name}"
        for node in ast.walk(tree):
            if isinstance(node, ast.Attribute) and isinstance(node.value, ast.Name) and node.value.id in aliases:
                module = aliases[node.value.id]
                if node.attr.startswith("_") or node.attr not in declared.get(module, set()):
                    problems.append(f"{path.name}:{node.lineno} {module}.{node.attr}")
                if isinstance(node.ctx, (ast.Store, ast.Del)):
                    problems.append(f"{path.name}:{node.lineno} assigns {module}.{node.attr}")
            if isinstance(node, ast.ImportFrom) and node.module and node.module.split(".")[0] in HERMES_ROOTS:
                problems += [f"{path.name}:{node.lineno} {node.module}:{a.name}" for a in node.names if a.name.startswith("_")]
    assert problems == []


def test_hermes_is_imported_only_inside_functions():
    for path in _python_files():
        tree = ast.parse(path.read_text(encoding="utf-8"))
        top = [n for n in tree.body if isinstance(n, (ast.Import, ast.ImportFrom))]
        assert not _hermes_imports(ast.Module(body=top, type_ignores=[])), f"{path.name}: 모듈 최상위에서 Hermes를 import한다"


def test_surface_file_shape():
    surface = _surface()
    assert {"module": "cron.plugin_api", "name": "ensure_named_job", "required": False} in surface["imports"]
    context = surface["plugin_context"]
    assert context["required"] is False
    assert context["device_toolset"] == "hejo_device"
    assert {"register_tool", "profile_name"} <= set(context["members"])
    assert "session_id" in context["handler_kwargs"]
    assert not any(method["name"].startswith("device.") for method in surface["gateway"]["methods"])
    assert surface["hermes_min"] == "1.0.2"
    assert surface["gateway"]["protocol"] == "hermes-gateway-v1"
    methods = surface["gateway"]["methods"]
    assert len({m["name"] for m in methods}) == len(methods)
    assert all(isinstance(m["required"], bool) and isinstance(m["sample_params"], dict) for m in methods)
    optional = {m["name"] for m in methods if not m["required"]}
    assert optional == {
        "session.redirect", "client.capabilities", "profiles.describe", "profiles.configure", "projects.for_cwd", "projects.create",
        "vault.list", "vault.add", "vault.update", "vault.remove", "vault.sources", "vault.source.set",
        "vault.lock", "vault.unlock", "cron.manage", "session.prune",
    }
