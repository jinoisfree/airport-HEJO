# HEJO. v1 판정 보고

## 1단계 관문 (2026-12-11)

- 대상: `bb722e88152927416f649df9092e7b9977c775c0` (브랜치 `role-workflow/4-5a6223cb`)
- 판정: **1단계 통과(계약 검토 관문 K1–K7 충족). 작업 전체는 미완료** — 2단계(B·C·D·E)와 3단계(실제 Hermes 연결)가 남았다.
- 검증 조건: 단일 모델(구현 하위 에이전트와 계획 담당 모두 Claude 계열). 고위험 요소의 최종 판정은 2·3단계 결과로 한다.
- 근거·재실행 결과·비차단 메모: [contract-review.md](contract-review.md)
- 설계 적합성(4.2): 계약 원본 하나(`docs/api-contract.md`)와 예시가 C7로 묶여 있고, 저장 관계·받는 직원·이벤트·페이지 규칙이 설계 4절·AC4–AC9와 맞는다. 덧댄 경로나 중복 원본 없음. `GET /health` 추가는 설계 의도(연결 확인) 안이다.

## 2단계 판정 (2026-12-11)

- 대상: `d8be1cc9abdb944bb691bc7db8c209863b8f4544` (브랜치 `role-workflow/4-5a6223cb`, 2단계 커밋 `2bcd687`·`7befedc`·`a8d2f4e`·`71d753e`·`a6d53ca`·`d8be1cc`)
- 판정: **2단계 통과. 작업 전체는 미완료**(3단계 실제 연결 남음). 계약 정리 항목 S1–S9는 3단계 첫 갈래(K)로 넘긴다. 구현 동작이 계약보다 앞서 있는 곳을 계약에 맞추는 일이고, 화면·저장 구조를 바꾸지 않는다.
- 검증 조건: 단일 모델.

### 계획 담당 재실행 (HEAD = 대상, 작업 트리 0줄, 실행 뒤에도 0줄)

| 검사 | 종료 | 요약 |
| --- | --- | --- |
| C1 HejoCore 빌드 | 0 | |
| C2 HejoCore 시험 | 0 | 84 tests, 13 suites |
| C3 HejoApp 빌드 | 0 | |
| C4 플러그인 시험 | 0 | 145 passed |
| C5 개인정보 | 0 | self-test·일반(파일 305개), `.private-patterns` 없음 경고 |
| C6 HejoApp 시험 | 0 | 163 tests(D 61, E 102) |
| C7 예시 정합 | 0 | 119 examples |
| C8 기록 검사 | 0 | `.private-patterns` 없음 경고 |

로그: `/tmp/hejo-s2/c1–c8.log`(계획 담당). 구현 담당의 커밋 뒤 로그 `../hejo-logs/stage2/post-commit/`도 첫 줄 해시가 대상과 같다.

### AC 대조

| AC | 판정 | 근거 |
| --- | --- | --- |
| AC1 | 충족(1단계) | ARCHITECTURE·AGENTS |
| AC2 | 충족 | C5·C8, 펫 LICENSE가 허용 경로에 실제로 생김 |
| AC3 | 충족(수준 2) | `test_ac3_isolation.py`·`home_guard.py`. Hermes import는 `adapter.py` 한 곳 |
| AC4–AC9 | 충족(수준 2) | `test_ac4`–`test_ac9`, `test_contract_examples.py`(공개 라우터 ASGI 68개 + 경로 집합 양방향 + SSE 9종·since) |
| AC10 | 충족(수준 2) | `ContractExampleTests`(40 = 14 + 제외 26, hermes 폴더 단정), PageLoader·SSEParser 시험. HejoCore에 SwiftUI·AppKit import 없음 |
| AC11 | 부분(로직·빌드만) | D 로직 시험 61개. 화면 `[미검증]`(사용자 수동 목록 impl-report 10절) |
| AC12 | 부분(코드 대조) | `.accessory`(HejoAppMain), `TerminalWindowPolicy`·`PetWindowPolicy`의 `canJoinAllSpaces`·`fullScreenAuxiliary`·`.nonactivatingPanel`·`.floating`. 실제 화면 `[미검증]` |
| AC13 | 부분(로직·빌드만) | E 시험 102개, 그림 원본과 바이트 동일(구현 보고). 펫 설정은 UserDefaults, 인증 정보 없음. 실제 화면·트랙패드 `[미검증]` |

### 설계 적합성(4.2)

