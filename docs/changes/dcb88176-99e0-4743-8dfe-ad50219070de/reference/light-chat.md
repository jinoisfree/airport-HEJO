# light-chat

기준 162eb785. 충돌하면 light-corrections.md → design.md → 실제 코드 순으로 확인한다. M/=apps/macos/HejoApp/Sources/HejoApp/, W/=plugin/dashboard/webapp/

## 채팅 카드 틀
- behavior: 라이트 모드에서 위쪽 막대 아래를 모두 채우는 카드 하나. 머리, 대화 목록, 안내 줄, 입력창이 이 안에 들어간다. 라이트에는 개발실 뒤집기가 없다(devLink가 nil).
- visual: cardBackground 바탕(어두움 1F2126, 밝음 F7F8FA), 모서리 16, cardBorder 1pt(흰색 .06 / 24324A .12), 그림자 검정 .45 / .18, radius 24, y 12. 창 안쪽 좌우와 아래 여백 12. 글자 cardInk E4E6EB / 171717.
- webappNow: missing
- carryOver: adapted
- note: 웹앱 채팅은 카드 없이 화면 끝까지 찬다. 아이폰에서는 같은 카드 모양에 안전 영역과 키보드 높이(viewport.js의 --app-height)를 맞춰야 한다. base.css에 대부분의 색 토큰이 있으나 ticketNumber, stamp, 보드 타일 색은 없고 dim 계열과 밝은 테마 error 값은 맥과 다르다.
- evidence: ["~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/DevFlipCard.swift:78-87", "~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatView.swift:83-84", "~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/LightTerminalView.swift:17-28", "~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/TerminalPalette.swift:55-94", "~/hejo-worktrees/integrate-0813/plugin/dashboard/webapp/css/chat.css:1-6", "~/hejo-worktrees/integrate-0813/plugin/dashboard/webapp/css/base.css:1-31"]

## 연결 중·연결 실패 카드
- behavior: 관제실을 아직 못 열었을 때 채팅 카드 자리에 나온다. '관제실에 연결하는 중…'과 스피너, '서버 연결을 확인해 주세요.'와 다시 연결 / 전체 모드에서 연결 설정 열기, 실패 문구와 다시 읽기 / 관제실 설정 열기 / 작성 화면 닫기. 닫을 때 '작성 중인 새 주제를 닫을까요?'를 묻는다.
- visual: cardBackground, 모서리 16, cardBorder 1.
- endpoints: ["GET /head", "GET /projects/{project_id}"]
- webappNow: partial
- carryOver: adapted
- note: 다른 영역과 겹칠 수 있다. 전체 모드나 설정을 여는 버튼은 아이폰에 갈 곳이 없어 안내 문구로 바꿔야 한다. 엔드포인트 목록은 이 화면의 호출을 끝까지 따라가 확인하지 않았다(unverified).
- evidence: ["~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/LightTerminalView.swift:52-92", "~/hejo-worktrees/integrate-0813/plugin/dashboard/webapp/js/views/chat.js:115-140"]

## 편명(HJ001)
- behavior: 고른 주제의 편명을 카드 머리 왼쪽에 보인다. 누르는 기능은 없다. 라이트에서는 제목을 위쪽 막대가 보이므로 카드 머리에는 넣지 않는다.
- visual: 고정폭 12 semibold, ticketNumber(어두움 FFC53D, 밝음 8A5C00). 머리 줄은 간격 10, 좌우 12, 위 10.
- endpoints: ["GET /topics/{topic_id}"]
- webappNow: partial
- carryOver: same
- note: 웹앱은 위쪽 막대에 회색 500 12px로 보인다. 카드 머리는 없다.
- evidence: ["~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatView.swift:339-345", "~/hejo-worktrees/integrate-0813/plugin/dashboard/webapp/js/views/topics.js:19-23", "~/hejo-worktrees/integrate-0813/plugin/dashboard/webapp/css/topics.css:6"]

## 상태 타일(HOLDING·PAGING·BOARDING·DEPARTED·DELAYED)
- behavior: 주제 상태를 글자마다 한 칸인 플랩 타일로 보인다. 상태가 바뀌면 달라진 글자만 뒤집힌다.
- visual: 칸 10x16, 간격 1, 고정폭 10 semibold, 바탕 151A21, 모서리 2, 흰색 .06 테두리, 가운데 검정 .65 1pt 선. 글자색: HOLDING·PAGING FFC53D, BOARDING 5FE0A0, DEPARTED 5D6470, DELAYED FF7B72. 뒤집기: rotateX 0→90 easeIn .08초 뒤 -90→0 easeOut .08초. 움직임 줄이기면 없음.
- endpoints: ["GET /topics/{topic_id}", "GET /events (topic.updated)"]
- webappNow: partial
- carryOver: same
- note: 웹앱은 목록에만 일반 글자로 보인다. 값과 색 구분표(STATUS_TONE)는 이미 있다. CSS 3D 변환으로 같게 만들 수 있다.
- evidence: ["~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatView.swift:346-347", "~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/Components.swift:190-233", "~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Header/BoardingPassHeader.swift:45-46", "~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/TerminalPalette.swift:99-117", "~/hejo-worktrees/integrate-0813/plugin/dashboard/webapp/js/contract.js:31-34"]

## 방패 버튼(금고 및 잠금 요청)
- behavior: 헤드 공간을 골랐고 읽기 전용이 아닐 때만 보인다. 누르면 폭 360 팝오버가 뜨고 안에 '금고 열기'(설정의 금고 탭, 전체 모드로 바뀜), '직원 금고 · 승인 요청'(시트), 안내문, 동의 카드, '카드 입력 허용 · …' 결과 줄, 대기 요청 줄 '요청 확인 (N)'이 있다.
- visual: lock.shield, 누르는 자리 24x24. 팝오버 폭 360, 글자 12 medium, 좌우 20.
- endpoints: ["POST /vault"]
- webappNow: missing
- carryOver: mac_only
- note: 아이콘은 같은 자리에 둘 수 있고 누르면 '맥 앱에서 확인하세요' 안내로 바꾸는 것이 현재 계약 안의 방법이다. /vault는 브라우저 Origin 요청을 거절하고 기기 키 서명이 필요하며, 계약 1.13도 금고 결제 승인을 웹앱에 두지 않는다. 폰에서 실제로 승인하려면 계약과 서버를 바꿔야 한다. 라이트에서는 배경 금고 확인이 돌지 않는다.
- evidence: ["~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatView.swift:349-358", "~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Vault/Approval/VaultApprovalEntry.swift:30-114", "~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Model/TerminalModel.swift:119-157", "~/hejo-worktrees/integrate-0813/docs/api-contract.md:1340-1380"]

