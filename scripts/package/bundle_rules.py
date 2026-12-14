"""개발실 배포 묶음 만들기·설치·검사·되돌리기·복구·제거(make-bundle.sh, install-bundle.sh가 부른다). 표준 라이브러리와 macOS 기본
도구(`/usr/bin/codesign`, `/usr/bin/ditto`, `/usr/bin/ssh-keygen`)만 쓴다(Python 3.9 호환).

묶음 폴더 `HEJO-Studio-<버전>-<빌드>/`(이름은 release_rules.bundle_name):
  HEJO-<버전>-<빌드>.zip      서명된 앱(make-zip.sh 결과, 안에 승인된 StudioImage.sha256)
  images/Image, images/root.img, images/manifest.json   검증된 development-v2 이미지 세트
  approval.json               릴리스 승인 주체의 외부 승인(image_approval.py 형식)
  bundle-manifest.json        위 모든 파일의 sha256·크기와 버전·빌드·승인 id(시각 없음 → 같은 입력이면 같은 바이트)
묶음 옆 `HEJO-Studio-<버전>-<빌드>.bundle-manifest.sha256`에 bundle-manifest.json의 sha256을 쓴다.

설치는 명시한 대상에만 한다(기본값 없음): `--prefix P`(이미지 캐시는 P/Studio/Images, 설치 기록은 P/Studio/.hejo-install),
`--app-dir A`(앱은 A/HEJO.app, 직전 앱은 A/.hejo-previous-HEJO.app). 실제 앱의 P는 `~/Library/Application Support`다.
- 작업 중 표식(`--job-marker` 파일)이 있으면 거절한다(시작 때와 교체 직전 두 번 본다).
- 앱 서명(codesign --verify --deep --strict, 고정 인증서 여부, 설치된 앱이 고정 인증서면 같은 인증서), 승인, 모든 해시를 검사한다.
- 같은 볼륨의 임시 경로에 펼치고 읽기 전용으로 만든 뒤 해시를 다시 보고, renamex_np(RENAME_SWAP)로 원자 교체한다.
  교체 뒤 전체 해시·읽기 전용·링크를 다시 검사한다. 상태 파일(원자 쓰기)의 진행 기록으로 중단 뒤에도 내용 대조로 되돌린다.
- 커밋 전 실패·중단이면 직전 승인 쌍(앱+이미지)을 바이트 그대로 되돌린다. 커밋 뒤면 새 쌍이 활성이고 직전 쌍은 이전 칸에 있다.
- 철회된 승인(누적 철회 목록, 설치 기록에 가장 높은 serial을 남긴다)은 설치·되돌리기 모두 거절한다.
- 제거는 설치한 이미지 캐시(Images·이전·임시 칸, 승인 사본, 상태)만 지운다. 앱과 철회 기록은 남긴다.

실패 주입(시험용): HEJO_INSTALL_FAIL_AT=<지점>, HEJO_INSTALL_FAIL_MODE=raise|exit. 지점은 FAIL_POINTS.
"""

from __future__ import annotations

import argparse
import ctypes
import fcntl
import hashlib
import json
import os
import plistlib
import shutil
import signal
import stat
import subprocess
import sys
import tempfile
import zipfile
from typing import Dict, List, Optional, Tuple

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import image_approval as ia  # noqa: E402
import release_rules as rr  # noqa: E402

BUNDLE_FORMAT = "hejo-studio-bundle-v1"
STATE_FORMAT = "hejo-install-state-v1"
APP_NAME = "HEJO.app"
BUNDLE_ID = "app.hejo.HEJO"
IMAGE_PIN = "Contents/Resources/StudioImage.sha256"
CODESIGN = "/usr/bin/codesign"
DITTO = "/usr/bin/ditto"
RENAME_SWAP = 0x2
FAIL_POINTS = ("verified", "app-staged", "images-staged", "prepared", "images-swapped", "app-swapped", "reverified",
               "committed", "finalized")
JOB_RUNNING_EXIT = 3


class Refused(ia.Rejected):
    pass


# -- 공통 -----------------------------------------------------------------------------------------------------------


def fail_point(name: str) -> None:
    if os.environ.get("HEJO_INSTALL_FAIL_AT") == name:
        if os.environ.get("HEJO_INSTALL_FAIL_MODE") == "exit":
            os._exit(70)  # 중단(정리 없음)을 흉내 낸다
        raise Refused("injected-failure")


def lexists(path: str) -> bool:
    return os.path.lexists(path)


