# 70차 계획 · 설정 화면·일반 사이트 결제·지정 직원 로그인 입력·관리자 연결·백업

기준 커밋은 hejo/vault-576c의 40b8e08032bdac807263c88d42481dcec769bb4c이다. 진행 방식은 병렬개발이다. 69차 [plan.md](plan.md)의 원칙(결정 원본 pending 한 행, 키 선점, 결과 불명은 조회만, 승인·실행 분리)을 그대로 따르고, 아래는 이번 차수에서 달라지는 점만 적는다.

## 0. 사용자 결정 (2026-12-19)

|번호|결정|
|---|---|
|3|직원별 Ego 작업 공간 설정을 플러그인 DB에 저장하고 앱 화면에서 지정한다. 저장 구조 추가와 계약 변경을 승인했다.|
|6|일반 사이트 결제를 지원한다. 직원별 결제 한도를 두고 앱 설정창에서 정한다.|
|7|사용자가 지정한 '브라우저 업무 직원'만 Ego 직접 사용(터미널·코드 실행·ego-browser)을 끈다. 그 직원은 HEJO 중개 브라우저 도구로만 Ego를 다루고, 로그인 자동 입력과 제출을 쓸 수 있다.|
|8|1Password·Bitwarden 연결을 헤드 화면(앱 금고 화면과 헤드 로그인 카드)에 잇는다.|
|9|암호문 파일 백업을 추가한다. 직원 금고 암호문·키 파일을 사용자 복구 암호로 다시 암호화해 개인 칸 `vault_backups/`에 둔다. "Hermes 내부 파일을 읽지 않는다" 원칙의 예외와 저장 위치·계약 변경을 승인했다.|

## 1. 계약 변경 C3~C6 (주 담당, 갈래 시작 전 contract: 커밋)

모두 기존 `POST /vault`의 직접 조작 규칙(로컬 앱 전용, 일회 ticket, 32 KiB, no-store)을 따른다. 비밀값은 응답·오류·로그에 넣지 않는다.

### C3 직원 금고 설정

- **`settings.get {}`** → `{ego, paymentLimit, browserRestricted}`
  - `ego`: `{server, space, name}` 또는 null
  - `paymentLimit`: `{currency, amountMinor}` 또는 null. null이면 일반 사이트 결제를 받지 않는다.
  - `browserRestricted`: bool
- **`settings.set`**: 위 세 필드 중 바꿀 것만 받고, 같은 형식을 반환한다.
  - `server`는 `hejo-`로 시작해야 한다.
  - `amountMinor`는 양의 정수 문자열이고, 통화는 KRW·JPY·USD·EUR·GBP 중 하나다.
  - `browserRestricted`를 바꾸면 직원 도구 설정을 다시 쓴다. 적용되려면 직원 대화를 다시 시작해야 한다는 `restartRequired: true`를 함께 돌려준다.
- **`ego.spaces {server}`** → `{spaces:[{space, name}]}`
  - 해당 전용 서비스의 작업 공간 목록을 읽기만 한다. 기본 서비스는 찾지 않는다.
- **context 처리**: 브라우저 컨텍스트 ID는 저장하지 않는다. 실행 때 서버 이름과 작업 공간으로 다시 찾는다.

### C4 일반 사이트 결제

- **직원 요청 도구 인자**: `{manager, action:"payment.use", operation:"execute", page:{amount, payee, product, button}}`를 추가한다.
  - `page`의 각 값은 CSS 선택자(최대 256자)다. 값이 아니라 "어디를 읽을지"만 알려 준다.
  - 금액·수취인·상품 문자열은 HEJO가 그 위치에서 직접 읽는다.