## 직원 금고 · 승인 요청 시트
- behavior: 방패 팝오버에서 연다. 대기 요청 카드와 승인·거절, 직원 선택 후 보안 화면 열기, 기기와 요청 조회, 승인 키 만들기, 처리 중 표시, 최근 금고 요청과 처리 결과(접기), 직원 다시 조회, 닫기가 있다. 헤드 연결이 없으면 '헤드 연결을 확인하세요.'
- visual: 폭 500, 세로 간격 12, 시스템 기본 버튼과 글자.
- endpoints: ["POST /vault"]
- webappNow: missing
- carryOver: mac_only
- note: 승인 키가 맥에 있고 직원 보안 화면도 맥 창이다. 폰에는 안내만 둔다.
- evidence: ["~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Vault/Approval/VaultApprovalPanel.swift:7-160", "~/hejo-worktrees/integrate-0813/docs/api-contract.md:1340-1380"]

## 대화 복사 버튼
- behavior: 주제의 모든 쪽을 끝까지 읽어 한 글로 클립보드에 넣는다. 첫 줄은 편명·프로젝트·제목, 그 아래 '[날짜 시각] 이름: 본문', 실패와 중지는 뒤에 표시, 스트리밍 중인 답은 뺀다. 복사하는 동안 눌리지 않는다. 실패하면 '대화를 복사하지 못했어요: …'.
- visual: doc.on.doc 12 medium, 24x24, 모서리 6, cardInk .18 테두리, cardSubtle. 복사 중에는 hourglass와 불투명도 .6.
- endpoints: ["GET /topics/{topic_id}/messages?limit=100&before="]
- webappNow: missing
- carryOver: adapted
- note: 사파리는 읽기가 끝난 뒤의 클립보드 쓰기를 막을 수 있어, 누른 순간 Promise를 담은 ClipboardItem을 넘기는 방식이 필요해 보인다. 실제 아이폰 동작은 unverified. https 연결이 전제다.
- evidence: ["~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatView.swift:359", "~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Header/BoardingPassHeader.swift:148", "~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Header/BoardingPassHeader.swift:295-316", "~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Model/TerminalModel.swift:2603-2652"]

## 복사 알림 '대화 N개를 복사했어요'
- behavior: 대화 복사가 끝나면 목록 아래쪽에 2초 떴다가 사라진다.
- visual: 12 medium, 캡슐, agentBubble 바탕과 테두리, 좌우 12 위아래 6, 그림자 .2 r6 y2, 목록 바닥에서 10 위, 투명도 전환.
- webappNow: missing
- carryOver: same
- evidence: ["~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatView.swift:136-140", "~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatView.swift:430-448", "~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Model/TerminalModel.swift:2644-2652"]

## … 메뉴(주제 관리)
- behavior: 누르면 '제목 바꾸기…', '주제 보관', 구분선, 빨간 '주제 삭제…'가 나온다. 보관된 주제에서는 앞의 둘이 꺼지고, 삭제할 대상이 없으면 삭제 항목이 없다.
- visual: ellipsis.circle, 24x24. 맥 시스템 메뉴.
- webappNow: missing
- carryOver: adapted
- note: 아이폰에서는 아래에서 올라오는 메뉴나 작은 팝오버로 바꾸고 누르는 자리를 44pt 이상으로 한다.
- evidence: ["~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatView.swift:360-374", "~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Header/BoardingPassHeader.swift:65-99"]

## 제목 바꾸기 카드
- behavior: '주제 제목 바꾸기' 카드에서 새 제목을 쓴다. 11자 제한과 글자 수 표시, 오류 줄, 취소(Esc)와 바꾸기(Return). 바깥을 누르면 닫힌다.
- visual: 폭 380, 안쪽 24, 모서리 18, 제목 17 bold, 오류 12, 가림막 060A12 .6, 그림자 .5 r30 y16.
- endpoints: ["PATCH /topics/{topic_id}"]
- webappNow: missing
- carryOver: adapted
- note: 같은 카드를 화면 폭에 맞춰 줄이고 키보드 위에 놓이게 한다. 입력 글자가 16px보다 작으면 사파리가 확대하므로 16px 이상이 안전하다(일반 지식, 이 저장소에서 확인하지 않음).
- evidence: ["~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/OverlayHost.swift:30-34", "~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/OverlayHost.swift:70-114"]

## 주제 보관
- behavior: 바로 보관하고 고른 주제를 비운다. 답이 진행 중이면 409로 거절되고 안내가 뜬다.
- visual: 메뉴 항목. 실패는 안내 줄(12, error)로 보인다.
- endpoints: ["POST /topics/{topic_id}/archive"]
- webappNow: missing
- carryOver: same
- evidence: ["~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Model/TerminalModel.swift:2418-2433", "~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Header/BoardingPassHeader.swift:65-99"]

## 주제 삭제 확인 창
- behavior: '이 주제를 삭제할까요?'를 묻고 취소(기본)와 삭제를 보인다. 고정한 아티팩트가 남는다는 줄을 덧붙인다(최대 2초 조회, 실패하면 '개수는 확인하지 못했어요'). 진행 중이거나 답을 기다리면 삭제할 수 없고, 서버가 지원하지 않으면 따로 안내한다.
- visual: 맥 시스템 알림 창, 삭제는 파괴적 버튼.
- endpoints: ["GET /artifacts", "DELETE /topics/{topic_id}"]
- webappNow: missing
- carryOver: adapted
- note: 웹앱 안의 확인 카드로 바꾸고 문구는 그대로 쓴다.
- evidence: ["~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/TopicDeleteConfirmation.swift:9-64", "~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Model/ArtifactDesk.swift:55-80", "~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Model/TerminalModel.swift:3065-3110"]

## 안내·오류 줄
- behavior: 목록과 입력창 사이에 놓기 거절이나 전송 실패 같은 안내 한 줄을 보인다. 첨부 관련 안내 줄은 따로 있다.
- visual: 12, error FF7B72, 좌우 20, 아래 6. 첨부 안내는 12 cardSubtle.
- webappNow: partial
- carryOver: same
- note: 웹앱은 위쪽 배너와 오류 글자로 보인다. 자리와 크기가 다르다.
- evidence: ["~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatView.swift:99-105", "~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatView.swift:129-134", "~/hejo-worktrees/integrate-0813/plugin/dashboard/webapp/js/views/chat.js:134-140"]

