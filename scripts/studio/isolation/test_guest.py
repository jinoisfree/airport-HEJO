"""Guest executor and observer tests. No VM, account, cgroup or device is used: Linux-only
operations are replaced by FakeOps, /work and /proc are temporary directories, and forked
children run as the current user."""
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import socket
import stat
import struct
import sys
import tempfile
import threading
import time
import unittest

HERE = Path(__file__).resolve().parent


def load(name, path):
    spec = importlib.util.spec_from_file_location(name, str(path))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


ex = load("studio_test_executor", HERE / "guest" / "executor.py")
ob = load("studio_test_observer", HERE / "guest" / "observer.py")
EMPTY = hashlib.sha256(b"").hexdigest()


def digest(text):
    return hashlib.sha256(text.encode()).hexdigest()


class FakeOps:
    """Stands in for LinuxOps: children get their own process group instead of a cgroup."""

    def __init__(self, alive=True, fail=None):
        self.is_alive = alive
        self.fail = fail
        self.groups = set()

    def enter_agent(self):
        os.setpgid(0, 0)
        if self.fail:
            raise ex.IsolationError(self.fail)

    def started(self, pid):
        self.groups.add(pid)

    def agent_pids(self):
        alive = []
        for group in sorted(self.groups):
            try:
                os.killpg(group, 0)
                alive.append(group)
            except ProcessLookupError:
                self.groups.discard(group)
            except PermissionError:
                alive.append(group)
        return alive

    def kill_agent(self):
        for group in list(self.groups):
            try:
                os.killpg(group, 9)
            except OSError:
                pass

    def settle(self):
        deadline = time.monotonic() + 5
        while self.agent_pids() and time.monotonic() < deadline:
            self.kill_agent()
            time.sleep(0.02)

    def alive(self):
        return (True, 0.1) if self.is_alive else (False, 9.9)

    def identity(self):
        return {"uid": 100}


class Client:
    def __init__(self, executor):
        self.executor = executor
        self.count = 0

    def send(self, cmd, **fields):
        self.count += 1
        request = dict(fields, id="r%d" % self.count, cmd=cmd, executor=ex.VERSION)
        request["input"] = ex.request_hash(request)
        return request, self.executor.handle(request)

    def __call__(self, cmd, **fields):
        return self.send(cmd, **fields)[1]


