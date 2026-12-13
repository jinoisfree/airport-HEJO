"""임시 관리자 경로에서 소유권만 대역으로 제공한다."""
import hashlib
import json
import os
import stat
from types import SimpleNamespace

import pytest

from hejo_app.errors import ApiError
from hejo_app.studio import trust
from hejo_app.studio.evidence import load_manifest


def encode(value):
    return json.dumps(value, sort_keys=True, ensure_ascii=False, separators=(",", ":")).encode()


@pytest.fixture
def admin(hermes_home, monkeypatch):
    root = hermes_home.resolve() / "manager"
    packages = root / str(os.geteuid()) / "Packages"
    packages.mkdir(parents=True)
    monkeypatch.setattr(trust, "_ROOT", root)
    ancestors = {(d.stat().st_dev, d.stat().st_ino) for d in root.parents}
    original = os.fstat
    state = SimpleNamespace(packages=packages, uid=0, gid=os.getegid())

    def fstat(fd):
        info = original(fd)
        if (info.st_dev, info.st_ino) in ancestors:
            return SimpleNamespace(st_uid=0, st_mode=0o755)
        fields = {key: getattr(info, key) for key in dir(info) if key.startswith("st_")}
        fields.update(st_uid=state.uid if stat.S_ISREG(info.st_mode) else 0,
                      st_gid=state.gid)
        return SimpleNamespace(**fields)

    monkeypatch.setattr(os, "fstat", fstat)
    return state


def sample(admin, kind="tool"):
    key = dict(kind=kind, name="atlas", version="1.2.0")
    path = admin.packages / (hashlib.sha256(encode(key)).hexdigest() + ".json")
    manifest = dict(**key, description="검증", features=[], dependencies=[], service="", scopes=[],
                    sha256="a" * 64, commit="b" * 40)
    record = dict(manifest=manifest, repository=f"HEJO-{kind}s-private", approved=True, private=True,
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
    for change in (dict(approved=1), dict(private=False), dict(repository="HEJO-skills-private"),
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
