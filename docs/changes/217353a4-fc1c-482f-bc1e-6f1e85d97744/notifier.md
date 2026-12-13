# B. Conduit 알림 플러그인의 단축어 이벤트

## [확인] 수신과 보관

- 사용자가 설정한 iPhone 단축어가 이벤트를 보낸다. [inbox_store.py의 InboxStore.ingest](https://github.com/kaishi00/hermes-conduit-notifier/blob/98c32662fe351f835eaa6102226ae5708c9e0e18/inbox_store.py#L373-L398)는 기기 키로 암호문을 검증·복호화하고 안팎의 배치 ID를 대조한다. 수신 자체로 대화 턴을 만들지 않는다.
- [_migrate와 _apply](https://github.com/kaishi00/hermes-conduit-notifier/blob/98c32662fe351f835eaa6102226ae5708c9e0e18/inbox_store.py#L677-L757)는 프로필별 SQLite에 출처·제목·본문·금액 등을 복호화한 상태로 기록한다. 전송 암호화만으로 저장된 본문까지 보호되지는 않는다.
- `looks_like_code`가 출처·제목·본문·금액에서 로그인 코드나 링크로 의심되는 패턴을 찾으면 이벤트를 버린다. `trigger`는 검사 인자에서 빠진다.
- 기본 키는 기기와 이벤트 ID의 조합이다. 기존 행이 있으면 재전송을 무시하고 중복 건수를 올린다. 같은 거래라도 ID나 기기가 다르면 별개로 저장될 수 있다.
- 기기별 보관은 1~30일(기본 30일), 최대 5,000건이다. [events](https://github.com/kaishi00/hermes-conduit-notifier/blob/98c32662fe351f835eaa6102226ae5708c9e0e18/inbox_store.py#L564-L611)는 만료분을 조회에서 빼고, `_apply`는 수신 때 해당 기기의 만료분과 한도 초과분을 지운다.

## [확인] 조회와 후속 대화

- [inbox_tool.py의 _handle](https://github.com/kaishi00/hermes-conduit-notifier/blob/98c32662fe351f835eaa6102226ae5708c9e0e18/inbox_tool.py#L111-L159)은 하위 에이전트를 거부한다. 주 대화에서 `conduit_inbox`로 개요·최신순 목록·검색 결과를 읽고 기기·유형·출처·기간으로 좁힌다.
- 반환문은 외부 문구를 자료로만 읽으라고 안내한다. [tests/test_inbox.py](https://github.com/kaishi00/hermes-conduit-notifier/blob/98c32662fe351f835eaa6102226ae5708c9e0e18/tests/test_inbox.py#L266-L300)의 `test_the_tool_stays_with_the_main_conversation`은 하위 에이전트 차단을 검사한다.
- [test_the_same_event_twice_is_kept_once와 인접 시험](https://github.com/kaishi00/hermes-conduit-notifier/blob/98c32662fe351f835eaa6102226ae5708c9e0e18/tests/test_inbox.py#L132-L185)은 재전송·인증 코드 제외·다른 키 거부를 다룬다. [미실행] 공개 시험 코드를 읽었으며 기기와 서버에서 실행하지 않았다.

## [제안] HEJO 가계부 적용

- 기기에서 거래 식별자·유형·시각·가맹점·금액 등 필요한 항목만 추출한다. 원문과 인증정보는 전송·기록에서 제외하고 서버에서도 허용 필드만 받는다.
- 응답 유실 시 같은 이벤트 ID로 재시도한다. 장부는 별도로 거래 중복을 확인하고, 출처가 다른 알림의 금액과 시각만 일치하면 검토 대상으로 둔다.
- 전액·부분 취소는 원승인에 연결해 취소액만 한 번 차감한다. 원승인 누락이나 금액 불일치 시 반영을 보류하고 보고에 표시한다.
