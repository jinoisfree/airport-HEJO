# 설계 (판 2, 2026-12-24, 계획 검증 1회차 반영)

위험도: 고위험. 권한 판정과 저장 구조가 바뀐다.

## 0. 칸 배치

| 자료 | 소유 칸 | 공식 원본 | 쓰기 주체 | 수명 |
| --- | --- | --- | --- | --- |
| 직원 단위 허용 | 개인 칸(플러그인 DB) | `agent_grants` 표 | `agent_grants.py`만 | 사용자가 취소하거나 HEJO가 같은 이름의 직원을 고용할 때까지. 주제·프로젝트를 지워도 남는다 |
| 주제 단위 허용 | 개인 칸(플러그인 DB) | `topic_grants` 표(기존) | 기존 경로 | 바뀌지 않음 |
| 대기와 결과 | 개인 칸(플러그인 DB) | `pending` 표(기존) | 기존 경로. 헤드는 `memory_store.py`로 읽기만 | 바뀌지 않음 |
| 질문 대기 시간 | Hermes 프로필 설정 | Hermes `config.yaml` | `hermes_admin.py` | Hermes 소유. HEJO는 사본을 두지 않는다 |

HEJO에는 직원(프로필)을 지우는 기능이 없다. HEJO 밖에서 지우면 허용 행은 남지만 쓰이지 않는다. HEJO 밖에서 같은 이름으로 다시 만들면 이전 허용이 이어지며, 설정의 목록에서 보고 취소할 수 있다. 알려진 한계로 남긴다.

`docs/ARCHITECTURE.md`에는 개인 칸 목록에 직원 단위 허용을, 모듈 설명에 `agent_grants.py`와 `approval_text.py`의 책임을 한 줄씩 더한다.

## 1. 구조

### 공용 판정 `plugin/hejo_app/approval_text.py` (통합 담당이 먼저 만든다)

`mcp_request(payload) -> McpRequest(server, tool) | None`. Hermes의 연결 도구 승인만 알아본다.

- `description` 전체가 `Server '<server>' is configured 'trust: untrusted'. Approve to run '<tool>' once, …` 문구와 맞고(허락 범위를 적은 가운데 부분은 요청마다 다르므로 `once`만 있는 짧은 형태도 알아본다),
- `command`가 `MCP tool '<tool>' on UNTRUSTED server '<server>' wants to run.`으로 시작하고,
- 두 곳의 서버와 도구 이름이 같을 때만 값을 준다. 이름에는 따옴표와 줄바꿈을 허용하지 않는다.

문구의 출처는 Hermes `tools/mcp/policy.py`의 `_ask_for_call`이다. 지출 한도를 넘는 호출은 `session` 없이 오므로 아래 `offer`에서 빠진다.

Hermes 문구가 바뀌면 `None`이 되어 버튼이 사라지고 계속 묻는다. 안전한 쪽으로 실패한다.

### 직원 단위 허용 `plugin/hejo_app/agent_grants.py`

이 표에 닿는 유일한 모듈이다.

```sql
CREATE TABLE IF NOT EXISTS agent_grants (
  id TEXT PRIMARY KEY, profile TEXT NOT NULL, server TEXT NOT NULL, tool TEXT NOT NULL,
  created_at TEXT NOT NULL, UNIQUE(profile, server, tool))
```

- `offer(payload, topic_id)`: 줄 수 있으면 `McpRequest`. 조건은 `mcp_request`가 값을 줌, `offers`에 `session`이 있음, 결제 요청 아님, 고객 채널 주제 아님.
- `granted(profile, payload, topic_id)`, `add`, `list`, `remove(profile, id)`, `forget(profile)`.
- 화면(`views.pending`), 응답(`service.respond_pending`), 자동 응답(`engine._on_approval`)이 모두 `offer` 하나를 쓴다. 버튼이 보이는 조건과 자동 허용 조건이 갈라지지 않는다.
- **허용은 한 곳에만 적는다.** `scope: "agent"`면 `agent_grants`에만 쓰고 `topic_grants`에는 쓰지 않는다. 지금 `service.py:1376`은 `allow_always_topic`이면 늘 `topic_grants`에 쓰므로 이 분기를 나눈다. 그래야 취소한 뒤 버튼을 눌렀던 주제에서도 다시 묻는다. 사용자가 전에 '이 주제에서 항상'을 따로 눌렀으면 그 주제 허용은 남는다.
- Hermes에 응답을 보내지 못해 카드가 되돌아와도 허용 행은 남는다. 기존 주제 허용과 같다.
- `_on_approval`의 자동 응답 경로는 지금 것을 그대로 쓰고 조건만 "주제 허용 또는 직원 허용"으로 넓힌다.
- 고용 트랜잭션에서 `forget(name)`을 부른다.

