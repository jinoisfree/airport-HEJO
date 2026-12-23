# [설계 인계: a42886c1 / 헤드 채팅에서 개발하기]

## 0. 기준

- 저장소: airport-HEJO. 로컬 원본은 `~/project hejo`(다른 대화가 `hejo/webapp`을 쓰는 폴더다. 이 폴더에서 직접 작업하지 않는다).
- base_commit: `0cf482ecc885b4b0641c41f4148b94d774f41317`. 2026-12-22 계획 확정 시점의 `origin/main`이자 `hejo/webapp`이다(`git ls-remote origin refs/heads/main`으로 확인). 처음 기준이던 `aa6b9d9`는 그 조상이며 이미 원격 `main`에 들어 있다. `aa6b9d9` 뒤의 두 커밋은 `ChatView.swift`·`MessageScrollPolicy.swift`와 그 시험, 문서만 바꿨고 `plugin/`은 같다. 이 문서의 행 번호는 `0cf482e` 기준이다.
- 작업 폴더: base_commit에서 새 브랜치 `hejo/head-devroom`을 만들어 별도 worktree `~/hejo-worktrees/head-devroom`에서 작업한다.
- 작성일 2026-12-22. 승인 상태: 사용자가 목표와 화면 시안을 승인했다. 진행 방식은 병렬개발이다(계획 대화가 갈래마다 하위 에이전트를 만들어 같은 worktree에서 동시에 구현하게 하고, 통합·전체 점검·커밋을 직접 한다).
- 이 문서와 시안은 계획 담당 폴더(`(계획 대화의 작업 문서 폴더)/a42886c1-b8df-495a-b6b2-981c60c05ca4/`)에 있다. 하위 에이전트는 이 절대 경로로 읽기만 한다. `impl-report.md`는 계획 대화가 같은 폴더에 쓴다.

## 1. 공식 문서

- 저장소 규칙: `AGENTS.md`(계약 변경 절차, 개인정보 검사, 임시 `HERMES_HOME`, `scripts/test-app.sh`)
- 구조: `docs/ARCHITECTURE.md`(헤드, 개발팀장 지정·팀장 작업, 개발 세션 칸)
- 계약: `docs/api-contract.md` 1.9.1절 **hejo_head**·**개발팀장 도구 hejo_devroom**, 6절 **개발 작업**·**개발팀장과 외주**·**Paseo 개발 흐름**·**위임과 자동 보고**
- 확정 화면 시안: 이 폴더의 `ui-approved.html`(sha256 `0fe28e00d19e97756cbace49e9c6fe6d85947fccf1e265a7b06b4416aa4b9c75`, 시안 4, 머리 카드 A). 확정 시안 `design-drafts/hejo-mockup-v23.html`의 첫 화면을 그대로 쓰고 채팅 카드 안쪽만 바꾼 것이다. v23 파일은 고치지 않는다. `ui-build.py`는 시안을 만든 스크립트로 참고용이다(`python3 -I ui-build.py <v23.html> ui-approved.html`). 위쪽 '시안 조작' 줄은 제품 화면이 아니다.

## 2. 요구와 수락 기준

목표: 사용자가 AI 개발실로 가지 않고 관제실의 헤드 채팅만으로 개발을 맡기고, 지켜보고, 결정하고, `main` 반영까지 마친다.

| ID | 요구 | 정상 동작 | 핵심 실패 동작 |
|---|---|---|---|
| REQ-HD-01 | 헤드가 새 개발 작업을 만든다 | 짝이 없는 헤드 주제에서 헤드가 `dev_start`를 부르면 지정된 개발팀장의 팀장 작업(mode lead)이 하나 생기고 지시문이 팀장에게 간다. 그 작업의 AI 개발실 주제(팀장 대화)가 이 헤드 주제의 짝이 된다 | 이미 짝이 있는 헤드 주제에서는 만들지 않고 짝의 편명·제목과 함께 사유를 돌려준다(같은 개발이면 `dev_tell`, 다른 개발이면 새 헤드 주제). 팀장 미지정·개발 준비 미충족·깨우기 턴·개인 대화 참고 턴·사용자 원문 없는 턴이면 만들지 않고 짧은 사유를 돌려준다 |
| REQ-HD-02 | 헤드가 기존 작업에 이어서 지시한다 | 짝이 있는 헤드 주제에서는 `dev_tell`이 그 짝의 팀장 대화로 지시문을 보낸다. 완료된 작업은 다시 열어 보낸다. 짝이 없는 헤드 주제에서는 `dev_list`로 후보를 보고, 아직 어느 헤드 주제와도 짝이 아닌 airport-HEJO 대상 작업 하나를 `dev_tell`로 골라 짝으로 삼고 보낸다 | 다른 헤드 주제의 짝인 작업, 짝이 있는 주제에서 짝이 아닌 작업, airport-HEJO가 아닌 대상의 작업, 취소·보관된 작업, 없는 작업은 거절한다. 같은 사용자 글의 재시도는 한 번만 전달된다. 사용자 글 하나에서 개발 쓰기(`dev_start`·`dev_tell`)는 한 번만 성공한다 |
| REQ-HD-03 | 헤드 주제 하나 = 개발 하나 = AI 개발실 주제 하나 | 짝은 1:1이다. 헤드 주제 하나에 작업이 최대 하나, 작업 하나에 헤드 주제가 최대 하나다. 짝은 작업이 완료 처리돼도 남아 그 헤드 주제에서 이어 갈 수 있다. 짝은 주제 응답의 `dev_link`로 앱에 전달된다 | 짝은 옮겨 가지 않는다. 작업이 보관·취소되거나 헤드 주제가 지워질 때만 풀린다. 개발실에서 직접 시작한 작업은 스스로 짝이 되지 않는다. 화면의 개발 모양(DEV PASS·뒤집기)은 짝인 작업이 사용자의 완료 처리·보관·취소 전까지 보인다. 푸시가 성공해 저절로 완료된 작업은 완료 처리로 치지 않는다: `DEPARTED`·`반영` 모양으로 남고, `dev_tell`로 다시 열면 진행 모양으로 돌아가며, 보관하면 기본 모양이 된다 |
| REQ-HD-04 | 개발 쪽 소식은 화면 표시로 알린다(헤드 자동 보고 없음) | 사용자 결정이 필요해지면(시작 선택·질문·검토·푸시) 그 헤드 주제의 `PAGING`, '내 답 필요 N', 머리 카드 오른쪽 칸의 점, 개발실 창의 띠로 알린다(REQ-HD-09). 시스템 알림은 기존 개발실 알림을 그대로 쓴다. 헤드는 사용자가 물을 때 `dev_list`로 짝의 상태를 읽어 답한다 | 개발 쪽 사건으로 헤드 모델 턴을 만들지 않는다. Paseo·팀장의 출력이 헤드 모델의 입력으로 자동으로 들어가지 않는다 |
| REQ-HD-05 | 개발 중 머리 카드 | 연결된 작업이 있으면 채팅 머리가 DEV PASS 카드가 된다. 기본 탑승권과 같은 뼈대와 두께(한도 80pt)의 세 줄이다: 첫 줄은 작은 표지 `DEV PASS · 편명`, 둘째 줄은 굵은 제목(길면 말줄임)과 오른쪽의 상태판(상태 단어), 셋째 줄은 6칸짜리 얇은 진행 선과 그 오른쪽 끝의 지금 단계 이름(예: `계획`). 진행 선의 지금 칸은 은은하게 깜빡인다(약 2.2초 주기로 밝기만 오르내림). 오른쪽 칸은 기본 탑승권의 `TWR / GATE` 자리와 같은 모양으로, 지금 면을 큰 글자(`TWR` 또는 `DEV`)로 쓰고 그 아래에 작은 `⇄ DEV`(반대쪽 이름)를 둔다. 이 오른쪽 칸 전체가 뒤집기 버튼이고, 앞면에서 결정 대기가 있으면 작은 글자 옆에 점이 붙는다. 강조색은 상태색 하나만 쓴다(상태판, 단계 이름, 진행 선의 지금 칸, 카드 테두리). 앞면과 뒷면이 같은 카드를 쓴다 | 연결이 없으면 지금의 기본 탑승권 그대로이고 뒤집기가 없다. 머리 카드에는 Push 버튼, 팀장 이름·아바타, 경로 글자(관제실 → AI 개발실), 단계 이름 여섯 개를 두지 않는다. 푸시는 뒷면의 개발실 채팅에 원래 있는 자리(탭 줄의 Push, 기록 안의 푸시 카드)에서 기존 검토 창을 거쳐서만 한다. 깜빡임은 진행 중·결정 대기(`boarding`·`paging`)에서만 있고 반영 완료·멈춤(`departed`·`delayed`)과 '동작 줄이기'에서는 없다 |
| REQ-HD-06 | 앞면에 개발실 창, 눌러서 뒤집기, 뒷면은 개발실 채팅과 같은 화면 | 짝이 있는 헤드 주제의 앞면 대화 끝에 '개발실 창'이 하나 뜬다. 기존 작은 브라우저 창과 같은 상자 모양이고, 그 안에 그 작업의 AI 개발실 채팅이 작게 실시간으로 보인다. 이 창을 누르거나 머리 카드의 오른쪽 칸을 누르면 채팅 카드 전체가 뒤집혀 개발 화면이 된다(돌아올 때는 머리 카드의 오른쪽 칸). 뒷면은 기존 AI 개발실 채팅 뷰를 그대로 넣은 것이다(탭, 상태 줄, 기록, 카드, 사진, 모델·추론·권한, 받는 사람, 멈춤·재개, 완료 처리, 입력). 새로 만드는 누를 것은 머리 카드의 오른쪽 칸과 개발실 창 둘뿐이다. 한쪽에서 보낸 글과 누른 카드는 서버를 거쳐 다른 쪽의 다음 갱신(기존 주기 3초)에 보인다 | 개발실 창 안의 카드·버튼은 눌리지 않는다(어디를 눌러도 뒤집기만 한다. 작은 화면에서 시작·푸시가 잘못 눌리는 일을 막는다). 자동으로 뒤집히지 않는다(짝이 사라져 앞면으로 돌아오는 경우만 예외). 뒷면에는 보관 버튼, 개발 담당 바꾸기·고정, 새 주제 초안 조작이 없다(AI 개발실에서만). '동작 줄이기'에서는 움직임 없이 바뀐다. 라이트 화면에는 개발실 창과 뒤집기를 두지 않는다 |
| REQ-HD-07 | 개발 결과가 `main`으로 이어진다 | 헤드와 짝인 작업의 저장소는 airport-HEJO 하나다(대상 `public`으로 고정, 헤드는 대상을 고르지 않는다). 팀장은 그 대상으로만 발주할 수 있다. 대상 `public` 발주 전에 작업 사본을 원격 `main`과 비교한다: 같거나 앞서 있으면 통과, 깨끗하게 뒤처졌고 작업 사본이 대상 브랜치에 있으며 같은 대상에 세션이 살아 있는 다른 작업이 없으면 fast-forward 뒤 통과. 확인부터 작업 공간을 여는 데까지는 대상 사본마다 한 번에 하나만 돈다 | 뒤처졌는데 정리되지 않은 변경이 있거나, 갈라졌거나, 작업 사본이 다른 브랜치에 있거나, 원격을 읽지 못하면 사본을 건드리지 않고 발주를 거절한다. 사유는 팀장에게 도구 결과로 가고, 작업에 멈춤 사유(`hold`)로 남아 화면의 `DELAYED`와 헤드의 `dev_list`에 보인다(4.1절). 고정된 대상과 다른 대상의 발주는 거절한다. 뒤처지지 않았으면 미정리 변경만으로는 거절하지 않는다(지금 동작 유지) |
| REQ-HD-08 | 권한 경계를 유지한다 | 시작 선택, 질문 답, 검토 선택, 푸시, 부여, 동의는 사용자가 카드로만 한다 | 헤드의 새 명령과 팀장 도구로는 이것들을 할 수 없다 |
| REQ-HD-09 | 개발 쪽 결정 대기가 관제실에서 보인다 | 연결된 작업에 사용자 결정 대기(시작 선택·질문·검토·푸시)가 있으면 그 헤드 주제가 목록에서 `PAGING`으로 보이고 '내 답 필요 N'(상단 버튼, 펫 배지)에 그 주제가 한 번 세어진다 | 같은 주제에 다른 대기가 함께 있어도 한 번만 센다. 결정이 끝나면 빠진다. 연결이 없으면 지금 집계와 같다 |
| REQ-HD-10 | 예전 앱이 깨지지 않는다 | 새 응답 필드는 모두 없어도 되는 새 키로만 더한다. 기존 `delegations[]` 항목의 모양은 바꾸지 않는다 | `aa6b9d9`의 앱 모델로 새 응답 예시를 읽어도 실패하지 않는다 |

수락 기준과 시험은 8절 표에 있다.

## 3. 반드시 유지할 기존 계약

- `hejo_devroom`의 op 목록과 신원 대조(지정 팀장 + 그 작업의 팀장 대화 세션), 결정 대기 중 `tell` 거절.
- `hejo_head`의 신원 대조(등록 프로필 = 호출 프로필 = 홈 프로필, 헤드의 HEJO 주제 세션)와 기존 action의 입출력. 깨우기 턴에서는 `WAKE_ACTIONS`만 받는다.
- `/studio/jobs` 명령과 응답의 기존 필드, `request_id` 재전송 규칙, `revision` 규칙.
- 보고 전달을 만드는 길은 `HeadDesk.report` 하나이고 이번 변경은 그것을 쓰지도 바꾸지도 않는다(위임 한 건에 보고 한 번인 구조라 개발 사건에는 맞지 않는다). `studio_jobs`에 쓰는 주체는 `JobService` 하나다.
- 결과와 오류에 경로·저장소 주소·인증 정보·내부 오류 내용을 담지 않는다.
- 기존 앱과의 호환: 새 응답 필드가 없는 예전 서버, 새 필드를 모르는 예전 앱 모두 지금처럼 동작한다.
- AI 개발실 화면 자체의 동작과 모양.

## 4. 변경 후 책임과 흐름

- 헤드 도구(`plugin/hejo_app/head/`)는 인자 검사와 헤드 신원·턴 조건만 맡고, 작업 생성·이어가기·연결 저장은 조립 때 주입받은 개발 작업 서비스에 맡긴다. 개발 작업 서비스(`studio/development/jobs.py`)가 연결의 유일한 원본(`studio_jobs`의 새 칸)이다.
- 흐름: 사용자 글 → 헤드 턴 → `hejo_head` `dev_start`/`dev_tell` → `JobService` → 팀장 대화 → (기존) 팀장 `hejo_devroom` → Paseo. 반대 방향은 헤드 턴이 아니라 표시다: 서버의 기존 주기 감시(`JobService.tick`, `runtime._studio_ticks`가 돌린다)가 짝인 작업의 표시 값(`attention`, `stage`, `status`)을 작업 행에 적어 두고, 값이 바뀌면 그 헤드 주제의 기존 주제 갱신 이벤트를 낸다.
- 앱 앞면의 머리 카드는 주제 응답의 `dev_link`만으로 그린다. 앞면의 개발실 창과 뒷면은 헤드 채팅 전용 `StudioWorkspaceModel` 인스턴스 하나를 함께 쓴다: 선택을 짝인 작업에 고정하고, 알림은 `StudioSilentAttentionNotifier`로 꺼서 개발실 쪽 알림과 겹치지 않게 하며, 짝이 있는 그 헤드 주제가 화면에 열려 있는 동안만 주기 갱신한다(주제를 떠나거나 창이 가려지면 멈춘다). AI 개발실 화면의 인스턴스와 선택·초안을 함께 쓰지 않는다(지금 모델은 개발실 뷰 안에서 만들어지고 선택한 작업 하나의 기록만 가지므로, 한 인스턴스를 함께 쓰면 헤드 채팅에서 뒤집을 때 개발실의 선택이 바뀐다). 두 화면이 같은 것은 서버가 유일한 원본이기 때문이다.

