"""재인증 후보 탐색의 회귀 시험. 실제 사용자나 Hermes 인증을 사용하지 않는다."""
import io
import sys
import tempfile
import unittest
from contextlib import redirect_stdout
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import compat_vault_auth as probe


class VaultAuthTests(unittest.TestCase):
    def setUp(self):
        rpc = ["approval.respond", "vault.unlock", "billing.step_up", "free_tier.challenge_result"]
        self.doc = {
            "methods": [{"name": name} for name in rpc],
            "components": {"schemas": {
                "ApprovalRespondParams": {"properties": {"request_id": {}, "choice": {}}},
                "VaultUnlockParams": {"properties": {"name": {}, "password": {}}},
            }},
        }
        self.rows = [{"kind": "rpc", "handler": name} for name in rpc]
        self.rows.extend({"kind": "http", "handler": name} for name in probe.SESSION_ROUTES)
        self.plugin = {"groups": [{"entries": ["hermes_cli.dashboard_auth"]}]}

    def status(self):
        return probe.review_status(self.doc, {"handlers": self.rows}, self.plugin)

    def test_login_ws_ticket_and_ordinary_approval_are_insufficient(self):
        self.assertEqual(self.status(), "no_candidate")
        self.rows = [r for r in self.rows if r["handler"] != "POST /auth/password-login"]
        self.assertEqual(self.status(), "incomplete")

    def test_new_channels_only_trigger_review(self):
        self.doc["x-canonical-methods"] = [{"name": "vault.reauthenticate"}]
        self.assertEqual(self.status(), "review")
        del self.doc["x-canonical-methods"]
        self.rows.append({"kind": "http", "handler": "POST /api/auth/verify"})
        self.assertEqual(self.status(), "review")
        self.rows.pop()
        self.plugin["groups"][0]["entries"].append("hermes_cli.dashboard_auth:verify_proof")
        self.assertEqual(self.status(), "review")

    def test_proof_field_alone_never_grants_access(self):
        self.doc["components"]["schemas"]["ApprovalRespondParams"]["properties"]["proof"] = {}
        self.assertEqual(self.status(), "review")

    def test_pending_approval_reference_must_resolve_and_expose_nested_proof(self):
        schemas = self.doc["components"]["schemas"]
        item = {"$ref": "#/components/schemas/PendingApproval"}
        schemas["ApprovalPendingResult"] = {"properties": {"approvals": {"items": item}}}
        self.assertEqual(self.status(), "incomplete")
        fields = {"request_id": {}, "parent": item}
        schemas["PendingApproval"] = {"properties": fields}
        self.assertEqual(self.status(), "no_candidate")
        fields["decision"] = {"anyOf": [{"type": "null"}, {"properties": {"proof": {}}}]}
        self.assertEqual(self.status(), "review")

    def test_missing_checkout_does_not_print_path(self):
        with tempfile.TemporaryDirectory() as folder, redirect_stdout(io.StringIO()) as out:
            self.assertEqual(probe.main(Path(folder)), 1)
            self.assertIn("blocked (incomplete)", out.getvalue())
            self.assertNotIn(folder, out.getvalue())


if __name__ == "__main__":
    unittest.main()