### 원래 대화

`views._pending_origin`은 전달 자신의 `head_route`를 먼저 쓴다. 없고 `follow_up_of`가 있으면 같은 `topic_session`에서 그 전달보다 앞이고 그 전달의 `created_at`에서 `FOLLOW_UP_WATCH_HOURS` 안인 가장 최근 `head_route`를 쓴다. 원래 주제가 `archived = 0`일 때만 돌려준다. 기준 시각이 전달의 시각이라 나중에 읽어도 값이 같다.

`follow_up_of`의 기반 전달은 "바로 앞에 실행된 일반 전달"이지 그 작업을 시작한 전달이 아니다(`engine.py:637-640`). Hermes는 어느 글이 백그라운드 작업을 시작했는지 알려 주지 않는다. 그래서 기반 전달에 `route`가 없다고 직원 대화로 두면, 헤드가 맡긴 작업이 도는 사이 사용자가 직원에게 한마디만 써도 그 승인이 다시 헤드에서 빠진다. 이번에 고치려는 누락이 바로 이 경우다.

반대로 사용자가 직접 시킨 작업의 승인이 헤드 대화로 셀 수 있다. 직원 대화에도 같은 카드가 보이므로 답할 길은 남는다. 네 경우의 기대값을 `test_follow_up.py`에 고정한다.

| 24시간 안의 앞선 글 | 대기가 생긴 차례 | `origin` |
| --- | --- | --- |
| 헤드가 맡김 | 자동으로 이어진 차례 | 헤드 주제 |
| 헤드가 맡김 → 사용자가 직접 씀 | 자동으로 이어진 차례 | 헤드 주제 |
| 헤드가 맡김 → 사용자가 직접 씀 | 사용자 글의 차례 | 없음 |
| 헤드가 맡긴 글이 없거나 24시간보다 앞 | 자동으로 이어진 차례 | 없음 |

### 답할 주제 (HejoCore)

`Pending.answerTopicID = origin?.topicID ?? topicID`, `answerProjectID`도 같다. `PendingBoard.topicIDsNeedingAnswer`가 이것을 쓴다. `projectID(forTopic:)`은 직원 주제와 원래 주제를 모두 찾는다. 답 읽음 처리가 직원 주제로 부르기 때문이다. `items(forTopic:)`은 그대로다. `add`는 같은 id가 있으면 그 자리에서 바꾼다.

### 맥 화면

- 카드 보이기는 `TerminalModel.focusPending(topicID:)` 하나가 맡는다. 지금 선택된 주제가 그 주제이고 `pending.items(forTopic:)`이 비어 있지 않을 때만 `presentation.pendingFocusTopicID`를 잡는다. 주제를 고른 **뒤** 부른다.
- 부르는 곳은 셋이다.
  - `jumpToNextAttention()`(N 버튼). 이 함수는 `openTopic`을 부르지 않고 `openInChat { selectProject(…) }`로 간다. 이 동기 경로를 그대로 두고 바로 뒤에 `focusPending`을 더한다. 대상의 프로젝트는 `answerProjectID`이므로 헤드 주제면 관제실 프로젝트가 선택된다. `enterHead`도 같은 `selectProject`로 들어가므로 별도 분기는 필요 없다.
  - `openTopic(id:)`의 세 갈래(간단 창, 관제실, 일반 프로젝트). 펫과 알림 클릭이 여기를 지난다.
  - `selectLightTopic`. 지금 직접 값을 넣는 줄을 이 함수로 바꾼다.
