"""--devroom-profile의 분류·판정·대역 행 시험. Hermes와 네트워크 없이 제품의 실제 도구 처리기와 작업 서비스로 확인한다."""

import json
import sys
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace

HERE = Path(__file__).resolve().parent
sys.path[:0] = [str(HERE), str(HERE.parents[1] / "plugin")]
import compat_devroom as devroom
import fake_model_server as model
from hejo_app.errors import ApiError, RelayError
from hejo_app.studio.development import JobService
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
                             consent=None, pusher=None, guest_tool=None, chat=Chat("topic-1"))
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


if __name__ == "__main__":
    unittest.main()