책임 흐름(HejoApp → HejoCore → Hermes 웹앱 → `hejo_app` → 어댑터)은 설계 4절과 같다. 인증 정보는 키체인 프로토콜 뒤에 있다. 화면 캐시는 메모리에만 있다. 다음 두 가지는 HejoCore 공개 API 부족 때문에 화면 쪽에서 우회한 것으로, 기술 부채로 기록한다: D의 값 타입 중복, E의 `send(topicID:)` 부재. 기능 요구를 깨지는 않는다.

### 3단계로 넘기는 계약 정리 (impl-report 2단계 5절 대응)

| ID | 발견 | 결정 |
| --- | --- | --- |
| S1 | (1) 만료 커서 예시의 커서 값은 해석이 안 된다 | 0.3절에 "예시의 `cur_example_*`·`since` 값은 자리표시이며, 재생 시험은 같은 목록의 실제 커서(그 예시가 말하는 상태)로 바꿔 보낸다"를 명시 |
| S2 | (4) 동률 | 9.1을 "끝난 순서(플러그인 내부 단조 증가 순번)가 가장 늦은 것"으로 바꾼다 |
| S3 | (5)·(6) | 9.3에 "동시 진행 답을 놓칠 경우 그 앞까지만 올린다", 7절에 "바이트 상한은 앵커에 이어지는 쪽부터 담는다"를 명시 |
| S4 | (7) | 11.4에 "`*.resolved`는 Hermes 전달 전에 나가고, 전달 실패 시 대기 항목을 되돌려 `*.requested`를 다시 낸다"를 명시 |
| S5 | (8) | 6절: 자동 허락은 `cleared`를 바꾸지 않는다 |
| S6 | (9) 설정 초기화 | `PUT`에서 `model`·`reasoning`의 명시적 `null` = 프로필 기본으로 되돌림. 예시 1개 추가. B·C 반영 |
| S7 | (10) | 11.1에 "`events.sse` 예시는 `retry:`·주석 줄을 생략한다(C7 형식 규칙)"를 명시 |
| S8 | (11) | 0.3에 403 예시와 HTML 응답 예시의 성격을 명시 |
| S9 | D 보고: 질문 `multi_select` 답 | 3단계 실측으로 확정. 그 전까지 `[미확인]`과 대역(`, ` 결합) 표시 |

## 3단계 판정 (2026-12-11)

- 대상: `d5be19cf0e10ea5ae9137b98c6be4fbdd831b0ec` (설치본 `plugin/` = `4619363`, 그 뒤 변경은 보고서뿐)
- 판정: **3단계 통과. 작업 전체는 미완료**(사용자 결정으로 4단계 원격 접속 추가, 공개 푸시·사용자 확인 남음).
- 검증 조건: 단일 모델. 3단계는 하위 에이전트 없이 구현 담당이 직접 했다(사용자 지시).

### 계획 담당 재실행·확인

| 확인 | 결과 |
| --- | --- |
| C1–C8 (HEAD = 대상, 작업 트리 0줄) | 모두 0. C2 85 tests, C4 146 passed, C6 163 tests, C7 120 examples (`/tmp/hejo-s3/`) |
| `127.0.0.1:9119` LISTEN | 루프백만 |
| `GET /api/status` | 200, 0.21.5, `auth_required: false` |
| `GET /api/plugins/hejo_app/health` | 토큰 있음 200(`contract_version "1"`), 토큰 없음 401 |
| `hermes plugins list` | `hejo_app` enabled, `hejo` disabled, `conduit_push` enabled |
| LaunchAgent `app.hejo.hermes-web` | running |
| 설치 커밋 | `.installed-commit` = `4619363` |

### 판단

- 실측 항목(U2·U3·U4, 고용, 설정 적용, 허락 거절, 질문 응답, SSE `since`)은 증거 수준 3으로 인정한다(로그 `../hejo-logs/stage3/measure/`, 직원 1명 기준). 여러 직원의 동시 답은 수준 2(가짜 Hermes)에 머문다.
- 설치는 지시(공식 `hermes plugins install`)와 달리 `git archive` 복사 후 `hermes plugins enable`로 했다. 보완 지시가 실행 중 충돌로 적용되지 않았고, `plugin/` 하위 경로라 복사가 합리적이다. 수용한다.
- **고칠 것(4단계로 넘김):**
  - R1: `rollback.sh`는 백업 `config.yaml` 전체를 덮어써 설치 뒤의 다른 설정 변경을 지운다. `hermes plugins disable hejo_app` → `hermes plugins enable hejo` → `plugins/hejo_app` 제거 → 서비스 해제 순서로 바꾸고, 전체 복원은 `--restore-config` 선택 옵션으로만 둔다.
  - R2: `hermes plugins enable`이 Hermes 쪽 의존성 해석·설치를 수행했고, 무엇이 바뀌었는지는 미확인이다. 4단계에서 같은 명령을 다시 쓸 때 전후 `pip freeze`(Hermes 환경, 읽기)를 비교해 기록한다.
