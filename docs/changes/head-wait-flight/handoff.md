# 헤드가 맡기고 기다리는 주제의 비행기, 프로젝트 칸의 직원 사진

## 0. 기준
- base_commit: `162eb7858957f62ade003aa921195a0ebeb81680`(origin/main, HEJO 0.8.13). 새 브랜치 `hejo/head-wait-flight`를 이 커밋에서 만들고 worktree를 따로 쓴다. 지금 열린 `hejo/chat-declutter-motion` 폴더는 96커밋 뒤라 쓰지 않는다.
- 작성일 2026-12-24. 진행 방식: 병렬개발(이 대화가 계획·통합·점검·커밋, 하위 에이전트가 갈래 구현). 위험도: 일반(계약에 선택 정보 추가, 저장 형식·권한·기존 값 변경 없음). 되돌리기는 커밋 되돌림으로 충분하다(저장된 자료를 바꾸지 않는다).
- 공식 문서: `docs/api-contract.md`(5·6·8·11절), `docs/ARCHITECTURE.md`, `AGENTS.md`. 변경 성격: 의미 변경.
- 사용자 승인(2026-12-24): 계약에 '기다리는 직원'과 '직원별 답 수' 추가, 개발실에 맡긴 주제도 포함, 프로젝트 칸은 시안 1 '나란히 겹치기', 비행기는 기본 여객기·기본 제트기·기본 초음속기 랜덤.
- 사용자 결정(2026-12-24, 추가): 비행기를 기존 움직임과 겹쳐 쓰지 않는다. 헤드·직원이 **직접 일하는** 주제 줄도 초록 선(`RunLine`) 대신 같은 비행기를 쓰고, 직원 카드 둘레의 도는 빛(`OrbitBorder`)은 멈춘 초록 테두리로 바꾼다.
- `plan-review.md`의 '구현 때 적용할 보완'은 이 계획의 일부다.
- 화면 기준: 저장소 밖 로컬 시안 v9, 원본 파일 이름 `head-wait-v9.src.html`(이름이 비슷한 `hejo-mockup-v9.html`은 다른 시안이다. 전체 경로는 저장소에 적지 않고 갈래 지시문으로 전한다. 주제 줄은 '화면에서 보기', 프로젝트 칸은 1번). 시안에는 사용자 화면이 들어 있으므로 저장소에 넣거나 그 안의 글을 시험·문서에 옮기지 않는다. 그림과 수치는 원본 HTML의 `CRAFT`·`SCENE`·`P9 id:'row'`에서 옮긴다.

## 1. 요구와 수락 기준
**REQ-1 기다림 정보(서버).** 헤드가 `connect`로 맡긴 일이 끝나 헤드의 보고가 끝날 때까지 원래 주제가 누구를 기다리는지 알린다.
- AC-1.1 대상 전달이 `queued`·`running`이면 `Topic.waiting_on`에 `state: "working"` 항목이 있다. 맡긴 직후 원래 주제의 `topic.updated`(`reason: "status"`, `takeoff: false`)가 나간다.
- AC-1.2 대상이 `done`이고 보고 전달이 `queued`·`running`이면 `"reporting"`. 대상이 `failed`이고 `error_code`가 `interrupted`가 아니며 보고 전달이 `queued`·`running`이면 `"failed"`. 사용자가 멈췄거나 서버가 꺼져 `interrupted`로 닫힌 대상은 오류가 아니므로 `"reporting"`이다.
- AC-1.3 보고가 `done`·`failed`로 끝나거나, 위임이 `skipped`가 되거나, 보고 전달을 만들지 못하면 항목이 없어지고 `topic.updated`가 나간다. 계속 도는 상태로 남지 않는다.
- AC-1.4 항목이 하나도 없으면 키를 보내지 않는다. 기존 예시 중 Topic만 든 파일은 바뀌지 않는다. 판이 바뀐 뒤 첫 알림이 모든 주제에 쏟아지지 않는다(스냅숏에도 비어 있으면 키를 넣지 않는다).
- AC-1.5 값은 저장된 행만으로 계산한다. 다시 켤 때 돌던 대상은 `interrupted`로 닫히므로 보고가 만들어지면 `working`이 `reporting`으로 바뀐다. 복구에서 닫히거나 건너뛴 위임의 원래 주제도 알림이 나간다.
- AC-1.6 `filter=active`와 `counts.active`는 기다리는 주제를 포함하고 `done`은 뺀다. 이 판정은 `live`처럼 보관 여부를 보지 않는다(`counts`가 보관되지 않은 주제만 세는 것은 그대로). `Topic.status` 값, 이륙 규칙, 보관·삭제 규칙은 그대로다.
- AC-1.7 대상 주제가 원래 주제와 같은 위임은 항목을 만들지 않는다(주제 자신의 상태가 이미 보여 준다). 사용자가 실패한 대상 전달을 다시 시도한 것과 뒤이은 전달은 자동 보고가 없으므로 항목이 없다. 실패한 보고를 다시 시도하면 항목이 이벤트 한 번으로 돌아온다.
- AC-1.8 대상 주제가 든 프로젝트를 지워 위임 행이 함께 지워지면 다른 프로젝트에 있는 원래 주제의 `topic.updated`가 나간다.

