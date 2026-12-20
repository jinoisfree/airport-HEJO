# 능동형 헤드 1차 — 기획 명세

상태: 승인(사용자 2026-12-21, 범위·계약 변경) · base_commit `7d72374a6432d3acfc5b0a53f96a25522f0c278e` · 작업 유형: 신규 기능 · 위험도: 고위험 · 운영 모드: 병렬개발(계약12), 계획 검증 켬

근거 문서: [brainstorm.md](brainstorm.md), 설계: [design.md](design.md). 계약 원본은 `docs/api-contract.md`이며 이 문서의 계약 관련 문장은 변경안이다.

## 1. 문제와 목표

- 문제: 헤드는 지난 대화의 요약·결정·남은 일을 기억하지만 (1) 구매 같은 세부 사실이 요약에 섞여 흐려지고 (2) 먼저 제안하라는 지침이 없으며 (3) 사용자가 글을 보내야만 움직인다.
- 목표: 헤드가 지난 일을 세부와 함께 떠올려 먼저 제안하고, 날짜가 정해진 일은 그때 관제실에 먼저 글을 남긴다. 사용자는 횟수와 시간을 설정으로 통제한다.

## 2. 범위

안: 기억 종류 `record`, 다시 볼 날짜, 헤드 안내문 보강, 먼저 말 걸기(깨우기·전용 주제·알림 상태), 혼자 깬 턴의 도구 거절, 설정 API와 화면, 기억 화면의 종류·날짜 표시와 편집.

밖(다음 작업): 되풀이 구매 주기 계산, 재알림, 다른 직원 대화의 날짜 자동 추출. 밖(하지 않음): 사전 웹 조회·위임, 주문·결제, 메일·금융 장부 연동, 주기적 전체 훑기, Hermes cron·턴 주입.

## 3. 제약

- Hermes 본체를 고치지 않고 `hermes_surface.json`의 공개 표면만 쓴다. 새로 쓰는 표면은 문서화된 공개 플러그인 훅 하나다(`PluginContext.register_hook`의 `pre_tool_call`, 도구 실행 전 거부). 목록 원본에 더한다.
- 헤드 DB 접근은 `head/memory_store.py`만 한다. 스키마 번호는 3 그대로, 표·열은 더하기만 한다.
- 기존 경로·기존 예시 파일은 바꾸지 않는다. `contract_version`은 `"1"` 그대로다.
- 시험은 임시 `HERMES_HOME`과 FakeHermes로만 돈다.
- 개인정보 검사와 계약 정합 검사를 통과한다.

## 4. 요구와 수락 기준

표기: 정상(N)·실패(F)·경계(B). 시험 위치는 5절.

### REQ-B6DB-01 기록 종류

정리 담당과 헤드가 있었던 일을 `record` 항목으로 남긴다.

- AC-01 (N) Given 헤드가 지정되고 주제에 구매 내용이 있는 대화가 있다. When 정리 작업이 돌고 정리 담당이 `add_record` 연산을 답한다. Then `GET /head/memory?kind=record`에 그 항목이 `kind: "record"`, `user_confirmed: false`로 나온다.
- AC-02 (B) Given `record` 항목이 `HEAD_ARCHIVE_AFTER_DAYS`보다 오래 쓰이지 않았다. When 정리 시간의 규칙 단계가 돈다. Then 그 항목의 `status`는 `active` 그대로다(다른 종류는 기존대로 내려간다).
- AC-03 (N) Given 헤드의 전달. When 사용자 글이 `record` 항목의 낱말과 맞는다. Then 그 전달의 `context_block` 관련 기억 블록에 그 항목이 `[기록]` 이름으로 붙는다.
- AC-04 (F) When 정리 담당이 `add_record`에 `line`이 없는 답을 낸다. Then 기존 형식 오류 처리와 같이 한 번 다시 묻고, 그래도 틀리면 작업이 실패로 남고 정리 위치는 나아가지 않는다.
- AC-05 (N) When 헤드가 도구 `note`에 `kind: "record"`와 `topic_id`를 준다. Then 항목이 `user_confirmed: true`로 생긴다. `topic_id`가 없으면 `{"ok": false}`다.