- 이미 그 주제를 보고 있고 카드만 화면 밖일 때 N을 눌러도 카드가 보여야 한다.
- `loadPendingAndSummary`: 읽기 시작부터 온 대기 이벤트를 모았다가 새 목록 위에 다시 적용한다. 실패하면 1·3·9초 뒤 다시 읽고 연결이 바뀌면 멈춘다. `resetAndRetry`는 재구독이 열린 뒤 다시 읽는다.
- 알림: 허락·질문 이벤트를 받은 뒤 1초 안에 해결 이벤트가 오면 보내지 않는다. 해결되면 `withdraw(id:)`로 지운다. `NotificationDispatcher`가 스스로 해결 id를 기억한다. 자동 허용은 요청과 해결 이벤트 사이에 Hermes 응답을 기다리므로(`engine.py:980`) 그 응답이 1초를 넘으면 알림이 잠깐 떴다가 지워진다. 기다림은 초기화 인자 `wait`(기본은 1초 잠들기)로 받고 시험은 직접 푸는 기다림을 넣는다. 실제 시간에 기대는 시험은 쓰지 않는다.
- 펫의 허락·질문 말풍선은 `topicID`에 답할 주제를 넣는다. 말풍선 답장은 `kind == .reply`에만 붙으므로(`Pet/Window/PetController.swift:333`) 답장 대상은 바뀌지 않고, `PetController`는 고치지 않는다.

### 헤드

`memory_store`가 `pending`을 읽어 `waits(topic_ids)`를 준다. 관리 중인 직원만 거른다. `reply_of`에 `denied`, `timed_out` 수를 더한다. 헤드의 응답 동작은 만들지 않는다.

### 질문 대기 시간

`AgentConfigSnapshot`에 `question_timeout`과 고칠 키 경로를 더한다. 읽기 규칙은 Hermes `approval/clarify_gateway.py`의 `resolve_clarify_timeout`과 같다. 이미 쓰는 공개 설정 읽기·쓰기만 쓰므로 `hermes_surface.json`은 바뀌지 않는다.

### 결제 판정

- `surface`, `tool_name`, `pattern_key`, `action`, `description`의 규칙은 그대로다.
- `command`는 맨 앞이 `Fill (a) payment|credit|debit card`일 때만 결제로 본다.
- `mcp_request`가 값을 주면 `command`를 보지 않는다.
- 실제 카드 입력은 Hermes가 `surface="vault-payment"`와 고정 설명문을 함께 보낸다(`tools/browser_vault_tool.py:1279`). 어느 하나만 와도 계속 막힌다.

### 거절 로그

`engine._decline`은 화면에 보일 곳이 없는 승인·질문을 조용히 거절한다. 거절할 때 종류와 직원 이름만 `log.info` 한 줄로 남긴다. 명령, 설명, 질문 내용은 적지 않는다. 동작은 바뀌지 않는다. 나중에 "카드가 안 떴다"를 확인할 근거가 된다.

## 2. 대안과 고르지 않은 이유

| 대안 | 이유 |
| --- | --- |
| Hermes의 `always`를 보낸다 | HEJO에서 취소할 수 없고 HEJO 밖에도 적용된다 |
| `choices`에 새 값을 더한다 | 옛 맥 앱의 `ApprovalChoice`가 엄격한 목록이라 대기 목록 전체를 읽지 못한다 |
| 서버의 `trust`를 바꾼다 | Hermes 설정을 바꾸고 모든 도구가 한꺼번에 열린다 |
| `pattern_key` 문자열을 그대로 저장한다 | 화면에 보일 서버·도구 이름을 다시 풀어야 하고 터미널 요청이 섞일 수 있다 |
| 헤드가 대신 승인한다 | D3과 다르다 |

## 3. 기존 경로 판정

| 경로 | 판정 |
| --- | --- |
| `topic_grants`와 '이 주제에서 항상' | 유지. 터미널 명령에도 쓰는 다른 범위다 |
| `PendingBoard`의 직원 주제 기준 집계 | 교체. 새 기준 하나만 남긴다 |
| `PetSignals.attentionCount`의 별도 집계 | 새 기준(`answerTopicID`)으로 교체 |
| 말로 하는 삭제 확인 | 요청에 없는 삭제로 좁힌다 |

## 4. 되돌리기

- 표는 더하기만 하고 스키마 번호는 4다. 0.8.13으로 되돌리면 표가 무시되고 다시 묻는다. 열린 권한이 남지 않는다.
- 되돌릴 조건: 허용하지 않은 도구가 자동 허용됨, 결제 요청에 허락 버튼이 생김, 대기 목록이 읽히지 않음. 하나라도 보이면 해당 버전을 되돌린다.
- 질문 대기 시간은 사용자가 바꾼 Hermes 설정이라 앱을 되돌려도 남는다. 설정에서 다시 바꾼다.

