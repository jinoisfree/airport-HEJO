"""05A synthetic metadata only. No real CLI calls, item contents or persistent state."""
import json
import re
from threading import Lock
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


def _catalog(profile, origin, candidates):
    # Local synthetic metadata only. Never probe providers to resolve ambiguity.
    if type(profile) is not str or origin not in ("https://example.com", "https://localhost"):
        return []
    unique = {}
    for row in candidates:
        if type(row) is not dict or row.get("origin") != origin:
            continue
        assignment = _assignment(row.get("assignment"))
        if not assignment or assignment["profile"] != profile:
            continue
        # Two versions of the same item in one source are ambiguous too.
        key = frozenset((k, v) for k, v in assignment.items() if k != "revision")
        unique[key] = None if key in unique else (dict(assignment, origin=origin), row)
    return [entry for entry in unique.values() if entry is not None]


def item_choices(profile, origin, candidates):
    return [choice for choice, _ in _catalog(profile, origin, candidates)]


def choose_item(profile, origin, candidates, choice, *, connected=lambda: True):
    """Bind an explicit synthetic selection to one source, independent of list order."""
    if type(choice) is not dict or type(choice.get("revision")) is not int:
        return None
    bound = choice.copy()

    def locate():
        return next((row for key, row in _catalog(profile, origin, candidates) if key == bound), None)

    selected = locate()
    if selected is None:
        return None
    inspect, fetch = selected.get("inspect"), selected.get("fetch")
    if not callable(inspect) or not callable(fetch):
        return None

    def current():
        return (connected() and locate() is selected and selected.get("inspect") is inspect
                and selected.get("fetch") is fetch)

    def guarded(callback):
        if current():
            result = callback()
            if current():
                return result
        return None

    resolve = select_item(selected["assignment"], lambda: guarded(inspect))
    if resolve is None:
        return None
    return lambda: resolve(lambda: guarded(fetch))


class Connections:
    """One synthetic candidate per employee/manager, with process-local generations."""

    def __init__(self):
        self._lock = Lock()
        self._active = {}
        self._gates = {}

    def _gate(self, key):
        # Keep the same gate across disconnects, including identical reconnects.
        with self._lock:
            return self._gates.setdefault(key, Lock())

    def commit_fill(self, choice, current, sink):
        key = (choice["profile"], choice["manager"])
        with self._gate(key):
            # Waiting behind another fill can invalidate the target or deadline.
            if not current():
                return False
            sink(choice["item"])
            return True

    def disconnect(self, profile, manager):
        key = (profile, manager)
        with self._gate(key), self._lock:
            self._active.pop(key, None)

    def connect(self, row):
        assignment = row["assignment"]
        profile, manager = assignment["profile"], assignment["manager"]
        key = (profile, manager)
        generation = object()
        with self._gate(key), self._lock:
            # Reauthentication invalidates the previous connection immediately.
            self._active[key] = (generation, None)
        choices = item_choices(profile, row.get("origin"), [row])
        if not choices or not callable(row.get("inspect")) or not callable(row.get("fetch")):
            return None
        if select_item(assignment, row["inspect"]) is None:
            return None
        with self._gate(key), self._lock:
            if self._active.get(key) != (generation, None):
                return None
            if item_choices(profile, row.get("origin"), [row]) != choices:
                return None
            self._active[key] = (generation, row, choices[0])
            return dict(choices[0], generation=generation)

    def is_current(self, choice):
        with self._lock:
            active = self._active.get((choice["profile"], choice["manager"]))
            if not active or active[1] is None or active[0] is not choice.get("generation"):
                return False
            _, row, bound = active
            return (choice == dict(bound, generation=active[0])
                    and item_choices(choice["profile"], choice["origin"], [row]) == [bound])

    def choose(self, profile, origin, choice):
        if type(choice) is not dict or type(choice.get("manager")) is not str:
            return None
        key = (profile, choice["manager"])
        selection = choice.copy()
        generation = selection.pop("generation", None)
        with self._lock:
            active = self._active.get(key)
            if not active or active[0] is not generation or active[1] is None or selection != active[2]:
                return None

        def connected():
            with self._lock:
                return self._active.get(key) is active

        resolve = choose_item(profile, origin, [active[1]], selection, connected=connected)
        if resolve is None:
            return None

        def release():
            result = resolve()
            return result if connected() else None

        return release
