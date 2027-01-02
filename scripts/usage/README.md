# 사용량 계측

`snapshot`은 `scripts/hermes/check-compat.sh`가 만든 격리 환경에서 가짜 모델로 채운 스냅샷을 읽는다. 호환 시험은 `open_persistence_reader`와 `usage_analytics`를 대조한다. `--hejo`로 받은 시험 DB는 SQLite 읽기 전용 연결로 연다. `diff`, `report`, `report-days`는 JSON과 Python 표준 라이브러리만 쓴다. 기준 사본과 후보 사본에 `scripts/usage/`의 같은 판본을 쓴다.

```sh
python3 -B scripts/usage/meter.py diff before.json after.json
python3 -B scripts/usage/meter.py report baseline-diff.json current-diff.json
python3 -B scripts/usage/meter.py report-days baseline-days.json current-days.json
```

스냅샷은 관측 구간 양끝에서 같은 시험 저장소로 뜬다. 사용자 전달은 양쪽 `--hejo` 시험 DB 사본, 오류 경보는 양쪽 `--gate`의 합성 GATE 상태 사본으로 비교한다. 위임을 비교하려면 양끝에 `--hejo` 시험 DB와 합성 관측 `--handoffs`를 함께 준다. 합성 관측은 `id`, `state`, `stopped`, `reported_at`, `finished_at`을 담은 배열이며 두 시각은 ISO-8601 문자열 또는 `null`이다. GATE의 세대가 달라지면 초기화로 표시한다. 스냅샷은 격리 폴더 안의 새 파일에 권한 0600으로 쓴다. 결과에는 집계값과 비식별 세션 지문을 담는다. 운영 사용량 수집과 보존은 별도 승인 대상이다.

## 연속 3일 합성 대조

`report-days`의 두 입력은 각각 아래 구조의 일별 항목 세 개를 배열로 받는다. JSON 격리 재생의 완성된 예는 `test_daily.py`에서 생성한다.

| 일별 키 | 값 |
| --- | --- |
| `interval` | 하루 양끝 스냅샷을 `diff`로 계산한 결과 |
| `input_sha256` | 해당 날짜의 고정 입력 SHA-256 지문 |
| `workload` | `conversation`, `scheduled`, `learning`에 각각 합성 작업 건수 |
| `quality` | `idle_model_calls`, `duplicate_reports`, `duplicate_reviews`, `arrival_notifications`, `facts`, `corrections`, `approvals`, `schedules`, `sources`, `recovery`별 정답에서 벗어난 건수. `{"state":"측정","value":0}`은 편차를 세었으며 한 건도 없음을 나타낸다. 측정하지 못한 경우 `value`를 `null`로 두고 `state`와 `reason`을 기록한다. |

구간은 각각 24시간이며 서로 맞닿아야 한다. 기준과 후보의 시작 시각은 하루 안에서 같고, 대응하는 날의 입력 지문과 업무별 건수도 같아야 한다. 결과에는 일별 및 3일 합계, 작업당 수치, 주·보조 사용량과 비교 제외 항목을 담는다. 주·보조 집계는 업무 행을 제공자·모델별 및 전체 합계와 다시 맞춘 뒤 표시한다. 제공자·모델이 공통인 경로의 증감과 양쪽 중 한쪽에서만 사용한 경로를 따로 적는다. 제공자 교체의 독립 효과는 제공자만 바꾼 대조군이 필요하다. 관측된 품질 편차와 핵심 사용량 누락·집계 불일치는 실패로 표시해 종료 코드 1을 반환한다. 일부 항목만 미측정인 경우 그 상태와 이유를 남긴다.

## 계측 범위

