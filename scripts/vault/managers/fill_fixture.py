"""05B single-process simulation. Only synthetic item references reach the sink."""
import re
import secrets
import sys
from pathlib import Path
from threading import Lock

sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "plugin"))
from hejo_app.vault_types import signing_data_v2


def prepare(connections, choice, target, clock, *, device="device", server="server"):
    selected = choice.copy()
    resolve = connections.choose(selected["profile"], selected["origin"], selected)
    digest = target()
    if not resolve or type(digest) is not str or not re.fullmatch("[a-f0-9]{64}", digest):
        return None
    # The opaque reference belongs to this closure only. The signed generation
    # identifies the staff turn, not the external manager connection.
    card = dict(server=server, device=device, session="session", head="head",
                profile=selected["profile"], requester="staff", topicRef="topic",
                deliveryRef="delivery", generation=1, sourceRef="source",
                action="password.fill", manager=selected["manager"], id=secrets.token_hex(16),
                origin=selected["origin"], itemRef=secrets.token_hex(32),
                targetDigest=digest, fieldKind="password", nonce=secrets.token_hex(32),
                expires=clock() + 60)
    approved = signing_data_v2(card, "approve")
    lock = Lock()
    used = False

    def execute(received, decision, verify, current_choice, sink):
        nonlocal used
        with lock:
            if used:
                return False
            used = True

        def current():
            return (target() == digest and clock() < card["expires"]
                    and type(current_choice) is dict and type(current_choice.get("revision")) is int
                    and current_choice == selected and connections.is_current(selected))

        try:
            if type(received) is not dict or signing_data_v2(received, decision) != approved:
                return False
            if not current() or verify(approved) is not True or not current():
                return False
            item = resolve()
            if item != selected["item"] or not current():
                return False
            return connections.commit_fill(selected, current, sink)
        except (ValueError, TypeError, OSError):
            return False

    return card.copy(), execute
