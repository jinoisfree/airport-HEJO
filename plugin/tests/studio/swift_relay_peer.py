"""Swift 도구 중계 시험용 프로세스. 합성 파일은 전송만 한다."""

import base64
import json
from pathlib import Path
import signal
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent))
from swift_consent_peer import self_identity
from hejo_app.errors import ApiError
from hejo_app.studio.bridge import _canonical, _digest
from hejo_app.studio.tool_relay import tool_packages


def main():
    base = Path(sys.argv[1])
    print(json.dumps(self_identity()), flush=True)
    helper = json.loads(sys.stdin.readline())
    mode = helper["mode"]
    if mode not in ("valid", "reject"):
        return False
    pin = (bytes.fromhex(helper["token"]), helper["cdhash"])
    packages = tool_packages(base, pin, lambda: True)

    manifest = dict(kind="tool", name="demo", version="1.0.0", description="", features=[],
                    service="", scopes=[], dependencies=[])
    files = {"manifest.json": _canonical(manifest), "src/a10.py": b"# A", "src/a2.py": b"# B"}
    digest = _digest(_canonical({k: base64.b64encode(v).decode() for k, v in files.items()}))
    record = dict(manifest, sha256=digest, commit="a" * 40)
    try:
        result = packages.run_verified(
            record, files, dict(action="invoke", input="시험/😀"), lambda: record)
    except ApiError as error:
        return mode == "reject" and error.status in (403, 503)
    return mode == "valid" and result == {"version": "1.0.0", "output": "완료/😀"}


if __name__ == "__main__":
    signal.alarm(12)
    try:
        passed = main()
    except Exception as error:
        print(type(error).__name__, file=sys.stderr)
        passed = False
    sys.exit(0 if passed else 1)