def require_real_dir(path: str, code: str) -> None:
    try:
        info = os.lstat(path)
    except OSError:
        raise Refused(code)
    if not stat.S_ISDIR(info.st_mode):
        raise Refused(code)


def tree_digest(path: str) -> Optional[str]:
    """폴더 전체(상대 경로·종류·내용·링크 대상)의 sha256. 없으면 None."""
    if not lexists(path):
        return None
    h = hashlib.sha256()
    if not os.path.isdir(path) or os.path.islink(path):
        h.update(b"F" + ia.sha256_file(path).encode())
        return h.hexdigest()
    for root, dirs, files in os.walk(path):
        dirs.sort()
        rel = os.path.relpath(root, path)
        h.update(b"D\0" + rel.encode() + b"\0")
        for name in sorted(files + [d for d in dirs if os.path.islink(os.path.join(root, d))]):
            full = os.path.join(root, name)
            h.update(b"E\0" + os.path.join(rel, name).encode() + b"\0")
            if os.path.islink(full):
                h.update(b"L" + os.readlink(full).encode() + b"\0")
            else:
                h.update(b"R" + ia.sha256_file(full).encode() + b"\0")
    return h.hexdigest()


def remove_tree(path: str) -> None:
    if not lexists(path):
        return
    if os.path.islink(path) or not os.path.isdir(path):
        os.unlink(path)
        return
    for root, dirs, _ in os.walk(path):
        for d in dirs:
            p = os.path.join(root, d)
            if not os.path.islink(p):
                os.chmod(p, 0o755)
    os.chmod(path, 0o755)
    shutil.rmtree(path)


def swap(a: str, b: str) -> None:
    """a와 b를 원자적으로 맞바꾼다(macOS renamex_np RENAME_SWAP). b가 없으면 a를 b로 옮긴다."""
    if not lexists(b):
        os.rename(a, b)
        return
    libc = ctypes.CDLL(None, use_errno=True)
    fn = getattr(libc, "renamex_np", None)
    if fn is None:
        raise Refused("swap-unsupported")
    if fn(os.fsencode(a), os.fsencode(b), RENAME_SWAP) != 0:
        raise Refused("swap-failed")


def atomic_write(path: str, data: bytes, mode: int = 0o600) -> None:
    fd, tmp = tempfile.mkstemp(prefix=".tmp-", dir=os.path.dirname(path))
    try:
        with os.fdopen(fd, "wb") as f:
            f.write(data)
            f.flush()
            os.fsync(f.fileno())
        os.chmod(tmp, mode)
        os.rename(tmp, path)
    except BaseException:
        if lexists(tmp):
            os.unlink(tmp)
        raise
    dfd = os.open(os.path.dirname(path), os.O_RDONLY)
    try:
        os.fsync(dfd)
    finally:
        os.close(dfd)


def dumps(obj) -> bytes:
    return (json.dumps(obj, sort_keys=True, indent=1, ensure_ascii=False) + "\n").encode("utf-8")


# -- 앱 검사 --------------------------------------------------------------------------------------------------------


def _run(args: List[str]) -> subprocess.CompletedProcess:
    return subprocess.run(args, capture_output=True, text=True, timeout=300)


def signature_kind(app: str) -> str:
    details = _run([CODESIGN, "-d", "--verbose=2", app])
    if details.returncode != 0:
        raise Refused("app-signature-invalid")
    return "adhoc" if "Signature=adhoc" in details.stdout + details.stderr else "identity"


def leaf_sha1(app: str) -> str:
    work = tempfile.mkdtemp(prefix="hejo-cert-")
    try:
        if _run([CODESIGN, "-d", "--extract-certificates=" + os.path.join(work, "cert"), app]).returncode != 0:
            raise Refused("app-signature-invalid")
        cert = os.path.join(work, "cert0")
        if not os.path.isfile(cert):
            raise Refused("app-signature-invalid")
        with open(cert, "rb") as f:
            return hashlib.sha1(f.read()).hexdigest()
    finally:
        shutil.rmtree(work, ignore_errors=True)


def app_info(app: str) -> Tuple[str, str, Optional[str]]:
    """(버전, 빌드, 앱 안의 StudioImage.sha256 값). 번들 ID가 다르면 거절."""
    try:
        info = os.lstat(app)
    except OSError:
        raise Refused("app-missing")
    if not stat.S_ISDIR(info.st_mode):
        raise Refused("app-invalid")
    plist = ia.read_regular(os.path.join(app, "Contents/Info.plist"), 1 << 20, "app-invalid", "app-invalid")
    try:
        data = plistlib.loads(plist)
    except Exception:
        raise Refused("app-invalid")
    if data.get("CFBundleIdentifier") != BUNDLE_ID:
        raise Refused("app-invalid")
    pin_path = os.path.join(app, IMAGE_PIN)
    pin = None
    if lexists(pin_path):
        pin = ia.read_regular(pin_path, 256, "app-invalid", "app-invalid").decode("ascii", "replace").strip()
    return str(data.get("CFBundleShortVersionString", "")), str(data.get("CFBundleVersion", "")), pin


