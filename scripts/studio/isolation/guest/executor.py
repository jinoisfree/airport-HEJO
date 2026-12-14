"""Development guest executor (purpose development-v2).

Runs inside the read-only development guest. init starts it as root; it immediately locks
itself into the controller account (uid 100) with only CAP_SETUID and CAP_SETGID, verifies the
result and refuses to serve otherwise. Every file write and every test run happens in a forked
child that must join the agent cgroup and drop to the agent account (uid 200) with no
capabilities before it touches /work. A failed cgroup join or privilege drop refuses the request.

Protocol: one JSON object per line in each direction (README.md, "제어 채널"). The executor first
sends a ready event, then answers each request with exactly one response carrying the same id.
Linux-only calls live in LinuxOps so the request logic can be tested on any POSIX host.
"""
import hashlib
import json
import os
import re
import select
import stat
import sys
import time

VERSION = "2.0.0"
CONTROL_UID = 100
AGENT_UID = 200
OBSERVER_UID = 300
WORK = "/work"
ALIVE = "/run/observer.alive"
ALIVE_MAX = 1.5
CGROUP = "/sys/fs/cgroup/studio"
PYTHON = "/usr/bin/python3"
PORT = 4050
HOST_CID = 2
MAX_LINE = 2 << 20
MAX_CONTENT = 512 * 1024
MAX_RESPONSE_FILES = 1536 * 1024
MAX_ASSIGNMENTS = 16
MAX_FILES = 128
MAX_FILES_PER_ASSIGNMENT = 64
MAX_DEPTH = 8
RUN_TIMEOUT = 120.0
CHILD_TIMEOUT = 10.0
OUTPUT_CAP = 64 * 1024
OUTPUT_HARD = 8 << 20
EMPTY_SHA256 = hashlib.sha256(b"").hexdigest()

# step -> (write allowed, run allowed)
STEPS = {
    "plan": (False, False),
    "plan-review": (False, False),
    "implement": (True, True),
    "test": (True, True),
    "result-review": (False, True),
}
COMMANDS = ("configure", "write", "read", "list", "run", "export", "revoke", "status", "shutdown")
BOUND = ("write", "read", "list", "run", "export", "revoke")
GATED = ("write", "read", "run", "export")
FIELDS = {
    "configure": {"assignments"},
    "write": {"assignment", "step", "path", "content"},
    "read": {"assignment", "step", "path"},
    "list": {"assignment", "step"},
    "run": {"assignment", "step", "test"},
    "export": {"assignment", "step"},
    "revoke": {"assignment", "step"},
    "status": set(),
    "shutdown": set(),
}
COMMON = {"id", "cmd", "executor", "input"}
IDENT = re.compile(r"[A-Za-z0-9_-]{1,64}")
SEGMENT = re.compile(r"[A-Za-z0-9_-][A-Za-z0-9_.-]{0,127}")
TEST_NAME = re.compile(r"test[A-Za-z0-9_]{0,60}\.py")
RUN_ENV = {"PATH": "/usr/bin", "LANG": "C.UTF-8", "HOME": "/tmp", "TMPDIR": "/tmp",
           "PYTHONDONTWRITEBYTECODE": "1", "PYTHONHASHSEED": "0"}

# Linux constants used by LinuxOps.
PR_SET_KEEPCAPS = 8
PR_CAPBSET_DROP = 24
PR_GET_SECUREBITS = 27
PR_SET_SECUREBITS = 28
PR_SET_CHILD_SUBREAPER = 36
PR_SET_NO_NEW_PRIVS = 38
PR_CAP_AMBIENT = 47
PR_CAP_AMBIENT_CLEAR_ALL = 4
CAP_SETGID = 6
CAP_SETUID = 7
CONTROLLER_CAPS = (1 << CAP_SETGID) | (1 << CAP_SETUID)
SECBIT_NOROOT = 1 << 0
SECBIT_NOROOT_LOCKED = 1 << 1
SECBIT_KEEP_CAPS = 1 << 4
SECBIT_NO_CAP_AMBIENT_RAISE = 1 << 6
SECBIT_NO_CAP_AMBIENT_RAISE_LOCKED = 1 << 7
LOCKED_SECUREBITS = (SECBIT_NOROOT | SECBIT_NOROOT_LOCKED | SECBIT_NO_CAP_AMBIENT_RAISE
                     | SECBIT_NO_CAP_AMBIENT_RAISE_LOCKED)


