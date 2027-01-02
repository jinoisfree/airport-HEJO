"""기억 제안의 번호 대응과 제한적인 원문 확인을 시험하는 오프라인 로직."""

from dataclasses import dataclass
from typing import Literal, Sequence

# MemorySource의 주제, 첫 글 번호, 끝 글 번호, 관련 프로필 순서.
Source = tuple[str, int, int, tuple[str, ...]]


@dataclass(frozen=True)
class Review:
    kind: str
    line: str
    body: str
    sources: tuple[Source, ...]
    excerpt: str


@dataclass(frozen=True)
class Original:
    """범위 확인을 마친 직접 사용자 글의 완전한 원문."""

    topic_id: str
    seq: int
    text: str


@dataclass(frozen=True)
class MeaningReview:
    """별도로 검토한 제안과 그때 사용한 관련 주제의 전체 가용 원문."""

    review: Review
    originals: tuple[Original, ...]
    state: Literal["supported", "pending"]


@dataclass(frozen=True)
class ReviewResult:
    review: Review
    state: Literal["supported", "pending"]
    originals: tuple[Original, ...]


def group_reviews(reviews: Sequence[Review]) -> tuple[tuple[Review, ...], tuple[int | None, ...]]:
    """출처가 있는 제안을 묶고, 원문 근거가 없는 제안의 번호는 비워 둔다."""
    questions: list[Review] = []
    numbers: list[int | None] = []
    seen: dict[Review, int] = {}
    for review in reviews:
        if not review.sources or review.excerpt.strip() in ("", "(없음)"):
            numbers.append(None)
            continue
        number = seen.get(review)
        if number is None:
            questions.append(review)
            number = len(questions)
            seen[review] = number
        numbers.append(number)
    return tuple(questions), tuple(numbers)


def match_verdicts(numbers: Sequence[int | None], verdicts: object) -> tuple[bool, ...]:
    """번호마다 유효한 긍정 응답이 하나 있었는지 대응한다."""
    requested = set(numbers)
    decisions: dict[int, bool] = {}
    for verdict in verdicts if isinstance(verdicts, (list, tuple)) else ():
        if not isinstance(verdict, dict):
            continue
        number = verdict.get("index")
        if type(number) is int and number in requested:
            decisions[number] = number not in decisions and verdict.get("ok") is True
    return tuple(number is not None and decisions.get(number, False) for number in numbers)


def matches_literal_source(review: Review, originals: Sequence[Original]) -> bool:
    """제안과 발췌가 가리키는 단일 원문과 글자 그대로 일치하는지 확인한다."""
    if len(review.sources) != 1:
        return False
    topic_id, first, last, _ = review.sources[0]
    if first != last:
        return False
    matches = [original.text for original in originals if (original.topic_id, original.seq) == (topic_id, first)]
    if len(matches) != 1:
        return False
    text = matches[0]
    return (bool(text.strip()) and review.excerpt == f"주제 {topic_id} #{first} 사용자: {text}"
            and review.line == text and review.body in ("", text))


def _topic_originals(review: Review, originals: Sequence[Original]) -> tuple[Original, ...]:
    topics = {source[0] for source in review.sources}
    return tuple(original for original in originals if original.topic_id in topics)


def review_results(reviews: Sequence[Review], verdicts: object,
                   originals: Sequence[Original], *,
                   meaning_reviews: Sequence[MeaningReview] = ()) -> tuple[ReviewResult, ...]:
    """번호·원문·별도 의미 검토가 모두 일치할 때만 지지를 전달한다."""
    questions, numbers = group_reviews(reviews)
    responses = match_verdicts(range(1, len(questions) + 1), verdicts)
    meanings: dict[tuple[Review, tuple[Original, ...]], list[MeaningReview]] = {}
    for result in meaning_reviews:
        meanings.setdefault((result.review, result.originals), []).append(result)

    contexts = {review: _topic_originals(review, originals) for review in reviews}
    supported: set[int] = set()
    for number, (review, agrees) in enumerate(zip(questions, responses), 1):
        context = contexts[review]
        assessments = meanings.get((review, context), ())
        if (agrees and matches_literal_source(review, context)
                and len(assessments) == 1 and assessments[0].state == "supported"):
            supported.add(number)
    return tuple(ReviewResult(review, "supported" if number in supported else "pending", contexts[review])
                 for review, number in zip(reviews, numbers))
