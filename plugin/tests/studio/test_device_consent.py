"""기기 등록부와 서명 확인. 등록부는 임시 폴더이고 관리자 소유만 대역이며, 열쇠와 서명은 `/usr/bin/openssl`이 만든다."""
import base64
import hashlib
import json
import os
import re
import stat
import subprocess
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from threading import Barrier
from types import SimpleNamespace

import pytest
from harness import DeviceKey

from hejo_app.errors import ApiError
from hejo_app.studio import device_check
from hejo_app.studio.device_consent import DeviceConsent

EXAMPLES = Path(__file__).resolve().parents[3] / "docs/api-examples/plugin"
NOW = 1767225600.7
GRANT = dict(kind="tool", name="daily-report", action="grant", version="1.0.0", revision=0)
CONNECT = dict(service="reports", scopes=["read"], revision=0)
RECORD = json.loads((Path(__file__).parent / "fixtures/approval_digest.json").read_text())[0]["record"]


def digest(profile, operation, body):
    """계약의 정규 JSON을 시험이 따로 계산한다."""
    data = json.dumps(dict(profile=profile, operation=operation, body=body), sort_keys=True, ensure_ascii=False,
                      separators=(",", ":"))
    return hashlib.sha256(data.encode()).hexdigest()


@pytest.fixture
def admin(hermes_home, monkeypatch):
    root = hermes_home.resolve() / "manager"
    folder = root / str(os.geteuid()) / "Devices"
    folder.mkdir(parents=True)
    monkeypatch.setattr(device_check, "ROOT", root)
    ancestors = {(d.stat().st_dev, d.stat().st_ino) for d in root.parents}
    original = os.fstat
    state = SimpleNamespace(folder=folder, file_uid=0, folder_uid=0, gid=os.getegid(), now=NOW)

    def fstat(fd):
        info = original(fd)
        if (info.st_dev, info.st_ino) in ancestors:
            return SimpleNamespace(st_uid=0, st_mode=0o755)
        fields = {key: getattr(info, key) for key in dir(info) if key.startswith("st_")}
        fields.update(st_uid=state.file_uid if stat.S_ISREG(info.st_mode) else state.folder_uid, st_gid=state.gid)
        return SimpleNamespace(**fields)

    monkeypatch.setattr(os, "fstat", fstat)
    state.consent = DeviceConsent(clock=lambda: state.now)
    return state


@pytest.fixture
def key(admin, tmp_path):
    made = DeviceKey(tmp_path)
    enroll(admin, made)
    return made


def enroll(admin, key):
    return install(admin.folder / key.id, key.content.encode())


def install(path, data):
    path.write_bytes(data)
    path.chmod(0o440)
    return path


def refused(admin, proof, *, status=403, change=("atlas", "grants", GRANT)):
    with pytest.raises(ApiError) as error:
        admin.consent.verify(*change, proof)
    assert (error.value.status, error.value.code) == (status, {403: "forbidden", 422: "invalid_value"}[status])


def signed(admin, key, change=("atlas", "grants", GRANT), **device):
    return key.proof(admin.consent.issue(), digest(*change), **device)


# -- 등록부 ------------------------------------------------------------------------------------------------------------

def test_registered_device_is_listed_and_can_sign(admin, key):
    assert admin.consent.devices() == [{"id": key.id, "kind": "mac"}]
    assert admin.consent.problem() is None
    for change in (("atlas", "grants", GRANT), ("atlas", "connections", CONNECT),
                   ("atlas", "disconnect", dict(service="reports", revision=1)),
                   ("dev", "push", dict(approval=RECORD, message_id=None)),
                   ("dev", "push", dict(approval=RECORD, message_id="msg_example_1"))):
        assert admin.consent.verify(*change, signed(admin, key, change)) is True


def test_missing_registry_has_no_device(admin, key):
    admin.folder.joinpath(key.id).unlink()
    assert admin.consent.devices() == [] and admin.consent.problem() == "no_device"
    admin.folder.rmdir()
    assert admin.consent.devices() == [] and admin.consent.problem() == "no_device"
    refused(admin, signed(admin, key))


def _hardlink(admin, path):
    path.with_name("alias").hardlink_to(path)


def _symlink(admin, path):
    path.symlink_to(path.rename(path.with_name("moved")))


def _folder_symlink(admin, path):
    admin.folder.symlink_to(admin.folder.rename(admin.folder.with_name("moved")), target_is_directory=True)


