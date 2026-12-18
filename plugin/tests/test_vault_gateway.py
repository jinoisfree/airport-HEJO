"""공개 Vault 메서드 제한·프로필 분리·진단 정보 차단을 대역으로 확인한다."""
from unittest.mock import Mock

import pytest

from hejo_app import vault_gateway as gateway
from hejo_app.errors import ApiError
from hejo_app.runner import HermesUnavailable, HermesUnsupported


LOCAL = "vault_123456abcdef"
ITEM = dict(id=LOCAL, backend="local", kind="login", label="sample")


@pytest.mark.parametrize("value", [None, True, -1, 1.5, "1", 2**63])
def test_invalid_revision(value):
    pool = Mock()
    pool.call.return_value = {"items": [dict(ITEM, revision=value)]}
    with pytest.raises(ApiError, match="hermes_error"):
        gateway.execute(pool, "alpha", "list", {}, revisions=True)
    for params in (dict(id=LOCAL, label="edited", expected_revision=value),
                   dict(id=LOCAL, label="edited"), dict(id=LOCAL, expected_revision=1)):
        with pytest.raises(ApiError, match="invalid_request"):
            gateway.execute(pool, "alpha", "update", params, revisions=True)
    pool.call.assert_called_once()


def test_revision_only_for_local_and_supported_version():
    pool = Mock()
    external = dict(ITEM, backend="bitwarden", id="bw:item")
    pool.call.return_value = {"items": [dict(ITEM, revision=0), dict(external, revision=2)]}
    assert gateway.execute(pool, "alpha", "list", {}, revisions=True)["items"] == [
        dict(ITEM, revision=0, origin=""), dict(external, origin="")]
    with pytest.raises(ApiError, match="hermes_error"):
        gateway.execute(pool, "alpha", "list", {})
    with pytest.raises(ApiError, match="invalid_request"):
        gateway.execute(pool, "alpha", "update", dict(id=LOCAL, expected_revision=0, label="x"))


def test_profile_isolation():
    labels = {"alpha": "first", "beta": "second"}

    def call(profile, method, params, timeout):
        assert timeout == 45
        if method == "vault.update":
            labels[profile] = params["label"]
            return {"id": params["id"]}
        assert method == "vault.list" and params == {}
        return {"items": [dict(ITEM, label=labels[profile])]}

    pool = Mock(call=call)
    assert gateway.execute(pool, "beta", "update", dict(id=LOCAL, label="changed")) == {"id": LOCAL}
    for profile, expected in (("alpha", "first"), ("beta", "changed")):
        assert gateway.execute(pool, profile, "list", {}) == {"items": [dict(ITEM, label=expected, origin="")]}


def test_mixed_backends():
    pool = Mock()
    visible = [ITEM, dict(ITEM, id="op:shared", backend="onepassword"),
               dict(ITEM, id="bw:shared", backend="bitwarden")]
    pool.call.return_value = {"items": [
        *(dict(row, identifier="private", secret="hidden", origin=None) for row in visible),
        dict(ITEM, backend="browser:sample"), dict(ITEM, backend="plugin"),
        dict(ITEM, backend="bitwarden", id="op:shared"), dict(ITEM, id="bw:shared"),
    ]}
    assert gateway.execute(pool, "alpha", "list", {}) == {"items": [dict(row, origin="") for row in visible]}
    pool.call.assert_called_once_with("alpha", "vault.list", {}, timeout=45)


def test_preview_rejected():
    pool = Mock()
    for action in ("preview.fill", "vault.preview.fill", "preview.act", "evaluate"):
        with pytest.raises(ApiError) as exc:
            gateway.execute(pool, "alpha", action, {})
        assert exc.value.code == "invalid_request"
    pool.call.assert_not_called()


@pytest.mark.parametrize("action,params", [
    ("remove", {"id": "op:shared"}), ("update", dict(id="bw:shared", label="changed")),
    ("remove", {"id": "browser:sample"}), ("remove", {"id": LOCAL + "\n"}),
    ("update", dict(id=LOCAL)), ("update", dict(id=LOCAL, secret={"password": ""})),
    ("update", dict(id=LOCAL, secret={"password": "sample", "cvc": "000"})),
    ("add", dict(kind="login", label="sample", secret={"card_number": "0000"})),
    ("add", dict(kind="payment", label="sample", secret={"card_number": 123})),
    ("add", dict(kind="address", label="sample", secret={"unknown": "sample"})),
    ("source.set", dict(name="onepassword", enabled=1)), ("unlock", dict(name="local", password="sample")),
    ("lock", dict(name="bitwarden", profile="beta")), ("list", {"backend": "local"}),
    ("sources", {"ticket": "sample"}),
])
def test_invalid_before_send(action, params):
    pool = Mock()
    with pytest.raises(ApiError) as exc:
        gateway.execute(pool, "alpha", action, params)
    assert exc.value.status == 400
    pool.call.assert_not_called()


