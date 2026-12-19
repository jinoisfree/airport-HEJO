"""Force a connection change after the last unlocked check and before fill."""
import sys
import unittest
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from threading import Event
from unittest.mock import Mock

sys.path.insert(0, str(Path(__file__).resolve().parent))
from binding_fixture import Connections
from fill_fixture import prepare
from test_binding import MANAGERS
from test_binding_approval_changes import request
from test_binding_choices import candidate
from test_binding_delayed import replacement


class ChangeFirst(unittest.TestCase):
    def test_recheck_after_waiting_for_input_slot(self):
        for change in ("expiry", "target"):
            with self.subTest(change=change):
                state = dict(now=100, digest="a" * 64)

                class Waiting(Connections):
                    def commit_fill(self, choice, current, sink):
                        if change == "expiry":
                            state["now"] += 60
                        else:
                            state["digest"] = "b" * 64
                        return super().commit_fill(choice, current, sink)

                connections = Waiting()
                choice = connections.connect(candidate("bitwarden"))
                card, execute = prepare(connections, choice, lambda: state["digest"], lambda: state["now"])
                sink = Mock()
                self.assertFalse(execute(card, "approve", lambda _: True, choice, sink))
                sink.assert_not_called()

    def test_sink_failure_releases_gate_without_retry(self):
        connections = Connections()
        choice = connections.connect(candidate("onepassword"))
        card, execute = request(connections, choice)
        sink = Mock(side_effect=TimeoutError)
        for _ in range(2):
            self.assertFalse(execute(card, "approve", lambda _: True, choice, sink))
        sink.assert_called_once_with("item-a")
        self.assertFalse(connections._gate(("atlas", "onepassword")).locked())

    def test_change_after_successful_precheck_blocks_input(self):
        for manager in MANAGERS:
            for change in ("disconnect", "replace", "reconnect"):
                with self.subTest(manager=manager, change=change):
                    row = candidate(manager)
                    checked, proceed = Event(), Event()

                    class Paused(Connections):
                        def is_current(self, choice):
                            valid = super().is_current(choice)
                            if valid and row["fetch"].called and not checked.is_set():
                                checked.set()
                                if not proceed.wait(5):
                                    raise AssertionError("connection change stalled")
                            return valid

                    connections = Paused()
                    choice = connections.connect(row)
                    card, execute = request(connections, choice)
                    sink = Mock()
                    args = (card, "approve", lambda data: True, choice, sink)
                    with ThreadPoolExecutor(max_workers=1) as pool:
                        result = pool.submit(execute, *args)
                        try:
                            self.assertTrue(checked.wait(5))
                            if change == "replace":
                                self.assertIsNotNone(connections.connect(replacement(manager)))
                            else:
                                connections.disconnect("atlas", manager)
                                if change == "reconnect":
                                    self.assertIsNotNone(connections.connect(row))
                        finally:
                            proceed.set()
                        self.assertFalse(result.result(timeout=5))
                    self.assertFalse(execute(*args))
                    row["fetch"].assert_called_once_with()
                    sink.assert_not_called()
