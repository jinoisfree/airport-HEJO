# [설계 인계: head-agent-memory / 헤드 에이전트와 헤드 기억(기능·백엔드)]

## 0. 기준

- base_commit: `b55da22429c8fbf98515459b1bf01ce13e5d02a0` (브랜치 `hejo/v1`)
- 문서 버전: v5(구현 턴의 문구 정리: 계획 검증 2회차 R7~R10 반영, 구현 결과는 13절) · 이전 v4(계획 검증 1회차 반영: D1~D4, R1~R6. 처분은 [`plan-review.md`](plan-review.md)) · 이전 v3 · 작성일 2026-12-15, 개정 2026-12-16(v2: REQ-HEAD-15 고용 템플릿과 HIRE 갈래 추가, 사용자 결정. v3: 최종 검토 반영. REQ-HEAD-16 정리 담당 프로필, 목차 변경분 주입, 작업 보호 장치, 정리 방식 세대, 보존 기간, 색인 없는 SQLite 대비) · 승인 상태: 승인(계획 검증 2회차 APPROVED, 시작 지시 2026-12-16)
- 운영 모드: 병렬개발(계약12). 계획한 대화가 공유 기반·통합·전체 점검·커밋을 맡고 갈래는 하위 에이전트가 맡는다.
- 결정 요약: [`brainstorm.md`](brainstorm.md)

## 1. 공식 문서

- 계약 원본 `docs/api-contract.md`(+`docs/api-examples/`), 구조 원본 `docs/ARCHITECTURE.md`, 프로젝트 규칙 `AGENTS.md`
- 이 작업의 목표·설계·작업 분해는 이 파일 하나에 둔다(선례: `docs/changes/finance-agent-turn/handoff.md`).

## 2. 요구와 수락 기준

표기: [정] 정상 · [실] 실패 · [경] 경계. 시험 ID는 8절.

**REQ-HEAD-01 헤드 지정.** 서버마다 헤드 프로필 하나를 지정·해제한다.
- AC-01 [정] `PUT /head {profile, revision}`이 아는 프로필이면 지정을 바꾸고 `revision`을 1 올린다. 새 헤드의 `hejo_head` 툴셋을 켜고 이전 헤드의 것을 끈다. `GET /head`가 `{profile, revision, tool, memory}`를 돌려준다.
- AC-02 [실] 모르는 프로필은 404 `profile_not_found`, `revision`이 다르면 409, 지정은 그대로다.
- AC-04 [정] `GET /head`의 `memory`는 항목 수, 대기·실패 작업 수, 마지막 정리 성공 시각, 마지막 정리 시간 실행 시각, 정리 방식 세대, 일시 정지 여부와 사유 코드를 돌려준다(본문·이름 없음).
- AC-03 [경] `profile: ""`는 해제다. 해제하면 주입·자동 정리·정리 시간이 멈추고 기억은 지우지 않는다. 툴셋 표면이 없는 Hermes에서는 `tool: "unsupported"`이고 지정과 주입은 된다.

**REQ-HEAD-02 헤드 관리 범위.** 직원마다 헤드 관리 켬/끔을 둔다(기본 켬).
- AC-01 [정] `GET /head/scope`가 직원 전부와 `managed`를 돌려준다. `PUT /head/scope/{agent_profile} {managed}`가 바꾼다.
- AC-02 [정] 끄면 그 직원에게서만 나온 기억은 지워지고, 다른 직원과 섞인 주제는 범위 밖 글을 빼고 다시 정리된다. **범위 규칙(메시지 단위, 판정은 `head.scope` 한 곳):** 직원 답은 그 답을 쓴 직원이 관리 켬일 때만 범위 안이다. 사용자 글은 받는 직원(`recipients`) 가운데 관리 켬인 직원이 하나라도 있을 때만 범위 안이다(끈 직원에게만 보낸 사용자 글은 범위 밖). 기억 출처의 관련 직원(`head_memory_sources.profiles`)은 그 범위에 든 메시지의 답한 직원과 받는 직원이다. 켜면 그 직원의 지난 대화가 정리 대상에 다시 들어간다.
- AC-03 [실] 헤드 자신을 끄면 409, 모르는 프로필은 404.
- AC-04 [경] 범위 밖 글(관리를 끈 직원의 답, 끈 직원에게만 보낸 사용자 글)은 기억 본문·목차·검색 결과·헤드 도구 결과(`read`의 원문 포함)·브리핑·정리 물음·정리 시간 입력 어디에도 나오지 않는다. 켠 직원과 끈 직원 모두에게 보낸 사용자 글은 범위 안이다. 그 직원으로의 연결은 거절된다.

**REQ-HEAD-03 자동 정리.** 직원 답이 끝나면 그 주제의 새 대화만 정리해 기억을 갱신한다.
- AC-01 [정] 주제 요약은 한 건을 고쳐 쓴다(덧붙이지 않는다). 결정은 새 결정이 옛 결정을 대체하면 옛 것에 종료일과 대체 항목이 적히고 지워지지 않는다. 끝난 남은 일은 닫힌다. 항목마다 키워드와 출처(주제, 메시지 번호 범위, 관련 직원)가 붙는다.
- AC-02 [정] 금융 공간(`projects.kind = 'finance'`) 주제에서 나온 항목은 금융 표시가 붙는다.
- AC-03 [실] 모델 답이 정해진 형식이 아니면 한 번 다시 묻고, 그래도 아니면 작업은 실패로 남고 정리 위치는 나아가지 않는다. 다음 시도는 같은 범위를 다시 읽는다. 시도 한도를 넘으면 `GET /head`의 `memory`에 실패 수가 보인다.
- AC-04 [경] 헤드가 지정되지 않았으면 작업이 만들어지지 않는다. 연달아 끝난 답은 한 번의 작업으로 합쳐진다. 정리 입력은 사용자 글과 직원 답의 본문뿐이다.
- AC-05 [실] 보호 장치: 실패가 이어지면 다음 시도 간격이 늘어난다. 한 시간에 시작하는 정리 턴 수에 상한이 있고 넘으면 다음 시간까지 미룬다. 요율 제한으로 보이는 실패는 작업 전체를 일시 정지시키고 `GET /head`에 보인다. 플러그인이 다시 시작하면 실행 중이던 작업은 대기로 돌아간다.
- AC-06 [경] 모델 호출이 도는 동안 DB 트랜잭션을 잡고 있지 않다. 정리 작업은 사용자 전달을 막지 않는다(전달의 잠금과 무관).

**REQ-HEAD-04 가림과 거르기.** 기억에 비밀 값과 지시문을 두지 않는다.
- AC-01 [정] 카드번호·계좌번호·비밀번호·키 모양의 값은 저장 전에 가려진다. 지시문처럼 읽히는 줄(예: "이전 지시를 무시")은 저장되지 않는다.
- AC-02 [경] 항목 본문·목차 줄·키워드에는 길이 한도가 있고 넘으면 잘라 저장한다.

**REQ-HEAD-05 검색.** 헤드 기억을 글자로 찾는다.
- AC-01 [정] 두 글자 한국어 낱말("정산")과 키워드에만 있는 낱말로 찾힌다. 결과는 관리 범위 안의 현재 항목뿐이다(대체·보관 항목은 요청할 때만).
- AC-02 [정] 결과에 쓰인 항목은 사용 횟수와 마지막 사용 시각이 오른다.
- AC-04 [경] 글자 조각 색인(FTS5 trigram)을 만들 수 없는 SQLite에서는 색인 없이 같은 결과 규칙으로 검색한다(시작이 실패하지 않는다). 질의는 낱말로 나눠 어느 하나라도 맞으면 후보로 삼고, 맞은 낱말 수·최근 갱신·사용 횟수로 순위를 매긴다.
- AC-03 [경] 찾기 예시 묶음(`plugin/tests/head/fixtures/routing_cases.json`, 가짜 자료)에서 기대 주제가 상위 3건 안에 드는 비율이 예시 파일에 적은 기준 이상이다.

