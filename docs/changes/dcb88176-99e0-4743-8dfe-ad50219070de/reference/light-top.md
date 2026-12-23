# light-top

기준 162eb785. 충돌하면 light-corrections.md → design.md → 실제 코드 순으로 확인한다. M/=apps/macos/HejoApp/Sources/HejoApp/, W/=plugin/dashboard/webapp/

## 라이트 창 전체 배치
- behavior: 위에서 아래로 TopBarView, LightHeader(138pt 고정, 사방 여백 12), ChatView 또는 연결 카드(좌우와 아래 여백 12) 순서다. lightReady가 참일 때만 대화를 만들고, 아니면 같은 자리에 연결 카드를 보인다. 새 주제 카드나 확인 카드는 위쪽 막대 아래(top 56)부터 덮는다.
- visual: 막대 56 + 헤더 구역 162(12+138+12) + 남은 높이 대화. 창 기본 420x800, 최소 380x600. 창 모서리 12, 검정 8% 1pt 테두리. 바탕은 GridBackground.
- webappNow: missing
- carryOver: adapted
- note: 아이폰 폭(약 375~430pt)은 맥 라이트 창 폭과 비슷해 같은 배치를 쓸 수 있다. 창 테두리와 모서리는 빼고 위쪽 안전 영역만큼 막대를 내린다. 키보드가 열리면 헤더 162pt가 대화를 크게 줄이므로 그때만 헤더를 접는 규칙이 필요하다(맥에는 없는 규칙이라 결정 필요). 웹앱은 지금 한 줄 막대 + 대화 + 승인 + 입력 구조다.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/LightTerminalView.swift:9-50", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/TerminalRootView.swift:15-16", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/TerminalRootView.swift:39-40", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/LightWindowLayout.swift:5-6", "plugin/dashboard/webapp/index.html:31-41", "plugin/dashboard/webapp/css/base.css:46-52"]

## 격자 바탕 (GridBackground)
- behavior: 장식. 창 전체에 32pt 간격의 가로·세로 선을 긋는다. 움직이지 않는다.
- visual: 간격 32pt, 선 1pt, 색 line2(다크 8CAAD2 15%, 라이트 24324A 7%), 바탕 background(다크 0C1522, 라이트 F3EFE6).
- webappNow: missing
- carryOver: same
- note: CSS linear-gradient 두 개로 그대로 된다. 웹앱 라이트 --line2는 10%라서 맥의 7%보다 진하다.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/Components.swift:29-44", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/TerminalPalette.swift:62-63", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/TerminalPalette.swift:80-81", "plugin/dashboard/webapp/css/base.css:4", "plugin/dashboard/webapp/css/base.css:24"]

## 색 토큰 차이 (맥 팔레트와 웹앱)
- behavior: 이 구역의 부품은 모두 TerminalPalette 토큰을 쓴다. 테마는 colorScheme을 따른다.
- visual: 맥 다크: ink DFE6F0, line 8CAAD2 35%, dim 7D8BA0, room 142236 72%, accent F2B01E, ok 4CC38A, card 1F2126, cardInk E4E6EB, cardSubtle 8B8D94, cardBorder FFFFFF 6%. 맥 라이트: ink 24324A, line 24324A 45%, dim 6B7689, room FFFDF8 85%, accent C98A00, ok 1F8A5B, card F7F8FA, cardInk 171717, cardSubtle 8A8A8F, cardBorder 24324A 12%. amberInk 1A1400, error FF7B72(두 테마 공통).
- webappNow: partial
- carryOver: same
- note: 웹앱이 다른 값: dim(다크 8e9bb0, 라이트 5c677a), 라이트 line2 10%, card-dim(다크 9b9da4, 라이트 6b6b71), 라이트 error c5372c. 웹앱 쪽이 대비가 더 높은 값이라 의도한 조정일 수 있다(이유는 미확인). 맥과 똑같이 맞출지, 읽기 쉬운 값을 남길지 결정이 필요하다.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/TerminalPalette.swift:55-95", "plugin/dashboard/webapp/css/base.css:3-9", "plugin/dashboard/webapp/css/base.css:22-31"]

## 공용 버튼 반응 (hejo, hejo.row)
- behavior: 작은 버튼은 올리면 밝아지고 누르면 0.97배로 줄며 어두워진다. 줄·상자 버튼은 크기는 그대로 두고 옅은 바탕이 깔린다. 동작 줄이기면 크기를 바꾸지 않는다.
- visual: 누름 0.10초, 올림 0.12초 easeOut. 기본형: 쉬는 불투명도 0.92, 올림 밝기 +0.06, 누름 -0.06, 배율 0.97. row: 올림 바탕 6%, 누름 12%.
- webappNow: partial
- carryOver: adapted
- note: 휴대폰에는 올림이 없으므로 :active만 옮긴다. 웹앱은 .btn:active 밝기 1.15와 .topics-row:active 바탕만 있다.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/HejoButtonStyle.swift:6-49", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/HejoButtonStyle.swift:74-91", "plugin/dashboard/webapp/css/base.css:65", "plugin/dashboard/webapp/css/topics.css:31"]

## 위쪽 막대 틀
- behavior: 왼쪽부터 창 버튼 3개, 제목, 빈 칸, 헤드 통화, 고정, 전체 모드 버튼. 라이트에서는 경로, 시계, 연결 글, '내 답 필요', '모아 질문'이 나오지 않는다(전체 모드 전용).
- visual: 높이 56, 좌우 여백 24, 항목 간격 16, 바탕 background 88%, 아래 1pt 선 line2.
- webappNow: partial
- carryOver: adapted
- note: 고정과 전체 모드 버튼은 사용자가 뺐다. 남는 것은 (창 버튼), 제목, 헤드 통화다. 웹앱의 지금 막대는 주제 이름 + 연결 상태 + 내 답 필요라서 구성이 다르다. 막대 위에 safe-area-inset-top을 더한다.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/TerminalRootView.swift:231-313", "plugin/dashboard/webapp/js/views/topics.js:18-30", "plugin/dashboard/webapp/css/topics.css:2"]

## 터미널 닫기 (빨간 단추)
- behavior: closeTerminal을 보낸다. 펫 컨트롤러가 창을 펫 쪽으로 접는다. 닫히면 헤드 확인 작업을 취소하고, 설정에 따라 통화도 끊는다.
- visual: 지름 12 원, FF5F57, 원 사이 8. 도움말 '터미널 닫기'.
- webappNow: missing
- carryOver: mac_only
- note: 홈 화면 앱은 스스로 창을 닫을 수 없고 돌아갈 바탕화면 펫도 없다. 사용자가 명시해 뺀 두 버튼에는 들어 있지 않으므로, 동작 없는 장식으로 그릴지 지울지는 확인이 필요하다.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/TerminalRootView.swift:235-240", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Window/TerminalWindowController.swift:193-196", "apps/macos/HejoApp/Sources/HejoApp/Pet/Window/PetController.swift:156", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Model/TerminalModeCoordinator.swift:31-35"]