- **HTTPS 출처**: 정확한 출처만 허용한다. 직원 설정의 결제 한도를 넘거나, 금액을 해석할 수 없거나, 선택자가 정확히 한 요소를 가리키지 않으면 접수하지 않는다.
- **카드 항목(approval.pending.v2 items)**: 서명 필드 밖에 다음 두 필드를 둔다.
  - `source`: `"verified"`(HEJO 형식 페이지) 또는 `"page"`(일반 사이트)
  - `preview`: `{mime:"image/png", data:<표준 Base64>, digest:<sha256 hex>}`. 결제 영역 화면 캡처이며 최대 300 KiB다.
- **서명 범위**: 서명 대상은 기존 payment.use 필드 그대로다. `pendingRef`는 일반 사이트에서 `order_ref`와 같은 규칙으로 만든다. 주문 ID는 `page:` 접두어와 (출처·URL·문서 ID·금액·수취인·상품) 해시를 이은 값이고, 버전은 1이다.
- **클릭 직전 재확인**: 같은 문서·버튼·금액·수취인·상품인지 다시 읽어 확인한다. 하나라도 다르면 changed다.
- **결과 판정**: 클릭 뒤 결과는 페이지가 보고하지 않으므로 다음과 같이 정한다.
  - 문서가 바뀌고 같은 버튼이 사라지면 `confirmed`(결제 제출됨)로 기록한다.
  - 그 밖에는 unknown이다.
  - 앱은 일반 사이트 결제의 succeeded를 "결제 제출됨"으로 표시한다. 상점의 결제 완료 확인은 직원이 업무 결과로 보고한다.
- **한계**: 마지막 확인과 클릭 사이의 짧은 틈은 남는다. 계약에 명시한다.

### C5 브라우저 업무 직원과 로그인 입력·제출

- **중개 브라우저 도구 `hejo_browser`**: `browserRestricted` 직원에게만 설치한다.
  - 직원 도구 설정에서 terminal·code_execution·browser 계열 툴셋을 빼고 `hejo_browser`·`hejo_vault_request`만 더한다. 원래 목록은 설치 기록에 남겨 해제 때 되돌린다.
  - 동작:

    |동작|인자|비고|
    |---|---|---|
    |open|{url}||
    |read|{}|가시 텍스트. password 입력란 값은 항상 가림|
    |click|{selector}||
    |type|{selector, text}|password 입력란에는 거부|
    |screenshot|{}|password 입력란을 가림|
    |close|{}||

  - 모든 동작은 그 직원의 전용 Ego 인스턴스에서만 실행한다.
- **로그인 요청**: 직원 요청 도구에 `{manager, action:"login.use"}`를 추가한다.
  - origin은 현재 탭의 HTTPS 출처를 HEJO가 관측한다.
  - 카드에 그 직원 관리자의 정확한 출처 후보 항목(라벨만)을 보여 주고, 사용자가 하나를 고른다.
  - 서명 필드는 기존 login.use 순서(origin, itemRef, purpose)이고 purpose는 `"fill_submit"`이다.
- **입력·제출 실행**: 승인되면 `hejo_browser` 잠금을 잡는다. 잠금 동안 그 직원의 모든 브라우저 동작은 대기한 뒤 거절된다. 그다음 순서는 다음과 같다.
  1. 대상 탭·문서·출처·필드를 재검증한다.
  2. 사용자명과 비밀번호를 입력한다(`vault_cli.read_field` 파이프 → Ego 전용 실행 환경 표준 입력).
  3. 같은 폼을 1회 제출한다.
  4. 탐색이 끝나거나 실패하면 password 입력란을 비운다.
  5. 잠금을 푼다.
- **로그인 결과 판정**: 문서가 바뀌고 같은 출처에 password 입력란이 없으면 succeeded, 그대로면 failed, 시간 초과는 unknown이다.
- **비브라우저 업무 직원**: 69차대로 입력을 차단한다.

### C6 백업

