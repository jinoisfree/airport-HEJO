"""실제 Hermes 없이 스킬 장터 종단 시험 도구(compat_skills.py)의 판정과 보고 줄을 검사한다.

도구가 어긋난 관측을 실패로 보고하는지가 핵심이다: 다른 직원의 파일이 바뀜, 키 값이 기록에 남음, 교체 뒤 폴더가 달라짐 등.
"""
import io
import json
import secrets
import shutil
import subprocess
import sys
import threading
import unittest
import urllib.error
import urllib.request
from contextlib import redirect_stdout
from pathlib import Path
from types import SimpleNamespace

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import compat_skills as cs
import fake_model_server as fake


def lines(run):
    output = io.StringIO()
    with redirect_stdout(output):
        run()
    return output.getvalue().splitlines()


class RuleTests(unittest.TestCase):
    """handoff 4.1·4.2절 표를 그대로 옮긴 기대값."""

    def test_precheck(self):
        ledger = {"official/a/x": {"name": "x"}, "clawhub/short": {"name": "short"}}
        skills = [{"name": "x", "enabled": True}, {"name": "mine", "enabled": True}]
        for expected, identifier, names, books, listed, statuses, source in (
            ("already", "official/a/x", ["x"], ledger, skills, {}, ""),
            ("already_disabled", "official/a/x", ["x"], ledger, [{"name": "x", "enabled": False}], {}, ""),
            ("already", "short", ["short"], ledger, skills, {}, "clawhub"),
            ("install", "short", ["short"], ledger, skills, {"short": 404}, "github"),
            ("name_taken", "official/b/x", ["x"], ledger, skills, {"x": 200}, ""),
            ("name_taken", "official/b/mine", ["mine"], ledger, skills, {"mine": 404}, ""),
            ("name_taken", "official/b/y", ["y", "hidden"], ledger, skills, {"y": 404, "hidden": 200}, ""),
            ("unverified", "official/b/y", ["y"], ledger, skills, {"y": 502}, ""),
            ("unverified", "official/b/y", ["y"], ledger, skills, {}, ""),
            ("unverified", "official/b/y", ["y", None], ledger, skills, {"y": 404}, ""),
            ("unverified", "official/b/y", ["y"], None, skills, {"y": 404}, ""),
            ("unverified", "official/b/y", ["y"], ledger, None, {"y": 404}, ""),
            ("install", "official/b/y", ["y", "z"], ledger, skills, {"y": 404, "z": 404}, ""),
        ):
            with self.subTest(expected=expected, identifier=identifier, names=names):
                self.assertEqual(cs.precheck(identifier, names, books, listed, statuses, source), expected)

    def test_verdict(self):
        fixed = {"identifier": "official/a/x", "name": "x", "action": "skills-install-x", "pid": 7}
        done = {"name": "skills-install-x", "pid": 7, "running": False, "exit_code": 0}
        ledger = {"official/a/x": {"name": "x"}}
        hub = [{"name": "x", "enabled": True, "provenance": "hub"}]
        for expected, status, books, listed in (
            ("done", done, ledger, hub),
            ("disabled", done, ledger, [{"name": "x", "enabled": False, "provenance": "hub"}]),
            ("unlisted", done, ledger, []),
            ("unlisted", done, ledger, [{"name": "x", "enabled": True, "provenance": "agent"}]),
            ("other_source", done, {"official/b/x": {"name": "x"}}, hub),
            ("failed", done, {}, []),
            ("failed", {**done, "exit_code": 1}, ledger, hub),
            ("done", {**done, "pid": 8}, ledger, hub),  # pid가 다르면 장부와 목록으로만 판정
            ("not_installed", {**done, "pid": 8}, {}, hub),
            ("not_installed", None, {}, []),
            ("not_installed", {**done, "exit_code": None}, {}, []),
            ("not_installed", {**done, "running": True, "exit_code": None}, {}, []),
            ("checking", done, None, hub),
            ("checking", done, ledger, None),
        ):
            with self.subTest(expected=expected, status=status):
                self.assertEqual(cs.verdict(fixed, status, books, listed), expected)

    def test_key_decision(self):
        free = {"name": "K", "blocked": None}
        platforms = [{"id": "telegram", "env_vars": [{"key": "BOT"}]}]
        row = {"is_set": False, "category": "skill", "provider": "", "provider_profiles": [], "channel_managed": False}
        for expected, name, requirement, listed, env in (
            ("save", "K", free, platforms, {}),
            ("save", "K", free, platforms, {"K": row}),
            ("save", "K", free, platforms, {"K": {**row, "category": "tool"}}),
            ("set", "K", free, platforms, {"K": {**row, "is_set": True}}),
            ("set", "K", free, platforms, {"K": {k: v for k, v in row.items() if k != "is_set"}}),
            ("login", "K", free, platforms, {"K": {**row, "provider": "openai"}}),
            ("login", "K", free, platforms, {"K": {**row, "provider_profiles": ["a"]}}),
            ("login", "K", free, platforms, {"K": {**row, "channel_managed": True}}),
            ("login", "K", free, platforms, {"K": {**row, "category": "provider"}}),
            ("login", "K", free, platforms, {"K": {**row, "category": "", "is_set": True}}),
            ("set", "K", free, platforms, {"K": {**row, "category": "custom", "is_set": True}}),
            ("unverified", "K", free, platforms, {"K": {**row, "category": "custom"}}),
            ("login", "K", free, platforms, {"K": {**row, "category": "custom", "is_set": True, "provider": "x"}}),
            ("messaging", "BOT", {"name": "BOT", "blocked": None}, platforms, {}),
            ("reserved", "K", {"name": "K", "blocked": "reserved"}, platforms, {}),
            ("referenced", "K", {"name": "K", "blocked": "referenced"}, platforms, {}),
            ("unverified", "K", {"name": "K", "blocked": "unverified"}, platforms, {}),
            ("unverified", "K", {"name": "K", "blocked": "new-word"}, platforms, {}),
            ("unverified", "K", {"name": "K"}, platforms, {}),
            ("unverified", "K", {"name": "OTHER", "blocked": None}, platforms, {}),
            ("unverified", "K", None, platforms, {}),
            ("unverified", "K", free, None, {}),
            ("unverified", "K", free, platforms, None),
            ("unverified", "K", free, platforms, {"K": "broken"}),
        ):
            with self.subTest(expected=expected, requirement=requirement, env=env):
                self.assertEqual(cs.key_decision(name, requirement, listed, env), expected)

    def test_text_helpers(self):
        text = "---\nname: \"demo\"\ndescription: x\n---\n\n# Demo\n\nRepeat line here for the check.\nRepeat line here for the check.\n" \
               "The only plain sentence long enough.\nA `quoted` line that is long enough too.\n"
        self.assertEqual(cs.frontmatter_name(text), "demo")
        self.assertIsNone(cs.frontmatter_name("# no front matter"))
        self.assertEqual(cs.unique_line(text), "The only plain sentence long enough.")
        self.assertIsNone(cs.unique_line("---\nname: x\n---\nshort\n"))
        self.assertFalse(cs.has_requirements(text))
        self.assertTrue(cs.has_requirements("---\nname: x\nprerequisites:\n  commands: [jq]\n---\n"))


