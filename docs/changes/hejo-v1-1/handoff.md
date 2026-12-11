# [설계 인계: hejo-v1-1 / 화면 수정 1차 + 후속 정리]

요구·설계·작업 분해를 이 한 문서에 합쳤다(공통 6.4). 표기: `[확인]` 코드·실행으로 확인, `[제안]` 계획 담당 제안, `[가정]` 미확인, `[미확정]` 사용자 결정 필요.

## 0. 기준

- base_commit: `013ef61fb9f74b21d045b2c876a6780cf5caac60` (`origin/main`과 같음). 계획 담당 폴더의 브랜치 `hejo/v1`을 이 커밋으로 빨리 감기 했다 `[확인]`.
- 작성일 2026-12-11(보완 2: 계획 검증 1회차 PR-01–06, 2회차 R2-01–03 반영, 처분은 [plan-review.md](plan-review.md). 보완 3: 구현 중 사용자 추가 요청 REQ-HV11-15. 보완 4: 사용자 추가 요청 REQ-HV11-16과 후속 갈래 9-2. 보완 5: 후속 계획 검증 G1-01–04 반영. 보완 6: 사용자 추가 요청 REQ-HV11-17과 갈래 INPUT. 보완 7: 1차 검토 반영 — 갈래 WINDOW(REQ-15)·GATEFIX(REQ-12 정정) 추가, 새 주제 흐름을 3차로 기록. 보완 8: 후속 계획 검증 4회차 G1-R4-01–03 반영 — 펫 성능 판정을 시험 단언으로, 편집 명령 시험의 키 경로·클립보드 경계·수동 항목, 후속 기준 커밋 91e227d와 작업 트리 상태). 운영 모드: 병렬개발(연합개발). 승인 상태: 계획 검증 재검토 대기.
- 사용자 결정(2026-12-11): next-tasks 1~7 전부 진행 / 컨베이어벨트 짐은 여러 안 비교 시안을 먼저 보고 결정 / 나머지를 먼저 구현 / 속도와 안전을 우선해 최대한 동시에 진행.
- 미커밋 계획 문서: `docs/changes/hejo-v1/verdict.md`(수정), `docs/changes/hejo-v1/next-tasks.md`(새 파일), `docs/changes/hejo-v1-1/`(이 문서와 `luggage-mock.html`).
- **후속 갈래(9-2절)의 기준**: 커밋 `91e227d4999e5e85154a50889c7a6cc157412875`(1차 구현의 마지막 커밋, 1차 판정 부분 완료). 이 커밋에서 제품 코드와 시험의 미커밋 변경은 없다. 버튼 수치 시험 5개는 `f0f32df`로 `AppT:Pet/PetBubbleButtonFeedbackTests.swift`에 커밋돼 있다(갈래 WINDOW 담당 파일의 일부로 그대로 둔다). 작업 트리의 미커밋 파일은 계획 담당 문서뿐이다: `docs/changes/hejo-v1-1/`의 `handoff.md`·`plan-review.md`·`luggage-mock.html`(수정), `verdict.md`·`luggage-mock.png`·`people-mock.html`·`people-mock.png`(새 파일). 구현 담당은 시작 전에 `git status --short`가 이 일곱 파일만 보이는지 확인하고, 다르면 시작하지 않고 보고한다.

## 1. 공식 문서

- 구조: [docs/ARCHITECTURE.md](../../ARCHITECTURE.md), 계약: [docs/api-contract.md](../../api-contract.md), 작업 규칙: [AGENTS.md](../../../AGENTS.md).
- 앞 작업 기록: [../hejo-v1/handoff.md](../hejo-v1/handoff.md)(검사 C1–C8 정의는 8절), [../hejo-v1/controls.md](../hejo-v1/controls.md), [../hejo-v1/next-tasks.md](../hejo-v1/next-tasks.md).
- 짐 시안(2차 대상, 이번 구현 범위 아님): [luggage-mock.html](luggage-mock.html).

## 2. 요구와 수락 기준

경로 줄임: `App:` = `apps/macos/HejoApp/Sources/HejoApp/`, `AppT:` = `apps/macos/HejoApp/Tests/HejoAppTests/`.

### REQ-HV11-01 작업 줄의 경과 시간을 글 바로 옆에 (갈래 CHAT)

- 현재 `[확인]`: `App:Terminal/Views/ActivityViews.swift:32-40`의 `Spacer(minLength: 4)`가 경과 초를 말풍선 폭(300) 오른쪽 끝으로 민다.
- AC-01(정상): 진행 중인 답 아래 현재 단계 글의 오른쪽 6pt에 경과 시간이 붙는다. 글이 길어지면 그만큼 오른쪽으로 밀린다.
- AC-02(경계): 글이 줄 폭을 넘으면 글만 말줄임(`…`)하고 경과 시간은 잘리지 않는다.

### REQ-HV11-02 진행 과정 표시 — 앱 (갈래 CHAT)

- 현재 `[확인]`: 도구·스킬·생각 활동은 이미 `message.activity` 이벤트로 앱까지 오고(`HejoCore` `Activity`), 작업 줄은 **가장 최근 진행 중 활동 한 줄만** `도구 · 이름`, `스킬 · 이름`, `생각 중`으로 보여 준다(`App:Terminal/Logic/ActivityText.swift:8-25`). 지나간 단계는 답이 끝난 뒤 접힌 목록(H5)으로만 보인다.
- 참고한 방식 `[확인]`: 사용자가 지정한 기존 hejo 공개 저장소(계정명은 적지 않는다)@`79eb75a04e664c893ca496bd0453e2d5f1881890`은 Hermes가 만든 진행 글(`📚 스킬 읽는 중 …` 등)을 현재 상태 한 줄 + 경과 초로 보여 준다(`app/Sources/ConversationView.swift:1871-1891`, `TypingRow.swift:81-96`). 그 저장소는 모든 권리 보유라 **코드는 옮기지 않고 문구·표시 방식만** 따른다.
- AC-01(문구): 활동 한 줄 글을 다음으로 바꾼다. 생각 → `생각 중`(라벨이 있으면 라벨), 도구 → `도구 사용 중 · <이름>[ · <요약>]`, 스킬 → `스킬 읽는 중 · <스킬 이름>`. 도구의 이름은 `label`이 있으면 `label`, 없으면 `name`.
- AC-05(스킬 이름의 출처): 스킬 이름은 활동의 `context`에서만 얻는다. `[확인]` 계약 5절에서 `skill_view` 활동의 `label`은 도구 이름과 같아 스킬을 구별하지 못하고(`docs/api-contract.md:386`), Hermes는 `skill_view`·`skill_manage`의 `context`를 `<스킬 이름>` 또는 `<스킬 이름> → <파일 경로>`로 만든다(Hermes가 표시용으로 가린 미리보기이며 인자 원문이 아니다. `~/.hermes/hermes-agent/agent/display.py:360-362,437-441,486`). 플러그인은 끝난 활동에서도 시작 때의 `context`를 지우지 않는다(`plugin/hejo_app/engine.py:321-334`). 규칙: `name`이 `skill_view`·`skill_manage`이면 `context`의 ` → ` 앞부분을 공백 정리해 스킬 이름으로 쓰고 40자를 넘으면 39자와 `…`로 줄인다. `요약` 모드에서도 스킬 이름은 보이고 파일 경로 부분만 숨긴다. `자세히`는 `스킬 읽는 중 · <스킬 이름> · <파일 경로>`까지 보인다. 그 밖의 `skill*` 도구(`skills_list` 등)는 `스킬 확인 중 · <name>`으로 쓴다.
- AC-06(이름을 알 수 없을 때): `context`가 없거나 비면 `스킬 읽는 중`만 쓴다(도구 이름 `skill_view`를 스킬 이름처럼 보이지 않는다).
- AC-07(연속 두 스킬): 서로 다른 스킬 두 개를 이어서 읽는 활동 열(`skill_view` `context`가 `alpha`인 활동이 끝나고 `beta → notes.md`인 활동이 진행 중)에서, 현재 줄은 `스킬 읽는 중 · beta`를, 지나간 단계 줄은 `스킬 읽는 중 · alpha`를 보인다(`요약`·`자세히` 모두, `자세히`는 현재 줄에 ` · notes.md`가 더 붙는다).
- 계약은 바꾸지 않는다. 도구 `args` 원문을 저장·전송하지 않는 규칙(계약 5절)은 그대로이며, 앱은 이미 전달되는 `context`만 쓴다.
- AC-02(진행 과정): 진행 중인 답 아래에, 이미 끝난 도구·스킬 단계가 시작 순서대로 **최근 3개까지** 흐린 글씨 한 줄씩(상태 표시 + 문구 + 걸린 시간) 쌓이고, 맨 아래에 현재 단계가 반짝이는 글로 보인다. 끝난 단계가 4개 이상이면 맨 위에 `이전 N단계` 한 줄을 둔다. 생각 단계는 지나간 목록에 넣지 않는다.
- AC-03(설정 S15): `자세히`는 요약 포함, `요약`은 요약 없이 이름까지만, `끔`은 지나간 단계 목록을 숨기고 현재 줄도 `답변을 준비하고 있습니다`·`답변을 작성하고 있습니다`만 쓴다(현행 유지).
- AC-04(경계): 진행 중 활동이 없으면 현행 안내 문구, 중지를 요청하면 `중지를 요청했어요`(현행 유지). 답이 끝나면 지금처럼 접힌 사용 목록(H5)으로 바뀐다. 실패한 단계는 실패로 구별해 보인다.
- 펫의 활동 한 줄(`App:Pet/Logic/PetSignals.swift` `ActivityLine`)은 바꾸지 않는다.

### REQ-HV11-03 진행 과정 표시 — 플러그인이 도구 이벤트를 항상 받게 (갈래 PLUGIN)

- 현재 `[확인]`: Hermes는 세션의 `tool_progress_mode`가 `off`면 `tool.start`·`tool.complete`·`tool.generating`을 보내지 않는다(`~/.hermes/hermes-agent/tui_gateway/server.py:2110-2127`, `agent_callbacks.py:76-85,156`). 이 값은 세션을 만들 때 사용자 설정 `display.tool_progress`에서 읽는다(`methods_session.py:442`, `server.py:1960-1964`). 실제 호스트의 설정값은 `[미확인]`(설정 파일은 열지 않는다).
- 결정 `[제안]`: HEJO는 앱에 자체 표시 설정(S15)이 있으므로, HEJO가 만든·이어 쓰는 Hermes 세션은 사용자 설정과 무관하게 도구 생애 이벤트를 받는다. **사용자 설정 파일은 쓰지 않는다.** 어댑터(`plugin/hejo_app/adapter.py`)가 세션을 열거나 이어 받은 직후, 그 세션에 한해 메모리의 진행 모드를 `all`로 둔다. 기각한 대안: `config.set`으로 `display.tool_progress`를 바꾸기(사용자 설정 파일을 써서 다른 화면까지 바뀜).
- AC-01(정상): 가짜 Hermes에서 세션의 진행 모드가 `off`로 시작해도, HEJO 전달이 시작된 뒤에는 `tool.start`·`tool.complete`가 `message.activity`로 나온다(`kind` `tool`·`skill` 구분 포함).
- AC-02(실패): Hermes 쪽 구조가 달라 모드를 둘 수 없으면 전달은 그대로 진행하고 경고를 한 번 기록한다(본문·인자 값은 기록하지 않는다). 사용자 설정 파일과 다른 세션은 바뀌지 않는다.
- AC-03(계약): `docs/api-contract.md` 2절 어댑터 요약에 위 동작을 한 문단으로 적는다(사용자 승인은 이 계획 승인으로 갈음). 순서는 AGENTS.md의 계약 변경 절차를 따른다.
- 범위 밖: `status.update`·`subagent.*`·`todo.updated`·생각 본문은 이번에 전달하지 않는다.

