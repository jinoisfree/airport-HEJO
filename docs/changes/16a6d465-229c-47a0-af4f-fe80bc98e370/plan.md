# 펫 창 시선 따라보기 범위 제한 — 계획 (보완 1)

진행 방식: 병렬개발. 갈래 G1 하나(변경 15줄 안팎, 파일 두 개라 나누면 통합만 늘어난다).

## 목표

관제실 칸(펫 창)에서 펫이 마우스를 따라보는 동작은 칸보다 사방 24pt 넓은 범위 안에서만 한다. 포인터가 범위를 벗어나면 따라보기를 바로 끝낸다.

## 고정 사항 (`apps/macos/HejoApp/Sources/HejoApp/Pet/Office/OfficeMotion.swift`)

- `OfficeLayout.gazeMargin: CGFloat = 24`
- `OfficeLayout.gazeRegion(inBox box: CGRect) -> CGRect` = `box.insetBy(dx: -gazeMargin, dy: -gazeMargin)`. 칸이 216×138이면 264×186이다.
- `OfficeLayout.isInGazeRegion(pointer: CGPoint, box: CGRect) -> Bool`: 경계선 위도 범위 안으로 친다(minX ≤ x ≤ maxX, minY ≤ y ≤ maxY).
- `OfficePlayback.update`
  1. 포인터와 칸 위치를 모두 알고 포인터가 범위 밖이면 `gaze = nil`. 2.5초를 기다리지 않고 바로 해제한다.
  2. 포인터가 범위 안에서 움직이고 방향 컷이 정해지면(데드존 밖) 시선을 갱신한다.
  3. 포인터 움직임과 신호 변화로 조용함이 깨지는 판정(졸기에서 깨우기)은 지금처럼 화면 전체 기준이다. 멀리서 깨우면 깨기만 하고 따라보지 않는다.
  4. 포인터를 모르면(`nil`) 이미 정해진 시선은 지우지 않고 2.5초 유지한 뒤 해제한다(지금과 같다). 실제 호출부는 늘 `NSEvent.mouseLocation`을 넘긴다.
  5. 칸 위치를 모르면(`box == nil`) 시선을 정하지 않는다(지금과 같다).
- 주석 수정
  - 9줄(`look` 설명): 포인터가 칸 근처(사방 24pt)에서 움직일 때만 따라본다.
  - 137~140줄(`OfficePlayback` 설명): '최근 2.5초 안에 움직였으면' 줄에 '칸 근처 범위 안에서'를 넣고, 범위를 벗어나면 즉시 해제한다는 줄을 추가한다.

## 수락 기준과 시험 대응 (`apps/macos/HejoApp/Tests/HejoAppTests/Pet/OfficeMotionTests.swift`)

| 번호 | 기준 | 시험 |
| --- | --- | --- |
| AC1 | 범위 판정: 칸 안, 사방 24pt 경계는 범위 안이고, 24.5pt는 범위 밖이다 | 새 `gazeRegionIncludesMargin` |
| AC2 | 칸 밖이어도 범위 안(예: 칸 오른쪽 10pt)에서 움직이면 따라본다 | 새 `gazeFollowsNearBox` |
| AC3 | 범위 밖(예: (500,500)→(520,500))에서 움직이면 따라보지 않는다 | 새 `gazeFollowsNearBox` |
| AC4 | 따라보던 중 범위 밖으로 나가면 같은 갱신에서 바로 `gazing == false`가 되고 기본 타임라인 컷으로 돌아간다 | 새 `gazeStopsWhenPointerLeaves`(기대 컷은 `OfficeMotion.look.frame(at:)`으로 구함) |
| AC5 | 멀리서 움직이면 졸기에서 깨기만 하고 따라보지 않는다. 범위 안에서 움직여 깨우면 따라본다 | 기존 `pointerMoveWakesFromSleep`(:94 기대값을 `!woke.gazing`로, :87 주석의 '(포인터 쪽을 본다)'를 '(멀리서 깨우면 따라보지는 않는다)'로 고침) + 같은 시험에 범위 안에서 깨우는 경우 추가 |
| AC6 | 기존 동작(2.5초 유지, 작업 중 무시, 칸 위치 모름, 동작 줄이기)은 유지 | 기존 시험 그대로 통과 |

## 검증

- `apps/macos/HejoApp`에서 `swift test` 전체 실행(종료 0)
- 저장소 루트에서 `bash scripts/check-private.sh`(종료 0)

## 위험과 롤백

- 위험: 낮음. 순수 값 계산만 바뀌고 화면 코드(`ControlRoomBox.swift`)와 계약은 건드리지 않는다.
- 롤백: 이 작업의 커밋 하나를 되돌린다(`git revert`).
