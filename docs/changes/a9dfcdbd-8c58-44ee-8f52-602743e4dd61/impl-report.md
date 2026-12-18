# 기기 접근 2차 사전 조사·시험 결과

> 사전 조사 당시의 기록이다. 이후 사용자가 VM 방식을 철회했다. 현재 기준은 [전용 창 설계](integration-plan.md)와 [실기기 통합 결과](integration-report.md)다.

[설계 2](handoff.md) 기준 cbbc7cb5c46226c850fc421589860dd5b30e3921, hejo/v1 작업 트리. 병렬개발 1단계 조사·시험을 마쳤다. 제품·계약·시안·설치 환경을 변경하지 않았다. [검토 W3](plan-review.md)에 따라 사용자 결정까지 커밋을 보류했다. 사용자가 Apple 직접 관리 방향을 선택해 1단계 문서와 시험만 분리한다.

## 산출물과 자체 점검

| 담당 | 결과 | 한계 |
|---|---|---|
| G | [후보 비교](gui-candidates.md)에서 Apple 직접 관리와 Tart를 대조했다. | 문서 조사만 수행했다. 게스트 내부 실행기, 권한·라이선스·실제 복구 미확정 |
| R | [현행 위치 표](routing-baseline.md)와 지원 가능 대역 7건 추가. 독립 모드 오배정 변이에서 7건 실패 | 수준 2. 정책 변경 시 자동 모드 기대값과 통합 시험을 함께 바꾼다. |
| L | [소유 회수 대역](lifecycle-evidence.md) 7건 추가. 소유 대조 제거 시 2건 실패 | 수준 2. 실제 관리자가 같은 사례를 검증하면 대역 전용 파일을 제거한다. |
| 통합 | [합성 측정](measurement.md)과 [계약 제안](decision.md)을 직접 작성했다. | 실제 화면 갱신 지연과 기기 간 통신 미측정 |

G·R·L은 각각 지정된 하위 에이전트가 맡았다. 통합 담당이 각 파일 및 현행 호출 경로를 검토했다. 실행 후보가 있어도 자동 화면 요청은 여전히 desktop으로 향한다. 이번 변경으로 정책을 바꾸지 않았다. 발신 시 선택을 확인할 수 없는 문제와 재시작 뒤 소유 근거의 신뢰성을 후속 검토에서 우선 확인한다.

## 검사 기록

- 임시 HOME·HERMES_HOME·TMPDIR에서 plugin 기준 `.venv/bin/python -B -m pytest -q -rs -p no:cacheprovider tests` 종료 0. 2,956건 통과, 실제 Hermes 스킬 조회 2건 생략, Starlette 테스트 클라이언트 의존성 경고 1건.
- `python3 -I scripts/check-examples.py` 종료 0, 351개 확인. `bash scripts/check-private.sh --self-test`와 `bash scripts/check-private.sh` 종료 0.
- 실제 장치 제어·개인정보·동시성은 고위험이다. 제품 수락 조건 01~06과 수준 3·4 실증, 독립 검증은 보류했다. 앱과 공개 계약에 변경이 없어 Swift 시험과 Hermes 호환 실행은 이번 조사에 포함하지 않았다.
