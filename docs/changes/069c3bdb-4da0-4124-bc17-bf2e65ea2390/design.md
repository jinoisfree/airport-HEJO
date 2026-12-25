# 설계

버전 4 · 2026-12-26. 경로는 `plugin/hejo_app/` 기준(앱은 따로 표기).

## 1. 칸 배치

| 값 | 권위 원본 | 쓰는 주체 | 읽는 곳 | 수명 |
| --- | --- | --- | --- | --- |
| 실제 진행 상태 | Paseo(흐름·세션·탭·대기 요청) | Paseo | 판정 함수 | Paseo 소유 |
| 끝남 저장값 `studio_jobs.finished`(NULL·0·1) | Paseo의 사본. **표시에만** 쓴다 | 켜기: 감시 주기만. 끄기: 감시 주기, 재개 명령, `dev_tell` | `dev_link`, `lead_library`, `_job_summary`, `dev_list`의 짝 행 | 작업 행과 같다 |
| 재개 표시 `decisions.resumed`(시각) | 작업 행 | 재개 명령이 바깥 호출 전에 적는다 | 판정, 감시의 비교, 짝 교체의 비교 | 작업 행과 같다 |
| 마지막 헤드 지시 `decisions.told`(사용자 글, 보낸 글 id, 시각) | 작업 행. 처리됐는지의 원본은 그 글의 전달 상태(`deliveries`)다 | `head_origin`을 적는 `_pair`가 같은 트랜잭션에서 | 지시 대기 판정, 출처 확인 | 다음 헤드 지시까지 |
| 일의 출처 `decisions.work`(헤드 주제·글) | 작업 행 | 팀장이 Paseo에 일을 보낸 때(`lead_order`·`lead_tell`) | `endings`를 적을 때 | 다음에 일을 보낼 때까지. 새로 짝지으면 비운다 |
| 보낼 끝남 기록 `studio_jobs.endings`(JSON 목록) | 작업 행 | 끝남·푸시 완료를 처음 본 트랜잭션 | 알림 전송 | 보내면 바로 지운다. 보관·취소·삭제 때도 지운다 |
| 보낸 사건 키 `studio_jobs.relays` | 작업 행(기존) | 알림 전송 | 중복 방지 | 기존 규칙 |
| 짝 `head_topic_id`·`head_origin` | 작업 행(기존) | 기존과 같다 | 기존과 같다 | 기존 + 끝난 짝의 교체 |
| 헤드 보고 | `head_delegations`(기존) | `HeadDesk.follow`가 만들고 `Relay`·`HeadDesk.report`가 끝낸다 | 기존과 같다 | 기존 규칙 |

소비자별 기준: **화면 표시**는 저장값, **남을 막거나 푸는 결정**(발주, 푸시 준비, 짝 교체)은 저장값을 보지 않고 그 자리에서 새로 확인한다. 앱의 job `finished`는 조회 때 새로 읽은 판정값이다.

## 2. 대안과 결정

| 결정 | 고른 안 | 버린 안과 이유 |
| --- | --- | --- |
| 끝남 표시 | 작업 `state`는 `active`로 두고 `finished`를 따로 적는다 | `state`를 `completed`로: 그 뒤 흐름을 읽지 않아 Paseo 앱에서 이어 한 일을 놓치고, 다시 열면 바로 또 완료된다 |
| 헤드 화면 | `stage: done`, `status: departed` | `null`: 보고 있던 개발실 뒷면이 갑자기 닫힌다 |
| 헤드 보고 | 있는 `head_delegations`와 `Relay`를 쓴다 | 새 알림 경로: 같은 일을 하는 길이 둘이 된다 |
| 귀속 | 일을 보낸 때 출처를 적고, 끝남을 본 때 `endings`로 옮긴다 | 끝남을 볼 때나 보낼 때 짝을 읽기: 그 사이 짝이나 글이 바뀐다 |
| 같은 사본의 재개 | 발주가 사본을 맞추는 동안만 막는다 | 다른 개발이 있으면 늘 막기: 지금 되는 동시 작업을 막고, 서로 막혀 둘 다 못 움직일 수 있다 |
| 접속 | 조회 한 번 동안 접속 하나, 최대 2회 | 상시 연결 풀: 오래된 접속 관리와 스레드 사이 공유가 필요하다 |
| 팀장 `connect` | 개발실이 있는 서버에서는 언제나 거절(사용자 승인) | 안내문만: 가끔 샌다 |

