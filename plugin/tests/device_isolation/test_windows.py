"""Opt-in Mac smoke test against the built helper and local synthetic pages only."""

import base64
from concurrent.futures import ThreadPoolExecutor
from contextlib import contextmanager
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import select
import subprocess
import threading
import time

import pytest


class Fixture(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        if self.path not in ("/first", "/second"):
            self.send_error(404)
            return
        first = self.path == "/first"
        page = f"""<!doctype html><html><body style="background:{'skyblue' if first else 'pink'}">
            <h1>{'first' if first else 'second'}</h1>
            <input id="field"><input id="secret" type="password">
            <button id="apply" onclick="document.querySelector('output').textContent =
                document.getElementById('field').value; document.body.style.background='orange'">Apply</button>
            <output></output></body></html>""".encode()
        self.send_response(200)
        self.send_header("Content-Type", "text/html")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(page)))
        self.end_headers()
        self.wfile.write(page)


@contextmanager
def pages():
    server = ThreadingHTTPServer(("127.0.0.1", 0), Fixture)
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    try:
        yield f"http://127.0.0.1:{server.server_port}"
    finally:
        server.shutdown()
        server.server_close()
        thread.join()


class Pipe:
    def __init__(self, program):
        self.process = subprocess.Popen([program], stdin=subprocess.PIPE, stdout=subprocess.PIPE)
        self.sequence = 0

    def send(self, op, **payload):
        self.sequence += 1
        msg = dict(sequence=self.sequence, op=op, payload=payload, deadline=time.time() + 15)
        self.process.stdin.write(json.dumps(msg).encode() + b"\n")
        self.process.stdin.flush()
        assert select.select([self.process.stdout], [], [], 18)[0], op
        raw = self.process.stdout.readline(1_500_001)
        assert raw.endswith(b"\n") and len(raw) <= 1_500_000, op
        response = json.loads(raw)
        assert response["sequence"] == self.sequence
        return response

    def frame(self, *, log=True):
        start = time.monotonic()
        reply = self.send("frame")
        assert reply["ok"], reply.get("error")
        data = base64.b64decode(reply["jpeg"], validate=True)
        assert data.startswith(b"\xff\xd8") and data.endswith(b"\xff\xd9") and len(data) <= 1_048_576
        if log:
            print("snapshot bytes/ms", len(data), round((time.monotonic() - start) * 1000, 1))
        return data

    def close(self):
        self.process.stdin.close()
        try:
            self.process.wait(timeout=4)
        except subprocess.TimeoutExpired:
            self.process.kill()
            self.process.wait()
            raise
        finally:
            self.process.stdout.close()


@pytest.mark.skipif(not os.getenv("HEJO_TEST_WINDOW"), reason="requires Mac window executable")
def test_two_real_windows_and_eof():
    program = Path(os.environ["HEJO_TEST_WINDOW"]).resolve(strict=True)
    with pages() as url, ThreadPoolExecutor(max_workers=2) as pool:
        pipes = []
        try:
            for _ in range(2):
                pipes.append(Pipe(program))
            a, b = pipes
            names = ("first", "second")
            starts = [pool.submit(pipe.send, "open", app=name, url=url + "/" + name)
                      for pipe, name in zip(pipes, names)]
            for result in starts:
                assert result.result()["ok"], result.result().get("error")
            first = a.frame()
            assert first != b.frame()
            changes = [pool.submit(pipe.send, "type", app=name, element="field", text="test-" + name)
                       for pipe, name in zip(pipes, names)]
            for result in changes:
                assert result.result()["ok"], result.result().get("error")
            for pipe, name in zip(pipes, names):
                assert not pipe.send("type", app=name, element="secret", text="blocked")["ok"]
                assert pipe.send("click", app=name, element="apply")["ok"]
                observed = pipe.send("observe", app=name)["output"]
                assert "test-" + name in observed
                assert "test-" + ("second" if name == "first" else "first") not in observed
            assert not a.send("observe", app="second")["ok"]
            assert a.frame() != first
            durations, sizes, arrivals = [], [], []
            for i in range(20):
                start = time.monotonic()
                sizes.append(len(a.frame(log=False)))
                arrivals.append(time.monotonic())
                durations.append(1000 * (arrivals[-1] - start))
                time.sleep(0.2)
            print("20 frames, p95 capture ms, max bytes, max arrival gap ms",
                  round(sorted(durations)[18], 1), max(sizes),
                  round(1000 * max(b - a for a, b in zip(arrivals, arrivals[1:])), 1))
            a.close()
            assert a.process.returncode == 0
            assert "test-second" in b.send("observe", app="second")["output"]
        finally:
            for pipe in pipes:
                if pipe.process.poll() is None:
                    pipe.close()
        assert all(p.process.returncode == 0 for p in pipes)


@pytest.mark.skipif(not os.getenv("HEJO_TEST_WINDOW"), reason="requires Mac window executable")
def test_runner_crash_does_not_reopen_or_affect_other_delivery(monkeypatch):
    from hejo_app.device_lifecycle import WindowManager

    program = Path(os.environ["HEJO_TEST_WINDOW"]).resolve(strict=True)
    monkeypatch.setenv("HEJO_WINDOW_EXECUTABLE", str(program))
    with pages() as url:
        monkeypatch.setenv("HEJO_WINDOW_TARGETS", json.dumps({"test": url + "/first"}))
        manager = WindowManager()
        request = dict(id="original", op="observe", payload={"app": "test"}, expires_at=time.time() + 15)
        try:
            assert manager.execute("a", request)["ok"]
            assert manager.execute("b", request)["ok"]
            child = manager._windows["a"].process
            survivor = manager._windows["b"].process
            child.kill()
            child.wait(timeout=5)
            assert not manager.execute("a", dict(request, id="after-exit"))["ok"]
            assert manager.execute("a", dict(request, id="retry"))["error"] == "cancelled"
            assert manager.execute("b", dict(request, id="survivor"))["ok"]
            assert survivor.poll() is None
        finally:
            manager.shutdown()
        assert survivor.poll() is not None


@pytest.mark.skipif(not os.getenv("HEJO_TEST_WINDOW"), reason="requires Mac window executable")
def test_two_managed_windows_and_cancel(monkeypatch):
    from hejo_app.device_lifecycle import WindowManager

    program = Path(os.environ["HEJO_TEST_WINDOW"]).resolve(strict=True)
    monkeypatch.setenv("HEJO_WINDOW_EXECUTABLE", str(program))
    with pages() as url, ThreadPoolExecutor(max_workers=2) as pool:
        names = ("first", "second")
        monkeypatch.setenv("HEJO_WINDOW_TARGETS", json.dumps({n: url + "/" + n for n in names}))
        manager = WindowManager()

        def run(name, step, op, **fields):
            result = manager.execute(name, dict(id=name + str(step), op=op, payload=dict(app=name, **fields),
                                                expires_at=time.time() + 15))
            assert result["ok"], result.get("error")
            return result["output"]

        try:
            calls = [pool.submit(run, name, 1, "type", element="field", text="test-" + name) for name in names]
            for call in calls:
                call.result()
            for name in names:
                assert "test-" + name in run(name, 2, "observe")
            frames = [manager.frame(name) for name in names]
            assert all(frames) and frames[0] != frames[1]
            manager.close("first")
            assert manager.frame("first") is None
            assert "test-second" in run("second", 3, "observe")
        finally:
            manager.shutdown()
