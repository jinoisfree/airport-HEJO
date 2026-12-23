# [설계 인계: WINDOW-ORDER / 앱 창 순서대로 가려지기와 Dock 최소화]

경로 줄임: `S/` = `apps/macos/HejoApp/Sources/HejoApp/`, `T/` = `apps/macos/HejoApp/Tests/HejoAppTests/`.

## 0. 기준

- base_commit: `162eb7858957f62ade003aa921195a0ebeb81680` (원격 main, HEJO 0.8.13). 이 폴더의 브랜치 `hejo/chat-declutter-motion`은 이보다 96커밋 뒤이고 앞선 커밋은 없다. [확인]
- 작업 위치: 새 worktree `../hejo-worktrees/window-order`, 브랜치 `hejo/window-order`. 갈래도 이 폴더 하나를 함께 쓴다. 디스크 여유가 20GB이고 `.build` 하나가 약 2.6GB라 갈래별 worktree는 두지 않는다. [확인]
- 진행 방식: 병렬개발. 문서 버전 2, 2026-12-24(계획 검증 1회차 반영, `plan-review.md`).
- 승인: 요청 범위는 사용자가 승인했다. 아래 "계획이 정한 동작"은 앞선 답변에서 사용자에게 알린 내용이며, 별도 답은 받지 않았다.

## 1. 공식 문서

- 컨트롤 목록: `docs/changes/hejo-v1/controls.md` T6·T7. 계획 담당 소유이므로 이 대화가 고친다.
- 대체되는 옛 기준: `docs/changes/hejo-v1/handoff.md` AC12의 "다른 앱 창 위에 뜬다". 그 파일은 고칠 수 없으므로 이 문서가 **앱 창의 높이에 한해** 대체한다. 모든 Spaces에 나타나기, 포커스를 빼앗지 않기, 펫의 높이는 그대로다.
- 서버 계약(`docs/api-contract.md`): 변경 없음.

## 2. 요구와 수락 기준

요구(사용자): 펫은 맨 위. 앱 창은 다른 앱처럼 순서대로 가려짐. 최소화하면 Dock으로 들어감. 세 손가락 탭 유지.

**계획이 정한 동작**
- 세 손가락 탭·펫 클릭·단축키·메뉴는 같은 규칙을 쓴다. 닫힘 → 연다. 맨 앞 → 닫는다. 가려짐·최소화 → 앞으로 가져온다(첫 탭에 보이지 않는 창이 닫히는 일을 막는다).
- 노란 단추는 최소화, 초록 단추는 최대화와 이전 크기를 오간다.
- 창이 가려지거나 최소화되면 바깥 펫과 말풍선이 나온다.
- 전체 화면 모드에는 고정 핀을 새로 만들지 않는다. 라이트의 핀은 그대로다. 앱은 계속 `.accessory`라 평소 Dock 아이콘과 ⌘Tab 항목은 없다.

