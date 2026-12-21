# [설계 인계: TASK-1 / 받은 답 머리줄 복사 아이콘 버튼]

0. 기준: base_commit `ae8980df8b37f98ff21591a72808ba9155097b99` (`hejo/webapp`) / 2판, 작성일 2026-12-21 / 사용자 승인(시작 화면) / 병렬개발 · 위험도 일반
1. 공식 문서: `docs/api-contract.md`(변경 없음), `design-drafts/hejo-mockup-v23.html`(확정 시안, 고치지 않는다)

## 2. 요구와 수락 기준

- REQ-1: 직원이 보낸 답마다 그 답을 복사하는 버튼이 있다. 버튼은 글자 없는 아이콘이다(사용자 지시).
- AC-1: 본문 글(`message.text`)이 공백·줄바꿈 말고 한 글자라도 있는 직원 답의 머리줄에 복사 아이콘이 보인다. 평가 아이콘이 있는 답에서는 같은 줄에서 마지막 평가 아이콘(`message.rating.bad`)의 오른쪽에 있다. 평가할 수 없는 답(실패·중단 등)이라도 글이 있으면 같은 머리줄에 보인다.
- AC-2: 글이 빈 직원 답과 사용자 메시지에는 보이지 않는다.
- AC-3: 누르면 **그 답**의 원문(`message.text` 그대로)이 클립보드에 한 번 들어간다. 다른 답의 글은 들어가지 않고 서버 요청은 없다.
- AC-4: 누른 직후 아이콘이 체크 표시로, 도움말이 "복사했어요"로 바뀌고, 약 1.5초 뒤 원래 아이콘과 도움말 "복사"로 돌아온다. 그 사이 다시 누르면 마지막 누름부터 1.5초를 다시 센다.
- AC-5: 실제 접근성 트리에서 이름 "답 복사", 식별자 `message.copy`로 읽힌다.

핵심 실패 동작: 메시지를 찾지 못하면 기존 `copyMessage`가 안내("복사할 메시지를 찾지 못했어요.")를 띄운다. 이때는 체크 표시로 바꾸지 않는다.

## 3. 반드시 유지할 기존 계약

- 우클릭 "복사" 메뉴 세 곳(`ChatView.swift`의 사용자 말풍선·고객 카드·글 말풍선)과 `ChatSettingsEffectTests`가 확인하는 그 문자열.
- `TerminalModel.copyMessage(id:)`의 동작(원문 마크다운 그대로, 요청 없음).
- 평가 아이콘의 모양·식별자·동작(`AnswerRatingView`).

## 4. 책임 소유와 자료 흐름

```
MessageCopyButton(뷰) ─누름→ MessageCopyFeedback.copy(message, in: model)
    → model.perform(.copyMessage(messageID: message.id))
    → TerminalModel.copyMessage(id:) → Clipboard.copy(message.text)
```

| 책임 | 소유자(하나) |
| --- | --- |
| 보일지 말지 | `AgentRowRules.showsCopyButton(for:)` (순수 규칙) |
| 원문을 클립보드에 넣기 | `TerminalModel.copyMessage(id:)` (기존, 유일한 경로) |
| "방금 복사함" 표시 상태와 복귀 시간 | `MessageCopyFeedback` |
| 아이콘·도움말·접근성 표시 | `MessageCopyButton` |

소유권 점검:

- 메시지 원문은 개인 칸 자료다. 클립보드로 넘기는 주체는 기존 `TerminalModel.copyMessage` 하나이고, 사용자가 버튼을 누를 때만 일어난다. 새 코드는 원문을 직접 읽어 다른 곳에 넘기지 않고 메시지 ID만 넘긴다.
- 표시 상태(`copied`)는 메시지 행(`MessageRow`)이 `@Local`로 갖는 메모리 값이다. 수명은 그 행 뷰와 같고, 행이 사라지면 함께 사라진다(다시 그려진 행은 원래 아이콘).
- 새 영구 저장은 없다. 디스크·UserDefaults·플러그인 DB·로그 어디에도 쓰지 않고 서버 요청도 없다.

