# [설계 인계: devroom-lead-pin-archive / 개발실 주제=작업 공간·세션 탭 · 보관 · 팀장 고정 · 개발 시작 버튼]

## 0. 기준

- base_commit: 계획 때 `304531f0fcc70d667bb7397b8e973438aa96fd47`, 구현 시작 때 `e637af6c686fadc56214f1ebd14977128bccda1b`(그 사이 두 커밋은 게이트웨이 재연결·게시 스크립트·입력창 안내로 이 설계의 전제를 바꾸지 않는다. 브랜치 `hejo/v1`), 작업 ID `88cfb1ba-40c7-4a83-8ddf-ab230b193292`
- 작성일 2026-12-15, **v5**. v4(세션 단위 보관, 3차 검증 승인) 뒤 사용자가 구조를 바꿨다: "주제 = Paseo 작업 공간, 채팅 칸 탭 = 그 안의 세션", 이번 작업에 합친다. v4의 보관 확인·재전송·시험 규칙은 그대로 이어받고 보관 단위와 탭을 더했다. 검증 이력은 `plan-review.md`.
- 위험도: **고위험**(저장 구조 변경, 조회와 명령의 동시 쓰기, 외부 Paseo 작업 공간·세션의 생성·중단·보관). 6절.
- 이 문서가 spec·design·tasks를 겸한다(공통 6.4). 고위험 항목은 줄이지 않았다.

## 1. 공식 문서

- 계약 원본: `docs/api-contract.md` 6절 "개발 작업"·"개발 준비 상태와 대화 모드"·"Paseo 개발 흐름"·"개발팀장과 외주", 1.9.1절, `docs/api-examples/plugin/studio-jobs-*.json`
- 서버: `plugin/hejo_app/studio/development/jobs.py`(`_live`·`_render`·`_absorb`·`_replay`·`_mutate`·`_cmd_list`·`_cmd_status`·`_cmd_message`·`_cmd_lead_set`), `policy.py`, `paseo/connector.py`(`ensure_native_session`·`_create_once`·`snapshot`·`timeline`·`pending_questions`), `devroom/__init__.py`
- 앱: `apps/macos/HejoApp/Sources/HejoApp/Studio/Workspace/`, `Studio/Assignment/StudioAssignment.swift`, `Studio/Shared/DevelopmentContracts.swift`, `Studio/Workflow/StudioFlowStartView.swift`, `Terminal/Views/TopicWorkspaceContracts.swift`, `Terminal/Logic/TopicLayout.swift`, `Terminal/Views/TopicWorkspace/`

## 2. 요구와 수락 기준

현황 [확인, base_commit]:

- 새 개발 주제는 대상 폴더의 Paseo 작업 공간을 열고(`open_project_request`, 같은 폴더는 같은 작업 공간) 그 안에 세션 하나를 만든다. 그래서 같은 대상의 주제들이 Paseo에서는 한 작업 공간의 탭들로 섞이고, 그 작업 공간에 생긴 다른 세션(계획 검증, 구현 담당)은 HEJO에서 보이지 않는다.
- 개발 담당 메뉴는 모든 직원을 고르게 하고 첫 배정은 관리 화면에서 고른 직원이다. 팀장 지정(`lead_set`)은 서버가 교체까지 지원하지만 앱은 팀장이 없을 때의 안내 줄에서만 부른다. 입력창 위 버튼은 "완료 처리/다시 열기"뿐이고 목록 탭은 3개다(금융·일반 채팅과 공용). 서버의 `_live`는 완료·취소·일시정지 작업의 세션을 조회하지 않고 `_cmd_list`는 `_absorb`를 `_live`보다 먼저 부른다.
- 개발 시작 버튼: 계약 12 시작 화면이 이전 카드용 판정값 `flow.start.wait`로 버튼을 끈다. 개발 흐름 플러그인은 방식 결정 전에는 항상 "구현이 이미 시작됐습니다"를 내고, 플러그인 자신의 시작 화면은 이 값을 보지 않는다(플러그인 `shared/executor-picker.ts`·`shared/capabilities.ts`·`client/development-start-12.tsx`).
- Paseo 0.21.1 [확인, 앱 번들의 데몬·프로토콜 코드, 10절].

사용자 결정(2026-12-15): ① 팀장 고정은 "기본 담당이 팀장 + 팀장 교체" 둘 다 ② 완료 처리 버튼은 남기고 보관 처리를 따로 더한다 ③ 보관은 Paseo에서도 실제로 보관하고 양쪽이 서로 따라간다 ④ 개발 시작이 안 눌리는 문제를 고친다 ⑤ 주제 = Paseo 작업 공간, 채팅 칸 위 탭 = 그 작업 공간의 세션, 보관은 주제(작업 공간) 단위 ⑥ ⑤를 이번 작업에 합친다.

용어: **소유 작업 공간**은 이 변경 뒤 서버가 그 주제를 위해 새로 만든 Paseo 작업 공간이다. **이전 주제**는 이 변경 전에 만든 주제로, 다른 주제와 작업 공간을 함께 쓰므로 소유 작업 공간이 없다.

- **REQ-1 팀장 기본 담당.**
  - AC-1.1: 앱 실행 뒤 개발실 첫 배정과 서버 전환 뒤 첫 배정은, 그 서버에 팀장이 있고 직원 목록에 있으면 팀장이다.
  - AC-1.2: 팀장이 없거나 팀장 조회가 실패하거나 이전 서버면 지금 규칙(관리 화면에서 고른 직원)대로다. 팀장 조회가 끝나기 전에는 다른 직원으로 먼저 배정하지 않는다.
  - AC-1.3: 사용자가 메뉴에서 다른 직원을 고르면 그 앱 실행·그 서버 동안 유지된다.
  - AC-1.4: 담당이 팀장이면 이름 옆에 고정 표시(`studio.developer.pinned`)가 보이고 아니면 없다. 메뉴의 팀장 항목 글자에는 " · 고정"이 붙는다.
- **REQ-2 팀장 교체.**
  - AC-2.1: 담당 메뉴에 "개발팀장으로 고정" 하위 메뉴가 있고 직원을 고르면 확인 알림 뒤 `lead_set`을 보낸다. 지금 팀장에는 선택 표시가 있다. 팀장이 없을 때도 같은 메뉴로 지정한다.
  - AC-2.2: 성공하면 고정 표시가 새 팀장으로 옮겨 가고 담당도 새 팀장으로 바뀐다(보내지 않은 글이 있으면 기존 확인을 거친다).
  - AC-2.3(실패): `lead_set`이 실패하면 팀장·담당은 그대로이고 오류 문구가 보인다. 요청 중에는 메뉴 항목이 꺼진다.
