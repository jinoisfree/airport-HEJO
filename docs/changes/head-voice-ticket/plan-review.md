# 계획 검증 기록

## 2회차 (2026-12-24)
- 판정: **APPROVED**, 막는 지적 없음. 권고 3건.
- 방식: 호스트의 계획 검증이 바뀐 계획을 접수하지 못해, 사용자 결정으로 이 대화에서 원래 검증 담당 모델(Fable 5.2)의 읽기 전용 에이전트가 검증했다.
- 검증받은 문서의 sha256: `handoff.md` `22029ddda4bcd874a157cd39588b861fed1b6399288ac44d779ffeefeeb8aaf3`, `plan-review.md` `919dc6f7d24aa361eb5ffcc2c692bda5b5db7f82f0d90b4b1ae54b363d72ffe1`
- 처분: 3건 모두 수용. 요구·수락 기준·갈래·담당 파일·서명은 바뀌지 않으므로 계획을 유지하고 시작한다.

| ID | 처분 | 이유와 반영 |
| --- | --- | --- |
| V2-1 | 수용 | `WaitingOnTests`는 예시를 읽은 값을 네 값짜리 `WaitingOn`과 비교한다. 기반 커밋에서 기대값을 함께 고친다(5절 3번). |
| V2-2 | 수용 | 예상 실패 시험에 `test_waiting_topic_updated_event_matches_example`를 더하고, 예시의 `delivery_id`는 시험의 앞 상태가 쓰는 `dlv_example_wait_t0`·`dlv_example_wait_t1`로 정한다(5절 4번). |
| V2-3 | 수용 | `base_commit`과 대조 결과를 1절 끝에 적었다. |

## 1회차 뒤 계획 변경 (2026-12-24)
비행기 작업을 기다리는 동안 그 작업의 계약 커밋 `01326997`과 기반 커밋 `265b8045`, 서버 갈래의 커밋 전 초안을 읽어 1절의 대조를 미리 했다. 초안의 예시 검사기가 `waiting_on` 항목의 키를 네 개로 제한해(`WAITING_KEYS`와 정확히 같은지 비교) 아래 5절 2번의 조건에 걸렸다. 계획이 바뀌었으므로 아래 1회차 통과는 바뀌기 전 계획의 것이고, 바뀐 계획은 다시 검증받는다. 1회차에서 수용한 보완은 그대로 계획의 일부다.
- 바뀐 것: `scripts/check-examples.py`를 P1 담당에서 빼 이 대화의 공유 파일로 옮기고, 검사기 커밋을 `contract:` 커밋보다 먼저 만든다(`handoff.md` 2절·5절, 아래 5절). P1의 담당 파일은 `plugin` 하나다.
- 이렇게 정한 까닭: 최종 검사기가 키를 제한하든 하지 않든 같은 순서로 진행할 수 있고, 검사기를 느슨하게 두지 않는다. 계약 커밋에 검사기를 함께 넣는 안은 계약 커밋이 문서와 예시만 고친다는 규칙(`AGENTS.md`)에 어긋나 기각했다.
- 바뀌지 않은 것: 요구, 수락 기준, 계약의 두 값, 고정한 서명, 갈래 수(P1·L1·S1·V1), 앱 갈래의 담당 파일, 비행기 작업 통합 뒤에 시작한다는 조건.

## 1회차 (2026-12-24)
- 판정: **APPROVED**, 막는 지적 없음. 권고 7건.
- planHash: `afaf73402864bf0a1e9aeb95508c0f530a08982eb607c2fca6c635b059a4148c`
- 1회차에 검증받은 `handoff.md`의 sha256(바뀌기 전): `8a63c81116c65b503c00c04f9b2bee7a5ae743416c6708b4998c97802133e9d1`
- 처분: 6건 수용, 1건(R-7) 일부 수용. 요구·수락 기준·갈래·담당 파일·서명은 바뀌지 않으므로 계획을 유지한다. 1회차에서는 `handoff.md`를 고치지 않고 보완을 아래에 적었다. 구현과 갈래 지시는 두 문서를 함께 따르고, 겹치는 곳은 이 문서가 앞선다.