| 동작 | 입력 → 응답 | 처리 |
|---|---|---|
| `backup.list {}` | → `{backups:[{id, createdAt, size, verified}]}` | |
| `backup.create {passphrase}` | → `{id}` | 직원 프로필의 금고 암호문·키 파일과 백업 형식 판을 사용자 복구 암호로 감싸 저장한다. 키 유도는 scrypt(N=2^17, r=8, p=1), 암호는 AES-256-GCM이다. 저장 직후 같은 암호로 다시 열어 무결성을 확인한다. |
| `backup.preview {id, passphrase}` | → `{items, kinds:{login, payment, address}}` | 빈 임시 프로필에 풀어 Hermes 공개 `vault.list`로 건수만 센다. 비밀은 반환하지 않는다. |
| `backup.restore {id, passphrase}` | → `{restored:true, previous:<id>}` | 미리보기 검증이 통과한 경우만 실행한다. 현재 원본을 먼저 같은 방식으로 백업하고 그 id를 돌려준다. 원본은 원자적으로 교체한다. 실패하면 원본이 그대로 남는다. |
| `backup.delete {id}` | | 마지막 검증본은 지우지 않는다. |
| `backup.policy.get/set {enabled, intervalDays, retentionDays}` | | 기존 `vault_backup_policy` 표를 쓴다. 기본 꺼짐, 1일, 30일이다. 예약 백업은 복구 암호가 없으므로 앱이 키체인에 저장한 복구 암호를 실행 때 보내는 수동 실행으로만 지원한다. 서버 단독 예약은 하지 않는다. |

- **복구 암호**: 서버 저장, 로그 기록, 응답 포함을 모두 금지한다.
- **오류**: 틀린 암호와 손상은 400 invalid_request다. 다른 직원의 백업은 404다.

## 2. 저장 구조 (개인 칸, 스키마 버전 3 유지·추가 표)

|자료|위치|쓰기 주체|수명|
|---|---|---|---|
|직원 금고 설정|플러그인 DB 새 표 `vault_staff_settings(profile PK, ego_server, ego_space, ego_name, limit_currency, limit_minor, browser_restricted, updated_at)`. 비밀 없음.|vault_settings.py|직원 설정 해제나 직원 삭제까지|
|백업 사본|`$HERMES_HOME/hejo_app/vault_backups/<profile>/<id>.hvb`(0700/0600)|vault_recovery.py만|보관 기간. 마지막 검증본은 유지|
|백업 정책|기존 `vault_backup_policy`|vault_recovery.py|설정 해제까지|
|화면 캡처|메모리 요청 객체만. DB·디스크 0|vault_ego.py → vault_requests.py|요청 수명(최대 60초)|

store.py의 `_ensure_vault`에 표를 멱등 추가하고, 기존 표는 바꾸지 않는다. ARCHITECTURE.md 개인 칸 표와 AGENTS.md 구조 요약에 `vault_backups/`를 추가한다. AGENTS.md 수정은 사용자 승인 범위 안의 문서 갱신이다.

## 3. 갈래와 담당 파일

다음은 주 담당 공유 파일이다.
- 계약 문서: docs/api-contract.md, docs/api-examples, docs/ARCHITECTURE.md, AGENTS.md
- 금고 경로: plugin/hejo_app/vault_service.py, plugin/hejo_app/vault_api.py, plugin/hejo_app/head/vault_requests.py, plugin/hejo_app/head/vault_request_tool.py, plugin/hejo_app/head/vault_relay.py, plugin/hejo_app/vault_types.py
- 실행 환경: plugin/hejo_app/runtime.py, plugin/__init__.py, plugin/hejo_app/service.py
- 통합 시험: plugin/tests/test_vault_payment_flow.py, plugin/tests/test_vault_settings_flow.py
- 시험 도구: scripts/hermes/compat_vault_payment.py, scripts/hermes/check-compat.sh, scripts/hermes/fake_model_server.py
- 작업 문서

주 담당이 C3~C6 계약 커밋을 먼저 만든 뒤 갈래를 동시에 띄운다. 공유 파일의 라우팅과 요청 경로 통합은 갈래 완료 뒤 주 담당이 한다.

