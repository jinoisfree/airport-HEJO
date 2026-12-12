# hejo-v1-4 인계서: 고객 카드 승인 대기를 주제 목록에 `HOLDING`으로 표시

보완 1 (2026-12-12, 계획 검증 1회차 지적 4건 수용: 카드 대기 주제의 순서를 바뀌지 않는 키로 바꾸고, 자동 보관 해제 경로의 순서·`card_topics` 경계·`GET /summary` 정의를 더했다). 처분은 [plan-review.md](plan-review.md).

- 작업 ID: hejo-v1-4. 진행 방식: 병렬개발(현재 대화 위임). 작성일 2026-12-12. 상태: 사용자 승인(11번).
- base_commit: 이 인계서를 담은 `docs:` 커밋(브랜치 `hejo/v1`, 그 부모는 `4c292413b245c3f763d4d091a865b9dd06d5e3fa`). 시작할 때 `git rev-parse HEAD`와 `git status --short`를 기록한다.
- 위험도: **일반**. 공개 계약(주제·직원 상태 판정, `GET /pending` 응답)이 바뀌고 플러그인·앱 두 모듈을 고친다. 저장 구조·권한·인증은 건드리지 않고, 상태는 DB 사실에서 매번 계산하므로 커밋을 되돌리면 원래대로 돌아간다(이관 없음).
- 필요한 증거 수준: **2**(임시 `HERMES_HOME`과 대역 고객 세션으로 도는 플러그인 시험, 앱 단위 시험). 실제 고객 채널에서의 모습은 설치 뒤 사용자가 볼 수 있으나 완료 조건은 아니다.
- 변경 성격: 의미 변경(상태 판정). 비교 방법은 8절 시험.
- 사전 별도 검토: 하지 않는다. 외부 시스템 동작에 대한 새 가정이 없고(카드 모양·가져오기는 그대로), 실패해도 표시만 틀리며 되돌리기 쉽다.

## 1. 공식 문서

- 계약 [docs/api-contract.md](../../api-contract.md): 5절 `Topic`·`CustomerCard`, 6절 `GET /pending`과 **고객 채널** 2·3항, 8절 상태 계약, 11.3·11.4절. 이번 작업이 이 절들을 고친다(갈래 K).
- 확정 시안 `design-drafts/hejo-mockup-v23.html`은 고치지 않는다. 새 상태 단어를 만들지 않고 `HOLDING`을 쓴다.
- 현재 코드 근거: `plugin/hejo_app/status.py`(`topic_status_map`·`agent_status`는 `pending` 표만 본다), `plugin/hejo_app/announce.py`(상태 차이로 `topic.updated`·이륙을 낸다), `plugin/hejo_app/customer_channel.py` `_import`(가져온 뒤 `announcer.topic`만 부른다), `plugin/hejo_app/service.py` `list_pending`, `apps/macos/HejoCore/Sources/HejoCore/Events/PendingBoard.swift`('내 답 필요 N'은 대기 항목의 주제 수), `apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/AttentionNavigator.swift`, `apps/macos/HejoApp/Sources/HejoApp/Pet/Logic/PetSignals.swift`·`PetStateSource.swift`.

## 2. 요구와 수락 기준

사용자 요청(2026-12-12): 고객 채널 직원이 답장 초안 카드를 올리고 승인을 기다리는데 주제 목록에는 `DEPARTED`로만 보여서, 요청이 온 것인지 끝난 대화인지 알 수 없다. 사용자 결정: 주제 상태를 `HOLDING`으로 바꾼다. 대기 기준은 마지막 메시지가 '승인' 버튼이 있는 카드일 때만이다.

용어 **고객 카드 대기**: 주제의 마지막 메시지(가장 큰 `seq`)가 `card`가 `null`이 아닌 메시지이고, 그 `card.next`에 `CUSTOMER_CARD_APPROVE_LABEL`(`승인`)과 정확히 같은 글자가 들어 있다. 주제의 보관 여부와 무관하게 판정한다.

### REQ-HV14-01 고객 카드 대기 주제는 `HOLDING`이다 (갈래 K·P)

