// 시안 markdown-mock.html의 원문 예시를 파서·스타일러에 통과시킨 속성 목록 문자열 스냅숏.
// 한 줄 = 한 블록(또는 목록 항목), 조각은 ` ¦ `로 구분, 조각은 `글자|크기|b|i|m|#색|bg=#색|u|s|link=…`.
import Testing

@testable import HejoApp

@Suite struct MarkdownSnapshotTests {
    // 시안 왼쪽(NOW) 원문: 제목·문단·코드·굵게·목록·인용(머리 줄 포함), 다크 계열.
    @Test func mockRawSourceDark() {
        #expect(MarkdownTestSupport.dump(MarkdownTestSupport.mockRaw) == #"""
H1 가장 최근 DM: 새로 온 건 없어|18|b|#FFFFFF
P 방금 다시 조회했는데 아까와 같아. 가장 최근 건은 여전히 |13.5|#E4E6EB ¦ taimi_liu|12.3|m|#FFD27A|bg=#20232B ¦ 이고, 12/11 08:17에 우리가 답장한 게 마지막이야. 그 뒤로 고객이 보낸 글은 없어.|13.5|#E4E6EB
P 답장 대기 중 (2건, 아직 초안 안 씀)|13.5|b|#E4E6EB
LI0 • kingmanwong_424|12.3|m|#FFD27A|bg=#20232B ¦ : 12/10 20:50 "Wanna ask at last did the festival get held?" (남은 시간 5.9시간)|13.5|#E4E6EB
LI0 • o8._.ee|12.3|m|#FFD27A|bg=#20232B ¦ : 12/10 18:47 글 없는 메시지 (남은 시간 3.9시간)|13.5|#E4E6EB
P taimi_liu 마지막 오간 글|13.5|b|#E4E6EB
Q.meta 우리 (12/11 08:17):|12|#A9AEBB
Q 안녕하세요 플로웨이브입니다.|13.5|#CFD6E6
Q 
Q 아버님 일로 많이 놀라고 경황이 없으실 텐데 마음이…|13.5|#CFD6E6
"""#)
    }

    // 같은 원문, 라이트 계열(색만 달라진다).
    @Test func mockRawSourceLight() {
        #expect(MarkdownTestSupport.dump(MarkdownTestSupport.mockRaw, theme: .light) == #"""
H1 가장 최근 DM: 새로 온 건 없어|18|b|#000000
P 방금 다시 조회했는데 아까와 같아. 가장 최근 건은 여전히 |13.5|#171717 ¦ taimi_liu|12.3|m|#8A5C00|bg=#EFE6CC ¦ 이고, 12/11 08:17에 우리가 답장한 게 마지막이야. 그 뒤로 고객이 보낸 글은 없어.|13.5|#171717
P 답장 대기 중 (2건, 아직 초안 안 씀)|13.5|b|#171717
LI0 • kingmanwong_424|12.3|m|#8A5C00|bg=#EFE6CC ¦ : 12/10 20:50 "Wanna ask at last did the festival get held?" (남은 시간 5.9시간)|13.5|#171717
LI0 • o8._.ee|12.3|m|#8A5C00|bg=#EFE6CC ¦ : 12/10 18:47 글 없는 메시지 (남은 시간 3.9시간)|13.5|#171717
P taimi_liu 마지막 오간 글|13.5|b|#171717
Q.meta 우리 (12/11 08:17):|12|#5F6675
Q 안녕하세요 플로웨이브입니다.|13.5|#3A4256
Q 
Q 아버님 일로 많이 놀라고 경황이 없으실 텐데 마음이…|13.5|#3A4256
"""#)
    }

    // 시안 오른쪽의 "그 밖의 서식 예": 11개 서식 전부(제목3·강조·색5·목록·체크·표·코드 블록·안내 상자·칩·링크).
    @Test func mockExtrasSourceDark() {
        #expect(MarkdownTestSupport.dump(MarkdownTestSupport.mockExtras) == #"""
H3 그 밖의 서식 예|14|b|#C9D1E3
P 굵게|13.5|b|#E4E6EB ¦  · |13.5|#E4E6EB ¦ 기울임|13.5|i|#E4E6EB ¦  · |13.5|#E4E6EB ¦ 밑줄|13.5|#E4E6EB|u ¦  · |13.5|#E4E6EB ¦ 취소선|13.5|#E4E6EB|s ¦  · |13.5|#E4E6EB ¦ 빨강|13.5|#EC9494 ¦  |13.5|#E4E6EB ¦ 주황|13.5|#DA9F65 ¦  |13.5|#E4E6EB ¦ 초록|13.5|#72BA98 ¦  |13.5|#E4E6EB ¦ 파랑|13.5|#82AEF0 ¦  |13.5|#E4E6EB ¦ 보라|13.5|#C19DE9
LI0 1. 순서 목록|13.5|#E4E6EB
LI1 • 들여쓴 하위 항목|13.5|#E4E6EB
LI0 2. 두 번째|13.5|#E4E6EB
LI0 ☑ 예약 확인|13.5|#E4E6EB
LI0 ☐ 환불 안내|13.5|#E4E6EB
TABLE align=leading,leading,leading
TH 고객|마지막 글|상태||12.5|b|#FFFFFF
TR taimi_liu|11.4|m|#FFD27A|bg=#20232B ¦ |12/11 08:17||12.5|#E4E6EB ¦ 답함|12.5|#72BA98 ¦ ||12.5|#E4E6EB
TR kingmanwong_424|11.4|m|#FFD27A|bg=#20232B ¦ |12/10 20:50||12.5|#E4E6EB ¦ 대기|12.5|#DA9F65 ¦ ||12.5|#E4E6EB
CODE[bash] hermes profile list
CALLOUT.주의 24시간이 지나면 톡톡으로 답할 수 없어요.|13.5|#E4E6EB
P @흑우|13.5|#B7CEFF|bg=#26365E|link=hejo-chip://mention?v=%ED%9D%91%EC%9A%B0 ¦  |13.5|#E4E6EB ¦ HJ001|13.5|#B7CEFF|bg=#26365E|link=hejo-chip://flight?v=HJ001 ¦  |13.5|#E4E6EB ¦ 링크|13.5|#8FB8FF|u|link=https://example.com/a
"""#)
    }
}
