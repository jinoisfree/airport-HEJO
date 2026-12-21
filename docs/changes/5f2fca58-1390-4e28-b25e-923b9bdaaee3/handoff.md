# 모델 목록에서 Claude가 사라지는 문제 · 계획

## 0. 기준

- base_commit `d60c05dbb48e177ca31b18ae0e7b69ec56470397` (작업 폴더의 현재 브랜치 `hejo/webapp`, 원격 추적 없음. 같은 커밋이 `origin/main`의 끝이다)
- 기준 정정(계획 검증 P1): 처음 계획은 대화 시작 때의 `hejo/v1` `09c799a`를 기준으로 썼으나 그 사이 작업 폴더의 checkout이 바뀌었다. 새 기준에서 다시 대조했다. `adapter._subscription_route`와 `list_models`의 판정 부분, 앱의 다섯 담당 파일은 두 기준에서 내용이 같고(`git diff --stat 09c799a d60c05d`에 앱 파일 없음, `adapter.py`의 차이는 다른 기능), `test_hermes_gateway.py`의 차이는 무관한 시험 1건 추가다. 계약 문구도 같고 위치만 옮겨졌다(1.4절 **모델 목록**, 6절 **모델**). `subscription_route`의 소비처는 플러그인 `adapter`·`runner`·`service`와 앱 `HejoCore`·`HejoApp`뿐이다(웹 화면 쪽 소비처 없음).
- 작성일 2026-12-21 · 상태: 사용자 승인(표시 규칙 선택, API 키 예외 우선순위) · 진행 방식: 병렬개발
- 위험도: 일반(되돌릴 수 있는 계약 변경, 추천 표시만 바뀜. 인증·권한·실행 경로·저장 형식 무변경) · 필요한 증거 수준: 2(대역 통합)

## 1. 공식 문서

- 계약 원본 [docs/api-contract.md](../../api-contract.md) 1.4절 **모델 목록**, 6절 **모델**(`GET /models`)
- 앞선 결정 [24643271 plan-review.md](../24643271-f9c2-40f8-b610-ce3082ccc25b/plan-review.md) "P1 결정과 보완 계획" (이번 변경이 그 2·3번을 일부 대체한다)

## 2. 문제와 원인

설정 창 직원 탭과 입력창의 모델 목록에 Codex(GPT) 모델만 보이고 Claude가 통째로 빠진다. 직원의 현재 모델은 Claude(Sonnet)인데 고를 수 없는 `현재: Sonnet` 줄로만 남는다.

- `[확인]` 앱은 `subscription_route`가 참인 모델만 남긴다(`apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/ModelCatalog.swift:117`).
- `[확인]` 플러그인은 제공자 단위로 판정하며 지금 `usage.windows`에 숫자가 있을 때만 참이다(`plugin/hejo_app/adapter.py:44`). 과거 값(`last_known`)과 복수 계정(`accounts`)은 거짓으로 본다.
- `[확인]` Hermes(`hermes_cli/inventory.py:_apply_usage`, 조사 시점 `bfc3c81caa`)는 구독 로그인 상태에서도 아래 경우 `usage.windows`를 주지 않는다.
  - 사용량 새로고침이 실패하거나 제한되면 `{"windows": [], "last_known": {windows, as_of, expires_at, reason, retry_at}}`.
  - 자격 증명 풀에 계정이 둘 이상이면 `{"accounts": [{id, label, windows, state, resets_at}]}`. `anthropic`은 지금 쓰는 계정만 수치를 읽고 나머지는 `state: "unknown"`, `windows: []`다.
  - 캐시가 비었거나 오래됐으면 `usage` 자체가 없다.
- `[미확인]` 이 호스트의 실제 `model.options` 응답은 접근 금지 범위라 보지 못했다. 위 세 경우 중 무엇인지, 또는 API 키 로그인인지는 확정하지 못했다.
- 정정: 앞선 답에서 현재 모델 ID가 별칭 `sonnet`이라 직원별 제공자일 가능성이 높다고 했으나, Hermes는 `sonnet` 별칭을 기본 `anthropic` 제공자에도 쓴다(`hermes_cli/model_switch.py:150`). 그 추정의 근거는 약하다.