## 주제를 고르지 않은 빈 화면
- behavior: 고른 주제가 없으면 '주제를 고르거나 새 주제를 만드세요'(프로젝트도 없으면 '프로젝트를 고르세요')를 보인다. 통화 중이면 통화 줄도 남는다.
- visual: airplane.departure 28 cardSubtle, 글자 13, 가운데.
- webappNow: partial
- carryOver: same
- note: 웹앱은 문구가 다르고 '주제 고르기' 버튼이 있다. 버튼은 남겨도 좋다.
- evidence: ["~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatView.swift:256-268", "~/hejo-worktrees/integrate-0813/plugin/dashboard/webapp/js/views/chat.js:115-132"]

## 글이 없는 주제 안내
- behavior: 불러왔는데 글이 없으면 '아직 대화가 없어요. 아래에서 첫 메시지를 보내 보세요.'를 보인다.
- visual: 12 cardSubtle, 위 24.
- endpoints: ["GET /topics/{topic_id}/messages"]
- webappNow: partial
- carryOver: same
- note: 웹앱 문구는 '아직 글이 없어요. 아래에서 첫 글을 보내 보세요.'
- evidence: ["~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatView.swift:882-887", "~/hejo-worktrees/integrate-0813/plugin/dashboard/webapp/js/views/chat.js:130"]

## 대화 목록 배치와 말풍선 폭
- behavior: 글을 오래된 순서로 쌓는다. 내 글은 오른쪽, 직원 글은 왼쪽.
- visual: 좌우 20, 위 10, 아래 12, 줄 간격 8. 말풍선 최대 폭 = min(max(300, 줄 폭의 74%), 860, 줄 폭), 카드는 최소 360 기준. 본문 13.5(표준, 설정 12/13.5/15/17).
- endpoints: ["GET /topics/{topic_id}/messages"]
- webappNow: partial
- carryOver: adapted
- note: 웹앱은 여백 12, 간격 14, 최대 폭 90%, 본문 15px. 같은 식을 390pt 화면에 쓰면 말풍선은 300, 카드는 줄 전체다. 본문 크기는 읽기 쉽게 15px를 유지할지 정해야 한다.
- evidence: ["~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatView.swift:516-668", "~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/BubbleMetrics.swift:10-37", "~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Settings/Logic/BodyTextSize.swift:6-10", "~/hejo-worktrees/integrate-0813/plugin/dashboard/webapp/css/chat.css:5-26"]

## 이전 글 이어 읽기
- behavior: 처음 30개를 읽고, 위쪽 글이 보이기 시작하면 미리 더 읽는다. 읽는 동안 보던 자리를 지킨다.
- visual: 목록 맨 위 작은 스피너. 버튼은 없다.
- endpoints: ["GET /topics/{topic_id}/messages?before="]
- webappNow: has
- carryOver: same
- note: 웹앱은 위에서 60px 안이면 자동으로 읽고 '이전 글 보기' 버튼도 있다. 버튼을 없애고 스피너로 맞추면 된다.
- evidence: ["~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatView.swift:576-580", "~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatView.swift:877-879", "~/hejo-worktrees/integrate-0813/apps/macos/HejoCore/Sources/HejoCore/Paging/PageLoader.swift:19", "~/hejo-worktrees/integrate-0813/plugin/dashboard/webapp/js/views/chat.js:197-213"]

## 대화 읽기 실패 줄과 재시도
- behavior: 처음 읽기나 이전 글 읽기가 실패하면 '대화를 불러오지 못했어요 · 이유'와 재시도 버튼이 목록 위에 나온다.
- visual: exclamationmark.triangle error 색, 11 dim, 안쪽 8, roomBox 바탕, 모서리 10, line 테두리 1.5.
- endpoints: ["GET /topics/{topic_id}/messages"]
- webappNow: partial
- carryOver: same
- note: 웹앱은 위쪽 배너의 '다시 읽기'로 보인다.
- evidence: ["~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatView.swift:875-876", "~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/GatesView.swift:204-219", "~/hejo-worktrees/integrate-0813/plugin/dashboard/webapp/js/views/chat.js:134-140"]

## 최신 메시지로 이동 버튼
- behavior: 바닥에서 8pt 넘게 떨어졌거나 아래에 글이 더 있으면 뜬다. 누르면 맨 아래로 간다. 읽는 중에는 꺼진다.
- visual: 캡슐, arrow.down과 '최신 메시지로 이동' 12 medium, 좌우 12 위아래 7, cardBackground, agentBubbleBorder 테두리, 바닥에서 8.
- webappNow: has
- carryOver: same
- note: 웹앱 문구는 '맨 아래로 ↓'와 '새 글 ↓'. 문구와 모양을 맞춘다.
- evidence: ["~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatView.swift:890-913", "~/hejo-worktrees/integrate-0813/plugin/dashboard/webapp/js/views/chat.js:164-167", "~/hejo-worktrees/integrate-0813/plugin/dashboard/webapp/css/chat.css:13-14"]

## 따라 내려가기 규칙
- behavior: 바닥에 붙어 있을 때만 새 글과 늘어나는 답을 따라간다. 내가 보낸 글과 새 허락 요청 카드는 항상 아래로 내린다.
- visual: 바닥 판정 8pt.
- webappNow: partial
- carryOver: same
- note: 웹앱 바닥 판정은 80px이고 허락 카드는 목록 밖에 있다. 터치 관성 스크롤을 고려하면 8보다 넉넉한 값이 나을 수 있다.
- evidence: ["~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatView.swift:643-666", "~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/MessageScrollPolicy.swift", "~/hejo-worktrees/integrate-0813/plugin/dashboard/webapp/js/views/chat.js:150-184"]

## 주제별 읽던 자리 기억
- behavior: 다른 주제에 갔다 돌아오면 읽던 글로 돌아간다. 바닥에 있었으면 기억하지 않는다.
- visual: 보이는 요소 없음.
- webappNow: missing
- carryOver: adapted
- note: 웹앱은 항상 맨 아래에서 연다. 계약 1.13이 대화의 브라우저 저장을 막으므로 메모리에만 둔다. 앱을 다시 열면 사라진다.
- evidence: ["~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatView.swift:717-810", "~/hejo-worktrees/integrate-0813/plugin/dashboard/webapp/js/views/chat.js:74-80"]

