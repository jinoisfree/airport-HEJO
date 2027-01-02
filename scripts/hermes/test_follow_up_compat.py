"""실제 Hermes 없이 후속 답 검사의 판정·관측 정리·가짜 모델 각본·인자 거절만 시험한다."""
import copy
import io
import os
import subprocess
import sys
import tempfile
import time
import unittest
from contextlib import redirect_stdout
from pathlib import Path
from unittest.mock import patch

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import compat_follow_up as follow
import fake_model_server as model

AUTO = "process_complete"


def start(at, key, kind=None):
    return {"at": at, "type": "message.start", "admission_id": key, "display_kind": kind}


def tool(at, key):
    return {"at": at, "type": "tool.start", "admission_id": key}


def complete(at, key, *found, outcome=None):
    return {"at": at, "type": "message.complete", "admission_id": key, "outcome": outcome,
            "status": None if outcome else "complete", "empty": not found, "marks": list(found)}


def row(seen, closed, of=None, state="done", error=None):
    return {"seen": seen, "closed": closed, "follow_up_of": of, "state": state, "error": error}


def record(raw, users, replies, deliveries, sent, **times):
    """`replies`는 (전달, 표식…) 묶음이다. 화면 이벤트는 메시지마다 생성·완료를 한 번씩 넣는다."""
    messages = [{"id": f"u{i}", "seq": i, "author": "user", "delivery": None, "state": "completed", "marks": []}
                for i in range(users)]
    messages += [{"id": f"m{i}", "seq": users + i, "author": "agent", "delivery": key, "state": "completed", "marks": list(found),
                  **({"flag": True} if deliveries[key]["follow_up_of"] else {})}
                 for i, (key, *found) in enumerate(replies)]
    sse = [{"type": "message.created", "message": m["id"]} for m in messages]
    sse += [{"type": "message.completed", "message": m["id"]} for m in messages if m["author"] == "agent"]
    return {"raw": raw, "messages": messages, "deliveries": deliveries, "sse": sse, "sent": sent, "times": times,
            "silent_served": True}


def late(first, result, **times):
    return record([start(1, "a"), tool(2, "a"), complete(3, "a", first), start(10, "b", AUTO), complete(11, "b", result)],
                  1, [("d1", first), ("d2", result)], {"d1": row(0, 3.1), "d2": row(10.1, 11.1, "d1")}, ["d1"], **times)


def cut(mark, done, **times):
    """재시작으로 끊긴 질문. 다시 켠 HEJO가 이어 들어 원래 전달의 답 하나로 끝난다."""
    return {**record([start(1, "a"), complete(done, "a", mark)], 1, [("d1", mark)], {"d1": row(0, 11)}, ["d1"], **times),
            "left": ["running"]}


def automation(at, *keys):
    return {"at": at, "type": "session.info", "admission_id": None, "queued": [True], "automation": list(keys)}


