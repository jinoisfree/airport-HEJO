"""금융 집계 전용 로컬 분석. 공개 게이트웨이는 세션 도구 차단을 보장하지 않는다."""

import re


_BUCKETS = {"allowance": "용돈", "living": "생활비", "fixed": "고정비", "investment": "투자"}
_TOPICS = {
    "assets": ("자산", "부채", "빚", "재산"),
    "flow": ("입금", "출금", "흐름", "유입", "유출"),
    "income": ("수입", "소득", "월급", "급여", "미분류"),
    "spending": ("지출", "소비", "썼", "쓴", "사용액"),
    "due": ("결제", "청구", "납부", "카드값"),
    "benefit": ("실적", "혜택"),
    "budget": ("예산", "배분", "배정", "한도"),
}


def select(question: str) -> tuple[set[str], list[str]]:
    """집계와 답변에 사용할 주제와 배분 항목을 선택한다."""
    query = "".join(question.split())
    topics = {key for key, words in _TOPICS.items() if any(word in query for word in words)}
    buckets = [key for key, name in _BUCKETS.items() if name in query]
    if "카드" in query and not topics:
        topics.update(("due", "benefit"))
    if not topics and not buckets and any(
        word in query for word in ("요약", "현황", "정리", "분석", "결산", "재정")
    ):
        topics.update(_TOPICS)
    return topics, buckets


async def answer(question: str, context: dict[str, str]) -> str:
    """질문은 주제 선택에만 쓰고 답변에는 월과 해당 집계 숫자만 옮긴다."""
    topics, buckets = select(question)
    if not topics and not buckets:
        return "선택한 달의 자산, 수입, 지출, 예산, 카드 결제 예정액과 실적을 알려드릴 수 있어요."

    lines = []

    def amounts(*fields: tuple[str, str]) -> None:
        parts = [f"{label} {int(context[key]):,}원" for key, label in fields if key in context]
        if parts:
            lines.append(" · ".join(parts))

    if "assets" in topics:
        amounts(("assets", "현재 자산"), ("debt", "부채"), ("net", "순자산"))
    if "flow" in topics:
        amounts(("inflow", "입금"), ("outflow", "출금"))
        if "inflow" in context and "outflow" in context:
            delta = int(context["inflow"]) - int(context["outflow"])
            lines.append(f"순현금흐름 {delta:,}원")
    if "income" in topics:
        amounts(("income", "수입 합계"), ("salary", "급여"), ("other_income", "기타 수입"))
        amounts(("unclassified", "수입에서 제외한 미분류 입금"))
    if "spending" in topics:
        amounts(("spending", "순소비"))
    if "due" in topics:
        amounts(("due", "카드 결제 예정"))
        if re.fullmatch(r"[0-9]{4}-[0-9]{2}-[0-9]{2}", context.get("first_due", "")):
            lines.append(f"미납 금액의 가장 이른 결제일은 {context['first_due']}입니다.")
        elif context.get("due") == "0":
            lines.append("해당 월에 남은 결제 일정이 없어요.")
    if "benefit" in topics and "benefit_count" in context:
        count = int(context["benefit_count"])
        if count:
            amounts(("benefit_remaining", f"카드 {count}장의 실적 부족액 합계"))
        else:
            lines.append("실적 기준을 설정한 카드가 없어요.")
    if "budget" in topics and not buckets:
        buckets = ["budget", *[key for key in _BUCKETS if key in context]]
    for key in buckets:
        name = _BUCKETS.get(key, "월 예산")
        used = key + "_used"
        if key not in context or used not in context or (key == "budget" and context[key] == "0"):
            lines.append(f"{name} 예산 자료가 없어요." if key != "budget" else "월 예산이 미설정 상태예요.")
            continue
        limit, spent = int(context[key]), int(context[used])
        remaining = limit - spent
        label = "잔액" if remaining >= 0 else "초과"
        lines.append(f"{name} {limit:,}원 · 사용 {spent:,}원 · {label} {abs(remaining):,}원")
    month = context.get("month", "")
    title = month if re.fullmatch(r"[0-9]{4}-(0[1-9]|1[0-2])", month) else "선택한 달"
    return title + " 집계\n" + "\n".join(lines or ["해당 항목의 집계 자료가 없어요."])


async def report(text: str) -> str:
    """결산 집계에서 검토할 항목을 찾는다. 원본 문자열은 반환하지 않는다."""
    notes = []
    if re.search(r"^월 예산 [0-9,]+원 · 초과 ", text, re.MULTILINE):
        notes.append("월 예산을 초과했어요.")
    if re.search(r"^이상 지출 후보 [1-9][0-9]*건 ", text, re.MULTILINE):
        notes.append("평소보다 큰 승인 금액을 확인해 보세요.")
    if re.search(r"반복 결제 후보 [1-9][0-9]*건$", text, re.MULTILINE):
        notes.append("반복 결제 후보가 정기 결제인지 확인해 보세요.")
    if not notes:
        return "집계에 표시된 예산 초과나 이상 지출·반복 결제 후보가 없어요."
    return " ".join(notes)