## 5. 대안과 선택 근거

| 안 | 내용 | 판정 |
| --- | --- | --- |
| A | 머리줄 평가 아이콘 오른쪽에 항상 보이는 아이콘 | **채택.** 답이 길어도 스크롤 없이 보이고, 같은 규격의 아이콘 줄이 이미 있어 새 배치 규칙이 필요 없다. |
| B | 말풍선 오른쪽 위에 마우스를 올릴 때만 뜨는 아이콘 | 기각. 올리기 전에는 있는지 알 수 없고, 본문 글을 가리며, 같은 자리(`topTrailing`)를 쓰는 CLEARED 도장과 겹친다. |
| C | 메시지 아래 버튼 줄(설정 S16)에 복사 버튼 복원 | 기각. 10단계에서 없앤 경로이고, 긴 답은 끝까지 내려가야 보인다. |

기존 경로 판정:

- 우클릭 "복사": 유지. 새 버튼은 같은 동작을 부르는 진입점을 하나 더할 뿐이고 복사 경로는 여전히 하나다.
- 메시지 아래 복사 버튼(10단계에서 제거): 되살리지 않는다. 새 버튼은 설정 '메시지 버튼 표시'(S16)와 무관하게 항상 보인다.

## 6. 위험도와 증거 수준

일반(공통 4절: 기능 추가, 실행 동작 추가). 실패 영향은 복사가 안 되거나 다른 답이 복사되는 것이고 우클릭 "복사"로 대신할 수 있으며 커밋 되돌리기로 복구된다. 계약·저장 형식·권한 변경은 없다.

필요한 증거 수준: 2(대역 통합. 가짜 클립보드와 시험 서버로 모델까지 통과) + 실제 창에 띄운 뷰의 접근성 트리 관측. 실제 앱에서 손으로 누르는 확인은 9절 수동 시험으로 둔다.

## 7. 변경 성격

의미 변경(화면 요소와 실행 동작 추가). 기존 동작은 바뀌지 않으며 3절 계약을 기존 시험으로 비교한다.

## 8. 고정 인터페이스

```swift
// Terminal/Logic/AgentRowRules.swift 에 추가
static func showsCopyButton(for message: Message) -> Bool
// authorKind == .agent 이고 text 가 공백·줄바꿈만이 아닐 때 true

// Terminal/Logic/MessageCopyFeedback.swift (새 파일)
@MainActor @Observable
final class MessageCopyFeedback {
    static let holdSeconds: Double = 1.5
    private(set) var copied = false
    /// 그 메시지를 복사하고(모델에 있을 때만) copied 를 켠 뒤 hold 뒤에 끈다.
    /// hold 가 끝나기 전에 다시 부르면 마지막 호출 기준으로 다시 센다.
    func copy(_ message: Message, in model: TerminalModel, hold: Duration = .seconds(holdSeconds)) async
}

// Terminal/Views/MessageCopyButton.swift (새 파일)
struct MessageCopyButton: View {
    let message: Message
    let model: TerminalModel
    let feedback: MessageCopyFeedback
    static func icon(copied: Bool) -> (symbol: String, label: String, help: String)
    // false → ("doc.on.doc", "답 복사", "복사"), true → ("checkmark", "답 복사", "복사했어요")
}
// 버튼 동작: Task { await feedback.copy(message, in: model) }
```