## 대기 카드로 바로 가기
- behavior: 다른 곳에서 허락 요청을 눌러 들어오면 첫 대기 카드로 스크롤한다.
- visual: 보이는 요소 없음.
- endpoints: ["GET /pending"]
- webappNow: missing
- carryOver: adapted
- note: 웹앱은 카드가 목록 밖 #approvals 칸에 있어, 카드를 목록 안으로 옮길 때 함께 넣으면 된다.
- evidence: ["~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatView.swift:556", "~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatView.swift:737-739"]

## 답을 본 것으로 표시(안 읽음 해제)
- behavior: 끝난 직원 답이 화면에 보이면 그 주제의 새 답 표시를 지운다.
- visual: 목록이나 막대의 새 글 표시가 사라진다.
- webappNow: missing
- carryOver: adapted
- note: 맥은 이 기기 안에서만 기록한다. 계약 4절에서 읽음 저장 경로를 찾지 못했다. 웹앱은 메모리로만 따라 할 수 있고, 맥과 맞추려면 서버 변경이 필요하다.
- evidence: ["~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatView.swift:453-473", "~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Model/TerminalModel.swift:623-628"]

## 말없는 답 숨기기
- behavior: 내용이 없는 표시용 답은 목록에서 뺀다.
- visual: 보이는 요소 없음.
- webappNow: has
- carryOver: same
- evidence: ["~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatView.swift:568", "~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/SilentReply.swift", "~/hejo-worktrees/integrate-0813/plugin/dashboard/webapp/js/views/chat.js:231-235"]

## 말풍선 등장 효과
- behavior: 새로 붙은 글만 움직이며 나타나고 위의 글들이 함께 밀려 올라간다. 처음 읽기, 다시 읽기, 이전 글, 움직임 줄이기에서는 없다. 아래에 글이 더 있으면 밀기는 하지 않는다.
- visual: .3초 easeOut. 내 글: 가로 1.12→1(오른쪽 아래 기준), y 16→0, 투명 0→1. 직원 글: y 10→0, 투명 0→1. 밀림 최대 160, 높이를 모르면 60.
- webappNow: missing
- carryOver: same
- note: CSP가 인라인 style 속성을 막으므로 클래스와 CSS 변수, 또는 element.animate를 쓴다. viewport.js가 이미 스크립트로 CSS 변수를 바꾸고 있다. prefers-reduced-motion을 따른다.
- evidence: ["~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/BubbleEntrance.swift:6-87", "~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/BubbleEntranceEffect.swift:59-142", "~/hejo-worktrees/integrate-0813/plugin/dashboard/webapp/js/viewport.js:1-55"]

## 내 말풍선
- behavior: 내가 보낸 글을 오른쪽에 서식과 함께 보인다.
- visual: userBubble 3A3D46 / 171717, 글자 F1F2F4 / 흰색, 모서리 14·14·4(오른쪽 아래)·14, 좌우 12 위아래 8. 밝은 테마에서도 어두운 서식 색을 쓴다.
- endpoints: ["GET /topics/{topic_id}/messages", "GET /events (message.created)"]
- webappNow: has
- carryOver: same
- note: 웹앱은 같은 모양에 15px. 맥은 내 글에 시각을 보이지 않는다.
- evidence: ["~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatView.swift:1012-1045", "~/hejo-worktrees/integrate-0813/plugin/dashboard/webapp/css/chat.css:24-26"]

## 전달·읽음 줄('○○에게 전달됨 · 읽음')
- behavior: 내 글 아래에 받은 직원을 보인다. 프로젝트 직원이 한 명이면 이름 줄을 숨긴다. 전달이 실행 중이거나 끝나면 ' · 읽음'이 붙는다. 이 세션에서 못 본 지난 글은 읽은 것으로 본다.
- visual: 11 cardSubtle. 자리를 미리 비워 두고 .3초 easeOut으로 나타난다.
- endpoints: ["POST /topics/{topic_id}/messages", "GET /events (message.created, message.completed)"]
- webappNow: partial
- carryOver: same
- note: 웹앱은 '○○에게 · 시각'만 보이고 응답과 이벤트의 deliveries를 버린다. 서버 변경 없이 상태에 남기면 된다.
- evidence: ["~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatView.swift:1205-1250", "~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/RecipientDisplay.swift:121-128", "~/hejo-worktrees/integrate-0813/plugin/dashboard/webapp/js/views/chat.js:284-333", "~/hejo-worktrees/integrate-0813/plugin/dashboard/webapp/js/store.js:87-116"]

## 음성 표시와 '고급' 표시
- behavior: 음성대화로 보낸 내 글에 '음성', 고급 모델이 답한 직원 글에 '고급'이 붙는다.
- visual: 음성: waveform 11 cardSubtle. 고급: sparkles 11 semibold cardInk.
- endpoints: ["GET /topics/{topic_id}/messages"]
- webappNow: missing
- carryOver: same
- note: 메시지의 voice.route만 보면 되므로 웹앱에 통화 기능이 없어도 보일 수 있다. 모르는 route는 fast로 본다.
- evidence: ["~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatView.swift:1034-1041", "~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatView.swift:1252-1264"]

## 관제탑 연결 띠(↘ TWR)
- behavior: 헤드가 넘긴 글 위에 '관제탑이 대신 쓴 지시' 또는 '관제탑이 연결한 글'과 '원래 대화 보기' 버튼을 보인다. 버튼은 원래 주제를 연다. 라이트에서 관제실 밖 주제면 전체 모드로 바뀐다.
- visual: ↘ TWR 고정폭 10 bold amberInk, accent 바탕 모서리 4, 좌우 5 위아래 2. 설명 12 medium, 버튼 11 medium accent. 띠는 좌우 10 위아래 6, accent .06, 점선 accent .55 [4,3], 모서리 8.
- endpoints: ["GET /topics/{origin_topic_id}"]
- webappNow: partial
- carryOver: adapted
- note: 웹앱은 '헤드가 쓴 글' 배지만 있다. 폰에는 전체 모드가 없으므로 웹앱 안에서 그 주제를 고르게 한다. 라이트가 보이는 관제실 안에서는 이 띠가 드물 수 있다.
- evidence: ["~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatView.swift:1534-1581", "~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Model/TerminalModel.swift:1275-1300", "~/hejo-worktrees/integrate-0813/plugin/dashboard/webapp/js/views/chat.js:283-285"]