**REQ-2 직원별 답 수(서버).** `Member.reply_count int`(항상 있는 키).
- AC-2.1 이 프로젝트에서 그 직원의 `done` 전달이 만든 서로 다른 답 메시지 수다. 끼워 넣은 전달은 같은 답이므로 한 번만 센다. 답이 없으면 0. 지워진 주제의 답은 세지 않는다.
- AC-2.2 구성원마다 질의하지 않고 프로젝트마다 묶음 질의 한 번으로 센다.

**REQ-3 주제 줄.**
- AC-3.1 일이 진행 중인 주제 줄에만 비행기가 돈다. 맡기고 기다리는 줄에는 제목 옆에 맡은 직원 사진이 있고(한 명 24pt, 여러 명 20pt 겹침, 최대 3명+`+N`), 직접 일하는 줄에는 사진이 없다. 다른 줄의 모습과 폭은 지금과 같다.
- AC-3.2 색·글자판: 작업 중 초록 `BOARDING`, 내 답 필요 호박 `PAGING`, 결과 도착 파랑(착륙 뒤 `ARRIVED` 또는 서버 상태), 실패 빨강 `ERROR`.
- AC-3.3 비행기 종류는 셋 중 하나가 일마다 정해진다(맡긴 일은 위임 id, 개발은 `job_id`, 직접 하는 일은 주제 id와 마지막 글 시각). 한 번 정해지면 앱을 켜 둔 동안 그 일이 끝날 때까지 바뀌지 않는다. 직접 일하다가 맡겨도, 스크롤로 줄이 사라졌다 나타나도 그대로다. 앱을 다시 켜면 진행 중인 일의 값으로 다시 정한다. 셋이 고르게 나온다.
- AC-3.4 내 답 필요는 그 주제의 대기 항목(`PendingBoard.items(forTopic:)`, 맡긴 글에서 생긴 것 포함)이나 `dev_link.attention`이 있을 때다. 이때 글자판은 `PAGING`이다. 직접 하는 일에서는 대기 항목이 주제 상태보다 먼저 와도 글자판이 `PAGING`으로 넘어갈 때 비행기도 함께 호박색이 된다(계약 8절은 맡긴 일이 있을 때만 앱이 단어를 바꾸게 한다). 고객 카드 승인만 기다리는 줄(대기 항목이 없는 `HOLDING`)은 여러 날 남을 수 있으므로 지금처럼 비행기 없이 `PAGING`만 보인다. 답하면 작업 중으로 돌아간다.
- AC-3.5 결과 도착은 보이는 줄에서 실제로 결과가 왔을 때만(3절 전환 표) 한 번 착륙한다. 목록을 처음 열거나 스크롤해 다시 나타난 줄, 다른 화면이 덮은 동안 끝난 줄에서는 재생하지 않는다. 기다림이 끝나 ACTIVE에서 빠지는 줄은 착륙을 보이지 않고 빠진다(목록 규칙 유지). 사용자가 멈췄거나 답 없이 끝난 일은 착륙하지 않고 비행기만 내린다.
- AC-3.6 실패는 고장 → 연기 → 회항 → 경고등 순서로 실제로 움직인다. 보고가 먼저 끝나도 장면을 끝까지 보인 뒤 내리고, 글자판도 그때 넘긴다. 실패 뒤에는 착륙을 재생하지 않는다. 직접 하던 일의 실패는 장면이 한 번 끝나면 비행기를 내리고 지금처럼 빨강 `ERROR` 글자판만 남긴다(오래된 오류가 계속 움직이지 않는다).
- AC-3.7 개발실에 맡긴 주제는 `dev_link`가 반영 전이면 같은 모습이고 사진은 팀장(`lead`)이다. `delayed`면 실패다.
- AC-3.8 동작 줄이기면 멈춘 비행기와 색 테두리로 상태가 보인다. 창이 안 보이거나, 설정 같은 다른 화면이 덮었거나, 줄이 스크롤 밖이면 그리기가 멈춘다. 초당 최대 30번 그린다. 비행 경로는 폭이 바뀔 때만 다시 계산한다.
- AC-3.11 어느 주제 줄에도 `RunLine`이 없고, 직원 카드의 작업 중 표시는 움직이지 않는 초록 테두리다. 허락·질문 대기(호박)와 오류(빨강) 테두리, 접근성 라벨은 그대로다. 쓰는 곳이 없어진 `RunLine`과 `OrbitBorder`는 지운다.
- AC-3.9 맡기고 기다리는 줄의 접근성 라벨에 "○○에게 맡기고 기다리는 중"이 붙는다. 비행기는 누르기를 막지 않는다.
- AC-3.10 맡기고 기다리는 동안 채팅 위 기본 탑승권과 밝은 화면의 한 줄 머리도 `DEPARTED`가 아니라 기다림의 상태(`TopicWaiting.status`)를 쓴다. 머리가 원래 쓰는 단어(`HOLDING`·`DELAYED`)와 개발 탑승권(`DevPassHeader`)은 바꾸지 않는다.

