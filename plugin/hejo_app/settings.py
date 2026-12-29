"""계약 6절 설정: (주제, 직원)마다 모델·추론·허용 정도를 저장하고 다음 턴 전에 Hermes 실행기에 전달한다.

저장과 적용은 다르다. 유효한 값은 항상 저장되고, Hermes가 지원하지 않는 값(`Accept edits`·`Plan`, [미확인 U1])은
응답에서 `applied: false`(+`reason`)가 되며 Hermes로 전달하지 않는다.
"""

from __future__ import annotations

import json
from typing import Any

from . import errors
from .constants import (
    PERMISSION_DEFAULT,
    PERMISSION_UNSUPPORTED,
    PERMISSION_VALUES,
    REASONING_VALUES,
    UNSUPPORTED_REASON,
)
from .runner import AppliedSettings, ModelRef, RunnerSettings, SessionRef
from .store import Store

FIELDS = ("model", "reasoning", "permission")


def parse_update(body: Any) -> dict[str, Any]:
    """PUT 본문을 검사해 보낸 항목만 담은 딕셔너리로 돌려준다(모델 목록 포함 여부는 서비스가 따로 본다)."""
    if not isinstance(body, dict):
        raise errors.invalid_request("본문은 JSON 객체여야 합니다.")
    unknown = [key for key in body if key not in FIELDS]
    if unknown:
        raise errors.unsupported_setting(sorted(unknown))
    if not body:
        raise errors.invalid_request("model, reasoning, permission 중 하나 이상이 필요합니다.")
    update: dict[str, Any] = {}
    if "reasoning" in body:
        value = body["reasoning"]
        if value is not None and value not in REASONING_VALUES:
            raise errors.invalid_value("reasoning은 Low, Medium, High, Max 중 하나여야 합니다.", "reasoning")
        update["reasoning"] = value
    if "permission" in body:
        value = body["permission"]
        if value not in PERMISSION_VALUES:
            raise errors.invalid_value("permission은 Ask, Accept edits, Plan, Bypass 중 하나여야 합니다.", "permission")
        update["permission"] = value
    if "model" in body:
        value = body["model"]
        if value is not None:
            ok = (
                isinstance(value, dict)
                and set(value) == {"provider", "id"}
                and all(isinstance(value[k], str) and value[k] for k in ("provider", "id"))
            )
            if not ok:
                raise errors.invalid_value("model은 {provider, id} 객체이거나 null이어야 합니다.", "model")
        update["model"] = value
    return update


def save(store: Store, topic_id: str, profile: str, update: dict[str, Any]) -> None:
    """보낸 항목만 바꾼다(부분 저장). 바꾼 항목의 지난 적용 결과는 지운다."""
    now = store.now_ts()
    with store.txn():
        row = store.one("SELECT * FROM agent_settings WHERE topic_id = ? AND profile = ?", (topic_id, profile))
        if row is None:
            store.run(
                "INSERT INTO agent_settings(topic_id, profile, permission, updated_at) VALUES (?, ?, ?, ?)",
                (topic_id, profile, PERMISSION_DEFAULT, now),
            )
            row = store.one("SELECT * FROM agent_settings WHERE topic_id = ? AND profile = ?", (topic_id, profile))
        report = json.loads(row["apply_report"]) if row["apply_report"] else {}
        if "model" in update:
            # 0.8.19는 성공 여부만 기록했다. 선택을 지워도 세션에 적용된 모델은 남는다.
            if "model_session" not in report and report.get("model", {}).get("applied") is True:
                report["model_session"] = store.scalar(
                    "SELECT hermes_session_id FROM topic_sessions WHERE topic_id = ? AND profile = ?", (topic_id, profile))
            model = update["model"]
            store.run(
                "UPDATE agent_settings SET model_provider = ?, model_id = ? WHERE topic_id = ? AND profile = ?",
                (model["provider"] if model else None, model["id"] if model else None, topic_id, profile),
            )
            report.pop("model", None)
        if "reasoning" in update:
            store.run(
                "UPDATE agent_settings SET reasoning = ? WHERE topic_id = ? AND profile = ?",
                (update["reasoning"], topic_id, profile),
            )
            report.pop("reasoning", None)
        if "permission" in update:
            store.run(
                "UPDATE agent_settings SET permission = ? WHERE topic_id = ? AND profile = ?",
                (update["permission"], topic_id, profile),
            )
            report.pop("permission", None)
        store.run(
            "UPDATE agent_settings SET updated_at = ?, apply_report = ? WHERE topic_id = ? AND profile = ?",
            (now, json.dumps(report), topic_id, profile),
        )