### REQ-HV11-04 말풍선 폭이 채팅 칸 폭에 비례 (갈래 CHAT)

- 현재 `[확인]`: `App:Terminal/Views/ChatView.swift:258`의 `bubbleWidth = 300` 고정. 채팅 칸 폭(`hejo.terminal.chatWidth`)이나 창 크기를 따라가지 않는다. 대기 카드는 `maxWidth: 360`(:417).
- AC-01(정상): 기준 폭은 **메시지 행 내용 폭**이다(메시지 목록 폭에서 좌우 여백 20씩을 뺀 값. 채팅 칸 448이면 408. `App:Terminal/Views/ChatView.swift:147`). 말풍선 최대 폭 = `min(max(300, 내림(행 내용 폭 × 0.74)), 860)`이고 행 내용 폭을 넘지 않는다 `[제안: 0.74·860은 제안값]`. 사용자 말풍선·직원 말풍선·작업 줄·사용 목록이 같은 값을 쓴다. 대기·고객 카드는 `max(360, 같은 값)`이며 역시 행 내용 폭을 넘지 않는다.
- AC-02(글 배치): 폭이 바뀌면 줄바꿈이 새 폭에 맞게 다시 잡힌다. 실제 메시지 행에 같은 긴 글(한글 400자, 줄바꿈 없음)을 넣었을 때 채팅 칸 448보다 900에서 말풍선 폭이 넓고 높이가 낮다(줄 수가 줄어든다). 짧은 글의 말풍선은 지금처럼 글 길이만큼만 차지한다.
- AC-03(경계): 채팅 칸 최소 폭 448(행 내용 폭 408)에서 최대 폭은 301이다(지금의 300과 1 차이). 행 내용 폭 405 이하에서는 300, 1163 이상에서는 860이다. 창 크기를 바꾸거나 너비 손잡이를 끄는 동안 화면이 멈추지 않는다(`AppT:Terminal/ChatLayoutHangTests.swift` 유지).
- 계산은 시험할 수 있는 순수 함수로 둔다(새 파일 `App:Terminal/Logic/BubbleMetrics.swift`).

### REQ-HV11-05 출발 안내판의 CREW 열 제거 (갈래 BOARD)

- 현재 `[확인]`: `App:Terminal/Views/CenterView.swift:215-224`(열 머리)와 `:278-281`(동그란 아바타), 폭은 `App:Terminal/Logic/CenterMetrics.swift:12-17`.
- AC-01: DEPARTURES 표에서 CREW 열 머리와 동그라미가 없어지고 그 폭은 주제 열이 쓴다. 가운데 창 최소 폭 시험(`AppT:Terminal/CenterMinimumWidthTests.swift`)을 새 폭에 맞춘다.

### REQ-HV11-06 프로젝트 고정과 순서 바꾸기 (갈래 BOARD)

- 현재 `[확인]`: 목록 순서는 서버의 만든 순서뿐이다(`TerminalModel.visibleProjects`, `App:Terminal/Model/TerminalModel.swift:914-918`). 게이트 번호(G1…)는 서버 목록의 순번이다(`App:Terminal/Views/GatesView.swift:24`).
- 저장 위치 `[제안]`: 이 Mac의 UserDefaults 키 `hejo.terminal.pinnedProjects`(프로젝트 ID의 순서 있는 배열). 화면 설정 칸(ARCHITECTURE 4절 '펫 설정'과 같은 개인 칸)에 속하며 인증 정보·본문이 아니다. 기각한 대안: 플러그인 DB에 저장(Mac끼리 맞춰지지만 스키마 4로 올려야 해서 이전 빌드로 되돌릴 수 없게 되고 계약이 바뀐다). 결과: 고정은 Mac마다 따로다.
- AC-01(고정): 프로젝트 상자 문맥 메뉴에 `고정`·`고정 해제`가 있다. 고정한 프로젝트는 목록 맨 위에 고정한 순서대로 오고, 고정 표시(핀 그림)가 보인다. 나머지는 만든 순서 그대로다.
- AC-02(최대 3개): 3개가 고정돼 있으면 다른 프로젝트의 `고정`은 비활성이고 `고정은 3개까지`라고 알려 준다.
- AC-03(순서 바꾸기): 고정된 프로젝트끼리 끌어다 놓아 순서를 바꾼다. 고정되지 않은 프로젝트는 끌어도 순서가 바뀌지 않는다. 같은 동작을 문맥 메뉴 `위로 이동`·`아래로 이동`으로도 할 수 있다(손쉬운 사용과 자동 시험용).
- AC-04(유지): 게이트 번호는 고정·순서 바꾸기로 바뀌지 않는다(서버 순번 유지). 검색은 정렬된 목록에 그대로 걸린다. 앱을 다시 켜도 고정과 순서가 남는다.
- AC-05(경계·실패): 지워진 프로젝트의 ID는 목록을 다 읽은 뒤 저장값에서 뺀다. 저장값이 깨졌거나 3개를 넘으면 앞에서 3개까지만 쓰고 앱은 정상 동작한다.
- 순서 계산·저장은 순수 로직으로 둔다(새 파일 `App:Terminal/Logic/ProjectPins.swift`).

### REQ-HV11-07 `새 프로젝트`·`새 주제` 버튼 맞추기 (갈래 BOARD)

- 현재 `[확인]`: 둘 다 `DashedButton`(`App:Terminal/Views/Components.swift:67-87`, `minHeight: 40`)이지만 모서리 값이 다르고(12 / 10) 화면에서 세로 위치가 다르다(사용자 화면 캡처).
- AC-01: 글자는 `+ New Project`, `+ New Topic`.
- AC-02: 두 버튼의 높이·모서리·글자 크기가 같고, 같은 창에서 위·아래 가장자리의 세로 위치 차이가 1pt 이하다. 위치를 맞출 수 없는 구조적 이유가 있으면 멈추고 보고한다.

### REQ-HV11-08 모든 버튼의 올림·누름 효과 (공유 파일 + 전 갈래)

- 현재 `[확인]`: 맞춤 `ButtonStyle`이 없다. `.buttonStyle(.plain)` 29곳, 누름 효과 0곳, SwiftUI 올림 효과는 너비 손잡이 한 곳.
- 설계: 새 공유 파일 `App:Terminal/Views/HejoButtonStyle.swift`에 스타일 하나를 둔다(구현 담당이 갈래 시작 전에 먼저 만든다).
  - 사용 형태: `.buttonStyle(.hejo)`(기본), 줄·상자처럼 큰 누름 영역은 `.buttonStyle(.hejo(.row))`.
  - 올림: 0.12초 동안 밝아진다(기본은 불투명도·밝기, `.row`는 옅은 바탕). 누름: 0.10초 동안 0.97배로 줄고 살짝 어두워진다(`.row`는 줄지 않고 바탕만 진해진다). 비활성 버튼은 반응하지 않는다. '동작 줄이기'에서는 크기 변화 없이 밝기만 바뀐다.
  - 수치는 한 곳의 상수로 두고 시험한다.
- AC-01: 앱 소스에 `.buttonStyle(.plain)`이 남지 않는다(`grep` 0건). 남겨야 하는 곳이 있으면 이유를 보고서에 적는다.
- AC-02: 펫 말풍선의 AppKit 버튼(`App:Pet/Views/PetBubbleViews.swift` `BubbleActionButton`, `BubbleReply.swift`)도 같은 수치의 올림·누름 효과를 낸다.
- AC-03: 시스템 기본 모양 컨트롤(설정 창의 선택 상자·토글, 시스템 대화상자 버튼)은 시스템 동작 그대로 둔다. 설정 창의 `.plain` 버튼은 공유 스타일로 바꾼다.

### REQ-HV11-09 펫에서 창을 열고 닫을 때의 지연과 버벅임 (갈래 PET)

- 현재 `[확인]`: 열기 순서가 `전체 화면 캡처(동기 cacheDisplay) → 지니 애니메이션 0.30초 → 실제 창 표시`라서 입력 뒤 최소 0.30초 + 캡처 시간 동안 실제 창이 없다(`App:Pet/Logic/PetTerminalFlow.swift:28-36`, `PetLayout.swift:182`, `App:Terminal/Window/TerminalWindowController.swift:209-217`). 세 손가락 탭은 손가락을 뗄 때 인식되고 그 뒤 추가 대기는 없다(`App:Pet/Input/ThreeTap.swift:9-36`).
- 측정 방법(고치기 전에 먼저 만든다): 새 시험 `AppT:Window/PetOpenTimingTests.swift`. 환경 변수 `HEJO_PET_TIMING=1`일 때만 돌고 평소 C6에서는 건너뛴다(소비자: 이 검증).
  - 환경: 실제 키체인·서버·트랙패드를 쓰지 않는다. 기존 실제 창 시험(`AppT:Window/PetDockRealWindowTests.swift`)과 같은 방식으로 실제 `TerminalWindowController`·`PetController`를 만들고, 인증 정보는 메모리 대역, 서버는 `AppT:Terminal/Support/MockHejoServer.swift`(프로젝트 3개, 주제 1개, 메시지 30개를 채운 상태)를 쓴다.
  - 입력 경로 4개와 시작점(t0 = 아래 처리 함수에 들어온 시각): ① 펫 클릭 = `PetView`의 mouseUp 처리, ② 세 손가락 탭 = `ThreeTapController.tapped`(인식이 끝난 직후. 손가락을 떼기까지의 시간은 범위 밖), ③ 메뉴 막대 = `AppDelegate.toggleTerminal`을 부르는 메뉴 동작, ④ 전역 단축키 = 단축키 처리 함수. 시험은 실제 입력 장치 대신 이 함수들을 직접 부른다.
  - 표본: 경로마다 열기 10회 + 닫기 10회(합 80회). 회차 사이에는 전환이 끝나기를 기다린다.
  - 기록하는 시각 세 가지를 구분한다. `first` = t0 뒤 전환 덮개나 실제 창이 처음 화면에 그려진 프레임의 시각. `shown` = 실제 터미널 패널이 화면에 나온 시각. `ready`(열기만) = 실제 터미널 패널이 화면에 있고 키 창인 상태에서, 그 창에 넣은 시험용 키 입력 이벤트가 첫 응답자까지 전달돼 처리된 시각. `shown`만으로 `ready`를 대신하지 않는다. 그리고 전환 중 프레임 간격 최댓값 `gap`.
  - 출력: 경로 × 열기/닫기별로 `first`·`shown`·`ready`·`gap`의 10회 값과 중앙값을 한 줄씩 찍는다. base_commit 상태에서 먼저 돌려 **고치기 전 수치**를, 고친 뒤 **후 수치**를 보고서에 표로 적는다.