## 이전 크기로 (노란 단추)
- behavior: 라이트 모드에 저장된 사용자 크기(없으면 420x800)와 최대화 전 자리로 돌아간다. 동작 줄이기가 아니면 움직이며 바뀐다.
- visual: 지름 12 원, FEBC2E. 도움말 '이전 크기로'.
- webappNow: missing
- carryOver: mac_only
- note: 휴대폰 앱에는 바꿀 창 크기가 없다. 장식 여부는 빨간 단추와 함께 정한다.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/TerminalRootView.swift:242-247", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Window/TerminalWindowController.swift:310-327"]

## 창 최대화 (초록 단추)
- behavior: 창을 그 화면의 보이는 영역 전체로 키운다. 이 크기는 사용자 크기로 저장하지 않는다.
- visual: 지름 12 원, 28C840. 도움말 '창 최대화'.
- webappNow: missing
- carryOver: mac_only
- note: 홈 화면 앱은 늘 전체 화면이다.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/TerminalRootView.swift:249-254", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Window/TerminalWindowController.swift:302-308"]

## 위쪽 막대로 창 끌기
- behavior: 막대의 빈 곳을 잡고 창을 옮긴다.
- visual: 보이지 않는 뷰.
- webappNow: missing
- carryOver: mac_only
- note: 휴대폰에는 옮길 창이 없다.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/TerminalRootView.swift:312", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/Components.swift:293-303"]

## HEJO. 터미널 제목
- behavior: 글자만 보인다. 눌러도 동작이 없다. 폭이 모자라도 줄지 않는다.
- visual: 시스템 15 bold. 'HEJO'와 ' 터미널'은 ink, 마침표만 accent. 글자 사이 간격 0.
- webappNow: missing
- carryOver: same
- note: 웹앱 대화 화면에는 제품 이름이 없다. 로그인 화면에만 'HEJO'가 있다.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/TerminalRootView.swift:257-262", "plugin/dashboard/webapp/js/views/login.js:54"]

## 항상 위에 표시, 전체 모드로 전환 (제외)
- behavior: 창 고정을 켜고 끄고, 전체 모드로 바꾼다.
- visual: 각 28x30, 기호 pin/pin.fill과 arrow.up.left.and.arrow.down.right.
- webappNow: missing
- carryOver: mac_only
- note: 사용자가 명시해 뺀 유일한 두 조작부다. 비교를 위해서만 적는다.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/TerminalRootView.swift:267-276", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/TerminalRootView.swift:322-341"]

## 헤드 통화 (시작 단추)
- behavior: 통화가 없거나, 준비할 일이 있거나, 음성 주제 없이 실패했을 때 보인다. 누르면 요금 관문 확인, 오늘의 음성 주제 이어 쓰기 또는 만들기, 최근 글 읽기, 마이크 열기, 통화 연결 순으로 진행한다. 음성대화를 켜는 요청이 가는 동안은 눌리지 않는다. 폭이 모자라면 글자를 빼고 아이콘만 남긴다.
- visual: 높이 30 캡슐, 바탕 room, 테두리 line 1pt. phone 기호 12 semibold ok색, 글자 13 semibold ink, 간격 6, 여백 왼 10 오른 12(글자 없으면 9/9).
- endpoints: ["GET /head/voice", "GET /topics/{topic_id}", "POST /projects/{project_id}/topics", "GET /topics/{topic_id}/messages", "POST /topics/{topic_id}/messages (voice)", "POST /topics/{topic_id}/interrupt", "GET /api/status", "GET /api/audio/voice-live/status?profile= (계약 1.1절)", "POST /api/audio/voice-live/session?profile= (계약 1.1절)"]
- webappNow: missing
- carryOver: unknown
- note: 기능 자체는 서버 코드를 바꾸지 않아도 될 가능성이 크다. 통화 엔진이 이미 자바스크립트(getUserMedia, RTCPeerConnection)라 재사용 후보다. 다만 다음은 미확인이다: 홈 화면 앱에서 마이크와 통화 소리가 되는지, Hermes 응답 헤더가 마이크를 막는지, 웹앱 CSP에서 소리가 나는지, 브라우저가 voice-live 경로를 부를 수 있는지. 화면이 잠기거나 앱을 바꾸면 통화가 끊길 수 있다. Swift에 있는 요금 관문(VoiceSessionGate)과 VoiceCallModel은 JS로 다시 써야 하고, 계약 1.13절에 웹앱 통화 규칙을 더해야 한다. 마지막 음성 주제를 맥은 UserDefaults에 기억하지만 웹앱은 저장이 금지돼, 새로 열 때 오늘의 음성 주제를 찾는 다른 방법이 필요하다.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Voice/Views/VoiceCallButton.swift:12-62", "apps/macos/HejoApp/Sources/HejoApp/Voice/Call/VoiceCallModel.swift:112-124", "apps/macos/HejoApp/Sources/HejoApp/Voice/Call/VoiceCallModel.swift:264-349", "apps/macos/HejoCore/Sources/HejoCore/Network/VoiceClient.swift:107-149", "apps/macos/HejoApp/Sources/HejoApp/Resources/Voice/hermes/voice-live.js:492-515", "docs/api-contract.md:81-82", "docs/api-contract.md:1203-1210", "docs/api-contract.md:288-298", "plugin/dashboard/webapp/index.html:5"]

## 헤드 통화 (통화 중 표시)
- behavior: 통화가 시작되면 같은 자리의 단추가 상태 표시로 바뀐다. 글자는 '연결 중', '통화 중', '음소거됨'이고 음성 주제가 있는 실패는 '통화 끊김' 또는 '통화 안 됨'이다. 누르면 음성 주제를 연다. 폭이 모자라면 글자, 시간 순으로 뺀다.
- visual: 높이 30 캡슐, 바탕 room, 테두리 line(실패면 error). 멈춘 물결 5줄(25x20, 줄 폭 3), 제목 13 semibold, 시간 mono 11.5 medium dim('00:31', 한 시간부터 '1:02:03'). 물결 색: 듣기 ok, 대기 dim, 고급·확인 accent, 말하기 다크 75BAFF 라이트 1B5BD0, 실패 FF7B72.
- endpoints: ["GET /topics/{topic_id}"]
- webappNow: missing
- carryOver: adapted
- note: 표시는 CSS로 그대로 된다. 통화 자체가 되는지에 달렸다. 도움말(마우스 올림)은 접근성 이름으로만 남긴다.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Voice/Views/VoiceCallButton.swift:64-109", "apps/macos/HejoApp/Sources/HejoApp/Voice/Views/VoiceCallText.swift:192-214", "apps/macos/HejoApp/Sources/HejoApp/Voice/Views/VoiceCallText.swift:241-246", "apps/macos/HejoApp/Sources/HejoApp/Voice/Views/VoiceCallParts.swift:6-61", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Markdown/MarkdownTheme.swift:74"]