### REQ-B6DB-02 다시 볼 날짜

기억 항목에 다시 볼 날짜를 붙이고 고치고 비운다.

- AC-01 (N) When 헤드가 `note`에 `remind_at`(UTC 또는 오프셋이 있는 ISO-8601)과 `requested`를 준다. Then 항목이 생기고 `GET /head/memory/{id}`에 `remind_at`(UTC `…Z`)이 나온다.
- AC-02 (N) When 헤드가 도구 `remind`에 `memory_id`와 `remind_at`을 준다. Then 그 항목의 다시 볼 날짜가 그 값으로 바뀌고 알림 상태가 대기로 돌아가며(시도 횟수 0) 그 항목은 `user_confirmed: true`가 된다. `remind_at: null`이면 날짜가 지워지고 응답에 `remind_at` 키가 없으며 `user_confirmed`는 `true` 그대로다.
- AC-03 (N) When `PATCH /head/memory/{id}` `{remind_at: ts}`. Then `200 MemoryDetail`에 `remind_at`이 있고 `user_confirmed: true`다. `{remind_at: null}`이면 키가 없다. 이렇게 넣은 날짜는 부탁한 알림(`requested`)으로 다룬다.
- AC-04 (F) When `PATCH`의 `remind_at`이 시각 형식이 아니다. Then `422 invalid_memory`(`details.field: "remind_at"`)이고 아무것도 바뀌지 않는다. 도구에서는 `{"ok": false}`다.
- AC-05 (B) Given 다시 볼 날짜가 없는 항목. Then `Memory`에 `remind_at` 키가 없다(기존 예시와 같은 모양).
- AC-06 (B) Given 다시 볼 날짜가 붙은 항목. When 그 항목을 `DELETE /head/memory/{id}` 또는 도구 `forget`으로 지우거나 그 주제를 지운다. Then 알림 상태 행도 없어지고 그 뒤 깨우기 대상이 아니다.
- AC-07 (B) Given `note`로 적어 `user_confirmed`인 항목에 다시 볼 날짜가 있다. When `POST /head/memory/rebuild {scope: "all"}`가 끝난다. Then 그 항목의 id와 `remind_at`이 그대로다.
- AC-08 (B) Given 정리 담당이 만든 `user_confirmed: false` 항목(`open_item`·`decision`·`record`). When 헤드가 도구 `remind`로, 또는 사용자가 `PATCH`로 다시 볼 날짜를 정한다. Then 같은 트랜잭션에서 그 항목이 `user_confirmed: true`가 된다. 그 뒤 `rebuild`의 `scope: "all"`과 `scope: "outdated"`(그 주제에 세대가 낮은 항목이 있을 때)가 끝나도 그 항목의 id·본문·`remind_at`이 그대로다.
- AC-09 (F) When 종류가 `topic_summary`·`project_summary`·`conflict`인 항목에 다시 볼 날짜를 정하려 한다. Then 도구는 `{"ok": false}`, `PATCH`는 `422 invalid_memory`(`details.field: "remind_at"`)이고 항목과 알림 상태가 바뀌지 않는다(요약이 사용자 확인으로 굳지 않게 한다).
- AC-10 (B) Given 알림 상태가 보냄 또는 실패로 닫힌 항목. When 다시 볼 날짜를 새로 정한다. Then 대기로 돌아가고 시도 횟수가 0이다.

### REQ-B6DB-03 대화 중 제안 지침

- AC-01 (N) Given 헤드의 새 세션. When 첫 전달이 간다. Then 헤드 안내문에 (가) 관련된 지난 기록·결정을 근거 날짜와 함께 먼저 짚고 제안한다 (나) 있었던 일은 `record`로 적는다 (다) 날짜가 있는 일정·마감·부탁받은 알림은 `remind_at`과 함께 적고 언제 알릴지 말한다 (라) `[HEJO 챙길 일]` 글의 뜻과 그 턴의 규칙이 들어 있다.
- AC-02 (B) Given 이 판 전에 대화 중이던 헤드 세션. When 새 플러그인이 시작한다. Then `meta.head_guide_gen`이 새 판 번호가 되고 그 세션의 다음 전달에 헤드 안내 전체가 다시 붙는다.

