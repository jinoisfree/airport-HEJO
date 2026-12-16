# [설계 인계: head-control-room / 관제실(헤드 전용 내장 프로젝트와 앱 화면)]

## 0. 기준

- base_commit: `e27e250` (브랜치 `hejo/v1`, 헤드 백엔드 완료 시점). 이 작업의 커밋은 `7e69891`(계약), `a317ccf`(플러그인·HejoCore), `fa3c3a5`(앱), `a5d1961`(다시 만들기 번호), 그리고 독립 검증 지적 수정 커밋(14절)이다. `7aed123`은 다른 작업의 시험 안정화 커밋이다.
- 문서 버전: v2(계획 검증 1회차 B1~B3, R1~R5 반영, 2회차 APPROVED. 처분은 [`plan-review.md`](plan-review.md)) · 구현 결과는 12·13절 · 작성일 2026-12-16 · 승인 상태: 계획 검증 통과, 시작 지시 2026-12-16
- 진행 방식: 병렬개발(계약12). 이 대화가 계획, 공유 기반, 통합, 자체 점검, 커밋을 맡는다. 화면 갈래 셋은 하위 에이전트가 맡는다.
- 결정 요약: [`brainstorm.md`](brainstorm.md)
- 시안(저장소 밖 작업 메모): `~/hejo-drafts/hejo-chat-office-v6-1.html`(관제실 칸), `head-agent-ui-v4.html`의 ②~④(환승 띠, 관제 기록부, 관제실 설정)

## 1. 공식 문서

- 계약 원본은 `docs/api-contract.md`와 `docs/api-examples/`이며, 이번에 V7.6이 됐다. 6절 **관제실**, 5절 `Head.project_id`. 헤드 기억 경로는 V7.5 그대로다.
- 구조 원본은 `docs/ARCHITECTURE.md`, 프로젝트 규칙은 `AGENTS.md`다.
- 헤드 백엔드 설계는 `docs/changes/head-agent-memory/handoff.md`(계약 V7.5)에 있다.

## 2. 요구와 수락 기준

표기는 [정] 정상, [실] 실패, [경] 경계다. 시험은 8절 대응표에 있다.

**REQ-TWR-01 관제실 내장 프로젝트(서버).** 관제실은 헤드 전용 프로젝트다. 고정이고 지울 수 없다.
- AC-01 [정] 처음 `PUT /head`로 헤드를 지정하면 프로젝트가 하나 생긴다(`kind: "head"`, 이름 "관제실", 작업 폴더 없음 `workspace_path: ""`, 15절). 여러 번 지정하거나 헤드를 바꿔도 하나다.
- AC-02 [정] 구성원과 담당은 헤드 한 명이며, 헤드를 바꾸면 따라 바뀐다. 헤드를 해제하면 구성원과 담당만 비고 관제실과 지난 주제는 남는다.
- AC-03 [정] `GET /head`와 `PUT /head`가 `project_id`를 돌려준다. 관제실을 한 번도 만든 적이 없으면 `null`이다.
- AC-04 [경] 헤드는 지정됐는데 관제실이 없으면(V7.5 DB) `GET /head`가 만든다.
- AC-05 [실] 일반 프로젝트 경로로 관제실을 바꾸려 하면 400 `invalid_request`이고 아무것도 바뀌지 않는다. 대상 경로는 PATCH, DELETE, 구성원 추가·해제, 담당 지정·해제, 고객 채널 연결·해제, `project_id`를 준 고용이다.
- AC-06 [정] `GET /projects` 목록에 나오지 않는다. `GET /projects/{id}`로는 읽힌다.
- AC-07 [정] 관제실 글은 언제나 헤드가 받고, 헤드 기억에 정리된다. 헤드의 `connect`는 관제실을 대상으로 삼지 못한다(거절, 아무것도 만들지 않음).

**REQ-TWR-02 관제실 칸(앱 첫 화면).**
- AC-01 [정] GATES 열 맨 위, 스크롤 영역 밖에 폭 216(열 폭) × 높이 138인 칸을 둔다. 그림은 폭에 맞추고 아래쪽에 붙여, 위쪽(하늘)만 잘라 높이를 맞춘다.
- AC-02 [정] 펫 동작은 바탕화면 펫과 같은 전체 신호(`PetSignals`)를 따른다.
  - 허락 대기 → phone, 답 기다림 → glasses, 작업 중 → work, 그 밖 → look
  - look으로 180초 동안 조용하면 sleep. 포인터를 움직이면 깬다.
  - 포인터가 최근 2.5초 안에 움직였으면 look은 방향 컷 16개 중 하나를 쓴다.
- AC-03 [경] 동작 줄이기가 켜져 있으면 각 동작의 첫 컷만 쓴다. 오류 신호는 무시한다. 손 흔들기·오류·점프는 만들지 않는다.
- AC-04 [정] 칸을 누르면 설정의 '누르면 갈 곳'으로 간다. chat이면 관제실 대화, memory면 관제 기록부다. 헤드가 지정되지 않았으면 그림이 흐려지고 "헤드를 지정하세요"가 보이며, 누르면 설정 > 관제실 탭이 열린다.
- AC-05 [정] 칸을 우클릭하면 관제실 대화, 관제 기록부, 관제실 설정, 칸 화면 설정(펫 탭)이 나온다.
- AC-06 [경] 펫 탭에서 칸을 숨기면 설정 변경 알림을 받는 즉시 칸이 사라지고 GATES가 원래 자리로 돌아온다.