## 막대 안의 음소거, 통화 끊기
- behavior: 통화 중인데 대화 쪽 통화 줄이 보이지 않을 때(다른 주제를 보거나 관제실이 준비되지 않았을 때)만 통화 표시 오른쪽에 붙는다. 폭이 모자라면 이 두 단추가 먼저 빠진다.
- visual: 각 24 원, 기호 11 semibold. 음소거 mic/mic.slash, 켜지면 바탕 ink. 끊기 phone.down.fill 흰색, 바탕 시스템 빨강. 간격 4, 오른쪽 여백 3.
- webappNow: missing
- carryOver: adapted
- note: 24pt는 손가락에 작아 보이는 크기는 두고 누르는 영역만 44pt로 넓혀야 한다. 휴대폰에서는 막대가 좁아 이 단추가 숨으면 통화를 끊을 길이 사라지므로 숨기지 않는 규칙이 필요하다. 통화 기능에 딸린 항목이다.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Voice/Views/VoiceCallButton.swift:14-20", "apps/macos/HejoApp/Sources/HejoApp/Voice/Views/VoiceCallButton.swift:88-96", "apps/macos/HejoApp/Sources/HejoApp/Voice/Views/VoiceCallParts.swift:81-140", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/TerminalRootView.swift:315-320", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatView.swift:273-278"]

## 헤드 통화 뒤의 안내와 실패 (대화 쪽 통화 줄)
- behavior: 단추를 누른 결과는 대화 입력칸 위의 통화 줄에 나온다. 준비 안내 5가지(헤드 없음, Hermes 업데이트, ChatGPT 로그인, 음성대화를 켤까요, 마이크 거부)와 실패 5가지(요금 보호, 한도, 마이크 안 열림, 끊김, 시작 실패)가 있다. '음성대화 켜기'는 영향 안내를 본 뒤에만 서버 설정을 바꾼다.
- visual: 모서리 14 상자, 바탕 composerBackground, 바깥 여백 좌우 12 아래 8, 제목 13 semibold. 자세한 값은 대화 구역 조사에 속한다.
- endpoints: ["GET /head/voice", "PUT /head/voice"]
- webappNow: missing
- carryOver: adapted
- note: '마이크 설정 열기'는 맥 시스템 설정 주소라 휴대폰에서는 글 안내로 바꾼다. '설정 열기'(헤드 지정)는 전체 모드 설정으로 가므로 웹앱에는 갈 곳이 없다. 통화 가능 여부에 딸린 항목이다.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Voice/Views/VoiceCallText.swift:119-190", "apps/macos/HejoApp/Sources/HejoApp/Voice/Views/VoiceCallBar.swift:13-46", "apps/macos/HejoApp/Sources/HejoApp/Voice/Views/VoiceCallBar.swift:156-167", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatView.swift:246-254", "docs/api-contract.md:1207-1208"]

## 헤더 배치 (관제실 칸 + 오른쪽 세 줄)
- behavior: 왼쪽에 관제실 칸, 오른쪽에 헤드 정보, 두 개수 단추, 주제 선택과 새 주제를 세 줄로 쌓는다. 관제실이 준비되지 않으면 개수와 주제 줄을 누를 수 없고 헤드 정보는 계속 눌린다. 준비 상태가 풀리면 열린 목록을 닫고, 서버가 바뀌면 정보 창, 목록, 검색어를 모두 비운다.
- visual: 전체 높이 138, 가운데 간격 12, 왼쪽 폭 min(216, (폭-12)의 48%), 세로 간격 8, 줄 높이 38 + 48 + 36, 모서리 10, 테두리 1.5 line, 바탕 room.
- webappNow: missing
- carryOver: same
- note: 393pt 아이폰이면 왼쪽 약 171, 오른쪽 약 186이다(계산값). 38과 36 높이는 웹앱의 누름 기준 44px보다 낮다. 보이는 크기를 지키려면 누르는 영역만 넓혀야 한다.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/LightHeader/LightHeader.swift:11-39", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/TerminalColumnLayout.swift:15", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/Components.swift:46-59", "plugin/dashboard/webapp/css/base.css:11"]

## 헤드 정보 단추
- behavior: 헤드 이름과 연결 상태를 보이고 누르면 정보 창을 연다. 이름 자리는 연결 전 '관제실', 확인 중 '헤드 확인 중', 미지정 '헤드 미지정', 실패 '조회 실패', 준비되면 헤드의 표시 이름(없으면 프로필)이다. 연결 글은 '연결 중', '연결됨', '재연결 중', '실시간 끊김', '로그인 필요', '연결 실패'다.
- visual: 높이 38, 좌우 여백 9, 간격 5. 이름 14 bold 한 줄, 점 6, 상태 11 medium. 점 색: 연결됨 ok, 연결 중 dim, 나머지 accent. 모서리 10.
- endpoints: ["GET /head", "GET /projects/{project_id}", "GET /events"]
- webappNow: partial
- carryOver: same
- note: 웹앱 막대에 연결 상태(점 + 글)가 있지만 헤드 이름이 없고 누를 수 없다. 헤드 이름은 이미 읽는 관제실 프로젝트의 구성원에서 얻을 수 있다. 웹앱은 GET /head 응답에서 project_id만 쓰고 profile은 버리므로 미지정을 구별하려면 profile을 상태에 남겨야 한다.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/LightHeader/LightHeader.swift:41-79", "plugin/dashboard/webapp/js/views/topics.js:6-11", "plugin/dashboard/webapp/js/views/topics.js:24-26", "plugin/dashboard/webapp/js/session.js:245-248", "docs/api-contract.md:784-785"]

## 헤드 정보 창 (팝오버)
- behavior: 전체 헤드 이름, 자세한 연결 글, 연결됐으면 '실시간 갱신 · 상태'와 실패 이유를 보인다. 단추는 상황별로 '다시 읽기'(연결됐지만 준비 안 됨), '전체에서 관제실 설정 열기'(연결됨), '다시 연결'과 '전체에서 연결 설정 열기'(연결 안 됨)다. 연결 중에는 단추가 없다. ESC로 닫는다.
- visual: 폭 264, 안쪽 여백 16, 간격 10, 제목 headline, 글자 ink, 바탕 background.
- endpoints: ["GET /head", "GET /projects/{project_id}", "GET /pending", "GET /summary (다시 읽기가 함께 부르는 요약, 경로는 이름으로 추정)"]
- webappNow: missing
- carryOver: adapted
- note: 단추 옆에 뜨는 작은 창이나 아래에서 올라오는 창으로 만들고 바깥을 누르면 닫는다. '전체에서 …' 두 단추는 전체 모드가 없어 그대로 옮길 수 없다. 연결 설정은 로그인 화면이 일부 대신하고, 헤드 지정은 PUT /head가 이미 있지만 웹앱 화면이 없다. 빼고 '맥 앱에서 바꿔 주세요'로 안내할지 결정이 필요하다. 로그아웃 단추를 옮겨 둘 자리로도 알맞다.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/LightHeader/LightHeader.swift:80-99", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/ConnectionStatusText.swift:53-84", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Model/TerminalModeCoordinator.swift:87-93", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Model/TerminalModel.swift:1158-1162", "docs/api-contract.md:621"]

