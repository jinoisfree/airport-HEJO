# 고객 의견 요청의 확인 필요와 새 글 표시: 명세와 설계

- 버전: 1 (2026-12-26). 기준 커밋: `048898a45d99bedbfdc724c3325111cccee5611e`(웹앱 서랍, 원격 main보다 4개 앞)
- 위험도: 일반. 공개 계약과 화면이 바뀌고 표 하나가 더해진다. 기존 표와 행은 바꾸지 않고, 새 표가 잘못되거나 사라져도 새 글 점만 틀리며 대화는 그대로다. 이전 코드는 이 표를 읽지 않으므로 커밋을 되돌리면 원래대로다.
- 필요한 증거 수준: 2(임시 `HERMES_HOME`, 대역 고객 세션, Chromium 화면 시험, 맥 앱 단위 시험). 실제 아이폰과 실제 고객 카드는 배포 뒤 확인한다.

`W` = `plugin/dashboard/webapp`, `M` = `apps/macos/HejoApp/Sources/HejoApp/Terminal`.

## 1. 사용자가 정한 것

| 영역 | 결정(2026-12-26) |
|---|---|
| 확인 필요 | 직원이 의견을 묻는 카드(`의견`·`종결` 버튼만 있는 카드)도 확인 필요다. 맥 앱의 '내 답 필요'도 같다. 2026-12-12의 '승인 카드만' 결정을 대체한다 |
| 자동답변 | 자동으로 나간 답(버튼 없는 카드)은 확인 필요가 아니다 |
| 새 글 표시 | 읽은 자리를 서버에 저장해 웹앱을 껐다 켜도 남는다. 고객 채널에서 들어온 글도 센다 |
| 맥 앱 | 맥에서 읽은 글도 서버에 알려 웹앱의 점이 사라지게 한다 |

그대로 두는 결정: 고객 대화는 답할 것이 있을 때만 서랍의 최근 대화에 나온다. 그래서 자동답변만 온 고객 대화의 새 글은 프로젝트 줄의 점과 그 프로젝트 안의 목록에서 보인다.

에이전트가 정하고 사용자에게 알리는 것:

- 서랍을 닫고 있어도 알 수 있게, 지금 연 대화가 아닌 곳에 새 글이 있으면 화면 위 제목 옆에도 작은 점을 보인다.
- 내가 글을 보낸 대화는 그때까지의 글을 읽은 것으로 본다.
- 처음 적용할 때 이미 있던 글은 모두 읽은 것으로 시작한다.
- 의견 카드가 기다리는 대화는 승인 카드처럼 답하거나 종결하기 전에는 삭제할 수 없다(보관은 된다).
- 의견 카드에 답하지 않은 옛 고객 대화가 있으면 적용 직후 확인 필요에 한꺼번에 나올 수 있다. 실제로 답을 기다리는 것이므로 거르지 않는다.

## 2. 확인한 사실

- `[확인]` 서버의 판정은 `plugin/hejo_app/status.py`의 `_asks_approval` 한 곳이고 `승인`만 본다. 주제 상태, 직원 상태, `GET /pending`의 `card_topics`, 최근 대화의 고객 거르기, 삭제 거절이 모두 이 결과를 쓴다.
- `[확인]` 고객 채널 공용 라이브러리(`conduit_chat.customer_card`)가 만드는 버튼은 셋뿐이다. '승인 대기'와 '못 보냄'은 `승인·거절·의견·종결`, '확인 필요'는 `의견·종결`, 나머지('문의'·'보냄'·'자동 전송'·'거절함'·'종결함'·'직접 답장'·'알림')는 없음. 자동답변이 나가기 전에 올라오는 '문의' 카드에는 버튼이 없으므로 확인 필요가 잠깐 떴다 사라지는 일이 없다.
- `[확인]` 맥 앱과 웹앱은 `status == HOLDING`이고 `pending_count == 0`이면 카드 대기로 센다. 서버 판정만 바꾸면 두 앱의 확인 필요가 함께 바뀐다.
- `[확인]` 웹앱의 안 읽음은 `W/js/session.js`의 메모리에만 있고, `W/js/store.js`의 `isReply`가 `delivery_id` 없는 글(고객 채널, 예약 결과)을 뺀다. 가져온 글은 `message.created`가 이미 `completed`로 오고 `message.completed`는 오지 않는다.
- `[확인]` 맥 앱은 읽은 자리를 서버에 알리지 않는다. 읽음은 `M/Views/ChatView.swift`의 `ReplyVisibility` → `TerminalModel.replyDisplayed`에서 정해진다.
- `[확인]` 고객 카드에는 아이폰 알림이 가지 않는다(`push/rules.py`). 이번에도 바꾸지 않는다.