- **REQ-3 보관 처리.**
  - AC-3.1: "완료 처리/다시 열기" 옆에 "보관 처리"가 있다. 누르면 `archive`를 보내고, 성공하면 그 주제는 선택이 풀리고 보관 탭에만 보인다.
  - AC-3.2(보관 단위): 소유 작업 공간이 있는 주제는 서버가 Paseo에 작업 공간 보관 요청 한 번을 보낸다(그 안의 모든 세션이 멈추고 보관된다). 이전 주제는 그 주제의 세션 하나만 보관한다(같은 작업 공간의 다른 주제는 건드리지 않는다). 세션이 없는 주제(대화 모드, 발주 전 팀장 대화)는 진행 중인 답을 멈추고 HEJO 표시만 바꾼다.
  - AC-3.3: 진행 중(busy)이거나 탭 중 하나라도 실행 중이면 "진행 중인 작업을 멈추고 보관할까요?" 확인을 거친다. 취소하면 아무것도 보내지 않는다.
  - AC-3.4: 보관된 주제는 버튼이 "보관 해제"이고 입력·완료 처리·다시 열기·푸시·재개·새 탭이 꺼지며 "보관된 작업이에요. 보관 해제하면 이어서 할 수 있어요."를 보인다. `unarchive` 성공 뒤 보관 전 state(완료였으면 완료)로 돌아간다.
  - AC-3.5(양방향): Paseo 앱에서 보관한 작업 공간(이전 주제는 세션)의 주제는 다음 목록·상태 조회에서 `archived: true`가 되고, Paseo에서 보관이 풀리면 false가 된다. 완료·취소·일시정지 주제도 같다. 읽지 못했거나 대상이 없어졌으면 저장값을 유지한다.
  - AC-3.6(실패·재시도): Paseo에 닿지 못하면 `503 studio_unavailable`이고 `archived`·`revision`은 그대로다. 같은 `request_id` 재전송은 같은 결과다. Paseo는 성공했는데 서버 기록이 실패한 뒤에도, 보관 확인이 먼저 값을 맞춘 뒤에도, 같은 요청의 재전송은 성공하고 revision은 한 번만 오른다(4.2).
  - AC-3.7: 보관된 주제의 capabilities는 `status`, `unarchive`뿐이고 그 밖의 명령은 409, `attention`은 null이다. 서버 주기 처리와 팀장 도구는 보관된 주제에 작용하지 않는다. Paseo에서 먼저 보관된 주제도 바깥 푸시 반영보다 보관 확인이 먼저다.
  - AC-3.8(버튼 안내 우선순위): 위에서부터 먼저 맞는 것 하나. ① 요청 처리 중: 꺼짐 ② `archived` true: "보관 해제"(`unarchive`가 있으면 켜짐) ③ 응답에 `archived` 필드 없음(이전 서버): 꺼짐과 "서버 플러그인을 업데이트하면 보관할 수 있어요" ④ capabilities가 비었거나 `recheck`가 있음: 꺼짐과 "푸시 결과를 확인한 뒤 보관할 수 있어요" ⑤ `archive` 있음: 켜짐 ⑥ 그 밖: 꺼짐과 "지금 상태에서는 보관할 수 없어요".
  - AC-3.9: 푸시 실행 중이거나 결과 확인 중(`push_state` unknown)인 주제는 capabilities에 `archive`가 없고 보내면 409다.
  - AC-3.10(기존 DB): 새 열이 없는 기존 DB를 열면 열이 더해지고 기존 행은 모두 `archived: false`, 소유 작업 공간 없음이며 다른 값은 그대로다.
  - AC-3.11(폴더 안전): 보관은 대상 폴더(작업 사본)를 지우지 않는다. 서버는 보관 요청에 강제 옵션을 넣지 않고, 작업 공간 종류가 Paseo 소유 임시 폴더(worktree)면 보관을 보내지 않고 409로 거절한다.
- **REQ-4 목록 탭.**
  - AC-4.1: 개발실 목록 탭은 전체/진행/완료/보관 4개다. 전체는 보관을 뺀 전부, 진행은 완료도 보관도 아닌 것, 완료는 완료이면서 보관이 아닌 것, 보관은 보관된 것. 개수도 같은 기준.
  - AC-4.2: 금융·일반 채팅 목록은 탭 3개와 표기("진행 중")가 그대로다.
  - AC-4.3: 보관된 주제 카드의 상태 글자와 접근성 이름은 "보관"이고, busy여도 맥박이 없다.
- **REQ-5 개발 시작 버튼.**
  - AC-5.1: 계약 12 시작 화면은 앞 상자를 모두 골랐으면 `flow.start.wait` 값과 무관하게 "개발 시작"이 켜지고, 누르면 `begin_development`를 한 번 보낸다.
  - AC-5.2: 이 화면에는 "기다리는 중: …" 줄을 보이지 않는다.
  - AC-5.3(거절): 플러그인이 거절하면(result.ok false) 사유가 보이고 다시 누를 수 있다.
  - AC-5.4: 이전 카드(구현 담당 선택, 계약 7~11)는 지금처럼 `start.wait`로 막는다.
- **REQ-6 주제 = 작업 공간.**
  - AC-6.1: 준비된 서버에서 새 개발 주제(팀장 주제는 발주 때)를 만들면 서버가 대상 폴더를 가리키는 새 Paseo 작업 공간과 그 안의 첫 세션을 요청 한 번으로 만들고 첫 요청을 함께 보낸다. 같은 대상의 다른 주제와 작업 공간을 함께 쓰지 않는다. 작업 공간 제목은 주제 제목이다.
  - AC-6.2(멱등): 같은 `request_id`는 작업 공간 하나·세션 하나·첫 요청 한 번이다. 만든 뒤 서버 기록 전에 실패해도 재전송이 같은 작업 공간·세션을 찾아 잇는다.
  - AC-6.3: 이전 주제는 그대로 동작한다(세션·흐름·푸시 불변). 소유 작업 공간이 없으므로 탭은 자기 세션 하나, 새 탭은 만들 수 없다.
  - AC-6.4(실패): 작업 공간 생성이 거절·불명이면 기존 세션 생성 실패와 같은 오류 규칙(503, 결과 불명은 같은 본문 재시도만)이고 주제에 세션이 연결되지 않는다.
- **REQ-7 세션 탭.**
  - AC-7.1: job의 `tabs`는 그 주제의 세션 목록이다. 소유 작업 공간이 있으면 그 작업 공간의 보관되지 않은 세션 전부(하위 에이전트 제외, 만든 순서, 20개까지), 이전 주제는 자기 세션 하나, 세션이 없으면 빈 목록. 첫 세션은 `main: true`다.
  - AC-7.2: 채팅 칸 머리말 아래 탭 줄이 `tabs`를 제목·상태 점·결정 대기 표시와 함께 보인다. 탭이 하나뿐이고 새 탭을 만들 수 없으면 탭 줄을 보이지 않는다. 주제를 처음 고르면 주 탭이 선택되고, 그 뒤에는 그 주제에서 마지막에 고른 탭이 선택된다(Paseo와 같다. 고른 탭이 사라졌으면 주 탭).
  - AC-7.3: 다른 탭을 고르면 그 세션의 진행 기록(메시지 전문·도구 호출)을 보이고 3초 주기로 따라간다. 흐름 카드·흐름 머리말·푸시·변경 요약은 주 탭에만 있다.
  - AC-7.4: 다른 탭에서도 글을 보내고, 그 세션이 기다리는 질문·권한 요청에 답하고, 실행을 멈출 수 있다. 모델·추론·권한 칩은 고르지 않는다(그 세션 설정 그대로).
  - AC-7.5: 어느 탭이든 질문·권한 요청이 기다리면 그 탭에 표시가 붙고 job `attention`은 `question`이다(다른 결정이 먼저면 기존 우선순위대로).
  - AC-7.6(새 탭): 소유 작업 공간이 있고 보관·종료되지 않은 주제는 탭 줄의 "+"로 첫 글을 적어 그 작업 공간에 새 세션을 만든다(`tab_create`). 같은 `request_id`는 세션 하나다. 그 밖의 주제에서는 "+"가 없다.
  - AC-7.7(검증): 요청의 `tab`이 그 주제의 현재 `tabs`에 없으면 404이고 아무 세션에도 보내지 않는다. 다른 주제·다른 작업 공간의 세션 id는 받지 않는다.
  - AC-7.8(이전 서버): 응답에 `tabs`가 없으면 탭 줄 없이 지금처럼 동작한다.
  - AC-7.9(팀장 주제): 첫 탭은 "팀장"(지금의 합친 기록과 받는 쪽 칩 그대로)이고, 발주 뒤에는 작업 공간의 세션들이 뒤 탭으로 붙는다.

## 3. 반드시 유지할 기존 계약

- 기존 명령의 요청·응답·오류, 기존 job 필드(`session`은 주 세션 그대로), 기존 `capabilities` 순서(새 이름은 맨 뒤).
- 개발 흐름(`flow`·`flow` 명령·`flow_options`)은 주 세션에만 걸린다. 세션 설정에 도구 제한·추가 도구·시스템 지시를 넣지 않는다.
- 팀장은 결정을 대신하지 않는다. 보관·보관 해제·새 탭도 사용자만 한다. `hejo_devroom`에 op를 더하지 않는다.
- 응답에 경로·저장소 주소·인증 정보를 싣지 않는다(작업 공간 id는 서버 안에만 두고 응답에 싣지 않는다). Hermes 본체와 확정 시안은 고치지 않는다.
- 기존 DB의 행과 값(AC-3.10), 이전 주제의 동작(AC-6.3).