def check_app(app: str, version: str, build: str, approved_sha: str, allow_adhoc: bool,
              active_app: Optional[str] = None) -> str:
    """앱 서명과 승인 쌍 묶임을 검사하고 앱 폴더 digest를 돌려준다."""
    v, b, pin = app_info(app)
    if v != version or b != build:
        raise Refused("app-version-mismatch")
    if pin != approved_sha:
        raise Refused("app-image-mismatch")
    if _run([CODESIGN, "--verify", "--deep", "--strict", app]).returncode != 0:
        raise Refused("app-signature-invalid")
    kind = signature_kind(app)
    if kind != "identity" and not allow_adhoc:
        raise Refused("app-not-identity-signed")
    if active_app and lexists(active_app) and not os.path.islink(active_app):
        try:
            active_kind = signature_kind(active_app)
        except Refused:
            active_kind = "adhoc"
        if active_kind == "identity" and (kind != "identity" or leaf_sha1(app) != leaf_sha1(active_app)):
            raise Refused("app-signer-changed")  # sign-app.sh의 지정 요구 사항과 같은 규칙: 같은 인증서만
    return tree_digest(app) or ""


def extract_app(archive: str, dest_parent: str) -> str:
    """ditto로 압축을 풀고 HEJO.app 하나만 있는지 본다. 풀린 앱 경로를 돌려준다."""
    stage = tempfile.mkdtemp(prefix=".hejo-stage-", dir=dest_parent)
    if _run([DITTO, "-x", "-k", archive, stage]).returncode != 0:
        remove_tree(stage)
        raise Refused("app-archive-invalid")
    if os.listdir(stage) != [APP_NAME] or os.path.islink(os.path.join(stage, APP_NAME)):
        remove_tree(stage)
        raise Refused("app-archive-invalid")
    return os.path.join(stage, APP_NAME)


def zip_app_info(archive: str) -> Tuple[str, str, Optional[str]]:
    try:
        with zipfile.ZipFile(archive) as zf:
            info = plistlib.loads(zf.read(APP_NAME + "/Contents/Info.plist"))
            try:
                pin = zf.read(APP_NAME + "/" + IMAGE_PIN).decode("ascii", "replace").strip()
            except KeyError:
                pin = None
    except Exception:
        raise Refused("app-archive-invalid")
    if info.get("CFBundleIdentifier") != BUNDLE_ID:
        raise Refused("app-invalid")
    return str(info.get("CFBundleShortVersionString", "")), str(info.get("CFBundleVersion", "")), pin


# -- 묶음 만들기 ----------------------------------------------------------------------------------------------------


def _file_entry(path: str) -> Dict[str, object]:
    return {"sha256": ia.sha256_file(path), "size": os.lstat(path).st_size}


def make_bundle(app_zip: str, images: str, approval: str, trust: str, revocations: Optional[str], out: str,
                allow_adhoc: bool) -> Tuple[str, str]:
    version, build, pin = zip_app_info(app_zip)
    if pin is None:
        raise Refused("app-not-studio")
    approved_sha, appr = ia.verify(images, approval, trust, version, build, revocations)
    if pin != approved_sha:
        raise Refused("app-image-mismatch")
    os.makedirs(out, exist_ok=True)
    out = os.path.realpath(out)
    app = extract_app(app_zip, out)
    try:
        check_app(app, version, build, approved_sha, allow_adhoc)
    finally:
        remove_tree(os.path.dirname(app))
    name = rr.bundle_name(version, build)
    archive = rr.archive_name(version, build)
    staging = tempfile.mkdtemp(prefix=".%s.tmp-" % name, dir=out)
    try:
        os.chmod(staging, 0o755)
        shutil.copyfile(app_zip, os.path.join(staging, archive))
        shutil.copyfile(approval, os.path.join(staging, "approval.json"))
        os.mkdir(os.path.join(staging, "images"))
        for f in ia.IMAGE_SET_FILES:
            shutil.copyfile(os.path.join(images, f), os.path.join(staging, "images", f))
        # 복사한 사본을 다시 검사한다(복사 중 바뀐 원본 차단).
        again, _ = ia.verify(os.path.join(staging, "images"), os.path.join(staging, "approval.json"), trust, version, build,
                             revocations)
        if again != approved_sha:
            raise Refused("image-set-changed")
        manifest = {
            "format": BUNDLE_FORMAT,
            "app": {"version": version, "build": build, "archive": archive,
                    "studio_image_sha256": approved_sha, **_file_entry(os.path.join(staging, archive))},
            "image_set": {"manifest_sha256": approved_sha,
                          "files": {f: _file_entry(os.path.join(staging, "images", f)) for f in ia.IMAGE_SET_FILES}},
            "approval": {"file": "approval.json", "approval_id": appr.approval_id, "approver_key_id": appr.key_id,
                         **_file_entry(os.path.join(staging, "approval.json"))},
        }
        data = dumps(manifest)
        with open(os.path.join(staging, "bundle-manifest.json"), "wb") as f:
            f.write(data)
        for root, _, files in os.walk(staging):
            for f in files:
                os.chmod(os.path.join(root, f), 0o644)
        target = os.path.join(out, name)
        if lexists(target):
            remove_tree(target)
        os.rename(staging, target)
    except BaseException:
        remove_tree(staging)
        raise
    digest = ia.sha256_bytes(data)
    with open(os.path.join(out, name + ".bundle-manifest.sha256"), "w", encoding="ascii") as f:
        f.write(digest + "\n")
    return target, digest