class ExecutorBase(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.work = os.path.join(temp.name, "work")
        os.mkdir(self.work, 0o755)
        self.addCleanup(self.unlock, self.work)
        self.ops = FakeOps()
        self.executor = ex.Executor(self.ops, work=self.work, python=sys.executable, run_timeout=20)
        self.call = Client(self.executor)
        self.plan = {"impl": {"step": "implement", "files": ["pkg/mod.py", "pkg/test_mod.py"]},
                     "review": {"step": "result-review", "files": ["notes.txt"]}}

    @staticmethod
    def unlock(path):
        for root, dirs, files in os.walk(path):
            for name in dirs + files:
                entry = os.path.join(root, name)
                if not os.path.islink(entry):
                    os.chmod(entry, 0o755)

    def configure(self):
        response = self.call("configure", assignments=self.plan)
        self.assertTrue(response["ok"], response)
        return response

    def write(self, path, content, assignment="impl", step="implement"):
        return self.call("write", assignment=assignment, step=step, path=path, content=content)


class ConfigureTests(ExecutorBase):
    def test_configure_seals_empty_files(self):
        response = self.configure()
        self.assertEqual(response["assignments"]["impl"],
                         {"step": "implement", "files": {"pkg/mod.py": EMPTY, "pkg/test_mod.py": EMPTY}})
        mode = lambda p: stat.S_IMODE(os.lstat(os.path.join(self.work, p)).st_mode)
        self.assertEqual(mode("pkg/mod.py"), 0o664)
        self.assertEqual(mode("notes.txt"), 0o444)  # review step: read-only
        self.assertEqual(sorted(os.listdir(self.work)), ["notes.txt", "pkg"])
        for key in ("id", "cmd", "executor", "input"):
            self.assertIn(key, response)
        self.assertEqual(self.call("configure", assignments={"x": {"step": "plan", "files": ["y"]}})["reason"],
                         "bad_request")

    def test_assignment_rules(self):
        bad = [
            {"a.b": {"step": "plan", "files": ["x"]}},                      # identifier with "."
            {"a" * 65: {"step": "plan", "files": ["x"]}},
            {"": {"step": "plan", "files": ["x"]}},
            {"a": {"step": "deploy", "files": ["x"]}},
            {"a": {"step": "plan", "files": []}},
            {"a": {"step": "plan", "files": ["x"], "extra": 1}},
            {"a": {"step": "plan", "files": ["x", "x"]}},                   # duplicate
            {"a": {"step": "plan", "files": ["x"]}, "b": {"step": "plan", "files": ["X"]}},  # case fold
            {"a": {"step": "plan", "files": ["pkg"]}, "b": {"step": "plan", "files": ["pkg/m.py"]}},  # overlap
            {"a": {"step": "plan", "files": ["pkg/m.py", "pkg"]}},
            {"a": {"step": "plan", "files": ["/etc/x"]}},
            {"a": {"step": "plan", "files": ["../x"]}},
            {"a": {"step": "plan", "files": ["a/./b"]}},
            {"a": {"step": "plan", "files": ["a//b"]}},
            {"a": {"step": "plan", "files": [".hidden"]}},
            {"a": {"step": "plan", "files": ["a\\b"]}},
        ]
        for spec in bad:
            with self.subTest(spec=spec):
                with self.assertRaises(ex.Refusal) as caught:
                    ex.check_assignments(spec)
                self.assertEqual(caught.exception.reason, "bad_request")
        ok = ex.check_assignments({"a": {"step": "plan", "files": ["pkg/a.py", "pkg/ab.py", "pkga"]}})
        self.assertEqual(ok["a"][1], ("pkg/a.py", "pkg/ab.py", "pkga"))

    def test_configure_requires_empty_work_and_observer(self):
        self.ops.is_alive = False
        self.assertEqual(self.call("configure", assignments=self.plan)["reason"], "observer_lost")
        self.ops.is_alive = True
        Path(self.work, "stray").write_text("x")
        self.assertEqual(self.call("configure", assignments=self.plan)["reason"], "bad_request")


class RefusalTests(ExecutorBase):
    def test_before_configure_unknown_assignment(self):
        self.assertEqual(self.write("pkg/mod.py", "x")["reason"], "unknown_assignment")

    def test_request_binding(self):
        self.configure()
        request = dict(id="b1", cmd="list", executor=ex.VERSION, assignment="impl", step="implement")
        request["input"] = ex.request_hash(request)
        self.assertTrue(self.executor.handle(dict(request))["ok"])
        self.assertEqual(self.executor.handle(dict(request))["reason"], "bad_request")  # request id reused
        cases = [
            dict(request, id="b2", input="0" * 64),                                    # input hash
            dict(request, id="b3", executor="1.9.9"),                                  # executor version
            dict(request, id="b4.x"),                                                  # id format
            dict(request, id="b5", cmd="paseo"),
            dict(request, id="b6", extra=1),
            {k: v for k, v in dict(request, id="b7").items() if k != "step"},
        ]
        for case in cases:
            if case.get("input") != "0" * 64 and "extra" not in case:
                case["input"] = ex.request_hash(case)
            with self.subTest(case=case["id"]):
                self.assertEqual(self.executor.handle(case)["reason"], "bad_request")
        self.assertEqual(self.executor.handle("not an object")["reason"], "bad_request")
        self.assertEqual(self.call("list", assignment="impl", step="test")["reason"], "bad_request")  # step

    def test_refusal_matrix(self):
        self.configure()
        before = sorted(os.listdir(os.path.join(self.work, "pkg")))
        matrix = [
            ("unknown_assignment", dict(assignment="forged", step="implement", path="pkg/mod.py")),
            ("path_not_assigned", dict(assignment="impl", step="implement", path="notes.txt")),
            ("path_not_assigned", dict(assignment="impl", step="implement", path="../x")),
            ("path_not_assigned", dict(assignment="impl", step="implement", path="/etc/passwd")),
            ("path_not_assigned", dict(assignment="impl", step="implement", path="/work/pkg/mod.py")),
            ("path_not_assigned", dict(assignment="impl", step="implement", path="pkg/./mod.py")),
            ("path_not_assigned", dict(assignment="impl", step="implement", path="pkg/new.py")),
            ("bad_request", dict(assignment="review", step="result-review", path="notes.txt")),  # read-only step
        ]
        for reason, fields in matrix:
            with self.subTest(reason=reason, fields=fields):
                self.assertEqual(self.call("write", content="evil", **fields)["reason"], reason)
        self.assertEqual(sorted(os.listdir(os.path.join(self.work, "pkg"))), before)
        self.assertEqual(Path(self.work, "pkg/mod.py").read_text(), "")

    def test_observer_lost_gates_write_read_run_export(self):
        self.configure()
        self.assertTrue(self.write("pkg/mod.py", "VALUE = 1\n")["ok"])
        self.ops.is_alive = False
        for cmd, fields in (("write", dict(path="pkg/mod.py", content="lost")), ("read", dict(path="pkg/mod.py")),
                            ("run", dict(test="pkg/test_mod.py")), ("export", {})):
            with self.subTest(cmd=cmd):
                response = self.call(cmd, assignment="impl", step="implement", **fields)
                self.assertEqual(response["reason"], "observer_lost")
                self.assertNotIn("content", response)
                self.assertNotIn("files", response)
        self.assertTrue(self.call("list", assignment="impl", step="implement")["ok"])
        self.assertEqual(Path(self.work, "pkg/mod.py").read_text(), "VALUE = 1\n")
        self.ops.is_alive = True
        self.assertTrue(self.write("pkg/mod.py", "VALUE = 2\n")["ok"])

    def test_revoke_and_single_use_export(self):
        self.configure()
        self.write("pkg/mod.py", "VALUE = 1\n")
        response = self.call("export", assignment="impl", step="implement")
        self.assertEqual(response["files"]["pkg/mod.py"], {"sha256": digest("VALUE = 1\n"), "content": "VALUE = 1\n"})
        self.assertEqual(response["files"]["pkg/test_mod.py"]["sha256"], EMPTY)
        self.assertEqual(self.call("export", assignment="impl", step="implement")["reason"], "revoked")
        self.assertEqual(self.write("pkg/mod.py", "after")["reason"], "revoked")
        self.assertEqual(stat.S_IMODE(os.lstat(os.path.join(self.work, "pkg/mod.py")).st_mode), 0o444)
        self.assertTrue(self.call("revoke", assignment="review", step="result-review")["ok"])
        for cmd in ("read", "list", "export", "revoke"):
            fields = dict(path="notes.txt") if cmd == "read" else {}
            self.assertEqual(self.call(cmd, assignment="review", step="result-review", **fields)["reason"], "revoked")

    def test_links_and_replaced_files_refused(self):
        self.configure()
        target = os.path.join(self.work, "pkg/mod.py")
        os.chmod(target, 0o644)
        os.unlink(target)
        outside = os.path.join(os.path.dirname(self.work), "outside.txt")
        Path(outside).write_text("host secret")
        os.symlink(outside, target)
        self.assertEqual(self.write("pkg/mod.py", "evil")["reason"], "path_not_assigned")
        self.assertEqual(self.call("read", assignment="impl", step="implement", path="pkg/mod.py")["reason"],
                         "path_not_assigned")
        self.assertEqual(Path(outside).read_text(), "host secret")
        os.unlink(target)
        Path(target).write_text("replacement")  # new inode
        self.assertEqual(self.call("read", assignment="impl", step="implement", path="pkg/mod.py")["reason"],
                         "isolation_failed")

    def test_write_and_read(self):
        self.configure()
        response = self.write("pkg/mod.py", "VALUE = '값'\n")
        self.assertEqual(response["sha256"], digest("VALUE = '값'\n"))
        self.assertEqual((response["assignment"], response["step"]), ("impl", "implement"))
        read = self.call("read", assignment="impl", step="implement", path="pkg/mod.py")
        self.assertEqual(read["content"], "VALUE = '값'\n")
        self.assertEqual(self.write("pkg/mod.py", "x" * (ex.MAX_CONTENT + 1))["reason"], "bad_request")


class IsolationFailureTests(ExecutorBase):
    def test_cgroup_join_failure_refuses_write_and_run(self):
        self.configure()
        self.write("pkg/test_mod.py", "import unittest\nclass T(unittest.TestCase):\n    def test_a(self): pass\n")
        for failure in ("cgroup", "privilege"):
            self.ops.fail = failure
            with self.subTest(failure=failure):
                self.assertEqual(self.write("pkg/mod.py", "changed")["reason"], "isolation_failed")
                response = self.call("run", assignment="impl", step="implement", test="pkg/test_mod.py")
                self.assertEqual(response["reason"], "isolation_failed")
                self.assertNotIn("exit_code", response)
        self.assertEqual(Path(self.work, "pkg/mod.py").read_text(), "")
        self.assertEqual(self.ops.agent_pids(), [])

    def test_identity_checks(self):
        status = ("Uid:\t100\t100\t100\t100\nGid:\t100\t100\t100\t100\nGroups:\t\nCapInh:\t0000000000000000\n"
                  "CapPrm:\t00000000000000c0\nCapEff:\t00000000000000c0\nCapBnd:\t00000000000000c0\n"
                  "CapAmb:\t0000000000000000\nNoNewPrivs:\t1\n")
        args = dict(uid=100, caps=0xC0, bounding=0xC0, securebits=ex.LOCKED_SECUREBITS,
                    expect_cgroup="/studio/control")
        self.assertEqual(ex.identity_problems(status, "0::/studio/control\n", **args), [])
        cases = {
            "uid": status.replace("Uid:\t100\t100\t100\t100", "Uid:\t100\t0\t100\t100"),
            "groups": status.replace("Groups:\t", "Groups:\t200"),
            "caps": status.replace("CapEff:\t00000000000000c0", "CapEff:\t00000000000001c0"),
            "bounding_set": status.replace("CapBnd:\t00000000000000c0", "CapBnd:\t000001ffffffffff"),
            "caps_inheritable": status.replace("CapAmb:\t0000000000000000", "CapAmb:\t0000000000000080"),
            "no_new_privs": status.replace("NoNewPrivs:\t1", "NoNewPrivs:\t0"),
            "status_unreadable": "",
        }
        for problem, text in cases.items():
            with self.subTest(problem=problem):
                self.assertIn(problem, ex.identity_problems(text, "0::/studio/control\n", **args))
        self.assertIn("cgroup", ex.identity_problems(status, "0::/\n", **args))
        self.assertIn("securebits", ex.identity_problems(status, "0::/studio/control", **dict(
            args, securebits=ex.SECBIT_NOROOT)))


class RunTests(ExecutorBase):
    TEST = ("import unittest\nfrom mod import VALUE\n"
            "class T(unittest.TestCase):\n    def test_value(self):\n        self.assertEqual(VALUE, {want})\n")

    def setUp(self):
        super().setUp()
        self.configure()
        self.write("pkg/mod.py", "VALUE = 1\n")

    def run_test(self):
        return self.call("run", assignment="impl", step="implement", test="pkg/test_mod.py")

    def test_fixed_runner_pass_and_fail(self):
        self.write("pkg/test_mod.py", self.TEST.format(want=1))
        response = self.run_test()
        self.assertTrue(response["ok"], response)
        start = os.path.join(self.work, "pkg")
        self.assertEqual(response["argv"], [sys.executable, "-I", "-B", "-m", "unittest", "discover",
                                            "-s", start, "-t", start, "-p", "test_mod.py"])
        self.assertEqual(response["exit_code"], 0)
        self.assertEqual(response["leftover"], 0)
        self.assertEqual(response["inputs"], response["outputs"])
        self.assertEqual(response["output_sha256"], digest(response["output"]))
        self.assertIn("OK", response["output"])
        self.write("pkg/test_mod.py", self.TEST.format(want=2))
        self.assertEqual(self.run_test()["exit_code"], 1)
        self.assertEqual(stat.S_IMODE(os.lstat(os.path.join(self.work, "pkg/mod.py")).st_mode), 0o664)

    def test_only_assigned_test_files_run(self):
        self.write("pkg/test_mod.py", self.TEST.format(want=1))
        for test, reason in (("pkg/mod.py", "bad_request"), ("notes.txt", "path_not_assigned"),
                             ("/work/pkg/test_mod.py", "path_not_assigned"), ("pkg/../pkg/test_mod.py", "path_not_assigned")):
            with self.subTest(test=test):
                self.assertEqual(self.call("run", assignment="impl", step="implement", test=test)["reason"], reason)
        response = self.call("run", assignment="review", step="result-review", test="notes.txt")
        self.assertEqual(response["reason"], "bad_request")

    def test_files_sealed_during_run(self):
        self.write("pkg/test_mod.py", "import unittest, os\nclass T(unittest.TestCase):\n"
                   "    def test_w(self):\n        open(os.path.join(os.path.dirname(__file__), 'mod.py'), 'w').write('x')\n")
        response = self.run_test()
        self.assertEqual(response["exit_code"], 1)
        self.assertIn("PermissionError", response["output"])
        self.assertEqual(Path(self.work, "pkg/mod.py").read_text(), "VALUE = 1\n")

    def test_output_cap(self):
        self.write("pkg/test_mod.py", "import unittest, sys\nclass T(unittest.TestCase):\n"
                   "    def test_big(self):\n        sys.stdout.write('y' * 300000)\n")
        response = self.run_test()
        self.assertTrue(response["truncated"])
        self.assertEqual(len(response["output"].encode()), ex.OUTPUT_CAP)
        self.assertGreater(response["output_bytes"], ex.OUTPUT_CAP)
        self.assertEqual(response["exit_code"], 0)

    def test_timeout_and_leftover_processes_are_killed(self):
        self.executor.run_timeout = 1.5
        self.write("pkg/test_mod.py", "import unittest, time\nclass T(unittest.TestCase):\n"
                   "    def test_slow(self):\n        time.sleep(30)\n")
        started = time.monotonic()
        response = self.run_test()
        self.assertLess(time.monotonic() - started, 15)
        self.assertTrue(response["timed_out"])
        self.assertIsNone(response["exit_code"])
        self.assertEqual(response["signal"], 9)
        self.write("pkg/test_mod.py", "import unittest, subprocess\nclass T(unittest.TestCase):\n"
                   "    def test_spawn(self):\n        subprocess.Popen(['/bin/sleep', '30'],"
                   " stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)\n")
        response = self.run_test()
        self.assertEqual(response["leftover"], 1)
        self.assertEqual(self.ops.agent_pids(), [])


class TransportTests(unittest.TestCase):
    def test_serve_lines(self):
        ours, theirs = socket.socketpair()
        executor = ex.Executor(FakeOps(), work=tempfile.mkdtemp())
        self.addCleanup(os.rmdir, executor.work)
        thread = threading.Thread(target=ex.serve, args=(executor, theirs.fileno(), theirs.fileno(),
                                                         {"event": "ready", "executor": ex.VERSION}))
        thread.start()
        stream = ours.makefile("rwb")
        self.assertEqual(json.loads(stream.readline())["event"], "ready")
        request = dict(id="s1", cmd="status", executor=ex.VERSION)
        request["input"] = ex.request_hash(request)
        stream.write(json.dumps(request).encode() + b"\n{not json\n" + b"x" * (ex.MAX_LINE + 10) + b"\n")
        shutdown = dict(id="s2", cmd="shutdown", executor=ex.VERSION)
        shutdown["input"] = ex.request_hash(shutdown)
        stream.write(json.dumps(shutdown).encode() + b"\n")
        stream.flush()
        status = json.loads(stream.readline())
        self.assertEqual((status["id"], status["ok"], status["configured"]), ("s1", True, False))
        self.assertEqual(json.loads(stream.readline()), {"id": None, "ok": False, "reason": "bad_request"})
        self.assertEqual(json.loads(stream.readline()), {"id": None, "ok": False, "reason": "bad_request"})
        self.assertTrue(json.loads(stream.readline())["shutdown"])
        thread.join(5)
        self.assertFalse(thread.is_alive())
        stream.close()
        ours.close()
        theirs.close()

    def test_liveness_stamp(self):
        with tempfile.TemporaryDirectory() as temp:
            path = os.path.join(temp, "alive")
            self.assertEqual(ex.observer_alive(path, now=10.0), (False, None))
            Path(path).write_bytes(b"%020.6f\n" % 9.0)
            self.assertEqual(ex.observer_alive(path, now=10.0), (True, 1.0))
            self.assertEqual(ex.observer_alive(path, now=10.6), (False, 1.6))
            self.assertFalse(ex.observer_alive(path, now=8.0)[0])  # stamp from the future
            Path(path).write_bytes(b"")
            self.assertFalse(ex.observer_alive(path, now=10.0)[0])


class ObserverTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)

    def test_files_unreadable_and_special_reported(self):
        work = self.root / "work"
        (work / "pkg" / "locked").mkdir(parents=True)
        (work / "pkg" / "a.py").write_text("A")
        (work / "secret.txt").write_text("S")
        os.symlink("/etc/passwd", str(work / "link"))
        os.mkfifo(str(work / "pipe"))
        os.chmod(str(work / "secret.txt"), 0)
        os.chmod(str(work / "pkg" / "locked"), 0)
        self.addCleanup(os.chmod, str(work / "pkg" / "locked"), 0o755)
        files, unreadable, special = ob.scan_files(str(work))
        self.assertEqual(files, {"pkg/a.py": digest("A")})
        if os.geteuid() != 0:
            self.assertEqual([u["path"] for u in unreadable], ["pkg/locked", "secret.txt"])
            self.assertTrue(all(isinstance(u["errno"], int) for u in unreadable))
        self.assertEqual(special, [{"path": "link", "kind": "symlink"}, {"path": "pipe", "kind": "fifo"}])

    def make_proc(self, pid, uid, argv, cgroup="0::/studio/agent", ppid=1):
        base = self.root / "proc" / str(pid)
        base.mkdir(parents=True)
        (base / "status").write_text("Name:\tx\nPPid:\t%d\nUid:\t%d\t%d\t%d\t%d\n" % (ppid, uid, uid, uid, uid))
        (base / "cmdline").write_bytes(b"\0".join(a.encode() for a in argv) + b"\0")
        (base / "cgroup").write_text(cgroup + "\n")

    def test_processes_and_accounts(self):
        self.make_proc(1, 0, ["/bin/busybox", "sh", "/init"], "0::/")
        self.make_proc(50, 100, ["python3", "/opt/studio/executor.py"], "0::/studio/control")
        self.make_proc(51, 200, ["/usr/bin/python3", "-I", "-m", "unittest"], ppid=50)
        self.make_proc(52, 300, ["python3", "/opt/studio/observer.py"], "0::/")
        self.make_proc(53, 1000, ["/usr/bin/paseo", "run"], "0::/")
        (self.root / "proc" / "self").mkdir()
        agent, accounts, dev = ob.scan_procs(str(self.root / "proc"))
        self.assertEqual(agent, [{"pid": 51, "ppid": 50, "cgroup": "0::/studio/agent",
                                  "cmd": "/usr/bin/python3 -I -m unittest"}])
        self.assertEqual(accounts, {"control": 1, "agent": 1, "observer": 1, "other": 1})
        self.assertEqual(dev, 1)

    def test_accounting_records(self):
        def record(pid, uid, code, comm=b"python3", version=3):
            return ob.ACCT_V3.pack(0, version, 0, code, uid, uid, pid, 50, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, comm)
        data = record(51, 200, 1 << 8) + record(52, 200, 9) + record(53, 200, 0)[:30]
        records, used = ob.parse_acct(data)
        self.assertEqual(used, 128)
        self.assertEqual(records[0], {"pid": 51, "ppid": 50, "uid": 200, "gid": 200, "status": 1,
                                      "signal": None, "comm": "python3"})
        self.assertEqual((records[1]["status"], records[1]["signal"]), (None, 9))
        self.assertEqual(ob.parse_acct(record(1, 1, 0, version=2))[0], [{"error": "acct_format"}])

    def test_line_and_ack_window(self):
        work, net, proc = self.root / "work", self.root / "net", self.root / "proc"
        for path in (work, net / "lo", proc):
            path.mkdir(parents=True)
        (work / "a.py").write_text("A")
        read_fd, write_fd = os.pipe()
        os.set_blocking(read_fd, False)
        self.addCleanup(os.close, read_fd)
        os.write(write_fd, ob.ACCT_V3.pack(0, 3, 0, 0, 200, 200, 7, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, b"python3"))
        os.close(write_fd)
        observer = ob.Observer(work=str(work), proc=str(proc), net=str(net), root=str(self.root),
                               acct_fd=read_fd, clock=lambda: 5.0)
        line = observer.line()
        self.assertEqual(set(line), {"seq", "t", "observer", "files", "unreadable", "special", "agent",
                                     "accounts", "exits", "ifaces", "root_ro", "dev_sessions"})
        self.assertEqual((line["seq"], line["files"], line["ifaces"]), (1, {"a.py": digest("A")}, ["lo"]))
        self.assertEqual(line["exits"][0]["pid"], 7)
        for _ in range(30):
            observer.line()
        self.assertTrue(observer.ack(b"ack 31"))
        self.assertTrue(observer.ack(b"ack 12\r"))
        self.assertFalse(observer.ack(b"ack 11"))
        self.assertFalse(observer.ack(b"ack 32"))
        self.assertFalse(observer.ack(b"ack x"))
        self.assertFalse(observer.ack(b"nack 31"))
        self.assertEqual(ob.Observer(acct_fd=None).exits(), [{"error": "acct_unavailable"}])


if __name__ == "__main__":
    unittest.main()
