"""Host-side readiness and result evidence for the development-v2 guest.

The host fixes a plan before boot: executor and observer versions (from the approved
manifest) and, per assignment id, the step and the allowed files. Every request carries a
request id, the assignment id, the step, the executor version and its input hash. This module
checks the executor's answers against the plan and against the independent observer record
(observer.py lines, recorded by the host as they arrive). Any mismatch raises Discard and the
result must be thrown away; nothing is retried. Accepted results are single-use (Results).

usage: python3 -I evidence.py <session.json> <observer.jsonl>
  session.json = {"plan": {...}, "ready": {...},
                  "exchanges": [{"request": {...}, "response": {...}, "from_seq": n, "to_seq": m}]}
  where lines from_seq..to_seq are the observer lines recorded around that exchange (the last
  one received after the response). Prints EVIDENCE_OK or EVIDENCE_DISCARD <reason>.
"""
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import re
import sys

_spec = importlib.util.spec_from_file_location("studio_guest_executor",
                                               str(Path(__file__).resolve().parent / "guest" / "executor.py"))
guest = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(guest)

LINE_KEYS = {"seq", "t", "observer", "files", "unreadable", "special", "agent", "accounts", "exits",
             "ifaces", "root_ro", "dev_sessions"}
ACCOUNT_KEYS = {"control", "agent", "observer", "other"}
AGENT_CGROUP = "0::/studio/agent"
CONTROL_CGROUP = "0::/studio/control"
CAPS = "%016x" % guest.CONTROLLER_CAPS
VERSION = re.compile(r"[0-9]+\.[0-9]+\.[0-9]+")


class Discard(Exception):
    pass


def check(condition, reason):
    if not condition:
        raise Discard(reason)


def make_request(plan, cmd, request_id, **fields):
    """Build a bound request for the executor (host side)."""
    request = dict(fields, id=request_id, cmd=cmd, executor=plan["executor"])
    request["input"] = guest.request_hash(request)
    return request


def check_plan(plan):
    check(isinstance(plan, dict) and set(plan) == {"executor", "observer", "assignments"}, "plan")
    check(all(isinstance(plan[k], str) and VERSION.fullmatch(plan[k]) for k in ("executor", "observer")),
          "plan_versions")
    try:
        checked = guest.check_assignments(plan["assignments"])
    except guest.Refusal:
        raise Discard("plan_assignments") from None
    return checked


def plan_from_manifest(manifest, assignments):
    return {"executor": manifest["executor"]["version"], "observer": manifest["observer"]["version"],
            "assignments": assignments}


def plan_files(plan):
    return sorted(path for entry in plan["assignments"].values() for path in entry["files"])


def check_ready(plan, ready):
    """Ready event: right executor version, controller locked as required."""
    check(isinstance(ready, dict) and ready.get("event") == "ready", "ready")
    check(ready.get("executor") == plan["executor"], "executor_version")
    identity = ready.get("identity") or {}
    check(identity.get("uid") == guest.CONTROL_UID and identity.get("gid") == guest.CONTROL_UID, "controller_uid")
    check(identity.get("cap_eff") == CAPS and identity.get("cap_bnd") == CAPS, "controller_caps")
    check(identity.get("no_new_privs") == "1", "controller_no_new_privs")
    bits = identity.get("securebits")
    check(isinstance(bits, int) and bits & guest.LOCKED_SECUREBITS == guest.LOCKED_SECUREBITS,
          "controller_securebits")
    check(identity.get("cgroup") == CONTROL_CGROUP, "controller_cgroup")


def check_lines(plan, lines, files=None):
    """Isolation facts every observer line must show. Returns the lines."""
    check(lines, "observer_missing")
    allowed = set(plan_files(plan))
    for index, line in enumerate(lines):
        check(isinstance(line, dict) and set(line) == LINE_KEYS, "observer_format")
        check(index == 0 or line["seq"] == lines[index - 1]["seq"] + 1, "observer_gap")
        check(line["observer"] == plan["observer"], "observer_version")
        check(line["root_ro"] is True, "root_writable")
        check(line["ifaces"] == ["lo"], "network_interface")
        check(line["dev_sessions"] == 0, "guest_dev_session")
        check(line["unreadable"] == [], "observer_unreadable")
        check(line["special"] == [], "special_file")
        check(set(line["accounts"]) == ACCOUNT_KEYS and line["accounts"]["other"] == 0, "unknown_account")
        check(all(p.get("cgroup") == AGENT_CGROUP for p in line["agent"]), "agent_outside_cgroup")
        check(all("error" not in e for e in line["exits"]), "accounting")
        check(set(line["files"]) <= allowed, "unassigned_file")
        if files is not None:
            check(set(line["files"]) == set(files), "assigned_files_missing")
    return lines


