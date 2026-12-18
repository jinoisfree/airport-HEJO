"""One nonblocking request at a time on a private WorkspaceWindow pipe."""

import json
import os
import selectors
import subprocess
import threading
import time

from ..device_contract import ERRORS

MAX_LINE = 1_500_000


class Deadline:
    def __init__(self, expires_at):
        self.expires_at = expires_at
        self.end = time.monotonic() + min(60, expires_at - time.time())

    def remaining(self):
        return min(self.end - time.monotonic(), self.expires_at - time.time())


class Window:
    def __init__(self, app, target):
        self.app = app
        self.target = target
        self.lock = threading.Lock()
        self.cancelled = threading.Event()
        self.process = None
        self.sequence = 0
        self.requests = set()

    def start(self):
        self.process = subprocess.Popen(
            [self.target[0]], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL, bufsize=0, close_fds=True, cwd="/",
            env={k: os.environ[k] for k in ("HOME", "TMPDIR") if k in os.environ},
        )
        os.set_blocking(self.process.stdin.fileno(), False)
        os.set_blocking(self.process.stdout.fileno(), False)

    def stop(self):
        child = self.process
        if child is None:
            return
        child.stdin.close()  # EOF lets the runner dispose of its own panel.
        child.stdout.close()
        try:
            child.wait(timeout=0.5)
        except subprocess.TimeoutExpired:
            child.kill()
            child.wait()
        self.process = None

    def check(self, deadline):
        if self.cancelled.is_set():
            raise InterruptedError
        if deadline.remaining() <= 0:
            raise TimeoutError

    def exchange(self, op, payload, deadline):
        self.sequence += 1
        message = dict(sequence=self.sequence, op=op, payload=payload, deadline=deadline.expires_at)
        outgoing = memoryview(json.dumps(message, allow_nan=False).encode() + b"\n")
        if len(outgoing) > MAX_LINE:
            raise ValueError
        child = self.process
        incoming = bytearray()
        with selectors.DefaultSelector() as selector:
            selector.register(child.stdin, selectors.EVENT_WRITE)
            while True:
                self.check(deadline)
                if not selector.select(max(0, min(0.05, deadline.remaining()))):
                    continue
                self.check(deadline)
                try:
                    if outgoing:
                        count = os.write(child.stdin.fileno(), outgoing)
                        outgoing = outgoing[count:]
                        if not outgoing:
                            selector.unregister(child.stdin)
                            selector.register(child.stdout, selectors.EVENT_READ)
                        continue
                    chunk = os.read(child.stdout.fileno(), min(65536, MAX_LINE - len(incoming)))
                except BlockingIOError:
                    continue
                if not chunk:
                    raise BrokenPipeError
                incoming.extend(chunk)
                if b"\n" in chunk:
                    if incoming.find(b"\n") != len(incoming) - 1:
                        raise ValueError
                    break
        reply = json.loads(incoming.decode("utf-8"))
        if (not isinstance(reply, dict) or type(reply.get("sequence")) is not int
                or reply["sequence"] != self.sequence or type(reply.get("ok")) is not bool
                or not isinstance(reply.get("output"), str) or len(reply["output"]) > 4096
                or not isinstance(reply.get("error"), str)
                or set(reply) != ({"sequence", "ok", "output", "error"} |
                                  ({"jpeg"} if op == "frame" and reply["ok"] else set()))):
            raise ValueError
        self.check(deadline)
        if not reply["ok"]:
            if reply["error"] not in ERRORS or reply["output"]:
                raise ValueError
            return {"ok": False, "error": reply["error"]}
        if reply["error"]:
            raise ValueError
        if op == "frame":
            if not isinstance(reply["jpeg"], str) or reply["output"]:
                raise ValueError
            return {"ok": True, "jpeg": reply["jpeg"]}
        return {"ok": True, "output": reply["output"]}
