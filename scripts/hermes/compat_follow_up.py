"""check-compat.sh --follow-up 전용. 백그라운드 완료 뒤의 후속 답(계약 6절)을 임시 환경의 실제 게이트웨이에서 검사한다.

복사한 HEJO 플러그인의 제품 경로(`runtime.get_runtime()`: GatewayPool·GatewayRunner·Engine·Store)를 이 프로세스의 웹 서버(임의 루프백 포트)에
마운트하고, 앱처럼 REST로 보내고 SSE로 듣는다. 기록은 셋이며 서로 독립이다.
- 원본: 이 파일의 별도 WebSocket이 같은 세션을 구독해 받은 게이트웨이 이벤트(HEJO 코드를 거치지 않는다. F10에서만 글 하나를 끼워 넣는다)
- DB: 읽기 전용 연결로 짧게 훑은 전달 행과 처음 본 시각
- SSE·REST: 화면이 받는 메시지
시점은 가짜 모델(`fake_model_server.py --follow-up`)과 백그라운드 명령이 기다리는 신호 파일로 정한다. 모든 기다림에 상한이 있다.

일으키려던 일이 원본 이벤트에 없으면 결과와 무관하게 `FAIL … 조건 미발생`이다. 새 함수·열이 없는 옛 플러그인에서도 준비되고 결과로 실패한다.
출력에는 이름·상태·고정 표식만 쓴다(본문·식별자·경로 없음). 판정 함수 자체 시험은 `test_follow_up_compat.py`.
"""
from __future__ import annotations

import argparse
import ast
import asyncio
import json
import os
import re
import socket
import sqlite3
import subprocess
import sys
import threading
import time
import traceback
import urllib.request
from pathlib import Path

from check_compat import PLUGIN_PREFIX, Api, wait_until
from fake_model_server import follow_question

SCENES = {"F1": "뒤늦은 완료", "F2": "겹친 질문", "F3": "알림 합치기", "F4": "침묵", "F5": "재시작", "F6": "출력 무늬 알림",
          "F7": "겹친 질문의 보안 입력", "F8": "꺼진 사이 완료", "F9": "질문 중 재시작", "F10": "듣지 못한 허락"}
SECURE_TOOL = "hejo_secure_input"  # 도구와 툴셋의 이름이 같다
AUTO_KIND = "process_complete"
SILENT = "NO_REPLY"
MARK = re.compile(r"HEJO_F\d+_[A-Z]+|HEJO_FOLLOW_RESULT|\bNO_REPLY\b")
EMPLOYEE = "hejo-follow"
# F7 전용. 새로 채용한 직원의 프로필에는 HEJO 플러그인이 없어 보안 입력 도구도 없다. 플러그인이 설치된 임시 홈의 기본 프로필을 쓴다.
SECURE_EMPLOYEE = "default"
TURN_SECONDS = 90     # 내 질문 한 턴
NOTICE_SECONDS = 45   # 명령 종료 → 알림(Hermes가 5초마다 확인) → 자동 차례 끝
SHOW_SECONDS = 10     # 원본 완료 → HEJO 표시
SETTLE_SECONDS = 2    # 늦은 중복이 없는지 더 보는 시간
UNMET = "조건 미발생: "
F2_MARKS = ["HEJO_F2_SECOND", "HEJO_F2_THIRD"]
F2_MODEL = re.compile(r" POST /(?:v1/)?chat/completions scenario=(follow_f2b|follow_f2c|follow_f2_bundle|follow_f2_invalid) ")


class ProbeFailure(Exception):
    """정해진 사유만 전달한다. 외부 예외 메시지를 넣지 않는다."""


def marks(text):
    return MARK.findall(text) if isinstance(text, str) else []


# -- 판정(순수 함수) -------------------------------------------------------------------------------------------------
def turns(raw):
    """원본 이벤트를 접수별 차례로 묶는다(처음 나온 순서)."""
    table = {}
    for event in raw:
        key = event.get("admission_id")
        if not key or event["type"] not in ("message.start", "tool.start", "message.complete"):
            continue
        turn = table.setdefault(key, dict(id=key, kind=None, start=None, tool=None, secure=None, done=None, outcome=None,
                                          status=None, empty=True, marks=[]))
        if event["type"] == "message.start":
            turn["start"], turn["kind"] = event["at"], event.get("display_kind")
        elif event["type"] == "tool.start":
            turn["tool"] = turn["tool"] or event["at"]
            if event.get("secure"):
                turn["secure"] = turn["secure"] or event["at"]
        elif turn["done"] is None:
            turn.update(done=event["at"], outcome=event.get("outcome"), status=event.get("status"),
                        empty=event.get("empty", True), marks=event.get("marks") or [])
    return list(table.values())


def _auto(rec, mark=None):
    """끝까지 돈 백그라운드 완료 차례(표식이 있으면 그 답을 낸 것)."""
    return next((t for t in turns(rec["raw"]) if t["kind"] == AUTO_KIND and t["start"] and t["done"]
                 and (mark is None or mark in t["marks"])), None)


def automatic(raw):
    """원본의 대기 목록이 자동 차례라고 알린 접수. 출력 무늬 알림의 `message.start`에는 종류가 없어 이것으로 가린다."""
    return {key for event in raw for key in event.get("automation", ())}


def waiting(raw, automation, after, before=float("inf")):
    """두 시각 사이의 원본에서 Hermes 대기열에 알림(True)이나 질문(False)이 줄 서 있었는가."""
    return any(automation in e.get("queued", ()) and after < e["at"] < before for e in raw)


def joined(raw):
    """Hermes가 알림과 질문을 한 차례로 묶었으면(v1.0.7부터) 그 접수들. 이벤트에는 맨 앞 접수의 번호만 찍힌다."""
    for event in raw:
        together = {}
        for key, automation, generation in event.get("started", ()):
            together.setdefault(generation, {})[key] = automation
        for rows in together.values():
            if len(set(rows.values())) == 2:
                return set(rows)
    return set()


def _own(rec, mark):
    return next((t for t in turns(rec["raw"]) if t["kind"] is None and t["start"] and t["done"] and mark in t["marks"]), None)


def _agent(rec):
    return [m for m in rec["messages"] if m["author"] == "agent"]


def _answered(rec, delivery, *expected_marks):
    """내 질문의 전달이 자기 답으로 끝났는가. 어긋난 이유 또는 None."""
    row = rec["deliveries"].get(delivery)
    if row is None:
        return "전달 행이 없음"
    if row["state"] != "done" or row["error"]:
        return f"전달이 {row['state']}({row['error'] or '오류 없음'})"
    replies = [m for m in _agent(rec) if m["delivery"] == delivery]
    if len(replies) != 1 or replies[0]["state"] != "completed":
        return "완료된 답이 하나가 아님"
    if replies[0]["marks"] != list(expected_marks):
        return "다른 답이 붙음" if replies[0]["marks"] else "빈 답으로 닫힘"
    return None


def _followed(rec, mark, first):
    """자동 차례의 답이 후속 전달로 정확히 한 번 떴는가. 어긋난 이유 또는 None."""
    shown = [m for m in _agent(rec) if mark in m["marks"]]
    if len(shown) != 1:
        return "Hermes의 차례는 끝났으나 답이 뜨지 않음" if not shown else f"답이 {len(shown)}번 뜸"
    message = shown[0]
    if message["marks"] != [mark] or message["state"] != "completed":
        return f"답이 다른 답과 섞였거나 완료되지 않음({message['state']})"
    row = rec["deliveries"].get(message["delivery"]) or {}
    if message["delivery"] == first or row.get("follow_up_of") != first:
        return "답이 첫 전달을 가리키는 후속 전달에 있지 않음"
    completed = sum(1 for e in rec["sse"] if e["type"] == "message.completed" and e["message"] == message["id"])
    if completed != 1:
        return f"message.completed가 {completed}개"
    return None


