# 작업 나누기 (v3, 2026-12-23)

`W/` = `plugin/dashboard/webapp/`, `T/` = `plugin/tests/webapp/`. 담당 파일의 원본은 `branches.py`다. 겹침 0건과, 기존 웹앱 파일 51개가 모두 갈래·공유·유지 중 정확히 하나에 속하는 것을 검사했다(`python3 -I branches.py check <저장소>`).

## 순서

1. **기반(통합 담당, 먼저).** 새 worktree와 브랜치 → `contract:` 커밋(design 9절) → `sharedFiles`의 코드: 상태 모양, API 호출, 창 부품, 아이콘, 뼈대, 조립, 시험용 이름 목록(`testids.json`), `artifact.js`의 `openList` 교체. 갈래가 만들 모듈은 `main.js`가 정해진 이름으로 가져온다. 기반에서는 `api`·`ui` 단위 시험과, 정적 시험 중 import 존재·미리 받기 목록·`testids` 일치를 뺀 항목을 통과시킨다. 이 세 항목은 갈래 파일이 있어야 하므로 통합 때 통과해야 하며, 건너뛰기 표시를 코드에 남기지 않는다.
2. **갈래(29개, 모두 동시에 시작, 선행 없음).** 서로의 파일은 읽기만 하고 design과 `contracts.md`의 이름에 맞춰 만든다. 다른 갈래가 끝나지 않아도 자기 단위 시험은 가짜 `deps`로 돈다. 브라우저 시험 갈래는 작성까지만 하고 실행은 통합 때 한다.
3. **통합(통합 담당).** 조립 → 단위·정적 → 브라우저 → 사파리 엔진 → 부드러움 → 화면 캡처를 맥과 비교 → 플러그인 전체 시험 → 실제 Hermes 호환 → 문서 → 커밋.

## 모든 갈래 공통 지시

- 담당 파일은 Write/Edit로만 수정한다. 셸로 파일을 고치지 않는다. 예외는 자기 스크립트가 만드는 산출물뿐이다(OFA의 `office/`와 작업 문서 폴더의 `evidence/office-build.json`, OFM·OFD의 기록, VEN의 음성 사본, PSV의 `uv.lock`).
- OFA가 쓰는 `evidence/office-build.json`은 **제품 worktree 안의** `docs/changes/dcb88176-99e0-4743-8dfe-ad50219070de/evidence/` 파일 하나다. 그 폴더의 나머지는 통합 담당만 고친다. 담당 대조에서 이 파일은 OFA의 것으로 보고, 합친 뒤 통합 담당이 다시 만든다.
- git 쓰기 명령, 다른 갈래·공유 파일 수정, `~/.hermes` 접근, `hermes` 실행을 하지 않는다. 시험은 임시 `HERMES_HOME`만 쓴다.
- 먼저 읽을 것: 제품 `AGENTS.md`, `spec.md`, `design.md`, `contracts.md`, 자기 영역의 `reference/light-*.md`와 `reference/light-corrections.md`, 해당 맥 원본. 문구·크기·색은 맥 원본에서 가져온다.
- 충돌하면 spec → contracts → design → 맥 원본·실제 코드 → reference 순으로 따른다. reference의 "대체"·"권장"·"사용자만 정할 수 있는 것"(PNG 묶음, 장면 축소, 고양이 시선 생략, 낮밤 나중, 알림 별도 단계 등)은 사용자 결정과 설계로 이미 정해졌으므로 따르지 않는다.
- 웹앱 금지어(주석 포함): `innerHTML`, `console.`, `WebSocket`, `EventSource`, `https://`, 브라우저 저장소, `.style.x =`. 움직임은 `transform`·`opacity`만.
- 시험용 이름은 `contracts.md` 2절의 것만 쓴다. 다른 이름이 필요하면 통합 담당에게 알린다.
- 아래 "유지 파일"은 고치지 않는다. 고쳐야 하면 멈추고 알린다.
- 끝나면 바꾼 파일, 실행한 시험과 종료 코드, 확인하지 못한 것, 맥과 다르게 한 것과 이유를 보고한다.

## 갈래

