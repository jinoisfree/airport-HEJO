# hejo-v1-4 구현 보고: 갈래 K(계약과 예시)

- 배정: 작업 717fd906-8649-4e04-a421-935192f80435 · 세대 1 · 갈래 K · 전달 0049ec9d-2d69-4943-87d4-ac4ec77d5036
- 시작 시점: `git rev-parse HEAD` = `13ab1dafcfcae272523d0508ee892155d7e5e1ec`, `git status --short` = 비어 있음(브랜치 `hejo/v1`).
- 커밋·스테이징은 하지 않았다(지휘 대화가 `contract:` 커밋을 만든다).

## 1. 바꾼 파일과 절

`docs/api-contract.md`

| 절 | 내용 | 인계서 9절 항 |
| --- | --- | --- |
| 3절 상수 표 | `CUSTOMER_CARD_APPROVE_LABEL` = `승인` 행 추가(정확히 같은 글자일 때만 맞음) | 1 |
| 4절 경로 표 | `/pending` 행 설명에 `card_topics`, `/summary` 행 설명을 "오늘 이륙 수(`takeoff: true`인 DEPARTED 전환)"로. 행 수 47 그대로 | 3 |
| 5절 `Topic` | `pending_count`에 "고객 카드 대기(8절)는 세지 않는다" | 2 |
| 6절 주제 보관 | 고객 카드 대기는 진행 중인 일이 아니라 보관 가능, 보관해도 주제는 `HOLDING`이고 직원 상태에서만 빠짐(AC-07) | 5(보관 규칙) |
| 6절 `GET /pending` | 응답 `{items, count, truncated, card_topics}`. `card_topics` 규칙(주제 `created_at` 오름차순·같으면 `topic_id` 문자열 오름차순, 순서 불변, 보관 제외, `project_id`·`topic_id` 필터, `kind`가 있으면 `[]`, 최대 `PENDING_MAX_ITEMS`, 양쪽 출현), `truncated`(둘 중 하나라도 잘리면 참), `count`는 `items` 수, '내 답 필요 N'과 이동 순서(AC-10), 키가 없으면 `[]`(AC-12) | 3 |
| 6절 `GET /summary` | `departed_today` = `takeoff: true`인 `topic.updated`의 수, 가져오기로 인한 `HOLDING`→`DEPARTED`(`takeoff: false`)는 세지 않음 | 3 |
| 6절 고객 채널 1항 유일성 | 되살리기 순서를 AC-14대로(`agent.status` → `topic.updated`(`unarchived`, `takeoff: false`) → `message.created`… → `agent.status` → `topic.updated`) | 4 |
| 6절 고객 채널 2항 | 끝 문장 "주제 상태는 바뀌지 않는다"를 삭제하고 새 규칙(8절대로 재판정, 순서 AC-03, 이 경로의 `topic.updated`는 항상 `takeoff: false`, 이륙 기록 없음)으로 교체 | 4 |
| 8절 | 머리말 단어 대응에 "고객 카드 승인 대기 포함", 용어 **고객 카드 대기** 정의(AC-02 경계 포함), 주제 상태 1순위·직원 상태 1순위에 추가(직원은 보관되지 않은 주제의 카드 `author_profile`), 2순위 `PAGING` 괄호 문구 보정. 파생 규칙: '내 답 필요 N' 재정의, 카드 대기 목록 클라이언트 규칙(`status == HOLDING`·`pending_count == 0`, 순서 자리 삽입, AC-11), 보관 규칙(AC-07), 이륙 예외(AC-05·06), "고객 주제" 항목을 새 규칙으로 바꿔 씀(AC-04 포함). 옛 "상태를 바꾸지 않는다" 문장은 남기지 않았다 | 5 |
| 11.3절 | `topic.updated`의 `takeoff` 설명(가져오기 경로는 항상 `false`, `departed_today`는 `true`만 셈) | 6 |
| 11.4절 | 2항(카드 대기뿐인 `HOLDING`은 사용자 메시지로 `BOARDING`이 되고 `agent.status`가 먼저), 7항(보관·보관 해제의 `agent.status` 선행), 10항 (b)·(d)(되살리기와 가져오기 뒤 순서, 항상 `takeoff: false`) | 6 |
| 14절 | `plugin/pending-list-ok.json` 행 설명 | 7 |
| 15절 | hejo-v1-4 기록 한 항목 | 7 |

