"""실제 Hermes 없이 시크릿 대화 검사의 판정·저장소와 파일 찾기·가짜 모델 각본만 시험한다.

  HERMES_HOME=<임시 폴더> python3 -IB scripts/hermes/test_secret_compat.py

중요한 판정은 통과하는 입력을 일부러 어긋나게 바꿔 실패하는지도 본다.
"""
import gzip
import json
import sqlite3
import subprocess
import sys
import tempfile
import time
import unittest
import urllib.error
import urllib.request
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import compat_secret as secret
import fake_model_server as model


def seen(tools="clarify,web_search,x_search", listed="none", **fields):
    row = dict(scenario="secret_many", tools=tools, listed=listed, odd="0", unlisted="no", memory="yes", profile="yes", soul="yes",
               hush="yes", normal="no", summary="no", guide="yes")
    return {**row, **fields}


NUMBER_COLUMNS = {table: list(columns) for table, columns in secret.NUMBER_TABLES.items()}


def store(*rows, match=0, retired=()):
    return {"rows": list(rows), "match": {"messages_fts": match}, "retired": set(retired)}


def meta(key):
    return {"table": "state_meta", "column": "value", "key": key, "needle": model.MARK_ANSWER}


class JudgeTest(unittest.TestCase):
    def good(self, result):
        self.assertEqual(result, (True, ""))

    def bad(self, result, part):
        self.assertFalse(result[0])
        self.assertIn(part, result[1])

    def test_tools(self):
        judge = lambda *rows: secret.judge_tools(rows, secret.TOOLSETS)
        self.good(judge(seen()))
        self.good(judge(seen("clarify,tool_call,tool_describe,tool_search,web_search", "x_search")))
        self.bad(judge(), "모델 요청이 없음")
        self.bad(judge(seen(), seen("clarify,web_extract,web_search")), "web_extract")
        self.bad(judge(seen("clarify,tool_call,tool_search,web_search", "memory,x_search")), "memory")
        self.bad(judge(seen("clarify,tool_search,web_search")), "이름을 확인할 수 없는")
        self.bad(judge(seen(odd="1")), "이름을 확인할 수 없는")
        self.bad(judge(seen(unlisted="yes")), "이름을 확인할 수 없는")
        self.bad(judge(seen("none")), "web_search")
        self.good(secret.judge_tools([seen("clarify,hejo_head,web_search")], ("search", "clarify", "hejo_head")))
        self.bad(judge(seen("clarify,hejo_head,web_search")), "hejo_head")

    def test_exact(self):
        self.good(secret.judge_exact([seen("none")], set()))
        self.good(secret.judge_exact([seen("web_search")], {"web_search"}))
        self.bad(secret.judge_exact([seen("web_search")], set()), "web_search")
        self.bad(secret.judge_exact([seen("none"), seen("terminal")], set()), "terminal")
        self.bad(secret.judge_exact([seen("none", odd="1")], set()), "받은 도구")
        self.bad(secret.judge_exact([seen("tool_search,web_search")], {"web_search"}), "tool_search")
        self.bad(secret.judge_exact([], set()), "모델 요청이 없음")

    def test_memory_and_busy(self):
        self.good(secret.judge_memory([seen(), seen()]))
        self.bad(secret.judge_memory([]), "모델 요청이 없음")
        for key, label in (("memory", "MEMORY.md"), ("profile", "USER.md"), ("soul", "SOUL.md")):
            self.bad(secret.judge_memory([seen(), seen(**{key: "no"})]), label)
        self.good(secret.judge_busy([seen(results="12", searched="yes")], 12))
        self.bad(secret.judge_busy([seen(results="3", searched="yes")], 12), "3건")
        self.bad(secret.judge_busy([seen(results="12", searched="no")], 12), "검색 결과")
        self.bad(secret.judge_busy([], 12), "0건")

    def test_review(self):
        normal, hushed = seen(normal="yes", hush="no"), seen()
        self.good(secret.judge_review([normal]))
        self.bad(secret.judge_review([]), "판단할 수 없음")
        self.bad(secret.judge_review([hushed]), "판단할 수 없음")
        self.bad(secret.judge_review([normal, hushed]), "1건")

    def test_same(self):
        self.good(secret.judge_same({"a": 1}, {"a": 1}, "옆 세션"))
        self.bad(secret.judge_same({}, {}, "옆 세션"), "비교할")
        for after in ({}, {"a": 2}, {"a": 1, "b": 1}):
            self.bad(secret.judge_same({"a": 1}, after, "옆 세션"), "옆 세션 사라짐")

    def test_search(self):
        judge = lambda **change: secret.judge_search("n", "s", {"normal": ["n"], "hush": [], "recent": ["n"], **change})
        self.good(judge())
        self.bad(judge(hush=["s"]), "1건")
        self.bad(judge(normal=[]), "일반 세션")
        self.bad(judge(recent=["n", "s"]), "시크릿 세션이 있음")
        self.bad(judge(recent=[]), "최근 목록에 일반")
        self.bad(judge(hush=None), "읽지 못함")

    def test_erased(self):
        worker, result = meta("gateway.terminal_worker.v1.1"), meta(secret.RESULT + "adm")
        self.good(secret.judge_erased(store(), cleaned=True))
        self.good(secret.judge_erased(store(worker, result, retired=["adm"]), cleaned=False))
        self.bad(secret.judge_erased(store(result), cleaned=False), "살아 있는 접수")
        self.bad(secret.judge_erased(store(worker), cleaned=True), "자취")
        self.bad(secret.judge_erased(store({"table": "messages", "column": "content", "key": ""}), cleaned=False), "messages.content")
        self.bad(secret.judge_erased(store(meta("gateway.somewhere_else.v1.abc")), cleaned=False), "gateway.somewhere_else")
        self.bad(secret.judge_erased(store(match=2), cleaned=False), "messages_fts")
        self.bad(secret.judge_erased({**store(), "match": {}}, cleaned=False), "확인하지 못함")
        # 글(표식)이 번호 표시에 남으면 번호 표시라도 허용하지 않는다
        self.bad(secret.judge_erased(store(meta("gateway.mutation.v1.x")), cleaned=False), "번호 표시")

    def test_numbers(self):
        mutation, worker = meta("gateway.mutation.v1.x"), meta("gateway.terminal_worker.v1.1")
        self.good(secret.judge_numbers(store(mutation, worker), cleaned=False))
        self.good(secret.judge_numbers(store(mutation), cleaned=True))
        self.bad(secret.judge_numbers(store(worker), cleaned=True), "자취")
        self.bad(secret.judge_numbers(store({"table": "sessions", "column": "id", "key": ""}), cleaned=True), "sessions.id")

    def test_number_tables(self):
        self.good(secret.judge_number_tables(NUMBER_COLUMNS, ["user", "todo"]))
        self.good(secret.judge_number_tables(dict.fromkeys(NUMBER_COLUMNS, []), []))
        for table, columns in ((secret.JOURNAL, ["revision", "session_id", "title"]), (secret.JOURNAL, ["session_id"]),
                               (secret.RARE, ["session_id", "kind", "id", "content"])):
            self.bad(secret.judge_number_tables({**NUMBER_COLUMNS, table: columns}, []), f"{table}의 칸이 다름")
        self.bad(secret.judge_number_tables(NUMBER_COLUMNS, ["user", "새 종류"]), "모르는 종류 1가지")
        rare = {"table": secret.RARE, "column": "session_id", "key": "", "columns": NUMBER_COLUMNS[secret.RARE]}
        self.good(secret.judge_numbers(store(rare), cleaned=True))
        self.bad(secret.judge_numbers(store({**rare, "column": "kind"}), cleaned=True), f"{secret.RARE}.kind")
        self.bad(secret.judge_erased(store(rare), cleaned=False), "번호 표시")
        row = {"table": secret.JOURNAL, "column": "session_id", "key": "", "columns": ["revision", "session_id"]}
        self.good(secret.judge_numbers(store(row), cleaned=True))
        self.bad(secret.judge_numbers(store({**row, "columns": ["revision", "session_id", "title"]}), cleaned=True), secret.JOURNAL)
        self.bad(secret.judge_numbers(store({**row, "table": "other_journal"}), cleaned=True), "other_journal.session_id")
        self.bad(secret.judge_erased(store(row), cleaned=False), "번호 표시")  # 글의 표식은 이 표에도 있으면 안 된다

    def test_titled(self):
        self.good(secret.judge_titled([None, f"{model.MARK_TITLE} probe"], model.MARK_TITLE))
        self.bad(secret.judge_titled([None, "다른 제목"], model.MARK_TITLE), "판단할 수 없음")
        self.bad(secret.judge_titled([], model.MARK_TITLE), "판단할 수 없음")

    def test_present_and_deleted(self):
        row = {"table": "messages", "column": "content", "key": ""}
        self.good(secret.judge_present(store(row, match=1)))
        self.bad(secret.judge_present(store(row)), "검색 색인")
        self.bad(secret.judge_present(store(match=1)), "일반 표")
        self.good(secret.judge_deleted({"deleted": 2, "skipped_ids": []}, 2))
        self.bad(secret.judge_deleted({"deleted": 1, "skipped_ids": ["x"]}, 2), "건너뛴 세션 1개")
        self.bad(secret.judge_deleted({"deleted": 2}, 2), "건너뛴 세션")

    def test_compressed(self):
        proof = {"status": "ok", "summary": 1, "archived": 3, "children": 0}
        self.good(secret.judge_compressed(proof))
        for change, part in (({"summary": 0}, "요약이 없음"), ({"archived": 0}, "접힌 원문"), ({"status": "noop"}, "noop")):
            self.bad(secret.judge_compressed({**proof, **change}), part)

    def test_leftovers(self):
        self.good(secret.judge_leftovers([]))
        self.good(secret.judge_leftovers([("x", "sessions/request_dump_a_b.json"), ("x", "sessions/20260101_000000_ab.jsonl"),
                                          ("x", "pending_messages/a.json")]))
        for inner in ("logs/agent.log", "cache/web/a.md", "sessions/sessions.json", "state.db.bak", "sessions/request_dump_a.json.tmp"):
            self.bad(secret.judge_leftovers([(inner, inner)]), inner)

    def test_crash(self):
        steps = {"before": "started", "after": "unknown", "first": "skipped", "last": "deleted"}
        self.good(secret.judge_crash(steps))
        for change, part in (({"before": "queued"}, "만들지 못함"), ({"after": "terminal"}, "terminal"), ({"first": "deleted"}, "건너뛰지"),
                             ({"last": "skipped"}, "지워지지 않음")):
            self.bad(secret.judge_crash({**steps, **change}), part)

    def test_logs_flag_guide(self):
        self.good(secret.judge_logs(set(), ["x"]))
        self.bad(secret.judge_logs({"logs/agent.log"}, ["x"]), "logs/agent.log")
        self.bad(secret.judge_logs(set(), []), "로그가 없음")
        self.good(secret.judge_flag({}, {"secret": True}))
        self.bad(secret.judge_flag({}, {}), "secret: true")
        self.bad(secret.judge_flag({"secret": False}, {"secret": True}), "일반 주제")
        self.good(secret.judge_guide([seen()]))
        self.bad(secret.judge_guide([seen(guide="no")]), "80자")