| ID | 처분 | 이유와 확인한 근거 |
| --- | --- | --- |
| R-1 | 수용 | 비행기 작업은 브랜치도 worktree도 없고 origin/main은 `162eb785` 그대로다. 앞선 작업의 이름을 코드로 확인할 수 없으므로 시작할 때의 대조와 통과가 무효가 되는 조건을 1절에 적는다. |
| R-2 | 수용 | `ChatView`의 `growth`는 값이 바뀐 때에만 따라간다. 원래 목록은 실제 높이보다 0.3초 먼저 바뀌고, 여러 명일 때는 한 명이 끝날 때마다 바뀌어 접히는 순간과 어긋난다. 신호를 2절로 바꾼다. |
| R-3 | 수용 | 주인과 수명이 적힌 것은 단계 기록장뿐이었다. 3절에 모두 정한다. 고정한 서명은 그대로 쓸 수 있다. |
| R-4 | 수용 | 5절에 놓는 자리가 없었다. L1 담당 폴더로 정한다(4절). |
| R-5 | 수용 | 예시 재생은 키 집합까지 비교하고(`plugin/tests/harness.py`의 `shape_diff`), 앱도 예시를 읽어 다시 쓴 값을 비교한다(`ContractExampleTests`). 계약 커밋 뒤 실패할 시험과 확인 순서를 5절에 적는다. |
| R-6 | 수용 | 빠진 시험을 6절에서 갈래에 잇고 시험 상태와 8pt의 근거를 적는다. |
| R-7 | 일부 수용 | 결과 도착과 멈춤이 보고 중에만 보인다는 점은 맞아 7절에 남은 위험으로 적는다. '같은 위임의 넘긴 줄이 답 두 개에 달림'은 일어나지 않아 반박한다. 재사용(`delegation_same`)은 `origin_delivery_id`가 같을 때만이고, 넘긴 줄(`delegations_linked`)도 그 전달의 답에만 붙으며, 전달 하나는 답을 하나만 만든다(`engine.py`의 `_mark_running`). 헤드의 원래 전달을 다시 시도하면 새 전달이고, 헤드가 다시 맡기면 위임 id도 새것이다. 보고의 다시 시도와 재시작 뒤 다시 만들기는 같은 위임 id에 보고 전달만 새로 붙고 넘긴 줄의 자리는 그대로다. 나중 답에 같은 id로 붙는 것은 보고 줄이고, 보고 줄은 늘 접힌 줄이다(AC-2.3). |

## 구현 때 적용할 보완

### 1. 시작할 때의 대조 (R-1)
비행기 작업의 통합 커밋에서 아래를 확인하고 `base_commit`(전체 해시)과 결과를 이 절 끝에 적는다. `handoff.md` 0절은 `base_commit`을 그 문서에 적으라고 했지만, 검증받은 문서를 그대로 두려고 여기에 적는다.
- 앱: `WaitingOn`(`delegationID`, `profile`, `topicID`, `state`), `WaitingState`의 세 값, `Topic.waitingOn`, `WaitingFlightTiming.reappearGrace`(0.3초), `AvatarPalette.largestSize`, `WindowVisibilityReader`를 쓰는 보임 판정.
- 서버: `waiting_on` 항목을 만드는 곳이 하나인지, 그곳에서 대상 전달의 id와 `error_code`를 읽는지.
- 예시: `topics-get-waiting.json`, `event-topic-updated-waiting.json`. 검사기가 `waiting_on` 항목의 키를 제한하는지. 이 두 예시를 서버 출력과 비교하는 시험의 이름.
- `handoff.md` 5절의 담당 파일과 공유 파일이 그대로 있고 갈래끼리 겹치지 않는지.