## 4. 변경 후 책임과 흐름

주제(job)는 Paseo 작업 공간 하나를 소유하고, 그 작업 공간의 세션 목록이 탭이다. 주 세션(`job.session`)이 개발 흐름의 계획 대화다. 보관 여부의 원본은 소유 작업 공간이 있으면 그 작업 공간, 이전 주제는 세션, 세션이 없으면 `studio_jobs.archived` 열이다. 서버는 주제에 손대기 전에 Paseo에서 읽은 값으로 열을 맞추고, 앱은 `job.archived`·`job.tabs`만 보고 그린다.

검토한 대안:

- (가) 주제=세션 유지, 탭은 읽기 전용으로만: 변경은 작지만 주제끼리 한 작업 공간에 섞이는 문제와 보관 단위 불일치가 남는다. 사용자 결정 ⑤와 다르다. 기각.
- (나) 이전 주제도 새 작업 공간으로 옮김: Paseo에 세션을 다른 작업 공간으로 옮기는 요청을 확인하지 못했고 진행 중 흐름을 깨뜨릴 수 있다. 기각. 이전 주제는 세션 단위로 남긴다.
- (다, 채택) 새 주제만 소유 작업 공간, 이전 주제는 종전 동작 + 세션 단위 보관. 두 보관 경로는 연결부 한 곳에서 대상 종류로만 갈린다.
- 보관 표현: `state`에 값을 더하지 않고 따로 두는 불리언(해제 때 완료 여부를 잃지 않는다).

### 4.1 계약 변경(고정, `contract:` 커밋)

6절 "개발 작업":

- 명령 목록에 `archive`, `unarchive`, `tab_create`, `tab_stop`을 더한다.
- job에 `archived`(불리언)와 `tabs`(목록)를 더한다. 값이 없는 이전 응답은 각각 false·탭 없음으로 읽는다. list는 보관된 주제도 돌려준다.
- `tabs` 항목: `id`(세션 식별자), `title`(200자까지), `main`(불리언, 주 세션), `state`(queued, running, waiting, failed, unknown), `pending`(그 세션이 기다리는 질문·권한 요청 수). 소유 작업 공간의 보관되지 않은 세션(하위 에이전트 제외)을 만든 순서로 20개까지 싣고 주 세션이 항상 포함된다. 이전 주제는 자기 세션 하나, 세션이 없거나 chat이면 빈 목록, 보관된 주제는 빈 목록이다. 읽지 못하면 주 세션 하나만 싣는다. 팀장 주제의 팀장 대화는 `tabs`에 없다(앱이 첫 탭으로 그린다).
- 선택 필드 `tab`: `status`, `message`, `question`에 줄 수 있다. 값은 그 주제의 현재 `tabs` 중 하나의 `id`여야 하고 아니면 404다. 없으면 주 세션(기존 동작)이다.
  - `status` + `tab`: 응답에 `tab`(조회한 탭 id)과 `tab_questions`(그 세션의 대기 요청, `questions`와 같은 항목 모양)를 더하고, `timeline`은 그 세션의 기록이다(주 세션과 같은 항목 모양, seq는 그 탭 안에서 조회 사이에 안정). `job`은 평소와 같다. 주 세션이 아니면 `changes`는 비고 card 항목은 만들지 않는다. `tab` 없는 조회에는 두 필드가 없다.
  - `message` + `tab`(주 세션 아님): text만 받는다. `model`·`reasoning`·`access`·`to`에 null이 아닌 값이 있으면 422. 그 세션에 보낸다. 주제가 일시정지·종료·보관이면 409.
  - `question` + `tab`: 그 세션의 대기 요청에 답한다.
- `tab_create`(request_id, job_id, revision, prompt, 선택 title·model·reasoning): 소유 작업 공간에 새 세션을 만들고 prompt를 첫 요청으로 보낸다. job과 `tab`(새 탭 id)을 돌려준다. 같은 `request_id`는 세션 하나·첫 요청 한 번. 소유 작업 공간이 없거나 주제가 종료·보관·푸시 확인 중이면 capabilities에 없고 409. 탭이 20개면 409.
- `tab_stop`(request_id, job_id, revision, tab): 그 세션의 실행을 멈춘다. 주제 state는 바꾸지 않는다. 주 세션에는 쓸 수 없다(422, 주 세션은 기존 `pause`).
- `questions`(job)는 주 세션의 대기 요청 그대로다. `attention`의 question은 어느 탭이든 `pending`이 1 이상이면 선다(우선순위는 기존 그대로).
- "Paseo 개발 흐름" 문단의 생성 설명을 바꾼다: paseo 작업의 create는 대상 정책의 작업 사본 폴더를 가리키는 **새** Paseo 작업 공간(제목은 작업 제목)을 만들고 그 안에 개발 세션을 만들면서 첫 요청을 함께 보낸다. 작업마다 작업 공간이 따로다. 이 계약 전에 만든 작업은 같은 폴더의 작업 공간을 함께 쓴 그대로 남는다. 같은 request_id는 작업 공간 하나·세션 하나·첫 요청 한 번.
- `archive`·`unarchive`(request_id, job_id, revision → job, 성공하면 revision+1):
  - `archive`: 보관되지 않은 주제에 쓴다. 푸시 실행·결과 확인 중에는 capabilities에 없다. 소유 작업 공간이 있으면 그 작업 공간을 보관한다(Paseo가 그 안의 세션을 모두 멈추고 보관하며 Paseo 앱에서도 보관됨으로 보인다. 작업 사본 폴더는 지우지 않는다). 이전 주제는 자기 세션만 보관한다. 세션이 없으면 진행 중인 답을 멈추고 표시만 바꾼다. 저장된 state는 바꾸지 않는다.
  - 보관된 주제: capabilities는 `status`, `unarchive`뿐, attention null, busy false, flow null, questions·tabs 빈 목록. state는 완료·취소·일시정지면 그대로, 그 밖에는 `waiting`. 보관되지 않은 주제는 기존 capabilities 뒤에 `archive`(가능할 때), `tab_create`(가능할 때), 그리고 탭이 둘 이상이면 `tab_stop`이 이 순서로 붙는다(chat capabilities 나열에도 `archive` 규칙을 적는다).
  - `unarchive`: 소유 작업 공간은 보관 취소로 작업 공간과 그때 함께 보관된 세션을 되살린다. 이전 주제는 세션의 보관을 풀고 다시 불러온다. 세션이 없으면 표시만 바꾼다.
  - 양방향: 서버는 목록·상태 조회와 주기 처리에서 주제에 손대기 전에 Paseo의 보관 여부를 읽고 저장값과 다르면 맞춘다(revision은 올리지 않는다). 대상이 없어졌거나 읽지 못하면 유지한다.
  - 오류: Paseo 불가 503 `studio_unavailable`(변경 없음), 오래된 revision·이미 그 상태·허용되지 않는 상태 409, 같은 `request_id` 다른 본문 409. 끝나지 않은 같은 요청의 재전송은 이미 목표 상태여도 성공한다.

1.9.1절: 보관된 lead 작업에는 `hejo_devroom`이 작용하지 않는다는 한 문장. `order`가 만드는 세션도 새 작업 공간에 만든다는 한 문장.

예시: `studio-jobs-post-archive.json`, `-unarchive.json`, `-tab-create.json`, `-tab-stop.json`, `-status-tab.json`, 보관된 작업에 message 409, 없는 tab 404. 기존 job 예시 전부에 `archived`·`tabs`와 새 capabilities를 반영한다. 14절 목록과 4절 경로 표의 예시 칸을 맞춘다.

### 4.2 서버

저장: `studio_jobs`에 `archived INTEGER NOT NULL DEFAULT 0`, `workspace TEXT`(소유 작업 공간 id, 이전 주제는 NULL), `tabmaps TEXT NOT NULL DEFAULT '{}'`(주 세션이 아닌 탭의 순번표)을 기존 `_COLUMNS` 방식으로 더한다. 기존 행·열은 건드리지 않고, 이전 코드는 새 열을 읽지 않는다.