**REQ-4 프로젝트 칸.** 시안 1 '나란히 겹치기'.
- AC-4.1 사진은 앞에서부터 42·32·25pt, 최대 3장을 겹치고 나머지는 `+N`이다. 한 명이면 42pt 한 장.
- AC-4.2 순서: 답 수가 모두 0이면 이름 가나다순. 아니면 답 수가 가장 많은 한 명이 맨 앞, 나머지는 가나다순. 답 수가 같으면 가나다순으로 앞인 사람, 이름도 같으면 프로필 이름순이다.
- AC-4.3 고리는 지금 일하거나 답을 기다리거나 오류인 직원 사진에 붙고 순서는 바뀌지 않는다. 프로젝트 상태가 `DEPARTED`·`OPEN`이면 직원에게 옛 오류가 남아 있어도 고리와 `+N` 색을 그리지 않는다. 숨은 직원이 여럿이면 `+N` 색은 내 답 필요 > 오류 > 작업 중 순이다. 새 답 도착(`gate.isArrived`)은 칸 테두리를 파랑으로 하고, 답한 직원을 앱이 아는 경우 그 사진에도 고리를 붙인다. 급한 상태에서는 그 상태의 모습과 안 읽음 점을 유지한다. 지금 보는 칸은 호박 테두리를 유지하고 도착은 사진 고리와 글자판으로만 보인다.
- AC-4.8 결과 도착 움직임: 상태가 새 답 도착으로 바뀌는 순간 한 번, 고리가 0.6초에 한 바퀴 닫히고(답한 직원을 알 때), 사진이 1.16배로 톡 튀었다 돌아오고, 글자판이 한 칸씩 넘어가며, 칸에 파란 빛이 한 번 지나간다. 그 뒤 읽을 때까지 4초에 한 번 옅은 물결만 되풀이하고, 읽으면 멈춘다. 앱을 켤 때 이미 도착해 있던 칸은 한 번짜리 장면 없이 물결만 보인다. 동작 줄이기에서는 파란 고리와 테두리만 보인다. 답한 직원을 모르면 고리·물결 대신 칸 테두리로 같은 신호를 준다.
- AC-4.4 글은 세 줄: `G1 · 주제 N`, 이름, 상태 글자판. 고정 핀과 `보는 중`은 첫 줄 오른쪽에 남는다. 자리가 모자라면 `보는 중`이 작은 기호로 먼저 줄고 다음에 `주제 N`이 줄며 `G번호`는 줄지 않는다(실제 칸 폭 212에서 사진 셋이면 글 자리는 약 106pt). 선택됨 접근성 표시는 유지한다. 급한 상태의 안 읽음 점, 문맥 메뉴, 끌어 놓기, 접근성 라벨은 유지한다. 라벨에 맨 앞 직원 이름을 더한다.
- AC-4.5 쉬는 프로젝트는 색·움직임이 없다. 고리·테두리·`+N` 색은 밝은 화면용으로 더 진한 값을 따로 둔다(파랑 `0x2F6FB5`, 어두운 화면 `0x75BAFF`, 빨강도 밝은 화면은 진하게. `GatesView.swift` 안에 둔다). 글자판 색은 그대로다. 열 폭 216(칸 212)에서 넘치지 않는다. 지금 칸 아래의 흐르는 줄(`RunLine`)은 고리로 바꾸고 이 칸에서 없앤다.
- AC-4.6 예전 서버(키 없음)에서는 답 수를 0으로 읽어 가나다순이다.
- AC-4.7 두 화면 모두 기기에서 올린 직원 사진이 보인다(`agentPhotoClient` 환경 값 연결).

## 2. 계약(먼저 `contract:` 커밋)
- 5절 **Topic**: 선택 필드 `waiting_on?: [{delegation_id str, profile str, topic_id str, state "working"|"reporting"|"failed"}]`. 만든 순서. 항목이 없으면 키를 생략한다. 클라이언트는 모르는 `state`를 `working`으로 읽고, 읽지 못한 항목은 버린다.
- 5절 **Member**: `reply_count int`(REQ-2 정의).
- 0.3절 이벤트 변형 파일 목록과 `GET /topics/{topic_id}` 행의 예시 목록에 새 파일을 적는다.
- 6절 주제 목록의 `filter`·`counts`: `waiting_on`이 있으면 ACTIVE(보관 여부는 보지 않음). 6절 **위임과 자동 보고**에 알림 시점(맡긴 직후, 대상 끝, 보고 끝, 건너뜀, 대상 프로젝트 삭제, 시작 복구)과 AC-1.7의 예외.
- 8절 **개발 결정 대기의 상태 단어(클라이언트 규칙)**를 아래 3절의 순서로 바꾼다. 11.3절 `topic.updated`가 나가는 값 목록에 `waiting_on`을 더한다(`reason: "status"`). 11.4절에 순서 항목을 더한다: 맡김은 대상 `topic.updated`(`created`, 새 주제일 때)와 원래 주제 `topic.updated` 뒤에 대상의 사용자 `message.created`. 대상 끝은 대상의 완료·상태 이벤트 뒤에 원래 주제의 `agent.status`와 `topic.updated`. 실제 코드의 순서를 시험으로 확인한 뒤 적는다.
- 예시: Member가 든 16개에 `reply_count`를 더하고, 새 예시 2개 `plugin/topics-get-waiting.json`(http), `plugin/event-topic-updated-waiting.json`(event 변형, `events.sse`에는 넣지 않음). 14절 목록과 15절 기록의 파일 수를 맞춘다(전체 490 → 492). `contract_version`은 그대로다.

