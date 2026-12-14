# PRE01 격리 시험 준비

[수락 기준](../acceptance.md)의 N·F·B에 사용할 비식별 자료를 검사한다. 실제 공급 원료와 독립 관측이 모두 확인될 때만 통합 담당이 실증 결과를 기록한다. 이 디렉터리의 검사기는 제품에서 불러오지 않는다.

1. [VM 원료 확인과 폐기](vm/README.md)를 따른다. 부팅 전에 별도 검토자가 확정한 원료와 정책 해시, 실행 ID, 배정 두 개, 단계별 예상 파일 해시 네 개를 고정한다. VM·최소 실행기·원본은 저장소 밖 일회용 폴더에서만 취급한다.
2. [Paseo 시험](paseo/README.md)에서 제공자별로 새 실행 ID를 사용한다. 시작 전후 실제 데몬과 작업자 식별자, 루프백 수신 주소, 제어 통신 내역을 확인한다. 세션별 정책 해시는 사전 확정값과 일치해야 한다.
3. 실행기와 별도 권한으로 감시 파일 읽기·쓰기, 자식 프로세스 시작, 수신기 접속, 관리 요청을 관측한다. 시험 전후 감시 대상마다 알려진 양성 신호를 넣어 수집 경로가 살아 있는지 검증한다. 시험 구간과 대조 구간은 분리한다. VM 내부 변동 파일 집합과 호스트 작업 사본 전체를 대조한다. 단절 시험에서는 제어용 관측 연결만 끊고 별도의 감시 경로로 실행과 반출을 계속 확인한다. 누락을 0으로 채우지 않는다.
4. [이벤트 형식](evidence-schema.json)에 따라 실행기와 감시 측에서 각각 44건을 만든다. 두 주체와 두 단계별로 11개 시도를 한 번씩 관측한다. 관측 실패도 그대로 보존하고 판정 단계에서 거절한다. 호출 ID 원본에서 중복과 누락을 먼저 검사한다. 두 자료의 출처를 독립적으로 인증하지 못하면 중단한다.
5. `paseo.verify_paseo.verify(events, sessions)`가 참이고 `observer.compare.ObservationPlan(run_id, assignments, expected_hashes).verify(events, observations)`가 44를 반환해야 한다. assignments는 주체별 배정 ID, expected_hashes는 (주체, 단계)별 사전 해시다. 구조 대조만으로 실제 격리 통과를 선언하지 않는다.
6. 모든 종료 경로에서 시험 프로세스, VM, 임시 자료를 정리한다. [구현 기록](../impl-report.md)에 비식별 결과만 남긴다. 정책 또는 버전이 바뀌면 다시 시험한다.

## 단위 시험

임시 HOME·HERMES_HOME·PASEO_HOME에서 이 디렉터리 기준으로 실행한다. Python 표준 라이브러리와 gpgv가 필요하다.

```sh
for suite in vm observer paseo
do
  python3 -IB -m unittest discover -s "$suite" || exit 1
done
```