연결부(`connector.py`, 고정 모양). 보관 대상은 `("workspace", id)` 또는 `("session", id)` 두 가지다.

- `ensure_workspace_session(request_id, *, cwd, title, model, reasoning, prompt, message_id) -> {"workspace": str, "session": str, "created": bool}`: 같은 키의 생성 기록을 먼저 조회하고(`creation.subscribe.request` kind workspace), 없으면 `workspace.create.request`(source `{kind: "directory", path: cwd}`, title, idempotencyKey, agent에 세션 설정·첫 요청·메시지 id)를 한 번 보낸다. 세션 설정은 기존 `ensure_native_session`과 같다(도구 제한 등 없음). 실패 코드는 기존 `_create_once`와 같은 분류(rejected, pending, outcome_unknown, conflict, not_found)다. 응답에 작업 공간과 세션 id가 둘 다 없으면 outcome_unknown이다.
- `ensure_tab(request_id, *, workspace, cwd, title, model, reasoning, prompt, message_id) -> {"session": str, "created": bool}`: 기존 `_create_once`(agent 생성)를 그 작업 공간 id로 부른다.
- `tabs(workspace) -> list[dict] | None`: `fetch_agents_request`(filter workspaceId, excludeSubagents)로 보관되지 않은 세션을 읽어 `{id, title, state, pending, created_at}`으로 돌려준다. 읽기 실패는 `None`.
- `archive(target) -> None`, `unarchive(target) -> None`: 먼저 `archived_of`로 조회해 이미 목표 상태면 아무것도 보내지 않는다. workspace 보관은 `archive_workspace_request {workspaceId}`(force 없음), 응답의 `error`가 있거나 `canceled`면 `PaseoUnavailable`. 보내기 전에 작업 공간 종류가 `worktree`면 `PaseoUnavailable(code="refused")`. workspace 해제는 `workspace.archive.undo.request`(`accepted` false면 실패). session 보관은 `archive_agent_request` → `agent_archived`, session 해제는 `refresh_agent_request` → `status`(`agent_refreshed`)이고 보관된 세션에만 보낸다(다시 불러오기는 실행 중인 세션을 멈춘다).
- `archived_of(targets) -> dict[target, bool | None]`: 연결 하나로 읽는다. session은 조회된 기록의 보관 시각 유무. workspace는 `fetch_workspace_request`로 살아 있고 보관 진행 중이 아니면 False, 아니면 `workspace.archive.list.request`(workspaceId)에 있으면 True, 어느 쪽에도 없으면 `None`. 읽기 실패는 `None`.
- `snapshot(session)`에 `archived`를 더한다: 세션이 있으면 보관 시각 유무(불리언), `exists`가 False면 `None`.

생성: paseo runtime의 새 develop 주제와 팀장 주제의 발주(`order`)는 `ensure_native_session` 대신 `ensure_workspace_session`을 부르고 `workspace`·`session`을 한 트랜잭션에서 기록한다. `ensure_native_session`은 호출처가 없어지므로 같은 변경에서 지운다(이전 주제는 이미 세션이 있어 생성 경로를 다시 타지 않는다. 세션 없이 남은 이전 주제의 재시도는 새 경로로 만들어 소유 작업 공간을 갖는다).

탭: `_render`가 소유 작업 공간이면 `connector.tabs`로, 아니면 주 세션 스냅숏으로 `tabs`를 만든다. `tab` 검증은 명령마다 그 시점의 `tabs`를 다시 읽어 한다(저장한 목록을 믿지 않는다). 주 세션이 아닌 탭의 timeline은 `connector.timeline`을 그 세션으로 부르고 순번표는 `tabmaps[탭 id]`에 둔다(탭 20개, 탭마다 기존 seqmap과 같은 보관 한도). 진행 알림(팀장)·바깥 푸시 반영·scope·흐름은 주 세션만 본다.

보관 확인(`_sync_archive`, 순서 고정):

1. 대상은 소유 작업 공간이 있거나 세션이 있는 모든 주제다(완료·취소·일시정지 포함, `_live`의 조회 생략과 무관).
2. 읽은 값이 `None`이면 저장값을 유지한다. 없어진 대상을 보관 해제로 보지 않는다.
3. 읽은 값이 저장값과 다를 때만 쓴다. 쓰기는 작업 잠금을 `_try_lock`으로 잡았을 때만 하고, 트랜잭션 안에서 행의 `revision`·`session`·`workspace`가 읽기 전에 본 값과 같을 때만 `archived`를 바꾼다. 다르면 버린다.
4. 호출 순서: `_cmd_list`는 맨 먼저 `archived_of`로 한 번에 확인하고, `_cmd_status`와 주기 처리(`_absorb`, 진행 알림)는 그 주제에 손대기 전에 확인한다. 확인 뒤 보관된 주제는 `_absorb`·흐름·질문·탭 조회·진행 알림을 하지 않는다.
5. 주기 조회 3곳(`state NOT IN ('completed','cancelled')` 질의)에 `archived=0`을 더한다.
6. 보관 확인끼리 순서가 뒤바뀌어 오래된 값이 한 번 쓰일 수는 있으나 다음 조회가 바로잡는다. 명령의 결과는 3항으로 덮어쓰지 않는다.

명령: `_cmd_archive`·`_cmd_unarchive`·`_cmd_tab_create`·`_cmd_tab_stop`은 `_mutate`를 쓴다. archive·unarchive는 판정 전에 보관 확인을 한 번 한다.

끝나지 않은 같은 요청의 재전송(`_replay`의 대기 기록 경로, archive·unarchive에만):

- 대상은 그 주제의 명령 기록에 같은 `request_id`가 대기(pending)로 있고 지문(명령·job_id)이 같은 요청뿐이다. 같은 주제의 대기 기록에 같은 `request_id`로 다른 명령을 보내면 지문 불일치 409다(명령 기록은 주제별이므로 다른 주제로 보낸 같은 `request_id`는 그 주제의 새 요청이다).
- 호출자 배정·대상 검사는 기존대로 다시 한다. 상태 판정만 그 명령 전 `archived` 값(archive면 false, unarchive면 true)과 당시 revision으로 본다.
- 대기 기록의 revision이 지금 행의 revision과 다르면 409다.
- 통과하면 연결부를 부르고(이미 목표 상태면 외부 요청 없음) 완료 기록과 `archived` 목표값, revision 1 증가를 한 번 한다.
- 새 `request_id`는 이 규칙을 받지 않는다.

부분 실패(기대값):

| 상황 | 처리 | 최종 상태 |
| --- | --- | --- |
| 작업 공간·세션 생성 요청이 실패·결과 불명 | 기존 세션 생성 실패 규칙(503, 불명은 같은 본문 재시도만) | 재전송이 같은 키의 생성 기록을 찾아 같은 작업 공간·세션을 잇는다. 두 번 만들지 않는다 |
| 작업 공간은 생겼는데 서버 기록 전에 실패 | 주제에 `workspace`·`session` 없음 | 같은 `request_id` 재전송이 생성 기록 조회로 둘을 찾아 기록한다 |
| Paseo 보관 요청이 실패·시간 초과·취소됨 | 503, 명령 기록 대기, `archived`·`revision` 불변 | 재전송 때 연결부가 먼저 조회해 이미 보관됐으면 요청 없이 성공, 아니면 다시 보낸다 |
| Paseo는 보관했는데 서버 기록 전에 실패 | 저장값 0, 명령 기록 대기 | 재전송 성공·revision 1 증가. 재전송이 없어도 보관 확인이 1로 맞춘다. 보관 확인이 먼저 맞춘 뒤의 재전송도 성공하고 revision은 1만 오른다 |
| 보관 해제에서 같은 경우 | 같은 규칙 | 같다 |
| 세션 없는 주제의 답 중단 실패 | 503, 불변 | 재전송 |
| 팀장 주제의 팀장 답 중단 | Paseo 보관 뒤 최선 시도, 실패해도 보관은 성공으로 기록 | 보관됨 |
| `tab_create`에서 세션은 생겼는데 기록 전에 실패 | 명령 기록 대기 | 재전송이 같은 키로 같은 세션을 찾는다. 탭 목록은 Paseo에서 읽으므로 기록이 없어도 탭은 보인다 |