def view(store: Store, topic_id: str, profile: str, topic_created_at: str) -> dict[str, Any]:
    """응답 모양: `{topic_id, profile, model, reasoning, permission, updated_at}`."""
    row = store.one("SELECT * FROM agent_settings WHERE topic_id = ? AND profile = ?", (topic_id, profile))
    report = json.loads(row["apply_report"]) if row and row["apply_report"] else {}
    model_value = (
        {"provider": row["model_provider"], "id": row["model_id"]} if row and row["model_id"] is not None else None
    )
    reasoning = row["reasoning"] if row else None
    permission = row["permission"] if row else PERMISSION_DEFAULT

    def item(name: str, value: Any, static_unsupported: bool = False) -> dict[str, Any]:
        out: dict[str, Any] = {"value": value, "applied": True}
        recorded = report.get(name)
        if static_unsupported:
            out["applied"] = False
            out["reason"] = UNSUPPORTED_REASON
        elif recorded and recorded.get("applied") is False:
            out["applied"] = False
            out["reason"] = recorded.get("reason") or UNSUPPORTED_REASON
        return out

    return {
        "topic_id": topic_id,
        "profile": profile,
        "model": _drop_reason_if_applied(item("model", model_value)),
        "reasoning": _drop_reason_if_applied(item("reasoning", reasoning)),
        "permission": item("permission", permission, static_unsupported=permission in PERMISSION_UNSUPPORTED),
        "updated_at": row["updated_at"] if row else topic_created_at,
    }


def _drop_reason_if_applied(entry: dict[str, Any]) -> dict[str, Any]:
    # 모델·추론 항목은 `applied: true`일 때 `reason` 키가 없다(계약 6절 응답 모양).
    if entry["applied"]:
        entry.pop("reason", None)
    return entry


def runner_settings(store: Store, topic_id: str, session: SessionRef) -> RunnerSettings:
    """다음 턴 전에 Hermes로 전달할 값. 지원하지 않는 허용 정도(`Accept edits`·`Plan`)는 전달하지 않는다(`yolo=None`)."""
    row = store.one("SELECT * FROM agent_settings WHERE topic_id = ? AND profile = ?", (topic_id, session.profile))
    if row is None:
        return RunnerSettings()
    model = ModelRef(row["model_provider"], row["model_id"]) if row["model_id"] is not None else None
    report = json.loads(row["apply_report"] or "{}")
    inherited = model is None and report.get("model_session") == session.hermes_session_id
    reasoning = row["reasoning"].lower() if row["reasoning"] else None
    yolo = {"Ask": False, "Bypass": True}.get(row["permission"])
    return RunnerSettings(model=model, reasoning=reasoning, yolo=yolo, inherited_model=inherited)  # type: ignore[arg-type]


def record_apply_result(store: Store, topic_id: str, session: SessionRef, applied: AppliedSettings) -> None:
    """`apply_settings`가 항목을 적용하지 못했다고 하면(`applied: false`) 그 사실을 응답에 반영하려고 기록한다."""
    # 실패로 적용하지 못한 항목과 세션 이력은 다음 시도까지 유지한다.
    previous = store.scalar("SELECT apply_report FROM agent_settings WHERE topic_id = ? AND profile = ?",
                            (topic_id, session.profile))
    report = json.loads(previous or "{}")
    if applied.model is not None and applied.model.applied:
        report["model_session"] = session.hermes_session_id
    elif report.get("model_session") != session.hermes_session_id:
        report.pop("model_session", None)
        report.pop("model", None)
    for field_name, item in (("model", applied.model), ("reasoning", applied.reasoning), ("permission", applied.yolo)):
        if item is not None:
            report[field_name] = {"applied": item.applied, "reason": item.reason}
    store.run(
        "UPDATE agent_settings SET apply_report = ? WHERE topic_id = ? AND profile = ?",
        (json.dumps(report), topic_id, session.profile),
    )


def has_stored(store: Store, topic_id: str, profile: str) -> bool:
    return store.one("SELECT 1 FROM agent_settings WHERE topic_id = ? AND profile = ?", (topic_id, profile)) is not None
