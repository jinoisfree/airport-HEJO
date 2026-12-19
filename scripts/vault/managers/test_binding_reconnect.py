"""05B synthetic authentication lifecycle, without external accounts."""
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from binding_fixture import Connections
from test_binding import MANAGERS
from test_binding_choices import ORIGIN, candidate


class ReconnectTests(unittest.TestCase):
    def test_identical_reconnect_invalidates_old_choice_and_pending_read(self):
        for manager in MANAGERS:
            connections = Connections()
            row = candidate(manager)
            old = connections.connect(row)
            pending = connections.choose("atlas", ORIGIN, old)
            connections.disconnect("atlas", manager)
            fresh = connections.connect(row)
            self.assertIsNone(connections.choose("atlas", ORIGIN, old))
            self.assertIsNone(pending())
            row["fetch"].assert_not_called()
            self.assertEqual(connections.choose("atlas", ORIGIN, fresh)(), "item-a")
            row["fetch"].assert_called_once_with()

    def test_failed_reauthentication_revokes_only_target_profile(self):
        for manager in MANAGERS:
            connections = Connections()
            row = candidate(manager)
            peer = candidate(manager, profile="nova")
            other = connections.connect(peer)
            old = connections.connect(row)
            row["inspect"].return_value["unlocked"] = False
            self.assertIsNone(connections.connect(row))
            row["inspect"].return_value["unlocked"] = True
            self.assertIsNone(connections.choose("atlas", ORIGIN, old))
            row["fetch"].assert_not_called()
            self.assertEqual(connections.choose("nova", ORIGIN, other)(), "item-a")

    def test_late_authentication_cannot_restore_disconnected_or_replaced_session(self):
        for manager in MANAGERS:
            for replace in (True, False):
                connections = Connections()
                row, newer = candidate(manager), candidate(manager)
                current = []

                def delayed_auth():
                    connections.disconnect("atlas", manager)
                    if replace:
                        current.append(connections.connect(newer))
                    return row["inspect"].return_value

                row["inspect"].side_effect = delayed_auth
                self.assertIsNone(connections.connect(row))
                row["fetch"].assert_not_called()
                if replace:
                    self.assertEqual(connections.choose("atlas", ORIGIN, current[0])(), "item-a")

    def test_disconnect_during_last_inspection_discards_fetched_reference(self):
        for manager in MANAGERS:
            connections = Connections()
            row = candidate(manager)
            choice = connections.connect(row)
            pending = connections.choose("atlas", ORIGIN, choice)

            def inspect():
                if row["fetch"].called:
                    connections.disconnect("atlas", manager)
                return row["inspect"].return_value

            row["inspect"].side_effect = inspect
            self.assertIsNone(pending())
            row["fetch"].assert_called_once_with()
