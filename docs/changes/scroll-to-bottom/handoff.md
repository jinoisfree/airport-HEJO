[설계 인계: SCROLL-TO-BOTTOM / 맨 아래로 가기 버튼(A2)]

작업 ID `e3c451bf-2ffb-4dca-a262-148357a975cb`. 줄 번호는 모두 `162eb785`의 `ChatView.swift` 기준이다.

## 0. 기준
- base_commit: 원격 main `162eb7858957f62ade003aa921195a0ebeb81680`(0.8.13). 시작할 때 main이 앞서 있으면 그 최신에서 시작하고 4절의 자리를 다시 확인한다.
- 작업 폴더: 새 worktree `~/hejo-worktrees/latest-button`, 브랜치 `hejo/latest-button`. 사용자 폴더의 브랜치(`4af1669c`)는 이미 main에 들어 있으므로 쓰지 않는다.
- 서버(맥미니)에서만 만들고 시험한다. 맥북은 쓰지 않는다(사용자 지시 2026-12-24).
- 진행 방식: 병렬개발. 작성 2026-12-24. 모양 A2는 사용자가 골랐다.

## 1. 문서
결정 기록 `brainstorm.md`, 시안 `mockup-v2.html`의 A2, 지금 화면 `current-app.png`. 구조 문서와 API 계약은 바뀌지 않는다.

## 2. 요구와 수락 기준
지금도 `LatestMessageButton`이 있지만 채팅 바탕과 같은 색이고, 가운데에서 읽던 답을 가린다[확인: current-app.png]. 새 버튼을 더하지 않고 이것을 바꾼다.

| AC | 관측할 수 있는 조건 |
|---|---|
| AC-01 모양 | 대화 칸 오른쪽 아래(오른쪽 20, 아래 12)에 높이 30 알약, 글 '맨 아래'와 아래 꺾쇠(`chevron.down`). 다크·라이트 모두 채팅 바탕과 색이 다르고 그림자가 있다. 보내기(동그라미, 위 화살표)와 모양·기호가 다르다 |
| AC-02 나타남 | 맨 아래에서 8pt 넘게 올리면 나타나고, 돌아오면 사라진다. 맨 아래에서 답이 길어지거나 새 답이 와도 나타나지 않는다 |
| AC-03 이동 | 누르면 맨 아래(거리 8pt 이하)에 닿고 버튼이 사라진다. 이후 답이 길어지면 다시 따라간다. 누른 뒤 이벤트 없이 위로 올려도 되돌아가지 않는다 |
| AC-04 움직임 | 누르면 글이 마지막 60pt 이하를 0.3초 동안 밀려 올라와 멈춘다. '동작 줄이기'이거나 글 아래에 대기 카드·통화 종료 줄·개발실 창·기기 승인이 있으면 바로 이동한다 |
| AC-05 새 답 | 올려 읽는 동안 직원의 답이 끝에 붙거나 진행 중 답의 글이 처음 나타나면 파란 '새 답 N개'가 된다(N은 답 수, 100개부터 '99+개'). 맨 아래에 닿으면 0으로 돌아가고, 다시 올리면 '맨 아래'다 |
| AC-06 세지 않음 | 내 글, 조용한 답, 글이 아직 없는 진행 중 행, 위아래 페이지 이어 받기로 온 지난 글, 처음 연 화면의 글, 이미 보이던 답이 길어진 것 |
| AC-07 불러오는 중 | 최신 글까지 메모리에 있으면(`hasMoreBelow == false`) 지난 글을 불러오는 중(`loadingAbove`)에도 눌리고 맨 아래에 닿는다. 그 뒤 지난 글이 앞에 붙어도 맨 아래에 머문다. 예외: `hasMoreBelow`이면 불러오는 동안 보이지만 눌리지 않고, 끝나면 눌린다 |
| AC-08 불러오기 실패 | 읽던 자리로 다시 열 때 지난 글 불러오기가 실패해도 버튼이 보이고, 누르면 맨 아래로 간다 |
| AC-09 손쉬운 사용 | 식별자 `chat.latest` 유지. 이름은 '맨 아래로 가기' 또는 '새 답 N개, 맨 아래로 가기' |

