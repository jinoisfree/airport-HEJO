import unittest
from dataclasses import dataclass
from datetime import datetime, timedelta, timezone

from .review import MeaningReview, Original, Review, review_results
from .test_urgency import classify
from .triage import Cue, Kind, Observation, Usage, plan_review


@dataclass(frozen=True)
class Case:
    name: str
    text: str
    cues: tuple[Cue, ...]
    immediate: tuple[Kind, ...]
    legacy: tuple[str, ...] | None = None


CASES = (
    Case("title", "회의 제목은 ‘내일’입니다.",
         (Cue(Kind.SCHEDULE, Usage.TITLE),), (), ("schedule",)),
    Case("unresolved decision", "결정: 아직 내일 회의를 할지 모르겠습니다.",
         (Cue(Kind.DECISION, Usage.UNCERTAIN), Cue(Kind.SCHEDULE, Usage.UNCERTAIN)), (), ("schedule",)),
    Case("nested assumption", "정정: 가정: 회의는 내일입니다.",
         (Cue(Kind.CORRECTION, Usage.HYPOTHETICAL), Cue(Kind.SCHEDULE, Usage.HYPOTHETICAL)), (), ("schedule",)),
    Case("quoted time as a value", "정정: 회의는 ‘내일 오후 3시’입니다.",
         (Cue(Kind.CORRECTION), Cue(Kind.SCHEDULE)), (Kind.CORRECTION, Kind.SCHEDULE), ("correction",)),
    Case("correction of wording", "정정: ‘회의는 내일인가요?’를 ‘회의는 모레인가요?’로 수정하겠습니다.",
         (Cue(Kind.CORRECTION), Cue(Kind.SCHEDULE, Usage.QUOTED)), (Kind.CORRECTION,), ()),
    Case("question without punctuation", "정정: 회의는 내일이죠",
         (Cue(Kind.CORRECTION, Usage.QUESTION), Cue(Kind.SCHEDULE, Usage.QUESTION)), (), ("correction", "schedule")),
    Case("quoted correction", "지난 문서에 ‘정정: 회의는 내일 오후 3시입니다’라고 적혀 있어요.",
         (Cue(Kind.CORRECTION, Usage.QUOTED), Cue(Kind.SCHEDULE, Usage.QUOTED)), ()),
    Case("deadline", "견본 검토 마감은 금요일 오후 5시입니다.",
         (Cue(Kind.DEADLINE),), (Kind.DEADLINE,)),
    Case("deadline considered", "견본 검토 마감이 금요일 오후 5시인지는 아직 모르겠습니다.",
         (Cue(Kind.DEADLINE, Usage.UNCERTAIN),), ()),
    Case("direct memory request", "견본 이름은 종이입니다. 기억해 주세요.",
         (Cue(Kind.REMEMBER),), (Kind.REMEMBER,)),
    Case("quoted memory request", "예문에 ‘견본 이름은 종이입니다. 기억해 주세요.’라고 써 있어요.",
         (Cue(Kind.REMEMBER, Usage.QUOTED),), ()),
    Case("direct request for unresolved material", "마감은 미정입니다. 그 점을 기억해 주세요.",
         (Cue(Kind.DEADLINE, Usage.UNCERTAIN), Cue(Kind.REMEMBER)), (Kind.REMEMBER,)),
    Case("direct decision", "최종 결정은 종이 견본입니다.", (Cue(Kind.DECISION),), (Kind.DECISION,)),
    Case("direct change of direction", "구현 순서를 시험 우선으로 변경합니다.",
         (Cue(Kind.DIRECTION),), (Kind.DIRECTION,)),
    Case("absent observations", "앞에서 말한 내용은 다음에 다시 이야기하겠습니다.", (), ()),
)

FIRST_AT = datetime(2030, 1, 1, tzinfo=timezone.utc)
EARLY = FIRST_AT + timedelta(seconds=30)
WINDOW = timedelta(minutes=10)


def plan(observations, *, now=EARLY, reviewed_through=0):
    return plan_review(observations, topic_id="trial", reviewed_through=reviewed_through,
                       first_at=FIRST_AT, now=now, window=WINDOW)


