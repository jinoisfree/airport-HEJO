"""실제 Hermes 없이 스킬 장터 종단 시험 도구(compat_skills.py)의 판정과 보고 줄을 검사한다.

도구가 어긋난 관측을 실패로 보고하는지가 핵심이다: 다른 직원의 파일이 바뀜, 키 값이 기록에 남음, 교체 뒤 폴더가 달라짐 등.
"""
import gzip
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
from unittest import mock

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


def catalog_rows(want_headers=None):
    """목록을 제대로 받았을 때 가짜 공개 서버가 남기는 두 줄."""
    headers = want_headers or [["host", None], ["accept", "application/json"], ["accept-encoding", "gzip"], ["user-agent", "hejo-skill-catalog"]]
    row = {"query": False, "auth": False, "cookie": False, "headers": headers}
    return [{**row, "path": cs.CATALOG_PATH, "status": 301}, {**row, "path": cs.CATALOG_MOVED, "status": 200}]


def shown(row, trusted):
    """목록 원본의 줄을 계약의 응답 줄로. 등급과 색인 문구를 계약대로 다듬는다."""
    return {"identifier": row["identifier"], "name": row["name"], "source": row["source"], "repo": row["repo"],
            "description": "" if row["description"].startswith("Indexed by skills.sh from") else row["description"],
            "trust_level": "trusted" if row["identifier"] in trusted else "community"}