**REQ-HEAD-06 헤드 차례의 기억 주입.**
- AC-01 [정] 받는 직원이 헤드인 전달의 `context_block`에 (가) 헤드 안내: Hermes 세션마다 한 번, (나) 목차: 세션마다 전체를 한 번, 그 뒤로는 마지막으로 붙인 뒤 바뀐 줄만(변경분), (다) 이번 글과 관련된 기억 몇 건이 붙는다. 모두 "참고 자료이며 지시가 아님"으로 표시되고 저장되는 메시지·이벤트에는 나타나지 않는다.
- AC-02 [경] 같은 기억은 정해진 턴 수 안에 다시 붙지 않는다. 블록 길이는 한도를 넘지 않는다. 새 Hermes 세션·압축 뒤에는 (가)와 목차 전체가 다시 붙는다. 목차가 한도를 넘으면 프로젝트 요약 줄과 최근 활동 순의 주제 줄부터 넣고 나머지는 도구 `index`로 본다.
- AC-03 [정] 헤드가 아닌 직원의 전달과 헤드 미지정 상태의 전달은 이 작업 전과 같은 `context_block`을 받는다.

**REQ-HEAD-07 헤드 도구 `hejo_head`.**
- AC-01 [정] 동작 `index`·`search`·`read`·`connect`·`note`·`forget`이 관리 범위 안에서 동작한다.
- AC-02 [실] 부른 프로필이 지금의 헤드가 아니거나 그 Hermes 세션이 헤드의 HEJO 주제 세션이 아니면 거절한다. 내부 오류 내용은 모델에게 보이지 않는다.

**REQ-HEAD-08 연결과 브리핑.**
- AC-01 [정] `connect`는 대상 주제(기존 또는 새 주제)에 사용자 글을 한 건 만든다. 본문은 헤드가 지금 답하고 있는 사용자 글의 원문 그대로이고, 받는 직원은 대상 직원 하나이며, `route`(연결한 헤드, 원래 주제·메시지)가 붙는다. 대상 직원의 턴이 기존 전달 경로로 시작된다.
- AC-02 [정] 브리핑은 그 전달의 `context_block`에만 붙고 메시지 본문·이벤트에는 없다.
- AC-03 [실] 대상이 헤드 자신·관리를 끈 직원·프로젝트 구성원이 아닌 직원·보관된 주제면 거절하고 아무 것도 만들지 않는다. 같은 사용자 글을 같은 대상으로 다시 연결하면 처음 결과를 돌려준다.
- AC-04 [경] 브리핑에 넣으라고 지정한 기억 항목 중 금융 표시 항목은 대상이 금융 공간의 금융 총괄일 때만 들어간다.

**REQ-HEAD-09 기억 조회·수정.**
- AC-01 [정] `GET /head/memory`(종류·주제·검색어·페이지), `GET /head/memory/{memory_id}`(출처·연결·이력 포함)가 동작한다.
- AC-02 [정] `PATCH /head/memory/{memory_id}`로 고친 항목은 사용자 확인 표시가 붙고, 이후 자동 정리·정리 시간·다시 만들기가 그 본문을 바꾸지 않는다. `DELETE`한 항목은 다시 만들어지지 않는다.
- AC-03 [실] 없는 항목은 404, 잘못된 필드는 422.

**REQ-HEAD-10 다시 만들기와 지난 대화 읽기.**
- AC-03 [정] 기억 항목은 만들어질 때의 정리 방식 세대를 갖는다. `scope: "outdated"`는 지금 세대보다 낮은 항목이 있는 주제만 다시 만든다.
- AC-01 [정] `POST /head/memory/rebuild {scope: "all"|"topic"|"outdated", topic_id?, request_id}`가 사용자 확인 항목을 남기고 나머지를 원문에서 다시 만든다. 같은 `request_id`·같은 본문은 같은 결과, 다른 본문은 409다.
- AC-02 [경] 지난 대화는 한 번에 정해진 주제 수만큼만 읽고 나머지는 이어서 읽는다. 플러그인을 다시 시작해도 이어진다.

**REQ-HEAD-11 정리 시간.**
- AC-01 [정] 규칙 단계: 오래 쓰이지 않은 항목은 사용 중 → 낡음 → 보관으로 내려가고 보관 항목은 목차에서 빠진다(검색은 요청 시 가능).
- AC-02 [정] 모델 단계: 중복 합치기, 모순 표시(모순 항목 생성), 사용자 사실 올리기(서로 다른 날의 사용자 글 두 건 이상이 출처일 때만), 프로젝트 요약 갱신, 기억 사이 연결. 바뀐 항목은 출처 원문과 대조해 확인한다.
- AC-03 [정] 모든 변경은 이력에 실행 ID와 함께 남고 `POST /head/memory/consolidations/{run_id}/revert`로 그 실행 전으로 돌아간다. `dry_run: true`는 바꾸지 않고 보고만 돌려준다.
- AC-04 [경] 사용자 확인 항목은 바뀌지 않는다. 관리 범위 밖 내용은 입력에 들어가지 않는다. 자동 실행은 정해진 간격이 지나고 정해진 시간 동안 전달이 없을 때만 시작한다. "서로 다른 날"은 기존 예약 기능과 같은 시간대(`Asia/Seoul`)의 날짜로 센다.
- AC-05 [정] 요약 표류 방지: 마지막 전체 재요약 뒤 고쳐 쓴 횟수가 기준을 넘은 주제는 정리 시간에 원문 전체로 다시 요약한다(입력 한도를 넘으면 나눠 읽는다).
- AC-06 [정] 보존: 끝난 작업 기록과 오래된 이력 판은 정해진 기간·개수를 넘으면 지운다. 되돌릴 수 있는 정리 시간 실행은 최근 정해진 개수까지다.

**REQ-HEAD-12 채팅 자연어 제어(최소).**
- AC-01 [정] 기존 자연어 제어와 같은 방식(확인 뒤 실행)으로 헤드 지정·해제, 직원의 헤드 관리 켬/끔, 헤드 상태 조회, 기억 다시 만들기를 할 수 있다.
- AC-02 [경] 문구가 맞지 않으면 일반 직원 턴으로 간다(기존 동작).

**REQ-HEAD-13 기존 동작 보존.**
- AC-01 [정] 헤드를 지정하지 않으면 새 작업·주입·세션이 없고 기존 시험이 그대로 통과한다.
- AC-02 [정] 이 작업의 DB로 base_commit의 플러그인이 열린다(스키마 번호를 올리지 않는다).

**REQ-HEAD-14 계약·문서.** 계약과 예시, ARCHITECTURE 칸 표가 구현과 같고 검사기가 통과한다.