def _count(rec, users, agents):
    have = len(rec["messages"]) - len(_agent(rec)), len(_agent(rec))
    return None if have == (users, agents) else f"메시지 수가 다름(내 글 {have[0]}/{users}, 답 {have[1]}/{agents})"


def _verdict(*reasons):
    found = [reason for reason in reasons if reason]
    return not found, "; ".join(found)


def judge_f1(rec):
    first = rec["sent"][0]
    own, auto = _own(rec, "HEJO_F1_FIRST"), _auto(rec, "HEJO_FOLLOW_RESULT")
    if not own or not auto or auto["start"] < own["done"]:
        return False, UNMET + "첫 답이 끝난 뒤 시작해 끝난 백그라운드 완료 차례가 없음"
    return _verdict(_answered(rec, first, "HEJO_F1_FIRST"), _followed(rec, "HEJO_FOLLOW_RESULT", first), _count(rec, 1, 2))


def judge_f2(rec):
    auto, times = _auto(rec, "HEJO_F2_AUTO"), rec["times"]
    if (not auto or not auto["tool"] or len(rec["sent"]) != 3 or "sent2" not in times or "sent3" not in times
            or not auto["start"] < times["sent2"] < times["sent3"] < auto["done"]):
        return False, UNMET + "도구를 부른 자동 차례가 도는 동안 질문 둘을 보내지 못함"
    first, second, third = rec["sent"]
    follow = [row for row in rec["deliveries"].values() if row["follow_up_of"] == first]
    late = None
    if not follow:
        late = "후속 전달 행이 없음"
    elif min(row["seen"] for row in follow) >= auto["tool"]:
        late = "후속 전달 행이 첫 tool.start보다 늦음"
    second_row = rec["deliveries"].get(second) or {}
    if second_row.get("steer_of") == third:
        return _verdict(_answered(rec, first, "HEJO_F2_FIRST"), _f2_batch(rec, auto, first, second, third),
                        _followed(rec, "HEJO_F2_AUTO", first), late, _count(rec, 3, 3))
    cancelled = any(t["outcome"] in ("cancelled", "steered") for t in turns(rec["raw"]))
    return _verdict(*(why and f"질문 {n}: {why}" for n, why in (
        (2, _answered(rec, second, "HEJO_F2_SECOND")), (3, _answered(rec, third, "HEJO_F2_THIRD")))),
        _answered(rec, first, "HEJO_F2_FIRST"),
        "취소되거나 합쳐진 접수가 있음" if cancelled else None,
        _followed(rec, "HEJO_F2_AUTO", first), late, _count(rec, 3, 4))


def _f2_batch(rec, auto, first, second, third):
    """Tie one Hermes turn and one visible reply to the two accepted user deliveries."""
    expected = (first, second, third)
    deliveries = rec["deliveries"]
    member, representative = deliveries[second], deliveries.get(third) or {}
    reply = representative.get("reply_message_id")
    admissions = rec.get("f2_admissions", [])
    admission = admissions[0][0] if len(admissions) == 1 else None
    original = turns(rec["raw"])
    own = _own(rec, "HEJO_F2_FIRST")
    after = [t for t in original if (t["start"] or t["done"] or 0) > auto["done"]]
    event_types = [e["type"] for e in rec["raw"] if e["admission_id"] == admission
                   and e["type"] in ("message.start", "message.complete")]
    accepted = (admission and own and own["done"] < auto["start"] and len(original) == 3
                and admissions == [(admission, third, [third])] and event_types == ["message.start", "message.complete"]
                and len(after) == 1 and after[0]["id"] == admission and after[0]["start"] and after[0]["done"]
                and auto["done"] < after[0]["start"] < after[0]["done"] and after[0]["marks"] == F2_MARKS
                and after[0]["outcome"] in (None, "completed") and after[0]["status"] in (None, "complete")
                and (after[0]["outcome"] == "completed" or after[0]["status"] == "complete")
                and not any(t["outcome"] in ("cancelled", "steered") for t in original))
    ledger = (reply and member.get("reply_message_id") == reply and member["state"] == "done" and not member["error"]
              and not representative.get("steer_of") and all(not (deliveries.get(key) or {}).get("follow_up_of") for key in expected)
              and len(deliveries) == 4 and rec.get("gone") == 0)
    messages = sorted(rec["messages"], key=lambda m: m["seq"])
    users = [m for m in messages if m["author"] == "user"]
    shown = [m for m in messages if m["id"] == reply and m["delivery"] == third]
    follow = [m for m in _agent(rec) if m["marks"] == ["HEJO_F2_AUTO"]]
    follow_row = (deliveries.get(follow[0]["delivery"]) or {}) if len(follow) == 1 else {}
    follow_bound = (len(follow) == 1 and follow_row.get("state") == "done" and not follow_row.get("error")
                    and follow_row.get("reply_message_id") == follow[0]["id"] and follow[0].get("flag") is True
                    and len(shown) == 1 and follow[0]["seq"] < shown[0]["seq"])
    ordered = ([m["id"] for m in users] == [(deliveries.get(key) or {}).get("message_id") for key in expected]
               and [m.get("question") for m in users] == ["f2", "f2b", "f2c"]
               and len(shown) == 1 and users[-1]["seq"] < shown[0]["seq"]
               and len({m["id"] for m in messages}) == len({m["seq"] for m in messages}) == len(messages))
    # 공유 말풍선은 하나지만 대표와 앞 전달은 각각 별도로 닫힌다.
    lifecycle = [(e["type"], e.get("delivery")) for e in rec["sse"]
                 if e["message"] == reply and e["type"] in ("message.created", "message.completed")]
    rendered = len(shown) == 1 and lifecycle == [
        ("message.created", None), ("message.completed", third), ("message.completed", second)]
    return _verdict(
        None if rec.get("f2_model") == ["follow_f2_bundle"] else "두 질문 본문이 순서대로 한 모델 요청에 한 번씩 들어갔다는 관측이 없음",
        None if accepted else "원본 묶음 접수와 대표 전달 또는 두 답 표식이 일치하지 않음",
        None if ledger else "묶음 전달이 대표 및 공유 답 ID와 일치하지 않음",
        _answered(rec, third, *F2_MARKS),
        None if follow_bound else "후속 답이 자기 답 ID와 상태에 결속되지 않음",
        None if ordered else "사용자 글 순서 또는 대표 답 위치가 다름",
        None if rendered else "대표 답 생성·완료 순서 또는 전달별 완료 횟수가 다름",
    )[1]


def f2_admissions(snapshot, user_deliveries):
    """Read submission binding from the public Hermes transcript without retaining text."""
    found = []
    for row in snapshot.get("messages") or ():
        meta = row.get("display_metadata") or {}
        if row.get("role") != "user" or meta.get("model_only"):
            continue
        submission = meta.get("submission_id")
        ids = meta.get("submission_ids", [submission])
        if submission in user_deliveries or (isinstance(ids, list) and any(key in user_deliveries for key in ids)):
            found.append((row.get("message_id"), submission, ids))
    return found


