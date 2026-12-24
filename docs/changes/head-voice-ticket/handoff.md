# 헤드가 맡긴 일의 말하는 탑승권(채팅 위임 줄)

## 0. 기준
- 시작 조건: `docs/changes/head-wait-flight/`(비행기 작업)의 통합 커밋이 만들어진 뒤 시작한다. 이 작업은 그 작업의 `Topic.waiting_on`과 같은 색·상태 규칙 위에 선다. **base_commit은 그 통합 커밋이며 시작할 때 전체 해시를 여기에 적는다**(지금 미정, 착수 차단 조건).
- 조사 기준: `162eb7858957f62ade003aa921195a0ebeb81680`(origin/main, HEJO 0.8.13). 비행기 작업은 이 커밋 위에 문서만 있고 구현은 시작 전이다. 시작할 때 3절의 이름과 5절의 담당 파일이 통합 커밋과 맞는지 다시 확인한다.
- 작성일 2026-12-24. 브랜치 `hejo/head-voice-ticket`, worktree 분리. 위험도: 일반(계약에 선택 정보 둘 추가, 저장 형식·권한·기존 값 변경 없음). 되돌리기는 커밋 되돌림으로 충분하다. 변경 성격: 의미 변경.
- 공식 문서: `docs/api-contract.md`(5절), `docs/ARCHITECTURE.md`, `AGENTS.md`.
- 화면 기준: 저장소 밖 로컬 시안 `delegation-card-v4.src.html`의 **1번 '목소리 바코드'**(클래스 `k1`). 전체 경로는 갈래 지시문으로만 전한다. 시안에는 사용자 화면에서 온 글이 있으므로 저장소에 넣거나 시험·문서에 옮기지 않는다.
- 결과 도착과 실패의 화면 기준은 로컬 시안 v6 `delegation-card-v6.src.html`이다. 결과 도착은 '뒤집히는 조각'(클래스 `FP`), 실패는 5번 '경고등 뒷면'(클래스 `R5`). 둘 다 2026-12-24 사용자 확정. 나머지 상태는 v4 1번 그대로다.
- 사용자 결정(2026-12-24): 목소리 바코드로 확정(앞서 고른 도장 여권을 대신함), 펫이 아니라 직원 사진, 채팅 자리를 많이 차지하지 않게 작게.

## 1. 요구와 수락 기준
**REQ-1 탑승권.** 헤드의 답 아래에서, 맡긴 일이 끝나고 헤드의 보고까지 끝날 때까지 직원이 지금 하는 일을 말한다.
- AC-1.1 위임 줄의 `id`와 같은 항목이 그 주제의 `waiting_on`에 있을 때만 탑승권(높이 44)이다. 없으면 REQ-2의 접힌 줄이다. 줄이 있다는 것만으로 작업 중이라고 추측하지 않는다.
- AC-1.2 상태마다 색·말·오른쪽 조각이 다르다. 판정은 3절의 표 하나로만 한다.

| 상태 | 색 | 말 | 오른쪽 조각 | 사진 |
| --- | --- | --- | --- | --- |
| 작업 중 | 초록 | 지금 단계(3절 말 표) | 편명 + 움직이는 바코드 | 말하듯 까딱임 |
| 내 답 필요 | 호박 | "이거 해도 될까요?", 질문이면 "여쭤볼 게 있어요" | 편명 + `PAGING` | 통통 뜀, `!` |
| 결과 도착 | 파랑 | "다 했어요, 결과 보세요" | 조각이 위아래로 한 바퀴의 절반 뒤집히며 상태색으로 꽉 찬 뒷면에 `✓`와 `ARRIVED` | `✓`, 한 번 폴짝 |
| 실패 | 빨강 | "앗, 여기서 막혔어요" | 결과 도착과 똑같이 뒤집히고, 빨간 뒷면에 경고 세모와 `ERROR`, 위아래 빗금 띠. 뒤집힌 뒤 두 번 깜빡이고 켜진 채 멈춤 | 흐린 회색, `!`, 살짝 기운 채 멈춤 |
| 멈춤 | 회색 | "여기서 멈췄어요" | 편명 + 멈춘 바코드 | 움직임 없음 |