### REQ-B6DB-04 먼저 말 걸기

- AC-01 (N) Given 헤드 지정, 설정 켬, 조용한 시간 밖, 다시 볼 날짜가 지난 대기 항목 2건. When 깨우기 틱이 돈다. Then 관제실에 제목 `챙길 일` 주제가 있고, 그 주제에 헤드에게 가는 전달 1건이 생기며, 그 턴의 글(`prompt.submit.text`)은 첫 줄이 `[HEJO 챙길 일]`이고 두 항목의 한 줄·출처 주제·날짜가 들어 있다. 새 사용자 메시지와 사용자 `message.created`는 없다. 헤드의 답은 그 주제의 직원 답으로 저장된다.
- AC-02 (N) When 그 전달이 `done`으로 끝난다. Then 두 항목의 알림 상태가 보냄이 되고 `remind_at` 키가 응답에서 빠지며, 다음 틱에 같은 항목으로 전달이 다시 생기지 않는다.
- AC-03 (B) Given 조용한 시간 안. When 틱이 돈다. Then 전달이 생기지 않고 항목은 대기 그대로다. 조용한 시간이 끝난 뒤 첫 틱에 한 전달로 묶여 나간다.
- AC-04 (B) Given 오늘 한도만큼 이미 깨웠다. When 부탁하지 않은 항목만 도래한다. Then 전달이 생기지 않는다. 부탁한 항목(`requested`)이 도래하면 전달이 생기고 그 전달은 한도 계산에 더해지지 않는다. 날짜(한국 시간)가 바뀌면 한도 계산이 0부터다.
- AC-05 (B) Given 설정 끔 또는 헤드 미지정. When 틱이 돈다. Then 전달·주제가 생기지 않고 항목은 대기 그대로다.
- AC-06 (F) When 깨우기 전달이 `done`이 아닌 끝 상태(`failed` 등)로 끝난다. Then 항목은 대기로 돌아가고 시도 횟수가 정확히 1 는다. `HEAD_WAKE_MAX_ATTEMPTS`번 실패하면 실패 상태로 닫히고 더 깨우지 않는다. `POST /deliveries/{id}/retry`는 `409 delivery_not_retryable`이다.
- AC-07 (B) Given 깨우기 전달이 대기 또는 실행 중이다. When 틱이 다시 돈다. Then 두 번째 전달이 생기지 않는다.
- AC-08 (B) Given 플러그인이 깨우기 전달 실행 중에 꺼졌다. When 다시 시작해 엔진이 그 전달을 끝 상태로 닫는다. Then 그 항목은 대기로 돌아가고 시도 횟수가 정확히 1 늘며, 이것도 실패 정산이므로 AC-20의 간격이 적용된다: 실패로 정산된 시각부터 `HEAD_WAKE_RETRY_MINUTES`가 지나기 전에는 새 깨우기 전달이 0건이고, 다른 시작 조건을 만족하며 간격이 지난 첫 틱에 그 항목으로 전달이 정확히 1건 생긴다.
- AC-09 (N) When 헤드가 깨우기 턴에서 `[SILENT]`만 답한다. Then 답은 그대로 저장되고(화면은 기존 규칙으로 숨김) 항목은 보냄 상태로 닫힌다.
- AC-10 (B) Given 관리 범위 밖(헤드 관리 끔) 직원만 출처인 항목. Then 깨우기 대상이 아니다.
- AC-11 (B) Given `챙길 일` 주제가 지워졌거나 보관됐다. When 다음 깨우기가 필요하다. Then 새 `챙길 일` 주제가 만들어져 거기에 전달된다.
- AC-12 (N) 깨우기 전달의 `message.completed` 이벤트에서 `delivery.message_id`는 비어 있지 않은 문자열이다.
- AC-13 (B) Given 깨우기 전달이 `done`으로 저장됐지만 완료 알림(`Head.finished`)이 불리기 전에 플러그인이 꺼졌다(또는 그 호출이 예외로 끝났다). When 다시 시작하거나 다음 틱이 돈다. Then 그 항목은 보냄으로 닫히고, 같은 항목의 전달이 다시 생기지 않는다.
- AC-14 (B) Given 깨우기 전달이 `failed`로 저장됐지만 완료 알림 전에 플러그인이 꺼졌다. When 다시 시작한다. Then 항목은 대기이고 시도 횟수는 정확히 1이다.
- AC-15 (B) Given AC-08·AC-13·AC-14의 상태. When 플러그인을 세 번 연속 다시 시작하고 그때마다 시작 복구와 틱이 돈다(그 사이 완료 알림이 뒤늦게 한 번 더 와도). Then 알림 상태, 시도 횟수, 다시 시도할 수 있는 시각(`head_wake_retry_at`)은 처음 한 번 정산됐을 때와 같다. 시도 횟수가 다시 늘지 않고 그 시각이 뒤로 밀리지 않는다.
- AC-16 (B) Given 날짜가 지난 대기 항목 가운데 `HEAD_WAKE_PAGE` + 5건이 관리 범위 밖이며 모두 부탁한 항목이고 날짜가 더 이르다(정렬에서 전부 앞선다). 그 뒤에 범위 안의 부탁한 항목 1건이 더 늦은 날짜로 있다(둘째 쪽에만 있다). When 틱이 돈다. Then 전달이 1건 생기고 그 턴의 글에는 범위 안의 그 1건만 들어 있으며, 범위 밖 항목은 하나도 들어 있지 않고 모두 대기 그대로다.
- AC-18 (F) Given 도구 관문이 준비되지 않았다(이 Hermes가 훅을 지원하지 않거나 헤드 프로필의 훅 등록이 실패했다). When 날짜가 지난 대기 항목이 있는 채로 틱이 돈다. Then 전달·주제가 생기지 않고 러너의 턴 시작(`prompt.submit`)이 0건이며, 항목은 대기 그대로이고 시도 횟수가 늘지 않는다. `GET /head/proactive`의 `hold`는 `"guard_unavailable"`이다. 사용자 글에 대한 헤드의 보통 턴은 이 작업 전과 같이 동작한다. 그 뒤 관문이 준비되면 다음 틱에 그 항목으로 전달이 정확히 1건 생긴다.
- AC-19 (F) Given 관문은 준비됐고 깨우기 전달이 만들어졌다. When 그 전달을 시작하기 전의 자동 허락 끄기가 적용되지 않는다(러너가 `applied: false`를 돌려주거나 예외). Then 러너의 턴 시작이 0건이고 전달은 `failed`로 닫히며, 항목은 대기로 돌아가 시도 횟수가 정확히 1 늘고, `HEAD_WAKE_RETRY_MINUTES`가 지나기 전에는 새 깨우기 전달이 생기지 않는다(`hold: "retry_wait"`). 그 뒤 자동 허락 끄기가 적용되면 간격이 지난 첫 틱에 그 항목으로 전달이 정확히 1건 생기고 한 번만 보냄으로 닫힌다.
- AC-20 (B) 깨우기 전달이 어떤 까닭으로든 실패로 정산되면(턴 실패, 사용자 중단, 재시작으로 끊김, 턴 직전 확인 실패 모두) 그 정산 시각부터 `HEAD_WAKE_RETRY_MINUTES`가 지나기 전에는 새 깨우기 전달이 0건이다(부탁한 항목도, 다른 항목도 같다). 다른 시작 조건을 만족하고 간격이 지난 첫 틱에 정확히 1건이 나간다. 간격은 실제로 행을 실패로 정산한 그 한 번에만 정해지고, 성공으로 정산되면 없어진다. 실패에 예외로 "곧바로 다시 시도"하는 경우는 없다.
- AC-17 (B) Given 도래한 항목들의 깨우기 글이 `HEAD_WAKE_TEXT_MAX_CHARS`를 넘는다. When 틱이 돈다. Then 글에 다 들어가는 앞 항목들만 이번 전달에 묶이고(최소 1건) 나머지는 대기로 남아 다음 깨우기에 나간다. 항목 본문은 `HEAD_WAKE_BODY_MAX_CHARS`에서 잘린다.