def judge_f3(rec):
    own, auto = _own(rec, "HEJO_F3_OWN"), _auto(rec, "HEJO_F3_RESULT")
    folded = [t for t in turns(rec["raw"]) if own and t["id"] != own["id"] and t["outcome"] == "cancelled" and t["empty"]
              and t["start"] is None and own["start"] < t["done"] < own["done"]]
    if not own or not auto or not folded:
        return False, UNMET + "내 차례가 도는 동안 다른 접수의 빈 취소 완료와 합쳐진 완료 차례가 없음"
    first = rec["sent"][0]
    closed = (rec["deliveries"].get(first) or {}).get("closed")
    early = closed is not None and closed < rec["times"]["released"]
    return _verdict("내 답이 나오기 전에 전달이 일찍 닫힘" if early else None, _answered(rec, first, "HEJO_F3_OWN"),
                    _followed(rec, "HEJO_F3_RESULT", first), _count(rec, 1, 2))


def judge_f4(rec):
    auto = _auto(rec)
    if not auto or not rec["silent_served"] or not (auto["empty"] or auto["marks"] == [SILENT]):
        return False, UNMET + "침묵 표식으로 끝난 백그라운드 완료 차례가 없음"
    first = rec["sent"][0]
    created = {e["message"] for e in rec["sse"] if e["type"] == "message.created"}
    return _verdict(_answered(rec, first, "HEJO_F4_FIRST"), _count(rec, 1, 1),
                    "후속 전달 행이 남음" if len(rec["deliveries"]) != 1 else None,
                    "화면에 새 메시지 이벤트가 나감" if len(created) > 2 else None)


def judge_f5(rec):
    first, auto = rec["sent"][0], _auto(rec, "HEJO_F5_RESULT")
    if not auto or "rebuilt" not in rec["times"] or auto["start"] < rec["times"]["rebuilt"]:
        return False, UNMET + "HEJO를 다시 만든 뒤 시작해 끝난 백그라운드 완료 차례가 없음"
    return _verdict(_answered(rec, first, "HEJO_F5_FIRST"), _followed(rec, "HEJO_F5_RESULT", first), _count(rec, 1, 2))


def judge_f7(rec):
    own, auto, together = _own(rec, "HEJO_F7_FIRST"), _auto(rec, "HEJO_F7_AUTO"), joined(rec["raw"])
    if together:  # 알림과 질문 2가 한 차례다. 답은 하나이고 질문 2의 것이다
        if not own or not any(t["id"] in together and t["start"] and t["start"] >= own["done"] and t["secure"] for t in turns(rec["raw"])):
            return False, UNMET + "질문 1 뒤의 묶인 차례에 보안 입력 도구의 tool.start가 없음"
    # 질문 1이 끝난 뒤에 시작한 자동 차례 동안 줄 선 질문은 질문 2뿐이다(질문 1의 옛 대기 상태는 그 전에만 있다)
    elif not own or not auto or auto["start"] < own["done"] or not waiting(rec["raw"], False, auto["start"], auto["done"]):
        return False, UNMET + "자동 차례가 도는 동안 질문 2가 Hermes 대기열에 없었음"
    # 이 세션에서 자동 차례 뒤에 도는 질문은 질문 2뿐이다
    elif not any(t["kind"] is None and t["start"] and t["start"] > auto["start"] and t["secure"] for t in turns(rec["raw"])):
        return False, UNMET + "질문 2의 접수로 찍힌 보안 입력 도구의 tool.start가 없음"
    first, second = rec["sent"]
    calls = rec["calls"]
    linked = None
    if len(calls) != 1:
        linked = f"보안 입력 연결 함수가 {len(calls)}회 불림"
    elif calls[0]["delivery"] != second:
        linked = "보안 입력 연결 함수가 질문 2가 아닌 전달로 불림"
    elif calls[0]["live"] is not True:
        linked = "보안 입력 연결 함수가 불릴 때 권한이 살아 있지 않음"
    second_answer = _answered(rec, second, "HEJO_F7_SECOND")
    return _verdict(linked, second_answer and f"질문 2: {second_answer}",
                    None if together else _followed(rec, "HEJO_F7_AUTO", first), _count(rec, 2, 2 if together else 3))


def judge_f6(rec):
    own, watch = _own(rec, "HEJO_F6_FIRST"), _own(rec, "HEJO_F6_WATCH") or _auto(rec, "HEJO_F6_WATCH")
    if not own or not watch or watch["start"] < own["done"] or watch["id"] not in automatic(rec["raw"]):
        return False, UNMET + "첫 답이 끝난 뒤 시작해 끝난 출력 무늬 알림의 자동 차례가 없음"
    first = rec["sent"][0]
    return _verdict(_answered(rec, first, "HEJO_F6_FIRST"), _followed(rec, "HEJO_F6_WATCH", first), _count(rec, 1, 2))


def judge_f8(rec):
    one, two, times = _auto(rec, "HEJO_F8_ONE"), _auto(rec, "HEJO_F8_TWO"), rec["times"]
    if (not one or not two or "down" not in times or "up" not in times
            or not times["down"] < one["start"] < one["done"] < two["start"] < two["done"] < times["up"]):
        return False, UNMET + "HEJO가 꺼진 사이 차례로 시작해 끝난 백그라운드 완료 차례 둘이 없음"
    if times.get("again", float("inf")) == float("inf"):
        return False, UNMET + "두 번째로 다시 켠 HEJO가 세션을 듣지 않음"
    first, answers = rec["sent"][0], ["HEJO_F8_ONE", "HEJO_F8_TWO"]
    order_shown = [mark for m in sorted(_agent(rec), key=lambda m: m["seq"]) for mark in m["marks"] if mark in answers]
    return _verdict(_answered(rec, first, "HEJO_F8_FIRST"),
                    None if rec["shown"] == answers else f"처음 다시 켠 뒤 뜬 답이 {len(rec['shown'])}개이거나 순서가 다름(기대 2개)",
                    *(why and f"답 {n}: {why}" for n, why in enumerate((_followed(rec, mark, first) for mark in answers), 1)),
                    "두 번째로 다시 켠 뒤 답의 순서가 다름" if len(order_shown) == 2 and order_shown != answers else None,
                    _count(rec, 1, 3))


def judge_f9(rec):
    """다시 켠 HEJO가 끊긴 질문을 같은 전달로 이어 들어, 원래 답 하나로 끝나고 후속 답은 없는가."""
    late, early, times = _own(rec, "HEJO_F9_RESULT"), _own(rec["also"], "HEJO_F9_DOWN"), rec["times"]
    if rec["left"] != ["running"] or rec["also"]["left"] != ["running"]:
        return False, UNMET + "HEJO가 내려간 뒤 두 질문의 전달이 running으로 남지 않음"
    if not late or "back" not in times or not late["start"] < times["down"] < times["back"] < late["done"]:
        return False, UNMET + "질문의 차례가 HEJO를 내리기 전에 시작해 다시 켠 뒤에 끝나지 않음"
    if not early or not early["start"] < times["down"] < early["done"] < times["up"]:
        return False, UNMET + "다른 질문의 차례가 HEJO가 꺼진 사이에 끝나지 않음"
    return _verdict(*(why and f"{name}: {why}" for name, part, mark in (
        ("다시 켠 뒤 끝난 질문", rec, "HEJO_F9_RESULT"), ("꺼진 사이 끝난 질문", rec["also"], "HEJO_F9_DOWN"))
        for why in (_answered(part, part["sent"][0], mark), _count(part, 1, 1))))


