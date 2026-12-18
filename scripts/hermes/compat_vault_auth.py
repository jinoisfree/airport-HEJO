"""임시 Hermes 복제본에서 AC03 재검토 단서를 찾는다. Hermes를 실행하지 않는다.

이름과 스키마의 변화는 재검토 단서로만 쓴다. 특정 사용자·세션·요청에
결속한 재인증과 한 번만 소비되는 동작은 별도의 실제 시험이 필요하다.
"""
from __future__ import annotations

import json
import re
import sys
from pathlib import Path


# 로그인·세션 갱신·WS 연결과 결제 범위 인증은 Vault 요청 증명이 아니다.
SESSION_ROUTES = {
    "GET /api/auth/me", "GET /api/auth/providers", "GET /auth/callback",
    "GET /auth/login", "GET /auth/native/authorize", "POST /api/auth/ws-ticket",
    "POST /auth/logout", "POST /auth/native/refresh", "POST /auth/native/token",
    "POST /auth/password-login",
}
OTHER_SCOPES = {"billing.step_up", "free_tier.challenge_result"}
HINT = re.compile(
    r"re[._-]?auth|step[._-]?up|proof|challenge|webauthn|attest|(^|[./])auth[./]",
    re.IGNORECASE,
)


def review_status(doc, ledger, plugin_api):
    methods = {m["name"] for key in ("methods", "x-canonical-methods") for m in doc.get(key, [])}
    rows = ledger["handlers"] if isinstance(ledger, dict) else ledger
    rpc = {row["handler"] for row in rows if row["kind"] == "rpc"}
    http = {row["handler"] for row in rows if row["kind"] == "http"}
    entries = {entry for group in plugin_api["groups"] for entry in group["entries"]}
    if not (SESSION_ROUTES <= http and "hermes_cli.dashboard_auth" in entries
            and {"approval.respond", "vault.unlock"} <= methods & rpc):
        return "incomplete"
    prompts = {m["name"] for m in doc.get("x-server-requests", [])}
    names = (http - SESSION_ROUTES) | ((methods | rpc) - OTHER_SCOPES) | entries | prompts
    if any(HINT.search(name) for name in names):
        return "review"
    # 기존 일반 승인·관리자 해제의 인자나 결과에 증명이 추가된 경우도 확인한다.
    schemas = doc["components"]["schemas"]
    if not {"ApprovalRespondParams", "VaultUnlockParams"} <= schemas.keys():
        return "incomplete"
    # ApprovalPendingResult의 PendingApproval처럼 접두사가 다른 참조도 추적한다.
    pending = [name for name in schemas if name.startswith(("Approval", "CanonicalApproval", "Vault", "CanonicalVault"))]
    seen = set()
    while pending:
        name = pending.pop()
        if name in seen:
            continue
        seen.add(name)
        if name not in schemas:
            return "incomplete"
        if HINT.search(name):
            return "review"
        nodes = [schemas[name]]
        while nodes:
            schema = nodes.pop()
            fields = schema.get("properties", {})
            if any(HINT.search(key) for key in fields):
                return "review"
            if "$ref" in schema:
                prefix = "#/components/schemas/"
                if not schema["$ref"].startswith(prefix):
                    return "incomplete"
                pending.append(schema["$ref"][len(prefix):])
            nodes.extend(fields.values())
            if "items" in schema:
                nodes.append(schema["items"])
            for key in ("anyOf", "allOf", "oneOf"):
                nodes.extend(schema.get(key, []))
    return "no_candidate"


def main(src):
    def read(path):
        return json.loads((src / path).read_text(encoding="utf-8"))

    try:
        status = review_status(
            read("apps/shared/src/gateway-contract.openrpc.json"),
            read("tests/hermes_cli/serve_handler_ledger.json"),
            read("hermes_cli/data/plugin_api.json"),
        )
    except (OSError, ValueError, KeyError, TypeError, AttributeError):
        status = "incomplete"
    result = "PASS" if status == "no_candidate" else "FAIL"
    print(f"{result} public schema scan: AC03 blocked ({status}), reauthentication and replay untested")
    return 0 if status == "no_candidate" else 1


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit("usage: compat_vault_auth.py <temporary Hermes checkout>")
    sys.exit(main(Path(sys.argv[1])))
