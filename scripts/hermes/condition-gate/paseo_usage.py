"""이미 수집한 paseo usage --json을 공통 입력으로 바꾼다."""

from decision import BALANCE_METRICS, WINDOW_METRICS, evidence_location, identifier, number, timestamp


def policy_bindings(policy):
    bindings = policy.get("paseo_usage")
    if not isinstance(bindings, dict) or not bindings:
        raise ValueError("Paseo 사용량 입력에는 paseo_usage 정책이 필요합니다")
    for key, binding in bindings.items():
        if not isinstance(binding, dict) or policy["items"].get(key, {}).get("kind") != "limit":
            raise ValueError("Paseo 사용량의 판정 종류는 limit이어야 합니다")
        if not evidence_location(binding["report_id"]) or not evidence_location(binding["entry_id"]):
            raise ValueError("Paseo 사용량 정책에 보고서·항목 ID가 필요합니다")
        metrics = WINDOW_METRICS if policy["items"][key]["unit"] == "percent" else BALANCE_METRICS
        if binding["field"] not in metrics:
            raise ValueError("Paseo 사용량 정책의 항목 또는 단위 형식 오류")
    return bindings


def _unique(rows, identifier_value):
    if not isinstance(rows, list) or any(not isinstance(row, dict) for row in rows):
        raise ValueError("Paseo 사용량 목록 형식 오류")
    matches = [row for row in rows if row.get("id") == identifier_value]
    if not matches:
        raise LookupError("Paseo 사용량 항목 누락")
    if len(matches) > 1:
        raise ValueError("Paseo 사용량 항목 중복")
    return matches[0]


def normalize(document, bindings, policy, now):
    items, errors = [], []
    for key, binding in bindings.items():
        try:
            row = _unique(document, binding["report_id"])
            report = row["report"]
            if report["status"] in ("not_fetched", "error", "unavailable"):
                errors.append({"source": key, "reason": "unreadable"})
                continue
            if report["status"] != "available":
                raise ValueError("Paseo 사용량 보고 상태 형식 오류")
            field = binding["field"]
            percent = field in WINDOW_METRICS
            entry = _unique(report.get("windows" if percent else "balances", []), binding["entry_id"])
            observed_at = row.get("successfulAt")
            if observed_at is None:
                observed_at = row.get("fetchedAt")
            if entry.get(field) is None or observed_at is None:
                raise LookupError("Paseo 사용량 수치 또는 관측 시각 누락")
            unit = "percent" if percent else identifier(entry["unit"])
            if policy["items"][key]["unit"] != unit:
                raise ValueError("Paseo 사용량의 실제 단위가 정책과 다릅니다")
            item = {
                "key": key, "kind": "limit", "value": number(entry[field]), "unit": unit,
                "metric": field, "observed_at": timestamp(observed_at).isoformat(),
                "evidence": f"paseo-usage/{key}",
            }
            if entry.get("resetsAt") is not None:
                item["resets_at"] = timestamp(entry["resetsAt"]).isoformat()
            items.append(item)
        except (ValueError, TypeError, KeyError, OverflowError):
            errors.append({"source": key, "reason": "malformed"})
        except LookupError:
            errors.append({"source": key, "reason": "missing_item"})
    return {"schema": 1, "collected_at": now.isoformat(), "items": items, "errors": errors}