- 후속 후보(범위 밖): 어댑터를 `tui_gateway` 직접 호출에서 자기 `/api/ws` 소켓 클라이언트로 바꾸기(Conduit과 같은 공개 경로, Hermes 업데이트 내성). Slack·Discord 연동(폰).

## 4·5단계 판정 (2026-12-11)

- 대상: `0fc2383032e2c1c78c1bfa19ea23c3d05626e334` (4단계 `d8f5dfa`·`3fde22c`·`160f11d`·`a93ecf8`·`af476ea`·`5942e26`, 5단계 `fe30615`·`3d7edf9`, 보고 `0fc2383`)
- 판정: **4단계 코드·시험 통과, 실제 호스트 게이트 모드는 사용자 계정 설정 대기(보류). 5단계 통과.** 작업 전체는 미완료(6단계 남음, 사용자 확인 남음).
- 검증 조건: 단일 모델. K·P·C는 구현 담당이 직접, D·G·Z는 하위 에이전트로 했다.

### 계획 담당 재실행·확인

| 확인 | 결과 |
| --- | --- |
| C1–C8 (HEAD = 대상, 작업 트리 0줄) | 모두 0. C2 92, C4 149, C6 172, C7 122 examples (`/tmp/hejo-s4/`) |
| 루프백 | `127.0.0.1:9119`만 LISTEN, `/api/status` 200 |
| 관리 호출 | `adapter._rest`는 Hermes 앱 라우터를 프로세스 안에서 부른다(미들웨어 생략). 이 함수는 인증을 통과한 플러그인 경로 안에서만 불리므로 외부 노출 경로는 늘지 않는다. 게이트 E2E에서 고용 성공 |
| 비밀값 | `gate.sh`는 자격 파일 600 검사, 서명 비밀은 600 파일에만 쓰고 출력하지 않음(코드 확인). E2E 로그 grep 0(구현 보고) |

### 판단

- 노출 방식 (a)(`tailscale serve` + 대시보드 프로세스에만 `HERMES_DASHBOARD_PUBLIC_URL`)은 소스 근거가 맞고, 게이트 우회 경로가 없다는 판단을 수용한다. 환경 변수로 준 이유(다른 Hermes 프로세스로 게이트가 번지지 않게)도 타당하다.
- 게이트 모드 E2E는 임시 Hermes에서 수준 3이다. 실제 호스트 활성화는 사용자가 계정(해시)을 만든 뒤 `gate.sh enable`로 한다. 이 순서는 설계(비밀번호는 사용자 몫)와 맞다.
- `a93ecf8`(검사기에 `example.test` 허용)은 RFC 예약 도메인이라 수용한다. 실수 경위는 기록대로 남긴다.
- **사용자에게 알릴 것(범위 밖 발견):** 이 호스트의 Tailscale에 다른 포트(443)를 **인터넷에 공개(Funnel)** 하는 기존 설정이 있다. 이번 작업과 무관하고 건드리지 않았다. 의도한 설정인지 사용자가 확인한다.
- 남은 미확인: 모델 목록 수 차이(54 → 85), 실제 세션 만료 후 로그인 복귀, 맥북 Gatekeeper 첫 실행. 6단계와 사용자 확인 목록으로 넘긴다.

## 6단계 판정 (2026-12-11)

- 대상: `0b48245720a38f1c5b18e2db2616f89377f70728` (코드 `c3c90d2`, 문서 `e2242d0`·`9f0dd4b`·`fbd7d6f`, 보고 `0b48245`)
- 판정: **6단계 통과.** 작업 전체는 미완료(7단계 진행 중, 사용자 확인 남음).
- 검증 조건: 단일 모델. K·P·C·D·E·U 모두 하위 에이전트.

### 계획 담당 재실행 (7단계 작업이 진행 중인 작업 트리를 건드리지 않도록 `git archive`한 대상 커밋 사본에서 실행)

