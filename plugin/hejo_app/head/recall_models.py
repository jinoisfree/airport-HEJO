"""Recall v1. 쓰기 판과 명시적 승인을 자료 해석보다 먼저 검사한다."""
import re

_FIELDS = {
    "status": ("", ""),
    "configure": ("revision source kind device consent model backup", ""),
    "ingest": ("revision source device format data confirmed", ""),
    "refresh": ("revision", "source"),
    "search": ("query", "source limit"),
    "read": ("id", ""),
    "disconnect": ("revision source confirm", ""),
    "forget": ("revision id confirm", ""),
    "backup": ("revision confirm", ""),
    "restore": ("revision name confirm", ""),
    "export": ("source confirm", "offset limit"),
}


def validate(body):
    if not isinstance(body, dict) or not isinstance(body.get("op"), str) or body["op"] not in _FIELDS:
        raise ValueError
    required, optional = _FIELDS[body["op"]]
    keys = set(required.split()) | {"op"}
    if not keys <= body.keys() <= keys.union(optional.split()):
        raise ValueError
    for key, value in body.items():
        if key in ("consent", "confirm", "confirmed"):
            if value is not True:
                raise ValueError
        elif key in ("model", "backup"):
            if type(value) is not bool:
                raise ValueError
        elif key in ("revision", "offset", "limit"):
            if type(value) is not int or not 0 <= value < 2**63 or key == "limit" and not 1 <= value <= 100:
                raise ValueError
        elif not isinstance(value, str) or not value.strip():
            raise ValueError
        elif key in ("source", "device") and not re.fullmatch("[a-zA-Z0-9_-]{1,64}", value):
            raise ValueError
        elif key != "data" and (len(value) > 512 or "\0" in value or not value.encode()):
            raise ValueError
    return body["op"]
