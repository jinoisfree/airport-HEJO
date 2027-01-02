"""Paseo 개발 흐름(role-workflow) 원본 값을 계약 모양으로만 옮기는 순수 함수.

플러그인 상태·카드·보고 블록·응답 요청은 연결부가 준 원본이다. 여기서는 계약에 적힌 필드만 남기고
작업 폴더·보고서 경로·workflowId 같은 값은 싣지 않는다. 형식이 틀린 값은 채워 넣지 않고 버린다.
"""

from __future__ import annotations

import json
import re
from datetime import datetime, timezone

from ...head.screen import mask
from ..paseo.connector import ORIGINS, message_origin
from . import remote

FLOW_NOTE = "이 서버의 Paseo에는 개발 흐름 플러그인이 없어 일반 채팅으로 진행해요"
PLUGIN_ID = "role-workflow"
TEXT_CHARS = 20000
LINE_CHARS = 300
CARD_KINDS = ("mode-picker", "executor-picker", "placement-picker", "follow-up-wait", "push-approval",
              "general-agent", "executor-coordination")
QUESTION_KINDS = ("question", "tool", "plan", "mode", "other")
PROVIDERS = ("claude", "codex")
_BLOCK = re.compile(r"<paseo-workflow>(.*?)</paseo-workflow>", re.S)
# 절대 경로(두 조각 이상)와 홈 기준 경로. 상대 경로(src/a.py)는 그대로 둔다.
_PATH = re.compile(r"(?<![\w.:/~-])(?:~|/[^\s/'\"`<>()\[\]{},;]+)(?:/[^\s'\"`<>()\[\]{},;]*)+")
_IDENTIFIER = re.compile(r"[A-Za-z0-9][A-Za-z0-9._:+\[\]-]*(?:/[A-Za-z0-9][A-Za-z0-9._:+\[\]-]*)*")


def safe(value, limit: int = LINE_CHARS) -> str:
    """사용자에게 보일 플러그인 문자열. 경로는 "…"로 바꾸고 제어 문자를 빼고 길이를 자른다."""
    if not isinstance(value, str):
        return ""
    text = _PATH.sub("…", value)
    text = "".join(ch for ch in text if ch in "\n\t" or ch >= " ")
    return text[:limit]


def mask_paths(text: str) -> str:
    """글 안의 절대 경로(두 조각 이상)와 홈 기준 경로를 "…"로 바꾼다(길이·제어 문자는 그대로)."""
    return _PATH.sub("…", text) if isinstance(text, str) else text


def line(value, limit: int = LINE_CHARS) -> str:
    """한국어 한 줄 안내: 첫 줄만 남긴다."""
    text = safe(value, limit * 4).strip()
    return text.split("\n", 1)[0].strip()[:limit]


def _parse_time(value) -> datetime | None:
    """ISO 8601 시각을 읽는다. 시간대가 없는 서버 저장 값은 UTC다."""
    if not isinstance(value, str) or not value.strip() or len(value) > 64:
        return None
    text = value.strip()
    if text.endswith(("Z", "z")):
        text = text[:-1] + "+00:00"
    try:
        found = datetime.fromisoformat(text)
    except ValueError:
        return None
    return found if found.tzinfo is not None else found.replace(tzinfo=timezone.utc)


def instant(value) -> float | None:
    """원본 시각을 UTC 초로 읽는다. 읽지 못하면 None."""
    found = _parse_time(value)
    if found is None:
        return None
    try:
        return found.timestamp()
    except (OverflowError, OSError, ValueError):
        return None


def stamp(value) -> str | None:
    """timeline 항목의 at: 원본 시각을 UTC "YYYY-MM-DDTHH:MM:SSZ"로 맞춘다. 모르면 None."""
    found = _parse_time(value)
    if found is None:
        return None
    try:
        utc = found.astimezone(timezone.utc)
    except OverflowError:
        return None
    return utc.isoformat(timespec="seconds").removesuffix("+00:00") + "Z"


def _str(value, default=None):
    return value if isinstance(value, str) else default


def _int(value, default=None):
    return value if type(value) is int else default


def _bool(value) -> bool:
    return value is True


def _worker(value) -> dict | None:
    """model·review 선택: provider, model, thinking. 형식이 틀리면 null이다."""
    if not isinstance(value, dict) or value.get("provider") not in PROVIDERS or not isinstance(value.get("model"), str):
        return None
    return {"provider": value["provider"], "model": safe(value["model"], 120),
            "thinking": safe(value.get("thinking"), 40)}


