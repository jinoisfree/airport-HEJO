"""실제 Hermes 없이 후속 답 검사의 판정·관측 정리·가짜 모델 각본·인자 거절만 시험한다."""
import copy
import os
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path
from unittest.mock import patch

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import compat_follow_up as follow
import fake_model_server as model

AUTO = "process_complete"


def start(at, key, kind=None):
    return {"at": at, "type": "message.start", "admission_id": key, "display_kind": kind}


def tool(at, key):
    return {"at": at, "type": "tool.start", "admission_id": key}


def complete(at, key, *found, outcome=None):
    return {"at": at, "type": "message.complete", "admission_id": key, "outcome": outcome,
            "status": None if outcome else "complete", "empty": not found, "marks": list(found)}


def row(seen, closed, of=None, state="done", error=None):
    return {"seen": seen, "closed": closed, "follow_up_of": of, "state": state, "error": error}


def record(raw, users, replies, deliveries, sent, **times):
    """`replies`는 (전달, 표식…) 묶음이다. 화면 이벤트는 메시지마다 생성·완료를 한 번씩 넣는다."""
    messages = [{"id": f"u{i}", "author": "user", "delivery": None, "state": "completed", "marks": []} for i in range(users)]
    messages += [{"id": f"m{i}", "author": "agent", "delivery": key, "state": "completed", "marks": list(found)}
                 for i, (key, *found) in enumerate(replies)]
    sse = [{"type": "message.created", "message": m["id"]} for m in messages]
    sse += [{"type": "message.completed", "message": m["id"]} for m in messages if m["author"] == "agent"]
    return {"raw": raw, "messages": messages, "deliveries": deliveries, "sse": sse, "sent": sent, "times": times,
            "silent_served": True}


def late(first, result, **times):
    return record([start(1, "a"), tool(2, "a"), complete(3, "a", first), start(10, "b", AUTO), complete(11, "b", result)],
                  1, [("d1", first), ("d2", result)], {"d1": row(0, 3.1), "d2": row(10.1, 11.1, "d1")}, ["d1"], **times)


GOOD = {
    "F1": late("HEJO_F1_FIRST", "HEJO_FOLLOW_RESULT"),
    "F2": record([start(1, "a"), complete(2, "a", "HEJO_F2_FIRST"), start(5, "b", AUTO), tool(6, "b"),
                  complete(9, "b", "HEJO_F2_AUTO"), start(10, "c"), complete(11, "c", "HEJO_F2_SECOND"),
                  start(12, "d"), complete(13, "d", "HEJO_F2_THIRD")],
                 3, [("d1", "HEJO_F2_FIRST"), ("d4", "HEJO_F2_AUTO"), ("d2", "HEJO_F2_SECOND"), ("d3", "HEJO_F2_THIRD")],
                 {"d1": row(0, 2), "d4": row(5.1, 9.1, "d1"), "d2": row(7, 11), "d3": row(8, 13)}, ["d1", "d2", "d3"],
                 sent2=7, sent3=8),
    "F3": record([start(1, "a"), tool(2, "a"), complete(5, "b", outcome="cancelled"), complete(8, "a", "HEJO_F3_OWN"),
                  start(9, "c", AUTO), complete(10, "c", "HEJO_F3_RESULT")],
                 1, [("d1", "HEJO_F3_OWN"), ("d2", "HEJO_F3_RESULT")],
                 {"d1": row(0, 8.1), "d2": row(9.1, 10.1, "d1")}, ["d1"], released=7),
    "F4": record([start(1, "a"), complete(2, "a", "HEJO_F4_FIRST"), start(5, "b", AUTO), complete(6, "b", "NO_REPLY")],
                 1, [("d1", "HEJO_F4_FIRST")], {"d1": row(0, 2)}, ["d1"]),
    "F5": late("HEJO_F5_FIRST", "HEJO_F5_RESULT", rebuilt=8),
    "F7": {**record([start(1, "a"), tool(2, "a"), complete(3, "a", "HEJO_F7_FIRST"), start(5, "b", AUTO),
                     {"at": 7, "type": "session.info", "admission_id": None, "queued": [False]},
                     complete(9, "b", "HEJO_F7_AUTO"), start(10, "c"), dict(tool(11, "c"), secure=True),
                     complete(12, "c", "HEJO_F7_SECOND")],
                    2, [("d1", "HEJO_F7_FIRST"), ("d3", "HEJO_F7_AUTO"), ("d2", "HEJO_F7_SECOND")],
                    {"d1": row(0, 3.1), "d3": row(5.1, 9.1, "d1"), "d2": row(6, 12.1)}, ["d1", "d2"]),
           "calls": [{"delivery": "d2", "live": True}]},
}


