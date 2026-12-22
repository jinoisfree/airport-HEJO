"""임시 저장소와 gh 대역으로 자동 준비의 버전과 기록 범위를 확인한다."""
import json
import os
from pathlib import Path
import sys
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import test_prepare_release as fixtures
from release_candidate import candidate, prepare_candidate
from release_local import CheckError


class CandidateTests(unittest.TestCase):
    def setUp(self):
        self.case = fixtures.PrepareTests()
        self.addCleanup(self.case.doCleanups)
        self.case.setUp()
        self.repo = self.case.repo
        self.git = self.case.git
        env = patch.dict(os.environ, self.case.env, clear=True)
        env.start()
        self.addCleanup(env.stop)

    def test_version_sources(self):
        self.assertEqual(candidate(self.repo, None, None), "0.8.4")
        self.case.remote("0.8.9")
        self.assertEqual(candidate(self.repo, None, None), "0.8.10")
        server = self.repo.parent / "server.json"
        server.write_text(json.dumps(dict(version="0.8.11", commit="", size=1,
                                          build="1", sha256="0" * 64)))
        self.assertEqual(candidate(self.repo, None, server), "0.8.12")
        self.assertEqual(candidate(self.repo, "0.9.0", server), "0.9.0")
        before = self.case.state()
        for version in ("", "v0.9.0", "0.8.011", "0.8.10", "0.8.11"):
            with self.assertRaises(CheckError):
                prepare_candidate(self.repo, version, server)
        server.write_text("{}")
        with self.assertRaises(CheckError):
            candidate(self.repo, None, server)
        self.case.responses.unlink()
        with self.assertRaises(CheckError):
            candidate(self.repo, None, None)
        self.assertEqual(before, self.case.state())

    def test_committed_notes_take_priority(self):
        self.git("commit", "--allow-empty", "-qm", "fix: example")
        prepare_candidate(self.repo, "0.8.4", None)
        self.assertEqual(self.case.notes.read_text(encoding="utf-8"),
                         fixtures.NOTES.replace("- 새 기능", "## [0.8.4]\n\n- 새 기능"))

    def test_summary_since_tag(self):
        self.case.notes.write_text(fixtures.NOTES.replace("- 새 기능", ""), encoding="utf-8")
        self.git("commit", "-qam", "feat: previous")
        self.git("tag", "v0.8.4")
        self.git("commit", "--allow-empty", "-qm", "docs: example")
        before = self.case.state()
        with self.assertRaises(CheckError):
            prepare_candidate(self.repo, "0.8.5", None)
        self.assertEqual(before, self.case.state())
        for title in ("feat(app): hidden", "fix: hidden", "fix!: hidden"):
            self.git("commit", "--allow-empty", "-qm", title)
        prepare_candidate(self.repo, "0.8.5", None)
        text = self.case.notes.read_text(encoding="utf-8")
        self.assertIn("## [0.8.5]\n\n- 기능 추가 1건\n- 오류 수정 2건", text)
        self.assertNotIn("hidden", text)

    def test_summary_since_release_commit(self):
        self.case.notes.write_text(fixtures.NOTES.replace("- 새 기능", ""), encoding="utf-8")
        self.git("commit", "-qam", "fix: previous")
        self.git("commit", "--allow-empty", "-qm", "release: HEJO 0.8.4")
        self.git("commit", "--allow-empty", "-qm", "feat: new")
        prepare_candidate(self.repo, "0.8.5", None)
        text = self.case.notes.read_text(encoding="utf-8")
        self.assertIn("- 기능 추가 1건", text)
        self.assertNotIn("오류 수정", text)
