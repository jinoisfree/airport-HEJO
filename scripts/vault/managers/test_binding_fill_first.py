"""A synthetic fill already inside the sink precedes changes to its own connection."""
import sys
import unittest
from concurrent.futures import ThreadPoolExecutor
from contextlib import contextmanager
from pathlib import Path
from threading import Event
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
from binding_fixture import Connections
from test_binding import MANAGERS
from test_binding_approval_changes import request
from test_binding_choices import candidate
from test_binding_delayed import replacement


class FillFirst(unittest.TestCase):
    def exercise(self, replace):
        for manager, other in (MANAGERS, MANAGERS[::-1]):
            with self.subTest(manager=manager):
                connections = Connections()
                choice = connections.connect(candidate(manager))
                card, execute = request(connections, choice)
                entered, blocked, release = Event(), Event(), Event()
                order = []

                def sink(item):
                    entered.set()
                    self.assertTrue(release.wait(10))
                    order.append(item)

                original_gate = connections._gate

                @contextmanager
                def observe(key):
                    gate = original_gate(key)
                    if not gate.acquire(blocking=False):
                        if key == ("atlas", manager):
                            blocked.set()
                        self.assertTrue(gate.acquire(timeout=5))
                    try:
                        yield
                    finally:
                        gate.release()

                def change():
                    if replace:
                        self.assertIsNotNone(connections.connect(replacement(manager)))
                    else:
                        connections.disconnect("atlas", manager)
                    order.append("changed")

                with ThreadPoolExecutor(max_workers=2) as pool:
                    fill = pool.submit(execute, card, "approve", lambda _: True, choice, sink)
                    try:
                        self.assertTrue(entered.wait(5))
                        with patch.object(connections, "_gate", observe):
                            pending = pool.submit(change)
                            self.assertTrue(blocked.wait(5), "change did not encounter a held gate")
                            for peer in (candidate(other, item="item-b"),
                                         candidate(manager, profile="nova", item="item-b")):
                                independent = connections.connect(peer)
                                prompt, run = request(connections, independent)
                                result = []
                                self.assertTrue(run(prompt, "approve", lambda _: True, independent, result.append))
                                self.assertEqual(result, ["item-b"])
                            self.assertFalse(pending.done())
                    finally:
                        release.set()
                    self.assertTrue(fill.result(timeout=5))
                    pending.result(timeout=5)
                self.assertEqual(order, ["item-a", "changed"])
                self.assertFalse(connections.is_current(choice))

    def test_disconnect_waits_for_fill(self):
        self.exercise(False)

    def test_replacement_waits_for_fill(self):
        self.exercise(True)


if __name__ == "__main__":
    unittest.main()