def _evidence_name(value, limit):
    if isinstance(value, str) and len(value) <= limit and _IDENTIFIER.fullmatch(value) and mask(value) == value:
        return value
    return None


def primary_execution(snapshot, *, session):
    """연결부가 같은 주 세션·차례의 주 호출에서 관측한 모델만 공개한다.

    primary_execution과 primary_turn_id는 검증된 실행 관측을 넘기는 내부 값이다. 세션 설정, runtimeInfo,
    lastUsage, 흐름 선택에는 차례별 모델 근거가 없으므로 이 값들에서 만들지 않는다.
    """
    if not isinstance(snapshot, dict) or snapshot.get("exists") is not True or not session:
        return None
    observed, turn = snapshot.get("primary_execution"), snapshot.get("primary_turn_id")
    if not isinstance(turn, str) or not turn or not isinstance(observed, dict):
        return None
    if observed.get("source") != "primary_turn" or observed.get("session") != session or observed.get("turn_id") != turn:
        return None
    provider = _evidence_name(observed.get("provider"), 64)
    model = _evidence_name(observed.get("model"), 120)
    if provider is None or model is None:
        return None
    reasoning = _evidence_name(observed.get("reasoning"), 64)
    return {"provider": provider, "model": model, "reasoning": reasoning, "source": "primary_turn"}


def _choice(value) -> dict | None:
    if not isinstance(value, dict) or not isinstance(value.get("method"), str):
        return None
    return {"method": value["method"], "build": _str(value.get("build")), "model": _worker(value.get("model")),
            "review": _worker(value.get("review")), "placement": _str(value.get("placement"))}


def _selection(value, *, enabled: bool = False) -> dict | None:
    if not isinstance(value, dict):
        return None
    result = {"stage": _str(value.get("stage"), ""), "provider": value.get("provider") if value.get("provider")
              in PROVIDERS else None, "model": safe(value.get("model"), 120), "thinking": _str(value.get("thinking")),
              "error": line(value.get("error"))}
    if enabled:
        result["enabled"] = value["enabled"] if isinstance(value.get("enabled"), bool) else None
    return result


def _plan_review(value) -> dict | None:
    if not isinstance(value, dict):
        return None
    verdict = value.get("verdict")
    verdict = verdict.get("verdict") if isinstance(verdict, dict) else verdict
    return {"stage": _str(value.get("stage"), ""), "round": _int(value.get("round"), 0),
            "max_rounds": _int(value.get("maxRounds"), 0), "verdict": _str(verdict),
            "outcome": _str(value.get("outcome")), "error": line(value.get("error"))}


def _follow_up(value) -> dict | None:
    if not isinstance(value, dict):
        return None
    steps = value.get("steps") if isinstance(value.get("steps"), list) else []
    return {"generation": _int(value.get("generation"), 0), "stage": _str(value.get("stage"), ""),
            "round": _int(value.get("round"), 0), "max_rounds": _int(value.get("maxRounds"), 0),
            "hash": _str(value.get("hash"), ""), "reason": line(value.get("reason")),
            "action": line(value.get("action")), "step": _int(value.get("step"), 0),
            "steps": [line(s) for s in steps if isinstance(s, str)], "waiting": _bool(value.get("waiting")),
            "skippable": _bool(value.get("skippable")), "renewable": _bool(value.get("renewable")),
            "blocked_verdict": _bool(value.get("blockedVerdict"))}


def federation_available(state) -> bool:
    """flow_state의 최상위 federation.available. 연결부가 싣지 않으면 true로 둔다(앱이 고르기 전에 플러그인이 다시 판정한다)."""
    federation = state.get("federation") if isinstance(state, dict) else None
    if isinstance(federation, dict) and isinstance(federation.get("available"), bool):
        return federation["available"]
    return True


def push_state(raw) -> str | None:
    managed = raw.get("managedPush") if isinstance(raw, dict) else None
    return managed.get("state") if isinstance(managed, dict) and isinstance(managed.get("state"), str) else None