### 4.1 갈래 사이에 고정하는 것

**헤드 도구의 새 action** (`hejo_head`)

| action | 필드 | 결과 rows |
|---|---|---|
| `dev_list` | 없음 | 이 헤드 주제의 짝이 있으면 그 작업 하나, 없으면 어느 헤드 주제와도 짝이 아니고 보관·취소되지 않은 airport-HEJO 대상 팀장 작업 최근 30개: `topic_id`, `flight`, `title`, `state`, `attention`, `stage`, `status`, `hold`(멈춤 사유 문장 또는 `null`), `updated_at`, `linked`(이 헤드 주제의 짝인지). 한 번도 시작되지 않은 작업(첫 전달 실패)은 후보에 넣지 않는다 |
| `dev_start` | `title`(120자 이하), `instruction`(8000자 이하) | `topic_id`, `flight`, `title`, `created` |
| `dev_tell` | `instruction`(8000자 이하), `topic_id`(짝이 있으면 생략. 짝이 없는 주제에서 기존 작업을 짝으로 삼을 때만 필요) | `topic_id`, `flight`, `title`, `reopened` |

- `topic_id`는 그 작업의 팀장 대화 주제 id다(작업 내부 id는 헤드에게 주지 않는다).
- `dev_start`·`dev_tell`은 사용자 글에 답하는 턴에서만 받는다. 깨우기 턴, 개인 대화 참고 턴, 직원 보고에 답하는 턴(`turn.relay_id`가 있는 턴)에서는 `connect`와 같은 방식으로 거절한다. `dev_list`는 읽기지만 깨우기 턴 허용 목록에는 넣지 않는다.
- 도구 설명에 넣을 안내: 헤드 주제 하나는 개발 하나와 짝이다. 먼저 `dev_list`를 본다. 짝(`linked`)이 있으면 같은 개발의 지시는 `dev_tell`로 잇고, 다른 개발이면 새 헤드 주제에서 시작하라고 사용자에게 알린다. 짝이 없으면 이어 갈 기존 작업이 후보에 있을 때 `dev_tell`, 없으면 `dev_start`. 고르기 어려우면 사용자에게 묻는다. 시작 선택·질문 답·푸시는 사용자가 카드로 한다. 저장소는 airport-HEJO 하나이며 고를 수 없다.

**개발 작업 서비스의 새 공개 메서드** (호출자는 조립부뿐)

```text
JobService.__init__(..., base_sync=None, notify=None)          # 둘 다 없어도 되는 키워드 인자
head_jobs(server_id, head_topic_id) -> list[dict]             # rows: topic_id, title, state, attention, stage, status, hold(문장|None), updated_at, linked
head_start(server_id, *, head_profile, head_topic_id, origin_key, title, instruction) -> dict   # topic_id, title, created
head_tell(server_id, *, head_profile, head_topic_id, origin_key, instruction, topic_id=None) -> dict   # topic_id, title, reopened
@staticmethod head_view(db, head_topic_id) -> dict | None     # job_id, topic_id, title, lead, attention, stage, status, hold(코드|None)
@staticmethod head_waits(db) -> list[str]                     # attention이 있고 head_view가 None이 아닌 짝의 head_topic_id
@staticmethod unlink_head(db, head_topic_id) -> None          # 헤드 주제 삭제 트랜잭션 안에서 부른다
@staticmethod unlink_head_project(db, project_id) -> None     # 프로젝트 삭제 트랜잭션 안에서, 프로젝트를 지우기 전에 부른다(그 프로젝트의 주제와 맺은 짝을 모두 푼다)
```

- 정적 메서드(`head_view`, `head_waits`, `unlink_head`, `unlink_head_project`)는 `studio_jobs` 표가 없거나 `head_topic_id` 칸이 아직 없으면 아무 일도 하지 않는다(`head_view`는 `None`, `head_waits`는 `[]`). 개발 작업 서비스를 붙이지 않은 환경에서도 주제·프로젝트 삭제와 주제 응답이 돌고, 새 칸은 `JobService`를 만들 때 더해지기 때문이다. 기존 `linked_job`도 표가 있는지 먼저 본다.
- 정적 메서드는 기존 `linked_job(db, topic_id)`·`unlink_trial(db, topic_id)`처럼 채팅 저장소의 연결(`store.conn`)을 받아 이벤트 루프 스레드에서 돈다. 작업 행에 적어 둔 값만 읽고 Paseo 연결부와 일반 채팅 경로를 부르지 않는다. `JobService._txn`을 쓰지 않는다(별도 연결의 `BEGIN IMMEDIATE`라 주제 삭제 트랜잭션과 서로 잠근다).
- 개발 작업 서비스는 편명을 모른다. `flight`는 조립부(헤드 쪽 어댑터와 `Views`)가 그 작업의 팀장 대화 주제 행에서 기존 `topic_flight_code`로 붙인다. 헤드 도구가 받는 행과 주제 응답의 `dev_link`에는 `flight`가 들어 있다.
- `notify(head_topic_id)`: 짝인 작업의 `head_topic_id`·`state`·`push_state`·`archived`·`head_hold`·`head_view`가 바뀐 모든 커밋 뒤에(잠금 밖) 그 헤드 주제로 한 번 부른다. 푸시 성공(세 경로), 완료 처리, 다시 열기, 보관(명령과 Paseo에서 직접 보관해 `_store_archived`로 반영되는 경우 모두), 취소, 멈춤 사유 기록·해제, 주기 감시의 값 변화가 모두 여기에 든다. 경로마다 흩어 적지 말고 `_update`와 `_txn`의 커밋 뒤 처리 한 곳에 모은다(직접 `UPDATE`하는 `_store_archived`는 따로 챙긴다). 짝이 풀릴 때는 풀리기 전의 헤드 주제로 부른다. 작업 스레드나 Hermes 스레드에서 불리며 예외가 나도 작업 처리는 이어 간다. 채팅 저장소의 연결로 도는 `delete_in_transaction`은 `notify`를 부르지 않는다: 조립(`topic_delete.commit_delete`)이 잠금 아래 읽어 둔 행(`job_guard`)의 `head_topic_id`로 커밋 뒤에 갱신 이벤트를 낸다. `base_sync(target, busy)`는 대상 `public` 발주에서 작업 공간을 열기 전에 부른다(아래 REQ-HD-07 항목).
- `origin_key`는 헤드가 답하고 있는 사용자 글의 메시지 id다(`turn.message.id`). 전달이 다시 시도돼 전달 id가 바뀌어도 같은 값이다. 사용자 원문이 없는 턴이면 `connect`와 같은 방식으로 거절한다. 요청 키는 (서버, 헤드 주제, origin_key)로 만든다: 같은 글에서 같은 요청이 다시 오면 처음 결과를 그대로 돌려주고, 같은 글에서 내용이 다른 두 번째 개발 쓰기는 409로 거절한다.
- `head_start`는 기존 `_create_lead`와 같은 경로로 만든다. developer는 지정된 팀장, beneficiary는 헤드 프로필, target은 `public`(airport-HEJO)이며 대상 정책(`_targets()`)에 없으면 거절한다. 헤드 주제와 짝인 작업(`head_topic_id`가 있는 작업)의 `lead_order`는 `public`이 아닌 `target`을 403으로 거절한다(지금은 팀장이 준 값으로 덮어쓴다: `jobs.py` `lead_order`). 팀장 안내문에 고정된 대상을 한 줄로 적는다. 첫 전달 앞의 팀장 안내는 기존 그대로 붙고, 지시문은 헤드가 대신 쓴 글로 표시된다.
- `head_tell`은 기존 `message`(to lead) 경로를 쓴다. 완료 상태면 기존 `reopen` 뒤에 보낸다. 시작되지 않은 작업(`started`가 0)의 처리는 아래 첫 전달 실패 규칙을 따른다.
- `head_start`의 첫 전달 실패는 확실한 실패와 결과 불명을 나눈다. 일반 채팅 경로는 30초를 넘기면 예외가 나지만 글은 이미 전달됐을 수 있고, `_chat`은 그런 예외를 모두 503으로 바꾸므로 예외 종류로는 가를 수 없다. 그래서 전달 여부를 직접 확인한다: `chat.delivered(topic_id, client_message_id) -> bool`(조립이 `ServiceChat`에 더한다. 그 주제에 그 보낸 쪽 id의 글이 있는지 읽는다. 읽지 못하면 예외).
  - 주제를 열지 못했으면(`topic_id` 없음) 확실한 실패다: 그 자리에서 짝을 풀고 오류를 올린다.
  - 첫 전달에서 예외가 나면 첫 전달의 메시지 id로 `delivered`를 확인한다. 있으면 전달된 것이다: `started`를 1로 적고 성공으로 돌려준다. 없을 때는 예외의 종류로 나눈다. 일반 채팅 서비스가 판정해 거절한 오류(`_chat`이 그대로 올리는 `ApiError`. 전송이 끝난 뒤의 결과다)면 확실한 실패다: 짝을 풀고 오류를 올린다. 그 밖의 예외(`_chat`이 503으로 바꾼 것. 30초 시간 초과가 여기에 든다)면 결과 불명이다: 시간 초과 때 전송은 취소되지 않아 뒤늦게 글이 저장될 수 있으므로, 직후의 '없음'을 믿지 않고 짝을 유지한 채(`started`는 0) 503을 올린다. 확인 자체가 실패해도 결과 불명이다.
  - 결과 불명으로 남은 짝은 다음 요청에서 바로잡는다. 같은 사용자 글의 같은 `dev_start`는 기존 재시도 경로(`_start_lead`)가 같은 메시지 id로 다시 보낸다(이미 갔으면 한 번만 간다). `dev_tell`과 `dev_list`는 `started`가 0인 짝을 만나면 먼저 `delivered`를 확인한다: 있으면 `started`를 1로 적고 이어 간다. 없으면 그 작업 행을 만든 뒤 120초가 지났을 때만 확실한 실패로 보고 짝을 풀며(`dev_tell`은 "개발 시작이 전달되지 않았습니다. 다시 시작하세요"로 409), 120초 안이면 뒤늦은 저장을 기다려 503이다(`dev_list`는 짝을 그대로 보인다). 확인이 실패하면 503이다.
  - 확실한 실패로 짝이 풀린 행(짝 없음, `started`가 0)은 `dev_list` 후보와 `dev_tell` 대상에서 빠진다(404). 같은 사용자 글의 같은 요청이 다시 오면 그 행을 다시 짝으로 삼아 이어 가고, 내용이 다른 재시도는 409이며, 사용자가 새 글을 보내면 새 작업을 만든다.
- 거절은 기존처럼 `ApiError`로 내고 헤드 도구가 짧은 한국어 사유로 바꾼다.
- 짝 규칙(1:1): `head_start`는 그 헤드 주제에 짝이 없을 때만 만들고 새 작업의 `head_topic_id`를 그 주제로 적는다. `head_tell`은 (가) 그 헤드 주제의 짝인 작업이면 보내고, (나) 그 헤드 주제에 짝이 없고 대상 작업도 짝이 없으며 대상이 `public`이면 짝으로 적은 뒤 보낸다. 그 밖에는 409로 거절하고, 헤드 도구는 짝의 편명·제목을 사유에 담는다. 짝은 작업의 잠금과 한 트랜잭션 안에서 확인·기록하고, 보관·취소되지 않은 작업 사이에서 `head_topic_id`가 겹치지 않게 저장소 제약으로도 막는다. 작업을 보관·취소하거나 헤드 주제를 지우면 `head_topic_id`를 비운다. 작업을 지워도 짝이 함께 사라진다. 헤드 주제가 든 프로젝트를 지우면 그 주제들의 짝을 먼저 푼다(프로젝트 삭제는 주제를 외래 키로 함께 지우고 주제 삭제 경로를 거치지 않는다). `head_view`는 짝이 없거나, 작업이 보관·취소됐거나, 푸시 없이 완료 처리됐으면(`state`가 `completed`이고 작업 행의 `push_state`가 `pushed`가 아님) `None`이고 그 밖에는 값을 돌려준다(완료 처리된 짝은 화면에는 안 보이지만 `dev_tell`로 다시 열면 돌아온다. 푸시로 완료된 짝은 반영 모양으로 계속 보인다). `attention`은 결정 대기 종류(`start`·`question`·`review`·`push`) 또는 `null`이다.

**앱으로 가는 응답**

