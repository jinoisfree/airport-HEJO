"""실제 Hermes 없이 예약 검사의 판정·가짜 모델 각본·격리 확인·인자 거절만 시험한다."""
import copy
import os
import subprocess
import sys
import tempfile
import unittest
from datetime import datetime, timedelta, timezone
from pathlib import Path
from unittest.mock import patch

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import compat_schedule as schedule
import fake_model_server as model

JOB = "0123456789ab"
DUE = datetime(2030, 1, 2, 3, 4, tzinfo=timezone.utc)


def result(text, *, ok=True, job=JOB, **changes):
    return {"seq": 1, "author_kind": "agent", "state": "completed", "delivery_id": None, "text": text,
            "schedule": {"profile": schedule.EMPLOYEE, "job_id": job, "name": "이름", "ok": ok}, **changes}


def said(text, author="user", delivery=None):
    return {"seq": 1, "author_kind": author, "state": "completed", "delivery_id": delivery, "text": text}


class JudgeTests(unittest.TestCase):
    def test_results_must_match_one_by_one(self):
        good = [said("질문"), result("A"), result("B")]
        self.assertEqual(schedule.judge_results(good, JOB, ["A", "B"]), "")
        self.assertEqual(schedule.judge_results([result("A", ok=False)], JOB, ["A"], ok=False), "")
        for name, bad in {
            "없음": [said("A", "agent", "d1")],
            "두 번": [result("A"), result("A")],
            "다른 답": [result("B")],
            "다른 예약": [result("A", job="ba9876543210")],
            "실패로 표시": [result("A", ok=False)],
            "전달이 붙음": [result("A", delivery_id="d1")],
            "끝나지 않음": [result("A", state="streaming")],
        }.items():
            with self.subTest(name):
                self.assertTrue(schedule.judge_results(bad, JOB, ["A"]))

    def test_moved_job_runs_once_a_day(self):
        good = dict(messages=[result("A")], job_id=JOB, runs=1, asked=1, due=DUE, next_run_at=DUE + timedelta(days=1), mark="A")
        self.assertEqual(schedule.judge_daily(**good), "")
        for name, change in {
            "옛 실행기도 돎": {"messages": [said("[HEJO 매일 실행 0123456789] 일"), result("A")]},
            "결과 두 번": {"messages": [result("A"), result("A")]},
            "실행 두 번": {"runs": 2},
            "모델 요청 두 번": {"asked": 2},
            "실행 안 함": {"messages": [], "runs": 0, "asked": 0},
            "오늘 또 돎": {"next_run_at": DUE},
            "다음 실행 없음": {"next_run_at": None},
        }.items():
            with self.subTest(name):
                self.assertTrue(schedule.judge_daily(**{**good, **change}))

    def test_near_job_is_run_by_the_old_runner_only(self):
        old = [said("[HEJO 매일 실행 0123456789] 일 A"), said("A", "agent", "d1")]
        good = dict(messages=old, runs=0, due=DUE, next_run_at=DUE + timedelta(days=1), mark="A")
        self.assertEqual(schedule.judge_near(**good), "")
        for name, change in {
            "두 실행기가 함께 돎": {"messages": [*old, result("A")], "runs": 1},
            "결과 없이 Hermes도 돎": {"runs": 1},
            "아무도 안 돎": {"messages": []},
            "옛 실행 두 번": {"messages": old * 2},
            "오늘 또 돎": {"next_run_at": DUE},
        }.items():
            with self.subTest(name):
                self.assertTrue(schedule.judge_near(**{**good, **change}))

    def test_mismatch_names_fields_but_not_values(self):
        self.assertEqual(schedule.mismatch({"a": 1, "b": None}, {"a": 1, "c": 2}), "")
        reason = schedule.mismatch({"prompt": "비밀 할 일", "name": "같음"}, {"prompt": "다른 할 일", "name": "같음"})
        self.assertIn("prompt", reason)
        self.assertNotIn("할 일", reason)
        self.assertNotIn("name", reason)
        self.assertTrue(schedule.mismatch({"enabled": True}, None))

    def test_moment_and_minute(self):
        self.assertEqual(schedule.moment("2030-01-02T12:04:00.123+09:00"), DUE)
        self.assertEqual(schedule.moment("2030-01-02T03:04:00Z"), DUE)
        self.assertIsNone(schedule.moment(None))
        self.assertIsNone(schedule.moment("내일"))
        self.assertEqual(schedule.whole_minute(DUE), DUE)
        self.assertEqual(schedule.whole_minute(DUE + timedelta(microseconds=1)), DUE + timedelta(minutes=1))

    def test_numbers_are_masked(self):
        self.assertEqual(schedule.masked(f"예약 {JOB} 글 msg_{JOB} 옛 번호 0123456789"), "예약 # 글 # 옛 번호 #")
        self.assertEqual(schedule.masked("HTTP 404 HEJO_CRON_DONE_basic"), "HTTP 404 HEJO_CRON_DONE_basic")

    def test_requests_match_the_whole_scenario_name(self):
        log = "POST /v1 scenario=cron_moved stream=True\nPOST /v1 scenario=cron_moved_x stream=True\n"
        self.assertEqual(len(schedule.requests(log, "cron_moved")), 1)


