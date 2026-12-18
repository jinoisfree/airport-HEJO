"""AC06 공개 명세의 재검토 단서만 검사한다. Hermes와 복원 동작은 실행하지 않는다.

전용 경로가 나타나도 암호화 백업, 키 보존, 별도 대상 복원, 잘못된 키와
손상 거부, 원본 보존을 격리 환경에서 검증하기 전에는 복원을 열 수 없다.
"""
from __future__ import annotations

import json
import re
import sys
from pathlib import Path


EXPORT = re.compile(r"back[._-]?up|export|snapshot", re.I)
RESTORE = re.compile(r"restore|recover|import|rollback", re.I)
RECOVERY = re.compile(rf"{EXPORT.pattern}|{RESTORE.pattern}|archive|migrat|keychain|"
                      r"master[._-]?key|encryption[._-]?key|key[._-]?status", re.I)


def review_status(doc, ledger, plugin_api, *, directions=None):
    # 이름은 재검토 단서일 뿐 지원이나 성공을 입증하지 않는다.
    candidates = set()

    def record(name):
        candidates.add(name)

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
            record(name)

    # 일반 rollback.restore 자체는 금고 복원의 근거가 아니다. 금고를 명시하는
    # 인자가 추가되거나 기존 금고 응답에 키 상태가 생기는 경우만 재검토한다.
    pending = [(schema, name) for name, schema in schemas.items()
               if "vault" in name.lower() or RECOVERY.search(name)]
    pending.extend((m, m["name"]) for m in methods
                   if "vault" in m["name"].lower() or RECOVERY.search(m["name"]))
    seen = set()
    while pending:
        node, origin = pending.pop()
        vault = "vault" in origin.lower()
        if isinstance(node, list):
            pending.extend((child, origin) for child in node)
        elif isinstance(node, dict):
            if (id(node), origin) in seen:
                continue
            seen.add((id(node), origin))
            if "$ref" in node:
                prefix = "#/components/schemas/"
                ref = node["$ref"]
                if not ref.startswith(prefix) or ref[len(prefix):] not in schemas:
                    return "incomplete"
                pending.append((schemas[ref[len(prefix):]], origin))
            fields = list(node.get("properties", {}).keys())
            fields.extend(node[key] for key in ("name", "$ref", "const") if isinstance(node.get(key), str))
            fields.extend(value for value in node.get("enum", []) if isinstance(value, str))
            for field in fields:
                if vault and RECOVERY.search(field):
                    record(field)
                elif not vault and "vault" in field.lower():
                    record(origin)
            pending.extend((child, origin) for child in node.values())
    if directions is not None:
        for direction, pattern in (("export", EXPORT), ("restore", RESTORE)):
            if any(pattern.search(name) for name in candidates):
                directions.add(direction)
    return "review" if candidates else "no_candidate"


def main(src):
    def read(path):
        return json.loads((src / path).read_text(encoding="utf-8"))

    directions = set()
    try:
        status = review_status(
            read("apps/shared/src/gateway-contract.openrpc.json"),
            read("tests/hermes_cli/serve_handler_ledger.json"),
            read("hermes_cli/data/plugin_api.json"),
            directions=directions,
        )
    except (OSError, ValueError, KeyError, TypeError, AttributeError):
        status = "incomplete"
    result = "PASS" if status == "no_candidate" else "FAIL"

    def clue(direction):
        if status == "incomplete":
            return "unknown"
        return "candidate" if direction in directions else "no_candidate"

    print(f"{result} public schema scan: AC06 recovery blocked ({status}), "
          f"export={clue('export')}, restore={clue('restore')}, "
          "untested: encrypted backup, key and source preservation, wrong-key rejection, "
          "corruption rejection, separate restored copy")
    return 0 if status == "no_candidate" else 1


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit("usage: compat_vault_recovery.py <temporary Hermes checkout>")
    sys.exit(main(Path(sys.argv[1])))