- 주제 응답(`Topic`이 실리는 모든 응답과 `topic.updated` 이벤트)에 `dev_link`: `{job_id, topic_id, flight, title, lead, attention, stage, status, hold}` 또는 `null`(`hold`는 멈춤 사유 코드 또는 `null`). 키는 항상 있고 짝이 없으면 `null`이다(계약의 기존 관례). 앱은 키가 없거나 객체를 읽지 못해도 `null`로 읽는다. `lead`는 팀장 프로필 이름이다.
- 메시지에는 새 키를 더하지 않는다(답글의 "뒤집어서 개발 화면 보기" 줄은 개발실 창으로 대체돼 없어졌다). 기존 `delegations[]`도 건드리지 않는다: 앱 모델 `DelegationLink`(`HejoCore/Models/Resources.swift`)는 `profile`·`project_id`·`topic_id`·`flight_code`가 필수라서 모양이 다른 항목이 섞이면 예전 앱에서 메시지 읽기가 실패한다. 앱에 가는 새 정보는 주제의 `dev_link` 하나다.
- 개발실 창(앞면): 기존 `BrowserPreviewView`와 같은 상자 문법을 쓴다(너비 최대 408pt, 모서리 10, 헤드 말풍선 배경과 테두리, 위쪽 제목 줄). 제목 줄은 상태 점, "<팀장 이름>의 AI 개발실 · <편명> <제목>", 오른쪽 `⇄ DEV`. 본문은 높이 고정(시안 196pt)이고, 뒷면이 쓰는 것과 같은 기록 행 뷰의 최근 행들을 0.6배로 줄여 아래쪽 맞춤으로 보여 준다(최근 20행까지만 그린다). 결정 대기·멈춤이 있으면 아래에 한 줄 띠("개발 시작 방식 선택이 필요합니다" 등)를 붙인다. 상자 전체가 버튼 하나이고 안쪽은 누르기를 받지 않는다. 위치는 그 주제 대화 목록의 맨 끝 하나이며 닫기·접기 버튼은 없다. `dev_link`가 없으면 그리지 않는다. 작은 브라우저 창과 함께 있을 때는 브라우저 창이 자기 답글 아래, 개발실 창이 목록 맨 끝이다.
- 헤드 주제 하나에 작업이 하나뿐이라 뒷면의 작업은 바뀌지 않는다. 뒷면을 보는 중 `dev_link`가 사라지면(완료 처리·보관·취소) 앞면으로 돌아오고 머리는 기본 모양이 된다.
- 뒤집기 구현 조건: 채팅 입력창(`ComposerTextView`)·끌어 놓기 영역·브라우저 화면은 AppKit 뷰(`NSViewRepresentable`)라서 `rotation3DEffect`로 함께 돌지 않는다. 그래서 도는 것은 카드 겉모양뿐이고, 내용은 도는 동안 숨겼다가 절반 지점에서 바꿔 끼운다. 앞면과 뒷면을 동시에 올려 두지 않는다(입력창이 둘이면 글쇠 입력과 끌어 놓기가 안 보이는 쪽으로 갈 수 있고, 안 보이는 쪽의 주기 갱신이 계속 돈다). 도는 동안에는 입력과 누르기를 받지 않고, 끝나면 보이는 쪽 입력창에 초점을 준다.
- 쓰다 만 글은 면마다 따로 보존된다(앞면은 기존 채팅 초안, 뒷면은 작업 모델의 초안). 입력창 안내 글에 받는 쪽을 적는다(앞면은 헤드, 뒷면은 팀장 이름과 편명 또는 Paseo).
- 뒷면은 `StudioWorkspaceChat`을 '헤드 채팅 안' 표시와 함께 넣는다. 이 표시가 켜지면 숨기는 것: 보관·보관 해제, 개발 담당 바꾸기·팀장 고정, 새 주제 초안의 직원·종류 고르기. 그 밖의 조작은 개발실과 같은 코드가 같은 동작을 한다.
- 채팅 칸은 개발실보다 좁다(기본 448pt쯤). 시작 선택 카드, 탭 줄, 푸시 검토 창이 채팅 칸의 가장 좁은 너비에서 잘리거나 겹치지 않아야 한다. 잘리면 가로로 늘리지 말고 세로로 쌓는다.
- '내 답 필요' 집계: 서버는 `GET /pending`의 `card_topics`에 `dev_link.attention`이 있는 보관되지 않은 헤드 주제를 함께 싣는다(같은 정렬, 주제당 한 번, `kind`를 주면 기존처럼 비움). 앱의 카드 대기 목록 이어 가기 규칙(`PendingBoard.apply`)은 보관되지 않은 주제가 "`HOLDING`이고 `pending_count == 0`" **또는** "`dev_link.attention`이 있음"이면 넣고 그 밖이면(보관된 주제 포함) 뺀다. `card_topics`를 읽는 채팅 명령의 대기 안내(`natural_control.py`의 "대기 카드 주제 N개")도 개발 결정 대기 주제를 함께 세게 되며 문구는 그대로 둔다(결정 카드가 기다리는 주제라는 뜻이 같다). 상단 버튼·펫 배지·이동 순서는 이 목록을 이미 읽으므로 따로 고치지 않는다. 주제 목록의 상태 단어는 앱이 `dev_link.attention`이 있으면 `PAGING`으로 그린다(서버의 `Topic.status` 계산은 바꾸지 않는다). 앱은 선택한 프로젝트의 주제만 들고 있어서 주제 목록만으로는 셀 수 없다(`TerminalModel.topics`).
- `dev_link`의 값은 작업 행만 읽어 만든다(아래 **화면 값**). 주제 목록을 만들 때 Paseo를 부르지 않는다. 짝이 생기거나 풀리거나 이 값이 바뀌면 그 헤드 주제의 `topic.updated`를 낸다: `reason`은 기존 값 `"status"`, `previous_status`는 지금 상태 그대로, `takeoff`는 `false`다. 새 `reason` 값을 만들지 않는다(앱의 `TopicUpdateReason`은 모르는 값에서 이벤트 읽기가 실패한다). 앱은 이 이벤트에 실린 주제로 바꿔 끼우므로 다시 조회하지 않는다. `Announcer`의 기억값(`_snapshot`)은 건드리지 않고 `topic_title.emit_renamed`와 같은 직접 방출을 쓴다. 방출은 이벤트 루프 스레드에서만 한다. 적어 둔 값이 아직 없으면 `stage`는 `intake`, `status`는 `boarding`이다.

**헤드가 상태를 읽는 길**

- 헤드 모델은 `dev_list`로만 개발 상태를 읽는다(짝의 `state`·`attention`·`stage`·`status`·`hold`). 발주가 멈췄으면 `status`가 `delayed`이고 `hold`에 사유 문장이 있다. 개발 쪽 사건이 헤드 턴을 만들지 않으므로 사건 키·중복 방지·보고 턴 처리가 없다. 팀장 대화로 가는 기존 진행 알림은 그대로 둔다.

**화면 값** (서버가 한 곳에서 계산해 `dev_link`에 싣는다. 앱은 글자와 색으로 옮기기만 한다)

- 값의 출처는 둘이다. (가) 주기 감시가 Paseo 흐름을 읽어 작업 행의 `head_view`에 적어 두는 `{attention, stage, failed}`. (나) 작업 행 자체의 `state`·`push_state`·`archived`·`head_hold`. 읽을 때(`head_view`, `head_jobs`) 둘을 합쳐 아래 규칙으로 정한다. 그래서 푸시 성공이나 멈춤은 다음 주기를 기다리지 않고 바로 보인다.
- 반영(`landed`) 판정은 작업 행으로만 한다: `state`가 `completed`이고 작업 행의 `push_state`가 `pushed`일 때다. Paseo 흐름의 `push_state`는 반영 판정에 쓰지 않는다(다시 연 작업은 작업 행의 `push_state`가 비지만 흐름에는 옛 `pushed`가 남는다). 반영이면 `attention`은 `null`이다.
- `status`: `attention`이 있으면 `paging`, 멈춤 사유(`head_hold`)가 있거나 작업 실패(`failed`)면 `delayed`, 반영이면 `departed`, 그 밖에는 `boarding`. 화면의 상태 단어는 이 값의 대문자다.
- `stage`: `intake`(Paseo 세션 없음) → `plan`(시작 선택 전) → `build` → `review`(검토 선택 대기) → `push`(푸시 준비·승인 대기) → `landed`(반영). 주기 감시는 기존 `job.flow`의 `phase`·`progress`와 `attention`에서 `intake`~`push`를 계산해 적고, `landed`는 적지 않는다(흐름이 옛 `pushed`를 가리키면 `build`로 적는다). 읽을 때 반영이면 `landed`로 바꾼다. 적어 둔 값이 없으면 `intake`다. 모르는 값이 오면 앱은 `intake`·`boarding`으로 그린다.
- 멈춤 사유(`hold`): 짝인 작업의 `lead_order`가 아래 사정으로 실패하면 오류를 올리기 전에 작업 행의 `head_hold`에 코드를 적는다(별도의 짧은 트랜잭션, `revision`은 올리지 않는다). 같은 작업의 발주가 성공해 세션이 생기면 비운다. 다시 실패하면 새 코드로 바꾼다. 작업이 취소·보관·삭제되면 짝과 함께 사라진다. 팀장의 인자 오류, 이미 발주한 작업, 고정 대상과 다른 대상 같은 요청 쪽 잘못은 멈춤 사유로 적지 않는다. 주기 감시는 `head_hold`를 건드리지 않는다.

| 코드 | 문장(헤드의 `dev_list`, 팀장의 도구 결과, 개발실 창의 띠가 같은 문장을 쓴다) | 적는 때 |
|---|---|---|
| `base_dirty` | 작업 사본이 원격 main보다 뒤처졌는데 정리되지 않은 변경이 있습니다. | `base_sync` 거절 |
| `base_diverged` | 작업 사본이 원격 main과 갈라졌습니다. | `base_sync` 거절 |
| `base_busy` | 작업 사본이 원격 main보다 뒤처졌는데 다른 개발이 쓰는 중입니다. | `base_sync` 거절 |
| `base_branch` | 작업 사본이 다른 브랜치에 있어 원격 main에 맞출 수 없습니다. | `base_sync` 거절 |
| `base_unreachable` | 원격 main을 읽지 못했습니다. | `base_sync` 거절 |
| `not_ready` | AI 개발실 연결이 준비되지 않았습니다. | 개발 준비 미충족, 대상 사본 없음 |
| `order_failed` | 개발 세션을 열지 못했습니다. | 작업 공간·세션 생성의 확실한 실패 |

- 팀장에게 가는 길: 팀장 도구 `hejo_devroom`은 `ApiError`의 문장과 상세를 버리고 상태별 고정 문구와 `code`만 돌려준다(`studio/devroom/__init__.py`의 `refuse_api`. 문장·상세에 경로가 섞일 수 있어서다). 이 규칙은 유지하고 예외 하나만 둔다: 상세의 `hold`가 `headlink.HOLD_TEXT`에 있는 코드일 때만 `error`를 그 표의 문장으로 바꾸고 `hold`(코드) 키를 더한다(`{ok: false, error: <표의 문장>, code, hold}`). 문장은 오류에서 옮기지 않고 표에서 꺼낸다. `hold`가 없거나 모르는 값이면 지금과 똑같이 `ok`·`error`·`code`만 돌려준다. 그래서 멈춤 사유로 끝나는 `lead_order`의 오류는 일곱 코드 모두 상세에 `{"hold": <코드>}`를 싣는다: `base_sync` 거절(409), `not_ready`(503, 기존 `studio_unavailable`의 상세에 더함), `order_failed`. 이 문장은 짝인 작업이 아니어도 돌려준다(대상 `public` 발주의 확인은 모든 작업에 적용된다). 작업 행에 `head_hold`를 적는 것만 짝인 작업에 한한다. 팀장의 `status`(`lead_status`) 결과에도 `hold`(문장 또는 `null`)를 싣는다.
- `base_sync`는 거절을 `ApiError(409, "conflict", <문장>, {"hold": <코드>})`로 올린다. 문장 표의 원본은 `basesync.REASONS`(base_* 다섯)와 그것을 품은 `headlink.HOLD_TEXT`(일곱)이고, 앱은 같은 문장을 코드별로 갖고 모르는 코드는 "개발이 멈췄습니다. 개발 화면에서 확인하세요."로 그린다. 문장에 경로·저장소 주소를 넣지 않는다.
- 발주 전 확인의 순서(`lead_order`, 대상 `public`): 작업 잠금 안에서 대상 사본 잠금(`_lock("checkout", server_id, checkout)`)을 잡고, 그 안에서 `busy` 계산 → `base_sync` → 작업 공간·세션 열기까지 한다. 잠금 순서는 항상 작업 → 대상 사본이고 대상 사본 잠금을 잡는 곳은 여기뿐이다. 원격 읽기(`fetch`)의 시간 한도는 20초이고 그 밖의 `git` 명령은 기존 읽기와 같은 15초다(푸시의 120초를 쓰지 않는다). 넘으면 `base_unreachable`로 거절한다: 이 확인은 작업 잠금 안에서 돌아 그동안 같은 작업의 상태 조회(개발실과 뒷면의 기록 갱신)가 기다리기 때문이다. `base_sync`는 작업 사본의 현재 브랜치가 대상 브랜치가 아니면 사본을 건드리지 않는다: 대상 브랜치가 원격과 같거나 앞서면 통과, 뒤처졌으면 `base_branch`로 거절한다.

### 4.2 병렬 갈래 사이에 고정하는 이름

갈래는 서로의 결과물을 이 이름으로만 쓴다. 바꿔야 하면 하위 에이전트는 고치지 말고 보고한다.

**서버 (Python)**

```text
# S 갈래 JOBS (studio/development/jobs.py, lead.py, headlink.py)
studio_jobs 새 칸: head_topic_id TEXT NULL, head_origin TEXT NULL, head_view TEXT NULL(JSON {attention, stage, failed}), head_hold TEXT NULL(멈춤 사유 코드)
살아 있는 작업(보관·취소 아님) 사이에서 (server_id, head_topic_id) 유일 색인
headlink.view(row) -> dict | None            # 작업 행 하나에서 {attention, stage, status, hold}. 4.1절 화면 값 규칙의 유일한 구현(head_view·head_jobs가 함께 쓴다)
headlink.HOLD_TEXT: dict[str, str]           # 멈춤 사유 문장 일곱(basesync.REASONS를 품는다)

# S 갈래 BASE (studio/development/basesync.py)
basesync.sync(target, busy: bool) -> str      # "current" | "forwarded". 거절은 ApiError(409, "conflict", 문장, {"hold": 코드})
basesync.REASONS: dict[str, str]              # base_dirty, base_diverged, base_busy, base_branch, base_unreachable의 문장
basesync.FETCH_TIMEOUT = 20.0                 # 원격 읽기 시간 한도(초). 넘으면 base_unreachable
  target: evidence.Target(key, repository, visibility, branch, paths, checkout)
  busy: 같은 대상에 세션이 살아 있는 다른 작업이 있는가(JOBS가 계산해 넘긴다)

# H 갈래 HEAD (head/)
Head.__init__(..., dev=None) ; HeadOps.__init__(..., dev=None)   # dev: () -> 어댑터 | None (늦은 조회. Head가 개발 작업 서비스보다 먼저 만들어진다)
어댑터(계획 대화가 head_dev.py에 만든다. 서버 id를 묶고 flight를 붙인다):
  jobs(head_topic_id) -> list[dict]            # JobService.head_jobs의 행 + flight
  start(*, head_profile, head_topic_id, origin_key, title, instruction) -> dict   # + flight
  tell(*, head_profile, head_topic_id, origin_key, instruction, topic_id=None) -> dict   # + flight
  거절은 errors.ApiError. dev가 없거나 None을 돌려주면 "AI 개발실이 준비되지 않았습니다" 한 줄로 거절한다

# V 갈래 VIEW (views.py, service.py, dev_announce.py)
service.delete_project: 프로젝트를 지우는 트랜잭션 안에서 지우기 전에 JobService.unlink_head_project(store.conn, project_id)
Views.dev_links: ((head_topic_id: str) -> dict | None) | None = None    # JobService.head_view의 결과(계획 대화가 조립에서 건다)
Views.dev_waits: (() -> list[str]) | None = None                        # JobService.head_waits의 결과
Views.topic(...)["dev_link"]                                             # dev_links가 없거나 None이거나 팀장 대화 주제 행이 없으면 None
dev_announce.emit_dev(bus, views, topic_id) -> dict | None              # 루프 스레드. 주제가 없으면 None, 예외 없음
dev_announce.DevNotifier(bus, views, loop_of)                           # __call__(head_topic_id): 어느 스레드에서나. loop_of()가 None이면 버린다
```

