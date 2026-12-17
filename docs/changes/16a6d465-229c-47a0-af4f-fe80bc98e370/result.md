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

## 3차 — 쉬기 무작위 행동(plan-3.md)

- 원인: 쉬기(`look`) 타임라인 16컷이 곧 16방향 고개 컷이라, 마우스와 상관없이 고개를 계속 돌렸다(0.4.1 설치 뒤 사용자 확인).
- 구현(IDLE 하위 에이전트): `OfficeIdle`. 휴대폰 컷 8·9를 6~14초 동안 1.5~3초마다 교대 → 75% 노트북 컷 7 1초 / 25% sleep 한 바퀴(5.82초, 계획서의 약 6.4초는 오기) → 다시 휴대폰. 따라보기가 우선하고, 동작 줄이기면 컷 8이다. 추가: 갱신이 60초 넘게 끊기면 휴대폰부터 새로 시작하고, 무작위 수가 범위 밖이면 범위 안으로 맞춘다.
- 시험: I1~I7(씨앗을 고정한 600초 훑기 3회 포함), 기존 시선 시험의 기대값을 새 규칙으로 바꿨다.
- 검증: `swift test` 종료 0, 1489개 통과(이미 알려진 문제 2개). `check-private.sh`는 커밋 직전에 실행했다.

## 4차 — 쉬기 기본을 phone 6컷 반복으로(plan-4.md)

- 사용자 결정: "phone 동작이 디폴트값". 3차의 look 8·9 교대를 phone 6컷(귀에 댄 휴대폰, 한 바퀴 6.6초) 1~2바퀴 반복으로 바꿨다. 이어서 75% 노트북(look 7) 1초, 25% sleep 한 바퀴를 보인다.
- `OfficeFrame.picture`(그릴 그림)를 추가했다. `motion`(상태 글자·강조)과 나눠, 쉬기 중 phone 그림은 '쉬는 중'으로 보이고 허락 대기 강조가 없다. `OfficeAtlas.image(frame)`과 `resourceName`은 picture를 쓴다.
- 구현: IDLE2 하위 에이전트. 시험 J1~J7과 기존 시험 기대값 갱신.
- 검증: `swift test` 종료 0, 1494개 통과(이미 알려진 문제 2개). `check-private.sh`는 커밋 직전에 실행했다.
