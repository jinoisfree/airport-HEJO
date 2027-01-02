"""File tests using synthetic HEJO data and a persistence reader double."""

from contextlib import closing, contextmanager
import json
import os
from pathlib import Path
import sqlite3
import stat
import subprocess
import sys
import tempfile
import time
import types
import unittest
from unittest.mock import patch

import sources
from usage import DUPLICATE, MISSING, OK, PARTIAL, RESET, UNMEASURED, UNSUPPORTED, digest


class SyntheticAnalytics:
    def __init__(self, db):
        self.db = db

    def insight_model_usage(self, *, started_since):
        return self.db.execute(
            "SELECT session_id, model, billing_provider, api_call_count, input_tokens, output_tokens, "
            "cache_read_tokens, cache_write_tokens FROM usage JOIN sessions ON sessions.id = usage.session_id "
            "WHERE started_at >= ?", (started_since,)
        )

    def insight_sessions(self, *, started_since, source=None):
        return self.db.execute(
            "SELECT s.id, source, started_at, CASE WHEN c.session_id IS NULL THEN 0 ELSE c.calls END AS api_call_count, "
            "CASE WHEN c.session_id IS NULL THEN 0 ELSE c.inputs END AS input_tokens, "
            "CASE WHEN c.session_id IS NULL THEN 0 ELSE c.outputs END AS output_tokens "
            "FROM sessions s LEFT JOIN session_totals c ON s.id = c.session_id "
            "WHERE started_at >= ? AND (? IS NULL OR source = ? OR (source = 'local' AND created_source = ?))",
            (started_since, source, source, source)
        )

    def call_usage_by_route(self, *, started_after):
        return self.db.execute(
            "SELECT model, billing_provider, SUM(api_call_count) AS api_calls, SUM(input_tokens) AS input_tokens, "
            "SUM(output_tokens) AS output_tokens, SUM(cache_read_tokens) AS cache_read_tokens "
            "FROM usage JOIN sessions ON sessions.id = usage.session_id "
            "WHERE started_at > ? AND task = '' GROUP BY model, billing_provider", (started_after,)
        )

    def auxiliary_usage_by_model_task(self, *, started_after):
        return self.db.execute(
            "SELECT task, model, billing_provider, SUM(api_call_count) AS api_calls, SUM(input_tokens) AS input_tokens, "
            "SUM(output_tokens) AS output_tokens, SUM(cache_read_tokens) AS cache_read_tokens "
            "FROM usage JOIN sessions ON sessions.id = usage.session_id "
            "WHERE started_at > ? AND task <> '' GROUP BY task, model, billing_provider", (started_after,)
        )


@contextmanager
def synthetic_reader(path, *, record_init_error):
    if record_init_error is not False or path.parent != Path(os.environ["HERMES_HOME"]):
        raise ValueError("synthetic reader expected a store in the fixture home")
    with closing(sqlite3.connect(path.as_uri() + "?mode=ro", uri=True)) as db:
        db.row_factory = lambda cursor, row: dict(zip((column[0] for column in cursor.description), row))
        yield types.SimpleNamespace(usage_analytics=SyntheticAnalytics(db))


def run_synthetic_cli():
    from meter import main
    return main(fixture_root=Path(os.environ["HERMES_HOME"]), fixture_reader=synthetic_reader)


def write_db(path, sql, values=()):
    with closing(sqlite3.connect(path)) as db, db:
        if values:
            db.execute(sql, values)
        else:
            db.executescript(sql)


class MeterFileTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix="meter-")
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name).resolve()
        self.hermes = self.root / "state.db"
        self.hejo = self.root / "hejo.db"
        self.env = {**os.environ, "HERMES_HOME": str(self.root), "PYTHONPATH": str(Path(__file__).resolve().parent)}
        write_db(self.hermes, """
            CREATE TABLE sessions (id TEXT PRIMARY KEY, source TEXT, started_at REAL, created_source TEXT);
            CREATE TABLE session_totals (session_id TEXT PRIMARY KEY, calls INT, inputs INT, outputs INT);
            CREATE TABLE usage (session_id TEXT, task TEXT, model TEXT, billing_provider TEXT, api_call_count INT,
                                input_tokens INT, output_tokens INT, cache_read_tokens INT, cache_write_tokens INT);
            INSERT INTO sessions VALUES ('synthetic user session', 'local', 1, NULL),
                                        ('synthetic maintenance session', 'local', 1, NULL);
            INSERT INTO session_totals VALUES ('synthetic user session', 1, 10, 2);
            INSERT INTO usage VALUES ('synthetic user session', '', 'model', 'provider', 1, 10, 2, 0, 0);
        """)
        write_db(self.hejo, """
            CREATE TABLE topic_sessions (id TEXT PRIMARY KEY, hermes_session_id TEXT);
            CREATE TABLE messages (id TEXT PRIMARY KEY, written_by TEXT, text TEXT);
            CREATE TABLE deliveries (id TEXT PRIMARY KEY, message_id TEXT, topic_session TEXT, state TEXT,
                                     finished_at TEXT, head_relay TEXT, head_wake TEXT, follow_up_of TEXT);
            INSERT INTO topic_sessions VALUES ('topic', 'synthetic user session');
            INSERT INTO messages VALUES ('turn', 'user', 'synthetic private body');
            INSERT INTO deliveries VALUES ('ordinary', 'turn', 'topic', 'running', NULL, NULL, NULL, NULL);
        """)
        self.labels = self.json_file("labels.json", [{"session": digest("synthetic maintenance session"),
                                                      "channel": "maintenance"}])

    def invoke(self, *args, snapshot=False):
        command = [sys.executable, "-B"]
        if snapshot:
            command += ["-c", "from test_meter_files import run_synthetic_cli; raise SystemExit(run_synthetic_cli())"]
        else:
            command += [str(Path(__file__).with_name("meter.py").resolve())]
        return subprocess.run([*command, *map(str, args)], env=self.env, cwd=self.root,
                              capture_output=True, text=True, check=False)

    def cli(self, *args, expected=0, snapshot=False):
        finished = self.invoke(*args, snapshot=snapshot)
        self.assertEqual(finished.returncode, expected, finished.stderr)
        return json.loads(finished.stdout) if finished.stdout else None

    def capture(self, name, gate=None, expected=0, *, handoffs=None):
        target = self.root / name
        args = ["snapshot", "--hermes", self.hermes, "--hejo", self.hejo, "--labels", self.labels, "--output", target]
        if gate is not None:
            args += ["--gate", self.json_file(name + "-gate", gate)]
        if handoffs is not None:
            args += ["--handoffs", self.json_file(name + "-handoffs", handoffs)]
        self.cli(*args, expected=expected, snapshot=True)
        return target

    def json_file(self, name, value):
        target = self.root / name
        target.write_text(json.dumps(value), encoding="utf-8")
        return target

    def test_hejo_snapshot_reads_without_writes_and_creates_exclusive_private_file(self):
        old_source = self.hejo.read_bytes()
        old_usage = self.hermes.read_bytes()
        collect = sources.collect_hejo

        def assert_read_only(db):
            self.assertEqual(db.execute("PRAGMA query_only").fetchone()[0], 1)
            with self.assertRaisesRegex(sqlite3.OperationalError, "readonly"):
                db.execute("CREATE TABLE must_not_exist (id TEXT)")
            return collect(db)

        with patch.object(sources, "collect_hejo", assert_read_only):
            _, data = sources.read_hejo(self.hejo)
            self.assertEqual(data["deliveries"], [])
        capture = self.capture("capture.json")
        original = capture.read_bytes()
        self.assertEqual(stat.S_IMODE(capture.stat().st_mode), 0o600)
        self.assertEqual(old_source, self.hejo.read_bytes())
        self.assertEqual(old_usage, self.hermes.read_bytes())
        self.capture("capture.json", expected=1)
        self.assertEqual(capture.read_bytes(), original)
        for private in (b"synthetic user session", b"synthetic maintenance session", b"synthetic private body"):
            self.assertNotIn(private, original)

    def test_snapshot_requires_isolation_and_rejects_path_escape(self):
        safe_output = self.root / "snapshot.json"
        self.cli("snapshot", "--hermes", self.hermes, "--output", safe_output, expected=1)
        with tempfile.TemporaryDirectory(prefix="meter-outside-") as outside:
            outside_output = Path(outside) / "snapshot.json"
            alias = self.root / "outside.json"
            alias.symlink_to(outside_output)
            self.cli("snapshot", "--hermes", self.hermes, "--output", alias, expected=1, snapshot=True)
            self.assertFalse(outside_output.exists())
        self.assertFalse(safe_output.exists())

    def test_separate_processes_measure_activity_and_preserve_cache_coverage(self):
        def gate(emitted, acknowledged, unknown):
            return {"schema": 1, "generation": "synthetic gate", "counters": {"token_increase": {
                "emitted": emitted, "acknowledged": acknowledged, "confirmed_failed": 0,
                "unknown": unknown, "duplicates": 0,
            }}}

        first = self.capture("before.json", gate(1, 0, 1), handoffs=[])
        write_db(self.hermes, "INSERT INTO sessions VALUES (?, ?, ?, ?)",
                 ("cron_abcd_20270101_120000", "cron", time.time(), None))
        write_db(self.hermes, """
            UPDATE usage SET api_call_count=4, input_tokens=40, output_tokens=6, cache_read_tokens=8;
            UPDATE session_totals SET calls=4, inputs=40, outputs=6 WHERE session_id='synthetic user session';
            INSERT INTO session_totals VALUES ('cron_abcd_20270101_120000', 1, 12, 2);
            INSERT INTO usage VALUES ('cron_abcd_20270101_120000', '', 'model', 'provider', 1, 12, 2, 0, 0);
            INSERT INTO usage VALUES ('synthetic maintenance session', 'title_generation',
                                      'read-only', 'provider', 1, 6, 1, 0, 0);
        """)
        write_db(self.hejo, """
            UPDATE deliveries SET state='done', finished_at='2027-01-01T12:00:01Z' WHERE id='ordinary';
            INSERT INTO topic_sessions VALUES ('report-topic', NULL);
            INSERT INTO deliveries VALUES ('report', 'turn', 'report-topic', 'done', '2027-01-01T12:00:04Z',
                                           'delegation', NULL, NULL);
        """)
        last = self.capture("after.json", gate(2, 1, 0), handoffs=[{
            "id": "synthetic delegation", "state": "reported", "stopped": False,
            "finished_at": "2027-01-01T12:00:01Z", "reported_at": "2027-01-01T12:00:04Z",
        }])
        before, after = [json.loads(path.read_bytes()) for path in (first, last)]
        self.assertEqual(before["hermes"]["generation"], after["hermes"]["generation"])
        self.assertEqual(after["hejo"]["handoffs"][0]["id"], digest("synthetic delegation"))
        evidence = self.json_file("evidence.json", {
            "schema": 1, "start": before["captured_at"], "end": after["captured_at"], "routes": [
                {"provider": "provider", "model": "model", "calls": 4, "cache_read_present": 3, "cache_write_present": 3},
                {"provider": "provider", "model": "read-only", "calls": 1,
                 "cache_read_present": 1, "cache_write_present": 0},
            ],
        })
        result = self.cli("diff", first, last, "--cache-evidence", evidence)
        usage = result["usage"]
        self.assertEqual(usage["total"]["calls"], {"state": OK, "value": 5})
        self.assertEqual(usage["total"]["input_tokens"]["value"], 48)
        self.assertEqual(usage["total"]["output_tokens"]["value"], 7)
        routes = {row["model"]: row["metrics"] for row in usage["routes"]}
        self.assertEqual(routes["model"]["cache_read_tokens"]["state"], PARTIAL)
        self.assertEqual(routes["model"]["cache_write_tokens"]["state"], UNMEASURED)
        self.assertEqual(routes["read-only"]["cache_read_tokens"], {"state": OK, "value": 0})
        self.assertEqual(routes["read-only"]["cache_write_tokens"]["state"], UNMEASURED)
        self.assertEqual(usage["channels"]["user"]["calls"]["value"], 3)
        self.assertEqual(usage["channels"]["scheduled"]["calls"]["value"], 1)
        self.assertEqual(usage["channels"]["maintenance"]["calls"]["value"], 1)
        self.assertEqual(usage["scheduled_runs"]["value"], 1)
        self.assertEqual(usage["reconciliation"], [])
        self.assertIn("aux:title_generation", [row["task"] for row in usage["tasks"]])
        self.assertEqual(result["user_deliveries"]["value"], {"done": 1, "failed": 0})
        handoffs = result["handoffs"]["value"]
        self.assertEqual(handoffs["states"]["reported"], 1)
        self.assertEqual(handoffs["report_delay_seconds"]["value"], [3])
        alerts = result["alerts"]["value"]["token_increase"]
        self.assertEqual(alerts["emitted"]["value"], 1)
        self.assertEqual(alerts["acknowledged"]["value"], 1)
        self.assertEqual(alerts["unknown"]["value"], -1)

    def test_handoffs_require_a_separate_observation_and_reject_duplicate_rows(self):
        first = self.capture("before.json")
        last = self.capture("after.json", handoffs=[])
        self.assertEqual(self.cli("diff", first, last)["handoffs"]["state"], UNSUPPORTED)
        record = {"id": "same-observation", "state": "sent", "stopped": False}
        self.capture("duplicates.json", expected=1, handoffs=[record, record])
        self.assertFalse((self.root / "duplicates.json").exists())

    def test_file_and_row_replacements_are_distinguished(self):
        first = self.capture("before.json")
        copy = self.json_file("copy.json", json.loads(first.read_bytes()))
        self.assertEqual(self.cli("diff", first, copy)["usage"]["source"]["state"], DUPLICATE)
        write_db(self.hermes, "UPDATE sessions SET started_at = 2; UPDATE usage SET api_call_count = 9, input_tokens = 99;")
        later = self.capture("new-session.json")
        self.assertEqual(self.cli("diff", first, later)["usage"]["total"]["calls"]["state"], RESET)

        self.hermes.rename(self.root / "previous-generated.db")
        write_db(self.hermes, """
            CREATE TABLE sessions (id TEXT, source TEXT, started_at REAL, created_source TEXT);
            CREATE TABLE session_totals (session_id TEXT PRIMARY KEY, calls INT, inputs INT, outputs INT);
            CREATE TABLE usage (session_id TEXT, task TEXT, model TEXT, billing_provider TEXT, api_call_count INT,
                                input_tokens INT, output_tokens INT, cache_read_tokens INT, cache_write_tokens INT);
            INSERT INTO sessions VALUES ('synthetic user session', 'local', 2, NULL);
            INSERT INTO usage VALUES ('synthetic user session', '', 'model', 'provider', 10, 110, 2, 0, 0);
        """)
        replaced = self.capture("new-db.json")
        self.assertEqual(self.cli("diff", later, replaced)["usage"]["source"]["state"], RESET)
        write_db(self.hermes, "DELETE FROM usage WHERE session_id = 'synthetic user session';")
        missing = self.capture("missing.json")
        self.assertEqual(self.cli("diff", replaced, missing)["usage"]["total"]["calls"]["state"], MISSING)

    def test_report_emits_gate_states_for_same_job_history(self):
        diffs = []
        first = self.capture("s0.json")
        for index, increment in enumerate((10, 12, 13, 10), 1):
            write_db(self.hermes, "UPDATE usage SET api_call_count=api_call_count+1, input_tokens=input_tokens+?",
                     (increment,))
            write_db(self.hermes, "UPDATE session_totals SET calls=calls+1, inputs=inputs+?", (increment,))
            if index == 4:
                write_db(self.hermes, """
                    INSERT INTO usage VALUES ('synthetic user session', 'title_generation',
                                             'model', 'provider', 1, 25, 0, 0, 0);
                """)
            last = self.capture(f"s{index}.json")
            comparison = self.cli("diff", first, last, "--job-id", "synthetic job")
            diffs.append(self.json_file(f"result-{index}.json", comparison))
            first = last
        policy = ("--factor", 2, "--minimum-increase", 10, "--min-samples", 2, "--gate-input")
        normal = self.cli("report", diffs[0], diffs[2], "--history", diffs[0], "--history", diffs[1], *policy)
        sparse = self.cli("report", diffs[0], diffs[3], "--history", diffs[0], *policy)
        alert = self.cli("report", diffs[0], diffs[3], "--history", diffs[0], "--history", diffs[1], *policy)
        self.assertEqual(normal["items"][0]["state"], "normal")
        self.assertEqual(sparse["items"][0]["state"], "insufficient_baseline")
        self.assertEqual(alert["items"][0]["state"], "increase")
        self.assertEqual(alert["items"][0]["value"], 35)
        self.assertEqual(normal["items"][0]["key"], alert["items"][0]["key"])

    def test_session_totals_detect_increments_missing_from_model_usage(self):
        first = self.capture("start.json")
        write_db(self.hermes, "UPDATE session_totals SET calls=3, inputs=40, outputs=6;")
        missing = self.capture("gap.json")
        result = self.cli("diff", first, missing, "--job-id", "synthetic job")
        for field in ("calls", "input_tokens", "output_tokens"):
            self.assertEqual(result["usage"]["total"][field]["state"], MISSING)
            self.assertIsNone(result["usage"]["total"][field]["value"])
        self.assertEqual(result["usage"]["total"]["cache_read_tokens"]["state"], MISSING)
        quiet = self.capture("quiet.json")
        self.assertEqual(self.cli("diff", missing, quiet)["usage"]["total"]["input_tokens"]["value"], 0)
        comparison = self.json_file("gap-diff.json", result)
        gate = self.cli("report", comparison, comparison, "--factor", 2, "--minimum-increase", 10,
                        "--min-samples", 2, "--gate-input")
        self.assertEqual(gate["items"], [])
        self.assertEqual(gate["errors"][0]["reason"], "missing_item")

        write_db(self.hermes, """
            INSERT INTO sessions VALUES ('desktop session', 'local', 1, 'desktop');
            INSERT INTO session_totals VALUES ('desktop session', 0, 0, 0);
        """)
        before = self.capture("before-session-only.json")
        write_db(self.hermes, "UPDATE session_totals SET inputs=37, outputs=8 WHERE session_id='desktop session';")
        after = self.capture("after-session-only.json")
        totals = self.cli("diff", before, after)["usage"]["total"]
        self.assertEqual(totals["input_tokens"]["state"], MISSING)
        self.assertEqual(totals["output_tokens"]["state"], MISSING)

    def test_unexplained_model_only_growth_and_session_only_decrease_are_unavailable(self):
        before = self.capture("before.json")
        write_db(self.hermes, "UPDATE usage SET api_call_count=2, input_tokens=60, output_tokens=6;")
        increased = self.capture("model-only.json")
        unattributed = self.cli("diff", before, increased, "--job-id", "synthetic job")
        for field in ("calls", "input_tokens", "output_tokens"):
            self.assertEqual(unattributed["usage"]["total"][field]["state"], MISSING)
            self.assertIsNone(unattributed["usage"]["total"][field]["value"])
        diff_path = self.json_file("model-only-diff.json", unattributed)
        gate = self.cli("report", diff_path, diff_path, "--factor", 2, "--minimum-increase", 10,
                        "--min-samples", 2, "--gate-input")
        self.assertEqual(gate["items"], [])
        self.assertEqual(gate["errors"][0]["reason"], "missing_item")
        write_db(self.hermes, "UPDATE session_totals SET calls=0, inputs=0, outputs=0;")
        decreased = self.capture("reduced-summary.json")
        self.assertEqual(self.cli("diff", increased, decreased)["usage"]["total"]["calls"]["state"], MISSING)

    def test_auxiliary_usage_does_not_hide_missing_main_usage(self):
        before = self.capture("start.json")
        write_db(self.hermes, "UPDATE session_totals SET calls=2, inputs=40;")
        main_summary_only = self.capture("main-summary.json")
        write_db(self.hermes, """
            INSERT INTO usage VALUES ('synthetic user session', 'title_generation',
                                      'model', 'provider', 1, 40, 0, 0, 0);
        """)
        auxiliary = self.capture("auxiliary.json")
        aux_alone = self.cli("diff", main_summary_only, auxiliary)["usage"]["total"]
        self.assertEqual(aux_alone["input_tokens"], {"state": OK, "value": 40})
        gap = self.cli("diff", before, auxiliary)["usage"]["total"]
        self.assertEqual(gap["input_tokens"]["state"], MISSING)
        self.assertIsNone(gap["input_tokens"]["value"])
        write_db(self.hermes, "UPDATE usage SET api_call_count=2, input_tokens=40 WHERE task='';")
        complete = self.capture("complete.json")
        total = self.cli("diff", before, complete)["usage"]["total"]
        self.assertEqual(total["input_tokens"], {"state": OK, "value": 70})

    def test_auxiliary_growth_cannot_be_shared_between_routes(self):
        before = self.capture("start.json")
        write_db(self.hermes, """
            INSERT INTO sessions VALUES ('aux-one', 'cli', 2, NULL), ('main-one', 'cli', 2, NULL);
            INSERT INTO usage VALUES ('aux-one', 'title_generation', 'model-a', 'provider', 1, 40, 0, 0, 0),
                                     ('main-one', '', 'model-a', 'provider', 1, 40, 0, 0, 0);
        """)
        first = self.capture("route-a.json")
        self.assertEqual(self.cli("diff", before, first)["usage"]["total"]["calls"]["state"], MISSING)
        write_db(self.hermes, """
            INSERT INTO sessions VALUES ('aux-two', 'cli', 2, NULL);
            INSERT INTO session_totals VALUES ('aux-two', 1, 40, 0);
            INSERT INTO usage VALUES ('aux-two', 'title_generation', 'model-b', 'provider', 1, 40, 0, 0, 0);
        """)
        second = self.capture("route-b.json")
        total = self.cli("diff", before, second)["usage"]["total"]
        self.assertEqual(total["calls"]["state"], MISSING)
        self.assertIsNone(total["calls"]["value"])
        write_db(self.hermes, """
            INSERT INTO session_totals VALUES ('main-one', 1, 40, 0);
            UPDATE session_totals SET calls=0, inputs=0 WHERE session_id='aux-two';
        """)
        corrected = self.capture("matched.json")
        self.assertEqual(self.cli("diff", before, corrected)["usage"]["total"]["calls"], {"state": OK, "value": 3})

    def test_multi_route_auxiliary_growth_reports_unattributable_sessions(self):
        before = self.capture("start.json")
        write_db(self.hermes, """
            UPDATE session_totals SET calls=2, inputs=40;
            UPDATE usage SET api_call_count=2, input_tokens=40;
            INSERT INTO usage VALUES ('synthetic user session', 'title_generation',
                                      'second-model', 'provider', 1, 40, 0, 0, 0);
        """)
        after = self.capture("mixed-routes.json")
        result = self.cli("diff", before, after)["usage"]
        self.assertEqual(result["auxiliary_reconciliation"], {"state": MISSING, "ambiguous_sessions": 1})
        self.assertEqual(result["total"]["input_tokens"]["state"], MISSING)
        self.assertIsNone(result["total"]["input_tokens"]["value"])

    def test_session_lifecycle_is_detected_without_model_rows(self):
        write_db(self.hermes, "DELETE FROM usage;")
        before = self.capture("before.json")
        write_db(self.hermes, """
            UPDATE sessions SET started_at=2 WHERE id='synthetic user session';
            UPDATE session_totals SET calls=9, inputs=90, outputs=2;
        """)
        replaced = self.capture("reopened.json")
        reset = self.cli("diff", before, replaced)["usage"]["total"]
        self.assertEqual(reset["calls"]["state"], RESET)
        self.assertIsNone(reset["calls"]["value"])
        write_db(self.hermes, """
            DELETE FROM sessions WHERE id='synthetic user session'; DELETE FROM session_totals;
        """)
        deleted = self.capture("deleted.json")
        missing = self.cli("diff", replaced, deleted)["usage"]["total"]
        self.assertEqual(missing["input_tokens"]["state"], MISSING)
        self.assertIsNone(missing["input_tokens"]["value"])

    def test_changed_start_of_idle_session_is_a_reset(self):
        write_db(self.hermes, """
            INSERT INTO sessions VALUES ('idle', 'cli', 1, NULL);
            INSERT INTO session_totals VALUES ('idle', 0, 0, 0);
        """)
        before = self.capture("start.json")
        same = self.capture("same-session.json")
        self.assertEqual(self.cli("diff", before, same)["usage"]["total"]["calls"], {"state": OK, "value": 0})
        write_db(self.hermes, "UPDATE sessions SET started_at=2 WHERE id='idle';")
        after = self.capture("changed-start.json")
        result = self.cli("diff", before, after, "--job-id", "synthetic job")
        for metrics in (result["usage"]["total"], result["usage"]["channels"]["user"]):
            self.assertEqual(metrics["calls"]["state"], RESET)
            self.assertIsNone(metrics["calls"]["value"])
        result_path = self.json_file("reset.json", result)
        gate = self.cli("report", result_path, result_path, "--factor", 2, "--minimum-increase", 10,
                        "--min-samples", 2, "--gate-input")
        self.assertEqual(gate["items"], [])
        self.assertEqual(gate["errors"][0]["reason"], "missing_item")

    def test_null_session_counters_make_usage_and_job_growth_unavailable(self):
        before = self.capture("start.json")
        write_db(self.hermes, "UPDATE session_totals SET inputs=NULL;")
        null_input = self.capture("null.json")
        write_db(self.hermes, "UPDATE session_totals SET inputs=85;")
        restored = self.capture("restored.json")
        for earlier, later in ((before, null_input), (null_input, restored)):
            result = self.cli("diff", earlier, later, "--job-id", "synthetic job")
            self.assertEqual(result["usage"]["total"]["input_tokens"]["state"], MISSING)
            self.assertIsNone(result["usage"]["total"]["input_tokens"]["value"])
            report_input = self.json_file("incomplete.json", result)
            gate = self.cli("report", report_input, report_input, "--factor", 2, "--minimum-increase", 10,
                            "--min-samples", 2, "--gate-input")
            self.assertEqual(gate["items"], [])
            self.assertEqual(gate["errors"][0]["reason"], "missing_item")
        write_db(self.hermes, "UPDATE usage SET input_tokens=85;")
        matched = self.capture("matched.json")
        self.assertEqual(self.cli("diff", before, matched)["usage"]["total"]["input_tokens"],
                         {"state": OK, "value": 75})

    def test_null_baseline_without_model_rows_does_not_measure_zero(self):
        write_db(self.hermes, """
            INSERT INTO sessions VALUES ('nullable', 'cli', 2, NULL);
            INSERT INTO session_totals VALUES ('nullable', NULL, NULL, NULL);
        """)
        before = self.capture("start.json")
        write_db(self.hermes, "UPDATE session_totals SET calls=3, inputs=80, outputs=9 WHERE session_id='nullable';")
        after = self.capture("with-totals.json")
        result = self.cli("diff", before, after)["usage"]
        for field in ("calls", "input_tokens", "output_tokens"):
            self.assertEqual(result["total"][field]["state"], MISSING)
            self.assertIsNone(result["total"][field]["value"])

    def test_auxiliary_gap_does_not_override_a_confirmed_session_reset(self):
        write_db(self.hermes, """
            INSERT INTO usage VALUES ('synthetic user session', 'title_generation',
                                      'model', 'provider', 2, 40, 0, 0, 0);
        """)
        before = self.capture("start.json")
        write_db(self.hermes, """
            UPDATE sessions SET started_at=3 WHERE id='synthetic user session';
            UPDATE session_totals SET calls=10, inputs=100;
            UPDATE usage SET api_call_count=10, input_tokens=100 WHERE task='';
            UPDATE usage SET api_call_count=4, input_tokens=90 WHERE task='title_generation';
        """)
        after = self.capture("reset.json")
        usage = self.cli("diff", before, after)["usage"]
        for metrics in (usage["total"], usage["routes"][0]["metrics"], usage["channels"]["user"]):
            self.assertEqual(metrics["input_tokens"]["state"], RESET)
            self.assertIsNone(metrics["input_tokens"]["value"])

    def test_scoped_source_classifies_local_interactive_sessions(self):
        before = self.capture("before.json")
        write_db(self.hermes, """
            INSERT INTO sessions VALUES ('desktop session', 'local', 1, 'desktop');
            INSERT INTO session_totals VALUES ('desktop session', 1, 81, 0);
            INSERT INTO usage VALUES ('desktop session', '', 'model', 'provider', 1, 81, 0, 0, 0);
        """)
        after = self.capture("after.json")
        channels = self.cli("diff", before, after)["usage"]["channels"]
        self.assertEqual(channels["user"]["input_tokens"], {"state": OK, "value": 81})
        self.assertEqual(channels["unclassified"]["calls"], {"state": OK, "value": 0})

    def test_completed_deliveries_with_unknown_writer_are_not_counted_as_measured_zero(self):
        before = self.capture("before.json")
        write_db(self.hejo, """
            INSERT INTO messages VALUES ('unknown', NULL, 'synthetic private body');
            INSERT INTO deliveries VALUES ('unknown-delivery', 'unknown', 'topic', 'done',
                                           '2027-01-01T12:00:01Z', NULL, NULL, NULL);
        """)
        after = self.capture("after.json")
        delivery = self.cli("diff", before, after)["user_deliveries"]
        self.assertEqual(delivery["state"], PARTIAL)
        self.assertIsNone(delivery["value"])
        self.assertEqual(delivery["unknown_writer_count"], 1)
        write_db(self.hejo, """
            INSERT INTO deliveries VALUES ('unknown-failure', 'unknown', 'topic', 'failed',
                                           '2027-01-01T12:00:02Z', NULL, NULL, NULL);
            UPDATE deliveries SET state='done', finished_at='2027-01-01T12:00:02Z' WHERE id='ordinary';
        """)
        mixed = self.capture("mixed.json")
        delivery = self.cli("diff", before, mixed)["user_deliveries"]
        self.assertEqual(delivery["state"], PARTIAL)
        self.assertEqual(delivery["value"], {"done": 1, "failed": 0})
        self.assertEqual(delivery["unknown_writer_count"], 2)
        self.assertEqual(self.cli("diff", after, mixed)["user_deliveries"]["unknown_writer_count"], 1)

    def test_invalid_cli_arguments_do_not_echo_values(self):
        hidden_path_and_account = str(self.root / "user@example.com")
        session_marker = "synthetic private session argument"
        for args in (("report", "before", "after", "--factor", hidden_path_and_account),
                     ("diff", "before", "after", "--job-idd", session_marker)):
            result = self.invoke(*args)
            self.assertEqual(result.returncode, 2)
            self.assertIn("인자 형식 오류", result.stderr)
            for private in (str(self.root), "user@example.com", session_marker):
                self.assertNotIn(private, result.stderr + result.stdout)
