# [설계 인계] 백그라운드 완료 뒤 답이 채팅에 뜨지 않는 문제 (2판)

명세·설계·작업 분할을 이 문서 하나에 담는다. 1판 검증 지적의 처분은 `plan-review.md`에 있다.

## 0. 기준
- base_commit: origin/main `0cf482ec`(구현 시작 때 최신 origin/main으로 다시 확인). 새 worktree, 브랜치 `hejo/follow-up-turns`.
- 조사한 코드: HEJO `4af1669c`, Hermes 소스 `v1.0.6`(읽기만). 작성일 2026-12-22. 진행 방식: 병렬개발.

## 1. 공식 문서
- `docs/api-contract.md` 1.5(턴·이벤트), 2(어댑터·토큰), 5(리소스), 6(다시 시도, 위임과 자동 보고), 10(저장), 11.4(발생 순서), `docs/api-examples/`
- `docs/ARCHITECTURE.md` 3절(Hermes 경계), `scripts/hermes/README.md`(호환 검사)

## 2. 근본 원인
1. `adapter.py` `run_turn`은 연결이 끊겼을 때만 완료 신호의 접수번호(`admission_id`)를 확인한다. 평소에는 처음 온 `message.complete`로 전달을 닫는다. 그래서 합쳐져 취소된 알림의 빈 완료로 일찍 닫히거나, 자동 차례의 답을 내 답으로 받아 이후 답이 밀린다. 가짜 게이트웨이로 재현했다.
2. 턴이 끝나면 듣는 곳이 없어 뒤늦은 자동 차례의 답이 버려진다. 재현했다.
- 추정: 실제 사례의 순서는 개인 데이터를 읽지 않아 확정하지 않았다.
- 시험이 놓친 이유: `fake_gateway.py`가 이벤트에는 고정 접수번호를, 영수증에는 무작위 번호를 준다.

## 3. 수락 기준
| ID | 조건 | 시험 |
| --- | --- | --- |
| AC1 | 실행 중 다른 접수의 빈 완료·취소 완료가 와도 전달은 열려 있고 진짜 답으로 닫힌다 | `test_turn_admission.py` |
| AC2 | 자동 차례 중 보낸 질문은 자기 답을 받고 다음 질문도 밀리지 않는다. 자동 차례의 답도 따로 보인다 | `test_turn_admission.py`, `test_follow_up.py` |
| AC3 | 턴이 끝난 뒤 온 자동 차례의 답이 새 직원 답과 `message.completed`로 정확히 한 번 뜬다 | `test_auto_turns.py`, `test_follow_up.py` |
| AC4 | heartbeat(`internal_notification`)·빈 답·침묵 표식(5.5)은 말풍선도 전달 행도 남기지 않는다. 본문 끝 줄의 표식은 떼고 본문은 보인다 | `test_follow_up.py` |
| AC5 | 자동 차례의 허락·질문이 화면에 뜨고 답할 수 있다. 내 질문이 뒤에서 기다리는 중에도 같다 | `test_auto_turns.py`, `test_follow_up.py` |
| AC6 | 쉬는 동안 연결이 끊겨도 다시 이어져 누락·중복이 없다. 플러그인 재시작 뒤에도 첫 질문 없이 듣는다 | `test_gateway_watch.py`, `test_follow_up.py` |
| AC7 | 중단·끼워 넣기·토큰이 맞고 기존 플러그인 시험이 통과한다 | `test_follow_up_consumers.py`, 전체 시험 |
| AC8 | 임시 환경의 실제 Hermes에서 5.6의 다섯 장면이 모두 통과한다 | `check-compat.sh --follow-up` |
| AC9 | 겹침 중 도구 호출은 후속 차례의 것으로 판정돼, 기기·보안 입력·금고·개발실 도구가 기다리는 내 질문의 권한을 쓰지 못한다. 후속 차례가 닫히면 내 질문의 같은 도구가 정상 동작한다 | `test_executing_turn.py`, `test_follow_up_consumers.py` |
| AC10 | 깨우기 턴 바로 뒤의 후속 차례에서도 `_wake_turn`이 참이라 읽기 전용 관문 여섯 곳이 모두 막는다. 보고 턴 뒤의 후속 차례는 위임 왕복 수를 이어 센다 | 위와 같음 |

## 4. 갈래 사이 고정 약속(공유 파일로 먼저 커밋)
- `deliveries.follow_up_of TEXT`(NULL 허용). 후속 전달이면 바로 앞 일반 전달의 id다. `steer_of`와 같은 모양이며 일반 전달은 NULL이다. 후속 전달의 `head_relay`·`head_wake`는 NULL로 두고 값은 `follow_up_of`로 읽는다.
- **지금 실행 중인 차례의 권위 지점은 `Store.executing_turn` 하나다.** 주제 세션 id로 찾는 것과 (프로필, Hermes 세션)으로 찾는 것 두 입구가 같은 판정을 쓴다. 반환: `{id, message_id, topic_session, topic_id, reply_message_id, follow_up_of, relay_id, wake_id}` 또는 None.
  - 실행 중(`steer_of IS NULL`) 후속 전달이 있으면 그것, 없으면 일반 전달 하나. 일반 전달이 둘 이상이거나 같은 Hermes 세션이 여러 주제 세션에 묶였으면 None.
  - `relay_id`·`wake_id`는 후속 전달이면 `follow_up_of` 행의 값이다. **제한 물려받기는 여기서만 한다.**
