# hejo-v1-4 구현 보고: 갈래 P(플러그인)

- 배정: 작업 717fd906-8649-4e04-a421-935192f80435 · 세대 1 · 갈래 P · 전달 0049ec9d-2d69-4943-87d4-ac4ec77d5036
- 시작 시점: `git rev-parse HEAD` = `fb04ac418724ac7a07975e71a9b639ccaec548ce`(브랜치 `hejo/v1`), `git status --short` = `?? docs/changes/hejo-v1-4/impl-report-k.md`.
- 스테이징·커밋은 하지 않았다(지휘 대화가 `feat(plugin):` 커밋을 만든다). 계약·예시·앱·`scripts/`·인계서는 고치지 않았다. DB 스키마(버전 3)·`contract_version`·이벤트 종류·상태 단어는 그대로다.

## 1. 바꾼 파일

| 파일 | 내용 |
| --- | --- |
| `plugin/hejo_app/constants.py` | `CUSTOMER_CARD_APPROVE_LABEL = "승인"` |
| `plugin/hejo_app/status.py` | 고객 카드 대기 판정 `card_waits`(유일한 자리)와 그 결과를 쓰는 `card_wait_author`·`pending_card_topics`. `topic_status_map`의 `HOLDING` 1순위에 카드 대기 추가, `agent_status`의 `HOLDING`에 "보관되지 않은 카드 대기 주제의 카드 작성자" 추가 |
| `plugin/hejo_app/announce.py` | `topic(topic_id, *, takeoff_allowed=True)`(가져오기 경로의 이륙 예외), `card_author(topic_id)`(카드 대기 작성자의 `agent.status` 재알림), `recorded_holding(project_id, topic_id)`(마지막으로 `HOLDING`이라 알린 직원 재알림) |
| `plugin/hejo_app/customer_channel.py` | `_import`: 자동 보관 해제 때 `card_author` → `topic(takeoff_allowed=False)`, 새 메시지를 모두 넣은 뒤 `agent`(앞 카드 작성자·연결 프로필) → `topic(takeoff_allowed=False)` |
| `plugin/hejo_app/service.py` | `archive_topic`·`unarchive_topic`: `announcer.card_author`를 `announcer.topic`보다 먼저. `list_pending`: `card_topics`(항상), `truncated`는 둘 중 하나라도 잘리면 참 |
| `plugin/hejo_app/engine.py` | `_after_send`: 사용자 메시지 뒤 `announcer.topic` 전에 `announcer.recorded_holding` (아래 2절 4번) |
| `plugin/tests/test_hv14_card_holding.py` | 새 파일. T-P1~T-P8, T-P10, T-P11 + 11.4절 2항 순서 시험 |
| `plugin/tests/test_stage10_sync.py` | 옛 계약 시험 1개 교체, 카드가 상태를 바꾸지 않는다고 전제하던 시험 4개 기대값 수정(6절) |
| `plugin/tests/test_stage10_connected_at.py` | 같은 이유로 시험 1개 기대값 수정(6절) |
| `plugin/tests/test_contract_examples.py` | `_prepare`에 `pending-list-ok.json` 앞 상태 추가(5절) |
| `docs/changes/hejo-v1-4/impl-report.md` | 이 보고서 |

## 2. 설계 요점

1. **판정 위치.** `status.card_waits(store, project_id=None, topic_id=None)` 한 곳이 판정한다. 범위(전체·프로젝트·주제 하나)의 주제를 `topics JOIN messages`와 `m.seq = (SELECT MAX(seq) ...)` **한 번의 조회**로 읽고(기존 `UNIQUE(topic_id, seq)` 색인을 쓴다), `card`가 있는 행만 Python에서 `next` 배열에 `CUSTOMER_CARD_APPROVE_LABEL`이 정확히 들어 있는지 본다. 결과는 `CardWait(topic_id, project_id, author_profile, archived, created_at)`이다. 보관 여부와 무관하게 판정하고 `archived`는 결과에 담아 부르는 쪽이 쓴다.
   - 주제 상태: `topic_status_map`이 그 결과를 `holding` 집합에 더한다(허락 대기와 같은 1순위). `pending_count`는 그대로다.
   - 직원 상태: `agent_status`가 "대기 중인 허락 **또는** 보관되지 않은 카드 대기 중 `author_profile == 이 직원`"이면 `HOLDING`.
   - `GET /pending`: `pending_card_topics`가 보관되지 않은 것을 주제 `(created_at, topic_id)`로 정렬하고, `service.list_pending`이 `kind`면 `[]`, 앞에서 `PENDING_MAX_ITEMS`개로 자른다. `items`와 별도로 계산하므로 두 목록에 같은 주제가 나올 수 있다.
   - 다른 파일에는 `승인` 비교가 없다(`grep`으로 확인). `topic_busy` 조건은 바꾸지 않았다.
