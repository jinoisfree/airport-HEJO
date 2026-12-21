# 모델 목록에서 Claude가 사라지는 문제 · 계획 검토

## 1차 검토

- 대상: [handoff.md](handoff.md) 첫 판 (planHash `d52c493ab0a213d65d05a970861b38eddc56b85f5463abd0b2c42164805c3a1c`)
- 판정: BLOCKED, 차단 2건

| 지적 | 처분 | 이유와 보완 |
| --- | --- | --- |
| P1 기준 브랜치·커밋이 실제 작업 폴더와 다름 | 수용 | 맞다. 첫 판은 대화 시작 때의 `hejo/v1` `09c799a`를 적었는데 그 사이 작업 폴더의 checkout이 `hejo/webapp` `d60c05dbb48e177ca31b18ae0e7b69ec56470397`로 바뀌어 있었다(`git rev-parse HEAD`, `git branch -a`로 확인. 로컬 `hejo/v1` 없음, 이 커밋은 `origin/main`의 끝과 같음). 기준을 현재 HEAD로 고치고 다시 대조했다. `git diff --stat 09c799a d60c05d`에서 앱 담당 파일 다섯 개는 차이가 없고, `plugin/hejo_app/adapter.py`의 `_subscription_route`와 `list_models` 판정 부분은 글자까지 같다(차이는 다른 기능). `plugin/tests/test_hermes_gateway.py`의 차이는 무관한 시험 1건 추가다. 계약 문구는 같고 위치만 옮겨졌다. `subscription_route` 소비처를 새 기준 전체에서 다시 찾았고 플러그인 `adapter`·`runner`·`service`와 앱 `HejoCore`·`HejoApp`뿐이다. 갈래와 담당 파일은 그대로 유효하다. handoff 0절에 기록했다. |
| P2 현재 제공자 예외와 API 키 숨김이 충돌 | 수용 | 맞다. 거짓 판정은 API 키와 근거 부족을 구별하지 않으므로 앱 예외는 현재 제공자의 API 키 모델도 보이게 된다. 어느 쪽이 앞서는지는 사용자 결정 사항이라 질문 도구로 물었고 답은 "보인다"였다(현재 제공자는 API 키여도 표시, 다른 제공자의 API 키는 계속 숨김). 이 결정에서는 앱이 두 이유를 구별할 필요가 없으므로 응답은 불리언 하나 그대로 두고 계약 모양을 바꾸지 않는다. handoff 3절에 우선순위 문장과 여섯 칸 표를 넣고 AC-3·4·5의 기대값을 명시했으며, 8절에 현재·비현재 × 참·거짓 사례와 `is_current`인 API 키 제공자의 플러그인 판정이 거짓이라는 시험을 더했다. 계약 6절 **모델** 문구에도 현재 제공자 예외가 API 키 로그인을 포함한다고 적는다. |

보완본을 다시 계획으로 낸다. 시험은 모두 구현 단계에서 실행할 예정이며 아직 실행하지 않았다.

## 2차 검토

- 대상: 보완한 [handoff.md](handoff.md) (planHash `7c06720c7d4e2a8a63b3167d4203def03a403dc0e6e3b1296037ef72699620dd`)
- 판정: APPROVED, 지적 없음
- 처분: 계획을 바꾸지 않고 그대로 구현을 시작한다. 이 통과는 구현 전 계획 검증이며 구현 결과의 검증이 아니다.
