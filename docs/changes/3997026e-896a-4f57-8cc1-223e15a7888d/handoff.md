# 예약 화면 계획 (v2)

2026-12-25. 기준 커밋 `b0df62b5`(0.8.14), 브랜치 `hejo/schedule-page`, Hermes 소스 `v1.0.6`(`bfc3c81caa`), 최소 지원 `v1.0.2`.
진행 방식은 병렬개발이다. 확정 시안은 같은 폴더의 `design.html`(v3)이다. v2는 `plan-review.md`의 지적을 모두 반영한 것이다.

## 0. 목표와 완료 조건

HEJO 왼쪽 메뉴에 예약만 모아 보는 화면을 만든다. 시안의 단추는 모두 실제로 동작하고, 헤르메스 예약(cron)의 설정과 동작을 이 화면에서 모두 다룬다. 채팅에서 만든 매일 예약도 헤르메스 예약으로 옮겨 한곳에서 관리한다.

사용자가 정한 것(2026-12-25):

1. 채팅에서 만든 매일 예약은 헤르메스로 옮겨 하나로 합친다. 아티팩트 `매일 새로 만들기`는 HEJO 실행기에 남긴다.
2. 직원의 예약 제안(시안의 `직원이 제안했어요`)은 이번에 뺀다. 견본 16종은 넣는다.
3. 계약 변경을 승인했다. 기존 경로와 자료는 바꾸지 않고 더하기만 한다. 예외는 1번 때문에 뜻이 바뀌는 계약 1.12절이다.

범위 밖: 브라우저 웹앱의 예약 화면, 예약 제안, Hermes 본체 수정, 배포.

## 1. 지금 상태에서 확인한 사실

근거는 소스 읽기이며, `실행 확인 필요`는 11절에 모았다.

| 사실 | 근거 | 설계에 미치는 영향 |
| --- | --- | --- |
| 대시보드 REST에 예약 경로가 있고 1.0.2에도 있다. `profile`은 항상 쿼리다 | `hermes_cli/web_routers/cron.py:799-1078` | 화면의 기본 동작은 앱이 직접 부른다 |
| 만들기는 일곱 칸(`failure_deliver`, `reasoning_effort`, `pinned`, `monitor_script`, `monitor_url`, `interpreter`, `attach_to_session`)을 오류 없이 버린다 | `web_models.py:392-419` | 멈춘 채 만들기 → `PUT` → `resume` |
| `trigger`는 작업이 끝난 뒤에야 답할 수 있고, 멈춘 예약을 다시 켠다 | `cron.py:744-770` | 시간 초과를 실패로 보지 않는다. 누르기 전에 알린다 |
| 메모장, 문제 기록, 이유를 적은 중지, 끝난 한 번짜리 되살리기는 명령줄에만 있다. `--json`이 없다 | `hermes_cli/cron.py:390-433, 730-1026` | 플러그인이 문서화된 명령을 실행하고 글자를 읽는다 |
| Hermes의 `origin`, `hejo_app:<id>` 전달은 HEJO 대화에 보이지 않는다. 뒤의 것은 실행까지 막는다 | `cron/scheduler_preflight.py:507-559` | 대화 연결은 HEJO가 갖고 결과를 읽어 넣는다 |
| 예약 실행 세션은 공개 읽기 `list_cron_job_runs`로 읽을 수 있다. 끝나면 `ended_at`과 `end_reason`(`cron_complete`, `cron_incomplete_no_output`)이 찍힌다 | `persistence/conversation/sessions.py:1296`, `cron/scheduler_bookkeeping.py:250-270` | 결과 읽기의 근거 |
| 예약 실행은 승인을 기다리지 못한다. 기본은 즉시 거절이다 | `approval/gate.py:801` | 승인이 필요한 일은 결과 글에 답장해 이어서 처리한다 |
| `grace_minutes`를 적으면 그 시간을 넘긴 실행은 건너뛴다 | `cron/missed_runs.py:25-41` | 옛 규칙 `같은 날 늦으면 한 번, 지난 날은 건너뜀`을 그대로 옮길 수 있다 |
| `message.created`만 오면 맥도 아이폰도 알리지 않는다 | `NotificationPolicy.swift:69-105`, `push/rules.py:51-67` | 예약 결과 표시를 메시지에 더하고 두 곳의 알림 규칙을 고친다 |
| 직원 본인의 글은 다음 차례 맥락에서 빠진다 | `context_attach.py:45-49` | 예약 결과는 예외로 넣는다 |

## 2. 시안과 다르게 하는 것