범위 밖: 웹앱, 개발실 뒷면 채팅. 최신 페이지를 메모리에서 내린 상태(`hasMoreBelow`, 약 300개를 넘겨 올렸을 때)에서 온 답은 세지 않으며 글은 '맨 아래' 그대로다. 주제를 나갔다 오면 개수는 0부터다. 맨 아래에서 활동 단계를 펼쳐 끝이 화면 밖으로 나간 경우 버튼이 안 뜨는 지금 규칙(기존 AC-8)도 그대로 둔다.

## 3. 유지할 것
- `MessageScrollPolicy`의 판정과 기존 스크롤 시험(`MessageFollowScrollTests`, `MessageListScrollTests`, `ChatLayoutHangTests`, `BubbleEntranceTests`, `BubbleEntranceListTests`)은 고치지 않고 통과한다.
- 맨 아래 상태가 바뀌어도 목록 본문을 다시 그리지 않는다. `ChatScrollReading`을 관찰하는 뷰는 버튼 자리 하나뿐이다.
- 스크롤 자체에는 움직임을 넣지 않는다(`scrollTo`는 지금처럼 즉시). 움직임은 행을 그리는 위치에만 건다.
- 저장·API·설정·계약 변경 없음. 개수는 메모리에만 둔다.

## 4. 설계
**새 파일 두 개가 규칙과 모양을 맡고, `ChatView.swift`는 연결만 한다.** 스크롤을 고치는 중인 다른 작업과 덜 부딪히게 `MessageScrollPolicy.swift`, `BubbleEntrance.swift`, `BubbleEntranceEffect.swift`는 고치지 않는다.

### 고정 서명(기반 커밋에 틀로 넣는다)
```swift
// Logic/LatestMessageRules.swift
/// 올려 읽는 동안 끝에 새로 붙은 직원 답. 메모리에만 둔다.
struct UnseenReplies: Equatable {
    struct Row: Equatable { let id: String; let isReply: Bool }          // isReply: 직원 글이고 BubbleEntrance.content(of:) != .blank
    struct Snapshot: Equatable { var rows: [Row] = []; var hasMoreBelow = false }
    static func snapshot(of state: ListState<Message>) -> Snapshot
    private(set) var ids: Set<String> = []
    var count: Int { ids.count }
    /// 목록이 바뀔 때마다 부른다. counting이 거짓이면(정착 전이거나 맨 아래) 비우고 기준만 새로 잡는다.
    mutating func observe(_ snapshot: Snapshot, counting: Bool)
    /// 맨 아래에 닿았다. 기준은 그대로 두고 개수만 비운다.
    mutating func clear()
}
enum LatestMessageRules {
    static let maximumGlide: CGFloat = 60
    static func isMounted(settled: Bool, focusing: Bool, hasLoadedInitialPage: Bool, failed: Bool) -> Bool
    static func isVisible(pinnedToBottom: Bool, hasMoreBelow: Bool, following: Bool) -> Bool
    static func isEnabled(phase: PageLoadPhase, hasMoreBelow: Bool, following: Bool) -> Bool
    static func title(newReplies: Int) -> String                // "맨 아래" / "새 답 3개" / "새 답 99+개"
    static func accessibilityLabel(newReplies: Int) -> String
}
/// 버튼을 눌러 맨 아래로 갈 때 밀어 올릴 거리의 판정. 한 번 누르면 많아야 한 번만 거리를 낸다.
struct LatestGlide: Equatable {
    mutating func arm(now: ContinuousClock.Instant)              // 기한 = now + BubbleEntrance.pushWindow
    /// 목록이 움직일 때마다 부른다. 기한 안에 위쪽 좌표가 처음 커지면 min(이동, maximumGlide)를 내고 풀린다. 그 밖에는 nil.
    mutating func take(from old: CGFloat?, to new: CGFloat, now: ContinuousClock.Instant) -> CGFloat?
}
// Views/LatestMessageButton.swift
/// 실제 창 시험이 보는 상자(기본은 없음). 화면 동작에는 영향이 없다. 기반 커밋에서 완성하며 갈래 B는 고치지 않는다.
@MainActor final class LatestGlideProbe {
    weak var push: ListPush?                                     // 떠 있는 목록의 밀어 올리기 값
    private(set) var glides: [CGFloat]                           // 버튼 때문에 시작한 밀기의 거리
    func record(_ distance: CGFloat)
}
extension EnvironmentValues { var latestGlideProbe: LatestGlideProbe? { get set } }
struct LatestMessageButton: View { let newReplies: Int; let visible: Bool; let enabled: Bool; let action: () -> Void }
```