- AC-01 [정상] 고객 카드 대기인 주제의 `Topic.status`는 `HOLDING`이다. `pending_count`는 그대로 허락·질문 수다(카드는 세지 않는다). 그 프로젝트의 `Project.status`, 주제 목록의 `counts`(`active`·`done`)와 `filter`가 같은 판정을 따른다.
- AC-02 [경계] 마지막 메시지가 다음이면 고객 카드 대기가 아니다: `next`에 `승인`이 없는 카드(`의견`·`종결`만, 빈 배열), 글만 있는 가져온 메시지, 읽지 못한 카드(`card: null`), 사용자 메시지, 직원 답.
- AC-03 [정상] 가져오기로 고객 카드 대기가 되면 이벤트가 `message.created` → `agent.status`(바뀌면) → `topic.updated`(`reason: "status"`, `takeoff: false`) 순서로 나간다.
- AC-04 [정상] 사장이 버튼이나 글을 보내면 마지막 메시지가 사용자 메시지가 되므로 기존 규칙대로 `BOARDING`이 되고, 전달이 끝났을 때 고객 카드 대기가 아니면 `DEPARTED`(이륙)다. 그 뒤 버튼 없는 카드가 들어와도 상태는 바뀌지 않는다.
- AC-05 [경계] 가져오기 때문에 `HOLDING`에서 `DEPARTED`로 바뀌는 경우(카드 뒤에 글만 있는 메시지나 `승인` 없는 카드가 들어옴)는 이륙이 아니다: `takeoff: false`이고 이륙 기록(`topic_departures`)에 남지 않는다. `GET /summary`의 `departed_today`는 `takeoff: true`인 `topic.updated`의 수이므로 이 전환을 세지 않는다.
- AC-06 [경계] 전달이 도는 중에 승인 카드가 들어오면 그때부터 `HOLDING`이고(`HOLDING`이 `BOARDING`보다 앞 순위), 전달이 끝나도 `HOLDING` 그대로이며 이륙 이벤트는 없다.
- AC-14 [경계] **고객이 다시 문의해 자동으로 보관이 풀리는 경로**(가져오기가 보관된 주제에 새 대상 행을 찾았을 때)의 이벤트 순서: `agent.status`(보관 해제로 직원 상태가 바뀌면) → `topic.updated`(`reason: "unarchived"`, `takeoff: false`) → 새 메시지마다 `message.created` → `agent.status`(바뀌면) → `topic.updated`(바뀌면, `takeoff: false`). 보관 당시 마지막 메시지가 승인 카드였다면 보관 해제 시점에 직원이 `HOLDING`으로 돌아오고, 뒤이은 새 메시지가 승인 카드가 아니면 다시 내려간다.
- AC-07 [정상·경계] `Member.status`: 그 프로젝트의 **보관되지 않은** 주제 중 고객 카드 대기인 것이 있고 그 카드 메시지의 `author_profile`이 이 직원이면 `HOLDING`이다. 고객 카드 대기 주제는 보관할 수 있다(`topic_busy` 아님). 보관하면 주제 상태는 `HOLDING` 그대로이고 직원 상태에서만 빠진다(바뀌면 `agent.status`가 `topic.updated`보다 먼저 나간다). 보관 해제하면 다시 센다.
- AC-09 [유지] 허락·질문의 기존 판정·이벤트·`/pending`의 `items`·`count`는 바뀌지 않는다.

### REQ-HV14-02 '내 답 필요 N'이 고객 카드 대기 주제를 센다 (갈래 K·P·A)