**REQ-TWR-03 관제실 대화(채팅).**
- AC-01 [정] 관제실을 열면 관제실 프로젝트가 선택되고 게이트 표시는 `TWR`이다. 게이트를 고르면 관제실에서 빠져나온다. 관제 기록부가 열려 있었으면 닫힌다.
- AC-02 [정] 관제실 머리줄에 다음을 보인다.
  - 헤드가 지정됐으면 "헤드 <표시 이름> · 모든 게이트의 대화를 기억해요", 지정되지 않았으면 "헤드가 지정되지 않았어요 · 지난 대화만 볼 수 있어요"
  - [관제 기록부] 버튼
  - 구성원은 고칠 수 없다(+ 버튼과 구성원 우클릭 메뉴 없음).
- AC-03 [실] 관제실이 아직 없으면(헤드를 한 번도 지정하지 않음) 열지 않고 관제실 설정으로 간다. 지금 선택은 그대로 둔다. 헤드를 해제해 남은 관제실은 우클릭·환승 띠·기록부 출처로 **읽기 전용**으로 연다: 지난 대화는 보이고 보내기·첨부·새 주제는 막히며 입력창에 '헤드가 없어 관제실은 읽기 전용이에요 · [관제실 설정]'이 보인다. 칸 누르기는 헤드가 없으면 관제실 설정으로 간다(REQ-TWR-02 AC-04, 15절).

**REQ-TWR-04 환승 띠.** `route`가 있는 사용자 글에만 "↘ TWR · 관제탑이 연결한 글" 띠와 [원래 대화 보기]를 보인다.
- AC-01 [정] 원래 주제가 관제실 주제면 관제실로, 아니면 그 주제의 프로젝트와 주제로 간다.
- AC-02 [경] `route`가 없는 글이나 직원 답에는 띠를 보이지 않는다.

**REQ-TWR-05 관제 기록부(헤드 기억 화면).** 기대값의 출처는 계약 V7.5의 헤드 기억 경로(`/head/memory…`, `/head/rebuild`, `/head/consolidate…`)다.
- AC-01 [정] 목록은 종류·상태(`current`/`all`)·검색어로 거르고 페이지를 넘긴다. 상세를 볼 수 있다. 고치면 사용자 확인 표시가 반영된다. 지우면 목록에서 빠진다.
- AC-02 [정] 다시 만들기는 전체, 이 주제, 구버전 세 가지다. 요청마다 `request_id`가 새 UUID다.
- AC-03 [정] 정리 시간에는 미리 보기(`dry_run: true`, 목록이 바뀌지 않음)와 실행이 있다. 되돌리기는 이번에 받은 `run_id`만 보낸다.
- AC-04 [실] 서버 오류는 한국어 안내로 보인다. 모르는 kind·status·action 값은 글자 그대로 보인다. 지우기와 되돌리기는 확인 대화상자를 거치고, 취소하면 요청을 보내지 않는다.
- AC-05 [경] 헤드가 지정되지 않았으면 안내와 설정 버튼을 보인다. 기억 본문은 메모리에만 두고 UserDefaults·파일·로그에 쓰지 않는다.

**REQ-TWR-06 설정.**
- AC-01 [정] 설정 > 업무 관리에 새 탭 '관제실'을 둔다. 탭에서 할 수 있는 일은 다음과 같다.
  - 헤드를 고르거나 해제한다. 409 `revision_conflict`면 다시 읽고 안내한다.
  - 기억 정리 담당을 고른다. 409 `role_conflict`면 안내한다.
  - 정리 상태를 본다.
  - 직원별 헤드 관리 표를 본다. 헤드 자신은 비활성이고, 끌 때는 확인을 거친다.
  - 관제 기록부를 열고, 기억을 다시 만든다(확인을 거친다).
- AC-02 [정] 직원 탭에는 두 가지를 둔다.
  - 선택한 직원의 기본 구역에 '관제탑 관리' 토글. 헤드 자신은 비활성이다.
  - '직원 선택 및 고용' 근처에 '고용 템플릿' 카드. 지정과 비우기를 하며, 409 `role_conflict`와 404는 안내한다.
- AC-03 [정] 펫 탭에 '관제실 칸' 카드를 둔다(보이기, 누르면 갈 곳). 값은 이 Mac의 UserDefaults(`hejo.controlRoom.visible` 기본 켬, `hejo.controlRoom.clickTarget` 기본 chat)다.
- AC-04 [정] 새 탭과 항목을 설정 검색과 앵커로 찾아갈 수 있다. 설정을 닫으면 터미널이 헤드 상태를 다시 읽는다.

## 3. 반드시 유지할 기존 계약

- 내장 금융 공간(`kind: finance`)의 생성, 구성원 따라가기, 수정 거절, 목록 제외, 금융 창 흐름은 그대로다.
- 헤드 V7.5의 경로와 응답은 그대로다. 더해지는 것은 `project_id` 필드 하나다. 고용 템플릿 경로도 그대로다.
- 일반 프로젝트의 목록, 선택, 게이트 번호(`gatePosition`), 고정, 우클릭은 그대로다.
- 바탕화면 펫의 동작, 신호, 설정 키는 그대로다(읽기만 재사용한다).
- 펫 설정에는 인증 정보를 두지 않는다. 확정 시안 `design-drafts/hejo-mockup-v23.html`은 고치지 않는다.

## 4. 책임 소유와 흐름

### 4.1 자료와 칸

| 자료 | 칸 | 원본 | 쓰기 주체 | 수명 |
| --- | --- | --- | --- | --- |
| 관제실 프로젝트 행·주제·글 | 개인(플러그인 DB) | `projects.kind='head'`, `meta.head_project_id` | 플러그인(`head_space`) | 영구. 헤드 해제 뒤에도 남는다 |
| 헤드 기억 | 개인(플러그인 DB `head_*`) | 대화 메시지(기억은 사본) | 플러그인(`head/`) | V7.5 그대로 |
| 관제 기록부 목록·본문 | 개인(앱 화면 페이지 캐시, 메모리만) | 서버 응답 | `HeadMemoryModel` | 패널을 닫거나 연결을 끊을 때까지 |
| 관제실 칸 설정 `hejo.controlRoom.*` | 개인(펫 설정, UserDefaults) | UserDefaults | 설정 화면 펫 탭(`ControlRoomBoxSettingsModel`) | 영구, 인증 정보 없음 |
| 그림 49컷 | 공용(저장소) | `Resources/Pet/Office/` | 사람(사용자가 준 번들) | 저장소 |