## 3. 끝남 판정 (갈래 JOB)

`studio/development/lead.py`의 순수 함수 `ending(facts) -> "yes" | "no" | "unknown"` 하나가 판정한다. `attention()`은 `no_push`에서 먼저 None을 돌려주므로 쓰지 않고 조건을 각각 본다.

1. 흐름, 주 세션 상태, 대기 질문, 탭 전체, 마지막 답 가운데 하나라도 읽지 못했으면 `unknown`.
2. 다음을 모두 만족하면 `yes`, 아니면 `no`.
   - `flow.progress == "no_push"`, 흐름 상태가 오류가 아님, 주 세션이 `waiting`
   - 대기 질문 0, `review_pending(flow)` 거짓, 푸시 대상 없음, 푸시 상태가 준비·실행·확인 중·불명이 아님
   - 탭 전체에 주 세션이 있고, 셀 탭이 모두 `waiting`이며 대기 요청 0
   - 재개 표시가 없거나, 마지막 답이 재개보다 나중이거나, 재개한 지 120초 이상이다

- 재개 조건이 필요한 까닭: 명령을 보낸 직후에는 Paseo가 아직 옛 `no_push`와 대기 상태를 보여 준다. 120초는 실제로 돌기 시작하는 데 걸리는 시간의 여유이고, 명령이 실패한 작업이 영영 끝나지 않은 채 남지 않게 하는 한도다. Paseo와 서버는 같은 컴퓨터(루프백·전용 소켓)라 시각을 견줄 수 있다. 답에 시각이 없으면 120초를 기다린다.
- 탭 전체는 삭제 확인이 쓰는 `connector.tabs(workspace, include_archived=True)`로 읽는다. 목록이 불완전하면 `None`이라 `unknown`이다. 표시용 `_tabs`(실패 시 주 탭 하나, 표시 한도에서 자름)는 판정에 쓰지 않는다. 작업 공간이 없는 이전 작업은 주 세션만 본다.
- **CONN과 JOB의 약속:** `include_archived=True`의 항목에만 `archived`(참·거짓, 세션의 `archivedAt` 유무) 키를 더한다. 다른 키와 `state`·`pending`의 값, `include_archived=False`의 모양은 그대로다. 삭제 확인은 이 키를 보지 않아 보관 탭도 지금처럼 검사한다.
- 셀 탭: `closed`이거나 `archived`인 탭은 빼되, `queued`·`running`이면 보관됐어도 센다. 나머지 탭이 `queued`·`running`·`failed`·`unknown`이면 `no`다.
- 마지막 답은 기록에서 마지막 assistant 글이다. 기록은 읽혔는데 답 글이 없으면 `no`다.

이 판정은 Paseo의 일이 끝났는지만 말한다. 쓰는 곳은 두 가지다.

| 이름 | 뜻 | 쓰는 곳 |
| --- | --- | --- |
| 일이 끝남 | `ending`이 `yes` | 끝남 기록(`endings`), 발주의 `busy`, 푸시 준비 |
| 작업이 끝남 | 일이 끝났고 지시 대기도 아님 | job의 `finished`, 저장값과 `dev_link`, `dev_list`의 `ended`, 짝 교체 |

"작업이 끝남"은 도우미 하나가 정하고 네 곳이 함께 쓴다.

**조회 화면:** `_render`가 lead 작업에서 작업이 끝났을 때만 job에 `finished: true`를 싣는다(아니면 키 생략).

**지시 대기:** 헤드의 마지막 지시를 받은 팀장의 답이 아직 끝나지 않은 것이다. 주제가 바쁜지가 아니라 **그 글의 전달**을 본다.

```
ServiceChat.delivery_open(topic_id, client_message_id) -> bool | None   # 대기·실행 중이면 참, 끝났으면(성공·실패) 거짓, 그 글이 없으면 None
```

