"""기기 등록부와 서명 확인. 등록부는 임시 폴더이고 관리자 소유만 대역이며, 열쇠와 서명은 `/usr/bin/openssl`이 만든다."""
import base64
import hashlib
import json
import os
import re
import stat
import subprocess
from concurrent.futures import ThreadPoolExecutor
from functools import partial
from pathlib import Path
from threading import Barrier
from types import SimpleNamespace

import pytest
from harness import DeviceKey, PasskeyDevice, base64url, encoded, sha

from hejo_app.clock import SystemClock
from hejo_app.errors import ApiError
from hejo_app.store import Store
from hejo_app.studio import StudioService, device_check, device_consent
from hejo_app.studio.device_consent import DeviceConsent

EXAMPLES = Path(__file__).resolve().parents[3] / "docs/api-examples/plugin"
SAMPLES = json.loads((Path(__file__).parent / "fixtures/approval_digest.json").read_text())
NOW = 1767225600.7
GRANT = dict(kind="tool", name="daily-report", action="grant", version="1.0.0", revision=0)
CONNECT = dict(service="reports", scopes=["read"], revision=0)
DISCONNECT = dict(service="reports", revision=1)
RECORD = SAMPLES[0]["record"]
BUTTON = ("dev", "push", dict(approval=RECORD, message_id=None))
SAID = ("dev", "push", dict(approval=RECORD, message_id="msg_example_1"))
ORIGIN = "https://hejo.example.com"  # PasskeyDevice의 기본 주소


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


@pytest.fixture
def phone(admin, tmp_path):
    made = PasskeyDevice(tmp_path)
    enroll(admin, made)
    return made


def enroll(admin, key):
    return install(admin.folder / key.id, key.content.encode())


def install(path, data):
    path.write_bytes(data)
    path.chmod(0o440)
    return path


def refused(admin, proof, *, status=403, change=("atlas", "grants", GRANT), **options):
    with pytest.raises(ApiError) as error:
        admin.consent.verify(*change, proof, **options)
    assert (error.value.status, error.value.code) == (status, {403: "forbidden", 422: "invalid_value"}[status])


def signed(admin, key, change=("atlas", "grants", GRANT), **options):
    return key.proof(admin.consent.issue(), digest(*change), **options)


def said(admin, proof):
    return admin.consent.verify(*SAID, proof, passkey=True)


def not_said(admin, proof, **options):
    refused(admin, proof, change=SAID, passkey=True, **options)


# -- 등록부 ------------------------------------------------------------------------------------------------------------

def test_registered_device_is_listed_and_can_sign(admin, key):
    assert admin.consent.devices() == [{"id": key.id, "kind": "mac"}]
    assert admin.consent.problem() is None
    for change in (("atlas", "grants", GRANT), ("atlas", "connections", CONNECT), ("atlas", "disconnect", DISCONNECT),
                   BUTTON, SAID):
        assert admin.consent.verify(*change, signed(admin, key, change)) is True
    assert said(admin, signed(admin, key, SAID)) is True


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


@pytest.mark.parametrize("extra", [DeviceKey, PasskeyDevice, None])
def test_sixteen_devices_are_allowed_and_a_seventeenth_name_blocks_all(admin, key, phone, tmp_path, extra):
    for kind in [DeviceKey, PasskeyDevice] * 7:
        enroll(admin, kind(tmp_path))
    install(admin.folder / "notes.txt", b"notes")
    assert len(admin.consent.devices()) == 16 and admin.consent.problem() is None
    assert admin.consent.verify("atlas", "grants", GRANT, signed(admin, key))
    path = enroll(admin, extra(tmp_path)) if extra else install(admin.folder / ("0" * 64), b"broken")
    assert admin.consent.problem() == admin.consent.problem(passkey=True) == "too_many_devices"
    refused(admin, signed(admin, key))
    not_said(admin, signed(admin, phone, SAID))
    path.unlink()
    assert admin.consent.problem() is None
    assert admin.consent.verify("atlas", "grants", GRANT, signed(admin, key))
    assert said(admin, signed(admin, phone, SAID))


