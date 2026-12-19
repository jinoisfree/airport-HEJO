"""승인 카드와 Mac 서명에서 공통으로 사용하는 바이트 순서."""

import re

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
    "identity.verify": "challengeRef purpose",
    "vault.consent": "origin label screenDigest"
}
_V2_COMMON = "server device session head profile requester topicRef deliveryRef generation sourceRef action manager id"


def _https_origin(value):
    # 브라우저가 직렬화한 DNS 출처만 받는다. 원문을 보정해 서명하지 않는다.
    if not isinstance(value, str) or not value.startswith("https://"):
        return False
    host, sep, port = value[8:].partition(":")
    if sep and (not re.fullmatch("[1-9][0-9]{0,4}", port) or int(port) > 65535 or port == "443"):
        return False
    labels = host.split(".")
    return (len(host) <= 253 and not re.fullmatch("[0-9]+|0x[0-9a-f]*", labels[-1])
            and all(re.fullmatch("[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?", label) for label in labels))


def signing_data_v2(item: dict, decision: str) -> bytes:
    import unicodedata

    action = item.get("action")
    if not isinstance(action, str) or action not in _V2_FIELDS or decision not in ("approve", "deny"):
        raise ValueError
    keys = _V2_COMMON.split() + _V2_FIELDS[action].split()
    if item.keys() != set(keys + ["nonce", "expires"]):
        raise ValueError
    if item["profile"] == item["head"] and action != "vault.consent":
        raise ValueError
    if item["manager"] not in ("onepassword", "bitwarden", "local"):
        raise ValueError
    if action == "vault.unlock" and (item["manager"] == "local" or item["scope"] != "profile" or item["leaseSeconds"] != 0):
        raise ValueError
    if "origin" in keys and not _https_origin(item["origin"]):
        raise ValueError
    if action == "vault.consent" and item["manager"] != "local":
        # 카드 입력 허용은 Hermes 확인 한 건이며 외부 관리자 동작이 아니다.
        raise ValueError
    if action == "vault.consent" and (not isinstance(item["screenDigest"], str)
                                      or not re.fullmatch("none|[0-9a-f]{64}", item["screenDigest"])):
        raise ValueError
    if action == "payment.use":
        if item["operation"] not in ("fill", "execute"):
            raise ValueError
        if (not isinstance(item["last4"], str) or not re.fullmatch("[0-9]{4}", item["last4"])
                or not isinstance(item["targetDigest"], str) or not re.fullmatch("[0-9a-f]{64}", item["targetDigest"])):
            raise ValueError
        required = ["instrumentRef"]
        if item["operation"] == "execute":
            required.extend(("pendingRef", "payee", "product", "currency"))
            amount = item["amountMinor"]
            if not isinstance(amount, str) or not re.fullmatch("[1-9][0-9]*", amount):
                raise ValueError
        if any(not isinstance(item[field], str) or not item[field].strip() for field in required):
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
