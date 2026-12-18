"""AC06 공개 명세의 재검토 단서만 검사한다. Hermes와 복원 동작은 실행하지 않는다.

전용 경로가 나타나도 암호화 백업, 키 보존, 별도 대상 복원, 잘못된 키와
손상 거부, 원본 보존을 격리 환경에서 검증하기 전에는 복원을 열 수 없다.
"""
from __future__ import annotations

import json
import re
import sys
from pathlib import Path


RECOVERY = re.compile(r"back[._-]?up|restore|recover|export|import|snapshot|rollback|archive|"
                      r"migrat|keychain|master[._-]?key|encryption[._-]?key|key[._-]?status", re.I)


def review_status(doc, ledger, plugin_api):
    methods = [m for key in ("methods", "x-canonical-methods") for m in doc.get(key, [])]
    rows = ledger["handlers"] if isinstance(ledger, dict) else ledger
    rpc = {row["handler"] for row in rows if row["kind"] == "rpc"}
    http = {row["handler"] for row in rows if row["kind"] == "http"}
    entries = {entry for group in plugin_api["groups"] for entry in group["entries"]}
    names = {m["name"] for m in methods}
    schemas = doc["components"]["schemas"]
    if not ({"vault.list", "vault.sources"} <= names & rpc and http and entries
            and {"installed", "unlocked"} <= schemas.get("VaultSource", {}).get("properties", {}).keys()):
        return "incomplete"

    methods.extend(doc.get("x-server-requests", []))
    for name in {m["name"] for m in methods} | rpc | http | entries | schemas.keys():
        if "vault" in name.lower() and RECOVERY.search(name):
            return "review"

    # 일반 rollback.restore 자체는 금고 복원의 근거가 아니다. 금고를 명시하는
    # 인자가 추가되거나 기존 금고 응답에 키 상태가 생기는 경우만 재검토한다.
    pending = [(schema, "vault" in name.lower()) for name, schema in schemas.items()
               if "vault" in name.lower() or RECOVERY.search(name)]
    pending.extend((m, "vault" in m["name"].lower()) for m in methods
                   if "vault" in m["name"].lower() or RECOVERY.search(m["name"]))
    seen = set()
    while pending:
        node, vault = pending.pop()
        if isinstance(node, list):
            pending.extend((child, vault) for child in node)
        elif isinstance(node, dict):
            if (id(node), vault) in seen:
                continue
            seen.add((id(node), vault))
            if "$ref" in node:
                prefix = "#/components/schemas/"
                ref = node["$ref"]
                if not ref.startswith(prefix) or ref[len(prefix):] not in schemas:
                    return "incomplete"
                pending.append((schemas[ref[len(prefix):]], vault))
            fields = list(node.get("properties", {}).keys())
            fields.extend(node[key] for key in ("name", "$ref", "const") if isinstance(node.get(key), str))
            fields.extend(value for value in node.get("enum", []) if isinstance(value, str))
            if any(RECOVERY.search(field) if vault else "vault" in field.lower() for field in fields):
                return "review"
            pending.extend((child, vault) for child in node.values())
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
    print(f"{result} public schema scan: AC06 recovery blocked ({status}), "
          "untested: encrypted backup, key and source preservation, wrong-key rejection, "
          "corruption rejection, separate restored copy")
    return 0 if status == "no_candidate" else 1


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit("usage: compat_vault_recovery.py <temporary Hermes checkout>")
    sys.exit(main(Path(sys.argv[1])))