## 3. 갈래 사이에 고정하는 약속
- HejoCore 타입(기반 커밋): `public struct WaitingOn: Sendable, Equatable, Codable { delegationID, profile, topicID: String; state: WaitingState }`, `public enum WaitingState: String { case working, reporting, failed }`, `Topic.waitingOn: [WaitingOn]`(기본 `[]`, 비면 인코딩 때 키 생략), `Member.replyCount: Int`(기본 0, 초기화 인자의 맨 끝에 기본값, 키가 없으면 0). `Topic.hasOpenWork: Bool`(`waitingOn`이 있거나 반영 전 `devLink`가 있음, 보관 여부를 보지 않음)과 `Topic.isDelegating: Bool`(`hasOpenWork`이고 보관되지 않음, 화면용).
- `Topic.boardStatus` 순서: 보관됨 → `status`. `devLink.attention` 있음 → `.paging`. `status`가 `.holding`·`.paging` → `status`. `waitingOn`에 `failed`가 있거나 개발이 `delayed` → `.delayed`. `isDelegating` → `.boarding`. 그 밖 → `status`. (보고가 도는 동안 원래 주제는 늘 `BOARDING`이므로 실패를 그보다 먼저 본다. 맡긴 직원이 일하는 동안은 헤드 자신의 옛 `DELAYED`보다 작업 중이 먼저다.) 비행기 장면은 이 값에서 정해 색과 글자판이 어긋나지 않게 한다. 대기 항목이 있으면 `TopicWaiting.status`가 `.paging`으로 덮는다.
- `TopicFilter.includes(_: Topic)`(C1): ACTIVE에 `hasOpenWork`를 포함한다(서버와 같은 규칙). `isDelegating`을 쓰면 보관할 때 개수가 틀린다. `EventReducers`는 보관된 주제의 상태·담당·이름 이벤트에서 개수를 바꾸지 않게 고친다.
- 비행기 타입(기반 커밋, `Terminal/WaitingFlight/WaitingFlightTypes.swift`). HejoCore와 앱 모델을 모른다.
  - `struct WaitingInput: Equatable, Sendable { key: String; kind: Kind(.direct|.delegation|.development); phase: Phase(.none|.working|.asking|.reporting|.failed); settled: Bool; answerSeq: Int; endedWithAnswer: Bool }`. `settled`는 직접·위임이면 `status`가 DEPARTED이고 보관되지 않음, 개발이면 짝이 `departed`. `answerSeq`는 그 주제에서 끝난 답의 마지막 순번(`ReplyReadTracker.latestAnswerSeq(topicID:)`, 없으면 0)이다. 끝난 답의 이벤트가 주제 이벤트보다 먼저 오므로 답이 왔는지를 가릴 수 있다. `endedWithAnswer`는 가장 나중에 끝난 직원 글이 답인지다(중단·실패한 글이면 거짓). `phase`가 `.none`이면 `key`는 빈 글자이고 트래커가 앞서 기억한 `key`를 쓴다.
  - `enum FlightCraft: CaseIterable, Sendable { liner, jet, sst }`, `enum WaitingScene: Sendable { working, asking, landing, failed }`.
  - `struct WaitingFlightPlaying: Equatable, Sendable { scene: WaitingScene; craft: FlightCraft; startedAt: TimeInterval }`(시각은 `Date.timeIntervalSinceReferenceDate`).
- 비행기 그림(F1): `WaitingFlightLayer(playing: WaitingFlightPlaying?, anchorX: CGFloat?, visible: Bool)`. `anchorX`는 사진 중심이다. 사진이 없으면(`nil`) 내 답 필요는 사진 둘레 대신 줄 전체를 호박색으로 천천히 돌고, 착륙은 제목 칸 오른쪽 끝에 내려앉아 사라진다. 받은 장면을 시각에 맞춰 그리기만 하고 전환을 판단하지 않는다. 장면 길이는 `WaitingFlightTiming`(기반 커밋)의 상수를 쓴다: `landingFlip` 1.5초, `landingEnd`, `failureBreak` 1.2초(고장), `failureFlip` 1.9초(글자판), `failureEnd`, `reappearGrace` 0.3초. 시안에서 옮긴 값이며 F1과 T1이 같은 상수를 본다.
- 장면 전환(T1): `struct WaitingFlightTracker: Equatable`. 순수 값이며 시각은 밖에서 넣는다.
  - `mutating func update(_ input: WaitingInput, visible: Bool, now: TimeInterval)`, `mutating func advance(now: TimeInterval)`(때가 된 전환 처리), `var playing: WaitingFlightPlaying?`, `var nextDeadline: TimeInterval?`(다음 `advance`를 부를 때), `var holdsWord: Bool`(착륙·실패 장면 동안 글자판을 앞 단어로 붙잡음).
  - `FlightCraft.pick(for key: String) -> FlightCraft`: FNV-1a 64비트를 3으로 나눈 나머지. Swift `hashValue`는 실행마다 달라 쓰지 않는다. 트래커는 `(kind, phase)`가 바뀔 때의 `answerSeq`를 기준값으로 기억하고, 그보다 커졌으면 '답이 왔다'로 본다. 위임은 여기에 더해 `reporting`에서 끝났고 `endedWithAnswer`여야 한다(맡겼다는 헤드의 답은 결과가 아니다). 여러 명을 기다리면 처음 정한 비행기를 모두 끝날 때까지 쓴다. `reporting`은 작업 중과 같은 모습이다. 전환 표는 다음과 같다.