class ReportTests(unittest.TestCase):
    def test_failed_check_is_reported_and_later_steps_still_run(self):
        report = cs.Report()

        def broken():
            raise RuntimeError("/private/path tok_example_secret")

        def stopped():
            raise cs.Stop("HTTP 502")

        out = lines(lambda: (report.step("01 AC-01", "첫째", broken), report.step("01 AC-02", "둘째", stopped),
                             report.step("01 AC-03", "셋째", lambda: report.add(True, "01 AC-03", "셋째", "1건"))))
        self.assertEqual(out, ["FAIL skills [01 AC-01] 첫째: 검사 중단(RuntimeError)", "FAIL skills [01 AC-02] 둘째: HTTP 502",
                               "PASS skills [01 AC-03] 셋째: 1건"])
        self.assertEqual((report.total, report.failed), (3, 2))

    def test_observed_line(self):
        self.assertEqual(lines(lambda: cs.Report().observed("exit_code", 0)), ["OBSERVED skills exit_code=0"])


class Isolated(unittest.TestCase):
    """도구가 허용하는 모양(/tmp/hcc.XXXXXX)의 임시 폴더."""

    def setUp(self):
        self.root = Path("/tmp").resolve() / ("hcc." + secrets.token_hex(3))
        (self.root / "h/.hermes/profiles").mkdir(parents=True)
        (self.root / "public").mkdir()
        self.addCleanup(shutil.rmtree, self.root, True)
        self.hh = self.root / "h/.hermes"

    def run_for(self, api):
        args = SimpleNamespace(root=self.root, src=self.root / "hermes", hermes_bin=self.root / "bin/hermes")
        report = cs.Report()
        return cs.Run(args, api, report, SimpleNamespace()), report