## 3. 요구와 수락 기준

사용자 결정(2026-12-21, 질문 도구): "둘 다 완화".

- **REQ-1** 직원이 지금 쓰는 제공자의 Claude·Codex 모델은 구독 판정과 무관하게 목록에 보인다. 그 제공자가 API 키 로그인이어도 보인다(사용자 결정 2, 이미 그 경로로 일하고 있으므로 같은 제공자 안의 모델 변경은 허용한다).
- **REQ-2** 구독 로그인 판정은 현재 사용량 창 외에 과거 값과 복수 계정의 확인된 계정도 근거로 인정한다. API 키 로그인과 근거 없는 경우는 판정이 거짓이며, 직원의 현재 제공자가 아니면 계속 숨긴다.

**우선순위(계획 검증 P2):** `subscription_route`가 거짓인 이유(API 키, 근거 부족)는 앱에서 구별되지 않고 구별할 필요도 없다. 현재 제공자 예외(REQ-1)가 거짓 판정보다 앞선다. 따라서 응답 모양은 불리언 하나 그대로 둔다.

| 제공자 | 판정 | 목록 |
| --- | --- | --- |
| 현재 제공자, 구독 확인 | 참 | 보임 |
| 현재 제공자, API 키 | 거짓 | 보임 |
| 현재 제공자, 근거 부족 | 거짓 | 보임 |
| 다른 제공자, 구독 확인 | 참 | 보임 |
| 다른 제공자, API 키 | 거짓 | 숨김 |
| 다른 제공자, 근거 부족 | 거짓 | 숨김 |

| ID | 종류 | 기준 |
| --- | --- | --- |
| AC-1 | 정상 | `anthropic`·`openai-codex` 제공자가 기존 전제(인증 참, 사용자 정의 아님, `auth_type`이 있으면 `oauth`·`oauth_external`)를 만족하고 `usage`가 `{"windows": [] 또는 없음, "last_known": {"windows": [유한한 숫자 used_percent …]}}`이면 그 제공자의 모든 모델이 `subscription_route: true`다. |
| AC-2 | 정상 | 같은 전제에서 `usage`가 `{"accounts": [...]}`이고 그중 하나 이상이 `state`가 `unavailable`이 아니며 `windows`에 유한한 숫자 `used_percent`만 든 비어 있지 않은 목록이면 참이다. 나머지 계정이 `unknown`·빈 창이어도 참이다. |
| AC-3 | 실패·경계 | 다음은 계속 거짓이다. 다른 제공자 slug, `authenticated`가 참이 아님, 사용자 정의, `auth_type`이 `api_key` 등, `usage` 없음·잘못된 형, `unavailable`, `on_demand`만 있음, `usage.provider`가 다른 제공자, 수치가 불리언·문자열·무한·NaN, 세 근거 모양이 섞임(`accounts`와 `last_known` 동시, 비어 있지 않은 `windows`와 `last_known` 또는 `accounts` 동시), `last_known`이 객체가 아니거나 창이 비었음, `accounts`가 빈 목록이거나 객체가 아닌 원소 포함, 모든 계정이 수치 없음, 수치 있는 계정이 `unavailable`뿐. 기존 현재 창 양성 사례는 그대로 참이다. 플러그인 판정은 Hermes의 `is_current`와 무관하다(현재 제공자가 API 키여도 판정은 거짓이고, 예외는 앱이 적용한다). |
| AC-4 | 정상 | 앱 목록 계산에서 현재 모델의 제공자 slug와 같은 제공자의 모델은 `subscriptionRoute`가 거짓이어도(API 키 로그인, 근거 부족 모두) 후보가 된다. 그 제공자가 Claude·Codex 계열이면 그 구역이 보이고(구역 제공자 선택 규칙 그대로 현재 제공자가 뽑힌다) 검색·이전 모델·⌘/ 순환·설정 창 선택 상자에 함께 나온다. 현재 모델이 목록에 있으면 체크된 줄이 되고 고를 수 없는 `현재:` 줄은 나오지 않는다. |
| AC-5 | 실패·경계 | 현재 제공자가 아닌 제공자의 거짓 모델은 계속 숨긴다(API 키 로그인 포함). 현재 제공자가 Claude 계열 API 키이고 Codex가 API 키면 Claude 구역만 보인다. 현재 모델이 없거나(`nil`) 두 계열 밖이면 예외가 없다. 보일 모델이 하나도 없으면 기존 안내(`구독 로그인을 확인할 수 있는 모델이 없습니다.`)와 다시 불러오기가 그대로 나온다. 현재 모델 ID가 목록에 없으면(별칭 등) 구역은 보이고 `현재:` 줄도 유지된다. |
| AC-6 | 정합 | 계약 1.4절·6절 문구가 위 규칙과 같고 `check-private.sh`·`check-examples.py`가 종료 0이다. |