Paseo 보관 요청 하나가 실행 중단과 보관을 함께 하므로 HEJO가 따로 중단을 보내지 않는다.

### 4.3 앱

- 공용 목록(9절 공유 파일): `TopicRowData.archived`, `TopicListFilter.archived`, `TopicSelection.filters`·`shortLabels`, `TopicResults.rows`.
- 계약 타입(9절 공유 파일): `StudioDevJob.archived: Bool?`(없으면 nil), `StudioDevJob.tabs: [StudioDevTab]?`(없으면 nil), `StudioDevTab {id, title, main, state, pending}`, `StudioJobControl`에 `archive`·`unarchive`, 클라이언트 프로토콜에 `status(job:tab:)`·`send(…tab:)`·`answer(…tab:)`·`createTab`·`stopTab`.
- 개발실: 모델의 탭 선택(주제별, 기본 주 탭)·탭별 기록·`archiveBlocker`·`toggleArchive()`·새 탭, 주기 갱신·알림에서 보관 주제 제외. 화면은 탭 줄(`studio.tabs`, 탭 `studio.tab.<id>`, 새 탭 `studio.tab.new`)과 보관 버튼(`studio.topic.archive`). 팀장 주제는 첫 탭 "팀장"을 앱이 더한다.
- 시작 화면: `StudioFlowStartView`의 `ready`와 `begin()`에서 `flow.start.wait` 조건과 대기 줄을 뺀다.
- 팀장: `StudioAssignment.reconcile`이 팀장을 첫 배정 후보로 받는다. 담당 메뉴에 고정 표시와 "개발팀장으로 고정" 하위 메뉴(기존 `designateLead` 재사용).

## 5. 기존 경로 판정

- `complete`/`reopen`과 "완료 처리" 버튼: **유지**.
- `ensure_native_session`(같은 폴더의 작업 공간을 함께 쓰는 생성): **교체**(`ensure_workspace_session`). 함수·생성 키와 그 시험을 통합 때 지웠다(같은 관측은 새 함수 시험 T-C4에 있다). `ensure_session`(이전 격리 실행)은 **유지**.
- 이전 주제(작업 공간 공유): **유지**(종전 동작, 세션 단위 보관). 새로 생기지 않으므로 줄어들기만 한다.
- 팀장 주제의 받는 쪽 칩(`to` lead·paseo): **유지**. 뒤 탭에서 보내는 것은 `tab`으로 간다.
- 팀장 안내 줄의 "기존 직원 지정" 메뉴: **통합**("개발팀장으로 고정" 메뉴 하나로).
- 시작 화면(계약 12)의 `start.wait` 판정과 "기다리는 중" 줄: **제거**. 이전 카드의 판정은 유지.
- `TopicListFilter` 3개 탭: **유지**(금융·일반 채팅).
- `_live`의 완료·일시정지 조회 생략: **유지**. 보관 여부는 `_sync_archive`가 따로 읽는다.

## 6. 위험도와 증거

고위험. 근거: (1) 영구 DB에 열 세 개를 더한다 (2) 조회(보관 확인)와 명령이 같은 행을 쓴다 (3) 사용자의 실제 Paseo에 작업 공간을 만들고, 작업 공간·세션의 실행을 멈추고 보관한다. 멈춘 실행은 보관 해제로 되살아나지 않는다 (4) 탭으로 주 세션이 아닌 세션에 글과 답을 보낸다.

통제:

- 보관은 사용자가 누른 그 주제의 소유 작업 공간(이전 주제는 그 세션 하나)에만 보낸다. 다른 주제와 함께 쓰는 작업 공간은 절대 작업 공간 단위로 보관하지 않는다(소유 표시가 있는 주제만). 진행 중이면 확인 알림을 거친다.
- 폴더 안전: 작업 공간은 source directory로만 만들고 보관에 force를 넣지 않으며 worktree 종류면 거절한다(AC-3.11). 번들 코드에서 Paseo는 자기 소유 임시 폴더만 지운다(10절).
- 탭 대상은 명령마다 그 주제의 작업 공간에서 다시 읽은 목록으로 검증한다(AC-7.7).
- 동시 쓰기는 4.2의 잠금·revision 조건, 부분 실패는 4.2 표로 수렴한다.

롤백:

- 조건: 보관 확인이 값을 잘못 바꾸거나, 이전 주제의 목록·상태·푸시가 달라지거나, 기존 DB를 열지 못하거나, 새 주제의 개발 흐름(시작 화면·계획 전달)이 붙지 않으면 되돌린다.
- 방법: 이 작업의 커밋(계약·서버·앱)을 되돌린다. 새 열은 남겨도 이전 코드가 읽지 않는다(열을 지우는 이관 없음). 그 사이 만든 새 주제는 이전 코드에서도 주 세션으로 계속 동작한다(세션·흐름은 세션 id에만 걸려 있다). Paseo에서 보관된 작업 공간·세션은 Paseo 앱에서 풀 수 있다.
- 기존 DB 복구: 변경은 열 추가뿐이라 행 손실이 없다(T-P10).

증거 계획:

- 자동 시험(8절), `check-examples.py`, `check-private.sh`.
- 독립 검토: 통합 뒤 커밋 전에, 구현에 참여하지 않은 새 읽기 전용 하위 에이전트가 변경본과 이 문서의 AC·4.2만 받아 동시성·부분 실패·탭 대상 검증·기존 경로 영향을 검토한다.
- 실환경 증거(T-R1): 통합 뒤 이 대화가 한 번(포트·데몬을 쓰는 검사는 갈래에 맡기지 않는다, 20-implementation 4.10) 임시 Paseo 홈(기본 홈이 아닌 새 폴더, 임의 포트)의 데몬과 임시 git 폴더에서 실제 연결부 코드로 확인한다: 작업 공간+세션 생성 → 같은 키 재요청이 같은 것을 돌려줌 → 같은 폴더로 두 번째 작업 공간이 따로 생김 → 탭 목록 → 새 탭 → 작업 공간 보관 → 보관 여부 true, 폴더가 그대로 있음 → 보관 취소 → false와 탭 복귀 → 세션 보관·해제. 사용자의 기본 Paseo 홈과 기존 작업 공간은 건드리지 않고 임시 폴더는 지운다. 실행할 수 없으면(임시 홈에 제공자 로그인 없음 등) `[미실행]`과 이유를 적는다. 그때 근거는 10절의 번들 코드 확인과 가짜 데몬 시험까지이고 이 한계를 최종 보고에 남긴다.
- 개발 흐름 플러그인이 새 작업 공간의 주 세션에 붙는지는 임시 홈으로 확인할 수 없다(플러그인은 사용자의 Paseo에만 있다). 통합 뒤 사용자가 새 주제 하나를 만들어 시작 화면이 뜨는지 보는 확인 한 번을 최종 보고에 요청한다. 붙지 않으면 기존 계약대로 `flow` null과 "일반 채팅으로 진행" 안내로 동작하고 롤백 조건에 해당한다.

## 7. 변경 성격

의미 변경(구조 변경과 기능 추가). 이전 주제와 대화 모드 주제는 `archived`·`tabs`·새 capabilities 추가 외에 응답이 같아야 하고 기존 시험으로 비교한다.

## 8. 수락 시험(명세, 코드 미작성 — 갈래가 옮긴다. 기대값은 2절 AC와 4절)