- `runner.py`: `AutoTurn(session: SessionRef, kind: str, after: str | None, events: AsyncIterator[TurnEvent])`. `events`는 `run_turn`과 같은 사전이며 마지막은 `completed`(tokens 포함). `after`는 이 차례 바로 앞에 Hermes가 실행한 내 전달 id(연결 스레드의 이벤트 순서로 판정, 모르면 None).
- 러너 속성 `auto_turn_listener: Callable[[AutoTurn], None] | None`(연결 스레드에서 부른다), 메서드 `watch_sessions(refs: list[SessionRef]) -> None`(기다리지 않는다).
- `GatewayPool.on_event(profile, stored_id, params)`: 순번 중복 제거 뒤, 턴의 sinks보다 먼저 부른다. 끊기면 `type:"_disconnected"`, 감시가 끝나면 `{"type":"_recovered","payload":{"running":bool,"replayed":bool}}`. `GatewayPool.watch(profile, stored_id)`는 감시 대상에 더한다.
- `Engine.accept_auto_turn(turn)`: 스레드 안전. 웹 루프로 넘긴다. `build_runtime`이 `hasattr` 선례대로 연결한다.
- 계약에는 후속 답의 발생, 이벤트 순서, 다시 시도 409, 저장 열을 적는다. 기존 리소스 모양은 바꾸지 않는다.

## 5. 동작 규칙
### 5.1 A 어댑터
- **접수번호 대조는 루프 앞 한 곳이다.** 영수증과 이벤트 양쪽에 번호가 있고 다르면 버린다. 한쪽이라도 없으면 기존 동작이다. 끊김 때만 쓰던 `VaultCompletion.other_completion`과 호출은 지우고 그 시험(`foreign_then_current` 등)은 새 대조로 통과시킨다.
- `VaultCompletion.observe`는 '누구 것인가'가 아니라 '금고 결과를 믿어도 되는가'의 판정이다. 그대로 둔다. `secure_turn.observe`에도 지금처럼 모든 이벤트를 보낸다.
- 자기 접수의 status 없는 완료: `outcome:"cancelled"`는 `interrupted`, `outcome:"steered"`는 `complete`(본문은 실행 중 차례의 말풍선에 있다).
- `display_kind`가 `process_complete`·`async_delegation_complete`인 차례만 `AutoTurn`으로 넘긴다.
- 같은 세션에서 다음 차례의 `message.start`가 오면 열린 `AutoTurn`을 닫는다. 완료를 놓쳤어도 후속 전달이 실행 중으로 남지 않게 한다.
- 자동 차례의 허락·질문도 기억한다. 토큰은 도착 순서대로 한 번만 재고 취소 완료는 뺀다.
- 중단은 지금 실행 중인 차례를 멈춘다. 제출했지만 시작 전인 자기 차례는 시작되면 멈춘다. 같은 세대에 두 번 보내지 않는다.

### 5.2 G 연결 감시
- 진행 중 턴이 없어도 최근 24시간 안에 쓴 세션은 간격을 늘려 가며 다시 연결하고 `recover()`로 따라잡는다. 턴이 듣고 있는 세션은 `run_turn`에 맡긴다. 종료하면 감시도 끝난다.

### 5.3 B 후속 말풍선
- (프로필, Hermes 세션)으로 주제 세션을 하나만 찾는다. 없거나 여럿이거나 고객 주제면 끝까지 읽고 버린다.
- 앞 전달: `after`가 있으면 그 전달, 없으면 그 세션에서 끝난(`done`·`failed`) 마지막 일반 전달. 기준 글은 그 전달의 `message_id`다. 기다리는 내 질문은 고르지 않는다.
- **전달 행은 자동 차례가 시작될 때 만든다**(`running`, 답 없음). 그래야 첫 글보다 먼저 온 도구 호출도 후속 차례의 것으로 판정된다. 말풍선은 보일 내용(침묵 표식이 될 수 없는 글, 허락, 질문)이 처음 올 때 만들고 그 전 활동을 이어서 낸다.
- 보일 내용 없이 끝나거나 중단·재시작되면 행을 지우고 직원·주제 상태를 다시 알린다. 말풍선이 있으면 기존 `_finish`·`recover` 규칙대로 닫는다.
- 세션 잠금은 바로 잡히면 잡고, 아니면 잠금 없이 진행한다.
- 시작 때 최근 24시간 안에 전달이 끝난 세션을 최근 순으로 최대 20개 `watch_sessions`에 넘긴다. 고객 주제는 뺀다.

### 5.4 겹침과 소비처 판정(C, 일부 B)
겹침은 내 질문이 Hermes에 접수돼 기다리는 동안 앞의 자동 차례가 도는 상태다. Hermes는 한 세션에서 차례를 하나씩만 실행하므로 이때 오는 도구 호출은 모두 자동 차례의 것이다. 내 질문의 정상 호출은 이때 존재하지 않는다. 앞뒤 경계도 안전하다. 도구 호출은 `message.start` 뒤 모델 응답을 한 번 받아야 나오므로, 그 전에 후속 행이 생기고 닫힌다.