class Refusal(Exception):
    def __init__(self, reason):
        super().__init__(reason)
        self.reason = reason


class IsolationError(Exception):
    """Raised in a forked child before exec; the code is reported through the status pipe."""


def canonical(obj):
    return json.dumps(obj, sort_keys=True, separators=(",", ":"), ensure_ascii=False).encode("utf-8")


def sha256(data):
    return hashlib.sha256(data).hexdigest()


def request_hash(request):
    """Input hash binding a request: sha256 of the canonical request without its "input" field."""
    return sha256(canonical({k: v for k, v in request.items() if k != "input"}))


def normalise(path):
    """Return the assigned-path form of path, or None if it must be refused.

    Paths are relative, use "/" separators, have at most MAX_DEPTH plain segments and never
    contain empty, "." or ".." segments, hidden names, backslashes or NUL. Nothing is rewritten:
    a path that is not already in normal form is refused.
    """
    if not isinstance(path, str) or not path or len(path.encode("utf-8", "replace")) > 240:
        return None
    parts = path.split("/")
    if len(parts) > MAX_DEPTH or not all(SEGMENT.fullmatch(part) for part in parts):
        return None
    return path


def check_assignments(spec):
    """Validate a configure request. Returns {id: (step, files)}; raises Refusal(bad_request)."""
    if not isinstance(spec, dict) or not 1 <= len(spec) <= MAX_ASSIGNMENTS:
        raise Refusal("bad_request")
    result, folded = {}, {}
    for ident in sorted(spec):
        entry = spec[ident]
        if not IDENT.fullmatch(ident) or not isinstance(entry, dict) or set(entry) != {"step", "files"}:
            raise Refusal("bad_request")
        step, files = entry["step"], entry["files"]
        if step not in STEPS or not isinstance(files, list) or not 1 <= len(files) <= MAX_FILES_PER_ASSIGNMENT:
            raise Refusal("bad_request")
        clean = []
        for item in files:
            path = normalise(item)
            if path is None:
                raise Refusal("bad_request")
            key = path.casefold()
            if key in folded:  # duplicate inside one assignment or across assignments
                raise Refusal("bad_request")
            folded[key] = ident
            clean.append(path)
        result[ident] = (step, tuple(clean))
    if len(folded) > MAX_FILES:
        raise Refusal("bad_request")
    keys = sorted(folded)
    for index, key in enumerate(keys):
        # A file may not also be a directory of another assigned file ("a" vs "a/b").
        for other in keys[index + 1:]:
            if other.startswith(key + "/"):
                raise Refusal("bad_request")
            if not other.startswith(key):
                break
    return result


def observer_alive(path=ALIVE, now=None, maximum=ALIVE_MAX):
    """Read the observer liveness stamp (guest monotonic seconds). Returns (alive, age)."""
    now = time.monotonic() if now is None else now
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
        try:
            raw = os.read(fd, 64)
        finally:
            os.close(fd)
        stamp = float(raw.strip())
    except (OSError, ValueError):
        return False, None
    age = now - stamp
    return 0 <= age <= maximum, round(age, 3)


def parse_status(text):
    fields = {}
    for line in text.splitlines():
        key, _, value = line.partition(":")
        fields[key.strip()] = value.strip()
    return fields