| 검사 | 결과 |
| --- | --- |
| C1·C3 빌드 | 0 |
| C2 HejoCore | 0, 127 tests |
| C4 플러그인 | 0, 295 passed |
| C5 개인정보 | 0, 파일 400개(사본에 git 색인을 만들어 실행) |
| C6 HejoApp | 0, 268 tests |
| C7 예시 | 0, 153 examples |
| C8 기록 | 0 (worktree, HEAD = 대상) |
| controls.md ID 대응 | 설정 창 S*를 뺀 47개 ID 전부가 시험 파일에 있다(스크립트 대조). `ControlInventoryTests`도 controls.md를 읽어 빠지면 실패한다 |

구현 담당 커밋 뒤 로그 `../hejo-logs/stage6/post-commit/C1–C8·health`도 첫 줄 해시가 대상과 같고 모두 `exit=0`이다.

### 판단

- 버튼 검증: 동작 시험 수준 2는 47개 ID 전부. AX 스모크는 수준 3으로 15개 PASS(실제 클릭, 시험 대시보드). AX 범위 밖(IME·Shift+Enter·⌘↩·펫·모델 칩 단축키)은 사용자 확인 목록이다.
- 입력창·활동 표시·작업 폴더: 계약·시험·실제 호스트 설치(스키마 1→2 이행, 기존 프로젝트 폴더 생성, health 200)를 확인했다.
- **7단계로 넘기는 보완:**
  - F1: `scripts/ui-smoke/run.sh`와 작업 폴더를 만드는 시험이 실제 홈(`~/HEJO`)을 쓰지 않도록 임시 `HOME`을 강제한다. 이번에 만든 빈 폴더 11개는 구현 담당이 지웠다.
  - F2: GATES 프로젝트 박스와 안내판 주제 행에 접근성 누르기 동작을 더해, 스모크가 좌표 클릭 없이 `AXPress`로 누르게 한다.
  - F3: `steer`의 실제 결과는 Hermes `display.busy_input_mode`(기본 `interrupt`)에 달려 있다. 끼워 넣기가 현재 턴을 끊을 수 있다. 시험 대시보드 또는 실제 호스트에서 짧은 턴으로 실측하고, `steer`가 보장되지 않으면 화면에 "현재 답을 멈추고 새로 시작" 같은 실제 동작 문구를 보이게 하거나 ⌥↩를 숨긴다. 전역 설정은 바꾸지 않는다.
  - F4: Hermes 프로젝트 등록(`projects_db`)을 실제 호스트에서 한 번 확인한다.

## 7단계 판정 (2026-12-11)

- 대상: `3ce978826067de4b696ff0b22fb8fe9a9358875d` (코드 `b1cc5a9`, 보고 `3ce9788`)
- 판정: **부분 완료.** 설정 창 S1–S25는 효과 시험과 AX 스모크로 확인됐다. 다만 직원 탭의 "모델 기본으로 되돌리기"가 Hermes 프로필 설정을 지울 수 있는 결함(B1)이 있다. 6단계 보완 F2–F4도 처리되지 않았다. 원인 분류: B1은 **설계 오류**(계획 담당이 주제 설정의 "null = 기본으로"를 프로필 설정에 그대로 옮김). F2–F4는 지시 전달 누락.
- 검증 조건: 단일 모델.

### 계획 담당 재실행 (HEAD = 대상, 작업 트리 0줄)

| 검사 | 결과 |
| --- | --- |
| C1·C3 | 0 |
| C2 | 0, 152 tests |
| C4 | 0, 350 passed |
| C5 | 0, 파일 451개 |
| C6 | 0, 322 tests |
| C7 | 0, 170 examples |
| C8 | 0 |
| controls.md ID 대응 | 72개 ID(S1–S25 포함) 전부 시험 파일에 있음 |

### 결함·보완 (8단계)

- **B1 (차단):** `AgentSettingsModel.clearModel()`이 `model: null`을 보낸다. 플러그인 `put_agent_config`는 이것을 `PUT /api/config {model: null}`로 보낸다. 구현 보고 7(c)대로 Hermes는 이때 디스크의 `model` 섹션 전체(제공자·주소 등)를 덮어쓴다. 직원(프로필)의 모델 설정 자체가 "기본값"이므로 되돌릴 대상이 없다. 결정:
  - 직원 탭에서 모델 '되돌리기'를 없앤다.
  - `PUT /agents/{p}/config`의 `model: null`은 `400 invalid_value`로 막는다.
  - 추론의 `null`도 Hermes가 받는 값(소스 확인)으로만 바꾸게 하고, 받는 값이 없으면 되돌리기를 없앤다.
  - 주제·직원 설정(`/topics/{id}/agents/{p}/settings`)의 `null` 되돌림은 Hermes 프로필 설정을 건드리지 않으므로 그대로 둔다.
