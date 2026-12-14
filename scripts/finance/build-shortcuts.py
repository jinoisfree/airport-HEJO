"""빈 설정으로 미서명 HEJO 단축어를 생성한다. 서명·전송은 하지 않는다."""

import argparse
import plistlib
from pathlib import Path
from uuid import uuid4


PAY_SOURCES = {"HEJO-NaverPay": "네이버페이", "HEJO-KakaoPay": "카카오페이"}
BANK_SOURCES = {"HEJO-KBBank": "KB국민은행", "HEJO-Shinhan": "신한은행", "HEJO-Toss": "토스",
                "HEJO-KakaoBank": "카카오뱅크"}
SOURCES = {"HEJO-Hyundai": "현대카드", "HEJO-KBCard": "KB국민카드", **BANK_SOURCES, **PAY_SOURCES}
URL = r"\Ahttps://[a-zA-Z0-9-]+\.[a-zA-Z0-9.-]+\.ts\.net:9319/ingest\z"
KEY = r"\A[A-Za-z0-9_-]{43}\z"
NUMBER = r"(?:[1-9][0-9]{0,2}(?:,[0-9]{3}){1,2}|[1-9][0-9]{0,8})"
VALUE = NUMBER + r"\s*"
AMOUNT = VALUE + "원"
GUARD = (
    r"(?is)\A(?=.{1,500}\z)(?!.*(?:인[\W_]*증|로[\W_]*그[\W_]*인|비[\W_]*밀|보[\W_]*안|"
    r"본인확인|비번|일회용|카드[\W_]*번호|[OＯ][\W_]*[TＴ][\W_]*[PＰ]|CVC|CVV|password|"
    r"verification|passcode|log[\W_]*in|sign[\W_]*in|security[\W_]*code|"
    r"거절|실패|예정|예약|요청|보류|불가|대기|차단|미승인|한도초과|"
    r"광[\W_]*고|혜택|이벤트))"
)
BALANCE = r"(?:누\s*적|잔\s*[액고]|이용가능|잔여한도|합계)"
CARD = (
    GUARD + r"(?!.*(?:계좌|통장|연락처|전화|주민|예금주|(?:\d[ -]?){13}))"
    rf"(?:(?!{BALANCE}).)+"
)
# 앞쪽 카드 끝자리와 호칭은 전송하지 않는다. 나머지 숫자는 금액·시각·할부만 허용한다.
CARD_TRADE = (
    rf"(?s)(?:\A|(?<=님)|(?<=\)))\s*(?!.*님)(?=.*(?:승인|취소))(?=.*{AMOUNT})"
    rf"(?:[가-힣A-Za-z\s&().'\[\]:-]|{AMOUNT}|"
    r"[0-9]{1,2}개월|[0-9]{2}/[0-9]{2}\s+[0-9]{2}:[0-9]{2})+\z"
)
DIRECTION = r"(?:입금|출금|이체)"
BILL = r"(?:(?:KB\s*)?국민|현대|신한|삼성|하나|우리|롯데|BC|비씨|(?:NH\s*)?농협)\s*카드\s*(?:결제\s*)?대금"
WITHDRAWAL = rf"(?:출금\s*[:：]?\s*{AMOUNT}|(?<![\d.,-]){AMOUNT}\s*[이가을를]?\s*출금)"
TRANSFER = (rf"(?:(?:(?<!\w)급여\s*입금|{DIRECTION})\s*[:：]?\s*{AMOUNT}"
            rf"|(?<![\d.,-]){AMOUNT}\s*[이가을를]?\s*{DIRECTION})")
BANK_TRADE = rf"(?:{BILL}\s+{WITHDRAWAL}|{WITHDRAWAL}\s+{BILL}|{TRANSFER})"
# 토스는 알림 머리의 명시된 은행명만 보존한다. 송금인·메모에 섞인 이름은 근거로 쓰지 않는다.
BANK_NAME = (r"(?:토스뱅크|카카오뱅크|케이뱅크|(?:KB국민|국민|신한|하나|우리|NH농협|농협|"
             r"IBK기업|기업|SC제일|한국씨티|부산|경남|광주|전북|제주|수협|산업)은행)")
TOSS_TRADE = (rf"(?:(?:\A|(?<=\A\[토스\])|(?<=\A토스 ))\s*(?:{BANK_NAME}|\[{BANK_NAME}\])\s+"
              rf"{TRANSFER}|{BANK_TRADE})")
