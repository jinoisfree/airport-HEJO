# 7차 계획 — 노트북 보기(1초) 빼기

진행 방식: 병렬개발. 사용자 요청(2026-12-17, 테스트 GIF의 노트북 보기 장면 look-08을 가리키며): "이거 빼자."

## 규칙 (`Pet/Office/OfficeMotion.swift`의 `OfficeIdle`)

- 노트북 보기(`laptop`, look 컷 7, 1초)를 없앤다. `Activity.laptop`, `laptopFrame`, `laptopDuration`, `laptopChance`를 지운다.
- 휴대폰 구간(phone 1~2바퀴) 뒤 무작위 선택: 0.5 미만은 스크롤(음표/하트 반반, 3바퀴 4.32초), 0.5 이상은 졸기(sleep 한 바퀴). 직전 6차의 스크롤:졸기 비율(40:40)을 그대로 50:50으로 나눈 값이다.
- 결과적으로 쉬기 중 따라보기 없이는 look 그림이 나오지 않는다(phone·scroll·sleep 그림만).
- 나머지(따라보기 범위·우선, 180초 졸기, 동작 줄이기 phone 첫 컷, 60초 재시작)는 그대로다.

## 시험 (`Tests/HejoAppTests/Pet/OfficeMotionTests.swift`)

- 경계 0.49/0.5: 스크롤↔졸기.
- 긴 구간 훑기: 따라보기 없이 picture가 .look인 컷이 하나도 없고, 스크롤·졸기가 모두 나온다.
- 노트북 관련 시험과 기대값은 지우거나 졸기·스크롤로 바꾼다. 무작위 수열(0.4~0.6 = 노트북)에 기대던 시험을 새 경계에 맞춘다.

## 갈래

- NOLAP 하나: `OfficeMotion.swift`, `OfficeMotionTests.swift`.

## 검증·커밋

- `swift test` 전체, `check-private.sh`, 커밋. GIF(`dist/office-idle-test.gif`)를 노트북 없이 다시 만든다. 푸시는 hejo/v1(새 커밋)·main(2ecd698).