| 시안 | 실제 | 이유 |
| --- | --- | --- |
| 직원 제안 묶음 | 없음 | 사용자 결정 2 |
| `다음 실행 시각 정하기`(반복 예약) | 같은 설정의 한 번짜리 예약을 하나 더 만든다. 원래 일정과 켜짐 상태는 그대로다. 문구: `그때 한 번 더 실행해요. 원래 일정은 그대로예요.` | Hermes에 반복 예약의 시각을 바꾸는 통로가 없다 |
| `이번만 덧붙여 실행` | 덧붙인 말을 넣은 한 번짜리 예약을 만든다. 문구: `1분 안에 시작해요.` | 공개 통로가 없다 |
| 중지한 뒤 이유 적기 | `실행 멈추기`를 누르면 이유 칸(비워도 됨)과 `멈추기`가 나온다 | Hermes는 중지를 요청할 때만 이유를 받는다 |
| 단체 대화방 고르기 | 방 번호를 적는 칸 | 방 목록을 주는 경로가 없다 |
| `내 답 기다림` | 결과를 받은 대화에 그 직원의 허락·질문이 실제로 남아 있을 때만 | 예약 실행은 기다리지 못한다. 시안의 `보내기/보내지 않기`는 그 대화의 기존 허락 카드다 |
| `모든 실행 기록` | `최근 실행`. 예약마다 최근 20건까지 | 전체 기록 경로가 없고 예약당 100건이 한도다 |
| `답장하면 이어서 대화해요` | HEJO 대화는 항상 이어진다. 이 단추는 메신저로 보낼 때만 보인다 | `attach_to_session`은 메신저 전용이다 |
| 스크립트만 실행하는 예약의 `HEJO 대화` | 잠그고 이유를 적는다 | 대화 기록이 없어 결과를 읽을 공개 길이 없다 |
| 예약의 직원 바꾸기 | 새 직원에게 멈춘 채 만들기 → 대화 연결 → 켜기 → 옛 예약 지우기. 저장 전에 `지난 기록과 메모장은 옮겨지지 않아요`를 보인다. 다른 예약을 참고하면 그 참고를 먼저 빼야 한다고 저장 전에 알린다. 어느 단계든 실패하면 옛 예약을 지우지 않는다 | Hermes 예약은 직원끼리 옮길 수 없다 |
| `아티팩트 갱신` 줄 | 한다. 기존 `GET /artifacts?view=daily`로 읽어 보이고 `아티팩트 새 판으로 저장`은 그 아티팩트를 연다. 고치기 대신 끄기만 된다(기존 `PATCH`) | 이 예약은 HEJO 실행기에 남는다 |
| `밀린 예약 지금 실행` | 밀린 예약마다 `trigger`를 차례로 부르고 끝을 기다리지 않는다 | 한꺼번에 돌리는 경로가 없다 |
| `새 대화 만들기` | 기존 `POST /projects/{project_id}/topics`로 만든 뒤 연결한다. 프로젝트를 고르게 한다 | 이미 있는 경로다 |
| 끝난 예약의 `한 번 더 실행` | 지금부터 30초 뒤로 되살린다(`rearm`) | `trigger`는 끝난 예약을 거절한다 |

`hejo-recall` 예약은 HEJO가 쓰는 것이므로 `HEJO 내부용` 이름표만 보이고 고치기, 멈추기, 지우기를 숨긴다. 직원이 스스로 만든 예약도 목록에 나오며, 결과 받을 대화는 사용자가 고르면 연결된다.

## 3. 요구와 수락 조건

### REQ-SP-01 화면과 메뉴
- AC-01 아티팩트 아래 `예약` 메뉴(기호 `clock`)가 있고, 확인 필요 수를 배지로 보인다. 배지는 연결 직후와 60초마다 맞춘다.
- AC-02 목록, 주간, 견본, 점검 탭과 찾기, 직원 고르기가 시안대로 동작한다. 어둡게·밝게 모두 읽힌다.
- AC-03 연결이 끊겨도 불러온 예약은 보이고 바꾸는 단추만 잠긴다. 다시 연결되면 새로 읽는다. 쓰던 글은 남는다.
- AC-04 Hermes에 예약 경로가 없을 때만 `이 Hermes에서는 예약을 쓸 수 없어요`를 보인다. `Job not found`나 없는 직원 404는 여기에 넣지 않는다.

### REQ-SP-02 상태를 사실대로 보이기
- AC-01 상태는 `실행 중 → 끝남 → 멈춤 → 일정 오류 → 실행기 멈춤(신호 200초 초과) → 예정` 순서로 정한다. 마지막 결과는 성공, 실패, 놓침, 중지함, 보내는 중, 받을 곳에 못 보냄, 결과 모름을 구분한다.
- AC-02 `Fire claim was not acquired`는 실패로 세지 않는다. 실행 행의 `execution_outcome`은 1.0.2에 없다. 없으면 `end_reason`으로 판정하고(`cron_complete`만 성공), 그것도 없으면 `결과 모름`이다.
- AC-03 `이번은 넘어가기`는 그 실행 하나만 확인 필요에서 뺀다. 다음 실패는 다시 나온다.

### REQ-SP-03 만들기와 고치기
- AC-01 시안의 다섯 칸에 있는 설정이 모두 Hermes에 저장되고, 다시 열면 같은 값으로 보인다(4.2절 표). `지금 모델로 고정`만 예외로, 저장 뒤 그 모델 이름으로 보인다.
- AC-02 항상 멈춘 채 만들고, 일곱 칸을 고치고, HEJO 대화에 연결한 뒤 켠다. 중간에 실패하면 멈춘 예약이 남았다고 알리고 같은 예약으로 이어 간다. 둘로 늘지 않는다.
- AC-03 424는 저장된 것으로 본다. 만들기 응답을 못 받으면 목록을 다시 읽어 확인하고, 자동으로 다시 만들지 않는다.
- AC-04 바꾼 칸만 보낸다. 이 화면이 모르는 값(`origin`, 처음 보는 전달 주소, 모르는 도구 이름)은 그대로 남는다.
- AC-05 `평일 아침 9시에 …`처럼 쓰면 일정이 채워진다. 읽지 못하면 추측하지 않고 고르게 한다.
- AC-06 입력칸은 공용 `SkillInputField`를 쓴다(붙여넣기, 한글 조합, 긴 글, 실행 취소).

### REQ-SP-04 실행, 중지, 멈춤, 켜기, 지우기
- AC-01 `지금 실행`은 답이 늦어도 실패로 보이지 않고, 목록의 실행 상태로 시작과 끝을 판정한다. 한 번 누르면 요청도 한 번이다.
- AC-02 멈춘 예약을 실행하면 다시 켜진다고 먼저 알린다.
- AC-03 중지는 요청이다. 같은 실행이 `cancelled`로 끝났을 때 `중지함`으로 바꾼다. 이유는 Hermes 기록에 남는다.
- AC-04 지우기는 7초 뒤에 실제로 지운다. 그 사이 `되돌리기`를 누르거나 앱이 꺼지면 지우지 않는다.
- AC-05 끝난 한 번짜리는 새 시각을 정해 같은 예약으로 되살린다.

