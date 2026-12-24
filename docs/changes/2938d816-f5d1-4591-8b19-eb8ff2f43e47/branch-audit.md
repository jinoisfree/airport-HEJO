# 미병합 브랜치 조사 기록

2026-12-24, 기준 `origin/main` `23c24826`. 브랜치마다 읽기 전용 조사 담당 하나가 작업 문서와 diff를 읽고 적었다. 시험·빌드는 실행하지 않았다. 수치는 각 브랜치 문서의 기록이다.

쓰는 곳: [handoff.md](handoff.md)의 병합 차례와 갈래별 지시가 이 문서의 '충돌 파일 의도'와 '뜻이 부딪힐 수 있는 곳'을 근거로 삼는다.

## hejo/latest-button (`7ac302b0`)

조사 분류: **완료**

채팅을 위로 올려 읽을 때 뜨던 '최신 메시지로 이동' 단추가 가운데 아래에서 오른쪽 아래로 옮겨지고, 바탕과 색이 다른 '맨 아래' 글자 알약 모양(그림자 포함)으로 바뀐다. 올려 읽는 동안 직원의 새 답이 오면 파란 '새 답 N개'(100개부터 '99+개')로 바뀌고, 누르면 짧게 미끄러지며 맨 아래로 간다('동작 줄이기'를 켰거나 글 아래에 대기 카드 등이 있으면 바로 이동). 지난 글을 불러오는 중이거나 불러오기에 실패했을 때도 버튼을 쓸 수 있다. 버튼을 누르지 않아도, 맨 아래를 보고 있을 때 지난 글이 앞에 붙으면 맨 아래에 머문다. 새 답 개수는 메모리에만 있고 주제를 나갔다 오면 0부터다.

### 분류 근거

범위: origin/main(23c24826)보다 3커밋 앞섬(ab4c56f0 공통 틀, c3784979 기능, 7ac302b0 문서), 뒤처짐 없음, worktree 깨끗함. 문서는 (latest-button 작업 사본)/docs/changes/scroll-to-bottom/ 에 brainstorm.md, handoff.md, plan-review.md, impl-report.md, 시안·사진만 있다. verdict.md는 브랜치에 없다(ls-tree 확인). 따라서 '완료'는 구현 담당의 자체 보고에 근거한 판정이며, 구현 결과에 대한 독립 검증 판정 기록은 없다.

(1) 계획 검증 — plan-review.md: "## 1회차: BLOCKED" 뒤 "## 2회차: APPROVED ... 계획과 handoff.md는 바꾸지 않는다. 권고 한 건은 계획 안의 구현 지시로 처리한다." 검증 주체(어느 모델·누구)는 문서에 적혀 있지 않다(미확인).

(2) 구현 결과 — impl-report.md(자체 점검): "제품 코드는 커밋 ab4c56f0(공통 틀)과 c3784979(기능)에 있다", "## 검사(커밋 c3784979)" 표에 "새 시험 5묶음 47개 | 통과", "scripts/test-app.sh --skip RecallEgoDownloadTests | 3,192개 통과", "RecallEgoDownloadTests 7개 따로 | 통과", "규칙 망가뜨리기(AC-05·06·07·08) | 해당 시험이 모두 실패함", "화면 사진(다크·라이트, 520·340pt, 미끄러지는 장면) | 직접 확인. 맨 위 빈칸 없음". 미완료·부분 완료라는 문구는 없다. 커밋 세 개의 Co-Authored-By는 Claude Opus 5.6이다.

(3) 내가 직접 확인한 것: 새 시험 파일 세 개의 @Test 선언 수는 26+6+15=47로 보고와 맞는다. 시험은 실행하지 않았다(읽기 전용 조사).

### 릴리스를 막는 근거

- 없음

### 남은 문제와 미확인

- verdict.md가 브랜치에 없다. 구현 결과에 대한 독립 검증 판정 기록이 없고, impl-report.md의 검사 결과는 구현 담당의 자체 점검이다.
- 사용자 승인 미확정(handoff.md 11절): "불러오는 중에도 눌리게 하기와 실패해도 보이게 하기는 A2를 정한 뒤 권했고 반대가 없었으나 따로 승인받지는 않았다[제안]". 모양 A2만 "사용자가 고름"으로 적혀 있다.
- 푸시 승인 대기(handoff.md 11절): "푸시는 사용자가 화면에서 승인한다." 승인됐다는 기록은 문서에 없다.
- handoff.md 7절이 요구한 통합 때 확인: "통합 때 처음 열기(s16_…)와 h3_scrollingToTopAfterSettlingStillLoadsOlderPage를 따로 돌려 확인한다." impl-report.md에는 전체 3,192개 통과만 있고 이 둘을 따로 돌린 기록은 없다(미기록). 통합 뒤 다시 돌려야 한다.
- 불안정 시험(impl-report.md, 이번 변경과 무관하다고 적힘): "s16_realFlowEmptyListThenFirstPageShowsLastRowsAndRetry는 바쁠 때 가끔 실패한다. 같은 경쟁 조건에서 기반 커밋과 변경본이 똑같이 36번 중 4번, 같은 값으로 실패했다."
- 전체 시험이 한 번에 돌지 않았다(impl-report.md): "첫 전체 실행은 RecallEgoDownloadTests.processDeadlineEvenWithBlockedInput이 자식 프로세스의 종료를 끝없이 기다려 중단했다. 그래서 따로 돌렸다." 전체는 --skip RecallEgoDownloadTests로 돌린 결과다.
- handoff.md 9절 순서 3이 요구한 bash scripts/check-private.sh 실행 결과가 impl-report.md 검사 표에 없다(미기록).
- 남은 가정(handoff.md 10절): "[가정] 충돌은 4절의 연결 자리 5곳에 머문다. 틀리면 나중에 합치는 쪽이 T-F와 기존 스크롤 시험을 다시 돌려 찾는다." 다른 브랜치와 합친 상태의 시험은 기록에 없다.
- 알려진 화면 한계(handoff.md 10절): "[확인] 좁은 라이트 창에서는 버튼이 직원 답 오른쪽 끝을 조금 가린다(시안에서 알린 점)."
- 계획과 달라진 구현(impl-report.md '계획과 달라진 점'): evaluatePinned가 정착 전에는 직전 값을 쓰지 않고 실제 거리로 고정을 정함(AC-08 결함 수정, 계획에 없던 변경), LatestGlide.take에 alreadyPushed 인자 추가(고정 서명과 다름), 그림자를 뒤에 깐 불투명 층으로 옮김. 이 변경들에 대한 계획 검증자의 재검토 기록은 없다.
- 범위 밖으로 남긴 것(handoff.md 2절): 웹앱, 개발실 뒷면 채팅. hasMoreBelow 상태에서 온 답은 세지 않음. 맨 아래에서 활동 단계를 펼쳐 끝이 화면 밖으로 나간 경우 버튼이 안 뜨는 기존 규칙은 그대로.

### 계약 변경

- 없음

### 저장 구조 변경

- 없음

### 기록된 시험

- 새 시험 5묶음 47개: 통과 (impl-report.md, 커밋 c3784979). 묶음은 UnseenRepliesTests·LatestMessageRulesTests·LatestGlideTests(LatestMessageRulesTests.swift, @Test 26개), LatestMessageButtonTests(6개), LatestMessageFlowTests(15개)
- scripts/test-app.sh --skip RecallEgoDownloadTests: 3,192개 통과 (impl-report.md)
- RecallEgoDownloadTests 7개 따로: 통과 (impl-report.md). 첫 전체 실행은 processDeadlineEvenWithBlockedInput이 끝없이 기다려 중단했다고 적힘
- 규칙 망가뜨리기(AC-05·06·07·08): 해당 시험이 모두 실패함 = 시험이 결함을 잡는다는 확인 (impl-report.md)
- 화면 사진(다크·라이트, 520·340pt, 미끄러지는 장면): 직접 확인, 맨 위 빈칸 없음 (impl-report.md, result.png)
- s16_realFlowEmptyListThenFirstPageShowsLastRowsAndRetry: 기반 커밋과 변경본 모두 36번 중 4번 실패(같은 값) — 이번 변경과 무관하다고 기록 (impl-report.md)
- 기록 없음: bash scripts/check-private.sh, python3 -I scripts/check-examples.py, h3_scrollingToTopAfterSettlingStillLoadsOlderPage 단독 실행 결과는 문서에 없다
- 이 조사에서는 어떤 시험도 실행하지 않았다(읽기 전용)

### CHANGELOG에 더한 줄

- - 채팅을 위로 올리면 오른쪽 아래에 '맨 아래' 버튼이 또렷하게 보인다. 읽는 동안 새 답이 오면 '새 답 N개'로 바뀌고, 누르면 맨 아래로 간다. 지난 글을 불러오는 중이거나 불러오지 못했을 때도 쓸 수 있다.

### 충돌 파일 의도

#### `apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatView.swift`

모두 struct MessageList와 그 바로 뒤 두 타입 안의 변경이다(+73/-34줄 규모, 줄 번호는 이 브랜치 HEAD 기준).

1) MessageList 속성(524~545행 부근): pinnedToBottom의 setter가 값이 참으로 바뀔 때 scrollReading.clearReplies()를 부른다(맨 아래에 닿으면 새 답 수 0). `@Environment(\.latestGlideProbe) private var glideProbe` 한 줄 추가(시험용 탐침, 기본 nil). 주석 두 곳의 단추 이름을 '맨 아래로 가기'로 바꿈.

2) body의 수정자 사슬(630~660행 부근): `.onChange(of: state.failure)` 뒤에 차례로 (a) `.onAppear { glideProbe?.push = entrance.push }`, (b) `.onChange(of: UnseenReplies.snapshot(of: state), initial: true)`에서 scrollReading.observeReplies(counting: 정착 && !pinnedToBottom && !latestRequested), (c) 덮개를 `.overlay(alignment: .bottom)`에서 `.bottomTrailing`으로 바꾸고 조건을 LatestMessageRules.isMounted(settled, focusing, hasLoadedInitialPage, failed)로, 내용을 LatestMessageSlot(reading, hasMoreBelow, phase, following: latestRequested)로 교체. 누를 때 `if !reduceMotion, !hasRowsBelow, !state.hasMoreBelow { scrollReading.glide.arm(now: .now) }`를 먼저 하고 `latestRequested = true`. 여백은 `.padding(.trailing, BubbleMetrics.listHorizontalPadding).padding(.bottom, 12)`.

3) `.onChange(of: state.items.first?.id)`(앞에 지난 글이 붙었을 때): if 하나를 guard + 두 갈래로 바꿈. `pinnedToBottom || latestRequested`이고 `!state.hasMoreBelow`이면 followGrowth()(맨 아래 유지), 아니고 `!latestRequested`이면 기존대로 proxy.scrollTo(viewport.first?.id ?? old, anchor: .top). 이것은 의미 변경이다(handoff 7절).

4) scrollChanged(849행 부근): 순서가 중요하다. `let pushes = entrance.push.step.count` → `entrance.scrolled(top:)` → `reading.glide.take(from: reading.top, to: sample.top, alreadyPushed: entrance.push.step.count != pushes, now:)` → 거리가 나오면 `entrance.push.start(distance)`와 `glideProbe?.record(distance)` → 그 뒤에 `reading.top = sample.top`. take는 움직일 때마다 반드시 부르고(R5), reading.top을 새 값으로 덮기 전에 불러야 한다.

5) evaluatePinned(874행 부근): `let settled = MessageScrollPolicy.isSettled(...)`를 만들고 pinnedToBottom(previous:viewportMoved:distance:)에 `viewportMoved: moved || !settled`를 넘긴다(정착 전에는 직전 값을 믿지 않음, AC-08 결함 수정). 이어지는 if 조건의 `settledTopicID == topic.id`를 `settled`로 바꿈.

6) MessageList 바로 뒤: `private struct LatestMessageButton`(옛 단추, palette·Label '최신 메시지로 이동')을 지우고 같은 자리에 `private struct LatestMessageSlot: View`를 둠. 새 LatestMessageButton은 별도 파일 Views/LatestMessageButton.swift의 모듈 수준 타입이다.

7) ChatScrollReading: `var glide = LatestGlide()`, `@Published private(set) var newReplies = 0`, `private var replies = UnseenReplies()`, observeReplies/clearReplies/publishReplies(값이 달라질 때만 발행) 추가.

합칠 때 지킬 점:
- 옛 `private struct LatestMessageButton`은 양쪽을 남기면 안 된다. 남으면 ChatView.swift 안에서 새 모듈 타입을 가려 LatestMessageSlot의 호출(newReplies/visible/enabled)이 컴파일되지 않는다. 다른 브랜치가 옛 단추 본문이나 옛 덮개(`disabled: latestRequested || state.phase != .idle`)를 고쳤다면 그 의도를 LatestMessageRules/LatestMessageButton.swift 쪽으로 옮겨야 한다.
- `private struct LatestMessageSlot`은 MessageList 바로 뒤에 있어야 한다. DevFlipTests.swift:890이 `struct MessageList: View {`부터 `private struct LatestMessageSlot`까지를 잘라 검사한다. 그 사이에 다른 타입을 끼우거나 이름을 바꾸면 시험 범위가 달라지거나 실패한다.
- 2)~5)는 다른 브랜치의 같은 수정자·함수 변경과 양쪽 모두 남겨야 한다. 특히 prepend onChange와 evaluatePinned, scrollChanged는 스크롤을 고치는 다른 작업과 겹칠 가능성이 높고, 한쪽 버전으로 통째로 고르면 AC-07(맨 아래 유지)·AC-08(실패 때 버튼)·AC-04(한 번만 미끄러짐)가 조용히 사라진다.
- 관찰 구조를 지킨다: ChatScrollReading을 관찰하는 뷰는 LatestMessageSlot 하나뿐이어야 하고, 목록 본문이 pinnedToBottom/newReplies 때문에 다시 그려지면 안 된다(handoff 3절).
- 스크롤 자체에는 움직임을 넣지 않는다(scrollTo는 즉시). 미끄러짐은 기존 ListPush(entrance.push)만 다시 쓴다.
- ChatScrollReading에 다른 브랜치가 필드를 더했다면 모두 남긴다(순서는 무관).

### 뜻이 부딪힐 수 있는 곳

- 겹치는 브랜치(handoff.md 10절, 작성 시점 기준): hejo/smooth-answer-text(ChatView.swift와 MessageScrollPolicy.swift 수정), hejo/head-wait-flight와 hejo/approval-delivery(ChatView.swift 수정). 이 브랜치들의 실제 내용은 이번 조사에서 읽지 않았다(미확인).
- 미끄러짐은 기존 밀어 올리기 장치에 얹혀 있다: ListPush.step.count가 늘었는지로 '새 말풍선이 이미 밀었다'를 판단하고, 기한은 BubbleEntrance.pushWindow(500ms)다. brainstorm.md는 smooth-answer-text가 "이동 거리를 변환으로 되돌려 그려 부드럽게 미는 방식"이라고 적는다. 그 브랜치가 ListPush·BubbleEntranceTracker.scrolled·pushWindow의 뜻을 바꾸면 글자 충돌 없이도 두 번 밀리거나 안 밀릴 수 있다. 합친 뒤 LatestMessageFlowTests의 ac04_* 와 LatestGlideTests를 다시 돌려야 한다.
- 이 브랜치는 MessageScrollPolicy.swift를 고치지 않았지만 그 함수에 기대고 넘기는 값을 바꿨다: isSettled, keepsPositionOnPrepend, lostBottom, pinnedToBottom(previous:viewportMoved:distance:)에 viewportMoved로 `moved || !settled`를 넘긴다. 다른 브랜치가 이 함수의 서명·뜻을 바꾸면 AC-08 수정이 깨질 수 있다.
- 의미 변경이 기존 동작과 부딪힐 수 있는 곳: 맨 아래에 고정된 채 위 페이지가 붙으면(버튼을 누르지 않아도) 보던 첫 행 대신 맨 아래를 지킨다. handoff 7절은 통합 때 s16_…(처음 열기)와 h3_scrollingToTopAfterSettlingStillLoadsOlderPage를 따로 돌리라고 적는다. 유지 대상 기존 시험: MessageFollowScrollTests, MessageListScrollTests, ChatLayoutHangTests, BubbleEntranceTests, BubbleEntranceListTests.
- 같은 화면 배치: 버튼이 대화 목록의 오른쪽 아래(오른쪽 20, 아래 12)로 옮겨졌다. 다른 브랜치가 목록 아래쪽·오른쪽 아래에 덮개나 카드(대기 표시, 승인 전달 등)를 더하면 겹칠 수 있다(다른 브랜치 배치는 미확인). 글 아래에 대기 카드·통화 종료 줄·개발실 창·기기 승인이 있으면(hasRowsBelow) 미끄러지지 않고 바로 이동하는 규칙이 있으므로, 다른 브랜치가 글 아래 행 종류를 더하면 hasRowsBelow에 반영되는지 확인해야 한다.
- 새 답 세기 규칙은 `authorKind == .agent`이고 `BubbleEntrance.content(of:) != .blank`인 행만 센다. 다른 브랜치가 작성자 종류·조용한 답·새 행 종류를 더하거나 BubbleEntrance.content(of:)의 판정을 바꾸면 개수의 뜻이 달라진다. 이 브랜치는 어떤 열거형에도 새 값을 더하지 않았다(PageLoadPhase는 읽기만 한다).
- 표시 글자 변경: 단추 글이 '최신 메시지로 이동'(arrow.down)에서 '맨 아래'/'새 답 N개'(chevron.down)로, 손쉬운 사용 이름이 '맨 아래로 가기'로 바뀌었다. 식별자 chat.latest는 그대로다. 이 브랜치 안에서 옛 글자를 찾는 시험은 없다(검색 확인). 다른 브랜치의 시험·문서가 옛 글자나 가운데 아래 자리를 기대하면 깨진다(미확인).
- 원문 검사 시험: DevFlipTests.swift:890의 끝 표식을 `private struct LatestMessageSlot`으로 바꿨다. 다른 브랜치가 같은 줄을 고치거나 옛 이름 `private struct LatestMessageButton`을 표식으로 쓰는 시험을 더했다면 맞춰야 한다. ChatView.swift 원문을 읽는 시험 파일이 13곳 있다(AgentRowTests, ChatHeaderTests, ChatSettingsEffectTests, ControlInventoryMessageTests, ConversationCopyTests, DevFlipTests 4곳, MarkdownChatWiringTests, MessageCopyButtonTests, ReadReceiptTests, TopicStartTests). 병합 뒤 모두 다시 돌려야 한다.
- CHANGELOG.md: [Unreleased] 바로 아래 첫 줄에 한 줄을 더했다. 다른 브랜치도 같은 자리에 줄을 더하면 글자 충돌이 난다. 모든 줄을 남기면 되고 순서는 뜻에 영향이 없다.
- 시험 부담: 실제 창을 쓰는 직렬 묶음 두 개(`.serialized, .oneWindow`인 LatestMessageButtonTests 6개, LatestMessageFlowTests 15개)가 늘었다. 누르기는 창에 마우스 이벤트를 보내는 방식이다(handoff 8절). 다른 브랜치의 창 시험과 합쳐지면 scripts/test-app.sh 전체 시간이 늘고, 바쁠 때 실패하는 s16_… 같은 경쟁 조건이 더 자주 드러날 수 있다.
- 새 환경 값 `latestGlideProbe`(EnvironmentValues 확장)와 모듈 수준 타입 LatestMessageButton, LatestMessageRules, UnseenReplies, LatestGlide, LatestGlideProbe가 생겼다. 다른 브랜치가 같은 이름의 타입을 만들었으면 겹친다(미확인).
- 계약·저장 쪽 겹침 없음: docs/api-contract.md, docs/api-examples, plugin/, scripts/ 변경이 없고(diff 비어 있음), 새 소스 두 파일에 UserDefaults·AppStorage·Keychain 사용이 없다. 계약 절 번호·예시 번호·DB 이관 번호와 부딪힐 것이 없다.
- 병합 장소 주의: 주 작업 폴더((주 작업 폴더)/)에 추적되지 않는 docs/changes/scroll-to-bottom/ 사본이 있다(brainstorm.md, handoff.md, plan-review.md, mockup.html, mockup-v2.html, current-app.png — 여섯 파일 모두 브랜치와 내용이 같음을 확인). 그 폴더에서 이 브랜치를 병합·체크아웃하면 '추적되지 않는 파일을 덮어쓴다'는 이유로 git이 멈출 수 있다. impl-report.md와 result.png는 브랜치에만 있다.
- 기준 커밋: handoff.md는 base를 162eb785(0.8.13)로 적었지만 실제 분기점은 현재 origin/main인 23c24826이다(162eb785는 그 조상). handoff의 줄 번호는 162eb785의 ChatView.swift 기준이다.

## hejo/window-order (`9b6d4643`)

조사 분류: **부분 완료**

앱 창이 더 이상 늘 맨 위에 떠 있지 않고 다른 앱 창처럼 순서대로 가려진다(펫은 계속 맨 위, 라이트 화면의 '항상 위에 표시' 핀은 그대로). 노란 단추와 ⌘M은 창을 Dock으로 최소화하고, 초록 단추는 최대화와 이전 크기를 오간다(예전 노란 단추의 '이전 크기로'는 초록 단추로 합쳐졌다). 세 손가락 탭·펫 클릭·단축키·메뉴는 창이 가려졌거나 최소화돼 있으면 먼저 앞으로 가져오고, 맨 앞에 있을 때만 닫는다. 창을 보지 못하는 동안에는 바탕화면 펫과 말풍선, 시스템 알림 배너가 나오고, 최소화한 동안에는 조용한 자동 업데이트를 하지 않는다.

### 분류 근거

[분류 주의] 최종 판정 문서(verdict.md)는 브랜치에 없다. 작업 문서 폴더 (window-order 작업 사본)/docs/changes/dd4336b6-8ce5-4e86-aacc-84a31953732d/ 에는 handoff.md, impl-report.md, plan-review.md 세 개뿐이다. 따라서 '부분 완료'는 문서에 적힌 판정이 아니라, 아래 문구를 근거로 내가 붙인 분류다(구현과 자동 시험은 끝났다고 적혀 있으나 미확인 항목과 고치지 않은 지적이 남아 있고 최종 판정 기록이 없음).

1) 계획 검증(plan-review.md): "1회차 (2026-12-24) — 판정 BLOCKED", "2회차 (2026-12-24) — 판정 APPROVED, 계획 지문 `3ff1189e…315695b`". 검증 주체의 이름·모델은 문서에 없다(미확인). handoff.md 6절은 "구현 전 별도 검토: 시작 화면에서 켠 계획 검증으로 대신한다"라고만 적는다.

2) 구현 결과(impl-report.md): "네 갈래(창·펫·단추와 메뉴·알림과 업데이트)로 나눠 구현하고 합쳤다.", "독립 검토의 지적 10개를 코드와 실측으로 다시 확인해 처리했다." 독립 검토의 주체는 문서에 없다(미확인). 점검 결과 표: "`swift build --build-tests` 종료 0", "`bash scripts/test-app.sh --skip-build` 종료 0, 3208개 통과(그림을 남기거나 시간을 재는 5개는 원래대로 건너뜀)", "실제 앱 시나리오 20/20, 실제 클릭 확인 11/11", "`python3 -I scripts/check-examples.py` 종료 0, 490개", "`bash scripts/check-private.sh` 종료 0".

3) 같은 문서의 한계: "임시 홈과 시험용 번들 ID로 앱만 띄워 확인했다. Hermes를 띄우는 전체 UI 스모크는 돌리지 않았다.", 그리고 "확인하지 못한 것" 절 4항목, 처분 표의 "고치지 않았다" 2건.

4) handoff.md 0절: "승인: 요청 범위는 사용자가 승인했다. 아래 "계획이 정한 동작"은 앞선 답변에서 사용자에게 알린 내용이며, 별도 답은 받지 않았다."

참고: 커밋 2개(5ac10c1d 공통 약속, 9b6d4643 구현)이고 worktree는 깨끗하며, origin/hejo/window-order 가 HEAD를 포함한다(원격 브랜치에는 올라가 있음). 병합 기준 162eb785 이후 origin/main(23c24826)에는 커밋 1개만 더 있고 이 브랜치가 바꾼 파일과 겹치지 않는다.

### 릴리스를 막는 근거

- 없음

### 남은 문제와 미확인

- 최종 판정 문서(verdict.md) 없음. 구현 뒤 독립 검증의 판정(통과/반려)과 검증 주체가 문서에 기록돼 있지 않다(미확인).
- impl-report.md '확인하지 못한 것': "세 손가락 탭 실물(같은 토글을 메뉴로 확인했다)"
- impl-report.md '확인하지 못한 것': "Finder 파일을 대화 입력칸에 놓기(서버 연결이 필요하다)"
- impl-report.md '확인하지 못한 것': "알림 권한을 허용한 앱에서 배너가 실제로 뜨는지" (새로 넣은 알림 센터 대리자 ActiveAppBanner의 실제 동작이 미확인)
- impl-report.md '확인하지 못한 것': "모니터를 바꾼 뒤의 복원 위치(계산만 시험했다)"
- impl-report.md: "Hermes를 띄우는 전체 UI 스모크는 돌리지 않았다." 이 브랜치는 scripts/ui-smoke/run.sh 의 test_M1(최대 두 번 토글)을 고쳤는데 그 스모크 실행 기록은 없다(미실행).
- 고치지 않은 지적 1(impl-report.md): "최소화 효과 도중 토글하면 창이 닫힌다 | 고치지 않았다. 효과가 도는 약 0.55초 동안 메인 스레드가 멈춰 입력은 최소화가 끝난 뒤 처리된다(임시 패널 실측)"
- 고치지 않은 지적 2(impl-report.md): "최대화한 창을 끌면 그 크기가 저장 크기가 된다 | 고치지 않았다. 기준 커밋에도 있던 동작이다"
- impl-report.md는 "독립 검토의 지적 10개"라고 적지만 처분 표에는 6줄만 있다. 나머지 지적이 어느 줄에 묶였는지 문서로는 미확인.
- plan-review.md F5: Dock 설정 '윈도우를 응용 프로그램 아이콘으로 최소화'를 켠 경우는 "임의로 시험하지 않는다. 결과 보고에 미확인으로 남긴다"고 했으나 impl-report.md의 '확인하지 못한 것' 목록에는 이 항목이 없다. handoff.md 8절 ⑨: "HEJO는 평소 Dock 아이콘이 없어 그 설정에서 어디로 들어가는지 모른다[미확정]" 상태 그대로다.
- 남은 한계(handoff.md 10절 [가정]): "다른 앱이 자기 창을 계속 다시 맨 위로 올리면 창은 앞에 왔다가 다시 가려진다. 이때 탭은 계속 앞으로 가져오기다. 빨간 단추로 닫을 수 있다."
- 남은 가정(handoff.md 10절): "다른 앱이 스스로 창을 겹치게 옮기면 알림이 없으므로 펫은 최대 1초 뒤 나타난다.", "일부만 가려져도 펫이 나오므로 창 안 관제실의 펫과 함께 보일 수 있다."
- 최소화 복원 때 메인 스레드 대기(handoff.md 4절): "최소화 복원의 약 0.55초는 `orderFrontRegardless()` 호출이 돌아오지 않는 시간이다. 메인 스레드가 그동안 기다린다." 받아들인 동작으로 적혀 있다.
- 사용자 확인 상태(handoff.md 0절·11절): 요청 범위는 승인됐으나 '계획이 정한 동작'(가려짐·최소화면 먼저 앞으로, 노란 단추=최소화, 초록 단추=최대화↔이전 크기 등)은 "별도 답은 받지 않았다". 노란 단추의 뜻이 '이전 크기로'에서 '최소화'로 바뀌는 점이 여기에 포함된다.
- 옛 기준과의 관계: handoff.md 1절이 docs/changes/hejo-v1/handoff.md AC12의 "다른 앱 창 위에 뜬다"를 "앱 창의 높이에 한해" 대체한다고 적는다. 옛 파일 자체는 고치지 않았으므로 두 문서가 글자로는 어긋난 채 남는다.
- 푸시·main 반영 승인 기록은 문서에 없다(handoff.md 9절 통합 순서의 마지막이 "푸시 승인 요청"). 원격에 origin/hejo/window-order 는 이미 있다.

### 계약 변경

- 없음

### 저장 구조 변경

- 없음

### 기록된 시험

- swift build --build-tests : 종료 0 (impl-report.md)
- bash scripts/test-app.sh --skip-build : 종료 0, 3208개 통과(그림을 남기거나 시간을 재는 5개는 원래대로 건너뜀) (impl-report.md)
- 실제 앱 시나리오 : 20/20, 실제 클릭 확인 11/11 (임시 홈과 시험용 번들 ID로 앱만 띄움, 클릭은 IOHIDPostEvent 경로) (impl-report.md)
- python3 -I scripts/check-examples.py : 종료 0, 490개 (impl-report.md)
- bash scripts/check-private.sh : 종료 0 (impl-report.md)
- 미실행: Hermes를 띄우는 전체 UI 스모크(scripts/ui-smoke/run.sh) — impl-report.md "돌리지 않았다"
- 기록 없음: bash scripts/check-private.sh --self-test, --history 실행 여부는 문서에 없다(미확인)
- 이번 조사에서는 지시대로 시험·빌드를 실행하지 않았다. 위 수치는 모두 문서 기록이다.

### CHANGELOG에 더한 줄

- - 앱 창이 늘 맨 위에 떠 있지 않고 다른 앱 창처럼 순서대로 가려진다. 파일을 끌어다 놓을 때 창이 앞을 막지 않는다. 펫은 지금처럼 맨 위에 있고, 라이트 화면의 '항상 위에 표시' 핀도 그대로 쓸 수 있다.
- - 노란 단추나 ⌘M으로 창을 Dock에 최소화할 수 있다. 초록 단추는 최대화와 이전 크기를 오간다.
- - 세 손가락 탭·펫 클릭·단축키·메뉴는 창이 가려졌거나 최소화돼 있으면 앞으로 가져오고, 맨 앞에 있으면 닫는다.
- - 창이 가려지거나 최소화된 동안에는 바탕화면에 펫과 말풍선이 나와 답장과 승인 요청을 놓치지 않는다. 최소화한 동안에는 앱이 스스로 업데이트하지 않는다.
- - 시스템 알림을 켜 두었으면, HEJO를 쓰던 중 창만 가려지거나 최소화됐을 때도 알림 배너가 뜬다.

### 충돌 파일 의도

#### `apps/macos/HejoApp/Tests/HejoAppTests/Terminal/LightAppearanceTests.swift`

네 곳을 바꿨다. (1) 첫 시험(실제 창으로 라이트 단추를 누르는 시험, 21행 근처)과 둘째 시험(82행 근처)에서 TerminalWindowController를 만든 바로 다음 줄에 `window.coverage = { _ in false }` 를 한 줄씩 더했다. 의도: 시험하는 Mac에 떠 있는 다른 앱 창 때문에 창 상태가 covered로 판정돼 토글·열기 결과가 흔들리지 않게 고정한다. (2) 라이트에서 전체 모드로 되돌린 뒤의 기대 높이 두 곳을 `.floating` → `.normal` 로 바꿨다(`waitUntil { settings.lastTerminalMode == .full && panel.level == .normal }`, `#expect(window.windowLevel == .normal)`). 의도: 전체 모드는 이제 늘 보통 높이다. 합칠 때: 다른 브랜치가 같은 시험의 주변 줄을 바꿨다면 그쪽 변경을 살리되 이 네 줄은 반드시 남긴다. 특히 상대 쪽이 전체 모드 높이를 `.floating`으로 기대하는 단정을 남기거나 새로 넣었으면 `.normal`로 고쳐야 한다(안 고치면 시험 실패). 상대 쪽이 이 파일에 TerminalWindowController를 만드는 시험을 새로 더했다면 거기에도 `coverage = { _ in false }` 를 넣는다. 줄 순서는 '컨트롤러 생성 → coverage 고정 → show()' 여야 한다.

#### `apps/macos/HejoApp/Tests/HejoAppTests/Window/PetOpenTimingTests.swift`

한 줄만 더했다. 시험 장치 초기화에서 `terminal = TerminalWindowController(dependencies: dependencies, sizeSettings: settings, startsModel: true)` 바로 다음에 `terminal.coverage = { _ in false }               // 다른 앱 창이 덮고 있으면 닫기 회차가 '앞으로 가져오기'로 바뀐다`. 의도: 클릭·세 손가락 탭·메뉴·단축키 네 경로로 여닫는 시간을 재는 시험에서, 다른 앱 창이 겹쳐 있으면 닫기 차례의 토글이 '앞으로 가져오기'가 되어 회차가 어긋나는 것을 막는다. 합칠 때: 양쪽을 모두 남긴다. 상대 변경이 무엇이든 이 줄은 컨트롤러 생성 직후, 펫·세 손가락 탭 컨트롤러를 만들거나 창을 처음 열기 전에 있어야 한다. 상대 쪽이 컨트롤러 생성 인자를 바꿨다면 그 줄을 따르고 이 한 줄만 뒤에 붙이면 된다.

#### `apps/macos/HejoApp/Sources/HejoApp/App/AppDelegate.swift`

두 곳을 바꿨다. (1) 앱 시작 조립부(`updateMenu = UpdateMenuItems(updater: updater)` 다음, `SettingsEnvironment(` 만들기 직전): `let presentation = model.presentation`, `let terminalSeen: @MainActor () -> Bool = { presentation.windowSeen() }`, `StudioSystemAttentionNotifier.windowSeen = terminalSeen` 세 줄을 더하고, `SettingsServices.system(makeStatusMenu: …)` 호출을 `SettingsServices.system(makeStatusMenu: …, terminalSeen: terminalSeen)` 로 바꿨다. 의도: 알림 정책과 개발실이 '창이 열려 있는지'가 아니라 '사용자가 창을 보고 있는지(맨 앞)'를 묻게 한다. (2) `applicationWillTerminate` 바로 위에 새 메서드 `applicationShouldHandleReopen(_:hasVisibleWindows:)` 를 더했다. 창이 covered·minimized면 `pet.openTerminal()`(펫이 없으면 `terminal.show(makeKey: true)`)로 앞으로 가져오고 false, closed·front면 true. 합칠 때: 양쪽을 모두 남긴다. `SettingsServices.system`의 `terminalSeen:` 인자는 기본값이 없어 빠지면 빌드가 깨진다(impl-report: "`terminalSeen` 기본값을 없애고"). 상대 브랜치가 같은 `SettingsEnvironment(...)`/`SettingsServices.system(...)` 호출에 인자를 더했다면 두 인자를 한 호출에 합친다. `terminalSeen` 선언과 `StudioSystemAttentionNotifier.windowSeen` 대입은 `model`(터미널 모델)이 만들어진 뒤, `SettingsEnvironment` 생성 앞이라는 순서를 지킨다. 상대 브랜치가 `applicationShouldHandleReopen`을 따로 더했다면 메서드가 둘이 될 수 없으니 한 메서드로 합쳐야 한다. `applicationWillTerminate` 안의 기존 줄(`voiceCall.shutDown()` 등)은 이 브랜치가 건드리지 않았으므로 상대 변경을 그대로 받는다.

#### `apps/macos/HejoApp/Sources/HejoApp/Settings/Services/SystemServices.swift`