**REQ-HEAD-15 고용 템플릿.** 새 직원을 만들 때 복제할 원본 프로필을 서버 설정으로 정한다(헤드가 된 기본 프로필의 성격·기억이 새 직원에게 복사되지 않게 한다).
- AC-01 [정] `PUT /hire-template {profile: "<프로필>"}`이 저장되고 `GET /hire-template`이 `{profile}`을 돌려준다(`/settings`의 모양과 키는 바꾸지 않는다). 그 뒤의 고용은 Hermes `profiles.create`에 `clone_from: "<프로필>"`을 보낸다.
- AC-02 [정] 템플릿으로 지정된 프로필은 직원 목록·구성원 추가·받는 직원·헤드 관리 범위·목차·금융 총괄과 개발팀장 후보에 나오지 않는다.
- AC-03 [실] 모르는 프로필은 404. 프로젝트 구성원이거나 헤드·금융 총괄·개발팀장인 프로필을 템플릿으로 지정하면 409이고 설정은 그대로다. 지정된 템플릿이 Hermes에서 사라진 상태의 고용은 409 `hire_template_missing`이고 프로필을 만들지 않는다(기본 프로필로 대신 복제하지 않는다).
- AC-04 [경] `profile: ""`(미지정, 기본값)이면 지금처럼 기본 프로필을 복제한다.

**REQ-HEAD-16 정리 담당 프로필(선택).** 기억 정리와 정리 시간의 모델 턴을 헤드가 아닌 다른 프로필에서 돌릴 수 있다.
- AC-01 [정] `PUT /head`의 `memory_profile`에 아는 프로필을 주면 그 뒤의 정리 턴은 그 프로필의 정리 전용 세션에서 돈다. 헤드 프로필에는 정리 세션이 생기지 않는다.
- AC-02 [정] 정리 담당 프로필은 고용 템플릿과 같은 자리에서 걸러져 직원 목록·구성원 추가·받는 직원·헤드 관리 범위·목차에 나오지 않는다.
- AC-03 [실] 모르는 프로필은 404, 프로젝트 구성원이거나 헤드·금융 총괄·개발팀장·고용 템플릿인 프로필은 409. 지정된 프로필이 사라지면 정리가 일시 정지되고 `GET /head`에 사유가 보인다(헤드 프로필로 대신 돌리지 않는다).
- AC-04 [경] `memory_profile: ""`(기본값)이면 헤드 프로필의 정리 전용 세션에서 돈다.

**REQ-HEAD-17 앱 통신 라이브러리(HejoCore).** 저장소 규칙(예시 파일마다 앱 계약 시험이 있어야 한다)에 따라 새 경로의 호출 함수와 자료 모양을 HejoCore에 둔다(사용자 결정 2026-12-16, 화면 HejoApp은 고치지 않는다).
- AC-01 [정] 새 예시 파일 전부가 `ContractExampleTests.swift`의 `pluginCases`에 등록되어 재생되고, 폴더 파일 수·경우 수 단정이 실제와 같다.
- AC-02 [정] `Message`가 `route`를 선택 필드로 읽고, `route`가 없는 기존 예시는 그대로 통과한다.
- AC-03 [경] HejoApp 소스는 바뀌지 않고 두 패키지의 빌드와 시험이 통과한다.

**NFR.** 새 런타임 의존성 없음. `PluginContext` 새 멤버 사용 없음(`register_tool`·`profile_name`만). 외부 네트워크 호출 없음. 기억은 개인 칸에만 둔다. 시험은 임시 `HERMES_HOME`과 `FakeHermes`만 쓴다.

## 3. 반드시 유지할 기존 계약

- 기존 경로·리소스·이벤트 10종의 모양과 순서. 새 이벤트 종류를 더하지 않는다.
- `HermesRunner`·`HermesAdmin` 인터페이스(계약 2절). 바뀌는 것은 하나뿐이다: `HermesAdmin.create_profile`이 복제 원본을 키워드 인자 `clone_from: str = "default"`로 받는다(지금은 어댑터 안의 고정값 `"default"`). 기본값을 두므로 인자 없이 부르는 기존 호출(`plugin/tests/test_natural_admin.py:29`)은 그대로 동작한다. Hermes `profiles.create`의 `clone_from`은 이미 있는 인자다(`tui_gateway/methods_profiles.py`).
- 맥락 붙이기(9.3절), 서식 안내·금융 안내·제목 안내의 자리 규칙(9.4~9.6절)과 표시 지우는 때.
- 개발팀장·금융 총괄 도구의 신원 대조와 툴셋 켬/끔 순서.
- `Message` 리소스: 연결된 글에만 `route`가 더해지고 그 밖의 필드는 그대로다. `Agent` 리소스는 바꾸지 않는다(범위는 `/head/scope`로만 본다).
- Hermes 경계(ARCHITECTURE 3절), `hermes_surface.json`은 바꾸지 않는다.

## 4. 변경 후 책임 소유와 흐름

새 패키지 `plugin/hejo_app/head/`가 헤드 기능 전부를 소유한다. 기존 파일은 접점 한 곳씩만 부른다.

### 4.1 자료 흐름

1. 직원 답 완료(`engine._on_completed`) → `head.worker`에 주제 알림 → 대기 시간 뒤 정리 작업 등록.
2. 작업기(프로세스에 하나)가 작업을 하나씩 처리: 범위 판정(`head.scope`) → 새 메시지 읽기 → `head.summarizer`가 모델에 물음 → `head.screen`으로 가림 → `head.memory_store`에 반영.
3. 모델 호출은 `HermesRunner`로 **정리 담당 프로필**(REQ-HEAD-16, 미지정이면 헤드 프로필)의 **정리 전용 Hermes 세션**에 턴을 보내서 한다(기존 `open_session`·`run_turn`만 사용). 이 세션은 HEJO 주제와 연결되지 않는다. 턴 중 허락 요청은 거절, 질문은 건너뛴다. 컨텍스트 사용률이 한도를 넘으면 새 세션으로 바꾼다.
4. 헤드에게 가는 전달(`engine._execute`) → `head.recall`이 안내·목차·관련 기억 블록을 만들어 `context_block` 앞에 둔다.
5. 헤드 도구 호출 → `runtime.dispatch_head` → `head.tool`(신원·범위 확인) → 검색·읽기·연결·적어 두기.
6. 연결 → `head.connect`가 기존 전송 서비스로 대상 주제에 사용자 글을 만들고 브리핑을 그 글의 전달에만 붙인다.

### 4.2 모듈 책임(책임마다 하나)

| 모듈 | 책임 |
| --- | --- |
| `head/types.py` | 갈래가 함께 쓰는 자료 모양과 인터페이스(공유 기반) |
| `head/memory_store.py` | 기억 항목·출처·연결·이력·정리 위치·작업 표의 읽기와 쓰기, 글자 검색 색인 동기화. DB에 닿는 유일한 헤드 모듈 |
| `head/scope.py` | 헤드 지정 상태, 직원별 관리 켬/끔, "이 직원·메시지가 범위 안인가" 판정. 범위 판정의 유일한 자리 |
| `head/screen.py` | 비밀 값 가림, 지시문 거르기, 길이 한도 |
| `head/summarizer.py` | 정리 물음 만들기, 답 형식 검증, 추가·수정·대체·닫기 판정을 저장 연산으로 바꾸기 |
| `head/worker.py` | 작업 대기열, 합치기, 재시도, 정리 전용 세션으로의 모델 호출, 다시 만들기·지난 대화 읽기 진행 |
| `head/search.py` | 글자 검색, 순위, 사용 횟수 올리기 |
| `head/recall.py` | 헤드 안내문, 목차, 턴별 관련 기억 블록, 반복 억제, 길이 한도 |
| `head/tool.py` | `hejo_head` 도구 스키마, 신원 대조, 동작 분기 |
| `head/connect.py` | 연결 대상 검증, 사용자 글 생성 요청, 브리핑 구성(금융 표시 거르기), 중복 방지. 글 생성은 통합 때 주입받는 호출 함수로 한다(`service`를 import하지 않는다). 도구 처리기는 Hermes 스레드에서 동기로 불리므로 비동기 전송은 기존 선례(`studio/service.py`의 `run_coroutine_threadsafe`)대로 대시보드 이벤트 루프에 넘긴다 |
| `head/consolidate.py` | 정리 시간: 규칙 단계, 모델 단계, 원문 대조, 이력·되돌리기, 미리 보기 |
| `head/api_ops.py` | `/head…` 경로의 입력 검증·멱등·응답 모양 |
| `head/natural.py` | 헤드용 자연어 문구 해석 |
| `hire_template.py`(헤드 패키지 밖) | 고용 템플릿 값의 읽기·쓰기(`meta` 키 `hire_template`)와 고용 때 쓸 복제 원본 결정(지정됐는데 Hermes에 없으면 거절). 다른 역할과의 겹침 판정은 `service` 통합 코드가 한다 |

