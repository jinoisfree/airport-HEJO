"""Offline, deterministic builder for the development-v2 guest image (stdlib only, no network).

usage:
  python3 -I -B build_image.py --inputs DIR --baseline FILE --out DIR [--record FILE]
  python3 -I -B build_image.py --inputs DIR --baseline FILE --check-reproducible [--out DIR]

DIR holds InRelease, Packages.xz, pin.gpg and exactly the pinned .deb files; FILE is the pinned
baseline (see apt_chain.py). The apt chain is verified first and any failure refuses the build.
The builder then assembles, without unpacking anything onto the host disk:

  Image          raw arm64 kernel ("ARMd" at 0x38) from the single linux-image-* package
                 (raw, gzip or EFI zboot/gzip vmlinuz)
  root.img       gzip newc cpio (fixed uid/gid 0, mtime 0, sorted entries, gzip mtime 0) holding
                 only files from the verified packages, four kernel modules from the verified
                 kernel package, generated account files and ../guest/{init,executor.py,observer.py}
  manifest.json  {"purpose": "development-v2", kernel, root, executor, observer}, each
                 {source, version, sha256}

All three outputs are 0444. The builder cannot approve an image: it only prints the manifest
SHA256, which a separate release approver checks and signs.
"""
import argparse
import gzip
import hashlib
import io
import json
import lzma
import os
from pathlib import Path
import re
import shutil
import stat
import sys
import tarfile
import tempfile
import zlib

HERE = Path(__file__).resolve().parent
if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))
import apt_chain  # noqa: E402
import verify_image  # noqa: E402

GUEST = HERE.parent / "guest"
PURPOSE = "development-v2"
ROOT_LAYOUT = "studio-root.2"
GUEST_FILES = (("init", "init", 0o755), ("executor.py", "opt/studio/executor.py", 0o644),
               ("observer.py", "opt/studio/observer.py", 0o644))
MODULES = (("net/vmw_vsock/vsock.ko", "vsock.ko"),
           ("net/vmw_vsock/vmw_vsock_virtio_transport_common.ko", "vmw_vsock_virtio_transport_common.ko"),
           ("net/vmw_vsock/vmw_vsock_virtio_transport.ko", "vmw_vsock_virtio_transport.ko"),
           ("drivers/char/hw_random/virtio-rng.ko", "virtio-rng.ko"))
ACCOUNTS = (("root", 0, "/root"), ("studio-control", 100, "/nonexistent"),
            ("studio-agent", 200, "/tmp"), ("studio-observer", 300, "/nonexistent"))
DIRECTORIES = ("usr/bin", "usr/sbin", "usr/lib", "usr/lib/modules/studio", "proc", "sys", "dev",
               "run", "work", "tmp", "etc", "root", "opt/studio")
DROP_PREFIX = (
    "usr/share/doc", "usr/share/man", "usr/share/lintian", "usr/share/initramfs-tools", "usr/share/bug",
    "usr/lib/aarch64-linux-gnu/gconv", "usr/lib/binfmt.d",
)
DROP_RE = re.compile(r"usr/lib/python3\.[0-9]+/(test|idlelib|ensurepip|venv|turtledemo|tkinter)(/|$)"
                     r"|usr/lib/python3\.[0-9]+/lib-dynload/(_test|_xxtest|xx|_ctypes_test)"
                     r"|.*/__pycache__(/|$)")
BUSYBOX_NEEDS = ("sh", "mount", "insmod", "poweroff", "chown", "chmod", "mkdir", "grep", "cut", "ls",
                 "touch", "sync", "sleep", "uname", "kill", "cat", "echo")
MAX_MEMBER = 512 << 20


class BuildError(Exception):
    pass


def fail(message):
    raise BuildError(message)


def sha256(data):
    return hashlib.sha256(data).hexdigest()


# --------------------------------------------------------------------------- .deb reading