- AC-08 [정상·경계] `GET /pending` 응답에 `card_topics: [{project_id, topic_id, created_at}]`가 항상 있다(`created_at`은 그 **주제**의 `Topic.created_at`). 보관되지 않은 고객 카드 대기 주제를 주제 `created_at` 오름차순, 같으면 `topic_id` 문자열 오름차순으로 담는다. 이 순서는 새 카드가 들어와도 바뀌지 않는다(주제가 대기 목록에 있는 동안 키가 변하지 않는다). `project_id`·`topic_id` 필터를 따르고, `kind`를 주면 `[]`이다. 최대 `PENDING_MAX_ITEMS`개(순서의 앞에서부터)이고 넘치면 `truncated: true`(`items`나 `card_topics` 중 하나라도 잘렸으면 참). `count`는 `items` 수 그대로다. 허락 대기와 카드 대기가 함께 있는 주제는 `items`와 `card_topics` 양쪽에 나온다.
- AC-10 [정상] 앱의 '내 답 필요 N'(위쪽 막대, 펫 숫자 배지)은 `items`와 `card_topics`를 합친 서로 다른 주제 수다. 누르면 대기 항목의 주제들(지금 순서) 다음에 카드 대기 주제들(AC-08의 순서: 주제 `created_at`, `topic_id`)로 이동하고 끝에서 처음으로 돌아온다. 이벤트로 이어 간 목록과 다시 연결해 `GET /pending`으로 받은 목록의 순서가 같다.
- AC-11 [정상·경계] 앱은 `topic.updated`로 카드 대기 목록을 이어 간다: 보관되지 않았고 `status == HOLDING`이고 `pending_count == 0`이면 넣고(이미 있으면 그대로), 그 밖이면 뺀다. 넣을 때 `topic.created_at`·`topic.id`로 AC-08의 순서 자리에 넣는다(끝에 붙이지 않는다). 다시 연결하면 `GET /pending`으로 바꿔 넣는다.
- AC-12 [경계] 응답에 `card_topics` 키가 없으면(옛 플러그인) 앱은 `[]`로 읽는다.
- AC-13 [유지] 펫의 자세 신호 `asked`(폰 흔들기)와 허락 말풍선은 지금처럼 허락·질문 대기 항목만 본다. 카드 대기만 있을 때 `asked`는 거짓이다.

## 3. 반드시 유지할 것

- 상태 단어 7개와 이벤트 10종, `events.sse` 10블록 규칙. 새 이벤트·새 상태 단어·새 경로를 만들지 않는다.
- DB 스키마(버전 3)와 저장 자료. 열·표를 더하지 않는다. `contract_version`은 `"1"` 그대로다(키 추가와 판정 확장).
- 카드 보드는 고객 채널이 쓴 그대로 저장·전달한다. 버튼 글자를 그대로 사용자 메시지로 보내는 규칙, 고객 주제에 서식 안내를 붙이지 않는 규칙.
- `topic_busy`(진행 중 전달·허락·질문이 있으면 보관 불가) 조건은 그대로다.
- 카드 버튼이 마지막 메시지일 때만 켜지는 앱 규칙(계약 6절 고객 채널 3항).

## 4. 변경 뒤 책임과 흐름

- **판정의 단일 위치:** '고객 카드 대기'는 `plugin/hejo_app/status.py` 한 곳에서만 판정한다. 주제 상태, 직원 상태, `GET /pending`의 `card_topics`가 모두 그 판정을 쓴다. 다른 파일에 같은 조건을 다시 쓰지 않는다. 버튼 글자는 `constants.py`의 `CUSTOMER_CARD_APPROVE_LABEL` 하나다.
- **알림:** 가져오기(`customer_channel._import`)는 자동 보관 해제 때 `announcer.agent` → `announcer.topic` 순서로 부르고(AC-14), 메시지를 넣은 뒤 `announcer.agent`(카드를 쓴 프로필) → `announcer.topic` 순서로 부르고, 이 경로(자동 보관 해제 포함)의 `topic.updated`는 이륙으로 치지 않게 한다(이륙 기록도 넣지 않는다). 보관·보관 해제(`service.py`)도 직원 상태가 바뀔 수 있으므로 `announcer.agent`를 먼저 부른다. 사장이 보내는 경로(`engine.py`)는 이미 `agent` → `topic` 순서로 부르므로 고칠 필요가 없을 것으로 본다.
- **앱:** `GET /pending`의 `card_topics`와 `topic.updated`가 `PendingBoard`로 들어가고, `PendingBoard`가 '내 답 필요'의 주제 목록(합집합)을 만든다. `AttentionNavigator`와 펫 숫자 배지는 그 목록만 읽는다. 주제 목록 줄·채팅 머리줄·프로젝트 박스는 `Topic.status`·`Project.status`를 그대로 그리므로 화면 코드는 고치지 않는다.