| ID | 갈래 | 난이도 | 담당 파일 | 할 일과 완료 기준 |
| --- | --- | --- | --- | --- |
| S1 | 상태·동기화·전송 대기줄 | 어려움 | `W/js/store.js`<br>`W/js/session.js`<br>`W/js/outbox.js`<br>`T/store.test.mjs`<br>`T/session.test.mjs`<br>`T/outbox.test.mjs` | design 3·4절의 session·outbox·store. 헤드 프로젝트로 시작, 첫 주제 자동 열기, 끝까지 읽기, 최근 10개 주제 메모리, 평가 우선 규칙, 읽음·전달 모으기, 알림에서 열기. AC 3·4·9·18·19 |
| HDR | 위쪽 막대·이름 칸·개수 | 보통 | `W/js/views/header.js`<br>`W/js/counts.js`<br>`W/css/header.css`<br>`T/counts.test.mjs` | LightHeader·LightTopicSummary 옮김. counts.js는 topicSummary(state) → {topics, running, waiting, runningCount, waitingCount, elsewhere}. 다른 프로젝트 요청의 노란 점. AC 1·3·4 |
| PRJ | 프로젝트 창 | 보통 | `W/js/views/projects.js`<br>`W/css/projects.css` | 직원 이름, Hermes 연결·실시간 상태, 프로젝트 목록(✓, 헤드 기본, 확인 필요·진행 중), 알림 줄(notify 창 열기), 사용자 이름·로그아웃(미확인 재시도는 기존 login.js가 보인다), 끊김 때 다시 연결. AC 3·18 |
| TOP | 주제 목록·진행 중·확인 필요 | 보통 | `W/js/views/topics.js`<br>`W/css/topics.css` | 세 목록과 검색, 안 읽음, 더 읽기, 빈 목록의 새 주제. 다른 프로젝트의 확인 필요도 구분해 보인다. AC 1·3·4 |
| NEW | 새 주제 카드 | 어려움 | `W/js/newtopic.js`<br>`W/js/views/newtopic.js`<br>`W/css/newtopic.css`<br>`T/newtopic.test.mjs` | 맥 TopicStartCard 옮김. 응답 유실 뒤 잠그고 같은 요청으로만 재시도(1시간), 계약 오류 본문이 있는 4xx 거절 뒤에만 새 번호(401은 결과 모름), 헤드 변경 경고, 바깥 누르기 규칙. AC 7 |
| OFA | 관제실 그림 묶음 | 어려움 | `scripts/webapp/build_office.py`<br>`W/office/`<br>`plugin/tests/test_webapp_office.py` | design 5절 형식(WebP near_lossless 60, 앞층은 무손실)으로 413+213컷과 낮밤 그림 생성. --check는 모든 컷·모든 칸의 최대 차이로 판정하고 --report <파일>에 동작별 컷 수·바이트·최댓값과 그 컷·칸을 JSON으로 남긴다. 끝나면 작업 문서 폴더의 evidence/office-build.json으로 저장한다. 원본 해시와 저작권 표시를 NOTICE.json에 둔다. AC 6 |
| OFM | 관제실 동작 선택 논리 | 어려움 | `W/js/office/motion.js`<br>`scripts/webapp/office_trace/`<br>`T/office-motion.test.mjs`<br>`T/fixtures/office-motion.json` | OfficeMotion.swift 옮김. Swift 원본을 그대로 컴파일해 여러 시각·신호·손가락·난수의 기록을 만들고 전부 대조. AC 5 |
| OFD | 관제실 낮밤 | 어려움 | `W/js/office/daylight.js`<br>`scripts/webapp/daylight_trace/`<br>`T/office-daylight.test.mjs`<br>`T/fixtures/office-daylight.json` | OfficeDaylight.swift의 계산과 그리기 옮김. 계산값은 Swift 기록과 대조. AC 5·6 |
| OFP | 관제실 재생기와 칸 | 어려움 | `W/js/office/player.js`<br>`W/js/views/office.js`<br>`W/css/office.css`<br>`T/office-player.test.mjs` | 바뀐 칸만 그리기, 나눠 받기, 가려짐·키보드·동작 줄이기, 손가락 따라보기, TWR 표시, 헤드 없음 안내. AC 1·5·17 |
| HED | 대화 카드 머리와 주제 메뉴 | 보통 | `W/js/views/chathead.js`<br>`W/js/copytext.js`<br>`W/css/chathead.css`<br>`T/copytext.test.mjs` | 편명·상태 타일, 방패 안내, 전체 대화 복사, … 메뉴, 제목 120자, 보관, 삭제 확인. AC 1·2·9 |
| LST | 대화 목록과 스크롤 | 어려움 | `W/js/views/chat.js`<br>`W/css/chat.css` | 따라 내려가기, 이전 글, 읽던 자리, 본 것으로 표시, 빈 화면·연결 카드. 스크롤 중 레이아웃 재계산 최소화. AC 1·9·17 |
| ROW | 말풍선 한 줄 | 어려움 | `W/js/views/chatrow.js`<br>`W/js/markdown.js`<br>`W/css/chatrow.css`<br>`W/css/markdown.css`<br>`T/markdown.test.mjs`<br>`T/chatrow.test.mjs` | 평가·복사·읽음·음성·고급 표시, 직원 사진, 활동·활주로, CLEARED 도장, 위임 줄(다른 프로젝트 주제 열기), 재시도, 결과물·첨부 칩. 바뀐 조각만 그리기. AC 1·2·9·17 |
| CMP | 입력창 | 어려움 | `W/js/views/composer.js`<br>`W/css/composer.css`<br>`T/composer.test.mjs` | 맥 입력 카드, 정지·대기·끼워 넣기, 받는 직원, 대기 글 목록, 지난 글 불러오기 버튼, 조합 처리, 붙여넣기. 설정 칩은 views/settings.js의 mountSettingChips를 붙인다. AC 1·2·9·12 |
| ATT | 파일 첨부와 사진 보기 | 어려움 | `W/js/attach.js`<br>`W/js/views/attachments.js`<br>`W/css/attachments.css`<br>`T/attach.test.mjs` | 고르기·붙여넣기, 한도, 올리기·재시도, 첨부 칩 줄(mountStrip(root, deps, readKey)), 축소본과 사진 보기는 canvas. AC 7·8·18 |
| SET | 모델·추론·권한·사용량 | 보통 | `W/js/settings.js`<br>`W/js/views/settings.js`<br>`W/css/settings.css`<br>`T/settings.test.mjs` | 칩과 원(mountSettingChips(root, deps, read)), 선택 창 네 개, 다음 답부터 적용 안내, 압축, Bypass 확인 창. AC 2·10 |
| CMD | /commands·/skills·@ 목록 | 어려움 | `W/js/commands.js`<br>`W/js/views/menu.js`<br>`W/css/menu.css`<br>`T/commands.test.mjs` | spec의 명령 표 13개, 스킬 문장, 직원 고르기, 도움말. AC 2·11·12 |
| APR | 허락·질문 카드 | 보통 | `W/js/views/approvals.js`<br>`W/css/approvals.css` | 맥 모양과 문구로. 확인 필요에서 온 카드로 이동, 다른 주제에서 온 요청의 "그 대화 보기". 0.4초 누름 방지, 건너뛰기, 직접 입력, 결제 허락 거절만, 결과 모름 규칙 유지. AC 1·2·19 |
| SEC | 보안 입력 카드 | 어려움 | `W/js/secure.js`<br>`W/js/views/secure.js`<br>`W/css/secure.css`<br>`T/secure.test.mjs` | design 7절의 값·숫자판·그림 숫자판·대기 카드. AC 13 |
| SCR | 브라우저 조작 화면 | 어려움 | `W/js/securescreen.js`<br>`W/js/views/securescreen.js`<br>`W/css/securescreen.css`<br>`T/securescreen.test.mjs` | 카드 하나에 하나인 제어 헤더(GET·POST·완료 모두, 닫았다 다시 열어도 같은 값), 화면 순차 읽기, 누름·스크롤·글자·키, 출처 확인, 연결 끊김. AC 13 |
| VEN | 음성 엔진 이식 | 어려움 | `scripts/webapp/sync_voice.py`<br>`W/js/voice/engine.js`<br>`W/js/voice/controller.js`<br>`W/js/voice/korean.js`<br>`W/js/voice/hermes/`<br>`W/js/voice/shim/`<br>`plugin/tests/test_webapp_voice_sync.py`<br>`T/voice-engine.test.mjs` | design 6절. 두 번째 통화, 마이크·소리 정리, 전역 되돌리기. AC 14·15 |
| VCL | 통화 진행과 요금 관문 | 어려움 | `W/js/voice/call.js`<br>`W/js/voice/desk.js`<br>`W/js/voice/replytext.js`<br>`W/js/voice/gate.js`<br>`T/voice-call.test.mjs`<br>`T/voice-desk.test.mjs` | M/Voice/Call 옮김. 끝나는 이유, 늦은 응답, 음성 주제 찾기, 다른 주제를 보는 중에도 진행. AC 14·18 |
| VUI | 통화 버튼과 통화 줄 | 보통 | `W/js/views/voice.js`<br>`W/css/voice.css` | VoiceCallButton·VoiceCallBar·VoiceCallText 옮김. 켜기 안내 창, 실패 문구, 다시 통화. AC 2·14 |
| PSV | 아이폰 알림 서버 | 어려움 | `plugin/hejo_app/push/`<br>`plugin/hejo_app/api.py`<br>`plugin/hejo_app/runtime.py`<br>`plugin/hejo_app/store.py`<br>`plugin/pyproject.toml`<br>`plugin/uv.lock`<br>`scripts/hermes/check-deps.sh`<br>`plugin/tests/test_push.py`<br>`plugin/tests/test_contract_examples.py` | design 8절의 서버. RFC 8291 부록 예제 값으로 암호화 확인, 전송 함수를 바꿔 끼워 재시도·정리·보류·열쇠 교체 확인. 등록은 지금 gate를 실은 PUT으로만 생기고, 보내기 직전마다 등록이 남아 있고 그 종류가 켜져 있는지 본다. 등록이 0이면 이벤트를 구독하지 않는다. 문구와 규칙은 맥 Swift 원본을 읽어 대조. check-deps.sh에 httpx·cryptography 추가. test_contract_examples는 확장 경로 6 → 11만. AC 16·18 |
| PCL | 아이폰 알림 앱 쪽 | 어려움 | `W/sw.js`<br>`W/js/push.js`<br>`W/js/views/notify.js`<br>`W/css/notify.css`<br>`T/push.test.mjs`<br>`T/sw.test.mjs` | design 8절의 웹앱. 알림 창(모든 기기 끄기 포함), 앱 안 배너, 아이콘 숫자, 보임 알리기, 누름 처리. 켠 직후 “모든 종류의 알림을 켰어요. 필요 없는 종류는 아래에서 끄세요”를 보인다. 등록은 켜기 버튼에서만 만들고 저절로 다시 등록하지 않는다(8절의 상태 표와 동작의 순서). AC 16·18 |
| TSV | 대역 서버와 브라우저 도구 | 어려움 | `plugin/tests/webapp_server.py`<br>`plugin/tests/webapp_cdp.py` | contracts 3절의 이름과 모양 그대로 만든다. 기존 함수 이름은 유지. 도구 자체를 확인하는 짧은 시험은 webapp_cdp.py·webapp_server.py를 직접 실행해 보고한다. AC 전체의 기반 |
| BT1 | 기존 흐름 브라우저 시험 | 보통 | `plugin/tests/test_webapp_browser.py` | 기존 시험의 뜻은 유지하고 새 화면에 맞춘다. 시험을 지우거나 느슨하게 하지 않는다. 아이콘 SVG 예외는 contracts 1절 그대로. AC 18(대화·초안)·19 |
| BT2 | 새 기능 브라우저 시험 | 어려움 | `plugin/tests/test_webapp_light.py` | 치수, 버튼 전수(최저선)와 contracts 4절 핵심 버튼의 기대 요청, 프로젝트, 새 주제, 첨부, 설정, 명령, 보안 입력, 통화, 알림. 진행 중 "미확인"과 숫자, 로그아웃·사용자 변경 뒤 첨부·마이크·알림 등록이 남지 않는지. contracts 4절 끝의 거짓 통과 방지 항목 전부. AC 1·2·3·4·7~14·16·18 |
| PRF | 부드러움 측정 | 어려움 | `plugin/tests/test_webapp_smooth.py` | spec 부드러움 기준 2번의 다섯 장면과 빈 페이지 기준값. 장면이 실제로 일어났는지 확인하고 일부러 멈추면 실패하는 자체 시험을 둔다(contracts 4절). AC 17 |
| CHK | 실제 Hermes·사파리 엔진 확인 | 보통 | `scripts/hermes/compat_webapp.py`<br>`scripts/hermes/test_webapp_compat.py`<br>`scripts/webapp/webkit_check.swift`<br>`scripts/webapp/check-webkit.sh` | PUT·PATCH·DELETE와 다른 사이트 거절, 새 화면의 사파리 엔진 흐름(아이콘 SVG 예외는 contracts 1절 그대로), sw.js와 그림 파일의 형식. AC 19·20 |

