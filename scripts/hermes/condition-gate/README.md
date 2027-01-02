# 조건부 감시 관문

`gate.py`는 수집기가 남긴 JSON과 운영자가 정한 정책을 받아 예약 에이전트를 깨울지 판정한다. Python 3.9 이상의 표준 라이브러리를 사용한다. 운영 수집기와 예약은 별도다. 정책 예시와 픽스처의 값은 시험용이다.

## 실행

```sh
python3 -B scripts/hermes/condition-gate/gate.py \
  --state "$HERMES_HOME/hejo_app/condition-gate.json" \
  --policy "$GATE_POLICY" --input "$GATE_INPUT" --receipts "$GATE_RECEIPTS"
```

- `--input -` 또는 입력 인자 생략은 표준 입력에서 JSON 한 건을 읽는다. 수집기가 자체 시간 제한에 걸리면 `errors`에 `timeout`을 넘긴다.
- `--init`은 정상적인 첫 실행 한 번에만 사용한다. 상태 파일이 이미 있으면 오류다. 손상본, 이전 감시 전달 기록(I6) 또는 읽을 수 없는 명시적 접수 파일이 있으면 상태 유실 복구 규칙을 적용한다.
- `--now`는 격리 시험의 가짜 시계다. 운영에서는 생략한다.
- 정상 무변화, 중복 억제, 관측 기준 부족의 표준 출력은 `{"wakeAgent": false}` 한 줄이다. 새 사건은 `wakeAgent`가 `true`인 JSON 한 줄로 내며 `events`에 사건 번호, 시도 번호, 가린 항목, 이전 값, 현재 값과 근거 위치를 싣는다. 예상 밖 실행 오류는 표준 오류와 0이 아닌 종료 코드로 드러난다.
- `--state <경로> --status`는 상태 파일을 읽어 최신 판정 `items`, 사건별 `deliveries`, 종류별 `counters`, `generation`을 JSON으로 보여 준다. 예약 스크립트에서는 판정 모드만 사용한다.

상태와 잠금 파일은 운영자 전용 폴더에 둔다. 둘 다 권한 0600이다. 상태의 `sha256`은 그 칸을 뺀 전체 상태를 키 순서로 정렬한 뒤, 여분의 공백과 비ASCII 이스케이프 없이 UTF-8 JSON으로 직렬화해 계산한다. 관문은 잠금 아래 상태를 임시 이름에 쓰고 디스크에 반영한 뒤 원자적으로 교체한다. 그 뒤에만 사건을 출력한다. 지문이 없거나 일치하지 않는 상태는 손상으로 처리한다. 손상본은 같은 폴더의 `.damaged.<식별자>`에 남긴다. 쓰다 실패한 `.pending.<식별자>`도 그대로 보존한다. 경로를 읽는 프로그램은 상태 파일과 접수 파일을 분리한다.

## 수집 JSON과 정책

공통 수집 형식은 `{"schema":1,"collected_at":"…","items":[…],"errors":[…]}`다. 모든 시각은 UTC 오프셋을 포함한 ISO 8601이다. 항목마다 `key`, `kind`, `observed_at`, `evidence`를 넣는다. `observed_at`은 관측 시각이고 `evidence`는 본문·계정·비밀 값을 뺀 짧은 근거 위치다. 식별자와 근거 위치는 가린 값을 쓴다. 설정에 있는 `key`가 빠지면 수집 실패다. 수집 오류 행은 `source`에 항목 키, `reason`에 `missing`, `malformed`, `missing_item`, `stale`, `timeout`, `unreadable` 가운데 하나를 쓴다.

정책은 `schema` 1, 필수 `max_age_seconds`, `delivery_grace_seconds`, `max_retries`와 `items` 객체를 갖는다. `max_retries`는 최초 시도 뒤에 허용하는 재시도 수다. 입력 또는 마지막 시도의 시각을 판단할 때 이 간격을 쓴다. `repeat_seconds`를 생략하면 계속 중 알림은 꺼진다. 설정했을 때는 접수 확인된 사건에만 적용한다.

| `kind` | 수집 항목의 나머지 칸 | `items[키]`의 나머지 정책 |
| --- | --- | --- |
| `development` | `state`는 `active`, `waiting_user`, `failed`. 마지막 활동이 관측 시각과 다르면 `activity_at` | `idle_seconds` |
| `handoff` | 종료마다 `state: ended`, `ended_at`, `identity`에 `task`, `stage`, `version`, `request_id`. 대상이 빈 시점은 `state: idle` | `grace_seconds` |
| `limit`, `disk`, `memory` | 수치 `value`, `unit` | `threshold`, `direction` (`above` 또는 `below`), `recovery_margin`, `unit` |
| `errors` | 해당 구간 증가량 `value`, `unit`. 새 오류 종류는 `state: new_kind`와 가린 `error_kind` | 수치 정책과 동일 |
| `tokens` | `state`는 `normal`, `increase`, `insufficient_baseline`. `unit: tokens`, 관측된 수치 `value`는 선택 사항 | `kind`만 둔다. 입력을 만드는 계측기가 작업의 비교 범위를 계산한다 |