class EnvApi:
    """PUT /api/env를 A의 .env에 쓰는 가짜 Hermes. `side`로 어긋난 동작을 끼운다."""

    def __init__(self, hh, side=None, status=200):
        self.hh, self.side, self.status = hh, side, status
        self.extra = {}

    def home(self, profile):
        return self.hh if profile == "default" else self.hh / "profiles" / profile

    def call(self, method, path, body=None, query=None):
        profile = (query or {}).get("profile") or (body or {}).get("profile")
        if (method, path) == ("GET", "/api/env"):
            env = self.home(profile) / ".env"
            names = [line.split("=", 1)[0] for line in env.read_text().splitlines()] if env.is_file() else []
            return 200, {name: {"is_set": True} for name in [*names, *self.extra.get(profile, [])]}
        if (method, path) == ("PUT", "/api/env"):
            if self.status == 200:
                with (self.home(profile) / ".env").open("a") as stream:
                    stream.write(f"{body['key']}={body['value']}\n")
            if self.side:
                self.side(self)
            return self.status, {"ok": True}
        return 404, None


class KeyTests(Isolated):
    def setUp(self):
        super().setUp()
        for name in (cs.EMPLOYEES["a"], cs.EMPLOYEES["b"]):
            (self.hh / "profiles" / name).mkdir()
            (self.hh / "profiles" / name / "config.yaml").write_text("model:\n  api_key: fake-model-key\n")
        (self.hh / "config.yaml").write_text("model:\n  api_key: fake-model-key\n")
        (self.hh / "profiles" / cs.EMPLOYEES["b"] / ".env").write_text("OTHER=1\n")

    def save(self, api):
        run, report = self.run_for(api)
        out = lines(lambda: run.save_key("08 AC-02", "새 키", cs.NEW_KEY, (run.b, "default")))
        return out, report, run

    def test_clean_save_passes_without_printing_the_value(self):
        out, report, run = self.save(EnvApi(self.hh))
        self.assertEqual(report.failed, 0, out)
        self.assertEqual(len(out), 4)
        self.assertTrue(run.secrets and not any(run.secrets[0] in line or str(self.root) in line for line in out))

    def test_other_employee_file_change_fails(self):
        for target in ("profiles/" + cs.EMPLOYEES["b"] + "/config.yaml", "profiles/" + cs.EMPLOYEES["b"] + "/.env", "config.yaml", "auth.json",
                       "profiles/" + cs.EMPLOYEES["a"] + "/config.yaml", "profiles/" + cs.EMPLOYEES["a"] + "/auth.json"):
            with self.subTest(target=target):
                path = self.hh / target
                old = path.read_bytes() if path.is_file() else None
                out, report, _ = self.save(EnvApi(self.hh, side=lambda api, path=path: path.write_text("changed\n")))
                self.assertEqual(report.failed, 1 if not target.endswith(".env") else 2, out)
                self.assertTrue(any(line.startswith("FAIL skills [08 AC-02]") and "바뀐 파일" in line for line in out), out)
                path.write_bytes(old) if old is not None else path.unlink()
                (self.hh / "profiles" / cs.EMPLOYEES["a"] / ".env").unlink()

    def test_other_key_state_change_fails(self):
        def side(api):
            api.extra[cs.EMPLOYEES["b"]] = ["MODEL_KEY"]

        out, report, _ = self.save(EnvApi(self.hh, side=side))
        self.assertEqual(report.failed, 1, out)
        self.assertTrue(any(line.startswith("FAIL") and "달라진 상태 1건" in line for line in out), out)

    def test_rejected_save_fails(self):
        out, report, _ = self.save(EnvApi(self.hh, status=400))
        self.assertGreaterEqual(report.failed, 3, out)
        self.assertIn("FAIL skills [08 AC-02] 새 키: A에 저장되고 GET /api/env의 is_set이 참: HTTP 400", out)


