"""금고 복원 후보 탐색 시험. 공개 명세 대역만 사용한다."""
import io
import json
import os
import sys
import tempfile
import unittest
from contextlib import redirect_stdout
from pathlib import Path
from unittest.mock import patch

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

    def test_export_and_restore_clues_are_independent_and_never_authorize(self):
        self.doc["methods"].append({"name": "vault.operation", "params": [
            {"name": "action", "schema": {"enum": ["list", "export"]}},
        ]})
        directions = set()
        self.assertEqual(probe.review_status(self.doc, self.rows, self.plugin,
                                             directions=directions), "review")
        self.assertEqual(directions, {"export"})
        self.doc["methods"].pop()
        self.schemas["RollbackRestoreParams"]["properties"]["include_vault"] = {}
        directions = set()
        self.assertEqual(probe.review_status(self.doc, self.rows, self.plugin,
                                             directions=directions), "review")
        self.assertEqual(directions, {"restore"})

    def test_archive_operations_in_server_request_and_shared_schema(self):
        self.doc["x-server-requests"] = [{
            "name": "vault.operation",
            "params": [{"name": "action", "schema": {"$ref": "#/components/schemas/Action"}}],
        }]
        self.schemas["Action"] = {"enum": ["list", "encrypted_archive"]}
        self.assertEqual(self.status(), "review")
        self.schemas["Action"] = {"const": "restore"}
        self.assertEqual(self.status(), "review")

    def test_source_policy_is_only_a_clue_even_for_destructive_options(self):
        fields = self.schemas["RollbackRestoreParams"]["properties"]
        fields["overwrite_source"] = {}
        self.assertEqual(self.status(), "no_candidate")
        fields["include_vault"] = {}
        directions = set()
        self.assertEqual(probe.review_status(self.doc, self.rows, self.plugin,
                                             directions=directions), "review")
        self.assertEqual(directions, {"restore", "source_policy"})

    def test_general_restore_explicitly_targeting_vault_needs_review(self):
        self.schemas["RollbackRestoreParams"]["properties"]["scope"] = {
            "enum": ["session", "vault"],
        }
        self.assertEqual(self.status(), "review")

    def test_scan_never_restores_or_changes_temporary_source(self):
        # 명세 검사 자체의 보존 시험이다. 실제 복원 후의 보존은 별도 검증해야 한다.
        with tempfile.TemporaryDirectory() as folder, tempfile.TemporaryDirectory() as home:
            root = Path(folder)
            original = Path(home) / "source"
            original.write_bytes(b"synthetic vault marker")
            registry = Path(home) / "hejo_app" / "vault-devices.json"
            registry.parent.mkdir()
            history = json.dumps({"server": "a" * 64, "devices": {"b" * 64: None}}).encode()
            registry.write_bytes(history)
            registry.chmod(0o600)
            before = {path: (path.stat().st_ino, path.stat().st_mtime_ns)
                      for path in (original, registry)}
            for candidate in (False, True):
                if candidate:
                    for name in ("vault.backup", "vault.restore"):
                        self.doc["methods"].append({"name": name})
                        self.rows.append({"kind": "rpc", "handler": name})
                for name, data in (
                    ("apps/shared/src/gateway-contract.openrpc.json", self.doc),
                    ("tests/hermes_cli/serve_handler_ledger.json", self.rows),
                    ("hermes_cli/data/plugin_api.json", self.plugin),
                ):
                    path = root / name
                    path.parent.mkdir(parents=True, exist_ok=True)
                    path.write_text(json.dumps(data), encoding="utf-8")
                with patch.dict(os.environ, HERMES_HOME=home), redirect_stdout(io.StringIO()) as out:
                    self.assertEqual(probe.main(root), 1 if candidate else 0)
                self.assertIn("recovery blocked", out.getvalue())
                self.assertIn("general ZIP may include the vault key", out.getvalue())
                self.assertIn("independent recovery key unverified", out.getvalue())
                clue = "candidate" if candidate else "no_candidate"
                self.assertIn(f"export={clue}, restore={clue}", out.getvalue())
                self.assertIn("source_policy=no_candidate, source_preservation=unverified", out.getvalue())
                self.assertIn("wrong-key rejection", out.getvalue())
                self.assertNotIn("synthetic", out.getvalue())
                self.assertEqual(set(Path(home).rglob("*")), {original, registry.parent, registry})
                self.assertEqual(original.read_bytes(), b"synthetic vault marker")
                self.assertEqual(registry.read_bytes(), history)
                for path, identity in before.items():
                    self.assertEqual((path.stat().st_ino, path.stat().st_mtime_ns), identity)

    def test_missing_ledger_entry_is_incomplete(self):
        self.rows = [row for row in self.rows if row["handler"] != "vault.sources"]
        self.assertEqual(self.status(), "incomplete")

    def test_missing_checkout_fails_without_disclosing_path(self):
        with tempfile.TemporaryDirectory() as folder, redirect_stdout(io.StringIO()) as out:
            self.assertEqual(probe.main(Path(folder)), 1)
            self.assertEqual(len(out.getvalue().splitlines()), 1)
            self.assertIn("FAIL public schema scan: AC06 recovery blocked (incomplete)", out.getvalue())
            self.assertIn("export=unknown, restore=unknown", out.getvalue())
            self.assertNotIn(folder, out.getvalue())


if __name__ == "__main__":
    unittest.main()