## 말풍선 우클릭 메뉴: 복사
- behavior: 내 글이나 직원 글을 우클릭하면 '복사'로 원문 마크다운을 클립보드에 넣는다.
- visual: 맥 시스템 메뉴.
- webappNow: missing
- carryOver: adapted
- note: 아이폰에는 우클릭이 없다. 길게 누르기 메뉴로 바꾸되, 웹앱은 본문 글자 선택을 허용하고 있어 사파리의 선택 동작과 겹친다. 누르는 자리를 말풍선 바깥 버튼으로 두는 방법도 있다.
- evidence: ["~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatView.swift:1028", "~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatView.swift:1150-1160", "~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Model/TerminalModel.swift:2592-2598", "~/hejo-worktrees/integrate-0813/plugin/dashboard/webapp/css/chat.css:17"]

## 직원 글 우클릭 메뉴: 개발실에 맡기기
- behavior: 직원 답을 AI 개발실 초안으로 넘기고 전체 모드의 개발실을 연다.
- visual: 맥 시스템 메뉴 항목.
- webappNow: missing
- carryOver: mac_only
- note: 개발실 화면이 전체 모드에만 있다. 폰에는 넣지 않는다.
- evidence: ["~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatView.swift:1150-1160", "~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Model/TerminalNavigation.swift:29-30"]

## 첨부 칩
- behavior: 라이트에서는 사진도 파일도 이름만 있는 칩으로 보이고 '파일 이름만 확인할 수 있어요'가 붙는다. 누르는 기능은 없다. 헤드의 검색 결과 사진도 같다.
- visual: doc 아이콘과 이름 12 medium, 가운데 줄임, 좌우 8 위아래 4, primary .1 바탕, 모서리 6. 안내 11.
- endpoints: ["GET /topics/{topic_id}/messages"]
- webappNow: partial
- carryOver: same
- note: 웹앱은 '첨부 · 이름' 글 한 줄이다. 사진 타일(220x160)과 확대 팝오버(640)는 전체 모드에만 있다. 폰에서 사진을 보이려면 GET /topics/{topic_id}/attachments/{attachment_id}의 base64를 쓰고 CSP img-src에 blob: 또는 data:를 더해야 하며, 이는 라이트 모드보다 넓은 범위다.
- evidence: ["~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/MessageAttachmentsView.swift:13-31", "~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatView.swift:1080-1094", "~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/DelegationLinks.swift:84-145", "~/hejo-worktrees/integrate-0813/plugin/dashboard/webapp/js/views/chat.js:324-326", "~/hejo-worktrees/integrate-0813/docs/api-contract.md:1047"]

## 직원 아바타
- behavior: 직원 답 머리에 둥근 사진을 보인다. 이 맥에 저장한 사진, 프로필 사진, 색 이니셜 순서로 고른다.
- visual: 지름 22 원. 이니셜은 흰색 semibold, 크기의 .42. 색 B86A4B, 3D8F82, 4A78B5, 8A6FB0, 7D8A3C를 프로필 이름의 FNV-1a 값으로 고른다.
- endpoints: ["GET /agents", "GET /agents/{profile}/avatar"]
- webappNow: missing
- carryOver: same
- note: 같은 주소의 img로 읽을 수 있다(CSP img-src 'self'). avatar_version이 바뀔 때만 다시 읽는다. 이 맥에만 있는 기기 사진은 폰에서 볼 수 없다(mac_only).
- evidence: ["~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/Components.swift:111-185", "~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/AvatarPalette.swift:7-31", "~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/AgentRowRules.swift:8"]

## 직원 이름과 시각
- behavior: 답 머리에 이름과 ' · HH:mm'을 보인다.
- visual: 이름 12 semibold cardInk, 시각 11 cardSubtle. 머리 줄 간격 6, 줄 안 세로 간격 4.
- endpoints: ["GET /topics/{topic_id}/messages"]
- webappNow: partial
- carryOver: same
- note: 웹앱은 이름 13px, 시각 12px. 오늘이 아니면 날짜도 붙인다.
- evidence: ["~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatView.swift:1268-1295", "~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/AgentRowRules.swift:10-12", "~/hejo-worktrees/integrate-0813/plugin/dashboard/webapp/css/chat.css:28-29"]

## 답 평가(좋았다·보통이다·별로다)
- behavior: 스트리밍이 아닌 직원 답에 버튼 셋이 나온다. 다시 누르면 취소된다. 저장 중에는 꺼진다. 실패하면 '평가를 저장하지 못했어요.'
- visual: hand.thumbsup, minus.circle, hand.thumbsdown 12, 각 22x22, 간격 2, cardSubtle. 고르면 채운 아이콘과 ticketNumber 색. 실패 글 11 error.
- endpoints: ["PUT /messages/{message_id}/rating"]
- webappNow: missing
- carryOver: adapted
- note: 누르는 자리를 넓힌다. 평가는 이벤트로 오지 않으므로 응답을 받은 뒤 화면 상태를 직접 고친다. 이 경로는 계약 6절(815행)에서 확인했다.
- evidence: ["~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/AnswerRatingView.swift", "~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatView.swift:1064-1066", "~/hejo-worktrees/integrate-0813/docs/api-contract.md:815"]

## 답 복사 버튼
- behavior: 글이 있는 직원 답의 원문을 복사하고 1.5초 동안 체크로 바뀐다.
- visual: doc.on.doc 12, 22x22 → checkmark ticketNumber 색.
- webappNow: missing
- carryOver: same
- note: 글이 이미 메모리에 있어 누른 순간 바로 쓸 수 있다. 누르는 자리는 넓힌다.
- evidence: ["~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/MessageCopyButton.swift", "~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/MessageCopyFeedback.swift", "~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/AgentRowRules.swift:21-23"]

## 직원 말풍선과 실패·중단 줄
- behavior: 답 본문을 보인다. 스트리밍 중 글이 비면 말풍선을 그리지 않는다. 실패하면 '답하지 못했어요 · 이유', 중단하면 '중단됨'이 말풍선 안에 붙는다.
- visual: agentBubble 2B2D34 / 흰색, 테두리 3A3D45 / 171717 .08 1pt, 모서리 14·14·14·4(왼쪽 아래), 좌우 12 위아래 8. 상태 줄 11, 실패 error, 중단 cardSubtle.
- endpoints: ["GET /topics/{topic_id}/messages", "GET /events (message.delta, message.completed)"]
- webappNow: partial
- carryOver: same
- note: 웹앱은 말풍선은 같고 상태 줄이 말풍선 아래 13px, 문구는 '중단했어요'. 이벤트 이름 message.delta는 이번에 다시 확인하지 않았다(unverified).
- evidence: ["~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatView.swift:1127-1163", "~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/AgentRowRules.swift:26-33", "~/hejo-worktrees/integrate-0813/plugin/dashboard/webapp/js/views/chat.js:318-322"]