## 3. 요구와 수락 기준

시험 종류: `py` 서버, `node` 순수 모듈, `web` 크롬 화면, `swift` 맥 앱.

| ID | 수락 기준 | 시험 |
|---|---|---|
| **REQ-1 확인 필요** | | |
| AC-1.1 | 마지막 글이 `의견`·`종결` 카드인 고객 주제는 `HOLDING`이고 `pending_count`는 그대로다. 프로젝트 요약, 카드를 쓴 직원의 상태, `card_topics`, 매개변수 없는 `GET /recent-topics`에 승인 카드와 똑같이 나온다 | py |
| AC-1.2 | 마지막 글이 버튼 없는 카드, 글만 있는 글, 읽지 못한 카드, `종결`만 있는 카드, 내 글이면 고객 카드 대기가 아니다 | py |
| AC-1.3 | 의견 카드 뒤에 자동답변 카드(버튼 없음)가 오면 풀리고 이륙으로 세지 않는다(`takeoff: false`). 의견이나 종결을 보내면 풀린다 | py |
| AC-1.4 | 의견 카드가 기다리는 주제의 삭제는 `409 topic_busy`, 보관은 된다 | py |
| AC-1.5 | 웹앱에서 의견 카드가 오면 머리의 `확인 N`과 서랍의 `확인 필요`가 늘고, 누르면 그 대화가 열리며, 종결을 누르면 사라진다. 자동답변 카드만 오면 늘지 않는다 | web |
| **REQ-2 읽은 자리(서버)** | | |
| AC-2.1 | 새 글은 '그 주제에서 끝난(`completed`) 직원 글이면서 침묵 표시가 아니고, 읽은 자리보다 뒤에 있는 것'이다. 내 글을 보냈다는 이유로는 읽은 것이 되지 않는다(2026-12-26 사용자 결정, 코드 검토 뒤 바꿈). 고객 채널에서 가져온 글과 예약 결과도 센다. 실패·중단·쓰는 중인 글은 세지 않는다 | py |
| AC-2.2 | `GET /unread-topics`는 새 글이 있는 주제마다 `topic_id`·`project_id`·`seq`(마지막 새 글의 순번)를 준다. 보관한 주제와 내장 금융 공간은 뺀다 | py |
| AC-2.3 | `POST /topics/{topic_id}/read {seq}`는 읽은 자리를 앞으로만 옮긴다. 더 작은 값은 무시하고, 마지막 글보다 큰 값은 마지막 글로 자른다. 되풀이해도 같다. 틀린 본문은 `400`, 없는 주제는 `404`. 이벤트는 없다 | py |
| AC-2.4 | 표를 처음 만들 때 있던 글은 모두 읽은 것이다. 다시 시작해도 읽은 자리는 그대로이고, 주제를 지우면 함께 지워진다. 기존 표와 `schema_version`은 그대로다 | py |
| **REQ-3 웹앱 표시** | | |
| AC-3.1 | 새 글이 있는 대화의 줄, 그 프로젝트의 줄에 점이 보이고 화면 낭독기는 `새 글`이라고 읽는다. 고객 대화처럼 최근 대화에 없는 주제의 새 글도 프로젝트 줄에 나온다 | node, web |
| AC-3.2 | 지금 연 대화가 아닌 곳에 새 글이 있으면 머리의 제목 옆에 점이 보이고, 없으면 사라진다 | web |
| AC-3.3 | 웹앱을 닫은 사이 온 글도 다시 열면 점이 있다. 대화를 열어 마지막 글이 화면에 보이면 점이 사라지고, 다시 열어도 없다 | web |
| AC-3.4 | 대화가 열려 있어도 서랍·창에 덮였거나 웹앱이 뒤에 있으면 읽은 것이 아니다. 통화 중에 소리로 들은 답은 읽은 것이다 | node, web |
| AC-3.5 | 읽음을 보내다 실패해도 이 화면의 점은 되살아나지 않고, 다음에 목록을 읽을 때 다시 보낸다. 목록을 읽지 못하면 있던 점을 그대로 둔다. 읽는 사이 온 글의 점을 늦은 응답이 지우지 않는다 | node |
| AC-3.6 | 다시 연결할 때와 서랍을 열 때 새로 읽어, 다른 기기에서 읽은 대화의 점이 사라진다. 보관하거나 지운 대화의 점은 바로 사라진다. 로그아웃하면 모두 버린다 | node, web |
| **REQ-4 맥 앱의 읽음 알림** | | |
| AC-4.1 | 맥에서 화면에 보인 끝난 직원 글(고객 채널 글 포함)의 순번을 서버에 알린다. 같은 순번을 두 번 보내지 않는다. 통화 중에 들은 답도 알린다 | swift |
| AC-4.2 | 2분 넘게 키보드와 마우스 입력이 없으면 자리를 비운 것으로 보고 알리지 않는다. 돌아와 입력이 생기면, 그 대화가 아직 열려 있을 때 알린다 | swift |
| AC-4.3 | 알리기에 실패하거나 서버가 이 경로를 몰라도 오류를 보이지 않고, 맥 앱의 기존 새 글 표시는 지금과 똑같다 | swift |

