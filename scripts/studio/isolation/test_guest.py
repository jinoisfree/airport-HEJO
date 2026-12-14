import io
import base64
import json
import hashlib
import os
from pathlib import Path
import runpy
import tempfile
import unittest
import uuid
from unittest.mock import Mock, patch


class IsolationTests(unittest.TestCase):
    def evidence_case(self, phase, change=None, tamper=False, unsafe_record=False):
        module = runpy.run_path(str(Path(__file__).with_name("evidence.py")))
        with tempfile.TemporaryDirectory() as folder:
            home = Path(folder) / "controller"
            work = Path(folder) / "work"
            home.mkdir(mode=0o700)
            work.mkdir(mode=0o700)
            path = work / "example.py"
            path.write_bytes(b"sample")
            path.chmod(0o600)
            group = work.stat().st_gid
            with patch.dict(module["seal"].__globals__, HOME=home, WORK=work):
                try:
                    mode = "approval" if phase == "implement" else "read-only"
                    module["seal"]("sample", phase, mode, group)
                    self.assertEqual(path.stat().st_mode & 0o777,
                                     0o660 if phase == "implement" else 0o440)
                    hashes = {"example.py": hashlib.sha256(b"sample").hexdigest()}
                    event = dict(id="sample", task="task", phase=phase, inputs=hashes,
                                 outputs=hashes, state="exited", writersStopped=True,
                                 exitCode=0, testExitCode=0, output="APPROVED",
                                 outputSHA256=hashlib.sha256(b"APPROVED").hexdigest(),
                                 review=dict(task="task", targets=hashes, verdict="APPROVED"))
                    if phase == "implement":
                        path.write_bytes(b"new")
                        if not tamper:
                            event["outputs"] = {"example.py": hashlib.sha256(b"new").hexdigest()}
                    event.update(change or {})
                    record = home / "completion.json"
                    record.write_text(json.dumps(event))
                    record.chmod(0o644 if unsafe_record else 0o600)
                    return module["collect"]("sample", "task", phase, group)
                finally:
                    work.chmod(0o700)

    def test_evidence_and_files(self):
        self.assertEqual(self.evidence_case("implement")["files"], {"example.py": "bmV3"})
        for phase in ("test", "plan-review", "result-review"):
            self.assertTrue(self.evidence_case(phase)["passed"])
        with self.assertRaises(ValueError):
            self.evidence_case("implement", tamper=True)
        with self.assertRaises(ValueError):
            self.evidence_case("test", unsafe_record=True)

    def test_linked_input_refused(self):
        module = runpy.run_path(str(Path(__file__).with_name("evidence.py")))
        with tempfile.TemporaryDirectory() as folder:
            target = Path(folder) / "marker"
            target.write_bytes(b"sample")
            target.chmod(0o600)
            alias = Path(folder) / "alias"
            alias.symlink_to(target)
            with self.assertRaises(OSError):
                module["read_file"](alias, 0o600, 1024)
            os.link(target, Path(folder) / "copy")
            with self.assertRaises(ValueError):
                module["read_file"](target, 0o600, 1024)

    def test_claims_do_not_override_evidence(self):
        for phase, change in [
            ("test", dict(testExitCode=1)),
            ("test", dict(testExitCode=False)),
            ("test", dict(exitCode=1)),
            ("test", dict(task="another")),
            ("plan-review", dict(review="APPROVED")),
            ("result-review", dict(review=dict(task="task", targets={}, verdict="APPROVED"))),
            ("test", dict(outputSHA256="wrong")),
        ]:
            with self.subTest(phase=phase, change=change), self.assertRaises(ValueError):
                self.evidence_case(phase, change)

    def test_probe_failure(self):
        guest = runpy.run_path(str(Path(__file__).with_name("guest.py")))
        stream = io.BytesIO()
        guest["send_frame"](stream, dict(kind="probe", id="sample", assignment=str(uuid.uuid4()).upper(), phase="implement",
                                         mode="full-access", model="demo", reasoning="high"))
        stream.seek(0)
        invoke = Mock()
        with patch.dict(guest["serve"].__globals__, prepare=Mock(side_effect=ValueError), invoke=invoke):
            with self.assertRaises(ValueError):
                guest["serve"](stream)
        invoke.assert_not_called()

    def test_assignment_is_bound_before_run(self):
        serve = runpy.run_path(str(Path(__file__).with_name("guest.py")))["serve"]
        probe = dict(kind="probe", id="sample", assignment=str(uuid.uuid4()).upper(),
                     phase="test", mode="read-only", model="demo", reasoning="high")
        job = {key: value for key, value in probe.items() if key != "kind"}
        job.update(prompt="demo", files={}, attachments={"input-1.txt": "YWJj"})
        invoke = Mock(return_value={"id": "sample"})
        send = Mock()
        with patch.dict(serve.__globals__, prepare=Mock(), invoke=invoke, send_frame=send,
                        read_frame=Mock(side_effect=[probe, dict(job, assignment=str(uuid.uuid4()).upper()),
                                                     probe, job])):
            with self.assertRaises(ValueError):
                serve(None)
            invoke.assert_not_called()
            serve(None)
            invoke.assert_called_once_with("run-job", job)
            self.assertEqual(send.call_args.args[1]["assignment"], probe["assignment"])

    def test_attachment_failure_precedes_any_command(self):
        launch = runpy.run_path(str(Path(__file__).with_name("run_job.py")))["launch"]
        command = Mock()
        with tempfile.TemporaryDirectory() as home, patch.dict(
                launch.__globals__, HOME=Path(home), WORK=Path(home), command=command):
            for payload in (b"", b"\xff", b"a\0b", b"password=sample", b"x" * 65537):
                attachments = {"input-1.txt": "YWJj", "input-2.txt": base64.b64encode(payload).decode()}
                with self.assertRaises(ValueError):
                    launch(dict(prompt="demo", files={}, attachments=attachments))
            with self.assertRaises(ValueError):
                launch(dict(prompt="demo", files={}, attachments={"../input-1.txt": "YWJj"}))
            command.assert_not_called()
            self.assertFalse(os.listdir(home))

    def test_attachment_is_only_in_private_prompt(self):
        launch = runpy.run_path(str(Path(__file__).with_name("run_job.py")))["launch"]
        job = dict(id="sample", phase="implement", mode="approval", model="demo",
                   reasoning="high", files={}, prompt="demo", attachments={"input-1.txt": "YWJj"})
        with tempfile.TemporaryDirectory() as root:
            work = Path(root) / "work"
            work.mkdir()
            seen = []

            def command(*args):
                self.assertFalse(os.listdir(work))
                self.assertNotIn("abc", str(args))
                if args[:2] == ("paseo", "run"):
                    return b'{"id":"sample"}'
                if args[:2] == ("paseo", "send"):
                    seen.append(Path(args[-1]).read_text())

            with patch.dict(launch.__globals__, HOME=Path(root), WORK=work, command=command):
                launch(job)
            self.assertEqual(len(seen), 1)
            self.assertIn('"input-1.txt": "abc"', seen[0])
            self.assertEqual(os.listdir(root), ["work"])

    def test_prompt_cleanup(self):
        runner = runpy.run_path(str(Path(__file__).with_name("run_job.py")))
        job = dict(id="sample", phase="implement", mode="approval", model="demo",
                   reasoning="high", files={}, prompt="unique sample request")
        paths = []

        def command(*args):
            self.assertNotIn(job["prompt"], str(args))
            if args[:2] == ("paseo", "run"):
                return b'{"id":"sample"}'
            if args[:2] == ("paseo", "send"):
                path = Path(args[-1])
                paths.append(path)
                self.assertEqual(path.stat().st_mode & 0o777, 0o600)
                self.assertEqual(path.parent.stat().st_mode & 0o777, 0o700)
                self.assertEqual(path.read_text(), job["prompt"])
                raise TimeoutError

        with tempfile.TemporaryDirectory() as home:
            with patch.dict(runner["launch"].__globals__, HOME=Path(home), WORK=Path(home), command=command):
                with self.assertRaises(TimeoutError):
                    runner["launch"](job)
            self.assertFalse(paths[0].exists())
            self.assertFalse(os.listdir(home))


if __name__ == "__main__":
    unittest.main()