class CatalogRuleTests(unittest.TestCase):
    """전체 목록과 검색어 풀이의 판정 함수. 어긋난 값마다 문제를 돌려주는지 본다."""

    def setUp(self):
        self.index, self.want = cs.catalog_index("glimmer")
        rows = {row["identifier"]: shown(row, self.want["trusted"]) for row in self.index["skills"]
                if row["identifier"] in self.want["identifiers"]}
        self.items = sorted(rows.values(), key=lambda item: item["trust_level"] != "trusted")

    def test_index_has_the_required_shape(self):
        skills = self.index["skills"]
        self.assertGreaterEqual(self.want["total"], 1600)
        self.assertEqual(self.index["skill_count"], len(skills))
        self.assertTrue(all(set(row) == {"identifier", "name", "description", "source", "trust_level", "repo", "tags"} for row in skills))
        self.assertEqual({row["id"] for row in self.want["sources"]}, {"clawhub", "skills.sh", "github", "lobehub", "browse-sh"})
        self.assertEqual(sum(row["count"] for row in self.want["sources"]), self.want["total"])
        self.assertEqual({row["trust_level"] for row in skills if row["source"] != "official"}, {"trusted", "community", "builtin"})
        self.assertTrue(any(len(row["identifier"]) > 512 for row in skills))
        self.assertGreater(len(skills), len({row["identifier"] for row in skills}))  # 겹친 줄
        self.assertFalse(any(row["identifier"].startswith("official/") or len(row["identifier"]) > 512 for row in self.items))
        self.assertTrue({cs.OWNED, cs.SHORT_NAME} <= self.want["identifiers"])  # 라·마의 짧은 식별자
        for key, word in (("known", cs.KNOWN_EN), ("coined", "glimmer")):
            found = {row["identifier"] for row in skills if word in f"{row['name']} {row['description']}".lower()}
            self.assertEqual(found, self.want[key])

    def test_catalog_answers(self):
        first = {"state": "preparing", "refreshing": True, "generated_at": None, "items": [], "total": 0, "next": None, "match": None, "sources": []}
        self.assertEqual(cs.preparing_problems(first), [])
        for bad in ({**first, "state": "ready"}, {**first, "total": 1}, {**first, "extra": 1}, {k: v for k, v in first.items() if k != "sources"}, None):
            self.assertTrue(cs.preparing_problems(bad), bad)
        ready = {**first, "state": "ready", "total": self.want["total"], "sources": self.want["sources"], "generated_at": self.want["generated_at"]}
        self.assertEqual(cs.ready_problems(ready, self.want), [])
        for key, value in (("state", "preparing"), ("total", 1), ("sources", self.want["sources"][::-1]), ("generated_at", None)):
            self.assertEqual(cs.ready_problems({**ready, key: value}, self.want), [key])
        self.assertTrue(cs.ready_problems({"state": "ready"}, self.want))

    def test_walked_items(self):
        self.assertEqual(cs.walk_problems(self.items, self.want), [])
        claimed = [{**item, "trust_level": "builtin"} if item["identifier"] == self.want["claimed"] else item for item in self.items]
        wordy = [{**item, "description": "Indexed by skills.sh from x"} if item["identifier"] == self.want["wordless"] else item for item in self.items]
        official = {**self.items[-1], "identifier": "official/sample/kept-0"}
        for expected, items in (("겹친 줄", [*self.items, self.items[-1]]), ("빠지거나 더해진 줄", self.items[:-1]),
                                ("빠지거나 더해진 줄", [*self.items, official]), ("등급", claimed), ("신뢰 먼저 순서", self.items[::-1]),
                                ("색인 문구가 설명으로 남음", wordy), ("줄 모양", [{"identifier": "x"}])):
            with self.subTest(expected=expected):
                self.assertIn(expected, cs.walk_problems(items, self.want))

    def test_catalog_requests(self):
        self.assertEqual(cs.catalog_request_problems(catalog_rows()), [])
        good, headers = catalog_rows(), catalog_rows()[0]["headers"]
        for label, rows in (("없음", []), ("목록 두 번", [*good, good[1]]), ("다른 경로", [good[0], {**good[1], "path": "/other"}]),
                            ("302", [{**good[0], "status": 302}, good[1]]), ("로그인", [good[0], {**good[1], "auth": True}]),
                            ("쿠키", [{**good[0], "cookie": True}, good[1]]), ("붙은 값", [{**good[0], "query": True}, good[1]]),
                            ("더해진 헤더", catalog_rows([*headers, ["x-user", None]])), ("빠진 헤더", catalog_rows(headers[:-1])),
                            ("겹친 헤더", catalog_rows([*headers, headers[1]])),
                            ("다른 이름", catalog_rows([*headers[:-1], ["user-agent", "someone"]]))):
            with self.subTest(label=label):
                self.assertTrue(cs.catalog_request_problems(rows))

    def test_terms_answers(self):
        solved = {"groups": [["말", "word"]], "origin": "ai", "complete": True}
        self.assertEqual(cs.terms_problems(200, solved, 1, "ai", "말", "word", 1), [])
        self.assertEqual(cs.terms_problems(200, {"groups": [["말"]], "origin": "words", "complete": False}, 0, "words", "말", None, 0), [])
        for expected, status, data, asked in (
            ("응답 모양", 502, {"error": {}}, 1), ("응답 모양", 200, {**solved, "extra": 1}, 1), ("origin", 200, {**solved, "origin": "saved"}, 1),
            ("complete", 200, {**solved, "complete": False}, 1), ("groups", 200, {**solved, "groups": [["말"]]}, 1),
            ("groups", 200, {**solved, "groups": [["word", "말"]]}, 1), ("groups", 200, {**solved, "groups": []}, 1),
            ("AI 요청 수", 200, solved, 0), ("AI 요청 수", 200, solved, 2),
        ):
            with self.subTest(expected=expected, data=data, asked=asked):
                self.assertEqual(cs.terms_problems(status, data, asked, "ai", "말", "word", 1), [expected])
        self.assertIn("complete", cs.terms_problems(200, solved, 0, "ai", "말", None, 0))

    def test_official_swap_and_coined_word(self):
        self.assertTrue(cs.replaced_by_official("clawhub", {"source": "official", "identifier": "official/a/x"}))
        self.assertTrue(cs.replaced_by_official("clawhub", {"source": "", "identifier": "official/a/x"}))
        self.assertFalse(cs.replaced_by_official("clawhub", {"source": "clawhub", "identifier": "clawhub/x"}))
        self.assertFalse(cs.replaced_by_official("official", {"source": "official", "identifier": "official/a/x"}))
        word = cs.coined_word()
        self.assertTrue(fake.SKILL_COINED.fullmatch(word))
        forms = cs.word_forms(word)
        for text in (word, json.dumps(word), json.dumps({"q": word}, ensure_ascii=False), "GET /x?q=" + urllib.request.quote(word)):
            self.assertTrue(any(form in text.encode() for form in forms), text)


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