## 본문 서식과 링크
- behavior: 제목, 목록, 인용, 체크, 표, 5색 글자, 코드 블록, 안내 상자, 링크를 그린다. 링크는 http·https만 연다. 20000자 이상은 일반 글로 보인다.
- visual: 본문 13.5 기준 제목 18 / 15.5 / 14, 인라인 코드 12.3, 코드 블록 12, 표 12.5, 언어 표시 10, 줄 여분 .3배, 목록 들여쓰기 18.
- webappNow: has
- carryOver: same
- note: 웹앱에 전용 서식 모듈이 있다. 수치를 하나씩 맞춰 보지는 않았다.
- evidence: ["~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Markdown/MarkdownStyler.swift:35-60", "~/hejo-worktrees/integrate-0813/plugin/dashboard/webapp/js/markdown.js:335-450", "~/hejo-worktrees/integrate-0813/plugin/dashboard/webapp/css/markdown.css"]

## 본문 속 @직원·HJ001 칩
- behavior: HJ001을 누르면 불러온 주제 가운데 그 편명을 고른다. @직원은 직원 정보를 열지만, 그 화면이 전체 모드에만 있어 라이트에서는 보이는 변화가 없다.
- visual: 본문 안 칩.
- webappNow: partial
- carryOver: same
- note: 웹앱 칩은 누를 수 없는 글자다. 편명 칩만 버튼으로 바꾸면 라이트와 같다.
- evidence: ["~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatView.swift:969-981", "~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/MarkdownChipRouting.swift", "~/hejo-worktrees/integrate-0813/plugin/dashboard/webapp/js/markdown.js:405-428"]

## CLEARED 도장
- behavior: 허락을 받고 만든 답(cleared)의 오른쪽 위에 둥근 도장을 찍는다. 누르는 기능은 없다.
- visual: 104x104, x 26 y -34, -14도, stamp 5FE0A0 .5(screen) / 1A7A50 .72(multiply). 100 기준 고리 r47 2.6, r43 1, r28.5 1.3. 둘레 글 'CLEARED · HEJO TERMINAL · GATE …' 고정폭 7.4 bold, CLEARED 10.5 heavy, 날짜 7, '허락함' 6, 비행기 14. 줄 위 여백 24.
- endpoints: ["GET /topics/{topic_id}/messages"]
- webappNow: partial
- carryOver: same
- note: 웹앱은 작은 CLEARED 배지다. SVG 요소와 textPath로 그릴 수 있다. 관제실의 GATE 값은 TWR.
- evidence: ["~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatView.swift:1144-1149", "~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/Components.swift:305-355", "~/hejo-worktrees/integrate-0813/plugin/dashboard/webapp/js/views/chat.js:295"]

## 아티팩트 칩
- behavior: 답 속 아티팩트를 제목·종류·판 칩으로 보인다. 스트리밍 중 '만드는 중', 파일이 없으면 '파일을 가져오지 못했어요'. 라이트에서 누르면 전체 모드의 아티팩트 화면으로 바뀐다.
- visual: 폭 276, 안쪽 7, 모서리 9, cardBackground, agentBubbleBorder. 그림 칸 54x42 모서리 4, 종이 FBFAF7, 잉크 5C626E, 아이콘 18. 제목 13 semibold, 설명 12.
- endpoints: ["GET /artifacts/{artifact_id}/versions/{version}", "GET /artifacts/{artifact_id}/versions/{version}/file"]
- webappNow: has
- carryOver: adapted
- note: 웹앱은 자체 전체 화면 보기로 연다. 전체 모드가 없는 폰에서는 이 방식이 맞다. 웹·이미지 종류는 계약 1.13에 따라 원문만 보인다. 칩 크기와 아이콘 모양은 맞춰야 한다.
- evidence: ["~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Artifacts/Fence/ArtifactChip.swift", "~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Model/ArtifactDesk.swift:9-47", "~/hejo-worktrees/integrate-0813/plugin/dashboard/webapp/js/views/artifact.js", "~/hejo-worktrees/integrate-0813/plugin/dashboard/webapp/css/artifact.css:1-17"]

## 위임 연결 줄(넘긴 작업·자세히 보기)
- behavior: 헤드 답 아래에 '넘긴 작업 · 직원의 HJ00N 제목' 또는 '자세히 보기 · …' 줄이 붙는다. 누르면 그 주제를 연다. 라이트에서 다른 프로젝트면 전체 모드로 바뀐다.
- visual: arrow.turn.down.right 또는 doc.text.magnifyingglass, 12 medium accent, 두 줄까지, 좌우 10 위아래 5, accent .06 바탕, accent .45 테두리, 모서리 8, 말풍선 폭 전체.
- endpoints: ["GET /topics/{topic_id}"]
- webappNow: partial
- carryOver: adapted
- note: 웹앱은 누를 수 없는 '→ 이름 · HJ… 제목' 글이다. 폰에서는 웹앱 안에서 그 프로젝트와 주제를 고르게 한다. '결제 후 화면' 사진은 라이트에 나오지 않는다.
- evidence: ["~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/DelegationLinks.swift:32-82", "~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatView.swift:1091-1096", "~/hejo-worktrees/integrate-0813/plugin/dashboard/webapp/js/views/chat.js:291-298"]

## 고객 카드
- behavior: 고객 채널 메시지를 카드로 그린다. 길면 '더 보기/접기', 아래에 승인·거절·의견·종결 버튼(글자를 메시지로 보냄), 'DM 미리보기' 팝오버가 있다.
- visual: 왼쪽 3pt ticketNumber 막대, 10줄이 넘으면 190pt에서 접힘.
- endpoints: ["POST /topics/{topic_id}/messages"]
- webappNow: partial
- carryOver: adapted
- note: 고객 채널은 일반 프로젝트에 붙으므로 관제실만 보이는 라이트에서는 나올 가능성이 낮다(도달 여부 unverified). 웹앱은 card.markdown과 '승인·거절은 맥 앱에서 해 주세요'를 보인다.
- evidence: ["~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/CustomerCardViews.swift", "~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/CustomerCardLayout.swift", "~/hejo-worktrees/integrate-0813/plugin/dashboard/webapp/js/views/chat.js:290-299"]