class ModelTests(unittest.TestCase):
    def plan(self, *messages, tools=("terminal",)):
        return model._schedule_plan({"messages": copy.deepcopy(list(messages)), "tools": [{"function": {"name": name}} for name in tools]})

    def test_job_answers(self):
        ask = {"role": "user", "content": "일 [[cron:basic]]"}
        self.assertEqual(self.plan(ask), ("cron_basic", {"text": "HEJO_CRON_DONE_basic"}, ""))
        self.assertEqual(self.plan(ask, tools=())[0], "cron_aux")
        self.assertEqual(self.plan({"role": "user", "content": "인사"})[0], "cron_other")
        held = self.plan({"role": "user", "content": [{"type": "text", "text": "[[cron:hold_stop]]"}]})
        self.assertEqual(held, ("cron_hold_stop", {"text": "HEJO_CRON_DONE_hold_stop", "hold": "hold_stop"}, ""))
        self.assertEqual(self.plan({"role": "user", "content": "[[cron:down]]"}), ("cron_down", {"status": 400}, ""))

    def test_failure_is_declared_on_its_own_first_line(self):
        text = self.plan({"role": "user", "content": "[[cron:fail]]"})[1]["text"]
        self.assertEqual(text.splitlines()[0], "[CRON_FAILURE]")
        self.assertIn("HEJO_CRON_EVIDENCE", text)

    def test_reply_tells_whether_the_result_was_in_the_request(self):
        ask = {"role": "user", "content": "답 [[cron-ask:basic]]"}
        self.assertEqual(self.plan(ask), ("cron_ask_basic", {"text": "HEJO_CRON_MISSING_basic"}, "seen=no"))
        inside = {"role": "user", "content": "앞 내용 HEJO_CRON_DONE_basic\n답 [[cron-ask:basic]]"}
        before = {"role": "assistant", "content": "HEJO_CRON_DONE_basic"}
        for messages in ((inside,), (before, ask)):
            self.assertEqual(self.plan(*messages), ("cron_ask_basic", {"text": "HEJO_CRON_SEEN_basic"}, "seen=yes"))
        self.assertEqual(self.plan({"role": "assistant", "content": "HEJO_CRON_DONE_other"}, ask)[2], "seen=no")


class IsolationTests(unittest.TestCase):
    def test_only_the_tool_made_folder_is_accepted(self):
        with tempfile.TemporaryDirectory(prefix="hejo-") as base:
            root = Path(base) / "hcc.aB3xY9"
            home, src = root / "h/.hermes", root / "hermes"
            home.mkdir(parents=True)
            src.mkdir()
            with patch.dict(os.environ, {"HERMES_HOME": str(home)}):
                self.assertTrue(schedule.isolated(home, src))
                self.assertTrue(schedule.isolated(home))
                self.assertFalse(schedule.isolated(home, root / "other"))
                other = Path(base) / "home/h/.hermes"
                other.mkdir(parents=True)
                self.assertFalse(schedule.isolated(other))
            with patch.dict(os.environ, {"HERMES_HOME": str(other)}):
                self.assertFalse(schedule.isolated(other))


class ArgumentTests(unittest.TestCase):
    def run_check(self, *args):
        # 거절은 임시 폴더를 만들기 전이어야 한다. 그 뒤의 복제·설치·Hermes 실행도 막는다.
        script = 'mktemp() { echo unexpected-mktemp >&2; return 1; }; export -f mktemp; exec bash "$0" "$@"'
        return subprocess.run(["bash", "-c", script, str(HERE / "check-compat.sh"), *args], capture_output=True, text=True,
                              timeout=30, env={**os.environ, "HERMES_HOME": "/nonexistent"})

    def test_conflicts_are_usage_errors(self):
        ref = ("--hermes-ref", "v1.0.6")
        for extra in (("--follow-up",), ("--skills",), ("--static-only",), ("--log-dir", "x"), ("--plugin-src", str(HERE.parents[1]))):
            with self.subTest(extra):
                done = self.run_check(*ref, "--schedule", *extra)
                self.assertEqual((done.returncode, "unexpected-mktemp" in done.stderr), (2, False), done.stderr)
        self.assertEqual(self.run_check("--schedule").returncode, 2)
        # 올바른 조합은 인자 검사를 지나 임시 폴더 만들기에서 멈춘다
        self.assertIn("unexpected-mktemp", self.run_check(*ref, "--schedule", "--report", "x").stderr)


if __name__ == "__main__":
    unittest.main()