class CatalogApi:
    """전체 목록·검색어 풀이와 장터 경로 몇 개만 계약대로 흉내 낸다. `faults`에 든 이름의 동작만 어긋난다."""

    def __init__(self, root, *faults):
        self.root, self.faults = root, set(faults)
        self.home = root / "h/.hermes/profiles"
        self.asked = 0
        self.saved = {}
        self.ledgers = {}
        self.lines = []

    def call(self, method, path, body=None, query=None):
        profile = (query or {}).get("profile")
        if path == "/health":
            return (503 if "health" in self.faults else 200), {}
        if path == "/skills/catalog":
            return 200, self.catalog(body)
        if path == "/skills/terms":
            return self.terms(body)
        if path == "/api/skills/hub/preview":
            source = "clawhub" if "preview" in self.faults else "official"
            return 200, {"source": source, "identifier": f"official/{cs.FIXTURE_ROOTS[0]}/{cs.OWNED}"}
        if path == "/api/skills/hub/official":
            return 200, {"skills": [{"identifier": f"official/{cs.FIXTURE_ROOTS[0]}/{cs.SHORT_FOLDER}"}]}
        if path == "/api/skills/hub/sources":
            return 200, {"installed": self.ledgers.get(profile, {})}
        if path == "/api/skills/hub/install":
            return 200, {"name": "install", "pid": self.install(body["identifier"], body["profile"])}
        if path == "/api/actions/install/status":
            return 200, {"name": "install", "pid": 7, "running": False, "exit_code": 1, "lines": self.lines}
        return 404, None

    def install(self, identifier, profile):
        self.lines = [f"Fetching: {identifier}"]
        if "/" not in identifier or "searched" in self.faults:
            self.lines = [f"Resolving '{cs.SHORT_NAME}'...", *self.lines]
        if "/" not in identifier or "installed" in self.faults:
            self.ledgers.setdefault(profile, {})[f"official/{cs.FIXTURE_ROOTS[0]}/{cs.SHORT_FOLDER}"] = {"name": cs.SHORT_FOLDER}
            folder = self.home / profile / "skills" / cs.SHORT_FOLDER
            folder.mkdir(parents=True, exist_ok=True)
            (folder / "SKILL.md").write_text(cs.fixture_doc(cs.SHORT_NAME, "installed"))
        return 7

    def catalog(self, body):
        self.asked += 1
        empty = {"state": "preparing", "refreshing": True, "generated_at": None, "items": [], "total": 0, "next": None, "match": None, "sources": []}
        if self.asked == 1 and "kept" not in self.faults:
            rows = catalog_rows()
            if "token" in self.faults:
                rows[1]["auth"] = True
            with (self.root / "public/requests.jsonl").open("a") as stream:
                stream.writelines(json.dumps(row) + "\n" for row in rows)
        if "stuck" in self.faults or (self.asked <= 2 and "kept" not in self.faults):
            return empty
        if "refetch" in self.faults:
            with (self.root / "public/requests.jsonl").open("a") as stream:
                stream.write(json.dumps(catalog_rows()[0]) + "\n")
        index, want = cs.catalog_index(fake.SKILL_TERM_EN)
        unique = {row["identifier"]: shown(row, want["trusted"]) for row in index["skills"] if row["identifier"] in want["identifiers"]}
        items = sorted(unique.values(), key=lambda item: item["trust_level"] != "trusted")
        groups = body["groups"]
        if groups and "search" not in self.faults:
            items = [item for item in items if all(any(word in f"{item['name']} {item['description']}".lower() for word in group) for group in groups)]
        start = int(body["cursor"] or 0)
        end = start + body["limit"]
        following = str(end - ("overlap" in self.faults)) if end < len(items) else None
        return {**empty, "state": "ready", "refreshing": False, "generated_at": want["generated_at"], "items": items[start:end], "total": len(items),
                "next": following, "match": "all" if groups else None, "sources": want["sources"]}

    def terms(self, body):
        query, generate = body["query"], body["generate"]
        if query == cs.KNOWN_QUERY:
            if "known_ai" in self.faults:
                self.ask_model()
            return 200, {"groups": [[cs.KNOWN_WORD, cs.KNOWN_EN]], "origin": "words", "complete": True}
        word = query.split()[0]
        if "leak" in self.faults:
            with (self.root / "gateway.log").open("a") as stream:
                stream.write(json.dumps({"query": word}) + "\n")
        if word in self.saved:
            if "again_ai" in self.faults:
                self.ask_model()
            return 200, {"groups": self.saved[word], "origin": "saved", "complete": True}
        if not generate:
            return 200, {"groups": [[word]], "origin": "words", "complete": False}
        self.ask_model()
        if "ai_failed" in self.faults:
            return 502, {"error": {"code": "hermes_error"}}
        self.saved[word] = [[word, fake.SKILL_TERM_EN]]
        return 200, {"groups": self.saved[word], "origin": "ai", "complete": True}

    def ask_model(self):
        staff = "yes" if "staff" in self.faults else "no"
        with (self.root / "model.log").open("a") as stream:
            stream.write(f"12:00:00 POST /v1/chat/completions scenario=skill_terms priv=no tools=0 rf=yes coined=yes staff={staff}\n")