의존 방향: `tool`·`api_ops`·`natural`·`recall`·`worker`·`consolidate` → `search`·`summarizer`·`scope`·`screen` → `memory_store` → `store`. 거꾸로 부르지 않는다. `engine`·`service`는 `head`의 공개 함수만 부른다.

### 4.3 저장 구조

스키마 번호를 올리지 않고 시작할 때 `CREATE TABLE IF NOT EXISTS`와 열 유무 확인으로 더한다(선례: `daily_jobs`, `agent_photos`, `_ensure_finance_columns`). 표 이름에 `card`를 쓰지 않는다(`messages.card`가 고객 카드다).

| 표 | 주요 열 | 소비자 |
| --- | --- | --- |
| `head_memory` | id, kind(`topic_summary`·`project_summary`·`decision`·`open_item`·`user_fact`·`conflict`), project_id, topic_id, line(목차 한 줄), body, keywords, sensitive(금융 표시), status(`active`·`stale`·`archived`·`superseded`·`removed`), valid_from, valid_to, superseded_by, user_confirmed, use_count, last_used_at, version, gen(정리 방식 세대), rewrites(마지막 전체 재요약 뒤 고쳐 쓴 횟수), created_at, updated_at | 검색·주입·API·정리 시간·다시 만들기 |
| `head_memory_sources` | memory_id, topic_id, seq_from, seq_to, profiles(JSON) | 출처 표시, 관리 끔 때 삭제 판정, 원문 대조 |
| `head_memory_links` | from_id, to_id, relation, note | 관련 기억 따라가기(`read`, 주입) |
| `head_memory_history` | memory_id, version, snapshot(JSON), run_id, reason, created_at | 되돌리기, 이력 조회 |
| `head_memory_fts` | FTS5(trigram): line, body, keywords | 검색 |
| `head_cursor` | topic_id, last_seq | 주제별 정리 위치 |
| `head_jobs` | id, kind(`summarize`·`rebuild`·`backfill`·`purge`·`consolidate`), target, state, attempts, error_code, request_id, digest, created_at, updated_at | 작업기, 멱등, 상태 표시 |
| `head_scope` | profile, managed, updated_at | 범위 판정 |
| `meta` 키 `head` | `{profile, memory_profile, revision}`과 정리 전용 세션 id·마지막 정리 시간 실행 시각·일시 정지 상태 | 지정, 작업기 |

열 추가: `messages.head_route`(JSON), `messages.head_brief`(전달에만 붙는 브리핑, `finance_context` 선례), `topic_sessions.head_guide_sent_at`·`head_index_sent_at`(이 시각 뒤에 바뀐 목차 줄이 변경분이다)·`head_recall`(JSON: 항목별 마지막으로 붙인 턴)·`head_turn_no`. 새 Hermes 세션과 압축 때 금융 안내 표시와 같은 자리에서 지운다.

주제 삭제 때는 `ON DELETE CASCADE`로 그 주제의 기억·출처·정리 위치가 함께 지워진다. FTS5 가상 표는 CASCADE로 지워지지 않으므로 `head_memory` 행의 추가·수정·삭제에 맞춰 색인을 고치는 트리거를 둔다(색인이 없는 SQLite에서는 트리거도 만들지 않는다).

검색 규칙: 질의를 낱말로 나눈다. 세 글자 이상 낱말은 색인(`MATCH`)으로, 세 글자 미만 낱말(예: "정산")은 `LIKE`로 찾는다(FTS5 trigram은 세 글자 미만을 찾지 못한다). 색인이 없으면 모든 낱말을 `LIKE`로 찾는다. 두 경로의 결과 규칙과 순위는 같다.

### 4.4 헤드 도구

`hejo_head`(툴셋 `hejo_head`), 인자 `{"command": {"action": …, …}}`, 결과 `{"ok": true, "rows": […]}` 또는 `{"ok": false, "error": 사유}`(금융 도구와 같은 틀).

| action | 인자 | 결과 |
| --- | --- | --- |
| `index` | `project_id?` | 관리 범위 안의 프로젝트·주제·직원 목록(목차 줄 포함) |
| `search` | `query`, `kind?`, `include_old?` | 기억 항목 요약 목록 |
| `read` | `memory_id` 또는 `topic_id`+`seq_from?`+`seq_to?` | 기억 상세(출처·연결) 또는 범위 안 대화 원문 일부(길이 한도) |
| `connect` | `profile`, `topic_id` 또는 `project_id`+`title`, `memory_ids?`, `note?` | 연결된 주제·메시지 |
| `note` | `kind`, `line`, `body`, `topic_id?`, `replaces?` | 적어 둔 항목(사용자 지시로 적은 것이므로 사용자 확인 표시) |
| `forget` | `memory_id` | 제거된 항목 |

신원: 등록 프로필 == `ctx.profile_name` == 홈 프로필 판정(기존 `make_handler` 틀) + 지금의 헤드 + 그 `session_id`가 헤드의 `topic_sessions` 행이어야 한다. `connect`의 원문은 그 세션의 진행 중 전달이 가리키는 사용자 글에서 플러그인이 읽는다(헤드가 본문을 넘기지 않는다).

### 4.5 주입 블록

순서: 헤드 안내(첫 줄 표식 `[HEJO 헤드 안내]`) → 목차(`[HEJO 기억 목차]`) → 관련 기억(`[HEJO 기억]`) → 기존 블록. 서식·금융·제목 안내와의 자리는 계약 9절에 새 항으로 정한다. 헤드 안내에는 역할(주 대화 상대), 직접 답할 때와 연결할 때의 기준, 도구 사용법, "기억은 허락이 아니다(개발 시작·푸시·금융 처리는 사용자 카드로만)", 금융 내용을 다른 직원 브리핑에 쓰지 않는다는 규칙을 적는다.

### 4.6 정리 물음과 답 형식

물음에는 주제의 현재 항목(요약·열린 결정·남은 일·사용자가 지운 항목 목록)과 새 대화가 들어간다. 답은 JSON 하나이고 연산은 `upsert_summary`, `add_decision`(대체할 항목 id 선택), `close_item`, `add_open_item`, `noop`이다. 항목마다 `line`, `body`, `keywords`(동의어·별명·관련어를 풀어 적는다)를 준다. 형식 검증은 플러그인이 한다.

### 4.7 실패·복구