- AC-01(지연): 네 경로 각각에서 열기의 `first − t0` 중앙값 34ms 이하, `ready − t0` 중앙값 180ms 이하. 닫기의 `first − t0` 중앙값 34ms 이하 `[제안값]`.
- AC-02(버벅임): 네 경로 각각에서 열기·닫기의 `gap`이 34ms 이하인 회차가 10회 중 9회 이상 `[제안값]`.
- 실제 트랙패드의 세 손가락 탭 체감과 실제 서버 연결 상태의 체감은 이 측정으로 입증되지 않는다(사용자 수동 확인).
- AC-03(방법): 지니 모양을 유지한 채 AC-01·02를 맞추면 유지한다. 맞출 수 없으면 창 자체의 짧은 나타남(불투명도 + 펫 쪽에서 살짝 커짐, 0.16초 이하)으로 바꾸고 지니 전용 코드(`GenieView`, `PetGenieWindow`, 캡처 경로)를 같은 변경에서 지운다. 두 방식을 함께 남기지 않는다.
- AC-04(유지): 펫과 창의 1:1 붙기, 진행 중 방향 뒤집기, '동작 줄이기'에서 즉시 표시, 닫기 뒤 포커스 복귀는 지금과 같다(기존 시험 유지·갱신).

### REQ-HV11-10 가짜 토큰 픽스처의 GitHub 오탐 막기 (갈래 SCRIPTS, next-tasks 3)

- AC-01: `scripts/fixtures/private-samples.txt`의 토큰 종류 샘플을 조각으로 저장하고 `check-private.sh --self-test`가 읽을 때 이어 붙인다. 저장소 파일 어디에도 완성된 토큰 모양이 없다(검사기의 토큰 패턴으로 픽스처 원문을 검사하면 0건).
- AC-02: `--self-test`의 기존 확인(종류별 탐지, `# clean` 무탐지, 임시 저장소 네 시나리오)이 그대로 통과한다. 지난 커밋 이력은 고쳐 쓰지 않는다.

### REQ-HV11-11 중지 요청 경합 고치기 (갈래 PLUGIN, next-tasks 4) — 고위험 요소(동시성)

- 현재 `[확인: 코드 분석, 재현 실행은 구현 담당]`: `Engine.interrupt`(`plugin/hejo_app/engine.py:610-638`)가 Hermes에 중지를 보낸 뒤 상태를 다시 읽는데, 그 사이 스트림의 `completed(interrupted)`가 먼저 처리되면 (1) 응답의 `interrupted` 목록에서 그 전달이 빠지고 (2) 대기 중인 steer가 닫히지 않아 나중에 새 전달로 다시 돈다. 실제 Hermes에서도 같은 순서가 가능하다.
- AC-01(정상): 중지 요청 시점에 진행 중이던 전달은, 어느 쪽 처리가 먼저 끝나든 응답 `interrupted`에 들어가고 그 전달에 걸린 대기 steer가 닫힌다.
- AC-02(유지): Hermes 중지 호출이 실패하면(503) 전달은 진행 중으로 남는다(`plugin/tests/test_stage6_send.py:484` 유지). 대기열의 다음 전달은 정상 시작한다.
- AC-03(결정성): 시험은 고정 대기가 아닌 상태 대기를 쓰고, `…::test_interrupt_without_profiles_hits_every_running_delivery_and_leaves_queued_ones_to_start`를 100번 연속 돌려 0번 실패한다. 두 순서(중지 응답 먼저 / 완료 이벤트 먼저)를 각각 강제하는 시험을 더한다.
- 롤백: 이 갈래 커밋만 되돌리면 이전 동작으로 돌아간다(저장 구조 변경 없음).

### REQ-HV11-12 게이트가 켜진 상태의 읽기 전용 운영 도구 (갈래 SCRIPTS, next-tasks 5) — 고위험 요소(인증)

- 현재 `[확인]`: 게이트 모드에서는 루프백 세션 토큰이 거부돼 `health.sh`·`hejo_rest.py`가 동작하지 않는다. 로그인은 `POST /auth/password-login`, 세션은 쿠키(`hermes_session_*`)다(Hermes `hermes_cli/dashboard_auth/routes.py:399`, `cookies.py:27-34`). `gate.env`에는 비밀번호 해시만 있어 로그인에 쓸 수 없다.
- AC-01(정상): 새 도구 `scripts/hermes/gate-read.sh <경로>`가 로그인한 뒤 허용된 **GET** 경로(`/api/status`, 플러그인 `/health`·`/projects`·`/projects/<id>`·`/summary`)만 읽어 JSON을 출력한다. 그 밖의 경로·메서드는 거절한다.
- 정정(1차 검토 V-2, 2026-12-11): 첫 판은 허용 경로에 `GET /projects/<id>/customer-channel`을 적었지만 그 경로에는 PUT·DELETE만 있고 GET이 없다(계약 4절 경로 표, 구현 보고 6절 1). 계획의 오류다. 고객 채널 상태는 `GET /projects/<id>` 응답의 `customer_channel`로 읽으므로 허용 경로를 `/projects/<id>`로 바꾼다. 후속 갈래 GATEFIX가 도구·자체 시험·README를 고친다.
- AC-02(비밀 취급): 비밀번호는 `--password-file <권한 600 파일>` 또는 숨김 입력으로만 받는다(명령 인자·환경 변수 금지, 권한이 600이 아니면 거절). 쿠키는 권한 700 임시 폴더에 두고 끝날 때 지운다(`trap`). 비밀번호·쿠키·해시는 어떤 출력·로그에도 나오지 않는다.
- AC-03(실패): 로그인 실패(401)·횟수 제한(429)·게이트 꺼짐(`auth_required` 거짓)에서 각각 구별되는 메시지와 0이 아닌 종료 코드를 내고 다시 시도하지 않는다.
- AC-04(시험): 자체 시험은 **Hermes 대시보드를 띄우지 않고** 로컬 시험 서버로 한다(AGENTS.md가 `hermes` 명령·웹앱 실행을 금지한다). `scripts/hermes/fake_hermes_server.py`에 게이트 모드 흉내(`/api/status`의 `auth_required`, `/api/auth/providers`, `/auth/password-login`의 200·401·429와 쿠키 발급, 쿠키 없는 요청의 401, 플러그인 GET 경로)를 더해 `127.0.0.1`의 임시 포트에서 띄운다. 확인할 것: 로그인 뒤 허용 GET 성공, 허용 목록 밖 경로·메서드 거절(서버에 요청이 가지 않음), 401·429·게이트 꺼짐의 종료 코드와 메시지, 권한이 600이 아닌 비밀번호 파일 거절, 끝난 뒤 쿠키 임시 폴더가 없음, 표준 출력·오류에 비밀번호·쿠키 값이 없음. 실제 `~/.hermes`와 실제 서버에는 접속하지 않는다.
- 실제 대시보드와의 호환(쿠키 이름 접두어, 로그인 응답 형식)은 이번 구현에서 `[미검증]`으로 남긴다. 1차 검토 뒤 운영 차례에 계획 담당이 실제 서버에서 확인한다. 판정 기준: `/api/status`는 게이트가 켜져도 공개 경로라서(계약 1.8절) **게이트 모드인지 확인하는 데만** 쓰고, 호환 여부는 로그인 뒤 **보호 경로인 플러그인 `/health`** 를 `gate-read.sh`로 읽어 200과 계약 버전이 나오는지로 판정한다. 같은 자리에서 쿠키 없이 그 경로가 401인지도 한 번 본다(도구가 쿠키를 실제로 보냈다는 대조). 이 읽기를 할 수 없으면(비밀번호 파일을 받지 못한 경우 등) 호환은 미검증으로 남기고 verdict에 그렇게 적는다.

### REQ-HV11-13 계획 문서 커밋 (공유 파일, next-tasks 6)

- AC-01: 0절의 미커밋 계획 문서를 내용 수정 없이 커밋에 넣는다. 그 전후로 C5, 마지막 커밋 뒤 C8이 종료 0이다.

### REQ-HV11-15 앱 창이 화면 밖으로 나가지 않게 (갈래 PET, 사용자 추가 요청 2026-12-11)

- 현재 `[확인]`: 펫을 끌면 창을 펫이 움직인 만큼 그대로 옮기고 제한하지 않는다(`App:Pet/Logic/PetTerminalDocking.swift:116-125`). 펫만 화면 안으로 제한되는데 창은 펫보다 훨씬 커서 화면 밖으로 넘어간다. 창 쪽 제한도 일부러 꺼 두었다(`App:Terminal/Window/TerminalWindowController.swift:24`의 `constrainFrameRect`가 받은 값을 그대로 돌려줌, `PetTerminalDocking.hostFrameChanged`의 "화면 가장자리에서도 제한하지 않는다"). 10단계의 "펫과 창이 1:1로 움직인다" 요구를 이렇게 구현했기 때문이다.
- 사용자 요청: 창은 화면 벽에 막히고 펫만 움직여야 한다. 이 요구가 10단계의 "가장자리에서도 1:1"을 대신한다.
- AC-01(펫 끌기, 벽): 붙어 있는 동안 창의 자리 = `끌기 시작 때의 창 자리 + 펫 이동량`을 **펫이 있는 화면의 보이는 영역(메뉴 막대·Dock 제외) 안으로 밀어 넣은 값**이다. 창이 벽에 닿으면 그 방향으로는 멈추고 펫만 계속 움직인다(펫 자신은 지금처럼 화면 안으로 제한). 막히지 않은 방향으로는 계속 따라온다(오른쪽 벽에 닿은 채 위아래로는 움직임).
- AC-02(되돌아오기): 펫을 되돌려 위 계산값이 다시 화면 안에 들어오면 창이 다시 1:1로 따라온다. 계산은 매번 끌기 시작 자리 기준이라 오차가 쌓이지 않는다.
- AC-03(놓았을 때): 끌기를 놓으면 펫은 창 머리 위(창이 펫 위에 있던 경우는 아래)의 가장 가까운 자리로 돌아가 앉고, 그 뒤로는 다시 붙어 다닌다. 창은 놓는 순간 움직이지 않는다.
- AC-04(그 밖의 경로): 창을 열 때, 화면 구성·해상도가 바뀔 때, 창 크기를 조절할 때, 창을 직접 옮길 수 있는 경우 그때도 창 전체가 보이는 영역 안에 있다. 창이 보이는 영역보다 크면 보이는 영역 크기로 줄이고, 최소 크기보다 작게는 줄이지 않으며 그때는 왼쪽 위를 맞춘다.
- AC-05(여러 화면): 기준 화면은 지금 규칙대로 펫 발이 있는 화면이다(`PetDisplay.nearest`). 펫을 다른 화면으로 끌어 넘기면 창도 그 화면의 보이는 영역 안으로 옮겨 온다 `[제안]`.
- AC-06(유지): 벽에 닿지 않는 동안은 지금처럼 정확히 1:1이다. 전체 화면 모드는 대상이 아니다. REQ-09의 지연·버벅임 기준은 그대로 지킨다. **판정 방법:** `AppT:Window/PetOpenTimingTests.swift`가 측정값을 찍기만 하지 않고 스스로 판정하게 고친다. 입력 경로 4개 × 열기·닫기 = 8묶음 각각에서 (가) 10회 표본이 모두 있고 `first`·`gap`(열기는 `ready`도)이 빠진 회차가 0, (나) 시간 초과 0회, (다) `first` 중앙값 34ms 이하, (라) 열기의 `ready` 중앙값 180ms 이하, (마) `gap`이 34ms 이하인 회차 9회 이상. 빠진 값을 걸러 내고 중앙값을 내지 않는다(빠지면 그 묶음은 미달). 하나라도 미달하면 `HEJO_PET_TIMING=1` 실행에서 시험이 **실패**한다(`#expect`). 예열 1회를 판정에서 빼는 것은 1차와 같다. 이 측정을 **연속 3번** 돌려 3번 모두 통과해야 AC-06 충족이다. 한 번이라도 실패하면 AC-06 미충족으로 보고서에 적고(어느 묶음의 어느 항목인지, 그때의 값), 통과한 실행만 골라 보고하지 않는다.
- 제한 계산은 `App:Pet/Logic/`의 순수 함수 한 곳에 두고 끌기·열기·화면 변경·크기 조절이 모두 그것을 쓴다.