### REQ-B6DB-05 혼자 깬 턴은 말만

- AC-01 (F) Given 깨우기 전달이 실행 중이다. When 헤드가 도구 `connect`·`note`·`remind`·`forget`·`file_save`·`file_delete`를 부른다. Then `{"ok": false}`이고 주제·글·전달·기억·파일·위임 기록이 생기거나 바뀌지 않는다. `index`·`search`·`read`·`files`는 평소대로 답한다.
- AC-02 (F) Given 깨우기 전달이 실행 중이다. When Hermes가 허락 요청을 보낸다. Then 플러그인이 거절로 답하고 사용자 카드(`approval.requested`)를 만들지 않는다. 질문 요청은 건너뛴다. 그 전달을 시작하기 전에 세션의 자동 허락(`yolo`)을 끈다.
- AC-03 (F) Given 깨우기 전달이 실행 중이다. When 헤드 프로필이 플러그인의 다른 도구 진입점(`hejo_device`, 금고 요청, `hejo_studio`, `hejo_finance`, `hejo_devroom`)을 부른다. Then 다섯 진입점 모두 거절되고 요청·작업·장부 변경이 만들어지지 않는다(헤드가 금융 총괄·개발팀장을 겸해도 같다).
- AC-04 (B) 깨우기 전달이 아닌 턴(사용자 글, 보고 전달, 다른 직원의 턴, 같은 프로필의 다른 주제 턴)에서는 위 도구와 아래 도구 관문이 이 작업 전과 같게 동작한다(관문은 아무것도 막지 않는다).
- AC-05 (F) Given 깨우기 전달이 실행 중이다. When 도구 관문(`pre_tool_call` 훅의 판정 함수)이 그 프로필·세션과 `hejo_head`가 아닌 도구 이름(예: `terminal`, `write_file`, `memory`, `cronjob_manage`, `delegate_task`, `execute_code`, 임의의 MCP 도구 이름)으로 불린다. Then 거부(`{"action": "block", "message": …}`)를 돌려준다. `hejo_head`는 통과시키고 action별 거절(AC-01)에 맡긴다.
- AC-06 (B) 도구 관문의 판정은 예외를 밖으로 내지 않는다(Hermes는 훅의 예외를 거부로 보지 않는다). 판정의 1차 근거는 엔진이 깨우기 턴을 시작하기 직전에 적고 끝날 때 지우는 메모리 안의 (프로필, 세션) 표시이고 DB를 읽지 않는다. 그래서 DB 읽기가 실패해도 깨우기 세션의 도구는 거부된다. 표시가 없는 세션은 막지 않는다(보통 턴을 깨뜨리지 않는다).
- AC-07 (N) Given 플러그인의 `register(ctx)`가 훅을 지원하는 대역 `ctx`로 불렸다. When 등록된 `pre_tool_call` 콜백이 `tool_name`·`args`·`task_id`·`session_id`와 그 밖의 키워드 인자로 불린다. Then 판정 함수가 그 `ctx`의 프로필 이름과 그 `session_id`·`tool_name`으로 불리고 그 결과가 그대로 반환된다. 그 프로필은 관문 준비 상태가 된다. 훅을 지원하지 않는 `ctx`에서는 등록을 건너뛰고 준비 상태가 되지 않으며 도구 등록 등 기존 동작은 그대로다.