네 곳을 바꿨다. (1) `NotificationControlling` 프로토콜 다음, `SystemNotifications` 앞에 새 private 클래스 `ActiveAppBanner`(UNUserNotificationCenterDelegate, `willPresent`에서 `[.banner, .list, .sound]` 반환, `static let shared`)를 더했다. 의도: HEJO가 활성 앱이어도 시스템 알림 배너가 뜨게 한다. (2) `SystemNotifications`의 알림 보내기 끝부분: `try? await UNUserNotificationCenter.current().add(request)` 를 `let center = …current(); center.delegate = ActiveAppBanner.shared; try? await center.add(request)` 로 바꿨다. (3) `SystemAppActivity`: `var isActive: Bool { NSApplication.shared.isActive }` 를 없애고 `init(terminalSeen:appActive:)` 와 `var isActive: Bool { appActive() && terminalSeen() }` 로 바꿨다. `terminalSeen`은 기본값이 없다. (4) `SettingsServices.system(makeStatusMenu:)` 를 `system(makeStatusMenu:terminalSeen:)` 로 바꾸고 안에서 `activity: SystemAppActivity(terminalSeen: terminalSeen)` 를 넘긴다. 합칠 때: 양쪽을 모두 남긴다. 주의할 점 셋. 첫째, 상대 브랜치가 `SettingsServices`에 새 서비스 항목을 더했다면 `SettingsServices(...)` 초기화 인자 목록에 그 항목과 `activity: SystemAppActivity(terminalSeen: terminalSeen)` 를 함께 넣는다(구조체 필드 선언 순서대로). 둘째, 상대 브랜치가 `UNUserNotificationCenter.current().delegate`를 다른 대리자로 정하거나(예: 알림을 눌렀을 때 처리) 알림 보내는 줄을 바꿨다면 대리자는 하나뿐이라 뜻이 부딪힌다. 이 브랜치는 알림을 보낼 때마다 `ActiveAppBanner.shared`로 덮어쓰므로, 그런 대리자가 있으면 한 대리자로 합쳐 `willPresent`의 배너 표시를 유지해야 한다. 셋째, 상대 브랜치가 `SystemAppActivity()`를 인자 없이 만들거나 `SettingsServices.system(makeStatusMenu:)`를 옛 모양으로 부르는 곳(시험 포함)을 더했다면 `terminalSeen:`을 넣어야 빌드된다. `AppActivityProviding` 프로토콜과 알림 정책(`NotificationPolicy`)은 바꾸지 않았다.

### 뜻이 부딪힐 수 있는 곳

- docs/changes/hejo-v1 에서 바꾼 파일은 controls.md 하나뿐이다(커밋 9b6d4643). AGENTS.md가 금지한 brainstorm.md·handoff.md는 건드리지 않았다. 바꾼 곳은 세 줄: T6 줄("최대화(초록 점)" → "최대화·이전 크기(초록 점)"), T7 줄("이전 크기(노란 점)" → "최소화(노란 점, ⌘M)"), 연결표의 T6·T7 줄(`maximizeHandler`·`restoreSizeHandler` → `maximizeHandler`·`minimizeHandler`, `maximize`·`restoreUserSize` → `toggleMaximize`·`minimize`). 이유는 handoff.md 1절 "컨트롤 목록: `docs/changes/hejo-v1/controls.md` T6·T7. 계획 담당 소유이므로 이 대화가 고친다"와 plan-review F6 "(2) `controls.md` 62행을 갱신 대상에 적었다". 다른 브랜치가 controls.md에 컨트롤 줄(T10 이후나 다른 묶음)을 더했다면 표 줄 순서와 ID 번호가 겹치지 않는지 본다.
- 열거형 `TerminalAction`과 `TerminalAction.Name`: `restoreTerminalSize`를 지우고 같은 자리에 `minimizeTerminal`을 넣었다. `TerminalControlMap`의 "T7"도 `.minimizeTerminal`로 바뀌었다. 다른 브랜치가 이 열거형·`Name` 목록·`name` switch·`perform` switch·`TerminalControlMap`에 새 값을 더했다면 글자 충돌이 없더라도 네 곳 모두에 양쪽 값이 들어갔는지 확인한다. `Name`은 `CaseIterable`이라 ControlInventory 계열 시험이 목록 전체를 대조한다.
- 지워진 이름: `TerminalAction.restoreTerminalSize`, `TerminalModel.restoreSizeHandler`, `TerminalToggle.next(isVisible:)`. HEAD에서 apps·scripts에 남은 참조는 없다(git grep 확인). 다른 브랜치가 이 이름을 쓰는 코드나 시험을 더했다면 병합 뒤 빌드가 깨진다. 대체는 `.minimizeTerminal`/`.maximizeTerminal`(초록 두 번째 누름이 이전 크기), `minimizeHandler`, `TerminalToggle.next(_ state: TerminalWindowState, raiseFailed:)`.
- 함수 모양 변경(기본값 제거): `TerminalWindowPolicy.level(windowFrame:screens:mode:pinned:)` 에서 `mode: = .full`, `pinned: = false` 기본값이 사라졌다. 다른 브랜치가 `level(windowFrame:screens:)` 두 인자로 부르면 빌드 실패. 또 전체 모드 결과가 `.floating/.aboveMenuBar` → 항상 `.normal` 로 바뀌었으므로, 다른 브랜치 시험이 전체 모드 창의 `panel.level == .floating`, `panel.isFloatingPanel == true` 를 기대하면 실패한다(이 브랜치가 TerminalWindowResizeTests·TerminalWindowMinimumTests·LightAppearanceTests의 그런 단정을 `.normal`로 고쳤다).
- 창 높이에 기대는 다른 화면: 터미널 창이 `.normal`이 됐기 때문에 메인 창의 높이를 물려받는 보조 창·시트·팝오버를 다른 브랜치가 새로 더했다면 다른 앱 창 뒤에 깔릴 수 있다. 이 브랜치는 BrowserControlWindow만 `.floating` 고정 + 부모가 더 높으면 부모 높이로 맞추게 고쳤다. 음성 통화·스킬 장터·설정 등 다른 브랜치의 새 창은 미확인.
- `isVisible`의 뜻이 좁아졌다. 가려진 창은 `isVisible == true`, 최소화된 창은 `isVisible == false`지만 닫힌 것은 아니다(`isOpen`이 참). 다른 브랜치가 `terminal.isVisible`이나 `flow.isOpenOrOpening`으로 '사용자가 보고 있다'를 판단하는 코드를 더했다면(읽음 표시, 알림 줄이기, 말풍선 숨김, 자동 동작 등) 뜻이 어긋난다. 이 브랜치의 기준은 '수명'은 `isVisible`/`isOpen`, '보고 있음'은 `windowState == .front`/`flow.isSeen`/`presentation.windowSeen()` 중 하나만 고르는 것이다(handoff.md 4절). 현재 작업 브랜치 hejo/chat-declutter-motion의 '직원이 읽으면 읽음 표시'·읽음 장부가 어떤 조건을 쓰는지는 이번 조사 범위 밖이라 미확인이며, handoff.md 5절은 "읽음 표시(`ChatView`의 `appearsActive`) 유지"라고만 적는다.
- `PetTerminalHost` 프로토콜에 `windowState`, `refreshWindowState()`, `onWindowStateChanged`, `raiseFailed`가 더해졌다(기본 구현 있음). 다른 브랜치가 가짜 호스트를 쓰는 펫 시험을 더했다면 기본 구현(`isVisible ? .front : .closed`) 덕에 빌드는 되지만, 가려짐·최소화 경로는 시험되지 않는다.
- 실제 창을 쓰는 시험의 공통 규칙: TerminalWindowController를 만드는 시험은 `coverage = { _ in false }` 로 고정해야 시험하는 Mac의 다른 앱 창에 흔들리지 않는다. 이 브랜치는 LightAppearanceTests, PetOpenTimingTests, LightModePetTests, TerminalWindowResizeTests, TerminalWindowMinimumTests, PetDockRealWindowTests에 넣었다. 다른 브랜치가 더한 실제 창 시험(토글·열기·펫 숨김을 보는 것)에는 들어 있지 않을 것이므로 병합 뒤 전체 시험에서 간헐 실패가 날 수 있다. TerminalWindowResizeTests에는 `.oneWindow` 특성도 더했다.
- 공유 상태(전역): `StudioSystemAttentionNotifier.windowSeen` 이 static 변수로 새로 생겼고 AppDelegate가 시작할 때 한 번 잇는다(기본값 `{ true }`). 개발실 쪽 다른 브랜치가 `StudioWorkspace` 초기화나 `observeAttention`의 조건(`visible && selectedID == job.jobID`)을 바꿨다면 `&& windowSeen()` 이 빠지지 않게 합친다. `StudioWorkspaceModel.windowSeen`, `TerminalPresentation.windowSeen` 도 새 클로저 속성이다.
- 공유 상태(시스템): `UNUserNotificationCenter.current().delegate` 를 `ActiveAppBanner.shared`로 정한다. 알림 관련 다른 브랜치(웹앱 알림 2차, 알림 눌러 주제 열기 등)가 대리자를 쓰면 하나로 합쳐야 한다. handoff.md '하지 않는 일'에 "시스템 알림을 눌러 주제 열기"가 있다.
- 주 메뉴(`MainMenu.make()`): 편집 메뉴 뒤 셋째 자리에 "창" 메뉴(최소화 ⌘M)를 더했고 MainMenuWindowTests가 항목의 키·동작·대상을 본다. 다른 브랜치가 주 메뉴에 메뉴나 ⌘ 단축키를 더했다면 메뉴 순서(앱 → 편집 → 창)와 ⌘M 충돌을 확인한다.
- 위쪽 막대 신호등 단추(`TopBarView`): 노란 단추의 접근성 이름이 "이전 크기로" → "창 최소화", 초록이 "창 최대화" → "창 최대화·이전 크기"로 바뀌었다. 빨간 단추 "터미널 닫기"는 그대로다(ui-smoke가 찾는다). 현재 작업 브랜치처럼 채팅 상단 막대를 손본 브랜치와는 같은 화면의 배치가 겹칠 수 있다. 접근성 이름으로 단추를 찾는 시험·스모크가 옛 이름을 쓰면 실패한다.
- ui-smoke: scripts/ui-smoke/run.sh 의 `test_M1`(871행 근처)을 '한 번에 숨김' → '4초 안에 안 숨으면 한 번 더 눌러 숨김'으로 바꿨고 README.md·checklist.md의 M1 설명 한 줄씩을 고쳤다. 다른 브랜치가 같은 표·목록에 시나리오 줄(새 ID)을 더했다면 줄 단위로 합치면 되지만 M1 문구는 이 브랜치 것을 남긴다.
- CHANGELOG.md `[Unreleased]`: 이 브랜치는 머리 바로 아래에 5줄을 더했다. 다른 브랜치도 같은 자리에 줄을 더하므로 글자 충돌이 난다. 모든 줄을 남기고 순서만 정하면 된다.
- `AppUpdaterWiring`: 조용한 업데이트 판정의 `terminalVisible:` 인자에 `terminal.isVisible` 대신 `terminal.isOpen`을 넘긴다(최소화 중에는 자동 업데이트 안 함). 업데이트 쪽을 바꾼 브랜치가 있으면 이 한 줄을 남긴다.
- `TerminalWindowController`/`TerminalPanel`에 변경이 크다(+249줄): `show(makeKey:)`가 `makeKeyAndOrderFront` 대신 `orderFrontRegardless()` + `makeKey()`를 쓰는 `raise(makeKey:)` 하나로 모였고, `hide()` 끝에 상태 재계산, `TerminalPanel.sendEvent`에 왼쪽 누름 훅, `performMiniaturize`/`validateMenuItem` 재정의, 창 대리자 메서드 5개(`windowDidBecomeKey`·`windowDidResignKey`·`windowDidChangeOcclusionState`·`windowDidMiniaturize`·`windowDidDeminiaturize`)가 더해졌다. 이번 충돌 목록에는 없지만, 다른 브랜치가 같은 대리자 메서드나 `sendEvent`(현재 작업 브랜치의 '설정을 ESC로 닫기'가 같은 `TerminalPanel.sendEvent`·`cancelOperation` 근처를 쓴다)를 건드렸다면 자동 병합이 되더라도 switch의 case와 메서드가 겹치지 않는지 확인한다.
- 서버 계약·플러그인·저장 구조는 바꾸지 않았다. docs/api-contract.md, docs/api-examples, plugin/, scripts/hermes, VERSION 에 변경이 없다(git diff --name-only 결과 없음). 새 UserDefaults 키·키체인 항목도 없다(handoff.md 3절 "UserDefaults 키 전부 … 유지", 추가된 소스 줄에서 UserDefaults/forKey/Keychain 검색 결과 없음). 따라서 예시 번호·계약 절 번호 충돌은 이 브랜치에서는 생기지 않는다.

## hejo/smooth-answer-text (`7e15db33`)

조사 분류: **기록 없음**

직원의 답이 덩어리로 끊겨 나오지 않고 고른 속도로 흐르며, 새 글자는 약 0.5초 동안 은은하게 선명해진다. 줄이 늘 때 위쪽 글도 부드럽게 밀려 올라가고, 답 아래에 대기 카드·통화 종료 줄·개발실 창이 있으면 밀지 않고 바로 옮긴다. '동작 줄이기'를 켰거나 옛 답·실패한 답·아주 긴 답이면 지금처럼 바로 보인다. 긴 답이 이어지는 동안 위로 올려 읽다가 끝까지 내리면 빈 화면이 남던 문제도 막았다. 완료된 답의 검색 사진은 글이 다 나타난 뒤에 보인다.

### 분류 근거

구현 완료 판정 문서가 없다. 브랜치의 docs/changes/smooth-answer-text/ 에는 handoff.md, plan-review.md, mockup.html 세 개뿐이고 verdict.md와 impl-report.md는 없다(git diff --name-only origin/main...HEAD -- docs/changes 로 확인. 주 작업 폴더의 같은 이름 폴더도 내용이 같다).

있는 근거는 다음뿐이다.
- (smooth-answer-text 작업 사본)/docs/changes/smooth-answer-text/plan-review.md: "## 1회차: BLOCKED", "## 2회차: APPROVED ... 계획과 handoff.md는 바꾸지 않는다. 권고 두 건은 계획 안에서 구현 지시로 처리한다." 이것은 구현이 아니라 계획에 대한 판정이다. 검증 주체의 이름(어느 모델·누구)은 문서에 없다(작업 번호 cda58946-a96a-4de7-8f13-42e1d94bb1cf만 적혀 있다).
- 같은 폴더 handoff.md 11절 "통합에서 바뀐 것": "갈래를 합친 뒤 읽기 전용 검토와 실제 창 시험에서 나온 것이다. 요구와 수락 기준은 바꾸지 않았다." 갈래 통합과 검토·실제 창 시험을 했다는 서술은 있으나, 검토 주체와 시험 통과/실패 수, 수락 기준(AC-01~09)별 충족 판정은 적혀 있지 않다.
- 커밋 2개(944e5a31 기반 틀, 7e15db33 기능)의 메시지에도 시험 결과는 없다.

작업 폴더는 깨끗하고(미커밋 변경 없음), 기준은 origin/main 23c24826, 갈라진 곳은 162eb785(0.8.13)다. 그 사이 origin/main에 생긴 커밋 1개(23c24826)는 이 브랜치가 바꾼 파일과 겹치지 않는다.

### 릴리스를 막는 근거

- 없음

### 남은 문제와 미확인

- 구현 검증 판정 문서(verdict.md, impl-report.md)가 없다. 독립 검증을 거쳤는지 미확인.
- handoff.md 8절이 요구한 `bash scripts/test-app.sh`, `bash scripts/check-private.sh`, `python3 -I scripts/check-examples.py`의 실행 결과가 문서 어디에도 없다(미확인).
- handoff.md 2절: "미실측: 실제 조각의 간격과 크기."
- handoff.md 8절: "실제 앱 화면을 녹화하거나 연속 촬영해 시안 B와 비교한다. 실제 Hermes 답으로 보는 확인은 사용자 몫이며 하지 않았으면 미실행으로 적는다." 두 확인 모두 했다는 기록도 미실행이라는 기록도 없다(미확인). 위험도 절(6절)이 요구한 증거 수준 3(빌드한 앱을 실행해 화면 확인)의 결과 기록도 없다.
- handoff.md 11절: "고치지 않은 것: 입력창 위에 줄이 생겨 보이는 영역이 줄면, 맨 아래에 있어도 목록이 그만큼 따라 내려가지 않는다. 0.8.13에도 있던 동작이다."
- AC-07의 장면 간격 기준(멈춘 창보다 8.3ms 넘게 늘지 않음)은 기본 전체 시험에서 검사되지 않는다. handoff.md 11절: "장면 간격 단언은 `HEJO_MEASURE_FRAMES=1`일 때만 한다". 고친 뒤의 간격 측정값은 문서에 없다(11절은 "처음에는 장면 간격이 멈춘 창보다 24~38ms 늘었다"만 적었다).
- handoff.md 11절: 새 글 200개가 쌓였을 때 장면 수가 "294개에서 92개로 줄었다. 바꾼 뒤에는 275개다(디버그 빌드)". 원래 값(294)보다 낮고 릴리스 빌드 수치는 없다.
- handoff.md 8절은 기존 시험을 "기대값을 바꾸지 않고 통과해야 한다"고 했으나 기존 시험 두 곳을 고쳤다(11절에 기록됨): MarkdownChatWiringTests 한 줄이 ChatView.swift 대신 MessageBodyText.swift를 읽고, MessageListScrollTests의 s16_realFlow…가 맨 아래 도달을 최대 5초 기다린다(기준값 0.98은 그대로).
- plan-review.md 2회차 R2 "통합 때 확인한다"(밀지 않는 조건의 주인은 추적 상자 하나)의 확인 결과가 문서에 없다. 코드에서는 ListPush.remainingLimit이 private(set)이고 ChatView.swift가 entrance.follow(...)와 entrance.scrolled(top:following:)만 부르는 것을 diff로 확인했다.
- handoff.md 9절의 "필요하면 ARCHITECTURE 한 문장"은 반영되지 않았다(docs/ARCHITECTURE.md 변경 없음). 목록 구조가 크게 바뀌었으나(게으른 목록 밖 MessageTail) 구조 문서에는 없다.
- 사용자 결정 대기 항목은 문서에 없다(시안 B '은은하게'는 사용자가 골랐다고 handoff.md 0절에 적혀 있다).

### 계약 변경

- 없음. git diff origin/main...HEAD -- docs/api-contract.md docs/api-examples 가 비어 있다. handoff.md 1절·3절도 "둘 다 바꾸지 않는다", "이벤트·API·설정·저장은 그대로다"라고 적었다(계약 11절 message.delta·message.completed는 읽기만 한다).

### 저장 구조 변경

- 없음. plugin/ 과 scripts/ 변경이 없다(플러그인 DB 표·열·이관, 설치 스크립트 그대로).
- UserDefaults·AppStorage·키체인 추가 없음(diff 전체에서 해당 낱말이 더해진 줄이 없다). VERSION도 바꾸지 않았다.
- 메모리에만 두는 값이 하나 늘었다: AttachmentPhotoStore.tileHeights(사진 타일의 마지막 높이, @ObservationIgnored, 주제를 지우거나 초기화할 때 함께 비운다). 디스크에 쓰지 않는다.
- 시험 전용 환경 변수 HEJO_MEASURE_FRAMES=1(AnswerRevealWindowTests의 장면 간격 단언을 켠다). 앱 동작과 무관하다.

### 기록된 시험

- 문서에 기록된 시험 실행 결과(통과/실패 수)는 없다. handoff.md 8절은 돌릴 시험의 목록일 뿐이다: AnswerRevealTests, MarkdownRevealTests, MarkdownFadeTests, AnswerPushTests, AnswerRevealWindowTests(실제 창), 기존 MessageFollowScrollTests·MessageListScrollTests·BubbleEntranceTests·Markdown* 시험, `bash scripts/test-app.sh`, `bash scripts/check-private.sh`, `python3 -I scripts/check-examples.py`.
- handoff.md 11절에 남은 측정 서술(통과 판정은 아님): 처음 장면 간격이 멈춘 창보다 24~38ms 늘어 구조를 고침 / 게으른 목록 복구 여섯 가지가 재현 프로그램에서 모두 실패 / 모두 배치하면 릴리스 빌드에서 여는 시간이 글 30개 3~4배·300개 10배 이상, 지금 구조는 0.8.13과 차이 없음 / 지난 글을 다시 그리면 보던 자리가 1,235pt 밀림(시험 olderRowChangeKeepsThePlace) / 새 글 200개일 때 장면 294→92→275개(디버그 빌드).
- 브랜치가 더한 시험 파일(실행 결과는 미확인): Markdown/MarkdownFadeTests.swift, MarkdownGrowingTests.swift, MarkdownRevealTests.swift, Terminal/AnswerPushTests.swift, AnswerRevealPartsTests.swift, AnswerRevealTests.swift, AnswerRevealWindowTests.swift(@Suite(.serialized, .oneWindow)), AttachmentPhotoStoreTests.swift, MessageTailTests.swift. 고친 기존 시험: MarkdownChatWiringTests.swift(1줄), MessageListScrollTests.swift(s16 대기 방식, movingTheViewReportsTheFirstAndLastRows 추가).
- 이 조사에서는 지시에 따라 시험·빌드를 실행하지 않았다.

### CHANGELOG에 더한 줄

- - 직원의 답이 덩어리로 끊겨 나타나지 않고 고른 속도로 흐르며, 새 글자가 은은하게 선명해진다. 줄이 늘 때 위쪽 글도 부드럽게 올라간다. 동작 줄이기를 켜면 지금처럼 바로 나타난다.
- - 긴 답이 이어지는 동안 위로 올려 읽다가 끝까지 내리면 빈 화면이 남을 수 있던 문제를 막았다.

### 충돌 파일 의도

#### `apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/BrowserPreviewView.swift`

BrowserPreviewView 구조체 두 곳(3줄 추가, 2줄 삭제). (1) 환경 값 선언에 `@Environment(\.isRowVisible) private var isRowVisible` 한 줄 추가(`palette` 선언 바로 아래). (2) 계산 속성 `streaming`을 `preview.streaming && !dismissed` 에서 `preview.streaming && !dismissed && (isRowVisible || enlarged)` 로 바꾸고 주석도 고침. 의도: 이 브랜치에서는 화면 밖의 채팅 행도 살아 있으므로, 확대하지 않은 채 행이 화면을 벗어나면 브라우저 화면 연결을 닫는다(handoff 11절). 합칠 때: 다른 브랜치가 `streaming` 조건에 다른 항을 더했다면 양쪽 조건을 모두 &&로 남긴다. `(isRowVisible || enlarged)` 항을 빼면 화면 밖 행의 연결이 계속 열린다. `isRowVisible`은 이 브랜치의 ChatView.swift가 정의하므로(RowVisibleKey, 기본값 true) 그 정의와 ReplyVisibility의 `.environment(\.isRowVisible, inViewport)`가 함께 들어와야 빌드되고 뜻이 맞는다.

#### `apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/BubbleEntranceEffect.swift`

새 말풍선 등장(기존)에 '이어 밀기'(나타내는 중인 답의 줄이 늘 때 위쪽 글을 부드럽게 올림)를 더했다. 바꾼 곳: (1) BubbleEntranceTracker — 저장 속성 followedRow·lastRow·followsPush·followedGrowth 추가. `observe(...)`가 `@discardableResult`로 `BubbleEntrance.Arrival`을 돌려준다(인자는 그대로, 모든 return이 arrival을 돌려줘야 한다). 새 `var onRowGrowth`, 새 `func follow(last:revealing:canPush:)`. `measured(_:height:)`를 다시 써서 등장 밀기의 growth 누적은 그대로 두고, 이미 잰 행이 늘면 followedGrowth를 모으고 onRowGrowth를 부른다(원래 줄 끝의 `heights[id] = height    }` 모양도 정리됨). `scrolled(top:)` → `scrolled(top:following: Bool = false)`: 등장 밀기를 먼저 처리하고 쓴 거리만큼 jump에서 뺀 뒤 남은 이동만 이어 민다. following이 아니면 followedGrowth를 버린다. (2) ListPush — `Step(count:distance:)`와 `start(_:)`는 그대로. `@Published private(set) var travelled`, `private(set) var remainingLimit`, fileprivate `follow(_:)`·`stopFollowing()` 추가. (3) 새 GeometryEffect `FollowShift`(PushShift 아래). (4) ListPushEffect — `@Environment(\.bubbleEntranceProbe)` 추가, 기존 `.animation(.easeOut…){PushShift}` 뒤에 `.animation(.smooth(duration: BubbleEntrance.followDuration)){FollowShift}` 한 겹 추가. (5) 시험용 BubbleEntranceProbe에 `weak var push`, `let shifts`, 새 클래스 PushShiftLog. 짝 파일 Logic/BubbleEntrance.swift에 followDuration·followDistance·followShift 추가.

합칠 때 지킬 점: 양쪽을 모두 남긴다. 등장 밀기 값(Step의 필드, duration, pushDistance)은 이 브랜치가 일부러 건드리지 않았고 기존 시험이 `Step(count: 1, distance: 56)`을 단언한다(handoff 4.1절). 다른 브랜치가 observe/measured/scrolled 본문을 고쳤다면 한쪽 본문을 통째로 고르지 말고 다음 순서를 지켜 손으로 합친다: measured는 `heights[id] = height`를 먼저 기록 → 등장 growth 누적 → `guard let known, height != known`(처음 잰 높이는 증가가 아님) → 이어 밀기 누적(`!entering`일 때만, 같은 높이를 두 번 세지 않게) → onRowGrowth. scrolled는 등장 밀기 → `jump -= distance` → following 검사 → 이어 밀기 순서. remainingLimit은 `@Published`로 바꾸지 않는다(그리는 중에 0이 될 수 있어 stopFollowing이 다음 런루프에 따로 알린다는 주석). ListPushEffect의 두 `.animation` 겹은 순서대로 둘 다 남긴다. 다른 브랜치가 observe의 호출부에서 반환값을 버리는 `let _ =` 모양을 유지했다면 ChatView 쪽은 이 브랜치의 `let arrival = entrance.observe(...)`가 필요하다.

#### `apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatView.swift`

가장 큰 변경(362줄). 바꾼 곳과 의도:
(1) ReplyVisibility.body — if/else 두 갈래를 없애고 늘 같은 뷰 구조를 쓴다. 대상 여부는 `let counts = …` 값으로만 가르고 onChange 조건이 `counts && inViewport && active && model.overlay == nil`이 됐다. 끝에 `.environment(\.isRowVisible, inViewport)` 추가. 의도: 완료 순간 행이 새로 만들어져 움직임이 끊기는 것을 막는다. 다른 브랜치가 이 수정자에 읽음·표시 관련 조건이나 호출을 더했다면 if 갈래를 되살리지 말고 값 조건(counts 쪽)에 합친다.
(2) `ChatViewport`를 private에서 internal로(시험이 쓴다).
(3) 새 타입: RowVisibleKey와 EnvironmentValues.isRowVisible(DevRoomSlot 아래), MessageRowKey, StableRow, OlderMessages, TailRow(DevRoomRow와 MessageList 사이).
(4) MessageList — 상태 추가(reveal: AnswerRevealTracker, tail: MessageTail, showsOlder, entranceProbe). body에서 `let canPush = (pinnedToBottom || latestRequested) && !hasRowsBelow`를 따로 두고 `let arrival = entrance.observe(…canPush: canPush)`, 이어서 `trackReveal(state, arrived: arrival.bubbles, canPush: canPush)`. 행 목록을 `rows`(MessageRowKey 배열)로 먼저 만들고 `tail.start(...)`로 나눈다. `LazyVStack { ForEach(messages) { MessageRow… } }`가 `VStack { topFooter; OlderMessages(게으른 목록, 지난 글) ; ForEach(rows[tailStart...]) { TailRow } ; pending… }`로 바뀌었다. MessageRow를 만드는 코드는 새 함수 `row(_:destination:)`로 옮겨졌고 `reveal: reveal` 인자가 늘었다. 행의 `.onAppear { model.submit(.messageRowAppeared) }`는 없어지고, `.onPreferenceChange(ChatViewport.self)` 안의 `prefetch(from:to:)`와 `static func appeared(from:to:last:)`가 대신한다. 새 `.onAppear/.onDisappear`(reveal.onFinished, entrance.onRowGrowth 연결과 해제). `.onChange(of: growth)`의 guard가 `rememberGrowth()`로 빠졌다. 새 함수 keepsDrawing, row, target, prefetch, appeared, rememberGrowth, flowingReplies, trackReveal, revealingLast. growthSignature는 나타내는 중인 답이면 textLength를 0으로 넘긴다. settle 반복문에 `if scrollReading.evaluationPending { evaluatePinned() }` 한 줄. scrollChanged가 `entrance.scrolled(top:following: scrollReading.followPending)`를 부른다.
(5) `struct MessageBodyText` 전체(46줄)를 이 파일에서 지우고 새 파일 Terminal/Views/MessageBodyText.swift로 옮겼다(reveal 인자와 캐시 추가).
(6) MessageRow — `var reveal: AnswerRevealTracker?`, `@Local revealFinished`, 새 `revealContext`. 검색 사진 조건에 `revealFinished || reveal?.isRevealing(message.id) != true` 추가. textBubble의 `MessageBodyText(…, reveal: revealContext)`.
(7) BubbleWidthLayout에 explicitAlignment 두 개(nil 반환) 추가.

합칠 때 지킬 점: 양쪽을 모두 남기되 자리를 옮겨야 한다. (a) 다른 브랜치가 옛 `ForEach { MessageRow(...) .modifier… .onAppear… }` 블록 안에 더한 인자·수정자는 새 `row(_:destination:)` 함수 안으로 옮긴다. 옛 LazyVStack 블록을 되살리면 이 브랜치의 빈 화면 수정이 사라진다. (b) 행 그리기에 영향을 주는 값을 목록이 새로 넘긴다면 MessageRowKey에도 넣어야 한다. StableRow와 OlderMessages는 키가 같으면 다시 그리지 않으므로, 키에 없는 값이 바뀌면 행이 갱신되지 않는다(행이 모델을 직접 관찰하는 값은 괜찮다). (c) 다른 브랜치가 ChatView.swift 안의 MessageBodyText를 고쳤다면 그 수정은 MessageBodyText.swift의 `whole` 경로와 나타내기 경로 양쪽에 다시 적용한다. MarkdownChatWiringTests는 ChatView.swift 안에 `MessageBodyText(` 호출이 정확히 2곳이라고 단언한다. (d) 글 아래에 새 종류의 줄을 더하는 브랜치는 `hasRowsBelow`와 `growth` 서명에 그 줄을 넣어야 한다(AC-08: 아래에 줄이 있으면 밀지 않는다). (e) observe·follow·trackReveal은 행을 만들기 전에, canPush는 세 곳이 같은 식을 쓰도록 유지한다. (f) body 맨 위의 `let _ = followPass`는 답이 다 나타났을 때 목록을 한 번 다시 그리는 데도 쓰이므로 지우지 않는다.

### 뜻이 부딪힐 수 있는 곳

- 행의 수명이 바뀌었다. 연 뒤에 붙은 글은 게으른 목록 밖(TailRow)에 있어 화면 밖에서도 만들어져 살아 있다. 다른 브랜치가 채팅 행 안에서 `.onAppear`나 `.task`를 '화면에 보임'의 뜻으로 쓰면(사진 읽기, 연결 열기, 읽음 처리 등) 화면 밖에서도 실행된다. 그런 코드는 환경 값 `isRowVisible`을 따르게 해야 한다(이 브랜치는 MessagePhotoTile, DelegationScreenTile, AvatarView, BrowserPreviewView를 그렇게 바꿨다).
- 멀리 있는 새 글은 3초 뒤 잰 높이의 빈자리(Color.clear)로 바뀐다(TailRow). 답이 끝난 뒤에도 높이가 바뀔 수 있는 요소를 다른 브랜치가 행에 더하면(늦게 붙는 표시, 펼침 등) `keepsDrawing(_:)`에 조건을 더하지 않는 한 화면 밖에서는 갱신되지 않는다. 지난 글(OlderMessages)도 전혀 보이지 않는 동안에는 내용 변경을 미룬다.
- 읽음·전달 표시와 같은 자리를 쓴다. `ReplyVisibility`(답이 화면에 보였음을 model.replyDisplayed로 알림)의 구조를 바꿨고, MessageRowKey 동등 비교로 행 다시 그리기를 막는다. 말풍선별 읽음 표시나 전달 상태를 더하는 브랜치는 그 값이 Message 안에 있거나 행이 스스로 관찰하는지 확인해야 한다. 다른 브랜치 쪽 구현은 이 조사에서 읽지 않았다(미확인).
- 말풍선 등장 움직임과 같은 상자를 쓴다. BubbleEntranceTracker·ListPush를 이 브랜치와 등장 움직임을 고치는 다른 브랜치가 함께 바꾸면, 같은 스크롤 이동을 등장 밀기와 이어 밀기가 두 번 미는지(`jump -= distance`), 새 말풍선이 아래에 붙을 때 이어 밀기가 바로 끝나는지(`follow`의 `last != lastRow`)를 합친 뒤 다시 확인해야 한다. handoff 3절은 "말풍선 등장 움직임(BubbleEntrance)도 그대로다"를 전제로 한다.
- 스크롤 따라가기 신호가 바뀌었다. 나타내는 중인 답은 글자 수(growthSignature의 textLength)가 아니라 실제 행 높이 증가(onRowGrowth)로 따라간다. '맨 아래로' 버튼이나 자동 스크롤을 고치는 다른 브랜치(같은 MessageList의 followGrowth, settle, latestRequested, scrollReading.followPending을 쓰는 것)와 뜻이 부딪힐 수 있다.
- 미리 받기 신호가 바뀌었다. `.messageRowAppeared`는 행의 onAppear가 아니라 보이는 첫 글·맨 아래 변화(ChatViewport)에서 나온다. 페이지 불러오기를 건드리는 브랜치는 이 길을 써야 한다.
- MessageBodyText가 새 파일로 옮겨졌고 FormattedMessageText에 `init(blocks:)`가, MarkdownParser.parse에 `streaming:` 인자가, MarkdownInlineParser.parse에 `growing:` 인자가, MarkdownInline에 `alpha` 필드가, MarkdownStyler.plain/code에 `tail:` 인자가 늘었다. 마크다운 블록 종류나 인라인 종류를 더하는 브랜치는 MarkdownReveal(글자 세기·자르기)과 MarkdownBlockView의 투명도 처리에도 그 종류를 더해야 한다. 빠지면 나타내는 동안 그 블록이 안 보이거나 글자 수가 어긋난다. MarkdownBlockView가 Equatable이 된 점도 같다.
- 기존 시험의 기대가 바뀐 곳: MessageListScrollTests s16(맨 아래 도달을 최대 5초 기다림), MarkdownChatWiringTests r1(FormattedMessageText 확인을 MessageBodyText.swift에서). 다른 브랜치가 같은 시험을 고쳤다면 양쪽 뜻을 합쳐야 한다. 다른 브랜치의 실제 창 시험이 '행이 게으르게 만들어진다'거나 '진행 중 답의 글이 받은 즉시 모두 보인다'고 가정하면 실패할 수 있다(새 답은 0자부터 흐르고 완료 뒤 최대 0.6초, 선명해지는 데 0.52초가 더 걸린다).
- 검색 사진 표시 시점이 바뀌었다(글이 다 나타난 뒤). 답 아래 첨부·사진·브라우저 미리보기 배치를 고치는 브랜치는 MessageRow의 그 if 조건(`revealFinished || reveal?.isRevealing(message.id) != true`)을 남겨야 한다.
- AttachmentPhotoStore에 tileHeights가 늘었고 초기화·주제 삭제 때 함께 비운다. 같은 저장 상자의 초기화 함수를 고치는 브랜치는 이 줄을 남겨야 한다.
- CHANGELOG.md [Unreleased] 맨 위에 두 줄을 더했다. 다른 브랜치의 줄과 글자 충돌이 나면 모든 줄을 남긴다(순서는 뜻에 영향 없음).
- 계약 절 번호, 예시 번호, 열거형 값, 플러그인 DB, 설정 키는 건드리지 않았으므로 그쪽 번호 충돌은 없다. 새 열거형 AnswerRevealPhase(streaming, completed, stopped)는 이 브랜치의 새 파일에만 있고, Message.state의 네 값(streaming, completed, failed, cancelled)을 switch로 모두 다룬다. 다른 브랜치가 Message.state에 값을 더하면 MessageRow.revealContext의 switch가 빌드 오류를 낸다.
- handoff 9절의 범위: 전체·라이트 모드의 직원·헤드 채팅과 같은 목록을 쓰는 금융 채팅이 포함이고, 개발실·헤드 개발 뒷면·웹앱·펫 말풍선·플러그인은 제외다. 같은 MessageList를 쓰는 다른 화면을 새로 더하는 브랜치는 자동으로 이 효과를 받는다.

