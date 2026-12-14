"""Image builder and verifier tests with synthetic packages. The .deb files (ar + tar), the
package index and the clearsigned InRelease are generated here; the signing key is a throwaway
key in a temporary GNUPGHOME. Nothing is downloaded and no real package is used."""
import contextlib
import gzip
import hashlib
import importlib.util
import io
import json
import lzma
import os
from pathlib import Path
import re
import shutil
import stat
import subprocess
import sys
import tarfile
import tempfile
import unittest

HERE = Path(__file__).resolve().parent
TOOLS = "/usr/bin:/usr/local/bin:/opt/homebrew/bin"
RELEASE = "6.1.0-test-arm64"


def load(name, path):
    spec = importlib.util.spec_from_file_location(name, str(path))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


build = load("studio_test_build_image", HERE / "image" / "build_image.py")
verify = build.verify_image
apt_chain = build.apt_chain


def sha(data):
    return hashlib.sha256(data).hexdigest()


def kernel_bytes():
    head = bytearray(64)
    head[0x38:0x3C] = b"ARMd"
    return bytes(head) + b"synthetic kernel body\n" * 64


def ar(members):
    out = b"!<arch>\n"
    for name, data in members:
        out += b"%-16s%-12d%-6d%-6d%-8s%-10d`\n" % (name.encode(), 0, 0, 0, b"100644", len(data))
        out += data + (b"\n" if len(data) % 2 else b"")
    return out


def make_deb(entries):
    """entries: (path, kind, payload, mode); kind is file, dir, sym or link (hard link)."""
    buffer = io.BytesIO()
    with tarfile.open(fileobj=buffer, mode="w", format=tarfile.GNU_FORMAT) as archive:
        archive.addfile(tarfile.TarInfo("."), None)
        for path, kind, payload, mode in entries:
            info = tarfile.TarInfo("./" + path)
            info.mode, info.mtime = mode, 1
            if kind == "file":
                info.size = len(payload)
                archive.addfile(info, io.BytesIO(payload))
                continue
            info.type = {"dir": tarfile.DIRTYPE, "sym": tarfile.SYMTYPE, "link": tarfile.LNKTYPE}[kind]
            info.linkname = payload or ""
            archive.addfile(info)
    control = io.BytesIO()
    with tarfile.open(fileobj=control, mode="w:gz") as archive:
        body = b"Package: synthetic\n"
        info = tarfile.TarInfo("./control")
        info.size = len(body)
        archive.addfile(info, io.BytesIO(body))
    return ar([("debian-binary", b"2.0\n"), ("control.tar.gz", control.getvalue()),
               ("data.tar.xz", lzma.compress(buffer.getvalue(), format=lzma.FORMAT_XZ))])


def module(name, depends, release=RELEASE):
    return lzma.compress(b"\x7fELF\0license=GPL\0depends=%s\0vermagic=%s SMP aarch64\0name=%s\0"
                         % (depends.encode(), release.encode(), name.encode()), format=lzma.FORMAT_XZ)


def kernel_deb(vmlinuz=None, release=RELEASE):
    base = "usr/lib/modules/%s/kernel/" % RELEASE
    return make_deb([
        ("boot/vmlinuz-" + RELEASE, "file", vmlinuz or kernel_bytes(), 0o644),
        (base + "net/vmw_vsock/vsock.ko.xz", "file", module("vsock", "", release), 0o644),
        (base + "net/vmw_vsock/vmw_vsock_virtio_transport_common.ko.xz", "file",
         module("vmw_vsock_virtio_transport_common", "vsock", release), 0o644),
        (base + "net/vmw_vsock/vmw_vsock_virtio_transport.ko.xz", "file",
         module("vmw_vsock_virtio_transport", "vsock,vmw_vsock_virtio_transport_common", release), 0o644),
        (base + "drivers/char/hw_random/virtio-rng.ko.xz", "file", module("virtio_rng", "", release), 0o644),
        (base + "drivers/net/virtio_net.ko.xz", "file", module("virtio_net", "", release), 0o644),
        ("usr/share/doc/linux/changelog", "file", b"not copied", 0o644),
    ])


def busybox_deb():
    applets = sorted(set(build.BUSYBOX_NEEDS) | {"busybox", "ls", "wget"})
    table = b"[\0[[\0" + b"\0".join(a.encode() for a in applets) + b"\0\0usage text"
    return make_deb([("usr/bin/busybox", "file", b"\x7fELF busybox " + table, 0o755)])