- AC-1.3 말은 실제로 진행 중인 가장 최근 단계다. '생각'은 답을 쓰는 동안에도 끝나지 않으므로 단계로 치지 않는다(번호판과 같은 규칙). 진행 중인 단계가 없으면 "일하고 있어요"다. 바뀐 말은 적어도 1.5초 보이고, 그 사이에 여러 단계가 지나가면 마지막 것만 말한다(글이 번쩍이지 않게).
- AC-1.4 앱을 나중에 켜거나, 주제를 나중에 열거나, 연결이 끊겼다 이어져도 지금 단계를 말한다. 읽지 못하면 "일하고 있어요"이고 오류 안내는 띄우지 않는다.
- AC-1.5 직원이 같은 주제에서 다른 일을 하고 있으면 그 일의 단계를 말하지 않는다(전달 번호가 같은 답만 쓴다).
- AC-1.6 조각이 뒤집히는 움직임은 화면이 보이는 동안 상태가 바뀐 때에만 한 번 보인다. 옛 대화를 열거나, 스크롤해 다시 나타나거나, 앱을 다시 켠 때는 끝난 모습으로 보인다. 움직임을 보인 위임 id를 기억해, 다시 연결할 때 옛 이벤트가 재생되어 상태가 되돌아갔다 와도 같은 위임에서 두 번 움직이지 않는다.
- AC-1.7 한 답에서 여러 명에게 맡겨도 탑승권은 한 줄이다. 나머지 직원은 가운데 오른쪽 20pt 사진(상태색 고리)으로 최대 3명, 그 뒤는 `+N`. 앞자리는 내 답 필요 > 실패 > 결과 도착 > 멈춤 순으로 고정하고(같으면 맡긴 순서), 모두 작업 중이면 3초마다 돌아가며 말한다. 먼저 보고까지 끝난 직원은 탑승권이 있는 동안 고리 없는 작은 사진으로 남는다.
- AC-1.8 탑승권을 누르면 앞에 나온 직원의 주제로, 작은 사진을 누르면 그 직원의 주제로 간다(지금의 `openTopic`). 누르는 순간의 앞자리를 기준으로 한다.
- AC-1.9 설정 '도구·스킬 표시'가 끔이면 작업 중의 말은 늘 "일하고 있어요"다. 요약·자세히는 같은 모습이고 검색어·파일 이름 같은 내용은 싣지 않는다.

**REQ-2 접힌 줄.** 보고까지 끝났거나 상태를 모르는 줄은 높이 26 한 줄이다.
- AC-2.1 넘긴 줄은 `사진 20 · 이름 · 편명 제목 ›`, 보고 줄은 앞에 "자세히 보기"가 붙는다. 제목이 비면 편명만. 상태 색이나 도장은 없다.
- AC-2.2 보고 줄 아래 '결제 후 화면' 사진은 지금 그대로다.
- AC-2.3 한 답의 줄이 여럿이면 탑승권이 있는 동안 넘긴 줄은 모두 탑승권 안에 있고, 모두 끝나면 줄마다 접힌 줄이 된다. 보고 줄은 늘 접힌 줄이다.

**REQ-3 자리와 움직임.**
- AC-3.1 높이는 탑승권 44, 접힌 줄 26, 줄 사이 5. 뒤집히는 조각은 자리를 더 차지하지 않는다. 폭은 내용만큼이고 최대 470과 말풍선 폭 중 작은 쪽이다. 폭 300에서 넘치지 않는다: 조각은 62로 줄고, 제목이 먼저 말줄임된다. 여러 명이면 둘째 줄과 편명을 숨기고 조각 40, 작은 사진 16이며 작은 사진은 최대 2명, 나머지는 `+N`이다. 말은 자르지 않는다.
- AC-3.2 채팅을 맨 아래에서 보고 있으면 탑승권이 나타나거나 접혀도 맨 아래에 머문다(오차 8pt). 위를 읽는 중이고 탑승권이 보이는 영역이나 그 아래에 있으면 보던 첫 줄이 움직이지 않는다.
- AC-3.3 동작 줄이기면 바코드·까딱임·뒤집힘·깜빡임·3초 교대가 없고 끝난 모습이 바로 보이며, 앞자리는 맡긴 순서의 첫 직원이다(우선순위는 그대로). 창이 안 보이거나 다른 화면이 덮었거나 줄이 스크롤 밖이면 그리기가 멈춘다. 초당 최대 30번.
- AC-3.4 밝은 화면과 가벼운 창에서도 같은 모습이며 밝은 화면은 시안의 진한 색을 쓴다.
- AC-3.5 접근성 라벨은 지금 문구에 말을 더한다: "넘긴 작업 · ○○의 HJ003 제목, 웹에서 찾고 있어요". 여러 명이면 직원마다 누를 수 있는 항목으로 읽힌다. 단계 변화와 3초 교대를 저절로 읽어 주지 않는다. 식별자 `chat.delegation.link` 유지.
- AC-3.6 직원 사진은 기기에서 올린 사진 → 프로필 사진 → 첫 글자 순(지금 `AvatarView`)이다. 40pt로 그려도 흐리지 않다.

