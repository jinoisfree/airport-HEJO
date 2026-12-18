# 계획 검토 처분

- 대상: [handoff.md](handoff.md) 첫 계획 (planHash `0a2d5ec969fa4ac5831acbeb5944d5bcbcdad2133f1c4059fb80af2b5507e0fe`)
- 판정: BLOCKED (차단 2, 권고 1)
- 처분일: 2026-12-14

| 지적 | 처분 | 이유와 반영 |
|---|---|---|
| R1 (차단) 직원 기본값 사본의 원본·수명·갱신 조건 없음 | 수용 | `[확인]` `TerminalModel.composerTargetChanged`는 같은 `composerKey`이면 다시 읽지 않고(`TerminalModel.swift:935-953`), `reloadComposerModels`는 `composer.models`만 바꾼다(`:956-965`). 직원 기본 설정은 계약 6절에서 주제 설정과 따로 바뀌는 원본이고, 바뀌었다는 서버 이벤트는 계약에 없다. 그래서 새 AC-11을 두었다. 원본은 `GET /agents/{profile}/config`이고, 사본은 입력창 대상 수명과 팝오버 수명 두 곳이다. 갱신은 대상 변경, 선택 창 열기, 앱 안 알림 `.hejoAgentConfigDidChange` 세 경로다. 알림은 설정 창 `AgentSettingsModel`의 저장 성공 때 보내고, 받는 쪽은 `TerminalModel`의 기존 `settingsCenter`다. 응답은 같은 `composerKey`·직원일 때만 반영해 다른 직원 응답을 격리한다. 주제별 지정값이 계속 우선이다. 받는 쪽 시험 ①~⑥과 보내는 쪽 시험을 8절에 더했다. 알림 이름은 NAME 갈래의 새 파일로 고정했다(4절). SETUI 담당 파일에 `AgentSettingsModel.swift`·`SettingsEffectTests.swift`를 더했다. 계약 변경 없음(앱 안 알림이다) |
| R2 (차단) 개발실 추론 단계 선택 상자가 풀네임 대상에서 빠짐 | 수용 | `[확인]` `StudioDevelopmentView.swift:122-125`가 `Text($0)`로 원래 값을 보인다. AC-9에 `추론 단계`를 넣었다. 글자는 `ReasoningName.display`이고 태그와 보내는 값은 원래 문자열이다. 순수 함수 `StudioOptionLabel`과 새 시험 `AppT:Studio/Development/StudioOptionLabelTests.swift`를 두고 5절 경로 판정에 반영했다 |
| R3 (권고) AC-4 시험 사례가 변환을 드러내지 못함 | 수용 | `model-example-1`은 변환 전후가 같다. 목록 밖 제공자의 `claude-sonnet-5-5`로 `현재: Sonnet 5.5`, 입력창 칩 `Sonnet 5.5`, 설정 선택 상자 `현재: Sonnet 5.5`를 확인하는 사례를 8절 AC-4에 필수로 넣었다 |

## 2차 검토

- 대상: 보완한 [handoff.md](handoff.md) (planHash `f57a6ba62deb7f7c3f3fba39ee93e3917ef49ec9d8d78fc9cc406549c8407260`, scope `within`)
- 판정: APPROVED, 지적 없음
- 처분: 계획을 바꾸지 않고 그대로 구현에 넘긴다.

## 후속 작업 81fa1ea5-d92c-42cf-8a6e-9b68d2ebb692 · 1차 검토

기준 커밋 `462529433df752f971e4afc56d0b1d5793a375be`에서 받은 계획 `3101c309d0f93b975089a499acc775680152f3d8350b9aed93cf7b061f0ed318`의 판정은 BLOCKED다. 이전 작업의 승인·검증 기록은 보존한다.