# -- 묶음 검사 ------------------------------------------------------------------------------------------------------


BUNDLE_KEYS = ("format", "app", "image_set", "approval")


def check_bundle(bundle: str) -> Dict[str, object]:
    require_real_dir(bundle, "bundle-missing")
    data = ia.read_regular(os.path.join(bundle, "bundle-manifest.json"), 65536, "bundle-invalid", "bundle-invalid")
    m = ia.strict_json(data, "bundle-invalid")
    ia._keys(m, BUNDLE_KEYS, "bundle-invalid")
    app, images, appr = m["app"], m["image_set"], m["approval"]
    ia._keys(app, ("version", "build", "archive", "studio_image_sha256", "sha256", "size"), "bundle-invalid")
    ia._keys(images, ("manifest_sha256", "files"), "bundle-invalid")
    ia._keys(images["files"], ia.IMAGE_SET_FILES, "bundle-invalid")
    ia._keys(appr, ("file", "approval_id", "approver_key_id", "sha256", "size"), "bundle-invalid")
    if m["format"] != BUNDLE_FORMAT or appr["file"] != "approval.json":
        raise Refused("bundle-invalid")
    try:
        if app["archive"] != rr.archive_name(app["version"], app["build"]):
            raise Refused("bundle-invalid")
    except (ValueError, TypeError):
        raise Refused("bundle-invalid")
    if sorted(os.listdir(bundle)) != sorted([app["archive"], "approval.json", "bundle-manifest.json", "images"]):
        raise Refused("bundle-invalid")
    require_real_dir(os.path.join(bundle, "images"), "bundle-invalid")
    expected = {app["archive"]: app, "approval.json": appr}
    expected.update({os.path.join("images", f): e for f, e in images["files"].items()})
    for rel, entry in expected.items():
        path = os.path.join(bundle, rel)
        try:
            info = os.lstat(path)
        except OSError:
            raise Refused("bundle-invalid")
        if not stat.S_ISREG(info.st_mode):
            raise Refused("bundle-invalid")
        if not isinstance(entry, dict) or ia.sha256_file(path) != entry.get("sha256") or info.st_size != entry.get("size"):
            raise Refused("bundle-hash-mismatch")
    if images["manifest_sha256"] != app["studio_image_sha256"]:
        raise Refused("bundle-invalid")
    return m


# -- 설치 기록 ------------------------------------------------------------------------------------------------------


class Paths:
    def __init__(self, prefix: str, app_dir: Optional[str]):
        if not prefix:
            raise Refused("prefix-required")
        require_real_dir(os.path.realpath(prefix), "prefix-invalid")
        self.prefix = os.path.realpath(prefix)
        self.studio = os.path.join(self.prefix, "Studio")
        self.images = os.path.join(self.studio, "Images")
        self.state_dir = os.path.join(self.studio, ".hejo-install")
        self.state = os.path.join(self.state_dir, "state.json")
        self.incoming_images = os.path.join(self.state_dir, "incoming-Images")
        self.previous_images = os.path.join(self.state_dir, "previous-Images")
        self.approvals = os.path.join(self.state_dir, "approvals")
        self.revocations = os.path.join(self.state_dir, "revocations.json")
        self.set_app_dir(app_dir)

    def set_app_dir(self, app_dir: Optional[str]) -> None:
        self.app_dir = None
        if app_dir:
            require_real_dir(os.path.realpath(app_dir), "app-dir-invalid")
            self.app_dir = os.path.realpath(app_dir)
            self.app = os.path.join(self.app_dir, APP_NAME)
            self.incoming_app = os.path.join(self.app_dir, ".hejo-incoming-" + APP_NAME)
            self.previous_app = os.path.join(self.app_dir, ".hejo-previous-" + APP_NAME)

    def ensure(self) -> None:
        for d in (self.studio, self.state_dir, self.approvals):
            if lexists(d):
                require_real_dir(d, "path-symlink")
            else:
                os.mkdir(d, 0o700)
        if lexists(self.images):
            require_real_dir(self.images, "path-symlink")