2. **이륙 예외.** `Announcer.topic`에 키워드 `takeoff_allowed`(기본 `True`)를 두고 `takeoff = takeoff_allowed and <기존 조건>`으로 했다. `takeoff`가 거짓이면 기존 코드대로 `topic_departures`에 넣지 않으므로 `GET /summary`의 `departed_today`도 늘지 않는다. 가져오기 경로(`customer_channel._import`의 두 호출, 자동 보관 해제 포함)만 `False`를 넘긴다. 사장 전송 경로(엔진)는 그대로라 카드 대기가 아닌 상태로 전달이 끝나면 이전처럼 이륙이다.
3. **가져오기 알림 순서.** 보관된 주제에 새 대상 행이 있으면 `archived = 0` → `card_author`(보관 당시 마지막이 승인 카드면 작성자가 다시 `HOLDING`) → `topic(unarchived)`. 그다음 새 메시지를 넣기 전의 카드 대기 작성자(`before`)를 기억하고, 메시지를 모두 넣은 뒤 `before`와 연결 프로필에 `announcer.agent`(같으면 한 번) → `topic`. `announcer.agent`는 바뀔 때만 이벤트를 내므로 바뀌지 않으면 조용하다.
4. **엔진 한 줄 추가(인계서 4절 예상과 다름).** 인계서는 "사장이 보내는 경로(`engine.py`)는 이미 `agent` → `topic` 순서라 고칠 필요가 없을 것"으로 보았다. 그런데 사용자 메시지 직후의 `_after_send`는 `announcer.topic`만 불러서, 카드 대기뿐인 `HOLDING` 주제에 `승인`을 보내면 `topic.updated(BOARDING)`이 직원의 `agent.status`(HOLDING → BOARDING)보다 먼저 나갔다. 계약 11.4절 2항(커밋 `fb04ac4`)은 이때 `agent.status`가 먼저라고 정한다. 그래서 `_after_send`가 `topic` 전에 `announcer.recorded_holding(project_id, topic_id)`를 부른다. 이 메서드는 그 프로젝트에서 마지막으로 `HOLDING`이라 알린 직원만 다시 계산하므로, 허락 대기 때문에 `HOLDING`인 직원은 그대로(이벤트 없음)이고 일반 전송(직원이 `HOLDING`이 아님)의 이벤트 순서는 바뀌지 않는다. 판정 조건을 다시 쓰지 않는다(기록된 상태와 `status.agent_status`만 쓴다). 시험: `test_sending_to_card_waiting_topic_emits_agent_status_before_boarding`(이 줄을 빼면 실패함을 확인했다).
5. **보관·보관 해제.** `archived` 값을 바꾼 직후 `card_author` → `topic`. 판정이 보관 여부와 무관하므로 보관된 주제의 작성자도 찾을 수 있고, `agent_status`가 보관을 반영해 `STANDBY`/`HOLDING`으로 바뀐다.

## 3. 시험 ID별 시험 함수(`plugin/tests/test_hv14_card_holding.py`)

| ID | 시험 함수 |
| --- | --- |
| T-P1 | `test_tp1_approval_card_makes_topic_and_project_holding_and_moves_counts` |
| T-P2 | `test_tp2_last_message_without_approve_button_is_departed[opinion_close_card / empty_next_card / text_only / unreadable_board]`, `test_tp2_user_message_after_approval_card_is_not_holding` |
| T-P3 | `test_tp3_event_order_when_import_makes_card_waiting` |
| T-P4 | `test_tp4_sending_approve_boards_then_departs_with_takeoff_and_later_buttonless_card_changes_nothing` |
| T-P5 | `test_tp5_import_from_holding_to_departed_is_not_a_takeoff` |
| T-P6 | `test_tp6_approval_card_during_delivery_is_holding_and_stays_holding_without_takeoff` |
| T-P7 | `test_tp7_member_holding_archive_and_unarchive` |
| T-P8 | `test_tp8_pending_card_topics_order_filters_archive_and_both_lists` |
| T-P10 | `test_tp10_revive_with_text_row_event_order`, `test_tp10_revive_with_approval_card_keeps_holding_without_more_status_events` |
| T-P11 | (가) `test_tp11a_same_created_at_orders_by_topic_id`, (나) `test_tp11b_exactly_max_card_topics_is_not_truncated`, (다) `test_tp11c_one_more_than_max_is_truncated_to_the_first_200` |
| T-P9 | `plugin/tests` 전체(7절) |
| (추가) 11.4절 2항 | `test_sending_to_card_waiting_topic_emits_agent_status_before_boarding` |
| (추가) 상수 | `test_approve_label_constant` |