GOOD = {
    "F6": record([start(1, "a"), complete(2, "a", "HEJO_F6_FIRST"), automation(4, "b"), start(5, "b"),
                  complete(6, "b", "HEJO_F6_WATCH")],
                 1, [("d1", "HEJO_F6_FIRST"), ("d2", "HEJO_F6_WATCH")], {"d1": row(0, 2), "d2": row(5.1, 6.1, "d1")}, ["d1"]),
    "F8": {**record([start(1, "a"), complete(2, "a", "HEJO_F8_FIRST"), start(5, "b", AUTO), complete(6, "b", "HEJO_F8_ONE"),
                     start(7, "c", AUTO), complete(8, "c", "HEJO_F8_TWO")],
                    1, [("d1", "HEJO_F8_FIRST"), ("d2", "HEJO_F8_ONE"), ("d3", "HEJO_F8_TWO")],
                    {"d1": row(0, 2), "d2": row(9.1, 9.1, "d1"), "d3": row(9.2, 9.2, "d1")}, ["d1"],
                    down=4, up=9, back=10, again=20),
           "shown": ["HEJO_F8_ONE", "HEJO_F8_TWO"]},
    "F9": {**cut("HEJO_F9_RESULT", 10, down=4, up=7, back=8), "also": cut("HEJO_F9_DOWN", 5, down=4, up=7, back=8)},
    "F10": {**record([start(1, "a"), complete(2, "a", "HEJO_F10_FIRST"), start(5, "b", AUTO),
                      {"at": 6, "type": "approval.request", "admission_id": "b"}, complete(12, "b", "HEJO_F10_RESULT")],
                     1, [("d1", "HEJO_F10_FIRST"), ("d2", "HEJO_F10_RESULT")], {"d1": row(0, 2), "d2": row(9.1, 12.1, "d1")}, ["d1"],
                     down=4, up=8, back=9),
            "pending": [{"id": "p", "delivery": "d2"}], "denied": 200, "pending_left": 0},
    "F1": late("HEJO_F1_FIRST", "HEJO_FOLLOW_RESULT"),
    "F2": record([start(1, "a"), complete(2, "a", "HEJO_F2_FIRST"), start(5, "b", AUTO), tool(6, "b"),
                  complete(9, "b", "HEJO_F2_AUTO"), start(10, "c"), complete(11, "c", "HEJO_F2_SECOND"),
                  start(12, "d"), complete(13, "d", "HEJO_F2_THIRD")],
                 3, [("d1", "HEJO_F2_FIRST"), ("d4", "HEJO_F2_AUTO"), ("d2", "HEJO_F2_SECOND"), ("d3", "HEJO_F2_THIRD")],
                 {"d1": row(0, 2), "d4": row(5.1, 9.1, "d1"), "d2": row(7, 11), "d3": row(8, 13)}, ["d1", "d2", "d3"],
                 sent2=7, sent3=8),
    "F3": record([start(1, "a"), tool(2, "a"), complete(5, "b", outcome="cancelled"), complete(8, "a", "HEJO_F3_OWN"),
                  start(9, "c", AUTO), complete(10, "c", "HEJO_F3_RESULT")],
                 1, [("d1", "HEJO_F3_OWN"), ("d2", "HEJO_F3_RESULT")],
                 {"d1": row(0, 8.1), "d2": row(9.1, 10.1, "d1")}, ["d1"], released=7),
    "F4": record([start(1, "a"), complete(2, "a", "HEJO_F4_FIRST"), start(5, "b", AUTO), complete(6, "b", "NO_REPLY")],
                 1, [("d1", "HEJO_F4_FIRST")], {"d1": row(0, 2)}, ["d1"]),
    "F5": late("HEJO_F5_FIRST", "HEJO_F5_RESULT", rebuilt=8),
    "F7": {**record([start(1, "a"), tool(2, "a"), complete(3, "a", "HEJO_F7_FIRST"), start(5, "b", AUTO),
                     {"at": 7, "type": "session.info", "admission_id": None, "queued": [False]},
                     complete(9, "b", "HEJO_F7_AUTO"), start(10, "c"), dict(tool(11, "c"), secure=True),
                     complete(12, "c", "HEJO_F7_SECOND")],
                    2, [("d1", "HEJO_F7_FIRST"), ("d3", "HEJO_F7_AUTO"), ("d2", "HEJO_F7_SECOND")],
                    {"d1": row(0, 3.1), "d3": row(5.1, 9.1, "d1"), "d2": row(6, 12.1)}, ["d1", "d2"]),
           "calls": [{"delivery": "d2", "live": True}]},
}
GOOD["F10"]["sse"].append({"type": "approval.requested", "message": None})


