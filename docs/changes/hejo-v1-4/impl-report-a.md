# hejo-v1-4 구현 보고: 갈래 A(macOS 앱 '내 답 필요' 집계)

- 배정: 작업 717fd906-8649-4e04-a421-935192f80435 · 세대 1 · 갈래 A · 전달 0049ec9d-2d69-4943-87d4-ac4ec77d5036
- 시작 시점: `git rev-parse HEAD` = `fb04ac418724ac7a07975e71a9b639ccaec548ce`(브랜치 `hejo/v1`, 계약 커밋 반영됨). 작업 트리에는 갈래 K 보고서(`impl-report-k.md`, 추적 안 됨)와 동시에 일하는 갈래 P의 `plugin/` 변경이 있었다. A는 `plugin/`을 건드리지 않았다.
- 커밋·스테이징은 하지 않았다(지휘 대화가 `feat(app):` 커밋을 만든다).

## 1. 바꾼 파일

| 파일 | 내용 |
| --- | --- |
| `apps/macos/HejoCore/Sources/HejoCore/Models/Resources.swift` | `CardTopic`(JSON `project_id`·`topic_id`·`created_at`) 추가. `PendingList.cardTopics`(JSON `card_topics`) 추가, 디코드는 `decodeIfPresent ?? []`(옛 플러그인, AC-12), 인코드는 항상 키를 낸다(예시 재인코드 일치) |
| `apps/macos/HejoCore/Sources/HejoCore/Events/PendingBoard.swift` | `cardTopics`(읽기 전용, 항상 (`createdAt`, `topicID`) 오름차순, 주제당 하나), `init(items:truncated:cardTopics:)`(기본 `[]`, 넣을 때 정렬·중복 제거), `init(list:)`가 `cardTopics`를 받음, `topicIDsNeedingAnswer` = 대기 항목 주제(처음 나온 순서) 다음 카드 대기 주제(중복 건너뜀), `apply(.topicUpdated)`(AC-11), `projectID(forTopic:)`(이동 대상의 프로젝트) |
| `apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/AttentionNavigator.swift` | `targets(from:)`가 `topicIDsNeedingAnswer` 순서를 그대로 쓰고 프로젝트는 `PendingBoard.projectID(forTopic:)`(대기 항목 우선, 없으면 `CardTopic.projectID`) |
| `apps/macos/HejoApp/Sources/HejoApp/Pet/Logic/PetSignals.swift` | `PetSnapshot.cardTopicIDs: [String]` 추가, `attentionCount` = `pending`의 주제와 `cardTopicIDs`의 서로 다른 수. `PetSignals.asked`는 그대로(`pending`만 봄, AC-13) |
| `apps/macos/HejoApp/Sources/HejoApp/Pet/Logic/PetStateSource.swift` | `petSnapshot`이 `cardTopicIDs = pending.cardTopics.map(\.topicID)`를 채움 |
| `apps/macos/HejoCore/Tests/HejoCoreTests/CardHoldingTests.swift`(새 파일) | T-C1~C3 |
| `apps/macos/HejoCore/Tests/HejoCoreTests/ModelAndReducerTests.swift` | 기존 시험 `fromPendingList` 기대값 갱신(5절) |
| `apps/macos/HejoApp/Tests/HejoAppTests/Terminal/AttentionNavigatorTests.swift` | T-A1 추가 |
| `apps/macos/HejoApp/Tests/HejoAppTests/Pet/PetSignalsTests.swift` | T-A2 추가 |
| `apps/macos/HejoApp/Tests/HejoAppTests/Terminal/CardHoldingFlowTests.swift`(새 파일) | T-A3 |

화면 뷰(`Terminal/Views`, `Pet/Views`)와 `TerminalModel.swift`는 고치지 않았다.

## 2. 설계 요점