**REQ-4 호환.** 서버 플러그인을 올리지 않으면 접힌 줄만 보이고 누르기는 지금과 같다. 비행기 작업만 올라가 전달 번호가 없는 서버에서는 단계, 내 답 필요, 멈춤을 가리지 못한다. `working`은 "일하고 있어요", `reporting`은 결과 도착, `failed`는 실패로 보인다.

## 2. 계약(먼저 `contract:` 커밋)
- 5절 **Topic** `waiting_on` 항목에 선택 필드 `delivery_id? str`. 맡은 직원이 처리하는 전달(`head_delegations.target_delivery_id`)이며 `Message`·`Pending`·`message.activity`의 `delivery_id`와 같은 값이다. 앱이 단계와 대기를 정확히 짝짓는다. 새 서버는 항상 보낸다.
- 같은 항목에 선택 필드 `stopped?: true`. 대상 전달의 `error_code`가 `interrupted`일 때만 보낸다(사용자가 멈췄거나 서버가 다시 시작됨). `state` 값은 비행기 작업이 정한 그대로다. 앱이 멈춘 일을 결과 도착으로 잘못 알리지 않게 한다.
- 예시: 비행기 작업이 만든 두 `waiting` 예시에 `delivery_id`를 더하고, 한 항목에는 `stopped`도 더한다. `stopped`는 `topics-get-waiting.json`의 `reporting` 항목에 넣는다. 파일 수와 `contract_version`은 그대로다. 저장 형식 변경 없음.
- 예시 검사기: 비행기 작업의 `scripts/check-examples.py`는 `waiting_on` 항목의 키가 네 개와 정확히 같은지 본다. 그래서 `contract:` 커밋보다 **먼저** 이 대화가 검사기를 고쳐 커밋한다. 네 키는 그대로 필수이고 두 키만 선택으로 받는다: `delivery_id`는 `dlv_`로 시작하는 글자, `stopped`는 `true`이며 `state`가 `reporting`일 때만. 다른 키와 틀린 값은 계속 막는다. 이 커밋에서 옛 예시가, 계약 커밋에서 새 예시가 통과해야 한다.
- 사용자 승인: 2026-12-24(10절).

## 3. 갈래 사이에 고정하는 약속
기반 커밋에서 이 대화가 만든다. 갈래 시작 뒤에는 서명을 바꾸지 않는다.
- HejoCore: `WaitingOn.deliveryID: String?`, `WaitingOn.stopped: Bool`(초기화 인자 맨 끝, 기본값 `nil`·`false`).
- `Terminal/VoiceTicket/VoiceTicketTypes.swift`:
  - `enum TicketPhase: Equatable { case working, asking(question: Bool), arrived, failed, stopped }`
  - `struct TicketHolder: Equatable, Identifiable { link: DelegationLink; phase: TicketPhase?; activity: Activity? }`. `phase`가 `nil`이면 접힌 상태(여럿일 때는 먼저 끝난 직원), `activity`는 진행 중인 가장 최근 단계.
- 상태 판정(L1) `TicketRules.phase(entry: WaitingOn?, pending: [Pending]) -> TicketPhase?`. 위에서부터 처음 맞는 것:

| 조건 | 결과 |
| --- | --- |
| 항목 없음 | `nil` |
| `state`가 `failed` | `failed` |
| 전달 번호가 같은 대기 항목이 있음 | `asking`(맨 앞 항목이 질문이면 `question: true`) |
| `state`가 `reporting`이고 `stopped` | `stopped` |
| `state`가 `reporting` | `arrived` |
| 그 밖 | `working` |