class JudgeTests(unittest.TestCase):
    def fails(self, scene, change, reason):
        rec = copy.deepcopy(GOOD[scene])
        change(rec)
        ok, why = follow.JUDGES[scene](rec)
        self.assertFalse(ok, scene)
        self.assertIn(reason, why)
        self.assertEqual(reason == follow.UNMET, why.startswith(follow.UNMET), why)

    def test_good_records_pass(self):
        for scene, rec in GOOD.items():
            with self.subTest(scene):
                self.assertEqual(follow.JUDGES[scene](rec), (True, ""))

    def test_missing_condition_is_failure_even_when_screen_looks_right(self):
        def drop(key):
            return lambda rec: rec.update(raw=[e for e in rec["raw"] if e["admission_id"] != key])

        for scene in GOOD:
            with self.subTest(scene):
                self.fails(scene, drop("b"), follow.UNMET)
        self.fails("F2", lambda rec: rec["times"].update(sent3=9.5), follow.UNMET)
        self.fails("F2", lambda rec: rec["raw"].pop(3), follow.UNMET)  # 자동 차례의 도구 호출
        self.fails("F3", lambda rec: rec["raw"][2].update(at=8.5), follow.UNMET)  # 내 차례가 끝난 뒤의 취소
        self.fails("F4", lambda rec: rec.update(silent_served=False), follow.UNMET)
        self.fails("F5", lambda rec: rec["times"].update(rebuilt=10.5), follow.UNMET)
        self.fails("F1", lambda rec: rec["raw"][3].update(display_kind="internal_notification"), follow.UNMET)

    def test_secure_input_condition(self):
        def hidden(rec):  # 도구가 보이지 않아 글로만 답함. 연결 함수가 불렸다고 적혀 있어도 통과가 아니다
            del rec["raw"][7]

        self.fails("F7", hidden, follow.UNMET)
        self.fails("F7", lambda rec: rec["raw"][7].update(secure=False), follow.UNMET)  # 다른 도구만 부름
        self.fails("F7", lambda rec: rec["raw"][7].update(admission_id="b"), follow.UNMET)  # 자동 차례가 부름
        self.fails("F7", lambda rec: rec["raw"][7].update(admission_id="a"), follow.UNMET)  # 첫 질문이 부름
        self.fails("F7", lambda rec: rec["raw"].pop(4), follow.UNMET)  # 대기열에 없었음
        self.fails("F7", lambda rec: rec["raw"][4].update(queued=[True]), follow.UNMET)  # 줄 선 것은 알림뿐
        for at in (0.5, 9.5):  # 질문 1의 옛 대기 상태, 자동 차례가 끝난 뒤 접수
            self.fails("F7", lambda rec: rec["raw"][4].update(at=at), follow.UNMET)
        self.fails("F7", lambda rec: rec["raw"][2].update(at=8), follow.UNMET)  # 질문 1이 끝나기 전에 시작한 자동 차례
        self.fails("F7", lambda rec: (hidden(rec), rec["sent"].pop()), follow.UNMET)  # 질문 2를 보내지 못함

    def test_secure_input_failures(self):
        self.fails("F7", lambda rec: rec["calls"].clear(), "0회 불림")
        self.fails("F7", lambda rec: rec["calls"].append(dict(rec["calls"][0])), "2회 불림")
        for other in ("d1", "d3"):
            self.fails("F7", lambda rec: rec["calls"][0].update(delivery=other), "질문 2가 아닌 전달")
        self.fails("F7", lambda rec: rec["calls"][0].update(live=False), "권한이 살아 있지 않음")
        self.fails("F7", lambda rec: rec["deliveries"]["d2"].update(state="failed", error="interrupted"), "질문 2: 전달이 failed")
        self.fails("F7", lambda rec: rec["messages"][4].update(marks=["HEJO_F7_AUTO"]), "질문 2: 다른 답이 붙음")
        self.fails("F7", lambda rec: rec["messages"].pop(3), "답이 뜨지 않음")
        self.fails("F7", lambda rec: rec["deliveries"]["d3"].update(follow_up_of=None), "후속 전달에 있지 않음")

    def test_old_plugin_defects(self):
        def lost(rec):
            rec["messages"].pop()
            del rec["deliveries"]["d2"]

        self.fails("F1", lost, "답이 뜨지 않음")
        self.fails("F5", lost, "답이 뜨지 않음")

        def early(rec):
            lost(rec)
            rec["messages"][1]["marks"] = []
            rec["deliveries"]["d1"]["closed"] = 5.1

        self.fails("F3", early, "일찍 닫힘")
        self.fails("F3", early, "빈 답으로 닫힘")

        def shifted(rec):
            rec["messages"] = [m for m in rec["messages"] if m["delivery"] != "d4"]
            del rec["deliveries"]["d4"]
            rec["messages"][4]["marks"], rec["messages"][5]["marks"] = ["HEJO_F2_AUTO"], ["HEJO_F2_SECOND"]

        self.fails("F2", shifted, "질문 2: 다른 답이 붙음")
        self.fails("F2", shifted, "질문 3: 다른 답이 붙음")

    def test_duplicates_order_and_leftovers(self):
        self.fails("F1", lambda rec: rec["messages"].append(dict(rec["messages"][-1], id="again")), "2번 뜸")
        self.fails("F1", lambda rec: rec["sse"].append(rec["sse"][-1]), "message.completed가 2개")
        self.fails("F1", lambda rec: rec["deliveries"]["d2"].update(follow_up_of=None), "후속 전달에 있지 않음")
        self.fails("F2", lambda rec: rec["deliveries"]["d4"].update(seen=6.5), "tool.start보다 늦음")
        self.fails("F2", lambda rec: rec["deliveries"]["d2"].update(state="failed", error="interrupted"), "interrupted")
        self.fails("F2", lambda rec: rec["raw"].append(complete(14, "e", outcome="steered")), "취소되거나 합쳐진")
        self.fails("F4", lambda rec: rec["deliveries"].update(d2=row(5.1, None, "d1", "running")), "후속 전달 행이 남음")
        self.fails("F4", lambda rec: rec["sse"].append({"type": "message.created", "message": "x"}), "새 메시지 이벤트")
        self.fails("F4", lambda rec: rec["messages"].append(dict(rec["messages"][-1], id="x", marks=[])), "메시지 수가 다름")