## hejo/skill-catalog (`9c2b12d7`)

조사 분류: **부분 완료**

스킬 장터 둘러보기에 공식 스킬뿐 아니라 ClawHub·skills.sh·GitHub 등에 공개된 스킬 약 10만 개가 처음부터 보이고, 내리면 100줄씩 이어지며 왼쪽에서 출처별로 골라 볼 수 있다. "유튜브 관련된 스킬"처럼 한글로 말하듯 찾으면 영어 낱말로 바꿔 찾고 어떤 말로 찾았는지 보여 주며, 모르는 낱말만 AI가 한 번 풀어 기억한다(`설치됨` 탭 찾기도 같은 풀이를 쓰되 AI는 부르지 않는다). 영어·중국어·일본어 이름과 설명은 macOS 번역으로 한국어로 보이고, 번역 언어가 없으면 받는 방법을 안내한다. 공식 스킬과 이름이 같은 외부 스킬은 설치를 막고 까닭을 보이며, ClawHub 스킬을 지운 뒤 "설치 기록을 다시 확인해 주세요"가 남던 문제도 고쳤다. 화면 오른쪽 위의 출처 버튼은 없어지고, 검색칸에서 Enter를 눌러도 첫 줄로 옮겨 가지 않는다.

### 분류 근거

범위: origin/main..HEAD 커밋 7개(a30ffbfc contract → a460977c 뼈대 → 18bc881d 플러그인 → e6f37d17 HejoCore → 8243e52e 종단 시험·화면 확인 서버 → 5563e3fa 앱 → 9c2b12d7 검토 결함 수정과 결과 기록), 82개 파일 +11,734/-984. worktree는 깨끗하고, 병합 기준은 162eb785이며 origin/main(23c24826)보다 1커밋 뒤다.

최종 판정 문서: docs/changes/skill-catalog/ 에는 handoff.md, impl-report.md, plan-review.md, search-review.md 넷만 있고 verdict.md는 없다. 즉 "완료"라고 선언한 최종 판정 문구는 어느 문서에도 없다. '부분 완료'는 아래 문구에서 이끈 분류다.

- 구현·시험은 끝났다고 기록됨: (skill-catalog 작업 사본)/docs/changes/skill-catalog/impl-report.md 1절 "된 것", 2절 검사 결과(모두 통과), 3절 "실제 앱 확인(T8)".
- 남은 확인이 명시됨: impl-report.md 7절 "사용자 Mac에서 확인할 것(T9) 새 판을 설치한 뒤: 실제 ClawHub 스킬 설치(이름이 공식과 겹치는 줄 포함), 표에 없는 낱말의 실제 AI 풀이, 실제 한글 입력기로 검색, macOS 번역의 품질." / 3절 "보지 않은 것: 실제 한글 입력기로 치기(조합 중 글자는 창 시험으로만 봄), 실제 번역(이 Mac에는 번역 언어가 없어 안내만 봄), 밝은 화면(시험이 그린 그림으로만 봄)." / 2절 "ClawHub에서 실제로 받는 일과 실제 모델의 풀이는 T7에서 확인하지 않았다."

검증 주체:
- 계획 검증: plan-review.md "계획 검증 1회차 (호스트의 검증 담당, 2026-12-24, 판정 BLOCKED)" → "계획 검증 2회차 (호스트의 검증 담당, 2026-12-24, 판정 APPROVED)"(대상 v3, "차단 지적은 없다"). 그 앞의 35건 검토는 "이것은 계획한 쪽의 점검이며 다른 모델의 계획 검증이 아니다."
- 구현 검토: impl-report.md 4절 "앱 쪽과 플러그인 쪽을 구현하지 않은 하위 에이전트 둘이 각각 읽고 찾았다. 고친 것에는 모두 시험을 더했다." handoff.md 8절은 이 대조를 "자체 점검이며 다른 모델의 독립 검증이라고 쓰지 않는다"고 규정한다. 구현 결과에 대한 별도 검증 담당의 판정 기록은 없다(미확인이 아니라 문서 부재).
- 검색 품질 판정: search-review.md "낱말표를 쓰지 않은 하위 에이전트가 코드와 낱말표를 보지 않고 이름과 설명(110자)만으로 줄마다 맞음·틀림·모름을 매겼다." 식별자 칸 추가 뒤 바뀐 줄은 "통합 담당이 다시 판정했다."
- 승인 범위: handoff.md 12절 "푸시와 배포는 승인받지 않았다."

### 릴리스를 막는 근거

- 없음

### 남은 문제와 미확인

- verdict.md 없음: 구현 결과에 대한 최종 판정 문서가 브랜치에 없다. 구현 검토는 하위 에이전트 둘의 자체 점검이다(handoff 8절 "자체 점검이며 다른 모델의 독립 검증이라고 쓰지 않는다").
- T9 미실행(사용자 Mac, 새 판 설치 뒤): impl-report 7절 "실제 ClawHub 스킬 설치(이름이 공식과 겹치는 줄 포함), 표에 없는 낱말의 실제 AI 풀이, 실제 한글 입력기로 검색, macOS 번역의 품질". handoff 9.1절 "T7 통과를 이것의 확인으로 보고하지 않는다."
- 실제 앱 확인에서 보지 않은 것(impl-report 3절): "실제 한글 입력기로 치기(조합 중 글자는 창 시험으로만 봄), 실제 번역(이 Mac에는 번역 언어가 없어 안내만 봄), 밝은 화면(시험이 그린 그림으로만 봄)".
- handoff 11절 미확정: "실제 연결 모델이 검색어를 푸는 시간과 품질 [미확정]", "사용자 Mac에 영어·중국어 번역 자료가 있는지 [미확정]", "화면의 '설치 기록을 다시 확인해 주세요'가 뜬 원인 [미확정] ... 재현되면 따로 다룬다"(impl-report 4절은 ClawHub 제거 뒤 기록이 남는 원인 하나를 고쳤다고 적었으나, 11절의 [미확정] 표시는 그대로다).
- 고치지 않고 둔 결함(impl-report 4절): "두 프로세스가 거의 동시에 처음 받으면 목록을 한 번 더 받음 | 두었다. 잠금이 있어 결과는 하나이고 드물다", "쉬운 설명(skill_notes.py)에도 끊긴 요청의 예외 기록이 남는 같은 구조가 있음 | 1차부터 있던 것이라 고치지 않았다".
- 남은 한계(impl-report 6절): 영어 한 낱말(4자 이상)은 앞부분 일치라 `notes`로는 `note`만 든 줄이 안 나옴 / AI가 일부만 풀어도 저장하고 `블렌더 강좌`와 `블렌더 강좌 찾아줘`는 AI를 따로 부름 / `Hermes에서 직접 찾기`는 첫 영어 낱말 하나만 보냄 / skills.sh 줄은 설명이 없음 / "묶음 여섯 가운데 다섯이 각각 8만 건대에 맞는 극단적인 검색은 213~240ms로 기준을 조금 넘는다. 보통 검색에서는 나오기 어렵다고 보고 두었다."
- 검색 품질 미달·경계 사례(search-review.md): `강아지 산책` 0/10("`산책`이 낱말표에 없다 ... AI 풀이 뒤는 실제 모델이 필요해 보지 않았다(T9)"), `일본어 공부` 5/8, `카카오톡` 4/10(목록 전체 10개), `회의록 요약` "통과(기준에 겨우 걸침)". 213~240ms 수치는 "식별자 칸을 더하기 전에 잼"이라 식별자 칸 추가 뒤의 극단 검색 속도는 문서에 없다.
- handoff 8절은 읽기 전용 대조 결과를 impl-report에 "항목별(파일·줄·판정)로 적는다"고 했으나, impl-report 4절 표는 결함과 처분만 있고 파일·줄 표기는 없다(읽어서 확인한 사실).
- 계획과 다른 점(impl-report 5절): 예전 플러그인에서는 404가 아니라 405가 옴(둘 다 예전 플러그인으로 처리), 낱말표 396개, 모델에 목록 읽기 번호 `listingID` 추가.
- 사용자 결정 대기: handoff 12절 "푸시와 배포는 승인받지 않았다."
- 기록된 시험은 기준 162eb785에서 돌린 것이다. 그 뒤 origin/main에 23c24826(scripts/test-plugin.sh·scripts/plugin-tests 변경, AGENTS.md 변경)이 들어왔고 이 브랜치는 그것을 포함하지 않는다. 병합 뒤 재실행 결과는 문서에 없다.
- 운영 측면(문서 수치): 목록 DB 75MB, 만들기 약 5초, 만들기 자식 프로세스 최대 메모리 493MB(search-review), handoff 실측 534MB. 플러그인이 하루 한 번 hermes-agent.nousresearch.com(→ nousresearch.github.io로 301)에 로그인 정보 없이 접속한다.

### 계약 변경

- 1.1절 사용 범위 표: `GET /api/skills/hub/{official,sources,search,preview,scan,updates}`… 행의 용도 문구를 그 자리에서 고침 — `search`는 SKILL.md가 아닌 주소로 찾을 때와 `Hermes에서 직접 찾기`에만 쓰고, ClawHub 줄의 `preview`·`scan`·`install`에는 `clawhub/<이름>`을 보낸다.
- 1.1절 표: 공개 모듈 `agent.plugin_llm` 행을 그 자리에서 고침 — 소비자에 `skill_words.py` 추가, 용도에 '스킬 검색어 풀이' 추가, 예시에 `plugin/skills-terms-ai.json` 추가.
- 1.1절 표: 새 행 추가 — Hermes 공개 문서 사이트의 스킬 목록 `GET https://hermes-agent.nousresearch.com/docs/api/skills-index.json`(선택, B: `skill_catalog.py`·`skill_catalog_build.py`, `hermes_surface.json`에는 넣지 않음).
- 4절 경로 표: `/skills/explain` 행 바로 뒤에 2행 추가 — `POST /skills/catalog` `{groups, source, cursor, limit}` → `{state, refreshing, generated_at, items, total, next, match, sources}`, `POST /skills/terms` `{query, generate}` → `{groups, origin, complete}`. 경로 표 113행 → 115행.
- 6절: 새 묶음 **스킬 전체 목록과 한글 검색** 추가(쉬운 설명 규칙 뒤, **기기 작업 교환** 앞). catalog: `state` ready/preparing/unavailable, `match` all/any/null, 묶음 6개·묶음당 낱말 1~8개·낱말 1~64자, `limit` 1~100, 20,000건 초과 시 정해진 순서, 커서 불일치는 `400 invalid_cursor`, 검색 문법 무해화, 24시간 지나면 이 요청이 새로 받기를 시작. terms: `origin` words/saved/ai, `query` 1~200자, AI 실패 `502 hermes_error`, 모듈 없음 `503 hermes_unavailable`.
- 10절 저장 관계: **스킬 검색어 풀이**(`skill_words(query PRIMARY KEY, words, created_at)`, `CREATE TABLE IF NOT EXISTS`, 스키마 번호 그대로, 최근 500개)와 **스킬 전체 목록**(`$HERMES_HOME/hejo_app/skill_catalog.db`, 권한 600, `hejo.db`와 다른 파일) 두 문단 추가(**쉬운 스킬 설명** 뒤, **스키마 3 → 4** 앞).
- 14절 예시 파일 목록: 11행 추가 — `plugin/skills-catalog-{browse,invalid-cursor,invalid,preparing,search}.json`(skills-explain-* 앞), `plugin/skills-terms-{ai,failed,invalid,partial,saved,words}.json`(skills-requirements-ok 뒤, summary-ok 앞). 모두 http, false.
- 15절 자체 점검 기록: 끝에 한 줄 추가 — "스킬 전체 목록과 한글 검색(2026-12-24 승인)" … "플러그인 HTTP 예시 408개 → 419개" … "이벤트 종류·오류 코드·`contract_version`은 그대로다." (`invalid_cursor`는 origin/main 계약에 이미 있는 코드임을 grep으로 확인)
- docs/api-examples/plugin/ 새 파일 11개: skills-catalog-browse.json, skills-catalog-search.json, skills-catalog-preparing.json, skills-catalog-invalid-cursor.json, skills-catalog-invalid.json, skills-terms-words.json, skills-terms-saved.json, skills-terms-partial.json, skills-terms-ai.json, skills-terms-failed.json, skills-terms-invalid.json. 기존 예시 파일은 바꾸지 않았다. plugin/ 폴더 424 → 435개, impl-report 기준 check-examples 501개 통과.
- 계약 밖 문서: docs/ARCHITECTURE.md에 '스킬 전체 목록 흐름' 한 줄, 저장 표 2행(스킬 전체 목록, 스킬 검색어 풀이), 모듈 표 3행(`skill_catalog.py`, `skill_catalog_build.py`, `skill_words.py`) 추가(뼈대 커밋 a460977c 쪽, contract: 커밋과 분리).

### 저장 구조 변경

- 플러그인 DB(hejo.db) 새 표 `skill_words(query TEXT PRIMARY KEY, words TEXT NOT NULL, created_at TEXT NOT NULL)` — plugin/hejo_app/skill_words.py:50의 `CREATE TABLE IF NOT EXISTS`로 처음 쓸 때 만든다. 스키마 번호 변경·이관 없음(plugin/hejo_app/db.py·store.py는 이 브랜치 diff에 없음). AI가 푼 검색어만 최근 500개 저장.
- 새 파일 `$HERMES_HOME/hejo_app/skill_catalog.db`(권한 600, hejo.db와 별개, 약 70~75MB): 표 `skills(id, identifier, name, description, source, trust, repo)`, 색인 `skills_source(source, id)`, FTS5 표 `stem`(porter unicode61)·`exact`(unicode61), `meta(version, generated_at, built_at)`. `skill_catalog_build.py`가 별도 프로세스로 임시 이름에 만든 뒤 `os.replace`로 통째 교체. 같은 폴더에 잠금 파일 `skill_catalog.lock`(flock). 지워도 다시 만들어지며 백업 대상 아님.
- 플러그인 묶음에 새 자료 파일 plugin/hejo_app/skill_words_ko.json(한글→영어 낱말표 396개)과 새 모듈 skill_catalog.py, skill_catalog_build.py, skill_words.py 추가. runtime.py `build_runtime`에 `service.skill_catalog`, `service.skill_words` 연결.
- UserDefaults 새 키 `hejo.skills.translationHintClosed`(번역 언어 안내를 닫았는지, SkillTranslationHint.swift의 `closedKey`). 검색어는 UserDefaults에 남기지 않는다고 코드 주석과 시험(REQ07_AC03)에 적혀 있다.
- 키체인 항목 변경 없음(diff에 해당 파일 없음).
- 설치·패키징 스크립트 변경 없음: scripts/hermes/install.sh, scripts/hermes/check-compat.sh, scripts/package, plugin/hejo_app/hermes_surface.json, VERSION은 diff에 없다. scripts/hermes 에서 바뀐 것은 시험 도구뿐이다 — compat_skills.py(+403), test_skills_compat.py(+360), fake_model_server.py(`--skills` 각본에 검색어 풀이 요청 처리 추가). scripts/ui-smoke/skill_market_server.py는 화면 확인용 가짜 서버.
- 되돌리기(handoff 8절): "앱과 플러그인을 이전 판으로 바꾸면 된다. 남은 `skill_catalog.db`는 지워도 되고 `skill_words` 표는 이전 판이 읽지 않는다."

### 기록된 시험

- 앱 전체 `bash scripts/test-app.sh`: 3,275개 통과, 실패 0 (impl-report 2절)
- HejoCore `swift test`: 472개 통과 (impl-report 2절)
- 플러그인 전체 `bash scripts/test-plugin.sh`: 7,253개 통과, 실패 0, 건너뜀 94(브라우저·Hermes 소스 미지정) (impl-report 2절)
- 격리 Hermes `check-compat.sh --skills` v1.0.2 · v1.0.7: 둘 다 RESULT PASS, 각 PASS 110줄, FAIL 0, 외부 호출 0 (impl-report 2절). T7 관측: 접두사 없는 짧은 이름으로 설치하면 이름이 같은 공식 스킬이 설치됨(종료 코드 0), `clawhub/`을 붙이면 생기지 않음. ClawHub 실제 받기와 실제 모델 풀이는 T7에서 확인하지 않음
- 계약 예시 `check-examples.py`: 501개 통과 (impl-report 2절)
- 개인정보 `check-private.sh`: 종료 0 (impl-report 2절). `--history`, `--self-test` 실행 기록은 문서에 없음
- 실제 목록 속도(다른 빌드가 없을 때, 15번): 모든 경우 중앙값 43ms 이하(기준 200ms), 최대 82ms (impl-report 2절, search-review 속도 표). 극단 검색 213~240ms는 기준 초과로 기록
- 실제 목록 검색 품질(search-review.md): 5.2절 검색어 13개 가운데 12개 통과, `카카오톡`은 '모두 나옴'(전체 10개 중 맞음 4). 더 본 검색어 중 `강아지 산책` 0/10, `일본어 공부` 5/8
- 실제 앱 확인 T8(impl-report 3절): 배포용 스크립트로 만든 앱을 시험용 번들 ID로 띄우고 가짜 서버(10만 줄)에 연결해 목록·한글 검색·AI 풀이 1회·이어 불러오기·ClawHub 설치/제거·공식 동명 차단·준비 중·예전 플러그인(405) 안내를 확인
- 미실행: T9(사용자 Mac의 실제 ClawHub 설치, 실제 AI 풀이, 실제 한글 입력기, macOS 번역 품질)
- 이 조사에서는 어떤 시험도 실행하지 않았다(읽기 전용). 위 수치는 모두 문서 기록이다.

### CHANGELOG에 더한 줄

- - 스킬 장터에서 공식 스킬뿐 아니라 ClawHub, skills.sh, GitHub 등에 공개된 스킬 약 10만 개가 처음부터 보인다. 아래로 내리면 이어서 불러오고, 왼쪽에서 출처별로 골라 볼 수 있다. 목록은 서버가 하루에 한 번 새로 받는다.
- - 스킬을 한글로 말하듯 찾을 수 있다. "유튜브 관련된 스킬"처럼 쓰면 알맞은 영어 낱말로 바꿔 찾고, 어떤 말로 찾았는지 보여 준다. 모르는 낱말은 AI가 한 번 풀고 그 결과를 기억한다. `설치됨` 탭의 찾기도 같다.
- - 공개 스킬의 이름과 설명이 영어·중국어·일본어면 macOS 번역으로 한국어를 보인다. 번역 언어를 받지 않은 Mac에서는 받는 방법을 알려 준다.
- - 공식 스킬과 이름이 같은 다른 스킬은 설치하지 못하게 막고 까닭을 보인다. 설치하면 이름이 같은 공식 스킬이 대신 들어오기 때문이다.
- - ClawHub에서 설치한 스킬을 `설치됨`에서 지운 뒤 둘러보기에 "설치 기록을 다시 확인해 주세요"가 남던 문제를 고쳤다.

### 충돌 파일 의도

#### `apps/macos/HejoCore/Tests/HejoCoreTests/ContractExampleTests.swift`

바꾼 곳은 넷이다. (1) 파일 위쪽 도우미: `hubJSON(_ reply: SkillExplainReply)` 바로 뒤에 `hubJSON(_ page: SkillCatalogPage)`와 `hubJSON(_ terms: SkillTerms)` 두 함수 추가(전체 목록 줄에는 tags·category가 없어 여섯 필드만 적는다). (2) `baseCases` 사전: `skills-explain-*` 항목 뒤, `events-subscribe.json` 앞에 새 예시 11개(`skills-catalog-{browse,search,preparing,invalid-cursor,invalid}.json`, `skills-terms-{words,saved,partial,ai,failed,invalid}.json`)를 `.hub(...)` 경우로 추가. (3) 고정 수: `pluginHTTPExamples`의 시험 제목 '400개'→'411개'와 `checked == 400`→`411`, `pluginFolderIsFullyCovered`의 제목 'HTTP 408'→'HTTP 419', `onDisk.count == 424`→`435`, `pluginCases.count == 400`→`411`. (4) 경로 표 대조의 `rows.count == 113`→`115`. 의도: 새 경로 둘의 요청·응답 재인코드와 오류 타입(.invalidCursor, .invalidRequest, .hermesError)을 예시로 고정.

합칠 때 지킬 점: 사전 항목과 도우미 함수는 양쪽을 모두 남긴다(사전이라 순서는 뜻이 없지만 키가 겹치면 안 된다). 숫자는 어느 한쪽을 고르면 안 되고 기준값에 각 브랜치의 증가분을 더해 다시 계산한다 — 이 브랜치의 증가분은 pluginCases +11(400→411), plugin 폴더 +11(424→435), HTTP 예시 +11(408→419), 경로 표 +2(113→115)다. `pluginCases.count + vaultCases.count(8) + events(15) + 1 == onDisk.count` 관계가 유지돼야 한다(411+8+15+1=435). 시험 제목 문자열 안의 수(411, 419)도 함께 고친다. `hermes/ 예시 30개`와 `vaultCases.count == 8`, 이벤트 15는 이 브랜치가 건드리지 않았다. 뼈대 단계의 보류 묶음 `pendingSkillExamples`는 HEAD에 남아 있지 않다(grep 0건).

#### `plugin/tests/test_contract_examples.py`

바꾼 곳은 여섯이다. (1) 머리 주석에 '스킬 전체 목록 5개와 검색어 풀이 6개를 더했다.' 한 줄 추가, `EXPECTED_HTTP_EXAMPLES = 408`→`419`. (2) 상수 `SKILL_WORDS_QUERY = "블렌더 강좌"` 추가, `SKILL_EXAMPLE_CALLS` 사전에 새 예시 11개의 (공개 원문 받기, AI) 기대 호출 수 추가(`skills-terms-ai`·`skills-terms-failed`만 (0, 1), 나머지 (0, 0)), `_skill_calls`에 `"build": 0` 열쇠 추가. (3) `test_registered_routes_equal_contract_route_table`의 `len(table) == 113`→`115`와 주석('스킬 장터 보조 POST 둘'→'넷'). (4) `_prepare_skills`: 초기화에 `build=0` 추가, 이름이 `skills-catalog-`·`skills-terms-`로 시작하면 새 함수 `_prepare_skill_catalog`로 넘기고 바로 반환. (5) 새 함수 `_prepare_skill_catalog`(예시의 줄로 목록 DB를 만들고 만들기 시작과 AI를 대역으로 바꿈 — 네트워크·자식 프로세스 없음)와 `_check_skill_catalog`(커서만 빼고 값 일치, 커서로 나머지 이어 읽기, 만들기는 preparing 예시에서만 1번, `skill_words`에는 AI가 푼 것만 저장)를 `_save_artifact` 앞에 추가. (6) `replay`의 `skills-` 분기: catalog·terms 예시는 `_check_skill_catalog`로, 나머지는 기존 전체 일치로 나눔.

합칠 때 지킬 점: 양쪽 추가를 모두 남긴다. `EXPECTED_HTTP_EXAMPLES`와 `len(table)`은 한쪽 값을 고르지 말고 증가분을 더한다(이 브랜치 +11, +2). `SKILL_EXAMPLE_CALLS`의 열쇠 집합은 `skills-*` 예시 전체와 같아야 한다는 것이 handoff 10절의 설계 전제이므로, 다른 브랜치가 `skills-*` 예시를 더했다면 이 사전에도 있어야 한다. `_prepare_skills`에서 `_skill_calls.update(fetch=0, ai=0, build=0)`가 조기 반환보다 앞에 있어야 하고, 조기 반환이 쉬운 설명용 `Llm` 대역 설정보다 앞이어야 한다(순서가 뜻을 가진다). `replay`의 `assert (_skill_calls["fetch"], _skill_calls["ai"]) == SKILL_EXAMPLE_CALLS[name]`는 두 갈래 공통으로 뒤에 남아야 한다. 뼈대 단계의 `PENDING_SKILL_EXAMPLES`는 HEAD에 남아 있지 않다(grep 0건). 재생 대상은 419 - 제외 2 = 417개다.

#### `docs/api-contract.md`

