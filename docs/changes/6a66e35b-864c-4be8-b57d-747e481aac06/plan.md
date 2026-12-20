# 69차 계획 · 결제·입력 제품 연결 (보완 4)

기준 커밋은 hejo/vault-576c의 688426dc277bc46849214a5a8c2d065cc324b03b이며 hejo/v1 d5dbd0b를 포함한다. 진행 방식은 병렬개발이다. 이전 작업 문서는 [576c55ba](../576c55ba-2bae-42d8-baf5-1495149d770d/)이고 그 design.md·acceptance.md·status-58.md를 승계한다. 이 문서는 그 위에 이번 차수의 변경만 적는다. 검토 처분은 [plan-review.md](plan-review.md)에 있다.

판정 단계는 다섯 가지다. 각 기능의 판정은 이 단계를 따로 기록한다.

- **제품 구현**: 제품 진입점에 코드가 연결됐다.
- **격리 시험**(증거 2): 임시 HERMES_HOME과 대역으로 통과했다.
- **설치본 격리 실행**(증거 3): 설치된 Ego Lite·CLI를 분리 환경에서 실제로 실행했다.
- **실기기 관측**(증거 4): 사용자 조작이 필요하다.
- **운영 적용**: 별도 승인이 필요하다.

## 1. 승계 원칙 (이전 design.md 1·2·5절)

- **결정 원본**: 결정 원본은 하나다. 결정은 대기에서 거절·만료·승인 중 하나로만 바뀐다. 실행 상태(not_started·running·succeeded·failed·unknown)는 결정과 따로 둔다.
- **선점**: 실행과 재개는 원 호출 키의 저장소 유일 제약으로 각각 한 번만 선점한다. 외부 호출 전에 기록한다. 응답이 유실되거나 재시작되면 조회만 하고 다시 제출하지 않는다.
- **결제 허락**: 일반 허락, topic_grants, off·smart·yolo는 결제를 대신하지 않는다. service.respond_pending의 서명 없는 허락 거부(400)를 유지한다.
- **재개와 보고**: 원 업무 재개는 approved·succeeded일 때만 한 번 한다. 위임 보고는 최종 업무 결과에 한해 HeadDesk.report만 만든다.

## 2. 결제 제품 경로 (R2)

### 2.1 단계별 책임

|단계|제품 진입점(파일)|책임|
|---|---|---|
|① 직원 준비|직원 모델이 자기 Ego 작업 공간에서 결제 직전까지 진행|모델은 금액·수취인을 보내지 않는다. 보내도 원본으로 쓰지 않는다.|
|② 요청 접수|vault_request_tool.make_handler → vault_relay(2.6절)가 시작·완료를 대조해 만든 PaymentCall → VaultRequests.staff_turn(..)의 accept(PaymentCall) → **VaultRequests.create_payment** (vault_requests.py, 주 담당)|원 연결의 직원·주제·세션·세대·전달·호출 대조는 기존 unlock과 같은 코드를 쓴다. **접수 키**(server·profile·topic·delivery·session·generation·call·payment.use·operation)를 접수 시 한 번만 vault_claim한다(기존 vault_requests.py 230행 방식). 같은 원 호출은 한 건만 접수되며 승인 단계에서 이 키를 다시 선점하지 않는다.|
|③ 거래 원본|create_payment가 PaymentExecutor.prepare(turn, provider)를 호출 (vault_order.py, PAY)|직원 프로필에 결속된 OrderProvider(EgoOrderProvider, vault_ego.py, EGO)가 snapshot()과 target()을 만든다. pendingRef는 order_ref(order, nonce)다. 거래 필드 8개와 targetDigest는 이 값만 쓴다. 표시할 수 없는 값이면 요청을 만들지 않는다. 요청을 만들 때 같은 트랜잭션에서 pending 표에 결정 원본 한 행을 넣는다(2.7절).|
|④ 헤드 카드|approval.pending.v2 items (기존 계약). 앱 VaultApprovalState(APP)|payment.use execute·fill만 승인 버튼을 연다. Secure Enclave로 서명하고 decide.v2를 보낸다.|
|⑤ 결정|VaultRequests._handle decide.v2 → consume_and_execute (주 담당), 직원 화면 거절은 service.respond_pending (주 담당)|서명·기기 등록·만료·원 요청을 다시 확인한 뒤 2.7절의 pending 행 조건부 갱신으로만 결정한다. 메모리 _pending 제거는 결정의 결과이며 결정 원본이 아니다. deny는 외부 동작 없이 denied/not_started로 끝난다.|
|⑥ 실행|PaymentExecutor.execute(req, signature) (PAY)|아래 2.2 순서를 따른다.|
|⑦ 결과·재개|vault_record → vault_wait 소켓으로 {ok,decision,state} 한 번 (기존 vault_wait.py)|직원은 같은 턴의 hejo_vault_wait로 결과를 받는다. succeeded일 때만 ok=true다. 대기를 생략한 경우 별도 턴을 만들지 않는다(기존 계약 993행).|