## 유지 파일 (수정 금지)

통합 때 이 파일들의 변경이 0건인지 `git diff --stat`으로 확인한다.

| 파일 | 그대로 두는 이유 |
| --- | --- |
| `W/js/views/login.js` | 로그인·재로그인. 새 화면에서도 같은 자리와 이름을 쓴다 |
| `W/css/login.css` | 위와 같음. 색은 base.css 변수를 쓴다 |
| `W/js/artifacts.js` | 결과물 읽기 규칙. 화면만 바뀐다 |
| `W/js/events.js` | 이벤트 스트림 |
| `W/js/xhr.js` | 이벤트 스트림의 사파리 대응 |
| `W/js/viewport.js` | 키보드 높이. 이미 data-keyboard를 준다 |
| `W/js/sha256.js` | 결과물 검사 |
| `W/icons/` | 홈 화면 아이콘 |
| `T/artifacts.test.mjs` | 위 모듈의 시험 |
| `T/events.test.mjs` | 위 모듈의 시험 |
| `T/viewport.test.mjs` | 위 모듈의 시험 |
| `T/xhr.test.mjs` | 위 모듈의 시험 |
| `plugin/tests/test_webapp_js.py` | 단위 시험 실행기. 새 시험 파일을 저절로 모은다 |

공유 파일(통합 담당만 수정)은 `branches.py`의 `SHARED`다.

