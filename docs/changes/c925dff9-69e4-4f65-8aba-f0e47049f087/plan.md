# 관제실 시선 따라보기 자연스럽게·범위 1.5배 — 계획 (2판)

진행 방식: 병렬개발 (갈래 1개: GAZE). 검증 처분은 `plan-review.md`.

## 기준과 위험도

- 기준 커밋: `55cb4ede2557b5911686532ffb0a26c0bcb93daf` (브랜치 `hejo/v1`, 작업 시작 시 깨끗함)
- 위험도: **낮음**. 바뀌는 것은 순수 값 코드(`OfficeLayout`·`OfficePlayback`, AppKit 없음)와 그 시험뿐이다. 저장 데이터·계약(`docs/api-contract.md`)·플러그인·네트워크·권한과 무관하다. 화면에서 시선이 바뀌는 효과만 있다.
- 복구: 단일 커밋이라 `git revert <커밋>`이면 원래 동작으로 돌아간다. 데이터 이전·복구 절차는 필요 없다.

## 호출 경로와 상태 소유 (기존 경로 유지)

- 유일한 호출자: `Terminal/Views/ControlRoom/ControlRoomBox.swift`의 `ControlRoomTracker.frame(signals:reduceMotion:)`. 이 함수가 `playback.update(now: systemUptime, signals:, pointer: NSEvent.mouseLocation, box: screenRect, reduceMotion:)`을 부른다. 포인터와 칸은 둘 다 화면 좌표(y 위로 +)다. `screenRect`는 `window.convertToScreen(view.convert(view.bounds, to: nil))`이다. 소스 안 다른 호출자는 없다(`grep`으로 확인).
- 시선 상태: `OfficePlayback`의 private `Gaze`가 갖는다.
  - 소유: 칸 하나당 `ControlRoomTracker` 하나가 `OfficePlayback`을 하나 가진다(MainActor).
  - 원본: 매 그리기의 포인터·칸 사각형이다.
  - 쓰기: `OfficePlayback.update`만 쓴다.
  - 수명: 메모리에만 있고 tracker가 사라지면 함께 사라진다. 디스크·설정에 저장하지 않는다.
- 판정: 호출 경로·좌표계·소유·수명은 **유지**한다. `ControlRoomBox.swift`는 고치지 않는다. 바뀌는 것은 `Gaze` 내부 필드와 `update`의 판정 규칙뿐이다.

## 원인 (그림 확인)

- `look` 32컷 중 0부터 센 8~13번(`look-09`~`look-14`)은 고양이가 등을 돌린 모습이다. 시선 기준점이 그림 폭 30%라 칸 위 포인터 대부분이 이 방향이 된다.
- 따라보기가 늘 16번에서 시작해 0.05초마다 한 칸씩 돌며 중간 컷을 모두 거친다. 컷마다 고양이 위치가 좌우로 달라 빙글 도는 듯 흔들린다.
- 무시 범위가 6pt뿐이고, 방향 경계에서 컷이 떨린다.

## 사용자 결정

- 범위: 지금 범위(칸 사방 24pt, 216×138이면 264×186)의 1.5배, 칸 중심 기준(396×279).
- 32방향은 유지하고 회전만 부드럽게 한다.

## 고정 설계 (`Pet/Office/OfficeMotion.swift`)

`OfficeLayout`
- `gazeMargin = 24`는 유지하고, 새 `gazeRegionScale: CGFloat = 1.5`를 둔다.
  - `gazeRegion(inBox:)`: `base = box.insetBy(dx: -gazeMargin, dy: -gazeMargin)`이고, 결과는 `base.insetBy(dx: -base.width * (gazeRegionScale - 1) / 2, dy: -base.height * (gazeRegionScale - 1) / 2)`다.
  - 시험 칸 `(100, 200, 216, 138)`이면 `(10, 129.5, 396, 279)`가 된다. 칸에서 가로 사방 90pt, 세로 사방 70.5pt다.