def view(raw, *, federation: bool = True) -> dict | None:
    """workflow.status의 이 세션 항목 → 계약 flow 객체. id가 없으면 null이다."""
    if not isinstance(raw, dict) or not isinstance(raw.get("id"), str) or not raw["id"]:
        return None
    choice = _choice(raw.get("startChoice"))
    scope = raw.get("startScope") if isinstance(raw.get("startScope"), str) else (
        raw["startChoice"].get("scope") if isinstance(raw.get("startChoice"), dict) else "")
    wait = raw.get("startWait") if isinstance(raw.get("startWait"), list) else []
    held = raw.get("heldApproval")
    return {
        "workflow_id": raw["id"],
        "contract": _int(raw.get("contract"), 1),
        "mode": _str(raw.get("mode"), "undecided"),
        "method": choice["method"] if choice else None,
        "phase": _str(raw.get("phase"), "plan"),
        "status": _str(raw.get("status"), "active"),
        "progress": _str(raw.get("progress"), "active"),
        "detail": line(raw.get("detail")),
        "brainstorm": _bool(raw.get("brainstorm")),
        "federation_available": federation,
        "start": {"scope": safe(scope, 16000), "wait": [line(w) for w in wait if isinstance(w, str)],
                  "choice": choice},
        "selection": _selection(raw.get("selection")),
        "held": ({"id": held["id"], "summary": safe(held.get("summary"), 2000)}
                 if isinstance(held, dict) and _int(held.get("id")) is not None else None),
        "plan_review": _plan_review(raw.get("planReview")),
        "review_selection": _selection(raw.get("reviewSelection"), enabled=True),
        "follow_up": _follow_up(raw.get("followUp")),
        "push_state": push_state(raw),
    }


# ---- 타임라인 ----

def report(text) -> tuple[str, dict | None]:
    """assistant_message의 `<paseo-workflow>` 상태 블록. (블록을 뗀 본문, 마지막 블록의 report 카드 data).

    마지막 블록이 JSON 객체가 아니면 본문을 그대로 두고 카드도 만들지 않는다.
    """
    if not isinstance(text, str):
        return text, None
    blocks = list(_BLOCK.finditer(text))
    if not blocks:
        return text, None
    try:
        data = json.loads(blocks[-1].group(1))
    except ValueError:
        return text, None
    if not isinstance(data, dict):
        return text, None
    checks = data.get("checks") if isinstance(data.get("checks"), list) else []
    card = {"status": _str(data.get("status"), ""), "summary": safe(data.get("summary"), 4000),
            "next": safe(data.get("next"), 4000), "checks": [safe(c, 1000) for c in checks if isinstance(c, str)]}
    return _BLOCK.sub("", text).strip(), card


def card(item: dict, seq: int) -> dict:
    """연결부의 플러그인 항목 → 계약 card(kind, id, data). 경로·workflowId는 싣지 않는다.

    id는 플러그인 항목 id, 없으면 표시 순번으로 만든 "card_<seq>"다(앱은 문자열 id를 요구한다).
    """
    kind = item.get("plugin_kind") if isinstance(item.get("plugin_kind"), str) else ""
    ours = item.get("plugin_id") in (None, PLUGIN_ID)
    raw = item.get("data") if isinstance(item.get("data"), dict) else {}
    ident = item.get("plugin_item_id") if isinstance(item.get("plugin_item_id"), str) and item["plugin_item_id"] \
        else f"card_{seq}"
    if not ours or kind not in CARD_KINDS:
        return {"kind": "unknown", "id": ident, "data": {"plugin_kind": safe(kind, 100)}}
    data: dict = {}
    if kind == "general-agent":
        data = {"choice": _worker(raw.get("choice")), "message": safe(raw.get("message"), 4000)}
    elif kind == "placement-picker":
        number = raw.get("number")
        data = {"number": number if isinstance(number, (int, float)) and not isinstance(number, bool) else None,
                "title": safe(raw.get("title"), 300)}
    elif kind == "follow-up-wait":
        data = {"generation": raw.get("generation") if isinstance(raw.get("generation"), (int, float))
                and not isinstance(raw.get("generation"), bool) else None,
                "stage": _str(raw.get("stage"), ""), "hash": _str(raw.get("hash"), "")}
    return {"kind": kind, "id": ident, "data": data}


def summary(text: str, limit: int) -> str:
    collapsed = " ".join(text.split())
    return collapsed if len(collapsed) <= limit else collapsed[:limit - 1] + "…"