팀장 도구(JOBS 갈래): `studio/devroom/__init__.py`의 `refuse_api`가 상세의 `hold`가 `HOLD_TEXT`에 있을 때만 표의 문장과 `hold` 키를 돌려준다. `lead_status` 결과에 `hold`. `devroom`이 `headlink`를 가져오면 `development/__init__.py`를 거쳐 `jobs.py`까지 불러오므로, 순환 참조나 도구 등록 문제가 없는지 기존 등록 시험으로 확인하고 문제가 있으면 함수 안에서 가져온다.

조립(계획 대화가 직접, `sharedFiles`): `studio/service.py`의 `ServiceChat.delivered(topic_id, client_message_id) -> bool`, `runtime.py`(`_build_head`의 `dev=`, `_attach_local_studio`의 `views.dev_links`·`views.dev_waits`·`head_dev`), `studio/service.py`(`build_jobs`가 `base_sync`·`notify`를 넘김), `topic_delete.py`(`commit_delete`의 트랜잭션 안에서 `JobService.unlink_head`, 작업을 지운 경우 커밋 뒤 `job_guard`의 `head_topic_id`로 `emit_dev`), 새 `head_dev.py`, 통합 시험 `plugin/tests/test_head_dev_integration.py`. 서버 id는 기존 로컬 값 `"local"`이다(`api.py`의 `Caller(server_id="local")`).

**앱 (Swift)**

```swift
// CORE (HejoCore)
public struct DevLink: Sendable, Equatable, Codable {       // Models/DevLink.swift
    public let jobID: String, topicID: String, flight: String, title: String, lead: String
    public let attention: DevAttention?                      // 없음·null은 nil
    public let hold: String?                                 // 멈춤 사유 코드. 없음·null은 nil
    public let stage: DevStage, status: DevStatus
}
public enum DevAttention: Sendable, Equatable { case start, question, review, push, other }   // 모르는 문자열은 other(결정 대기로 센다)
public enum DevStage: String, Sendable, CaseIterable { case intake, plan, build, review, push, landed }   // 모르는 값은 intake
public enum DevStatus: String, Sendable { case boarding, paging, departed, delayed }                         // 모르는 값은 boarding
extension Topic { public var devLink: DevLink? ; public var boardStatus: TopicStatus }   // boardStatus: 보관 아니고 devLink?.attention != nil이면 .paging, 아니면 status
// Topic의 멤버 init은 끝에 `devLink: DevLink? = nil`을 더한다(기존 호출부는 그대로 컴파일된다)

// FLIP (Terminal/Logic/DevFlipState.swift)
enum DevSide { case tower, dev }

// HEADER (Terminal/Header/DevPassHeader.swift)
struct DevPassHeader: View { init(link: DevLink, side: DevSide, onFlip: @escaping () -> Void) }

// WINDOW (Terminal/Views/DevRoomWindowView.swift)
struct DevRoomWindowView: View { init(link: DevLink, leadName: String, workspace: StudioWorkspaceModel, onOpen: @escaping () -> Void) }
enum DevRoomWindow { static let bodyHeight: CGFloat = 196; static let maxWidth: CGFloat = 408; static let scale: CGFloat = 0.6; static let rowLimit = 20
                     static func notice(for link: DevLink) -> String? }   // 결정 대기 문구는 시안, 멈춤 문구는 4.1절 표. 둘 다 없으면 nil

// BACK (Terminal/Model/HeadDevSession.swift, Terminal/Views/DevRoomBackView.swift, Studio/Workspace/StudioWorkspace.swift)
@MainActor @Observable final class HeadDevSession {
    let workspace: StudioWorkspaceModel                       // 전용 인스턴스: runner nil, StudioSilentAttentionNotifier
    static func make(for model: TerminalModel) -> HeadDevSession?   // 설정 문맥이 없으면 nil
    func attach(_ link: DevLink) async                        // configure(팀장, 서버) 뒤 link.jobID 선택. 같은 link면 다시 하지 않는다
    func run() async                                          // 3초마다 tick. 부른 쪽의 .task가 취소되면 끝난다
    func detach()                                             // visible = false
    var leadName: String { get }                              // 팀장 표시 이름(없으면 프로필)
}
struct DevRoomBackView: View { init(session: HeadDevSession, link: DevLink, model: TerminalModel) }
StudioWorkspaceChat에 `var hosted: Bool = false`             // 켜지면 보관·보관 해제, 담당 바꾸기·팀장 고정, 새 주제 초안 조작, 자체 카드 배경·바깥 여백을 그리지 않는다
// hosted에서는 개발 담당의 이름·아바타·고정 표시를 기존 인자 `leadProfile`(= link.lead)에서 읽고, AI 개발실이 함께 쓰는 `model.studioAssignment`를 읽지도 쓰지도 않는다.
// 그 값에 쓰는 경로(담당 고르기 chooseDeveloper, 팀장 고정, 고용, 팀장 없음 안내 StudioLeadSetupNotice의 버튼, talk(to:))는 hosted에서 그리지 않거나 동작하지 않는다.
```

- `StudioWorkspace.swift`에는 `rotation3DEffect`와 `flip`이라는 글자를 넣지 않는다(`StudioWorkspaceViewTests`가 막는다). 뒤집기 코드는 `Terminal/Views/DevFlipCard.swift`에 둔다.
- 개발실 창이 대화 목록 끝에 생기거나 사라지는 시점은 목록의 따라가기 신호(`growth`)에 넣고, 읽던 위치 후보(`measure(id:)`)에는 넣지 않는다. 창 본문 높이는 고정이다.
- 라이트 화면(`isLightTerminal`)과 금융 작업 공간의 `ChatView`는 지금과 같다. `dev_link`는 헤드 주제에만 생긴다.
- 주제 목록의 상태 단어는 `CenterView.swift`의 `BoardPresentation(status: topic.boardStatus, …)` 한 줄로 바꾼다(HEADER 갈래).

## 5. 기존 경로 판정

| 경로 | 판정 | 비고 |
|---|---|---|
| 헤드 `connect`(직원 위임) | 유지 | 개발팀장에게 일반 주제로 넘기는 용도로는 쓰지 않도록 도구 설명에 `dev_*`를 안내한다 |
| `_create_lead`, `message`, `reopen`, `lead_order` | 유지(재사용) | 헤드용 메서드는 이들을 부르는 얇은 진입점이다. 같은 일을 하는 두 번째 생성 경로를 만들지 않는다 |
| 개발실 채팅 뷰 | 유지(재사용) | 뒷면은 같은 뷰 코드를 쓰고 모델은 헤드 채팅 전용 인스턴스를 쓴다. 헤드 채팅용으로 다시 그린 사본을 만들지 않는다. `StudioWorkspaceModel`을 쪼개거나 고쳐 짜지 않는다 |
| 채팅 머리 `BoardingPassHeader` | 통합 | 개발 중 모양을 같은 부품의 변형으로 넣는다. 개발 중 모양도 지금 높이 한도(76pt 고정, 한도 80) 안에 넣는다. 한도와 그 시험은 고치지 않는다 |
| 팀장 안내문(`lead.py`) | 유지 + 한 줄 추가 | HEJO 자체 변경은 대상 `public`으로 발주한다는 안내 |

## 6. 위험도와 증거

- 위험도: **고위험**. 헤드에게 개발 작업을 만들고 지시하는 권한을 새로 열고(권한 경계), `studio_jobs`에 칸을 더한다(저장 구조). 대상 사본을 fast-forward하는 쓰기도 있다.
- 필요한 증거 수준: 자동 시험은 2(대역 통합: 임시 `HERMES_HOME`, 가짜 Hermes·게이트웨이·Paseo 연결부). 완료 판정에는 4(실제 앱에서 새 주제·기존 주제 각 1회를 헤드 채팅만으로 `main` 반영까지)가 필요하다. 4는 운영 설치 뒤 사용자가 확인하며 구현 범위 밖이다.
- 최종 독립 검증: 병렬개발의 통합 점검은 계획 대화의 자체 점검이다(하위 에이전트 사용은 교차 검증으로 세지 않는다). 고위험이므로 구현에 참여하지 않은 다른 모델의 최종 검증 증거가 연결되기 전까지 이 작업의 판정은 최대 **부분 완료**다. 계획 대화는 푸시 승인을 요청할 때 "자체 점검 · 독립 검증 없음 · 부분 완료"라고 적고, 검증할 커밋 범위와 `impl-report.md`를 함께 알린다. 독립 검증은 사용자가 푸시 승인 화면에서 맡기는 별도 검증 대화가 그 커밋 범위에 대해 하며, 그 결과가 오면 `verdict.md`에 연결한다. 구현 전 계획 검증은 이 요건을 채우지 않는다.
- 롤백: 새 칸은 NULL 허용으로 더하고 기존 행을 바꾸지 않는다. 새 action은 도구 스키마에서 빼면 닫힌다. 앱은 `dev_link`가 없으면 기본 모드다. 대상 사본 fast-forward는 되돌릴 필요가 없는 경우에만 한다(깨끗하고 뒤처진 경우).

## 7. 변경 성격

의미 변경이다(새 기능). 기존 동작과의 비교는 기존 시험 전체 통과와, `dev_link`가 없을 때의 응답·화면이 지금과 같음을 보이는 시험으로 한다.

## 8. 수락 시험

모두 새로 쓴다(명세만 있음, 작성·실행 전). 기대값의 출처는 2절·4.1절과 `ui-approved.html`이다.