## 작업 단계 줄(게이트 판)
- behavior: 답을 만드는 동안 쓰는 도구와 스킬을 한국어 이름으로 한 줄씩 보인다. 끝난 단계는 최근 3개와 진행 중인 단계만 남기고 '이전 N단계' 또는 '오래된 활동은 생략됐어요'로 줄인다. 실패는 '실패 · 2초'.
- visual: 판 36x25 모서리 5, 고정폭 13 semibold. 진행 중 FFC452에 번호와 00DC73 빛이 1.65초에 한 바퀴(2pt). 완료 OK 7CDDC4 / 11725E, 실패 ✕ FF7B72 / B3261E, 바탕 .16. 뒤집기 .64초 cubic-bezier(.45,0,.2,1). 글자 12, 오른쪽 시간 고정폭 10, 줄임 글 10 왼쪽 44.
- endpoints: ["GET /topics/{topic_id}/messages", "GET /events (message.activity)"]
- webappNow: partial
- carryOver: same
- note: 웹앱은 점 세 개와 마지막 활동 이름만 보인다. 자료는 메시지의 activities에 이미 있다. 맥의 표시 설정(자세히·간단히·끄기)은 그 맥에만 저장되므로 폰은 기본값 자세히를 쓴다.
- evidence: ["~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ActivityViews.swift", "~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/FlightGate.swift", "~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/FlightStep.swift", "~/hejo-worktrees/integrate-0813/plugin/dashboard/webapp/js/views/chat.js:310-321"]

## 활주로 진행 표시
- behavior: 답을 만드는 동안 비행기가 활주로를 나아가고, 끝나면 이륙한 뒤 '작업 완료'에서 'DEPARTED'로 바뀐다. 걸린 시간과 '답변을 준비하고 있습니다', '답변을 작성하고 있습니다', '생각 중', '작업 중', '중지를 요청했어요'를 보인다. 화살표로 단계를 접고 편다.
- visual: 높이 26, 점선 2pt [7,6] 초당 10pt, accent 비행기 위치 = 시간/(시간+12), 구름 자국 CCEAFF / 477294, 표시등 1.8초, .64초 기다린 뒤 1.5초 이륙. 시간 고정폭 10.
- endpoints: ["GET /events (message.activity, message.completed)"]
- webappNow: missing
- carryOver: same
- note: SVG와 CSS 애니메이션으로 만들 수 있다. 움직임 줄이기에서는 멈춘 모습을 보인다. 화면이 꺼졌다 돌아온 뒤의 시간은 started_at으로 다시 계산해야 한다.
- evidence: ["~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/FlightRunway.swift", "~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ActivityViews.swift", "~/hejo-worktrees/integrate-0813/plugin/dashboard/webapp/css/chat.css:42-46"]

## 끝난 답의 활동 요약
- behavior: 답이 끝나면 '도구 N개 · 스킬 M개 사용' 한 줄이 남고, 누르면 활동 목록이 펼쳐진다.
- visual: 11 cardSubtle, 화살표 8. 펼친 목록 안쪽 8, cardInk .04 바탕, 모서리 8, wrench·book·brain 아이콘과 상태·걸린 시간.
- endpoints: ["GET /topics/{topic_id}/messages"]
- webappNow: missing
- carryOver: same
- evidence: ["~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ActivityViews.swift:191-257"]

## 다시 시도 버튼
- behavior: 실패한 직원 답에 나온다. 전달 번호가 없거나 후속 답이면 나오지 않는다. 누르면 '다시 시도 요청함'으로 바뀐다.
- visual: arrow.clockwise, 11 medium, 높이 22, 안쪽 8, 모서리 6, cardInk .2 테두리.
- endpoints: ["POST /deliveries/{delivery_id}/retry"]
- webappNow: missing
- carryOver: same
- note: 409 delivery_not_retryable이면 상태를 다시 읽는다. 누르는 자리는 넓힌다.
- evidence: ["~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatView.swift:1170-1198", "~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/MessageButtonRules.swift", "~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Model/TerminalModel.swift:2655-2673", "~/hejo-worktrees/integrate-0813/docs/api-contract.md:1106"]

## 되돌리기 요청 버튼
- behavior: 중단한 답에 나온다. 누르면 그 직원에게 '이미 바꾼 것을 먼저 목록으로 보여 주고, 확인 뒤 되돌려 줘'를 보내고 '되돌리기 요청함'으로 바뀐다. 답이 진행 중이면 줄 세운다.
- visual: arrow.uturn.backward, 다시 시도와 같은 모양.
- endpoints: ["POST /topics/{topic_id}/messages"]
- webappNow: missing
- carryOver: same
- note: 웹앱의 보내기 함수는 mode를 넘기지 않아 mode: "queue"를 더해야 한다.
- evidence: ["~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Model/TerminalModel.swift:2676-2682", "~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/MessageActionsLogic.swift:56-58", "~/hejo-worktrees/integrate-0813/plugin/dashboard/webapp/js/api.js:179-183"]

## 허락·질문 카드(CLEARANCE REQUEST·PAGING)
- behavior: 대화 목록 안에 나온다. 허락은 명령을 보이고 한 번 허락 / 이 주제에서 항상 / 거절, 질문은 보기와 '답' 칸, 답하기. 넘어온 요청이면 '그 대화 보기'가 있다.
- visual: agentBubble, 모서리 12, F2A900 테두리 1.5, 안쪽 12. 머리 고정폭 10 자간 1 ticketNumber. 명령 고정폭 12, 1B1D22 / F2F2F3, 모서리 6. 버튼 최소 높이 28, 모서리 6.
- endpoints: ["GET /pending", "POST /pending/{id}/respond"]
- webappNow: partial
- carryOver: adapted
- note: 다른 영역과 겹칠 수 있다. 웹앱은 목록 밖의 칸에 두고 문구가 다르며(이번만 허락, 이 주제에서 계속 허락) 건너뛰기와 직접 입력이 더 있다. 버튼은 44pt 이상을 유지한다.
- evidence: ["~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatView.swift:1299-1472", "~/hejo-worktrees/integrate-0813/plugin/dashboard/webapp/js/views/approvals.js", "~/hejo-worktrees/integrate-0813/plugin/dashboard/webapp/js/contract.js:39-43", "~/hejo-worktrees/integrate-0813/plugin/dashboard/webapp/css/approvals.css:1-60"]