| 직전 | 새 상태 | 결과 |
| --- | --- | --- |
| 직접 `working`·`asking` | `none`, `settled`, 답이 왔음 | 착륙 |
| 위임 `reporting` | `none`, `settled`, 답이 왔음 | 0.3초 뒤에도 없으면 착륙(재시작 때 항목이 잠깐 사라졌다 돌아오는 것을 거른다) |
| 개발 `working`·`asking` | `none`, `settled` | 착륙 |
| 직접 ↔ 위임 ↔ 개발 | 일이 이어짐 | 비행기를 그대로 두고 장면만 바꾼다 |
| 직접·위임 | `none`, 답이 오지 않음(중단) | 비행기만 내린다 |
| 위임 `working`·`asking` | `none`(건너뜀) | 맡겼다는 답이 왔어도 비행기만 내린다 |
| 아무 상태 | `none`, `settled` 아님 | 비행기만 내린다(글자판이 서버 상태를 보임) |
| 직접 `working`·`asking` | `failed`(`DELAYED`) | 실패 장면을 한 번 보이고 내린다 |
| 없음(처음 열었을 때) | 직접 `failed` | 아무것도 재생하지 않음 |
| `failed` | `none` | 실패 장면을 끝까지 보이고 내린다. 착륙 없음 |
| 위임 `failed`(장면이 도는 중) | 남은 위임이 `working` | 실패 장면과 실패한 직원의 사진을 끝까지 보인 뒤 작업 중으로 돌아간다. `asking`이면 바로 바꾼다 |
| 보이지 않는 동안의 모든 전환 | | 재생 없이 마지막 모습으로. 다시 보여도 재생하지 않음 |

- 주제 → 비행기 입력(T1): `enum TopicWaiting { static func input(for: Topic, hasPending: Bool, answerSeq: Int) -> WaitingInput; static func status(for: Topic, hasPending: Bool) -> TopicStatus; static func profiles(for: Topic) -> [String] }`. `profiles`는 만든 순서로 중복 없이, 개발 짝의 팀장(`lead`)까지 담는다. `kind`는 `waiting_on` → 개발 짝 → 직접 순으로 정한다. 직접은 `status`가 `BOARDING`이면 `.working`, `hasPending`이면 `.asking`, `DELAYED`이면 `.failed`, 그 밖은 `.none`이다. 보관된 주제는 `.none`이다.
- 줄의 비행 기억(R1): 트래커는 줄이 아니라 화면 모델이 주제 id별로 들고 있어(`TerminalModel.waitingFlights`) 줄이나 안내판이 다시 만들어져도, 라이트 모드에 다녀와도 비행기가 바뀌지 않는다. 끝난 주제의 것은 목록에 없더라도 `topic.updated`로 지운다. 이벤트를 놓쳤을 수 있으면(다시 연결) 새로 읽은 목록에 없는 것을 버리고, 다른 서버로 옮기면 모두 비운다.
- 보임(R1): `창 보임(WindowVisibilityReader) && isEnabled && 스크롤 영역과 겹침`. 다른 화면이 덮을 때 채팅은 내려가지 않고 밀려나 `disabled`만 되므로 셋을 모두 본다. `TimelineView`의 멈춤도 같은 값을 쓴다. 창 보임은 안내판에서 한 번만 읽어 줄에 넘긴다.
- 맡은 직원의 이름(R1): 원래 프로젝트의 직원이 아닐 수 있으므로 앱이 아는 직원 목록에서 찾고, 없으면 프로필 이름을 쓴다.
- 답한 직원(T1): `ReplyReadTracker.unreadAuthors(projectID:) -> Set<String>`. 안 읽은 답의 작성자를 기억하고 읽거나 지우면 잊는다. 기반 커밋이 빈 집합을 돌려주는 자리 표시와 `TerminalModel.unreadAuthors(projectID:)`를 만든다. G1은 `GateBox`에 기본값 `[]`인 `unreadAuthors` 인자를 두고 모델 값을 넘긴다.
- 직원 순서(G1): `enum GateCrew { static func ordered(_ members: [Member]) -> [Member] }`, 한국어 정렬을 고정한다.
- 프로젝트 칸 수치(G1): 높이 72, 안쪽 여백 앞 11·뒤 8, 사진과 글 사이 8, 겹침 11·9, 고리는 사진 밖 3.5·굵기 2.5, `+N`은 사진 묶음 오른쪽 아래에 얹어 폭을 늘리지 않는다.
- 장면 수치(시안): 줄 40pt 안에서 위아래 2pt 안쪽 둥근 칸(반지름 8). 여객기 한 바퀴 5초·한 줄 자취, 제트기 3.4초·두 줄 자취와 불꽃, 초음속기 4초·두 줄 자취와 충격파. 내 답 필요는 사진 둘레 반지름 18 대기 비행. 착륙 경로 `M-14 -12C70 -10 110 36 175 36H248`, 글자판은 1.5초 뒤 넘김. 실패는 1.2초에 고장, 1.9초에 돌아서며 글자판 넘김, 4.5초에 멈춤, 7.5초에 끝, 회항 경로 `M4 3H224C250 3 258 22 243 22C228 22 230 3 204 3H26`. 경로 x는 시안의 줄 폭 371 기준이므로 실제 폭에 맞춰 늘린다.

