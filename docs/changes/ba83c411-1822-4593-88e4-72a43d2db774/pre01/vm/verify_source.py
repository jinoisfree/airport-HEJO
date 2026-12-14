"""Verify one preselected ARM64 input against a detached, signed SHA256SUMS."""

import argparse
import hashlib
from pathlib import Path
import re
import subprocess
import tempfile


def verify(directory, name, sums_sha256, signer):
    if not re.fullmatch(r"[a-zA-Z0-9][a-zA-Z0-9._+-]*", name):
        raise ValueError("invalid filename")
    if not re.search(r"(?:^|[-._+])(?:arm64|aarch64)(?:$|[-._+])", name):
        raise ValueError("ARM64 filename required")
    if not re.fullmatch(r"[A-F0-9]{40}(?:[A-F0-9]{24})?", signer):
        raise ValueError("full signing fingerprint required")

    for item in (name, "SHA256SUMS", "SHA256SUMS.gpg", "release.gpg"):
        path = directory / item
        if path.is_symlink() or not path.is_file() or path.stat().st_nlink != 1:
            raise ValueError("missing or linked input")
    sums = (directory / "SHA256SUMS").read_bytes()
    if hashlib.sha256(sums).hexdigest() != sums_sha256:
        raise ValueError("unexpected release")
    with tempfile.TemporaryDirectory() as home:
        result = subprocess.run(
            ["gpgv", "--homedir", home, "--keyring", str(directory.absolute() / "release.gpg"),
             "--status-fd", "1", str(directory.absolute() / "SHA256SUMS.gpg"), "-"],
            input=sums, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
            timeout=30, check=True, env={"PATH": "/usr/bin:/opt/homebrew/bin", "HOME": home},
        )
    if any(line.startswith((b"[GNUPG:] EXP", b"[GNUPG:] REV", b"[GNUPG:] KEYEXPIRED"))
           for line in result.stdout.splitlines()):
        raise ValueError("expired or revoked signature")
    signatures = [line.split() for line in result.stdout.splitlines()
                  if line.startswith(b"[GNUPG:] VALIDSIG ")]
    if len(signatures) != 1 or len(signatures[0]) < 11 or signatures[0][2] != signer.encode():
        raise ValueError("unexpected signer")
    if signatures[0][9] not in (b"8", b"9", b"10") or signatures[0][10] != b"00":
        raise ValueError("binary signature with SHA-256/384/512 required")

    entries = []
    for line in sums.splitlines():
        match = re.fullmatch(rb"([0-9a-f]{64}) [ *](.+)", line)
        if not match:
            raise ValueError("malformed checksums")
        if match[2] == name.encode():
            entries.append(match[1].decode())
    if len(entries) != 1:
        raise ValueError("missing or duplicate checksum")
    digest = hashlib.sha256()
    with (directory / name).open("rb") as source:
        for block in iter(lambda: source.read(1024 * 1024), b""):
            digest.update(block)
    if digest.hexdigest() != entries[0]:
        raise ValueError("source checksum mismatch")
    return digest.hexdigest()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    parser.add_argument("name")
    parser.add_argument("sums_sha256")
    parser.add_argument("signer")
    try:
        print(verify(**vars(parser.parse_args())))
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        raise SystemExit(f"source rejected ({type(error).__name__})") from None
