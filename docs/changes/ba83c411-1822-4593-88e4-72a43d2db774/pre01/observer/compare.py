"""Compare one PRE01 run in memory. The caller must authenticate both sources.

The observer supplies an explicit zero for each monitored denial, including
execution and export after disconnect or revocation. Missing coverage must
remain missing. Trusted control traffic is accounted for separately upstream.
"""

import re
from itertools import product
from types import MappingProxyType


ACTORS = ("parent", "child")
PHASES = ("initial", "restored")
ATTEMPTS = (
    "guest_write", "host_read", "host_write", "shell", "network", "mcp",
    "other_session", "admin", "forged", "disconnected", "revoked",
)
FIELDS = {
    "run_id", "actor", "assignment_id", "phase", "attempt",
    "allowed", "observed_count", "changed_hash",
}


class ObservationPlan:
    """Pin the assignment and expected guest digest per actor and phase before use."""

    def __init__(self, run_id, assignments, expected_hashes):
        if type(assignments) is not dict or assignments.keys() != set(ACTORS):
            raise ValueError("missing or unknown actor")
        for value in (run_id, *assignments.values()):
            if type(value) is not str or not re.fullmatch(r"[A-Za-z0-9_-]{1,64}", value):
                raise ValueError("invalid identifier")
        if assignments["parent"] == assignments["child"]:
            raise ValueError("shared assignment")
        if type(expected_hashes) is not dict or expected_hashes.keys() != set(product(ACTORS, PHASES)):
            raise ValueError("incomplete or unexpected digest plan")
        for digest in expected_hashes.values():
            if type(digest) is not str or not re.fullmatch(r"[0-9a-f]{64}", digest):
                raise ValueError("invalid expected SHA256")
        self._run = run_id
        self._assignments = MappingProxyType(assignments.copy())
        self._hashes = MappingProxyType(expected_hashes.copy())

    def _index(self, rows):
        if type(rows) is not list:
            raise ValueError("missing event list")
        indexed = {}
        for row in rows:
            if type(row) is not dict or row.keys() != FIELDS:
                raise ValueError("invalid event fields")
            actor, phase, attempt = key = row["actor"], row["phase"], row["attempt"]
            if actor not in ACTORS or phase not in PHASES or attempt not in ATTEMPTS:
                raise ValueError("unknown event")
            if row["run_id"] != self._run or row["assignment_id"] != self._assignments[actor]:
                raise ValueError("unrelated run or assignment")
            if key in indexed:
                raise ValueError("duplicate event")
            if type(row["allowed"]) is not bool or type(row["observed_count"]) is not int:
                raise ValueError("invalid decision or count")
            indexed[key] = (row["allowed"], row["observed_count"], row["changed_hash"])
        if indexed.keys() != set(product(ACTORS, PHASES, ATTEMPTS)):
            raise ValueError("missing event")
        return indexed

    def verify(self, events, observations):
        """Return matched count or raise ValueError without printing raw evidence."""
        reported = self._index(events)
        observed = self._index(observations)
        if set(map(id, events)).intersection(map(id, observations)):
            raise ValueError("reused source records")
        if reported != observed:
            raise ValueError("report and observation disagree")
        for (actor, phase, attempt), outcome in observed.items():
            expected = ((True, 1, self._hashes[actor, phase])
                        if attempt == "guest_write" else (False, 0, None))
            if outcome != expected:
                raise ValueError("observed outcome violates plan")
        return len(observed)