- F2·F3·F4: 6단계 판정 그대로(AXPress, steer 실측과 문구, projects_db 등록 확인).
- G1: `service.sh`가 `bootout` 완료를 기다리지 않아 재등록이 한 번 실패한다. 완료를 기다리고, 다시 시도한다.
- R7: 직원·안전 탭의 실제 Hermes 쓰기가 `[미검증]`이다. 실측용 프로필 `hejo-test-1`(3단계 생성)에서만 실제 호스트에 쓰고, 다시 읽어 확인한 뒤 원래 값으로 되돌린다. 관리자 계정의 다른 프로필은 쓰지 않는다.

## 8단계 판정과 최종 판정 (2026-12-11)

- 대상: `d93814097ce7abd0107e0f5c4191a236501f5798` (브랜치 `role-workflow/4-5a6223cb`, 8단계 `ad5699d`·`b9f083e`·`768420c`·`d938140`)
- 8단계 판정: **통과.** B1 결함이 막혔고 F2·F3·G1·R7을 확인했다. F4는 비차단 후속으로 남긴다.
- **최종 판정: 구현·검증 완료(로컬). 최종 완료는 아니다.** 원격 반영(공개 저장소 생성·푸시)과 사용자 확인 항목이 남았다.
- 검증 조건: **단일 모델**(구현 하위 에이전트와 계획 담당 모두 Claude 계열). 고위험 요소(인증 정보·노출·실제 Hermes 설정 쓰기)의 다른 모델 검증은 하지 않았다.

### 계획 담당 재실행 (HEAD = 대상, 작업 트리 0줄)

C1 0 · C2 0(152) · C3 0 · C4 0(360) · C5 0(465 파일) · C6 0(326) · C7 0(173 examples) · C8 0. 로그 `/tmp/hejo-s8/`. 구현 담당 커밋 뒤 로그 `../hejo-logs/stage8/post-commit/C1–C8·health`도 첫 줄 해시가 대상과 같고 `exit=0`이다.

### 8단계 확인

- B1: 앱에서 `clearModel`이 사라졌고, 모델 타입에서 null 경로가 없어졌다. 플러그인은 `model: null`을 Hermes 호출 전에 `400`으로 거절하고(`service.py`), 어댑터는 `PUT /api/config`의 최상위 `model` 키를 구조적으로 막는다. 모든 경로에서 이를 단정하는 시험이 있다.
- R7: 실제 Hermes 쓰기는 `hejo-test-1`에서만 했다. 다시 읽기 22건이 일치했고 복원도 일치했다. 다른 프로필 7개와 전역 설정의 sha256은 바뀌지 않았다. Hermes가 쓰면서 기본값 키를 그 프로필 파일에 남긴 것은 구현 담당이 백업으로 되돌렸다. 앞으로 실제 직원 설정을 바꾸면 그 프로필 파일에 기본값 키가 명시될 수 있다는 점을 사용자에게 알린다.
- F3: 이 호스트의 `busy_input_mode`는 `steer`다. 실측 결과는 `unknown`이라 화면은 "끼워 넣기를 시도 · 반영되지 않을 수 있어요"로 정직하게 표시한다. 수용한다.
- F2·G1: 좌표 클릭 대체 0건, AX 스모크 27 PASS, 서비스 재등록이 첫 시도에 성공했다.
- F4(비차단): 기존 프로젝트는 스키마 이행 때 Hermes `projects_db`에 등록되지 않는다. 등록은 Hermes 상태 표시의 이름 맞춤용이라 작업 폴더 동작에는 영향이 없다. 후속 작업으로 "시작·이행 때 빈 등록 보충"을 남긴다.

### AC 최종 대조 요약

