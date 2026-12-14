"""Verify pinned ARM64 .deb inputs offline against a signed apt InRelease chain."""

import argparse
from datetime import datetime, timezone
from email.utils import parsedate_to_datetime
import hashlib
import json
from pathlib import Path
import lzma
import re
import subprocess
import tempfile

FPR = re.compile(r"[A-F0-9]{40}")
NAME = re.compile(r"[a-z0-9][a-z0-9.+-]*")
DEB = re.compile(r"[a-zA-Z0-9][a-zA-Z0-9._+~-]*\.deb")
BAD_STATUS = (b"EXPSIG", b"EXPKEYSIG", b"REVKEYSIG", b"BADSIG", b"ERRSIG")
MAX_PACKAGES = 256 * 1024 * 1024


class Rejected(Exception):
    pass


def check(condition, code):
    if not condition:
        raise Rejected(code)


def regular(path):
    check(not path.is_symlink() and path.is_file() and path.stat().st_nlink == 1, "missing_or_linked_input")
    return path


def sha256(path):
    digest = hashlib.sha256()
    with path.open("rb") as source:
        for block in iter(lambda: source.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest()


def signed_payload(data):
    """Return the dash-unescaped text of the single clearsigned block, refusing anything outside it."""
    try:
        lines = data.decode("utf-8").split("\n")
    except UnicodeDecodeError:
        raise Rejected("inrelease_encoding") from None
    lines = [line.rstrip("\r") for line in lines]
    start = 0
    while start < len(lines) and not lines[start].strip():
        start += 1
    check(start < len(lines) and lines[start] == "-----BEGIN PGP SIGNED MESSAGE-----", "inrelease_not_clearsigned")
    index = start + 1
    while index < len(lines) and lines[index]:
        check(re.fullmatch(r"Hash: [A-Z0-9]+(?:, ?[A-Z0-9]+)*", lines[index]), "inrelease_armor_header")
        index += 1
    check(index < len(lines), "inrelease_truncated")
    body = []
    for index in range(index + 1, len(lines)):
        line = lines[index]
        if line == "-----BEGIN PGP SIGNATURE-----":
            break
        if line.startswith("-"):
            check(line.startswith("- "), "inrelease_unescaped_dash")
            line = line[2:]
        body.append(line)
    else:
        raise Rejected("inrelease_truncated")
    rest = lines[index + 1:]
    ends = [i for i, line in enumerate(rest) if line == "-----END PGP SIGNATURE-----"]
    check(len(ends) == 1, "inrelease_signature_armor")
    check(not any(line.startswith("-----") for line in rest[:ends[0]]), "inrelease_signature_armor")
    check(not any(line.strip() for line in rest[ends[0] + 1:]), "inrelease_content_outside_signature")
    return "\n".join(body)


def stanzas(text):
    """Parse deb822 text into a list of dicts with continuation lines kept as lists."""
    result, current, key = [], {}, None
    for line in text.split("\n") + [""]:
        if not line.strip():
            if current:
                result.append(current)
            current, key = {}, None
        elif line[0] in " \t":
            check(key is not None, "deb822_continuation")
            current[key].append(line.strip())
        else:
            match = re.fullmatch(r"([A-Za-z0-9][A-Za-z0-9_-]*):[ \t]*(.*)", line)
            check(match, "deb822_field")
            key = match[1].lower()
            check(key not in current, "deb822_duplicate_field")
            current[key] = [match[2].strip()]
    return result


def verify_signature(directory, pins):
    with tempfile.TemporaryDirectory() as home:
        result = subprocess.run(
            ["gpgv", "--homedir", home, "--status-fd", "1",
             "--keyring", str(directory.absolute() / "pin.gpg"), str(directory.absolute() / "InRelease")],
            stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=60,
            env={"PATH": "/usr/bin:/usr/local/bin:/opt/homebrew/bin", "HOME": home, "LC_ALL": "C"},
        )
    check(result.returncode == 0, "signature_gpgv_failed")
    groups = []
    for line in result.stdout.splitlines():
        fields = line.split()
        if len(fields) < 2 or fields[0] != b"[GNUPG:]":
            continue
        if fields[1] == b"NEWSIG" or not groups:
            groups.append([])
        groups[-1].append(fields[1:])
    trusted = 0
    for group in groups:
        kinds = {fields[0] for fields in group}
        valid = [fields for fields in group if fields[0] == b"VALIDSIG"]
        pinned = any(len(v) > 1 and v[1].decode() in pins or len(v) > 10 and v[10].decode() in pins
                     for v in valid)
        if kinds.intersection(BAD_STATUS):
            check(not pinned, "signature_expired_revoked_or_bad")
            continue
        if not pinned or b"GOODSIG" not in kinds:
            continue
        check(len(valid) == 1 and len(valid[0]) >= 11, "signature_status")
        check(valid[0][8] in (b"8", b"9", b"10"), "signature_weak_digest")
        check(valid[0][9] == b"01", "signature_not_cleartext")
        trusted += 1
    check(trusted >= 1, "signature_unpinned")


def verify(directory, baseline_path):
    baseline = json.loads(Path(baseline_path).read_text(encoding="utf-8"))
    check(isinstance(baseline, dict), "baseline_invalid")
    pins = baseline.get("fingerprints")
    check(isinstance(pins, list) and pins and all(isinstance(p, str) and FPR.fullmatch(p) for p in pins),
          "baseline_fingerprints")
    arch = baseline.get("architecture")
    check(isinstance(arch, str) and NAME.fullmatch(arch) and arch != "all", "baseline_architecture")
    packages_path = baseline.get("packages_path")
    check(isinstance(packages_path, str) and re.fullmatch(r"[A-Za-z0-9._/-]+/Packages\.xz", packages_path)
          and ".." not in packages_path.split("/"), "baseline_packages_path")
    packages = baseline.get("packages")
    check(isinstance(packages, list) and packages, "baseline_packages")
    for item in packages:
        check(isinstance(item, dict) and isinstance(item.get("name"), str) and NAME.fullmatch(item["name"])
              and isinstance(item.get("version"), str) and re.fullmatch(r"[A-Za-z0-9.+~:-]+", item["version"])
              and isinstance(item.get("filename"), str) and DEB.fullmatch(item["filename"])
              and isinstance(item.get("sha256"), str) and re.fullmatch(r"[0-9a-f]{64}", item["sha256"])
              and item.get("architecture", arch) in (arch, "all"), "baseline_package_entry")
    check(len({item["filename"] for item in packages}) == len(packages), "baseline_duplicate_filename")
    if "now" in baseline:
        try:
            now = datetime.fromisoformat(baseline["now"])
        except (TypeError, ValueError):
            raise Rejected("baseline_now") from None
        check(now.tzinfo is not None, "baseline_now")
    else:
        now = datetime.now(timezone.utc)

    inrelease = regular(directory / "InRelease")
    regular(directory / "pin.gpg")
    packages_xz = regular(directory / "Packages.xz")
    inrelease_sha = sha256(inrelease)
    if "inrelease_sha256" in baseline:
        check(baseline["inrelease_sha256"] == inrelease_sha, "inrelease_unexpected")

    # 1. Signature by a pinned, unexpired, unrevoked key with a strong digest.
    verify_signature(directory, set(pins))

    # 2. Release fields from the signed block only.
    release = stanzas(signed_payload(inrelease.read_bytes()))
    check(len(release) == 1, "release_stanza")
    release = release[0]
    check(release.get("suite", [""])[0] and release.get("codename", [""])[0], "release_suite_codename")
    if "valid-until" in release:
        try:
            until = parsedate_to_datetime(release["valid-until"][0])
        except (TypeError, ValueError, IndexError):
            raise Rejected("release_valid_until") from None
        check(until.tzinfo is not None and until > now, "release_expired")
    check(arch in release.get("architectures", [""])[0].split(), "release_architecture")

    # 3. Packages.xz hash and size from the signed SHA256 list.
    entries = []
    for line in release.get("sha256", [])[1:]:
        match = re.fullmatch(r"([0-9a-f]{64})\s+([0-9]+)\s+(\S+)", line)
        check(match, "release_sha256_line")
        if match[3] == packages_path:
            entries.append((match[1], int(match[2])))
    check(len(entries) == 1, "release_packages_entry")
    check(packages_xz.stat().st_size == entries[0][1] and sha256(packages_xz) == entries[0][0],
          "packages_checksum_mismatch")

    # 4. Pinned packages, each hashed against the signed index and the baseline.
    try:
        decompressor = lzma.LZMADecompressor(format=lzma.FORMAT_XZ)
        text = decompressor.decompress(packages_xz.read_bytes(), max_length=MAX_PACKAGES)
        check(decompressor.eof and not decompressor.unused_data, "packages_decompress")
        index = stanzas(text.decode("utf-8"))
    except (lzma.LZMAError, UnicodeDecodeError):
        raise Rejected("packages_decompress") from None
    lines = []
    for item in packages:
        want_arch = item.get("architecture", arch)
        matches = [s for s in index if s.get("package") == [item["name"]] and s.get("version") == [item["version"]]
                   and s.get("architecture") == [want_arch]]
        check(len(matches) == 1, "packages_entry_missing")
        stanza = matches[0]
        check(stanza.get("filename", [""])[0].rsplit("/", 1)[-1] == item["filename"], "packages_filename_mismatch")
        check(stanza.get("sha256") == [item["sha256"]], "packages_sha256_mismatch")
        deb = regular(directory / item["filename"])
        with deb.open("rb") as source:
            check(source.read(8) == b"!<arch>\n", "deb_not_ar")
        if "size" in stanza:
            check(stanza["size"] == [str(deb.stat().st_size)], "deb_size_mismatch")
        check(sha256(deb) == item["sha256"], "deb_checksum_mismatch")
        lines.append(f"{item['name']} {item['version']} {item['sha256']}")

    # 5. No unlisted .deb inputs.
    listed = {item["filename"] for item in packages}
    check(all(path.name in listed for path in directory.iterdir() if path.name.endswith(".deb")), "deb_unlisted")
    return lines + [f"APT_CHAIN_OK {inrelease_sha}"]


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    parser.add_argument("baseline", type=Path)
    arguments = parser.parse_args()
    try:
        print("\n".join(verify(arguments.directory, arguments.baseline)))
    except Rejected as error:
        raise SystemExit(f"APT_CHAIN_REJECTED {error}") from None
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        raise SystemExit(f"APT_CHAIN_REJECTED {type(error).__name__}") from None