시험이 부르는 이름(이름과 뜻만 고정, 내부 구현은 자유):

```swift
// HejoCore
public struct CardTopic: Sendable, Equatable, Codable {   // JSON: project_id, topic_id, created_at
    public var projectID: String
    public var topicID: String
    public var createdAt: String          // 주제의 created_at(계약의 ts 문자열 그대로, 글자 순서 = 시간 순서)
    public init(projectID: String, topicID: String, createdAt: String)
}
// PendingList.cardTopics: [CardTopic]   (JSON `card_topics`, 키가 없으면 [])
// PendingBoard.cardTopics: [CardTopic]  (읽기 전용, 항상 (createdAt, topicID) 오름차순)
// PendingBoard.init(items:truncated:cardTopics:)  (cardTopics 기본값 [])
// PendingBoard.topicIDsNeedingAnswer / needsAnswerCount  → 대기 항목의 주제들 다음에 카드 대기 주제들(중복 없음)
// PendingBoard.apply(_:)  → .topicUpdated도 반영(AC-11)

// HejoApp
// AttentionNavigator.targets(from:)  → 위 순서, 카드 대기 주제는 CardTopic.projectID를 쓴다
// PetSnapshot.cardTopicIDs: [String],  PetSnapshot.attentionCount → pending과 cardTopicIDs의 서로 다른 주제 수
```

## 5. 기존 경로 판정

| 경로 | 판정 | 내용 |
| --- | --- | --- |
| 계약 8절 "고객 주제는 상태를 바꾸지 않는다", 6절 고객 채널 2항 끝 문장 | 교체 | 새 규칙으로 바꿔 쓴다. 옛 문장을 남기지 않는다 |
| `status.py`의 `HOLDING` 판정 | 통합 | 허락 대기와 고객 카드 대기를 한 판정으로 |
| `announce.py` 이륙 판정 | 유지 + 예외 | 가져오기 경로만 이륙 제외 |
| 시험 `test_stage10_sync.py::test_imported_cards_do_not_change_status_pending_or_agent_status` | 교체 | 옛 계약을 지키는 시험이다. 새 계약(AC-01·03·07)으로 다시 쓴다 |
| `PendingBoard`의 '내 답 필요' 집계 | 통합 | 대기 항목 + 카드 대기 주제 |
| 펫 `asked` 신호·허락 말풍선 | 유지 | AC-13 |

## 6. 위험과 실패 조건

- 판정이 넓으면 끝난 대화가 모두 `HOLDING`이 된다(AC-02로 막는다). 좁으면 표시가 안 뜬다(AC-01).
- 이륙이 잘못 나가면 오늘 이륙 수와 펫 이륙 알림이 틀린다(AC-05·06).
- 주제 목록 조회마다 판정 쿼리가 더해진다. 프로젝트 하나의 주제 전부를 한 번의 조회로 판정한다(주제마다 따로 조회하지 않는다).
- 롤백: 세 커밋(계약·플러그인·앱)을 되돌리면 된다. 저장 자료는 바뀌지 않는다.

## 8. 수락 시험

코드 미작성(구현 갈래가 아래 명세대로 쓴다. 기대값의 소유는 계획 담당이다). 시험은 임시 `HERMES_HOME`과 대역(`plugin/tests/fake_customers.py`, `fake_hermes.py`)으로만 돈다.