여덟 군데를 바꿨고 삭제 없이 더하기가 대부분이다. (1) 1.1절 표 `GET /api/skills/hub/{…}` 행: 한 줄을 그 자리에서 고침(search 용도 축소, ClawHub는 `clawhub/<이름>`). (2) 1.1절 표 `agent.plugin_llm` 행: 한 줄을 그 자리에서 고침(`skill_words.py`, 검색어 풀이, 예시 `skills-terms-ai.json` 추가). (3) 같은 표 끝에 새 행 1개(Hermes 공개 스킬 목록 주소). (4) 4절 경로 표: `/skills/explain` 행 뒤, `/head` GET 행 앞에 `/skills/catalog`·`/skills/terms` 2행. (5) 6절: 쉬운 설명의 길이 규칙 문단 뒤, **기기 작업 교환** 앞에 **스킬 전체 목록과 한글 검색** 묶음(머리 1줄 + 항목 10줄). (6) 10절: **쉬운 스킬 설명** 뒤, **스키마 3 → 4** 앞에 **스킬 검색어 풀이**·**스킬 전체 목록** 두 문단. (7) 14절 예시 목록: `skills-catalog-*` 5행(skills-explain-cached 앞)과 `skills-terms-*` 6행(skills-requirements-ok 뒤, summary-ok 앞). (8) 15절 끝(## 16 앞)에 '스킬 전체 목록과 한글 검색(2026-12-24 승인)' 한 줄.

합칠 때 지킬 점: (1)(2)는 기존 한 줄을 고친 것이라 다른 브랜치가 같은 행을 고쳤으면 한쪽을 고르지 말고 두 문구를 한 행에 합쳐야 한다. (3)~(8)은 양쪽을 모두 남긴다. 4절 경로 표의 행 수는 시험 두 곳이 고정한다(이 브랜치 기준 115) — 다른 브랜치가 행을 더하면 합계를 다시 세어 시험 수와 맞춘다. 14절 목록은 파일 이름 순으로 놓여 있으므로 그 자리를 지킨다(순서를 검사기가 강제하는지는 미확인). 15절 기록은 날짜 순으로 양쪽 줄을 모두 남기되, 이 줄의 '경로 표 113행 → 115행', '플러그인 HTTP 예시 408개 → 419개'는 기준 162eb785에서 센 값이므로 먼저 합쳐진 브랜치가 수를 바꿨다면 문장의 앞뒤 수를 실제 합계에 맞게 고친다. 6절·10절의 굵은 제목 **스킬 전체 목록과 한글 검색**은 ARCHITECTURE.md와 api.py 주석이 이름으로 가리키므로 제목을 바꾸지 않는다. 절 번호는 새로 만들지 않았다(기존 6절·10절 안에 묶음만 추가).

### 뜻이 부딪힐 수 있는 곳

- 고정 수의 합산: 두 시험 파일과 계약 15절이 예시·경로 수를 숫자로 고정한다(HejoCore: 411/419/435/115, 플러그인: 419/115). 다른 브랜치가 예시나 경로를 하나라도 더하면 글자 충돌을 풀어도 수가 틀려 시험이 깨진다. 이 브랜치 증가분은 플러그인 HTTP 예시 +11, plugin/ 폴더 +11, 경로 표 +2, 전체 예시 490 → 501이다.
- plugin/hejo_app/api.py의 `HejoRoute` 민감 경로 묶음에 `skill_catalog, skill_terms,` 한 줄을 `skill_requirements, skill_explain,` 줄 뒤에 넣었다. 다른 브랜치가 같은 묶음에 처리 함수를 더하면 같은 자리에서 부딪힌다 — 양쪽 이름을 모두 남겨야 한다(빠지면 검색어가 민감 경로 보호 밖으로 나간다). 새 경로 두 개는 `skill_explain` 뒤, `get_claude_memory` 앞에 있다.
- plugin/hejo_app/runtime.py `build_runtime`에서 `service.skill_notes` 바로 뒤에 `service.skill_catalog`, `service.skill_words`를 단다. 같은 자리에 서비스를 다는 다른 브랜치와 줄이 겹칠 수 있다. 양쪽 모두 남긴다.
- 공유 함수 동작 변경: `skill_notes._fields`가 모르는 필드 이름을 돌려줄 때 짝 없는 서로게이트를 `?`로 바꾸게 됐다(`key[:64].encode("utf-8", "replace").decode("utf-8")`). `skill_words.py`도 `_plugin_llm`·`_fields`를 가져다 쓴다(handoff 4.2절). 다른 브랜치가 skill_notes.py의 이 함수나 `_plugin_llm`을 고치면 세 경로(requirements·explain·terms)가 함께 영향받는다.
- 앱 화면 규약 변경(apps/macos/HejoApp/Sources/HejoApp/Skills/SkillMarketContracts.swift): `SkillSourceOption` 구조체, 상태의 `category`·`source`·`sources: [SkillSourceOption]`, 액션 `selectCategory(String)`·`selectSource(String)`를 없애고 `SkillSection`(all/category/source), `SkillSearchWording`, `SkillListTail`, `SkillFacet` 목록, 액션 `selectSection`·`submitQuery`·`listScrolled`·`loadMore`·`retryCatalog`·`retryTerms`·`applyBetterResults`·`searchHermes`를 넣었다. 스킬 장터 화면을 건드리는 다른 브랜치는 글자 충돌이 없어도 컴파일이 깨진다. 오른쪽 위 출처 버튼 제거, 검색칸 Enter가 목록 첫 줄을 고르던 동작(`focusList`) 제거도 같은 화면의 배치·동작 변화다.
- HejoCore 공유 자료형: `SkillHubService` 프로토콜에 `catalog(groups:source:cursor:limit:)`, `terms(query:generate:)`가 필수 메서드로 추가됐다. 이 프로토콜의 다른 구현(시험용 가짜 포함)을 가진 브랜치는 두 메서드를 채워야 빌드된다. 오류 열거형에 `catalogUnavailable` 값도 추가됐다(같은 열거형에 값을 더하는 브랜치와 switch 망라성 주의).
- `SkillInputField`에 기본값이 있는 `onLiveText`(조합 중 글자 포함)가 추가되고 `SkillInputNSTextView`·`SkillInputTextArea`가 바뀌었다. 이 부품을 쓰는 파일은 Skills/ 폴더 밖에는 없다(grep 확인). 입력칸 부품을 고치는 다른 브랜치가 있으면 조합 중 글자 알림과 부딪힐 수 있다.
- scripts/hermes/fake_model_server.py `_skills_plan`: `schema = json.dumps(body.get("response_format") ...)` 줄을 위로 올리고, 응답 형식에 `"concepts"`가 있으면 검색어 풀이로 가리는 분기를 쉬운 설명 분기보다 앞에 넣었다. 같은 `--skills` 각본을 고치는 브랜치와는 분기 순서가 뜻을 가진다(풀이 분기가 먼저). `check-compat.sh --skills`의 PASS 줄 수(110)도 다른 각본 추가와 합쳐지면 달라진다.
- origin/main이 1커밋 앞서 있다(23c24826: scripts/test-plugin.sh, scripts/plugin-tests/, AGENTS.md, plugin/README.md). 이 브랜치와 겹치는 파일은 없지만 플러그인 시험 실행 방식이 바뀌었으므로, impl-report의 '7,253개 통과, 건너뜀 94'는 새 실행기에서 다시 확인해야 하는 수치다. 새 시험 파일 5개(test_skill_catalog*.py, test_skill_words*.py, test_skill_search_flow.py)가 새 실행기의 나눔에 잡히는지는 미확인.
- CHANGELOG.md `[Unreleased]` 맨 위에 5줄을 넣었다. 다른 브랜치도 같은 자리에 넣으므로 글자 충돌이 난다 — 모든 줄을 남긴다. docs/ARCHITECTURE.md도 스킬 장터 흐름 줄 뒤, 저장 표의 '쉬운 스킬 설명' 행 뒤, 모듈 표의 `head/learning.py` 행 뒤에 줄을 더했으므로 같은 표에 행을 더하는 브랜치와 인접 충돌이 날 수 있다.
- 앱과 플러그인의 판 맞춤: 새 앱이 예전 플러그인에 붙으면 새 경로가 404/405로 오고, 앱은 공식 스킬만 보이며 플러그인 업데이트 안내를 낸다(impl-report 3절·5절). 전체 목록과 한글 검색은 플러그인까지 게시되고 게이트웨이가 새 플러그인을 읽어야 동작한다. 새 플러그인은 첫 요청 때 별도 프로세스로 공개 목록(압축 약 12MB, 풀면 48.6MB)을 받아 약 70~75MB 파일을 만든다.
- 상태 단어·이벤트 종류·`contract_version`·스키마 번호는 바꾸지 않았다(계약 15절 문구와 diff로 확인). `skill_words` 표는 스키마 번호 없이 더해지므로, 스키마 번호를 올리는 다른 브랜치와 번호 충돌은 없다.
- 다른 브랜치와의 실제 겹침 여부는 이 조사 범위(이 브랜치 하나, 읽기 전용) 밖이라 미확인이다. handoff 0절의 "로컬 브랜치 가운데 Skills/ 폴더나 skill_notes.py를 main과 다르게 가진 것은 없다 [확인]"은 2026-12-24 계획 시점의 기록이다.

## hejo/webapp-light (`763273d4`)

조사 분류: **부분 완료**

아이폰 웹앱 화면이 맥 앱의 라이트 모드(작은 창)와 같은 모양으로 통째로 바뀐다. 움직이는 관제실 그림, 진행 중·확인 필요 개수, 프로젝트 바꾸기, 새 주제, 사진·파일 첨부, 답 멈추기·평가·복사, 모델·추론·권한 선택, /commands 13개와 /skills, 헤드 음성 통화, 보안 입력과 브라우저 조작 응답이 웹앱에 들어간다. 홈 화면에 추가한 웹앱은 허락 대기·질문·답 완료·실패를 아이폰 알림으로 받는다(사용자가 켤 때만, 대화 내용은 넣지 않음). 홈 화면 아이콘이 졸고 있는 고양이로, 이름이 HEJO.로 바뀌며, 전에 추가한 아이콘은 지우고 다시 추가해야 새 화면이 된다. 맥 앱 코드는 바꾸지 않았다(변경 235개 파일은 plugin/, docs/, scripts/, CHANGELOG.md뿐).

### 분류 근거

작업 문서 폴더 (webapp-light 작업 사본)/docs/changes/dcb88176-99e0-4743-8dfe-ad50219070de/ 에 verdict.md와 impl-report.md는 없다(있는 것: handoff.md, plan-review.md, spec.md, design.md, contracts.md, tasks.md, iphone-check.md, evidence/integration.md 등). 따라서 최종 독립 검증 판정 문서는 없고, 아래 문구로 판정했다.
- handoff.md 6번: "위험도 고위험: 로그인 쿠키, 허락, 보안 입력, 주제 영구 삭제, 마이크, 새 외부 전송(Apple 알림 서버). 필요한 증거 수준 1~3, 아이폰 항목은 4. 자체 점검뿐이므로 최대 판정은 부분 완료다."
- evidence/integration.md 첫 줄: "구현한 대화의 자체 점검이며 독립 검증이 아니다."
- evidence/integration.md '확인하지 못한 것': "부드러움(AC 17): ... 14개 중 6개가 환경 이유로 실패했다", "실제 아이폰: iphone-check.md의 17항목 모두".
- iphone-check.md: "결과의 처음 값은 모두 미확인이다"(17행 모두 '미확인').
검증 주체: 계획은 계획 검증 3회차에서 APPROVED(plan-review.md, 1·2회차 BLOCKED 뒤 보완. 검증자가 누구인지는 문서에 적혀 있지 않음). 구현은 구현한 대화의 자체 점검(integration.md). integration.md '경계 없는 화면' 절에 "독립 검토에서 나온 결함 ... 을 고치고 시험을 더한 뒤의 결과"라는 문구가 있으나 그 검토의 주체·판정 기록 파일은 없다. 커밋의 Co-Authored-By는 Claude Opus 5.6.
integration.md가 확인한 마지막 커밋은 17e761d1이고 HEAD 763273d4는 그 뒤의 문서 커밋(점검 기록)이다. worktree는 깨끗하다(미커밋 변경 없음).

### 릴리스를 막는 근거

- 없음

### 남은 문제와 미확인

- [릴리스 담당 판단 필요] 고위험으로 분류된 변경인데 독립 검증 판정 문서(verdict.md·impl-report.md)가 없다. handoff.md: '자체 점검뿐이므로 최대 판정은 부분 완료다'
- 실제 아이폰 확인 17항목 모두 '미확인'(iphone-check.md): 로그인·화면, 스크롤 부드러움, 관제실 움직임, 프로젝트 전환, 한글 조합 중 @·/ 입력, HEIC 첨부, 정지·평가·복사·모델, 알림 켜기·시험 알림·소리, 잠금 중 알림, 앱 닫힌 때 허락 알림과 아이콘 숫자, 보이는 동안 알림 없음, 통화(이어폰·스피커·2분), 잠금 때 통화 종료, 보안 입력, 비행기 모드 재전송, 로그아웃 뒤 알림 없음, 모든 기기 알림 끄기. 준비 조건: 새 플러그인을 서버에 설치하고 Hermes 재시작, 기존 홈 화면 아이콘은 지우고 다시 추가
- 부드러움(AC 17) 미충족: integration.md '측정한 환경은 빈 페이지도 초당 16프레임이라 test_webapp_smooth.py의 14개 중 6개가 환경 이유로 실패했다. 기준은 그대로 두었다.' spec은 '환경 자체가 기준을 못 넘으면 통과로 적지 않는다'고 함
- 실제 Hermes 호환 검사 전체 판정 실패(integration.md): 'v1.0.2, v1.0.7 웹앱·알림 항목 모두 통과. 전체 판정은 2건 때문에 실패: 직원 기본 모델 저장 HTTP 502, plugins validate 실패 1건. v1.0.2는 이번 변경이 없는 0.8.13에서도 같은 항목이 같은 건수로 실패했다'. v1.0.7에서 이 2건이 이번 변경과 무관한지는 문서에 없다(미확인)
- 기기에서 확인 못 한 근거 추정(integration.md): 홈 화면 앱이 화면 맨 아래까지 쓰는지는 'WebKit 보고를 근거', 맨 위 흐림이 없어지는지는 'WebKit 소스를 근거', 유리 모양은 '시험용 Chromium에서 봤고' 아이폰 미확인, '홈 화면의 아이콘과 이름은 아이폰에서 확인하지 못했다'
- 시간 문제로 적힌 흔들리는 시험(integration.md): 알림 등록 해제 2개가 '컴퓨터 부하가 60 안팎일 때 나온 시간 문제이고 다시 돌려 통과', '바뀐 알림 키 시험은 이 변경과 관계없는 시간 문제로 보이며 5회 다시 돌려 모두 통과'. 마지막 기록은 웹앱 정적·브라우저 457개 중 455개 통과(나머지 2개는 재실행으로 통과했다는 설명)
- 알려진 한계(integration.md): 다른 기기에서 바꾼 모델·추론 설정은 답이 끝나거나 창을 열거나 다시 연결될 때 보임 / 서버를 다시 시작한 직후에는 앱을 보고 있어도 알림이 한 번 올 수 있음 / 다시 시도의 응답을 잃으면 앱이 최신 글을 읽어 중복을 막으며 서버는 같은 재시도를 두 번 받아 줌
- 알림 한계(spec 알림 규칙·iphone-check 표 아래): 앱을 닫아 둔 사이 로그인이 만료되고 같은 아이폰에서 다른 사용자가 로그인하면 이전 알림 등록이 남는다. 맥에서 답하면 닫혀 있는 아이폰의 아이콘 숫자는 다음 알림이나 앱을 열 때까지 남을 수 있다
- handoff.md 10번 미확정: 'Apple이 고정 sub를 받는지', '설치된 프록시의 마이크·본문 크기 제한'은 실제 아이폰에서만 알 수 있음. '되돌린 뒤 남은 서비스 워커가 저절로 지워지는지는 확인하지 않았다'
- 의존성 확인 범위(plan-review R-1): httpx와 cryptography는 Hermes v1.0.2·1.0.4의 기본 의존성인 것을 확인했고 '그 뒤 버전은 확인하지 못했다'(없으면 알림만 꺼지도록 설계)
- 되돌리기 주의(design 10절 4번): 이전 버전으로 되돌렸다가 새 버전을 다시 올리기 전에는 Hermes를 멈추고 push_subscriptions를 비워야 한다(안 비우면 그 사이 로그아웃한 아이폰에 알림이 다시 갈 수 있음)
- 계약 변경 승인 근거(handoff 11번): 보안 입력 허용·알림 경로와 저장·음성 통화의 계약 변경은 '병렬개발 시작 승인이 곧 승인'으로 처리됨. 별도의 사용자 승인 기록 파일은 문서 폴더에 없다
- tasks.md '유지 파일(수정 금지)' 표에 있는 W/icons/, viewport.js, viewport.test.mjs가 이후 2026-12-24 사용자 요청 커밋(61caa033, 17e761d1)에서 바뀌었다. tasks.md의 표는 갱신되지 않았다
- 용량: 관제실 그림 약 4.7MB가 저장소·설치물에 추가됨(handoff 10번. 앱을 열 때마다 첫 그림 약 441KB를 받음)
- 푸시·릴리스 관련 사용자 승인 여부는 문서에 없다(미확인). 이 브랜치의 --history 개인정보 검사는 integration.md 첫 표(522a937d 시점)에 '통과'로 적혀 있고 그 뒤 커밋에서는 '개인정보 검사 통과'로만 적혀 있다

### 계약 변경

- docs/api-examples: 변경 없음(추가·수정 파일 0개). 경로 표 113행·예시 수(HTTP 408, 이벤트 15)·이벤트 10종·오류 코드는 그대로
- 1.1절 Hermes 경로 표: GET /api/audio/voice-live/status?profile= 와 POST /api/audio/voice-live/session?profile= 두 행의 사용자 칸 'C' → 'C, 웹앱'
- 1.13절 웹앱 연결 첫 문단: '경로·요청·응답 모양은 새로 만들지 않고 4절 그대로 쓴다' → '4절과 6절 확장 경로의 것만 쓴다'
- 1.13절 4번(저장 금지)에 서비스 워커 예외 추가: sw.js 하나, 알림 표시와 누름 전달만, 요청 가로채기·저장 금지, 사용자가 알림을 켤 때만 등록
- 1.13절 새 항목 8번 음성 통화(WebRTC로 OpenAI와 직접, 3번 같은 출처의 유일한 예외, 잠금·앱 전환·로그아웃·헤드 변경 때 종료), 9번 보안 입력(값은 입력칸에만, 재전송 금지, '화면 열기'를 눌러야 화면을 읽음, canvas에만 그림), 10번 아이폰 알림(표준 Web Push, 등록은 켜기를 누를 때만, 로그아웃·사용자 변경 때 삭제)
- 6절 보안 입력 카드: '웹앱.' 한 줄 추가(웹앱은 도움 요청이 와도 화면을 자동으로 열지 않고 '화면 열기'를 눌러야 첫 화면 GET을 보냄. 자동 확대 규칙은 맥 앱의 것)
- 6절 헤드 음성대화: '요금 관문(앱)' → '요금 관문(맥 앱과 웹앱)'
- 6절 새 절 **아이폰 알림**(**헤드 저장소 (V7.7)** 바로 앞): 확장 경로 5개 GET /push → {public_key, gate}, PUT /push/subscription(켜기 {gate, endpoint, p256dh, auth, kinds} / 종류 바꾸기 {id, rev, kinds}) → {id, kinds, rev}, DELETE /push/subscription({endpoint} 또는 {all: true}) → {removed}, POST /push/presence({endpoint, visible}) → {id, kinds, rev}, POST /push/test({id}) → {sent, reason: null|unknown|rejected|unreachable}. kind는 approval·question·completed·failed. gate·rev 규칙, 40초 붙잡기, endpoint는 .push.apple.com HTTPS만, 정리 규칙(404·410, 90일, 열쇠 교체, 10대 한도). '새 이벤트 종류와 새 오류 코드는 없다'
- 10절 새 문단 **아이폰 알림 등록**: push_subscriptions 표, meta.push_gate, 서명 열쇠 파일 $HERMES_HOME/hejo_app/push_vapid.pem(스키마 번호 4 그대로)
- plugin/tests/test_contract_examples.py: 6절 확장 경로를 세는 정규식에 POST·DELETE와 push 경로를 더하고 len(extra) 6 → 11(len(table) == 113은 그대로)
- 계약 밖 문서: docs/ARCHITECTURE.md 3절(웹앱 줄, 아이폰 알림 흐름 줄 추가), 4절 저장 칸 표(웹앱 화면 메모리 줄 수정, 아이폰 알림 등록·알림 서명 열쇠·아이폰의 알림 등록과 sw.js 3줄 추가), 5절(아이폰 알림 줄 추가), 6절(### 아이폰 알림 전송 추가, 마이크 절에 웹앱 문단)

### 저장 구조 변경

- 플러그인 DB 새 표 push_subscriptions(id PK, endpoint UNIQUE, p256dh, auth, key_id, kinds, rev DEFAULT 1, created_at, seen_at, last_ok_at, last_error). plugin/hejo_app/store.py에 _PUSH_TABLE과 Store._ensure_push() 추가(_ensure_vault() 다음에 호출). CREATE TABLE IF NOT EXISTS이며 스키마 번호 4와 MIGRATIONS 목록은 그대로, 기존 행 이관 없음. 이 표에 닿는 모듈은 push/book.py뿐
- 플러그인 DB meta 키 push_gate 추가(전체 끄기·서명 열쇠 교체 때 바뀌는 무작위 값, push/book.py GATE_META_KEY)
- 새 개인 파일 $HERMES_HOME/hejo_app/push_vapid.pem(권한 600, P-256 서명 열쇠). 처음 필요할 때 만들고 덮어쓰지 않음(push/crypto.py가 O_EXCL·0o600으로 생성, 권한·소유자 검사)
- 런타임: Runtime에 push 필드 추가, build_runtime이 create_push(store, bus, views, clock)로 만들고 ensure_background에서 push.start(), shutdown에서 push.close()
- 의존성: plugin/pyproject.toml dependencies에 httpx==0.28.1 추가(cryptography는 기존), plugin/uv.lock 갱신
- 설치 스크립트: scripts/hermes/check-deps.sh의 확인 모듈 'fastapi starlette' → 'fastapi starlette httpx cryptography'. scripts/hermes/compat_webapp.py·test_webapp_compat.py에 sw.js·관제실 그림·알림 경로·PUT/PATCH/DELETE 확인 추가, scripts/hermes/README.md 6번 항목 설명 수정. install.sh 변경은 없음
- UserDefaults 키·키체인 항목: 변경 없음(맥 앱 소스 변경 0개)
- 웹앱 쪽 저장: 브라우저 저장소는 여전히 쓰지 않음. 아이폰 기기에 서비스 워커 sw.js와 Web Push 등록이 새로 생김(iOS 소유, 알림을 켤 때만)
- plugin/hejo_app/hermes_surface.json 변경 없음

### 기록된 시험

- [522a937d 통합 시점] 웹앱 단위 645개 통과 / 웹앱 정적·브라우저·보안 입력 브라우저 431개 통과, 건너뜀 0 / 플러그인 전체(scripts/test-plugin.sh) 7128개 통과, 실패 0, 건너뜀 434 / 사파리 엔진(check-webkit.sh) 커밋 전 5회·커밋 뒤 2회 통과 / 관제실 그림 626컷(office-build.json)·음성 사본·움직임·낮밤 기록 맥 원본과 일치 / 일부러 틀리게 하기 5가지 모두 해당 시험이 실패함을 보고 되돌림 / HejoCore, 예시 490개, 설치 검사, 의존성 검사(가짜 Hermes) 통과 / 개인정보 검사(기본·--self-test·--history) 통과
- [522a937d] 실제 Hermes v1.0.2, v1.0.7(check-compat.sh): 웹앱·알림 항목 모두 통과, 전체 판정은 2건(직원 기본 모델 저장 HTTP 502, plugins validate 실패 1건) 때문에 실패
- [61caa033 대화 자리 넓히기] 웹앱 정적·브라우저·보안 입력 브라우저 446개 통과 / 플러그인 전체(웹앱 단위 646개 포함) 통과 7128·실패 0·건너뜀 438 / 사파리 엔진, 예시 490개, 개인정보 검사 통과 / 화면 크기 6종 캡처에서 글 잘림 없음
- [77b2ab76 경계 없는 화면] 웹앱 정적·브라우저·보안 입력 브라우저 456개 중 453개 통과(실패 3: 알림 등록 해제 2개는 부하 때 시간 문제로 재실행 통과, 결과물 칩 1개는 시험 문제로 다음 절에서 고침) / 플러그인 전체 통과 7128·실패 0·건너뜀 448 / 사파리 엔진, 예시 490개, 개인정보 검사 통과 / 입력창 글자 최저 대비 어두움 4.68, 밝음 4.75 / 화면 크기 6종 캡처 겹침·잘림 없음
- [17e761d1 아이콘·이름·통화 칸·편명 줄, 마지막 기록] 웹앱 정적·브라우저·보안 입력 브라우저 457개 중 455개 통과(결과물 칩 시험은 고친 뒤 12회 모두 통과, 바뀐 알림 키 시험은 5회 재실행 모두 통과) / 플러그인 전체(웹앱 단위 646개 포함) 통과 7129·실패 0·건너뜀 448 / 사파리 엔진, 예시 490개, 개인정보 검사 통과
- 부드러움 test_webapp_smooth.py: 14개 중 6개 환경 이유로 실패(통과로 적지 않음)
- bash scripts/test-app.sh(HejoApp 전체 시험) 실행 기록은 문서에 없다(맥 앱 코드 변경이 없다고만 되어 있음). HEAD 763273d4(문서 커밋) 기준의 재실행 기록도 없다
- 이 조사에서는 시험·빌드를 실행하지 않았다(읽기 전용)

### CHANGELOG에 더한 줄

- - 아이폰 웹앱을 맥 앱의 라이트 모드와 같은 화면으로 바꿨다. 움직이는 관제실 그림, 진행 중·확인 필요 개수, 헤드 통화, 주제 선택이 위에 있고, 대화는 테두리 없이 화면 바닥까지 이어지며 반투명한 입력창이 그 위에 뜬다. 앱을 열면 헤드의 프로젝트가 보이고, 직원 이름 칸을 누르면 프로젝트를 바꿀 수 있다.
- - 홈 화면에 추가한 웹앱이 화면 맨 아래까지 쓰고, 맨 위의 흐린 띠가 없다. 전에 추가한 아이콘은 지우고 사파리에서 다시 추가해야 바뀐다. 이때 다시 로그인하고 알림도 다시 켠다.
- - 웹앱의 홈 화면 아이콘을 관제실에서 졸고 있는 고양이로, 이름을 `HEJO.`로 바꿨다.
- - 웹앱에서 새 주제 시작, 사진과 파일 첨부, 답 멈추기와 이어 보내기, 답 평가, 복사, 제목 바꾸기·보관·삭제, 모델·추론·권한 선택, 대화 압축을 할 수 있다.
- - 웹앱 입력창에서 `/commands`로 자주 쓰는 일 13개를 바로 하고, `/skills`와 `@`로 스킬과 직원을 고른다.
- - 웹앱에서 헤드와 음성으로 통화한다. 맥 앱과 같은 설정과 ChatGPT 계정을 쓰고, 화면을 잠그거나 다른 앱으로 넘어가면 통화가 끝난다.
- - 웹앱에서 인증번호 같은 보안 입력과 브라우저 조작 요청에 답할 수 있다. 결제 허락과 금고는 맥 앱에서 한다.
- - 홈 화면에 추가한 웹앱이 아이폰 알림을 보낸다. 허락 대기, 질문, 답 완료, 실패를 알리고, 누르면 그 대화가 열린다. 대화 내용은 넣지 않는다. iOS 16.4 이상이 필요하고, 알림은 사용자가 켤 때만 켜진다.

### 충돌 파일 의도

#### `plugin/dashboard/webapp/js/store.js`

충돌 상대는 hejo/chat-order-instant로 확인했다(같은 파일의 putMessage·markDelivered·applyMessageEvent를 바꿈). 이 브랜치가 바꾼 곳과 의도:
(1) applyMessageEvent를 둘로 나눔: 새로 내보내는 applyChatEvent(chat, event)가 대화 하나에 이벤트를 반영하고, applyMessageEvent는 그것을 state.chat에 적용만 한다. 의도는 session.js가 메모리에 둔 최근 10개 주제의 대화(session.js 282행 kept.chat = applyChatEvent(...))에도 같은 규칙을 쓰는 것.
(2) putMessage: 이미 가진 글을 바꿀 때 이벤트에 rating이 없으면 알던 rating을 남긴다('이벤트에는 평가가 실리지 않는다').
(3) markDelivered: 대기 글과 서버 글의 첨부 id 집합(fileKey)까지 같아야 '전달 확인 중'으로 본다.
(4) applyPendingEvent·mergePending: cardProjects(주제 id → 프로젝트 id)와 pendingInfo{loaded, truncated} 추가, dev_link.attention이 있는 주제도 카드 대기로 셈, dropCard 도우미.
(5) 서명 변경: holdStreams(state) → holdStreams(chat), mergeProjects(state, projects, head, events) → mergeProjects(state, projects, events)(headProjectId 상태 제거, kind==='head'와 지금 보는 프로젝트를 남김), putProject에서 headProjectId 제거, mergeTopicPage가 topics.complete를 채움.
(6) 파일 끝에 새 내보내기 추가: forgetMessages, removeTopic, recordDeliveries, advanceDeliveries, applyDeliveryEvent(전달 장부), isSilent, isReply.
합칠 때 지킬 점(양쪽 모두 남긴다):
- 상대의 applyMoved(addCreated(chat, data.message), data.moved)는 applyMessageEvent가 아니라 applyChatEvent의 message.created 줄에 넣어야 메모리에 둔 주제에도 순서 이동이 반영된다.
- applyEvent의 message.created는 상대의 settleSend(state, data)를 쓰되, settleSend·markDelivered 안의 본문 비교에 이 브랜치의 fileKey 첨부 비교를 유지하고 상대의 messageId 기록·중복 방지도 유지한다.
- putMessage는 상대의 seq·afterGap 구조를 받되, 가진 글을 바꾸는 두 경로(같은 자리 교체, 더 큰 seq로 옮김) 모두에서 rating 보존을 유지한다.
- hasGap·joinPage·mergeMessagePage 쪽은 이 브랜치가 건드리지 않았으므로 상대 것을 그대로 받는다. holdStreams는 chat을 받는 이 브랜치 모양을 유지한다(session.js가 그렇게 부른다).
- 함수 순서는 뜻이 없고 번호·목록도 없다. 내보내는 이름이 빠지지 않는 것이 중요하다(session.js 5~6행이 advanceDeliveries, applyChatEvent, applyDeliveryEvent, forgetMessages, hasGap, holdStreams, isReply, isSilent, recordDeliveries, removeTopic 등을 가져온다).

#### `plugin/tests/webapp/session.test.mjs`

이 브랜치 변경: +635/-19.
(1) import에 LIMITS(contract.js), createEventStream(events.js) 추가.
(2) setup()의 가짜 API 기본값 변경: head가 {profile, project_id}를 돌려주고 agents, renameTopic, archiveTopic, deleteTopic, interrupt, retryDelivery, rate 추가.
(3) 기존 시험을 새 동작에 맞춰 고침: 목록 화면(listOpen·openList·closeList)과 headProjectId가 없어져 '첫 프로젝트의 첫 주제를 연다', head 상태 {state, profile, projectId}, '프로젝트를 바꾸면 첫 주제를 연다(AC3)', '지워진 주제를 열면 오류를 돌려주고 첫 주제로 간다' 등으로 교체. '이어받은 뒤' 시험은 주제 목록을 한 번 더 읽는 것(topics + 1)으로 바뀜.
(4) 파일 끝(원래 520행 뒤)에 새 시험 약 45개 추가: 헤드 시작, 주제 목록 이어 읽기와 complete(AC4), 메모리 10개(AC18), 제목·보관·삭제·정지(AC9), 전달 장부, 평가, 안 읽음, 알림에서 열기, onEvent, 로그아웃(AC18) 등. 모듈 수준 도우미 HEAD, headProject, withHead, paged, mine, delivery, states 추가.
합칠 때 지킬 점:
- 상대(chat-order-instant)는 import에 createOutbox를, 212행 부근에 도우미 steered·idsOf와 시험 3개를 더했다. import는 세 줄 모두 남기고 시험도 양쪽 모두 남긴다. 도우미 이름은 겹치지 않는다(이 브랜치 mine/delivery/states, 상대 steered/idsOf). 위치·순서는 뜻이 없다.
- 상대 시험 '보낸 글의 응답과 이벤트는 어느 쪽이 먼저 와도...'는 createOutbox를 session 없이 만든다. 이 브랜치의 outbox.js는 성공 뒤 session.noteDeliveries(result.deliveries)를 부르므로(outbox.js 62행) 합친 뒤에는 session: env.session(또는 noteDeliveries가 있는 대역)을 넘겨야 한다. 글자 충돌 없이 깨지는 곳이다.
- 상대 시험이 기대하는 초기 상태가 이 브랜치의 새 시작 동작(ready 뒤 첫 주제가 자동으로 열림, 다시 연결 때 주제 목록도 다시 읽음)에서도 맞는지 합친 뒤 실행해 확인해야 한다(미확인: messages 호출 횟수 reads+1·reads+2를 세는 단언이 있음).
- 이 브랜치가 고친 기존 시험의 옛 모양(listOpen, headProjectId)을 되살리면 안 된다.

#### `plugin/tests/webapp/store.test.mjs`

이 브랜치 변경: +42/-1.
(1) import 줄을 여러 줄로 바꾸며 isSilent, mergePending, mergeProjects, removeTopic 추가.
(2) 주제 이벤트 시험 뒤에 새 시험 4개: 카드 대기와 cardProjects·pendingInfo·dev_link.attention, mergeProjects가 헤드와 지금 보는 내장 공간을 남김, 평가 없는 완료 이벤트가 rating을 지우지 않음, 첨부가 다르면 전달로 보지 않음.
(3) '알림은 모아서 한 번' 시험 뒤에 isSilent 시험 1개.
합칠 때 지킬 점:
- 상대(chat-order-instant)는 같은 import 줄에 hasGap을 더했다. 합친 import는 applyEvent, clearPrivate, createStore, hasGap, isSilent, mergeMessagePage, mergePending, mergeProjects, removeTopic, waitingCount 모두여야 한다.
- 상대는 155행 부근에 도우미 move·steered·ids·asks·answering과 시험 11개를 더했다. 양쪽 시험을 모두 남긴다. 도우미 이름은 겹치지 않고 순서는 뜻이 없다(다만 상대 도우미는 mine·open·streaming·delta 정의 뒤에 있어야 한다).
- 이 브랜치의 '첨부가 다르면...' 시험과 상대의 'client_message_id가 있으면 그 대기만...'·'페이지와 이벤트가 어느 순서로 와도...' 시험은 모두 markDelivered/settleSend를 본다. store.js에서 fileKey 비교와 messageId 규칙을 둘 다 남겨야 양쪽이 통과한다. 이 브랜치의 send() 도우미가 만드는 대기 글에는 attachments가 없을 수 있는데 fileKey가 undefined를 빈 목록으로 다루므로 상대 시험의 대기 글 모양과도 맞는다(코드 읽기 근거, 실행 미확인).

### 뜻이 부딪힐 수 있는 곳

- [hejo/approval-delivery와 뜻 충돌, 확인함] plugin/tests/test_push.py의 test_words_and_kinds_equal_the_mac_source는 맥 NotificationPolicy.swift를 읽어 정규식 'NotificationNotice( id: "(\w+):" + ..., topicID: [\w.]+)' 4건을 요구한다. approval-delivery는 그 줄을 'id: approvalPrefix + pending.id', 'topicID: Pending.approval(pending).answerTopicID)'로 바꾸므로 합치면 이 시험이 4건을 찾지 못해 실패한다. 뜻도 달라진다: 맥은 허락·질문 알림을 답할 주제(origin)로 열고 1초 기다려 풀린 것은 알리지 않게 되는데, 이 브랜치의 push/rules.py는 pending.topic_id를 쓴다. 합칠 때 push 규칙과 시험을 맥 새 규칙에 맞출지 결정이 필요하다
- [hejo/chat-order-instant와 뜻 충돌] 그 브랜치는 message.created 이벤트와 전송 응답에 moved·client_message_id를 더한다(계약 6절). 이 브랜치의 새 웹앱 코드(session.js의 최근 10개 주제 메모리, 전달 장부, 안 읽음, 바뀐 조각만 그리는 chatrow)는 moved 없이 쓰였다. store.js를 합친 뒤 메모리에 둔 주제에도 이동이 반영되는지, outbox의 createOutbox가 session을 필수로 받는 점(위 session.test 항목)을 함께 맞춰야 한다. 이 브랜치가 다시 쓴 가짜 서버 plugin/tests/webapp_server.py가 moved·client_message_id를 내는지는 미확인
- [웹앱 공유 상태·이름 제거] contract.js 초기 상태에서 listOpen·headProjectId가 없어지고 head{state, profile, projectId}, cardProjects, pendingInfo, unread, focusPending, deliveries, ratings, sheet 등이 생겼다. CHOICE_LABEL 내보내기가 contract.js에서 빠졌다. session.openList/closeList도 없어졌다. 다른 브랜치의 웹앱 코드·시험이 옛 이름을 쓰면 글자 충돌 없이 깨진다. chat-order-instant는 contract.js의 Send typedef에 messageId를 더했고 이 브랜치는 대기 글에 attachments·mode를 더했다(둘 다 남겨야 함)
- [plugin/tests/test_contract_examples.py 같은 함수] 이 브랜치는 test_registered_routes_equal_contract_route_table에서 확장 경로 정규식과 len(extra) 6 → 11을 바꿨다(표 113은 그대로). 바로 위 줄 len(table) == 113을 approval-delivery(115)와 skill-catalog(115)가 각각 바꾼다. 합칠 때 표 행 수는 들어가는 브랜치의 증가분을 모두 더한 값으로, extra는 11로, 정규식의 push 부분은 유지해야 한다. EXPECTED_HTTP_EXAMPLES(408)·EXPECTED_EVENT_EXAMPLES(15)는 이 브랜치가 건드리지 않았지만 approval-delivery(416), skill-catalog(419), head-voice-ticket·head-wait-flight(409, 이벤트 16), chat-order-instant(이벤트 16)가 각각 바꾸므로 합산이 필요하다
- [계약 문서 같은 자리] 이 브랜치가 넣은 곳: 1.1절 voice-live 두 행(78~82행 부근), 1.13절 4번과 새 8·9·10번, 6절 보안 입력 카드의 '웹앱.' 줄(876행 부근), 6절 요금 관문 줄(1211행), 6절 **아이폰 알림** 절(1222행 부근, **헤드 저장소** 앞), 10절 **아이폰 알림 등록** 문단(1631행 부근). 다른 브랜치의 변경 구간이 가깝다: head-voice-ticket·head-wait-flight(@@53, @@1232), skill-catalog(@@90, @@1570), approval-delivery(@@1231, @@1568), preview-actions(@@876, @@882 보안 입력 절). 1.13절에 다른 브랜치가 항목을 더하면 번호 8·9·10이 겹친다. 6절·10절 문단은 양쪽 모두 남긴다
- [plugin/hejo_app/api.py] HejoRoute의 엔드포인트 튜플 끝에 get_push, put_push_subscription, delete_push_subscription, push_presence, push_test를 더했고 /events 뒤에 경로 5개를 넣었다. approval-delivery·preview-actions·skill-catalog도 api.py를 바꾼다. 튜플은 합집합으로 남겨야 한다(빠지면 그 경로가 HejoRoute 처리에서 빠짐)
- [plugin/hejo_app/store.py·runtime.py] store.py: _ensure_vault() 다음에 _ensure_push() 호출, MIGRATIONS 앞에 _PUSH_TABLE. approval-delivery도 store.py에 agent_grants 표를 더한다. 스키마 번호는 둘 다 4 그대로이며 ensure 호출을 모두 남긴다. runtime.py: Runtime.push 필드, ensure_background 맨 앞의 push.start(), shutdown 맨 앞의 push.close(), build_runtime의 push=create_push(...) 인자. head-voice-ticket·head-wait-flight·preview-actions·skill-catalog도 runtime.py를 바꾼다. shutdown에서 push.close()가 다른 정리보다 먼저 와야 한다는 주석('끝내면서 생기는 이벤트로 아이폰을 울리지 않는다')이 있다
- [이벤트 구독자 수] 알림 모듈은 등록이 있을 때만 EventBus를 구독한다(plan-review: 상시 구독은 기존 test_events.py의 구독자 수를 깨뜨림). 다른 브랜치가 EventBus 구독자를 더하거나 구독자 수를 세는 시험을 바꾸면 함께 확인해야 한다
- [맥 원본의 사본] 웹앱의 음성 코드(webapp/js/voice/hermes/)는 apps/macos/HejoApp/Sources/HejoApp/Resources/Voice의 사본이고 sync_voice.py --check·test_webapp_voice_sync.py가 어긋남을 잡는다. 관제실 그림은 Resources/Pet, 움직임·낮밤 기록은 Pet/Office/OfficeMotion.swift·OfficeDaylight.swift·HejoCore ServerDisplayClock.swift, 말없는 답 표시는 Terminal/Logic/SilentReply.swift와 대조한다. 현재 로컬의 다른 미병합 브랜치 가운데 이 원본들을 바꾸는 것은 NotificationPolicy.swift(approval-delivery)뿐임을 확인했다. 이후 이 원본을 바꾸는 변경이 들어오면 사본·기록(fixtures, office/, evidence/office-build.json)을 다시 만들어야 한다
- [화면 동등성] 이 웹앱은 맥 라이트 모드의 배치·문구를 그대로 옮긴 것이다(spec REQ-1). 맥 쪽 채팅 화면을 바꾸는 다른 브랜치(예: 채팅 상단 금고 줄을 설정으로 옮기는 변경, 읽음 표시·말풍선 등장 변경)가 들어가면 웹앱의 방패 안내·읽음 표시 등이 맥과 달라질 수 있다. 시험으로는 잡히지 않는다(해당 브랜치들의 내용은 이 조사에서 읽지 않음, 미확인)
- [CHANGELOG.md] 모든 미병합 브랜치가 [Unreleased] 맨 위 같은 자리(@@ -2,6)에 줄을 더한다. 글자 충돌이 나며 모든 줄을 남긴다. 이 브랜치의 8줄은 0.8.13 항목의 '위쪽 막대의 헤드 통화' 설명과 별개인 웹앱 항목이다
- [docs/ARCHITECTURE.md·plugin/README.md] ARCHITECTURE 4절 저장 칸 표와 5절 표에 줄을 더했다. approval-delivery·preview-actions·skill-catalog도 ARCHITECTURE.md를 바꾼다(표 줄은 모두 남김). plugin/README.md는 origin/main이 분기 뒤 한 줄을 바꿨다(23c24826, '시험용 컴퓨터 설정과 다른 인자는' → '어디서 도는지와 다른 인자는'). 이 브랜치도 plugin/README.md를 23줄 바꿨으므로 겹칠 수 있다
- [기준 커밋] 이 브랜치의 merge-base는 162eb785(0.8.13)이고 현재 origin/main은 23c24826으로 커밋 1개 앞서 있다. 그 커밋은 plugin/README.md만 건드린다
- [웹앱 정적 시험의 닫힌 목록] plugin/tests/webapp/testids.json(시험용 이름 전체 목록)과 test_webapp_static.py(index.html 미리 받기 목록 = 첫 화면 모듈 전체, 허용 확장자, 금지어 innerHTML·console.·WebSocket·https:// 등, serviceWorker는 js/push.js에서만)가 닫힌 목록으로 검사한다. 다른 브랜치가 웹앱에 data-testid나 모듈·파일을 더하면 이 목록에도 넣어야 통과한다
- [의존성 핀] plugin/pyproject.toml에 httpx==0.28.1을 더하고 uv.lock을 고쳤다. 다른 브랜치가 의존성을 바꾸면 uv.lock을 다시 맞춰야 한다. scripts/hermes/check-deps.sh의 모듈 목록 줄도 같은 한 줄이라 겹칠 수 있다

## hejo/chat-order-instant (`e0a133d9`)

조사 분류: **기록 없음**

직원이 답하는 중에 끼어든 글이 이제 그 답의 위에 놓여 첫 글, 끼어든 글, 답 순서로 보이고, 앱을 다시 열거나 웹앱에서 봐도 같은 순서다(예전 대화의 순서는 그대로). 맥 앱에서 엔터를 치면 서버 응답을 기다리지 않고 말풍선이 바로 올라오고 입력칸이 비며, 연달아 쳐도 친 순서대로 보낸다. 보내지 못한 글은 말풍선을 빼고 글과 첨부를 입력칸에 되돌린다. 말풍선이 올라오는 도중 다른 글이 붙을 때 위치가 튀던 문제와 입력칸 높이가 바뀌면 맨 아래 글이 가려지던 문제도 고쳤고, 긴 답에 끼어들면 방금 보낸 글이 화면 위쪽에 보인다.

### 분류 근거

브랜치의 작업 문서는 (chat-order-instant 작업 사본)/docs/changes/chat-order-instant/ 아래 handoff.md와 impl-report.md 둘뿐이다. verdict.md와 plan-review.md는 없고, '완료/부분 완료/미완료'라는 최종 판정 문구는 어느 문서에도 없다. 그래서 판정은 '기록 없음'으로 둔다(구현 결과 보고서 자체는 있다).

- 계획 검증: impl-report.md "시작 화면에서 고른 계획 검증은 프로세스가 강제 종료되면서 실행되지 않았고, 사용자가 이어서 진행하라고 지시했다."
- 구현 뒤 검토: impl-report.md "구현을 마친 뒤 두 차례 검토했다. 지적마다 다른 검토자가 반박을 시도했고, 확인된 것은 모두 고쳤다." 검토자가 어떤 모델인지는 문서에 없다(미확인). 커밋 11개의 Co-Authored-By는 모두 Claude Opus 5.6이다.
- 계약 승인: handoff.md 0절 "계약 변경(답의 seq 이동, `moved`, `client_message_id`)을 사용자가 2026-12-24 질문 화면에서 승인했다."
- 시험 결과: impl-report.md에 시험 명령의 통과/실패 수가 적혀 있지 않다. handoff.md 7절은 돌릴 명령의 계획만 적는다.
- 미확인 항목은 impl-report.md '확인하지 않은 것' 절에 있다(openIssues에 옮김).

기준: handoff.md는 base를 origin/main 162eb785(0.8.13)로 적는다. 지금 origin/main은 23c24826으로 한 커밋 앞서 있다(merge-base는 162eb785 그대로).

### 릴리스를 막는 근거

- 없음

### 남은 문제와 미확인

- 시험 결과 미기록: 문서 어디에도 test-app.sh, HejoCore swift test, test-plugin.sh --local, check-examples.py, check-private.sh의 실행 결과(통과/실패 수)가 없다. 실제로 돌렸는지는 문서로 확인할 수 없다(미확인).
- 계획 검증 미실행: impl-report.md "계획 검증은 프로세스가 강제 종료되면서 실행되지 않았고, 사용자가 이어서 진행하라고 지시했다."
- 미확인(impl-report.md): "실제 Hermes 답으로 끼어들기."
- 미확인(impl-report.md): "실제 브라우저(Chromium, WebKit)로 여는 웹앱 시험. 브라우저를 지정하지 않아 건너뛰었다."
- 미확인(impl-report.md): "빌드한 앱을 직접 띄운 확인. 대신 시험 창에 모의 서버를 붙여 전체 화면과 라이트 화면을 약 0.2초 간격으로 촬영했다. 움직임의 부드러움 자체는 재지 못했다." handoff.md 7절은 전체·라이트·금융 화면을 모두 보라고 했는데 보고서에는 금융 화면 확인 언급이 없다.
- 미확인(impl-report.md): "엔터에서 말풍선까지 걸린 시간의 변경 전후 비교." handoff.md 2절도 "구간별 시간은 재지 않았다. 어느 지연이 가장 큰지는 미확정이다."라고 적는다.
- 남은 위험(impl-report.md): "전송 응답과 이벤트보다 페이지 새로 고침이 먼저 그 글을 가져오면 잠깐 두 줄로 보일 수 있다."
- 남은 위험(impl-report.md): "똑같은 글 두 건이 함께 실패하면 입력칸에는 한 번만 남는다."
- 남은 위험(impl-report.md): "옮겨진 답을 앱이 아직 받지 않았으면 답이 끝나거나 최신 페이지를 받아야 보인다."
- 남은 위험(impl-report.md): "옛 서버에 붙이면 끼어든 글이 답 위에 보였다가 아래로 한 번 움직인다." (앱만 먼저 올리고 플러그인이 옛 판인 경우에 해당)
- 남은 위험(impl-report.md): "`hejo/smooth-answer-text` 등 진행 중인 작업과 합칠 때 `BubbleEntranceEffect.swift`, `ChatView.swift`, `TerminalModel.swift`, `store.js`가 충돌할 수 있다."
- 알려진 한계(handoff.md 9절): "답이 끝나는 바로 그 순간에 끼어들면 첫 글, 둘째 글, 첫 답, 둘째 답 순서가 될 수 있다. 거절된 글을 다시 시도한 경우도 같다."
- 알려진 한계(handoff.md 9절): "대기(queue) 글이 먼저 있으면 옮겨진 답은 그 글보다도 아래로 간다." / "답 머리의 시각은 답을 시작한 시각이라 위의 끼어든 글보다 이를 수 있다."
- 알려진 한계(handoff.md 9절, 기존 동작): "도구 없이 끝나는 답에 끼어들면 완료 때 마지막 답의 본문만 남는 기존 동작은 그대로다." / "여러 직원이 동시에 답할 때 안 읽음 하나가 빠질 수 있는 기존 한계가 있다(`ReplyReadTracker`)."
- 범위 밖으로 남긴 것(handoff.md 5절): "새 주제 첫 글은 이번에 즉시 표시하지 않는다."
- main 반영 뒤 재시험 필요(handoff.md 8절): "푸시 전에 main이 바뀌었으면 합치고 전체 시험을 다시 돌린다." origin/main이 merge-base보다 한 커밋(23c24826, 플러그인 시험 실행기 교체) 앞서 있어 이 조건에 해당한다.
- 사용자 결정 대기 항목: 문서에 적힌 것 없음.

### 계약 변경

- 0절(예시 규칙) '이벤트 표에 없는 이벤트 변형 예시(10단계)' 항목 끝에 한 문장 추가: `plugin/event-message-created-steer.json`(`message.created`에 `client_message_id`·`moved`)도 같은 변형.
- 2절 HermesRunner.steer 주석: 'busy_input_mode에 따라 멈추고 새로 시작할 수 있음' → '턴을 끊지 않는다'.
- 5절 Message `seq` 설명에 추가: 진행 중인 답은 글이 끼어들면 더 큰 번호로 옮겨질 수 있다(6절 끼워 넣은 글의 순서).
- 6절 경로 표 `POST /topics/{topic_id}/messages` 설명에 '(끼워 넣어 자리가 옮겨진 답이 있으면 `moved`)' 추가.
- 6절 메시지 `POST /topics/{topic_id}/messages` 응답에 선택 필드 `moved?: [{message_id: str, seq: int}]` 추가. 응답 시점 `deliveries[].state` 설명에 '끼워 넣은 전달은 `running`' 추가.
- 6절 `mode` 의 `steer` 설명을 바꿈: `display.busy_input_mode` 전제의 실측 전 문구를 지우고 'Hermes `session.steer`는 진행 중인 턴을 끊지 않는다(소스)… `display.busy_input_mode`는 이 호출에 쓰이지 않는다'로 교체.
- 6절에 새 항목 **끼워 넣은 글의 순서(`moved`)** 추가(같은 트랜잭션에서 streaming 답을 맨 끝 번호로 옮김, `moved`는 seq 오름차순이고 응답과 사용자 글 `message.created`에 같은 값, 클라이언트는 같은 id의 seq를 지금 값보다 클 때만 반영, 번호는 다시 쓰지 않음, 되돌리지 않음).
- 7절 정렬 키 문단에 메시지 예외 추가(이동 앞뒤 페이지에서 답이 두 번 나오거나 빠질 수 있고 `id`로 합치고 `moved`·`message.completed`·최신 페이지로 맞춘다). 메시지 정렬 표 줄에 '번호는 비어 있을 수 있다' 추가.
- 11절 머리말: 'data의 키는 항상 존재한다'에 '(11.3절에 `?`로 적은 선택 키는 값이 있을 때만 있다)' 추가.
- 11.3절 `message.created`: 사용자 메시지에만 선택 키 `client_message_id? str`, `moved? [{message_id str, seq int}]` 추가. 값이 없으면 키가 없다(null로 보내지 않는다). deliveries 상태 설명에 '끼워 넣은 전달은 `running`' 추가.
- 11.4절 1번(응답과 이벤트가 어느 순서로든 닿을 수 있다), 3번(끼워 넣은 전달은 직원 답 message.created를 새로 내지 않는다), 9번(그 답의 새 자리는 사용자 글의 message.created에 `moved`로 실리고 따로 이벤트를 내지 않는다) 문장 추가.
- 14절 예시 목록: `plugin/event-message-created-steer.json` 줄 추가, `plugin/messages-send-steer.json` 설명에 '그 답은 moved로 글 아래로 옮겨짐' 추가.
- 15절 변경 기록 끝에 '끼워 넣은 글의 순서(2026-12-24 승인)' 줄 추가. 예시 수를 491개(`hermes/` 66, `plugin/` 425, http 408, 이벤트 16)로 적음. '경로·이벤트 종류·오류 코드·DB 열은 그대로다'라고 적음.
- 예시 파일 추가: docs/api-examples/plugin/event-message-created-steer.json (새 파일, 45줄).
- 예시 파일 변경: docs/api-examples/plugin/messages-send-steer.json 응답에 `moved: [{message_id: msg_example_22, seq: 9}]` 추가.
- `event-message-created.json`과 `events.sse`는 바꾸지 않았다(diff에 없음, handoff.md 4.2절과 일치).

### 저장 구조 변경

- 플러그인 DB 표·열 추가 없음, 이관 스크립트 없음(계약 15절 'DB 열은 그대로다', diff에 CREATE/ALTER/migration 없음).
- 기존 열의 값이 바뀌는 방식은 새로 생김: plugin/hejo_app/service.py `_insert_user_message`가 같은 트랜잭션에서 끼워 넣은 전달(`deliveries.steer_of IS NOT NULL`)이 가리키는 `streaming` 답의 `messages.seq`를 `MAX(seq)+1`로 UPDATE한다. 예전 대화의 seq는 손대지 않는다.
- 개발실 작업의 저장된 순번표(seqmap) 키가 읽을 때 옮겨진다: plugin/hejo_app/studio/development/lead.py `lead_items`가 팀장 대화 키를 `m:{대화 순번}`에서 `m:{글 id}`로 바꾸고, jobs.py가 이전 순번표의 `m:{seq}` 키를 처음 읽을 때 새 키로 옮긴다(기존 `p:` 키 옮기기와 같은 자리). 열 구조 변경은 아니고 저장된 JSON 값의 키가 바뀐다.
- UserDefaults 키 추가 없음. 새 상태(`OutgoingMessages`, `sendQueues`, `earlyDeliveries`, `returnedSends`, `startedMessageID`)는 모두 메모리에만 둔다고 주석에 적혀 있다.
- 키체인 항목 변경 없음.
- 설치 스크립트(scripts/hermes) 변경 없음. scripts/ 아래 변경 파일이 없다. VERSION도 바꾸지 않았다.

### 기록된 시험

- 문서에 기록된 시험 실행 결과(통과/실패 수) 없음. impl-report.md는 시험 명령과 결과를 적지 않았다.
- handoff.md 7절에 적힌 것은 돌릴 계획뿐이다: `bash scripts/test-app.sh`, `swift test --package-path apps/macos/HejoCore`, `bash scripts/test-plugin.sh --local`, `python3 -I scripts/check-examples.py`, `bash scripts/check-private.sh`, 공개 푸시 전 `bash scripts/check-private.sh --history`. 결과는 미확인.
- impl-report.md에 적힌 확인: 시험 창에 모의 서버를 붙여 전체 화면과 라이트 화면을 약 0.2초 간격으로 촬영(수치 결과 없음).
- 기존 시험 수정 기록(impl-report.md): `LightComposerTests`는 요청이 도착할 때까지 기다리게, `ArtifactLibraryViewerTests`는 고른 부분을 '보낼 때' 비우는 것으로 기대를 바꿨다.
- 이 조사에서는 시험을 실행하지 않았다(읽기 전용 제한).

### CHANGELOG에 더한 줄

- - 직원이 답하는 중에 끼어든 글이 그 답 아래에 쌓이던 순서를 고쳤다. 이제 첫 글, 끼어든 글, 두 글을 반영한 답 순서로 보이고 앱을 다시 열거나 웹앱에서 봐도 같다. 예전 대화의 순서는 그대로다.
- - 엔터를 치면 서버 응답을 기다리지 않고 바로 말풍선이 올라오고 입력칸이 비워진다. 연달아 쳐도 친 순서대로 보낸다.
- - 보내지 못한 글은 말풍선을 빼고 글과 첨부를 입력칸에 되돌린다. 고치지 않고 다시 보내면 두 번 저장되지 않는다.
- - 새 말풍선이 올라오는 도중 다른 글이 붙으면 위치가 튀던 문제와, 입력칸 높이가 바뀌면 맨 아래 글이 가려지던 문제를 고쳤다.
- - 긴 답이 나오는 중에 끼어들면 방금 보낸 글이 화면 위쪽에 보인다.

### 충돌 파일 의도

#### `apps/macos/HejoApp/Sources/HejoApp/Terminal/Model/TerminalModel.swift`

가장 크게 바뀐 파일(+296줄 규모). 의도는 '보내는 중인 내 글'을 서버 목록과 따로 들고 엔터 즉시 표시하는 것.
- 저장 속성: `outgoing`(OutgoingMessages), 계산 속성 `chatRows`, `sendQueues`·`earlyDeliveries`·`returnedSends`, `startedMessageID` 추가. `isSending`이 저장 속성에서 계산 속성(`isSendingCard || outgoing.isSending(topicID: nil)`)으로 바뀌고 `isSendingCard`가 새로 생김. 다른 브랜치가 `isSending = true/false`로 대입하는 코드를 더했다면 컴파일되지 않으니 `isSendingCard`나 outgoing 경로로 옮겨야 한다.
- `submit(...)`: `artifactContext` 인자를 빼고 새 `post(...)`로 나눔. `post`에서 `insertAtEnd(result.message)` → `outgoing.accept` + `messagesLoader?.place(result.message, moved: result.moved ?? [])`. 다른 브랜치가 submit 안에 넣은 줄(예: 읽음 장부, 금융 맥락)은 post 쪽 같은 자리로 옮겨 둘 다 남겨야 한다. `readReceipts.record(...)` 줄은 이 브랜치도 그대로 유지한다.
- `sendDraft(mode:)`: 뒷부분을 통째로 다시 씀. 첫 await 전에 말풍선 추가·읽음 장부 기록(전달 없음)·`didSend`로 입력칸 비우기를 하고, 주제별 대기열에 넣은 뒤 `sendQueued`→`deliver`가 한 건씩 보낸다. 질문 카드 판정과 `mode` 결정이 sendDraft에서 `deliver`로 옮겨졌다. 다른 브랜치가 sendDraft의 옛 뒷부분(submit 호출 전후)에 넣은 로직은 `deliver` 또는 대기열 넣기 전으로 옮겨 합쳐야 하고, 순서(읽음 장부 기록이 outgoing.add보다 먼저)를 지켜야 한다.
- 새 함수·타입: `ReturnedSend`, `QueuedSend`, `sendQueued`, `deliver`, `streamingReplies(of:)`, `openQuestions`, `giveBack`, `receivedOwnMessage`, `pruneOutgoing`, `dropSends`, `sentHistory`, `updateEarly`.
- `SubmissionTracker.fingerprint` 호출 두 곳에서 `mode:` 인자를 뺐다(재시도 키가 진행 상태에 흔들리지 않게). 다른 브랜치가 `mode:`를 넘기는 호출을 더했으면 컴파일 오류.
- 그 밖의 한두 줄 변경: 연결 초기화에 `dropSends()`, 주제 초기화에 `isSendingCard = false`·`startedMessageID = nil`, 메시지 상태 스트림에 `pruneOutgoing()`, 새 주제 시작의 `insertAtEnd`→`place(..., moved: [])`와 `startedMessageID` 기록, `canSendDraft`의 `!isSending`→`!isSendingCard`(연달아 엔터 허용), `canPressCardButton`, `updateDelivery`/`advanceDelivery` 앞의 `updateEarly`, `copyMessage`·`recentRecallTurns`·history가 `chatRows` 기준, 이벤트 처리의 `receivedOwnMessage(data)` 호출(readReceipts.record 다음, loader.apply 앞), 주제 삭제의 `dropSends(topicID:)`.
합칠 때: 양쪽을 모두 남긴다. 이 브랜치의 호출 순서(이벤트 처리에서 readReceipts.record → receivedOwnMessage → messagesLoader.apply)를 유지한다.

#### `apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatView.swift`

`MessageList`가 서버 목록(`state.items`) 대신 `model.chatRows`(ChatRow)를 그리도록 바꿈.
- `body`: `let rows = model.chatRows` 추가, `BubbleEntrance.snapshot(of: state)` → `snapshot(rows:generation:hasMoreBelow:)`, `ForEach(SilentReply.visibleMessages(state.items))` → `ForEach(rows.filter { !SilentReply.isSilent($0.message) })`, 행의 `.id(message.id)` → `.id(row.id)`, `MessageRow`에 `rowID:`·`isLocal:` 전달, 로컬 행은 `messageRowAppeared`를 보내지 않음. `activeButtons`(고객 카드)는 계속 `state.items` 기준.
- 스크롤: 새 `@Local ownTarget`, `rows.last?.id` onChange, 새 `OwnMessageScroll.newestOwnRowID(rows)` onChange(끼어든 내 글을 위쪽에 맞춤), `destination(_:rows:pending:focus:)` 인자 추가와 `MessageScrollPolicy.canStart` 검사, `settle` 끝의 ownTarget 처리, `scrollChanged`/`evaluate`의 보이는 높이 변화 따라가기, `ChatScrollReading.Sample`에 `height` 필드 추가(Sample을 만드는 다른 코드는 height를 넘겨야 함), `ChatScrollReading`에 `height`·`heightChanged`.
- `proxy.scrollTo(...)`의 대상이 모두 새 도우미 `rowID(of:)`를 거친다(보내는 중에 붙은 줄은 서버 글이 된 뒤에도 화면용 id를 씀). 다른 브랜치가 더한 scrollTo도 `rowID(of:)`로 감싸야 그 줄을 찾는다.
- `growthSignature(_ last: Message?)`, `bottomState(_:isEmpty:)` 시그니처 변경.
- `LatestMessageButton`에 `isMoving` 추가(맞추는 동안 단추 숨김).
- `MessageRow`: `rowID`·`isLocal` 속성 추가, `pushedByNewBubble`/`bubbleEntrance`의 id가 `rowID ?? message.id`, 로컬 글의 `ReadReceiptLine`은 `opacity(0)`로 자리만 지킴.
합칠 때: 양쪽 모두 남긴다. 다른 브랜치(읽음 표시, 답 글자 부드럽게, 헤드 대기 등)가 행 수식어나 onChange를 더했다면 `message.id`를 키로 쓰는 곳이 `row.id`/`rowID`와 어긋나지 않는지 봐야 한다. onChange들의 조건(`ownTarget == nil` 등)은 순서보다 조건 보존이 중요하다.

#### `apps/macos/HejoCore/Tests/HejoCoreTests/ContractExampleTests.swift`

- `eventVariantExampleFiles` 목록에 `("message.created", "event-message-created-steer.json")` 한 줄 추가(card 줄 다음).
- 개수 기대값: `pluginFolderIsFullyCovered`의 `onDisk.count == 424`→`425`, `event-` 접두 파일 `15`→`16`, 시험 이름의 '이벤트 15'→'16'. `eventExamplesDecodeAndReencode`의 `eventVariantExampleFiles.count == 5`→`6`, `checked == 15`→`16`, 시험 이름 '15개(표 10 + 변형 5)'→'16개(표 10 + 변형 6)'. `pluginCases.count == 400`, `vaultCases.count == 8`은 그대로.
- 새 시험 `steerMovesDecode` 추가(eventExamplesDecodeAndReencode 바로 다음).
합칠 때: 목록 줄은 양쪽 모두 남기고, 숫자는 어느 한쪽 값을 고르지 말고 합친 뒤 실제 예시 파일 수로 다시 계산해야 한다(다른 브랜치가 예시를 더했으면 425/16/6/16에 그만큼 더한다). 새 시험 함수는 그대로 남긴다.

#### `plugin/tests/test_contract_examples.py`

- 상수 `EXPECTED_EVENT_EXAMPLES = 15`→`16`과 주석('변형 6개… 끼워 넣은 글 포함').
- 새 시험 `test_steered_created_event_matches_example` 추가(`test_search_message_matches_completed_event` 다음, `test_dev_topic_example_replays_with_its_dev_link` 앞).
합칠 때: 새 시험은 양쪽 모두 남긴다. `EXPECTED_EVENT_EXAMPLES`는 합친 뒤 실제 이벤트 예시 수로 다시 맞춘다(다른 브랜치가 이벤트 예시를 더했으면 16에 더한다). 주석의 변형 목록도 함께 고친다.

#### `docs/api-contract.md`

바꾼 곳은 contractChanges 참조. 충돌 관점에서 중요한 줄:
- 0절 '이벤트 표에 없는 이벤트 변형 예시(10단계)' 한 줄(긴 한 줄 끝에 문장 추가).
- 5절 **Message** 필드 줄(매우 긴 한 줄. `seq` 괄호 안에만 문구 추가). 다른 브랜치가 Message에 필드를 더했으면 같은 줄이라 반드시 충돌하며, 양쪽 문구를 한 줄에 모두 넣어야 한다.
- 6절 경로 표의 `POST /topics/{topic_id}/messages` 줄과 6절 메시지 `POST` 설명 줄(둘 다 긴 한 줄. 응답에 `moved?` 추가). 다른 브랜치가 요청 필드를 더했으면 같은 줄에서 합쳐야 한다.
- 6절 `steer` 설명 교체와 새 항목 **끼워 넣은 글의 순서(`moved`)**.
- 7절 정렬 키 문단과 메시지 정렬 표 줄.
- 11절 머리말, 11.3 `message.created`, 11.4의 1·3·9번.
- 14절 예시 목록 두 줄(알파벳 순서 자리: `event-message-created-card.json` 다음, `event-message-created.json` 앞).
- 15절 변경 기록 맨 끝에 한 줄 추가. 이 줄의 예시 수 '491개(hermes 66, plugin 425, http 408, 이벤트 16)'는 직전 줄(490개) 기준이다. 다른 브랜치도 15절 끝에 줄을 더하고 누적 수를 적으므로, 양쪽 줄을 모두 남기되 날짜·병합 순서대로 놓고 누적 수를 다시 계산해 고쳐 써야 한다.
절 번호를 새로 만들지는 않았다(6절 안의 굵은 제목 항목 추가).

#### `plugin/dashboard/webapp/js/store.js`

웹앱이 옮겨진 seq를 반영해 같은 순서로 그리게 함.
- `applyEvent`의 `message.created` 분기: `isKnown(...) ? state : markDelivered(...)` → 새 `settleSend(state, data)`.
- `applyMessageEvent`: `message.created`에서 `applyMoved(addCreated(chat, data.message), data.moved)`.
- 새 함수 `withSeq`(seq는 커질 때만), `applyMoved`, `settleSend`, `joinPage`.
- `putMessage` 다시 씀: 이미 가진 글의 작은 seq는 자리를 되돌리지 않고, 끝에서 번호를 건너뛴 글에 `afterGap` 표시를 단다.
- `addCreated`: 이미 가진 글이라도 seq가 크면 옮긴다.
- `markDelivered`: 대기 글에 `messageId`를 남겨 한 글이 대기 둘을 바꾸지 않게 함.
- `hasGap(items, page)` 판정 방식을 바꿈(가진 글끼리의 번호 차이가 아니라 `afterGap` 없는 마지막 글에 페이지가 닿는지).
- `mergeMessagePage`: 페이지 안 중복 id를 Map으로 한 번만 두고, seq는 큰 값 유지, 끝에 `joinPage`.
합칠 때: 양쪽 모두 남기되, 다른 브랜치(handoff.md가 든 `hejo/webapp-light`)가 `putMessage`·`addCreated`·`markDelivered`·`hasGap`·`mergeMessagePage`를 고쳤다면 이 브랜치의 불변식(같은 id의 seq는 줄지 않는다, `afterGap` 표시 유지, client_message_id가 있으면 그 대기만 짝짓기)이 깨지지 않게 손으로 합쳐야 한다. 메시지 항목에 붙는 내부 표시 `afterGap`과 Send의 `messageId`(contract.js 타입 주석에도 추가)가 새로 생겼다.

#### `plugin/tests/webapp/session.test.mjs`

- 맨 위 import에 `createOutbox`(outbox.js) 한 줄 추가.
- '끊긴 동안의 빈틈은 이전 페이지로 메우고…' 시험 다음, 'onReset은 한 번의 읽기로 교체하고…' 시험 앞에 도우미 `steered`, `idsOf`와 시험 3개 추가: '이동으로 빈 번호 때문에 이전 글을 버리거나 다시 읽기를 되풀이하지 않는다', '페이지를 읽는 중에 끼워 넣어도 늦은 응답이 순서를 되돌리지 않는다', '보낸 글의 응답과 이벤트는 어느 쪽이 먼저 와도 대화와 대기 글이 같다'.
합칠 때: 순수 추가라 양쪽 모두 남긴다. 순서는 중요하지 않다. 다른 브랜치가 같은 이름의 최상위 도우미(`steered`, `idsOf`)나 같은 import를 더했으면 중복 선언만 정리한다. 기존 도우미 `setup`, `page`, `range`, `message`, `delta`, `deferred`, `settle`, `seqs`에 기대므로 그 시그니처가 바뀌었는지 확인한다.

#### `plugin/tests/webapp/store.test.mjs`

- 맨 위 store.js import에 `hasGap` 추가(같은 한 줄이라 다른 브랜치가 이 import를 고쳤으면 이름을 모두 넣어 합친다).
- '페이지에서는 보내기 전에 쓴 같은 글을 전달로 보지 않…' 시험 다음에 도우미 `move`, `steered`, `ids`, `asks`, `answering`과 시험 10개 추가(끼워 넣기 순서, 여러 답 이동, 늦은 작은 seq, 늦은 이벤트, 가지지 않은 답의 이동, 빈 번호, 진짜 놓친 글, 늦게 온 옛 페이지, client_message_id 짝짓기, 페이지와 이벤트 순서).
합칠 때: 순수 추가라 양쪽 모두 남긴다. 최상위 도우미 이름 중복만 정리한다. 기존 시험의 기대값은 diff에서 바뀌지 않았다.

#### `apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/BubbleEntranceEffect.swift`

밀어 올리는 도중 다른 행이 붙어도 위치가 튀지 않게 함(AC-09).
- `BubbleEntranceTracker.observe`: 밀지 않는 도착(끼어든 글·고객 카드)이면 `pushDeadline = nil`로 앞서 기다리던 밀기를 취소하는 한 줄 추가.
- `ListPush`: `Step.distance`의 뜻이 '이번에 민 거리'에서 '지금까지 민 거리의 합'으로 바뀜. `start(_:)`가 거리를 누적하고 진행 중인 밀기 목록(`pushes`)을 들며, 새 `remaining` 계산 속성 추가.
- `PushShift`: 필드가 `count/target/distance`(Double)에서 `drawn/total`(CGFloat)로 바뀌고 계산은 `BubbleEntrance.pushShift(total:drawn:)`로 옮김.
- `ListPushEffect`: 새 `@Local late`(미는 도중 만들어진 행이 이어받는 거리)와 `init`, body에서 `PushShift(drawn: total - late, total: total)`, `.onAppear`에서 late를 0으로.
합칠 때: `hejo/smooth-answer-text`도 이 파일을 고친다고 handoff.md 8절이 적는다. `PushShift`와 `ListPush.Step`의 뜻이 바뀌었으므로 어느 한쪽을 통째로 고르면 안 되고, 다른 브랜치가 옛 `count/target/distance` 모양에 기대어 더한 코드는 `drawn/total`(누적 거리) 모양으로 옮겨야 한다. 짝인 `BubbleEntrance.swift`(Logic)의 `pushShift`·`remainingPush`·`Push`·`Row.isStreaming`·`snapshot(rows:generation:hasMoreBelow:)`와 함께 들어가야 컴파일된다. handoff.md 6절의 완료 조건 '`Step(count: 1, distance: 56)` 유지'(첫 밀기 한 번의 값)는 지켜야 할 기대값이다.

### 뜻이 부딪힐 수 있는 곳

- 계약 예시 수·이벤트 예시 수가 여러 곳에 숫자로 박혀 있다: 계약 15절 변경 기록(491/66/425/408/16), ContractExampleTests.swift(425, 16, 변형 6, checked 16), test_contract_examples.py(EXPECTED_EVENT_EXAMPLES = 16). 다른 브랜치가 예시 파일을 더하면 글자 충돌이 없어도 합친 뒤 숫자를 다시 세어 고쳐야 시험이 통과한다.
- `Message.seq`의 뜻이 바뀐다: 같은 id의 seq가 커질 수 있고 번호가 빌 수 있다. seq를 변하지 않는 키나 '빠진 글 판정'으로 쓰는 다른 브랜치 코드는 뜻이 부딪힌다. 이 브랜치가 그런 곳 하나(개발실 팀장 타임라인의 `m:{seq}` 키)를 글 id로 바꿨다. 헤드 기억·읽던 위치·안 읽음 추적 등 다른 곳의 seq 사용은 이 조사에서 확인하지 않았다(미확인).
- `PageLoader`(HejoCore): 메시지 목록의 전송 응답·이벤트 반영이 `insertAtEnd`에서 `place(_:moved:)`로 바뀌고 seq 자리에 넣는다. `EventReducers.apply`의 `message.created`·`message.completed` 분기도 `place`를 쓴다. 다른 브랜치가 메시지에 `insertAtEnd`를 새로 부르면 순서가 어긋난다. 다른 목록의 `insertAtEnd`는 유지한다(handoff.md 5절).
- 공유 타입의 모양 변경(다른 브랜치의 호출부가 깨질 수 있음): `SubmissionTracker.fingerprint`에서 `mode:` 인자 제거, `ArtifactLibrary.sent(topicID:)` → `sent()`와 새 `takeQuote()`/`returnQuote(_:of:)`, `BubbleEntrance.snapshot(of:)` → `snapshot(rows:generation:hasMoreBelow:)`와 `Row.isStreaming`, `ChatScrollReading.Sample`에 `height`, `TerminalModel.isSending`이 읽기 전용 계산 속성, `MessageCreatedData`·`SendResult`에 선택 필드(`clientMessageID`, `moved`) 추가, `Engine.schedule_after_send`에 선택 인자 `client_message_id`, `_after_send`에 `extra` 인자.
- 펫: `PetSnapshot`에 `lastUserMessageID`·`lastUserMessageSeq`·`startedMessageID`·`messagesLoaded`가 생기고 손 흔들기 판정(`PetSignals`)이 '마지막 메시지가 내 글인가'에서 '이미 본 seq보다 큰 내 글인가'로 바뀌었다. 펫 신호를 고친 다른 브랜치와 뜻이 겹칠 수 있다.
- 채팅 화면의 행 식별자: 목록 행의 SwiftUI id가 `message.id`가 아니라 `ChatRow.id`(보내는 중이던 글은 client_message_id로 고정)다. 읽음 표시·등장 움직임·스크롤 대상처럼 행 id를 쓰는 다른 브랜치 변경(현재 작업 폴더의 `hejo/chat-declutter-motion`의 '새 말풍선이 올라오며 나타나고 읽음 표시' 계열, `hejo/smooth-answer-text`)과 같은 화면·같은 상태를 다룬다. handoff.md 0절은 그 작업 폴더(`4af1669c`)가 main보다 96커밋 뒤라 쓰지 않는다고 적는다.
- handoff.md 8절이 직접 든 겹치는 작업: `hejo/smooth-answer-text`(ChatView.swift, BubbleEntrance.swift, BubbleEntranceEffect.swift), `hejo/approval-delivery`(ChatView.swift, TerminalModel.swift, Resources.swift, engine.py, service.py, 계약), `hejo/head-wait-flight`(ChatView.swift, TerminalModel.swift, Resources.swift, 계약), `hejo/webapp-light`(store.js, 계약). 이 브랜치들의 실제 변경은 이 조사에서 읽지 않았다(미확인).
- 서버 전송 경로: `service.py`의 `_insert_user_message`(seq 이동 추가)와 `_message_response`(`moved` 추가), `engine.py`의 `schedule_after_send`/`_after_send`를 고쳤다. `moved`는 예약 시점(저장과 같은 차례)에 읽어 이벤트와 응답이 같은 값을 갖게 한다는 주석이 있다. `approval-delivery`처럼 같은 함수를 고치는 브랜치와 합칠 때 이 읽는 시점을 뒤로 미루면 안 된다.
- 앱과 플러그인의 배포 순서: 새 필드는 모두 선택 키라 옛 서버에서도 동작하도록 만들었다(AC-13). 다만 impl-report.md는 옛 서버에 붙이면 끼어든 글이 답 위에 보였다가 아래로 한 번 움직인다고 적는다. 앱과 플러그인을 같은 릴리스로 함께 올리는 편이 이 현상을 피한다.
- CHANGELOG.md `[Unreleased]` 맨 위에 5줄을 더했다. 다른 브랜치도 같은 자리에 줄을 더하므로 글자 충돌이 나며, 양쪽 줄을 모두 남기면 된다(순서는 뜻에 영향 없음).
- origin/main이 merge-base(162eb785)보다 한 커밋(23c24826) 앞서 있고 그 커밋은 AGENTS.md, plugin/README.md, scripts/test-plugin.sh, scripts/plugin-tests/ 만 바꾼다. 이 브랜치가 고친 파일과 겹치지 않는다. handoff.md가 쓰라고 한 `scripts/test-plugin.sh --local`은 origin/main의 새 스크립트에도 있다(확인).
- 주 작업 폴더((주 작업 폴더)/)에 추적되지 않는 docs/changes/chat-order-instant/handoff.md(13867바이트)가 있고, 브랜치에 커밋된 같은 경로의 파일(13707바이트)과 크기가 다르다. 그 폴더에서 이 브랜치를 병합하거나 체크아웃하면 git이 추적되지 않는 파일을 덮어쓸 수 없다며 멈출 수 있다. 두 파일의 내용 차이는 비교하지 않았다(미확인).
- 조사 과정 참고: 읽기 전용 조사 중 실수로 저장소 밖 임시 파일((임시 파일))을 하나 만들었고 바로 지웠다. 저장소와 worktree의 파일·git 상태는 바꾸지 않았다(worktree의 git status는 깨끗함).

## hejo/approval-delivery (`9cf73fe1`)

조사 분류: **부분 완료**

노션 같은 연결 도구의 승인 카드에 '이 직원은 항상' 버튼이 생겨, 한 번 누르면 그 직원이 그 도구를 쓸 때 다른 대화에서도 다시 묻지 않습니다. 직원 설정의 '작업 승인'에서 허용 목록을 보고 취소할 수 있고, 질문 대기 시간도 거기서 바꿉니다. 헤드가 맡긴 일의 승인과 질문은 헤드 대화 기준으로 모여서, '내 답 필요'·알림·펫 말풍선을 누르면 헤드 대화의 카드로 바로 갑니다. 헤드는 직원이 승인이나 답을 기다리는지, 거절되거나 시간이 지났는지 알고 물으면 알려 주지만 승인은 여전히 사용자만 합니다. 끊긴 사이 온 승인 카드가 빠지던 문제, 처리된 승인의 알림이 남던 문제, 문서 속 결제 문구 때문에 허락 버튼이 사라지던 문제도 고쳤습니다.

### 분류 근거

근거 문서(모두 브랜치 안): (approval-delivery 작업 사본)/docs/changes/d7a1a6d8-2bcb-48c2-ba77-c351c8c9a2de/ 의 verdict.md, impl-report.md, plan-review.md, handoff.md, design.md.

1) 최종 판정 — verdict.md 1절: "판정: 부분 완료 / 미해결 차단 지적은 없다. 1차의 차단 지적 V-1은 수정됐고 재현 시험으로 확인했다. 완료가 아닌 이유는 하나다. 설계가 완료 판정 전에 요구한 실물 확인(증거 수준 4)이 아직 없다. 사용자가 설치 뒤에 한다." impl-report.md 첫 줄도 "판정: 부분 완료. 구현에 참여하지 않은 다른 모델의 최종 검증을 받았고 ... 설치 뒤 실물 확인이 남았다."

2) 검증 주체 — verdict.md 2절: "교차 모델 검증. 검증 모델은 Claude Fable 5.2(claude-fable-5-2)이고, 설계·구현에 참여하지 않은 새 대화다. 재검토도 같은 대화에서 했다." 브랜치 커밋 17개의 Co-Authored-By는 모두 Claude Opus 5.6이라(git log 트레일러로 확인) 구현 모델과 검증 모델이 다르다. 계획 검증은 plan-review.md에 1회차 BLOCKED → 2회차 APPROVED(보류한 지적 없음)로 적혀 있으나 계획 검증자가 어떤 모델인지는 문서에 없다(미확인).

3) 검증 대상과 HEAD의 차이 — verdict.md 2절의 대상 커밋은 8d277d9c, 기준은 162eb785(현재 merge-base와 같음). HEAD 9cf73fe1은 그 뒤 커밋 하나이고 verdict.md·impl-report.md 두 문서만 바꿨다(git show --stat 확인). 즉 제품 코드는 검증된 커밋과 같다.

