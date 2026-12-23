# 펫 주변 클릭 막힘 수정 — 계획과 인계

상태: 구현 완료(푸시 승인 대기) · 작성일 2026-12-22 · 진행 방식: 병렬개발

## 0. 기준

- base_commit: `0cf482ecc885b4b0641c41f4148b94d774f41317` (`hejo/webapp`, 원격 `main`과 같은 커밋 `[확인]`)
- 작업 브랜치·폴더 `[제안]`: `hejo/pet-click-through`, 저장소 밖 별도 worktree `hejo-worktrees/pet-click-through`. 현재 폴더에는 같은 기준에서 시작할 다른 작업(`ed1f67d2…`)의 미커밋 문서가 있어 나눈다. `VERSION`은 올리지 않는다.
- 위험도: 일반(버그 수정). 필요한 증거 수준: 3(실제 펫 패널에 대한 macOS 창 서버의 클릭 대상 판정).
- 변경 성격: 의미 변경(투명 부분 클릭 처리). 펫 숨김·보임의 모양과 조건은 보존한다.

## 1. 원인

- `[확인]` 펫 패널은 숨은 말풍선 자리까지 감싼 투명 사각형이다(`PetPlacement.windowFrame`).
- `[확인]` `PetController.updatePresence`와 `tearDown`이 `panel.ignoresMouseEvents`에 값을 넣는다. macOS는 이 값을 한 번이라도 넣으면(`false` 포함) 투명 부분의 자동 클릭 통과를 끈다. 저장소 밖 시험 창에서 두 번 확인했다.
- `[확인]` 불투명도 0이면 창 전체가 클릭을 통과시키고, 1로 돌아와도 투명 부분 통과가 유지된다.
- `[확인]` 실제 펫 패널(유리 말풍선 뷰 포함)에서도 같다. 갈래 C 시험이 고친 코드에서 통과하고, 옛 대입을 되살리면 실패한다.

## 2. 요구와 수락 기준 (REQ-PCT-01)

| AC | 종류 | 내용 |
|---|---|---|
| 01 | 정상 | 터미널을 열어 펫이 숨었다가 닫혀 다시 보인 뒤, 말풍선이 숨어 있으면 펫 몸통의 클릭 대상은 펫 패널이고 숨은 말풍선 자리의 클릭 대상은 펫 패널이 아니다. 여러 번 여닫아도 같다. |
| 02 | 정상 | 펫이 숨은 동안(불투명도 0) 펫 몸통 자리도 클릭을 막지 않는다. |
| 03 | 경계 | 숨는 0.25초 페이드 중에 펫·말풍선을 눌러도 동작하지 않는다(왼쪽·오른쪽 모두). |
| 04 | 보존 | 펫 클릭·끌기·우클릭, 말풍선 버튼, 세 손가락 탭, 페이드 시간, 동작 줄이기, 창 붙기가 그대로다. 숨김 동안 패널은 내리지 않는다(`panel.isVisible` 유지). |

## 3. 고정한 약속 (갈래 공통)

- 펫 패널에는 `ignoresMouseEvents`를 어디에서도 대입하지 않는다(`false`도 금지). 시험 코드도 같다.
- `PetPresence.Fade`에서 `ignoresMouseEvents`를 없앤다. 새 형태: `Fade(hidden: Bool, alpha: CGFloat, duration: TimeInterval)`.
- `PetView`에 `var concealed = false`를 둔다. 참이면 `hitTest`가 항상 `nil`을 돌려준다.
- `PetController.updatePresence`는 목표가 바뀔 때 페이드보다 먼저 `pet.concealed = fade.hidden`을 넣는다. `tearDown`은 `alphaValue = 1`, `concealed = false`로 되돌린다.
- 버린 대안: 포인터 위치에 따라 `ignoresMouseEvents`를 60Hz로 바꾸는 방법. 화면 갱신이 멈추면 틀린 값이 남고, 원래 있는 macOS 동작을 다시 만드는 셈이다.