def ar_members(blob):
    if blob[:8] != b"!<arch>\n":
        fail("not an ar archive")
    offset = 8
    while offset + 60 <= len(blob):
        header = blob[offset:offset + 60]
        if header[58:60] != b"`\n":
            fail("bad ar header")
        name = header[:16].decode("ascii", "replace").strip().rstrip("/")
        size = int(header[48:58].decode("ascii").strip())
        offset += 60
        if offset + size > len(blob):
            fail("truncated ar member")
        yield name, blob[offset:offset + size]
        offset += size + (size & 1)


def data_tar(blob):
    for name, data in ar_members(blob):
        if not name.startswith("data.tar"):
            continue
        if name == "data.tar.xz":
            raw = lzma.decompress(data)
        elif name == "data.tar.gz":
            raw = gzip.decompress(data)
        elif name == "data.tar":
            raw = data
        else:
            fail("unsupported data member " + name)
        return tarfile.open(fileobj=io.BytesIO(raw), mode="r:")
    fail("no data.tar member")


def deb_entries(blob):
    """Yield (path, TarInfo, bytes or None) for data.tar members, in archive order."""
    archive = data_tar(blob)
    for info in archive.getmembers():
        name = info.name
        while name.startswith("./"):
            name = name[2:]
        name = name.strip("/")
        if name in ("", "."):
            continue
        if info.size > MAX_MEMBER:
            fail("oversize member " + name)
        data = archive.extractfile(info).read() if info.isreg() else None
        yield name, info, data


# --------------------------------------------------------------------------- kernel

def kernel_image(blob):
    """Return (raw arm64 Image bytes, format) from a raw, gzip or EFI zboot(gzip) vmlinuz."""
    if blob[0x38:0x3C] == b"ARMd":
        return blob, "raw"
    if blob[:2] == b"\x1f\x8b":
        image, kind = gzip.decompress(blob), "gzip"
    elif blob[:2] == b"MZ" and blob[4:8] == b"zimg":
        offset = int.from_bytes(blob[8:12], "little")
        size = int.from_bytes(blob[12:16], "little")
        method = blob[0x18:0x20].rstrip(b"\0")
        payload = blob[offset:offset + size]
        if method != b"gzip" or payload[:2] != b"\x1f\x8b" or len(payload) != size:
            fail("unsupported zboot payload")
        decompressor = zlib.decompressobj(31)
        image = decompressor.decompress(payload)
        if not decompressor.eof:
            fail("truncated zboot payload")
        kind = "zboot-gzip"
    else:
        fail("unknown kernel format")
    if image[0x38:0x3C] != b"ARMd":
        fail("decompressed kernel lacks ARMd magic")
    return image, kind


def module_info(raw):
    info = {}
    for item in raw.split(b"\0"):
        for key in (b"vermagic=", b"depends="):
            if item.startswith(key) and key.decode()[:-1] not in info:
                info[key.decode()[:-1]] = item[len(key):].decode("utf-8", "replace")
    return info


# --------------------------------------------------------------------------- root tree