- `told`의 글 id는 `dev_tell`과 `dev_start`가 이미 쓰는 `client_message_id`다. 참이면 대기, 거짓이면 대기가 아니다.
- None이면 보낸 지 120초 안에는 대기(아직 저장되지 않았을 수 있음), 그 뒤에는 대기가 아니다. 읽지 못했으면 모름이고 짝 교체를 막는다.
- `told`에 글 id가 없으면(이전 행) 대기가 아니다.

**출처 확인:** 끝남을 적을 때 `work`를 쓰는 조건은 둘 다다. 아니면 출처를 null로 적어 팀장 알림만 보낸다.
1. `work`의 헤드 주제가 지금 `head_topic_id`와 같다. 짝 교체·보관·취소·주제 삭제로 풀린 뒤 새로 끝난 일이 옛 헤드 글로 가지 않는다.
2. `told`의 사용자 글이 지금 `head_origin`과 같다. 새 코드는 둘을 늘 함께 적으므로, 다르면 옛 코드가 도는 사이 다른 지시가 있었다는 뜻이다.

**감시 쓰기:** `_watch_head`를 세션이 있는 모든 lead 작업으로 넓힌다(`head_view`는 지금처럼 짝인 작업만).
1. 읽기 전에 행의 `revision`·`state`·`session`·`resumed`·`told`를 잡는다.
2. 작업 잠금(기다리지 않음)과 트랜잭션 안에서 다섯이 그대로일 때만 쓴다. 다르면 버리고 다음 주기에 다시 읽는다.
3. **기록**과 **표시**는 따로다.
   - 기록: `yes`이고 마지막 답의 키가 `relays`에도 `endings`에도 없으면, 팀장이 바쁘든 아니든 바로 `endings`에 적는다. 출처는 출처 확인을 거친 `work`다. 처음 본 행(NULL)은 `work`와 `told`에 지금 짝을 적는다(글 id 없음). 처음 본 행이거나 마지막 답이 24시간보다 오래됐으면 `endings` 대신 `relays`에 키만 남긴다.
   - 표시: 작업이 끝났으면 1, `no`이거나 지시 대기면 0, 모름이면 그대로 둔다.
4. `_HEAD_WATCHED`에 `finished`를 더한다. `head_view`가 그대로이고 `finished`만 바뀌어도 헤드 주제의 `topic.updated`가 나간다.

**명령 쓰기**
- 재개 명령: lead 작업의 `_mutate` 명령 가운데 `complete`·`cancel`·보관·팀장에게 보내는 `message`를 뺀 모두와 `lead_order`·`lead_tell`. 바깥 호출 전에 한 트랜잭션으로 `finished=0`과 `resumed=지금`을 적는다. 새 명령은 저절로 재개 쪽이다. 실패해도 되돌리지 않는다. `lead_order`는 자기가 사본 잠금을 쥔 채 `order_digest`를 적는 트랜잭션에서 함께 적고, 4절 3번의 `_syncing` 확인은 하지 않는다.
- `lead_tell`은 재개를 적기 전에 새로 읽은 판정이 `yes`이고 아직 적지 않은 끝남이면, 같은 트랜잭션에서 옛 `work`로 `endings`에 먼저 적는다.
- `work`는 `lead_order`·`lead_tell`의 보내기가 성공했거나 결과를 모를 때, 그 순간의 `head_topic_id`·`head_origin`으로 바꾼다. 확실히 거절됐으면 그대로 둔다.
- `_pair`는 `head_origin`을 적을 때 `told`와 `finished=0`을 함께 적는다. 짝이 없던 작업을 새로 짝지으면 `work`를 비운다. `resumed`는 건드리지 않는다. 거절된 `dev_tell`을 되돌리는 기존 `_unpair_refused`는 `told`와 `work`도 전 값으로 되돌린다.

## 4. 남을 막거나 푸는 결정 (갈래 JOB)

`_quiet(job)`은 저장값과 상관없이 새로 읽어 판정이 `yes`인지 본다. 연결부 읽기는 트랜잭션 밖에서 한다. 모름은 거짓이다.