| 시험 | AC | 갈래 | 관측 |
| --- | --- | --- | --- |
| T-P1 | 3.2 | PJ | 소유 작업 공간 주제 archive: 연결부 `archive(("workspace", id))` 1회, `interrupt` 0회, `archived` true, revision+1, 저장 state 불변. 이전 주제는 `archive(("session", id))` 1회이고 같은 작업 공간의 다른 주제는 `archived` false 그대로 |
| T-P2 | 3.2 | PJ | 대화 모드·발주 전 팀장 주제 archive: 답하는 중이면 대화 중단 1회, 연결부 `archive` 0회 |
| T-P3 | 3.4·3.7 | PJ | 보관된 주제: capabilities가 정확히 `status`, `unarchive`, attention null, busy false, flow null, questions·tabs 빈 목록, message·complete·reopen·pause·resume·cancel·prepare_push·flow·question·proposal·tab_create·tab_stop 각각 409 |
| T-P4 | 3.4 | PJ | 완료 주제를 보관했다 풀면 state `completed` 그대로, 진행 주제는 풀면 보관 전과 같은 capabilities |
| T-P5 | 3.6 | PJ | 연결부 `archive`가 `PaseoUnavailable`: 503, `archived`·revision 불변. 같은 `request_id` 재전송 성공 뒤 revision은 1만 증가 |
| T-P6 | 3.6 | PJ | archive: 연결부 성공 뒤 완료 기록 전에 실패(명령 기록 대기, 저장값 false) → list 한 번(보관 확인이 true로, revision 불변) → 같은 `request_id` 재전송 200, `archived` true, revision 정확히 1 증가, 대역이 실제로 보낸 보관 요청 수 1 → 새 `request_id`의 archive는 409. list 없이 바로 재전송한 경우도 같다 |
| T-P6b | 3.6 | PJ | unarchive로 같은 순서와 같은 관측 |
| T-P6c | 3.6 | PJ | 대기 중인 archive 기록이 있는 주제에서 다른 명령이 끝나 revision이 오른 뒤 옛 요청 재전송은 409. 같은 주제의 대기 기록에 같은 `request_id`로 다른 명령(unarchive, complete)을 보내면 지문 불일치 409이고 `archived`·revision 불변 |
| T-P7 | 3.5 | PJ | 대역의 작업 공간(이전 주제는 세션)을 보관됨으로 바꾸면 list·status에서 true, 풀면 false, revision 불변. 완료·일시정지 주제도 같다 |
| T-P8 | 3.5 | PJ | `archived_of`가 `None`·예외: 저장값 유지(true는 true, false는 false) |
| T-P9 | 3.5 | PJ | 늦은 조회: 저장값 false → 보관 확인 A가 true를 읽고 쓰기 직전에 멈춤 → 다른 list의 보관 확인 B가 true를 씀 → unarchive 완료(false, revision+1) → A 재개. 기대: A의 쓰기는 버려져 최종 false. revision 조건이 없으면 실패하는 시험이어야 한다 |
| T-P9b | 3.5 | PJ | 잠금 경합: 저장값 false·Paseo true에서 작업 잠금을 쥔 동안의 보관 확인은 false 유지, 잠금을 푼 뒤 true |
| T-P10 | 3.10 | PJ | 새 열 없는 이전 모양 DB로 서비스를 열면 열 세 개가 생기고 기존 행 수·값 동일, 모두 `archived` false·`workspace` NULL |
| T-P11 | 3.7 | PJ | Paseo에서 먼저 보관된 주제의 흐름 푸시가 pushed여도 list·주기 처리 뒤 state가 completed로 바뀌지 않고 `flow_state` 조회 0회 |
| T-P12 | 3.7 | PJ | 보관된 팀장 주제: 진행 알림 0건, `hejo_devroom`의 status·tell·order 거부 |
| T-P13 | 3.9 | PJ | `push_state` unknown·푸시 실행 중: capabilities에 `archive`·`tab_create` 없음, 보내면 409 |
| T-P14 | 3.7 | PJ | 보관 안 된 주제의 capabilities는 기존 목록 뒤에 새 이름만 정해진 순서로(기존 순서 불변) |
| T-P15 | 6.1·6.2 | PJ | 새 develop 주제 create: `ensure_workspace_session` 1회(`ensure_native_session` 0회), 행에 `workspace`·`session` 기록. 같은 대상의 두 번째 주제는 다른 작업 공간. 같은 `request_id` 재전송은 연결부가 같은 값을 돌려주고 행 하나 |
| T-P16 | 6.2·6.4 | PJ | 연결부가 만든 뒤 기록 전에 실패 → 재전송이 같은 작업 공간·세션을 기록. 생성 거절은 503이고 `session`·`workspace` NULL, 결과 불명은 같은 본문 재시도만 |
| T-P17 | 6.1 | PJ | 팀장 주제의 `order`가 `ensure_workspace_session`으로 만들고 `already_ordered` 규칙 유지 |
| T-P18 | 6.3 | PJ | 이전 주제(`workspace` NULL, 세션 있음): `tabs`는 자기 세션 하나(`main` true), capabilities에 `tab_create` 없음, 그 밖의 응답은 기준 시험과 같다 |
| T-P19 | 7.1 | PJ | 소유 작업 공간 주제의 `tabs`: 대역 세션 3개 → 만든 순서, 주 세션 `main` true, 하위 에이전트·보관된 세션 제외, 21개면 20개(주 세션 포함). `connector.tabs`가 `None`이면 주 세션 하나 |
| T-P20 | 7.3 | PJ | `status` + `tab`: 그 세션 timeline과 그 세션 questions, `changes` 빔, card 항목 없음. 두 번 조회해도 같은 원본 항목의 seq가 같다. `tab` 없으면 기존 응답 |
| T-P21 | 7.4 | PJ | `message` + `tab`(주 세션 아님): 그 세션에만 `send` 1회(주 세션 0회). model·reasoning·access·to가 있으면 422. 일시정지·종료 주제는 409 |
| T-P22 | 7.4·7.5 | PJ | 다른 탭에 대기 요청: 그 탭 `pending` 1, job attention `question`, `question` + `tab`이 그 세션에 답함. `tab_stop`은 그 세션 `interrupt` 1회이고 job state 불변, 주 세션 id면 422 |
| T-P23 | 7.6 | PJ | `tab_create`: `ensure_tab` 1회와 응답 `tab`, 같은 `request_id` 재전송은 세션 하나. 이전 주제·종료 주제·탭 20개는 409 |
| T-P24 | 7.7 | PJ | 현재 `tabs`에 없는 id(다른 주제의 세션, 임의 문자열)로 status·message·question·tab_stop: 404이고 연결부의 send·answer·interrupt 호출 0회 |
| T-C1 | 3.2 | PC | `archive(("session", …))`: 조회 뒤 `archive_agent_request` 한 번. 이미 보관됐으면 요청 0회. 없는 세션·`rpc_error`는 `PaseoUnavailable` |
| T-C2 | 3.4 | PC | `unarchive(("session", …))`: 보관된 세션에만 `refresh_agent_request` 한 번. 아니면 0회 |
| T-C3 | 3.5 | PC | `snapshot`의 `archived`와 `archived_of`: session은 보관 시각 유무, workspace는 살아 있음 False·보관 목록에 있음 True·둘 다 없음 `None`, 연결 1개 |
| T-C4 | 6.1·6.2 | PC | `ensure_workspace_session`: 생성 기록 조회 뒤 `workspace.create.request` 한 번(source kind directory와 path, title, idempotencyKey, agent의 설정·첫 요청), 응답의 작업 공간·세션 id 반환. 같은 키 재호출은 생성 요청 0회와 같은 id. 오류·불명·키 충돌의 코드 분류 |
| T-C5 | 3.2·3.11 | PC | `archive(("workspace", …))`: `archive_workspace_request` 한 번이고 `force` 키 없음. 응답 `error`·`canceled`는 `PaseoUnavailable`. 종류가 worktree면 요청 0회와 code refused. `unarchive`는 `workspace.archive.undo.request` 한 번, `accepted` false는 실패 |
| T-C6 | 7.1·7.6 | PC | `tabs`: `fetch_agents_request`의 filter(workspaceId, excludeSubagents)와 반환 모양. `ensure_tab`: 그 작업 공간 id로 agent 생성 한 번, 같은 키는 0회 |
| T-R1 | 3.x·6.x·7.x | 통합 담당 | 실환경(6절). 실행 불가면 `[미실행]`과 이유 |
| T-K1 | 계약 | C·PJ | `python3 -I scripts/check-examples.py` 종료 0, 예시 재생 시험 통과(새 예시 포함) |
| T-A1 | 4.1·4.2 | AT | `TopicResults.rows` 네 기준과 개수. 보관 행이 없으면 기존 세 탭 결과와 같다. `filters` 기본값이면 탭 3개와 "진행 중" |
| T-A2 | 4.3 | AT | 보관 행 카드: 상태 글자·접근성 이름 "보관", busy true여도 맥박 없음 |
| T-A3 | 4.1 | AS | 개발실 `TopicSelection`이 탭 4개와 짧은 표기를 넘긴다. 보관 주제의 행은 `archived` true, busy false |
| T-A4 | 3.1·3.3 | AS | 보관 버튼: 유휴 주제는 바로 `archive` 1회, busy이거나 실행 중인 탭이 있으면 확인 뒤에만, 취소하면 0회. 성공 뒤 선택 해제 |
| T-A5 | 3.4 | AS | 보관된 주제: 버튼 "보관 해제", 보내기·완료 처리·푸시·재개·새 탭 차단 사유가 보관 문구, `unarchive` 성공 뒤 해제와 완료 상태 유지 |
| T-A6 | 3.8 | AS | 안내 우선순위 여섯 경우 각각(`archived` 필드 없는 응답만 업데이트 안내) |
| T-A7 | 3.7 | AS | 보관된 주제는 주기 확인 대상이 아니고 attention 변화로 알리지 않는다 |
| T-A8 | 1.1~1.3 | AS | 첫 배정: 팀장 있음 → 팀장, 조회 전 → 보류, 실패·없음 → 관리 화면 선택, 서버 전환 뒤 다시 팀장, 사용자가 고른 뒤 유지 |
| T-A9 | 1.4 | AS | 담당이 팀장일 때만 `studio.developer.pinned`, 메뉴의 팀장 항목에 " · 고정" |
| T-A10 | 2.1~2.3 | AS | 고정 메뉴: 확인 뒤 `lead_set` 1회, 성공하면 팀장·담당 변경, 실패하면 그대로와 오류, 요청 중 꺼짐. 안내 줄에 "기존 직원 지정" 없음 |
| T-A11 | 5.1~5.4 | AW | 계약 12 시작 화면: `start.wait`가 있어도 앞 상자를 다 고르면 켜지고 `begin_development` 1회, "기다리는 중" 줄 없음, 거절 사유 표시 뒤 재시도. 이전 카드는 `start.wait`가 있으면 꺼짐 |
| T-A12 | 7.2·7.8 | AS | 탭 줄: `tabs` 3개면 탭 3개와 제목·결정 대기 표시, 주제를 고르면 주 탭 선택. 탭 하나이고 `tab_create` 없으면 탭 줄 없음. `tabs` 없는 응답이면 탭 줄 없이 기존 화면 |
| T-A13 | 7.3·7.4 | AS | 다른 탭 선택: `status(tab:)`로 그 기록을 그리고 주기 갱신도 그 탭으로, 흐름 카드·흐름 머리말·푸시·변경 요약 없음, 보내기는 `tab`과 함께 text만, 모델·추론·권한 칩 꺼짐, 멈춤은 `tab_stop`, 질문 답은 `tab`과 함께 |
| T-A14 | 7.6 | AS | "+": `tab_create` capability가 있을 때만 보이고, 첫 글을 보내면 `createTab` 1회 뒤 새 탭이 선택된다. 선택한 탭이 목록에서 사라지면 주 탭으로 돌아간다 |
| T-A15 | 7.9 | AS | 팀장 주제: 첫 탭 "팀장"이 기존 합친 기록·받는 쪽 칩 그대로, 발주 뒤 세션 탭이 뒤에 붙는다 |