| 조회 | 판정 | 이유 |
| --- | --- | --- |
| `runtime.dispatch_device` | 변경(B): `executing_turn`의 id로 보낸다 | 후속 전달은 기기에 묶여 있지 않아 계속 unavailable. 닫히면 내 질문은 정상 |
| `runtime._wake_turn`과 관문 6곳 | 유지 | `mem.wake_turn`이 바뀌면 모두 따라온다. 메모리 표시는 막는 쪽이라 그대로 |
| `memory_store.wake_turn` | 변경(C): 실행 중 깨우기 전달이 있거나 `executing_turn.wake_id`가 있으면 참 | AC10 |
| `memory_store.answering_turn` | 변경(C): `executing_turn` 사용 | 위임 왕복 수·깨우기 거절이 이어진다 |
| `memory_store.secure_input_origin` | 변경(C): `executing_turn`이 그 전달이고 일반 전달일 때만 값을 준다. 후속 전달은 None | 후속 차례의 보안 입력은 제외 범위 |
| `memory_store.preview_running` | 유지 | 전달 id로 찾는다 |
| `memory_store.preview_latest_head` | 변경(C): 답이 아직 없는 후속 전달은 뺀다 | 조용한 차례가 미리보기를 끄지 않게 |
| `memory_store.wake_active`·깨우기 정산 | 유지 | `head_wake`가 NULL이라 걸리지 않는다 |
| `vault_requests._running`·`_consent_current` | 유지 | 전달 id로 찾고 접수번호는 `VaultRelay`가 확인한다 |
| `vault_requests._current` | 변경(C): '더 새 전달'에서 후속 전달 제외 | 정상 요청이 무효가 되지 않게 |
| `studio/dispatch._session` | 변경(C): 도구를 부를 때 `executing_turn`이 묶인 전달인지 확인. `bind`의 확인은 유지 | 자동 차례가 내 질문의 표를 쓰지 못하게 |
| `service` 끼워 넣기 대상 | 변경(C): `executing_turn`의 전달. 답이 아직 없으면 기존처럼 대기열 | 실제 실행 중인 차례에 넣는다 |
| `service.retry_delivery` | 변경(C): 후속 전달은 409 | 원래 글을 다시 보내지 않는다 |
| `service` 압축·작업 폴더·삭제의 사용 중 검사, `studio/service._busy` | 유지 | 후속 차례도 실제로 일하는 중이다 |
| `service` 토큰 합계 | 유지 | 실제 쓴 양이다. 조용히 끝난 차례는 빠진다 |
| `status.py` BOARDING·직원 상태 | 유지 | 같은 이유. DISTINCT·LIMIT 1이라 둘이어도 같다 |
| `status.py` DELAYED | 변경(C): 후속 전달 제외 | 다시 시도할 수 없는 실패가 주제를 계속 지연으로 두지 않게 |
| `engine.interrupt`·`recover` | 변경(B): 답이 없는 후속 행은 지운다 | 5.3 |

구현 때 `deliveries`의 `running` 조회를 다시 검색해 이 표에 없는 것이 있으면 멈추고 판정을 더한다.

### 5.5 침묵 판정(B)
- 근거는 완료 이벤트의 최종 글이다. Hermes 모듈은 import하지 않고 `follow_up.py`에 고정 목록을 둔다: `[SILENT]`, `SILENT`, `NO_REPLY`, `NO REPLY`, `[静默]`, `静默`, `[沉默]`, `沉默`, `[审核]`, `审核`.
- 규칙은 Hermes가 대화 채널에 쓰는 엄격한 쪽(`gateway/response_filters.py`의 `is_intentional_silence_response`·`strip_trailing_silence_marker`, v1.0.6)과 같다. 보이지 않는 문자·바깥 문장부호·대괄호 안쪽 공백을 정리한 **답 전체**가 표식일 때만 침묵이다. 마지막 줄만 표식이면 그 줄만 뗀다. `[SILENT] 새 소식 없음`처럼 설명이 붙은 글은 보인다. 결과를 잃는 쪽보다 낫다.
- 시험 기대값은 고정 표로 적는다. `--follow-up`이 후보 Hermes 소스의 목록과 달라졌는지 비교한다.

### 5.6 D 실제 Hermes 시험
- 새 모드: `bash scripts/hermes/check-compat.sh --hermes-ref v1.0.6 --follow-up`. `--hermes-ref`·`--report`와 함께만 쓰고, 추가로 `--plugin-src <폴더>`(비교할 HEJO 플러그인, 기본은 이 저장소)를 받는다. 공식 복제본, 임시 `HOME`·`HERMES_HOME`, 가짜 모델, 9119가 아닌 루프백 포트, `trap` 정리를 지킨다. HEJO의 연결·어댑터·엔진·DB를 그대로 붙인다.
- 게이트웨이 원본 이벤트(종류, 접수번호, `outcome`, `display_kind`)와 HEJO의 DB·SSE를 함께 기록해 맞춰 본다.