def origin(item: dict, kind: str, actor: str, text) -> str | None:
    """timeline 항목의 origin. user_message만 값이 있다. 연결부가 판별한 값(메시지 id 기준)을 쓰고, 없으면(이전 연결부)
    본문 머리말로만 판별한다(id가 없으므로 hejo는 알 수 없다)."""
    if kind != "user_message":
        return None
    found = item.get("origin")
    if found in ORIGINS:
        return found
    return message_origin({"type": "user_message", "text": text if isinstance(text, str) else ""}, actor)


def timeline(items, limit: int) -> list[dict]:
    """연결부 항목 → 계약 timeline 항목(seq, kind, actor, summary, call_id, status, text, card, at, origin).

    순번: 원본 seq의 두 배를 쓰고 상태 블록에서 뗀 report 카드는 바로 뒤 홀수(2n+1)를 쓴다. 원본 순번이 겹치거나
    거꾸로면(하위 에이전트 기록 등) 직전 값 + 1로 올려 한 응답 안에서 항상 유일·증가한다. 이 값은 조회 창(최근 N개)에
    따라 달라질 수 있으므로 조회마다 같아야 하는 곳(작업 타임라인 순번표, 진행 알림 키)은 timeline_keyed의 원본 키를
    쓴다. at은 연결부 항목의 at(Paseo 기록 시각)을 맞춘 값, 없으면 null이다.
    """
    return [item for _, item in timeline_keyed(items, limit)]


def source_key(item: dict) -> str:
    """연결부 항목의 원본 키(조회 창과 무관). 상위 세션 행은 원본 seq, 하위 에이전트 행은 원본 seq와 기록 시각이다
    (하위 에이전트마다 seq가 따로 1부터 늘어 seq만으로는 겹친다. 연결부는 하위 에이전트 id를 싣지 않는다)."""
    if item.get("actor") == "child":
        at = item.get("at") if isinstance(item.get("at"), str) else ""
        return f"c{item['seq']}@{at}"
    return f"p{item['seq']}"


def timeline_keyed(items, limit: int, *, preserve_time: bool = False) -> list[tuple[str, dict]]:
    """timeline과 같은 항목에 원본 키를 붙인 (키, 항목) 목록. 같은 원본 키가 겹치면 두 번째부터 "#n"을 붙인다.
    report 카드의 키는 그 assistant_message 키 + "/report"다.
    내부 알림 판정에서는 발주 시각과 비교할 수 있게 원본 시각의 소수 초를 유지한다."""
    result: list[tuple[str, dict]] = []
    counts: dict[str, int] = {}
    last = 0
    for item in items if isinstance(items, list) else []:
        if not isinstance(item, dict) or type(item.get("seq")) is not int:
            continue
        key = source_key(item)
        counts[key] = counts.get(key, 0) + 1
        if counts[key] > 1:
            key = f"{key}#{counts[key]}"
        seq = max(item["seq"] * 2, last + 1)
        kind = str(item.get("kind") or "")
        actor = item.get("actor") if item.get("actor") in ("user", "parent", "child") else "parent"
        call_id = item.get("call_id") if isinstance(item.get("call_id"), str) else None
        status = item.get("status") if isinstance(item.get("status"), str) else None
        at = item.get("at") if preserve_time else stamp(item.get("at"))
        if kind == "plugin":
            shown = card(item, seq)
            result.append((key, dict(seq=seq, kind="card", actor=actor, summary=shown["kind"], call_id=None,
                                     status=None, text=None, card=shown, at=at, origin=None)))
            last = seq
            continue
        text = item.get("text") if kind in ("user_message", "assistant_message", "reasoning") else None
        text = text if isinstance(text, str) else None
        brief = str(item.get("summary") or "")[:limit]
        found = None
        if kind == "assistant_message" and text is not None:
            stripped, found = report(text)
            if found is not None:
                text, brief = stripped, summary(stripped, limit)
        shown = dict(seq=seq, kind=kind, actor=actor, summary=brief, call_id=call_id, status=status,
                     text=text[:TEXT_CHARS] if text is not None else None, card=None, at=at,
                     origin=origin(item, kind, actor, text))
        if kind == "user_message" and isinstance(item.get("images"), list) and item["images"]:
            shown["images"] = [dict(i) for i in item["images"]]   # 사진이 있는 메시지만(계약 **개발실 사진**)
        result.append((key, shown))
        last = seq
        if found is not None:
            last = seq + 1
            result.append((key + "/report",
                           dict(seq=last, kind="card", actor=actor, summary="report", call_id=None, status=None,
                                text=None, card={"kind": "report", "id": f"report_{last}", "data": found}, at=at,
                                origin=None)))
    return result