class BaselineTests(unittest.TestCase):
    """3판에서 확인한 실패를 기준 동작으로 재현한다."""

    def test_six_review3_mismatches(self):
        compared_kinds = {Kind.CORRECTION: "correction", Kind.SCHEDULE: "schedule"}
        regressions = [case for case in CASES if case.legacy is not None]
        self.assertEqual(len(regressions), 6)
        for case in regressions:
            with self.subTest(case=case.name):
                actual = classify(case.text)
                self.assertEqual(actual, case.legacy)
                self.assertNotEqual(actual, tuple(compared_kinds[kind] for kind in case.immediate))

    def test_legacy_can_accept_two_conflicting_positive_stubs(self):
        originals = (Original("trial", 1, "회의는 내일입니다."),
                     Original("trial", 2, "정정: 회의는 모레입니다."))
        proposals = tuple(
            Review("schedule", row.text, row.text, ((row.topic_id, row.seq, row.seq, ()),),
                   f"주제 {row.topic_id} #{row.seq} 사용자: {row.text}")
            for row in originals
        )
        responses = ({"index": 1, "ok": True}, {"index": 2, "ok": True})
        before = review_results(proposals, responses, originals)
        self.assertEqual(tuple(result.state for result in before), ("pending", "pending"))
        stubs = tuple(MeaningReview(proposal, originals, "supported") for proposal in proposals)
        after = review_results(proposals, responses, originals, meaning_reviews=stubs)
        self.assertEqual(tuple(result.state for result in after), ("supported", "supported"))


class ReviewPlanTests(unittest.TestCase):
    def test_only_direct_cues_advance_review_and_no_case_confirms_meaning(self):
        for case in CASES:
            with self.subTest(case=case.name):
                original = Original("trial", 1, case.text)
                observations = (Observation(original, case.cues),)
                result = plan(observations)
                self.assertEqual(result.immediate, tuple((original, kind) for kind in case.immediate))
                self.assertIs(result.due, bool(case.immediate))
                self.assertEqual(result.meaning, "unassessed")
                self.assertEqual(result.targets, (original,))
                self.assertEqual(result.context, (original,))
                self.assertIs(result.targets[0], original)
                self.assertIs(result.context[0], original)
                at_due_time = plan(observations, now=FIRST_AT + WINDOW)
                self.assertTrue(at_due_time.due)
                self.assertEqual(at_due_time.context, (original,))
                self.assertEqual(at_due_time.meaning, "unassessed")

    def test_conflict_review_includes_history_and_every_buffered_original(self):
        earlier = Original("trial", 1, "회의는 내일입니다.")
        uncertain = Original("trial", 2, "회의 요일은 아직 조율 중입니다.\n" + "가" * 6000)
        competing = Original("trial", 3, "회의는 모레입니다.")
        unrelated = Original("other", 3, "다른 회의는 금요일입니다.")
        observations = (
            Observation(competing, (Cue(Kind.POSSIBLE_CONFLICT), Cue(Kind.POSSIBLE_CONFLICT))),
            Observation(unrelated, (Cue(Kind.REMEMBER),)),
            Observation(uncertain, (Cue(Kind.SCHEDULE, Usage.UNCERTAIN),)),
            Observation(earlier, (Cue(Kind.SCHEDULE),)),
        )
        result = plan(observations, reviewed_through=1)
        self.assertTrue(result.due)
        self.assertEqual(result.immediate, ((competing, Kind.POSSIBLE_CONFLICT),))
        self.assertEqual(result.targets, (uncertain, competing))
        self.assertEqual(result.context, (earlier, uncertain, competing))
        self.assertIs(result.context[1], uncertain)
        self.assertEqual(result.meaning, "unassessed")

    def test_due_window_keeps_history_when_no_pending_message_has_a_direct_cue(self):
        earlier = Original("trial", 1, "견본 수량은 일곱입니다.")
        pending = Original("trial", 2, "그 수량은 아직 검토 중인가요?")
        observations = (Observation(earlier, (Cue(Kind.DECISION),)), Observation(pending))
        waiting = plan(observations, reviewed_through=1)
        due = plan(observations, reviewed_through=1, now=FIRST_AT + WINDOW)
        self.assertFalse(waiting.due)
        self.assertTrue(due.due)
        self.assertEqual(waiting.immediate, ())
        self.assertEqual(due.targets, (pending,))
        self.assertEqual(waiting.context, (earlier, pending))
        self.assertEqual(due.context, waiting.context)
        self.assertEqual(due.meaning, "unassessed")
        self.assertIsNone(plan(observations, reviewed_through=2))

    def test_duplicate_source_sequences_are_rejected(self):
        source = Observation(Original("trial", 1, "회의는 내일입니다."))
        duplicate = Observation(Original("trial", 1, "회의는 모레입니다."))
        with self.assertRaisesRegex(ValueError, "duplicate source sequence"):
            plan((source, duplicate))