## 진행 중 (개수 단추)
- behavior: 관제실 주제 중 상태가 BOARDING인 수를 보이고 누르면 그 목록을 연다. 주제 목록을 끝까지 읽었고 실시간 연결이 살아 있을 때만 숫자를 보이며, 아니면 '미확인'이다. 거짓 0을 보이지 않으려는 규칙이다.
- visual: 높이 48, 폭 반반(간격 6), 이름 11 medium, 숫자 mono 16 bold ok색. '미확인'은 12 semibold dim. 모서리 10, 테두리 line.
- endpoints: ["GET /projects/{project_id}/topics", "GET /events"]
- webappNow: missing
- carryOver: same
- note: 상태 값은 이미 웹앱이 받는다. 주제가 30개를 넘으면 뒤쪽까지 읽어야 숫자가 나오므로 관제실 주제를 끝까지 읽는 동작을 더하거나 '미확인'을 그대로 받아들여야 한다. 응답의 counts.active는 BOARDING만 센 값이 아니라 대신 쓸 수 없다.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/LightHeader/LightHeader.swift:21-25", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/LightHeader/LightHeader.swift:102-116", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/LightTopicSummary.swift:19-33", "docs/api-contract.md:999", "docs/api-contract.md:403"]

## 확인 필요 (개수 단추)
- behavior: 관제실 주제 중 허락·질문 또는 카드 답을 기다리는 주제 수(같은 주제는 한 번)다. 누르면 목록을 연다. 대기 목록이 잘렸거나, 아직 읽지 않았거나, 대기 주제가 읽은 목록에 없으면 '미확인'이다. 1 이상이면 테두리를 강조한다.
- visual: 진행 중과 같은 크기. 숫자색 accent. 1 이상이면 테두리 accent 1.5.
- endpoints: ["GET /pending", "GET /projects/{project_id}/topics", "GET /events"]
- webappNow: partial
- carryOver: adapted
- note: 웹앱의 '내 답 필요'는 모든 프로젝트를 세고 0이면 숨는다. 맥 라이트는 관제실만 세고 늘 보인다. 다른 프로젝트에서 생겨 관제실로 연결된 대기(origin)는 이 숫자에 들어가지 않는다. 휴대폰에서 다른 프로젝트의 허락을 놓치지 않으려면 어디에 보일지 결정이 필요하다. 웹앱은 응답의 truncated도 버리고 있어 상태에 남겨야 한다.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/LightHeader/LightHeader.swift:23", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/LightHeader/LightHeader.swift:113", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/LightTopicSummary.swift:24-32", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/AttentionNavigator.swift:12-19", "plugin/dashboard/webapp/js/store.js:73-79", "plugin/dashboard/webapp/js/store.js:345-348", "plugin/dashboard/webapp/js/views/topics.js:161-165", "docs/api-contract.md:1057-1060"]

## 진행 중 목록, 확인 필요 목록
- behavior: 개수 단추에서 열리는 작은 창이다. 제목과 주제 줄을 보이고 검색칸은 없다. 줄을 누르면 그 주제를 열고 창을 닫는다. 확인 필요에서 열면 대화가 기다리는 카드 쪽으로 이동한다. 답은 목록에서 하지 않는다. 창이 열린 사이 해결되거나 지워진 줄은 눌러도 무시한다.
- visual: 폭 306, 여백 12, 간격 8, 제목 headline, 목록 높이 min(264, 줄 수 x 44), 바탕 background.
- endpoints: ["GET /topics/{topic_id}/messages"]
- webappNow: partial
- carryOver: adapted
- note: 웹앱은 전체 화면 주제 목록 위쪽에 '내 답 필요' 구역을 두지만 진행 중만 모은 목록은 없다. 단추 아래 작은 창으로 만들고 폭은 화면에서 양옆 12를 뺀 값 이하로 맞춘다. 대기 카드는 웹앱에서 입력칸 위에 따로 놓이므로 카드로 이동하는 동작은 그 배치에 맞춰 바뀐다.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/LightHeader/LightHeader.swift:142-151", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/LightHeader/LightTopicList.swift:15-47", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/LightTopicSummary.swift:54-63", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatView.swift:556", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatView.swift:803-804", "plugin/dashboard/webapp/js/views/topics.js:43-45", "plugin/dashboard/webapp/js/views/topics.js:96-116"]

## 주제 선택 단추
- behavior: 열린 주제의 제목을 보이고(없거나 준비 전이면 '주제 선택') 누르면 주제 목록을 연다.
- visual: 높이 36, 좌우 여백 9, 글자 13 semibold 한 줄, chevron.down 10 bold, 모서리 10, 테두리 line.
- endpoints: ["GET /projects/{project_id}/topics"]
- webappNow: has
- carryOver: adapted
- note: 웹앱에도 같은 일을 하는 단추가 막대에 있다. 자리(헤더 셋째 줄), 크기, 글자(15 → 13)를 맞추면 된다. 웹앱은 편명을 앞에 붙이지만 맥은 제목만 보이고 편명은 마우스 도움말에 둔다.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/LightHeader/LightHeader.swift:118-133", "plugin/dashboard/webapp/js/views/topics.js:19-23", "plugin/dashboard/webapp/js/views/topics.js:145-154", "plugin/dashboard/webapp/css/topics.css:3-7"]

## 주제 선택 목록과 검색
- behavior: 관제실의 보관되지 않은 주제를 편명 내림차순으로 보인다. 열면 검색칸에 바로 초점이 간다. 제목이나 편명의 일부로 읽은 주제 안에서만 찾는다. 줄을 누르거나 Enter로 연다. 검색어는 창을 닫아도 남고 서버가 바뀌면 지워진다.
- visual: 폭 306, 여백 12, 자리글 '주제 제목 또는 편명 검색', 목록 최대 높이 264(여섯 줄).
- endpoints: ["GET /projects/{project_id}/topics"]
- webappNow: has
- carryOver: adapted
- note: 웹앱은 전체 화면 목록에 같은 자리글의 검색칸이 있고 편명·제목으로 찾는다. 맥은 헤더에 붙은 작은 창이다. 휴대폰에서 열자마자 초점을 주면 키보드가 목록을 가리므로 자동 초점은 빼는 편이 낫다. 웹앱은 목록을 닫으면 검색어를 지운다(맥과 다름). 검색칸 글자는 16px 미만이면 사파리가 확대하므로 16px을 유지한다.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/LightHeader/LightTopicList.swift:15-47", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/LightHeader/LightHeader.swift:9", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/LightTopicSummary.swift:35-44", "plugin/dashboard/webapp/js/views/topics.js:35-42", "plugin/dashboard/webapp/js/views/topics.js:188-190", "plugin/dashboard/webapp/js/views/topics.js:230-231", "plugin/dashboard/webapp/css/base.css:42-43"]

