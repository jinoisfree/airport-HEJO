# 프로젝트 새 답 표시와 안내판 정리 · 계획

## 0. 기준

- base_commit `ae8980df8b37f98ff21591a72808ba9155097b99` (브랜치 `hejo/webapp`. 처음 계획의 기준 `d60c05d` 뒤로 다른 작업의 `contract:` 커밋 1건이 더해졌고 바뀐 파일은 `docs/api-contract.md`뿐이다. 이 작업 담당 파일은 두 기준에서 같다)
- 작성일 2026-12-21 · 진행 방식: 병렬개발 · 계획 검증 1차 BLOCKED 보완본([plan-review.md](plan-review.md))
- 위험도: **일반**(기능 추가이고 `ReplyReadTracker`·`InstagramActivity`·`TerminalModel`·`GateBox`의 인터페이스가 바뀐다. 계약·저장 형식·권한·영구 데이터는 무변경이고 되돌리기는 커밋 되돌림 하나다) · 증거 수준: 단위 시험 + 모델 통합 시험(임시 환경)
- 모든 경로는 `apps/macos/HejoApp/` 기준이다.
- 같은 작업 폴더에 다른 작업(`docs/changes/5f2fca58-…`, 모델 목록)의 미커밋 변경이 있다: `Settings/Model/AgentModelChoice.swift`, `Terminal/Logic/ModelCatalog.swift`, 시험 `ModelChoiceTests.swift`·`ComposerPickerTests.swift`·`ModelCatalogTests.swift`, `plugin/hejo_app/adapter.py`, `plugin/tests/test_hermes_gateway.py`. 이 작업의 담당 파일과 겹치지 않는다. 건드리지 않고 커밋에도 넣지 않는다(커밋은 담당 경로만 지정해 `git add`). 착수 직전에 `git status`로 목록을 다시 확인한다.

## 1. 목표 (사용자 요청)

1. 직원의 새 답이 오면 가운데 주제 줄뿐 아니라 왼쪽 GATES의 프로젝트 박스에도 표시한다. 프로젝트가 어떤 상태든 새 답이 있음을 알아볼 수 있어야 한다.
2. 가운데 출발 안내판의 ALERT 칸을 없앤다(STATUS와 중복).
3. FLIGHT 칸을 글자판(FlapTiles) 대신 일반 글자로 그린다.
4. 가운데 안내판에서 BOARDING은 초록(`0x5FE0A0`), ARRIVED는 파랑(`0x75BAFF`)으로 맞바꾼다. 프로젝트 박스의 새 답 표시도 같은 파랑이다.

계약 근거: `docs/api-contract.md` 6절 고객 채널 "안 읽음·알림은 … 클라이언트가 판단한다(서버는 안 읽음을 저장하지 않는다)". 계약 변경 없음. 시안 `design-drafts/hejo-mockup-v23.html`은 고치지 않는다.

## 2. 현재 동작 [확인]

- 안 읽음은 `ReplyReadTracker`(주제 id → 순번)와 `InstagramActivity`(주제 id → 항목)가 메모리에만 둔다. 둘 다 프로젝트를 모른다.
- `TerminalModel.handle`의 `.messageCompleted`가 모든 프로젝트의 주제에 대해 `replyReads.observe`를 부른다. 프로젝트 id는 `takeoff.knownProject[topicID]`(topic.updated·목록 스냅숏에서 채워짐) 등으로 알 수 있다.
- 읽음: 답은 `replyDisplayed`(고른 주제에 답이 실제로 보일 때), 인스타는 `selectTopic(markRead:)`.
- 재연결·서버 바꿈 때 두 추적기를 새로 만든다(`TerminalModel.swift` 742~743줄). 주제 삭제 때 `remove(topicID:)`(3012줄 부근).
- `GateBox`는 `project.status` 글자판만 그린다(`GatesView.swift` 147줄 부근).
- `DepartureRow`는 `BoardColumns`(flight·subject·alert·status)로 그리고 ALERT는 `BoardAlertText`, FLIGHT는 `FlapTiles`다.
- `BoardDisplayKind.boardInk`: arrived = `boardGreen`, boarding = `0x75BAFF`.
- `CenterMetrics`: 66 + 90 + 64 + 108 + 간격 8×3 + 여백 8 = 줄 최소 360, 가운데 최소 424. 안내판 머리(DEPARTURES + 필터)가 약 370을 요구하므로 최소 너비는 줄일 수 없다.