4) 지적 처분(verdict.md 5절 "차단 0건(미해결), 비차단 1건(기록), 기술 부채 1건"): V-1 차단 → 수정 → 수락. V-2 비차단 → 수정 → 수락. V-3 비차단 → 근거 있는 기각 → 수락("1차의 근거가 틀렸다"). R-1 비차단 → "기록. 고치지 않아도 판정을 막지 않는다"(impl-report: "고치지 않는다"). T-1 기술 부채 → 기록만. impl-report: "검증자가 수정과 기각을 모두 수락했다."

5) 도달 증거 수준 — verdict.md 4절: "도달한 증거 수준은 2(대역 통합)다. 수준 3·4는 없다." 8절: "원인: 환경·외부 요인. 실물 확인은 이 변경이 담긴 버전을 설치한 뒤에만 할 수 있다. 구현 오류로 남은 것은 없다. 남은 조건: 7절의 실물 확인 세 가지. 셋 다 확인되면 완료로 판정할 수 있다."

참고: 작업 폴더는 깨끗하고(git status 변경 없음), 브랜치는 origin/main보다 17 앞·1 뒤다. 뒤처진 1커밋(23c24826)은 AGENTS.md·plugin/README.md·scripts/plugin-tests/*·scripts/test-plugin.sh만 바꿔 이 브랜치와 겹치는 파일이 없다.

### 릴리스를 막는 근거

- 없음

### 남은 문제와 미확인

- 실물 확인(증거 수준 4) 미실행 — 사용자가 설치 뒤 확인해야 완료 판정 가능(verdict 7·8절, impl-report '남은 조건'): (1) 실제 노션 요청에 '이 직원은 항상' 버튼이 뜨고 다른 주제에서 묻지 않는지 (2) 설정에서 취소한 뒤 같은 주제에서 다시 묻는지 (3) 헤드가 맡긴 일의 알림을 눌러 헤드 대화의 카드가 보이는지
- R-1 비차단(미수정, 기록만): plugin/hejo_app/service.py:1835-1849. 직원 목록을 읽은 뒤 create_profile 전에 HEJO 밖에서 같은 이름의 프로필이 만들어지면 이미 있는 그 직원의 허용이 지워진다. verdict: '결과는 다시 묻는 쪽이라 권한이 열리지 않고 ... 코드로 읽어 확인했고 시험으로 재현하지는 않았다'
- T-1 기술 부채(범위 밖, 기록만): plugin/tests/test_publish_script.py:89 의 '다른 게시가 끝나기를 기다린다' 확인이 부하에서 한 번 실패. 이번 변경과 무관하고 다시 돌리면 통과
- 호환 검사 bash scripts/hermes/check-compat.sh --hermes-ref v1.0.6: 구현 쪽 기록은 종료 1·실패 2건('직원 기본 모델' HTTP 502, plugins validate 종료 1)이고 '변경 전 코드(162eb785)에서도 항목별 결과가 같다'고 적었으나, 검증자는 '실행하지 않았다. ... 확인하지 못했다'(verdict 7절). 또 이 검사는 '이 직원은 항상'과 헤드 카드 이동을 직접 시험하지 않는다(impl-report)
- 맥 쪽 변이 검사 미실행: '실행이 허락되지 않아 하지 않았다. 맥 시험이 결함을 실제로 잡는지는 시험 코드를 읽어 본 수준이다'(verdict 7절)
- 대역으로만 시험된 것: 실제 시스템 알림 누름, 실제 화면의 카드 스크롤, 1초 기다림(verdict 7절). REQ-02도 '실제 화면 이동과 시스템 알림 누름은 대역'
- 한계(verdict 3절): 버튼은 Hermes의 '신뢰하지 않는 연결 서버' 승인 문구에만 붙는다. 사용자의 노션 삭제가 실제로 이 승인인지(터미널·스크립트 경유가 아닌지)는 확인하지 못했다. 첫째 요청의 해결은 실물 확인에 달려 있다
- 기획설계로 넘긴 기록(verdict 6절): '이 직원은 항상'의 전달이 실패해 되돌아온 카드를 사용자가 거절해도 허용은 남고(계약대로), 카드에 허용이 이미 저장됐다는 표시가 없다. 자동으로 이어진 차례의 원래 대화는 추정이다(24시간 창 절충: 헤드가 맡긴 글이 24시간 안에 있으면 사용자가 직접 시킨 백그라운드 작업의 승인도 헤드 주제로 센다)
- Hermes가 승인 문구에서 인증 정보처럼 생긴 글자를 가리므로 서버·도구 이름이 그런 모양이면 서로 다른 이름이 같은 글자로 보일 수 있다(verdict 7절, 일반 이름에서는 일어나지 않음)
- HEJO 밖에서 직원을 지우고 같은 이름으로 다시 만들면 이전 허용이 이어진다(impl-report 알려진 한계, verdict 7절)
- impl-report 알려진 한계(그 밖): 직원에게 직접 시킨 일이 도는 중 플러그인이 재시작하면 이어진 승인에 예전 위임 글의 원래 대화가 붙을 수 있음 / 이벤트 기준점이 만료된 사이에 풀린 승인의 알림은 남을 수 있음 / 설정을 연 채 '이 직원은 항상'을 누르면 목록은 다시 열 때 갱신 / 기존 승인 시간 제한 입력은 10~86400초라 계약(1~3600초)과 다름(변경 전부터 있던 차이, 미수정) / 웹앱에는 새 버튼이 없음
- test-app.sh 불안정 기록: 1회차 종료 1(2건 실패, 따로 돌리면 통과), 2회차 시간 제한 중단, 3회차 3202개 통과. 검증자는 부하(40~160) 환경 요인으로 판단. 맥 앱·HejoCore 시험 결과는 1차 커밋 167f948a의 것을 재사용했다(재검토 범위에서 해당 파일 미변경)
- 플러그인 시험 건너뜀 94건에는 시험용 브라우저가 없어 돌지 않은 화면 시험이 들어 있다(impl-report)
- 현재 명세 반영 보류: '완료 판정이 아니므로 없다. 실물 확인 뒤 완료가 되면 REQ-01~06과 계약 6절 직원 단위 허용을 현재 명세에 반영한다'(verdict 9절)
- 사용자 결정 대기: 문서상 미확정 없음(handoff 10항 '미확정: 없음', 사용자 결정 D1~D4는 2026-12-24 완료). 남은 사용자 몫은 푸시 승인과 설치 뒤 실물 확인이다

### 계약 변경

- 1.9.1절 헤드 도구 표: index의 topic 행에 선택 필드 waiting?: [{profile, kind, since}] 추가, read(topic_id) 끝에 {type: "waiting", profile, kind, since} 행 추가, connect 결과에 waiting? 추가. 새 항목 '헤드가 아는 대기' 문단 추가(관리 켬인 직원의 미응답 pending만, 내용·대기 id는 싣지 않음, 헤드 도구에 허락·거절·답 동작 없음)
- 2절 HermesAdmin: get_agent_config 주석의 approvals {mode, timeout} → {mode, timeout, question_timeout}. 질문 대기 시간 읽기·쓰기 규칙 추가(옛 키 clarify.timeout 우선, 없으면 agent.clarify_timeout 기본 90, 0 이하는 제한 없음 0, 쓰기는 읽은 키에)
- 3절 id 접두: 직원 단위 허용 agr_ 추가
- 4절 경로 표: 새 행 2개 GET /agents/{profile}/grants, DELETE /agents/{profile}/grants/{grant_id} (경로 표 113행 → 115행). /pending 행에 예시 pending-list-agent-grant.json 추가, /pending/{pending_id}/respond 행이 허락(choice, scope?)로 바뀌고 예시 pending-respond-agent-ok.json·pending-respond-agent-not-offered.json 추가, /agents/{profile}/config PUT 행에 agent-config-put-question-timeout.json 추가
- 5절 AgentConfig: approvals에 question_timeout 추가(초 단위 정수, 0은 제한 없음, 기본 90, 이 키가 없는 옛 서버 응답이면 클라이언트는 설정을 숨김)
- 5절 Pending: 선택 필드 agent_grant?: {server, tool} 추가. origin이 '자동으로 이어진 전달'(6절 후속 답)에서 생긴 대기에도 붙도록 확장(FOLLOW_UP_WATCH_HOURS 창, route가 있는 가장 최근 글). 원래 주제가 '지워졌거나 보관됐으면' origin 없음으로 변경. '답할 주제' 정의 추가(origin.topic_id 또는 topic_id. '내 답 필요'·알림·펫 말풍선이 이것을 연다)
- 6절 pending: '내 답 필요 N'과 이동 순서를 items의 답할 주제 기준으로 변경. POST /pending/{pending_id}/respond 본문에 scope?: "agent" 추가
- 6절 새 항목 '직원 단위 허용'(줄 수 있는 요청 / 주기 / 쓰기 / 목록과 취소 / 지우는 때). 응답에 scope: "agent" 추가, approval.resolved는 그대로. 잘못된 scope는 400 invalid_request(details.field: scope). Hermes에는 once를 보내고 agent_grants에만 기록. 자동 응답을 Hermes에 전하지 못하면 허락으로 남기지 않음(주제 허용도 같음). '지우는 때'는 재검토에서 '같은 이름의 직원이 없음을 확인한 뒤, Hermes 프로필을 만들기 직전'으로 수정(커밋 5b9a2f1e)
- 6절 직원 설정 PUT: approvals에 question_timeout? 추가, 값 검사 details.field에 approvals.question_timeout 추가(1~3600, 0은 쓰기로 받지 않음)
- 6절 위임과 자동 보고 '허락·질문': 자동으로 이어진 전달의 대기도 origin을 갖고, 보고 글에 거절·답하지 않은 채 닫힌(resolved_by: timeout) 수를 적은 줄이 더해짐(명령·질문 내용은 적지 않음)
- 8절 '내 답 필요 N' 정의: /pending items의 답할 주제와 card_topics 주제를 합친 서로 다른 주제 수로 변경. 헤드가 넘긴 일의 대기는 헤드의 원래 주제 하나로 센다
- 9.4절 문서 작업 안내: '임의 구조 변경' → '요청에 없는 구조 변경', 사용자가 대상과 삭제를 분명히 지시했으면 말로 다시 묻지 않고 진행(승인 카드가 확인), 대상이 불명확한 삭제는 계속 질문
- 10절 저장: 표 agent_grants 문단 추가(CREATE TABLE IF NOT EXISTS, 스키마 번호 그대로, id 접두 agr_)
- 오류 표 invalid_value 행에 approvals.question_timeout 추가
- 예시 목록 표에 8행 추가, 변경 이력에 '직원 단위 허용과 헤드의 승인 전달(2026-12-24 승인)' 항목 추가: 예시 파일 합계 498개(hermes/ 66, plugin/ 432, 그중 plugin http 416·이벤트 15). '모두 더하기이고 이벤트 종류와 오류 코드는 그대로다. 웹앱은 새 필드를 아직 쓰지 않는다'
- docs/api-examples/plugin 새 파일 8개: agent-config-put-question-timeout.json, agent-grants-list-ok.json, agent-grants-list-not-found.json, agent-grants-delete-ok.json, agent-grants-delete-not-found.json, pending-list-agent-grant.json, pending-respond-agent-ok.json, pending-respond-agent-not-offered.json
- docs/api-examples/plugin 기존 파일 6개 수정(응답 approvals에 question_timeout 추가): agent-config-get-ok.json, agent-config-put-ok.json, agent-config-put-format-guide-null.json, agent-config-put-format-guide-off.json, agent-config-put-reasoning-none.json, agent-config-put-reasoning-null.json
- scripts/check-examples.py: AgentConfig.approvals 키 집합을 정확히 {mode, timeout, question_timeout}으로 검사하도록 변경(question_timeout은 0 이상 정수)

### 저장 구조 변경

- 플러그인 DB 새 표 agent_grants(id TEXT PRIMARY KEY, profile, server, tool, created_at, UNIQUE(profile, server, tool)) — plugin/hejo_app/store.py에서 CREATE TABLE IF NOT EXISTS로 더함. SCHEMA_VERSION은 4 그대로이고 이관(마이그레이션) 코드는 없다. 이 표에 닿는 모듈은 plugin/hejo_app/agent_grants.py뿐
- id 접두 추가: plugin/hejo_app/ids.py PREFIXES에 "agent_grant": "agr_"
- 기존 표의 열 변경 없음. head/memory_store.py는 pending·deliveries를 읽는 쿼리만 늘렸다(reply_of에 denied·timed_out 집계, 새 waits). pending 행의 resolution JSON에 scope: "agent"가 선택적으로 더해진다(service.respond_pending)
- engine._on_approval: 자동 허용의 once 전달이 실패하면 방금 넣은 pending 행을 state='pending'으로 되돌린다(행 상태 전이 추가, 주제 허용에도 적용)
- service.hire: 같은 이름의 직원이 없음을 확인한 뒤 create_profile 직전에 agent_grants.forget(name)으로 그 이름의 허용을 모두 지운다
- Hermes 프로필 설정 쓰기 추가: 질문 대기 시간을 clarify.timeout(있을 때) 또는 agent.clarify_timeout에 기존 admin.update_config 경로로 적는다. 플러그인 DB가 아니라 Hermes 소유 설정이며, design 4절: '앱을 되돌려도 남는다'
- UserDefaults 키: 새 키 없음(apps/macos diff에서 UserDefaults·forKey 검색 결과 시험용 TestDefaults와 Codable 키뿐). 질문 대기 시간 입력은 화면 로컬 상태(@SettingsLocal)
- 키체인 항목: 변경 없음
- 설치 스크립트(scripts/hermes): 변경 없음. scripts 아래 변경은 scripts/check-examples.py 하나. plugin/hejo_app/hermes_surface.json도 변경 없음
- 되돌리기(design 4절): '표는 더하기만 하고 스키마 번호는 4다. 0.8.13으로 되돌리면 표가 무시되고 다시 묻는다. 열린 권한이 남지 않는다.' 되돌릴 조건: 허용하지 않은 도구가 자동 허용됨, 결제 요청에 허락 버튼이 생김, 대기 목록이 읽히지 않음
- docs/ARCHITECTURE.md 소유 칸 표에 '직원 단위 허용 (개인)' 행, 모듈 표에 approval_text.py·agent_grants.py 행 추가

### 기록된 시험

- [검증자, 커밋 8d277d9c] bash scripts/test-plugin.sh — 종료 0, 통과 7168, 실패 0, 건너뜀 94 (서버에서 실행)
- [검증자, 8d277d9c] 재현 시험 test_verify_d7a1.py 4건 — 종료 0, 4건 통과(1차에서 실패하던 V-1 재현 시험 통과). 이 파일은 검증 전용 사본의 것으로 브랜치에는 없다
- [검증자, 8d277d9c] 관련 시험 6개 파일(test_agent_grants, test_approval_text, test_vault_payment, test_follow_up, test_contract_examples, test_stage7_settings) — 종료 0, 351개 통과
- [검증자, 8d277d9c] python3 -I scripts/check-examples.py — 종료 0, 498개
- [검증자, 8d277d9c] bash scripts/check-private.sh — 종료 0, 통과
- [구현 쪽, 8d277d9c] 플러그인 전체 시험 첫 실행 — 통과 7167, 실패 1(tests/test_publish_script.py::test_publish_script_self_test_passes, T-1). 따로 3회 돌려 모두 통과(30개), 다시 돌려 통과 7168·실패 0
- [검증자 재검토 변이 검사] 고용의 허용 지우기 제거 → test_agent_grants.py 3건 실패(잡음) / offer의 결제 검사 제거 → 1건 실패(잡음) / 프레임 변환이 선택지를 읽지 못하게 함 → 11건 실패(잡음). 1차 플러그인 변이 22건 중 21건을 잡았고 남은 1건은 재검토에서 잡힘
- [검증자, 1차 커밋 167f948a 결과 재사용] swift test --package-path apps/macos/HejoCore — 종료 0, 478개 통과
- [검증자, 167f948a 재사용] bash scripts/test-app.sh — 3회차에 종료 0, 3202개 모두 통과(1회차 종료 1·2건 실패, 2회차 시간 제한 중단. 부하 환경 요인으로 판단)
- [검증자, 167f948a 재사용] bash scripts/check-private.sh --self-test, --history — 종료 0, 0 (첫 실행에서 통과, 기록은 지워짐)
- [구현 쪽, 커밋 73217cba] bash scripts/test-plugin.sh — 종료 0, 통과 7166, 실패 0, 건너뜀 94 (시험용 컴퓨터 한 번, 서버에서 커밋 33e7cb01로 다시 한 번, 결과 같음)
- [구현 쪽, 73217cba] swift test --package-path apps/macos/HejoCore 종료 0·478 통과 / bash scripts/test-app.sh 종료 0·3202 통과 / check-examples.py 종료 0·498개 / check-private.sh·--self-test·--history 모두 종료 0
- [구현 쪽, 커밋 33e7cb01] bash scripts/hermes/check-compat.sh --hermes-ref v1.0.6 — 종료 1, 실패 2('직원 기본 모델' HTTP 502, plugins validate 종료 1). --agent-tools도 종료 1, 같은 실패 2. 구현 쪽은 변경 전 코드에서도 같다고 기록했으나 검증자는 실행·확인하지 않음
- 미실행: 실물 확인 3건(수준 4), 맥 쪽 변이 검사, 검증자의 호환 검사. 이번 조사에서는 어떤 시험도 실행하지 않았다(읽기 전용)

### CHANGELOG에 더한 줄

- - 노션 같은 연결 도구의 승인 카드에 '이 직원은 항상'을 추가했다. 누르면 그 직원이 그 도구를 쓸 때 다른 대화에서도 다시 묻지 않는다. 직원 설정의 '작업 승인'에서 언제든 취소할 수 있다. 터미널 명령과 스크립트 실행, 결제, 고객 대화의 요청은 지금처럼 계속 묻는다.
- - 헤드가 맡긴 일의 승인과 질문이 헤드 대화 기준으로 모인다. '내 답 필요', 알림, 펫 말풍선을 누르면 헤드 대화의 카드로 바로 간다. 백그라운드 작업에서 이어진 승인도 헤드 대화에 보인다.
- - 헤드가 직원이 승인이나 답을 기다리는 중인지, 거절되었거나 시간이 지났는지 알고 물으면 알려 준다. 승인은 지금처럼 사용자만 한다.
- - 연결이 잠시 끊긴 사이 온 승인 카드가 빠지던 문제와, 이미 처리된 승인의 알림이 뜨거나 남던 문제를 고쳤다.
- - 문서 내용에 결제 문구가 있으면 결제 요청으로 오인해 허락 버튼이 사라지던 문제를 고쳤다.
- - 분명히 지시한 삭제는 직원이 말로 다시 묻지 않는다. 승인 카드는 그대로 뜬다.
- - 직원이 질문의 답을 기다리는 시간을 직원 설정에서 바꿀 수 있다.

### 충돌 파일 의도

#### `apps/macos/HejoCore/Tests/HejoCoreTests/ContractExampleTests.swift`

baseCases 사전에 예시 8개 항목을 더했다: agent-config-put-question-timeout.json, agent-grants-list-ok/-list-not-found/-delete-ok/-delete-not-found.json (agent-config-put-invalid 바로 앞), pending-list-agent-grant.json, pending-respond-agent-ok.json, pending-respond-agent-not-offered.json (pending-respond-always-not-offered 바로 앞). 그리고 개수 단언을 올렸다: pluginHTTPExamples 제목·checked 400 → 408, pluginFolderIsFullyCovered 제목 'HTTP 408 → 416', onDisk.count 424 → 432, pluginCases.count 400 → 408, 경로 표 행 수 113 → 115. 병합 때: 사전 항목은 양쪽을 모두 남긴다(키가 겹치지 않으면 순서는 무관). 개수는 어느 한쪽 값을 고르지 말고 기준값에 양쪽 증가분을 더해 다시 계산한다(이 브랜치 몫: plugin HTTP 예시 +8, 폴더 파일 +8, 경로 표 +2). 시험 제목 문자열 속 숫자도 함께 맞춘다. vaultCases 8, 이벤트 15, hermes 30은 이 브랜치가 건드리지 않았다.

#### `docs/api-contract.md`

바꾼 절: 1.9.1 헤드 도구 표(index·read·connect의 waiting)와 '헤드가 아는 대기' 문단, 2절 get_agent_config 주석과 질문 대기 시간 규칙, 3절 id 접두(agr_), 4절 경로 표(grants 2행 추가, /pending·/pending/.../respond·/agents/{profile}/config 행의 예시 목록과 scope?), 5절 AgentConfig.approvals.question_timeout·Pending.agent_grant·origin 확장·답할 주제, 6절 '내 답 필요 N'·respond의 scope·새 항목 '직원 단위 허용'·직원 설정 PUT 검사, 6절 위임 보고의 거절·닫힘 줄, 8절 '내 답 필요 N' 정의, 9.4절 삭제 확인 문구, 10절 agent_grants 표, 오류 표 invalid_value, 예시 목록 표 8행, 변경 이력 1항. 병합 때: 모두 더하기이므로 양쪽 문장을 모두 남긴다. 특히 (a) 같은 표 행 안의 예시 파일 목록·필드 목록은 한 줄이 통째로 충돌하므로 양쪽이 더한 항목을 한 줄에 합친다(/pending, /pending/{id}/respond, /agents/{profile}/config, id 접두 줄, invalid_value 줄, 헤드 도구 표의 index·read·connect 줄). (b) 예시 목록 표는 파일 이름 알파벳 순서 자리에 넣었으므로 순서를 지킨다. (c) 변경 이력 항목에 적힌 숫자 '경로 표 113행 → 115행', '예시 파일 모두 498개(hermes/ 66, plugin/ 432, http 416·이벤트 15)'는 다른 브랜치와 합치면 틀려지므로 병합 결과에 맞게 다시 적는다. (d) '지우는 때' 문장은 재검토에서 고친 최종 문구('같은 이름의 직원이 없음을 확인한 뒤, Hermes 프로필을 만들기 직전')를 써야 한다. V-1 수정과 계약이 짝이다. handoff 10항: 'hejo/webapp-light가 docs/api-contract.md를 함께 고치고 있어 나중에 합치는 쪽이 충돌을 풀어야 한다.'

#### `plugin/tests/test_contract_examples.py`

EXPECTED_HTTP_EXAMPLES 408 → 416. test_registered_routes_equal_contract_route_table의 len(table) 113 → 115(주석에 '직원 단위 허용 2행' 추가). _prepare에 elif 가지 2개 추가: pending-list-agent-grant.json·pending-respond-agent-ok.json은 pnd_example_1의 payload를 신뢰하지 않는 연결 서버 요청(offers에 once·session·always·deny)으로 바꾸고, agent-grants-list-ok.json·agent-grants-delete-ok.json은 agent_grants 표에 atlas의 허용 두 행을 넣는다. 직원 설정 준비 목록(agents-get-ok … 튜플)에 agent-config-put-question-timeout.json 추가. 병합 때: 숫자는 양쪽 증가분을 더해 다시 계산한다(이 브랜치 몫 HTTP 예시 +8, 경로 +2). _prepare의 elif 가지와 튜플 항목은 양쪽 모두 남긴다. elif 사슬이므로 같은 예시 이름이 두 가지에 들어가지 않게 하고, 새 가지는 health-hermes-incompatible 가지 앞에 둔 자리 그대로면 된다. 위의 설명 주석(EXPECTED_HTTP_EXAMPLES 위 여러 줄)은 이 브랜치가 고치지 않았다.

#### `plugin/hejo_app/head/tool.py`

(1) TOOL_SCHEMA 설명 문자열에 문장 추가: index의 waiting 설명, '같은 종류의 일은 새 주제를 만들지 말고 기존 주제에 이어서 넘기세요…'(REQ-06), connect 결과 waiting의 뜻, '사용자가 승인 상태를 물으면 index로 확인해 답하세요. 대기를 먼저 알리는 글은 쓰지 마세요.' (2) HeadOps._waiting 새 메서드: mem.waits 결과를 scope.is_managed로 걸러 주제별로 묶는다. (3) index: topic 행에 waiting 붙이기(agent 행을 더하기 전). (4) read: 글 행 뒤에 {type: waiting} 행 붙이기. (5) connect: 반환 행에 waiting을 조건부로 붙임(넘긴 전달이 아직 queued일 때만). 병합 때: 설명 문자열은 한 문단이 이어진 문자열이라 줄 단위로 충돌하기 쉽다. 양쪽 문장을 모두 남기되 이 브랜치의 네 문장과 '대리 승인하지 마세요' 등 기존 승인 문장의 순서·뜻을 지킨다. 범위 판정은 scope.py만 한다는 규칙 때문에 _waiting이 is_managed를 부르는 구조를 유지한다(memory_store.waits는 거르지 않음). 헤드 도구에 허락·거절·답 동작을 더하면 안 된다(계약 1.9.1 '헤드가 아는 대기', 검증자 확인 사항). connect의 반환 행을 다른 브랜치도 바꿨다면 created_topic 등 기존 키와 waiting 조건(delivery_state == ("queued", None))을 모두 살린다.

#### `apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatView.swift`

MessageList: (1) 대기 카드 행의 id를 "pending-" + item.id → item.id로 바꿈(ForEach id와 스크롤 대상 id를 같게 해 화면 밖 카드로 이동 가능). measure·.id·MessageScrollPolicy.destination의 pendingIDs·맨 아래 빈 자리 처리 네 곳이 함께 바뀌었다. frontRequests(179행)의 "pending-" 접두는 뒤집기 판정용 다른 집합이라 그대로다. (2) settle의 .row 경우: 카드 이동 중이면 stopFollowing() 먼저, restsAtBottom이면 scrollTo를 부르지 않음. 따라가기 쪽 scrollTo에도 같은 가드. (3) 새 함수 restsAtBottom(_:). PendingCard: (4) 허락 버튼을 Option(choice, scope) 목록(options(for:))으로 그리고 approvalButton으로 뽑음. '이 직원은 항상'은 allowAlwaysTopic 바로 뒤에 붙고 도움말(agentGrantHelp)이 달림. (5) title에 scope 인자 추가. (6) choiceButtons(stacks:)로 전체 창에서도 넘치면 세로로 쌓음. submit은 .respondApproval(item, choice, scope:)를 보낸다. 병합 때: 다른 브랜치(예: 채팅 정리·말풍선 움직임, 맨 아래로 가기, 부드러운 답 글)가 MessageList의 스크롤·정착 코드나 행 id를 건드리면 글자 충돌 없이도 깨질 수 있다. 대기 카드 id에 "pending-" 접두를 되살리는 코드가 한 곳이라도 섞이면 카드 이동이 안 되므로 네 곳을 모두 item.id로 맞춘다. settle/따라가기에 다른 쪽이 더한 scrollTo에도 restsAtBottom·stopFollowing 가드의 의도(이미 맨 아래에서 부른 scrollTo가 남아 사용자 스크롤을 되돌리는 것 방지)를 유지한다. PendingCard의 버튼 모양을 다른 쪽이 바꿨다면 approvalButton 안에 그 모양을 옮기고 버튼 순서(한 번 허락, 항상, 이 직원은 항상, 거절)를 지킨다.

#### `apps/macos/HejoApp/Sources/HejoApp/App/AppDelegate.swift`

새 저장 속성 pressedTopicID(연결 전에 누른 알림의 주제). applicationDidFinishLaunching 흐름에서 기존 model.onEvent = { … dispatcher.handle(event) } 블록을 지우고 connectNotifications(environment.services.notifications, dispatcher: context.notificationDispatcher) 한 줄로 바꿨다. 새 메서드 3개: connectNotifications(onEvent에서 connectionID를 확인해 이전 연결의 이벤트를 버리고, 알림 누름 onSelect에서 터미널을 띄운 뒤 주제를 연다), openPressedTopic, followConnection(withObservationTracking으로 연결 상태를 따라가 dispatcher.connectionChanged 호출). 병합 때: model.onEvent는 한 곳에서만 대입되는 단일 클로저다. 다른 브랜치가 지워진 옛 onEvent 블록 안에 일을 더했다면 그 내용을 connectNotifications의 onEvent 클로저 안으로 옮겨야 한다(옛 블록을 되살리면 뒤에 대입한 쪽이 앞의 것을 덮어 알림 지우기·연결 구분이 사라진다). 저장 속성(shownCall 옆)과 새 메서드(applicationWillTerminate 앞)는 양쪽 모두 남긴다. connectNotifications는 terminal이 만들어진 뒤에 불려야 한다(guard let model = terminal?.model).

#### `apps/macos/HejoApp/Sources/HejoApp/Settings/Services/SystemServices.swift`

NotificationControlling 프로토콜에 withdraw(id:)와 onSelect(_:) 추가(기본 구현은 아무것도 안 하는 extension이라 기존 시험 대역은 그대로 컴파일된다). 새 private 클래스 NotificationSelection(UNUserNotificationCenterDelegate: 기본 누름 동작일 때 userInfo의 topic_id로 콜백). SystemNotifications: selection 보관 속성, post가 content(for:) 정적 함수를 쓰도록 분리, withdraw(대기·게시된 알림 제거), onSelect(UNUserNotificationCenter.current().delegate 설정), topicKey 상수와 topicID(in:). 병합 때: 프로토콜 요구 사항과 구현을 양쪽 모두 남긴다. post 본문을 다른 브랜치가 바꿨다면(예: 알림에 본문 일부·범주·동작 추가) 그 변경을 content(for:) 안으로 옮기고 userInfo 키는 topicKey("topic_id")를 유지한다(누름 처리가 이 키를 읽는다). UNUserNotificationCenter의 delegate는 앱 전체에 하나뿐이다. origin/main에는 다른 delegate 설정이 없음을 확인했다. 다른 브랜치가 delegate를 따로 달면 하나로 합쳐야 한다.

### 뜻이 부딪힐 수 있는 곳

- 공유 개수(글자 충돌이 없어도 시험이 깨진다): 계약 경로 표 113 → 115행, plugin HTTP 예시 408 → 416, plugin 폴더 파일 424 → 432, HejoCore pluginCases 400 → 408, 예시 전체 498개(check-examples.py 출력, 계약 변경 이력 문장). 예시나 경로를 더하는 다른 브랜치와 합치면 ContractExampleTests.swift, plugin/tests/test_contract_examples.py, 계약 변경 이력의 숫자를 모두 합산값으로 다시 맞춰야 한다
- scripts/check-examples.py가 AgentConfig.approvals의 키 집합을 정확히 {mode, timeout, question_timeout}으로 검사한다. 다른 브랜치가 직원 설정 응답 예시(agent-config-*.json)를 새로 더했거나 approvals에 키를 더했다면 question_timeout이 없어 검사가 실패한다(이 브랜치는 기존 예시 6개에 question_timeout을 넣었다). 플러그인의 AgentConfigSnapshot에도 question_timeout·question_timeout_key 필수 필드가 생겨, 다른 브랜치의 시험 대역이 이 값을 직접 만들면 인자 누락으로 깨진다
- TerminalAction.respondApproval에 연관값 scope가 더해졌다(case respondApproval(Pending, ApprovalChoice, scope: ApprovalScope? = nil)). 다른 브랜치가 이 case를 패턴 매칭(let item, let choice 두 개)하면 컴파일 오류가 난다. PendingResolution에 scope, ApprovalPending에 agentGrant, PluginClient.respond에 scope 인자가 더해졌다
- '내 답 필요'의 기준이 topicID → 답할 주제(Pending.answerTopicID)로 바뀌었다: PendingBoard.topicIDsNeedingAnswer·projectID(forTopic:), AttentionNavigator, PetSignals 배지 수, PetBubbleNotice의 topicID, 알림의 topicID, LightTopicSummary. 다른 브랜치가 pending.topicID로 개수·이동·배지를 계산하는 코드를 더하면 헤드가 넘긴 일의 대기가 직원 주제로 따로 세어져 수가 어긋난다(예: 헤드 대기 표시, 웹앱의 '내 답 필요', 펫 말풍선 작업). 계약상 웹앱은 새 필드를 아직 쓰지 않는다
- PendingBoard.add의 뜻이 바뀌었다: 같은 id의 approval.requested/question.requested가 다시 오면 무시하던 것을 그 자리에서 교체한다. TerminalModel은 pending을 직접 바꾸지 않고 changePending/applyToPending을 거친다(읽는 중 온 변경 보존). 다른 브랜치가 model.pending을 직접 대입·변경하면 읽기 중 변경이 사라질 수 있다
- 공유 화면 상태 presentation.pendingFocusTopicID: selectTopic이 nil로 지우고, focusPending(topicID:)가 유일하게 세우며, ChatView 정착이 끝나면 지운다. 채팅 스크롤을 건드리는 브랜치(맨 아래로 가기, 말풍선 올라오기, 읽던 자리)와 같은 상태·같은 정착 코드를 공유한다. 대기 카드의 스크롤 id가 "pending-"+id에서 id 그대로로 바뀐 것도 함께 지켜야 한다
- 알림 id 규칙 공유: "approval:"+pendingID, "question:"+pendingID. NotificationDispatcher가 이 id로 알림을 지우고(withdraw) 허락·질문은 1초 기다린 뒤 아직 안 풀린 것만 알린다. 알림 내용·경로를 바꾸는 다른 브랜치(예: 웹앱 알림 2차, 본문 일부 표시)는 이 id·지우기·기다림 흐름과 맞춰야 한다. NotificationDispatcher 초기화에 wait 인자가 더해졌고 connectionChanged(to:)가 생겼다
- 허락 판정 한 곳: engine._on_approval의 granted 식이 '주제 허용 또는 agent_grants.granted'로 바뀌었고 자동 once 전달 실패 때 pending을 되돌린다. service.respond_pending의 허락 가지(_only_fields에 scope, resolution에 scope, topic_grants 대신 agent_grants 기록, Hermes 선택 once)도 바뀌었다. 같은 함수에서 승인 흐름(금고 결제, 한 번만 허락, 고객 채널)을 건드리는 브랜치와는 글자 충돌이 없어도 '결제 판정 → 주제·직원 허용 확인 → 자동 once 또는 카드' 순서(handoff 4항)를 지켜야 한다. 자동으로 허락하는 호출은 engine.py 한 곳뿐이어야 한다(검증자 확인)
- head/vault_payment.requires_payment_confirmation의 뜻이 바뀌었다: command 필드는 더 이상 전체 힌트 검색 대상이 아니고, 연결 도구 요청이 아니면서 Hermes 카드 입력 문구로 시작할 때만 결제로 본다. 결제·금고 쪽을 고치는 다른 브랜치가 옛 동작(command 전체 검사)을 전제로 하면 뜻이 부딪힌다. 기존 결제 시험의 기대값은 그대로라고 verdict에 적혀 있다
- views._pending_origin 변경: 자동으로 이어진 전달(follow_up_of)의 origin 추정, 보관된 원래 주제는 origin 없음(archived = 0 조건). Views.pending에 agent_grant 필드 추가. Pending 직렬화 모양을 건드리는 브랜치(웹앱 포함)와 필드 순서·선택 필드 처리를 맞춘다
- service.hire에 agent_grants.forget(name)이 create_profile 직전에 들어갔다. 고용 흐름을 바꾸는 다른 브랜치와 합칠 때 '같은 이름이 없음을 확인(409) → 허용 지우기 → 프로필 만들기' 순서를 지켜야 V-1 수정이 유지된다(순서가 뒤로 밀리면 차단 지적이 되살아난다)
- document_guide.GUIDE_TEXT와 계약 9.4절 문구가 짝이다. 공통 작업 안내를 고치는 다른 브랜치와는 한 줄 전체가 충돌하므로 '분명히 지시한 삭제는 말로 다시 묻지 않음, 승인 카드가 확인, 불명확하면 질문, 승인 우회 금지' 뜻을 모두 남긴다
- head/relay.py 보고 글에 '사용자가 거절한 승인 N건 · 답하지 않은 채 닫힌 승인·질문 N건' 줄이 '직원: … 상태: …' 줄 바로 뒤에 들어간다. ReplyInfo에 denied·timed_out, MemoryStoreP에 waits가 더해졌다. 위임 보고 형식이나 MemoryStoreP 대역을 건드리는 브랜치(헤드 대기·음성 등)는 줄 순서와 프로토콜 구현을 맞춘다
- 설정 화면 배치: 직원 설정 '작업 승인' 구역에 '질문 대기 시간' 줄과 '항상 허용한 도구'(AgentGrantsSection)가 더해졌다. 같은 AgentTabViews.swift·AgentSettingsModel을 바꾸는 브랜치(스킬 장터의 키 입력, 헤르메스 기능 설정 등)와 구역 순서가 겹칠 수 있다. 접근성 식별자 settings.agents.questionTimeout, settings.agents.grant.<id>.remove가 새로 생겼다
- id 접두 목록(ids.py PREFIXES, 계약 3절)에 agr_ 추가. 다른 브랜치도 접두를 더하면 사전·계약 문장 한 줄에서 양쪽을 모두 남긴다. store.py의 표 만들기는 _ensure_head() 앞에 한 블록 더한 것이라 다른 브랜치의 새 표와 나란히 두면 된다(SCHEMA_VERSION 4는 올리지 않았으므로 다른 브랜치가 번호를 올리면 그 이관과 이 표의 IF NOT EXISTS가 함께 돌아도 되는지 확인 필요, 미확인)
- CHANGELOG.md [Unreleased] 맨 위에 7줄을 더했다. 다른 브랜치도 같은 자리에 더하므로 충돌하면 양쪽 줄을 모두 남긴다. docs/ARCHITECTURE.md 소유 칸 표와 모듈 표에도 행을 더했다(표 행 삽입이라 인접 행을 더한 브랜치와 충돌 가능)
- 이 브랜치는 origin/main보다 1커밋 뒤(23c24826, 플러그인 시험 도구 변경)다. 겹치는 파일은 없지만 문서에 기록된 플러그인 시험 결과는 옛 scripts/test-plugin.sh로 돌린 것이다. 통합 뒤 새 도구로 다시 돌린 결과는 없다(미확인)
- 릴리스와 실물 확인의 관계: 완료 판정에 필요한 실물 확인 3건은 이 변경이 담긴 버전을 설치해야만 할 수 있다. 통합 뒤에도 판정은 '부분 완료'로 남으며, design 4절의 되돌릴 조건(허용하지 않은 도구의 자동 허용, 결제 요청에 허락 버튼, 대기 목록 읽기 실패)을 설치 직후 확인 항목으로 함께 넘겨야 한다

## hejo/preview-actions (`6058b091`)

조사 분류: **부분 완료**

헤드가 브라우저를 쓴 뒤 이어서 물어도, 헤드가 브라우저를 새로 쓰기 전까지는 보던 화면이 그 답 아래에 살아 있고 직접 조작하는 중에는 새 답이 와도 창과 권한이 끊기지 않는다. 브라우저 큰 화면에서 '화면에 표시'로 선을 그려 입력칸에 사진으로 붙일 수 있고, ⌘V 붙여넣기(한 번에 2,000자, 줄바꿈 포함), 사이트 이름 표시, 권한을 넘길 때 헤드에게 한마디 남기기가 생겼다. 헤드에게 부탁하면 예약·주문 완료 같은 결과 화면을 답에 사진으로 붙이며(로그인·비밀번호·카드번호·인증번호 입력 화면은 찍지 않음, 7일 보관), 직원에게 맡긴 일은 보고 줄에 '작업 후 화면'으로 붙는다. 카드 입력 허용 카드는 결제 사이트 탭이 하나로 확인될 때만 사진을 보이고, 진행 줄은 도구 이름 대신 "브라우저 조작 중"처럼 쉬운 말로 보인다.

### 분류 근거

범위: origin/main(23c24826) 위에 28개 커밋, 74개 파일 +5773/-579. 로컬 origin/main 기준으로 뒤처진 커밋 0개(원격을 새로 받아 오지 않았으므로 실제 원격 main이 더 나아갔는지는 미확인). 작업 폴더에 커밋되지 않은 변경 없음.

작업 문서: (preview-actions 작업 사본)/docs/changes/565b4e38-3a14-4d87-a9e8-38c98452280c/ 에 handoff.md, impl-report.md, plan-review.md 세 개만 있다. verdict.md는 없다(브랜치 안에도, 주 작업 폴더의 같은 이름 폴더에도 없음).

판정 근거(impl-report.md 2번): "구현자 판단: 구현 완료. 최종 판정은 구현에 참여하지 않은 쪽의 검증을 기다린다(그 전까지 부분 완료)." handoff.md 6절: "위험도: 고위험 ... 구현에 참여하지 않은 다른 모델의 검증 전까지 최대 \"부분 완료\"다." 최종 판정을 적은 문서가 없으므로 문서상 상태는 부분 완료다.

검증 주체:
- 계획 검증(plan-review.md): "1회차(2026-12-24, 구현에 참여하지 않은 다른 모델): BLOCKED." 지적 4건(차단 1, 중요 1, 경미 2) 모두 '수용'으로 처분. 수용 뒤 재검증(2회차) 기록은 없다.
- 구현: impl-report.md 9번 "갈래 아홉 개는 하위 에이전트(이 대화와 같은 모델)가 구현했다. 서버 재부팅으로 앱 갈래 네 개가 중간에 끊겨, 남은 코드를 이 대화가 확인해 커밋하고 시험을 마저 돌렸다."
- 구현 검토: impl-report.md 9번 "독립 검토(다른 모델, 코드 읽기)" 지적 7건(중요 2, 경미 5) 가운데 6건 '수정'(시험 추가 포함), 1건 '유지'(개발실로 뒤집어도 큰 화면이 남음). 수정 뒤 그 검토자가 다시 확인했다는 기록은 없다.
- 계약 변경 승인: impl-report.md 7번 "계약 변경 다섯 가지는 사용자가 2026-12-24에 승인했다."

### 릴리스를 막는 근거

- 없음

### 남은 문제와 미확인

- 최종 판정 문서(verdict.md)가 없다. impl-report.md 2번: "최종 판정은 구현에 참여하지 않은 쪽의 검증을 기다린다(그 전까지 부분 완료)." 고위험 변경(handoff.md 6절: 개인정보·권한·동시성)인데 독립 검토 지적을 고친 뒤의 재확인 기록이 없다.
- plan-review.md 1회차 결과가 BLOCKED이고, 지적 수용 뒤 재검증 기록이 없다.
- impl-report.md 10번: "실제로 로그인한 사이트, 실제 Hermes·실제 카드 승인으로는 확인하지 않았다."
- impl-report.md 10번: "결과 사진: 이름표를 알 수 없는 칸이나 특이한 숫자판은 놓칠 수 있고, 글자로 보이는 전체 카드번호·주민등록번호는 거르지 못한다. 조작 중 새로 뜬 팝업은 새 탭이라 민감 칸 검사만 거친다."
- impl-report.md 10번: "서버가 화면 없음이라고 답한 직후 일시정지했다 재개하거나 연결이 오류 없이 멈추면, 그 앞선 화면은 3초 뒤 보관될 수 있다(드묾)."
- impl-report.md 8번: "편집 메뉴를 실제 확대 창에서 거치는 경로는 자동 시험에 없다." 창 시험 둘은 비활성 패널과 직접 전달로 바꿨다.
- impl-report.md 8번: 답이 끝나는 순간의 사진 폐기 시험만 고치기 전 코드에서 실패함을 확인했고 "나머지는 고치기 전 코드에서 돌려 보지 않았다."
- impl-report.md 9번: 실제 Chromium 지정 시험에서 "`test_picture_keypad`는 1개만 돌렸다".
- impl-report.md 9번: 플러그인 전체 시험은 마지막 코드 커밋(b661b2ab) 전에 맥북에서 돌린 것이며 "뒤의 커밋은 플러그인을 고치지 않았다"로 갈음했다. HejoCore swift test를 어느 커밋에서 돌렸는지는 문서에 없다(미확인).
- impl-report.md 9번: 앱 전체 시험을 같은 코드로 세 번 돌렸고, 두 번째에 스크롤 시험 `s16_realFlow…` 1건이 실패했다("main에서도 가끔 실패한다고 기록돼 있다").
- impl-report.md 9·11번: `check-compat.sh --hermes-ref v1.0.7` 2건 실패(직원 기본 모델 `profiles.configure` 502, `plugins validate`). 기준 커밋 162eb785에서도 같다고 적혀 있고 고치지 않았다.
- impl-report.md 11번: `test_vault_staff_tool.py::test_wait_keeps_proof_for_original_registration_only`가 맥북에서만 가끔 실패(이 변경 100회 중 3회, main 100회 중 2회). 고치지 않았다.
- 설계와 달라진 점(impl-report.md 5번, 독립 검토 지적 '유지' 처분): 큰 화면을 채팅이 아니라 전체 화면에 붙여 "짝인 개발실로 뒤집어도 창이 남는다". 사용자에게 따로 확인받았다는 기록은 없다.
- handoff.md 11절 한계(impl-report.md 10번 "그대로다"): 직접 조작한 탭은 페이지를 새로 열지 않고 내용만 바꾸는 사이트에서는 찍지 못한다. 새 답이 브라우저를 시작한 직후 최대 1초 동안 앞선 답의 '마지막 화면'이 새 답의 첫 페이지가 될 수 있다. 서버를 다시 시작하면 위임의 사진 요청이 사라진다(AC-4.5).
- handoff.md 11절: 다른 진행 중 작업(`approval-delivery`, `head-wait-flight`, `smooth-answer-text`, `skill-catalog`, `webapp-light`)이 같은 파일을 고친다. "먼저 main에 들어간 쪽이 있으면 푸시 승인 요청 전에 최신 main을 합치고 전체 점검을 다시 한다." 통합 뒤 전체 재점검이 필요하다.
- `check-private.sh --history` 실행 기록은 문서에 없다(미확인). 푸시 승인 기록도 없다.

### 계약 변경

- 계약 커밋은 0256926b 하나(`contract:`)이며 docs/api-contract.md만 고쳤다. docs/api-examples 는 추가·변경 파일이 없다(계약 변경 이력 줄: "경로·이벤트·DB·예시 변화는 없다").
- 1.9.1절 `hejo_head` 명령 표: `connect` 행에 선택 필드 `photo?` 추가, 그 아래에 새 행 `photo`(필드 `tab`, 결과 `{"photo": "ready"}`) 추가.
- 1.9.1절 **깨우기 턴의 거절 (V7.8)**: 거절하는 action 나열에 `photo`를 `connect` 다음에 추가.
- 1.9.1절에 새 항목 **결과 사진 (사용자 결정 2026-12-24)** 추가(5줄): `tab`은 `HEJO_TAB <frameId> <loaderId>` 한 줄, 사용자 글에 답하는 턴에서만 받고 깨우기·보고 턴은 거절, 답이 `completed`일 때만 첨부 `결과 화면.jpg` 한 장으로 저장, 검색 결과 사진과 겹치면 이 사진 우선, 거절 조건, `connect`의 `photo: true` 규칙(위임당 한 장, 결제 후 화면 우선, 요청은 메모리에만).
- 1.9.1절 **지시문과 파일(V7.7)**: 연결 중복 판정 값에 '참인 `photo`(거짓이거나 없으면 값에 넣지 않는다)' 추가.
- 6절 **헤드 답의 위임 줄 `delegations` (V7.7)**: `screen_attachment_id`가 결제 후 화면뿐 아니라 '사용자가 부탁한 결과 사진(1.9.1절 **결과 사진**)'에도 붙는다고 뜻을 넓힘(필드 추가 없음).
- 6절 **헤드 브라우저 미리보기** `GET /topics/{topic_id}/deliveries/{delivery_id}/browser-preview`: 화면 주인을 '그 주제의 가장 최근 헤드 전달'에서 '**밀려나지 않은** 헤드 전달'로 바꾸고 **밀려남** 정의 추가. 응답 `BrowserPreview`에 선택 필드 `origin`(스킴·호스트·포트만) 추가. `{"frame":null}` 조건 문구 변경.
- 6절 **화면 연속 전송**: 일반 `browser-preview`의 `origin`은 `verified` 헤더에만 있다는 문장 추가.
- 6절 **확대 화면 조작** `POST .../browser-preview/input`: `text`의 길이·문자 제한이 `screen`과 같고, 앱 붙여넣기는 줄바꿈을 `\n`으로 통일해 한 요청으로 보내며 제한을 넘으면 보내지 않는다는 문장 추가.
- 6절 도움 `screen`(`/secure-inputs/{secure_input_id}/screen`)의 `{frame_id,text}`: '제어 문자 없는 1~64'에서 '1~2000 유니코드 스칼라, 제어 문자는 `\n`·`\t`만, U+2028·U+2029·대리 코드 금지'로 변경(보안 입력 카드 `text` 모드의 64자는 그대로).
- 6절 **인증 화면과 저장 사진의 분리**: 결과 사진의 저장 조건 문단 추가(대기 카드 없음, 발급 세대 같음, 카드가 떴던 문서 아님, 웹 UI 프로세스 시작 뒤 열린 문서, 사용자가 조작 중이 아니고 마지막 조작이 끝난 뒤 열린 문서).
- 카드 입력 허용 `vault.consent`(계약 1384행 근처): 확인 문구의 origin과 출처가 같은 탭이 하나로 확정될 때만 찍고 아니면 `screenDigest`가 `none`이라는 문장 추가. 항목 필드 추가 없음.
- 9.7절 5번 **자리**(브라우저 안내): 사진은 부탁받았을 때만 `photo`/`connect`의 `photo`를 쓰고 거절되면 새로고침·재제출하지 말 것, 브라우저 단계 첫 줄 설명은 짧은 한국어로 쓸 것이라는 문장 추가.
- 변경 이력 목록 끝(2382행)에 **미리보기 활용(2026-12-24 승인)** 한 줄 추가.

### 저장 구조 변경

- 플러그인 DB 표·열·이관 변경 없음. handoff.md 3절 "DB 스키마를 바꾸지 않는다", 계약 변경 이력 "경로·이벤트·DB·예시 변화는 없다". 추가된 줄에서 CREATE/ALTER TABLE, 스키마 버전, 이관 코드를 찾지 못했다.
- plugin/hejo_app/head/memory_store.py: 조회만 바뀜. `preview_latest_head` 삭제, `preview_head_turn`·`preview_superseded` 추가, 공용 조건 `_PREVIEW_TURN` 추가. 기존 열 `deliveries.browser_used`·`seq`·`steer_of`·`follow_up_of`·`reply_message_id`와 `head_delegations.origin_delivery_id`·`target_delivery_id`를 읽는다.
- plugin/hejo_app/attachments.py: `reply_transaction`에 `name` 인자 추가(기본 "검색 결과.jpg"), SAVEPOINT 이름 `search_photo` → `reply_photo`. 기존 `attachments` 표에 이름 `결과 화면.jpg`인 행이 새로 생긴다(일반 첨부와 같은 7일 보관).
- 메모리 전용 새 상태(디스크 저장 없음): `head/result_photo.py`의 `ResultPhotos`(찍은 사진·위임 사진 요청), `SecureInputs`의 직접 조작 기록, 앱 `BrowserPreviewDismissals`(주제당 한 칸 → (주제, 전달) 최대 200개 목록).
- UserDefaults 키·키체인 항목 변경 없음(추가된 줄에서 UserDefaults·AppStorage·Keychain·SecItem을 찾지 못함).
- scripts/(설치 스크립트 scripts/hermes 포함)·VERSION 변경 없음.

### 기록된 시험

- `scripts/test-app.sh` 전체 (서버, 커밋 b661b2ab): 종료 0, 3214개 통과(464초). 같은 코드로 세 번 실행: 1회차 12건 실패(시험용 빌드 폴더에 플러그인 Python 환경 없음, 맞춘 뒤 통과), 2회차 스크롤 시험 `s16_realFlow…` 1건 실패(단독 12회 반복은 모두 통과), 3회차 모두 통과.
- `scripts/test-plugin.sh` (맥북): 종료 0, 7106개 통과, 111개 건너뜀. "뒤의 커밋은 플러그인을 고치지 않았다"(실행 커밋은 문서에 없음).
- HejoCore `swift test` (맥북): 종료 0, 465개 통과.
- 실제 Chromium 지정 시험(`test_browser_cdp`, `direct_input`, `test_secure_screen_*`, `test_result_photo`) (서버): 통과. `test_picture_keypad`는 1개만 실행.
- `check-examples.py`, `check-private.sh`, `check-private.sh --self-test` (서버): 종료 0(예시 490개).
- `check-compat.sh --hermes-ref v1.0.7` (서버): 2건 실패. 기준 커밋 162eb785와 같은 실패(`profiles.configure` 502, `plugins validate`).
- 이번 조사에서는 어떤 시험도 직접 실행하지 않았다(읽기 전용). 위 수치는 모두 impl-report.md 9번 표의 기록이다.

### CHANGELOG에 더한 줄

- - 브라우저 미리보기의 큰 화면에서 '화면에 표시'를 눌러 동그라미나 선을 그리고 입력칸에 사진으로 붙일 수 있다. 쓰던 글과 첨부는 그대로이고, 보내기를 눌러야 전송된다.
- - 헤드가 브라우저를 쓴 뒤 이어서 물어도, 헤드가 브라우저를 새로 쓰기 전까지 보던 화면이 그 답 아래에 살아 있다. 직접 조작하는 중에는 새 답이 와도 창과 권한이 끊기지 않는다.
- - 브라우저를 직접 조작할 때 ⌘V로 붙여넣을 수 있다. 한 번에 2,000자까지, 줄바꿈도 들어간다. 큰 화면에 지금 사이트 이름이 보이고, 권한을 넘길 때 헤드에게 한마디를 남길 수 있다.
- - 헤드에게 부탁하면 예약·주문 완료 같은 결과 화면을 사진으로 답에 붙인다. 로그인·비밀번호·카드번호·인증번호 입력 화면은 찍지 않으며 사진은 7일 보관한다.
- - 카드 입력 허용 카드에 결제와 상관없는 탭이 보이던 문제를 고쳤다. 결제 사이트의 탭이 하나로 확인될 때만 사진을 보이고, 아니면 사진 없이 허용 여부를 고른다.
- - 진행 줄에 브라우저 도구 이름 대신 "브라우저 조작 중"처럼 쉬운 말을 보인다.

### 충돌 파일 의도

#### `plugin/hejo_app/head/__init__.py`

네 곳을 바꿨다. (1) 모듈 상수: `CONNECT_TIMEOUT_SECONDS` 바로 아래에 `PHOTO_GUIDANCE` 추가(결과 사진·단계 설명 안내, 계약 9.7절 5번). (2) `Head.delivery_block`의 브라우저 안내 문자열 끝: `{secure_input_tool.INPUT_GUIDANCE}` 바로 뒤에 `{PHOTO_GUIDANCE}`를 이어 붙임. 이 문구가 '위 작업 탭 확인 코드 두 줄'을 가리키므로 반드시 INPUT_GUIDANCE 다음에 와야 한다(순서 중요). 다른 브랜치가 같은 안내 문자열에 문장을 더했다면 양쪽 문장을 모두 남기되 이 순서를 지킨다. (3) `HeadDesk.__init__`: `BrowserPreview(blocked=..., allowed=...)`에 `touched=lambda target, active: service.secure_inputs.manual_touched(target, active)` 인자 추가. 부를 때 조회하는 람다 형태를 유지해야 한다(요청 저장소가 HeadDesk 뒤에 초기화됨). 다른 브랜치가 이 생성자에 인자를 더했으면 둘 다 남긴다. (4) `HeadDesk._send`: `svc.engine.schedule_after_send(message_id, delivery_ids)` 한 줄을, `request.photo`가 참이면 먼저 `photos.request(delivery_ids[0])`를 적고 예약이 예외로 실패하면 `photos.requested(...)`로 지우는 try/except로 감쌈. 사진 요청 기록이 예약보다 앞서야 한다(전달이 바로 끝나도 놓치지 않게). 다른 브랜치가 `schedule_after_send` 앞뒤에 코드를 넣었으면 양쪽 모두 남기고 '요청 기록 → 예약' 순서를 지킨다.

#### `docs/api-contract.md`

13개 구간을 바꿨다(자세한 내용은 contractChanges). 합칠 때 주의: (a) 1.9.1절 `hejo_head` 명령 표의 `connect` 행 필드 목록(`photo?`)과 새 `photo` 행, **깨우기 턴의 거절** action 나열, **지시문과 파일**의 중복 판정 값 나열은 다른 브랜치가 action·필드를 더했으면 양쪽 값을 모두 남긴다. `photo` 행은 `connect` 행 바로 아래다. (b) 새 항목 **결과 사진**은 **깨우기 턴의 거절**과 **지시문과 파일** 사이에 들어갔다. 다른 브랜치가 같은 자리에 항목을 넣었으면 둘 다 남긴다. (c) 6절 **헤드 브라우저 미리보기** 문단은 한 줄짜리 긴 문단 안에서 '가장 최근' → '밀려나지 않은'으로 뜻을 바꿨다. 다른 브랜치가 같은 줄을 고쳤으면 한쪽을 통째로 고르지 말고 문장 단위로 합친다(밀려남 정의, `origin` 설명, `{"frame":null}` 조건 문구가 모두 남아야 함). 842·846·858·885·893행 근처 문단도 모두 한 줄짜리라 같은 방식이다. (d) 9.7절 5번 **자리** 문단의 브라우저 안내 문장은 `head/__init__.py`의 `PHOTO_GUIDANCE`와 짝이다. (e) 변경 이력 목록 끝의 **미리보기 활용(2026-12-24 승인)** 줄은 다른 브랜치의 이력 줄과 함께 모두 남긴다(끝에 덧붙이는 목록). (f) 계약 절 번호·예시 번호는 바꾸지 않았고 docs/api-examples 는 건드리지 않았다.

#### `plugin/hejo_app/head/tool.py`

(1) 모듈 설명 주석에 `photo` 한 줄 추가. (2) `TOOL_SCHEMA` 설명 문자열: `connect {...}` 필드 나열에 `photo?` 추가, connect 설명에 photo 문장 한 줄, `MAIL_DELEGATION_GUIDE` 줄 다음·`dev_list` 줄 앞에 `photo {tab}` 설명 두 줄 추가. (3) `action` enum에 `"photo"`를 `connect`와 `note` 사이에 추가. (4) `properties`에 `photo`(boolean)·`tab`(string)을 `file_ids` 다음에 추가. (5) 거절 문장 상수 `PHOTO_NO_ORIGIN`·`PHOTO_RELAY_TURN`을 `WAKE_TURN` 아래에 추가. (6) `_FIELDS` 표: `connect`의 선택 필드에 `"photo": bool`, 새 항목 `"photo": ({"tab": str}, {})`. (7) `HeadOps.__init__`에 `self.photos = None`(runtime이 `ResultPhotos`를 넣음). (8) `HeadOps._connect`에 `photo: bool = False` 인자와 `connector.connect(..., photo=photo)` 전달. (9) 새 메서드 `HeadOps._photo_delivery`·`HeadOps._photo`(사용자 글에 답하는 턴만 허용, 보고 턴 거절, 찍는 사이 답이 끝나면 `photos.pop`으로 버림). 합칠 때: enum·properties·`_FIELDS`·설명 문자열은 모두 나열형이므로 다른 브랜치가 더한 action·필드와 양쪽을 모두 남긴다. `WAKE_ACTIONS`(index·search·read·files)는 건드리지 않았고 허용 목록이라 `photo`는 깨우기 턴에서 저절로 거절된다. 다른 브랜치가 `WAKE_ACTIONS`를 넓혀도 `photo`를 넣으면 안 된다. `plugin/tests/head/test_tool_dev.py`의 `test_schema_has_no_target_or_decision_fields`가 properties 이름 집합 전체를 단언하므로(`photo`, `tab` 추가됨) 다른 브랜치가 필드를 더했으면 그 집합도 합쳐야 한다. `_connect`의 인자·호출부는 `types.ConnectorP.connect`·`connect.Connector.connect`·`ConnectRequest.photo`와 짝이다.

#### `apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/BrowserPreviewView.swift`

큰 화면(확대 창)을 이 파일에서 떼어 새 파일 `BrowserPreviewWindow.swift`(`BrowserPreviewWindowSlot`·`BrowserPreviewWindowHost`)로 옮긴 구조 변경이다. `BrowserPreviewView`에서 삭제한 것: `@Local enlarged`, `.browserControlWindow(...)` 수식, `largeImage`, `sendInput`, `interactionBar`, `statusText`, `toolbar(expanded:)`, `control(_:_:action:)`, `onChange(of: enlarged)`·`onChange(of: preview.collapsed)`. 다른 브랜치가 이 삭제된 함수들 안을 고쳤다면 그 수정은 여기 남기지 말고 `BrowserPreviewWindow.swift`의 대응 위치로 옮겨야 한다(양쪽을 그대로 남기면 큰 화면이 둘 생긴다). 추가·변경: `BrowserPreviewView`에 필수 인자 `history: BrowserPreviewHistory`(큰 화면 하나만 열기, `history.canEnlarge`/`history.enlarge`), `ReadID`에서 `enlarged` 제거 후 비공개 해제, `.task`는 `preview.watch(enlarged: false)`만, `streaming`에 `!preview.enlarged` 조건, `onAppear`/`onDisappear`에서 `preview.inRow` 관리와 '확대 중이 아닐 때만 `clear()`', 도구줄을 새 공용 뷰 `BrowserPreviewStatus`(주인·사이트 이름·상태·일시정지)와 `BrowserPreviewIconButton`으로 분리. `BrowserPreview` 모델: 새 속성 `site`, `returnControl`, `inRow`, `screenGone`, `enlarged`, `drafting`, `holding`; `interactionGeneration`을 private으로; `releaseControl`이 `Bool`을 돌려줌; `takeControl`·`endInteraction`·`handleReadFailure`에서 `returnControl` 호출; `enqueue`에서 글 검사를 `ScreenText.isValid`와 `SecureInputCenter.screenTextNotice`로 바꾸고 안내 유지(`showsTextNotice`); 화면 수신부에서 `screenGone`·`site` 갱신. `BrowserPreviewDismissals`는 주제당 한 칸 사전에서 (주제, 전달) 목록(최대 200)으로 바꿨다(함수 이름은 그대로). 합칠 때: 접근성 id(`chat.browserPreview.enlarge`/`close`/`owner`/`site`)와 상태 문구('마지막 화면' 등)는 유지해야 시험이 맞는다. 호출부 `ChatView.swift`의 `BrowserPreviewView(... history: model.browserHistory ...)`와 `TerminalRootView`의 `.background { BrowserPreviewWindowSlot(model: model) }`가 함께 있어야 큰 화면이 열린다.

### 뜻이 부딪힐 수 있는 곳

- `hejo_head` 도구의 action 열거형에 `photo`가 새로 들어갔다. 다른 브랜치가 같은 열거형·`_FIELDS`·`TOOL_SCHEMA` 설명·계약 1.9.1절 표와 **깨우기 턴의 거절** 나열에 값을 더하면 글자 충돌이 없어도 `test_tool_dev.py`의 속성 집합 단언과 계약 나열이 어긋난다.
- 삭제·이름 변경된 서버 함수: `MemoryStore.preview_latest_head`(→ `preview_head_turn`·`preview_superseded`), `browser_cdp.capture_profile`(→ `result_photo.capture_origin`), `Engine._photo_guards`·`_recheck_photo`(→ `_pop_result_photo`·`_drop_photo`). `Engine._search_photo`의 반환형과 `_finish`·`_on_completed`의 `photo` 인자가 `bytes`에서 `(bytes, 확인 함수)` 튜플로 바뀌었다. 다른 브랜치가 옛 이름·옛 형을 쓰면 병합은 깨끗해도 실행 때 깨진다. `test_contract_examples.py`와 `head/test_vault_report.py`의 대역(patch 대상)도 `capture_origin`으로 바뀌었다.
- 삭제된 앱 함수: `ChatView.swift` 끝의 `BrowserPreview.latestHeadDeliveryID`·`showsPreview` 확장, `BrowserPreviewHistory.sync`의 `latestLiveDeliveryID` 인자. `BrowserPreviewTests`의 `latestHeadReplyShowsRegardlessOfState`·`newerHeadReplyMovesPreview`·`closeHidesUntilNewHeadDelivery`는 지우고 새 규칙 시험으로 바꿨다(handoff.md 7절). 살아 있는 답 판정은 `BrowserPreviewHistory.preview(for:)` 하나여야 한다.
- 화면 주인 규칙의 뜻이 바뀌었다('가장 최근 헤드 답만' → '밀려나지 않은 답'). 다른 브랜치가 '최신 헤드 답' 가정으로 쓴 코드·시험(`test_browser_preview.py`, `tests/acceptance/browser_preview_used.py`, 앱 이력 시험)은 병합 뒤 뜻이 어긋날 수 있다.
- handoff.md 11절이 직접 적은 같은 파일 경합: `approval-delivery`(TerminalModel·ChatView·engine·api·memory_store·tool·views), `head-wait-flight`(TerminalModel·ChatView), `smooth-answer-text`(ChatView), `skill-catalog`·`webapp-light`(api·runtime). 이 브랜치의 해당 변경: `TerminalModel`에 `composerFocusRevision`·`browserNoteTracker`·`attachBrowserPhoto`·`sendBrowserNote`와 `syncBrowserHistory` 호출 변경, `ChatView.MessageRow`의 미리보기 조건, `engine._finish`의 사진 처리, `api._screen_text`·`_plain_text`, `runtime.build_runtime`의 `ResultPhotos` 조립 한 줄(`service.secure_inputs` 생성 직후여야 함).
- `TerminalRootView`의 `fullTerminal`에 `.background { BrowserPreviewWindowSlot(model: model) }`를 붙였다. 같은 화면 뿌리에 수식을 더하는 다른 브랜치(설정·채팅 배치 변경 등)와 합칠 때 이 줄이 빠지면 '크게 보기'가 열리지 않는다. 금융·아티팩트 화면에서 창이 둘 뜨지 않게 전체 화면에 한 번만 붙인 것이므로 `ChatView` 안으로 옮기면 안 된다.
- 입력칸: `ComposerTextView`에 `focusRevision` 인자와 창을 앞으로 가져오는 동작, `ComposerView.inputField`에 `focusRevision: model.composerFocusRevision` 전달. 입력칸을 고치는 다른 브랜치와 같은 생성자 호출 줄에서 부딪힐 수 있다.
- 진행 문구: `ActivityText.line`·`FlightStep`·`ActivityListView.row`에 `browser_*` 분기(`ActivityText.browserStep`)를 스킬 분기 다음·일반 '도구 사용 중' 앞에 넣었다. `head-wait-flight`처럼 같은 분기 사슬을 고치는 브랜치와 합칠 때 분기 순서(스킬 → 브라우저 → 일반)가 유지돼야 `FlightStepTests`·`WorkLineTests`가 맞는다.
- 화면에 보이는 이름 변경: 위임 보고 줄 사진 제목 `DelegationScreenTile.title`이 '결제 후 화면' → '작업 후 화면'(`VaultApprovalTests` 단언도 변경). 답 사진 이름표는 첨부 이름 `결과 화면.jpg`이면 '결과 화면', 아니면 '검색 결과 화면'. 다른 브랜치가 옛 제목을 단언하거나 첨부 이름으로 판정하면 어긋난다.
- 연결 중복 판정 값(`connect.digest_of`)에 `photo`가 참일 때만 들어간다. 다른 브랜치가 digest 구성 항목을 바꾸면 양쪽 항목을 모두 넣되 '거짓이면 넣지 않는다'는 규칙을 지켜야 옛 값과 같은 digest가 나온다.
- 글자 제한 공유 상수: 화면 직접 입력은 Core `ScreenText.maxLength`(2000)와 서버 `api._SCREEN_TEXT_MAX`(2000)가 짝이고, 보안 입력 카드 `text` 모드는 64자(`_SECURE_TEXT_MAX`, `SecureInputRequest.isValidValue`) 그대로다. 둘을 하나로 합치면 안 된다.
- ARCHITECTURE.md 첫 문단과 '브라우저 미리보기와 카드 입력 허용' 절을 고쳤다. 같은 문단을 고치는 다른 브랜치와는 문장 단위로 합쳐야 한다.
- CHANGELOG.md `[Unreleased]` 맨 위에 6줄을 더했다. 다른 브랜치도 같은 자리에 더하므로 글자 충돌이 나며 양쪽 줄을 모두 남긴다.
- 계약 절 번호·예시 번호·DB 스키마·UserDefaults 키는 바꾸지 않았다. 예시 개수는 문서 기록상 490개 그대로다.

## hejo/head-voice-ticket (`48bae025`)

조사 분류: **부분 완료**

일이 진행 중인 주제 줄에 초록 선 대신 비행기(여객기·제트기·초음속기 중 하나)가 돌고, 상태에 따라 색과 움직임이 바뀐다. 헤드가 다른 직원이나 AI 개발실에 일을 맡기고 기다리는 주제는 BOARDING으로 ACTIVE 목록에 남고 제목 옆에 맡은 직원 사진이 보인다. 왼쪽 프로젝트 칸은 직원 사진을 크게 겹쳐 보이고(답이 많은 직원이 맨 앞), 작업 중인 직원 카드는 도는 빛 대신 멈춘 초록 테두리가 된다. 채팅에서는 헤드의 답 아래에 '말하는 탑승권'이 떠서 맡은 직원이 지금 하는 일을 말해 주고, 보고가 끝나면 얇은 줄로 접힌다. 기다리는 직원·답 수·단계 문구·내 답 필요·멈춤 표시는 서버의 HEJO 플러그인도 함께 올려야 보인다.

### 분류 근거

브랜치에 verdict.md·impl-report.md는 없고, '완료'라고 적은 최종 판정 문구도 없다. '부분 완료'는 아래 문서를 근거로 한 내 분류다.

[말하는 탑승권] (head-voice-ticket 작업 사본)/docs/changes/head-voice-ticket/result.md
- "코드 최종 커밋: `d4c4deb1`", 확인 표에 "앱 전체(`scripts/test-app.sh`, 서버) | `d4c4deb1` | 통과 3417".
- 실제 화면 확인: "임시 `HERMES_HOME`의 실제 플러그인(Hermes만 가짜)을 루프백에 띄우고 앱의 실제 터미널 창을 붙였다(`57b6e41f`...)".
- 남은 것: "VoiceOver를 켜고 듣는 확인과 실제 직원 사진의 선명도는 확인하지 못했다." handoff.md의 AC-3.5·AC-3.6과 plan-review.md 6절("실제 앱에서 VoiceOver로 한 번 확인")이 요구한 확인이 빠진 상태다.
- 구현 검토: "검토에서 찾은 두 가지를 고쳤다(`498fb6e3`). 고친 줄을 되돌리면 새 시험이 실패하는 것을 확인했다." 검토 주체는 적혀 있지 않다.

[계획 검증] 같은 폴더 plan-review.md
- 2회차 "판정: **APPROVED**, 막는 지적 없음. 권고 3건." 방식은 "사용자 결정으로 이 대화에서 원래 검증 담당 모델(Fable 5.2)의 읽기 전용 에이전트가 검증했다."
- 1회차 "판정: **APPROVED**, 막는 지적 없음. 권고 7건."
- 둘 다 계획에 대한 검증이다. 구현 결과에 대한 독립 판정 문서는 없다.

[주제 줄 비행기] docs/changes/head-wait-flight/ 에는 handoff.md와 plan-review.md만 있고 구현 결과 문서가 없다(기록 없음).
- plan-review.md 1회차 "판정: **APPROVED**, 막는 지적 없음. 권고 6건."
- 그 뒤 "계획이 바뀌었다. 아래 1회차 통과는 바뀌기 전 계획의 것이며, 바뀐 계획은 다시 검증받는다"라고 적었지만 재검증 기록은 없다.
- 비행기 쪽 구현 근거는 커밋 메시지(`3e00937b` "재검토 지적 수정", `d372057e`)와 탑승권 result.md의 통합 시험 결과뿐이다.

시험은 구현 대화가 직접 돌렸다(커밋 공동 작성자 Claude Opus 5.6). 나는 문서와 diff만 읽었고 시험·빌드는 실행하지 않았다.

### 릴리스를 막는 근거

- 없음

### 남은 문제와 미확인

- result.md 남은 것: "VoiceOver를 켜고 듣는 확인과 실제 직원 사진의 선명도는 확인하지 못했다." (AC-3.5, AC-3.6의 실제 확인 미실행)
- result.md 남은 것: "서버의 HEJO 플러그인을 함께 올려야 단계 문구, 내 답 필요, 멈춤이 보인다. 기다리는 직원을 싣지 않는 예전 서버에서는 탑승권 없이 접힌 줄로 보인다."
- result.md 남은 것: "SwiftUI가 `TimelineView`의 내용을 메인이 아닌 스레드에서 불러 시험 프로세스가 한 번 멈췄다. 시험의 클로저는 어느 스레드에서 불려도 되게 고쳤다. 앱의 같은 모양 화면으로는 여러 조건에서 재현되지 않았고, 앱이 이렇게 멈춘 기록도 없다."
- result.md 남은 것: "`57b6e41f`의 앱 전체 시험에서 `MessageFollowScrollTests`의 한 시험이 실패했다(컴퓨터 부하 약 40). 그 묶음만 다섯 번, 전체를 세 번 다시 돌리는 동안 되풀이되지 않았다."
- result.md 남은 것: 비행기 쪽 `workingCardHasAStillGreenBorder`가 가끔 실패해 색 비교를 "두 단계까지 같다고 보게 고쳤다"(d4c4deb1). 시험 허용 오차를 넓힌 것이다.
- result.md CPU 기록(디버그 빌드): "움직이는 카드 하나만 띄우면 46~110%로 들쭉날쭉했고". 릴리스 빌드 수치는 기록 없음(미확인).
- head-wait-flight에는 구현 결과 문서(result.md·verdict.md·impl-report.md)가 없다. handoff.md 6절 '실제 앱 확인'(창을 가렸을 때 CPU, 기다리는 줄 5개 스크롤)을 했는지는 문서로 확인되지 않는다(미확인).
- head-wait-flight plan-review.md: 1회차 뒤 계획 변경에 대해 "바뀐 계획은 다시 검증받는다"고 적었지만 재검증(2회차) 기록이 없다.
- head-voice-ticket handoff.md 8절 남은 위험: 위임 줄은 헤드의 답이 끝날 때 처음 온다. 재시작 뒤 이어진 답과 백그라운드 후속 답의 단계·내 답 필요는 탑승권에 나오지 않는다. 실패는 보고가 끝날 때까지만 빨강이다. 탑승권 위쪽을 읽는 중에 접히면 읽던 자리가 움직일 수 있다(1명 18pt, 3명 44pt, 5명 106pt).
- head-voice-ticket plan-review.md 7절 남은 위험: 결과 도착과 멈춤은 보고 전달이 줄 서거나 실행되는 동안에만 보인다. 건너뛴 위임은 결과 도착 없이 바로 접힌다.
- head-wait-flight handoff.md 8절 남은 위험: 맡기는 순간의 이륙 표시(활주로)는 지금처럼 난다. 프로젝트 칸 높이가 63에서 72로 커진다. 이벤트를 놓친 채 다시 연결되면 착륙 장면 없이 비행기만 내려갈 수 있다. 헤드가 다른 프로젝트에 맡긴 주제가 일반 프로젝트에 있으면 주제 줄은 BOARDING이어도 프로젝트 칸은 서버 상태 그대로다.
- head-wait-flight plan-review.md 4절 남은 위험: 새 플러그인에 옛 앱을 붙이면 목록을 다시 불러올 때까지 ACTIVE·DONE 개수와 목록이 어긋날 수 있다(자료는 상하지 않음).
- 계약 문서의 예시 총수 문구가 갱신되지 않았다. flight handoff 2절은 "14절 목록과 15절 기록의 파일 수를 맞춘다(전체 490 → 492)"라고 했지만, docs/api-contract.md 2388행(2026-12-23 기록)은 여전히 "모두 490개(`hermes/` 66, `plugin/` 424, ... http 예시 408개·이벤트 예시 15개)"이고 새 기록 두 줄에는 합계가 없다. 시험 코드의 고정값은 426·409·16이다.
- 브랜치 기준점은 162eb785(0.8.13)로 현재 origin/main(23c24826)보다 한 커밋 뒤다. 기록된 시험은 이 기준 위에서 돈 것이고 최신 origin/main과 합친 상태의 시험 기록은 없다. origin/main의 그 커밋은 AGENTS.md, plugin/README.md, scripts/plugin-tests/*, scripts/test-plugin.sh만 바꿔 이 브랜치와 겹치는 파일이 없다.
- 사용자 결정 대기 항목: 두 handoff.md 10절 모두 화면·계약을 '사용자 확인(2026-12-24)'으로 적었고 대기 중인 결정은 문서에 없다. 푸시·릴리스는 두 문서의 '하지 않는 것'에 들어 있다(원격 origin/hejo/head-voice-ticket은 HEAD와 같은 48bae025를 가리킨다).

### 계약 변경

- 0.3절: '이벤트 변형 예시(기다리는 직원)' 항목 추가 — plugin/event-topic-updated-waiting.json은 event 종류이고 14절 목록에 오르되 events.sse에는 넣지 않는다.
- 4절 경로 표 `GET /topics/{topic_id}`: 설명에 '기다리는 직원' 추가, 예시 목록에 plugin/topics-get-waiting.json 추가.
- 5절 Member: 항상 있는 키 `reply_count int` 추가(done 전달이 만든 서로 다른 답 메시지 수, steer는 한 번만, 지워진 주제 제외, 저장하지 않고 계산, 전용 이벤트 없음, 키 없는 옛 응답은 0).
- 5절 Topic: 선택 필드 `waiting_on? WaitingOn[]` 추가(없으면 키 생략, null·빈 배열 금지).
- 5절 새 리소스 WaitingOn: `delegation_id`, `profile`, `topic_id`(대상 주제), `state`(working·reporting·failed), 선택 `delivery_id? str`(대상 전달 id, dlv_…), 선택 `stopped? true`(대상 전달이 failed이고 error.code가 interrupted일 때만, state는 reporting). 항목이 없는 때·계산·클라이언트 규칙 포함.
- 6절 주제 목록 `filter`·`counts`: active에 '`waiting_on`이 있음' 추가, done에 '`waiting_on`이 없음' 추가. `live`와 `waiting_on` 판정은 보관 여부를 보지 않는다.
- 6절 위임과 자동 보고: '기다리는 표시' 항목 추가(알림 시점: 맡긴 직후, 대상 끝, 보고 끝, 건너뜀, 대상 프로젝트 삭제, 시작 복구. 값이 같으면 내지 않음).
- 8절 파생 규칙: '개발 결정 대기의 상태 단어(클라이언트 규칙)'를 '맡긴 일이 있는 주제의 상태 단어(클라이언트 규칙)'로 교체 — 6단계 우선순위((1) 보관 → (2) dev_link.attention이면 PAGING → (3) HOLDING·PAGING 그대로 → (4) waiting_on failed 또는 dev delayed면 DELAYED → (5) waiting_on 또는 live면 BOARDING → (6) status), 맡긴 글의 대기 항목이 있으면 PAGING.
- 11.3절 `topic.updated`: 나가는 값 목록에 `waiting_on` 추가, `waiting_on`만 바뀐 것은 reason "status"·takeoff false(11.4절 12·14번 참조).
- 11.4절: 새 14번 '헤드가 맡긴 일' 추가 — (a) 맡김 (b) 대상 끝 (c) 보고 끝 (d) 대상 프로젝트 삭제의 이벤트 순서.
- 14절 예시 목록: plugin/event-topic-updated-waiting.json(event), plugin/topics-get-waiting.json(http) 두 줄 추가.
- 15절 기록: '헤드가 맡기고 기다리는 표시(2026-12-24 승인)', '기다리는 직원의 전달 번호와 멈춤(2026-12-24 승인)' 두 항목을 금융 변경 기록의 '저장.' 줄 뒤에 추가.
- 예시 새 파일 2개: docs/api-examples/plugin/topics-get-waiting.json(topic_example_32, proj_example_head, waiting_on 두 건: dlg_example_1 working / dlg_example_2 reporting + stopped), docs/api-examples/plugin/event-topic-updated-waiting.json(이벤트 id a1b2-204).
- 예시 변경 16개(Member에 `reply_count` 추가): customer-channel-delete-ok, customer-channel-put-ok, customer-channel-put-replay, lead-clear-ok, lead-set-ok, members-add-ok, members-remove-ok, projects-create-ok, projects-create-with-workspace, projects-get-customer-channel, projects-get-finance, projects-get-head, projects-get-ok, projects-list-ok, projects-update-ok, projects-update-workspace-ok.
- contract_version, 경로, 이벤트 종류, reason 값, 오류 코드는 그대로다(계약 15절 기록 문구). contract: 커밋은 01326997(기다리는 직원·답 수), b993db95(delivery_id·stopped) 둘이다.

### 저장 구조 변경

- 플러그인 DB 표·열·이관: 변경 없음. diff에 CREATE/ALTER TABLE·이관 코드가 없고, 계약 15절 기록도 "저장 표는 늘지 않는다"고 적었다. `waiting_on`과 `reply_count`는 응답을 만들 때 기존 행에서 계산한다.
- 새 읽기 질의만 추가: `MemoryStore.waiting_on(topic_ids)`(head_delegations와 deliveries 조인, plugin/hejo_app/head/memory_store.py), `Views._reply_counts(project_id)`(deliveries 집계, plugin/hejo_app/views.py).
- 기존 저장 값의 모양 차이 한 곳: `Announcer._snapshot`이 기다림이 있을 때만 `waiting_on` 키를 스냅숏에 넣는다. 비어 있으면 키를 두지 않아 옛 저장값과 같다(플러그인을 올린 뒤 모든 주제에 알림이 쏟아지지 않게 하려는 것, announce.py 주석).
- UserDefaults 키: 추가·변경 없음(diff의 추가 줄에 UserDefaults/AppStorage 없음). 비행 기억(WaitingFlightStore), 탑승권 상태(DelegationTickets), 단계 기록장, 안 읽은 답 작성자는 모두 앱 메모리에만 둔다(voice-ticket plan-review.md 3절 "디스크·UserDefaults·로그에 쓰지 않는다").
- 키체인: 새 항목 없음. `TerminalDependencies.agentPhotos: AgentPhotoStore?` 주입 자리가 생겼다(없으면 기존 공용 저장소, 시험은 메모리 저장소).
- `AvatarPalette.largestSize` 28 → 42: 직원 사진을 줄여 두는 기준 크기가 커졌다(주석 "직원 사진은 이 크기의 2배 화소로 줄여 둔다"). 이미 저장된 사진을 다시 만드는지는 미확인이며, result.md도 실제 사진 선명도를 확인하지 못했다고 적었다.
- 설치 스크립트(scripts/hermes): 변경 없음. scripts 아래에서는 scripts/check-examples.py만 바뀌었다(WaitingOn 모양 검사와 Member.reply_count 필수 검사 추가).

### 기록된 시험

- 앱 전체 `bash scripts/test-app.sh`(서버), 변경본 d4c4deb1: 통과 3417 (result.md)
- 플러그인 전체(시험용 컴퓨터), 변경본 498fb6e3: 통과 7020, 실패 0, 건너뜀 94 (result.md)
- HejoCore 전체(시험용 컴퓨터), 변경본 498fb6e3: 통과 479 (result.md)
- 계약 예시 `python3 -I scripts/check-examples.py`, 변경본 498fb6e3: 492개 통과 (result.md)
- 개인정보 검사 `bash scripts/check-private.sh`와 `--history`, result.md를 넣은 커밋 기준: 통과 (result.md)
- result.md: "플러그인·HejoCore·계약 예시는 `498fb6e3` 뒤로 바뀌지 않았다." — git diff 498fb6e3..HEAD로 plugin, apps/macos/HejoCore, docs/api-contract.md, docs/api-examples, scripts에 변경이 없음을 확인했다. d4c4deb1 뒤의 변경은 result.md 하나뿐이다.
- 실제 화면 확인(57b6e41f): 임시 HERMES_HOME의 실제 플러그인(Hermes만 가짜)에 실제 터미널 창을 붙여 밝은·어두운 화면에서 맡김, 단계 문구, 결과 도착, 보고 뒤 접힘, 세 명, 허락 대기, 실패를 확인 (result.md)
- 재실행 기록: MessageFollowScrollTests 한 건이 57b6e41f 전체 시험에서 한 번 실패, 그 묶음 5회·전체 3회 재실행에서는 재현되지 않음 (result.md)
- head-wait-flight 단독 시험 결과: 문서 기록 없음
- 최신 origin/main(23c24826)과 합친 상태의 시험: 기록 없음. 이번 조사에서도 시험은 실행하지 않았다.

### CHANGELOG에 더한 줄

- - 일이 진행 중인 주제 줄을 비행기가 돈다. 여객기, 제트기, 초음속기 가운데 하나가 일마다 무작위로 정해지고, 작업 중은 초록, 내 답 필요는 호박, 결과 도착은 파랑, 실패는 빨강으로 움직임과 색이 바뀐다. 제목 아래를 흐르던 초록 선을 대신한다.
- - 헤드가 다른 직원이나 AI 개발실에 일을 맡기고 기다리는 동안 그 주제는 BOARDING으로 ACTIVE 목록에 남고, 제목 옆에 맡은 직원의 사진이 보인다. 결과가 오면 비행기가 내려앉고, 실패하면 연기를 내며 되돌아온다.
- - 왼쪽 프로젝트 칸에 직원 사진을 크게 겹쳐 보인다. 처음에는 이름순이고, 답이 쌓이면 가장 많이 답한 직원이 맨 앞에 온다. 일하는 직원의 사진에는 고리가 돌고, 새 답이 오면 고리가 닫히며 칸에 파란 빛이 지나간다.
- - 작업 중인 직원 카드의 도는 빛을 움직이지 않는 초록 테두리로 바꿔 움직이는 표시가 겹치지 않게 했다.
- - 헤드가 직원에게 일을 맡기면 채팅의 그 답 아래에 직원 사진이 든 작은 탑승권이 뜬다. 직원이 지금 하는 일을 "웹에서 찾고 있어요"처럼 말하고, 결과가 오거나 막히면 오른쪽 조각이 뒤집혀 알린다. 여러 명에게 맡겨도 한 줄이며, 보고가 끝나면 얇은 줄로 접힌다.
- - 기다리는 직원 표시와 답 수에 따른 순서, 탑승권의 단계 문구와 내 답 필요·멈춤 표시는 서버의 HEJO 플러그인도 함께 올려야 보인다.

### 충돌 파일 의도

#### `plugin/hejo_app/head/__init__.py`

두 곳을 더했다. (1) `Head` 클래스의 `finished()`와 `wake_text()` 사이에 새 메서드 `waiting_origins(delivery_id) -> list[str]`: 그 전달을 대상이나 보고로 가진 위임의 원래 주제 id를 돌려주고, 예외는 삼키고 빈 목록을 낸다. `engine._finish`가 `head.finished()` 바로 뒤에 이 메서드로 원래 주제의 `announcer.topic`을 부른다. (2) `HeadDesk._send` 끝, `if created: svc.announcer.topic(topic_id)` 뒤이자 `svc.engine.schedule_after_send(...)` 앞에 `if topic_id != request.origin_topic_id: svc.announcer.topic(request.origin_topic_id)` 두 줄. 병합할 때 양쪽을 모두 남기고, (2)는 순서를 지켜야 한다: 대상 주제 created 알림 → 원래 주제 알림 → schedule_after_send(계약 11.4절 14번 (a)). 자기 주제에 맡긴 경우를 빼는 조건문도 남긴다. 다른 브랜치가 `_send`의 커밋 뒤 구간에 줄을 더했다면 원래 주제 알림이 트랜잭션 밖(커밋 뒤)이면서 schedule_after_send 앞에 있게 한다.

#### `apps/macos/HejoCore/Tests/HejoCoreTests/ContractExampleTests.swift`

(1) `baseCases` 사전에 `"topics-get-waiting.json": .plugin { .model(try await $0.topic(id: "topic_example_32")) }` 한 줄(topics-get-dev 다음). (2) `eventVariantExampleFiles`에 `("topic.updated", "event-topic-updated-waiting.json")` 한 줄. (3) 고정 개수: `pluginHTTPExamples`의 400 → 401(시험 이름 포함), `pluginFolderIsFullyCovered`의 onDisk 424 → 426·event- 접두 15 → 16·pluginCases 400 → 401(이름의 'HTTP 408 + 이벤트 15'도 409·16으로), `eventExamplesDecodeAndReencode`의 변형 5 → 6·checked 15 → 16. 병합 규칙: 목록·사전의 줄은 양쪽 모두 남긴다. 숫자는 한쪽을 고르지 말고 기준값에 각 브랜치의 증가분을 더한다(이 브랜치 몫: plugin 파일 +2, http 사례 +1, 이벤트 변형 +1). 시험 이름 안의 숫자도 같이 맞춘다.

#### `docs/api-contract.md`

바꾼 곳: 0.3절 변형 예시 항목 1줄 추가, 4절 경로 표 `GET /topics/{topic_id}` 행 수정, 5절 Member 줄(reply_count)과 Topic 줄(waiting_on) 수정 및 Topic과 DevLink 사이에 새 WaitingOn 블록, 6절 주제 목록 filter·counts 줄과 live 줄 수정, 6절 위임과 자동 보고에 '기다리는 표시' 항목(허락·질문 항목 뒤), 8절 '개발 결정 대기의 상태 단어' 항목을 '맡긴 일이 있는 주제의 상태 단어'로 교체, 11.3절 topic.updated 줄 수정, 11.4절 새 14번, 14절 표 2행, 15절 기록 2항목. 병합 규칙: (1) 11.4절 번호가 공유 자원이다. 다른 브랜치도 14번을 더했다면 번호를 다시 매기고 이 브랜치의 '11.4절 14번'·'12·14번' 참조(6절 기다리는 표시, 11.3절, plugin/hejo_app/head/__init__.py 주석)를 함께 고친다. (2) 5절 Member·Topic, 6절 filter, 8절 상태 단어, 11.3절 topic.updated는 각각 한 줄짜리 긴 문단이라 다른 브랜치가 같은 줄에 필드를 더했으면 양쪽 필드와 규칙을 한 줄에 합친다. (3) 8절 항목은 제목과 내용 전체를 바꿨으므로 옛 '개발 결정 대기' 문구를 고친 브랜치가 있으면 그 뜻을 6단계 순서 안에 다시 넣는다. (4) 14절 표는 파일 이름순 자리를 지킨다. (5) 15절 기록은 양쪽 항목을 모두 남기고, 예시 총수 문구(현재 2388행 '490개 / 424 / 408 / 15')는 통합 뒤 실제 수로 다시 센다.

#### `plugin/tests/test_contract_examples.py`

(1) 고정 개수 `EXPECTED_HTTP_EXAMPLES` 408 → 409(위 설명 주석 한 줄 추가), `EXPECTED_EVENT_EXAMPLES` 15 → 16(주석의 변형 5 → 6). (2) `_prepare()`의 elif 사슬에 `topics-get-waiting.json` 분기. (3) 새 도우미 `_prepare_waiting_topic(env, topic)`(`_prepare_dev_topic` 뒤): 관제실 주제와 실제 위임 두 건을 넣고 id를 예시 값으로 맞춘다. dlv_example_wait*, msg_example_wait*, tsess_example_wait*, topic_example_33(편명 133)을 쓴다. (4) `replay()`에 topics-get-waiting.json의 값 비교(updated_at 제외). (5) 새 시험 `test_waiting_topic_example_replays_with_its_waiting_on`, `test_waiting_topic_updated_event_matches_example`(dev 주제 이벤트 시험 뒤, SSE 시나리오 시험 앞). 병합 규칙: 분기·도우미·시험은 양쪽 모두 남긴다. 개수는 기준값에 증가분을 더한다(이 브랜치 http +1, 이벤트 +1). 다른 브랜치의 시드가 topic_example_32·33, 편명 133, proj_example_head를 쓰지 않는지 확인한다. Member가 든 응답을 재생하는 다른 브랜치의 새 예시에는 `reply_count`가 있어야 키 집합 비교(shape_diff)를 통과한다.

#### `apps/macos/HejoApp/Sources/HejoApp/Terminal/Model/TerminalModel.swift`

바꾼 곳과 의도: (1) 저장 속성 — `topics`, `arrivalTopics`, `fallbackTopic`에 `didSet { syncTickets() }`, `pending.didSet` 맨 앞에 `if pending.items != oldValue.items { syncTickets() }`, `selectedTopicID.didSet` 끝에 `syncTickets()`. 새 속성 `waitingFlights`, `waitingFlightsStale`, `tickets`, `topicDuringReload`. (2) 새 메서드 `unreadAuthors(projectID:)`, `latestAnswerSeq(topicID:)`, `waitingEntry(_:)`, `ticketHolders(links:headTopicID:)`, `ticketMessageIDs(_:)`, private `syncTickets()`·`readTicketSteps(_:)`, 계산 속성 `agentPhotos`. (3) `stopSession`에 `tickets.reset()`과 `topicDuringReload = nil`. (4) 연결 시작부: 서버가 바뀌면 `waitingFlights.forgetAll()`, 그리고 `waitingFlightsStale = true`. (5) 주제 목록 상태 반영부: 읽기가 끝난 세대에서 `topicDuringReload`를 `state.items`에 다시 넣고 `loader.replace`, 목록에 있는 주제로 `fallbackTopic` 갱신, stale이면 `waitingFlights.keep(only:)`. (6) `selectTopic`의 단건 응답은 `fallbackTopic == nil`일 때만 넣는다. (7) `reloadAll`: stale 표시, 끝에 connectionID 확인 뒤 `readTicketSteps(tickets.watched)`. (8) `handle`: `.topicUpdated`에 `waitingFlights.refresh`, `topicDuringReload` 갱신, `if fallbackTopic?.id == …`를 `if selectedTopicID == data.topic.id { fallbackTopic = …; 읽는 중이면 기억 / 아니면 loader.replace }`로 교체. `.messageCreated`에 `tickets.seed`. `.messageActivity`에 `tickets.apply`. `.messageCompleted`에 `tickets.seed`를 넣고 조건의 `!quiet`를 빼 `replyReads.observe(..., quiet: quiet)`로 넘긴다. (9) 주제 삭제 관찰에 `waitingFlights.forget(id)`. 병합 규칙: 모두 덧붙임이라 양쪽을 남기되 세 가지를 지킨다. 첫째, `.topicUpdated` 안의 순서는 waitingFlights.refresh → reconcileArrival → takeoff·runway → topicDuringReload 갱신 → topicsLoader.apply → 고른 주제면 fallbackTopic과 다시 넣기 → refreshProject다(늦은 응답이 끝난 탑승권을 되살리는 문제를 498fb6e3에서 고친 부분). 둘째, `.messageCompleted`의 `!quiet` 제거를 되돌리지 않는다. 통화 중 답도 '끝난 답'으로 기록돼야 착륙 판정이 맞고(VoiceWiringTests에 확인 줄), 안 읽음은 observe 안에서 quiet로 막는다. 셋째, `selectedTopic`·`pending`·`topics`·`fallbackTopic`·`arrivalTopics`에 다른 브랜치가 didSet을 더했으면 한 didSet 안에 합친다. plan-review 3절에 따라 `tickets`에는 `@ObservationIgnored`를 붙이지 않는다.

#### `apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatView.swift`

(1) `ChatBoardingPass`: 글자판 `FlapTiles`와 `header`의 `status:`가 `topic.status` 대신 새 private 계산 속성 `shownStatus`(= `TopicWaiting.status(for:hasPending:)`)를 쓴다. 맡기고 기다리는 동안 채팅 머리도 주제 줄과 같은 상태를 보이게 한다(flight AC-3.10). (2) `MessageList`의 `growth` 문자열 맨 끝에 `+ model.ticketMessageIDs(state.items).joined(separator: "|")`. 탑승권이 나타나거나 접힐 때 맨 아래를 따라가는 신호다(voice-ticket plan-review 2절). (3) `MessageRow`의 `DelegationLinksView(...)` 호출에 `headTopicID: message.topicID` 인자 추가. `topicID: light ? "" : message.topicID`는 그대로다. 병합 규칙: `growth`에 다른 브랜치도 항을 더했으면 모든 항을 남긴다(이 브랜치 항은 `devRoom?.growthMark` 뒤에 붙였다). 머리 상태 계산은 ChatView에 직접 쓰지 말고 `TopicWaiting`에 둔다. flight handoff 6절이 `DevFlipTests` 제약(ChatView의 `.devLink` 두 번, `.departed`·`link.status` 금지)을 지키라고 했다. 라이트 창에서 `topicID`가 빈 값이어도 `headTopicID`는 넘겨야 탑승권 상태가 나온다.

#### `apps/macos/HejoApp/Tests/HejoAppTests/Terminal/LightAppearanceTests.swift`

`TerminalWindowController(dependencies: TerminalDependencies(...))`를 만드는 두 곳에 `.memoryPhotos()`를 붙였다(Tests/.../Terminal/Support/MemoryPhotos.swift의 새 도우미). 주제 줄과 프로젝트 칸이 직원 사진을 그리게 되어, 창을 띄우는 시험이 실제 키체인을 읽지 않게 하려는 것이다. 병합 규칙: 다른 브랜치가 같은 줄의 다른 인자를 바꿨으면 그 변경을 살린 채 `TerminalDependencies(...)` 값 뒤에 `.memoryPhotos()`를 유지한다. 다른 브랜치가 이 파일이나 다른 파일에 새로 더한 창 생성 시험에도 같은 호출을 붙인다.

#### `apps/macos/HejoApp/Tests/HejoAppTests/Window/PetOpenTimingTests.swift`

한 줄: `TerminalWindowController(dependencies: dependencies, ...)`를 `dependencies.memoryPhotos()`로 바꿨다. 의도와 병합 규칙은 LightAppearanceTests.swift와 같다(실제 키체인 접근 차단, 다른 인자 변경과 함께 유지).

### 뜻이 부딪힐 수 있는 곳

- 예시 고정 개수가 여러 곳에 흩어져 있다: plugin/tests/test_contract_examples.py(EXPECTED_HTTP_EXAMPLES 409, EXPECTED_EVENT_EXAMPLES 16), ContractExampleTests.swift(401·426·16·변형 6), result.md의 check-examples 492개. 예시를 더하는 다른 브랜치와 합칠 때는 한쪽 값을 고르지 말고 합산한다.
- 계약 11.4절 번호 14번, 0.3절 변형 예시 목록, 14절 표, 15절 기록 끝자리는 다른 계약 변경 브랜치와 같은 자리를 쓴다. 번호가 바뀌면 '11.4절 14번' 참조(계약 6절·11.3절, head/__init__.py 주석)도 고친다.
- `Member.reply_count`가 항상 있는 키가 됐다. scripts/check-examples.py의 `check_member_reply_count`는 `profile`과 `joined_at`이 있는 모든 객체에 이 키를 요구한다. 다른 브랜치가 더한 예시에 Member가 있으면 `reply_count`를 넣어야 검사기와 예시 재생이 통과한다.
- 플러그인 `Views.member(row, reply_count)`가 인자 하나를 더 받는다(현재 호출은 `Views.project` 한 곳). `Views.topic(row, project, state, waiting)`도 인자가 늘었다. 다른 브랜치가 `views.member(`를 직접 부르면 깨진다.
- 예시가 쓰는 공유 id: topic_example_32, topic_example_33(시드 편명 133, 제목 '행사 사진 고르기'), proj_example_head, 이벤트 id a1b2-204, dlg_example_1·2, dlv_example_wait*·msg_example_wait*·tsess_example_wait*. 다른 브랜치의 새 예시·시드와 겹치는지 확인한다.
- HejoCore 공용 타입의 뜻이 바뀌었다. `Topic.boardStatus`가 DevLink.swift에서 WaitingOn.swift로 옮겨지며 6단계 규칙이 됐다(개발 짝이 진행 중이면 DEPARTED 대신 BOARDING, DevLinkTests·DevPassHeaderTests 기대값 변경). `TopicFilter.includes`는 `hasOpenWork`를 쓰고, `PageLoader<Topic>.apply`의 개수 계산이 다시 쓰였다(보관된 주제의 이벤트는 개수를 바꾸지 않음). boardStatus·필터·counts를 건드린 다른 브랜치와 뜻을 맞춘다.
- `Topic.init`에 `waitingOn`, `Member.init`에 `replyCount`가 맨 끝 기본값 인자로 더해졌다. 다른 브랜치가 같은 초기화에 인자를 더했다면 순서를 정리한다. Topic 인코딩은 `waiting_on`만 비면 키를 생략한다(나머지는 null 유지).
- Components.swift에서 `RunLine`과 `OrbitBorder`를 지웠고, WaitingRowTests `oldMovingLinesAreGone`이 CenterView.swift에 이 이름이 없는지 본다. 이 두 부품을 쓰는 다른 브랜치는 빌드가 깨지거나 이 시험에 걸린다.
- 프로젝트 칸(GateBox) 높이가 72로 바뀌었고 ControlRoomLayoutTests가 `row == 72`를 고정한다. GatesView는 큰 폭으로 다시 쓰였다(+357줄). plan-review 3절이 GatesView.swift와 CenterView.swift에 그대로 두라고 한 글자들(`ForEach(model.visibleProjects)`, `DashedButton(title: DashedButton.newTopicTitle)` 등)을 다른 시험이 소스에서 찾는다. 왼쪽 열 배치를 바꾸는 다른 브랜치와 화면 배치가 부딪힐 수 있다.
- `AvatarPalette.largestSize` 28 → 42. plan-review에 따르면 AgentAvatarStoreTests가 소스에 적힌 아바타 크기가 이 값 이하인지 본다. 다른 브랜치가 이 상수나 아바타 크기를 바꿨다면 큰 값을 유지한다(프로젝트 칸 42pt, 탑승권 40pt 사진).
- 시험 기반 변경: `TerminalDependencies.agentPhotos` 추가, `TerminalHarness.make`의 `address`가 `@escaping @autoclosure @Sendable () -> String`으로 바뀜, 하네스가 `.memoryPhotos()`를 기본으로 붙임, 새 지원 파일 MemoryPhotos.swift·CoverableWindow.swift·VoiceTicket/TimelineTicks.swift. 다른 브랜치의 새 창 시험과 `address:`에 변수를 넘기는 호출을 확인한다. 이 브랜치는 SettingsEscapeTests, VaultApprovalTests, TopicDeleteMenuTests, ControlRoomLayoutTests, CenterMinimumWidthTests에도 사진 저장소 주입을 더했다.
- `.messageCompleted` 처리에서 `!quiet` 조건을 빼고 `ReplyReadTracker.observe(_:projectID:quiet:)`로 옮겼다. 음성 통화(quiet) 흐름이나 안 읽음 표시를 고친 브랜치와 같은 상태(replyReads)를 함께 쓴다. 통화 중 답은 안 읽음으로 남기지 않되 `latestAnswerSeq`에는 반영돼야 한다.
- 채팅 `growth` 신호와 `DelegationLinksView`를 함께 쓰는 브랜치(채팅 정리, 맨 아래로 가기, 답 글자 부드럽게 등)와는 글자 충돌이 없어도 스크롤 따라가기 동작이 겹친다. `DelegationLinksView`의 옛 노란 줄 모양은 없어졌고(ClosedDelegationRow·VoiceTicketCard로 교체) 줄 간격이 4 → 5다. 식별자 `chat.delegation.link`와 `label(for:displayName:)` 문구는 유지된다.
- Announcer의 `topic.updated` reason 판정에 `waiting_on` 비교가 들어갔다(`status`로 분류). 같은 elif 사슬이나 스냅숏 키를 고친 브랜치와 합칠 때 '비어 있으면 키를 두지 않는다'는 규칙을 지켜야 플러그인을 올린 직후 알림이 쏟아지지 않는다.
- `runtime.head_catch_up`은 복구 전에 열린 위임의 원래 주제를 모으고 복구 뒤 알린다. `service.delete_project`는 트랜잭션 안에서 기다리던 원래 주제를 모으고 커밋 뒤 알린다(dev_announce 알림 다음). `engine._finish`는 `head.finished()` 뒤에 `waiting_origins`로 알린다. 같은 함수에 다른 브랜치가 커밋 뒤 알림을 더했으면 순서를 계약 11.4절과 대조한다.
- 설정 화면 문구가 바뀌었다: "켜면 활주로·회전 빛·펫의 움직임이 멈춰요." → "켜면 활주로·비행기·펫의 움직임이 멈춰요."(GeneralTabView). 이 문장을 찾는 시험이나 설정 화면을 옮긴 브랜치가 있으면 새 문구로 맞춘다.
- CHANGELOG.md [Unreleased] 맨 위에 여섯 줄을 넣었다. 다른 브랜치의 줄과 글자 충돌이 나면 모두 남긴다. 마지막 줄(플러그인도 함께 올려야 보인다)은 릴리스 때 서버 플러그인 게시와 게이트웨이 재시작이 같이 가야 한다는 뜻이다.
- 이 브랜치는 hejo/head-wait-flight(3e00937b)와 hejo/hvt-p1·l1·s1·v1을 모두 포함한다(merge 커밋 a2378d76, 5f54f29a, c739c607, 34a1a10a, 72307698). 통합할 때 이 브랜치 하나만 합치면 되고 위 갈래를 따로 합치지 않는다.
- origin/main과의 글자 충돌 여부는 `git merge-tree --write-tree`로 확인했고 충돌 없이 트리가 만들어졌다. 이 명령은 참조·색인·작업 폴더를 바꾸지 않지만 객체 저장소에 참조되지 않는 트리 객체를 남긴다. 조사 제한(읽기 전용)에 비춰 알려 둔다.

