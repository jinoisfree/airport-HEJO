"""Classify cleanup candidates from trusted, isolated trial evidence on stdin.

The input object contains `run`, `before`, `after`, and `created`. A trusted
collector supplies complete snapshots with `scope` (unique per sandbox lifetime),
`sequence`, `complete`, `files`, and `processes`. File keys are relative paths.
Their records contain `identity` (stable across renames, unique per file lifetime),
`kind` (regular, directory, symlink, special), `links`, and `use`. Process keys
are decimal PIDs, with `start` (kernel start time in the sandbox) and `use`.
Use is scratch, shared, recovery, unintegrated, evidence, operational, personal,
or unknown. The inventory includes parent directories so their use can protect
descendants. Scratch use must be positively established by the collector.
An existing directory keeps the protection of its previous ancestry when moved.

The trusted creation record contains `run`, `scope`, `from_sequence`,
`to_sequence`, `files` (path to identity), and `processes` (PID to start time).
Entries identify creation by this run within the two snapshot boundaries. A new
path, a content hash, and a PID alone cannot establish creation or ownership.

Run with `python3 -IB scripts/studio/environment/cleanup_candidates.py` and
provide the JSON document on stdin. The report is written to stdout only.
Classification uses supplied observations, with no live host or guest access.
The report is an inventory, with no deletion or termination authority.
"""

import argparse
from collections import Counter
import json
import re
import sys
import unicodedata


USES = {
    "scratch", "shared", "recovery", "unintegrated", "evidence", "operational", "personal", "unknown"
}
FILE_KINDS = {"regular", "directory", "symlink", "special"}
PID = re.compile(r"[1-9][0-9]*")


class InvalidEvidence(ValueError):
    pass


def require(condition, reason):
    if not condition:
        raise InvalidEvidence(reason)


def has_keys(record, keys):
    return isinstance(record, dict) and record.keys() == keys


def is_text(value):
    return isinstance(value, str) and bool(value.strip())


def is_number(value):
    return type(value) is int and value >= 0


def canonical_path(path):
    require(is_text(path) and "\\" not in path and not any(ord(char) < 32 or ord(char) == 127 for char in path),
            "file-path")
    require(all(part not in {"", ".", ".."} for part in path.split("/")), "file-path")
    return unicodedata.normalize("NFC", path.casefold())


def check_snapshot(snapshot):
    require(has_keys(snapshot, {"scope", "sequence", "complete", "files", "processes"}), "snapshot-format")
    require(snapshot["complete"] is True, "snapshot-incomplete")
    require(is_text(snapshot["scope"]) and is_number(snapshot["sequence"]), "snapshot-binding")
    require(isinstance(snapshot["files"], dict) and isinstance(snapshot["processes"], dict), "snapshot-inventory")

    paths = set()
    for path, record in snapshot["files"].items():
        canonical = canonical_path(path)
        require(canonical not in paths, "file-path-alias")
        paths.add(canonical)
        require(has_keys(record, {"identity", "kind", "links", "use"}), "file-record")
        require(is_text(record["identity"]) and is_text(record["kind"]) and record["kind"] in FILE_KINDS,
                "file-identity")
        require(is_number(record["links"]) and is_text(record["use"]) and record["use"] in USES, "file-use")

    for pid, record in snapshot["processes"].items():
        require(isinstance(pid, str) and PID.fullmatch(pid), "process-pid")
        require(has_keys(record, {"start", "use"}), "process-record")
        require(is_number(record["start"]) and is_text(record["use"]) and record["use"] in USES, "process-use")


def check_creation(created, run, before, after):
    require(has_keys(created, {"run", "scope", "from_sequence", "to_sequence", "files", "processes"}),
            "creation-format")
    require(is_number(created["from_sequence"]) and is_number(created["to_sequence"]) and
            (created["run"], created["scope"], created["from_sequence"], created["to_sequence"]) ==
            (run, before["scope"], before["sequence"], after["sequence"]), "creation-binding")
    require(isinstance(created["files"], dict) and isinstance(created["processes"], dict), "creation-inventory")
    paths = {canonical_path(path) for path in created["files"]}
    require(len(paths) == len(created["files"]), "file-path-alias")
    require(all(is_text(identity) for identity in created["files"].values()), "creation-file-identity")
    require(all(isinstance(pid, str) and PID.fullmatch(pid) and is_number(start)
                for pid, start in created["processes"].items()), "creation-process-identity")