# ---- 응답 요청 ----

def questions(raw) -> list[dict]:
    """연결부의 응답 대기 요청 → 계약 questions 항목. id가 없거나 형식이 틀린 항목은 버린다."""
    result = []
    for item in raw if isinstance(raw, list) else []:
        if not isinstance(item, dict) or not isinstance(item.get("id"), str) or not item["id"]:
            continue
        kind = item.get("kind") if item.get("kind") in QUESTION_KINDS else "other"
        asked = []
        if kind == "question":
            for q in item.get("questions") or []:
                if not isinstance(q, dict) or not isinstance(q.get("question"), str):
                    continue
                options = [{"label": o["label"], "description": safe(o.get("description"), 1000)}
                           for o in q.get("options") or [] if isinstance(o, dict) and isinstance(o.get("label"), str)]
                asked.append({"question": q["question"], "header": safe(q.get("header"), 100),
                              "multi_select": _bool(q.get("multi_select")), "options": options})
        actions = [{"id": a["id"], "label": safe(a.get("label"), 100) or a["id"], "behavior": a["behavior"]}
                   for a in item.get("actions") or []
                   if isinstance(a, dict) and isinstance(a.get("id"), str) and a.get("behavior") in ("allow", "deny")]
        result.append({"id": item["id"], "kind": kind, "title": safe(item.get("title"), 300), "questions": asked,
                       "actions": actions})
    return result


# ---- 선택지 ----

def _options(value) -> list:
    return value if isinstance(value, list) else []


def _thinking(options) -> list[dict]:
    return [{"id": t["id"], "label": safe(t.get("label"), 100) or t["id"], "is_default": _bool(t.get("isDefault"))}
            for t in _options(options) if isinstance(t, dict) and isinstance(t.get("id"), str)]


def _models(value, *, review: bool = False) -> list[dict]:
    result = []
    for m in _options(value):
        if not isinstance(m, dict) or not isinstance(m.get("id"), str):
            continue
        item = {"id": m["id"], "label": safe(m.get("label"), 200) or m["id"],
                "is_default": _bool(m.get("isDefault")), "thinking": _thinking(m.get("thinkingOptions"))}
        if review:
            item["reason"] = line(m["reason"]) if isinstance(m.get("reason"), str) else None
        result.append(item)
    return result


def models(output) -> dict:
    """workflow.models 출력 → {models: [id, label, is_default, thinking], error}."""
    output = output if isinstance(output, dict) else {}
    items = _models(output.get("models"))
    error = output.get("error")
    return {"models": items, "error": line(error) if isinstance(error, str) else None}


def review_options(output) -> dict:
    """workflow.review-options 출력 → {providers: [provider, mode, reason, models]}."""
    output = output if isinstance(output, dict) else {}
    providers = []
    for p in _options(output.get("providers")):
        if not isinstance(p, dict) or p.get("provider") not in PROVIDERS:
            continue
        providers.append({"provider": p["provider"], "mode": safe(p.get("mode"), 40),
                          "reason": line(p["reason"]) if isinstance(p.get("reason"), str) else None,
                          "models": _models(p.get("models"), review=True)})
    return {"providers": providers}


# ---- 플러그인 푸시 ----

MANAGED_STATES = ("prepared", "running", "checking", "pushed", "failed", "unknown")


def managed(output) -> dict | None:
    """managedPush 원본의 확인 가능한 필드만 남긴다(대상 저장소 경로는 서버 내부 비교에만 쓴다). 플러그인이 보낼 주소(remoteUrl)는 지문만
    남기고, 없으면 null이다."""
    if not isinstance(output, dict) or not isinstance(output.get("id"), str) or type(output.get("epoch")) is not int:
        return None
    if output.get("state") not in MANAGED_STATES or not isinstance(output.get("targets"), list):
        return None
    targets = []
    for t in output["targets"]:
        if not isinstance(t, dict):
            return None
        targets.append(dict({k: t.get(k) for k in ("repository", "remote", "branch", "commit")},
                            address_sha256=remote.fingerprint(t.get("remoteUrl"))))
    return {"id": output["id"], "epoch": output["epoch"], "state": output["state"], "targets": targets}
