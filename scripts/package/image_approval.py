"""개발실 이미지 세트의 외부 승인 검사(릴리스 승인 주체의 서명 → 앱 서명 전 StudioImage.sha256). 표준 라이브러리와 macOS 기본
`/usr/bin/ssh-keygen`만 쓴다(Python 3.9 호환).

서명 방식: OpenSSH 서명(SSHSIG, `ssh-keygen -Y sign/verify`), 키는 Ed25519(`ssh-ed25519` 또는 하드웨어 키
OpenSSH의 `sk-ssh-ed25519` 형식). 고른 이유는 다음과 같다.
- macOS 기본 설치에 들어 있다(`/usr/bin/ssh-keygen`). gpgv·Homebrew openssl이 없는 깨끗한 Mac에서도 오프라인으로 검사된다.
- 이름공간(namespace)이 서명에 묶인다. 이미지 승인(`hejo-studio-image`)과 철회 목록(`hejo-studio-revocation`) 서명을 서로,
  그리고 같은 키로 만든 다른 SSH 서명과 바꿔 쓸 수 없다.
- 검사는 신뢰 파일에 고정한 공개 키·지문으로 만든 allowed_signers 한 줄로만 한다. 공개 키 지문(SHA256:…)을 신뢰 파일에서 다시
  계산해 대조하므로 키를 바꿔치기하면 `trust-invalid`다. 신뢰 기준은 검사하는 이미지 세트·승인 파일에서 나오지 않는다.

파일 형식(모두 UTF-8 JSON, 키 집합이 정확히 같아야 하고 중복 키는 거절한다):
- 신뢰 파일 `hejo-image-trust-v1`: `{"format", "namespace": "hejo-studio-image", "signers": [{"key_id", "public_key", "fingerprint"}]}`
  (예: image-trust.example.json, 실제 키는 저장소에 두지 않는다).
- 승인 파일 `hejo-image-approval-v1`: `{"format", "statement": "<진술 JSON 문자열>", "signature": "<SSH SIGNATURE 원문>"}`.
  서명 대상은 statement 문자열의 UTF-8 바이트 그대로다(정규화 모호성 없음). 진술 `hejo-image-approval-statement-v1`의 키:
  format, purpose(development-v2), app_version, app_build, manifest_sha256, components{kernel,root,executor,observer: sha256},
  approver_key_id, approval_id(소문자 16진 32자), issued_at(YYYY-MM-DDTHH:MM:SSZ), revocations_min_serial(정수, 0이면 철회 목록 불요).
- 철회 목록 `hejo-image-revocations-v1`: `{"format", "statement", "signature"}`, 진술 `hejo-image-revocation-statement-v1`:
  serial, issued_at, revoked_approval_ids[], revoked_manifest_sha256[]. 목록은 누적형이다(새 serial이 이전 항목을 모두 포함).
- 이미지 세트 폴더: 정확히 Image·root.img·manifest.json 세 일반 파일(심볼릭 링크·다른 항목 거절). manifest는 interfaces-v5의
  development-v2 형식만 받는다. kernel→Image, root→root.img는 파일 해시를 대조하고 executor·observer는 root 안에 있으므로 승인
  진술의 해시와만 대조한다.

자체 계산한 해시만으로는 승인되지 않는다: 성공 출력(승인된 manifest sha256)은 고정 키의 유효 서명과 모든 대조를 통과해야만 나온다.

명령줄(`python3 -I image_approval.py …`):
  verify --images D --approval F --trust T [--revocations R] --version V --build B
      성공: 표준 출력에 승인된 manifest sha256 한 줄, 종료 0. 실패: 표준 오류에 `rejected: <사유 코드>`, 종료 1.
  check-manifest <manifest.json>            형식만 검사(승인 아님). 종료 0/1.
  statement --manifest F --version V --build B --key-id K [--revocations-min-serial N]
      승인 주체가 서명할 진술(서명 아님)을 표준 출력에 쓴다.
  assemble --statement F --signature S      진술과 SSH 서명을 승인 파일 JSON으로 묶는다(서명하지 않는다).
  revocation-statement --serial N [--approval-id X]… [--manifest-sha256 Y]…
  assemble-revocations --statement F --signature S
"""

from __future__ import annotations

