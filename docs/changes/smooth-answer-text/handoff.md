# 설계 인계: smooth-answer-text / 채팅 답 글자를 부드럽고 은은하게 표시

## 0. 기준
- base_commit: origin/main `162eb7858957f62ade003aa921195a0ebeb81680`(0.8.13). 작성일 2026-12-24.
- 승인: 사용자가 [비교 시안](mockup.html)에서 "은은하게"(B)를 골랐다. 진행 방식은 병렬개발(작업 cda58946)이며 시작 지시를 받은 뒤 구현한다.

## 1. 공식 문서
[구조](../../ARCHITECTURE.md), [계약](../../api-contract.md) 11절(`message.delta`·`message.completed`). 둘 다 바꾸지 않는다.

## 2. 요구와 수락 기준
원인 [확인]: Hermes가 글자를 33ms 단위로 묶어 보내고(Hermes 소스 `tui_gateway/ws.py`의 `_TOKEN_COALESCE_S`), 앱은 받은 조각을 바로 그리며, 자동 스크롤은 움직임 없이 옮긴 뒤 60ms 뒤 보정한다.
미실측: 실제 조각의 간격과 크기.

| ID | 기준 |
| --- | --- |
| AC-01 흐름 | 밀린 글자가 있으면 멈추지 않고 고르게 흐른다. 40자 조각을 500ms마다 넣고 1/60초마다 볼 때, 첫 0.2초 뒤부터 마지막 조각까지 장면당 3자 이하, 이웃 장면의 증가량 차이 2자 이하, 0자 장면 연속 2장면 이하. 18~44자를 340~760ms마다 넣으면 0자 장면 연속 3장면 이하. 받는 즉시 그리는 방식과 '4자씩 10장면 뒤 20장면 멈춤'은 같은 검사에서 실패해야 한다 |
| AC-02 은은함 | 새 글자는 520ms 동안 투명에서 원래 색으로 바뀐다(smoothstep). 인라인 코드·칩의 배경도 함께 바뀐다 |
| AC-03 지연 | 도착이 이어지는 동안 표시 지연 중앙값 1초 이하. 진행 중에 도착이 멈춰도 남은 10자가 0.6초 안에 나타난다. `completed` 뒤 0.6초 안에 모두 나타나고, 그 뒤 520ms 안에 모두 선명해진다 |
| AC-04 스크롤 | 맨 아래에 붙어 있으면 줄이 늘 때 위쪽 글이 부드럽게 밀려 올라간다. 위로 올려 읽는 중이면 자리를 지키고, 따라가는 도중 올려도 멈춘다 |
| AC-05 즉시 표시 | 옛 답, 주제를 열 때 이미 받은 부분, 가져온 고객 글, 실패·중단된 답, 20,000자 이상이거나 `isPlain`인 답, 동작 줄이기, 덜 나타난 채 1초 넘게 그리지 못한 뒤(창 가림 등)는 효과 없이 바로 보인다. 다 나타난 뒤 쉬었다가(도구 사용 등) 온 글은 몇 초가 지났어도 이어서 흐른다 |
| AC-06 원본 불변 | `Message.text`, 복사, 내보내기, 읽음, 알림, 펫은 받은 글 전체를 그대로 쓴다. 다 나타난 뒤의 화면은 지금과 같다(글자 선택, 링크, 칩 포함) |
| AC-07 비용 | 장면마다 목록(`MessageList`)이나 다른 행을 다시 그리지 않는다. 5,000자 답에서 장면 계산(파싱 제외) 95백분위 4ms 이하. 배치·그리기까지 든 실제 장면 간격 95백분위가 같은 창에서 글이 멈춰 있을 때 잰 값보다 8.3ms 넘게 늘지 않는다. 다 나타나면 시계가 멈춘다 |
| AC-08 밀지 않음 | 답 아래에 대기 카드, 통화 종료 줄, 개발실 창(라이트의 기기 승인 포함)이 있으면 줄이 늘어도 밀기 값이 0이고 바로 맨 아래로 간다. 미는 중에 그런 줄이 생기면 남은 밀기를 바로 0으로 한다. 사용자가 직접 움직인 스크롤도 밀지 않는다 |
| AC-09 사진 | 완료 답의 검색 사진은 글이 다 나타난 뒤에 보인다. 옛 답의 사진은 바로 보인다 |

