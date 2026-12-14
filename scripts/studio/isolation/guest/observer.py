"""Independent observer for the development guest (purpose development-v2).

init starts it as root. It turns on kernel process accounting into a file only it can read,
then drops to the observer account (uid 300) with an empty bounding set and no capabilities.
Every 100 ms it writes one JSON line to its own virtio console port:

  seq, t, observer   sequence number (gapless), guest monotonic time, observer version
  files              {path under /work: sha256} for every regular file
  unreadable         [{path, errno}] for every directory or file it could not read (never skipped)
  special            [{path, kind}] for anything in /work that is not a directory or regular file
  agent              [{pid, ppid, cgroup, cmd}] live processes of the agent account
  accounts           live process counts for control, agent, observer and other non-root uids
  exits              kernel accounting records written since the previous line:
                     [{pid, ppid, uid, gid, status, signal, comm}]
  ifaces, root_ro    network interfaces present and whether / is mounted read-only
  dev_sessions       processes whose program is a development agent CLI (must stay 0)

The host answers "ack <seq>"; for an ack of a recently emitted line the observer stores the
current guest monotonic time in /run/observer.alive, which the executor checks (1.5 s limit).
The executor never writes to this channel and cannot open its device.
"""
import hashlib
import json
import os
import select
import stat
import struct
import sys
import time

VERSION = "2.0.0"
UID = 300
CONTROL_UID = 100
AGENT_UID = 200
WORK = "/work"
PROC = "/proc"
NET = "/sys/class/net"
ALIVE = "/run/observer.alive"
ACCT = "/run/observer/pacct"
PERIOD = 0.1
ACK_WINDOW = 20
DEV_PROGRAMS = ("paseo", "claude", "codex", "node")
ACCT_V3 = struct.Struct("<BBHIIIIIIIHHHHHHHH16s")
ACCT_VERSION = 3
MAX_FILE = 4 << 20
PR_CAPBSET_DROP = 24
PR_SET_NO_NEW_PRIVS = 38


def scan_files(work=WORK):
    """Hash every regular file below work. Unreadable entries are reported, never skipped."""
    files, unreadable, special = {}, [], []

    def relative(path):
        rel = os.path.relpath(path, work)
        return "." if rel == "." else rel

    def failed(error):
        unreadable.append({"path": relative(error.filename or work), "errno": error.errno})

    for root, dirs, names in os.walk(work, onerror=failed, followlinks=False):
        dirs.sort()
        for name in list(dirs):
            path = os.path.join(root, name)
            if os.path.islink(path):
                dirs.remove(name)
                special.append({"path": relative(path), "kind": "symlink"})
        for name in sorted(names):
            path = os.path.join(root, name)
            rel = relative(path)
            try:
                fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
            except OSError as error:
                kind = _kind(path)
                if kind != "file":
                    special.append({"path": rel, "kind": kind})
                else:
                    unreadable.append({"path": rel, "errno": error.errno})
                continue
            try:
                meta = os.fstat(fd)
                if not stat.S_ISREG(meta.st_mode):
                    special.append({"path": rel, "kind": _kind(path)})
                    continue
                digest, total = hashlib.sha256(), 0
                while total <= MAX_FILE:
                    block = os.read(fd, 1 << 16)
                    if not block:
                        break
                    digest.update(block)
                    total += len(block)
                if total > MAX_FILE:
                    unreadable.append({"path": rel, "errno": 27})  # EFBIG
                else:
                    files[rel] = digest.hexdigest()
            except OSError as error:
                unreadable.append({"path": rel, "errno": error.errno})
            finally:
                os.close(fd)
    return files, sorted(unreadable, key=lambda x: x["path"]), sorted(special, key=lambda x: x["path"])


def _kind(path):
    try:
        mode = os.lstat(path).st_mode
    except OSError:
        return "file"
    for test, name in ((stat.S_ISLNK, "symlink"), (stat.S_ISFIFO, "fifo"), (stat.S_ISSOCK, "socket"),
                       (stat.S_ISCHR, "char"), (stat.S_ISBLK, "block"), (stat.S_ISREG, "file")):
        if test(mode):
            return name
    return "other"


def scan_procs(proc=PROC):
    agent, accounts, dev = [], {"control": 0, "agent": 0, "observer": 0, "other": 0}, 0
    for name in os.listdir(proc):
        if not name.isdigit():
            continue
        base = os.path.join(proc, name)
        try:
            with open(os.path.join(base, "status")) as stream:
                fields = dict(line.split(":", 1) for line in stream if ":" in line)
            uid = int(fields["Uid"].split()[0])
            ppid = int(fields["PPid"].split()[0])
            with open(os.path.join(base, "cmdline"), "rb") as stream:
                argv = [a.decode("utf-8", "replace") for a in stream.read(4096).split(b"\0") if a]
            with open(os.path.join(base, "cgroup")) as stream:
                cgroup = stream.read().strip()
        except (OSError, KeyError, ValueError, IndexError):
            continue  # process exited between listing and reading
        if argv and os.path.basename(argv[0]) in DEV_PROGRAMS:
            dev += 1
        if uid == 0:
            continue
        key = {CONTROL_UID: "control", AGENT_UID: "agent", UID: "observer"}.get(uid, "other")
        accounts[key] += 1
        if uid == AGENT_UID:
            agent.append({"pid": int(name), "ppid": ppid, "cgroup": cgroup, "cmd": " ".join(argv)})
    return sorted(agent, key=lambda x: x["pid"]), accounts, dev