- 모양은 `AnswerRatingView`의 버튼과 같다: 글자 크기 12, 22×22, `palette.cardSubtle`(체크 표시 동안은 `palette.ticketNumber`), `.buttonStyle(.hejo)`, `.accessibilityLabel`, `.accessibilityIdentifier("message.copy")`, `.help`.
- `MessageRow`가 `@Local private var copyFeedback = MessageCopyFeedback()`를 갖는다(`rating`과 같은 방식).
- `ChatView.swift`의 `agentRow` 머리줄 `HStack` 안, `AnswerRatingView` 블록 바로 뒤에 `if AgentRowRules.showsCopyButton(for: message) { MessageCopyButton(message: message, model: model, feedback: copyFeedback).fixedSize() }`. 평가 조건(`canRate`) 블록 **밖**에 둔다.
- `copy`는 `model.messages.items`에 그 ID가 없으면 `copied`를 켜지 않는다(복사 자체는 `perform`에 맡긴다).

## 9. 수락 시험

새 파일 `apps/macos/HejoApp/Tests/HejoAppTests/Terminal/MessageCopyButtonTests.swift`(구현 갈래가 작성, 기대값 출처는 2절 AC). 이 저장소에서는 시험 프로세스가 자기 자신에게 AXPress를 보내면 실행기가 멈추므로(`ChatWidthHandleAXTests` 머리말), 누름은 버튼이 부르는 함수를 그대로 부르고 버튼과 그 함수의 연결은 원문 검사와 수동 시험으로 확인한다.

| ID | AC | 방법 | 기대값 |
| --- | --- | --- | --- |
| T1 | AC-3 | `TerminalHarness` + `RecordingClipboard`. 글이 서로 다른 직원 답 두 개 중 **두 번째**를 `MessageCopyFeedback.copy`에 넘긴다 | 기록이 두 번째 답의 원문 하나뿐이고 요청 수가 그대로다. 이어서 첫 번째를 넘기면 기록이 [둘째, 첫째] 순서다. 마크다운 기호가 든 글도 그대로다 |
| T2 | AC-4 | 짧은 `hold`(예: 200ms)로 `copy`를 Task로 시작 | 복사 직후 `copied == true`, `hold` 뒤 `false`. `hold`가 끝나기 전에 다시 부르면 첫 호출의 만료 시점에도 `true`가 유지된다. `holdSeconds == 1.5`. 모델에 없는 메시지면 `copied`가 켜지지 않는다 |
| T3 | AC-1·2·5 | `MessageRow`를 실제 창(`NSWindow` + `NSHostingView`, `orderFront`)에 띄우고 `StudioViewLabels.nodes`와 같은 방식으로 AX 트리를 읽는다. 사례 넷: (가) 평가 가능한 완료 답, (나) 글이 있는 실패 또는 중단 답, (다) 글이 빈 직원 답, (라) 사용자 메시지 | (가)·(나): 식별자 `message.copy`, 이름 "답 복사", 도움말 "복사"인 요소가 정확히 하나. (가): 그 요소의 `minX`가 `message.rating.bad`의 `maxX` 이상이고 세로 중심 차이가 2pt 이내이며, 요소의 `maxY`가 본문 글 요소의 `minY`보다 위(머리줄). (나): 평가 요소는 없고 복사 요소는 있다. (다)·(라): `message.copy` 요소가 없다 |
| T4 | AC-4·5 | `MessageCopyButton`을 같은 `MessageCopyFeedback`과 함께 실제 창에 띄우고, `feedback.copy`를 짧은 `hold`로 부른 뒤 AX 트리를 두 번 읽는다 | 복사 직후 도움말 "복사했어요", `hold` 뒤 도움말 "복사". 두 시점 모두 이름 "답 복사"·식별자 `message.copy` |
| T5 | AC-3 배선 | `MessageCopyButton.swift`와 `ChatView.swift` 원문 검사 | 버튼 동작이 `feedback.copy(message, in: model)`이고, `ChatView`가 `MessageCopyButton(message: message, model: model, feedback: copyFeedback)`를 `canRate` 블록 밖에서 부른다 |
| M1 | AC-1·3·4 | 수동: 실제 앱에서 답 두 개 중 아래 답의 아이콘을 눌러 붙여넣기로 내용을 확인하고 체크 표시가 돌아오는 것을 본다 | 통합 뒤 사용자에게 확인을 요청한다. 실행하지 못하면 `[미실행]`으로 보고한다 |