## 3. 유지할 계약
이벤트·API·설정·저장은 그대로다. `MessageScrollPolicy`의 맨 아래 고정 규칙과 말풍선 등장 움직임(`BubbleEntrance`)도 그대로다. 앱 최소 버전은 macOS 14이므로 `TextRenderer`(macOS 15)는 쓰지 않는다.

## 4. 책임과 흐름
받은 본문 → 결과물 칩과 마크다운 블록으로 파싱(본문이 바뀔 때 한 번) → 나타내기 상태가 정한 글자 수까지 자르고 끝부분에 투명도 적용 → 그리기.

- 속도: 목표 속도 = 밀린 글자 / 0.42초, 속도 완화 0.18초. 밀린 글자가 있으면 초당 20자 이상, 완료 뒤에는 완료 시점에 남은 글자 / 0.6초 이상. 모의 계산값은 40자/500ms에서 장면당 0.83~1.54자, 도착이 멈춘 뒤 10자에 0.48초다.
- 투명도는 처음부터 16단계로 묶고 같은 값끼리 한 조각으로 합친다. 글이 한꺼번에 와도 옅은 부분의 조각은 블록마다 늘어날 뿐 글자 수만큼 늘지 않는다.
- 세는 단위는 원문이 아니라 파싱한 **보이는 글자**다. `**` 같은 기호가 나타났다 사라지지 않는다. 다시 파싱해 글자 수가 줄면 새 길이로 맞춘다.
- 상태는 메시지 id별로 `MessageList`가 관찰하지 않는 참조 상자에 둔다. 게으른 목록이 행을 다시 만들어도 되풀이하지 않는다.
- 시계(`TimelineView(.animation)`)는 나타내는 중인 말풍선 본문 안에만 둔다. 다 선명해진 블록은 다시 그리지 않는다.
- 스크롤: 배치는 지금처럼 즉시 맨 아래로 맞추고, 이동한 거리만 변환으로 되돌려 그린 뒤 0으로 줄인다. 따라가기 신호는 나타내는 말풍선의 실제 높이 변화다. 나타내는 중이 아닌 증가(활동, 대기 카드, 상태)는 지금 신호를 유지한다.
- 글 아래에 대기 카드·통화 종료 줄·개발실 창이 있으면 지금 규칙대로 밀지 않고 바로 옮긴다(겹침 방지).
- 완료 답의 검색 사진은 글이 다 나타난 뒤에 보인다(`ChatView.swift`가 `isRevealing`과 `onFinished`로 정한다). 머리줄 버튼은 지금처럼 바로 보인다.

### 4.1 갈래 사이에 고정한 모양
기반 커밋(이 대화)은 `RevealFrame.swift`와 `MarkdownInline.alpha`를 만들고, `MessageBodyText`를 `ChatView.swift`에서 새 파일로 그대로 옮기고, 아래 서명을 모두 **빈 틀**(지금 화면과 같은 결과를 내는 최소 구현)로 넣어 앱이 빌드되는 상태로 둔다. 갈래는 자기 파일의 틀을 채운다. 그래서 D와 T도 다른 갈래를 기다리지 않고 타입 검사를 할 수 있다.
아래 이름과 뜻은 갈래가 바꾸지 않는다. 바꿔야 하면 멈추고 이 대화에 알린다.

