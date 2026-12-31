"""헤드가 직접 나눈 갈래 한 건. 주제와 권한은 호출자가 정하고 이 모듈은 대화나 DB를 열지 않는다."""

from __future__ import annotations

import os
import re

from ..paseo.policy import is_agent_id
from . import branch_files as files
from .material import Denied, veil


_SESSION = re.compile(r"[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}", re.IGNORECASE)


def _hide_identifiers(item, text):
    return _SESSION.sub("[가림]", text).replace(item["checkout"]["root"], "[가림]")


def _text(item, value):
    if not isinstance(value, str) or not value.strip() or "\0" in value:
        raise Denied("invalid")
    return _hide_identifiers(item, veil(value)[0])


def link(public, title, selector, implementation, verification=None, instruction=None, base=None):
    if (not is_agent_id(implementation) or verification is not None and (
            not is_agent_id(verification) or implementation.lower() == verification.lower())):
        raise Denied("invalid")
    item = dict(checkout=files.bind(public, selector, base), implementation=implementation, verification=verification)
    return dict(item, initial_verification=verification, implicit_base=base is None, title=_text(item, title), instructions=[_text(item, instruction)], state="open")


def update(item, instruction=None, *, finish=False, verification=None):
    if item["state"] != "open" or (instruction is None and not finish and verification is None):
        raise Denied("invalid")
    if verification is not None:
        if not is_agent_id(verification) or verification.lower() == item["implementation"].lower():
            raise Denied("invalid")
        item = dict(item, initial_verification=item.get("initial_verification", item["verification"]),
                    verification=verification)
    lines = item["instructions"]
    if instruction is not None:
        lines = [*lines, _text(item, instruction)]
    return dict(item, instructions=lines, state="closed" if finish else "open")


def same_registration(old, new):
    """재시도는 추가 지시·종료 상태와 생략했던 기준 커밋을 그대로 보존한다."""
    return (all(old[k] == new[k] for k in ("title", "implementation"))
            and old.get("initial_verification", old["verification"]) == new["verification"]
            and old["instructions"][0] == new["instructions"][0]
            and all(old["checkout"][k] == new["checkout"][k] for k in ("root", "branch"))
            and (old["checkout"]["base"] == new["checkout"]["base"]
                 or old.get("implicit_base") and new["implicit_base"]))


def inspect(public, item, part, port, cursor=None, *, document=None):
    """폴더가 없어도 저장된 지시와 담당의 보고는 각각 읽는다. 다른 폴더로 교체된 경우는 거절한다."""
    ref = item["checkout"]
    root = ref["root"]
    missing = not os.path.lexists(root)
    notice = "작업 폴더가 없어 변경은 읽지 못함" if missing else ""
    if part in ("files", "changes") and not missing:
        snapshot = files.read(public, ref, listing=part == "files", document=document)
        text = _hide_identifiers(item, snapshot.text)
        if not text and item.get("implicit_base"):
            text = "기준을 지정하지 않아 등록 시 HEAD부터 비교했습니다. 등록 전에 커밋한 변경은 포함되지 않습니다."
        return files.page(snapshot.basis, text, cursor)
    if not missing and files.bind(public, root, ref["base"]) != ref:
        raise Denied("invalid")
    if part == "instructions":
        text = "\n\n".join(f"[지시 {n}]\n{line}" for n, line in enumerate(item["instructions"], 1))
    elif part in ("implementation", "verification"):
        text = (_hide_identifiers(item, files.report(port, item[part], root)) if item.get(part)
                else "검증 담당이 아직 없습니다.")
        if missing != (not os.path.lexists(root)) or not missing and files.bind(public, root, ref["base"]) != ref:
            raise Denied("restart")
    elif part in ("files", "changes"):
        text = ""
    else:
        raise Denied("invalid")
    return files.page(f'{ref["base"]}/{item["state"]}/{part}', notice + ("\n" if notice else "") + text, cursor)
