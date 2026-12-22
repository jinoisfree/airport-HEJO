# 계획 검증 기록: a42886c1 / 헤드 채팅에서 개발하기

## 1차 검증 (2026-12-22)

- 검증한 계획 지문(planHash): `588a321e4db8358770b52b36d693280d2b2e3de540e94691d6a5ddcc69845e92`
- 판정: **BLOCKED** (차단 3건, 권고 6건)
- 처분: 9건 모두 수용. 반박·보류 없음. 보완본은 같은 폴더의 `handoff.md`(345행)다.
- 확인 방법: 지적의 근거 코드를 `0cf482e`에서 직접 읽어 대조했다(`plugin/hejo_app/studio/development/jobs.py`, `plugin/hejo_app/service.py`, `plugin/hejo_app/topic_delete.py`, `plugin/hejo_app/natural_control.py`, `apps/macos/HejoCore/Sources/HejoCore/Events/PendingBoard.swift`, 규칙 `30-verification.md` 40행). 구현과 시험은 아직 없다.

| 지적 | 심각도 | 처분 | 이유와 반영 |
|---|---|---|---|
| R1 푸시 완료가 화면에 닿지 않음, 다시 연 뒤 옛 pushed | 차단 | 수용 | 푸시 성공 세 경로가 모두 `state="completed"`로 바꾸는 것을 확인했다(`jobs.py` 1344·2191·2295). 기존 규칙대로면 `head_view`가 `None`이 돼 시안의 '반영 완료·DEPARTED'가 한 번도 나오지 않는다. **반영 판정을 작업 행으로만** 하게 고쳤다: `state`가 `completed`이고 작업 행의 `push_state`가 `pushed`면 반영이고, 이 짝은 `DEPARTED`·`landed`로 계속 보인다. 푸시 없이 완료 처리한 짝만 `None`이다. 흐름의 `push_state`는 반영 판정에 쓰지 않고, 주기 감시는 `landed`를 적지 않으며 흐름이 옛 `pushed`를 가리키면 `build`로 적는다(`_cmd_reopen`이 작업 행의 `push_state`를 비우는 것을 확인, 1602~1610행). 반영: REQ-HD-03, 4.1절 짝 규칙·화면 값, AC-05, 새 **AC-23**(푸시 성공 → `dev_link` → 이벤트 통합 시험, 다시 열기 시험), 10절 |
| R2 발주 거절의 DELAYED를 구현할 수 없음 | 차단 | 수용 | `lead_order`의 거절이 기록 없이 `ApiError`로 끝나는 것을 확인했다(2491~2527행). 저장 자리와 규칙을 정했다. 저장: 새 칸 `head_hold`(코드). 쓰는 때: 짝인 작업의 발주가 `base_sync` 거절·개발 준비 미충족·세션 생성 실패로 끝날 때, 오류를 올리기 전. 해제: 같은 작업의 발주 성공. 짝이 취소·보관·삭제되면 함께 사라진다. 주기 감시는 건드리지 않는다(읽을 때 작업 행의 `head_hold`와 합쳐 `status`를 정하므로 덮이지 않는다). 전달: `dev_link.hold`(코드), `dev_list` 행의 `status`·`hold`(문장), 팀장의 도구 결과. 문구 출처: 4.1절의 코드 7개 표(`basesync.REASONS`, `headlink.HOLD_TEXT`, 앱의 `DevRoomWindow.notice`). 팀장의 요청 쪽 잘못은 멈춤으로 적지 않는다. 반영: REQ-HD-07, 4.1절 action 표·화면 값, 4.2절, 새 **AC-24**(주기 감시 여러 번 뒤에도 유지, 재발주 성공 뒤 해제) |
| R3 짝이 풀리는 경로 누락 | 차단 | 수용 | (가) `delete_project`가 프로젝트 행만 지우고 주제는 외래 키로 함께 지워지는 것을 확인했다(`service.py` 666~682행). 정적 `unlink_head_project(db, project_id)`를 더하고 VIEW 갈래(`service.py` 담당)가 지우기 전에 부른다. (나) 작업 삭제는 항상 `commit_delete`를 거친다(`_cmd_delete` → `chat.commit_delete`). 조립(`topic_delete.py`, 계획 대화 담당)이 잠금 아래 읽어 둔 행의 `head_topic_id`로 커밋 뒤 갱신 이벤트를 낸다. (다) Paseo에서 직접 보관해 `_store_archived`로 반영되는 경우도 짝을 풀고 알린다(JOBS). 알림은 "짝인 작업의 여섯 칸이 바뀐 모든 커밋 뒤"로 정의하고 `_update`·`_txn` 한 곳에 모으게 했다. 반영: 4.1절 `notify`·짝 규칙, 4.2절, AC-05·19, 9.2절 담당 배정 |
| R4 `dev_start` 부분 실패 복구 | 권고 | 수용 | 행을 만든 뒤 주제 열기·첫 전달이 실패하면 짝만 남아 그 헤드 주제가 막히는 것을 확인했다(1014~1051행, 1500~1505행). 시작되지 않았으면(`started`가 0) 그 자리에서 짝을 푼다. 같은 요청의 재시도는 그 행을 다시 짝으로 삼아 기존 재시도 경로로 잇고, 새 사용자 글은 새 작업을 만든다. 시작되지 않은 행은 `dev_list` 후보와 `dev_tell` 대상에서 뺀다. 반영: 4.1절, AC-01 |
| R5 뒷면이 개발실의 담당 설정을 함께 씀 | 권고 | 수용 | `hosted`에서는 이름·아바타·고정 표시를 기존 인자 `leadProfile`(= `link.lead`)에서 읽고 `model.studioAssignment`를 읽지도 쓰지도 않는다고 고정했다. 쓰는 경로(담당 고르기, 팀장 고정, 고용, 팀장 없음 안내의 버튼, `talk(to:)`)는 `hosted`에서 그리지 않거나 동작하지 않는다. 반영: 4.2절, AC-12(개발실 담당이 다른 직원인 경우), 9.2절 BACK |
| R6 현재 브랜치 확인, 동시 발주 | 권고 | 수용 | 작업 사본이 대상 브랜치가 아니면 건드리지 않는다(뒤처지지 않았으면 통과, 뒤처졌으면 `base_branch`로 거절). 대상 사본 잠금을 더해 `busy` 계산부터 작업 공간 열기까지 한 번에 하나만 돈다. 잠금 순서는 항상 작업 → 대상 사본이고 이 잠금을 잡는 곳은 `lead_order`뿐이라 서로 물리지 않는다(`_others`가 세션 없는 팀장 작업을 세지 않는 것을 확인, 2054~2066행). 반영: REQ-HD-07, 4.1절, AC-09 |
| R7 `public` 대상이 미확인 가정 | 권고 | 수용(확인 완료) | 대상 정책 파일을 읽어 확인했다: `public`은 공개 대상, 저장소 airport-HEJO, 브랜치 `main`, 작업 사본 `~/hejo-repos/airport-HEJO`. 파일은 `/private/var/db/hejo-studio/<사용자 번호>/Targets/targets.json`으로 `~/.hermes` 밖이며 읽기만 했다. 반영: 10절 [가정] → [확인] |
| R8 기준 문구 불일치 | 권고 | 수용 | (가) AC-06을 "`dev_link`가 `null`이고 그 밖은 지금과 같다"로 고쳤다. (나) AC-11의 "두 줄"을 "세 줄"로 고쳤다(REQ-HD-05·시안과 일치). (다) `PendingBoard.apply` 규칙에 "보관되지 않은 주제"를 넣었다. 채팅 명령의 대기 안내(`natural_control.py` "대기 카드 주제 N개")는 개발 결정 대기 주제를 함께 세게 되며 문구는 그대로 둔다(결정 카드가 기다리는 주제라는 뜻이 같다). 반영: 4.1절, AC-06·11 |
| R9 최종 독립 검증 | 권고 | 수용 | 규칙 `30-verification.md` 40행과 일치한다. 6절에 "통합 점검은 자체 점검이고, 다른 모델의 최종 검증 증거가 연결되기 전까지 최대 부분 완료"를 적고, 9.1절에 푸시 승인 요청 때 "자체 점검 · 독립 검증 없음 · 부분 완료"와 검증할 커밋 범위를 적는 단계를 더했다. 독립 검증 대화는 호스트가 만들며 이 대화가 직접 만들지 않는다 |