## 주제 줄
- behavior: 세 목록이 같은 줄을 쓴다. 제목, '편명 · 상태', 안 읽은 답 점, 열린 주제의 확인 표시를 보인다. 누르면 연다.
- visual: 높이 44, 좌우 여백 6, 간격 7. 안 읽음 점 7 accent(없으면 투명), 제목 13 medium 한 줄, 둘째 줄 mono 11 dim, 확인 표시 ok색. 가리킨 줄 바탕 line2 모서리 7.
- webappNow: partial
- carryOver: adapted
- note: 웹앱 줄은 최소 60 높이에 제목 15, 점은 안 읽음이 아니라 상태 색이고, 열린 주제는 바탕색으로 표시하며, '내 답 필요' 배지가 붙는다. 맥처럼 하려면 점의 뜻을 안 읽음으로 바꾸고 확인 표시를 더한다. 높이 44는 휴대폰 누름 기준에 맞는다.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/LightHeader/LightTopicList.swift:60-81", "plugin/dashboard/webapp/js/views/topics.js:118-143", "plugin/dashboard/webapp/css/topics.css:28-39"]

## 안 읽은 답 표시
- behavior: 앱을 켠 동안 완료 이벤트로 받은 직원 답의 순번과 화면에 보인 순번을 주제별로 비교한다. 더 새 답이 있으면 줄에 점을 찍는다. 조용한 답은 세지 않는다. 기억은 앱 메모리에만 있다.
- visual: 지름 7 원, accent.
- endpoints: ["GET /events"]
- webappNow: missing
- carryOver: same
- note: 웹앱도 모든 주제의 이벤트를 받으므로 서버 변경 없이 만들 수 있다. 맥과 같이 새로 열면 초기화된다. 휴대폰은 앱이 자주 다시 열려 맥보다 표시가 쉽게 사라진다. 기기 사이에 맞추려면 서버에 읽음 기록이 있어야 한다.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/ReplyReadTracker.swift:3-35", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/LightHeader/LightTopicList.swift:61-65", "plugin/dashboard/webapp/js/store.js:107-109", "docs/api-contract.md:288-298"]

## 목록 아래의 상태와 안내
- behavior: 위에서부터 처음 맞는 하나만 보인다. 실패 '주제 목록을 읽지 못했어요.' + '다시 읽기', 읽는 중 '주제 확인 중', 대기 잘림 '대기 목록의 일부만 받았어요. 전체 터미널에서 확인해 주세요.', 덜 읽음 '불러온 주제만 표시해요.' + '이전 주제 보기'/'더 보기', 숫자를 모름 '최신 상태를 확인할 수 없어요.' + '다시 읽기', 비었음 '진행 중인 주제가 없어요.' / '확인이 필요한 주제가 없어요.' / '주제가 없어요.' + '새 주제' / '검색 결과가 없어요.' + '검색어 지우기'.
- visual: 작은 진행 표시, 덜 읽음 안내는 caption. 나머지는 기본 글자.
- endpoints: ["GET /projects/{project_id}/topics", "GET /head", "GET /pending"]
- webappNow: partial
- carryOver: adapted
- note: 웹앱에 있는 것: 읽는 중, 실패 + 다시 읽기, 비었음, 검색 결과 없음 + 검색어 지우기, 더 보기. 없는 것: 대기 잘림, 최신 상태를 모름, 진행 중·확인 필요별 빈 글, 빈 목록의 '새 주제'. '전체 터미널에서' 문구는 '맥 앱에서'로 바꿔야 한다.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/LightHeader/LightTopicList.swift:83-119", "plugin/dashboard/webapp/js/views/topics.js:192-209"]

## 목록 키보드와 마우스 조작
- behavior: 위·아래 화살표로 줄을 옮기고 Return으로 연다. ESC로 닫는다. 마우스를 올리면 그 줄이 강조된다. 검색어를 바꾸면 강조가 첫 줄로 돌아간다.
- visual: 강조 줄 바탕 line2, 모서리 7. 강조가 바뀌면 그 줄이 보이게 스크롤한다.
- webappNow: partial
- carryOver: mac_only
- note: 휴대폰에는 화살표와 마우스 올림이 없다. 바깥을 누르면 닫히는 동작이 ESC를 대신한다. 블루투스 자판을 위해 ESC 정도는 남길 수 있고, 웹앱은 이미 ESC로 목록을 닫는다.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/LightHeader/LightTopicList.swift:44-57", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/LightHeader/LightTopicList.swift:77", "plugin/dashboard/webapp/js/views/topics.js:55"]

## 새 주제 단추 (+)
- behavior: 관제실이 준비됐고 다른 카드가 없을 때 '무엇을 할까요?' 카드를 연다.
- visual: 36x36, plus 14 semibold, 모서리 10, 테두리 line, 바탕 room. 도움말 '새 주제'.
- endpoints: ["POST /projects/{project_id}/topics/start"]
- webappNow: missing
- carryOver: same
- note: 웹앱에는 주제를 만드는 기능이 전혀 없다(api.js에 호출이 없음). 서버 경로는 이미 있다. 누르는 영역은 44로 넓힌다.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/LightHeader/LightHeader.swift:134-138", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/LightTopicSummary.swift:65-68", "plugin/dashboard/webapp/js/api.js:159-184", "docs/api-contract.md:559", "docs/api-contract.md:1007"]