### 4.2 흐름

- **서버.** 내장 공간의 공통 규칙은 `builtin_space.py` 한 곳이 맡는다(종류마다 하나, `ensure`, `follow`, `reject_change`, 목록 제외 `KINDS`). `finance_space.py`와 `head_space.py`는 이를 얇게 감싼다. `HeadDesk.put`은 지정한 직후에, `HeadDesk.get`은 지정 상태일 때 `head_space.sync`를 부른다. 여기서 실패하면(ApiError) 헤드 응답은 그대로 내고 관제실만 비운다.
- **HejoCore.** `Head.projectID`(`project_id`, null을 명시해 씀), `ProjectKind.head`, `isBuiltIn`이 더해졌다.
- **앱 상태의 원본은 `TerminalModel`이다.**
  - 상태: `head`, `headProject`, `showingHeadMemory`, `controlRoomVisible`, `controlRoomClickTarget`
  - 동작: `isHeadSelected`, `enterHead(topic:)`, `openControlRoom()`, `openHeadMemory()`/`closeHeadMemory()`, `openRouteOrigin(_:)`, `gateLabel(of:)`(관제실은 `TWR`), `refreshHead()`
  - 칸 설정은 `settingsDefaults`에서 읽고, 이미 있는 `.hejoSettingsDidChange` 구독에서 다시 읽는다.
- **화면.** `ControlRoomBox`, `HeadMemoryPanel`, `ControlRoomTabView`는 상태를 따로 들지 않는다. 모두 `TerminalModel`이나 설정 모델의 함수를 부른다.
- **펫 그림.** 순수 값 `OfficeMotion`, `OfficeLayout`, `OfficePlayback`이 동작 결정, 자르기 배치, 시선, 졸기를 맡는다. 그림은 `OfficeAtlas`가 머리 정보만 먼저 읽고 각 컷은 처음 그릴 때 푼다. 신호는 `PetSignals(model.petSnapshot)`, 졸기 시간은 `PetDoze.delay`를 그대로 쓴다.

### 4.3 대안과 기각

- 관제실을 서버 행 없이 앱 전용 화면(헤드 세션 직접 대화)으로 만드는 안 → 기각. 주제, 첨부, 허락, 기억 정리 같은 기존 채팅 경로를 다시 만들어야 하고, "관제실은 default 에이전트의 프로젝트"라는 사용자 결정과 다르다.
- 관제실을 일반 프로젝트로 만들고 이름으로 구별하는 안 → 기각. 지우거나 이름을 바꿀 수 있고, 다른 직원을 넣을 수 있다. 사용자 결정 '고정·삭제 불가'와 다르다.
- `finance_space`를 복사해 `head_space`를 만드는 안 → 기각. 규칙이 두 곳으로 갈라진다. 공통 규칙을 `builtin_space`로 모았다.
- 칸을 GATES 스크롤 안에 두는 안 → 기각. 스크롤하면 칸이 사라져 '언제나 보이는 관제탑'이 아니게 된다.
- 칸에 바탕화면 펫 그림(`SpriteAtlas`)을 재사용하는 안 → 기각. 사용자가 관제실 전용 그림을 주었다.
- 칸 설정을 서버(`/settings`)에 두는 안 → 기각. 이 Mac의 화면 취향이라 펫 설정 칸이 맞다.

## 5. 기존 경로 판정

| 경로 | 판정 | 권위 경로·종료 조건 |
| --- | --- | --- |
| `finance_space`의 생성·따라가기·거절 | 통합(→ `builtin_space`) | `builtin_space`가 권위다. `finance_space`는 금융 전용 이름(`is_finance`, `session_topic`)만 남긴다 |
| `GET /projects` 제외 조건 `kind != 'finance'` | 교체(`kind NOT IN builtin_space.KINDS`) | 하나뿐 |
| 앱 `kind == .finance` 검사(자동 선택, 금융 나가기, 목록) | 교체(`kind.isBuiltIn`) | 금융 전용 판단은 `.finance` 그대로 |
| 프로젝트 선택·목록·게이트 번호 | 유지 + 분기 추가(관제실은 목록 밖에서 `headProject`로 고른다) | — |
| GATES 열 배치 | 유지 + 위에 칸 추가 | — |
| `PetSignals`·`PetDoze` | 재사용(읽기만) | — |
| ARCHITECTURE "앱 화면(HejoApp)에는 아직 헤드 입구가 없다" | 교체(사용자 결정 2026-12-16) | 새 문구가 권위 |

## 6. 위험도와 증거

- **위험도: 고위험.** 근거(공통 4절):
  - 개인정보: 헤드 기억 본문을 보이고 고치는 화면
  - 데이터 삭제: 기억 지우기, 다시 만들기, 정리 실행과 되돌리기
  - 읽기 경로의 쓰기: `GET /head`가 관제실을 만든다
  - 저장 의미 변경: `projects.kind` 값 추가, 내장 공간 규칙 통합
- **결과 처리.** 병렬개발은 자체 점검뿐이다. 그래서 이 작업의 결과는 최대 '부분 완료'다. 구현에 참여하지 않은 다른 모델이 최종 검증하기 전에는 푸시 승인을 요청하지 않는다.
- **필요한 증거 수준: 2(대역 통합).**
  - 대상: 플러그인은 FakeHermes와 임시 `HERMES_HOME`, 앱은 MockHejoServer, TerminalHarness, ViewProbe다.
  - 수준 3(실제 Hermes에서 실행)은 AGENTS.md가 호스트 Hermes 실행을 막으므로 이 환경에서 만들 수 없다. 설치 뒤 사용자 확인(10절)으로 남긴다.