| 장면 | 일으키는 일 | 통과 조건 |
| --- | --- | --- |
| F1 뒤늦은 완료 | 첫 답이 끝난 뒤 백그라운드 명령(`notify_on_complete`)이 끝남 | 추가 입력 없이 `HEJO_FOLLOW_RESULT` 답과 `message.completed`가 정확히 1개. `follow_up_of`는 첫 전달 |
| F2 겹친 질문 | 자동 차례를 붙잡아 둔 동안 질문 2를, 이어 질문 3을 보냄 | 답 2·3이 각각 자기 전달에, 자동 답은 후속 전달에 있음. 질문 2·3은 `done`이고 `interrupted`·취소가 아님 |
| F3 알림 합치기 | 차례가 도는 동안 백그라운드 명령 둘이 끝남 | 원본 이벤트에 다른 접수의 `outcome:"cancelled"` 빈 완료가 실제로 있었고, 내 전달은 자기 답으로 닫히고, 합쳐진 결과가 1번 뜸 |
| F4 침묵 | 자동 차례가 `NO_REPLY`로 답함 | 새 메시지 0개, 남은 후속 행 0개 |
| F5 재시작 | 명령이 도는 동안 HEJO 실행 환경만 닫고 다시 만듦 | 새 질문 없이 결과가 정확히 1번 뜸 |

- 일으키려던 일이 원본 이벤트에 없으면 통과가 아니라 `FAIL 조건 미발생`이다. 하나라도 실패하면 종료 1.
- **거꾸로 확인:** 통합 뒤 같은 모드를 기준 커밋의 플러그인으로 한 번 돌려 F1·F3이 실패하는지 본다. 결함을 못 잡는 시험이면 고친다.

## 6. 대안과 기존 경로
- 버린 안 1, 겹침 때 자동 답을 기다렸다 표시: 자동 차례가 허락을 기다리면 화면에 안 떠 둘 다 멈춘다.
- 버린 안 2, 겹침 때 버림: 답을 잃는다. 사용자 요구에 어긋난다.
- 버린 안 3, 겹침 때 모든 도구를 막음: 자동 차례의 정상 작업까지 멈추고 실제 실행 주체도 드러나지 않는다.
- 교체: 끊김 때만 하던 접수번호 대조(제거), '실행 중 전달 하나'를 각자 세던 조회(5.4의 변경 항목). 유지: 금고·보안 입력의 엄격 판정.

## 7. 위험도와 증거
- **고위험.** 연결 스레드와 웹 루프 사이의 넘기기·잠금 없는 쓰기(동시성), `deliveries` 열 추가(저장 구조), 허락 흐름과 읽기 전용 제한(권한)에 닿는다. 성격: 의미 변경.
- 필요한 증거 수준: AC1~AC7·AC9·AC10은 2(대역 통합), AC8은 3(임시 환경의 실제 Hermes 실행). 가짜 모델을 쓰므로 실물 증거(4)는 아니다. 사용자 화면 확인은 배포 뒤 남는다.
- 되돌리는 조건: 배포 뒤 답이 다른 질문에 붙음, 같은 답이 두 번 뜸, 읽기 전용이어야 할 차례가 도구를 씀, 연결이 계속 다시 붙어 부하가 생김 중 하나.
- 되돌리는 방법: 이 작업의 커밋을 되돌린 판을 다시 설치한다. 열은 남겨도 이전 코드가 읽는다. **한계:** 이전 코드는 후속 전달을 일반 전달로 본다. 실패한 후속 전달에서 '다시 시도'를 누르면 원래 사용자 글이 다시 전송된다. 되돌릴 때 이 점을 사용자에게 알리고, DB 백업(기존 업데이트 절차) 뒤 진행한다. 사용자 DB를 자동으로 고치지 않는다.
- **독립 검증:** 통합·커밋 뒤 이 대화의 점검은 자체 점검이며 판정은 최대 부분 완료다. 하위 에이전트가 이 대화와 같은 모델이라 독립 검증을 대신하지 못한다. 커밋 뒤 질문 도구로 (1) 구현에 참여하지 않은 다른 모델의 읽기 전용 최종 검증을 먼저 받기(권장), (2) 독립 검증 없이 푸시 승인으로 가기 중에서 고르게 한다. 검증자는 이 문서, 변경 내용, 시험 로그를 받는다. 사용자가 (2)를 고를 때만 부분 완료임을 밝히고 푸시 승인을 요청한다.

## 8. 갈래
병렬 갈래: 있음. 공유 파일을 먼저 커밋한 뒤 G·A·B·C·D가 동시에 시작한다. 갈래 사이 선행은 없다(최장 사슬 1).

| 갈래 | 담당 파일 | 난이도 | 완료 조건 |
| --- | --- | --- | --- |
| G | `hermes_gateway.py`, `test_gateway_watch.py` | 어려움 | AC6 연결 쪽 |
| A | `adapter.py`, `gateway_frames.py`, `auto_turns.py`, `head/vault_relay.py`, `fake_gateway.py`, `test_turn_admission.py`, `test_auto_turns.py`, `test_vault_integration.py` | 어려움 | AC1·2·3·5 어댑터 쪽 |
| B | `engine.py`, `follow_up.py`, `runtime.py`, `fake_hermes.py`, `test_follow_up.py` | 어려움 | AC2~6 화면 쪽 |
| C | `service.py`, `status.py`, `head/memory_store.py`, `head/vault_requests.py`, `studio/dispatch.py`, `test_follow_up_consumers.py` | 보통 | AC7·9·10 |
| D | `scripts/hermes/`의 `check-compat.sh`, `check_compat.py`, `fake_model_server.py`, `compat_follow_up.py`, `test_follow_up_compat.py`, `README.md` | 어려움 | AC8 준비(실행은 통합 뒤) |

