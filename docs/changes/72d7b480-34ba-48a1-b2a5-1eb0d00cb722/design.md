# 펫 말풍선 설계 v2

경로는 apps/macos/HejoApp/Sources/HejoApp/Pet 기준이다. [구조](../../ARCHITECTURE.md)와 [계약](../../api-contract.md)을 유지한다. 플러그인 DB가 대화 원본이다. 앱만 기존 화면 메모리에 알림 수명 동안 본문과 시간을 보관한다.

- Logic/PetStateSource.swift의 petSnapshot은 전문을 이미 준다. Logic/PetBubbleNotice.swift의 replyNotice는 첫 줄만 쓰고 update는 12초에 비운다. PetNotice.replyBody: String?에 새 답변 전문만 담는다. 기존 detail은 요약으로 유지한다. 같은 메시지의 completed 안내가 전문을 덮지 않게 한다.
- Views/PetView.swift는 231pt, alertUntil은 3초다. 본문 있는 답변만 두 기한을 단일 PetNoticeEngine의 단조 시계로 교체한다. update에 reading: Bool = false를 추가한다. 최초 표시부터 이전 구간의 읽기 정지 시간을 제외한 경과를 차감한다. Window/PetController.swift가 상호작용 변화와 만료 시각에 갱신하며 기존 주기 갱신으로 연장하지 않는다. 다른 알림의 기존 시간은 유지한다.
- Views/PetBubbleViews.swift의 고정 한 줄 대신 FoldedBubbleView.setReplyBody(_ text: String?, id: String?), replySize: CGSize, onScrollActivity: ((Bool) -> Void)?를 제공한다. 기존 버튼과 입력줄 위치는 같은 본문 측정 결과를 쓴다. 줄바꿈과 빈 줄을 보존하고 동일 ID 갱신에는 스크롤을 유지한다. 새 ID는 맨 위에서 시작한다. 스크롤 관성과 일반 휠 종료를 처리하고 본문 클릭과 버튼 이벤트를 구분한다.
- Views/BubbleReply.swift가 입력 포커스, 미전송 글, 전송 중을 isInteracting: Bool로 제공한다. PetView가 말풍선 위 포인터와 스크롤 상태를 합친다. 단순 입력줄 노출은 정지 사유가 아니다. 스크롤 중 자동 입력줄 열림에 따른 위치 이동을 막는다. 기존 PetLayout의 화면 제약을 활용한다.
- 연결 해제 시 엔진 초기화, 터미널 열기와 쉬기 및 닫기 시 알림 종료를 유지한다. 일괄 12초 연장은 상호작용별 잔여 시간과 전문 읽기를 충족하지 못한다.

## 갈래 간 동작 기준

- TIME은 pick이 답변을 처음 선택할 때 시계를 시작한다. 이후 허락·질문, 오류, 답변 작성 중 표시가 앞서면 기존 우선순위를 따르고 가려진 답변의 읽기 신호를 해제한다. 가림 자체는 정지 이유가 아니므로 남은 시간이 지나면 재표시하지 않는다.
- TIME은 post의 접두어 추가 전 원래 id가 "completed:" + 현재 전문 메시지 ID와 정확히 일치하면 false를 반환해 내용과 남은 시간을 보존한다. 안내가 먼저 오면 전문이 도착할 때 대체하고 그때부터 8초를 센다. 다른 ID와 본문 없는 안내에는 기존 규칙을 쓴다.
- BODY의 replySize는 제목, 본문, 여백, 버튼을 포함하고 답장 입력줄은 제외한다. preferredReplySize(forWidth:)로 가용 폭에서 같은 측정식을 사용한다. 통합 담당이 400pt 이내에서 PetLayout이 허용하는 폭을 구해 BODY에 재측정을 요청한다. PetView는 그 높이에 입력줄만 더하고 입력줄 시작점을 replySize.height로 정한다. 실제 높이가 더 좁으면 BODY가 고정 요소를 먼저 확보하고 본문 스크롤 영역을 줄인다. 버튼 위치도 실제 본문 하단을 따른다.
- BODY는 사용자 휠 이벤트만 onScrollActivity로 전달한다. 배치, 초기 맨 위 이동, 크기 변경, 프로그램적 위치 복원은 제외한다. 마지막 일반 휠 또는 관성 이동 후 0.2초 동안 후속 이벤트가 없으면 종료 단계 누락 여부와 관계없이 신호를 해제한다. 새 이벤트마다 해제 기한을 갱신하고 ID 교체 시 이전 예약을 무효화한다. 0.2초는 연속 이벤트 간 짧은 공백을 묶되 기존 답장 열림 대기 0.3초보다 짧게 둔 설계값이다. 주입한 단조 시계와 동일한 시간축에서 시험한다.
