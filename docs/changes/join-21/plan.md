# 다음 판 병합 순서와 확인할 동작

## 로컬 합본

서버 9fce5e5f 위에 웹 ecddf48f → 맥 3ce4ef20 → 폰 972ac8c1 순으로 합친다. 폰은 웹의 직계 후속이다. 변경 기록은 세 갈래와 서버의 항목을 모두 남긴다. 계약 6절과 예시는 서버 기준 그대로다. 맥에서 플러그인 파일 537개 중 HTTP 512개를 다룬다. 이 중 기본 재생 표는 480개다. 새 예시는 구형 맥 공개 메서드를 바꾸지 않고 본문으로 재생한다. mac-prefix가 들어올 때 타입 인자로 바꾸고 같은 예시를 두 번 등록하지 않는다.

## 후속 병합 권장 순서

2026-12-31 작업 중 읽은 스냅샷이다. 각 폴더에서 아래 기준과 작업 파일 사이의 git diff 및 미추적 소스를 대조했다. 새 커밋이 나오면 기준과 최종 차이를 다시 본다. 임시 부모를 그대로 올리면 검증 전 코드가 섞인다.

1. **n-reply-flow** (8cc94aa6 기준). 웹과 서버를 먼저 맞춘다. 아래 폰 전송 회귀와 부분 답의 순서, 재접속·재시도를 함께 시험한다.
2. **n-mac-prefix** (3ce4ef20) → **n-reply-mac** (임시 c579a9da 이후 차이만) → **n-last-topic** (90250248). 확정 말머리 위에 답 표시를 얹고 맨 끝에 프로젝트 이동과 복원을 시험한다. 임시 말머리와 확정본의 차이를 먼저 대조한다.
3. **n-dev-blank** → **n-dev-log** (각각 90250248). 개발실을 열고 다시 읽는 동작을 먼저 고정하고 일지를 붙인다.
4. **n-lead-branches** (90250248) → **n-subtasks-server** (임시 60a31c5c 이후 차이만) → **n-subtasks-mac** (90250248). 최종 팀장 읽기 경로를 기준으로 서버의 선택 필드를 만든 뒤 맥 표시를 맞춘다. 구버전 응답과 재접속을 함께 확인한다.

## 같은 코드에서 보존할 동작