T3·T4에서 뷰를 창에 띄울 수 없는 사정이 생기면 원문 검사로 낮춰 대신하지 않고 멈춰서 보고한다.

회귀: `AnswerRatingTests`, `ChatSettingsEffectTests`, `ControlInventoryMessageTests`, `MarkdownChatWiringTests`, `LightChatTests`.

실행: `swift test --package-path apps/macos/HejoApp --filter 'MessageCopyButtonTests|AnswerRatingTests|ChatSettingsEffectTests|ControlInventoryMessageTests|MarkdownChatWiringTests|LightChatTests'`

상태: 명세 완료 / 작성·실행 전 / 계획 검증 1차 BLOCKED 보완본([plan-review.md](plan-review.md)).

## 10. 작업 범위와 갈래

- 병렬 갈래: 없음(갈래 3개 미만 · 따로 시험 불가). 표시 상태 객체, 뷰, `ChatView.swift` 배선, 창에 띄우는 시험이 서로의 모양에 맞물려 함께 있어야 빌드·시험되고 전체가 다섯 파일이라, 나누면 통합만 늘어난다. 갈래 A1 하나로 묶는다. 동시에 시작하는 묶음 1개, 선행 사슬 없음.
- A1 담당 파일: `Terminal/Views/ChatView.swift`, `Terminal/Views/MessageCopyButton.swift`, `Terminal/Logic/MessageCopyFeedback.swift`, `Terminal/Logic/AgentRowRules.swift`, 시험 `Terminal/MessageCopyButtonTests.swift`.
- 금지: 작업 폴더의 기존 미커밋 변경 7개 파일(모델 목록 관련 Swift 5개, `plugin/hejo_app/adapter.py`, `plugin/tests/test_hermes_gateway.py`)과 다른 `docs/changes/` 폴더는 건드리지도 커밋에 넣지도 않는다. 확정 시안과 계약 문서도 고치지 않는다.

## 11. 가정·미확정

- [가정] 복사 내용은 우클릭 "복사"와 같은 원문 마크다운이다(첫 응답에서 사용자에게 알렸다).
- 착수를 막는 미확정 사항 없음.

## 구현 중 발견과 반영 (2026-12-22, 계획 검증 통과 뒤 추가)

- R3(계획 검증 권고): `MessageCopyFeedback.copy`는 `copyMessage`와 같은 조건(메시지 ID와 `topicID == selectedTopicID`)일 때만 `copied`를 켠다. T2에 다른 주제 메시지 사례를 더했다.
- AC-1의 예시 정정: 2절은 평가할 수 없는 답의 예로 "실패·중단"을 들었지만, 기존 규칙 `AnswerRatingModel.canRate`는 진행 중인 답만 평가할 수 없게 한다. 그래서 실패·중단 답에는 평가 아이콘과 복사 아이콘이 함께 보이고, 평가 아이콘 없이 복사 아이콘만 보이는 경우는 글이 있는 진행 중 답이다. 요구(글이 있으면 평가 가능 여부와 무관하게 보인다)는 그대로이고 기존 평가 규칙은 바꾸지 않았다. T3의 (나)는 실패·중단·진행 중 세 상태를 모두 확인한다.
- 기준 커밋: 구현 시점의 HEAD는 `2a79298`이다. base_commit 이후 담당 파일 두 개(`ChatView.swift`, `AgentRowRules.swift`)에 다른 변경이 있었는지 `git diff ae8980d HEAD --stat`으로 확인했고 차이가 없었다.

## 12. 사용자 확인

요청과 "아이콘으로" 지시를 받았고, 위치·동작 계획을 첫 응답에 보인 뒤 시작 화면에서 병렬개발로 승인받았다.