독립 검토 상태: v4까지 계획 검증 3회(차단 2회, 승인 1회). v5는 범위가 바뀌어 다시 검증받는다. 구현 뒤 독립 검토는 6절.

## 9. 작업 범위와 갈래

금지: Hermes 본체, 확정 시안, `docs/changes/hejo-v1/`의 `brainstorm.md`·`handoff.md`, 금융·일반 채팅의 동작, 사용자의 기본 Paseo 홈과 기존 작업 공간·세션·실제 `~/.hermes`(시험은 임시 홈과 대역만). 탭 닫기(세션 하나만 보관), 탭 이름 바꾸기, 다른 탭의 모델 변경은 이번 범위가 아니다.

병렬 갈래: 있음. 이 대화가 공유 파일을 먼저 고친 뒤 여섯 갈래가 동시에 시작한다(선행 없음, 가장 긴 선행 사슬 0).

공유 파일(이 대화만 고친다, 갈래 시작 전):

- `apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/TopicWorkspaceContracts.swift`, `apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/TopicLayout.swift`: `TopicRowData`에 마지막 속성 `var archived: Bool = false`. `TopicListFilter`에 `case archived = "보관"`, `static let standard: [TopicListFilter] = [.all, .active, .completed]`, `func label(short: Bool) -> String`(short이고 `.active`면 "진행", 그 밖은 rawValue). `TopicSelection`에 `var filters: [TopicListFilter] = TopicListFilter.standard`, `var shortLabels = false`. `TopicResults.rows(_:)`는 AC-4.1 기준.
- `apps/macos/HejoApp/Sources/HejoApp/Studio/Shared/DevelopmentContracts.swift`: 4.3의 클라이언트 프로토콜 모양(기존 구현체가 계속 빌드되도록 새 메서드는 기본 구현을 둔다).
- (구현 시작 때 추가) `apps/macos/HejoCore/Sources/HejoCore/Network/Studio.swift`와 그 시험 `apps/macos/HejoCore/Tests/HejoCoreTests/`: `StudioDevJob`·`StudioDevTab`·`StudioDevStatus`와 `/studio/jobs` 호출이 계획의 파일 목록에서 빠져 있었다(타입이 앱이 아니라 HejoCore에 있다). 설계·계약·AC는 그대로이고 담당만 이 대화로 정한다.

갈래 사이 고정 모양(서버): 4.2 연결부. 계약 문장은 4.1.

- **C 계약**(보통): `docs/api-contract.md`, `docs/api-examples/`. T-K1의 정합 검사와 `check-private.sh`.
- **PC 연결부**(어려움): `plugin/hejo_app/studio/paseo/`, `plugin/tests/studio/paseo/`. T-C1~C6.
- **PJ 작업 서버**(어려움): `plugin/hejo_app/studio/development/`, `plugin/hejo_app/studio/devroom/`, `plugin/tests/studio/test_development.py`·`test_development_lead.py`·`test_development_flow.py`·`test_development_scope.py`·`test_devroom.py`·`test_studio_ticks.py`, `plugin/tests/test_contract_examples.py`. 시험 대역 연결부에 4.2 모양을 더한다. T-P1~P24.
- **AT 목록 화면**(단순): `apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/TopicWorkspace/`, `apps/macos/HejoApp/Tests/HejoAppTests/Terminal/TopicWorkspaceTests.swift`. T-A1~A2.
- **AW 시작 화면**(단순): `apps/macos/HejoApp/Sources/HejoApp/Studio/Workflow/`, `apps/macos/HejoApp/Tests/HejoAppTests/Studio/Workflow/`. T-A11. `StudioFlowStartView.swift`와 그 시험만 고친다.
- **AS 개발실**(어려움): `apps/macos/HejoApp/Sources/HejoApp/Studio/Workspace/`, `apps/macos/HejoApp/Sources/HejoApp/Studio/Assignment/`, `apps/macos/HejoApp/Sources/HejoApp/Studio/Composer/`, `apps/macos/HejoApp/Tests/HejoAppTests/Studio/Workspace/`, `apps/macos/HejoApp/Tests/HejoAppTests/Studio/Development/`. T-A3~A10, T-A12~A15. 서버 호출 구현체(`SettingsStudioSessionClient.swift`)도 여기다.

앱 갈래 셋은 같은 패키지를 함께 빌드한다. 다른 갈래의 작업 중인 파일 때문에 빌드가 깨지면 자기 파일을 맞춰 고치려 하지 말고 잠시 뒤 다시 시도하며, 계속되면 보고한다.

