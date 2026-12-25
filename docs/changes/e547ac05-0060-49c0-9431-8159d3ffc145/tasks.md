# 작업 및 검사 연결표 v2

[수락 기준](spec.md) · [책임과 변경 경계](design.md) · 모든 행은 검토와 구현 착수 전이다. 각 행은 AC4를 공통 적용하며 검사 위치는 앱·코어의 Tests 또는 plugin/tests 기준이다. 파일 배정 원본은 호스트 plan의 branches다.

|갈래|검토 범위|정상·오류·경계 대조|검사 후보|추가 기준|
|---|---|---|---|---|
|CHAT|질문 선택, ChatView와 Terminal/Logic|쉼표 선택지와 단일·복수 선택, 직접 답장, 주제 전환 전후 표시와 전송 수|Terminal/ControlInventoryMessageTests.swift|AC1|
|MODEL|대화 모델과 화면 상태|주제 전환, 전송·취소 후 이전 응답 반영 여부|Terminal의 대기·탐색·전송 시험|AC4|
|VIEW|대화 부가 화면과 헤더|빈 화면, 긴 문구, 프로젝트 전환 시 표시|Header 및 Terminal 레이아웃 시험|AC4|
|PANEL|앱 브라우저·보안 입력·기억 대화 화면|미리보기 닫기와 취소 후 화면, 빈 기억|Browser*, Secure*, RecallChat|AC4|
|CORE|통신·이벤트·페이지 처리|SSE 분할·재시도, 페이지 경계와 오류 매핑|SSEParserTests.swift 및 페이지·전송 시험|AC2|
|BODY|공통·아티팩트·예약 요청 해석|필수·선택 본문, 잘못된 JSON, 예약 허용 필드, 아티팩트 요청|test_request_body.py 신규|AC3|
|WEB|웹 통신·저장 상태와 대시보드|세션 변경, 발송 재시도, 대기열과 서비스 워커|webapp의 api·outbox·session 및 test_webapp_js.py|AC4|
|WEBUI|웹 화면·스타일·오피스|카드 선택, 로그인 전후와 긴 글, 정적 자산|webapp의 card·chat·office와 브라우저 시험|AC4|
|ART|아티팩트·마크다운|표·코드 블록, 빈 값과 경계, 미리보기와 내보내기 일치|Artifacts 및 Markdown|AC4|
|PET|펫·창·비행 표시|상태 표시와 창 복원, 입력 해제 후 상태, 대기·완료 전환|Pet, Belt, Runway, Window, WaitingFlight|AC4|
|APP|앱 시작·설정·갱신|기본값, 취소·실패 후 표시, 메뉴와 설정 연결|App, Settings, Update|AC4|
|SCHED|예약 화면과 일정 규칙|날짜 경계와 빈 일정, 실패 후 편집 상태, 예약 API와 일치|Schedule 및 schedules|AC4|
|SKILL|스킬 탐색·번역·목록|빈 검색, 언어별 대체 표시, 항목 식별과 결과 순서|Skills 및 test_skill_*|AC4|
|VOICE|앱·웹 음성 통화와 티켓|통화 종료·취소 표시, 음성 자원 및 웹 동기화 확인|Voice, VoiceTicket, test_webapp_voice_sync.py|AC4|
|RECALL|기억 자료·메일·백업 표시|빈 자료와 읽기 실패, 원본과 화면 집계 일치|Recall 계열|AC4|
|STAPP|앱 스튜디오|작업 상태, 취소 후 선택과 결과|Studio|AC4|
|STUDIO|플러그인 스튜디오와 개발실|작업 상태, 실패·취소와 오래된 결과 표시, 앱과 플러그인 대응|Studio 및 studio|AC4|
|DEVICE|기기·금고·예약 연동|장치 미연결, 만료와 취소 표시, 실행 및 보관 경계 검토|Device, device_scheduling 및 금고 시험|AC4|
|SECURE|헤드 브라우저·보안 입력·검색|인증 대기, 취소와 오래된 화면 처리|test_secure_*, test_browser_*, test_auth_watch*, test_search_*|AC4|
|MEM|헤드 기억 자료와 Claude 읽기|빈 자료와 읽기 실패, 원본 책임|head의 test_recall* 및 test_claude*|AC4|
|OPS|고객 채널·관리·채용·안내|없는 직원, 등록과 표시, 공개 표면 경계|고객·채용·관리 시험|AC4|
|HEAD|헤드 관리와 위임 보고|관리 범위 밖 항목, 중복 보고, 기억과 원본의 책임 경계|head 및 head_settings|AC4|
|TURN|대화 실행·이벤트·페이지|전송 순서, 재시도·종료 후 표시, 커서와 페이지 경계|test_ac9_pages.py, test_events.py 및 대화 시험|AC4|
|FIN|가계부 일관성|비어 있는 명세, 금액·날짜 표시와 요약 대조, 계산·저장 경계 검토|test_finance_*|AC4|
|TOOLS|검사 도구와 패키징|잘못된 옵션과 종료 코드, 누락된 시험 및 문서와 실제 호출 비교|스크립트 구문·기존 자체 시험·격리 픽스처|AC4|

