# hejo-v1-3 갈래 A 구현 보고

작업 ID hejo-v1-3, 갈래 A(REQ-HV13-01·03, AC-01~04·08~09). 기준 커밋 `849f587`(브랜치 `hejo/v1`). 시작할 때 작업 폴더는 깨끗했다. 커밋하지 않았다(구현 지휘가 커밋한다).

## 바꾼 파일

- `apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/AgentRowRules.swift`(새 파일): `avatarSize` 22, `nameFontSize` 12, `timeFontSize` 11, `showsTextBubble(for:)`, `stateLine(for:)`. 문구는 기존 `MessageRow.stateLine`에서 그대로 옮겼다.
- `apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatView.swift`
  - `AgentMessageHeader` 추가: `AvatarView` 지름 `AgentRowRules.avatarSize`, 간격 6, 이름은 `palette.cardInk` 12pt 세미볼드, 시각은 `" · " + time`을 `palette.cardSubtle` 11pt로 그린다(time이 nil이면 그리지 않음).
  - `MessageRow.agentRow`: 예전 머리줄(`AvatarView(size: 18)` + Text 하나)을 `AgentMessageHeader`로 바꿨다. 고객 카드가 아닐 때 `AgentRowRules.showsTextBubble`이 참이면 `textBubble`을 그린다.
  - `textBubble`이 `AgentRowRules.stateLine(for:)`를 쓴다. `MessageRow`의 `stateLine` 프로퍼티는 지웠다.
  - 고객 카드 경로, 사용자 행, 작업 줄, 사용 목록, 복구 버튼은 바꾸지 않았다.
- `apps/macos/HejoApp/Tests/HejoAppTests/Terminal/AgentRowTests.swift`(새 파일): T-A1~T-A5. 시험 도우미(행 그리기, 자연 크기, 호스팅 뷰 비트맵 뜨기, 카드 JSON 복사본)는 이 파일 안에만 두었다. 기존 시험 파일과 도우미는 고치지 않았다.
- `docs/changes/hejo-v1-3/impl-report.md`(이 파일).

## 실행한 명령

| 명령 | 작업 폴더 | 종료 코드 | 결과 |
| --- | --- | --- | --- |
| `swift test --filter "AgentRowTests\|ChatBubbleWidthTests"` | `apps/macos/HejoApp` | 0 | Swift Testing 12개 시험(인자별 경우 포함 16건), 2개 묶음 모두 통과 |

보완 1(지휘 지적): 전체 시험에서 기존 `MarkdownChatBodyTests.r1_everyMessageBodyUsesFormattedRenderer`가 실패했다. 이 시험은 `ChatView.swift`에 `if let line = stateLine` 글이 있기를 요구한다. 그래서 `textBubble`이 `let stateLine = AgentRowRules.stateLine(for: message)`를 지역 값으로 받고 `if let line = stateLine { Text(line)… }`로 쓰게 바꿨다(문구는 계속 `AgentRowRules`에만 있고 `MessageRow` 프로퍼티는 되살리지 않았다). 같은 작업 폴더에서 `swift test --filter "AgentRowTests|ChatBubbleWidthTests|MarkdownChatBodyTests"`를 돌려 종료 0, 3개 묶음의 시험 16개가 통과했다.

시험이 실제로 잡아내는지도 한 번 확인했다. `ChatView.swift`를 잠시 바꿔(사진 18pt, 이름 색 `cardSubtle`) `--filter AgentRowTests`를 돌리니 `headerMetrics`, `headerColors`(다크·라이트), `realRowHeader`(다크·라이트: 이름 극값, 사진 18~22pt 띠)가 실패했다(9건). 그 뒤 원래대로 되돌리고 위 명령을 다시 돌려 종료 0을 확인했다.

## 증거 수준

**2**: 앱 단위 시험과 호스팅 뷰 시험. 실제 `MessageRow`를 `NSHostingView`에 그려 크기와 화소를 쟀다. 실제 창 모습은 확인하지 않았다(완료 조건 아님).

## 인계서와 다르게 한 점 · 남은 문제

- 기대값과 합격 기준은 바꾸지 않았다.
- 화소는 `ImageRenderer`가 아니라 `NSHostingView.cacheDisplay`로 떴다. 인계서의 "호스팅 뷰를 비트맵으로"를 따랐고, 행 안의 AppKit 글 뷰도 함께 그리기 위해서다. 비트맵 배율(1배·2배)은 점 좌표를 배율에 맞게 바꿔 읽는다.
- T-A1의 "card.markdown 있음" 경우는 `cards`가 빈 `CustomerCard(markdown: "고객 A 문의")`로 만들었다. 이 경우 `fallbackText`가 markdown을 주므로 규칙을 확인하는 데 충분하다.
- T-A5의 기존 `ChatBubbleWidthTests.realRowBubbleFollowsChatWidth(author: .user)`는 같은 명령 안에서 고치지 않은 채 통과했다.
- 전체 `swift test`와 `check-private.sh`는 돌리지 않았다(지휘가 한다). 갈래 B의 변경은 작업 폴더에 함께 있지만 건드리지 않았다.