### 2.2 실행 순서 (PaymentExecutor.execute)

1. 2.7절 결정 트랜잭션 안에서 다음 세 가지를 함께 커밋한다. 하나라도 실패하면 전체를 취소하고 제출하지 않는다.
   - pending 행 승인 확정. 같은 요청의 중복 결정·재전송은 여기서 0행이 된다.
   - execute일 때만 거래 키 order_key의 최초 vault_claim(2.8절)
   - vault_audit running 기록
2. 커밋 뒤에만 외부 조회와 제출을 시작한다.
3. provider.snapshot()과 provider.target()을 다시 읽는다.
4. 기기 등록 잠금 안에서 matches_execution을 검사한다. 대조 항목은 서명, 원 직원, 세대, 주문 버전, 대상 해시, 기한 60초다.
5. 일치할 때만 provider.submit(key, order, expires)를 한 번 호출한다. 실행 키는 2.8절 규칙으로 거래 키 해시에서 유도한다.
6. 결과를 다음처럼 기록한다.

|제공자 결과|기록 상태|
|---|---|
|confirmed|succeeded|
|changed·expired|failed|
|TimeoutError·기타 예외|unknown|

- **unknown 처리**: unknown은 자동 재시도하지 않는다. 같은 직원의 새 결제 요청은 unknown이 해소될 때까지 접수하지 않는다.
- **재시작 뒤**: store가 running을 unknown으로 바꾼다. 복원과 확정 규칙은 2.8절을 따른다.

### 2.3 시험 실행기와 결제 경로 판정

- **시험 실행기**: plugin/tests/test_vault_order*.py의 TrialExecutor는 회귀 대조용으로 남긴다. 검증 로직은 vault_order.py로 옮기고 TrialExecutor는 이를 호출하게 한다. TrialExecutor 수정은 PAY 담당이다. test_vault_order*.py를 PAY 파일에 추가한다.
- **fill**: Hermes 소유 카드 항목은 공개 비밀 입력 경로가 없다(이전 design 3절). 그래서 fill은 외부 관리자 항목에만 적용하고 아래 3절 입력 규약을 따른다.

### 2.4 계약 게이트 C1

현행 계약은 직원 요청 도구의 인자를 {manager}와 {manager, action:vault.unlock}으로 한정한다(계약 991행). 또 "다른 유형은 검증한 원본 실행기에서만 접수"로 정한다.

직원이 결제 직전에 요청을 시작하는 공개 인자는 계약 변경 C1로 제안한다. C1의 내용은 다음과 같다.

- {manager, action:"payment.use", operation:"fill"|"execute"}를 추가한다.
- 거래 값은 인자로 받지 않는다.
- origin·거래 필드는 실행기 관측값만 쓴다.

승인 절차는 다음과 같다.

1. 주 담당이 갈래 시작과 동시에 질문 도구로 사용자 승인을 받는다.
2. 승인되면 contract: 커밋(계약과 예시만)을 만든다.
3. 승인 전에는 ②의 도구 인자 노출과 그 커밋을 보류한다. 내부 진입점 create_payment와 실행기, 시험은 진행한다.
4. 거절되면 결제 경로의 판정은 "제품 구현(내부)·직원 진입 차단"으로 남긴다.

### 2.6 중계 분류 (R5)

vault_relay.py를 주 담당 공유 파일에 추가한다. 현재 도구 시작 시 기록은 (name, manager, unlock) 세 값이다. 이를 (name, manager, kind)로 바꾼다.

- kind는 lock, vault.unlock, payment.use:fill, payment.use:execute 넷 중 하나다.
- kind는 valid_arguments가 정확한 키 집합으로 판정한다. {manager}, {manager,action}, {manager,action,operation} 중 하나여야 한다.
- 완료 프레임의 인자도 같은 방식으로 다시 분류한다. 시작 기록과 완료가 같을 때만 결과를 받는다.
- 반환값은 다음과 같다.
  - payment.use: PaymentCall(manager, session, generation, call, request, operation)
  - vault.unlock: 기존 UnlockCall
  - lock: manager 문자열