@pytest.mark.parametrize("loosen", [
    lambda admin, path: setattr(admin, "file_uid", 501),
    lambda admin, path: setattr(admin, "folder_uid", 501),
    lambda admin, path: setattr(admin, "gid", admin.gid + 1),
    lambda admin, path: path.chmod(0o444),
    lambda admin, path: path.chmod(0o460),
    lambda admin, path: path.chmod(0o400),
    lambda admin, path: admin.folder.chmod(0o775),
    lambda admin, path: admin.folder.parent.chmod(0o757),
    _hardlink, _symlink, _folder_symlink,
], ids=["file_owner", "folder_owner", "group", "mode_444", "mode_460", "mode_400", "folder_group_writable",
        "parent_other_writable", "hardlink", "symlink", "folder_symlink"])
def test_loose_file_or_folder_is_no_device(admin, key, loosen):
    proof = signed(admin, key)
    loosen(admin, admin.folder / key.id)
    assert admin.consent.devices() == [] and admin.consent.problem() == "no_device"
    refused(admin, proof)


def test_content_must_be_the_named_key_only(admin, key, tmp_path):
    other = DeviceKey(tmp_path)
    path = admin.folder / key.id

    def named(raw):
        return hashlib.sha256(raw).hexdigest(), base64.b64encode(raw)

    x, y = key.key[1:33], key.key[33:]
    wrong = [(key.id, other.content.encode()), (key.id, key.content.encode() + b"\n"), (key.id, b" " + key.content.encode()),
             (key.id, key.content.rstrip("=").encode()), (key.id, key.key), (key.id, b"0"),
             named(key.key[:64]), named(key.key + b"\0"), named(b"\2" + x), named(b"\5" + x + y), named(x + y)]
    path.unlink()
    for name, content in wrong:
        bad = install(admin.folder / name, content)
        assert admin.consent.devices() == [] and admin.consent.problem() == "no_device"
        refused(admin, signed(admin, key))
        bad.unlink()
    path.mkdir()
    assert admin.consent.devices() == []
    path.rmdir()
    install(admin.folder / key.id.upper(), key.content.encode())
    assert admin.consent.devices() == []


def test_file_changed_while_reading_is_no_device(admin, key, monkeypatch):
    original, reads = os.fstat, []

    def fstat(fd):
        info = original(fd)
        if hasattr(info, "st_mtime_ns") and stat.S_ISREG(info.st_mode):
            reads.append(fd)
            info.st_mtime_ns += len(reads)
        return info

    monkeypatch.setattr(os, "fstat", fstat)
    assert admin.consent.devices() == [] and len(reads) == 2


def test_broken_neighbour_does_not_hide_a_device(admin, key):
    install(admin.folder / ("0" * 64), b"broken")
    install(admin.folder / "notes.txt", b"notes")
    assert admin.consent.devices() == [{"id": key.id, "kind": "mac"}]
    assert admin.consent.verify("atlas", "grants", GRANT, signed(admin, key))


@pytest.mark.parametrize("valid", [True, False])
def test_sixteen_devices_are_allowed_and_a_seventeenth_name_blocks_all(admin, key, tmp_path, valid):
    for _ in range(15):
        enroll(admin, DeviceKey(tmp_path))
    install(admin.folder / "notes.txt", b"notes")
    assert len(admin.consent.devices()) == 16 and admin.consent.problem() is None
    assert admin.consent.verify("atlas", "grants", GRANT, signed(admin, key))
    extra = enroll(admin, DeviceKey(tmp_path)) if valid else install(admin.folder / ("0" * 64), b"broken")
    assert admin.consent.problem() == "too_many_devices"
    refused(admin, signed(admin, key))
    extra.unlink()
    assert admin.consent.problem() is None
    assert admin.consent.verify("atlas", "grants", GRANT, signed(admin, key))


# -- openssl ------------------------------------------------------------------------------------------------------------

def test_openssl_accepts_only_the_exact_signature(tmp_path):
    key, other = DeviceKey(tmp_path), DeviceKey(tmp_path)
    message = "글\n끝".encode()
    good = base64.b64decode(key.sign(message))
    assert device_check.verify(key.key, message, good) is True
    for args in ((other.key, message, good), (key.key, message + b"\n", good), (key.key, b"", good),
                 (key.key, message, good[:-1]), (key.key, message, good + b"\0"), (key.key, message, b""),
                 (key.key, message, b"\0" * 70), (key.key, message, good * 2000), (key.key[:64], message, good),
                 (b"\2" + key.key[1:], message, good), (b"\4" + b"\1" * 64, message, good), (b"", message, good)):
        assert device_check.verify(*args) is False