- `gazeDeadZone`: 6 → 16.
- 새 `hiddenGazeDirections: ClosedRange<Int> = 8...13`(등 돌린 컷).
- 새 `visibleGazeDirection(_ d: Int) -> Int`: 8·9·10 → 7, 11·12·13 → 14, 나머지는 그대로.
- 새 `gazeAngle(dx:dy:) -> Double?`: 0 이상 360 미만의 도. 0이 위이고 시계 방향이며, 무시 범위 안이면 `nil`. `gazeFrame(dx:dy:)`는 이 각도로 원래 32방향 번호를 돌려준다(숨김 처리 전, 계산 규칙은 지금과 같다).
- `gazeFrame(pointer:box:)`는 그대로 원래 번호를 돌려준다. 새 `gazeAngle(pointer:box:)`도 둔다(기준점 기준, 같은 좌표 변환).

`OfficePlayback`
- `gazeStep`: 0.05 → 0.08. `gazeStartDirection`은 없앤다.
- 새 `gazeHysteresis: Double = 0.75`(칸 단위).
- `Gaze` 필드: `rawTarget`(원래 32방향 번호), `target`(= `visibleGazeDirection(rawTarget)`), `movedAt`, `shown`, `clock`.
- 새로 따라보기 시작: `rawTarget = gazeFrame`, `shown = target`(바로 그 방향), `clock = now`.
- 따라보는 중(hold 안) 포인터가 움직였을 때:
  - 먼저 `turn(to: now)`로 지금까지 돌린다. `movedAt = now`.
  - 각도와 `rawTarget * 11.25`의 원형 차이가 `gazeHysteresis * 11.25`(8.4375도)를 **넘을 때만**(`>`) `rawTarget = gazeFrame`, `target`을 다시 계산한다. 같거나 작으면 목표를 유지한다.
  - 무시 범위 안(`nil`)이면 지금처럼 시선을 건드리지 않는다.
- 회전: 숨김 구간을 뺀 26칸 원(0…7, 14…31, 7과 14가 이웃)에서 가까운 쪽으로 0.08초마다 한 칸 돈다. 정반대(13칸)면 시계 방향(번호가 커지는 쪽)이다. `shown`은 8…13 값을 절대 갖지 않는다. 띄엄띄엄 갱신해도 결과는 같다(지금 `turn`의 `steps` 계산 방식과 1e-6 여유를 유지).
- `gazeHold` 2.5초, 범위 밖 즉시 해제, 동작 줄이기, 작업·안경 중 무시, 평소 모습 이어 가기는 그대로다.
- 문서 주석(`OfficeLayout`·`OfficePlayback` 위 설명)을 새 동작에 맞게 고친다.

## 시험 (`OfficeMotionTests.swift`)

### 기존 시험별 변경 기준

시험 칸은 `box = (100, 200, 216, 138)`이다. 기존 `right` = 기준점 +80pt 오른쪽(원래 8), `start` = 기준점 +40pt 위(원래 0)다.