| ID | 상황 → 결과 | 구분 | 시험 |
| --- | --- | --- | --- |
| AC1 | 전체 모드와 고정하지 않은 라이트 → 창 높이 `.normal`, 떠 있는 패널 아님. 메뉴 막대와 겹쳐도 같다 | 정상·경계 | `TerminalWindowPolicyTests`, `TerminalWindowMinimumTests` |
| AC2 | 라이트에서 고정 → 지금처럼 `.floating` 또는 메뉴 막대 위 | 회귀 | 같은 파일 |
| AC3 | 창이 어떤 상태든 펫 높이는 `.floating` 이상이고 창보다 높다 | 정상 | `PetWindowStateTests`, `PetDockRealWindowTests` |
| AC4 | 다른 앱의 일반 창이 위에서 가로·세로 8pt 넘게 겹침 → `covered`. 맞닿음·투명 창·자기 앱 창·높이가 다른 창·목록 조회 실패 → `covered` 아님. 실제 창 목록의 좌표를 바꾼 값이 `NSWindow.frame`과 같다 | 정상·경계·실패 | `TerminalWindowStateTests`(순수 계산 + 실제 패널), 실제 앱 확인 ⑦·⑧ |
| AC5 | 토글: closed·minimized·covered → 보임, front → 숨김. 여닫는 중이면 지금처럼 방향만 바꾼다. 앞으로 올렸는데도 계속 가려져 있으면(`raiseFailed`) 다음 토글은 숨김 | 정상·경계·실패 | `PetTerminalFlowTests`, `ControlInventoryMessageTests`, 실제 앱 확인 ⑦·⑧ |
| AC6 | covered·minimized에서 `open()` → 여는 효과와 자리 재계산 없이 앞으로 오고 키 창이 된다. 돌아온 즉시 `isVisible`이 참이라 주제 열기가 이어진다 | 정상 | `PetTerminalFlowTests`, `TerminalWindowOrderTests` |
| AC7 | 다른 앱이 활성일 때 열기(동작 줄이기 켬·끔) → 그 앱 창 위에 보인다 | 정상 | `TerminalWindowOrderTests`, 실제 앱 확인 |
| AC8 | 최소화 → `isMiniaturized`, 상태 `minimized`. 복원 → 최대화·임시 전체 모드를 포함해 최소화 직전 프레임과 모드 그대로 | 정상·경계 | `TerminalWindowOrderTests` |
| AC9 | covered·minimized → 바깥 펫 보임, 답장·허락·질문·통화 말풍선 표시. front로 돌아오면 지금 규칙대로 숨김 | 정상 | `PetWindowStateTests`, `PetPresenceTests` |
| AC10 | covered·minimized에서 `showNotice` → 표시하고 `true`. front → `false` | 정상 | `PetWindowStateTests` |
| AC11 | covered·minimized에서 펫을 끌면 펫만 움직이고 창 프레임·저장 위치는 그대로 | 정상 | `PetWindowStateTests` |
| AC12 | HEJO가 활성 앱이어도 창이 front가 아니면 알림을 버리지 않고 설정한 경로로 보낸다 | 실패 방지 | `WindowSeenConsumersTests` |
| AC13 | 최소화 중에는 조용한 자동 업데이트를 하지 않는다 | 실패 방지 | `WindowSeenConsumersTests` |
| AC14 | 창이 front가 아니면 지금 고른 개발실 작업의 확인 요청도 알린다 | 정상 | `WindowSeenConsumersTests` |
| AC15 | 노란 단추·⌘M → 최소화 한 번, 서버 요청 없음. 초록 두 번 → 저장 크기로 복귀 | 정상 | `ControlInventoryTests`, `TerminalWindowOrderTests`, `MainMenuWindowTests` |
| AC16 | 브라우저 도움 창은 지금처럼 `.floating`으로 맨 앞에 열린다 | 회귀 | `BrowserControlWindowTests` |
| AC17 | 최소화해도 음성 통화는 이어진다(`presentation.onHide`를 부르지 않는다) | 회귀 | `TerminalWindowOrderTests` |

기대값 출처는 사용자 요구, 현재 회귀 기준, 아래 실측이다.

## 3. 유지할 계약

`collectionBehavior` 값, `.nonactivatingPanel`, `canBecomeMain == false`, `becomesKeyOnlyIfNeeded`, `hidesOnDeactivate == false`, UserDefaults 키 전부, 창 자리 저장 규칙, 닫기·열기 효과(0.16초), 빨간 단추 이름 "터미널 닫기"(ui-smoke가 찾는다), 서버 API.

## 4. 책임과 흐름

### 실측 근거 [확인: 같은 스타일의 시험 패널, 제품 앱 아님]

