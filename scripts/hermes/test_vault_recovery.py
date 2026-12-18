"""금고 복원 후보 탐색 시험. 공개 명세 대역만 사용한다."""
import io
import sys
import tempfile
import unittest
from contextlib import redirect_stdout
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import compat_vault_recovery as probe


class VaultRecoveryTests(unittest.TestCase):
    def setUp(self):
        names = ["vault.list", "vault.sources", "rollback.restore"]
        self.schemas = {
            "VaultSource": {"properties": {"name": {}, "installed": {}, "unlocked": {}}},
            "RollbackRestoreParams": {"properties": {"session_id": {}, "profile": {}, "all": {}}},
        }
        self.doc = {"methods": [{"name": name} for name in names],
                    "components": {"schemas": self.schemas}}
        self.rows = [{"kind": "rpc", "handler": name} for name in names]
        self.rows.append({"kind": "http", "handler": "POST /api/backup"})
        self.plugin = {"groups": [{"entries": ["agent.vault_store:VaultItemMeta"]}]}

    def status(self):
        return probe.review_status(self.doc, {"handlers": self.rows}, self.plugin)

    def test_general_backup_rollback_and_manager_status_are_insufficient(self):
        self.assertEqual(self.status(), "no_candidate")
        self.schemas["RollbackRestoreParams"]["properties"]["include_vault"] = {}
        self.assertEqual(self.status(), "review")

    def test_dedicated_route_only_triggers_review(self):
        self.doc["x-canonical-methods"] = [{"name": "vault.restore"}]
        self.assertEqual(self.status(), "review")
        del self.doc["x-canonical-methods"]
        self.rows.append({"kind": "http", "handler": "POST /api/vault/backup"})
        self.assertEqual(self.status(), "review")
        self.rows.pop()
        self.plugin["groups"][0]["entries"].append("agent.vault_store:export")
        self.assertEqual(self.status(), "review")

    def test_nested_key_status_and_unresolved_reference(self):
        link = {"$ref": "#/components/schemas/Details"}
        self.schemas["VaultSource"]["properties"]["details"] = {"anyOf": [link, {"type": "null"}]}
        self.assertEqual(self.status(), "incomplete")
        fields = {"parent": link}
        self.schemas["Details"] = {"properties": fields}
        self.assertEqual(self.status(), "no_candidate")
        fields["key_status"] = {}
        self.assertEqual(self.status(), "review")

    def test_missing_ledger_entry_is_incomplete(self):
        self.rows = [row for row in self.rows if row["handler"] != "vault.sources"]
        self.assertEqual(self.status(), "incomplete")

    def test_missing_checkout_fails_without_disclosing_path(self):
        with tempfile.TemporaryDirectory() as folder, redirect_stdout(io.StringIO()) as out:
            self.assertEqual(probe.main(Path(folder)), 1)
            self.assertEqual(len(out.getvalue().splitlines()), 1)
            self.assertIn("FAIL public schema scan: AC06 recovery blocked (incomplete)", out.getvalue())
            self.assertNotIn(folder, out.getvalue())


if __name__ == "__main__":
    unittest.main()