## 4. 구조

**자료의 소유**

| 자료 | 칸 | 원본 | 쓰는 주체 | 수명 |
|---|---|---|---|---|
| `topic_reads(topic_id PRIMARY KEY → topics ON DELETE CASCADE, read_seq INTEGER NOT NULL)` | 개인 칸(플러그인 DB) | 이 표 | `plugin/hejo_app/reads.py`만. 표는 `store.py`가 만든다 | 주제와 같다. 글 내용은 담지 않는다 |
| 웹앱 `state.unread` | 개인 칸(화면 메모리) | 위 표에서 계산한 응답의 사본 | `session.js` | 로그아웃하거나 닫으면 버린다 |
| 맥의 보낼 읽음 | 개인 칸(앱 메모리) | 화면 | `ReadReporter` | 연결이 바뀌면 버린다 |

**흐름.** 서버가 새 글을 계산하고(`reads.py`), 웹앱은 연결할 때와 서랍을 열 때 읽고 그 사이는 이벤트로 잇는다. 화면에 보이면 읽은 자리를 보낸다. 새 이벤트와 `Topic`의 새 필드는 없다.

**계약에 더할 확장 경로**(4절 경로 표와 예시 파일 밖, `GET /recent-topics`와 같은 방식)

- `GET /unread-topics` → `{items: [{topic_id, project_id, seq}]}`. 순서는 정하지 않는다. 매개변수는 없다.
- `POST /topics/{topic_id}/read` `{seq: int}` → `200 {topic_id, seq}`(저장된 읽은 자리). `seq`가 1 이상의 정수가 아니거나(참·거짓 포함) 모르는 필드가 있으면 `400 invalid_request`, 없는 주제는 `404 topic_not_found`. 보관한 주제도 받는다.

**검토한 대안**

| 안 | 버린 이유 |
|---|---|
| `Topic`에 `unread` 필드 | 모든 목록과 이벤트에 계산이 붙고, 읽을 때마다 이벤트가 필요하며, 맥 앱과 예시 파일이 함께 바뀐다 |
| 브라우저 저장소에 저장 | 웹앱의 저장 금지 규칙에 어긋나고 맥에서 읽은 것을 모른다 |
| 버튼이 하나라도 있으면 확인 필요 | 앞으로 고객 채널이 답과 무관한 버튼을 더하면 잘못 뜬다. `승인`이나 `의견`이 있을 때로 정한다 |
| 의견 카드만 웹앱에서 따로 판정 | 맥과 숫자가 달라지고 판정이 두 곳이 된다 |

**알고 남기는 것**

- 직원 둘이 함께 답할 때, 먼저 시작했지만 늦게 끝난 답은 뒤 순번을 이미 읽었으면 새 글로 세지 않는다. 지금의 맥·웹앱과 같다. 통화에서 소리로 읽지 않은 후속 답 뒤의 답을 소리로 들었을 때도 같다.
- 웹앱이 열려 있는 동안 맥에서 읽은 것은 바로가 아니라 다시 연결하거나 서랍을 열 때 반영된다.

