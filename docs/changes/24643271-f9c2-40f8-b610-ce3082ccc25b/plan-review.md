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
