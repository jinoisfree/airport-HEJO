"""금융 DB의 현재 담당자와 대화. 호출자가 같은 트랜잭션에서 revision을 확인한다."""

import hashlib
import re


_PAIR_LIMIT = 50


def _chat(state: dict) -> dict:
    return state.setdefault("finance_chat", dict(profile="", revision=0, pairs=[], requests={}))


def status(state: dict) -> dict[str, str]:
    chat = _chat(state)
    return dict(type="chat_state", profile=chat["profile"], revision=str(chat["revision"]),
                consent="false", engine="local")


def rows(state: dict) -> list[dict[str, str]]:
    return [
        dict(type="chat_message", id=f"{pair['id']}-{role}", role=role,
             text=pair[role], month=pair["month"])
        for pair in _chat(state)["pairs"]
        for role in ("user", "assistant")
    ]


def assign(state: dict, profile: str) -> None:
    chat = _chat(state)
    if chat["profile"] != profile:
        reset(state)
        chat["profile"] = profile


def reset(state: dict) -> None:
    chat = _chat(state)
    chat["revision"] += 1
    chat["pairs"].clear()
    chat["requests"].clear()


def revoke(state: dict) -> None:
    _chat(state)["revision"] += 1


def _request_id(value: str) -> str:
    if not isinstance(value, str) or not re.fullmatch(r"[A-Za-z0-9_-]{1,64}", value):
        raise ValueError("invalid chat request id")
    return value


def stop(state: dict, request_id: str) -> None:
    requests = _chat(state)["requests"]
    entry = requests.get(_request_id(request_id))
    if entry is None or (isinstance(entry, dict) and not entry["engine"]):
        requests[request_id] = None


def _fingerprint(cmd: dict) -> str:
    # 고정 길이 월과 질문의 지문만 남겨 오래된 대화 본문을 지운 뒤에도 재시도를 구분한다.
    return hashlib.sha256((cmd["month"] + cmd["text"]).encode()).hexdigest()


def ready(state: dict, cmd: dict) -> bool:
    request_id = _request_id(cmd.get("request_id"))
    month, text = cmd.get("month"), cmd.get("text")
    if not isinstance(month, str) or not re.fullmatch(r"(?!0000)[0-9]{4}-(0[1-9]|1[0-2])", month):
        raise ValueError("invalid chat month")
    if not isinstance(text, str) or len(text) > 1000 or not text.strip():
        raise ValueError("invalid chat question")
    requests = _chat(state)["requests"]
    if request_id not in requests:
        return True
    entry = requests[request_id]
    fingerprint = entry["fingerprint"] if isinstance(entry, dict) else entry
    if fingerprint not in (None, _fingerprint(cmd)):
        raise ValueError("conflicting chat request")
    return False


def duplicate_engine(state: dict, cmd: dict) -> str | None:
    if ready(state, cmd):
        return None
    entry = _chat(state)["requests"][cmd["request_id"]]
    if (not isinstance(entry, dict) or entry["digest"] != cmd["digest"]
            or entry["revision"] != cmd["revision"]):
        raise ValueError
    # 전송 중이거나 결과가 불명확해도 이미 사용한 동의로 재시도하지 않는다.
    return entry["engine"] or "local"


def reserve(state: dict, cmd: dict) -> None:
    # 호출자가 같은 쓰기 트랜잭션에서 중복과 중단 여부를 먼저 확인한다.
    _chat(state)["requests"][cmd["request_id"]] = dict(
        fingerprint=_fingerprint(cmd), digest=cmd["digest"], revision=cmd["revision"], engine=""
    )


def append(state: dict, cmd: dict, answer: str, *, engine: str = "") -> None:
    if not isinstance(answer, str) or not answer.strip():
        raise ValueError("invalid chat answer")
    chat = _chat(state)
    if engine:
        entry = chat["requests"].get(cmd["request_id"])
        if not isinstance(entry, dict) or entry["digest"] != cmd["digest"] or entry["engine"]:
            raise ValueError
        entry["engine"] = engine
    elif ready(state, cmd):
        chat["requests"][cmd["request_id"]] = _fingerprint(cmd)
    else:
        return
    chat["pairs"].append(dict(id=cmd["request_id"], month=cmd["month"],
                              user=cmd["text"], assistant=answer))
    del chat["pairs"][:-_PAIR_LIMIT]
