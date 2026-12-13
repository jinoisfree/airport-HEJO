import base64
import hashlib
import io
import json
from pathlib import Path
import runpy
import struct
import unittest
from unittest.mock import Mock


guest = runpy.run_path(str(Path(__file__).with_name("tool_guest.py")))
MANIFEST = dict(kind="tool", name="example", version="1.0.0", description="", features=[],
                dependencies=[], service="", scopes=[])


def encode(obj):
    return json.dumps(obj, ensure_ascii=False, sort_keys=True, separators=(",", ":")).encode()


def frame(obj):
    body = encode(obj)
    return struct.pack("!I", len(body)) + body


class ToolGuestTests(unittest.TestCase):
    def setUp(self):
        self.files = {"manifest.json": base64.b64encode(encode(MANIFEST)).decode(), "src/tool.py": "Iw=="}
        self.identity = dict(id="12345678-1234-4567-89ab-123456789abc", commit="a" * 40,
                             sha256=hashlib.sha256(encode(self.files)).hexdigest())
        self.observer = Mock()
        self.observer.prepare.return_value = True
        self.event = dict(self.identity, state="exited", exitCode=0, writersStopped=True, output="완료")
        self.observer.observe.return_value = self.event
        self.ready = frame(dict(self.identity, kind="tool-ready"))

    def stream(self, probe=None, job=None):
        hello = dict(self.identity, kind="tool-probe")
        request = dict(self.identity, kind="tool-v1", input="시험", files=self.files)
        hello.update(probe or {})
        request.update(job or {})
        source = io.BytesIO(frame(hello) + frame(request))
        self.sent = io.BytesIO()
        return io.BufferedRWPair(source, self.sent)

    def test_exact_frames_and_utf8_boundary(self):
        output = "가" * 21845 + "/"
        self.event["output"] = output
        stream = self.stream()
        guest["serve"](stream, self.observer)
        self.observer.observe.assert_called_once_with(
            self.identity, {"manifest.json": encode(MANIFEST), "src/tool.py": b"#"}, "시험")
        result = dict(self.identity, exitCode=0, writersStopped=True, output=output,
                      outputSHA256=hashlib.sha256(output.encode()).hexdigest())
        self.assertEqual(self.sent.getvalue(), self.ready + frame(result))

    def test_no_ready_without_confirmed_observer(self):
        for observer in (None, self.observer):
            self.observer.prepare.return_value = 1
            stream = self.stream()
            with self.assertRaises(ValueError):
                guest["serve"](stream, observer)
            self.assertEqual(self.sent.getvalue(), b"")

    def test_bad_frames(self):
        duplicate = b'{"kind":"x","kind":"y"}'
        for data in (b"", struct.pack("!I", 2097153), b"\0\0\0\2{", b"\0\0\0\1\xff",
                     struct.pack("!I", len(duplicate)) + duplicate):
            with self.subTest(data=data), self.assertRaises(ValueError):
                guest["read_frame"](io.BytesIO(data))

    def test_probe_and_job_identity(self):
        for probe in (dict(kind="probe"), dict(id=self.identity["id"].upper()),
                      dict(commit="A" * 40), dict(sha256="a" * 63), dict(mode="approval")):
            stream = self.stream(probe=probe)
            with self.subTest(probe=probe), self.assertRaises(ValueError):
                guest["serve"](stream, self.observer)
            self.assertEqual(self.sent.getvalue(), b"")
        for job in (dict(kind="tool-probe"), dict(id="other"), dict(commit="b" * 40),
                    dict(sha256="0" * 64), dict(input="x" * 8193), dict(exitCode=0),
                    dict(files={**self.files, "src/tool.py": "YQ=="})):
            stream = self.stream(job=job)
            with self.subTest(fields=list(job)), self.assertRaises(ValueError):
                guest["serve"](stream, self.observer)
            self.assertEqual(self.sent.getvalue(), self.ready)
        self.observer.observe.assert_not_called()

    def test_only_standalone_source_bundles(self):
        invalid = [{"manifest.json": self.files["manifest.json"]}]
        large = base64.b64encode(b"#" * (400 << 10)).decode()
        invalid.append({**self.files, "src/a.py": large, "src/b.py": large})
        for fields in (dict(kind="skill"), dict(scopes=["read"]), dict(service="example"),
                       dict(dependencies=["tool:other@1.0.0"]), dict(service=None), dict(command="x")):
            payload = base64.b64encode(encode(dict(MANIFEST, **fields))).decode()
            invalid.append({**self.files, "manifest.json": payload})
        for path, data in (("../tool.py", "Iw=="), ("src/TOOL.py", "Iw=="), ("src/tool.py", "Ix==")):
            invalid.append({**self.files, path: data})
        for files in invalid:
            digest = hashlib.sha256(encode(files)).hexdigest()
            stream = self.stream(probe=dict(sha256=digest), job=dict(sha256=digest, files=files))
            with self.subTest(digest=digest), self.assertRaises(ValueError):
                guest["serve"](stream, self.observer)
        self.observer.observe.assert_not_called()

    def test_unconfirmed_completion_has_no_result(self):
        for change in (dict(id="other"), dict(commit="b" * 40), dict(sha256="0" * 64),
                       dict(state="running"), dict(exitCode=False), dict(exitCode=1),
                       dict(writersStopped=1), dict(output="가" * 21846), dict(output="\ud800")):
            self.observer.observe.return_value = dict(self.event, **change)
            stream = self.stream()
            with self.subTest(fields=list(change)), self.assertRaises(ValueError):
                guest["serve"](stream, self.observer)
            self.assertEqual(self.sent.getvalue(), self.ready)
