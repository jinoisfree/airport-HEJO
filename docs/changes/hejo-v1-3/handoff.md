# hejo-v1-3 인계서: 채팅 진행 표시 정리와 직원 이름 강조

보완 1 (2026-12-12, 계획 검증 1회차 지적 5건 수용: 8절 시험을 실제로 그린 결과로 확인하게 고치고 AC-04 시험과 명령별 작업 폴더를 더했다). 보완 2 (2026-12-12, 2회차 지적 2건 수용: 상태별 문구 확인과 실제 `MessageRow` 머리줄 관측을 더했다). 처분은 [plan-review.md](plan-review.md).

- 작업 ID: hejo-v1-3. 진행 방식: 병렬개발(현재 대화 위임). 작성일 2026-12-12. 상태: 사용자 승인(11번).
- base_commit: 이 인계서를 담은 `docs:` 커밋(브랜치 `hejo/v1`, 그 부모는 `8e1f357a459769e0df3f512bb48c6d7512eccc45`). 시작할 때 `git rev-parse HEAD`와 `git status --short`를 기록한다.
- 위험도: **일반**. 화면 표시만 바꾸고 계약·저장 자료·권한은 건드리지 않지만, 말풍선을 그릴지 말지의 조건이 바뀌어 실패·중단된 답의 상태 글이 사라질 수 있는 실패 조건이 있다. 경미 경로의 사전 위임 근거가 프로젝트 설정에 없어 일반으로 둔다.
- 필요한 증거 수준: **2**(앱 단위 시험과 호스팅 뷰 시험). 실제 창 모습은 설치 뒤 사용자가 눈으로 확인할 수 있으나 완료 조건은 아니다.
- 변경 성격: 의미 변경(화면 표시). 비교 방법은 8절 시험.
- 사전 별도 검토: 하지 않는다. 외부 계약이 없고 되돌리기가 쉽다(커밋 하나 되돌림).

## 1. 공식 문서

- 조작 목록 [docs/changes/hejo-v1/controls.md](../hejo-v1/controls.md) H4 행(작업 줄). 이 행의 글은 아바타를 언급하지 않아 고치지 않는다.
- 확정 시안 `design-drafts/hejo-mockup-v23.html`은 고치지 않는다(AGENTS.md). 이번 변경은 사용자 요청에 따른 앱 화면의 차이다.
- 계약(`docs/api-contract.md`)은 바뀌지 않는다.

## 2. 요구와 수락 기준

사용자 요청(2026-12-12): 답변을 준비하는 동안 위에 보이는 작은 빈 말풍선을 없앤다. '생각 중' 줄에 붙는 작은 직원 그림을 없앤다. 채팅의 직원 사진을 조금 키우고 직원 이름을 흰색으로 또렷하게 보이게 한다.

### REQ-HV13-01 답 글이 오기 전에는 빈 말풍선을 그리지 않는다 (갈래 A)

- AC-01 [정상] 직원 메시지가 `state == .streaming`이고 보일 글(`CustomerCardRules.fallbackText(for:)`)이 비어 있으면 글 말풍선을 그리지 않는다. 머리줄(사진·이름·시각)과 작업 줄은 그대로 보인다.
- AC-02 [정상] 같은 메시지에 글이 한 글자라도 생기면 말풍선을 그린다.
- AC-03 [경계·실패] `streaming`이 아닌 상태(`completed`·`failed`·`cancelled`)는 글이 비어 있어도 지금처럼 말풍선을 그린다. 실패·중단 글(`답하지 못했어요…`, `중단됨`)이 사라지면 안 된다.
- AC-04 [경계] 고객 카드로 그려지는 메시지(`CustomerCardRules.layout(for:)`이 값을 주는 경우)와 사용자 메시지는 바뀌지 않는다.

### REQ-HV13-02 작업 줄에 직원 그림을 두지 않는다 (갈래 B)

- AC-05 [정상] 작업 줄(`WorkLine`)의 현재 줄은 글과 경과 초만 보인다. `ActivityViews.swift`에 `AvatarView` 사용이 남지 않는다.
- AC-06 [정상] 현재 줄 글의 왼쪽 들여쓰기: 그 위에 지나간 단계 줄이나 '이전 N단계' 줄이 하나라도 보이면 20pt(지나간 단계 글과 같은 자리), 하나도 없으면 0pt.
- AC-07 [경계] 작업 줄에는 여전히 중지 버튼이 없고, 한 줄일 때 높이는 30pt 미만이다(기존 `h4_workLineHasNoStopButton`, `WorkLineTests`가 고치지 않은 채 통과).