개발 진행·인계·저장공간·램·오류 기록은 공통 형식으로 변환해 넘긴다. 수집 자체를 지원하지 않는 항목은 `state: unsupported`로 명시한다. 진행·수치 항목의 `identity`는 선택 사항이다. 작업·단계·판본이 다른 관측을 한 항목에 담을 때 붙인다. 인계의 `request_id`는 각 종료 건에 고유하고, 미접수 종료 건은 다음 수집에도 포함한다. `fixtures/normal.json`과 `fixtures/failed.json`에 단일 진행 항목 예가 있다.

### Paseo 사용량 변환

이미 수집한 `paseo usage --json`의 보고서 배열은 `--input-format paseo-usage`로 읽는다. 정책의 `paseo_usage`는 가린 항목 키를 `report_id`, `entry_id`, `field`에 매핑한다. `field`는 기간 한도의 `usedPct` 또는 `remainingPct`(정책 단위 `percent`), 잔액의 `used`, `remaining`, `limit` 가운데 하나다. 각 수치와 기간은 별도 항목 키로 설정한다. 보고서와 항목 ID는 정책 파일의 개인 칸에 둔다.

최신 보고가 `available`이면 해당 항목의 실제 수치와 성공 시각 `successfulAt`을 쓴다. 성공 시각이 없으면 수집 시각 `fetchedAt`을 쓴다. 수치·항목·관측 시각 누락은 `missing_item`, 보고 실패는 `unreadable`로 기록한다. 잔여율은 0~100%이고 사용률은 이미 한도를 초과한 경우 100%를 넘을 수 있다. 범위를 벗어난 수치는 `malformed`로 기록한다. 관측 뒤 해당 기간의 초기화 시각이 지났으면 `stale`로 기록한다. 늦게 도착한 이전 표본은 확인된 최신 표본을 바꾸지 않는다. 최신 표본도 만료됐거나 수집 실패가 남아 있으면 이전 표본은 `stale`로 관측된다. 상태 조회에는 마지막 판정에서 확인된 수치의 종류 `metric`, 단위 `unit`, 관측 시각 `observed_at`, 초기화 시각 `resets_at`(있을 때)과 가린 항목 키·근거를 표시한다. 수집이 실패한 항목의 상태에는 실패 사유를 표시하고 이전 값은 회복 판정에만 쓴다. 계정 라벨과 제공자 오류 원문은 출력에서 제외한다.

정상 감시와 한도 판정은 저장된 입력으로 수행한다. 새 모델 확인과 일일 평가는 각각의 수집·평가 작업에서 수행하며, 이 관문이 실행 시점이나 결과를 정하지 않는다.

## 접수 기록

`--receipts`는 받는 쪽이 남긴 I4와 I6을 읽기 위한 JSON 사본이다. 관문은 이 파일을 읽기만 한다.

```json
{
  "schema": 1,
  "handoffs": [
    {"key":"handoffs","identity":{"task":"task","stage":"stage","version":"edition","request_id":"request"},"at":"2030-01-01T00:00:00Z"}
  ],
  "deliveries": [
    {"event_id":"example-event","attempt":1,"result":"success","at":"2030-01-01T00:00:00Z"}
  ]
}
```

I6의 `result`는 `success` 또는 `failure`다. 복구 시 현재 항목과 이전 기록을 맞출 수 있게 발행 출력의 `item`을 `event_type`과 `generation`까지 I6에 그대로 남긴다. 상태 유실 시 `item.event_type`이 `condition`인 기록을 원래 이상 사건에 연결한다. 종류가 없는 기록은 상태 파일이 있는 동안 사건 번호로 대조하고, 상태 유실 시에는 원래 이상 사건의 접수를 확인할 수 없다. I4가 이미 발행된 감시 사건과 연결되면 `event_id`와 발행 출력의 `item`도 남길 수 있다. I4나 I6을 완전히 읽을 수 없으면 각각 `handoffs_available`이나 `deliveries_available`을 `false`로 둔다. 각 목록의 유효한 기록은 따로 반영한다. I4가 불완전하면 유효한 접수 기록을 반영하되, 접수 여부를 확인하지 못한 인계에는 누락 경보 대신 `handoff_receipts_unreadable` 수집 실패를 알린다. 이때 이전 누락의 재시도와 계속 중 알림도 보류한다. I6이 불완전하면 확정 실패 재시도를 보류한다.