- 앞자리(L1) `TicketRules.front(_ holders: [TicketHolder], turn: Int) -> Int?`. `turn`은 3초 단위 번호. 탑승권에 나올 직원이 없으면 `nil`.
- 말(L1) `TicketSpeech.line(phase:activity:showsTools:) -> String`. 작업 중의 말은 표 하나로 정하고, 확장은 한 줄을 더하는 것으로 끝난다.

| 활동 | 말 |
| --- | --- |
| `web_search` | 웹에서 찾고 있어요 |
| `web_extract` | 웹페이지 읽고 있어요 |
| `read_file` / `search_files` | 파일 살펴보고 있어요 / 파일 찾고 있어요 |
| `write_file` / `patch` | 파일 쓰고 있어요 / 파일 고치고 있어요 |
| `terminal` / `execute_code` | 명령 실행하고 있어요 / 코드 돌려 보고 있어요 |
| `delegate_task` | 일을 나눠 맡기고 있어요 |
| `skill_view` / 그 밖의 스킬 | 스킬 읽고 있어요 / 스킬 확인하고 있어요 |
| 모르는 도구 | 도구 쓰고 있어요 |
| 진행 중 단계 없음(생각만 진행 중인 때 포함) | 일하고 있어요 |

- 말 붙잡기(L1) `struct SpeechPacer: Equatable { mutating func update(_ text: String, key: String, now: TimeInterval); mutating func advance(now: TimeInterval); var shown: String; var nextDeadline: TimeInterval? }`. `key`는 '위임 줄 id + 상태'다. `key`가 바뀌면 바로 바꾸고, 같으면 1.5초 규칙(AC-1.3)을 쓴다.
- 상태 거르기(L1) `struct PhaseSettler: Equatable { mutating func update(_ phases: [String: TicketPhase], now: TimeInterval); mutating func advance(now: TimeInterval); var settled: [String: TicketPhase]; var nextDeadline: TimeInterval? }`(열쇠는 위임 id). 처음 받은 값은 바로 쓴다. 그 뒤 `nil`이나 `asking`으로 바뀌는 것은 `WaitingFlightTiming.reappearGrace`(0.3초) 뒤에도 그대로일 때만 반영하고, 나머지는 바로 반영한다. 서버가 보고 중에 다시 시작되면 항목이 잠깐 사라졌다 돌아오고, 이미 허용된 허락은 물었다가 바로 풀리기 때문이다. 앞자리와 그림은 이 값을 거친 상태를 쓴다.
- 단계 기록장(L1) `struct DelegationActivityLedger: Equatable`, 메모리에만 있는 순수 값:
  - `mutating func watch(_ entries: [WaitingOn]) -> [WaitingOn]`: 지켜볼 전달을 이 목록으로 맞추고(빠진 것은 지움) 새로 읽어야 할 항목을 돌려준다.
  - `mutating func seed(_ message: Message)`, `mutating func apply(_ data: MessageActivityData)`: 지켜보는 전달과 같을 때만 반영한다. 끝난 활동을 진행 중으로 되돌리지 않는다(읽는 동안 이벤트가 먼저 온 경우).
  - `func activity(deliveryID: String?) -> Activity?`(생각은 빼고 진행 중인 가장 최근 단계), `mutating func reset()`.
- 그림(V1) `DelegationLinksView(links:model:topicID:headTopicID:)`가 `VoiceTicketCard`와 `ClosedDelegationRow`를 고른다. `headTopicID`는 상태를 찾을 주제이고, `topicID`는 지금처럼 결제 후 화면을 읽을 때만 쓴다(가벼운 창은 빈 값을 넘긴다). `headTopicID`의 기본값은 `nil`(접힌 줄)이다. `VoiceTicketCard(holders: [TicketHolder], showsTools: Bool, displayName: (String) -> String, open: (DelegationLink) -> Void)`는 모델 없이 값만 받아 V1이 모든 상태를 홀로 시험한다. 다른 시험이 쓰는 `screenKey`는 그대로 둔다.
- 오른쪽 조각(S1) `TicketStub(phase: TicketPhase, flightCode: String, width: CGFloat, flippedAt: Date?, visible: Bool, reduceMotion: Bool)`. 값만 받아 바코드·`PAGING`·뒤집히는 뒷면·멈춘 바코드를 그린다. 크기는 `width`×40이고 왼쪽 점선과 조각 바탕까지 맡는다. 표의 바깥 모서리는 V1이 자른다. 누르기와 접근성은 넣지 않는다(V1이 카드 전체에 붙인다).
  - 언제 뒤집을지는 V1이 정한다(AC-1.6의 '한 번만' 기억 포함). `flippedAt`은 상태가 바뀐 시각이고, `nil`이면 끝난 모습을 바로 그린다. S1은 그 시각부터의 경과로만 그리고 기억을 갖지 않는다. `reduceMotion`이 참이거나 `visible`이 거짓이면 끝난 모습이며 그리기를 멈춘다. 가려졌다 다시 보여도 경과 시간이 지났으면 끝난 모습이다.
  - 상태색은 `VoiceTicketTypes.swift`의 `TicketTone.color(_ phase: TicketPhase, scheme: ColorScheme) -> Color` 하나만 쓴다(기반 커밋). S1과 V1이 색을 따로 정하지 않는다.