이름·서명·담당 파일 가운데 하나라도 다르면 계획 변경이다. 받은 통과는 무효이며 새 계획을 내어 다시 검증받는다. 통합 커밋이 없으면 제품 파일을 바꾸지 않고 사용자에게 알린다.

**미리 대조한 결과(통합 전, 통합 커밋에서 다시 확인한다)**
- 맞음(`265b8045`): `WaitingOn`의 네 값, `WaitingState` 세 값, `Topic.waitingOn`, `reappearGrace` 0.3초, 예시 두 개, 공유 파일이 모두 있고 `VoiceTicket` 폴더는 없음.
- `WaitingOn`은 읽기만 직접 쓰고 쓰기는 자동이다. 기반 커밋에서 `stopped`가 거짓일 때 키를 빼려면 쓰기도 직접 쓴다.
- `AvatarPalette.largestSize`는 아직 28이다. `AgentAvatarStoreTests`는 소스에 적힌 아바타 크기가 이 값 이하인지 본다. 통합 커밋에서도 40보다 작으면 기반 커밋에서 올린다.
- 서버: `waiting_on`은 `head/memory_store.py`의 질의 하나에서 만들고 그 질의가 대상 전달 행을 이미 읽는다. 두 값을 같은 질의에서 더할 수 있다.

**base_commit과 대조 결과(2026-12-24)**
- `base_commit`: `d372057ef781083c3a319bfff6f7971ef7bc9d41`(`hejo/head-wait-flight`, 커밋 전 변경 없음). 아직 main에 없다.
- 이름·서명·예시·계약은 위 미리 대조한 것과 같다. `AvatarPalette.largestSize`는 42로 올라 있어 고치지 않는다.
- 검사기는 `WAITING_KEYS` 네 개와 정확히 비교한다. 서버의 조립 지점은 `head/memory_store.py`의 `waiting_on` 하나다.
- 두 기다림 예시를 서버 출력과 비교하는 시험은 5절 4번의 셋이다. 담당 파일과 공유 파일은 모두 그대로 있고 겹치지 않는다.

### 2. 맨 아래 따라가기 신호 (R-2)
`handoff.md` 4절의 `topic.waitingOn` 위임 id 목록 대신 **탑승권이 그려지는 답의 id 목록**을 `growth` 맨 끝에 잇는다.
- 답의 넘긴 줄 가운데 `TerminalModel.ticketHolders(links:headTopicID:)`의 `phase`가 하나라도 있으면 그 답을 넣는다. 그림과 같은 값(0.3초를 거친 상태)을 보므로 높이가 바뀌는 때와 신호가 바뀌는 때가 같다.
- 세 명 가운데 한 명이 먼저 끝나면 목록이 바뀌지 않고, 마지막 한 명이 끝날 때 한 번 바뀐다.
- 3.2의 통합 시험은 한 명과 세 명 모두 0.3초를 지나 실제로 접힌 뒤의 거리를 잰다.

### 3. 화면 상태의 주인과 수명 (R-3)
모두 개인 칸이고 앱 메모리에만 있다. 디스크·UserDefaults·로그에 쓰지 않는다.

| 상태 | 주인(쓰기 주체) | `advance`를 부르는 곳 | 수명 |
| --- | --- | --- | --- |
| 단계 기록장 `DelegationActivityLedger` | `TerminalModel` | 없음 | 그 주제를 보는 동안. `stopSession`에서 비움 |
| 상태 거르기 `PhaseSettler` 하나 | `TerminalModel`. `waitingOn`이나 대기 항목이 바뀔 때 `update` | `TerminalModel`이 `nextDeadline`에 맞춰 한 번 예약하고, 새 값이 오면 다시 예약 | 고른 주제가 바뀌거나 `stopSession`이면 새로 시작(처음 값은 바로 씀) |
| 말 붙잡기 `SpeechPacer` | V1의 `VoiceTicketCard` | 카드가 보이는 동안 `nextDeadline`에 맞춰. 다시 보이면 바로 한 번 | 그 줄이 화면에 있는 동안 |
| 교대 번호 `turn` | 저장하지 않음. V1이 지금 시각을 3초로 나눠 계산 | 없음. 안 보이거나 동작 줄이기면 0 | 없음 |
| 뒤집기 시작 시각 `flippedAt` | V1의 카드. S1은 받기만 함 | 없음 | 그 줄이 화면에 있는 동안 |
| 결과 도착이나 실패의 모습을 이미 보인 위임 id(움직임 없이 그린 것도 포함) | V1 폴더의 작은 기억. 환경 값으로 읽고 기본값은 앱에 하나, 시험은 새것을 넣음 | 없음 | 앱을 끌 때까지. 줄이 스크롤로 사라졌다 돌아와도 남음 |

