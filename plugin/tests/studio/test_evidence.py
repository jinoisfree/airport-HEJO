"""임시 관리자 경로에서 소유권만 대역으로 제공한다."""
import hashlib
import json
import os
import stat
from types import SimpleNamespace

import pytest

from hejo_app.errors import ApiError
from hejo_app.studio import device_check
from hejo_app.studio.evidence import Target, load_manifest, load_targets, validate_record

# 가상 명칭만 쓴다. 실제 저장소 식별자는 소유자 관리 정책 파일에만 있다.
POLICY = dict(
    tool=dict(repository="example-tools", visibility="private", checkout="/tmp/example/tools"),
    skill=dict(repository="example-skills", visibility="private", branch="main",
               paths=["skills/demo", "docs"], checkout="/tmp/example/skills"),
    public=dict(repository="example-public", visibility="public", checkout="/tmp/example/public"),
)


def encode(value):
    return json.dumps(value, sort_keys=True, ensure_ascii=False, separators=(",", ":")).encode()


@pytest.fixture
def admin(hermes_home, monkeypatch):
    root = hermes_home.resolve() / "manager"
    packages = root / str(os.geteuid()) / "Packages"
    packages.mkdir(parents=True)
    targets = root / str(os.geteuid()) / "Targets"
    targets.mkdir()
    monkeypatch.setattr(device_check, "ROOT", root)
    ancestors = {(d.stat().st_dev, d.stat().st_ino) for d in root.parents}
    original = os.fstat
    state = SimpleNamespace(packages=packages, targets=targets, policy=targets / "targets.json",
                            uid=0, gid=os.getegid(), policy_uid=0)

    def fstat(fd):
        info = original(fd)
        if (info.st_dev, info.st_ino) in ancestors:
            return SimpleNamespace(st_uid=0, st_mode=0o755)
        fields = {key: getattr(info, key) for key in dir(info) if key.startswith("st_")}
        uid = 0
        if stat.S_ISREG(info.st_mode):
            policy = state.policy.lstat() if state.policy.is_file() else None
            same = policy and (policy.st_dev, policy.st_ino) == (info.st_dev, info.st_ino)
            uid = state.policy_uid if same else state.uid
        fields.update(st_uid=uid, st_gid=state.gid)
        return SimpleNamespace(**fields)

    monkeypatch.setattr(os, "fstat", fstat)
    install(state.policy, encode(POLICY))
    return state


def sample(admin, kind="tool"):
    key = dict(kind=kind, name="atlas", version="1.2.0")
    path = admin.packages / (hashlib.sha256(encode(key)).hexdigest() + ".json")
    manifest = dict(**key, description="검증", features=[], dependencies=[], service="", scopes=[],
                    sha256="a" * 64, commit="b" * 40)
    record = dict(manifest=manifest, repository=POLICY[kind]["repository"], approved=True, private=True,
                  checks=dict(privacy=True, history=True, tests=True, review=True),
                  commit="b" * 40, sha256="a" * 64)
    return key, path, record


def install(path, data):
    path.unlink(missing_ok=True)
    path.write_bytes(data)
    path.chmod(0o440)


def denied(key, status=403):
    with pytest.raises(ApiError) as error:
        load_manifest(**key)
    assert error.value.status == status
    assert error.value.details == {} and "atlas" not in str(error.value)
    assert error.value.__context__ is None


@pytest.mark.parametrize("kind", ["tool", "skill"])
def test_missing_and_revoked(admin, kind):
    key, path, record = sample(admin, kind)
    denied(key, 503)
    install(path, encode(record))
    assert load_manifest(**key) == record["manifest"]
    path.unlink()
    denied(key, 503)


def test_exact_evidence(admin):
    key, path, record = sample(admin)
    for field in record:
        install(path, encode({k: v for k, v in record.items() if k != field}))
        denied(key)
    for field in record["checks"]:
        install(path, encode(dict(record, checks={**record["checks"], field: False})))
        denied(key)
    for change in (dict(approved=1), dict(private=False), dict(repository="example-skills"),
                   dict(repository="example-public"),
                   dict(commit="c" * 40), dict(sha256="d" * 64), dict(extra=True)):
        install(path, encode({**record, **change}))
        denied(key)
    for change in (dict(name="other"), dict(kind="skill"), dict(version="1.2.1"),
                   dict(features=[1]), dict(extra=True), dict(scopes=["calendar"])):
        install(path, encode(dict(record, manifest={**record["manifest"], **change})))
        denied(key)
    data = encode(record)
    for invalid in (b"", b"atlas", data + b"\n", b'{"approved":false,' + data[1:], b"[" * 4096):
        install(path, invalid)
        denied(key)