### REQ-HV13-03 직원 사진을 키우고 이름을 또렷하게 한다 (갈래 A)

- AC-08 [정상] 채팅 직원 메시지 머리줄의 사진 지름은 22pt다(지금 18pt).
- AC-09 [정상] 이름은 `palette.cardInk` 색(다크 테마 `0xE4E6EB`, 라이트 테마 `0x171717`), 12pt 세미볼드다. 시각(` · 17:29`)은 지금처럼 `palette.cardSubtle` 11pt다. 고정 흰색을 쓰지 않는 이유는 라이트 테마의 밝은 바탕에서 이름이 보이지 않게 되기 때문이다.

## 3. 반드시 유지할 것

- 작업 줄의 글·경과 초·반짝임·'동작 줄이기' 동작, 지나간 단계 줄(✓/✕ 14pt 칸 + 간격 6), 접근성 이름표(`workline.earlier`, `activity.toggle`).
- 말풍선 폭 규칙(`BubbleMetrics`, `.bubbleWidth`)과 `bubbleWidthProbe` 기록.
- 다른 화면의 `AvatarView` 사용(기본 22pt, 게이트·직원 관리 등)은 건드리지 않는다.
- `scripts/ui-smoke` H4 단정(작업 줄 글 `답변을 작성하고 있습니다` 보임, 중지 버튼 없음)은 그대로 성립해야 한다.

## 4. 변경 뒤 책임과 흐름

- 말풍선을 그릴지와 머리줄 치수는 새 순수 규칙 `AgentRowRules`(`Terminal/Logic/AgentRowRules.swift`)가 정하고 `MessageRow.agentRow`가 그 값을 쓴다.
- 작업 줄 들여쓰기는 `WorkLineMetrics`(`Terminal/Logic/ActivityText.swift`)가 정하고 `WorkLine`이 그 값을 쓴다. `WorkLine.stepIndent`는 `WorkLineMetrics`로 옮기고 뷰 쪽 상수는 지운다(같은 값을 두 곳에 두지 않는다).

시험이 부르는 이름(이 이름과 뜻만 고정하고 내부 구현은 자유):

```swift
enum AgentRowRules {
    static let avatarSize: CGFloat      // 22
    static let nameFontSize: CGFloat    // 12
    static let timeFontSize: CGFloat    // 11
    /// 직원 메시지의 글 말풍선을 그릴지. streaming이고 보일 글이 비었을 때만 false.
    static func showsTextBubble(for message: Message) -> Bool
    /// 말풍선 안 상태 글. failed는 "답하지 못했어요"(+ " · " + error.message), cancelled는 "중단됨", 그 밖은 nil.
    /// 지금 MessageRow.stateLine의 문구를 그대로 옮기고 뷰 쪽 것은 지운다.
    static func stateLine(for message: Message) -> String?
}

/// 직원 메시지 머리줄(사진 · 이름 · 시각). `ChatView.swift`에 두고 `MessageRow.agentRow`가 쓴다.
/// 사진과 글 사이 간격 6. 이름은 palette.cardInk 12pt 세미볼드, 시각은 `" · " + time`을 palette.cardSubtle 11pt로. time이 nil이면 시각 글이 없다.
struct AgentMessageHeader: View { init(profile: String, name: String, time: String?) }

extension WorkLineMetrics {
    static let stepIndent: CGFloat      // 20
    /// 현재 줄 글의 왼쪽 들여쓰기. 위에 줄이 있으면 stepIndent, 없으면 0.
    static func currentIndent(hasRowsAbove: Bool) -> CGFloat
}
```

대안과 기각 이유: (가) 빈 말풍선 대신 점 세 개 표시를 넣는다 — 사용자가 없애 달라고 했으므로 기각. (나) 작업 줄 현재 줄을 항상 20pt 들여쓴다 — 단계 줄이 없을 때 이유 없는 빈칸이 생겨 기각. (다) 이름을 고정 흰색으로 — 라이트 테마에서 안 보여 기각.

