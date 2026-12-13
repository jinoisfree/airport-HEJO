"""자산 계좌 등록과 새 알림의 출처 판정. 기존 거래는 재분류하지 않는다."""

import re
import secrets
from datetime import datetime, timedelta, timezone


_FIELDS = ("name", "kind", "source", "opening", "opened_at", "linked_id", "close_day", "due_day")


def _instant(value: str) -> datetime:
    if not isinstance(value, str):
        raise ValueError("expected timestamp")
    instant = datetime.fromisoformat(value)
    if instant.tzinfo is None:
        raise ValueError("missing timezone")
    try:
        return instant.astimezone(timezone(timedelta(hours=9)))
    except OverflowError as exc:
        raise ValueError("timestamp outside Korean calendar") from exc


def save(state: dict, cmd: dict) -> dict[str, str]:
    """기초 잔액·기준 시각·종류는 등록 후 고정한다."""
    if not isinstance(cmd, dict) or not all(isinstance(v, str) for v in cmd.values()):
        raise ValueError("expected strings")
    accounts = state["accounts"]
    key = cmd.get("id")
    index = next((i for i, a in enumerate(accounts) if a["id"] == key), None)
    if key and index is None:
        raise ValueError("unknown account")
    old = accounts[index] if index is not None else {}
    row = {k: cmd.get(k, old.get(k, "")).strip() for k in _FIELDS}
    kind = row["kind"]
    if not row["name"] or kind not in ("bank", "credit", "debit", "wallet", "points"):
        raise ValueError("invalid account")
    for field in ("name", "source"):
        value = cmd.get(field, row[field])
        if not value.isprintable() or re.search(r"(?:\d[ .-]*){8}", value):
            raise ValueError("expected alias")
    _instant(row["opened_at"])
    if not re.fullmatch(r"-?[0-9]{1,18}", row["opening"]):
        raise ValueError("invalid opening")
    row["opening"] = str(int(row["opening"]))
    if kind == "debit" and row["opening"] != "0":
        raise ValueError("debit balance belongs to bank")
    if kind != "bank" and int(row["opening"]) < 0:
        raise ValueError("negative opening")
    if old and any(old[k] != row[k] for k in ("kind", "opening", "opened_at")):
        raise ValueError("fixed account fields")
    if kind == "debit" or row["linked_id"]:
        if not any(a["id"] == row["linked_id"] and a["kind"] == "bank" and a["id"] != key
                   and a.get("archived") != "true" for a in accounts):
            raise ValueError("expected linked bank")
    for field in ("close_day", "due_day"):
        if kind == "credit":
            if not re.fullmatch("[0-9]{1,2}", row[field]) or not 1 <= int(row[field]) <= 31:
                raise ValueError("invalid schedule")
            row[field] = str(int(row[field]))
        elif row[field]:
            raise ValueError("unexpected schedule")
    if kind == "credit":
        threshold = cmd.get("threshold", old.get("threshold", "0"))
        early = cmd.get("weekend_early", old.get("weekend_early", "false"))
        if not re.fullmatch("[0-9]{1,18}", threshold) or early not in ("true", "false"):
            raise ValueError("invalid credit settings")
        row.update(threshold=str(int(threshold)), weekend_early=early)
    elif "threshold" in cmd or "weekend_early" in cmd:
        raise ValueError("unexpected credit settings")
    row.update(type="account", id=key or secrets.token_hex(16), archived=old.get("archived", "false"))
    if index is not None:
        accounts[index] = row
    else:
        accounts.append(row)
    return row


def change(state: dict, cmd: dict) -> None:
    """보관은 이력을 보존하며, 삭제는 미사용 계좌에만 허용한다."""
    if set(cmd) != {"action", "id"}:
        raise ValueError("invalid account command")
    accounts = state["accounts"]
    action, key = cmd["action"], cmd["id"]
    row = next((a for a in accounts if a["id"] == key), None)
    if not row:
        raise ValueError("unknown account")
    if action in ("account_archive", "account_delete") and any(a.get("linked_id") == key for a in accounts):
        raise ValueError("linked bank")
    if action == "account_delete":
        # 거래 참조가 없으면 자체 잔액은 기초 잔액과 같다. 체크카드는 은행 잔액만 표시한다.
        if int(row["opening"]) or any(
            m.get(field) == key for m in state.get("movements", ())
            for field in ("account_id", "peer_id", "points_id")
        ):
            raise ValueError("account in use")
        accounts.remove(row)
    elif action == "account_archive" and row.get("archived") != "true":
        row["archived"] = "true"
    elif action == "account_restore" and row.get("archived") == "true":
        row["archived"] = "false"
    else:
        raise ValueError("invalid account transition")


def resolve(state: dict, source: str, occurred_at: str) -> dict[str, str] | None:
    """같은 출처가 여러 계좌에 등록됐으면 시각만으로 추정하지 않는다."""
    if not isinstance(source, str):
        raise ValueError("expected source")
    instant = _instant(occurred_at)
    accounts = [a for a in state["accounts"] if a.get("archived") != "true"]
    matches = [a for a in accounts if source and a["source"] == source]
    if len(matches) != 1 or instant < _instant(matches[0]["opened_at"]):
        return None
    row = matches[0]
    if row["kind"] == "debit":
        bank = next((a for a in accounts if a["id"] == row["linked_id"]), None)
        if not bank or instant < _instant(bank["opened_at"]):
            return None
    return row
