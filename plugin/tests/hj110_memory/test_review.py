import unittest
from dataclasses import replace

from hj110_memory.review import (
    MeaningReview, Original, Review, ReviewResult, group_reviews, match_verdicts, matches_literal_source, review_results,
)


class VerdictNumberTests(unittest.TestCase):
    def setUp(self):
        self.first = Review("user_fact", "비용은 20원", "견본 제작 비용", (("topic-a", 1, 2, ("staff",)),),
                            "사용자: 견본 제작에 20원을 썼어요.")

    def test_identical_requests_share_one_question_in_original_order(self):
        second = replace(self.first, line="비용은 30원")
        questions, numbers = group_reviews([self.first, second, replace(self.first), second])
        self.assertEqual(questions, (self.first, second))
        self.assertEqual(numbers, (1, 2, 1, 2))
        answer = [{"index": 2, "ok": False}, {"index": 1, "ok": True}]
        self.assertEqual(match_verdicts(numbers, answer), (True, False, True, False))

    def test_independently_sourced_fact_and_revised_excerpts_keep_own_verdicts(self):
        alternatives = (
            replace(self.first, sources=(("topic-b", 1, 2, ("staff",)),)),
            replace(self.first, sources=(("topic-a", 1, 3, ("staff",)),)),
            replace(self.first, sources=(("topic-a", 1, 2, ("another-staff",)),)),
            replace(self.first, excerpt="사용자: 견본 제작에 30원을 썼어요."),
            replace(self.first, body="견본 구매 비용"),
            replace(self.first, kind="summary"),
        )
        questions, numbers = group_reviews([self.first, *alternatives])
        self.assertEqual(questions, (self.first, *alternatives))
        self.assertEqual(numbers, (1, 2, 3, 4, 5, 6, 7))
        self.assertEqual(match_verdicts(numbers, [{"index": 1, "ok": True}]),
                         (True, False, False, False, False, False, False))

    def test_missing_material_cannot_use_another_items_verdict(self):
        for incomplete in (replace(self.first, sources=()), replace(self.first, excerpt="  "),
                           replace(self.first, excerpt=" (없음) ")):
            with self.subTest(incomplete=incomplete):
                questions, numbers = group_reviews([incomplete, self.first, incomplete])
                self.assertEqual(questions, (self.first,))
                self.assertEqual(numbers, (None, 1, None))
                self.assertEqual(match_verdicts(numbers, [{"index": 1, "ok": True}, {"index": 2, "ok": True}]),
                                 (False, True, False))
        self.assertEqual(group_reviews([]), ((), ()))

    def test_missing_malformed_and_duplicate_numbers_fail_closed(self):
        numbers = (1, 2, 3, 1, 4, 5, 6, 7, 8)
        verdicts = [
            {"index": 1, "ok": True},
            {"index": 1, "ok": False},
            {"index": 1, "ok": True},
            {"index": 2, "ok": 1},
            {"index": True, "ok": True},
            {"index": 3, "ok": True},
            {"index": "4", "ok": True},
            {"index": 5, "ok": True},
            {"index": 5},
            {"index": 6.0, "ok": True},
            {"index": 7, "ok": True},
            {"index": 7, "ok": True},
            {"index": 99, "ok": True},
            None,
        ]
        self.assertEqual(match_verdicts(numbers, verdicts),
                         (False, False, True, False, False, False, False, False, False))
        for invalid in ([], None, {"index": 1, "ok": True}, "ok"):
            self.assertEqual(match_verdicts(numbers, invalid), (False,) * len(numbers))


