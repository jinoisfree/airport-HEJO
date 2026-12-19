"""Synthetic fill decisions must not follow a change of selection or connection."""
import sys
import unittest
from pathlib import Path
from unittest.mock import Mock

sys.path.insert(0, str(Path(__file__).resolve().parent))
from binding_fixture import Connections
from fill_fixture import prepare
from test_binding import MANAGERS
from test_binding_choices import candidate
from test_binding_delayed import replacement


def request(connections, choice):
    return prepare(connections, choice, lambda: "a" * 64, lambda: 100)


class ApprovalChanges(unittest.TestCase):
    def test_reauthentication_and_reconnect_require_fresh_decision(self):
        for manager in MANAGERS:
            for disconnect in (False, True):
                for present_old in (False, True):
                    with self.subTest(manager=manager, disconnect=disconnect, old=present_old):
                        connections = Connections()
                        row = candidate(manager)
                        old = connections.connect(row)
                        card, execute = request(connections, old)
                        if disconnect:
                            connections.disconnect("atlas", manager)
                        fresh = connections.connect(row)
                        sink, verify = Mock(), Mock(return_value=True)
                        presented = old if present_old else fresh
                        self.assertFalse(execute(card, "approve", verify, presented, sink))
                        row["fetch"].assert_not_called()
                        sink.assert_not_called()

                        new_card, new_execute = request(connections, fresh)
                        self.assertTrue(new_execute(new_card, "approve", verify, fresh, sink))
                        row["fetch"].assert_called_once_with()
                        sink.assert_called_once_with("item-a")

    def test_choice_substitution_consumes_attempt_without_reading_either_item(self):
        for manager, other in (MANAGERS, MANAGERS[::-1]):
            for change in ("item", "account", "manager", "employee"):
                with self.subTest(manager=manager, change=change):
                    connections = Connections()
                    row = candidate(manager)
                    choice = connections.connect(row)
                    card, execute = request(connections, choice)
                    if change == "item":
                        changed = dict(choice, item="item-b")
                    elif change == "account":
                        key = "account" if manager == "onepassword" else "user"
                        changed = dict(choice, **{key: replacement(manager)["assignment"][key]})
                    else:
                        peer = candidate(other) if change == "manager" else candidate(manager, profile="nova")
                        changed = connections.connect(peer)
                        self.addCleanup(peer["fetch"].assert_not_called)
                    sink, verify = Mock(), Mock(return_value=True)
                    self.assertFalse(execute(card, "approve", verify, changed, sink))
                    self.assertFalse(execute(card, "approve", verify, choice, sink))
                    row["fetch"].assert_not_called()
                    sink.assert_not_called()

    def test_provider_returns_different_item_after_approval(self):
        for manager in MANAGERS:
            with self.subTest(manager=manager):
                connections = Connections()
                row = candidate(manager)
                choice = connections.connect(row)
                card, execute = request(connections, choice)
                row["fetch"].return_value.update(item="item-b", ref="item-b")
                sink = Mock()
                self.assertFalse(execute(card, "approve", Mock(return_value=True), choice, sink))
                row["fetch"].assert_called_once_with()
                sink.assert_not_called()

    def test_account_replaced_during_fetch_discards_approved_result(self):
        for manager in MANAGERS:
            with self.subTest(manager=manager):
                connections = Connections()
                row, newer = candidate(manager), replacement(manager)
                choice = connections.connect(row)
                card, execute = request(connections, choice)

                def late():
                    self.assertIsNotNone(connections.connect(newer))
                    return row["fetch"].return_value

                row["fetch"].side_effect = late
                sink = Mock()
                self.assertFalse(execute(card, "approve", Mock(return_value=True), choice, sink))
                row["fetch"].assert_called_once_with()
                newer["fetch"].assert_not_called()
                sink.assert_not_called()