공유 파일(이 대화만): `docs/api-contract.md`, `docs/api-examples`, `CHANGELOG.md`, `plugin/hejo_app/runner.py`, `store.py`, `constants.py`, `plugin/tests/test_executing_turn.py`.

통합 뒤 이 대화가 전체 플러그인 시험, `--follow-up`(이번 코드와 기준 커밋), `check-examples.py`, `check-private.sh`를 돌리고 커밋한다.

## 9. 제외·미확정
- 제외: HEJO가 꺼져 있는 사이 시작했거나 끝난 자동 차례의 복구, Hermes 게이트웨이 재시작으로 재생할 수 없는 결과, 24시간·20개를 넘는 세션의 재시작 뒤 감시, 위임 결과의 헤드 재보고, 후속 차례 안의 보안 입력·금고·기기 도구·개발실 전달 도구(지금도 턴이 끝나면 쓸 수 없다).
- 미확정: watch_match류 알림의 `display_kind`. D에서 관측하고, 허용 목록에 없는 종류는 표시하지 않는다.
- 병합 주의: `hejo/artifact-menu`가 `engine.py`·`store.py`·계약을, `head-devroom`·`webapp-ios`가 계약을 고치는 중이다.

## 10. 보완(3판): 자동 차례 뒤에서 기다린 내 질문의 보안 입력
2026-12-23 사용자 결정: 이번에 함께 고친다. 푸시 전에 다른 모델의 독립 검증을 받는다. 기준은 이 브랜치의 `146c77d8`이고 1~9절은 그대로다.

### 10.1 원인
`head/secure_input_relay.py`의 `SecureInputTurn`은 질문을 접수하기 직전부터 모든 이벤트를 본다. 처음 본 차례를 내 차례로 여기고 어떤 `message.complete`에서든 권한을 닫는다. 앞에 자동 차례가 있으면 내 차례가 시작되기 전에 닫힌다. 재현: 연결 함수 호출이 평소 1회, 겹치면 0회. 기준 커밋 `0cf482ec`도 같은 판정이다. `plan-review.md` B1의 반박 가운데 '겹쳐도 내 질문의 보안 입력은 막히지 않는다'는 부분은 틀렸다. 금고(`VaultRelay`)는 순번이 건너뛰어도 되므로 막히지 않는다.

### 10.2 수락 기준
| ID | 조건 | 시험 |
| --- | --- | --- |
| AC11 | 자동 차례가 (가) 접수 전부터 돌던 중, (나) 접수와 영수증 사이에 시작, (다) 영수증보다 먼저 끝남, (라) 둘 이상 이어짐, (마) 줄 선 알림이 취소됨 가운데 어느 경우든, 내 차례에서 탭 확인 뒤의 보안 입력이 연결 함수를 정확히 1회 부른다. 영수증이 내 `message.start`보다 늦게 와도 같다 | `test_secure_input_overlap.py` |
| AC12 | 자동 차례가 부른 보안 입력·브라우저 도구는 연결 함수를 0회 부른다. 자동 차례의 탭 확인은 내 차례의 근거가 되지 않는다. 내 차례가 시작된 뒤 다른 접수의 이벤트, 순번 빈틈, 재생, 끊김, 세대 왕복이 있으면 지금처럼 닫힌다 | 같은 파일, `test_secure_input_relay.py`(기대값을 바꾸지 않는다) |
| AC13 | 임시 환경의 실제 Hermes에서 겹친 질문의 보안 입력 호출이 그 전달 번호로 연결 함수에 1회 닿고, 그때 권한이 살아 있다. 같은 검사를 `146c77d8`로 돌리면 실패한다 | `check-compat.sh --follow-up`의 새 장면 F7 |

### 10.3 설계
- **기다림 단계를 둔다.** 내 접수의 `message.start`를 보기 전까지다. 이 단계에서도 구독, 세션, 재생 구간, 순번 연속, 재생 표시 없음, 프로필·권한 구간(`authority_epoch`) 확인은 그대로 하고 어긋나면 닫는다. 다른 접수의 차례 이벤트와 완료만 닫는 이유에서 뺀다.
- **영수증 전에는 누구 차례인지 모른다.** 처음 본 차례를 후보로 두고 지금처럼 도구 상태를 따라간다. 후보에서 규칙 위반이 나오면 바로 닫지 않고 후보에 '깨짐'을 적는다. 후보가 끝나거나 다른 접수의 차례가 시작되면 그 접수는 '내 차례가 아님'으로 적고 도구 상태를 모두 지운다.
- **영수증을 받으면 정한다.** 후보가 내 접수면 이어 가고, 깨졌으면 닫는다. 내 접수가 '내 차례가 아님'에 있으면(이미 끝났거나 시작을 못 봄) 닫는다. 그 밖에는 도구 상태를 지우고 내 시작을 기다린다.
- **세대 확인.** 다른 차례의 시작을 볼 때마다 '세대 변경 횟수가 그 시작 하나로 설명되는지' 확인하고 기준을 옮긴다. 설명되지 않는 변경(왕복)은 지금처럼 닫는다. 다른 차례를 본 뒤의 내 세대는 그 차례보다 커야 한다.
- **내 차례가 시작된 뒤의 판정은 한 줄도 느슨하게 하지 않는다.** 연결 함수는 지금처럼 영수증으로 확인된 뒤 내 차례의 도구에서만 부른다. 기억하는 접수 수에는 기존 상한을 쓴다.
- 기존 경로 판정: 교체(같은 클래스 안에서 '처음 본 차례가 내 차례'라는 가정을 없앤다). 새 우회 경로는 두지 않는다. `adapter.py`는 바꾸지 않는다.
- 버린 안: 자동 차례가 끝난 뒤 접수하기. 내 질문이 HEJO에서 기다리게 되어 5.3의 허락 화면 문제가 다시 생기고 시작 시각을 알 수 없다.