성공은 어느 시도의 기록이든 접수를 확인한다. 재시도는 상태 파일이 온전하고 I6에 마지막 시도의 실패가 확인됐을 때만 한다. `attempt`가 없거나 확인 유예 시간이 지났거나 I6을 읽지 못하면 전달은 불명이다. 본문 재시도는 0회이고, 별도의 `전달 확인 필요` 사건을 한 번 낸다. 이 알림과 상태 유실 알림은 상태에 계속 남는다. 같은 항목에 새 이상이 생기면 그 전 회복 알림의 본문 재시도를 중단한다. 인계 종료 시각 이후 I4 접수가 확인되면 수집이 `idle`이어도 누락·계속 중·전달 확인 알림을 닫고 기록은 보존한다. 관문 알림의 전달 상태는 I6에 따라 표시한다.

상태를 잃으면 아직 정상적으로 읽지 못한 원천과 대상을 `--status`의 `unseen`에 남긴다. 유실 실행과 그 뒤 처음 읽힌 이상이 있는 실행에서는 해당 이상을 묶어 유실 알림 한 건을 낸다. 접수 기록이 확인되지 않거나 I6을 읽지 못하면 불명으로 기록하며 본문은 되풀이하지 않는다. 처음 정상으로 읽힌 대상은 I6의 마지막 회차를 잇는다. 그 대상에 이후 새 이상이 생기면 다른 원천의 수집 상태와 관계없이 보통 경보를 낸다.

한 세대 안에서는 가장 높은 회차를 이어받고, 같은 회차의 이상과 회복 가운데 회복을 마지막으로 본다. 기록의 세대를 모두 구별할 수 있을 때는 마지막 접수 기록 시각이 가장 최근인 세대를 고른다. `generation`이 없는 기록이 섞이면 세대 순서를 복원할 수 없어 해당 대상의 전체 기록에서 가장 높은 회차를 이어받는다.

상태 유실 전에 회복이 관측됐더라도 I6에 그 기록이 없으면 복구 시점에는 회복이나 재발을 확인할 수 없다. 처음 읽힌 이상이 마지막으로 기록된 이상과 같으면 기존 회차로 보고 본문은 유실 알림으로 갈음한다.

유실 뒤 수치를 처음 판정할 때는 그 대상의 마지막 I6 이상 기록을 이전 경고로 보고 회복 여유를 적용한다. 회복선에 닿기 전에는 같은 이상과 회차를 유지한다. 마지막 기록이 회복이거나 쓸 수 있는 기록이 없으면 회복 여유 없이 판정한다. 첫 수집이 늦어도 같은 기준을 쓴다.

유실 알림 번호는 이번에 처음 읽힌 이상 항목과 상태의 묶음으로 정한다. 수집 실패만 있으면 그 원천 이름을 쓴다. I6 읽기 실패와 오류 설명은 알림에 싣고, 동일한 번호가 상태나 I6에 있으면 반복하지 않는다. 유실 실행에서 발견한 수집 실패는 상태에 남겨 이후 같은 실패를 구별하고, 상태나 이유가 달라지거나 수집이 회복되면 보통대로 알린다. I6에도 알림 기록이 없고 상태를 다시 잃으면 이전 알림과의 중복 여부를 확인할 수 없다.

`counters`는 사건 유형마다 `emitted`(발행된 고유 사건), `acknowledged`(접수 확인된 사건), `confirmed_failed`(확정 실패가 한 번 이상 확인된 사건), `unknown`(현재 불명인 사건), `duplicates`(서로 다른 여러 시도의 성공 근거가 있는 사건)를 센다. 같은 `generation` 안에서만 시점 간 수치를 직접 비교한다. 다른 세대나 소실된 I6 기록을 포함해 중복이 0이라고 판정할 수 없다.

## 격리 시험

```sh
python3 -B scripts/hermes/condition-gate/test_decision.py -v
```

파일 상태와 동시 실행 시험은 시험 정리 승인 뒤 `python3 -B scripts/hermes/condition-gate/test_files.py -v`로 돌린다. WAKE는 `fixtures/policy.json`, `fixtures/normal.json`, `fixtures/failed.json`, 기준 시각 `2030-01-01T00:00:00Z`를 사용하여 실제 `gate.py`를 붙인 Hermes 예약에서 모델 요청과 토큰을 확인한다.

## 운영 전환과 원복

I1~I6의 비밀 값을 뺀 정의와 기록, 기존 경보 기준, 전환 승인을 운영자가 확인한다. 예약 정의 전체를 보관하고 지문과 전환 전 24시간 기준값을 기록한다. 실제 예약과 같은 시각의 수집 사본에 관문을 따로 적용해 놓친 사건이 0인지 맞춘다. 그 뒤 같은 예약에 스크립트 연결만 추가한다. 예약 번호·5분 주기·수신 대상·기존 경보를 유지한다. 초기 정상 실행의 모델 요청·토큰 0과 시험 사건 전달을 확인한다.

놓친 사건, 중복 경보, 5분 주기 이탈 또는 관문 오류가 생기면 보관한 예약 정의로 스크립트 연결을 되돌린다. 예약 정의 지문을 전환 전 지문과 비교한다. 상태 파일과 시험·운영 근거는 보관한다. 코드 시험·운영 적용·실제 효과는 각각 판정한다.