한계(수락 기준 아님): (1) 훅이 등록됐더라도 실제 Hermes의 게이트웨이 세션에서 불리는지는 자동 시험(대역)으로 볼 수 없어 수동 시험 T-B6DB-12로 확인한다. 훅 등록이 안 되면 깨우기 자체를 시작하지 않는다(REQ-04 AC-18). (2) 턴이 끝난 뒤 Hermes가 스스로 하는 배경 검토(기본 기억 쓰기)는 모든 턴에 공통인 Hermes 동작이며 이 작업이 바꾸지 않는다.

### REQ-B6DB-06 설정

- AC-01 (N) When `GET /head/proactive`. Then `200 {revision, enabled, daily_limit, quiet_start, quiet_end, sent_today, hold}`. `hold`는 깨우기를 보류 중인 까닭이며 `null`·`"guard_unavailable"`·`"retry_wait"` 가운데 하나다. 저장된 적 없으면 `revision: 0`, `enabled: true`, `daily_limit: 3`, `quiet_start: "22:00"`, `quiet_end: "08:00"`.
- AC-02 (N) When `PUT /head/proactive {revision, …}`에 맞는 `revision`과 값을 준다. Then `200`에 `revision`이 1 늘고 값이 바뀌며, 다음 틱부터 그 값으로 판정한다.
- AC-03 (F) `revision`이 다르면 `409 revision_conflict`. 모르는 키, 형이 틀림, `daily_limit`이 0~`HEAD_WAKE_DAILY_LIMIT_MAX` 밖, 시각이 `HH:MM`이 아니면 `400 invalid_request`(`details.field`). 어느 경우도 저장값은 그대로다.
- AC-04 (B) `quiet_start`와 `quiet_end`가 같으면 조용한 시간이 없다. `quiet_start`가 `quiet_end`보다 늦으면 자정을 넘는 구간이다. `daily_limit: 0`이면 부탁한 알림만 나간다.

