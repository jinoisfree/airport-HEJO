"""승인 카드와 Mac 서명에서 공통으로 사용하는 바이트 순서."""

FIELDS = ("server", "device", "session", "head", "profile", "requester",
          "action", "manager", "id", "decision", "nonce", "expires")


def signing_data(item: dict, decision: str) -> bytes:
    if decision not in ("approve", "deny") or item["action"] != "lock":
        raise ValueError
    if item["manager"] not in ("onepassword", "bitwarden") or item["profile"] == item["head"]:
        raise ValueError
    if type(item["expires"]) is not int or item["expires"] <= 0:
        raise ValueError
    values = dict(item, decision=decision, expires=str(item["expires"]))
    result = bytearray()
    for value in ("HEJO-Vault-v1", *(values[key] for key in FIELDS)):
        if not isinstance(value, str) or not value.isprintable():
            raise ValueError
        data = value.encode("utf-8")
        if not 1 <= len(data) <= 1024:
            raise ValueError
        result.extend(len(data).to_bytes(4, "big"))
        result.extend(data)
    return bytes(result)