### 규칙
- 세기: 이전과 지금이 모두 `hasMoreBelow == false`이고 이전에 알던 행이 지금도 하나 이상 있을 때만 센다. 새 답 = (이전에 알던 마지막 행보다 뒤에 있는 새 `isReply` 행) + (이전에 `isReply`가 거짓이던 직원 행이 참이 된 것). `hasMoreBelow == false`이면 지금 목록에 없거나 더는 답이 아닌 id를 뺀다. 재연결로 다시 불러온 경우에도 끝에 붙은 것은 센다.
- 보임 = `hasMoreBelow || (!pinnedToBottom && !following)`. 누르거나 증가를 따라가는 동안(`latestRequested`)에는 숨겨 깜빡이지 않는다.
- 눌림 = `!following && (phase == .idle || (phase == .loadingAbove && !hasMoreBelow))`. `hasMoreBelow`이면 최신부터 다시 불러와야 하는데 로더가 진행 중 요청이 있으면 `reload()`를 무시하므로(`PageLoader.swift`), 그동안은 막는다.
- 자리 잡기(`isMounted`) = `!focusing && (settled || (hasLoadedInitialPage && failed))`.

### 모양
| | 다크 | 라이트 |
|---|---|---|
| 보통 바탕 / 글 / 테두리 | `4A4E59` / 흰색 / `686D7A` | 흰색 / `171717` / `171717` 20% |
| 새 답 바탕·테두리 / 글 | `TerminalPalette.boardBlue` / `0A1A2B` | 같음 |
| 그림자 | 검정 45%, 반경 7, y 4 | `171E2D` 24%, 반경 6, y 3 |

글 12.5 semibold, 꺾쇠 간격 4, 안쪽 여백 왼쪽 12·오른쪽 9, `Capsule`, `.buttonStyle(.hejo)`. 나타남·사라짐은 투명도와 y 8, 0.18초. '동작 줄이기'면 움직임 없이 바꾼다. 사라진 동안에는 누를 수 없고 손쉬운 사용에도 나오지 않는다(뷰를 뺀다). 도움말은 '맨 아래로 가기'.

### `ChatView.swift` 연결(이 대화가 한다)
1. 630행 덮개를 `.bottomTrailing`으로 바꾼다. `reading`을 관찰하는 작은 비공개 뷰 `LatestMessageSlot`이 값을 읽어 `LatestMessageButton`에 넘긴다. 892행의 옛 버튼은 지우고 그 자리(`MessageList` 바로 뒤)에 `private struct LatestMessageSlot: View`를 둔다. `DevFlipTests.swift:890`의 끝 표식을 `private struct LatestMessageSlot`으로 바꾼다. 시작 표식과 검사하는 네 이름은 그대로라 검사 범위는 지금처럼 `MessageList` 전체다.
2. `ChatScrollReading`에 `@Published private(set) var newReplies: Int`와 `UnseenReplies` 상자를 둔다. 값이 달라질 때만 발행한다. `pinnedToBottom`이 참이 되면 비운다.
3. 목록에 `.onChange(of: UnseenReplies.snapshot(of: state), initial: true)`를 단다. `counting = 정착 && !(pinnedToBottom || latestRequested)`. 본문을 그리는 중에는 발행하지 않는다.
4. 누르면 `latestRequested = true`. '동작 줄이기'가 아니고 `!hasRowsBelow && !hasMoreBelow`이면 `reading.glide.arm(now:)`을 부른다. `scrollChanged`는 `entrance.scrolled(top:)`을 먼저 부르고, 이어 `glide.take`가 거리를 내면 `entrance.push.start(거리)`를 부르고 탐침에 적는다. **같은 이동에서 새 말풍선 밀기가 이미 시작됐으면(`push.step.count`가 늘었으면) 그쪽이 우선이고 미끄러짐은 버린다.** 이미 있는 밀어 올리기(`ListPush`)를 다시 쓰므로 스크롤 위치에는 손대지 않는다. 목록이 나타날 때 `probe.push = entrance.push`를 단다.
5. 638행: 앞에 지난 글이 붙었을 때 `pinnedToBottom`이면 보던 자리로 옮기지 않고 `followGrowth()`를 부른다(AC-07).

