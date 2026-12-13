# 아이폰 알림으로 어디까지 자동 기장하는가

[확인] KAYA는 인식한 거래를 장부에 쓰고, Morph는 거래 입력용 링크를 만들어 전달한다.
두 프로젝트 모두 아이폰 단축어가 보낸 알림을 서버에서 처리한다.

## KAYA는 Google Sheets에 직접 기록한다

- [README](https://github.com/abidazizi12/kaya/blob/e0ccb38827f335257f3c688ac91987d3eb2e6c1f/README.md#L34-L55)는 iOS 27 단축어에서 대상 앱의 알림을 선택하고 URL 콘텐츠 가져오기로 웹훅에 보내도록 안내한다.
- [`doPost`](https://github.com/abidazizi12/kaya/blob/e0ccb38827f335257f3c688ac91987d3eb2e6c1f/Code.js#L102-L310)는 앱별 문구를 판별한다. 예를 들어 Tokopedia 카드 결제는 기록하고 주문·홍보 알림은 제외한다. 해석하지 못한 형식은 검토 대상으로 남긴다.
- [`catatNotifTx_`](https://github.com/abidazizi12/kaya/blob/e0ccb38827f335257f3c688ac91987d3eb2e6c1f/Code.js#L451-L456)가 거래 행을 추가한다. 이 경로에서는 사용자가 거래마다 저장을 누를 필요가 없다.

## Morph는 Telegram에 MoneyWiz 링크를 보낸다

- [`NotificationHandler`](https://github.com/maximbilan/morph/blob/0ed7795f094f040b47bbd4df83084895a295d2e4/internal/app/notifications.go#L134-L226)는 AI로 거래 여부·분류·금액을 추출하고 계좌와 시각을 정해 링크 전송을 예약한다. MoneyWiz에 저장됐는지는 확인하지 않는다.
- [`TestNotificationHandler_HappyPathSchedulesShortLink`와 `TestNotificationHandler_NonTransactionIsIgnored`](https://github.com/maximbilan/morph/blob/0ed7795f094f040b47bbd4df83084895a295d2e4/internal/app/notifications_test.go#L92-L194)는 대역으로 링크 전송 예약과 비거래 제외를 검사한다.

위 내용은 공개 코드와 작성자 설명에 근거한다. [Apple 공식 문서로 확인한 범위](ios-feasibility.md)는 별도로 정리했다.
[미확정] 두 사례만으로 현대카드 알림의 잠금 중 본문 전달이나 한국어 거래 인식률을 판단할 수 없다. 외부 코드 실행과 실기기 시험은 하지 않았다.