### REQ-HV11-14 본문 글자 크기 설정 (갈래 FONT, next-tasks 7)

- 현재 `[확인]`: 본문 크기는 `MarkdownMetrics.referenceBodySize = 13.5` 고정이고(`App:Terminal/Markdown/MarkdownStyler.swift:36`), `MessageTextStyle.bodySize`를 바꾸면 제목·코드·표가 같은 비율로 변하게 이미 만들어져 있다(`App:Terminal/Markdown/FormattedMessageText.swift:4-8`). 설정 화면에는 항목이 없다.
- AC-01(정상): 설정 창 일반 탭에 `본문 글자 크기` 선택이 있다: 작게 12 / 기본 13.5 / 크게 15 / 아주 크게 17 `[제안값]`. 바꾸면 열려 있는 채팅의 말풍선 본문·제목·코드·표가 같은 비율로 곧바로 바뀐다. 앱을 다시 켜도 유지된다.
- AC-02(저장): UserDefaults 키 `hejo.settings.chat.bodySize`(숫자). 값이 없거나 네 값이 아니면 13.5로 본다.
- AC-03(유지): 기본값에서는 지금과 똑같이 그려진다(기존 서식 시험 `AppT:Markdown/` 무변경 통과). 입력창·탑승권·목록의 글자 크기는 바꾸지 않는다.
- 구현 범위 약속: `ChatView`를 고치지 않고 `Terminal/Markdown` 안에서 저장값을 읽어 본문 크기에 곱한다(갈래 CHAT과 파일이 겹치지 않게).

### REQ-HV11-16 입력창의 모델·추론·허용 칩과 모델 선택 창 (후속 갈래 MODEL·PICKER·AGENTSET, 사용자 추가 요청 2026-12-11)

사용자 요청: 입력창의 모델과 아이콘을 Paseo와 같게 맞춘다. 모델을 최신 모델과 이전 모델로 나누고, 최신 모델은 계속 바뀌므로 연결된 Hermes의 모델을 따른다. Claude와 Codex만 쓰므로 다른 모델은 보이지 않게 한다. 기준 모양은 사용자가 준 Paseo 화면 캡처다(검색 칸, 제공자별 구역, 현재 모델 체크, 접힌 `이전 모델 (N)`, 아래 칩 줄의 `기호 + 이름 + 펼침 표시`).

- 현재 `[확인]`: 모델 목록은 이미 연결된 Hermes에서 온다(앱 → 플러그인 `GET /models?agent=` → Hermes `GET /api/model/options`, `plugin/hejo_app/adapter.py:414-433`, 계약 6절). 모든 제공자의 모든 모델이 한 줄로 나오고 이름은 모델 ID 그대로다. 입력창 칩은 시스템 메뉴(`Menu`)이고 모델 칩 기호는 `sparkles`다(`App:Terminal/Views/ComposerView.swift:268-327`). ⌘/ 순환은 목록 전체를 돈다(`App:Terminal/Logic/SettingsCycle.swift:8-12`). 제공자 식별자는 Hermes의 `anthropic`, `openai-codex`다(Hermes `hermes_cli/models.py:1548,1554`).
- 결정 `[제안]`: 계약과 플러그인은 바꾸지 않는다. 분류·이름·거르기는 앱의 순수 로직 한 곳(새 파일 `App:Terminal/Logic/ModelCatalog.swift`)이 Hermes가 준 목록으로 그때그때 계산한다. 앱에 모델 이름이나 버전을 적어 두지 않으므로 Hermes가 새 모델을 주면 곧바로 최신으로 올라간다. 기각한 대안: 플러그인 `/models`에 최신 여부 필드 추가(계약 변경과 플러그인 재설치가 필요하고, Hermes가 최신 여부를 주지 않아 어차피 같은 계산을 플러그인에서 해야 한다).
- AC-01(제공자 거르기): 제공자가 `anthropic`(구역 이름 `Claude`), `openai-codex`(구역 이름 `Codex`)인 모델만 보인다. 구역 순서는 Claude, Codex이고 모델이 없는 구역은 보이지 않는다.
- AC-02(최신·이전 분류): 제공자 안에서 모델 ID의 숫자 부분을 뺀 나머지가 같은 것을 한 계열로 묶는다(8자리 날짜 꼬리는 계열·버전 계산에서 뺀다). 계열마다 버전 숫자(왼쪽부터 차례로 비교)가 가장 큰 모델 하나가 **최신**, 나머지는 **이전**이다. 버전이 같으면 날짜 꼬리가 없는 ID가 최신이고, 둘 다 날짜 꼬리가 있으면 날짜가 더 늦은 ID가 최신이다(그래도 같으면 Hermes가 준 순서에서 앞선 것). 숫자가 없는 ID는 그 자체로 한 계열이며 최신이다. 최신 구역 안의 순서는 Hermes가 준 순서다.
  - 예(시험 입력, 가상 목록): `claude-opus-5-5`, `claude-opus-5-1`, `claude-opus-4-8-20260101`, `claude-sonnet-5-5`, `claude-sonnet-5-0`, `claude-haiku-5-5` → 최신 `claude-opus-5-5`·`claude-sonnet-5-5`·`claude-haiku-5-5`, 이전 3개. `gpt-5.6-codex`, `gpt-5.5-codex`, `gpt-5.6` → 최신 `gpt-5.6-codex`·`gpt-5.6`, 이전 1개. `claude-opus-5-10`은 `claude-opus-5-9`보다 최신이다(문자 비교가 아니라 숫자 비교). 날짜 꼬리만 있는 쌍 `claude-opus-4-8-20260101`, `claude-opus-4-8-20260301`에서는 `…20260301`이 최신이고 다른 하나는 이전이다.
- AC-03(표시 이름): `claude-<계열>-<a>-<b>` 꼴은 `<계열 첫 글자 대문자> a.b`(예 `Opus 5.5`), `gpt-<a.b>[-<꼬리>]` 꼴은 `GPT-a.b <꼬리 첫 글자 대문자>`(예 `GPT-5.6 Codex`)로 보인다. 이 꼴이 아니면 ID 그대로 보인다(틀린 이름을 지어내지 않는다). 줄의 흐린 보조 글은 모델 ID와, 알 때만 문맥 한도(예 `200K`)다. Hermes가 주지 않는 설명 문구는 만들지 않는다.
- AC-04(모델 칩): 칩은 `제공자 기호 + 표시 이름 + 아래 펼침 표시`다. 제공자 기호는 Claude는 여덟 갈래 별표, Codex는 프롬프트 모양(`>_`)을 **코드로 그린다**(상표 그림 파일을 저장소에 넣지 않는다) `[제안]`. 아직 적용되지 않은 값의 표시(`unappliedMark`)와 도움말·손쉬운 사용 이름은 유지한다.
- AC-05(모델 선택 창): 칩을 누르면 칩 위로 선택 창이 뜬다. 맨 위 검색 칸(`모델 검색…`), 그 아래 제공자 구역(구역 이름은 흐린 글), 줄마다 `기호 · 표시 이름 · 보조 글`과 현재 모델의 체크 표시, 구역 끝에 접힌 `이전 모델 (N)` 줄이 있고 누르면 그 자리에서 펼쳐진다. 현재 모델이 이전 모델이면 그 구역은 펼친 채로 열린다. 검색어는 표시 이름과 ID에 대소문자 구분 없이 걸리며 검색 중에는 이전 모델도 결과에 나온다. 결과가 없으면 `맞는 모델이 없습니다`. 위·아래 화살표, Return(고르기), Esc(닫기)로 쓸 수 있고, 고르면 닫히며 지금처럼 `updateSettings`를 보낸다. 화살표로 옮긴 줄에서 Return을 누르면 지금 주제·그 직원의 설정에 고른 값의 `PUT`이 정확히 한 번 나가고, Esc는 아무것도 보내지 않고 닫는다. `이전 모델 (N)` 줄에서 Return은 펼치기만 하고 보내지 않는다.
- AC-06(추론·허용 칩): 추론 칩은 `뇌 기호 + 값 + 펼침 표시`, 허용 칩은 `방패 기호 + 값 + 펼침 표시`이고 허용 기호는 값에 따라 바뀐다(Ask 체크 방패, Accept edits·Plan 방패, Bypass 빗금 방패). 두 칩의 선택 창은 모델 선택 창과 같은 모양이되 검색 칸이 없다. 값의 종류와 뜻은 그대로다. Paseo 화면의 나머지 기호(번개 등)는 HEJO에 대응하는 기능이 없으므로 넣지 않는다.
- AC-07(Hermes를 따름): 선택 창을 열 때마다 그 직원의 모델 목록을 다시 읽는다. 읽는 동안에는 앞서 읽은 목록을 보이고, 실패하면 앞 목록을 유지한 채 한 줄로 알린다. 목록이 바뀌면 최신·이전 분류도 그 목록으로 다시 계산된다.
- AC-08(⌘/ 순환): ⌘/는 보이는 **최신 모델**만 Claude → Codex 구역 순서대로 돈다. 현재 모델이 이전 모델이거나 다른 제공자면 첫 최신 모델로 간다. 최신 모델이 둘 미만이면 아무 일도 하지 않는다. 바꿀 때는 지금처럼 그 직원 설정에 `PUT`이 정확히 한 번 나가고, 아무 일도 하지 않을 때는 `PUT`이 0번이다.
- AC-09(다른 제공자가 현재 모델일 때): 직원의 현재 모델이 두 제공자 밖이면 칩에는 그 ID를 그대로 보이고, 선택 창 맨 위에 `현재: <ID>` 한 줄을 고를 수 없는 상태로 보인다. 다른 제공자의 다른 모델은 보이지 않는다.
- AC-10(설정 창 직원 탭): 설정 창 직원 탭의 모델 선택 상자(`App:Settings/Views/AgentTabViews.swift:99-104`)도 같은 `ModelCatalog`로 두 제공자만 남기고 `최신`·`이전 모델` 구역으로 나눈다(시스템 선택 상자 모양과 고른 뒤의 `setModel` 호출은 그대로). 직원의 현재 모델이 두 제공자 밖이면 선택 상자 맨 위에 `현재: <ID>` 줄을 고를 수 없는 상태로 두어 선택 표시가 비지 않게 한다. Hermes가 모델을 하나도 주지 않을 때의 직접 입력 칸(`:106-110`)은 지금 그대로 둔다. Hermes가 모델을 줬지만 두 제공자 것이 없으면 선택 상자 대신 `Claude·Codex 모델이 없습니다` 한 줄을 보인다. **고용 화면은 대상이 아니다.** `[확인]` 고용 양식에는 모델 선택이 없고(`AgentTabViews.swift:26-79`) `POST /hire`는 모델을 받지 않는다(`App:Settings/Services/SettingsServerAPI.swift:162-164`, 계약 `docs/api-contract.md:501`). 고용에 모델 선택을 새로 넣는 일은 이번 요청 범위가 아니다.
- AC-11(유지): 계약·플러그인·저장 형식 변경 없음. 모델을 고른 뒤의 적용 흐름(`applied` 표시, 다음 턴부터 적용)은 그대로다. 버튼 효과는 REQ-08의 공유 스타일을 쓴다.