## 5. 기존 경로 판정

| 경로 | 판정 | 내용 |
| --- | --- | --- |
| `MessageRow.textBubble` | 유지 | 그리는 조건만 `AgentRowRules.showsTextBubble`로 건다 |
| `MessageRow.stateLine` | 통합 | 문구를 `AgentRowRules.stateLine(for:)`로 옮기고 뷰 쪽 것은 지운다(문구는 그대로) |
| `MessageRow.agentRow` 머리줄(`AvatarView(size: 18)` + 한 `Text`) | 교체 | 사진 22pt, 이름·시각을 글 둘로 나눠 색·크기를 따로 준다 |
| `WorkLine.current`의 `AvatarView(size: 14)` | 제거 | 쓰는 곳이 이 한 줄뿐이다. `WorkLine`의 `name` 인자는 접근성·호출부 변경을 피하려 그대로 둔다(쓰이지 않게 되면 지우고 호출부·시험도 함께 고친다. 갈래 B가 `ChatView.swift`를 고칠 수 없으므로 **인자는 남긴다**) |
| `WorkLine.stepIndent` | 통합 | `WorkLineMetrics.stepIndent`로 옮긴다 |

## 6. 위험과 실패 조건

- 실패·중단된 빈 답의 상태 글이 사라지는 것(AC-03이 막는다).
- 말풍선이 없는 행에서 `ClearedStamp` 겹침: 진행 중인 답은 `cleared`가 아니므로 영향 없다.
- 복구: 이 작업의 커밋을 되돌리면 된다. 저장 자료 변화가 없다.

## 8. 수락 시험

코드 미작성(구현 담당이 아래 명세대로 쓴다. 기대값의 소유는 계획 담당이다). 시험은 임시 환경에서만 돈다.

공통 방법: 행은 `ChatBubbleWidthTests.renderedBubble`과 같은 방식(`MessageRow` + 좌우 여백 20 + `BubbleWidthProbe`, `ViewProbe.host`, 채팅 폭 600)으로 그린다. 높이는 `ViewProbe.fittingHeight`. 화소 검사는 뷰를 불투명한 `palette.cardBackground` 바탕 위에 놓고 기존 `Belt/Draw/BeltDrawProbe.swift`처럼 호스팅 뷰를 비트맵으로 떠서 본다. 밝기는 화소의 (R+G+B)/3, 0~255다.