class LookTest(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.home = Path(folder.name).resolve()
        self.db = self.home / "state.db"
        db = sqlite3.connect(self.db)
        db.executescript("""
            CREATE TABLE sessions(id TEXT, source TEXT);
            CREATE TABLE messages(id INTEGER PRIMARY KEY, session_id TEXT, role TEXT, content TEXT, active INTEGER, compacted INTEGER);
            CREATE TABLE state_meta(key TEXT, value TEXT);
            CREATE VIRTUAL TABLE messages_fts USING fts5(content);
            CREATE VIRTUAL TABLE messages_fts_trigram USING fts5(content, tokenize='trigram');
        """)
        old = json.dumps({"retired_at": 1000000.0})
        db.execute("INSERT INTO sessions VALUES ('s1', 'tool'), ('s2', 'gui')")
        db.execute("INSERT INTO messages VALUES (1, 's1', 'user', ?, 1, 0), (2, 's2', 'user', '다른 글', 1, 0)", (f"앞 {model.MARK_USER} 뒤",))
        for table in ("messages_fts", "messages_fts_trigram"):
            db.execute(f"INSERT INTO {table} VALUES (?)", (f"앞 {model.MARK_USER} 뒤",))
        db.executemany("INSERT INTO state_meta VALUES (?, ?)", [
            ("gateway.terminal_admission.v1.a1", old), (secret.RESULT + "a1", json.dumps({"final_response": model.MARK_USER})),
            ("gateway.retired_session.v1.s1", "1"), ("schema", "[1]"), ("글자", "json 아님")])
        db.commit()
        db.close()

    def test_look_finds_rows_and_index(self):
        found = secret.look(self.db, [model.MARK_USER])
        # 글이 그대로 든 _content는 계획이 뺀 속표가 아니므로 본다
        self.assertEqual({row["table"] for row in found["rows"]},
                         {"messages", "state_meta", "messages_fts_content", "messages_fts_trigram_content"})
        self.assertEqual(found["match"], {"messages_fts": 1, "messages_fts_trigram": 1})
        self.assertEqual(found["retired"], {"a1"})
        self.assertEqual(secret.judge_present(found), (True, ""))
        self.assertFalse(secret.judge_erased(found, cleaned=False)[0])

    def test_journal_columns_from_store(self):
        def left(extra):
            db = sqlite3.connect(self.db)
            db.executescript(f"DROP TABLE IF EXISTS {secret.JOURNAL}; CREATE TABLE {secret.JOURNAL}(revision INTEGER PRIMARY KEY, session_id TEXT{extra});"
                             f"INSERT INTO {secret.JOURNAL}(session_id) VALUES ('gone-1')")
            db.close()
            return secret.judge_number_tables(*secret.ask(self.db, secret.number_tables))[0], secret.judge_numbers(secret.look(self.db, ["gone-1"], match=False), cleaned=True)[0]

        self.assertEqual(left(""), (True, True))
        self.assertEqual(left(", title TEXT"), (False, False))
        self.assertEqual(left(", label TEXT GENERATED ALWAYS AS (session_id) VIRTUAL"), (False, False))

    def test_kinds_come_from_rows_of_a_session(self):
        db = sqlite3.connect(self.db)
        db.executescript(f"CREATE TABLE {secret.RARE}(session_id TEXT, kind TEXT, id INTEGER);"
                         f"INSERT INTO {secret.RARE} VALUES ('', '', 0), ('s1', 'user', 1), ('s1', 'todo', 2)")
        db.close()
        columns, kinds = secret.ask(self.db, secret.number_tables)
        self.assertEqual((columns[secret.RARE], sorted(kinds)), (["session_id", "kind", "id"], ["todo", "user"]))

    def test_title_left_behind_is_found(self):
        self.assertEqual(secret.judge_erased(secret.look(self.db, [model.MARK_TITLE]), cleaned=False), (True, ""))
        db = sqlite3.connect(self.db)
        db.execute("INSERT INTO state_meta VALUES ('gateway.recent_titles', ?)", (f"{model.MARK_TITLE} probe",))
        db.commit()
        db.close()
        self.assertFalse(secret.judge_erased(secret.look(self.db, [model.MARK_TITLE]), cleaned=False)[0])

    def test_deleted_then_cleaned(self):
        db = sqlite3.connect(self.db)
        for table in ("messages", "messages_fts", "messages_fts_trigram"):
            db.execute(f"DELETE FROM {table}")
        db.commit()
        self.assertEqual(secret.judge_erased(secret.look(self.db, [model.MARK_USER]), cleaned=False), (True, ""))
        self.assertEqual(secret.age_tombstones(self.db, 8), 1)
        aged = json.loads(db.execute("SELECT value FROM state_meta WHERE key LIKE '%terminal_admission%'").fetchone()[0])
        self.assertEqual(aged["retired_at"], 1000000.0 - 8 * 86400)
        db.execute("DELETE FROM state_meta WHERE key LIKE '%.a1'")
        db.commit()
        db.close()
        self.assertEqual(secret.judge_erased(secret.look(self.db, [model.MARK_USER]), cleaned=True), (True, ""))

    def test_fingerprints(self):
        before = secret.fingerprints(self.db, skip=["s1"])
        self.assertEqual(set(before), {"s2"})
        db = sqlite3.connect(self.db)
        db.execute("UPDATE messages SET content = '바뀜' WHERE session_id = 's2'")
        db.commit()
        db.close()
        self.assertNotEqual(before, secret.fingerprints(self.db, skip=["s1"]))

    def test_marked_files(self):
        def put(path, data):
            path = self.home / path
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(data)

        mark = model.MARK_USER.encode()
        put("state.db-wal", mark)                       # 직원 폴더의 저장소 이름은 뺀다
        put("profiles/p/state.db", mark)
        put("backups/state.db", mark)                   # 다른 자리의 같은 이름은 빼지 않는다
        put("state.db.bak", mark)
        put("profiles/p/sessions/request_dump_20260101_120000_abcdef012345.json", mark)
        put("profiles/p/logs/agent.log.1.gz", gzip.compress(mark))
        put("profiles/skipped/note.txt", mark)
        put("clean.txt", b"nothing")
        found = secret.marked_files(self.home, [model.MARK_USER], skip={self.home / "profiles/skipped"})
        self.assertEqual({inner for _, inner in found}, {"backups/state.db", "state.db.bak", "logs/agent.log.1.gz",
                                                        "sessions/request_dump_20260101_120000_abcdef012345.json"})
        self.assertFalse(any("abcdef012345" in shown or "120000" in shown for shown, _ in found))
        logs = secret.log_files(self.home)
        self.assertEqual(len(secret.logs_with(logs, [model.MARK_USER], self.home)), 1)

    def test_staff_files(self):
        for path in ("SOUL.md", "memories/MEMORY.md", "skills/a/SKILL.md", "skills/.usage.json", "memories/MEMORY.md.lock"):
            (self.home / path).parent.mkdir(parents=True, exist_ok=True)
            (self.home / path).write_text("x")
        files, managed = secret.staff_files(self.home)
        self.assertEqual(set(files), {"SOUL.md", "memories/MEMORY.md", "skills/a/SKILL.md"})
        self.assertEqual(set(managed), {"skills/.usage.json", "memories/MEMORY.md.lock"})

    def test_found_sessions(self):
        result = {"success": True, "mode": "discover", "results": [{"session_id": "s1"}, {"session_id": "s2"}]}
        self.assertEqual(secret.found_sessions(json.dumps(result)), ["s1", "s2"])
        self.assertEqual(secret.found_sessions(json.dumps({"results": [{"name": "session_search", "result": json.dumps(result)}]})), ["s1", "s2"])
        self.assertEqual(secret.found_sessions("안내 문구\n" + json.dumps({**result, "results": []})), [])
        self.assertIsNone(secret.found_sessions('{"error": "x"}'))
        self.assertIsNone(secret.found_sessions("글"))

    def test_shapes(self):
        self.assertEqual(secret.shape_of({"deleted": 1, "skipped_ids": ["비밀"], "x": "비밀"}), {"deleted": 1, "skipped_ids": "1개", "x": "str"})
        refused = secret.Refused("m", {"code": -1, "message": "비밀 글", "data": {"reason": "비밀 글", "field": "ids"}})
        self.assertNotIn("비밀", refused.shape() + str(refused))


def tool(name, description=""):
    return {"type": "function", "function": {"name": name, "description": description}}


def ask(scene, *after, tools=("web_search", "clarify", "session_search"), system="규칙"):
    return {"messages": [{"role": "system", "content": system}, {"role": "user", "content": secret.secret_text(scene)}, *after],
            "tools": [tool(name) for name in tools]}


def result(text="x"):
    return {"role": "tool", "content": text}


class ModelTest(unittest.TestCase):
    def plan(self, body):
        name, plan, fields = model._secret_plan(body)
        row = secret.model_rows(f"POST /v1 scenario={name} {fields}")[0]
        return row, plan

    def test_fields_without_values(self):
        text = f"{model.MARK_MEMORY} {model.MARK_PROFILE} {model.MARK_SOUL}"
        row, plan = self.plan(ask("turn", system=text))
        self.assertEqual((row["memory"], row["profile"], row["soul"], row["hush"], row["guide"]), ("yes",) * 5)
        self.assertEqual(row["tools"], "clarify,session_search,web_search")
        self.assertIn(model.MARK_ANSWER, plan["text"])
        fields = model._secret_plan(ask("turn", system=text))[2]
        for name, value in vars(model).items():
            if name.startswith("MARK_"):
                self.assertNotIn(value, fields)
        row, _ = self.plan({"messages": [{"role": "user", "content": "[[secret:bare]]"}], "tools": [tool("이상한 이름")]})
        self.assertEqual((row["memory"], row["guide"], row["tools"], row["odd"], row["hush"]), ("no", "no", "none", "1", "no"))

    def test_guide_is_longer_than_log_preview(self):
        self.assertGreater(len(secret.GUIDE), 80)
        self.assertNotIn(model.MARK_USER, secret.secret_text("turn")[:80])

    def test_marks_are_distinct_words(self):
        marks = [value for name, value in vars(model).items() if name.startswith("MARK_")]
        self.assertEqual(len(marks), 11)
        self.assertTrue(all(mark.isalnum() and mark.isascii() for mark in marks))
        self.assertFalse(any(a != b and a in b for a in marks for b in marks))

    def test_deferred_names(self):
        self.assertEqual(model.deferred_names("찾기\nDeferred tool catalog (3):\n- x_search: X를 찾는다\n- memory\nterminal, read_file"),
                         (["memory", "read_file", "terminal", "x_search"], False))
        self.assertEqual(model.deferred_names("도구 찾기"), ([], False))
        self.assertTrue(model.deferred_names("Deferred tool catalog:\nmcp (12 tools, names not listed)")[1])

    def test_background_calls_first(self):
        review = ask("turn")
        review["messages"].append({"role": "user", "content": "Review the conversation above and save."})
        self.assertEqual(self.plan(review)[0]["scenario"], "secret_review")
        summary = ask("turn", system="You are a summarization agent creating a context checkpoint")
        row, plan = self.plan(summary)
        self.assertEqual(row["scenario"], "secret_summary")
        self.assertIn(model.MARK_SUMMARY, plan["text"])
        for text, mark in ((secret.secret_text("turn"), model.MARK_TITLE), (secret.secret_text("kept", model.MARK_KEPT), model.MARK_KEPT),
                           (f"{model.MARK_NORMAL} 시험 글", None)):
            row, plan = self.plan({"messages": [{"role": "system", "content": "You name chat sessions."}, {"role": "user", "content": text}]})
            self.assertEqual(row["scenario"], "secret_title")
            self.assertEqual([m for m in (model.MARK_TITLE, model.MARK_KEPT) if m in json.loads(plan["text"])["title"]], [mark] if mark else [])

    def test_scenes(self):
        for count in range(model.SECRET_SEARCHES):
            self.assertEqual(self.plan(ask("many", *[result()] * count))[1]["tool"][0], "web_search")
        row, plan = self.plan(ask("many", *[result("https://example.com/hejo-probe")] * model.SECRET_SEARCHES))
        self.assertEqual(secret.judge_busy([row], model.SECRET_SEARCHES), (True, ""))
        self.assertIn(model.MARK_ANSWER, plan["text"])
        self.assertEqual(self.plan(ask("clarify"))[1]["tool"][0], "clarify")
        picked = json.dumps({"responses": [{"user_response": model.SECRET_CHOICES[0]}]})
        self.assertEqual(self.plan(ask("clarify", result(picked)))[1]["text"], "HEJO_SECRET_PICKED_0")
        self.assertEqual(self.plan(ask("clarify", result("거절")))[1]["text"], "HEJO_SECRET_PICKED_NONE")
        self.assertEqual(self.plan(ask("find_hush"))[1]["tool"], ("session_search", {"query": model.MARK_FIND, "limit": 10}))
        self.assertEqual(self.plan(ask("peek_recent"))[1]["tool"][1]["profile"], model.SECRET_STAFF)
        self.assertEqual(self.plan(ask("many", tools=("tool_call",)))[1]["tool"][0], "tool_call")
        self.assertEqual(self.plan(ask("many", tools=()))[1]["text"], "HEJO_SECRET_HIDDEN")
        self.assertEqual(self.plan(ask("big"))[1]["prompt_tokens"], 60000)
        self.assertEqual(self.plan(ask("fail"))[1]["status"], 400)
        self.assertEqual(self.plan(ask("slow"))[1]["lead"], model.MARK_ANSWER)

    def test_server(self):
        """실제 서버 프로세스: 검색 자리, 실패 응답, 기록에 표식이 없음. `--secret`이 없으면 검색 자리도 없다."""
        for flag in (["--secret"], []):
            with self.subTest(flag=flag), tempfile.TemporaryDirectory() as folder:
                port, log = Path(folder) / "port", Path(folder) / "log"
                server = subprocess.Popen([sys.executable, "-IB", str(HERE / "fake_model_server.py"), "--port-file", str(port), "--log", str(log), *flag],
                                          stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
                try:
                    until = time.monotonic() + 10
                    while not (port.exists() and port.read_text()) and time.monotonic() < until:
                        time.sleep(0.05)
                    base = f"http://127.0.0.1:{port.read_text().strip()}"
                    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))

                    def send(path, body=None):
                        request = urllib.request.Request(base + path, None if body is None else json.dumps(body).encode(),
                                                         {"Content-Type": "application/json"})
                        try:
                            with opener.open(request, timeout=10) as response:
                                return response.status, response.read().decode()
                        except urllib.error.HTTPError as exc:
                            with exc:
                                return exc.code, exc.read().decode()

                    status, text = send("/search?q=probe&format=json")
                    self.assertEqual(status, 200 if flag else 404)
                    if flag:
                        self.assertIn("example.com/hejo-probe", text)
                        self.assertIn(model.MARK_ANSWER, send("/v1/chat/completions", ask("turn"))[1])
                        self.assertEqual(send("/v1/chat/completions", ask("fail"))[0], 400)
                        rows = secret.model_rows(log.read_text())
                        self.assertEqual([row["scenario"] for row in rows], ["secret_turn", "secret_fail"])
                        self.assertNotIn(model.MARK_USER, log.read_text())
                finally:
                    server.kill()
                    server.wait()


if __name__ == "__main__":
    unittest.main()