BANK = (
    GUARD + r"(?!.*(?:승인|취소|한도|가능|수수료|입출금|대출금|미입금|미출금|미이체))"
    rf"(?!.*{DIRECTION}\s*(?:시|하면))"
    rf"(?!.*{DIRECTION}.*{DIRECTION})"
    rf"(?:(?!{BALANCE}|[0-9]\s*원).)*?{BANK_TRADE}"
    rf"(?=(?:(?![0-9]\s*원).)*?(?:{BALANCE}|\z))"
)


# 카카오뱅크의 입출금통장은 거래 방향이 아니다. 본문은 형식만 검사하고 제목만 추린다.
KAKAO_PARTY = (
    r"(?![^→\r\n]*(?:입금|출금|이체|승인|취소|한도|가능|수수료))"
    r"[가-힣A-Za-z*][가-힣A-Za-z* .-]{0,39}"
)
KAKAO_ACCOUNT = r"입출금통장\([0-9]{4}\)"
KAKAO_BANK = (
    GUARD + rf"(?!입금[^\r\n]*\r?\n{KAKAO_ACCOUNT})(?:입금|출금)[ \t]+{NUMBER}[ \t]*원"
    rf"(?=(?:\r?\n(?:{KAKAO_PARTY}[ \t]*→[ \t]*{KAKAO_ACCOUNT}"
    rf"|{KAKAO_ACCOUNT}[ \t]*→[ \t]*{KAKAO_PARTY})"
    rf"\r?\n잔액[ \t]+(?:0|{NUMBER})원)?\z)"
)


# 페이 본문은 잔액 앞까지만 추리고 카드 끝자리를 지운 뒤 허용된 거래 문구만 보낸다.
PAY = (
    GUARD + r"(?!.*(?:계좌|전화|연락처|주민|주문번호|실명|님|송금|이체|입금|출금|예상|한도))"
    r"(?:(?!잔\s*[액고]|누\s*적|잔여).)+"
)
ISSUER = r"(?:(?:KB\s*)?국민|현대|신한|삼성|하나|우리|롯데|BC|비씨|(?:NH\s*)?농협)\s*(?:(?:체크|신용)\s*)?카드"
POINTS = VALUE + r"(?:포인트|P)"
PAY_ACTION = r"(?:(?:결제|승인)?\s*(?:취소|환불)|결제\s*승인|결제|승인|사용)"
POINT_ACTION = r"(?:적립|사용|소멸|결제)"
PAY_TRADE = (
    rf"(?:머니\s*(?:충전\s*{AMOUNT}|{AMOUNT}\s*충전)"
    rf"|(?:머니|{ISSUER})\s*(?:{PAY_ACTION}\s*{AMOUNT}|{AMOUNT}\s*{PAY_ACTION})"
    rf"(?:\s*(?:가맹점|이용처)\s*[:：]?\s*[가-힣A-Za-z&'-]{{1,40}})?"
    rf"(?:\s*(?:포인트\s*)?{POINTS}\s*사용)?"
    rf"|포인트\s*(?:{POINT_ACTION}\s*{AMOUNT}|{AMOUNT}\s*{POINT_ACTION})"
    rf"|(?:포인트\s*)?(?:{POINT_ACTION}\s*{POINTS}|{POINTS}\s*{POINT_ACTION}))"
    r"\s*(?:완료)?\s*\z"
)


def token(*parts):
    string, attachments = "", {}
    for part in parts:
        if isinstance(part, str):
            string += part
        else:
            attachments["{%d, 1}" % len(string)] = part
            string += "\ufffc"
    return {"WFSerializationType": "WFTextTokenString",
            "Value": {"string": string, "attachmentsByRange": attachments}}


def dictionary(**fields):
    items = [{"WFItemType": 0, "WFKey": token(k), "WFValue": v} for k, v in fields.items()]
    return {"WFSerializationType": "WFDictionaryFieldValue", "Value": {"WFDictionaryFieldValueItems": items}}


def attachment(value):
    return {"WFSerializationType": "WFTextTokenAttachment", "Value": value}


