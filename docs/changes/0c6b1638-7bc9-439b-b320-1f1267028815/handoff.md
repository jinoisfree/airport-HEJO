# 채팅 표 글자 겹침 수정 계획 (2판)

- 진행 방식: 병렬개발. 기준 커밋: `0cf482ec`(원격 main). 작업 브랜치: `hejo/fix-table-overlap`.
- 변경 등급: 일반(화면 배치만 바뀐다. 계약·저장 자료 변경 없음). 필요한 증거 수준: 3(실제 SwiftUI 배치 엔진으로 그려 잰 결과).
- 소유 칸: 공용 칸(앱 코드). 원본: 대화 메시지(플러그인 DB, 이 작업은 읽지도 쓰지도 않는다). 쓰기 주체·저장 자료: 없음. 수명: 잰 값 캐시는 메모리에만 있고 보기와 함께 사라진다.

## 문제와 원인

- [확인] 증상: 채팅 표에서 두 줄 이상으로 바뀐 칸의 글이 위아래 칸을 덮는다(사용자 화면).
- [확인] 원인 위치: `apps/macos/HejoApp/Sources/HejoApp/Terminal/Markdown/FormattedMessageText.swift`의 `tableView`·`tableCell`.
- [확인] 저장소 밖 임시 프로그램에 같은 구조(`ScrollView(.horizontal)` 안의 `Grid`, 칸 글 최대 너비 260)를 그려 재현했다. 줄 높이는 모두 약 25인데 글 높이는 두 줄 30, 세 줄 45였다.
- [확인] 같은 프로그램에서 아래 설계(올림 없음)로 바꾸면 줄 높이가 40·55가 되었다. 한 줄짜리 표는 글자 크기 11.1·12.5·13.9·16.7과 폭 620·150에서 수정 전 그림과 다른 픽셀이 0개였다(왼쪽·가운데·오른쪽 정렬, 머리줄 배경, 테두리 포함).

## 요구와 수락 기준

| 기준 | 내용 | 확인 방법 | 기준 커밋에서 |
| --- | --- | --- | --- |
| AC-1 | 각 줄 높이 = 그 줄에서 가장 높은 칸의 글 높이 + 위아래 여백 10. 한 줄·두 줄·세 줄이 섞여도 같다. 모자라도, 남아도 안 된다 | T2 시험 A | 실패 |
| AC-2 | 본문 글자 크기를 키워도, 가운데·오른쪽 정렬이어도 AC-1을 지킨다 | T2 시험 B | 실패 |
| AC-3 | 모든 칸이 한 줄인 표의 전체 너비와 높이가 수정 전과 같다 | T2 시험 C, 통합의 픽셀 비교 | 통과 |
| AC-4a | 긴 칸의 열 너비는 276(글 260 + 여백 16)이다 | T2 시험 D | 통과 |
| AC-4b | 폭이 좁아도 표는 줄지 않고 가로로 넘쳐 스크롤된다 | T2 시험 E | 통과 |
| AC-4c | 색·테두리·여백·정렬·글자 선택이 그대로다 | 통합의 픽셀 비교와 코드 차이 확인 | 해당 없음 |
| AC-5 | 이미 그린 표의 글자 크기나 칸 글이 바뀌어도 AC-1을 지킨다 | T2 시험 F | 실패 |

- 시험 C·D·E는 기준 커밋과 수정본에서 모두 통과해야 한다. 그래야 '그대로'의 기준이 기준 커밋이 된다.
- 영향 범위: 채팅(`ChatView.swift:655`)과 개발실 대화(`StudioPaseoTimeline.swift:341`, `:442`)가 같은 부품을 쓴다. 두 화면의 표가 함께 고쳐진다.
- 범위 밖: 표 디자인, 파서, 이 부품을 쓰지 않는 표(가계부, 아티팩트 표 편집기 등).

## 설계

- `Grid`를 새 `MarkdownTableLayout: Layout`으로 교체한다. 옛 `Grid` 경로는 남기지 않는다.
- 새 파일 `Terminal/Markdown/MarkdownTableLayout.swift`. 입력은 `columns: Int`, `maxColumnWidth: CGFloat`(276).
- 열 너비 = 그 열 칸들의 이상 너비(제안 `.unspecified`) 최댓값, 상한 `maxColumnWidth`.
- 줄 높이 = 확정한 열 너비를 제안해(높이는 `nil`) 잰 칸 높이의 최댓값.
- 올림·반올림을 하지 않는다. 수정 전 크기와 같게 하기 위해서다.
- 배치 때 각 칸에 열 너비와 줄 높이를 제안해 배경과 테두리가 칸을 가득 채운다.
- 잰 값은 `makeCache`에서 만들고 크기 계산과 배치가 같은 값을 쓴다. `updateCache`는 기본 동작(다시 만들기)을 그대로 쓴다. 칸이 0개이거나 `columns`가 0이어도 죽지 않는다.
- 칸은 머리줄부터 줄 순서로 한 줄로 펼쳐 넣는다. 파서가 줄마다 칸 수를 머리줄에 맞춘다(`MarkdownParser.parseTable`).
- `tableCell`의 글·여백·배경·테두리·정렬 수식은 바꾸지 않는다.

### 검토한 대안