- 고른 주제의 id는 있는데 `selectedTopic`이 아직 `nil`인 동안(내용을 읽는 중, 필터를 바꾼 직후, 다시 연결한 직후)에는 `PhaseSettler.update`와 `DelegationActivityLedger.watch`를 부르지 않는다. '아직 모름'을 '맡긴 일 없음'으로 읽지 않으며, 내용이 처음 온 때의 값이 처음 값이다.
- 위임 id를 기억하는 범위를 넓힌 까닭: 다시 연결하면 최신 상태를 먼저 읽고 끊긴 동안의 옛 이벤트가 뒤이어 온다. 처음부터 결과 도착으로 그린 탑승권이 옛 이벤트 때문에 뒤집히지 않아야 한다.
- `PhaseSettler`와 단계 기록장은 화면이 살피는 값이다. `@ObservationIgnored`를 붙이지 않는다.
- `ticketHolders`가 돌려주는 `phase`는 이미 거른 값이다. V1은 `PhaseSettler`를 쓰지 않는다.
- 모델의 상태 하나가 바뀌어도 `VoiceTicketCard`와 `TicketStub`의 서명은 그대로다.

### 4. 실제로 동작하는 규칙을 놓는 자리 (R-4)
- `TicketRules`, `TicketSpeech`, `SpeechPacer`, `PhaseSettler`, `DelegationActivityLedger`는 기반 커밋부터 L1 담당 폴더 `T/VoiceTicket/Logic`에 둔다. L1은 시험에서 찾은 결함을 직접 고친다.
- 공유 파일 `VoiceTicketTypes.swift`에는 `TicketPhase`, `TicketHolder`, `TicketTone`만 둔다. 갈래가 여기서 문제를 찾으면 고치지 않고 보고한다.
- 서명이나 `handoff.md` 3절 표의 뜻을 바꿔야 하면 L1도 멈추고 보고한다.

### 5. 계약 커밋의 순서와 예상 실패 (R-5)
1. 이 대화가 검사기만 고친다(규칙은 `handoff.md` 2절). 고치지 않은 예시로 `python3 -I scripts/check-examples.py`가 통과하고, 임시 폴더의 사본에서 틀린 예시 다섯 가지(모르는 키, 빈 `delivery_id`, `dlv_`로 시작하지 않는 `delivery_id`, `stopped: false`, `working` 항목의 `stopped`)를 모두 막는 것을 확인한 뒤 커밋한다.
2. 계약 문서와 예시를 고치고, 1번의 검사기를 더 고치지 않은 채 통과하면 `contract:` 커밋을 만든다. 통과하지 못하면 원인을 찾는다. 계약의 뜻을 바꿔야 하면 계약 변경 절차를 따른다.
3. 계약 커밋부터 기반 커밋까지 예상 실패: HejoCore의 `pluginHTTPExamples`와 `eventExamplesDecodeAndReencode`(기다림 예시 두 개). 기반 커밋의 `WaitingOn` 새 값으로 통과해야 한다. `stopped`는 거짓이면 쓰지 않는다. 계약 커밋 때는 통과하던 `WaitingOnTests`의 계약 예시 시험은 기반 커밋에서 기대값을 새 값으로 함께 고친다.
4. 계약 커밋부터 P1이 끝날 때까지 예상 실패: `test_every_http_example_replays_through_the_public_router`의 `topics-get-waiting.json`과, `test_waiting_topic_example_replays_with_its_waiting_on`, `test_waiting_topic_updated_event_matches_example`. 값까지 비교하므로 예시의 `delivery_id`는 앞 상태가 이미 쓰는 id로 정하고, P1이 `stopped` 항목의 대상 전달을 `interrupted`로 닫힌 것으로 맞춘다. 차이가 `delivery_id`나 `stopped`에만 있을 때만 예상 실패다. 이 밖의 실패는 예상 밖이므로 갈래를 시작하지 않고 원인을 찾는다.