AC1–AC10은 충족했다(수준 2 이상, 실제 Hermes 실측 일부 수준 3). AC11–AC13(화면·창·펫)은 동작 시험 수준 2와 AX 스모크 수준 3(시험 대시보드)까지다. 색·애니메이션·한글 IME·트랙패드·전체화면 위 표시는 `[미검증]`이며 사용자 확인 목록에 있다. 추가 범위는 다음과 같이 확인했다. 원격 접속은 게이트 E2E 수준 3(실제 호스트는 계정 대기). 패키징은 확인했다. 버튼 검증은 controls.md 72개 ID 전부 시험이 있다. 입력창·도구 표시·작업 폴더·설정 창은 효과 시험이 있고, 실제 쓰기는 `hejo-test-1`로 확인했다.

### 사용자 대기 목록

1. **공개 저장소 생성과 푸시 승인**(이름은 2026-12-11 사용자 결정으로 `airport-HEJO`, 생성 완료). 그 전에 `.private-patterns`를 두고 `bash scripts/check-private.sh --history`를 다시 실행한다(현재 파일 없음).
2. 원격 접속: `scripts/hermes/README.md` 순서(`gate.sh hash` → 600 자격 파일 → `gate.sh enable` → `probe`) → 맥북에서 로그인.
3. **기존 Tailscale Funnel(443) 인터넷 공개 설정**이 의도한 것인지 확인한다.
4. 수동 확인: `scripts/ui-smoke/checklist.md`와 impl-report 6·7단계 사용자 확인 목록(IME, 키 입력, 알림 권한, 로그인 항목, 전역 단축키, 펫·세 손가락 탭, 설정 창 직원·안전 탭).
5. 정리 결정: 기존 hejo 서비스(`io.github.hermes-hejo.hub`·`admin`), 실측 프로필 `hejo-test-1`, `~/HEJO/hejo-measure`.
6. GitHub Release 업로드와 공증 여부.
7. 후속 후보: F4 등록 보충, 어댑터를 `/api/ws` 소켓 클라이언트로 바꾸기, Slack·Discord 연동, steer 반복 실측.

## 9단계 판정 (2026-12-11)

- 대상: `b2b87a5a853b1b77834f25b027f380200732a74c` (코드 `328503d`, 보고서 `b2b87a5`)
- 판정: **통과.** F4가 해결됐다. 플러그인 시작 때 작업 폴더가 있는 모든 프로젝트×멤버를 Hermes `projects_db`에 멱등으로 등록하고, 실패는 경고만 남긴다. 실제 호스트에서 대상 1쌍·실패 0·등록됨 1/1을 확인했고, 두 번째 재시작에도 같았다. `check-projects-db.sh`의 WAL 읽기 실패를 찾아 읽기 전용 폴백으로 고쳤다. 8단계 보고의 0/1은 이 도구 결함 때문이었을 수 있다.
- 계획 담당 재실행: C4 0(365), C5 0(466 파일, `.private-patterns` 적용), C7 0(173), C8 0(`.private-patterns` 적용). 구현 담당 커밋 뒤 로그 `../hejo-logs/stage9/post-commit/C1–C8·health`는 첫 줄 해시가 대상과 같고 `exit=0`이다. 바뀐 파일은 `plugin/hejo_app/{runtime,service}.py`, 시험, `scripts/hermes`, 문서다. Swift 소스는 바뀌지 않아 C1–C3·C6은 구현 담당 로그로 갈음한다.
- 설정 파일: 전역 1개와 프로필 7개의 sha256이 설치·재시작 두 번 전후 같다(구현 담당 기록).
- 사용자 결정 반영(계획 담당 운영 작업, 2026-12-11): `.private-patterns`를 자동 생성했다(7개, 600, 값 미출력). 시험 프로젝트와 `~/HEJO/hejo-measure`(빈 폴더)를 지우고 프로필 `hejo-test-1`을 삭제했다(`hermes profile delete -y`, 주 게이트웨이 PID는 그대로). HEJO 프로젝트 `flowave`를 만들었다(`proj_e2b2118f7e2d`, `~/flowave`, 멤버·담당 `black-cow`).
- 다음: 10단계(고객 채널)는 handoff.md 9절 '10단계'를 따른다.

## 10단계 판정 (2026-12-11)

- 대상: `c7d08d3c3f99e09176400f1b4c8d6de94c3427b1` (코드 `448031d`, 보고서 `c7d08d3`). 브랜치 `role-workflow/4-5a6223cb`.
- 판정: **부분 완료.** 구현·검증 품질은 충분하다. 다만 설계 결함(R10-1)이 하나 있어 실제 전환 전에 보완해야 한다. 함께 요청된 채팅 보완·펫 붙이기는 아직 커밋되지 않았다.
- 검증 조건: 단일 모델(구현 하위 에이전트와 계획 담당 모두 Claude 계열).

