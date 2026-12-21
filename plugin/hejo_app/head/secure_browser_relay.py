"""격리 탭 도구와 게이트웨이 이벤트 양쪽에서 사용하는 허용 형식."""

import json
import re

URL_MAX = 2048
MAX_BYTES = 65536
REF = r"[0-9a-f]{32}"
FAILED = '{"status":"failed"}'


def _url(url):
    # 이벤트 루프에서 DNS를 조회하지 않는다. 실제 주소 검사는 브라우저 실행부가 맡는다.
    if (type(url) is not str or len(url) > URL_MAX or not url.isprintable()
            or re.search(r"[\\\s]", url)):
        return False
    match = re.fullmatch(r"https://([a-zA-Z0-9.-]{1,253})(?::443)?(?:[/?#].*)?", url)
    if not match:
        return False
    labels = match[1].lower().split(".")
    return (len(labels) >= 2 and labels[-1] not in {"local", "localhost", "internal", "lan", "home", "arpa", "onion"}
            and not re.fullmatch(r"[0-9]+|0x[0-9a-f]*", labels[-1])
            and all(re.fullmatch(r"[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?", label) for label in labels))


def parse(args):
    if type(args) is not dict or type(args.get("action")) is not str:
        return None
    action = args["action"]
    if action == "open" and args.keys() == {"action", "url"} and _url(args["url"]):
        return args.copy()
    if action == "read" and args.keys() == {"action"}:
        return args.copy()
    if action == "click" and args.keys() == {"action", "ref"}:
        if type(args["ref"]) is str and re.fullmatch(REF, args["ref"]):
            return args.copy()
    if action == "scroll" and args.keys() == {"action", "delta"}:
        if type(args["delta"]) is int and 0 < abs(args["delta"]) <= 800:
            return args.copy()
    return None


def _unique(pairs):
    obj = dict(pairs)
    if len(obj) != len(pairs):
        raise ValueError
    return obj


def _text(value, limit):
    return type(value) is str and len(value) <= limit and not re.search(r"[\x00-\x08\x0b\x0c\x0e-\x1f\x7f\ud800-\udfff]", value)


def validate_result(raw, args):
    if parse(args) is None:
        raise ValueError
    if type(raw) is str:
        if len(raw) > MAX_BYTES or len(raw.encode()) > MAX_BYTES:
            raise ValueError
        try:
            raw = json.loads(raw, object_pairs_hook=_unique)
        except (ValueError, RecursionError):
            raise ValueError from None
    if type(raw) is not dict:
        raise ValueError
    if raw == {"status": "failed"}:
        return raw
    if args["action"] != "read":
        if raw == {"status": "ok"}:
            return raw
        raise ValueError
    if (raw.keys() != {"status", "text", "controls"} or raw["status"] != "ok"
            or not _text(raw["text"], 4000) or type(raw["controls"]) is not list or len(raw["controls"]) > 40):
        raise ValueError
    refs = set()
    for item in raw["controls"]:
        if (type(item) is not dict or item.keys() != {"ref", "label"}
                or type(item["ref"]) is not str or not re.fullmatch(REF, item["ref"]) or item["ref"] in refs
                or not _text(item["label"], 100) or not item["label"].strip()):
            raise ValueError
        refs.add(item["ref"])
    return raw
