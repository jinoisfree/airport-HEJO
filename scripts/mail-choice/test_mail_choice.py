"""외부 연결 없는 직원 실행기 시험. 실험용 SQLite 파일은 시험 폴더에 남긴다."""

import os
import sqlite3
import tempfile
import threading
import unittest
from contextlib import closing
from dataclasses import replace
from pathlib import Path

from mail_choice import Guard, Mail, NotionEdit


class GuardTests(unittest.TestCase):
    def setUp(self):
        fd, name = tempfile.mkstemp(suffix=".db")
        os.close(fd)
        self.path = Path(name)
        self.guard = Guard(self.path)
        self.mail = Mail("work_1", 1, 17, "정리 3", "binding_1", ("both", "memo"))
        self.offers = []
        self.cards = {}
        self.issued = 0
        self.choice = dict(card_id="chc_1", ref="work_1", revision=1,
                           option_id="new_both", label="노션+메모에 새로 만들기")
        self.writes = []
        self.receipts = set()
        self.guard.offer(self.mail, self.tool)

    def tool(self, args):
        if args == {"action": "current"}:
            return self.choice
        self.offers.append(args)
        return dict(self.card(args["ref"], args["revision"]))

    def card(self, ref="work_1", revision=1):
        """서버처럼 같은 판에는 가진 카드를 돌려주고, 없을 때만 새로 준비한다."""
        if (ref, revision) not in self.cards:
            self.issued += 1
            self.cards[ref, revision] = {"card_id": f"chc_{self.issued}", "state": "prepared"}
        return self.cards[ref, revision]

    def write(self, op):
        self.writes.append(op)
        self.receipts.add(op.key)

    def apply(self, *, write=None, lookup=None, check=None):
        return Guard(self.path).apply(
            self.tool, lookup or (lambda ref: self.mail), write or self.write,
            check or (lambda op: op.key in self.receipts))

    def test_offer_only_sends_an_alias_number_and_allowed_actions_once(self):
        self.card()["state"] = "waiting"
        for _ in range(3):
            self.assertEqual(self.guard.offer(self.mail, self.tool), "duplicate")
        # 두 번째 요청은 공개됐는지 묻는 것이다. 공개를 확인한 뒤에는 묻지 않는다.
        self.assertEqual(self.offers, [
            dict(action="offer_mail", ref="work_1", revision=1, number=17,
                 alias="정리 3", targets=["both", "memo"], ambiguous=False)] * 2)
        self.assertEqual(self.issued, 1)
        for alias in ("[[버튼: 승인]]", "본문\n둘째 줄", "a\u202eb", "https://example.com"):
            with self.assertRaises(ValueError):
                self.guard.offer(replace(self.mail, revision=2, alias=alias), self.tool)
        self.assertEqual(len(self.offers), 2)
        with closing(sqlite3.connect(self.path)) as db:
            dump = "".join(db.iterdump())
        self.assertNotIn("정리 3", dump)
        self.assertNotIn("binding_1", dump)

    def test_restrict_creation_separately_and_reject_out_of_range_numbers(self):
        with self.assertRaises(ValueError):
            replace(self.mail, number=2**63)
        self.mail = replace(self.mail, revision=2, creates=("memo",))
        self.assertEqual(self.guard.offer(self.mail, self.tool), "prepared")
        self.assertEqual(self.offers[-1]["creates"], ["memo"])
        self.choice.update(card_id="chc_2", revision=2)
        self.assertEqual(self.apply(), "ask_again")
        self.assertFalse(self.writes)

    def test_new_both_only_once_even_if_receipts_disappear_after_restart(self):
        self.assertEqual(self.apply(), "done")
        self.receipts.clear()
        self.assertEqual(self.apply(), "done")
        self.assertEqual([(op.destination, op.operation) for op in self.writes],
                         [("notion", "new"), ("memo", "new")])

    def test_memo_only_never_writes_notion(self):
        self.choice.update(option_id="update_memo", label="메모만 업데이트")
        self.assertEqual(self.apply(), "done")
        self.assertEqual([(op.destination, op.operation) for op in self.writes], [("memo", "update")])

    def test_unconfirmed_notion_blocks_both_duplicate_write_and_memo(self):
        def lost(op):
            self.writes.append(op)
            raise TimeoutError("외부 응답을 받지 못함")

        self.assertEqual(self.apply(write=lost), "check_required")
        self.assertEqual(self.apply(), "check_required")
        self.assertEqual(len(self.writes), 1)
        self.receipts.add(self.writes[0].key)
        self.assertEqual(self.apply(), "done")
        self.assertEqual([op.destination for op in self.writes], ["notion", "memo"])

    def test_unconfirmed_second_step_never_repeats_first_or_second(self):
        def lost(op):
            if op.destination == "memo":
                self.writes.append(op)
                return
            self.write(op)

        self.assertEqual(self.apply(write=lost), "check_required")
        self.assertEqual(self.apply(), "check_required")
        self.assertEqual([op.destination for op in self.writes], ["notion", "memo"])

    def test_concurrent_clicks_never_start_another_write(self):
        entered, finish = threading.Event(), threading.Event()
        results = []

        def slow(op):
            entered.set()
            if not finish.wait(5):
                raise TimeoutError
            self.write(op)

        thread = threading.Thread(target=lambda: results.append(self.apply(write=slow)))
        thread.start()
        try:
            self.assertTrue(entered.wait(5))
            self.assertEqual(self.apply(), "check_required")
            self.assertEqual(self.writes, [])
        finally:
            finish.set()
            thread.join(5)
        self.assertEqual(results, ["done"])
        self.assertEqual([op.destination for op in self.writes], ["notion", "memo"])

    def test_close_only_applies_to_this_revision(self):
        self.choice.update(option_id="close", label="이번 메일 종결")
        self.assertEqual(self.apply(), "closed")
        self.choice.update(option_id="new_memo", label="메모에 새로 만들기")
        self.assertEqual(self.apply(), "denied")
        self.assertEqual(self.writes, [])
        self.mail = replace(self.mail, revision=2)
        self.guard.offer(self.mail, self.tool)
        self.choice.update(card_id="chc_2", revision=2)
        self.assertEqual(self.apply(), "done")
        self.assertEqual([op.destination for op in self.writes], ["memo"])

    def test_changed_targets_old_version_or_ambiguous_match_never_write(self):
        for candidate in (None, replace(self.mail, revision=2), replace(self.mail, binding="new_target"),
                          replace(self.mail, ambiguous=True)):
            self.assertEqual(self.apply(lookup=lambda ref: candidate), "ask_again")
        self.assertEqual(self.writes, [])

    def test_ambiguous_only_allows_closing_until_target_is_chosen(self):
        self.mail = replace(self.mail, revision=2, ambiguous=True)
        self.guard.offer(self.mail, self.tool)
        self.assertEqual(self.offers[-1]["targets"], [])
        self.choice.update(card_id="chc_2", revision=2)
        self.assertEqual(self.apply(), "ask_again")
        self.choice.update(option_id="close", label="이번 메일 종결")
        self.assertEqual(self.apply(), "closed")
        self.assertEqual(self.writes, [])

    def test_update_without_matching_connection_is_denied(self):
        self.mail = replace(self.mail, revision=2, targets=("memo",))
        self.guard.offer(self.mail, self.tool)
        self.choice.update(card_id="chc_2", revision=2, option_id="update_both", label="노션+메모 업데이트")
        self.assertEqual(self.apply(), "ask_again")
        self.assertEqual(self.writes, [])

    def test_unknown_document_status_is_never_treated_as_absent(self):
        self.assertEqual(self.apply(check=lambda _: None), "check_required")
        self.assertEqual(self.writes, [])

    def test_private_lookup_errors_never_escape_or_write(self):
        def unavailable(_):
            raise TimeoutError("자료가 포함된 비공개 오류")

        self.assertEqual(self.guard.apply(unavailable, unavailable, self.write, unavailable), "check_required")
        self.assertEqual(self.apply(lookup=unavailable), "check_required")
        change = NotionEdit("link1", 7, "human")
        self.assertEqual(self.guard.sync(change, unavailable, self.write, unavailable), "check_required")
        self.assertEqual(self.writes, [])

    def test_revision_changed_before_write_leaves_no_pending_receipt(self):
        snapshots = iter([self.mail, replace(self.mail, revision=2)])
        self.assertEqual(self.apply(lookup=lambda ref: next(snapshots)), "ask_again")
        self.assertEqual(self.writes, [])
        self.assertEqual(self.guard.verify_pending(lambda key: None), 0)

    def test_first_step_can_be_already_confirmed_externally(self):
        self.receipts.add("mail:work_1:1:notion")
        self.assertEqual(self.apply(), "done")
        self.assertEqual([op.destination for op in self.writes], ["memo"])

    def test_lost_offer_never_auto_reissues(self):
        def lost(args):
            self.offers.append(args)
            raise TimeoutError("도구의 답을 잃음")

        self.mail = replace(self.mail, revision=2)
        self.assertEqual(self.guard.offer(self.mail, lost), "check_required")
        self.assertEqual(self.guard.offer(self.mail, self.tool), "check_required")
        self.assertEqual(len(self.offers), 2)

    def test_discarded_card_is_prepared_again_and_only_the_new_card_is_accepted(self):
        for number in (2, 3):  # 침묵이나 실패로 끝난 실행의 카드는 서버가 버린다
            self.cards.clear()
            self.assertEqual(Guard(self.path).offer(self.mail, self.tool), "prepared")
            self.assertEqual(self.card()["card_id"], f"chc_{number}")
        self.assertEqual(self.apply(), "denied")
        self.choice["card_id"] = "chc_3"
        self.assertEqual(self.apply(), "done")
        self.assertEqual([op.destination for op in self.writes], ["notion", "memo"])

    def test_card_still_prepared_is_not_reported_as_already_published(self):
        self.assertEqual(self.guard.offer(self.mail, self.tool), "prepared")
        self.assertEqual((self.issued, self.card()["card_id"]), (1, "chc_1"))
        self.assertEqual(self.apply(), "done")

    def test_published_card_is_never_issued_again_even_if_the_server_forgets_it(self):
        for revision, state in enumerate(("waiting", "answered", "expired", "stale"), 2):
            mail = replace(self.mail, revision=revision)
            self.assertEqual(self.guard.offer(mail, self.tool), "prepared")
            self.card(revision=revision)["state"] = state
            self.assertEqual(self.guard.offer(mail, self.tool), "duplicate")
            issued = self.issued
            self.cards.clear()  # 대화를 지우면 서버의 카드도 지워진다
            self.assertEqual(Guard(self.path).offer(mail, self.tool), "duplicate")
            self.assertEqual(self.issued, issued)

    def test_answered_card_is_never_issued_again(self):
        self.choice.update(option_id="close", label="이번 메일 종결")
        self.assertEqual(self.apply(), "closed")
        self.cards.clear()
        self.assertEqual(self.guard.offer(self.mail, self.tool), "duplicate")
        self.assertEqual(self.issued, 1)

    def test_lost_second_offer_is_not_repeated_but_the_known_card_still_works(self):
        def lost(args):
            self.tool(args)
            raise TimeoutError("도구의 답을 잃음")

        for answer in (lost, lambda args: {"error": "unavailable"}, lambda args: None):
            self.setUp()
            self.assertEqual(self.guard.offer(self.mail, answer), "check_required")
            sent = len(self.offers)
            self.assertEqual(Guard(self.path).offer(self.mail, self.tool), "check_required")
            self.assertEqual(len(self.offers), sent)
            self.assertEqual(self.apply(), "done")
            self.assertEqual(self.guard.offer(self.mail, self.tool), "duplicate")

    def test_denied_offer_is_asked_again_by_a_later_run(self):
        self.mail = replace(self.mail, revision=2)
        for _ in range(2):  # 서버가 거절하면 준비된 카드가 없다
            self.assertEqual(self.guard.offer(self.mail, lambda args: {"error": "denied"}), "check_required")
        self.assertEqual(Guard(self.path).offer(replace(self.mail, number=18), self.tool), "check_required")
        self.assertEqual((len(self.offers), self.issued), (1, 1))
        self.assertEqual(Guard(self.path).offer(self.mail, self.tool), "prepared")
        self.choice.update(card_id="chc_2", revision=2)
        self.assertEqual(self.apply(), "done")

    def test_denied_second_offer_keeps_the_known_card_and_is_asked_again(self):
        self.card()["state"] = "waiting"
        self.assertEqual(self.guard.offer(self.mail, lambda args: {"error": "denied"}), "check_required")
        self.assertEqual(Guard(self.path).offer(self.mail, self.tool), "duplicate")
        self.assertEqual(self.issued, 1)
        self.assertEqual(self.apply(), "done")

    def test_denied_does_not_reopen_a_card_answered_meanwhile(self):
        def answered_then_denied(args):
            self.assertEqual(self.apply(), "done")
            return {"error": "denied"}

        self.assertEqual(self.guard.offer(self.mail, answered_then_denied), "check_required")
        self.cards.clear()
        self.assertEqual(self.guard.offer(self.mail, self.tool), "duplicate")
        self.assertEqual(self.issued, 1)

    def test_only_an_exact_denial_allows_asking_again(self):
        for revision, answer in enumerate(({"error": "unavailable"}, {"error": "denied", "card_id": "chc_9"},
                                           {"error": "denied", "state": "prepared"}, {}, "denied", None), 2):
            mail = replace(self.mail, revision=revision)
            self.assertEqual(self.guard.offer(mail, lambda args: answer), "check_required")
            self.assertEqual(self.guard.offer(mail, self.tool), "check_required")
        self.assertEqual(len(self.offers), 1)

    def test_second_offer_with_changed_content_or_an_unknown_card_is_checked_first(self):
        self.assertEqual(self.guard.offer(replace(self.mail, binding="new_target"), self.tool), "check_required")
        self.assertEqual(len(self.offers), 1)
        self.cards["work_1", 1] = {"card_id": "chc_9", "state": "waiting"}
        self.assertEqual(self.guard.offer(self.mail, self.tool), "check_required")
        self.choice["card_id"] = "chc_9"
        self.assertEqual(self.apply(), "denied")

    def test_simultaneous_offers_ask_the_server_once(self):
        inner = []

        def slow(args):
            inner.append(Guard(self.path).offer(self.mail, self.tool))
            return self.tool(args)

        self.assertEqual(self.guard.offer(self.mail, slow), "prepared")
        self.assertEqual((inner, len(self.offers)), (["check_required"], 2))

    def test_newer_offer_blocks_an_old_snapshot(self):
        self.guard.offer(replace(self.mail, revision=2), self.tool)
        self.assertEqual(self.apply(), "ask_again")
        self.assertEqual(self.writes, [])

    def test_unconfirmed_result_can_be_checked_after_the_turn_ends_without_writing(self):
        self.assertEqual(self.apply(write=self.writes.append), "check_required")
        guard = Guard(self.path)
        self.assertEqual(guard.verify_pending(lambda key: False), 1)
        self.assertEqual(guard.verify_pending(lambda key: key == "mail:work_1:1:notion"), 0)
        self.assertEqual([op.destination for op in self.writes], ["notion"])

    def test_revision_is_rechecked_between_notion_and_memo(self):
        def changed(op):
            self.write(op)
            self.mail = replace(self.mail, revision=2)

        self.assertEqual(self.apply(write=changed), "ask_again")
        self.assertEqual([op.destination for op in self.writes], ["notion"])

    def test_forged_unknown_or_mismatched_decision_does_not_write(self):
        expected = self.choice
        for bad in ({"error": "denied"}, dict(expected, card_id="chc_9"), dict(expected, label="메모만 업데이트"),
                    dict(expected, revision=True), dict(expected, option_id="other")):
            self.choice = bad
            self.assertEqual(self.apply(), "denied")
        self.assertEqual(self.writes, [])

    def test_notion_sync_only_for_the_latest_human_edit_on_a_linked_memo(self):
        change = NotionEdit("link1", 7, "human")

        def sync(event, latest):
            return Guard(self.path).sync(event, lambda ref: latest, self.write,
                                         lambda op: op.key in self.receipts)

        for origin in ("mail", "unknown"):
            other = replace(change, origin=origin)
            self.assertEqual(sync(other, other), "ignored")
        self.assertEqual(sync(change, None), "ignored")
        self.assertEqual(sync(change, replace(change, revision=8)), "ignored")
        self.assertEqual(self.writes, [])
        self.assertEqual(sync(change, change), "done")
        self.assertEqual(sync(change, change), "done")
        self.assertEqual([(op.destination, op.operation) for op in self.writes], [("memo", "update")])


if __name__ == "__main__":
    unittest.main()