**발주와 재개.** 지금 규칙은 "같은 사본에서 다른 작업이 진행 중이면 사본을 원격에 맞추지 않는다"이고, 뒤처지지 않은 사본에서는 여럿이 함께 돈다. 이 규칙을 그대로 지킨다. 배제가 필요한 구간은 확인부터 `_base_sync`가 끝날 때까지다.
1. 발주는 `_sync_guard`를 잡고 `_syncing`에 사본 경로를 넣은 뒤 놓는다.
2. 다른 작업을 `_quiet`로 확인해 `busy`를 정하고 `_base_sync`를 부른다. 끝나면(실패 포함) `_syncing`에서 뺀다.
3. 재개 명령은 `_sync_guard`를 잡은 채 사본이 `_syncing`에 있는지 보고, 있으면 바깥 호출과 기록 없이 409(잠시 뒤 다시)다. 없으면 재개 트랜잭션을 커밋한 뒤 놓고 바깥 호출을 한다.

- 재개가 먼저면 발주는 이미 적힌 `resumed`를 보므로 그 작업은 `busy`다. 발주가 먼저면 재개가 바깥 호출 전에 멈춘다. 재개는 저장값 `finished`나 앞선 실패와 상관없이 언제나 이 길을 지난다.
- 잠금 순서는 작업 → 사본(기존) → `_sync_guard`이고, `_sync_guard`를 쥔 채 연결부나 다른 잠금을 부르지 않는다. 서버는 한 프로세스다(기존 `_pushing`과 같은 전제).

**푸시 준비와 푸시.** `_others`가 `_quiet`인 작업을 뺀다. 세는 트랜잭션에서 그 행의 `revision`·`session`·`resumed`가 확인한 때와 같을 때만 뺀다. 준비와 실행이 각각 다시 확인하고, 보내는 것은 정해진 커밋 하나라 그 뒤의 재개가 내용을 바꾸지 않는다.

**짝 교체(`head_start`).** 짝이 `completed`이거나 작업이 끝났으면(새로 읽음) 통과한다. 팀장이 다른 글에 답하는 중인 것은 막지 않는다. `_pair`가 새 작업을 짝짓는 트랜잭션에서 옛 짝의 `state`·`session`·`resumed`·`told`가 확인한 때와 같은지 다시 보고, 아직 적지 않은 끝남이 있으면 풀기 전의 `work`로 `endings`에 먼저 적은 뒤 푼다. 다르면 409다. 1:1 색인은 그대로다. 첫 전달이 확실히 실패하면 짝 없는 상태가 되고 옛 작업은 후보에 남는다.

남는 틈은 Paseo 앱에서 직접 이어 시작하는 경우다. 확인 직후 시작하면 사본을 맞추는 일과 겹칠 수 있다. 완료된 작업을 Paseo 앱에서 이어 할 때 이미 있는 틈과 같다.

## 5. 알림과 보고 (갈래 JOB, REPORT)

`endings` 한 건: `{key, kind: finished|pushed|pushed_external, session, head_topic_id, head_message_id, detail, at, tried_at}`. 주제와 글은 3절의 출처 확인을 거친 `work`에서 옮긴다. `detail`은 마지막 답의 앞부분(기존 알림의 길이 한도와 경로 가리기 적용)이라, 보내기 전에 다음 일이 시작돼도 무엇이 끝났는지 남는다.

- 키: 끝남은 `finished:{세션}:{마지막 답의 원본 키}`. 푸시는 지금의 `pushed:…`·`pushed:external:…` 그대로다.
- 적는 때: 끝남은 3절의 감시와 `lead_tell`, 푸시는 `completed`와 `pushed`를 적는 세 곳(바깥 푸시 반영, 재확인, 푸시 실행)의 같은 트랜잭션. 한 도우미가 만든다. 키가 `relays`나 `endings`에 있으면 적지 않는다.
- 보내는 때: 감시 주기가 `endings`를 먼저 처리한다. 작업의 지금 상태·짝을 보지 않는다. 팀장이 답하는 중이면 **전송만** 다음 주기로 미룬다.
- 순서: ① `tried_at`을 처음 한 번 적는다 → ② `chat.send_ended(...)` → ③ 한 트랜잭션으로 `endings`에서 지우고 `relays`에 키를 적는다.
- 중단 뒤: 글은 작업과 키로 정한 `client_message_id`라 다시 보내도 하나다. 그 기록은 24시간 뒤 지워지므로 `tried_at`이 23시간을 넘었거나 `at`이 24시간을 넘었으면 보내지 않고 ③만 한다.
- 같은 주기에 새 보고 사건이 함께 있으면 끝남 하나로 합친다. 보고가 먼저 나간 뒤 끝남이 확인되면 팀장 알림은 두 종류가 될 수 있다. 헤드 보고는 `endings`에서만 나와 하나다.
- 이 기능 전에 푸시 완료됐지만 아직 알리지 않은 행은 기존 사건 계산으로 팀장 알림만 간다.