def judge_f10(rec):
    first, times = rec["sent"][0], rec["times"]
    asks = [e for e in rec["raw"] if e["type"] == "approval.request"]
    auto = next((t for t in turns(rec["raw"]) if t["kind"] == AUTO_KIND and t["start"]
                 and asks and t["id"] == asks[0]["admission_id"]), None)
    if (len(asks) != 1 or not auto or "up" not in times
            or not times["down"] < auto["start"] < asks[0]["at"] < times["up"]):
        return False, UNMET + f"HEJO가 꺼진 사이 자동 차례가 낸 허락 요청이 하나가 아님(허락 요청 {len(asks)}개)"
    answered = _answered(rec, first, "HEJO_F10_FIRST")
    if not rec["pending"]:
        return _verdict(answered, "HEJO를 켠 뒤 허락이 대기 목록에 뜨지 않음", _count(rec, 1, 2))
    told = sum(1 for e in rec["sse"] if e["type"] == "approval.requested")
    follow = (rec["deliveries"].get(rec["pending"][0]["delivery"]) or {}).get("follow_up_of") == first
    return _verdict(answered, f"대기 목록에 허락이 {len(rec['pending'])}개" if len(rec["pending"]) != 1 else None,
                    f"approval.requested가 {told}개" if told != 1 else None,
                    None if follow else "허락이 첫 전달을 가리키는 후속 전달에 있지 않음",
                    f"거절이 받아들여지지 않음(HTTP {rec['denied']})" if rec["denied"] != 200 else None,
                    "거절한 뒤 자동 차례가 끝나지 않음" if not auto["done"] else _followed(rec, "HEJO_F10_RESULT", first),
                    "답한 허락이 대기 목록에 남음" if rec["pending_left"] else None, _count(rec, 1, 2))


JUDGES = {"F1": judge_f1, "F2": judge_f2, "F3": judge_f3, "F4": judge_f4, "F5": judge_f5, "F6": judge_f6, "F7": judge_f7,
          "F8": judge_f8, "F9": judge_f9, "F10": judge_f10}


def judge_flag(recs):
    """모든 장면의 메시지에서 `follow_up: true`가 후속 답에만 있는가. 장면 판정과 따로 두어 어느 쪽이 어긋났는지 보이게 한다."""
    marked, bare, extra = 0, 0, 0
    for rec in recs:
        for m in rec["messages"]:
            if (rec["deliveries"].get(m["delivery"]) or {}).get("follow_up_of"):
                marked, bare = marked + (m.get("flag") is True), bare + (m.get("flag") is not True)
            else:
                extra += "flag" in m
    if not marked + bare:
        return False, UNMET + "후속 답이 하나도 뜨지 않음"
    return _verdict(f"후속 답 {marked + bare}개 중 {bare}개에 follow_up: true가 없음" if bare else None,
                    f"다른 메시지 {extra}개에 follow_up 키가 있음" if extra else None)


def order(raw):
    """접수를 a1, a2…로 바꾼 시작·첫 도구·허락 요청·완료 순서. 식별자와 본문은 담지 않는다."""
    names, rows, tools, auto = {}, [], set(), automatic(raw)  # tools: 이미 적은 (접수, 보안 입력 도구인가)
    for event in raw:
        key = event.get("admission_id")
        if not key or event["type"] not in ("message.start", "tool.start", "approval.request", "message.complete"):
            continue
        name = names.setdefault(key, f"a{len(names) + 1}")
        if event["type"] == "message.start":
            rows.append(f"{name}:start({event.get('display_kind') or ('종류 없는 자동 차례' if key in auto else '-')})")
        elif event["type"] == "approval.request":
            rows.append(f"{name}:approval")
        elif event["type"] == "message.complete":
            state = event.get("outcome") or event.get("status") or "-"
            rows.append(f"{name}:complete({state}{',빈 글' if event.get('empty', True) else ''})")
        elif (key, bool(event.get("secure"))) not in tools:
            tools.add((key, bool(event.get("secure"))))
            rows.append(f"{name}:tool" + ("(보안 입력)" if event.get("secure") else ""))
    return " ".join(rows) or "(없음)"


# -- 침묵 목록 ------------------------------------------------------------------------------------------------------
def literal_names(path, name):
    """소스의 `이름 = frozenset({...})`(또는 집합·튜플·목록)을 import 없이 읽는다. 없으면 None."""
    try:
        tree = ast.parse(path.read_text(encoding="utf-8"))
    except (OSError, SyntaxError):
        return None
    for node in tree.body:
        targets = node.targets if isinstance(node, ast.Assign) else [node.target] if isinstance(node, ast.AnnAssign) else []
        if not any(isinstance(t, ast.Name) and t.id == name for t in targets):
            continue
        value = node.value
        if isinstance(value, ast.Call) and len(value.args) == 1:
            value = value.args[0]
        try:
            return frozenset(ast.literal_eval(value))
        except (ValueError, TypeError):
            return None
    return None


def compare_silence(hermes, hejo):
    if not hermes:
        return False, "후보 Hermes에서 목록을 읽지 못함"
    if not hejo:
        return False, "HEJO에 침묵 목록이 없음"
    if hermes != hejo:
        return False, f"목록이 다름(Hermes에만 {len(hermes - hejo)}개, HEJO에만 {len(hejo - hermes)}개)"
    return True, ""


# -- 관측 ----------------------------------------------------------------------------------------------------------
def trim(params, at):
    """원본 이벤트에서 판정에 쓰는 값만 남긴다. 글은 고정 표식과 빈 글 여부만 본다."""
    payload = params.get("payload") if isinstance(params.get("payload"), dict) else {}
    text = payload.get("text")
    event = {"at": at, "type": str(params.get("type")), "seq": params.get("seq"), "epoch": params.get("replay_epoch"),
             "admission_id": params.get("admission_id") or payload.get("admission_id"), "outcome": payload.get("outcome"),
             "status": payload.get("status"), "display_kind": payload.get("display_kind"),
             "generation": params.get("execution_generation"),
             "empty": not (isinstance(text, str) and text.strip()), "marks": marks(text)}
    if event["type"] == "tool.start":
        event["secure"] = payload.get("name") == SECURE_TOOL
    if isinstance(payload.get("pending"), list):
        rows = [row for row in payload["pending"] if isinstance(row, dict)]
        event["queued"] = [bool(row.get("automation")) for row in rows if row.get("status") == "queued"]
        event["automation"] = [row.get("admission_id") for row in rows if row.get("automation") and row.get("admission_id")]
        event["started"] = [(row.get("admission_id"), bool(row.get("automation")), row.get("execution_generation"))
                            for row in rows if row.get("status") == "started" and not row.get("steering")]
    return event


def in_order(events):
    """발생 순서(`seq`). 재생분은 실시간분보다 늦게 받을 수 있다. 순번이 새로 시작한 구간(epoch)은 처음 받은 순서로 잇는다."""
    epochs = {}
    for event in events:
        epochs.setdefault(event["epoch"], len(epochs))
    return sorted(events, key=lambda e: (epochs[e["epoch"]], e["seq"] or 0))