class Tree:
    def __init__(self):
        self.entries = {}  # path -> (kind, mode, payload, rdev)

    def _parents(self, path):
        parts = path.split("/")
        for index in range(1, len(parts)):
            parent = "/".join(parts[:index])
            if parent not in self.entries:
                self.entries[parent] = ("dir", 0o755, None, None)
            elif self.entries[parent][0] != "dir":
                fail("parent is not a directory: " + parent)

    def add(self, path, kind, mode=0o644, payload=None, rdev=None):
        path = path.strip("/")
        if not path or any(part in ("", ".", "..") for part in path.split("/")):
            fail("bad path " + repr(path))
        if kind == "dir":
            mode = 0o755
        elif kind == "file":
            mode = 0o755 if mode & 0o111 else 0o644
        elif kind == "sym":
            mode = 0o777
        self._parents(path)
        entry = (kind, mode, payload, rdev)
        old = self.entries.get(path)
        if old is not None and old != entry and not (old[0] == kind == "dir"):
            fail("conflicting entry " + path)
        self.entries[path] = entry

    def cpio(self):
        out = io.BytesIO()
        inode = 1
        for path in sorted(self.entries, key=lambda p: p.split("/")):
            kind, mode, payload, rdev = self.entries[path]
            if kind == "dir":
                bits, body, links = stat.S_IFDIR | mode, b"", 2
            elif kind == "file":
                bits, body, links = stat.S_IFREG | mode, payload, 1
            elif kind == "sym":
                bits, body, links = stat.S_IFLNK | 0o777, payload.encode(), 1
            elif kind == "chr":
                bits, body, links = stat.S_IFCHR | mode, b"", 1
            else:
                fail("unknown kind " + kind)
            major, minor = rdev or (0, 0)
            name = path.encode() + b"\0"
            header = "070701" + "".join("%08X" % v for v in (
                inode, bits, 0, 0, links, 0, len(body), 0, 0, major, minor, len(name), 0))
            out.write(header.encode() + name + b"\0" * (-(110 + len(name)) % 4))
            out.write(body + b"\0" * (-len(body) % 4))
            inode += 1
        name = b"TRAILER!!!\0"
        out.write(("070701" + "".join("%08X" % v for v in (0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, len(name), 0)))
                  .encode() + name + b"\0" * (-(110 + len(name)) % 4))
        raw = out.getvalue()
        raw += b"\0" * (-len(raw) % 512)
        packed = io.BytesIO()
        with gzip.GzipFile(filename="", mode="wb", fileobj=packed, compresslevel=9, mtime=0) as stream:
            stream.write(raw)
        return packed.getvalue(), len(raw)


def busybox_applets(binary):
    marker = b"[\x00[[\x00"
    if binary.count(marker) != 1:
        fail("busybox applet table not found")
    names = []
    for token in binary[binary.find(marker):][:16384].split(b"\0"):
        if not re.fullmatch(rb"[a-z0-9_.\[\]-]+", token):
            break
        names.append(token.decode())
    missing = [name for name in BUSYBOX_NEEDS if name not in names]
    if missing:
        fail("busybox lacks " + ",".join(missing))
    return names


def guest_version(data):
    match = re.search(rb'^VERSION = "([0-9]+\.[0-9]+\.[0-9]+)"$', data, re.M)
    if not match:
        fail("guest program has no VERSION")
    return match[1].decode()


# --------------------------------------------------------------------------- build