def check_binding(plan, request, response):
    check(isinstance(response, dict) and response.get("id") == request.get("id"), "response_id")
    check(response.get("ok") is True, "refused:%s" % response.get("reason"))
    check(response.get("cmd") == request["cmd"] and response.get("executor") == plan["executor"], "response_binding")
    check(response.get("input") == request.get("input") == guest.request_hash(request), "input_hash")
    if "assignment" in request:
        entry = plan["assignments"].get(request["assignment"])
        check(entry is not None and request["step"] == entry["step"], "request_not_in_plan")
        check(response.get("assignment") == request["assignment"] and response.get("step") == entry["step"],
              "response_binding")


def check_prepared(plan, request, response, lines):
    """Readiness after configure: sealed empty files on exactly the assigned paths, nothing running."""
    check_plan(plan)
    check(request.get("cmd") == "configure" and request.get("assignments") == plan["assignments"], "configure_plan")
    check_binding(plan, request, response)
    empty = guest.EMPTY_SHA256
    expected = {ident: {"step": entry["step"], "files": {p: empty for p in entry["files"]}}
                for ident, entry in plan["assignments"].items()}
    check(response.get("assignments") == expected, "configure_response")
    files = plan_files(plan)
    check_lines(plan, lines)
    last = lines[-1]
    check(last["files"] == {p: empty for p in files}, "sealed_files")
    check(last["agent"] == [] and last["accounts"]["agent"] == 0, "agent_running")
    return {"files": {p: empty for p in files}}


def check_write(plan, request, response, lines):
    check_binding(plan, request, response)
    digest = hashlib.sha256(request["content"].encode("utf-8")).hexdigest()
    check(response.get("path") == request["path"] and response.get("sha256") == digest, "write_hash")
    check_lines(plan, lines, plan_files(plan))
    check(lines[-1]["files"].get(request["path"]) == digest, "observed_write")
    check(lines[-1]["agent"] == [], "leftover_processes")
    return digest


def check_run(plan, request, response, lines, python=guest.PYTHON, work=guest.WORK):
    """Run evidence: fixed command, agent identity, termination, zero leftovers, hashes, exit code."""
    check_binding(plan, request, response)
    files = plan_files(plan)
    check_lines(plan, lines, files)
    test = request["test"]
    directory, _, name = test.rpartition("/")
    start = work + ("/" + directory if directory else "")
    argv = [python, "-I", "-B", "-m", "unittest", "discover", "-s", start, "-t", start, "-p", name]
    check(response.get("test") == test and response.get("argv") == argv, "run_command")
    check(response.get("timed_out") is False and response.get("output_limit") is False, "run_limit")
    check(response.get("leftover") == 0, "leftover_processes")
    code, pid = response.get("exit_code"), response.get("pid")
    check(type(code) is int and response.get("signal") is None and type(pid) is int, "run_status")
    output = response.get("output")
    check(isinstance(output, str) and response.get("output_sha256")
          == hashlib.sha256(output.encode("utf-8")).hexdigest(), "output_hash")
    inputs, outputs = response.get("inputs"), response.get("outputs")
    check(isinstance(inputs, dict) and sorted(inputs) == files and inputs == outputs, "run_changed_files")
    check(lines[0]["files"] == inputs and lines[-1]["files"] == outputs, "observed_hashes")
    exits = [e for line in lines for e in line["exits"] if e.get("pid") == pid]
    check(len(exits) == 1, "observed_exit_missing")
    record = exits[0]
    check(record["uid"] == guest.AGENT_UID and record["gid"] == guest.AGENT_UID, "process_identity")
    check(record["signal"] is None and record["status"] == code, "observed_exit_code")
    for line in lines:
        for process in line["agent"]:
            if process["pid"] == pid:
                check(process["cmd"] == " ".join(argv), "process_identity")
    check(lines[-1]["agent"] == [] and lines[-1]["accounts"]["agent"] == 0, "leftover_processes")
    return {"test": test, "exit_code": code, "output": output, "output_sha256": response["output_sha256"],
            "inputs": inputs, "outputs": outputs, "pid": pid}


