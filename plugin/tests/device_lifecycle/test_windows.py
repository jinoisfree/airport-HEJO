"""Real manager, OS pipes and processes. Only the GUI peer is substituted."""

import subprocess
import sys
import threading
import time
import uuid
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

import pytest

from hejo_app import device_lifecycle as lifecycle


PEER = """
import json, os, sys, time
assert "PARENT_SECRET" not in os.environ and "HERMES_HOME" not in os.environ
value = ""
for i, line in enumerate(sys.stdin, 1):
    request = json.loads(line)
    assert request["sequence"] == i and time.time() < request["deadline"]
    op, data = request["op"], request["payload"]
    reply = dict(sequence=i, ok=True, error="", output="")
    if i == 1:
        assert op == "open" and data == {"app":"demo", "url":"https://example.com/"}
    elif op == "type":
        value = data["text"]
    elif op == "observe":
        reply["output"] = value
    elif op == "frame":
        assert not data
        reply["jpeg"] = "/9j/2Q=="
    elif op == "click":
        fault = data["element"]
        if fault == "hang": time.sleep(30)
        if fault == "sequence": reply["sequence"] -= 1
        if fault == "large": print("x" * 1500001, flush=True)
        if fault == "output": reply["output"] = "x" * 4097
        if fault == "crash": sys.exit(1)
    print(json.dumps(reply), flush=True)
"""


@pytest.fixture
def windows(monkeypatch):
    monkeypatch.setenv("PARENT_SECRET", "synthetic")
    monkeypatch.setattr(lifecycle, "_memory_available", lambda: True)
    helper = Path(sys.executable)
    monkeypatch.setattr(lifecycle.device_isolation, "resolve",
                        lambda app: (helper, "https://example.com/"))
    children = []
    spawn = subprocess.Popen

    def launch(args, **kwargs):
        assert args == [helper]
        child = spawn([helper, "-I", "-c", PEER], **kwargs)
        children.append(child)
        return child

    monkeypatch.setattr(subprocess, "Popen", launch)
    manager = lifecycle.WindowManager()
    yield manager, children
    manager.shutdown()
    assert all(c.returncode is not None and c.stdout.closed and c.stdin.closed for c in children)


def command(op="observe", timeout=5, **payload):
    return dict(id=uuid.uuid4().hex, op=op, payload={"app": "demo", **payload},
                expires_at=time.time() + timeout)


def test_private_pipes_and_owner_only_cleanup(windows):
    manager, children = windows
    assert manager.frame("a") is None
    for name in ("a", "b"):
        write = command("type", element="input", text=name)
        assert manager.execute(name, write)["ok"]
        assert manager.execute(name, write)["error"] == "denied"
        assert manager.frame(name) == "/9j/2Q=="
    assert manager.execute("a", command(app="other"))["error"] == "denied"
    assert manager.execute("a", command())["output"] == "a"
    lifecycle.WindowManager().close("a")  # No inherited ownership on restart.
    assert children[0].poll() is None
    manager.close("a")
    manager.close("a")
    assert children[0].returncode == 0
    assert manager.execute("a", command())["error"] == "cancelled"
    assert manager.execute("b", command())["output"] == "b"
    assert len(children) == 2


@pytest.mark.parametrize("fault", ["sequence", "large", "output", "crash", "hang"])
def test_unconfirmed_calls_are_never_replayed(windows, fault):
    manager, children = windows
    assert manager.execute("a", command())["ok"]
    request = command("click", timeout=0.3 if fault == "hang" else 5, element=fault)
    result = manager.execute("a", request)
    assert result["error"] == ("timeout" if fault == "hang" else "failed")
    assert children[0].returncode is not None
    assert manager.execute("a", command())["error"] == "cancelled"
    assert len(children) == 1


def test_cancel_interrupts_inflight_and_keeps_other_window(windows, monkeypatch):
    manager, children = windows
    for name in ("a", "b"):
        assert manager.execute(name, command())["ok"]
    started = threading.Event()
    write = lifecycle.pipe.os.write

    def notify(fd, message):
        count = write(fd, message)
        started.set()
        return count

    monkeypatch.setattr(lifecycle.pipe.os, "write", notify)
    with ThreadPoolExecutor() as pool:
        call = pool.submit(manager.execute, "a", command("click", element="hang"))
        assert started.wait(2)
        assert manager.frame("a") is None
        assert manager.execute("b", command())["ok"]
        manager.close("a")
        assert call.result(timeout=2)["error"] == "cancelled"
    assert children[0].returncode is not None and children[1].poll() is None


def test_capacity_and_shutdown(windows):
    manager, children = windows
    for name in ("a", "b"):
        assert manager.execute(name, command())["ok"]
    assert manager.execute("c", command(timeout=0.05))["error"] == "timeout"
    assert len(children) == 2
    with ThreadPoolExecutor() as pool:
        pending = pool.submit(manager.execute, "c", command())
        manager.close("a")
        assert pending.result(timeout=2)["ok"]
        waiting = pool.submit(manager.execute, "d", command())
        manager.shutdown()
        assert waiting.result(timeout=2)["error"] == "cancelled"
    assert len(children) == 3 and all(p.returncode is not None for p in children)


def test_idle_exit_releases_capacity_without_reopening(windows):
    manager, children = windows
    for name in ("a", "b"):
        assert manager.execute(name, command())["ok"]
    children[0].kill()
    assert manager.execute("c", command())["ok"]
    assert children[0].returncode is not None
    assert manager.execute("a", command())["error"] == "cancelled"
    assert children[1].poll() is None


def test_memory_pressure_and_expiry_prevent_spawn(windows, monkeypatch):
    manager, children = windows
    assert manager.execute("a", command(timeout=-1))["error"] == "timeout"
    monkeypatch.setattr(lifecycle, "_memory_available", lambda: False)
    assert manager.execute("a", command(timeout=0.05))["error"] == "timeout"
    assert not children


def test_wrong_delivery_and_revoked_target(windows, monkeypatch):
    manager, children = windows
    duplicate = command()
    duplicate["delivery_id"] = "b"
    assert manager.execute("a", duplicate)["error"] == "denied"
    assert not children
    assert manager.execute("a", command())["ok"]
    monkeypatch.setattr(lifecycle.device_isolation, "resolve", lambda app: None)
    assert manager.execute("a", command())["error"] == "unavailable"
    assert children[0].returncode == 0
    assert manager.frame("a") is None