- 요청 번호는 같은 호출의 완료 결과에서만 소비한다(기존 _consume). C1 승인 전에는 valid_arguments가 payment 키 집합을 거부한다.
- 중계를 포함한 시험(test_vault_payment_flow.py)에서 다음 셋을 거부하고 접수 0건을 확인한다.
  - 시작 execute·완료 fill 교체, 시작 fill·완료 execute 교체
  - action만 payment.use이고 operation이 없는 unlock 오분류 시도
  - 다른 호출 ID의 결과 재사용

### 2.7 결정 원본 pending 행 (R6)

계약 999행에 따라 결제 결정의 원본은 기존 pending 표의 한 행이다.

**행 생성**: create_payment가 VaultRequests 메모리 등록과 같은 store 트랜잭션에서 행을 넣는다. 행의 값은 다음과 같다.

|열|값|
|---|---|
|id|요청 ID(64자리 16진수 난수, fill·execute 공통의 내부 결정 행 식별자)|
|kind|approval|
|topic_id|원 주제|
|delivery_id|원 전달|
|profile|직원|
|hermes_request_id|NULL|
|state|pending|
|payload|{"action":"payment.use","operation":…,"item":서명 원문 해시,"order":execute일 때만 2.8절 거래 키 해시}|

- payload에 거래 내용은 넣지 않는다.
- requires_payment_confirmation이 action으로 결제를 식별한다. 그래서 서명 없는 일반 허락은 기존 400 경로로 거부된다.

**결정**: 결정은 `UPDATE pending SET state='resolved', resolution=?, resolved_at=? WHERE id=? AND state='pending'` 한 문으로만 한다.

- 헤드 승인: decide.v2가 서명·기기·만료 검사 뒤 같은 트랜잭션에서 이 갱신, vault_claim, vault_record(approved,running)를 수행한다. 갱신 행 수가 0이면 이미 결정된 것이므로 400 invalid_request이고 제출은 0건이다.
- 헤드 거절: 같은 갱신에 deny를 기록하고, vault_record(denied,not_started)를 남긴다.
- 직원 화면 거절: service.respond_pending이 Hermes 프롬프트가 없는 이 행(hermes_request_id NULL과 payload action)을 인식한다. Hermes 호출 없이 같은 조건부 갱신만 한다. 일반 허락은 기존대로 400이다.
- 만료: 요청 만료 또는 재시작 시 VaultRequests가 같은 조건부 갱신으로 expired를 기록한다. 재시작 때는 payload에 action payment.use가 있고 state가 pending인 행을 시작 시 정리한다.

**경합**: 거절과 서명 승인이 동시에 오면 먼저 커밋한 한 건만 행을 바꾼다. 거절이 먼저면 승인 쪽 갱신은 0행이므로 선점·기록·제출이 모두 0건이다.

**시험**: test_vault_payment_flow.py에서 두 가지를 확인한다.
- 장벽으로 동시에 도착시킨 두 순서. 거절 선착이면 submit 0, 승인 선착이면 거절 409 already_resolved와 submit 1.
- 재시작 후 대기 행 expired 정리.

### 2.7a fill과 execute 분기 (R9)

계약 998행에 따라 두 동작의 서명 필드와 처리 경로를 나눈다.

- **결정 행 식별자**: 두 동작 모두 pending.id는 요청 ID다. pendingRef는 서명 필드일 뿐 행 식별자가 아니다. 그래서 여러 fill의 빈 pendingRef가 충돌하지 않는다.
- **fill**:
  - pendingRef·payee·product·currency·amountMinor는 빈 문자열로 서명한다. origin·instrumentRef·last4·targetDigest는 실행기가 관측한 입력 대상 값이다.
  - prepare는 OrderProvider.snapshot을 부르지 않는다.
  - 승인되면 3절의 보호 입력 경로(vault_fill.py)만 탄다. provider.submit을 부르지 않는다.
- **execute**:
  - 거래 필드 전부가 필수이고 pendingRef=order_ref(order, nonce)다.
  - 승인되면 2.2절 재검증과 provider.submit만 탄다. 비밀을 다루지 않는다.
- **분기 판정**: 실행기는 서명 원문의 operation으로 분기한다. 직원 도구 인자로는 분기하지 않는다. fill 서명은 operation 필드가 다르므로 execute 검증(matches_execution의 operation=execute 조건)을 통과할 수 없다.
- **시험**: test_vault_payment_flow.py에서 확인한다.
  - 같은 직원의 서로 다른 fill 두 건이 각각 독립적으로 승인·거절된다. 행 2개, 결정 각 1회.
  - fill 서명이나 fill 요청 ID로 execute 결정을 시도하면 submit 0이다.
  - fill 승인 뒤 provider.submit 호출은 0이다.

