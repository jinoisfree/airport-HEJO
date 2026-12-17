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

## 5차 — 음표·하트 스크롤을 쉬기에 섞기(plan-5.md)

- 그림: 사용자가 준 `hejo-office-7-actions.bundle`(1bfc087, 원본 c95eeeb에 scroll-music·scroll-heart 각 10컷만 추가)에서 20장을 432×309 HEIC로 만들어 `Resources/Pet/Office`에 넣었다(이 대화). 69장이 됐다.
- 규칙(SCROLL 하위 에이전트): phone 1~2바퀴 → 무작위 <0.5 스크롤(음표/하트 반반, look 8 0.3초 → 3바퀴 4.32초 → look 8 0.3초), 0.5~0.8 노트북 1초, ≥0.8 졸기 → phone. 스크롤 컷의 motion은 .look('쉬는 중', 강조 없음).
- 미리보기 GIF(같은 순서를 한 번씩 이어 붙임)는 git 무시 폴더 `dist/office-idle-test.gif`에 있다(커밋 안 함).
- 검증: `swift test` 종료 0, 1496개 통과(이미 알려진 문제 2개). 하위 에이전트의 전체 실행에서 관계없는 `StudioJobRegistryTests.lifecycleMatrix`가 1회 실패했고 단독 재실행에서는 통과했다. 이 대화의 전체 실행에서는 실패 0이었다.

## 6차 — 고개 숙임 제거, 졸기 확률 증가(plan-6.md)

- 사용자 요청: 스크롤 앞뒤 고개 숙임(look 8 0.3초)을 빼고 졸기 확률을 늘린다. 스크롤은 3바퀴(4.32초)만, 확률은 스크롤 40%·노트북 20%·졸기 40%로 했다(TUNE 하위 에이전트).
- 검증: `swift test` 1·2회차는 각각 관계없는 Studio 시험(`StudioConsentWireTests.pythonPeer(.none)`, `StudioJobRegistryTests.lifecycleMatrix`)이 1건씩 실패했다. 두 시험 모두 이전 릴리스 기록에 있는 시간 민감 간헐 실패이고, 단독 재실행(각 1회, 3회 연속)에서 통과했다. 3회차 전체 실행은 종료 0, 1496개 통과(이미 알려진 문제 2개). Studio 코드는 이번 작업에서 바꾸지 않았다.
- 미리보기 GIF를 새 순서로 다시 만들었다(`dist/office-idle-test.gif`, 54초, git 무시).

## 7차 — 노트북 보기 제거(plan-7.md)

- 사용자 요청: 노트북 보기(look-08 1초)를 뺀다. phone 1~2바퀴 → 스크롤 50%(음표/하트 반반, 3바퀴) / 졸기 50% → phone. 따라보기 없이는 look 그림이 나오지 않는다(NOLAP 하위 에이전트).
- 검증: `swift test` 종료 0, 1495개 통과(이미 알려진 문제 2개). 같은 작업 폴더에 다른 작업(head-delegation)의 미커밋 변경이 함께 있는 상태로 돌렸고, 이 커밋에는 OfficeMotion.swift·OfficeMotionTests.swift와 이 문서 폴더만 넣었다.
- GIF를 노트북 없이 다시 만들었다(`dist/office-idle-test.gif`, git 무시).

## 8차 — 새 그림 200컷, 32방향, 휴대폰 놓치기(plan-8.md)

- 그림: `hejo-full.bundle`(32a0ff1)의 200장을 432×309 HEIC로 바꿔 `Resources/Pet/Office`의 기존 69장을 대신했다(7.0MB, 이 대화).
- 코드(ART2 하위 에이전트): 모든 컷 시간을 새 timing-ms.json 값으로 바꾸고 `phoneDrop`을 추가했다. 시선은 32방향이다. 쉬기는 phone 1~2바퀴 → 스크롤 50% / 보통 졸기 25% / 놓치기 25%(sleep 01~21 → phone-drop 72 → phone 02부터)다.
- 검증: `swift test` 종료 0, 1504개 통과(이미 알려진 문제 2개). 같은 폴더에 다른 작업(head-delegation)의 미커밋 변경이 있는 상태였고, 이 커밋에는 이 작업 파일만 넣었다.
- 남은 것: `OfficeAtlas.swift` 1줄 머리 주석의 '49장(동작 5가지)'가 옛 내용이다(동작 영향 없음).

## 9차 — 평소 모습 조합(plan-9.md)

- 구현(ROUTINE 하위 에이전트):
  - 비율은 고르는 시각의 조용한 시간으로 정한다. 60초 미만은 0.65/0.20/0.15, 이상은 0.40/0.35/0.25다.
  - 180초 계속 졸기(dozeDelay)를 삭제했다.
  - 놓치기 뒤 120초는 보통 졸기로 대신하고, 스크롤은 직전과 다른 종류를 0.75로 고른다.
  - 따라보기는 16번에서 시작해 0.05초마다 한 칸씩 가까운 쪽으로 돈다.
  - 허락 대기는 평소 그림에 motion .phone만 덮어쓴다(글자·테두리).
- 구현 중 판단:
  - 정반대(16칸)일 때는 시계 방향으로 돈다.
  - 작업·안경 중에는 조용한 시간을 계속 새로 센다.
  - 작업·안경에서 돌아오면 phone 01부터 다시 시작하되, 스크롤 종류와 놓치기 120초 기억은 유지한다.
- 이 대화가 OfficeAtlas.swift 머리 주석을 200장(동작 8가지)으로 고쳤다.
- 검증: `swift test` 종료 0, 1507개 통과(이미 알려진 문제 2개). 같은 폴더에 다른 작업의 미커밋 변경이 있는 상태였고, 이 커밋에는 이 작업 파일만 넣었다.