| ID | AC | 파일 | 내용과 기대값 |
| --- | --- | --- | --- |
| T-P1 | 01 | `plugin/tests/test_hv14_card_holding.py`(새 파일) | 승인 카드(`next` = 승인·거절·의견·종결) 하나를 가져온 뒤: 주제 `status == "HOLDING"`, `pending_count == 0`. 프로젝트 `status == "HOLDING"`. 주제 목록 `counts.active`가 1 늘고 `counts.done`이 1 줄며 `filter=active`에 그 주제가 나오고 `filter=done`에는 없다 |
| T-P2 | 02 | 같은 파일 | 마지막 메시지가 각각 `next` = 의견·종결 카드 / `next` = `[]` 카드 / 글만 있는 메시지 / 읽지 못한 보드일 때 모두 `DEPARTED`. 승인 카드 뒤에 사용자 메시지가 마지막이면 `HOLDING`이 아니다 |
| T-P3 | 03 | 같은 파일 | 한 주기의 이벤트 순서: 그 주제의 `message.created` 뒤에 `agent.status`(`status: "HOLDING"`, `previous: "STANDBY"`, 프로필 = 연결 프로필) 뒤에 `topic.updated`(`reason: "status"`, `previous_status: "DEPARTED"`, `topic.status: "HOLDING"`, `takeoff: false`) |
| T-P4 | 04 | 같은 파일 | `HOLDING` 주제에 `승인`을 보낸다. 전달이 도는 동안 `BOARDING`. 답이 끝나면 `DEPARTED`이고 그 `topic.updated`는 `takeoff: true`. 그 뒤 `next: []` 카드를 가져와도 상태가 `DEPARTED` 그대로이고 `reason: "status"`인 `topic.updated`가 더 나가지 않는다 |
| T-P5 | 05 | 같은 파일 | `HOLDING` 주제에 글만 있는 행을 가져온다: `DEPARTED`가 되고 그 `topic.updated`는 `takeoff: false`. `summary`의 오늘 이륙 수가 가져오기 전과 같다 |
| T-P6 | 06 | 같은 파일 | 전달이 도는 중(대역 Hermes를 멈춰 둔 상태)에 승인 카드를 가져온다: 그때 `HOLDING`. 전달을 끝낸 뒤에도 `HOLDING`이고 `takeoff: true`인 이벤트가 없다 |
| T-P7 | 07 | 같은 파일 | 연결 프로필의 `Member.status == "HOLDING"`, 다른 멤버는 `STANDBY`. 그 주제 보관 요청이 200이고 주제 `status`는 `HOLDING` 그대로, 연결 프로필은 `STANDBY`가 되며 `agent.status`가 `topic.updated`(`reason: "archived"`, `takeoff: false`)보다 먼저 나간다. 보관 해제하면 다시 `HOLDING` |
| T-P8 | 08 | 같은 파일 | `GET /pending`: 카드 대기 주제 둘(주제 A가 B보다 먼저 만들어짐)일 때 `card_topics`가 `[A, B]` 순서의 `{project_id, topic_id, created_at}` 둘이고(`created_at`은 각 주제의 `created_at`). **A에 새 승인 카드가 더 들어와 A의 카드가 B의 카드보다 늦어져도 순서는 `[A, B]` 그대로다.** `items == []`, `count == 0`, `truncated == false`. `kind=approval`이면 `card_topics == []`. 다른 프로젝트 `project_id`면 `[]`, `topic_id`를 주면 그 주제만. 보관된 주제는 빠진다. 허락 대기와 카드 대기가 함께 있는 주제는 `items`와 `card_topics` 양쪽에 나온다 |
| T-P10 | 14 | 같은 파일 | 승인 카드가 마지막인 고객 주제를 보관한다(연결 프로필 `STANDBY`). 고객의 글만 있는 새 행을 가져온다. 그 주기의 이벤트가 정확히 이 순서다: `agent.status`(`HOLDING`, `previous: "STANDBY"`) → `topic.updated`(`reason: "unarchived"`, `topic.status: "HOLDING"`, `takeoff: false`) → `message.created` → `agent.status`(`STANDBY`, `previous: "HOLDING"`) → `topic.updated`(`reason: "status"`, `topic.status: "DEPARTED"`, `takeoff: false`). 오늘 이륙 수는 그대로다. 같은 준비에서 새 행이 승인 카드이면: `agent.status`(`HOLDING`) → `topic.updated`(`unarchived`, `HOLDING`) → `message.created`이고 그 뒤 `agent.status`와 `reason: "status"`인 `topic.updated`는 나가지 않는다 |
| T-P11 | 08 | 같은 파일 | (가) 같은 초에 만들어진(`created_at`이 같은) 카드 대기 주제 둘: `card_topics`가 `topic_id` 문자열 오름차순이다(시험은 고정 시계로 같은 `created_at`을 만들고 두 id를 직접 비교해 기대 순서를 정한다). (나) 카드 대기 주제가 정확히 `PENDING_MAX_ITEMS`(200)개: `card_topics` 200개, `truncated == false`. (다) 201개(대기 항목은 없음): `card_topics`가 순서의 앞 200개와 같고(201번째 주제가 없음을 id로 확인) `truncated == true`, `items == []`, `count == 0`. 주제 수는 상수를 바꾸지 않고 대역 고객 세션으로 실제로 만든다 |
| T-P9 | 09 | 기존 시험 | `plugin/tests` 전체가 통과한다. 고치는 기존 시험은 옛 계약(카드가 상태를 바꾸지 않음)을 단정하던 것뿐이고, 고친 시험 이름과 이유를 보고서에 적는다 |
| T-C1 | 12 | `apps/macos/HejoCore/Tests/HejoCoreTests/CardHoldingTests.swift`(새 파일) | `PendingList` 디코드: `card_topics` 둘이 든 JSON → `cardTopics` 둘(순서 유지, `createdAt` 포함). 키가 없는 JSON → `[]`. 예시 `pending-list-ok.json`의 `cardTopics`가 예시와 같은 수 |
| T-C2 | 10 | 같은 파일 | 주제 A의 대기 항목 1개 + `cardTopics` [A, B] → `topicIDsNeedingAnswer == [A, B]`, `needsAnswerCount == 2` |
| T-C3 | 11 | 같은 파일 | `apply(.topicUpdated)`: (가) 보관 안 됨·`HOLDING`·`pendingCount 0` → 들어간다. 같은 이벤트를 다시 넣어도 하나. (나) 같은 주제 `BOARDING` → 빠진다. (다) `HOLDING`·`pendingCount 1` → 들어가지 않는다(있었으면 빠진다). (라) 보관됨·`HOLDING`·`pendingCount 0` → 빠진다. (마) `PAGING`·`DEPARTED` → 빠진다. (바) **순서**: 주제 A(`created_at` 이른 쪽)와 B. B의 이벤트가 먼저, A의 이벤트가 나중에 와도 `cardTopics`의 주제 순서는 `[A, B]`. `created_at`이 같으면 `topicID` 오름차순. 이미 `[A, B]`인 상태에서 A의 `topic.updated`(`HOLDING`·`pendingCount 0`)가 다시 와도 `[A, B]`. (사) **재연결 전후 일치**: (바)의 이벤트로 만든 보드의 `topicIDsNeedingAnswer`가, 같은 두 주제를 서버 순서 `[A, B]`로 담은 `PendingList`에서 만든 보드의 값과 같다 |
| T-A1 | 10 | `apps/macos/HejoApp/Tests/HejoAppTests/Terminal/AttentionNavigatorTests.swift`(추가) | 대기 항목(프로젝트 P1·주제 A) + 카드 대기(P2·B) → `targets == [(P1,A), (P2,B)]`. `next`는 A → B → A로 돈다. 카드 대기만 있으면 `targets == [(P2,B)]` |
| T-A2 | 10·13 | `apps/macos/HejoApp/Tests/HejoAppTests/Pet/PetSignalsTests.swift`(추가) | `PetSnapshot`: 대기 항목 주제 A + `cardTopicIDs` [A, B] → `attentionCount == 2`. 연결됨·대기 항목 없음·`cardTopicIDs` [B] → `attentionCount == 1`이고 `PetSignals(snapshot).asked == false` |
| T-A3 | 10·11 | `apps/macos/HejoApp/Tests/HejoAppTests/Terminal/CardHoldingFlowTests.swift`(새 파일, 기존 `Support/TerminalHarness`) | 대역 서버의 `GET /pending`이 `card_topics` 하나를 주면 `attentionCount == 1`이고 `jumpToNextAttention()`이 그 프로젝트·주제를 고른다. 그 주제의 `topic.updated`(`BOARDING`)가 오면 `attentionCount == 0`. 이어서 주제 B, 그다음 더 일찍 만들어진 주제 A의 `topic.updated`(`HOLDING`·`pending_count 0`)가 오면 `jumpToNextAttention()`이 A → B → A 순서로 고르고, 대역 서버가 `card_topics` `[A, B]`를 주게 한 뒤 다시 연결(전체 다시 읽기)해도 같은 순서다. `petSnapshot.cardTopicIDs`가 같은 값을 따른다 |