@pytest.mark.parametrize("kind,secret", [
    ("login", dict(identifier_type="email", identifier="user@example.com", password="sample")),
    ("payment", dict(card_number="0000000000000000", exp_month="01", exp_year="2099", cvc="000")),
    ("address", dict(address_line1="sample", city="sample", postal_code="00000", country="KR")),
])
def test_add(kind, secret):
    pool = Mock()
    pool.call.return_value = {"id": LOCAL, "secret": secret}
    params = dict(kind=kind, label="sample", origin="https://example.com", secret=secret)
    assert gateway.execute(pool, "alpha", "add", params) == {"id": LOCAL}
    pool.call.assert_called_once_with("alpha", "vault.add", params, timeout=45)


@pytest.mark.parametrize("action,params,expected", [
    ("remove", dict(id=LOCAL), dict(removed=False)),
    ("update", dict(id=LOCAL, secret=dict(password="sample")), dict(id=LOCAL)),
    ("source.set", dict(name="bitwarden", enabled=False), dict(name="bitwarden", enabled=False)),
    ("unlock", dict(name="onepassword", password="sample"), dict(name="onepassword", unlocked=True)),
    ("lock", dict(name="bitwarden"), dict(locked=True)),
])
def test_operation(action, params, expected):
    pool = Mock()
    pool.call.return_value = dict(expected, secret="hidden")
    assert gateway.execute(pool, "alpha", action, params) == expected
    pool.call.assert_called_once_with("alpha", "vault." + action, params, timeout=45)


def test_sources():
    pool = Mock()
    rows = [dict(name=name, installed=True, enabled=False, unlocked=False)
            for name in ("local", "onepassword", "bitwarden")]
    pool.call.return_value = {"sources": [dict(row, token="hidden") for row in rows] + [{"name": "plugin"}]}
    assert gateway.execute(pool, "alpha", "sources", {}) == {"sources": rows}
    pool.call.assert_called_once_with("alpha", "vault.sources", {}, timeout=45)


@pytest.mark.parametrize("name", ["onepassword", "bitwarden"])
def test_unlock_preserves_password_and_never_returns_it(name):
    pool = Mock()
    params = {"name": name, "password": " sample "}
    pool.call.return_value = dict(params, unlocked=True, profile="alpha")
    assert gateway.execute(pool, "alpha", "unlock", params) == {"name": name, "unlocked": True}
    pool.call.assert_called_once_with("alpha", "vault.unlock", {"name": name, "password": " sample "}, timeout=45)


@pytest.mark.parametrize("action,params,result", [
    ("lock", dict(name="onepassword"), dict(name="bitwarden", locked=True)),
    ("unlock", dict(name="bitwarden", password="sample"), dict(profile="beta", name="bitwarden", unlocked=True)),
    ("sources", {}, dict(profile="beta", sources=[])),
])
def test_mismatched_manager_or_employee_rejected_without_retry(action, params, result):
    pool = Mock()
    pool.call.return_value = dict(result, token="hidden")
    with pytest.raises(ApiError) as exc:
        gateway.execute(pool, "alpha", action, params)
    assert exc.value.status == 502
    assert "hidden" not in str(exc.value.body())
    pool.call.assert_called_once()


def test_conflicting_manager_states_are_not_reported_as_locked():
    pool = Mock()
    row = dict(name="bitwarden", installed=True, enabled=True, unlocked=False)
    pool.call.return_value = {"sources": [row, dict(row, unlocked=True)]}
    with pytest.raises(ApiError, match="hermes_error"):
        gateway.execute(pool, "alpha", "sources", {})
    pool.call.assert_called_once()


def test_late_list(monkeypatch):
    pool = Mock()
    pool.call.return_value = {"items": [ITEM]}
    monkeypatch.setattr(gateway, "time", Mock(monotonic=Mock(side_effect=[10, 55])))
    with pytest.raises(ApiError) as exc:
        gateway.execute(pool, "alpha", "list", {})
    assert exc.value.status == 502
    pool.call.assert_called_once_with("alpha", "vault.list", {}, timeout=45)


@pytest.mark.parametrize("failure,status", [
    (HermesUnavailable("hidden"), 503), (HermesUnsupported("hidden"), 502),
    (TimeoutError("hidden"), 502), (RuntimeError("hidden"), 502),
    (dict(name="onepassword", unlocked=True), 502), (dict(name="bitwarden", unlocked="hidden"), 502),
])
def test_failure_is_sanitized(failure, status):
    pool = Mock()
    pool.call.side_effect = [failure]
    with pytest.raises(ApiError) as exc:
        gateway.execute(pool, "alpha", "unlock", dict(name="bitwarden", password="hidden"))
    assert exc.value.status == status
    assert "hidden" not in str(exc.value.body())
    assert exc.value.__context__ is None
    pool.call.assert_called_once()