def test_openssl_runs_without_the_callers_environment_or_files(tmp_path, monkeypatch):
    key, calls, original = DeviceKey(tmp_path), [], subprocess.run

    def run(args, **options):
        calls.append((args, options))
        return original(args, **options)

    monkeypatch.setenv("OPENSSL_CONF", str(tmp_path / "planted.cnf"))
    monkeypatch.setattr(device_check.subprocess, "run", run)
    assert device_check.verify(key.key, b"text", base64.b64decode(key.sign(b"text")))
    args, options = calls[-1]
    assert args[0] == "/usr/bin/openssl" and options["env"] == {"OPENSSL_CONF": "/dev/null"}
    assert options["timeout"] <= 10
    assert [arg for arg in args[1:] if "/" in arg] == [f"/dev/fd/{fd}" for fd in options["pass_fds"]]


@pytest.mark.parametrize("answer", [
    (1, b"Verified OK\n"), (0, b""), (0, b"Verification Failure\n"), (0, b"Verified OK\nmore"),
    subprocess.TimeoutExpired("openssl", 5), FileNotFoundError(),
])
def test_unclear_openssl_answer_is_a_failure(tmp_path, monkeypatch, answer):
    key = DeviceKey(tmp_path)
    signature = base64.b64decode(key.sign(b"text"))

    def run(args, **options):
        if isinstance(answer, Exception):
            raise answer
        return subprocess.CompletedProcess(args, answer[0], answer[1], b"")

    monkeypatch.setattr(device_check.subprocess, "run", run)
    assert device_check.verify(key.key, b"text", signature) is False


# -- 일회 번호와 서명 ----------------------------------------------------------------------------------------------------

def test_issue_matches_the_contract(admin, key):
    example = json.loads((EXAMPLES / "studio-consent-post-ok.json").read_text())["response"]
    first, second = admin.consent.issue(), admin.consent.issue()
    assert first.keys() == example.keys()
    assert re.fullmatch("[0-9a-f]{64}", first["nonce"]) and first["nonce"] != second["nonce"]
    assert type(first["expires"]) is int and first["expires"] == 1767225660
    assert first["devices"] == [{"id": key.id, "kind": "mac"}]
    assert (first["uid"], first["gid"]) == (os.geteuid(), os.getegid())


def test_only_sixty_four_numbers_are_kept_for_sixty_seconds(admin, key):
    first = signed(admin, key)
    for _ in range(63):
        admin.consent.issue()
    with pytest.raises(ApiError) as error:
        admin.consent.issue()
    assert error.value.status == 503
    admin.now = first["expires"]
    refused(admin, first)
    assert admin.consent.verify("atlas", "grants", GRANT, signed(admin, key))


def test_missing_signature_is_refused(admin, key):
    refused(admin, None)


def test_signature_works_once_and_not_after_restart(admin, key):
    proof = signed(admin, key)
    assert admin.consent.verify("atlas", "grants", GRANT, proof) is True
    refused(admin, proof)
    proof = signed(admin, key)
    admin.consent = DeviceConsent(clock=lambda: admin.now)
    refused(admin, proof)


def test_signature_expires(admin, key):
    late, last = signed(admin, key), signed(admin, key)
    admin.now = last["expires"] - 0.1
    assert admin.consent.verify("atlas", "grants", GRANT, last)
    admin.now = late["expires"]
    refused(admin, late)
    admin.now = NOW
    refused(admin, late)


@pytest.mark.parametrize("change", [
    ("atlas", "grants", dict(GRANT, version="1.0.1")), ("atlas", "grants", dict(GRANT, revision=1)),
    ("mira", "grants", GRANT), ("atlas", "connections", CONNECT),
    ("atlas", "disconnect", dict(service="reports", revision=0)),
])
def test_signature_is_bound_to_the_exact_change(admin, key, change):
    proof = signed(admin, key)
    refused(admin, proof, change=change)
    refused(admin, proof)


def test_operation_name_is_part_of_the_signature(admin, key):
    body = dict(service="reports", revision=0)
    proof = signed(admin, key, ("atlas", "connections", body))
    refused(admin, proof, change=("atlas", "disconnect", body))