class LeakTests(Isolated):
    def check(self, files):
        run, report = self.run_for(SimpleNamespace())
        run.secrets = ["tok_example_t7_unit"]
        (self.root / "gateway.log").write_text("started\n")
        (self.root / "model.log").write_text("12:00:00 POST /v1/chat/completions scenario=text priv=no\n")
        for relative, text in files.items():
            path = self.root / relative
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(text)
        return lines(run.leaks), report

    def test_clean_records_pass(self):
        out, report = self.check({"h/.hermes/logs/agent.log": "nothing\n"})
        self.assertEqual(report.failed, 0, out)

    def test_key_value_in_any_record_fails(self):
        for relative in ("gateway.log", "h/.hermes/logs/errors.log", "h/.hermes/hejo_app/hejo.db", "h/.hermes/profiles/x/logs/agent.log"):
            with self.subTest(relative=relative):
                out, report = self.check({relative: "saved tok_example_t7_unit\n"})
                self.assertEqual(report.failed, 1, out)
                self.assertTrue(out[0].startswith("FAIL skills [08 AC-03·04]") and "tok_example" not in out[0], out)
                (self.root / relative).unlink()

    def test_private_text_in_records_or_ai_requests_fails(self):
        out, report = self.check({"h/.hermes/logs/agent.log": cs.PRIVATE_MARK + "abc\n"})
        self.assertTrue(out[1].startswith("FAIL skills [05 AC-08]"), out)
        (self.root / "h/.hermes/logs/agent.log").unlink()
        out, report = self.check({"model.log": "12:00:00 POST /v1/chat/completions scenario=skill_explain priv=yes\n"})
        self.assertTrue(out[1].startswith("FAIL skills [05 AC-08]") and "AI 요청 1건" in out[1], out)


class ReplaceTests(Isolated):
    def setUp(self):
        super().setUp()
        self.name = "kept"
        self.folder = self.hh / "profiles" / cs.EMPLOYEES["a"] / "skills/cat" / self.name
        self.folder.mkdir(parents=True)
        (self.folder / "SKILL.md").write_text(f"---\nname: {self.name}\n---\nbody\n")
        self.api = SimpleNamespace(call=self.call)
        self.listed = [{"name": self.name, "provenance": "hub", "enabled": True}]

    def call(self, method, path, body=None, query=None):
        if path == "/health":
            return 200, {}
        if path == "/api/skills":
            return 200, self.listed
        return 404, None

    def state(self, notes=None):
        run, _ = self.run_for(self.api)
        key = f"{run.a}/{self.name}"
        (self.root / "skills-state.json").write_text(json.dumps({
            "folders": {key: cs.tree_hash(self.folder)}, "notes": notes or {}, "stored": None, "official": self.name}))

    def replaced(self):
        run, report = self.run_for(self.api)
        run.notes = lambda: {"skills-sh/o/r/n": ("digest", "{}")}
        return lines(run.replaced), report

    def test_same_values_pass(self):
        self.state({"skills-sh/o/r/n": ["digest", "{}"]})
        out, report = self.replaced()
        self.assertEqual(report.failed, 0, out)

    def test_changed_folder_missing_rows_and_missing_skill_fail(self):
        self.state({"skills-sh/o/r/n": ["other", "{}"]})
        (self.folder / "SKILL.md").write_text(f"---\nname: {self.name}\n---\nchanged\n")
        self.listed = []
        out, report = self.replaced()
        self.assertEqual(report.failed, 3, out)
        self.assertIn("FAIL skills [07 AC-01] 플러그인 교체 전후 설치한 스킬·직접 만든 스킬의 폴더 해시가 같음: 달라진 폴더 1개", out)

    def test_missing_state_fails(self):
        out, report = self.replaced()
        self.assertEqual(out, ["FAIL skills [07 AC-01] 플러그인 교체 뒤 대조: 교체 전 값 없음"])