### 10.4 실제 Hermes 장면 F7
F2처럼 자동 차례를 붙잡아 둔 동안 질문을 보낸다. 그 질문의 모델 응답이 `hejo_secure_input`(`mode: "screen"`)을 부른다. 검사는 HEJO의 연결 함수를 기록 함수로 감싸 전달 번호, 호출 횟수, 그때 `live()`를 적는다. 도구가 직원에게 보이지 않거나 질문이 Hermes 대기열에 없었으면 `FAIL 조건 미발생`이다. 실제 입력 화면·브라우저·값은 쓰지 않는다.

### 10.5 갈래와 위험
병렬 갈래: 없음(갈래 3개 미만). 다만 담당 파일이 겹치지 않아 S와 H를 동시에 진행한다(최장 사슬 1).

| 갈래 | 담당 파일 | 난이도 | 완료 조건 |
| --- | --- | --- | --- |
| S | `plugin/hejo_app/head/secure_input_relay.py`, `plugin/tests/test_secure_input_overlap.py`(신규) | 어려움 | AC11·12 |
| H | `scripts/hermes/`의 `fake_model_server.py`, `compat_follow_up.py`, `test_follow_up_compat.py`, `README.md` | 보통 | AC13 준비(최종 실행은 통합 뒤) |

공유 파일(이 대화만): `docs/api-contract.md`(6절 **후속 답**에 '기다린 내 질문은 자기 차례에서 보안 입력도 쓸 수 있다' 한 문장, 별도 `contract:` 커밋), 작업 문서.

- 위험도: 고위험(보안 권한 판정). 잘못되면 자동 차례가 입력 카드를 띄울 수 있으므로 AC12의 거절 시험을 AC11보다 먼저 쓴다. 판정을 일부러 약하게 바꿔 시험이 실패하는지도 본다.
- 통합 뒤: 전체 플러그인 시험, `--follow-up`(이번 코드와 `146c77d8`), 저장소 검사, 커밋. 이어서 구현에 참여하지 않은 다른 모델이 읽기 전용으로 전체 변경(`0cf482ec`부터)을 검증한다. 지적을 처리한 뒤에만 푸시 승인을 요청한다.
- 제외: 후속 차례 안의 보안 입력(계속 거절), 겹친 질문의 검색 화면 사진(`search_evidence.py`, 답에는 영향 없음).

## 11. 보완(4판): 남은 한계 없애기
2026-12-23 사용자 요청. 기준은 이 브랜치의 `4e5801a5`이고 앞 절과 다르면 이 절을 따른다.

### 11.1 원인과 방향
한계 대부분은 원인이 하나다. 놓친 이벤트를 순서·세대·시각으로 **추정**했다. Hermes는 정답을 이미 준다. 실제 Hermes(v1.0.6, 임시 환경)에서 확인한 사실은 다음과 같다.
- **대기 목록(`pending`).** `session.info` 이벤트와 `session.resume` 응답에 같은 모양으로 온다. 행마다 `admission_id`, `status`(`queued`·`started`·`unknown`), `automation`, `input_id`가 있다. HEJO 질문의 `input_id`는 전달 id(`dlv_…`)다. 모든 차례에서 `queued` 행이 `message.start`보다 먼저 왔고 바로 뒤에 `started` 행이 왔다. 이 값들은 v1.0.2 태그부터 있다.
- **대화 기록(`messages`).** 내 질문의 사용자 행에는 `display_metadata.submission_id`(전달 id)가, 자동 차례의 사용자 행에는 `display_kind`가 있다. 행마다 `timestamp`(epoch 초)가 있고 마지막 직원 행이 답이다.
- **열린 요청(`prompts`).** `approval.request`·`clarify.request`의 payload와 같은 사전이다.
- `watch_patterns` 차례는 `message.start`에 종류가 없지만 대기 목록의 `automation`은 참이다. 대화 기록에서는 `internal_notification`이다.

방향: 추정 규칙을 걷어내고 **Hermes 기록과 대조하는 한 가지 방법**으로 바꾼다. 새 저장소·설정·DB 열은 만들지 않는다.

