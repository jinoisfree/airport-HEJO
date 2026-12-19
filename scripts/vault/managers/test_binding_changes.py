"""Synthetic changes between selecting, fetching and releasing an opaque reference."""
import sys
import unittest
from copy import deepcopy
from pathlib import Path
from unittest.mock import Mock

sys.path.insert(0, str(Path(__file__).resolve().parent))
from binding_fixture import read_item, select_item
from test_binding import sample


class BindingChanges(unittest.TestCase):
    def test_local_revocation_blocks_even_when_provider_still_reports_old_rights(self):
        for manager in ("onepassword", "bitwarden"):
            for during in (False, True):
                expected, state = sample(manager)
                resolve = select_item(expected, lambda: state)

                def stale_response():
                    expected["revision"] += 1
                    return dict(state, ref="item-a")

                fetch = Mock(side_effect=stale_response)
                if not during:
                    expected["revision"] += 1
                self.assertIsNone(resolve(fetch))
                self.assertEqual(fetch.call_count, int(during))

    def test_replacement_before_access_consumes_selection(self):
        for manager in ("onepassword", "bitwarden"):
            expected, original = sample(manager)
            for change in ({"canRead": False}, {"unlocked": False}, {"profile": "other"},
                           {"item": "item-b"}, {"revision": 2}, {"scope": {}}):
                with self.subTest(manager=manager, change=next(iter(change))):
                    current = deepcopy(original)
                    resolve = select_item(expected, lambda: current)
                    fetch = Mock(return_value=dict(original, ref=expected["item"]))
                    current.update(change)
                    self.assertIsNone(resolve(fetch))
                    current = original
                    self.assertIsNone(resolve(fetch))
                    fetch.assert_not_called()

    def test_stale_assignment_cannot_follow_a_changed_binding(self):
        for manager in ("onepassword", "bitwarden"):
            expected, state = sample(manager)
            resolve = select_item(expected, lambda: state)
            expected["revision"] = state["revision"] = 2
            fetch = Mock(return_value=dict(state, ref=expected["item"]))
            self.assertIsNone(resolve(fetch))
            fetch.assert_not_called()
            self.assertEqual(read_item(expected, lambda: state, fetch), expected["item"])
            fetch.assert_called_once_with()

    def test_mismatched_fetched_metadata_is_never_released(self):
        for manager in ("onepassword", "bitwarden"):
            expected, state = sample(manager)
            for change in ({"ref": "item-b"}, {"identity": {}}, {"scope": {}},
                           {"revision": 2}, {"canRead": False}, {"unlocked": False},
                           {"profile": "other"}, {"unexpected": "extra"}):
                with self.subTest(manager=manager, change=next(iter(change))):
                    fetch = Mock(return_value={**state, "ref": expected["item"], **change})
                    self.assertIsNone(read_item(expected, lambda: state, fetch))
                    fetch.assert_called_once_with()

    def test_revocation_during_fetch_discards_result(self):
        for manager in ("onepassword", "bitwarden"):
            expected, state = sample(manager)
            for change in ({"revision": 2}, {"unlocked": False}, {"canRead": False}):
                current = deepcopy(state)

                def fetch():
                    current.update(change)
                    return dict(state, ref=expected["item"])

                self.assertIsNone(read_item(expected, lambda: current, fetch))
                self.assertNotEqual(current, state)

    def test_timeout_does_not_retry_or_contaminate_peer(self):
        for failed, peer in (("onepassword", "bitwarden"), ("bitwarden", "onepassword")):
            expected, state = sample(failed)
            fetch = Mock(side_effect=TimeoutError)
            self.assertIsNone(read_item(expected, lambda: state, fetch))
            fetch.assert_called_once_with()
            other, live = sample(peer)
            self.assertEqual(read_item(other, lambda: live, lambda: dict(live, ref=other["item"])),
                             other["item"])


if __name__ == "__main__":
    unittest.main()
