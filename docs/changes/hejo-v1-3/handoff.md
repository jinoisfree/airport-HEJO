# hejo-v1-3 인계서: 채팅 진행 표시 정리와 직원 이름 강조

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
}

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
| `MessageRow.agentRow` 머리줄(`AvatarView(size: 18)` + 한 `Text`) | 교체 | 사진 22pt, 이름·시각을 글 둘로 나눠 색·크기를 따로 준다 |
| `WorkLine.current`의 `AvatarView(size: 14)` | 제거 | 쓰는 곳이 이 한 줄뿐이다. `WorkLine`의 `name` 인자는 접근성·호출부 변경을 피하려 그대로 둔다(쓰이지 않게 되면 지우고 호출부·시험도 함께 고친다. 갈래 B가 `ChatView.swift`를 고칠 수 없으므로 **인자는 남긴다**) |
| `WorkLine.stepIndent` | 통합 | `WorkLineMetrics.stepIndent`로 옮긴다 |

## 6. 위험과 실패 조건

- 실패·중단된 빈 답의 상태 글이 사라지는 것(AC-03이 막는다).
- 말풍선이 없는 행에서 `ClearedStamp` 겹침: 진행 중인 답은 `cleared`가 아니므로 영향 없다.
- 복구: 이 작업의 커밋을 되돌리면 된다. 저장 자료 변화가 없다.

## 8. 수락 시험

코드 미작성(구현 담당이 아래 명세대로 쓴다. 기대값의 소유는 계획 담당이다). 시험은 임시 환경에서만 돈다.

| ID | AC | 파일 | 내용과 기대값 |
| --- | --- | --- | --- |
| T-A1 | 01·02·03 | `Tests/HejoAppTests/Terminal/AgentRowTests.swift`(새 파일) | `AgentRowRules.showsTextBubble`: streaming+빈 글 → false. streaming+`"가"` → true. completed·failed·cancelled+빈 글 → 모두 true. streaming+빈 글+`card.markdown` 있음 → true |
| T-A2 | 01·02 | 같은 파일 | `MessageRow`를 `ChatBubbleWidthTests.renderedBubble`과 같은 방식(`BubbleWidthProbe` + `ViewProbe.host`, 폭 600)으로 그린다. streaming+빈 글 직원 메시지 → `probe.lastSize == nil`. 같은 메시지에 글 `"안녕"` → `lastSize != nil` |
| T-A3 | 03 | 같은 파일 | failed+빈 글 직원 메시지를 그리면 `probe.lastSize != nil` |
| T-A4 | 08·09 | 같은 파일 | `avatarSize == 22`, `nameFontSize == 12`, `timeFontSize == 11`. `ChatView.swift` 소스(`SourceFiles.terminalView`)에 `AvatarView(profile: profile, name: name, size: 18)`가 없고 `AgentRowRules.avatarSize`·`AgentRowRules.nameFontSize`·`palette.cardInk`가 `agentRow` 안에서 쓰인다(소스에 세 글이 있음) |
| T-B1 | 05 | `Tests/HejoAppTests/Terminal/WorkLineTests.swift`(추가) | `ActivityViews.swift` 소스에 `AvatarView`가 없다 |
| T-B2 | 06 | 같은 파일 | `WorkLineMetrics.stepIndent == 20`, `currentIndent(hasRowsAbove: true) == 20`, `currentIndent(hasRowsAbove: false) == 0` |
| T-B3 | 07 | 기존 시험 | `WorkLineTests`, `ControlInventoryMessageTests`가 고치지 않은 채 통과 |

전체 확인(구현 지휘가 두 갈래를 합친 뒤 한 번): `swift test`(`apps/macos/HejoApp`) 종료 0, `bash scripts/check-private.sh` 종료 0.

## 9. 작업 범위와 갈래

병렬 갈래: 있음(2개, 동시에 시작, 선행 사슬 없음). 공식 원본은 상태 블록의 `branches`다. 경로는 저장소 기준이고 `APP = apps/macos/HejoApp`.

| 갈래 | 내용 | 담당 파일 | 난이도 | 완료 조건 |
| --- | --- | --- | --- | --- |
| A | 빈 말풍선 숨김, 사진 22pt, 이름 강조 | `APP/Sources/HejoApp/Terminal/Views/ChatView.swift`, `APP/Sources/HejoApp/Terminal/Logic/AgentRowRules.swift`(새 파일), `APP/Tests/HejoAppTests/Terminal/AgentRowTests.swift`(새 파일), `docs/changes/hejo-v1-3/impl-report.md` | 단순 | T-A1~A4 통과 |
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