### 6. 빠졌던 시험과 시험 상태 (R-6)
| 기준 | 시험 | 갈래 |
| --- | --- | --- |
| AC-3.3 초당 최대 30번 | 그리기 간격이 1/30초 이상이고, 안 보이거나 동작 줄이기거나 끝난 모습이면 멈춤 | 바코드·뒤집힘 S1, 사진 V1 |
| AC-3.4 가벼운 창 | 가벼운 창에서도 카드의 모습과 높이가 같음 | V1 |
| AC-3.4 가벼운 창의 연결 | `topicID`가 빈 값이어도 `headTopicID`로 상태가 나오고 결제 후 화면은 읽지 않음 | 통합 |
| AC-1.7 먼저 끝난 직원 | `phase`가 `nil`인 직원이 고리 없는 사진으로 남음. 넓은 폭은 작은 사진 3명 뒤, 폭 300은 2명 뒤가 `+N` | V1 |
| AC-3.5 저절로 읽지 않음 | V1·S1 폴더의 코드가 접근성 알림을 보내지 않고 `updatesFrequently`를 붙이지 않음. 실제 앱에서 VoiceOver로 한 번 확인 | V1, 통합 |
| AC-1.6 다시 연결 | 처음 값이 결과 도착 → 작업 중 → 결과 도착이면 움직이지 않음 | V1 |
| AC-1.2·1.4 늦게 온 내용 | 내 답 필요인 주제의 내용이 늦게 와도 처음부터 탑승권으로 보임. 필터를 바꿔 내용이 0.3초 넘게 비었다 돌아와도 단계를 잃지 않음 | 통합 |
| AC-1.1·1.6 보고 다시 시도 | 보고 실패로 접힘 → 보고를 다시 시도 → 같은 위임 id로 탑승권이 돌아오고 두 번 뒤집지 않음 | 통합 |
| 3절 HejoCore 값 | 두 키가 모두 없음, `delivery_id`만 있음, `stopped`만 있음을 읽고, 값이 없거나 거짓이면 다시 쓸 때 키를 생략 | 기반 커밋(이 대화) |

- 오차 8pt의 근거: 기존 `MessageFollowScrollTests`의 허용값(`tolerance` 8)과 같다. 새로 느슨하게 정한 값이 아니다.
- 시험 상태(`handoff.md` 6절과 이 절 전체): 명세 있음 / 코드 미작성 / 미실행 / 독립 검토는 명세만 1회차 계획 검증에서 받음.

### 7. 남은 위험 추가 (R-7)
- 결과 도착과 멈춤은 보고 전달이 줄 서거나 실행되는 동안에만 보인다. 보고가 끝나면 접히므로, 보고가 빨리 끝나면 뒤집힌 모습도 짧게 보인다.
- 건너뛴 위임은 결과 도착 없이 바로 접힌다.

## 1회차 처분 확인 (2026-12-24)
처분과 보완을 서버와 시험, 앱 상태 흐름, 계획 유지 여부의 세 관점에서 기준 커밋의 코드와 대조했다. 8건을 찾아 모두 이 문서에 반영했다. 그때는 요구·수락 기준·갈래·담당 파일·서명이 바뀐 곳이 없었다. 시험은 실행하지 않았고 코드를 읽어 확인했다.
