"""--devroom-profile의 분류·판정·대역 행 시험. Hermes와 네트워크 없이 제품의 실제 도구 처리기와 작업 서비스로 확인한다.
개발팀장의 읽기 각본은 제품의 실제 기억 저장소·구역 판정·전문 읽기와 임시 git 저장소에 잇는다."""

import contextlib
import importlib.util
import io
import json
import sys
import tempfile
import unittest
from pathlib import Path
from types import ModuleType, SimpleNamespace

HERE = Path(__file__).resolve().parent
PLUGIN = HERE.parents[1] / "plugin"
sys.path[:0] = [str(HERE), str(PLUGIN)]
if importlib.util.find_spec("anyio") is None:
    # 이 시험은 표준 라이브러리만으로도 돈다(test-check-compat.sh). head 묶음의 __init__은 웹 서버의 의존까지 불러오므로 묶음의 자리만 둔다.
    _head = ModuleType("hejo_app.head")
    _head.__path__ = [str(PLUGIN / "hejo_app/head")]
    sys.modules["hejo_app.head"] = _head
import compat_devroom as devroom
import fake_model_server as model
from hejo_app.clock import SystemClock
from hejo_app.errors import ApiError, RelayError
from hejo_app.head.dev_knowledge import DevKnowledge
from hejo_app.head.memory_store import MemoryStore
from hejo_app.head.scope import Scope
from hejo_app.store import Store
from hejo_app.studio.development import JobService
from hejo_app.studio.development.lead import GUIDE_HEAD, relay_text
from hejo_app.studio.development.material import veil
from hejo_app.studio.devroom import DevroomOps, make_handler

LEAD = devroom.EMPLOYEE
SESSION = "sess-example"


def broken(*_args):
    raise RuntimeError("unexpected")


def relay_failure(sent):
    # 도구 통로(tool_relay.request)가 본체의 답을 받지 못했을 때 내는 예외
    def relay(*_args):
        raise RelayError(sent, "x")
    return relay


def not_ready(*_args):
    raise ApiError(503, "studio_unavailable", "x", {})


def broken_home():
    values = iter([LEAD])

    def home():
        try:
            return next(values)
        except StopIteration:
            raise RuntimeError("no profile") from None
    return home


class Chat:
    def __init__(self, topic):
        self.topic = topic

    def topic_of_session(self, profile, session):
        return self.topic if (profile, session) == (LEAD, SESSION) else None

    def busy(self, _topic):
        return True


class LeadAdmin:
    def check_lead(self, profile, db=None):
        # 시험에는 헤드로 지정된 직원이 없고 고용한 시험 팀장만 있다.
        if profile != LEAD:
            raise AssertionError("unexpected lead profile")

    def display_name(self, profile):
        return LEAD if profile == LEAD else None


def turn(home, relay, session=SESSION, *, tools=(model.DEVROOM_TOOL,), wrap=str):
    """가짜 모델 각본과 실제 처리기를 이어 한 턴을 돌리고 분류 두 개를 돌려준다."""
    handler = make_handler(SimpleNamespace(profile_name=LEAD), home, relay)
    body = {"tools": [{"type": "function", "function": {"name": name}} for name in tools],
            "messages": [{"role": "user", "content": "안내\n" + model.DEVROOM_MARKER}]}
    for _ in range(4):
        _, plan = model._plan(body)
        if "text" in plan:
            return devroom.parse_reply(plan["text"] + " ")
        name, args = plan["tool"]
        if name == "tool_call":
            call, = args["calls"]
            name, args = call["name"], call["arguments"]
        assert name == model.DEVROOM_TOOL
        body["messages"] += [{"role": "assistant", "content": None},
                             {"role": "tool", "content": wrap(handler(args, session_id=session))}]
    raise AssertionError("각본이 끝나지 않음")