### 11.2 사용자 결정(2026-12-23)
- 자동 차례의 답은 종류와 관계없이 보인다. 말없이 끝나면 숨긴다. 숨은 차례만 다루는 코드를 없앤다.
- 계약 변경 네 가지를 승인했다. (1) 끊기거나 꺼진 사이 끝난 답을 최근 24시간 분까지 기록에서 채운다. (2) 메시지에 후속 답 표시를 더하고 앱이 '다시 시도'를 숨긴다. (3) 줄 선 질문을 중지하면 `prompt.cancel`로 취소한다. (4) 내 차례 중 다른 알림의 취소는 보안 입력을 막지 않는다.

### 11.3 수락 기준
| ID | 조건 | 시험 |
| --- | --- | --- |
| AC14 | HEJO가 꺼진 사이 끝난 자동 차례의 답이 다시 켜진 뒤 한 번만 뜬다. 다시 켜기를 반복해도 늘지 않는다. 둘 이상이면 순서대로 모두 뜬다. 24시간보다 오래된 답과 침묵은 뜨지 않는다 | 단위, 실제 Hermes F8 |
| AC15 | 내 질문이 도는 중 HEJO가 다시 시작돼도 그 답이 뜬다. 사용자가 중지한 질문의 답은 되살리지 않는다 | 단위, F9 |
| AC16 | 재생할 수 없는 끊김 뒤 내 질문은 자기 답으로만 닫힌다. 시작부터 뒤 차례의 끝까지 모두 놓쳐도 같다. 다른 차례의 답을 쓰거나 끝없이 기다리지 않는다 | 단위 |
| AC17 | 듣지 못한 사이 뜬 허락·질문이 다시 붙은 뒤 한 번 뜨고 답하면 풀린다. 그새 풀린 요청은 뜨지 않는다 | 단위, F10 |
| AC18 | 상태 확인과 출력 무늬 알림의 답이 보인다. 그 차례의 허락은 그 답에 뜨고 뒤의 내 질문에는 뜨지 않는다. 그 차례의 도구 호출은 후속 전달 기준으로 판정된다 | 단위, F6 |
| AC19 | 중지하면 줄 선 내 질문이 Hermes에서 취소되고 나중에 실행되지 않는다. 멈춘 대기열의 질문도 취소한 뒤 오류로 닫는다 | 단위 |
| AC20 | 후속 답에는 `follow_up: true`가 있고 다른 메시지에는 키가 없다. 앱은 실패한 후속 답에 '다시 시도'를 보이지 않는다 | 플러그인·앱 시험 |
| AC21 | 내 차례 중 다른 접수의 취소 완료는 보안 입력을 막지 않는다. 그 밖의 다른 접수 이벤트·순번 빈틈·재생·끊김·세대 왕복은 지금처럼 닫는다. 질문을 접수하는 순간 온 이벤트를 빠뜨리지 않는다 | 단위, F7 |
| AC22 | 깨우기 전달 뒤의 후속 차례가 낸 허락은 거절하고 질문은 건너뛴다(깨우기 턴과 같다) | 단위 |
| AC23 | 아래 '없앨 것'이 코드에 남지 않고 `adapter.py`와 `auto_turns.py`를 합친 줄 수가 지금(1,011줄)보다 줄어든다 | 검토 |

### 11.4 설계
**차례 열기.** 권위는 대기 목록 하나다. `auto_turns.py`가 접수번호 → 행을 기억하고, `message.start`나 `started` 행을 보면 그 행으로 정한다. 듣는 중인 내 전달이면 내 차례다. `automation`이 참이면 자동 차례로 넘긴다. HEJO 전달 번호인데 듣는 곳이 없으면 `resumed` 차례로 넘긴다. 나머지(다른 화면에서 친 글)는 넘기지 않는다.

**다시 맞추기.** 재생으로 잇지 못했거나 처음 붙었을 때(`needs_snapshot`) 응답 하나로 세 가지를 맞춘다.
- 대기 목록의 `started` 행으로 지금 도는 차례를 연다. 이미 연 차례면 그대로 둔다.
- `prompts`를 요청 이벤트로 넣는다. 이미 보인 번호는 건너뛴다. 끊길 때 열려 있었는데 목록에 없는 번호는 풀린 것으로 알린다. 끊긴 뒤 새로 온 요청은 건드리지 않는다.
- 대화 기록에서 끝난 차례를 읽는다. 순수 함수 하나가 행 목록을 `(내 전달 id 또는 없음, 자동 여부, 최종 글 또는 없음, 끝난 시각, 바로 앞 내 전달 id)`로 바꾼다. 차례를 시작한 사용자 행의 `message_id`가 접수번호(자동 차례는 `input_id`)이므로 도는 차례와 열려 있던 차례를 번호로 찾는다. 열려 있던 자동 차례는 자기 번호의 글로 닫는다. 나머지는 `at`을 담아 넘긴다. 이 프로세스가 마지막으로 완료를 본 시각 이전 것은 넘기지 않는다.

**내 질문의 끝.** 스냅숏에서 자기 전달 번호만 본다. 기록에 답이 있으면 그 글로 완료한다. 대기 목록에 있으면 기다린다. 대기열이 멈췄으면(`queue_held` 또는 `unknown` 행) `prompt.cancel` 뒤 오류로 닫는다. 어디에도 없으면 오류로 닫는다.