def build(name, source):
    actions, questions, groups = [], [], []

    def action(identifier, **params):
        uid = str(uuid4()).upper()
        actions.append({"WFWorkflowActionIdentifier": "is.workflow.actions." + identifier,
                        "WFWorkflowActionParameters": dict(params, UUID=uid)})
        return {"Type": "ActionOutput", "OutputUUID": uid, "OutputName": params.get("CustomOutputName", identifier)}

    def checked(label, value, pattern, question=None):
        if question:
            questions.append(dict(ActionIndex=len(actions), Category="Parameter", DefaultValue="",
                                  ParameterKey="WFTextActionText", Text=question))
        text = action("gettext", CustomOutputName=label, WFTextActionText=value)
        match = action("text.match", WFInput=attachment(text), WFMatchTextPattern=pattern)
        groups.append(str(uuid4()).upper())
        action("conditional", WFControlFlowMode=0, GroupingIdentifier=groups[-1], WFCondition=100,
               WFInput={"Type": "Variable", "Variable": attachment(match)})
        return text if question else match

    url = checked("HEJO 서버 주소", "", URL, "관리자 서버 HTTPS 주소를 /ingest까지 입력하세요")
    key = checked("HEJO 기기 키", "", KEY, "HEJO 기기 키만 입력하세요. Bearer는 자동 추가됩니다.")
    incoming = token({"Type": "ExtensionInput"})
    if source in BANK_SOURCES.values():
        prefix = checked("은행 알림", incoming, KAKAO_BANK if source == "카카오뱅크" else BANK)
        trade = checked("거래 구간", token(prefix), TOSS_TRADE if source == "토스" else BANK_TRADE)
    elif source in PAY_SOURCES.values():
        prefix = checked("페이 알림", incoming, PAY)
        raw = action("gettext", WFTextActionText=token(prefix))
        cleaned = action("text.replace", WFInput=attachment(raw), WFReplaceTextRegularExpression=True,
                         WFReplaceTextFind=r"(?<=카드)\s*\([0-9*]{4}\)", WFReplaceTextReplace=" ")
        provider = rf"(?i)\A\s*(?:\[{source}\]|{source})?\s*"
        trade = checked("거래 구간", token(cleaned), provider + PAY_TRADE)
    else:
        prefix = checked("카드 알림", incoming, CARD)
        # 호칭이 승인과 금액 사이에 있어도 두 필드를 보존한다.
        raw = action("gettext", WFTextActionText=token(prefix))
        cleaned = action("text.replace", WFInput=attachment(raw), WFReplaceTextRegularExpression=True,
                         WFReplaceTextFind=r"(?<![가-힣*])[가-힣*]{1,6}님", WFReplaceTextReplace=" ")
        # 잔액 꼬리에만 승인 또는 금액이 있었던 알림은 버린다.
        trade = checked("거래 구간", token(cleaned), CARD_TRADE)

    now = action("date", WFDateActionMode="Current Date")
    stamp = action("format.date", WFInput=attachment(now), WFDateFormatStyle="ISO 8601",
                   WFISO8601IncludeTime=True)
    nonce = action("number.random", WFRandomNumberMinimum=100000, WFRandomNumberMaximum=999999)
    action("downloadurl", Advanced=True, ShowHeaders=True, WFHTTPMethod="POST", WFURL=token(url),
           WFHTTPHeaders=dictionary(Authorization=token("Bearer ", key)), WFHTTPBodyType="JSON",
           WFJSONValues=dictionary(event_id=token(stamp, "-", nonce), occurred_at=token(stamp),
                                   source=token(source), text=token(trade)))
    for group in reversed(groups):
        action("conditional", WFControlFlowMode=2, GroupingIdentifier=group)
    return dict(WFWorkflowActions=actions, WFWorkflowImportQuestions=questions, WFWorkflowName=name,
                WFWorkflowIcon=dict(WFWorkflowIconGlyphNumber=59511, WFWorkflowIconStartColor=4282601983),
                WFWorkflowInputContentItemClasses=["WFStringContentItem"],
                WFWorkflowMinimumClientVersion=900, WFWorkflowTypes=[])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", required=True, type=Path)
    out = parser.parse_args().out
    out.mkdir(parents=True, exist_ok=True)
    for name, source in SOURCES.items():
        with (out / (name + ".shortcut")).open("wb") as stream:
            plistlib.dump(build(name, source), stream, fmt=plistlib.FMT_BINARY)


if __name__ == "__main__":
    main()