- **롤백 조건.** 아래 가운데 하나라도 생기면 롤백한다.
  - 금융 회귀: 금융 시험 실패, 또는 금융 창에서 관제실이 보이는 경우
  - `GET /head` 오류 또는 응답 지연
  - 관제실이 둘 이상 생김
  - 관제실이 일반 목록에 나옴
  - 앱 첫 화면 배치가 깨짐(680 높이에서 GATES가 한 줄도 안 보임)
  - 기억 화면에서 확인 없이 지워짐
- **롤백 절차: 플러그인·HejoCore(`a317ccf`, `7e69891`).**
  1. `git revert a317ccf 7e69891`
  2. 데이터 영향: 이미 생긴 관제실 행(`kind='head'`)은 DB에 남는다. V7.5 코드는 `finance`만 목록에서 빼므로 관제실이 일반 프로젝트처럼 목록에 나온다. 지우려면 일반 경로로 지울 수 있다(V7.5에서는 거절하지 않음). 남은 행의 주제와 글은 그대로 읽힌다.
  3. `meta.head_project_id` 키는 V7.5 코드가 읽지 않으므로 무해하다.
- **롤백 절차: 앱(이번 앱 커밋 하나).**
  1. `git revert <앱 커밋>`
  2. UserDefaults `hejo.controlRoom.*` 두 키는 남지만 읽는 코드가 없어 무해하다.
  3. 그림 폴더는 revert로 함께 빠진다.
- **위험별 증거.**
  - 680 최소 높이: 칸 138을 더해도 목록이 한 줄 이상 보여야 한다(8절 T-APP-07).
  - 동시 빌드: 갈래마다 따로 `--scratch-path`를 쓴다.
  - 그림 메타데이터: 49컷 전부를 검사한다(9절 전체 점검).

## 7. 변경 성격

- `builtin_space` 통합: **동작 보존 리팩토링.** 비교 방법은 기존 금융 시험(`plugin/tests/test_finance_lead.py`, `test_finance_changes.py`, 계약 예시 재생, 앱 `FinanceLeadChatTests`·`FinanceWorkspaceTests`)이 바꾸지 않은 채 통과하는 것이다.
- 관제실, `project_id`, 앱 화면: **의미 변경(기능 추가).** 비교 기준은 2절 AC다.
- 앱 `kind == .finance` → `isBuiltIn`: 금융에서는 동작이 같다(보존). 관제실에서는 의미가 새로 생긴다.

## 8. 수락 시험

상태 표기: 작성(코드 있음) / 통과(실행 확인) / 예정(통합에서 작성). 기대값 출처는 모두 2절 AC와 계약 V7.6 6절(서버)·V7.5 헤드 기억 경로다. 시험 코드는 기대값을 구현에서 가져오지 않고 계약 문구와 예시 파일에서 가져온다.