### 사용자에게 알릴 것

- R1의 보완은 승인된 두 내용(완료 처리하면 기본 모양, 시안의 '반영 완료·DEPARTED' 모양)이 서로 부딪히던 것을 둘 다 지키는 쪽으로 푼 것이다. 달라지는 점: 푸시로 반영된 짝은 DEV PASS(`DEPARTED`·`반영`)로 계속 남고, 헤드 채팅에서 이 모양을 끝내는 길은 없다(보관은 AI 개발실에서 한다. 같은 주제에서 `dev_tell`로 이어 가면 진행 모양으로 돌아간다). 사용자가 '반영 뒤에는 기본 모양으로'를 원하면 `head_view`의 조건 한 줄과 AC-23만 바뀐다. 계획 결과 보고에 적어 알렸다.

### 이번 보완으로 바뀐 갈래 배정

갈래 수(11)·담당 파일·`sharedFiles`·선행(없음)은 그대로다. 내용만 늘었다: JOBS(멈춤 사유, 알림 한 곳에 모으기, 첫 전달 실패 복구, 대상 사본 잠금, `unlink_head_project`), BASE(현재 브랜치 확인, `REASONS`), VIEW(프로젝트 삭제 때 짝 풀기, `hold`), CORE(`DevLink.hold`), WINDOW(멈춤 문구), BACK(담당 설정 분리), C(계약에 위 규칙).