### 2.8 거래 키, 재시작 후 실행 키, 미확정 확정 (R7·R10)

새 표나 열은 만들지 않는다. 다음 네 가지로 해결한다.

- **거래 키 (R10)**: 원 호출과 무관하게 거래 원본에 결속한다.
  - order_key = "HEJO-pay-order-v1" ‖ server_id ‖ profile ‖ origin ‖ order_id. order_id는 제공자가 보증하는 안정 주문 식별자다.
  - 제공자가 안정 order_id를 주지 않으면 execute 요청을 만들지 않는다.
  - prepare 단계에서 store.vault_claimed(order_key)를 조회한다. 읽기 전용 함수를 코드로 추가하며 스키마는 그대로다. 이미 선점된 거래면 카드를 만들지 않는다.
  - **키 규약**: 키는 세 종류이고 각각 정확히 한 곳에서만 선점한다.

    |키|선점 시점|목적|
    |---|---|---|
    |접수 키|요청 접수 때 한 번(2.1 ②)|같은 원 호출의 중복 접수 방지|
    |pending 행 조건부 갱신|결정 때|같은 요청의 중복 결정 방지|
    |order_key|승인 트랜잭션에서 처음이자 유일하게 vault_claim|같은 거래의 재실행 방지|

    - 승인 때 접수 키는 다시 선점하지 않는다. 대신 pending 행이 같은 요청 ID·직원·주제·전달로 존재하는지 대조한다.
    - order_key 선점이 실패하면(이미 다른 요청이 같은 거래를 실행) 트랜잭션 전체를 취소한다. 승인 응답은 400이고 제출은 0이다.
  - vault_consumption은 자동 해제하지 않는다. 그래서 같은 거래는 호출 ID·요청 ID를 새로 받아도, 30일이 지나 감사 행이 사라져도 다시 실행되지 않는다.
  - 결과가 불명인 거래를 다시 시도하려면 제공자가 새 order_id를 발급해야 한다. 즉 사용자가 새 주문을 만든다.
- **실행 키**: key = sha256("HEJO-pay-attempt-v1" ‖ sha256(order_key))의 16진수다.
  - 승인 때 pending 행 payload의 "order"에 sha256(order_key)를 저장한다. 해시만 저장하며 거래 내용은 없다.
  - 재시작 뒤 reconcile은 vault_audit의 unknown 행 id로 pending 행을 찾아 같은 키를 다시 계산한다.
  - pending 행이 없거나 키를 만들 수 없으면 unknown을 유지하고 조회·제출을 모두 하지 않는다.
  - 제공자 submit은 같은 키의 두 번째 제출에 원래 결과를 돌려줘야 한다(멱등). EGO의 가상 제공자가 이를 구현한다.
  - 제공자가 기존 거래 결과를 확인할 수 없으면, 즉 lookup을 지원하지 않거나 연결할 수 없으면 그 거래는 unknown으로 남는다. order_key 선점 때문에 재실행도 0건이다.
- **미확정 확정**: store.py에 vault_settle(id, state)를 추가한다. 스키마는 바꾸지 않는다.
  - 조건부 갱신은 `UPDATE vault_audit SET state=?, at=? WHERE id=? AND action='payment.use' AND decision='approved' AND state='unknown'`이다.
  - state는 succeeded 또는 failed만 받는다.
  - 기존 vault_record의 running·not_started 제약은 바꾸지 않는다.
  - reconcile은 lookup 결과로만 이 함수를 부르고 submit은 부르지 않는다.
- **보존 기한**: 계약대로 감사 기록은 30일 뒤 지운다. 중복 실행 방지는 감사 기록이 아니라 vault_consumption이 맡는다.
  - vault_consumption(원 호출 키와 거래 키)은 자동 해제하지 않는다. 그래서 30일이 지나 unknown 감사 행이 사라져도 같은 원 호출이나 같은 거래는 다시 선점할 수 없고 제출은 0건이다.
  - 같은 직원의 새 결제 접수 차단은 30일 안의 unknown 행 기준이다. 30일 전에 사용자에게 결과 목록으로 계속 표시한다.