### REQ-SP-05 결과를 HEJO 대화로 받기
- AC-01 연결한 예약의 끝난 실행은 그 직원의 글로 대화에 한 번만 들어간다. 재시작, 두 번 읽기, 사용자가 지운 뒤에도 다시 들어가지 않는다.
- AC-02 연결하기 전의 실행은 넣지 않는다. 침묵 답(`[SILENT]` 등)과 조건이 맞지 않아 쉰 실행(`cron_suppressed`)은 넣지 않는다. `[CRON_FAILURE]`와 답 없이 끝난 실행은 실패로 적는다.
- AC-03 결과가 오면 맥과 아이폰이 한 번 알린다. 대화 내용은 알림에 싣지 않는다. 결과 글에는 `예약 · 이름` 표시가 있고 누르면 그 예약이 열린다.
- AC-04 결과에 답장하면 직원이 그 내용을 안다. 관제실로 받은 다른 직원의 결과는 헤드가 안다.
- AC-05 보관한 대화에는 넣지 않는다. 지운 대화면 예약 화면에 `받을 대화가 없어졌어요`를 보인다.
- AC-06 시작도 못 한 실패와 놓침은 대화에 넣지 않고 예약 화면과 배지에 보인다.

### REQ-SP-06 기존 매일 예약 옮기기
- AC-01 옮긴 뒤 같은 직원, 시각(서울), 할 일, 대화로 하루 한 번 실행된다. 옮기는 어느 순간에 꺼져도 같은 날 두 번 실행되거나 예약이 사라지지 않는다.
- AC-02 아티팩트 예약과 금고 기록 정리는 그대로 돈다. 아티팩트의 `daily` 표시와 `view=daily`도 그대로다.
- AC-03 채팅의 `매일 …`, `예약 확인 번호`, `예약 목록`, `예약 취소 번호`가 계속 되고 헤르메스 예약을 다룬다. 확인 단계와 5분 제한은 같다. 이미 알려 준 옛 번호로도 취소된다.
- AC-04 채팅에서 만든 예약은 그 대화를 지우면 함께 지운다. 예약 화면에서 한 번이라도 고친 예약은 지우지 않는다.
- AC-05 Hermes에 연결하지 못하면 옛 실행기가 계속 실행하고 나중에 다시 옮긴다.

### REQ-SP-07 헤드에게 말로 다루기
- AC-01 관제실에서 만들기, 목록, 고치기, 멈추기, 켜기, 지금 실행, 중지, 지우기가 된다. 등록할지 다시 묻지 않고 첫 실행 시각을 답한다.
- AC-02 사용자 글에 답하는 차례에서만 받는다. 보고, 깨우기, 개인 세션에서는 거절한다. 같은 글로 두 번 불러도 하나만 만든다.
- AC-03 시안의 `헤드에게 말하기`는 오른쪽 칸에 실제 관제실 대화를 연다. 예약 화면을 나가면 원래 보던 대화로 돌아간다.

### REQ-SP-08 메모장과 점검
- AC-01 메모장을 읽고, 적고, 고치고, 지운다. 줄이 여러 개인 값도 그대로 돌아온다. 비밀값을 적지 말라고 안내한다.
- AC-02 문제 기록을 확인함으로 바꾸면 `같은 문제는 다시 알리지 않아요`를 함께 보인다. 명령이 성공으로 끝나도 바뀐 것을 확인해야 성공이다.
- AC-03 실행기 신호, 밀린 예약, 예약 검사, 최근 실행이 보인다. 일부 직원을 읽지 못하면 그 직원 이름을 적는다.

### REQ-SP-09 견본
- AC-01 견본 16종이 한국어로 나오고 빈칸을 채워 예약하거나 다섯 칸 창으로 넘길 수 있다. 16종에 없는 견본을 Hermes가 주면 원문 그대로 뒤에 보인다.

## 4. 설계

### 4.1 역할
- **앱 → Hermes REST**: 목록, 만들기, 고치기, 멈춤, 켜기, 실행, 이유 없는 중지, 지우기, 기록, 받을 곳, 견본. `HejoCore`의 `ScheduleClient`.
- **앱 → 플러그인**: 예약과 대화의 연결, 메모장, 문제 기록, 이유 있는 중지, 되살리기. `ScheduleLinkClient`.
- **플러그인 → Hermes**: `hermes_cron.py` 하나만 닿는다. 목록은 게이트웨이 `cron.manage`(`list`), 쓰기는 `hermes cron …` 명령, 실행 결과는 공개 저장 읽기다. 모두 `required: false`이고, 없으면 그 기능만 끈다.
- **플러그인 `schedules/`**: `book.py`(두 표의 유일한 소유), `maker.py`(만들기·옮기기), `results.py`(결과 넣기), `api.py`.

버린 대안: 플러그인이 REST를 중계하면 같은 기능의 길이 둘이 된다. HEJO를 Hermes 전달 플랫폼으로 등록하면 웹앱이 꺼졌을 때 결과를 잃는다. HEJO 실행기를 넓히면 예약이 두 종류로 남아 사용자 결정 1과 어긋난다.

