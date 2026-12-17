# 5차 계획 — 새 그림(음표·하트 스크롤)을 쉬기 무작위 행동에 섞기

진행 방식: 병렬개발. 사용자가 새 그림 묶음 `hejo-office-7-actions.bundle`(분할 업로드 .001·.002)을 주었다. 사용자 결정(질문 창, 2026-12-17): "스크롤 자주".

## 받은 그림 확인

- 두 조각을 이어 붙인 묶음 파일은 `git bundle verify`를 통과했다. 커밋은 `1bfc087`("태식이 관제탑 동작 7종과 69컷 통합 플레이어 구성")이고, 부모는 기존 원본 `c95eeeb`다.
- `c95eeeb..1bfc087`에서 바뀐 것은 추가뿐이다(`png/scroll-music` 10장, `png/scroll-heart` 10장, `timing-ms.json`에 두 항목 추가). 기존 49컷과 그 시간은 그대로다.
- 크기는 1482×1062 PNG다. 두 동작 모두 컷 시간이 [320,120,100,80,90,170,120,130,130,180]ms이고 한 바퀴는 1.44초다.
- 그림 내용: 두 손으로 든 휴대폰을 내려다보며 스크롤하고, 머리 위로 음표나 하트가 뜬다.

## 그림 넣기 (이 대화가 직접, 공유 파일)

- `apps/macos/HejoApp/Sources/HejoApp/Resources/Pet/Office/scroll-music-01~10.heic`와 `scroll-heart-01~10.heic`를 기존과 같은 432×309 HEIC(sRGB, 알파 없음)로 만든다. `sips -s format heic -z 309 432`.
- 하위 에이전트를 띄우기 전에 넣는다.

## 규칙 (갈래 SCROLL)

- `OfficeMotion`에 `scrollMusic = "scroll-music"`, `scrollHeart = "scroll-heart"`를 추가한다. 컷 시간은 위 배열이고, `statusText`는 '쉬는 중'이다. `base(for:)`는 바꾸지 않는다(신호로는 나오지 않는다).
- `OfficeIdle` 휴대폰 구간(phone 1~2바퀴)이 끝나면 무작위로 하나를 고른다.
  - 0.5 미만: 스크롤. 다음 무작위 수가 0.5 미만이면 음표, 아니면 하트다.
    - 순서: 고개 숙인 컷(look 8) 0.3초 → 스크롤 3바퀴(4.32초) → 고개 숙인 컷 0.3초
  - 0.5 이상 0.8 미만: 노트북(look 7) 1초
  - 0.8 이상: 졸기(sleep 한 바퀴)
  - 끝나면 다시 휴대폰 구간으로 돌아간다.
- 스크롤과 고개 숙인 컷의 프레임은 `motion: .look`이다. 그래서 칸 글자는 '쉬는 중'이고 강조 테두리가 없다. `picture`는 `.scrollMusic`, `.scrollHeart`, `.look`(index 8) 중 하나다.
- 따라보기 우선, 180초 졸기, 동작 줄이기(phone 첫 컷), 60초 끊김 재시작, 무작위 수 범위 맞춤은 4차와 같다.
- `OfficeAtlas`는 `OfficeMotion.allCases`를 읽으므로 코드 변경이 필요 없다. 그림 수는 69장이 된다.
- 다른 곳에서 `OfficeMotion`을 빠짐없이 나누는 `switch`가 있으면 새 경우를 넣는다. 담당 파일 밖이면 보고만 한다.

## 시험

| 번호 | 기준 |
| --- | --- |
| K1 | 컷 수 합계 69, 두 스크롤 동작은 10컷·1.44초(`OfficeMotionTests`의 49 단정을 69로) |
| K2 | `OfficeAtlasTests`: 69장 모두 번들에서 읽히고 432×309 |
| K3 | 휴대폰 뒤 무작위 수가 0.5 미만이면 look 8 0.3초 → 스크롤 3바퀴 → look 8 0.3초 → 휴대폰. 음표와 하트는 다음 무작위 수로 고른다 |
| K4 | 0.5~0.8은 노트북 1초, 0.8 이상은 졸기 |
| K5 | 스크롤과 고개 숙인 컷의 motion은 .look이다(글자 '쉬는 중', 강조 없음) |
| K6 | 긴 구간 훑기: 따라보기 없이 나오는 look 그림은 컷 7·8뿐이고, 스크롤·노트북·졸기가 모두 나온다 |
| 기존 | 4차 J1~J7 등 기존 기대값을 새 확률 경계에 맞게 고친다 |

## 갈래

- SCROLL 하나: `Pet/Office/OfficeMotion.swift`, `Tests/HejoAppTests/Pet/OfficeMotionTests.swift`, `Tests/HejoAppTests/Pet/OfficeAtlasTests.swift`
- 공유(이 대화): `Resources/Pet/Office/scroll-*.heic` 20장, 이 문서 폴더

## 검증·커밋

- `swift test` 전체, `check-private.sh`를 통과하면 커밋한다. 푸시는 `hejo/v1`(미푸시 커밋 포함), `main`(2ecd698)이다.

## 위험·롤백

- 위험: 낮음. 그림 20장(작은 HEIC)이 앱 번들에 더해지고 관제실 칸 그림 선택만 바뀐다.
- 롤백: 커밋 하나를 되돌린다.