| AC | 시험 ID·위치 | 자동/수동 | 상태 |
| --- | --- | --- | --- |
| 01.AC-01·02·06 | T-SRV-01 `plugin/tests/head/test_head_space.py::test_space_is_created_on_first_assign_follows_the_head_and_survives_clear` | 자동 | 통과 |
| 01.AC-03 | T-SRV-02 같은 시험 + `test_contract_examples.py`(head-get-*, head-put-*) + HejoCore `ContractExampleTests` | 자동 | 통과 |
| 01.AC-04 | T-SRV-03 `test_v75_database_gets_its_space_on_get_head` | 자동 | 통과 |
| 01.AC-05 | T-SRV-04 `test_general_project_routes_cannot_change_or_delete_the_space` — 담당 지정·해제, 고객 채널 연결·해제, `project_id`를 준 고용을 더해 경로 9개 전부 400이고 아무것도 바뀌지 않음 | 자동 | 통과 |
| 01.AC-07 | T-SRV-05 `test_messages_in_the_space_go_to_the_head_and_become_head_memory` | 자동 | 통과 |
| 01.AC-07 | T-SRV-06 새 `test_connect_cannot_target_the_space`: 헤드 도구 `connect`에 `project_id=관제실, profile=mira`이면 거절(NOT_MEMBER), 주제·전달 0 | 자동 | 통과 |
| 금융 보존 | T-SRV-07 금융 시험 전부(7절) | 자동 | 통과(2622) |
| 02.AC-01 | T-APP-01 `ViewProbe.fittingHeight(ControlRoomBox, width: 216) == 138`. `OfficeLayout.imageRect(inBox: 216×138)`: 폭 216, 아래 변이 칸 아래 변과 같음, 위로 넘친 부분만 잘림(높이 = 216×1062/1482) | 자동 | 통과 |
| 02.AC-02·03 | T-APP-02 `Pet/OfficeMotionTests.swift` 11개(우선순위, 타임라인, 졸기·깨기, 시선 경계, 기준점, 2.5초, 동작 줄이기), `OfficeAtlasTests.swift` 3개 | 자동 | 통과(14) |
| 02.AC-04 | T-APP-03 `ControlRoomFlowTests`의 `openControlRoom`: 미지정이면 설정 열림·탭 `.controlRoom`·선택 그대로, chat이면 `isHeadSelected`, memory면 `showingHeadMemory` | 자동 | 통과 |
| 02.AC-05 | T-APP-04 우클릭 항목 열거형 `ControlRoomMenuItem.allCases`(4개)와 각 항목의 모델 결과(대화, 기록부, 설정 `.controlRoom`, 설정 `.pet` 앵커 `.controlRoomBox`) | 자동 | 통과 |
| 02.AC-06 | T-APP-05 격리 defaults에 `visible=false`를 쓰고 `.hejoSettingsDidChange`를 올리면 `model.controlRoomVisible == false`. 기본값은 true | 자동 | 통과 |
| 02.AC-01·06 | T-APP-07 680 배치: `GatesView`를 216×(680 − 위쪽 막대)에 놓았을 때 칸 높이 138이고 목록 영역이 게이트 한 줄(`GateBox`) 이상. 숨기면 칸 높이 0 | 자동(ViewProbe) | 통과 |
| 02 전체 | M-01 모의 서버로 앱을 띄워 칸(그림, 상태 글, 미지정 흐림, 우클릭 메뉴)을 화면 캡처로 확인. 증거 수준 2 | 수동 | 통과(캡처 3장, 13절) |
| 03.AC-01·03 | T-APP-08 `ControlRoomFlowTests` 4개 | 자동 | 통과(4) |
| 03.AC-02 | T-APP-09 머리줄 문구 함수 `CenterView.headLine(head:)`(지정·미지정 두 문구). 관제실이면 `fixedCrew == true` | 자동 | 통과 |
| 04.AC-01 | T-APP-10 `routeOriginNavigates` | 자동 | 통과 |
| 04.AC-02 | T-APP-11 `RouteRibbon.shows(for:)`: route가 있는 사용자 글만 참, route 없는 글과 직원 답은 거짓 | 자동 | 통과 |
| 05.AC-01~05 | T-MEM-01 `Tests/HejoAppTests/Terminal/HeadMemoryModelTests.swift`(MEMORY 갈래). 통합에서 AC별로 대조하고 빠진 것을 더한다. 확인할 것: 거르기·검색·페이지 질의 모양 / 상세 / 고친 뒤 확인 표시 / 지운 뒤 빠짐 / 다시 만들기 세 범위와 새 `request_id` / `dry_run`은 목록 불변 / 되돌리기는 받은 `run_id`만 / 오류 문구 / 모르는 값 그대로 / 확인 취소면 요청 0 / 미지정 안내 | 자동 | 통과(대조 완료, 13절) |
| 05.AC-05 | T-MEM-02 본문이 UserDefaults·파일에 없음: `HeadMemoryModel` 소스에 `UserDefaults`·`FileManager`·`write(to:`·`print(`·`Logger`가 없음(소스 검사, 증거 수준 1) | 자동 | 통과 |
| 06.AC-01~03 | T-SET-01 `Tests/HejoAppTests/Settings/ControlRoomSettingsTests.swift`(SETTINGS 갈래). 통합에서 AC별로 대조하고 빠진 것을 더한다. 확인할 것: 지정·해제 / 409 재읽기 / 정리 담당 409 안내 / 관리 끄기 확인·취소 / 헤드 자신 비활성 / 고용 템플릿 지정·비우기·409·404 / 칸 설정 저장과 변경 알림 | 자동 | 통과(대조 완료, 13절) |
| 06.AC-04 | T-SET-02 `SettingsSearchTests`·`SettingsSupportTests`(탭 순서, 묶음, 앵커 검색) | 자동 | 통과(대조 완료, 13절) |

## 9. 작업 범위와 갈래

**순서**
1. 계약 커밋 — 완료(`7e69891`)
2. 플러그인·HejoCore 커밋 — 완료(`a317ccf`)
3. 앱 공유 기반(이 대화) — 완료(`fa3c3a5`)
4. 화면 3갈래 동시 진행(하위 에이전트) — 셋 모두 완료(`fa3c3a5`)
5. 통합(이 대화)
6. 자체 점검과 앱 커밋(이 대화)
7. 보고: 부분 완료, 다른 모델의 독립 최종 검증 요청(input). 푸시 승인은 검증 뒤에 요청한다.

**갈래 사이 접점(공유 기반에서 고정)**
- `TerminalModel` API(4.2절)
- `ControlRoomPreferences` 키와 기본값
- `SettingsTab.controlRoom`, `SettingsAnchor`(head, headMemoryProfile, headScope, headMemory, hireTemplate, agentHeadManaged, controlRoomBox)
- `SettingsRootView`→`context.controlRoom`·`context.controlRoomBox`: SETTINGS 갈래가 만든 모델을 `SettingsContext`에 둔다.
- 설정 → 터미널의 '관제 기록부 열기' 콜백

**공유 기반과 통합(이 대화만 고친다, `sharedFiles`)**
- `Terminal/Model/TerminalModel.swift`, `Terminal/Logic/ControlRoomPreferences.swift`
- `Terminal/Views/TerminalRootView.swift`, `GatesView.swift`, `CenterView.swift`, `ChatView.swift`
- `Settings/Model/SettingsValues.swift`, `Settings/Logic/SettingsAnchor.swift`, `SettingsSearch.swift`, `Settings/Views/SettingsRootView.swift`
- `Resources/Pet/Office/`
- `Tests/HejoAppTests/Terminal/ControlRoomFlowTests.swift`와 새 통합 시험 `Tests/HejoAppTests/Terminal/ControlRoomLayoutTests.swift`
- `plugin/tests/head/test_head_space.py`
- `docs/ARCHITECTURE.md`, 이 폴더

갈래가 끝나면 그 갈래 파일의 접점 수정(예: `ControlRoomBox.open()`을 `model.openControlRoom()`으로)은 통합 담당이 한다.