**시험**: test_vault_payment_flow.py에서 확인한다.
- 프로세스(Store·VaultRequests·실행기) 재생성 후 같은 키로 lookup이 성공하면 settle되고 submit은 0이다.
- lookup이 unknown이면 unknown을 유지하고 submit은 0이다.
- 30일 경계 직전과 직후에 reconcile·같은 원본 재접수 시도를 해도 submit은 0이다.
- 30일 경계 뒤 같은 order_id에 새 호출 ID·요청 ID를 부여하면 카드 생성 0, 결정 강행 시 submit 0이다.
- (R12) 실제 Store를 사용한 다음 경우:
  - 정상 접수 뒤 첫 승인은 submit 1회다.
  - 같은 원 호출의 접수 중복은 두 번째 접수 0이다.
  - 같은 서명 결정 재전송은 submit 추가 0이다.
  - 같은 주문에 다른 호출로 접수한 두 번째 요청의 승인은 submit 추가 0이다. prepare 시점이 승인보다 앞서 카드가 생성된 경우도 포함한다.
- 제공자 lookup이 없는 경우 unknown 유지, submit 0이다.

### 2.9 통합 시험

plugin/tests/test_vault_payment_flow.py(주 담당)는 실제 VaultRequests·vault_request_tool·vault_wait·store를 거쳐 가상 제공자로 실행한다. 기대값은 다음과 같다.

|상황|기대값|
|---|---|
|정상|submit 1회, succeeded, ok=true 1회|
|두 화면 동시 결정·같은 서명 재전송|submit 1회, 나머지 400|
|세대 변경·주제 교체·기기 폐기|submit 0, 재개 0|
|금액·대상·버전 변경|submit 0, failed|
|제출 중 TimeoutError|unknown, submit 1회. 재시작 후 lookup만 하고 submit 0|
|unknown이 남은 동안 새 요청|접수 0|
|topic_grants·allow_always·off·smart·yolo 조합|결제 submit 0(기존 test_vault_payment.py 유지)|

## 3. 브라우저 대상과 비밀 입력 공통 규약 (R3, EGO·LOGIN)

1. **분리 증거**: EGO가 소유한다. 설치된 Ego Lite 0.6.5.39 앱 바이너리를 임시 사용자 데이터 폴더와 전용 서비스 이름으로 시험 프로세스의 자식으로 띄운다.
   - 증거는 이 임시 프로세스와 임시 폴더 자체에서만 얻는다. 다음 셋을 모두 확인해야 "분리 확인"이다.
     - 자식 프로세스 자신의 명령줄에 임시 폴더가 있다.
     - SDK로 연결한 브라우저가 보고하는 프로필 경로가 임시 폴더다.
     - 가상 페이지가 남긴 저장소 표식이 임시 폴더 안에 생긴다.
   - 운영 프로필 폴더·운영 Ego 서비스·운영 프로세스는 조회하지도 열지도 않는다. 사용자 승인 범위가 HEJO 화면 상태 확인뿐이기 때문이다.
   - 확인되지 않으면 설치본 실행(증거 3)을 하지 않는다. 판정은 "설치본 실행 차단"으로 남긴다.
2. **대상 재검증**: EgoOrderProvider와 EgoFillTarget이 소유한다.
   - 매 동작 직전에 다음을 SDK로 다시 읽고 승인 시 값과 대조한다: 직원 작업 공간·인스턴스·창·탭 ID·문서 ID·탐색 세대·전체 URL·필드(버튼).
   - HTTPS 정확한 출처만 허용한다. 예외는 루프백 가상 페이지이며, 시험 구성에서만 허용 목록으로 둔다.
   - 대상 해시는 PaymentTarget.digest 형식을 쓴다.
3. **비밀 소비 주체**: 비밀은 vault_cli.read_field가 돌려준 바이트를 vault_fill.py(LOGIN)만 받는다.
   - 같은 프로세스 메모리에서 Ego 전용 실행 환경의 표준 입력 파이프로 한 번 전달하고 즉시 덮어쓴다.
   - 명령 인자·환경 변수·로그·DB·클립보드·도구 반환에는 넣지 않는다.
4. **실사용 입력 허용 조건 (R11)**: 비밀이 문서에 존재하는 기간 내내 두 가지를 강제할 수 있는 지원 경로에서만 입력한다.
   - 실행기 외의 모든 DOM·화면·접근성·스크립트 읽기를 차단한다.
   - 승인 없는 제출을 차단한다.
   - 이 강제는 관측이 아니라 브라우저가 제공하는 배타 기능이어야 한다. 시점별 관측, 입력 뒤 비우기, 자동 제출 표식 부재는 증명으로 인정하지 않는다.
   - 브라우저 어댑터가 이 기능을 공개 인터페이스로 보증할 때만 exclusive_fill 능력을 선언한다. vault_fill.py는 이 능력이 없으면 비밀을 읽기 전에 blocked를 반환한다. 이때 read_field 호출과 입력은 모두 0건이다.
   - **현재 판정**: 설치된 Ego Lite 공개 SDK와 Hermes 미리보기에서 이 기능을 확인하지 못했다(이전 66차·README). 직원 모델이 같은 브라우저를 조작한다. 따라서 EgoFillTarget은 exclusive_fill을 선언하지 않는다.
     - 로그인 입력과 카드 입력(fill)의 실사용은 C2 계약 승인 여부와 관계없이 차단된다.
     - 판정은 "제품 구현(기본 거부)·실사용 차단"이다.
   - **대안 (기록만, 이번 구현 아님)**: 둘 다 공개 근거가 생기면 별도 계획으로 진행한다.
     - HEJO가 소유하고 모델이 접근할 수 없는 브라우저 표면(예: 앱 WKWebView)에서 로그인 단계만 수행하고, 로그인된 세션을 직원 브라우저에 넘기는 방식
     - 브라우저가 공식 배타 입력 API를 제공하는 방식
   - 결제 execute는 비밀을 입력하지 않는다. 그래서 이 조건과 무관하게 2.2절 재검증만으로 진행한다.