- **웹** — n-send-down과 reply-flow가 모두 `plugin/dashboard/webapp/js/views/composer.js`의 `mountComposer.submit`을 바꾼다. 조합 글자를 확정하고 전송 가능 여부를 다시 확인한 뒤 일반 대화의 queue만 steer로 바꾼다. 고객 대화의 길게 누르기와 render의 접근성 설명을 남긴다. 터치 성공 때만 패널로 초점을 옮기고 실패·키보드·마우스 입력의 초점과 두 번 눌러 정지되지 않는 동작을 지킨다. 새 주제와 명령 메뉴도 확인한다. views/newtopic.js의 submit과 js/newtopic.js의 createStarts는 서로 다른 곳이다.
- **웹 세션** — session.js에서 reply-flow의 retryDelivery는 reply_part를 실패한 원본으로 고르면 안 된다. last-topic의 forget·readHead·selectTopic은 사용자 전환과 시크릿 제외, 폰 뒤로 가기를 보존한다. push.js의 noticeOf도 부분 답을 다시 알리지 않게 한다. test_webapp_composer_switch.py와 test_webapp_light.py는 각 갈래의 시험을 합친다.
- **맥** — Terminal/Model/TerminalModel.swift는 세 갈래가 같이 고치지만 현재 주요 함수는 다르다. mac-prefix의 overlay.didSet·parkTopicStart가 설정만 고른 초안도 남기고 chooseStartSetting → sendTopicStart → runTopicStart가 수신자별 설정과 재시도 번호를 유지해야 한다. last-topic의 beginSession·dropWork·selectFirstVisibleTopicIfNeeded·selectProject·selectTopic에서 사용자나 DB가 바뀌면 복원 후보를 비우고 임시로 연 주제가 저장값을 덮지 않게 한다. reply-mac의 sendDraft·deliver·handle은 일반 대화 끼워 넣기와 부분 답을 처리한다. ComposerView.swift에서 말머리와 deliveryLines의 실패 표시를 함께 남긴다. ComposerTextView·SharedComposer의 빈 칸 Tab, 한글 조합, 보내기 직후 정지를 함께 시험한다.
- **개발실** — plugin/hejo_app/studio/development/jobs.py를 세 폴더에서 대조했다. dev-blank는 JobService의 readiness·_with_reason·_list·_status_tab·_status_develop·_status_lead에서 목록 표시와 실행 판정을 나누고 _display_catalog·_refresh_catalog를 둔다. lead-branches는 같은 파일의 _LEAD_SCHEMA와 lead_branch를 추가한다. 같은 함수의 직접 충돌은 아직 없다. subtasks-server의 부모에 이미 팀장 중간본이 있어 실제 후속 차이와 구분해야 한다. 모델 조회가 느려도 대화가 열리고, 실행 직전에는 준비 여부를 다시 확인하며, 팀장의 갈래 읽기는 허용된 범위만 읽어야 한다.
- **개발 일지** — dev-blank의 StudioWorkspace·StudioWorkspaceModel과 dev-log의 새 StudioFlightLog·StudioFlightEntry는 같은 화면에 붙는다. 현재 직접 겹치는 파일은 없다. 읽기 실패 때 이전 대화와 재시도 버튼을 남기고 DevLink.reportedStage가 없는 옛 응답을 일지에서 실제 접수로 오인하지 않도록 한다.
- **서버** — reply-flow의 service.py에서 _insert_user_message와 retry_delivery를 합칠 때 start_topic의 첫 설정 적용과 중복 방지를 유지한다. head/tool.py에서 _direct_turn과 팀장의 handle·_dev_branch·_dev_list는 별개다. test_tool_dev.py와 test_upgrade_from_0818.py의 두 갈래 추가분(부분 답 열과 갈래 표)을 모두 살린다. subtasks-server는 조사 중 views.py에서 api.py의 _topic_response와 events.py의 구독별 처리로 이동했다. api.py의 start_topic 바로 뒤 get_topic을 합칠 때 기존 await와 201을 유지한다. 비소유자와 과거 이벤트에 하위 작업이 노출되지 않는지 확인한다.
- **맥 공용 모델** — HejoCore/Models/Resources.swift에서 subtasks-mac은 Topic, reply-mac은 Message를 바꾼다. CodingKeys와 encode 이름이 같아도 다른 타입이다. 두 선택 필드가 없는 옛 응답, 부분 답의 중복 완료 방지, 하위 작업이 끝난 뒤 접힘과 읽지 않은 표시를 확인한다.

CHANGELOG.md와 docs/ARCHITECTURE.md의 각 항목을 보존한다. docs/api-contract.md 변경은 별도 승인된 최종본끼리 절별로 대조한다. 병합 뒤에는 첫 글의 수신자 필터·첫 실행 전 적용, 설정 없는 옛 요청, 0.8.19 DB 재열기, 터치 전송 직후 두 번째 탭, 맥 입력기 조합을 다시 확인한다.

## 마지막 관제실 주제 병합

278468fc 위에 공통 토대 90250248에서 나온 next/last-topic의 계약 173d4327과 구현 346c2a98을 합쳤다. 앞의 권장 순서에서 마지막 주제 복원을 먼저 진행했다. 답 표시와 맥 하위 작업은 이번 병합에 포함하지 않았다.