| 갈래 | 담당 파일 | 난이도 | 완료 조건 |
| --- | --- | --- | --- |
| OFFICE | `Pet/Office/`, `Terminal/Views/ControlRoom/`, `Tests/HejoAppTests/Pet/OfficeMotionTests.swift`, `OfficeAtlasTests.swift` | 보통 | REQ-TWR-02. 시험 14개 통과(완료) |
| MEMORY | `Terminal/Views/HeadMemory/`, `Tests/HejoAppTests/Terminal/HeadMemoryModelTests.swift` | 어려움 | REQ-TWR-05. `HeadMemoryPanel(terminal:)`, T-MEM-01 통과 |
| SETTINGS | `Settings/Views/ControlRoomTabView.swift`, `Settings/Model/ControlRoomSettingsModel.swift`, `Settings/Views/AgentTabViews.swift`(직원 탭과 `PetTabView`), `Settings/Model/SettingsContext.swift`, `Settings/Model/SettingsStore.swift`, `Settings/Services/SettingsServerAPI.swift`, `App/SettingsAdapters.swift`, `Tests/HejoAppTests/Settings/` | 어려움 | REQ-TWR-06. T-SET-01·02 통과 |

경로는 `apps/macos/HejoApp/Sources/HejoApp/…`(시험은 `apps/macos/HejoApp/…`)의 줄임이다. 상태 블록 `branches`가 전체 경로의 원본이다.

**통합(이 대화)**
1. 갈래 결과를 8절 대응표와 대조하고, 빠진 시험을 더한다.
2. `TerminalModel`에 다음을 더한다.
   - `controlRoomVisible`, `controlRoomClickTarget`(설정 변경 구독에서 다시 읽음)
   - `openControlRoom()`
   - `ControlRoomMenuItem`과 그 처리
   - 머리줄 문구 함수, `RouteRibbon.shows(for:)`
3. `GatesView`의 스크롤 밖 머리 위에 `ControlRoomBox`를 둔다(`model.controlRoomVisible`일 때만). 칸의 누르기와 우클릭은 모델 함수를 부르게 바꾼다.
4. `TerminalRootView`: `model.showingHeadMemory`일 때 `HeadMemoryPanel`을 채팅 영역에 놓는다. 설정의 [관제 기록부 열기] 콜백을 잇는다.
5. `test_head_space.py`를 보강한다(T-SRV-04, 06).
6. ARCHITECTURE 칸 표를 4.1절에 맞춘다. 펫 설정의 쓰기 주체에 설정 화면을 더하고, 페이지 캐시에 관제 기록부를 더한다.

**자체 점검(커밋 전)**
- `swift test`(HejoCore, HejoApp, 따로 쓰는 빌드 폴더)
- `uv run --directory plugin --with pytest python -m pytest -q -p no:cacheprovider tests`
- `python3 -I scripts/check-examples.py`
- `bash scripts/check-private.sh`와 `--self-test`
- 그림 49컷 메타데이터 검사: `sips -g all`, `mdls`로 GPS·제조사·모델·작성자·소유자 칸이 없는지 확인
- M-01 화면 캡처
- 임시 빌드 폴더 정리

**금지 범위(모든 갈래)**
- 담당 파일 밖 수정. 셸로 파일을 고치지 않고 Write/Edit만 쓴다.
- 커밋과 푸시
- `~/.hermes` 접근과 `hermes` 실행
- 새 의존성
- 플러그인·HejoCore·계약 수정(통합의 시험 보강은 예외)
- 기억 본문을 디스크나 로그에 쓰기

## 10. 가정·미확정

- 오류·손 흔들기·점프 그림은 사용자가 나중에 준다. 그때 `OfficeMotion`에 동작을 더한다. 이번 착수 대상이 아니다.
- 관제실 칸 안에 넣을 다른 내용도 사용자가 따로 준다. 이번에는 펫 그림과 상태 표시만 넣는다.
- [사용자 확인, 설치 뒤] 증거 수준 3: 실제 Hermes에서 헤드를 지정하면 관제실이 생기는지, 관제실 대화가 헤드 기억에 들어가는지. 이 환경에서는 만들 수 없다(6절).
- 착수 차단 사항은 없다.

## 11. 사용자 확인

대화에서 확인했다(2026-12-16, `brainstorm.md` 결정 1~9).
- 시안 요청 뒤: "좋다 관제실은 default 에이전트의 프로젝트라고 볼 수 있다. 고정되어있고 삭제가 안된다. 헤드에이전트 전용으로 사용한다 … ui 구현을 진행하자"
- 질문 도구에서 고른 답:
  - 범위: '기록부까지 전부'
  - 없는 동작: '그림을 더 줄 예정'
  - 칸 높이: '138 위쪽만 자름 확정'
  - 관제실 대화의 기억: '넣음'
  - 펫 신호: '기존 펫과 똑같이'
- 마지막 지시: "나 이제 자러갈테니 마지막까지 구현하도록해"

호스트 승인 범위 문구는 '시안'이지만, 위 지시로 구현까지 위임받았다. 계약 V7.6 변경도 이 지시 아래에서 `contract:` 커밋으로 나눴다. 사용자가 다시 확인할 수 있게 보고에 적는다.

[인계 전 점검]
- base_commit과 현재 코드: `a317ccf` 위에 미커밋 앱 변경이 있다(공유 기반, OFFICE 결과, 진행 중인 MEMORY·SETTINGS).
- G1 요구: 2절. G2 설계·경로 판정: 4·5·7절. G3 시험 대응: 8절. G4 위험·롤백·인계: 6·9·10절.

## 12. 구현 중 정한 것(설계와의 차이)

- **관제 기록부 상태 거르기는 두 칸이다.** 계약 `status`가 `current`/`all`만 받으므로 '현재 항목'과 '보관·대체 포함' 두 칸으로 두었다(시안의 네 칸 대신). 각 항목의 상태는 목록 줄에 보인다.
- **기록부의 종류별 수와 '게이트' 거르기.**
  - 종류별 수는 종류마다 `limit 1`로 물어 `total`만 읽는다.
  - 시안의 '게이트' 거르기는 계약에 해당 질의가 없어 넣지 않았다.