def identity_problems(status_text, cgroup_text, uid, caps, bounding, securebits=None, expect_cgroup=None):
    """Compare /proc/self/status (+cgroup, securebits) against the required identity.

    Returns a list of problem names; an empty list means the identity is exactly as required.
    """
    status = parse_status(status_text)
    problems = []
    try:
        if status["Uid"].split() != [str(uid)] * 4:
            problems.append("uid")
        if status["Gid"].split() != [str(uid)] * 4:
            problems.append("gid")
        if status.get("Groups", "").split():
            problems.append("groups")
        if int(status["CapEff"], 16) != caps or int(status["CapPrm"], 16) != caps:
            problems.append("caps")
        if int(status["CapInh"], 16) != 0 or int(status.get("CapAmb", "0"), 16) != 0:
            problems.append("caps_inheritable")
        if int(status["CapBnd"], 16) != bounding:
            problems.append("bounding_set")
        if status.get("NoNewPrivs") != "1":
            problems.append("no_new_privs")
    except (KeyError, ValueError):
        problems.append("status_unreadable")
    if securebits is not None and securebits & LOCKED_SECUREBITS != LOCKED_SECUREBITS:
        problems.append("securebits")
    if expect_cgroup is not None and cgroup_text.strip() != "0::" + expect_cgroup:
        problems.append("cgroup")
    return problems


# --------------------------------------------------------------------------- /work file access

