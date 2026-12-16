# 결과 — 펫 창 시선 따라보기 범위 제한

- 구현: 갈래 G1(하위 에이전트). OfficeMotion.swift와 OfficeMotionTests.swift만 바꿨다. diff는 plan.md(AC1~AC6, R4)와 일치한다.
- 검증
  - `swift test`(apps/macos/HejoApp) 1회차: 종료 1. 관계없는 `MessageListScrollTests.s16_reopeningTopicRepeatedlyAlwaysShowsLastRowsAndRetry`가 3초 대기 시간을 넘겨 실패했다. 하위 에이전트 실행에서도 같은 시험만 실패했다가 다시 돌리면 통과했다.
  - `swift test` 2회차: 종료 0, 1470개 통과(이미 알려진 문제 2개).
  - `swift test --filter OfficeMotion`: 14개 통과.
  - `bash scripts/check-private.sh`: 종료 0.
- 범위 밖으로 남긴 것: 사용자가 진행 중에 추가로 요청한 두 가지(터미널 창이 켜지면 바깥 펫을 숨기기, 창 최대화·이전 크기 버튼)는 이 작업의 승인 범위 밖이라 별도 작업으로 넘긴다.

## 2차 — 바깥 펫 숨김(P), 창 최대화·이전 크기 버튼(W)

- 계획: plan-2.md. P와 W는 하위 에이전트가 구현했다. controls.md T6·T7은 이 대화가 추가했다.
- 통합 보완(이 대화): 펫 붙이기(`PetTerminalDocking.hostFrameChanged`)가 창 크기가 바뀔 때마다 `terminalSize`를 저장하고 있었다. 그대로 두면 최대화가 사용자 크기를 덮어써 이전 크기 버튼이 쓸모없어진다. `PetTerminalHost.isWindowCommandResize`(기본 false)를 추가했다. 창 단추가 프레임을 바꾸는 동안 `TerminalWindowController`가 이 값을 켜고, 펫 붙이기는 그동안 크기를 저장하지 않는다. 시험 `windowCommandResizeDoesNotPersistSize`를 추가했다.
- 검증: `swift test` 종료 0, 1483개 통과(이미 알려진 문제 2개). `check-private.sh` 결과는 커밋 직전에 기록한다.
