#!/usr/bin/env python3
"""격리 시험용 gh 대역. 등록된 GET 응답 외의 명령은 실행하지 않는다."""
import hashlib
import json
import os
from pathlib import Path
import plistlib
import subprocess
import sys
import zipfile


def seed(directory, repo, archive):
    directory.mkdir(parents=True, exist_ok=True)
    head = subprocess.check_output(["git", "-C", repo, "rev-parse", "HEAD"], text=True).strip()
    with zipfile.ZipFile(archive) as zf:
        plist = plistlib.loads(zf.read("HEJO.app/Contents/Info.plist"))
    version = plist["CFBundleShortVersionString"]
    build = plist["CFBundleVersion"]
    tag = f"v{version}"
    asset = {"name": f"HEJO-{version}-{build}.zip", "state": "uploaded",
             "size": archive.stat().st_size, "digest": "sha256:" + hashlib.sha256(archive.read_bytes()).hexdigest()}
    release = {"tag_name": tag, "draft": False, "prerelease": False, "assets": [asset]}
    responses = {
        "commits/main": {"sha": head},
        "git/matching-refs/tags/v": [{"ref": "refs/tags/" + tag, "object": {"type": "commit", "sha": head}}],
        "releases/latest": release,
        "releases/tags/" + tag: release,
    }
    data = {"repos/example/fixture/" + key: value for key, value in responses.items()}
    (directory / "responses.json").write_text(json.dumps(data), encoding="utf-8")


def main(args):
    if len(args) == 4 and args[0] == "seed" and Path(__file__).name == "fake_github.py":
        seed(*(Path(value) for value in args[1:]))
        return 0
    if len(args) != 6 or args[:5] != ["api", "--hostname", "github.com", "--method", "GET"]:
        return 2
    try:
        path = Path(os.environ["GH_FIXTURE_DIR"]) / "responses.json"
        print(json.dumps(json.loads(path.read_text(encoding="utf-8"))[args[5]]))
    except (KeyError, OSError, ValueError):
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