`docs/api-examples/plugin/pending-list-ok.json`: 응답에 `card_topics` 1개 추가. 다른 예시 파일은 고치지 않았고 새 파일은 만들지 않았다(예시 수 207 그대로).

## 2. 실행한 명령과 종료 코드(저장소 최상위)

| 명령 | 결과 | 종료 코드 |
| --- | --- | --- |
| `python3 -I scripts/check-examples.py` | `checked 207 examples` | 0 |
| `bash scripts/check-private.sh` | `ok: 개인정보 검사 통과 (파일 729개)` | 0 |
| `find docs/api-examples -type f \| wc -l` | 207 | 0 |

증거 수준: 문서 갈래의 완료 조건(두 검사 도구 통과)에 도달했다. 플러그인·앱 시험은 이 갈래에서 돌리지 않았다.

## 3. 판단이 필요했던 곳과 결정

1. **예시에 쓸 고객 주제.** 기존 고객 주제는 `topic_example_11`(`proj_example_5`, instagram, `created_at` `2026-01-01T00:00:00Z`)과 `topic_example_12`(읽지 못한 카드)뿐이다. 승인 카드를 가진 것은 `topic_example_11`(seq 2, `event-message-created-card.json`·`messages-list-card.json`)이므로 이 주제를 썼다. 예시는 "seq 2 승인 카드가 마지막 메시지인 시점"의 스냅숏이다. 같은 주제의 `topics-get-customer.json`·`topics-list-customer.json`·`messages-list-card.json`은 그 뒤(seq 5, `next: []` 카드가 마지막)의 스냅숏이라 `DEPARTED`가 맞다. 예시들이 서로 다른 시점이라는 점은 기존 예시들과 같은 관행이다.
2. **"마지막 메시지가 승인 카드인데 `DEPARTED`"인 예시 찾기.** `card.next`가 든 예시는 `messages-list-card.json`·`event-message-created-card.json` 둘뿐이다. 주제 상태를 담은 고객 예시를 모두 확인했다: `topics-get-customer.json`·`topics-list-customer.json`의 `topic_example_11`(마지막 메시지 seq 5 `next: []` → `DEPARTED` 맞음), `topic_example_12`(읽지 못한 카드 `card: null` → `DEPARTED` 맞음), `event-topic-updated-customer.json`(메시지가 없는 생성 시점 → `DEPARTED` 맞음), `projects-get-customer-channel.json`(두 주제 모두 `DEPARTED`이므로 프로젝트 `DEPARTED`, mira `STANDBY` 맞음). 고칠 예시는 없었다.
3. **11.4절 10항 (d)의 순서.** AC-14의 "새 메시지마다 `message.created` → `agent.status` → `topic.updated`"를 "그 주제의 새 메시지를 모두 낸 뒤 `agent.status` → `topic.updated` 한 번"으로 적었다. 기존 10항 (d)가 "마지막에 `topic.updated`(responder)"였고, 현재 `customer_channel._import`도 행 반복 뒤에 `announcer.topic`을 한 번 부르며, 인계서 4절도 "메시지를 넣은 뒤 `announcer.agent` → `announcer.topic`"이라서 같은 뜻으로 읽었다. 한 주기에 행이 하나인 T-P3·T-P10과도 맞다.
4. **`reason` 선택.** 가져오기 뒤 `topic.updated`는 상태가 바뀌면 `status`, 상태는 그대로이고 `default_recipient`만 바뀌면 `responder`로 적었다(기존 11.3절 "해당하는 것 중 앞에 있는 것" 규칙과 같다).
5. **11.4절 2항.** 옛 문장 "이미 `HOLDING`이면 나가지 않는다"가 카드 대기뿐인 `HOLDING`과 충돌하므로(사장이 글을 보내면 `BOARDING`이 된다, AC-04) "허락·질문 대기 때문에 `HOLDING`·`PAGING`이면"으로 좁히고 카드 대기의 경우를 적었다. 인계서 9절 항목 목록에는 없지만 6항(11.4절을 맞춘다)의 범위로 보았다.
6. **주제 보관 문장(6절).** AC-07의 "고객 카드 대기 주제는 보관할 수 있다"를 보관 경로 설명에도 한 줄 더했다(8절 보관 규칙을 가리킴).
7. **'내 답 필요 N'(8절).** "보관되지 않은 주제 중 `HOLDING` 또는 `PAGING`인 주제의 수"로 적었다. 보관된 카드 대기 주제는 `HOLDING`이지만 `card_topics`에 없으므로, '보관되지 않은'을 넣어야 `/pending` 합집합과 같아진다(허락·질문이 있는 주제는 `topic_busy`라 보관되지 않는다).