시험 쓰기에서 정한 것(기대값은 표 그대로다):

- T-P2의 "승인 카드 뒤에 사용자 메시지가 마지막": 실제 전송은 전달이 `running`이 되는 즉시 직원 답(`streaming`) 메시지를 만들어 그것이 마지막이 되므로, 사용자 메시지가 마지막인 순간을 `Seeder.user_message`로 직접 만들고 `GET /topics/{id}`로 확인했다.
- T-P6의 "전달이 도는 중"은 `FakeHermes.script(Wait(Gate))`로 턴을 멈춰 두었다.
- T-P8의 "허락 대기와 카드 대기가 함께": 주제 B에 실제 전송 → 대역 Hermes의 `Approval` → 대기 중에 승인 카드를 가져온다. 끝에 허락에 응답하고 전달을 끝낸다.
- T-P11의 200·201개 주제는 상수를 바꾸지 않고 `FakeCustomerSessions.add_session(..., with_card=True)`로 실제 고객 세션을 만들어 가져오기로 만들었다. (나)는 100개씩, (다)는 101개씩 두 주기에 나누고 사이에 시계를 1초 옮겨, 기대 순서가 `created_at`과 `topic_id` 두 키에 모두 걸리게 했다. 기대 순서는 DB의 `(created_at, id)` 정렬로 정하고 201번째 id가 없음을 확인한다.
- 두 가지 변이로 시험이 실제로 잡는지 확인했다: `takeoff_allowed`를 무시하면 T-P5·T-P10(글 행) 실패, 엔진의 `recorded_holding` 줄을 빼면 11.4절 2항 시험 실패. 둘 다 되돌렸다.

## 4. 실행한 명령과 결과(저장소 최상위)

| 명령 | 결과 | 종료 코드 |
| --- | --- | --- |
| `uv run --directory plugin --with pytest python -m pytest -q tests/test_hv14_card_holding.py` | 19 passed | 0 |
| `uv run --directory plugin --with pytest python -m pytest -q -rs tests` | **736 passed, 3 skipped**(건너뜀은 기존과 같다: `test_stage10_format.py:430` 2개 `HEJO_HERMES_AGENT_DIR` 없음, `test_stage10_real_library.py:63` 1개 `HEJO_HERMES_AGENT_DIR·HEJO_TEAMKIT_LIB` 없음) | 0 |
| `bash scripts/check-private.sh` | `ok: 개인정보 검사 통과 (파일 734개)` | 0 |
| `python3 -I scripts/check-examples.py` | `checked 207 examples` | 0 |

새 시험 파일을 더하기 전(기존 시험 수정까지 마친 상태) 같은 명령은 717 passed, 3 skipped였다(새 파일 19개가 더해져 736). 구현만 바꾸고 기존 시험을 고치기 전에는 7개가 실패했다(6절의 6개 + 5절의 예시 재생 1개).

## 5. 예시 재생 시험(`test_contract_examples.py`)

K 보고서대로 시드(`seed.customer_world`)의 `topic_example_11`은 마지막 메시지가 seq 5 `next: []` 카드라 `card_topics`가 `[]`로 나와 `pending-list-ok.json`과 달랐다(`$.card_topics: 배열 길이 1 != 0`). 예시는 고치지 않고 `_prepare`에 `pending-list-ok.json` 분기를 더해, 재생 전에 `topic_example_11`의 seq 3~5 메시지와 그 전달(`dlv_example_41`)을 지우고 `last_message_at`을 seq 2의 시각으로 맞췄다(예시가 말하는 "seq 2 승인 카드가 마지막인 시점"). 시드 자체는 바꾸지 않았으므로 다른 고객 예시(`topics-get-customer.json` 등, `DEPARTED`)의 재생은 그대로다. 결과 `card_topics` = `[{proj_example_5, topic_example_11, 2026-01-01T00:00:00Z}]`로 예시와 같다.