def build(inputs, baseline, out, guest=GUEST):
    """Verify inputs, then write Image, root.img and manifest.json into a new directory out."""
    inputs, out, guest = Path(inputs), Path(out), Path(guest)
    try:
        chain = apt_chain.verify(inputs, baseline)
    except apt_chain.Rejected as error:
        fail("apt_chain " + str(error))
    except (OSError, ValueError) as error:
        fail("apt_chain " + type(error).__name__)
    kernels = [p for p in chain["packages"] if p["name"].startswith("linux-image-")]
    if len(kernels) != 1:
        fail("exactly one linux-image package is required")
    tree = Tree()
    for directory in DIRECTORIES:
        tree.add(directory, "dir")
    for link, target in (("bin", "usr/bin"), ("sbin", "usr/sbin"), ("lib", "usr/lib")):
        tree.add(link, "sym", payload=target)
    tree.add("dev/console", "chr", 0o600, rdev=(5, 1))
    record = {"inputs": [], "kernel": {}, "modules": [], "skipped": 0}
    image = None
    for package in sorted(chain["packages"], key=lambda p: p["filename"]):
        blob = (inputs / package["filename"]).read_bytes()
        if sha256(blob) != package["sha256"]:  # bytes actually used must be the verified bytes
            fail("input changed after verification: " + package["filename"])
        record["inputs"].append({"file": package["filename"], "sha256": package["sha256"]})
        if package is kernels[0]:
            image, release = None, None
            modules = {}
            for name, info, data in deb_entries(blob):
                if name.startswith("boot/vmlinuz-") and info.isreg():
                    if image is not None:
                        fail("several kernels in package")
                    release = name[len("boot/vmlinuz-"):]
                    image, kind = kernel_image(data)
                    record["kernel"] = {"release": release, "format": kind, "vmlinuz_sha256": sha256(data)}
                for source, target in MODULES:
                    if info.isreg() and name.startswith("usr/lib/modules/") and name.endswith("/" + source + ".xz"):
                        modules[target] = lzma.decompress(data)
            if image is None:
                fail("kernel package has no vmlinuz")
            loaded = set()
            for _, target in MODULES:
                raw = modules.get(target)
                if raw is None:
                    fail("kernel package lacks module " + target)
                info = module_info(raw)
                if not info.get("vermagic", "").startswith(release + " "):
                    fail("module vermagic mismatch " + target)
                needs = {d.replace("-", "_") for d in info.get("depends", "").split(",") if d}
                if not needs <= loaded:
                    fail("module dependency order " + target)
                loaded.add(target[:-3].replace("-", "_"))
                tree.add("usr/lib/modules/studio/" + target, "file", 0o644, raw)
                record["modules"].append({"module": target, "sha256": sha256(raw), "vermagic": info["vermagic"]})
            kernel_package = package
            continue
        for name, info, data in deb_entries(blob):
            if name.startswith(DROP_PREFIX) or DROP_RE.match(name):
                record["skipped"] += 1
                continue
            if info.isdir():
                tree.add(name, "dir")
            elif info.isreg():
                tree.add(name, "file", info.mode, data)
            elif info.issym():
                tree.add(name, "sym", payload=info.linkname)
            elif info.islnk():
                target = info.linkname
                while target.startswith("./"):
                    target = target[2:]
                entry = tree.entries.get(target.strip("/"))
                if entry is None or entry[0] != "file":
                    fail("hard link to unknown file " + name)
                tree.add(name, "file", entry[1], entry[2])
            else:
                fail("unsupported member " + name)
    busybox = tree.entries.get("usr/bin/busybox")
    if busybox is None or busybox[0] != "file":
        fail("busybox missing")
    applets = busybox_applets(busybox[2])
    for applet in applets:
        if applet != "busybox" and "usr/bin/" + applet not in tree.entries:
            tree.add("usr/bin/" + applet, "sym", payload="busybox")
    pythons = sorted(p for p in tree.entries if re.fullmatch(r"usr/bin/python3\.[0-9]+", p))
    if len(pythons) != 1 or tree.entries[pythons[0]][0] != "file":
        fail("exactly one python3.X interpreter is required")
    minor = pythons[0][len("usr/bin/"):]
    for needed in ("usr/lib/%s/unittest/__init__.py" % minor, "usr/lib/%s/encodings/__init__.py" % minor):
        if needed not in tree.entries:
            fail("python library incomplete: " + needed)
    if not any(re.fullmatch(r"usr/lib/%s/lib-dynload/_ctypes\..*\.so" % re.escape(minor), p) for p in tree.entries):
        fail("python ctypes missing")
    if "usr/bin/python3" not in tree.entries:
        tree.add("usr/bin/python3", "sym", payload=minor)
    tree.add("etc/passwd", "file", 0o644, "".join(
        "%s:x:%d:%d::%s:/usr/sbin/nologin\n" % (name, uid, uid, home) for name, uid, home in ACCOUNTS).encode())
    tree.add("etc/group", "file", 0o644, "".join(
        "%s:x:%d:\n" % (name, uid) for name, uid, _ in ACCOUNTS).encode())
    components = {}
    for name, target, mode in GUEST_FILES:
        data = (guest / name).read_bytes()
        tree.add(target, "file", mode, data)
        if name != "init":
            components[name[:-3]] = {"source": "guest/" + name, "version": guest_version(data), "sha256": sha256(data)}
    record["guest"] = {name: sha256((guest / name).read_bytes()) for name, _, _ in GUEST_FILES}
    root, unpacked = tree.cpio()
    manifest = {
        "purpose": PURPOSE,
        "kernel": {"source": kernel_package["filename"], "version": record["kernel"]["release"],
                   "sha256": sha256(image)},
        "root": {"source": "debian-apt:" + chain["inrelease_sha256"],
                 "version": "%s+%s" % (chain["release_version"] or chain["codename"], ROOT_LAYOUT),
                 "sha256": sha256(root)},
        "executor": components["executor"],
        "observer": components["observer"],
    }
    manifest_bytes = (json.dumps(manifest, sort_keys=True, indent=1) + "\n").encode()
    verify_image.parse_manifest(manifest_bytes)
    out.mkdir(mode=0o755)
    for name, data in (("Image", image), ("root.img", root), ("manifest.json", manifest_bytes)):
        fd = os.open(out / name, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
        with os.fdopen(fd, "wb") as stream:
            stream.write(data)
        os.chmod(out / name, 0o444)
    record.update(entries=len(tree.entries), unpacked=unpacked, applets=len(applets),
                  signers=chain["signers"], inrelease_sha256=chain["inrelease_sha256"],
                  manifest=manifest, manifest_sha256=sha256(manifest_bytes))
    verify_image.verify(str(out), record["manifest_sha256"])
    return record


def output_hashes(directory):
    return {name: sha256((Path(directory) / name).read_bytes()) for name in verify_image.NAMES}


def check_reproducible(inputs, baseline, out=None, guest=GUEST):
    """Build twice in separate directories; fail unless all three outputs are byte-identical."""
    with tempfile.TemporaryDirectory(prefix="studio-image-") as temp:
        first = Path(out) if out else Path(temp) / "first"
        second = Path(temp) / "second"
        record = build(inputs, baseline, first, guest)
        build(inputs, baseline, second, guest)
        one, two = output_hashes(first), output_hashes(second)
        if one != two:
            if out:
                for name in verify_image.NAMES:
                    (first / name).unlink()
                first.rmdir()
            fail("not reproducible: " + ",".join(n for n in sorted(one) if one[n] != two[n]))
        record["reproducible"] = {"first": one, "second": two}
        return record


def main(argv=None):
    parser = argparse.ArgumentParser(description="Offline development-v2 guest image builder")
    parser.add_argument("--inputs", required=True)
    parser.add_argument("--baseline", required=True)
    parser.add_argument("--out")
    parser.add_argument("--record")
    parser.add_argument("--guest", default=str(GUEST))
    parser.add_argument("--check-reproducible", action="store_true")
    args = parser.parse_args(argv)
    if not args.check_reproducible and not args.out:
        parser.error("--out is required unless --check-reproducible is given")
    try:
        if args.check_reproducible:
            record = check_reproducible(args.inputs, args.baseline, args.out, args.guest)
        else:
            record = build(args.inputs, args.baseline, args.out, args.guest)
    except BuildError as error:
        print("BUILD_REFUSED %s" % error, file=sys.stderr)
        return 1
    except verify_image.ImageRejected as error:
        print("BUILD_REFUSED verify %s" % error, file=sys.stderr)
        return 1
    except (OSError, ValueError, tarfile.TarError, lzma.LZMAError, zlib.error) as error:
        print("BUILD_REFUSED %s" % type(error).__name__, file=sys.stderr)
        return 1
    text = json.dumps(record, sort_keys=True, indent=1) + "\n"
    if args.record:
        fd = os.open(args.record, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o644)
        with os.fdopen(fd, "w") as stream:
            stream.write(text)
    sys.stdout.write(text)
    print("MANIFEST_SHA256 %s" % record["manifest_sha256"])
    return 0


if __name__ == "__main__":
    sys.exit(main())