## 4. 갈래 P·A가 알아야 할 것

- 예시 값: `card_topics` = `[{"project_id": "proj_example_5", "topic_id": "topic_example_11", "created_at": "2026-01-01T00:00:00Z"}]`. 요청에 쿼리가 없다(필터 없음). `items`·`count: 2`·`truncated: false`는 그대로다.
- **P:** `plugin/tests/test_contract_examples.py`의 재생 시험은 `seed.customer_world`에서 `topic_example_11`에 메시지 5개(마지막 seq 5가 `next: []` 카드)를 넣는다. 그대로면 `/pending` 재생의 `card_topics`가 `[]`가 되어 예시와 다르다. `pending-list-ok.json`의 앞 상태(`_prepare`)에서 `proj_example_5`·`topic_example_11`이 있고 마지막 메시지가 seq 2 승인 카드가 되도록(예: seq 3~5와 그 전달을 지우거나 그 시점까지만 시드) 만들어야 한다. 그 예시의 재생 환경에 고객 세계 시드가 들어 있는지도 확인이 필요하다. `topics-get-customer.json` 등 다른 고객 예시는 지금 시드(seq 5 마지막) 그대로 `DEPARTED`가 맞다.
- **P:** 11.4절 10항 (d)는 "주제의 새 메시지를 모두 낸 뒤 `agent.status` → `topic.updated` 한 번"으로 적었다(3절 3번).
- **A:** `apps/macos/HejoCore/Tests/HejoCoreTests/ModelAndReducerTests.swift`의 `fromPendingList`(예시 `pending-list-ok`)는 지금 `needsAnswerCount == 2`, `topicIDsNeedingAnswer == ["topic_example_1", "topic_example_3"]`를 단정한다. 새 계약에서는 `card_topics`가 더해져 `3`, `["topic_example_1", "topic_example_3", "topic_example_11"]`이 된다(이 시험은 A의 담당 파일이다). T-C1의 "예시의 `cardTopics`가 예시와 같은 수"는 1이다. `ContractExampleTests`의 `pending-list-ok.json` 대응도 새 키를 읽는지 확인이 필요하다.

## 5. 남은 문제

- `docs/ARCHITECTURE.md` 21행(관제 방송: '내 답 필요'의 원본을 `pending`으로 적음)은 이 갈래의 담당 파일이 아니라 고치지 않았다. 계약이 원본이고 표 성격의 요약이라 모순은 아니지만, 필요하면 후속 문서 정리에서 "+ 고객 카드 대기"를 적을 수 있다.
- 15절 첫 항목의 예시 수(191개)는 옛 기록이라 그대로 두었다(이번 기록에 207개를 적었다).
- 인계서와 계약이 서로 맞지 않아 멈춘 곳은 없다.