```swift
// Terminal/Logic/RevealFrame.swift (기반)
/// 한 장면에서 보일 글자. solid 앞은 완전히 선명하고, alphas는 solid..<shown의 투명도다(alphas.count == shown - solid).
struct RevealFrame: Equatable, Sendable {
    var shown: Int; var solid: Int; var alphas: [Double]
    static let all: RevealFrame                       // shown == solid == .max, alphas 없음
    func slice(offset: Int, count: Int) -> RevealFrame // 전체 번호의 [offset, offset+count)를 0부터 센 장면
    func alpha(at index: Int) -> Double               // 안 보이면 0, 선명하면 1
}
/// 자른 블록. alpha는 블록 틀(상자·선)의 투명도, tail은 이 블록 끝 글자들의 투명도(code·plain에서만 쓴다).
struct RevealedBlock: Equatable, Sendable { var block: MarkdownBlock; var alpha: Double; var tail: [Double] }
// MarkdownInline에 추가: var alpha: Double = 1

// A: Terminal/Logic/AnswerReveal.swift, AnswerRevealTracker.swift
enum AnswerRevealPhase: Equatable, Sendable { case streaming, completed, stopped }  // stopped = 실패·중단
struct AnswerReveal: Equatable, Sendable {
    static let fade: Double = 0.52
    init(shown: Int, now: TimeInterval)               // 이미 보이는 글자 수에서 시작
    mutating func advance(to now: TimeInterval, total: Int, phase: AnswerRevealPhase)
    func frame(at now: TimeInterval) -> RevealFrame
    func isIdle(at now: TimeInterval, total: Int) -> Bool // 보일 것도 선명해질 것도 없다
}
@MainActor final class AnswerRevealTracker {
    /// 0자에서 시작할 답. 판정은 다시 하지 않고 BubbleEntrance.arrival의 결과(Arrival.bubbles)를 목록이 넘긴다.
    /// 목록은 그중 직원 답이고 (진행 중이거나 deliveryID가 있는) 것만 넘긴다(가져온 고객 글은 deliveryID가 없다).
    func begin(_ ids: Set<String>, now: TimeInterval)  // 처음 그리는 때가 1초 넘게 늦으면 모두 보인다
    /// 나타내는 중인 답이 이 길이까지 왔다. 행이 화면 밖이라 1초 넘게 그리지 못한 글은 흐르지 않고 바로 보인다.
    func received(_ id: String, length: Int, now: TimeInterval)
    /// 답 하나가 다 나타나 선명해졌다. 목록이 이때 한 번 다시 그린다.
    var onFinished: (@MainActor () -> Void)?
    /// 효과를 쓸 답인가(begin을 받았거나, 주제를 연 뒤 이어 받는 중이거나, 아직 덜 나타났거나 덜 선명하다).
    func isRevealing(_ id: String) -> Bool
    /// 한 장면. total은 지금 보일 수 있는 전체 글자 수. begin을 받지 않은 답을 처음 부르면 total부터 시작한다.
    /// stopped이거나 reduceMotion이면 모두 보인다. 덜 나타난 채 앞 장면과 1초 넘게 벌어졌으면 모두 보인다.
    /// 다 나타나 쉬던 답에 글이 더 오면 쉰 시간은 세지 않고 지금부터 이어서 흐른다.
    func frame(_ id: String, total: Int, phase: AnswerRevealPhase, reduceMotion: Bool, now: TimeInterval) -> RevealFrame
}

// B: Terminal/Markdown/MarkdownReveal.swift
enum MarkdownReveal {
    static func count(_ blocks: [MarkdownBlock]) -> Int
    /// frame은 이 블록들만의 번호다. 아직 안 보이는 블록은 결과에 없다. .all이면 원본 블록 그대로(alpha 1, tail 없음).
    /// 이웃한 글자의 투명도가 같으면 한 조각으로 합친다.
    static func visible(_ blocks: [MarkdownBlock], frame: RevealFrame) -> [RevealedBlock]
}
// 세는 법: 글자(Character) 하나 = 1, 칩은 label 글자 수, 구분선 = 1, 안내 상자 제목 = 1, 표는 머리줄·각 줄이 그 줄 글자 수만큼(최소 1)이고
// 줄의 모든 글자가 드러났을 때가 아니라 첫 글자 차례에 줄 전체가 그 글자의 투명도로 나타난다. 빈 목록 항목·빈 인용 줄·빈 코드 = 1.

// C: Terminal/Markdown/FormattedMessageText.swift, MarkdownStyler.swift
// 기존 init(source:style:sizeSource:onMention:onFlight:)은 결과까지 그대로 두고 아래를 더한다. 두 init은 같은 그리기를 쓴다.
//   init(blocks: [RevealedBlock], style:, sizeSource:, onMention:, onFlight:)
// alpha < 1인 조각은 글자색·배경색에 투명도를 곱하고 링크 속성을 뺀다. 목록 기호는 그 항목 첫 글자의 투명도를 쓴다.
// 블록 보기는 Equatable로 두어 바뀌지 않은 블록을 다시 그리지 않는다.

// D: Terminal/Views/MessageBodyText.swift, AnswerRevealText.swift
// MessageBodyText에 var reveal: AnswerRevealContext? = nil 을 더한다. nil이면 지금과 같다.
struct AnswerRevealContext { let id: String; let phase: AnswerRevealPhase; let tracker: AnswerRevealTracker }
// 결과물 칩은 1글자로 센다. 파싱 결과는 (본문, 진행 여부, 결과물)이 같으면 다시 만들지 않는다. 20,000자 이상이거나 isPlain이면 효과를 쓰지 않는다.
// 장면마다 환경값 answerRevealProbe(AnswerRevealProbe?, 이 파일이 정의)에 record(id:shown:total:solid:cost:)를 부른다(시험용, 기본 없음).
// 다 나타나면 onFinished를 한 번 부른다: AnswerRevealContext에 var onFinished: (@MainActor () -> Void)? = nil.

// S: Terminal/Views/BubbleEntranceEffect.swift, Terminal/Logic/BubbleEntrance.swift
// BubbleEntranceTracker:
//   @discardableResult func observe(...) -> BubbleEntrance.Arrival   // 인자는 그대로, 판정 결과를 돌려준다
//   func follow(last: String?, revealing: Bool, canPush: Bool)   // 목록이 그릴 때마다 부른다. last = 마지막 글, revealing = 그 글이 나타내는 중인 답
//     canPush는 목록이 observe에 넣는 값과 같은 식이다((맨 아래 고정 || 맞추는 중) && 글 아래에 다른 줄 없음).
//     canPush가 거짓이 되거나 last가 바뀌면 모아 둔 높이를 버리고, 미는 중이던 남은 거리도 바로 0으로 한다.
//   var onRowGrowth: (@MainActor (String) -> Void)?   // 이미 잰 행의 높이가 늘었다. 목록이 나타내는 중인 답만 골라 따라간다
//   func scrolled(top: CGFloat, following: Bool = false)
//     following은 목록의 scrollReading.followPending(코드가 따라 내려가는 중)이다. following && canPush일 때만
//     그 행이 늘린 높이와 실제 이동 중 작은 값만큼 되돌려 그린다. following이 아닌 이동(사용자 스크롤)은 모아 둔 높이를 버린다.
// ListPush: Step(count:distance:)의 필드와 새 말풍선 등장의 값은 그대로 둔다(기존 시험이 Step(count: 1, distance: 56)을 단언한다).
//   이어 밀기는 따로 둔다: @Published private(set) var travelled: CGFloat(누적), var remainingLimit: CGFloat(0이면 바로 제자리).
//   누적값을 움직임으로 따라가게 해, 미는 중에 또 늘면 남은 거리에 더해지고 끊기지 않는다.
// 기존 시험의 '답이 이어 써지며 내려가는 것은 밀지 않는다'는 follow의 row가 없을 때의 규칙으로 남는다. 시험은 고치지 않는다.
```