class JudgeTests(unittest.TestCase):
    def fails(self, scene, change, reason):
        rec = copy.deepcopy(GOOD[scene])
        change(rec)
        ok, why = follow.JUDGES[scene](rec)
        self.assertFalse(ok, scene)
        self.assertIn(reason, why)
        self.assertEqual(reason == follow.UNMET, why.startswith(follow.UNMET), why)

    def test_good_records_pass(self):
        for scene, rec in GOOD.items():
            with self.subTest(scene):
                self.assertEqual(follow.JUDGES[scene](rec), (True, ""))

    def test_f2_user_batch_requires_original_request_and_both_visible_answers(self):
        rec = copy.deepcopy(GOOD["F2"])
        rec["raw"][-4:] = [start(10, "c"), complete(11, "c", "HEJO_F2_SECOND", "HEJO_F2_THIRD")]
        rec["f2_model"] = ["follow_f2_bundle"]
        rec["f2_admissions"] = [("c", "d3", ["d3"])]
        rec["gone"] = 0
        for message, label, seq in zip(rec["messages"], ("f2", "f2b", "f2c"), (1, 3, 4)):
            message.update(question=label, seq=seq)
        rec["messages"][3]["seq"] = 2
        rec["messages"][4]["seq"] = 5
        rec["messages"].pop(5)
        rec["messages"][-1].update(seq=6, marks=["HEJO_F2_SECOND", "HEJO_F2_THIRD"])
        rec["sse"] = [event for event in rec["sse"] if event["message"] != "m2"]
        rec["sse"][-1]["delivery"] = "d3"
        rec["sse"].append({"type": "message.completed", "message": "m3", "delivery": "d2"})
        rec["deliveries"]["d1"].update(message_id="u0", reply_message_id="m0")
        rec["deliveries"]["d2"].update(message_id="u1", reply_message_id="m3", steer_of="d3")
        rec["deliveries"]["d3"].update(message_id="u2", reply_message_id="m3")
        rec["deliveries"]["d4"].update(reply_message_id="m1")
        self.assertEqual(follow.judge_f2(rec), (True, ""))
        for change, reason in (
            (lambda r: r.update(f2_model=["follow_f2c"]), "한 모델 요청"),
            (lambda r: r.update(f2_model=["follow_f2_invalid"]), "한 모델 요청"),
            (lambda r: r["f2_model"].append("follow_f2_bundle"), "한 모델 요청"),
            (lambda r: r.update(f2_admissions=[("c", "d2", ["d2", "d3"])]), "원본 묶음 접수"),
            (lambda r: r.update(f2_admissions=[("d", "d3", ["d3"])]), "원본 묶음 접수"),
            (lambda r: r["raw"].append(complete(12, "c", "HEJO_F2_SECOND", "HEJO_F2_THIRD")), "원본 묶음 접수"),
            (lambda r: r["raw"][-1].update(marks=["HEJO_F2_THIRD"]), "원본 묶음 접수"),
            (lambda r: r["deliveries"]["d4"].update(follow_up_of="d2"), "후속 전달에 있지 않음"),
            (lambda r: r["deliveries"]["d2"].update(reply_message_id="elsewhere"), "공유 답 ID"),
            (lambda r: r["messages"][1].update(seq=7), "사용자 글 순서"),
            (lambda r: r["messages"][-1]["marks"].reverse(), "다른 답이 붙음"),
            (lambda r: r["sse"].append(r["sse"][-1]), "대표 답 생성·완료"),
            (lambda r: r["sse"].pop(), "대표 답 생성·완료"),
            (lambda r: r["sse"][-1].update(delivery="d3"), "대표 답 생성·완료"),
            (lambda r: r["sse"][-2].update(message="m1"), "대표 답 생성·완료"),
        ):
            with self.subTest(reason=reason):
                changed = copy.deepcopy(rec)
                change(changed)
                passed, message = follow.judge_f2(changed)
                self.assertFalse(passed)
                self.assertIn(reason, message)

    def test_missing_condition_is_failure_even_when_screen_looks_right(self):
        def drop(key):
            return lambda rec: rec.update(raw=[e for e in rec["raw"] if e["admission_id"] != key])

        self.assertEqual(GOOD.keys(), follow.SCENES.keys())
        for scene in GOOD:
            with self.subTest(scene):
                self.fails(scene, drop("a" if scene == "F9" else "b"), follow.UNMET)
        self.fails("F2", lambda rec: rec["times"].update(sent3=9.5), follow.UNMET)
        self.fails("F2", lambda rec: rec["raw"].pop(3), follow.UNMET)  # 자동 차례의 도구 호출
        self.fails("F3", lambda rec: rec["raw"][2].update(at=8.5), follow.UNMET)  # 내 차례가 끝난 뒤의 취소
        self.fails("F4", lambda rec: rec.update(silent_served=False), follow.UNMET)
        self.fails("F5", lambda rec: rec["times"].update(rebuilt=10.5), follow.UNMET)
        self.fails("F1", lambda rec: rec["raw"][3].update(display_kind="internal_notification"), follow.UNMET)

    def test_secure_input_condition(self):
        def hidden(rec):  # 도구가 보이지 않아 글로만 답함. 연결 함수가 불렸다고 적혀 있어도 통과가 아니다
            del rec["raw"][7]

        self.fails("F7", hidden, follow.UNMET)
        self.fails("F7", lambda rec: rec["raw"][7].update(secure=False), follow.UNMET)  # 다른 도구만 부름
        self.fails("F7", lambda rec: rec["raw"][7].update(admission_id="b"), follow.UNMET)  # 자동 차례가 부름
        self.fails("F7", lambda rec: rec["raw"][7].update(admission_id="a"), follow.UNMET)  # 첫 질문이 부름
        self.fails("F7", lambda rec: rec["raw"].pop(4), follow.UNMET)  # 대기열에 없었음
        self.fails("F7", lambda rec: rec["raw"][4].update(queued=[True]), follow.UNMET)  # 줄 선 것은 알림뿐
        for at in (0.5, 9.5):  # 질문 1의 옛 대기 상태, 자동 차례가 끝난 뒤 접수
            self.fails("F7", lambda rec: rec["raw"][4].update(at=at), follow.UNMET)
        self.fails("F7", lambda rec: rec["raw"][2].update(at=8), follow.UNMET)  # 질문 1이 끝나기 전에 시작한 자동 차례
        self.fails("F7", lambda rec: (hidden(rec), rec["sent"].pop()), follow.UNMET)  # 질문 2를 보내지 못함

    def test_secure_input_failures(self):
        self.fails("F7", lambda rec: rec["calls"].clear(), "0회 불림")
        self.fails("F7", lambda rec: rec["calls"].append(dict(rec["calls"][0])), "2회 불림")
        for other in ("d1", "d3"):
            self.fails("F7", lambda rec: rec["calls"][0].update(delivery=other), "질문 2가 아닌 전달")
        self.fails("F7", lambda rec: rec["calls"][0].update(live=False), "권한이 살아 있지 않음")
        self.fails("F7", lambda rec: rec["deliveries"]["d2"].update(state="failed", error="interrupted"), "질문 2: 전달이 failed")
        self.fails("F7", lambda rec: rec["messages"][4].update(marks=["HEJO_F7_AUTO"]), "질문 2: 다른 답이 붙음")
        self.fails("F7", lambda rec: rec["messages"].pop(3), "답이 뜨지 않음")
        self.fails("F7", lambda rec: rec["deliveries"]["d3"].update(follow_up_of=None), "후속 전달에 있지 않음")

    def test_secure_input_in_a_joined_turn(self):
        """Hermes가 알림과 질문 2를 한 차례로 묶은 기록(v1.0.7). 이벤트에는 알림의 번호만 찍힌다."""
        good = {**record([start(1, "a"), tool(2, "a"), complete(3, "a", "HEJO_F7_FIRST"), start(4, "b"),
                          {"at": 4, "type": "session.info", "admission_id": "b", "queued": [], "automation": ["b"],
                           "started": [("b", True, 2), ("c", False, 2)]},
                          dict(tool(5, "b"), secure=True), complete(8, "b", "HEJO_F7_SECOND")],
                         2, [("d1", "HEJO_F7_FIRST"), ("d2", "HEJO_F7_SECOND")],
                         {"d1": row(0, 3.1), "d2": row(3.2, 8.1)}, ["d1", "d2"]),
                "calls": [{"delivery": "d2", "live": True}]}
        self.assertEqual(follow.judge_f7(good), (True, ""))

        def fails(change, reason):
            rec = copy.deepcopy(good)
            change(rec)
            ok, why = follow.judge_f7(rec)
            self.assertFalse(ok)
            self.assertIn(reason, why)
            self.assertEqual(reason == follow.UNMET, why.startswith(follow.UNMET), why)

        fails(lambda rec: rec["raw"][5].update(secure=False), follow.UNMET)
        fails(lambda rec: rec["raw"][3].update(at=2.5), follow.UNMET)  # 질문 1이 끝나기 전에 시작한 차례
        fails(lambda rec: rec["raw"][4].update(started=[("b", True, 2), ("c", False, 3)]), follow.UNMET)  # 묶이지 않았다
        # 묶음을 모르는 플러그인: 질문 2가 끝나지 않고 연결 함수도 불리지 않는다
        fails(lambda rec: rec["deliveries"]["d2"].update(state="running", closed=None), "질문 2: 전달이 running")
        fails(lambda rec: rec["calls"].clear(), "0회 불림")
        fails(lambda rec: rec["calls"][0].update(live=False), "권한이 살아 있지 않음")

        def twice(rec):  # 알림의 답이 따로 한 번 더 떴다
            rec["deliveries"]["d3"] = row(4, 8, "d1")
            rec["messages"].append(dict(rec["messages"][-1], id="again", delivery="d3"))

        fails(twice, "메시지 수가 다름")

    def test_joined_needs_a_notice_and_a_question_of_one_turn(self):
        for rows in ([("a", True, 1), ("b", True, 1)], [("a", False, 1), ("b", False, 1)], [("a", True, 1), ("b", False, 2)], []):
            self.assertEqual(follow.joined([{"started": rows}, {}]), set())
        self.assertEqual(follow.joined([{}, {"started": [("a", False, 1), ("n", True, 1), ("x", True, 2)]}]), {"a", "n"})

    def lose(self, *keys):
        """그 전달들이 화면과 DB에 생기지 않은 기록(옛 플러그인)."""
        def change(rec):
            for part in (rec, *([rec["also"]] if "also" in rec else [])):
                part["messages"] = [m for m in part["messages"] if m["delivery"] not in keys]
                for key in keys:
                    part["deliveries"].pop(key, None)
        return change

    def test_watch_notice(self):
        self.fails("F6", self.lose("d2"), "답이 뜨지 않음")
        self.fails("F6", lambda rec: rec["raw"][2].update(automation=[]), follow.UNMET)  # 자동 차례라는 근거가 없음
        self.fails("F6", lambda rec: rec["raw"][3].update(at=1.5), follow.UNMET)
        # 종류를 함께 보내는 Hermes에서도 같은 판정이다
        rec = copy.deepcopy(GOOD["F6"])
        rec["raw"][3]["display_kind"] = AUTO
        self.assertEqual(follow.judge_f6(rec), (True, ""))

    def test_finished_while_down(self):
        self.fails("F8", self.lose("d2", "d3"), "답 1: Hermes의 차례는 끝났으나 답이 뜨지 않음")
        self.fails("F8", self.lose("d3"), "답 2: Hermes의 차례는 끝났으나 답이 뜨지 않음")
        self.fails("F8", lambda rec: rec.update(shown=[]), "처음 다시 켠 뒤 뜬 답이 0개")  # 두 번째에야 뜸
        self.fails("F8", lambda rec: rec["shown"].reverse(), "순서가 다름")
        self.fails("F8", lambda rec: rec["messages"][2].update(seq=9), "두 번째로 다시 켠 뒤 답의 순서가 다름")
        self.fails("F8", lambda rec: rec["messages"].append(dict(rec["messages"][-1], id="again")), "2번 뜸")
        for change in ({"up": 7.5}, {"down": 5.5}):  # 켜진 뒤 끝남, 내리기 전에 시작함
            self.fails("F8", lambda rec: rec["times"].update(change), follow.UNMET)
        self.fails("F8", lambda rec: rec["times"].pop("again"), follow.UNMET)
        self.fails("F8", lambda rec: rec["times"].update(again=float("inf")), follow.UNMET)  # 다시 켰지만 듣지 않았다

    def test_question_cut_by_restart(self):
        def closed_by_restart(rec):  # 재시작이 원래 전달을 닫고 답은 후속 전달로 떴다
            rec["deliveries"].update(d1=row(0, 7, state="failed", error="interrupted"), d2=row(7.1, 11, "d1"))
            rec["messages"].append(dict(rec["messages"][-1], id="again", delivery="d2"))
            rec["messages"][1].update(state="cancelled", marks=[])

        self.fails("F9", closed_by_restart, "다시 켠 뒤 끝난 질문: 전달이 failed(interrupted)")
        self.fails("F9", lambda rec: closed_by_restart(rec["also"]), "꺼진 사이 끝난 질문: 전달이 failed(interrupted)")
        self.fails("F9", lambda rec: rec["deliveries"]["d1"].update(state="running"), "전달이 running")
        self.fails("F9", lambda rec: rec["messages"][1].update(marks=[]), "빈 답으로 닫힘")
        self.fails("F9", lambda rec: rec["also"]["messages"].append(dict(rec["also"]["messages"][-1], id="again")), "답이 하나가 아님")

        def answered_twice(rec):  # 이어 들은 답이 후속 답으로 한 번 더 떴다
            rec["deliveries"]["d2"] = row(8, 11, "d1")
            rec["messages"].append(dict(rec["messages"][-1], id="again", delivery="d2"))

        self.fails("F9", answered_twice, "메시지 수가 다름(내 글 1/1, 답 2/1)")
        self.fails("F9", lambda rec: rec.update(left=["failed"]), follow.UNMET)  # 내려가면서 닫힘
        self.fails("F9", lambda rec: rec["times"].update(back=11), follow.UNMET)
        self.fails("F9", lambda rec: rec["also"]["raw"][1].update(at=7.5), follow.UNMET)
        self.fails("F9", lambda rec: (rec["times"].clear(), rec.update(left=[])), follow.UNMET)  # 내리지 못함

    def test_request_raised_while_down(self):
        def unseen(rec):  # 답할 수 없어 차례가 멈춘 채다. 조건은 일어났으므로 결과의 실패다
            self.lose("d2")(rec)
            rec.update(pending=[], denied=None)
            rec["raw"].pop()

        self.fails("F10", unseen, "허락이 대기 목록에 뜨지 않음")
        self.fails("F10", lambda rec: rec["pending"].append({"id": "q", "delivery": "d2"}), "허락이 2개")
        self.fails("F10", lambda rec: rec["sse"].append(rec["sse"][-1]), "approval.requested가 2개")
        self.fails("F10", lambda rec: rec["pending"][0].update(delivery="d1"), "후속 전달에 있지 않음")
        self.fails("F10", lambda rec: rec.update(denied=409), "HTTP 409")
        self.fails("F10", lambda rec: rec["raw"].pop(), "끝나지 않음")
        self.fails("F10", lambda rec: rec.update(pending_left=1), "대기 목록에 남음")
        self.fails("F10", lambda rec: rec["raw"].pop(3), follow.UNMET)  # 묻지 않고 막힘
        self.fails("F10", lambda rec: rec["raw"][3].update(admission_id="a"), follow.UNMET)
        self.fails("F10", lambda rec: rec["raw"][3].update(at=8.5), follow.UNMET)  # 켠 뒤에 물음
        self.fails("F10", lambda rec: rec["times"].clear(), follow.UNMET)

    def test_follow_up_flag(self):
        recs = [copy.deepcopy(rec) for rec in GOOD.values()]
        self.assertEqual(follow.judge_flag(recs), (True, ""))
        self.assertTrue(follow.judge_flag([])[1].startswith(follow.UNMET))
        recs[0]["messages"][0]["flag"] = False
        self.assertIn("다른 메시지 1개", follow.judge_flag(recs)[1])
        old = [copy.deepcopy(GOOD["F1"])]
        del old[0]["messages"][-1]["flag"]
        self.assertEqual(follow.JUDGES["F1"](old[0]), (True, ""))  # 표시는 장면 판정과 따로 센다
        self.assertEqual(follow.judge_flag(old), (False, "후속 답 1개 중 1개에 follow_up: true가 없음"))

    def test_old_plugin_defects(self):
        def lost(rec):
            rec["messages"].pop()
            del rec["deliveries"]["d2"]

        self.fails("F1", lost, "답이 뜨지 않음")
        self.fails("F5", lost, "답이 뜨지 않음")

        def early(rec):
            lost(rec)
            rec["messages"][1]["marks"] = []
            rec["deliveries"]["d1"]["closed"] = 5.1

        self.fails("F3", early, "일찍 닫힘")
        self.fails("F3", early, "빈 답으로 닫힘")

        def shifted(rec):
            rec["messages"] = [m for m in rec["messages"] if m["delivery"] != "d4"]
            del rec["deliveries"]["d4"]
            rec["messages"][4]["marks"], rec["messages"][5]["marks"] = ["HEJO_F2_AUTO"], ["HEJO_F2_SECOND"]

        self.fails("F2", shifted, "질문 2: 다른 답이 붙음")
        self.fails("F2", shifted, "질문 3: 다른 답이 붙음")

    def test_duplicates_order_and_leftovers(self):
        self.fails("F1", lambda rec: rec["messages"].append(dict(rec["messages"][-1], id="again")), "2번 뜸")
        self.fails("F1", lambda rec: rec["sse"].append(rec["sse"][-1]), "message.completed가 2개")
        self.fails("F1", lambda rec: rec["deliveries"]["d2"].update(follow_up_of=None), "후속 전달에 있지 않음")
        self.fails("F2", lambda rec: rec["deliveries"]["d4"].update(seen=6.5), "tool.start보다 늦음")
        self.fails("F2", lambda rec: rec["deliveries"]["d2"].update(state="failed", error="interrupted"), "interrupted")
        self.fails("F2", lambda rec: rec["raw"].append(complete(14, "e", outcome="steered")), "취소되거나 합쳐진")
        self.fails("F4", lambda rec: rec["deliveries"].update(d2=row(5.1, None, "d1", "running")), "후속 전달 행이 남음")
        self.fails("F4", lambda rec: rec["sse"].append({"type": "message.created", "message": "x"}), "새 메시지 이벤트")
        self.fails("F4", lambda rec: rec["messages"].append(dict(rec["messages"][-1], id="x", marks=[])), "메시지 수가 다름")