import argparse
import base64
import datetime as _dt
import hashlib
import json
import os
import re
import secrets
import shutil
import stat
import subprocess
import sys
import tempfile
from typing import Dict, List, Optional, Tuple

PURPOSE = "development-v2"
COMPONENTS = ("kernel", "root", "executor", "observer")
COMPONENT_FILES = {"kernel": "Image", "root": "root.img"}
IMAGE_SET_FILES = ("Image", "root.img", "manifest.json")
MANIFEST_LIMIT = 16384  # StudioVM.swift와 같은 상한
DOC_LIMIT = 65536
APPROVAL_NAMESPACE = "hejo-studio-image"
REVOCATION_NAMESPACE = "hejo-studio-revocation"
TRUST_FORMAT = "hejo-image-trust-v1"
APPROVAL_FORMAT = "hejo-image-approval-v1"
STATEMENT_FORMAT = "hejo-image-approval-statement-v1"
REVOCATIONS_FORMAT = "hejo-image-revocations-v1"
REVOCATION_STATEMENT_FORMAT = "hejo-image-revocation-statement-v1"
KEY_TYPES = ("ssh-ed25519", "sk-ssh-ed25519" + "\x40" + "openssh.com")  # 하드웨어 키 형식 이름(OpenSSH 표준 문자열)
FUTURE_SLACK = _dt.timedelta(minutes=10)

SHA_RE = re.compile(r"[0-9a-f]{64}")
KEY_ID_RE = re.compile(r"[A-Za-z0-9._-]{1,64}")
APPROVAL_ID_RE = re.compile(r"[0-9a-f]{32}")
VERSION_RE = re.compile(r"[0-9A-Za-z._-]{1,64}")  # release_rules.VERSION_PATTERN과 같다
BUILD_RE = re.compile(r"[0-9]{12}")
ISSUED_RE = re.compile(r"[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z")
FINGERPRINT_RE = re.compile(r"SHA256:[A-Za-z0-9+/]{43}")


class Rejected(Exception):
    """검사 거절. code는 짧은 사유 코드(값·경로를 담지 않는다)."""

    def __init__(self, code: str):
        super().__init__(code)
        self.code = code


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def sha256_file(path: str) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def _no_duplicates(pairs):
    out = {}
    for key, value in pairs:
        if key in out:
            raise ValueError("duplicate key")
        out[key] = value
    return out


def strict_json(data: bytes, code: str):
    try:
        return json.loads(data.decode("utf-8"), object_pairs_hook=_no_duplicates)
    except (UnicodeDecodeError, ValueError):
        raise Rejected(code)


def read_regular(path: str, limit: int, missing: str, bad: str) -> bytes:
    """심볼릭 링크가 아닌 일반 파일만 상한 안에서 읽는다."""
    try:
        info = os.lstat(path)
    except FileNotFoundError:
        raise Rejected(missing)
    except OSError:
        raise Rejected(bad)
    if not stat.S_ISREG(info.st_mode) or info.st_size > limit:
        raise Rejected(bad)
    with open(path, "rb") as f:
        data = f.read(limit + 1)
    if len(data) > limit:
        raise Rejected(bad)
    return data


def _keys(obj, expected, code: str) -> None:
    if not isinstance(obj, dict) or set(obj.keys()) != set(expected):
        raise Rejected(code)


def _text(value, pattern: Optional[re.Pattern] = None) -> bool:
    return isinstance(value, str) and value != "" and len(value) <= 512 and (pattern is None or pattern.fullmatch(value) is not None)


