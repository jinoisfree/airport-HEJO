# 모델 목록에서 Claude가 사라지는 문제 · 구현 기록

기준 `d60c05dbb48e177ca31b18ae0e7b69ec56470397`(`hejo/webapp`) · 진행 방식 병렬개발 · 검증은 구현에 참여한 대화의 자체 점검이다(독립 검토 아님).

## 변경

| 갈래 | 파일 | 내용 |
| --- | --- | --- |
| 계약(공유) | `docs/api-contract.md` | 1.4절 **모델 목록**: 구독 판정 근거를 현재 값·과거 값·복수 계정 세 모양으로. 6절 **모델**: 현재 제공자 모델은 판정과 무관하게 추천. 별도 `contract:` 커밋 |
| PLUGIN | `plugin/hejo_app/adapter.py` | `_subscription_route`가 세 모양 중 정확히 하나만 근거로 인정. 창 검사를 `_valid_windows`로 뽑아 세 곳이 함께 쓴다 |
| PLUGIN | `plugin/tests/test_hermes_gateway.py` | 양성 8건, 음성 매개변수, `is_current`인 API 키 제공자 시험 추가. 옛 규칙의 과거 값 음성 사례 1건을 양성으로 옮김 |
| APP | `Terminal/Logic/ModelCatalog.swift` | 후보 조건에 `provider == current?.provider` 추가, 타입 설명 갱신 |
| APP | `Settings/Model/AgentModelChoice.swift` | 주석 한 줄 |
| APP | `ModelCatalogTests.swift`, `ModelChoiceTests.swift`, `ComposerPickerTests.swift` | 우선순위 표 네 칸과 경계 사례 추가 |

옛 규칙(현재 제공자도 거짓이면 숨김)을 고정하던 기존 시험은 새 규칙에 맞게 고쳤다.

- `ModelCatalogTests`: `subscriptionOnly`·`mixedProvidersReordered`·`noEligibleModels` 세 건을 새 이름과 기대값으로 바꿨다(계획에 있던 것).
- `ModelChoiceTests.hiddenContextSuffix`: 거짓인 직원별 제공자가 현재일 때 `outside`가 아니라 선택된 줄이 된다(계획에 없던 것).
- `ComposerPickerTests.subscriptionRecoversOnReopenKeepingOriginalID`·`filteredSearchAndCycle`: 숨었다가 회복되는 쪽을 현재 제공자에서 다른 제공자(Codex)로 옮겼다(계획에 없던 것). 현재 제공자는 이제 숨지 않으므로 같은 제공자의 숨김·회복은 앱에서 더 관측되지 않는다. 플러그인 쪽 회복 시험은 그대로 있다.

담당 파일 밖 변경은 없다(`git status`로 확인). 작업 트리에 보이는 다른 작업 문서 폴더 둘은 이 작업의 것이 아니어서 손대지 않았다.

## 검증 (통합 담당이 직접 실행, 증거 수준 2)

| 명령 | 종료 | 결과 |
| --- | --- | --- |
| `cd plugin && uv run pytest -q` | 0 | 5388 통과, 66 건너뜀 |
| `cd apps/macos/HejoCore && swift test` | 0 | 397개 통과 |
| `cd apps/macos/HejoApp && swift test --no-parallel` | 0 | 2113개 통과 |
| `bash scripts/check-private.sh` | 0 | 통과 |
| `python3 -I scripts/check-examples.py` | 0 | 예시 420개 확인 |

PLUGIN 하위 에이전트의 전체 실행에서는 `tests/test_vault_staff_tool.py::test_missing_listener_consumes_proof_without_waiting_for_decision[capacity]`가 한 번 실패했다고 보고됐다. 이번 변경과 무관한 파일이고 그 에이전트의 재실행 3번과 통합 담당의 전체 실행에서는 통과했다. 원인은 확인하지 않았다.

## 확인하지 못한 것

- 이 호스트의 실제 Hermes `model.options` 응답(접근 금지 범위). 실제 화면에서 Claude 구역이 보이는지는 앱과 플러그인을 설치한 뒤 사용자가 확인해야 한다.
- 남는 한계: 사용량 정보가 전혀 없는 제공자는 직원의 현재 제공자가 아니면 계속 숨는다.
