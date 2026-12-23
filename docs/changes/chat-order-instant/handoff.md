# 설계 인계: chat-order-instant / 끼어든 글의 순서와 엔터 직후 표시

## 0. 기준
- base_commit: origin/main `162eb7858957f62ade003aa921195a0ebeb81680`(0.8.13). 작성일 2026-12-24.
- 작업 폴더: 새 worktree `chat-order-instant`, 브랜치 `hejo/chat-order-instant`. 기존 작업 폴더(`4af1669c`)는 main보다 96커밋 뒤라 쓰지 않는다.
- 진행 방식: 병렬개발. 위험도: 일반(대화 내용은 바꾸지 않고, 되돌릴 수 있다).
- 승인: 계약 변경(답의 seq 이동, `moved`, `client_message_id`)을 사용자가 2026-12-24 질문 화면에서 승인했다. 옛 대화의 순서는 고치지 않는다.
- 사용자 지시: 개발·빌드·시험은 서버에서만 한다. 맥북을 쓰지 않는다(`scripts/test-plugin.sh`는 `--local`로 돌린다).

## 1. 공식 문서
[구조](../../ARCHITECTURE.md), [계약](../../api-contract.md) 5절 Message, 6절 메시지, 7절 정렬, 11.3·11.4절.

## 2. 원인
| 구분 | 내용 | 근거(0.8.13) |
| --- | --- | --- |
| [확인] 순서 | 답은 시작할 때 seq를 받고, 끼어든 글은 그 뒤 MAX+1을 받는다. 새 답은 만들지 않으므로 답이 위에 남는다 | `service.py` `_insert_user_message`, `engine.py` `_mark_running` |
| [확인] 앱·웹 | 맥 앱은 seq로 정렬하지 않고, 웹앱은 이미 있는 글의 seq가 바뀌어도 다시 정렬하지 않는다 | `PageLoader.insertAtEnd`, `store.js` `putMessage` |
| [확인] 표시 지연 | POST 응답을 받은 뒤에야 말풍선을 붙이고 입력칸을 비운다. 보내는 중에 누른 엔터는 안내 없이 무시된다 | `TerminalModel.submit`, `sendDraft`, `canSendDraft` |
| [확인] 위치 튐 | 위쪽 글을 미는 0.3초 안에 직원 답 행이 붙으면 남은 거리를 잇지 않고 새 거리로 갈아 끼운다 | `BubbleEntranceEffect` `PushShift` |
| [추정] 늦은 계단 | 응답 뒤 입력칸 위 전달 줄이 생겨 목록 높이가 줄어도 맨 아래를 따라가지 않는다 | `ChatView` 스크롤 표본에 보이는 높이가 없음 |

구간별 시간은 재지 않았다. 어느 지연이 가장 큰지는 미확정이다.

## 3. 수락 기준
| ID | 기준 | 시험 |
| --- | --- | --- |
| AC-01 | 답이 진행 중일 때 끼어들면 목록이 첫 글, 둘째 글, 답 순서다. 두 번 끼어들면 첫 글, 둘째 글, 셋째 글, 답이다. 실시간 화면과 다시 불러온 목록이 같다 | S, C, W, T |
| AC-02 | 여러 직원에게 끼어들면 진행 중인 답만, 서로의 앞뒤를 지킨 채 옮겨진다. 대기(queue) 전송과 다른 메시지의 순서는 그대로다 | S |
| AC-03 | POST를 막아 둔 상태에서 엔터를 치면 내 말풍선이 보이고 입력칸이 비어 있다 | T |
| AC-04 | 응답과 이벤트가 어느 순서로 와도 내 글은 한 줄이고 등장 움직임도 한 번이다 | O, T |
| AC-05 | 끼어든 직후 내 말풍선이 화면에 보인다. 답이 화면보다 길면 내 말풍선을 화면 위쪽에 맞추고, 아니면 맨 아래를 따라간다 | M, T |
| AC-06 | 보내는 중에 연달아 엔터를 쳐도 모두 친 순서대로 전송된다 | O, T |
| AC-07 | 전송에 실패하면 말풍선을 빼고 글과 첨부를 입력칸에 되돌린다. 그 사이 쓴 글이 있으면 그 앞에 붙인다. 뒤에 기다리던 글도 보내지 않고 순서대로 되돌린다. 시간 초과 뒤 같은 글을 다시 보내도 서버에 한 번만 저장된다 | O, T |
| AC-08 | 시간 초과로 되돌린 뒤 서버의 새 글 이벤트가 오면, 고치지 않은 입력칸 글을 비운다 | O, T |
| AC-09 | 밀어 올리는 도중 다른 행이 붙어도 직전과 직후의 위치가 같다. 답 앞에 들어간 글은 등장만 하고 아래쪽 답을 흔들지 않는다 | M |
| AC-10 | 맨 아래에 있을 때 입력칸이나 전달 줄 때문에 보이는 높이가 바뀌어도 맨 아래와의 거리가 8pt 이하다. 위로 올려 읽는 중이면 자리를 지킨다 | T |
| AC-11 | 아직 전송되지 않은 글에 '읽음'이 보이지 않는다 | T |
| AC-12 | 끼어들 때도 펫이 한 번 손을 흔든다 | P |
| AC-13 | 새 필드가 없는 옛 서버에서도 앱과 웹앱이 지금처럼 동작한다 | C, W |

