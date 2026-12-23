# 계획 검증 기록

## 1회차 뒤 계획 변경 (2026-12-24)
사용자가 기존 움직임과 비행기가 겹치지 않게 하나로 쓰기로 정해 계획이 바뀌었다. 아래 1회차 통과는 바뀌기 전 계획의 것이며, 바뀐 계획은 다시 검증받는다. 1회차에서 수용한 보완은 그대로 적용한다.
- 직접 일하는 줄도 `RunLine` 대신 비행기(사진 없음), 직원 카드의 도는 빛은 멈춘 초록 테두리, 두 부품 제거(AC-3.1·3.11).
- 착륙 판정에 끝난 답의 순번을 쓴다. 중단된 일은 착륙하지 않는다(3절).
- 앱을 다시 켜면 비행기를 다시 정한다(AC-3.3). 아래 1절의 고정 기대값은 고르는 함수의 시험으로 그대로 쓴다.
- 서버·계약·HejoCore 갈래는 바뀌지 않는다. R1에 `WaitingFlightStore.swift`, 공유 파일에 `Components.swift`가 더해졌다.

## 1회차 (2026-12-24)
- 판정: **APPROVED**, 막는 지적 없음. 권고 6건.
- planHash: `cb3e64e1ad34e4b8b396d47c15041295dd129ab7ef0901b8d86f9777cd78cea2`
- 처분: 6건 모두 수용. 요구·수락 기준·갈래·담당 파일·서명은 바뀌지 않으므로 계획을 유지한다. 검증받은 `handoff.md`는 고치지 않고 보완은 아래에 적는다. 구현과 갈래 지시는 두 문서를 함께 따른다.

| ID | 처분 | 이유와 확인한 근거 |
| --- | --- | --- |
| R-1 | 수용 | 같은 실행 안의 비교로는 '앱을 다시 켜도 같음'을 증명하지 못한다. 아래 1절에 AC별 시험을 잇는다. |
| R-2 | 수용 | 순서는 지금 코드로 정해진다(`head/__init__.py` `_send`, `engine.py` `_finish`). 첫 계약 커밋에 확정한다. 아래 2절. |
| R-3 | 수용 | `ProjectPinsTests`·`ControlInventoryLayoutTests`가 소스 글자를 직접 찾고, `DepartureRow` 초기화를 다른 갈래 시험이 쓴다. 아래 3절을 갈래 지시에 넣는다. |
| R-4 | 수용 | 옛 앱의 `TopicFilter.includes`는 `waiting_on`을 모른다. 아래 4절에 남은 위험으로 적는다. |
| R-5 | 수용 | 앱은 `topic.updated`를 받을 때마다 그 프로젝트를 다시 읽는다(`TerminalModel.refreshProject`). 아래 5절. |
| R-6 | 수용 | 증거 수준과 자료 소유를 아래 6절에 모은다. |

## 구현 때 적용할 보완

### 1. 수락 기준과 시험 (R-1)
| AC | 시험 또는 확인 | 갈래 |
| --- | --- | --- |
| 1.1~1.8 | 상태별 서버 시험(6절 P1 줄의 `1.1~1.6`은 `1.1~1.8`로 읽는다) | P1 |
| 2.2 | 구성원 수를 1명과 5명으로 바꿔도 프로젝트 하나를 만들 때의 질의 수가 같음 | P1 |
| 3.3 | 고정 기대값. 앱 코드와 따로 계산했고 FNV-1a 공개 시험값(`""`·`a`·`foobar`)으로 계산기를 확인했다: `a` → `af63dc4c8601ec8c`, 나머지 1(제트기). `foobar` → `85944171f73967e8`, 나머지 0(여객기). `hdg_0001` → `cfb73971c4988a0c`, 나머지 2(초음속기). 나머지 0·1·2는 `liner`·`jet`·`sst` 순서다 | T1 |
| 3.8 | 그리기 간격이 1/30초 이상, 같은 폭에서 여러 번 그려도 경로 계산 한 번, 폭이 바뀌면 한 번 더 | F1 |
| 3.9 | 비행기 층이 누르기를 받지 않음(기다리는 줄을 눌러 주제가 열림) | R1 |
| 4.4 | 라벨에 맨 앞 직원 이름이 있음 | G1 |
| 4.7 | 메모리 사진 저장소에 넣은 사진이 줄과 칸에 그려짐 | R1, G1 |