통합 순서: 공유 파일 → 갈래 → 전체 시험 → 독립 검토 → C를 `contract:` 커밋으로 먼저, 그 뒤 서버·앱 커밋.

무관한 변경: 작업 폴더에는 이 작업과 무관한 미커밋 변경이 있고 계속 늘 수 있다(`Settings/Photos/AgentPhotoEditor.swift`, `Tests/HejoAppTests/Settings/AgentPhotoEditorTests.swift`, `plugin/dashboard/plugin_api.py`, `plugin/hejo_app/running_record.py`, `plugin/tests/test_running_record.py`, `scripts/package/publish-app.sh`, 다른 작업 문서). 건드리지 않는다. 커밋은 이 작업의 파일만 경로를 하나씩 지정해 스테이징하고(`git add -A`·`git commit -a` 금지), 커밋 직전에 `git status --short`와 `git diff --cached --name-only`를 담당 파일과 대조한다. 담당 파일에 남의 변경이 섞여 있으면 멈추고 보고한다.

## 10. 확인한 사실과 남은 한계

Paseo 0.21.1 앱 번들의 데몬·프로토콜 코드에서 확인(2026-12-15, 읽기만):

- 세션 보관·조회·해제: `archive_agent_request` → `agent_archived`(데몬이 실행을 취소한 뒤 보관, 하위 에이전트 포함). `fetch_agent_request`는 보관된 저장 기록도 돌려주고 `archivedAt`이 있다. 해제 전용 요청은 없고 `refresh_agent_request` → `status`(`agent_refreshed`)가 보관을 풀고 다시 불러온다(실행 중 세션은 멈추므로 보관된 세션에만). 메시지 전송은 보관을 자동으로 푼다.
- 작업 공간 생성: `workspace.create.request`는 `open_project`와 달리 폴더로 중복을 없애지 않고 항상 새 작업 공간을 만든다. source는 `{kind: "directory", path}`(기존 폴더) 또는 worktree이고, `title`, `idempotencyKey`, 첫 세션 `agent`(agent 생성 요청에서 일부 키를 뺀 모양)를 받는다. 응답 `workspace.create.response`에 `workspace`, `agent`, `creation`, `error`가 있다. 생성 기록 조회 `creation.subscribe.request`의 kind에 workspace가 있다.
- 작업 공간 보관: `archive_workspace_request {workspaceId, force?}` → `archive_workspace_response {archivedAt, error, removedDirectory?, canceled?}`. 그 작업 공간의 세션을 함께 보관한다. 폴더 삭제는 Paseo 소유 worktree일 때만 하고(`maybeRemoveDirectory`), 그 밖에는 지우지 않는다. 보관 취소는 `workspace.archive.undo.request` → `{accepted, error}`로 작업 공간과 그때 함께 보관된 세션을 되살린다. 보관된 작업 공간은 `workspace.archive.list.request`(선택 `workspaceId`)로 조회한다. 작업 공간 정보에는 보관 진행 표시 `archivingAt`이 있다.
- 세션 목록: `fetch_agents_request`의 filter에 `workspaceId`, `excludeSubagents`, `includeArchived`가 있다. 세션 정보에 대기 요청(`pendingPermissions`)이 있다.

남은 한계: 위는 코드 읽기 근거다. 실제 동작은 T-R1로 확인하고 못 하면 그 사실을 최종 보고에 적는다. 보관된 작업 공간을 `fetch_workspace_request`가 돌려주는지는 확인하지 못해 `archived_of`를 두 조회로 설계했다. 개발 흐름 플러그인이 새 작업 공간의 세션에 붙는지는 사용자 확인 한 번이 필요하다(6절). `archivedAt`은 선택 필드라 조회된 세션에 값이 없으면 false로 읽는다.

실환경 확인 결과(T-R1, 2026-12-15, 통합 담당이 임시 Paseo 홈·임의 포트의 0.21.1 데몬과 임시 git 폴더에서 실제 연결부 코드로 실행, 사용자의 기본 Paseo 홈은 쓰지 않았고 임시 폴더는 지웠다):

- 작업 공간+세션 생성, 같은 키 재요청이 같은 id와 `created` false, 같은 폴더의 두 번째 주제는 다른 작업 공간, 탭 목록, 새 탭과 같은 키 재요청: 설계대로.
- 작업 공간 보관: 그 안의 세션도 보관으로 읽히고 탭 목록은 비며 폴더와 파일은 그대로다. 이미 보관된 대상의 재요청은 오류 없이 끝난다. 없는 작업 공간은 `None`이다.
- 보관 취소: 작업 공간과 세션의 보관이 풀린다. **설계와 다른 점**: 돌아온 세션은 닫힌(`closed`) 상태라 탭·작업 상태가 unknown이 된다. 닫힌 세션에 `refresh_agent_request`를 보내면 유휴로 돌아오는 것을 확인했고, 연결부의 작업 공간 보관 해제가 닫힌 세션만 다시 불러오게 보완했다(실패는 무시, `_reload_closed`). 보완본으로 다시 실행해 탭이 모두 waiting임을 확인했다.
- 세션 단위 보관·해제(이전 주제 경로): 보관 시각이 읽히고 해제 뒤 false다.
- 한계: 임시 홈에서는 모델 호출이 실패해(세션 상태 error) 실행 중인 세션을 보관으로 멈추는 것은 실제로 보지 못했다(가짜 데몬 시험과 번들 코드 근거). 개발 흐름 플러그인은 임시 홈에 없어 확인하지 못했다.

구현 뒤 독립 검토(2026-12-15, 구현에 참여하지 않은 읽기 전용 하위 에이전트)와 처분:

- 중요 1건, 수용: 팀장 주제의 주 세션 탭에서 보낸 글이 그 세션이 아니라 팀장에게 갔고 그 탭의 기록도 합친 팀장 기록이었다. 팀장 주제의 탭은 모두 Paseo 세션이므로 주 세션 탭도 다른 탭처럼 다루게 고쳤다(`_cmd_message`·`_status_tab`·`authorize`, 계약 문장 추가, 시험 추가).
- 사소, 수용: 탭이 한도에 닿은 뒤의 `tab_create` 재전송이 409가 되던 것(대기 기록이 있으면 한도 검사를 건너뛴다). 보관 확인이 잠금 때문에 쓰지 못했을 때 바로 뒤의 바깥 푸시 반영이 돌 수 있던 것(이번 처리에서는 Paseo에서 읽은 값으로 다룬다, 저장은 다음 조회. T-P9b는 저장값 불변을 그대로 관측한다). 진행 알림을 보내기 직전에 보관 여부를 다시 읽는다. Paseo에서 대상이 없어진 주제는 보관·해제가 표시만 바꾼다(빠져나갈 길, 계약 문장 추가).
- 가능성 1건, 실환경으로 해소: 보관된 작업 공간을 조회할 때 데몬이 오류를 돌려주면 보관 기능이 막힌다는 우려. T-R1에서 보관된 작업 공간의 보관 여부가 True로 읽히는 것을 확인했다.
- 가능성 1건, 한계로 남김: 업데이트 직전에 세션 생성 결과가 불명인 채 남은 이전 주제·발주가 업데이트 뒤 재전송되면 생성 키 이름공간이 달라 작업 공간·세션이 하나 더 생기고 첫 요청이 두 번 갈 수 있다. 업데이트 순간에 결과 불명인 요청이 있을 때만 생긴다.
- 해석 1건, 판정: 주제를 다시 고를 때의 탭은 마지막에 고른 탭으로 한다(AC-7.2 문장을 고쳤다).

기타: 팀장을 바꾸면 이전 팀장의 툴셋이 꺼진다(기존 계약). 확인 알림에 "이전 팀장과의 대화에서는 발주·진행 도구를 더 쓸 수 없어요"를 넣는다.

## 11. 사용자 확인

2026-12-15: 질문 3건 답변(결정 ①~③), 개발 시작 버튼 추가 요청(④), 구조 변경 답변 2건(⑤ 주제=작업 공간·탭=세션, ⑥ 이번 작업에 합치기). 계약 변경(4.1)은 시작 화면의 범위 승인과 이 답변들의 범위 안이다.