def python_deb():
    lib = "usr/lib/python3.13/"
    return make_deb([
        ("usr", "dir", None, 0o755),
        ("usr/bin/python3.13", "file", b"\x7fELF python", 0o755),
        ("usr/bin/helper", "file", b"#!/bin/sh\n", 0o4755),                     # setuid bit stripped
        (lib + "encodings/__init__.py", "file", b"# encodings\n", 0o644),
        (lib + "unittest/__init__.py", "file", b"# unittest\n", 0o664),         # group write removed
        (lib + "lib-dynload/_ctypes.cpython-313-aarch64-linux-gnu.so", "file", b"\x7fELF ctypes", 0o644),
        (lib + "lib-dynload/_ctypes_test.cpython-313-aarch64-linux-gnu.so", "file", b"dropped", 0o644),
        (lib + "test/test_x.py", "file", b"dropped", 0o644),
        (lib + "__pycache__/x.cpython-313.pyc", "file", b"dropped", 0o644),
        (lib + "os.py", "file", b"# os\n", 0o644),
        (lib + "os_link.py", "link", "./" + lib + "os.py", 0o644),
        ("usr/lib/libpython.so", "sym", "python3.13/os.py", 0o777),
        ("var/tmp", "dir", None, 0o1777),
    ])


class Fixture:
    """A signed synthetic apt input directory and baseline."""

    def __init__(self, root, gnupg, fingerprint):
        self.root = Path(root)
        self.inputs = self.root / "inputs"
        self.inputs.mkdir()
        self.baseline_path = self.root / "baseline.json"
        self.gnupg, self.fingerprint = gnupg, fingerprint
        self.debs = {"linux-image-" + RELEASE: kernel_deb(), "busybox-static": busybox_deb(),
                     "python3.13-minimal": python_deb()}
        (self.inputs / "pin.gpg").write_bytes(self.gpg(["--export", fingerprint]))
        self.write()

    def gpg(self, arguments, data=None):
        return subprocess.run(["gpg", "--batch", "--quiet", "--yes"] + arguments, input=data, check=True,
                              stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=120,
                              env={"PATH": TOOLS, "GNUPGHOME": self.gnupg, "HOME": self.gnupg, "LC_ALL": "C"}).stdout

    def filename(self, name):
        return "%s_1.0-1_arm64.deb" % name

    def write(self, sign=True):
        for path in self.inputs.glob("*.deb"):
            path.unlink()
        stanzas, packages = [], []
        for name, data in sorted(self.debs.items()):
            filename = self.filename(name)
            (self.inputs / filename).write_bytes(data)
            stanzas.append("Package: %s\nVersion: 1.0-1\nArchitecture: arm64\nFilename: pool/main/x/%s/%s\n"
                           "Size: %d\nSHA256: %s\n" % (name, name, filename, len(data), sha(data)))
            packages.append({"name": name, "version": "1.0-1", "filename": filename, "sha256": sha(data)})
        index = lzma.compress("\n".join(stanzas).encode(), format=lzma.FORMAT_XZ)
        (self.inputs / "Packages.xz").write_bytes(index)
        release = ("Origin: Test\nSuite: stable\nCodename: test\nVersion: 99.1\nArchitectures: arm64\n"
                   "Components: main\nSHA256:\n %s %d main/binary-arm64/Packages.xz\n" % (sha(index), len(index)))
        if sign:
            signed = self.gpg(["--digest-algo", "SHA512", "--local-user", self.fingerprint + "!", "--clearsign"],
                              release.encode())
            (self.inputs / "InRelease").write_bytes(signed)
        self.baseline = {"fingerprints": [self.fingerprint], "architecture": "arm64",
                         "packages_path": "main/binary-arm64/Packages.xz", "packages": packages}
        self.baseline_path.write_text(json.dumps(self.baseline))


@unittest.skipUnless(shutil.which("gpg", path=TOOLS) and shutil.which("gpgv", path=TOOLS),
                     "gpg and gpgv are required for the image builder tests")
class BuilderTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        temp = tempfile.TemporaryDirectory()
        cls.addClassCleanup(temp.cleanup)
        cls.gnupg = os.path.join(temp.name, "gnupg")
        os.mkdir(cls.gnupg, 0o700)
        env = {"PATH": TOOLS, "GNUPGHOME": cls.gnupg, "HOME": cls.gnupg, "LC_ALL": "C"}
        cls.addClassCleanup(subprocess.run, ["gpgconf", "--kill", "all"], env=env,
                            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        subprocess.run(["gpg", "--batch", "--quiet", "--passphrase", "", "--quick-generate-key",
                        "Synthetic Archive <archive@example.com>", "ed25519", "sign", "never"],
                       env=env, check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=120)
        listing = subprocess.run(["gpg", "--batch", "--with-colons", "--list-keys"], env=env, check=True,
                                 stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=60).stdout.decode()
        cls.fingerprint = next(l.split(":")[9] for l in listing.splitlines() if l.startswith("fpr:"))

    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.temp = Path(temp.name)
        self.fixture = Fixture(self.temp, self.gnupg, self.fingerprint)

    def build(self, name="out"):
        return build.build(self.fixture.inputs, self.fixture.baseline_path, self.temp / name)

    def refused(self, message):
        with self.assertRaises(build.BuildError) as caught:
            self.build("refused")
        self.assertIn(message, str(caught.exception))
        self.assertFalse((self.temp / "refused").exists())

    def test_build_outputs_and_manifest(self):
        record = self.build()
        out = self.temp / "out"
        self.assertEqual(sorted(os.listdir(out)), ["Image", "manifest.json", "root.img"])
        for name in os.listdir(out):
            self.assertEqual(stat.S_IMODE(os.lstat(out / name).st_mode), 0o444)
        data = (out / "manifest.json").read_bytes()
        manifest = json.loads(data)
        self.assertEqual(set(manifest), {"purpose", "kernel", "root", "executor", "observer"})
        self.assertEqual(manifest["purpose"], "development-v2")
        self.assertEqual(manifest["kernel"], {"source": self.fixture.filename("linux-image-" + RELEASE),
                                              "version": RELEASE, "sha256": sha(kernel_bytes())})
        self.assertEqual((out / "Image").read_bytes(), kernel_bytes())
        self.assertEqual(manifest["root"]["version"], "99.1+" + build.ROOT_LAYOUT)
        self.assertTrue(manifest["root"]["source"].startswith("debian-apt:"))
        executor = (HERE / "guest" / "executor.py").read_bytes()
        self.assertEqual(manifest["executor"], {"source": "guest/executor.py",
                                                "version": build.guest_version(executor), "sha256": sha(executor)})
        self.assertEqual(record["manifest_sha256"], sha(data))
        self.assertEqual(verify.verify(str(out), sha(data))["purpose"], "development-v2")

        entries = {name: (mode, uid, gid, body) for name, mode, uid, gid, body in
                   verify.cpio_members(gzip.decompress((out / "root.img").read_bytes()))}
        names = set(entries)
        for expected in ("init", "opt/studio/executor.py", "opt/studio/observer.py", "etc/passwd", "etc/group",
                         "usr/bin/busybox", "usr/bin/sh", "usr/bin/python3", "usr/bin/python3.13",
                         "usr/lib/modules/studio/vsock.ko", "usr/lib/modules/studio/virtio-rng.ko",
                         "usr/lib/python3.13/os_link.py", "dev/console"):
            self.assertIn(expected, names)
        for dropped in ("usr/lib/python3.13/test/test_x.py", "usr/share/doc/linux/changelog",
                        "usr/lib/python3.13/__pycache__/x.cpython-313.pyc", "boot/vmlinuz-" + RELEASE,
                        "usr/lib/python3.13/lib-dynload/_ctypes_test.cpython-313-aarch64-linux-gnu.so"):
            self.assertNotIn(dropped, names)
        self.assertFalse(any("virtio_net" in n for n in names))
        self.assertEqual(stat.S_IMODE(entries["usr/bin/helper"][0]), 0o755)
        self.assertEqual(stat.S_IMODE(entries["usr/lib/python3.13/unittest/__init__.py"][0]), 0o644)
        self.assertEqual(stat.S_IMODE(entries["var/tmp"][0]), 0o755)
        self.assertTrue(stat.S_ISREG(entries["usr/lib/python3.13/os_link.py"][0]))
        self.assertEqual(entries["opt/studio/executor.py"][3], executor)
        self.assertTrue(all(uid == 0 and gid == 0 for _, uid, gid, _ in entries.values()))
        self.assertIn(b"studio-agent:x:200:200", entries["etc/passwd"][3])
        allowed = {"init", "etc", "etc/passwd", "etc/group", "opt", "opt/studio", "opt/studio/executor.py",
                   "opt/studio/observer.py", "bin", "sbin", "lib", "dev", "dev/console", "proc", "sys", "run",
                   "work", "tmp", "root", "usr", "usr/bin", "usr/sbin", "usr/lib", "usr/lib/modules",
                   "usr/lib/modules/studio", "var", "usr/bin/python3"}
        from_debs = {"usr/bin/busybox", "usr/bin/python3.13", "usr/bin/helper", "usr/lib/libpython.so", "var/tmp"}
        for name in names - allowed - from_debs:
            self.assertTrue(name.startswith(("usr/lib/python3.13", "usr/lib/modules/studio/"))
                            or entries[name][3] == b"busybox", name)

    def test_reproducible(self):
        record = build.check_reproducible(self.fixture.inputs, self.fixture.baseline_path)
        self.assertEqual(record["reproducible"]["first"], record["reproducible"]["second"])
        old = os.umask(0o002)
        try:
            os.environ["TZ"] = "Asia/Seoul"
            self.build("one")
            os.environ["TZ"] = "UTC"
            self.build("two")
        finally:
            os.umask(old)
            os.environ.pop("TZ", None)
        self.assertEqual(build.output_hashes(self.temp / "one"), build.output_hashes(self.temp / "two"))
        self.assertEqual(build.output_hashes(self.temp / "one")["manifest.json"],
                         record["manifest_sha256"])

    def test_gzip_and_zboot_kernels(self):
        raw = kernel_bytes()
        packed = gzip.compress(raw, mtime=0)
        zboot = bytearray(64)
        zboot[:2], zboot[4:8] = b"MZ", b"zimg"
        zboot[8:12], zboot[12:16] = (64).to_bytes(4, "little"), len(packed).to_bytes(4, "little")
        zboot[0x18:0x1C] = b"gzip"
        for name, vmlinuz in (("gzip", packed), ("zboot", bytes(zboot) + packed)):
            with self.subTest(kind=name):
                self.fixture.debs["linux-image-" + RELEASE] = kernel_deb(vmlinuz)
                self.fixture.write()
                self.build(name)
                self.assertEqual((self.temp / name / "Image").read_bytes(), raw)
        self.fixture.debs["linux-image-" + RELEASE] = kernel_deb(b"\0" * 128)
        self.fixture.write()
        self.refused("unknown kernel format")

    def test_tampered_inputs_refused(self):
        deb = self.fixture.inputs / self.fixture.filename("busybox-static")
        original = deb.read_bytes()
        deb.write_bytes(original[:-1] + bytes([original[-1] ^ 1]))
        self.refused("apt_chain deb_checksum_mismatch")
        deb.write_bytes(original)
        inrelease = self.fixture.inputs / "InRelease"
        signed = inrelease.read_bytes()
        inrelease.write_bytes(signed.replace(b"Version: 99.1", b"Version: 99.2"))
        self.refused("apt_chain signature_gpgv_failed")
        inrelease.write_bytes(signed)
        (self.fixture.inputs / "extra_1.0-1_arm64.deb").write_bytes(b"!<arch>\nextra")
        self.refused("apt_chain deb_unlisted")
        (self.fixture.inputs / "extra_1.0-1_arm64.deb").unlink()
        self.fixture.baseline["fingerprints"] = ["A" * 40]
        self.fixture.baseline_path.write_text(json.dumps(self.fixture.baseline))
        self.refused("apt_chain signature_unpinned")

    def test_content_rules_refused(self):
        cases = [
            ("module vermagic mismatch", "linux-image-" + RELEASE, kernel_deb(release="6.2.0-other")),
            ("busybox lacks", "busybox-static", make_deb([("usr/bin/busybox", "file", b"[\0[[\0sh\0\0", 0o755)])),
            ("exactly one python3.X", "python3.13-minimal", make_deb([("usr/bin/python", "file", b"x", 0o755)])),
        ]
        for message, name, data in cases:
            with self.subTest(message=message):
                saved = self.fixture.debs[name]
                self.fixture.debs[name] = data
                self.fixture.write()
                self.refused(message)
                self.fixture.debs[name] = saved
        del self.fixture.debs["linux-image-" + RELEASE]
        self.fixture.write()
        self.refused("exactly one linux-image package")

    def test_command_line(self):
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            code = build.main(["--inputs", str(self.fixture.inputs), "--baseline", str(self.fixture.baseline_path),
                               "--out", str(self.temp / "cli"), "--record", str(self.temp / "record.json")])
        self.assertEqual(code, 0)
        digest = sha((self.temp / "cli" / "manifest.json").read_bytes())
        self.assertIn("MANIFEST_SHA256 " + digest, out.getvalue())
        self.assertEqual(json.loads((self.temp / "record.json").read_text())["manifest_sha256"], digest)
        error = io.StringIO()
        with contextlib.redirect_stderr(error):
            self.assertEqual(build.main(["--inputs", str(self.fixture.inputs), "--baseline",
                                         str(self.fixture.baseline_path), "--out", str(self.temp / "cli")]), 1)
        self.assertTrue(error.getvalue().startswith("BUILD_REFUSED"))


class NoNetworkTests(unittest.TestCase):
    def test_builder_has_no_network_code(self):
        pattern = re.compile(r"^\s*(import|from)\s+(socket|urllib|http|ftplib|ssl|requests|asyncio)\b", re.M)
        for name in ("build_image.py", "apt_chain.py", "verify_image.py"):
            with self.subTest(name=name):
                self.assertIsNone(pattern.search((HERE / "image" / name).read_text()))


class VerifyImageTests(unittest.TestCase):
    """Format acceptance and rejection matrix (the same rules StudioVM applies before boot)."""

    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.dir = Path(temp.name) / "img"
        self.executor = (HERE / "guest" / "executor.py").read_bytes()
        self.observer = (HERE / "guest" / "observer.py").read_bytes()
        self.kernel = kernel_bytes()
        self.root_entries = {"init": b"#!/bin/busybox sh\n", "opt/studio/executor.py": self.executor,
                             "opt/studio/observer.py": self.observer}
        self.manifest = None

    def root(self, extra=None, modes=None):
        tree = build.Tree()
        for name, data in dict(self.root_entries, **(extra or {})).items():
            tree.add(name, "file", 0o755 if name == "init" else 0o644, data)
        for name, mode in (modes or {}).items():
            kind, _, payload, rdev = tree.entries[name]
            tree.entries[name] = (kind, mode, payload, rdev)
        return tree.cpio()[0]

    def write(self, manifest=None, kernel=None, root=None, raw=None):
        if self.dir.exists():
            for name in os.listdir(self.dir):
                path = self.dir / name
                if not path.is_symlink():
                    os.chmod(path, 0o644)
                path.unlink()
        else:
            self.dir.mkdir()
        kernel = self.kernel if kernel is None else kernel
        root = self.root() if root is None else root
        if manifest is None:
            manifest = {"purpose": "development-v2",
                        "kernel": {"source": "linux-image-x_1_arm64.deb", "version": RELEASE, "sha256": sha(kernel)},
                        "root": {"source": "debian-apt:" + "a" * 64, "version": "99.1+studio-root.2",
                                 "sha256": sha(root)},
                        "executor": {"source": "guest/executor.py", "version": "2.0.0", "sha256": sha(self.executor)},
                        "observer": {"source": "guest/observer.py", "version": "2.0.0", "sha256": sha(self.observer)}}
        data = raw if raw is not None else json.dumps(manifest, sort_keys=True, indent=1).encode()
        for name, payload in (("Image", kernel), ("root.img", root), ("manifest.json", data)):
            (self.dir / name).write_bytes(payload)
            os.chmod(self.dir / name, 0o444)
        self.manifest = manifest
        return sha(data)

    def assertRejected(self, code, expected=None, deep=True):
        expected = expected or sha((self.dir / "manifest.json").read_bytes())
        with self.assertRaises(verify.ImageRejected) as caught:
            verify.verify(str(self.dir), expected, deep=deep)
        self.assertEqual(str(caught.exception), code)

    def base(self):
        self.write()
        return json.loads((self.dir / "manifest.json").read_text())

    def test_accepts_development_v2(self):
        digest = self.write()
        self.assertEqual(verify.verify(str(self.dir), digest)["purpose"], "development-v2")
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            self.assertEqual(verify.main(["verify_image.py", str(self.dir), digest]), 0)
            self.assertEqual(verify.main(["verify_image.py", str(self.dir), "0" * 64]), 1)
        self.assertEqual(out.getvalue().split("\n")[:2], ["IMAGE_OK " + digest, "IMAGE_REJECTED manifest_hash"])

    def test_manifest_matrix(self):
        base = self.base()
        component = dict(base["kernel"])
        cases = [
            ("legacy_format", {"kernel": component, "root": base["root"], "paseo": component, "provider": component}),
            ("legacy_format", {k: v for k, v in base.items() if k != "purpose"}),
            ("legacy_format", dict(base, paseo=component)),                      # mixed old and new
            ("tool_manifest", {"purpose": "tool-v1", "kernel": component, "root": base["root"],
                               "observer": base["observer"]}),
            ("purpose", dict(base, purpose="development-v1")),
            ("keys", dict(base, init=component)),
            ("keys", {k: v for k, v in base.items() if k != "observer"}),
            ("component_keys", dict(base, kernel=dict(component, extra="x"))),
            ("component_keys", dict(base, kernel={"source": "x", "sha256": component["sha256"]})),
            ("component_value", dict(base, kernel=dict(component, sha256=component["sha256"].upper()))),
            ("component_value", dict(base, kernel=dict(component, version=""))),
            ("component_value", dict(base, kernel=dict(component, source="/abs/path"))),
            ("component_value", dict(base, kernel=dict(component, version=1))),
            ("manifest_json", ["not", "an", "object"]),
        ]
        for code, manifest in cases:
            with self.subTest(code=code, manifest=manifest):
                self.write(manifest=manifest)
                self.assertRejected(code)
        self.write(raw=b'{"purpose": "development-v2", "purpose": "development-v2"}')
        self.assertRejected("manifest_json")
        self.write(raw=b" " * (verify.MANIFEST_MAX + 1))
        self.assertRejected("manifest_size")

    def test_file_matrix(self):
        digest = self.write()
        self.assertRejected("manifest_hash", expected="0" * 64)
        self.assertRejected("expected_hash", expected="not-a-hash")
        os.chmod(self.dir / "Image", 0o644)
        self.assertRejected("writable", digest)
        os.chmod(self.dir / "Image", 0o444)
        (self.dir / "extra").write_bytes(b"x")
        self.assertRejected("entries", digest)
        (self.dir / "extra").unlink()
        os.link(self.dir / "root.img", self.dir.parent / "second-link")
        self.assertRejected("not_regular", digest)
        os.unlink(self.dir.parent / "second-link")
        real = self.dir.parent / "Image.real"
        os.rename(self.dir / "Image", real)
        os.symlink(real, self.dir / "Image")
        self.assertRejected("not_regular", digest)
        os.unlink(self.dir / "Image")
        os.rename(real, self.dir / "Image")
        self.assertEqual(verify.verify(str(self.dir), digest)["purpose"], "development-v2")
        link = self.dir.parent / "img-link"
        os.symlink(self.dir, link)
        with self.assertRaises(verify.ImageRejected):
            verify.verify(str(link), digest)

    def test_content_matrix(self):
        bad_kernel = b"\0" * 128
        cases = [
            ("kernel_magic", dict(kernel=bad_kernel)),
            ("kernel_size", dict(kernel=b"ARMd")),
            ("root_magic", dict(root=b"not gzip at all, but long enough to pass size")),
        ]
        for code, change in cases:
            with self.subTest(code=code):
                self.write(**change)
                self.assertRejected(code)
        base = self.base()
        self.write(manifest=dict(base, kernel=dict(base["kernel"], sha256="1" * 64)))
        self.assertRejected("kernel_hash")
        self.write(manifest=dict(base, root=dict(base["root"], sha256="1" * 64)))
        self.assertRejected("root_hash")

    def test_deep_root_checks(self):
        cases = [
            ("root_guest", self.root(extra={"opt/studio/executor.py": b"# other executor\n"})),
            ("root_mode", self.root(extra={"usr/bin/su": b"x"}, modes={"usr/bin/su": 0o4755})),
            ("root_mode", self.root(modes={"opt/studio/observer.py": 0o666})),
            ("root_init", self.root(modes={"init": 0o644})),
        ]
        for code, root in cases:
            with self.subTest(code=code):
                self.write(root=root)
                self.assertRejected(code)
                self.assertTrue(verify.verify(str(self.dir), sha((self.dir / "manifest.json").read_bytes()),
                                              deep=False))
        missing = dict(self.root_entries)
        del missing["opt/studio/observer.py"]
        self.root_entries = missing
        self.write(root=self.root())
        self.assertRejected("root_guest")


if __name__ == "__main__":
    unittest.main()