### REQ-HV11-17 입력창: 받는 직원 줄 삭제, 복사·붙여넣기, 파일 끌어다 놓기 (후속 갈래 INPUT·PICKER, 사용자 추가 요청 2026-12-11)

- 현재 `[확인]`:
  - 받는 직원 줄(`↳ 흑우 · 마지막으로 답함`)은 `App:Terminal/Views/ComposerView.swift`의 `recipientLine`이 그리고 이유 글은 `App:Terminal/Logic/RecipientDisplay.swift:28-36`이 준다. 보낼 수 없을 때(`멤버가 아님`·`받는 직원 없음`)도 같은 줄이 붉은 글로 알린다.
  - 복사·붙여넣기: 앱은 메뉴 막대 상주 방식이고(`App:App/HejoAppMain.swift:11`의 `.accessory`) **주 메뉴가 없다**(상태 막대 메뉴만 있음, `App:App/AppDelegate.swift:84`). 입력칸은 ⌘ 조합 중 자기 단축키(⌘↩·⌘/ 등)만 처리하고 나머지는 위로 넘기는데(`App:Terminal/Views/ComposerTextView.swift:151-159`), ⌘C·⌘V·⌘X·⌘A·⌘Z를 받아 줄 편집 메뉴가 없어 아무 일도 일어나지 않는다. 붙여넣기 처리 코드(`paste(_:)`, 파일·그림은 첨부로)는 이미 있다(`:176-187`).
  - 끌어다 놓기: 처리 코드가 두 군데 있다(입력칸 `ComposerTextView.swift:189-198`, 입력창 전체의 SwiftUI `.onDrop` `ComposerView.swift:66`). 사용자는 동작하지 않는다고 보고했다. 원인은 `[미확인]`이며(입력칸이 파일 종류를 끌기 대상으로 등록하지 않았거나, 두 경로가 서로를 가리는 것으로 추정) 갈래가 실제 창 시험으로 먼저 재현해 원인을 보고서에 적는다.
- AC-01(받는 직원 줄): 보낼 수 있을 때는 받는 직원 줄을 보이지 않는다(아바타·이름·`마지막으로 답함`·`멘션`·`프로젝트 담당` 모두). 입력창은 그 줄 높이만큼 낮아진다. 보낼 수 없을 때(`멤버가 아님`, `받는 직원 없음`)만 붉은 안내 한 줄을 지금 문구로 보인다. 입력칸의 자리표시 문구(`흑우에게 메시지 · …`)와 손쉬운 사용 이름(`받는 직원 …`)은 유지한다. 전달 상태 줄(대기·끼워 넣음·진행 중)은 그대로다.
- AC-02(복사·붙여넣기): 입력칸에서 ⌘C·⌘X·⌘V·⌘A·⌘Z·⇧⌘Z가 동작하고 오른쪽 클릭 메뉴의 잘라내기·복사·붙여넣기도 동작한다. 방법은 앱에 표준 편집 항목(실행 취소, 다시 실행, 잘라내기, 복사, 붙여넣기, 모두 선택)을 가진 주 메뉴를 다는 것이다(메뉴 막대에는 보이지 않아도 단축키가 전달된다). 이 한 곳으로 설정 창·검색 칸 등 앱의 다른 글 입력 칸과, 말풍선에서 선택한 글의 ⌘C도 함께 동작한다. 입력칸마다 따로 단축키를 가로채는 코드를 더하지 않는다.
- AC-03(유지): 파일·그림을 붙여넣으면 지금처럼 첨부로 들어가고 글은 글로 들어간다. 입력창의 기존 단축키(Enter·⇧Enter·⌘↩·⌥↩·⌘/·⌘⇧/·⇧Tab, 한글 조합 중 Enter)와 전역 단축키, 상태 막대 메뉴는 그대로다.
- AC-04(파일 끌어다 놓기): Finder 등에서 파일을 **채팅 칸(메시지 목록과 입력창 어디든)** 위로 끌어오면 채팅 칸에 받을 수 있다는 강조 테두리가 보이고, 놓으면 그 파일들이 첨부 칩으로 추가된다. 여러 파일을 한 번에 받는다. 크기·개수 한도와 오류 표시는 기존 첨부 규칙(`AttachmentRules`)을 그대로 따른다. 폴더는 받지 않고 한 줄로 알린다. 보관된 주제에서는 받지 않는다(강조도 없음). 글을 끌어다 놓으면 지금처럼 입력칸에 글로 들어간다.
- AC-05(한 경로): 한 번 놓으면 `attachURLs`가 **정확히 한 번** 불린다. 끌어다 놓기 처리는 채팅 칸 한 곳에 두고, 입력창의 옛 `.onDrop`과 입력칸의 파일 처리 중 겹치는 것은 같은 변경에서 지운다.
- 클립보드 경계: 입력칸(`ComposerNSTextView`)은 쓸 클립보드를 속성 하나로 받고(기본은 일반 클립보드) **붙여넣기·복사·잘라내기 모두** 그 속성의 클립보드를 쓴다. 자동 시험은 이름 있는 시험용 클립보드만 주입하고, 시험 전후로 일반 클립보드의 `changeCount`가 같음을 단언한다(사용자의 실제 클립보드를 읽지도 쓰지도 않는다).
- 키 이벤트 경로: 자동 시험은 실제 창을 띄워 키 창으로 만들고, 키 입력을 **앱의 정상 경로**(`NSApplication.sendEvent`로 그 창에 보내는 keyDown)로 넣는다. 주 메뉴에 `performKeyEquivalent`를 직접 부르지 않는다(실제 앱에서 키가 메뉴까지 가지 않는 회귀를 놓치기 때문이다). 판정은 첫 응답자의 글과 선택 범위, 시험용 클립보드의 내용으로 한다.

### next-tasks 7의 나머지와 뒤 차례 — 차례와 완료 조건

사용자가 1~7 전부 진행을 결정했으므로 진행 여부는 다시 묻지 않는다. 아래 "질문"은 승인된 범위 안의 구현 선택만 묻는다.

| 항목 | 차례·담당 | 완료 조건 |
| --- | --- | --- |
| 컨베이어벨트 짐 + 토큰 사용량 집계 | 2차(사용자가 [luggage-mock.html](luggage-mock.html)에서 모양·업무량 구간·집계 범위를 고른 뒤). 구현 담당 | 고른 안대로 벨트에 짐이 불규칙하게 놓이고, 짐 수가 토큰 사용량 구간을 따른다. 토큰 집계는 계약 변경 절차를 거쳐 플러그인이 제공한다. C1–C8 통과 |
| 어댑터를 `/api/ws` 소켓 클라이언트로 전환 | 2차. `plugin/hejo_app/adapter.py`를 1차의 PLUGIN 갈래가 고치므로 1차 완료 뒤에 한다. 구현 담당 | 어댑터가 자기 Hermes의 `/api/ws`에 소켓 클라이언트로 붙어 턴을 실행하고, `tui_gateway` 직접 호출 경로는 같은 변경에서 지운다. REQ-03(진행 모드 보장)·허락·질문·중지·끼워 넣기가 새 경로에서 C4를 통과한다. 게이트 모드에서의 인증 방식은 2차 계획에서 구현 선택으로 정한다. 설치 뒤 실제 호스트에서 한 턴을 확인한다 |
| steer(⌥↩) 반복 실측 | **2차 구현 + 2차 검토 뒤 운영 차례.** `[확인]` 지금의 `scripts/hermes/measure-steer.sh`는 `--real`만 받고, 대상이 상수 `hejo-test-1`(이 호스트에서 삭제된 프로필) 하나이며, 루프백 토큰을 못 얻으면 종료 4로 멈춘다(`measure-steer.sh:15-22`, `measure_steer.py:24`). 게이트가 켜진 지금은 그 토큰이 거부되고, 1차의 `gate-read.sh`는 읽기 전용이라 시험 메시지를 보낼 수 없다. 그래서 2차에서 구현 담당이 도구를 고친다: 게이트 로그인(비밀번호는 `gate-read.sh`와 같은 방식으로만 받음), `--profile <이름>`·`--project-id <ID>` 필수 인자(기본값 없음), `--repeat 10`, 쓰기는 시험 주제 만들기·메시지 2개 보내기·주제 보관에만 허용. 실측은 계획 담당이 게이트를 켠 채로 한다. 실행 직전에 사용자에게 **대상 프로필 이름과 시험 프로젝트 이름을 질문에 그대로 적어** 확인받는다 | 도구는 첫 메시지를 보내기 전에 대상 프로젝트의 이름·ID와 멤버를 읽어 확인받은 값과 대조하고, 프로젝트가 `flowave`이거나 값이 다르거나 그 프로필이 멤버가 아니면 아무것도 보내지 않고 멈춘다(로컬 시험 서버 시험으로 확인). 그 뒤 10회 실측 결과(반영됨/끊김/알 수 없음의 횟수)를 verdict에 기록한다. 10회 모두 같으면 `.unknown` 표시를 실제 동작 문구로 바꾸는 보완을 내고, 섞이면 지금 문구를 유지하는 근거로 남긴다 |
| 새 주제 흐름(사용자 추가 요청 2026-12-11): `+ New Topic`을 누르면 제목 입력 대신 "무엇을 할지" 묻는 창이 뜨고(복사·붙여넣기·파일 끌어다 놓기 가능), 입력하면 새 주제가 만들어져 그 지시문이 바로 들어가 직원이 일을 시작한다. 주제 이름은 그 프로젝트의 직원이 정하고, 사용자가 고칠 수 있으며, 매일 자정에 변화가 있던 주제만 이름을 다시 정한다 | 3차(후속 갈래가 끝난 뒤). 후속 갈래 INPUT의 편집 메뉴·끌어다 놓기와 PICKER의 입력창을 다시 쓰고, 플러그인·계약 변경(주제 만들기와 첫 메시지를 한 번에, 이름의 출처 표시, 자정 재선정)이 필요해 따로 계획한다. 구현 담당 | 세부 수락 기준은 3차 계획에서 정한다. 최소 조건: 제목 없이 주제가 만들어지고 첫 지시문이 한 번만 전달됨, 직원이 정한 이름이 주제에 붙음, 사용자가 고친 이름은 자동 재선정이 덮어쓰지 않음, 자정 재선정은 그날 새 메시지가 있던 주제만 대상 |
| Slack·Discord 연동(폰) | 3차(별도 계획). 시작할 때 필요한 준비물(작업 공간, 봇 권한, 어느 프로젝트에 연결할지)만 질문한다. 구현 담당 | 폰의 Slack·Discord에서 직원에게 보낸 메시지와 그 답이 HEJO의 해당 프로젝트 주제에 보이고, 전용 앱 없이 동작한다. 세부 수락 기준은 3차 계획에서 정한다 |
| 수동 확인 목록 | 1차 판정 때. 계획 담당이 확인표를 주고 사용자가 확인한다 | 한글 입력, 알림 권한, 로그인 항목, 전역 단축키, 다크·라이트 모양 다섯 가지 각각의 통과·실패를 verdict에 기록한다. 실패는 보완 계획으로 넘긴다 |
| next-tasks 1(흑우 전환·flowave 고객 채널), 2(프로필별 `hejo_app` 활성화) | 1차 검토 뒤 운영 차례. 계획 담당이 백업을 먼저 만들고 실행한다(사용자 결정) | next-tasks의 각 "확인" 항목 충족. 시험 DM은 보내지 않는다 |