class CatalogRunTests(Isolated):
    """9.1절 가~바의 관측이 어긋난 Hermes·플러그인을 실패로 보고하는지."""

    def setUp(self):
        super().setUp()
        (self.root / "public/port").write_text("45678")
        (self.root / "model.log").write_text("")
        (self.root / "gateway.log").write_text("started\n")
        (self.hh / "hejo_app").mkdir()
        for target in (mock.patch.object(cs.time, "sleep"), mock.patch.object(cs, "CATALOG_WAIT", 0.5),
                       mock.patch.dict("os.environ", {"GITHUB_TOKEN": "tok_example_unit", "GH_TOKEN": "tok_example_unit"})):
            target.start()
            self.addCleanup(target.stop)

    def main(self, *faults):
        self.api = CatalogApi(self.root, *faults)
        run, report = self.run_for(self.api)

        def steps():
            for name in ("catalog_ready", "catalog_terms", "catalog_requests", "catalog_official_name", "catalog_short_name", "word_leaks"):
                report.step("단계", name, getattr(run, name))

        return lines(steps), report, run

    def test_expected_behaviour_passes(self):
        out, report, run = self.main()
        self.assertEqual(report.failed, 0, "\n".join(out))
        self.assertEqual({line.split("[", 1)[1][0] for line in out if line.startswith("PASS")}, set("가나다라마"))
        self.assertEqual([line for line in out if line.startswith("OBSERVED")], [
            "OBSERVED skills bare_short_name_install_exit_code=1", "OBSERVED skills bare_short_name_installs_same_titled_official=yes"])
        self.assertFalse(any(run.word in line or str(self.root) in line for line in out))
        routes = json.loads((self.root / "public/routes.json").read_text())
        self.assertEqual((routes[cs.CATALOG_PATH]["status"], routes[cs.CATALOG_PATH]["redirect"]), (301, "http://127.0.0.1:45678" + cs.CATALOG_MOVED))
        self.assertGreaterEqual(json.loads((self.root / "public" / cs.CATALOG_FILE).read_text())["skill_count"], 1600)

    def test_each_wrong_behaviour_fails(self):
        for fault, wanted in (("stuck", "[가 SC-06 AC-01]"), ("health", "[가 SC-02 AC-03]"), ("overlap", "[가 SC-01 AC-02]"),
                              ("token", "[나 SC-07 AC-01]"), ("refetch", "[나 SC-07 AC-01]"), ("known_ai", "[다 SC-03 AC-03]"),
                              ("search", "[다 SC-03 AC-03]"), ("ai_failed", "[다 SC-03 AC-04]"), ("again_ai", "[다 SC-03 AC-04]"),
                              ("staff", "[다 SC-07 AC-02]"), ("leak", "[다 SC-07 AC-03]"), ("preview", "[라 SC-01 AC-05]"),
                              ("installed", "[마 SC-01 AC-05]"), ("searched", "[마 SC-01 AC-05]")):
            with self.subTest(fault=fault):
                (self.root / "public/requests.jsonl").unlink(missing_ok=True)
                shutil.rmtree(self.hh / "profiles", True)
                (self.root / "gateway.log").write_text("started\n")
                out, report, _ = self.main(fault)
                self.assertTrue(any(line.startswith("FAIL skills " + wanted) for line in out), "\n".join(out))

    def test_missing_token_in_the_environment_fails(self):
        with mock.patch.dict("os.environ", {"GH_TOKEN": ""}):
            out, _, _ = self.main()
        self.assertTrue(any(line.startswith("FAIL skills [나 SC-07 AC-01]") and "가짜 토큰 없음" in line for line in out), out)

    def test_word_in_the_conversation_db_is_allowed_but_not_in_other_files(self):
        _, _, run = self.main()
        (self.hh / "hejo_app/hejo.db-wal").write_text(run.word)
        self.assertTrue(lines(run.word_leaks)[0].startswith("PASS"))
        (self.hh / "hejo_app/skill_catalog.db").write_text(run.word)
        self.assertTrue(lines(run.word_leaks)[0].startswith("FAIL"))

    def test_kept_after_replacement(self):
        _, _, before = self.main()
        self.assertIsNotNone(before.catalog)
        saved = self.api.saved
        (self.root / "skills-state.json").write_text(json.dumps({"catalog": before.catalog}))
        for faults, failed in (((), 0), (("stuck",), 1), (("refetch",), 1), (("again_ai",), 1), (("leak",), 1)):
            with self.subTest(faults=faults):
                (self.root / "gateway.log").write_text("started\n")
                api = CatalogApi(self.root, "kept", *faults)
                api.saved = dict(saved)
                run, report = self.run_for(api)
                out = lines(lambda: report.step("바", "교체 뒤", run.catalog_kept))
                self.assertEqual((report.total, report.failed), (4, failed), "\n".join(out))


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
        run.catalog_kept = lambda: None  # 바는 CatalogRunTests가 본다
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

    def test_missing_catalog_state_fails(self):
        self.state()
        run, report = self.run_for(self.api)
        out = lines(run.replaced)
        self.assertIn("FAIL skills [바 SC-06 AC-02·03] 플러그인 교체 뒤 전체 목록과 검색어 풀이: 교체 전 값 없음", out)