## 4. 설계
### 4.1 서버
- `_insert_user_message`의 같은 트랜잭션에서 전달을 모두 넣은 뒤, `steer_of`가 있고 `streaming`인 답을 지금 seq 오름차순으로 MAX+1씩 옮긴다. seq는 커지기만 하고 옛 번호는 다시 쓰지 않는다.
- `moved`는 그 글의 끼어든 전달이 가리키는 답의 id와 지금 seq다. 도우미 하나로 구해 `_message_response`와 `_after_send`가 함께 쓴다. `_insert_user_message`의 반환값은 바꾸지 않는다(호출 네 곳).
- `client_message_id`는 `schedule_after_send`의 선택 인자로 넘긴다. `moved`와 `client_message_id`는 값이 있을 때만 키를 넣는다.
- 답이 끝나는 바로 그 순간에 끼어들어 일반 전달로 바뀌거나 Hermes가 거절한 경우에는 자리를 되돌리지 않는다.

### 4.2 계약(기반 커밋에서 이 대화가 고친다)
- `moved?: [{message_id: str, seq: int}]`(전송 응답, 사용자 글의 `message.created`), `client_message_id?: str`(사용자 글의 `message.created`).
- 같은 id의 seq는 지금 가진 값보다 클 때만 반영한다. 응답, 이벤트, 재생, 멱등 응답이 모두 같다.
- 번호가 비어도 빠진 글이 아닐 수 있다. 이동 전후의 페이지를 이어 읽으면 옮겨진 답이 중복되거나 빠질 수 있으며 `moved`, `message.completed`, 최신 페이지로 맞춘다. `created_at`은 바뀌지 않는다.
- `busy_input_mode`를 전제로 한 끼어들기 설명을 소스로 확인한 동작으로 바로잡는다: `session.steer`는 진행 중인 턴을 끊지 않는다.
- 예시: `messages-send-steer.json`에 `moved`를 더하고 `event-message-created-steer.json`을 새로 만든다. `event-message-created.json`과 `events.sse`는 그대로 둔다.

### 4.3 맥 앱
- 보내는 중인 글은 서버 목록(`PageLoader`)에 섞지 않고 `TerminalModel`의 `OutgoingMessages`(메모리만)에 둔다. 화면은 둘을 합친 `ChatRow`를 그린다. 카드 버튼, 평가, 미리보기, 내보내기는 계속 서버 목록만 본다.
- `sendDraft`는 첫 `await` 전에 말풍선 추가, 읽음 장부 기록(전달 없음), 입력칸 비우기를 한 번에 한다. 전송은 주제별로 한 건씩 순서대로 한다. 방식(`mode`)은 POST 직전에 정한다.
- 행의 화면용 id는 `client_message_id`로 고정하고 서버 id로 바뀌어도 유지한다.
- 재시도 지문에서 `mode`를 뺀다. 답의 진행 상태가 바뀌어도 같은 키를 쓴다.
- 새 화면 요소(실패 행, 다시 보내기 단추)는 만들지 않는다.