전체 확인(세 갈래가 끝난 뒤 구현 지휘가 한 번씩):

| 명령 | 작업 폴더 | 기대 |
| --- | --- | --- |
| `python3 -I scripts/check-examples.py` | 저장소 최상위 | 종료 0 |
| `bash scripts/check-private.sh` | 저장소 최상위 | 종료 0 |
| `uv run --directory plugin --with pytest python -m pytest -q -rs tests` | 저장소 최상위 | 종료 0 |
| `swift test` | `apps/macos/HejoCore` | 종료 0 |
| `swift test` | `apps/macos/HejoApp` | 종료 0 |

## 9. 작업 범위와 갈래

병렬 갈래: 있음(3개). 공식 원본은 상태 블록의 `branches`다. K가 먼저 끝나고 P와 A가 동시에 시작한다(가장 긴 선행 사슬 K → P 또는 K → A, 길이 2). K를 선행으로 둔 이유: P의 `test_contract_examples.py`와 A의 `ContractExampleTests`가 `docs/api-examples/`를 읽으므로 예시가 먼저 확정되어야 한다. HejoCore와 HejoApp은 `PendingBoard` 인터페이스를 함께 바꾸므로 한 갈래로 묶었다.

| 갈래 | 내용 | 담당 파일 | 선행 | 난이도 | 완료 조건 |
| --- | --- | --- | --- | --- | --- |
| K | 계약과 예시 | `docs/api-contract.md`, `docs/api-examples/`, `docs/changes/hejo-v1-4/impl-report-k.md` | 없음 | 보통 | `check-examples.py`·`check-private.sh` 종료 0 |
| P | 플러그인 판정·알림·`/pending` | `plugin/hejo_app/`, `plugin/tests/`, `docs/changes/hejo-v1-4/impl-report.md` | K | 어려움 | T-P1~P11 통과 |
| A | 앱 '내 답 필요' 집계 | `apps/macos/HejoCore/`, `apps/macos/HejoApp/`, `docs/changes/hejo-v1-4/impl-report-a.md` | K | 보통 | T-C1~C3, T-A1~A3와 두 패키지 `swift test` 통과 |