### 4.2 앱이 REST를 쓰는 규칙
- 항상 예약의 `id`와 `profile`을 보내고 응답의 `profile`을 확인한다. 이름으로 부르지 않는다. 목록은 직원마다 부른다(`all`은 못 읽은 직원을 조용히 뺀다).
- `hermes_home`과 세션의 `system_prompt`, `model_config`, `cwd`, `origin_json`, `user_id`, `chat_id`는 해독하지 않는다. `origin`은 있는지만 본다.
- `enabled`를 `PUT`하지 않는다. `schedule: null`과 `repeat: 0`은 보내지 않는다. 스킬을 비울 때는 `[]`, 간격이나 한 번짜리로 바꿀 때는 `grace_minutes: null`을 함께 보낸다. 끝난 예약의 일정은 `PUT`하지 않는다. 지난 한 번짜리에는 `resume`을 부르지 않는다.
- 만들기는 `POST /api/cron/jobs`의 `paused: true`를 쓴다(`jobs/paused/{draft_id}`는 1.0.2에 없다). 이유는 `HEJO app:<한 번 쓰는 번호>`다. 순서는 만들기 → 일곱 칸 `PUT` → 대화 연결 → `resume`이다. `pinned`와 `model`을 한 `PUT`에 넣지 않는다.
- 저장된 도구 목록이 `[]`이면 `null`로 되돌릴 수 없다. 이때 `직원 설정 그대로`를 고르면 그 직원의 켜진 도구 이름을 모두 적어 보내고 그렇게 알린다.
- 일정은 `every 30m`, ISO 시각, cron식 다섯 칸 중 하나로만 보낸다.

| 시안 칸 | Hermes 값 |
| --- | --- |
| 할 일, 이름, 일정, 시간대 | `prompt`, `name`, `schedule`, `timezone` |
| 받을 곳 | HEJO 대화는 연결 표. 나머지는 `deliver`(쉼표). HEJO 대화만 고르면 `local` |
| 실패하면, 머리말, 답장 | `failure_deliver`*, `wrap_response`, `attach_to_session`* |
| 스킬, 지난 결과, 다른 예약 | `skills`, `context_from`의 `self`, `context_from`의 예약 번호 |
| 바뀔 때만, 스크립트, AI 없이, 파이썬, 폴더 | `monitor_url`*·`monitor_script`*, `script`, `no_agent`, `interpreter`*, `workdir` |
| 제공자, 모델, 지금 모델로 고정, 주소, 생각 깊이, 도구 | `provider`, `model`, `pinned`*, `base_url`, `reasoning_effort`*, `enabled_toolsets` |
| 놓쳤을 때, 늦어도 되는 시간, 횟수 | `catch_up`, `grace_minutes`, `repeat` |

`*`는 고치기로만 저장되는 칸이다.

**한 번짜리 사본**(덧붙여 실행, 시각 정하기): 원래 예약의 설정을 모두 복사한다. 일정은 ISO 시각, `repeat`는 1, 이름은 `<이름> (한 번)`, 같은 대화에 연결한다. `grace_minutes`, `origin`, `monitor_state`는 복사하지 않는다(한 번짜리에 `grace_minutes`가 있으면 400). `context_from`의 `self`는 원래 예약 번호로 바꾼다. 덧붙여 실행의 시각은 지금부터 30초 뒤다.

### 4.3 계약에 더하는 것
`contract:` 커밋은 `docs/api-contract.md`와 `docs/api-examples/`만 고친다.

- 1.1절: 앱이 부르는 cron REST(선택), 플러그인이 쓰는 `cron.manage`, `hermes cron` 명령, `list_cron_job_runs`.
- 1.12절: `매일 예약은 Hermes 예약으로 만든다`로 바꾼다. 아티팩트 문단은 유지한다.
- 1.9.1절: `hejo_head`의 예약 동작 8개. 9.3절: 예약 결과를 맥락에 넣는 예외. 10절: 표 두 개. 12·14·15절.

플러그인 경로 8개(경로 표 117 → 125행):

| 경로 | 요청 → 응답 |
| --- | --- |
| `GET /schedules` | → `{"schedules": [ScheduleLink], "moving": int}`. `moving`은 아직 옮기지 못한 매일 예약 수 |
| `PUT /schedules/{agent_profile}/{job_id}` | `{name?, topic_id?: str 또는 null, pause_note?, paused_at?, seen_execution_id?}` → `ScheduleLink` |
| `GET /schedules/{agent_profile}/{job_id}/notepad` | → `{"notes": [{key, value, updated_at, editable}]}` |
| `PUT /schedules/{agent_profile}/{job_id}/notepad` | `{key, value: str 또는 null}` → 위와 같음. `null`은 지우기 |
| `POST /schedules/{agent_profile}/{job_id}/cancel` | `{reason}` → `{"cancelled": bool}` |
| `POST /schedules/{agent_profile}/{job_id}/rearm` | `{at}` → `{"next_run_at": ts}` |
| `GET /schedules/{agent_profile}/incidents` | → `{"incidents": [{id, state, job_id, failure_type, first_seen_at, last_seen_at, error}]}` |
| `POST /schedules/{agent_profile}/incidents/{incident_id}/ack` | → `{"id", "state": "closed"}` |

- `ScheduleLink`: `{profile, job_id, name, destination: "topic"|"none"|"lost", topic_id, pause_note, paused_at, seen_execution_id}`. `topic_id: null`은 연결 끊기, 키가 없으면 그대로다.
- 대화는 그 직원이 구성원인 프로젝트의 주제이거나 관제실이어야 한다. 고객 주제와 보관한 주제는 `409`다.
- 오류는 있는 코드를 쓴다: `invalid_request`, `invalid_value` 400, `profile_not_found`, `not_found`, `topic_not_found` 404, `conflict`, `topic_archived` 409, `hermes_error` 502(지원 안 함 포함), `hermes_unavailable` 503.
- `Message.schedule?`: `{profile, job_id, name, ok}`. 예약 결과 글에만 있고 나머지는 키를 뺀다. 옛 앱은 무시한다.
- 새 이벤트는 만들지 않는다. 결과는 `message.created`로 온다.

### 4.4 DB (스키마 번호 4 유지, 더하기만)