앱으로 넘어가는 값은 여전히 불리언 하나다. 계정 사용량·식별자·라벨은 앱에 보내거나 저장하지 않는다.

## 4. 유지할 계약

`GET /models` 응답 모양, `subscription_route` 필드의 형과 누락·null 처리, 현재 선택 보존, 고른 뒤의 `PUT`·`setModel` 호출, 구역 제공자 선택 규칙, 최신·이전 분류, 표시 이름 규칙, Hermes 호출(`model.options {}` 한 번, 내부 모듈 호출 없음).

## 5. 책임과 흐름

판정은 지금처럼 플러그인 `adapter._subscription_route` 한 곳, 후보 거르기는 앱 `ModelCatalog.init(sources:current:)` 한 곳에서 한다. 새 계층·필드·설정은 만들지 않는다.

대안: 필터를 없애고 미확인 표시만 붙이는 안은 API 키 경로까지 고를 수 있게 되어 사용자가 기각했다. 앱 예외만 넣는 안은 다른 제공자로 옮길 때 문제가 남아 기각했다.

## 6. 기존 경로 판정

- `_subscription_route`: 유지하고 근거 모양을 넓힌다(교체·이중 경로 없음).
- `ModelCatalog`의 `eligible` 계산: 유지하고 조건 하나를 더한다.
- 기존 시험 중 옛 규칙을 고정한 사례는 새 규칙에 맞게 고친다: `test_subscription_route_rejects_ambiguous_signals`의 과거 값 사례, `ModelCatalogTests`의 `subscriptionOnly`·`mixedProvidersReordered`·`noEligibleModels`.

## 7. 변경 성격

의미 변경(추천 범위 확대). 되돌릴 때는 앱, 플러그인, 계약 커밋 순으로 revert한다.

## 8. 수락 시험

| AC | 시험 위치 | 사례 | 상태 |
| --- | --- | --- | --- |
| AC-1·2·3 | `plugin/tests/test_hermes_gateway.py` | 과거 값 양성(두 제공자), 복수 계정 양성(확인 계정 1 + unknown 1), AC-3 목록의 음성 매개변수, `is_current: true`인 `auth_type: api_key` 제공자도 거짓이고 응답 항목은 불리언 하나뿐임, 기존 양성·회복 시험 유지 | 명세만, 미실행 |
| AC-4·5 | `apps/macos/HejoApp/Tests/HejoAppTests/Terminal/ModelCatalogTests.swift` | 위 우선순위 표의 여섯 칸(현재·비현재 × 참·거짓. 거짓은 API 키와 근거 부족이 같은 입력이므로 한 사례로 두 칸을 덮고 시험 이름·주석에 밝힌다), 현재 제공자 거짓 모델이 보임(같은 slug의 참·거짓 혼재, 직원별 slug, 단독), 현재 Claude 거짓 + 비현재 Codex 거짓이면 Claude 구역만, 현재 `nil`·계열 밖이면 빈 목록, 별칭 현재는 구역 + `현재:` 줄 | 명세만, 미실행 |
| AC-4·5 | `apps/macos/HejoApp/Tests/HejoAppTests/Settings/ModelChoiceTests.swift`, `Terminal/ComposerPickerTests.swift` | 설정 창: 거짓뿐인 현재 제공자에서 `mode == .picker`와 선택 표시, 현재 없음이면 `.notice`. 입력창: 선택 창에 현재 제공자 구역이 나오고 고르면 `PUT` 한 번 | 명세만, 미실행 |
| AC-6 | `bash scripts/check-private.sh`, `python3 -I scripts/check-examples.py` | 종료 0 | 미실행 |