- 보임(V1이 판정해 S1에 `visible`로 넘김): `창 보임(WindowVisibilityReader) && isEnabled && 스크롤 영역과 겹침`(비행기 계획 3절과 같은 식). 다른 화면이 덮을 때 채팅은 사라지지 않고 밀려나 `disabled`만 되므로 셋을 모두 본다. 되풀이하는 움직임은 `TimelineView(.animation(minimumInterval: 1/30, paused: !보임))`의 시각으로 그리고, 한 번짜리 움직임과 3초 교대도 보일 때만 진행한다.
- `TerminalModel.ticketHolders(links:headTopicID:) -> [TicketHolder]`(기반 커밋은 `phase`가 모두 `nil`). `selectedTopic`의 id가 `headTopicID`와 같을 때만 상태를 낸다.
- 수치(시안 1번): 전체 높이 44, 사진 40이 표에 20 겹침, 표 높이 40·모서리 10, 안쪽 여백 앞 29·뒤 13, 조각 폭 72와 2pt 점선. 바탕은 카드색(`#262930`, 밝은 화면 흰색)에 상태색 8%(조각 15%), 테두리 상태색 42%. 말 13pt, 둘째 줄 11pt, 편명 10pt·상태 단어 9pt 고정폭. 바코드 14줄·높이 15·폭 2(셋째마다 3), 주기 0.6·0.75·1·1.5초를 섞어 28~100%로 움직임. 까딱임 1.5초(위로 2pt, ±4도), 통통 1초 4pt, 새 말 0.28초에 7pt 올라옴. 결과 도착은 0.2초 뒤 0.75초 동안 가로축으로 180도 뒤집힘(끝에서 살짝 넘었다 돌아옴, 원근 260), 뒷면은 상태색 바탕에 어두운 글자 `#0B1420`(밝은 화면은 흰 글자), 왼쪽 점선 없음. 실패는 같은 뒤집힘 뒤 0.95초부터 1.1초 동안 밝기 45%로 두 번 어두워졌다 돌아오고 더 깜빡이지 않는다. 실패 뒷면의 글자는 `#2B0A07`(밝은 화면은 흰 글자), 위아래 빗금 띠는 높이 4·`#2B0A07`·투명도 .8·너비 4씩 -55도. 뒷면 그림은 17×14. 두 상태는 뒤집는 뷰 하나를 함께 쓰고 뒷면만 다르게 넣는다. 접힌 줄은 모서리 13, 사진 20. 조각 폭이 40일 때는 바코드 8줄, 상태 단어 7.5pt(글자 사이 0).

