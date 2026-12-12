# hejo-v1-3 갈래 B 구현 보고

REQ-HV13-02(AC-05~07): 작업 줄에서 직원 그림을 없애고 현재 줄 들여쓰기 규칙을 더했다.

## 바꾼 파일

- `apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ActivityViews.swift`: `WorkLine` 현재 줄의 `AvatarView(size: 14)`와 쓰이지 않게 된 `profile` 속성을 지웠다. 현재 줄은 `TrailingTagLayout`(글 · 경과 초)만 그리고, 왼쪽 들여쓰기는 `WorkLineMetrics.currentIndent(hasRowsAbove: earlierText != nil || !steps.isEmpty)`를 쓴다. 뷰의 `stepIndent` 상수는 지우고 '이전 N단계' 줄은 `WorkLineMetrics.stepIndent`를 쓴다. 머리 주석도 고쳤다. `name` 인자는 남겼다(호출부 유지). 반짝임·동작 줄이기·지나간 단계 줄·접근성 이름표·가로 여백 4는 그대로다.
- `apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/ActivityText.swift`: `WorkLineMetrics.stepIndent = 20`, `currentIndent(hasRowsAbove:)`를 더했다.
- `apps/macos/HejoApp/Tests/HejoAppTests/Terminal/WorkLineTests.swift`: T-B1 `b1_activityViewsHasNoAvatar`, T-B2 `b2_currentLineIndentFollowsRowsAbove`를 더했다. 화소 도우미 `WorkLinePixels`도 이 파일 안에 있다. 이 도우미는 `ViewProbe.host`(폭 360, 다크)에 불투명한 `palette.cardBackground` 바탕을 깔고 `cacheDisplay`로 호스팅 뷰를 비트맵으로 뜬다. 기존 시험은 고치지 않았다.

## 실행한 명령

| 명령 | 작업 폴더 | 종료 코드 | 결과 |
| --- | --- | --- | --- |
| `swift test --filter "WorkLineTests\|ControlInventoryMessageTests"` | `apps/macos/HejoApp` | 0 | 시험 24개(3개 묶음) 통과. WorkLineTests 13개(기존 11 + 새 2), ControlInventoryMessageTests 전부, 필터에 함께 걸린 ControlInventoryMenuBarTests 1개 |

변이 확인: 현재 줄 들여쓰기를 잠시 0으로 바꾸자 T-B2 (나)가 `x 4`로 실패했다. 바로 원래대로 되돌렸고, 되돌린 뒤 위 명령은 종료 0이다.

## 증거 수준

2(앱 단위 시험과 호스팅 뷰 화소 시험).

## 남은 문제·인계서와 다른 점

- 인계서와 다른 점은 없다. 기대값과 합격 기준은 바꾸지 않았다.
- 전체 `swift test`와 `check-private.sh`는 지휘 몫이라 돌리지 않았다.