- Hermes 합계는 시작 시각 제한 없이 `insight_model_usage`를 세션·제공자·모델별로 더한 뒤 차를 낸다. 세션 합계 밖 보조 업무가 없으면 각 세션의 호출·입력·출력 변화가 모델 행의 변화와 맞아야 한다. 보조 업무가 있으면 전체 세션 합계 변화는 본 대화와 음성 대화(`voice_chat`)의 업무별 합과 맞아야 하고, 모델 행과 세션 합계의 차이는 제공자·모델별 및 전체 보조 업무 변화와 각각 정확히 맞아야 한다. 업무별로 본 대화의 `call_usage_by_route`와 보조 업무의 `auxiliary_usage_by_model_task`를 따로 비교하고 `usage.reconciliation`에 전체 합계와의 차이를 남긴다.
- 한 세션에서 구간 중 여러 제공자·모델을 썼고 어느 경로에 보조 업무 차이를 귀속할지 확인할 수 없으면 계측 구간을 `누락`으로 표시한다. 실제 사용량이 모두 기록된 정상 구간도 이 경우에는 집계가 보류된다. 해당 세션 수는 `usage.auxiliary_reconciliation.ambiguous_sessions`에 남기고 GATE에는 수집 오류를 넘긴다.
- 스냅샷 전체 사용량을 분류 조회 앞뒤로 읽고, 달라졌으면 한 번 더 시도한다. 다시 달라지면 불완전한 스냅샷을 보존하고 명령은 코드 1로 끝난다. 파일 생성 표시나 기존 세션의 시작 시각이 바뀌거나 값이 줄면 `초기화`, 행이 사라지거나 세션 계수의 null 때문에 증가량을 비교할 수 없으면 `누락`, 같은 스냅샷을 다시 쓰면 `중복`이다. 보조 업무를 대조할 수 없어도 세션 초기화가 확인된 전체·경로·출처의 집계에는 `초기화`를 표시한다. 프로세스가 바뀌어도 파일과 세션이 이어지면 두 표의 차를 낸다. 파일 생성 시각이 없는 환경에서 파일 번호를 재사용했거나 같은 파일에서 행만 재생성해 이전 값 이상이 되면 공개 읽기로는 판별할 수 없다. 이 제한은 `usage.reset_detection`에 `미지원`으로 적는다.
- 예약, 사용자, 유지 정리, 분류 불가 세션을 나눈다. 직접 실행하는 예약에서 시작 세션이 확인된 수는 예약 실행의 일부다. 모델 없는 예약 또는 압축 연속 세션만으로 전체 실행 회차는 확정할 수 없다. 사용자는 명시적인 Hermes 대화 출처와 순수 사용자 전달이 있는 HEJO 세션으로 확인한다. 격리 시험의 정리 세션은 `--labels`에 `[{"session":"SHA-256 지문","channel":"maintenance"}]`처럼 출처를 준다. 출처를 뒷받침할 기록이 없는 세션은 분류 불가다.
- `user_deliveries`는 구간 안에 끝난 일반 사용자 전달을 성공과 실패로 나눈다. 작성자 미상 건이 있으면 `부분 관측`으로 표시하고 `unknown_writer_count`로 미상 건수를 따로 제공한다. 확인된 사용자 전달이 없으면 사용자 건수는 null이다. `handoffs`는 마지막 스냅샷의 상태별 수와 구간 안에 보고된 건의 작업 완료부터 보고까지 걸린 초를 담는다. `alerts`는 GATE 상태에서 발생, 접수 확인, 확정 실패, 불명, 중복 계수의 차를 낸다. 접수 확인과 불명은 그때의 상태별 건수이므로 전후 건수도 함께 표시한다. 읽을 수 없는 칸은 이유와 함께 표시한다. 기억 품질과 최신성은 ACCEPT의 같은 부하와 정답표 비교에서만 잰다.

## 캐시 칸 지원 근거

`diff --cache-evidence evidence.json`으로 선택 입력을 준다. `start`와 `end`는 각각 스냅샷의 `captured_at` 숫자와 같아야 한다. 격리 시험은 가짜 서버에서 구간 내 호출별로 읽기·쓰기 칸의 존재를 센다. 운영에서 이 근거가 없으면 양수는 `부분 관측`으로 관측된 하한을 표시하고 0은 `미측정`이다.

```json
{
  "schema": 1,
  "start": 10,
  "end": 20,
  "routes": [
    {"provider":"provider","model":"model","calls":3,"cache_read_present":3,"cache_write_present":1}
  ]
}
```

제공자·모델별로 근거의 호출 수가 관측 증가량과 같고 모든 호출에 칸이 있었을 때 그 칸을 `측정`으로 표시한다. 읽기와 쓰기는 따로 비교한다. 전체 및 세션 출처별 계측에서는 구간 중 사용량이 그대로였던 제공자·모델의 별도 근거가 필요 없다. 업무별 집계에 캐시 쓰기 칸이 없다면 전체와 대조가 맞고 해당 제공자·모델에 업무가 하나인 경우에만 그 업무에 쓰기 합계를 귀속한다. 업무를 여러 개로 나눠야 하면 쓰기 칸은 `미지원`이다.

## GATE 입력

작업 하나의 각각의 실행을 `diff --job-id "$METER_JOB_ID"`로 표시한다. 식별자는 지문만 남긴다. 같은 작업을 같은 방식으로 분리한 과거 실행을 `report`의 `--history`에 반복해서 지정한다. 운영자가 정한 `--factor`, `--minimum-increase`, `--min-samples`를 모두 준다. 보조 업무를 포함한 작업 전체의 입력과 출력 합계를 같은 작업의 이전 측정 중앙값과 비교해 배수와 최소 증가량을 모두 충족하면 경고다. `--gate-input`은 작업마다 GATE 토큰 항목 하나를 출력한다. 기준 부족과 평소 범위는 별도 상태다. 확인할 수 없는 사용량은 수집 오류로 전달한다. 한 구간에 여러 작업 사용량이 섞인 기록은 작업별 비교 근거로 사용하지 않는다.

## 단위 시험

```sh
python3 -B -m unittest discover -s scripts/usage -p test_meter.py -v
python3 -B -m unittest discover -s scripts/usage -v
```

첫 명령은 메모리 자료만 사용한다. 두 번째 명령은 임시 파일 DB, 읽기 전용 연결, 새 스냅샷의 0600 권한, 독립 CLI 프로세스 사이 집계, GATE 입력과 3일 재생을 확인한다. 파일 시험의 Hermes 읽기 표면은 대역을 사용하며 실제 Hermes와의 연결은 격리 호환 시험에서 확인한다.