## 5. 기존 경로
진행 중 답을 바로 그리던 경로는 위 경로로 교체한다. 즉시 표시는 같은 경로에서 '모두 나타남' 상태로 처리하며 따로 두지 않는다.

## 6. 위험도
일반. 화면 표시만 바뀌고 되돌릴 수 있다. 필요한 증거 수준은 2(모의 서버와 실제 창 시험)와 3(빌드한 앱을 실행해 화면 확인)이다. 가장 큰 위험은 스크롤 회귀와 긴 답의 성능이다.

## 7. 변경 성격
의미 변경(표시 방식). 다 나타난 뒤의 결과는 동작 보존이며 기존 서식 스냅숏 시험으로 비교한다.

## 8. 시험
- `AnswerRevealTests`(A): AC-01(일부러 틀린 두 방식이 실패하는지 포함), 02, 03, 05(쉬었다 온 글 포함), 투명도 16단계.
- `MarkdownRevealTests`(B): 모든 블록 종류를 0자부터 끝까지 잘라 확인, 끝까지 나타내면 원본 블록과 같음(AC-06), 같은 투명도 합치기.
- `MarkdownFadeTests`(C): 투명도 1이면 기존 서식과 같음, 옅은 글자의 색·배경·링크.
- `AnswerPushTests`(S): AC-04의 이어 밀기, AC-08의 조건 네 가지(canPush 거짓, 미는 중에 거짓으로 바뀜, 사용자 스크롤, row 없음).
- `AnswerRevealWindowTests`(T, 실제 창): AC-04, 05, 07, 09와 AC-08. AC-08은 대기 카드, 통화 종료 줄, 개발실 창을 각각 띄우고 밀기 값이 0이며 거리 8pt 이하로 닿는지 본다.
- 기존 `MessageFollowScrollTests`, `MessageListScrollTests`, `BubbleEntranceTests`, `Markdown*` 시험은 기대값을 바꾸지 않고 통과해야 한다. 표시 지연 때문에 못 통과하면 멈추고 보고한다.
- `bash scripts/test-app.sh`, `bash scripts/check-private.sh`, `python3 -I scripts/check-examples.py`.
- 실제 앱 화면을 녹화하거나 연속 촬영해 시안 B와 비교한다. 실제 Hermes 답으로 보는 확인은 사용자 몫이며 하지 않았으면 미실행으로 적는다.