## 3. 갈래 사이 고정 사항

- `TerminalPalette.boardBlue = Color(hex: 0x75BAFF)`: 공유 파일. 통합 담당이 하위 에이전트를 만들기 전에 추가한다. 두 갈래는 이 이름을 그대로 쓴다.
- 두 갈래는 서로의 타입·함수를 부르지 않는다.

## 4. 갈래 A · 프로젝트 박스 안 읽은 답 표시

### 4.1 표시 규칙 (프로젝트 전체 기준)

"안 읽음 있음" = 그 프로젝트에 속한 주제 중 안 읽은 직원 답 또는 안 읽은 인스타 메시지가 하나 이상.

| 프로젝트 상태(서버) | 안 읽음 없음 | 안 읽음 있음 |
| --- | --- | --- |
| DEPARTED · OPEN | 서버 상태 글자판 | 글자판 `ARRIVED`, 잉크 파랑(`boardBlue`). 점 없음 |
| HOLDING · PAGING · BOARDING · DELAYED | 서버 상태 글자판 | 서버 상태 글자판 그대로 + 글자판 바로 왼쪽에 파란 점(지름 7, `boardBlue`) |

- 이유: 사용자 손이 필요하거나(HOLDING·PAGING), 일하는 중이거나(BOARDING), 오류(DELAYED)인 상태는 새 답보다 급한 정보라 가리지 않는다. 그래도 새 답은 점으로 항상 보인다. 쉬는 상태에서는 글자판 자체가 ARRIVED가 되므로 점을 겹쳐 두지 않는다(같은 뜻의 표시를 둘 두지 않는다).
- 원상 복귀: 그 프로젝트의 안 읽은 주제가 0이 되는 순간 점·ARRIVED가 사라지고 서버 상태 글자판만 남는다. 두 주제 중 하나만 읽으면 유지된다.
- 접근성 라벨: 안 읽음이 있으면 상태와 무관하게 끝에 `, 읽지 않은 답`.

### 4.2 집계 설계

대안과 선택:

| 대안 | 내용 | 판단 |
| --- | --- | --- |
| (가) 추적기가 주제의 프로젝트 id를 함께 기억 | `ReplyReadTracker`·`InstagramActivity`가 주제별 프로젝트 id 사본을 두고 프로젝트별 판정을 답한다 | **선택.** 안 읽음의 수명·삭제와 같은 자리에서 함께 관리되어 어긋날 일이 없다 |
| (나) 모델이 물을 때마다 `takeoff.knownProject`로 계산 | 추적기는 그대로, 모델이 안 읽은 주제 id를 이륙 추적기의 표로 프로젝트에 잇는다 | 기각. 이륙 추적기는 수명·삭제 규칙이 다른 타입이고 표가 비공개 구현이라 책임이 섞인다 |
| (다) 서버가 프로젝트별 안 읽음 수를 준다 | 계약에 필드 추가 | 기각. 계약은 서버가 안 읽음을 저장하지 않는다고 정한다. 계약 변경이 필요하다 |

프로젝트 연결 정보:

- **원본:** 서버가 준 `Topic.projectID`(topic.updated 이벤트, 주제 목록). 추적기의 값은 그 사본이다.
- **쓰는 곳:** `TerminalModel`만 추적기에 넘긴다. ① `.messageCompleted`에서 `observe(message, projectID:)`(찾는 순서 `takeoff.knownProject` → `topics.items` → `arrivalTopics` → `pending.projectID(forTopic:)`), ② `.topicUpdated`에서 `noteProject`, ③ `topicsChanged`에서 목록의 주제마다 `noteProject`. 인스타는 `instagram.observe(topic:…)`가 받은 `topic.projectID`를 그대로 담는다.
- **프로젝트를 모를 때:** 안 읽음은 주제 기준으로 그대로 기록하고 프로젝트 표시만 하지 않는다(틀린 프로젝트에 표시하지 않는다). ②·③으로 프로젝트를 알게 되면 그때 표시된다.
- **수명:** 세션 메모리뿐이다. 디스크·UserDefaults에 쓰지 않는다. 재연결·서버 바꿈 때 기존 코드가 두 추적기를 새로 만들므로 프로젝트 사본도 함께 사라진다(주제 줄의 안 읽음과 같은 동작. 바꾸지 않는다).
- **삭제:** 주제 삭제는 기존 `remove(topicID:)`가 프로젝트 사본까지 지운다. 프로젝트 삭제는 그 박스가 목록에서 사라지고 id가 다시 쓰이지 않으므로 남은 사본은 어디에도 보이지 않으며 다음 재연결 때 사라진다(따로 지우지 않는다).
- **재연결(프로젝트 값이 바뀜):** `noteProject`는 마지막 값으로 덮어쓴다.
- **복구:** 영구 상태가 없으므로 문제가 있으면 커밋을 되돌리면 끝난다. 앱을 다시 켜면 표시는 비어서 시작한다.