def previous_file_identities(files):
    """Map every previous identity to whether its directory ancestry was scratch."""
    counts = Counter(record["identity"] for record in files.values())
    identities = dict.fromkeys(counts, False)
    scratch_paths = {""}
    for path, record in sorted(files.items()):
        identity = record["identity"]
        if (record["kind"] == "directory" and record["use"] == "scratch" and counts[identity] == 1 and
                path.rpartition("/")[0] in scratch_paths):
            scratch_paths.add(path)
            identities[identity] = True
    return identities


def file_decision(path, record, before, after, prior_identities, current_identities, created):
    if record["use"] != "scratch":
        return record["use"]
    prior = before.get(canonical_path(path))
    if prior is not None and prior["identity"] != record["identity"]:
        return "reused-path"
    if record["identity"] in prior_identities:
        return "preexisting-file"
    if record["kind"] != "regular":
        return "nonregular-file"
    if record["links"] != 1 or current_identities[record["identity"]] != 1:
        return "shared-file"
    parent = path.rpartition("/")[0]
    while parent:
        current = after.get(parent)
        if current is None or current["kind"] != "directory" or current["use"] != "scratch":
            return "protected-or-unverified-parent"
        identity = current["identity"]
        prior = before.get(canonical_path(parent))
        if ((prior is not None and prior["identity"] != identity) or prior_identities.get(identity) is False or
                current_identities[identity] != 1):
            return "protected-or-unverified-parent"
        parent = parent.rpartition("/")[0]
    if created != record["identity"]:
        return "unproven-creation"
    return "candidate"


def process_decision(record, before, created):
    if record["use"] != "scratch":
        return record["use"]
    if before is not None:
        return "preexisting-process" if before["start"] == record["start"] else "reused-pid"
    if created != record["start"]:
        return "unproven-creation"
    return "candidate"


def classify(evidence):
    """Report decisions for each item observed after the run, or reject the evidence."""
    require(has_keys(evidence, {"run", "before", "after", "created"}) and is_text(evidence["run"]), "run-format")
    before, after, created = (evidence[key] for key in ("before", "after", "created"))
    check_snapshot(before)
    check_snapshot(after)
    require(before["scope"] == after["scope"] and before["sequence"] < after["sequence"], "snapshot-binding")
    check_creation(created, evidence["run"], before, after)

    previous_files = {canonical_path(path): record for path, record in before["files"].items()}
    prior_identities = previous_file_identities(before["files"])
    current_identities = Counter(record["identity"] for record in after["files"].values())
    files = {path: file_decision(path, record, previous_files, after["files"], prior_identities,
                                 current_identities, created["files"].get(path))
             for path, record in after["files"].items()}
    processes = {pid: process_decision(record, before["processes"].get(pid), created["processes"].get(pid))
                 for pid, record in after["processes"].items()}
    return {"status": "classified", "files": files, "processes": processes}


def unique_keys(pairs):
    result = {}
    for key, value in pairs:
        require(key not in result, "duplicate-key")
        result[key] = value
    return result


def main():
    argparse.ArgumentParser(description="Classify isolated trial evidence from stdin without modifying it.").parse_args()
    exit_code = 0
    try:
        report = classify(json.load(sys.stdin, object_pairs_hook=unique_keys))
    except InvalidEvidence as error:
        report = {"status": "refused", "reason": str(error)}
        exit_code = 1
    except (ValueError, RecursionError):
        report = {"status": "refused", "reason": "invalid-json"}
        exit_code = 1
    print(json.dumps(report, sort_keys=True))
    return exit_code


if __name__ == "__main__":
    sys.exit(main())