- `.miniaturizable`이 있어야 최소화된다. 끝나면 `isVisible=false`, `isMiniaturized=true`. `miniaturize(nil)` 직후에는 아직 `isVisible=true`라 최종 상태는 `windowDidMiniaturize`에서 정한다.
- 최소화된 창에 `orderFrontRegardless()`를 부르면 약 0.55초 뒤 돌아오고 그때 `isVisible=true`다. `deminiaturize(nil)`은 돌아온 직후 아직 `isVisible=false`라 쓰지 않는다. `.floating` 창도 같다.
- `.normal`에서 `makeKeyAndOrderFront`는 활성 앱 창 **뒤**에 놓인다. 앞서 `orderFrontRegardless()`를 불러도 같다. `orderFrontRegardless()` 다음 `makeKey()`는 맨 앞에 오고 키 창이 된다.
- `NSApp.sendEvent`로 넣은 클릭은 뒤에 있는 패널을 앞으로 올리지 않았다. 실제 마우스 클릭은 [미확인]이다.
- 창 목록 조회 시간은 중앙값 0.46ms, 최대 5.75ms(50회)다.
- 최소화 복원의 약 0.55초는 `orderFrontRegardless()` 호출이 돌아오지 않는 시간이다. **메인 스레드가 그동안 기다린다.** macOS의 복원 효과가 도는 시간이며, 돌아온 즉시 주제를 열 수 있어 받아들인다.
- **창 목록은 앞으로 올린 직후 아직 이전 순서다.** 가려진 창 12회 중 12회, 숨긴 창 12회 중 11회가 낡은 값이었고 최대 26ms 뒤에 맞았다. 그래서 올린 직후의 조회 결과를 상태로 쓰면 안 된다.
- 창 목록 좌표는 주 화면 위 왼쪽이 원점이다. `y = 주 화면 높이 - 목록 maxY`로 바꾼 값이 화면 위쪽에 치우친 패널의 `frame`과 같았다.
- 다른 프로세스의 투명한 전체 화면 크기 창(높이 0, alpha 1)이 위에 있어도 `orderFrontRegardless()` 한 번이면 그 창보다 위로 온다(5회 중 5회).

### 공통 약속 (이 대화가 갈래 시작 전에 커밋한다)

```swift
// S/Terminal/Logic/TerminalWindowState.swift (새 파일)
/// 터미널 창이 사용자에게 어떻게 놓여 있는지. "열려 있음"과 "보고 있음"을 나누는 유일한 기준.
enum TerminalWindowState: Equatable {
    case closed, minimized, covered, front
    static func of(isVisible: Bool, isMiniaturized: Bool, isCovered: @autoclosure () -> Bool) -> TerminalWindowState
    // isMiniaturized → minimized, !isVisible → closed, isCovered → covered, 나머지 front
}
enum WindowCoverage {
    struct Window: Equatable { var ownerPID: pid_t; var layer: Int; var alpha: Double; var bounds: CGRect }
    static let minimumOverlap: CGFloat = 8
    /// 순수 계산. 같은 좌표계의 frame과 above(그 창보다 위의 창)를 받는다.
    static func covers(_ above: [Window], frame: CGRect, ownPID: pid_t) -> Bool
    /// 창 목록 좌표(위 왼쪽 원점) → AppKit 좌표(아래 왼쪽 원점). primaryHeight는 NSScreen.screens[0].frame.maxY.
    static func appKitRect(_ listed: CGRect, primaryHeight: CGFloat) -> CGRect
    /// 실제 조회: CGWindowListCopyWindowInfo([.optionOnScreenAboveWindow, .excludeDesktopElements], 창 번호). 실패하면 false.
    /// ownPID는 시험이 자기 창 두 개로 실제 조회를 확인할 때만 바꾼다.
    @MainActor static func isCovered(_ window: NSWindow, ownPID: pid_t = getpid()) -> Bool
}

// S/Pet/Logic/PetStateSource.swift: PetTerminalHost에 추가하고 기본 구현을 둔다
var windowState: TerminalWindowState { get }             // 기억한 값. 기본: isVisible ? .front : .closed
func refreshWindowState()                                // 지금 다시 계산한다. 기본: 아무 일 없음
var onWindowStateChanged: (() -> Void)? { get set }      // 값이 바뀌었을 때만. 기본: nil
var raiseFailed: Bool { get }                            // 앞으로 올렸는데 확인 시점에도 covered였다. 기본: false

// S/Terminal/Logic/MenuBarCommand.swift
static func next(_ state: TerminalWindowState, raiseFailed: Bool = false) -> TerminalToggle
// front → .hide, covered && raiseFailed → .hide, 나머지 → .show

// S/Terminal/Logic/TerminalPresentation.swift
@ObservationIgnored var windowSeen: () -> Bool = { true }  // 읽을 때마다 상태를 새로 계산해 front인지 답한다. 창 컨트롤러가 잇는다

// S/Terminal/Model/TerminalModel.swift, TerminalAction.swift
@ObservationIgnored var minimizeHandler: (() -> Void)?
case minimizeTerminal    // T7. maximizeTerminal(T6)은 이름을 유지하고 뜻만 "최대화 ↔ 이전 크기"가 된다

// S/Terminal/Window/TerminalWindowController.swift (W 담당 파일. 갈래 시작 전 이 대화가 선언만 한 번 넣는다)
var coverage: @MainActor (NSWindow) -> Bool = { WindowCoverage.isCovered($0) }
var isOpen: Bool { isVisible || panel.isMiniaturized }
```