## 4. 책임과 흐름
- 위임 표 읽기는 `head/memory_store.py`만 한다(`waiting_on(topic_ids)` 묶음 질의). `Views`는 `runtime.py`의 `_build_head`가 `head_links` 옆에서 넣어 주는 읽기 함수만 부르고(`dev_links` 자리는 시작 복구보다 늦어 쓰지 않는다) head 표를 모른다. 실패하면 기다림 없음으로 본다.
- 알림은 `Announcer`의 비교 하나로만 낸다. 부르는 곳: `HeadDesk._send`(커밋 뒤 원래 주제), `engine._finish`(헤드 처리 뒤, 그 전달을 대상·보고로 가진 위임의 원래 주제), 시작 복구(`catch_up` 뒤, 열린 위임과 이번에 닫힌 위임의 원래 주제. 닫힐 것은 `catch_up` 전에 모아 둔다), `service.delete_project`(지우기 전에 원래 주제를 모으고 커밋 뒤 알림).
- 유지할 계약: `Topic.status`의 값과 이륙 규칙, 보관·삭제 규칙, 이벤트 이름, `contract_version`, 예전 서버(키 없음)와의 호환, 목록 정렬.
- 기존 경로 판정: `boardStatus`·필터 규칙은 통합(개발 짝과 같은 자리), 주제 줄의 `RunLine`은 직접 일하는 줄과 기다리는 줄 모두 비행기로 교체, 프로젝트 칸의 `RunLine`과 작은 사진 묶음은 교체, 직원 카드의 `OrbitBorder`는 멈춘 테두리로 교체. 쓰는 곳이 없어진 두 부품은 통합 때 제거한다(지금 쓰는 곳은 이 세 곳뿐이다).
- 대안: (가) 앱이 메시지의 `sent`·`report` 줄로 추측 — 열지 않은 주제를 모르고 건너뛴 위임이 영원히 돌아 기각. (나) `Topic.status`를 `BOARDING`으로 바꾸기 — 이륙·중단·보관 판정과 음성 통화 조용함 판정에 영향이 퍼져 기각.

## 5. 갈래
병렬 갈래: 있음. 여섯 갈래가 모두 동시에 시작하고 선행 사슬은 없다.

**먼저 이 대화가 순서대로 만드는 두 커밋**
1. `contract:` 커밋: 2절. `docs/api-contract.md`와 `docs/api-examples/`만.
2. 기반 커밋: 3절의 공통 타입과 자리 표시. `Models/WaitingOn.swift`(새 파일), `Models/Resources.swift`, `Models/DevLink.swift`(`boardStatus`), `WaitingFlightTypes.swift`, `TerminalModel.unreadAuthors`·`latestAnswerSeq(topicID:)`. 갈래가 채울 `WaitingFlightLayer`(빈 화면), `WaitingFlightTracker`(장면 없음), `TopicWaiting`(지금 상태 그대로), `ReplyReadTracker.unreadAuthors`(빈 집합)는 서명만 있는 자리 표시로 두어 각 갈래가 홀로 빌드된다. 앱과 HejoCore가 빌드되는 것을 확인하고 갈래를 시작한다. 갈래 시작 뒤에는 서명을 바꾸지 않는다. 바꿔야 하면 갈래가 멈추고 이 대화에 보고한다.

경로 줄임: `T/` = `apps/macos/HejoApp/Sources/HejoApp/Terminal/`, `X/` = `apps/macos/HejoApp/Tests/HejoAppTests/`, `K/` = `apps/macos/HejoCore/`.

| 갈래 | 내용 | 담당 파일 | 난이도 |
| --- | --- | --- | --- |
| P1 | 서버: REQ-1·REQ-2, 예시 검사기, 시험 | `plugin`, `scripts/check-examples.py` | 어려움 |
| C1 | HejoCore 필터·이벤트 반영, 모델·상태 단어 시험, 예시 시험 | `K/Sources/HejoCore/Models/Statuses.swift`, `K/Sources/HejoCore/Events/EventReducers.swift`, `K/Tests` | 보통 |
| F1 | 비행기 세 종류와 네 장면 그림(AC-3.2·3.6·3.8) | `T/WaitingFlight/Drawing`, `X/WaitingFlight/Drawing` | 어려움 |
| T1 | 순수 판단: 장면 전환, 비행기 고르기, 주제 → 입력, 답한 직원 기억(AC-3.3~3.5·3.7) | `T/WaitingFlight/WaitingFlightTracker.swift`, `T/Logic/TopicWaiting.swift`, `T/Logic/ReplyReadTracker.swift`, `X/WaitingFlight/WaitingFlightTrackerTests.swift`, `X/Terminal/TopicWaitingTests.swift`, `X/Terminal/ReplyReadTrackerTests.swift` | 보통 |
| R1 | 주제 줄 화면: 비행기·사진 묶음·글자판·라벨, 직원 카드의 멈춘 테두리(AC-3.1·3.2·3.8·3.9·3.11·4.7) | `T/Views/CenterView.swift`, `T/Views/WaitingCrew.swift`, `T/Model/WaitingFlightStore.swift`, `X/Terminal/WaitingRowTests.swift`, `X/Terminal/CenterMinimumWidthTests.swift`, `X/Header/DevPassHeaderTests.swift` | 보통 |
| G1 | 프로젝트 칸(REQ-4) | `T/Views/GatesView.swift`, `T/Logic/GateCrew.swift`, `X/Terminal/GateCrewTests.swift`, `X/Terminal/GatePresentationTests.swift`, `X/Terminal/ControlRoomLayoutTests.swift` | 보통 |