## 5. 갈래

선행: 통합 담당이 worktree를 만들고 ① `contract:` 커밋(계약과 예시만) ② `approval_text.py`와 그 시험을 커밋한 뒤 갈래를 시작한다.

| ID | 맡는 일 | 선행 |
| --- | --- | --- |
| P1 | 직원 허용, 원래 대화, 질문 대기 시간, 거절 로그 | 없음 |
| P2 | 헤드가 상태를 아는 부분과 도구 안내 | 없음 |
| P3 | 결제 오인, 공통 작업 안내 | 없음 |
| C1 | HejoCore 모델·대기 목록·API | 없음 |
| M1 | 맥 대기 목록 읽기, 이동, 승인 카드, 허용 설명 문구 | C1 |
| M2 | 맥 설정: 허용 목록·취소, 질문 대기 시간 | C1 |
| M3 | 맥 알림과 펫 | C1 |

### 갈래 사이의 약속

- `approval_text.mcp_request(payload: dict) -> McpRequest | None`, `McpRequest(server: str, tool: str)`.
- HejoCore: `struct AgentGrantOffer {server, tool}`, `ApprovalPending.agentGrant: AgentGrantOffer?`, `Pending.answerTopicID`, `Pending.answerProjectID`, `struct AgentGrant {id, server, tool, createdAt}`, `struct AgentGrantList {items}`, `enum ApprovalScope: String {case agent}`.
- `PluginClient.respond(pendingID:choice:scope: ApprovalScope? = nil)`, `agentGrants(profile:) -> AgentGrantList`, `deleteAgentGrant(profile:id:) -> AgentGrantList`.
- `ApprovalConfig.questionTimeout: Int?`, `ApprovalUpdate.questionTimeout: Int?`. 옛 서버에는 값이 없고, 그러면 설정 화면은 그 줄을 숨긴다.
- `NotificationControlling.withdraw(id:)`는 빈 기본 구현을 둔다. 다른 시험 대역이 그대로 빌드된다.
- M3는 기존 `TerminalModel.openTopic(id:)`만 부른다. 카드 보이기는 M1의 `focusPending`이 한다.

### 공통 지시

- 담당 파일은 Write/Edit로만 수정한다. 셸로 파일을 고치지 않는다.
- 같은 worktree에서 여러 갈래가 동시에 고치므로 맥 시험은 자기 임시 복사본에서 돌리고, 자기 갈래의 시험만 확인한다. 커밋하지 않는다.
- Hermes 코드는 읽기만 한다. 복사본에서도 실행하지 않는다. 실제 `~/.hermes`의 설정·기록·세션은 읽지 않는다.
- 담당 밖 파일을 고쳐야 하면 고치지 말고 보고한다.

## 6. 수락 시험

기대값의 출처는 spec 4절과 계약이다. 갈래 담당이 구현 전에 실패하는 시험을 먼저 쓴다.

| 기준 | 시험 |
| --- | --- |
| REQ-01 AC-01~03, 05~06 | `plugin/tests/test_agent_grants.py`, `test_approval_text.py` |
| REQ-01 AC-04 | `test_agent_grants.py`: 취소 뒤 **버튼을 눌렀던 같은 주제**와 다른 주제에서 모두 다시 묻는다. 버튼을 누른 뒤 `topic_grants`가 비어 있다. 맥 `Settings/AgentGrantSettingsTests.swift` |
| REQ-01 AC-07 | `test_ac6_pending.py`(기존), HejoCore `AgentGrantTests.swift`(필드 없는 옛 응답, 필드 있는 새 응답) |
| REQ-02 AC-01~02 | HejoCore `AgentGrantTests.swift`·`ModelAndReducerTests.swift`, 맥 `Terminal/PendingDeliveryTests.swift`(`perform(.jumpToNextAttention)`으로 헤드 주제에 들어가 관제실 프로젝트와 그 주제가 선택되고 카드 위치로 이동함, 이미 그 주제일 때도 카드가 보임, 펫·알림의 `openTopic` 경로도 같음), `AttentionNavigatorTests.swift`, `LightHeaderTests.swift`, `ControlInventoryTests.swift`, `CardHoldingFlowTests.swift` |
| REQ-02 AC-02~04 | `test_head_delegation_views.py`, `test_follow_up.py`(1절 표의 네 경우, 보관·삭제된 원래 주제, 거절 로그에 내용이 없음) |
| REQ-02 AC-05, 07 | 맥 `Settings/ApprovalNotificationTests.swift`, `Pet/PetBubbleNoticeTests.swift`, `PetSignalsTests.swift` |
| REQ-02 AC-06 | 맥 `Terminal/PendingDeliveryTests.swift` |
| REQ-03 | `test_vault_payment.py`(기존 사례 유지, 새 사례 추가) |
| REQ-04 | `plugin/tests/head/test_waiting.py`, `test_relay.py`, `test_tool.py` |
| REQ-05 | `test_hermes_admin.py`, `test_stage7_settings.py`, 맥 `AgentGrantSettingsTests.swift` |
| REQ-06 | `test_document_guide.py`, `head/test_tool.py` |

