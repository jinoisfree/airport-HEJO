"""Private socket pair fixture. Never execute the synthetic package."""
import base64
from pathlib import Path
import signal
import socket
import sys

root = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(root / "plugin"))
sys.path.insert(0, str(root / "scripts/studio/isolation"))
import tool_guest
from hejo_app.studio.bridge import _canonical, _digest
from hejo_app.studio.packages import LocalPackages


class Observer:
    def prepare(self, identity):
        return True

    def observe(self, identity, bundle, text):
        assert bundle == files and text == "입력/😀\n"
        return dict(identity, state="exited", writersStopped=True, exitCode=0, output="완료/😀")


def exchange(request, authorize):
    authorize()
    stream.write(request + b"\n")
    stream.flush()
    tool_guest.serve(stream, Observer())
    return stream.readline().rstrip(b"\n")


signal.alarm(10)
manifest = dict(kind="tool", name="demo", version="1.0.0", description="", features=[],
                service="", scopes=[], dependencies=[])
files = {"manifest.json": _canonical(manifest), "src/a10.py": b"# A", "src/a2.py": b"# B"}
digest = _digest(_canonical({k: base64.b64encode(v).decode() for k, v in files.items()}))
record = dict(manifest, sha256=digest, commit="a" * 40)
with socket.socket(fileno=0) as peer, peer.makefile("rwb") as stream:
    result = LocalPackages.with_transport(exchange).run_verified(
        record, files, dict(action="invoke", input="입력/😀\n"), lambda: record)
    assert result == {"version": "1.0.0", "output": "완료/😀"}
