# 4차 계획 — 쉬기의 기본 동작을 phone 6컷 반복으로

진행 방식: 병렬개발. 사용자 결정(2026-12-17): "phone 동작이 디폴트값이라고 보면 된다." 휴대폰을 귀에 댄 6컷(`phone-01~06`, 한 바퀴 6.6초)이 쉬기의 기본이다. 3차(7609ac5)의 look 8·9 두 장 교대를 바꾼다.

## 규칙 (`Pet/Office/OfficeMotion.swift`)

- `OfficeFrame`에 그림 동작 `picture: OfficeMotion`을 더한다(기본은 `motion`과 같음). `motion`은 상태 글·강조·접근성에 쓰는 논리 동작이고, `picture`는 그릴 그림이다. `resourceName`은 `picture`를 쓴다. 기존 `OfficeFrame(motion:index:gazing:)` 호출은 그대로 컴파일된다(picture 기본값 = motion).
- `OfficeIdle` 휴대폰 구간: `phone` 그림 한 바퀴(6.6초)를 1번 또는 2번(무작위, 0.5 미만이면 1번) 돌린다. 프레임은 `OfficeFrame(motion: .look, index: OfficeMotion.phone.frame(at: 구간 안 경과), picture: .phone)`. 그래서 칸 글자는 '쉬는 중'이고 허락 대기 강조 테두리는 생기지 않는다.
- 구간 끝 무작위 선택은 3차와 같다(75% 노트북 look 컷 7을 1초, 25% sleep 한 바퀴). 끝나면 다시 휴대폰 구간.
- 3차의 컷 8·9 교대와 `phoneSwitch`, `phoneDuration`(6~14초)은 없앤다.
- 동작 줄이기: 쉬기는 `picture: .phone`, index 0으로 고정한다(motion .look).
- 따라보기 우선, 180초 졸기, 범위 밖 즉시 해제, 60초 갱신 끊김 재시작, 무작위 수 범위 맞춤은 3차 그대로다.
- 진짜 허락 대기(`asked`)는 지금처럼 motion·picture 모두 `.phone`이다(글자 '허락 대기'와 강조 테두리로 구분).

## 그림 읽기 (`Pet/Office/OfficeAtlas.swift`)

- `image(_ frame: OfficeFrame)`는 `frame.picture`로 그림을 고른다(한 줄).

## 시험 (`Tests/HejoAppTests/Pet/OfficeMotionTests.swift`)

| 번호 | 기준 |
| --- | --- |
| J1 | 쉬기 시작 직후는 motion .look, picture .phone, index 0이고, 휴대폰 구간 동안 index가 `OfficeMotion.phone.frame(at:)`을 따른다 |
| J2 | 휴대폰 구간 길이는 phone 한 바퀴의 1배 또는 2배(무작위 수 0.5 기준)다 |
| J3 | 이어서 노트북 1초(look 7) 또는 sleep 한 바퀴가 나오고, 다시 휴대폰 구간으로 돌아간다 |
| J4 | 긴 구간을 훑을 때 따라보기 없이 look 그림은 컷 7만 나오고, picture .phone인 컷의 motion은 늘 .look이다 |
| J5 | 진짜 허락 대기는 motion·picture 모두 .phone이다 |
| J6 | 동작 줄이기에서 쉬기는 picture .phone, index 0이다 |
| J7 | `resourceName`은 picture 기준이다(쉬기 휴대폰 컷 → `phone-0N`) |
| 기존 | 3차 I1~I7, 시선 시험의 휴대폰 기대값을 새 규칙으로 바꾼다 |

## 갈래

- IDLE2 하나: `OfficeMotion.swift`, `OfficeAtlas.swift`, `OfficeMotionTests.swift`.

## 검증·커밋

- `swift test` 전체, `check-private.sh`. 커밋 뒤 푸시 승인(hejo/v1)은 미푸시 7609ac5와 함께, main은 2ecd698.

## 위험·롤백

- 위험: 낮음. 관제실 칸 그림 선택만 바뀐다. 쉬기와 허락 대기가 같은 그림이라 글자·테두리로만 구분된다(사용자 결정).
- 롤백: 커밋 하나를 되돌린다.
