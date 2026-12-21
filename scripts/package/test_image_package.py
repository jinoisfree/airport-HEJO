"""개발실 이미지 승인·배포 묶음·설치 시험(AT05-PKG F·B 자동 부분). 합성 소형 이미지와 임시 폴더의 일회용 키만 쓴다.
실제 서명 인증서·키체인·/Applications·~/Library·~/.hermes는 건드리지 않는다(앱 서명은 ad-hoc, 설치 대상은 임시 폴더).

실행: cd plugin && HOME=$(mktemp -d) HERMES_HOME=$(mktemp -d) .venv/bin/python -m pytest -q -p no:cacheprovider ../scripts/package
"""

from __future__ import annotations

import hashlib
import json
import os
import shutil
import subprocess
import sys
from pathlib import Path

import pytest

HERE = Path(__file__).resolve().parent
IA = HERE / "image_approval.py"
BR = HERE / "bundle_rules.py"
BUILD_APP = HERE / "build-app.sh"
SIGN_APP = HERE / "sign-app.sh"
MAKE_BUNDLE = HERE / "make-bundle.sh"
INSTALL = HERE / "install-bundle.sh"
COMPONENTS = ("kernel", "root", "executor", "observer")
V = "0.1.0"
B1, B2 = "202601010000", "202601020000"

pytestmark = pytest.mark.skipif(
    sys.platform != "darwin" or not all(os.access(p, os.X_OK) for p in ("/usr/bin/ssh-keygen", "/usr/bin/codesign", "/usr/bin/ditto")),
    reason="macOS의 ssh-keygen·codesign·ditto 필요")

sys.path.insert(0, str(HERE))
import bundle_rules  # noqa: E402

FAIL_POINTS = bundle_rules.FAIL_POINTS