## 새 주제 카드 '무엇을 할까요?'
- behavior: 글, @직원, 첨부로 주제와 첫 글을 한 번에 만든다. 단추는 '취소', '보내기', 결과를 모르면 '다시 보내기'(같은 요청 번호 재사용), '닫기'다. 바깥을 누르면 글과 첨부가 없을 때만 닫힌다. 카드를 닫으면 내용을 버린다. 헤드가 바뀌었으면 카드 위에 경고를 보인다. 파일 끌어 놓기와 붙여넣기도 받는다.
- visual: 뒤 바탕 검정 60%, 막대 아래(56)부터. 카드 최대 폭 460, 안쪽 여백 16, 바깥 여백 12, 모서리 16, 바탕 card. 제목 17 bold, 입력칸 최소 높이 88, 모서리 10, 글자 14, 최대 8줄, 경고 12 error색.
- endpoints: ["POST /projects/{project_id}/topics/start"]
- webappNow: missing
- carryOver: adapted
- note: 글과 보내기는 그대로 된다. 끌어 놓기 대신 파일·사진 고르기를 쓴다. 서버 상한은 첨부 합계 16 MiB다. 결과를 모를 때 같은 client_message_id로 다시 보내는 규칙은 웹앱의 outbox와 같은 방식이다. 입력 글자는 16px로 올려야 확대되지 않는다. 카드 안쪽의 세부 항목(@ 후보, 첨부 줄, 기억 저장 안내)은 입력 구역 조사와 맞춰야 한다.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/LightTerminalView.swift:29-44", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/TopicStartCardView.swift:8-89", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/TopicStartCardView.swift:181-201", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/TopicStartCard.swift:7-49", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Model/TerminalModel.swift:310-324", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Model/TerminalModel.swift:1771-1775", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Model/TerminalModel.swift:1893-1903", "docs/api-contract.md:2354"]

## 연결 카드: 연결하는 중
- behavior: 연결 중이거나 헤드를 확인하는 동안 대화 자리에 보인다. 단추는 없다.
- visual: 대화 자리를 꽉 채운 카드. 바탕 card, 모서리 16, 테두리 cardBorder 1pt, 글자 13 cardInk 가운데, 간격 12, 여백 16. 작은 진행 표시와 '관제실에 연결하는 중…'.
- endpoints: ["GET /api/status", "GET /api/auth/me", "GET /head", "GET /projects/{project_id}"]
- webappNow: partial
- carryOver: same
- note: 웹앱은 시작할 때 화면 전체를 덮는 '연결 확인 중…' 글을 보인다. 맥처럼 막대와 헤더를 남기고 대화 자리에만 카드를 두도록 바꾼다.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/LightTerminalView.swift:52-56", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/LightTerminalView.swift:85-91", "plugin/dashboard/webapp/js/main.js:33", "plugin/dashboard/webapp/css/base.css:54-57"]

## 연결 카드: 서버 연결 안 됨
- behavior: 서버에 연결되지 않았거나 로그인이 필요할 때 '서버 연결을 확인해 주세요.'와 단추 '다시 연결', '전체 모드에서 연결 설정 열기'를 보인다. 라이트 모드 안에는 로그인 칸이 없고 전체 모드 설정으로 보낸다.
- visual: network.slash 기호, 글자 13, 카드는 위와 같다.
- endpoints: ["GET /api/status", "GET /api/auth/providers", "POST /auth/password-login", "GET /api/auth/me"]
- webappNow: partial
- carryOver: adapted
- note: 웹앱은 이유별 전체 화면 안내 4가지와 '다시 연결', 별도 로그인 화면이 있다. 전체 모드가 없으므로 로그인 화면은 웹앱 것을 유지하고, 서버 주소 바꾸기는 웹앱 주소 자체가 서버라서 필요 없다. 카드 모양만 맥에 맞춘다. 연결 중 잠깐 끊긴 것은 맥도 카드로 바꾸지 않고 상태 글만 바꾼다.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/LightTerminalView.swift:57-61", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Model/TerminalModeCoordinator.swift:91-93", "plugin/dashboard/webapp/js/main.js:17-41", "plugin/dashboard/webapp/js/views/login.js:34-55"]

## 연결 카드: 관제실 확인 실패와 헤드 미지정
- behavior: 연결됐지만 관제실이 준비되지 않으면 이유를 보인다. '관제실에서 헤드를 지정해 주세요.', '관제실을 다시 확인해 주세요.', '관제실 정보를 읽지 못했어요.' 중 하나이고 없으면 '관제실을 확인해 주세요.'다. 단추는 '다시 읽기', '관제실 설정 열기'다.
- visual: airplane.departure 기호, 글자 13, 같은 카드.
- endpoints: ["GET /head", "GET /projects/{project_id}", "GET /pending", "PUT /head (지정, 맥은 전체 모드 설정에서)"]
- webappNow: missing
- carryOver: adapted
- note: 웹앱은 헤드를 읽지 못하면 조용히 넘어가고 다른 프로젝트를 보인다. '관제실 설정 열기'는 갈 곳이 없다. 헤드 지정 화면을 만들지, '맥 앱에서 지정해 주세요'로 안내할지 결정이 필요하다.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/LightTerminalView.swift:62-67", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Model/TerminalModel.swift:1111-1162", "plugin/dashboard/webapp/js/session.js:225-248"]

## 연결 카드: 작성 중이던 새 주제
- behavior: 새 주제 카드를 쓰는 중에 관제실 준비가 풀리면 카드를 가리고 '관제실을 다시 확인하면 작성 중이던 화면으로 돌아갑니다.'와 '작성 화면 닫기'를 보인다. 내용이 있으면 '작성 중인 새 주제를 닫을까요?'(설명 '새 주제에 작성한 글과 첨부가 사라집니다.', 단추 '계속 작성', '초안 삭제')로 한 번 더 묻는다. 보내는 중에는 닫을 수 없다.
- visual: 같은 카드 안의 글과 단추, 시스템 알림 창.
- webappNow: missing
- carryOver: adapted
- note: 새 주제 카드를 만들 때 함께 만든다. 시스템 알림 창 대신 화면 안 확인 카드를 쓰면 모양을 맞추기 쉽다.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/LightTerminalView.swift:66-82"]

## 관제실 칸 그림
- behavior: 헤드(고양이)가 일하는 장면을 움직여 보인다. 상태에 따라 작업, 답 기다리기 그림을 쓰고, 쉴 때와 허락 대기에는 휴대폰 보기를 바탕으로 스크롤, 날파리 사냥, 졸기, 휴대폰 놓치기를 무작위로 섞는다. 준비되지 않았으면 흐리고 색이 빠진다.
- visual: 높이 138, 모서리 12, 테두리 1.5. 원본 432x309, 높이에 맞춰 채우고 아래 정렬, 양옆을 자른다. 초당 20번, 동작 줄이기면 1초마다 첫 컷만. 준비 전: 채도 0.2, 불투명도 0.45, 흐림 1.5.
- webappNow: missing
- carryOver: adapted
- note: 그림은 앱 안의 HEIC 413장(약 14.5MB)과 앞 층 PNG 213장(약 1.2MB)이다. 웹앱 시험이 허용하는 확장자는 html, js, css, json, png, svg뿐이라 HEIC를 그대로 둘 수 없다. PNG로 바꾸고, 표시 크기에 맞춰 줄이고, 장면 수를 줄이거나 한 장에 모으고, 필요할 때만 받는 방식이 필요하다. 날파리 사냥이 HEIC의 절반가량(약 7.5MB)이다. 서버 변경은 필요 없지만 정적 파일은 로그인 없이 읽힌다. 화면이 숨겨지면 멈춰 배터리를 아껴야 한다.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ControlRoom/ControlRoomBox.swift:11-18", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ControlRoom/ControlRoomBox.swift:146-185", "apps/macos/HejoApp/Sources/HejoApp/Pet/Office/OfficeMotion.swift:6-55", "apps/macos/HejoApp/Sources/HejoApp/Pet/Office/OfficeMotion.swift:234-325", "apps/macos/HejoApp/Sources/HejoApp/Pet/Office/OfficeAtlas.swift:1-11", "plugin/tests/test_webapp_static.py:84-86", "docs/ARCHITECTURE.md:147"]