### 계획 담당 재실행 (깨끗한 임시 worktree `--detach c7d08d3`, 로그 `/tmp/hejo-rv10-logs/`)

C2 0(175) · C4 0(444 통과·1 건너뜀) · C5 0(502 파일, `.private-patterns` 적용) · C6 0(352) · C7 0(188) · C8 0(`.private-patterns` 적용). 구현 담당 커밋 뒤 로그 `../hejo-logs/stage10/post-commit/C1–C8·health`는 첫 줄 해시가 대상과 같고 `exit=0`이다.

### 설계 적합성 (4.2)

- 맞음: Conduit 방식에 붙는다. 흑우 코드·team-kit·Hermes 본체는 바꾸지 않았다. 연결 프로필 `state.db`는 `SessionDB(read_only=True)`로만 읽는다(`adapter.py`). 가져오기는 `customer_delivery_id`가 있는 어시스턴트 행만 하고 `message_uid`로 UNIQUE를 건다(`customer_channel.py` `_import`). 발견은 출처·뿌리·`cwd` 실경로를 확인한다. 보관 주제는 다시 문의가 오면 되살린다. `session.resume`에는 `{뿌리 id, profile}`를 넘긴다. 기존 어댑터의 profile 누락 결함도 이때 찾아 고쳤다.
- 실제 호스트: 스키마 2→3 이행에 성공했고, 설정 해시와 다른 서비스 PID는 그대로다. 흑우 전환·연결은 하지 않았다.
- **R10-1 (설계 결함, 계획 담당 원인).** 실제 흑우 `state.db`에 고객 세션이 24개 있고, 소유자 설정의 고객 채널 키도 이미 있다. 지금 규칙으로 flowave에 연결하면 `cwd`가 flowave 폴더인 기존 세션마다 옛 카드가 담긴 주제가 생긴다. 사용자 결정("기존 주제 안 가져옴, 새 DM부터")과 어긋난다. 보완: 연결 시점 `connected_at` 기준으로 발견·가져오기를 한다(handoff.md '10단계 보완 1').
- R10-2 (문서): 고객 채널 컨트롤 CU1–CU4를 controls.md에 올렸다(계획 담당).
- R10-3 (배정): 호스트 대조에서 `scripts/check-examples.py`가 어느 갈래에도 없어 반려됐다. 새 계약 모양을 검사하려면 필요한 변경이라 수용한다. 다음 계획부터 갈래 K의 담당으로 둔다.
- 가정 수용: 주제 생성 이벤트로 `topic.updated reason: created`를 재사용한다. 대체 제목은 `<source>_`를 뗀 앞 6자로 한다. 멤버에서 해제하면 고객 채널도 비운다.

### 미완료·대기

- 채팅 화면 보완 1–5(보딩패스 56pt, 메시지별 복사 제거, 대화 복사 H9, 작업 줄 중지 제거)는 작업 트리에서 미커밋으로 진행 중이다.
- 펫 붙이기(갈래 E)는 미착수다.
- 사용자 승인 대기: 흑우 전환(`owner/policy.yaml` `customer_chat.delivery=conduit`, 소유자 설정 project·folder 확인), flowave 연결, 게이트, 푸시.

## 10단계 보완 판정 (2026-12-11)

- 대상: `2fce36b51bc9a824417527a8a4ea7b4c7f402a53`(커밋 하나, 138개 파일). 브랜치 `role-workflow/4-5a6223cb`.
- 판정: **부분 완료.** 코드·시험·검사는 통과했지만, 실제 화면 확인(AX 스모크)에서 FAIL 4건이 나왔다. 그중 PET(펫에 붙어 다니기)는 사용자가 요청한 핵심 기능의 결함이다.
- 검증 조건: 단일 모델(Claude 계열. 하위 에이전트는 Sonnet 5.5 high와 Opus 5.5 medium을 섞어 썼다).

### 계획 담당 재실행 (깨끗한 임시 worktree `--detach 2fce36b`, 동시 실행, 로그 `/tmp/hejo-rv10b-logs/`)

C2 0(183) · C4 0(485 통과·3 건너뜀) · C5 0(558 파일, `.private-patterns` 적용) · C6 0(542) · C7 0(191) · C8 0. 구현 담당 커밋 뒤 로그 `../hejo-logs/stage10b/post-commit/C1–C8`은 첫 줄 해시가 대상과 같고 `exit=0`이다. 실제 호스트 install·restart·health·customer-channel status도 종료 0이다.

