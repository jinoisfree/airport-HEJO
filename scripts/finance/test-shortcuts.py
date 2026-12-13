"""미서명 plist 구조와 합성 입력의 정규식 결과만 검사한다. iOS 실행 시험은 별도다."""

import os
import plistlib
import re
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


def fields(dictionary):
    return {entry["WFKey"]["Value"]["string"]: entry["WFValue"]["Value"]
            for entry in dictionary["Value"]["WFDictionaryFieldValueItems"]}


def references(token):
    return [item["OutputUUID"] for item in token["attachmentsByRange"].values()]


class Shortcuts(unittest.TestCase):
    banks = ("HEJO-KBBank", "HEJO-Shinhan", "HEJO-Toss", "HEJO-KakaoBank")

    @classmethod
    def setUpClass(cls):
        with tempfile.TemporaryDirectory() as home:
            out = Path(home) / "unsigned"
            subprocess.run([sys.executable, "-I", str(Path(__file__).with_name("build-shortcuts.py")),
                            "--out", str(out)], check=True, env=dict(os.environ, HOME=home, HERMES_HOME=home))
            cls.workflows = {path.stem: plistlib.loads(path.read_bytes()) for path in out.iterdir()}

    def test_wiring(self):
        sources = {"HEJO-Hyundai": "현대카드", "HEJO-KBCard": "KB국민카드", "HEJO-KBBank": "KB국민은행",
                   "HEJO-Shinhan": "신한은행", "HEJO-Toss": "토스", "HEJO-KakaoBank": "카카오뱅크",
                   "HEJO-NaverPay": "네이버페이", "HEJO-KakaoPay": "카카오페이"}
        self.assertEqual(self.workflows.keys(), sources.keys())
        for name, workflow in self.workflows.items():
            actions = workflow["WFWorkflowActions"]
            params = [a["WFWorkflowActionParameters"] for a in actions]
            kinds = [a["WFWorkflowActionIdentifier"].split("actions.")[1] for a in actions]
            questions = workflow["WFWorkflowImportQuestions"]
            self.assertEqual([q["ActionIndex"] for q in questions], [0, 3])
            for q in questions:
                self.assertEqual(q["DefaultValue"], "")
                self.assertEqual(params[q["ActionIndex"]][q["ParameterKey"]], "")
            last = 9 if name in self.banks else 11
            if last == 11:
                self.assertEqual(kinds[9:11], ["gettext", "text.replace"])
                self.assertEqual(params[10]["WFInput"]["Value"]["OutputUUID"], params[9]["UUID"])
                self.assertEqual(references(params[11]["WFTextActionText"]["Value"]), [params[10]["UUID"]])
            for group, index in enumerate((0, 3, 6, last)):
                self.assertEqual(kinds[index:index+3], ["gettext", "text.match", "conditional"])
                text, match, guard = params[index:index+3]
                self.assertEqual(match["WFInput"]["Value"]["OutputUUID"], text["UUID"])
                self.assertEqual(guard["WFInput"]["Variable"]["Value"]["OutputUUID"], match["UUID"])
                self.assertEqual(guard["WFCondition"], 100)
                self.assertEqual(guard["GroupingIdentifier"], params[-1-group]["GroupingIdentifier"])
            self.assertEqual(references(params[9]["WFTextActionText"]["Value"]), [params[7]["UUID"]])
            self.assertEqual(kinds[-8:-4], ["date", "format.date", "number.random", "downloadurl"])
            now, stamp, nonce, post = params[-8:-4]
            self.assertEqual(now["WFDateActionMode"], "Current Date")
            self.assertEqual(stamp["WFInput"]["Value"]["OutputUUID"], now["UUID"])
            self.assertEqual(stamp["WFDateFormatStyle"], "ISO 8601")
            self.assertTrue(stamp["WFISO8601IncludeTime"])
            self.assertEqual(kinds.count("downloadurl"), 1)
            self.assertEqual(post["WFHTTPMethod"], "POST")
            self.assertEqual(references(post["WFURL"]["Value"]), [params[0]["UUID"]])
            self.assertEqual(references(fields(post["WFHTTPHeaders"])["Authorization"]), [params[3]["UUID"]])
            body = fields(post["WFJSONValues"])
            self.assertEqual(set(body), {"source", "occurred_at", "event_id", "text"})
            self.assertEqual(body["source"]["string"], sources[name])
            self.assertEqual(body["source"]["attachmentsByRange"], {})
            self.assertEqual(references(body["occurred_at"]), [stamp["UUID"]])
            self.assertEqual(references(body["event_id"]), [stamp["UUID"], nonce["UUID"]])
            self.assertEqual(references(body["text"]), [params[last+1]["UUID"]])

    def extract(self, name, text):
        for action in self.workflows[name]["WFWorkflowActions"][6:]:
            p = action["WFWorkflowActionParameters"]
            if p.get("WFReplaceTextRegularExpression"):
                text = re.sub(p["WFReplaceTextFind"], p["WFReplaceTextReplace"], text)
            pattern = action["WFWorkflowActionParameters"].get("WFMatchTextPattern")
            if pattern:
                matches = re.findall(pattern.replace(r"\z", r"\Z"), text)
                if not matches:
                    return None
                self.assertEqual(len(matches), 1)
                text = matches[0]
        return text

    def test_bank(self):
        bill = "KB국민카드 결제대금 출금 8,400원"
        self.assertEqual(self.extract("HEJO-KBBank", "가*나님 " + bill + " 잔액 100원"), bill)
        suffix = "출금 8,400원 KB국민카드 대금"
        self.assertEqual(self.extract("HEJO-KBBank", suffix + " 잔액 100원"), suffix)
        for trade in ("입금: 8,400원", "8,400원 출금", "이체 500원", "8,400원이 출금"):
            message = f"KB국민은행 계좌 000-0000 가*나님\n{trade} 예시상점 잔액 90,000원"
            self.assertEqual(self.extract("HEJO-KBBank", message), trade)
        for message in ("입금 잔액 100원", "출금 0원", "이체 100원 입금 200원", "입금 500원 800원",
                        "미입금 100원", "대출금 500원", "입출금 500원", "1,000원 입금 시 증정"):
            self.assertIsNone(self.extract("HEJO-KBBank", message))

    def test_kakao_bank(self):
        details = "\n가상 → 입출금통장(0000)\n잔액 90,000원"
        for title in ("입금 789원", "출금 1,234원"):
            for message in (title, title + details):
                self.assertEqual(self.extract("HEJO-KakaoBank", message), title)
        withdrawal = "출금 1,234원\n입출금통장(0000) → 토뱅 가상\n잔액 90,000원"
        self.assertEqual(self.extract("HEJO-KakaoBank", withdrawal), "출금 1,234원")
        for message in (details, "가상\n입금 789원", "입금 0원", "출금 1,23원", "입금 789원 500원",
                        "입금 789원\n출금 1,234원" + details, "입금 789원" + details + "\n입금 500원",
                        "입금 789원" + details.replace("가상", "출금"),
                        "입금 789원" + details.replace("가상", "광고"),
                        "출금 1,234원" + details.replace("가상", "인 증 번 호")):
            with self.subTest(message=message):
                self.assertIsNone(self.extract("HEJO-KakaoBank", message))

    def test_salary_and_toss_bank(self):
        for name in ("HEJO-KBBank", "HEJO-Shinhan", "HEJO-Toss"):
            self.assertEqual(self.extract(name, "가*나님 계좌 000-0000 급여 입금 300,000원 잔액 400원"),
                             "급여 입금 300,000원")
            self.assertEqual(self.extract(name, "비급여 입금 500원"), "입금 500원")
            self.assertIsNone(self.extract(name, "급여 입금 300,000원 예정"))
        for trade in ("신한은행 급여 입금 300,000원", "토스뱅크 입금 500원",
                      "[KB국민은행] 500원 출금", "카카오뱅크 이체 500원"):
            for prefix in ("", "[토스] ", "토스 "):
                self.assertEqual(self.extract("HEJO-Toss", prefix + trade + " 가*나님 잔액 100원").strip(), trade)
        for message in ("토스 입금 500원", "입금 500원 토스뱅크", "신한은행 토스뱅크 입금 500원",
                        "가나다은행 입금 500원", "송금인 토스뱅크 입금 500원"):
            self.assertEqual(self.extract("HEJO-Toss", message), "입금 500원")

    def test_cards(self):
        for name in ("HEJO-Hyundai", "HEJO-KBCard"):
            trade = "승인 8,400원 일시불 구름별문구"
            self.assertEqual(self.extract(name, trade), trade)
            self.assertEqual(self.extract(name, "KB국민카드(1234) 가*나님 " + trade).strip(), trade)
            self.assertEqual(self.extract(name, "승인 가*나님 8,400원 구름별문구").split(),
                             ["승인", "8,400원", "구름별문구"])
            self.assertEqual(self.extract(name, "취소 800원 잔액 500원").strip(), "취소 800원")
            for bad in ("계좌 000-0000", "0" * 16, "0000-0000-0000-0000", "1234567"):
                self.assertIsNone(self.extract(name, trade + " " + bad))
            self.assertIsNone(self.extract(name, "승인 누적 800원"))

    def test_pay(self):
        for name, source in (("HEJO-NaverPay", "네이버페이"), ("HEJO-KakaoPay", "카카오페이")):
            for trade in (source + "머니 충전 10,000원", f"[{source}] 머니 900원 결제 완료",
                          source + "머니 결제 취소 1,200원", source + " 포인트 450원 적립",
                          source + " 500P 사용", source + "포인트 소멸 10포인트"):
                self.assertEqual(self.extract(name, trade + " 잔액 21,000원").strip(), trade)
            paid = source + " 국민카드(1234) 결제 8,400원 가맹점: 서점\n포인트 400P 사용"
            self.assertEqual(self.extract(name, paid).split(), paid.replace("(1234)", "").split())
            other = "카카오페이" if source == "네이버페이" else "네이버페이"
            for bad in (other + "머니 결제 500원", "결제 500원", "머니 결제 잔액 500원",
                        "머니 결제 0원", "머니 결제 3,50원", "머니 결제 500원 400원",
                        "머니 결제 500원 주문번호 1234", "머니 결제 500원 계좌 000-0000",
                        "머니 결제 500원 가*나님", "머니 결제 500원 포인트 300P 적립",
                        "포인트 500P 소멸 예정", "머니 결제 500원 잔액 200원 인 증 번 호"):
                self.assertIsNone(self.extract(name, bad))

    def test_sensitive(self):
        for name in self.workflows:
            trade = "입금 100원" if name in self.banks else "승인 100원"
            if name in ("HEJO-NaverPay", "HEJO-KakaoPay"):
                trade = "머니 결제 100원"
            for bad in ("인 증", "광고", "O-T-P", "ＯＴＰ", "거절", "로그인", "비밀번호", "sign-in", "security code"):
                self.assertIsNone(self.extract(name, trade + "\n잔액 200원 " + bad))


if __name__ == "__main__":
    unittest.main()