## 4. 갈래 (세 갈래 동시 시작, 선행 사슬 없음)

경로는 `apps/macos/HejoApp/` 아래다. 병렬 갈래: 있음.

| ID | 담당 파일 | 할 일 | 난이도 |
|---|---|---|---|
| A | `Sources/HejoApp/Pet/Logic/PetPresence.swift`, `Sources/HejoApp/Pet/Window/PetController.swift`, `Sources/HejoApp/Pet/Views/PetView.swift` | 3절 약속대로 제품 코드 수정. '누름 통과' 주석을 실제 동작으로 고치고, 값을 대입하면 안 되는 이유를 한 줄로 남긴다. | 단순 |
| B | `Tests/HejoAppTests/Pet/PetPresenceTests.swift`, `Tests/HejoAppTests/Pet/LightModePetTests.swift`, `Tests/HejoAppTests/Window/PetDockRealWindowTests.swift` | `ignoresMouseEvents` 기대값을 `alphaValue`와 `pet.concealed` 기대값으로 바꾼다. 다른 기대값은 약하게 하지 않는다. | 단순 |
| C | `Tests/HejoAppTests/Pet/PetClickThroughTests.swift`(새 파일) | AC-01~03 시험. 클릭 대상은 `NSWindow.windowNumber(at:belowWindowWithWindowNumber: 0)`로 본다. 화면이 없거나 잠겨 있으면 건너뛴다. | 보통 |

- 갈래 C 주의: 다른 창이 덮어 통과로 잘못 보이지 않게, 같은 장면에서 펫 몸통이 패널로 잡히는지를 반드시 함께 확인한다. 배치가 끝난 뒤 시험 패널의 높이를 올려도 된다.
- 하위 에이전트는 빌드·시험·커밋을 하지 않는다(같은 `.build`를 다투고, 세 갈래가 모여야 컴파일된다). 담당 파일은 Write/Edit로만 고친다.
- 공유 파일(이 대화만): `CHANGELOG.md`, 이 문서 폴더.

## 5. 통합과 점검 (이 대화)

1. 세 갈래의 변경을 읽고 `ignoresMouseEvents` 대입이 `Sources/HejoApp/Pet`에 남지 않았는지 검색한다.
2. 새 시험이 옛 동작을 잡아내는지 확인한다: 옛 대입을 잠시 되살려 갈래 C 시험이 실패하는 것을 보고 되돌린다.
3. `bash scripts/test-app.sh` 전체, `bash scripts/check-private.sh`, `python3 -I scripts/check-examples.py`.
4. `CHANGELOG.md`의 `[Unreleased]`에 한 줄을 적고 커밋한 뒤 푸시 승인을 기다린다.

수동 확인(사용자): 새로 빌드한 앱을 설치한 뒤 터미널을 열었다 닫고 펫 주변의 아래 창을 눌러 본다. 설치는 이번 범위가 아니다.

## 6. 범위 밖

- 펫 배치·말풍선 크기·기기 활동 배지 변경, 서버 계약, 릴리스.
- 다른 창의 `ignoresMouseEvents` 사용(`ComposerPickerTests`의 시험 창)은 펫과 무관하므로 그대로 둔다.

## 7. 구현 결과

- 세 갈래를 3절 약속대로 구현했다. 통합하면서 갈래 C 시험의 기다리는 방식을 메인 스레드를 양보하는 방식(`Task.sleep`)으로 바꿨다.
- 달라진 점: 숨는 0.25초 동안 펫 자리를 누르면 펫은 반응하지 않지만, 불투명도가 0이 되기 전에는 아래 창으로도 넘어가지 않을 수 있다. 예전에는 곧바로 넘어갔다.
- AC-03은 누름의 대상을 정하는 `hitTest`로 확인했다. 실제 마우스 누름은 보내지 않았다.
- 새 worktree에서 스튜디오 시험을 돌리려면 먼저 `uv sync --frozen --directory plugin`으로 플러그인 가상 환경을 만들어야 한다.