`show(makeKey:)`의 약속(갈래 W가 구현하고 P가 쓴다): closed면 자리를 정해 보인다. minimized면 자리·모드·`onWillShow`를 건드리지 않고 되살린다. covered면 앞으로 올린다. 세 경우 모두 `orderFrontRegardless()`를 쓰고 필요할 때 `makeKey()`를 부른다. 돌아올 때 `isVisible`은 참이고 `windowState`는 `.front`다.

**올린 뒤의 상태 규칙(W):** 창을 올리면 조회하지 않고 `.front`로 기록한다. 그 뒤 0.25초(실측 최대 26ms의 약 10배) 동안은 `refreshWindowState()`가 불려도 `covered`로 바꾸지 않는다. 최소화·숨김은 바로 반영한다. 0.25초 뒤 한 번 새로 계산하고, 그때도 covered면 상태를 `covered`로 바꾸고 `raiseFailed = true`로 둔다. front·closed·minimized가 되거나 다른 앱이 활성화되면 `raiseFailed`를 지운다. 이 규칙으로 올릴 수 없는 창이 위에 있어도 다음 탭으로 닫을 수 있다.

공통 커밋에서는 옛 `next(isVisible:)`, `restoreTerminalSize`, `restoreSizeHandler`를 남겨 빌드가 깨지지 않게 하고 `restoreTerminalSize`는 임시로 T6에 묶는다. **갈래 통합 직후 이 대화가 셋을 모두 지운다.** 최종 결과에 이중 경로를 남기지 않는다.

### 흐름

`TerminalWindowController`가 상태를 계산하고 기억한다. 계산 시점은 show·hide 끝, 최소화·복원 알림, 가림 알림, 키 창이 될 때, 펫 쪽의 1초 타이머와 다른 앱 활성화 알림, 토글·열기 직전이다. 창 이동 알림마다 계산하지 않는다. 바뀌면 `onWindowStateChanged`를 부른다. `presentation.windowSeen()`은 읽을 때 새로 계산하므로 펫이 시작되지 못해 1초 타이머가 없어도 알림·개발실 소비자가 낡은 값을 읽지 않는다. 소비자는 "수명"(`isVisible`, 자리 저장·전환·붙이기 쓰기)과 "보고 있음"(`windowState == .front`) 중 하나만 고른다.

`occlusionState`만 쓰지 않는 이유: 창이 1252×680 이상으로 커서 대개 일부만 가려지는데, 일부라도 보이면 `.visible`로 남는다.

## 5. 기존 경로 판정

| 경로 | 판정 |
| --- | --- |
| `TerminalWindowPolicy.level`의 전체 모드 항상 위 | 제거. `.light && pinned`일 때만 높인다 |
| `makeKeyAndOrderFront`로 터미널 보이기 | 교체. `orderFrontRegardless` + `makeKey` |
| `TerminalToggle.next(isVisible:)` | 교체. `next(_:)` 하나로 펫 흐름과 컨트롤러가 함께 쓴다 |
| `restoreTerminalSize`·`restoreSizeHandler` | 제거. 초록 단추의 전환에 통합. `restoreUserSize()`는 컨트롤러 안에서 유지 |
| ui-smoke의 M1(`scripts/ui-smoke/run.sh` 873~876행) | 교체. 메뉴 토글 한 번에 숨는다고 가정한다. 다른 앱에 가려져 있으면 첫 토글은 앞으로 가져오기이므로 "최대 두 번 안에 숨는다"로 바꾸고 README·checklist의 설명도 맞춘다 |
| 하위 계산의 매개변수 이름 `terminalOpen` | 유지. 시험까지 약 100곳이 쓰고 계산은 같다. 뜻이 "사용자가 창을 보고 있음"이 됐다는 주석을 선언마다 고친다 |
| 펫 높이 규칙(`PetWindowPolicy`) | 유지. 창이 `.normal`이면 펫은 `.floating` |
| 읽음 표시(`ChatView`의 `appearsActive`) | 유지. 다른 앱을 누르면 키 창이 아니게 된다. 실제 앱에서 확인한다 |