|ID|내용|담당 파일|고정 인터페이스|
|---|---|---|---|
|SET|직원 금고 설정 저장·검증과 새 표|plugin/hejo_app/vault_settings.py, plugin/hejo_app/store.py, plugin/tests/test_vault_settings.py|`VaultSettings(store).get(profile) -> dict`, `.set(profile, changes) -> dict`(C3 형식, 검증 실패 ValueError), `.limit(profile) -> (currency, minor)|None`, `.ego(profile) -> (server, space, name)|None`, `.restricted(profile) -> bool`|
|GEN|Ego 실행 때 context 찾기, 작업 공간 목록, 일반 사이트 주문 제공자, 결제 영역 캡처|plugin/hejo_app/head/vault_ego.py, plugin/tests/test_vault_ego.py, plugin/tests/test_vault_ego_page.py, scripts/vault/ego/live, scripts/vault/ego/flow|`resolve_instance(server, space, name, *, runner) -> EgoInstance`, `list_spaces(server, *, runner) -> list[dict]`, `PageOrderProvider(profile, instance, page:dict, *, limit:(cur,minor))`. OrderProvider 규약에 `preview() -> dict`(C4 형식)를 더하고, 클릭 뒤 판정은 C4를 따른다.|
|BRW|중개 브라우저 도구, 배타 입력 어댑터, 브라우저 업무 직원 설치 모드|plugin/hejo_app/head/vault_browser_tool.py, plugin/hejo_app/head/vault_fill.py, plugin/hejo_app/vault_staff_install.py, plugin/tests/test_vault_browser_tool.py, plugin/tests/test_vault_fill.py, plugin/tests/test_vault_staff_install.py, scripts/vault/ego/extension, scripts/vault/ego/bridge|`register_browser(ctx)`(직원 홈 패키지에서 호출), `BrowserLock(profile)`(잠금 중 모든 동작 거절), `EgoExclusiveAdapter(instance, lock)`(capabilities에 exclusive_fill, `fill_and_submit(target, username, password) -> "succeeded"|"failed"|"unknown"`), `install_staff(home, restricted=bool)`|
|MGR|관리자 CLI를 게이트웨이 sources·list와 로그인 후보 검색에 연결|plugin/hejo_app/vault_cli.py, plugin/hejo_app/vault_gateway.py, plugin/tests/test_vault_cli.py, plugin/tests/test_vault_gateway_cli.py|sources 항목에 선택 필드 `state`(STATES 중 하나)를 더한다. `candidates(profile, origin) -> [{itemRef, label, manager}]`, `read_field` 기존 규약|
|BAK|암호문 백업·미리보기·복원·정책|plugin/hejo_app/vault_recovery.py, plugin/tests/test_vault_recovery.py, scripts/vault/recovery|`VaultRecovery(hermes_home, store, preview_runner)`, `.create(profile, passphrase: bytearray)`, `.list`, `.preview`, `.restore`, `.delete`, `.policy_get/set`(C6 형식)|
|APPSET|앱 금고 설정 화면(Ego 지정·결제 한도·브라우저 업무 직원·백업·관리자 상태)|apps/macos/HejoApp/Sources/HejoApp/Vault/Settings, apps/macos/HejoApp/Sources/HejoApp/Vault/Security, apps/macos/HejoApp/Sources/HejoApp/Vault/VaultWindow.swift, apps/macos/HejoCore/Sources/HejoCore/Network/VaultClient.swift, apps/macos/HejoApp/Tests/HejoAppTests/VaultSettingsTests.swift, apps/macos/HejoCore/Tests/HejoCoreTests/VaultSettingsClientTests.swift|C3·C6 요청/응답 Codable. 복구 암호는 키체인 전용 항목에 두고 화면 기록에 남기지 않는다.|
|APPCARD|헤드 카드: 일반 사이트 결제 캡처·한도 표시, "결제 제출됨" 문구, 로그인 카드의 후보 선택·서명|apps/macos/HejoApp/Sources/HejoApp/Vault/Approval, apps/macos/HejoApp/Sources/HejoApp/Vault/Signing, apps/macos/HejoCore/Sources/HejoCore/Models/Vault.swift, apps/macos/HejoApp/Tests/HejoAppTests/VaultApprovalTests.swift, apps/macos/HejoApp/Tests/HejoAppTests/VaultSigningTests.swift, apps/macos/HejoCore/Tests/HejoCoreTests/VaultClientTests.swift|C4 `source`·`preview`, login.use(purpose fill_submit) 승인 서명|