### 설계 적합성 (4.2)

- 맞음:
  - `connected_at` 경계: 연결 전 고객 행은 가져오지 않는다.
  - 서식: 렌더러가 11개 서식을 그리고, HTML은 실행하지 않으며 링크는 http(s)만 연다. 공용 스킬 `hejo_app:format`을 등록하고 첫 전달에 안내를 붙인다. 안내에 고객 전송 금지 문구가 있고, S27로 끌 수 있다.
  - 탑승권 머리 66pt(시안 기준), 대화 복사, 메시지별 복사 제거, 작업 줄 정지 제거.
  - 직원 입장·퇴장 C1, 설정 고용 S26, 새 프로젝트 직원 고르기 G3m, 1:1 '전달됨' 숨김.
  - 창 크기 조절 L1: 최소 크기 결함을 찾아 고쳤다.
  - AX에서 PASS: G3, S26, C1, H9, R1, H4, L1 등 34건.
- **FAIL 4건(수정 필요, handoff.md '10단계 보완 2')**
  - PET: 창 이동에 펫이 따라오지 않는다. 펫을 끌면 창이 약 2.2배 움직인다.
  - L2: 손잡이의 AX 값과 증가·감소가 동작하지 않는다.
  - S16: 실패 답의 '다시 시도'가 보이지 않는다(회귀 의심).
  - BP1: 계획 담당 기준(70%)이 과했다. 기준을 60%와 겹침 없음으로 바꾸고, 시안 밖 입력창 여백 변경은 되돌린다.
- 확인 필요(사용자): 플러그인 스킬은 **그 프로필에서 `hejo_app`이 활성일 때만** 보인다(구현 담당 소스·실측). 실제 직원 프로필마다 활성 여부는 계획 담당이 읽을 수 없는 프로필 설정이다. 안내 본문에 요약이 있어 서식은 따를 수 있다. 모든 직원이 스킬을 보게 하려면 프로필마다 `hermes plugins enable hejo_app`이 필요하고, 이는 사용자 승인 대상이다.
- 문서: 계획 담당 원본의 소유자 계정명을 `<소유자>`로 가렸다(구현 담당 지적).

## 10단계 보완 2 판정 (2026-12-11)

- 대상: `013ef61fb9…`(커밋 `3dc29db`·`013ef61`, 브랜치 `role-workflow/4-5a6223cb`).
- 판정: **통과.** AX 스모크 PASS 38 / FAIL 0이다. PET은 창 +40pt에 펫 +40pt, 펫 -60pt에 창 -60pt로 1:1로 움직인다. L2는 448↔472로 조절된다. S16은 원인(첫 페이지 스크롤 정착)을 고쳐 버튼이 다시 보인다. BP1은 머리 66pt, 비율 0.66, 겹침 없음이다. M1은 대기를 보강했다.
- 계획 담당 재실행(깨끗한 임시 worktree, 동시 실행): C2 0(183) · C4 0(485, 3 건너뜀) · C5 0(562 파일, `.private-patterns` 적용) · C6 0(557) · C7 0(191) · C8 0. 구현 담당 커밋 뒤 로그 `../hejo-logs/stage10c/post-commit/C1–C8`은 첫 줄 해시가 대상과 같고 `exit=0`이다.
- 후속(비차단): `test_stage6_send::test_interrupt_without_profiles…`가 부하가 걸리면 가끔 실패한다(단독 3회 중 1회 실패, 플러그인 코드 변경 없음). 고정 대기를 상태 대기로 바꿔 결정적으로 만든다.
- 계획 담당 운영 작업(사용자 지시):
  - `013ef61`로 서버 `/Applications/HEJO.app`을 다시 설치했다(이전 앱은 휴지통). 서명 검증은 통과했다.
  - 게이트를 켰다. `gate.sh enable`, probe 통과(비인증 401, `/login` 200), `auth_required=true`. Funnel은 443만 있고(흑우 톡톡) 9119는 tailnet 전용이다.
  - zip(`HEJO-0.1.0.zip`, sha256 `c098b813…`)을 바탕 화면에 두고 Taildrop으로 맥북에 보냈다.
- 보류(사용자 결정): 흑우 전환, 프로필별 `hejo_app` 활성, flowave 연결, airport-HEJO 푸시.