대안과 기각 이유: 스크롤을 움직임으로 내리기(되돌아감 결함의 원인이었고 60ms 보정과 부딪힘), 옛 버튼 색만 바꾸기(글을 가리는 문제가 남음), 읽음 추적기 `ReplyReadTracker` 쓰기(읽음 여부만 알고 개수가 없으며, 일부만 보여도 읽음이 된다).

## 5. 기존 경로 판정
교체: `LatestMessageButton`(ChatView 안의 옛 뷰는 같은 커밋에서 지운다). 재사용: `ListPush`, `BubbleEntrance.content(of:)`. 시험 한 줄 수정: `DevFlipTests.swift:890`의 끝 표식(지운 이름을 가리킴). `ChatView.swift` 원문을 읽는 다른 시험 중 옛 버튼 이름을 쓰는 것은 없다[확인: 기준 커밋 검색]. 유지: 나머지 전부. 함께 두는 옛 경로 없음.

## 6. 위험도와 증거
일반. 화면 표시만 바뀌고 되돌릴 수 있다. 가장 큰 위험은 스크롤 회귀다. 필요한 증거: 2(모의 서버와 실제 창 시험), 3(빌드한 앱 화면 사진. 다크·라이트, 보통·새 답, 좁은 창).

## 7. 변경 성격
의미 변경(모양, 자리, 새 답 개수, 불러오는 중에도 눌림). `MessageScrollPolicy`의 판정은 동작 보존이며 3절의 기존 시험으로 비교한다. 단 연결 5번은 의미 변경이다: 버튼을 누르지 않아도, 맨 아래에 고정된 채 위 페이지가 붙으면 보던 첫 행 대신 맨 아래를 지킨다. 통합 때 처음 열기(`s16_…`)와 `h3_scrollingToTopAfterSettlingStillLoadsOlderPage`를 따로 돌려 확인한다.

## 8. 수락 시험(기대값 출처: 2절)
| 시험 | 파일 | 덮는 AC |
|---|---|---|
| T-L 순수 규칙 | `Terminal/LatestMessageRulesTests.swift` | 05, 06의 모든 항목, 07·08의 판정, 재연결 뒤 세기, 삭제된 답 빼기, 글자. 04의 `LatestGlide`: 한 번만 냄, 60 한도, 위로 간 이동과 기한 지난 이동은 `nil`, 걸지 않으면 `nil` |
| T-B 버튼 모양 | `Terminal/LatestMessageButtonTests.swift` | 01(높이 30, 두 테마의 바탕색을 픽셀로 비교), 05(파란 바탕), 09, 숨김·막힘일 때 눌리지 않음 |
| T-F 실제 창 흐름 | `Terminal/LatestMessageFlowTests.swift` | 01의 자리(`chat.latest`의 AX 틀과 목록 스크롤 뷰 틀을 견줘 오른쪽 20, 아래 12, 오차 1), 02, 03, 04(`latestGlideProbe`: 보통은 `glides`가 하나이고 0 초과 60 이하이며 `push.step.count`가 1 늘고, 동작 줄이기와 대기 카드에서는 `glides`가 비고 맨 아래에 닿음), 05, 07(`server.gate`로 붙잡고 누름. 맨 아래에 고정된 채 위 페이지가 붙는 경우 포함), 08 |