def test_registered_passkey_is_listed_with_its_credential_and_address(admin, phone):
    assert admin.consent.devices() == [
        {"id": phone.id, "kind": "passkey", "credential_id": phone.credential_id, "origin": ORIGIN}]


def test_only_a_mac_can_answer_the_button(admin, phone, tmp_path):
    assert admin.consent.problem() == "no_device" and admin.consent.problem(passkey=True) is None
    mac = enroll(admin, DeviceKey(tmp_path))
    assert admin.consent.problem() is None and admin.consent.problem(passkey=True) is None
    (admin.folder / phone.id).unlink()
    assert admin.consent.problem(passkey=True) is None
    mac.unlink()
    assert admin.consent.problem(passkey=True) == "no_device"


@pytest.mark.parametrize("options", [
    dict(origin="https://localhost"), dict(origin="https://1a-b.hejo.example.com:8443"),
    dict(origin="https://xn--9d0bm53a.example.com:65535"), dict(credential=b"\xff"), dict(credential=b"\xfb" * 1024),
])
def test_passkey_file_accepts_every_address_and_credential_of_the_contract(admin, tmp_path, options):
    made = PasskeyDevice(tmp_path, **options)
    enroll(admin, made)
    assert [(d["origin"], d["credential_id"]) for d in admin.consent.devices()] == [(made.origin, made.credential_id)]


@pytest.mark.parametrize("line", [
    "HEJO-passkey-v2 {key} {id} {origin}", "hejo-passkey-v1 {key} {id} {origin}", "{key} {id} {origin}",
    "HEJO-passkey-v1 {key}", "HEJO-passkey-v1 {key} {id}", "HEJO-passkey-v1 {key} {origin} {id}",
    "HEJO-passkey-v1 {key} {id} {origin} ", "HEJO-passkey-v1 {key} {id} {origin} mac",
    "HEJO-passkey-v1 {key} {id} {origin}\n", " HEJO-passkey-v1 {key} {id} {origin}",
    "HEJO-passkey-v1  {key} {id} {origin}", "HEJO-passkey-v1\t{key}\t{id}\t{origin}",
    "HEJO-passkey-v1 {other} {id} {origin}", "HEJO-passkey-v1 {key}= {id} {origin}", "HEJO-passkey-v1 key {id} {origin}",
])
def test_passkey_file_must_be_exactly_the_enrollment_line(admin, phone, tmp_path, line):
    path, other = admin.folder / phone.id, DeviceKey(tmp_path)
    path.unlink()
    install(path, line.format(key=encoded(phone.key), other=other.content, id=phone.credential_id, origin=ORIGIN).encode())
    assert admin.consent.devices() == [] and admin.consent.problem(passkey=True) == "no_device"
    not_said(admin, signed(admin, phone, SAID))


@pytest.mark.parametrize("credential", [
    "", "A", "QR", "Y3JlZA==", "+/+/", "Y3Jl.ZA", "Y3Jl=ZA", "가", base64url(bytes(1025)),
], ids=["empty", "length", "spare_bits", "padding", "standard_base64", "symbol", "inner_padding", "korean", "too_long"])
def test_passkey_file_needs_a_plain_credential_number(admin, phone, credential):
    path = admin.folder / phone.id
    path.unlink()
    install(path, f"HEJO-passkey-v1 {encoded(phone.key)} {credential} {ORIGIN}".encode())
    assert admin.consent.devices() == []


@pytest.mark.parametrize("origin", [
    "", "https://", "hejo.example.com", "http://hejo.example.com", "HTTPS://hejo.example.com", "https://Hejo.example.com",
    "https://hejo.example.com/", "https://hejo.example.com/app", "https://hejo.example.com?a", "https://hejo.example.com#a",
    "https://user@example.com", "https://hejo.example.com:", "https://hejo.example.com:0", "https://hejo.example.com:443",
    "https://hejo.example.com:08443", "https://hejo.example.com:65536", "https://hejo.example.com:abc",
    "https://127.0.0.1", "https://127.0.0.1:8443", "https://127.1", "https://2130706433", "https://0x7f.0x1",
    "https://[::1]", "https://hejo.example.com.", "https://hejo..example.com", "https://.example.com",
    "https://-hejo.example.com", "https://hejo-.example.com", "https://he_jo.example.com", "https://*.example.com",
    "https://헤조.example.com", f"https://{'a' * 64}.example.com", "https://hejo.example.com\n",
    "https://hejo.example.com,https://example.com",
])
def test_passkey_file_needs_a_named_https_address(admin, phone, origin):
    path = admin.folder / phone.id
    path.unlink()
    install(path, f"HEJO-passkey-v1 {encoded(phone.key)} {phone.credential_id} {origin}".encode())
    assert admin.consent.devices() == []


