"""05A synthetic owner and scope checks. No CLI or account access."""
import sys
import unittest
from copy import deepcopy
from pathlib import Path
from unittest.mock import Mock

sys.path.insert(0, str(Path(__file__).resolve().parent))
from binding_fixture import read_item


MANAGERS = ("onepassword", "bitwarden")


def sample(manager):
    expected = dict(profile="atlas", manager=manager, item="item-a", revision=1)
    response = dict(expected, unlocked=True, canRead=True)
    if manager == "onepassword":
        expected.update(user="b" * 26, account="a" * 26, vault="vault-a")
        response.update(identity=dict(type="USER", user_uuid=expected["user"],
                                      account_uuid=expected["account"]),
                        scope=dict(vault="vault-a"))
    elif manager == "bitwarden":
        expected.update(user="12345678-1234-1234-1234-123456789abc", server="https://example.com",
                        organization="org-a", collection="collection-a")
        response.update(identity=dict(userId=expected["user"], serverUrl=expected["server"],
                                      status="unlocked"),
                        scope=dict(organization="org-a", collections=["collection-a"]))
    else:
        raise ValueError("Unknown fixture manager")
    return expected, response


class BindingTests(unittest.TestCase):
    def assert_blocked(self, expected, response):
        fetch = Mock(return_value=dict(response, ref="item-a"))
        self.assertIsNone(read_item(expected, lambda: response, fetch))
        fetch.assert_not_called()

    def test_matching_assignment_reads_only_once(self):
        for manager in MANAGERS:
            with self.subTest(manager=manager):
                expected, response = sample(manager)
                fetch = Mock(return_value=dict(response, ref="item-a"))
                self.assertEqual(read_item(expected, lambda: response, fetch), "item-a")
                fetch.assert_called_once_with()

    def test_incomplete_assignment(self):
        for manager in MANAGERS:
            expected, response = sample(manager)
            for key in expected:
                with self.subTest(manager=manager, missing=key):
                    partial = expected.copy()
                    del partial[key]
                    self.assert_blocked(partial, response)

    def test_incomplete_observation(self):
        for manager in MANAGERS:
            expected, response = sample(manager)
            for section in (None, "identity", "scope"):
                for key in (response[section] if section else response):
                    with self.subTest(manager=manager, section=section, missing=key):
                        partial = deepcopy(response)
                        row = partial[section] if section else partial
                        del row[key]
                        self.assert_blocked(expected, partial)

    def test_employee_manager_item_lock_and_permission(self):
        for manager, peer in (MANAGERS, MANAGERS[::-1]):
            expected, response = sample(manager)
            for change in (dict(profile="nova"), dict(manager=peer), dict(item="item-b"),
                           dict(revision=2), dict(revision=True), dict(revision=1.0),
                           dict(unlocked=False), dict(unlocked=1), dict(unlocked="true"),
                           dict(canRead=False), dict(canRead=1), dict(canRead="true"),
                           dict(identity=[]), dict(scope=None)):
                with self.subTest(manager=manager, change=change):
                    self.assert_blocked(expected, dict(response, **change))

    def test_onepassword_account_user_and_vault(self):
        expected, response = sample("onepassword")
        for change in (dict(account_uuid="c" * 26), dict(user_uuid="c" * 26),
                       dict(type="SERVICE_ACCOUNT"), dict(error="expired")):
            with self.subTest(field=list(change)):
                self.assert_blocked(expected, dict(response, identity=dict(response["identity"], **change)))
        self.assert_blocked(expected, dict(response, scope=dict(vault="vault-b")))

    def test_bitwarden_server_user_and_authentication(self):
        expected, response = sample("bitwarden")
        for change in (dict(userId=expected["user"][:-1] + "d"), dict(serverUrl="https://localhost"),
                       dict(serverUrl="http://example.com"), dict(serverUrl=None),
                       dict(status="locked"), dict(status="unauthenticated"), dict(errors=[])):
            with self.subTest(field=list(change)):
                self.assert_blocked(expected, dict(response, identity=dict(response["identity"], **change)))

    def test_bitwarden_organization_and_collection(self):
        expected, response = sample("bitwarden")
        for change in (dict(organization="org-b"), dict(collections=[]),
                       dict(collections="collection-a"), dict(collections=["collection-b"]),
                       dict(collections=["collection-a", "collection-a"]),
                       dict(collections=["collection-a", "collection-b"])):
            with self.subTest(change=change):
                self.assert_blocked(expected, dict(response, scope=dict(response["scope"], **change)))


if __name__ == "__main__":
    unittest.main()
