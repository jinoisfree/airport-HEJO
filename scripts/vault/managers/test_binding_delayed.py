"""05B synthetic in-flight reads across changes to a single connection."""
import sys
import unittest
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from threading import Event

sys.path.insert(0, str(Path(__file__).resolve().parent))
from binding_fixture import Connections
from test_binding import MANAGERS
from test_binding_choices import ORIGIN, candidate


def replacement(manager):
    row = candidate(manager)
    identity = row["inspect"].return_value["identity"]
    if manager == "onepassword":
        row["assignment"]["account"] = identity["account_uuid"] = "c" * 26
    else:
        row["assignment"]["user"] = identity["userId"] = row["assignment"]["user"][:-1] + "d"
    return row


class DelayedReads(unittest.TestCase):
    def exercise(self, change):
        for manager, other in (MANAGERS, MANAGERS[::-1]):
            with self.subTest(manager=manager):
                connections = Connections()
                row, peer = candidate(manager), candidate(other, item="item-b")
                started, release = Event(), Event()

                def delayed():
                    started.set()
                    self.assertTrue(release.wait(5), "connection change or peer read blocked")
                    return row["fetch"].return_value

                row["fetch"].side_effect = delayed
                choice = connections.connect(row)
                independent = connections.connect(peer)
                resolve = connections.choose("atlas", ORIGIN, choice)
                with ThreadPoolExecutor(max_workers=1) as pool:
                    pending = pool.submit(resolve)
                    try:
                        self.assertTrue(started.wait(5))
                        if change != "replace":
                            connections.disconnect("atlas", manager)
                        if change == "reconnect":
                            fresh = connections.connect(row)
                        elif change == "replace":
                            fresh = connections.connect(replacement(manager))
                        read_peer = connections.choose("atlas", ORIGIN, independent)
                        self.assertEqual(read_peer(), "item-b")
                        peer["fetch"].assert_called_once_with()
                        self.assertFalse(pending.done())
                    finally:
                        release.set()
                    self.assertIsNone(pending.result(timeout=5))

                self.assertIsNone(resolve())
                self.assertIsNone(connections.choose("atlas", ORIGIN, choice))
                row["fetch"].assert_called_once_with()
                if change != "disconnect":
                    self.assertEqual(connections.choose("atlas", ORIGIN, fresh)(), "item-a")

    def test_disconnect_during_fetch(self):
        self.exercise("disconnect")

    def test_reconnect_identical_row_during_fetch(self):
        self.exercise("reconnect")

    def test_replace_account_during_fetch(self):
        self.exercise("replace")


if __name__ == "__main__":
    unittest.main()