`test_approval_text.py`가 다룰 위조와 경계 사례:

- 터미널 명령의 본문이나 설명에 연결 도구 문구를 넣은 요청 → 아님
- `description`과 `command`의 서버 또는 도구 이름이 다름 → 아님
- 이름에 따옴표나 줄바꿈이 있음 → 아님
- 지출 한도를 넘은 신뢰 안 함 서버(`once`만 있는 문구) → 알아보지만 `session`이 없어 `offer`는 주지 않음
- 신뢰하는 서버의 지출 한도 문구(`declares a spend limit`) → 아님
- 서버가 보낸 입력 요청(`mcp-elicitation`, `session` 없음)이 본문에 신뢰 문구를 흉내 냄 → `offer`를 주지 않음

기대값의 근거는 Hermes `tools/mcp/policy.py:197-212`, `tools/mcp/elicitation.py:713-718`, `approval/prompt.py:334-340`의 원문이다. Hermes 안의 패턴 키는 모두 `mcp_elicitation`으로 같고 와이어에는 오지 않아 HEJO가 `description`을 대신 쓴다(`gateway_frames.py:126-133`). 그래서 직원 허용은 패턴 키가 아니라 서버와 도구 이름으로 판정한다.

통합 뒤 이 대화가 확인한다: `bash scripts/test-plugin.sh`, `swift test --package-path apps/macos/HejoCore`, `bash scripts/test-app.sh`, `python3 -I scripts/check-examples.py`, `bash scripts/check-private.sh`, `--self-test`, `--history`. 기준 커밋에서도 실패하는 시험은 구분해 적는다.

권한 경계는 통합 뒤 별도 점검자가 코드만 받아 다시 본다. 같은 진행 방식 안의 점검이므로 독립 검증으로 부르지 않는다.

## 7. 증거 수준과 판정

증거 수준 번호는 공통 규칙 5절을 따른다.

| 수준 | 대상 | 누가, 언제 |
| --- | --- | --- |
| 1 빌드 | 플러그인, HejoCore, HejoApp | 이 대화, 커밋 전 |
| 2 대역 통합 | 6절의 모든 시험. 임시 `HERMES_HOME`과 가짜 Hermes | 이 대화, 커밋 전 |
| 4 실물 | ① 실제 노션 요청에 '이 직원은 항상'을 눌러 다른 주제에서 묻지 않음 ② 설정에서 취소한 뒤 같은 주제에서 다시 물음 ③ 헤드가 맡긴 일의 알림을 눌러 헤드 대화의 카드가 보임 | 사용자, 이 변경이 담긴 버전을 설치한 직후. 이 대화가 확인 순서를 적어 준다 |

- 커밋까지 마친 시점의 판정은 **부분 완료 · 자체 점검 · 독립 검증 없음**이다. 푸시 승인을 요청할 때 이 판정과 남은 조건을 그대로 보인다.
- 푸시할지는 사용자가 정한다. 푸시는 배포가 아니다.
- 남은 조건은 둘이다. 구현에 참여하지 않은 다른 모델의 최종 검증, 그리고 위 실물 확인. 둘 다 연결되기 전에는 완료로 판정하지 않는다.
- 다른 모델의 최종 검증은 이 진행 방식에 들어 있지 않다. 푸시 승인을 요청하는 보고에서 별도 검증 작업으로 먼저 받을 수 있음을 함께 알린다.