- 이 대화만 고치는 공유 파일: 계약·예시, 기반 커밋의 HejoCore 모델 세 파일, `WaitingFlightTypes.swift`, `TerminalModel.swift`, `Views/Components.swift`(`RunLine`·`OrbitBorder` 제거), `ChatView.swift`(AC-3.10), `BoardPresentation.swift`, `ChatHeaderTests.swift`, `BoardPresentationTests.swift`, 새 `X/Terminal/WaitingFlowTests.swift`(통합 시험), `CHANGELOG.md`, 이 폴더.
- **작업 폴더:** 앱 갈래 넷이 한 빌드 묶음(HejoApp)을 함께 고치므로 한 폴더에서 동시에 작업하면 서로의 만드는 중인 코드에 빌드가 깨진다. 갈래마다 기반 커밋에서 worktree와 브랜치(`hejo/hwf-<갈래>`)를 만들고, 갈래는 자기 브랜치에 커밋한다. 이 대화가 담당 밖 파일이 바뀌지 않았는지 확인한 뒤 `hejo/head-wait-flight`로 모은다. 내가 만든 임시 worktree만 통합 확인 뒤 지운다.
- 하위 에이전트 지시에는 이 문서, 담당 파일, 맡은 AC, 시안 원본의 전체 경로(F1·R1·G1), "담당 파일은 Write/Edit로만 수정한다. 셸로 파일을 고치지 않는다", 실제 `~/.hermes`·키체인 접근 금지, `git push` 금지를 넣는다.
- 갈래는 담당 시험만 돌린다(앱은 `bash scripts/test-app.sh --filter …`). 앱 전체 시험을 여섯이 동시에 돌리면 컴퓨터가 밀려 시간 초과로 거짓 실패가 난다. 전체 시험은 통합 뒤 이 대화가 돌린다.
- 기반 커밋 뒤 갈래가 끝날 때까지 실패가 예상되는 시험: `DevPassHeaderTests`의 줄 단어 한 건(R1이 고침), `DevLinkTests`의 `boardStatus`와 예시 수(C1), `test_contract_examples.py`의 예시 수와 재생(P1).
- 더 나누지 않은 이유: P1은 위임 조회·필터·알림이 `views.py`·`engine.py`·`head/`의 같은 흐름이고 시험도 함께 봐야 한다. 답 수는 질의 한 개라 따로 떼면 `views.py`와 예시 시험이 겹친다.