### 4.3 파일별 변경

- `Logic/ReplyReadTracker.swift`
  - `mutating func observe(_ message: Message, projectID: String?)` (nil이면 이미 아는 값을 유지)
  - `mutating func noteProject(topicID: String, projectID: String)`
  - `func hasUnreadReply(projectID: String) -> Bool`
  - `remove(topicID:)`는 프로젝트 사본도 지운다.
- `Logic/InstagramActivity.swift`: 항목에 `topic.projectID`를 담고 `func hasUnread(projectID: String) -> Bool`을 더한다.
- `Logic/GatePresentation.swift`(새 파일, SwiftUI 없는 순수 타입): `init(status: ProjectStatus, hasUnread: Bool)` → `word: String`, `isArrived: Bool`, `showsUnreadDot: Bool`, `hasUnread: Bool`. 4.1 표 그대로.
- `Model/TerminalModel.swift`: `func hasUnread(projectID: String) -> Bool`(답 또는 인스타), 4.2의 쓰는 곳 ①②③.
- `Views/GatesView.swift`
  - `extension GatePresentation { var ink: Color; static var unreadInk: Color }`: `isArrived`면 `TerminalPalette.boardBlue`, 아니면 기존 `TerminalPalette.tileInk(StatusTone(status))`. `unreadInk`는 `boardBlue`.
  - `GateBox`에 `var hasUnread = false`. 글자판은 `word`·`ink`, `showsUnreadDot`이면 글자판 왼쪽에 점, 접근성 라벨.
  - 목록에서 `model.hasUnread(projectID:)`를 넘긴다.
- 시험
  - `ReplyReadTrackerTests`(보강): 프로젝트별 판정, 같은 프로젝트 두 주제 중 하나만 읽으면 유지·마지막을 읽으면 해제, 프로젝트를 나중에 알게 되는 경우, 주제 삭제 시 정리, 다른 프로젝트에 새지 않음.
  - `InstagramActivityTests`(보강): 도착 → 그 프로젝트 안 읽음, `markRead` → 해제, `remove` → 해제.
  - `GatePresentationTests`(새 파일): 프로젝트 상태 6종 × 안 읽음 유무의 `word`·`isArrived`·`showsUnreadDot`, 색: ARRIVED의 `ink == Color(hex: 0x75BAFF, opacity: 1)`, `unreadInk == Color(hex: 0x75BAFF, opacity: 1)`, 안 읽음 없는 BOARDING의 `ink == Color(hex: 0x5FE0A0, opacity: 1)`(기존 색 유지).
  - `ProjectUnreadTests`(새 파일, `TerminalHarness`·`Fixture`): 보고 있지 않은 프로젝트 주제의 완료 이벤트 → 그 프로젝트만 `hasUnread`, 그 주제를 열어 답이 보이면 해제, 프로젝트가 BOARDING인 혼합 상태에서 `hasUnread`가 참이고 `GatePresentation`이 BOARDING + 점, 인스타 도착 주제 → 프로젝트 `hasUnread` → 주제를 고르면 해제.

## 5. 갈래 B · 안내판 ALERT 제거, FLIGHT 일반 글자, 색 맞바꿈