5. **제출 승인**: 4번 때문에 실사용 입력이 차단되므로 C2 계약 변경은 이번 차수에 제안하지 않는다. 입력과 제출은 계속 분리하고, 자동 제출은 현행 계약대로 금지한다.
6. **격리 시험 (test_vault_fill.py)**: 시험 전용 어댑터 두 개로 실행한다.
   - 배타 기능 없음: blocked, read_field 0, 비밀 표식 관측 0, 제출 0.
   - 관측 사이 접근을 시도하는 대역: 다른 연결이 입력 시점 사이에 DOM을 읽으려 한다. 비밀 표식이 관측되면 실패로 판정한다. 배타 기능이 없는 어댑터에서는 입력 자체가 0건이므로 관측 0이다.
   - 표식 없는 자동 제출 대역: 문서가 입력 이벤트에 숨긴 제출을 건다. 입력 0건이므로 무승인 제출도 0이다.

## 4. 소유 칸과 원복 (R4)

이전 design.md 5절 표를 승계한다. 이번에 새로 생기거나 다루는 자료는 아래와 같다. 공용 칸에는 넣지 않는다.

|자료|원본·위치|쓰기 주체|수명·정리|
|---|---|---|---|
|대기 결제 요청·거래 스냅샷|VaultRequests._pending 메모리|vault_requests.py|최대 60초, 재시작 시 폐기. DB에 거래 내용 저장 0건|
|결제 결정 원본|기존 pending 표 한 행(거래 내용 없음)|create_payment·decide.v2·respond_pending의 조건부 갱신|결정 후 기존 pending 수명. 재시작 시 대기 행 expired|
|접수 키·거래 키(order_key)|기존 vault_consumption(digest)|store.vault_claim. 접수 키는 create_payment, order_key는 decide.v2 승인 트랜잭션|자동 해제하지 않음(기존 원칙)|
|거래 키 해시|기존 pending 행 payload의 "order"(sha256(order_key)만, 거래 내용 없음)|decide.v2 승인 트랜잭션(vault_requests.py)|pending 행 수명을 따른다. 행이 없으면 reconcile은 unknown을 유지하고 조회·제출을 하지 않는다|
|실행 상태|기존 vault_audit(state)|store.vault_record|30일. 거래 내용 없음. unknown은 대조 전 유지|
|제공자 실행 키|저장하지 않음. sha256("HEJO-pay-attempt-v1"‖거래 키 해시)로 유도(2.8절)|vault_order.py|—|
|CLI 출력·비밀 바이트|프로세스 메모리|vault_cli.py → vault_fill.py|사용 즉시 덮어씀. 파일·로그 0건|
|Ego 전용 임시 프로필|시험 임시 폴더|scripts/vault/ego/live 실행기|실행 종료 trap으로 삭제. 운영 프로필 쓰기 0건|
|복원 임시본|합성 자료만, 임시 폴더|scripts/vault/recovery|종료·강제 종료 후 평문 0건. vault_backups/ 미승인 위치 쓰기 0건|

**이상 시 처리**: 오입력·중복 실행·비밀 노출 징후, 또는 unknown 상태가 오래 풀리지 않는 경우다.

- 해당 직원의 신규 결제·입력 접수를 차단한다. 근거는 동일 직원의 unknown과 audit 상태다.
- 등록 기기, 폐기 이력, 미확정 소비 기록은 보존한다.
- 자동 재실행은 하지 않는다.
- 원복은 이전 플러그인 커밋으로 되돌리는 것이다. 조건은 다음과 같다.
  - 구버전은 payment.use를 발행하지 않는다.
  - 표·스키마를 바꾸지 않으므로 개인 DB는 그대로 둔다.
  - 운영 원복은 별도 승인이 필요하다.