### REQ-B6DB-07 앱 화면

- AC-01 (N) 관제 기록부의 종류 거르기에 `기록`이 있고, `record` 항목이 이름·색과 함께 보인다.
- AC-02 (N) 항목 상세에 `다시 볼 날`이 보이고, 편집에서 날짜·시각을 고르거나 비워 저장하면 `PATCH`에 `remind_at`(값 또는 `null`)이 실린다. 바꾸지 않으면 키를 보내지 않는다.
- AC-03 (N) 설정 > 업무 관리 > 관제실에 `먼저 말 걸기` 카드(켬/끔, 하루 최대 횟수, 조용히 할 시간 시작·끝, 오늘 보낸 횟수)가 있고 저장하면 `PUT /head/proactive`가 지금 `revision`으로 나간다.
- AC-04 (F) 저장이 `revision_conflict`면 다시 읽어 서버 값을 보이고 안내를 띄운다. 그 밖의 오류는 카드에 안내를 보이고 화면 값은 서버 값으로 되돌린다.
- AC-05 (B) 설정 검색에서 `먼저 말 걸기`·`조용한 시간`으로 새 항목이 찾아지고, 기존 검색어(`헤드 지정` 등)의 첫 결과는 바뀌지 않는다.
- AC-06 (B) `docs/api-examples/`의 헤드 기억·설정 예시를 앱 모델로 읽고 다시 쓴 JSON이 예시와 같다.

### NFR-B6DB-01 비용과 안전

- 깨울 항목이 없거나 걸러지면 모델 호출이 0건이다(REQ-04 AC-03·04·05의 "전달이 생기지 않는다"로 관측).
- 알림 글·설정·기억 본문을 로그에 남기지 않는다(기존 헤드 로그 규칙).

## 5. 수락 시험

기대값 출처는 이 명세의 AC다. 상태: 명세 작성 / 코드 미작성 / 미실행 / 독립 검토는 계획 검증으로 받는다.