## 6. 위험도와 증거

- 일반. 저장 형식·서버·권한 변경이 없고 커밋 되돌리기로 복구된다.
- 필요한 증거: 자동 시험, 실제 `NSPanel` 시험, 실제 앱 화면 확인(아래 8절).
- 구현 전 별도 검토: 시작 화면에서 켠 계획 검증으로 대신한다.

## 7. 변경 성격

의미 변경. 비교 기준은 AC2·AC16·AC17과 3절 목록이다.

## 8. 수락 시험과 점검

상태: 전부 명세만 있음. 코드 작성·실행 [미실행].

- 자동: 갈래별 시험 → 통합 뒤 HejoApp 전체 시험.
- 전체 시험은 한 번 빌드한 뒤 `bash scripts/test-app.sh --skip-build --filter …`로 서로 의존하지 않는 묶음으로 나눠 동시에 돌린다. 묶음 전체가 모든 시험을 덮는지 `swift test list`의 목록과 대조한다. 동시 폭의 합은 논리 코어 수를 넘기지 않는다. 실제 창을 쓰는 묶음은 서로 겹치면 포커스와 창 순서가 흔들리므로 한 묶음에 모은다. SwiftPM 잠금 때문에 동시에 돌지 않으면 순서대로 돌리고 그 사실을 적는다.
- 저장소 검사: `bash scripts/check-private.sh`, `python3 -I scripts/check-examples.py`.
- 실제 앱 확인: `scripts/ui-smoke`처럼 시험용 번들 ID와 임시 설정으로 띄워 ① 다른 앱에 가려짐 ② 가려진 창의 빈 곳 클릭 ③ Dock 최소화와 Dock에서 복원 ④ 다른 앱 전체 화면에서 열기 ⑤ 가려진 동안 펫·말풍선 ⑥ Finder에서 파일 끌어 놓기 ⑦ 화면에 **겹치지 않는** 다른 앱 창이 있을 때 토글 한 번에 닫힘(세로로만 어긋난 배치를 포함) ⑧ 가려짐 → 토글 → 앞으로 → 토글 → 닫힘을 본다. ⑦·⑧은 메뉴 토글과 세 손가락 탭 둘 다로 본다. 세 손가락 탭은 실제 트랙패드가 필요해 자동으로 할 수 없으면 [미실행]으로 두고 사용자 확인 항목으로 보고한다. ⑨ Dock 설정 '윈도우를 응용 프로그램 아이콘으로 최소화'를 켠 경우도 확인 대상이다. HEJO는 평소 Dock 아이콘이 없어 그 설정에서 어디로 들어가는지 모른다[미확정]. 이 Mac에서는 꺼져 있고(설정값 없음), 바꾸려면 사용자의 Dock을 다시 시작해야 하므로 임의로 바꾸지 않는다. 되돌아오는 길은 세 손가락 탭·펫·메뉴로 항상 남는다. 설치된 앱과 사용자 설정은 건드리지 않는다. 이 환경에서 할 수 없는 항목은 [미실행]으로 보고하고 사용자가 해 볼 순서를 적는다.

## 9. 작업 범위와 갈래

병렬 갈래: 있음. 공통 약속 커밋 뒤 W·P·C·N이 동시에 시작한다. 갈래 사이 선행은 없고 가장 긴 사슬은 "공통 약속 → 갈래 → 통합"이다. 갈래는 코드와 시험만 쓰고 빌드하지 않는다(같은 폴더에서 남의 미완성 코드가 섞이고 빌드 잠금이 겹친다). 빌드·시험·수정 조율은 이 대화가 한다.

모든 하위 에이전트 지시에 넣을 문장: "담당 파일은 Write/Edit로만 수정한다. 셸로 파일을 고치지 않는다."