| AC | 내용 | 시험 위치 |
|---|---|---|
| AC-01 | 짝이 없는 헤드 주제에서 `dev_start`가 팀장 작업 하나와 팀장 전달 하나를 만들고 짝을 적는다. 같은 `origin_key` 재시도는 같은 작업을 돌려준다. 이미 짝이 있는 헤드 주제에서는 거절하고 작업이 늘지 않는다. 첫 전달이 확실히 실패하면(주제를 못 열었거나 전달 확인에서 글이 없음) 짝이 풀리고 그 행은 `dev_list` 후보와 `dev_tell` 대상에서 빠진다: 같은 요청의 재시도는 그 행을 다시 짝으로 삼아 이어 가고, 내용이 다른 재시도는 409, 새 사용자 글의 `dev_start`는 새 작업을 만든다. 예외가 났어도 전달 확인에서 글이 있으면 성공이다(작업이 둘이 되지 않는다). 시간 초과 직후에 글이 없다고 나와도 짝을 풀지 않는다: 그 뒤에 글이 뒤늦게 저장되면 다음 요청이 같은 작업을 이어 가고, 새 사용자 글의 `dev_start`는 짝이 있어 거절되므로 두 번째 작업이 생기지 않는다. 전달 확인을 못 해도 짝이 남는다. 남은 짝은 다음 `dev_tell`·`dev_list`가 확인해 이어 가고, 120초가 지나도록 글이 없을 때만 푼다 | `plugin/tests/studio/`, `plugin/tests/head/` |
| AC-02 | `dev_tell`이 짝인 작업의 팀장 대화로 한 번만 전달되고, 완료 작업은 다시 열린다. 짝이 없는 주제에서는 짝 없는 `public` 작업을 짝으로 삼고 보낸다. 다른 헤드 주제의 짝, 짝이 있는 주제에서 다른 작업, `public`이 아닌 대상, 취소·보관·없는 작업은 거절 | 같음 |
| AC-03 | 헤드가 아닌 프로필, 헤드의 HEJO 주제가 아닌 세션, 깨우기 턴, 개인 대화 참고 턴, 직원 보고에 답하는 턴, 사용자 원문 없는 턴에서 `dev_start`·`dev_tell` 거절. 거절 사유에 경로·내부 id 없음 | `plugin/tests/head/` |
| AC-04 | 팀장 미지정, 개발 준비 미충족에서 작업을 만들지 않고 사유를 돌려준다 | `plugin/tests/studio/` |
| AC-05 | 짝이 1:1로 유지된다: 한 헤드 주제에 작업 둘, 한 작업에 헤드 주제 둘이 되는 요청은 동시에 들어와도 하나만 성공한다. `head_view`는 짝이 푸시 없이 완료 처리됐거나 보관·취소면 `None`, 완료된 짝을 `dev_tell`로 다시 열면 돌아온다. 보관(명령, Paseo에서 직접 보관해 반영된 경우 모두)·취소·작업 삭제·헤드 주제 삭제·헤드 주제가 든 프로젝트 삭제로 짝이 풀리면 그 헤드 주제에서 새로 시작할 수 있고, 프로젝트 삭제로 풀린 작업은 다시 후보에 나와 `dev_tell`로 다른 헤드 주제의 짝이 될 수 있다. 짝이 풀리는 경로마다(지워진 주제는 제외) 그 헤드 주제의 갱신 이벤트가 한 번 나가 `dev_link`가 `null`이 된다. 개발실에서 직접 만든 작업은 스스로 짝이 되지 않는다 | `plugin/tests/studio/` |
| AC-06 | 주제 응답의 `dev_link`가 계약 예시와 일치하고, 짝이 없으면 `dev_link`가 `null`이며 그 밖의 키와 값은 지금 응답과 같다. 메시지 응답은 지금과 같고 `delegations[]` 항목의 모양도 그대로다 | `plugin/tests/`, `python3 -I scripts/check-examples.py` |
| AC-07 | 개발 쪽 사건이 헤드 턴·헤드 주제의 글·전달을 만들지 않는다. 주기 감시가 짝인 작업의 `attention`·`stage`·`status`를 적고, 값이 바뀔 때만 그 헤드 주제의 갱신 이벤트가 한 번 나간다. 헤드는 `dev_list`로 그 값을 읽는다. 사용자 글 하나에서 내용이 다른 두 번째 개발 쓰기는 거절된다 | `plugin/tests/head/`, `plugin/tests/studio/` |
| AC-08 | 새 action과 팀장 도구로 시작 선택·질문 답·검토·푸시를 할 수 없다(스키마와 서비스 양쪽) | `plugin/tests/` |
| AC-09 | 대상 `public` 발주 전 확인: 같거나 앞서 있으면 통과, 깨끗하게 뒤처지면 fast-forward 뒤 통과, 뒤처진 채 미정리 변경이 있거나 갈라졌거나 같은 대상에 세션이 살아 있는 다른 작업이 있으면 사본을 건드리지 않고 거절하며 사유 전달. 뒤처지지 않은 미정리 변경은 통과. 작업 사본이 다른 브랜치에 있으면 건드리지 않는다(대상 브랜치가 뒤처지지 않았으면 통과, 뒤처졌으면 거절). 원격을 읽지 못하거나 원격 읽기가 시간 한도(20초)를 넘으면 사본을 건드리지 않고 거절. 서로 다른 작업의 발주가 같은 대상에 동시에 들어와도 확인부터 작업 공간 열기까지가 겹쳐 돌지 않는다 | `plugin/tests/studio/`(임시 Git 저장소) |
| AC-10 | 서버의 `stage`·`status` 계산이 4.1절과 일치하고, 주제 목록을 만들 때 Paseo 연결부를 부르지 않는다. 앱은 모르는 값을 `intake`·`boarding`으로 그린다 | `plugin/tests/studio/`, HejoApp 시험 |
| AC-11 | `dev_link`가 있으면 머리 카드가 개발 모양(앞뒤 동일), 없으면 기본 모양. 개발 모양의 높이는 기본 탑승권의 한도(80pt)를 넘지 않고, 가장 좁은 채팅 칸에서도 세 줄을 유지하며 제목만 말줄임된다. 뒤집기와 개발실 창은 짝이 있을 때만 있다. 오른쪽 칸은 지금 면을 큰 글자로, 반대쪽을 작은 `⇄` 글자로 보여 주고 칸을 누르면 뒤집힌다. 진행 선의 지금 칸은 `boarding`·`paging`에서만 깜빡이고 `departed`·`delayed`와 '동작 줄이기'에서는 깜빡이지 않는다. 머리 카드에는 Push가 없고, 푸시 준비 상태는 상태 단어·단계 이름·개발실 창의 띠로 보인다. 라이트 화면에는 없다 | HejoApp 시험 |
| AC-12 | 뒷면은 기존 개발실 채팅 뷰와 같은 코드이고 모델은 헤드 채팅 전용 인스턴스다: 뒷면에서 뒤집어도 AI 개발실 화면의 선택·초안이 바뀌지 않고, 한쪽에서 보낸 글·누른 카드가 다른 쪽의 다음 갱신에 보인다. 뒷면에는 보관, 담당 바꾸기·고정이 없고 탭 줄의 Push는 개발실과 같은 동작(기존 푸시 검토 창)을 하며 시스템 알림이 두 번 뜨지 않는다. 그 헤드 주제를 떠나면 주기 갱신이 멈춘다. AI 개발실의 개발 담당이 다른 직원으로 정해져 있어도 뒷면의 이름·아바타는 짝의 팀장이고, 뒷면에서 무엇을 해도 AI 개발실의 담당 설정이 바뀌지 않는다 | HejoApp 시험(가짜 통신) |
| AC-13 | 앞면을 보는 중 `attention`이 생기면 머리 카드 오른쪽 칸의 `⇄ DEV` 옆에 점이 뜬다. 뒤집는 동안 입력과 누르기를 받지 않고, 끝나면 보이는 쪽 입력창에 초점이 간다. 뒤집어도 양쪽의 쓰다 만 글이 남는다. 한 번에 한 면만 올라가 있다. '동작 줄이기'에서는 움직임이 없다 | HejoApp 시험 |
| AC-14 | 회귀 없음 | 플러그인 전체 pytest, `swift test`(HejoCore), `bash scripts/test-app.sh`, `bash scripts/check-private.sh`, `python3 -I scripts/check-examples.py` |
| AC-15 | 실제 앱에서 새 주제·기존 주제 각 1회를 헤드 채팅만으로 `main` 반영까지(증거 수준 4) | 운영 설치 뒤 사용자 확인. 구현 범위 밖 |
| AC-16 | 헤드와 짝인 작업의 저장소는 airport-HEJO로 고정된다: `dev_start`로 만든 작업의 대상은 `public`이고, 짝인 작업에 다른 대상의 `lead_order`는 거절되며 `public`은 통과한다. `public`이 대상 정책에 없으면 `dev_start`에서 거절. 짝이 아닌 개발실 작업은 지금처럼 팀장이 대상을 정한다 | `plugin/tests/studio/`, `plugin/tests/head/` |
| AC-17 | 예전 앱 호환: `aa6b9d9`의 `Message`·주제 모델로 새 응답 예시(`dev_link` 포함)를 읽어도 실패하지 않는다 | HejoCore 시험(base_commit 모델과 같은 필드만 가진 디코드 시험), `python3 -I scripts/check-examples.py` |
| AC-18 | 연결된 작업의 결정 대기가 그 헤드 주제를 `PAGING`으로 만들고 '내 답 필요 N'에 한 번 세어진다. 같은 주제의 다른 대기와 겹쳐도 한 번, 결정이 끝나면 빠진다 | HejoApp 시험 |
| AC-19 | 뒷면을 보는 중 `dev_link`가 사라지면 앞면·기본 모양으로 돌아온다. 헤드 주제를 지우거나, 그 주제가 든 프로젝트를 지우거나, 개발 작업을 지우면 짝이 풀리고 그 뒤의 주기 감시가 오류를 내지 않는다 | HejoApp 시험, `plugin/tests/studio/` |
| AC-20 | 공유 게이트웨이에서 팀장 프로필의 `hejo_devroom` 호출이 프로필 대조에서 거절되지 않는다. 헤드의 `dev_start`·`dev_tell`은 개발실에서 팀장에게 글을 보낼 때와 같은 경로(`chat.send`)로 팀장 턴을 시작한다(AC-01·02의 시험이 확인) | `scripts/hermes/check-compat.sh`에 독립 단계 `--devroom-profile` 추가(임시 `HERMES_HOME`, 공식 복제본). 통합 뒤 계획 대화가 한 번 실행한다. 거절되면 멈추고 보고 |
| AC-21 | 채팅 칸의 가장 좁은 너비에서 뒷면의 시작 선택 카드·탭 줄·입력창과 머리 카드가 잘리거나 겹치지 않는다 | HejoApp 시험(화면 찍기 비교 또는 배치 검사) |
| AC-22 | 개발실 창: 짝이 있는 헤드 주제의 앞면 대화 끝에 하나만 보이고, 개발실 쪽 새 기록이 다음 갱신에 창 안에 나타난다. 창을 누르면 뒤집히고, 창 안의 시작·푸시 카드 위치를 눌러도 그 동작은 일어나지 않는다. 결정 대기일 때 띠가 보인다. 주제를 떠나면 갱신이 멈춘다. 짝이 없거나 라이트 화면이면 없다 | HejoApp 시험(가짜 통신) |
| AC-23 | 푸시 완료가 화면까지 간다: 짝인 작업의 푸시가 성공하면(앱의 푸시, 바깥 푸시 반영, 결과 불명 뒤 확인의 세 경로) `head_view`가 `status` `departed`·`stage` `landed`·`attention` `null`로 남고, 그 헤드 주제의 갱신 이벤트와 주제 응답의 `dev_link`에 같은 값이 실린다. 푸시 없이 완료 처리하면 `dev_link`는 `null`이다. 반영된 짝을 `dev_tell`로 다시 열면 흐름에 옛 `pushed`가 남아 있어도 `status`는 `departed`가 아니고 `stage`는 `landed`가 아니다. 앱은 `departed`에서 DEV PASS·뒤집기·개발실 창을 유지한다 | `plugin/tests/studio/test_head_link.py`, `plugin/tests/test_head_dev_integration.py`, HejoApp 시험 |
| AC-24 | 발주 멈춤이 남는다: 짝인 작업의 발주가 `base_sync` 거절·개발 준비 미충족·세션 생성 실패로 끝나면 `head_hold`에 코드가 남고, 주기 감시가 여러 번 돈 뒤에도 `status`가 `delayed`이며 `dev_link.hold`와 `dev_list`의 `status`·`hold`(문장)에 보인다. 같은 작업의 발주가 성공하면 풀린다. 팀장의 인자 오류·고정 대상과 다른 대상·이미 발주한 작업의 거절은 멈춤 사유를 만들지 않는다. 짝이 아닌 작업은 `head_hold`를 적지 않는다. 개발실 창의 띠는 코드별 문장을, 모르는 코드는 기본 문장을 보인다. 팀장 도구 결과는 일곱 코드마다 표의 문장과 `hold` 코드를 돌려주고, 그 오류의 문장·상세에 경로나 작업 id를 넣어도 결과에 나오지 않으며, `hold`가 없거나 모르는 값이면 기존처럼 `ok`·`error`·`code`만 돌려준다. 팀장의 `status` 결과에도 `hold`가 있다 | `plugin/tests/studio/test_head_link.py`, `plugin/tests/studio/test_devroom.py`, `plugin/tests/head/`, HejoCore·HejoApp 시험 |

고위험이라 수락 시험의 사전 검토가 필요하다. 시작 화면에서 계획 검증을 켜면 그 검토로 갈음한다.

## 9. 범위, 금지, 갈래

- 금지: `~/.hermes` 접근과 호스트 `hermes` 명령, Hermes 본체 수정, `design-drafts/hejo-mockup-v23.html` 수정, 운영 설치·재시작, 릴리스·배포, `git push`. 다른 대화가 쓰는 `~/project hejo` 작업 폴더의 파일 수정.
- 제외: 아이폰 웹앱, 라이트 화면의 뒤집기, 개발실에서 직접 시작한 작업이 스스로 헤드 주제와 짝이 되는 것, 한 헤드 주제에서 개발 여럿, airport-HEJO가 아닌 저장소의 개발을 헤드로 맡기기, 헤드가 새 헤드 주제를 스스로 만드는 것.
- 계약 변경은 저장소 `AGENTS.md`의 절차대로 `contract:` 커밋(계약·예시·검사기만)을 먼저 낸다. 이 문서의 4.1·4.2절이 사용자 승인 범위다.

### 9.1 진행 방식(병렬개발)

1. 계획 대화가 `0cf482e`에서 브랜치 `hejo/head-devroom`과 worktree `~/hejo-worktrees/head-devroom`을 만든다.
2. 아래 11갈래의 하위 에이전트를 **한꺼번에** 시작한다. 모두 같은 worktree에서 자기 담당 파일만 고친다. 갈래 사이의 선행은 없다: 서로 쓰는 것은 4.1·4.2절에 고정한 이름뿐이다.
3. 하위 에이전트 공통 지시:
   - 담당 파일은 Write/Edit로만 수정한다. 셸로 파일을 고치지 않는다.
   - 담당 파일 밖은 읽기만 한다. 고쳐야 할 것이 있으면 고치지 말고 보고한다. 수락 기준(이 문서)도 고치지 않는다.
   - 커밋·푸시·브랜치 조작·`git stash`·`git checkout`을 하지 않는다. 별도 폴더나 worktree를 만들지 않는다.
   - `~/.hermes`를 읽지 않고 호스트 `hermes` 명령을 쓰지 않는다. 시험은 임시 `HOME`·`HERMES_HOME`만 쓴다.
   - Python 갈래는 자기 시험 파일만 돌린다(`uv run --directory plugin --with pytest python -m pytest -q tests/<파일>`). 다른 갈래가 고치는 중인 파일 때문에 나는 실패는 고치지 말고 보고한다. 전체 pytest는 돌리지 않는다.
   - Swift 앱 갈래(HEADER·WINDOW·BACK·FLIP)는 `swift build`·`swift test`·`scripts/test-app.sh`를 돌리지 않는다(같은 꾸러미를 여럿이 동시에 고치는 중이라 결과를 믿을 수 없고 빌드 폴더를 서로 잠근다). 기존 API는 읽어서 확인하고 4.2절의 이름에 맞춰 쓴다. CORE 갈래만 `swift test --package-path apps/macos/HejoCore`를 돌릴 수 있다.
   - 끝나면 고친 파일, 채운 AC, 돌린 명령과 결과, 못 한 것·가정·다른 갈래에 바라는 것을 보고한다.
4. 계획 대화가 조립 파일(`sharedFiles`)을 쓰고, 전체 diff를 읽고, 앱을 빌드해 컴파일 오류를 담당 갈래에 돌려 고치게 한 뒤(빌드는 계획 대화가 한 번에 하나씩), AC-14의 전체 검사와 AC-20 단계를 실행한다.
5. 커밋은 계획 대화가 한다: `contract:`(C 갈래의 계약·예시·검사기) → 서버 → 앱 → 문서 순서. 그 뒤 푸시 승인을 요청한다.
6. 푸시 승인 요청에는 "자체 점검 · 독립 검증 없음 · 부분 완료"와 검증할 커밋 범위를 적는다(6절). 다른 모델의 최종 검증 증거가 연결되면 그때 완료로 판정한다.

### 9.2 갈래

동시에 시작하는 묶음: 11갈래 전부. 가장 긴 선행 사슬: 0(선행 없음).

