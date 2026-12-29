"""헤드 주제와 짝인 개발 작업의 화면 값(계약 5절 **DevLink**·**멈춤 사유**)의 순수 함수.

저장·연결부 호출은 jobs.JobService가 한다. 여기서는 작업 행의 값만 바꾼다.
"""

from __future__ import annotations

import json

from . import lead as leads
from .basesync import REASONS

# 멈춤 사유 코드 → 문장. 헤드의 dev_list, 팀장 도구 결과, 앱이 같은 문장을 쓴다(경로·저장소 주소 없음).
HOLD_TEXT: dict[str, str] = {
    **REASONS,
    "not_ready": "AI 개발실 연결이 준비되지 않았습니다.",
    "order_failed": "개발 세션을 열지 못했습니다.",
}
_STORED_STAGES = ("intake", "plan", "build", "review", "push")
_ASKING_STAGE = {"start": "plan", "review": "review", "push": "push"}


def _object(value) -> dict:
    """행의 JSON 열. 글이면 풀고, 없으면 빈 사전이다."""
    found = json.loads(value) if isinstance(value, str) else value
    return found if isinstance(found, dict) else {}


def stored(row: dict) -> dict:
    """주기 감시가 적어 둔 값 {attention, stage, failed}. 아직 없거나 모르는 값이면 처음 값(intake)이다."""
    found = _object(row.get("head_view"))
    return {"attention": found.get("attention") if found.get("attention") in leads.DECISION_ATTENTIONS else None,
            "stage": found.get("stage") if found.get("stage") in _STORED_STAGES else "intake",
            "failed": found.get("failed") is True}


def landed(row: dict) -> bool:
    """푸시로 끝났고 끝낸 커밋(last_push)을 원격에서 확인한 기록(landed 열)이 있는 작업인지. 손으로 완료 처리한 작업은 아니다.
    push_state만으로는 모른다. 옛 판은 원격을 읽지 않고도 pushed를 적었다. 읽은 주소의 지문이 없는 기록은 없는 것과 같다."""
    if row["state"] != "completed" or row["push_state"] != "pushed":
        return False
    seen = _object(row.get("landed"))
    commit = seen.get("commit")
    return (commit is not None and seen.get("address_sha256") is not None
            and commit == _object(row.get("last_push")).get("commit"))


def values(row: dict) -> dict:
    """작업 행 → {attention, stage, status, hold(코드)}. 반영은 작업 행의 값으로만 정한다(landed).

    완료된 작업에 적어 둔 결정 대기·실패는 완료 전 값이라 쓰지 않는다. 푸시할 것 없이 끝난 작업(finished)은 done이다.
    """
    found, hold = stored(row), row.get("head_hold")
    ended = row["state"] in ("completed", "cancelled")
    attention = None if ended else found["attention"]
    stage = "landed" if landed(row) else found["stage"]
    if attention is not None:
        status = "paging"
    elif hold is not None or (found["failed"] and not ended):
        status = "delayed"
    elif not ended and row.get("finished") == 1:
        stage, status = "done", "departed"
    else:
        status = "departed" if landed(row) else "boarding"
    return {"attention": attention, "stage": stage, "status": status, "hold": hold}


def view(row: dict | None) -> dict | None:
    """화면에 보이는 작업의 값(values). 보관·취소됐거나 푸시를 확인하지 못한 채 완료된 작업은 보이지 않는다(None)."""
    if row is None or row["archived"] or row["state"] == "cancelled" \
            or (row["state"] == "completed" and not landed(row)):
        return None
    return values(row)


def progress(shown: dict, state: str) -> dict:
    """주기 감시가 작업 행에 적을 {attention, stage, failed}. shown은 계약 job, state는 화면 상태다.

    landed는 적지 않는다. 다시 연 작업의 흐름에는 옛 pushed가 남으므로 그때는 build다.
    """
    flow = shown["flow"]
    attention = shown["attention"] if shown["attention"] in leads.DECISION_ATTENTIONS else None
    if not shown["session"]:
        stage = "intake"
    elif attention in _ASKING_STAGE:
        stage = _ASKING_STAGE[attention]
    elif flow is None or "pushed" in (flow["push_state"], flow["progress"]):
        stage = "build"
    elif flow["start"]["choice"] is None and flow["phase"] == "plan":
        stage = "plan"
    elif leads.review_pending(flow):
        stage = "review"                               # 질문이 함께 있어 attention은 question이다
    else:
        stage = "push" if flow["push_state"] in leads.PUSHING else "build"
    return {"attention": attention, "stage": stage, "failed": state == "failed"}


def gone(row: dict) -> dict:
    """연결부가 세션이 없다고 답한 작업에 적을 값. 답할 곳이 없으니 결정 대기를 지우고 실패로 둔다(단계는 그대로)."""
    return {"attention": None, "stage": stored(row)["stage"], "failed": True}


def reopened(row: dict) -> dict | None:
    """다시 연 작업에 남길 값. 끝나기 전에 적은 결정 대기·실패·푸시 단계는 지난 일이다(다음 주기가 새로 적는다).
    푸시까지 간 작업은 적어 둔 단계가 늦었더라도 build다."""
    if row.get("head_view") is None:
        return None
    stage = stored(row)["stage"]
    return {"attention": None, "stage": "build" if stage == "push" or row["push_state"] == "pushed" else stage,
            "failed": False}