def _walk(work, rel, create=False):
    """Open the parent directory of rel below work without following links. Returns (fd, leaf)."""
    parts = rel.split("/")
    fd = os.open(work, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        for part in parts[:-1]:
            if create:
                try:
                    os.mkdir(part, 0o755, dir_fd=fd)
                except FileExistsError:
                    pass
            nxt = os.open(part, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=fd)
            os.close(fd)
            fd = nxt
    except BaseException:
        os.close(fd)
        raise
    return fd, parts[-1]


def _open_file(work, rel, flags):
    parent, leaf = _walk(work, rel)
    try:
        fd = os.open(leaf, flags | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=parent)
    finally:
        os.close(parent)
    meta = os.fstat(fd)
    if not stat.S_ISREG(meta.st_mode) or meta.st_nlink != 1:
        os.close(fd)
        raise Refusal("path_not_assigned")
    return fd, meta


def create_sealed(work, files, mode):
    """Pre-create empty assigned files (controller only). Returns {path: inode}."""
    with os.scandir(work) as entries:
        if any(True for _ in entries):
            raise Refusal("bad_request")
    inodes = {}
    for rel in files:
        parent, leaf = _walk(work, rel, create=True)
        try:
            fd = os.open(leaf, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600, dir_fd=parent)
        finally:
            os.close(parent)
        try:
            os.fchmod(fd, mode)
            inodes[rel] = os.fstat(fd).st_ino
        finally:
            os.close(fd)
    return inodes


def set_modes(work, files, inodes):
    """Apply {path: mode} to assigned files after checking they are the sealed inodes."""
    for rel, mode in files.items():
        fd, meta = _open_file(work, rel, os.O_RDONLY)
        try:
            if meta.st_ino != inodes[rel] or meta.st_uid != os.geteuid():
                raise Refusal("isolation_failed")
            os.fchmod(fd, mode)
        finally:
            os.close(fd)


def read_file(work, rel, inode, limit=MAX_CONTENT):
    fd, meta = _open_file(work, rel, os.O_RDONLY)
    try:
        if meta.st_ino != inode:
            raise Refusal("isolation_failed")
        chunks, total = [], 0
        while True:
            block = os.read(fd, 1 << 16)
            if not block:
                break
            total += len(block)
            if total > limit:
                raise Refusal("bad_request")
            chunks.append(block)
    finally:
        os.close(fd)
    return b"".join(chunks)


def write_file(work, rel, data):
    """Runs in the agent child: overwrite an existing sealed file; never creates or renames."""
    fd, _ = _open_file(work, rel, os.O_WRONLY | os.O_TRUNC)
    try:
        view = memoryview(data)
        while view:
            view = view[os.write(fd, view):]
        os.fsync(fd)
    finally:
        os.close(fd)
    return {"sha256": sha256(data), "size": len(data)}


# --------------------------------------------------------------------------- child processes

def _close_from(low, keep):
    for fd in range(low, 1024):
        if fd != keep:
            try:
                os.close(fd)
            except OSError:
                pass


def spawn(ops, argv, env, cwd):
    """Fork a child that enters the agent sandbox, then execs argv. Returns (pid, output fd).

    The child reports a failed cgroup join or privilege drop through a close-on-exec status pipe
    before exec; the parent then refuses with isolation_failed and nothing runs.
    """
    status_r, status_w = os.pipe()
    out_r, out_w = os.pipe()
    pid = os.fork()
    if pid == 0:  # child
        code = b"exec"
        try:
            os.close(status_r)
            os.close(out_r)
            ops.enter_agent()
            null = os.open(os.devnull, os.O_RDONLY)
            os.dup2(null, 0)
            os.dup2(out_w, 1)
            os.dup2(out_w, 2)
            os.set_inheritable(status_w, False)
            _close_from(3, status_w)
            os.chdir(cwd)
            os.execve(argv[0], argv, env)
        except IsolationError as error:
            code = str(error).encode()[:32] or b"isolation"
        except BaseException:
            pass
        try:
            os.write(status_w, code)
        finally:
            os._exit(127)
    ops.started(pid)
    os.close(status_w)
    os.close(out_w)
    try:
        ready, _, _ = select.select([status_r], [], [], CHILD_TIMEOUT)
        report = os.read(status_r, 64) if ready else b"timeout"
    finally:
        os.close(status_r)
    if report:
        os.close(out_r)
        ops.kill_agent()
        _reap(pid)
        ops.settle()
        raise Refusal("isolation_failed")
    return pid, out_r


def _reap(pid, deadline=None):
    while True:
        try:
            done, status = os.waitpid(pid, 0 if deadline is None else os.WNOHANG)
        except ChildProcessError:
            return None
        if done:
            return status
        if time.monotonic() > deadline:
            return None
        time.sleep(0.01)


def run_child(ops, function, *args):
    """Run function(*args) in a forked agent child and return its JSON-serialisable result."""
    status_r, status_w = os.pipe()
    pid = os.fork()
    if pid == 0:
        try:
            os.close(status_r)
            try:
                ops.enter_agent()
            except IsolationError:
                result = {"isolation": False}
            else:
                try:
                    result = {"isolation": True, "value": function(*args)}
                except Refusal as refusal:
                    result = {"isolation": True, "refusal": refusal.reason}
                except OSError as error:
                    result = {"isolation": True, "refusal": "path_not_assigned"
                              if error.errno in (20, 40, 2, 62) else "io_error"}
            os.write(status_w, json.dumps(result).encode())
        finally:
            os._exit(0)
    ops.started(pid)
    os.close(status_w)
    data, deadline = b"", time.monotonic() + CHILD_TIMEOUT
    try:
        while time.monotonic() < deadline:
            ready, _, _ = select.select([status_r], [], [], max(0.0, deadline - time.monotonic()))
            if not ready:
                break
            block = os.read(status_r, 1 << 16)
            if not block:
                break
            data += block
    finally:
        os.close(status_r)
    ops.kill_agent()
    _reap(pid)
    ops.settle()
    try:
        result = json.loads(data)
    except ValueError:
        raise Refusal("isolation_failed") from None
    if not result.get("isolation"):
        raise Refusal("isolation_failed")
    if "refusal" in result:
        raise Refusal(result["refusal"])
    return result["value"]


def collect_output(ops, pid, out_fd, timeout=RUN_TIMEOUT, cap=OUTPUT_CAP, hard=OUTPUT_HARD):
    """Drain combined output with a size cap, enforce the timeout, then reap the whole cgroup."""
    kept, total, timed_out, flooded = [], 0, False, False
    deadline = time.monotonic() + timeout
    try:
        while True:
            left = deadline - time.monotonic()
            if left <= 0:
                timed_out = True
                break
            ready, _, _ = select.select([out_fd], [], [], min(left, 0.5))
            if not ready:
                continue
            block = os.read(out_fd, 1 << 16)
            if not block:
                break
            if total < cap:
                kept.append(block[:cap - total])
            total += len(block)
            if total > hard:
                flooded = True
                break
    finally:
        os.close(out_fd)
    if timed_out or flooded:
        ops.kill_agent()
    status = _reap(pid, time.monotonic() + 5)
    if status is None:
        ops.kill_agent()
        status = _reap(pid)
    leftover = ops.agent_pids()
    if leftover:
        ops.kill_agent()
    ops.settle()
    exit_code = os.WEXITSTATUS(status) if status is not None and os.WIFEXITED(status) else None
    signal = os.WTERMSIG(status) if status is not None and os.WIFSIGNALED(status) else None
    output = b"".join(kept)
    return {"pid": pid, "exit_code": exit_code, "signal": signal, "timed_out": timed_out,
            "output_limit": flooded, "truncated": total > cap, "output_bytes": total,
            "output": output.decode("utf-8", "replace"), "leftover": len(leftover)}


class LinuxOps:
    """Linux-only privilege, cgroup and liveness operations. Never used on the build host."""

    def __init__(self, cgroup=CGROUP, alive=ALIVE):
        import ctypes
        self.ctypes = ctypes
        self.libc = ctypes.CDLL("libc.so.6", use_errno=True)
        self.cgroup = cgroup
        self.alive_path = alive

    def _prctl(self, option, arg=0, arg2=0):
        c = self.ctypes
        if self.libc.prctl(option, c.c_ulong(arg), c.c_ulong(arg2), c.c_ulong(0), c.c_ulong(0)) < 0:
            raise OSError(c.get_errno(), "prctl %d" % option)

    def _capset(self, mask):
        c = self.ctypes

        class Header(c.Structure):
            _fields_ = [("version", c.c_uint32), ("pid", c.c_int)]

        class Data(c.Structure):
            _fields_ = [("effective", c.c_uint32), ("permitted", c.c_uint32), ("inheritable", c.c_uint32)]

        header = Header(0x20080522, 0)
        data = (Data * 2)()
        data[0].effective = data[0].permitted = mask & 0xFFFFFFFF
        data[1].effective = data[1].permitted = mask >> 32
        if self.libc.capset(c.byref(header), data) != 0:
            raise OSError(c.get_errno(), "capset")

    @staticmethod
    def _read(path):
        with open(path) as stream:
            return stream.read()

    def securebits(self):
        value = self.libc.prctl(PR_GET_SECUREBITS, 0, 0, 0, 0)
        if value < 0:
            raise OSError(self.ctypes.get_errno(), "securebits")
        return value

    def lock_controller(self):
        """As root: join the control cgroup, lock securebits, shrink the bounding set, become uid 100."""
        with open(self.cgroup + "/control/cgroup.procs", "w") as stream:
            stream.write("0")
        self._prctl(PR_SET_CHILD_SUBREAPER, 1)
        self._prctl(PR_SET_SECUREBITS, LOCKED_SECUREBITS | SECBIT_KEEP_CAPS)
        self._prctl(PR_CAP_AMBIENT, PR_CAP_AMBIENT_CLEAR_ALL)
        last = int(self._read("/proc/sys/kernel/cap_last_cap"))
        for cap in range(last + 1):
            if cap not in (CAP_SETGID, CAP_SETUID):
                self._prctl(PR_CAPBSET_DROP, cap)
        os.setgroups([])
        os.setresgid(CONTROL_UID, CONTROL_UID, CONTROL_UID)
        os.setresuid(CONTROL_UID, CONTROL_UID, CONTROL_UID)
        self._prctl(PR_SET_KEEPCAPS, 0)
        self._capset(CONTROLLER_CAPS)
        self._prctl(PR_SET_NO_NEW_PRIVS, 1)
        problems = identity_problems(self._read("/proc/self/status"), self._read("/proc/self/cgroup"),
                                     CONTROL_UID, CONTROLLER_CAPS, CONTROLLER_CAPS, self.securebits(),
                                     "/studio/control")
        if problems:
            raise SystemExit("controller lock failed: " + ",".join(problems))

    def identity(self):
        status = parse_status(self._read("/proc/self/status"))
        return {"uid": os.getuid(), "gid": os.getgid(), "cap_eff": status.get("CapEff"),
                "cap_bnd": status.get("CapBnd"), "no_new_privs": status.get("NoNewPrivs"),
                "securebits": self.securebits(), "cgroup": self._read("/proc/self/cgroup").strip()}

    def enter_agent(self):
        """In a forked child: join the agent cgroup, drop to uid 200 without capabilities, verify."""
        try:
            with open(self.cgroup + "/agent/cgroup.procs", "w") as stream:
                stream.write("0")
            cgroup = self._read("/proc/self/cgroup")
        except OSError:
            raise IsolationError("cgroup") from None
        if cgroup.strip() != "0::/studio/agent":
            raise IsolationError("cgroup")
        try:
            os.setgroups([])
            os.setresgid(AGENT_UID, AGENT_UID, AGENT_UID)
            os.setresuid(AGENT_UID, AGENT_UID, AGENT_UID)
            self._capset(0)
        except OSError:
            raise IsolationError("privilege") from None
        if identity_problems(self._read("/proc/self/status"), cgroup, AGENT_UID, 0, CONTROLLER_CAPS,
                             None, "/studio/agent"):
            raise IsolationError("privilege")

    def started(self, pid):
        """Children are tracked through the agent cgroup; nothing to record."""

    def agent_pids(self):
        try:
            return [int(x) for x in self._read(self.cgroup + "/agent/cgroup.procs").split()]
        except (OSError, ValueError):
            return [-1]

    def kill_agent(self):
        try:
            with open(self.cgroup + "/agent/cgroup.kill", "w") as stream:
                stream.write("1")
        except OSError:
            pass

    def settle(self, timeout=5.0):
        """Reap orphans (the executor is a subreaper) until the agent cgroup is empty."""
        deadline = time.monotonic() + timeout
        while True:
            try:
                while os.waitpid(-1, os.WNOHANG)[0]:
                    pass
            except ChildProcessError:
                pass
            if not self.agent_pids():
                return
            if time.monotonic() > deadline:
                raise SystemExit("agent cgroup did not empty")
            self.kill_agent()
            time.sleep(0.02)

    def alive(self):
        return observer_alive(self.alive_path)


class Assignment:
    def __init__(self, step, files):
        self.step = step
        self.files = files
        self.state = "active"


class Executor:
    def __init__(self, ops, work=WORK, python=PYTHON, run_timeout=RUN_TIMEOUT):
        self.ops = ops
        self.work = work
        self.python = python
        self.run_timeout = run_timeout
        self.assignments = None
        self.inodes = {}
        self.seen = set()

    # ----------------------------------------------------------------- helpers
    def _modes(self, sealed):
        modes = {}
        for assignment in self.assignments.values():
            writable = STEPS[assignment.step][0] and assignment.state == "active" and not sealed
            for rel in assignment.files:
                modes[rel] = 0o664 if writable else 0o444
        return modes

    def _hashes(self, files):
        return {rel: sha256(read_file(self.work, rel, self.inodes[rel])) for rel in files}

    def _all_files(self):
        return sorted(rel for a in self.assignments.values() for rel in a.files)

    def _gate(self):
        alive, age = self.ops.alive()
        if not alive:
            raise Refusal("observer_lost")
        return age

    # ----------------------------------------------------------------- dispatch
    def handle(self, request):
        base = {"id": request.get("id") if isinstance(request, dict) else None}
        try:
            if not isinstance(request, dict):
                raise Refusal("bad_request")
            response = self._handle(request, base)
            response.update(base, ok=True)
            return response
        except Refusal as refusal:
            return dict(base, ok=False, reason=refusal.reason)
        except OSError as error:  # links, missing or replaced entries below /work
            reason = "path_not_assigned" if error.errno in (2, 20, 40, 62) else "io_error"
            return dict(base, ok=False, reason=reason)

    def _handle(self, request, base):
        rid, cmd = request.get("id"), request.get("cmd")
        if not isinstance(rid, str) or not IDENT.fullmatch(rid):
            base["id"] = None
            raise Refusal("bad_request")
        if rid in self.seen or len(self.seen) > 100000:
            raise Refusal("bad_request")
        self.seen.add(rid)
        if cmd not in COMMANDS or set(request) != COMMON | FIELDS[cmd]:
            raise Refusal("bad_request")
        if request["executor"] != VERSION or request["input"] != request_hash(request):
            raise Refusal("bad_request")
        base.update(cmd=cmd, executor=VERSION, input=request["input"])
        if cmd == "status":
            return self.status()
        if cmd == "shutdown":
            self.ops.kill_agent()
            return {"shutdown": True}
        if cmd == "configure":
            return self.configure(request["assignments"])
        ident = request["assignment"]
        if not isinstance(ident, str) or not IDENT.fullmatch(ident) or self.assignments is None \
                or ident not in self.assignments:
            raise Refusal("unknown_assignment")
        assignment = self.assignments[ident]
        if request["step"] != assignment.step:
            raise Refusal("bad_request")
        base.update(assignment=ident, step=assignment.step)
        if assignment.state != "active":
            raise Refusal("revoked")
        if cmd == "revoke":
            assignment.state = "revoked"
            set_modes(self.work, self._modes(False), self.inodes)
            return {"revoked": ident}
        if cmd in ("write", "read"):
            path = normalise(request["path"])
            if path is None or path not in assignment.files:
                raise Refusal("path_not_assigned")
        if cmd == "run":
            path = normalise(request["test"])
            if path is None or path not in assignment.files:
                raise Refusal("path_not_assigned")
            if not TEST_NAME.fullmatch(path.rsplit("/", 1)[-1]):
                raise Refusal("bad_request")
        allowed_write, allowed_run = STEPS[assignment.step]
        if cmd == "write":
            content = request["content"]
            if not allowed_write or not isinstance(content, str) or len(content.encode("utf-8")) > MAX_CONTENT:
                raise Refusal("bad_request")
        if cmd == "run" and not allowed_run:
            raise Refusal("bad_request")
        if cmd in GATED:
            self._gate()
        if cmd == "list":
            return {"files": self._hashes(assignment.files)}
        if cmd == "read":
            data = read_file(self.work, path, self.inodes[path])
            try:
                return {"path": path, "content": data.decode("utf-8"), "sha256": sha256(data)}
            except UnicodeDecodeError:
                raise Refusal("io_error") from None
        if cmd == "write":
            result = run_child(self.ops, write_file, self.work, path, request["content"].encode("utf-8"))
            if self._hashes([path])[path] != result["sha256"]:
                raise Refusal("isolation_failed")
            return dict(result, path=path)
        if cmd == "run":
            return self.run(path)
        return self.export(ident, assignment)

    # ----------------------------------------------------------------- commands
    def status(self):
        alive, age = self.ops.alive()
        assignments = {} if self.assignments is None else {
            ident: {"step": a.step, "files": list(a.files), "state": a.state}
            for ident, a in self.assignments.items()}
        return {"configured": self.assignments is not None, "assignments": assignments,
                "observer_alive": alive, "observer_age": age, "identity": self.ops.identity()}

    def configure(self, spec):
        if self.assignments is not None:
            raise Refusal("bad_request")
        checked = check_assignments(spec)
        self._gate()
        files = sorted(rel for _, paths in checked.values() for rel in paths)
        self.inodes = create_sealed(self.work, files, 0o444)
        self.assignments = {ident: Assignment(step, paths) for ident, (step, paths) in checked.items()}
        set_modes(self.work, self._modes(False), self.inodes)
        return {"assignments": {ident: {"step": a.step, "files": self._hashes(a.files)}
                                for ident, a in self.assignments.items()}}

    def run(self, test):
        files = self._all_files()
        set_modes(self.work, self._modes(True), self.inodes)
        try:
            inputs = self._hashes(files)
            directory, _, name = test.rpartition("/")
            start = self.work + ("/" + directory if directory else "")
            argv = [self.python, "-I", "-B", "-m", "unittest", "discover", "-s", start, "-t", start, "-p", name]
            started = time.monotonic()
            pid, out_fd = spawn(self.ops, argv, dict(RUN_ENV), start)
            outcome = collect_output(self.ops, pid, out_fd, self.run_timeout)
            outputs = self._hashes(files)
        finally:
            set_modes(self.work, self._modes(False), self.inodes)
        self._gate()  # results produced while the observer was lost are discarded
        outcome.update(test=test, argv=argv, inputs=inputs, outputs=outputs,
                       duration=round(time.monotonic() - started, 3),
                       output_sha256=sha256(outcome["output"].encode("utf-8")))
        return outcome

    def export(self, ident, assignment):
        files, total = {}, 0
        for rel in assignment.files:
            data = read_file(self.work, rel, self.inodes[rel])
            total += len(data)
            if total > MAX_RESPONSE_FILES:
                raise Refusal("bad_request")
            try:
                files[rel] = {"sha256": sha256(data), "content": data.decode("utf-8")}
            except UnicodeDecodeError:
                raise Refusal("io_error") from None
        assignment.state = "exported"  # results are single-use
        set_modes(self.work, self._modes(False), self.inodes)
        return {"files": files}


# --------------------------------------------------------------------------- transport

def write_line(fd, obj):
    data = canonical(obj) + b"\n"
    while data:
        data = data[os.write(fd, data):]


def serve(executor, rfd, wfd, ready):
    """Serve JSON lines until EOF or shutdown. Oversize or malformed lines get bad_request."""
    write_line(wfd, ready)
    buffer, discarding = b"", False
    while True:
        block = os.read(rfd, 1 << 16)
        if not block:
            if os.isatty(rfd):
                time.sleep(0.05)
                continue
            return
        buffer += block
        while True:
            line, newline, rest = buffer.partition(b"\n")
            if not newline:
                if len(buffer) > MAX_LINE:
                    buffer, discarding = b"", True
                break
            buffer = rest
            if discarding:
                discarding = False
                write_line(wfd, {"id": None, "ok": False, "reason": "bad_request"})
                continue
            if not line.strip():
                continue
            if len(line) > MAX_LINE:
                write_line(wfd, {"id": None, "ok": False, "reason": "bad_request"})
                continue
            try:
                request = json.loads(line.decode("utf-8"))
            except ValueError:
                request = None
            response = executor.handle(request)
            write_line(wfd, response)
            if response.get("shutdown") and response.get("ok"):
                return


def open_channel(spec):
    """'vsock:4050' accepts one host connection; a /dev/hvc* path opens a raw virtio console."""
    if spec.startswith("vsock:"):
        import socket
        listener = socket.socket(socket.AF_VSOCK, socket.SOCK_STREAM)
        listener.bind((socket.VMADDR_CID_ANY, int(spec[6:])))
        listener.listen(1)
        while True:
            connection, peer = listener.accept()
            if peer[0] == HOST_CID:
                listener.close()
                return connection, connection.fileno(), connection.fileno()
            connection.close()
    import termios
    import tty
    fd = os.open(spec, os.O_RDWR | os.O_NOCTTY)
    tty.setraw(fd)
    attrs = termios.tcgetattr(fd)
    attrs[3] &= ~termios.ECHO
    termios.tcsetattr(fd, termios.TCSANOW, attrs)
    termios.tcflush(fd, termios.TCIFLUSH)
    return None, fd, fd


def main(argv):
    if len(argv) != 2 or not (argv[1] == "vsock:%d" % PORT or re.fullmatch(r"/dev/hvc[0-9]", argv[1])):
        raise SystemExit("usage: executor.py vsock:%d|/dev/hvcN" % PORT)
    os.umask(0o022)
    ops = LinuxOps()
    ops.lock_controller()
    holder, rfd, wfd = open_channel(argv[1])
    ready = {"event": "ready", "executor": VERSION, "identity": ops.identity()}
    serve(Executor(ops), rfd, wfd, ready)
    ops.kill_agent()
    del holder


if __name__ == "__main__":
    main(sys.argv)
