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