| 대안 | 기각 이유 |
| --- | --- |
| `Grid`를 두고 칸 글에 고정 너비 260을 준다 | 짧은 열도 260으로 넓어져 표 모양이 바뀐다(AC-3 위반) |
| 가로 스크롤을 없애 폭을 제안받게 한다 | 열이 많은 표가 찌그러지고 AC-4b를 어긴다 |
| 칸 크기를 `PreferenceKey`로 재서 상태에 저장하고 다시 그린다 | 첫 그림에 겹침이 보였다가 바뀌고, 채팅 목록 높이가 두 번 변한다 |

## 갈래

| 갈래 | 담당 파일(`apps/macos/HejoApp/` 아래) | 할 일 |
| --- | --- | --- |
| T1 | `Sources/HejoApp/Terminal/Markdown/MarkdownTableLayout.swift`(신규), `Sources/HejoApp/Terminal/Markdown/FormattedMessageText.swift` | 위 설계 구현 |
| T2 | `Tests/HejoAppTests/Markdown/MarkdownTableLayoutTests.swift`(신규) | 시험 A~F |

하위 에이전트는 빌드하지 않는다(같은 폴더의 빌드 잠금 충돌 방지). 빌드와 시험은 통합 담당이 한다. `CHANGELOG.md`는 통합 담당만 고친다.

### T2 측정 방법 (고정)

아래 방법은 임시 프로그램에서 모두 동작을 확인했다.

- T2는 `FormattedMessageText`를 창(`NSWindow` + `NSHostingView`)에 실제로 그려 밖에서만 잰다. `MarkdownTableLayout`을 직접 부르지 않는다. 그래야 기준 커밋에서도 컴파일된다.
- 격리된 `UserDefaults`의 `BodyTextSizeSource`를 넣고, 기다릴 때는 `MarkdownBodySizeTests`의 `relayout(_:until:)`처럼 조건이 맞는 즉시 끝낸다. 고정 시간 대기는 쓰지 않는다.
- 기대 글 높이: `Text(MarkdownStyler.attributed(…))`에 `.fixedSize(horizontal: false, vertical: true).frame(width: 260)`을 붙여 `NSHostingView.fittingSize`로 잰다. `NSAttributedString`으로 재지 않는다(SwiftUI 글꼴이 빠진다). 긴 칸은 열 너비가 상한에 닿을 만큼 길게 쓴다.
- 기대 글 너비: 같은 `Text`에 `.fixedSize()`를 붙여 잰 값과 260 중 작은 쪽. 열 너비는 그 열의 최댓값 + 16, 표 너비는 합이다.
- 실제 줄 높이: 그린 비트맵에서 첫 열의 x = 4pt 세로줄(글자가 없는 왼쪽 여백)을 훑어 테두리 줄의 중심을 찾고 그 간격을 쓴다. 머리줄은 배경색이 달라 따로 다룬다. 비트맵 배율은 픽셀 높이 ÷ 보기 높이로 구한다.
- 허용 오차: 전체 너비·높이는 0.5pt. 테두리 간격은 1pt(맨 위·맨 아래 테두리의 중심이 0.5pt 안쪽에 있고, 배율 1에서 한 픽셀이 1pt다). 한 줄이 늘거나 줄면 약 15pt가 달라져 이 오차로 가려지지 않는다.
- 시험 A·B·F는 줄마다의 간격과 전체 높이(기대 줄 높이의 합)를 모두 본다.
- 시험 E: 폭 150에 넣고, 보기 안의 `NSScrollView`에서 `documentView` 너비가 표의 기대 너비와 같고 스크롤 보기 너비보다 큰지 본다.
- 시험 F: 그린 뒤 (1) 저장된 글자 크기를 바꾸고 (2) 같은 자리의 칸 글을 한 줄에서 세 줄로 늘려 다시 잰다.

## 통합과 점검

1. 두 갈래의 코드를 읽고 설계·측정 방법과 맞는지 본다. `tableCell`의 색·테두리·여백·정렬과 `.textSelection`에 차이가 없는지 확인한다.
2. 새 시험이 모두 통과하는지 본다.
3. `FormattedMessageText.swift`만 잠시 기준 커밋 내용으로 돌려 A·B·F는 실패하고 C·D·E는 통과하는지 확인하고 되돌린다.
4. 2·3번에서 같은 표(한 줄짜리, 세 정렬, 다크·라이트)를 임시 폴더에 그림으로 저장해 전후 픽셀을 비교한다. 다른 픽셀이 0개여야 한다. 여러 줄 표는 전후 그림을 나란히 눈으로 본다. 채팅과 개발실의 색 계열로 각각 그린다.
5. 한 번 빌드한 뒤 앱 시험을 겹치지 않는 묶음으로 나눠 `scripts/test-app.sh`로 동시에 돌린다. 묶음별 동시 실행 수의 합은 논리 코어 수를 넘기지 않는다. 묶음의 시험 수 합이 전체와 같은지 확인한다.
6. `bash scripts/check-private.sh`와 `git diff --check`를 통과시킨다.
7. `CHANGELOG.md`의 `[Unreleased]`에 한 줄을 적고 커밋한 뒤 푸시 승인을 요청한다.

## 주의

- 기본 폴더의 `hejo/chat-declutter-motion`에는 푸시 전 커밋 3개가 있다. 섞지 않도록 원격 main 기준 별도 worktree에서 작업한다.
- `hejo/artifact-menu`도 `FormattedMessageText.swift`를 고치지만 `MessageTextStyle`과 초기화 부분이라 표 부분과 겹치지 않는다.