class ObservationTests(unittest.TestCase):
    def test_f2_admissions_reads_public_submission_ids_without_text(self):
        snapshot = {"messages": [
            {"role": "user", "message_id": "first", "display_metadata": {"submission_id": "d1"}},
            {"role": "user", "message_id": "batch", "content": "omit", "display_metadata": {"submission_id": "d3"}},
            {"role": "user", "message_id": "copy", "display_metadata": {"submission_id": "d2", "model_only": True}},
        ]}
        self.assertEqual(follow.f2_admissions(snapshot, ("d2", "d3")), [("batch", "d3", ["d3"])])
        snapshot["messages"][1]["display_metadata"]["submission_ids"] = ["d2", "d3"]
        self.assertEqual(follow.f2_admissions(snapshot, ("d2", "d3")), [("batch", "d3", ["d2", "d3"])])

    def test_trim_keeps_no_text(self):
        event = follow.trim({"type": "message.complete", "seq": 3, "replay_epoch": "e", "admission_id": "adm",
                             "payload": {"text": "비밀 HEJO_F3_OWN", "status": "complete"}}, 1.0)
        self.assertEqual((event["marks"], event["empty"]), (["HEJO_F3_OWN"], False))
        self.assertNotIn("비밀", repr(event))
        cancelled = follow.trim({"type": "message.complete", "payload": {"text": "", "admission_id": "adm",
                                                                          "outcome": "cancelled"}}, 1.0)
        self.assertEqual((cancelled["admission_id"], cancelled["outcome"], cancelled["empty"]), ("adm", "cancelled", True))
        info = follow.trim({"type": "session.info", "payload": {"pending": [
            {"status": "queued", "automation": True, "admission_id": "x", "text": "비밀"},
            {"status": "started", "automation": False, "admission_id": "z", "execution_generation": 2, "steering": True},
            {"status": "started", "automation": False, "admission_id": "y", "execution_generation": 2, "text": "비밀"}]}}, 1.0)
        self.assertEqual((info["queued"], info["automation"], info["started"]), ([True], ["x"], [("y", False, 2)]))
        self.assertNotIn("비밀", repr(info))

    def test_trim_marks_secure_tool_without_arguments(self):
        for name, secure in (("hejo_secure_input", True), ("tool_call", False), ("terminal", False)):
            event = follow.trim({"type": "tool.start", "admission_id": "adm",
                                 "payload": {"name": name, "args": {"label": "비밀"}}}, 1.0)
            self.assertIs(event["secure"], secure)
            self.assertNotIn("비밀", repr(event))
        self.assertIn("a3:start(-) a3:tool(보안 입력) a3:complete(complete)", follow.order(GOOD["F7"]["raw"]))

    def test_replayed_events_go_back_to_their_place(self):
        received = [{"epoch": e, "seq": s} for e, s in (("x", 3), ("x", 1), ("x", 2), ("y", 1))]
        self.assertEqual([(e["epoch"], e["seq"]) for e in follow.in_order(received)], [("x", 1), ("x", 2), ("x", 3), ("y", 1)])

    def test_order_hides_identifiers(self):
        self.assertEqual(follow.order(GOOD["F3"]["raw"]),
                         "a1:start(-) a1:tool a2:complete(cancelled,빈 글) a1:complete(complete) "
                         "a3:start(process_complete) a3:complete(complete)")
        self.assertIn("a2:start(종류 없는 자동 차례)", follow.order(GOOD["F6"]["raw"]))
        self.assertIn("a2:approval a2:complete", follow.order(GOOD["F10"]["raw"]))

    def test_silence_lists(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "source.py"
            for source in ('X = frozenset({"A", "B"})', 'X: tuple = ("A", "B")', 'X = {"B", "A"}'):
                path.write_text(source, encoding="utf-8")
                self.assertEqual(follow.literal_names(path, "X"), {"A", "B"})
            self.assertIsNone(follow.literal_names(path, "Y"))
            path.write_text("X = frozenset(build())", encoding="utf-8")
            self.assertIsNone(follow.literal_names(path, "X"))
            self.assertIsNone(follow.literal_names(Path(directory) / "missing.py", "X"))
        self.assertTrue(follow.compare_silence({"A"}, {"A"})[0])
        for hermes, hejo in (({"A"}, {"A", "B"}), ({"A"}, None), (None, {"A"})):
            self.assertFalse(follow.compare_silence(hermes, hejo)[0])


class ModelTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.signals = Path(directory.name)
        signals = patch.object(model, "_signals", self.signals)
        signals.start()
        self.addCleanup(signals.stop)

    def plan(self, text, results=0, tools=("terminal",)):
        return model._follow_plan({
            "tools": [{"function": {"name": name}} for name in tools],
            "messages": [{"role": "user", "content": text}, *[{"role": "tool", "content": "{}"}] * results]})

    def test_question_and_automatic_turn(self):
        name, plan = self.plan("[[follow:f1]]")
        command = plan["tool"][1]
        self.assertEqual((name, command["background"], command["notify_on_complete"]), ("follow_f1_bg", True, True))
        self.assertEqual(self.plan("[[follow:f1]]", 1)[1], {"text": "HEJO_F1_FIRST"})
        # 알림 글에는 명령과 출력이 함께 들어온다
        self.assertEqual(self.plan("Command: " + command["command"] + "\nOutput:\nHEJO_BG_f1"),
                         ("follow_f1_auto", {"text": "HEJO_FOLLOW_RESULT"}))
        self.assertEqual(self.plan("HEJO_BG_f3a HEJO_BG_f3b")[1], {"text": "HEJO_F3_RESULT"})
        self.assertEqual(self.plan("HEJO_BG_f4"), ("follow_f4_auto", {"text": "NO_REPLY"}))
        self.assertEqual(self.plan("HEJO_BG_f2")[1]["tool"][0], "terminal")
        self.assertEqual(self.plan("HEJO_BG_f2", 1)[1], {"text": "HEJO_F2_AUTO", "hold": "f2-auto"})
        self.assertEqual(self.plan("[[follow:f6]]")[1]["tool"][1]["watch_patterns"], ["HEJO_BG_f6"])
        self.assertEqual(self.plan("[[follow:f3]]", tools=())[0], "follow_aux")

    def test_f2_batch_answers_only_exact_ordered_question_bodies(self):
        second, third = (model.follow_question(name) for name in ("f2b", "f2c"))
        self.assertEqual(self.plan(second), ("follow_f2b", {"text": "HEJO_F2_SECOND"}))
        self.assertEqual(self.plan(third), ("follow_f2c", {"text": "HEJO_F2_THIRD"}))
        self.assertEqual(self.plan(second + "\n\n" + third),
                         ("follow_f2_bundle", {"text": "HEJO_F2_SECOND\n\nHEJO_F2_THIRD"}))
        for parts in (("[[follow:f2b]]", third), (third, second), (second, second, third),
                      (second, third, third), (second + "\n" + third,)):
            with self.subTest(parts=parts):
                self.assertEqual(self.plan("\n\n".join(parts))[0], "follow_f2_invalid")
        older = {"role": "user", "content": second}
        current = {"role": "user", "content": third}
        self.assertEqual(model._follow_plan({"tools": [{"function": {"name": "terminal"}}],
                                            "messages": [older, current]})[0], "follow_f2c")

    def test_scenes_with_hejo_down(self):
        self.assertEqual([self.plan(f"HEJO_BG_{name}")[1]["text"] for name in ("f8a", "f8b")], ["HEJO_F8_ONE", "HEJO_F8_TWO"])
        self.assertEqual(self.plan("[[follow:f9]]")[1], {"text": "HEJO_F9_RESULT", "hold": "f9-turn"})
        self.assertEqual(self.plan("[[follow:f9x]]")[1], {"text": "HEJO_F9_DOWN", "hold": "f9x-turn"})
        name, plan = self.plan("HEJO_BG_f10")  # f1로 읽지 않는다
        self.assertEqual((name, plan["hold"], plan["tool"][1]["command"]), ("follow_f10_auto_tool", "f10-auto", "echo hejo-tool-ok"))
        self.assertEqual(self.plan("끼워 넣은 글 [[follow:f10b]]")[1]["tool"][1]["command"], "rm -rf ./hejo-approval-probe")
        self.assertEqual(self.plan("끼워 넣은 글 [[follow:f10b]]", 1)[1], {"text": "HEJO_F10_RESULT"})
        self.assertEqual(follow.marks("HEJO_F10_RESULT HEJO_F1_FIRST"), ["HEJO_F10_RESULT", "HEJO_F1_FIRST"])

    def test_secure_input_is_called_the_way_it_is_shown(self):
        self.assertEqual(model.SECURE_TOOL, follow.SECURE_TOOL)
        args = {"mode": "screen", "label": "시험 입력"}
        self.assertEqual(self.plan("[[follow:f7]]", 1)[1], {"text": "HEJO_F7_FIRST", "hold": "f7-turn"})
        self.assertEqual(self.plan("HEJO_BG_f7")[1], {"text": "HEJO_F7_AUTO", "hold": "f7-auto"})
        self.assertEqual(self.plan("[[follow:f7b]]", tools=("terminal", "tool_call", "hejo_secure_input")),
                         ("follow_f7b_direct", {"tool": ("hejo_secure_input", args)}))
        self.assertEqual(self.plan("[[follow:f7b]]", tools=("terminal", "tool_call")),
                         ("follow_f7b_bridged", {"tool": ("tool_call", {"calls": [
                             {"name": "hejo_secure_input", "arguments": args}]})}))
        self.assertEqual(self.plan("[[follow:f7b]]"), ("follow_f7b_hidden", {"text": "HEJO_F7_HIDDEN"}))
        self.assertEqual(self.plan("[[follow:f7b]]", 1), ("follow_f7b", {"text": "HEJO_F7_SECOND"}))

    def test_command_waits_for_signal(self):
        with subprocess.Popen(["/bin/sh", "-c", model._follow_command("f1")], stdout=subprocess.PIPE, text=True) as process:
            time.sleep(0.3)
            self.assertIsNone(process.poll())
            (self.signals / "f1.go").touch()
            self.assertEqual(process.communicate(timeout=10)[0], "HEJO_BG_f1\n")

    def test_hold_waits_for_signal_with_limit(self):
        with patch.object(model, "HOLD_SECONDS", 0.1):
            model._hold("f2-auto")
        self.assertTrue((self.signals / "f2-auto.held").exists())
        (self.signals / "f3-turn.go").touch()
        with patch.object(model.time, "sleep", side_effect=AssertionError):
            model._hold("f3-turn")


class IsolationTests(unittest.TestCase):
    """직접 실행은 check-compat.sh가 만든 임시 루트 안에서만 받는다. 판정만 보므로 경로를 만들지 않는다."""

    ROOT = Path("/tmp/hcc.Ab12Cd")

    def launch(self, **changed):
        root = self.ROOT
        paths = dict(src=root / "hermes", home=root / "h/.hermes", work=root / "h/work", signals=root / "signals",
                     model_log=root / "model.log")
        hermes_home = changed.pop("hermes_home", None)
        paths.update(changed)
        argv = ["compat_follow_up.py"]
        for name, path in paths.items():
            argv += ["--" + name.replace("_", "-"), str(path)]
        with patch.object(sys, "argv", argv), patch.dict(os.environ, HERMES_HOME=str(hermes_home or paths["home"])), \
                patch.object(follow, "run", return_value=True) as run, redirect_stdout(io.StringIO()):
            return follow.main(), run.called

    def test_isolated_layout_runs(self):
        self.assertEqual(self.launch(), (0, True))

    def test_paths_outside_the_temporary_root_are_refused(self):
        root, outside = self.ROOT, Path("/nonexistent")
        cases = dict(
            real_home=dict(home=outside / ".hermes"),
            other_home_in_root=dict(home=root / "other/.hermes"),
            environment_differs=dict(hermes_home=outside / ".hermes"),
            src=dict(src=Path("/tmp/hcc.Zz99Yy/hermes")),
            src_outside_tmp=dict(src=outside / "hcc.Ab12Cd/hermes"),
            work=dict(work=outside / "work"),
            signals=dict(signals=root / "../signals"),
            model_log=dict(model_log=outside / "model.log"),
        )
        for name, changed in cases.items():
            with self.subTest(name):
                self.assertEqual(self.launch(**changed), (1, False))


class ArgumentTests(unittest.TestCase):
    def run_check(self, *args):
        # 거절은 임시 폴더를 만들기 전이어야 한다. 그 뒤의 복제·설치·Hermes 실행도 막는다.
        script = 'mktemp() { echo unexpected-mktemp >&2; return 1; }; export -f mktemp; exec bash "$0" "$@"'
        return subprocess.run(["bash", "-c", script, str(HERE / "check-compat.sh"), *args], capture_output=True, text=True,
                              timeout=30, env={**os.environ, "HERMES_HOME": "/nonexistent"})

    def test_conflicts_are_usage_errors(self):
        ref = ("--hermes-ref", "v1.0.6")
        for extra in (("--hermes-src", "."), ("--static-only",), ("--log-dir", "x"), ("--vault",), ("--vault-rpc-only",),
                      ("--agent-tools",), ("--bridge-events",), ("--learning",), ("--plugin-src",),
                      ("--plugin-src", "/nonexistent")):
            with self.subTest(extra):
                done = self.run_check(*ref, "--follow-up", *extra)
                self.assertEqual((done.returncode, "unexpected-mktemp" in done.stderr), (2, False), done.stderr)
        root = str(HERE.parents[1])
        self.assertEqual(self.run_check(*ref, "--plugin-src", root).returncode, 2)
        self.assertEqual(self.run_check("--follow-up").returncode, 2)
        # 올바른 조합은 인자 검사를 지나 임시 폴더 만들기에서 멈춘다
        self.assertIn("unexpected-mktemp", self.run_check(*ref, "--follow-up", "--plugin-src", root, "--report", "x").stderr)


if __name__ == "__main__":
    unittest.main()
