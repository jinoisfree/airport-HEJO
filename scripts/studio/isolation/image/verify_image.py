"""Verify a development-v2 guest image directory against an approved manifest hash.

usage: python3 -I verify_image.py <image dir> <expected manifest sha256> [--shallow]

The directory must contain exactly Image, root.img and manifest.json: single-link regular files
without write permission bits, not symbolic links. The rules up to "hashes" are the ones the app
(StudioVM) applies before boot; the deep check additionally opens root.img and confirms that the
guest executor and observer inside it are the ones named in the manifest.

Exit 0 prints IMAGE_OK <manifest sha256>; any failure prints IMAGE_REJECTED <code> and exits 1.
"""
import gzip
import hashlib
import json
import os
import re
import stat
import sys

PURPOSE = "development-v2"
NAMES = ("Image", "manifest.json", "root.img")
KEYS = {"purpose", "kernel", "root", "executor", "observer"}
COMPONENT_KEYS = {"source", "version", "sha256"}
LEGACY_KEYS = {"paseo", "provider"}
SHA = re.compile(r"[0-9a-f]{64}")
SOURCE = re.compile(r"[A-Za-z0-9][A-Za-z0-9._+~:/-]{0,255}")
VERSION = re.compile(r"[A-Za-z0-9][A-Za-z0-9._+~:-]{0,127}")
MANIFEST_MAX = 16384
KERNEL_MIN, KERNEL_MAX = 64, 256 << 20
ROOT_MIN, ROOT_MAX = 32, 512 << 20
ROOT_UNPACKED_MAX = 2 << 30
GUEST_PATHS = {"executor": "opt/studio/executor.py", "observer": "opt/studio/observer.py"}


class ImageRejected(Exception):
    pass


def check(condition, code):
    if not condition:
        raise ImageRejected(code)


def _no_duplicates(pairs):
    keys = [k for k, _ in pairs]
    check(len(keys) == len(set(keys)), "manifest_json")
    return dict(pairs)


def parse_manifest(data):
    """Apply the manifest format rules to raw manifest bytes. Returns the manifest dict."""
    check(len(data) <= MANIFEST_MAX, "manifest_size")
    try:
        manifest = json.loads(data.decode("utf-8"), object_pairs_hook=_no_duplicates)
    except (UnicodeDecodeError, ValueError):
        raise ImageRejected("manifest_json") from None
    check(isinstance(manifest, dict), "manifest_json")
    check("purpose" in manifest and not LEGACY_KEYS & set(manifest), "legacy_format")
    check(manifest["purpose"] != "tool-v1", "tool_manifest")
    check(manifest["purpose"] == PURPOSE, "purpose")
    check(set(manifest) == KEYS, "keys")
    for name in sorted(KEYS - {"purpose"}):
        item = manifest[name]
        check(isinstance(item, dict) and set(item) == COMPONENT_KEYS, "component_keys")
        check(all(isinstance(item[k], str) for k in COMPONENT_KEYS), "component_value")
        check(SOURCE.fullmatch(item["source"]) and VERSION.fullmatch(item["version"])
              and SHA.fullmatch(item["sha256"]), "component_value")
    return manifest


def _open(directory_fd, name):
    try:
        fd = os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=directory_fd)
    except OSError:
        raise ImageRejected("not_regular") from None
    meta = os.fstat(fd)
    if not stat.S_ISREG(meta.st_mode) or meta.st_nlink != 1:
        os.close(fd)
        raise ImageRejected("not_regular")
    if meta.st_mode & 0o222:
        os.close(fd)
        raise ImageRejected("writable")
    return fd, meta


def _digest(fd, head=0):
    digest, first = hashlib.sha256(), b""
    with os.fdopen(fd, "rb", closefd=False) as stream:
        while True:
            block = stream.read(1 << 20)
            if not block:
                break
            if len(first) < head:
                first += block[:head - len(first)]
            digest.update(block)
    return digest.hexdigest(), first