**계약 문제를 발견했을 때**: 계약 변경이 필요한 문제가 나오면 해당 갈래는 그 부분을 멈춘다. 진행 중 변경은 커밋하지 않고 계약 위치·문제·제안을 보고한다. 이 절차는 AGENTS.md를 따른다.

## 5. 22개 AC 연결 (R1)

**유지** 항목은 이번 변경에 영향받지 않는다. 기존 시험을 회귀로만 실행하고 판정을 status-58.md 그대로 둔다.

|AC|이번 처리|관측 진입점·시험|기대값|외부 의존·미검증 조건|
|---|---|---|---|---|
|01A|이번 구현(결제 execute 승인, fill은 표시·거절만)|test_vault_payment_flow.py, VaultApprovalTests|payment.use execute·fill 카드가 원본당 한 장이고 승인 버튼이 열린다|fill·login.use·password.fill은 3절 4번 때문에 실사용 차단·표시만. manager.auth·identity.verify는 유지|
|01B|이번 구현|VaultApprovalTests, test_vault_payment_flow.py|approved/running → succeeded·failed·unknown을 따로 표시|실기기 표시는 증거 4 미검증|
|01C|이번 구현(결제 재개)|test_vault_payment_flow.py|succeeded일 때만 ok=true 1회, 거절·불명은 재개 0|일반 모델의 대기 호출 자동성은 미보장(기존)|
|01D|유지|test_vault_approval.py, VaultClientTests|기존 벡터 일치|—|
|02A·02B|유지|기존 시험|—|실계정 관리자 인증은 사용자 수행|
|02C|유지(차단)|—|—|해제 소유권 증거 없음|
|03A|이번 구현|test_vault_payment_flow.py, test_vault_order_product.py|2.9 표의 기대값|실주문 제공자·실결제는 미검증(금지)|
|03B|유지+회귀|test_vault_payment.py|사용자 확인 없는 결제 호출 0|—|
|03C|이번 구현(fill·execute 분리)|test_vault_payment_flow.py|fill 승인으로 execute 0, 서명 없는 허락 400|기준판 앱 실측은 증거 4 미검증|
|04A|이번 구현|test_vault_ego.py(대역), scripts/vault/ego/live 설치본 실행|대상 변경 시 클릭·입력 0, 정상 1회|분리 증거 실패 시 설치본 실행 차단|
|04B|이번 구현(배타 기능 없으면 기본 거부)|test_vault_fill.py|exclusive_fill 없으면 read_field·입력·관측·제출 모두 0|Ego Lite 공개 배타 입력 부재로 실사용 차단|
|04C|유지+회귀(입력·제출 분리)|test_vault_fill.py|입력 성공만으로 ok=true 0, 무승인 제출 0|제출 승인 규격은 실사용 입력 경로가 생길 때 제안|
|05A|이번 구현|test_vault_cli.py(가짜 op·bw), vault_gateway 경유|직원별 계정 상태·목록·정확한 도메인 검색, 다른 직원 항목 0, 중복 도메인 임의 선택 0|실계정 연결은 사용자 로그인 후 증거 4|
|05B|이번 구현|test_vault_cli.py|재인증 필요 감지, 연결 해제 직후 지연 결과 폐기, 한 관리자 오류에도 다른 관리자 유지|실계정 미검증|
|06A|보류(핵심 경로 차단 유지)|BAK 조사 보고|공개 내보내기 존재 여부와 승인안|vault_backups/ 미승인. 제품 완료로 판정하지 않음|
|06B|이번 보완(합성 한정)|scripts/vault/recovery/test_restore_*.py|강제 종료 후 평문 파일 0, 원본 해시 동일|공식 형식 미확보|
|06C·07A~07D|유지|기존 시험|—|—|

## 6. 갈래

공유 파일은 주 담당만 고친다: vault_requests.py, vault_request_tool.py, vault_relay.py, vault_gateway.py, vault_types.py, store.py, service.py, test_vault_payment_flow.py, 계약·예시, ARCHITECTURE.md, 작업 문서.

