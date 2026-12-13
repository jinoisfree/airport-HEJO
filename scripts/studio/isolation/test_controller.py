"""Controller boundary tests use no live daemon, guest, account or CLI."""
import json
import os
from pathlib import Path
import runpy
import struct
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import Mock, patch


class ControllerTests(unittest.TestCase):
    def setUp(self):
        module = runpy.run_path(str(Path(__file__).with_name("evidence.py")))
        self.code = module["prepare_agent"].__globals__
        root = tempfile.TemporaryDirectory()
        self.addCleanup(root.cleanup)
        self.home = Path(root.name) / "controller"
        self.work = Path(root.name) / "work"
        self.home.mkdir(mode=0o700)
        self.work.mkdir(mode=0o700)
        self.addCleanup(self.work.chmod, 0o700)
        self.agent = SimpleNamespace(pw_uid=os.getuid() + 1, pw_gid=self.work.stat().st_gid)
        self.probe = dict(kind="probe", id="sample", phase="test", model="demo",
                          reasoning="high", mode="read-only")
        self.capability = dict(
            uid=self.agent.pw_uid, gid=self.agent.pw_gid, capability=["demo", "high", "read-only"],
            daemonReady=True, relayReady=True, noPrivilege=True, networkDenied=True,
            hostDenied=True, remoteWriteDenied=True, controllerDenied=True, workConfined=True,
        )
        self.finish = dict(
            uid=self.agent.pw_uid, state="exited", exitCode=0, outputs={}, output="APPROVED",
            test=dict(targets={}, task="task", exitCode=0),
        )
        self.stopped = Mock()
        self.observe = Mock(side_effect=lambda name, _: self.capability if name == "probe" else self.finish)
        changes = patch.dict(self.code, HOME=self.home, WORK=self.work, cli_support=Mock(),
                             check_stopped=self.stopped, observe=self.observe)
        self.original_cli = self.code["cli_support"]
        self.original_observe = self.code["observe"]
        self.original_stopped = self.code["check_stopped"]
        changes.start()
        self.addCleanup(changes.stop)

    def prepare(self):
        with patch.object(self.agent, "pw_gid", 1234), patch.dict(self.capability, gid=1234), \
                patch.object(os, "getgroups", return_value=[1234]), patch.object(os, "getgid", return_value=1235):
            self.code["prepare_agent"](self.probe, self.agent)
        self.code["seal"]("sample", self.probe["phase"], "read-only", self.agent.pw_gid)

    def complete(self):
        self.code["complete_agent"]("sample", "task", self.probe["phase"], self.agent)

    def test_controller_to_collector(self):
        self.prepare()
        self.complete()
        record = self.home / "completion.json"
        self.assertEqual(record.stat().st_mode & 0o777, 0o600)
        self.assertEqual(json.loads(record.read_text())["testExitCode"], 0)
        result = self.code["collect"]("sample", "task", "test", self.agent.pw_gid)
        self.assertTrue(result["passed"])
        with self.assertRaises(FileExistsError):
            self.code["collect"]("sample", "task", "test", self.agent.pw_gid)

    def test_runner_completes_after_prompt_cleanup(self):
        runner = runpy.run_path(str(Path(__file__).with_name("run_job.py")))
        calls = []
        prompts = []

        def command(name, *args):
            calls.append(name)
            if name == "paseo" and args[0] == "run":
                self.assertEqual(args[args.index("--thinking") + 1], "high")
                return b'{"id":"task"}'
            if name == "paseo" and args[0] == "send":
                prompts.append(Path(args[args.index("--prompt-file") + 1]))
                self.assertTrue(prompts[-1].exists())
            if name == "complete-agent":
                self.assertFalse(prompts[-1].exists())
                self.assertEqual(args, ("sample", "task", "test"))

        with patch.dict(runner["launch"].__globals__, HOME=self.home, WORK=self.work, command=command):
            runner["launch"]({**self.probe, "prompt": "demo", "files": {}})
        self.assertEqual(calls, ["seal-input", "paseo", "paseo", "complete-agent", "collect-result"])

    def test_identity_capability_and_isolation_failure(self):
        for change in (dict(uid=os.getuid()), dict(networkDenied=False),
                       dict(capability=["demo", "high", "full-access"]), dict(relayReady=False)):
            with patch.dict(self.capability, change), self.assertRaises(ValueError):
                self.prepare()
        self.assertFalse((self.home / "prepared.json").exists())

    def test_no_record_on_failure(self):
        self.prepare()
        for change in (dict(uid=os.getuid()), dict(exitCode=1), dict(state="running"),
                       dict(test=dict(targets={}, task="task", exitCode=2)),
                       dict(test=dict(targets={}, task="another", exitCode=0))):
            with patch.dict(self.finish, change), self.assertRaises(ValueError):
                self.complete()
        self.stopped.side_effect = ValueError
        with self.assertRaises(ValueError):
            self.complete()
        self.assertFalse((self.home / "completion.json").exists())

    def test_review_needs_structured_verdict(self):
        self.probe["phase"] = "plan-review"
        self.prepare()
        with self.assertRaises(KeyError):
            self.complete()
        self.assertFalse((self.home / "completion.json").exists())
        self.finish["review"] = dict(task="task", targets={}, verdict="APPROVED")
        self.complete()
        self.assertTrue((self.home / "completion.json").exists())

    def test_exact_cli_options(self):
        run = b"--thinking --model --mode --json"
        send = b"--prompt-file"
        with patch.dict(self.code, image_binary=Mock(return_value="paseo")), \
                patch.object(self.code["subprocess"], "run") as cli:
            for action, delivery in [(run + b"-extra", send), (run, send + b"-suffix"),
                                     (run.replace(b"--thinking", b"--reasoning"), send)]:
                cli.side_effect = [Mock(stdout=action), Mock(stdout=delivery)]
                with self.assertRaises(ValueError):
                    self.original_cli()
            cli.side_effect = [Mock(stdout=run), Mock(stdout=send)]
            self.original_cli()

    def test_observer_identity_precedes_transmission(self):
        socket = self.code["socket"]
        meta = SimpleNamespace(st_uid=os.getuid(), st_mode=0o140600)
        with patch.object(Path, "lstat", return_value=meta), \
                patch.object(socket, "SO_PEERCRED", 17, create=True), \
                patch.object(socket, "socket") as factory, \
                patch.dict(self.code, image_binary=Mock(return_value="studio-observer")), \
                patch.object(os.path, "samefile", return_value=False):
            client = factory.return_value.__enter__.return_value
            for uid in (os.getuid() + 1, os.getuid()):
                client.getsockopt.return_value = struct.pack("3i", 123, uid, os.getgid())
                with self.assertRaises(ValueError):
                    self.original_observe("probe", self.probe)
            client.sendall.assert_not_called()

    def test_agent_cgroup_must_be_empty(self):
        meta = SimpleNamespace(st_uid=0, st_mode=0o040755)
        with patch.object(Path, "lstat", return_value=meta), patch.object(Path, "read_text") as contents:
            contents.return_value = "populated 1\nfrozen 0\n"
            with self.assertRaises(ValueError):
                self.original_stopped()
            contents.return_value = "populated 0\nfrozen 0\n"
            self.original_stopped()


if __name__ == "__main__":
    unittest.main()