| 갈래 | 내용 | 담당 파일 | 채우는 AC | 난이도 |
|---|---|---|---|---|
| C | 계약·예시·검사기·구조 문서. `hejo_head`의 `dev_*`(행의 `status`·`hold` 포함), `Topic.dev_link`(항상 있음, 없으면 `null`, `hold` 포함), 화면 값 규칙과 멈춤 사유 표, `card_topics`·카드 대기 목록 규칙, `topic.updated` 방출 규칙, 짝 규칙(풀리는 경로 전부)·대상 고정·발주 전 확인. `Topic`이 든 기존 예시 14개에 `"dev_link": null`, 짝이 있는 새 예시(주제 단건, 이벤트)와 `events.sse` | `docs/api-contract.md`, `docs/api-examples`, `scripts/check-examples.py`, `docs/ARCHITECTURE.md` | AC-06, AC-17(예시) | 중 |
| JOBS | 개발 작업 서비스: 새 칸과 유일 색인, `head_jobs`·`head_start`·`head_tell`, 정적 `head_view`·`head_waits`·`unlink_head`, 짝 규칙(1:1), 요청 키와 재시도, 짝인 작업의 `lead_order` 대상 고정과 `base_sync` 호출, 정적 `unlink_head_project`, 주기 감시가 표시 값을 적기, 커밋 뒤 `notify`를 한 곳에 모으기, 보관(Paseo 직접 보관 포함)·취소·삭제 때 짝 풀기, 첫 전달 실패 때 짝 풀기와 재시도, 멈춤 사유 적기·풀기, 대상 사본 잠금, 화면 값 계산(`headlink.py`), 팀장 안내 한 줄, 팀장 도구 결과에 멈춤 문장 싣기(`refuse_api`, `lead_status`) | `plugin/hejo_app/studio/development/jobs.py`, `plugin/hejo_app/studio/development/lead.py`, `plugin/hejo_app/studio/development/headlink.py`, `plugin/hejo_app/studio/devroom`, `plugin/tests/studio/test_head_link.py`, `plugin/tests/studio/test_development_lead.py`, `plugin/tests/studio/test_studio_ticks.py`, `plugin/tests/studio/test_devroom.py` | AC-01·02·04·05·07·08·10·16·19·23·24(서버) | 상 |
| BASE | 발주 전 대상 사본 확인: 원격 `main` 읽기, 비교, 깨끗하게 뒤처졌을 때만 fast-forward, 그 밖의 거절. 기존 푸시 경로(`studio/service.py`의 `git_push`)와 같은 방식으로 `git`을 실행하고(`GIT_*` 환경 제거, 프롬프트 끔, 시간 한도) 원격 이름도 푸시 경로와 같게 정한다. 현재 브랜치 확인, 원격 읽기 시간 한도 20초, 거절 코드와 문장(`REASONS`) | `plugin/hejo_app/studio/development/basesync.py`, `plugin/tests/studio/test_basesync.py` | AC-09 | 중 |
| HEAD | 헤드 도구의 `dev_list`·`dev_start`·`dev_tell`: 스키마·설명·`_FIELDS`, 턴 조건(사용자 글에 답하는 턴만), `origin_key`, 거절 사유 문장(짝의 편명·제목), `Head`·`HeadOps`의 `dev=` 주입, 헤드 안내문과 `HEAD_GUIDE_GEN` | `plugin/hejo_app/head`, `plugin/tests/head`, `plugin/hejo_app/constants.py` | AC-01·02·03·07·08·16·24(헤드) | 상 |
| VIEW | 주제 응답의 `dev_link`(`hold` 포함), `GET /pending`의 `card_topics`에 개발 결정 대기 주제 합치기, 프로젝트 삭제 때 짝 풀기(`delete_project`), `emit_dev`·`DevNotifier`, 계약 예시 모양 시험 | `plugin/hejo_app/views.py`, `plugin/hejo_app/service.py`, `plugin/hejo_app/dev_announce.py`, `plugin/tests/test_dev_link_views.py`, `plugin/tests/test_contract_examples.py`, `plugin/tests/harness.py` | AC-05·06·07·10·18·19(서버) | 중 |
| COMPAT | 호환 검사의 독립 단계 `--devroom-profile`: 공유 게이트웨이의 팀장 프로필에서 `hejo_devroom` 호출이 프로필 대조로 거절되지 않는지 관측(`--bridge-events`를 본보기로). 스크립트 시험과 README. 작성만 하고 실행은 계획 대화가 통합 뒤 한 번 | `scripts/hermes` | AC-20 | 중 |
| CORE | HejoCore: `DevLink`와 값 타입, `Topic.devLink`·`boardStatus`, `PendingBoard.apply` 규칙, 계약 예시 읽기 시험, `aa6b9d9` 모양 모델로 새 예시 읽기 시험 | `apps/macos/HejoCore` | AC-10·17·18·24 | 중 |
| HEADER | DEV PASS 머리 카드(시안 A: 세 줄, 오른쪽 칸 뒤집기, 진행 선 깜빡임, 한도 80pt), 주제 목록의 상태 단어 한 줄 | `apps/macos/HejoApp/Sources/HejoApp/Terminal/Header`, `apps/macos/HejoApp/Tests/HejoAppTests/Header`, `apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/CenterView.swift` | AC-11·18 | 중 |
| WINDOW | 앞면의 개발실 창: 상자, 제목 줄, 0.6배 기록(최근 20행), 결정 대기·멈춤 띠, 전체가 버튼이고 안쪽은 눌리지 않음, 멈춤 사유 문구 | `apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/DevRoomWindowView.swift`, `apps/macos/HejoApp/Tests/HejoAppTests/Terminal/DevRoomWindowTests.swift` | AC-22·23·24 | 중 |
| BACK | 뒷면: 전용 모델(`HeadDevSession`), `DevRoomBackView`, `StudioWorkspaceChat`의 `hosted` 표시(숨길 것 셋과 자체 카드 배경, 담당 설정을 읽지도 쓰지도 않음) | `apps/macos/HejoApp/Sources/HejoApp/Studio/Workspace/StudioWorkspace.swift`, `apps/macos/HejoApp/Sources/HejoApp/Terminal/Model/HeadDevSession.swift`, `apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/DevRoomBackView.swift`, `apps/macos/HejoApp/Tests/HejoAppTests/Studio/Workspace/HostedStudioChatTests.swift`, `apps/macos/HejoApp/Tests/HejoAppTests/Terminal/HeadDevSessionTests.swift` | AC-12·21 | 상 |
| FLIP | `ChatView` 통합: 머리 카드 고르기, 대화 목록 끝의 개발실 창, 뒤집기(상태 기계와 카드 겉모양 회전, 절반 지점 교체, 한 면만 마운트, 입력 차단과 초점), 짝이 사라지면 앞면 복귀, 주제를 떠나면 갱신 멈춤 | `apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatView.swift`, `apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/DevFlipCard.swift`, `apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/DevFlipState.swift`, `apps/macos/HejoApp/Tests/HejoAppTests/Terminal/DevFlipTests.swift`, `apps/macos/HejoApp/Tests/HejoAppTests/Terminal/ChatHeaderTests.swift` | AC-11·13·19·22·23 | 상 |

계획 대화만 고치는 파일(`sharedFiles`): `plugin/hejo_app/runtime.py`, `plugin/hejo_app/studio/service.py`, `plugin/hejo_app/topic_delete.py`, `plugin/hejo_app/head_dev.py`, `plugin/tests/test_head_dev_integration.py`, `CHANGELOG.md`, `docs/changes/a42886c1-b8df-495a-b6b2-981c60c05ca4`(시안 고정 사본과 기록).

나누지 않은 것과 이유: `jobs.py`의 일은 한 파일이라 한 갈래다. 헤드 도구(`tool.py`)도 같다. `ChatView.swift`를 고치는 일(머리 카드 자리, 목록 끝, 뒤집기)은 한 파일이라 FLIP 하나로 묶고, 새 뷰는 각각 새 파일로 떼어 다른 갈래가 만든다.

## 10. 가정과 미확정

| 항목 | 상태 | 영향 |
|---|---|---|
| 대상 `public`이 airport-HEJO의 작업 사본을 가리킨다 | [확인] 2026-12-22 대상 정책 파일(`/private/var/db/hejo-studio/<사용자 번호>/Targets/targets.json`, 관리자 소유·읽기 전용)을 읽었다: `public`은 공개 대상, 저장소 airport-HEJO, 브랜치 `main`, 작업 사본 `~/hejo-repos/airport-HEJO`다. `~/.hermes` 밖의 파일이다 | REQ-HD-07·AC-16의 대상 이름은 `public` 그대로다 |
| 원격 확인·fast-forward에 쓸 Git 실행 경로 | [확인: 코드] 기존 푸시가 서버 프로세스에서 `git -C <사본> push …`를 `subprocess`로 실행한다(`studio/service.py` `git_push`: `GIT_*` 환경 제거, `GIT_TERMINAL_PROMPT=0`, 시간 한도 120초). 원격 읽기(`fetch`)와 fast-forward도 같은 방식으로 실행한다 | BASE 갈래. 대상 사본에 쓰는 것은 깨끗하게 뒤처졌을 때의 fast-forward 하나다 |
| 헤드 도구가 실행되는 프로세스에서 개발 작업 서비스에 닿는다 | [확인: 기록] base_commit에 든 40b8e08이 공유 게이트웨이의 `hejo_head` 거절을 고쳤고, 그 커밋의 관찰 기록에 호환 검사 종료 0과 헤드 `connect` 위임 성공이 적혀 있다(기록에 적힌 `--vault-payment` 옵션은 지금 `check-compat.sh`에 없다). 이 대화에서 다시 실행하지는 않았다 | 조립(계획 대화)은 기존 `connect`가 서비스에 닿는 경로와 같은 경로로 주입한다 |
| 공유 게이트웨이에서 팀장의 `hejo_devroom`이 거절되지 않는다 | [미확정] `plugin/__init__.py`에서 `hejo_devroom`은 아직 프로세스 홈 기준(`studio_home_profile`)으로 프로필을 대조한다. 40b8e08의 관찰 기록이 같은 영향 가능성을 적고 시험하지 않았다고 남겼다. 운영에서 팀장 발주가 실제로 되고 있으므로 지금 구성에서는 통하는 것으로 보이나 원인은 모른다 | AC-20으로 확인한다(공식 복제본을 내려받아야 해서 네트워크가 필요하다. 실행하지 못하면 미실행으로 보고한다). 헤드 경로는 팀장 턴을 시작하는 방식을 바꾸지 않으므로 지금 개발실에서 되는 만큼 된다. 거절되면 `head_home_profile`과 같은 방식의 수정이 필요한지 보고하고 사용자 결정을 받는다(범위 추가) |
| 저장소는 airport-HEJO 하나 | [사용자 결정] 2026-12-22 "저장소는 airport-hejo로 통일하자" | 헤드 도구에 대상 선택이 없다(AC-16). 개인용 도구·스킬 저장소의 개발은 지금처럼 AI 개발실에서 직접 한다 |
| 헤드 주제 하나 = 개발 하나 = AI 개발실 주제 하나 | [사용자 결정] 2026-12-22. 완료 처리 뒤에도 짝이 남고 보관·취소·헤드 주제 삭제 때만 풀린다는 세부는 [제안] | 완료한 뒤 같은 헤드 주제에서 다른 개발을 새로 시작하려면 그 작업을 보관해야 한다. 사용자가 '완료 처리하면 풀림'을 원하면 짝 규칙 한 줄과 AC-05만 바뀐다 |
| `tests/test_secure_input_default_screen.py`가 전체 실행에서 한 번 실패했다 | [미확정] 단독 6회와 묶음 재실행은 모두 통과했다. 원인을 모른다 | AC-14에서 다시 나오면 이번 변경과 무관한지 base_commit에서 같은 방식으로 재현해 구분한다 |
| 예전 앱 + 새 서버의 '내 답 필요' | [확인: 계약·코드] 예전 앱은 `card_topics`에 실린 개발 결정 대기 주제를 세다가, 그 주제의 다음 `topic.updated`에서 기존 규칙(`HOLDING`이 아니면 뺌)으로 뺀다 | 예전 앱에서는 수가 하나 적게 보일 수 있다. 읽기 실패나 오동작은 없다. 새 앱은 4.1절 규칙으로 유지한다 |
| Swift 앱 갈래는 빌드 없이 쓴다 | [결정] 같은 꾸러미를 여러 갈래가 동시에 고치므로 갈래별 빌드를 금지했다 | 통합 뒤 첫 빌드에서 컴파일 오류가 몰릴 수 있다. 계획 대화가 한 번에 하나씩 빌드하고 오류를 담당 갈래에 돌려보낸다 |
| 기본 모양으로 돌아가는 시점은 사용자가 작업을 완료 처리하거나 보관했을 때 | [제안] 사용자에게 알렸고 시안 승인에 포함됐다. 2026-12-22 계획 검증(R1)으로 구분을 더했다: 푸시가 성공하면 작업이 저절로 완료 상태가 되는데, 이를 완료 처리로 치면 시안의 '반영 완료·DEPARTED' 모양이 화면에 한 번도 나오지 않는다. 그래서 푸시로 완료된 짝은 DEV PASS(`DEPARTED`·`반영`)로 남기고, 보관하거나 `dev_tell`로 다시 열 때까지 유지한다. 승인된 두 가지(완료 처리하면 기본 모양, 시안의 반영 완료 모양)를 모두 지키는 해석이다 | 짝 규칙(AC-05·23). 사용자가 '반영 뒤에는 기본 모양으로 돌아가기'를 원하면 `head_view`의 조건 한 줄과 AC-23만 바뀐다. 반영된 짝의 DEV 모양을 헤드 채팅에서 끝내는 길은 지금 없다(보관은 AI 개발실에서 한다) |
| 상태 단어 배정 | [제안] 시안 승인에 포함됐다 | AC-10 |
| 같은 작업 사본을 여러 개발이 함께 쓴다 | [확인: 코드] 발주는 작업 사본 폴더 자체를 Paseo 작업 공간으로 연다(`lead_order`의 `cwd=checkout`). 저장소를 하나로 통일했으므로 헤드 주제 여럿이 동시에 개발하면 같은 폴더를 쓴다 | 지금 장치(시작 화면의 배치 선택: worktree 또는 대기, `studio/conflicts.py`)에 맡기고 이번 범위에서 새 잠금을 만들지 않는다. AC-09의 fast-forward는 같은 대상에 세션이 살아 있는 다른 작업이 있으면 하지 않고, 뒤처졌으면 거절한다 |
| 헤드 자동 보고 | [사용자 결정] 2026-12-22 뺐다. 기존 `HeadDesk.report`는 위임(`Delegation`) 한 건에 보고 한 번을 만드는 구조라 개발 사건 여러 번에 쓸 수 없었다 | REQ-HD-04, AC-07. 필요해지면 후속 작업으로 새 전달 경로를 설계한다 |
| 작업 사본 `~/hejo-repos/airport-HEJO`가 원격 `main`보다 349커밋 뒤처져 있다 | [확인] 2026-12-22 `git status -sb` | REQ-HD-07이 들어가면 첫 발주 때 맞춰진다. 지금은 건드리지 않는다 |

## 11. 사용자 확인

- 목표와 범위: 2026-12-22 대화에서 사용자가 제시하고 계획을 승인했다.
- 화면: 시안을 Ego에 띄워 세 차례 고친 뒤 "좋아 이대로 진행하자"로 확정했다. 그 뒤 "뒷면 입력창은 AI 개발실 채팅창과 실시간", "사용자는 관제실을 떠나지 않는다"를 덧붙였다(REQ-HD-06에 반영).
- 시작 선택·푸시를 사용자 카드로만 하는 경계는 계획에서 알렸고 이견이 없었다.
- 2026-12-22 추가 결정: "헤드의 1개 주제당 1개의 개발을 하게 하고, 이건 AI 개발실에 1개의 주제와도 이어진다"(REQ-HD-01~03), "저장소는 airport-hejo로 통일하자"(REQ-HD-07, AC-16).
- 2026-12-22 질문 도구 답: 헤드 자동 보고 빼기, 뒷면에서 보관 버튼 빼기, GATE 칸 누르기 빼기를 모두 골랐다(REQ-HD-04·06, AC-07·11·12). 시안과 달라지는 것은 GATE 칸이 눌리지 않는 것과 뒷면에 보관 버튼이 없는 것 둘이며 모양은 그대로다.
- 2026-12-22 화면 추가 요구: "헤드쪽 채팅창에서 기존의 브라우저창 같은 창이 하나 띄워지고 그 안에 AI개발실 채팅창이 보이는거야. AI개발실에서 작업하는걸 실시간으로 볼 수 있게. 그 채팅창을 클릭하면 채팅창 전체가 돌아가면서 개발화면이 보이게"(REQ-HD-06, AC-22). 시안 4로 그려 Ego에 띄웠다. 이어서 "이거 너무 두꺼운데 좀 얇게 해보자"(DEV PASS 머리 카드)에 따라 머리 카드를 두 줄과 얇은 진행 막대로 줄였다(REQ-HD-05, AC-11). 다시 "머리카드를 좀 더 디자인해봐 지금 좀 지저분하다"에 따라 요소를 줄였다: 스위치를 GATE 칸으로 옮겨 `TWR`가 두 번 나오지 않게 하고, 아바타·꺼진 Push·단계 이름을 빼고, 강조색을 상태색 하나로 맞췄다. 앞서 고른 'GATE 칸 누르기 빼기'는 스위치와 GATE 칸이 같은 일을 두 곳에서 하던 것을 없애려는 것이었고, 이번에는 그 둘을 한 곳으로 합쳤다. 이어 "아직 좀 더 다듬어봐 지저분해 특히 푸시버튼 위치"에 따라 머리 카드에서 Push를 빼고(뒷면 탭 줄의 기존 Push를 그대로 씀), 단계 표시는 이름만 남기고, GATE 칸의 지금 면은 옅게 채웠다. 그 뒤 "전체적으로 손봐봐"·"아니 맨위에 카드만"·"세개다 시안으로 그려봐"에 따라 머리 카드 시안 A·B·C를 나란히 그려 보였고, 사용자가 "A로 가자"로 A(탑승권형)를 골랐다. 이어 "A에서 막대기가 은은하게 점멸하게"를 반영했다. 이것으로 시안 4를 확정본(`ui-approved.html`)으로 삼는다: 사용자의 수정 요구는 머리 카드에 한정됐고 개발실 창과 뒷면에는 이견이 없었다. 비교용 파일(B·C)은 지웠다.

