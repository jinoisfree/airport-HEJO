"""임시 파일에서 소유자와 프로세스 신원만 대역으로 제공한다."""
import os
from types import SimpleNamespace
from unittest.mock import Mock, call

import pytest

from hejo_app.studio import trust

_APP = b"a" * 32
_PYTHON = b"p" * 32
_REQUEST = ("atlas", "disconnect", {"service": "calendar", "revision": 2})


def record(expiry=1300):
    return (b"HEJOTR01" + expiry.to_bytes(8, "big") + b"s" * 32 + _APP + b"h" * 20
            + _PYTHON + b"c" * 20 + b"l" * 20)


def install(path, data):
    path.unlink(missing_ok=True)
    path.write_bytes(data)
    path.chmod(0o440)


@pytest.fixture
def admin(monkeypatch, hermes_home):
    root = hermes_home.resolve() / "manager"
    path = root / str(os.geteuid()) / "trust.v1"
    path.parent.mkdir(parents=True)
    install(path, record())
    monkeypatch.setattr(trust, "_ROOT", root)
    monkeypatch.setattr(trust, "_self_token", lambda: _PYTHON)
    monkeypatch.setattr(trust, "time", lambda: 1000)
    matches = Mock(return_value=True)
    monkeypatch.setattr(trust.identity, "_matches", matches)
    consume = Mock(return_value=True)
    monkeypatch.setattr(trust.StudioBridge, "consent", lambda self, *args: consume(self, *args))

    # 임시 폴더 위쪽(공유 임시 폴더 포함)의 권한만 관리 경로처럼 모사한다.
    ancestors = {(d.stat().st_dev, d.stat().st_ino) for d in root.parents}
    original = os.fstat
    state = SimpleNamespace(path=path, matches=matches, consume=consume, uid=0, gid=os.getegid())

    def fstat(fd):
        info = original(fd)
        if (info.st_dev, info.st_ino) in ancestors:
            return SimpleNamespace(st_uid=0, st_mode=0o755, st_dev=info.st_dev, st_ino=info.st_ino)
        fields = {key: getattr(info, key) for key in dir(info) if key.startswith("st_")}
        fields.update(st_uid=state.uid, st_gid=state.gid)
        return SimpleNamespace(**fields)

    monkeypatch.setattr(trust.os, "fstat", fstat)
    return state


def test_consent_only(admin):
    consent = trust.load_consent()
    assert consent(*_REQUEST)
    assert admin.matches.call_args_list == [
        call(_PYTHON, "63" * 20), call(_APP, "68" * 20, leaf_hash="6c" * 20)
    ] * 3
    bridge, *args = admin.consume.call_args.args
    assert tuple(args) == _REQUEST
    assert bridge.directory == admin.path.parent / "session"
    assert not bridge.helper_peer(1) and bridge.gateway_peer(1) is None
    assert bridge._consent_peer is not None


def test_invalid_records(admin):
    data = record()
    for invalid in (record(1000), record(1301), data[:-1], data + b"x", b"X" + data[1:]):
        install(admin.path, invalid)
        assert trust.load_consent() is None
    for start, end in ((16, 48), (48, 80), (80, 100), (100, 132), (132, 152), (152, 172)):
        install(admin.path, data[:start] + bytes(end - start) + data[end:])
        assert trust.load_consent() is None
    admin.matches.assert_not_called()


def test_permissions_and_links(admin):
    path = admin.path
    admin.uid = 1
    assert trust.load_consent() is None
    admin.uid = 0
    admin.gid += 1
    assert trust.load_consent() is None
    admin.gid -= 1
    path.parent.chmod(0o775)
    assert trust.load_consent() is None
    path.parent.chmod(0o755)
    path.chmod(0o444)
    assert trust.load_consent() is None
    path.chmod(0o440)
    alias = path.with_name("alias")
    alias.hardlink_to(path)
    assert trust.load_consent() is None
    path.unlink()
    assert trust.load_consent() is None
    path.symlink_to(alias)
    assert trust.load_consent() is None
    path.unlink()
    alias.rename(path)
    moved = path.parent.rename(path.parent.with_name("moved"))
    path.parent.symlink_to(moved, target_is_directory=True)
    assert trust.load_consent() is None
    admin.matches.assert_not_called()


def test_wrong_process(admin, monkeypatch):
    admin.matches.side_effect = [False, True, False]
    assert trust.load_consent() is None
    assert trust.load_consent() is None
    monkeypatch.setattr(trust, "_self_token", lambda: b"x" * 32)
    assert trust.load_consent() is None


def test_revoked_before_consumption(admin, monkeypatch):
    consent = trust.load_consent()
    monkeypatch.setattr(trust, "time", lambda: 1300)
    assert not consent(*_REQUEST)
    monkeypatch.setattr(trust, "time", lambda: 1000)
    assert not consent(*_REQUEST)
    admin.consume.assert_not_called()


def test_replaced_while_consuming(admin):
    consent = trust.load_consent()

    def replace(*args):
        other = admin.path.with_name("other")
        install(other, record())
        other.replace(admin.path)
        return True

    admin.consume.side_effect = replace
    assert not consent(*_REQUEST)
    assert not consent(*_REQUEST)
    admin.consume.assert_called_once()