class PrepareTests(Isolated):
    def prepare(self, source):
        plugin = self.root / "repo-plugin"
        (plugin / "hejo_app").mkdir(parents=True, exist_ok=True)
        (plugin / "hejo_app/skill_notes.py").write_text(source)
        target = self.hh / "plugins/hejo_app/hejo_app"
        target.mkdir(parents=True, exist_ok=True)
        (target / "skill_notes.py").write_text(source)
        (self.root / "hermes/optional-skills").mkdir(parents=True, exist_ok=True)
        args = SimpleNamespace(root=self.root, plugin_root=plugin, public_port=45678, src=self.root / "hermes", fixtures=True)
        result = []
        out = lines(lambda: result.append(cs.prepare(args)))
        return result[0], out, (target / "skill_notes.py").read_text()

    def test_only_the_address_line_changes(self):
        source = 'A = 1\nRAW_BASE = "https://raw.githubusercontent.com"\nB = "https://raw.githubusercontent.com/x"\n'
        code, out, patched = self.prepare(source)
        self.assertEqual(code, 0, out)
        self.assertEqual(patched, source.replace('RAW_BASE = "https://raw.githubusercontent.com"', 'RAW_BASE = "http://127.0.0.1:45678"'))
        self.assertTrue((self.root / "hermes/optional-skills" / cs.FIXTURE_ROOTS[1] / cs.TWIN / "SKILL.md").is_file())
        self.assertTrue((self.hh / "plugins" / cs.PROBE_PLUGIN / "dashboard/plugin_api.py").is_file())

    def test_missing_or_repeated_constant_fails(self):
        for source in ("A = 1\n", 'RAW_BASE = "https://raw.githubusercontent.com"\nRAW_BASE = "https://raw.githubusercontent.com"\n'):
            with self.subTest(source=source):
                code, out, patched = self.prepare(source)
                self.assertEqual(code, 1)
                self.assertTrue(out[0].startswith("FAIL skills [준비]"), out)
                self.assertEqual(patched, source)

    def test_refuses_other_folders(self):
        with self.assertRaises(SystemExit):
            cs.checked_root(HERE)


class PublicServerTests(unittest.TestCase):
    def setUp(self):
        self.dir = Path("/tmp").resolve() / ("hcct-pub." + secrets.token_hex(4))
        self.dir.mkdir()
        self.addCleanup(shutil.rmtree, self.dir, True)
        self.server = cs._PublicServer(("127.0.0.1", 0), cs.public_handler(self.dir))
        threading.Thread(target=self.server.serve_forever, daemon=True).start()
        self.addCleanup(self.server.server_close)
        self.addCleanup(self.server.shutdown)
        self.base = f"http://127.0.0.1:{self.server.server_address[1]}"
        (self.dir / "routes.json").write_text(json.dumps({
            "/open": {"body": "public text"}, "/locked": {"body": "private text", "auth_only": True},
            "/moved": {"redirect": "/open"}, "/drop": {"drop": True}}))

    def get(self, path, headers=None):
        opener = urllib.request.build_opener(type("NoRedirect", (urllib.request.HTTPRedirectHandler,),
                                                  {"redirect_request": lambda *args, **kwargs: None}))
        try:
            with opener.open(urllib.request.Request(self.base + path, headers=headers or {}), timeout=5) as response:
                return response.status, response.read().decode()
        except urllib.error.HTTPError as exc:
            return exc.code, ""
        except (urllib.error.URLError, OSError):
            return 0, ""

    def test_routes_and_request_log(self):
        self.assertEqual(self.get("/open"), (200, "public text"))
        self.assertEqual(self.get("/locked"), (404, ""))
        self.assertEqual(self.get("/locked", {"Authorization": "Bearer tok_example_unit", "Cookie": "a=tok_example_cookie"}), (200, "private text"))
        self.assertEqual(self.get("/moved")[0], 302)
        self.assertEqual(self.get("/drop")[0], 0)
        self.assertEqual(self.get("/unknown")[0], 404)
        raw = (self.dir / "requests.jsonl").read_text()
        rows = [json.loads(line) for line in raw.splitlines()]
        self.assertEqual([(row["path"], row["auth"], row["cookie"], row["status"]) for row in rows], [
            ("/open", False, False, 200), ("/locked", False, False, 404), ("/locked", True, True, 200),
            ("/moved", False, False, 302), ("/drop", False, False, 0), ("/unknown", False, False, 404)])
        self.assertNotIn("tok_example", raw)