## 5. 기존 경로 판정

| 경로 | 판정 |
|---|---|
| `status.py`의 `_asks_approval`, `CUSTOMER_CARD_APPROVE_LABEL` | 교체. `_asks_owner`와 `CUSTOMER_CARD_ASK_LABELS = ("승인", "의견")`. 옛 이름은 지운다 |
| 웹앱의 메모리 안 읽음(`replies`, `noteReply`, `countReply`, `markSeen`) | 통합. 같은 자리에서 서버 값을 합친다 |
| `isReply`의 `delivery_id` 조건 | 제거 |
| 맥의 `ReplyReadTracker`, `InstagramActivity` | 유지. 서버에 알리는 일만 옆에서 한다 |

## 6. 갈래 사이의 약속

계약 문서는 갈래를 시작하기 전에 이 대화가 `contract:` 커밋으로 먼저 고친다.

```python
# constants.py (P)
CUSTOMER_CARD_ASK_LABELS = ("승인", "의견")
# reads.py (R). 침묵 판정은 push/rules.py의 silent()를 쓴다. 새로 만들지 않는다.
def unread_topics(store) -> list[dict]          # [{"topic_id", "project_id", "seq"}]
def mark_read(store, topic_id: str, seq: int) -> int   # 저장된 읽은 자리
# service.py: unread_topics() / mark_topic_read(topic_id, body).  api.py: 라우트 두 개
```

- R의 조회: 보관하지 않고 금융 공간이 아닌 주제에서 `seq > read_seq`인 끝난 직원 글만 훑어 주제마다 마지막 새 글의 순번을 적는다. 표 만들기와 첫 채우기는 한 트랜잭션이다.

```js
// contract.js State (S)
// unread: Object<topicId, {projectId: string|null}>   있으면 새 글이 있다. projectId는 아직 모르면 null
// api.js (S)
unreadTopics(): Promise<{items}>        // GET /unread-topics
markRead(topicId, seq): Promise         // POST /topics/{id}/read
// store.js (S)
isReply(message)                        // 끝까지 쓴 직원 글(delivery_id를 보지 않는다)
// session.js (S): markSeen(topicId)의 이름과 부르는 때는 그대로. readRecents()는 새 글 목록도 함께 읽는다
// counts.js (V)
marksOf(project, state, summary)        // → {waiting, running, isNew}
```

- S의 합치기: 응답에 있는 주제는 `latest`를 올린다. 응답에 없는 주제는 요청 중에 새 글 이벤트가 온 것만 남기고 읽은 것으로 본다. 이 화면에서 이미 읽었는데 응답에 있으면 읽음을 다시 보낸다.
- S의 이벤트: `message.completed`와, `completed`로 온 `message.created`(가져온 글·예약 결과)를 센다. 지금 열지 않은 대화에 점을 켜면 새 글 목록 읽기를 기존 1초 모으기에 싣는다(이어받으며 다시 온 지난 글을 가리고, 모르는 프로젝트를 안다). 보관이 풀려도 같다.
- V: 서버를 부르지 않고 `state.unread`만 읽는다. 대화 줄의 점은 지금 자리와 모양 그대로다. 프로젝트 줄은 이름과 화살표 사이, 머리는 제목 바로 뒤에 8px 점(`--accent`)을 둔다. 점은 `aria-hidden`이고 말은 이름표에 `새 글`로 넣는다('확인 필요' 창의 '읽지 않은 답'도 같은 말로 바꾼다). 새 testid는 만들지 않는다.

```swift
// HejoCore PluginClient (M)
public func markTopicRead(id: String, through seq: Int) async throws
// M/Logic/ReadReporter.swift (M): 시계·입력 없는 시간·보내기를 받아 화면 없이 시험한다
```

- M: `ReplyVisibility`의 `counts`에서 `deliveryID` 조건을 빼고, `replyDisplayed`는 기존 표시(`replyReads.markRead`)에만 그 조건을 남긴다. 입력 없는 시간은 `CGEventSource`의 마지막 입력 시각으로 읽는다(권한이 필요 없다).

## 7. 갈래