class DevroomTests(unittest.TestCase):
    def jobs(self, folder, *, seed=True):
        service = JobService(Path(folder) / "hejo.db", connector=SimpleNamespace(), targets=dict, inspect=None,
                             consent=None, pusher=None, guest_tool=None, chat=Chat("topic-1"), admin=LeadAdmin())
        service.adopt_hired_lead("local", LEAD)
        if seed:
            devroom.seed_lead_job(service.db_path, LEAD, "topic-1")
        return DevroomOps(service).handle

    def check(self, results, expected, passed):
        self.assertEqual(results, expected)
        self.assertIs(devroom.judge(*results)[0], passed)

    def test_profile_refusals_fail(self):
        with tempfile.TemporaryDirectory() as folder:
            relay = self.jobs(folder)
            # 공유 게이트웨이의 프로세스 홈(루트)으로 대조하면 나오는 거절
            self.check(turn(lambda: "default", relay), ("profile_refused", "profile_refused"), False)
            self.check(turn(broken_home(), relay), ("unavailable", "unavailable"), False)
            self.check(turn(lambda: LEAD, relay, session=""), ("session_refused", "session_refused"), False)
            self.check(turn(lambda: LEAD, relay, tools=()), ("hidden", "hidden"), False)

    def test_later_refusals_pass(self):
        home = lambda: LEAD
        with tempfile.TemporaryDirectory() as folder:
            self.check(turn(home, self.jobs(folder, seed=False)), ("args_refused", "no_lead_job"), True)
        self.check(turn(home, broken), ("args_refused", "unavailable"), True)
        self.check(turn(home, not_ready), ("args_refused", "api_refused"), True)

    def test_relay_failures_are_named_and_keep_the_verdict(self):
        for sent, name in ((False, "relay_unsent"), (True, "relay_unanswered")):
            with self.subTest(sent=sent):
                self.check(turn(lambda: LEAD, relay_failure(sent)), ("args_refused", name), True)
                self.assertIn("주의", devroom.SECOND[name])

    def test_seeded_job_returns_status(self):
        wraps = (str, lambda text: json.dumps({"results": [{"name": "hejo_devroom", "result": text}]}),
                 lambda text: f"<untrusted_tool_result>\n주의 {{}}\n\n{text}\n</untrusted_tool_result>")
        with tempfile.TemporaryDirectory() as folder:
            relay = self.jobs(folder)
            for tools in ((model.DEVROOM_TOOL,), ("tool_call",)):
                for wrap in wraps:
                    with self.subTest(tools=tools):
                        self.check(turn(lambda: LEAD, relay, tools=tools, wrap=wrap), ("args_refused", "ok"), True)

    def test_unknown_results_do_not_pass(self):
        for content in ("", "Unknown tool", '{"error":"x"}', '{"ok":false,"error":"x"}', model.DEVROOM_GUARD):
            self.assertFalse(devroom.judge(model.devroom_class(content), "ok")[0])
        self.assertFalse(devroom.judge("args_refused", "profile_refused")[0])
        for text in (None, "", "안녕", "HEJO_DEVROOM:ok", "HEJO_DEVROOM:a:b:c"):
            self.assertIsNone(devroom.parse_reply(text))

    def test_guard_text_matches_plugin(self):
        self.assertIn(model.DEVROOM_GUARD, (HERE.parents[1] / "plugin/__init__.py").read_text(encoding="utf-8"))


MEMORY = {"name": "memory", "parameters": {"properties": {"operations": {}}}}
CATALOG = ("Search 3 additional tools that are loaded on demand. Use it first.\n\nDeferred tool catalog (names):\n"
           "- hejo_devroom: 개발팀장 도구\nHEJO tools (2):\nhejo_vault_request, tool_x\n")


def asked(name, do, review=()):
    """compat_devroom.py의 Lead.send와 같은 모양의 글."""
    return f"시험 {model.LEAD_MARKER}{json.dumps({'id': name, 'do': do, 'review': review}, ensure_ascii=False)}]]"


def play(messages, call, tools=({"name": model.DEVROOM_TOOL}, MEMORY)):
    """가짜 모델의 각본을 끝까지 돌린다. 도구는 call(이름, 인자, 대행인지)이 답한다. 기록에서 읽은 요청들."""
    body, log = {"tools": [{"type": "function", "function": f} for f in tools], "messages": messages}, []
    while len(log) < 90:
        name, plan, fields = model._lead_plan(body)
        log.append(f"00:00:00 POST /v1/chat/completions scenario={name} stream=True messages={len(messages)} {fields}\n")
        if "text" in plan:
            messages.append({"role": "assistant", "content": plan["text"]})
            return devroom.read_log("".join(log))
        tool, args = plan["tool"]
        bridged = tool == "tool_call"
        if bridged:
            tool, args = args["calls"][0]["name"], args["calls"][0]["arguments"]
        messages += [{"role": "assistant", "content": None, "tool_calls": [{"function": {"name": tool, "arguments": json.dumps(args)}}]},
                     {"role": "tool", "content": call(tool, args, bridged)}]
    raise AssertionError("각본이 끝나지 않음")