구현 담당은 실제 `~/.hermes`·실제 프로필·실제 서버를 건드리지 않는다.

## 3. 반드시 유지할 기존 계약

- `docs/api-contract.md`의 경로·이벤트·페이지 형식 전부. 이번에 바뀌는 계약 문장은 REQ-03 AC-03의 한 문단뿐이다. DB 스키마 버전 3 유지(스키마 변경 없음).
- UserDefaults 기존 키와 뜻, 키체인 사용 방식, 펫 설정.
- 상태 단어(HOLDING·PAGING·BOARDING·DEPARTED·DELAYED·STANDBY·OPEN), 확정 시안 `design-drafts/hejo-mockup-v23.html`(수정 금지).
- AGENTS.md의 작업 규칙 전부(임시 `HERMES_HOME`에서만 시험, Hermes 본체 수정 금지, 최상위 LICENSE 금지, `.private-patterns`를 열거나 출력하지 않음).

## 4. 변경 후 책임과 흐름

- 진행 표시: Hermes 프레임 → `adapter.py`(세션별 진행 모드 보장) → `gateway_frames.py` → `message.activity` → HejoCore `Activity` → `ActivityText`(문구) → `WorkLine`(현재 줄 + 지나간 단계). 문구의 책임은 `ActivityText` 한 곳이다.
- 말풍선 폭: `BubbleMetrics`(순수 계산) 한 곳 → `ChatView`의 모든 말풍선·카드.
- 프로젝트 순서: `ProjectPins`(순수 로직 + UserDefaults) → `TerminalModel.visibleProjects` → `GatesView`. 게이트 번호는 서버 순번에서만 나온다.
- 버튼 반응: `HejoButtonStyle` 한 곳. 각 화면은 스타일 이름만 쓴다.

## 5. 기존 경로 판정

| 대상 | 판정 | 내용 |
| --- | --- | --- |
| `WorkLine`의 한 줄 표시 | 교체 | 현재 줄 + 지나간 단계 묶음으로 바꾼다. 옛 배치는 남기지 않는다 |
| `bubbleWidth = 300` 상수, 카드 `maxWidth: 360` | 교체 | `BubbleMetrics`로 옮기고 상수는 지운다 |
| DEPARTURES의 CREW 열과 `CenterMetrics`의 crew 폭 | 제거 | 사용자 요청. 다른 소비자가 없는지 확인 뒤 지운다 |
| `.buttonStyle(.plain)` 29곳 | 교체 | `.hejo`로 바꾼다 |
| 지니 전환(`GenieView`·`PetGenieWindow`·캡처) | 유지 또는 제거 | REQ-09 AC-03의 측정 결과로 정한다. 공존 금지 |
| `Engine.interrupt`의 '다시 읽어 빠뜨리기' 분기 | 교체 | 중지 대상 표시를 먼저 남기는 한 경로로 바꾼다 |
| `ActivityListView`(끝난 답의 접힌 목록), 펫 `ActivityLine`, S15 설정 | 유지 | 문구만 새 `ActivityText`를 따른다 |
| 픽스처의 완성된 토큰 줄 | 교체 | 조각 저장으로 바꾼다 |
| `MarkdownMetrics.referenceBodySize` 고정 사용 | 유지 + 확장 | 기준값은 그대로 두고 저장된 설정을 곱한다. 두 번째 크기 원본을 만들지 않는다 |
| 창을 화면 안으로 제한하지 않는 경로(`TerminalPanel.constrainFrameRect`의 무제한 반환, `PetTerminalDocking.drag`·`hostFrameChanged`의 무제한 이동, 붙은 동안의 `placePet(constrained: false)`) | 교체 | REQ-15의 제한 계산 한 곳으로 바꾼다. "가장자리에서도 1:1"을 확인하던 기존 시험은 새 기준으로 고친다 |
| 입력창 칩의 시스템 메뉴 세 개(`ComposerView`의 `modelMenu`·`effortMenu`·`permissionMenu`)와 모든 제공자를 한 줄로 늘어놓는 목록, ⌘/의 전체 목록 순환 | 교체 | REQ-16의 선택 창과 `ModelCatalog`로 바꾼다. 옛 메뉴 코드는 남기지 않는다 |
| 입력창의 받는 직원 줄(보낼 수 있을 때), 입력창 `.onDrop`과 입력칸의 파일 끌기 처리 두 경로 | 제거·통합 | REQ-17. 받는 직원 줄은 보낼 수 없을 때만 남기고, 끌어다 놓기는 채팅 칸 한 경로로 합친다 |

## 6. 위험도와 증거 수준

- 전체: 일반. 고위험 요소: REQ-11(동시성), REQ-12(인증 정보 취급). 두 항목은 계획 담당이 코드를 직접 읽고 시험을 다시 돌려 판정한다.
- 필요한 증거 수준: 앱 로직·화면은 2(단위·가짜 서버·실제 창 시험). REQ-09는 실제 창을 띄운 시험 측정 3(가짜 서버, 실제 트랙패드·서버 체감은 수동). 플러그인은 2(가짜 Hermes). REQ-03의 실제 호스트 확인(4)은 설치 뒤 계획 담당·사용자가 한다. REQ-12는 2(로컬 시험 서버)이고 실제 대시보드 호환은 미검증으로 남긴다. UI 스모크(`scripts/ui-smoke/run.sh`)는 임시 Hermes 대시보드를 띄우므로 이번 구현에서는 **실행하지 않는다**(AGENTS.md의 웹앱 실행 금지). 스크립트 글자만 고치고 `bash -n`으로 문법만 확인하며 실행 결과는 미검증으로 남긴다.
- 롤백: 모든 변경은 커밋 되돌리기로 복구된다. 저장 구조·사용자 설정 파일 변경 없음. 새 UserDefaults 키 하나는 지워도 앱이 정상 동작한다.

## 7. 변경 성격

의미 변경(화면 동작 추가·변경)과 버그 수정(REQ-09·11). REQ-10은 검사 결과를 보존하는 리팩토링이며 비교 방법은 `--self-test`의 탐지 종류·줄 수가 전과 같은지다.

## 8. 수락 시험

검사 명령 C1–C8은 [../hejo-v1/handoff.md](../hejo-v1/handoff.md) 8절과 같다(저장소 최상위에서 실행). 시험 코드는 구현 갈래가 쓰고 기대값은 이 문서 2절이 소유한다. 상태는 모두 `명세 확정 / 코드 미작성 / 미실행`.

