"""Host readiness and evidence tests. A real executor (FakeOps, temporary /work) produces the
responses; observer lines are built from observer.scan_files over the same directory, with the
kernel accounting record synthesised because the build host has no guest kernel."""
import contextlib
import copy
import importlib.util
import io
import json
import os
from pathlib import Path
import sys
import tempfile
import unittest

HERE = Path(__file__).resolve().parent


def load(name, path):
    spec = importlib.util.spec_from_file_location(name, str(path))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


ev = load("studio_test_evidence", HERE / "evidence.py")
ex = ev.guest
ob = load("studio_test_observer_c", HERE / "guest" / "observer.py")
tg = load("studio_test_guest_c", HERE / "test_guest.py")

READY = {"event": "ready", "executor": ex.VERSION,
         "identity": {"uid": 100, "gid": 100, "cap_eff": "00000000000000c0", "cap_bnd": "00000000000000c0",
                      "no_new_privs": "1", "securebits": ex.LOCKED_SECUREBITS, "cgroup": "0::/studio/control"}}
TEST = ("import unittest\nfrom mod import VALUE\nclass T(unittest.TestCase):\n"
        "    def test_value(self):\n        self.assertEqual(VALUE, 1)\n")


class Session:
    def __init__(self, work, plan, ops):
        self.work, self.plan, self.ops = work, plan, ops
        self.executor = ex.Executor(ops, work=work, python=sys.executable, run_timeout=20)
        self.records, self.exchanges, self.count = [], [], 0

    def observe(self, exits=(), agent=()):
        files, unreadable, special = ob.scan_files(self.work)
        self.records.append({"seq": len(self.records) + 1, "t": len(self.records) / 10, "observer": ob.VERSION,
                             "files": files, "unreadable": unreadable, "special": special, "agent": list(agent),
                             "accounts": {"control": 1, "agent": len(agent), "observer": 1, "other": 0},
                             "exits": list(exits), "ifaces": ["lo"], "root_ro": True, "dev_sessions": 0})

    def send(self, cmd, **fields):
        self.count += 1
        request = ev.make_request(self.plan, cmd, "q%d" % self.count, **fields)
        self.observe()
        start = len(self.records)
        response = self.executor.handle(request)
        exits = []
        if cmd == "run" and response.get("ok"):
            exits = [{"pid": response["pid"], "ppid": 1, "uid": 200, "gid": 200, "status": response["exit_code"],
                      "signal": None, "comm": "python3"}]
        self.observe(exits=exits)
        self.observe()
        self.exchanges.append({"request": request, "response": response, "from_seq": start,
                               "to_seq": len(self.records)})
        return response

    def document(self):
        return {"plan": self.plan, "ready": copy.deepcopy(READY), "exchanges": self.exchanges}


class EvidenceTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.temp = temp.name
        work = os.path.join(temp.name, "work")
        os.mkdir(work)
        self.addCleanup(tg.ExecutorBase.unlock, work)
        self.plan = {"executor": ex.VERSION, "observer": ob.VERSION,
                     "assignments": {"asg-impl": {"step": "implement", "files": ["mod.py", "test_mod.py"]},
                                     "asg-review": {"step": "result-review", "files": ["review.md"]}}}
        self.ops = tg.FakeOps()
        self.session = Session(work, self.plan, self.ops)
        s = self.session
        s.observe()
        self.assertTrue(s.send("configure", assignments=self.plan["assignments"])["ok"])
        self.assertTrue(s.send("write", assignment="asg-impl", step="implement", path="mod.py", content="VALUE = 1\n")["ok"])
        self.assertTrue(s.send("write", assignment="asg-impl", step="implement", path="test_mod.py", content=TEST)["ok"])
        self.run = s.send("run", assignment="asg-impl", step="implement", test="test_mod.py")
        self.assertTrue(self.run["ok"], self.run)
        self.assertTrue(s.send("export", assignment="asg-impl", step="implement")["ok"])

    def verify(self, document=None, records=None):
        return ev.verify_session(document or self.session.document(), records or self.session.records,
                                 python=sys.executable, work=self.session.work)

    def assertDiscard(self, reason, document=None, records=None):
        with self.assertRaises(ev.Discard) as caught:
            self.verify(document, records)
        self.assertEqual(str(caught.exception), reason)

    def exchange(self, document, cmd):
        return next(e for e in document["exchanges"] if e["request"]["cmd"] == cmd)

    def run_window(self, records):
        exchange = self.exchange(self.session.document(), "run")
        return [r for r in records if exchange["from_seq"] <= r["seq"] <= exchange["to_seq"]]

    def test_accepted_session(self):
        results = self.verify()
        run = next(r["result"] for r in results if r["cmd"] == "run")
        self.assertEqual(run["exit_code"], 0)
        export = next(r["result"] for r in results if r["cmd"] == "export")
        self.assertEqual(export, {"mod.py": "VALUE = 1\n", "test_mod.py": TEST})

    def test_observation_mismatch_discards(self):
        def change(mutate):
            records = copy.deepcopy(self.session.records)
            mutate(records)
            return records

        def exit_record(records):
            return next(e for r in self.run_window(records) for e in r["exits"])

        cases = {
            "observed_exit_code": lambda r: exit_record(r).update(status=3),
            "process_identity": lambda r: exit_record(r).update(uid=0),
            "observed_exit_missing": lambda r: [line["exits"].clear() for line in self.run_window(r)],
            "leftover_processes": lambda r: self.run_window(r)[-1]["agent"].append(
                {"pid": 99, "ppid": 1, "cgroup": "0::/studio/agent", "cmd": "sleep 30"}),
            "agent_outside_cgroup": lambda r: r[-1]["agent"].append({"pid": 99, "ppid": 1, "cgroup": "0::/", "cmd": "x"}),
            "observed_hashes": lambda r: self.run_window(r)[-1]["files"].update({"mod.py": "0" * 64}),
            "network_interface": lambda r: r[3].update(ifaces=["eth0", "lo"]),
            "root_writable": lambda r: r[3].update(root_ro=False),
            "guest_dev_session": lambda r: r[-1].update(dev_sessions=1),
            "observer_unreadable": lambda r: r[-1]["unreadable"].append({"path": "pkg", "errno": 13}),
            "special_file": lambda r: r[-1]["special"].append({"path": "x", "kind": "symlink"}),
            "unknown_account": lambda r: r[-1]["accounts"].update(other=1),
            "unassigned_file": lambda r: r[-1]["files"].update({"extra.py": "0" * 64}),
            "observer_gap": lambda r: r.pop(5),
            "observer_version": lambda r: r[-1].update(observer="1.0.0"),
            "accounting": lambda r: r[-1]["exits"].append({"error": "acct_format"}),
            "observer_format": lambda r: r[-1].pop("special"),
        }
        for reason, mutate in cases.items():
            with self.subTest(reason=reason):
                self.assertDiscard(reason, records=change(mutate))

    def test_response_mismatch_discards(self):
        def change(cmd, mutate):
            document = copy.deepcopy(self.session.document())
            mutate(self.exchange(document, cmd))
            return document

        cases = [
            ("input_hash", "run", lambda e: e["response"].update(input="0" * 64)),
            ("input_hash", "write", lambda e: e["request"].update(content="other")),
            ("response_id", "run", lambda e: e["response"].update(id="q99")),
            ("output_hash", "run", lambda e: e["response"].update(output="forged OK")),
            ("run_command", "run", lambda e: e["response"]["argv"].append("--extra")),
            ("run_changed_files", "run", lambda e: e["response"]["outputs"].update({"mod.py": "0" * 64})),
            ("leftover_processes", "run", lambda e: e["response"].update(leftover=1)),
            ("run_limit", "run", lambda e: e["response"].update(timed_out=True)),
            ("observed_exit_code", "run", lambda e: e["response"].update(exit_code=1)),
            ("export_hash", "export", lambda e: e["response"]["files"]["mod.py"].update(content="VALUE = 2\n")),
            ("configure_response", "configure",
             lambda e: e["response"]["assignments"]["asg-impl"]["files"].update({"extra.py": ex.EMPTY_SHA256})),
            ("response_binding", "write", lambda e: e["response"].update(step="test")),
        ]
        for reason, cmd, mutate in cases:
            with self.subTest(reason=reason, cmd=cmd):
                self.assertDiscard(reason, document=change(cmd, mutate))

    def test_readiness_checks(self):
        document = self.session.document()
        for reason, key, value in (("controller_securebits", "securebits", 0),
                                   ("controller_caps", "cap_bnd", "000001ffffffffff"),
                                   ("controller_uid", "uid", 0),
                                   ("controller_cgroup", "cgroup", "0::/"),
                                   ("controller_no_new_privs", "no_new_privs", "0")):
            with self.subTest(reason=reason):
                changed = copy.deepcopy(document)
                changed["ready"]["identity"][key] = value
                self.assertDiscard(reason, document=changed)
        changed = copy.deepcopy(document)
        changed["ready"]["executor"] = "1.0.0"
        self.assertDiscard("executor_version", document=changed)
        changed = copy.deepcopy(document)
        changed["plan"]["assignments"]["asg-impl"]["files"].append("mod.py/x")
        self.assertDiscard("plan_assignments", document=changed)
        changed = copy.deepcopy(document)
        changed["exchanges"] = changed["exchanges"][1:]
        self.assertDiscard("not_prepared", document=changed)
        self.assertEqual(ev.plan_from_manifest({"executor": {"version": "2.0.0"}, "observer": {"version": "2.0.1"}},
                                               {})["observer"], "2.0.1")

    def test_refusals_are_recorded_not_accepted(self):
        self.ops.is_alive = False
        response = self.session.send("read", assignment="asg-review", step="result-review", path="review.md")
        self.assertEqual(response["reason"], "observer_lost")
        results = self.verify()
        self.assertEqual(results[-1], {"cmd": "read", "refused": "observer_lost"})

    def test_results_are_single_use(self):
        store_dir = os.path.join(self.temp, "results")
        os.mkdir(store_dir, 0o700)
        store = ev.Results(store_dir)
        run = next(r["result"] for r in self.verify() if r["cmd"] == "run")
        store.publish("q4", run)
        with self.assertRaises(FileExistsError):
            store.publish("q4", run)
        self.assertEqual(store.consume("q4")["exit_code"], 0)
        with self.assertRaises(ev.Discard):
            store.consume("q4")
        with self.assertRaises(ev.Discard):
            store.consume("../q4")
        os.chmod(store_dir, 0o755)
        with self.assertRaises(ev.Discard):
            ev.Results(store_dir)

    def test_command_line(self):
        session_path = os.path.join(self.temp, "session.json")
        records_path = os.path.join(self.temp, "observer.jsonl")
        document = self.session.document()  # the command line checks the guest runner path, so no run
        document["exchanges"] = [e for e in document["exchanges"] if e["request"]["cmd"] != "run"]
        Path(session_path).write_text(json.dumps(document))
        Path(records_path).write_text("".join(json.dumps(r) + "\n" for r in self.session.records))
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            self.assertEqual(ev.main(["evidence.py", session_path, records_path]), 0)
        self.assertTrue(out.getvalue().startswith("EVIDENCE_OK"))
        records = copy.deepcopy(self.session.records)
        records[-1]["dev_sessions"] = 2
        Path(records_path).write_text("".join(json.dumps(r) + "\n" for r in records))
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            self.assertEqual(ev.main(["evidence.py", session_path, records_path]), 1)
        self.assertEqual(out.getvalue().strip(), "EVIDENCE_DISCARD guest_dev_session")


if __name__ == "__main__":
    unittest.main()