```sql
CREATE TABLE IF NOT EXISTS schedule_jobs (
  key TEXT PRIMARY KEY,                -- 'daily:<옛 id>' | 'msg:<메시지 id>[:<내용 해시>]' | 'job:<profile>:<job_id>'
  profile TEXT NOT NULL, job_id TEXT,  -- 만드는 중이면 job_id가 비어 있다
  owner TEXT NOT NULL,                 -- chat | head | app
  state TEXT NOT NULL,                 -- making | created | ready
  name TEXT NOT NULL, draft TEXT,      -- 만들 내용(JSON). 옮긴 행은 옛 행의 원문도 담는다
  wants_topic INTEGER NOT NULL DEFAULT 0,
  topic_id TEXT REFERENCES topics(id) ON DELETE SET NULL,
  since TEXT NOT NULL, pause_note TEXT, paused_at TEXT, seen_execution_id TEXT,
  UNIQUE(profile, job_id));
CREATE TABLE IF NOT EXISTS schedule_results (
  profile TEXT NOT NULL, run_key TEXT NOT NULL, job_id TEXT NOT NULL,
  topic_id TEXT REFERENCES topics(id) ON DELETE CASCADE,
  message_id TEXT, name TEXT NOT NULL, ok INTEGER NOT NULL, at TEXT NOT NULL,
  PRIMARY KEY(profile, run_key));
```

`wants_topic = 1`인데 `topic_id`가 비어 있으면 받을 대화가 지워진 것이다. `run_key`는 `cron_execution_id`, 없으면 실행 세션 id다. `message_id`에는 외래 키를 걸지 않아 사용자가 결과 글을 지워도 행이 남고 다시 들어가지 않는다.

### 4.5 만들기와 옮기기 (`maker.py`)

채팅, 헤드, 옮기기가 같은 순서를 쓴다. 같은 `key`는 한 번만 만든다.

1. `making` 행을 적는다.
2. Hermes에 멈춘 채 만든다. 멈춘 이유에 `HEJO <key>`를 적는다. 그 전에 목록에서 같은 이유의 예약을 찾고, 있으면 그것을 쓴다(명령은 됐는데 답을 못 받은 경우).
3. 목록을 다시 읽어 예약 번호와 이유가 맞는지 본다.
4. 한 트랜잭션에서 `created`로 바꾸고 번호를 적는다. 옮기기라면 이때 `daily_jobs`의 옛 행을 지운다.
5. 켠 뒤 다시 읽어 켜졌으면 `ready`로 바꾼다. 켜기에 실패하면 다음 점검 때 다시 한다.

- **첫 실행일(‘내일부터’)**: `draft.first`가 다음 차례보다 뒤이면 4번에서 멈춘 채 두고 `first − 24시간`이 지난 뒤 켠다. 그동안 `pause_note`에 첫 실행일을 적고 켜면 지운다. 옮기기는 옛 행의 `due`가 다음 차례와 다르면 그날까지 시작하지 않는다.
- `created` 행의 예약이 이미 켜져 있거나 멈춘 이유가 `HEJO <key>`가 아니면 사용자가 다룬 것으로 보고 `ready`로만 바꾼다.
- 4번 전에는 옛 실행기만, 뒤에는 Hermes만 실행하므로 두 번 돌지 않는다. 예정 시각 앞뒤 10분에는 옮기지 않는다. 그래도 켜기가 늦어 그날 시각을 넘기면 원래 대화에 `오늘 예약은 건너뛰었어요. 다음 실행은 …`을 한 번 적는다.
- 옮긴 예약: cron식 `분 시 * * *`, `--timezone Asia/Seoul`, `--deliver local`, `--grace-minutes`는 그 시각부터 자정까지 남은 분, 작업 폴더는 프로젝트 폴더다. 할 일에 `검색`, `뉴스`, `기사`가 있으면 `웹 검색으로 확인하고 출처 링크를 함께 적어 줘`를 한 줄 더한다.
- 보관한 주제나 빠진 직원의 옛 행은 옮기지 않고 둔다. 옛 실행기도 지금처럼 건너뛴다.
- 대화가 지워진 `chat` 예약은 점검 때 Hermes에서 지운다. 예약 화면에서 `PUT`한 예약은 `owner`가 `app`이 되어 지우지 않는다.
- Hermes에서 사라진 예약의 행은 직원이 일치하는 완전한 목록에서 두 번 연속 없고, 넣지 않은 결과도 없을 때 지운다.

옮긴 예약은 매번 새 세션에서 돌아 이전 대화의 맥락을 모른다. 채팅 답과 CHANGELOG에 적는다.

### 4.6 결과 넣기 (`results.py`)
- 30초마다 연결된 예약만 직원별로 묶어 읽는다. DB 쓰기와 이벤트는 웹 루프에서, 읽기와 명령은 다른 스레드에서 한다.
- `end_reason`에 따라: `cron_complete`는 마지막 답(침묵이면 행만), `cron_incomplete_no_output`은 실패 글, `cron_suppressed`와 모르는 값은 행만 적고 로그에 사유 코드를 남긴다.
- 대화 연결이 바뀌면 `since`가 그때로 바뀐다.
- `ended_at`이 있고 시작이 `since` 이후인 실행만 다룬다. 메시지, `schedule_results` 행, 주제 시각 갱신을 한 트랜잭션으로 적은 뒤 `message.created`, `agent.status`, `topic.updated`를 낸다.
- 침묵 답과 보관한 대화의 결과는 `message_id` 없이 행만 적는다.
- 한 예약의 실패가 다른 예약을 막지 않는다. 로그에는 번호와 사유 코드만 남긴다.

### 4.7 헤드 도구
`schedule_list`, `schedule_add`, `schedule_change`, `schedule_pause`, `schedule_resume`, `schedule_run`, `schedule_stop`, `schedule_remove`. `dev_*`와 같은 틀이다. `when`은 cron식, ISO 시각, `every 3h` 중 하나이고 시간대는 서울이다. 직원을 안 적으면 헤드, 대화를 안 적으면 지금 주제다. `HEAD_GUIDE_GEN`은 7 → 8이다. `schedule_run`은 `hermes cron run`을 따로 떼어 실행하고 바로 답한다. 떼어 실행한 명령은 3시간이 넘으면 끝내고, 같은 예약이 이미 떼어 실행 중이면 새로 띄우지 않는다. 멈춘 예약이면 먼저 켜라고 답한다. 같은 요청 판별 키는 `msg:<메시지 id>:<정규화한 직원·일정·할 일의 해시>`다.