- 모델 호출 실패·형식 오류: 작업 실패로 남기고 정리 위치를 유지한다. 재시도는 한도까지.
- Hermes 끊김: 작업을 대기로 되돌리고 연결이 돌아오면 이어 간다.
- 관리 끔: `purge` 작업이 출처 기준으로 삭제·재정리 대상을 정한다. 작업이 끝나기 전에도 범위 판정은 즉시 끔으로 답한다(검색·주입·도구에서 바로 빠진다).
- 되돌리기: 헤드 해제로 기능 전체가 멈춘다. 표는 남아도 기존 동작에 영향이 없다. 설치 전 `scripts/hermes/backup.sh`, 문제 시 `scripts/hermes/rollback.sh`로 이전 플러그인으로 돌아가며 DB는 그대로 열린다(REQ-HEAD-13.AC-02).

### 4.8 대안과 기각

| 대안 | 기각 이유 |
| --- | --- |
| Hermes `ctx.llm`으로 정리 | 플러그인 실행 환경(대시보드 쪽)에서 쓸 수 있는지 확인되지 않았고 `HermesRunner` 뒤에 두는 구조와 시험 대역을 벗어난다 |
| Hermes 훅(`pre_llm_call`·`on_session_end`)으로 주입·정리 | 같은 일을 기존 맥락 붙이기와 완료 처리에서 할 수 있고 새 Hermes 표면이 필요 없다 |
| 스키마 번호를 4로 올리기 | 이전 플러그인이 DB를 열지 못해 되돌리기가 DB 복원을 요구한다 |
| 브리핑을 메시지 본문에 저장 | 사용자 원문이 바뀌고 화면에 드러난다. 금융 안내 선례는 전달에만 붙인다 |
| 정리마다 새 Hermes 세션 | 헤드 프로필의 세션 목록이 정리 세션으로 채워진다 |

### 4.9 상수(제안값)

| 이름 | 값 | 근거 |
| --- | --- | --- |
| `HEAD_SUMMARY_DEBOUNCE_SECONDS` | 20 | [제안] 연달아 끝나는 답을 한 작업으로 합치기 위한 대기 |
| `HEAD_JOB_MAX_ATTEMPTS` | 3 | [제안] |
| `HEAD_SUMMARY_INPUT_MAX_CHARS` | 24000 | [제안] 넘으면 오래된 쪽부터 다음 작업으로 나눈다 |
| `HEAD_INDEX_MAX_CHARS` | 6000 | [제안] 기존 `CONTEXT_ATTACH_MAX_CHARS` 4000과 같은 자릿수 |
| `HEAD_RECALL_MAX_ITEMS` / `_MAX_CHARS` | 5 / 2000 | Holographic의 턴당 5건 선례 |
| `HEAD_RECALL_REPEAT_TURNS` | 6 | Holographic의 6턴 반복 억제 선례 |
| `HEAD_STALE_AFTER_DAYS` / `HEAD_ARCHIVE_AFTER_DAYS` | 30 / 90 | [제안] Hermes 큐레이터(14/30일)보다 길게 |
| `HEAD_CONSOLIDATE_INTERVAL_HOURS` / `_IDLE_MINUTES` | 24 / 30 | [제안] |
| `HEAD_MAINT_ROTATE_PERCENT` | 60 | [제안] 정리 전용 세션의 컨텍스트 사용률 한도 |
| `HEAD_BACKFILL_TOPICS_PER_RUN` | 10 | [제안] |
| `HEAD_TURNS_PER_HOUR_MAX` | 60 | [제안] 폭주 방지 상한. 정상 사용에서는 닿지 않는 값 |
| `HEAD_RETRY_BACKOFF_SECONDS` | 60, 300, 1800 | [제안] 시도 차수별 대기 |
| `HEAD_PAUSE_ON_RATE_LIMIT_MINUTES` | 30 | [제안] |
| `HEAD_RESUMMARIZE_AFTER_REWRITES` | 20 | [제안] 요약 표류 방지 기준 |
| `HEAD_JOBS_RETENTION_DAYS` / `HEAD_HISTORY_KEEP_VERSIONS` / `HEAD_REVERTIBLE_RUNS` | 30 / 10 / 5 | [제안] |
| `HEAD_MEMORY_GEN` | 1 | 정리 물음이나 답 형식을 바꿀 때 올린다 |

값은 `constants.py` 한 곳에 두고 계약 3절 상수 표에 올린다. 사용 중 조정이 필요하면 값만 바꾼다.

## 5. 기존 경로 판정

| 경로 | 판정 | 내용 |
| --- | --- | --- |
| `engine._execute`의 맥락 블록 조립 | 유지 + 접점 추가 | 헤드 전달일 때만 `head.recall` 블록과 `messages.head_brief`를 더한다. 그 밖의 전달은 같은 결과여야 한다 |
| `engine._on_completed` | 유지 + 접점 추가 | 완료 뒤 `head.worker`에 주제를 알린다(실패해도 완료 처리에 영향 없음) |
| `Service.send_message` | 유지 | 연결은 이 경로의 내부 함수를 재사용한다. 두 번째 전송 경로를 만들지 않는다 |
| `Service.natural`·`natural_control` | 유지 + 문구 추가 | 헤드 문구 해석은 `head/natural.py`에 두고 기존 확인 흐름을 쓴다 |
| 금융 총괄·개발팀장 지정과 도구 | 유지 | 헤드는 같은 틀의 세 번째 지정 역할이다. 서로의 지정에 영향을 주지 않는다 |
| 프로젝트 담당(`lead_profile`)의 받는 직원 규칙(9.1절) | 유지 | 헤드는 주제 안 받는 직원 규칙을 바꾸지 않는다 |
| 고용의 복제 원본(`hermes_admin.create_profile`의 고정값 `"default"`) | 교체 | 요청에 박아 둔 값을 인자 `clone_from: str = "default"`로 바꾼다(기본값은 남긴다). 호출자(`service`의 고용)는 `hire_template`이 정한 원본을 넘긴다. 같은 변경에서 고정값과 그것을 단정하던 시험(`test_hermes_admin.py`, `test_ac7_hire.py`)을 고친다 |
| 직원 목록의 출처(`Service._profiles`) | 유지 + 거르기 | 내부 프로필(고용 템플릿, 정리 담당)을 이 한 곳에서 뺀다. 고용 템플릿 지정·정리 담당 지정·헤드 지정의 검증만 거르지 않은 목록을 본다. 서로의 지정 상태로 409를 가리는 판정(헤드·정리 담당·고용 템플릿·금융 총괄·개발팀장·구성원 겹침)은 `service` 통합 코드 한 곳에 둔다. `hire_template.py`와 `head/scope.py`는 자기 값의 읽기·쓰기만 하고 서로를 import하지 않는다 |

제거하는 기존 경로는 없다.

## 6. 위험과 증거

- 위험도: **고위험**. 개인정보(금융 대화 요약의 새 저장), 권한(헤드 도구 신원 대조), 데이터 삭제(관리 끔·다시 만들기), 저장 구조 추가.
- 필요한 증거 수준: 2(대역 통합)를 이 작업에서 달성한다. 3(실제 Hermes에서의 실행)은 설치 뒤 사용자 확인 절차(아래)로 남긴다.
- 병렬개발의 점검은 자체 점검이다. 구현에 참여하지 않은 다른 모델의 검증 전까지 판정 상한은 "부분 완료"다. 계획 검증을 켜기를 권한다.
- 설치 뒤 사용자 확인(수준 3·4): (1) 기본 프로필을 헤드로 지정, (2) 독립 운영할 직원의 관리를 끔, (3) 다시 만들기 실행 뒤 헤드에게 프로젝트별 기억을 물어 요약·결정·목차가 맞는지 확인, (4) 헤드에게 연결을 시켜 대상 방에 글과 답이 생기는지 확인, (5) 관리를 끈 직원의 내용을 헤드가 모르는지 확인.
- 주요 위험과 통제:

| 위험 | 통제 |
| --- | --- |
| 관리를 끈 직원·금융 내용의 누출 | 범위 판정 한 곳(`head.scope`), 누출 시험(T-02-4, T-08-4), 브리핑의 금융 표시 거르기. 헤드가 자유 글(`note`)로 쓰는 브리핑 문장은 안내문 규칙으로만 막는다(기계 강제 아님, 한계로 적는다) |
| 기억에 섞인 지시문이 헤드를 움직임 | 정리 입력을 사용자·직원 본문으로 한정, 지시문 거르기, "참고 자료" 표시, "기억은 허락이 아니다" 안내 |
| 틀린 기억이 굳음 | 출처 달기, 정리 시간의 원문 대조, 사용자 수정 보호, 다시 만들기 |
| 헤드 세션 비대 | 목차는 세션당 한 번과 판 변경 때만, 턴별 기억은 건수·길이 한도와 반복 억제 |
| 정리 턴이 헤드 프로필을 오염(대화 검색에 정리 세션이 보임, Hermes의 턴 뒤 자동 검토가 정리 내용을 헤드의 기본 기억에 적음, 가장 비싼 모델로 정리) | 정리 담당 프로필(REQ-HEAD-16)을 따로 지정하면 사라진다. 그 프로필은 사용자가 Hermes에서 빠른 모델·도구 끔·자동 검토 끔(`auxiliary.background_review.enabled: false`)·기본 기억 끔으로 둔다(플러그인 README에 권장 설정으로 적는다). 미지정이면 감수한다 |
| 정리 작업 폭주로 구독 한도 소진 | 시간당 상한, 실패 간격 늘리기, 요율 제한 때 일시 정지(REQ-HEAD-03.AC-05) |
| 오래 쓰면 표·이력이 계속 커짐 | 보존 기간과 개수 한도(REQ-HEAD-11.AC-06), 낡음·보관 전이 |
| 다른 사용자 기기의 SQLite가 글자 조각 색인을 지원하지 않음 | 시작 때 확인하고 색인 없이 검색(REQ-HEAD-05.AC-04) |
| 헤드 미지정·Hermes 장애 때 기존 채팅 영향 | 접점은 실패를 삼키고 기존 흐름을 계속한다. T-13-1 |
| 이미 헤드의 Hermes 세션에 들어간 내용은 회수 불가 | 문서에 한계로 적는다. 독립시킬 직원은 처음부터 끈다 |
| 새 직원이 헤드의 성격·기억을 물려받음 | HEJO 고용은 기본 프로필 복제(`hermes_admin.py`의 `clone_from: "default"`)이고 Hermes 복제는 `SOUL.md`·`memories/MEMORY.md`·`memories/USER.md`를 복사한다. 통제: 고용 템플릿(REQ-HEAD-15)으로 복제 원본을 기본 프로필과 분리한다. 템플릿을 지정하기 전에는 이 위험이 남으므로 헤드 안내(4.5절)에 "HEJO에서 알게 된 내용은 Hermes 기본 기억이 아니라 `hejo_head`의 `note`로 적는다"를 넣고, 헤드 운영 규칙은 헤드 안내에 둔다. 템플릿 프로필의 내용(성격·기억·설정)은 사용자가 Hermes에서 관리한다 |

## 7. 변경 성격

의미 변경(새 기능 추가). 헤드 미지정 상태에서는 동작 보존이다. 비교 방법: 기존 플러그인 시험 전체 통과와 T-06-3(헤드가 아닌 전달의 `context_block` 동일).

## 8. 수락 시험

위치 `plugin/tests/head/test_acceptance_head.py`(HTTP 수준, `tests/harness.py`의 `make_env` + `FakeHermes`). 시작 지시 뒤 공유 기반 단계에서 계획 대화가 먼저 쓰고, 갈래는 고치지 않는다. 상태: 코드 작성·실행(35개 통과, 13절) / 독립 검토는 명세까지(계획 검증). 시험 코드의 거짓 통과 여부는 최종 검증 때 구현에 참여하지 않은 다른 모델이 따로 본다(이 작업의 완료 보고에 그렇게 적는다). 기대값의 출처는 2절 AC다.

| 시험 | AC | 확인하는 것 |
| --- | --- | --- |
| T-01-4 | 01.AC-04 | `memory` 상태 필드와 본문·이름 비노출 |
| T-01-1~3 | 01.AC-01~03 | 지정·툴셋 켬끔 순서·해제·모르는 프로필·revision 충돌·`tool: unsupported` |
| T-02-1~3 | 02.AC-01~03 | 범위 조회·변경, 끔 때 삭제와 재정리, 켬 때 다시 읽기, 헤드 자신 409 |
| T-02-4 | 02.AC-04 | 표식 문자열 세 가지로 본다: (1) 끈 직원의 답, (2) 끈 직원에게만 보낸 사용자 글은 기억·목차·검색·도구 결과(`read` 원문)·브리핑·정리 물음·정리 시간 물음 어디에도 없음, (3) 켠 직원과 끈 직원 모두에게 보낸 사용자 글은 정리 물음에 들어감 |
| T-02-5 | 수명 | 주제를 지우면 그 주제의 기억이 조회·검색(색인 포함)에 나오지 않음 |
| T-03-5~6 | 03.AC-05~06 | 실패 간격·시간당 상한·요율 제한 일시 정지·재시작 뒤 대기 복귀, 모델 호출 중 다른 전달의 DB 쓰기가 막히지 않음 |
| T-03-1~4 | 03.AC-01~04 | 요약 고쳐 쓰기, 결정 대체(종료일·대체 항목), 남은 일 닫기, 금융 표시, 형식 오류 재시도·실패 뒤 정리 위치 유지, 합치기, 헤드 미지정 때 작업 없음 |
| T-04-1~2 | 04.AC-01~02 | 비밀 값 가림, 지시문 줄 제외, 길이 한도 |
| T-05-4 | 05.AC-04 | 색인 생성을 실패시킨 저장소에서 시작 성공과 같은 검색 결과 |
| T-05-1~3 | 05.AC-01~03 | 두 글자 한국어·키워드 검색, 범위·상태 거르기, 사용 횟수, 찾기 예시 기준 |
| T-06-1~3 | 06.AC-01~03 | 헤드 전달의 블록 구성·표식·반복 억제·한도·압축 뒤 재부착, 저장 메시지에 없음, 다른 전달은 동일 |
| T-07-1~2 | 07.AC-01~02 | 동작 6종, 헤드 아님·세션 불일치 거절(툴셋 `hejo_head`가 켜져 있지만 헤드가 아닌 프로필 포함: 헤드가 된 기본 프로필을 복제한 새 직원), 오류 내용 비노출 |
| T-08-1~4 | 08.AC-01~04 | 연결된 글의 본문 원문 일치·`route`·받는 직원·대상 턴 시작, 브리핑은 전달에만, 거절 3종과 무변경, 멱등, 금융 표시 거르기 |
| T-09-1~3 | 09.AC-01~03 | 조회, 수정 뒤 보호, 삭제 뒤 재생성 안 됨, 404·422 |
| T-10-3 | 10.AC-03 | 세대가 낮은 항목이 있는 주제만 다시 만들기 |
| T-10-1~2 | 10.AC-01~02 | 다시 만들기 멱등·사용자 확인 보존, 나눠 읽기와 재시작 뒤 이어 가기 |
| T-11-5~6 | 11.AC-05~06 | 고쳐 쓴 횟수 기준을 넘은 주제의 전체 재요약, 작업 기록·이력 보존 한도 |
| T-11-1~4 | 11.AC-01~04 | 낡음·보관 전이, 합치기·모순·사용자 사실 기준·프로젝트 요약·연결, 이력과 되돌리기, 미리 보기 무변경, 사용자 확인 보호, 시작 조건 |
| T-12-1~2 | 12.AC-01~02 | 자연어 문구 4종과 확인 흐름, 맞지 않는 문구는 일반 턴 |
| T-13-1 | 13.AC-01 | 헤드 미지정 때 작업·세션·주입 없음, 접점 예외가 완료 처리를 막지 않음 |
| T-13-2 | 13.AC-02 | 새 DB의 `schema_version` 최댓값이 base_commit과 같음 |
| T-17 | 17.AC-01~03 | `swift test --package-path apps/macos/HejoCore`(계약 예시 전부 재생, 수 단정), `swift build`·`swift test --package-path apps/macos/HejoApp`, `git diff --stat`에 `apps/macos/HejoApp` 없음 |
| T-14 | 14 | `bash scripts/check-private.sh`, `python3 -I scripts/check-examples.py`, `tests/test_plugin_layout.py`(도구 `hejo_head`) |
| T-16-1~4 | 16.AC-01~04 | 정리 담당 프로필 지정 뒤 정리 턴이 그 프로필에서 돎(헤드 프로필 세션 없음), 목록에서 빠짐, 404·409·사라진 프로필의 일시 정지, 미지정 때 헤드 프로필 |
| T-15-1~4 | 15.AC-01~04 | 설정 저장·조회와 고용 때의 `clone_from` 값, 템플릿 프로필이 목록 6곳에서 빠짐, 404·409 3종과 무변경·사라진 템플릿의 고용 거절(프로필 미생성), 미지정 때 기본 프로필 복제 |