| AC | 시험(새 파일은 갈래가 만든다) | 종류 |
| --- | --- | --- |
| 01.AC-01·02 | `AppT:Terminal/WorkLineTests.swift`: 배치 계산(글 뒤 6pt, 말줄임 때 경과 시간 유지) | 자동 |
| 02.AC-01–07 | `AppT:Terminal/ComposerLogicTests.swift`·`ControlInventoryMessageTests.swift`·`ChatSettingsEffectTests.swift`·`AppT:Settings/SettingsEffectTests.swift` 문구 갱신 + `WorkLineTests`: 지나간 단계 3개·`이전 N단계`·S15 세 모드·실패 단계·스킬 이름(`context` 있음/없음/` → ` 포함/40자 초과)·연속 두 스킬(AC-07의 입력과 기대 글 그대로) | 자동 |
| 03.AC-01·02 | `plugin/tests/test_tool_progress_mode.py`: 모드 `off` 세션에서 활동 이벤트 발생, 구조 불일치 때 전달 지속·설정 파일 미변경 | 자동 |
| 03.AC-03 | C7 | 자동 |
| 04.AC-01–03 | `AppT:Terminal/ChatBubbleWidthTests.swift`: (계산) 행 내용 폭 408→301, 405→300, 800→592, 1163→860, 2000→860, 카드 하한 360, 행 내용 폭보다 넓어지지 않음. (실제 행) `ViewProbe`로 `MessageRow`를 채팅 칸 448과 900에 그려 같은 긴 글의 말풍선 폭이 계산값과 같고 900에서 높이가 더 낮음을 확인(계산만 맞고 행이 고정 폭인 회귀를 잡는다). 사용자·직원 말풍선 둘 다. + `ChatLayoutHangTests` 유지 | 자동 |
| 05.AC-01 | `CenterMinimumWidthTests` 갱신 + 소스에 CREW 열 없음 | 자동 |
| 06.AC-01–05 | `AppT:Terminal/ProjectPinsTests.swift`: 고정·해제·3개 제한·이동·정렬·게이트 번호 불변·삭제 정리·깨진 저장값 | 자동 |
| 07.AC-01·02 | `ControlInventoryLayoutTests`에 두 버튼의 높이와 세로 위치 비교 추가 | 자동 |
| 08.AC-01–03 | 스타일 상수 시험 + `grep -rn 'buttonStyle(.plain)' apps/macos/HejoApp/Sources` 0건 + 사용자 눈 확인 | 자동 + 수동 |
| 09.AC-01·02 | `HEJO_PET_TIMING=1 swift test --package-path apps/macos/HejoApp --filter PetOpenTimingTests`: 입력 경로 4개 × (열기 10 + 닫기 10)의 `first`·`shown`·`ready`·`gap`. 고치기 전(base_commit)과 후 두 번 실행해 보고서에 표로 기록 | 실행 측정 |
| 09.AC-03·04 | `AppT:Pet/PetTerminalFlowTests.swift`·`PetTerminalDockingTests.swift`·`AppT:Window/PetDockRealWindowTests.swift` 갱신 | 자동 |
| 10.AC-01·02 | C5 + 픽스처 원문을 토큰 패턴으로 검사해 0건임을 `--self-test` 안에서 확인 | 자동 |
| 11.AC-01–03 | `plugin/tests/test_stage6_send.py`: 두 순서 강제 시험 추가, 대상 시험 100회 반복 0실패, C4 | 자동 |
| 12.AC-01–04 | `bash scripts/hermes/gate-read.sh --self-test`(로컬 시험 서버 `fake_hermes_server.py`, Hermes 대시보드 미기동). AC-04에 적은 항목 전부 | 자동 |
| 13.AC-01 | C5, 커밋 뒤 C8 | 자동 |
| 14.AC-01–03 | `AppT:Settings/BodyTextSizeTests.swift`: 네 값·없는 값·잘못된 값의 해석, 저장 키. `AppT:Markdown/`에 크기 15일 때 본문·제목·코드·**표 글자** 크기가 15/13.5배인지 확인 추가, 기본값에서 기존 서식 시험 무변경 통과. **즉시 반영:** 표가 들어 있는 메시지를 이미 그려 둔 화면에서 저장값을 13.5 → 15로 바꾸면 화면을 새로 만들지 않고도 그 메시지의 본문과 표 글자가 15 기준으로 다시 그려진다(창을 다시 열어야만 바뀌는 회귀를 잡는다) | 자동 |
| 15.AC-01–06 | `AppT:Pet/PetTerminalDockingTests.swift`: 오른쪽·왼쪽·위·아래 벽 각각에서 창이 보이는 영역 안에 머물고 펫만 이동, 막히지 않은 방향은 1:1, 되돌아오면 다시 1:1(시작 자리로 돌아오면 창도 시작 자리), 놓은 뒤 펫이 창 머리 위 가장 가까운 자리에 앉음, 다른 화면으로 넘기기, 보이는 영역보다 큰 창, 화면 구성 변경. `AppT:Window/PetDockRealWindowTests.swift`: 실제 창에서 펫을 화면 밖 방향으로 끌어도 창 프레임이 보이는 영역 안. 벽에 닿지 않는 끌기의 1:1 유지. **AC-06 성능:** `HEJO_PET_TIMING=1 swift test --package-path apps/macos/HejoApp --filter PetOpenTimingTests`를 연속 3번 실행해 3번 모두 종료 0(8묶음 각각 표본 10회 완전·시간 초과 0·`first` 중앙값 ≤34·열기 `ready` 중앙값 ≤180·`gap` ≤34가 9회 이상을 시험이 단언). 실패한 실행이 있으면 미충족으로 기록 | 자동 + 실행 측정 |
| 16.AC-01–03·08·09 | `AppT:Terminal/ModelCatalogTests.swift`: AC-02의 예 그대로(최신·이전 분류, 5-10 대 5-9 숫자 비교, 날짜 꼬리 있음/없음, 날짜 꼬리만 있는 쌍, 숫자 없는 ID), 제공자 거르기와 구역 순서, 표시 이름 규칙과 규칙 밖 ID는 그대로, 다른 제공자가 현재일 때, 순환 계산(최신만·이전에서 시작·둘 미만). **통합(`AppT:Terminal/ControlInventoryComposerTests.swift`의 `i6` 갱신, 갈래 MODEL):** 가짜 서버의 모델 목록이 허용 제공자(`anthropic`의 최신 2개 + 이전 1개)일 때 `.cycleModel`이 `PUT /topics/topic_a/agents/atlas/settings`를 **정확히 한 번**, 다음 최신 모델의 `{provider, id}`로 보낸다. 목록이 제외 제공자(`example-provider`) 모델뿐이면 `.cycleModel` 뒤 그 경로의 `PUT`이 **0번**이다 | 자동 |
| 16.AC-04–07 | `AppT:Terminal/ComposerPickerTests.swift`: 선택 창의 줄 구성(구역·체크·`이전 모델 (N)` 접힘과 펼침, 현재가 이전이면 펼쳐 열림), 검색(이름·ID, 대소문자, 이전 모델 포함, 결과 없음), 열 때 목록 다시 읽기와 실패 시 앞 목록 유지, 칩 글자·기호 종류·손쉬운 사용 이름. **키 조작(실제 선택 창이 쓰는 키 처리 진입점을 가짜 서버 하니스에 물려서):** 아래 화살표 두 번 뒤 Return → 강조된 줄의 모델로 `PUT /topics/topic_a/agents/atlas/settings`가 정확히 한 번 나가고 창이 닫힘. 위 화살표는 첫 줄에서 멈춤. Esc → `PUT` 0번이고 창이 닫힘. `이전 모델 (N)` 줄에서 Return → 펼쳐지고 `PUT` 0번. 추론·허용 선택 창도 Return 한 번에 해당 값의 `PUT` 한 번 | 자동 |
| 16.AC-10 | `AppT:Settings/ModelChoiceTests.swift`: 설정 창 직원 탭의 모델 선택이 두 제공자만, 최신·이전 구역으로 나뉨. 고르면 `setModel`이 그 `{provider, id}`로 한 번 호출됨. 현재 모델이 두 제공자 밖일 때 `현재: <ID>` 줄, 두 제공자 모델이 없을 때 안내 줄, Hermes가 모델을 안 줄 때 직접 입력 칸 유지 | 자동 |
| 16.AC-11 | 갈래 MODEL: `ControlInventoryComposerTests`의 `i6`에 있는 기존 단언을 유지한다(진행 중 변경 뒤 `settingsChangedWhileRunning`이 참, 허용 값 변경의 `applied == false` 보존, 추론·허용 순환의 `PUT` 본문). 갈래 PICKER: `ComposerPickerTests`에서 선택 창으로 고른 값이 `applied == false`로 돌아오면 칩에 미적용 표시가 붙고, 진행 중에 고르면 다음 턴 안내가 보임. 계약·플러그인 파일 무변경은 `git diff --stat <기준>..HEAD -- docs/api-contract.md docs/api-examples plugin`이 비어 있음으로 확인(구현 담당) | 자동 |
| 17.AC-01 | 갈래 PICKER: `AppT:Terminal/ComposerPickerTests.swift`에 받는 직원 줄 시험 추가(마지막으로 답함·멘션·담당일 때 줄 없음, 멤버 아님·받는 직원 없음일 때 붉은 안내, 자리표시 문구·손쉬운 사용 이름 유지). `AppT:Terminal/RecipientDisplayTests.swift`는 무변경 통과 | 자동 |
| 17.AC-02·03 | 갈래 INPUT: `AppT:Terminal/ComposerEditCommandTests.swift`. **자동(실제 창을 키 창으로, 키는 `NSApplication.sendEvent` 경로, 시험용 클립보드 주입):** ① 입력칸이 첫 응답자일 때 ⌘V → 시험용 클립보드의 글이 커서 자리에 들어감 ② ⌘A → 전체 선택, 이어 ⌘C → 시험용 클립보드에 그 글 ③ ⌘X → 글이 지워지고 시험용 클립보드에 들어감 ④ ⌘Z → 되돌아옴, ⇧⌘Z → 다시 실행됨 ⑤ 시험용 클립보드에 파일이 있으면 ⌘V가 `attachURLs` 정확히 한 번(글은 안 들어감) ⑥ 시험용 클립보드에 그림만 있으면 ⌘V가 그림 첨부 한 번 ⑦ ⌘↩·⌘/가 여전히 보내기·모델 순환으로 처리되고 글이 바뀌지 않음 ⑧ 입력칸의 오른쪽 클릭 메뉴(`menu(for:)`)에 잘라내기·복사·붙여넣기 항목이 있고 그 항목의 동작을 실행하면 ①·②·③과 같은 결과 ⑨ 같은 창의 일반 글 입력 칸(`NSTextField`)이 첫 응답자일 때 ⌘A가 전체 선택, 글을 친 뒤 ⌘Z가 되돌림(일반 칸은 일반 클립보드를 쓰므로 복사·붙여넣기는 자동으로 하지 않는다) ⑩ 주 메뉴에 여섯 항목과 표준 동작(selector)이 있음 ⑪ 모든 시험 전후로 일반 클립보드의 `changeCount`가 같음. **수동(판정 뒤 사용자 확인표에 그대로 넣는다):** ⓐ 말풍선의 글 일부를 끌어 선택하고 ⌘C → 다른 앱에 붙여넣어 같은 글인지 ⓑ 설정 창 연결 주소 칸에서 ⌘C·⌘V ⓒ 입력칸 오른쪽 클릭 → 붙여넣기 ⓓ 화면 캡처를 복사한 뒤 입력칸에서 ⌘V → 첨부 칩이 생기는지 | 자동 + 수동 |
| 17.AC-04·05 | 갈래 INPUT: `AppT:Terminal/ChatDropTests.swift`: 파일 2개를 놓으면 `attachURLs`가 한 번, 두 파일로 불림. 폴더는 거절과 안내. 보관된 주제는 받지 않음. 한도 초과는 기존 오류 표시. 글 끌어다 놓기는 입력칸에 글로. 실제 창에서 끌기 정보를 흉내 내 메시지 목록 위와 입력창 위 양쪽에서 받는지, 놓기 한 번에 호출이 한 번인지 확인(동작하지 않던 원인의 재현 시험 포함) | 자동 |
| 12.AC-01 정정 | 갈래 GATEFIX: `bash scripts/hermes/gate-read.sh --self-test`에서 `/projects/<id>` GET이 성공하고(가짜 서버 응답의 `customer_channel` 포함), `/projects/<id>/customer-channel`은 허용 목록 밖으로 거절되며 서버에 요청이 가지 않음. 나머지 23항목은 그대로 통과 | 자동 |
| 전체 | C1–C7(커밋 전), 마지막 커밋(보고서 커밋 포함) 뒤 깨끗한 작업 트리에서 C1–C8. UI 스모크는 실행하지 않는다(6절) | 자동 |

사용자 수동 확인(판정 뒤 안내): 버튼 올림·누름 느낌, 펫 열기·닫기 체감(실제 세 손가락 탭 포함), 끌어다 놓기, 실제 직원 답에서 도구·스킬 진행 줄, 본문 글자 크기, 그리고 next-tasks 7의 다섯 가지(한글 입력, 알림 권한, 로그인 항목, 전역 단축키, 다크·라이트 모양).

## 9. 작업 범위와 갈래

병렬 갈래: 있음(6개: CHAT·BOARD·PET·PLUGIN·FONT·SCRIPTS). 상태 블록의 `branches`가 공식 원본이다. 경로는 저장소 기준이다. 갈래는 최대 6개라서, 파일이 겹치지 않고 둘 다 플러그인인 진행 모드 보장(03)과 중지 경합(11)을 PLUGIN 한 갈래로 묶고 그 자리에 FONT를 넣었다.

**먼저(구현 담당, 공유 파일):** `apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/HejoButtonStyle.swift`를 REQ-08 설계대로 만들고 C3을 통과시킨 뒤 갈래를 시작한다. 계약 문단(REQ-03 AC-03)은 `contract:` 커밋으로 `docs/api-contract.md`만 고친다.