| ID | AC | 파일 | 내용과 기대값 |
| --- | --- | --- | --- |
| T-A1 | 01·02·03 | `Tests/HejoAppTests/Terminal/AgentRowTests.swift`(새 파일) | `AgentRowRules.showsTextBubble`: streaming+빈 글 → false. streaming+`"가"` → true. completed·failed·cancelled+빈 글 → 모두 true. streaming+빈 글+`card.markdown` 있음 → true |
| T-A2 | 01·02 | 같은 파일 | streaming+빈 글 직원 메시지 행: `probe.lastSize == nil`. 같은 메시지에 글 `"안녕"`: `lastSize != nil`. **머리줄과 작업 줄이 남는다**: 빈 글 행 높이 ≥ `AgentRowRules.avatarSize` + (`WorkLine` 하나만 폭 360으로 그린 높이). 글 있는 행 높이 − 빈 글 행 높이 ≥ 20(말풍선만큼만 줄었다) |
| T-A3 | 03 | 같은 파일 | 빈 글 직원 메시지를 completed·failed·cancelled로 각각 그린다. 셋 다 `probe.lastSize != nil`. **상태 글이 그려진다**: failed의 말풍선 높이 > completed의 말풍선 높이, cancelled의 말풍선 높이 > completed의 말풍선 높이(상태 글 한 줄만큼 높다). failed에 `error.message`를 주면 말풍선 폭이 주지 않았을 때보다 넓다. **상태별 문구**: (가) 규칙 `AgentRowRules.stateLine(for:)` — failed → `"답하지 못했어요"`, failed+`error.message == "시간 초과"` → `"답하지 못했어요 · 시간 초과"`, cancelled → `"중단됨"`, completed·streaming → `nil`. (나) 그린 결과 — 빈 글 failed 행의 말풍선 폭 == 24 + `Text("답하지 못했어요").font(.system(size: 11))`의 자연 너비, 빈 글 cancelled 행의 말풍선 폭 == 24 + `Text("중단됨").font(.system(size: 11))`의 자연 너비(각각 오차 2 이하. 24는 말풍선 좌우 여백 12씩). 두 기준 너비가 4 이상 다름을 시험에서 먼저 확인한다(문구가 뒤바뀌면 실패한다). (다) `ChatView.swift`의 `textBubble`이 `AgentRowRules.stateLine`을 쓰고 `MessageRow`에 따로 둔 `stateLine` 문구(`"중단됨"`, `"답하지 못했어요"`)가 `ChatView.swift` 소스에 남지 않는다 |
| T-A4 | 08·09 | 같은 파일 | `AgentMessageHeader`(4절)를 직접 그린다. (가) 치수: `avatarSize == 22`, 이름 `"Atlas"`·시각 없음일 때 머리줄 높이 == 22, 자연 너비 == 22 + 6 + `Text("Atlas").font(.system(size: 12, weight: .semibold))`의 자연 너비(오차 1 이하). 이 값은 11pt 보통 굵기 글의 너비와 달라야 한다(시험에서 두 기준 너비가 다름을 먼저 확인). (나) 이름 색: 이름 `"Atlas"`·시각 없음, 사진 오른쪽(x ≥ 28) 화소만 본다. 다크: 가장 밝은 화소의 밝기 ≥ 200(cardInk 약 230, cardSubtle 약 141). 라이트: 가장 어두운 화소의 밝기 ≤ 60(cardInk 약 23, cardSubtle 약 139). (다) 시각 색: 이름 `""`·시각 `"17:29"`, 같은 영역. 다크: 가장 밝은 화소 100~180. 라이트: 가장 어두운 화소 100~180. (라) 시각 크기: 이름 `""`일 때 자연 너비 − 28 == `Text(" · 17:29").font(.system(size: 11))`의 자연 너비(오차 1 이하). (마) **실제 `MessageRow`의 머리줄**: completed·글 `"안녕"`·`authorProfile` `"atlas"`인 직원 메시지 행을 공통 방법으로(채팅 폭 600, 불투명 `cardBackground` 바탕) 그려 화소를 본다. 행 맨 위 22pt 띠에서 사진 오른쪽(x ≥ 48: 목록 여백 20 + 사진 22 + 간격 6) 화소만 볼 때, 다크: 가장 밝은 화소의 밝기 ≥ 200. 라이트: 가장 어두운 화소의 밝기 ≤ 60(이름이 cardInk로 그려졌다. 시각은 cardSubtle이라 이 극값에 닿지 않는다). 같은 띠의 x 20~42 구간에 사진 화소가 있다: 띠 아래쪽 4pt(행 위에서 18~22pt)에도 바탕과 밝기가 30 이상 다른 화소가 있다(지름 18이면 없다). (바) 소스: `ChatView.swift`에서 `private var agentRow`부터 `private var textBubble` 앞까지의 글에 `AgentMessageHeader(`가 있고 `AvatarView(`가 없다 |
| T-A5 | 04 | 같은 파일 + 기존 시험 | 사용자 행: 기존 `ChatBubbleWidthTests.realRowBubbleFollowsChatWidth(author: .user)`가 고치지 않은 채 통과하고, 글 `"안녕"`인 사용자 메시지 행은 `probe.lastSize != nil`. 고객 카드: `CustomerCardRules.layout(for:)`이 값을 주는 카드 메시지(기존 `CustomerChannelTests`의 카드 JSON)를 completed와 streaming+빈 글로 각각 그린다. 둘 다 `probe.lastSize == nil`(글 말풍선을 쓰지 않는다)이고 행 높이 ≥ 22 + (`CustomerCardBubble`만 폭 `BubbleMetrics.cardMaxWidth(rowContentWidth: 560)`으로 그린 높이)(카드가 실제로 그려졌다) |
| T-B1 | 05 | `Tests/HejoAppTests/Terminal/WorkLineTests.swift`(추가) | `ActivityViews.swift` 소스에 `AvatarView`가 없다 |
| T-B2 | 06 | 같은 파일 | 규칙: `WorkLineMetrics.stepIndent == 20`, `currentIndent(hasRowsAbove: true) == 20`, `currentIndent(hasRowsAbove: false) == 0`. **실제 시작 위치**(폭 360, 다크, 화소 검사. '글 화소'는 바탕과 밝기가 30 이상 다른 화소): (가) 활동이 없는 streaming 메시지의 작업 줄(한 줄): 글 화소가 있는 가장 왼쪽 x가 3~8(가로 여백 4, 들여쓰기 0). (나) 기존 `s15` 높이 시험과 같은 활동 5개 + `detailed` 설정(이전 1단계 + 지나간 3단계 + 현재 줄): 맨 아래 10pt 띠(현재 줄) 안에서 글 화소가 있는 가장 왼쪽 x가 22~28(4 + 20). (다) 같은 활동 + `off` 설정(지나간 단계 없음): 가장 왼쪽 x가 3~8 |
| T-B3 | 07 | 기존 시험 | `WorkLineTests`, `ControlInventoryMessageTests`가 고치지 않은 채 통과 |