## 맥 기기 작업 승인·미리보기 카드
- behavior: 이 맥에서 하는 작업을 허락하고 지켜보는 카드가 목록 안에 나온다.
- visual: 세부 수치는 읽지 않음(unverified).
- endpoints: ["POST /device"]
- webappNow: missing
- carryOver: mac_only
- note: 작업 대상이 맥이고 통로를 맥 앱이 쥐고 있다. 폰에는 '맥 앱에서 확인' 안내만 가능하다.
- evidence: ["~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatView.swift:587-589", "~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatView.swift:1112-1115"]

## 보안 입력 카드
- behavior: 인증번호나 결제 비밀번호를 한 번 넣는 카드가 입력창 위에 나온다. 글자, 숫자판, 그림 숫자판, 기다리기, 화면 누르기의 다섯 가지와 남은 시간, 취소가 있다.
- visual: accent 테두리 1.5. 나머지 수치는 옮겨 적지 않음.
- endpoints: ["GET /topics/{topic_id}/secure-inputs", "POST /secure-inputs/{id}", "POST /secure-inputs/{id}/cancel", "GET /secure-inputs/{id}/picture", "GET /secure-inputs/{id}/screen", "POST /secure-inputs/{id}/screen"]
- webappNow: missing
- carryOver: adapted
- note: 다른 영역과 겹칠 수 있다. 웹앱 쿠키 요청을 서버가 받는지 확인하지 않았다(unverified). 그림과 화면은 base64 PNG라 CSP img-src를 넓히거나 canvas로 그려야 한다.
- evidence: ["~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatView.swift:114-120", "~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/SecureInputCard.swift:119-500", "~/hejo-worktrees/integrate-0813/docs/api-contract.md:603-608", "~/hejo-worktrees/integrate-0813/docs/api-contract.md:856"]

## 통화 종료 줄과 '다시 통화'
- behavior: 음성대화가 끝난 주제의 목록 끝에 '통화 종료 · 3분 12초'와 '다시 통화'를 보인다. 저절로 끊겼으면 이유 줄이 붙는다. 통화 중에는 숨는다.
- visual: 전화 아이콘 11, 글자 12 cardSubtle, 다시 통화 semibold cardInk, 높이 24, 좌우 9, composerHover 캡슐.
- endpoints: ["GET /head/voice", "GET /api/audio/voice-live/status", "POST /api/audio/voice-live/session"]
- webappNow: missing
- carryOver: unknown
- note: 이 기록은 서버가 아니라 그 앱의 메모리에만 있다. 웹앱에 통화 기능이 먼저 있어야 한다. 홈 화면 사파리의 마이크와 WebRTC, 웹앱에서 Hermes 음성 경로를 부를 수 있는지는 unverified.
- evidence: ["~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Voice/Views/VoiceCallBar.swift:175-211", "~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Voice/Views/VoiceCallText.swift:216-254", "~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Voice/VoiceContracts.swift:60-65", "~/hejo-worktrees/integrate-0813/docs/api-contract.md:81-82", "~/hejo-worktrees/integrate-0813/docs/api-contract.md:1203-1210"]

## 통화 줄
- behavior: 통화 중 입력창 위에 상태와 고급, 취소, 멈추기, 음소거, 끊기, 다시 시도, 음성대화 켜기, 마이크 설정 열기, 설정 열기, 닫기 가운데 맞는 버튼을 보인다. 고른 주제가 없어도 남는다.
- visual: 모서리 14, composerBackground 2B2D34(어두움).
- endpoints: ["GET /head/voice", "PUT /head/voice", "POST /topics/{topic_id}/messages"]
- webappNow: missing
- carryOver: unknown
- note: 다른 영역에서 자세히 다룰 항목. 폰 통화 가능 여부에 달렸다. '마이크 설정 열기'는 맥 설정이므로 폰에서는 안내로 바꿔야 한다.
- evidence: ["~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Voice/Views/VoiceCallBar.swift:5-173", "~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatView.swift:246-254"]

## 카드에 파일·글 끌어다 놓기
- behavior: 카드 어디에나 파일을 놓으면 첨부되고, 글을 놓으면 입력창에 들어간다. 폴더는 거절하고 안내한다. 보관된 주제거나 다른 카드가 떠 있으면 받지 않는다.
- visual: 파일을 끌고 있는 동안 F2A900 2pt 테두리, 모서리 16.
- endpoints: ["POST /topics/{topic_id}/attachments"]
- webappNow: missing
- carryOver: adapted
- note: 아이폰 홈 화면 앱에서는 끌어 놓기 대신 입력창의 첨부 버튼(사진·파일 고르기)으로 같은 일을 한다. 웹앱에는 아직 첨부 보내기가 없다.
- evidence: ["~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatView.swift:62-64", "~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatView.swift:237-244", "~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatDropZone.swift"]

## 버튼 누름·올림 효과와 도움말
- behavior: HejoButtonStyle을 쓰는 버튼은 누르면 살짝 작아지고 어두워진다. 마우스를 올리면 밝아지고 아이콘 버튼은 도움말이 뜬다.
- visual: 평소 불투명도 .92, 누름 .97배와 밝기 -.06(.10초 easeOut), 올림 밝기 +.06(.12초). 움직임 줄이기면 크기 변화 없음.
- webappNow: partial
- carryOver: adapted
- note: 누름 효과는 :active로 같게 만든다(지금은 밝기 1.15). 올림과 도움말은 터치에 없으므로 빼고 aria-label로 이름을 남긴다.
- evidence: ["~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/HejoButtonStyle.swift:6-91", "~/hejo-worktrees/integrate-0813/plugin/dashboard/webapp/css/base.css:65"]

## 이 영역의 단축키(Esc·Return)
- behavior: 제목 바꾸기 카드에서 Esc는 취소, Return은 바꾸기. 삭제 확인 창의 기본 버튼은 취소다. 이 영역에서 다른 단축키는 찾지 못했다.
- visual: 보이는 요소 없음.
- webappNow: missing
- carryOver: adapted
- note: 폰에서는 자판의 완료(Return)로 제출하고 바깥 누르기와 취소 버튼으로 닫는다. 외장 자판이면 Esc도 받을 수 있다.
- evidence: ["~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/OverlayHost.swift:70-114", "~/hejo-worktrees/integrate-0813/apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/TopicDeleteConfirmation.swift:9-64"]