def cpio_members(data):
    """Yield (name, mode, uid, gid, body) from an uncompressed newc archive."""
    offset = 0
    while True:
        check(offset + 110 <= len(data) and data[offset:offset + 6] == b"070701", "root_format")
        try:
            fields = [int(data[offset + 6 + 8 * i: offset + 14 + 8 * i], 16) for i in range(13)]
        except ValueError:
            raise ImageRejected("root_format") from None
        mode, uid, gid, size, namesize = fields[1], fields[2], fields[3], fields[6], fields[11]
        start = offset + 110
        name = data[start:start + namesize - 1].decode("utf-8", "replace")
        offset = start + namesize
        offset += -offset % 4
        body = data[offset:offset + size]
        check(len(body) == size, "root_format")
        offset += size
        offset += -offset % 4
        if name == "TRAILER!!!":
            return
        yield name, mode, uid, gid, body


def check_root(fd, manifest):
    """Deep check: root.img is a gzip newc archive whose guest programs match the manifest."""
    os.lseek(fd, 0, os.SEEK_SET)
    with os.fdopen(os.dup(fd), "rb") as raw, gzip.GzipFile(fileobj=raw, mode="rb") as stream:
        try:
            data = stream.read(ROOT_UNPACKED_MAX + 1)
        except (OSError, EOFError):
            raise ImageRejected("root_format") from None
    check(len(data) <= ROOT_UNPACKED_MAX, "root_size")
    seen, found = set(), {}
    wanted = {path: key for key, path in GUEST_PATHS.items()}
    for name, mode, uid, gid, body in cpio_members(data):
        check(name not in seen and not name.startswith("/") and ".." not in name.split("/"), "root_entries")
        seen.add(name)
        check(uid == 0 and gid == 0, "root_owner")
        check(not mode & 0o7000 and (stat.S_ISLNK(mode) or not mode & 0o022), "root_mode")
        if name in wanted:
            check(stat.S_ISREG(mode), "root_guest")
            found[wanted[name]] = hashlib.sha256(body).hexdigest()
        if name == "init":
            check(stat.S_ISREG(mode) and mode & 0o100, "root_init")
    check("init" in seen, "root_init")
    for key in GUEST_PATHS:
        check(found.get(key) == manifest[key]["sha256"], "root_guest")


def verify(directory, expected, deep=True):
    """Verify an image directory. Returns the manifest; raises ImageRejected(code)."""
    check(isinstance(expected, str) and SHA.fullmatch(expected), "expected_hash")
    try:
        directory_fd = os.open(directory, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    except OSError:
        raise ImageRejected("directory") from None
    try:
        check(sorted(os.listdir(directory_fd)) == sorted(NAMES), "entries")
        fd, meta = _open(directory_fd, "manifest.json")
        try:
            check(meta.st_size <= MANIFEST_MAX, "manifest_size")
            with os.fdopen(os.dup(fd), "rb") as stream:
                data = stream.read(MANIFEST_MAX + 1)
        finally:
            os.close(fd)
        check(hashlib.sha256(data).hexdigest() == expected, "manifest_hash")
        manifest = parse_manifest(data)
        fd, meta = _open(directory_fd, "Image")
        try:
            check(KERNEL_MIN <= meta.st_size <= KERNEL_MAX, "kernel_size")
            digest, head = _digest(fd, 0x40)
        finally:
            os.close(fd)
        check(head[0x38:0x3C] == b"ARMd", "kernel_magic")
        check(digest == manifest["kernel"]["sha256"], "kernel_hash")
        fd, meta = _open(directory_fd, "root.img")
        try:
            check(ROOT_MIN <= meta.st_size <= ROOT_MAX, "root_size")
            digest, head = _digest(fd, 3)
            check(head == b"\x1f\x8b\x08", "root_magic")
            check(digest == manifest["root"]["sha256"], "root_hash")
            if deep:
                check_root(fd, manifest)
        finally:
            os.close(fd)
    finally:
        os.close(directory_fd)
    return manifest


def main(argv):
    if len(argv) not in (3, 4) or (len(argv) == 4 and argv[3] != "--shallow"):
        print(__doc__.strip().splitlines()[2], file=sys.stderr)
        return 2
    try:
        verify(argv[1], argv[2], deep=len(argv) == 3)
    except ImageRejected as error:
        print("IMAGE_REJECTED %s" % error)
        return 1
    except OSError as error:
        print("IMAGE_REJECTED io_%s" % type(error).__name__)
        return 1
    print("IMAGE_OK %s" % argv[2])
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