## 6. 고친 기존 시험과 이유

모두 "가져온 카드는 상태를 바꾸지 않는다"(옛 계약)를 전제하던 것이다. 대역의 기본 카드(`card_board()`, `with_card=True`)는 `next`에 `승인`이 있어서 새 계약에서는 고객 카드 대기가 된다.

| 시험 | 바꾼 내용 | 근거 |
| --- | --- | --- |
| `test_stage10_sync.py::test_imported_cards_do_not_change_status_pending_or_agent_status` | **교체**(인계서 5절): `test_imported_approval_card_makes_topic_and_card_author_holding_without_pending_items`. 주제 `HOLDING`·`pending_count 0`, `/pending`의 `items == []`·`card_topics` 1개, 프로젝트 `HOLDING`, mira `HOLDING`·atlas `STANDBY`, 끝 순서 `message.created` → `agent.status` → `topic.updated(status, takeoff false)`, 오늘 이륙 0 | AC-01·03·07 |
| `test_stage10_sync.py::test_discovery_creates_one_customer_topic_per_session_bound_to_the_profile_session` | 첫 주제 `status`를 `DEPARTED` → `HOLDING` | AC-01(마지막이 승인 카드) |
| `test_stage10_sync.py::test_user_archived_topic_is_not_recreated_and_revives_when_the_customer_writes_again` | 되살리기 이벤트 앞부분을 `[topic.updated, message.created]` → `[agent.status, topic.updated, message.created]`, `unarchived` 확인 위치를 `events[1]`로 | AC-14(보관 당시 마지막이 승인 카드) |
| `test_stage10_sync.py::test_imported_messages_match_the_example_shapes_including_events` | 이벤트를 `[created, message.created, topic.updated(responder)]` → `[created, message.created, agent.status(HOLDING), topic.updated(status, HOLDING)]`. 모양 대조(예시 3개)는 그대로 | AC-03(예시의 seq 2 승인 카드를 가져옴. 계약 11.3절 `reason`은 앞에 있는 것: `status`) |
| `test_stage10_sync.py::test_event_order_per_cycle_and_responder_event_only_when_default_recipient_changes` | 첫 주기에 `agent.status`가 끼어 `[topic.updated, message.created ×2, agent.status, topic.updated]`. 둘째 주기는 그대로 `message.created`만(주석만 보완) | AC-03 |
| `test_stage10_connected_at.py::test_archived_topic_with_only_old_rows_is_not_revived_but_a_new_row_revives_it` | 되살리기 이벤트 앞부분을 `[agent.status, topic.updated, message.created]`로 | AC-14 |

`test_contract_examples.py`는 시험 준비(`_prepare`)만 더했고 단정은 바꾸지 않았다(5절).

## 7. 도달한 증거 수준

목표 2(대역 통합)에 도달했다. 임시 `HERMES_HOME`과 `FakeCustomerSessions`·`FakeHermes`로 공개 라우터(ASGI)를 거쳐 가져오기 주기·전송·보관·`/pending`·`/summary`·이벤트 버스를 실제로 돌렸다. 실제 Hermes·실제 고객 채널에서는 확인하지 않았다(완료 조건 아님). 실제 `~/.hermes`나 `hermes` 명령은 쓰지 않았다.

## 8. 남은 문제·참고

- 계약·예시와 구현이 맞지 않아 멈춘 곳은 없다. 인계서와 다르게 한 곳은 `engine.py` 한 줄 추가뿐이다(2절 4번, 계약 11.4절 2항을 지키기 위함).
- 성능: `agent_status`는 부를 때마다 그 프로젝트의 카드 대기를 한 번 조회한다(멤버 수만큼 조회). 주제마다 따로 조회하지는 않는다. 201개 주제 시험(한 주기에 101개 가져오기)도 1초 안팎이라 지금 규모에서는 문제없다고 본다.
- 인계서 10절 [가정]대로 `의견` 흐름에서 전달이 끝난 뒤 새 초안 카드가 다음 가져오기 주기에 들어오면 잠깐 `DEPARTED`(이륙)였다가 `HOLDING`이 된다. 이번 범위 밖이라 그대로다.
- 고객 카드 대기 판정은 `card`가 `null`이 아닌 메시지라면 작성 종류를 따지지 않는다(계약 정의 그대로). 지금 `card`를 쓰는 곳은 고객 채널 가져오기뿐이다.