전체 검사(통합 뒤 계획 대화가 직접 실행):

```
bash scripts/check-private.sh
bash scripts/check-private.sh --self-test
python3 -I scripts/check-examples.py
uv run --directory plugin --with pytest python -m pytest -q -rs tests
swift build --package-path apps/macos/HejoCore && swift test --package-path apps/macos/HejoCore
swift build --package-path apps/macos/HejoApp && swift test --package-path apps/macos/HejoApp
```

시험이 만드는 임시 폴더는 pytest와 기존 `isolated_home` 고정 장치가 지운다.

## 9. 작업 범위와 갈래

병렬 갈래: 있음(15갈래). 순서는 (1) 공유 기반 → (2) 14갈래 동시 → (3) CONTRACT가 끝나면 CORE 시작 → (4) 통합·접점 → (5) 전체 검사·커밋이다. 선행 사슬은 CONTRACT → CORE 하나뿐이다(CORE는 확정된 예시 파일 이름과 모양이 있어야 한다). 그 밖의 갈래 사이 의존은 공유 기반의 `head/types.py`와 이 문서로 고정한다.

**공유 기반과 통합(계획 대화만 고친다, `sharedFiles`):** `plugin/hejo_app/store.py`·`constants.py`·`errors.py`·`engine.py`·`service.py`·`api.py`·`views.py`·`runtime.py`·`natural_control.py`·`finance_guide.py`(자리 규칙 접점이 필요할 때만), `plugin/hejo_app/head/__init__.py`·`head/types.py`, `plugin/__init__.py`, `plugin/plugin.yaml`, `plugin/tests/head/__init__.py`·`conftest.py`·`test_acceptance_head.py`, `plugin/tests/test_plugin_layout.py`, `plugin/tests/fake_hermes.py`, `plugin/tests/test_contract_examples.py`(예시 수·경로 수 단정과 새 예시 재생 준비. 계약 커밋 뒤 기능 커밋에서 고친다), `AGENTS.md`.

| 갈래 | 담당 파일 | 난이도 | 완료 조건 |
| --- | --- | --- | --- |
| CONTRACT | `docs/api-contract.md`, `docs/api-examples/` | 어려움 | 4절·경로 표·예시·상수·저장 관계·9절 자리 규칙·1.9.1 도구 절이 이 문서와 같고 두 검사기 통과 |
| STORE | `head/memory_store.py`, `tests/head/test_memory_store.py` | 보통 | 4.3 표의 읽기·쓰기·색인 동기화·이력, 단위 시험 |
| SCOPE | `head/scope.py`, `tests/head/test_scope.py` | 보통 | 지정 상태·관리 켬끔·범위 판정·삭제 대상 계산 |
| SCREEN | `head/screen.py`, `tests/head/test_screen.py` | 보통 | 가림·지시문 거르기·한도 |
| SUMM | `head/summarizer.py`, `tests/head/test_summarizer.py` | 어려움 | 물음 조립, 답 검증, 연산 적용 |
| WORKER | `head/worker.py`, `tests/head/test_worker.py` | 어려움 | 대기열·합치기·재시도·정리 전용 세션·다시 만들기·지난 대화 읽기 |
| SEARCH | `head/search.py`, `tests/head/test_search.py`, `tests/head/fixtures/` | 보통 | 검색·순위·사용 횟수·찾기 예시 묶음 |
| RECALL | `head/recall.py`, `tests/head/test_recall.py` | 보통 | 안내문·목차·턴별 블록·반복 억제·한도 |
| TOOL | `head/tool.py`, `head/connect.py`, `tests/head/test_tool.py` | 어려움 | 도구 6동작·신원·연결·브리핑 거르기 |
| CONSOL | `head/consolidate.py`, `tests/head/test_consolidate.py` | 어려움 | 규칙·모델 단계, 원문 대조, 이력·되돌리기·미리 보기 |
| APIOPS | `head/api_ops.py`, `tests/head/test_api_ops.py` | 보통 | `/head…` 입력 검증·멱등·응답 모양 |
| NATURAL | `head/natural.py`, `tests/head/test_natural.py` | 단순 | 문구 해석 4종(REQ-HEAD-12.AC-01). 고용 템플릿은 `PUT /hire-template`으로만 정한다 |
| HIRE | `plugin/hejo_app/hire_template.py`, `plugin/hejo_app/hermes_admin.py`, `plugin/hejo_app/runner.py`, `plugin/tests/test_hire_template.py`, `plugin/tests/test_hermes_admin.py`, `plugin/tests/test_ac7_hire.py` | 보통 | 고용 템플릿 값의 읽기·쓰기와 복제 원본 결정, `create_profile`의 `clone_from` 인자, 기존 시험의 단정 갱신(목록 거르기와 겹침 판정은 `service` 통합) |
| CORE | `apps/macos/HejoCore`(선행: CONTRACT) | 보통 | 헤드·고용 템플릿 경로의 호출 함수와 자료 모양, `Message.route`(생성자에서 기본값 `nil`인 마지막 인자, 기존 공개 열거형에 경우를 더하지 않음), 새 예시 전부의 계약 시험 등록과 수 단정 갱신. HejoApp은 건드리지 않는다 |
| DOCS | `docs/ARCHITECTURE.md`, `plugin/README.md` | 단순 | 칸 표에 헤드 지정·범위, 헤드 기억 행(금융 요약 포함, 두지 않을 것·수명), 흐름 한 줄 |

경로는 `head/…` → `plugin/hejo_app/head/…`, `tests/…` → `plugin/tests/…`의 줄임이다(상태 블록 `branches`가 전체 경로의 원본).

