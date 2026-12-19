"""05A synthetic metadata only. No real CLI calls, item contents or persistent state."""
import json
import re
from types import SimpleNamespace

from check_manager import classify


def _assignment(data):
    if type(data) is not dict:
        return None
    expected = data.copy()
    manager = expected.get("manager")
    fields = {"profile", "manager", "user", "item", "revision"}
    if manager == "onepassword":
        fields.update({"account", "vault"})
    elif manager == "bitwarden":
        fields.update({"server", "organization", "collection"})
        # Only synthetic HTTPS origins are admitted in this fixture.
        if expected.get("server") not in ("https://example.com", "https://localhost"):
            return None
    else:
        return None
    if fields != expected.keys() or type(expected["revision"]) is not int or expected["revision"] < 1:
        return None
    for key in fields - {"revision", "server"}:
        if type(expected[key]) is not str or not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9_-]{0,63}", expected[key]):
            return None
    return expected


def _matches(expected, response, *, fetched=False):
    fields = {"profile", "manager", "item", "revision", "identity", "scope", "unlocked", "canRead"}
    if fetched:
        fields.add("ref")
    if type(response) is not dict or response.keys() != fields:
        return False
    if response["canRead"] is not True or response["unlocked"] is not True:
        return False
    if type(response["revision"]) is not int or any(
        response[key] != expected[key] for key in ("profile", "manager", "item", "revision")
    ):
        return False
    if fetched and response["ref"] != expected["item"]:
        return False

    # Reuse the diagnostic's user check, then independently verify the missing dimensions.
    identity = response["identity"]
    result = SimpleNamespace(returncode=0, stdout=json.dumps(identity, allow_nan=False).encode())
    if classify(expected["manager"], result, expected["user"]) != "owner_match":
        return False
    if expected["manager"] == "onepassword":
        return (identity["account_uuid"] == expected["account"]
                and response["scope"] == {"vault": expected["vault"]})
    return (identity.get("serverUrl") == expected["server"] and identity["status"] == "unlocked"
            and response["scope"] == {"organization": expected["organization"],
                                      "collections": [expected["collection"]]})


def select_item(expected, inspect):
    """Capture the assignment independently of any subsequent provider changes."""
    bound = _assignment(expected)

    def confirmed(source, *, fetched=False):
        try:
            return (_assignment(expected) == bound and _matches(bound, source(), fetched=fetched)
                    and _assignment(expected) == bound)
        except (OSError, ValueError, TypeError, RecursionError):
            return False

    if not bound or not confirmed(inspect):
        return None

    used = False

    def resolve(fetch):
        nonlocal used
        if used:
            return None
        used = True
        if not confirmed(inspect) or not confirmed(fetch, fetched=True) or not confirmed(inspect):
            return None
        return bound["item"]

    return resolve


def read_item(expected, inspect, fetch):
    resolve = select_item(expected, inspect)
    return resolve(fetch) if resolve else None
