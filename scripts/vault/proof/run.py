"""Run with python3 -I scripts/vault/proof/run.py on macOS with Swift and uv."""

import os
from pathlib import Path
import subprocess
import tempfile


with tempfile.TemporaryDirectory() as home:
    os.environ.update(HOME=home, HERMES_HOME=f"{home}/hermes")
    os.mkdir(os.environ["HERMES_HOME"])
    os.chdir(Path(__file__).resolve().parent)
    binary = f"{home}/proof"
    subprocess.run(["swiftc", "Proof.swift", "-o", binary], check=True)
    subprocess.run([
        "uv", "run", "--isolated", "--no-project", "--with", "cryptography==50.0.2",
        "python", "-I", "proof.py", binary,
    ], check=True)