def load_state(paths: Paths) -> Optional[dict]:
    if not lexists(paths.state):
        return None
    obj = ia.strict_json(ia.read_regular(paths.state, 1 << 20, "state-invalid", "state-invalid"), "state-invalid")
    if not isinstance(obj, dict) or obj.get("format") != STATE_FORMAT:
        raise Refused("state-invalid")
    return obj


def save_state(paths: Paths, state: dict) -> None:
    atomic_write(paths.state, dumps(state))


def job_check(marker: Optional[str]) -> None:
    if not marker:
        raise Refused("job-marker-required")
    if lexists(marker):
        raise Refused("job-running")


class Lock:
    def __init__(self, paths: Paths):
        self.path = os.path.join(paths.state_dir, "lock")

    def __enter__(self):
        self.fd = os.open(self.path, os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW, 0o600)
        try:
            fcntl.flock(self.fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError:
            os.close(self.fd)
            raise Refused("install-busy")
        return self

    def __exit__(self, *exc):
        os.close(self.fd)


def persisted_revocations(paths: Paths, trust: Dict[str, str]) -> ia.Revocations:
    if not lexists(paths.revocations):
        return ia.Revocations()
    return ia.load_revocations(paths.revocations, trust)


def remember_revocations(paths: Paths, supplied_path: Optional[str], supplied: ia.Revocations, persisted: ia.Revocations) -> None:
    if supplied_path and supplied.serial > persisted.serial:
        with open(supplied_path, "rb") as f:
            atomic_write(paths.revocations, f.read(), 0o600)


def effective_revocations(paths: Paths, trust: Dict[str, str], supplied_path: Optional[str]) -> ia.Revocations:
    persisted = persisted_revocations(paths, trust)
    supplied = ia.load_revocations(supplied_path, trust)
    remember_revocations(paths, supplied_path, supplied, persisted)
    return persisted.merged(supplied)


def readonly_image_check(images: str) -> None:
    require_real_dir(images, "image-set-missing")
    for name in os.listdir(images):
        info = os.lstat(os.path.join(images, name))
        if not stat.S_ISREG(info.st_mode):
            raise Refused("image-set-invalid")
        if info.st_mode & 0o222 or info.st_nlink != 1:
            raise Refused("image-not-read-only")


def stage_images(src: str, dest: str) -> None:
    remove_tree(dest)
    os.mkdir(dest, 0o755)
    for name in ia.IMAGE_SET_FILES:
        shutil.copyfile(os.path.join(src, name), os.path.join(dest, name), follow_symlinks=False)
        os.chmod(os.path.join(dest, name), 0o444)


# -- 교체 트랜잭션 --------------------------------------------------------------------------------------------------


def _undo_one(active: str, src: str, new_d: Optional[str], old_d: Optional[str]) -> None:
    if new_d == old_d:
        return
    if tree_digest(active) == new_d and tree_digest(src) == old_d:
        if old_d is None:
            os.rename(active, src)
        else:
            swap(src, active)


def recover(paths: Paths) -> str:
    """미완료 트랜잭션을 마무리한다. 커밋 전이면 되돌리고, 커밋 뒤면 정리만 끝낸다."""
    state = load_state(paths)
    if not state or not state.get("txn"):
        return "clean"
    txn = state["txn"]
    p = Paths(paths.prefix, txn["app_dir"])  # 트랜잭션을 시작한 앱 폴더 기준으로 되돌린다
    if txn["phase"] == "finalize":
        _finalize(p, state)
        return "finalized"
    src_images, src_app = txn["src_images"], txn["src_app"]
    # 앱을 먼저(나중에 바꾼 것부터) 되돌린다. 무엇이 바뀌었는지는 기록이 아니라 내용(digest)으로 판단한다.
    _undo_one(p.app, src_app, txn["new_app_digest"], txn["old_app_digest"])
    _undo_one(p.images, src_images, txn["new_images_digest"], txn["old_images_digest"])
    if txn["kind"] == "install":
        remove_tree(src_app)
        remove_tree(src_images)
    state["txn"] = None
    save_state(p, state)
    return "rolled-back"


def _finalize(paths: Paths, state: dict) -> None:
    txn = state["txn"]
    if txn["kind"] == "install":
        # 맞바꾼 뒤 incoming 칸에는 직전 쌍이 있다 → 이전 칸으로. 직전 쌍이 없었으면 이전 칸을 비운다.
        for src, prev in ((txn["src_images"], paths.previous_images), (txn["src_app"], paths.previous_app)):
            if lexists(src):
                remove_tree(prev)
                os.rename(src, prev)
            elif state.get("previous") is None:
                remove_tree(prev)
    keep = {p["approval_id"] for p in (state.get("active"), state.get("previous")) if p}
    for name in os.listdir(paths.approvals):
        if name.endswith(".json") and name[:-5] not in keep:
            os.unlink(os.path.join(paths.approvals, name))
    state["txn"] = None
    save_state(paths, state)
    fail_point("finalized")


def verify_active(paths: Paths, pair: dict) -> None:
    readonly_image_check(paths.images)
    sha, _ = ia.check_image_set(paths.images)
    if sha != pair["manifest_sha256"] or tree_digest(paths.images) != pair["images_digest"]:
        raise Refused("post-install-mismatch")
    if lexists(paths.app) and os.path.islink(paths.app):
        raise Refused("path-symlink")
    if tree_digest(paths.app) != pair["app_digest"]:
        raise Refused("post-install-mismatch")
    if _run([CODESIGN, "--verify", "--deep", "--strict", paths.app]).returncode != 0:
        raise Refused("app-signature-invalid")


def activate(paths: Paths, state: dict, kind: str, new: dict, src_images: str, src_app: str, job_marker: str) -> None:
    old = state.get("active")
    txn = {"kind": kind, "phase": "prepared", "app_dir": paths.app_dir, "src_images": src_images, "src_app": src_app,
           "new_images_digest": new["images_digest"], "new_app_digest": new["app_digest"],
           "old_images_digest": tree_digest(paths.images), "old_app_digest": tree_digest(paths.app)}
    state["txn"] = txn
    state["app_dir"] = paths.app_dir
    save_state(paths, state)
    try:
        fail_point("prepared")
        job_check(job_marker)  # 교체 직전 다시 본다
        swap(src_images, paths.images)
        fail_point("images-swapped")
        swap(src_app, paths.app)
        fail_point("app-swapped")
        verify_active(paths, new)
        fail_point("reverified")
    except BaseException:
        recover(paths)
        raise
    state["active"], state["previous"] = new, old
    txn["phase"] = "finalize"
    save_state(paths, state)  # 커밋 지점
    fail_point("committed")
    _finalize(paths, state)


def _install_signal_guard() -> None:
    def handler(signum, frame):
        raise SystemExit(128 + signum)
    signal.signal(signal.SIGTERM, handler)
    signal.signal(signal.SIGHUP, handler)


def _begin(paths: Paths) -> dict:
    paths.ensure()
    recover(paths)
    state = load_state(paths)
    if state is None:
        if lexists(paths.images):
            raise Refused("unmanaged-images")  # 이 설치기가 만들지 않은 Images는 덮지 않는다
        state = {"format": STATE_FORMAT, "active": None, "previous": None, "txn": None, "app_dir": paths.app_dir}
    elif state.get("active") and state.get("app_dir") != paths.app_dir:
        raise Refused("app-dir-changed")  # 앱·이미지 쌍은 같은 앱 폴더에서만 바꾼다
    # 중단된 압축 풀기 잔여물(이 설치기가 붙인 이름만)을 지운다.
    for name in os.listdir(paths.app_dir):
        if name.startswith(".hejo-stage-"):
            remove_tree(os.path.join(paths.app_dir, name))
    return state


def install(bundle: str, prefix: str, app_dir: str, trust_path: str, revocations_path: Optional[str], job_marker: str,
            allow_adhoc: bool) -> dict:
    paths = Paths(prefix, app_dir)
    if not paths.app_dir:
        raise Refused("app-dir-required")
    if not bundle:
        raise Refused("bundle-required")
    job_check(job_marker)
    if not trust_path:
        raise Refused("trust-missing")
    _install_signal_guard()
    paths.ensure()
    with Lock(paths):
        state = _begin(paths)
        trust = ia.load_trust(trust_path)
        revocations = effective_revocations(paths, trust, revocations_path)
        bundle = os.path.realpath(bundle)
        m = check_bundle(bundle)
        version, build = m["app"]["version"], m["app"]["build"]
        approved_sha, approval = ia.verify(os.path.join(bundle, "images"), os.path.join(bundle, "approval.json"),
                                           trust_path, version, build, None, revocations)
        if approved_sha != m["image_set"]["manifest_sha256"] or approval.approval_id != m["approval"]["approval_id"]:
            raise Refused("bundle-invalid")
        fail_point("verified")
        try:
            remove_tree(paths.incoming_app)
            app = extract_app(os.path.join(bundle, m["app"]["archive"]), paths.app_dir)
            try:
                app_digest = check_app(app, version, build, approved_sha, allow_adhoc, paths.app)
                os.rename(app, paths.incoming_app)
            finally:
                remove_tree(os.path.dirname(app))
            fail_point("app-staged")
            stage_images(os.path.join(bundle, "images"), paths.incoming_images)
            readonly_image_check(paths.incoming_images)
            if ia.check_image_set(paths.incoming_images)[0] != approved_sha:
                raise Refused("image-set-changed")
            images_digest = tree_digest(paths.incoming_images)
            fail_point("images-staged")
            active = state.get("active")
            if active and active["app_digest"] == app_digest and active["images_digest"] == images_digest:
                remove_tree(paths.incoming_app)
                remove_tree(paths.incoming_images)
                return {"result": "already-active", "pair": active}
            atomic_write(os.path.join(paths.approvals, approval.approval_id + ".json"), approval.raw)
            new = {"version": version, "build": build, "manifest_sha256": approved_sha, "approval_id": approval.approval_id,
                   "app_digest": app_digest, "images_digest": images_digest}
        except BaseException:
            remove_tree(paths.incoming_app)
            remove_tree(paths.incoming_images)
            raise
        activate(paths, state, "install", new, paths.incoming_images, paths.incoming_app, job_marker)
        return {"result": "installed", "pair": new}


def _approval_for(paths: Paths, pair: dict, trust: Dict[str, str]) -> ia.Approval:
    path = os.path.join(paths.approvals, pair["approval_id"] + ".json")
    return ia.load_approval(path, trust)


def rollback(prefix: str, app_dir: str, trust_path: str, revocations_path: Optional[str], job_marker: str,
             allow_adhoc: bool) -> dict:
    paths = Paths(prefix, app_dir)
    if not paths.app_dir:
        raise Refused("app-dir-required")
    job_check(job_marker)
    if not trust_path:
        raise Refused("trust-missing")
    _install_signal_guard()
    paths.ensure()
    with Lock(paths):
        state = _begin(paths)
        prev = state.get("previous")
        if not prev or not lexists(paths.previous_images) or not lexists(paths.previous_app):
            raise Refused("no-previous")
        trust = ia.load_trust(trust_path)
        revocations = effective_revocations(paths, trust, revocations_path)
        approval = _approval_for(paths, prev, trust)
        readonly_image_check(paths.previous_images)
        sha, components = ia.check_image_set(paths.previous_images)
        ia.check_approval(approval, sha, components, prev["version"], prev["build"], revocations)  # 철회면 revoked
        if sha != prev["manifest_sha256"] or tree_digest(paths.previous_images) != prev["images_digest"]:
            raise Refused("previous-mismatch")
        if check_app(paths.previous_app, prev["version"], prev["build"], sha, allow_adhoc, paths.app) != prev["app_digest"]:
            raise Refused("previous-mismatch")
        activate(paths, state, "rollback", prev, paths.previous_images, paths.previous_app, job_marker)
        return {"result": "rolled-back", "pair": prev}


def verify_installed(prefix: str, app_dir: str, trust_path: str, revocations_path: Optional[str], allow_adhoc: bool) -> str:
    paths = Paths(prefix, app_dir)
    if not paths.app_dir:
        raise Refused("app-dir-required")
    if not trust_path:
        raise Refused("trust-missing")
    state = load_state(paths)
    if not state or not state.get("active"):
        raise Refused("not-installed")
    if state.get("txn"):
        raise Refused("install-pending")
    pair = state["active"]
    for d in (paths.studio, paths.images):
        require_real_dir(d, "path-symlink")
    trust = ia.load_trust(trust_path)
    revocations = persisted_revocations(paths, trust).merged(ia.load_revocations(revocations_path, trust))
    readonly_image_check(paths.images)
    sha, components = ia.check_image_set(paths.images)
    approval = _approval_for(paths, pair, trust)
    ia.check_approval(approval, sha, components, pair["version"], pair["build"], revocations)
    if sha != pair["manifest_sha256"]:
        raise Refused("manifest-hash-mismatch")
    check_app(paths.app, pair["version"], pair["build"], sha, allow_adhoc)
    return sha


def uninstall(prefix: str, job_marker: str) -> List[str]:
    paths = Paths(prefix, None)
    job_check(job_marker)
    require_real_dir(paths.studio, "not-installed")
    require_real_dir(paths.state_dir, "not-installed")
    with Lock(paths):
        state = load_state(paths)
        if state is None:
            raise Refused("not-installed")
        if state.get("txn"):
            recover(paths)
        kept = []
        if lexists(paths.images):
            require_real_dir(paths.images, "path-symlink")
            for name in ia.IMAGE_SET_FILES:
                p = os.path.join(paths.images, name)
                if lexists(p):
                    os.unlink(p)
            try:
                os.rmdir(paths.images)
            except OSError:
                kept.append("Images")  # 설치기가 넣지 않은 항목이 있으면 남긴다
        for p in (paths.previous_images, paths.incoming_images, paths.approvals):
            remove_tree(p)
        os.unlink(paths.state)
        # revocations.json과 lock은 남긴다: 다시 설치해도 철회된 버전이 살아나지 않게 한다.
        return kept


# -- 명령줄 ---------------------------------------------------------------------------------------------------------


def _main(argv: List[str]) -> int:
    parser = argparse.ArgumentParser(prog="bundle_rules.py")
    sub = parser.add_subparsers(dest="cmd", required=True)
    mk = sub.add_parser("make")
    mk.add_argument("--app-zip", required=True)
    mk.add_argument("--images", required=True)
    mk.add_argument("--approval", required=True)
    mk.add_argument("--trust", required=True)
    mk.add_argument("--revocations")
    mk.add_argument("--out", required=True)
    mk.add_argument("--allow-adhoc", action="store_true")
    for name in ("install", "rollback", "verify"):
        p = sub.add_parser(name)
        if name == "install":
            p.add_argument("--bundle")
        p.add_argument("--prefix")
        p.add_argument("--app-dir")
        p.add_argument("--trust")
        p.add_argument("--revocations")
        p.add_argument("--allow-adhoc", action="store_true")
        if name != "verify":
            p.add_argument("--job-marker")
    for name in ("recover", "uninstall"):
        p = sub.add_parser(name)
        p.add_argument("--prefix")
        if name == "uninstall":
            p.add_argument("--job-marker")
    args = parser.parse_args(argv)
    try:
        if args.cmd == "make":
            path, digest = make_bundle(args.app_zip, args.images, args.approval, args.trust, args.revocations, args.out,
                                       args.allow_adhoc)
            print("bundle: %s" % os.path.basename(path))
            print("bundle-manifest sha256: %s" % digest)
            return 0
        if args.cmd != "make" and not args.prefix:
            raise Refused("prefix-required")
        if args.cmd == "install":
            r = install(args.bundle, args.prefix, args.app_dir, args.trust, args.revocations, args.job_marker, args.allow_adhoc)
            pair = r["pair"]
            print("%s: %s %s %s" % (r["result"], pair["version"], pair["build"], pair["manifest_sha256"]))
        elif args.cmd == "rollback":
            r = rollback(args.prefix, args.app_dir, args.trust, args.revocations, args.job_marker, args.allow_adhoc)
            pair = r["pair"]
            print("%s: %s %s %s" % (r["result"], pair["version"], pair["build"], pair["manifest_sha256"]))
        elif args.cmd == "verify":
            try:
                print("ok: %s" % verify_installed(args.prefix, args.app_dir, args.trust, args.revocations, args.allow_adhoc))
            except ia.Rejected as e:
                print("blocked: %s" % e.code)
                return 1
        elif args.cmd == "recover":
            paths = Paths(args.prefix, None)
            if not lexists(paths.state):
                print("recover: clean")
                return 0
            paths.ensure()
            with Lock(paths):
                print("recover: %s" % recover(paths))
        elif args.cmd == "uninstall":
            kept = uninstall(args.prefix, args.job_marker)
            print("uninstalled: image cache" + (" (kept unmanaged entries)" if kept else ""))
    except ia.Rejected as e:
        print("refused: %s" % e.code, file=sys.stderr)
        return JOB_RUNNING_EXIT if e.code == "job-running" else 1
    except (OSError, subprocess.SubprocessError):
        print("refused: io-error", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(_main(sys.argv[1:]))
