"""임시 Git과 GET 대역에서 게시 순서와 충돌 처리를 확인한다."""
import json
import os
from pathlib import Path
import sys
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import test_release_remote as fixtures
from release_observation import CheckError, observe

PAGE = fixtures.API + "releases?per_page=100&page="


class ObservationTests(unittest.TestCase):
    def setUp(self):
        self.case = fixtures.RemoteTest()
        self.addCleanup(self.case.doCleanups)
        self.case.setUp()
        env = patch.dict(os.environ, self.case.env, clear=True)
        env.start()
        self.addCleanup(env.stop)
        self.data = self.case.data
        self.data[PAGE + "1"] = [self.data[fixtures.RELEASE]]

    def state(self, server=None):
        self.case.responses.write_text(json.dumps(self.data))
        return observe(self.case.repo, self.case.archive, server)

    def test_stages(self):
        refs = self.data[fixtures.REFS]
        self.data[fixtures.REFS] = []
        self.data[PAGE + "1"] = []
        release = self.data.pop(fixtures.RELEASE)
        self.data[fixtures.MAIN]["sha"] = self.case.first
        self.assertEqual(self.state(), "await_push")
        self.data[fixtures.MAIN]["sha"] = self.case.head
        self.assertEqual(self.state(), "await_release")
        self.data[fixtures.REFS] = refs
        self.assertEqual(self.state(), "await_release")
        self.data[PAGE + "1"] = [{"tag_name": str(i)} for i in range(100)]
        with self.assertRaises(CheckError):
            self.state()
        self.data[PAGE + "2"] = [release]
        with self.assertRaises(CheckError):
            self.state()
        self.data[fixtures.RELEASE] = release
        self.assertEqual(self.state(), "await_server")
        self.assertEqual(self.state(self.case.server), "verified")

    def test_reject_incomplete_or_conflicting_evidence(self):
        for key in (fixtures.MAIN, fixtures.REFS, PAGE + "1", fixtures.RELEASE):
            with self.subTest(key=key), patch.dict(self.data):
                del self.data[key]
                with self.assertRaises(CheckError):
                    self.state()
        self.data[fixtures.RELEASE]["assets"][0]["digest"] = "sha256:" + "0" * 64
        with self.assertRaisesRegex(CheckError, "SHA256"):
            self.state()
        self.data[fixtures.REFS][0]["object"]["sha"] = self.case.first
        with self.assertRaisesRegex(CheckError, "태그"):
            self.state()

    def test_server_build_order_and_integrity(self):
        server = self.case.server
        server.write_text(json.dumps(dict(self.case.record, build="9")))
        self.assertEqual(self.state(server), "await_server")
        for change in (dict(build="202501010001"), dict(version="0.9.0", build="9"),
                       dict(commit=self.case.first), dict(size=1), dict(sha256="0" * 64)):
            with self.subTest(change=change), self.assertRaises(CheckError):
                server.write_text(json.dumps({**self.case.record, **change}))
                self.state(server)


if __name__ == "__main__":
    unittest.main()