## [인계 전 점검]

- base_commit과의 호환: 4.1절의 재사용 대상(`_create_lead`, `message`, `reopen`, `lead_order`, `JobService.tick`, `StudioWorkspaceChat`, `StudioSilentAttentionNotifier`, `BoardingPassHeader`)이 base_commit에 있음을 확인했다.
- 2026-12-22 보완: 사용자 요청으로 계획을 다시 점검해 REQ-HD-03·07 수정, REQ-HD-09·10과 AC-16~20 추가, 헤드 답의 연결 표시를 `delegations[]`에서 새 키 `dev_link`로 변경했다(예전 앱 읽기 실패 방지). 이어서 사용자 결정 두 건(1:1 짝, 저장소 통일)으로 REQ-HD-01~03·07, 4.1절의 짝 규칙, AC-01·02·05·16·19를 고쳤다. 세 번째 점검(구현을 가정한 대조)으로 헤드 자동 보고 삭제, 뒷면 모델을 전용 인스턴스로 변경, 화면 값을 서버 계산으로 이동, 뒤집기 구현 조건, 버튼 정리, AC-07·10~13 수정과 AC-21 추가를 반영했다.
- 2026-12-22 병렬개발 전환: 조립 지점을 `0cf482e`에서 다시 대조해 base_commit, 4.1절의 서비스 메서드·응답·이벤트·집계 규칙, 4.2절(갈래 사이 이름), AC-20, 9절(11갈래, 선행 없음), 10절을 고쳤다. 대조로 바뀐 설계: (가) 편명은 조립부가 붙인다, (나) 주제 갱신은 새 `reason` 없이 기존 `status`로 직접 방출한다, (다) '내 답 필요'는 `card_topics`와 `PendingBoard.apply` 규칙으로 센다(앱이 다른 프로젝트의 주제를 들고 있지 않다), (라) `Head`가 개발 작업 서비스보다 먼저 만들어져 늦은 조회로 주입한다.
- 2026-12-22 계획 검증(BLOCKED, 지적 9건) 반영: `plan-review.md`에 지적별 처분을 적었다. 반영 판정과 다시 열기 규칙(R1), 멈춤 사유 저장·해제·전달(R2), 짝이 풀리는 경로 전부와 갱신 이벤트(R3), 첫 전달 실패 복구(R4), 뒷면의 담당 설정 분리(R5), 현재 브랜치 확인과 대상 사본 잠금(R6), `public` 대상 확인(R7), 문구 정합(R8), 최종 독립 검증(R9)을 4.1·4.2·6·8·9·10절에 넣었다. AC-23·24를 더했다.
- 2026-12-22 계획 검증 2차(BLOCKED, 지적 4건) 반영: 팀장 도구 결과에 멈춤 문장을 싣는 길과 담당 파일(S1), 표·칸이 없을 때 정적 메서드의 동작(S2), 첫 전달의 확실한 실패와 결과 불명 구분(S3), 원격 읽기 시간 한도(S4)를 4.1·4.2·8·9.2절에 넣었다. JOBS 갈래의 담당 파일에 `plugin/hejo_app/studio/devroom`과 `plugin/tests/studio/test_devroom.py`를 더했다.
- 2026-12-22 계획 검증 3차(APPROVED, 권고 2건) 반영: 시간 초과 직후의 '없음'은 결과 불명으로 보고 짝을 유지한다(T1), `devroom`이 `headlink`를 가져올 때의 순환 참조 확인(T2). 갈래·담당 파일·`sharedFiles`는 그대로다.
- G1 요구: 통과. G2 현황·설계: 통과(10절의 가정 3건은 확인 방법과 멈춤 조건을 적었다). G3 시험: AC와 시험 위치를 이었고 사전 검토는 계획 검증으로 받는다. G4 위험·인계: 고위험 근거와 롤백을 적었고, AC-09의 Git 실행 경로는 기존 푸시 경로로 확인했다(10절).

## 12. 보완 계획 A1(2026-12-22): 공유 게이트웨이에서 개발팀장 도구의 프로필 대조

### 12.1 왜 필요한가

- 통합 뒤 AC-20 단계를 실제로 실행했다: `bash scripts/hermes/check-compat.sh --hermes-ref v1.0.7 --devroom-profile` → `FAIL Devroom 프로필 대조: 프로필 대조에서 거절됨`, `first call result=profile_refused`, 종료 1(보고서는 저장소 밖 임시 폴더의 `compat-devroom-report-2.txt`). 준비 단계(고용 원본을 `default`로 지정해 고용, 툴셋, 팀장 지정, 프로필 서빙, 팀장 턴)는 모두 PASS였다.
- 원인은 이번 변경이 아니라 기존 코드의 두 곳이다(10절의 [미확정] 가정이 거짓으로 확인됨).
  1. `plugin/__init__.py`의 `hejo_devroom` 등록이 프로세스 홈 기준인 `adapter.studio_home_profile`로 대조한다. 공유 게이트웨이의 프로세스 홈은 루트라 항상 `default`이고 팀장 프로필과 맞지 않는다.
  2. 같은 파일의 `dispatch_devroom`이 자기 사본의 `runtime.py`만 중계 대상으로 받는다. 공유 게이트웨이에서는 팀장 프로필에 복제된 사본의 도구가 루트 설치본의 런타임과 같은 프로세스에서 돈다.
- 임시 설치 사본으로 확인한 결과(제품 저장소는 바꾸지 않음): 1만 바꾸면 첫 호출은 대조를 통과하지만 둘째 호출이 `unavailable`, 1과 2를 함께 바꾸면 `RESULT PASS`와 `second call result=ok`.
- 헤드 도구 `hejo_head`는 커밋 40b8e08에서 같은 두 곳을 같은 방식으로 고쳤다(`adapter.head_home_profile`, 이 사본 또는 루트 설치본의 런타임 수용).
- 사용자 결정(2026-12-22, 질문 도구): "이번에 함께 고치기". 이 구성에서는 헤드가 맡긴 글이 팀장에게 가도 팀장이 발주하지 못하므로 최종 목표에 필요하다.

### 12.2 요구와 범위

| ID | 요구 | 바뀌지 않는 것 |
|---|---|---|
| REQ-HD-11 | 공유 게이트웨이(프로세스 홈 = 루트)에서 지정된 팀장 프로필의 `hejo_devroom` 호출이 프로필 대조를 통과하고 루트 설치본의 런타임으로 중계된다 | 대조의 틀(등록 프로필 == 호출 프로필 == 홈 프로필, `session_id` 필수)과 그 뒤의 확인(팀장 지정, 팀장 대화 세션, 깨우기 턴 거절)은 그대로다. 다른 프로필의 프로세스에서 온 호출, 표준 위치가 아닌 홈, 요청 범위가 다른 프로필인 호출은 지금처럼 거절한다. 단독 프로세스(프로세스 홈 = 그 프로필 홈)의 동작은 그대로다 |

범위 밖(기록만): `hejo_studio`·`hejo_finance`도 `studio_home_profile`로 대조해 같은 영향이 있을 수 있으나 시험하지 않았고 이번에 고치지 않는다. 고용 원본을 지정하지 않고 고용한 `dev_lead`는 플러그인이 없는 프로필이라 `hejo_devroom`이 `toolsets_unavailable`이다(기존 동작). 운영에서 지금까지 팀장 발주가 된 이유는 확인하지 못했다(운영 팀장이 `default` 프로필이거나 프로필별 게이트웨이면 설명되지만 추측).

### 12.3 변경

- `plugin/__init__.py`의 `hejo_devroom` 등록 블록만 바꾼다.
  - `make_devroom_handler(ctx, head_home_profile, dispatch_devroom)`: 홈 프로필 판정을 요청 범위 기준(`adapter.head_home_profile`)으로 바꾼다. 이 함수는 요청 범위 홈이 표준 프로필 위치이고 프로세스 홈이 그 홈이거나 루트일 때만 이름을 돌려준다(그 밖은 예외 → 처리기의 기존 503 문구).
  - `dispatch_devroom`: `hejo_app.runtime` 모듈의 파일이 이 사본의 `runtime.py`이거나 루트 설치본(`profile_home("default")/plugins/hejo_app/hejo_app/runtime.py`)일 때만 중계한다(`dispatch_head`와 같은 조건). 그 밖은 지금처럼 거절한다.
  - `dispatch_head`와 조건이 같으므로 한 도우미로 묶어도 된다. 묶더라도 `hejo_head`·`hejo_studio`·`hejo_finance`·`hejo_device`의 동작과 등록 순서는 바꾸지 않는다.
- `adapter.py`·`studio/devroom/__init__.py`·`runtime.py`는 고치지 않는다(함수 이름 `head_home_profile`의 정리는 범위 밖).
- 계약 문서의 대조 문장(1.9.1절 "등록 프로필 == 핸들러의 `profile_name` == 홈 프로필")은 홈 판정 방식을 적지 않으므로 고치지 않는다.

### 12.4 수락 기준

| AC | 기준 | 확인 방법 |
|---|---|---|
| AC-20(강화) | `check-compat.sh --hermes-ref v1.0.7 --devroom-profile`가 `RESULT PASS`이고 `OBSERVED Devroom second call … result=ok`다(대조만 통과하고 중계가 막힌 상태는 통과로 보지 않는다) | 통합 뒤 계획 대화가 실행 |
| AC-25 | `hejo_devroom` 처리기를 실제 등록 경로(`plugin.register`)로 만들었을 때: (가) 프로세스 홈이 루트이고 요청 범위 홈이 팀장 프로필이면 대조를 통과해 중계가 불린다. (나) 프로세스 홈이 다른 프로필이면 거절. (다) 등록 뒤 요청 범위가 다른 프로필로 바뀐 호출은 "이 직원은 이 도구를 쓸 수 없습니다."로 거절되고 중계가 불리지 않는다. (라) 프로세스 홈 = 프로필 홈(단독)에서도 통과. (마) 런타임 모듈이 이 사본도 루트 설치본도 아닌 경로면 중계하지 않고 503 문구. (바) 런타임 모듈이 루트 설치본이면 중계한다. `hejo_studio`·`hejo_finance`의 대조 함수는 그대로 `studio_home_profile`이다 | `plugin/tests/test_devroom_home_profile.py`(새 파일, `test_head_home_profile.py`의 가짜 `hermes_constants` 방식) |
| AC-14(재실행) | 회귀 없음 | 플러그인 전체 pytest, `test_plugin_layout.py` 포함. 앱·HejoCore는 이 보완에서 바뀌지 않으므로 다시 돌리지 않는다 |

### 12.5 위험과 진행

- 위험도: 고위험(도구의 신원 확인을 바꾼다). 필요한 증거 수준: 3(공식 복제본의 실제 게이트웨이에서 실행). 롤백: 이 보완 커밋 하나를 되돌리면 이전 대조로 돌아간다.
- 갈래 하나(`DEVGW`): `plugin/__init__.py`, `plugin/tests/test_devroom_home_profile.py`. 하위 에이전트 공통 지시는 9.1절과 같다.
- 조립 파일(이 대화): `CHANGELOG.md`(고침 한 줄), `scripts/hermes/README.md`(판정 설명이 달라지면), `docs/changes/a42886c1-…/`.
- 커밋: `fix:` 하나(제품 코드와 시험) → 문서. 그 뒤 푸시 승인 요청("자체 점검 · 독립 검증 없음 · 부분 완료").

## 13. 보완 계획 A2(2026-12-23): 푸시 전 점검에서 찾은 결함 16건

### 13.1 왜 필요한가

- 푸시 승인 전 점검(사용자 지시 "승인전에할거 진행하자")에서 세 가지를 했다.
  1. 앱 스크롤 시험 실패의 원인을 가렸다. 뒤집기 카드가 채팅 내용 전체에 건 `.transaction(value:)` 수식이 원인이었다(있을 때 전체 시험 12번 중 0번 통과, 뺐을 때 19번 중 8번 통과, 기준 커밋 4번 중 2번 통과). 수식을 빼고 회전 시험 하나를 더해 `f2426ec`로 커밋했다.
  2. 머리 카드·앞면 개발실 창·뒷면을 그림으로 떠서 확인했다(임시 시험 파일, 커밋하지 않음).
  3. 같은 계열 모델의 별도 검토 에이전트 둘(서버, 앱)에 변경분을 읽게 했다. 결함 16건(앱 7, 서버 9)이 나왔고 주요 항목은 계획 대화가 코드에서 직접 대조했다. 이 검토는 다른 모델의 독립 검증이 아니다.
- 사용자 결정(2026-12-23, 질문 도구):
  - "16건 모두 고친 뒤 푸시".
  - 뒷면을 보는 동안 헤드 쪽 요청이 오면: "자동으로 앞면이 오고 입력하면 자동으로 다시 뒤집어지게 하자".
  - 목록 필터: "개발 중인 짝은 ACTIVE에 넣기".
  - 금고 승인 60초를 10분으로 늘리는 일: "별도 작업으로 분리"(이번 범위 밖).

### 13.2 결함과 요구

앱(HejoApp·HejoCore)

| ID | 결함 | 요구 |
|---|---|---|
| A1 | 뒷면을 보는 동안 헤드 쪽 요청(금고 승인, 보안 입력, 기기 승인, 대화 목록의 허락·질문 카드)이 화면에 보이지 않는다 | REQ-HD-12: 뒷면에서 새 앞면 요청이 생기면 카드가 앞면으로 뒤집히고, 그 요청이 모두 사라지면 뒷면으로 돌아간다 |
| A2 | 뒷면의 글·사진·고른 탭이 주제를 잠깐 떠나거나 ALL/ACTIVE/DONE만 눌러도 사라진다 | REQ-HD-13: 짝의 개발실 연결을 주제를 떠나도 보관한다. 같은 주제가 잠시 목록에서 빠졌다 돌아와도 보던 면과 초안이 남는다 |
| A3 | 목록 줄은 PAGING인데 ACTIVE 필터에 없고 DONE에만 있다 | REQ-HD-14: 반영 전인 짝이 있는 헤드 주제는 ACTIVE로 분류한다(서버 필터·개수와 앱의 판정 모두) |
| A4 | 뒤집으면 뒷면 카드(시작 선택, 질문, 실행자 선택)에 입력하던 값이 사라진다 | REQ-HD-15: 카드의 쓰다 만 입력을 개발실 모델에 두어 뷰가 내려갔다 올라와도 남긴다 |
| A5 | 뒷면에서 우클릭 명령이 실패해도 안내(`model.notice`)가 보이지 않는다 | 뒷면에서도 같은 안내 글이 보인다 |
| A6 | (가) 뒷면이 '여는 중'일 때 뒤집으면 뒤늦게 뜬 입력창에 초점이 없다 (나) 뒤집는 중 설정을 열면 가려진 채팅 입력창이 초점을 받는다 | (가) 뒷면 채팅이 준비되면 초점을 다시 준다 (나) 채팅 카드가 막혀 있으면 초점을 주지 않는다 |
| A7 | 뒷면 입력창에 글을 끌어다 놓을 수 없다(놓기 덮개가 먼저 받아 거절) | 뒷면에서는 놓기 덮개가 끌기를 받지 않고 아래 입력창으로 넘긴다 |