class ObservationTests(unittest.TestCase):
    def test_trim_keeps_no_text(self):
        event = follow.trim({"type": "message.complete", "seq": 3, "replay_epoch": "e", "admission_id": "adm",
                             "payload": {"text": "비밀 HEJO_F3_OWN", "status": "complete"}}, 1.0)
        self.assertEqual((event["marks"], event["empty"]), (["HEJO_F3_OWN"], False))
        self.assertNotIn("비밀", repr(event))
        cancelled = follow.trim({"type": "message.complete", "payload": {"text": "", "admission_id": "adm",
                                                                          "outcome": "cancelled"}}, 1.0)
        self.assertEqual((cancelled["admission_id"], cancelled["outcome"], cancelled["empty"]), ("adm", "cancelled", True))
        info = follow.trim({"type": "session.info", "payload": {"pending": [
            {"status": "queued", "automation": True, "text": "비밀"}, {"status": "started", "automation": False}]}}, 1.0)
        self.assertEqual(info["queued"], [True])
        self.assertNotIn("비밀", repr(info))

    def test_trim_marks_secure_tool_without_arguments(self):
        for name, secure in (("hejo_secure_input", True), ("tool_call", False), ("terminal", False)):
            event = follow.trim({"type": "tool.start", "admission_id": "adm",
                                 "payload": {"name": name, "args": {"label": "비밀"}}}, 1.0)
            self.assertIs(event["secure"], secure)
            self.assertNotIn("비밀", repr(event))
        self.assertIn("a3:start(-) a3:tool(보안 입력) a3:complete(complete)", follow.order(GOOD["F7"]["raw"]))

    def test_replayed_events_go_back_to_their_place(self):
        received = [{"epoch": e, "seq": s} for e, s in (("x", 3), ("x", 1), ("x", 2), ("y", 1))]
        self.assertEqual([(e["epoch"], e["seq"]) for e in follow.in_order(received)], [("x", 1), ("x", 2), ("x", 3), ("y", 1)])

    def test_order_hides_identifiers(self):
        self.assertEqual(follow.order(GOOD["F3"]["raw"]),
                         "a1:start(-) a1:tool a2:complete(cancelled,빈 글) a1:complete(complete) "
                         "a3:start(process_complete) a3:complete(complete)")

    def test_silence_lists(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "source.py"
            for source in ('X = frozenset({"A", "B"})', 'X: tuple = ("A", "B")', 'X = {"B", "A"}'):
                path.write_text(source, encoding="utf-8")
                self.assertEqual(follow.literal_names(path, "X"), {"A", "B"})
            self.assertIsNone(follow.literal_names(path, "Y"))
            path.write_text("X = frozenset(build())", encoding="utf-8")
            self.assertIsNone(follow.literal_names(path, "X"))
            self.assertIsNone(follow.literal_names(Path(directory) / "missing.py", "X"))
        self.assertTrue(follow.compare_silence({"A"}, {"A"})[0])
        for hermes, hejo in (({"A"}, {"A", "B"}), ({"A"}, None), (None, {"A"})):
            self.assertFalse(follow.compare_silence(hermes, hejo)[0])


class ModelTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.signals = Path(directory.name)
        signals = patch.object(model, "_signals", self.signals)
        signals.start()
        self.addCleanup(signals.stop)

    def plan(self, text, results=0, tools=("terminal",)):
        return model._follow_plan({
            "tools": [{"function": {"name": name}} for name in tools],
            "messages": [{"role": "user", "content": text}, *[{"role": "tool", "content": "{}"}] * results]})

    def test_question_and_automatic_turn(self):
        name, plan = self.plan("[[follow:f1]]")
        command = plan["tool"][1]
        self.assertEqual((name, command["background"], command["notify_on_complete"]), ("follow_f1_bg", True, True))
        self.assertEqual(self.plan("[[follow:f1]]", 1)[1], {"text": "HEJO_F1_FIRST"})
        # 알림 글에는 명령과 출력이 함께 들어온다
        self.assertEqual(self.plan("Command: " + command["command"] + "\nOutput:\nHEJO_BG_f1"),
                         ("follow_f1_auto", {"text": "HEJO_FOLLOW_RESULT"}))
        self.assertEqual(self.plan("HEJO_BG_f3a HEJO_BG_f3b")[1], {"text": "HEJO_F3_RESULT"})
        self.assertEqual(self.plan("HEJO_BG_f4"), ("follow_f4_auto", {"text": "NO_REPLY"}))
        self.assertEqual(self.plan("HEJO_BG_f2")[1]["tool"][0], "terminal")
        self.assertEqual(self.plan("HEJO_BG_f2", 1)[1], {"text": "HEJO_F2_AUTO", "hold": "f2-auto"})
        self.assertEqual(self.plan("[[follow:f6]]")[1]["tool"][1]["watch_patterns"], ["HEJO_BG_f6"])
        self.assertEqual(self.plan("[[follow:f3]]", tools=())[0], "follow_aux")

    def test_secure_input_is_called_the_way_it_is_shown(self):
        self.assertEqual(model.SECURE_TOOL, follow.SECURE_TOOL)
        args = {"mode": "screen", "label": "시험 입력"}
        self.assertEqual(self.plan("[[follow:f7]]", 1)[1], {"text": "HEJO_F7_FIRST", "hold": "f7-turn"})
        self.assertEqual(self.plan("HEJO_BG_f7")[1], {"text": "HEJO_F7_AUTO", "hold": "f7-auto"})
        self.assertEqual(self.plan("[[follow:f7b]]", tools=("terminal", "tool_call", "hejo_secure_input")),
                         ("follow_f7b_direct", {"tool": ("hejo_secure_input", args)}))
        self.assertEqual(self.plan("[[follow:f7b]]", tools=("terminal", "tool_call")),
                         ("follow_f7b_bridged", {"tool": ("tool_call", {"calls": [
                             {"name": "hejo_secure_input", "arguments": args}]})}))
        self.assertEqual(self.plan("[[follow:f7b]]"), ("follow_f7b_hidden", {"text": "HEJO_F7_HIDDEN"}))
        self.assertEqual(self.plan("[[follow:f7b]]", 1), ("follow_f7b", {"text": "HEJO_F7_SECOND"}))

    def test_command_waits_for_signal(self):
        with subprocess.Popen(["/bin/sh", "-c", model._follow_command("f1")], stdout=subprocess.PIPE, text=True) as process:
            time.sleep(0.3)
            self.assertIsNone(process.poll())
            (self.signals / "f1.go").touch()
            self.assertEqual(process.communicate(timeout=10)[0], "HEJO_BG_f1\n")

    def test_hold_waits_for_signal_with_limit(self):
        with patch.object(model, "HOLD_SECONDS", 0.1):
            model._hold("f2-auto")
        self.assertTrue((self.signals / "f2-auto.held").exists())
        (self.signals / "f3-turn.go").touch()
        with patch.object(model.time, "sleep", side_effect=AssertionError):
            model._hold("f3-turn")


class ArgumentTests(unittest.TestCase):
    def run_check(self, *args):
        # 거절은 임시 폴더를 만들기 전이어야 한다. 그 뒤의 복제·설치·Hermes 실행도 막는다.
        script = 'mktemp() { echo unexpected-mktemp >&2; return 1; }; export -f mktemp; exec bash "$0" "$@"'
        return subprocess.run(["bash", "-c", script, str(HERE / "check-compat.sh"), *args], capture_output=True, text=True,
                              timeout=30, env={**os.environ, "HERMES_HOME": "/nonexistent"})

    def test_conflicts_are_usage_errors(self):
        ref = ("--hermes-ref", "v1.0.6")
        for extra in (("--hermes-src", "."), ("--static-only",), ("--log-dir", "x"), ("--vault",), ("--vault-rpc-only",),
                      ("--agent-tools",), ("--bridge-events",), ("--learning",), ("--plugin-src",),
                      ("--plugin-src", "/nonexistent")):
            with self.subTest(extra):
                done = self.run_check(*ref, "--follow-up", *extra)
                self.assertEqual((done.returncode, "unexpected-mktemp" in done.stderr), (2, False), done.stderr)
        root = str(HERE.parents[1])
        self.assertEqual(self.run_check(*ref, "--plugin-src", root).returncode, 2)
        self.assertEqual(self.run_check("--follow-up").returncode, 2)
        # 올바른 조합은 인자 검사를 지나 임시 폴더 만들기에서 멈춘다
        self.assertIn("unexpected-mktemp", self.run_check(*ref, "--follow-up", "--plugin-src", root, "--report", "x").stderr)


if __name__ == "__main__":
    unittest.main()
