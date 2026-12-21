# 구현 인계: cf0ac8ba · 작업 중 채팅 스크롤 버벅임

- 기준: [handoff.md](handoff.md) 설계 1.2, base_commit `dcb088bb14e9a8164b6e16462228fe15c2a3cb7a`, 브랜치 `hejo/v1`
- 판단 상태: 구현 완료(자체 점검, 독립 검증 없음). 도달 증거 수준 2(대역 서버 + 실제 창). 실제 앱에서 손으로 스크롤하는 확인은 미실행(사용자 몫).

## 변경

경로는 `apps/macos/HejoApp/` 기준.

| 파일 | 내용 |
|---|---|
| `Sources/HejoApp/Terminal/Logic/MessageScrollPolicy.swift` | 상수 `bottomTolerance = 8`, `alreadyAtBottomEpsilon = 1`. 순수 규칙 `pinnedToBottom(previous:viewportMoved:distance:)`, `needsScrollToBottom(distance:)`, `scrollsToNewLastMessage(…)`. `followsGrowth`의 인자를 표식 가시성에서 고정값으로 교체(옛 인자 제거). |
| `Sources/HejoApp/Terminal/Views/ChatView.swift` | 목록 내용 보기에서 실제 위치(위쪽 좌표, 거리)를 읽는다. 애니메이션 없는 맨 아래 이동(정착 재시도, 따라가기)을 `scrollToBottomUnlessThere` 한 곳으로 모아, 다음 런루프에서 거리가 1pt 이하면 부르지 않는다. 새 마지막 메시지는 고정 중이거나 사용자 글일 때만 이동. `bottomVisible`은 정착 보정에만 쓴다. |
| `Sources/HejoApp/Terminal/Views/BrowserPreviewView.swift` | 그림 풀기를 `Task.detached`로 메인 스레드 밖에서 하고, 끝난 뒤 세대 번호·취소를 다시 확인한다. 풀기 함수는 생성자에서 주입 가능. |
| `Tests/HejoAppTests/Terminal/MessageFollowScrollTests.swift`(새 파일) | REQ-01·02·03·05의 실제 창 시험 8개(T-R1은 20·100·400pt). |
| `Tests/HejoAppTests/Terminal/MessageListScrollTests.swift` | 순수 규칙 시험 3개 추가, 따라가기 시험 이름·인자 교체. |
| `Tests/HejoAppTests/BrowserPreviewTests.swift` | REQ-04.AC-01·02 시험 2개 추가. |

설계와 달라진 점: 고정 판정을 한 런루프 모아 마지막 읽기로 정한다(handoff.md 4절에 반영). 이유는 코드 스크롤 직후의 중간 읽기로 고정이 풀려 따라가기가 끊기는 것을 구현 중 확인했기 때문이다.

## 고치기 전 실패 기록(하위 에이전트 실행, 통합 담당이 로그 확인)

- T-R1(REQ-05.AC-01) 20·100·400pt 모두 실패, T-R2 실패: 옮긴 직후 거리 100 → 0으로 되돌아감(`/tmp/hejo-A-pre-R.log`).
- REQ-03.AC-01 실패: 직원 새 메시지에 880pt 끌려감(`/tmp/hejo-A-final.log`).

## 통합 담당이 직접 실행한 검증(작업 폴더의 최종 변경본)

| 명령 | 결과 |
|---|---|
| `swift test --package-path apps/macos/HejoApp --filter MessageFollowScrollTests` | 종료 0, 8개 통과 |
| 같은 명령 `--filter MessageListScrollTests` | 종료 0, 10개 통과, AX 건너뜀 없음 |
| 같은 명령 `--filter BrowserPreviewTests` | 종료 0, 7개 통과 |
| `swift test --package-path apps/macos/HejoApp` 1회차 | 종료 1, 1777개 중 2개 시험 실패(`PetTakeoffNoticeTests.backToBackTakeoffsEachGetTheirTurn`, `RecallEgoDownloadTests.cancelInFlightRemovesStagingFile`). 변경 파일과 무관한 묶음이며 각각 따로 2회씩 실행하면 통과 |
| `swift test --package-path apps/macos/HejoApp` 2회차 | 종료 0, 1777개 통과 |
| `bash scripts/check-private.sh`, `--self-test` | 종료 0, 0 |
| `python3 -I scripts/check-examples.py` | 종료 0 |

## 미검증·남은 것

- 실제 트랙패드 관성 스크롤과 실제 앱에서의 체감은 확인하지 못했다. 영상의 되돌아감이 1.5초 간격이었던 이유도 미확정이다.
- 전체 시험 1회차의 두 실패는 동시 실행 중 시간에 걸린 것으로 보이나 원인을 따로 조사하지는 않았다(이번 범위 밖).
- 범위 밖 관찰(진행 줄 30fps 연출, 아주 위쪽에서의 높이 재추정 흔들림)은 손대지 않았다.
