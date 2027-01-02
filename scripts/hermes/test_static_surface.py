"""T12. The declared HEJO surface and synthetic candidate sources only."""
import io
import json
import tokenize
import unittest
from contextlib import redirect_stdout
from pathlib import Path, PurePosixPath

from check_compat import Report, run_static
from compat_vault import MANAGERS, ORIGIN
from compat_vault_scope import check_listing


SURFACE = Path(__file__).resolve().parents[2] / "plugin/hejo_app/hermes_surface.json"
PUBLIC = "hermes_cli/data/plugin_api.json"
RPC = "apps/shared/src/gateway-contract.openrpc.json"
LEDGER = "tests/hermes_cli/serve_handler_ledger.json"
GATEWAY = "gateway/fixture.py"
CLI = "hermes_cli/subcommands/gateway.py"
MEMORY = "hermes_cli/subcommands/memory.py"
MACHINES = "hermes_cli/machines_cmd.py"



class Source:
    """Only the path operations used by run_static. No filesystem fallback."""
    def __init__(self, files, path="."):
        self.files = files
        self.path = PurePosixPath(path)

    def joinpath(self, *parts):
        return Source(self.files, self.path.joinpath(*parts))

    __truediv__ = joinpath

    def with_suffix(self, suffix):
        return Source(self.files, self.path.with_suffix(suffix))

    def is_file(self):
        return str(self.path) in self.files

    def read_text(self, **_kwargs):
        return self.files[str(self.path)]

    def rglob(self, pattern):
        return [Source(self.files, name) for name in self.files
                if PurePosixPath(name).is_relative_to(self.path) and PurePosixPath(name).match(pattern)]


def candidate():
    surface = json.loads(SURFACE.read_text(encoding="utf-8"))
    files = {}
    entries = ["hermes_cli.plugins:PluginContext"]
    for item in surface["imports"]:
        module, name = item["module"], item["name"]
        entries.append(f"{module}:{name}")
        path = module.replace(".", "/") + ".py"
        files[path] = files.get(path, "") + f"def {name}(): pass\n"
    files[PUBLIC] = json.dumps({"groups": [{"entries": entries}]})
    files["hermes_cli/plugins.py"] = "VALID_HOOKS = " + repr(surface["plugin_context"]["optional_hooks"])
    files["hermes_cli/plugins_context.py"] = """class PluginContext:
    def register_tool(name, toolset, schema, handler): pass
    def register_hook(): pass
    def profile_name(): pass
"""
    specs, ledger = [], []
    for method in surface["gateway"]["methods"]:
        name = method["name"]
        schema = {"type": "object"}
        if name == "prompt.submit":
            schema.update(required=["text"], properties={"text": {"type": "string"}})
        specs.append({"name": name, "params": [{"schema": schema}]})
        ledger.append({"handler": name, "kind": "rpc", "decision": "authority"})
    files[RPC] = json.dumps({"x-canonical-methods": specs})
    files[LEDGER] = json.dumps(ledger)
    files[GATEWAY] = 'tokens = ["durable-admission-v1", "event-replay-v1", "hermes-gateway-v1"]'
    files[CLI] = '"attach", "--json"'
    files[MEMORY] = '"reset", "off"'
    files["hermes_cli/subcommands/machines.py"] = 'p.add_parser("machines")'
    files[MACHINES] = """def register_cli():
    a = p.add_parser("list")
    a.add_argument("--json")
    b = p.add_parser("test")
    add_json_flag(b)
"""
    return files