### 4.8 갈래 사이에 먼저 고정할 이름

```python
# hermes_cron.py. 모든 함수의 첫 인자는 profile. 실패는 HermesError / HermesUnavailable / HermesUnsupported
class HermesCron:
    def jobs(profile) -> list[CronJob]          # id name schedule next_run_at last_run_at last_status enabled state paused_at paused_reason
    def create(profile, draft: CronDraft, reason: str) -> str   # 항상 멈춘 채
    def edit(profile, job_id, changes: dict) -> None
    def pause(…) / resume(…) / remove(profile, job_id) -> None
    def run(profile, job_id) -> None             # 떼어 실행
    def cancel(profile, job_id, reason: str) -> bool
    def rearm(profile, job_id, at: str) -> str
    def notes(profile, job_id) -> list[CronNote]; def set_note(profile, job_id, key, value: str | None) -> None
    def incidents(profile) -> list[CronIncident]; def ack(profile, incident_id) -> bool
    def runs(profile, job_id, limit) -> list[CronRun]   # key session_id started_at ended_at end_reason text
class Schedules:   # service.schedules
    async def make(key, profile, draft, topic_id, owner) -> Made   # job_id next_run_at
    async def listed(topic_id, profile) -> list[Row]; async def tick() -> None
    def message_mark(message_id) -> dict | None
```

```swift
// HejoCore/Models/ScheduleModels.swift: ScheduleJob, ScheduleRun, ScheduleDraftPayload, ScheduleChanges, DeliveryTarget,
//   ScheduleBlueprint, ScheduleLink, ScheduleNote, ScheduleIncident, ScheduleError
protocol ScheduleService: Sendable {}        // Hermes REST. ScheduleClient가 구현
protocol ScheduleLinkService: Sendable {}    // 플러그인 8개 경로. ScheduleLinkClient가 구현
// HejoApp/Schedule/ScheduleContracts.swift: SchedulePhase, ScheduleListState, ScheduleDetailState, ScheduleWeekState,
//   ScheduleTemplatesState, ScheduleCheckState, ScheduleDraft, ScheduleAction, ScheduleHost
// Schedule/Logic 서명: ScheduleRule(말 ↔ 일정 문자열), ScheduleOccurrences.between(_:from:to:), ScheduleSentence.read(_:now:), ScheduleStatus.of(_:link:pending:now:)
```

화면은 값과 `send(ScheduleAction)`만 받는다. 서버 호출과 판정은 `ScheduleModel`만 한다. 늦게 온 응답은 회차 번호로 버린다. 화면이 보이면 30초마다, 실행 중인 예약이 있으면 5초마다 목록을 읽는다. 앱이 계산할 수 없는 cron식은 `next_run_at`만 보인다.

## 5. 기존 경로 판정

| 경로 | 판정 |
| --- | --- |
| `service.natural`의 매일 예약 | 바꿈. `daily_jobs` 대신 `Schedules` |
| `service.tick_daily` | 유지. 아티팩트 행, 아직 옮기지 못한 행, 금고 정리 |
| `daily_jobs` 표 | 유지. 지우지 않는다 |
| `artifacts/repo.py` | 유지 |
| `machines.py:_run_cli` | 유지. 종료 코드가 필요하므로 예약은 자기 실행 함수를 둔다 |
| `NotificationPolicy.swift`, `push/rules.py` | 더함. 두 곳의 문구를 대조하는 시험을 함께 고친다 |

## 6. 위험도와 되돌리기

고위험이다: 자료 이관, 저장 구조 추가, 두 실행기의 전환. 이 부분(4.5, 4.6절)은 코드를 쓰지 않은 읽기 전용 하위 에이전트가 계획과 코드를 따로 대조한다. 이것을 다른 모델의 독립 검증이라고 쓰지 않는다.

되돌리기: 앱과 플러그인을 0.8.14로 바꾸면 같은 DB가 열린다. 옮긴 예약은 Hermes에서 계속 돌지만 결과는 Hermes에만 남는다. 옛 실행기에는 옮긴 행이 없어 두 번 실행되지 않는다. 옛 행의 원문은 `schedule_jobs.draft`에 있다.

## 7. 수락 시험

상태는 모두 `명세`다. 기대값은 구현 결과가 아니라 오른쪽 근거에서 정한다.

| 시험 | 확인할 것 | 기대값 근거 | 담당 |
| --- | --- | --- | --- |
| T1 REST 통신 | 경로·쿼리·본문, 404 네 종류, 424, 409, 503, 시간 초과, 안 읽는 칸 | 계약 예시, 1절 소스 | C1 |
| T2 모델 | 01-03, 02, 03-02·03·04, 04 전부. 늦은 응답, 두 번 누르기, 끊김 | 3절, 4.2절 | M1 |
| T3 시간 | 문장 60개 이상, 반복별 실행 시각, 시간대, 여름 시간, 월말, 계산 못 하는 식 | 사람이 먼저 적은 표 | L1 |
| T4 화면 | 실제 창에서 단추마다 동작, 어둡게·밝게 그림, VoiceOver 이름 | `design.html`, 2절 | V1~V4 |
| T5 Hermes 접점 | 명령 인자(`-`로 시작하는 할 일, 줄바꿈, 따옴표), 출력 해석, 종료 0인데 실패, 시간 초과, 다른 직원 목록 거절 | `hermes_cli/cron.py`의 출력문 | P1 |
| T6 연결·경로 | 8개 경로의 성공과 오류, 옛 DB에 표 더하기, 옛 플러그인의 쓰기 | 4.3, 4.4절 | P2 |
| T7 만들기·옮기기 | 1~5단계의 앞뒤마다 끊고 다시 시작 → 예약 1개, 하루 실행 1번. 10분 창, 자정, 켜기 실패, 연결 안 됨 | 4.5절 | P3 |
| T8 결과 | 05 전부. 같은 실행 두 번, 지운 뒤, 재시작, 보관, 지운 대화, 침묵, 실패, `since` 앞 | 4.6절 | P4 |
| T9 채팅 | 06-03·04, 관리 입력이 아닌 경우, 헤드가 쓴 글 거절 | 계약 1.12절 | P5 |
| T10 헤드 도구 | 07-01·02 | 4.7절 | P6 |
| T11 격리 Hermes | `v1.0.2`, `v1.0.6`에서 만들기 → 고치기 → 켜기 → 실행 → 결과가 대화에 → 답장 때 맥락 → 중지 → 지우기. 메모장, 문제 기록, 되살리기, 매일 예약 옮기기 | 가짜 모델이 준 답과 받은 요청 | E1 |
| T12 실제 앱 | 가짜 서버로 시안의 단추를 하나씩. 관제실 말하기 칸과 돌아오기 | `design.html` | 통합 |
| T13 사용자 Mac | 실제 직원과 메신저 | 새 앱 설치 뒤 | 사용자 |