전체 회귀: `cd plugin && uv run pytest`, `cd apps/macos/HejoCore && swift test`, `cd apps/macos/HejoApp && swift test --no-parallel`(병렬 실행은 기준 커밋에서도 Studio 화면 시험이 간헐 실패한다는 기록이 24643271 impl-report에 있다). 시험은 임시 `HERMES_HOME`만 쓰고 임시 폴더는 시험 도구가 정리한다.

실물 확인: 이 호스트의 Hermes 응답은 시험에서 쓰지 않는다. 설치 뒤 사용자가 설정 창에서 Claude 구역이 보이는지 확인한다(증거 수준 4는 이번 완료 조건이 아니다).

## 9. 작업 범위와 갈래

병렬 갈래: 있음(2갈래, 동시에 시작, 선행 사슬 없음). 계약 문구는 이 대화가 먼저 `contract:` 커밋으로 고친다.

| 갈래 | 담당 파일 | 난이도 | 완료 조건 |
| --- | --- | --- | --- |
| PLUGIN | `plugin/hejo_app/adapter.py`, `plugin/tests/test_hermes_gateway.py` | 보통 | AC-1·2·3 시험 통과 |
| APP | `apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/ModelCatalog.swift`, `apps/macos/HejoApp/Sources/HejoApp/Settings/Model/AgentModelChoice.swift`, `apps/macos/HejoApp/Tests/HejoAppTests/Terminal/ModelCatalogTests.swift`, `apps/macos/HejoApp/Tests/HejoAppTests/Terminal/ComposerPickerTests.swift`, `apps/macos/HejoApp/Tests/HejoAppTests/Settings/ModelChoiceTests.swift` | 보통 | AC-4·5 시험 통과 |

공유 파일(이 대화만): `docs/api-contract.md`, 이 작업 문서 폴더.

금지 범위: Hermes 본체, `docs/api-examples/`(모양이 바뀌지 않아 고칠 것이 없다. 필요해지면 멈추고 보고), 확정 시안, 다른 플러그인, 실제 `~/.hermes`.

## 10. 가정과 한계

- `[가정]` Hermes의 `last_known`·`accounts` 수치는 OAuth 사용량 API로 읽은 값에서만 나온다(`agent/account_usage.py:_fetch_anthropic_account_usage`는 OAuth 토큰이 아니면 창 없는 결과를 돌려준다).
- 남는 한계: 사용량 정보가 전혀 없는(캐시 빔·오래됨) 제공자는 직원의 현재 제공자가 아니면 계속 숨는다. 재조회로 회복된다.
- 이 판정은 조회 시점의 추천 근거이며 모델별 추가 요금이나 실제 결제 방식을 보장하지 않는다(기존 한계 그대로).

## 11. 사용자 확인

2026-12-21 질문 도구로 두 가지를 승인받았다. (1) 계약 1.4절 변경을 포함한 "둘 다 완화". (2) 현재 제공자가 API 키 로그인이어도 그 제공자의 모델은 "보인다". 검토 기록은 [plan-review.md](plan-review.md).