## 4. 책임과 흐름
- 흐름: 서버 `waiting_on` → 고른 주제가 바뀌거나 갱신될 때 `watch` → 새 항목마다 맡은 주제의 최근 메시지를 한 번 읽어 `seed` → 이후 `message.activity`를 `apply` → 판정 → 그림. `TerminalModel`은 이어 주기만 한다.
- `TerminalModel` 연결 지점: `handle`의 `.messageActivity`(고른 주제가 아니어도 `apply`), 직원 답의 `.messageCreated`·`.messageCompleted`(`seed`), 고른 주제의 `waitingOn` 변화, `reloadAll`(지켜보는 답 다시 읽기), `stopSession`(`reset`). 연결이 바뀐 뒤 도착한 읽기 결과는 `connectionID`로 버린다.
- 먼저 온 알림 지키기: 주제를 읽는 동안 보고 끝 이벤트가 먼저 오면 늦은 응답이 옛 `waiting_on`을 되살려 탑승권이 끝나지 않는다. (1) `.topicUpdated`의 주제가 고른 주제면 `fallbackTopic`이 비어 있어도 넣고, `selectTopic`의 단건 응답은 `fallbackTopic`이 아직 `nil`일 때만 넣는다. (2) 목록을 읽는 중에 받은 고른 주제의 마지막 `topic.updated`는 기억했다가 읽기가 끝나면 `topicsLoader.replace`로 한 번 다시 넣고 지운다.
- `ChatView` 따라가기: `growth` 맨 끝(`+ (devRoom?.growthMark ?? "")` 뒤)에 `topic.waitingOn`의 위임 id 목록을 잇는다. 지금 신호는 메시지 변화만 보므로 이것이 없으면 탑승권이 나타나거나 접힐 때 맨 아래에 머물지 못한다. 단계와 상태는 높이를 바꾸지 않으므로 넣지 않는다.
- 서버: 비행기 작업이 만든 `waiting_on` 항목 조립 한 곳에서 이미 읽은 행의 값을 더한다. 위임 표는 `head/memory_store.py`만 읽는다.
- 자료: 단계 기록은 앱 메모리(개인 칸)에만 있고 디스크·UserDefaults·로그에 쓰지 않는다. 주인은 `DelegationActivityLedger`, 수명은 그 주제를 보는 동안이다.
- 기존 경로 판정: `DelegationLinksView`의 노란 줄은 **교체**(옛 모양 제거), `label(for:displayName:)`은 접근성 문구로 유지, `DelegationScreenTile`·`openTopic`은 유지, `FlightStep`은 유지(번호판은 "웹 검색 중" 같은 명사형 말투와 지난 단계까지 다뤄 말투와 쓰임이 다르다).
- 유지할 계약: 이벤트 이름과 순서, `delegations`의 기존 값, 허락 카드가 뜨는 자리와 동작, `topicID: ""`일 때 사진을 읽지 않는 규칙.
- 대안: (가) 계약을 바꾸지 않고 직원·주제·글 순서로 짝짓기 — 같은 직원이 다른 일을 처리하거나 두 건이 줄 서면 남의 단계를 말하게 되어 기각. (나) 서버가 지금 단계를 `waiting_on`에 싣기 — 단계마다 주제 이벤트가 나가 목록 전체가 다시 계산되어 기각.

## 5. 갈래
병렬 갈래: 있음. 네 갈래가 동시에 시작하고 선행 사슬은 없다. 이 대화가 예시 검사기 커밋, `contract:` 커밋, 기반 커밋을 이 순서로 먼저 만든다. 기반 커밋에는 3절의 타입, 실제로 동작하는 `TicketRules.phase`·`TicketRules.front`·`TicketSpeech.line`, 받은 값을 그대로 내는 `SpeechPacer`·`PhaseSettler` 자리 표시, 상태색 `TicketTone`, 상태마다 편명 글자만 그리는 `TicketStub` 자리 표시, 나머지 서명, `AvatarPalette.largestSize` 40 이상을 넣는다. 그래야 V1이 L1과 S1을 기다리지 않고 모든 상태를 그려 시험할 수 있다.

경로 줄임: `T/` = `apps/macos/HejoApp/Sources/HejoApp/Terminal/`, `X/` = `apps/macos/HejoApp/Tests/HejoAppTests/`.

| 갈래 | 내용 | 담당 파일 | 난이도 |
| --- | --- | --- | --- |
| P1 | 서버의 두 값, 서버 시험(예시를 값까지 재생하는 시험의 앞 상태 포함) | `plugin` | 단순 |
| L1 | 말 붙잡기, 상태 거르기, 단계 기록장, 상태 판정·앞자리·말 표의 시험 | `T/VoiceTicket/Logic`, `X/VoiceTicket/Logic` | 보통 |
| S1 | 오른쪽 조각: 바코드, `PAGING`, 뒤집힘과 두 뒷면(결과 도착·경고등), 멈춘 바코드 | `T/VoiceTicket/Stub`, `X/VoiceTicket/Stub` | 어려움 |
| V1 | 탑승권 카드(사진·말·여러 명), 접힌 줄, 보임과 한 번만 뒤집기, 접근성 | `T/VoiceTicket/Views`, `T/Views/DelegationLinks.swift`, `X/VoiceTicket/Views` | 어려움 |

