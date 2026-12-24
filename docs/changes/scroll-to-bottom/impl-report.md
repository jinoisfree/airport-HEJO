# 맨 아래로 가기 버튼 — 구현 결과

계획 원본은 `handoff.md`다. 제품 코드는 커밋 `ab4c56f0`(공통 틀)과 `c3784979`(기능)에 있다. 화면 사진은 `result.png`(왼쪽부터 다크 보통·새 답, 라이트 보통·새 답).

## 계획과 달라진 점
- **불러오기 실패 때 버튼이 안 보이던 결함(AC-08)**: 빈 목록에서 참이 된 맨 아래 고정이, 글이 들어와도 위쪽 좌표가 그대로라 남아 있었다. 정착 전에는 `evaluatePinned`가 직전 값을 쓰지 않고 실제 거리로 정하게 했다. `MessageScrollPolicy.swift`는 고치지 않았다.
- **연결 5번**: 맨 아래로 가는 중(`latestRequested`)에 지난 글이 붙어도 맨 아래를 지킨다. `hasMoreBelow`이면 하지 않는다.
- **같은 이동의 우선순위(R5)**: 판단을 `LatestGlide.take(alreadyPushed:)`로 옮겼다. 실제 창에서는 두 이동이 겹치지 않아, 규칙을 망가뜨려도 창 시험이 통과했기 때문이다. 순수 시험이 대신 본다.
- **그림자**: 버튼의 반투명한 층에 있으면 바탕색이 조금 어두워져, 뒤에 깐 불투명한 층으로 옮겼다.

## 검사(커밋 `c3784979`)
| 검사 | 결과 |
|---|---|
| 새 시험 5묶음 47개 | 통과 |
| `scripts/test-app.sh --skip RecallEgoDownloadTests` | 3,192개 통과 |
| `RecallEgoDownloadTests` 7개 따로 | 통과 |
| 규칙 망가뜨리기(AC-05·06·07·08) | 해당 시험이 모두 실패함 |
| 화면 사진(다크·라이트, 520·340pt, 미끄러지는 장면) | 직접 확인. 맨 위 빈칸 없음 |

## 함께 알게 된 것(이번 변경과 무관)
- `s16_realFlowEmptyListThenFirstPageShowsLastRowsAndRetry`는 바쁠 때 가끔 실패한다. 같은 경쟁 조건에서 기반 커밋과 변경본이 똑같이 36번 중 4번, 같은 값으로 실패했다. 스크롤 위치를 기다리지 않고 한 번만 재는 줄이다.
- 첫 전체 실행은 `RecallEgoDownloadTests.processDeadlineEvenWithBlockedInput`이 자식 프로세스의 종료를 끝없이 기다려 중단했다. 그래서 따로 돌렸다.
- 파이썬을 쓰는 앱 시험은 `plugin/.venv`가 있어야 한다. 새 worktree에서는 `uv sync --frozen --directory plugin`을 먼저 돌린다.