def test_file_and_ancestor_permissions(admin):
    key, path, record = sample(admin)
    install(path, encode(record))
    admin.uid = 1
    denied(key)
    admin.uid = 0
    admin.gid += 1
    denied(key)
    admin.gid -= 1
    path.chmod(0o444)
    denied(key)
    path.chmod(0o440)
    path.parent.parent.chmod(0o775)
    denied(key)
    path.parent.parent.chmod(0o755)
    alias = path.with_name("alias")
    alias.hardlink_to(path)
    denied(key)
    path.unlink()
    path.symlink_to(alias)
    denied(key)
    path.unlink()
    alias.rename(path)
    moved = path.parent.rename(path.parent.with_name("moved"))
    path.parent.symlink_to(moved, target_is_directory=True)
    denied(key)


def test_policy_targets(admin):
    targets = load_targets()
    assert set(targets) == {"tool", "skill", "public"}
    assert targets["tool"] == Target("tool", "example-tools", "private", "main", (), "/tmp/example/tools")
    assert targets["skill"].paths == ("skills/demo", "docs")
    assert targets["public"].visibility == "public"
    assert load_targets(admin.targets.parent) == targets
    assert load_targets(admin.targets) == {}


@pytest.mark.parametrize("kind", ["tool", "skill"])
def test_missing_policy_blocks(admin, kind):
    key, path, record = sample(admin, kind)
    install(path, encode(record))
    assert load_manifest(**key) == record["manifest"]
    admin.policy.unlink()
    assert load_targets() == {}
    denied(key)


def test_policy_permissions(admin):
    key, path, record = sample(admin)
    install(path, encode(record))
    policy = admin.policy
    admin.policy_uid = 1
    assert load_targets() == {}
    denied(key)
    admin.policy_uid = 0
    admin.gid += 1
    assert load_targets() == {}
    admin.gid -= 1
    for mode in (0o444, 0o460, 0o442, 0o640):
        policy.chmod(mode)
        assert load_targets() == {}
        denied(key)
    policy.chmod(0o440)
    admin.targets.chmod(0o775)
    assert load_targets() == {}
    admin.targets.chmod(0o755)
    assert load_targets()
    alias = policy.with_name("alias")
    alias.hardlink_to(policy)
    assert load_targets() == {}
    policy.unlink()
    policy.symlink_to(alias)
    assert load_targets() == {}
    denied(key)
    policy.unlink()
    alias.rename(policy)
    moved = admin.targets.rename(admin.targets.with_name("moved"))
    admin.targets.symlink_to(moved, target_is_directory=True)
    assert load_targets() == {}
    denied(key)


def _entry(key, **change):
    return {**POLICY, key: {**POLICY[key], **change}}


@pytest.mark.parametrize("policy", [
    _entry("tool", visibility="public"),
    _entry("skill", visibility="public"),
    _entry("public", visibility="private"),
    _entry("public", visibility=None),
    {**POLICY, "other": dict(repository="example-other", visibility="private", checkout="/tmp/x")},
    _entry("public", repository="example-tools"),
    _entry("tool", repository=""),
    _entry("tool", repository="owner/example-tools"),
    _entry("tool", repository=".."),
    _entry("tool", repository="x" * 101),
    _entry("tool", branch="../main"),
    _entry("tool", branch="main.lock"),
    _entry("tool", branch="-main"),
    _entry("tool", branch="a//b"),
    _entry("tool", paths=["../escape"]),
    _entry("tool", paths=["/abs"]),
    _entry("tool", paths=["a/./b"]),
    _entry("tool", paths=["a/"]),
    _entry("tool", paths="docs"),
    _entry("tool", checkout="relative/path"),
    _entry("tool", checkout="/tmp/../etc"),
    _entry("tool", extra=True),
    {k: v for k, v in POLICY["tool"].items() if k != "checkout"},
    {},
    [],
])
def test_invalid_policy_rejected_entirely(admin, policy):
    key, path, record = sample(admin)
    install(path, encode(record))
    install(admin.policy, encode(policy))
    assert load_targets() == {}
    denied(key)


def test_duplicate_policy_keys_rejected(admin):
    data = encode(POLICY)
    install(admin.policy, b'{"tool":' + encode(POLICY["tool"]) + b"," + data[1:])
    assert load_targets() == {}


def test_partial_policy_blocks_only_missing_target(admin):
    install(admin.policy, encode(dict(tool=POLICY["tool"])))
    key, path, record = sample(admin, "tool")
    install(path, encode(record))
    assert load_manifest(**key) == record["manifest"]
    key, path, record = sample(admin, "skill")
    install(path, encode(record))
    denied(key)


def test_private_record_never_validates_as_public(admin):
    key, path, record = sample(admin, "tool")
    data = encode(record)
    assert validate_record(data, ("tool", "atlas", "1.2.0")) == record["manifest"]
    with pytest.raises(ApiError):
        validate_record(data, ("public", "atlas", "1.2.0"))
    public = dict(record, repository=POLICY["public"]["repository"])
    with pytest.raises(ApiError) as error:
        validate_record(encode(public), ("tool", "atlas", "1.2.0"))
    assert error.value.status == 403
    public_manifest = dict(record["manifest"], kind="public")
    with pytest.raises(ApiError):
        validate_record(encode(dict(public, manifest=public_manifest)), ("public", "atlas", "1.2.0"))