| 갈래 | 요구 | 담당 파일 | 선행 | 난이도 | 완료 조건 |
| --- | --- | --- | --- | --- | --- |
| CHAT | 01·02·04, 08(자기 파일) | `App:Terminal/Views/{ChatView,ActivityViews,ComposerView,CustomerCardViews,CustomerChannelCard}.swift`, `App:Terminal/Header/`, `App:Terminal/Logic/{ActivityText,BubbleMetrics}.swift`, `App:Settings/Logic/ChatPreferences.swift`, `AppT:Terminal/{WorkLineTests,ChatBubbleWidthTests,ComposerLogicTests,ControlInventoryMessageTests,ChatSettingsEffectTests,ChatLayoutHangTests}.swift`, `AppT:Settings/SettingsEffectTests.swift`, `AppT:Header/` | 없음 | 어려움 | 8절의 01·02·04 시험과 C3·C6 통과 |
| BOARD | 05·06·07, 08(자기 파일) | `App:Terminal/Views/{GatesView,CenterView,Components,TerminalRootView,CrewManagerPopover,OverlayHost,RunwayView}.swift`, `App:Terminal/Logic/{CenterMetrics,ProjectPins}.swift`, `App:Terminal/Model/`, `AppT:Terminal/{ProjectPinsTests,CenterMinimumWidthTests,ControlInventoryTests,ControlInventoryLayoutTests,NewProjectCrewTests}.swift` | 없음 | 어려움 | 8절의 05·06·07 시험과 C3·C6 통과 |
| PET | 09·15, 08(AC-02) | `App:Pet/`, `App:Terminal/Window/`, `App:App/`, `AppT:Pet/`, `AppT:Window/`, `AppT:App/` | 없음 | 어려움 | 8절의 09 측정·시험, 15 시험과 C3·C6 통과 |
| PLUGIN | 03(코드)·11 | `plugin/hejo_app/adapter.py`, `plugin/hejo_app/gateway_frames.py`, `plugin/hejo_app/engine.py`, `plugin/tests/test_tool_progress_mode.py`, `plugin/tests/test_gateway_frames.py`, `plugin/tests/test_stage6_send.py`, `plugin/tests/fake_hermes.py`, `plugin/tests/harness.py`, `plugin/tests/stage6_util.py` | 없음 | 어려움 | 8절의 03·11 시험(100회 0실패)과 C4 통과. 두 요구는 서로 다른 파일이라 따로 커밋한다 |
| FONT | 14, 08(자기 파일) | `App:Terminal/Markdown/`, `App:Settings/Views/`, `App:Settings/Model/`, `App:Settings/Logic/BodyTextSize.swift`, `AppT:Markdown/`, `AppT:Settings/BodyTextSizeTests.swift`, `AppT:Settings/SettingsSupportTests.swift` | 없음 | 보통 | 8절의 14 시험과 C3·C6 통과. 설정 창의 `.buttonStyle(.plain)`도 공유 스타일로 바꾼다 |
| SCRIPTS | 10·12 | `scripts/check-private.sh`, `scripts/fixtures/`, `scripts/hermes/` | 없음 | 보통 | 8절의 10·12 시험과 C5 통과 |

- 공유 파일(구현 담당만): `HejoButtonStyle.swift`, `docs/`, `scripts/ui-smoke/`(바뀐 글자·열에 맞춘 스모크 글자 갱신, 실행하지 않음), `README.md`·`plugin/README.md`(필요할 때).
- 동시에 시작하는 묶음: 6개 전부(공유 스타일 파일을 만든 직후). 가장 긴 선행 사슬: 1(선행 없음).
- 갈래끼리의 약속: CHAT은 `Terminal/Model/`을 고치지 않는다(필요한 값은 이미 있는 공개 속성으로 읽는다). BOARD는 `ChatView`를 고치지 않는다. 다른 갈래의 파일을 고쳐야 하면 멈추고 구현 담당에게 알린다.
- 같은 폴더에서 동시에 빌드하므로, 갈래는 자기 시험만 골라 돌리고(`swift test --filter`, `pytest <파일>`) 전체 검사 C1–C7은 구현 담당이 통합 뒤에 돌린다.
- 금지: 실제 `~/.hermes`·실제 프로필·실제 서버·`/Applications`의 앱 접근과 변경, `hermes` 명령과 Hermes 대시보드 실행(임시 홈이어도 하지 않는다. `e2e-*.sh`·`ui-smoke/run.sh` 실행 포함), `git push`, 스키마 버전 변경, 이번 범위 밖 계약 변경, `.private-patterns` 열람, 수락 기준 완화.
- 마무리(구현 담당): 통합 → C1–C7 → 계획 문서 포함 커밋(REQ-13) → `docs/changes/hejo-v1-1/impl-report.md` 작성(REQ별 근거, REQ-09 측정 전·후 표, 도달 증거 수준, 미검증 범위, `subagentRuns`) → 보고서 커밋 직전에 C5 → 보고서 커밋 → **그 마지막 커밋에서** 깨끗한 작업 트리로 C1–C8(로그 첫 줄에 `git rev-parse HEAD`). 이 마지막 커밋이 푸시 대상이자 개인정보 검사 대상이다. 보고서에는 자기 커밋의 C8 결과를 적을 수 없으므로 그 해시·종료 코드·로그 경로는 `result`에 적는다. 임시 폴더는 실행이 끝나면 지운다.

### 9-2. 후속 갈래 (REQ-HV11-15·16·17과 REQ-12 정정, 1차 갈래가 끝난 뒤 시작)

1차의 CHAT 갈래가 `ComposerView.swift`를, FONT 갈래가 설정 창 파일을 고치고 있으므로 같은 파일을 동시에 바꾸지 않게 **1차 결과가 나온 뒤** 시작한다. 상태 블록의 `branches`가 공식 원본이다.

| 갈래 | 요구 | 담당 파일 | 선행 | 난이도 | 완료 조건 |
| --- | --- | --- | --- | --- | --- |
| MODEL | 16(AC-01–03·08·09, AC-11의 통합 시험) | `App:Terminal/Logic/ModelCatalog.swift`, `App:Terminal/Logic/SettingsCycle.swift`, `App:Terminal/Model/`, `AppT:Terminal/ModelCatalogTests.swift`, `AppT:Terminal/ControlInventoryComposerTests.swift` | 없음 | 보통 | 8절 16의 첫 행과 AC-11 행(MODEL 몫) 시험, C3·C6 통과. ⌘/ 통합 시험(`i6`)을 이 갈래가 새 동작에 맞게 고치므로 MODEL만 끝난 상태에서 C6 전체가 통과한다 |
| PICKER | 16(AC-04–07, AC-11의 화면 시험), 17(AC-01, AC-05의 입력창 `.onDrop` 제거) | `App:Terminal/Views/ComposerView.swift`, `App:Terminal/Views/ComposerPickers.swift`, `App:Terminal/Views/ProviderGlyph.swift`, `AppT:Terminal/ComposerPickerTests.swift` | MODEL | 어려움 | 8절 16의 둘째 행과 AC-11 행(PICKER 몫), 17.AC-01 시험, C3·C6 통과. `ControlInventoryComposerTests.swift`는 MODEL 담당이라 고치지 않는다. 화면 변경으로 그 파일의 시험이 깨지면 멈추고 구현 담당에게 알린다 |
| AGENTSET | 16(AC-10) | `App:Settings/Views/`, `App:Settings/Model/`, `AppT:Settings/ModelChoiceTests.swift` | MODEL | 보통 | 8절 16의 AC-10 행 시험과 C3·C6 통과. 고용 양식은 고치지 않는다 |
| INPUT | 17(AC-02–05) | `App:Terminal/Views/ComposerTextView.swift`, `App:Terminal/Views/ChatView.swift`, `App:Terminal/Views/ChatDropZone.swift`, `App:App/`, `AppT:Terminal/ComposerEditCommandTests.swift`, `AppT:Terminal/ChatDropTests.swift`, `AppT:App/` | 없음 | 보통 | 8절 17의 둘째·셋째 행 시험과 C3·C6 통과. `ComposerView.swift`는 PICKER 담당이라 고치지 않는다(입력창의 옛 `.onDrop` 제거는 PICKER가 한다. 그 전까지 놓기가 두 번 처리되지 않게 채팅 칸 처리에서 한 번만 받도록 만든다) |
| WINDOW | 15(전부) | `App:Pet/`, `App:Terminal/Window/`, `AppT:Pet/`, `AppT:Window/PetDockRealWindowTests.swift`, `AppT:Window/PetOpenTimingTests.swift`, `AppT:Window/TerminalWindowMinimumTests.swift` | 없음 | 어려움 | 8절 15행 시험과 C3·C6 통과. `PetOpenTimingTests`를 스스로 판정하는 시험으로 고치고(REQ-15 AC-06의 판정 방법) 연속 3번 실행의 결과 3개를 모두 보고서에 표로 적는다(실패한 실행 포함). 3번 모두 통과가 아니면 AC-06 미충족으로 보고한다. 1차에서 이 요구는 구현 담당에게 전달되지 않아 구현되지 않았다(1차 검토 V-1) |
| GATEFIX | 12(AC-01 정정) | `scripts/hermes/` | 없음 | 단순 | 8절 "12.AC-01 정정" 행 시험과 C5 통과 |

- 동시에 시작하는 묶음: MODEL·INPUT·WINDOW·GATEFIX 네 갈래가 동시에 시작하고, MODEL이 끝나면 PICKER와 AGENTSET이 동시에 시작한다(나머지는 그와 무관하게 계속). 가장 긴 선행 사슬: 2(MODEL → PICKER). 화면 두 갈래가 모두 `ModelCatalog`의 실제 타입을 써야 해서 MODEL을 선행으로 뒀다. 나머지는 파일이 겹치지 않아 선행이 없다(INPUT은 `App:App/`과 채팅 칸, WINDOW는 `App:Pet/`과 `App:Terminal/Window/`).
- 공유 파일(구현 담당만): `docs/`, `scripts/ui-smoke/`(칩 글자가 바뀐 부분, 실행하지 않음).
- 금지와 마무리 순서는 9절과 같다(대시보드 미기동, 마지막 커밋에서 C1–C8, `impl-report.md`에 REQ-16 절 추가).

## 10. 가정·미확정

- `[제안값]` 말풍선 비율 0.74·상한 860, 펫 지연 34ms·180ms, 버튼 효과 수치, 버튼 글자의 대소문자, 본문 글자 크기 네 값. 사용자가 다른 값을 주면 상수만 바꾼다. 착수를 막지 않는다.
- `[제안]` REQ-16의 Codex 기호 모양(`>_`), 선택 창 보조 글(모델 ID·문맥 한도), 계열 분류 규칙. 실제 Hermes 목록에서 분류가 어색한 모델이 보이면 규칙을 고친다(로직 한 곳). 착수를 막지 않는다.
- `[가정]` 드래그로 순서를 바꾸는 대상은 고정된 프로젝트끼리다(메모의 "최대 3개까지 고정 … 순서도 바꿀 수 있게"를 이렇게 읽었다). 틀리면 고정되지 않은 프로젝트의 순서 저장이 추가로 필요하다(BOARD 갈래 안의 변경).
- `[미확인]` 실제 호스트의 `display.tool_progress` 값. REQ-03이 값과 무관하게 동작하게 하므로 착수를 막지 않는다.
- `[미확정]` 짐 시안 선택과 업무량 기준(2차). 이번 구현을 막지 않는다. 그 밖에 진행 여부가 열린 항목은 없다.
- `[미검증으로 남는 것]` UI 스모크 실행, 실제 대시보드에서의 `gate-read.sh`, 실제 호스트의 도구 진행 이벤트. AGENTS.md의 웹앱 실행 금지가 임시 홈의 격리 실행까지 막는지는 문장이 모호하고 기존 `e2e-gate.sh`·`ui-smoke/run.sh`는 격리 대시보드를 띄운다. 이번 작업은 안전한 쪽(실행하지 않음)으로 정했다. 사용자가 격리 실행을 명시적으로 허용하면 보완 지시로 실행한다.

## 11. 사용자 확인

범위·순서·시안 방식은 2026-12-11 질문으로 확인했다. 수락 기준과 제안값은 이 계획의 화면 승인으로 확인받는다.

## [인계 전 점검]

- 현재 코드가 base_commit과 같은가: 같다(계획 담당 폴더 `HEAD` = `013ef61`, 제품 코드 수정 없음) `[확인]`.
- G1(요구·범위·AC) 충족, G2(현황 근거 경로 기재, 기존 경로 판정 5절) 충족, G3(AC ↔ 시험 8절, 사전 독립 검토는 사용자가 화면에서 정하는 계획 검증을 따른다), G4(위험·롤백 6절, 갈래 9절) 충족.