## 통합 때 돌리는 검사

| 검사 | 명령 |
| --- | --- |
| 웹앱 단위 | `node --test plugin/tests/webapp/*.test.mjs` |
| 웹앱 정적·브라우저·부드러움 | `HEJO_TEST_BROWSER=<경로> uv run pytest tests/test_webapp_*.py` (`plugin/`에서). 건너뜀 0 |
| 사파리 엔진 | `bash scripts/webapp/check-webkit.sh` 5회 |
| 그림·음성 사본 | `build_office.py --check --report`(626컷 전부. 통합 담당이 합친 커밋에서 다시 돌려 `evidence/office-build.json`을 바꾸고 커밋 해시를 함께 적는다), `sync_voice.py --check`, `office_trace/record.sh --check`, `daylight_trace/trace.sh --check`, `bash scripts/test-voice.sh` |
| 시험이 정말 잡는지 | 아래 "일부러 틀리게 하기" 5가지. 커밋 전 작업 폴더에서 한 가지씩 바꿔 해당 시험이 실패하는 것을 보고 되돌린다. 끝나면 `git diff`에 남은 것이 없어야 한다 |
| 플러그인 전체 | `bash scripts/test-plugin.sh` |
| 계약 | `python3 -I scripts/check-examples.py`, HejoCore 계약 시험 |
| 설치 검사 | `bash scripts/hermes/test-install.sh`. `check-deps.sh`는 가짜 `HERMES_BIN`으로 있음·없음 두 경우를 확인한다(이 컴퓨터의 `hermes`를 실행하지 않는다) |
| 담당 파일 | `python3 -I branches.py check <worktree>`, 갈래마다 실제 변경 파일이 담당 안인지 `git status`로 대조 |
| 공개 검사 | `bash scripts/check-private.sh`, `--self-test`, `--history` |
| 실제 Hermes | `bash scripts/hermes/check-compat.sh` (지원 최저판과 최신판) |

### 일부러 틀리게 하기 (계획 검증 3회차 T-2)

| 바꿀 것 | 실패해야 하는 시험 |
| --- | --- |
| 로그아웃 때 아이폰 등록 해제를 서버 삭제가 끝난 뒤로 미룬다 | BT2 "로그아웃과 사용자 변경"의 붙잡힌 삭제 |
| 배너의 `banner-open`이 바로 등록하게 한다 | BT2 "다시 켜기" |
| 켠 직후의 보임 알리기와 새 등록의 40초 규칙을 뺀다 | BT2 "켠 직후", `test_push.py` |
| `FakeSecure.confirm` 상태에서 승인 버튼이 다른 `confirmation_id`를 보내게 한다 | BT2 `screen-approve` |
| `evidence/office-build.json` 없이, 그리고 그림 한 컷을 바꿔서 확인한다 | 통합 담당의 기록 확인, `build_office.py --check` |

기반 단계에서는 `docs/ARCHITECTURE.md` 4절의 "아이폰 알림 등록" 줄에 `push_gate`의 `gate` 값과 `rev`가 들어갔는지 확인한다(T-3).