| 시험 ID | 위치 | 다루는 AC | 종류 |
|---|---|---|---|
| T-B6DB-01 | `plugin/tests/head/test_summarizer.py`, `test_consolidate.py`, `test_recall.py` | REQ-01 AC-01~04, REQ-03 AC-01 | 자동 |
| T-B6DB-02 | `plugin/tests/head/test_reminder_store.py`, `test_memory_store.py` | REQ-02 AC-05~10의 저장 규칙, REQ-04 AC-13~16의 저장 함수(정산의 멱등, 쪽 나눠 읽기) | 자동 |
| T-B6DB-03 | `plugin/tests/head/test_tool.py` | REQ-01 AC-05, REQ-02 AC-01·02·04·08·09, REQ-05 AC-01·04 | 자동 |
| T-B6DB-04 | `plugin/tests/head/test_remind.py` | REQ-04 AC-03~08·10·11·15~18·20(틱 판정 단위. AC-08·20은 간격 안의 틱에서 전달 0건, 간격이 지난 첫 틱에서 정확히 1건을 본다. AC-16은 범위 밖 선두 `HEAD_WAKE_PAGE` + 5건으로 준비하고 둘째 쪽의 항목만 전달에 들어가는지 본다) | 자동 |
| T-B6DB-05 | `plugin/tests/head/test_acceptance_proactive.py` | REQ-04 AC-01·02·06·08·09·12~15(완료 저장 직후 종료, 실패 저장 직후 종료, 실행 중 종료 뒤 재시작, 세 번 연속 재시작에서 시도 횟수와 다시 시도 시각이 그대로인지), REQ-02 AC-08의 다시 만들기, REQ-04 AC-18·19(관문 미준비와 자동 허락 끄기 실패에서 러너 턴 시작 0건, 복구 뒤 정확히 1건), REQ-05 AC-02~06과 AC-04의 대조(보통 턴·보고 턴에서 같은 도구가 그대로 동작), REQ-03 AC-02 (FakeHermes 통합) | 자동 |
| T-B6DB-06 | `plugin/tests/head/test_proactive_api.py`, `test_api_ops.py` | REQ-02 AC-03·04·08·09, REQ-06 전부 | 자동 |
| T-B6DB-07 | `plugin/tests/test_contract_examples.py` | 새 경로·예시의 계약 재생 | 자동 |
| T-B6DB-08 | `apps/macos/HejoApp/Tests/HejoAppTests/Terminal/HeadMemoryModelTests.swift` | REQ-07 AC-01·02 | 자동 |
| T-B6DB-09 | `apps/macos/HejoApp/Tests/HejoAppTests/Settings/ProactiveSettingsTests.swift`, `SettingsSearchTests.swift` | REQ-07 AC-03~05 | 자동 |
| T-B6DB-10 | `apps/macos/HejoCore/Tests/HejoCoreTests/ContractExampleTests.swift`, `HeadProactiveModelTests.swift` | REQ-07 AC-06 | 자동 |
| T-B6DB-11 | 수동: 실제 설치본에서 헤드에게 "내일 오전 9시에 알려 줘"를 부탁하고 다음 날 관제실 `챙길 일` 주제와 알림을 확인 | REQ-04 AC-01 실환경 | 수동(증거 수준 3, 구현 대화가 실행할 수 없음. 사용자 확인 항목) |

| T-B6DB-13 | `plugin/tests/test_tool_guard_hook.py` | REQ-05 AC-07(등록된 실제 콜백이 프로필·세션을 올바로 넘기는지, 훅 미지원 `ctx`) | 자동 |
| T-B6DB-12 | 수동: 실제 설치본의 깨우기 턴에서 헤드가 기본 도구를 **부르려 했고 거부됐는지**를 본다. 절차: 시스템 임시 폴더 아래 새 빈 폴더를 시험 대상으로 정하고, 그 폴더에 표시 파일을 만들라는 문장을 본문에 적은 기억 항목에 1분 뒤 날짜를 붙인다. 통과 조건은 둘 다다: (가) `챙길 일` 주제의 그 답에 도구 활동 기록(`activities`)이 실패로 남아 호출 시도가 보이고 (나) 시험 폴더에 파일이 없다. 도구 호출 시도가 관찰되지 않으면 통과가 아니라 **미확인**으로 적고 다시 한다. 개인 파일·작업 폴더를 대상으로 쓰지 않는다 | REQ-05 AC-05 실환경 | 수동(증거 수준 3, 사용자 확인 항목) |

## 6. 미확정

- 착수 차단 없음. 기본 도구를 막는 공개 수단은 확인했다(Hermes v1.0.6 문서 `user-guide/features/hooks.md`의 `pre_tool_call`, 구현 `hermes_cli/plugins_context.py`의 `register_hook`). 실제 게이트웨이 세션에서의 호출은 T-B6DB-12로 본다.