## 2차 검증 (2026-12-22)

- 검증한 계획 지문(planHash): `fb0414da5bd422a9050d28852f0845845a1de9636a7d19ca94ed7096811e0f25`
- 판정: **BLOCKED** (차단 1건, 권고 3건)
- 처분: 4건 모두 수용. 반박·보류 없음. 보완본은 같은 폴더의 `handoff.md`(355행)다.
- 확인 방법: 지적의 근거 코드를 `0cf482e`에서 직접 읽어 대조했다(`plugin/hejo_app/studio/devroom/__init__.py` 268~328행, `plugin/tests/studio/test_devroom.py` 298~308행, `jobs.py` 334~344·498~513·1253~1281·2450~2473행, `studio/service.py` 234~326행, `studio/development/git.py` 1~31행, `errors.py`의 `ApiError`, `store.py`의 보낸 쪽 id 표). 구현과 시험은 아직 없다.

| 지적 | 심각도 | 처분 | 이유와 반영 |
|---|---|---|---|
| S1 멈춤 문장이 팀장 도구 결과에 닿지 않음, 고칠 파일이 어느 갈래에도 없음 | 차단 | 수용 | `refuse_api`가 `ApiError`의 문장과 상세를 버리고 상태별 고정 문구와 `code`만 돌려주는 것, 시험이 본문 키를 `ok`·`error`·`code`로 고정한 것을 확인했다. 경로를 숨기는 기존 규칙은 유지하고 예외 하나만 뒀다: 상세의 `hold`가 `headlink.HOLD_TEXT`에 있는 코드일 때만 `error`를 **표에서 꺼낸** 문장으로 바꾸고 `hold` 키를 더한다(오류의 문장을 옮기지 않으므로 경로가 섞일 길이 없다). 그 밖에는 지금과 같다. 일곱 코드 모두 상세에 `{"hold": 코드}`를 싣게 했다(`base_sync` 거절 409, `not_ready` 503, `order_failed`). 팀장의 `status` 결과에도 `hold`를 싣는다. 담당: `plugin/hejo_app/studio/devroom`과 `plugin/tests/studio/test_devroom.py`를 JOBS 갈래에 배정했다(문장 표 `HOLD_TEXT`와 `lead_status`를 같은 갈래가 가진다). 반영: 4.1절 화면 값, 4.2절, AC-24(코드별 문장, 경로·작업 id 비노출, `hold`가 없거나 모르는 값이면 기존 모양), 9.2절 JOBS |
| S2 표가 없을 때의 정적 메서드 | 권고 | 수용 | `linked_job`이 `sqlite_master`로 표를 먼저 확인하는 것을 봤다. 새 칸은 `JobService`를 만들 때 더해지므로 "표가 없거나 `head_topic_id` 칸이 없으면 아무 일도 하지 않는다(`head_view`는 `None`, `head_waits`는 `[]`)"로 정했다. 반영: 4.1절 |
| S3 첫 전달의 확실한 실패와 결과 불명 | 권고 | 수용 | `ServiceChat._run`이 30초에서 끊고, `_chat`이 그런 예외를 모두 503으로 바꾸는 것을 확인했다. 예외 종류로는 가를 수 없어 전달 여부를 직접 확인하게 했다: `chat.delivered(topic_id, client_message_id)`(조립이 `ServiceChat`에 더한다. 글의 보낸 쪽 id는 저장소에 주제별로 남는다). 글이 있으면 성공으로 처리, 없으면 확실한 실패로 짝을 풂, 확인을 못 하면 짝을 유지한다. 남은 짝은 다음 `dev_start` 재시도(같은 메시지 id)나 `dev_tell`·`dev_list`의 확인으로 바로잡는다. 주제를 열지 못한 경우는 보낸 것이 없으므로 확실한 실패다. 반영: 4.1절, 4.2절(조립), AC-01 |
| S4 원격 읽기가 작업 잠금을 오래 쥠 | 권고 | 수용 | `_sequenced`가 작업 잠금을 기다리고 `lead_order`가 그 잠금 안에서 도는 것을 확인했다. 원격 읽기 시간 한도를 20초(`basesync.FETCH_TIMEOUT`)로, 그 밖의 `git` 명령은 기존 읽기와 같은 15초로 정했고 넘으면 `base_unreachable`로 거절한다. 반영: 4.1절, 4.2절, AC-09, 9.2절 BASE |