### 2. 계약 커밋 (R-2)
11.4절에 넣을 순서를 확정한다. `contract:` 커밋은 하나이며 그 커밋에서 바꾸지 않은 `check-examples.py`가 통과하는 것을 보고 갈래를 시작한다. 구현에서 순서가 다르게 나오면 문서를 몰래 맞추지 않고 계약 변경 절차를 따른다.
- 맡김: 대상 주제의 `topic.updated`(`created`, 새 주제일 때만) → 원래 주제의 `topic.updated`(`waiting_on`의 `working`) → 대상 주제의 사용자 `message.created`와 시작 이벤트.
- 대상 끝: 대상의 `message.completed` → 대상의 `agent.status` → 대상의 `topic.updated` → 원래 주제의 상태 이벤트(`waiting_on`의 `reporting`·`failed`, 건너뛰면 키 없음).
- 보고 끝: 원래 주제의 `message.completed` → `agent.status` → `topic.updated`(`waiting_on` 없음).
- 값이 같으면 이벤트는 나가지 않는다.

### 3. 다른 시험이 기대는 것 (R-3)
- G1은 `GatesView.swift`에 다음 글자를 그대로 둔다: `ForEach(model.visibleProjects)`, `model.gatePosition(of: project.id)`, `ProjectPins`의 제목·안내 다섯 가지, `.pinProject(id)`·`.unpinProject(id)`·`.movePinnedProject(id: id, offset: ±1)`·`.dropPinnedProject(id: dragged, onto: projectID)`, `if isPinned {`, `.draggable(`, `.dropDestination(`, `"pin.fill"`, `model.canPinProject(id)`, `DashedButton(title: DashedButton.newProjectTitle)`.
- R1은 `CenterView.swift`에 `DashedButton(title: DashedButton.newTopicTitle)`을 그대로 둔다. `DepartureRow`의 지금 초기화 인자와 이름을 유지하고 새 인자에는 기본값을 준다. `GateBox`도 같다.
- 두 갈래는 자기 파일을 읽는 다른 시험(`ProjectPinsTests`, `ControlInventoryLayoutTests`, `InstagramBoardTests`, `CrewManagerTests`, `ControlRoomFlowTests`, `TopicDeleteMenuTests`)도 돌린다. 이 시험들은 고치지 않는다.

### 4. 남은 위험 추가 (R-4)
새 플러그인에 옛 앱을 붙이면, 서버는 기다리는 주제를 ACTIVE로 세지만 옛 앱은 이벤트로 받은 주제를 그렇게 나누지 않는다. 목록을 다시 불러올 때까지 ACTIVE·DONE 개수와 목록이 어긋날 수 있다. 자료는 상하지 않으며 앱을 올리면 없어진다.

### 5. 답 수가 갱신되는 때 (R-5)
`reply_count`만을 위한 이벤트는 없다. 앱은 `topic.updated`를 받을 때마다 그 프로젝트를 다시 읽으므로, 보통은 답이 끝난 직후 순서가 갱신된다. 답이 끝나도 주제 값이 그대로면(같은 직원의 다음 일이 줄 서 있을 때) 다음 `topic.updated`에서 따라잡는다. 이 정의를 계약 5절 `Member`에도 적는다.

### 6. 증거 수준과 자료 소유 (R-6)
- 필요한 증거 수준: 갈래는 2(대역 통합), 완료 판정은 3(임시 `HERMES_HOME`의 시험 서버와 실제로 켠 앱에서 확인).

| 자료 | 칸 | 원본과 쓰는 곳 | 수명 |
| --- | --- | --- | --- |
| `Topic.waiting_on` | 개인 칸 | 플러그인 DB의 위임·전달 행에서 계산. 새로 저장하지 않음(마지막으로 알린 값의 사본은 기존 `announced`에만) | 위임이 닫힐 때까지 |
| `Member.reply_count` | 개인 칸 | 플러그인 DB의 전달 행에서 계산. 저장하지 않음 | 주제를 지우면 함께 빠짐 |
| 답한 직원 기억, 비행기 장면 | 개인 칸 | 앱 메모리(`ReplyReadTracker`, `WaitingFlightTracker`) | 앱을 끄면 사라짐 |
| 시안 | 저장소 밖 | 사용자 컴퓨터의 로컬 파일 | 저장소에 넣지 않음 |