## 6. 검증
- P1: 새 시험이 AC-1.1~1.6·2.1~2.2를 상태별로 확인. 이벤트 순서와 개수(같은 값이면 이벤트 없음)까지 본다. 사용자 중단, `sent`+실행 중과 `reporting`+실행 중 재시작, 대상 다시 시도, 보고 다시 시도, 자기 주제에 맡김, 대상 프로젝트 삭제를 넣는다. 예시 수 고정값은 http 409·event 16으로 고친다. `bash scripts/test-plugin.sh` 전체, `python3 -I scripts/check-examples.py`.
- C1: 기반 커밋의 모델도 여기서 시험한다. 키 없음·모르는 `state`·깨진 항목·빈 배열, `boardStatus` 전체 조합 표, 이벤트 반영 때 ACTIVE·DONE 개수. 조합 표에는 `BOARDING`+`failed`, `DELAYED`+`working`을 넣는다. 기다리는 주제와 개발 짝 주제의 보관·보관 해제, 보관된 주제의 기다림 종료를 세 필터에서 본다. 예시 수는 426·16·401, `DevLinkTests`의 `boardStatus` 기대값을 새 규칙으로 고친다. HejoCore 전체 시험.
- F1: 두 시각의 그림이 서로 다름(네 장면 × 세 비행기, 실패 장면이 멈춘 그림이 아님), 동작 줄이기에서는 같음, `visible`이 거짓이면 그리지 않음, 줄 밖 그림 없음, 상태마다 색 확인, 폭 280·371·560.
- T1: 같은 id면 같은 비행기, 임의 id 3,000개에서 각 28~39%, 3절 전환 표의 모든 줄(화면 밖에서 끝난 뒤 다시 보임, 0.3초 안에 돌아옴, 답 전에 멈춤, 직접 일하다 맡김 포함), `TopicWaiting`의 조합(직접·위임·개발·둘 다·보관·대기 항목·고객 카드 대기), 작성자 기억과 지움.
- R1: 쉬는 줄의 그림과 폭이 지금과 같음, 직접 일하는 줄은 비행기만 있고 사진이 없음, 직원 카드는 작업 중에 두 시각의 그림이 같고 초록 테두리가 있음, 줄을 다시 만들어도 같은 비행기, 사진 1·2·3·5명, 긴 제목, 라벨, 장면을 직접 넣은 줄의 글자판. `CenterMinimumWidthTests.departuresBoardHasNoCrewColumn`은 '늘 보이는 직원 열이 없다'는 뜻을 지키며 고친다. `DevPassHeaderTests`의 줄 단어는 `BOARDING`으로 고친다.
- G1: 순서 표(0명 답, 동점, 한글·영문 이름), 사진 1·2·3·5명, 숨은 직원이 일할 때, `DEPARTED` 프로젝트의 오류 직원, 보는 중이면서 안 읽음, 칸 212에서 `G12 · 주제 128`+핀+`보는 중`+사진 셋, 밝고 어두운 화면. 도착 장면은 한 번만 재생되고 처음 열 때는 재생되지 않음.
- 통합(이 대화): `WaitingFlowTests`가 실제 트래커와 줄을 이어 직접 일함 → 답 도착, 직접 일함 → 중단, 직접 일함 → 맡김 → 내 답 필요 → 도착, 실패, 건너뜀을 이벤트로 재현한다. 채팅 머리의 상태(AC-3.10). 고치지 않고 지킬 시험: `InstagramBoardTests`(`DepartureRow` 안에 `Circle()` 금지 → 사진 묶음은 별도 뷰), `DevFlipTests`(`ChatView`의 `.devLink` 두 번, `.departed`·`link.status` 금지 → 계산은 `TopicWaiting`에). `CenterView`·`GatesView`를 그리는 시험은 메모리 `agentPhotoStore`를 넣어 실제 키체인을 읽지 않게 한다. 서로 기대지 않는 전체 검사(`bash scripts/test-app.sh`, `bash scripts/test-plugin.sh`, HejoCore 전체 시험, `python3 -I scripts/check-examples.py`, `bash scripts/check-private.sh`)를 모두 통과시킨다. 통합본은 구현하지 않은 눈으로 한 번 더 검토한다.
- 실제 앱 확인: 임시 `HERMES_HOME`의 시험 서버로 직접 일함 → 도착, 맡김 → 내 답 필요 → 도착 → 실패를 화면으로 본다. 안내판과 직원 카드에서 비행기 말고 움직이는 것이 없는지 본다. 창을 가렸을 때 CPU가 쉬는지, 기다리는 줄 5개에서 스크롤이 끊기지 않는지 본다. 실제 `~/.hermes`는 쓰지 않는다.

## 7. 하지 않는 것
Hermes 본체, 저장 표 추가, 새 상태 단어, 레이더 추적, 웹앱 화면, 주제 정렬 변경, 버전 올리기, 푸시·릴리스.

## 8. 남은 위험
- 서버 플러그인을 올리지 않으면 비행기는 직접 일하는 주제와 개발 주제에만 나오고 프로젝트 칸의 사진은 가나다순이다.
- 헤드가 맡기는 순간의 이륙 표시(활주로)는 지금처럼 난다. 바꾸려면 따로 정한다.
- 칸 높이가 63에서 72로 커져 한 화면에 보이는 프로젝트가 조금 준다.
- 이벤트를 놓친 채 다시 연결되면 답이 왔어도 착륙 장면 없이 비행기만 내려갈 수 있다. 글자판과 안 읽음 표시는 맞다.
- 헤드가 다른 프로젝트에 맡긴 주제가 일반 프로젝트에 있으면 주제 줄은 `BOARDING`이어도 그 프로젝트 칸은 서버의 프로젝트 상태를 그대로 보인다.

## 9. 계획 검토 반영(2026-12-24)
서버·앱 공통·프로젝트 칸 세 관점에서 `origin/main` 코드와 대조했다. 지적 25건(겹침 포함, 막는 문제 1건)을 모두 처리했다. 그 뒤 진행 방식이 병렬개발로 정해져 갈래를 넷(선행 1)에서 여섯(선행 없음)으로 다시 나눴고 요구와 수락 기준은 그대로다. 처분이 제안과 다른 것은 둘이다.
- 채팅 위 탑승권: 단어 체계를 바꾸자는 제안 대신, 기다리는 동안의 상태만 같게 하고 원래 단어는 유지한다(AC-3.10). 요청 밖의 화면까지 바뀌지 않게 하려는 것이다.
- 사용자가 멈춘 보고: 계약을 더 늘리지 않는다. 처음에는 남은 위험으로 받아들였으나, 앱이 이미 받는 끝난 답의 순번으로 가리게 되어 위험에서 뺐다(3절 전환 표).

## 10. 미확정과 사용자 확인
- 미확정: 없음. `landingEnd`와 `failureEnd`의 값은 기반 커밋 때 시안 원본에서 옮긴다.
- 사용자 확인(2026-12-24): 0절의 승인과 함께, 도착 애니메이션을 포함한 시안 v9와 이 계획의 요구에 동의했다.