class T12Static(unittest.TestCase):
    def setUp(self):
        self.files = candidate()

    def check(self, expected=()):
        report = Report()
        with redirect_stdout(io.StringIO()):
            run_static(Source(self.files), SURFACE, report)
        self.assertCountEqual([name for ok, name, _ in report.items if not ok], expected)
        self.assertEqual(report.failed(), len(expected))
        return {name: reason for _, name, reason in report.items}

    def test_declared_surface(self):
        items = self.check()
        self.assertIn("method prompt.submit 표본 파라미터", items)
        self.assertIn("있음", items["cli machines test --json"])

    def test_cli_requires_exact_literals_in_code(self):
        self.files[CLI] = "commands = ('attach', '--json')"
        self.files[MEMORY] = "commands = ('reset', 'off')"
        self.check()
        self.files[CLI] = "commands = ('attach', '--jsonl') # --json"
        self.files[MEMORY] = "'reset'\ncommands = ('off',)"
        self.check(["cli gateway attach --json", "cli memory reset"])

    def test_public_and_defined(self):
        label = "import hermes_constants:get_default_hermes_root"
        original = self.files[PUBLIC]
        self.files[PUBLIC] = original.replace("get_default_hermes_root", "not_public")
        self.assertIn("공개 API 목록", self.check([label])[label])
        self.files[PUBLIC] = original
        self.files["hermes_constants.py"] = self.files["hermes_constants.py"].replace(
            "get_default_hermes_root", "not_defined")
        self.assertIn("정의가 없음", self.check([label])[label])

    def test_required_methods_ledger_and_sample(self):
        original = self.files[RPC]
        self.files[RPC] = original.replace("prompt.submit", "absent")
        self.check(["method prompt.submit 명세"])
        self.files[RPC] = original.replace('"type": "string"', '"type": "integer"')
        self.check(["method prompt.submit 표본 파라미터"])
        self.files[RPC] = original
        ledger = json.loads(self.files[LEDGER])
        row = next(r for r in ledger if r["handler"] == "prompt.submit")
        for decision in (None, "undecided"):
            with self.subTest(decision=decision):
                row["decision"] = decision
                self.files[LEDGER] = json.dumps(ledger)
                self.check(["method prompt.submit 장부"])
        self.files[LEDGER] = json.dumps([r for r in ledger if r is not row])
        self.check(["method prompt.submit 장부"])

    def test_required_tokens_and_commands(self):
        for path, token, label in (
            (GATEWAY, "durable-admission-v1", "capability durable-admission-v1"),
            (GATEWAY, "event-replay-v1", "capability event-replay-v1"),
            (GATEWAY, "hermes-gateway-v1", "protocol hermes-gateway-v1"),
            (CLI, "attach", "cli gateway attach --json"),
            (CLI, "--json", "cli gateway attach --json"),
            (MEMORY, "off", "cli memory off"),
            (MEMORY, "reset", "cli memory reset"),
        ):
            with self.subTest(token=token):
                self.files = candidate()
                self.files[path] = self.files[path].replace(token, "absent")
                self.check([label])
        self.files = candidate()
        self.files["hermes_cli/chat_launch.py"] = ""
        self.check(["import hermes_cli.chat_launch:hermes_command", "cli hermes_command(argv)"])

    def test_optional_absence_is_visible(self):
        for path, old, label, reason in (
            ("hermes_constants.py", "get_hermes_home", "import hermes_constants:get_hermes_home", "정의가 없음"),
            (RPC, "client.capabilities", "method client.capabilities 명세", "명세에 없음"),
            (LEDGER, "client.capabilities", "method client.capabilities 장부", "미결정"),
            ("hermes_cli/plugins.py", "post_compaction", "PluginContext.register_hook post_compaction", "미확인"),
            ("hermes_cli/plugins_context.py", "handler", "PluginContext.register_tool", "미확인"),
            (MACHINES, "list", "cli machines list --json", "없음"),
            (MACHINES, "test", "cli machines test --json", "없음"),
        ):
            with self.subTest(label=label):
                self.files = candidate()
                self.files[path] = self.files[path].replace(old, "absent")
                self.assertIn(reason, self.check()[label])
        self.files[MACHINES] = "bad ("
        self.assertIn("없음", self.check()["cli machines test --json"])

    def test_optional_absence_is_written_to_the_report(self):
        self.files["hermes_constants.py"] = self.files["hermes_constants.py"].replace("get_hermes_home", "absent")
        self.files[RPC] = self.files[RPC].replace("client.capabilities", "absent")
        output = io.StringIO()
        with redirect_stdout(output):
            run_static(Source(self.files), SURFACE, Report())
        self.assertIn("import hermes_constants:get_hermes_home: 선택 표면 미지원", output.getvalue())
        self.assertIn("method client.capabilities 명세: OpenRPC 명세에 없음", output.getvalue())


class T12Listing(unittest.TestCase):
    def test_synthetic_scope(self):
        manager, peer = MANAGERS
        item = dict(backend=manager, origin=ORIGIN, label="sample-alpha")
        opened = dict(success=True, items=[item], locked=[dict(backend=peer)])
        locked = dict(success=True, items=[], locked=[dict(backend=k) for k in MANAGERS])
        check_listing(opened, "alpha", manager, True)
        check_listing(locked, "alpha", manager, False)
        for sample, unlocked in (
            (opened, False), (locked, True), (dict(opened, items=[item, item]), True),
            (dict(opened, locked=opened["locked"] * 2), True),
            (dict(opened, items=[dict(item, label="sample-beta")]), True),
            (dict(opened, items=[dict(item, backend=peer)]), True),
            (dict(opened, items=[dict(item, origin="https://example.com/other")]), True),
        ):
            with self.subTest(sample=sample), self.assertRaises(ValueError):
                check_listing(sample, "alpha", manager, unlocked)


def known_gaps():
    """Run the original comment-only negative controls."""
    class StaticRequirement(unittest.TestCase):
        def test_comment_only_source_is_not_evidence(self):
            for path, labels in (
                (GATEWAY, ("capability durable-admission-v1", "capability event-replay-v1",
                           "protocol hermes-gateway-v1")),
                (CLI, ("cli gateway attach --json",)),
                (MEMORY, ("cli memory reset", "cli memory off")),
            ):
                with self.subTest(path=path):
                    source = candidate()
                    source[path] = "".join("# " + line + "\n" for line in source[path].splitlines())
                    significant = [token.type for token in tokenize.generate_tokens(io.StringIO(source[path]).readline)
                                   if token.type not in (tokenize.NL, tokenize.ENDMARKER)]
                    self.assertTrue(significant)
                    self.assertEqual(set(significant), {tokenize.COMMENT})
                    report = Report()
                    with redirect_stdout(io.StringIO()):
                        run_static(Source(source), SURFACE, report)
                    self.assertCountEqual([name for ok, name, _ in report.items if not ok], labels)

    return unittest.defaultTestLoader.loadTestsFromTestCase(StaticRequirement)


if __name__ == "__main__":
    unittest.main()