- `Views/CenterView.swift`: `BoardColumns`에서 alert 칸 제거(3칸), 머리줄 `ALERT` 제거. `DepartureRow`의 FLIGHT는 `Text(BoardText.flightText(flightNo:))`, `.font(.mono(12, .medium))`, 한 줄, 지난 주제는 `boardDim` 그 밖은 `boardFlightInk`. `rowLabel`(접근성)은 `display.alert`를 계속 쓴다.
- `Views/BoardAlertText.swift`: 삭제(`BoardAlertText`·`BoardAlertPulse` 사용처 없음).
- `Views/BoardStatusTiles.swift`: `boardInk`의 `.boarding` → `TerminalPalette.boardGreen`, `.arrived` → `TerminalPalette.boardBlue`. ALERT를 말하는 주석 정리.
- `Logic/CenterMetrics.swift`: `alertColumn` 제거, `topicColumnMinimum` 90 → 162(ALERT 64 + 간격 8을 주제가 가져간다), `boardRowMinimum` = 66 + 162 + 108 + 8×2 + 8 = 360(변함없음). `boardMinimum` 384, `minimumWidth` 424 그대로. 주석 갱신.
- `Logic/BoardPresentation.swift`: `alert`는 접근성 문구로 남는다(주석만 필요하면 갱신).
- 시험: `CenterMinimumWidthTests`(주제 최소 162, ALERT·`BoardAlertText` 측정 제거, FLIGHT 글자 너비가 `flightColumn` 안, 줄 최소 식 3칸), `BoardMotionTests`(`BoardAlertPulse` 시험 삭제, 색 기대값 arrived `0x75BAFF`·boarding `0x5FE0A0`), `InstagramBoardTests`·`BoardPresentationTests`는 깨지면 맞춘다. `DepartureRow` 구역 소스에 `FlapTiles(`와 `BoardAlertText`가 없고 `DeparturesBoard` 머리줄에 `"ALERT"`가 없음을 확인하는 시험 한 건을 더한다.

## 6. 수락 기준과 검사

| AC | 기준 | 검사 |
| --- | --- | --- |
| AC-1 | 안 읽은 답(또는 인스타 메시지)이 있는 주제가 있는 프로젝트의 박스가 4.1 표대로 보인다: DEPARTED·OPEN이면 ARRIVED, 그 밖이면 서버 상태 + 점. 보고 있지 않은 프로젝트도 같다 | `GatePresentationTests`(12조합), `ProjectUnreadTests`(다른 프로젝트·혼합 상태·인스타) |
| AC-2 | 읽으면 꺼진다: 같은 프로젝트 두 주제 중 하나만 읽으면 유지, 마지막을 읽으면 서버 상태로 복귀. 주제 삭제도 같다 | `ReplyReadTrackerTests`, `InstagramActivityTests`, `ProjectUnreadTests` |
| AC-3 | 프로젝트 박스의 ARRIVED 잉크와 점이 `0x75BAFF`다 | `GatePresentationTests`의 색 대조(독립 기대값) |
| AC-4 | 가운데 안내판에 ALERT 머리와 줄 글자가 없고 최소 너비 424에서 넘치지 않는다 | `CenterMinimumWidthTests`, 소스 확인 시험 |
| AC-5 | FLIGHT가 일반 글자다(글자판 아님) | 소스 확인 시험, `CenterMinimumWidthTests`의 FLIGHT 너비 |
| AC-6 | 안내판 BOARDING `0x5FE0A0`, ARRIVED `0x75BAFF` | `BoardMotionTests` |
| AC-7 | 전체 시험과 개인정보 검사 통과 | `swift build`, `swift test`(apps/macos/HejoApp), `bash scripts/check-private.sh`(저장소 최상위) |

실제 화면의 눈 확인(점 위치·글자 모양)은 자동 시험 밖이다. 통합 담당은 실행하지 못하면 `[미실행]`으로 보고한다.

## 7. 범위 밖

- 간편 창(`LightHeader`)의 프로젝트 목록, 플러그인, 계약, 시안.
- GATES·대화 머리줄의 BOARDING(이미 초록), `RunLine`의 초록 진행선.
- 재연결 뒤 안 읽음 유지(지금도 주제 줄에서 유지하지 않는다).

## 8. 통합 순서

1. 통합 담당이 `git status`로 비담당 변경 목록을 다시 확인하고 `TerminalPalette.boardBlue`를 추가한다.
2. 갈래 A·B 동시 구현.
3. 통합 담당이 전체 빌드·시험·개인정보 검사 후 담당 경로만 커밋한다.