| ID | 일 | 담당 파일 | 앞 갈래 |
|---|---|---|---|
| P | 확인 필요 판정 | `plugin/hejo_app/status.py`, `constants.py`, `plugin/tests/test_hv14_card_holding.py`, `test_dev_link_views.py`, `test_recent_topics.py` | 없음 |
| R | 읽은 자리 저장과 경로 | `plugin/hejo_app/reads.py`(신규), `store.py`, `service.py`, `api.py`, `plugin/tests/test_topic_reads.py`(신규), `test_contract_examples.py` | 없음 |
| S | 웹앱 상태 | `W/js/session.js`, `store.js`, `api.js`, `contract.js`, `plugin/tests/webapp/session.test.mjs`, `store.test.mjs`, `api.test.mjs` | 없음 |
| V | 웹앱 화면 | `W/js/counts.js`, `W/js/views/drawer.js`, `header.js`, `topics.js`, `chat.js`, `W/css/drawer.css`, `header.css`, `plugin/tests/webapp/counts.test.mjs`, `drawer.test.mjs`, `chat.test.mjs` | 없음 |
| M | 맥 앱의 읽음 알림 | `M/Logic/ReadReporter.swift`(신규), `M/Model/TerminalModel.swift`, `M/Views/ChatView.swift`, HejoCore `Network/PluginClient.swift`, 시험 `ReadReporterTests.swift`·`TopicReadTests.swift`(신규) | 없음 |
| T | 화면 시험 | `plugin/tests/test_webapp_drawer.py`, `test_webapp_light.py` | V(실제로는 P·R·S·V를 합친 뒤 시작) |

이 대화만 고치는 파일: `docs/api-contract.md`, `docs/ARCHITECTURE.md`, `CHANGELOG.md`, 이 폴더의 문서.

더 나누지 않은 이유: S의 네 파일은 한 흐름이고, 서버의 `store.py`·`service.py`·`api.py`는 갈래마다 몇 줄뿐이라 나누면 맞추는 일이 더 크다.

각 갈래의 지시에 넣을 것: 이 문서의 3·6절, 담당 파일만 Write/Edit로 수정하고 셸로 고치지 않기, 커밋하지 않기, 임시 `HERMES_HOME`만 쓰기, 실제 `~/.hermes`를 건드리지 않기, 담당 시험의 명령과 결과 보고.

## 8. 통합과 점검

1. 계약 커밋: 3절 상수, 6절 두 경로와 삭제 문장, 8절 고객 카드 대기의 뜻과 표, 10절 새 표, 15절 이력. `check-examples.py`와 `check-private.sh`를 통과시킨다.
2. P·R·S·V·M을 동시에 돌리고, 합친 뒤 T를 돌린다.
3. 자동 점검: 웹앱 순수 시험 전부, 플러그인 시험(공용 도구 `test-host`), 크롬 화면 시험 `test_webapp_drawer.py`·`test_webapp_light.py`·`test_webapp_browser.py`, 맥은 바뀐 부분의 시험과 빌드. 맥 앱 전체 시험은 사용자가 정한 순서대로 릴리스 뒤에 한다.
   서로 기대지 않는 묶음(순수 시험, 플러그인 시험, 화면 시험 파일별, 맥 시험)은 동시에 돌린다. 화면 시험은 이 컴퓨터가 버티는 만큼만 겹치고, 시간에 민감해 실패한 것은 혼자 다시 돌려 두 결과를 함께 적는다. 시험을 빼거나 줄이지 않는다.
4. 크롬에서 의견 카드, 자동답변 카드, 닫은 사이 온 글을 넣고 서랍과 머리의 그림을 찍어 눈으로 본다.
5. 코드 검토: 구현에 참여하지 않은 하위 에이전트 하나에 변경분을 읽기 전용으로 보인다(자체 점검으로 기록).
6. `check-private.sh`(자체 시험 포함)를 통과한 뒤 커밋하고, 푸시 승인을 요청한다. 배포와 맥 앱 릴리스는 별도 승인이다.

범위 밖: 고객 카드의 아이폰 알림, 자동답변 규칙과 고객 채널 코드, 최근 대화에 나오는 고객 대화의 기준, 맥 앱의 새 글 표시 모양, `VERSION`.
