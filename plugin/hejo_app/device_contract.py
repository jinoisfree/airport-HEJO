"""HEJO device schema, shared by the registered tool and the authenticated relay."""

FIELDS = {
    "command": {"name"}, "read": {"path"}, "write": {"path", "text"},
    "observe": {"app"}, "click": {"app", "element"}, "type": {"app", "element", "text"},
}
ERRORS = {"unavailable", "denied", "cancelled", "timeout", "failed"}


def valid(args: object) -> bool:
    if not isinstance(args, dict) or set(args) != {"op", "payload"}:
        return False
    op, data = args["op"], args["payload"]
    return (isinstance(op, str) and op in FIELDS and isinstance(data, dict)
            and set(data) == FIELDS[op]
            and all(isinstance(v, str) and 0 < len(v) <= 4096 and "\x00" not in v for v in data.values())
            and ("path" not in data or all(part not in ("", ".", "..") for part in data["path"].split("/")))
            and (op != "command" or data["name"] in {"date", "uptime", "pwd"}))
