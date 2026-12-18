"""Read the official gateway-contract.openrpc.json on stdin without executing Hermes.

Check the reviewed in-app binding and transport only. A match never
authorizes an external browser or dispatches a request.
"""

import json
import sys


def in_app_preview(doc):
    def ref(name):
        return {"$ref": "#/components/schemas/" + name}

    def request(group, method, params, result):
        entry, = [m for m in doc[group] if m["name"] == method]
        return (entry["params"] == [{"name": "params", "schema": ref(params)}]
                and entry["result"]["schema"] == ref(result))

    def fields(schema, expected, required):
        return (schema["additionalProperties"] is False
                and set(schema["properties"]) == expected
                and set(schema["required"]) == required)

    try:
        schemas = doc["components"]["schemas"]
        fill = schemas["VaultPreviewFillParams"]
        act = schemas["PreviewActRequestParams"]
        vault = schemas["PreviewVaultOperation"]
        # The target is a renderer-issued capability, not a CDP targetId.
        return (
            request("methods", "vault.preview.fill", "VaultPreviewFillParams", "VaultPreviewFillResult")
            and fields(fill, {"profile", "handle", "target"}, {"handle", "target"})
            and all(fill["properties"][name]["type"] == "string" for name in ("handle", "target"))
            and "renderer minted for one in-app browser tab" in fill["description"]
            and fields(schemas["VaultPreviewFillResult"],
                       {"success", "filled_fields", "origin", "error", "error_type"}, {"success"})
            and request("x-server-requests", "preview.act", "PreviewActRequestParams", "ValueResult")
            and act["properties"]["vault"]["anyOf"] == [ref("PreviewVaultOperation"), {"type": "null"}]
            and fields(vault, {"operation", "target", "expression"}, {"operation"})
            and all(vault["properties"][name]["anyOf"] == [{"type": "string"}, {"type": "null"}]
                    for name in ("target", "expression"))
            and set(vault["properties"]["operation"]["enum"]) == {"open", "evaluate", "close"}
        )
    except (KeyError, ValueError, TypeError):
        return False


if __name__ == "__main__":
    try:
        known = in_app_preview(json.load(sys.stdin))
    except (ValueError, OSError):
        known = False
    if not known:
        sys.exit("AC04 blocked: unrecognized preview contract, review required")
    print("AC04 blocked: renderer-issued in-app target, internal evaluate transport")