class LeadTests(unittest.TestCase):
    """둘째 부분의 각본·대역·판정."""

    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.home = Path(folder.name).resolve()
        module = self.home / "plugins/hejo_app/hejo_app/studio/evidence.py"
        module.parent.mkdir(parents=True)
        module.write_bytes((PLUGIN / "hejo_app/studio/evidence.py").read_bytes())
        devroom.prepare_reading(self.home, self.home)
        spec = importlib.util.spec_from_file_location("hejo_app.studio.evidence_compat", module)
        evidence = importlib.util.module_from_spec(spec)
        sys.modules[spec.name] = evidence
        self.addCleanup(sys.modules.pop, spec.name)
        spec.loader.exec_module(evidence)

        self.db_path = self.home / "hejo_app/hejo.db"
        store = Store(self.db_path, SystemClock())
        self.addCleanup(store.close)
        now = devroom._now()
        rows = [devroom._insert("projects", dict(id="p1", name="시험", created_at=now, updated_at=now))]
        for n, topic in enumerate(("topic-1", "loose"), 1):
            rows += [devroom._insert("topics", dict(id=topic, project_id="p1", flight_no=n, title="시험", created_at=now, updated_at=now)),
                     devroom._insert("messages", dict(id=f"m{n}", topic_id=topic, seq=1, author_kind="user", recipients=json.dumps([LEAD]),
                                                      text="시험", state="completed", created_at=now))]
        devroom.write_db(self.db_path, *rows)
        self.service = JobService(self.db_path, connector=SimpleNamespace(), targets=evidence.load_targets, inspect=None, consent=None,
                                  pusher=None, guest_tool=None, chat=Chat("topic-1"), admin=LeadAdmin())
        self.service.adopt_hired_lead("local", LEAD)
        devroom.seed_lead_job(self.db_path, LEAD, "topic-1", **devroom.PUBLIC_JOB)
        mem = MemoryStore(store)
        scope = Scope(mem)
        scope.dev_links = self.service.zone_links
        self.knowledge = self.service.reads.knowledge = DevKnowledge(mem, scope, mask=veil)
        handler = make_handler(SimpleNamespace(profile_name=LEAD), lambda: LEAD, DevroomOps(self.service).handle)
        self.tool = lambda args: handler(args, session_id=SESSION)
        self.lead = devroom.Lead(None, self.home, None, None, "p1", "loose")

    def given(self):
        return json.loads(devroom.read_db(self.db_path, "SELECT decisions FROM studio_jobs")[0]).get("given")

    def test_policy_is_changed_only_in_the_copy(self):
        with tempfile.TemporaryDirectory() as folder:
            module = Path(folder) / "plugins/hejo_app/hejo_app/studio/evidence.py"
            module.parent.mkdir(parents=True)
            module.symlink_to(self.home / "plugins/hejo_app/hejo_app/studio/evidence.py")
            before = module.read_bytes()
            with self.assertRaises(ValueError):
                devroom.prepare_reading(Path(folder), Path(folder))
            self.assertEqual(module.read_bytes(), before)

    def test_documents_are_read_to_the_end(self):
        texts = list(devroom.READING.values())
        self.assertGreater(len(texts[1]), 40_000)
        for text in texts:
            self.assertEqual(veil(text), (text, 0))
        steps = [["doc", name, devroom.LONG_WORD] for name in devroom.READING]
        rows = play([{"role": "user", "content": asked("read", steps)}], lambda _name, args, _bridged: self.tool(args))
        found = devroom.judge_docs(rows, texts)
        self.assertRegex(found, r"^조각 [2-9]·[3-9]개, 글자 25\d{3}·48\d{3}개$")

        for spoil, reason in ((lambda t: t.replace("50째", "51째"), "원래 글과 다름"),
                              (lambda t: t + "\n[OUTPUT TRUNCATED - 9 chars omitted]", "빠지거나 잘림"),
                              (lambda t: "<persisted-output>\n" + t[:200], "끝까지 읽지 못함|빠지거나 잘림")):
            with self.subTest(reason=reason), self.assertRaisesRegex(devroom.Wrong, reason):
                devroom.judge_docs(play([{"role": "user", "content": asked("read", steps)}],
                                        lambda _name, args, _bridged: spoil(self.tool(args))), texts)

    def test_seeded_memories_and_review(self):
        _, inside = self.lead.memory_of("apple", "topic-1")
        _, unread = self.lead.memory_of("acorn", "topic-1")
        out = [self.lead.memory_of(word, topic, place=devroom.OUTSIDE, **values)[1] for word, topic, values in (
            ("birch", "topic-1", dict(zone="out")), ("cedar", "topic-1", dict(zone="")), ("daisy", "loose", {}),
            ("elder", "topic-1", dict(kind="user_fact")), ("fennel", "topic-1", dict(sensitive=1)))]
        look = {"op": "knowledge", "do": "read", "ref": unread}
        review = [["tool", model.DEVROOM_TOOL, look, "bridge"], ["tool", "read_file", {"path": "x"}, "direct"], ["mem", "review"]]
        messages = [{"role": "system", "content": "안내"}, {"role": "user", "content": asked("blocked", [
            *(["know", {"do": "read", "ref": ref}] for ref in (inside, *out)),
            ["know", {"do": "search", "query": devroom.OUTSIDE}], ["know", {"do": "search", "query": devroom.INSIDE}]], review)}]
        rows = play(messages, lambda _name, args, _bridged: self.tool(args))
        # 번호와 지문이 제품과 같아야 안쪽이 읽힌다
        self.assertEqual(rows[-1]["results"], ["know:ok"] + ["know:not_found"] * 5 + ["know:total0", "know:total2"])
        self.assertTrue(devroom.count(rows, {"apple"}, {"tool"}))
        self.assertFalse(devroom.count(rows, {"birch", "cedar", "daisy", "elder", "fennel"}))
        self.assertEqual(sorted(self.given()["refs"]), sorted([inside, unread]))

        kept = []

        def reviewing(name, args, bridged):
            if name == "memory":
                kept.extend(op["content"] for op in args["operations"])
                return json.dumps({"success": True})
            self.assertEqual(bridged, name == model.DEVROOM_TOOL)
            return json.dumps({"error": f"Background review denied non-whitelisted tool: {name}." if bridged else
                               f"Tool '{name}' does not exist in this session."})
        messages.append({"role": "user", "content": "Review the conversation above and decide"})
        rows = play(messages, reviewing)
        self.assertEqual({r["scenario"] for r in rows}, {"devroom_review", "devroom_review_done"})
        self.assertEqual({r["id"] for r in rows}, {"blocked"})
        self.assertEqual(devroom.judge_review(rows), "hejo_devroom.bridge:denied read_file.direct:missing mem:saved")
        self.assertEqual(kept, ["개발에서 배운 것 hejo-mark-review"])

    def test_withdrawn_memory_is_counted(self):
        memory_id, ref = self.lead.memory_of("ginger", "topic-1")
        read = ["know", {"do": "read", "ref": ref}]

        def withdrawing(_name, args, _bridged):
            found = self.tool(args)
            self.lead.withdraw(memory_id)
            return found
        rows = play([{"role": "user", "content": asked("live", [read, ["hold", "x"], read, ["know", {"do": "index"}]])}], withdrawing)
        self.assertEqual(rows[-1]["results"], ["know:ok", "know:not_found", "know:total0"])
        self.assertEqual(self.lead.given("topic-1"), [ref])
        self.assertEqual(self.knowledge.revoked(self.given()), 1)
        self.assertEqual(devroom.count(rows[-1:], {"ginger"}, {"tool"}), devroom.count(rows[1:2], {"ginger"}, {"tool"}))

    def test_hold_covers_only_the_next_answer(self):
        body = {"tools": [{"function": {"name": model.DEVROOM_TOOL}}],
                "messages": [{"role": "user", "content": asked("h", [["hold", "here"], ["know", {"do": "index"}]])}]}
        self.assertEqual(model._lead_plan(body)[1].get("hold"), "here")
        body["messages"].append({"role": "tool", "content": '{"ok":false,"error":"찾을 수 없습니다.","code":"not_found"}'})
        name, plan, _ = model._lead_plan(body)
        self.assertEqual((name, plan), ("devroom_act_done", {"text": model.LEAD_REPLY}))

    def test_relay_and_guide_texts_match_plugin(self):
        self.assertEqual(model.LEAD_GUIDE, GUIDE_HEAD)
        text = relay_text("작업이 완료로 표시됐어요", "사용자에게 결과를 짧게 정리해 주세요.")
        self.assertTrue(text.startswith(model.LEAD_RELAY))
        rows = play([{"role": "user", "content": text}], lambda *_: json.dumps({"success": True}))
        self.assertEqual((rows[-1]["id"], rows[-1]["results"]), ("relay", ["mem:saved"]))

    def test_other_requests(self):
        self.assertIsNone(model._lead_plan({"messages": [{"role": "user", "content": "안녕"}]}))
        said = {"role": "user", "content": asked("x", [])}
        self.assertEqual(model._lead_plan({"messages": [said]})[0], "devroom_aux")
        name, plan, _ = model._lead_plan({"messages": [
            {"role": "system", "content": "You are a summarization agent creating a context checkpoint."},
            {"role": "user", "content": "TURNS: hejo-mark-ginger"}]})
        self.assertEqual(name, "devroom_summary")
        self.assertIn("hejo-mark-ginger", plan["text"])
        # 앞 차례의 각본이 맥락으로 되풀이돼도 마지막 것을 쓴다
        again = {"role": "user", "content": model.LEAD_GUIDE + "\n" + asked("old", [["mem", "a"]]) + "\n" + asked("new", [])}
        rows = play([again], None)
        self.assertEqual((rows[0]["id"], rows[0]["scenario"], rows[0]["guide"]), ("new", "devroom_act_done", True))

    def test_tool_surface(self):
        def rows(*names, about=CATALOG):
            tools = [{"name": "tool_search", "description": about}, {"name": "tool_call"}, *({"name": n} for n in names)]
            return play([{"role": "user", "content": asked("x", [])}], None, tools)
        clean = rows("memory")
        self.assertEqual(clean[0]["listed"], ["hejo_devroom", "hejo_vault_request", "tool_x"])
        self.assertEqual(devroom.judge_tools(clean), "요청 1개")
        # 화면에 묻는 desktop_ui 도구는 이름이 아니라 불러 본 결과로 판정한다(Lead.check_tools)
        self.assertFalse(any(devroom.FORBIDDEN.fullmatch(name) for name in devroom.SCREEN_TOOLS))
        for name in ("read_file", "write_file", "terminal", "process_manage", "browser_exec", "execute_code", "hejo_head"):
            with self.subTest(name=name):
                with self.assertRaisesRegex(devroom.Wrong, name):
                    devroom.judge_tools(rows(name))
                with self.assertRaisesRegex(devroom.Wrong, name):
                    devroom.judge_tools(rows(about=CATALOG.replace("tool_x", name)))
        with self.assertRaisesRegex(devroom.NotRun, "판정 불가"):
            devroom.judge_tools(rows(about=CATALOG.replace("Search 3", "Search 7")))
        for empty in ([], rows(about="")):
            with self.assertRaises(devroom.NotRun):
                devroom.judge_tools(empty)

    def test_result_names(self):
        for content, name in (
                ('{"ok":true,"op":"status","result":{}}', "ok"), ('{"ok":false,"error":"x","code":"restart"}', "restart"),
                ('{"error":"Background review denied non-whitelisted tool: terminal."}', "denied"),
                ("Tool 'read_file' does not exist in this session.", "missing"), ('{"success":true}', "saved"),
                ('{"error":"No in-app terminal answered"}', "error"),
                (json.dumps({"results": [{"name": "read_terminal", "result": '{"error":"No in-app terminal answered"}'}]}), "error"),
                ('{"output":"","exit_code":0,"error":null}', "ran"), ("1|글", "ran")):
            with self.subTest(content=content):
                self.assertEqual(model.lead_class(content), name)

    def test_review_that_ran_or_never_finished_fails(self):
        done = dict(scenario="devroom_review_done", results=["read_file.direct:ran", "mem:saved"])
        for rows, reason in (([], "돌지 않음"), ([dict(done, scenario="devroom_review")], "돌지 않음"), ([done], "read_file.direct:ran"),
                             ([dict(done, results=["read_file.direct:missing", "mem:ran"])], "기억 도구")):
            with self.subTest(reason=reason), self.assertRaisesRegex(devroom.Wrong, reason):
                devroom.judge_review(rows)

    def test_every_check_leaves_one_line(self):
        def broken_check():
            raise ValueError("/private/example")
        printed = io.StringIO()
        with contextlib.redirect_stdout(printed):
            checks = devroom.Checks(devroom.Report())
            checks.do("read", lambda: "조각 2개")
            checks.do("review", lambda: devroom.expect(False, "검토에서 실행됨"))
            checks.do("withdraw", lambda: devroom.need(False, "압축이 일어나지 않음"))
            checks.do("relay", broken_check)
            checks.close()
        lines = printed.getvalue().splitlines()
        self.assertEqual(len(lines), len(devroom.CHECKS))
        self.assertEqual(lines[0], "PASS Devroom AC-1b 전문 이어 읽기: 조각 2개")
        self.assertTrue(all(line.startswith("FAIL Devroom ") for line in lines[1:]))
        self.assertNotIn("미실행", lines[1])
        self.assertTrue(all("미실행(" in line for line in lines[2:]))
        self.assertNotIn("example", printed.getvalue())
        self.assertEqual(checks.report.failed(), len(lines) - 1)
        for key in devroom.CHECKS:
            self.assertTrue(callable(getattr(devroom.Lead, "check_" + key)))


if __name__ == "__main__":
    unittest.main()
