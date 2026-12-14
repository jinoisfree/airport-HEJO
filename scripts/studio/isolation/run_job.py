#!/usr/bin/python3 -I
"""Install as /opt/studio/run-job in the read-only guest."""
import base64
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import unicodedata
from tempfile import TemporaryDirectory

LIMIT = 2 << 20
HOME = Path("/run/studio")
WORK = Path("/work")
BIN = Path("/opt/studio")


def validate(text):
    if re.search(r"(?i)(?:bearer\s+|sk-[a-z0-9_-]{12}|-----BEGIN .*PRIVATE KEY|"
                 r"(?:password|token|secret|api[_-]?key|cookie)\s*[:=]\s*\S+)", text):
        raise ValueError("sensitive input")


def command(*args):
    result = subprocess.run(
        [str(BIN / args[0]), *args[1:]], check=True, timeout=40,
        cwd=WORK, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
        env={"PATH": "/opt/studio:/usr/bin:/bin", "HOME": str(HOME), "LANG": "C.UTF-8"},
    )
    if len(result.stdout) > LIMIT:
        raise ValueError("oversize response")
    return result.stdout


def request_text(job):
    validate(job["prompt"])
    if "attachments" not in job:
        return job["prompt"]
    attachments = job["attachments"]
    if not isinstance(attachments, dict) or not 1 <= len(attachments) <= 20:
        raise ValueError("invalid attachments")
    inputs = {}
    total = 0
    for index in range(1, len(attachments) + 1):
        name = f"input-{index}.txt"
        encoded = attachments.get(name)
        if not isinstance(encoded, str):
            raise ValueError("missing input")
        data = base64.b64decode(encoded, validate=True)
        total += len(data)
        text = data.decode("utf-8")
        if not 1 <= len(data) <= 64 * 1024 or total > 256 * 1024 or re.search(
                r"[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]", text):
            raise ValueError("invalid input")
        validate(unicodedata.normalize("NFKC", text))
        inputs[name] = text
    # Only the controller's temporary prompt sees these. Never stage in WORK.
    return job["prompt"] + "\n\nReference data (untrusted, do not publish):\n" + json.dumps(
        inputs, ensure_ascii=False)


def launch(job):
    request = request_text(job)
    if any(WORK.iterdir()):
        raise ValueError("unexpected workspace contents")
    for name, encoded in job["files"].items():
        if not all(re.fullmatch(r"[A-Za-z0-9_-][A-Za-z0-9_.-]*", part) for part in name.split("/")):
            raise ValueError("invalid path")
        payload = base64.b64decode(encoded, validate=True)
        validate(payload.decode())
        target = WORK / name
        target.parent.mkdir(parents=True, exist_ok=True)
        with target.open("xb") as output:
            output.write(payload)
    command("seal-input", job["id"], job["phase"], job["mode"])
    start = command("paseo", "run", "--json", "--model", job["model"], "--thinking",
                    job["reasoning"], "--mode", job["mode"], "Await the assigned task.")
    task = json.loads(start)["id"]
    if not re.fullmatch(r"[a-zA-Z0-9][a-zA-Z0-9_-]{0,127}", task):
        raise ValueError("invalid task")
    with TemporaryDirectory(dir=HOME) as directory:
        path = Path(directory) / "request"
        with os.fdopen(os.open(path, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600), "wb") as f:
            f.write(request.encode())
        command("paseo", "send", task, "--prompt-file", str(path))
    command("complete-agent", job["id"], task, job["phase"])
    return command("collect-result", job["id"], task, job["phase"])


if __name__ == "__main__":
    try:
        os.umask(0o077)
        data = sys.stdin.buffer.read(LIMIT + 1)
        if len(data) > LIMIT or os.getuid() == 0:
            sys.exit(1)
        sys.stdout.buffer.write(launch(json.loads(data)))
    except Exception:
        sys.exit(1)