class OriginalEvidenceTests(unittest.TestCase):
    def setUp(self):
        self.original = Original("sample", 4, "견본 제작 비용은 20원입니다.")
        self.fact = Review("user_fact", self.original.text, "", (("sample", 4, 4, ()),),
                           "주제 sample #4 사용자: 견본 제작 비용은 20원입니다.")
        self.meaning = MeaningReview(self.fact, (self.original,), "supported")

    def test_source_check_requires_complete_matching_text_and_reference(self):
        self.assertTrue(matches_literal_source(self.fact, [self.original]))
        wrong_topic = replace(self.original, topic_id="other")
        wrong_sequence = replace(self.original, seq=5)
        different = replace(self.original, text="견본 제작 비용은 30원입니다.")
        for originals in ([], [wrong_topic], [wrong_sequence], [different], [self.original, different]):
            with self.subTest(originals=originals):
                self.assertFalse(matches_literal_source(self.fact, originals))

    def test_entire_proposal_needs_support_including_body(self):
        cases = (
            replace(self.fact, body="배송 비용까지 포함합니다."),
            replace(self.fact, line="견본 제작 비용은 30원입니다."),
            replace(self.fact, excerpt="(없음)"),
            replace(self.fact, excerpt="주제 sample #4 사용자: 안녕하세요."),
            replace(self.fact, excerpt="주제 sample #4 사용자: 견본 제작 비용은"),
        )
        for review in cases:
            with self.subTest(review=review):
                self.assertFalse(matches_literal_source(review, [self.original]))

    def test_two_source_messages_and_unresolved_statements_are_pending(self):
        corrected = Original("sample", 5, "정정합니다. 견본 제작 비용은 30원입니다.")
        multi = replace(self.fact, sources=(("sample", 4, 5, ()),))
        self.assertFalse(matches_literal_source(multi, [self.original, corrected]))
        for text in ("색은 파란색인가요?", "아마 수량은 14개입니다.", "“무게는 2kg”", "수량은 14개일 수 있습니다."):
            with self.subTest(text=text):
                review = replace(self.fact, line=text, excerpt=f"주제 sample #4 사용자: {text}")
                current = (replace(self.original, text=text),)
                self.assertTrue(matches_literal_source(review, current))
                self.assertEqual(review_results([review], [{"index": 1, "ok": True}], current),
                                 (ReviewResult(review, "pending", current),))

    def test_wrong_positive_answers_keep_conflicting_and_unproven_proposals_pending(self):
        wrong = replace(self.fact, line="견본 제작 비용은 30원입니다.")
        missing = replace(self.fact, excerpt="(없음)")
        unrelated = replace(self.fact, excerpt="주제 sample #4 사용자: 안녕하세요.")
        proposals = (self.fact, wrong, self.fact, missing, unrelated)
        positive = [{"index": number, "ok": True} for number in (3, 2, 1)]
        current = (self.original,)
        meanings = [MeaningReview(proposal, current, "supported") for proposal in (self.fact, wrong, missing, unrelated)]
        self.assertEqual(review_results(proposals, positive, current, meaning_reviews=meanings), (
            ReviewResult(self.fact, "supported", current),
            ReviewResult(wrong, "pending", current),
            ReviewResult(self.fact, "supported", current),
            ReviewResult(missing, "pending", current),
            ReviewResult(unrelated, "pending", current),
        ))
        self.assertEqual(review_results(proposals, positive, [], meaning_reviews=meanings),
                         tuple(ReviewResult(review, "pending", ()) for review in proposals))

    def test_literal_match_does_not_override_missing_or_conflicting_response(self):
        positive = {"index": 1, "ok": True}
        negative = {"index": 1, "ok": False}
        for verdicts in ([], [negative], [positive, negative], [negative, positive]):
            with self.subTest(verdicts=verdicts):
                current = (self.original,)
                self.assertEqual(review_results([self.fact], verdicts, current, meaning_reviews=(self.meaning,)),
                                 (ReviewResult(self.fact, "pending", current),))

    def test_literal_match_and_number_response_leave_meaning_pending(self):
        cases = (
            "비용은 20원인가요",
            "비용은 20원인지 아직 모릅니다.",
            "비용은 20원으로 가정합니다.",
            "'비용은 20원입니다.'",
            "비용은 20원입니다. 비용은 30원입니다.",
            "무게는 4kg입니다. 정정하면 6kg입니다.",
            "확답이 오면 크기를 2m로 잡겠습니다.",
            self.original.text,
        )
        for text in cases:
            with self.subTest(text=text):
                current = (replace(self.original, text=text),)
                review = replace(self.fact, line=text, excerpt=f"주제 sample #4 사용자: {text}")
                answer = [{"index": 1, "ok": True}]
                self.assertTrue(matches_literal_source(review, current))
                self.assertEqual(match_verdicts([1], answer), (True,))
                for meanings in ((), (MeaningReview(review, current, "pending"),)):
                    self.assertEqual(review_results([review], answer, current, meaning_reviews=meanings),
                                     (ReviewResult(review, "pending", current),))

    def test_correction_in_same_topic_invalidates_old_meaning_review(self):
        correction = Original("sample", 5, "정정합니다. 견본 제작 비용은 30원입니다.")
        corrected = replace(self.fact, line=correction.text, excerpt=f"주제 sample #5 사용자: {correction.text}",
                            sources=(("sample", 5, 5, ()),))
        current = (self.original, correction)
        other_topic = Original("other", 5, "견본 제작 비용은 50원입니다.")
        answer = [{"index": 1, "ok": True}, {"index": 2, "ok": True}]
        self.assertEqual(review_results([self.fact], answer, (self.original, other_topic),
                                        meaning_reviews=[self.meaning]),
                         (ReviewResult(self.fact, "supported", (self.original,)),))
        self.assertEqual(review_results([self.fact, corrected], answer, (*current, other_topic),
                                        meaning_reviews=[self.meaning, MeaningReview(corrected, current, "pending")]),
                         (ReviewResult(self.fact, "pending", current), ReviewResult(corrected, "pending", current)))

    def test_conflicting_or_duplicate_meaning_reviews_hold_the_proposal(self):
        current = (self.original,)
        answer = [{"index": 1, "ok": True}]
        for competing in (self.meaning, replace(self.meaning, state="pending")):
            self.assertEqual(review_results([self.fact], answer, current, meaning_reviews=[self.meaning, competing]),
                             (ReviewResult(self.fact, "pending", current),))