- **P1 수용.** [계약 1.4절과 모델 목록](../../api-contract.md), 플러그인 `adapter.py:list_models`와 `service.py`, 앱 `AgentModels.swift`에는 구독 포함 여부가 없다. Hermes `inventory.py:_apply_usage`의 사용량 창은 계정 단위다. 과거 값, 여러 계정, 주문형 조회도 구분해야 한다. `model_picker_usage.py`의 전 모델 포함 설명은 `_attach_nous_plan_usage`의 적용 범위를 다른 제공자까지 넓힐 근거가 아니다. 사용자가 확인한 목록과 계정 신호 기반 계약 확장의 한계를 제시했다. 기준 확정 전 구현을 시작하지 않는다.
- **R1 수용.** 이 폴더에서 후속 검토를 이어 쓴다. 별도 작업 폴더를 만들지 않는다. 이전 인계서의 제공자 이름에 의존한 구독 가정과 다른 제공자 버전 대입은 후속 계획에서 폐기한다.
- **R2 수용.** 최종 보고에 `[1m]`은 최대 100만 토큰 문맥을 뜻하며 결제 방식은 나타내지 않는다고 설명한다. 표시만 숨기고 전송값은 보존한다.
- **R3 일부 수용.** 로고는 사용자가 후속으로 명시했다. 설치된 Paseo의 단색 아이콘을 시각 참고로만 사용한다. 외부 구현과 권리가 불명확한 상표 파일을 복제하지 않는다. 기존 SwiftUI 도형을 직접 그리는 범위에서 개선하며, 재배포 근거가 없는 원본 로고가 필요하면 기존 기호를 유지하고 차이를 보고한다.
- **R4 수용.** 표시 변경은 일반 위험이다. 빈 추천은 선택과 순환만 제한하고 현재 설정과 대화는 보존한다. 변경 커밋을 역순으로 되돌리며 계약을 확장한 경우 앱, 플러그인, 계약 순으로 복구한다. 인증·저장 구조 변경은 별도 위험 재평가 대상이다.
- **R5 수용.** 아래는 예정 시험이며 아직 실행하지 않았다. 각 갈래에 “담당 파일은 Write/Edit로만 수정한다. 셸로 파일을 고치지 않는다”를 명시한다.

| 조건 | 시험 파일 | 예정 사례 |
| --- | --- | --- |
| AC1 추천 | ModelCatalogTests.swift | subscriptionOnly, mixedProvidersReordered, noEligibleModels |
| AC2 표시와 원본 보존 | ModelCatalogTests.swift | aliasWithoutGuessedVersion, variantKeepsCurrentID, numericVersionOrder |
| AC3 선택 경로 | ComposerPickerTests.swift, ModelChoiceTests.swift | filteredSearchAndCycle, outsideCurrentPreserved, hiddenContextSuffix |
| AC4 기호 | ProviderGlyphTests.swift | providerGlyphBounds 및 밝고 어두운 배경에서 입력창과 목록 확인 |

### P1 결정과 보완 계획

사용자가 구독 로그인 경로 자동 추천과 `GET /models` 확장을 승인했다. API 키와 미확인 경로는 숨긴다. 구독 안의 모델별 추가 요금은 판정하지 않는다. 추천 목록에만 적용하며 인증, 권한, 실행 경로, 저장 형식은 바꾸지 않는다. 일반 위험, 대역 통합 증거 수준 2로 검증한다.

1. 계약 1.4절의 직원별 `model.options`와 `GET /models` 및 두 예시를 계약 전용 커밋으로 먼저 갱신한다. 모델 항목의 선택적 불리언 `subscription_route`는 참만 추천한다. 거짓·누락·null은 제외한다. 이전 앱은 알 수 없는 필드를 무시한다.
2. 판정은 플러그인 어댑터 한 곳에서 한다. Hermes의 기본 제공자 `openai-codex`와 `anthropic`에 한해 인증이 참이고 사용자 정의가 아니며 유효한 현재 `usage.windows`가 있어야 한다. 유한한 숫자 `used_percent`가 필요하며 0도 유효하다. API 키 인증 표시, 충돌, 과거 값, 복수 계정, 주문형 표시만 있는 경우와 잘못된 응답은 제외한다. 다른 제공자의 사용량을 가져오지 않는다. Hermes의 `inventory.py:_apply_usage`, `agent/account_usage_cache.py`, `agent/allowance/anthropic.py`, `agent/account_usage.py`에서 기본 경로와 연결된 사용량 생성 조건을 확인했다. 내부 모듈은 호출하지 않는다. 이 값은 조회 시점의 추천 근거이며 결제 보증이 아니다.
3. 원본 목록과 현재 선택은 보존한다. 앱에서 추천 후보를 먼저 걸러 검색·이전 모델·순환·직원 설정에 공유한다. 처음 캐시가 비거나 서버가 구버전이면 이유와 새로고침 방법을 안내한다. 목록을 다시 불러와 신호가 생기면 복구한다. 개인별 사용량 수치나 인증 자료는 앱으로 보내거나 저장하지 않는다.
4. AC1에 `test_hermes_gateway.py`의 구독·키·미확인·혼합·과거·복수 계정 판정, `test_stage7_settings.py`의 응답 전달, `ModelRouteTests.swift`의 구버전 및 참·거짓 디코딩과 설정 전달 시험을 추가한다. 두 경로의 양성 예와 같은 제공자의 신호 소실·복구를 함께 검증한다. 판정기를 우회해 모든 항목을 숨기는 결과는 실패다.
