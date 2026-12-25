# 결과 기록 (ebba89ab / 주제 줄 비행기 빛번짐 제거)

## 바뀐 것
- `FlightCraftArt.swift`: 비행기 둘레의 겹친 빛(정상 5겹, 고장 2겹)을 상태 색 윤곽선 한 줄로 바꾸고, 여객기 꼬리 밑의 폭 6 줄을 지웠다. 값은 handoff.md 4절과 같다.
- `FlightTrack.swift`: 주석의 낱말 하나.
- `WaitingFlightDrawingTests.swift`: 시험 둘을 더했다. 기존 시험과 기준값은 고치지 않았다.

## 확인한 것 (2026-12-25, 이 컴퓨터)
| 검사 | 결과 |
| --- | --- |
| 비행기 그림 시험, 새 그림 | 종료 0. 임시 그림 뽑기 1개를 포함해 21개 통과 |
| 같은 시험, 옛 그림(기준 커밋) | 종료 1. 새 시험 둘만 실패했다(기종 셋의 정상·고장 모두, 꼬리) |
| 수정 전후 그림(기종 셋 × 네 상태, 실제 Swift 코드) | 번짐이 사라지고 꼬리 줄·테두리·파동·활주로 등·연기·낙하산은 그대로다 |
| 앱 전체 시험 `bash scripts/test-app.sh` | 종료 1. 3,931개 가운데 4건 실패 |
| 실패한 묶음 재실행(`--filter`) | 종료 0. 25개 통과 |
| `check-private.sh`, `--self-test`, `check-examples.py`, `git diff --check` | 모두 종료 0 |

## 전체 시험에서 실패한 네 건
- `studioToolWireRoundTrip`, `StudioConsentWireTests.pythonPeer(.none)`: 시작할 때 새 worktree에 `plugin/.venv`가 없었다. 앞의 것은 로그에 파일이 없다고 나온다. `uv sync --frozen`으로 갖춘 뒤 통과했다.
- `MessageFollowScrollTests.ac7_followsGrowthArrivingWhileSettling`(간격 0ms), `VoiceTicketWindowTests.pressingAMateOutlastsTheTurn`: 창과 시간에 민감한 시험이다. 전체 시험을 돌리는 동안 컴퓨터 부하가 높았고(1분 평균 20 이상), 묶음을 따로 돌리자 통과했다. 비행기 그림을 쓰지 않는 시험이라 이 변경과 관련이 없다고 판단했다. 실패 원인을 재현해 확정하지는 않았다.

네 건을 고친 뒤 전체 시험을 처음부터 다시 돌리지는 않았다.