def _issued_ok(value) -> bool:
    if not _text(value, ISSUED_RE):
        return False
    try:
        when = _dt.datetime.strptime(value, "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=_dt.timezone.utc)
    except ValueError:
        return False
    return when <= _dt.datetime.now(_dt.timezone.utc) + FUTURE_SLACK


# -- manifest ------------------------------------------------------------------------------------------------------


def parse_manifest(data: bytes) -> Dict[str, Dict[str, str]]:
    """development-v2 manifest만 받는다. 구형(paseo·provider)·혼합·추가 키·빈 값은 manifest-format."""
    if len(data) > MANIFEST_LIMIT:
        raise Rejected("manifest-format")
    obj = strict_json(data, "manifest-format")
    _keys(obj, ("purpose",) + COMPONENTS, "manifest-format")
    if obj["purpose"] != PURPOSE:
        raise Rejected("manifest-format")
    for name in COMPONENTS:
        item = obj[name]
        _keys(item, ("source", "version", "sha256"), "manifest-format")
        if not (_text(item["source"]) and _text(item["version"]) and _text(item["sha256"], SHA_RE)):
            raise Rejected("manifest-format")
    return {name: dict(obj[name]) for name in COMPONENTS}


def check_image_set(images: str) -> Tuple[str, Dict[str, Dict[str, str]]]:
    """이미지 세트 폴더를 검사하고 (manifest sha256, 구성요소)를 돌려준다. 승인 판정은 하지 않는다."""
    try:
        info = os.lstat(images)
    except OSError:
        raise Rejected("image-set-missing")
    if not stat.S_ISDIR(info.st_mode):
        raise Rejected("image-set-invalid")
    if sorted(os.listdir(images)) != sorted(IMAGE_SET_FILES):
        raise Rejected("image-set-invalid")
    for name in IMAGE_SET_FILES:
        entry = os.lstat(os.path.join(images, name))
        if not stat.S_ISREG(entry.st_mode):
            raise Rejected("image-set-invalid")
    data = read_regular(os.path.join(images, "manifest.json"), MANIFEST_LIMIT, "image-set-invalid", "manifest-format")
    components = parse_manifest(data)
    for name, filename in COMPONENT_FILES.items():
        if sha256_file(os.path.join(images, filename)) != components[name]["sha256"]:
            raise Rejected("component-mismatch")
    return sha256_bytes(data), components


# -- 신뢰 기준 -------------------------------------------------------------------------------------------------------


def fingerprint(public_key: str) -> str:
    parts = public_key.split()
    if len(parts) < 2 or parts[0] not in KEY_TYPES:
        raise Rejected("trust-invalid")
    try:
        blob = base64.b64decode(parts[1], validate=True)
    except (ValueError, TypeError):
        raise Rejected("trust-invalid")
    # 키 blob 안의 형식 이름이 앞의 형식과 같아야 한다.
    if len(blob) < 4 or blob[4:4 + int.from_bytes(blob[:4], "big")].decode("ascii", "replace") != parts[0]:
        raise Rejected("trust-invalid")
    return "SHA256:" + base64.b64encode(hashlib.sha256(blob).digest()).decode().rstrip("=")


def load_trust(path: str) -> Dict[str, str]:
    """신뢰 파일 → {key_id: 공개 키 한 줄}. 지문이 공개 키에서 다시 계산한 값과 다르면 trust-invalid."""
    obj = strict_json(read_regular(path, DOC_LIMIT, "trust-missing", "trust-invalid"), "trust-invalid")
    _keys(obj, ("format", "namespace", "signers"), "trust-invalid")
    if obj["format"] != TRUST_FORMAT or obj["namespace"] != APPROVAL_NAMESPACE:
        raise Rejected("trust-invalid")
    signers = obj["signers"]
    if not isinstance(signers, list) or not 1 <= len(signers) <= 16:
        raise Rejected("trust-invalid")
    out: Dict[str, str] = {}
    for item in signers:
        _keys(item, ("key_id", "public_key", "fingerprint"), "trust-invalid")
        key_id, public_key, pinned = item["key_id"], item["public_key"], item["fingerprint"]
        if not (_text(key_id, KEY_ID_RE) and isinstance(public_key, str) and _text(pinned, FINGERPRINT_RE)):
            raise Rejected("trust-invalid")
        if key_id in out or fingerprint(public_key) != pinned:
            raise Rejected("trust-invalid")
        parts = public_key.split()
        out[key_id] = parts[0] + " " + parts[1]
    return out


def ssh_keygen() -> str:
    for candidate in ("/usr/bin/ssh-keygen",):
        if os.access(candidate, os.X_OK):
            return candidate
    found = shutil.which("ssh-keygen")
    if not found:
        raise Rejected("verifier-missing")
    return found


def verify_signature(message: bytes, signature: str, key_id: str, public_key: str, namespace: str) -> bool:
    """고정 공개 키 하나로만 만든 allowed_signers로 SSHSIG를 검사한다."""
    if not isinstance(signature, str) or "-----BEGIN SSH SIGNATURE-----" not in signature or len(signature) > 8192:
        return False
    work = tempfile.mkdtemp(prefix="hejo-approval-")
    try:
        signers = os.path.join(work, "allowed_signers")
        sig = os.path.join(work, "message.sig")
        with open(signers, "w", encoding="utf-8") as f:
            f.write('%s namespaces="%s" %s\n' % (key_id, namespace, public_key))
        with open(sig, "w", encoding="utf-8") as f:
            f.write(signature if signature.endswith("\n") else signature + "\n")
        env = {"PATH": "/usr/bin:/bin", "HOME": work, "LC_ALL": "C"}
        result = subprocess.run([ssh_keygen(), "-Y", "verify", "-f", signers, "-I", key_id, "-n", namespace, "-s", sig],
                                input=message, capture_output=True, env=env, timeout=30)
        return result.returncode == 0
    finally:
        shutil.rmtree(work, ignore_errors=True)


def _signed_document(data: bytes, fmt: str, code: str) -> Tuple[bytes, str]:
    obj = strict_json(data, code)
    _keys(obj, ("format", "statement", "signature"), code)
    if obj["format"] != fmt or not isinstance(obj["statement"], str) or not isinstance(obj["signature"], str):
        raise Rejected(code)
    return obj["statement"].encode("utf-8"), obj["signature"]


# -- 철회 목록 -------------------------------------------------------------------------------------------------------


class Revocations:
    def __init__(self, serial: int = 0, approval_ids=(), manifests=()):
        self.serial = serial
        self.approval_ids = set(approval_ids)
        self.manifests = set(manifests)

    def merged(self, other: "Revocations") -> "Revocations":
        return Revocations(max(self.serial, other.serial), self.approval_ids | other.approval_ids, self.manifests | other.manifests)

    def revoked(self, approval_id: str, manifest_sha256: str) -> bool:
        return approval_id in self.approval_ids or manifest_sha256 in self.manifests


def load_revocations(path: Optional[str], trust: Dict[str, str]) -> Revocations:
    """서명된 철회 목록을 읽는다. 신뢰 파일의 어느 고정 키든 서명할 수 있다. 서명이 틀리면 revocations-invalid."""
    if not path:
        return Revocations()
    data = read_regular(path, DOC_LIMIT, "revocations-missing", "revocations-invalid")
    message, signature = _signed_document(data, REVOCATIONS_FORMAT, "revocations-invalid")
    if not any(verify_signature(message, signature, k, v, REVOCATION_NAMESPACE) for k, v in sorted(trust.items())):
        raise Rejected("revocations-invalid")
    obj = strict_json(message, "revocations-invalid")
    _keys(obj, ("format", "serial", "issued_at", "revoked_approval_ids", "revoked_manifest_sha256"), "revocations-invalid")
    ids, manifests = obj["revoked_approval_ids"], obj["revoked_manifest_sha256"]
    if (obj["format"] != REVOCATION_STATEMENT_FORMAT or type(obj["serial"]) is not int or not 1 <= obj["serial"] < 2 ** 31
            or not _issued_ok(obj["issued_at"]) or not isinstance(ids, list) or not isinstance(manifests, list)
            or not all(_text(x, APPROVAL_ID_RE) for x in ids) or not all(_text(x, SHA_RE) for x in manifests)):
        raise Rejected("revocations-invalid")
    return Revocations(obj["serial"], ids, manifests)


# -- 승인 ------------------------------------------------------------------------------------------------------------


class Approval:
    def __init__(self, statement: dict, raw: bytes):
        self.statement = statement
        self.raw = raw
        self.app_version = statement["app_version"]
        self.app_build = statement["app_build"]
        self.manifest_sha256 = statement["manifest_sha256"]
        self.components = statement["components"]
        self.key_id = statement["approver_key_id"]
        self.approval_id = statement["approval_id"]
        self.revocations_min_serial = statement["revocations_min_serial"]


STATEMENT_KEYS = ("format", "purpose", "app_version", "app_build", "manifest_sha256", "components", "approver_key_id",
                  "approval_id", "issued_at", "revocations_min_serial")


def load_approval(path: Optional[str], trust: Dict[str, str]) -> Approval:
    """서명을 먼저 검사하고(고정 키만), 그 뒤에야 진술 내용을 읽는다."""
    if not path:
        raise Rejected("approval-missing")
    raw = read_regular(path, DOC_LIMIT, "approval-missing", "approval-format")
    message, signature = _signed_document(raw, APPROVAL_FORMAT, "approval-format")
    if "-----BEGIN SSH SIGNATURE-----" not in signature:
        raise Rejected("signature-missing")
    # 서명자 id는 진술 안에서 읽지만, 그 id의 고정 키로 검사가 통과해야만 진술을 믿는다.
    try:
        claimed = json.loads(message.decode("utf-8")).get("approver_key_id")
    except (ValueError, AttributeError, UnicodeDecodeError):
        raise Rejected("approval-format")
    if not _text(claimed, KEY_ID_RE) or claimed not in trust:
        raise Rejected("signer-unpinned")
    if not verify_signature(message, signature, claimed, trust[claimed], APPROVAL_NAMESPACE):
        raise Rejected("signature-invalid")
    obj = strict_json(message, "approval-format")
    _keys(obj, STATEMENT_KEYS, "approval-format")
    components = obj["components"]
    if (obj["format"] != STATEMENT_FORMAT or not _text(obj["app_version"], VERSION_RE) or not _text(obj["app_build"], BUILD_RE)
            or not _text(obj["manifest_sha256"], SHA_RE) or not _text(obj["approval_id"], APPROVAL_ID_RE)
            or not _issued_ok(obj["issued_at"]) or type(obj["revocations_min_serial"]) is not int
            or not 0 <= obj["revocations_min_serial"] < 2 ** 31):
        raise Rejected("approval-format")
    if obj["purpose"] != PURPOSE:
        raise Rejected("purpose-mismatch")
    _keys(components, COMPONENTS, "approval-format")
    if not all(_text(components[name], SHA_RE) for name in COMPONENTS):
        raise Rejected("approval-format")
    return Approval(obj, raw)


def check_approval(approval: Approval, manifest_sha: str, components: Dict[str, Dict[str, str]], version: str, build: str,
                   revocations: Revocations) -> None:
    if approval.app_version != version:
        raise Rejected("version-mismatch")
    if approval.app_build != build:
        raise Rejected("build-mismatch")
    if approval.manifest_sha256 != manifest_sha:
        raise Rejected("manifest-hash-mismatch")
    if any(approval.components[name] != components[name]["sha256"] for name in COMPONENTS):
        raise Rejected("component-mismatch")
    if revocations.serial < approval.revocations_min_serial:
        raise Rejected("revocations-stale")
    if revocations.revoked(approval.approval_id, approval.manifest_sha256):
        raise Rejected("revoked")


def verify(images: str, approval_path: Optional[str], trust_path: Optional[str], version: str, build: str,
           revocations_path: Optional[str] = None, extra_revocations: Optional[Revocations] = None) -> Tuple[str, Approval]:
    """전체 릴리스 검사. 성공하면 (승인된 manifest sha256, 승인)을 돌려준다."""
    if not trust_path:
        raise Rejected("trust-missing")
    images_real = os.path.realpath(images)
    for p in (trust_path, approval_path):
        if p and os.path.commonpath([images_real, os.path.realpath(p)]) == images_real:
            raise Rejected("trust-inside-image-set")  # 신뢰 기준·승인은 검사 대상 세트와 따로 와야 한다
    if not _text(version, VERSION_RE) or not _text(build, BUILD_RE):
        raise Rejected("build-not-release")
    trust = load_trust(trust_path)
    approval = load_approval(approval_path, trust)
    manifest_sha, components = check_image_set(images)
    revocations = load_revocations(revocations_path, trust)
    if extra_revocations is not None:
        revocations = revocations.merged(extra_revocations)
    check_approval(approval, manifest_sha, components, version, build, revocations)
    return manifest_sha, approval


# -- 승인 주체용 도우미(서명하지 않는다) -------------------------------------------------------------------------------


def _now() -> str:
    return _dt.datetime.now(_dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def make_statement(manifest_path: str, version: str, build: str, key_id: str, min_serial: int = 0) -> str:
    data = read_regular(manifest_path, MANIFEST_LIMIT, "manifest-missing", "manifest-format")
    components = parse_manifest(data)
    statement = {
        "format": STATEMENT_FORMAT, "purpose": PURPOSE, "app_version": version, "app_build": build,
        "manifest_sha256": sha256_bytes(data), "components": {n: components[n]["sha256"] for n in COMPONENTS},
        "approver_key_id": key_id, "approval_id": secrets.token_hex(16), "issued_at": _now(),
        "revocations_min_serial": min_serial,
    }
    if not _text(version, VERSION_RE) or not _text(build, BUILD_RE) or not _text(key_id, KEY_ID_RE):
        raise Rejected("approval-format")
    return json.dumps(statement, sort_keys=True, separators=(",", ":"))


def make_revocation_statement(serial: int, approval_ids: List[str], manifests: List[str]) -> str:
    if not all(_text(x, APPROVAL_ID_RE) for x in approval_ids) or not all(_text(x, SHA_RE) for x in manifests) or serial < 1:
        raise Rejected("revocations-invalid")
    return json.dumps({"format": REVOCATION_STATEMENT_FORMAT, "serial": serial, "issued_at": _now(),
                       "revoked_approval_ids": sorted(set(approval_ids)), "revoked_manifest_sha256": sorted(set(manifests))},
                      sort_keys=True, separators=(",", ":"))


def assemble(fmt: str, statement_path: str, signature_path: str) -> str:
    with open(statement_path, "rb") as f:
        statement = f.read().decode("utf-8")  # ssh-keygen -Y sign이 서명한 파일 바이트 그대로 담는다
    with open(signature_path, "r", encoding="utf-8") as f:
        signature = f.read()
    return json.dumps({"format": fmt, "statement": statement, "signature": signature}, sort_keys=True, indent=1) + "\n"


def _main(argv: List[str]) -> int:
    parser = argparse.ArgumentParser(prog="image_approval.py")
    sub = parser.add_subparsers(dest="cmd", required=True)
    v = sub.add_parser("verify")
    v.add_argument("--images", required=True)
    v.add_argument("--approval")
    v.add_argument("--trust")
    v.add_argument("--revocations")
    v.add_argument("--version", required=True)
    v.add_argument("--build", required=True)
    c = sub.add_parser("check-manifest")
    c.add_argument("manifest")
    s = sub.add_parser("statement")
    s.add_argument("--manifest", required=True)
    s.add_argument("--version", required=True)
    s.add_argument("--build", required=True)
    s.add_argument("--key-id", required=True)
    s.add_argument("--revocations-min-serial", type=int, default=0)
    a = sub.add_parser("assemble")
    a.add_argument("--statement", required=True)
    a.add_argument("--signature", required=True)
    r = sub.add_parser("revocation-statement")
    r.add_argument("--serial", type=int, required=True)
    r.add_argument("--approval-id", action="append", default=[])
    r.add_argument("--manifest-sha256", action="append", default=[])
    ar = sub.add_parser("assemble-revocations")
    ar.add_argument("--statement", required=True)
    ar.add_argument("--signature", required=True)
    args = parser.parse_args(argv)
    try:
        if args.cmd == "verify":
            sha, _ = verify(args.images, args.approval, args.trust, args.version, args.build, args.revocations)
            print(sha)
        elif args.cmd == "check-manifest":
            parse_manifest(read_regular(args.manifest, MANIFEST_LIMIT, "manifest-missing", "manifest-format"))
            print("manifest-format-ok(승인 아님)")
        elif args.cmd == "statement":
            sys.stdout.write(make_statement(args.manifest, args.version, args.build, args.key_id, args.revocations_min_serial))
        elif args.cmd == "assemble":
            sys.stdout.write(assemble(APPROVAL_FORMAT, args.statement, args.signature))
        elif args.cmd == "revocation-statement":
            sys.stdout.write(make_revocation_statement(args.serial, args.approval_id, args.manifest_sha256))
        elif args.cmd == "assemble-revocations":
            sys.stdout.write(assemble(REVOCATIONS_FORMAT, args.statement, args.signature))
    except Rejected as e:
        print("rejected: %s" % e.code, file=sys.stderr)
        return 1
    except (OSError, subprocess.SubprocessError):
        print("rejected: io-error", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(_main(sys.argv[1:]))