class FakeModelTests(unittest.TestCase):
    TOOLS = [{"type": "function", "function": {"name": "skill_view", "description": "Load a skill"}}]

    def view(self, system, tools=None, extra=()):
        line = "The only plain sentence long enough."
        user = {"role": "user", "content": f"확인 [[skill-view:demo-skill:{cs.sha(line)}]]"}
        body = {"messages": [{"role": "system", "content": system}, user, *extra], "tools": self.TOOLS if tools is None else tools}
        return fake._skills_plan(body)

    def test_first_request_reports_whether_the_name_is_in_context(self):
        name, plan, fields = self.view("skills: demo-skill, other")
        self.assertEqual((name, plan["tool"]), ("skill_view", ("skill_view", {"name": "demo-skill"})))
        self.assertIn("named=yes", fields.split())
        self.assertIn("named=no", self.view("skills: demo-skill-2, other")[2].split())
        self.assertEqual(self.view("skills: demo-skill", tools=[{"type": "function", "function": {"name": "terminal"}}])[0], "skill_view_hidden")
        self.assertIsNone(self.view("skills: demo-skill", tools=[]))

    def test_tool_result_line_is_compared_by_hash(self):
        content = json.dumps({"success": True, "content": "# Demo\n\nThe only plain sentence long enough.\n"})
        call = {"role": "assistant", "content": None}
        seen = self.view("x", extra=(call, {"role": "tool", "tool_call_id": "call_skill_view", "content": content}))
        self.assertEqual((seen[0], seen[1]["text"]), ("skill_view_result", "HEJO_SKILL_VIEW_OK"))
        missing = self.view("x", extra=(call, {"role": "tool", "tool_call_id": "call_skill_view", "content": '{"success": false}'}))
        self.assertEqual(missing[1]["text"], "HEJO_SKILL_VIEW_MISSING")
        self.assertIn("line=no", missing[2].split())

    def test_explain_request_logs_hashes_and_marks_only(self):
        public = f"---\nname: n\n---\n{cs.PUBLIC_MARK}0123456789abcdef\n"
        body = {"messages": [{"role": "system", "content": "json only"},
                             {"role": "user", "content": [{"type": "text", "text": "지시"}, {"type": "text", "text": public}]}],
                "response_format": {"type": "json_schema"}}
        other = {"messages": [{"role": "user", "content": "제목을 지어 주세요"}], "response_format": {"type": "json_object"}}
        self.assertIsNone(fake._skills_plan(other))  # 다른 기능의 JSON 요청은 쉬운 설명으로 세지 않는다
        shaped = {**other, "response_format": {"type": "json_schema", "json_schema": {"schema": {"required": list(fake.SKILL_NOTE)}}}}
        self.assertEqual(fake._skills_plan(shaped)[0], "skill_explain")
        leaked = {"messages": [{"role": "user", "content": cs.PRIVATE_MARK + "aa"}]}
        self.assertEqual(fake._skills_plan(leaked)[0], "skill_explain")  # 비공개 글이 표식 없이 와도 AI 호출로 센다
        name, plan, fields = fake._skills_plan(body)
        words = dict(word.split("=", 1) for word in fields.split())
        self.assertEqual(name, "skill_explain")
        self.assertEqual(json.loads(plan["text"]), fake.SKILL_NOTE)
        self.assertEqual((words["priv"], words["pub"]), ("no", "0123456789abcdef"))
        self.assertIn(cs.sha(public), words["parts"].split(","))
        self.assertNotIn("name: n", fields)
        body["messages"][1]["content"].append({"type": "text", "text": cs.PRIVATE_MARK + "ff"})
        self.assertIn("priv=yes", fake._skills_plan(body)[2].split())

    def test_note_fits_contract_limits(self):
        note = fake.SKILL_NOTE
        self.assertEqual(set(note), {"title", "does", "uses", "say", "needs"})
        self.assertTrue(len(note["title"]) <= 40 and len(note["does"]) <= 200 and len(note["say"]) <= 100 and len(note["needs"]) <= 200)
        self.assertTrue(1 <= len(note["uses"]) <= 3 and all(len(use) <= 60 for use in note["uses"]))

    def test_other_requests_fall_through(self):
        self.assertIsNone(fake._skills_plan({"messages": [{"role": "user", "content": "안녕 [[tool]]"}], "tools": self.TOOLS}))
        probe = fake._skills_plan({"messages": [{"role": "user", "content": [{"type": "text", "text": fake.SKILL_PROBE_MARKER}]}]})
        self.assertEqual((probe[0], json.loads(probe[1]["text"])), ("skill_probe", fake.SKILL_PROBE_REPLY))


class CommandLineTests(unittest.TestCase):
    def test_skills_refuses_other_modes_before_any_work(self):
        for extra in (["--static-only"], ["--learning"], ["--vault"], ["--agent-tools"], ["--log-dir", "/tmp/hcct-none"],
                      ["--hermes-src", "/tmp/hcct-none"]):
            with self.subTest(extra=extra):
                result = subprocess.run(["bash", str(HERE / "check-compat.sh"), "--skills", "--hermes-ref", "v1.0.6", *extra],
                                        capture_output=True, text=True, timeout=30)
                self.assertEqual(result.returncode, 2, result.stderr)
                self.assertEqual(result.stdout, "")


if __name__ == "__main__":
    unittest.main()