def sha(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


@pytest.fixture
def env(tmp_path):
    home = tmp_path / "home"
    home.mkdir()
    e = {k: v for k, v in os.environ.items()
         if not k.startswith(("HEJO_SIGNING", "STUDIO_IMAGE", "HEJO_INSTALL", "SSH_", "HEJO_BUILD", "HEJO_VERSION"))}
    e.update(HOME=str(home), HERMES_HOME=str(tmp_path / "hermes_home"), LC_ALL="C")
    return e


def run(args, env, **extra):
    e = dict(env, **extra)
    return subprocess.run([str(a) for a in args], capture_output=True, text=True, timeout=300, env=e)


# -- 합성 재료 -------------------------------------------------------------------------------------------------------


def keygen(d: Path, name: str, env) -> tuple[Path, str]:
    d.mkdir(parents=True, exist_ok=True)
    key = d / name
    r = run(["/usr/bin/ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-C", "throwaway", "-f", key], env)
    assert r.returncode == 0, r.stderr
    return key, " ".join((d / (name + ".pub")).read_text().split()[:2])


def fingerprint(pub: str) -> str:
    return bundle_rules.ia.fingerprint(pub)


def write_trust(path: Path, signers) -> Path:
    path.write_text(json.dumps({"format": "hejo-image-trust-v1", "namespace": "hejo-studio-image",
                                "signers": [{"key_id": k, "public_key": p, "fingerprint": fingerprint(p)} for k, p in signers]}))
    return path


def component(data: bytes, name: str) -> dict:
    return {"source": "https://example.com/%s" % name, "version": "1", "sha256": sha(data)}


def make_images(d: Path, tag: str = "a", manifest: dict | None = None) -> str:
    d.mkdir(parents=True)
    kernel, root = b"kernel-" + tag.encode(), b"root-" + tag.encode() * 64
    (d / "Image").write_bytes(kernel)
    (d / "root.img").write_bytes(root)
    if manifest is None:
        manifest = {"purpose": "development-v2", "kernel": component(kernel, "kernel"), "root": component(root, "root"),
                    "executor": component(b"executor-" + tag.encode(), "executor"),
                    "observer": component(b"observer-" + tag.encode(), "observer")}
    data = json.dumps(manifest, sort_keys=True).encode()
    (d / "manifest.json").write_bytes(data)
    return sha(data)


def statement(images: Path, version: str, build: str, key_id: str, **over) -> dict:
    data = (images / "manifest.json").read_bytes()
    m = json.loads(data)
    s = {"format": "hejo-image-approval-statement-v1", "purpose": "development-v2", "app_version": version, "app_build": build,
         "manifest_sha256": sha(data),
         "components": {n: (m.get(n) or {}).get("sha256", "0" * 64) for n in COMPONENTS},
         "approver_key_id": key_id, "approval_id": os.urandom(16).hex(), "issued_at": "2026-01-01T00:00:00Z",
         "revocations_min_serial": 0}
    s.update(over)
    return s


def ssh_sign(key: Path, namespace: str, text: str, work: Path, env) -> str:
    work.mkdir(parents=True, exist_ok=True)
    msg = work / ("msg-%s" % os.urandom(4).hex())
    msg.write_text(text)
    r = run(["/usr/bin/ssh-keygen", "-q", "-Y", "sign", "-f", key, "-n", namespace, msg], env)
    assert r.returncode == 0, r.stderr
    return Path(str(msg) + ".sig").read_text()


def write_approval(path: Path, key: Path, stmt: dict, env, signature: str | None = None) -> Path:
    text = json.dumps(stmt, sort_keys=True, separators=(",", ":"))
    sig = signature if signature is not None else ssh_sign(key, "hejo-studio-image", text, path.parent / "sigwork", env)
    path.write_text(json.dumps({"format": "hejo-image-approval-v1", "statement": text, "signature": sig}))
    return path


def write_revocations(path: Path, key: Path, serial: int, env, ids=(), manifests=()) -> Path:
    text = json.dumps({"format": "hejo-image-revocation-statement-v1", "serial": serial, "issued_at": "2026-01-01T00:00:00Z",
                       "revoked_approval_ids": list(ids), "revoked_manifest_sha256": list(manifests)})
    sig = ssh_sign(key, "hejo-studio-revocation", text, path.parent / "sigwork", env)
    path.write_text(json.dumps({"format": "hejo-image-revocations-v1", "statement": text, "signature": sig}))
    return path


def make_app(parent: Path, version: str, build: str, pin: str | None, env) -> Path:
    import plistlib
    app = parent / "HEJO.app"
    (app / "Contents" / "MacOS").mkdir(parents=True)
    (app / "Contents" / "Resources").mkdir()
    shutil.copyfile("/usr/bin/true", app / "Contents" / "MacOS" / "HejoApp")
    os.chmod(app / "Contents" / "MacOS" / "HejoApp", 0o755)
    (app / "Contents" / "Info.plist").write_bytes(plistlib.dumps({
        "CFBundleIdentifier": "app.hejo.HEJO", "CFBundleExecutable": "HejoApp", "CFBundlePackageType": "APPL",
        "CFBundleShortVersionString": version, "CFBundleVersion": build}))
    if pin is not None:
        (app / "Contents" / "Resources" / "StudioImage.sha256").write_text(pin + "\n")
    r = run(["bash", SIGN_APP, app], env)
    assert r.returncode == 0, r.stderr
    return app


def zip_app(app: Path, out: Path, env) -> Path:
    out.mkdir(parents=True, exist_ok=True)
    plist = __import__("plistlib").loads((app / "Contents" / "Info.plist").read_bytes())
    z = out / ("HEJO-%s-%s.zip" % (plist["CFBundleShortVersionString"], plist["CFBundleVersion"]))
    assert run(["/usr/bin/ditto", "-c", "-k", "--keepParent", app, z], env).returncode == 0
    return z


class World:
    """고정 신뢰 키 하나(승인 주체 대역)와 공격자 키 하나, 두 버전의 이미지·승인."""

    def __init__(self, tmp: Path, env):
        self.tmp, self.env = tmp, env
        keys = tmp / "keys"  # 신뢰 파일·키는 이미지 세트와 다른 곳
        self.key, pub = keygen(keys, "approver", env)
        self.evil, self.evil_pub = keygen(keys, "attacker", env)
        (tmp / "trust").mkdir()
        self.trust = write_trust(tmp / "trust" / "trust.json", [("release-approver-1", pub)])
        self.images1 = tmp / "img1"
        self.sha1 = make_images(self.images1, "a")
        self.images2 = tmp / "img2"
        self.sha2 = make_images(self.images2, "b")
        (tmp / "appr").mkdir()
        self.stmt1 = statement(self.images1, V, B1, "release-approver-1")
        self.appr1 = write_approval(tmp / "appr" / "a1.json", self.key, self.stmt1, env)
        self.stmt2 = statement(self.images2, V, B2, "release-approver-1")
        self.appr2 = write_approval(tmp / "appr" / "a2.json", self.key, self.stmt2, env)

    def verify(self, images=None, approval=None, version=V, build=B1, trust=None, revocations=None, python="python3"):
        args = [python, "-I", IA, "verify", "--images", images or self.images1, "--version", version, "--build", build,
                "--trust", trust or self.trust]
        if approval is not False:
            args += ["--approval", approval or self.appr1]
        if revocations:
            args += ["--revocations", revocations]
        return run(args, self.env)


@pytest.fixture
def world(tmp_path, env):
    return World(tmp_path, env)


def rejected(r, code):
    assert r.returncode == 1, (r.stdout, r.stderr)
    assert r.stdout == ""  # 실패 시 승인 값을 내지 않는다
    assert ("rejected: %s" % code) in r.stderr, r.stderr


# -- F: 릴리스 승인 검사 ----------------------------------------------------------------------------------------------


def test_valid_approval_outputs_only_the_manifest_hash(world):
    r = world.verify()
    assert r.returncode == 0, r.stderr
    assert r.stdout == world.sha1 + "\n"


@pytest.mark.skipif(not os.access("/usr/bin/python3", os.X_OK), reason="macOS 기본 python3 필요")
def test_runs_on_the_macos_system_python(world):
    r = world.verify(python="/usr/bin/python3")
    assert r.returncode == 0 and r.stdout.strip() == world.sha1, r.stderr


def test_missing_approval_is_rejected(world):
    rejected(world.verify(approval=False), "approval-missing")
    rejected(world.verify(approval=world.tmp / "nope.json"), "approval-missing")


def test_missing_signature_is_rejected(world):
    a = write_approval(world.tmp / "appr" / "nosig.json", world.key, world.stmt1, world.env, signature="")
    rejected(world.verify(approval=a), "signature-missing")


def test_approval_for_a_different_version_or_build_is_rejected(world):
    rejected(world.verify(version="0.2.0"), "version-mismatch")
    rejected(world.verify(build=B2), "build-mismatch")
    rejected(world.verify(images=world.images2, approval=world.appr1), "manifest-hash-mismatch")


def test_tampered_component_is_rejected(world):
    (world.images1 / "root.img").write_bytes(b"tampered")
    rejected(world.verify(), "component-mismatch")


def test_manifest_changed_after_approval_is_rejected(world):
    m = json.loads((world.images1 / "manifest.json").read_bytes())
    m["executor"]["sha256"] = "1" * 64
    (world.images1 / "manifest.json").write_bytes(json.dumps(m).encode())
    rejected(world.verify(), "manifest-hash-mismatch")


def test_tampered_statement_breaks_the_signature(world):
    doc = json.loads(world.appr1.read_text())
    doc["statement"] = doc["statement"].replace(B1, B2)
    world.appr1.write_text(json.dumps(doc))
    rejected(world.verify(build=B2), "signature-invalid")


def _old_and_mixed(images: Path) -> dict:
    kernel, root = (images / "Image").read_bytes(), (images / "root.img").read_bytes()
    base = {"kernel": component(kernel, "kernel"), "root": component(root, "root")}
    return {
        "old": dict(base, paseo=component(b"p", "paseo"), provider=component(b"q", "provider")),
        "mixed": dict(base, purpose="development-v2", executor=component(b"e", "e"), observer=component(b"o", "o"),
                      paseo=component(b"p", "paseo")),
        "tool": dict(base, purpose="tool-v1", observer=component(b"o", "o")),
        "extra-key": dict(base, purpose="development-v2", executor=dict(component(b"e", "e"), note="x"),
                          observer=component(b"o", "o")),
        "missing-component": dict(base, purpose="development-v2", executor=component(b"e", "e")),
    }


@pytest.mark.parametrize("kind", ["old", "mixed", "tool", "extra-key", "missing-component"])
def test_non_development_v2_manifest_is_rejected_even_when_signed(world, kind):
    images = world.tmp / ("img-" + kind)
    probe = world.tmp / "probe"
    make_images(probe, "a")
    manifest = _old_and_mixed(probe)[kind]
    make_images(images, "a", manifest)
    a = write_approval(world.tmp / "appr" / (kind + ".json"), world.key, statement(images, V, B1, "release-approver-1"), world.env)
    rejected(world.verify(images=images, approval=a), "manifest-format")


def test_approval_signed_by_an_unpinned_key_is_rejected(world):
    claimed_pinned = write_approval(world.tmp / "appr" / "evil1.json", world.evil, world.stmt1, world.env)
    rejected(world.verify(approval=claimed_pinned), "signature-invalid")
    own_id = write_approval(world.tmp / "appr" / "evil2.json", world.evil,
                            statement(world.images1, V, B1, "attacker"), world.env)
    rejected(world.verify(approval=own_id), "signer-unpinned")


def test_signature_from_another_namespace_is_rejected(world):
    text = json.dumps(world.stmt1, sort_keys=True, separators=(",", ":"))
    sig = ssh_sign(world.key, "hejo-studio-revocation", text, world.tmp / "w", world.env)
    a = write_approval(world.tmp / "appr" / "ns.json", world.key, world.stmt1, world.env, signature=sig)
    rejected(world.verify(approval=a), "signature-invalid")


def test_self_computed_hash_never_approves(world):
    plain = world.tmp / "appr" / "self.json"
    plain.write_text(world.sha1 + "\n")
    rejected(world.verify(approval=plain), "approval-format")
    unsigned = world.tmp / "appr" / "unsigned.json"
    unsigned.write_text(json.dumps({"format": "hejo-image-approval-v1",
                                    "statement": json.dumps(world.stmt1), "signature": "-----BEGIN SSH SIGNATURE-----\nAAAA\n-----END SSH SIGNATURE-----\n"}))
    rejected(world.verify(approval=unsigned), "signature-invalid")


def test_trust_file_must_pin_the_fingerprint_and_live_outside_the_image_set(world):
    doc = json.loads(world.trust.read_text())
    doc["signers"][0]["fingerprint"] = fingerprint(world.evil_pub)
    bad = world.tmp / "trust" / "bad.json"
    bad.write_text(json.dumps(doc))
    rejected(world.verify(trust=bad), "trust-invalid")
    swapped = world.tmp / "trust" / "swapped.json"
    doc["signers"][0]["public_key"] = world.evil_pub  # 키와 지문을 함께 바꾼 공격자 신뢰 파일은 다른 파일이다(배포와 따로 고정)
    swapped.write_text(json.dumps(doc))
    rejected(world.verify(trust=swapped), "signature-invalid")
    inside = world.images1 / "trust.json"
    shutil.copyfile(world.trust, inside)
    rejected(world.verify(trust=inside), "trust-inside-image-set")
    example = HERE / "image-trust.example.json"
    rejected(world.verify(trust=example), "trust-invalid")  # 저장소의 예시에는 실제 키가 없다


def test_revoked_and_stale_revocations(world):
    rev = write_revocations(world.tmp / "rev1.json", world.key, 1, world.env, ids=[world.stmt1["approval_id"]])
    rejected(world.verify(revocations=rev), "revoked")
    rev_m = write_revocations(world.tmp / "rev2.json", world.key, 2, world.env, manifests=[world.sha1])
    rejected(world.verify(revocations=rev_m), "revoked")
    a = write_approval(world.tmp / "appr" / "min.json", world.key,
                       statement(world.images1, V, B1, "release-approver-1", revocations_min_serial=3), world.env)
    rejected(world.verify(approval=a), "revocations-stale")
    forged = write_revocations(world.tmp / "rev3.json", world.evil, 9, world.env)
    rejected(world.verify(revocations=forged), "revocations-invalid")


def test_symlink_or_extra_file_in_image_set_is_rejected(world):
    (world.images1 / "extra").write_text("x")
    rejected(world.verify(), "image-set-invalid")
    (world.images1 / "extra").unlink()
    real = world.tmp / "real-root.img"
    (world.images1 / "root.img").rename(real)
    os.symlink(real, world.images1 / "root.img")
    rejected(world.verify(), "image-set-invalid")


def test_only_build_app_writes_the_image_pin_and_only_from_the_approved_value():
    import re
    shell_write = re.compile(r'(>>?|tee|cp|mv|ditto|install)\s.*StudioImage\.sha256')
    py_write = re.compile(r'(StudioImage|IMAGE_PIN).*(write|open\(.*["\'][wa])|(write|copy|rename).*(StudioImage|IMAGE_PIN)')
    writers = []
    for path in HERE.iterdir():
        if path.suffix in (".sh", ".py") and not path.name.startswith("test_"):
            pattern = shell_write if path.suffix == ".sh" else py_write
            for line in path.read_text().splitlines():
                if pattern.search(line) and not line.lstrip().startswith("#"):
                    writers.append((path.name, line.strip()))
    assert writers == [("build-app.sh", 'printf \'%s\\n\' "$APPROVED_IMAGE_SHA" > "$APP/Contents/Resources/StudioImage.sha256"')]
    text = (HERE / "build-app.sh").read_text()
    assert 'APPROVED_IMAGE_SHA="$(studio_image_check)"' in text


# -- build-app.sh와 make-zip.sh(가짜 swift, ad-hoc 서명, 임시 폴더) ---------------------------------------------------


@pytest.fixture
def fake_build(tmp_path, env):
    source = tmp_path / "src"
    source.mkdir()
    (source / "VERSION").write_text(V + "\n")
    (source / "CHANGELOG.md").write_text(f"## [Unreleased]\n\n## [{V}]\n\n- 시험용 릴리스\n")
    (source / "apps" / "macos" / "HejoApp").mkdir(parents=True)
    (source / "apps" / "macos" / "HejoApp" / "Package.swift").write_text("// 가짜 패키지\n")
    fakebin = tmp_path / "fakebin"
    fakebin.mkdir()
    swift = fakebin / "swift"
    swift.write_text("#!/bin/bash\nbin=\"$FAKE_SWIFT_BIN\"\nfor a in \"$@\"; do [ \"$a\" = --show-bin-path ] && { echo \"$bin\"; exit 0; }; done\n"
                     "mkdir -p \"$bin/HejoApp_HejoApp.bundle\"\ncp /usr/bin/true \"$bin/HejoApp\"\n"
                     "cp /usr/bin/true \"$bin/HejoStudioHelper\"\necho r > \"$bin/HejoApp_HejoApp.bundle/r.txt\"\n")
    os.chmod(swift, 0o755)
    e = dict(env, PATH="%s:%s" % (fakebin, env["PATH"]), FAKE_SWIFT_BIN=str(tmp_path / "swiftbin"), HEJO_BUILD=B1,
             GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_NOSYSTEM="1", GIT_AUTHOR_NAME="test", GIT_COMMITTER_NAME="test",
             GIT_AUTHOR_EMAIL="user@example.com", GIT_COMMITTER_EMAIL="user@example.com")

    def git(*args):
        result = run(["git", "-C", source, *args], e)
        assert result.returncode == 0, result.stderr

    git("init", "-q")
    git("add", ".")
    git("commit", "-qm", "fixture")

    def build(*extra, **envs):
        return run(["bash", BUILD_APP, "--source", source, "--out", tmp_path / "out", *extra], e, **envs)

    def make_zip_sh(**envs):
        return run(["bash", HERE / "make-zip.sh", "--source", source, "--out", tmp_path / "out"], e, **envs)
    build.make_zip = make_zip_sh
    build.git = git
    return build, tmp_path / "out" / "HEJO.app"


def test_make_zip_never_packs_a_stale_general_app_as_a_studio_release(fake_build, world):
    build, app = fake_build
    assert build().returncode == 0 and app.exists()  # 일반 앱이 이미 있다
    r = build.make_zip(STUDIO_IMAGE_DIR=str(world.images1), STUDIO_IMAGE_TRUST=str(world.trust))  # 승인 없음
    assert r.returncode != 0 and not list(app.parent.glob("*.zip"))
    r = build.make_zip(STUDIO_IMAGE_DIR=str(world.images1), STUDIO_IMAGE_APPROVAL=str(world.appr1),
                       STUDIO_IMAGE_TRUST=str(world.trust))
    assert r.returncode == 0, r.stderr
    assert (app / "Contents" / "Resources" / "StudioImage.sha256").read_text().strip() == world.sha1
    assert (app.parent / ("HEJO-%s-%s.zip" % (V, B1))).exists()


def test_general_build_is_unchanged(fake_build):
    build, app = fake_build
    r = build()
    assert r.returncode == 0, r.stderr
    assert "서명: ad-hoc(개발용)" in r.stdout and "개발실" not in r.stdout
    assert not (app / "Contents" / "Resources" / "StudioImage.sha256").exists()


def test_version_from_separate_source_and_conflicting_environment(fake_build, tmp_path):
    import plistlib
    build, app = fake_build
    source = tmp_path / "src"
    (source / "VERSION").write_text("2.4.6\n")
    (source / "CHANGELOG.md").write_text("## [Unreleased]\n\n## [2.4.6]\n\n- 별도 소스\n")
    build.git("commit", "-qam", "version")
    rejected_build = build(HEJO_VERSION=V)
    assert rejected_build.returncode != 0 and not app.exists()
    assert "release 빌드" not in rejected_build.stdout
    result = build()
    assert result.returncode == 0, result.stderr
    assert plistlib.loads((app / "Contents" / "Info.plist").read_bytes())["CFBundleShortVersionString"] == "2.4.6"
    assert build.make_zip(HEJO_VERSION=V).returncode != 0
    assert not list(app.parent.glob("*.zip"))
    result = build.make_zip(HEJO_VERSION="2.4.6")
    assert result.returncode == 0, result.stderr
    assert (app.parent / f"HEJO-2.4.6-{B1}.zip").exists()


def test_make_zip_refuses_previous_commit_with_same_version(fake_build):
    build, app = fake_build
    result = build()
    assert result.returncode == 0, result.stderr
    build.git("commit", "--allow-empty", "-qm", "next")
    result = build.make_zip()
    assert result.returncode != 0 and not list(app.parent.glob("*.zip"))


def test_missing_changelog_stops_build_before_swift(fake_build, tmp_path):
    build, app = fake_build
    (tmp_path / "src" / "CHANGELOG.md").unlink()
    result = build()
    assert result.returncode != 0 and not app.exists()
    assert "release 빌드" not in result.stdout


def test_studio_build_with_valid_approval_embeds_the_approved_hash_before_signing(fake_build, world):
    build, app = fake_build
    r = build("--studio-images", world.images1, "--studio-approval", world.appr1, "--studio-trust", world.trust)
    assert r.returncode == 0, r.stderr
    assert (app / "Contents" / "Resources" / "StudioImage.sha256").read_text() == world.sha1 + "\n"
    assert subprocess.run(["/usr/bin/codesign", "--verify", "--deep", "--strict", str(app)]).returncode == 0  # 서명이 덮는다
    r = build(STUDIO_IMAGE_DIR=str(world.images1), STUDIO_IMAGE_APPROVAL=str(world.appr1), STUDIO_IMAGE_TRUST=str(world.trust))
    assert r.returncode == 0, r.stderr


@pytest.mark.parametrize("case", ["no-approval", "no-trust", "self-hash", "wrong-build", "dev-build"])
def test_studio_build_without_valid_approval_fails_without_fallback(fake_build, world, case):
    build, app = fake_build
    plain = world.tmp / "self.sha256"
    plain.write_text(world.sha1 + "\n")
    args = {"no-approval": ["--studio-images", world.images1, "--studio-trust", world.trust],
            "no-trust": ["--studio-images", world.images1, "--studio-approval", world.appr1],
            "self-hash": ["--studio-images", world.images1, "--studio-approval", plain, "--studio-trust", world.trust],
            "wrong-build": ["--studio-images", world.images1, "--studio-approval", world.appr2, "--studio-trust", world.trust],
            "dev-build": ["--studio-images", world.images1, "--studio-approval", world.appr1, "--studio-trust", world.trust]}[case]
    r = build(*args, **({"HEJO_BUILD": "0"} if case == "dev-build" else {}))
    assert r.returncode != 0
    assert "release 빌드" not in r.stdout
    assert not app.exists()


# -- 묶음 ------------------------------------------------------------------------------------------------------------


def make_zip(world, version, build, pin, name):
    app = make_app(world.tmp / ("app-" + name), version, build, pin, world.env)
    return zip_app(app, world.tmp / ("zip-" + name), world.env)


def make_bundle(world, zip_path, images, approval, out, *extra):
    return run(["bash", MAKE_BUNDLE, "--app-zip", zip_path, "--images", images, "--approval", approval, "--trust", world.trust,
                "--out", out, "--allow-adhoc", *extra], world.env)


def test_reproducible_bundle_manifest(world):
    z = make_zip(world, V, B1, world.sha1, "1")
    r1 = make_bundle(world, z, world.images1, world.appr1, world.tmp / "out1")
    r2 = make_bundle(world, z, world.images1, world.appr1, world.tmp / "out2")
    assert r1.returncode == 0 and r2.returncode == 0, r1.stderr + r2.stderr
    name = "HEJO-Studio-%s-%s" % (V, B1)
    m1 = (world.tmp / "out1" / name / "bundle-manifest.json").read_bytes()
    m2 = (world.tmp / "out2" / name / "bundle-manifest.json").read_bytes()
    assert m1 == m2
    assert (world.tmp / "out1" / (name + ".bundle-manifest.sha256")).read_text().strip() == sha(m1)
    assert "bundle-manifest sha256: " + sha(m1) in r1.stdout
    assert sorted(os.listdir(world.tmp / "out1" / name)) == ["HEJO-%s-%s.zip" % (V, B1), "approval.json", "bundle-manifest.json", "images"]


def test_bundle_refuses_mismatched_or_unapproved_inputs(world):
    z_wrong_pin = make_zip(world, V, B1, world.sha2, "wrongpin")
    r = make_bundle(world, z_wrong_pin, world.images1, world.appr1, world.tmp / "o")
    assert r.returncode == 1 and "refused: app-image-mismatch" in r.stderr
    z_general = make_zip(world, V, B1, None, "general")
    r = make_bundle(world, z_general, world.images1, world.appr1, world.tmp / "o")
    assert r.returncode == 1 and "refused: app-not-studio" in r.stderr
    z = make_zip(world, V, B1, world.sha1, "ok")
    r = run(["bash", MAKE_BUNDLE, "--app-zip", z, "--images", world.images1, "--approval", world.appr1, "--trust", world.trust,
             "--out", world.tmp / "o"], world.env)
    assert r.returncode == 1 and "refused: app-not-identity-signed" in r.stderr  # 배포 기본은 고정 인증서
    r = make_bundle(world, z, world.images1, world.appr2, world.tmp / "o")
    assert r.returncode == 1 and "refused: build-mismatch" in r.stderr
    assert not (world.tmp / "o" / ("HEJO-Studio-%s-%s" % (V, B1))).exists()


# -- 설치 ------------------------------------------------------------------------------------------------------------


class Target:
    def __init__(self, world: World):
        self.world = world
        self.prefix = world.tmp / "target" / "AppSupport"
        self.apps = world.tmp / "target" / "Applications"
        self.prefix.mkdir(parents=True)
        self.apps.mkdir(parents=True)
        self.marker = world.tmp / "target" / "job.running"
        self.bundles = {}
        for build, images, approval, sha_, tag in ((B1, world.images1, world.appr1, world.sha1, "1"),
                                                   (B2, world.images2, world.appr2, world.sha2, "2")):
            z = make_zip(world, V, build, sha_, "b" + tag)
            r = make_bundle(world, z, images, approval, world.tmp / "bundles")
            assert r.returncode == 0, r.stderr
            self.bundles[build] = world.tmp / "bundles" / ("HEJO-Studio-%s-%s" % (V, build))

    @property
    def images(self):
        return self.prefix / "Studio" / "Images"

    @property
    def app(self):
        return self.apps / "HEJO.app"

    def cmd(self, command, *extra, **envs):
        args = ["bash", INSTALL, command, "--prefix", self.prefix]
        if command in ("install", "rollback", "verify"):
            args += ["--app-dir", self.apps, "--trust", self.world.trust, "--allow-adhoc"]
        if command in ("install", "rollback", "uninstall"):
            args += ["--job-marker", self.marker]
        return run(args + list(extra), self.world.env, **envs)

    def install(self, build, *extra, **envs):
        return self.cmd("install", "--bundle", self.bundles[build], *extra, **envs)

    def snapshot(self):
        return {"app": bundle_rules.tree_digest(str(self.app)), "images": bundle_rules.tree_digest(str(self.images))}

    def previous(self):
        st = self.prefix / "Studio" / ".hejo-install"
        return {"app": bundle_rules.tree_digest(str(self.apps / ".hejo-previous-HEJO.app")),
                "images": bundle_rules.tree_digest(str(st / "previous-Images"))}

    def active_build(self):
        import plistlib
        return plistlib.loads((self.app / "Contents" / "Info.plist").read_bytes())["CFBundleVersion"]


@pytest.fixture
def target(world):
    return Target(world)


def test_install_update_verify_rollback_uninstall(target, world):
    r = target.install(B1)
    assert r.returncode == 0, r.stderr
    assert r.stdout.strip() == "installed: %s %s %s" % (V, B1, world.sha1)
    for name in ("Image", "root.img", "manifest.json"):
        mode = os.lstat(target.images / name).st_mode
        assert mode & 0o222 == 0
    assert sha((target.images / "manifest.json").read_bytes()) == world.sha1
    assert target.cmd("verify").stdout.strip() == "ok: " + world.sha1
    first = target.snapshot()
    r = target.install(B2)
    assert r.returncode == 0, r.stderr
    assert target.active_build() == B2 and target.previous() == first
    assert target.cmd("verify").stdout.strip() == "ok: " + world.sha2
    second = target.snapshot()
    r = target.cmd("rollback")
    assert r.returncode == 0, r.stderr
    assert target.snapshot() == first and target.previous() == second
    assert target.cmd("verify").returncode == 0
    r = target.cmd("uninstall")
    assert r.returncode == 0, r.stderr
    assert not target.images.exists() and target.app.exists()  # 이미지 캐시만 지운다
    assert not (target.prefix / "Studio" / ".hejo-install" / "previous-Images").exists()


def test_commands_require_an_explicit_prefix(world, env):
    for command in ("install", "verify", "rollback", "recover", "uninstall"):
        r = run(["bash", INSTALL, command], env)
        assert r.returncode == 1 and "refused: prefix-required" in r.stderr, (command, r.stderr)
    assert run(["bash", INSTALL], env).returncode == 2


def test_install_refused_while_a_job_runs(target):
    assert target.install(B1).returncode == 0
    before = target.snapshot()
    target.marker.write_text("")
    r = target.install(B2)
    assert r.returncode == 3 and "refused: job-running" in r.stderr
    assert target.snapshot() == before
    assert target.cmd("rollback").returncode == 3
    assert target.cmd("uninstall").returncode == 3 and target.images.exists()
    target.marker.unlink()
    r = target.install(B1, "--job-marker", "")  # 표식 경로를 비우면 시험할 수 없으므로 거절
    assert r.returncode == 1 and "job-marker-required" in r.stderr


@pytest.mark.parametrize("mode", ["raise", "exit"])
@pytest.mark.parametrize("point", FAIL_POINTS)
def test_interrupted_update_keeps_the_previous_approved_pair(target, world, point, mode):
    assert target.install(B1).returncode == 0
    before = target.snapshot()
    r = target.install(B2, HEJO_INSTALL_FAIL_AT=point, HEJO_INSTALL_FAIL_MODE=mode)
    assert r.returncode != 0
    rec = target.cmd("recover")
    assert rec.returncode == 0, rec.stderr
    if point in ("committed", "finalized"):  # 커밋 뒤: 새 쌍이 활성, 직전 쌍은 이전 칸에 그대로
        assert target.active_build() == B2
        assert target.previous() == before
    else:
        assert target.snapshot() == before  # 바이트 그대로
        assert target.active_build() == B1
    assert target.cmd("verify").returncode == 0
    leftovers = [n for n in os.listdir(target.apps) if n.startswith(".hejo-incoming") or n.startswith(".hejo-stage")]
    if mode == "raise":
        assert leftovers == []
    # 다음 설치는 남은 것을 정리하고 정상 완료된다.
    assert target.install(B2).returncode == 0
    assert [n for n in os.listdir(target.apps) if n.startswith((".hejo-incoming", ".hejo-stage"))] == []


@pytest.mark.parametrize("point", ["prepared", "images-swapped", "app-swapped"])
def test_interrupted_first_install_leaves_nothing_active(target, point):
    r = target.install(B1, HEJO_INSTALL_FAIL_AT=point, HEJO_INSTALL_FAIL_MODE="exit")
    assert r.returncode != 0
    assert target.cmd("recover").returncode == 0
    assert not target.images.exists() and not target.app.exists()
    assert target.install(B1).returncode == 0


def test_revoked_approval_rejected_for_install_and_rollback(target, world):
    rev2 = write_revocations(world.tmp / "rev-b2.json", world.key, 1, world.env, ids=[world.stmt2["approval_id"]])
    assert target.install(B1).returncode == 0
    r = target.install(B2, "--revocations", rev2)
    assert r.returncode == 1 and "refused: revoked" in r.stderr and target.active_build() == B1
    # 철회 목록을 한 번 받은 뒤에는 목록 없이도 철회가 유지된다.
    r = target.install(B2)
    assert r.returncode == 1 and "refused: revoked" in r.stderr


def test_rollback_never_reactivates_a_revoked_pair(target, world):
    assert target.install(B1).returncode == 0
    assert target.install(B2).returncode == 0
    rev1 = write_revocations(world.tmp / "rev-b1.json", world.key, 1, world.env, ids=[world.stmt1["approval_id"]])
    before = target.snapshot()
    r = target.cmd("rollback", "--revocations", rev1)
    assert r.returncode == 1 and "refused: revoked" in r.stderr
    assert target.snapshot() == before
    r = target.cmd("rollback")  # 저장된 철회 기록
    assert r.returncode == 1 and "refused: revoked" in r.stderr
    assert target.install(B1).returncode == 1  # 다시 설치해서 살리는 것도 거절


def test_post_install_tamper_is_reported_as_blocked(target, world):
    assert target.install(B1).returncode == 0
    root = target.images / "root.img"
    os.chmod(root, 0o644)
    r = target.cmd("verify")
    assert r.returncode == 1 and r.stdout.strip() == "blocked: image-not-read-only"
    root.write_bytes(b"tampered")
    os.chmod(root, 0o444)
    r = target.cmd("verify")
    assert r.returncode == 1 and r.stdout.strip() == "blocked: component-mismatch"


def test_post_install_app_tamper_is_reported_as_blocked(target):
    assert target.install(B1).returncode == 0
    (target.app / "Contents" / "Resources" / "StudioImage.sha256").write_text("0" * 64 + "\n")
    r = target.cmd("verify")
    assert r.returncode == 1 and r.stdout.startswith("blocked: app-")


def test_unmanaged_or_symlinked_image_dir_is_not_overwritten(target, world):
    target.images.mkdir(parents=True)
    (target.images / "mine").write_text("keep")
    r = target.install(B1)
    assert r.returncode == 1 and "refused: unmanaged-images" in r.stderr
    assert (target.images / "mine").read_text() == "keep"
    shutil.rmtree(target.images)
    elsewhere = world.tmp / "elsewhere"
    elsewhere.mkdir()
    os.symlink(elsewhere, target.images)
    r = target.install(B1)
    assert r.returncode == 1 and "refused: path-symlink" in r.stderr
    assert os.listdir(elsewhere) == []


def test_tampered_bundle_is_rejected(target, world):
    bundle = target.bundles[B1]
    os.chmod(bundle / "images" / "root.img", 0o644)
    (bundle / "images" / "root.img").write_bytes(b"x")
    r = target.install(B1)
    assert r.returncode == 1 and "refused: bundle-hash-mismatch" in r.stderr
    assert not target.images.exists()