- **정리 시간 실행 기록.** 서버마다 앱 메모리에만 둔다(실행 id·시각·바뀐 수, 본문 없음). 되돌리기는 이 기록에 있는 실행만 보낸다.
- **관제실 칸의 그림 읽기.** 처음에는 49컷의 머리 정보만 읽고(약 0.03초), 각 컷은 처음 그릴 때 푼다. 한꺼번에 풀면 주 스레드가 약 0.4초 멈췄기 때문이다.
- **칸 우클릭의 '칸 화면 설정…'.** 설정 > 펫을 열고 `.controlRoomBox` 앵커로 이동한다. 이를 위해 `TerminalNavigation.openSettings`에 `target` 인자(기본 `nil`)를 더했다.
- **계획 파일 목록 밖에서 통합 담당이 고친 파일.**
  - `Terminal/Window/TerminalWindowController.swift`: 설정의 '관제 기록부 열기' 콜백 연결(한 줄)
  - `Terminal/Model/TerminalNavigation.swift`: 위 `target` 인자
  - `Tests/HejoAppTests/Terminal/ProjectPinsTests.swift`: 머리줄 게이트 표시가 `gateLabel`을 쓰게 되어 소스 검사 문자열 하나를 바꿈. 의미는 같다(관제실이 아니면 `gatePosition` 순번이고, `ControlRoomFlowTests`가 G1을 확인한다).
- **SETTINGS 갈래가 공유 파일 `SettingsRootView.swift`를 고쳤다.** 펫·직원 탭에 모델을 넘기는 두 줄이다. 통합 검토에서 그대로 받아들였다.
- **SETTINGS 갈래의 규칙 위반 하나.** 자기가 새로 만든 시험 파일 안에서 구조체 하나를 셸(python)로 옮겼다. 결과는 통합에서 검토했고 전체 시험이 통과했다.
- **수동 확인 M-01의 방법.** 실제 앱 스모크(`scripts/ui-smoke`)는 임시 Hermes 대시보드를 띄우므로 쓰지 않았다. 대신 가짜 서버로 GATES 열(216×최소 높이)을 창에 그려 PNG로 떠서 눈으로 확인했다(지정·미지정·밝은 화면 3장, 증거 수준 2). 캡처에 쓴 임시 시험 파일은 지웠다.

## 13. 구현 결과와 남은 한계

**8절 대응표 상태(자체 점검)**
- 서버
  - T-SRV-04: 9개 경로 거절 보강, 통과
  - T-SRV-06: `project_id` 경로와 `topic_id` 경로 모두, 대상이 직원과 헤드인 경우 각각 거절. 주제·메시지 수 불변. 통과
- 앱
  - T-APP-01(자르기 배치, 칸 높이 138), T-APP-07(최소 높이 배치), T-MEM-02: `ControlRoomLayoutTests.swift`, 통과
  - T-APP-03·04·05·09·11: `ControlRoomFlowTests.swift`, 통과
- MEMORY·SETTINGS 갈래 시험의 기대값 대조(T-MEM-01 19개, T-SET-01 13개)
  - 오류 코드(`memory_not_found`, `invalid_memory`, `request_conflict`, `head_not_assigned`, `consolidation_not_found`, `revision_conflict`, `role_conflict`, `head_scope_conflict`, `profile_not_found`)는 모두 계약 12절과 V7.5 경로 문구에 있는 값이다.
  - HTTP 상태를 오류로 바꾸는 규칙(409 → `conflict(.other)`, 모르는 404·422 → `http(status:)`)은 HejoCore `HejoError`의 실제 매핑과 같다.
  - 질의·본문 값(`status` current/all, 다시 만들기 범위 all/topic/outdated, `dry_run`)도 계약 6절과 같다.
  - 실제 전송 모양은 HejoCore `ContractExampleTests`가 `docs/api-examples/head-*`로 확인한다.
- REQ-TWR-05 AC-04 '확인 취소면 요청 0'은 화면 코드에서 확인했다(`HeadMemoryPanel`의 지우기·되돌리기 확인창에서 '취소'는 아무것도 하지 않음, 증거 수준 1).

**남은 한계**
- 독립 최종 검증이 아직 없다(고위험). 결과는 부분 완료다.
- 실제 Hermes 실행(수준 3)은 하지 않았다. `scripts/hermes/check-compat.sh`는 '업데이트 전 호환 검사' 전용 예외라 쓰지 않았다. 독립 검증 담당이 사용자 승인을 받아 임시 HOME과 가짜 모델 서버로 돌리는 선택지가 있다.
- [해결 2026-12-16, 사용자 요청] 다시 만들기의 `request_id`를 '결과를 모르는 실패' 뒤에 다시 쓴다(`Terminal/Logic/HeadRebuildRequests.swift`, 관제 기록부와 설정 > 관제실 둘 다).
  - 결과를 모르는 실패(연결 끊김, 서버 쪽 5xx 계열)였으면 같은 범위로 다시 누를 때 같은 번호를 보낸다. 서버가 같은 작업을 돌려준다(계약 6절).
  - 성공이나 서버의 분명한 거절(409·404 등) 뒤에는 번호를 버린다. 범위(전체·구버전·주제별)마다 따로 든다.
  - 시험: `HeadMemoryModelTests.rebuildRetryAfterUnknownOutcomeReusesRequestID`, `ControlRoomSettingsTests.rebuildRetryAfterUnknownOutcomeReusesRequestID`
  - 번호는 앱 메모리에만 있다. 앱을 다시 켜면 새 번호가 된다.
- 손 흔들기·오류·점프 그림은 사용자가 그림을 준 뒤 더한다.

## 14. 독립 최종 검증(2026-12-16)

구현에 참여하지 않은 다른 모델(Fable)이 `e27e250..a5d1961`을 검증했다. 판정은 **조건부 통과**였고, 주요 3건과 경미 6건을 지적했다. 차단급(확인 없는 삭제, 관제실 중복, 개인정보 유출)은 없었다. 검증자가 직접 돌린 전체 검사는 모두 통과했다(플러그인 2623, HejoCore 263, HejoApp 1465, 예시 329, 개인정보 검사).