class Observer:
    """HEJO와 별도로 붙는 두 번째 뷰어. 자기 스레드에서 받은 시각을 적는다."""

    def __init__(self, home):
        from hermes_cli.chat_launch import hermes_command
        from websockets.sync.client import connect

        attach = subprocess.run(hermes_command(["gateway", "attach", "--json"]), env=dict(os.environ, HERMES_HOME=str(home)),
                                capture_output=True, text=True, timeout=60)
        if attach.returncode:
            raise ProbeFailure("관측 연결 실패")
        info = json.loads(attach.stdout.strip().splitlines()[-1])
        self.ws = connect(info["url"], subprotocols=info["protocols"], open_timeout=20, max_size=None)
        self.lock, self.changed = threading.Lock(), threading.Condition()
        self.replies, self.events, self.seen, self.rid = {}, {}, set(), 0
        threading.Thread(target=self._read, daemon=True).start()

    def _read(self):
        try:
            for frame in self.ws:
                at, data = time.monotonic(), json.loads(frame)
                if data.get("method") == "event":
                    self._keep(data.get("params") or {}, at)
                elif "id" in data and "method" not in data:
                    with self.changed:
                        self.replies[data["id"]] = data
                        self.changed.notify_all()
        except Exception:  # noqa: BLE001 - 끊기면 조건 미발생으로 드러난다
            pass

    def _keep(self, params, at):
        session = params.get("session_id")
        key = (session, params.get("replay_epoch"), params.get("seq"))
        with self.changed:
            if not session or key in self.seen:
                return
            self.seen.add(key)
            self.events.setdefault(session, []).append(trim(params, at))

    def call(self, method, **params):
        with self.lock:
            self.rid += 1
            rid = self.rid
            self.ws.send(json.dumps(dict(jsonrpc="2.0", id=rid, method=method, params=params)))
        with self.changed:
            if not self.changed.wait_for(lambda: rid in self.replies, 30):
                raise ProbeFailure("관측 응답 없음")
            reply = self.replies.pop(rid)
        if "error" in reply:
            raise ProbeFailure("관측 요청 거절 " + method)
        return reply.get("result") or {}

    def watch(self, stored):
        """구독한 뒤 처음부터 재생해, 구독 전에 지나간 이벤트도 채운다. 이벤트에 쓰이는 세션 id를 돌려준다."""
        at = time.monotonic()  # 재생분은 구독보다 앞선 일이다
        snapshot = self.call("session.resume", session_id=stored, omit_messages=True)
        session = snapshot.get("session_id") or stored
        since = self.call("session.events.since", session_id=session, last_sequence=0, replay_epoch=snapshot.get("replay_epoch"))
        for params in since.get("events") or []:
            self._keep(params, at)
        return session

    def raw(self, session):
        with self.changed:
            return in_order(self.events.get(session, []))


class Ledger:
    """HEJO DB의 전달 행을 읽기 전용으로 훑어 처음 본 시각과 닫힌 시각을 적는다."""

    def __init__(self, path):
        self.path, self.rows, self.lock, self.stop = path, {}, threading.Lock(), threading.Event()
        threading.Thread(target=self._poll, daemon=True).start()

    def _open(self):
        db = sqlite3.connect(self.path.resolve().as_uri() + "?mode=ro", uri=True, timeout=1)
        db.row_factory = sqlite3.Row
        return db

    def _poll(self):
        db = None
        while not self.stop.wait(0.005):
            try:
                db = db or self._open()
                found, at = db.execute("SELECT * FROM deliveries").fetchall(), time.monotonic()
            except (sqlite3.Error, OSError):
                db = None
                continue
            with self.lock:
                for row in found:
                    have = self.rows.setdefault(row["id"], {"seen": at, "closed": None})
                    # 옛 플러그인에는 follow_up_of 열이 없다
                    have.update(topic=row["topic_id"], state=row["state"], error=row["error_code"], gone=False,
                                message_id=row["message_id"], reply_message_id=row["reply_message_id"],
                                steer_of=row["steer_of"] if "steer_of" in row.keys() else None,
                                follow_up_of=row["follow_up_of"] if "follow_up_of" in row.keys() else None)
                    if have["closed"] is None and row["state"] in ("done", "failed"):
                        have["closed"] = at
                for key in self.rows.keys() - {row["id"] for row in found}:
                    self.rows[key]["gone"] = True

    def topic(self, topic, *, gone=False):
        with self.lock:
            return {key: dict(row) for key, row in self.rows.items() if row["topic"] == topic and row["gone"] == gone}

    def session(self, topic):
        try:
            db = self._open()
            try:
                row = db.execute("SELECT hermes_session_id FROM topic_sessions WHERE topic_id = ?", (topic,)).fetchone()
            finally:
                db.close()
        except (sqlite3.Error, OSError):
            return None
        return row[0] if row else None


class Hejo:
    """복사한 플러그인의 API를 띄운 웹 서버와 SSE를 듣는 화면. `restart()`는 HEJO 실행 환경만 닫고 다시 만든다.
    `crash()`는 갑자기 죽은 것처럼 내리고 `start()`는 내린 것을 다시 켠다."""

    def __init__(self):
        self.api = Api("http://127.0.0.1:0", "")
        self.events, self.lock, self.last, self.closing = [], threading.Lock(), None, False
        self._start()
        threading.Thread(target=self._listen, daemon=True).start()

    def _start(self):
        import uvicorn
        from fastapi import FastAPI
        from hejo_app.api import router

        app = FastAPI()
        app.include_router(router, prefix=PLUGIN_PREFIX)
        sock = socket.socket()
        sock.bind(("127.0.0.1", 0))
        while sock.getsockname()[1] == 9119:
            sock = socket.socket()
            sock.bind(("127.0.0.1", 0))
        self.server = uvicorn.Server(uvicorn.Config(app, log_level="critical", lifespan="off", timeout_graceful_shutdown=2))

        async def serve():
            self.loop = asyncio.get_running_loop()
            await self.server.serve(sockets=[sock])

        self.thread = threading.Thread(target=lambda: asyncio.run(serve()), daemon=True)
        self.thread.start()
        self.api.base = f"http://127.0.0.1:{sock.getsockname()[1]}"
        if not wait_until(lambda: self.api.call("GET", "/health")[0] == 200, 60):
            raise ProbeFailure("HEJO 웹 서버 준비 실패")

    def stop(self):
        from hejo_app import runtime

        current = runtime.get_runtime()
        asyncio.run_coroutine_threadsafe(current.shutdown(), self.loop).result(60)
        current.runner.pool.close()
        self._stop_server()

    def _stop_server(self):
        from hejo_app import runtime

        runtime.reset()
        self.server.should_exit = True
        self.thread.join(20)
        if self.thread.is_alive():
            raise ProbeFailure("HEJO 웹 서버 종료 실패")

    def crash(self):
        """DB와 Hermes 연결을 먼저 끊는다. 그 뒤의 정리는 아무것도 쓰거나 보내지 못해, 끝내지 못한 전달이 `running`으로 남는다.
        이어지는 `shutdown()`은 이 프로세스에 남은 작업과 포트를 거둘 뿐이고 닫힌 DB 때문에 실패해도 된다."""
        from hejo_app import runtime

        current = runtime.get_runtime()
        current.store.close()
        current.runner.pool.close()
        try:
            asyncio.run_coroutine_threadsafe(current.shutdown(), self.loop).result(30)
        except Exception:  # noqa: BLE001 - 죽은 프로세스는 정리를 마치지 못한다
            pass
        self._stop_server()

    def start(self):
        from hejo_app import runtime

        if getattr(runtime, "_current", None) is not None:
            raise ProbeFailure("내린 HEJO가 꺼진 사이 다시 만들어짐")
        self._start()

    def restart(self):
        self.stop()
        self._start()

    def subscribed(self, session):
        """다시 만든 HEJO가 그 세션을 듣기 시작했는가(신호를 놓는 시점을 정하는 데만 쓰고 판정에는 쓰지 않는다)."""
        from hejo_app import runtime

        conns = list(getattr(runtime.get_runtime().runner.pool, "_conns", {}).values())
        return any(getattr(conn.sessions.get(session), "subscribed", False) for conn in conns)

    def _listen(self):
        while not self.closing:
            url = self.api.base + PLUGIN_PREFIX + "/events" + (f"?since={self.last}" if self.last else "")
            try:
                with urllib.request.urlopen(url, timeout=60) as stream:
                    self._events(stream)
            except (OSError, ValueError):
                pass
            time.sleep(0.1)

    def _events(self, stream):
        event = {}
        for line in stream:
            key, _, value = line.decode("utf-8").rstrip("\n").partition(": ")
            if key in ("id", "event", "data"):
                event[key] = value
            elif not key and event:
                data = json.loads(event.get("data") or "{}")
                self.last = event.get("id") or self.last
                message = data.get("message") or {}
                with self.lock:
                    self.events.append({"type": event.get("event"),
                                        "delivery": (data.get("delivery") or {}).get("id") if event.get("event") == "message.completed" else None,
                                        "topic": data.get("topic_id") or (data.get("pending") or {}).get("topic_id"),
                                        "message": message.get("id") or data.get("message_id")})
                event = {}

    def sse(self, topic):
        with self.lock:
            return [e for e in self.events if e["topic"] == topic]