HejoCore의 VaultClient는 Network/VaultClient.swift에 있다.

## 4. 통합과 검증 (주 담당)

### 통합

- 요청 경로(vault_request_tool·vault_relay·vault_requests)
  - C4 `page`를 정확한 키 집합으로 분류한다. 값은 선택자 길이만 검사한다.
  - C5 login.use를 접수해 BrowserLock과 EgoExclusiveAdapter로 실행한다.
  - 일반 사이트 결제의 한도 검사는 접수와 승인 직전에 두 번 한다.
- runtime의 payment_provider: 설정 파일이 없으면 `VaultSettings.ego` → `resolve_instance`로 직원별 제공자를 만든다.
  - page 인자가 있으면 PageOrderProvider, 없으면 EgoOrderProvider를 쓴다.
  - 설정 파일(HEJO_VAULT_EGO_CONFIG)은 시험용으로 유지한다.
- 그 밖의 통합
  - vault_service·vault_api: C3·C6 동작 라우팅
  - plugin/__init__.py: 직원 패키지에 `hejo_browser` 등록

### 검증

- **통합 시험**: test_vault_payment_flow.py와 test_vault_settings_flow.py(신규)에서 확인한다.
  - 한도 초과는 접수 0, 한도 경계는 접수 1
  - 문서·버튼 교체는 클릭 0
  - 로그인 잠금 중 다른 브라우저 동작 거절
  - 비지정 직원 입력 0
  - 백업 틀린 암호·손상·다른 직원 거절
  - 복원 실패 시 원본 해시 동일
- **임시 서버 종단**: `check-compat --vault-payment`를 다음 경로로 넓힌다.
  - 앱 설정 API로 Ego 지정·한도 설정
  - 일반 형식 가상 상점 결제(헤드 위임)
  - 브라우저 업무 직원의 가상 로그인 페이지 입력·제출(가짜 관리자 CLI)
  - 백업 생성·미리보기·빈 프로필 복원
- **공통 검사**: 플러그인 전체, HejoCore·HejoApp swift test, check-private 3종, check-examples, test-check-compat.
- **판정 구분**: 실결제·실계정·운영 설치는 하지 않는다. 제품 구현, 격리 시험, 임시 서버 종단, 실기기를 따로 판정한다.

## 5. 위험과 원복

- **일반 사이트 결제**: 상점이 확정을 보증하지 않는다. 한도, 화면 확인, 1회 클릭, 결과 불명 시 재클릭 0으로 위험을 제한한다.
- **브라우저 업무 직원**: 직원 도구 설정을 바꾼다. 설치 기록으로 원래 목록을 되돌린다. Hermes가 설정을 거부하거나 다른 툴셋이 남아 있으면 제한 적용을 실패로 표시하고 입력을 차단한다.
- **백업**: Hermes 내부 파일 형식에 의존한다. 백업마다 Hermes 버전과 파일 목록을 기록하고, 복원 때 버전이 다르면 미리보기에서 거절한다. 원본은 교체 전 자동 백업한다.
- **원복**: 이전 커밋으로 되돌려도 새 표와 백업 파일은 남지만 쓰이지 않는다. 개인 자료는 지우지 않는다.