- 이 대화만 고치는 공유 파일: 계약·예시, `scripts/check-examples.py`, `apps/macos/HejoCore`, `T/VoiceTicket/VoiceTicketTypes.swift`, `T/Model/TerminalModel.swift`, `T/Views/ChatView.swift`, `T/Logic/AvatarPalette.swift`(`largestSize`가 40보다 작으면 올림), `X/Terminal/HeadDelegationChatTests.swift`, `X/VoiceTicket/VoiceTicketFlowTests.swift`, `CHANGELOG.md`, 이 폴더.
- 갈래마다 기반 커밋에서 worktree와 브랜치(`hejo/hvt-<갈래>`)를 만든다. 세 앱 갈래가 한 빌드 묶음을 고치기 때문이다. 이 대화가 담당 밖 변경이 없는지 보고 모은다.
- 지시에는 이 문서, 담당 파일, 맡은 AC, 시안 경로(S1·V1), "담당 파일은 Write/Edit로만 수정한다. 셸로 파일을 고치지 않는다", 실제 `~/.hermes`·키체인 접근 금지, `git push` 금지를 넣는다. 갈래는 담당 시험만 돌린다.
- 모으는 순서: P1 → L1 → S1 → V1. 기반 커밋의 `TicketStub` 자리 표시는 `T/VoiceTicket/Stub`에, `SpeechPacer`·`PhaseSettler` 자리 표시는 `T/VoiceTicket/Logic`에 두어 담당 갈래가 자기 파일에서 바꾼다. 모은 뒤 이 대화가 실제 조각과 카드를 함께 그려 시안과 맞는지 확인한다.
- 더 나누지 않은 이유: 카드의 사진·말·여러 명은 한 줄의 폭과 겹침을 함께 나누어 쓰고, L1의 것들은 같은 타입의 작은 순수 함수라 나누면 통합이 더 든다.

## 6. 검증
필요한 증거 수준: 갈래 2(대역 통합), 완료 판정 3(시험 서버와 실제로 켠 앱).

| AC | 시험 | 갈래 |
| --- | --- | --- |
| 계약 | `delivery_id`가 맡은 전달과 같음(작업 중·보고 중·실패), `stopped`는 사용자가 멈춘 것과 재시작으로 닫힌 것에만 있음, 이벤트 수가 늘지 않음 | P1 |
| 1.1·1.2·4 | 3절 표의 모든 줄, 전달 번호가 없는 항목, 건너뛴 위임 | L1 |
| 1.3·1.9 | 말 표의 모든 줄, 모르는 도구, 동시에 진행 중인 두 단계, 1.5초 안의 연속 변화, `key`가 바뀌면 바로 교체, 도구가 끝나고 생각만 진행 중이면 "일하고 있어요", 설정 끔 | L1 |
| 1.4·1.5 | 읽기 전에 온 이벤트, 끝난 활동의 늦은 진행 중 값, 다른 전달의 활동, 같은 직원 두 건, 지켜보기에서 빠진 전달, 읽기 실패 | L1 |
| 1.7 | 1·2·3·5명의 앞자리와 교대, 섞인 상태 | L1 |
| 상태 거르기 | 0.3초 안에 돌아온 항목과 바로 풀린 허락은 바뀌지 않음, 0.3초 뒤에는 바뀜, 처음 값은 바로 | L1 |
| 1.6 | 처음 그릴 때 움직임 없음, 보이는 동안 바뀐 상태만 한 번 움직임, 결과 도착 → 작업 중 → 결과 도착이어도 한 번(`flippedAt`을 언제 넘기는지) | V1 |
| 1.2·1.6·3.3 조각 | 다섯 상태의 그림, 폭 72·62·40, 밝고 어두운 화면, 경과 0·뒤집는 중·끝의 모습, `flippedAt`이 `nil`이거나 동작 줄이기·안 보임이면 끝난 모습, 실패의 깜빡임은 두 번으로 끝나고 그 뒤 다시 그리지 않음 | S1 |
| 2.1~2.3 | 문구, 결제 후 화면, 섞인 줄 | V1 |
| 3.1·3.3~3.6 | 높이 44·26, 폭 300·470·613, 밝고 어두운 화면, 긴 제목과 이름, 동작 줄이기, 안 보일 때 멈춤, 라벨, 사진 1·2·3·5명 | V1 |
| 3.2 | 실제 창에서 맨 아래와 위를 읽는 자리로 접힘·나타남 확인(`MessageFollowScrollTests` 방식). 한 명, 세 명이 새 메시지 없이 접히는 경우 | 통합 |
| 1.8 | 앞 직원과 작은 사진 누르기 | 통합 |
| 조각과 카드 | 실제 조각을 넣은 카드의 높이 44, 폭 300에서 넘침 없음, 뒤집히는 동안 자리 변화 없음 | 통합 |

