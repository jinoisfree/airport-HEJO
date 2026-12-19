"""Explicit selection among synthetic login candidates sharing an origin."""
import sys
import unittest
from pathlib import Path
from unittest.mock import Mock

sys.path.insert(0, str(Path(__file__).resolve().parent))
from binding_fixture import choose_item, item_choices
from test_binding import MANAGERS, sample


ORIGIN = "https://example.com"


def candidate(manager, *, profile="atlas", item="item-a", vault="vault-a"):
    assignment, state = sample(manager)
    for row in (assignment, state):
        row.update(profile=profile, item=item)
    if manager == "onepassword":
        assignment["vault"] = state["scope"]["vault"] = vault
    return dict(assignment=assignment, origin=ORIGIN, inspect=Mock(return_value=state),
                fetch=Mock(return_value=dict(state, ref=item)))


def choice_for(row):
    return dict(row["assignment"], origin=row["origin"])


class BindingChoices(unittest.TestCase):
    def assert_untouched(self, row):
        row["inspect"].assert_not_called()
        row["fetch"].assert_not_called()

    def assert_rejected(self, rows, choice):
        self.assertIsNone(choose_item("atlas", ORIGIN, rows, choice))
        for row in rows:
            self.assert_untouched(row)

    def test_only_selected_source_is_contacted_regardless_of_order(self):
        for manager, other in (MANAGERS, MANAGERS[::-1]):
            for reverse in (False, True):
                with self.subTest(manager=manager, reverse=reverse):
                    selected = candidate(manager)
                    peers = [candidate(manager, profile="nova"), candidate(manager, item="item-b"),
                             candidate("onepassword", vault="vault-b"),
                             candidate(other)]
                    rows = peers + [selected]
                    if reverse:
                        rows.reverse()
                    resolve = choose_item("atlas", ORIGIN, rows, choice_for(selected))
                    self.assertEqual(resolve(), "item-a")
                    self.assertIsNone(resolve())
                    self.assertGreaterEqual(selected["inspect"].call_count, 2)
                    selected["fetch"].assert_called_once_with()
                    for row in peers:
                        self.assert_untouched(row)

    def test_same_item_id_in_distinct_scopes(self):
        for manager in MANAGERS:
            first, second = candidate(manager), candidate(manager, vault="vault-b")
            if manager == "bitwarden":
                second["assignment"]["collection"] = "collection-b"
                second["inspect"].return_value["scope"]["collections"] = ["collection-b"]
            rows = [first, second]
            choices = item_choices("atlas", ORIGIN, rows)
            self.assertCountEqual(choices, [choice_for(first), choice_for(second)])
            resolve = choose_item("atlas", ORIGIN, rows, choice_for(second))
            self.assertEqual(resolve(), "item-a")
            second["fetch"].assert_called_once_with()
            self.assert_untouched(first)

    def test_no_implicit_choice_even_with_one_candidate(self):
        for rows in ([], [candidate("onepassword")], [candidate(m) for m in MANAGERS]):
            for choice in (None, 0, "item-a", {}):
                self.assert_rejected(rows, choice)

    def test_partial_or_stale_selection_never_matches_by_item_id(self):
        rows = [candidate(m) for m in MANAGERS]
        for row in rows:
            full = choice_for(row)
            for field in full:
                with self.subTest(manager=full["manager"], missing=field):
                    partial = full.copy()
                    del partial[field]
                    self.assert_rejected(rows, partial)
            self.assert_rejected(rows, dict(full, revision=2))
            self.assert_rejected(rows, dict(full, revision=True))

    def test_duplicate_full_match_is_ambiguous(self):
        for manager in MANAGERS:
            rows = [candidate(manager), candidate(manager)]
            self.assert_rejected(rows, choice_for(rows[0]))

    def test_listing_excludes_foreign_and_ambiguous_rows_without_access(self):
        allowed = [candidate("onepassword", vault="vault-b"), candidate("bitwarden")]
        foreign = candidate("bitwarden", item="item-b")
        foreign["origin"] = "https://localhost"
        rows = [candidate("onepassword"), candidate("bitwarden", profile="nova"),
                *allowed, foreign, candidate("onepassword")]
        self.assertCountEqual(item_choices("atlas", ORIGIN, rows), [choice_for(r) for r in allowed])
        for row in rows:
            self.assert_untouched(row)

    def test_other_employee_or_origin_cannot_authorize_local_peer(self):
        for manager in MANAGERS:
            local = candidate(manager)
            other = candidate(manager, profile="nova")
            self.assert_rejected([local, other], choice_for(other))
            selected = choice_for(local)
            for origin in ("http://example.com", "https://localhost", "https://example.com:8443"):
                self.assert_rejected([local, other], dict(selected, origin=origin))
                local["origin"] = origin
                self.assert_rejected([local, other], selected)
                local["origin"] = ORIGIN


if __name__ == "__main__":
    unittest.main()