def test_loose_passkey_file_is_no_device(admin, phone):
    (admin.folder / phone.id).chmod(0o444)
    assert admin.consent.devices() == []
    not_said(admin, signed(admin, phone, SAID))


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


def test_issue_lists_a_passkey_like_the_contract(admin, key, phone):
    example = json.loads((EXAMPLES / "studio-consent-post-passkey.json").read_text())["response"]
    mac, passkey = example["devices"]
    issued = admin.consent.issue()
    assert issued.keys() == example.keys()
    assert sorted(issued["devices"], key=lambda device: device["kind"]) == [dict(mac, id=key.id), dict(passkey, id=phone.id)]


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

    def other(raw):
        return dict(signature=encoded(raw))

    for edit in (lambda p, raw: other(raw[:-1]), lambda p, raw: other(raw[:20]), lambda p, raw: other(raw + b"\0"),
                 lambda p, raw: other(raw[:-1] + bytes([raw[-1] ^ 1])), lambda p, raw: dict(signature=p["signature"][:-3]),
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


# -- 아이폰의 passkey ----------------------------------------------------------------------------------------------------

@pytest.mark.parametrize("sample", [s for s in SAMPLES if s["message_id"]], ids=lambda sample: sample["name"])
def test_passkey_signs_the_shared_sample(admin, phone, monkeypatch, sample):
    monkeypatch.setattr(device_consent.secrets, "token_hex", lambda size: sample["nonce"])
    admin.now = sample["expires"] - 60
    ticket = admin.consent.issue()
    assert (ticket["nonce"], ticket["expires"]) == (sample["nonce"], sample["expires"])
    challenge = base64url(sha(sample["text"].replace(sample["device"], "passkey")))
    proof = phone.proof(ticket, sample["digest"], challenge=challenge)
    change = dict(approval=sample["record"], message_id=sample["message_id"])
    assert admin.consent.verify(sample["profile"], "push", change, proof, passkey=True) is True


@pytest.mark.parametrize("options", [
    {}, dict(flags=0x05), dict(crossOrigin=...), dict(rest=b"\0\0\0\7"), dict(flags=0x9D, rest=bytes(4) + b"\xa0"),
    dict(other_keys_can_be_added_here="example"),
], ids=["synced", "one_device", "no_cross_origin", "counter", "extension", "new_key"])
def test_passkey_answer_is_accepted(admin, phone, options):
    assert said(admin, signed(admin, phone, SAID, **options)) is True


def test_passkey_uses_the_name_without_the_port(admin, tmp_path):
    made = PasskeyDevice(tmp_path, origin=ORIGIN + ":8443")
    enroll(admin, made)
    assert said(admin, signed(admin, made, SAID)) is True
    not_said(admin, signed(admin, made, SAID, rp="hejo.example.com:8443"))
    not_said(admin, signed(admin, made, SAID, origin=ORIGIN))


@pytest.mark.parametrize("passkey", [True, False])
@pytest.mark.parametrize("change", [
    BUTTON, ("atlas", "grants", GRANT), ("atlas", "connections", CONNECT), ("atlas", "disconnect", DISCONNECT),
], ids=["button", "grants", "connections", "disconnect"])
def test_passkey_signs_nothing_but_a_spoken_push(admin, phone, change, passkey):
    refused(admin, signed(admin, phone, change), change=change, passkey=passkey)


def test_passkey_needs_the_caller_to_allow_it(admin, phone):
    proof = signed(admin, phone, SAID)
    refused(admin, proof, change=SAID)
    not_said(admin, proof)


def test_passkey_changes_no_grant_or_connection(admin, key, phone, hermes_home):
    package = json.loads((EXAMPLES / "studio-packages-post-ok.json").read_text())["request"]["body"]
    store = Store(hermes_home / "hejo.db", SystemClock())
    try:
        studio = StudioService(store, verified=lambda *_: package, consent=admin.consent.verify)
        studio.register(package)
        for operation, body, change in (("grants", GRANT, studio.change_grant),
                                        ("connections", CONNECT, studio.change_connection),
                                        ("disconnect", DISCONNECT, partial(studio.change_connection, revoke=True))):
            before = studio.grants("atlas"), studio.connections("atlas")
            with pytest.raises(ApiError) as error:
                change("atlas", dict(body, consent=signed(admin, phone, ("atlas", operation, body))))
            assert error.value.status == 403
            assert (studio.grants("atlas"), studio.connections("atlas")) == before
            change("atlas", dict(body, consent=signed(admin, key, ("atlas", operation, body))))
            assert (studio.grants("atlas"), studio.connections("atlas")) != before
    finally:
        store.close()


@pytest.mark.parametrize("wrong", [
    dict(origin="https://other.example.com"), dict(origin="https://example.com"),
    dict(origin="https://app.hejo.example.com"), dict(origin="https://hejo.example.com:8443"),
    dict(origin="https://hejo.example.com/"), dict(origin="http://hejo.example.com"),
    dict(origin="https://HEJO.example.com"), dict(origin=[ORIGIN]), dict(origin=None), dict(origin=...),
    dict(rp="other.example.com"), dict(rp="example.com"), dict(rp="app.hejo.example.com"), dict(rp=ORIGIN),
    dict(flags=0x19), dict(flags=0x1C), dict(flags=0x18), dict(flags=0), dict(rest=bytes(3)), dict(rest=b""),
    dict(type="webauthn.create"), dict(type="payment.get"), dict(type=None), dict(type=...),
    dict(challenge=base64url(bytes(32))), dict(challenge=""), dict(challenge=None), dict(challenge=...),
    dict(crossOrigin=True),
], ids=repr)
def test_wrong_passkey_answer_is_refused(admin, phone, wrong):
    not_said(admin, signed(admin, phone, SAID, **wrong))
    assert said(admin, signed(admin, phone, SAID))


def test_passkey_challenge_is_the_text_in_plain_base64url(admin, phone):
    for spell in (lambda raw: base64.urlsafe_b64encode(raw).decode(), lambda raw: raw.hex(), encoded):
        ticket = admin.consent.issue()
        text = f"HEJO-Studio-consent-v1\npasskey\n{digest(*SAID)}\n{ticket['nonce']}\n{ticket['expires']}"
        not_said(admin, phone.proof(ticket, digest(*SAID), challenge=spell(sha(text))))


def test_passkey_answer_is_bound_to_the_shown_record_message_and_number(admin, phone):
    profile, operation, body = SAID
    for other in (dict(body, message_id="msg_example_2"), dict(body, message_id=None),
                  *(dict(body, approval=dict(RECORD, **change)) for change in (
                      dict(commit="4" * 40), dict(approval_id="apr_other"), dict(branch="release"), dict(title="other")))):
        not_said(admin, signed(admin, phone, (profile, operation, other)))
    first, second = admin.consent.issue(), admin.consent.issue()
    not_said(admin, dict(phone.proof(first, digest(*SAID)), nonce=second["nonce"]))
    not_said(admin, phone.proof(dict(first, expires=first["expires"] + 1), digest(*SAID)))


@pytest.mark.parametrize("edit", [
    lambda good: b" ", lambda good: b"{", lambda good: b"null", lambda good: b"[]", lambda good: b'"webauthn.get"',
    lambda good: b"[" + good + b"]", lambda good: good + b"x", lambda good: good[:-1],
    lambda good: good[:-1] + b',"type":"webauthn.get"}', lambda good: b'{"origin":"https://other.example.com",' + good[1:],
    lambda good: good[:-1] + b',"more":{"a":1,"a":2}}', lambda good: good[:-1] + b',"more":"\xff"}',
    lambda good: b"\xef\xbb\xbf" + good, lambda good: good.decode().encode("utf-16"),
    lambda good: b"[" * 3000, lambda good: b'{"type":' * 370, lambda good: b"9" * 3000, lambda good: b"-1e999999",
    lambda good: b"NaN",
], ids=["blank", "cut", "null", "list", "string", "wrapped", "tail", "unclosed", "same_key", "two_origins", "inner_same_key",
        "not_utf8", "bom", "utf16", "deep_list", "deep_object", "big_number", "infinite", "nan"])
def test_unreadable_passkey_answer_is_refused(admin, phone, edit):
    not_said(admin, signed(admin, phone, SAID, edit=edit))


def test_changed_passkey_answer_is_refused(admin, phone, tmp_path):
    def changed(field, edit):
        proof = signed(admin, phone, SAID)
        return dict(proof, **{field: encoded(edit(base64.b64decode(proof[field])))})

    for field, edit in (("signature", lambda raw: raw[:-1] + bytes([raw[-1] ^ 1])), ("signature", lambda raw: raw[:-1]),
                        ("authenticator_data", lambda raw: raw[:-1] + b"\1"),
                        ("authenticator_data", lambda raw: raw + b"\0"), ("authenticator_data", lambda raw: raw[:32]),
                        ("client_data", lambda raw: raw[:-1] + b" }")):
        not_said(admin, changed(field, edit))
    for field in ("signature", "authenticator_data", "client_data"):
        not_said(admin, dict(signed(admin, phone, SAID), **{field: "AAAAA"}))
    stranger = PasskeyDevice(tmp_path)
    not_said(admin, signed(admin, stranger, SAID))
    not_said(admin, dict(signed(admin, stranger, SAID), device=phone.id))
    enroll(admin, stranger)
    not_said(admin, dict(signed(admin, phone, SAID), device=stranger.id))


def test_mac_and_passkey_signatures_are_not_interchangeable(admin, key, phone, tmp_path):
    ticket, mac = admin.consent.issue, PasskeyDevice(tmp_path)
    install(admin.folder / mac.id, encoded(mac.key).encode())
    # 아이폰: 맥의 네 키, 맥의 서명 글을 쓴 응답
    not_said(admin, DeviceKey.proof(phone, ticket(), digest(*SAID)))
    not_said(admin, dict(DeviceKey.proof(phone, ticket(), digest(*SAID), device="passkey"), device=phone.id))
    not_said(admin, signed(admin, phone, SAID, named=phone.id))
    # 맥: 아이폰의 여섯 키, 아이폰의 서명 글을 쓴 서명
    not_said(admin, dict(signed(admin, phone, SAID), device=key.id))
    not_said(admin, signed(admin, mac, SAID))
    not_said(admin, dict(signed(admin, mac, SAID), device=phone.id))
    answer = signed(admin, phone, SAID)
    not_said(admin, signed(admin, key, SAID) | {name: answer[name] for name in ("authenticator_data", "client_data")})
    not_said(admin, dict(signed(admin, key, SAID, device="passkey"), device=key.id))
    not_said(admin, signed(admin, key, SAID, device="passkey"), status=422)


def test_passkey_number_works_once_and_expires(admin, phone):
    proof = signed(admin, phone, SAID)
    assert said(admin, proof) is True
    not_said(admin, proof)
    late = signed(admin, phone, SAID)
    admin.now = late["expires"]
    not_said(admin, late)
    restarted = signed(admin, phone, SAID)
    admin.consent = DeviceConsent(clock=lambda: admin.now)
    not_said(admin, restarted)


def test_revoked_passkey_is_refused_at_once(admin, phone):
    proof = signed(admin, phone, SAID)
    (admin.folder / phone.id).unlink()
    not_said(admin, proof)
    enroll(admin, phone)
    not_said(admin, proof)
    assert said(admin, signed(admin, phone, SAID))


def test_malformed_passkey_proof_is_invalid(admin, phone):
    good = signed(admin, phone, SAID)
    for field in ("authenticator_data", "client_data"):
        without = {name: value for name, value in good.items() if name != field}
        for bad in (without, *(dict(good, **{field: value}) for value in (
                None, 1, "", "=", "_-_-", good[field] + "\n", "A" * 4100))):
            not_said(admin, bad, status=422)
    not_said(admin, dict(good, user_handle="AAAA"), status=422)
    assert said(admin, good) is True
