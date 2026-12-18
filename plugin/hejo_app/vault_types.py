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


_V2_FIELDS = {
    "vault.unlock": "scope leaseSeconds",
    "login.use": "origin itemRef purpose",
    "password.fill": "origin itemRef targetDigest fieldKind",
    "payment.use": "origin instrumentRef last4 operation targetDigest pendingRef payee product currency amountMinor",
    "manager.auth": "accountRef scope",
    "identity.verify": "challengeRef purpose"
}
_V2_COMMON = "server device session head profile requester topicRef deliveryRef generation sourceRef action manager id"


def signing_data_v2(item: dict, decision: str) -> bytes:
    import unicodedata

    action = item.get("action")
    if not isinstance(action, str) or action not in _V2_FIELDS or decision not in ("approve", "deny"):
        raise ValueError
    keys = _V2_COMMON.split() + _V2_FIELDS[action].split()
    if item.keys() != set(keys + ["nonce", "expires"]) or item["profile"] == item["head"]:
        raise ValueError
    if item["manager"] not in ("onepassword", "bitwarden", "local"):
        raise ValueError
    if action == "vault.unlock" and (item["manager"] == "local" or item["scope"] != "profile" or item["leaseSeconds"] != 0):
        raise ValueError
    if action == "payment.use" and item["operation"] not in ("fill", "execute"):
        raise ValueError
    blank = {"pendingRef", "payee", "product", "currency", "amountMinor"} if item.get("operation") == "fill" else set()
    result = bytearray()
    values = dict(item, prefix="HEJO-Vault-v2", decision=decision)
    for key in ["prefix", *keys, "decision", "nonce", "expires"]:
        value = values[key]
        if key in ("generation", "expires", "leaseSeconds"):
            if type(value) is not int or not (0 if key == "leaseSeconds" else 1) <= value < 2**53:
                raise ValueError
            value = str(value)
        if not isinstance(value, str) or not value.isprintable() or not unicodedata.is_normalized("NFC", value):
            raise ValueError
        data = value.encode()
        if len(data) > 1024 or (not data) != (key in blank):
            raise ValueError
        result.extend(len(data).to_bytes(4, "big"))
        result.extend(data)
    return bytes(result)