- **집계 한 곳.** '내 답 필요'의 주제 목록은 `PendingBoard.topicIDsNeedingAnswer` 하나에서 만든다. 위쪽 막대(`TerminalModel.attentionCount` = `pending.needsAnswerCount`)와 이동(`AttentionNavigator.targets`)은 이 값만 읽는다. 펫 숫자 배지는 인계서 4절이 정한 대로 `PetSnapshot`의 `pending`·`cardTopicIDs`(둘 다 같은 보드에서 뽑은 사본)의 합집합 수이고, 판정(무엇이 카드 대기인가)은 다시 하지 않는다.
- **순서 불변식.** `cardTopics`는 넣을 때마다 (`createdAt`, `topicID`) 순서 자리에 끼운다(끝에 붙이지 않는다). 이미 같은 주제가 있으면 그대로 둔다. 초기화(`init`, `init(list:)`)도 같은 삽입을 거치므로 서버가 준 순서와 이벤트로 이어 간 순서가 같다(T-C3 (사), T-A3). 비교는 Swift `String`의 `<`이고, 계약의 ts 문자열과 id(ASCII)에서는 계약의 "문자열 오름차순"과 같다.
- **`topic.updated` 반영(AC-11).** `!archived && status == .holding && pendingCount == 0`이면 넣고, 그 밖이면 그 주제를 뺀다. 허락·질문 대기가 함께 있는 주제(`pendingCount > 0`)는 빠지지만 `items`로 이미 세므로 N은 같다(계약 8절).
- **`TerminalModel` 확인.** `handle(_:)`가 모든 이벤트를 먼저 `pending.apply(event)`에 넘기고, 연결·재연결(`beginSession`)과 커서 만료 뒤 `reloadAll`이 `loadPendingAndSummary`에서 `PendingBoard(list: try await plugin.pending())`로 보드를 바꿔 넣는다. 그래서 `TerminalModel`은 고칠 필요가 없었다(`jumpToNextAttention`도 `AttentionNavigator.targets(from: pending)`를 그대로 쓴다).
- **예시 재인코드.** `ContractExampleTests`는 `pending-list-ok.json`의 응답을 디코드→재인코드해 예시와 **완전히 같은지** 본다. `PendingList`가 `card_topics`를 항상 인코드하므로 이 시험은 고치지 않고 통과한다.
- **화면 뷰.** 주제 목록 줄·채팅 머리줄·프로젝트 박스는 `Topic.status`·`Project.status`를 그대로 그리므로 고치지 않았다. 대기 목록을 못 읽었을 때의 안내 글("대기 중인 허락·질문을 읽지 못했어요")도 그대로 두었다.

## 3. 시험 ID별 시험 이름

| ID | 파일 | 시험 |
| --- | --- | --- |
| T-C1 | `HejoCore/Tests/HejoCoreTests/CardHoldingTests.swift` | `CardHoldingTests.t_c1_decodesCardTopicsAndDefaultsToEmpty` ("T-C1 card_topics를 순서대로 읽고, 키가 없으면 []로 읽는다") |
| T-C2 | 같은 파일 | `t_c2_unionOfPendingAndCardTopics` |
| T-C3 (가)~(마) | 같은 파일 | `t_c3_topicUpdatedAddsAndRemoves` |
| T-C3 (바)·(사) | 같은 파일 | `t_c3_insertionOrderMatchesServerOrder` |
| T-A1 | `HejoApp/Tests/HejoAppTests/Terminal/AttentionNavigatorTests.swift` | `AttentionNavigatorTests.t_a1_cardTopicsFollowPendingTopicsAndUseCardProject` |
| T-A2 | `HejoApp/Tests/HejoAppTests/Pet/PetSignalsTests.swift` | `PetSignalsTests.t_a2_attentionCountIncludesCardTopicsButAskedDoesNot` |
| T-A3 | `HejoApp/Tests/HejoAppTests/Terminal/CardHoldingFlowTests.swift` | `CardHoldingFlowTests.t_a3_cardTopicsCountJumpFollowEventsAndMatchReload` |

T-A3의 구성: 대역 서버 `GET /pending`이 `card_topics` [`topic_z`(`proj_b`)]를 준다 → `attentionCount == 1`, `petSnapshot.cardTopicIDs == ["topic_z"]`, `asked == false`, `jumpToNextAttention()` → `proj_b`·`topic_z`. `topic_z`의 `topic.updated`(`BOARDING`) → 0. 이어서 B=`topic_z`(`created_at` 2026-01-01), 그다음 A=`topic_b`(`created_at` 2025-12-31)의 `topic.updated`(`HOLDING`·`pending_count 0`) → 순서 `[topic_b, topic_z]`, 지금 B에 있으므로 이동이 A → B → A. 대역 서버가 `card_topics` [A, B]를 주게 바꾸고 `reconnect()`(세션 다시 시작, 보드를 비우고 `GET /pending`으로 다시 채움) → 같은 순서, 첫 주제 `topic_a`에서 이동이 (`proj_a`,A) → (`proj_b`,B) → (`proj_a`,A). `petSnapshot.cardTopicIDs`가 매 단계 같은 값을 따른다.