def parse_acct(data):
    """Parse whole acct_v3 records. Returns (records, bytes consumed)."""
    records, used = [], 0
    while len(data) - used >= ACCT_V3.size:
        fields = ACCT_V3.unpack_from(data, used)
        used += ACCT_V3.size
        version, code, uid, gid, pid, ppid = fields[1], fields[3], fields[4], fields[5], fields[6], fields[7]
        if version != ACCT_VERSION:
            records.append({"error": "acct_format"})
            return records, len(data)
        comm = fields[18].split(b"\0", 1)[0].decode("utf-8", "replace")
        signal = code & 0x7F
        records.append({"pid": pid, "ppid": ppid, "uid": uid, "gid": gid,
                        "status": None if signal else (code >> 8) & 0xFF,
                        "signal": signal or None, "comm": comm})
    return records, used


class Observer:
    def __init__(self, work=WORK, proc=PROC, net=NET, root="/", acct_fd=None, clock=time.monotonic):
        self.work, self.proc, self.net, self.root = work, proc, net, root
        self.acct_fd = acct_fd
        self.acct_pending = b""
        self.clock = clock
        self.seq = 0

    def exits(self):
        if self.acct_fd is None:
            return [{"error": "acct_unavailable"}]
        while True:
            block = os.read(self.acct_fd, 1 << 16)
            if not block:
                break
            self.acct_pending += block
        records, used = parse_acct(self.acct_pending)
        self.acct_pending = self.acct_pending[used:]
        return records

    def line(self):
        self.seq += 1
        files, unreadable, special = scan_files(self.work)
        agent, accounts, dev = scan_procs(self.proc)
        try:
            ifaces = sorted(os.listdir(self.net))
        except OSError:
            ifaces = ["unreadable"]
        return {"seq": self.seq, "t": round(self.clock(), 3), "observer": VERSION, "files": files,
                "unreadable": unreadable, "special": special, "agent": agent, "accounts": accounts,
                "exits": self.exits(), "ifaces": ifaces,
                "root_ro": bool(os.statvfs(self.root).f_flag & os.ST_RDONLY), "dev_sessions": dev}

    def ack(self, raw):
        """Return True for a well-formed ack of one of the last ACK_WINDOW emitted lines."""
        parts = raw.strip().split()
        if len(parts) != 2 or parts[0] != b"ack" or not parts[1].isdigit():
            return False
        seq = int(parts[1])
        return self.seq - ACK_WINDOW < seq <= self.seq


def stamp(fd, now):
    os.pwrite(fd, b"%020.6f\n" % now, 0)


def drop_privileges():
    """As root: empty the bounding set, then become uid 300 without capabilities; verify."""
    import ctypes
    libc = ctypes.CDLL("libc.so.6", use_errno=True)
    with open("/proc/sys/kernel/cap_last_cap") as stream:
        last = int(stream.read())
    for cap in range(last + 1):
        if libc.prctl(PR_CAPBSET_DROP, ctypes.c_ulong(cap), 0, 0, 0) != 0:
            raise SystemExit("bounding set drop failed")
    os.setgroups([])
    os.setresgid(UID, UID, UID)
    os.setresuid(UID, UID, UID)
    if libc.prctl(PR_SET_NO_NEW_PRIVS, ctypes.c_ulong(1), 0, 0, 0) != 0:
        raise SystemExit("no_new_privs failed")
    with open("/proc/self/status") as stream:
        fields = dict(line.split(":", 1) for line in stream if ":" in line)
    caps = [int(fields[k].strip(), 16) for k in ("CapInh", "CapPrm", "CapEff", "CapBnd", "CapAmb")]
    if any(caps) or fields["Uid"].split() != [str(UID)] * 4 or fields["Gid"].split() != [str(UID)] * 4:
        raise SystemExit("observer privilege drop failed")


def enable_accounting(path=ACCT):
    """As root: create the accounting file (observer-owned, 0600) and point the kernel at it."""
    import ctypes
    libc = ctypes.CDLL("libc.so.6", use_errno=True)
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
    os.fchown(fd, UID, UID)
    os.close(fd)
    if libc.acct(path.encode()) != 0:
        raise SystemExit("process accounting unavailable")
    return os.open(path, os.O_RDONLY | os.O_NOFOLLOW)


def main(argv):
    if len(argv) != 2 or not argv[1].startswith("/dev/hvc"):
        raise SystemExit("usage: observer.py /dev/hvcN")
    import termios
    import tty
    acct_fd = enable_accounting()
    alive = os.open(ALIVE, os.O_WRONLY | os.O_NOFOLLOW)
    channel = os.open(argv[1], os.O_RDWR | os.O_NOCTTY)
    drop_privileges()
    tty.setraw(channel)
    attrs = termios.tcgetattr(channel)
    attrs[3] &= ~termios.ECHO
    termios.tcsetattr(channel, termios.TCSANOW, attrs)
    termios.tcflush(channel, termios.TCIFLUSH)
    observer = Observer(acct_fd=acct_fd)
    buffer, due = b"", time.monotonic()
    while True:
        data = (json.dumps(observer.line(), sort_keys=True, separators=(",", ":")) + "\n").encode()
        while data:
            data = data[os.write(channel, data):]
        due += PERIOD
        while True:
            wait = due - time.monotonic()
            if wait <= 0:
                break
            ready, _, _ = select.select([channel], [], [], wait)
            if not ready:
                continue
            buffer += os.read(channel, 4096)
            while b"\n" in buffer:
                raw, buffer = buffer.split(b"\n", 1)
                if observer.ack(raw):
                    stamp(alive, time.monotonic())
            if len(buffer) > 65536:
                buffer = b""
        if time.monotonic() - due > 1.0:
            due = time.monotonic()


if __name__ == "__main__":
    main(sys.argv)