공유 호출과 자료 형식은 [설계](design.md)를 유지한다. CHAT이 카드 로직·화면·기존 시험을 함께 바꾼다. Terminal 시험 폴더는 CHAT이 편집하고 MODEL·VIEW·PANEL·FIN의 관련 시험 요청을 모은다. head 시험 폴더는 HEAD가 편집하고 MEM·SECURE·VOICE가 관련 결과를 전달한다. 같은 시험 파일은 한 명만 고친다. 동기화되는 음성 사본과 외부 자산은 원본과 대조하고 개별 편집하지 않는다. 수락 시험은 명세 상태다. AC1·2 일부를 기준 코드에서 재현했고 제품 회귀 시험은 미실행이다.

## AC3 웹 시험 서버 검증

BODY가 plugin/tests/test_request_body.py에 브라우저 환경 변수나 브라우저 시험 모듈에 의존하지 않는 pytest를 넣는다. webapp_server.FakeSecure에 가짜 wait 카드를 각각 만들고 answer의 ASGI 응답 전체와 부작용을 확인한다.

- POST /secure-inputs/{id}에 {"action":"done"}을 주면 200, done이며 제출 한 건이 남는다. 빈 본문과 잘못된 JSON은 400 invalid_request, 제출 0건이며 같은 카드로 정상 제출할 수 있다.
- POST /secure-inputs/{id}/cancel에 빈 본문 또는 {}를 주면 각각 200, cancelled이며 한 번만 취소된다. 항목이 있거나 JSON이 잘못되면 400 invalid_request, 취소 0건이며 카드가 유지된다. 양쪽 모두 Cache-Control의 no-store를 검사한다.
- 시험을 직접 지정해 수집 수와 통과 수를 확인한다. HEJO_TEST_BROWSER 미설정 상태에서도 실행돼야 한다. test_webapp_browser, test_webapp_light, test_webapp_smooth와 WebKit 검사의 실행·실패·생략 및 사유를 별도 기록한다. 대역 결과와 브라우저 결과를 구분한다.

## AC4 파일 대조

- 검토 모집단은 기준 커밋에서 git ls-tree -r --name-only로 얻은 apps, plugin, scripts, tests의 2,774개 경로다. 그림 705개와 문서·고지 14개는 내용 리뷰에서 제외하고 자산 연결과 지침은 대조한다. 코드·시험·설정·픽스처 등 2,055개에 확장자 없는 실행 파일 3개가 포함된다. 확정 시안과 과거 작업 문서는 제품 코드에 포함하지 않는다.
- 통합자는 branches.files의 디렉터리를 파일 단위로 펼쳐 담당을 하나씩 매긴다. sharedFiles와 그 외 경로는 통합 담당이 검토한다. 기존 수락 시험은 읽기 전용이다. 미배정 파일 수정이 필요하면 먼저 배정을 조정한다. 새 파일은 별도로 추가하고 삭제와 이동은 기준 경로도 기록한다.
- 각 갈래는 담당 경로별로 직접 검토, 부분 검토, 미검토를 구분해 보고한다. 직접 검토는 파일 목록과 함께 확인한 함수·호출자·시험이나 설정 소비 경로, 판단을 남긴다. 같은 흐름의 파일은 근거를 묶어도 경로는 빠뜨리지 않는다. 검색만 했거나 시험만 통과한 파일은 직접 검토로 세지 않는다. 부분·미검토는 사유와 남은 범위를 적는다. 발견 없음에도 같은 기준을 적용한다.
- 통합자는 작업 문서의 coverage.tsv에 경로, 담당, 상태, 근거 또는 사유를 모으고 기준과 최종 변경 목록 양쪽에서 차집합·중복·합계를 검사한다. 표본으로 호출 관계와 근거를 재확인한다. 누락이나 미검토가 있으면 해당 갈래나 통합 담당이 이어서 검토한다. 범위가 변했거나 확인이 불가능하면 남은 경로와 이유를 보고하고 부분 검토로 기록한다. 보고 수치만으로 전체 검토를 통과시키지 않는다.

## 통합 점검

- 일시적인 HOME과 HERMES_HOME은 시험 도구나 TemporaryDirectory로 종료 시 정리한다. 실제 Hermes, 키체인, 트랙패드, 운영 서비스는 사용하지 않는다.
- 전체 시험 전 구현 규칙 5.7을 확인한다. 플러그인은 시험 호스트를 사용하는 bash scripts/test-plugin.sh로 실행 위치까지 기록한다. test_webapp_js.py의 Node 결과와 생략 여부를 확인한다. 코어는 시험 호스트 run으로 swift test --disable-sandbox --package-path apps/macos/HejoCore를 실행한다.
- 앱은 bash scripts/test-app.sh --filter 로 변경된 시험군을 로컬에서 확인한다. 전체 앱 시험은 기준 AGENTS.md의 릴리스 후 단독 실행 순서를 따른다. 검사 도구는 임시 픽스처에서만 동작을 확인한다.
- python3 -I scripts/check-examples.py, bash scripts/check-private.sh --self-test, bash scripts/check-private.sh, git diff --check를 확인한다. 커밋 후 공개 푸시 승인 전 bash scripts/check-private.sh --history를 실행한다. 비공개 값이나 원시 시험 로그를 커밋하지 않는다.