```
ServiceChat.send_ended(topic_id, developer, text, client_message_id, *, head_topic_id, head_message_id) -> None
HeadDesk.follow(*, head_topic_id, head_message_id, target_profile, target_topic_id, target_message_id, target_delivery_id) -> bool
```

- `send_ended`는 이벤트 루프의 한 콜백에서 `service.send_message`와 `HeadDesk.follow`를 잇달아 부른다. 주제나 글이 null이면 `follow`를 부르지 않는다.
- `follow`는 그 대상 전달의 위임이 이미 있으면 새로 만들지 않는다. 지금 헤드가 그 글에 답한 전달(보고·깨우기 전달 제외)을 찾아 `delegation_add`로 한 건을 만든다(차수 1, `digest`는 대상 전달 id의 지문). 글·주제·전달이 없거나 헤드가 바뀌었으면 만들지 않는다. 마지막에 `relay.completed(대상 전달)`를 불러, 중단된 사이 팀장 답이 끝난 경우도 보고한다.
- 뒤는 기존 `Relay`의 건너뛰기(헤드 관리 꺼짐, 주제 보관)와 다시 시도 규칙이다. 보고를 기다리는 동안 원래 주제에 기존 "맡긴 일" 표시가 보인다.
- `lead_guide`에 두 줄을 더한다: 확인만 하는 일은 요청서에 그렇게 적는다, 끝남 알림에는 `read`로 확인한 사실만 답한다.

## 6. 접속 공유 (갈래 CONN, 고리는 REPORT, 호출은 JOB)

- 연결부는 호출마다 새로 만들어지므로(`Discovery.connector`) 문맥은 `Discovery.shared()`가 가진다. 스레드별로 연결부 하나를 고정하고 `PaseoConnector.shared()`를 연다. `_Lazy.shared()`는 이것을 그대로 부른다. 겹쳐 열면 바깥 문맥을 쓴다.
- 문맥은 첫 읽기 때 접속하고 나갈 때 닫는다. 접속 시도는 문맥 전체에서 2회까지다(실패한 시도도 센다).

| 읽기에서 난 일 | 접속 | 그 읽기 | 다음 읽기 |
| --- | --- | --- | --- |
| 데몬의 거절(`rejected`·`not_found` 등) | 유지 | 그대로 올린다 | 같은 접속 |
| 끊김(`unavailable`), 형식 오류(`protocol`) | 버린다 | 끊김만, 남은 횟수가 있으면 한 번 다시 | 남은 횟수로 접속 |
| 시간 초과(`timeout`) | 버린다 | 다시 하지 않는다 | 남은 횟수로 접속 |
| 횟수를 다 씀 | 없음 | 접속 없이 `unavailable` | 같다 |

- 읽기 메서드만 `_read`를 쓴다: `catalog`, `tabs`, `archived_of`, `snapshot`, `timeline`, `image`, `caller_of`, `scope_proposal`, `workflow`, `flow_state`, `pending_questions`. 쓰기와 `flow_invoke`는 `_with` 그대로다.
- `JobService`는 `list`·`status`·`lead_status`, `_quiet` 확인, `tick` 한 주기를 문맥으로 감싼다. 연결부가 없거나 `shared`가 없으면 감싸지 않는다.

## 7. 보내는 기준 (갈래 HEADTOOL)