### 이 대화 전용(sharedFiles)

`S/Terminal/Logic/TerminalWindowState.swift`(새), `S/Pet/Logic/PetStateSource.swift`, `S/Terminal/Logic/MenuBarCommand.swift`, `S/Terminal/Logic/TerminalPresentation.swift`, `S/Terminal/Model/TerminalModel.swift`, `S/Terminal/Model/TerminalAction.swift`, `T/Terminal/TerminalWindowStateTests.swift`(새), `T/Terminal/ControlInventoryMessageTests.swift`, `docs/changes/hejo-v1/controls.md`(13·14행의 T6·T7과 62행의 연결표), `CHANGELOG.md`, `scripts/ui-smoke/run.sh`·`README.md`·`checklist.md`, 이 작업 문서 폴더.

`TerminalWindowStateTests`에는 실제 패널 시험을 넣는다. ① 화면 위쪽에 치우친 패널의 목록 좌표를 바꾼 값이 `frame`과 같다. ② 자기 창 두 개와 다른 `ownPID`로 실제 조회해, 위쪽에서 겹치면 covered이고 세로로 뒤집힌 자리에만 있으면 아니다. 세로축을 잘못 바꾸면 ②가 실패한다.

### W 창 높이·최소화·앞으로 가져오기 (어려움) — AC1·2·6·7·8·15·17

파일: `S/Terminal/Logic/TerminalWindowPolicy.swift`, `S/Terminal/Window/TerminalWindowController.swift`, `T/Terminal/TerminalWindowPolicyTests.swift`, `T/Terminal/LightAppearanceTests.swift`, `T/Window/TerminalWindowMinimumTests.swift`, `T/Pet/TerminalWindowResizeTests.swift`, `T/Window/TerminalWindowOrderTests.swift`(새)

1. `level`은 `mode == .light && pinned`가 아니면 `.normal`. `styleMask`에 `.miniaturizable`. 신호등 단추는 계속 숨긴다. `panel.title = "HEJO"`(제목은 보이지 않고 Dock과 Mission Control에 쓰인다).
2. `windowState`, `refreshWindowState()`, `onWindowStateChanged`, `raiseFailed`를 4절의 "올린 뒤의 상태 규칙"대로 구현하고 `init` 끝에서 한 번 계산한다. `coverage`와 `isOpen`은 공통 커밋에 이미 있다. `presentation.windowSeen`을 잇는다. 상태 규칙의 시계와 0.25초 뒤 확인은 시험이 넘길 수 있게 한다.
3. `show(makeKey:)`를 4절 약속대로 바꾼다. `toggle()`은 상태를 새로 계산하고 `TerminalToggle.next(_:raiseFailed:)`를 쓴다.
4. `minimize()`: 보일 때만 진행 중인 모드 전환을 취소하고 `panel.miniaturize(nil)`. `hide()`와 `presentation.onHide`는 부르지 않는다. `model.minimizeHandler`에 잇는다. `TerminalPanel.performMiniaturize`도 같은 길로 보낸다(신호등이 숨겨져 있어 기본 동작에 기대지 않는다). ⌘M 항목이 켜지도록 유효성 검사도 맞춘다.
5. `toggleMaximize()`: 지금 프레임이 최대화 목표(보이는 영역을 최소 크기 이상으로 맞춘 값)와 1픽셀 안에서 같으면 `restoreUserSize()`, 아니면 `maximize()`. `preMaximizeFrame` 유무로 판단하지 않는다(최대화 뒤 끌어도 남는다). `maximizeHandler`에 잇고 `restoreSizeHandler` 연결은 없앤다.
6. `windowDidMiniaturize`·`windowDidDeminiaturize`·`windowDidChangeOcclusionState`·`windowDidBecomeKey`에서 상태를 새로 계산한다. 복원 때 화면 구성이 바뀌어 창이 어느 보이는 영역에도 들어 있지 않으면 `updateScreens()`를 부른다.
7. `TerminalPanel.sendEvent`의 왼쪽 누름에서 높이가 `.normal`이면 `orderFrontRegardless()`를 먼저 부르고 상태를 새로 계산한다. 포커스 규칙은 바꾸지 않는다.
8. 자동 시험에서는 `coverage`를 바꿔 화면의 다른 앱에 결과가 흔들리지 않게 한다. 기존 t7 시험 중 복원 계산은 `t6_` 이름으로 옮긴다.