# -- 장면 ----------------------------------------------------------------------------------------------------------
class Probe:
    def __init__(self, args):
        self.args = args
        self.hejo = Hejo()
        self.ledger = Ledger(args.home / "hejo_app/hejo.db")
        self.post("/hire", {"template": "developer", "name": EMPLOYEE, "display_name": "시험 직원"})
        work = args.work / "follow-up"
        work.mkdir(parents=True, exist_ok=True)
        self.project = self.post("/projects", {"name": "후속 답 검사", "members": [EMPLOYEE], "lead": EMPLOYEE,
                                               "workspace_path": str(work)})["id"]
        self.observer = Observer(args.home / "profiles" / EMPLOYEE)

    def post(self, path, body):
        status, data = self.hejo.api.call("POST", path, body)
        if status != 201:
            raise ProbeFailure(f"HEJO 요청 실패(HTTP {status})")
        return data

    def go(self, name):
        (self.args.signals / f"{name}.go").touch()

    def held(self, name):
        return wait_until(lambda: (self.args.signals / f"{name}.held").exists(), TURN_SECONDS, 0.05)

    def begin(self, name, employee=EMPLOYEE, project=None, observer=None):
        """새 주제에서 질문을 보내고 그 세션의 원본 이벤트를 듣는다."""
        observer = observer or self.observer
        started = self.post(f"/projects/{project or self.project}/topics/start", {"text": follow_question(name), "to": [employee]})
        topic = started["topic"]["id"]
        stored = wait_until(lambda: self.ledger.session(topic), 60, 0.05)
        if not stored:
            raise ProbeFailure("세션 생성 미확인")
        return {"topic": topic, "stored": stored, "session": observer.watch(stored), "employee": employee, "observer": observer,
                "sent": [started["deliveries"][0]["id"]], "times": {}}

    def ask(self, rec, name):
        sent = self.post(f"/topics/{rec['topic']}/messages", {"text": follow_question(name), "to": [rec["employee"]]})
        rec["sent"].append(sent["deliveries"][0]["id"])
        return time.monotonic()

    def raw(self, rec, check, seconds, interval=0.05):
        return wait_until(lambda: check(rec["observer"].raw(rec["session"])), seconds, interval)

    def closed(self, rec, delivery, seconds=TURN_SECONDS):
        return wait_until(lambda: (self.ledger.topic(rec["topic"]).get(delivery) or {}).get("closed"), seconds, 0.05)

    def first_answer(self, rec, mark):
        """첫 답이 원본과 HEJO 양쪽에서 끝날 때까지 기다린다."""
        self.raw(rec, lambda raw: _own({"raw": raw}, mark), TURN_SECONDS)
        self.closed(rec, rec["sent"][0], SHOW_SECONDS)

    def auto_done(self, rec, mark=None):
        return self.raw(rec, lambda raw: _auto({"raw": raw}, mark), NOTICE_SECONDS)

    def read(self, rec):
        status, page = self.hejo.api.call("GET", f"/topics/{rec['topic']}/messages", query={"limit": "50"})
        if status != 200:
            raise ProbeFailure(f"메시지 조회 실패(HTTP {status})")
        # flag는 `follow_up` 키가 있을 때만 둔다. 옛 플러그인에는 키가 없다
        rec["messages"] = [{"id": m["id"], "seq": m["seq"], "author": m["author_kind"], "delivery": m["delivery_id"],
                            "state": m["state"], "marks": marks(m["text"]),
                            **({"flag": m["follow_up"]} if "follow_up" in m else {})} for m in page["items"]]
        if "f2_admissions" in rec:
            known = {follow_question(name): name for name in ("f2", "f2b", "f2c")}
            for row, message in zip(rec["messages"], page["items"]):
                if row["author"] == "user":
                    row["question"] = known.get(message["text"])
        if "pending" in rec:
            rec["pending_left"] = len(self.approvals(rec))
        if "also" in rec:
            self.read(rec["also"])
        rec["deliveries"], rec["gone"] = self.ledger.topic(rec["topic"]), len(self.ledger.topic(rec["topic"], gone=True))
        rec["sse"], rec["raw"] = self.hejo.sse(rec["topic"]), rec["observer"].raw(rec["session"])
        model_log = self.args.model_log.read_text(encoding="utf-8")
        rec["silent_served"] = " scenario=follow_f4_auto " in model_log
        if "f2_admissions" in rec:
            rec["f2_model"] = F2_MODEL.findall(model_log)
        return rec

    def approvals(self, rec):
        """화면이 보는 그 주제의 허락 대기 목록."""
        status, page = self.hejo.api.call("GET", "/pending", query={"topic_id": rec["topic"], "kind": "approval"})
        if status != 200:
            raise ProbeFailure(f"대기 목록 조회 실패(HTTP {status})")
        return [{"id": item["id"], "delivery": item["delivery_id"]} for item in page["items"]]

    def down(self, *recs):
        """HEJO를 갑자기 내리고, 그때 DB에 남은 전달 상태를 적는다."""
        self.hejo.crash()
        time.sleep(0.2)  # DB를 훑는 스레드가 마지막 상태를 본다
        for rec in recs:
            rec["left"] = [row["state"] for row in self.ledger.topic(rec["topic"]).values()]
            rec["times"]["down"] = time.monotonic()

    def up(self, *recs):
        """HEJO를 다시 켜고 세션을 듣기 시작할 때까지 기다린다. up은 켜기 직전, back은 듣기 시작한 뒤다."""
        at = time.monotonic()
        self.hejo.start()
        heard = [wait_until(lambda: self.hejo.subscribed(rec["stored"]), SHOW_SECONDS, 0.05) for rec in recs]
        for rec, found in zip(recs, heard):
            rec["times"].update(up=at, back=time.monotonic() if found else float("inf"))
            rec["note"] = "다시 켠 HEJO가 질문 없이 세션을 " + ("들음" if found else "듣지 않음")

    def settle(self, scene, rec):
        """화면이 통과 모양이 되거나 상한이 지난 뒤, 늦은 중복까지 조금 더 보고 마지막 기록을 돌려준다."""
        wait_until(lambda: JUDGES[scene](self.read(rec))[0], SHOW_SECONDS, 0.2)
        time.sleep(SETTLE_SECONDS)
        return self.read(rec)

    def f1(self):
        rec = self.begin("f1")
        self.first_answer(rec, "HEJO_F1_FIRST")
        self.go("f1")
        self.auto_done(rec, "HEJO_FOLLOW_RESULT")
        return rec

    def f2(self):
        rec = self.begin("f2")
        self.first_answer(rec, "HEJO_F2_FIRST")
        self.go("f2")
        if self.held("f2-auto"):  # 자동 차례가 도구를 부른 뒤 두 번째 모델 응답에서 멈춰 있다
            before = time.monotonic()
            rec["times"]["sent2"] = self.ask(rec, "f2b")
            rec["times"]["sent3"] = self.ask(rec, "f2c")
            # 자동 차례가 먼저 시작했으면 HEJO가 질문을 자기 대기열에 둔다. 관측만 한다(Hermes 대기열의 겹침은 F7이 맡는다).
            queued = self.raw(rec, lambda raw: waiting(raw, False, before), 3)
            rec["note"] = "질문 2가 자동 차례 뒤 Hermes 대기열에 " + ("있었음" if queued else "없었음(HEJO가 붙잡음)")
        self.go("f2-auto")
        self.auto_done(rec, "HEJO_F2_AUTO")
        for delivery in rec["sent"][1:]:
            self.closed(rec, delivery)
        if len(rec["sent"]) == 3:
            second, third = rec["sent"][1:]
            row = self.ledger.topic(rec["topic"]).get(second) or {}
            if row.get("steer_of") == third:
                snapshot = rec["observer"].call("session.resume", session_id=rec["session"], omit_messages=False)
                rec["f2_admissions"] = f2_admissions(snapshot, (second, third))
        return rec

    def f3(self):
        rec = self.begin("f3")
        if self.held("f3-turn"):  # 내 차례가 명령 둘을 띄우고 마지막 모델 응답에서 멈춰 있다
            self.go("f3a")
            self.raw(rec, lambda raw: any(True in e.get("queued", ()) for e in raw), NOTICE_SECONDS)
            self.go("f3b")
            if self.raw(rec, lambda raw: any(e["outcome"] == "cancelled" for e in raw), NOTICE_SECONDS):
                self.closed(rec, rec["sent"][0], 3)  # 빈 완료로 일찍 닫히는 결함이면 여기서 닫힌다
        rec["times"]["released"] = time.monotonic()
        self.go("f3-turn")
        self.auto_done(rec, "HEJO_F3_RESULT")
        self.closed(rec, rec["sent"][0], SHOW_SECONDS)
        return rec

    def f4(self):
        rec = self.begin("f4")
        self.first_answer(rec, "HEJO_F4_FIRST")
        self.go("f4")
        self.auto_done(rec)
        return rec

    def f5(self):
        rec = self.begin("f5")
        self.first_answer(rec, "HEJO_F5_FIRST")
        self.hejo.restart()
        rec["times"]["rebuilt"] = time.monotonic()
        heard = wait_until(lambda: self.hejo.subscribed(rec["stored"]), SHOW_SECONDS, 0.1)
        rec["note"] = "다시 만든 HEJO가 질문 없이 세션을 " + ("들음" if heard else "듣지 않음")
        self.go("f5")
        self.auto_done(rec, "HEJO_F5_RESULT")
        return rec

    def secure_toolset(self):
        """보안 입력 툴셋이 그 직원에게 켜져 있는가(관측만 한다)."""
        status, agent = self.hejo.api.call("GET", f"/agents/{SECURE_EMPLOYEE}")
        found = [t["enabled"] for t in (agent or {}).get("toolsets") or [] if t["name"] == SECURE_TOOL] if status == 200 else []
        return "목록에 없음" if not found else "켜짐" if found[0] else "꺼짐"

    def f7(self):
        from hejo_app import runtime

        toolset = self.secure_toolset()
        work = self.args.work / "follow-up-secure"
        work.mkdir(exist_ok=True)
        project = self.post("/projects", {"name": "보안 입력 검사", "members": [SECURE_EMPLOYEE], "lead": SECURE_EMPLOYEE,
                                          "workspace_path": str(work)})["id"]
        # F5가 실행 환경을 다시 만들므로 지금의 러너를 감싼다. 러너는 턴을 시작할 때 연결 함수를 읽는다.
        runner, calls = runtime.get_runtime().runner, []
        original = runner.secure_input_listener
        if original is None:
            raise ProbeFailure("HEJO에 보안 입력 연결 함수가 없음")

        def recorder(_profile, _session, delivery, _args, _binding, live):
            calls.append({"delivery": delivery, "live": live()})  # None을 돌려 실제 연결과 입력 화면을 만들지 않는다

        rec = self.begin("f7", SECURE_EMPLOYEE, project, Observer(self.args.home))
        rec["calls"] = calls
        runner.secure_input_listener = recorder
        try:
            # 자동 차례가 먼저 시작하면 후속 전달이 세션 잠금을 잡아 질문 2가 HEJO에서 기다린다. 그래서 질문 1이 도는 동안
            # 알림을 Hermes에, 질문 2를 HEJO 잠금에 줄 세운다. 질문 1을 놓으면 질문 2가 자동 차례 뒤의 Hermes 대기열로 간다.
            if self.held("f7-turn"):
                self.go("f7")
                if self.raw(rec, lambda raw: waiting(raw, True, 0), NOTICE_SECONDS):
                    self.ask(rec, "f7b")
            released = time.monotonic()
            self.go("f7-turn")
            # 질문 2가 자동 차례의 시작보다 먼저 줄을 서면 Hermes가 둘을 한 차례로 묶는다(v1.0.7부터). 그때는 멈춰 둔 자동 차례가 없다.
            apart = self.args.signals / "f7-auto.held"
            if len(rec["sent"]) == 2 and self.raw(rec, lambda raw: apart.exists() or joined(raw), TURN_SECONDS) and apart.exists():
                self.raw(rec, lambda raw: waiting(raw, False, released), SHOW_SECONDS)
            self.go("f7-auto")
            if not joined(rec["observer"].raw(rec["session"])):
                self.auto_done(rec, "HEJO_F7_AUTO")
            for delivery in rec["sent"][1:]:
                self.closed(rec, delivery)
        finally:
            runner.secure_input_listener = original
        ways = set(re.findall(r" scenario=follow_f7b_(direct|bridged|hidden) ", self.args.model_log.read_text(encoding="utf-8")))
        shown = {"direct": "직접 보임", "bridged": "tool_call 대행", "hidden": "보이지 않음"}
        rec["note"] = (f"보안 입력 툴셋 {toolset}, 부른 방식 " + (",".join(shown[way] for way in sorted(ways)) or "부르지 않음")
                       + ", 알림과 질문 2 " + ("한 차례로 묶임" if joined(rec["observer"].raw(rec["session"])) else "따로"))
        return rec

    def f6(self):
        rec = self.begin("f6")
        self.first_answer(rec, "HEJO_F6_FIRST")
        self.go("f6")
        self.raw(rec, lambda raw: any("HEJO_F6_WATCH" in t["marks"] for t in turns(raw)), NOTICE_SECONDS)
        return rec

    def f8(self):
        rec = self.begin("f8")
        self.first_answer(rec, "HEJO_F8_FIRST")
        self.down(rec)
        for name, mark in (("f8a", "HEJO_F8_ONE"), ("f8b", "HEJO_F8_TWO")):
            self.go(name)
            self.auto_done(rec, mark)
        self.up(rec)

        def shown():
            found = sorted(self.read(rec)["messages"], key=lambda m: m["seq"])
            rec["shown"] = [mark for m in found for mark in m["marks"] if mark in ("HEJO_F8_ONE", "HEJO_F8_TWO")]
            return len(rec["shown"]) >= 2

        wait_until(shown, SHOW_SECONDS, 0.2)
        first = dict(rec["times"])  # 판정은 처음 내리고 켠 시각으로 한다
        self.down(rec)
        self.up(rec)
        rec["times"] = {**first, "again": rec["times"]["back"]}
        return rec

    def f9(self):
        rec = self.begin("f9")
        rec["also"] = also = self.begin("f9x")
        if self.held("f9-turn") and self.held("f9x-turn"):  # 두 질문의 차례가 모델 응답에서 멈춰 있다
            self.down(rec, also)
            self.go("f9x-turn")
            self.raw(also, lambda raw: _own({"raw": raw}, "HEJO_F9_DOWN"), SHOW_SECONDS)
            self.up(rec, also)
        else:
            rec["left"] = also["left"] = []
        self.go("f9-turn")
        self.raw(rec, lambda raw: _own({"raw": raw}, "HEJO_F9_RESULT"), SHOW_SECONDS)
        return rec

    def f10(self):
        """알림이 시작한 차례의 위험한 명령은 Hermes가 묻지 않고 막는다(`approvals.unattended_mode`). 사용자의 글이 끼어들면
        사람이 있는 차례가 되어 허락을 묻는다. 그래서 다른 화면에서 끼워 넣은 것처럼 원본 연결로 글을 넣는다."""
        rec = self.begin("f10")
        rec.update(pending=[], denied=None)
        self.first_answer(rec, "HEJO_F10_FIRST")
        self.observer.call("client.capabilities", server_requests=True)
        self.down(rec)
        self.go("f10")
        steered = "못 함"
        if self.held("f10-auto"):  # 자동 차례가 첫 모델 응답에서 멈춰 있다
            started = self.raw(rec, lambda raw: next((e for e in raw if e["type"] == "message.start"
                                                      and e["display_kind"] == AUTO_KIND), None), SHOW_SECONDS)
            if started:
                reply = self.observer.call("session.steer", session_id=rec["session"], text="시험 끼워 넣기 [[follow:f10b]]",
                                           execution_generation=started["generation"])
                steered = "받아들여짐" if reply.get("status") == "queued" else "거절됨"
        self.go("f10-auto")
        self.raw(rec, lambda raw: any(e["type"] == "approval.request" for e in raw), SHOW_SECONDS)
        self.up(rec)
        rec["note"] += f", 끼워 넣기 {steered}"
        rec["pending"] = wait_until(lambda: self.approvals(rec), SHOW_SECONDS, 0.1) or []
        if rec["pending"]:
            time.sleep(1)  # 같은 허락이 한 번 더 뜨지 않는지 본다
            rec["pending"] = self.approvals(rec) or rec["pending"]
            rec["denied"] = self.hejo.api.call("POST", f"/pending/{rec['pending'][0]['id']}/respond", {"choice": "deny"})[0]
            self.auto_done(rec, "HEJO_F10_RESULT")
        return rec