## 4. 실행한 명령과 결과

| 명령 | 폴더 | 결과 | 종료 코드 |
| --- | --- | --- | --- |
| `swift test` | `apps/macos/HejoCore` | 207 tests in 32 suites passed(새 시험 4개 포함) | 0 |
| `swift test --filter CardHoldingTests` | `apps/macos/HejoCore` | 4 tests passed | 0 |
| `swift test --filter "CardHoldingFlowTests\|AttentionNavigatorTests\|PetSignalsTests\|ControlInventoryTests"` | `apps/macos/HejoApp` | 43 tests in 8 suites passed | 0 |
| `swift test`(1회차) | `apps/macos/HejoApp` | 943 tests in 123 suites, **1개 실패**: `PetTakeoffNoticeTests.backToBackTakeoffsEachGetTheirTurn`(4 issues, `waitUntil` 20초 초과, 41.9초 걸림) | 1 |
| `swift test --filter PetTakeoffNoticeTests` | `apps/macos/HejoApp` | 5 tests passed | 0 |
| `swift test`(2회차, 코드 변경 없이 다시) | `apps/macos/HejoApp` | 943 tests in 123 suites passed(T-A1·A2·A3 포함) | 0 |
| `bash scripts/check-private.sh` | 저장소 최상위 | `ok: 개인정보 검사 통과 (파일 732개)` | 0 |

증거 수준: **2**(대역 서버·메모리 자격 저장소로 도는 앱 단위·흐름 시험). 실제 키체인·`~/.hermes`·트랙패드·Hermes 웹앱은 쓰지 않았다.

## 5. 고친 기존 시험과 이유

- `HejoCore/Tests/HejoCoreTests/ModelAndReducerTests.swift` `PendingBoardTests.fromPendingList`("GET /pending 응답에서 만든다(예시 pending-list-ok)"): 기대값을 `needsAnswerCount == 2`, `["topic_example_1", "topic_example_3"]`에서 `3`, `["topic_example_1", "topic_example_3", "topic_example_11"]`로 바꿨다. 이유: 계약 커밋 `fb04ac4`가 예시에 `card_topics`(`topic_example_11`) 1개를 더했고, 새 계약 6절의 '내 답 필요 N'은 `items`와 `card_topics`의 합집합이다(K 보고서 4절과 같다).
- `ContractExampleTests`는 고치지 않았다(`PendingList`가 `card_topics`를 인코드하게 되어 그대로 통과).

## 6. 남은 문제

- 계약·예시와 구현이 어긋나 멈춘 곳은 없다.
- HejoApp 전체 1회차에서 `PetTakeoffNoticeTests.backToBackTakeoffsEachGetTheirTurn`이 한 번 실패했다(이륙 알림 차례 시험, 알림 길이를 300ms로 줄여 `petSnapshot.takeoff`가 각 편명이 되기를 기다림). 그 스위트만 돌리면 통과하고, 코드를 바꾸지 않고 전체를 다시 돌리자 통과했다. 이 시험은 이륙 알림(`TakeoffTracker`)만 보고 이번 변경(`PendingBoard`·`cardTopicIDs`)과 경로가 겹치지 않는다. 전체 병렬 실행의 부하로 300ms 알림을 놓친 시간 의존 흔들림으로 판단한다. 시험 파일은 A의 범위 밖 기존 시험이라 고치지 않았다.
- 참고: 위 1회차 출력 끝 줄의 종료 코드 기록은 `swift test` 자체의 값(1)이다.
- 참고: `PetSnapshot.attentionCount`는 인계서 4절이 고정한 뜻(두 사본의 합집합 수)대로 두었다. 값의 출처는 `PendingBoard` 하나라서 위쪽 막대의 N과 같다.
