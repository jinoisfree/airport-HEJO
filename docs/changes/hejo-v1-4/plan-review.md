# hejo-v1-4 계획 검증 기록

## 1회차 (2026-12-12) — 판정 BLOCKED, 지적 4건

검토 대상: 계획 지문 `4200db324062cfb206c9e5dabfa792c80d53c1d789acff68320dd2d0653b6c90`, [handoff.md](handoff.md) 최초본(커밋 `8db0592`).

| 지적 | 요지 | 처분 | 이유와 반영 |
| --- | --- | --- | --- |
| R1 | 대기 중인 주제에 새 승인 카드가 오면 `GET` 순서가 바뀌는데 앱이 따라갈 경로가 없다 | 수용 | 근거를 확인했다: `announce.py`의 스냅샷은 상태·`pending_count` 등이 같으면 `topic.updated`를 내지 않으므로 카드 시각 순서는 앱이 이어 갈 수 없다. 이벤트를 더 내는 대신 **순서 키를 바뀌지 않는 값으로 바꿨다**: `card_topics`는 주제 `created_at`, 같으면 `topic_id` 오름차순이고 항목에 `created_at`을 싣는다(AC-08). 앱은 `topic.updated`의 `topic.created_at`·`topic.id`로 같은 자리에 넣는다(AC-11). 새 카드가 와도 순서가 변하지 않으니 조용한 순서 변경이 생기지 않는다. 시험: T-P8(새 카드가 와도 `[A, B]`), T-C3 (바)·(사)(이벤트 순서와 무관한 정렬, 재연결 전후 일치), T-A3(재연결 전후 이동 순서) |
| R2 | 고객 재문의로 자동 보관 해제되는 경로의 `agent.status` → `topic.updated` 순서와 뒤이은 메시지 처리가 빠졌다 | 수용 | `customer_channel.py` `_import`가 `service.unarchive_topic`과 별도로 보관을 풀고 `announcer.topic`만 부르는 것을 확인했다. AC-14와 4절에 이 경로의 순서(보관 해제의 `agent.status` → `topic.updated(unarchived)` → `message.created` → `agent.status` → `topic.updated`)를 적고 T-P10(글만 있는 새 행, 승인 카드인 새 행 두 경우)을 더했다. 계약 6절 고객 채널 1항의 되살리기 문장도 갈래 K 변경 목록에 넣었다 |
| R3 | T-P8이 순서 동률·상한 경계를 보지 않는다 | 수용 | T-P11을 더했다: `created_at` 동률일 때 `topic_id` 순서, 정확히 200개일 때 `truncated == false`, 201개일 때 앞 200개와 `truncated == true`. 상수를 바꾸지 않고 대역 고객 세션으로 주제를 실제로 만든다 |
| R4 | `GET /summary` 정의가 AC-05와 어긋난다 | 수용 | 계약 6절 요약 문장이 "DEPARTED가 아닌 상태에서 DEPARTED로 바뀐 횟수"라고 적혀 있어 가져오기 전환을 빼는 AC-05와 다르게 읽힌다. 갈래 K 변경 목록 3항에 `departed_today` = `takeoff: true`인 `topic.updated`의 수로 정합화하는 일을 넣고 AC-05에도 같은 정의를 적었다 |

반박·보류 없음. 사용자 결정(상태 `HOLDING`, '승인' 버튼 카드만)과 갈래·담당 파일은 바뀌지 않았다. 바뀐 것: `card_topics` 항목에 `created_at`이 더해지고 순서가 카드 시각에서 주제 생성 시각으로 바뀌었다(AC-08·10·11), AC-14와 시험 T-P10·T-P11이 더해졌다.

## 2회차 (2026-12-12) — 판정 APPROVED, 지적 없음

검토 대상: 계획 지문 `0f33055abb43d25b74a2f0ad0552ad148ad1508e75eabd95dabfd05a2247a9df`, [handoff.md](handoff.md) 보완 1(커밋 `17dd55d`).

지적이 없어 처분할 것이 없다. 계획과 인계서를 그대로 유지한다.