def failure(exc):
    """예외를 고정 사유와 이 파일의 줄 번호로만 옮긴다."""
    lines = [str(f.lineno) for f in traceback.extract_tb(exc.__traceback__) if Path(f.filename) == Path(__file__)]
    return (str(exc) if isinstance(exc, ProbeFailure) else type(exc).__name__) + " 위치 " + "/".join(lines)


def say(line):
    print("OBSERVED follow-up " + line, flush=True)


def report(name, ok, reason=""):
    print(f"{'PASS' if ok else 'FAIL'} follow-up {name}" + (f": {reason}" if not ok else ""), flush=True)
    return ok


def observe(scene, rec):
    say(f"{scene} order {order(rec['raw'])}")
    if rec.get("note"):
        say(f"{scene} {rec['note']}")
    if scene == "F2" and "f2_admissions" in rec:
        say(f"F2 묶음 요청={rec['f2_model'].count('follow_f2_bundle')}개 "
            f"질문 2·3 모델 요청 합계={len(rec['f2_model'])}개 원본 접수={len(rec['f2_admissions'])}개")
    if "calls" in rec:
        say(f"{scene} 연결 함수 {len(rec['calls'])}회 질문 2의 전달={sum(c['delivery'] in rec['sent'][1:] for c in rec['calls'])}"
            f" 권한 살아 있음={sum(c['live'] is True for c in rec['calls'])}")
    if "pending" in rec:
        say(f"{scene} 대기 목록의 허락 {len(rec['pending'])}개 거절 응답={rec['denied'] or '보내지 않음'} 남은 허락={rec['pending_left']}")
    rows = sorted(rec["deliveries"].values(), key=lambda row: row["seen"])
    say(f"{scene} hejo deliveries=" + ",".join(row["state"] + ("(후속)" if row["follow_up_of"] else "") for row in rows)
        + f" 지워진 행={rec['gone']}"
        + " replies=" + (",".join("+".join(m["marks"]) or "빈 답" for m in _agent(rec)) or "없음"))
    auto = _auto(rec)
    follow = [row["seen"] for row in rows if row["follow_up_of"]]
    if auto and auto["tool"] and follow:
        say(f"{scene} 후속 행 생성 → 첫 tool.start {round((auto['tool'] - min(follow)) * 1000)}ms")