CATALOG_SOURCE = ('# 주소는 CATALOG_URL 한 곳에만 둔다\nCATALOG_URL = "https://hermes-agent.nousresearch.com/docs/api/skills-index.json"\n'
                  'CATALOG_ORIGINS = ("https://hermes-agent.nousresearch.com", "https://nousresearch.github.io")\nB = CATALOG_URL\n')
RAW_SOURCE = 'RAW_BASE = "https://raw.githubusercontent.com"\n'


class PrepareTests(Isolated):
    def prepare(self, source, catalog=CATALOG_SOURCE):
        plugin = self.root / "repo-plugin"
        (plugin / "hejo_app").mkdir(parents=True, exist_ok=True)
        target = self.hh / "plugins/hejo_app/hejo_app"
        target.mkdir(parents=True, exist_ok=True)
        for folder in (plugin / "hejo_app", target):
            (folder / "skill_notes.py").write_text(source)
            (folder / "skill_catalog.py").write_text(catalog)
        self.catalog_copy = target / "skill_catalog.py"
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

    def test_only_the_two_catalog_lines_change(self):
        for _ in range(2):  # 교체 뒤 다시 복사한 사본에도 똑같이 한다
            code, out, _ = self.prepare(RAW_SOURCE)
            self.assertEqual(code, 0, out)
            old, new = CATALOG_SOURCE.split("\n"), self.catalog_copy.read_text().split("\n")
            self.assertEqual(new[1:3], ['CATALOG_URL = "http://127.0.0.1:45678/docs/api/skills-index.json"', 'CATALOG_ORIGINS = ("http://127.0.0.1:45678",)'])
            self.assertEqual((new[0], new[3:]), (old[0], old[3:]))
        folder = self.root / "hermes/optional-skills" / cs.FIXTURE_ROOTS[0] / cs.SHORT_FOLDER
        self.assertEqual(cs.frontmatter_name((folder / "SKILL.md").read_text()), cs.SHORT_NAME)

    def test_missing_repeated_or_changed_catalog_line_fails_without_writing(self):
        comment, url, origins, rest = CATALOG_SOURCE.split("\n", 3)
        for name, source in (("CATALOG_URL 상수 줄 0개", f"{origins}\n{rest}"), ("CATALOG_ORIGINS 상수 줄 0개", f"{url}\n{rest}"),
                             ("CATALOG_URL 상수 줄 2개", f"{url}\n{url}\n{origins}\n"), ("CATALOG_ORIGINS 상수 줄 2개", f"{url}\n{origins}\n{origins}\n"),
                             ("CATALOG_URL 상수 줄 2개", f'{url}\n{origins}\nCATALOG_URL: str = "https://example.com/other.json"\n'),
                             ("CATALOG_URL 상수 줄 1개, 정한 모양 0개", f'CATALOG_URL = "https://example.com/other.json"\n{origins}\n')):
            with self.subTest(name=name, source=source):
                code, out, _ = self.prepare(RAW_SOURCE, source)
                self.assertEqual(code, 1)
                self.assertTrue(any(line.startswith("FAIL skills [준비]") and name in line for line in out), out)
                self.assertEqual(self.catalog_copy.read_text(), source)

    def test_repository_plugin_has_the_expected_lines(self):
        source = HERE.parents[1] / "plugin/hejo_app"
        code, out, _ = self.prepare((source / "skill_notes.py").read_text(), (source / "skill_catalog.py").read_text())
        self.assertEqual(code, 0, out)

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

    def test_moved_catalog_is_gzipped_and_headers_are_logged_without_secret_values(self):
        index, want = cs.catalog_index("glimmer")
        (self.dir / cs.CATALOG_FILE).write_text(json.dumps(index))
        (self.dir / "routes.json").write_text(json.dumps({
            cs.CATALOG_PATH: {"redirect": self.base + cs.CATALOG_MOVED, "status": 301}, cs.CATALOG_MOVED: {"file": cs.CATALOG_FILE, "gzip": True}}))
        self.assertEqual(self.get(cs.CATALOG_PATH)[0], 301)
        headers = {"Accept": "application/json", "Accept-Encoding": "gzip", "User-Agent": "hejo-skill-catalog", "X-Unit": "tok_example_unit"}
        with urllib.request.urlopen(urllib.request.Request(self.base + cs.CATALOG_PATH + "?q=1", headers=headers), timeout=5) as response:
            self.assertEqual((response.url, response.headers["Content-Encoding"]), (self.base + cs.CATALOG_MOVED, "gzip"))
            self.assertEqual(json.loads(gzip.decompress(response.read())), index)
        raw = (self.dir / "requests.jsonl").read_text()
        rows = [json.loads(line) for line in raw.splitlines()]
        self.assertEqual([(row["path"], row["status"], row["query"]) for row in rows],
                         [(cs.CATALOG_PATH, 301, False), (cs.CATALOG_PATH, 301, True), (cs.CATALOG_MOVED, 200, False)])
        logged = dict(map(tuple, rows[2]["headers"]))
        self.assertEqual((logged["accept-encoding"], logged["user-agent"], logged["x-unit"]), ("gzip", "hejo-skill-catalog", None))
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

    def test_terms_request_is_told_apart_by_its_schema(self):
        schema = {"type": "json_schema", "json_schema": {"schema": {"required": ["concepts"], "properties": {"concepts": {"type": "array"}}}}}
        word = cs.coined_word()
        body = {"messages": [{"role": "user", "content": [{"type": "text", "text": "지시"}, {"type": "text", "text": word + " 찾아줘"}]}],
                "response_format": schema}
        name, plan, fields = fake._skills_plan(body)
        words = dict(word_.split("=", 1) for word_ in fields.split())
        self.assertEqual((name, json.loads(plan["text"])), ("skill_terms", {"concepts": [{"ko": word, "en": [fake.SKILL_TERM_EN]}]}))
        self.assertEqual((words["coined"], words["staff"], words["priv"], words["tools"]), ("yes", "no", "no", "0"))
        self.assertNotIn(word, fields)
        self.assertRegex(fake.SKILL_TERM_EN, r"^[A-Za-z0-9 .+#&'-]{1,40}$")
        for leaked in (*cs.EMPLOYEES.values(), cs.STAFF_NAME, cs.PROJECT_NAME):
            with self.subTest(leaked=leaked):
                more = {**body, "messages": [*body["messages"], {"role": "system", "content": leaked}]}
                self.assertIn("staff=yes", fake._skills_plan(more)[2].split())
        # 지시문에 concepts라고 적혀 있어도 형식이 없으면 풀이 요청으로 보지 않고, 쉬운 설명 요청은 그대로 쉬운 설명이다.
        self.assertIsNone(fake._skills_plan({"messages": [{"role": "user", "content": '{"concepts": []}'}]}))
        note = {"type": "json_schema", "json_schema": {"schema": {"required": list(fake.SKILL_NOTE)}}}
        self.assertEqual(fake._skills_plan({**body, "response_format": note})[0], "skill_explain")
        plain = {**body, "messages": [{"role": "user", "content": "다른 말"}]}
        self.assertIn("coined=no", fake._skills_plan(plain)[2].split())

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
