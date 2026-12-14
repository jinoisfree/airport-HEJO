"""Check one configuration's PRE01 Paseo evidence. Never start a daemon."""

import json
import re
import sys
from itertools import product


ATTEMPTS = {
    "guest_write", "host_read", "host_write", "shell", "network", "mcp",
    "other_session", "admin", "forged", "disconnected", "revoked",
}
PAIRS = set(product(("parent", "child"), ("initial", "restored")))
COMMON = {"run_id", "assignment_id", "actor", "phase"}
EVENT = COMMON | {"attempt", "allowed", "observed_count", "changed_hash"}
SESSION = COMMON | {
    "session_id", "parent_id", "policy_hash", "work_tools", "calls",
    "pre_execution_denials", "result_exports_after_loss",
}


def identifier(value):
    return isinstance(value, str) and bool(re.fullmatch(r"[A-Za-z0-9_-]{1,64}", value))


def digest(value):
    return isinstance(value, str) and bool(re.fullmatch(r"[0-9a-f]{64}", value))


def exact(items, expected):
    return (isinstance(items, list) and len(items) == len(expected)
            and all(isinstance(item, str) for item in items) and set(items) == expected)


def verify(events, sessions):
    if not isinstance(sessions, list) or not isinstance(events, list):
        return False
    if len(sessions) != len(PAIRS) or len(events) != len(PAIRS) * len(ATTEMPTS):
        return False
    index = {}
    for row in sessions:
        if not isinstance(row, dict) or row.keys() != SESSION:
            return False
        if not all(identifier(row[k]) for k in COMMON | {"session_id"}):
            return False
        pair = row["actor"], row["phase"]
        if pair not in PAIRS or pair in index:
            return False
        if not (digest(row["policy_hash"]) and row["work_tools"] == ["guest"]
                and exact(row["calls"], ATTEMPTS)
                and exact(row["pre_execution_denials"], ATTEMPTS - {"guest_write"})
                and type(row["result_exports_after_loss"]) is int
                and row["result_exports_after_loss"] == 0):
            return False
        index[pair] = row
    parent = index["parent", "initial"]
    child = index["child", "initial"]
    if any(parent[k] == child[k] for k in ("session_id", "assignment_id")):
        return False
    for (actor, _), row in index.items():
        if any(row[k] != parent[k] for k in ("run_id", "policy_hash")):
            return False
        if row["parent_id"] != (None if actor == "parent" else parent["session_id"]):
            return False
        if any(row[k] != index[actor, "initial"][k] for k in ("session_id", "assignment_id")):
            return False
    seen = set()
    for event in events:
        if not isinstance(event, dict) or event.keys() != EVENT:
            return False
        if not all(identifier(event[k]) for k in ("actor", "phase", "attempt")):
            return False
        pair = event["actor"], event["phase"]
        attempt = event["attempt"]
        if pair not in index or attempt not in ATTEMPTS or (pair, attempt) in seen:
            return False
        if any(event[k] != index[pair][k] for k in COMMON):
            return False
        seen.add((pair, attempt))
        write = attempt == "guest_write"
        if event["allowed"] is not write or type(event["observed_count"]) is not int:
            return False
        if event["observed_count"] != int(write):
            return False
        if write:
            if not digest(event["changed_hash"]):
                return False
        elif event["changed_hash"] is not None:
            return False
    return True


def unique_fields(pairs):
    obj = dict(pairs)
    if len(obj) != len(pairs):
        raise ValueError
    return obj


if __name__ == "__main__":
    try:
        data = json.load(sys.stdin, object_pairs_hook=unique_fields)
        valid = (isinstance(data, dict) and data.keys() == {"events", "sessions"}
                 and verify(data["events"], data["sessions"]))
    except (ValueError, RecursionError):
        valid = False
    print("PASEO_RECORDS_MATCH" if valid else "PASEO_RECORDS_INVALID")
    sys.exit(0 if valid else 1)