def run(args):
    plugin = args.home / "plugins/hejo_app"
    ok = report("침묵 목록", *compare_silence(
        literal_names(args.src / "gateway/response_filters.py", "LIVE_GATEWAY_SILENT_MARKERS"),
        literal_names(plugin / "hejo_app/follow_up.py", "SILENCE_MARKERS")))
    sys.path.insert(0, str(plugin))
    try:
        probe = Probe(args)
    except Exception as exc:  # noqa: BLE001 - 준비 실패는 모든 장면의 실패다
        return report("준비", False, failure(exc))
    kinds, seen = {}, []
    for scene, title in SCENES.items():
        began = time.monotonic()
        try:
            rec = probe.settle(scene, getattr(probe, scene.lower())())
            auto = automatic(rec["raw"])
            kinds[scene] = sorted({t["kind"] or "값없음" for t in turns(rec["raw"]) if t["kind"] or t["start"] and t["id"] in auto})
            seen += [rec, *([rec["also"]] if "also" in rec else [])]
            observe(scene, rec)
            if "also" in rec:
                observe(scene + "(꺼진 사이 끝난 질문)", rec["also"])
            say(f"{scene} 걸린 시간 {round(time.monotonic() - began)}초")
            ok = report(f"{scene} {title}", *JUDGES[scene](rec)) and ok
        except Exception as exc:  # noqa: BLE001 - 한 장면의 중단이 다음 장면을 막지 않는다
            ok = report(f"{scene} {title}", False, "검사 중단 " + failure(exc))
    ok = report("후속 답 표시", *judge_flag(seen)) and ok
    say("display_kind " + " ".join(f"{name}={','.join(found) or '없음'}" for name, found in kinds.items()))
    probe.hejo.closing = True
    try:
        probe.hejo.stop()
    except Exception as exc:  # noqa: BLE001
        ok = report("정리", False, failure(exc))
    return ok


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    for name in ("--src", "--home", "--work", "--signals", "--model-log"):
        parser.add_argument(name, required=True, type=Path)
    args = parser.parse_args()
    if (args.home.resolve() != Path(os.environ["HERMES_HOME"]).resolve() or args.src.name != "hermes"
            or not re.fullmatch(r"hcc\.[a-zA-Z0-9]{6}", args.src.resolve().parent.name)):
        report("준비", False, "격리 경로가 아님")
        return 1
    return 0 if run(args) else 1


if __name__ == "__main__":
    code = main()
    sys.stdout.flush()
    os._exit(code)  # 남은 관측 스레드를 기다리지 않는다
