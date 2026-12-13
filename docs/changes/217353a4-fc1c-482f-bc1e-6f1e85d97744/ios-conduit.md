# iOS Conduit에서 단축어 입력이 도착하는 곳

## [확인] 공개 소스의 수집 범위

- [LogToHermesIntent.perform](https://github.com/kaishi00/hermes-conduit/blob/4510362d3af3c3ed9762e42365862af7bfc78dcc/Conduit/Intents/LogToHermesIntent.swift#L19-L99)은 단축어가 넘긴 종류·본문·출처·제목·금액·시각을 이벤트로 만든다. 일반 알림과 Wallet 결제는 별도 종류다.
- [ShortcutEvent.init](https://github.com/kaishi00/hermes-conduit/blob/4510362d3af3c3ed9762e42365862af7bfc78dcc/Conduit/Shortcuts/ShortcutInbox.swift#L45-L65)은 실행마다 UUID를 발급한다. 출처만 있어도 유효한 입력이므로 실행 성공이 금액 수집을 보장하지 않는다.
- [logShortcutEvent](https://github.com/kaishi00/hermes-conduit/blob/4510362d3af3c3ed9762e42365862af7bfc78dcc/Conduit/Services/AppState+ShortcutInbox.swift#L103-L135)는 빈 입력과 30일이 지난 입력을 거부한다. 인증 코드로 추정되거나 스팸으로 분류된 이벤트는 건너뛴다. 인텐트는 이 결과를 구분해 반환하지 않는다.

## [확인] 저장과 전송 실패

- 플러그인이 지원을 알리면 대기열에 넣는다. 지원 여부를 확인할 수 없으면 기존 키가 있어야 넣는다. 첫 연결 전 오프라인 입력은 유실될 수 있다.
- [ShortcutInboxQueue.add와 writeAll](https://github.com/kaishi00/hermes-conduit/blob/4510362d3af3c3ed9762e42365862af7bfc78dcc/Conduit/Shortcuts/ShortcutInbox.swift#L228-L350)은 대시보드·프로필별로 30일 이내에 발생한 마지막 50건을 유지한다. 로컬 JSON 파일에는 기기 최초 잠금 해제 전까지 iOS 파일 보호를 적용한다.
- [ShortcutInboxCrypto.agree와 envelope](https://github.com/kaishi00/hermes-conduit/blob/4510362d3af3c3ed9762e42365862af7bfc78dcc/Conduit/Shortcuts/ShortcutInbox.swift#L150-L210)는 Curve25519와 HKDF-SHA256으로 전송·응답 키를 분리하고 ChaCha20-Poly1305로 전송 본문을 암호화한다.
- [ShortcutInboxSender.send](https://github.com/kaishi00/hermes-conduit/blob/4510362d3af3c3ed9762e42365862af7bfc78dcc/Conduit/Shortcuts/ShortcutInbox.swift#L564-L619)는 `/api/plugins/conduit_push/inbox/ingest`로 일괄 전송한다. 키 유실을 뜻하는 409에만 키를 다시 합의해 한 번 재시도한다.
- 요청 성공 시 항목별 결과를 검사하지 않고 해당 묶음을 지운다. 전송 실패 시 [drainShortcutInbox](https://github.com/kaishi00/hermes-conduit/blob/4510362d3af3c3ed9762e42365862af7bfc78dcc/Conduit/Services/AppState+ShortcutInbox.swift#L136-L171)가 재연결 때 남은 항목을 다시 보낸다.

## [제안] HEJO 가계부

- 가상 알림 ‘별구름상점 4,200원 승인’에서 가맹점·금액·승인 구분·거래 시각만 추출한다. 본문이 없거나 인증 코드가 섞이면 자동 기장을 보류한다.
- 재전송에는 같은 이벤트 ID를 쓰고 수신 확인과 장부 반영을 구분한다. 같은 알림을 새로 실행하면 ID가 달라지므로 유사 거래는 검토 대상으로 둔다.
- [미확정] 현대카드 알림 본문 전달과 잠금 중 실행은 공개 코드만으로 판단할 수 없다. [미실행] 실기기 시험.