| ID | 지적 | 처분 |
| --- | --- | --- |
| 주요 1 | 관제실 폴더를 못 만들면 `GET`·`PUT /head`가 500이고, PUT은 지정을 이미 저장한 뒤 실패한다 | 수정. `HeadDesk._sync_space`가 관제실 실패를 기록만 하고 있는 관제실 id(없으면 `null`)로 답한다. 시험 `test_space_failure_does_not_block_the_head`(고치기 전 코드에서 실패 확인) |
| 주요 2 | `GET /head`가 Hermes를 기다리는 사이 헤드가 바뀌면 옛 헤드로 관제실 구성원을 덮어쓴다 | 수정. 기다린 뒤 지정을 다시 읽어 그 값으로 한 번에 맞춘다. 해제 상태의 GET도 구성원을 비워 맞춘다. 시험 `test_get_waiting_on_hermes_does_not_restore_a_cleared_head`(고치기 전 코드에서 실패 확인) |
| 주요 3 | 헤드를 해제한 뒤에도 우클릭·환승 띠로 관제실 대화가 열린다(REQ-TWR-03 AC-03) | 수정. `enterHead`가 `head.isAssigned`를 확인하고, 아니면 관제실 설정을 연다. 시험 `clearedHeadWithLeftoverSpaceDoesNotEnter`(해제됐지만 관제실은 있는 장면) |
| 경미 1 | '내 답 필요' 이동 때 기록부가 계속 덮고 있다 | 수정. `jumpToNextAttention`이 기록부를 닫는다(`CardHoldingFlowTests`에 단정 추가) |
| 경미 2 | 기록부를 닫았다 열면 결과를 모르는 번호가 사라진다 | 수정. 번호를 실행 기록과 같은 서버별 기록(`HeadConsolidationLog`)에 둔다. 시험 `unknownRebuildSurvivesReopeningThePanel` |
| 경미 3 | 기록부의 '전체 다시 만들기'는 확인 없이 보낸다 | 유지. 요구(REQ-TWR-05 AC-04)는 지우기·되돌리기만 확인을 요구한다. 다시 만들기는 사용자 확인 항목을 남기는 비파괴 작업이다 |
| 경미 4 | '확인 취소면 요청 0'에 자동 시험이 없다 | 유지(증거 수준 1, 13절에 적음). SwiftUI `.alert` 버튼은 창 없는 시험으로 누를 수 없다 |
| 경미 5 | 앱과 플러그인을 끝에서 끝까지 잇는 시험이 없다 | 유지. 전송 모양은 HejoCore 계약 예시 시험이 확인한다. 끝에서 끝까지(수준 3)는 설치 뒤 사용자 확인 항목이다 |
| 경미 6 | handoff 0·8·9절이 낡았다 | 수정(이번 개정) |

남은 것: 수정분은 같은 검증자가 다시 확인한다(재검증 결과는 보고에 적는다). 실제 Hermes 확인(수준 3)은 설치 뒤로 남는다. `check-private.sh --history`는 푸시 전에 이 대화가 돌려 통과했다.

## 15. 사용자 결정 반영(2026-12-16, 재검증 뒤)

재검증의 경미 지적 세 가지에 사용자가 정한 결정이다.

1. **관제실은 작업 폴더가 필요 없다**(사용자: "관제실은 폴더를 추가할 필요도 없다").
   - 계약 V7.6을 보완했다(`contract:` 커밋 `9c75525`). 관제실의 `workspace_path`는 `""`이다. 디스크 폴더를 만들지 않고, Hermes 프로젝트로 등록하지 않으며, 세션은 `cwd=None`으로 연다. 시작 때 빈 폴더 채우기(`workspace.ensure_all`)에서도 빠진다.
   - 이것으로 '폴더를 만들 수 없을 때 `project_id`가 비는' 상황의 원인이 사라졌다. 남은 `null`은 헤드를 한 번도 지정하지 않았거나, 드문 저장소 오류일 때뿐이다.
   - 관제실을 맞추다 생긴 예외는 헤드 응답을 막지 않고, 경고 로그(`exc_info`)로만 남긴다.
   - 시험: `test_space_is_created_…`(폴더 없음, 시작 채우기에서 빠짐), `test_space_failure_does_not_block_the_head`(`head_space.sync`에 오류 주입), `test_contract_examples`(예시 `projects-get-head`의 `workspace_path: ""`).
2. **헤드 해제 뒤 지난 관제실 대화는 읽기 전용으로 연다**(사용자 선택 '읽기 전용으로 열기').
   - `TerminalModel.isHeadSpaceReadOnly`가 켜지면 입력창·질문창 보내기, 첨부, `+ New Topic`을 막고 입력창에 안내와 [관제실 설정]을 보인다.
   - 칸 누르기는 헤드가 없으면 관제실 설정으로 간다(그대로).
   - 시험: `ControlRoomFlowTests.clearedHeadOpensLeftoverSpaceReadOnly`
3. **'내 답 필요' 예외는 그대로 둔다**(사용자: "너의 추천대로").
   - 헤드를 해제한 뒤에도 관제실 주제에 남은 허락·질문은 '내 답 필요' 이동으로 열린다. 대기 건은 답해야 끝나기 때문이다.
   - 이렇게 열린 관제실도 위 2번에 따라 읽기 전용이므로 새 글은 보내지 않는다. 허락·질문 카드의 답은 일반 경로(`/pending`)로 처리된다.
   - 주제 시작 뒤 이동도 같은 이유로 `enterHead`를 거치지 않는다. 관제실의 새 주제는 읽기 전용이면 막혀 있으므로 이 경로는 헤드가 있을 때만 생긴다.