@pytest.mark.parametrize("change", [
    dict(commit="4" * 40), dict(job_id="job_other"), dict(approval_id="apr_other"), dict(title="other"), dict(target="tool"),
    dict(base=None), dict(checks_sha256="4" * 64), dict(shown_at=RECORD["shown_at"] + 1),
])
def test_push_signature_is_bound_to_the_shown_record(admin, key, change):
    proof = signed(admin, key, ("dev", "push", dict(approval=dict(RECORD, **change), message_id=None)))
    refused(admin, proof, change=("dev", "push", dict(approval=RECORD, message_id=None)))


def test_push_signature_is_bound_to_the_message(admin, key):
    proof = signed(admin, key, ("dev", "push", dict(approval=RECORD, message_id="msg_example_1")))
    refused(admin, proof, change=("dev", "push", dict(approval=RECORD, message_id=None)))


def test_only_registered_keys_can_sign(admin, key, tmp_path):
    made_by_server = DeviceKey(tmp_path)
    refused(admin, signed(admin, made_by_server))
    refused(admin, signed(admin, made_by_server, device=key.id))
    refused(admin, signed(admin, key, device=made_by_server.id))
    enroll(admin, made_by_server)
    refused(admin, signed(admin, key, device=made_by_server.id))
    refused(admin, dict(signed(admin, key), device=made_by_server.id))


def test_revoked_device_is_refused_at_once(admin, key):
    proof = signed(admin, key)
    (admin.folder / key.id).unlink()
    refused(admin, proof)
    enroll(admin, key)
    refused(admin, proof)


def test_broken_signature_or_number_is_refused(admin, key):
    def broken(edit):
        proof = signed(admin, key)
        return dict(proof, **edit(proof, base64.b64decode(proof["signature"])))

    def encoded(raw):
        return dict(signature=base64.b64encode(raw).decode())

    for edit in (lambda p, raw: encoded(raw[:-1]), lambda p, raw: encoded(raw[:20]), lambda p, raw: encoded(raw + b"\0"),
                 lambda p, raw: encoded(raw[:-1] + bytes([raw[-1] ^ 1])), lambda p, raw: dict(signature=p["signature"][:-3]),
                 lambda p, raw: dict(expires=p["expires"] + 1), lambda p, raw: dict(nonce="0" * 64),
                 lambda p, raw: dict(nonce=admin.consent.issue()["nonce"])):
        refused(admin, broken(edit))


def test_unsigned_request_matches_the_contract_example(admin, key):
    example = json.loads((EXAMPLES / "studio-approvals-post-unsigned.json").read_text())
    with pytest.raises(ApiError) as error:
        admin.consent.verify("dev", "push", dict(approval=RECORD, message_id=None), example["request"]["body"]["consent"])
    assert (error.value.status, error.value.body()) == (example["status"], example["response"])


def test_malformed_proof_is_invalid(admin, key):
    good = signed(admin, key)
    for bad in ([], "signature", {}, dict(good, approved=True), {k: v for k, v in good.items() if k != "device"},
                dict(good, device=good["device"].upper()), dict(good, device=None), dict(good, nonce=good["nonce"][:-1]),
                dict(good, nonce=[good["nonce"]]), dict(good, expires=str(good["expires"])), dict(good, expires=True),
                dict(good, expires=float(good["expires"])), dict(good, signature=""), dict(good, signature=None),
                dict(good, signature=good["signature"] + "\n"), dict(good, signature="not base64"),
                dict(good, signature="A" * 1000)):
        refused(admin, bad, status=422)
    refused(admin, good, status=422, change=("atlas", "grants", dict(GRANT, approved=True)))
    assert admin.consent.verify("atlas", "grants", GRANT, good) is True


def test_another_program_can_only_waste_the_number(admin, key, tmp_path):
    proof = signed(admin, key)
    thief = DeviceKey(tmp_path).proof(proof, digest("atlas", "grants", GRANT), device=key.id)
    refused(admin, thief)
    refused(admin, proof)


def test_concurrent_requests_use_a_number_once(admin, key):
    ready = Barrier(2, timeout=5)

    def use(proof):
        ready.wait()
        try:
            return admin.consent.verify("atlas", "grants", GRANT, proof)
        except ApiError as error:
            return error.status

    with ThreadPoolExecutor(max_workers=2) as pool:
        for _ in range(10):
            assert sorted(pool.map(use, [signed(admin, key)] * 2)) == [True, 403]