## 9. 범위
- 포함: 전체·라이트 모드의 직원·헤드 채팅과 같은 목록을 쓰는 금융 채팅, `CHANGELOG.md`의 `[Unreleased]` 한 줄, 필요하면 ARCHITECTURE 한 문장.
- 제외: 개발실·헤드 개발 뒷면, 웹앱, 펫 말풍선, 플러그인, Hermes, 설정 항목 추가.
- 작업 폴더: 별도 worktree `smooth-answer-text`, 브랜치 `hejo/smooth-answer-text`, 기준 0절.

병렬 갈래: 있음. A·B·C·D·S·T가 기반 커밋 위에서 동시에 시작한다. 가장 긴 사슬은 기반 → 갈래 → 통합이다. 경로는 상태 블록 `branches`가 원본이다.

| 갈래 | 일 | 난이도 | 완료 조건 |
| --- | --- | --- | --- |
| A | 속도·은은함 계산과 메시지별 상태, 순수 시험 | 보통 | AC-01·02·03·05의 순수 시험 통과 |
| B | 블록을 글자 수로 자르기, 순수 시험 | 보통 | 모든 블록 종류에서 0~끝 자르기, `.all`이면 원본과 같음 |
| C | 투명도와 자른 블록 그리기, 서식 시험 | 보통 | 기존 서식 결과가 같고 투명도·링크 규칙 시험 통과 |
| D | 말풍선 본문의 시계와 파싱 재사용 | 어려움 | 기반 커밋의 틀 위에서 타입 검사 통과. 시계가 멈추는지는 통합 뒤 T의 시험으로 확인 |
| S | 줄이 늘 때의 부드러운 밀어 올리기 | 어려움 | AC-04·08의 순수 시험 작성, 기존 등장 시험은 고치지 않음 |
| T | 실제 창 시험(AC-04·05·07·08·09) | 보통 | 틀 위에서 타입 검사 통과. 실행은 통합 뒤 |

이 대화(공유 파일): 기반 커밋, `ChatView.swift` 연결(사진 표시 시점 포함), `MarkdownModel.swift`, `RevealFrame.swift`, `CHANGELOG.md`, 문서, 통합, 전체 시험, 화면 확인, 커밋.

갈래 규칙: 담당 파일은 Write/Edit로만 수정한다. 셸로 파일을 고치지 않는다. 커밋·브랜치 조작을 하지 않는다. 메모리와 디스크 때문에 앱 전체 빌드·시험은 이 대화만 한 번에 돌린다. 갈래는 순수 파일을 시험별 임시 폴더의 작은 패키지로 시험하고, 화면 파일은 이 대화가 주는 타입 검사 명령으로 확인한다.

## 10. 가정
SwiftUI `Text`의 글자색 투명도를 장면마다 바꿔도 AC-07을 지킬 수 있다고 가정한다. 통합 직후 5,000자 답으로 재고, 넘으면 투명도를 16단계에서 8단계로 줄이고, 그래도 넘으면 멈추고 보고한다.

## 11. 통합에서 바뀐 것
갈래를 합친 뒤 읽기 전용 검토와 실제 창 시험에서 나온 것이다. 요구와 수락 기준은 바꾸지 않았다.

