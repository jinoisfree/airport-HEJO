import importlib.util
import unicodedata
import unittest
from datetime import datetime, timedelta, timezone
from pathlib import Path

from hj110_memory.batch import summary_due

# 이 시험은 조립 모듈을 import하지 않고 순수 판정의 원본 파일만 읽는다.
source = Path(__file__).resolve().parents[2] / "hejo_app" / "head" / "urgency.py"
spec = importlib.util.spec_from_file_location("memory_urgency", source)
urgency = importlib.util.module_from_spec(spec)
spec.loader.exec_module(urgency)
classify = urgency.classify
classify_user_message = urgency.classify_user_message


class UrgencyTests(unittest.TestCase):
    def test_explicit_candidates(self):
        cases = (
            ("다음 점검에는 종이 견본을 쓴다는 점을 기억해 주세요.", ("remember",)),
            ("최종 결정: ‘파란 표식’", ("decision",)),
            ("전시의 최종 결정은 종이 견본입니다.", ("decision",)),
            ("정정: `폭은 일곱 칸`", ("correction",)),
            ("아까 점검을 취소해 주세요.", ("correction",)),
            ("구현 순서를 시험 우선으로 변경합니다.", ("direction",)),
            ("납품 마감은 금요일 오후 5시입니다.", ("schedule",)),
            ("회의 시간을 옮겨 주세요.", ("schedule",)),
            ("점검 일정: 2030.1.5 14:30", ("schedule",)),
            ("Please remember this for the next check.", ("remember",)),
        )
        for text, expected in cases:
            with self.subTest(text=text):
                self.assertEqual(classify(text), expected)

    def test_non_actionable_wording_keeps_regular_priority(self):
        cases = (
            "이 예문은 기억해 둘 필요가 없어요.",
            "아까 점검을 취소할까요?",
            "그는 기억해 달라고 했어요.",
            "‘견본을 기억해 주세요’라고 써 있어요.",
            "> 정정: 파란 표식\n문장을 다듬어 주세요.",
            "~~~text\n회의 시간을 옮겨 주세요.\n~~~",
            "결정: ‘아직 미정’",
            "결정: 검토 중입니다.",
            "결정: 금요일에 내릴 예정입니다.",
            "결정: 승인 완료",
            "위임의 최종 결정은 인계 완료입니다.",
            "만약 일정을 정하면 내일 회의로 하자.",
            "예시: 이 문장을 기억해 주세요.",
            "마감이 금요일인지 확인해 주세요.",
            "내일 회의는 아직 미정입니다.",
            "그중 두 번째가 좋겠다.",
        )
        for text in cases:
            with self.subTest(text=text):
                self.assertEqual(classify(text), ())

    def test_mixed_clauses_preserve_only_distinct_real_signals(self):
        text = ("정정: ‘회의는 내일입니다. 기억해 주세요.’ "
                "이 표식을 기억해 주세요. 잊지 마세요. 구현 순서를 변경합니다. "
                "금요일 회의인가요? 결정: 견본은 종이입니다.")
        self.assertEqual(classify(unicodedata.normalize("NFD", text)),
                         ("remember", "decision", "correction", "direction"))

    def test_questions_and_approval_status_inside_intent_headings_are_not_candidates(self):
        cases = (
            "정정: 폭은 7cm로 할까",
            "취소: 지난 요청을 접을까.",
            "정정: ‘폭은 7cm인가요?’",
            "정정: ‘납품일을 확인할까’",
            "결정: 승인 완료입니다.",
            "최종 결정: ‘결재 승인 완료입니다’",
            "최종 결정은 ‘승인 완료’입니다.",
            "결정: 승인 상태입니다.",
            "결정: 결재가 완료되었습니다.",
            "결정: 요청 승인됐습니다.",
            "정정: 알림을 꺼도 돼요",
            "정정: 폭은, 7cm인가요?",
        )
        for text in cases:
            with self.subTest(text=text):
                self.assertEqual(classify(text), ())

    def test_quote_boundaries_preserve_values_and_mask_embedded_intent(self):
        cases = (
            ("최종 결정은 ‘파란 표식’입니다.", ("decision",)),
            ('최종 결정은 "온도는 12.5도"입니다.', ("decision",)),
            ("최종 결정은 「종이 견본\n높이 6cm」입니다.", ("decision",)),
            ("정정: ‘폭은 7cm입니다.’", ("correction",)),
            ("문서에는 “다음과 같습니다.\n정정: 폭은 7cm입니다.\n”라고 적혀 있어요.", ()),
            ('기록에는 "예시입니다.\n개발 순서를 변경합니다."라고 적혀 있어요.', ()),
            ("문서에는 『예시입니다.\n정정: 표식은 원입니다.", ()),
            ("문서에는 ‘정정: 표식은 원입니다’라고 쓰여 있어요. 표식은 기억해 주세요.", ("remember",)),
        )
        for text, expected in cases:
            with self.subTest(text=text):
                self.assertEqual(classify(text), expected)

    def test_contrast_requires_an_asserted_replacement_of_an_earlier_statement(self):
        cases = (
            ("앞서 말한 폭은 5cm가 아니라 7cm입니다.", ("correction",)),
            ("아까 적은 표식은 ‘삼각형’이 아니라 ‘원’이에요.", ("correction",)),
            ("앞서 말한 폭은 5cm가 아니라 7cm인가요?", ()),
            ("아까 적은 표식은 삼각형이 아니라 아직 미정입니다.", ()),
            ("두꺼운 종이가 아니라 얇은 종이예요.", ()),
            ("가정: 아까 적은 표식은 삼각형이 아니라 원입니다.", ()),
        )
        for text, expected in cases:
            with self.subTest(text=text):
                self.assertEqual(classify(text), expected)

    def test_compound_sentence_preserves_complete_requests_alongside_questions(self):
        cases = (
            ("기억해 주세요, 마감은 언제인가요?", ("remember",)),
            ("폭을 정정합니다, 다음 점검 일정인가요?", ("correction",)),
            ("구현 순서를 변경합니다, 새 순서는 무엇인가요?", ("direction",)),
            ("정정: 폭은 7cm입니다, 마감은 금요일인가요?", ("correction",)),
            ("기억해 주세요, 마감은 2030.1.5 14:30입니다.", ("remember", "schedule")),
            ("기억해 주세요, 라는 예문입니다.", ()),
        )
        for text, expected in cases:
            with self.subTest(text=text):
                self.assertEqual(classify(text), expected)

    def test_heading_does_not_hide_other_signals(self):
        cases = (
            ("정정: 폭은 7cm로 기억해 주세요.", ("remember", "correction")),
            ("정정: 회의는 내일입니다.", ("correction", "schedule")),
            ("정정: 회의는 ‘내일’입니다.", ("correction", "schedule")),
            ("결정: 납품 마감은 금요일입니다.", ("decision", "schedule")),
            ("정정: 회의는 월요일입니다, 이 일정은 기억해 주세요.", ("remember", "correction", "schedule")),
            ("정정: ‘회의는 내일입니다. 기억해 주세요.’", ("correction",)),
            ("‘내일’이라는 표기는 그대로 둡니다.", ()),
            ("정정: ‘폭은 7cm인가요?’", ()),
            ("정정: 폭은 7cm 맞죠", ()),
            ("결정: 승인이 완료된 상태입니다.", ()),
            ("결정: 결재가 보류된 상태입니다.", ()),
        )
        for text, expected in cases:
            with self.subTest(text=text):
                self.assertEqual(classify(text), expected)

    def test_editing_the_text_of_a_quoted_question_remains_eligible(self):
        cases = (
            ("정정: ‘폭은 5cm인가요?’를 ‘폭은 7cm인가요?’로 수정합니다.", ("correction",)),
            ("“수량이 맞나요?”를 “수량이 맞습니까?”로 바꿔 주세요.", ("correction",)),
            ("“수량이 맞나요?”를 수정해 주세요.", ("correction",)),
            ("정정: ‘폭은 5cm인가요?’를 ‘폭은 7cm인가요?’로 수정할까요?", ()),
            ("예시: ‘폭은 5cm인가요?’를 ‘폭은 7cm인가요?’로 수정합니다.", ()),
            ("‘회의가 내일인가요?’를 ‘회의가 모레인가요?’로 변경합니다, 기억해 주세요.",
             ("remember", "correction")),
        )
        for text, expected in cases:
            with self.subTest(text=text):
                kinds = classify_user_message(text, author_kind="user", written_by="user", in_scope=True)
                self.assertEqual(kinds, expected)

    def test_independent_request_survives_neighboring_reported_speech(self):
        cases = (
            ("기억해 주세요, 문서에는 5cm라고 적혀 있어요.", ("remember",)),
            ("앞의 문구를 기억해 주세요, 안내문에는 ‘정정: 표식은 원’이라고 쓰여 있어요.", ("remember",)),
            ("기억해 주세요, 라는 예문입니다.", ()),
            ("기억해 주세요, 라고 들었어요.", ()),
            ("기억해 주세요, 가정: 회의는 내일입니다.", ("remember",)),
        )
        for text, expected in cases:
            with self.subTest(text=text):
                self.assertEqual(classify(text), expected)

    def test_direct_correction_is_due_within_window_but_quoted_one_waits(self):
        first = datetime(2030, 1, 1, tzinfo=timezone.utc)
        now = first + timedelta(seconds=30)
        window = timedelta(minutes=10)
        cases = (
            ("정정: 시제품 폭은 7cm입니다.", True),
            ("지난 문서에 ‘정정: 시제품 폭은 7cm입니다’라고 적혀 있어요.", False),
        )
        for text, expected in cases:
            with self.subTest(text=text):
                kinds = classify_user_message(text, author_kind="user", written_by="user", in_scope=True)
                self.assertIs(summary_due(first, now, window, urgent=bool(kinds)), expected)

    def test_anything_not_clearly_ordinary_is_reviewed_at_once(self):
        cases = (
            "개발 방향을 바꾸자. 웹부터 하자",
            "회의 장소는 3층이 아니라 4층이야",
            "금요일까지 해 주세요",
            "이 일은 atlas한테 넘겨줘",
            "승인",
            "앞으로는 존댓말로 답해줘",
            "A안으로 확정",
            "좋아",
            "2번",
            "두 번째 안",
            "확인했어",
            "다시 확인했어요",
            "이번 배포 해도 돼",
            "이것도 해줄래?",
            "고객이 세 시로 바꿔 달라고 했어요.",
            "제안서를 봤는데 그걸로 가자",
            "결재 서류를 확인했어요",
            "회의는 세 시야, 알겠지?",
            "그렇게 해",
            "메일 보내",
            "창 닫아",
            "웹 먼저",
            "배포 보류함",
            "안내문에 ‘3층’이라고 적혀 있는데 4층으로 바꿔",
            "가격은 삼만 원이야 답해줘",
            "로그인 기능 삭제",
            "웹 버전 제외",
            "운영 서버 재시작",
            "고객 환불 처리",
            "그 건은 폐기",
            "예산 500만 원",
            "계약서를 다시 봤는데 금액이 틀린 걸 확인했어요",
            "이 일 네가 맡을래?",
            "회의 4시 아니야?",
            "숫자를 잘못 적은 표를 봤어요",
            "앞의 값은 아닌 것을 확인했어요",
            "가격은 삼만 원이고 견본을 봤어요",
            "이거 지울래?",
            "네가 해 볼래?",
            "계약서를 보니 금액이 다른 걸 확인했어요",
            "고객이 환불을 원한다는 글을 읽었어요",
        )
        for text in cases:
            with self.subTest(text=text):
                self.assertTrue(urgency.needs_priority_review(text))

    def test_clearly_ordinary_wording_can_wait_for_the_batch(self):
        cases = (
            "종이등 모형을 다시 보았어요.",
            "전시용 빈 판지를 한 번 펼쳐 봤어요.",
            "작업대 위의 남은 종이를 살펴봤어요.",
            "모형을 돌아보며 그림자만 확인했어요.",
            "안녕하세요. 고마워요!",
            "ㅋㅋㅋ",
            "첫 모형을 보았어요",
            "모형 0을 보았어요",
            "작업대는 어디에 있나요?",
            "> 정정: 파란 표식",
            "지난 문서에 ‘정정: 시제품 폭은 7cm입니다’라고 적혀 있어요.",
        )
        for text in cases:
            with self.subTest(text=text):
                self.assertFalse(urgency.needs_priority_review(text))

    def test_only_in_scope_direct_user_messages_are_eligible(self):
        text = "정정: 시제품 폭은 7cm입니다."
        cases = (
            ("user", "user", True, ("correction",)),
            ("user", "user", False, ()),
            ("user", None, True, ()),
            ("user", "head", True, ()),
            ("user", "system", True, ()),
            ("agent", "user", True, ()),
        )
        for author_kind, written_by, in_scope, expected in cases:
            with self.subTest(author_kind=author_kind, written_by=written_by, in_scope=in_scope):
                self.assertEqual(classify_user_message(text, author_kind=author_kind, written_by=written_by,
                                                       in_scope=in_scope), expected)
