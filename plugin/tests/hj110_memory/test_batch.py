import unittest
from datetime import datetime, timedelta, timezone

from hj110_memory.batch import SummaryBatch, summary_batch, summary_due


class SummaryWindowTests(unittest.TestCase):
    def test_regular_arrivals_do_not_move_the_first_messages_deadline(self):
        first = datetime(2030, 1, 1, tzinfo=timezone.utc)
        window = timedelta(minutes=10)
        for minute in (0, 3, 7, 9):
            self.assertFalse(summary_due(first, first + timedelta(minutes=minute), window))
        self.assertTrue(summary_due(first, first + window, window))

    def test_urgent_item_bypasses_window_once_the_item_has_arrived(self):
        first = datetime(2030, 1, 1, tzinfo=timezone.utc)
        now = first + timedelta(seconds=30)
        window = timedelta(minutes=10)
        self.assertTrue(summary_due(first, now, window, urgent=True))
        self.assertFalse(summary_due(first, now, window))
        self.assertFalse(summary_due(now, first, window, urgent=True))


class SummaryBatchTests(unittest.TestCase):
    def test_near_limit_leaves_whole_next_message_for_next_batch(self):
        messages = ["가나다", "라마", "한글"]
        self.assertEqual(summary_batch(messages, limit=5), SummaryBatch(("가나다", "라마"), 2, 0))
        self.assertEqual(summary_batch(messages, limit=4), SummaryBatch(("가나다",), 1, 0))

    def test_long_message_resumes_without_losing_end_or_following_message(self):
        messages = ["가💡다 라\n마바끝", "둘째"]
        first = summary_batch(messages, limit=4)
        self.assertEqual(first, SummaryBatch(("가💡다 ",), 0, 4))
        second = summary_batch(messages, limit=4, offset=first.next_offset)
        self.assertEqual(second, SummaryBatch(("라\n마바",), 0, 8))
        third = summary_batch(messages[second.completed:], limit=4, offset=second.next_offset)
        self.assertEqual(third, SummaryBatch(("끝", "둘째"), 2, 0))
        self.assertEqual("".join(first.parts + second.parts + third.parts[:1]), messages[0])

    def test_short_remainder_can_share_the_next_batch(self):
        self.assertEqual(summary_batch(["12345", "AB"], limit=4, offset=4),
                         SummaryBatch(("5", "AB"), 2, 0))

    def test_empty_and_invalid_boundaries(self):
        self.assertEqual(summary_batch([], limit=1), SummaryBatch((), 0, 0))
        for messages, limit, offset in (([], 1, 1), (["한"], 1, -1), (["한"], 1, 2), (["한"], 0, 0)):
            with self.subTest(messages=messages, limit=limit, offset=offset), self.assertRaises(ValueError):
                summary_batch(messages, limit=limit, offset=offset)