### 4.4 고정한 모양
기반 커밋이 아래 이름을 빌드되는 최소 구현으로 넣는다. 갈래는 바꾸지 않으며, 바꿔야 하면 멈추고 이 대화에 알린다.

```swift
// HejoCore Models/Resources.swift, Events/HejoEvent.swift (기반)
public struct MessageMove: Sendable, Equatable, Codable { public var messageID: String; public var seq: Int }
// SendResult.moved: [MessageMove]?   MessageCreatedData.moved: [MessageMove]?   MessageCreatedData.clientMessageID: String?

// C: HejoCore Paging/PageLoader.swift
extension PageLoader where Item == Message {
    /// 이동을 먼저 반영하고 글을 seq 자리에 넣거나 바꾼다. 발행은 한 번. 작은 seq는 무시한다.
    /// 페이지 요청 중이면 기억했다가 응답 뒤 다시 반영한다. 아래쪽을 덜 불러왔으면 넣지 않고 false.
    @discardableResult public func place(_ message: Message, moved: [MessageMove]) -> Bool
}

// O: HejoApp Terminal/Logic/OutgoingMessages.swift
struct ChatRow: Identifiable, Equatable, Sendable { let id: String; let message: Message; let isLocal: Bool }
struct OutgoingMessage: Identifiable, Equatable, Sendable {
    let id: String              // client_message_id
    let topicID: String
    let snapshot: TopicDraft    // 실패하면 되돌릴 초안
    let message: Message        // 화면용. id는 위 id와 같다
    let before: [String]        // 끼어들 때 진행 중이던 답 id. 비어 있으면 맨 끝
}
struct OutgoingMessages: Equatable, Sendable {
    mutating func add(_ item: OutgoingMessage)
    mutating func accept(id: String, as message: Message)          // 응답이나 이벤트. 두 번 불러도 같다
    mutating func fail(id: String) -> OutgoingMessage?             // 이미 accept됐으면 nil
    func rows(topicID: String, items: [Message]) -> [ChatRow]
    mutating func prune(topicID: String, items: [Message], isLoaded: Bool)
    func isSending(topicID: String?) -> Bool                       // nil이면 전체
    mutating func forget(topicID: String)
    mutating func reset()
}
// O: ComposerDraft.swift
extension TopicDraft { mutating func restore(_ snapshot: TopicDraft) }

// M: Terminal/Logic/OwnMessageScroll.swift
enum OwnMessageScroll {
    static func newestOwnRowID(_ rows: [ChatRow]) -> String?       // 가장 최근 내 글의 화면용 id
    static func showsRowTop(rowID: String, rows: [ChatRow], firstVisibleID: String?) -> Bool  // 맨 아래로 간 뒤 그 글이 화면 위로 벗어났는가
    static func followsHeightChange(previous: CGFloat?, current: CGFloat, pinnedToBottom: Bool) -> Bool
}
// M: BubbleEntrance.snapshot(rows: [ChatRow], generation: Int, hasMoreBelow: Bool), Row에 isStreaming 추가
// P: PetStateSource가 만드는 상태에 lastUserMessageID: String? 추가. 목록의 가장 최근 내 글
```

## 5. 기존 경로
- 교체: 전송 응답과 이벤트의 `insertAtEnd` 호출은 `place`로 바꾼다. 다른 목록이 쓰는 `insertAtEnd`는 유지한다.
- 유지: 대기 전송, 카드 버튼, 새 주제 첫 글, 펫 답장의 전송 방식. 새 주제 첫 글은 이번에 즉시 표시하지 않는다.
- 웹앱의 자체 대기 목록은 유지하고 대기 글 표시만 `client_message_id`로 짝짓는다. 값이 없으면 지금처럼 본문으로 비교한다.

## 6. 갈래
병렬 갈래: 있음. 기반 커밋 위에서 동시에 시작하고 선행 관계는 없다. 경로는 상태 블록 `branches`가 원본이다.