| 기존 시험 | 바꿀 것 | 보존할 검증 |
|---|---|---|
| `gazeRegionIncludesMargin` | 기대 사각형을 `(10, 129.5, 396, 279)`로 바꾼다. 경계 입력은 가로 ±90, 세로 ±70.5(안), 가로 ±90.5, 세로 ±71(밖)으로 바꾼다. 기존 사방 24pt·+30pt 지점은 이제 안쪽임을 확인한다. 이름·주석을 새 규칙으로 고친다. | 칸 안·경계선 위는 안, 경계 밖은 밖 |
| `gazeFollowsNearBox` | 첫 따라보기 컷이 16이 아니라 `visibleGazeDirection(target)`이다. 0.85초 뒤 기대값도 같은 표시 번호다. | 칸 밖·범위 안에서 따라봄. (500,500)·(520,500) 범위 밖 움직임은 `idlePhone(2)` |
| `gazeStopsWhenPointerLeaves` | 범위 밖 입력 `box.maxX + 30`을 `box.maxX + 100`으로 옮긴다(두 곳). | 같은 갱신에서 즉시 해제, `idlePhone(6)`, 밖에 머무는 동안 따라보지 않음 |
| `gazeDirectionBoundaries` | 10pt 입력을 100pt로 바꾼다(같은 방향). 무시 범위 기대를 16으로 바꾸고 `(5.9,0)`→`(15.9,0)` nil, `(6,0)`→`(16,0)`=8, `(0,6)`→`(0,16)`=16, `(3,4)`→`(9,12)` nil로 바꾼다. | 32방향, 반 칸 경계(`at(...)`), 모든 방향 가운데, 원래 번호(8~13도 원래대로 나옴) |
| `gazeAnchorUsesUncroppedImage` | 바꿀 것 없음(+50pt는 무시 범위 밖, +3pt는 nil 그대로). | 전부 |
| `gazeTurnsOneStepAtATime` | 새 규칙으로 다시 쓴다(아래 AC4~AC6). `gazeStep == 0.08`을 확인하고 `gazeStartDirection` 참조는 없앤다. `pointer(toward:)` 도움 함수(60pt)는 유지한다. | 한 칸씩·띄엄띄엄 갱신 동일·목표 변경 시 이어서 돌기·0/31 경계 최단 회전·hold가 끝난 뒤 새로 시작 |
| `gazeHoldsForTwoAndHalfSeconds` | 1초 기대 `index 16`→`7`(오른쪽 원래 8의 표시). 1.2·1.4초의 회전 중 기대는 `7`로 바꾼다(시작부터 목표). | 3.49초까지 따라봄, 3.5초 `idlePhone(19)`, 작업·안경 중 무시, 칸 모름이면 따라보지 않음 |
| `gazeOverridesIdleThenResumes` | `index 16`(4곳)과 `index 8`(1곳)의 기대를 `7`로 바꾼다. | 따라보기 우선, 끝나면 그 시각의 졸기·스크롤·놓치기 컷 |
| 허락 대기 따라보기(978~983행 부근) | `index 16`·`8`을 `7`로, `resourceName "look-17"`을 `"look-08"`로 바꾼다. | motion `.phone`·picture `.look`, 3.5초 `phone` 컷 19 |
| 그 밖의 `!gazing` 시험(549·647·734·884행 부근) | 바꿀 것 없음. 포인터가 `nil`이거나 (500/520, 500)이라 새 범위 밖이다. | 전부 |

### 기준

| 기준 | 내용 |
|---|---|
| AC1 | 216×138 칸의 범위가 `(10, 129.5, 396, 279)`이고 칸 중심이 같다. 경계는 안, 경계 바깥은 밖 |
| AC2 | 무시 범위 16pt(15.9pt는 nil, 16pt면 방향) |
| AC3 | `visibleGazeDirection`: 8·9·10→7, 11·12·13→14, 나머지 그대로(0…31 전부) |
| AC4 | 따라보기 첫 컷이 표시 목표 방향이다(16번에서 돌지 않음). hold가 끝난 뒤 다시 움직여도 같다 |
| AC5 | 표시 7→14, 14→7 전환이 한 칸(0.08초)에 끝난다. 모든 (시작 표시, 원래 목표) 조합의 회전 중 0.01초 간격 표시 컷이 8…13에 들어가지 않는다 |
| AC6 | 0.08초 간격 한 칸, 0.079초는 그대로다. 26칸 원 최단 방향, 정반대면 번호가 커지는 쪽. 띄엄띄엄 갱신 결과가 같다. 0/31 경계를 넘는다 |
| AC7 | 원래 목표 기준 여유. (a) 원래 31에서 356.75°(차이 8°)는 유지, 357.75°(차이 9°)는 0으로 바뀐다. (b) 원래 0에서 352°는 유지, 351°는 31로 바뀐다. (c) 원래 10(표시 7)에서 120.5°는 유지(표시 7), 121.5°는 원래 11(표시 14)로 바뀐다. 각 단계 포인터는 기준점에서 60pt 거리이고, 앞 단계와 다른 위치여야 움직임으로 센다 |
| AC8 | 위 표의 "보존할 검증"이 모두 남아 통과한다 |

## 검증

- `cd apps/macos/HejoApp && swift test` 전체 통과
- `bash scripts/check-private.sh` 종료 0
- 시안 HTML은 고치지 않는다. 그림 사이 위치 차이는 그림 문제라 이번 범위 밖이다.