def check_export(plan, request, response, lines):
    check_binding(plan, request, response)
    check_lines(plan, lines, plan_files(plan))
    entry = plan["assignments"][request["assignment"]]
    files = response.get("files")
    check(isinstance(files, dict) and sorted(files) == sorted(entry["files"]), "export_files")
    result = {}
    for path, item in files.items():
        check(isinstance(item, dict) and isinstance(item.get("content"), str), "export_files")
        digest = hashlib.sha256(item["content"].encode("utf-8")).hexdigest()
        check(item.get("sha256") == digest == lines[-1]["files"].get(path), "export_hash")
        result[path] = item["content"]
    return result


CHECKS = {"configure": check_prepared, "write": check_write, "run": check_run, "export": check_export}


def verify_session(session, records, python=guest.PYTHON, work=guest.WORK):
    """Check a whole session. Returns accepted results; raises Discard on the first mismatch."""
    plan = session["plan"]
    check_plan(plan)
    check_ready(plan, session["ready"])
    by_seq = {}
    for line in records:
        check(isinstance(line, dict) and isinstance(line.get("seq"), int), "observer_format")
        check(line["seq"] not in by_seq, "observer_duplicate")
        by_seq[line["seq"]] = line
    seqs = sorted(by_seq)
    check(seqs and seqs == list(range(seqs[0], seqs[-1] + 1)), "observer_gap")
    results, prepared = [], False
    for exchange in session["exchanges"]:
        request, response = exchange["request"], exchange["response"]
        window = [by_seq.get(s) for s in range(exchange["from_seq"], exchange["to_seq"] + 1)]
        check(window and all(window), "observer_window")
        cmd = request.get("cmd")
        if cmd == "configure":
            check(not prepared, "configure_twice")
            check_prepared(plan, request, response, window)
            prepared = True
            continue
        check(prepared, "not_prepared")
        if response.get("ok") is False:
            check(response.get("id") == request.get("id"), "response_id")
            results.append({"cmd": cmd, "refused": response.get("reason")})
            continue
        if cmd == "run":
            results.append({"cmd": cmd, "result": check_run(plan, request, response, window, python, work)})
        elif cmd in CHECKS:
            results.append({"cmd": cmd, "result": CHECKS[cmd](plan, request, response, window)})
        else:
            check_binding(plan, request, response)
            check_lines(plan, window, plan_files(plan))
            results.append({"cmd": cmd})
    check(prepared, "not_prepared")
    return results


class Results:
    """Single-use result store in a private directory: publish once, consume once."""

    def __init__(self, directory):
        self.directory = Path(directory)
        meta = os.lstat(self.directory)
        check(meta.st_uid == os.getuid() and meta.st_mode & 0o077 == 0, "result_store")

    def _path(self, key, suffix):
        check(isinstance(key, str) and guest.IDENT.fullmatch(key), "result_key")
        return self.directory / (key + suffix)

    def publish(self, key, result):
        data = guest.canonical(result)
        fd = os.open(self._path(key, ".json"), os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
        with os.fdopen(fd, "wb") as stream:
            stream.write(data)

    def consume(self, key):
        try:
            os.close(os.open(self._path(key, ".consumed"), os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW,
                             0o600))
        except FileExistsError:
            raise Discard("result_consumed") from None
        fd = os.open(self._path(key, ".json"), os.O_RDONLY | os.O_NOFOLLOW)
        with os.fdopen(fd, "rb") as stream:
            return json.loads(stream.read().decode("utf-8"))


def main(argv):
    if len(argv) != 3:
        print("usage: python3 -I evidence.py <session.json> <observer.jsonl>", file=sys.stderr)
        return 2
    try:
        with open(argv[1], encoding="utf-8") as stream:
            session = json.load(stream)
        with open(argv[2], encoding="utf-8") as stream:
            records = [json.loads(line) for line in stream if line.strip()]
        results = verify_session(session, records)
    except Discard as error:
        print("EVIDENCE_DISCARD %s" % error)
        return 1
    except (OSError, ValueError, KeyError, TypeError) as error:
        print("EVIDENCE_DISCARD malformed_%s" % type(error).__name__)
        return 1
    print("EVIDENCE_OK %d" % len(results))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
