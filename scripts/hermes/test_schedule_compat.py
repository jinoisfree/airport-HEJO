"""실제 Hermes 없이 예약 검사의 판정·가짜 모델 각본·격리 확인·인자 거절만 시험한다."""
import copy
import os
import sqlite3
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

    def test_near_job_also_uses_the_new_runner(self):
        old = [said("[HEJO 매일 실행 0123456789] 일 A"), said("A", "agent", "d1")]
        good = dict(messages=[result("A")], job_id=JOB, runs=1, asked=1, due=DUE, next_run_at=DUE + timedelta(days=1), mark="A")
        self.assertEqual(schedule.judge_daily(**good), "")
        for name, change in {
            "옛 실행기만 돎": {"messages": old, "runs": 0},
            "두 실행기가 함께 돎": {"messages": [*old, result("A")]},
            "결과 없이 Hermes도 돎": {"messages": []},
            "아무도 안 돎": {"messages": [], "runs": 0, "asked": 0},
            "옛 실행 두 번": {"messages": old * 2, "runs": 0},
            "오늘 또 돎": {"next_run_at": DUE},
        }.items():
            with self.subTest(name):
                self.assertTrue(schedule.judge_daily(**{**good, **change}))

    def test_signal_checks_content_counts_time_and_delivery_independently(self):
        messages = [said(schedule.SIGNAL_PROMPT), said(schedule.SIGNAL_ANSWER, "agent", "d1")]
        job = {"name": "금융 예약", "prompt": "", "script": "hejo-signal.py", "no_agent": True, "enabled": True,
               "deliver": "local", "catch_up": True, "next_run_at": DUE.isoformat()}
        good = dict(before=job, after={**job, "last_run_at": DUE.isoformat()}, due=DUE, messages=messages,
                    model_calls=0, delivery_calls=1, deliveries=1, evidence=[{"name": "금융 예약"}])
        self.assertEqual(schedule.judge_signal(**good), "")
        for name, change in {
            "시각 그대로": {"before": good["after"]},
            "정시 전": {"after": {**job, "last_run_at": (DUE - timedelta(seconds=61)).isoformat()}},
            "아직 실행 전": {"after": job},
            "명령에 할 일": {"before": {**job, "prompt": "숨은 내용"}},
            "멈춰 있음": {"before": {**job, "enabled": False}},
            "완료 시각 역행": {"before": {**job, "last_run_at": (DUE + timedelta(seconds=1)).isoformat()}},
            "따라잡기 꺼짐": {"before": {**job, "catch_up": False}},
            "모델 켬": {"before": {**job, "no_agent": False}},
            "실행 중 모델 호출": {"model_calls": 1},
            "답 중복": {"messages": [*messages, messages[-1]]},
            "요청 중복": {"messages": [messages[0], *messages]},
            "다른 대화": {"messages": []},
            "복사한 결과": {"messages": [messages[0], result(schedule.SIGNAL_ANSWER)]},
            "전달 중복": {"deliveries": 2},
            "답 요청 안 함": {"delivery_calls": 0},
            "노출": {"evidence": [{"error": [schedule.SIGNAL_NAME, schedule.SIGNAL_ANSWER]}]},
        }.items():
            with self.subTest(name):
                reason = schedule.judge_signal(**{**good, **change})
                self.assertTrue(reason)
                self.assertNotIn(schedule.SIGNAL_NAME, reason)
                self.assertNotIn(schedule.SIGNAL_ANSWER, reason)

    def test_resume_compares_full_schedule_and_counts(self):
        before = {"id": JOB, "schedule": {"expr": "4 12 * * *"}, "grace_minutes": 95, "catch_up": True,
                  "timezone": "Asia/Seoul", "repeat": {"times": 3, "completed": 1}, "enabled": False,
                  "next_run_at": DUE.isoformat()}
        tomorrow = DUE + timedelta(days=1)
        after = {**before, "enabled": True, "next_run_at": tomorrow.isoformat()}
        good = dict(before=before, after=after, expected=tomorrow, reported=tomorrow, runs=0, asked=0)
        self.assertEqual(schedule.judge_resume(**good), "")
        for change in ({"schedule": {"expr": "5 12 * * *"}}, {"grace_minutes": None}, {"catch_up": False},
                       {"repeat": {"times": 3, "completed": 0}}, {"enabled": False}, {"next_run_at": DUE.isoformat()}):
            with self.subTest(change):
                self.assertTrue(schedule.judge_resume(**{**good, "after": {**after, **change}}))
        for change in ({"reported": DUE}, {"runs": 1}, {"asked": 1}):
            self.assertTrue(schedule.judge_resume(**{**good, **change}))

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

    def test_late_weekly_requires_only_one_notice(self):
        notice = said("예약 시각이 지나 이번 차례를 실행하지 못했어요.", author="agent")
        job = {"catch_up": True, "last_run_at": DUE.isoformat(), "next_run_at": (DUE + timedelta(days=7)).isoformat()}
        good = dict(due=DUE, job=job, messages=[notice], deliveries=0, model_calls=0)
        self.assertEqual(schedule.judge_weekly(**good), "")
        for change in ({"job": {**job, "last_run_at": None}}, {"job": {**job, "catch_up": None}},
                       {"job": {**job, "next_run_at": DUE.isoformat()}}, {"messages": [notice] * 2}, {"messages": []},
                       {"deliveries": 1}, {"model_calls": 1}, {"messages": [notice, said(schedule.SIGNAL_PROMPT)]},
                       {"messages": [said(notice["text"])]}, {"messages": [result(notice["text"])]},
                       {"messages": [{**notice, "text": notice["text"] + schedule.SIGNAL_ANSWER}]}):
            with self.subTest(change):
                self.assertTrue(schedule.judge_weekly(**{**good, **change}))

    def test_copy_keeps_optional_cli_settings(self):
        settings = {"skills": ["first", "second"], "model": "hejo-fake-alt", "provider": "hejo-alt",
                    "reasoning_effort": "high", "context_from": ["self"], "repeat": {"times": 4, "completed": 0},
                    "catch_up": False, "enabled": False}
        self.assertEqual(schedule.judge_options(settings, ["first", "second"]), "")
        for field in settings:
            with self.subTest(field):
                self.assertIn(field, schedule.judge_options({**settings, field: None}, ["first", "second"]))
        self.assertTrue(schedule.judge_options(settings, ["second"]))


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
    def test_signal_logs_and_cron_output_are_checked_without_reading_sessions(self):
        base = Path(tempfile.mkdtemp(prefix="hejo-"))
        home = base / "hcc.aB3xY9/h/.hermes"
        output = home / "profiles" / schedule.EMPLOYEE / "cron/output/job/result.md"
        output.parent.mkdir(parents=True)
        (home / "session.db").write_text(schedule.SIGNAL_PROMPT)
        (home.parent.parent / "gateway.log").write_text("normal")
        with patch.dict(os.environ, {"HERMES_HOME": str(home)}):
            self.assertEqual(schedule.signal_log_leaks(home), 0)
            output.write_text(schedule.SIGNAL_NAME)
            (home / "hejo.log").write_text(schedule.SIGNAL_PROMPT)
            (home.parent.parent / "gateway.log").write_text(schedule.SIGNAL_ANSWER)
            self.assertEqual(schedule.signal_log_leaks(home), 3)
            (home / "unsafe.log").symlink_to(base / "outside.log")
            (base / "outside.log").write_text("not a fixture")
            with self.assertRaises(schedule.ProbeFailure):
                schedule.signal_log_leaks(home)

    def test_stage_script_only_in_fresh_isolated_employee_directory(self):
        base = Path(tempfile.mkdtemp(prefix="hejo-"))
        home = base / "hcc.aB3xY9/h/.hermes"
        source = home / "plugins/hejo_app/hejo_app/schedules/hejo-signal.py"
        source.parent.mkdir(parents=True)
        source.write_bytes(b"pass\n")
        employee = home / "profiles" / schedule.EMPLOYEE
        employee.mkdir(parents=True)
        with patch.dict(os.environ, {"HERMES_HOME": str(base)}), self.assertRaises(schedule.ProbeFailure):
            schedule.stage_script(home)
        with patch.dict(os.environ, {"HERMES_HOME": str(home)}):
            schedule.stage_script(home)
            dest = employee / "scripts" / source.name
            self.assertEqual(dest.read_bytes(), source.read_bytes())
            self.assertFalse(dest.stat().st_mode & 0o022)
            source.write_bytes(b"different")
            with self.assertRaises(schedule.ProbeFailure):
                schedule.stage_script(home)
            self.assertEqual(dest.read_bytes(), b"pass\n")
            with patch.object(schedule, "EMPLOYEE", "other"):
                (home / "profiles/other").symlink_to(base)
                with self.assertRaises(schedule.ProbeFailure):
                    schedule.stage_script(home)
                self.assertFalse((base / "scripts").exists())

    def test_legacy_seed_is_a_pre_upgrade_database_only(self):
        base = Path(tempfile.mkdtemp(prefix="hejo-"))
        home = base / "hcc.aB3xY9/h/.hermes"
        db = home / "hejo_app/hejo.db"
        db.parent.mkdir(parents=True)
        with patch.dict(os.environ, {"HERMES_HOME": str(home)}):
            rows = [(JOB, "old-topic", "old-prompt", DUE.isoformat())]
            with self.assertRaises(schedule.ProbeFailure):
                schedule.seed_legacy(home, rows)
            self.assertFalse(db.exists())
            with sqlite3.connect(db) as conn:
                conn.executescript("CREATE TABLE topics(id TEXT PRIMARY KEY); INSERT INTO topics VALUES('old-topic');"
                                   "CREATE TABLE artifacts(id TEXT PRIMARY KEY);")
            conn.close()
            schedule.seed_legacy(home, rows)
            with self.assertRaises(sqlite3.IntegrityError):
                schedule.seed_legacy(home, rows)
            with sqlite3.connect(db) as conn:
                self.assertEqual(conn.execute("SELECT id, topic_id, prompt, due FROM daily_jobs").fetchall(), rows)
            conn.close()
            with patch.dict(os.environ, {"HERMES_HOME": str(base)}), self.assertRaises(schedule.ProbeFailure):
                schedule.seed_legacy(home, rows)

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
