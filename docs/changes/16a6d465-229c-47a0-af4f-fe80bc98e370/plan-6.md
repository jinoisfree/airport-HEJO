# 6차 계획 — 스크롤 앞뒤 고개 숙임 빼기, 졸기 확률 늘리기

진행 방식: 병렬개발. 사용자 요청(2026-12-17, 테스트 GIF를 본 뒤): "고개 숙임은 빼도 될 것 같고, 졸기 확률을 더 늘리자."

## 규칙 (`Pet/Office/OfficeMotion.swift`의 `OfficeIdle`)

- 스크롤 구간: 앞뒤 고개 숙인 컷(look 8, 0.3초씩)을 없앤다. 스크롤 3바퀴(4.32초)만 보인다. `scrollLookFrame`, `scrollBridgeMilliseconds`는 지우고 `scrollTotalMilliseconds`는 3바퀴 길이가 된다.
- 휴대폰 구간 뒤 무작위 선택(5차 50/30/20 → 40/20/40):
  - 0.4 미만: 스크롤(음표/하트 반반, 그대로)
  - 0.4 이상 0.6 미만: 노트북(look 7) 1초
  - 0.6 이상: 졸기(sleep 한 바퀴)
- 나머지(휴대폰 1~2바퀴, motion .look 표시, 따라보기, 180초 졸기, 동작 줄이기, 60초 재시작)는 5차와 같다.
- 결과적으로 따라보기 없이 나오는 look 그림은 노트북 컷 7뿐이다.

## 시험 (`Tests/HejoAppTests/Pet/OfficeMotionTests.swift`)

- 스크롤은 시작부터 스크롤 컷이고 4.32초 뒤 바로 휴대폰으로 돌아간다(look 8이 나오지 않음).
- 경계: 0.39/0.4 스크롤↔노트북, 0.59/0.6 노트북↔졸기.
- 긴 구간 훑기: 따라보기 없는 look 그림은 컷 7뿐이고, 스크롤·노트북·졸기가 모두 나온다.
- 5차 기대값(0.5·0.8 경계, 4.92초, look 8 다리 컷)을 새 값으로 바꾼다.

## 갈래

- TUNE 하나: `OfficeMotion.swift`, `OfficeMotionTests.swift`.

## 검증·커밋

- `swift test` 전체, `check-private.sh`, 커밋. 미리보기 GIF(`dist/office-idle-test.gif`, git 무시)도 새 규칙으로 다시 만든다. 푸시는 hejo/v1(새 커밋)·main(2ecd698).