### P 펫·말풍선·여닫기 (어려움) — AC3·5·6·9·10·11

파일: `S/Pet/Logic/PetTerminalFlow.swift`, `S/Pet/Logic/PetPresence.swift`, `S/Pet/Window/PetController.swift`, `S/Pet/Views/PetView.swift`, 주석만 고칠 `S/Pet/Logic/PetTerminalDocking.swift`·`S/Pet/Logic/PetBubbleNotice.swift`·`S/Pet/Logic/PetPoseEngine.swift`·`S/Pet/Views/BubbleReply.swift`, `T/Pet/PetTerminalFlowTests.swift`, `T/Pet/PetPresenceTests.swift`, `T/Pet/PetTerminalDockingTests.swift`, `T/Pet/LightModePetTests.swift`, `T/Window/PetDockRealWindowTests.swift`, `T/Window/PetOpenTimingTests.swift`, `T/Pet/PetWindowStateTests.swift`(새)

1. `PetTerminalFlow`: `isOpenOrOpening`(수명)은 유지하고 `isSeen = running?.opening ?? (host.windowState == .front)`를 더한다. `toggle()`은 여닫는 중이면 지금처럼 뒤집고, 아니면 `host.refreshWindowState()` 뒤 `TerminalToggle.next(_:raiseFailed:)`를 따른다. `open()`은 closed면 지금 흐름, covered·minimized면 효과 없이 `applyAppearance(.identity)` → `host.show(makeKey: true)` → `onShown` → `onSettled(true)`다. `onWillOpen`은 부르지 않는다.
2. `PetController`에서 `isSeen`을 쓰는 곳: 말풍선 엔진의 `terminalOpen`, `pet.terminalOpenProvider`, `PetPresence.hidden`, `showNotice`, `docking.isOpen`, `placePet`의 붙은 배치 선택, 우클릭 메뉴 제목("터미널 닫기"는 앞에 있을 때만).
3. `host.onWindowStateChanged`에서 `onSettled`와 같은 정리(refresh, 말풍선 자리를 넣은 재배치, 높이, 붙이기)를 한다. 여닫는 중이면 `onSettled`에 맡긴다. 되먹임이 생기지 않게 값이 바뀔 때만 한 번 돈다. `tearDown()`에서 끊는다.
4. 1초 타이머와 `NSWorkspace.didActivateApplicationNotification`에서 `host.refreshWindowState()`를 부른다. `refresh()` 자체에는 넣지 않는다(답이 흐르는 동안 자주 불린다).
5. 끌기 도중 붙은 상태가 바뀌면 펫만 움직이고 창 자리는 저장하지 않는다. `drag(to:)`가 이미 붙어 있지 않으면 `dragStart`를 끊으므로 `PetTerminalDocking`의 계산은 바꾸지 않는다.
6. 매개변수 이름 `terminalOpen`은 두고, 선언과 설명의 "터미널이 열려 있으면"을 "사용자가 창을 보고 있으면"으로 고친다. 실제 창 시험은 `terminal.coverage = { _ in false }`로 고정한다.

### C 단추와 ⌘M (단순) — AC15

파일: `S/Terminal/Views/TerminalRootView.swift`, `S/App/MainMenu.swift`, `T/Terminal/ControlInventoryTests.swift`, `T/Terminal/MainMenuWindowTests.swift`(새)

1. 노란 단추: `.minimizeTerminal`, 이름 "창 최소화". 초록 단추: `.maximizeTerminal`, 이름 "창 최대화·이전 크기". 빨간 단추는 그대로. 전체·라이트가 같은 단추를 쓴다.
2. 주 메뉴에 "창" 메뉴를 더하고 "최소화"(⌘M, `performMiniaturize:`, 대상 없음)를 넣는다. 편집 메뉴와 그 순서는 그대로다.
3. t7 시험을 최소화(처리기 한 번, 서버 요청 없음)로 바꾼다. 메뉴 항목의 키·동작·대상을 시험한다.