통합 뒤 한 번씩: HejoCore `swift test`, `scripts/test-app.sh`, `scripts/test-plugin.sh`, `check-examples.py`, `check-private.sh`와 `--self-test`. 무거운 시험은 공용 도구 `test-host`로 돌리고 화면 시험은 이 컴퓨터에서 한다. T11은 `check-compat.sh`로만 돌린다.

## 8. 작업 나누기

**먼저 통합 담당이 두 커밋을 만든다.**
1. `contract:` 커밋(4.3절).
2. 뼈대 커밋: 4.8절의 자료형과 빈 구현, 표 두 개, 경로 등록, 점검 고리 연결, `Message.schedule`, 알림 규칙, 맥락 예외, `hermes_surface.json`, 화면 껍데기와 공용 부품, 시험 지원. 전체가 빌드되고, 두 통신 프로토콜의 메서드 서명과 `ScheduleAction`의 경우가 모두 들어 있어야 갈래를 시작한다. 예시 재생 시험은 새 예시를 이름으로 보류하고(HejoCore에는 `plugin/` 보류 집합을 새로 둔다) 통합 때 되살려 집합이 비었는지 단정한다. 고정 수(HejoCore 66·30·36·117·420·446·17·8, 플러그인 428·117·17)는 고치기 전에 다시 읽는다.

**그 뒤 갈래를 동시에 시작한다.** E1만 P1 뒤에 시작한다.

| 갈래 | 맡는 일 | 난이도 | 완료 조건 |
| --- | --- | --- | --- |
| C1 | REST와 플러그인 통신 | 보통 | T1 |
| M1 | 상태, 만들기 순서, 사본, 되돌리기, 새로 읽기 | 어려움 | T2 |
| L1 | 일정, 문장 읽기, 상태 판정 | 어려움 | T3 |
| V1 | 안내판, 목록, 주간 | 보통 | T4 해당분 |
| V2 | 상세와 그 안의 작은 창들 | 보통 | T4 해당분 |
| V3 | 다섯 칸 창 | 어려움 | T4 해당분 |
| V4 | 견본 16종, 점검 | 보통 | T4 해당분 |
| P1 | Hermes 접점 | 어려움 | T5 |
| P2 | 연결 표와 경로 | 보통 | T6 |
| P3 | 만들기와 옮기기 | 어려움 | T7 |
| P4 | 결과 넣기 | 어려움 | T8 |
| P5 | 채팅 예약 전환 | 보통 | T9 |
| P6 | 헤드 도구 | 보통 | T10 |
| E1 | 격리 Hermes 시험 | 어려움 | T11 도구가 돌고 실패를 실패로 보고 |

**갈래별 담당 파일.** `A`=apps/macos/HejoApp/Sources/HejoApp, `T`=apps/macos/HejoApp/Tests/HejoAppTests, `C`=apps/macos/HejoCore, `P`=plugin/hejo_app.

| 갈래 | 파일 |
| --- | --- |
| C1 | `C/Sources/HejoCore/Network/{ScheduleClient,ScheduleLinkClient}.swift`, `C/Tests/HejoCoreTests/{ScheduleClientTests,ScheduleLinkClientTests}.swift` |
| M1 / L1 | `A/Schedule/Model`, `T/Schedule/Model` / `A/Schedule/Logic`, `T/Schedule/Logic` |
| V1 | `A/Schedule/Views/{Board,List,Week}`, `T/Schedule/Views/{Board,List,Week}` |
| V2 / V3 / V4 | `Views/Detail` / `Views/Editor` / `Views/{Templates,Check}` (`A`와 `T` 모두) |
| P1 | `P/hermes_cron.py`, `plugin/tests/test_hermes_cron.py` |
| P2 | `P/schedules/api.py`, `plugin/tests/schedules/{test_book,test_api}.py` |
| P3 / P4 | `P/schedules/maker.py`, `tests/schedules/test_maker.py` / `P/schedules/results.py`, `tests/schedules/test_results.py` |
| P5 | `P/{service,natural_schedule,natural_control,hire}.py`, `tests/{test_natural_schedule,test_natural_integration,test_vault_history,test_topic_delete}.py` |
| P6 | `P/head/{tool,types,__init__,recall}.py`, `P/head_schedule.py`, `tests/head/{test_tool,test_tool_dev,test_tool_schedule}.py` |
| E1 | `scripts/hermes/`의 호환 검사 파일 |