### 이번 보완으로 바뀐 갈래 배정

갈래 수(11)·선행(없음)·`sharedFiles`는 그대로다. JOBS 갈래의 담당 파일에 `plugin/hejo_app/studio/devroom`과 `plugin/tests/studio/test_devroom.py`를 더했다(다른 갈래·`sharedFiles`와 겹치지 않는다). 조립 파일 `studio/service.py`에 `ServiceChat.delivered`가 늘었다.

## 3차 검증 (2026-12-22)

- 검증한 계획 지문(planHash): `ee5edea8b05adec1e072f5bf433df0c75a4a57b433068d90c3f29339e8a727bd`
- 판정: **APPROVED** (권고 2건)
- 처분: 2건 모두 수용. 계획(갈래 11개, 담당 파일, `sharedFiles`, 선행 없음)은 그대로이고 `handoff.md`의 해당 문장만 다듬었다(356행).
- 확인 방법: `jobs.py`의 `_chat`(334~344행)과 `_ChatUnavailable`, `studio/service.py`의 `ServiceChat._run`을 `0cf482e`에서 읽었다. T2의 순환 참조는 실행해 보지 않았다.

| 지적 | 심각도 | 처분 | 이유와 반영 |
|---|---|---|---|
| T1 시간 초과 직후의 '없음'을 믿으면 두 번째 작업이 생길 수 있음 | 권고 | 수용 | `_run`은 `result(timeout)`에서 끊을 뿐 전송을 취소하지 않으므로 글이 뒤늦게 저장될 수 있다. `_chat`은 서비스가 판정해 거절한 `ApiError`는 그대로 올리고 그 밖의 예외(시간 초과 포함)만 503으로 바꾸므로 둘을 가를 수 있다. 규칙: 글이 없을 때 서비스가 거절한 오류면 확실한 실패(짝을 풂), 그 밖의 예외면 결과 불명(짝 유지). 남은 짝을 뒤에 확인할 때도 작업 행을 만든 뒤 120초가 지나야 '없음'을 확실한 실패로 본다. 전송을 취소하는 방식은 고르지 않았다(일반 채팅 서비스의 전송 도중 취소가 안전한지 확인하지 않았고, 짝을 유지하는 쪽이 고칠 곳이 적다). 반영: 4.1절 첫 전달 실패 규칙, AC-01(시간 초과 뒤 뒤늦은 저장 경우) |
| T2 `devroom`이 `headlink`를 가져올 때의 순환 참조 | 권고 | 수용 | 실제로 문제가 생기는지는 구현 때 드러난다. JOBS 갈래가 기존 등록 시험으로 확인하고, 문제가 있으면 함수 안에서 가져오게 4.2절에 적었다 |