### N 알림·업데이트·개발실·보조 창 (보통) — AC12·13·14·16

파일: `S/App/AppDelegate.swift`, `S/Update/AppUpdaterWiring.swift`, `S/Settings/Services/SystemServices.swift`, `S/Studio/Workspace/StudioWorkspace.swift`, `S/Studio/Workspace/StudioWorkspaceModel.swift`, `S/Studio/Workspace/StudioLeadWorkspace.swift`, `S/Terminal/Views/BrowserControlWindow.swift`, `T/BrowserControlWindowTests.swift`, `T/Window/WindowSeenConsumersTests.swift`(새)

1. `SystemAppActivity`가 `terminalSeen` 클로저를 받아 `isActive`를 "앱이 활성이고 창이 앞"으로 계산한다. `SettingsServices.system(makeStatusMenu:terminalSeen:)`로 넘기고 `AppDelegate`가 `presentation.windowSeen()`에 잇는다. 알림 정책과 프로토콜은 그대로 둔다.
2. `AppUpdaterWiring`은 `terminal.isVisible` 대신 `terminal.isOpen`을 넘긴다. 업데이트 결과 말풍선이 거절될 때 시스템 알림으로 가는 길은 유지한다.
3. `StudioWorkspaceModel`에 `windowSeen: () -> Bool = { true }`를 두고 화면이 나타날 때 `presentation.windowSeen()`에 잇는다. `observeAttention`은 `visible && windowSeen() && 고른 작업`일 때만 알림을 줄인다.
4. `BrowserControlWindow`는 메인 창 높이를 물려받지 않고 `.floating`으로 열고 `orderFrontRegardless()` 다음 `makeKey()`를 부른다. 지금과 같은 높이다. 잠깐 쓰는 창이고 뒤로 숨으면 다시 꺼낼 단추가 없기 때문이다.
5. `AppDelegate.applicationShouldHandleReopen`: 창이 covered·minimized면 앞으로 가져오고 `false`, 아니면 기본 동작대로 `true`.

### 하지 않는 일

전체 모드 고정 핀, 상시 Dock 아이콘과 ⌘Tab, ⌘W, Spaces 동작 변경, 펫에 파일 놓기, 시스템 알림을 눌러 주제 열기, `VERSION` 변경, 서버·플러그인 변경.

### 통합 순서(이 대화)

worktree 생성 → 공통 약속 커밋 → 갈래 4개 동시 실행 → 차이 검토와 범위 대조 → 옛 이름 3개 제거, `ControlInventoryMessageTests`·`controls.md`·`CHANGELOG.md` 갱신 → 빌드 → 시험 → 실제 앱 확인 → 검사 → 커밋 → 푸시 승인 요청. 갈래 코드 오류는 그 갈래 담당에게 돌려보내거나, 갈래가 끝난 뒤 이 대화가 고친다.

## 10. 가정·미확정

- [미확정] 실제 마우스로 가려진 패널의 빈 곳을 눌렀을 때 앞으로 오는지. W-7이 어느 쪽이든 앞으로 오게 하며 실제 앱에서 확인한다.
- [미확정] 다른 앱의 전체 화면 Space에서 `.normal` 창이 그 앱 위에 보이는지. 보이지 않으면 창 높이를 임의로 올리지 않고 결과와 선택지를 사용자에게 보고한다.
- [가정] 다른 앱이 스스로 창을 겹치게 옮기면 알림이 없으므로 펫은 최대 1초 뒤 나타난다.
- [가정] 일부만 가려져도 펫이 나오므로 창 안 관제실의 펫과 함께 보일 수 있다. 말풍선을 놓치지 않는 쪽을 택했다.
- [가정] 다른 앱이 자기 창을 계속 다시 맨 위로 올리면 창은 앞에 왔다가 다시 가려진다. 이때 탭은 계속 앞으로 가져오기다. 빨간 단추로 닫을 수 있다.
- 착수를 막는 미확정은 없다.

## 11. 사용자 확인

요청 문장으로 범위를 승인했다. 2절의 "계획이 정한 동작"은 앞선 답변에서 알렸고, 그 뒤 시작 화면으로 개발을 시작했다.