| 바꾼 것 | 이유 |
| --- | --- |
| 10절의 가정은 처음에 틀렸다. 화면 갱신 한 번에 장면을 한 번만 만들고(`AnswerRevealTracker.shortestStep`), 다 선명해진 블록만 글자 선택을 켜고, 말풍선 배치가 정렬을 다시 재지 않게 했다 | 처음에는 장면 간격이 멈춘 창보다 24~38ms 늘었다. 투명도는 16단계 그대로다 |
| 진행 중인 글의 마지막 줄은 닫히지 않은 서식을 닫힐 것으로 보고, 무엇이 될지 모르는 끝의 기호는 숨긴다(`MarkdownParser`의 `streaming`) | 4절의 "기호가 나타났다 사라지지 않는다"가 지켜지지 않았다 |
| 답이 다 나타나면 목록을 한 번 다시 그린다 | 끝난 답의 도구 줄을 펼치면 맨 아래로 끌려갔다 |
| 마지막이 아닌 답도 나타내는 동안은 따라간다. 아래에 새 글이 붙으면 이어 밀기를 바로 끝낸다 | 새 글이 화면 아래로 밀려나거나 위 답과 겹쳤다 |
| `ReplyVisibility`가 완료 전후로 같은 뷰 구조를 쓴다 | 완료되는 순간 행이 새로 만들어져 움직임이 끊겼다 |
| 연 뒤에 붙은 글과 열 때 쓰는 중이던 답은 게으른 목록 밖에 둔다(`MessageTail`, `OlderMessages`). 행은 값이 바뀔 때만 다시 그린다(`StableRow`) | 게으른 목록은 그리지 않은 행의 높이를 어림한다. 줄마다 자라는 답을 그 안에 두면 어림이 부풀어, 위로 올려 읽다가 끝까지 내렸을 때 빈 화면이나 답 중간에 멈췄다. 이동을 되풀이하는 복구 여섯 가지는 재현 프로그램에서 모두 실패했다. 모두 배치하면 릴리스 빌드에서 여는 시간이 글 30개는 3~4배, 300개는 10배 이상 걸렸다. 지금 구조의 여는 시간은 0.8.13과 차이가 없다 |
| 지난 글이 전혀 보이지 않는 동안에는 바뀐 내용을 미뤄 둔다 | 다시 그리면 높이를 새로 어림해 아래의 보던 자리가 1,235pt 밀렸다(`olderRowChangeKeepsThePlace`) |
| 화면에서 한 화면 넘게 떨어진 채 3초 동안 바뀌지 않은 새 글은 잰 높이의 빈자리로 바꾼다(`TailRow`). 폭이 바뀌면 멈춘 뒤 한 번 다시 재고, 펼친 브라우저 화면이 있는 답은 그려 둔다 | 새 글이 200개 쌓이면 같은 답의 장면이 294개에서 92개로 줄었다. 바꾼 뒤에는 275개다(디버그 빌드) |
| 미리 받기를 행의 나타남이 아니라 보이는 첫 글과 맨 아래의 변화로 알린다(`MessageList.appeared`) | 목록 밖의 행은 처음부터 만들어지므로 나타남이 스크롤을 뜻하지 않는다 |
| 행이 보이는지를 환경 값(`isRowVisible`)으로 알리고, 사진·직원의 기기 사진·헤드 브라우저 화면은 보일 때만 읽는다. 사진 타일은 화면 밖에서 높이를 지킨다. 브라우저 화면의 마지막 그림은 주제를 떠날 때 버린다 | 화면 밖의 행도 살아 있어, 브라우저 연결이 계속 열려 있거나 늦게 온 사진이 읽던 자리를 밀 수 있었다 |
| `MarkdownChatWiringTests` 한 줄이 `ChatView.swift` 대신 `MessageBodyText.swift`를 읽는다 | 본문 뷰를 새 파일로 옮겼다. 기대 내용은 같다 |
| `MessageListScrollTests`의 `s16_realFlow…`가 맨 아래에 닿을 때까지 최대 5초 기다린다 | 기준값(0.98)은 그대로다. 이동이 한 박자 늦게 끝날 수 있다 |
| 장면 간격 단언은 `HEJO_MEASURE_FRAMES=1`일 때만 한다 | 다른 빌드가 도는 기기에서는 간격이 기기 부하를 잰다. 장면당 계산 시간(4ms)은 늘 본다 |

추가로 고친 파일: `MessageAttachmentsView.swift`, `DelegationLinks.swift`, `Components.swift`(직원 사진), `BrowserPreviewView.swift`.

고치지 않은 것: 입력창 위에 줄이 생겨 보이는 영역이 줄면, 맨 아래에 있어도 목록이 그만큼 따라 내려가지 않는다. 0.8.13에도 있던 동작이다.