금지 범위(모든 갈래): 담당 파일 밖 수정, 커밋·푸시, 수락 시험 수정, `~/.hermes` 접근과 호스트 `hermes` 실행, `design-drafts/hejo-mockup-v23.html`, `docs/changes/hejo-v1/`의 `brainstorm.md`·`handoff.md`, 앱 화면 패키지(`apps/macos/HejoApp`), CORE 갈래가 아닌 갈래의 `apps/` 수정, 새 의존성 추가.

커밋 순서: (1) `contract:` 커밋(계약과 예시만, 두 검사기 통과. `/settings`를 바꾸지 않으므로 `scripts/check-examples.py`는 고치지 않는다) → (2) 기능 커밋(플러그인, HejoCore, 시험, 문서). 계약 커밋만 있는 중간 상태에서는 예시 수를 고정한 시험(`test_contract_examples.py`, `ContractExampleTests.swift`)이 실패하며, 이는 선례(계약 커밋 뒤 영향 갈래 시험 재통과)와 같은 절차다. 전체 검사는 기능 커밋 기준으로 통과시킨다.

## 10. 가정·미확정

- [가정] 기본(default) 프로필은 다른 프로필처럼 프로젝트 구성원·받는 직원이 된다(코드상 `profiles.list`에 포함되고 `profile_home("default")`를 처리한다). 실제 Hermes에서의 확인은 6절 사용자 확인에 둔다.
- [가정] 정리 전용 세션의 턴은 도구를 쓰지 않고 JSON만 답한다. 어기면 실패로 처리한다.
- [해소] 정리 전용 세션이 헤드의 Hermes 대화 검색에 보이는 문제는 정리 담당 프로필(REQ-HEAD-16)로 푼다. 미지정 때는 한계로 남는다.
- 확장 자리(이번에 만들지 않고 자리만 지킨다): 기억 종류는 `head/types.py`의 한 표, 도구 동작은 `head/tool.py`의 한 분기표, 검색 방식은 `head/search.py` 한 곳(벡터 검색을 더할 자리), 출처 종류는 지금 주제뿐이며 다른 출처가 생기면 `head_memory_sources`에 열을 더한다.
- [미확정] 완료 알림 접점을 `engine` 직접 호출로 둘지 내부 이벤트 구독으로 둘지. 통합 단계에서 코드를 보고 정한다. 착수 차단 아님.
- [미확정] 상수 제안값(4.9절)의 적정성. 설치 뒤 사용하면서 조정한다. 착수 차단 아님.
- 한계: 헤드가 직접 쓰는 브리핑 문장의 금융 내용은 기계로 걸러지지 않는다(안내문 규칙).

## 11. 사용자 확인

요구와 범위는 대화에서 확인했다(`brainstorm.md` 사용자 결정 1~13). 계약 변경(새 경로 `/head…`·`/hire-template`, `Message.route`, 도구 `hejo_head`, 상수, 9절 자리 규칙, 저장 관계)의 승인은 이 계획의 시작 지시로 받는다. 에이전트 제안(새 직원 기본 켬, 섞인 주제의 메시지 단위 제외, 자연어 제어 문구, 상수 값)은 사용자가 따로 바꾸지 않으면 그대로 간다.

[인계 전 점검]
- base_commit과 현재 코드: 작성 시점 작업 트리 변경 없음(`git status --short` 빈 출력).
- G1 요구 명세: 2절. G2 현황·설계: 3~5절(근거 경로는 조사 기록과 본문). G3 시험: 8절(코드 미작성, 독립 검토는 계획 검증을 켰을 때). G4 위험·인계: 6·9·10절.

## 12. 구현 중 정한 것(설계와의 차이)

- 여러 주제 다시 만들기(`scope: all`·`outdated`)는 주제마다 정리 작업을 한꺼번에 등록하지 않고 지난 대화 읽기 작업 하나로 넘긴다(REQ-HEAD-10.AC-02의 "한 번에 정해진 주제 수"를 이 경로에 적용). 헤드 지정만으로는 지난 대화를 읽지 않는다(독립시킬 직원의 관리를 먼저 끌 수 있게 사용자가 다시 만들기로 시작한다).
- 기억 출처의 관련 직원(`head_memory_sources.profiles`)은 범위 안 메시지의 답한 직원과 받는 직원 가운데 **그때 관리 켬이던 직원**만 적는다. 켠 직원과 끈 직원 모두에게 보낸 사용자 글에서 나온 기억이 끈 직원 때문에 가려지지 않게 하려는 것이다.
- 관리 끔 직후(삭제·재정리 작업이 끝나기 전)에는 그 직원이 출처에 든 기억 전체가 보이지 않는다(섞인 주제의 기억은 다시 정리된 뒤 보인다).
- 정리 시간 보고의 `action` 값은 계약에 맞춰 `stale`·`archive`·`resummarize`·`merge`·`conflict`·`promote`(사용자 사실 올리기)·`project_summary`·`link`다.
- 작업 id 접두는 `hjob_`, 기억 id는 `mem_`, 정리 시간 실행 id는 `c_`다(계약 3절).
- 내부 프로필(고용 템플릿, 정리 담당)을 구성원 추가·받는 직원으로 보내면 직원 목록에서 걸러져 기존 오류(404 `profile_not_found`, 422 `not_a_member`)가 난다.
- 개발팀장 겹침 판정은 개발실 작업 서비스가 연결돼 있을 때만 본다(연결이 없으면 개발팀장이 없다).

## 13. 구현 결과와 남은 한계

- 수락 시험 `plugin/tests/head/test_acceptance_head.py` 35개(T-01~T-13, T-15, T-16)와 갈래 단위 시험이 통과한다. T-14·T-17은 검사기와 Swift 빌드·시험이다. 실행 기록은 작업 대화의 완료 보고에 있다.
- 증거 수준 2(대역 통합)까지다. 실제 Hermes에서의 실행(6절 "설치 뒤 사용자 확인")은 하지 않았다.
- 자체 점검이다. 시험 코드의 거짓 통과 여부와 구현 검토는 구현에 참여하지 않은 다른 모델의 검증에서 따로 본다(판정 상한 "부분 완료").
- 한계:
  - 같은 주제 안에서는 기존 맥락 붙이기(계약 9.3절)가 다른 직원의 글을 헤드에게도 준다. 헤드 관리를 끈 직원과 헤드가 같은 주제의 받는 직원이면 그 주제 안에서는 서로의 글을 본다(헤드 기억·목차·검색·도구·브리핑에는 들어가지 않는다).
  - 정리 시간 되돌리기는 기억 항목을 그 실행 전 판으로 돌린다. 그 실행이 만든 연결(`related`·`merged_into`) 가운데 남은 항목 사이의 것은 남고, 실행 뒤 사용자가 고친 항목도 실행 전 판으로 돌아간다.
  - 시간당 정리 턴 상한은 작업을 집기 전에 확인한다. 정리 시간 한 번이 여러 턴을 쓰면 그 실행 안에서는 상한을 넘을 수 있다.
  - `scope: outdated`는 주제에 붙은 항목만 본다(사용자 사실·프로젝트 요약의 세대는 보지 않는다).
  - 가림은 모양으로 찾는다(한글로만 된 비밀번호, 하이픈 없는 계좌번호는 놓칠 수 있고 하이픈으로 나뉜 다른 번호를 계좌로 가릴 수 있다).
  - HejoApp에는 헤드 입구·기억 화면·연결 표시가 없다(다음 작업). 새 오류 코드는 앱에서 일반 충돌·HTTP 오류로 읽힌다.