서버(plugin)

| ID | 결함 | 요구 |
|---|---|---|
| S1 | 결과 불명 발주의 같은 본문 재시도가 원격 main 확인을 다시 거쳐 거절되거나, 살아 있는 세션 밑에서 사본이 앞당겨진다 | 재시도는 확인을 다시 하지 않고 이미 만든 세션을 찾는 길로만 간다. 결과 불명 발주가 걸린 사본은 다른 작업의 확인에서 '쓰는 중'으로 센다 |
| S2 | 첫 전달이 늦게 저장된 짝이 24시간 뒤 '전달 안 됨'으로 풀린다. 확인 전에는 주기 감시가 그 작업을 건너뛴다 | 주기 감시가 시작 전인 짝의 전달 여부를 스스로 확정한다. 보낸 쪽 id 보존 기간(24시간)에 가까운 짝의 '없음'은 믿지 않는다(전달된 것으로 본다) |
| S3 | 팀장 대화가 든 프로젝트를 지우면 짝이 보이지 않게 남아 헤드 주제가 막힌다 | 프로젝트 삭제가 그 프로젝트의 팀장 대화와 맺은 짝도 풀고, 프로젝트 밖 헤드 주제에 갱신 이벤트를 보낸다 |
| S4 | 헤드 주제가 팀장 대화 주제 자신이면 작업이 자기 자신과 짝이 된다 | 헤드 주제가 어느 작업의 팀장 대화 주제이면 `dev_list` 후보에서 빼고 `dev_start`·`dev_tell`을 거절한다 |
| S5 | Paseo 세션이 사라져도 결정 대기 표시가 남는다 | 연결부가 '세션 없음'이라고 답하면 대기를 지우고 실패로 표시한다(화면은 DELAYED). 읽지 못한 경우는 지금처럼 값을 둔다 |
| S6 | `dev_tell`이 거절돼도 짝은 맺어져 있다 | 이 호출이 새로 맺은 짝은 지시가 확실히 거절되면 푼다. 결과 불명(시간 초과)이면 둔다 |
| S7 | 짝이 아닌 후보의 `dev_list` 값이 항상 접수·대기 없음이다 | 후보도 지금 읽은 화면으로 `attention`·`stage`·`status`를 계산한다 |
| S8 | 첫 전달이 유실된 짝이 남아 있으면 새 글의 `dev_start`가 엉뚱한 사유로 거절된다 | `dev_start`가 짝 확인 전에 그 짝의 전달 여부를 먼저 확정한다 |
| S9 | 로컬 git 실패(예: `index.lock`)를 '원격 main을 읽지 못했습니다'로 알린다 | 새 사유 코드 `base_failed`("작업 사본을 원격 main에 맞추지 못했습니다.")로 알린다 |

바뀌지 않는 것: 2절의 수락 기준, 3절의 기존 계약, 사용자 전용 결정(시작 선택·질문 답·검토·푸시·부여·동의는 카드로만), 헤드 주제 하나 = 개발 작업 하나, 대상 `public` 고정, 개발 쪽 사건으로 헤드 모델 턴이나 글을 만들지 않음, 새로 누를 것을 만들지 않음, v23 시안 파일. `Topic.status` 값 자체는 바꾸지 않는다.

달라지는 기존 규칙: 뒤집기 상태 기계의 "스스로 뒤집히지 않는다"는 REQ-HD-12의 두 경우(앞면 요청으로 앞면, 요청이 사라져 뒷면)만 예외로 둔다.

### 13.3 수락 기준

| AC | 기준 | 확인 방법 |
|---|---|---|
| AC-26 | 뒷면(쉬는 중)에서 앞면 요청 id가 새로 생기면 앞면으로 뒤집히고 자동 복귀가 켜진다. 요청이 모두 사라지면 뒷면으로 돌아가고 자동 복귀가 꺼진다. 도는 중에 온 요청은 회전이 끝난 뒤 판정한다. 사용자가 직접 뒤집거나 주제가 바뀌거나 짝이 사라지면 자동 복귀가 꺼진다. 앞면에서는 아무 일도 없다. 요청이 남은 채 직접 뒷면으로 가면 새 요청이 올 때까지 그대로다 | `DevFlipTests`(상태 기계 단위 시험 + 채팅 통합 시험) |
| AC-27 | 뒷면 입력창에 글을 쓰고 다른 주제에 갔다 오거나 필터를 바꿨다 돌아오면 글이 남는다. 연결은 4개까지 보관하고 넘치면 가장 오래 안 쓴 것부터 갱신을 멈추고 버린다. 서버가 바뀌거나 연결이 끊기면 모두 버린다 | `HeadDevRoomsTests`, 채팅 통합 시험 |
| AC-28 | 서버: 반영 전인 보이는 짝이 있는 헤드 주제는 `filter=active`와 `counts.active`에 들고 `filter=done`·`counts.done`에서 빠진다. 반영되거나 짝이 풀리면 주제 자신의 status를 따른다. 앱: 이벤트로 온 주제를 지금 필터에 넣을지의 판정이 같은 규칙이다 | 새 pytest, `HejoCoreTests`, 앱 모델 시험 |
| AC-29 | 시작 선택·질문·실행자 선택 카드에 값을 넣고 뷰를 내렸다 다시 올리면 값이 남는다. 카드가 처리되거나 다른 카드로 바뀌면 그 값은 지운다. AI 개발실 화면의 동작은 그대로다 | 새 앱 시험, 기존 `StudioFlowTests` |
| AC-30 | A5·A6·A7: 뒷면에서 `model.notice`가 보인다. 뒷면 채팅이 준비되는 순간 초점 요청이 한 번 더 나간다. 채팅 카드가 막힌 동안에는 초점을 주지 않는다. 뒷면에서는 놓기 덮개가 끌기 유형을 등록하지 않는다 | `DevFlipTests`, `ChatDropTests` |
| AC-31 | S1~S8 각각의 재현 조건(13.2 표)에서 요구대로 동작한다. 잠금 순서(작업 → 대상 사본)와 커밋 뒤 잠금 밖 알림은 그대로다 | 새 pytest(`plugin/tests/studio/test_head_link.py` 등) |
| AC-32 | S9: merge가 막힘 문구 없이 실패하면 `base_failed`다. `HOLD_TEXT`·계약의 사유 표·앱의 띠 문구가 여덟 개로 맞는다 | `test_basesync.py`, `check-examples.py`, `DevRoomWindowTests` |
| AC-14(재실행) | 회귀 없음 | 플러그인 전체 pytest, HejoCore `swift test`, `scripts/test-app.sh`, `check-private`, `check-examples`, 호환 검사 `--devroom-profile` |

### 13.4 갈래 사이에 고정하는 것

- `JobService.head_live(db) -> set[str]`(정적): 화면에 보이는 짝(`head_view`가 null이 아닌 값을 주는 짝) 중 반영되지 않은 것의 `head_topic_id` 집합. `studio_jobs` 표가 없으면 빈 집합. JOBS2가 만들고 TOPICS가 `list_topics`의 필터와 개수에 쓴다.
- `JobService.unlink_head_project(db, project_id) -> list[str]`: 지금처럼 그 프로젝트의 헤드 주제와 맺은 짝을 풀고, 더해서 팀장 대화 주제가 그 프로젝트에 있는 짝도 푼다. 뒤의 것 중 헤드 주제가 프로젝트 밖에 있는 것의 `head_topic_id` 목록을 돌려준다. TOPICS가 커밋 뒤 `dev_announce.emit_dev(self.bus, self.views, id)`로 알린다.
- 필터 규칙(서버와 앱이 같다): `live` = 짝이 보이고 반영 전. active = 주제 자신이 active이거나 `live`. done = 주제 자신이 DEPARTED이고 `live`가 아님.
- HejoCore(CORE2가 만든다): `public func includes(_ topic: Topic) -> Bool`을 `TopicFilter`에 더한다. `live` = `topic.devLink != nil && topic.devLink?.status != .departed`. 기존 `includes(_ status:)`는 남긴다. SESS2가 `TerminalModel.swift`의 세 호출부를 이 함수로 바꾼다.
- 개발실 연결 보관함(SESS2가 만들고 FLIP2가 쓴다):
  ```swift
  @MainActor @Observable final class HeadDevRooms {
      static let limit = 4
      /// 짝의 연결. 없으면 make로 만들어 보관한다(make가 nil이면 nil). 한도를 넘으면 가장 오래 안 쓴 것을 detach하고 버린다.
      func session(topicID: String, jobID: String, make: () -> HeadDevSession?) -> HeadDevSession?
      /// 그 헤드 주제의 연결을 detach하고 버린다(짝이 사라졌거나 다른 작업으로 바뀌었을 때).
      func drop(topicID: String)
      /// 모두 detach하고 버린다.
      func reset()
  }
  // TerminalModel: let devRooms = HeadDevRooms()  — 서버 전환·로그아웃·연결 초기화 자리에서 reset()
  ```
  FLIP2는 `closeDevRoom`에서 연결을 버리지 않고 `detach()`만 한다. 짝이 사라진 것이 확인되면 `drop(topicID:)`.
- 카드 초안(BACK2 안에서 닫힌다): `StudioWorkspaceModel`이 카드 id별 초안을 든다. 다른 갈래는 쓰지 않는다.
- 사유 코드 `base_failed`: 문장은 "작업 사본을 원격 main에 맞추지 못했습니다."로 서버(`basesync.REASONS`)·계약·앱 띠 문구가 같다.
- 세션 없음(S5): `head_view`의 `failed`를 참으로, `attention`을 null로 적는다. 화면 값 규칙(hold 또는 failed → delayed)은 그대로라 앱 변경이 없다.

### 13.5 갈래

하위 에이전트 공통 지시는 9.1절과 같다(담당 파일은 Write/Edit로만 수정, 셸로 파일을 고치지 않음, 커밋·푸시·브랜치 조작 금지, Swift 갈래는 빌드·시험을 돌리지 않음).

| 갈래 | 담당 파일 | 내용 | 선행 |
|---|---|---|---|
| C2 | `docs/api-contract.md`, `docs/api-examples`, `scripts/check-examples.py`, `plugin/tests/test_contract_examples.py` | 필터 규칙, `base_failed`, 세션 없음의 표시, `dev_list` 후보 값, `dev_tell` 거절 때 짝을 맺지 않음을 계약에 적는다 | 없음 |
| JOBS2 | `plugin/hejo_app/studio/development/jobs.py`, `plugin/hejo_app/studio/development/headlink.py`, `plugin/tests/studio/test_head_link.py`, `plugin/tests/studio/test_development_lead.py` | S1~S8, `head_live`, `unlink_head_project` 반환값 | 없음 |
| BASE2 | `plugin/hejo_app/studio/development/basesync.py`, `plugin/tests/studio/test_basesync.py` | S9 | 없음 |
| TOPICS | `plugin/hejo_app/service.py`, `plugin/tests/test_dev_link_views.py`, `plugin/tests/test_dev_topic_filter.py`(새 파일) | A3 서버 쪽, S3의 커밋 뒤 알림 | 없음(13.4의 이름으로 맞춘다) |
| CORE2 | `apps/macos/HejoCore/Sources/HejoCore/Models/Statuses.swift`, `apps/macos/HejoCore/Tests/HejoCoreTests/DevLinkTests.swift` | A3 앱 쪽 판정 함수 | 없음 |
| SESS2 | `apps/macos/HejoApp/Sources/HejoApp/Terminal/Model/HeadDevSession.swift`, `.../Terminal/Model/HeadDevRooms.swift`(새 파일), `.../Terminal/Model/TerminalModel.swift`, `apps/macos/HejoApp/Tests/HejoAppTests/Terminal/HeadDevSessionTests.swift`, `.../Terminal/HeadDevRoomsTests.swift`(새 파일) | A2 보관함, A3 호출부 | 없음(13.4의 이름으로 맞춘다) |
| FLIP2 | `.../Terminal/Views/ChatView.swift`, `.../Terminal/Views/DevFlipCard.swift`, `.../Terminal/Logic/DevFlipState.swift`, `.../Terminal/Views/ChatDropZone.swift`, `Tests/.../Terminal/DevFlipTests.swift`, `Tests/.../Terminal/ChatDropTests.swift` | A1, A2의 채팅 쪽, A5, A6, A7 | 없음(13.4의 이름으로 맞춘다) |
| BACK2 | `.../Studio/Workflow/StudioFlowStartView.swift`, `.../Studio/Workflow/StudioFlowCards.swift`, `.../Studio/Workflow/StudioFlowLogic.swift`, `.../Studio/Workspace/StudioWorkspaceModel.swift`, `Tests/.../Studio/Workflow/StudioFlowTests.swift`, `Tests/.../Studio/Workflow/StudioCardDraftTests.swift`(새 파일) | A4 | 없음 |
| WINDOW2 | `.../Terminal/Views/DevRoomWindowView.swift`, `Tests/.../Terminal/DevRoomWindowTests.swift` | S9의 앱 띠 문구 | 없음 |

이 대화만 고치는 공유 파일: `plugin/hejo_app/head/tool.py`(거절 사유 문구가 달라져야 할 때만), `plugin/hejo_app/runtime.py`, `plugin/hejo_app/studio/service.py`, `plugin/hejo_app/topic_delete.py`, `plugin/tests/test_head_dev_integration.py`, `plugin/tests/head/test_tool_dev.py`, `CHANGELOG.md`, `docs/ARCHITECTURE.md`, `docs/changes/a42886c1-b8df-495a-b6b2-981c60c05ca4`.

### 13.6 위험과 진행

- 위험도: 고위험(짝의 수명, 발주 전 확인, 화면의 자동 전환을 바꾼다). 필요한 증거 수준: 2(대역 통합) + 호환 검사 재실행(수준 3은 `--devroom-profile` 단계까지).
- 순서: 갈래 9개를 동시에 구현 → 이 대화가 전체 diff 확인·조립·전체 검사 → 커밋(`contract:` → 서버 `fix:` → 앱 `fix:` → 문서) → 푸시 승인 요청("자체 점검 · 독립 검증 없음 · 부분 완료").
- 앱 전체 시험은 기존에 흔들리는 시험(스크롤 따라가기 1건, 벨트 확대 1건, 빈 목록 첫 페이지 1건, 다운로드 취소 1건의 멈춤)이 있어 여러 번 돌려 판정한다. 검토 에이전트나 다른 작업이 같은 기기에서 돌 때의 실행은 판정에 쓰지 않는다.
- 범위 밖(기록만): 금고 승인 요청 유효 시간 60초를 10분으로 늘리는 일(금고 보안 코드의 값 셋이 묶여 있어 별도 작업), `hejo_studio`·`hejo_finance`의 공유 게이트웨이 대조, 기존 흔들리는 시험들의 수정, 실제 Paseo 발주·운영 설치.
- 롤백: 이 보완의 커밋들을 되돌리면 `f2426ec` 상태로 돌아간다.