**중지.** 도는 차례는 `session.interrupt`, 줄 선 내 접수는 `prompt.cancel`이다. 영수증을 아직 못 받은 접수는 받자마자 취소한다. `prompt.cancel`은 막 시작한 접수도 같은 호출에서 멈춘다.

**고정 인터페이스.** `AutoTurn = {session, after, events, at: float | None = None, resumed: bool = False}`. `kind`는 없앤다. `at`은 기록에서 찾은 차례가 끝난 시각이고 도는 차례는 `None`이다. `resumed`면 `after`가 그 질문 자신의 전달 id다. 가짜 러너의 `auto_turn(session, *steps, after=None, at=None, resumed=False)`도 같다.

**엔진.**
- `at`이 있으면 플러그인이 시작하기 전에 그 주제 세션에서 완료(`done`)된 전달의 가장 늦은 `finished_at`과 초 단위로 비교해 이미 지난 것은 버린다. 실패하거나 재시작이 닫은 전달은 세지 않는다. 24시간(`FOLLOW_UP_WATCH_HOURS`)보다 오래된 것도 버린다.
- 기록에서 채운 전달의 `finished_at`과 메시지 `completed_at`은 `at`이다. 그래서 다시 맞춰도 겹치지 않고 화면의 시각도 맞다.
- `resumed`는 이번 시작에서 `recover()`가 닫은 전달일 때만 받는다. 답은 그 전달의 후속 답으로 뜬다.
- 앞 전달이 깨우기면 후속 차례의 허락·질문은 `_decline`으로 답한다.

**앱.** `Message.followUp`(없으면 거짓)이 참이면 '다시 시도' 버튼이 없다. 서버의 409는 그대로 둔다.

**감시 간격.** 마지막 대기를 120초에서 30초로 줄인다. 놓친 답은 다시 붙을 때 채워지므로 늦게 뜰 뿐 사라지지 않는다.

**없앨 것.** `asked`·`doubted`·`unheard_request`·`open_requests`·옛 `early`(보이지 않는 차례의 요청)·`_stop_started`(auto_turns), `raised`·`others`·`passed`·`own_generation`·`_left_queue`·`_ended`(adapter), `FOLLOW_UP_KINDS`(constants), `AutoTurn.kind`.

### 11.5 갈래
공유 파일은 통합 담당이 갈래를 시작하기 전에 고정한다. `contract:` 커밋(계약·예시)과 `runner.py`·`constants.py`·`hermes_surface.json`·`fake_hermes.py`·`fake_gateway.py`다. 가짜 게이트웨이는 `automation`·`input_id`가 있는 대기 목록, 기록의 `submission_id`·`display_kind`·`timestamp`, `prompt.cancel`을 실제 모양으로 낸다.

| 갈래 | 내용 | 난이도 | 완료 조건 |
| --- | --- | --- | --- |
| A | 연결 계층: 차례 열기, 다시 맞추기, 내 질문의 끝, 중지, 보안 입력 객체를 듣기 시작할 때 만들기 | 어려움 | AC16~19·23, AC21의 접수 순간 |
| E | 엔진·저장: `at`·`resumed` 판정, 깨우기 거절, `follow_up` 필드 | 어려움 | AC14·15·20·22 |
| S | 보안 입력: 내 차례 중 다른 접수의 취소 완료를 지나보냄 | 보통 | AC21 |
| M | 앱: 필드 읽기와 버튼 규칙 | 쉬움 | AC20 |
| H | 실제 Hermes 장면: F6을 판정으로 승격, F8·F9·F10 추가 | 보통 | AC14·15·17·18 준비 |

모두 동시에 시작한다. 선행은 없다.

### 11.6 위험과 검증
- 위험도: 고위험(보안 권한, 답의 중복·유실). 중복이 가장 큰 위험이다. 다시 켜기 반복, 연속 끊김, 같은 초에 끝난 차례를 시험한다.
- 시각 비교는 같은 기기에서 도는 Hermes와 HEJO를 전제로 한다.
- 처음 적용할 때 최근 24시간에 놓친 답이 한꺼번에 뜰 수 있다. 의도한 동작이다.
- 통합 뒤: 전체 플러그인 시험, 앱 시험(`scripts/test-app.sh`), `--follow-up`(이번 코드와 `4e5801a5`. F6·F8·F9·F10은 이전 코드에서 실패해야 한다), 저장소 검사. 이어서 구현에 참여하지 않은 다른 모델이 읽기 전용으로 검증한다. 지적을 처리한 뒤에만 푸시 승인을 요청한다.

### 11.7 그대로 두는 것
- 깨우기·보고의 제한은 계속 바로 앞 차례를 기준으로 한다. 고장이 아니라 정한 규칙이다. 작업을 시작한 차례를 찾으려면 명령 번호를 따로 기록해야 해 구조가 커진다.
- 24시간이 지난 답과 Hermes에서 지워진 대화는 채우지 않는다.
- Hermes 웹앱을 다시 켠 뒤 앱의 첫 요청이 있어야 듣기 시작하는 것은 같다. 그때 놓친 답과 열린 요청을 모두 채우므로 앱을 열면 보인다.
- 실제 앱 화면은 배포 뒤 사용자가 확인한다.