- `head/recall.py`의 `DEV_GUIDE`·`DEV_DECISION_GUIDE`를 AC-4.1과 결과 알림에 맞게 고친다. 도구 설명은 이 상수를 그대로 쓴다. `HEAD_GUIDE_GEN` 9 → 10.
- `HeadDev.lead()`: 지정된 팀장. 팀장이 없거나 준비 상태가 `paseo_missing`이면 `None`. `HeadOps._connect`가 연결 검증보다 먼저 비교해 거절한다. Paseo가 잠깐 꺼진 때도 거절한다.
- `DEV_LIST_ROW`에 `ended`를 더한다. 짝 행은 저장값, 후보 행은 그때 읽은 판정이다.

## 8. 앱

- CORE(`apps/macos/HejoCore`): `DevStage.done`, `StudioDevJob.finished`(없으면 거짓).
- PASS(`Terminal/Header/DevPassHeader.swift`): `done`은 "완료", 진행 선 여섯 칸은 고정 목록이고 모두 지나온 칸으로 그린다.
- ROOM(`Studio/`): 목록 행은 `completed || finished`를 완료로 보인다. 시작 카드는 AC-1.1~1.3. 재개 409(사본을 맞추는 중)는 서버 문장을 보인다. 조회 주기는 그대로다.
- 옛 앱은 `done`을 `intake`로 읽고 `departed`로 표시한다. 옛 서버와 새 앱은 지금과 같다.

## 9. 계약 변경

사용자 승인(handoff 11항)을 받은 범위다. `docs/api-contract.md`: 1.9.1절 **개발**, 3절 `HEAD_GUIDE_GEN`, 5절 **DevLink**, 6절 개발 작업(job `finished`, 사본을 맞추는 동안의 409, 끝남 알림, **발주 전 대상 사본 확인**)·**헤드 주제와의 짝**·**위임과 자동 보고**, 9.7절, 10절 `studio_jobs`의 열 2개, 변경 이력. 예시는 `event-topic-updated-dev-done.json` 1개를 더한다. `scripts/check-examples.py`의 `DEV_STAGES`에 `done`을 더하는 커밋을 먼저 만든다. 2026-12-22 결정은 끝남과 푸시 완료에 한해 바뀐다.

## 10. 위험, 되돌리기, 다시 적용

위험도 **고위험**: 저장 열 추가와 동시성(감시·명령·발주·짝 교체).

| 남는 것 | 되돌린 옛 코드에서 | 다시 적용했을 때 |
| --- | --- | --- |
| `finished`·`endings` 열 | 읽지 않는다. 행 추가·수정은 그대로 된다 | 새 주기가 다시 읽어 맞춘다. 표시는 한 주기 안에 바로잡힌다. 결정은 저장값을 보지 않는다. 낡은 `resumed`는 120초가 지나 뜻이 없다. 옛 코드가 도는 사이 짝이 풀렸거나 새 헤드 지시가 있었으면 출처 확인에 걸려 팀장 알림만 간다 |
| 낡은 `finished=0`인 채 끝난 작업 | 해당 없음 | 24시간 안에 끝난 것은 늦게 한 번 알리고, 더 오래된 것은 키만 남긴다 |
| 보내지 못한 `endings` | 보내지 않는다 | 키가 `relays`에 있거나 24시간이 지났으면 버리고, 아니면 같은 글 id로 보낸다 |
| 이미 만든 위임 | 기존 규칙으로 보고가 끝난다 | 같다 |
| 이미 바뀐 짝 | 새 짝이 그대로 짝이다. 옛 작업은 후보라 새 헤드 주제에서 `dev_tell`로 잇는다. 저절로 복원되지 않는다 | 같다 |
| 안내문 판 번호 | 값이 다르면 옛 안내문을 다시 붙인다(기존 동작) | 새 안내문을 다시 붙인다 |

- 되돌리는 조건: 진행 중인 작업이 끝남으로 보임, 알림이나 보고가 두 번 옴, 진행 중인 짝이 바뀜.
- 되돌리는 방법: 이 작업의 커밋을 되돌린 버전을 다시 배포한다. DB를 손으로 고치지 않는다.
