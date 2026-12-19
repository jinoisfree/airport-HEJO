"""Revalidate one selected synthetic source without consulting its peers."""
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from binding_fixture import choose_item, item_choices
from test_binding import MANAGERS
from test_binding_choices import ORIGIN, candidate, choice_for


class ReselectionTests(unittest.TestCase):
    def selection(self, manager, other):
        selected, peer = candidate(manager), candidate(other)
        rows = [peer, selected]
        choice = choice_for(selected)
        resolve = choose_item("atlas", ORIGIN, rows, choice)
        self.assertIsNotNone(resolve)
        self.addCleanup(peer["inspect"].assert_not_called)
        self.addCleanup(peer["fetch"].assert_not_called)
        return rows, selected, resolve

    def test_order_change_preserves_source_and_single_use(self):
        for manager, other in (MANAGERS, MANAGERS[::-1]):
            rows, selected, resolve = self.selection(manager, other)
            rows.reverse()
            self.assertEqual(resolve(), "item-a")
            self.assertIsNone(resolve())
            selected["fetch"].assert_called_once_with()
            self.assertEqual(selected["inspect"].call_count, 3)

    def test_stale_or_ambiguous_source_requires_new_selection(self):
        for manager, other in (MANAGERS, MANAGERS[::-1]):
            for change in ("remove", "replace", "duplicate", "version", "origin", "fetch", "lock"):
                with self.subTest(manager=manager, change=change):
                    rows, selected, resolve = self.selection(manager, other)
                    original = selected["fetch"]
                    replacement = candidate(manager)
                    if change == "remove":
                        rows.pop()
                    elif change == "replace":
                        rows[-1] = replacement
                    elif change in ("duplicate", "version"):
                        replacement["assignment"]["revision"] += int(change == "version")
                        rows.append(replacement)
                    elif change == "origin":
                        selected["origin"] = "https://localhost"
                    elif change == "fetch":
                        selected["fetch"] = replacement["fetch"]
                    else:
                        selected["inspect"].return_value["unlocked"] = False
                    self.assertIsNone(resolve())
                    rows[1:] = [selected]
                    selected.update(origin=ORIGIN, fetch=original)
                    selected["inspect"].return_value["unlocked"] = True
                    self.assertIsNone(resolve())
                    original.assert_not_called()
                    replacement["fetch"].assert_not_called()
                    replacement["inspect"].assert_not_called()

    def test_late_origin_change_or_timeout_discards_result(self):
        for manager, other in (MANAGERS, MANAGERS[::-1]):
            for timeout in (True, False):
                rows, selected, resolve = self.selection(manager, other)

                def late():
                    if timeout:
                        raise TimeoutError
                    selected["origin"] = "https://localhost"
                    return selected["fetch"].return_value

                selected["fetch"].side_effect = late
                self.assertIsNone(resolve())
                self.assertIsNone(resolve())
                selected["fetch"].assert_called_once_with()

    def test_choice_snapshot_does_not_follow_assignment_or_origin(self):
        row = candidate("onepassword")
        choice, = item_choices("atlas", ORIGIN, [row])
        row["origin"] = "https://localhost"
        self.assertIsNone(choose_item("atlas", row["origin"], [row], choice))
        row["origin"] = ORIGIN
        row["assignment"]["vault"] = "vault-b"
        self.assertIsNone(choose_item("atlas", ORIGIN, [row], choice))
        row["inspect"].assert_not_called()
        row["fetch"].assert_not_called()