- **session.js**에서 화면이 숨겨질 때 읽지 않은 목록의 복귀 표시를 해제하는 처리와 일반 주제를 확인해 해시를 저장하는 함수를 모두 남겼다. 복귀 시 목록을 한 번 갱신하고 저장을 재시도한다. 부분 답을 재시도 원본에서 제외하는 처리도 유지했다.
- **session.test.mjs**의 창 대역에 기존 document와 clipboard, 복원 시험의 locks와 localStorage를 함께 넣었다. **test_webapp_light.py**에서는 진행 중 전송·두 번 누르기와 폰 복원·뒤로 가기·로그아웃 시험을 모두 유지했다.
- **TerminalModel.swift**에서 말머리 선택과 새 주제 초안 보관을 유지했다. 사용자나 DB가 바뀌면 이전 선택을 비우고, 일반 주제임을 확인한 뒤 복원한다. 임시로 연 대화가 저장값을 덮지 않는다. HejoConnector가 확인한 사용자 ID를 전달한다.
- **api.js**의 사용자 조회에 취소 신호를 전달한다. **webapp_cdp.py**는 정해진 형식의 관제실 해시 한 개만 허용한다. 두 파일은 앞 갈래와 겹치지 않았다.
- **api-contract.md**와 **ARCHITECTURE.md**의 배지·하위 작업 등 기존 설명을 유지하고 웹 저장 예외와 기기별 복원 책임을 추가했다. **CHANGELOG.md**는 기존 미출시 항목 뒤에 복원 설명을 넣었다.
- 공통 토대에서 각 부모까지의 추가·삭제 줄을 상대 부모에서 병합본까지의 변경과 양방향으로 대조했다. 18개 파일에서 변경 줄의 내용과 개수가 다른 곳은 위 창 대역 한 줄과 변경 기록의 중복 빈 줄뿐이다.

## 맥 출발 안내판 하위 작업 병합

2d5bbcc3 위에 공통 토대 90250248에서 나온 next/subtasks-mac의 cc5a9d21만 합쳤다. 후속 서버 수정과 목록 밀림 추가 측정은 별도 작업이다.

- **HejoConnector.swift와 ConnectionTests.swift**는 마지막 관제실 주제 복원 때 이미 들어간 변경과 파일 내용이 같았다. 로그인 확인에서 얻은 사용자 ID 전달과 시험을 한 번만 유지했다.
- **TerminalModel.swift**는 기존 말머리와 새 주제 설정, 마지막 주제 복원을 유지했다. 연결할 때 사용자와 DB 세대를 확인한 뒤 서버·DB 세대·사용자별로 안내판 기억을 연결한다. 세션 중단 시 지시 효과를 멈추고 작업 상태를 버릴 때 펼침 상태와 지시 시각도 비운다.
- **Resources.swift**는 기존 합본에서 토대와 같았다. 서버가 보내는 선택 필드인 Topic.subtasks를 읽고 쓴다. 값이 없거나 유효한 항목이 없으면 기존 주제처럼 처리한다. 서버의 소유자 판정과 이벤트 전달은 그대로다.
- **ARCHITECTURE.md**에는 서버의 하위 작업 처리와 맥 안내판의 펼침·지시 표시 책임을 모두 남겼다. **CHANGELOG.md**의 미출시 항목 충돌은 기존 서버 설명과 마지막 주제 복원 항목 뒤에 맥 표시 동작을 추가해 풀었다.
- 양방향 대조에서 맥 갈래만 바꾼 35개 파일은 검증본과 동일했고 기존 합본만 바꾼 167개 경로는 그대로였다. 공동 변경 5개 중 연결 관련 2개는 두 부모가 같았다. 나머지 3개의 추가·삭제 줄은 변경 기록의 중복 빈 줄 하나를 제외하고 양쪽 모두 일치했다.

## 서버의 새 하위 작업 첫 지시 알림 병합

b109bbec 위에 next/subtasks-server의 eda677b1을 합쳤다. 공통 부모 01ec8702 이후 합본에서 이번 다섯 파일을 바꾼 적이 없어 텍스트 충돌은 없었다. 병합본의 다섯 파일 모두 검증본과 일치한다.

- **lead_reads.py**에서 팀장 갈래의 등록·읽기 권한과 기존 갈래 조회를 유지했다. 새 갈래를 등록한 경우에만 감시 중인 목록에 등록 시각을 기록한다.
- **events.py와 dev_announce.py**에서 실시간 주제 갱신은 구독자별 권한 필터를 먼저 거친다. 필터가 허용한 같은 하위 작업 목록에만 첫 지시 직전 상태를 보여 준다. 임시 변환은 저장하지 않고 웹앱의 읽지 않은 대화·대기 건수 집계와 메시지 이벤트는 그대로 둔다.
- **subtask_watch.py와 test_subtask_watch.py**에서 새 갈래의 첫 지시 시각을 뺀 목록과 최신 목록을 순서대로 알린다. HTTP와 재생은 최신 상태를 유지한다. 첫 등록·추가 등록과 재시작·조회 실패·오래된 지시·보관 해제의 차이를 시험한다.
