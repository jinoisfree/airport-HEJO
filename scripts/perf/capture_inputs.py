"""T19F synthetic preflight: python3 -IB capture_inputs.py < packet.json

The 19E plan binds a shared release profile and per-commit output fingerprints.
Each sealed raw row carries capture metadata. Paths and machine identifiers are
digests only. Spans use absolute half-open milliseconds on the trace clock.
See test_capture_inputs.packet for the offline schema. Nothing here verifies a
physical machine, process, access boundary, approval or performance target.
"""
import json
from pathlib import Path
import re
import sys

if __name__ == "__main__" and sys.flags.isolated:
    # -I omits the script directory. Resolve the adjacent 19E module, never the caller's cwd.
    sys.path.insert(0, str(Path(__file__).resolve().parent))

import perfkit
from perfkit import require


CHANNELS = {"process", "trace", "ax", "frames", "audit"}
BOUNDARIES = {"home", "hermes_home", "settings", "keychain", "device", "sync",
              "input", "updater", "services", "credentials", "network", "session"}
INCIDENTS = ("unexpected_files", "unexpected_processes", "unexpected_connections",
             "permission_prompts", "unexpected_access")


def fingerprint(value):
    return isinstance(value, str) and re.fullmatch("[0-9a-f]{64}", value) is not None


def isolation(evidence):
    require(isinstance(evidence, dict), "isolation")
    require(evidence.get("markers") == {"inside": "read", "outside": "denied"}, "isolation")
    areas = evidence.get("separated")
    require(isinstance(areas, list) and len(areas) == len(BOUNDARIES)
            and set(areas) == BOUNDARIES, "isolation")
    require(all(fingerprint(evidence.get(k)) for k in ("before", "after")), "isolation")
    # Missing incident lists must never be interpreted as zero incidents.
    require(all(evidence.get(k) == [] for k in INCIDENTS), "isolation")


def observations(capture, row, output):
    target = capture.get("target")
    require(isinstance(target, dict) and isinstance(output, dict), "target")
    for key in ("binary", "path"):
        require(fingerprint(output.get(key)) and target.get(key) == output[key], "target")
    for key in ("pid", "window"):
        require(type(target.get(key)) is int and target[key] > 0, "target")

    records = capture.get("observed")
    require(isinstance(records, dict) and set(records) == CHANNELS, "observation")
    for record in records.values():
        observed = record.get("target")
        require(observed == target and all(type(observed[k]) is int for k in ("pid", "window")),
                "target")
        cursor = row["start"]
        spans = record.get("spans")
        require(isinstance(spans, list) and spans, "observation")
        for start, end in spans:
            require(type(start) is int and type(end) is int
                    and start == cursor and start < end <= row["end"], "observation")
            cursor = end
        require(cursor == row["end"], "observation")


def check_row(plan, row):
    capture = row.get("capture")
    require(isinstance(capture, dict), "capture")
    require(capture.get("synthetic") is True, "provenance")
    place = plan.get("place", "remote")
    hardware = {"local": "mac", "remote": "macbook"}.get(place)
    require(hardware is not None, "diagnostic")
    required = {"scope": "whole_app", "entry": "application", "hardware": hardware,
                "observer": "external", "prepare": place, "execution": place}
    require(all(capture.get(k) == v for k, v in required.items()), "diagnostic")
    if "place" in plan:
        require(row.get("place") == place, "identity")
    require(capture.get("clean") is True and capture.get("source") == row["commit"], "source")
    require(capture.get("fixture") == plan["fixture"], "fixture")
    environment = plan["environment"]
    require(capture.get("environment") == environment and
            all(fingerprint(environment.get(k)) for k in ("machine", "build", "server", "collector")),
            "environment")

    profile = plan.get("profile")
    require(isinstance(profile, dict) and profile == capture.get("profile"), "profile")
    require(profile.get("configuration") == "release" and profile.get("optimization") in ("-O", "-Osize")
            and isinstance(profile.get("bundle"), str) and profile["bundle"].strip()
            and profile["bundle"].strip().lower() != "app.hejo.hejo"
            and all(fingerprint(profile.get(k)) for k in ("toolchain", "resources", "dependencies")),
            "profile")
    activation = "background" if row["scene"] == "background" else "front"
    require(capture.get("activation") == activation and capture.get("occluded") is False
            and capture.get("marker_visible") is True, "visibility")
    isolation(capture.get("isolation"))
    observations(capture, row, plan["outputs"].get(row["commit"]))


def check(data):
    """Reject incomplete capture declarations before 19E can compute paired differences."""
    try:
        require(data.get("scope", "synthetic") == "synthetic", "provenance")
        plan = data["plan"]
        require("sampling" in plan and "tick_offsets" in plan, "sampling")
        for record in data["runs"]:
            check_row(plan, perfkit.read_raw(record))
        if "final" in plan and data["runs"]:
            outputs = plan["outputs"]
            require(outputs[perfkit.BASE]["path"] != outputs[plan["final"]]["path"], "target")
        result = perfkit.analyze(data)
        return dict(result, scope="synthetic")
    except perfkit.Incomplete as error:
        return dict(status="hold", reasons=[str(error)])
    except (KeyError, TypeError, ValueError, AttributeError, OverflowError, RecursionError):
        return dict(status="hold", reasons=["invalid_capture"])


def main():
    try:
        result = check(perfkit.read_packet(sys.stdin))
        print(json.dumps(result, allow_nan=False))
    except (ValueError, OverflowError, RecursionError):
        print('{"status":"hold","reasons":["invalid_input"]}')
        return 1
    return int(result["status"] == "hold")


if __name__ == "__main__":
    sys.exit(main())