전체 확인(구현 지휘가 두 갈래를 합친 뒤 한 번, 명령마다 작업 폴더가 다르다):

| 명령 | 작업 폴더 | 기대 |
| --- | --- | --- |
| `swift test` | `apps/macos/HejoApp` | 종료 0 |
| `bash scripts/check-private.sh` | 저장소 최상위 | 종료 0 |

## 9. 작업 범위와 갈래

병렬 갈래: 있음(2개, 동시에 시작, 선행 사슬 없음). 공식 원본은 상태 블록의 `branches`다. 경로는 저장소 기준이고 `APP = apps/macos/HejoApp`.

| 갈래 | 내용 | 담당 파일 | 난이도 | 완료 조건 |
| --- | --- | --- | --- | --- |
| A | 빈 말풍선 숨김, 사진 22pt, 이름 강조 | `APP/Sources/HejoApp/Terminal/Views/ChatView.swift`, `APP/Sources/HejoApp/Terminal/Logic/AgentRowRules.swift`(새 파일), `APP/Tests/HejoAppTests/Terminal/AgentRowTests.swift`(새 파일), `docs/changes/hejo-v1-3/impl-report.md` | 보통 | T-A1~A5 통과 |
| B | 작업 줄 직원 그림 제거와 들여쓰기 규칙 | `APP/Sources/HejoApp/Terminal/Views/ActivityViews.swift`, `APP/Sources/HejoApp/Terminal/Logic/ActivityText.swift`, `APP/Tests/HejoAppTests/Terminal/WorkLineTests.swift`, `docs/changes/hejo-v1-3/impl-report-b.md` | 단순 | T-B1~B3 통과 |

- 금지: 담당 파일 밖 수정, `design-drafts/`, 계약 문서, 이 인계서, 커밋·푸시(커밋은 두 갈래가 끝난 뒤 구현 지휘가 한다).
- 두 갈래가 같은 패키지를 동시에 빌드한다. 자기 담당이 아닌 파일의 컴파일 오류를 만나면 고치지 말고 잠시 뒤 다시 돌린다. 각 갈래는 자기 시험만 `--filter`로 돌린다(A: `AgentRowTests|ChatBubbleWidthTests`, B: `WorkLineTests|ControlInventoryMessageTests`).
- 각 갈래는 자기 보고 파일에 바꾼 파일, 실행한 명령과 종료 코드, 도달한 증거 수준, 남은 문제를 적는다.

## 10. 가정·미확정

- [가정] '살짝 크게'는 18pt → 22pt(앱의 `AvatarView` 기본 크기)로 본다. 미확정 사항 없음.

## 11. 사용자 확인

- 2026-12-12 사용자가 시작 화면에서 범위를 승인했다(작업 ID `db2e7a7c-9e2b-4f3c-9b70-74619017bfea`).

## 인계 전 점검

- 현재 코드는 base와 같다(작업 폴더 깨끗함, `8e1f357` 위에 이 문서만 더했다).
- G1~G4: 요구·범위·AC(2절), 현황 근거와 경로 판정(4·5절), AC ↔ 시험(8절), 위험·갈래·기준 커밋(머리말·6·9절).
