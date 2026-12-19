"""Temporary P-256 device and actual HEJO v2 serialization. No browser."""
import base64
import sys
import tempfile
import unittest
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from threading import Barrier
from unittest.mock import Mock

sys.path.insert(0, str(Path(__file__).resolve().parent))
from binding_fixture import Connections
from fill_fixture import prepare
from test_binding import MANAGERS
from test_binding_choices import candidate
from hejo_app.vault_devices import VaultDevices
from hejo_app.vault_types import signing_data_v2

sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "plugin/tests"))
from test_vault_devices import _key
from cryptography.hazmat.primitives import hashes
from cryptography.hazmat.primitives.asymmetric import ec


class FillSignature(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.devices = VaultDevices(Path(directory.name))
        self.key, public, self.device = _key()
        self.devices.register(public, self.device)
        self.connections = Connections()
        self.sink = Mock()
        self.now = 100
        self.target = "a" * 64

    def issue(self):
        return prepare(self.connections, self.choice, lambda: self.target, lambda: self.now,
                       device=self.device, server=self.devices.server_id)

    def signature(self, card, decision="approve"):
        data = signing_data_v2(card, decision)
        der = self.key.sign(data, ec.ECDSA(hashes.SHA256()))
        signature = base64.b64encode(der).decode()
        return lambda payload: self.devices.verify(self.device, payload, signature)

    def test_reconnect_requires_new_signature_even_for_identical_item(self):
        for manager in MANAGERS:
            row = candidate(manager)
            self.choice = self.connections.connect(row)
            old, execute = self.issue()
            previous = self.signature(old)
            self.assertTrue(previous(signing_data_v2(old, "approve")))
            self.connections.disconnect("atlas", manager)
            self.choice = self.connections.connect(row)
            self.assertFalse(execute(old, "approve", previous, self.choice, self.sink))
            fresh, execute = self.issue()
            self.assertNotEqual(old["itemRef"], fresh["itemRef"])
            self.assertFalse(execute(fresh, "approve", previous, self.choice, self.sink))
            row["fetch"].assert_not_called()
        self.sink.assert_not_called()

    def test_altered_card_and_wrong_decision_cannot_authorize_fill(self):
        row = candidate("onepassword")
        self.choice = self.connections.connect(row)
        original, _ = self.issue()
        verify = self.signature(original)
        for field in original:
            with self.subTest(field=field):
                changed = original.copy()
                changed[field] += 1 if type(changed[field]) is int else "b"
                try:
                    payload = signing_data_v2(changed, "approve")
                except ValueError:
                    continue
                self.assertFalse(verify(payload))
        for decision, signed in (("deny", "deny"), ("approve", "deny")):
            card, execute = self.issue()
            self.assertFalse(execute(card, decision, self.signature(card, signed), self.choice, self.sink))
        for change in (dict(itemRef="other"), dict(targetDigest="b" * 64), dict(fieldKind="username")):
            card, execute = self.issue()
            changed = dict(card, **change)
            self.assertFalse(execute(changed, "approve", self.signature(changed), self.choice, self.sink))
        row["fetch"].assert_not_called()
        self.sink.assert_not_called()

    def test_login_use_and_authentication_signatures_do_not_grant_fill(self):
        row = candidate("onepassword")
        self.choice = self.connections.connect(row)
        for action in ("login.use", "manager.auth"):
            card, execute = self.issue()
            other = {k: v for k, v in card.items() if k not in ("targetDigest", "fieldKind")}
            other["action"] = action
            if action == "login.use":
                other["purpose"] = "login"
            else:
                del other["origin"], other["itemRef"]
                other.update(accountRef="account", scope="profile")
            self.assertFalse(execute(card, "approve", self.signature(other), self.choice, self.sink))
        row["fetch"].assert_not_called()
        self.sink.assert_not_called()

    def test_expiry_or_target_change_during_read(self):
        for field, value in (("now", 160), ("target", "b" * 64)):
            row = candidate("bitwarden")
            self.choice = self.connections.connect(row)
            card, execute = self.issue()

            def delayed():
                setattr(self, field, value)
                return row["fetch"].return_value

            row["fetch"].side_effect = delayed
            self.assertFalse(execute(card, "approve", self.signature(card), self.choice, self.sink))
            row["fetch"].assert_called_once_with()
        self.sink.assert_not_called()

    def test_concurrent_approval_consumed_once(self):
        row = candidate("bitwarden")
        self.choice = self.connections.connect(row)
        card, execute = self.issue()
        verify = self.signature(card)
        ready = Barrier(2, timeout=5)

        def decide():
            ready.wait()
            return execute(card, "approve", verify, self.choice, self.sink)

        with ThreadPoolExecutor(max_workers=2) as pool:
            results = [pool.submit(decide) for _ in range(2)]
            self.assertCountEqual([f.result(timeout=5) for f in results], [True, False])
        row["fetch"].assert_called_once_with()
        self.sink.assert_called_once_with("item-a")


if __name__ == "__main__":
    unittest.main()