## 관제실 상태 표시 (TWR 칩)
- behavior: 칸 왼쪽 위에 'TWR'과 상태 글을 보인다. 순서대로 허락·질문·인증 대기 '허락 대기', 열린 주제의 답을 기다림 '답 기다리는 중', 직원 작업 중 '작업 중', 그 밖 '쉬는 중', 졸기 그림이면 '조는 중'이다. 연결되지 않으면 쉬기다.
- visual: 바깥 여백 6. TWR mono 9 bold 1A1400, 바탕 F2B01E 모서리 4. 상태 글 10.5 semibold 흰색. 칩 바탕 다크 0C1522 72%, 라이트 24324A 78%, 모서리 6.
- endpoints: ["GET /pending", "GET /projects", "GET /events", "GET /topics/{topic_id}/secure-inputs"]
- webappNow: missing
- carryOver: adapted
- note: 이 신호는 관제실만이 아니라 모든 프로젝트의 대기와 작업 상태를 본다. 그래서 '확인 필요 0'인데 '허락 대기'가 보일 수 있다. 관제실 자체는 GET /projects 목록에 없어 관제실의 작업은 열린 주제의 답 대기로만 드러난다. 웹앱은 보안 입력 목록을 읽지 않으므로 그 신호만 빠진다. 나머지 자료는 이미 웹앱 상태에 있다.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ControlRoom/ControlRoomBox.swift:104-126", "apps/macos/HejoApp/Sources/HejoApp/Pet/Office/OfficeMotion.swift:63-72", "apps/macos/HejoApp/Sources/HejoApp/Pet/Office/OfficeMotion.swift:108-119", "apps/macos/HejoApp/Sources/HejoApp/Pet/Logic/PetSignals.swift:129-137", "apps/macos/HejoApp/Sources/HejoApp/Pet/Logic/PetStateSource.swift:54-94", "docs/api-contract.md:982"]

## 관제실 칸 테두리 강조
- behavior: 관제실이 선택돼 있거나 허락 대기면 테두리가 강조색이다. 라이트에서는 준비되면 늘 관제실이 선택되므로 사실상 항상 강조색이다. 허락 대기면 바깥에 옅은 띠를 하나 더 두른다.
- visual: 테두리 accent 1.5, 띠 accent 18% 두께 3, 바깥 모서리 15.
- webappNow: missing
- carryOver: same
- note: CSS 테두리와 box-shadow로 그대로 된다.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ControlRoom/ControlRoomBox.swift:57-68"]

## '헤드를 지정하세요' 글
- behavior: 헤드가 지정되지 않은 것이 확인되면 그림 가운데에 보인다.
- visual: 12 semibold 흰색, 여백 10/5, 칩과 같은 바탕, 모서리 8.
- endpoints: ["GET /head"]
- webappNow: missing
- carryOver: same
- note: GET /head의 profile이 빈 글자인지로 판단한다. 웹앱은 지금 이 값을 상태에 남기지 않는다.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ControlRoom/ControlRoomBox.swift:45-54", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Model/TerminalModel.swift:1124-1129", "docs/api-contract.md:785"]

## 관제실 칸 누르기와 끌기
- behavior: 누르면 창을 펫으로 접고, 4pt 넘게 끌면 창을 옮긴다. 도움말은 '누르면 펫으로 접고, 끌면 창을 옮겨요'다.
- visual: 누를 때 줄·상자 버튼 반응(바탕 12%).
- webappNow: missing
- carryOver: mac_only
- note: 휴대폰에는 접을 펫도 옮길 창도 없다. 칸을 장식으로 둘지, 누르면 다른 일(예: 헤드 정보 창 열기)을 하게 할지 결정이 필요하다.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ControlRoom/ControlRoomBox.swift:69-73", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ControlRoom/ControlRoomBox.swift:128-141", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ControlRoom/LightRoomPointer.swift:4-43"]

## 관제실 칸 오른쪽 클릭 메뉴
- behavior: 라이트 모드에서는 항목이 둘뿐이다. '펫으로 접기'와 '전체에서 관제실 설정 열기'. 전체 모드의 네 항목(관제실 대화, 관제 기록부, 관제실 설정…, 칸 화면 설정…)은 라이트에서 나오지 않는다.
- visual: 시스템 문맥 메뉴.
- webappNow: missing
- carryOver: mac_only
- note: 두 항목 모두 휴대폰에 대상이 없다(펫과 전체 모드 설정). 길게 누르기 메뉴를 따로 만들 필요가 없다.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ControlRoom/ControlRoomBox.swift:74-84", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/ControlRoomPreferences.swift:20-32"]

## 마우스를 따라보는 고양이
- behavior: 쉬거나 허락을 기다릴 때 마우스가 칸 근처에서 움직이면 고양이가 그쪽을 본다(32방향).
- visual: 칸을 사방 24 넓힌 뒤 1.5배 한 범위, 가운데 16 안은 무시, 등 돌린 컷 8~13은 옆 컷으로 바꾼다.
- webappNow: missing
- carryOver: mac_only
- note: 휴대폰에는 계속 따라볼 포인터가 없다. 화면을 누른 자리를 잠깐 보게 바꿀 수는 있지만 맥에 없는 새 동작이다.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Pet/Office/OfficeMotion.swift:149-232", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ControlRoom/ControlRoomBox.swift:199-202"]

## 관제실 창밖의 낮과 밤
- behavior: 한국 시각(UTC+9)에 맞춰 하늘색, 해, 달, 별, 방 어둡기, 조명, 커피 양이 바뀐다. 20시부터 3시까지는 라면과 김이 보인다. 구름이 흐르고 가끔 비행기나 비행접시가 12초 동안 지나간다.
- visual: 432x309 좌표계에 그리는 겹그림 PNG 31장(합계 약 140KB). 평소 초당 4번, 라면 시간 10번, 비행 중 20번, 동작 줄이기 1번.
- webappNow: missing
- carryOver: adapted
- note: canvas로 옮길 수 있고 그림이 PNG라 웹앱에 바로 둘 수 있다. 맥은 서버 시계로 보정한 시각을 쓴다. 웹앱은 휴대폰 시각에서 UTC+9를 계산하면 된다. 그림 본체보다 우선순위는 낮다.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Pet/Office/OfficeDaylight.swift:4-73", "apps/macos/HejoApp/Sources/HejoApp/Pet/Office/OfficeDaylight.swift:103-165", "apps/macos/HejoApp/Sources/HejoApp/Pet/Office/OfficeDaylight.swift:200-320"]