**sharedFiles**(통합 담당만): `docs/`, `CHANGELOG.md`, `P/{store,engine,runtime,api,views,context_attach,constants,errors}.py`, `P/hermes_surface.json`, `P/push/rules.py`, `P/schedules/{__init__,book}.py`, `plugin/tests/{fake_hermes,fake_cron,harness,test_contract_examples,test_hermes_boundary,test_push}.py`, `plugin/tests/schedules/{__init__,conftest}.py`, `C`의 `Models/{ScheduleModels,Resources}.swift`와 `ContractExampleTests.swift`, `A/Schedule/{ScheduleContracts,ScheduleView}.swift`, `A/Schedule/Parts`, `A/Schedule/Views/Talk`, `A/Settings/Logic/NotificationPolicy.swift`, `A/Terminal`, `T/Schedule/*.swift`, `T/Terminal`, `T/Settings`, `scripts/ui-smoke`.

갈래가 공유 파일을 바꿔야 하면 고치지 않고 보고한다.

각 하위 에이전트 지시에 넣을 말: `담당 파일은 Write/Edit로만 수정한다. 셸로 파일을 고치지 않는다.` 커밋과 푸시도 하지 않는다.

통합 순서: P1·P2 → P3·P4 → P5·P6 → C1·L1 → M1 → 화면 → 메뉴와 창 연결 → 예시 되살리기 → 전체 점검 → 6절의 대조 → 커밋 → 푸시 승인 요청.

## 9. 금지

Hermes 본체 수정, 실제 `~/.hermes`의 자료 접근, 호스트 `hermes` 명령과 9119 사용, `VERSION` 변경, `git push`, `daily_jobs` 표 삭제, `design-drafts/hejo-mockup-v23.html` 수정, 다른 작업의 변경 정리.

## 10. 다른 작업과 겹침

아직 main에 없는 브랜치 가운데 `hejo/approval-report-fix`(커밋 2개)만 `engine.py`, `service.py`와 아이폰 알림 쪽을 고친다. 통합 전에 main을 다시 받아, 들어왔으면 합친 뒤 전체 시험을 다시 한다.

## 11. 미확정과 처리

| 확인 못 한 것 | 처리 |
| --- | --- |
| 명령의 출력 문구가 1.0.2에서도 같은지(쓰는 옵션과 `cron.manage` 목록 칸은 두 판에 모두 있음을 확인했다) | E1이 확인. 다르면 그 판에서는 해당 기능만 `지원 안 함` |
| 실제 환경에서 `trigger`가 바로 답하는지 | 어느 쪽이든 되게 만든다(04 AC-01) |
| 떼어 실행한 `hermes cron run`이 웹앱이 꺼져도 끝나는지 | E1이 확인. 안 되면 헤드의 `지금 실행`은 4.2절의 한 번짜리 사본으로 바꾼다 |
| 답장 때 직원이 결과를 실제로 받는지 | E1이 가짜 모델이 받은 요청으로 확인 |
| Hermes 1.0.7 이상 | 확인 안 함. 업데이트 전 호환 검사로 본다 |

옮기기(4.5절)가 격리 시험에서 하나라도 어긋나면 옮기기를 켜지 않고 사용자에게 보고한다. 나머지 화면은 옮기기 없이도 동작한다.

## 12. 결과 (2026-12-25)

계획의 14갈래를 모두 합쳤다. 계획과 달라진 것과, 만들면서 찾아 고친 것만 적는다.

### 계획과 달라진 것

- **금융 공간의 매일 예약은 옮기지 않는다.** 가계부 도구 `hejo_finance`는 금융 주제의 세션에서만 되는데 Hermes 예약은 새 세션에서 돈다. 옮기면 매일 거절된다. 새로 만드는 것도 HEJO 실행기에 두며 예약 화면에는 나오지 않는다(계약 1.12절).
- **헤드의 예약에서는 `hejo_head`를 쓸 수 없다.** 같은 까닭이다. 헤드의 매일 예약은 사용자 결정(하나로 합치기)대로 옮기고, 새로 만들 때 확인 글에서 미리 알린다.
- 답 보기는 실행 목록의 `preview`(할 일의 앞부분이다)가 아니라 그 실행의 세션에서 마지막 답을 읽는다.
- 사용자가 중지한 실행과 모델이 답하지 못한 실행은 성공한 답으로 넣지 않는다. 둘은 세션에서는 같아 보여 실행 장부의 상태로 가린다.

### 만들면서 찾아 고친 것

- HEJO가 만들기 도중 꺼지면 Hermes의 만들기 명령은 계속 돌아, 다시 켠 HEJO가 하나 더 만들 수 있었다. 5분 동안은 찾기만 한다.
- 예약을 지우기 직전에 끝난 결과와 `건너뛰었어요` 안내가 사라질 수 있었다. 대화에 넣을 때까지 DB에 남긴다.
- `내일부터` 예약이 기다리는 동안 시각을 늦추면 하루 먼저 돌았다. 첫 실행일은 두고 시각만 따라간다.
- 목록에서 다른 묶음으로 옮겨 간 줄이 옛 상태로 남았다. 실제 앱에서 눌러 보다 찾았다. 줄의 식별자에 묶음을 넣었다.

### 남은 점

- 직원을 빼도 그 직원의 Hermes 예약은 계속 돈다. 예약 화면에서 지워야 한다.
- 헤드에게 같은 예약을 새 메시지로 다시 부탁하면 하나 더 생긴다. 같은 메시지의 재시도는 하나만 만든다.
- 메모장은 명령으로만 되어 읽고 쓰는 데 몇 초 걸린다.
- 0.8.14로 되돌리면 옮긴 예약은 Hermes가 계속 돌리지만 결과가 대화에 들어오지 않는다. 첫 실행일을 기다리던 예약은 다시 올릴 때까지 멈춰 있다. 다시 올리면 그동안의 결과가 한꺼번에 들어온다.
- 확인하지 못한 것: 메신저로 실제 보내기, 실제 모델, VoiceOver, 실제 한글 입력기, Hermes 1.0.7 이상.