AC-01의 색과 전체 인상은 T-B의 픽셀 비교에 더해 화면 사진(증거 3)으로 확인한다. 각 시험은 고치기 전 코드나 규칙을 뒤집은 상태에서 실패하는지 이 대화가 대표로 AC-05·07·08에서 확인한다. 누르기는 창에 마우스 이벤트를 보낸다(자기 프로세스에 AXPress를 보내면 시험 실행기가 멈춘다. `Skills/SkillWindowTurn.swift` 참고).

## 9. 작업 나누기
| 갈래 | 담당 파일(접두 `apps/macos/HejoApp/`) | 내용 |
|---|---|---|
| L | `Sources/HejoApp/Terminal/Logic/LatestMessageRules.swift`, `Tests/HejoAppTests/Terminal/LatestMessageRulesTests.swift` | 규칙과 순수 시험 |
| B | `Sources/HejoApp/Terminal/Views/LatestMessageButton.swift`, `Tests/HejoAppTests/Terminal/LatestMessageButtonTests.swift` | 버튼 모양과 시험 |
| F | `Tests/HejoAppTests/Terminal/LatestMessageFlowTests.swift` | 실제 창 시험 |

이 대화만 고치는 파일: `ChatView.swift`, `Tests/HejoAppTests/Terminal/DevFlipTests.swift`(끝 표식 한 줄), `CHANGELOG.md`, `docs/changes/scroll-to-bottom/`. 더 나누지 않는 이유: 제품 코드가 파일 셋뿐이라, 더 쪼개면 같은 파일을 여럿이 고치게 된다.

순서:
1. 이 대화: worktree를 만들고 위 서명을 빈 틀로 넣은 기반 커밋(빌드 통과). 탐침 `LatestGlideProbe`와 환경 값은 틀이 아니라 완성해 넣는다.
2. 세 갈래를 동시에 시작한다. 그동안 이 대화가 `ChatView.swift`를 연결한다.
3. 이 대화: 합친 뒤 새 시험과 3절의 기존 스크롤 시험, `bash scripts/test-app.sh` 전체, `bash scripts/check-private.sh`, 화면 사진, 커밋.

갈래 공통 지시: 담당 파일은 Write/Edit로만 수정한다. 셸로 파일을 고치지 않는다. 커밋하지 않는다. 빌드와 시험은 돌리지 않는다: 같은 `.build`를 서로 기다리게 되고 서버에서 다른 작업들도 빌드 중이다. 이 대화가 한 번에 돌리고, 실패는 그 갈래에 돌려준다.

전체 시험에서 이 변경과 무관해 보이는 실패가 나오면 기반 커밋에서도 실패하는지 견줘 구분하고, 그 결과를 그대로 보고한다.

## 10. 가정·미확정
- [확인] 겹치는 작업: `hejo/smooth-answer-text`(ChatView와 MessageScrollPolicy를 고치는 중, 커밋 전), `hejo/head-wait-flight`와 `hejo/approval-delivery`(ChatView). 모두 main에 없다. 이 작업은 새 파일 위주라 기다리지 않는다.
- [가정] 충돌은 4절의 연결 자리 5곳에 머문다. 틀리면 나중에 합치는 쪽이 T-F와 기존 스크롤 시험을 다시 돌려 찾는다. 다른 브랜치의 파일은 건드리지 않는다.
- [가정] 멀리서 한 번에 내려왔을 때 화면 맨 위에 최대 60pt가 0.3초 동안 비어 보일 수 있다. 화면 사진으로 확인하고, 눈에 띄면 거리를 줄인다(상수 하나).
- [확인] 좁은 라이트 창에서는 버튼이 직원 답 오른쪽 끝을 조금 가린다(시안에서 알린 점).
- 착수를 막는 미확정: 없음.

## 11. 사용자 확인
모양 A2: 사용자가 고름. 불러오는 중에도 눌리게 하기와 실패해도 보이게 하기는 A2를 정한 뒤 권했고 반대가 없었으나 따로 승인받지는 않았다[제안]. 같은 버튼이 제 역할을 하게 하는 범위로 본다. 푸시는 사용자가 화면에서 승인한다.

[인계 전 점검] 기준 커밋의 코드에서 4절의 자리를 직접 확인했다. AC마다 시험이 있다.