갈래 K가 고칠 계약 내용(문장은 계약의 기존 문체를 따른다):

1. 3절 상수 표에 `CUSTOMER_CARD_APPROVE_LABEL` = `승인`.
2. 5절 `Topic.pending_count` 설명에 "고객 카드 대기는 세지 않는다"를 더한다.
3. 6절 `GET /pending`: 응답을 `{items, count, truncated, card_topics}`로, AC-08의 규칙과 '내 답 필요 N'의 새 정의·이동 순서(AC-10). 6절 `GET /summary`의 `departed_today` 정의를 "`takeoff: true`인 `topic.updated`의 수"로 맞추고, 고객 채널 가져오기 때문에 `DEPARTED`가 된 전환은 `takeoff: false`라서 세지 않는다고 적는다(지금 문장은 모든 비-`DEPARTED` → `DEPARTED` 전환을 센다고 읽힌다). 8절 파생 규칙의 이륙 정의, 11.3절 `takeoff` 설명과 같은 뜻이 되게 한다.
4. 6절 고객 채널 1항 **유일성**의 되살리기 문장을 AC-14의 순서로 고친다. 6절 고객 채널 2항 끝 문장("주제 상태는 바뀌지 않는다")을 새 규칙으로 바꾼다: 가져온 뒤 8절대로 다시 판정하고 이벤트 순서는 AC-03, 이 경로의 `topic.updated`는 항상 `takeoff: false`.
5. 8절: 주제 상태 표 1순위와 직원 상태 표 1순위에 고객 카드 대기를 더하고(AC-01·07), 용어 정의(2절의 **고객 카드 대기**)를 넣는다. 파생 규칙의 '내 답 필요 N', 이륙 예외(AC-05), "고객 주제" 항목을 새 규칙으로 바꿔 쓴다. `status == HOLDING`이고 `pending_count == 0`이면 고객 카드 대기뿐인 주제라는 클라이언트 규칙(AC-11)과 보관 규칙(AC-07)을 적는다.
6. 11.3절 `topic.updated`의 `takeoff` 설명과 11.4절의 고객 채널 순서 항목을 위와 맞춘다.
7. 예시: `plugin/pending-list-ok.json`의 응답에 `card_topics`(항목 1개 `{project_id, topic_id, created_at}`, 기존 예시의 고객 주제 id를 쓴다)를 더한다. **새 예시 파일은 만들지 않는다**(예시 수를 세는 시험이 있다). 14절 표의 그 행 설명과 15절 자체 점검 기록에 이번 변경을 적는다. 다른 예시 중 "마지막 메시지가 승인 카드인데 주제 상태가 `DEPARTED`"인 것이 있으면 새 규칙에 맞게 고친다.

