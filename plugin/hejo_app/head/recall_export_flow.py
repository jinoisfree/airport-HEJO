"""앱의 메일 후보와 현재 헤드의 RecallService.status()로 표시 상태만 계산한다."""
import re

from ..clock import parse_ts


def export_state(lease: dict, event: dict, status: dict, now: int) -> str:
    if not all(isinstance(value, dict) for value in (lease, event, status)):
        return "disabled"
    nonce, expires = lease.get("nonce"), lease.get("expires")
    sent, revision = event.get("sent"), event.get("revision")
    if (lease.keys() != {"nonce", "expires"}
            or event.keys() != {"nonce", "source", "device", "revision", "state", "digest", "sent"}
            or not isinstance(nonce, str) or not re.fullmatch("[a-f0-9]{32}", nonce)
            or nonce != event["nonce"]
            or not isinstance(event["digest"], str) or not re.fullmatch("[a-f0-9]{64}", event["digest"])
            or event["state"] not in ("started", "ready")
            or not all(type(n) is int and n > 0 for n in (sent, expires, now, revision))
            or sent > now or sent >= expires or expires > now + 86400
            or status.get("storage") != "ready" or type(status.get("revision")) is not int
            or revision != status["revision"] or not isinstance(status.get("sources"), list)):
        return "disabled"

    matches = [row for row in status["sources"]
               if isinstance(row, dict) and row.get("id") == event["source"]]
    if len(matches) != 1:
        return "disabled"
    source = matches[0]
    if (source.get("model") is not True or source.get("kind") != "claude_app"
            or source.get("state") not in ("waiting", "pending", "ready")
            or not all(isinstance(event[k], str) and event[k] for k in ("source", "device"))
            or source.get("device") != event["device"]):
        return "disabled"
    if now >= expires or now - sent >= 86400:
        return "expired"
    if event["state"] == "started":
        return "started"
    success = source.get("last_success")
    if isinstance(success, str):
        try:
            if sent < parse_ts(success).timestamp() <= now:
                return "imported"
        except ValueError:
            pass
    return "awaiting_approval"