- `VoiceTicketFlowTests`(이 대화): 모의 서버로 맡김 → 단계 → 허락 → 결과 → 접힘, 실패, 사용자가 멈춤, 건너뜀, 다시 연결, 주제를 나갔다 돌아옴, 항목이 사라졌다 같은 항목이 돌아옴, 응답을 붙잡아 둔 동안 보고 끝 이벤트가 먼저 옴(단건과 목록 각각)을 재현한다. 직원 사진은 메모리 저장소를 넣어 실제 키체인을 읽지 않는다.
- 전체 검사: `bash scripts/test-app.sh`, `bash scripts/test-plugin.sh`, HejoCore 전체 시험, `python3 -I scripts/check-examples.py`, `bash scripts/check-private.sh`. 통합본은 구현하지 않은 눈으로 한 번 더 검토한다.
- 실제 앱 확인: 임시 `HERMES_HOME`의 시험 서버로 같은 흐름을 화면으로 보고 시안 1번과 나란히 비교한다. 탑승권이 보일 때와 창을 가렸을 때의 CPU도 본다.

## 7. 하지 않는 것
Hermes 본체, 저장 표 추가, 왼쪽 목록과 프로젝트 칸(비행기 작업의 몫), 개발실에 맡긴 일(`dev_link`는 위임 줄이 없음), 웹앱 화면, 진행률·남은 시간, 소리, 버전 올리기, 푸시·릴리스.

## 8. 남은 위험
- 위임 줄은 헤드의 답이 끝날 때 처음 온다. 답을 쓰는 동안 이미 맡긴 일은 답이 끝난 뒤에야 탑승권으로 보인다.
- 재시작 뒤 이어진 답과 백그라운드 작업의 후속 답은 다른 전달이라, 그 단계와 내 답 필요가 탑승권에 나오지 않는다. 보고가 끝날 때까지 멈춤이나 결과 도착으로 보일 수 있고, 허락 카드는 지금처럼 채팅에 뜬다.
- 실패는 보고가 끝날 때까지만 빨강이다. 접힌 뒤에는 헤드의 보고 글로 알 수 있다.
- 탑승권이 보이는 영역 위에 있을 때 접히면 읽던 자리가 움직일 수 있다. 한 명이면 18pt, 여러 명이면 접힌 줄이 늘어 더 크다(3명 44pt, 5명 106pt).

## 9. 계획 검토 반영(2026-12-24)
서버와 이벤트, 앱 상태 흐름, 화면과 시험 세 관점에서 조사 기준 커밋의 코드와 대조하고, 지적마다 다른 눈으로 다시 확인했다. 지적 19건(겹침 포함, 막는 문제 없음) 중 16건을 이 문서에 반영했다. 나머지 3건은 다시 확인한 결과 계획의 오류가 아니라 구현 방법의 조언이라 요구를 바꾸지 않았다(고른 주제 변화를 살피는 자리, `screenKey` 유지, 단추 배치). 이 검토 뒤에 결과 도착·실패의 모양과 S1 갈래를 더했다. 그 부분은 호스트의 계획 검증에서 본다.

## 10. 미확정과 사용자 확인
- 미확정: base_commit(0절). 비행기 작업이 통합되면 정한다.
- 사용자 확인(2026-12-24): 화면 모양 모두 확정(0절). 2절의 계약에 `delivery_id`와 `stopped` 추가 승인. 말투는 '사람처럼'(1절·3절의 말). 순서는 비행기 작업을 그 대화에서 먼저 끝낸 뒤 이 작업을 시작.