공통 금지와 규칙:

- 담당 파일 밖 수정, `design-drafts/`, 이 인계서, `scripts/`, 커밋·푸시. 커밋은 구현 지휘가 한다: K가 끝나면 `contract:` 커밋(계약과 예시만), P·A가 끝나면 `feat(plugin):`·`feat(app):` 커밋.
- P와 A는 계약·예시를 고치지 않는다. 예시가 구현과 맞지 않으면 고치지 말고 보고서에 위치와 이유를 적고 멈춘다.
- Hermes 본체, 실제 `~/.hermes`, `hermes` 명령은 쓰지 않는다(AGENTS.md).
- 각 갈래는 자기 보고 파일에 바꾼 파일, 실행한 명령과 종료 코드, 도달한 증거 수준, 고친 기존 시험과 이유, 남은 문제를 적는다.
- A는 화면 뷰(`Terminal/Views`, `Pet/Views`)를 고칠 필요가 없을 것으로 본다. 고쳐야 한다고 판단하면 이유를 보고서에 적는다.

## 10. 가정·미확정

- [가정] `의견` 흐름에서 전달이 끝난 뒤 새 초안 카드가 가져오기 주기(`CUSTOMER_POLL_SECONDS`, 5초) 안에 늦게 들어오면 주제가 잠깐 `DEPARTED`(이륙)였다가 `HOLDING`이 된다. 전달이 끝나는 순간과 가져오기를 맞추는 일은 이번 범위 밖이다(지금도 같은 순서로 `DEPARTED`가 된다).
- [가정] 펫의 자세와 말풍선은 바꾸지 않는다(AC-13). 숫자 배지만 따른다.
- [가정] 직원 칸의 `HOLDING` 도움말 글자("허락 대기")는 그대로 둔다.
- 미확정 사항 없음.

## 11. 사용자 확인

- 2026-12-12 질문 도구 답: 표시 방식 = "HOLDING 상태로", 대기 기준 = "'승인' 버튼 있는 카드만".
- 같은 날 계획 요약에서 제안한 세부(‘내 답 필요 N’에 포함, `pending_count`는 그대로, 고객 채널 직원도 `HOLDING`, 전달 없는 `HOLDING`→`DEPARTED`는 이륙 아님, 업데이트 직후 조건에 맞는 기존 주제는 바로 `HOLDING`)를 본 뒤 사용자가 개발 시작 화면에서 이 범위로 시작을 승인했다. 계약 변경 승인(AGENTS.md 계약 변경 절차 2항)으로 본다.

## 인계 전 점검

- 현재 코드·계약이 base_commit과 호환되는가: 예(작업 트리 깨끗함, HEAD `4c29241`에서 조사).
- G1 요구: 2절·11절. G2 현황·설계: 1·4·5절. G3 시험: 8절(AC마다 시험 연결, 사전 별도 검토 불필요 사유는 머리말). G4 위험·인계: 머리말·6·9절.