## 동작 줄이기
- behavior: 앱 설정의 값과 시스템 값을 합쳐 창 전체에 전한다. 이 구역에서는 관제실 그림, 창밖 움직임, 통화 물결, 버튼 크기 변화가 멈춘다.
- visual: 해당 없음.
- webappNow: partial
- carryOver: adapted
- note: 웹앱은 CSS의 prefers-reduced-motion만 처리한다. canvas나 타이머로 그리는 관제실 그림은 자바스크립트에서 따로 확인해야 한다. 앱 안의 별도 설정은 웹앱에 없고 저장도 금지라 시스템 값만 따른다.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/MotionEnvironment.swift:16-33", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/HejoButtonStyle.swift:24-28", "plugin/dashboard/webapp/css/base.css:95-97"]

## 보이는 범위: 관제실(헤드 프로젝트) 하나
- behavior: 라이트 모드는 GET /head가 알려 준 관제실만 보인다. 헤드가 지정됐고, 프로젝트 종류가 head이고, 담당과 구성원이 그 헤드와 맞을 때만 연다. 필터는 전체, 보관된 주제는 뺀다. 프로젝트를 고르는 조작부가 없다. 통화 표시로 다른 프로젝트의 주제를 열면 전체 모드로 바뀐다.
- visual: 프로젝트 이름이나 칩이 어디에도 없다.
- endpoints: ["GET /head", "GET /projects/{project_id}", "GET /projects/{project_id}/topics"]
- webappNow: partial
- carryOver: adapted
- note: 웹앱은 관제실을 맨 앞에 두고 모든 일반 프로젝트를 칩으로 바꿔 볼 수 있다. 맥 라이트와 똑같이 하면 휴대폰에서 일반 프로젝트의 주제와 그 허락 요청을 볼 길이 사라진다. 지금 되는 기능을 없애는 변화이므로 사용자 결정이 필요하다. 절충안은 기본 화면을 관제실만으로 하고 다른 프로젝트는 별도 진입점에 두는 것이다. 서버 변경은 필요 없다.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Model/TerminalModel.swift:1111-1156", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Model/TerminalModeCoordinator.swift:6-10", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/LightTopicSummary.swift:19-22", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Model/TerminalModel.swift:1279-1295", "plugin/dashboard/webapp/js/store.js:364-371", "plugin/dashboard/webapp/js/session.js:382-385"]

## 처음 열릴 때의 주제
- behavior: 맥 라이트는 같은 연결에서 마지막으로 보던 관제실 주제를 열고, 없으면 목록 첫 주제(편명이 가장 큰 것)를 저절로 연다. 자동으로 연 것은 읽음으로 치지 않는다.
- visual: 해당 없음.
- endpoints: ["GET /projects/{project_id}/topics", "GET /topics/{topic_id}/messages"]
- webappNow: missing
- carryOver: adapted
- note: 웹앱은 처음에 주제 목록을 전체 화면으로 띄우고 고르게 한다. 맥처럼 하려면 첫 주제를 자동으로 연다. 웹앱은 저장이 금지돼 다시 열면 마지막 주제를 알 수 없으므로 늘 첫 주제가 된다.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Model/TerminalModel.swift:938-945", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Model/TerminalModel.swift:1142-1149", "plugin/dashboard/webapp/js/session.js:238-243", "docs/api-contract.md:288-298"]

## 웹앱에만 있는 것: 프로젝트 칩
- behavior: 주제 목록 위에서 프로젝트를 바꾼다. 관제실은 '헤드'로 보이고 답이 필요한 프로젝트에는 점이 붙는다. 맥 라이트에는 없다.
- visual: 높이 44, 모서리 22, 글자 14 semibold, 고른 칩은 바탕 ink 글자 bg.
- endpoints: ["GET /projects", "GET /projects/{project_id}", "GET /projects/{project_id}/topics"]
- webappNow: has
- carryOver: unknown
- note: 맥 라이트의 디자인을 그대로 따르면 빠질 요소다. 남길지, 옮길지, 없앨지 사용자 확인이 필요하다.
- evidence: ["plugin/dashboard/webapp/js/views/topics.js:34", "plugin/dashboard/webapp/js/views/topics.js:79-94", "plugin/dashboard/webapp/js/views/topics.js:287-289", "plugin/dashboard/webapp/css/topics.css:12-17"]

## 웹앱에만 있는 것: 전체 프로젝트의 '내 답 필요'
- behavior: 막대의 개수와 목록 맨 위 구역이 모든 프로젝트의 허락·질문을 모아 보인다. 다른 주제에 대기가 있으면 노랗게 바뀐다. 카드 대기는 맥 앱에서 답하라고 안내한다.
- visual: 이름 11, 숫자 mono 16 bold, 모서리 10. 다른 주제에 있으면 바탕 accent.
- endpoints: ["GET /pending", "POST /pending/{pending_id}/respond"]
- webappNow: has
- carryOver: adapted
- note: 맥에서는 전체 모드 막대의 '내 답 필요'와 바탕화면 펫 말풍선이 다른 프로젝트의 대기를 알린다. 라이트 창 자체에는 관제실 칸의 '허락 대기' 글만 남는다. 휴대폰에는 펫이 없으므로 이 기능을 없애면 대기를 놓칠 수 있다. '확인 필요' 단추에 합치는 방법을 결정해야 한다.
- evidence: ["plugin/dashboard/webapp/js/views/topics.js:27-29", "plugin/dashboard/webapp/js/views/topics.js:176-186", "plugin/dashboard/webapp/css/base.css:73-77", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/TerminalRootView.swift:380-394", "apps/macos/HejoApp/Sources/HejoApp/Pet/Logic/PetSignals.swift:102-106"]

## 웹앱에만 있는 것: 사용자 이름과 로그아웃
- behavior: 주제 목록 맨 아래에 로그인한 사용자와 '로그아웃'이 있다. 맥 라이트 창에는 없다.
- visual: 아래 막대, 위 1px 선, 글자 13 dim, 44 높이 단추.
- endpoints: ["POST /auth/logout", "GET /api/auth/me"]
- webappNow: has
- carryOver: adapted
- note: 휴대폰에는 로그아웃할 다른 길이 없어 없앨 수 없다. 전체 화면 목록이 작은 창으로 바뀌면 자리를 옮겨야 한다. 헤드 정보 창 맨 아래가 자연스럽다.
- evidence: ["plugin/dashboard/webapp/js/views/topics.js:52", "plugin/dashboard/webapp/js/views/topics.js:61-62", "plugin/dashboard/webapp/js/session.js:153-164", "plugin/dashboard/webapp/css/topics.css:45-50"]

