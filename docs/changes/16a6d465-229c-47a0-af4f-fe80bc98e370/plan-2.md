# 추가 요청 계획 — 바깥 펫 숨김, 창 최대화·이전 크기 버튼

진행 방식: 병렬개발. 사용자가 이 작업에 이어서 진행하고 함께 푸시하라고 지시했다(2026-12-16).
1차 커밋 43b7b2d(시선 범위)는 그대로 두고 그 위에 커밋한다.

## 요청

1. 터미널 창이 켜져 창 안의 펫 칸(관제실 칸)이 보이면, 바깥(데스크톱) 펫은 자연스럽게 사라진다. 창이 닫히면 다시 나타난다.
2. 창 위쪽 막대의 종료 버튼(빨간 점) 옆에 최대화 버튼과 이전 크기 버튼을 넣는다. 이전 크기는 사용자가 끌어서 맞춰 둔 크기(`PetSettings.terminalSize`)다.

## 갈래 P — 바깥 펫 숨김

담당: `Sources/HejoApp/Pet/Window/PetController.swift`, 새 `Sources/HejoApp/Pet/Logic/PetPresence.swift`, 새 `Tests/HejoAppTests/Pet/PetPresenceTests.swift`

- 숨김 조건(`PetPresence.hidden(terminalOpen:controlRoomVisible:)`): `flow.isOpenOrOpening && controlRoomVisible`. 관제실 칸을 설정에서 꺼 두었으면 바깥 펫은 지금처럼 창 머리에 걸터앉는다.
- `PetController`에 `var controlRoomVisible: () -> Bool = { false }`를 둔다. 편의 생성자 `init(terminal:…)`에서 `{ [weak terminal] in terminal?.model.controlRoomVisible ?? false }`로 잇는다.
- 숨김과 보임은 펫 패널을 내리지 않는다(`orderOut` 금지). `panel.isVisible`을 쓰는 세 손가락 탭 허용 판정이 그대로 돌아야 하기 때문이다. 대신 `panel.alphaValue`를 0.25초 동안 페이드하고, 숨김 동안 `panel.ignoresMouseEvents = true`로 두어 창 머리 누름을 막지 않는다. 동작 줄이기에서는 페이드 없이 바로 바꾼다.
- 반영 시점은 `toggleTerminal`/`openTerminal`/`closeTerminal`가 `flow`를 부른 직후, `flow.onSettled`, `refresh()`(1초마다 돌아 관제실 칸 설정 변경을 따라감)다. 같은 목표면 다시 페이드하지 않는다.
  - 열 때는 창이 펫 쪽에서 커져 나오는 동안 펫이 사라진다.
  - 닫을 때는 창이 펫 쪽으로 줄어드는 동안 펫이 나타난다.
- `tearDown`에서 `alphaValue = 1`, `ignoresMouseEvents = false`로 되돌린다.
- 시험: 숨김 조건 표(4가지 경우), 같은 목표 반복 시 재페이드 없음, 동작 줄이기 즉시 적용(순수 값으로 시험). 가짜 host로 컨트롤러가 열면 숨고 닫으면 보이는지는 기존 `PetActionTests`의 가짜 구성 방식을 참고해 새 시험 파일에서 확인한다.

## 갈래 W — 창 최대화·이전 크기 버튼

담당: `Sources/HejoApp/Terminal/Window/TerminalWindowController.swift`, `Sources/HejoApp/Terminal/Views/TerminalRootView.swift`, `Sources/HejoApp/Terminal/Model/TerminalAction.swift`, `Sources/HejoApp/Terminal/Model/TerminalModel.swift`, `Tests/HejoAppTests/Terminal/ControlInventoryTests.swift`, `Tests/HejoAppTests/Window/TerminalWindowMinimumTests.swift`

