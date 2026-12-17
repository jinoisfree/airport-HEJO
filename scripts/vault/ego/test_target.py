"""AC04 counterexamples using synthetic tab observations, without a browser."""

import json
from pathlib import Path
import unittest


class TargetTests(unittest.TestCase):
    def test_same_url_in_two_tabs(self):
        tabs = [
            {"label": "p1", "targetId": "a", "url": "https://example.com/login"},
            {"label": "p2", "targetId": "b", "url": "https://example.com/login"},
        ]
        matches = [tab["label"] for tab in tabs if tab["url"] == tabs[0]["url"]]
        self.assertEqual(matches, ["p1", "p2"])

    def test_indistinguishable_document_changes(self):
        # Model a stable tab. Only the simulator knows which document is live.
        login = "https://example.com/login"
        for navigation in ([login, login], [login, "https://example.com/", login]):
            with self.subTest(navigation=navigation):
                history = [
                    (object(), {"label": "p1", "targetId": "a", "url": url})
                    for url in navigation
                ]
                approved, before = history[0]
                current, after = history[-1]
                self.assertEqual(before, after)
                self.assertIsNot(approved, current)

    def test_preview_not_registered(self):
        root = Path(__file__).resolve().parents[3]
        surface = json.loads((root / "plugin/hejo_app/hermes_surface.json").read_text())
        methods = {entry["name"] for entry in surface["gateway"]["methods"]}
        self.assertIn("vault.list", methods)
        self.assertFalse(methods.intersection({"vault.preview.fill", "preview.act"}))


if __name__ == "__main__":
    unittest.main()