| 갈래 | 일 | 난이도 | 완료 조건 |
| --- | --- | --- | --- |
| S | 서버의 자리 이동과 알림 | 보통 | AC-01·02, 거절·중단·재시작·멱등 재전송 시험 통과 |
| W | 웹앱의 이동 반영과 재정렬 | 보통 | AC-01·13, 빈 번호로 대화를 버리지 않음, JS 시험 통과 |
| C | HejoCore의 `place` | 보통 | AC-01·13, 요청 중 도착, 아래쪽 미로딩, 늦은 응답 시험 통과 |
| O | 보내는 중인 글과 초안 되돌리기 | 보통 | AC-04·06·07·08의 순수 시험 작성 |
| M | 등장·밀기·내 글 보이기 판정 | 어려움 | AC-05·09의 순수 시험 작성, `Step(count: 1, distance: 56)` 유지 |
| P | 펫의 내 글 판정 | 단순 | AC-12 시험 작성 |
| T | 모의 서버와 실제 창 시험 | 어려움 | AC-01·03~08·10·11 시험 작성. 실행은 통합 뒤 |

이 대화(공유 파일): 기반 커밋, 계약과 예시, `HejoEvent.swift`, `Resources.swift`, `TerminalModel.swift`, `ChatView.swift`, `CHANGELOG.md`, 문서, 통합, 전체 시험, 화면 확인, 커밋.

갈래 규칙: 담당 파일은 Write/Edit로만 수정한다. 셸로 파일을 고치지 않는다. 커밋·브랜치 조작을 하지 않는다. S·W는 자기 시험을, C는 HejoCore 시험을 서버에서 돌린다. HejoApp 빌드와 시험은 이 대화만 한 번에 돌린다. O·M·P·T는 통합 때 나온 오류를 이어서 고친다.

## 7. 시험
- `bash scripts/test-app.sh`, `swift test --package-path apps/macos/HejoCore`, `bash scripts/test-plugin.sh --local`.
- `python3 -I scripts/check-examples.py`, `bash scripts/check-private.sh`, 공개 푸시 전 `bash scripts/check-private.sh --history`.
- 실제 창 시험은 전체, 라이트, 금융 화면을 모두 본다. 밀기는 스크롤 좌표에 잡히지 않으므로 순수 시험으로 보고, 빌드한 앱을 모의 서버에 붙여 연속 촬영으로 확인한다.
- 실제 Hermes 답으로 보는 확인은 하지 않았으면 미실행으로 적는다.
- 기존 시험은 기대값을 바꾸지 않는다. 예외는 계약 예시 수, `BubbleEntrance.Row`와 펫 판정 입력처럼 모양이 바뀐 곳뿐이다.

## 8. 겹치는 작업
- `hejo/smooth-answer-text`(진행 중): `ChatView.swift`, `BubbleEntrance.swift`, `BubbleEntranceEffect.swift`. `hejo/approval-delivery`: `ChatView.swift`, `TerminalModel.swift`, `Resources.swift`, `engine.py`, `service.py`, 계약. `hejo/head-wait-flight`(진행 중): `ChatView.swift`, `TerminalModel.swift`, `Resources.swift`, 계약. `hejo/webapp-light`: `store.js`, 계약.
- 이 파일들의 수정은 필요한 줄로 제한하고 새 로직은 새 파일에 둔다. 푸시 전에 main이 바뀌었으면 합치고 전체 시험을 다시 돌린다. 다른 작업의 폴더와 프로세스는 건드리지 않는다.

## 9. 알려진 한계
- 답이 끝나는 바로 그 순간에 끼어들면 첫 글, 둘째 글, 첫 답, 둘째 답 순서가 될 수 있다. 거절된 글을 다시 시도한 경우도 같다. 되돌리려면 이미 읽힌 글의 번호를 바꿔야 해서 다른 직원과 헤드 기억이 같은 글을 두 번 읽는다.
- 대기(queue) 글이 먼저 있으면 옮겨진 답은 그 글보다도 아래로 간다.
- 답 머리의 시각은 답을 시작한 시각이라 위의 끼어든 글보다 이를 수 있다.
- 도구 없이 끝나는 답에 끼어들면 완료 때 마지막 답의 본문만 남는 기존 동작은 그대로다.
- 여러 직원이 동시에 답할 때 안 읽음 하나가 빠질 수 있는 기존 한계가 있다(`ReplyReadTracker`).