- 동작 이름: `TerminalAction.maximizeTerminal`, `TerminalAction.restoreTerminalSize`(Name도 같은 이름). 대응표는 `"T6": [.maximizeTerminal]`, `"T7": [.restoreTerminalSize]`.
- `TerminalModel`에 `@ObservationIgnored var maximizeHandler: (() -> Void)?`, `@ObservationIgnored var restoreSizeHandler: (() -> Void)?`를 둔다. `perform`은 각각 이를 부른다.
- 버튼(`TopBarView`): 빨간 점 바로 오른쪽에 같은 12pt 원을 둔다. 노란색 `0xFEBC2E`는 이전 크기(help·접근성 '이전 크기로'), 초록색 `0x28C840`은 최대화(help·접근성 '창 최대화')다. 순서는 빨강, 노랑, 초록으로 macOS 신호등과 같다. 간격은 원끼리 8pt이고, 그 묶음과 HEJO 글자 사이는 기존 16pt다.
- `TerminalWindowController`
  - `maximize()`: 아직 최대화 상태가 아니면 지금 프레임을 `preMaximizeFrame`에 기억한다. 그 뒤 창이 있는 화면의 보이는 영역 전체로 `setFrame(…, animate: !동작 줄이기)`을 부른다. 직접 쓰는 프레임이라 사용자 크기로 저장되지 않는다.
  - `restoreUserSize()`: 크기는 `sizeSettings.terminalSize ?? preferredSize`(최소 이상)다. 위치는 `preMaximizeFrame`이 있으면 그 왼쪽 위 모서리, 없으면 지금 창 가운데에 맞춘다. 보이는 영역 안으로 넣고(`PetDockGeometry.contained`) `preMaximizeFrame`을 비운다. 계산은 순수 함수 `TerminalWindowSizing.restoredFrame(userSize:previous:current:minimum:visibleFrame:)`에 둔다.
  - 생성자에서 `model.maximizeHandler`, `model.restoreSizeHandler`를 잇는다. 프레임이 바뀌면 기존 `windowDidResize` → `onFrameChanged` 경로로 펫 붙이기가 따라온다.
- 시험
  - `ControlInventoryTests`: `t6_`(최대화 핸들러 호출, 상태와 요청 변화 없음), `t7_`(같은 방식).
  - `TerminalWindowMinimumTests`(실제 창 시험 파일): 최대화하면 보이는 영역과 같은 프레임이고 `terminalSize`가 바뀌지 않음. 이전 크기로 되돌리면 저장 크기와 기억한 위치로 돌아감. `restoredFrame` 순수 계산(이전 프레임 있음·없음, 영역보다 큰 저장 크기).

## 공유 파일(이 대화만 고침)

- `docs/changes/hejo-v1/controls.md`: 첫 표에 T6(위쪽 막대, 최대화, 창을 화면 보이는 영역 전체로, 저장 크기는 그대로)과 T7(위쪽 막대, 이전 크기, 사용자가 맞춘 크기로 되돌림)을 추가하고, 둘째 표에도 근거 행을 추가한다. 하위 에이전트를 띄우기 전에 고친다.
- `docs/changes/16a6d465-229c-47a0-af4f-fe80bc98e370/`

## 수락 기준

| 번호 | 기준 | 시험 |
| --- | --- | --- |
| B1 | 관제실 칸이 보이는 상태에서 터미널을 열면 바깥 펫이 페이드로 사라지고 누름이 통과된다 | PetPresenceTests |
| B2 | 터미널을 닫으면 바깥 펫이 페이드로 다시 나타난다 | PetPresenceTests |
| B3 | 관제실 칸이 꺼져 있으면 바깥 펫은 숨지 않는다 | PetPresenceTests |
| B4 | 세 손가락 탭으로 닫기는 숨김 중에도 동작한다(패널 isVisible 유지) | PetPresenceTests |
| B5 | 최대화 버튼은 창을 화면 보이는 영역으로 키우고 사용자 저장 크기를 바꾸지 않는다 | t6_, TerminalWindowMinimumTests |
| B6 | 이전 크기 버튼은 사용자 저장 크기와 최대화 전 위치로 되돌린다 | t7_, TerminalWindowMinimumTests |
| B7 | 기존 전체 시험과 개인정보 검사를 통과한다 | swift test, check-private.sh |

## 위험과 롤백

- 위험: 중간 이하. 펫 패널 투명도와 누름 통과, 창 프레임 계산만 바뀌고 계약과 서버는 그대로다.
- 확정 시안(`hejo-mockup-v23.html`)에 없는 버튼 두 개가 생긴다. 사용자 요청이라 시안 파일은 고치지 않는다.
- 롤백: 이 커밋을 되돌린다.