|ID|내용|담당 파일|
|---|---|---|
|PAY|PaymentExecutor·OrderProvider·실행 키·reconcile. TrialExecutor를 제품 모듈 호출로 전환|plugin/hejo_app/head/vault_order.py, plugin/hejo_app/head/vault_payment.py, plugin/tests/test_vault_order_product.py, plugin/tests/test_vault_order.py, plugin/tests/test_vault_order_crash.py, plugin/tests/test_vault_order_restart.py|
|EGO|EgoOrderProvider와 직원별 전용 인스턴스 관리, 분리 증거, 설치본 가상 결제 페이지 실행|plugin/hejo_app/head/vault_ego.py, plugin/tests/test_vault_ego.py, scripts/vault/ego/live, scripts/vault/ego/flow, scripts/vault/ego/webview|
|LOGIN|vault_fill.py 입력 실행기와 exclusive_fill 능력 검사, 3절 6번 격리 시험|plugin/hejo_app/head/vault_fill.py, plugin/tests/test_vault_fill.py, scripts/vault/ego/extension, scripts/vault/ego/bridge|
|APP|결제 카드 승인, Secure Enclave 서명, 결과 단계 표시|apps/macos/HejoApp/Sources/HejoApp/Vault/Approval, apps/macos/HejoApp/Tests/HejoAppTests/VaultApprovalTests.swift, apps/macos/HejoCore/Sources/HejoCore/Models/Vault.swift, apps/macos/HejoCore/Tests/HejoCoreTests/VaultClientTests.swift|
|MGR|vault_cli.py: 상태·목록·도메인 검색·재인증 감지·연결 해제·read_field|plugin/hejo_app/vault_cli.py, plugin/tests/test_vault_cli.py, scripts/vault/managers|
|BAK|공개 백업 재조사 보고와 합성 복원 평문 잔류 방지|scripts/vault/recovery|

### 6.1 갈래 사이 고정 규약

**OrderProvider** (vault_order.py):

|함수|반환·예외|
|---|---|
|snapshot()|{order_id:str, version:int, expires:int, origin, instrumentRef, last4, targetDigest, payee, product, currency, amountMinor}. 실패하면 TimeoutError|
|target()|PaymentTarget|
|submit(key, order, deadline)|"confirmed"·"changed"·"expired". 응답 없으면 TimeoutError|
|lookup(key)|"confirmed"·"changed"·"expired"·"unknown"|

**PaymentExecutor** (vault_order.py):

|함수|역할|
|---|---|
|prepare(identity, provider) → (fields:dict, nonce)|요청 발행 전 거래 필드 확정|
|execute(item, signature, provider, devices, store) → state|2.2 실행 순서|
|reconcile(store, provider, request_id) → state|재시작 뒤 조회만|

**나머지 규약**:
- vault_cli.read_field(manager, profile, item_ref, field) → bytearray. 계정 불일치·잠김이면 None.
- vault_fill.fill(adapter, target_spec, read_secret, *) → "filled"|"blocked". adapter.capabilities에 exclusive_fill이 없으면 read_secret을 부르기 전에 blocked를 반환한다.
- EgoOrderProvider(profile, instance)는 OrderProvider를 구현한다.

## 7. 검증

- **갈래별**: 담당 시험을 통과해야 한다.
- **통합 후 주 담당 확인**:
  - test_vault_payment_flow.py와 plugin 전체 시험
  - HejoCore·HejoApp swift test
  - check-private.sh 기본·--self-test·--history
  - check-examples.py
- **실환경 판정**: 설치본 실행은 3절 1번 분리 증거를 기록한 경우에만 증거 3으로 판정한다.
- **최종 판정**: 독립 검증이 없으면 최종 판정은 부분 완료다. 커밋 후 푸시 승인을 요청한다.

## 8. 구현 중 확정한 차이 (69차 통합)

- **pending 행 식별자**: pending.id는 기존 형식의 new_id("pending")을 쓴다. 요청 ID와의 결속은 payload.hejo_vault.request로 한다. 기존 화면의 식별자 형식을 바꾸지 않기 위해서다. 결정은 여전히 이 행의 조건부 갱신 한 번이다.
- **거래 키 해시 기록 시점**: payload.hejo_vault.order(sha256(order_key))는 승인 때가 아니라 요청 생성 때 같은 트랜잭션에서 기록한다. 해시만 저장하며 수명은 pending 행을 따른다.
- **fill 접수**: exclusive_fill을 선언한 제공자가 없으므로 fill 요청은 접수 단계에서 거부한다. 카드를 만들지 않고 직원의 대기 결과는 {ok:false}다.
- **실행기 함수 형태**: 6.1절 표 대신 PAY가 구현한 형태를 쓴다.
  - prepare_execute(identity, provider, *, store, server_id, nonce) → {fields, order, order_key, order_key_hash, expires}
  - execute(item, signature, provider, devices, *, source, now_fn, expected_hash)
  - reconcile(key_hash, provider)
- **미확정 조회 시점**: 같은 직원의 새 결제 접수 직전에 unknown 행을 조회해 확정한다. 확정되지 않으면 접수하지 않는다.
